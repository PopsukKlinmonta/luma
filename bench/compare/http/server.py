#!/usr/bin/env python3
import socket
import sys

RESP = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: close\r\n\r\nHello Luma\n"


def main() -> None:
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 18956
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    srv.bind(("127.0.0.1", port))
    srv.listen(128)
    while True:
        cli, _ = srv.accept()
        cli.recv(1024)
        cli.sendall(RESP)
        cli.close()


if __name__ == "__main__":
    main()
