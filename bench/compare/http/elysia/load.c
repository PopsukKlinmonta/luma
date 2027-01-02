// A closed-loop HTTP/1.1 driver. Each socket has one batch outstanding.
// Count replies only after checking status, framing and the entire JSON body.
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define LIMIT 256
#define MAX_DEPTH 64
#define NUM_BATCHES 8
#define CHECK(x) do { \
    if (!(x)) { \
        fprintf(stderr, "load.c:%d: %s failed (errno %d)\n", __LINE__, #x, errno); \
        exit(1); \
    } \
} while (0)

#ifdef HTTP_FAST
#define GET_PATH "/json"
static const char body[] = "{\"message\":\"Hello, World!\"}";
static const char length[] = "\r\nContent-Length: 27\r\n";
#else
#define GET_PATH "/health"
static const char body[] = "{\"ok\":true}\n";
static const char length[] = "\r\nContent-Length: 12\r\n";
#endif
static const char get[] = "GET " GET_PATH " HTTP/1.1\r\nHost: localhost\r\nConnection: keep-alive\r\n\r\n";
#ifndef HTTP_FAST
static const char root[] = "GET / HTTP/1.1\r\nHost: localhost\r\nX: a\r\nConnection: keep-alive\r\n\r\n";
_Static_assert(sizeof(root) == sizeof(get), "requests must match in size");
#endif
enum pattern { SAME, VARY_HOST, ROUTES, FIELDS };

static const char status[] = "HTTP/1.1 200 OK\r\n";
static const char type[] = "\r\nContent-Type: application/json\r\n";
static char requests[NUM_BATCHES][MAX_DEPTH * (sizeof(get) - 1)];
static int clients, threads, depth, servers, ports[LIMIT];
static int warm_ms, run_ms;
static uint64_t start, deadline;
static pthread_barrier_t barrier;

struct stream {
    int remaining, batch;
    size_t used;
    char data[MAX_DEPTH * 512];
};
struct worker {
    int id;
    uint64_t count, end;
};

static uint64_t now_ns(void) {
    struct timespec t;
    CHECK(clock_gettime(CLOCK_MONOTONIC, &t) == 0);
    return (uint64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}

static int dial(int port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    int one = 1;
    struct sockaddr_in addr = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK),
                               .sin_port = htons(port)};
    CHECK(fd >= 0);
    CHECK(setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one)) == 0);
    CHECK(connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0);
    return fd;
}

static void issue(int fd, struct stream *s) {
    size_t sent = 0, size = (sizeof(get) - 1) * depth;
    CHECK(s->used == 0 && s->remaining == 0);
    const char *batch = requests[s->batch];
    s->batch = (s->batch + 1) % NUM_BATCHES;
    while (sent < size) {
        ssize_t n = send(fd, batch + sent, size - sent, MSG_NOSIGNAL);
        if (n < 0 && errno == EINTR) continue;
        CHECK(n > 0);
        sent += (size_t)n;
    }
    s->remaining = depth;
}

static void receive(int fd, struct stream *s) {
    ssize_t n = recv(fd, s->data + s->used, sizeof(s->data) - s->used, 0);
    if (n < 0 && errno == EINTR) return;
    CHECK(n > 0);
    s->used += n;
    size_t offset = 0;
    while (offset < s->used) {
        char *p = s->data + offset;
        size_t available = s->used - offset;
        const char *end = memmem(p, available, "\r\n\r\n", 4);
        if (!end) break;
        size_t header = (size_t)(end - p) + 4;
        CHECK(header >= sizeof(status) - 1 && header <= 500);
        CHECK(memcmp(p, status, sizeof(status) - 1) == 0);
        CHECK(memmem(p, header, length, sizeof(length) - 1));
        CHECK(memmem(p, header, type, sizeof(type) - 1));
        if (available < header + sizeof(body) - 1) break;
        CHECK(s->remaining > 0);
        CHECK(memcmp(p + header, body, sizeof(body) - 1) == 0);
        --s->remaining;
        offset += header + sizeof(body) - 1;
    }
    s->used -= offset;
    if (s->used) memmove(s->data, s->data + offset, s->used);
    CHECK(s->used < 512 && (s->remaining || !s->used));
}

static void *drive(void *arg) {
    struct worker *w = arg;
    struct pollfd fds[LIMIT];
    struct stream *streams = calloc((clients + threads - 1) / threads, sizeof(*streams));
    CHECK(streams);
    int count = 0;
    for (int i = w->id; i < clients; i += threads)
        fds[count++] = (struct pollfd){.fd = dial(ports[i % servers]), .events = POLLIN};

    // The main thread sets a common deadline between the barriers.
    // Drain each connection before entering the next phase.
    for (int phase = 0; phase < 2; ++phase) {
        pthread_barrier_wait(&barrier);
        pthread_barrier_wait(&barrier);
        int active = count;
        for (int i = 0; i < count; ++i) {
            fds[i].events = POLLIN;
            issue(fds[i].fd, &streams[i]);
        }
        while (active) {
            int ready = poll(fds, count, 3000);
            if (ready < 0 && errno == EINTR) continue;
            CHECK(ready > 0);
            for (int i = 0; i < count; ++i) {
                if (!fds[i].revents) continue;
                CHECK(fds[i].revents & POLLIN);
                receive(fds[i].fd, &streams[i]);
                if (streams[i].remaining) continue;
                if (phase) w->count += depth;
                if (now_ns() < deadline) issue(fds[i].fd, &streams[i]);
                else {
                    fds[i].events = 0;
                    --active;
                }
            }
        }
        w->end = now_ns();
    }
    for (int i = 0; i < count; ++i) close(fds[i].fd);
    free(streams);
    return NULL;
}

int main(int argc, char **argv) {
    CHECK(argc >= 8);
    threads = atoi(argv[1]);
    clients = atoi(argv[2]);
    depth = atoi(argv[3]);
    warm_ms = atoi(argv[4]);
    run_ms = atoi(argv[5]);
    int pattern = atoi(argv[6]);
    CHECK(pattern >= SAME && pattern <= FIELDS);
#ifdef HTTP_FAST
    CHECK(pattern != ROUTES);
#endif
    servers = argc - 7;
    CHECK(clients >= 1 && clients <= LIMIT && threads >= 1 && threads <= clients);
    CHECK(servers <= clients && depth >= 1 && depth <= MAX_DEPTH && warm_ms > 0 && run_ms > 0);
    for (int i = 0; i < servers; ++i) {
        ports[i] = atoi(argv[7 + i]);
        CHECK(ports[i] > 0 && ports[i] <= 65535);
    }
    // Prebuild NUM_BATCHES (8) batches so `fields` cycles through all 8 Host
    // widths at depth 1 (avoiding 2-entry connection caches) while even
    // NUM_BATCHES preserves route alternation at odd depths like 1 and 3.
    const size_t host = strstr(get, "localhost") - get;
    for (int batch = 0; batch < NUM_BATCHES; ++batch) {
        for (int i = 0; i < depth; ++i) {
            char *p = requests[batch] + i * (sizeof(get) - 1);
            const char *request = get;
#ifndef HTTP_FAST
            if (pattern == ROUTES && (batch * depth + i) % 2) request = root;
#endif
            memcpy(p, request, sizeof(get) - 1);
            if (pattern == VARY_HOST) {
                p[host] = 'a' + batch;
                p[host + 1] = '0' + i / 10;
                p[host + 2] = '0' + i % 10;
            } else if (pattern == FIELDS) {
                // Keep the wire size fixed while moving the Host line ending.
                // HTTP/1.1 defaults to persistence without a Connection field.
                char line[sizeof(get)];
                int id = batch * depth + i;
                int width = 5 + id % 8;
                int n = snprintf(line, sizeof(line),
                                 "GET " GET_PATH " HTTP/1.1\r\nHost: %.*s\r\nX-Request-ID: %0*d\r\n\r\n",
                                 width, "testendpoint", 17 - width, id);
                CHECK(n == (int)sizeof(get) - 1);
                memcpy(p, line, n);
            }
        }
    }
    pthread_t ids[LIMIT];
    struct worker workers[LIMIT] = {0};
    CHECK(pthread_barrier_init(&barrier, NULL, threads + 1) == 0);
    for (int i = 0; i < threads; ++i) {
        workers[i].id = i;
        CHECK(pthread_create(&ids[i], NULL, drive, &workers[i]) == 0);
    }
    for (int phase = 0; phase < 2; ++phase) {
        pthread_barrier_wait(&barrier);
        start = now_ns();
        deadline = start + (uint64_t)(phase ? run_ms : warm_ms) * 1000000;
        pthread_barrier_wait(&barrier);
    }
    uint64_t total = 0, end = 0;
    for (int i = 0; i < threads; ++i) {
        CHECK(pthread_join(ids[i], NULL) == 0);
        total += workers[i].count;
        if (workers[i].end > end) end = workers[i].end;
    }
    CHECK(end > start && total > 0);
    printf("%llu %.9f\n", (unsigned long long)total, (end - start) * 1e-9);
}
