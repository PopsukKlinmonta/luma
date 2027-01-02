# HTTP examples

## Local handlers

For a local API, use the [http package](https://github.com/luma-lang/library/tree/main/network/http).
The full compiler can install it by name starting with Luma 0.10.11.

```sh
luma new echo
cd echo
luma install http
```

Replace `src/main.lm` with this handler and run `luma run`.

```ts
import { serve, text, notFound } from "http";
import * as os from "os";

os.exit(serve(8080, (req) => {
    if (req.method == "POST" && req.path == "/echo") {
        return text(req.body);
    }
    return notFound();
}));
```

Try `curl --data 'Hello' http://127.0.0.1:8080/echo` from another shell.
The server binds to loopback, handles one client at a time and closes
each connection after the response. POST accepts UTF-8 bodies up to 64 KiB.
GET, HEAD and OPTIONS take no body.

From [http 0.2.0](https://github.com/luma-lang/library/tree/cff73056cc31e60ccb99e900d81484305c3407d6/network/http),
OPTIONS reaches the handler. A browser can send this method before a
cross-origin request. Check `req.method` before changing state. The example
above only echoes POST requests.

To read a request header, import `header` and call `header(req, "X-Request-Id")`.
To set a response header, import `withHeader` and return
`withHeader(text(req.body), "Cache-Control", "no-store")` from the POST branch.
Use the examples below to explore persistent connections and multiple workers on Linux.

## Linux workers

Use a compiler built from `main` to run these examples on loopback.
The [HTTP/1.1 server](../../examples/http_fast/main.lm) and
[multi-protocol server](../../examples/http_multi/main.lm) accept a port
and a worker count. The defaults are 8080 and one worker. With multiple
workers, the processes share a listener and keep separate event queues.

```sh
./build/luma build --release examples/http_multi/main.lm -o /tmp/http_multi
/tmp/http_multi 8080 1
```

From another terminal, try the three GET routes. The HTTP/2 commands
require a curl build with HTTP/2 support.

```sh
curl http://127.0.0.1:8080/
curl --http2-prior-knowledge http://127.0.0.1:8080/json
curl --http2-prior-knowledge http://127.0.0.1:8080/id/42069
```

## Real-world API example (`http_realworld`)

The [API server example](../../examples/http_realworld/main.lm) uses the shared
router in [api.lm](api.lm) over HTTP/1.1 and cleartext HTTP/2 (`h2c`), plus an
experimental cleartext UDP packet handler on the same port. It accepts `[port]`
and `[workers]` (defaulting to `8080` and `1`, up to `64` workers):

```sh
./build/luma build --release examples/http_realworld/main.lm -o /tmp/http_realworld
/tmp/http_realworld 8080 1
```

Routes:

- `GET /health` — returns `{"status":"ok","service":"api","version":1}`.
- `GET /api/users/:id` (optional `?role=...` query parameter) — returns a JSON
  user record (`400` if `:id` is not a non-negative integer).
- `POST /api/orders` — parses a JSON body with `userId`, `qty` and `price` and
  returns `{"ok":true,"userId":...,"qty":...,"total":...}` (`400` on invalid
  input).

```sh
curl http://127.0.0.1:8080/health
curl 'http://127.0.0.1:8080/api/users/42?role=admin'
curl -X POST -H 'Content-Type: application/json' \
  --data '{"userId":42,"qty":3,"price":25}' \
  http://127.0.0.1:8080/api/orders
```

Limits:

- Each connection carries at most `2048` bytes of an unfinished request or
  partial HTTP/2 frame across reads (up to `512` concurrent descriptors;
  pooled HTTP/2 streams allow up to `32` pending streams with `256`-byte paths
  and `32768`-byte bodies).
- Its UDP packet handler (`processH3ApiAt`) is a cleartext experiment that
  reuses QUIC/QPACK framing without a QUIC handshake, TLS, or packet
  encryption. A standard HTTP/3 client cannot connect to the UDP port.

## Scope

- Both examples support HTTP/1.1 GETs with no body. They reuse static replies
  for `/` and `/json` and echo the ID in `/id/42069`. A pipeline can mix these
  paths. A `close` token in the Connection field ends the pipeline after the
  server sends that reply. Each connection can carry up to 512 bytes of an
  incomplete request across reads.
- [server.lm](server.lm) recognizes the HTTP/2 connection preface and calls
  [http2.lm](http2.lm) for cleartext HTTP/2 (h2c) frames and HPACK headers.
- [http3.lm](http3.lm) is a cleartext UDP experiment with QUIC packet framing
  and QPACK fields. It lacks the QUIC handshake, TLS and packet protection
  required by an HTTP/3 client.

Keep these examples on loopback. They implement a subset of HTTP for
testing and benchmarking.
