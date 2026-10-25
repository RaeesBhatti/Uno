# Uno Todo — fine-grained web target

A transactional, resumable browser app using `packages/web/browser/reactive.uno`, ordered `Dict`
repetitions, `packages/web/browser/app.uno`, and `packages/web/browser/ui.uno`.

From the repository root:

```sh
./bin/uno build examples/todo/main.uno --target web --out examples/todo/build
npm ci --prefix packages/dev
node packages/dev/cli.mjs "$PWD/examples/todo/build/uno-web.json" "$PWD/examples/todo/dist" main.mjs es2022
node examples/todo/generate-index.mjs
cd examples/todo
python3 -m http.server 8766
```

The web target and output directory are explicit here. Omitting build options
selects native output in `dist`; malformed or duplicate options fail before
writing. Use `--` before source paths that start with a dash.

Then open <http://127.0.0.1:8766/>. The small Node build step executes the
compiled Uno `renderSsr` export and writes a complete `index.html`; Node is not
part of the deployed application. The optional assembler resolves the package framework and its host shims from
the checked manifest. The deployed bundle contains portable `uno:*` modules,
`web:*` host capabilities, and one portable runtime identity.

`view` runs once to render the server document and once to bind the client.
Signals track the fields read by individual text, attribute, and property
bindings. Existing SSR DOM is structurally validated and resumed in place.
Todo rows are keyed by the ordered `Dict`, so toggle, insert, removal, and
movement retain unrelated DOM nodes.

The server and browser share an explicit `Codec<String, Model>` built from
`uno:schema` and `uno:json`. The wire state contains a validated ordered todo
list; private `Dict` internals and runtime constructor tags are never serialized.
Missing fields, unknown fields, incorrect types, duplicate ids, and ids outside
`nextId` are rejected before the browser creates a store or attaches bindings.
Resume errors preserve the SSR DOM and fail explicitly; there is no initial-state
fallback. `renderSsr` returns a `Result`, and the generator checks it before writing.
