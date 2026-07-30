# Ono support in Zed

Full language support is delivered as:

| Piece | Location |
|-------|----------|
| Tree-sitter grammar | `tree-sitter-ono/` |
| Language server | `ono lsp` (`src/lsp/`) |
| Zed extension | `zed-extension/` |
| `.ono` file icon | `zed-extension/icons/ono.svg` + `icon_themes/ono.json` |
| Design docs / refs | `.context/zed-ono/` |

**Query source of truth:** `tree-sitter-ono/queries/*.scm` — keep
`zed-extension/languages/ono/` copies identical (except extension-only
`injections.scm` / `overrides.scm` / `config.toml`).

## Install (dev)

1. Build the compiler:

```bash
cd /path/to/Ono
cargo build --release
export PATH="$PATH:$(pwd)/target/release"
# optional explicit override:
# export ONO_LSP_PATH="$(pwd)/target/release/ono"
```

2. In Zed: **Extensions → Install Dev Extension** → select `zed-extension/`.

3. Open a `.ono` file. Highlighting uses Tree-sitter; intelligence uses `ono lsp`.

### Binary discovery order

The extension resolves `ono` as:

1. `ONO_LSP_PATH` (must be an existing file)
2. `worktree.which("ono")`
3. `$HOME/.cargo/bin/ono`
4. Walk up from the worktree root for `target/release/ono` then `target/debug/ono`
5. `/usr/local/bin/ono`, `/opt/homebrew/bin/ono`

## Features

### Tree-sitter (editor structure)

- Syntax highlighting (keywords refined, constructors in value position, modules,
  builtins, pipes/calls)
- Brackets (incl. quotes with rainbow exclude), indents, outline, textobjects, locals
- Multi-line continuations: leading `|>` / `|?>`, leading-`|` ADT constructors,
  match arms across newlines (corpus-tested)

### LSP (`ono lsp`)

- Diagnostics (typecheck + parse/lex), multi-file via open buffers + on-disk imports
  (including platform packages under `lib/`)
- Import schemes: `ono:…` (stdlib), `nodejs:…` (platform), `file:./….ono` (user modules; extension required)
- Format document (`ono fmt` semantics)
- **Hover with type-at-position** (locals, params, match bindings, expressions —
  from the checker, not only top-level decls)
- Go-to-definition, document symbols
- Completion (keywords + locals), signature help
- References, rename (prepare + workspace edits)
- Code actions (conservative quick-fixes from clear diagnostic hints)
- Semantic tokens (full document)
- Document highlight (sibling `return` / `produce` / `if`–`else` chains, identifier reads/writes)

### After language changes

Prefer the full editor stack (compiler, queries, **grammar parser WASM**, extension):

```bash
./scripts/build-all.sh
# If grammar parser sources changed, also pin the nested repo rev:
cd tree-sitter-ono && git rev-parse HEAD   # → zed-extension/extension.toml [grammars.ono].rev
# Zed: reinstall dev extension + language server restart
```

`build-all` rebuilds `zed-extension/grammars/ono.wasm` (tree-sitter parser). That is
**not** the same file as `extension.wasm` (Rust LSP bridge). Shipping new queries
or nodes (e.g. `produce`) without refreshing the parser WASM breaks highlighting.

## Smoke tests

```bash
# Grammar
cd tree-sitter-ono && npx tree-sitter test

# Keep queries in sync (should be silent)
for f in highlights brackets indents locals outline textobjects; do
  diff -q tree-sitter-ono/queries/$f.scm zed-extension/languages/ono/$f.scm
done

# LSP handshake
BODY='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":null,"capabilities":{}}}'
LEN=$(printf %s "$BODY" | wc -c | tr -d ' ')
printf "Content-Length: %s\r\n\r\n%s" "$LEN" "$BODY" | ono lsp

# Compiler suite (includes LSP unit tests; currently 21 under lsp::)
cargo test --lib lsp
cargo test
```

## Known gaps

- Grammar models §2.4 *continuation* (pipes, ADT `|`, match arms) but not
  Keep-mode *termination* — statement-adjacent forms may parse more liberally
  than the compiler (see `tree-sitter-ono/grammar.js` header).
- No debugger or `ono test` runner integration in the editor.
- Extension grammar `rev` must be bumped after grammar **parser** commits
  (`cd tree-sitter-ono && git rev-parse HEAD`). Query-only changes live under
  `languages/ono/` (and should match `tree-sitter-ono/queries/`); reinstall or
  reload the dev extension after query edits.
- Publishing to the Zed extension gallery is intentionally out of scope for now.
