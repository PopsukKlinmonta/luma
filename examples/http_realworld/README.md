# Loopback JSON API example (`http_realworld`)

A loopback HTTP/1.1 and cleartext HTTP/2 (`h2c`) JSON API server backed by
[std/http/api.lm](../../std/http/api.lm), with an experimental cleartext UDP
packet handler on the same port.

## Build and run

```sh
./build/luma build --release examples/http_realworld/main.lm -o /tmp/http_realworld
/tmp/http_realworld 8080 1
```

Usage: `http_realworld [port] [workers]` (defaults: port `8080`, `1` worker;
valid ranges: `1..65535` and `1..64`).

## Routes

- `GET /health` — returns `200 OK` with `{"status":"ok","service":"api","version":1}`.
- `GET /api/users/:id[?role=...]` — returns `200 OK` with a JSON profile for
  numeric `:id` (default role `"user"`), or `400` for a non-numeric ID.
- `POST /api/orders` — parses JSON fields `userId`, `qty`, and `price`,
  returning `200 OK` with `{"ok":true,"userId":...,"qty":...,"total":...}`
  or `400` with `{"error":"invalid"}`.
- Any other path or method returns `404` with `{"error":"not_found"}`.

```sh
curl http://127.0.0.1:8080/health
curl 'http://127.0.0.1:8080/api/users/42?role=admin'
curl -X POST -d '{"userId":7,"qty":2,"price":5}' http://127.0.0.1:8080/api/orders
curl --http2-prior-knowledge http://127.0.0.1:8080/health
```

## Limits and scope

- Keep this example on loopback (`127.0.0.1`). It implements a subset of HTTP
  for testing and benchmarking, with no TLS or authentication.
- Each TCP connection can hold at most `2048` bytes of an unfinished request
  or frame across reads; larger partial requests close the connection.
- Concurrent HTTP/2 request bodies are pooled across up to `32` streams with a
  `32768`-byte body limit per stream.
- The UDP port runs an **experimental cleartext UDP packet handler** that
  exercises QUIC variable-length integers and QPACK framing without a QUIC
  handshake, TLS, or packet encryption. Standard HTTP/3 clients cannot connect
  to it.
