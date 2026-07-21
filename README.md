# Ono

Typed language tooling: lexer, parser, formatter, type checker, and a small
Language Server Protocol implementation.

## Build

```sh
cargo build
cargo test
```

Host triple: **aarch64-apple-darwin** only (compiler/tooling host).

## CLI

```sh
ono check <file.ono>...   # lex, parse, typecheck
ono fmt [--check] <file.ono>...
ono build <file.ono>...   # stub until M6 (exit 2)
ono lsp                   # Language Server Protocol 3.17 over stdio
```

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

Editor integration (Zed extension) lives under the separate zed-ono workstream
(`.context/zed-ono/`). For local use, ensure `ono` is on `PATH` and configure
the language server command as `ono` with argument `lsp`.
