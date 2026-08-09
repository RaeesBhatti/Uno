# Ono

Self-hosted typed language tooling: lexer, parser, formatter, type checker,
browser ESM and **LLVM POSIX** codegen, stdlib, and a Language Server Protocol subset.

The compiler, native runtime, and **all project tooling** are implemented in
Ono (`src/`, `lib/std/`, `tools/`). POSIX builds emit the complete runtime as
LLVM IR plus exact C adapters for explicitly imported host APIs, then link
those generated files with clang. No handwritten C runtime, Rust/cargo, or
bash scripts are required after a seed binary exists (`bin/ono`).

## Requirements

- **clang** (links generated LLVM IR + generated exact POSIX adapters)
- **macOS arm64** host (default); cross-triple via `ONO_TARGET_TRIPLE`
- Seed compiler: **`bin/ono`**
- **Node.js** for development gates and Tree-sitter tooling only; it is not an
  Ono build target or runtime dependency of emitted web artifacts

## Quick start

```sh
export PATH="$PWD/bin:$PATH"   # so #!/usr/bin/env ono works

./bin/ono version
./bin/ono check path/to/file.ono
./bin/ono build --target posix app.ono --out dist
./dist/app

# POSIX shebang scripts (typecheck + compile + run):
#   #!/usr/bin/env ono
#   export function main(): Int { ... }
chmod +x examples/scripts/hello.ono
./examples/scripts/hello.ono
# same as:  ono run examples/scripts/hello.ono

# Tooling (shebang scripts — check + compile + run):
./tools/validate.ono
./tools/install.ono              # → ~/.local/bin/ono
```

## Build & bootstrap

```sh
# Fixed-point rebuild of the compiler + promote bin/ono + run gates
export ONO_MAX_HEAP_BYTES=402653184 # compiler-sized LLVM emission envelope
./tools/bootstrap.ono

# Complete developer build: bootstrap, ~/.local/bin install, Tree-sitter,
# grammar WASM, and Zed extension WASM
./tools/build-all.ono
```

`build-all.ono` bounds every compiler/build subprocess. Bootstrap owns and
removes its successful temporary stages. The editor build snapshots the current grammar into a local ignored Git pin,
and updates the Zed extension to that exact revision. Use `--skip-grammar`,
`--skip-extension`, `--skip-install`, or `--prefix PATH` for partial builds.

Bootstrap is adaptive:

```text
seed → stage1 → stage2
  stage1 ≡ stage2: validate and promote stage2
  otherwise: stage2 → stage3, require stage2 ≡ stage3, validate and promote stage3
```

Stages live under a unique `/tmp/ono-bootstrap.*` directory. Successful stages
are removed; failed stages are retained with their path printed for diagnosis.

## CLI (`bin/ono`)

```text
ono check <file.ono>...
ono fmt [--check] <file.ono>...
ono build <file.ono> [--out dir] [--target posix|web]
ono run <file.ono> [args...]     # check → POSIX compile → exec
ono <file.ono> [args...]         # same (shebang / direct)
ono lsp
ono help | version
```

### Shebang scripts

```ono
#!/usr/bin/env ono
import "posix:io"

export function main(): Int {
  io.print(message: "hi")
  return 0
}
```

```sh
chmod +x app.ono
./app.ono                 # kernel: ono /abs/app.ono
ono run app.ono arg...    # explicit
```

`ono run` typechecks, compiles to a temporary POSIX binary (quiet), runs it with the
remaining argv, and returns the program exit code. The lexer ignores a leading
`#!…` line.

Exit codes: **0** success · **1** diagnostics · **2** usage / IO · else program code.

### Build targets

- `posix` (default) emits LLVM IR and links a POSIX executable. It accepts
  `ono:`, `posix:`, and `file:` imports.
- `web` emits browser-compatible ESM. It accepts `ono:`, `web:`, and `file:`
  imports and packages only the portable web runtime.

Target boundaries are checked before emission: POSIX builds reject `web:` and
web builds reject `posix:`. There is no Node.js target or `nodejs:` package.

## Tooling (`tools/*.ono` shebang scripts)

```sh
./tools/validate.ono [ono]
./tools/bootstrap.ono [seed]
./tools/build-all.ono [--skip-grammar|--skip-extension|--skip-install]
./tools/install.ono [prefix]
./tools/check-parity.ono
./tools/closures.ono
# … see tools/README.md
```

Libraries (`lib.ono`, `gates.ono`) are imported by the scripts — not run directly.

## Layout

| Path | Role |
|------|------|
| `src/` | Compiler (Ono source) |
| `tools/` | Shebang scripts: validate / bootstrap / install / gates |
| `bin/ono` | Seed / day-to-day compiler |
| `lib/runtime/` | JS runtime |
| `lib/std/` | Standard library |
| `zed-extension/` | Zed extension (Tree-sitter + `ono lsp` bridge) |
| `tree-sitter-ono/` | Grammar + editor queries |
| `docs/zed-support.md` | Editor install / capabilities |
| `docs/posix-stdlib.md` | POSIX modules, ownership model, and resource bounds |

## Environment

| Variable | Purpose |
|----------|---------|
| `ONO_STACK_SIZE` | Stack bound for selfhost rebuilds (`67108864`) |
| `ONO_MAX_HEAP_BYTES` | Managed-heap guard; default and compiler fixed-point ceiling: 384 MiB |
| `ONO_TIMEOUT_BIN` | `timeout(1)` used to bound compiler/link subprocesses |
| `ONO_OPT_BIN` | Exact LLVM `opt` path used for the mandatory pre-link IR verifier |
| `ONO_CLANG_BIN` | Override the Clang executable used after successful IR verification |
| `ONO_TARGET_TRIPLE` | IR + clang `-target` |
| `ONO_BIN` | Override compiler path for tools |

## Status

- Selfhost LLVM fixed-point with a durable zero-C source/linkage gate
- Checker acceptance parity over the extracted Rust corpus; formatter, POSIX/web codegen, runner, and LSP gates
- Compiler-emitted managed heap accounting with allocation diagnostics on exhaustion
- Tooling fully in Ono (no bash)
- Capturing closures, POSIX dict/bytes/JSON, real cross-target
- Structured POSIX errors, opaque paths, generic linear streams, managed interactive children, and bounded process capture
