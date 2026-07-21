# Ono support in Zed

Full language support is delivered as:

| Piece | Location |
|-------|----------|
| Tree-sitter grammar | `tree-sitter-ono/` |
| Language server | `ono lsp` (`src/lsp/`) |
| Zed extension | `zed-extension/` |
| Design docs / refs | `.context/zed-ono/` |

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
- Syntax highlighting, brackets, indents, outline, textobjects, locals, overrides
- Multi-line continuations: leading `|>` / `|?>`, leading-`|` ADT constructors, match arms across newlines (corpus-tested)

### LSP (`ono lsp`)
- Diagnostics (typecheck + parse/lex), multi-file via open buffers + on-disk imports
- Format document (`ono fmt` semantics)
- Hover, go-to-definition, document symbols
- Completion (keywords + locals), signature help
- References, rename (prepare + workspace edits)
- Code actions (conservative quick-fixes from clear diagnostic hints)
- Semantic tokens (full document)

## Smoke tests

```bash
# Grammar
cd tree-sitter-ono && npx tree-sitter test

# LSP handshake
BODY='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":null,"capabilities":{}}}'
LEN=$(printf %s "$BODY" | wc -c | tr -d ' ')
printf "Content-Length: %s\r\n\r\n%s" "$LEN" "$BODY" | ono lsp

# Compiler suite (includes 16 LSP unit tests)
cargo test --lib lsp
cargo test
```

## Known gaps
- Grammar models §2.4 *continuation* (pipes, ADT `|`, match arms) but not Keep-mode *termination* — statement-adjacent forms may parse more liberally than the compiler (see `tree-sitter-ono/grammar.js` header).
- No debugger / test runner integration (await M6 / `ono test`).
- Extension grammar `rev` must be bumped after grammar commits (`cd tree-sitter-ono && git rev-parse HEAD`).
- Publishing to the Zed extension gallery is intentionally out of scope for now.
