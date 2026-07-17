# DECISIONS

Where the spec (`ono-spec.md`, draft 0.8) is silent,
the simplest conforming interpretation is chosen and recorded here — never
invented silently (ground rules; CLAUDE.md law 4). Entries are normative for
this implementation; later milestones refine entries in place rather than
duplicating them (law 6).

## Scope cuts (iteration budget)

- **No `ono test` runner, LSP, `ono doc`, package manager, source maps,
  `.d.ts` emission, `--check-externs`.** Spec §12.5/§14/§15 mention them; the
  deliverable definition is `check`/`fmt`/`build` — cut consciously, not
  silently.
- **`test` blocks are parsed and type-checked (M5) but never run** (no test
  runner); stripped from builds per §13.1.
- **`web/*` modules are not shipped** (node target, no DOM). `std/fs`,
  `std/timer` are bound over node APIs. Revisit `web/http` in M7 only if
  node's fetch makes it trivially cheap.

## Lexing

- **Newline tokens + the single §2.4 suppression pass.** The lexer emits
  Newline tokens (blank lines included) and one post-pass deletes the WHOLE
  run of consecutive Newlines before a continuation token: blank lines and
  comment-only lines do not interrupt continuation (§2.4 keys the rule off a
  line's *first token*; blank and comment lines have none).
- **Newline token-stream contract (lexer ↔ parser)** — this entry is the ONE
  normative statement of the contract: the lexer emits all Newline tokens
  plus the one suppression pass above; the parser (M2) skips Newline tokens
  while inside `(` and `[`, inside match bodies and confirmed record
  literals, inside record PATTERN braces and record TYPE braces, inside
  generic `<…>` argument lists, inside the named-import `{…}` list
  (`import { type A, B } from "x"` — R-M2-30: a comma-separated list like
  every other skip context, and `type A` is not a §2.4 continuation token,
  so a wrapped multi-line named import would otherwise die on a surviving
  interior Newline), and inside a template hole (`${…}`) at hole depth —
  but NOT inside blocks (where newlines terminate statements, including
  blocks nested within a hole). The ambient/base mode at module level is
  **Keep** (R-M2-30), seeded as the bottom of the parser's mode stack and
  never popped. Two boundary clarifications (R-M2-37, review round 2): the
  `{` that OPENS a block is consumed in the AMBIENT mode — a newline
  skipped by the enclosing Skip context can never block it (`f(` NEWLINE
  `{ Nil })` and a match arm's `=>` NEWLINE `{ … }` parse) — and a
  template hole's middle/tail terminator is checked INSIDE the hole's Skip
  scope, so a newline between the hole expression and the `}` never
  surfaces as an error. The record-pattern, record-type,
  and generics contexts are comma-separated lists exactly like every other
  skip context (consistent with the uniform trailing-comma ruling); without
  them a multi-line record pattern in a block-level `let`, a multi-line
  `type Token = { … }` declaration, or a wrapped generic argument list
  would die on a surviving interior Newline. Generics are ruled skip
  explicitly rather than left to accident. In Keep mode a Newline
  TERMINATES the current construct, and the separator direction is
  enforced, not assumed: after each module-level declaration, block item,
  and extern-block signature the parser REQUIRES a Newline (or the closing
  delimiter/EOF) before the next item — `{ a b }`, `let x = 1 let y = 2`
  on one line, and one-line adjacent extern signatures are parse errors
  (E0011 "expected a newline between …"), never silently accepted as two
  items (a wrong-accept would flow into M3 fmt and M4 typing).
  The record-vs-block `{` distinction is parser-only
  per §2.5, so this cannot be lexer bracket-depth suppression — and the
  parser's record-vs-block classification of `{` examines the first
  NON-Newline token after the `{` (equivalently, the parser's Newline-skip
  applies to the classification lookahead as well). The classifier set is
  deliberately WIDER than §2.5's exact set (`identifier:` | `...` | `}`):
  a first-token `..` (DotDot) also classifies as a record open (R-M2-32),
  so `{ ..p, … }` takes the RECORD path and dies on E0027 with the "`...p`"
  hint instead of a hint-less E0011 from the block path. Acknowledged
  consequence: in a required-block position `function f(): Nil { ..p }` is
  record-classified and reports E0017 rather than E0027 — accepted: both
  diagnose the construct, and the classifier stays one shared predicate.
  Rationale for the Newline-skipping lookahead: in the spec's
  own §17 program (ono-spec.md:1433) `decode.shape(of: Row, fields: {` is
  followed by a Newline token before `name:`; `name` is not a §2.4
  continuation token, so the Newline survives the suppression pass, and a
  literal reading of §2.5 ("the first token inside is `identifier:` or
  `...`") would classify the `{` as a block and break the committed
  spec17.ono fixture in M2. The hole rule is written down because a hole
  is an arbitrary expression, so spec-legal code can emit Newlines before
  TemplateMiddle/TemplateTail that survive the suppression pass
  (TemplateTail is not a continuation token) — without the rule, M2 would
  inherit whatever the parser loop happens to do.
- **`from` is contextual (§2.6):** lexed as an ordinary identifier,
  recognized by the parser inside import forms only. Because the alias
  position of `import "path" as name` is inside an import form, `from` is
  rejected there (E0023, review round 1); every non-import use (`let from
  = 1`, `function from()…`) stays an ordinary identifier.
- **Identifier alphabet: ASCII-only** — `LowerIdent = [a-z][A-Za-z0-9]*`,
  `UpperIdent = [A-Z][A-Za-z0-9]*`. `_` is **not** an identifier character
  anywhere: it exists only as the standalone `Underscore` token and between
  digits of numeric literals. Rationale: §2.2 makes casing **syntax**
  (ono-spec.md:104-110), and a habitual `[a-z][A-Za-z0-9_]*` scanner would
  silently accept `snake_case`, quietly falsifying the law; non-ASCII
  letters (uncased scripts, `é`, `Δ`) have no casing to classify and hit
  E0001 outside strings/comments/templates. Tested negatively (`foo_bar`
  with a camelCase hint, `x_`, `__`, `café`).
- **`_` is its own `Underscore` token and `_foo` is NOT a legal identifier:**
  §2.2 admits only camelCase and PascalCase, and the spec never uses a
  leading-underscore name. A `_` immediately followed by an identifier
  character, a digit, or another `_` (`_foo`, `_1`, `__`) is a lex error,
  not a binding — and by the alphabet ruling, `_` *after* identifier
  characters (`foo_bar`, `x_`) is equally an error, not silently part of the
  name.
- **Raw newlines inside template literal parts are legal and kept verbatim**
  (spec is silent; simplest conforming choice — matches JS), except that
  CRLF is normalized per the CRLF ruling below. Tested in M1.
- **Escapes inside template parts:** §2.3 (ono-spec.md:121) defines the
  escape set for String literals only. Ruling: template parts recognize the
  String escape set (`\n \t \\ \" \u{…}`) plus `` \` `` for a literal
  backtick and `\$` for a literal `${`; an unknown escape in a template part
  is the same unknown-escape error as in strings. Dual ruling for the
  unescaped character (matches JS): only the exact two-character sequence
  `${` opens a hole; a bare `$` NOT followed by `{` is literal template
  text. Tested positively and negatively in M1.
- **Plain-string negative space:** a raw newline (or EOF) inside a plain
  `"…"` literal is an unterminated-string error reported at the end of that
  line, with lexing resuming on the next line so diagnostics on later lines
  still surface. This is deliberately the OPPOSITE of the verbatim-newline
  ruling for templates — the asymmetry is recorded, not accidental:
  multi-line text belongs in templates, and an unclosed `"` swallowing the
  rest of the file would hide every later error. A `\u{…}` escape must
  denote a Unicode scalar value: empty `\u{}`, unterminated `\u{41` at
  EOF/closing quote, non-hex digits, values > 0x10FFFF, and surrogates
  0xD800–0xDFFF are each lex errors (enumerated tests in M1).
- **M1 CLI honesty:** `fmt` and `build` print "not implemented until M3/M6"
  to stderr and exit 2 rather than exiting 0 having done nothing; `check`
  runs lex-only with a printed caveat because it honestly reports the
  verification that exists (CLAUDE.md law 4). Exit codes: 0 = the command
  did its job, 1 = diagnostics, 2 = usage/IO/not-implemented; zero input
  files is a usage error (2); with mixed failure classes all files are
  reported and the exit is the maximum severity.
- **Numeric-literal grammar edges** (spec shows exemplars only; each rule
  tested): underscores are legal only *between* digits — `1_`, `1__0`
  rejected, `_1` hits the `_` rule above — and are allowed between digits of
  hex and exponent parts too; hex prefix is `0x`/`0X` with digits
  case-insensitive; `0x` with no digits is a lex error. Float literals that
  round to ±Infinity under f64 (`1e999`) are lex errors with a hint pointing
  at `float.infinity` (§3.1: no Infinity literals). Dot and exponent
  backoff: a `.` is part of a Float only when immediately followed by a
  digit — `1.` lexes as Int then Dot, `1.foo` as Int, Dot, LowerIdent, `.5`
  as Dot then Int, `1..` as Int then DotDot (dot-family munch order
  `...` > `..` > `.`); `e`/`E` starts an exponent only when followed by an
  optional sign plus at least one digit (`1e` = Int `1` + ident `e`,
  `1e+` = Int, ident, Plus). The §3.1 ±(2^53−1) range check applies to ALL
  Int literal forms — hex included. Value accumulation is overflow-safe
  (`from_str_radix`-style parsing, never a bare `acc*10 + d` loop that wraps
  silently in release mode and could land back inside range); tested with
  over-length decimal and hex literals. Digit-run/identifier adjacency: a
  digit run immediately followed by an identifier character is a lex error
  (`0b101`, `0o777`, `123abc`, `0xFG`), with a pointed
  no-binary/octal-literals hint on `0b`/`0o`. EXCEPTION, a deliberate
  recorded asymmetry: the `e`/`E` exponent-backoff cases stay as ruled
  (`1e`, `1e+` are not errors) — and the exemption covers exactly an
  identifier run that IS that single `e`/`E`; a longer run starting with
  `e`/`E` (`1email`, `123eabc`, `1.5email`) is the adjacency error like any
  other. A leading integer digit run of two or more digits starting with `0`
  (`0755`, `01.5`) is a lex error with the no-octal hint — JS strict mode and
  TypeScript reject it precisely because users mean octal; `0`, `0.5`, `0e3`,
  `0x1F`, and leading zeros inside exponent digits (`1e05`) stay legal.
- **CRLF:** `\r` immediately before `\n` is consumed as part of the Newline
  token (Windows-edited files must lex identically); a lone `\r` falls to
  the unknown-character error. Inside template parts `\r\n` normalizes to
  `\n` (matching JS) — otherwise the `\r` lands in the runtime String and
  the same program produces different output depending on checkout line
  endings; a lone `\r` in a template part follows the lone-`\r` rule. A raw
  lone `\r` inside a plain `"…"` string (one that closes on the same line)
  is equally a lex error — a scan-until-quote loop would otherwise keep the
  stray CR verbatim as an invisible payload byte — with a hint that `\u{D}`
  is the way to spell a literal CR. A leading UTF-8 BOM is skipped. One test
  each.
- **Source files must be valid UTF-8:** non-UTF-8 bytes get a clean IO-style
  error (exit 2), never a panic — same category as an unreadable file.
  Tested via the CLI exit-code tests.
- **Source files are capped at 4 GiB (`u32::MAX` bytes):** span offsets are
  u32. The enforcing boundary is `SourceFile::new` (`diag.rs`), the one
  construction point every lex/render path goes through — its assert
  justifies every downstream `as u32` offset cast by construction, for ALL
  callers (CLI, tests, future parser drivers). The CLI additionally
  pre-checks file size before construction so an oversized file gets the
  friendly IO-error class (exit 2) instead of an assert, and never silently
  wrapped diagnostic positions.
- **Lexical diagnostic codes E0001–E0010.** §15 shows E0xxx codes for
  semantic errors only; PLAN.md names E0001 (unknown character). The lexer
  allocates: E0001 unknown character · E0002 unterminated string · E0003
  unknown/incomplete escape · E0004 malformed `\u{…}` · E0005 Int out of
  range · E0006 malformed numeric literal · E0007 Float overflows to
  Infinity · E0008 block comment · E0009 unterminated template · E0010 `_`
  misuse in identifiers. Semantic codes (E0311, E06xx, E07xx…) stay as the
  spec assigns them.
- **There is no `;` token** (no spec grammar or example uses one; newlines
  terminate constructs, §2.4): `;` falls to E0001 with the pointed hint
  "Ono has no semicolons". Likewise `&` alone (only `&&` exists, §4.3) and
  the stray block-comment opener `/*` (§2.1: no block comments) get pointed
  hints. Single quotes — the most common TypeScript string habit — get the
  same treatment with a recovery rule: on `'`, if a closing `'` appears later
  on the same line the whole quoted run is consumed and reported as ONE E0001
  error (otherwise just the `'` is consumed), either way with the hint
  "strings use double quotes (§2.3)" — never two bare errors with an
  identifier lexed in between. Block comments follow the same one-pointed-
  error recovery standard: on `/*`, if the nearest `*/` exists (even on a
  later line — the user meant the whole body as a comment) the comment is
  consumed through it and reported as ONE E0008 spanning it, so the body is
  never lexed as live code; with no `*/` anywhere, only the rest of the
  current line is consumed, so an unclosed `/*` never swallows the rest of
  the file and later errors still surface.
- **Renderer:** diagnostics render as the §15 block (error[CODE], source
  line, caret underline, help line) plus one `--> file:line:col` location
  line — §15 shows single-file examples; `ono check a.ono b.ono`
  needs the file named. Caret columns count characters (never bytes); tab
  prefixes are echoed as tabs; multi-line spans clamp to their start line.
  The echoed line is clamped to a 60-character window each side of the span
  (with `…` markers), and a span wider than that window is itself clamped —
  echoed as its first and last 60 characters around a `…` cut marker, with
  the caret run capped to the echoed width — so one rendered diagnostic is
  O(window), never O(line) or O(span). Diagnostic messages that interpolate
  a complete lexeme truncate it to a 40-character prefix plus `…` (the span
  remains the authoritative pointer to the full text). Control characters
  other than tab are echoed as U+FFFD one-for-one (caret columns stay
  correct; a raw ESC cannot inject terminal escapes through the echo —
  diagnostic *messages* likewise name control/invisible characters as
  `U+XXXX` instead of embedding them).
- **`ono check` renders at most 20 diagnostics per file** (spec-silent CLI
  decision), then one `... and K more errors` summary line; the true total
  always appears in the `{path}: N error(s)` line and drives the exit code.
  Rationale: a minified one-line file can carry tens of thousands of errors,
  and uncapped rendering makes `check` emit hundreds of megabytes of stderr.

## Grammar / AST (frozen in M1; parser lands in M2)

- **Parameter type annotations on DECLARED functions are required** — every
  spec example annotates them (§3.6's annotation exceptions concern lambda
  parameters). Return types and module-level `let` annotations are
  grammatically optional (`Option<TypeExpr>` in the AST): §7.2 infers
  return/error types and §3.6's formatter warning "annotate exported
  module-level functions" presupposes optionality.
- **Module-level `let` binds a single plain name; destructuring is
  block-level only.** The spec shows destructuring only in locals
  (§4.5/§9.2), and §11.1's "export marks … module-level let bindings"
  presupposes nameable bindings — what would one `export` mark when a
  destructure creates several? The `Let` decl carries a spanned name field,
  not a pattern, which keeps export semantics trivial and makes
  export-of-a-destructure unrepresentable (CLAUDE.md law 1). M2 delivered
  the negative parse test for `export let { a, b } = …` at module level
  (E0011; inline test + `corpus/err/export_let_destructure`).
- **Doc-text ownership rule (one source of truth, law 6):** the parser (M2)
  **moves** doc trivia onto the declaration it precedes; the trivia table
  never retains attached doc comments, so the declaration's `doc` field and
  the trivia table can never hold two disagreeing copies.
- **Neutral constructor-pattern node.** `Ctor(x)` in pattern position with a
  single bare lowercase subpattern is surface-ambiguous between a shape
  field pun (`Circle(radius)`) and a payload subpattern (`Some(p)`) — the
  distinction needs the constructor's declaration. The AST therefore has ONE
  `CtorPattern` node whose args are `Named { name, pattern }` or
  `Bare(pattern)`, classified by the M4 checker — mirroring `Arg::Bare` on
  the expression side (which PLAN.md already rules neutral for the identical
  ambiguity `Upper(x)`). Nullary constructors are the same node with empty
  args (`Free()` is not a legal surface form, so empty-args-with-parens
  cannot arise).
- **Record literal expressions take `field: value` and `...spread` only — no
  puns.** §5.1's punning is call-site syntax (bare identifier in *argument*
  position); no spec example puns inside a record literal, and admitting it
  would create two spellings of one node that the formatter must reconcile.
  If the spec later admits it, the pun becomes its own `RecordItem` variant
  (formatting must distinguish `{ x }` from `{ x: x }`), not a flag.
- **`else` takes a block or another `if`** (else-if chains read naturally
  and restrict nothing), represented as `ElseBranch::Block | If` so
  `else 5` is unrepresentable. The spec shows only `else { … }`; this is
  the smallest grammar containing it that JS/TS habits expect.
- **Extern signatures require a written return type** (`ExternFn.return_type`
  is not optional): an extern declaration is its author's trusted assertion
  (§12.2) and must be written in full — inference from a foreign body is
  impossible anyway.
- **Doc comments may attach to extern blocks and test blocks** (§2.1: doc
  attaches to the following declaration; both are declarations), but
  `export` lives only on Function/TypeAdt/TypeAbstract/Let (§11.1 enumerates
  exactly those).
- **Let-LHS irrefutability is a class-plus-check split.** `LetLhs` restricts
  the top-level pattern CLASS structurally (name, record pattern,
  constructor pattern — §4.5 admits the latter two "because they are
  irrefutable", ono-spec.md:593-595), but record/ctor patterns carry
  arbitrary subpatterns, so refutable forms like `let { x: 42 } = p` and
  `let User(name: None) = u` are representable. Recursive irrefutability of
  subpatterns is a CHECK, not a shape, owned by **M4** alongside the
  single-constructor check — M4 owes the negative tests for both examples.
  Related M2 parser invariant: `CtorKind::Shape` must never be constructed
  with an empty field list (§3.3 requires one or more named parameters;
  nullary constructors are `CtorKind::Nullary`), so no second representation
  of a nullary constructor ever exists.
- **Module-qualified Upper references (`module.Ctor`, `module.Type`) are
  unrepresentable by design.** Types and constructors cross module
  boundaries only via marked named imports (§11.1: types always imported
  with the `type` marker, constructors imported plain) plus the closed
  prelude — the spec never writes `module.Upper` anywhere. The AST encodes
  this structurally: a dotted-path segment after `.`/`?.` is always a
  `LowerName` (`Expr` field access, `QualifiedName`), and
  `TypeExprKind::Named` carries a bare `UpperName`, so `shapes.Circle(...)`
  and `http.HttpError` are parse errors, not name-resolution errors. M2
  delivered the negative parse tests (E0026, expression `.Upper`/`?.Upper`
  and type position alike) with the hint pointing at the
  `import { type T, Ctor } from "…"` form.
- **Extern foreign names must be Ono-lexable camelCase identifiers**
  (`ExternFn.foreign_name: LowerName`). The spec is silent on foreign-name
  casing, and real JS modules export PascalCase (`DateTime`) and snake_case
  (`parse_iso`) names. Ruling: oddly-named exports are bound through the
  same one-line JS re-export shim §12.2 itself prescribes for default
  exports (ono-spec.md:1155-1159) — re-export the value under a camelCase
  name from the shim module the extern block names. The simplest
  interpretation consistent with the spec's stated mechanism; the schema is
  not widened.
- **`test` is lexed as an unconditional keyword per §2.6**
  (ono-spec.md:198-199), which makes a module bound as `test`
  unaddressable: `import "std/test"` (ono-spec.md:1204, 1286) would bind
  the module name `test`, and every qualified call `test.assertEq(...)`
  would begin with a keyword token. Dormant under the existing scope cut
  (std/test and the test runner are out of scope), but recorded so a later
  milestone (M4 module binding, or a future `ono test`) does not
  rediscover it the hard way. Resolution deferred to the spec.

## Parsing (M2)

The parser is `src/parser/{mod,decl,expr,pat}.rs` — recursive descent with a
Pratt expression core over the §4.3 table, producing the frozen `src/ast.rs`
schema. Public surface: `ParseOutput { module, trivia, diagnostics }` and
`parse(file, lexed)`. Every spec-silent parse decision below is numbered
R-M2-N; the pre-derived rulings R-M2-1…20 were fixed in PLAN.md's M2 section
before implementation and are recorded here as implemented (refined in place
where noted); R-M2-21…32 arose during detailed planning.

### Rulings R-M2-1 … R-M2-20 (pre-derived)

- **R-M2-1 (module shape):** imports first; an `import` after the first
  non-import declaration is a parse error (E0012). Module level admits ONLY
  declarations; a bare expression at module level is E0013 naming what was
  found.
- **R-M2-2 (async tests):** §13.1's "if marked async" marker is a leading
  `async` before `test`, mirroring functions: `async test "n" { … }`.
- **R-M2-3 (type-decl RHS classification):** after `type Name<…> =`:
  leading `|` → ADT ctor list; `{`/`(`/`Nil` → abstract (record/function/Nil
  RHS); UpperIdent immediately followed by `(` → ADT (ctor syntax — no
  parenthesized-type form exists, R-M2-4); otherwise parse a type expr — if
  `|` follows and the parsed expr was a bare argument-less UpperIdent,
  reinterpret it as a nullary first constructor and continue the ADT list; a
  `|` after any other type expr is E0014 (`type X = List<Int> | Y`).
- **R-M2-4:** `(Int)` with no following `=>` is E0014 — parentheses in type
  position exist only as function-type parameter lists.
- **R-M2-5:** a lone bare UpperIdent RHS (`type Plan = Free`) is an
  ABSTRACT type, never a one-nullary-constructor ADT.
- **R-M2-6 (pipe stages, structural):** a `|>`/`|?>` stage passes iff its
  parsed shape is Var, a Field chain of any depth, CtorName, or a Call (any
  callee); anything else (`x |> 5`) is E0015 with §4.4's sentence. Semantic
  legality of ctor/deep-field stages stays M4's.
- **R-M2-7:** bare `return` is E0025; `return Nil` is the explicit spelling.
- **R-M2-8 (lambda vs group):** at `(`, scan raw tokens to the matching `)`
  (tracking `(`/`[`/`{` and template-hole nesting; the scan never touches
  parser state); `=>` after it → lambda, else group. `()` not before `=>` is
  E0011 ("empty parentheses are not an expression"). A `=>` reached after
  any complete expression — in ANY position — is E0020 with the hint
  "lambda parameters need parentheses: `(x) => ...`", implemented in the
  Pratt loop and replicated in exactly one other place, the post-`?` total
  classification (R-M2-16 — review round 2; never an enumerated position
  list); the only exemptions are grammar-expected `=>` (match-arm arrows,
  guard top level R-M2-29).
- **R-M2-9 (required blocks):** in block-REQUIRED positions (function/test
  bodies, if/else branches) a record-classified `{` — `{}`, `ident:` first,
  `...`/`..` first — is E0017 with per-position wording; the `{ Nil }` hint
  appears on if/else branches only. Parse-time interpretation of §2.5's
  note (shifts M4's type error left); revisit in M4 if the checker needs
  the record reading.
- **R-M2-10:** a block whose last item is a `let` (or an empty block) is
  E0018 "a block must end with an expression" (report-and-continue; the
  block still parses).
- **R-M2-11:** `if` requires a parenthesized condition (E0011 with hint
  otherwise); branches via required blocks; `else` takes a block or `if`.
- **R-M2-12 (template tags):** a tag folds only when a just-parsed `Var` or
  `Field { base: Var }` is span-ADJACENT to the template's first token.
  Non-adjacent tag shape on the same line → E0021 adjacency hint; deeper
  paths (`a.b.c`\`…\`) → E0021 depth error.
- **R-M2-13:** the pattern grammar has no unary minus: `-1` in pattern
  position is E0019 (match negatives with guards). Float literal patterns
  are likewise E0019 with §4.5's guards hint.
- **R-M2-14:** every comma-separated list (call args, params, ctor fields,
  generics, record fields/types, list literals/patterns, import items,
  match arms) accepts one optional trailing comma.
- **R-M2-15:** doc trivia MOVES onto the following declaration (module
  decls and extern members); an unattached doc run stays in the trivia
  table — not an error. Mechanics in R-M2-23; attachment is committed only
  when the declaration parses (error-path ownership: R-M2-39).
- **R-M2-16 (`?` continuation stop):** after an unparenthesized postfix `?`
  the ONLY extending token is another `?`; the classification of the next
  token is TOTAL: any binary/pipe operator, `(`, `.`, `?.`, or a
  span-adjacent template errors E0016 ("mid-expression propagation needs
  parens", hint `(e?) + 1`; for `(` the hint is `(e?)(x)` — never
  `Call(Propagate(e))`); `=>` is E0020 (stray arrow, R-M2-8) unless
  `in_guard` (review round 2 — the two rulings previously disagreed here
  and the code emitted a bare E0011); any OTHER token ends the expression
  normally, so `match f(x)? { … }` and `f(e?, x)` parse.
- **R-M2-17:** `panic`/`inspect` take exactly one parenthesized operand
  (zero/two/unparenthesized → E0025); `return`/`assert` take a bare full
  expression (see R-M2-25).
- **R-M2-18 (nesting depth):** ONE depth counter shared by
  expression/type/pattern/block recursion, limit 500; exceeding it emits
  E0024 and recovers — never a stack overflow. REFINEMENT recorded at
  implementation: 500 recursion levels exceed default thread stacks in
  debug builds (~410 paren levels overflow 8 MiB), so `src/main.rs` runs
  the whole CLI on a dedicated 64 MiB-stack thread (the rustc approach) and
  the test harnesses (corpus, props, deep unit tests) spawn equally sized
  threads — the depth limit must fire before any stack limit on every
  platform, in debug and release alike. The limit stays 500. This stack
  precondition is now documented on the public entry point itself —
  `parse()`'s doc comment tells library callers to run depth-limit-bound
  inputs on a dedicated large-stack thread as `src/main.rs` does.
- **R-M2-19:** `DocLine.text` is the raw source slice after the `///`
  prefix, NO trimming (a leading space stays), sliced from the SourceFile
  by the trivia span — M3 round-trips doc comments byte-for-byte.
- **R-M2-20 (Ge split):** when the type parser expects `>` closing a
  type-argument/generic-parameter list and sees `Ge` (`>=`), it splits:
  consumes the first byte as `Gt` and rewrites the token in place as `Eq`
  spanning the second byte. `let x: List<Int>= []` parses;
  expression-context `a >= b` is untouched.

### Rulings R-M2-21 … R-M2-32

- **R-M2-21 (phase gate):** the parser runs only on lex-clean files — the
  CLI and the corpus pipeline gate on empty lex diagnostics; `parse()`
  asserts the precondition AND asserts stream identity (first token's span
  FileId == file.id). The identity assert is best-effort, not a type-level
  guarantee (LexOutput fields are pub; FileId is a plain u32 wrapper): it
  catches the realistic whole-output swap at proportionate cost; true
  unrepresentability would need parse() to lex internally or an unforgeable
  witness — deliberately not done, because the CLI needs the lex
  diagnostics before deciding to parse.
- **R-M2-22 (no error AST node):** the frozen schema has no error node; a
  failed construct records its diagnostic and is DROPPED (module-level: the
  decl; block-level: the item). Safe because EVERY consumer of a Module
  with nonempty parse diagnostics is barred: M3 `ono fmt` reports and exits
  1, NEVER rewrites (reprinting a Module from which failed declarations
  were dropped would silently delete user code — law 4); M4 check keeps the
  same gate.
- **R-M2-23 (doc-run adjacency, mechanical form):** attachment is judged by
  consecutive source line numbers ending exactly one line above the
  declaration's first token (export/async included), AND every DocComment
  in the run must be the first content of its line — mechanically: no token
  other than Newline or Eof begins on the trivia entry's line (the Newline
  token starts at the terminating `\n` itself, and an unterminated final
  line owns Eof — without the exemption nothing would ever attach). Blank
  lines AND interleaved `//` comments break attachment; a trailing doc
  after code (`let a = 1 /// note` above `let b = 2`) attaches to NOTHING
  and stays in the trivia table.
- **R-M2-24 (parse E-code allocation, as implemented):**
  E0011 unexpected token (generic expected/found; covers `else 5`, bare
  `()`, `_` in expressions, keyword binders, zero-arm match R-M2-31,
  missing extern return type, missing param annotation, newline-separator
  violations) · E0012 import after a declaration · E0013 bare expression at
  module level · E0014 malformed type declaration · E0015 invalid pipeline
  stage · E0016 `?` continued mid-expression · E0017 record literal where a
  block is required · E0018 block must end with an expression · E0019
  invalid pattern · E0020 malformed lambda (stray `=>`) · E0021 template
  tag error (adjacency/depth) · E0022 `export` illegal on this declaration
  (extern/test; report-and-continue — the declaration still parses) ·
  E0023 malformed import (lowercase named item → "functions are called
  qualified" hint; non-lowercase alias) · E0024 nesting too deep (limit
  500) · E0025 keyword-form operand error (panic/inspect arity+parens, bare
  return) · E0026 module-qualified Upper reference (`mod.Ctor`, `mod.Type`,
  `x?.Ctor` — hint: `import { type T, Ctor } from "…"`) · E0027 wrong
  spread form for context (`f(...u)`→`..u`; `{ ..p }`→`...p`; `[...xs]`
  lists have no spread).
- **R-M2-25:** `return` and `assert` parse a full lowest-precedence
  operand: `return a + b` ≡ `return (a + b)`; `x ?? return Err(e)` groups
  as `x ?? (return Err(e))`.
- **R-M2-26:** `<` after an expression is always the comparison operator —
  no turbofish, no expression-position type application. Corollary:
  `a < b < c` parses left-associated; M4's typing rejects it.
- **R-M2-27:** no Rust-style scrutinee restriction: a `{` after `match`
  follows the general §2.5 record-vs-block rule; `match { a: 1 } { … }` is
  grammatically legal.
- **R-M2-28:** `async` marks only `function` and `test` declarations; no
  async lambdas — `async` in expression position is E0011.
- **R-M2-29 (guard `=>` termination):** at the top level of a match-guard
  expression `=>` always terminates the guard: the R-M2-8 lambda scan and
  the E0020 stray-`=>` check are both disabled there. "Top level" is
  operational — NOT inside any delimiter/template hole opened within the
  guard itself — carried by parser state `in_guard`: set around the guard
  parse, saved/cleared/restored by every mode push, and therefore SURVIVING
  operator recursion (`Pro(n) if isBig(n) && (n > 10) => big()` parses as a
  guarded arm: the `&&`'s right operand starts at `(` with `in_guard` still
  true, so the scan must not classify a lambda even though the arm's `=>`
  follows the `)`).
- **R-M2-30 (newline contract extensions):** the named-import `{…}` is a
  Newline-Skip context, and the ambient/base mode at module level is Keep —
  both folded into the normative newline-contract statement above.
- **R-M2-31:** `match x { }` (zero arms) is a parse error (E0011) — nothing
  to be exhaustive over, no value to produce; shifted left from semantics.
- **R-M2-32 (DotDot in the record classifier):** folded into the normative
  newline-contract/classifier statement above — `is_record_open`'s set is
  `ident:` | `...` | `..` | `}`. Classification never crosses a Newline
  except immediately after the `{` (before the FIRST token): `:` is not a
  §2.4 continuation token, so `{ x ⏎ : 1 }` is a block whose `: 1` line is
  a parse error, never a record (review round 1).

### Rulings R-M2-33 … R-M2-35 (code-review round 1)

- **R-M2-33 (empty generic lists rejected):** `<>` is a parse error (E0011,
  "type-argument/generic parameter lists cannot be empty") in BOTH list
  positions — `type Box<> = Int`, `function f<>()`, `let x: List<>`.
  §3.6 never sanctions `<>`, and accepting it would produce `args: []` —
  AST-indistinguishable from writing no generics at all, an erased surface
  distinction M4 could never recover (law 1).
- **R-M2-34 (empty named-import list accepted):** `import {} from "x"`
  parses clean as `ImportKind::Named(vec![])`. Spec-silent; simplest
  conforming interpretation. Nothing is erased — the empty Named form
  remains distinct from `ImportKind::Plain` in the AST, so a later
  milestone can lint or reject it without a parser change.
- **R-M2-35 (E0631 deferred to M4):** `type UserId = UserId(Int)` — a
  single-constructor type whose only constructor has an unnamed payload
  (ono-spec.md:309-317, E0631) — parses CLEAN in M2. Whether the payload
  is "unnamed" and the type single-constructor is declaration-shape
  semantics, not surface syntax; **M4 owns E0631 and owes its negative
  test**, matching the sibling deferrals (Let-LHS recursive
  irrefutability, `Arg::Bare` classification).
- **Empty record TYPE is `Record(vec![])`:** `type X = {}` parses as an
  empty record type (spec-silent; simplest conforming — mirrors the empty
  record LITERAL `{}` on the expression side). Previously recorded only as
  a code comment in `src/parser/decl.rs`.

### Rulings R-M2-36 … R-M2-48 (code-review round 2)

- **R-M2-36 (recovery across unmatched opens):** module-level recovery
  (`sync_decl`) treats a line-start declaration keyword at delimiter depth
  **at or above** the entry depth as a sync point (above entry = an
  unmatched `(`/`[`/`{`/template head swallowed the intervening text; the
  user almost certainly started a new declaration). Additionally, when the
  error token ITSELF is a line-start decl keyword at depth STRICTLY above
  entry, recovery leaves it unconsumed for the module loop. Safety: the
  module loop recaptures the entry depth every iteration, so a re-error at
  the same token disables the strict-`>` exception and the forced initial
  consume guarantees progress — no infinite loop. Extends R-M2-22: without
  this, one unmatched open ate the rest of the module and every later
  diagnostic with it (silent multi-error loss).
- **R-M2-37 (block-open and hole-terminator mode boundaries):** folded
  into the normative newline-contract statement above — a block's `{` is
  consumed in the ambient mode; a template hole's terminator is matched
  inside the hole's Skip scope. Pinned by ok fixtures
  `parse_block_after_skipped_newline.ono` / `parse_template_multiline_hole.ono`.
- **R-M2-38 (paren-erased name spans):** the AST has no paren node
  (R-M2-8), so `(name)` yields `ExprKind::Var` whose NODE span includes the
  parentheses — the one exception to the bare-`String`-leaf convention
  documented atop `src/ast.rs` ("the node's span IS the name's span").
  The group span is also recorded in the parser's `paren_group_spans`.
  M4 name diagnostics must read node spans as group-inclusive and derive a
  name-precise span when needed (the identifier is unambiguous within the
  group).
- **R-M2-39 (doc attachment commits on success):** `take_doc_run`
  tombstones attached trivia; the tombstones are unwound when the
  declaration (or extern member) fails to parse, so the run stays in
  `ParseOutput.trivia` and R-M2-15's "an unattached doc run stays in the
  trivia table" holds on error paths too — a failed decl never destroys
  doc text (law 4). The doc cursor is NOT rewound: the failed decl was the
  run's only adjacent attachment candidate, so remaining unattached is the
  correct final state.
- **R-M2-40 (line-initial `-` is negation):** a line beginning with `-`
  parses as unary negation when NO complete expression precedes it
  (`let b =` NEWLINE `- 5`). §2.4's prose "a line can never begin with
  unary negation" describes only the after-expression case, where the
  mechanical join rule makes `-` a binary continuation.
- **R-M2-41 (Skip-context `else` on its own line):** inside Skip contexts
  (e.g. match-arm bodies) `if (c) { … }` NEWLINE `else { … }` parses —
  the newline is skipped before `else` is seen — although the same text
  inside a block is E0011 (`else_own_line.ono`). Acknowledged consequence
  of the newline contract, same class as R-M2-32's E0017-vs-E0027 note.
- **R-M2-42 (`..` constructor spread is parse-neutral):** `..expr` spread
  arguments parse for ANY callee (upper or lower) and ANY argument count;
  whether the callee is a constructor and the spread well-formed is M4
  classification (same deferral class as `Arg::Bare`).
- **R-M2-43 (constructor patterns are parse-neutral):** pattern
  combinations no declaration can satisfy (e.g. `C(1, 2)` positional
  multi-payload) parse; rejection is M4's, extending the neutral
  CtorPattern stance (R-M2-35 class).
- **R-M2-44 (headless rest list pattern):** `[...rest]` is accepted
  although §4.5's examples list only exact and head-rest forms — simplest
  conforming reading (`[h, ...t]` minus required heads). Pinned by ok
  fixture `parse_list_rest_headless.ono`.
- **R-M2-45 (`_` is not a lambda parameter):** `(_) => 1` is E0011
  ("expected a lowercase name as a lambda parameter") — lambda parameters
  are binders, and the pattern grammar's wildcard has no binding to offer.
- **R-M2-46 (empty extern block accepted):** `extern "m" { }` parses with
  zero members (same class as R-M2-34's empty named-import list: nothing
  is erased; a later milestone can lint or reject without parser change).
- **R-M2-47 (no doc attachment on imports):** doc comments above `import`
  never attach (imports carry no doc field in the frozen AST); the run
  stays in the trivia table per R-M2-15.
- **R-M2-48 (extern member error granularity):** the first error inside an
  extern block aborts the WHOLE block (no per-member recovery) — the
  members are one foreign-interface unit and partial extern surfaces would
  mislead M4. Previously recorded only as a code comment in
  `src/parser/decl.rs`; member doc runs taken before the abort are
  restored per R-M2-39.

### Rulings R-M2-49 … R-M2-51 (code-review round 3)

- **R-M2-49 (extern members are monomorphic):** an extern block member
  signature declares NO type parameters — `function id<T>(x: T): T` inside
  `extern "m" { … }` is a parse error — E0011 (the extern-member
  signature-error family, R-M2-24) with message "extern functions cannot
  declare type parameters" and help "declare the foreign value at a
  concrete type or `Dynamic` (§12.2)". §3.6 puts type parameters on
  `function` declarations and §12.2 never excludes them, but every §12.2
  example is monomorphic and `Dynamic` is §12.2's stated escape hatch for
  untypable foreign surfaces — the simplest conforming reading. This
  narrowing is also load-bearing for the frozen AST: `ExternFn` has no
  generics field, so accepting `<…>` here could not be represented without
  a schema amendment; if M4 ever needs generic externs it must amend the
  AST schema and this ruling together.
- **R-M2-50 (empty record pattern accepted):** `{}` in pattern position
  parses as a record pattern with zero fields (match arms and let-LHS
  alike). Same nothing-to-forbid class as R-M2-34 (empty named-import
  list) and R-M2-46 (empty extern block): the grammar's field list is a
  possibly-empty comma list, it matches any record, and rejecting it would
  need a bespoke rule the spec never states. Usefulness is a lint/M4
  concern, not a parse error.
- **R-M2-51 (expression-position nullary-constructor calls parse):**
  `Upper()` in expression position parses clean as
  `Call { callee: CtorName, args: [] }`. The parser is shape-only here,
  mirroring R-M2-42/43's division of labor: the form is representable in
  the frozen AST, and whether a nullary constructor may be applied with
  `()` is a semantic question M4 answers against the type's declaration.
  No parse-time arity or apply-ability judgment.

- Implementation notes, no ruling needed: the nesting limit is one
  constant (`MAX_NESTING_DEPTH`, parser-private) feeding both depth checks
  and both hints; the post-`?` E0016 operator set is DERIVED from the
  Pratt `infix_info` table (plus `.`/`?.`), never enumerated twice; the
  iterative Pratt loop counts every left-nesting link (postfix AND
  binary/pipe) against the R-M2-18 limit so pathological operator chains
  are E0024, never a stack overflow (R-M2-18's "fire before any stack
  limit" now holds for Drop recursion too).

### Corpus fixture convention (M2)

Spec-derived snippet fixtures live in `tests/fixtures/*.ono` and each must
lex AND parse with zero diagnostics (`tests/parser.rs::fixtures_parse_clean`).
Extraction rule: copy the fence INTERIOR verbatim, never a ``` fence line,
never prose, never across fences. Declaration-shaped snippets are
module-level verbatim files; snippets containing bare expression statements
cannot be (R-M2-1 makes a module-level bare expression E0013), so they are
embedded UNCHANGED inside a `function wrapper(): Nil { … }` body. The §2.4
`let x = f` NEWLINE `(y)` example ("likely an error you want") is covered
only by the two-block-items AST assertion and the module-level E0013
negative — never by a parse-clean fixture. `tests/corpus/ok|err` extends the
M1 corpus convention to the gated lex→parse pipeline: ok = zero diagnostics
end-to-end; err = at least one, rendered output snapshot-tested (insta), one
file per named negative, snapshots reviewed by hand before acceptance.

## Dependencies

- **Zero external crates** for the compiler core; hand-rolled CLI arg
  parsing. Any future crate must be justified here first.
- **Dev-dependencies are exempt from the zero-crate ruling** (they never
  ship in the `ono` binary and don't affect the core's build): `insta`
  (snapshot testing — the corpus harness under `tests/corpus/` snapshots
  rendered diagnostics; review with `cargo insta review`) and `proptest`
  (property tests in `tests/props.rs` pin the lexer's never-panic /
  span-boundary invariants and the renderer's O(window) + sanitization
  guarantees). Adopted ahead of M2 so parser/checker/codegen milestones
  add coverage by dropping files into the corpus rather than writing
  bespoke assertions. Corpus convention: `tests/corpus/ok/*.ono` must
  produce zero diagnostics; `tests/corpus/err/*.ono` must produce at
  least one, with the rendered output snapshot-tested.
