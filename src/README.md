# Self-hosted Uno compiler (LLVM)

Uno-in-Uno compiler: lex → parse → check → fmt → web ESM / **LLVM IR + clang** → CLI.

## Bootstrap

```bash
export PATH="$PWD/bin:$PATH"
export UNO_STACK_SIZE=67108864
export UNO_MAX_HEAP_BYTES=402653184
export UNO_TARGET_TRIPLE=arm64-apple-macosx14.0.0

./tools/bootstrap.uno ./bin/uno
```

This builds two temporary compiler stages and compares their IR and binaries.
When they differ, it builds a third stage and requires stages two and three to
match. It then runs all gates, promotes `bin/uno`, and removes successful stages.

Validate only:

```bash
./tools/validate.uno ./bin/uno
```

Tooling lives under `../tools/` as shebang Uno scripts (not a second binary).

## Modules

| File | Role |
|------|------|
| `util` / `diag` / `token` / `lexer` / `ast` / `parser` | Front-end |
| `check` | Flow-sensitive type checker, exhaustiveness, protocols, and relevance |
| `modules` | Multi-file `file:` graph |
| `fmt` | AST pretty-print |
| `emit_js` / `emit_llvm` | Web ESM / complete POSIX runtime and codegen |
| `pipeline` / `main` | CLI + LSP |

POSIX output links only compiler-generated LLVM IR, compiler-generated exact C
adapters for imported host APIs, and named system libraries. There is no
handwritten C runtime or runtime header.

## Corpora

| Path | Purpose |
|------|---------|
| `corpus/check/` | Accept/reject MANIFEST |
| `corpus/closures/` | HO + capturing lambdas |
| `corpus/llvm_equiv/` | Golden POSIX executable exits |
| `corpus/stdlib/` | bytes / dict / json |

## CLI

```text
uno check|fmt|build|run|lsp|help|version ...
```

Runtime executions use a 384 MiB managed-heap guard by default. Compiler-sized LLVM
bootstrap emission is intentionally run with `UNO_MAX_HEAP_BYTES=402653184`;
every bootstrap/gate child is also bounded by `timeout(1)`.
