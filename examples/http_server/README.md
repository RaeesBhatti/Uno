# HTTP/1.1 server example

A production-minded **HTTP/1.1 subset** demo:

- **TCP** in `nodejs:net` (`listen` / `read` / `write` / `end` / `destroy`)
- **Request framing, parse, routing, response formatting** pure Ono in `http.ono`
- **Request-target / path / query** via pure Ono WHATWG URL subset (`lib/url`)
- **Buffering** pure Ono (`buf: String` parameters in an async `serveConn` loop)

## Run

```bash
ono build examples/http_server/main.ono --out /tmp/ono-http11
node runtime/run_main.mjs /tmp/ono-http11/main.mjs
# → http://127.0.0.1:8788
```

Routes:

| Method   | Path     | Response                          |
|----------|----------|-----------------------------------|
| GET/HEAD | `/`      | JSON service ok                   |
| GET/HEAD | `/health`| `ok\n`                            |
| GET/HEAD | `/hello` | `hello from Ono\n`                |
| POST     | `/echo`  | request body as `text/plain`     |
| OPTIONS  | `*` / any| `204` + `Allow`                   |

## Supported (HTTP/1.1 subset)

- Request line: `METHOD SP request-target SP HTTP/1.0|HTTP/1.1`
  (`origin-form`, absolute-form, or `*`; parsed by `lib/url`)
- Methods: GET, HEAD, POST, PUT, DELETE, OPTIONS, PATCH (others → 400)
- Header fields: `name: value`, case-insensitive lookup
- Header block terminated by `CRLF CRLF`
- **Host required** for HTTP/1.1 (400 if missing); optional for 1.0
- **Content-Length** body framing (decided entirely in Ono `http.feed`)
- **Connection** `close` / `keep-alive` policy:
  - HTTP/1.1 default keep-alive
  - HTTP/1.0 default close unless `Connection: keep-alive`
- Multiple requests per TCP connection (keep-alive / pipelining leftovers)
- Response status line `HTTP/1.1 code reason`
- Response headers: `Date`, `Connection`, `Content-Length`, `Content-Type` when body
- **HEAD**: same headers as GET including Content-Length of would-be body; empty body
- Query string stripped for routing (`/health?x=1` → path `/health`)
- Limits: max header block 8 KiB, max body 1 MiB (Ono returns `Kill` → socket destroy)
- Transfer-Encoding present → **501 Not Implemented** (headers-only delivery)
- Unsupported version → **505**

## Not supported

- HTTP/2, TLS, WebSocket upgrade
- Chunked request/response bodies (TE rejected)
- Authority-form request-targets (origin-form, absolute-form, and `*` are accepted)
- Trailers, Expect/100-continue, range requests
- Multipart, compressed bodies, caching semantics
- Perfect binary/octet fidelity: framing uses **UTF-8 string length** as a body
  size approximation (document for demos; not a binary HTTP stack)
- Live wall clock: `Date` is a fixed placeholder string in `main.ono` (no clock in net)

## Architecture

**Hard rule:** all protocol/application logic lives in Ono. Node is used only for
TCP listen/accept/read/write/end/destroy (`nodejs:net`). Pull-based `net.read`
returns `Task<Option<String>, NetError>`; main holds the buffer as pure parameters.

```
nodejs:net              TCP only (listen / onData / read / write / end / destroy / close / port)
file:./http.ono             pure HTTP/1.1 feed/parse/route/format
file:../../lib/url/url.ono  request-target → path + query (WHATWG subset)
main.ono                async serveConn(conn, buf): feed → await read | write | destroy
```

```
client ──TCP──► net.listen / Socket
                     │
                     ▼
              serveConn(conn, buf="")
                     │
                     ▼
                http.feed(buf)
                     │
        NeedMore / Message / Reject / Kill
                     │
        ┌────────────┼────────────────────┐
        │            │                    │
   await net.read   parse/handle       net.destroy
   append chunk     formatResponse
   recurse          net.write
                    dropPrefix / end
```

`nodejs:net` never parses Content-Length, Transfer-Encoding, Host, methods,
versions, keep-alive policy, or status lines. main only:

1. Calls pure `http.feed(buf)`
2. On `NeedMore`: `await net.read`, append, recurse with new `buf`
3. On `Message` / `Reject`: format, `net.write`, slice `consume`, recurse or end
4. On `Kill`: `net.destroy`

See ruling **R-HTTP11-1** in `DECISIONS.md`.
