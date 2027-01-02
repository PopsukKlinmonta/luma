#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static const char REQ[] = "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n";
#ifdef HEALTH
static const char EXPECT[] =
    "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: 12\r\n\r\n{\"ok\":true}\n";
#else
static const char EXPECT[] =
    "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: close\r\n\r\nHello Luma\n";
#endif

#ifdef SYNC_CLIENTS
static pthread_barrier_t barrier;
#endif

struct worker_args {
    struct sockaddr_in addr;
    int reqs;
    double *lat_us;
    int ok;
    int errs;
};

static inline uint64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

static void *worker(void *arg) {
    struct worker_args *w = (struct worker_args *)arg;
    char buf[512];
    int one = 1;
#ifdef SYNC_CLIENTS
    pthread_barrier_wait(&barrier); // Ready
    pthread_barrier_wait(&barrier); // Timer started
#endif
    for (int i = 0; i < w->reqs; i++) {
        uint64_t t0 = now_ns();
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        if (fd < 0) { w->errs++; continue; }
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
        if (connect(fd, (struct sockaddr *)&w->addr, sizeof(w->addr)) < 0) {
            close(fd);
            w->errs++;
            continue;
        }
        if (send(fd, REQ, sizeof(REQ) - 1, 0) != (ssize_t)(sizeof(REQ) - 1)) {
            close(fd);
            w->errs++;
            continue;
        }
        size_t total = 0;
        ssize_t n;
        while ((n = recv(fd, buf + total, sizeof(buf) - 1 - total, 0)) > 0) {
            total += (size_t)n;
            if (total >= sizeof(buf) - 1) break;
        }
        buf[total] = '\0';
        close(fd);
        uint64_t t1 = now_ns();
        if (n == 0 && total == sizeof(EXPECT) - 1 && memcmp(buf, EXPECT, total) == 0) {
            w->lat_us[w->ok++] = (double)(t1 - t0) / 1000.0;
        } else {
            w->errs++;
        }
    }
#ifdef SYNC_CLIENTS
    pthread_barrier_wait(&barrier);
#endif
    return NULL;
}

static int cmp_double(const void *a, const void *b) {
    double da = *(const double *)a, db = *(const double *)b;
    return (da > db) - (da < db);
}

int main(int argc, char **argv) {
    if (argc < 4) {
        fprintf(stderr, "usage: %s <port[,port...]> <total_reqs> <threads>\n", argv[0]);
        return 1;
    }
    // Assign each client to one loopback listener for the whole run.
    uint16_t ports[128];
    int listeners = 0;
    const char *p = argv[1];
    for (;;) {
        char *end;
        errno = 0;
        long port = strtol(p, &end, 10);
        if (errno || p == end || port < 1 || port > 65535 || listeners == 128) return 1;
        ports[listeners++] = htons((uint16_t)port);
        if (!*end) break;
        if (*end != ',') return 1;
        p = end + 1;
    }
    int total_reqs = atoi(argv[2]);
    int threads = atoi(argv[3]);
    if (threads < 1) threads = 1;
    if (threads < listeners || total_reqs < listeners) return 1;

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr);

    pthread_t *tids = calloc((size_t)threads, sizeof(pthread_t));
    struct worker_args *args = calloc((size_t)threads, sizeof(struct worker_args));
    double *all_lat = calloc((size_t)total_reqs, sizeof(double));

    int base = total_reqs / threads;
    int rem = total_reqs % threads;
    int off = 0;
    for (int t = 0; t < threads; t++) {
        args[t].addr = addr;
        args[t].addr.sin_port = ports[t % listeners];
        args[t].reqs = base + (t < rem ? 1 : 0);
        args[t].lat_us = all_lat + off;
        off += args[t].reqs;
    }

#ifdef SYNC_CLIENTS
    if (pthread_barrier_init(&barrier, NULL, (unsigned)threads + 1)) return 1;
#else
    uint64_t t0 = now_ns();
#endif
    for (int t = 0; t < threads; t++) {
        if (pthread_create(&tids[t], NULL, worker, &args[t]) != 0) return 1;
    }
#ifdef SYNC_CLIENTS
    pthread_barrier_wait(&barrier);
    uint64_t t0 = now_ns();
    pthread_barrier_wait(&barrier);
    pthread_barrier_wait(&barrier);
    uint64_t t1 = now_ns();
#endif
    for (int t = 0; t < threads; t++) pthread_join(tids[t], NULL);
#ifdef SYNC_CLIENTS
    pthread_barrier_destroy(&barrier);
#else
    uint64_t t1 = now_ns();
#endif

    int ok = 0, errs = 0;
    double *valid = calloc((size_t)total_reqs, sizeof(double));
    for (int t = 0; t < threads; t++) {
        for (int i = 0; i < args[t].ok; i++) valid[ok++] = args[t].lat_us[i];
        errs += args[t].errs;
    }
    qsort(valid, (size_t)ok, sizeof(double), cmp_double);

    double elapsed_s = (double)(t1 - t0) / 1e9;
    double rps = (elapsed_s > 0.0) ? ((double)ok / elapsed_s) : 0.0;
    double p50 = ok > 0 ? valid[((size_t)ok * 50 - 1) / 100] : 0.0;
    double p95 = ok > 0 ? valid[((size_t)ok * 95 - 1) / 100] : 0.0;
    double p99 = ok > 0 ? valid[((size_t)ok * 99 - 1) / 100] : 0.0;

    printf("ok=%d errs=%d elapsed_ms=%.2f rps=%.1f p50_us=%.1f p95_us=%.1f p99_us=%.1f\n",
           ok, errs, elapsed_s * 1000.0, rps, p50, p95, p99);

    free(valid);
    free(all_lat);
    free(args);
    free(tids);
    return errs > 0 || ok != total_reqs ? 1 : 0;
}
