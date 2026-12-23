# Uno

Self-hosted typed language tooling: lexer, parser, formatter, type checker,
source-law proof checker, browser ESM and **LLVM POSIX** codegen, stdlib, and
a Language Server Protocol subset.

The compiler, native runtime, and bootstrap/install tooling are implemented in
Uno (`src/`, `lib/std/`, `tools/`). Optional application and development packages
live in [`packages/`](packages/README.md); PostgreSQL, AWS request signing, XML,
browser UI, and resumable applications are optional `pkg:` packages. The web
asset assembler uses Node and esbuild. POSIX builds emit the complete runtime as
LLVM IR plus exact C adapters for explicitly imported host APIs, then link
those generated files with clang. No handwritten C runtime, Rust/cargo, or
bash scripts are required after a seed binary exists (`bin/uno`).

## Requirements

- **LLVM `opt` and clang** (verify generated IR, then compile/link exact POSIX adapters)
- A seed compiler that matches the host architecture: **`bin/uno`**
- **OpenSSL libcrypto 3** for native PBKDF2-HMAC-SHA-256, AES-256-GCM and
  signature verification. Uno loads it at runtime; missing libraries or required
  symbols return a `CryptoError`. Native PBKDF2 uses OpenSSL with explicit byte
  lengths; the portable source algorithm remains a reference kernel. On the web,
  asynchronous operations use WebCrypto, while `sha256Sync`, `hmacSha256Sync` and
  `pbkdf2Sha256Sync` run in JavaScript on the calling thread. No OpenSSL headers or link-time dependency are required.
- Native target definitions cover Linux x86_64/aarch64 and macOS x86_64/arm64.
  The compiler selects its host unless `UNO_TARGET_TRIPLE` is explicit;
  cross-system linking also requires the target's headers and system libraries.
- **Node.js** for optional web assembly, development gates and Tree-sitter tooling; it is not an
  Uno build target or runtime dependency of emitted web artifacts

The checked-in seed is currently macOS arm64. Linux recovery and release
validation are active; see [the current engineering record](docs/production-readiness.md).

On this Linux workstation, run builds, bootstrap, benchmarks and test suites
through `tools/safe-build -- <command> [arguments...]`. Its `uno-build.slice`
limits all child processes together to 10 GiB RAM (8 GiB soft), no swap, eight
CPU equivalents and 1024 tasks, under a `uno.slice` ceiling of 12 GiB for all Uno
work. Compiler capacity follows the inherited CPU affinity. The guard runs at
most two heavy commands at once within that budget, refuses an already
pressured host and retains telemetry;
resource failures require investigation before another attempt. Pass
`--wait-lock SECONDS` (before `--`) to queue behind a running guarded build
instead of failing immediately.
Long-running servers and browsers that must run beside builds use
`--service SECONDS`, which runs them in the 4 GiB `uno-dev.slice` without the
build lock.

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
retains its validated source, library and compiler stages. The editor build snapshots the current grammar into a local ignored Git pin,
and updates the Zed extension to that exact revision. Use `--skip-grammar`,
`--skip-extension`, `--skip-install`, or `--prefix PATH` for partial builds.

Bootstrap is adaptive:

```text
seed → stage1 → stage2
  stage1 ≡ stage2: validate and promote stage2
  otherwise: stage2 → stage3, require stage2 ≡ stage3, validate and promote stage3
```

Stages live under a unique ignored `dist/uno-bootstrap.*` directory. Successful
and failed snapshots are retained with their paths printed for diagnosis and
recovery across reboots. Remove obsolete snapshots after recording release
evidence and keeping a known validated Linux seed.

## CLI (`bin/uno`)

```text
uno check [--] <file.uno>...
uno fmt [--check] [--] <file.uno>...
uno prove --entry file.uno --target posix|web \
  --laws project.laws.uno --proofs project.proofs.uno
uno build [--out dir] [--target posix|web] [--] <file.uno>
uno run [--] <file.uno> [args...] # check → POSIX compile → exec
uno <file.uno> [args...]         # same (shebang / direct)
uno lsp
uno help | version
```

Builds default to the native target and `dist` output directory. Unknown,
duplicate, empty or missing option values fail with exit 2 before writing files.
Options can appear before `--`; arguments after `--` are source paths. `run`
passes every argument after its source path to the application unchanged.
Each build owns one entry's complete dependency graph and artifact manifest.
Build separate applications with separate invocations and output directories.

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
  `uno:`, `posix:`, `pkg:`, and `file:` imports.
- `web` emits browser-compatible ESM. It accepts `uno:`, `web:`, `pkg:`, and `file:`
  imports and packages only the portable web runtime.

Target boundaries are checked before emission: POSIX builds reject `web:` and
web builds reject `posix:`, including imports reached through a `pkg:` module.
There is no Node.js target or `nodejs:` package.

Web compilation emits ESM, declared extern files, the runtime, and an explicit
`uno-web.json` artifact graph. The optional [development package](packages/dev/README.md)
assembles that graph and transitive JavaScript dependencies into deployable ESM;
the compiler does not parse third-party JavaScript or require npm. The native
[web serving package](packages/web/README.md) composes the existing HTTP and
reactor APIs without adding an application framework to the language.

The [Commerce](examples/commerce/README.md) and [dashboard](examples/dashboard/README.md)
ports exercise native servers, shared schemas and compiled browser code. Their
documentation states the upstream provenance, deployment modes and current
verification limits.

### Module names

An import names its module with a scheme and a one- or two-level name:

| Scheme | Contents |
|--------|----------|
| `uno:` | Portable language library: types and collections (`uno:list`, `uno:u64`, `uno:json`, …) at the top level, and the groups `uno:bytes/builder`, `uno:text/{builder,bounded,unicode,regex,glob}`, `uno:time/{date,datetime}`, `uno:http/client_protocol`, `uno:url/percent` and `uno:ffi/storage` |
| `posix:` | Operating-system capabilities (`posix:fs`, `posix:process`, …) and the groups `posix:io/`, `posix:net/`, `posix:compress/`, `posix:crypto/` and `posix:ffi/`; see [the POSIX library](docs/posix-stdlib.md) |
| `web:` | Browser capabilities: `web:clock`, `web:crypto`, `web:net/http_client`, `web:net/ws` |
| `pkg:` | [First-party packages](packages/README.md), distributed with the compiler but not part of the standard library: `pkg:postgres/`, `pkg:aws/`, `pkg:formats/` and `pkg:web/` |
| `file:` | Your own modules, by path |

Modules below an `internal/` directory are private to the standard library.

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
| `packages/` | First-party `pkg:` packages and development tooling |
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
| `UNO_OPT_BIN` | Exact LLVM `opt` path used for the mandatory pre-link IR verifier |
| `UNO_CLANG_BIN` | Explicit Clang override; otherwise use the verifier's LLVM directory |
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
