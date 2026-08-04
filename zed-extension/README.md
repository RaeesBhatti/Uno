# Ono — Zed extension

Language support for [Ono](https://github.com/ono-lang/ono) in [Zed](https://zed.dev/):

- Tree-sitter syntax highlighting, brackets, indents, outline, textobjects
- `.ono` files and extensionless scripts with an Ono shebang
- Language server via the selfhosted **`ono lsp`**
- File icon for `.ono` sources (icon theme **Ono**)

## Prerequisites

1. **Rust** (via [rustup](https://rustup.rs/)) — Zed compiles the extension bridge
   to WebAssembly (`wasm32-wasip2`). This is **only** the Zed host glue, not the
   Ono compiler.
2. **Selfhosted Ono** with the `lsp` subcommand (`bin/ono`).

```bash
# From the Ono monorepo root:
export PATH="$PWD/bin:$PATH"
./tools/install.ono          # → ~/.local/bin/ono (optional)

# Or point Zed at the seed explicitly:
export ONO_LSP_PATH="$(pwd)/bin/ono"
```

Verify:

```bash
which ono
ono version
# starts stdio LSP (EOF or exit to stop):
# printf '...' | ono lsp
```

## Binary discovery

The extension resolves `ono` in this order (first hit wins):

1. **`ONO_LSP_PATH`** — if set and points at an existing file
2. **`worktree.which("ono")`** — worktree / shell `PATH`
3. **`$HOME/.local/bin/ono`** — `./tools/install.ono` default
4. **Walk up from the worktree root** for `bin/ono`
5. **`/usr/local/bin/ono`**, **`/opt/homebrew/bin/ono`**

macOS GUI apps often miss shell `PATH`. Prefer launching Zed from a terminal
(`zed .`), installing to `~/.local/bin`, or setting `ONO_LSP_PATH`.

## Install as a Dev Extension

1. Open Zed.
2. Open the Extensions view (`zed: extensions`).
3. Click **Install Dev Extension**.
4. Select this directory (the `zed-extension/` folder in the monorepo).
5. Open any `.ono` file, or an extensionless script beginning with
   `#!/usr/bin/env ono`. You should get:
   - Syntax highlighting + outline
   - LSP diagnostics and format document (when `ono` is available)
   - The teal Ono file icon (select icon theme **Ono**)

If you already had a published “Ono” extension, the dev install overrides it.

### File icon

1. Reinstall / reload the dev extension.
2. Command palette → **icon theme: toggle** / **zed: select icon theme**.
3. Choose **Ono**.

### Reloading after changes

- Query / `config.toml` / `extension.toml`: reinstall the dev extension.
- Rust (`src/lib.rs`): same — Zed recompiles the WASM on install.
- Compiler, grammar, queries, or bridge: run `./tools/build-all.ono` from the
  repository root, reinstall the dev extension, then restart its language server.

## Layout

```
zed-extension/
  extension.toml          # id, grammar, language server, icon themes
  Cargo.toml              # zed_extension_api → cdylib
  src/lib.rs              # language_server_command → `ono lsp`
  icons/ono.svg
  icon_themes/ono.json
  languages/ono/          # queries + config
  grammars/               # optional vendored parser WASM
```

The checked-in development default loads Tree-sitter from `../tree-sitter-ono`.
`../tools/build-all.ono` snapshots the current sources under the ignored
`grammars/ono-src/` directory and rewrites `[grammars.ono]` to its exact commit,
so uncommitted grammar work is included safely.

## Smoke test

1. Ensure `ono` is discoverable (PATH, `ONO_LSP_PATH`, or monorepo `bin/ono`).
2. Install Dev Extension → this folder.
3. Open a `.ono` file (e.g. `examples/scripts/hello.ono` or `src/main.ono`).
4. Confirm:
   - Keywords / strings / types are colored
   - Outline lists functions/types
   - Diagnostics appear for a deliberate type error
   - Format document runs (`ono lsp` formatting)
5. Troubleshooting: `zed: open log` or `zed --foreground`.

Repo gate (no Zed required):

```bash
./tools/lsp-smoke.ono ./bin/ono
```

## Build check (optional)

```bash
rustup target add wasm32-wasip2
cd zed-extension
cargo check --target wasm32-wasip2
```

## License

MIT (same as the Ono project).
