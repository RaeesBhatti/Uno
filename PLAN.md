# Ono compiler — living plan

Deliverable: a Rust CLI `ono` with subcommands `check` (type check), `fmt`
(format), `build` (compile to ES modules). It must handle real programs from
`ono-spec.md` (draft 0.8 — the single source of truth),
reject ill-typed programs with good errors, and emit ESM that runs correctly
under node. Engineering laws: `/home/user/Scratchpad/CLAUDE.md`.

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
   ├─ formatter   (src/fmt.rs)         — AST + comment/blank-line trivia → canonical text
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
                  src/cli.rs)          — check | fmt | build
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
- The stdlib has two halves that must not disagree: Ono-side type signatures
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

Out of scope (record in DECISIONS.md): `ono test` runner, LSP, `ono doc`,
package manager, `.d.ts` emission, source maps, `--check-externs`, `web/*`
browser modules (node has no DOM; `web/http` optional at the end only if
node's fetch makes it cheap). These do not gate the deliverable definition.

## Milestones

- [x] M0 (iteration 1): plan + `cargo init` scaffold — this document.
- [x] M1 (iteration 1): lexer + AST + CLI skeleton + diagnostics plumbing.
- [x] M2 (iteration 2): parser — full grammar, all declaration/expression/
      pattern forms, precedence, record-vs-block, templates; parse the §17
      program and spec snippets.
- [ ] M3 (iteration 3): formatter — `ono fmt` canonical style (§6.4 law,
      label normalization, pipeline wrapping, idempotent).
- [ ] M4 (iteration 4): type checker I — module graph, name resolution,
      declarations (ADT/abstract/function), bidirectional inference, labels
      E071x, records flow/rest E0632, single-ctor unnamed payload E0631
      (owes the negative test — R-M2-35), dot rules E0601/E0311, operators,
      stdlib signature table (core modules).
- [ ] M5 (iteration 5): type checker II — match exhaustiveness, `?`/`return`/
      `async`/`await`/Task, equality comparability, Dict/Set key constraint,
      templates, extern blocks, `main` shapes, remaining E-codes, error
      message polish to the §15 budget.
- [ ] M6 (iteration 6): codegen + runtime — ESM emission per §14
      representations, self-tail-call elimination, `?` → early return,
      match compilation, runtime/std/*.mjs, `ono build` + node execution of
      example programs.
- [ ] M7 (iteration 7): hardening — end-to-end: `check`/`fmt`/`build` on a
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
`tests/fixtures/spec17.ono` fixture lexing clean under `cargo test`, and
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
decls / block items / extern members. `ono check` lexes + parses (exit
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

## NEXT milestone: M3 — formatter (iteration 3)

One deliverable: `src/fmt.rs` — `ono fmt` produces THE canonical formatting
(§6.4: "There is exactly one way Ono code is formatted. The formatter is not
configurable."), consuming exactly what the parser produces: the frozen AST
plus the post-doc-move trivia table plus the `SourceFile`. Detailed task
breakdown happens in `docs/plans/M3-plan.md` at iteration start; this
section is the normative scope and carries what M2 learned that the
formatter needs.

### Hard gate inherited from M2 (R-M2-22)

`ono fmt` on a file with ANY lex or parse diagnostics reports them (same
renderer/cap as `check`) and exits 1 — it NEVER rewrites the file. The
parser DROPS failed constructs from the Module, so formatting a
parse-dirty file would silently delete the user's declarations (law 4).
This is the first consumer of the R-M2-22 bar; M4 inherits the same gate.

### What the parser learned that the formatter needs

- **Cooked vs raw text — reprint strings and templates from SOURCE SPANS,
  never from AST values.** `ExprKind::Str`, `StringLit`, and `TemplateText`
  carry COOKED values (escapes already processed by the lexer). Reprinting
  the cooked value would silently rewrite `"\u{41}"` as `"A"` and turn a
  `\$` escape into a live hole opener. Every literal echo must slice
  `SourceFile.text` by the node's span. (Int/Float literals likewise:
  reprint the source spelling — `1_000_000` and `0xFF` must survive.)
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

1. **CLI:** `ono fmt <files>` rewrites files in place when the output
   differs; prints nothing per unchanged file (propose `{path}: formatted`
   per changed file); `--check` mode (exit 1 if any file WOULD change,
   writing nothing) for CI — spec-silent surface, record the exact contract
   in DECISIONS.md. Lex/parse-dirty files: report + exit 1, never rewrite
   (the R-M2-22 gate). `ono check` behavior unchanged.
2. **Canonical style (§6.4 examples are the law where shown):** 2-space
   indent; one blank line between module-level declarations at most (see
   cap above); label normalization (`name : x` → `name: x`, §6.4); spacing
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
   - `parse(fmt(src))` succeeds and yields the same AST as `parse(src)`
     modulo spans (write the span-erasing AST comparison once);
   - trivia preservation: every Comment/DocComment in the input appears
     exactly once in the output;
   - property test: for arbitrary parse-clean corpus inputs, fmt never
     panics, output reparses clean, idempotent.
5. **Fixtures:** spec17.ono and every `tests/fixtures/spec_*.ono` format
   idempotently; a new `tests/fmt/` golden-file suite (input → expected
   output pairs, insta or committed goldens — decide in M3-plan) covering
   each style rule; negative: fmt on a parse-error file exits 1 and leaves
   the file byte-identical (assert the file content, not just the exit).

### Out of scope for M3

Type checking (M4) · codegen (M6) · any parser/AST/lexer change EXCEPT a
recorded bugfix with a regression test (the schema stays frozen; if a
formatter need exposes a missing span, amend minimally + record) ·
configuration of any kind (§6.4) · stdlib.

### Exit criteria

- `cargo build` + `cargo test` green, `cargo fmt --check` clean (Rust), zero
  warnings; the fmt golden suite + idempotency/reparse invariants green.
- `ono fmt` exit contract 0/1/2 tested (clean/would-change/IO), including
  the parse-dirty never-rewrites negative.
- Style choices (line budget, blank-line cap, trailing-comma canon, CLI
  contract) recorded in DECISIONS.md.
- M3 checkbox ticked; this section rewritten for M4 with what the formatter
  learned (e.g. span gaps found, trivia anchoring subtleties).
