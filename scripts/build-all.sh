#!/usr/bin/env bash
# Build everything needed for day-to-day Ono work:
#   - release `ono` (compiler + LSP)
#   - install that binary to ~/.cargo/bin/ono (for PATH / Zed)
#   - sync tree-sitter highlight queries into the Zed extension
#   - regenerate/test tree-sitter grammar + build parser WASM
#     → zed-extension/grammars/ono.wasm (what highlighting actually loads)
#   - release Zed extension WASM → zed-extension/extension.wasm
#
# Usage:
#   ./scripts/build-all.sh
#   ./scripts/build-all.sh --skip-grammar   # skip generate/test + grammar wasm
#   ./scripts/build-all.sh --skip-extension # only build + install ono
#   ./scripts/build-all.sh --skip-install   # do not write ~/.cargo/bin/ono
#   ONO_SKIP_EDITOR=1 ./scripts/build-all.sh  # same as --skip-extension
#   ONO_SKIP_INSTALL=1 ./scripts/build-all.sh # same as --skip-install
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

SKIP_GRAMMAR=0
SKIP_EXTENSION=0
SKIP_INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --skip-grammar) SKIP_GRAMMAR=1 ;;
    --skip-extension) SKIP_EXTENSION=1 ;;
    --skip-install) SKIP_INSTALL=1 ;;
    -h|--help)
      sed -n '2,18p' "$0" | sed 's/^# \?//'
      exit 0
      ;;
    *)
      echo "unknown flag: $arg (try --help)" >&2
      exit 2
      ;;
  esac
done

if [[ "${ONO_SKIP_EDITOR:-}" == "1" ]]; then
  SKIP_EXTENSION=1
fi
if [[ "${ONO_SKIP_INSTALL:-}" == "1" ]]; then
  SKIP_INSTALL=1
fi

log() { printf '==> %s\n' "$*"; }

log "cargo build --release (ono + LSP)"
cargo build --release

if [[ "$SKIP_INSTALL" -eq 1 ]]; then
  log "skipping cargo install (--skip-install / ONO_SKIP_INSTALL=1)"
else
  # --force overwrites a previous install so Zed/PATH see this build.
  # cargo install rebuilds from source (separate from target/release above).
  log "cargo install --path . --force --locked → ~/.cargo/bin/ono"
  cargo install --path . --force --locked
fi

if [[ "$SKIP_EXTENSION" -eq 1 ]]; then
  log "skipping editor pieces (--skip-extension / ONO_SKIP_EDITOR=1)"
  log "done: $ROOT/target/release/ono"
  if [[ "$SKIP_INSTALL" -eq 0 ]]; then
    log "installed: ${CARGO_HOME:-$HOME/.cargo}/bin/ono"
  fi
  exit 0
fi

log "sync tree-sitter queries → zed-extension/languages/ono/"
mkdir -p zed-extension/languages/ono
# Only copy query files that the extension ships (avoid wiping extension-only scm).
for f in highlights brackets indents locals outline textobjects; do
  src="tree-sitter-ono/queries/${f}.scm"
  if [[ -f "$src" ]]; then
    cp -f "$src" "zed-extension/languages/ono/${f}.scm"
  fi
done

# Zed checks out the pinned grammar into zed-extension/grammars/ono (gitignored).
# A dirty tree there blocks `git checkout <rev>` and the whole language fails to load.
if [[ -d zed-extension/grammars/ono/.git ]] || [[ -f zed-extension/grammars/ono/.git ]]; then
  if [[ -n "$(git -C zed-extension/grammars/ono status --porcelain 2>/dev/null || true)" ]]; then
    log "reset dirty zed-extension/grammars/ono checkout (Zed needs a clean pin)"
    git -C zed-extension/grammars/ono reset --hard HEAD >/dev/null
    git -C zed-extension/grammars/ono clean -fd >/dev/null
  fi
fi

if [[ "$SKIP_GRAMMAR" -eq 0 ]]; then
  if ! command -v npx >/dev/null 2>&1; then
    echo "error: npx required for grammar build (or pass --skip-grammar)" >&2
    exit 1
  fi
  if [[ ! -d tree-sitter-ono ]]; then
    echo "error: tree-sitter-ono/ missing (or pass --skip-grammar)" >&2
    exit 1
  fi

  log "tree-sitter generate + test"
  (
    cd tree-sitter-ono
    if [[ -x node_modules/.bin/tree-sitter ]]; then
      TS=./node_modules/.bin/tree-sitter
    else
      # Prefer lockfile-installed CLI when present; else npx.
      if [[ -f package-lock.json ]]; then
        npm ci --silent 2>/dev/null || npm install --silent
      fi
      if [[ -x node_modules/.bin/tree-sitter ]]; then
        TS=./node_modules/.bin/tree-sitter
      else
        TS="npx --no-install tree-sitter"
        # Fall back to fetch only if local install failed.
        if ! $TS --version >/dev/null 2>&1; then
          TS="npx --yes tree-sitter"
        fi
      fi
    fi
    $TS generate
    $TS test
  )

  # Parser WASM is separate from extension.wasm (Rust LSP bridge). Stale
  # grammars/ono.wasm + new queries (e.g. produce_expression) breaks
  # highlighting entirely. Always rebuild when grammar is not skipped.
  log "tree-sitter build --wasm → zed-extension/grammars/ono.wasm"
  mkdir -p zed-extension/grammars
  (
    cd tree-sitter-ono
    rm -f tree-sitter-ono.wasm
    if [[ -x node_modules/.bin/tree-sitter ]]; then
      TS=./node_modules/.bin/tree-sitter
    else
      TS="npx --yes tree-sitter"
    fi
    $TS build --wasm
    if [[ ! -f tree-sitter-ono.wasm ]]; then
      echo "error: tree-sitter build --wasm did not produce tree-sitter-ono.wasm" >&2
      exit 1
    fi
    cp -f tree-sitter-ono.wasm ../zed-extension/grammars/ono.wasm
  )
  log "wrote zed-extension/grammars/ono.wasm ($(wc -c < zed-extension/grammars/ono.wasm | tr -d ' ') bytes)"

  # Pin Zed [grammars.ono] to a file:// git URL + rev so Install Dev Extension
  # can fetch the grammar. Prefer a nested git at tree-sitter-ono/; otherwise
  # mirror sources into a gitignored pin repo under zed-extension/grammars/
  # (monorepo / worktree layouts have no nested .git there).
  if [[ -d tree-sitter-ono/.git ]] || [[ -f tree-sitter-ono/.git ]]; then
    GRAMMAR_URL="file://${ROOT}/tree-sitter-ono"
    GRAMMAR_REV="$(git -C tree-sitter-ono rev-parse HEAD)"
    log "pin grammars.ono from nested tree-sitter-ono git rev=${GRAMMAR_REV}"
  else
    PIN_REPO="${ROOT}/zed-extension/grammars/ono-src"
    log "tree-sitter-ono has no .git; creating pin repo at zed-extension/grammars/ono-src"
    rm -rf "$PIN_REPO"
    mkdir -p "$PIN_REPO"
    # Prefer rsync; fall back to tar if rsync is missing.
    if command -v rsync >/dev/null 2>&1; then
      rsync -a \
        --exclude node_modules \
        --exclude build \
        --exclude .git \
        --exclude '*.wasm' \
        "${ROOT}/tree-sitter-ono/" "$PIN_REPO/"
    else
      tar -C "${ROOT}/tree-sitter-ono" \
        --exclude node_modules \
        --exclude build \
        --exclude .git \
        --exclude '*.wasm' \
        -cf - . | tar -C "$PIN_REPO" -xf -
    fi
    (
      cd "$PIN_REPO"
      git init -q
      # Identity only for this local pin commit (not used for publishing).
      git -c user.email=ono-build@localhost -c user.name=ono-build add -A
      git -c user.email=ono-build@localhost -c user.name=ono-build \
        commit -q --allow-empty -m "ono grammar pin for Zed dev extension"
    )
    GRAMMAR_URL="file://${PIN_REPO}"
    GRAMMAR_REV="$(git -C "$PIN_REPO" rev-parse HEAD)"
    log "pin grammars.ono from local pin repo rev=${GRAMMAR_REV}"
  fi

  python3 - "$ROOT/zed-extension/extension.toml" "$GRAMMAR_URL" "$GRAMMAR_REV" <<'PY'
import re, sys
path, url, rev = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(path, encoding="utf-8").read()
# Only rewrite [grammars.ono] (not the top-level extension repository= field).
pattern = r'(?ms)(\[grammars\.ono\]\s*\n)(.*?)(?=\n\[|\n# Future publish|\Z)'
m = re.search(pattern, text)
if not m:
    sys.stderr.write("error: [grammars.ono] section not found in extension.toml\n")
    sys.exit(1)
section = m.group(2)
section2, n1 = re.subn(
    r'(?m)^repository = ".*"$',
    f'repository = "{url}"',
    section,
    count=1,
)
section3, n2 = re.subn(
    r'(?m)^rev = ".*"$',
    f'rev = "{rev}"',
    section2,
    count=1,
)
if n1 != 1 or n2 != 1:
    sys.stderr.write(
        f"error: failed to pin [grammars.ono] (repo={n1}, rev={n2})\n"
    )
    sys.exit(1)
text2 = text[: m.start(2)] + section3 + text[m.end(2) :]
open(path, "w", encoding="utf-8").write(text2)
PY
else
  log "skip grammar (--skip-grammar)"
fi

log "ensure wasm32-wasip2 target"
if command -v rustup >/dev/null 2>&1; then
  rustup target add wasm32-wasip2 >/dev/null 2>&1 || true
fi

log "cargo build --release --target wasm32-wasip2 (zed extension)"
cargo build --release --target wasm32-wasip2 --manifest-path zed-extension/Cargo.toml

WASM_SRC="zed-extension/target/wasm32-wasip2/release/zed_ono.wasm"
# Some cargo layouts put the artifact under the workspace target dir.
if [[ ! -f "$WASM_SRC" ]]; then
  WASM_SRC="target/wasm32-wasip2/release/zed_ono.wasm"
fi
if [[ ! -f "$WASM_SRC" ]]; then
  echo "error: could not find zed_ono.wasm after build" >&2
  exit 1
fi

cp -f "$WASM_SRC" zed-extension/extension.wasm
log "wrote zed-extension/extension.wasm ($(wc -c < zed-extension/extension.wasm | tr -d ' ') bytes)"

log "done"
echo "  binary:    $ROOT/target/release/ono"
if [[ "$SKIP_INSTALL" -eq 0 ]]; then
  echo "  installed: ${CARGO_HOME:-$HOME/.cargo}/bin/ono"
fi
echo "  grammar:   $ROOT/zed-extension/grammars/ono.wasm"
echo "  extension: $ROOT/zed-extension/extension.wasm"
echo "  (Zed: reinstall Ono dev extension + restart language server if needed)"
