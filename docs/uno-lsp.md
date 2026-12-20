# `uno lsp`

Language Server Protocol 3.17 **subset** over stdio. Implemented in the
selfhosted compiler (`src/pipeline.uno` + `src/main.uno`), not a
separate process.

## Run

```sh
export PATH="$PWD/bin:$PATH"   # or: ./tools/install.uno
uno lsp
```

No file arguments. The process speaks LSP on stdin/stdout until `exit` or EOF.

## Framing

Messages use `Content-Length: N` headers (LF or CRLF). The runtime reads one
framed message at a time (`io.readLspMessage` → `uno_posix_read_lsp_message`).

## Capabilities (honest)

| Capability | Status |
|------------|--------|
| `textDocumentSync` (full) | yes — `didOpen` / `didChange` |
| `publishDiagnostics` | yes — selfhost check report; configured proof graph/step diagnostics |
| `textDocument/formatting` | yes — `formatSource` (full-document edit) |
| Document symbols | yes — top-level functions, lets, types, tests, laws, and proofs |
| Hover | yes — declarations, constructors, parameters, locals, imports, keywords; configured proof goals/hypotheses |
| Definition | yes — locals, constructors, open buffers, `file:` imports, source-backed stdlib |
| Completion | yes — declarations, lexical locals, module exports, and the fields `uno check` allows: single-constructor shapes, one-constructor subsets and extern carriers (never multi-constructor ADTs); another module's private fields are omitted; an `Option` offers fields only after `?.`; works on an unfinished `x.` and with syntax errors elsewhere in the buffer |
| Signature help | yes — labels/types and nested-call active-parameter tracking |
| References / rename | yes — lexical local scope and open workspace buffers |
| Code actions | yes — conservative diagnostic-token quick fixes |
| Semantic tokens | yes — AST-refined roles; shebang is one comment token |

Open and changed buffers are retained as inseparable URI/text/version/analysis
snapshots until `didClose`. Analysis runs once per version and is reused by
feature requests. Open `file:` imports are checked together; changing a
dependency refreshes and republishes dependent diagnostics. Unopened documents
fall back to the on-disk `file://` path.

## Proof workspace mode

The normal LSP works without proof settings. To enable proof feedback, pass
all four roots at initialization:

```json
{
  "initializationOptions": {
    "unoProof": {
      "entry": "/absolute/path/to/app.uno",
      "target": "posix",
      "laws": "/absolute/path/to/project.laws.uno",
      "proofs": "/absolute/path/to/project.proofs.uno"
    }
  }
}
```

The server rejects partial or invalid `unoProof` settings with JSON-RPC
`InvalidParams` (`-32602`); absent or `null` initialization options keep
ordinary mode. Changing roots requires a language-server restart. In proof
mode, open buffers overlay disk files throughout the selected entry, law, and
proof graphs. The same `uno prove` checker supplies step failures, goal and
hypothesis hover, and source spans. Changing or closing a dependency replaces
the prior proof result and republishes diagnostics for open documents. A graph
that cannot be checked is reported as unavailable, not as a successful proof.
The [proof guide](proofs.md) explains the source-level trust boundary.

JSON-RPC messages are structurally decoded by the bounded C JSON runtime.
String and numeric request IDs are preserved, malformed JSON returns
`ParseError`, unknown requests return `MethodNotFound`, and `didClose` clears
published diagnostics. JSON `\uXXXX` escapes, including surrogate pairs, are
decoded to UTF-8.

Severity is error. Lexer, parser, and checker diagnostics carry their exact
source spans into LSP ranges and include the Uno diagnostic code. Module-graph
failures without an entry-buffer span use a whole-file fallback. Source is
`"uno"`.

## Positions

Document content is UTF-8. Ranges in replies are zero-based lines and UTF-16
code-unit columns as required by LSP 3.17. Incoming UTF-16 positions are
converted back to UTF-8 byte offsets without changing the compiler runtime's
hot-path string representation.

## Editor integration

Zed: install the dev extension under `zed-extension/` (see
[zed-support.md](./zed-support.md)). The extension launches `uno lsp` after
resolving `bin/uno` (or `UNO_LSP_PATH`).

## Smoke

```sh
# initialize
BODY='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":null,"capabilities":{}}}'
LEN=$(printf %s "$BODY" | wc -c | tr -d ' ')
printf "Content-Length: %s\r\n\r\n%s" "$LEN" "$BODY" | uno lsp

# protocol smoke + full parity/pressure client
./tools/lsp-smoke.uno ./bin/uno
./tools/lsp-parity-client.uno ./bin/uno
```

## Bounds

- Open buffers form the live workspace; Uno does not maintain a persistent
  background index of unrelated files.
- Quick fixes are deliberately limited to unambiguous single-token
  replacements from checker hints.
- The parity gate opens a 128 KiB document under a 512 MiB heap ceiling and a
  hard wall-clock timeout to prevent the former quadratic transport regression.
