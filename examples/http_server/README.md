# HTTP/1.1 server example

A production-minded **HTTP/1.1 subset** demo with **static files**:

- **TCP** in `nodejs:net` (`listen` / `read` / `write` / `end` / `destroy`)
- **Read-only files** in `nodejs:fs` (`entry` / `readText`)
- **Request framing, parse, routing, response formatting** pure Ono in `http.ono`
- **Path safety + content types** pure Ono in `static.ono`
- **Request-target / path / query** via pure Ono WHATWG URL subset (`lib/url`)
- **Buffering** pure Ono (`buf: String` parameters in an async serve loop)

## Run

From the **monorepo root** (so `examples/http_server/public` resolves):

```bash
ono build examples/http_server/main.ono --out /tmp/ono-http11
node runtime/run_main.mjs /tmp/ono-http11/main.mjs
# → http://127.0.0.1:8788
```

| Method   | Path              | Response                                      |
|----------|-------------------|-----------------------------------------------|
| GET/HEAD | `/`               | `public/index.html` (directory index)         |
| GET/HEAD | `/hello.txt`      | static file from disk                         |
| GET/HEAD | `/nested/note.txt`| nested static file                            |
| GET/HEAD | `/health`         | app route `ok\n` (not a file)                 |
| POST     | `/echo`           | request body as `text/plain`                  |
| OPTIONS  | any               | `204` + `Allow`                               |
| GET      | `/../…`           | **403** (path traversal blocked in Ono)       |

Site root: `examples/http_server/public` (see `static.siteRoot`).

## Supported (HTTP/1.1 subset)

- Request line: `METHOD SP request-target SP HTTP/1.0|HTTP/1.1`
- Methods: GET, HEAD, POST, PUT, DELETE, OPTIONS, PATCH (others → 400)
- Header fields, Host required for HTTP/1.1, Content-Length framing
- Connection close / keep-alive, pipelining leftovers
- HEAD: empty body, Content-Length of would-be body
- Limits: 8 KiB headers, 1 MiB body; TE → 501; bad version → 505

## Architecture

```
nodejs:net     TCP only
nodejs:fs      entry + readText (UTF-8 whole file)
file:./http    pure protocol
file:./static  path sanitize + MIME + fs → Response
lib/url        request-target
main.ono       listen + async serve loop
```

Node is used only for sockets and filesystem reads. Path join, `..` rejection,
and content types are pure Ono.

## Not supported

- Write/upload, directory listings, range requests, binary streaming
- HTTP/2, TLS, chunked bodies, live wall clock (`Date` placeholder)
