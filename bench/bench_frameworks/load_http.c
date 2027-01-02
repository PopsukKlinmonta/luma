// Ultra-fast native macOS ARM64 kqueue HTTP/1.1 keep-alive load generator
// Measures exact throughput (req/s), p50/p99 latency (us), and validates HTTP status + framing + body on every reply.
// Usage: load_http <port> <threads> <conns> <depth> <warm_ms> <dur_ms> <req_file> <expect_sub> [expect_status]

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static inline uint64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

typedef struct {
    int fd;
    size_t send_off;
    size_t recv_len;
    int inflight;
    uint64_t req_start_ns;
    char rbuf[32768];
} Conn;

#define HIST_BUCKETS 100000
#define HIST_SIZE    (HIST_BUCKETS + 1)

typedef struct {
    int port;
    int nconns;
    int depth;
    uint64_t warm_end_ns;
    uint64_t run_end_ns;
    const char *req_batch;
    size_t req_batch_len;
    const char *expect_sub;
    size_t expect_sub_len;
    char expect_status[4];
    uint64_t ok_reqs;
    uint64_t err_reqs;
    // Latency histogram: 0..99999 us (1 us buckets) + overflow bucket at HIST_BUCKETS (>= 100 ms)
    uint64_t *hist;
} Worker;

static int parse_one_response(
    const char *buf,
    size_t len,
    size_t *consumed,
    const char *exp,
    size_t exp_len,
    const char *exp_status
) {
    // Find \r\n\r\n
    const char *hend = NULL;
    for (size_t i = 0; i + 3 < len; i++) {
        if (buf[i] == '\r' && buf[i+1] == '\n' && buf[i+2] == '\r' && buf[i+3] == '\n') {
            hend = buf + i + 4;
            break;
        }
    }
    if (!hend) return 0; // need more bytes
    size_t hlen = (size_t)(hend - buf);

    // Check exact expected HTTP status (e.g. "200" for GET, "201" for POST)
    if (hlen < 12 || memcmp(buf, "HTTP/1.", 7) != 0 || memcmp(buf + 9, exp_status, 3) != 0) {
        return -1;
    }

    // Parse Content-Length or Transfer-Encoding: chunked (case-insensitive header scan)
    long cl = -1;
    int chunked = 0;
    const char *p = buf;
    while (p < hend - 2) {
        const char *eol = memchr(p, '\n', (size_t)(hend - p));
        if (!eol) break;
        size_t llen = (size_t)(eol - p);
        if (llen >= 15 && strncasecmp(p, "content-length:", 15) == 0) {
            const char *v = p + 15;
            while (v < eol && (*v == ' ' || *v == '\t')) v++;
            cl = strtol(v, NULL, 10);
        } else if (llen >= 18 && strncasecmp(p, "transfer-encoding:", 18) == 0) {
            if (memmem(p, llen, "chunked", 7) || memmem(p, llen, "Chunked", 7)) chunked = 1;
        }
        p = eol + 1;
    }

    if (cl >= 0) {
        size_t total = hlen + (size_t)cl;
        if (len < total) return 0;
        if (exp_len > 0) {
            if (!memmem(hend, (size_t)cl, exp, exp_len)) return -2;
        }
        *consumed = total;
        return 1;
    }
    if (chunked) {
        // Parse chunks until 0\r\n\r\n and verify body on every response
        const char *cp = hend;
        const char *end = buf + len;
        while (1) {
            const char *crlf = memmem(cp, (size_t)(end - cp), "\r\n", 2);
            if (!crlf) return 0;
            unsigned long csz = strtoul(cp, NULL, 16);
            cp = crlf + 2;
            if (csz == 0) {
                if ((size_t)(end - cp) < 2) return 0;
                cp += 2;
                if (exp_len > 0) {
                    if (!memmem(hend, (size_t)(cp - hend), exp, exp_len)) return -2;
                }
                *consumed = (size_t)(cp - buf);
                return 1;
            }
            if ((size_t)(end - cp) < csz + 2) return 0;
            cp += csz + 2;
        }
    }
    return -1;
}

static int connect_one(int port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
#ifdef SO_NOSIGPIPE
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
    struct sockaddr_in sa;
    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_port = htons((uint16_t)port);
    sa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(fd, (struct sockaddr *)&sa, sizeof(sa)) < 0) {
        close(fd);
        return -1;
    }
    int fl = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, fl | O_NONBLOCK);
    return fd;
}

static void *worker_fn(void *arg) {
    Worker *w = (Worker *)arg;
    int kq = kqueue();
    Conn *conns = calloc((size_t)w->nconns, sizeof(Conn));
    struct kevent evs[128];

    for (int i = 0; i < w->nconns; i++) {
        int fd = connect_one(w->port);
        if (fd < 0) {
            w->err_reqs++;
            conns[i].fd = -1;
            continue;
        }
        conns[i].fd = fd;
        conns[i].send_off = 0;
        conns[i].inflight = w->depth;
        conns[i].req_start_ns = now_ns();
        struct kevent ch[2];
        EV_SET(&ch[0], fd, EVFILT_READ, EV_ADD | EV_ENABLE, 0, 0, &conns[i]);
        EV_SET(&ch[1], fd, EVFILT_WRITE, EV_ADD | EV_ENABLE, 0, 0, &conns[i]);
        kevent(kq, ch, 2, NULL, 0, NULL);
    }

    while (1) {
        uint64_t t = now_ns();
        if (t >= w->run_end_ns) break;
        struct timespec ts = {0, 5000000}; // 5ms poll cap
        int n = kevent(kq, NULL, 0, evs, 128, &ts);
        t = now_ns();
        if (n <= 0) continue;

        for (int i = 0; i < n; i++) {
            Conn *c = (Conn *)evs[i].udata;
            if (!c || c->fd < 0) continue;

            if (evs[i].filter == EVFILT_WRITE) {
                while (c->send_off < w->req_batch_len) {
                    ssize_t nw = write(c->fd, w->req_batch + c->send_off, w->req_batch_len - c->send_off);
                    if (nw > 0) {
                        c->send_off += (size_t)nw;
                    } else if (nw < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
                        break;
                    } else {
                        w->err_reqs++;
                        close(c->fd);
                        c->fd = connect_one(w->port);
                        if (c->fd >= 0) {
                            c->send_off = 0; c->recv_len = 0; c->inflight = w->depth; c->req_start_ns = t;
                            struct kevent ch[2];
                            EV_SET(&ch[0], c->fd, EVFILT_READ, EV_ADD | EV_ENABLE, 0, 0, c);
                            EV_SET(&ch[1], c->fd, EVFILT_WRITE, EV_ADD | EV_ENABLE, 0, 0, c);
                            kevent(kq, ch, 2, NULL, 0, NULL);
                        }
                        break;
                    }
                }
                if (c->fd >= 0 && c->send_off >= w->req_batch_len) {
                    struct kevent ch;
                    EV_SET(&ch, c->fd, EVFILT_WRITE, EV_DISABLE, 0, 0, c);
                    kevent(kq, &ch, 1, NULL, 0, NULL);
                }
            } else if (evs[i].filter == EVFILT_READ) {
                int closed = 0;
                int read_err = 0;
                int parse_err = 0;
                while (1) {
                    if (c->recv_len >= sizeof(c->rbuf)) {
                        closed = 1;
                        read_err = 1;
                        break;
                    }
                    ssize_t nr = read(c->fd, c->rbuf + c->recv_len, sizeof(c->rbuf) - c->recv_len);
                    if (nr > 0) {
                        c->recv_len += (size_t)nr;
                    } else if (nr == 0) {
                        closed = 1;
                        break;
                    } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
                        break;
                    } else {
                        closed = 1;
                        read_err = 1;
                        break;
                    }
                }

                // Parse all completed responses in buffer
                size_t off = 0;
                while (off < c->recv_len) {
                    size_t cons = 0;
                    int pr = parse_one_response(c->rbuf + off, c->recv_len - off, &cons,
                                                w->expect_sub, w->expect_sub_len, w->expect_status);
                    if (pr == 0) break;
                    if (pr < 0) {
                        w->err_reqs++;
                        parse_err = 1;
                        closed = 1;
                        break;
                    }
                    off += cons;
                    c->inflight--;
                    if (t >= w->warm_end_ns && t < w->run_end_ns) {
                        w->ok_reqs++;
                        if (c->inflight == 0) {
                            uint64_t us = (t - c->req_start_ns) / 1000ULL;
                            if (us >= HIST_BUCKETS) us = HIST_BUCKETS;
                            w->hist[us]++;
                        }
                    }
                }
                if (off > 0) {
                    memmove(c->rbuf, c->rbuf + off, c->recv_len - off);
                    c->recv_len -= off;
                }

                if (closed) {
                    if (!parse_err && (read_err || c->inflight > 0 || c->recv_len > 0)) {
                        w->err_reqs += (c->inflight > 0) ? (uint64_t)c->inflight : 1ULL;
                    }
                    close(c->fd);
                    c->fd = connect_one(w->port);
                    if (c->fd >= 0) {
                        c->send_off = 0; c->recv_len = 0; c->inflight = w->depth; c->req_start_ns = t;
                        struct kevent ch[2];
                        EV_SET(&ch[0], c->fd, EVFILT_READ, EV_ADD | EV_ENABLE, 0, 0, c);
                        EV_SET(&ch[1], c->fd, EVFILT_WRITE, EV_ADD | EV_ENABLE, 0, 0, c);
                        kevent(kq, ch, 2, NULL, 0, NULL);
                    } else {
                        w->err_reqs++;
                    }
                } else if (c->inflight <= 0 && t < w->run_end_ns) {
                    // Send next batch immediately!
                    c->send_off = 0;
                    c->inflight = w->depth;
                    c->req_start_ns = t;
                    int write_err = 0;
                    while (c->send_off < w->req_batch_len) {
                        ssize_t nw = write(c->fd, w->req_batch + c->send_off, w->req_batch_len - c->send_off);
                        if (nw > 0) {
                            c->send_off += (size_t)nw;
                        } else if (nw < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
                            break;
                        } else {
                            write_err = 1;
                            break;
                        }
                    }
                    if (write_err) {
                        w->err_reqs++;
                        close(c->fd);
                        c->fd = connect_one(w->port);
                        if (c->fd >= 0) {
                            c->send_off = 0; c->recv_len = 0; c->inflight = w->depth; c->req_start_ns = t;
                            struct kevent ch[2];
                            EV_SET(&ch[0], c->fd, EVFILT_READ, EV_ADD | EV_ENABLE, 0, 0, c);
                            EV_SET(&ch[1], c->fd, EVFILT_WRITE, EV_ADD | EV_ENABLE, 0, 0, c);
                            kevent(kq, ch, 2, NULL, 0, NULL);
                        } else {
                            w->err_reqs++;
                        }
                    } else if (c->send_off < w->req_batch_len) {
                        struct kevent ch;
                        EV_SET(&ch, c->fd, EVFILT_WRITE, EV_ENABLE, 0, 0, c);
                        kevent(kq, &ch, 1, NULL, 0, NULL);
                    }
                }
            }
        }
    }

    for (int i = 0; i < w->nconns; i++) {
        if (conns[i].fd >= 0) close(conns[i].fd);
    }
    free(conns);
    close(kq);
    return NULL;
}

int main(int argc, char **argv) {
    signal(SIGPIPE, SIG_IGN);
    if (argc < 9) {
        fprintf(stderr, "usage: load_http port threads conns depth warm_ms dur_ms req_file expect_sub [expect_status]\n");
        return 2;
    }
    int port = atoi(argv[1]);
    int nthreads = atoi(argv[2]);
    int total_conns = atoi(argv[3]);
    int depth = atoi(argv[4]);
    int warm_ms = atoi(argv[5]);
    int dur_ms = atoi(argv[6]);
    const char *req_file = argv[7];
    const char *expect_sub = argv[8];
    const char *explicit_status = (argc >= 10) ? argv[9] : NULL;

    FILE *fp = fopen(req_file, "rb");
    if (!fp) { perror("fopen"); return 2; }
    fseek(fp, 0, SEEK_END);
    long fsz = ftell(fp);
    fseek(fp, 0, SEEK_SET);
    char *single = malloc((size_t)fsz);
    if (fread(single, 1, (size_t)fsz, fp) != (size_t)fsz) return 2;
    fclose(fp);

    const char *exp_status = explicit_status ? explicit_status
        : ((fsz >= 5 && memcmp(single, "POST ", 5) == 0) ? "201" : "200");

    size_t batch_len = (size_t)fsz * (size_t)depth;
    char *batch = malloc(batch_len);
    for (int d = 0; d < depth; d++) {
        memcpy(batch + d * (size_t)fsz, single, (size_t)fsz);
    }
    free(single);

    uint64_t t0 = now_ns();
    uint64_t warm_end = t0 + (uint64_t)warm_ms * 1000000ULL;
    uint64_t run_end = warm_end + (uint64_t)dur_ms * 1000000ULL;

    pthread_t *ths = calloc((size_t)nthreads, sizeof(pthread_t));
    Worker *ws = calloc((size_t)nthreads, sizeof(Worker));
    int base_c = total_conns / nthreads;
    int rem_c = total_conns % nthreads;
    for (int i = 0; i < nthreads; i++) {
        ws[i].port = port;
        ws[i].nconns = base_c + (i < rem_c ? 1 : 0);
        ws[i].depth = depth;
        ws[i].warm_end_ns = warm_end;
        ws[i].run_end_ns = run_end;
        ws[i].req_batch = batch;
        ws[i].req_batch_len = batch_len;
        ws[i].expect_sub = expect_sub;
        ws[i].expect_sub_len = strlen(expect_sub);
        memcpy(ws[i].expect_status, exp_status, 3);
        ws[i].expect_status[3] = '\0';
        ws[i].hist = calloc(HIST_SIZE, sizeof(uint64_t));
        pthread_create(&ths[i], NULL, worker_fn, &ws[i]);
    }

    uint64_t total_ok = 0, total_err = 0;
    uint64_t *all_h = calloc(HIST_SIZE, sizeof(uint64_t));
    uint64_t h_total = 0;
    for (int i = 0; i < nthreads; i++) {
        pthread_join(ths[i], NULL);
        total_ok += ws[i].ok_reqs;
        total_err += ws[i].err_reqs;
        for (int b = 0; b < HIST_SIZE; b++) {
            all_h[b] += ws[i].hist[b];
            h_total += ws[i].hist[b];
        }
        free(ws[i].hist);
    }

    double secs = (double)dur_ms / 1000.0;
    uint64_t overflow_cnt = all_h[HIST_BUCKETS];
    if (h_total == 0) {
        printf("{\"ok\":%llu,\"err\":%llu,\"rps\":%.1f,\"p50_us\":null,\"p99_us\":null,\"p50_capped\":false,\"p99_capped\":false,\"overflow_count\":0}\n",
               (unsigned long long)total_ok,
               (unsigned long long)total_err,
               (double)total_ok / secs);
    } else {
        uint64_t p50 = 0, p99 = 0, acc = 0;
        int found50 = 0, found99 = 0;
        uint64_t t50 = (h_total * 50 + 99) / 100;
        uint64_t t99 = (h_total * 99 + 99) / 100;
        if (t50 == 0) t50 = 1;
        if (t99 == 0) t99 = 1;
        for (int b = 0; b < HIST_SIZE; b++) {
            acc += all_h[b];
            if (!found50 && acc >= t50) { p50 = (uint64_t)b; found50 = 1; }
            if (!found99 && acc >= t99) { p99 = (uint64_t)b; found99 = 1; }
        }
        int p50_capped = (p50 >= HIST_BUCKETS);
        int p99_capped = (p99 >= HIST_BUCKETS);
        printf("{\"ok\":%llu,\"err\":%llu,\"rps\":%.1f,\"p50_us\":%llu,\"p99_us\":%llu,\"p50_capped\":%s,\"p99_capped\":%s,\"overflow_count\":%llu}\n",
               (unsigned long long)total_ok,
               (unsigned long long)total_err,
               (double)total_ok / secs,
               (unsigned long long)p50,
               (unsigned long long)p99,
               p50_capped ? "true" : "false",
               p99_capped ? "true" : "false",
               (unsigned long long)overflow_cnt);
    }

    free(all_h);
    free(ws);
    free(ths);
    free(batch);
    return (total_err > 0 || total_ok == 0) ? 1 : 0;
}
