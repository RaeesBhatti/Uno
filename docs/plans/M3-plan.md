# M3 plan — formatter (`ono fmt`)

Status: M3 is reopened for the mandatory host and source-organization
prerequisite. No remaining formatter change may begin until §4 is green.
Repository evidence was recomputed on 2026-07-18 from the working tree, not
from the index or the historical plan.

## 0. Authority, scope, and invariant

Apply ground truth in this order:

1. The only compiler/tooling build and run host is exactly
   `aarch64-apple-darwin`. First-party support branches, tests, and support
   claims for every other host are removed. This does not remove Ono
   language-level extern/platform types, web interfaces, ESM/Node output, or
   CRLF source behavior.
2. Every production `src/**/*.rs` file, including a file containing
   `#[cfg(test)]` code, has at most 5,000 physical lines. A fail-closed
   `tests/source_layout.rs` enforces this before formatter work and at every
   later gate.
3. `ono-spec.md` defines the language; `PLAN.md` defines milestone scope;
   `DECISIONS.md` resolves spec-silent cases; `AGENTS.md` defines engineering
   constraints; live source, tests, diagnostics, and commands describe current
   reality.

The prerequisite is a move-only reorganization plus deletion of unsupported
host code. On `aarch64-apple-darwin` it must change neither observable behavior
nor public API. It may not add wrappers, duplicate schemas or algorithms,
reorder declarations for convenience, or expose implementation details.

After the prerequisite, M3 completes the syntax-directed §6.4 formatter:
spacing and label normalization, canonical pipeline wrapping, byte
idempotence, exact span-erased parse-tree preservation, and preservation of
comments, doc ownership, intentional blank lines, raw carriers, and every
written AST vector order. R-M3-1 leaves resolved declaration-order label
permutation to M4.

## 1. Current production Rust audit

### 1.1 Physical-line definition and complete count

A physical line is a byte sequence terminated by LF, plus one final
unterminated nonempty sequence. CRLF is one line. This definition is
independent of Rust syntax and counts comments, blanks, and `#[cfg(test)]`
regions. The 2026-07-18 counts are:

| Current path | Physical lines | Disposition |
|---|---:|---|
| `src/fmt.rs` | 9,873 | violation; split before all formatter work |
| `src/cli.rs` | 3,706 | watch band; map and extract cohesive unit tests |
| `src/parser/expr.rs` | 3,060 | below watch band; no split |
| `src/parser/decl.rs` | 2,317 | no split |
| `src/lexer.rs` | 2,213 | no split |
| `src/parser/mod.rs` | 1,737 | no split |
| `src/diag.rs` | 1,288 | no split; host-only cleanup |
| `src/ast.rs` | 1,002 | no split |
| `src/parser/pat.rs` | 834 | no split |
| `src/lib.rs` | 392 | no split; exact-host guard |
| `src/operator.rs` | 330 | no split |
| `src/parser/test_util.rs` | 272 | no split |
| `src/worker.rs` | 268 | no split |
| `src/token.rs` | 172 | no split |
| `src/main.rs` | 28 | no split |
| `src/test_vis.rs` | 17 | uncompiled scratch duplicate; delete before baseline |
| **Current total** | **27,509** | one violation, one watch-band file, one orphan |
| **Post-scratch-deletion total** | **27,492** | baseline before host pruning and moves |

The watch band is 3,500–5,000 lines. It is an audit trigger, not a second
arbitrary limit. Files below it remain intact unless a stable responsibility
boundary is independently proved. `src/test_vis.rs` is not declared by any
module or Cargo target and duplicates `Printer`/`emit_decl`; its small size
does not make it production-owned.

Recompute with:

```sh
while IFS= read -r f; do
  awk -v file="$f" 'END { printf "%5d %s\n", NR, file }' "$f"
done < <(rg --files src -g '*.rs' | sort)
```

`awk`'s `NR` supplies the intended text-line check for valid Rust sources; the
repository test in §5 uses bytes so an unterminated final line is explicit and
read/metadata failures cannot disappear.

### 1.2 `src/fmt.rs`: concrete responsibility and calls

| Current lines/declarations | Owned responsibility | Calls/data direction | Destination |
|---|---|---|---|
| 1–378 except `INDENT`: public result/warning/error types; `format`, `format_on_managed_worker`, `format_on_worker` | stable public facade, exact-origin check, worker boundary, two-pass orchestration | callers → `format` → worker → warnings → measure/emit → validation | remain `src/fmt.rs` |
| 21: `INDENT` | printer-owned indentation token | printer core/syntax → one canonical indentation value | `src/fmt/printer.rs` |
| 379–1,154: `validate_candidate`, AST difference walkers, `RawCarrier`, carrier collectors | fail-closed candidate re-lex/reparse and AST/order/raw-carrier equality | orchestration → validation → lexer/parser/AST; no printer call | remain |
| 1,155–2,536: `StableTrivia`, `SyntaxAnchor`, landmarks, retained groups, doc attachment | one source of truth for anchored trivia and erased-group identity | validation → landmark collectors → immutable AST/trivia/tokens | remain |
| 2,537–2,792: warning collection/walkers | syntax-directed warning sites and monotone source coordinates | orchestration → warnings → AST/tokens/`SourceFile` | remain |
| 2,793–2,799: `EmitMode` | printer pass state | `Printer` constructors/output only | `src/fmt/printer.rs` |
| 2,800–2,905: reserve/test seams, `GroupIndex` | facade reservation and shared group index | facade and tests consume; `GroupIndex` also serves trivia validation | remain |
| 2,906–3,603: `Printer`, constructors, finish/module/trivia/output primitives | sole owner of mutable printer state, output buffer, indentation, token/trivia cursors, and side-aware trivia emission | facade → printer core; AST emission → core primitives | `src/fmt/printer.rs` |
| 3,604–4,537: imports, declarations, generics, params, constructors, types | AST-directed declaration/type token and list layout | module printer → declaration/type emitters → printer primitives and measurement | `src/fmt/printer/syntax.rs` |
| 4,538–4,603: `measure_flat_single_ctor_inline`, `measure_flat_type` | flat type/constructor measurement | syntax emitters → measurement; no output mutation | `src/fmt/printer/syntax/measure.rs` |
| 4,604–6,680 except 4,717–4,756, and 6,698–7,027: blocks, expressions, groups, pipelines, if/match, args, lists, records | AST-directed expression/block emission and preservation-aware grouping | declaration emitters → expression emitters recursively → printer primitives/measurement/operator table | `src/fmt/printer/syntax.rs` |
| 4,717–4,756: `line_is_only_indent`, `has_trivia_in`, `trivia_range_first` | shared printer trivia/output queries called by both core and syntax emitters | printer core and descendants → private `Printer` state | `src/fmt/printer.rs` |
| 6,681–6,697: `measure_args_flat` | flat argument width | expression measurement → argument measurement recursively; no output mutation | `src/fmt/printer/syntax/measure.rs` |
| 7,028–7,102: `measure_flat_pattern` | flat pattern measurement | pattern/list emitters → measurement | `src/fmt/printer/syntax/measure.rs` |
| 7,103–7,467: pattern/template/raw-carrier emission | AST-directed pattern and exact source-carrier output | expression/let emitters → pattern/template emitters → tokens/source slice | `src/fmt/printer/syntax.rs` |
| 7,468–8,199: `measure_flat_expr*`, physical-column advancement through `advance_col_for_flat_block_body`, pipeline fit | non-mutating flat/physical-segment measurement | syntax emitters → measurement recursively; reads AST/source only | `src/fmt/printer/syntax/measure.rs` |
| 8,201–8,288: `slice`, `push_str`, `push_raw_char`, `ensure_newline`, `emit_indent` | private source/output primitives; `push_raw_char` alone updates output/measured length/column | syntax descendants → private printer primitives; never owned by measurement | `src/fmt/printer.rs` |
| 8,292–8,299: `BetweenLayout` | closed core trivia-boundary state | printer core only | `src/fmt/printer.rs` |
| 8,301–8,467, 8,569–8,573, and 8,584–8,648 except width helpers: source/delimiter/spelling/decl-boundary helpers | shared immutable source navigation used by validation and printer | validation/printer → helpers; helpers never call emitters | remain `src/fmt.rs` |
| 8,468–8,568: `peel_parens`, `balanced_outer_syntax_aware` | test-only syntax-aware peeling regression support | formatter tests only | `src/fmt/tests.rs` |
| 8,574–8,583: `arg_element_start` | argument-list trivia attachment | argument syntax emission only | `src/fmt/printer/syntax.rs` |
| 8,585–8,619: `physical_segment_widths`, `max_physical_segment_width` | the single physical-segment width formulas | syntax/measurement → width helpers; no emitter dependency | `src/fmt/printer/syntax/measure.rs` |
| 8,649–8,770: `ParentCtx`, `OperandSide`, parenthesis decisions | one precedence/associativity policy consuming `operator` truth | syntax/measurement → parenthesis policy → `operator` | `src/fmt/printer/syntax.rs` |
| 8,772–9,873: `mod tests` | formatter private unit and negative-space tests | tests → private facade/validation/group helpers, including the moved peeling helpers | `src/fmt/tests.rs` |

The line-3,604 and line-7,468 boundaries are semantic, not size cuts:
`Printer` owns mutation and trivia; `syntax` owns AST-to-token layout;
`measure` is read-only layout prediction. The measurement tail ends after
`advance_col_for_flat_block_body` at current line 8,199. The current
8,201–8,288 primitives and the three 4,717–4,756 queries stay private in
`printer.rs`: syntax descendants may use them, but the parent facade needs no
access and `measure.rs` may neither mutate output nor own a mutable printer
primitive. `INDENT` and `EmitMode` move with the state they govern. Every width
helper moves to `measure.rs`; `arg_element_start` moves to its sole syntax
caller; no emitter may acquire a copied formula.

### 1.3 `src/cli.rs`: concrete responsibility and calls

| Current lines/declarations | Owned responsibility | Calls/data direction | Disposition |
|---|---|---|---|
| 1–438: `CliIo`, `CliInvocation`, `run`, `CheckedWriter`, dispatch/check, bounded reads | public CLI boundary, exit aggregation, checked output, diagnostic hard gate | binary/tests → `run` → dispatch/check/fmt; check → lexer/parser | remain `src/cli.rs` |
| 439–666: `FmtMode`, fmt args, `LoadedTarget`, `ValidatedEdit`, `fmt_one_file` | fmt command grammar and origin-bound per-file state transition | dispatch → load → lexer/parser → `fmt::format` → validated edit | remain |
| 667–982: target load/open ABI, diagnostics/warnings/path rendering | no-follow single-link load and records | fmt pipeline → host filesystem proof; renderer → `diag` | remain, prune foreign-host branches |
| 983–1,434: cleanup evidence, staging/quarantine, exclusive rename/open | identity-conditional temporary cleanup | replacement failures → cleanup state machine → Darwin filesystem/FFI | remain, prune foreign-host adapters |
| 1,435–1,995 except 1,962–1,966: temporary states, replacement, target revalidation, production FFI | create→bind→write→permission→sync→revalidate→rename lifecycle | validated edit → state machine; failures → cleanup | remain |
| 1,962–1,966: retained Darwin `libc_mkfifo` declaration | test-only FIFO setup FFI | CLI test helper only | `src/cli/tests.rs` |
| 1,996–3,706: `mod tests` | CLI private state-machine/race tests | tests → private CLI states and retained Darwin test FFI | move retained body to `src/cli/tests.rs`; delete foreign-host tests |

The production portion is about 1,995 lines and cohesive: command orchestration
owns origin-bound file replacement. Splitting that state machine would require
either exposing its invalid-state-preventing types or adding pass-through
wrappers. Therefore the smallest stable `cli` change is test extraction only.

Current control direction is:

```text
main/lib → cli::run → dispatch → fmt_one_file
  → load_fmt_target → lex → parse → fmt::format
  → LoadedTarget::into_validated_edit → replace_file_atomic
  → CreatedTemporaryFile → BoundTemporaryFile → rename
                                  failures → cleanup_temp_identity
```

`LoadedTarget` alone owns path, bytes, permissions, `(dev, ino)`, and link
count. `ValidatedEdit` alone binds that origin to `FormatResult`.
`CreatedTemporaryFile` and `BoundTemporaryFile` remain indivisible. The move
must not make any field or constructor visible outside `cli`.

## 2. Exact-host contraction

This is part of the prerequisite and precedes line moves so dead portability
code is not reorganized.

1. Add a first-party compile-time guard in `src/lib.rs` for exactly
   `target_arch = "aarch64"`, `target_os = "macos"`, and
   `target_vendor = "apple"`. Unsupported triples fail compilation rather
   than selecting a fallback.
2. In `src/cli.rs` current lines 22–70, 495–505, 667–898, 1,013–1,434,
   1,435–1,995, and the unit tests, remove redundant `unix` gates and delete
   every non-Darwin branch. `NofollowOpenAbi` becomes the one Darwin constant
   value (`O_NOFOLLOW=0x100`, `O_NONBLOCK=0x4`, `ELOOP=62`);
   `rename_noreplace` uses only `renamex_np(..., RENAME_EXCL)`; delete Linux,
   BSD, Apple-mobile, Intel-specific/foreign fallback adapters and their FFI.
   Generic `std::os::unix` APIs remain because they are the macOS API surface,
   not a support promise. Rewrite `RestrictiveTemporaryAccess`'s POSIX
   comment as the exact Darwin guarantee: exclusive create requests mode
   `0o600`, and the process umask may only clear those mode bits.
3. In `src/diag.rs` current lines 630–729, retain the macOS byte-oriented
   `OsStrExt` renderer and remove Windows/non-Unix renderers. Invalid UTF-8 path
   bytes remain covered because they are a macOS `OsStr` behavior even when a
   particular filesystem refuses to create such a name.
4. In `tests/cli.rs` current Windows-only test around lines 613–640 and
   `src/cli.rs`'s Linux/other-host tests (including the loongarch64 ABI test
   around current line 2,601) are deleted. Remove redundant `#[cfg(unix)]`
   gates from the retained macOS tests. Darwin filesystem, invalid-byte,
   symlink, FIFO, hard-link, permission, substitution, and cleanup tests stay.
5. In the same host-contraction change, remove other-host support/fallback
   claims from `PLAN.md`, `DECISIONS.md`, and public API documentation,
   including `SourceFileInput`'s current Windows unpaired-UTF-16 promise in
   `src/diag.rs` around lines 194–199. Rewrite DECISIONS.md's R-M3-12 POSIX
   create-mode statement to the same exact Darwin `0o600`/umask guarantee;
   delete its portable-metadata wording rather than replacing it with another
   portability claim. Do not remove language-level extern types, web/ESM/Node
   commitments, or lexer/parser CRLF fixtures.
6. Run §7's exact repository-wide host audit. It deliberately finds every
   Rust `cfg`/`cfg_attr` predicate, every `target_*` predicate, host triples,
   portability wording, POSIX, WASI/`wasip2`, `unix`, standalone uppercase
   `ARM` support vocabulary, and every unsupported-host/architecture term
   currently present (including Solaris and AIX). The exact current
   `src/ast.rs:459` Ono match-arm comment is the sole uppercase `ARM`
   exclusion; `ARM-level` in every other context is surfaced. Lowercase
   `arm` in ordinary “match arm” prose remains outside the uppercase host
   vocabulary. A Rust `target_arch = "arm"` line is already surfaced by
   `target_arch`. Prefix each exact result with exactly one permitted class
   in the review ledger:
   `exact-darwin` (the aarch64-Apple-Darwin guard or Darwin API),
   `darwin-std-unix-api` (`std::os::unix` used as macOS's API),
   `unix-domain-socket-term` (filesystem-test terminology, never host
   support), `language-platform-data`, `language-crlf`,
   `web-esm-node`, `dependency-metadata`, `non-host-cfg` (for example
   `cfg(test)`, with no host predicate), `negative-removal-record` (a
   statement that support is absent or must be deleted), or
   `audit-machinery` (the audit regex/fixtures themselves). These last two
   classes make the plan's negative records and self-matching audit
   reviewable without treating them as support.
   The three `Cargo.lock` results containing `wasip2`/`wasi-` are
   `dependency-metadata`; this classification grants no first-party WASI
   support.
7. No affirmative unsupported-host support/portability statement has a
   permitted class. The ledger comparison in §7 must account for every exact
   result once, reject an unknown class, and stay red if a result is omitted.
   The focused controls must surface the current POSIX and dependency-metadata
   evidence, `#[cfg(unix)]`, Solaris, AIX, and an affirmative ARM/WASI support
   claim. They must show that the affirmative claim is detected but has no
   permitted first-party classification. A broad `cfg(unix)` gate is not
   `darwin-std-unix-api`; it must be removed unless the predicate itself is
   required by the exact-host guard.

No runtime “unsupported platform” branch survives. The exact-host compile
error and the host command in §7 are the proof.

## 3. Target source layout and visibility budget

### 3.1 Destination ownership and expected size

The implementation must recompute counts after formatting; estimates are not
the gate.

| Destination | Declarations owned | Expected lines |
|---|---|---:|
| `src/fmt.rs` | public facade/errors, worker orchestration, validation, carriers, trivia anchors, warnings, reservation/group index, shared source navigation | ≤3,270 |
| `src/fmt/printer.rs` | `INDENT`, `EmitMode`, `Printer`, `BetweenLayout`, all private output/source-slice/trivia primitives and queries, module traversal | ≤900 |
| `src/fmt/printer/syntax.rs` | declaration/type/block/expression/pattern/template/argument emission; `arg_element_start`; `ParentCtx`; parenthesis policy | ≤3,920 |
| `src/fmt/printer/syntax/measure.rs` | all flat type/pattern/argument/expression, physical-column, and physical-segment width measurement | ≤1,025 |
| `src/fmt/tests.rs` | existing formatter unit tests and their private syntax-aware peeling helpers | ≤1,260 |
| `src/cli.rs` | public command driver and private Darwin replacement state machine | ≤1,900 after pruning |
| `src/cli/tests.rs` | retained Darwin CLI unit/race tests and private `libc_mkfifo` test FFI | ≤1,660 |

`src/fmt/printer.rs` and `syntax.rs` are not pass-through modules: each owns
the concrete declarations listed above. `measure.rs` has many production
callers and owns every width formula; it is not a one-use adapter.

### 3.2 Dependency direction

```text
crate callers
  → fmt facade
    → warning walk
    → printer core (mutable output/trivia state)
      → syntax emitters (exhaustive AST traversal)
        → measure (read-only fit prediction)
        → operator (single precedence/spelling truth)
      → fmt source-navigation helpers
    → validation
      → lexer/parser/AST comparator + trivia/carrier anchors

cli → fmt public facade
cli tests → cli private state only
fmt tests → fmt private state only
```

`printer.rs` defines shared state; its descendant `impl Printer` blocks extend
that state and explicitly import only ancestor items they use. No module
re-exports its parent or glob-imports a child. There is no
`validation ↔ printer`, `measure → emitter`, or `fmt → cli` edge.

### 3.3 Minimum visibility changes

All existing public formatter items remain at `ono::fmt::*` in `src/fmt.rs`.
No `pub use` is added. New modules are declared with private `mod`.

Only these moved items become `pub(super)`:

- in `printer.rs`: `Printer` and
  `new_measure`, `new_emit`, `measured_len`, `emit_module`, and `finish`, solely
  for the parent facade;
- in `printer/syntax.rs`: `emit_import` and `emit_decl`, solely so
  `printer.rs::emit_module` can dispatch module items;
- in `printer/syntax/measure.rs`:
  `measure_flat_single_ctor_inline`, `measure_flat_type`,
  `measure_flat_pattern`, `measure_flat_expr`,
  `advance_col_for_flat_expr`, `pipeline_flat_exceeds_budget`, and
  `max_physical_segment_width`, solely for real callers in the parent syntax
  emitter.

Everything else stays private, including `slice`, `push_str`, `push_raw_char`,
`ensure_newline`, `emit_indent`, `line_is_only_indent`, `has_trivia_in`,
`trivia_range_first`, `measure_args_flat`, `physical_segment_widths`,
`INDENT`, `EmitMode`, and `arg_element_start`. `Printer` fields stay private
to `fmt::printer` descendants. The peeling helpers and Darwin `libc_mkfifo`
stay private in their test modules. `GroupIndex`, validation types, anchors,
warning walkers, CLI state types, and test hooks gain no visibility. The
normalized additions in §5 are the exact extraction allowance, not permission
for any other widening.

## 4. Ordered prerequisite implementation

Each numbered transition below must compile. After steps 1–2, run
`cargo check --all-targets --target aarch64-apple-darwin`,
`cargo test --all-targets --target aarch64-apple-darwin`, and
their `--release` and doc/doc-release counterparts from §7. After steps 3–5,
run the same check/doc commands and all unrelated debug and release tests with
`cargo test --all-targets --target aarch64-apple-darwin -- --skip
production_rust_sources_do_not_exceed_physical_line_limit` and the analogous
`--release` command; separately, the live focused test must fail with exactly
the one prescribed offender, production `src/fmt.rs`, and no
read/traversal/UTF-8 error. After steps 6–9, run those commands without the
skip and require the full source-layout target to pass. No other suite may be
red.

1. **Synchronize authoritative PLAN state.** Before implementation, edit
   `PLAN.md` to uncheck/reopen M3, remove its DONE and M4-next claims, and make
   M3 the current milestone. Replace its obsolete
   `/home/user/Scratchpad/CLAUDE.md` engineering-law reference with repository
   `AGENTS.md`, and require
   `! rg -n 'CLAUDE\.md' PLAN.md` after synchronization. Update its
   architecture/layout and test inventory with the complete target:
   `src/fmt.rs`, `src/fmt/printer.rs`,
   `src/fmt/printer/syntax.rs`,
   `src/fmt/printer/syntax/measure.rs`, `src/fmt/tests.rs`,
   `src/operator.rs`, `src/cli.rs`, `src/cli/tests.rs`, and the fail-closed
   `tests/source_layout.rs` alongside formatter/CLI integration/property/
   golden tests. Record the exact-host constraint and ≤5,000-line prerequisite.
2. **Delete the orphan, baseline, snapshot, and contract the host.** Before
   taking any baseline, prove `src/test_vis.rs` has no module declaration or
   Cargo target, delete it, require it absent, and recompute exactly 27,492
   production lines. Then verify the host; run §7's pre-contraction evidence
   control and formatter/CLI regressions; install §5's token-aware visibility
   scanner and inventory every owned `src/**/*.rs` record before and after
   applying §2. Host contraction may only remove exact records owned by
   deleted host code; it may add or widen none. Freeze the reviewed
   post-contraction inventory as the base of §5's final exact allowlist, then
   run host, check, fmt, CLI, and full debug tests. Do not accept a red
   baseline silently. This is deletion, not a portability abstraction.
   The pre-deletion ownership control is:
   `! rg -n 'test_vis' Cargo.toml src --glob '!src/test_vis.rs'`.
3. **Install the fail-closed line gate.** Add §5's traversal, physical-line,
   UTF-8, file-type, and real-filesystem controls to
   `tests/source_layout.rs`. It must fail against the still-9,873-line
   `src/fmt.rs`, proving the test is live; assert that this is its only
   offender. Run the transition commands above and the focused expected-red
   command. Add the target-layout inventory assertion only at step 6, when
   all of its owned paths exist.
4. **Extract formatter tests with their sole-owned helpers.** Move
   `peel_parens` and `balanced_outer_syntax_aware` plus the body of current
   `mod tests` (lines 8,773–9,872, excluding the outer module braces) into
   `src/fmt/tests.rs`; remove the parent-file helper definitions and replace
   the inline module with `#[cfg(test)] mod tests;`. Keep both helpers private.
   Run the transition commands; require the focused gate still to report only
   `src/fmt.rs`, and require the §6.1 source-layout/duplicate inventory to
   locate both definitions only in `src/fmt/tests.rs`.
5. **Extract CLI tests.** After foreign-host test deletion, move the retained
   body of current `mod tests` (original lines 1,998–3,705, excluding the
   outer module braces) and the retained Darwin `libc_mkfifo` declaration to
   `src/cli/tests.rs`; remove its parent-file declaration and use
   `#[cfg(test)] mod tests;`. Keep the FFI declaration private; no production
   item visibility changes. Run the transition commands; require the same
   single focused-gate offender and require §6.1 to locate `libc_mkfifo` only
   in `src/cli/tests.rs`.
6. **Atomically extract the complete printer subtree and close the gate.**
   This is one compile transition, not three independently checkable moves:
   create private `printer`, `printer::syntax`, and
   `printer::syntax::measure` modules and move all of the §1.2 declarations
   to their named destinations in the same patch. From the instant `Printer`
   leaves `fmt.rs`, every `impl Printer` is in `printer.rs` or a descendant;
   no parent-module implementation may remain. In particular, move `INDENT`
   and `EmitMode`, core methods 2,906–3,603, the private
   `line_is_only_indent`/`has_trivia_in`/`trivia_range_first` methods,
   private primitives 8,201–8,288, and `BetweenLayout` to `printer.rs`.
   Move every declaration/type/block/expression/pattern/template emitter
   3,604–7,467 (excluding those core queries), private `arg_element_start`,
   and `ParentCtx`/parenthesis code 8,649–8,770 to `syntax.rs`. Move all
   measurement ranges 4,538–4,603, 6,681–6,697, 7,028–7,102 and
   7,468–8,199 plus width helpers 8,585–8,619 to `measure.rs`. Keep
   reservation/test seams and `GroupIndex` in `fmt.rs`. Apply exactly §3.3's
   ceiling: descendants use ancestor-private fields/primitives, while only
   listed child entry points become `pub(super)`. There is no temporary
   field/method widening, copied formula, or `measure → syntax` edge. Complete
   §5's exact owned-source and all-source visibility allowlists and controls.
   Require no `impl Printer`, `EmitMode`, or `INDENT` in `fmt.rs`, then run the
   unskipped transition commands and full green source-layout target
   immediately.
7. **Format and inspect.** Run `cargo fmt`; recompute every `src/**/*.rs`
   count; inspect the structural negative space in §6; then run all §7 gates.
8. **Restore PLAN completion state only after green.** Only after every
    prerequisite in §§2–7 passes, update `PLAN.md`'s target layout/test counts,
    restore the M3 checkbox and DONE heading, and restore M4 as NEXT. A red or
    skipped prerequisite leaves M3 reopened.
9. **Resume M3 only after green.** Any file above 5,000, stale host branch,
    widened public item, duplicate rule, failed regression, or unclassified
    move blocks formatter implementation.

Do not combine the moves with formatter fixes. If a pre-existing test fails,
first prove whether it failed before the move; do not “repair” behavior inside
the organization change.

## 5. Fail-closed `tests/source_layout.rs`

The integration test recursively walks `CARGO_MANIFEST_DIR/src` using
`std::fs::read_dir`; it does not shell out and does not depend on Git's file
list.

Required behavior:

1. Every `read_dir`, entry, `file_type`, metadata, and read error is collected
   as a failure with its path. Symlinks under `src` are rejected rather than
   followed. Unknown file types are rejected.
2. Directory traversal is recursive and deterministic after sorting paths.
   It must discover at least one `.rs` file; an empty discovery is failure.
   The discovered relative paths must equal this exact owned-source
   inventory: `ast.rs`, `cli.rs`, `cli/tests.rs`, `diag.rs`, `fmt.rs`,
   `fmt/printer.rs`, `fmt/printer/syntax.rs`,
   `fmt/printer/syntax/measure.rs`, `fmt/tests.rs`, `lexer.rs`, `lib.rs`,
   `main.rs`, `operator.rs`, `parser/decl.rs`, `parser/expr.rs`,
   `parser/mod.rs`, `parser/pat.rs`, `parser/test_util.rs`, `token.rs`, and
   `worker.rs`. Report every missing and unexpected path in sorted order.
   Adding a later cohesive production module requires deliberately updating
   this one inventory; an unowned scratch `.rs` file can never pass on size.
3. Every `.rs` file is read as bytes. Physical lines are
   `LF_count + usize::from(!bytes.is_empty() && !bytes.ends_with(b"\n"))`.
   Therefore an unreadable file, invalid UTF-8, missing final LF, CRLF, or
   test-only section cannot evade counting. Invalid UTF-8 is separately
   reported because Rust source must be UTF-8.
4. Report every offender in one sorted assertion message as
   `relative/path.rs: N physical lines (limit 5000)`. The test fails if any
   file is over 5,000; exactly 5,000 passes.
5. Unit controls use real temporary filesystem entries and prove: 5,000
   LF-terminated lines pass; 5,001 fail; a 5,000-line file without final LF
   still counts 5,000; a nested offender is found; and a symlink/read failure
   is not ignored. Three independent rejection controls are mandatory:
   an empty tree reports an actionable root path and zero discovered `.rs`
   files; invalid UTF-8 in a named `.rs` file reports that file path
   independently of line count; and a named Unix-domain socket is rejected as
   an unknown file type, with its path, before any follow/read attempt. Each
   control asserts the path-bearing failure text, not merely `is_err()`.
   Keep the walker private to this test file—there is no production helper.

The required test name is
`production_rust_sources_do_not_exceed_physical_line_limit`, so the focused
gate is:

```sh
cargo test --test source_layout production_rust_sources_do_not_exceed_physical_line_limit
```

The inventory assertion is independently named
`production_rust_source_inventory_matches_owned_modules`; a real temporary
tree containing an otherwise valid 17-line `test_vis.rs` must prove the
unexpected path is rejected with its name in the failure.

The full `cargo test --test source_layout --target aarch64-apple-darwin`
command must pass after step 6, including all real-filesystem and visibility
controls.

The same test target owns a token-aware, fail-closed visibility inventory for
every path in the exact owned `src/**/*.rs` inventory, not only new formatter
modules. It skips Rust comments and string/character/raw literals, tracks
out-of-line and inline module identity plus `impl`/aggregate context, and emits
sorted records
`relative-path|module-path|visibility|kind|qualified-name`. Module paths are
semantic paths such as `crate::fmt::tests`, independent of inline versus
out-of-line source layout. It must preserve every unrestricted and restricted
form (`pub`, `pub(crate)`, `pub(super)`, `pub(self)`, and `pub(in path)`) and
record free functions, methods, named and tuple fields, structs, enums, unions,
type aliases, consts, statics, traits, trait/foreign/impl items, uses, modules,
macros, and any unrecognized form. Multiline declarations are one record. A
read, traversal, module-resolution, tokenization, or classification failure is
an actionable test failure; an unclassified public token sequence becomes an
`unknown` record rather than disappearing.

The final actual set must equal one reviewed exact allowlist covering every
owned source file. Seed it from step 2's post-host-contraction token-aware
inventory, preserving each record's module path, visibility, kind, and
qualified name. Source paths may change only for the §1 test/module moves and
must still resolve to the identical semantic module. The only records added to
that complete baseline are these §3.3 extraction records:

```text
src/fmt/printer.rs|crate::fmt::printer|pub(super)|method|Printer::emit_module
src/fmt/printer.rs|crate::fmt::printer|pub(super)|method|Printer::finish
src/fmt/printer.rs|crate::fmt::printer|pub(super)|method|Printer::measured_len
src/fmt/printer.rs|crate::fmt::printer|pub(super)|method|Printer::new_emit
src/fmt/printer.rs|crate::fmt::printer|pub(super)|method|Printer::new_measure
src/fmt/printer.rs|crate::fmt::printer|pub(super)|struct|Printer
src/fmt/printer/syntax.rs|crate::fmt::printer::syntax|pub(super)|method|Printer::emit_decl
src/fmt/printer/syntax.rs|crate::fmt::printer::syntax|pub(super)|method|Printer::emit_import
src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|function|max_physical_segment_width
src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|method|Printer::advance_col_for_flat_expr
src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|method|Printer::measure_flat_expr
src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|method|Printer::measure_flat_pattern
src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|method|Printer::measure_flat_single_ctor_inline
src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|method|Printer::measure_flat_type
src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|method|Printer::pipeline_flat_exceeds_budget
```

No other new record, visibility change, or module-path change is allowed.
Real temporary source maps must prove that unauthorized unrestricted and every
restricted visibility form is inventoried and rejected. Retain representative
named/tuple field, type alias, const, enum, use, and module controls. Add
controls using the pre-existing `src/cli.rs`/`crate::cli` identity that place a
public field after another token on the same line and split a public
field/item across lines; both must report and reject the exact unexpected
record. A positive fixture containing exactly the authorized moved
`pub(super)` records must pass, proving the ceiling itself is not over-strict.
Every negative asserts the unexpected normalized record and allowlist failure,
not merely `is_err()`.

Required test names are `production_rust_visibility_matches_exact_ceiling`,
`visibility_rejects_pub_super_field`, `visibility_rejects_pub_super_type`,
`visibility_rejects_pub_super_const`, `visibility_rejects_pub_super_enum`,
`visibility_rejects_pub_super_use`, `visibility_rejects_pub_super_module`,
`visibility_rejects_pub_super_tuple_field`, and
`visibility_rejects_multiline_pub_super`, plus
`visibility_rejects_inline_public_field_in_existing_module`,
`visibility_rejects_multiline_public_item_in_existing_module`, and
`visibility_accepts_exact_authorized_printer_moves`.

## 6. Structural and behavioral negative space

### 6.1 No duplicate truth

After the move, each of these has exactly one definition:
`INDENT`, `Printer`, `GroupIndex`, `EmitMode`, `BetweenLayout`, `ParentCtx`,
`OperandSide`, `validate_candidate`, `collect_warnings`,
`stable_trivia_anchors`, `emit_decl`, `measure_flat_single_ctor_inline`,
`measure_flat_type`, `measure_args_flat`, `measure_flat_pattern`,
`measure_flat_expr`, `advance_col_for_flat_expr`,
`pipeline_flat_exceeds_budget`, `physical_segment_widths`,
`max_physical_segment_width`, `slice`, `push_str`, `push_raw_char`,
`ensure_newline`, `emit_indent`, `line_is_only_indent`, `has_trivia_in`,
`trivia_range_first`, `arg_element_start`, `paren_needed`,
`bin_operand_needs_paren`, `peel_parens`, `balanced_outer_syntax_aware`, and
`libc_mkfifo`.

Run:

```sh
rg -n '^\s*(pub\(super\)\s+)?(const INDENT\b|struct (Printer|GroupIndex)|enum (EmitMode|BetweenLayout|ParentCtx|OperandSide)|fn (validate_candidate|collect_warnings|stable_trivia_anchors|emit_decl|measure_flat_single_ctor_inline|measure_flat_type|measure_args_flat|measure_flat_pattern|measure_flat_expr|advance_col_for_flat_expr|pipeline_flat_exceeds_budget|physical_segment_widths|max_physical_segment_width|slice|push_str|push_raw_char|ensure_newline|emit_indent|line_is_only_indent|has_trivia_in|trivia_range_first|arg_element_start|paren_needed|bin_operand_needs_paren|peel_parens|balanced_outer_syntax_aware|libc_mkfifo)\b)' src
```

Review every width decision in emitters to ensure it calls the moved
measurement owner; no copied operator table, trivia schema, raw-carrier
collector, AST comparator, indentation token, or line-budget constant is
allowed. The source-layout inventory must additionally assert the exact owners:
the three trivia/output queries, `INDENT`, and `EmitMode` only in
`fmt/printer.rs`; `arg_element_start` only in `fmt/printer/syntax.rs`; the two
peeling helpers only in `fmt/tests.rs`; and `libc_mkfifo` only in
`cli/tests.rs`.
`measure.rs` must contain no `&mut self`, call to `push_str`,
`push_raw_char`, `ensure_newline`, or `emit_indent`, access to `self.out` or
`self.measured`, or assignment to `self.col`. The all-targets check proves
syntax descendants can use the private printer primitives without widening
them.

### 6.2 No cycles or pass-through modules

`cargo check --all-targets --target aarch64-apple-darwin` catches Rust module
cycles and inaccessible cross-layer calls. Structural review must also show:

- `fmt.rs` declares private `printer` and `tests` modules only;
- `printer.rs` owns `Printer`/trivia/output code and declares private `syntax`;
- `syntax.rs` owns AST emission and declares private `measure`;
- `measure.rs` owns the existing non-mutating measurement bodies;
- `cli/tests.rs` and `fmt/tests.rs` are test modules, not re-export shims;
- there is no `pub use`, forwarding function, child glob import, or module
  whose only production content is `mod`/`use`.

### 6.3 No public-surface growth

The §5 token-aware inventory is authoritative for every owned Rust source
before host contraction, after host contraction, and after extraction. The
host transition permits only reviewed deletions tied to deleted host code.
The final exact allowlist is the post-contraction semantic inventory plus the
15 listed extraction records: no pre-existing declaration may widen or change
module path, and no line-oriented regex is accepted as evidence. Run:

```sh
cargo test --test source_layout production_rust_visibility_matches_exact_ceiling --target aarch64-apple-darwin
cargo test --test source_layout production_rust_source_inventory_matches_owned_modules --target aarch64-apple-darwin
cargo test --test source_layout visibility_rejects_pub_super_field --target aarch64-apple-darwin
cargo test --test source_layout visibility_rejects_pub_super_type --target aarch64-apple-darwin
cargo test --test source_layout visibility_rejects_pub_super_const --target aarch64-apple-darwin
cargo test --test source_layout visibility_rejects_pub_super_enum --target aarch64-apple-darwin
cargo test --test source_layout visibility_rejects_pub_super_use --target aarch64-apple-darwin
cargo test --test source_layout visibility_rejects_pub_super_module --target aarch64-apple-darwin
cargo test --test source_layout visibility_rejects_pub_super_tuple_field --target aarch64-apple-darwin
cargo test --test source_layout visibility_rejects_multiline_pub_super --target aarch64-apple-darwin
cargo test --test source_layout visibility_rejects_inline_public_field_in_existing_module --target aarch64-apple-darwin
cargo test --test source_layout visibility_rejects_multiline_public_item_in_existing_module --target aarch64-apple-darwin
cargo test --test source_layout visibility_accepts_exact_authorized_printer_moves --target aarch64-apple-darwin
```

No public compatibility re-export is permitted.

### 6.4 Behavioral regression suites

The source move must preserve:

- `tests/fmt_basic.rs` and every `tests/fmt/*.ono` canonical output;
- `tests/fmt_props.rs`: idempotence, clean reparse, exact span-erased AST and
  vector order, raw carriers, trivia anchors, and warning stability;
- formatter private validation failures for lex, parse, AST, carrier, trivia,
  reservation, worker panic, and near-linear token/trivia/group searches;
- `tests/cli.rs` and CLI private races: exact 0/1/2 contract, never rewrite
  dirty/check inputs, checked writer/flush behavior, bounded reads, symlink/
  FIFO/hard-link refusal, permissions, identity substitutions, safe residual
  cleanup, origin-bound edits, and warning ordering;
- parser, lexer, corpus, spec17, and doc/compile-fail tests, proving no public
  parser/formatter or CLI API drift.

## 7. Exact verification commands

Run from repository root, in order:

```sh
test "$(rustc -vV | sed -n 's/^host: //p')" = aarch64-apple-darwin
cargo fmt --check
cargo check --all-targets --target aarch64-apple-darwin
cargo test --test source_layout --target aarch64-apple-darwin
cargo test --test fmt_basic --target aarch64-apple-darwin
cargo test --test fmt_props --target aarch64-apple-darwin
cargo test --test cli --target aarch64-apple-darwin
cargo test --all-targets --target aarch64-apple-darwin
cargo test --all-targets --release --target aarch64-apple-darwin
cargo test --doc --target aarch64-apple-darwin
cargo test --doc --release --target aarch64-apple-darwin
cargo build --target aarch64-apple-darwin
cargo build --release --target aarch64-apple-darwin
git diff --check
```

Then recompute counts without truncation:

```sh
while IFS= read -r f; do
  awk -v file="$f" 'END { printf "%5d %s\n", NR, file }' "$f"
done < <(rg --files src -g '*.rs' | sort)
```

Audit foreign-host references with this exact repository-wide scan. It
intentionally scans this plan and its regex; only `.git/` and build output are
excluded:

```sh
M3_HOST_AUDIT_RE='(?x:
  ^///\x20§4\.5\x20—\x20one\x20match\x20arm\.\x20The\x20guard\x20is\x20ARM-level\x20\(`Pro\(seats\)\x20if\x20seats\x20>\x2010`\),$(*SKIP)(*F)
 | \bcfg(?:_attr|!)?\s*\(
 | \btarget_[a-z_]+\b
 | (?i:\b(?:linux|bsd|freebsd|openbsd|netbsd|dragonfly|solaris|aix|android|ios|tvos|watchos|visionos|macos|darwin|apple|posix|wasi|wasip2)\b)
 | (?i:(?<!\.)\bwindows\b)
 | (?i:\bunix\b)
 | \b(?:ARM|x86_64|x86|i[3-6]86|loongarch64|riscv64|s390x|powerpc64?|aarch64|arm64|wasm(?:32|64)?)\b
 | (?i:\bintel\s+mac(?:os)?\b)
 | (?i:\b(?:portable|portability|cross-platform)\b)
 | (?i:\b(?:unsupported|foreign|other|non-darwin)[- ](?:host|platform|target|triple)s?\b)
 | \b[a-z0-9_]+-(?:apple|unknown)-[a-z0-9_.-]+\b
)'
rg -n --pcre2 "$M3_HOST_AUDIT_RE" --hidden --glob '!.git/**' --glob '!target/**' . |
  LC_ALL=C sort > /tmp/m3-host-audit.actual
```

Before §4.2 removes the two POSIX statements, prove the broadened regex
surfaces both of them and all three current `Cargo.lock` WASI metadata lines:

```sh
test "$(rg -n --pcre2 "$M3_HOST_AUDIT_RE" src/cli.rs DECISIONS.md Cargo.lock |
  rg -c '(POSIX|wasip2|wasi-)')" -eq 5
```

Create `/tmp/m3-host-audit.classified.tsv` by prefixing every unchanged line
of `actual` with one §2.6 class and a tab. Keep the exact result order; then
prove one permitted classification per result:

```sh
M3_HOST_CLASS_RE='^(exact-darwin|darwin-std-unix-api|unix-domain-socket-term|language-platform-data|language-crlf|web-esm-node|dependency-metadata|non-host-cfg|negative-removal-record|audit-machinery)$'
test "$(wc -l < /tmp/m3-host-audit.actual)" -eq "$(wc -l < /tmp/m3-host-audit.classified.tsv)"
! cut -f1 /tmp/m3-host-audit.classified.tsv | rg -v "$M3_HOST_CLASS_RE"
cut -f2- /tmp/m3-host-audit.classified.tsv > /tmp/m3-host-audit.classified-results
diff -u /tmp/m3-host-audit.actual /tmp/m3-host-audit.classified-results
test "$(rg -c '^dependency-metadata\t\./Cargo.lock:.*(wasip2|wasi-)' /tmp/m3-host-audit.classified.tsv)" -eq 3
```

Run focused controls against the same regex. All six positive lines must be
surfaced, including the deleted POSIX wording and current dependency metadata.
The exact current `src/ast.rs:459` line and ordinary lowercase match-arm prose
must not be surfaced, but any other `ARM-level` context must be. The
affirmative-support class remains outside the allowlist, so neither affirmative
claim can be classified away. Each occurrence inside this fixture is
`audit-machinery`; the same affirmative text in first-party source, tests, or
documentation has no permitted class:

```sh
test "$(printf '%s\n' '#[cfg(unix)]' '// Solaris/AIX ABI branch' 'Ono supports ARM and WASI hosts.' 'name = "wasip2"' 'version = "1.0.4+wasi-0.2.12"' '/// (`0600` on POSIX; umask may only narrow)' | rg -c --pcre2 "$M3_HOST_AUDIT_RE")" -eq 6
test "$(printf '%s\n' 'Ono supports ARM and WASI hosts.' | rg -c --pcre2 "$M3_HOST_AUDIT_RE")" -eq 1
test "$(printf '%s\n' 'Ono supports ARM-level hosts.' | rg -c --pcre2 "$M3_HOST_AUDIT_RE")" -eq 1
! printf '%s\n' '/// §4.5 — one match arm. The guard is ARM-level (`Pro(seats) if seats > 10`),' | rg --pcre2 "$M3_HOST_AUDIT_RE"
! printf '%s\n' 'ordinary Ono match arm terminology' | rg --pcre2 "$M3_HOST_AUDIT_RE"
! printf '%s\t%s\n' 'affirmative-unsupported-support' 'Ono supports ARM and WASI hosts.' |
  cut -f1 | rg "$M3_HOST_CLASS_RE"
! printf '%s\t%s\n' 'affirmative-unsupported-support' 'Ono supports ARM-level hosts.' |
  cut -f1 | rg "$M3_HOST_CLASS_RE"
```

Also run the duplicate/public-surface commands in §6. Any warning, red test,
unreviewed golden change, file over 5,000 lines, affirmative foreign-host
first-party branch/test/documentation claim, missing/unknown/duplicate host
classification, or unexpected diff blocks the prerequisite.

## 8. Remaining M3 formatter gate

Only after §§2–7 pass may formatter work continue. The remaining M3 result
must satisfy:

1. one non-configurable syntax-directed style with two-space indentation,
   canonical label/colon and operator spacing, and §6.4 pipeline breaks before
   every `|>`/`|?>` stage when wrapped;
2. exact preservation of comments, doc payload/attachment, intentional blank
   occurrences, raw numeric/string/pattern/template spelling, CRLF inside raw
   carriers, and every written AST vector order;
3. `fmt(fmt(src)) == fmt(src)` and clean candidate lex/reparse;
4. exact span-erased `parse(fmt(src)) == parse(src)`, with actionable refusal
   on the first AST/carrier/trivia/origin discrepancy;
5. `ono fmt [--check] <file.ono>...` exits 0/1/2 exactly, processes all files,
   never writes dirty/check/refused input, and reports replacement failures;
6. property tests generate parse-clean syntax and treat dirty generated input
   as generator failure, never a skipped formatter case;
7. R-M3-1 remains explicit: M3 preserves argument order; M4 alone performs
   protocol-resolved declaration-order label permutation and its
   `ProvenInert` warning.

No type checking, resolution, declaration-order permutation, code generation,
runtime, package management, LSP, or formatter configuration enters M3.
