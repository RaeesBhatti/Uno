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
  generic `<…>` argument lists, and inside a template hole (`${…}`) at hole
  depth — but NOT inside blocks (where newlines terminate statements,
  including blocks nested within a hole). The record-pattern, record-type,
  and generics contexts are comma-separated lists exactly like every other
  skip context (consistent with the uniform trailing-comma ruling); without
  them a multi-line record pattern in a block-level `let`, a multi-line
  `type Token = { … }` declaration, or a wrapped generic argument list
  would die on a surviving interior Newline. Generics are ruled skip
  explicitly rather than left to accident. The record-vs-block `{` distinction is parser-only
  per §2.5, so this cannot be lexer bracket-depth suppression — and the
  parser's record-vs-block classification of `{` per §2.5 examines the first
  NON-Newline token after the `{` (equivalently, the parser's Newline-skip
  applies to the classification lookahead as well). Rationale: in the spec's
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
  recognized by the parser inside import forms only.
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
  export-of-a-destructure unrepresentable (CLAUDE.md law 1). **M2 owes a
  negative parse test for `export let { a, b } = …` at module level.**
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
  and `http.HttpError` are parse errors, not name-resolution errors. **M2
  owes the negative parse test** with a hint pointing at the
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
