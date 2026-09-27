# Uno POSIX tooling (shebang scripts)

Project automation is plain Uno scripts. Their shebang invokes the repository's
`./bin/uno run` explicitly, so another `uno` earlier on `PATH` (such as an
older install) cannot intercept them. No `uno-tools` binary needs rebuilding.

| Path | Role |
|------|------|
| `lib.uno` | Shared helpers (library — not an entry) |
| `gates.uno` | Gate implementations (library) |
| `validate.uno` | All gating suites, including compiler and List source-proof gates |
| `bootstrap.uno` | Fixed-point seed rebuild + validate |
| `build-all.uno` | Compiler bootstrap/install + Tree-sitter and Zed artifacts |
| `install.uno` | Install `bin/uno` to a prefix |
| `check-parity.uno` | Frozen check accept/reject |
| `closures.uno` | Higher-order / capture corpus |
| `stdlib.uno` | POSIX dict / bytes / JSON |
| `cross-target.uno` | Triple + `file(1)` arch |
| `lsp-smoke.uno` | LSP diagnostics |
| `lsp-parity-client.uno` | Black-box LSP feature, workspace, and 128 KiB pressure gate |
| `recovery.uno` | Parser recovery fail-fast |
| `llvm-smoke.uno` | llvm_equiv golden exits |

## Requirements

- Seed compiler **`bin/uno`** in the repository
- Run from the **repo root** so relative paths resolve
- `clang` for POSIX builds performed by the gates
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

| Variable | Purpose |
|----------|---------|
| `UNO_BIN` | Default compiler if no path arg |
| `UNO_STACK_SIZE` | Stack for large selfhost builds |
| `UNO_MAX_HEAP_BYTES` | Managed-heap cap (default and bootstrap: 384 MiB) |
| `UNO_TIMEOUT_BIN` | Path to GNU/coreutils `timeout` used by bounded gate processes |
| `UNO_OPT_BIN` | Exact LLVM `opt` executable used by the mandatory pre-link verifier |
| `UNO_CLANG_BIN` | Override the Clang executable entered only after verification succeeds |
| `UNO_TARGET_TRIPLE` | IR + clang `-target` (cross-target gate sets this itself) |
| `UNO_SKIP_EDITOR` | `1` skips all Tree-sitter/Zed build steps in `build-all.uno` |
| `UNO_SKIP_INSTALL` | `1` leaves the promoted compiler only at `bin/uno` |
