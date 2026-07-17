# M3 plan — formatter (`ono fmt`)

Deliverable (PLAN.md M3): `src/fmt.rs` producing THE canonical formatting
(§6.4 ono-spec.md:789-810; "There is exactly one way Ono code is
formatted" is PLAN.md:167's paraphrase — the spec's own grounding is §15,
ono-spec.md:1321: "formatter (one style; §6.4 law included; no options)"),
consuming the frozen AST + the post-doc-move trivia table +
the `SourceFile`, wired into `ono fmt` per the cli.rs exit contract, with
idempotence and semantic-preservation property tests. Everything here is
derived from ono-spec.md (draft 0.8), PLAN.md's M3 section, and DECISIONS.md;
spec-silent choices are proposed as rulings R-M3-1…19 (§6 below) and get
recorded in DECISIONS.md by the implementing agent as they land.

## 0. Grounding — inherited contracts the implementation must honor

- **R-M2-22 hard gate**: `ono fmt` on a file with ANY lex or parse
  diagnostics reports them (same renderer, same 20-per-file cap as `check`)
  and exits 1 — it NEVER rewrites the file. The parser DROPS failed
  constructs, so formatting a dirty file would delete user code (law 4).
- **Cooked vs raw**: `ExprKind::Str`, `TemplateText`, `Int`, `Float` carry
  cooked/parsed values. Every literal echo must come from SOURCE TEXT, never
  from the value (`"\u{41}"` must not become `"A"`; `1_000_000`, `0xFF`
  must survive). Hazard: R-M2-38 paren-erasure means a literal node's span
  may include enclosing parens (`(42)`), so span-slicing the node is NOT
  safe — the echo goes through the token stream (§2 below).
- **Trivia semantics**: `ParseOutput.trivia` has attached doc runs REMOVED;
  it holds `Comment`, unattached `DocComment` runs, and `BlankLine` entries.
  Attached docs live in each decl's `doc: Vec<DocLine>`; `DocLine.text` is
  the raw post-`///` slice, reprinted byte-for-byte (R-M2-19).
- **Reclassification invariants**: output must reparse to the same AST —
  record-vs-block first-token rule (§2.5, classifier `ident:`|`...`|`..`|`}`),
  the §2.4 continuation rule (breaks only where continuation or a Skip
  context re-joins), Ge-split (`List<Int> = …` needs the space), R-M2-16
  (`?` mid-expression needs parens).
- **Newline contract**: breaks inside `(` `[` confirmed-record `{…}`, match
  bodies, record-PATTERN braces, record-TYPE braces, generics, named-import
  lists, template holes are Skip contexts (the full normative list,
  DECISIONS.md:28-53 — the pattern/type braces are included, so wrapping a
  long pattern or record type is reparse-safe); block items and module
  decls are Keep (newline-terminated). The printer may only break where a
  Skip context or a continuation token re-joins.
- Zero external crates for the core; insta + proptest are dev-deps; corpus
  convention per DECISIONS.md.

## 1. The canonical style (complete definition)

Where §6.4 or a spec example shows a form, that form is law; everything else
is fixed by a ruling below. One style, no options (§15, ono-spec.md:1321).

### 1.1 Layout constants (R-M3-1)

- Indent: 2 spaces per level; never tabs.
- Line budget: **80 characters** (chars, not bytes — matching the
  renderer's char-counting convention). Why 80: the three §6.4 examples
  measure 56 / 110 / 81 chars when joined to one line, so every budget in
  56..=80 reproduces all three exactly as the spec shows them, while 100
  would JOIN the third example (ono-spec.md:803-805) that §6.4 displays
  wrapped — and "§6.4 examples are the law where shown" is PLAN.md:230's
  normative scope sentence (the 100 at PLAN.md:235 is explicitly a
  proposal to be recorded, not law). 80 is the unique simple threshold
  consistent with every §6.4-shown rendering (R-M3-1). End-of-line
  comments are excluded from the measurement (R-M3-8).
- Continuation indent (wrapped pipeline stages): +2 from the statement's
  base indent (§2.4/§6.4 examples, ono-spec.md:165-167, 798-806).
- No PRINTER-GENERATED trailing whitespace — scoped, not absolute:
  comment, doc, and template-interior text is echoed byte-for-byte
  (R-M2-19, R-M3-8/10), so a line may end in trailing spaces exactly when
  those bytes belong to echoed comment/doc/template content (`// note   `
  and a template line ending in spaces survive; the write gate's exact
  `(kind, text)` sequence then holds with no trim special-casing).
- The file ends with exactly one `\n` — EXCEPT the empty module (R-M3-1):
  a module with no items and no trivia formats to the EMPTY STRING (no
  newline is synthesized from nothing; a 0-byte file stays 0 bytes and
  never flaps to `"\n"`). A comments-only or unattached-doc-only file
  keeps its trivia followed by the single final `\n`. Line endings are
  always LF (a CRLF input therefore always rewrites). Template mechanics:
  the lexer cooks CRLF→LF inside template parts but `template_part_src`
  slices RAW source, so it normalizes raw `\r\n` inside part text to `\n`
  on echo (returning `Cow::Owned` on that path — §2.3) — provably
  AST-safe, the cooked value already normalizes identically on reparse
  (R-M3-10).
- Canonical output carries no UTF-8 BOM (R-M3-1): the lexer skips a
  leading BOM (DECISIONS.md:170) and the printer reconstructs from
  AST + trivia, so a BOM'd input always rewrites — a spec-silent
  canonicalization recorded explicitly (`bom_input` golden, T4).
- Recorded consequences of the 80-char budget (R-M3-1): §6.4's third
  example (ono-spec.md:803-805, 81 chars joined) stays WRAPPED exactly as
  the spec shows it — pinned by the `pipeline_at_81_chars` golden (T4).
  §4.4's 99-char illustrative one-liner (ono-spec.md:536) WRAPS — §4.4 is
  not the formatter-law section, and §6.4's second example shows the SAME
  pipeline wrapped, so §6.4 governs.

### 1.2 Spacing table

| Construct | Canonical form |
|---|---|
| label / field / annotation | `name: value` — no space before `:`, one after (§6.4 "label normalization") |
| binary ops, pipes, `=`, `=>`, `??` | one space each side: `a + b`, `x \|> f`, `(x) => x * 2` |
| unary `!`, `-` | tight: `!ok`, `-x` (a Neg-headed rendering never begins a NON-FIRST item line bare — §1.4 obligation, §2.4 ono-spec.md:179-181; a FIRST block item may begin `-` (R-M2-40), and wrapped Skip-context element lines are unrestricted) |
| `await`, `return`, `assert`, `as` | one space: `await t`, `p as name` |
| `panic`, `inspect` | call-like, tight: `panic("m")`, `inspect(v)` |
| `.`, `?.`, postfix `?` | tight: `user.name`, `emp?.manager`, `f(x)?` |
| commas | none before, one after (single-line); trailing per R-M3-2 |
| calls, lists | tight delimiters: `f(url: u)`, `[1, 2, 3]` |
| records (literal/pattern/type) | padded braces: `{ x: 1.0, ...p }`; empty is `{}` (§2.5) |
| single-line block | padded: `{ id }` (spec, ono-spec.md:349) |
| generics | tight `<`: `List<Int>`, `Task<Nil, String>`; `>>` nests safely (two `Gt` tokens); `>` before `=` always separated by the mandatory space around `=` (R-M2-20 pinned by test) |
| spreads / rest | tight: `...p`, `..u`, `[x, ...rest]` (R-M3-12) |
| imports | `import "p"` · `import "p" as name` · `import { type A, B } from "p"` (§11.1); the accepted EMPTY named list (R-M2-34, AST-distinct from the plain form) prints `import {} from "p"` — tight braces, matching the empty record `{}` |
| extern | `extern "./shim.js" {` + one member per line + `}`; member `function name as rename(a: T): R` (§12.2); empty block prints `extern "m" {}` |
| templates | tag adjacent to backtick; holes `${expr}` — no inner padding (R-M3-10) |
| doc comments | `///` + `DocLine.text` byte-for-byte, directly above the decl, above `export`/`async` |

### 1.3 Vertical structure

- Module: imports first, then decls, all in source order (nothing is ever
  reordered — import/module-let order is load order, §4.1/§11.1); one item
  per line (Keep-mode law).
- Blank lines (R-M3-3) — boundary-kind-conditional, ONE list (§3.3 rule 1
  implements exactly this): ITEM boundaries (between module decls/imports,
  block items, extern members, match arms, ADT constructor lines) keep at
  most ONE blank. NON-ITEM boundaries (between wrapped-list elements,
  pipeline stages) flush comments but DROP blanks — a legal blank between
  pipeline stages disappears. Blanks are dropped before every closing
  boundary (`}`/`]`/`)`/EOF) and when DIRECTLY ADJACENT to file start or
  an opening delimiter — but a blank that follows already-flushed
  comment/doc trivia at an open/file-start boundary SURVIVES (capped at
  one): it is an R-M2-23 attachment breaker, and deleting it would flip
  an unattached doc run into an attached one and fail the write gate.
- **Blocks** (R-M3-14): single-line `{ expr }` iff exactly one item AND the
  whole enclosing line fits AND no interior comment; otherwise multi-line,
  one item per line at +2. Applies uniformly to function/test bodies,
  if/else branches, match-arm block bodies (spec shows both:
  `export function toInt(id: UserId): Int { id }` ono-spec.md:349, and
  multi-line bodies everywhere else).
- **`if`/`else`**: condition always parenthesized (grammar). Single-line iff
  the entire if/else fits and each branch qualifies as a single-line block
  (ono-spec.md:473). Multi-line form: `if (c) {` / body / `} else {` /
  body / `}`; else-if chains stay flat: `} else if (c2) {` (PLAN.md M3).
- **`match`**: ALWAYS multi-line (no spec example shows one-line match):
  `match scrutinee {`, one arm per line at +2 as `pattern => body,` /
  `pattern if guard => body,` — comma after EVERY arm including the last
  (§4.5 example, ono-spec.md:558-563; consistent with R-M3-2).
- **ADTs** (R-M3-11): 2+ constructors ALWAYS print multi-line with leading
  `|` at +2 (`type Shape =` / `  | Circle(radius: Float)` / …, §2.4
  ono-spec.md:169-171; PLAN.md M3 "one ctor per line"). Single-constructor
  types stay inline: `type User = User(name: String, active: Bool)`
  (§3.3/§17); the field list wraps by budget like any comma list.
  Carve-out (R-M3-11): a single-NULLARY-constructor ADT keeps its leading
  `|` inline — `type X = | Free` — because dropping the `|` reparses as
  an abstract type per R-M2-5 (AST-unequal, write gate exit 2).
  Consequence, recorded: `type Plan = Free | Pro(seats: Int)`
  (ono-spec.md:285) reformats to the exploded form — the spec shows both
  renderings and the unconditional rule is the one PLAN.md names and the
  only one that never flaps on edits.
- **Pipelines** (§6.4 — the law): fit-based. If the whole statement fits,
  one line. Otherwise the subject stays on the first line and EVERY stage
  breaks onto its own line as `|> stage` / `|?> stage` at +2; a trailing
  `?` stays on the final stage's line. Stages that still overflow break
  inside their call parens (comma-list wrapping).
- **Comma lists** — the COMPLETE enumeration of AST comma-list positions,
  each assigned wrap-by-budget or never-wraps so no position is
  layout-undefined (R-M3-2). WRAP-BY-BUDGET: call args, record-literal
  fields, list elements, lambda/function/extern-member params, ADT ctor
  fields, record-type fields, named-import items, function-TYPE parameter
  lists (`(String, Int) => R`), constructor-pattern args, record-pattern
  fields, and list-pattern elements — pattern wrapping is reparse-safe
  because record-pattern braces, list `[`, and ctor `(` are parser Skip
  contexts (DECISIONS.md:28-53). Behavior: fit → single line, no trailing
  comma; overflow (or interior comment) → one element per line at +2,
  MANDATORY trailing comma, closer on its own line at base indent.
  NEVER-WRAPS: generic ARGUMENT lists and declaration generic-PARAMETER
  lists (`function f<T, U>`, `type Box<T>`) both stay single-line
  (R-M3-10). T7(b)'s unbreakable-forms exemption list matches this
  assignment exactly.
- **Function signatures**: `[export ][async ]function name[<T, U>](params): Ret {`
  — params wrap as a comma list when over budget, `): Ret {` closing line.
- **Binary/`??`/field chains never wrap** (§6.4: "field paths never wrap";
  only pipelines have a multi-line canonical form). A multi-line
  continuation-style binary chain in the input JOINS to one line even if
  over budget (R-M3-15) — UNLESS an operand is a forced-multi-line child
  (match, multi-item block), which embeds its newlines per R-M3-19; the
  chain itself still gains no break points of its own.
- **Forced-multi-line children embed** (R-M3-19): match is ALWAYS
  multi-line and a 2+-item block is always multi-line (its interior
  newlines are MANDATORY under the newline contract), yet both are legal
  inside template holes, parenthesized operands, and if-conditions — all
  Skip contexts, so embedding is reparse-safe by construction. Rule: the
  child's header stays in place on the current line (`${match v {`,
  `a + (match v {`, `if (match n {` — the if-condition's mandatory parens
  already delimit; no second layer is synthesized, §1.4); its interior
  lines print at the
  child's usual +2 steps from the statement's base indent; its closer
  sits where its own layout rule dictates; any enclosing `)` or hole `}`
  prints TIGHT immediately after the child's final token. Every
  single-line claim elsewhere (R-M3-10 holes, R-M3-15 joins, single-line
  if) is scoped to constructs WITHOUT such children.
- **Strings and templates never wrap**; template text (including raw
  newlines) is echoed verbatim from source EXCEPT raw `\r\n` inside a
  part normalizes to `\n` (matching the cooked value); budget-exempt.
  Holes print `${expr}` single-line unless the hole expr contains a
  forced-multi-line child, which embeds per R-M3-19 with the hole's `}`
  tight after the body's final token (R-M3-10).

### 1.4 Parenthesization is canonical (R-M3-6)

The AST has no paren node (R-M2-8/38). The printer re-derives parentheses
from the §4.3 precedence table (ono-spec.md:483-498): redundant input parens
are dropped, required parens are synthesized. Special obligations:

- `Propagate` is level 11 (looser than pipes): as an operand of anything
  tighter it MUST be parenthesized or the output violates R-M2-16 —
  `(e?) + 1`, `(e?)(x)`, `await (e?)`. A trailing `?` over a whole
  binding/pipeline prints bare (§4.3, ono-spec.md:503-509).
- `Propagate(Await(e))` prints `await e?` (≡ `(await e)?`, §8.3 corollary);
  `Await(Propagate(e))` prints `await (e?)`.
- Same-level associativity is SIDE-SENSITIVE (the general rule): a
  same-level RIGHT child of a left-associative operator needs parens —
  `a - (b - c)`, `a / (b / c)` — or bare output reparses left-nested; a
  same-level LEFT child of a right-associative operator needs parens —
  `??`: `(a ?? b) ?? c` (right child prints bare). The printer therefore
  carries the operand SIDE alongside the parent level (§2.3
  `expr(e, ctx, side)`) — a lone `Prec` cannot express these obligations.
- Nested `Propagate` needs parens: `Propagate(Propagate(e))` is legal
  (R-M2-16; built by the Pratt loop, src/parser/expr.rs:332-343), and
  tight `e??` max-munches to the `QuestionQuestion` token (src/lexer.rs) —
  a parse error. Print `(e?)?`.
- `Lambda`, `Return`, `Assert`, `Match`, `If` sit in the Lowest class
  (spec level 12) — `assert` parses a full `expr_bp(0)` operand
  (src/parser/expr.rs:611-618, R-M2-25), so `(assert a) && b` needs its
  parens or it reparses as `assert (a && b)`; as operands of tighter
  constructs they get parens (`((x) => x)(1)`, `a + (match v { … })`).
  For `match`/`if` — which are parser PRIMARIES
  (src/parser/expr.rs:555-557), so bare operands would reparse
  identically — the operand parens are a recorded readability CANON, a
  deliberate deviation from paren-minimality (R-M3-6). NO extra parens
  are ever synthesized in positions that already carry mandatory
  delimiters: if-conditions (`if (match n {`, never `if ((match n {`),
  call arguments, template holes. Pinned by `match_as_operand_parens`
  (T4).
- A Lowest-class node as `??`-rhs or `return` operand prints bare ONLY
  when it is the syntactic TAIL of the whole statement — nothing prints
  after it (`x ?? return Err(e)`, R-M2-25). Otherwise it is
  parenthesized: `let z = (x ?? (return y))?` must NOT print
  `let z = x ?? return y?`, which parses CLEAN to a different AST (the
  `?` binds inside return's `expr_bp(0)` operand) — a silent AST change
  the write gate rejects with exit 2. Mechanism: `StmtPos` (§2.3);
  golden `coalesce_return_tail` (T4).
- A top-level `Lambda` in match-GUARD position is ALWAYS parenthesized:
  R-M2-29 disables lambda recognition at guard top level, so the bare
  re-render of `_ if ((x) => true) => 1,` is E0020 — parse-dirty output,
  gate exit 2 on legal input. Mechanism: `StmtPos::GuardTop` (§2.3);
  golden `guard_lambda_parens` (T4).
- A NON-FIRST Keep-mode block item whose rendering would begin with a
  continuation token — in practice a Neg-headed expression statement —
  is parenthesized: `function f(a: Int): Int { a` NEWLINE `(-a) }` is two
  items, but a bare `-a` output line following a complete item re-joins
  as `a - a` under the §2.4 suppression pass (AST-unequal, gate exit 2);
  ono-spec.md:179-181 explicitly assigns the formatter this duty. A
  FIRST block item prints bare — line-initial `-` with no preceding
  complete expression is unary (R-M2-40). Golden `neg_second_item` (T4).
- A lambda whose body is a record literal ALWAYS prints the §2.5-mandated
  form `(x) => ({ value: x })` (ono-spec.md:189-191).
- Unary operand tighter than the operand's own level: `-(a + b)`, `!(a && b)`.

### 1.5 Reparse-safety invariants (mechanically enforced by tests)

- O1: the printer never INSERTS a line break INSIDE a construct except at
  the O3 sites — so a printer-inserted mid-construct break never lands
  immediately before `(`, `[`, `{`, `-`, or a backtick (§2.4: a break
  before a non-continuation token there splits the construct; before `-`
  it re-joins as subtraction). At GENUINE item boundaries (block items,
  module decls, extern members) every non-continuation token is a LEGAL
  line start: block items may begin `(`, `[`, `{ x: y }`, or a backtick
  (the spec's own two-items example, ono-spec.md:173), and a FIRST block
  item may begin `-` (R-M2-40). Wrapped Skip-context element lines are
  unrestricted.
- O2: no NON-FIRST item line begins with a bare `-` — §1.4's
  parenthesization obligation (the §2.4 suppression pass would re-join it
  as subtraction). Note the hazard is INVISIBLE to any
  follows-a-Newline-token predicate: the lexer deletes the whole Newline
  run before a continuation token (DECISIONS.md:22-31), so the unsafe `-`
  line is exactly the one with no Newline in front of it — T7(b)'s sweep
  is span-driven for this reason.
- O3: line breaks occur only (a) at Keep-mode item boundaries, (b) inside
  Skip contexts (delimited lists, match bodies, confirmed records,
  template holes — including R-M3-19 embedded multi-line hole bodies),
  (c) before `|>`/`|?>` at continuation indent.
- O4: an emitted `{` in expression position reclassifies identically
  (empty record stays `{}`; a block's first token is never in the
  classifier set — guaranteed because block items are exprs/`let`).
- O5: every output is parse-clean and AST-equal (modulo spans) to the
  input; comments/docs survive as an exact ORDERED sequence (§5 test
  plan — and enforced at runtime by the write gate, §2.5).

## 2. Data structures & API (signatures only — bodies are Grok's)

### 2.1 `src/ast.rs` — one addition (the only schema-adjacent change)

```rust
/// Deep copy with every Span (and inner name/doc/text spans) zeroed —
/// the ONE span-erasing comparison support (PLAN.md M3). Used by the fmt
/// write gate and every semantic-preservation test: equality modulo spans
/// is `strip_spans(a) == strip_spans(b)`.
pub fn strip_spans(module: &Module) -> Module
```

(No other AST/lexer/parser change. `paren_group_spans` stays private —
parens are re-derived, never read back.)

### 2.2 `src/fmt.rs` — public surface (law 7: exactly one function)

```rust
/// Render the canonical formatting of a parse-clean module.
///
/// Preconditions (asserted, mirroring parse()): `parsed.diagnostics` is
/// empty; `tokens` is the SAME lex stream the module was parsed from
/// (nonempty, tokens[0].span.file == file.id). Tokens are required because
/// literal echoes (Int/Float/Str) resolve through the token index — node
/// spans may be paren-inflated (R-M2-38).
///
/// Stack: same precondition as parse() (R-M2-18) — inputs near the depth
/// limit (500) need a dedicated large-stack thread; format() recurses the
/// same AST depth the parser built.
pub fn format(file: &SourceFile, tokens: &[Token], parsed: &ParseOutput) -> String
```

### 2.3 `src/fmt.rs` — private internals (names fixed here for review)

```rust
/// §4.3 precedence levels, tightest to loosest. `Lowest` is SPEC level 12
/// (`=>`, ono-spec.md:498) — the lambda/return/assert/match/if class, not
/// a printer invention.
enum Prec { Postfix, Prefix, MulDiv, AddSub, Compare, Equality, And, Or,
            Coalesce, Pipe, Propagate, Lowest }

/// Operand position under the parent operator — same-level associativity
/// is side-sensitive (§1.4). Free = statement/full-expression position.
enum Side { Left, Right, Free }

/// Statement-position context, orthogonal to (Prec, Side) — carries the
/// three §1.4 obligations that (Prec, Side) cannot express. `Tail`: the
/// node's rendering ends the enclosing statement's rendering (nothing
/// prints after it) — a parent passes Tail to exactly the child whose
/// rendering is the statement's syntactic tail, Inner to every other
/// child. A Lowest-class node as `??`-rhs / return operand prints bare
/// iff its pos is Tail. `GuardTop`: top level of a match-guard expression
/// (R-M2-29) — a Lambda here is always parenthesized; the guard's
/// children get Inner/Tail as usual.
enum StmtPos { Tail, Inner, GuardTop }

/// fmt-LOCAL block position (drives layout wording only). Deliberately
/// NOT the parser's `BlockPos` (src/parser/expr.rs:12): that enum is
/// pub(super), invisible outside crate::parser, and fenced by §7.
enum FmtBlockPos { Body, IfBranch, ArmBody }

struct Printer<'a> {
    file: &'a SourceFile,
    tokens: &'a [Token],          // sorted; literal echo + lookahead
    trivia: TriviaCursor<'a>,
    out: String,
    indent: usize,
    // No per-line source-LINE bookkeeping: emission is monotone in source
    // offsets, so end-of-line trivia placement uses the OFFSET predicate
    // in flush_line_end (§3.3 rule 2), never line-number equality.
}

// Core walk — each returns nothing; they append to `out`.
impl Printer<'_> {
    fn module(&mut self, m: &Module);
    fn import(&mut self, i: &Import);
    fn decl(&mut self, d: &Decl);
    fn block(&mut self, b: &Block, pos: FmtBlockPos);
    /// Parens per §1.4; `side` = operand position under the parent
    /// (side-sensitive same-level obligations); `pos` = statement-position
    /// context (tail-only bare Lowest operands, guard-top lambda parens,
    /// §1.4).
    fn expr(&mut self, e: &Expr, ctx: Prec, side: Side, pos: StmtPos);
    fn type_expr(&mut self, t: &TypeExpr);
    fn pattern(&mut self, p: &Pattern);
    /// One-line speculative render: Some(text) iff the construct has a
    /// single-line form AND contains no interior comment trivia AND no
    /// forced-multi-line child. "Forced multi-line" is RECURSIVE, not a
    /// shallow two-variant check: a node is forced multi-line iff it is a
    /// match, a 2+-item block, or CONTAINS a forced-multi-line node with
    /// no single-line form of its own in between (a multi-line if
    /// counts). Those take the R-M3-19 embedding path. Caller checks
    /// fits-in-budget. Never mutates printer state.
    fn try_one_line_expr(&self, e: &Expr, ctx: Prec, side: Side, pos: StmtPos)
        -> Option<String>;
    /// Source echo for EVERY literal position — ExprKind::{Int,Float,Str},
    /// PatternKind::Literal, and every StringLit (import paths, extern
    /// module strings, test names): the unique literal token inside
    /// `node_span` (binary search; panics on a formatter bug — the token
    /// exists by construction on a parse-clean stream; the panic is the
    /// internal-bug exit-101 class, R-M2-21 precedent — see §2.5/R-M3-9).
    /// One mechanism, all positions; a cooked-value reprint anywhere is a
    /// bug (R-M3-10) — invisible to the write gate, caught only by
    /// goldens (T2/T4).
    fn literal_src(&self, node_span: Span) -> &str;
    /// Template part text: token span minus fixed-width delimiters
    /// (head strips `` ` ``/`${`, middle `}`/`${`, tail `}`/`` ` ``,
    /// complete both backticks). Raw `\r\n` inside the part text is
    /// normalized to `\n` on echo — the cooked value already is, so the
    /// reparse is byte-for-byte AST-identical (R-M3-10). Returns
    /// `Cow::Borrowed` on the common no-CR path and `Cow::Owned` when
    /// normalizing: a plain `&str` slice of RAW source cannot carry the
    /// 2-bytes-into-1 rewrite (the lexer cooks for exactly this reason).
    /// The owned path gets its own unit test (T2, `crlf_in_template_part`).
    fn template_part_src(&self, part: &TemplateText, pos: TemplatePartPos)
        -> Cow<'_, str>;
}

/// Trivia interleaving (§3.3 algorithm). Built once from
/// `ParseOutput.trivia` + tokens; consumed monotonically.
struct TriviaCursor<'a> { /* entries sorted by span.start, cursor */ }
enum Placement { OwnLine, EndOfLine }   // precomputed per entry: EndOfLine
                                        // iff a token ends earlier on the
                                        // same source line (R-M2-23 style)
/// Which vertical boundary a flush fires at — blank-line and pending-EOL
/// behavior is boundary-kind-conditional (§3.3 rule 1, R-M3-3).
enum Boundary {
    FileStart,   // before the first item; upto = first item's span start
    AfterOpen,   // just after the `{` of block/extern/match or a wrapped
                 // list/pipeline opener
    Item,        // before each module decl/import, block item, extern
                 // member, match arm, ADT constructor line
    NonItem,     // before each wrapped-list element / pipeline stage
    BeforeClose, // before a closing `}` `]` `)`; upto = closer span start
    Eof,         // after the last item; upto = u32::MAX
}
impl TriviaCursor<'_> {
    /// Flush every not-yet-consumed entry with span.start < upto.
    /// Comments and unattached doc runs ALWAYS emit (own line, current
    /// indent) — including at BeforeClose/Eof, so a comment after the
    /// last item or before a closer is never dropped. BlankLine entries
    /// by kind: Item keeps at most one; NonItem/BeforeClose/Eof drop
    /// them; FileStart/AfterOpen drop only blanks DIRECTLY ADJACENT to
    /// the open/file start — a blank following already-flushed
    /// comment/doc trivia survives, capped at one (the R-M2-23
    /// attachment breaker). Still-pending EndOfLine entries with
    /// span.start < upto drain here as own-line comments (stable: they
    /// classify OwnLine on the next pass).
    fn flush_boundary(&mut self, upto: u32, kind: Boundary, out: &mut String, indent: usize);
    /// Called when an output line completes. `next_src_lo` = source
    /// start of the next content token still to be emitted (u32::MAX at
    /// EOF). OFFSET predicate: flush pending EndOfLine entries with
    /// span.start < next_src_lo — the first appends to the just-finished
    /// line as ` ` + slice; further ones emit own-line immediately after
    /// at the same indent (R-M3-7). Line-number equality is deliberately
    /// NOT used: it fails joined multi-source-line chains (the comment's
    /// line never matches the final content's) and one-source-line
    /// constructs that wrap (intermediate lines match too early).
    fn flush_line_end(&mut self, next_src_lo: u32, out: &mut String, indent: usize);
    /// Any Comment/DocComment strictly inside `span` not yet consumed —
    /// forces the construct's multi-line form (§3.3).
    fn has_interior(&self, span: Span) -> bool;
}
```

### 2.4 `src/cli.rs` — fmt subcommand

```rust
// dispatch() gains: Some("fmt") => fmt(&args[1..], stdout, stderr)
// hand-rolled flag parse: `--check` anywhere before/among files; unknown
// flags exit 2; zero files exit 2 (same as check).
fn fmt(files_and_flags: &[String], stdout: &mut dyn Write, stderr: &mut dyn Write) -> i32
```

Contract (R-M3-9): per file — read (same IO/UTF-8/4GiB handling as
`check`, exit 2 class); then check's exact TWO-STAGE gate, spelled out
because `parse()` asserts a lex-clean stream (src/parser/mod.rs:35-39,
R-M2-21 — calling it on a lex-dirty stream is a panic → exit 101, NOT the
R-M2-22 exit-1 diagnostics class): LEX; if lex diagnostics → render
capped, count line, exit 1, file untouched, parse NEVER called; else
clone `lexed.tokens` AND `lexed.trivia` (both needed downstream: tokens
for `format()`'s literal echo, trivia as the write gate's input-side
inventory — §2.5/§3.4); PARSE; if parse diagnostics → same reporting,
exit 1, file untouched; clean → `format()`; **write gate** (§2.5);
output == input bytes → silent; differs → write mode via SAME-DIRECTORY
TEMP FILE + RENAME — the user's file is never opened for truncating
write (law 4): write the full output to a sibling temp file in the
target's directory, then `std::fs::rename` over the original; on ANY
failure (temp creation, write, or rename — permissions, disk full)
unlink the temp, print `error: {path}: {io error}` on stderr, NO
`formatted` line (a failed write must never report success), exit-2 IO
class, ORIGINAL FILE physically untouched, remaining files still
processed. Success: `{path}: formatted` on stdout, exit stays 0.
`--check` mode: write nothing, `{path}: needs formatting` on stdout,
exit ≥ 1. Multiple files: all processed, exit = max severity. The M1
"not implemented until M3" fmt stub is removed; in tests, only the fmt
HALVES of the two stub tests are replaced — the build-stub halves stay
green until M6 (T6).

### 2.5 The write gate (law 4 — fmt can never destroy code)

Before ANY write (and in `--check` before reporting), the CLI re-lexes and
re-parses the formatted text and verifies equivalence in a NAMED private
function — `fn output_equivalent(input_trivia: &[Trivia], input_module:
&Module, output_text: &str, output_lex: …, output_parse: …) -> bool` (or
a small error enum for the stderr message) — named precisely so T6 can
unit-test its rejection paths directly (cli.rs `FailingWriter` precedent).
It checks: zero output diagnostics; AST equality via `strip_spans`; and
comment/doc preservation as an ORDERED `Vec<(TriviaKind, source text)>`,
BlankLine entries filtered from both sides (deliberately normalized).
Input side of the trivia comparison: the `lexed.trivia` clone the CLI took
BEFORE parse (§2.4/§3.4) — `ParseOutput.trivia` cannot serve, attached doc
runs are removed from it (src/parser/mod.rs:19-22), so the gate would
never see them. Ordered rather than a multiset: emission is monotone in
source offsets (§2.3), so the ordered comparison costs nothing extra and
catches a comment RELOCATED across declarations — a corruption that the
multiset, AST equality, and idempotence all miss (R-M3-16). Any failure:
stderr `error: internal formatter error on {path}: output not equivalent;
file left unchanged`, exit 2, file byte-identical. This makes SEMANTIC
corruption — output that lexes, parses, or means something different from
the input — structurally impossible at runtime, not just in tests.
PHYSICAL corruption is closed off by §2.4's temp-file + rename write
path: no code path opens the user's file for truncating write. The
remaining internal-bug class — e.g. a `literal_src` panic on a formatter
bug — is a panic → exit 101 (R-M2-21 precedent): loud, and it fires
before any write is attempted.

## 3. Algorithms (the parts worth fixing before Grok writes them)

### 3.1 Fit-then-break

Every potentially-one-line construct: speculatively render one line
(`try_one_line_*`, returns None on interior comments or forced-multi-line
children — the RECURSIVE §2.3 predicate: match, 2+-item block, or any
node containing one with no single-line form in between; multi-ctor ADTs
likewise); if `indent + rendered.chars().count() <= 80` emit it, else
emit the construct's multi-line form, recursing.
A construct with NO multi-line form of its own (chain, template hole,
if-condition) whose child forces multi-line takes the R-M3-19 embedding
path instead of failing. No doc-IR / Wadler machinery — direct recursion
with speculative rendering is simpler, and O(depth · n) is fine at
source-file scale (files are KB-sized; the parser already bounds depth
at 500).

### 3.2 Idempotence argument (why the design is stable)

Break decisions are functions of (AST shape, interior-trivia presence,
budget) only. Reformatting the output re-derives the same AST (write-gate
invariant) with trivia anchored at the same relative positions, so every
decision reproduces. The tests still verify it end-to-end (§5).

### 3.3 Trivia interleaving (the hard 20%)

Preprocess: entries sorted by span.start; per-entry `Placement` computed
against the token table (EndOfLine iff some token ends earlier on the same
source line — same mechanical test family as R-M2-23).

During printing (printed content is monotone in source offsets — nothing
reorders in M3):

1. **Vertical boundaries** — a flush fires at every OPENING boundary
   (file start; after the `{` of block/extern/match; after a wrapped
   list/pipeline opener), before every ITEM (module decl/import, block
   item, extern member, match arm, ADT constructor line; `upto` = item
   span start), before every NON-ITEM element (wrapped-list element,
   pipeline stage), and at every CLOSING boundary: before the `}` of
   block/extern/match, before a wrapped list's `]`/`)`, at a wrapped
   pipeline's end (`upto` = closer/next-content span start), and at EOF
   (`upto` = u32::MAX). The closing/EOF sites are load-bearing: without
   them a comment after the last declaration (`let x = 1` + `// note`) or
   before a closer precedes no item, is never emitted, and the write
   gate's trivia sequence fails — exit 2 on everyday legal input.
   Emission: own-line Comment/DocComment → own line(s) at current indent,
   raw source slice, re-indented but NEVER reflowed; BlankLine per
   boundary kind — Item keeps at most one; NonItem/BeforeClose/Eof drop;
   FileStart/AfterOpen drop only blanks DIRECTLY ADJACENT to the open — a
   blank after already-flushed comment/doc trivia at the same boundary
   survives (capped at one): it is the R-M2-23 attachment breaker that
   keeps an unattached doc run unattached on reparse.
2. **Line ends** — OFFSET-based, never line-number equality: when the
   printer completes an output line, flush pending EndOfLine entries with
   `span.start < next_src_lo` (source start of the next content token
   still to be emitted; u32::MAX at EOF) — appended as ` ` + comment
   slice (one space, R-M3-8). Why offsets: on a JOINED multi-source-line
   chain (`let x = a // keep` / `  + b`) the comment's source line never
   equals the final content's line (line equality drops it → gate exit
   2), and on a one-source-line construct that WRAPS in output,
   intermediate output lines match the comment's source line too early
   (the comment would land above where it belongs); the offset predicate
   places both correctly — joined-chain comment at the joined line's end,
   wrapped construct's trailing comment after its LAST output line. When
   a join swallows source lines, the interior Comment/DocComment entries
   inside the joined span drain by source span REGARDLESS of Placement:
   the FIRST such entry lands at the joined line's end; FURTHER entries
   emit own-line immediately after at the same indent (they become
   own-line boundary comments on re-format — position stable from the
   first pass, so idempotence holds). The drain is SCOPED to
   Comment/DocComment: a BlankLine entry inside a joined span is DROPPED
   (NonItem semantics — the blank sat between continuation lines, a
   position the join erases; e.g. `let x = a` NEWLINE blank NEWLINE
   `+ b` is parse-clean because the suppression pass deletes the whole
   run. The write gate excludes blanks, so this sentence is the
   normative statement). DocComment attachment hazard (R-M2-23,
   DECISIONS.md:440-449): a drained doc landing at END OF LINE attaches
   to nothing — safe — but a doc drained OWN-LINE that lands as
   first-content directly above the next declaration would ATTACH on
   reparse (`Decl.doc` differs → strip_spans inequality → gate exit 2 on
   legal input like `let x = a` / `  + b /// note` / `let y = 1`).
   Rule: after the LAST own-line-drained DocComment of a join, if the
   next content to print is a declaration, emit ONE breaker blank line,
   EXEMPT from every blank-drop rule (printer-generated, the R-M2-23
   attachment breaker; on re-format it is an ordinary Item-boundary
   blank, kept at one — idempotent). Recorded consequence (R-M3-7):
   join-draining relocates comments PAST code, deliberately overriding
   PLAN.md:240-243's "own-line comments keep their position relative to
   surrounding constructs" for joined chains. Any EndOfLine entry still
   pending when a boundary flush fires drains there as an own-line
   comment (rule 1's safety net; classifies OwnLine next pass — stable).
3. **Forced breaks**: `has_interior(span)` (Comment/DocComment only, not
   BlankLine) forces the multi-line form of any construct that HAS one, so
   comments keep line-level anchors. Constructs with no multi-line form of
   their own (binary/`??`/field chains, generic lists, single-line
   template holes, if-conditions) fall through to rule 2's hoisting —
   EXCEPT that a forced-multi-line CHILD (match, multi-item block) embeds
   its own newlines per R-M3-19 and anchors its interior trivia normally:
   trivia CAN be emitted inside a hole (the earlier "never emitted
   mid-hole" note was wrong for embedded bodies and is corrected in O3).
4. **Unattached doc runs** flow through rule 1/2 as ordinary trivia (their
   own-line/EOL position keeps them unattached on reparse: R-M2-23's blank
   line/comment/EOL breakers are preserved around them; R-M2-47 imports
   never attach). Attached docs are NOT trivia — printed from `decl.doc`
   directly above the declaration.

### 3.4 Literal echo via tokens

CLI keeps `let tokens = lexed.tokens.clone()` AND `let input_trivia =
lexed.trivia.clone()` before `parse(&file, lexed)` (the parser consumes
`LexOutput`; both clones are cheap Vecs and keep `ParseOutput` frozen).
`tokens` feeds `format()`'s literal echo; `input_trivia` is the write
gate's input-side inventory (§2.5 — `ParseOutput.trivia` lacks the
attached doc runs and cannot serve). `literal_src` binary-searches the
sorted spans for
the unique Int/Float/Str token within the node span — correct even for
paren-inflated spans (`(42)`), because the group's sole literal is that
token.

## 4. Ordered task breakdown (one Grok prompt each)

Every Grok prompt must include: the file list, "do not touch" fences
(src/lexer.rs, src/parser/*, src/ast.rs except T1, src/diag.rs, existing
tests), the spec citations given per task, the relevant R-M3 rulings from
§6, and the DoD "cargo build && cargo test green, zero warnings,
cargo fmt --check clean". The implementing agent verifies each diff, runs
the gates, and records the task's rulings in DECISIONS.md (markdown is
Claude-written; code is Grok-written).

- **T1 — `strip_spans`** (src/ast.rs + unit tests in-file).
  Mechanical deep-copy-with-zeroed-spans over the whole schema (every
  struct with a `span`, plus LowerName/UpperName/StringLit/DocLine/
  TemplateText). Tests: two hand-built modules differing only in spans
  compare equal; differing in one leaf name compare unequal.
  Cite: PLAN.md M3 "write the span-erasing AST comparison once".

- **T2 — fmt core: atoms, expressions, types, patterns, single-line**
  (new src/fmt.rs; `pub mod fmt` in lib.rs). Printer skeleton, Prec enum,
  precedence-driven `expr()` per §1.4 incl. ALL special cases, spacing
  table §1.2, `literal_src`/`template_part_src`, type_expr, pattern
  printers. No wrapping, no trivia yet — module/decl printing minimal
  (enough to drive tests through `let x = <expr>` wrappers). In-file unit
  tests: for every ExprKind/PatternKind/TypeExprKind, print → expected
  string AND reparse → `strip_spans`-equal (build the reparse helper in
  the test module) — explicitly including the §1.4 side-sensitive cases
  `a - (b - c)`, `a / (b / c)`, `(assert a) && b`, and `(e?)?`, the three
  StmtPos obligations (`neg_second_item` two-item block,
  `_ if ((x) => true) => 1,` guard lambda, `(x ?? (return y))?` non-tail
  return — each also pinned as a T4 golden), literal-spelling echo
  OUTSIDE expression position: `0xFF`/`1_000` in match patterns, a
  `\u{...}`-escaped import path, an extern module string, a test name
  (`literal_src` serves them all identically — §2.3), plus the
  `template_part_src` OWNED path: raw `\r\n` inside a template part
  returns `Cow::Owned` normalized text (unit test `crlf_in_template_part`;
  the end-to-end `crlf_template` golden lands in T4).
  Cite: §4.3 ono-spec.md:483-521, §2.5:183-193, §6.3:773-787,
  R-M2-16/20/25, R-M3-6/10/12.

- **T3 — module structure** (src/fmt.rs). Imports, all six Decl forms,
  blocks (multi-line only at this point), if/else chains, match, extern,
  ADT layout (R-M3-11), doc printing, newline separation, `format()` with
  its asserts. Tests: comment-free end-to-end inputs — but only ONE
  existing fixture is comment-free (spec_7_2_load_config.ono, verified by
  grep), so T3 ADDS purpose-built comment-free .ono inputs (created under
  tests/fmt/, where they seed T4's golden corpus; T3 exercises them as
  format → reparse-clean → AST-equal → idempotent only, no snapshots yet):
  `imports_forms.ono` (all three import forms incl. a named list),
  `extern_members.ono` (extern block with several members),
  `adt_layouts.ono` (multi-ctor, single-ctor, single-nullary),
  `match_guards.ono` (match with guards), `if_else_chains.ono` (flat
  else-if chains), `templates_holes.ono` (templates with holes) — plus
  spec_7_2_load_config.ono. Cite: §3.3:278-327, §11.1:1030-1050,
  §12.2:1118-1160, §13.1 test decls, §4.2:466-479, §4.5:556-595.

- **T4 — budget & wrapping + golden harness** (src/fmt.rs; new
  tests/fmt.rs; new tests/fmt/*.ono inputs). `try_one_line` machinery,
  pipeline wrapping (§6.4:789-810, §2.4:164-181), comma-list wrapping +
  trailing-comma canon (R-M3-2), signature wrapping, single-line block/if
  rules (R-M3-14), binary-chain joining (R-M3-15). Golden harness: iterate
  tests/fmt/*.ono, `insta::assert_snapshot!(stem, formatted)` (mirrors the
  corpus harness style, big-stack thread). Initial goldens:
  pipeline_short/long/propagate/optpipe, pipeline_at_81_chars (the §6.4
  third example, ono-spec.md:803-805, 81 chars joined — stays WRAPPED
  under the 80-char budget, pinning R-M3-1),
  labels_spacing, adt_single/multi, adt_single_nullary (`type X = | Free`
  keeps its `|`, round-trips as TypeAdt — R-M3-11), match_style,
  if_else_chain, long_signature, ge_split, record_vs_block,
  literals_spelling (extended per T2: pattern literals, odd-escape import
  path, extern module string, test name), parens_canon (incl.
  `a - (b - c)`, `(assert a) && b`, `(e?)?`), neg_second_item (block
  items `a` then `(-a)` — the non-first Neg item keeps its parens, §1.4),
  guard_lambda_parens (`_ if ((x) => true) => 1,` round-trips),
  coalesce_return_tail (`let z = (x ?? (return y))?` — non-tail return
  operand keeps parens; a genuine-tail `x ?? return Err(e)` prints bare),
  match_as_operand_parens (operand canon: `a + (match v {` keeps parens,
  `if (match n {` gets NO second layer — R-M3-6), long_match_pattern
  (over-budget ctor/record/list patterns wrap as comma lists — §1.3),
  continuation_binary_joins,
  match_in_hole + block_in_hole + match_as_binary_operand (R-M3-19
  embedding; tests/corpus/ok/parse_template_multiline_hole.ono must stay
  green under T5's full-suite invariants), crlf_template (raw `\r\n`
  inside a part normalizes to `\n`), bom_input (leading BOM stripped —
  R-M3-1), empty_file (0 bytes in, 0 bytes out — R-M3-1),
  wrapped_list_leading_tokens (elements beginning `-` `(` `[` `{`
  backtick), block_items_leading_tokens (block items beginning `[`,
  `{ x: y }`, a backtick template, and a FIRST item `-5` — all legal
  Keep-mode line starts, §1.5 O1) +
  overbudget_joined_chain (exercise T7(b)'s sweep exemptions).

- **T5 — trivia** (src/fmt.rs). TriviaCursor per §3.3 exactly — including
  the CLOSING/EOF flush sites and the Boundary kinds; blank-line canon
  (R-M3-3); offset-based line-end placement, forced-multi-line + hoist
  (R-M3-7); unattached doc runs; enable the FULL-suite invariants: every
  tests/fixtures/*.ono, tests/corpus/ok/*.ono, tests/fmt/*.ono →
  reparse-clean, AST-equal, idempotent, trivia-sequence-preserved (this
  includes spec17.ono with its end-of-line comments and
  parse_template_multiline_hole.ono). Goldens added: comments_eol,
  comments_own_line, comments_force_multiline, comments_hoist,
  doc_unattached, blank_lines, trailing_comment_eof (comment after the
  last declaration), comment_before_closer (before the `}` of
  block/extern/match and before a wrapped list's `]`),
  doc_unattached_blank (unattached doc run + breaker blank at file start
  AND after an extern `{` — round-trips unattached),
  blank_between_pipeline_stages (dropped), comment_between_ctors (kept,
  own line), comments_joined_chain + comments_wrapped_pipeline (the two
  rule-2 offset-placement cases), doc_hoist_no_attach (an end-of-line
  `/// note` on an interior line of a joined chain, followed by another
  declaration — round-trips with the doc still UNATTACHED, exercising
  rule 2's drain + breaker-blank rule), blank_in_joined_chain (a blank
  line between joined continuation lines is DROPPED — rule 2),
  comment_only_file + doc_run_only_file (trivia-only modules keep their
  trivia + the single final newline — R-M3-1), comment_trailing_space +
  template_trailing_space (byte-for-byte echo; the T7 sweep's scoped
  trailing-ws exemption).
  This is the largest task; if a single Grok run degrades, split at the
  natural seam: T5a boundary flush + blanks + own-line, T5b end-of-line +
  forced-break + hoist.

- **T6 — CLI** (src/cli.rs; tests/cli.rs). `fmt` subcommand per §2.4:
  `--check`, the temp-file + rename write path, THE WRITE GATE (§2.5 —
  equivalence factored into the named `output_equivalent` function), exit
  codes, USAGE update.
  The M1 fmt stub is removed, but only the fmt ASSERTIONS of the two stub
  tests are replaced: `fmt_and_build_exit_two_until_implemented`
  (tests/cli.rs:120) and `real_binary_honors_the_exit_code_contract`
  (tests/cli.rs:149) each ALSO assert the `build` stub — those build
  halves must remain green and untouched until M6 (law 10: keep the
  build-stub negative-space coverage; rename the first test if its name
  no longer fits). New cli tests: LEX-dirty file (e.g. an unterminated
  string or a stray `\r`) → exit 1 AND byte-identical file content
  (parse is never reached — §2.4's two-stage gate); parse-dirty file →
  exit 1 AND byte-identical file content; --check unformatted → exit 1,
  content unchanged; write mode → exit 0, file canonical, second run
  exits 0 printing nothing; zero files/unknown flag → 2; unreadable
  file → 2; WRITE failure (e.g. an unwritable DIRECTORY blocking
  temp-file creation/rename) → exit 2, `error: {path}: {io error}` on
  stderr, NO `formatted` line, ORIGINAL FILE byte-identical (the
  temp+rename path's whole point), remaining files still processed;
  mixed files → max severity. GATE-REJECTION negatives (law 10 — the
  mechanism whose entire job is rejecting gets direct negative tests):
  unit-test `output_equivalent` with hand-built non-equivalent pairs —
  lex-different, AST-different, and trivia-different (a comment
  RELOCATED across declarations, which only the ordered comparison
  catches) — each asserting rejection with the right error class; the
  CLI call site stays a trivial branch to `internal formatter error` /
  exit 2 / no write (do NOT weaken the production pipeline with
  injection hooks to force an end-to-end rejection). Cite: R-M2-22 gate
  wording in PLAN.md M3, R-M3-9/13/16.

- **T7 — property tests + negative space** (new tests/fmt_props.rs).
  (a) A grammar-directed random SOURCE generator (proptest strategies
  emitting text: decl/expr/pattern productions with depth bounds, odd
  literal spellings, templates with holes, pipelines, records-vs-blocks,
  interleaved `//`//`///` comments and blank lines). Pipeline: lex+parse;
  assert clean by construction; fmt; assert never-panics, reparse-clean,
  AST-equal, idempotent, trivia preserved. (b) Output-shape sweeps over
  every corpus/fixture/golden file, SPAN-DRIVEN off the formatted
  output's own re-lex + re-parse. (The earlier follows-a-Newline-token
  design rested on a false lexer premise: the lexer emits ALL Newline
  tokens except the runs it deletes before continuation tokens
  (DECISIONS.md:22-31) — Skip is a PARSER mode, so a wrapped element
  line beginning `(`/`{` DOES follow a Newline (false positive) while an
  unsafe item-leading `-` had its Newline deleted (the one real hazard
  is invisible to that predicate).) Sweeps: single final newline (the
  empty module's empty output exempt — R-M3-1); trailing whitespace
  allowed ONLY where the trailing run lies inside an echoed
  Comment/DocComment/template-part token span (R-M3-1); the O1/O2
  line-start sweep — re-lex and re-parse the output (the same calls the
  write gate makes), collect SKIP-REGION spans from the AST (interiors
  of call/ctor argument lists, list literals, confirmed records, match
  bodies, ctor/record/list PATTERN interiors, record-type braces,
  generic lists, named-import lists, template holes, plus every
  R-M3-19-embedded Match/Block node span) and ITEM-START offsets
  (module decls/imports, block items, extern members); then every
  output line's first token must be (i) inside a Skip-region span —
  unrestricted, (ii) an item start — any non-continuation token is
  legal, and `-` only when the item is the FIRST of its block (R-M2-40;
  §1.4 parenthesizes the rest — O2), or (iii) an intentional
  continuation/closer: `|>` `|?>` leading-`|` `}` `]` `)` `} else`;
  budget honesty — an over-budget line passes iff it contains a
  string/template/comment token OR the canon offers it no break point:
  no `|>`/`|?>` on it, and every comma on it either lies inside a
  generic `<…>` span (argument or declaration-parameter list — both
  never wrap, §1.3/R-M3-10) or is the line-final MANDATORY terminator
  comma (a wrapped element's trailing comma or a match-arm comma,
  R-M3-2 — a 100+-char single-token arm body plus its mandatory comma
  must pass); the enumerated unbreakable forms stay: joined chains,
  generic lists, field paths, single long tokens. The sweeps must pass
  over wrapped_list_leading_tokens, block_items_leading_tokens, and
  overbudget_joined_chain (T4). Big-stack threads like tests/props.rs.

- **T8 — review & close (Claude, markdown only)**: read every new golden
  and snapshot by hand; `cargo build && cargo test` debug+release,
  `cargo fmt --check`, zero warnings; final DECISIONS.md wording for all
  R-M3 rulings; PLAN.md — tick M3, rewrite the M4 section with what the
  formatter learned (span gaps, trivia subtleties, any parser bugfixes).

Sequencing note: after every task the tree is green — T3 deliberately
scopes its assertions to comment-free fixtures so trivia (T5) can land
separately without a red intermediate state.

## 5. Test plan (inventory)

- **Golden suite** `tests/fmt.rs` + `tests/fmt/*.ono` (~50 inputs listed in
  T3/T4/T5), insta-snapshotted formatted output, every snapshot hand-reviewed
  (INSTA_UPDATE only after reading). Inputs are deliberately UGLY-but-legal
  (mis-spaced labels `name : x`, aligned columns, redundant parens,
  continuation-style binary chains, trailing/missing commas).
- **Invariant suite** (in tests/fmt.rs, over fixtures + corpus/ok +
  tests/fmt inputs): fmt(x) reparse-clean; strip_spans-equal;
  fmt(fmt(x)) == fmt(x); comment/doc ORDERED sequence preserved;
  output-shape checks (the span-driven O1/O2 line-start sweep, scoped
  trailing-ws, final newline — T7(b)'s sweeps).
- **CLI tests** (tests/cli.rs): the T6 list — including the LEX-dirty AND
  parse-dirty byte-identity negatives, the write-failure
  original-intact negative, and the gate-rejection unit tests on the
  named equivalence function (assert file CONTENT, not just exit).
- **Property tests** (tests/fmt_props.rs): T7's generator + invariants.
- **Corpus**: no new err/ files needed (fmt reuses lex/parse diagnostics,
  already snapshot-covered); new ok/ additions only if implementation
  uncovers parser gaps (then: fixture + DECISIONS entry per PLAN.md's
  bugfix exception).
- **Existing suites** (232 tests) must stay green and unmodified except
  the fmt ASSERTIONS inside tests/cli.rs
  `fmt_and_build_exit_two_until_implemented` and
  `real_binary_honors_the_exit_code_contract`, which T6 replaces — the
  build-stub assertions in both tests stay until M6.

## 6. Spec-silent questions → proposed rulings (DECISIONS.md entries)

- **R-M3-1** Layout constants: **80-char budget** (chars), 2-space indent,
  +2 continuation, LF only, single final newline. Budget rationale,
  recorded with measurements: the three §6.4 examples join to 56 / 110 /
  81 chars, so every budget in 56..=80 reproduces all three exactly as
  the spec shows them, while 100 would reflow the third
  (ono-spec.md:803-805) — 80 is chosen as the threshold consistent with
  every §6.4-shown rendering ("§6.4 examples are the law where shown",
  PLAN.md:230; the 100 at PLAN.md:235 was a proposal). Recorded
  consequence: §4.4's 99-char illustrative one-liner (ono-spec.md:536)
  therefore wraps — §4.4 is not the formatter-law section and §6.4's
  second example shows the same pipeline wrapped. Pinned by
  pipeline_at_81_chars (the WRAPPED form). The no-trailing-
  whitespace rule is SCOPED to printer-generated whitespace: comment/doc/
  template-interior text is echoed byte-for-byte and may carry trailing
  spaces (so the write gate's exact ordered `(kind, text)` sequence needs
  no trim special-casing; templates could never be trimmed anyway —
  interior spaces are semantic). Boundary inputs, ruled explicitly:
  (a) canonical output carries NO UTF-8 BOM — the lexer skips a leading
  BOM (DECISIONS.md:170), so a BOM'd input always rewrites (bom_input
  golden); (b) a module with no items and no trivia formats to the EMPTY
  STRING — no newline is synthesized from nothing, a 0-byte file is
  stable (empty_file golden); a comments-only or unattached-doc-only
  file keeps its trivia followed by the single final newline
  (comment_only_file, doc_run_only_file goldens).
- **R-M3-2** Comma-list canon: the §1.3 enumeration is COMPLETE — every
  AST comma-list position is assigned wrap-by-budget (call args, record
  fields, list elements, params, ctor fields, record-type fields,
  named-import items, function-type parameter lists, ctor/record/list
  PATTERN lists) or never-wraps (generic argument AND declaration
  generic-parameter lists), no position layout-undefined. Trailing
  commas: multi-line comma lists mandatory (matches the §4.5 and §17
  examples), single-line none; match arms are always multi-line hence
  always comma-terminated, last arm included — that arm comma and a
  wrapped element's trailing comma are the MANDATORY line-final
  terminator commas T7(b)'s budget-honesty sweep exempts as break
  points.
- **R-M3-3** Blank lines, boundary-kind-conditional (ONE list — §1.3 and
  §3.3 rule 1 both implement it): ITEM boundaries (module decls/imports,
  block items, extern members, match arms, ADT constructor lines) keep at
  most one; NON-ITEM boundaries (wrapped-list elements, pipeline stages)
  drop blanks but keep comments; dropped before closers and at EOF; at
  file start / after an opening delimiter only DIRECTLY-ADJACENT blanks
  drop — a blank following flushed comment/doc trivia survives (capped at
  one) as the R-M2-23 attachment breaker.
- **R-M3-4** No vertical alignment. Spec examples align columns
  (`name:   decode.string`, spec17) but §6.4's law names no alignment and
  an alignment canon can't be both mechanical and stable; single spaces
  everywhere. Spec-derived fixtures therefore reformat (idempotence is on
  fmt's output, not on the spec's typography).
- **R-M3-5** §6.4's "labeled arguments are normalized to declaration
  order" and ALL formatter warnings (§5.1 effectful-reorder warning, §3.6
  annotate-exported-functions, §7.2 `?`-terminates-a-binding) are
  DEFERRED to the M7 revisit; M3 preserves written argument order. The
  accurate rationale, in full: (a) reordering is semantically hazardous
  without M4 effect knowledge — §5.1 (ono-spec.md:~658-661) couples
  reordering with a warning precisely when an EFFECTFUL argument would
  move, because side effects run in written order; blind reordering would
  silently change runtime behavior (law 4). (b) No warning channel
  exists: diag.rs has no warning severity and `format() -> String` has no
  diagnostics return path — this blocks even the pure-AST §3.6
  export-annotation warning and §7.2, which need NO declaration/type
  knowledge (the earlier "each needs declaration/type knowledge"
  rationale was false for those two). (c) The write gate's `strip_spans`
  equality over the order-sensitive `Vec<Arg>` structurally FORBIDS any
  reordering — the M7 revisit must first redesign the gate with an
  order-insensitive labeled-argument comparison (dependency also recorded
  in R-M3-16). (d) This defers a sentence of §6.4 ITSELF — an explicit
  spec deviation the milestone gate must see. Term note for an honest M3
  tick: PLAN.md's DoD phrase "label normalization" (PLAN.md:232) means
  COLON-SPACING (`name : x` → `name: x`, delivered in M3), while
  ono-spec.md:791-792 means argument REORDERING (deferred here).
- **R-M3-6** Canonical parenthesization: precedence-derived minimal parens;
  redundant parens dropped; synthesized where reparse demands (§1.4 list) —
  including the SIDE-SENSITIVE same-level rule (right child of left-assoc,
  left child of right-assoc), `Assert` in the Lowest class, and `(e?)?`
  for nested Propagate (bare `e??` max-munches to `??`). Recorded
  DEVIATION from minimality: `match`/`if` as operands of tighter
  constructs are always parenthesized as a readability canon (they are
  parser primaries, so bare would reparse identically) — but NO parens
  are synthesized in positions that already carry mandatory delimiters
  (if-conditions, call arguments, template holes): `if (match n {`,
  never `if ((match n {` (match_as_operand_parens golden). Three
  position-context obligations beyond (Prec, Side), carried by §2.3's
  `StmtPos`: (a) a non-first Keep-mode item whose rendering would begin
  with a continuation token (Neg-headed) is parenthesized
  (ono-spec.md:179-181); (b) a top-level Lambda in match-guard position
  is always parenthesized (R-M2-29 disables lambda recognition there);
  (c) a Lowest-class node as `??`-rhs or return operand prints bare ONLY
  as the statement's syntactic tail — otherwise parenthesized
  (`(x ?? (return y))?` must not lose its parens).
- **R-M3-7** Comment anchoring: own-line comments flush at the vertical
  boundary before the item they precede — or at the CLOSING/EOF boundary
  when no item follows; end-of-line placement is OFFSET-based, never
  source-line-number equality — an EndOfLine entry flushes when the
  output line after which emission has moved past it completes
  (`span.start <` next content's source start); a join drains interior
  Comment/DocComment entries by span regardless of Placement (first EOL,
  rest own-line-after) and DROPS BlankLine entries inside the joined
  span (NonItem semantics); a doc drained own-line directly above a
  declaration gets ONE breaker blank after it, exempt from blank-drop
  (else it would ATTACH on reparse — R-M2-23 — and fail the gate);
  interior comments force the multi-line form where one exists, else
  hoist; boundary flushes drain still-pending EndOfLine entries own-line
  (the §3.3 rules verbatim). Recorded: join-draining relocates comments
  PAST code — a deliberate override of PLAN.md:240-243's "own-line
  comments keep their position relative to surrounding constructs" for
  joined chains.
- **R-M3-8** End-of-line comments: exactly one space before `//`; comment
  text never reflowed (re-indent only); EOL comments excluded from the
  budget measurement; comment/doc text is echoed byte-for-byte INCLUDING
  any trailing whitespace — the no-trailing-ws invariant is scoped to
  printer-generated whitespace (R-M3-1), keeping the write gate's exact
  ordered sequence and R-M2-19's byte-for-byte doc echo intact.
- **R-M3-9** CLI contract: in-place rewrite via SAME-DIRECTORY temp file +
  `std::fs::rename` — no code path opens the user's file for truncating
  write (law 4; ~10 lines of std, zero crates); `{path}: formatted` per
  changed file on stdout; silent when canonical; `--check` writes nothing,
  prints `{path}: needs formatting`, exits 1 if any file would change;
  two-stage diagnostics gate (lex first — parse() asserts lex-clean,
  src/parser/mod.rs:35-39): lex OR parse diagnostics → exit 1, never
  rewrite, parse never called on a lex-dirty stream (R-M2-22/R-M2-21);
  write-gate failure → exit 2 "internal formatter error", file untouched;
  ANY failed temp-create/write/rename → unlink temp, `error: {path}:
  {io error}` on stderr, NO `formatted` line, exit-2 IO class, original
  byte-identical, remaining files still processed (law 4 — never report
  success on a failed write). A formatter-bug panic (e.g. `literal_src`
  missing token) is the separate internal-bug class: panic → exit 101
  (R-M2-21 precedent), fired before any write.
- **R-M3-10** Echo canon: literal spelling reprinted from source in EVERY
  position — expression Int/Float/Str, PatternKind::Literal, and every
  StringLit (import paths, extern module strings, test names); template
  text reprinted from source with raw `\r\n` inside a part normalized to
  `\n` (AST-safe: the cooked value already normalizes; delivered as
  `Cow<str>` — borrowed on the no-CR path, owned when normalizing, since
  a borrowed slice of raw source cannot carry the rewrite); template
  holes print `${expr}` single-line UNLESS the hole contains a
  forced-multi-line child (then R-M3-19 embedding, hole `}` tight after
  the body's final token); strings/templates budget-exempt; generic
  ARGUMENT lists and declaration generic-PARAMETER lists never wrap.
- **R-M3-11** ADT layout: ≥2 ctors always leading-`|` multi-line; single
  ctor inline (consequence: §3.3's one-line `type Plan` example explodes —
  recorded, PLAN.md's reading). Carve-out: a single-NULLARY-ctor ADT
  keeps its leading `|` INLINE — `type X = | Free` — because a bare
  `type X = Free` reparses as TypeAbstract per R-M2-5 (choice recorded:
  inline with `|`, not exploded; either conforms, inline is the smaller
  deviation from the single-ctor rule).
- **R-M3-12** Spread/rest sigils print tight (`..u`, `...p`, `...rest`).
- **R-M3-13** `ono fmt` shares `check`'s file handling: ≥1 file required,
  UTF-8/4GiB/IO errors exit 2, all files processed, max severity wins.
- **R-M3-14** Single-line blocks: exactly one item + fits + no interior
  comment; uniform across bodies/branches.
- **R-M3-15** Only pipelines wrap: binary/`??`/dot chains and any other
  continuation-style input JOIN to one line; over-budget stays over —
  scoped to chains WITHOUT forced-multi-line children; a match or
  multi-item-block operand embeds its newlines per R-M3-19.
- **R-M3-16** The write gate (§2.5) is part of fmt's contract, not just
  its test suite; its equivalence check lives in a NAMED function with
  direct negative unit tests (T6). Trivia comparison is the ORDERED
  `Vec<(TriviaKind, text)>` (BlankLine filtered), input side taken from
  the pre-parse `lexed.trivia` clone — ordered because emission is
  monotone in source offsets, so it is free and catches cross-declaration
  comment relocation that multiset + AST equality + idempotence all
  miss. Its `strip_spans` equality is order-sensitive over
  `Vec<Arg>`, which structurally forbids labeled-argument reordering —
  the M7 revisit of R-M3-5 must redesign the gate (order-insensitive
  labeled-argument comparison) before normalization can land.
- **R-M3-17** fmt inputs: the CLI clones the lex token stream AND the lex
  trivia table before parse; `fmt::format` requires the tokens (literal
  echo under R-M2-38) and the write gate requires the trivia
  (`ParseOutput.trivia` lacks attached doc runs); `ParseOutput` stays
  frozen. Recorded deviation: the tokens parameter extends PLAN.md:166-169's
  input sentence ("the frozen AST plus the post-doc-move trivia table
  plus the SourceFile") — the token stream is a fourth input, forced by
  R-M2-38 paren-inflated spans.
- **R-M3-18** `strip_spans` lives in ast.rs as the one public span-erasing
  comparison support (used by the write gate and all suites).
- **R-M3-19** Forced-multi-line children EMBED: a forced-multi-line node
  appearing inside a construct with no multi-line form of its own
  (template hole, parenthesized operand, if-condition) embeds its
  mandatory newlines — header stays on the current line, interior lines
  at the child's usual indent steps from the statement's base indent,
  and any enclosing `)` / hole `}` prints tight after the child's final
  token (no paren layer is added where a mandatory delimiter already
  delimits: `if (match n {` — R-M3-6). "Forced multi-line" is RECURSIVE:
  a node is forced multi-line iff it is a match, a 2+-item block, or
  contains one with no single-line form of its own in between (a
  multi-line if counts) — not a shallow two-variant check. R-M3-10's
  single-line-hole and R-M3-15's join claims are scoped to constructs
  without such children. Reparse-safe by construction: holes, parens,
  and match bodies are Skip contexts.

## 7. Non-goals (per PLAN.md scope boundary)

Type checking (M4) · codegen (M6) · argument reordering & every formatter
warning (R-M3-5) · configuration of any kind, ever (§6.4/§15) · any
lexer/parser/AST change beyond T1's `strip_spans` and recorded bugfixes
with regression tests · comment reflowing or column alignment · sorting or
reordering imports/decls/fields · stdin/directory/glob input ·
stdlib · source maps.

## 8. Exit criteria (== PLAN.md M3)

cargo build + cargo test green (debug and release), cargo fmt --check
clean, zero warnings; golden + invariant + property suites green; fmt exit
contract 0/1/2 tested including the lex- and parse-dirty byte-identity
negatives, the write-failure original-intact negative, and the
gate-rejection negatives; all R-M3 rulings recorded in DECISIONS.md; M3
ticked and the M4 section of PLAN.md rewritten with what the formatter
learned.
