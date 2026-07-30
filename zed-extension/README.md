# Ono — Zed extension

Language support for [Ono](https://github.com/ono-lang/ono) in [Zed](https://zed.dev/):

- Tree-sitter syntax highlighting, brackets, indents, outline, textobjects
- Language server via the `ono` CLI: **`ono lsp`**
- File icon for `.ono` sources (icon theme **Ono**)

## Prerequisites

1. **Rust** (via [rustup](https://rustup.rs/)) — Zed compiles the extension to WebAssembly (`wasm32-wasip2`).
2. **Ono compiler** with the `lsp` subcommand, discoverable by the extension (see [Binary discovery](#binary-discovery) below).

```bash
# From the Ono monorepo root:
cargo build --release
export PATH="$PATH:$(pwd)/target/release"

# Or install permanently:
cargo install --path .
```

Verify:

```bash
which ono
ono lsp   # starts stdio LSP (Ctrl-C to stop)
```

## Binary discovery

The extension resolves `ono` in this order (first hit wins):

1. **`ONO_LSP_PATH`** — if set and points at an existing file
2. **`worktree.which("ono")`** — worktree / shell `PATH`
3. **`$HOME/.cargo/bin/ono`** — default `cargo install` location
4. **Walk up from the worktree root** looking for `target/release/ono`, then `target/debug/ono`, at each ancestor (handy when the monorepo is open in Zed)
5. **`/usr/local/bin/ono`**, **`/opt/homebrew/bin/ono`** — last-resort system bins

macOS GUI apps often miss shell `PATH`. Prefer launching Zed from a terminal (`zed .`), adding cargo/bin to the login environment, setting `ONO_LSP_PATH`, or opening the monorepo so step 4 finds a local build.

## Install as a Dev Extension

1. Open Zed.
2. Open the Extensions view (`zed: extensions`).
3. Click **Install Dev Extension**.
4. Select this directory (the `zed-extension/` folder in the monorepo).
5. Open any `.ono` file. You should get:
   - Syntax highlighting
   - Outline / symbols
   - LSP diagnostics, hover, go-to-definition, formatting, completion (when `ono` is available)
   - The teal Ono file icon in the project panel (after selecting the icon theme — see below)

If you already had a published “Ono” extension, the dev install overrides it.

### File icon

Zed resolves sidebar icons from the **active icon theme**, not from language
metadata. This extension ships a minimal theme that maps `.ono` → `icons/ono.svg`.

1. Reinstall / reload the dev extension (so `icon_themes` is picked up).
2. Command palette → **icon theme: toggle** (or **zed: select icon theme**).
3. Choose **Ono**.

Other file types fall back to Zed’s default icons while this theme is active.
If you prefer a full icon pack (e.g. Material), that pack must map the `ono`
suffix itself — Zed does not merge suffixes across themes.

### Reloading after changes

- Query / `config.toml` / `extension.toml` changes: reinstall the dev extension (or restart Zed).
- Rust (`src/lib.rs`) changes: same — Zed recompiles the WASM on install.

## Layout

```
zed-extension/
  extension.toml          # id, grammar, language server, icon themes
  Cargo.toml              # zed_extension_api → cdylib
  src/lib.rs              # language_server_command → `ono lsp`
  icons/ono.svg           # .ono file icon
  icon_themes/ono.json    # maps suffix "ono" → icons/ono.svg
  languages/ono/
    config.toml
    highlights.scm
    brackets.scm
    indents.scm
    outline.scm
    textobjects.scm
    locals.scm
    overrides.scm
    injections.scm
  README.md
```

The Tree-sitter grammar is loaded from the nested git repo at `../tree-sitter-ono`
(see `extension.toml` `[grammars.ono]` — update `rev` after grammar commits).

For a future public release, switch `repository` / `rev` to the published
`tree-sitter-ono` git URL (see comments in `extension.toml`).

## Smoke test

1. Ensure `ono` is discoverable (PATH, `ONO_LSP_PATH`, or monorepo `target/`).
2. Install Dev Extension → this folder.
3. Open any fixture `.ono` file under `tests/fixtures/` (or other `.ono` in the monorepo).
4. Confirm:
   - Keywords / strings / types are colored
   - `editor: toggle outline` lists functions/types
   - Diagnostics appear for a deliberate type error
   - Format document runs (LSP `textDocument/formatting` via `ono lsp`)
5. Troubleshooting: `zed: open log` or launch with `zed --foreground`.

## Build check (optional)

Zed builds the extension for you. To typecheck the Rust side locally:

```bash
rustup target add wasm32-wasip2   # or wasm32-wasip1 on older toolchains
cd zed-extension
cargo check --target wasm32-wasip2
# fallback:
# cargo check --target wasm32-wasip1
```

## License

MIT (same as the Ono project).
