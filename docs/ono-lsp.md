# `ono lsp`

Language Server Protocol 3.17 **subset** over stdio. Implemented in the
selfhosted compiler (`src/pipeline.ono` + `src/main.ono`), not a
separate process.

## Run

```sh
export PATH="$PWD/bin:$PATH"   # or: ./tools/install.ono
ono lsp
```

No file arguments. The process speaks LSP on stdin/stdout until `exit` or EOF.

## Framing

Messages use `Content-Length: N` headers (LF or CRLF). The runtime reads one
framed message at a time (`io.readLspMessage` → `ono_posix_read_lsp_message`).

## Capabilities (honest)

| Capability | Status |
|------------|--------|
| `textDocumentSync` (full) | yes — `didOpen` / `didChange` |
| `publishDiagnostics` | yes — selfhost check report |
| `textDocument/formatting` | yes — `formatSource` (full-document edit) |
| Document symbols | yes — top-level functions, lets, types, and tests |
| Hover | yes — declarations, constructors, parameters, locals, imports, keywords |
| Definition | yes — locals, constructors, open buffers, `file:` imports, source-backed stdlib |
| Completion | yes — declarations, lexical locals, module exports, typed shape fields |
| Signature help | yes — labels/types and nested-call active-parameter tracking |
| References / rename | yes — lexical local scope and open workspace buffers |
| Code actions | yes — conservative diagnostic-token quick fixes |
| Semantic tokens | yes — AST-refined roles; shebang is one comment token |

Open and changed buffers are retained as inseparable URI/text/version/analysis
snapshots until `didClose`. Analysis runs once per version and is reused by
feature requests. Open `file:` imports are checked together; changing a
dependency refreshes and republishes dependent diagnostics. Unopened documents
fall back to the on-disk `file://` path.

JSON-RPC messages are structurally decoded by the bounded C JSON runtime.
String and numeric request IDs are preserved, malformed JSON returns
`ParseError`, unknown requests return `MethodNotFound`, and `didClose` clears
published diagnostics. JSON `\uXXXX` escapes, including surrogate pairs, are
decoded to UTF-8.

Severity is error. Lexer, parser, and checker diagnostics carry their exact
source spans into LSP ranges and include the Ono diagnostic code. Module-graph
failures without an entry-buffer span use a whole-file fallback. Source is
`"ono"`.

## Positions

Document content is UTF-8. Ranges in replies are zero-based lines and UTF-16
code-unit columns as required by LSP 3.17. Incoming UTF-16 positions are
converted back to UTF-8 byte offsets without changing the compiler runtime's
hot-path string representation.

## Editor integration

Zed: install the dev extension under `zed-extension/` (see
[zed-support.md](./zed-support.md)). The extension launches `ono lsp` after
resolving `bin/ono` (or `ONO_LSP_PATH`).

## Smoke

```sh
# initialize
BODY='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":null,"capabilities":{}}}'
LEN=$(printf %s "$BODY" | wc -c | tr -d ' ')
printf "Content-Length: %s\r\n\r\n%s" "$LEN" "$BODY" | ono lsp

# protocol smoke + full parity/pressure client
./tools/lsp-smoke.ono ./bin/ono
./tools/lsp-parity-client.ono ./bin/ono
```

## Bounds

- Open buffers form the live workspace; Ono does not maintain a persistent
  background index of unrelated files.
- Quick fixes are deliberately limited to unambiguous single-token
  replacements from checker hints.
- The parity gate opens a 128 KiB document under a 512 MiB heap ceiling and a
  hard wall-clock timeout to prevent the former quadratic transport regression.
