#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <signal.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#ifdef COALESCE_CLOSE
#define RESPONSE_FLAGS MSG_MORE
#else
#define RESPONSE_FLAGS 0
#endif

static const char RESP[] =
    "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: close\r\n\r\nHello Luma\n";

static void *serve(void *arg) {
    int srv = *(const int *)arg;
    char buf[1024];
    for (;;) {
        int cli = accept(srv, NULL, NULL);
        if (cli >= 0) {
            ssize_t n = recv(cli, buf, sizeof(buf), 0);
            (void)n;
            ssize_t s = send(cli, RESP, sizeof(RESP) - 1, RESPONSE_FLAGS);
            (void)s;
            close(cli);
        }
    }
    return NULL;
}

int main(int argc, char **argv) {
    signal(SIGPIPE, SIG_IGN);
    int port = (argc > 1) ? atoi(argv[1]) : 18952;
    int srv = socket(AF_INET, SOCK_STREAM, 0);
    if (srv < 0) return 1;
    int one = 1;
    setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    setsockopt(srv, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr);

    if (bind(srv, (struct sockaddr *)&addr, sizeof(addr)) < 0) return 1;
    if (listen(srv, 128) < 0) return 1;

    int workers = argc > 2 ? atoi(argv[2]) : 1;
    if (workers < 1 || workers > 128) return 1;
    for (int i = 1; i < workers; i++) {
        pthread_t thread;
        if (pthread_create(&thread, NULL, serve, &srv) != 0) return 1;
    }
    serve(&srv);
    return 0;
}
