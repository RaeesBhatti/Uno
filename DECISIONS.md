# DECISIONS

Where the spec (`ono-spec.md`, draft 0.8) is silent,
the simplest conforming interpretation is chosen and recorded here — never
invented silently (ground rules; CLAUDE.md law 4). Entries are normative for
this implementation; later milestones refine entries in place rather than
duplicating them (law 6).

## Scope cuts (iteration budget)

- **No `ono test` runner, `ono doc`, package manager, source maps,
  `.d.ts` emission, `--check-externs`.** Spec §12.5/§14/§15 mention them; the
  deliverable definition is `check`/`fmt`/`build` plus a thin `ono lsp`
  language-server subset for editor support — remaining items cut consciously,
  not silently.
- **`ono lsp` is delivered** (stdio Language Server Protocol 3.17 subset):
  initialize/shutdown, textDocument sync (full), publishDiagnostics from
  `check`, formatting via `fmt`, compiler-backed hover/definition, document
  symbols, scoped/type-aware completion, labeled signature help,
  references/rename, quick fixes, and semantic tokens. Open `file:` modules
  form a versioned workspace and dependent diagnostics are republished.
- **`test` blocks are parsed and type-checked (M5) but never run** (no test
  runner); stripped from builds per §13.1.
- **`web:*` is the browser host surface**, not a compatibility layer for a
  server-side JavaScript target.

## Exactly two targets (R-TARGETS-2)

- Ono has exactly two build targets: **`posix`** (default) and **`web`**.
- `posix` emits LLVM IR and a linked executable. Its host modules use
  `posix:*`; importing `web:*` is rejected before artifact creation.
- `web` emits browser-compatible ESM. Its host modules use `web:*`; importing
  `posix:*` is rejected before artifact creation.
- `ono:*` and `file:*` are available to both targets when their implementations
  are portable.
- The former `js` target, `nodejs:*` import scheme, Node stdlib, Node runtime
  shims, and Node server examples are removed. A JavaScript engine may still be
  used as a test harness for browser-neutral ESM; it is not an Ono target.
- Web builds copy only `ono_runtime.mjs` and `runtime/std/ono`; target-specific
  modules and their extern shims are copied from the checked web module graph.
  POSIX shims can therefore never leak into a web artifact.
- A portable module may provide an optimized web host implementation as
  `runtime/std/ono/<name>.web.mjs`. POSIX compiles the unqualified Ono source;
  web imports select the qualified artifact. This keeps host optimizations such
  as `Dict` change metadata without making them part of the native runtime ABI.

## Selfhost LLVM is the compiler (R-SELFHOST-1)

- **The Ono compiler is selfhosted** under `src/`: `emit_llvm` emits the
  complete native runtime and program IR, while clang validates generated host
  adapters and links the result. There is no Rust host or handwritten C
  runtime.
- **Seed binary**: `bin/ono` is the bootstrap root. Rebuild with
  `./tools/bootstrap.ono`. Absolute zero-binary bootstrap from source alone is
  impossible.
- **Fixed-point**: bootstrap builds two temporary stages and compares their IR
  and binaries. If they differ, it builds a third and requires stage2≡stage3.
  `ONO_TARGET_TRIPLE` is pinned (default `arm64-apple-macosx14.0.0`). Successful
  stages are removed; failed `/tmp` stages are retained for diagnosis.
- **Gating / bootstrap tooling** is shebang Ono under `tools/` (e.g.
  `./tools/validate.ono`), not bash and not a second prebuilt CLI. Check-parity
  uses MANIFEST expect (optional second oracle if another `ono` is on PATH).
  LLVM golden exits are host-free.
- **`ONO_TARGET_TRIPLE`** sets both IR `target triple` and clang `-target`
  (`pipeline.clangLinkArgs`). Cross-target tests assert linked binary arch via
  `file(1)`.
- **Closures**: ARC-managed closure objects use the generated env-first calling
  convention and retain their captured environment. Arity ≤ 3.
- **`dict.from`** and dictionary literals are ordinary `Dict(entries)` records;
  duplicate rejection and dictionary operations live in Ono.
- **Editor packaging** (`zed-extension/`) may still use Rust/WASM for the
  Zed host glue only — not the Ono language compiler. Binary discovery prefers
  `bin/ono` / `~/.local/bin/ono` (selfhost seed), not `target/{release,debug}/ono`.
  LSP is the selfhost stdio server (`ono lsp`) and advertises diagnostics,
  formatting, hover/definition/symbols, completion/signature help,
  references/rename, highlights, semantic tokens, and quick fixes.
- **Runtime memory**: generated ARC owns native managed values. Allocations and
  adopted host storage reserve their exact live bytes against the configured
  hard limit, and release that reservation with the final owner. There is no
  tracing collector or native root-registration ABI. Fixed-point and gate
  processes remain bounded with `timeout(1)` as independent non-progress
  protection.
- **LSP wire boundary**: JSON-RPC is structurally parsed once by the ordinary
  Ono JSON parser over bounded native text/decimal leaves. Document
  text/version/analysis is one
  immutable snapshot; analysis is cached per version. The parity gate includes
  a 128 KiB open under a 512 MiB heap ceiling.
- **Atomic promotion**: compiler/install copies use a same-directory temporary
  followed by `rename(2)` semantics (`mv`). Never truncate `bin/ono` or an
  installed Ono executable in place while an editor may have it mapped as an
  LSP; macOS can otherwise kill launches during Mach-O signature validation.

## POSIX target (R-POSIX-1 / R-POSIX-LLVM)

- **`ono build --target posix`** (selfhost default) emits **LLVM IR** (`.ll`)
  containing the program and complete runtime, emits exact C adapters only for
  declared host APIs, and links those two generated files with **clang** plus
  named system libraries. No handwritten C runtime and no `rustc` exist on the
  compiler or user-program path.
- Env: `ONO_CLANG_BIN` (default `clang`) and `ONO_TARGET_TRIPLE` (IR + clang
  `-target`).
- Dirty gate unchanged: no write on diagnostics.
- **Import policy:** POSIX builds allow only `ono:`, `posix:`, and
  `file:`. `web:` is refused before emission. Scheme parsing accepts `posix:` for all commands
  so `check`/`lsp` can resolve `lib/std/posix/*.ono`.
- **`posix:` surface (minimal host API):**
  - `posix:io` — `print` / `eprint` / `write` / `ewrite` → `Printed` | `Written`
  - `posix:fs` — `readText` / `writeText` / `readBytes` / `writeBytes` / `exists`
    → `Result<…, IoError>` or `Option<Written>`
  - `posix:env` — `args(unused: Int)` / `get(name: String)`
  - `posix:process` — `exit(code: Int): Never`
  Nullary functions remain illegal; `args` takes a dummy `unused: Int` (same
  pattern as `ono:date` clocks).
- **Representation:** one tagged C `OnoVal`; ADTs/lists/records mirror the JS
  host enough that pure `ono:` modules share semantics. Operators
  and common protocol methods call runtime shims even when the std package is
  not on the module graph (so `Int` arithmetic works without `import "ono:int"`).
  `?` uses `with_prop` + a thread-local Err stash (no C longjmp).
- **Async:** `async`/`await` erase to sync on POSIX (no event loop). Prefer
  sync `main` returning `T` | `Result<T, E>`.
- **Out of scope for this cut:** Windows, LTO packaging, source
  maps, linking arbitrary system libraries beyond libc.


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
  own §17 program (ono-spec.md) `schema.shape({` is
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
- **M1 CLI honesty (historical):** until M3/M6 shipped, `fmt` and `build` printed
  "not implemented until M3/M6"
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
  as non-finite (R-FLOAT-FINITE: no Infinity/NaN as `Float`). Dot and exponent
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
  fallible construction point every lex/render path goes through. Its
  byte-limit check and fallibly reserved line index justify every downstream
  span-offset cast for all callers; the CLI additionally pre-checks file size
  so an oversized file gets the pointed IO-error class (exit 2). `SourceFile`
  keeps id, name, text, and the text-derived line index private and exposes
  read-only accessors, so callers cannot make the index incoherent with the
  text. One-based diagnostic line/column values are `NonZeroU64`: an accepted
  source can place EOF at one-based column `2^32` or, when newline-dense, on
  one-based line `2^32`, and neither coordinate may wrap, become zero, or
  panic.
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
- **Target implementations extend `extern`; they do not create a parallel FFI.**
  `extern "./shim.mjs" for web implements { foreign as fallback }` selects a
  foreign named export in place of an existing same-module Ono function only
  for web emission. The fallback owns the one signature and remains the native
  implementation. The AST has a web-specific declaration variant rather than
  a free-form target string; unsupported targets are therefore unrepresentable.
  Empty blocks, missing function fallbacks, and duplicate implementations are
  E0503. Selection is compile-time and missing shims fail the selected build.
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
  (zero/two/unparenthesized → E0025); `return` takes a bare full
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
  asserts the clean-stream precondition. M2's first-token
  `FileId == file.id()` check is only a best-effort implementation baseline:
  same-id/name sources with observationally equal public lexer/parser products
  can still be exchanged. Before M3 accepts parser output, `lex` must become
  the only constructor of a private, collision-free exact-source provenance
  witness containing the `FileId`, name, and source bytes. `parse` verifies
  that lexer-created witness against its supplied `SourceFile` before parsing
  and transfers the verified witness into `ParseOutput`; it must never stamp a
  fresh origin from the supplied file. This preserves the CLI's need to inspect
  lex diagnostics before parsing while making the same-id space-versus-tab
  laundering call unable to produce a `ParseOutput` claiming the wrong source.
  An ordinarily matched `lex(file)` → `parse(file, lexed)` remains valid.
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
- **R-M2-25:** `return` parses a full lowest-precedence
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
- **R-M2-45 (`_` is not a definition-site binder):** `(_) => 1`,
  `function f(_: Int)`, and `extern` parameter `_` are E0011 ("expected a
  lowercase name …") — definition sites require real lowercase names.
  Pattern `_` / `let _ = e` remain the only ignore forms (use sites; see
  R-RELEVANT).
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

- **R-M2-49 (superseded by R-STD-ONO):** extern members **may** declare type
  parameters (`function map<T, U>(…)`). Polymorphic host kernels are required
  for portable `ono:*` packages implemented as `.ono` + thin shims. Runtime JS
  erases parameters; the checker treats them like polymorphic Ono functions.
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

## Formatting

- **R-M3-1 (resolved label-order sequencing):** `ono-spec.md` §6.4 remains
  normative: labeled arguments of declared calls ultimately print in
  declaration order. Parser output cannot determine declaration identity,
  imported signatures, or function-valued calls, and §4.2 forbids blind
  reordering because effects run in written order. M3 therefore preserves
  written argument order while completing every syntax-directed formatter
  law. M4, at the single name-resolution boundary, supplies a total call
  protocol for each call and completes declaration-order normalization. An
  unresolved or ambiguous call is an M4 diagnostic, never a formatter guess.
  The M3 round-trip invariant is exact modulo spans; after M4, the only
  additional permitted difference is the verified permutation of a resolved
  declared call's labeled arguments.
- **R-M3-2 (conservative reorder warning):** purity is not tracked (§5.3), so
  the resolved formatter uses a syntactic `ProvenInert` classification rather
  than claiming semantic purity. Literals, names, constructor references, and
  lambdas are inert; a composite is inert only when evaluating it cannot
  invoke user/foreign code or perform control flow and all evaluated children
  are inert. Calls, `await`, postfix `?`, and any unclassified form are
  conservatively effectful. Reordering warns when it reverses the relative
  order of any argument pair and either expression is not proven inert. The
  warning names the moved labels and call span, is rendered on stderr, and
  does not change the formatter's exit status. This satisfies §5.1 without a
  second purity system or a silent false-negative fallback.
- **R-M3-3 (canonical formatter EOF):** §6.4 and §15 require one canonical
  spelling, while lexer comment/doc spans exclude their terminating newline and
  a newline after a content-bearing line is not `BlankLine` trivia. Canonical
  EOF therefore depends on emitted content, not the final trivia span: a truly
  empty file with no trivia stays zero bytes, and a blank-only file becomes
  exactly `"\n"`. Every nonempty syntax/comment/doc output has an LF
  terminator. With no preserved trailing `BlankLine` it ends in exactly one LF
  byte. With one preserved trailing blank occurrence it ends in exactly two LF
  bytes: the first terminates the content line, and the second represents the
  blank occurrence while also terminating the file. It never gains a third LF.
  Thus `"// c"` and `"// c\n"` both become `"// c\n"`; unattached `"/// c"`
  and `"/// c\n"` both become `"/// c\n"`; `"let x = 1\n\n"` remains
  byte-identical; and `"let x = 1\n\n\n"` becomes `"let x = 1\n\n"`. The two
  declaration outputs reparse with one trailing blank at the same file-edge
  anchors, are byte-idempotent, and never gain another LF.
- **R-M3-4 (multiply linked formatter inputs):** `ono fmt`, including
  `--check`, accepts a regular file only when its platform link count is exactly
  one. A count greater than one is an exit-2 refusal with the exact stderr
  record
  `error: cannot format {escaped_path}: file has {N} hard links; refusing to break shared file identity`;
  neither that path nor any sibling hard link is changed, and no formatted/
  needs-formatting record is emitted. A platform that cannot provide the
  required link count also refuses explicitly rather than assuming one.
  The sibling-temp rename required for per-file atomic replacement would give
  the formatted path a new file identity while every other hard link retained
  the old bytes; in-place mutation would preserve the links but abandon the
  atomic replacement contract. Rejecting the unrepresentable combination is
  the simplest non-lossy policy. The final no-follow pre-rename recheck verifies
  the link count is still one, in addition to kind, stable file identity, and
  exact original bytes, so a hard link created after load is `SourceChanged`.
- **R-M3-5 (side-aware trivia around punctuation/operators):** a preserved
  trivia entry never moves a punctuation or operator token across itself.
  Trivia on a token's left retains that token on the following side (the
  separated-colon/comma/closer layouts); trivia on a token's right retains the
  token with its left operand/label and places the required right operand at
  one continuation indentation beyond the containing element. An EOL comment
  on the right follows the token after one generated space; an own-line
  comment and the right operand each use that continuation indentation. The
  rule applies uniformly at every parser-legal punctuation/operator boundary
  and may introduce a newline only in the active Skip mode or where §2.4
  continuation makes it legal. In particular, argument and record-field
  colon-to-value conflicts have these exact canonical forms:

  ```ono
  let callEol = f(
    name: // keep
      1,
  )
  let callOwn = f(
    name:
      // keep
      1,
  )
  let recordEol = {
    name: // keep
      1,
  }
  let recordOwn = {
    name:
      // keep
      1,
  }
  ```

  In all four cases the trivia remains anchored between the colon and value,
  the colon/value syntax roles are unchanged, no expression group is
  introduced, and the output must reparse to the same span-erased AST and
  complete trivia representation and be byte-idempotent.

### M3 T0 style, CLI, and resource rulings

These accept the M3-plan §1.2–§1.5 defaults as normative. They are the
product-visible choices that production formatter code may depend on.

- **R-M3-6 (line budget and physical lines):** the width budget is **100
  Unicode scalar values** per physical line, including indentation and
  excluding an unrewritable preserved EOL comment. Two-space indentation.
  A raw LF or CRLF inside a template/string carrier terminates the physical
  line and resets measurement to column zero; the terminator has no scalar
  width and remains byte-exact. Measure every physical segment
  independently. A carrier hard break alone does **not** force an enclosing
  pipeline, comma list, or otherwise-flat one-item block to `Broken`. The
  parse-clean source `let x = ` + backtick + 70 `a` + LF + ``b` |> f`` has
  widths 79 and 7 and must not gain a break before `|>`; its CRLF counterpart
  keeps the same layout and retains CRLF inside the carrier.

- **R-M3-7 (canonical spacing and tokens):**
  - label/field/annotation: `name: value`
  - binary, pipe, `=`, `=>`: one space on each side
  - `await`, `return`, `as`: one following space (`await task`, never
    `awaittask`)
  - `!`, unary `-`, `.`, `?.`, postfix `?`, spreads/rest: tight
  - calls/lists/templates: tight delimiters; `${expr}` for holes
  - nonempty record/type/pattern/named-import braces: padded when flat
    (`{ x: 1 }`); empty: `{}`
  - flat comma lists: exactly `, `; no trailing comma
  - broken comma lists: one element per line at +2 indent; trailing comma;
    own-line closer
  - docs: `///` plus owned `DocLine.text` byte-for-byte
  - nested propagation: `(g()?)?` (recursive), never `??` collision
  - Ge-split (R-M2-20): always space in `List<Int> =` so `>=` is never
    recreated

- **R-M3-8 (lists, vertical forms, closer-owned suffixes):** the flat/broken
  comma-list rule applies uniformly to call arguments, list and record
  elements, named imports, generic parameters/arguments, declared/lambda/
  extern parameters, constructor fields, function-type parameters, record-type
  fields, constructor/record/list patterns, and match arms. Forced vertical
  owners:
  - matches are vertical (one arm per line in braces) **unless** they fit as
    single-line bar form `match s | arm | arm` (R-MATCH-BARS); braced sources
    that fit rewrite to bars, and over-budget bars rewrite to braces
  - multi-constructor ADTs are vertical with leading `|`
  - a fitting single constructor is inline; a single nullary constructor
    retains its disambiguating bar (`type X = | X`)
  - nonempty extern blocks are vertical; empty are `extern "m" {}`
  - one-item comment-free blocks may be flat when the complete owner fits;
    otherwise one item per line
  - `if` follows block fit; canonical adjacency is `} else {` /
    `} else if (...) {`, except when trivia between `}` and `else` forces
    own-line `else` under an active Skip context
  - binary/coalesce/field chains do not break for width alone (trivia may
    force a legal break)
  A closer owns any syntactic suffix that cannot start a new Keep-mode line:
  `} from "x"`, `>(`, `):`, `) {`, `): Return {`, `> =`, `)?`, and
  `test "name" {`. Width never overrides Keep adjacency; an unbreakable line
  may exceed 80.

- **R-M3-9 (trivia anchors, blanks, parentheses):** compare each
  **comment/doc** by a stable `SyntaxAnchor` (AST path + token role +
  erased-group occurrence), not by byte offsets. **Blank lines are
  layout-owned** for validation: the early-exit blank rule may insert blanks
  that were not in the source (comment/doc order and payloads still match).
  An optional trailing comma is
  the normalization-transparent spelling of a logical `ListElementTerminator`
  anchor: when a list is canonically broken, both absent and present input
  commas map to the same terminator before following trivia. Preserve exact
  comment/doc payload bytes (including payload trailing spaces). Generate
  exactly one space before an EOL `//`; generate no other trailing whitespace.
  Cap each blank run at one occurrence; never change doc attachment.
  Empty source stays `""`; any nonempty source consisting only of optional
  BOM, spaces, tabs, LF, or CRLF becomes `"\n"` (whole-source R-M3-3
  equivalence; unavailable when syntax/comment/doc content exists). Outside
  exact raw carriers, generate LF and remove BOM. Derive ordinary parentheses
  from the shared §4.3 operator table. Retain/synthesize groups for R-M2-25
  `return` operand capture, R-M2-29 guard lambdas, repeated
  propagation, record-bodied lambda clarity, and non-first-item unary `-`.
  Retain source groups whose opener/closer is named by immediately interior or
  exterior trivia, or whose Skip context is required to preserve an anchored
  newline. The mandatory record-lambda clarity group aliases the record-body
  boundary for trivia comparison and shares the record expression's one
  R-M2-18 depth unit (sole M3 parser bug fix; `MAX_NESTING_DEPTH` stays 500).

- **R-M3-10 (formatter warnings):** successful formatting returns warnings
  separately from errors:
  1. exported module-level function without return annotation, anchored at
     the function name:
     `exported module-level function \`NAME\` should have a return type annotation`
  2. every `ExprKind::Propagate` except when that exact node is the root
     value of the current module/block `let`, anchored at its source `?`:
     `postfix \`?\` should terminate its binding`
  Nested bindings start a new root test. Sort by input byte offset, then
  warning kind. Resolve all one-based Unicode-scalar input locations in one
  source-ordered batch. Library retains all warnings and complete names; CLI
  renders the first 20 then `... and K more warnings`; displayed names are at
  most 40 scalars plus `…`. Warnings go to stderr before the per-file result
  and do not alter status. Exact CLI records:
  `{escaped_path}:{line}:{column}: warning: exported module-level function \`{display_name}\` should have a return type annotation`
  `{escaped_path}:{line}:{column}: warning: postfix \`?\` should terminate its binding`

- **R-M3-11 (CLI grammar and records):** `ono fmt [--check] <file.ono>...`;
  `--check` is the only flag and must occur once, first. Missing files,
  duplicate/misplaced `--check`, and unknown flags are exit 2. Write mode
  replaces only differing clean files, then prints `{escaped_path}: formatted`;
  canonical files are silent. Check mode never writes; each differing clean
  file prints `{escaped_path}: needs formatting` and contributes exit 1.
  Diagnostics contribute 1. Usage, IO, handled source/index and printer
  output reservations, worker, validation, and replacement refusal contribute
  2. Process every file; maximum severity wins. One deterministic quoted
  `OsStr` renderer for every dynamic path, flag, diagnostic path, warning,
  summary, refusal, cleanup, and worker record. Escape `\`, `"`, LF/CR/tab,
  controls, bidi/invisible scalars, and macOS invalid UTF-8 path bytes
  (`\xNN`). Main reads `args_os`. Atomicity is per file: earlier
  successful files remain replaced if a later file fails. Before replacement,
  warnings must be successfully handled; a non-broken stderr failure skips
  that file's replacement and contributes 2. Treat nonempty
  `Write::write -> Ok(0)` as `WriteZero`. Before return, checked-flush
  stdout and stderr; tolerate only `BrokenPipe`.

- **R-M3-12 (fail-closed atomic replacement):** the loaded target and
  validated output form one origin-bound `ValidatedEdit`. Input and final
  no-follow checks require regular kind, link count one (R-M3-4), stable
  platform identity, exact bytes, and complete platform `Permissions`.
  Sibling temporary lifecycle: (1) collision-safe exclusive create with
  initial access no broader than owner-only (`0o600` on Darwin; the process
  umask may only clear those mode bits), producing `CreatedTemporaryFile`;
  (2) bind handle/path identity, link count, restrictive access, expected
  bytes, and expected final permissions → `BoundTemporaryFile`; (3) write all
  bytes and flush; (4) apply complete captured target `Permissions` through
  the bound handle; (5) sync after permissions are final; (6) immediately
  no-follow revalidate target and temporary; (7) rename only if every proof
  still matches. Applying FINAL target permissions before writing is
  forbidden. Target permission drift is `TargetChanged`; temporary permission
  drift is `TemporaryChanged`; neither renames. Cleanup may unlink a
  temporary only through identity-conditional or handle-bound operations.
  Captured metadata is the exact complete `Permissions` value only;
  ownership, ACLs, xattrs, flags, and other inode metadata are intentionally
  not preserved. The two final recheck-to-rename intervals are best-effort:
  detection is claimed only through each completed recheck. Exact host is
  aarch64-apple-darwin.

- **R-M3-13 (source coordinates, printer reservation, panic safety):**
  preserve fallible `SourceFile` construction, private coherent state,
  `u32::MAX` byte limit, and `NonZeroU64` coordinates. Named
  `SourceFileInput { id, name, text }` is the only constructor boundary
  (positional name/text cannot be silently swapped). Raw coordinate lookup
  validates source length and UTF-8 boundaries before yielding a source-bound
  `SourcePosition`; invalid offsets are `SourcePositionError` (beyond end or
  not a UTF-8 boundary), never silent EOF/rounding. Only the private
  diagnostic-rendering path may clamp. Premeasure printer output with checked
  arithmetic and fallibly reserve the final buffer before emission; size or
  reservation refusal is an actionable phase error (exit 2), not panic/abort/
  101. That source-index reservation and the premeasured printer-output
  reservation are the complete M3 allocation-failure contract; other
  allocator exhaustion remains outside the converted-error guarantee.
  Formatter and outer CLI managed work use 64-MiB workers. One process-wide
  panic-hook dispatcher; thread-local marker suppresses hook output only for
  marked workers. Managed panics exit 2 with one terminal-safe refusal and no
  default `thread ... panicked` record.

- **R-M3-14 (shared operator table and parse provenance):** one crate-private
  operator table owns token, AST kind, spelling, precedence, associativity,
  and Pratt binding powers. Parser Pratt logic, the post-`?` diagnostic set,
  and formatter parenthesization consume it (behavior-preserving extraction).
  `lex` alone constructs `LexOutput` with a private exact-source origin
  `(FileId, name, bytes)` and indivisible tokens/trivia/diagnostics.
  `parse` verifies exact origin and empty diagnostics before indexing;
  mismatches return typed `ParseInputError` (no panic, no `ParseOutput`); on
  success the verified witness transfers into parser-only-constructible
  `ParseOutput`. Same-id space-versus-tab laundering cannot produce a
  `ParseOutput` claiming the wrong source.

## Type checking (M4)

- **R-M4-1 (type-checker diagnostic codes):** semantic codes for the M4
  checker (and M5 extensions that share the enum) live in `diag::Code`:
  - `E0300` unbound name (value/type/ctor/module/export)
  - `E0311` field access on non-record or undetermined receiver (§6.2)
  - `E0401` type mismatch (expected vs found)
  - `E0402` cannot unify
  - `E0501` cycle in module imports (§11.3)
  - `E0502` module not found
  - `E0503` invalid target extern implementation (empty, missing fallback, or duplicate)
  - `E0601` unknown field (§6.1)
  - `E0631` single-constructor unnamed payload (R-M2-35 / §3.3)
  - `E0632` anonymous record in a rest position (§3.2 R1–R3)
  - `E0711` wrong/unlabeled argument at a declared call (§5.1)
  - `E0712` missing required label
  - `E0713` extra/unknown label
  - `E0714` duplicate label
  Spec examples use E0711–E0713; E0714 is the duplicate-label sibling.
  Lex/parse codes remain E0001–E0027. Hints only when the edit is right (§15).

- **R-M4-2 (await yields Result):** per §8.2, `await t` with `t : AsyncResult<T, E>`
  synthesizes `Result<T, E>` (not bare `T`). Async function bodies produce
  `Result<T, E>` values while the declared return type is `AsyncResult<T, E>` (§8.1).

- **R-M4-3 (call protocols / reorder):** resolved declared-function and shape
  constructor calls record a `CallProtocol` (declaration-order labels) keyed by
  call-span start. `normalize_call_arg_order` / `reorder_args_for_print` apply
  R-M3-1 reordering; R-M3-2 `ProvenInert` warnings fire when reordering would
  reverse non-inert arguments. Formatter CLI wiring of protocols may follow;
  the reorder API is public for `fmt` consumers.

- **R-M4-4 (stdlib signature table):** `src/check/stdlib.rs` owns Ono-side
  signatures for `std/{bool,int,float,string,list,dict,set,option,result,task,
  cell,decode,json,log}` plus a minimal `web/http` stub so the §17 fixture
  typechecks. Runtime JS (M6) must not disagree with these signatures.

## Type checking (M5)

- **R-M5-1 (M5 diagnostic codes):** extensions of R-M4-1:
  - `E0801` non-exhaustive match (§4.5) — message lists missing patterns
  - `E0802` redundant match arm (prior unguarded arms already total)
  - `E0810` incomparable type for `==`/`!=` (§10.1) — message names field path
  - `E0811` illegal Dict/Set key type (§10.2)
  - `E0820` template hole missing `toString(of: T): String` in T's home (R-TEMPLATE-TOSTRING / §2.3)
  - `E0830` exported `main` wrong shape (§8.5)
  - `E0840` `?` outside Result/AsyncResult-propagating context or wrong Err type
  - `E0841` `return` type mismatch or `return` outside a function
  - `E0860` `schema.shape` without an explicit `Schema<T>` annotation
  - `E0861` `schema.shape` with a non-literal field record or non-shape target
  - `E0862` `schema.shape` missing a declared shape field
  - `E0863` `schema.shape` field whose schema produces the wrong type
  - `E0864` `schema.shape` field not present in the target shape

  Hints only when the suggested edit is right (§15).

### Schema/domain boundary

`ono:schema` describes structural wire representation, not application-domain
meaning. Its primitive leaves correspond to Ono/JSON scalar types; structural
combinators cover lists, explicit nulls, and named product types. Object-member
presence is a separate `Field<T>` kind: `schema.required(values:)` and
`schema.optional(values:)` are legal only inside `schema.shape`, while
`schema.nullable(values:)` is a `Schema<Option<T>>` valid at any position. This
makes omitted and present-null values distinct and makes nonsensical uses such
as an “optional list element” unrepresentable. `schema.dict(values:)` covers homogeneous JSON objects as
`Dict<String, V>`: decoding rejects duplicate keys and preserves source order;
encoding preserves Dict insertion order. Arbitrary `Dict<K, V>` is not a JSON
primitive because JSON object keys are always strings. Canned validators such
as `email`, `uuid`, or `minLength` do not belong in the schema core because
returning `Schema<String>` would validate an invariant without making it part
of the Ono type.

Domain modules instead own opaque nominal types and bridge them with
`schema.transform(from:, decode:, encode:)`. The forward conversion is partial
and returns `Result<Value, DecodeError>` because external data is untrusted.
The reverse conversion is total: a valid `Value` must always have a wire
representation. This preserves the rule that invalid domain states are
unrepresentable while keeping the schema runtime domain-agnostic.

Schemas are data descriptions, not executable format operations. `ono:json`
interprets a `Schema<T>` into a first-class `Codec<String, T>` with
`json.codec(using:)`; `ono:codec` executes it with `codec.decode(input:,using:)`
and `codec.encode(value:,using:)`. The generic `Codec<Wire, Value>` abstraction
lets another format provide its own interpreter without changing schema or
application code. Genuinely unknown JSON trees use the separate closed ADT in
`ono:json_value`; typed JSON never passes through that dynamic tree.

- **R-M5-2 (exhaustiveness scope):** unguarded arms only. Catch-alls are `_`
  and bare bindings (`p as name` peels to `p`). Bool requires both literals;
  Nil requires `Nil`; Int/String/Float need a catch-all; records are covered
  by any record pattern; Option/Result/user ADTs require every constructor
  (payload subpatterns must themselves exhaust); lists require `[]` (or rest
  from 0) plus a rest arm with catch-all fixed elements (or a top-level
  catch-all). Abstract types outside their home accept only catch-alls;
  inside home the underlying type's patterns apply. Shape-ctor presence fully
  covers that constructor (subset field match always succeeds). Or-patterns
  flatten to their alternatives before coverage (R-OR-PATTERN).

- **R-OR-PATTERN (or-patterns `p | q` in match arms):** restored after the
  0.2 deletion. Surface form is `|` between patterns only (match-arm
  position; not `let` / parameters; no comma multi-case). Precedence matches
  Rust: or is outermost among pattern forms; `as` binds tighter, so
  `"a" | "b" as x` parses as `"a" | ("b" as x)`. AST is
  `PatternKind::Or(Vec<Pattern>)` with `len >= 2`. Binding rule (Rust-style):
  every alternative must bind the **same set of names** with unifiable types;
  `Some(x) | None` and `Some(x) | Some(y)` are errors (E0401). Exhaustiveness
  treats an or-arm as covering the union of its alternatives. Codegen:
  condition is the disjunction of alt conditions; bindings come from the
  successful alternative (binding-free alts need no extra emit). Formatter
  prints ` | ` between alternatives. Tree-sitter: `or_pattern` left-assoc at
  prec 0 under `_pattern`.

- **R-MATCH-BARS (bar-form match):** alternate surface for match bodies —
  `match scrutinee | arm | arm | …` with a leading `|` before **each** arm
  (including the first). Equivalent to braced `match scrutinee { arm, … }`.
  Same arm grammar (`pattern (if guard)? => body`), exhaustiveness, and
  R-MATCH-NO-RETURN. Or-patterns still use `|` *inside* a pattern before
  `=>`, so `match o | Some(r) | None => 0 | _ => 1` is two arms (first arm
  pattern is `Some(r) | None`). Nested bar-form matches in an arm body are
  **greedy** (they absorb following `| arm` tokens); parenthesize the inner
  match or use braces when the outer match continues. AST:
  `MatchStyle::Bars` vs `Braced`. **Bar form is the single-line layout** in the
  formatter: when the whole `match s | arm | …` fits the line budget and arms
  are flat (no comments forcing a break), print bars on one line — including
  when the source was braced. Otherwise print **braced** multi-line match
  (never multi-line `| arm` layout). Span-erased AST gate treats bar vs brace
  as equivalent (`strip_spans` normalizes style to Braced).
  Does **not** reuse `?` (ternary / propagate).

- **R-MATCH-IDENTITY (no identity matches):** a `match` is illegal when **every**
  arm (no guards) rebuilds the scrutinee unchanged — e.g.
  `match o | None => None | Some(s) => Some(s)`,
  `match r | Ok(x) => Ok(x) | Err(e) => Err(e)`, or `match x | y => y`.
  Error **E0803**. Use the scrutinee expression directly. Arms that transform
  a payload (`Some(s) => Some(s + 1)`) or map to a different value are fine;
  the ban applies only when **all** arms are pure rebuilds. Trivial block
  wrappers (`{ produce Some(s) }`) count as rebuilds.

- **R-MATCH-MULTI-ARM (no single-case matches):** a `match` must cover **at
  least two cases**. Or-pattern alternatives count separately
  (`true | false => 1` is two cases, one arm). A single-case match only
  unpacks — it is not control flow. Error **E0804**. Prefer nested patterns
  (`[Entry(key: k, value: v), ...rest]`), `let` / field access on single-ctor
  shapes, or a real multi-way branch. Applies to braced and bar-form matches.

- **R-M5-3 (`?` is Result-only at the operand):** per §7.2, `expr?` requires
  `expr : Result<T, E>` (not bare `AsyncResult` — await first, R-M4-2). Propagation
  needs an enclosing function returning `Result<_, E>` or `AsyncResult<_, E>` so `E`
  unifies. Lambdas clear `return`/`?`/`await` context (§4.6). Custom template
  tags are declared functions with first param `List<String>` and a `holes:`
  param `List<H>` (§2.3 desugar). Extern free type names remain opaque foreign
  types (R-M4 surface; monomorphic members R-M2-49).

## Codegen + runtime (M6)

- **R-M6-1 (AsyncResult representation):** `AsyncResult<T, E>` is a JavaScript `Promise`
  that **resolves** to a Result-shaped value (`Ok` / `Err` via R-ADT-SYMBOL) and
  never rejects for domain errors. `async` functions return such promises;
  `await` is JS `await` and yields the Result (R-M4-2). Foreign rejected
  promises are outside this contract (extern trust surface).

- **R-ADT-SYMBOL (constructor tags are unique Symbols, 2026-07-29):** Multi-ctor
  ADT values are frozen objects whose `tag` field is a **unique Symbol**, never
  a string. Identity is `Symbol.for("ono.ctor." + name)` via
  `lib/runtime/ono_runtime.mjs` (`ctorTag`, `nullaryCtor`, `payloadCtor`,
  `shapeCtor`, prelude `Some`/`None`/`Ok`/`Err`). Match codegen compares
  `scrut.tag === __ono.ctorTag("Name")`. Shims **must** import constructors /
  helpers from the shared runtime — no hand-rolled `{ tag: "None" }` objects.
  Single-ctor shapes remain tag-free records (unchanged). Wire edges that need
  JSON (e.g. `web:app` state) use `toWire` / `fromWire` to lower/revive Symbol
  tags as string names.

- **R-M6-2 (runtime path):** Source lives at `lib/runtime/` (next to `lib/std/`).
  `ono build` copies it to `<out>/runtime/`. Hand-written shims under `lib/std`
  and `lib/nodejs` use ordinary relative imports
  (`../runtime/ono_runtime.mjs`); the compiler does not rewrite them. Emitted
  modules use relative paths into `<out>/runtime/`. Override with `ONO_RUNTIME`
  (directory containing `ono_runtime.mjs`). Dev fallback:
  `CARGO_MANIFEST_DIR/lib/runtime`.

- **R-M6-3 (`ono build` CLI):** `ono build <file.ono>... [--out <dir>]` with
  default `--out` = `dist`. Lex → parse → typecheck (module graph). On any
  diagnostic: render like `check`, exit 1, **write nothing**. On success:
  emit one `.mjs` per user module (basename under out), copy runtime, exit 0.
  Usage/IO: exit 2. Entry `main` is not auto-invoked by the emitted module;
  use `node lib/runtime/run_main.mjs <out/entry.mjs>` (or `out/runtime/run_main.mjs`).

- **R-M6-4 (`web/http` mock):** fixture-grade only. `http.get` resolves to
  `Ok` with a deterministic body (active/inactive users) so §17 `main` runs
  under node without network. No real fetch.

- **R-M6-5 (`?` emission):** `expr?` emits `__ono.prop(expr)`, which returns
  the Ok payload or throws `{ __ono_prop: Err }`. Every emitted function body
  wraps in `try/catch` that returns `__ono_prop` and rethrows other errors.
  This preserves early-return semantics across nested expressions (IIFE-safe).

- **Cuts reaffirmed:** no `.d.ts`, no source maps, no `ono test` runner
  (`test` decls typechecked, stripped from build output).

## Hardening (M7)

- **R-M7-1 (`ono check` uses the module graph):** `ono check <file>` builds
  the same import graph as `ono build` for each CLI entry (lex/parse → resolve
  relative imports from the filesystem → typecheck). Multi-file CLI batches
  still process entries independently (max-severity exit); each entry's
  dependencies are loaded for that entry only. Fixes the pre-M7 hole where
  `check` typechecked a single isolated module and reported E0502 for
  same-directory imports that `build` resolved cleanly
  (`tests/build_programs/multi_main.ono`, `useAbs.ono`).

- **R-M7-2 (fmt is syntax-only on type-dirty parse-clean):** reaffirm
  R-M2-22: `ono fmt` refuses lex/parse-dirty inputs and never rewrites them.
  Type-dirty but parse-clean inputs **may** format (syntax-directed). `ono
  build` must not emit on any diagnostic (lex/parse/type). Proven by
  `tests/e2e_deliverable.rs` (`type_dirty_parse_clean_fmt_may_format_r_m7_2`).

- **R-M7-3 (corpus/ok incomplete programs):** `tests/corpus/ok/*.ono` are
  parse+fmt fixtures. Files that intentionally use unbound free vars or
  missing import targets type-reject under `ono check`; they remain in the
  positive **parse / fmt --check** matrix, not the closed-program check/build
  matrix. Typeclean corpus/ok files are enumerated in
  `tests/e2e_deliverable.rs` (`corpus_ok_typeclean`). Incomplete
  `tests/fixtures/spec_*.ono` snippets follow the same rule.

## Language cuts

- **R-NO-DYNAMIC (no `Dynamic` type):** `Dynamic` is removed from the
  language and prelude. Opacity is expressed with **abstract types** (§3.4)
  and ADTs, not an untyped hole. Known wire shapes use `Schema<T>` and a
  format `Codec<Wire, T>`; unknown JSON trees use `ono:json_value.Value`.
  Extern signatures declare concrete or abstract types
  only (hint updated). Host handles (`Timer`, `Response`, `nodejs/net`
  `Conn`/`Listener`) are abstract brands, not `Dynamic`. Rationale: one
  opacity story (module boundary), greppable trust (`extern`), and no
  second "anything" type that bypasses structure.

## Platform packages (nodejs)

**Superseded by R-TARGETS-2.** The packages and shims described in this
historical section no longer exist and `nodejs:` is now E0502.

- **R-NODEJS-1 (platform packages as Ono modules + Option B extern wrappers):**
  Host-specific APIs (`nodejs/*`) are **real Ono modules** under `lib/`, not
  entries in `src/check/stdlib.rs`. Portable `std/*` stays in the runtime
  signature table + `lib/runtime/std/` fallback; Node is a **host for the shim**, not the
  language. Each platform package uses **Option B**: an `extern "./…_shim.mjs"`
  block with `function foreign as rawX(…)` plus thin `export function x(…)`
  wrappers that call `rawX`. Apps import `"nodejs/net"`; they do not redeclare
  Node's API. Resolution: `import "nodejs/…"` loads `<lib_root>/nodejs/….ono`
  (`ONO_LIB` or workspace `lib/`). Emit nests lib modules under
  `out/<lib-relative>.mjs` and copies sibling `*.mjs` shims next to the emit
  product (never overwriting the emitted module). **Minimal TCP surface:**
  `listen`, `close`, `onData`, `read`, `write`, `end`, `destroy`, types
  `Conn` / `Listener` / `NetError`. `Listener` is
  `Listener(port: Int, private server: Server)` — bound port is a field (no
  `port()` helper); host `Server` stays package-private. `listen` is
  `AsyncResult<Listener, NetError>` and resolves after the OS assigns a port.
  Fallible empty success is `Result<void, NetError>` (R-VOID); callbacks return
  `void`. `read` is pull-based `AsyncResult<Option<String>, NetError>` (Promise of
  Result, R-M6-1); at most one outstanding read per Conn. Single-ctor
  `NetError` is tag-free `{ message }` in JS; `Result` / `Option` use Symbol
  tags (R-ADT-SYMBOL); Ono `void` is JS `null` inside `Ok`. Scope limits:
  write Ok = accepted by Node’s write API (sync); async
  EPIPE / backpressure not typed. Out of scope here: `nodejs/http`, `std/fs`
  migration, `--target` flags.

- **R-HTTP11-1 (HTTP framing in Ono; net is TCP-only; pull-read buffer loop):**
  All HTTP/1.1 protocol logic for `examples/http_server` lives in pure Ono
  (`http.ono`): header-block end detection, Content-Length / Transfer-Encoding
  body sizing, Host rules, keep-alive policy, routing, status generation,
  limits. `nodejs:net` is **TCP only** (`listen` / `close` / `onData` /
  `read` / `write` / `end` / `destroy`) and must not parse HTTP, hold a protocol
  buffer, or expose a clock. Buffering is pure Ono: `main.ono` runs an async
  `serveConn(conn, buf: String)` loop — `http.feed(buf)` → on `NeedMore` await
  `net.read`, append, recurse; on `Message`/`Reject` write and `dropPrefix`
  (string slice) for keep-alive; on `Kill` `net.destroy`. No app-local
  `io.ono` / `io_shim.mjs`. Date header uses a fixed placeholder string in
  main (no wall clock in net). Rationale: platform trust surface stays
  reusable (echo still uses `onData` alone); every framing decision is
  greppable Ono (`Feed` ADT); invalid buffer/step states are unrepresentable
  because the buffer is just `String` parameters, not a mutable Cell.

## Dependencies

- **Zero external crates** for the compiler core; hand-rolled CLI arg
  parsing. Any future crate must be justified here first.
- **R-LSP-1 (`serde` + `serde_json` for `ono lsp` only):** the Language
  Server Protocol is JSON-RPC over stdio. Hand-rolling a correct JSON
  codec for nested LSP types is high-cost and error-prone; `serde` +
  `serde_json` are the only runtime dependencies and are confined to
  `src/lsp/` (protocol framing still hand-rolled: `Content-Length`
  headers + body). No `tower-lsp`, `tokio`, or async runtime — a
  synchronous stdio loop is simpler and sufficient. The lexer/parser/
  check/fmt/codegen pipeline remains zero-dep.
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

## R-ALIGN — Type system alignment with docs/type-system.md (2026-07-21)

See `.context/type-system-align/PLAN.md` for full plan.

- **R-ALIGN-1:** No `Nil` unit type or value.
- **R-ALIGN-2:** Empty success = **domain nullary ADT** when needed (`Logged`, `Written`, …), not Bool brand. Ambient `Done` removed by **R-NO-DONE**.
- **R-ALIGN-3:** `main`/`test` return any success payload `T` | `Result<T,E>` | `AsyncResult<T,E>` (**R-NO-DONE**).
- **R-ALIGN-4:** Incomplete `if` (no final `else`) is **statement-only** when
  then always exits (`return` / `produce` / `panic`). See **R-IF-TOTAL-VALUE**
  and **R-FMT-EARLY-RETURN**.
- **R-ALIGN-5:** Builtin adds `UInt`; `Bytes` is `ono:bytes`; fixed widths in
  `std/u8`…`std/i32`.
- **R-ALIGN-6:** Arithmetic closed per carrier; `String+String` for `+`; no cross-carrier ops.
- **R-ALIGN-7:** Dict/Set keys: Int, UInt, String, Bool.
- **R-ALIGN-8:** Effect APIs return domain proofs or payloads (not unit).
- **R-ALIGN-9:** Integer `/` and `%` are language operators (panic on zero);
  there is no `int.dividedBy` Result API.

## R-NO-CELL — Cell removed (2026-07-21)

`Cell<T>` and `std/cell` are deleted. There is no mutable Ono value type.
Bindings and data are immutable. Mutable state exists only inside platform
handles (`extern` / abstract types). HTTP demo buffering uses
`nodejs/net.onDataUntil` (shim-side accumulation).

## R-IMPORT-PATH — User modules are file paths (2026-07-21)

Bare import ids are only for standard/platform packages (`std/…`, `web/…`,
`nodejs/…`). All other modules must be written as relative (`./…`, `../…`) or
absolute (`/…`) filesystem paths. `import "http"` is E0502; use `import "./http"`.

## R-IMPORT-SCHEME — Import schemes ono: / web: / nodejs: / file: (2026-07-21; web: 2026-07-27)

All imports use a URI-like scheme:
- `ono:list` — portable language packages (disk: `lib/std/ono/list.ono`, key `std/ono/list`)
- `web:crypto` — Web API packages (disk: `lib/std/web/crypto.ono`, key `std/web/crypto`)
- `nodejs:net` — Node host packages (disk: `lib/std/nodejs/net.ono`, key `std/nodejs/net`)
- `file:./http.ono` — user modules (`.ono` extension required)

**On-disk layout** (`ONO_LIB` / `lib/`):

```
lib/
  std/
    ono/       # portable (import scheme ono:)
    web/       # Web APIs (import scheme web:)
    nodejs/    # Node OS I/O (import scheme nodejs:)
  runtime/     # hand-written JS runtime + fallback std copies
```

**`web:*`:** `crypto`, `ui`, `app`, `http_client` (Fetch). **`nodejs:*`:** `net`,
`fs`, `env`, `process`, `watch` only (true host/OS primitives).
**App-specific** hosts (Tilda browser bridge, mid-tool SSE bind, local terminal
PTY) live in the app tree via `file:…` + `extern`, not in the language stdlib.
**`ono:*`:** portable data/decode/form/postgres wire, `date` (ECMAScript Date basics), etc.

Bare `std/…`, `web/…`, `nodejs/…`, `./…`, or `http` are E0502. Nested `ono:web/…`
is invalid — use `web:crypto`.

## R-NO-HOST-STD — No host I/O under `ono:` (2026-07-21)

Removed from the language stdlib table and runtime:

- `std/fs` / `ono:fs`
- `std/timer` / `ono:timer`
- nested `ono:web/…` (use scheme `web:` instead)

`ono:*` is **portable** only (data, schema, codecs, log, fixed-width, …).
Web capabilities use **`web:*`** (e.g. `web:crypto`, `web:ui`).
Node OS I/O uses **`nodejs:*`** (e.g. `nodejs:net`) or user **`extern`**.
§17 showcase (`tests/fixtures/spec17.ono`) is pure portable std + schema/JSON codec.

## R-STD-DICT-SET — `Dict` / `Set` live in packages (2026-07-23)

Authors import dictionaries and sets when they need them:

```ono
import "ono:dict"   // dict.from / dict.get / dict.insert
import "ono:set"    // set.from / set.insert / set.find
```

They are ordinary std packages (not always-in-scope names like `List` or `Option`).
Key restriction **E0811** still applies (`Dict<Float, _>` / `Set<Float>` illegal).

## R-STD-INTRINSIC — Syntax maps to std packages (2026-07-23)

**Principle (for implementers):** type identity for syntax-wired carriers is a
**stable package id** (`std/option`, …), not an empty-home ghost type. The root
scope may re-export a few of those names so authors can write everyday code
without imports; that re-export is the same type, not a second definition.

**What authors see:**

| Always available | Import when needed |
|------------------|--------------------|
| `Bool`, `Int`, `Float`, `String`, `List`, `void` | `ono:dict`, `ono:set` |
| `Option` / `Some` / `None` | `ono:bytes` (`Bytes`, …) |
| `Result` / `Ok` / `Err` | `ono:schema`, `ono:codec` when validating boundaries |
| `AsyncResult` (for `async` / `await`) | package helpers (`ono:list` functions, …) |

Syntax contracts (implementer wiring):

| Surface | Package id |
|---------|------------|
| `?.` `??` `\|?>` | `std/option` |
| `try` | `std/result` |
| `async` / `await` | `std/asyncresult` |
| `[…]` list patterns | `List` (ops in `ono:list`) |

Module graph keys for `ono:` / `nodejs:` packages are package ids (`std/list`,
`nodejs/net`), not absolute filesystem paths.

## R-RETURN-REQUIRED — Function bodies must return (2026-07-21)

`function` and `test` bodies must end with `return` (or `panic`) on every control-flow
path. The last expression of a block is not the function result. Lambdas still use
body-as-value (no `return`). Self-tail form is `return self(...)`.

## R-URL-1 — Pure Ono WHATWG URL subset (2026-07-21)

`ono:url` (`lib/std/url.ono`) is a **pure Ono** implementation of a coherent subset of the WHATWG
URL Standard (basic URL parser, host parser/serializer, percent-encode sets,
URL serializer). No JS / Node imports inside `lib/url/*`.

- **Placement:** `lib/std/url.ono + lib/std/url/{percent,host}.ono`; apps import
  `ono:url`.
- **No IDNA:** non-ASCII domains fail; domains are ASCII-lowercased only.
- **ASCII-first percent coding:** encode sets use ASCII tables; `%HH` decode
  expands only ASCII bytes (no multi-byte UTF-8 reassembly).
- **HTTP:** `examples/http_server` uses `url.parseRequestTarget` for
  origin-form / absolute-form / `*`; Host header policy stays in HTTP code.
- **Deferred:** full UTS46, form-urlencoded, origin, blob:, public suffix,
  complete file: Windows drive matrix — see `lib/url/README.md`.

Rationale: request-target and path handling should share one URL model with the
rest of the language surface, without pulling a JS URL implementation into the
trust boundary of pure protocol code.

## R-URL-2 — No pure proposition returns in `lib/url` (2026-07-21)

Functions in `lib/std/url/**` and `lib/std/urlpattern/**` must not return pure
**`Bool`** (R-NO-PROP). Prefer encode/parse results, domain ADTs that drive
different actions, or `Option`/`Result` with a used payload. Presence checks
return `Option` and use R-TOBOOL in boolean contexts: `if (specialScheme(s))`,
`if (pathSepChar(c, scheme: …))`, `if (isOpen(tok))`.

Internal parser **fields** may still use `Bool` state bits.

## R-NO-PROP — Functions must not return pure propositions (2026-07-22)

**Law:** A function’s result type must not be pure **`Bool`**.

1. Result type must not be `Bool` after expansion (including abstract types whose
   equation is `Bool`).
2. **Domain ADTs are allowed as results**, including two-nullary sums
   (`Yes|No`, `Close|KeepAlive`, `IncludeFragment|ExcludeFragment`, …). Prefer
   named constructors over `Bool` when the arms drive different domain actions.
3. **Bool remains** for `if` conditions (via R-TOBOOL on non-Bool operands),
   relational/logical operators, match on Bool, `Schema<Bool>`, and record
   **fields**.
4. **Lambdas are functions:** a lambda typed as `(…) -> Bool` is E0410. HOFs
   must not demand `(T) -> Bool`. Domain-ADT returns from lambdas are fine.
5. **Empty success** is a **domain nullary ADT** (or opaque non-Bool brand),
   not abstract Bool and **not** ambient `Done`: `Logged`, `Written`,
   `Handled`, `OutOfRange`, module-local tokens like `Cancelled`.
6. **Exception:** home `toBool` / `eq` / order ops / `has` may return `Bool`
   (R-TOBOOL / R-OP-OVERLOAD).

Error: **E0410** — `function must not return a pure proposition` (`Bool` only).

Presence without pure-Bool APIs:

| Pattern | Notes |
|---------|--------|
| `if (find(...))` / `if (opt)` | Option `toBool` (Some → true, None → false) |
| `specialScheme` / `pathSepChar` → `Option` | not pure Bool helpers |
| Domain ADTs for multi-action branches | preferred over bare Bool |

Runtime: nullary ADTs emit `{ tag: "Name" }`.

## R-FIXED-WIDTH — Language carriers `U8`…`I32` (2026-07-22)

`U8`, `U16`, `U32`, and `I32` are **language types** (like `Int` / `UInt`), not
stdlib ADTs. They are **not** “an `Int` in a field.” Runtime values are numbers;
the type system tracks width.

| Type | Range |
|------|--------|
| `U8` | 0…255 |
| `U16` | 0…65535 |
| `U32` | 0…2³²−1 |
| `I32` | −2³¹…2³¹−1 |

**Literals** (when expected type is fixed-width):

```ono
let other: U8 = 120   // ok — literal in range
let some: U8 = 1024   // E0401 — outside 0…255
```

**Non-literals:** `Int` and `U8` never unify. Use `ono:u8` ops:

```ono
let b = try u8.fromInt(of: n)   // Result<U8, OutOfRange>
let i = u8.toInt(of: b)
```

Packages `ono:u8`…`ono:i32` export **ops only** (no `export type U8 = …`).

### R-FIXED-WIDTH-ARITH — superseded by R-ARITH-RESULT (2026-07-24)

Fixed-width carriers still participate in `+ - * / %` and comparisons. Arithmetic
no longer silently widens to `Int`; see **R-ARITH-RESULT** below.

## R-TEMPLATE-TOSTRING — untagged template holes via home `toString` (2026-07-24)

Supersedes the closed default display set `{String, Int, Float, Bool}`.

**Rule.** An untagged template `` `…${e}…` `` has type `String`. For each hole
expression of type `T` (after pruning / expansion):

1. Resolve T's **home module**: language scalars and fixed-width carriers map
   to companion packages (`Bool`→`std/bool`, `Int`→`std/int`, `UInt`→`std/uint`,
   `Float`→`std/float`, `String`→`std/string`, `U8`…`I32`→`std/u8`…); named
   types use `Named.module` (defining module).
2. That module must provide `toString(of: T): String` — a single parameter
   labeled `of`, returning `String` (polymorphic schemes instantiate).
3. Same-module types may use a local (not necessarily exported) `toString`;
   other modules require an **export**. Language companions are always
   available without an import (known catalog when the package is not on the
   check graph).
4. Types with no home — anonymous records, function types, `void`, free
   params — cannot be holes (E0820). `Never` / unsolved vars are inert.

**Desugar / codegen.** Each hole becomes a call to the resolved `toString`;
the default tag concatenates already-`String` holes. Authors define display
for their types by exporting `toString` from the type's module — no open
Display typeclass, no silent inventing of string forms.

**Negative space.** Tagged templates are unchanged (tag's `holes: List<H>`).
`inspect` remains the explicit debug printer when no home `toString` exists.

## R-ARITH-OVERLOAD — type-directed arithmetic operators (2026-07-24)

Supersedes resolving `+ - * / %` / unary `-` solely via a language lub table
(R-ARITH-RESULT’s Ok-type table). **Return type is still typically
`Result<_, ArithError>`** for language scalars; what changes is *which*
implementation runs.

**Rule.** Surface arithmetic is sugar for functions named `add` / `sub` /
`mul` / `div` / `rem` / `neg`:

1. Synth operand types `L` and `R` (full type identity: language tags, or
   `Named { module, name, args }` for user types).
2. Candidate homes = `Home(L) ∪ Home(R)` (companions for language scalars;
   defining module for named types).
3. Collect exports (and local defs) named with the op method whose
   **parameter types unify** with `(L, R)` (or `(T,)` for `neg`).
4. **0** matches → error (no overload). **1** → that function’s return type.
   **2+** → ambiguous.
5. Language-scalar pairs also have a finite **intrinsic matrix** (same type
   identities) when std packages are not on the graph — not name mangling.

**Overloading.** Multiple `function add(…)` declarations in one module are
allowed when signatures differ by type identity. Duplicate equivalent
signatures are rejected. Codegen mangles JS names as `add`, `add$1`, …

**Open world.** A user `type Int = …` in module `foo` is **not** language
`Int`; it only participates if `foo` exports a matching `add`. Two modules
may each export `type Point` with different `add` implementations — resolution
uses `module` keys, never the spelling of the type name.

**Also on this protocol (R-OP-OVERLOAD extension):**

| Surface | Method | Typical ret |
|---------|--------|-------------|
| `String + String` | `add` on `std/string` | `String` |
| `==` | `eq` | `Bool` |
| `!=` | `eq` then invert | `Bool` |
| `< <= > >=` | `lt` / `le` / `gt` / `ge` | `Bool` |

Language scalars / String have a finite intrinsic matrix. User types export
the methods they support. Structural `==`/`!=` remains as a **fallback** for
comparable composites (records/ADTs) when no home `eq` exists; incomparable
types still E0810.

**Std protocol implementations (2026-07-24):** language operators desugar to
`ono:int` / `ono:string` / `ono:bool` / fixed-width packages **exports**, not
to ad-hoc runtime builtins at the call site. Checked arithmetic/compare/bool
helpers live in `lib/std/*_shim.mjs` (and `lib/runtime/std/*.mjs` fallbacks);
codegen imports those packages and calls `add` / `eq` / `toBool` / …. The
checker still has an intrinsic signature matrix for typecheck without
importing companions; the **implementations** are std, not Rust.

**R-TOBOOL** — boolean *contexts* use home `toBool`:

```text
a && b  ⟹  Home(A).toBool(of: a) && Home(B).toBool(of: b)
a || b  ⟹  Home(A).toBool(of: a) || Home(B).toBool(of: b)
!a      ⟹  !Home(A).toBool(of: a)
if (a) / a ? … : …  ⟹  Home(A).toBool(of: a) as the condition
```

The outer `&&` / `||` / `!` stay **primitive Bool** ops (short-circuit preserved).
**Open world (same as R-OP-OVERLOAD):** Home(T) may export any number of
`toBool` overloads; resolution unifies the sole `of` parameter with T (codegen
mangles `toBool`, `toBool$1`, …). Authors enable a type for boolean contexts by
exporting `toBool(of: T): Bool` from T's module — no Rust catalog of types.
Language `Bool` has identity `toBool` without import (`std/bool`). Ambient
`Option` may use `std/option.toBool` without an import (R-STD-INTRINSIC).
Result of `&&` / `||` / `!` is always `Bool`.

**Negative space.** No `addU8`-style name protocols. `??` / pipes stay
language-level for now.

## R-DICT-LITERAL — dict map sugar (2026-07-24)

**Parse** separates identifier fields from expression keys. **Typing:**
**untyped braces are always Record** (when keys are compile-time literals);
**Dict requires a type annotation**. Empty `{}` with no annotation is an error.

| Surface | Untyped (`let a = …`) | With `Dict` annotation |
|---------|----------------------|-------------------------|
| `{ a: 1 }` | Record | Error (use expression keys) |
| `{ "a": 1, "b": 2 }` | **Record** | **Dict** |
| `{ 1: "x" }` | **Record** (field `"1"`) | Dict |
| `{ true: 0 }` | **Record** (field `"true"`) | Dict |
| `{}` | **Type error** | **Empty dict only** |

Empty **records** (value or type `{}`) are banned. The only legal empty map
is empty **Dict**.

```ono
let a = { "a": "123", "b": "123we" }   // Record
let b = { 1: "x" }                     // Record; access via b[1] / record.get
let d: Dict<String, String> = { "a": "1" }  // Dict — annotation required
// let e = {}                          // error — not a record
// type Empty = {}                     // error — empty record type banned
let empty: Dict<String, Int> = {}      // ok — empty Dict
```

Rules:
- Untyped non-empty expression-key map → Record if every key is a **literal**
  (string / int / bool); field name is the key’s spelling.
- Non-literal keys without `Dict` annotation → type error.
- Dict only when expected type is `Dict` (including empty `{}` with Dict type).
- Empty `{}` → empty Dict only when annotated `Dict<…>`; never an empty record.
- Empty record **type** `{}` is a type error.
- Index sugar `d[k]` → `dict.get` / record dynamic get remains (R-RECORD-INDEX).

## R-RECORD-VALUE-ONLY — anonymous records are values, never types (2026-07-24)

**Law:** `{ … }` may appear only as a **value** (literal). It must never appear
as a **type expression** (parameters, returns, annotations, type-decl fields,
`Option<{…}>`, etc.).

| Form | Rule |
|------|------|
| `let p = { x: 1 }` (value, incl. private module-level) | **OK** — inferred `Type::Record` |
| `let p: { x: Int } = …` | **E0632** — written record type |
| `function f(p: { x: Int })` / `(): { x: Int }` | **E0632** |
| `Option<{ x: Int }>` / `Result<{…}, E>` | **E0632** |
| `List<{…}>` / Dict·Set of records | **E0632** (R2 + value-only) |
| `export let p = { x: 1 }` | **E0632** — public API seal |
| Named shape `type Point = Point(x: Int)` | **OK** — use for signatures |

Checker: `resolve_type` rejects `TypeExprKind::Record` with
“anonymous records cannot be used as types”. Export seal still rejects
exported bindings whose **inferred** type contains an anonymous record.

```ono
// OK
let digits = { "0": 0, "1": 1 }
export function digitValue(ch: String): Option<Int> {
  return digits[ch]
}

type Point = Point(x: Int, y: Int)
export function origin(unused: Int): Point {
  return Point(x: 0, y: 0)
}

// E0632
function bad(p: { x: Int }): Int { return p.x }
export let leak = { x: 1 }
```

Lookup tables in `lib/std/url/percent.ono` are private module record **values**.

Supersedes the weaker “private rest + export seal only” reading of R3: the
primary law is **value vs type**, not flow vs rest.

## R-RECORD-INDEX — dynamic record keys + `[]` (2026-07-24)

Records stay **immutable, compile-time shapes** with static access (`r.port`).
Runtime keys already exist on the frozen object; the language now exposes them:

```ono
import "ono:record"

let r = { a: 1, b: 2 }
record.has(of: r, key: "a")     // Bool — own property
record.get(of: r, key: k)       // Option<Int> when all fields share Int
r[k]                            // sugar for get → Option<_>
```

**`get` / `[]` typing:** key is **`String` or any integer-family type**
(`Int`, `UInt`, `U8`, `U16`, `U32`, `I32`, or an abstract over one of those).
Integers are **stringified** for property lookup (runtime object keys are
strings). Value is `Option<V>` only when every field type unifies to a single
`V` (homogeneous records). Heterogeneous fields → type error; use static
`.field` or `Dict<K, V>`. Empty record → `Option` of a free var (always `None`
at runtime). Not `Bool` / `Float` as record keys.

**`[]` also works on `Dict`:** `d[k]` → `dict.get(of: d, key: k)` → `Option<V>`
with key type `K`.

**Not unified with Dict.** Records = fixed labels; Dict = open maps. Shape ADTs
are not records for dynamic get (use fields / match).

Package: `ono:record` (`lib/std/record.ono` + shim). Index sugar does not
require an import (codegen pulls `std/record` / `std/dict` as needed).

## R-ARITH-RESULT — numeric arithmetic yields `Result` (2026-07-24)

All numeric `+ - * / %` and non-literal unary `-` type as
`Result<Ok, ArithError>` where `ArithError = | Overflow | DivisionByZero`
(language ambient; also exported from `ono:core`).

**Ok type** is the least upper bound of the operand types:

| Operands | Ok |
|----------|-----|
| `U8` op `U8` | `U8` |
| `U16` op `U16` | `U16` |
| `U32` op `U32` | `U32` |
| `I32` op `I32` | `I32` |
| fixed-width different sizes | larger width (`U8`+`U16`→`U16`) |
| `U32` op `I32` | `Int` (signedness) |
| any integer-family + `Int` | `Int` |
| `UInt` op `UInt` | `UInt` |
| `Float` op `Float` | `Float` |

No cross-lane mix (`UInt`/`Float` with fixed-width/`Int`) without an explicit
conversion. String `+` remains concatenation → `String` (not `Result`).

```ono
let a: U8 = 10
let b: U8 = 255
let c: Result<U8, ArithError> = a + b       // Ok stays U8; 10+255 → Err(Overflow)

let d = 300                                  // Int
let e: Result<Int, ArithError> = b + d       // lub is Int
// let f: Result<U8, ArithError> = b + d     // type error — Ok must be Int

let q = try a / b                            // in a Result-returning function
```

Literal shapes (`42`, `-42`, `1.5`) stay bare numbers (unary `-` on a numeric
literal is not `Result`). Runtime checks the Ok domain (fixed-width bounds or
safe-integer / finite float); failures are `Err`, not panics.

Division by zero is **data** (`Err(DivisionByZero)`) when the divisor is not
statically known to be zero. A **proven-zero** divisor (literal `0` / `0.0`, or
a binding with path fact `Zero` from `x == 0` / `x != 0`) is **E0413** — the
operation is dead certainty of `Err(DivisionByZero)`. Unknown and proven-nonzero
divisors stay `Result` (no obligation to prove nonzero).

## R-ADT-SUBSET — constructor subsets of an ADT (2026-07-26)

Name a **non-empty subset** of an existing ADT's constructors as a new type.
May be declared **outside** the parent's home module (only visibility-gated).

```ono
type HttpMethod = Get | Head | Post | Delete | Connect | Patch

// Anywhere `HttpMethod` and the listed ctors are visible:
type CacheableHttp = { Get, Head } of HttpMethod

// Composition (local siblings) stays a normal ADT:
type CacheableMethod =
  | Http(CacheableHttp)
  | Purge
  | Cached(Bytes)
```

| Rule | Detail |
|------|--------|
| Syntax | `type Name = { Ctor, … } of Parent` (`of` is contextual, like `from`) |
| Parent | Monomorphic ADT (generics deferred) |
| Ctors | Must be constructors of the parent; no duplicates; non-empty |
| Representation | Same tags/payloads as the parent (no wrapper) |
| Subtyping | Subset ≤ parent; subset ≤ subset′ iff tags ⊆ |
| Intro | Parent ctors in the allowed set inhabit the subset (e.g. `Get` as `CacheableHttp`) |
| Exhaust | Relative to the listed constructors only |
| Decl order | Parent ADT before subset; subset before uses in later ADT fields |

Does **not** invent freestanding anonymous unions: every subset is **of** a named parent.

## R-MATCH-RESIDUAL — catch-all typed as remaining constructors (2026-07-26)

After prior **unguarded** match arms fully cover some constructors of a finite
ADT (or of a declared subset / residual ctor-set), later patterns bind against
the **residual** constructor set:

```ono
type HttpMethod = Get | Head | Post | Delete

function f(m: HttpMethod): { Post, Delete } of HttpMethod {
  return match m {
    Get => Post,
    Head => Delete,
    other => other,   // other : { Post, Delete } of HttpMethod  (≥ 2 remaining)
  }
}
```

| Rule | Detail |
|------|--------|
| Source | Prior unguarded arms only (guards do not eliminate constructors) |
| Representation | Structural `CtorSet` — always **of** a named parent (same family as R-ADT-SUBSET) |
| Subtyping | Residual ≤ parent ADT; residual ≤ declared subset iff tags ⊆ |
| Full coverage | Residual empty → `Never` (arm is already redundant / E0802) |
| No elimination | Residual equals full set → keep original scrutinee type |
| **Singleton residual** | Only **one** ctor left → catch-all (`_`, bare bind) is **E0807**; write the ctor explicitly |
| Option / Result catch-all | Sole remaining payload ctor would be singleton residual → **E0807** (use `Some(x)` / `Ok(x)` / `Err(e)`) |
| Nested match | Residual can be matched; exhaustiveness is relative to remaining ctors |
| Or-patterns | `Get \| Head` eliminates both before a later catch-all |

Display: `{ Post, Delete } of HttpMethod`. Not a freestanding untagged union.


## R-FLOW-REFINE — path facts + payload narrowing (2026-07-26)

Control-flow path facts on local bindings (`if` / `else` / ternary / `match`
arms when the scrutinee is a simple variable):

| Fact | From | Effect |
|------|------|--------|
| `Zero` / `NonZero` | `x == 0`, `x != 0` (and float `0.0`) | `/` `%` → E0413 if proven zero |
| Payload `T` | bare `opt` (`Option` `toBool`), `opt != None` / `opt == None`, `!opt`, match arm `Some`/`Ok`/`Err`/user payload ctor | binding typed as `T`; codegen emits `.value` at uses |

```ono
function f(o: Option<Int>, b: Int): Int {
  if (o) { return o }          // o : Int in then
  if (b != 0) { return try 1 / b }
  // return 1 / 0              // E0413
  return match o | Some(_) => o | None => 0
}
```

**Statement residual (fall-through):** after a statement-`if`, path facts that
hold on every fall-through path are kept for later statements in the same block:

| Shape | Residual |
|-------|----------|
| `if (c) { return … }` (no else, then exits) | `on_false` of `c` |
| then exits, else may fall through | `on_false` (+ else residual) |
| else exits, then may fall through | `on_true` (+ then residual) |
| both may fall through | meet of both paths |
| both always exit | none |

Stacked early-exit `if`s accumulate (e.g. two `== None` guards refine both
bindings for the rest of the function).

Not refined: callback parameters, non-var conditions, shape-ctor whole values,
or anonymous unions. Match still binds pattern payloads; scrutinee narrowing is
additive for simple-var scrutinees.

## R-FLOW-DEAD — ban proven-constant conditions (2026-07-26)

A condition of `if` / `else if` / ternary that is **statically always true or
always false** on the current path is **E0805**. Knowledge is a single
**`ConstValue` tree** (comparable constants), not Bool-only:

| `ConstValue` | Examples |
|--------------|----------|
| Bool / Int / Float / String / void | `true`, `5`, `1.0`, `"hi"`, `void` |
| Ctor | `None`, `Some(1)`, `Ok(…)`, user nullary/payload ctors with const args |
| Record / List | `{ x: 1 }`, `[1, 2]` when every field/elem is const |

Sources:

| Source | Example |
|--------|---------|
| Literal / ctor tree as condition | `if (true)`, `if (false)` |
| `let x = <const>` | `let a = 5` then `if (a == 5)` / `if (a == 6)` |
| Path equality | after `if (a == 5)` then `if (a == 6)` |
| Path Int Zero/NonZero | after `if (b == 0)` then `if (b != 0)` |
| Option truthiness | `let o = None` then `if (o)` |

```ono
let a = 5
// if (a == 5) { … }   // E0805 always true
// if (a == 6) { … }   // E0805 always false

let s = "hi"
// if (s == "hi") { … } // E0805

let o = None
// if (o) { … }         // E0805 always false

function f(n: Int): Int {
  if (n == 5) { return 1 }  // OK — parameter is not const
  return 0
}
```

### Path keys (fields / indices)

Facts and constants are keyed by **access paths**, not only bare names:

| Path | Example |
|------|---------|
| Var | `a` |
| Field | `r.x`, `wrap.o` |
| Index | `xs[0]`, `d["k"]` (const keys); `xs[i]` when `i` is a path (collapses to const key once `i` is known) |

```ono
type Rec = Rec(x: Int)
function f(r: Rec): Int {
  if (r.x == 5) {
    // if (r.x == 6) { … }  // E0805
    return 2
  }
  return 0
}
```

### Also covered

| Feature | Behavior |
|---------|----------|
| Relational ops | `a < 5` etc. when both sides const → E0805 |
| `NotEqual` | after `a != 5`, `a == 5` is E0805 |
| Arith fold | `let a = 2 + 3` then `a == 5` → E0805 (checked int/float ops) |
| `&&` / `\|\|` | RHS facts under short-circuit path; limited false/true split |
| Match guards | E0805 on always-true/false guards; guard-true facts refine body |
| Const scrutinee | impossible arm → **E0806** (not E0802); pattern binds get consts |
| Option fields | `if (r.o)` narrows `r.o` to payload (codegen `.value`) |
| Match scrutinee payload | **Option / Result only** — user ADTs keep the ADT type; use pattern binds |
| Numeric identity | `U8`/`U16`/…/`UInt` compare equal to same-magnitude `Int`; float uses IEEE `==` (`0.0 == -0.0`) |
| Dict const | `let d: Dict<String, Int> = { "a": 1 }` then `d["a"] == 1` → E0805 |
| `&&` / `\|\|` split | true of `A && B` = both true; false = meet of `(A false)` and `(A true ∧ B false)`; dual for `\|\|` |
| Custom `toBool` presence | ADT with **exactly** nullary + single-payload ctors and a home `toBool` → true branch payload-narrows like Option |

**E0802 vs E0805 vs E0806**

| Code | When |
|------|------|
| E0802 | Arm covered by **earlier patterns** (exhaustiveness redundancy) |
| E0805 | `if` / ternary / **guard** condition always true or false |
| E0806 | Arm can never match because the **scrutinee is a known constant** |

Payload smart-cast of the scrutinee binding applies only to `Option` / `Result`
(not arbitrary ADTs like `Path`), so `match path { PathOpaque(_) => path }` still
types `path` as `Path`.

Does **not** ban: non-constant parameters, results of calls without binding,
abstract/host values, callback-parameter CFA, non-const indices, or full
boolean SAT.


## R-STD-SURFACE — portable std honesty (2026-07-24)

Follow-ups after private fields / pure collections:

| Item | Rule |
|------|------|
| `dict.Entry` | **Not exported** — package-private rep |
| `ono:core` | Shared `OutOfRange`, `Ordering`, `Filter` (`Keep`/`Drop`), `DecodeError` |
| `list.filter` | `(T) => Filter` — keep/drop only, no map-as-filter |
| `list.sort` / `string.compare` | `Ordering`, not sentinel `Int` (int ordering is `<` / `>` / `==`) |
| `bytes.get` | `Option<U8>` |
| `float.fromHost` | Takes `JsNumber` (host brand), not `Float` |
| codec errors | Shared `DecodeError` / `EncodeError` from `ono:core` |
| `schema.shape` | Compiler proves exact field names and result types against its named target |

`Schema<T>` and `Field<T>` are ordinary Ono closure values. The existing
`schema.shape` checker lowering specializes heterogeneous named fields into
typed closures; its reserved helpers remain private to source programs. JSON
parsing/writing is a narrow target boundary over `json_value.Value`, and schema
execution has an explicit 256-level structured-error bound on both decode and
encode.

## R-PRIVATE-FIELD — private shape fields (2026-07-24)

Shape constructors may mark fields `private`:

```ono
export type Set<T> = Set(private items: List<T>)
```

| Who | `.items` | `Set(items: …)` | `match … { Set(items) => … }` |
|-----|----------|-----------------|--------------------------------|
| Defining module | yes | yes | yes |
| Outside | **E0634** | **E0634** | **E0634** |

Rules:

1. A constructor with **any** private field is not usable outside its defining
   module (the type may still be exported). Qualified construction, named
   constructor imports, and constructor patterns all report **E0634**. Outside
   code uses the package API only.
2. Private field access and private field patterns are allowed **only** in the
   defining module (`home_module`).
3. Public fields on the same shape remain visible outside (if the ctor is
   exported — which requires **no** private fields on that ctor).
4. Privacy is semantic module metadata, not parser trivia: the AST, formatter,
   module graph, checker, and editor overview must all preserve it.

POSIX authority uses module-private host brands inside these private fields
(`FileDescriptor`, `StreamDescriptor`, and `ProcessIdentity`), never `Int`.
The trusted runtime may erase a brand to a platform scalar at the ABI boundary;
ordinary Ono code cannot manufacture that scalar into authority. Validated
scalar values such as timeouts and copyable observations such as `ProcessId`
remain private scalar wrappers because they do not grant access to a host
resource.

This is how `ono:set` / `ono:dict` hide representation while staying pure Ono.


## R-FLOAT-FINITE — `Float` is finite only (2026-07-24)

`Float` is a **language type** meaning a **finite** IEEE-754 value (no NaN, no
±Infinity).

| Form | Status |
|------|--------|
| `1.5`, `0.0`, `1e-9` | `Float` (lexer rejects overflow-to-Infinity) |
| `1`, `42` as `Float` | **No** — Int and Float do not coerce; use `int.toFloat` |
| `float.nan` / `float.infinity` as `Float` | **Removed** — not inhabitants of `Float` |
| Host/JSON numbers | `float.fromHost` / schema codec → `Result` / error if non-finite |

Non-finite host values are `NonFinite` (`NaN` \| `PosInfinity` \| `NegInfinity`)
via `ono:float`, not `Float`.


## R-NO-TYPE-EQ — No `type A = B` to another type (2026-07-22)

**Law:** A type declaration must not define `A` as an **equation to a different
type** (`type UserId = Int`, `type Flag = Bool`, `type Conn = ConnBrand`).

| Form | Status |
|------|--------|
| ADT variants | **OK** — `type Method = \| Get \| Post \| Other(name: String)` |
| Single-ctor holder | **OK** — `type UserId = UserId(val: Int)` (named fields) |
| Self-brand | **OK** — `type Bytes = Bytes`, `type Conn = Conn` (host opaque) |
| Equation to another type | **E0633** — banned |

Hold a value under a new name with an ADT field, not an abstract equation.
Self-brands remain for host values with no Ono structure (sockets, `Bytes`).

## R-NO-DONE — No ambient empty-success *token* for programs (2026-07-22; refined R-VOID)

There is **no** soft unit token such as `Done` / `done()` / `Nil` forced as the
default return currency of `main` / tests.

- **`main` / `test`:** prefer a **domain-meaningful** success payload
  (`Ok("listening")`, …), not only `Ok(void)` by convention.
  (pass-through), else `Bool`.
- **Domain tokens stay module-local** when an effect needs a named proof of
  progress (`Logged`, `Written`, `Handled`, `timer.Cancelled`, …).
- **Unit for empty success is `void` (R-VOID)** — not a fake `Int` / `Ok(0)`.

## R-VOID — Keyword unit type and value (2026-07-22)

**`void`** is a reserved keyword for both the **unit type** and its **sole value**.

| Form | Meaning |
|------|---------|
| Type annotation `void` | Empty success / no payload |
| Expression `void` | The only value of type `void` |
| Pattern `void` | Matches that value |
| `Result<void, E>` | Fallible gate: ok with nothing, or `Err(E)` |
| `Ok(void)` | Empty success |

Rules:

- **Not** a pure proposition (R-NO-PROP still bans bare `Bool` returns only).
- Prefer `Result<void, E>` + `?` for validators that produce no data — do **not**
  invent `Ok(0)` / dummy `Int`.
- When success **has** data, return `Result<T, E>` with real `T`.
- Codegen emits JS `null` for the `void` value (inside `Ok` / as a standalone
  literal); it is not an open-ended null hole for other Ono types.
- Do not use `Option<void>` as a bool substitute.

```ono
function rejectTe(headers: List<Header>): Result<void, ParseError> {
  return match getHeader(headers, name: "transfer-encoding")
    | Some(_) => Err(NotImplemented(message: "…\n"))
    | None => Ok(void)
}

function finish(...): Result<Request, ParseError> {
  rejectTe(headers)?
  // …
  return Ok(Request(…))
}
```


## R-NO-NULLARY-FN — Parameter-less functions are values (2026-07-22)

A `function` with **zero parameters** is illegal (**E0411**), except:

- **`export function main`** (entry point; may be nullary)
- **`extern` signatures** (host APIs may be nullary)

Ono has no app-side mutable state; a nullary pure function is a constant.
Write a module-level `let` instead:

```ono
// banned
function routeOptions(): Response { return Response(…) }

// required
let routeOptions: Response = Response(…)
```

Calls become value uses: `routeOptions` not `routeOptions()`.

## R-IF-TOTAL-VALUE — Incomplete `if` is statement-only (2026-07-22)

**Law**

- An `if` used as a **value** (let RHS, `return`/`produce` operand, call
  argument, bare match-arm expression, …) **must** end with a final `else`
  (full `else if` … `else` chain). Both sides share type `T`.
- An `if` **without** a final `else` is legal only as a **statement** (block
  item whose result is discarded) when the then-branch **always exits**
  (`return` / `produce` / `panic`). Typed `Never`; false falls through.
- Binding or returning an incomplete `if` is a type error: the false path has
  **no value** (must not become JS `undefined`).

```text
// statement — OK
if (n > 8) { produce None }
produce Some(…)

// expression — must be total
let y = if (x < 0) { produce 0 } else { produce x }
let y = x < 0 ? 0 : x

// illegal
let y = if (x < 0) { produce 0 }
return if (x < 0) { produce 0 }
```

**Error:** E0401. **Companion:** R-FMT-EARLY-RETURN, R-PRODUCE, R-TERNARY.

## R-FMT-EARLY-RETURN — Elide `else` when both arms always exit (2026-07-22)

**Law:** In **statement position**, if both sides of `if`/`else` (or a full
`else if` chain) **always exit** (`return` / `produce` / `panic`, or `match`/`if`
whose every path does), the formatter drops `else` and sequences the else body
after a then-only `if`. Statement position includes bare `if` and **`produce if`**
(outer `produce` unwrapped — see R-FMT-EARLY-RETURN + produce).

```text
if (c) { return A } else { return B }       →  if (c) { return A }  ;  return B
if (c) { return A } else { match … { … } }  →  if (c) { return A }  ;  match …
if (c) { return A } else { let x = …; return x }  →  if (c) { return A }  ;  let …; return …
produce if (c) { produce A } else { produce B }  →  if (c) { produce A }  ;  produce B
```

**Always-exits analysis** (single implementation in `ast`):

| Form | Always exits? |
|------|----------------|
| `return` / `panic` | yes |
| `match` | yes iff every arm body always exits |
| `if` / `else if` / `else` | yes iff **every** arm always exits |
| `if (c) { return x }` **no else** | **no** (false falls through) |
| block | yes iff every path through items eventually exits |

**Companion:** R-ALIGN-4 — `if` without `else` typechecks only when then is `Never`.

**Not applied** in expression position (e.g. `let y = if … else …` stays one `if`).

### Blank line after early-exit incomplete `if` (2026-07-22)

After a **statement** incomplete `if` whose then always exits (`return` /
`produce` / `panic`), insert a **blank line** before the next sibling
statement in the same block (false path continues). Same after a flattened
early-return then before the sequenced else body.

```text
if (c) {
  produce Kill
}

let x = …
if (d) {
  produce NeedMore
}

produce Message(…)
```

Does not invent blanks after the final item of a block.

### Blank line before bare exit statements (R-FMT-EXIT-BLANK, 2026-07-24)

When a block item is a **bare** `return` / `produce` / `panic` (the whole
item, not nested under `if`/`match`), insert a **blank line** above it only
when **more than one** statement sits above it in the same contiguous run —
i.e. counting back through previous items until the start of the block or an
early-exit incomplete `if` (which already owns a blank after it). A single
statement then exit stays tight.

```text
// two+ lets above → blank before return
let conn = …
let statusLine = …
let extras = formatExtraHeaders(…)

return statusLine + dateLine + … + response.body
```

```text
// only one statement above → no blank
let x = 1
return x
```

Source blank lines immediately before a bare exit are **layout-owned**: the
formatter drops them and re-inserts only when the rule above requires a blank
(so a prior over-eager invent or hand blank does not stick).

```text
if (n > 8) {
  produce None
}

// one statement after early-exit blank → no extra blank before produce
produce Some(…)
```

## R-PRODUCE — Expression blocks yield values only via `produce` (2026-07-22)

**Law**

- A **function / test body** yields its result only with **`return e`** (and
  may exit via `panic` / `?`).
- A **value region** yields a value **only** with **`produce e`**. Bare last
  expressions are **not** block results. Value regions are:
  - match-arm `{ … }` braces,
  - standalone `{ … }` used as a value,
  - arms of a **value** `if` / `else` (total `if` used as an expression).
- **`produce` is illegal** outside a value region (including bare function
  bodies — use `return`).
- **`return` is illegal** inside a value region (R-RETURN-VALUE-REGION) —
  including nested statement-`if` braces inside a value region (B1 is
  transparent for `produce`, not a loophole for `return`). Use `produce`.
- Intermediate steps in a block (lets, calls, nested control) need not
  produce; only paths that supply the block’s value do.
- Bare match arms without braces remain ordinary expressions (no `produce`).
- `panic` / `produce` give local type `Never` in value regions; `return` is
  only a function/test exit (also `Never` there).

### R-RETURN-VALUE-REGION — No `return` in value regions (2026-07-22)

**Law:** `return` may appear only in a **function** or **test** body (including
statement-position early-exit `if` at that level). It must not appear in:

- multi-op match arms / bare match arms (also R-MATCH-NO-RETURN),
- standalone `{ … }` used as a value,
- value-`if` / `else` arms (`let y = if …`, `return if …`, …).

**Why:** value regions compile as nested JS scopes (often IIFEs); a nested
`return` would not leave the Ono function. Forcing `produce` keeps type and
runtime aligned.

```text
// illegal
let y = if (c) { return 0 } else { produce 1 }
let y = { return 0 }

// ok
let y = if (c) { produce 0 } else { produce 1 }
function f(x: Int): Int {
  if (x < 0) { return 0 }
  return x
}
```

**Error:** E0841.

### B1 — Statement-`if` braces are transparent (2026-07-22)

**Law:** Braces of a **statement** `if` / `else` (block item; result discarded)
are **not** value regions. A `produce` inside them targets the **enclosing**
value region (same level and type as a `produce` written after the `if`).

```text
Some(n) => {
  if (n > 8) { produce None }   // leaves the arm with None
  if (n < 8) { produce … }      // same arm
  produce Some(…)               // same arm
}
```

All three `produce`s unify with the arm type. Nested statement-`if` depth does
not create a new produce frame (fixes the hole where `produce "no"` could
typecheck in an `Int` arm).

**Contrast — value `if`:** arms **are** value regions; each arm’s `produce`
feeds the `if` expression’s type, not an outer multi-op arm.

```text
let y = if (x < 0) { produce 0 } else { produce x }  // produces feed y
```

**Companion:** R-IF-TOTAL-VALUE, R-FMT-EARLY-RETURN, document highlight
(sibling `produce`s share a value region; statement-`if` transparent).

**Error:** E0412.

### Path coverage — `Never` is not “always exits” (2026-07-22)

**Law:** Every path must leave:

- **Function / test body** → `return` or `panic` on **every** path
- **Value region** → `produce` (or `return`/`panic` where legal) on **every** path

**Do not** treat last-item type `Never` as path coverage. An incomplete
statement `if (c) { return/produce e }` is typed `Never` meaning **no rvalue**
(false falls through), not “this block is fully covered.”

Coverage uses the same analysis as R-FMT-EARLY-RETURN: `block_always_exits` /
`expr_always_exits`. Incomplete `if` without `else` does **not** always exit.

```text
// illegal — false path falls off
function f(x: Int): Int {
  if (x < 0) { return 0 }
}

// illegal — false path yields no arm value
n => {
  if (n < 0) { produce 0 }
}

// ok
function f(x: Int): Int {
  if (x < 0) { return 0 }
  return x
}

n => {
  if (n < 0) { produce 0 }
  produce n
}
```

**Errors:** E0841 (function/test), E0412 (value region).

## R-TERNARY — Conditional expression `cond ? then : else` (2026-07-22)

**Syntax:** `cond ? then_expr : else_expr`

**Semantics:**
- `cond` must be `Bool`.
- `then_expr` and `else_expr` must unify to the same type; that is the result type.
- Right-associative: `a ? b : c ? d : e` ≡ `a ? b : (c ? d : e)`.
- Precedence: looser than `||` / `&&` / arithmetic, tighter than pipes and postfix `?`
  (Pratt lbp 5, rbp 4).

**Historical note — postfix `?` (propagate) removed by R-TRY:**
- Shared token `?`.
- If `?` is followed by a token that can start an expression, the parser
  **speculatively** parses `then : else`. Success → ternary.
- If there is no `:`, the parse is **rewound** and `?` is treated as postfix
  propagate (so `e?(x)` still yields E0016 mid-expression propagation, not a
  failed ternary).
- `?.` and `??` remain separate tokens (optional field / coalesce).

**Not** a substitute for statement `if`/`else` with multi-step arms; those still
use braces + `produce`/`return` (R-PRODUCE / R-RETURN-REQUIRED).

## R-JSX — JSX desugar to `web:ui` (2026-07-26)

JSX is sugar for calls; **no new runtime AST kinds**.

| Surface | Desugars to |
|---------|-------------|
| `<div a="b">hi</div>` | `ui.el(…, children: [ui.text(of: "hi")])` |
| `<p>Hello ${name}</p>` | free text + bare splice (String→Text at check) |
| `<TodoItem title={t} />` | `todoItem(title: t)` — PascalCase → camelCase callee |
| `<>…</>` | `ui.frag(children: […])` |
| `${list.map(…)}` as sole child | used as the whole `children` list |

Rules:

- Requires `import "web:ui"` (binder `ui`) and `Prop` in scope (`import { Prop } from "web:ui"`).
- **Free text** on tags (see **R-JSX-TEXT** / **R-JSX-EMBED**). Child injection is
  **`${expr}` only** — bare `{expr}` is not a child hole (attrs still use `attr={expr}`).
- Attribute names may be hyphenated (`data-id`).
- Use HTML attribute names (`class`, `for` — not React's `className` / `htmlFor`).
- Attr values must be `String` (`Prop`). Int/bool *literals* coerce at desugar;
  expressions pass through (do not wrap in `inspect` — it JSON-quotes strings).
- Host tags are lowercase; components are PascalCase functions (camelCase after desugar).
- Tree type is the declared ADT `VNode` (not an untagged ReactNode union).

Companion package: `lib/std/ui.ono` (`el` / `text` / `frag` / `renderHtml` /
`startApp`).

**Formatter:** print reverses the desugar for `ui.el` / `ui.frag` / `ui.text`
(and `Prop` attr lists) so format keeps surface JSX. Hand-written `ui.el(…)`
calls that match the desugar shape are also printed as JSX (one style).

**JSX attribute names:** reserved keywords are legal as attr names so HTML
`type="text"` / `type="submit"` parse (keyword token → name string).

**Document shell:** `<!DOCTYPE html>` is not an element — prefix it as a string
and render the rest with JSX (`<html>…</html>`).

**Children / text (R-JSX lift):** free-text string chunks become `ui.text` at
desugar. `${expr}` holes stay bare: `String` → `Text` at check/codegen; `VNode`
/ `List<VNode>` pass through.

## R-JSX-TEXT — free text on host tags (2026-07-27)

Host tags and components accept free-form text children. Type arguments
(`List<Int>`, `f<>`) are not JSX: an identifier immediately before `<` keeps
ordinary `Lt` tokens.

### Surface

```ono
<h1>Ono todos</h1>
<p>Hello ${name}</p>
<li>
  <span class="mark">${mark}</span>
  <span class="title">${todo.title}</span>
</li>
<ul>${list.map(over: items, transform: row)}</ul>
```

| Piece | Rule |
|-------|------|
| Free text | Until `</`, nested `<tag`, or `${` (bare `{` is literal text) |
| Nested tags | `<` + name starts a nested element |
| `${expr}` | **Only** child-injection form (String→Text or VNode; `List` is E0850) |
| `{expr}` | **Not** a child hole — use `${expr}`; attrs still use `attr={expr}` |
| Escape | `\${` → literal `${` |
| Whitespace | Pure-whitespace text nodes between tags are **dropped** (format-stable) |
| Comparisons | `a < b` (space after `<`) is not a tag; ident before `<` is type args |

### Lexer

Free-text mode when `<` is not type-arg position. `Foo<>` / `f<>` empty type
args are not fragments (ident immediately before `<>`).

## R-JSX-EMBED — `<script>` / `<style>` raw free text + `${}` (2026-07-27)

Host tags **`script`** and **`style`** use a **raw** body so inline JS/CSS can
include Ono-illegal punctuation and nested-looking `<`.

```ono
<script type="module">
import { boot } from ${rawJsStringLiteral(of: entry)};
if (a < b) boot(${rawJsStringLiteral(of: root)});
</script>
```

| Piece | Rule |
|-------|------|
| Body text | Free-form until matching `</script>` / `</style>` |
| Injection | **`${onoExpr}` only** (bare `{` is host text in raw bodies) |
| Escape | `\${` → literal `${` |
| Strings/comments | String/comment-aware so `"</script>"` in quotes does not end the body |
| Whitespace | **Kept** (unlike normal tags) |
| Splice type | `String` → `Text`; use JS-string helpers for safe literals |

### Shared machinery

`JsxEmbedComplete` / `Head` / `Middle` / `Tail` tokens; desugar to `ui.el` +
`ui.text` / bare splices. Editor: inject `javascript` / `css` on script/style
bodies; Ono on `${…}`.

## R-PG-ONO — Postgres client in Ono (2026-07-27)

**Superseded by R-TARGETS-2.** This module depended on the removed Node TCP
transport and has been removed. A future database package needs a target-native
transport design before it can return.

Database access follows the same boundary as HTTP: **protocol in Ono, transport
in a thin platform package**.

| Layer | Location | Responsibility |
|-------|----------|----------------|
| TCP | `nodejs:net` (`connect`, `readBytes`, `writeBytes`) | Binary-safe socket only |
| Wire + SCRAM | `ono:postgres` | Startup, SCRAM-SHA-256, simple Query, row parse |
| Crypto primitives | `web:crypto` | SHA-256 / HMAC / PBKDF2 / random (not a DB SDK) |
| Bytes | `ono:bytes` | BE ints, buffers for framing |
| ORM | app / `orm.ono` | SQL text + bind + domain mapping |

**Not allowed:** wrapping `node-postgres` (or similar) as the driver and calling
that “the Postgres client.” That would put business protocol in JS.

**No JS pg client shim.** Do not add `postgres_shim.mjs`, row/JSON client
helpers in JS, or any host module that speaks the Postgres wire protocol or
owns query results. The only JS surface for DB connectivity is the existing
network connection abstraction (`nodejs:net` binary TCP). Row decode, SQL
binding, SCRAM, and framing live in Ono.

**Philosophy (apply everywhere):** JS shims are for true host I/O only
(sockets, filesystem, clock, OS crypto primitives, DOM, process env, file
watch). Anything that is a *protocol* or *domain algorithm* (HTTP framing,
Postgres wire, ORM, auth session logic, routing, HTML) is implemented in Ono.

`freeze` must not deep-freeze Node sockets or `Uint8Array` so `Client(conn, buf)`
ADTs remain usable.

## R-HTTP-CONTENT-LENGTH — UTF-8 octets (2026-07-26)

HTTP `Content-Length` is the body size in **bytes**. Ono `string.length` counts
**Unicode code points**. Non-ASCII responses (e.g. mjs with `…` in comments, or
HTML with em dash) were truncated when `Content-Length` used `string.length`.

**Request path:** when the socket is UTF-8 decoded, body framing uses
`string.utf8ByteLength` / `string.utf8Prefix` against CL octets (headers still
assumed ASCII so header code points == octets).

Use `string.utf8ByteLength` when setting `contentLength` on responses
(`http.ok`, error bodies, …).

## R-APP-RESUME — Resumable fullstack TEA (`web:app`) (2026-07-26)

Generic app framework inspired by [Qwik](https://qwik.dev/) **resumability**,
shaped by Ono laws (§9.2 no mutable Ono values; explicit boundaries).

### What “resume” means here

| Piece | Role |
|-------|------|
| Pure TEA | `initial` / `update` / `view` / `decode` — no framework mutability |
| Declarative events | `data-action` / `data-payload` (no handler closures to serialize) |
| SSR mount | `app.ssrRoot` / `ssrState` / `ssrBoot` / `ssrMount` as **VNodes** — no document shell |
| Client boot | `app.resume` → model from state blob (or `initial`); **skip first paint** when `data-ono-ssr="1"` and root has content |
| First interaction | `update` + paint; clear SSR marker |

Unlike Qwik, we do **not** serialize fine-grained QRLs or lazy-load closures:
listeners are pure data attributes; the only serialized app value is the **model**.
That matches Ono’s “invalid states unrepresentable” + immutable model better than
rehydrating closures.

**Document chrome is app-owned JSX.** Viewport, title, lang, styles, and layout
are not framework decisions — the app wraps `ssrMount` in a JSX document and
calls `ui.renderHtml` (DOCTYPE is the only string prefix; it is not an element).

`ui.renderHtml` treats `script` / `style` as raw-text elements (breakout-escape
only) so state JSON and boot JS round-trip. Tag/attr **names** are validated;
escape failures panic (never emit unescaped input). Resume **skip-first-paint**
only when the state blob decodes successfully — corrupt/missing state logs and
repaints from `initial` (no model/DOM desync).

### API (`lib/std/app.ono`)

- `encodeState` / `decodeState` — JSON of Ono runtime shapes (trust surface)
- `ssrRoot` / `ssrState` / `ssrBoot` / `ssrMount` — resume wire **VNodes**
- `resume(root, stateElementId, initial, view, update, decode)` — client entry
- `stateElementId` — default id for the state blob (`"ono-state"`)

`ui.startApp` remains CSR (always paints). Shim `skipFirstPaint` supports the
resume path.

### Example

`examples/todo` — `boot` → `app.resume`; `renderSsr` is JSX `<html>…` around
`app.ssrMount`.

## R-UI-APP — Elm-style browser apps (2026-07-26)

Interactive UI keeps Ono immutable (§9.2): **mutable model cell lives only in
the DOM shim** (`ui_dom_shim.mjs`). TEA step logic is Ono (`ui.applyDomEvent`:
wire kind → `UiEvent` → `decode` → `update`). The shim is DOM I/O only
(listeners, `innerHTML`, focus restore). App code supplies pure `view` /
`update` plus `decode: (UiEvent) => Option<Msg>`.

```ono
ui.startApp(
  root: "#app",
  initial: model,
  view: view,
  update: update,
  decode: decodeEvent,
)
```

Event wire protocol on rendered HTML (no handler props in JSX yet):

| DOM | `UiEvent` |
|-----|-----------|
| click `[data-action]` (not input/textarea) | `Click(action, payload)` |
| `input`/`textarea` `[data-action]` | `Input(action, payload, value)` |
| `form[data-action]` submit | `Submit(action, payload, value)` |

`data-payload` is optional (default `""`). Re-render is full `innerHTML` of the
root; focus + selection on the same `data-action` field are restored.

Companion: `int.fromString` for decoding integer payloads.

## R-UI-FINE — transactional signals + ordered Dict repetition (2026-08-04)

`web:reactive` and `ui.startFineGrained` supersede full-root painting for new
interactive applications. The original `startApp` remains for compatibility.

| Layer | Invariant |
|-------|-----------|
| State | One complete immutable `Store<Model>` is replaced atomically |
| Projection | `Signal<T>` records the concrete model paths read by its selector |
| Invalidation | Structural sharing and ordered-Dict deltas identify changed paths |
| Equality | Unchanged projected scalar values stop propagation |
| DOM | A binding owns exactly one text, attribute, or boolean-property sink |
| Repetition | Only ordered `Dict<K, V>` via `ui.each`; keys own retained DOM ranges |
| Resume | SSR DOM is structurally validated, subscribed, and retained in place |
| Failure | Invalid state/DOM logs and rebuilds; it never claims a false resume |

Dynamic `List` values are not valid JSX children (**E0850**). Positional lists
cannot encode stable row identity; permitting them would make an insertion or
removal silently invalidate following DOM. Static JSX children and fragments
remain structural. `list.map` remains a normal data operation, while repeated
UI uses `Dict` + `ui.each`.

`Dict` is insertion ordered and order participates in its value semantics.
Replacing an existing key preserves position; inserting a new key appends.
The web representation carries private direct-successor deltas so a one-key
replacement updates one row store without scanning or reconciling every row.
These deltas are an optimization only and are not serialized application data.

The DOM host batches sink writes in a microtask. It never invokes `view` after
mount/resume. Keyed rows invoke their renderer once when a key first appears;
retained keys keep their elements, focus, selection, host state, and binding
subscriptions across value changes and reordering.

## R-FMT-DICT-FROM — `dict.from(entries: [Entry…])` → `{ … }` (2026-07-27)

The expanded form that dict literals desugar to prints back as sugar:

```ono
dict.from(entries: [
  Entry(key: "Authorization", value: "Bearer " + token),
  Entry(key: "Accept", value: "application/json"),
])
// →
{
  "Authorization": "Bearer " + token,
  "Accept": "application/json",
}
```

```ono
dict.from(entries: [])
// →
{}
```

Rules:

- Callee is `«var».from` (module alias for `ono:dict`, usually `dict`).
- Exactly one labeled arg `entries:` whose value is a **list literal**.
- Every list element is `Entry(key: …, value: …)` (both labels required; order free).
- Empty list → `{}` (surface AST is empty **Record**; typed as Dict only with
  expected/`Dict` annotation — same as written `{}`, R-DICT-LITERAL).
- Non-empty → expression-key **DictLit** (`{ "k": v, … }`).
- Flat when it fits the line budget; otherwise multi-line with trailing commas.
- Comments inside the call span inhibit the rewrite.
- Span-erased gate: both trees elide via `elide_dict_from_to_lit_in_module`.

Typing follows **R-DICT-LITERAL**: untyped `{ "a": 1 }` is a **Record**; Dict
needs an expected type or annotation (`let d: Dict<String, Int> = { "a": 1 }`).
Prefer the sugar in typed positions (params, annotations, return checks).

## R-FMT-PIPE-CHAIN — Nested unary labeled calls → `|>` (2026-07-26)

Nested single-argument labeled calls rewrite to left-associative pipelines:

```ono
int.toString(of: string.length(of: html))
// →
html |> string.length |> int.toString
```

Rules:

- Each link is a `Call` with **exactly one** labeled argument (no bare/spread).
- Callee is a pipe-stage shape: `Var`, field chain (`m.f`), or `CtorName`.
- **Depth ≥ 2** (single-arg calls stay labeled: `int.toString(of: n)`).
- Stages print bare (no empty `()`): `string.length`, not `string.length()`.
- Under binary/`+` etc., the invented pipeline is parenthesized.
- Comments inside the call span inhibit the rewrite.
- Span-erased gate: both trees elide via `elide_unary_of_chain_to_pipe_in_module`.

Multi-arg calls (`string.slice(of: s, from: a, to: b)`) are not auto-piped
from nesting alone (first-param subject still needs an explicit `|>`).

## R-FMT-COND-ARM — Pure dual-`produce` conditionals → ternary (2026-07-24; extended 2026-07-26)

Total pure conditionals (both arms a single `produce` of a ternary-legal expr)
print as ternary when the flat form fits the line budget (100).

### Match-arm bodies

1. **Ternary** when both arms are pure single-`produce` and `pat => cond ? then : else` fits.
2. **Early-return produce block (form 3)** when:
   - pure dual-`produce` over budget, **or**
   - the arm body is an always-exit value-`if`/`else` that is **not** pure enough
     for ternary (e.g. then has `let` + `produce`):

   ```ono
   // pure over budget, or non-pure always-exit:
   pat => {
     if (cond) {
       let restCount = try countEmpty(parts: rest)
       produce 1 + restCount
     }

     produce countEmpty(parts: rest)
   },
   ```

3. **Full `if`/`else`** only when (1) and (2) do not apply (e.g. then does not
   always exit).

### Expression-position `if` (2026-07-26)

Same pure shape on a **value** `if` (let RHS, `return`/`produce` operand, call
arg, nested expression) also rewrites to ternary when it fits:

```ono
let q = if (url.query) { produce url.query } else { produce "" }
// →
let q = url.query ? url.query : ""
```

When over budget, keep the multi-line value-`if` (no form-3 invent outside
match arms). **Statement-position** `if` is unchanged (R-FMT-EARLY-RETURN still
flattens always-exit statement `if`/`else`).

Recognized pure shapes (including wrappers): dual-`produce` `if`/`else`, outer
`produce if` packaging, form-3 early-return blocks, and ternary itself.
Comments in the rewritten span inhibit the rewrite. Span-erased AST gate
normalizes these pure shapes to ternary so budget-dependent print still
compares equal.

Companion: R-TERNARY, R-FMT-EARLY-RETURN, R-PRODUCE.

## R-FMT-EARLY-RETURN + produce (2026-07-22)

`produce` is treated **identically to `return`** for early-return else-elision:

- `if_both_arms_always_exit` / `block_always_exits` count `produce e` as an exit.
- Formatter drops `else` when both arms always exit via `return` / `produce` / `panic`.
- Typecheck: `if` without `else` is allowed when the then-block always exits
  (including pure `produce`); the if is typed `Never` so following statements
  run only when the condition is false.

**Statement forms** (2026-07-22 completion):

- Bare `if (c) { … } else { … }` in a block — classic early-return flatten.
- `produce if (c) { … } else { … }` as a **block item** — the outer `produce` is
  only packaging around an always-exiting if (the shape R-PRODUCE encourages for
  multi-op arms). Unwrap `produce` and flatten like bare `if`:

```text
produce if (c) { produce A } else { produce B }
  →  if (c) { produce A }
     produce B
```

Expression-position `if` (e.g. `let y = if … else …`, or a bare match arm
without braces) is **not** rewritten.

## R-URLPATTERN-1 — Pure Ono URL Pattern Phase 1 (2026-07-22)

Implement a pure Ono subset of the [URL Pattern Standard](https://urlpattern.spec.whatwg.org/)
as `ono:urlpattern` (`lib/std/urlpattern.ono`). Spec snapshots live in `.context/urlpattern/`.

**In scope:** tokenize, part-list parse/match, constructor-string create, component
init, `exec` / `matchUrl` against `ono:url` parses. Matching uses an explicit part-list
matcher (spec allows non-RegExp matching when there are no custom regexp groups).

**Out of scope (Phase 1):** custom regexp groups (`PatternUnsupportedRegexp`), full ES
`v`/`vi` engine, complete Init relative-path matrix, IDNA in patterns.

Public API: `pattern.create`, `pattern.createFromInit`, `pattern.exec`,
`pattern.matchUrl`, `pattern.matchUrlString`, `pattern.regexpGroupCount`.

## R-ARG-PUN — Same-name call arguments may omit the label (2026-07-22)

At a **declared** call (function or shape constructor), a bare identifier is a
**pun** for a labeled argument whose label equals the identifier (§5.1):

```ono
// These are equivalent:
Token(ty: ty, index: t.index, value: value)
Token(ty, index: t.index, value)
```

- **Parse:** bare args are `Arg::Bare`; the checker maps a bare `Var(name)` to
  the parameter labeled `name`.
- **Format:** `label: name` where `name` is a bare variable equal to `label`
  prints as `name` (no trivia between label and value). Different names stay
  labeled (`ty: t`).
- **Not** record-literal field puns (records still require `field: expr`).

## R-RELEVANT — Named values must be used; `_` is the ignore form (2026-07-26)

Every **named** value binding (params, locals, pattern binds, non-export module
lets) must be **used ≥1** in its scope. Intent: unused named binds often hide
real bugs (dropped errors, ignored match payloads, dead steps).

### Ignoring a value: `_` (use sites only)

- Pattern **`_`** and list rest **`..._`** bind nothing and are exempt from
  R-RELEVANT (and from R-NO-REBIND). Nested forms like `Some(_)`, `Err(_)`,
  `[x, ..._]` are legal.
- **`let _ = e`** evaluates `e` for side effects / nested structure, but
  **does not count free variables in `e` as Relevant uses**. So `let _ = a`
  does **not** satisfy R-RELEVANT for `a` (no ignore-via-assign workaround).
  Multiple `let _ = …` in one scope are fine.
- **Definition sites cannot use `_` as a binder.** Function parameters, lambda
  parameters, extern parameters, type-constructor fields, and module-level
  names require a real lowercase identifier (extends R-M2-45). `_` is only a
  pattern / `let _` form at **use sites**. An unused named parameter is
  E0414 — rename the API or use the value.
- There is **no** `discard` keyword (removed 2026-07-26).

```ono
match list.find(of: items, item) {
  Some(_) => items,
  None => list.prepend(item, onto: items),
}

// Parameters are real names and must be used — drop unused API surface:
function generate(parts: List<Part>): Result<String, ArithError> {
  return generateFrom(parts, acc: "")
}
```

### Module surface

- Function **names** are treated as used (declarations / helpers).
- **Export** module lets are used (public API). Non-export module lets must be
  referenced (module-level `let _` is not a definition-site binder).

### Diagnostics

- **E0414** unused named binding — use the value, or ignore a match/let
  payload with `_` in a pattern (not `let _ = name`, and not a `_` parameter).
- **E0417** duplicate **named** binding in the same scope — see R-NO-REBIND
  (`_` pattern / `let _` exempt).


## R-NO-REBIND — One binding per name per scope (2026-07-26)

A **named** value may be bound **at most once** in a given scope frame
(function body, block, lambda, match arm). Same-scope rebind is **E0417**:

```ono
let a = "first"
let a = "second"   // E0417
```

**Exempt:** `_` (pattern or `let _ = e`) — not a real binding.

**Allowed:** shadowing an **outer** name by binding the same identifier in a
**nested** scope (new block, nested function, match arm).

**Not the same as** function overloading: multiple `function` declarations of
the same name remain legal when parameter type identities differ
(R-ARITH-OVERLOAD). Non-function values cannot “overload.”

**Rationale:** silent rebind made the first binding unreachable and hid
R-RELEVANT unused-binding bugs. Prefer a new name, `_`, or an explicit nested
scope.

**Error:** **E0417** — `duplicate binding \`name\``.

## R-NO-ASSERT — No `assert` keyword (2026-07-24)

The language keyword **`assert` is removed**. Checks that used to write
`assert cond` use an explicit control-flow form:

```ono
if (!cond) {
  panic("assertion failed")
}
```

Rationale: `assert` was sugar with a non-obvious result type (Bool / pass-through
on comparisons). Prefer explicit `if` + `panic` so failure paths and types are
obvious. Tests and demos migrated accordingly. Runtime helper `__ono.assert`
is also removed.

## R-RESULT-ERR — Result/AsyncResult error type is never a scalar (2026-07-24)

The error type parameter `E` of `Result<T, E>` and `AsyncResult<T, E>` must **not** be a
language scalar:

- banned: `Bool`, `Int`, `UInt`, `Float`, `String`, fixed-width integers, `void`
- allowed: domain ADTs (including nullary tokens), other named types, and open
  generics (`E` as a type parameter)

Rationale: scalar `Err` strings/ints encourage unstructured failure and hide
exhaustiveness; error ADTs make invalid states unrepresentable and match
stdlib patterns (`DecodeError`, `IoError`, `ArithError`).

Diagnostic: **E0416** at the `Result`/`AsyncResult` type application site.

## R-FMT-RESULT-TRY — Identity-Err Result matches format as `try` (2026-07-24)

When a statement is:

```ono
return match <scrutinee> {
  Ok(x) => <body>,
  Err(e) => Err(e),
}
```

(or the bar form / reverse arm order), and the `Err` arm only rewraps the same
binding, the formatter rewrites to:

```ono
let x = try <scrutinee>
// statements from <body>; final `produce Ok(…)` becomes `return Ok(…)`
```

Rationale: identity error arms are pure `?`/`try` noise; Prefer the prefix form
that encodes propagation without a two-arm match.

## R-LINEAR — `=T` marks linear types; values used exactly once (2026-08-03)

Ono gains **linear types**: values that must be consumed **exactly once** on
every control-flow path. Linearity is declared **once, on the type**, and the
`=` sigil is **mandatory, checker-verified surface syntax** everywhere the type
is written — it carries no semantics of its own and can never disagree with the
declaration.

```ono
type =File = File(fd: Int)

function open(path: String): Result<=File, IoError>
function close(file: =File): Result<void, IoError>

let =file = try io.open(path: p)
let =out = try io.writeAll(file: file, bytes: payload)   // consumes `file`
try io.close(file: out)
```

### Declaration and spelling

- `type =Name = …` declares a linear type. Its constructors produce linear
  values.
- Every type-position reference must be spelled `=Name`; bare `Name` is
  **E0418** (“linear type `File` must be written `=File`”). `=` on a
  non-linear type is also **E0418**. The sigil is derived and enforced in both
  directions — one source of truth (law 6), impossible to forget (law 1).
- **Containment:** a type declaration with a linear field must itself be
  declared linear (`type =Held = Held(file: =File)`); otherwise **E0418**.
- An ADT subset carries values of its parent, so a subset of a linear ADT is
  linear too and must be declared with `type =Subset = { … } of Parent`.
  Subset linearity is resolved to a fixed point, independent of declaration
  order and across chains of subsets.
- A generic application is linear iff any argument is: `Result<=File, IoError>`
  is itself linear — the obligation starts when `open` returns, not at unwrap.

### Bindings and consumption

- `let =x = e` is **required** when `e`'s type is linear and **forbidden**
  otherwise (**E0418**). Same for pattern binds: `Ok(=file) => …`.
- **Use sites are bare** (`io.close(file: file)`); with exactly-once there is
  no ambiguity about which use consumes.
- Consuming uses: passing to a `=T` parameter, returning, destructuring in a
  `match` / single-constructor bind (payload fields carry their own
  linearity), or `try`/single-match on a linear `Result`. Passing a linear
  value to a non-`=` parameter is E0418.
- **No weakening:** `_` patterns and `let _ = e` cannot discharge a linear
  value (**E0419**). Discard is an explicit consuming function in the type's
  API (law 4 — a silently dropped handle is a silent error).
- **Exactly once, per path:** a path that never consumes a linear binding is
  **E0419**; a second use on any path is **E0420**. All `match` arms must
  consume the same live linear set.
- Branch joins track reachability. `return`, `panic`, and calls returning
  `Never` end their path, so their killed ownership state is not compared with
  a continuing branch. Short-circuit operators (`&&`, `||`, `??`) and the
  optional pipe join the executed and skipped paths; consuming only on the
  conditional path is therefore rejected.
- A false match guard continues into later arms with the original scrutinee.
  Until Ono has ownership refinements for guarded fallthrough, a guard may not
  consume a linear value (**E0421**).
- **`try` is an early return:** at a `try`, every *other* live linear binding
  must already be consumed, else **E0419** (“`file` would leak on the `Err`
  path of this `try`”). A callee that consumed a resource owns its cleanup on
  its own error path.
- Reads thread state: consuming APIs return the live resource in `Ok`
  (`Result<=ReadOut, E>` carrying the file onward). R-NO-REBIND stands —
  threading uses fresh names.

### Keyword forms (`inspect` / `panic`)

- **`inspect(e)` is not a consumer.** It is a universal debug printer (spec
  §1072) on free values only. With no borrows in v1, a linear value cannot be
  *observed* without consuming it, so `inspect` on a linear operand is
  **E0421** (“cannot `inspect` a linear value — consume it with a function
  that takes `=File`”). Treating inspect as discharging the obligation would
  be implicit weakening through the back door — forbidden.
- **`panic(e)` diverges** (§7.4): the operand is evaluated (a linear operand
  is consumed), then the process aborts. No continuation path can leak a
  still-live linear, so panic is left as consuming + path-kill. Sound; not
  an inspect-shaped sink.

### Function values, shadowing, discarded temporaries

- **`TFun` values are never linear.** Declared functions may take linear
  parameters; the function value itself is unrestricted (called 0..n times).
  Lambdas with linear params are rejected separately (E0421). Lambda capture
  diagnostics use lexical free-variable analysis: an unrelated closure may be
  created while a resource is live, but a closure that actually refers to the
  resource is rejected.
- **Shadowing a still-live linear is E0419.** `lenvBind` replaces by name; a
  nested `let =x = …` while an outer `x` is still live would drop the outer
  obligation. Report before replace: “linear value `x` is not consumed
  (shadowed by a nested binding)”.
- **A discarded linear temporary in statement position is E0419.** Intermediate
  block statements discard their value; a linear result that is never bound
  (and so never tracked in the linear env) is rejected:
  “linear value is discarded without being consumed”. The last statement of a
  block is exempt — its value flows to the parent.

### Cross-module linear types

- Linearity is recognized **across module boundaries**. The module graph
  supplies exported linear type names (`type =File` with `export`) from
  `file:` dependencies into the importer's linear-name set; imported function
  protocols also contribute any `TENamed` carrying the surface `=` sigil.
  An importer that binds an imported linear value and fails to consume it is
  **E0419** the same as a same-module drop — enforcement must not silently
  disappear at the boundary (laws 4 and 5).
- Local `extern` declarations are also inserted into the type environment.
  Their declared parameter and return protocols therefore enforce ownership
  exactly like Ono-defined or imported functions; the host boundary never
  degrades a linear result to an unknown type.
- **Named type-import spelling:** a named type import of a linear type must be
  spelled `import { type =File }`. Bare `import { type File }` when `File` is
  linear is **E0418**; `=` on a free type in a type-import specifier is also
  **E0418**. Same both-directions discipline as every other type-position
  reference — the sigil is local, mandatory acknowledgment at the point where
  the importer takes on the imported API (law 1 / law 5). Value/ctor named
  imports do not take a surface `=`.
- Still forbidden (unchanged): module-level / `export` **lets** of linear type
  (importers can't share an exactly-once obligation on a value). Exporting the
  **type** itself is allowed and is how cross-module linear APIs are written.

### v1 restrictions (conscious cuts, all **E0421**)

- Linear type arguments only in `Result`/`AsyncResult` positions; `List<=T>`,
  `Dict<…, =T>`, and linear arguments to user generics are deferred until
  universe-polymorphic type parameters exist. Inferred list/dictionary
  literals containing a linear value are rejected as well, so inference cannot
  bypass the restriction.
- Projection (`value.field`, optional field access, or indexing) from a linear
  value is rejected. Without borrows or ownership-aware partial moves it could
  silently discard the unselected fields; destructure the complete value
  instead.
- Lambdas cannot capture linear bindings and cannot take linear parameters
  (a lambda is an unrestricted value called 0..n times). Declared functions
  are the only linear producers/consumers.
- No module-level or `export` lets of linear type (importers can't share an
  exactly-once obligation).
- `inspect` on a linear operand (see above).

### Parsing / formatting

- Token `<=` **splits into `<` `=`** where a generic argument list is open and
  a type is expected (`Result<=File` ≢ comparison), in the speculative style
  of R-TERNARY's `?` handling. `?.`, `??`, ternary unaffected.
- `let =x`, `Ok(=x)`: `=` immediately before a lowercase binder in let-head /
  pattern position is the linear-binder marker.
- Formatter prints `=` tight to the name (`=File`, `let =file`), never spaced.

### Relationship to existing rules

- R-RELEVANT (E0414) already forbids weakening for free bindings (`_` is
  explicit weakening); R-LINEAR removes contraction and the `_` escape for
  linear types. Free types are unchanged.
- **E0414 suppressed for linear bindings:** when a binding's type is linear
  (surface `=` binder, annotated linear type, or param/module let whose type
  is structurally linear), unused-binding **E0414** is not emitted. The more
  precise **E0419** (“linear value not consumed”) stands alone. E0414's help
  text advises `_`, which cannot discharge a linear value (itself E0419) —
  dual codes for one mistake plus wrong guidance violate law 4. Free unused
  bindings still get E0414 exactly as before.
- Purely static: no runtime representation; JS and LLVM backends unchanged.
- Checking is type-directed and runs with/after inference in `check.ono`,
  separate from the pre-type `checkRelevant` pass (which consults the linear
  name set only to suppress E0414).

**Errors:** **E0418** spelling/position mismatch (including named type-import
specifiers) · **E0419** linear value not consumed (dropped, `_`, live at
`try`, shadowed, or discarded temporary) · **E0420** linear value used more
than once · **E0421** linear type in unsupported position (v1), including
`inspect` on a linear operand.
