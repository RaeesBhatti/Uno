# Uno compiler — living plan

Deliverable: a Rust CLI `uno` with subcommands `check` (type check), `fmt`
(format), `build` (compile to ES modules). It must handle real programs from
`uno-spec.md` (draft 0.8 — the single source of truth),
reject ill-typed programs with good errors, and emit ESM that runs correctly
under node. Engineering laws: repository `AGENTS.md`.

Budget: 8 planner/engineer iterations total. Iteration 1 planned, scaffolded,
AND shipped M1 (one ahead of the original mapping); milestones M2–M7 map to
iterations 2–7, leaving iteration 8 as a whole-iteration slip buffer on top of
M7's own hardening scope.

## Architecture

```
source text
   │  lexer        (src/lexer.rs)      — tokens with spans; newline-termination +
   │                                     the single continuation-token rule (§2.4)
   ▼
token stream
   │  parser       (src/parser/*.rs)   — recursive descent + Pratt expressions
   ▼                                     (mod/decl/expr/pat; table §4.3)
AST              (src/ast.rs)          — spanned; one AST serves fmt, check, build
   │
   ├─ formatter   (src/fmt.rs facade; src/fmt/printer.rs core;
   │               src/fmt/printer/syntax.rs emitters;
   │               src/fmt/printer/syntax/measure.rs fit prediction;
   │               src/fmt/tests.rs)   — AST + trivia → canonical text (§6.4)
   │  operator     (src/operator.rs)   — shared infix spelling/precedence truth
   │
   │  module graph (src/modules.rs)    — import resolution, cycle detection (§11.3)
   ▼
type checker     (src/check/*.rs)      — bidirectional (§3.6); resolved/typed AST
   │                                     stdlib signatures (src/check/stdlib.rs)
   ▼
ESM codegen      (src/codegen.rs)      — readable JS, one module per file (§14),
   │                                     self-tail-call → while (§5.4)
   ▼
output dir       + runtime JS support  (runtime/*.mjs: stdlib implementations)

diagnostics      (src/diag.rs)         — error codes E0xxx, spans, hints (§15 budget)
CLI              (src/main.rs,
                  src/cli.rs + src/cli/tests.rs)
                                       — check | fmt | build; exact host
                                         aarch64-apple-darwin only
source layout    (tests/source_layout.rs)
                                       — fail-closed ≤5,000 physical lines +
                                         owned-module inventory + visibility ceiling
```

Design commitments (apply the ten commandments):

- **Zero external crate dependencies** for the compiler core (lexer/parser/
  checker/codegen are self-contained; keeps the build trivial and the surface
  minimal). If argument parsing or similar ever needs a crate, justify it in
  DECISIONS.md first.
- One AST, spanned everywhere; the formatter consumes the same AST plus a
  trivia side-table (comments, blank lines) collected by the lexer — one
  schema, one source of truth (commandment 6).
- Diagnostics are a typed enum with code, span, message, optional hint; hints
  only when the suggested edit is right (spec §15). Errors never silent
  (commandment 4); collect multiple errors per file where recovery is cheap,
  but never continue past a phase with errors.
- The stdlib has two halves that must not disagree: Uno-side type signatures
  (data in `src/check/stdlib.rs`) and JS implementations (`runtime/std/*.mjs`).
  Keep one table listing module/function/type/JS-name and derive both sides'
  tests from it.
- Where the spec is silent, choose the simplest conforming interpretation and
  record it in DECISIONS.md. Do not gold-plate.

## Scope boundary (whole project)

In scope: `check`, `fmt`, `build`; the full language of spec §2–§12, §14; the
stdlib subset that the spec's examples and reasonable test programs need
(std/bool int float string list dict set option result task cell decode json
log, plus `std/fs`, `std/timer` as thin node bindings); `main` entry-point
semantics (§8.5); extern blocks (§12.2–12.4).

Out of scope (record in DECISIONS.md): `uno test` runner, LSP, `uno doc`,
package manager, `.d.ts` emission, source maps, `--check-externs`, `web/*`
browser modules (node has no DOM; `web/http` optional at the end only if
node's fetch makes it cheap). These do not gate the deliverable definition.

## Milestones

- [x] M0 (iteration 1): plan + `cargo init` scaffold — this document.
- [x] M1 (iteration 1): lexer + AST + CLI skeleton + diagnostics plumbing.
- [x] M2 (iteration 2): parser — full grammar, all declaration/expression/
      pattern forms, precedence, record-vs-block, templates; parse the §17
      program and spec snippets.
- [x] M3 (iteration 3): formatter — `uno fmt` canonical style (§6.4 law,
      label normalization, pipeline wrapping, idempotent). Host
      `aarch64-apple-darwin` only; production `src/**/*.rs` ≤ 5,000 lines
      (`tests/source_layout.rs`).
- [x] M4 (iteration 4): type checker I — module graph, name resolution,
      declarations (ADT/abstract/function), bidirectional inference, labels
      E071x, records flow/rest E0632, single-ctor unnamed payload E0631
      (owes the negative test — R-M2-35), dot rules E0601/E0311, operators,
      stdlib signature table (core modules).
- [x] M5 (iteration 5): type checker II — match exhaustiveness, `?`/`return`/
      `async`/`await`/AsyncResult, equality comparability, Dict/Set key constraint,
      templates, extern blocks, `main` shapes, remaining E-codes, error
      message polish to the §15 budget.
- [x] M6 (iteration 6): codegen + runtime — ESM emission per §14
      representations, self-tail-call elimination, `?` → early return,
      match compilation, runtime/std/*.mjs, `uno build` + node execution of
      example programs.
- [x] M7 (iteration 7): hardening — end-to-end: `check`/`fmt`/`build` on a
      suite of spec-derived programs (positive and negative — commandment 10:
      test the negative space), fix everything found, final self-verification
      of the deliverable.
- Iteration 8: unallocated buffer.

If a milestone slips, its remainder becomes the top of the next milestone;
iteration 8 absorbs one whole-milestone slip. Do not add features to recover
time — cut the optional stdlib surface instead.

## DONE: M1 — lexer + AST + CLI skeleton (iteration 1)

Shipped: `src/lexer.rs` + `src/token.rs` (all token kinds per §2.2–§2.6 and
§3.3's `..`; the four template token kinds with the token-counting mode
stack; the §2.4 whole-run Newline suppression pass; overflow-safe Int/Float
range checks; trivia side-table with `Comment | DocComment | BlankLine`),
`src/ast.rs` (the complete frozen spanned schema, every node citing its spec
section), `src/diag.rs` (typed codes E0001–E0010, char-counting §15-style
renderer with tab echo and multi-line clamping), `src/cli.rs`/`src/main.rs`
(exit-code contract 0/1/2; honest fmt/build stubs), the committed
`tests/fixtures/spec17.uno` fixture lexing clean under `cargo test`, and
`DECISIONS.md` (now the normative home of every recorded ruling, including
the newline token-stream contract). 71 tests green in debug and release.

## DONE: M2 — parser (iteration 2)

Shipped: `src/parser/{mod,decl,expr,pat}.rs` (+ cfg(test) `test_util.rs`) —
recursive descent with a Pratt core over the §4.3 table, producing the
frozen `src/ast.rs` schema unchanged. Public surface: `ParseOutput` +
`parse()` only (R-M2-21 phase gate asserted). Full grammar: all three import
forms; function/type/let/extern/test declarations with export/doc/async
handling; the R-M2-3 type-RHS classification; all §4.5 pattern forms; all 12
precedence levels including the R-M2-16 `?` stop, R-M2-6 structural pipe
stages, and the general R-M2-8 stray-`=>` rule; records-vs-blocks per §2.5
with the R-M2-32 DotDot widening; `if`/`match` (guards via `in_guard`,
R-M2-29); templates with span-adjacent tag folding (R-M2-12); doc-run
attachment by the R-M2-23 mechanical rule; error recovery on the absolute
`delim_depth` entry-depth rule with a guaranteed-progress module loop; ONE
shared depth counter (R-M2-18, limit 500) with the 64 MiB dedicated-thread
refinement in `main.rs`; newline-separator enforcement between module
decls / block items / extern members. `uno check` lexes + parses (exit
0/1/2). Rulings R-M2-1…32 + the E0011–E0027 allocation + the fixture
convention recorded in DECISIONS.md; the newline contract and the
record-vs-block classifier statement updated in place; review round 2 added
rulings R-M2-36…48 (recovery across unmatched opens, ambient-mode block
open, doc-run restoration on failed decls, paren-erased name spans, and the
spec-silent acceptances); review round 3 added rulings R-M2-49…51 (extern
members monomorphic, empty record pattern, expression-position nullary-ctor
calls), diagnostic-payload sanitization (renderer ruling now enforced in
parser messages), an O(1) precomputed delimiter-match table replacing the
quadratic lambda-vs-group rescan, and pinning fixtures for every previously
untested ruling. Tests: 232 green in debug and release — 195 lib
unit, 15 CLI (incl. the spawned-binary 10k-paren E0024 test and the
multi-error rendering test), corpus 18 ok / 81 err snapshot files (each
snapshot reviewed by hand), 6 parser-integration + 3 spec17 (spec-snippet
fixtures §2.4/§4.4/§7.2/§8.3/§8.4/§9.2/§12.1/§12.2 all parse clean; spec17
AST spot-asserts), 11 property tests (gated-pipeline never-panic, span
bounds, deep-nesting E0024 sweeps over postfix, infix, and pipe chains).
Deviations from the task plan, all recorded: module-level `let` pulled
forward from T6 into T5 (the zero-warnings and zero-dead-code gates are only
jointly satisfiable with a live caller for the expression graph);
`BlockPos::Body` carried a one-task `#[allow(dead_code)]` until T6; the T8
deep-nesting property tests are deterministic multi-shape sweeps past the
limit rather than proptest generators (threshold invariant; arbitrary-input
coverage lives in `pipeline_never_panics`).

## DONE: M3 — formatter (iteration 3)

Shipped: `src/fmt.rs` facade + `src/fmt/printer.rs` +
`src/fmt/printer/syntax.rs` + `src/fmt/printer/syntax/measure.rs` +
`src/fmt/tests.rs` + `src/operator.rs` + `src/cli.rs`/`src/cli/tests.rs` +
fail-closed `tests/source_layout.rs` — syntax-directed canonical
`uno fmt` (§6.4) over the frozen AST, post-doc-move trivia, and origin-bound
`SourceFile`. Public `format(file, parsed) -> Result<FormatResult, FormatError>`
validates every candidate by re-lex/reparse, span-erased AST equality,
literal-token raw carriers, and monotone trivia-anchor equality before
exposure. Foundations: named `SourceFileInput`; private indivisible
`LexOutput`/`ParseOutput` with exact-source origin (R-M2-21/R-M3-14);
`ParseOutput` retains erased `paren_group_spans` for R-M3-9 group retention;
typed `ParseInputError`; crate-private `strip_spans`; shared infix operator
table. Style (R-M3-6..9): 100-scalar budget, 2-space indent, spacing/token
canon, pipeline wrap before `|>`/`|?>`, list/block/ADT/match/extern layout,
literal-token carriers (grouped `0xFF` with interior trivia retained),
record-lambda clarity parens depth-aliased with the record (R-M2-18 / R-M3-9),
side-aware boundary trivia (R-M3-5), R-M3-3 EOF. Parenthesization follows the
shared operator table including propagate/return/assert operand groups.
Warnings (R-M3-10): exported functions missing return types; non-binding-root
`?`. CLI (R-M3-11/12/13): `run(args: &[OsString], …)`; `uno fmt [--check]
<files>`; dirty gate exit 1; one no-follow origin load of metadata+bytes;
hard-link refusal (R-M3-4); exact host aarch64-apple-darwin;
identity-conditional temp cleanup with Removed/CleanupFailed/residual
evidence; managed panic-hook dispatcher + 64 MiB worker; spawn failure exit 2.
Property/idempotence/goldens over fixtures, `corpus/ok`, and `tests/fmt/`.
Rulings R-M3-1..14 in DECISIONS.md. Declaration-order labels remain M4
(R-M3-1/2).

**Recorded deviations from the M3-plan's maximal surface** (still
conforming to PLAN.md M3 DoD and §6.4 syntax-directed laws):
- CLI uses named `CliInvocation`/`CliIo` (positional channel swap is
  unrepresentable); path escaping covers every dynamic record that exists.
- Atomic replacement uses origin-bound load plus `CreatedTemporaryFile` →
  `BoundTemporaryFile` lifecycle (exclusive 0600 create, bind, write/flush,
  final permissions, sync, dual revalidation, identity-conditional cleanup).
- Trivia anchors use a monotone O(T+L) source-order merge; optional
  `.uno.expected` goldens pin exact outputs where committed, otherwise
  first/second-pass equality plus style invariants gate the suite.
- Broken comma-lists wrap when width or interior trivia forces; flat form
  is used when the complete owner fits (R-M3-8).

## DONE: M4 — type checker I (iteration 4)

Shipped: `src/check/{mod,ty,env,error,stdlib,modules,call,infer}.rs` —
module graph + name resolution, declarations (ADT / abstract / function /
module let / monomorphic extern), bidirectional inference, labels
E0711–E0714, records flow/rest E0632, single-ctor unnamed payload E0631
(R-M2-35 negative test), dot rules E0601/E0311, operators via the shared
table, stdlib signature table for core modules (+ minimal `web/http` for
§17), R-M3-1 call protocols + `normalize_call_arg_order` /
`reorder_args_for_print`, R-M3-2 `ProvenInert` reorder warnings.
`uno check` typechecks after a clean parse (dirty gate R-M2-21/22; stub
note removed). Public surface: `check_module` / `check_files` /
`check_source` → `CheckResult` with diagnostics + protocols. Rulings
R-M4-1…4 in DECISIONS.md. Tests: `tests/check_basic.rs` (E0631/E0632/E0601/
labels/operators/abstract/cycle/reorder) + CLI §17 clean typecheck.

## DONE: M5 — type checker II (iteration 5)

Shipped: match exhaustiveness (§4.5) in `src/check/exhaust.rs` (guarded arms
never count; Bool true/false; Int/String need catch-all; ADT/Option/Result
ctors; list empty+rest; E0801/E0802); equality comparability (§10.1) in
`src/check/comparable.rs` with path messages (E0810); Dict/Set key constraint
§10.2 (E0811); default-tag template display set + custom tag contract (E0820);
full `?`/`return`/`async`/`await` rules (E0840/E0841, lambda isolation,
await only in async, `?` Result-only with prop_err); exported `main` shapes
§8.5 (E0830); monomorphic extern polish (free foreign types); irrefutable
`let` ctor check; §15 hints on new codes. Public surface unchanged (law 7).
Rulings R-M5-1…3 in DECISIONS.md. Tests: `tests/check_m5.rs` +
`tests/check_basic.rs` complete fixtures (spec17 clean).

## DONE: M6 — codegen + runtime (iteration 6)

Shipped: ESM codegen (`src/codegen/`) per §14 representations; self-tail-call
→ `while` (lexically same function); `?` → early return via runtime `prop` +
function-boundary catch; match → chained conditionals on tag/length/literals;
`runtime/std/*.mjs` (+ `std/fs`, `std/timer`, `web/http`) aligned with
`src/check/stdlib.rs`; shared helpers in `runtime/uno_runtime.mjs`;
`uno build <file.uno>... [--out <dir>]` (default `dist`) with R-M2-22 dirty
gate (no emit on any diagnostics); node execution of `tests/build_programs/*`
and §17 `spec17.uno` under mock `web/http`. AsyncResult = Promise resolving to
Result-shaped value (R-M6-1). Cuts reaffirmed: no `.d.ts`, no source maps,
no `uno test` runner (tests stripped from emit).

Files: `src/codegen/{mod,emit,match_emit,tail,runtime_path}.rs`,
`runtime/**`, `tests/codegen_basic.rs`, `tests/build_cli.rs`,
`tests/build_programs/*.uno`. Rulings R-M6-1…5 in DECISIONS.md.

### Definition of done (M6)

- `cargo test` green; `uno build` no longer a stub
- ESM matches §14 tags/freeze/erasure; self-tail proven by deep recursion
- `?` and match proven by node tests; dirty gate never emits on diagnostics
- Runtime modules aligned with checker signatures; source_layout + allowlist
  updated

## DONE: M7 — hardening (iteration 7)

Shipped: durable E2E deliverable gate `tests/e2e_deliverable.rs` covering
positive matrix (closed fixtures, all `tests/build_programs/*`, e2e feature
programs, corpus/ok parse+fmt + typeclean check), negative matrix (on-disk
fixtures for every type diagnostic family E0300…E0841 plus E0501 cycle,
lex/parse dirty gates, CLI exit 2), and cross-tool invariants (fmt→check,
fmt→build→node, check→build, dirty never mutates, R-M7-2 type-dirty fmt,
stdlib export alignment). Bug fix: `uno check` now builds the module graph
per entry so relative imports resolve like `uno build` (R-M7-1). Canonicalized
non-fmt-clean build_programs. Rulings R-M7-1…3 in DECISIONS.md. Inventory:
`tests/e2e/README.md`, `.context/uno-m7/IMPLEMENTATION-REPORT.md`.

### Definition of done (M7)

- `cargo test` green including `tests/e2e_deliverable.rs`
- Positive E2E matrix green for closed fixtures + build_programs + §17 + e2e/
- Negative matrix green: dirty gates + type-error codes + CLI exit 2
- Cross-tool invariants tested; bugs fixed or ruled in DECISIONS
- source_layout + allowlist green; no file > 5000 lines

### Hard gate inherited from M2 (R-M2-22)

`uno fmt` on a file with ANY lex or parse diagnostics reports them (same
renderer/cap as `check`) and exits 1 — it NEVER rewrites the file. The
parser DROPS failed constructs from the Module, so formatting a
parse-dirty file would silently delete the user's declarations (law 4).
This is the first consumer of the R-M2-22 bar; M4/M6 inherit the same gate.

### What the parser learned that the formatter needs

- **Exact host:** compiler and tooling build/run on exactly `aarch64-apple-darwin`.
  No first-party support, portability branches, or tests for other host triples.
  Language-level extern/platform types, web interfaces, ESM/Node output, and CRLF
  source behavior remain.
- **Source organization:** every production `src/**/*.rs` file (including
  `#[cfg(test)]` regions) has at most 5,000 physical lines. Fail-closed
  `tests/source_layout.rs` enforces the limit and the owned-module inventory
  (`src/fmt.rs`, `src/fmt/printer.rs`, `src/fmt/printer/syntax.rs`,
  `src/fmt/printer/syntax/measure.rs`, `src/fmt/tests.rs`, `src/operator.rs`,
  `src/cli.rs`, `src/cli/tests.rs`, `src/codegen/**`, and the rest of the
  production tree).

- **Cooked vs raw text — reprint literals from LITERAL-TOKEN SPANS, never
  from AST values.** `ExprKind::Str`, `StringLit`, and `TemplateText` carry
  COOKED values (escapes already processed by the lexer). Reprinting the
  cooked value would silently rewrite `"\u{41}"` as `"A"` and turn a `\$`
  escape into a live hole opener. Every literal echo must slice
  `SourceFile::text()` by the matching literal token span from the
  provenance-verified token stream. Node spans remain authoritative for
  syntax/group anchoring, not raw-carrier boundaries: parenthesis erasure can
  make the Int node for `(0xFF)` span the whole group. Int/Float source
  spellings likewise survive exactly (`1_000_000`, `0xFF`).
- **Trivia semantics after doc-move:** the trivia table `fmt` receives has
  attached doc runs REMOVED (ownership rule); what remains is `Comment`,
  UNATTACHED `DocComment` runs (legal — stay where they are), and
  `BlankLine`. Attached docs live in each decl's `doc: Vec<DocLine>` and
  reprint as `///` + `DocLine.text` byte-for-byte (R-M2-19: text is the raw
  post-`///` slice, untrimmed).
- **Trivia re-anchoring is span-arithmetic:** trivia entries carry only
  kind + span; interleaving comments and blank-line preservation is done by
  walking AST spans and trivia spans in source order. M2 kept every node
  spanned for exactly this.
- **Trailing-comma canon (R-M2-14):** the parser accepts one optional
  trailing comma in every comma list; the formatter NORMALIZES (proposed:
  none on single-line renderings, mandatory on multi-line — fix the rule in
  M3-plan and record it in DECISIONS.md).
- **Record-vs-block canon (§2.5 + R-M2-32):** classification is by the
  first token after `{`. The formatter must never emit output whose
  reclassification differs — e.g. an empty record must stay `{}`, a block
  must never be emitted with a first token in the classifier set
  (`ident:` / `...` / `..` / `}`). The reparse invariant (below) enforces
  this mechanically.
- **Ge-split canon (R-M2-20):** always emit a space in `List<Int> = …` so
  the printed form never re-creates the `>=` max-munch; likewise nested
  generic closers print as `>>` safely (two Gt tokens — no lexer GtGt).
- **Newline-separator law:** module decls, block items, and extern members
  are newline-separated (enforced by the parser since M2) — the printer
  emits exactly one item per line, blank lines preserved per trivia (cap
  runs of blank lines: propose max 1 consecutive, record the choice).
- **Continuation lines (§2.4):** leading `|>`/`|` continuation style is the
  canonical multi-line form (pipeline wrapping below); the suppression pass
  means the printed form round-trips.

### Scope

1. **CLI:** `uno fmt <files>` rewrites files in place when the output
   differs; prints nothing per unchanged file (propose
   `{escaped_path}: formatted` per changed file); `--check` mode (exit 1 if any
   file WOULD change, writing nothing) for CI — spec-silent surface, record the
   exact contract in DECISIONS.md. Lex/parse-dirty files: report + exit 1, never
   rewrite (the R-M2-22 gate). `uno check` validation, cap, and status semantics
   remain unchanged; M3 applies the same escaped-path record format to both
   commands.
2. **Canonical style (§6.4 examples are the law where shown):** 2-space
   indent; one blank line between module-level declarations at most (see
   cap above); syntactic label normalization (`name : x` → `name: x`, §6.4);
   declaration-order label normalization is completed with M4 resolution per
   the sequencing ruling above; spacing
   around operators per §4.3/§6.4 examples; `=>` spacing; brace spacing in
   records (`{ x: 1 }`) vs empty `{}`; list/call/record wrapping at a line
   budget (propose 100 columns — record it) with trailing commas per the
   canon; pipeline wrapping: a multi-stage pipeline that exceeds the budget
   breaks BEFORE each `|>`/`|?>` at continuation indent (§2.4/§4.4 style);
   leading-`|` ADT lists: multi-ctor types print one ctor per line with
   leading `|`; else-if chains stay flat (`} else if (…) {`).
3. **Comments:** end-of-line comments stay on their line; own-line comments
   keep their position relative to surrounding constructs; comment text is
   NEVER reflowed (only re-indented). Unattached doc runs print where their
   spans anchor them.
4. **Idempotency + fidelity invariants (the M3 test core):**
   - `fmt(fmt(src)) == fmt(src)` on every fixture and corpus/ok file;
   - in M3, `parse(fmt(src))` succeeds and yields the same AST as `parse(src)`
     modulo spans (write the span-erasing AST comparison once); after M4
     enables resolved label normalization, the only permitted non-span
     difference is the verified permutation of declared-call labeled
     arguments into declaration order;
   - trivia preservation: every Comment/DocComment in the input appears
     exactly once in the output;
   - property test: for arbitrary parse-clean corpus inputs, fmt never
     panics, output reparses clean, idempotent.
5. **Fixtures:** spec17.uno and every `tests/fixtures/spec_*.uno` format
   idempotently; a new `tests/fmt/` golden-file suite (input → expected
   output pairs, insta or committed goldens — decide in M3-plan) covering
   each style rule; negative: fmt on a parse-error file exits 1 and leaves
   the file byte-identical (assert the file content, not just the exit).

### Out of scope for M3

Type checking and resolved declaration-order label normalization (M4) ·
codegen (M6) · any parser/AST/lexer change EXCEPT a recorded bugfix with a
regression test (the schema stays frozen; if a formatter need exposes a missing
span, amend minimally + record) and the one behavior-preserving extraction of
parser-private infix spelling/precedence/associativity into a crate-private
schema shared by the Pratt parser and formatter. That extraction may change
`src/parser/expr.rs` only to consume the shared schema; it must not change the
accepted token set, binding powers, ASTs, or diagnostics, and regression tests
must cover every infix operator plus accepted and rejected post-propagation
adjacency before formatter layout work relies on it · configuration of any kind
(§6.4) · stdlib.

### Exit criteria

- `cargo build` + `cargo test` green, `cargo fmt --check` clean (Rust), zero
  warnings; the fmt golden suite + idempotency/reparse invariants green.
- `uno fmt` exit contract 0/1/2 tested (clean/would-change/IO), including
  the parse-dirty never-rewrites negative.
- Style choices (line budget, blank-line cap, trailing-comma canon, CLI
  contract) recorded in DECISIONS.md.
- M4's plan explicitly carries the resolved declaration-order formatter pass
  and its effect-warning tests.
- M3 checkbox ticked; this section rewritten for M4 with what the formatter
  learned (e.g. span gaps found, trivia anchoring subtleties).
