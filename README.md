# Ono

Typed language tooling: lexer, parser, formatter, type checker, ESM codegen,
native macOS codegen, runtime stdlib, and a small Language Server Protocol
implementation.

**Deliverable status:** M0–M7 complete. `ono check` / `fmt` / `build` handle
real programs from `ono-spec.md`, reject ill-typed programs with stable error
codes, and emit ESM that runs under node. `ono build --target native` produces
a Mach-O binary (portable `ono:` + `native:` only).

## Build

```sh
# Compiler + LSP + Zed extension (queries + WASM) — prefer this so nothing is forgotten:
./scripts/build-all.sh

cargo build              # host binary only
cargo test
# M7 end-to-end hardening gate only:
cargo test --test e2e_deliverable
```

`./scripts/build-all.sh` runs `cargo build --release`, syncs tree-sitter
highlight queries into `zed-extension/`, optionally regenerates the grammar,
and builds `zed-extension/extension.wasm`. Flags: `--skip-grammar`,
`--skip-extension` (or `ONO_SKIP_EDITOR=1`).

Host triple: **aarch64-apple-darwin** only (compiler/tooling host).

## CLI

```sh
ono check <file.ono>...              # lex, parse, typecheck (module graph)
ono fmt [--check] <file.ono>...
ono build <file.ono>... [--out dir] [--target js|native]
ono lsp                              # Language Server Protocol 3.17 over stdio
```

Exit codes: **0** success · **1** diagnostics / needs-formatting · **2** usage / IO.

### `ono check`

Lexes, parses, and typechecks each entry through the **module graph** (relative
imports resolve from the filesystem, same as `build`). Reports diagnostics with
stable `E0xxx` codes and exits 1 on any error.

### `ono build`

Typechecks the entry file(s) and their import graph, then emits for the chosen
`--target` (default **`js`**). **Dirty gate:** any lex/parse/type diagnostic →
exit 1 and **no files written**.

#### `--target js` (default)

Emits one readable `.mjs` per Ono module under `--out` (default `dist`) and
copies `lib/runtime/` into `<out>/runtime/` beside the output.

```sh
ono build tests/build_programs/list_cell.ono --out /tmp/ono-out
node lib/runtime/run_main.mjs /tmp/ono-out/list_cell.mjs
# or: node /tmp/ono-out/runtime/run_main.mjs /tmp/ono-out/list_cell.mjs
```

`run_main.mjs` imports the module and awaits exported `main()` when present.
`AsyncResult` values are Promises of Result-shaped objects; domain errors resolve as
`Err`, never as JS rejections.

Set `ONO_RUNTIME` to override where the compiler finds the runtime tree
(must contain `ono_runtime.mjs` and `std/`).

#### `--target native` (macOS Mach-O)

Emits a single **Rust** amalgamation, links it with `rustc` and `lib/native/`
(pure Rust runtime: values, `ono:*` shims, `native:*` APIs), and writes a
runnable binary `<out>/<entry-stem>` (plus `<out>/<entry-stem>.rs` for
inspection). **Native backend is Rust only.** **Import policy:** only `ono:`,
`native:`, and `file:` — `web:` and `nodejs:` are **E0503**. Host I/O lives under
`native:*` (concise surface: `io`, `fs`, `env`, `process`).

```sh
ono build --target native examples/native/wordcount/main.ono --out /tmp/ono-wc
/tmp/ono-wc/main /path/to/file.txt

ono build --target native examples/native/json_tool/main.ono --out /tmp/ono-json
/tmp/ono-json/main /tmp/out.json
```

Set `ONO_NATIVE_RUNTIME` to override the runtime root (must contain `rt_lib.rs`).
Set `ONO_RUSTC` to override the Rust compiler (default `rustc`).

### Platform packages (`nodejs/*`)

Host-specific APIs live under `lib/` as ordinary Ono modules (not stdlib
signatures). Today: **`nodejs/net`** — minimal Node TCP (`listen` / `port` /
`close` / `onData` / `write` / `end`). Import and build like any other module:

```sh
# Echo server example (listens on 8787)
ono build examples/echo_server/main.ono --out /tmp/ono-echo
node lib/runtime/run_main.mjs /tmp/ono-echo/main.mjs
```

Emit places platform modules under `out/nodejs/…` and copies sibling shims
(e.g. `net_shim.mjs`) beside them. Override the library root with `ONO_LIB`.

### `ono lsp`

Runs a synchronous JSON-RPC language server on **stdin/stdout** (LSP
`Content-Length` framing). Point an editor at the `ono` binary with args
`lsp`.

Supported subset:

| Method / notification | Behavior |
| --- | --- |
| `initialize` / `initialized` / `shutdown` / `exit` | Lifecycle |
| `textDocument/didOpen`, `didChange` (full sync), `didClose` | Document store |
| `textDocument/publishDiagnostics` | From `check::check_source` (codes + UTF-16 ranges) |
| `textDocument/formatting` | Whole-document `ono fmt` |
| `textDocument/hover` | Keyword docs + declaration signatures |
| `textDocument/definition` | Same-file name definitions |
| `textDocument/documentSymbol` | Functions, types, lets, tests, externs |
| `textDocument/completion` | Keywords + module/locals in scope |
| `textDocument/signatureHelp` | Labeled call parameters (best-effort) |

Positions use **UTF-16** code units (`positionEncoding: "utf-16"`).

#### Smoke test

```sh
# From a shell (header + body). Expect a JSON-RPC initialize result, then exit.
printf 'Content-Length: 123\r\n\r\n{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":null,"capabilities":{}}}' \
  | cargo run -q -- lsp
# Then send initialized / shutdown / exit from a real client, or use the
# in-process unit tests: cargo test --lib lsp
```

Editor integration: `./scripts/build-all.sh`, then install the Ono **dev
extension** from `zed-extension/` and put `target/release` on `PATH` (or set
`ONO_LSP_PATH`). Language server command: `ono lsp`.

## End-to-end suite (M7)

| Path | Role |
| --- | --- |
| `tests/e2e_deliverable.rs` | Durable matrix gate (positive + negative + cross-tool) |
| `tests/e2e/positive/` | Feature-gap closed programs |
| `tests/e2e/negative/` | One on-disk fixture per type diagnostic family + dirty gates |
| `tests/e2e/README.md` | Inventory table |
| `tests/build_programs/` | Runnable programs (node via `lib/runtime/run_main.mjs`) |
| `tests/fixtures/` | Spec-derived fixtures (§17 + snippets) |
| `tests/corpus/{ok,err}/` | Parse corpus + diagnostic snapshots |

```sh
ono check tests/fixtures/spec17.ono
ono build tests/build_programs/list_cell.ono --out /tmp/ono-out
node lib/runtime/run_main.mjs /tmp/ono-out/list_cell.mjs
```
