# Uno support in Zed

Full language support is delivered as:

| Piece | Location |
|-------|----------|
| Tree-sitter grammar | `tree-sitter-uno/` |
| Language server | `uno lsp` (selfhosted; `src/pipeline.uno`) |
| Zed extension | `zed-extension/` |
| `.uno` file icon | `zed-extension/icons/uno.svg` + `icon_themes/uno.json` |

**Query source of truth:** `tree-sitter-uno/queries/*.scm` — keep
`zed-extension/languages/uno/` copies identical (except extension-only
`overrides.scm` / `config.toml`; `injections.scm` may exist in both).

## Install (dev)

1. Ensure a selfhosted compiler seed:

```bash
cd /path/to/Uno
export PATH="$PWD/bin:$PATH"
# optional install to ~/.local/bin:
./tools/install.uno
# optional explicit override for GUI Zed:
# export UNO_LSP_PATH="$(pwd)/bin/uno"
uno version
```

2. In Zed: **Extensions → Install Dev Extension** → select `zed-extension/`.

3. Open a `.uno` file or an extensionless script whose first line invokes Uno
   (for example, `#!/usr/bin/env uno`). Highlighting uses Tree-sitter;
   diagnostics/format use `uno lsp`.

### Binary discovery order

The extension resolves `uno` as:

1. `UNO_LSP_PATH` (must be an existing file)
2. `worktree.which("uno")`
3. `$HOME/.local/bin/uno` (`./tools/install.uno` default)
4. Walk up from the worktree root for `bin/uno`
5. `/usr/local/bin/uno`, `/opt/homebrew/bin/uno`

macOS GUI apps often miss shell `PATH`. Prefer launching Zed from a terminal
(`zed .`), installing to `~/.local/bin`, or setting `UNO_LSP_PATH`.

The extension sets `UNO_STACK_SIZE=268435456` on the language server process
(unless already set) so larger buffers typecheck reliably.

### Proof workspace configuration

The extension forwards its worktree LSP initialization options to `uno lsp`.
To enable proof diagnostics and goals, set all four roots explicitly in Zed
settings (use absolute paths for a GUI-launched server):

```json
{
  "lsp": {
    "uno": {
      "initialization_options": {
        "unoProof": {
          "entry": "/absolute/path/to/src/main.uno",
          "target": "posix",
          "laws": "/absolute/path/to/proofs/compiler.laws.uno",
          "proofs": "/absolute/path/to/proofs/compiler.proofs.uno"
        }
      }
    }
  }
}
```

Without `unoProof`, ordinary Uno LSP features remain available. A partial or
invalid proof configuration is an LSP initialization error, not an implicit
default. Restart the language server after changing these roots.

## Features

### Tree-sitter (editor structure)

- Syntax highlighting, brackets, indents, outline, textobjects, locals
- Extensionless shebang-script detection; the shebang is highlighted as a
  comment and preserved by format document
- Multi-line continuations (pipes, ADT `|`, match arms) — corpus-tested in
  `tree-sitter-uno/`
- `law` and `proof` declarations, proof matches/calculations, and qualified
  proof targets in highlighting and outline

### LSP (`uno lsp`)

- **Diagnostics** on open/change (buffer text preferred; else on-disk path)
- **Format document** (full-document `formatSource`)
- Hover and definition for declarations, local bindings, constructors, open
  buffers, imports, and source-backed standard-library modules
- Scope/type-aware completion, labeled signature help, symbols and highlights
- Open-workspace references/rename, conservative quick fixes, AST-refined
  semantic tokens, and versioned cross-file diagnostics
- With explicit `unoProof` configuration: proof failures in open buffers and
  expected goals/hypotheses on hover, checked against unsaved buffer overlays

See [uno-lsp.md](./uno-lsp.md) for the capability matrix.

### After language changes

```bash
export PATH="$PWD/bin:$PATH"
./tools/build-all.uno            # compiler + grammar/query + extension WASMs
# Zed: reinstall dev extension + language server restart
```

`build-all.uno` creates an ignored snapshot repository from the current grammar
sources and pins `extension.toml` automatically, so committing the nested
grammar first is not required for local development.

Grammar WASM (`zed-extension/grammars/uno.wasm`) is the Tree-sitter parser —
**not** `extension.wasm` (Rust LSP bridge). Shipping new queries or nodes
without refreshing the parser WASM breaks highlighting.

## Smoke tests

```bash
export PATH="$PWD/bin:$PATH"

# Grammar
cd tree-sitter-uno && npx tree-sitter test

# Keep queries in sync (should be silent)
for f in highlights brackets indents locals outline textobjects; do
  diff -q tree-sitter-uno/queries/$f.scm zed-extension/languages/uno/$f.scm
done

# LSP diagnostics gate
./tools/lsp-smoke.uno ./bin/uno
./tools/lsp-parity-client.uno ./bin/uno

# Extension typecheck (optional)
cd zed-extension && cargo check --target wasm32-wasip2
```

## Known gaps

- Grammar models §2.4 *continuation* more liberally than the compiler in some
  statement-adjacent forms (see `tree-sitter-uno/grammar.js` header).
- The LSP indexes open buffers and their source-backed imports, not every
  unrelated file on disk persistently.
- No debugger or test-runner integration.
- Extension grammar `rev` must be bumped after grammar **parser** commits.
- Publishing to the Zed extension gallery is intentionally out of scope for now.
