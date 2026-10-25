# Uno POSIX tooling (shebang scripts)

Project automation is plain Uno scripts. Their shebang invokes the repository's
`./bin/uno run` explicitly, so another `uno` earlier on `PATH` (such as an
older install) cannot intercept them. No `uno-tools` binary needs rebuilding.

On this Linux workstation, prefix every build, bootstrap, benchmark and test
command with `tools/safe-build --`. For example:

```sh
tools/safe-build -- ./tools/validate.uno /absolute/path/to/linux/compiler
```

The guard applies one shared kernel memory/CPU/task budget, inherited CPU
affinity and a cross-worktree build lock. A refusal or pressure failure requires
investigation; do not run the same command outside the guard. Bootstrap retains
source, library and validated stages under ignored `dist/uno-bootstrap.*` so
they survive a reboot.

| Path | Role |
|------|------|
| `lib.uno` | Shared helpers (library — not an entry) |
| `gates.uno` | Gate implementations (library) |
| `validate.uno` | All compiler, runtime, distribution, package and example release gates |
| `bootstrap.uno` | Fixed-point seed rebuild + validate |
| `build-all.uno` | Compiler bootstrap/install + Tree-sitter and Zed artifacts |
| `install.uno` | Install `bin/uno` to a prefix |
| `check-parity.uno` | Frozen check accept/reject |
| `closures.uno` | Higher-order / capture corpus |
| `stdlib.uno` | POSIX dict / bytes / JSON |
| `cross-target.uno` | Host default/explicit triple, executable machine, execution and target rejection |
| `lsp-smoke.uno` | LSP diagnostics |
| `lsp-parity-client.uno` | Black-box LSP feature, workspace, and 128 KiB pressure gate |
| `recovery.uno` | Parser recovery fail-fast |
| `llvm-smoke.uno` | llvm_equiv golden exits |

## Requirements

- Seed compiler **`bin/uno`** in the repository
- Run from the **repo root** so relative paths resolve
- LLVM `opt` and `clang` for POSIX builds and production LLVM runtime probes;
  the List probe requires both executables in the directory containing
  `UNO_OPT_BIN` (or the `opt` resolved from `PATH`)
- Node/npm and `npm ci --prefix packages/dev` for the optional web packager
- PostgreSQL `initdb`, `pg_ctl`, `psql`, and `createdb` on `PATH`; validation
  must run as a non-root user because it creates a real temporary database
- Chromium on `PATH`, or an explicit `CHROMIUM_BIN`, for the compiled
  script-state HTML tokenizer security regression
- Full editor build: Node/npm, Emscripten or a running Docker-compatible
  daemon, Rust/rustup, and Cargo

```sh
export UNO_STACK_SIZE=67108864    # recommended for selfhost rebuilds
export UNO_MAX_HEAP_BYTES=402653184 # normal and bootstrap managed-heap ceiling
```

## Usage

```sh
./tools/validate.uno              # all gates against bin/uno
./tools/validate.uno ./bin/uno
./tools/check-parity.uno
./tools/closures.uno
./tools/bootstrap.uno             # adaptive temp stages + validate + promote bin/uno
./tools/bootstrap.uno ./bin/uno
./tools/install.uno               # → ~/.local/bin/uno
./tools/install.uno /usr/local
./tools/build-all.uno             # bootstrap + install + grammar + Zed WASMs
./tools/build-all.uno --skip-grammar
./tools/build-all.uno --skip-extension --skip-install

# same via explicit run:
./bin/uno run tools/validate.uno ./bin/uno
```

Optional first argument (where applicable) is the compiler path. Override with
`UNO_BIN` when no arg is given.

For a quick iteration, select a gate with an explicit compiler argument:

```sh
tools/safe-build --wait-lock 3600 -- ./bin/uno run --native-profile fast tools/validate.uno ./bin/uno posix_programs
```

Compile the validation harness once to run the suite or reuse it for several
selected gates. Run these commands from the repository root:

```sh
tools/safe-build --wait-lock 3600 -- ./bin/uno build tools/validate.uno --target posix --native-profile fast --out dist/validation
tools/safe-build --wait-lock 3600 -- dist/validation/validate ./bin/uno  # entire suite
tools/safe-build --wait-lock 3600 -- dist/validation/validate ./bin/uno compiler_boundary_contracts
```

The compiled harness is a snapshot: rebuild it after changing validation code.
Independent POSIX fixture builds and reviewed Node runner groups use
`min(OS CPU affinity, 4)` workers. Captured diagnostics are printed in manifest
order after all workers finish, including failures. Fixture execution and IR
assertions remain ordered; dependent commerce build/test steps stay sequential.
Semantic-only native fixtures use `fast`; stack/heap bounds, tail calls, scaling,
timing, sanitizers and profile/cache contracts retain their release builds.
Temporary directories follow `TMPDIR`, including the directory assigned by the
guard. Admission waits are separate from gate execution time.

| Variable | Purpose |
|----------|---------|
| `UNO_BIN` | Default compiler if no path arg |
| `UNO_STACK_SIZE` | Stack for large selfhost builds |
| `UNO_MAX_HEAP_BYTES` | Managed-heap cap (default and bootstrap: 384 MiB) |
| `UNO_OPT_BIN` | Exact LLVM `opt` executable used by the mandatory pre-link verifier |
| `UNO_CLANG_BIN` | Override the Clang executable entered only after verification succeeds |
| `UNO_TARGET_TRIPLE` | Explicit supported native target; absence selects the compiler host |
| `CHROMIUM_BIN` | Chromium executable for the script-state HTML tokenizer security test |
| `UNO_SKIP_EDITOR` | `1` skips all Tree-sitter/Zed build steps in `build-all.uno` |
| `UNO_SKIP_INSTALL` | `1` leaves the promoted compiler only at `bin/uno` |

Captured compiler and gate commands use the native process API's explicit
deadline and output limits. Gates that inherit terminal streams require GNU
`timeout` in `PATH`; a missing executable fails the gate.

## Release validation

`gates.validate` is the shared release gate used by `validate.uno` and compiler
bootstrap promotion. It invokes the actual runners with bounded subprocesses.
New release runners inherit stdout/stderr and report their real exit status;
missing prerequisites fail the relevant group. Optional packages are optional
for Uno consumers, but are included in full repository release validation.
Their Node/esbuild dependencies remain developer tooling outside the compiler.

| Gate | Production boundary exercised |
|------|-------------------------------|
| `compiler_proofs` | Production proof CLI and `proof-import-erasure.mjs`, which checks erased bindings, retained canonical imports and real emitted module initialization |
| `web_programs` | Compiled web fixtures, Todo SSR/resume, `app-state-boundary.mjs` with compiled Todo and state codec, and `script-state-html.mjs` with those same artifacts through Chromium |
| `web_runtime_contracts` | `web-boundaries.mjs`, `web-list-efficiency.mjs`, and `dict-history-memory.mjs` |
| `native_runtime_contracts` | `native-list-efficiency.mjs` and `native-invocation.mjs` verify and link production LLVM, including nullary callbacks and the pinned concurrent library-root snapshot; native `native_list_traversal.uno` and `nullary_callback.uno` exercise compiler lowering |
| `distribution_contracts` | `installed-distribution.mjs` installs and executes outside the repository; `web-module-identity.mjs` builds real relocated source graphs |
| `optional_web_packages` | `web-assets.mjs` and commerce `assembly.test.mjs` use the real esbuild resolver; `web-package-server.mjs` exercises the compiled optional native package over TCP/HTTP |
| `example_integrations` | `examples/commerce/test.mjs` and `examples/dashboard/integration.mjs`, including a real temporary PostgreSQL server |
| `cross_target` | `native-target.mjs` checks host default and explicit target, LLVM triple, ELF/Mach-O machine, exit 42, and rejection of empty/unsupported triples before artifacts are emitted |

For individual investigations, run the same entrypoints directly:

```sh
npm ci --prefix packages/dev
node --test tests/web-boundaries.mjs tests/web-list-efficiency.mjs tests/dict-history-memory.mjs
node tests/native-list-efficiency.mjs /absolute/llvm/bin
node tests/native-invocation.mjs /absolute/llvm/bin
node --test tests/web-assets.mjs examples/commerce/assembly.test.mjs
node tests/native-target.mjs ./bin/uno
node tests/installed-distribution.mjs ./bin/uno
node tests/web-module-identity.mjs ./bin/uno

host_triple=$(node tests/native-target.mjs --host-triple)
node tests/web-package-server.mjs ./bin/uno "$host_triple"
node examples/commerce/test.mjs ./bin/uno "$host_triple"
node examples/dashboard/integration.mjs ./bin/uno "$host_triple"

# Supply real artifacts from the current compiler; omitting these arguments
# exercises only host/surface checks and is not release validation.
node tests/app-state-boundary.mjs /absolute/todo/main.mjs /absolute/todo/std/uno/script_state.mjs
node tests/script-state-html.mjs /absolute/todo/std/uno/script_state.mjs /absolute/todo/main.mjs
```

The Chromium regression verifies HTML tokenization and script-state safety. The
example runners exercise real HTTP, persistence and emitted handlers; application
mounting, interactions and layout still require separate live-browser QA.
Syntax checks or historical compiler artifacts do not certify a current release.

## Configured cross-system validation

The `cross_target` gate always requires runnable host-native output. It does not
try macOS builds on Linux or report a foreign executable's failed run as success.
Supported targets are `x86_64-unknown-linux-gnu`, `aarch64-unknown-linux-gnu`,
`x86_64-apple-macosx14.0.0`, and `arm64-apple-macosx14.0.0`.

Cross-system builds are a separate configured check: provide the destination
SDK/sysroot and linker through an explicit `UNO_CLANG_BIN` wrapper that forwards
all compiler arguments, set `UNO_TARGET_TRIPLE` to the destination target, and
build a real fixture. Verify its LLVM triple and actual ELF/Mach-O machine, then
run it on the destination system or an explicitly configured emulator and
require the expected exit. Missing sysroots, unsupported targets and execution
failures are failures; there is no architecture fallback or implied cross-build
coverage from the host-native gate.
