# Uno

Self-hosted typed language tooling: lexer, parser, formatter, type checker,
source-law proof checker, browser ESM and **LLVM POSIX** codegen, stdlib, and
a Language Server Protocol subset.

The compiler, native runtime, and **all project tooling** are implemented in
Uno (`src/`, `lib/std/`, `tools/`). POSIX builds emit the complete runtime as
LLVM IR plus exact C adapters for explicitly imported host APIs, then link
those generated files with clang. No handwritten C runtime, Rust/cargo, or
bash scripts are required after a seed binary exists (`bin/uno`).

## Requirements

- **clang** (links generated LLVM IR + generated exact POSIX adapters)
- **macOS arm64** host (default); cross-triple via `UNO_TARGET_TRIPLE`
- Seed compiler: **`bin/uno`**
- **Node.js** for development gates and Tree-sitter tooling only; it is not an
  Uno build target or runtime dependency of emitted web artifacts

## Quick start

```sh
export PATH="$PWD/bin:$PATH"   # so #!/usr/bin/env uno works

./bin/uno version
./bin/uno check path/to/file.uno
./bin/uno prove --entry src/main.uno --target posix \
  --laws proofs/compiler.laws.uno --proofs proofs/compiler.proofs.uno
./bin/uno build --target posix app.uno --out dist
./dist/app

# POSIX shebang scripts (typecheck + compile + run):
#   #!/usr/bin/env uno
#   export function main(): Int { ... }
chmod +x examples/scripts/hello.uno
./examples/scripts/hello.uno
# same as:  uno run examples/scripts/hello.uno

# Tooling (shebang scripts — check + compile + run):
./tools/validate.uno
./tools/install.uno              # → ~/.local/bin/uno
```

## Build & bootstrap

```sh
# Fixed-point rebuild of the compiler + promote bin/uno + run gates
export UNO_MAX_HEAP_BYTES=402653184 # compiler-sized LLVM emission envelope
./tools/bootstrap.uno

# Complete developer build: bootstrap, ~/.local/bin install, Tree-sitter,
# grammar WASM, and Zed extension WASM
./tools/build-all.uno
```

`build-all.uno` bounds every compiler/build subprocess. Bootstrap owns and
removes its successful temporary stages. The editor build snapshots the current grammar into a local ignored Git pin,
and updates the Zed extension to that exact revision. Use `--skip-grammar`,
`--skip-extension`, `--skip-install`, or `--prefix PATH` for partial builds.

Bootstrap is adaptive:

```text
seed → stage1 → stage2
  stage1 ≡ stage2: validate and promote stage2
  otherwise: stage2 → stage3, require stage2 ≡ stage3, validate and promote stage3
```

Stages live under a unique `/tmp/uno-bootstrap.*` directory. Successful stages
are removed; failed stages are retained with their path printed for diagnosis.

## CLI (`bin/uno`)

```text
uno check <file.uno>...
uno fmt [--check] <file.uno>...
uno prove --entry file.uno --target posix|web \
  --laws project.laws.uno --proofs project.proofs.uno
uno build <file.uno> [--out dir] [--target posix|web]
uno run <file.uno> [args...]     # check → POSIX compile → exec
uno <file.uno> [args...]         # same (shebang / direct)
uno lsp
uno help | version
```

### Shebang scripts

```uno
#!/usr/bin/env uno
import "posix:io"

export function main(): Int {
  io.print(message: "hi")
  return 0
}
```

```sh
chmod +x app.uno
./app.uno                 # kernel: uno /abs/app.uno
uno run app.uno arg...    # explicit
```

`uno run` typechecks, compiles to a temporary POSIX binary (quiet), runs it with the
remaining argv, and returns the program exit code. The lexer ignores a leading
`#!…` line.

Exit codes: **0** success · **1** diagnostics · **2** usage / IO · else program code.

### Build targets

- `posix` (default) emits LLVM IR and links a POSIX executable. It accepts
  `uno:`, `posix:`, and `file:` imports.
- `web` emits browser-compatible ESM. It accepts `uno:`, `web:`, and `file:`
  imports and packages only the portable web runtime.

Target boundaries are checked before emission: POSIX builds reject `web:` and
web builds reject `posix:`. There is no Node.js target or `nodejs:` package.

### Source-function proofs

`law` declarations state universal claims; matching `proof` declarations
provide erased, mechanically checked evidence. `uno prove` uses explicit
entry/target/law/proof roots and rejects missing proofs, unsupported calls,
unproved recursion, and open goals. The current fragment covers inspectable
ADTs, eligible `Option`/`List` values, direct source calls, and stack-safe
structural induction. A checked
[reverse-twice proof](docs/collection-proof-walkthrough.md) shows the larger
named-lemma style. A successful result is about **source-function behavior
conditional on successful module initialization**, not a proof of startup,
emitted code, or host APIs. See [the proof guide](docs/proofs.md) and
[product requirements](docs/proof-first-prd.md).

## Tooling (`tools/*.uno` shebang scripts)

```sh
./tools/validate.uno [uno]
./tools/bootstrap.uno [seed]
./tools/build-all.uno [--skip-grammar|--skip-extension|--skip-install]
./tools/install.uno [prefix]
./tools/check-parity.uno
./tools/closures.uno
# … see tools/README.md
```

Libraries (`lib.uno`, `gates.uno`) are imported by the scripts — not run directly.

## Layout

| Path | Role |
|------|------|
| `src/` | Compiler (Uno source) |
| `tools/` | Shebang scripts: validate / bootstrap / install / gates |
| `bin/uno` | Seed / day-to-day compiler |
| `lib/runtime/` | JS runtime |
| `lib/std/` | Standard library |
| `proofs/` | Laws and checked proofs for compiler helpers and production List operations |
| `zed-extension/` | Zed extension (Tree-sitter + `uno lsp` bridge) |
| `tree-sitter-uno/` | Grammar + editor queries |
| `docs/zed-support.md` | Editor install / capabilities |
| `docs/posix-stdlib.md` | POSIX modules, ownership model, and resource bounds |

## Environment

| Variable | Purpose |
|----------|---------|
| `UNO_STACK_SIZE` | Stack bound for selfhost rebuilds (`67108864`) |
| `UNO_MAX_HEAP_BYTES` | Managed-heap guard; default and compiler fixed-point ceiling: 384 MiB |
| `UNO_TIMEOUT_BIN` | `timeout(1)` used to bound compiler/link subprocesses |
| `UNO_OPT_BIN` | Exact LLVM `opt` path used for the mandatory pre-link IR verifier |
| `UNO_CLANG_BIN` | Override the Clang executable used after successful IR verification |
| `UNO_TARGET_TRIPLE` | IR + clang `-target` |
| `UNO_BIN` | Override compiler path for tools |

## Status

- Selfhost LLVM fixed-point with a durable zero-C source/linkage gate
- Checker acceptance parity over the extracted Rust corpus; formatter, POSIX/web codegen, runner, and LSP gates
- Source-law proof gate for compiler helpers and `uno:list.reverseTwice`
- Compiler-emitted managed heap accounting with allocation diagnostics on exhaustion
- Tooling fully in Uno (no bash)
- Capturing closures, POSIX dict/bytes/JSON, real cross-target
- Structured POSIX errors, opaque paths, generic linear streams, managed interactive children, and bounded process capture
