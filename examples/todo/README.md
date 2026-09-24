# Uno Todo — fine-grained web target

A transactional, resumable browser app using `web:reactive`, ordered `Dict`
repetitions, `web:app`, and `web:ui`.

From the repository root:

```sh
./bin/uno build examples/todo/main.uno --target web --out examples/todo/dist
node examples/todo/generate-index.mjs
cd examples/todo
python3 -m http.server 8766
```

Then open <http://127.0.0.1:8766/>. The small Node build step executes the
compiled Uno `renderSsr` export and writes a complete `index.html`; Node is not
part of the deployed application. The emitted graph contains portable `uno:*`
modules, browser `web:*` modules, and the browser-safe runtime.

`view` runs once to render the server document and once to bind the client.
Signals track the fields read by individual text, attribute, and property
bindings. Existing SSR DOM is structurally validated and resumed in place.
Todo rows are keyed by the ordered `Dict`, so toggle, insert, removal, and
movement retain unrelated DOM nodes.
