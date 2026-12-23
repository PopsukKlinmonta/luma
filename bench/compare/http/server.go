package main

import (
	"net"
	"os"
)

var resp = []byte("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: close\r\n\r\nHello Luma\n")

func main() {
	port := "18954"
	if len(os.Args) > 1 {
		port = os.Args[1]
	}
	concurrent := len(os.Args) > 2 && os.Args[2] == "--concurrent"
	ln, err := net.Listen("tcp", "127.0.0.1:"+port)
	if err != nil {
		os.Exit(1)
	}
	if concurrent {
		for {
			conn, err := ln.Accept()
			if err != nil {
				continue
			}
			go func(c net.Conn) {
				var buf [1024]byte
				_, _ = c.Read(buf[:])
				_, _ = c.Write(resp)
				_ = c.Close()
			}(conn)
		}
	} else {
		var buf [1024]byte
		for {
			conn, err := ln.Accept()
			if err != nil {
				continue
			}
			_, _ = conn.Read(buf[:])
			_, _ = conn.Write(resp)
			_ = conn.Close()
		}
	}
}
