# Slate compiler — living plan

Deliverable: a Rust CLI `slate` with subcommands `check` (type check), `fmt`
(format), `build` (compile to ES modules). It must handle real programs from
`/home/user/Scratchpad/slate-spec.md` (draft 0.8 — the single source of truth),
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
   │  parser       (src/parser.rs)     — recursive descent + Pratt expressions
   ▼                                     (precedence table §4.3)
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
CLI              (src/main.rs)         — check | fmt | build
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
- The stdlib has two halves that must not disagree: Slate-side type signatures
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

Out of scope (record in DECISIONS.md): `slate test` runner, LSP, `slate doc`,
package manager, `.d.ts` emission, source maps, `--check-externs`, `web/*`
browser modules (node has no DOM; `web/http` optional at the end only if
node's fetch makes it cheap). These do not gate the deliverable definition.

## Milestones

- [x] M0 (iteration 1): plan + `cargo init` scaffold — this document.
- [x] M1 (iteration 1): lexer + AST + CLI skeleton + diagnostics plumbing.
- [ ] M2 (iteration 2): parser — full grammar, all declaration/expression/
      pattern forms, precedence, record-vs-block, templates; parse the §17
      program and spec snippets.
- [ ] M3 (iteration 3): formatter — `slate fmt` canonical style (§6.4 law,
      label normalization, pipeline wrapping, idempotent).
- [ ] M4 (iteration 4): type checker I — module graph, name resolution,
      declarations (ADT/abstract/function), bidirectional inference, labels
      E071x, records flow/rest E0632, dot rules E0601/E0311, operators,
      stdlib signature table (core modules).
- [ ] M5 (iteration 5): type checker II — match exhaustiveness, `?`/`return`/
      `async`/`await`/Task, equality comparability, Dict/Set key constraint,
      templates, extern blocks, `main` shapes, remaining E-codes, error
      message polish to the §15 budget.
- [ ] M6 (iteration 6): codegen + runtime — ESM emission per §14
      representations, self-tail-call elimination, `?` → early return,
      match compilation, runtime/std/*.mjs, `slate build` + node execution of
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
`tests/fixtures/spec17.slate` fixture lexing clean under `cargo test`, and
`DECISIONS.md` (now the normative home of every recorded ruling, including
the newline token-stream contract). 71 tests green in debug and release.

## NEXT milestone: M2 — parser (iteration 2)

One deliverable: `src/parser.rs` — a hand-written recursive-descent parser
with a Pratt expression core, consuming the M1 token stream (plus trivia
table, plus the `SourceFile` itself: trivia entries carry only kind + span,
and the frozen `DocLine.text: String` must be sliced from source by span —
the lexer.rs comment forbidding source re-reads governs trivia
CLASSIFICATION of `///` vs `//`, not text extraction) and producing the
**frozen** `src/ast.rs` schema. No schema churn: if the schema genuinely
cannot express a spec form, amend it minimally AND record why in
DECISIONS.md. Every parse decision below that the spec does not state
verbatim carries an inline R-M2-N label; those inline labels ARE the
complete enumeration of M2's spec-silent rulings — do not re-derive them
mid-implementation — and each must be copied into DECISIONS.md when
implemented.

### Scope

1. **Module structure** (§11.1): imports first (all three forms; `from` is
   the contextual LowerIdent `"from"`, per DECISIONS.md), then declarations.
   An import after the first non-import declaration is a parse error (spec
   shows imports at the top; simplest rule, keeps the module graph readable
   — ruling R-M2-1). Module level admits ONLY `Decl` forms; a bare
   expression at module level is a parse error naming what was found.
2. **Declarations**: `function` (async, `<T, U>` generics, labeled+annotated
   params per DECISIONS.md, optional return type, block body) · `type` ADT
   and abstract (RHS classification below) · module-level `let` (plain name
   only, optional annotation) · `extern "mod" { … }` blocks with `as`
   renames and required return types · `test "name" { … }` and
   `async test "name" { … }` (ruling R-M2-2: §13.1 says "if marked async" —
   the marker is a leading `async`, mirroring functions) · `export` and doc
   handling per the AST's fields (export legal only on Function/TypeAdt/
   TypeAbstract/Let).
3. **Type-declaration RHS classification** (§3.3 vs §3.4, ruling R-M2-3):
   after `type Name<…> =`,
   - leading `|` → ADT constructor list;
   - `{`, `(`, or `Nil` → abstract type (record / function type RHS);
   - UpperIdent immediately followed by `(` → ADT (first constructor with
     arguments; `(` after a type name is constructor syntax — no
     parenthesized-type form exists, ruling R-M2-4);
   - otherwise parse a type expression; if a `|` follows and the parsed
     type expression was a bare UpperIdent with no `<…>`, reinterpret as a
     nullary first constructor and continue the ADT list; a `|` after any
     other type expression is a parse error;
   - a lone bare UpperIdent RHS with no `|` and no `(` (`type Plan = Free`)
     is an **abstract type**, never a one-nullary-constructor ADT (a
     single-nullary ADT is isomorphic to `Nil` and the spec's §3.4 wording
     covers the abstract reading — ruling R-M2-5).
   Constructor parsing: shape (`Name(field: Type, …)`, one or more named
   fields), payload (`Name(Type)`, exactly one unnamed), nullary (`Name`).
   `CtorKind::Shape` is never constructed empty (M1 invariant); `Name()` in
   a type declaration is a parse error. Mixed named/unnamed constructor
   parameters are a parse error citing §3.3's two forms.
   Ruling R-M2-20 (`>=` vs unspaced generic close): the lexer max-munches
   `>=` into one `Ge` token, so legal-intent-but-unformatted code like
   `let x: List<Int>= []` would otherwise die on a bewildering
   "expected `>`". When the type parser expects `>` closing a
   type-argument list and the current token is `Ge`, split it: consume it
   as `Gt` and synthesize an `Eq` token at the second byte, spans adjusted
   (the standard TypeScript/Rust approach). Expression-context `a >= b`
   is untouched.
4. **Expressions** — Pratt loop over the §4.3 table, all 12 levels:
   - level 1 postfix loop: calls `f(args)` (the `Arg` enum: `label: expr` on
     LowerIdent+Colon lookahead, `..expr` spread, else `Bare`), `.name`,
     `?.name`;
   - level 2 prefix: `!`, `-`, `await` (operand = a level-1/2 expression, so
     `await t?` groups per §8.3);
   - levels 3–8 binary left-assoc; level 9 `??` right-assoc;
   - level 10 `|>`/`|?>` left-assoc, mixable — **the stage is validated
     structurally at parse time** (ruling R-M2-6, stated exactly and
     neutrally): a stage passes iff its parsed shape is `Var`, a `Field`
     chain of any depth, `CtorName`, or a `Call` (any callee) — so
     `x |> Some` (constructors are functions, §3.3) and `x |> a.b.c` (a
     function-typed record field; dotted-head classification is deferred to
     M4) pass the parse-time check; any other shape — `x |> 5` — is a parse
     error with the §4.4 sentence. Semantic legality of constructor and
     deep-field stages stays M4's, mirroring the `Arg::Bare` neutrality
     principle;
   - level 11 postfix `?` (a loop, so a `?` after pipes takes the whole
     pipeline). Ruling R-M2-16: after an unparenthesized postfix `?`, the
     ONLY token that may extend the expression is another postfix `?` (the
     level-11 loop itself); any operator token following it (`+`, `|>`,
     `.`, `??`, …) is a parse error with the §4.3 hint ("mid-expression
     propagation needs parens: `(e?) + 1`"). Rationale: §4.3 makes `?` the
     loosest postfix level, scoping over an entire pipeline, so a standard
     `lbp >= min_bp` Pratt loop would silently accept `e? + 1` as
     `(e?) + 1` and `x |> f? |> g` as `((x |> f)?) |> g` — parses the spec
     forbids. The loop must stop and error instead;
   - `return e` / `panic(e)` / `assert e` / `inspect(e)` as keyword
     expression forms — ruling R-M2-17 (a genuine interpretive split: §2.6
     calls all three "call-like syntax", yet every spec usage of `assert`
     is bare — `assert cond`, `assert out == ["ana"]`): `panic` and
     `inspect` require exactly one parenthesized operand (`panic()` and
     `panic(a, b)` are parse errors; the AST's Panic carries exactly one
     operand), while `return` and `assert` take a bare full expression to
     the construct's end; `return` requires an operand (the spec never
     shows a bare `return`; `return Nil` is the explicit spelling — ruling
     R-M2-7).
   Primaries: literals, `Nil`, template tokens, LowerIdent (`Var`),
   UpperIdent (`CtorName`), `(…)` groups, lambdas, list literals, records vs
   blocks, `if`, `match`.
5. **Lambda vs parenthesized group** (ruling R-M2-8): at `(`, scan ahead to
   the matching `)` (tracking nesting of `(`/`[`/`{`); if the next token
   after it is `=>`, parse a lambda (params: LowerIdent with optional
   `: Type` annotations), else a parenthesized expression. `()` not followed
   by `=>` is a parse error ("empty parentheses are not an expression").
   Also folded into R-M2-8: a `=>` reached where an operator or terminator
   was expected — i.e. after a complete non-parenthesized expression, as in
   `x => x + 1` — is a parse error with the hint "lambda parameters need
   parentheses: `(x) => ...`"; every spec lambda parenthesizes its params.
6. **Record vs block** (§2.5 + DECISIONS.md): `{` in expression position is
   a record iff the first non-Newline token inside is `LowerIdent :` (two-
   token lookahead), `...`, or `}` (empty `{}` = empty record, always).
   Otherwise a block. Ruling R-M2-9: in positions that REQUIRE a block
   (function/test bodies, `if`/`else` branches), run the §2.5
   record-vs-block lookahead, and report ANY record-classified `{` there —
   empty `{}`, `ident:` first, or `...` first (e.g. the TS-habit
   `if (cond) { value: x } else { value: y }`) — with a targeted
   parse-time diagnostic worded per position: on `if`/`else` branches the
   hint includes "a Nil branch is spelled `{ Nil }`"; on function/test
   bodies that hint is wrong, so the message says a body must be a block
   (exact wording chosen at implementation, `{ Nil }` only on branches).
   Honesty note: the frozen AST cannot represent a record in these
   positions (`IfExpr.then: Block`), so this is a recorded parse-time
   interpretation of §2.5's note (which makes `if (c) {}` a TYPE error —
   reporting it at parse time shifts it left, law 5), not a claim that
   nothing legal is rejected; revisit in M4 if the checker needs the
   record reading instead.
   A block's last item must be an expression (blocks evaluate to their final
   expression, §4.2); a block ending with `let` is a parse error telling the
   user to end with a value (`Nil` if none) — ruling R-M2-10.
7. **`if`/`match`**: `if` requires a parenthesized condition (every spec
   example; ruling R-M2-11) and block branches; `else` takes a block or
   another `if` (frozen AST). `match` parses a scrutinee expression, then a
   brace body of comma-separated arms (`pattern (if guard)? => expr`),
   trailing comma allowed, at least one arm required (zero arms is a parse
   error — nothing to be exhaustive over).
8. **Templates**: assemble `TemplateHead (expr TemplateMiddle)* expr
   TemplateTail` / `TemplateComplete` into the alternating `Template` node.
   A tag is recognized when a just-parsed `Var` or single-level
   `Field { base: Var }` expression is **span-adjacent** to the template's
   first token (prev.span.end == template.span.start): fold into
   `TemplateTag::Bare`/`Qualified`. A non-adjacent identifier before a
   template on one line is a parse error with the adjacency hint (ruling
   R-M2-12). Deeper tag paths (`a.b.c`\`…\`) are a parse error — only the
   two AST tag shapes exist.
9. **Patterns** (§4.5): all `PatternKind` forms into the neutral
   `CtorPattern`; `name: subpattern` and pun args; record patterns
   (pun / `field: subpattern`); list patterns with `...rest`/`..._` in last
   position only (a rest elsewhere is a parse error); `p as name`;
   literal patterns Int/String/Bool/Nil. A Float literal in pattern position
   is a parse error carrying §4.5's hint (ranges with guards). A `-` before
   an Int literal pattern is a parse error — the pattern grammar has no
   unary minus; match negatives with guards (ruling R-M2-13). `Ctor()` in
   pattern position is a parse error (nullary patterns are bare, §4.5 /
   AST invariant).
10. **Block-level `let`**: `LetLhs` = name, record pattern, or constructor
    pattern (irrefutable classes; the recursive check is M4's), optional
    annotation, `=`, expression.
11. **Newline discipline** (the DECISIONS.md contract is normative, extended
    in place for M2): the parser keeps a mode stack — entering `(`, `[`, a
    match body, a confirmed record literal, a record-PATTERN `{`, a
    record-TYPE `{`, a generic `<…>` argument list, or a template hole
    pushes *skip-newlines*; entering a block (or extern block) pushes
    *keep-newlines*; the record-vs-block lookahead itself skips Newlines.
    The three added contexts (record pattern, record type, generics) are
    comma-separated lists exactly like every pre-existing skip context —
    without them, a multi-line `let { \n added: total, \n } = r` in a block
    or a multi-line `type Token = { … }` dies on a surviving interior
    Newline; generics are ruled skip explicitly (the simplest choice)
    rather than left to whatever the loop happens to do. In keep mode,
    Newline terminates the
    current construct (the lexer's §2.4 suppression pass already deleted
    newline runs before continuation tokens). Statements inside blocks and
    declarations at module level are newline-separated; extern-block
    signatures likewise.
12. **Trailing commas** (ruling R-M2-14): every comma-separated list
    (call args, params, ctor fields, generics, record fields/types, list
    literals/patterns, import items, match arms) accepts one optional
    trailing comma — one uniform rule; the formatter (M3) normalizes.
13. **Doc trivia attachment**: the parser MOVES the maximal run of
    `DocComment` trivia immediately preceding a declaration's first token
    (no blank line inside the run or between run and declaration) onto that
    declaration's `doc` field; a doc run that attaches to nothing (blank
    line before the declaration, end of file, or preceding a non-declaration)
    stays in the trivia table unattached — not an error (ruling R-M2-15).
    Extern member signatures take doc the same way inside the block.
    Ruling R-M2-19 (doc text content): `DocLine.text` holds the raw line
    content after the `///` prefix with NO trimming (a leading space stays),
    sliced from the `SourceFile` by the trivia span, so the M3 formatter can
    round-trip doc comments byte-for-byte.
14. **Error recovery**: on a parse error inside a module-level declaration,
    record the diagnostic and resynchronize to the next line starting with a
    declaration keyword (`import export function type let extern test
    async`) at brace depth zero; inside a block, resynchronize to the next
    Newline (keep mode) or the closing `}`. Progress invariant: recovery
    always consumes at least one token past the error point before scanning
    for a sync target — a parse error AT a token that is itself a sync
    target (e.g. a line already starting with `type`) must never re-enter
    the loop at the same position and hang. First error per construct is
    authoritative; recovery exists so `slate check` reports more than one
    error per file, never to guess intent. Diagnostics use the M1 renderer;
    parse errors get codes E0011+ (extending the M1 lexical block; semantic
    codes stay as the spec assigns them).
    Ruling R-M2-18 (nesting depth): the parser carries ONE nesting-depth
    counter shared by expression/type/pattern/block recursion with a fixed
    limit (500); exceeding it emits a new E00xx "nesting too deep"
    diagnostic and recovers — never a stack overflow. A file of 100k
    consecutive `(` must exit 1 through the documented 0/1/2 contract, not
    die on a signal (M1 already holds this line for adversarial input:
    4 GiB cap, overflow-safe literals, render cap).
15. **CLI**: `slate check` now lexes + parses (caveat shrinks to "typecheck
    not yet implemented"); exit codes unchanged (0 clean / 1 diagnostics /
    2 usage-IO).

### File layout

```
src/parser.rs         the parser (split into src/parser/{mod,decl,expr,pat}.rs
                      only if it passes ~2500 lines — mirror the lexer's style)
tests/parser.rs       integration tests: fixtures + AST shape assertions
tests/fixtures/       spec17.slate (existing, must parse clean) + new snippet
                      fixtures from the spec (see the inventory's fixture
                      convention — some snippets need a body wrapper)
```

Unit tests live inline (`#[cfg(test)]`) next to the parser like the lexer's;
integration tests assert AST shapes for the load-bearing forms.

### Test inventory (owed; commandment 10 — negative space included)

Positive:
- `spec17.slate` parses with zero diagnostics; spot-assert: 6 imports, the
  `Row` shape decl, module-level `decodeUsers` let whose value contains the
  multi-line record literal (newline contract), the async functions, the
  match with list patterns and template holes, the test block.
- New snippet fixtures from the spec, under this fixture convention (record
  it in DECISIONS.md alongside R-M2-1 when implemented): declaration-shaped
  snippets stay at module level verbatim — §7.2 (`loadConfig`), §12.1
  (`readUser`), §12.2 (both extern blocks); snippets containing bare
  expression statements CANNOT be module-level verbatim fixtures (R-M2-1
  makes a bare module-level expression a parse error), so they are embedded
  unchanged inside a `function` or `test` body wrapper — §4.4 (pipelines,
  `|?>`, trailing `?`; slate-spec.md:536, 549-551), §8.3/§8.4 (await/pipe/
  `?` groupings; the hot-task bind-then-await snippet ending in a bare
  `createReport(...)` call, slate-spec.md:939), §9.2 (Cell,
  slate-spec.md:968-969). Each must parse clean. §2.4 is handled specially:
  its `let`/`type` continuation examples remain module-level positives, but
  the `let x = f` NEWLINE `(y)` example (slate-spec.md:173-174, which the
  spec itself annotates "Likely an error you want") is covered ONLY by the
  two-block-items AST assertion below plus the existing "bare expression at
  module level" negative — never by a parse-clean fixture.
- Grouping asserts (AST shape, not just "parses"): `a ?? b ?? c`
  right-assoc; `await http.get(url: u)?` ≡ `(await …)?`; a `?` after a
  3-stage pipeline wraps the whole `Pipe` chain; `a + b * c`; `!x.f` (prefix
  binds the postfix chain); `|>`/`|?>` mixed left-assoc;
  `emp?.manager?.name ?? "no manager"` (§6.3, slate-spec.md:782) as a
  chained OptField spine under a `??` node (level-1 postfix vs level-9
  coalescing); `(e?) + 1` accepted; `a + b?` accepted and grouped as
  `(a + b)?` (R-M2-16's positive side).
- One test per TypeExpr form: Named with args, nested generics, record-type
  RHS (`type Token = { hash: String, expires: Int }`), `type X = Nil`, and
  function types — `type Handler = (Request) => Task<Response, HttpError>`
  verbatim from §3.4 (slate-spec.md:331-333), zero-param `() => Nil`, and a
  function-typed parameter annotation (`transform: (T) => U`,
  slate-spec.md:425) — asserting AST shape for each R-M2-3 classifier
  branch (`{`, `(`, `Nil`, bare UpperIdent). Without this line,
  `TypeExprKind::Function` and the `(`-classifier branch could be broken or
  absent with all other criteria green.
- One test per declaration form (incl. all three import forms, `as` alias,
  export/doc variants, generic function + generic abstract type, multi-line
  leading-`|` ADT, single-line ADT, all three ctor forms, async test).
- One test per expression primary and per pattern form, incl. `..u`
  constructor spread in calls, `...p` record spread, record-bodied lambda
  both spellings (`(x) => ({ value: x })` and unparenthesized per §2.5),
  zero/one/multi-param and annotated lambdas, tagged templates (bare +
  qualified) and template with a block-in-hole (newlines kept inside the
  nested block — contract), `p as name`, nested patterns, `[x, ..._]`.
- `let x = f` NEWLINE `(y)` inside a block parses as TWO block items (§2.4's
  own example) — assert the item count.
- Pipe stage shapes per R-M2-6: `x |> Some` and `x |> a.b.c` parse
  (alongside the `x |> 5` negative below).
- Newline mode-stack extensions (item 11): a multi-line record TYPE
  declaration and a multi-line record PATTERN in a block-level `let` both
  parse.
- R-M2-20: `let x: List<Int>= []` parses (the `Ge` split), and `a >= b`
  still parses as a comparison.
- Trailing commas accepted in each list form.
- Doc attachment: run attaches; blank-line-separated run stays in trivia;
  one test asserts the exact `DocLine.text` content including any leading
  space (R-M2-19: raw text after `///`, no trimming).

Negative (each asserts code + message substance, M1 style):
- Owed from M1: `export let { a, b } = …` at module level · leading `|` in
  expression context · Float literal pattern (hint: guards) ·
  `shapes.Circle(x: 1)` and `http.HttpError` module-qualified Upper
  references (hint: `import { type T, Ctor } from "…"`).
- `else 5` · `if c > 0 { … }` (missing parens) · `if (c) {}` (the R-M2-9
  diagnostic) · `if (c) { x: 1 } else { y: 2 }` and `if (c) {} else {}`
  (R-M2-9 on non-empty record openers and both branches) ·
  `function f(): Nil {}` (R-M2-9's function-body wording, not the
  `{ Nil }` branch hint) · block ending in `let` · `match x { }` (zero
  arms) · `x |> 5` (stage validation) · `Free()` in pattern position ·
  `-1` as a pattern · rest pattern not in last position ·
  `sql \`…\`` with a space (tag adjacency) · `a.b.c\`…\`` (tag depth) ·
  `()` bare · import below a declaration · bare expression at module level ·
  `Name()` empty ctor in a type declaration · mixed named/unnamed ctor
  params · `let let = 1` (keyword as binder) · `type X = Int | Circle(r:
  Float)` (`|` after a non-ctor RHS… i.e. the R-M2-3 reinterpret rule's
  boundary: `Int` IS a bare UpperIdent so this parses as ADT with nullary
  `Int` ctor — assert instead `type X = List<Int> | Y` errors) · extern fn
  without a return type · `type X = (Int)` with no following `=>` (no
  parenthesized-type form exists, R-M2-4).
- R-M2-16: `e? + 1` rejected with the parenthesize hint ("mid-expression
  propagation needs parens: `(e?) + 1`") · `x |> f? |> g` rejected.
- R-M2-17: `panic()` and `panic(a, b)` are parse errors (Panic carries
  exactly one operand) · bare `return` (R-M2-7, previously ruled but
  untested) · `panic "msg"` (parens required).
- Imports/exports: `import { parse } from "std/json"` — named-import items
  are types and constructors, never functions (§11.1; ImportItem carries
  only UpperName), hint that functions are called qualified
  (`json.parse(...)`) · `import "std/option" as Opt` — the alias binds a
  module name and must be lowercase (ImportKind::Alias(LowerName)) ·
  `export extern "m" { … }` and `export test "t" { … }` — export is legal
  only on Function/TypeAdt/TypeAbstract/Let (§11.1), asserting the error
  names the form AND the declaration is not silently accepted with
  `export` dropped.
- TS-habit spreads and lambdas (M1's pointed-hint standard, extended):
  `x => x + 1` with the "lambda parameters need parentheses: `(x) => ...`"
  hint (R-M2-8) · `f(...u)` — constructor spread in call args is `..u`
  (§3.3; DotDot and Ellipsis are distinct tokens) · `{ ..p, x: 1 }` —
  record spread is `...p` (§3.2) · `[...xs]` — list literals have no
  spread form.
- R-M2-18: ~10k nested delimiters yields the "nesting too deep" diagnostic
  and exit code 1, never a stack overflow.
- Recovery progress: consecutive malformed declarations (e.g. `type = |`
  on two adjacent lines) terminate with one diagnostic per construct — the
  progress-invariant regression test.

### Exit criteria

- `cargo build` + `cargo test` green, `cargo fmt`-clean, zero warnings.
- `tests/fixtures/spec17.slate` and every new snippet fixture (under the
  inventory's fixture convention — declaration-shaped snippets verbatim at
  module level, bare-expression snippets embedded unchanged in a body
  wrapper) parse with zero diagnostics under `cargo test`.
- The full test inventory above is implemented and green.
- `slate check` exits 0/1/2 correctly on parseable/unparseable/missing
  input (extend the existing CLI tests to a parse-error file).
- All R-M2-1 … R-M2-20 rulings (the inline R-M2-N labels above are the
  complete enumeration, per the section intro), plus the fixture convention,
  recorded in DECISIONS.md (refined in place if implementation contradicts a
  detail — never silently diverged from).
- M2 checkbox ticked; this section rewritten for M3 (formatter) with the
  same level of detail, including what the parser learned that the
  formatter needs (trivia semantics, span fidelity, trailing-comma and
  record-vs-block canon); committed on
  `claude/perry-architecture-overview-em1o5e`.

### Explicitly out of scope for M2

Type checking and name resolution (dotted-head and `Arg::Bare`/
`CtorPatternArg::Bare` classification stay neutral — M4) · E0631/E0632/E07xx
semantic errors · formatter output (M3 — but keep spans and trivia faithful,
M3 consumes them) · codegen · stdlib signatures · module graph / import
resolution (M4) · `?`-and-`return`-inside-lambda scoping checks (M4/M5).
