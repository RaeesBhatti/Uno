# Ono POSIX tooling (shebang scripts)

Project automation is plain Ono scripts. Their shebang invokes the repository's
`./bin/ono run` explicitly, so a legacy Cargo-installed Ono earlier on `PATH`
cannot intercept them. No `ono-tools` binary needs rebuilding.

| Path | Role |
|------|------|
| `lib.ono` | Shared helpers (library — not an entry) |
| `gates.ono` | Gate implementations (library) |
| `validate.ono` | All gating suites |
| `bootstrap.ono` | Fixed-point seed rebuild + validate |
| `build-all.ono` | Compiler bootstrap/install + Tree-sitter and Zed artifacts |
| `install.ono` | Install `bin/ono` to a prefix |
| `check-parity.ono` | Frozen check accept/reject |
| `closures.ono` | Higher-order / capture corpus |
| `stdlib.ono` | POSIX dict / bytes / JSON |
| `cross-target.ono` | Triple + `file(1)` arch |
| `lsp-smoke.ono` | LSP diagnostics |
| `lsp-parity-client.ono` | Black-box LSP feature, workspace, and 128 KiB pressure gate |
| `recovery.ono` | Parser recovery fail-fast |
| `llvm-smoke.ono` | llvm_equiv golden exits |

## Requirements

- Seed compiler **`bin/ono`** in the repository
- Run from the **repo root** so relative paths resolve
- `clang` for POSIX builds performed by the gates
- Full editor build: Node/npm, Emscripten or a running Docker-compatible
  daemon, Rust/rustup, and Cargo

```sh
export ONO_STACK_SIZE=67108864    # recommended for selfhost rebuilds
export ONO_MAX_HEAP_BYTES=402653184 # normal and bootstrap managed-heap ceiling
```

## Usage

```sh
./tools/validate.ono              # all gates against bin/ono
./tools/validate.ono ./bin/ono
./tools/check-parity.ono
./tools/closures.ono
./tools/bootstrap.ono             # adaptive temp stages + validate + promote bin/ono
./tools/bootstrap.ono ./bin/ono
./tools/install.ono               # → ~/.local/bin/ono
./tools/install.ono /usr/local
./tools/build-all.ono             # bootstrap + install + grammar + Zed WASMs
./tools/build-all.ono --skip-grammar
./tools/build-all.ono --skip-extension --skip-install

# same via explicit run:
./bin/ono run tools/validate.ono ./bin/ono
```

Optional first argument (where applicable) is the compiler path. Override with
`ONO_BIN` when no arg is given.

| Variable | Purpose |
|----------|---------|
| `ONO_BIN` | Default compiler if no path arg |
| `ONO_STACK_SIZE` | Stack for large selfhost builds |
| `ONO_MAX_HEAP_BYTES` | Managed-heap cap (default and bootstrap: 384 MiB) |
| `ONO_TIMEOUT_BIN` | Path to GNU/coreutils `timeout` used by bounded gate processes |
| `ONO_OPT_BIN` | Exact LLVM `opt` executable used by the mandatory pre-link verifier |
| `ONO_CLANG_BIN` | Override the Clang executable entered only after verification succeeds |
| `ONO_TARGET_TRIPLE` | IR + clang `-target` (cross-target gate sets this itself) |
| `ONO_SKIP_EDITOR` | `1` skips all Tree-sitter/Zed build steps in `build-all.ono` |
| `ONO_SKIP_INSTALL` | `1` leaves the promoted compiler only at `bin/ono` |
