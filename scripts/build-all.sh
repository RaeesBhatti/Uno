#!/usr/bin/env bash
# Build everything needed for day-to-day Ono work:
#   - release `ono` (compiler + LSP)
#   - sync tree-sitter highlight queries into the Zed extension
#   - regenerate/test tree-sitter grammar + build parser WASM
#     → zed-extension/grammars/ono.wasm (what highlighting actually loads)
#   - release Zed extension WASM → zed-extension/extension.wasm
#
# Usage:
#   ./scripts/build-all.sh
#   ./scripts/build-all.sh --skip-grammar   # skip generate/test + grammar wasm
#   ./scripts/build-all.sh --skip-extension # only build ono
#   ONO_SKIP_EDITOR=1 ./scripts/build-all.sh  # same as --skip-extension
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

SKIP_GRAMMAR=0
SKIP_EXTENSION=0
for arg in "$@"; do
  case "$arg" in
    --skip-grammar) SKIP_GRAMMAR=1 ;;
    --skip-extension) SKIP_EXTENSION=1 ;;
    -h|--help)
      sed -n '2,16p' "$0" | sed 's/^# \?//'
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

log() { printf '==> %s\n' "$*"; }

log "cargo build --release (ono + LSP)"
cargo build --release

if [[ "$SKIP_EXTENSION" -eq 1 ]]; then
  log "skipping editor pieces (--skip-extension / ONO_SKIP_EDITOR=1)"
  log "done: $ROOT/target/release/ono"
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

  # Pin Zed grammar to this checkout's absolute path + HEAD rev so Install Dev
  # Extension works on any machine after build-all (no stale/other-user paths).
  if [[ -d tree-sitter-ono/.git ]] || [[ -f tree-sitter-ono/.git ]]; then
    GRAMMAR_REV="$(git -C tree-sitter-ono rev-parse HEAD)"
    GRAMMAR_URL="file://${ROOT}/tree-sitter-ono"
    log "pin zed-extension/extension.toml grammars.ono rev=${GRAMMAR_REV}"
    python3 - "$ROOT/zed-extension/extension.toml" "$GRAMMAR_URL" "$GRAMMAR_REV" <<'PY'
import re, sys
path, url, rev = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(path, encoding="utf-8").read()
text2, n1 = re.subn(
    r'(?m)^repository = ".*"$',
    f'repository = "{url}"',
    text,
    count=1,
)
text3, n2 = re.subn(
    r'(?m)^rev = ".*"$',
    f'rev = "{rev}"',
    text2,
    count=1,
)
if n1 != 1 or n2 != 1:
    sys.stderr.write(f"error: failed to pin extension.toml (repo={n1}, rev={n2})\n")
    sys.exit(1)
open(path, "w", encoding="utf-8").write(text3)
PY
  else
    echo "error: tree-sitter-ono is not a git checkout; cannot pin rev" >&2
    exit 1
  fi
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
echo "  grammar:   $ROOT/zed-extension/grammars/ono.wasm"
echo "  extension: $ROOT/zed-extension/extension.wasm"
echo "  (Zed: reinstall Ono dev extension + restart language server if needed)"
