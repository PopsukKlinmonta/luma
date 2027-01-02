# Lumora API Example

An Express.js-style REST API built with [Lumora](https://github.com/luma-lang/lumora) supporting HTTP/1.1, HTTP/2 (h2c), and HTTP/3 on the same port.

## Install and Build

```sh
cd examples/lumora_api
luma install
luma build
```

For an optimized release build:

```sh
luma build --release
```

## Run

```sh
PORT=3000 ./build/debug/lumora_api
```

> **Note on multiple workers:** The `/api/users` store lives in memory inside each worker process. Use the default single worker when calling `/api/users` CRUD endpoints (`POST`, `PUT`, `DELETE`). Starting multiple workers (for example, `PORT=3000 ./build/debug/lumora_api --cores 4` or `WORKERS=4`) forks separate processes, and **each worker keeps its own independent user list** (useful only for stateless routes like `/health` or `/api/info`).
