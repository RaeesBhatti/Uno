# Ono Todo — web target

A browser-only TEA example using `web:app` and `web:ui`.

From the repository root:

```sh
./bin/ono build examples/todo/main.ono --target web --out examples/todo/dist
cd examples/todo
python3 -m http.server 8766
```

Then open <http://127.0.0.1:8766/>. The emitted graph contains portable
`ono:*` modules, browser `web:*` modules, and the browser-safe runtime. It has
no server-side or Node.js dependency.
