# Ono support in Zed

Full language support is delivered as:

| Piece | Location |
|-------|----------|
| Tree-sitter grammar | `tree-sitter-ono/` |
| Language server | `ono lsp` (selfhosted; `src/pipeline.ono`) |
| Zed extension | `zed-extension/` |
| `.ono` file icon | `zed-extension/icons/ono.svg` + `icon_themes/ono.json` |

**Query source of truth:** `tree-sitter-ono/queries/*.scm` — keep
`zed-extension/languages/ono/` copies identical (except extension-only
`overrides.scm` / `config.toml`; `injections.scm` may exist in both).

## Install (dev)

1. Ensure a selfhosted compiler seed:

```bash
cd /path/to/Ono
export PATH="$PWD/bin:$PATH"
# optional install to ~/.local/bin:
./tools/install.ono
# optional explicit override for GUI Zed:
# export ONO_LSP_PATH="$(pwd)/bin/ono"
ono version
```

2. In Zed: **Extensions → Install Dev Extension** → select `zed-extension/`.

3. Open a `.ono` file or an extensionless script whose first line invokes Ono
   (for example, `#!/usr/bin/env ono`). Highlighting uses Tree-sitter;
   diagnostics/format use `ono lsp`.

### Binary discovery order

The extension resolves `ono` as:

1. `ONO_LSP_PATH` (must be an existing file)
2. `worktree.which("ono")`
3. `$HOME/.local/bin/ono` (`./tools/install.ono` default)
4. Walk up from the worktree root for `bin/ono`
5. `/usr/local/bin/ono`, `/opt/homebrew/bin/ono`

macOS GUI apps often miss shell `PATH`. Prefer launching Zed from a terminal
(`zed .`), installing to `~/.local/bin`, or setting `ONO_LSP_PATH`.

The extension sets `ONO_STACK_SIZE=268435456` on the language server process
(unless already set) so larger buffers typecheck reliably.

## Features

### Tree-sitter (editor structure)

- Syntax highlighting, brackets, indents, outline, textobjects, locals
- Extensionless shebang-script detection; the shebang is highlighted as a
  comment and preserved by format document
- Multi-line continuations (pipes, ADT `|`, match arms) — corpus-tested in
  `tree-sitter-ono/`

### LSP (`ono lsp`)

- **Diagnostics** on open/change (buffer text preferred; else on-disk path)
- **Format document** (full-document `formatSource`)
- Hover and definition for declarations, local bindings, constructors, open
  buffers, imports, and source-backed standard-library modules
- Scope/type-aware completion, labeled signature help, symbols and highlights
- Open-workspace references/rename, conservative quick fixes, AST-refined
  semantic tokens, and versioned cross-file diagnostics

See [ono-lsp.md](./ono-lsp.md) for the capability matrix.

### After language changes

```bash
export PATH="$PWD/bin:$PATH"
./tools/build-all.ono            # compiler + grammar/query + extension WASMs
# Zed: reinstall dev extension + language server restart
```

`build-all.ono` creates an ignored snapshot repository from the current grammar
sources and pins `extension.toml` automatically, so committing the nested
grammar first is not required for local development.

Grammar WASM (`zed-extension/grammars/ono.wasm`) is the Tree-sitter parser —
**not** `extension.wasm` (Rust LSP bridge). Shipping new queries or nodes
without refreshing the parser WASM breaks highlighting.

## Smoke tests

```bash
export PATH="$PWD/bin:$PATH"

# Grammar
cd tree-sitter-ono && npx tree-sitter test

# Keep queries in sync (should be silent)
for f in highlights brackets indents locals outline textobjects; do
  diff -q tree-sitter-ono/queries/$f.scm zed-extension/languages/ono/$f.scm
done

# LSP diagnostics gate
./tools/lsp-smoke.ono ./bin/ono
./tools/lsp-parity-client.ono ./bin/ono

# Extension typecheck (optional)
cd zed-extension && cargo check --target wasm32-wasip2
```

## Known gaps

- Grammar models §2.4 *continuation* more liberally than the compiler in some
  statement-adjacent forms (see `tree-sitter-ono/grammar.js` header).
- The LSP indexes open buffers and their source-backed imports, not every
  unrelated file on disk persistently.
- No debugger or test-runner integration.
- Extension grammar `rev` must be bumped after grammar **parser** commits.
- Publishing to the Zed extension gallery is intentionally out of scope for now.
