# Ono Todo — resumable TEA + HTTP server

Pure **model + update + view + decode** on `ono:app`, served by a thin
**HTTP/1.1** loop (`nodejs:net` + pure `http.ono`).

**This is a teaching demo, not production fullstack.** No TLS, auth, persistence,
or multi-user model. SSR always renders `initial`; edits are client-only after
resume. Listen address is **loopback only** (`127.0.0.1`).

## Architecture

```
browser  ──GET /──►  server.ono  ──renderSsr(initial)──►  app.ssrMount + app JSX document
         ──GET /main.mjs, /std/*, /runtime/*──►  allowlisted client assets
         ──boot──►  app.resume  (model from #ono-state if valid; else repaint)
```

| Piece | Role |
|-------|------|
| `main.ono` | TEA app + `boot` / JSX `document` + `renderSsr` / CLI `main` |
| `server.ono` | TCP listen on 127.0.0.1 + HTTP loop + todo-only routes |
| `ono:app` | Resume wire VNodes (`ssrMount` / `resume`) — no document shell |
| `http_server/http.ono` | pure protocol |
| `http_server/static.ono` | safe paths + MIME (incl. `.mjs`) |

## Run (full stack)

From the **monorepo root**:

```bash
ono build examples/todo/server.ono --out examples/todo/dist
node lib/runtime/run_main.mjs examples/todo/dist/server.mjs
# → http://127.0.0.1:8790/
```

| Method | Path | Response |
|--------|------|----------|
| GET | `/`, `/index.html` | Live SSR HTML (`renderSsr(initial)` + `#ono-state` + boot) |
| GET | `/main.mjs`, `/std/*`, `/runtime/*` | Allowlisted client ESM |
| GET | `/health` | `ok` |
| POST | `*` | `405` (no echo endpoint) |

Open `/` — **2 open** todos, interact without re-init paint when state is valid.

## CLI-only SSR (no server)

```bash
ono build examples/todo/main.ono --out examples/todo/dist
node lib/runtime/run_main.mjs examples/todo/dist/main.mjs
# prints resumable HTML (scripted history: add + toggle)
```

## Resume contract (R-APP-RESUME)

1. Server renders `view(model)` into `#app` with `data-ono-ssr="1"`.
2. Model JSON in `<script type="application/ono-state" id="ono-state">`.
3. Client `boot("#app")` → `app.resume`: restore model; **skip first paint only if
   state decodes**; corrupt/missing state logs and repaints from `initial`.
4. First message → `update` + paint.
