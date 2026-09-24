# Uno — Zed extension

Language support for [Uno](https://github.com/uno-lang/uno) in [Zed](https://zed.dev/):

- Tree-sitter syntax highlighting, brackets, indents, outline, textobjects
- `.uno` files and extensionless scripts with a Uno shebang
- Language server via the selfhosted **`uno lsp`**
- File icon for `.uno` sources (icon theme **Uno**)

## Prerequisites

1. **Rust** (via [rustup](https://rustup.rs/)) — Zed compiles the extension bridge
   to WebAssembly (`wasm32-wasip2`). This is **only** the Zed host glue, not the
   Uno compiler.
2. **Selfhosted Uno** with the `lsp` subcommand (`bin/uno`).

```bash
# From the Uno monorepo root:
export PATH="$PWD/bin:$PATH"
./tools/install.uno          # → ~/.local/bin/uno (optional)

# Or point Zed at the seed explicitly:
export UNO_LSP_PATH="$(pwd)/bin/uno"
```

Verify:

```bash
which uno
uno version
# starts stdio LSP (EOF or exit to stop):
# printf '...' | uno lsp
```

## Binary discovery

The extension resolves `uno` in this order (first hit wins):

1. **`UNO_LSP_PATH`** — if set and points at an existing file
2. **`worktree.which("uno")`** — worktree / shell `PATH`
3. **`$HOME/.local/bin/uno`** — `./tools/install.uno` default
4. **Walk up from the worktree root** for `bin/uno`
5. **`/usr/local/bin/uno`**, **`/opt/homebrew/bin/uno`**

macOS GUI apps often miss shell `PATH`. Prefer launching Zed from a terminal
(`zed .`), installing to `~/.local/bin`, or setting `UNO_LSP_PATH`.

## Install as a Dev Extension

1. Open Zed.
2. Open the Extensions view (`zed: extensions`).
3. Click **Install Dev Extension**.
4. Select this directory (the `zed-extension/` folder in the monorepo).
5. Open any `.uno` file, or an extensionless script beginning with
   `#!/usr/bin/env uno`. You should get:
   - Syntax highlighting + outline
   - LSP diagnostics and format document (when `uno` is available)
   - The teal Uno file icon (select icon theme **Uno**)

If you already had a published “Uno” extension, the dev install overrides it.

### File icon

1. Reinstall / reload the dev extension.
2. Command palette → **icon theme: toggle** / **zed: select icon theme**.
3. Choose **Uno**.

### Reloading after changes

- Query / `config.toml` / `extension.toml`: reinstall the dev extension.
- Rust (`src/lib.rs`): same — Zed recompiles the WASM on install.
- Compiler, grammar, queries, or bridge: run `./tools/build-all.uno` from the
  repository root, reinstall the dev extension, then restart its language server.

## Layout

```
zed-extension/
  extension.toml          # id, grammar, language server, icon themes
  Cargo.toml              # zed_extension_api → cdylib
  src/lib.rs              # language_server_command → `uno lsp`
  icons/uno.svg
  icon_themes/uno.json
  languages/uno/          # queries + config
  grammars/               # optional vendored parser WASM
```

The checked-in development default loads Tree-sitter from `../tree-sitter-uno`.
`../tools/build-all.uno` snapshots the current sources under the ignored
`grammars/uno-src/` directory and rewrites `[grammars.uno]` to its exact commit,
so uncommitted grammar work is included safely.

## Smoke test

1. Ensure `uno` is discoverable (PATH, `UNO_LSP_PATH`, or monorepo `bin/uno`).
2. Install Dev Extension → this folder.
3. Open a `.uno` file (e.g. `examples/scripts/hello.uno` or `src/main.uno`).
4. Confirm:
   - Keywords / strings / types are colored
   - Outline lists functions/types
   - Diagnostics appear for a deliberate type error
   - Format document runs (`uno lsp` formatting)
5. Troubleshooting: `zed: open log` or `zed --foreground`.

Repo gate (no Zed required):

```bash
./tools/lsp-smoke.uno ./bin/uno
```

## Build check (optional)

```bash
rustup target add wasm32-wasip2
cd zed-extension
cargo check --target wasm32-wasip2
```

## License

MIT (same as the Uno project).
