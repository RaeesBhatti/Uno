# `ono lsp`

Language Server Protocol 3.17 subset over stdio. Implemented in `src/lsp/`.

## Run

```sh
ono lsp
```

No file arguments. The process speaks LSP on stdin/stdout until `exit` or EOF.

## Capabilities

- **Sync:** full document (`textDocumentSync.change = 1`)
- **Diagnostics:** `check::check_source` on open/change; codes from `diag::Code`
- **Format:** `fmt::format` whole document
- **Hover / definition / documentSymbol / completion / signatureHelp:** AST-based, same-file

## Positions

UTF-16 columns (LSP default). Conversion lives in `src/lsp/protocol.rs`
(`byte_to_position` / `position_to_byte`).

## Dependencies

`serde` + `serde_json` only for JSON-RPC bodies (DECISIONS.md **R-LSP-1**).
Framing is hand-rolled; no tokio/tower-lsp.

## Tests

```sh
cargo test --lib lsp
```
