# HTTP/1.1 server example

A production-minded **HTTP/1.1 subset** demo:

- **TCP** in `nodejs:net` (listen / data / write / end only)
- **Dumb string buffer + wall clock** in app-local `file:./io` (extern)
- **Request framing, parse, routing, response formatting** pure Ono in `http.ono`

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

- Request line: `METHOD SP origin-form SP HTTP/1.0|HTTP/1.1`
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
- Absolute-form / authority-form request-targets (only origin-form and `*`)
- Trailers, Expect/100-continue, range requests
- Multipart, compressed bodies, caching semantics
- Perfect binary/octet fidelity: framing uses **UTF-8 string length** as a body
  size approximation (document for demos; not a binary HTTP stack)
- Live clock in pure Ono: `Date` comes from app-local `io.httpDate()` (`toUTCString`)

## Architecture

**Hard rule:** all protocol/application logic lives in Ono. Node is used only for
TCP listen/accept/write/end/destroy (`nodejs:net`), and — via an example-local
extern — socket `data` events, a dumb string buffer driven by pure `step(buffer)`,
and wall-clock `httpDate()`.

```
nodejs:net          TCP only (listen / onData / write / end / close / port)
file:./io           app extern: onBufferStep + httpDate (no HTTP parse)
file:./http         pure HTTP/1.1 feed/parse/route/format
main.ono            wire: io.onBufferStep → http.feed → BufferStep.Respond
```

```
client ──TCP──► net.listen / Socket
                     │
                     ▼
              io_shim.onBufferStep  ──step(buf)──► main.onBuf
                     ▲                                    │
                     │ BufferStep                         ▼
                     │                              http.feed
                     │                                 │
                     │                    NeedMore / Message / Reject / Kill
                     │                                 │
                     │                    parse / handle / format
                     │                                 │
                     └──── write / end / destroy ◄── BufferStep
```

`nodejs:net` never parses Content-Length, Transfer-Encoding, Host, methods,
versions, keep-alive policy, or status lines. App-local `io` only:

1. Appends the chunk to a string buffer
2. Calls `step(buf)` until `Wait`
3. On `Respond`: write bytes, drop `consume` chars, maybe end
4. On `Close` / `Die`: end / destroy

See ruling **R-HTTP11-1** in `DECISIONS.md`.
