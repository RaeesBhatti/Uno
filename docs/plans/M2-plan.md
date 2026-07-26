# M2 implementation plan — the parser

Status: ready for implementation (iteration 5 — review round 3 must-fix
findings resolved).
Ground truth: `ono-spec.md` §2–§13.1 plus §17 surface syntax (draft 0.8 —
T6 parses §13.1 test declarations; §17 is the committed fixture), `PLAN.md`
"NEXT milestone: M2" (normative scope — its inline rulings R-M2-1 … R-M2-20
are the COMPLETE enumeration of M2's pre-derived spec-silent rulings; do not
re-derive them), `DECISIONS.md` (newline token-stream contract, frozen-AST
rulings), `src/ast.rs` (frozen schema), `src/token.rs`, `src/lexer.rs`
(`LexOutput { tokens, trivia, diagnostics }`), `src/diag.rs`
(`Span`/`Code`/`Diagnostic`/`SourceFile`), `src/cli.rs`.

How to use this document: each task in §3 is one self-contained Grok prompt's
worth of work. A Grok prompt built from a task must quote the relevant
signatures from §1, the ruling lines it implements (copy the text from
PLAN.md's M2 section — Grok cannot see this conversation), the file list, the
"do not touch" fences, and the task's definition of done. After every task:
`git diff`, read the code, `cargo build && cargo test` — green before the
next task starts.

Standing fences for every Grok prompt in M2:

- `src/ast.rs` is FROZEN. Do not edit it. If a spec form seems inexpressible,
  stop and report — do not improvise.
- `src/lexer.rs` and `src/token.rs` are done (M1). Do not edit them.
- `src/diag.rs`: only the `Code` enum and its `as_str` may gain variants
  (task T1); the renderer is untouchable.
- Zero external crates in the compiler core (DECISIONS.md). Dev-deps insta +
  proptest already exist for tests.
- No `unsafe`, no panics on user input (recovery, never `unwrap` on token
  stream contents), spans on every node and diagnostic.
- `cargo build && cargo test` green, `cargo fmt`-clean, zero warnings, at
  the end of every task.

## 1. Design — data structures and API at signature level

### 1.1 Public surface (law 7: minimal)

`src/parser.rs` exports exactly two items:

```rust
/// Result of parsing one file. `trivia` is the lexer's table with attached
/// doc runs REMOVED (ownership rule, DECISIONS.md — one copy ever).
pub struct ParseOutput {
    pub module: Module,
    pub trivia: Vec<Trivia>,
    pub diagnostics: Vec<Diagnostic>,
}

/// Precondition (phase gate, ruling R-M2-21): `lexed` came from
/// `lexer::lex(file)` — i.e. (a) it has ZERO diagnostics AND (b) it belongs
/// to THIS file: the first token's span carries `file.id` (one assert, one
/// line, next to the lex-clean assert). The identity assert is a BEST-EFFORT
/// guard, not a type-level guarantee: `LexOutput`'s fields are pub and
/// `FileId` is a plain u32 wrapper, so a mismatched pairing remains
/// constructible — two same-id files with different text, or a stream mixed
/// after token 0, pass the assert and would render diagnostics against the
/// wrong source. The assert catches the realistic defect (a whole-output
/// swap under distinct FileIds) at proportionate cost; true
/// unrepresentability would require `parse()` to lex internally or an
/// unforgeable witness type — deliberately not done, because the CLI's
/// phase gate needs the lex diagnostics before deciding to parse. Both
/// conditions asserted loudly — a lex-dirty or wrong-file token stream is a
/// caller bug, never a user error.
pub fn parse(file: &SourceFile, lexed: LexOutput) -> ParseOutput
```

`src/lib.rs` gains `pub mod parser;`. Nothing else is public — every grammar
function, the cursor, recovery, and the mode stack are private.

### 1.2 Internal parser state

```rust
struct Parser<'a> {
    file: &'a SourceFile,          // DocLine.text slicing (R-M2-19) + line_col arithmetic for doc attachment (§1.7)
    tokens: Vec<Token>,            // ends with Eof (lexer invariant)
    pos: usize,
    modes: Vec<NewlineMode>,       // §2.4 contract, PLAN.md item 11
    depth: u32,                    // ONE shared counter, R-M2-18, limit 500
    delim_depth: u32,              // ABSOLUTE open-delimiter counter, maintained in `bump`
                                   // (the single consumption point): +1 on every consumed
                                   // `(`/`[`/`{`, saturating -1 on every consumed `)`/`]`/`}`.
                                   // Template tokens count too — hole delimiters live INSIDE
                                   // TemplateHead/Middle/Tail token kinds, never as
                                   // LBrace/RBrace, so: TemplateHead +1 (opens a hole),
                                   // TemplateTail saturating -1 (closes one), TemplateMiddle
                                   // net 0 (closes one, opens the next), TemplateComplete 0.
                                   // Without this, an error inside a multi-line hole sits at
                                   // entry depth, resyncs at a hole-interior Newline, and
                                   // cascades. Deliberately NOT unwound by Abort — recovery
                                   // reads it (entry-depth rule below). Lookahead (peek/nth,
                                   // the R-M2-8 scan) never touches it.
    in_guard: bool,                // R-M2-29: true exactly while parsing a match guard AND not
                                   // inside any delimiter/template hole opened within the guard
                                   // itself. Set by match_expr around the guard parse; saved,
                                   // cleared, and restored by every with_mode push (each
                                   // delimiter or hole open pushes a mode, so with_mode is the
                                   // single carrier — the flag survives operator recursion but
                                   // not delimiter entry, which is the definition of "top level")
    trivia: Vec<Trivia>,           // doc runs removed as they attach
    diags: Vec<Diagnostic>,
}

enum NewlineMode { Skip, Keep }    // pushed/popped by with_mode

/// "A diagnostic was already recorded; unwind to the nearest recovery
/// point." Carries nothing — the diagnostic is the record (law 4). There is
/// NO error AST node: the frozen schema has none (ruling R-M2-22 — a failed
/// construct is dropped; EVERY consumer of a Module with nonempty parse
/// diagnostics is barred — M3 fmt and M4 check alike — so nothing ever
/// reads the partial Module).
struct Abort;
type PResult<T> = Result<T, Abort>;
```

Cursor and infrastructure (all private; signatures fixed here so tasks
compose):

```rust
fn peek(&self) -> &Token;                       // mode-aware: Skip skips Newline
fn nth(&self, n: usize) -> &Token;              // mode-aware lookahead
fn bump(&mut self) -> Token;                    // mode-aware: consumes exactly the token `peek`
                                                // would return — peek and bump can NEVER disagree,
                                                // in either mode — maintaining `delim_depth` across
                                                // every token it advances over (Skip-mode Newlines
                                                // are depth-neutral, so skipping them is safe);
                                                // saturates at Eof: never advances past it
fn eat(&mut self, kind: &TokenKind) -> bool;    // punctuation/keyword kinds only (no payload)
fn expect(&mut self, kind: &TokenKind, ctx: &str) -> PResult<Token>;  // ditto: payload-free kinds only
fn expect_lower(&mut self, ctx: &str) -> PResult<LowerName>;  // LowerIdent(_) carries a payload,
fn expect_upper(&mut self, ctx: &str) -> PResult<UpperName>;  // so ident expectation gets its own helpers
fn with_mode<T>(&mut self, m: NewlineMode, f: impl FnOnce(&mut Self) -> T) -> T;
fn with_depth<T>(&mut self, span: Span, f: impl FnOnce(&mut Self) -> PResult<T>) -> PResult<T>;
                                                // R-M2-18: increment, check limit 500 (→ E0024 Abort),
                                                // run f, decrement on BOTH Ok and Err paths — depth is
                                                // balanced across Abort unwinding by construction,
                                                // exactly parallel to with_mode. (No Drop guard: a
                                                // guard holding &mut the parser cannot coexist with
                                                // the recursive &mut self calls it protects.)
fn error(&mut self, code: Code, span: Span, msg: String, hint: Option<String>) -> Abort;
fn report(&mut self, code: Code, span: Span, msg: String, hint: Option<String>);
                                                // records the diagnostic WITHOUT aborting — the
                                                // report-and-continue path (e.g. T2/T6's E0022:
                                                // diagnose, keep parsing the declaration). All
                                                // diagnostics flow through error/report; never a
                                                // raw diags.push at a call site.
fn sync_decl(&mut self, entry: u32);        // module level; `entry` = delim_depth recorded at decl entry
fn sync_block_item(&mut self, entry: u32);  // block level; `entry` = delim_depth recorded at item entry
fn take_doc_run(&mut self, decl_start: Span) -> Vec<DocLine>;  // R-M2-15/19/23; takes a Span
                                // (Copy) not &Token — §1.7 needs only the position for
                                // line_col, and a &Token parameter borrow-conflicts at the
                                // natural call site `self.take_doc_run(self.peek())`
```

Recovery entry-depth rule (both `sync_*` functions): the module-level decl
loop and the block-item loop each record `self.delim_depth` at construct
ENTRY (before the first token of the decl/item) and pass it to their sync
function on Abort. Both sync functions scan raw tokens via `bump` — and
because `bump` is mode-aware (it consumes exactly what `peek` would return,
§ above), the raw-scan property is not free; it rests on a stated
invariant: `with_mode` restores the mode stack on BOTH Ok and Err paths, so
by the time `sync_decl`/`sync_block_item` run, every mode frame opened
inside the failed construct has already popped during Abort unwinding, and
the ambient mode at both catch sites is Keep (the module base mode for the
decl loop; the block's own Keep frame for the item loop). The scan
therefore observes every raw Newline, and `bump` keeps `delim_depth`
current throughout. Sync targets are honored only once `delim_depth` has
returned to the recorded entry value: for `sync_block_item` the targets are
a Newline — CONSUMED by sync (it is the item separator; the item loop
resumes at the next item's first token) — or the block's closing `}` (left
unconsumed, `block()` owns it); for `sync_decl` a line-start decl keyword
(left unconsumed). "Closer" throughout includes the template hole kinds
(§ delim_depth above): a TemplateTail closing a hole opened before the
error behaves exactly like `)`/`]`/`}`. A closer that would take
`delim_depth` BELOW the entry value counts as having reached it: sync stops
immediately, leaving that closer unconsumed — it is the ENCLOSING
construct's closer, not the failed construct's (this clamp is also what
keeps `sync_decl` from underflowing or resyncing onto tokens inside
record-type braces when an error precedes a stray `}`). Because
`delim_depth` is absolute and never unwound by Abort, delimiters consumed
BEFORE the error point still count: in a block `let x = [` NEWLINE `1,`
NEWLINE `,` … the `[` was consumed before the error, the bare `,` sits at
entry+1, so the list's remaining interior Newlines are ignored, the scan
consumes through `]` (back to entry), then consumes the following Newline
and returns — exactly ONE diagnostic for the construct, the item loop
resumes on the next item (T8's `recovery_block_interior`). The same holds
with a template in place of the list: in a block `let` whose multi-line
template hole breaks (T8's `recovery_template_hole`), the TemplateHead
consumed before the error holds the hole interior at entry+1, so
hole-interior Newlines are ignored and an enclosing TemplateTail clamps the
scan like any other enclosing closer — never a mid-template resync. A
start-point-relative counter would get this wrong; the entry-depth
recording is load-bearing.

Recovery progress invariant (PLAN.md item 14): both `sync_*` functions
consume at least one token past the error point BEFORE scanning for a sync
target — a parse error at a token that is itself a sync target must not
loop. The invariant has exactly TWO named exceptions, checked in order
BEFORE the forced initial consume:

1. Eof: `bump` saturates at Eof, and both `sync_*` functions terminate
   immediately when the current token is already Eof (otherwise "consume
   one token past the error" is unsatisfiable for e.g. `let x =` at end of
   file).
2. Enclosing closer: if the CURRENT token is a closer that would take
   `delim_depth` below the entry value, sync consumes NOTHING and returns
   immediately, leaving the closer for the enclosing construct. The clamp
   applies to the error token itself, not only to the scanning phase —
   otherwise `function f(): Nil {` NEWLINE `let x = }` has the forced
   initial consume eat the block's own `}`, absorb the following items
   into f's body, and cascade a spurious missing-`}` at Eof. Termination
   is preserved: the decl/item loop exits on that closer (the block item
   loop sees `}` and `block()` consumes it), so no hang. Hand-trace of
   `function f(): Nil {` NL `let x = }` NL `let y = 1` NL `}`: expr sees
   `}` → ONE diagnostic for the failed let; sync returns immediately, `}`
   unconsumed; `block()` consumes it and f's body closes there; `let y = 1`
   then parses cleanly as a module-level declaration; the final `}` — the
   source genuinely contains one more closer than opener — gets its own
   honest module-level diagnostic. No cascade, no absorbed items, no
   fabricated missing-`}`: every diagnostic maps to a real defect. (The
   alternative — consuming the error-position `}` as junk so `let y` stays
   inside f's body — would fabricate a missing-`}` at Eof on the common
   mid-edit spelling `function f(): Nil {` NL `let x = }` EOF; rejected:
   the parser cannot know the closer is junk, and treating it as the
   enclosing closer is the only choice that never absorbs following
   declarations and never invents an unclosed block.)

### 1.3 Grammar functions (recursive descent + Pratt)

```rust
fn module(&mut self) -> Module;                          // §11.1, R-M2-1
fn import(&mut self) -> PResult<Import>;                 // 3 forms; `from` contextual
fn decl(&mut self) -> PResult<Decl>;                     // doc → export? → async? → kind dispatch
fn function_decl(...) -> PResult<FunctionDecl>;          // §5.1, §3.6, §8.1
fn type_decl(...) -> PResult<Decl>;                      // R-M2-3/4/5 RHS classification
fn ctor(&mut self) -> PResult<Ctor>;                     // §3.3 three forms
fn let_decl(...) -> PResult<LetDecl>;                    // plain name only (DECISIONS.md)
fn extern_decl(...) -> PResult<ExternDecl>;              // §12.2, Keep mode
fn test_decl(...) -> PResult<TestDecl>;                  // §13.1, R-M2-2

fn type_expr(&mut self) -> PResult<TypeExpr>;            // §3.2–§3.6
fn type_args(&mut self) -> PResult<Vec<TypeExpr>>;       // `<…>` Skip mode; R-M2-20 Ge split
fn generic_params(&mut self) -> PResult<Vec<UpperName>>; // `<T, U>` on decls

fn expr(&mut self) -> PResult<Expr>;                     // = expr_bp(0)
fn expr_bp(&mut self, min_bp: u8) -> PResult<Expr>;      // Pratt loop, §4.3 table
fn primary(&mut self) -> PResult<Expr>;
fn call_args(&mut self) -> PResult<Vec<Arg>>;            // Arg::{Labeled,Bare,Spread}
fn paren_group_or_lambda(&mut self) -> PResult<Expr>;    // R-M2-8 scan-ahead
fn record_or_block(&mut self) -> PResult<Expr>;          // §2.5 classifier
fn is_record_open(&self) -> bool;                        // first non-Newline: `ident :` | `...` |
                                                         // `..` (DotDot — DELIBERATELY in the set,
                                                         // ruling R-M2-32:
                                                         // `{ ..p, … }` must take the RECORD path so
                                                         // the record parser's E0027 "`...p`" hint
                                                         // fires; classified as a block it would die
                                                         // on a hint-less E0011 at `..`) | `}`
fn block(&mut self) -> PResult<Block>;                   // Keep mode; R-M2-10
fn required_block(&mut self, pos: BlockPos) -> PResult<Block>;  // R-M2-9 wording per position
fn if_expr(&mut self) -> PResult<IfExpr>;                // R-M2-11
fn match_expr(...) -> PResult<Expr>;                     // Skip mode body; ≥1 arm
fn template(&mut self, tag: Option<TemplateTag>) -> PResult<Template>;

fn pattern(&mut self) -> PResult<Pattern>;               // §4.5, all forms
fn let_lhs(&mut self) -> PResult<LetLhs>;                // Name | Record | Ctor class
fn block_let(&mut self) -> PResult<BlockLet>;
```

`BlockPos` is a private two-variant enum (`IfBranch`, `Body`) selecting the
R-M2-9 message wording (`{ Nil }` hint only on branches).

### 1.4 Pratt binding powers (§4.3, from the plan's level list)

One private table; higher binds tighter. `=>` (level 12) is never a Pratt
operator — lambdas are resolved by the R-M2-8 `(`-scan. The lambda BODY is
parsed with `expr_bp(0)`: spec §4.3 puts `=>` at level 12, loosest and
right-associative, so the body extends to the construct's end —
`(x) => x + 1 |> f` groups the Pipe INSIDE the body (a tighter body bp would
silently pipe the lambda itself; T4 owes the AST assert). The stray-`=>`
E0020 check is R-M2-8's GENERAL rule, implemented once in the `expr_bp`
loop: `FatArrow` has no lbp, so whenever an expression just completed and
`=>` follows — in ANY position: block item, call arg, group interior,
module-level `let` value, record-field value, list element — the parser
emits E0020 with the "lambda parameters need parentheses: `(x) => ...`"
hint. The only exemptions are where the grammar itself expects `=>` at that
point: a match arm's arrow after its pattern, and the top level of a
match-guard expression (`in_guard`, ruling R-M2-29, §4). Do NOT narrow the
check to an enumerated position list — that silently downgrades
`let f = x => x + 1` at module level, `{ a: x => 1 }`, and `[x => 1]` to a
hint-less generic error.

| §4.3 level | tokens | bp (l, r) | notes |
|---|---|---|---|
| 1 postfix | `(` `.` `?.` | 21 (postfix loop) | call/Field/OptField; also template-tag fold (R-M2-12) |
| 2 prefix | `!` `-` `await` | r = 19 | operand = level-1/2 expr, so `await t?` = `(await t)?` per §8.3 |
| 3 | `*` `/` `%` | (17, 18) | left |
| 4 | `+` `-` | (15, 16) | left |
| 5 | `<` `<=` `>` `>=` | (13, 14) | left; chaining parses, M4 rejects (R-M2-26) |
| 6 | `==` `!=` | (11, 12) | left |
| 7 | `&&` | (9, 10) | left |
| 8 | `\|\|` | (7, 8) | left |
| 9 | `??` | (6, 5) | RIGHT-assoc |
| 10 | `\|>` `\|?>` | (3, 4) | left, mixable; stage validated structurally (R-M2-6 → E0015) |
| 11 postfix | `?` | 2 (postfix loop) | R-M2-16, restated as a TOTAL two-way classification of the token after postfix `?` (every `TokenKind` falls in exactly one bucket, no third): **(extend)** another `?` — the level-11 loop itself; **(E0016)** any token the Pratt/postfix machinery would otherwise treat as extending the expression — every binary/pipe operator (`+`, `\|>`, `??`, `==`, …), the level-1 postfix tokens `(` `.` `?.`, and a span-adjacent TemplateHead/TemplateComplete (the tag fold) — errors with the `(e?) + 1` parens hint; in particular `e?(x)` is E0016 (hint `(e?)(x)`), NEVER `Call(Propagate(e))` — `(` has lbp 21 in the postfix loop, so this needs an explicit stop; **(end normally)** ANY other token ends the expression — `)`, `]`, `}`, `,`, Newline, TemplateMiddle/Tail, Eof, arm `=>`, and explicitly `{`: a `?`-suffixed match scrutinee (`match f(x)? { … }`) parses, `?` placement legality being M4/M5 (§5). E.g. `… \|> result.mapErr(to: IoError)?` followed by Newline (spec17), `f(e?, x)`, `(e?)` are all legal |

`return`/`assert` are lowest-precedence prefix forms taking a full
`expr_bp(0)` operand (ruling R-M2-25); `panic`/`inspect` require exactly one
parenthesized operand (R-M2-17 → E0025).

### 1.5 Newline mode discipline (DECISIONS.md contract + PLAN.md item 11)

Push **Skip** on: `(`, `[`, match body `{`, confirmed record-literal `{`,
record-pattern `{`, record-type `{`, generic `<…>`, template hole, and the
named-import `{…}` (`import { type A, B } from "x"` is a comma-separated
list like every other Skip context — R-M2-14 covers import items, and
`type A` is not a §2.4 continuation token, so a wrapped multi-line named
import needs Skip or its interior Newlines error). Push **Keep** on: block
`{`, extern block `{`. The ambient/base mode — module level — is **Keep**,
seeded as the bottom of the mode stack and never popped. Both the
import-brace Skip context and the ambient Keep base mode are spec-silent,
syntax-affecting choices and carry a ruling number: **R-M2-30** (§4). The
`is_record_open` lookahead itself skips Newlines (the §17 `fields: {`
NEWLINE `name:` case — DECISIONS.md rationale). In Keep mode a Newline
terminates the current construct; module level and block interiors are
newline-separated. T9 owes the extension of DECISIONS.md's ONE normative
newline-contract statement with both R-M2-30 clauses (both are currently
absent there).

### 1.6 Parse diagnostic codes (proposed allocation — ruling R-M2-24)

Extends `diag::Code` (E0001–E0010 are M1 lexical). Final numbering recorded
in DECISIONS.md at implementation; messages follow the M1 standard (specific,
§15 hints only when the suggested edit is right):

| Code | Meaning |
|---|---|
| E0011 | unexpected token (generic expected/found; covers `else 5`, `()` bare, `_` in expression, keyword as binder, `match x { }` zero arms — ruling R-M2-31, missing extern return type) |
| E0012 | import after the first declaration (R-M2-1) |
| E0013 | bare expression at module level (R-M2-1) |
| E0014 | malformed type declaration (`Name()`, mixed named/unnamed ctor params, `\|` after a non-reinterpretable RHS, `(Int)` with no `=>` — R-M2-3/4/5) |
| E0015 | invalid pipeline stage (§4.4 sentence; R-M2-6) |
| E0016 | `?` continued mid-expression without parens (R-M2-16; hint `(e?) + 1`) |
| E0017 | record literal where a block is required (R-M2-9; wording per `BlockPos`) |
| E0018 | block must end with an expression (R-M2-10; hint: end with `Nil`) |
| E0019 | invalid pattern (Float literal → guards hint; `-1` → R-M2-13; `Ctor()`; rest not last) |
| E0020 | malformed lambda (`x => …` → "lambda parameters need parentheses: `(x) => ...`"; R-M2-8) |
| E0021 | template tag error (non-adjacent → adjacency hint; depth > 2 — R-M2-12) |
| E0022 | `export` illegal on this declaration (extern/test; §11.1) |
| E0023 | malformed import (named item must be Upper — functions are called qualified; alias must be lowercase) |
| E0024 | nesting too deep (R-M2-18, limit 500) |
| E0025 | keyword-form operand error (`panic()`/`panic(a, b)`/`panic "m"`; bare `return` — R-M2-7/17) |
| E0026 | module-qualified Upper reference `mod.Ctor` / `mod.Type` (hint: `import { type T, Ctor } from "…"` — DECISIONS.md) |
| E0027 | wrong spread form for context (`f(...u)` → `..u`; `{ ..p }` → `...p`; `[...xs]` → lists have no spread) |

### 1.7 Doc attachment mechanics (R-M2-15/19 + new ruling R-M2-23)

`take_doc_run` attaches the maximal run of `DocComment` trivia whose line
numbers are consecutive, whose last line is exactly the line above the
declaration's first token (export/async markers included), AND each of whose
entries is the FIRST content of its source line — mechanically: no token
other than Newline or Eof begins on the trivia entry's line (equivalently:
no token starts on that line before the trivia entry). Newline and Eof must
be exempt because the lexer's Newline token span starts at the terminating
`\n` itself, so `line_col` places a doc-only line's own Newline token on
that very line — and an unterminated final line owns Eof; without the
exemption no doc comment would ever attach. Hand-trace: `/// d` NEWLINE
`let x = 1` — the only token beginning on the doc line is its Newline, so
the run attaches to `x`. Judged with the same `SourceFile::line_col`
arithmetic as the consecutive-lines check. The lexer records `///` as
DocComment at ANY line position, so without the first-content clause a
trailing doc after code — `let a = 1 /// note` NEWLINE `let b = 2` — sits
exactly one line above `b` (and `let`, `a`, `=`, `1` all begin on its line,
so the clause rejects it), gets attached to `b`, and is deleted from the
table: a silent misattribution on a clean-parsing file that M3 would then
reprint in the wrong place.
Such a trailing doc attaches to NOTHING and stays in the trivia table.
Judged by line numbers via `SourceFile::line_col`, so blank lines AND
interleaved `//` comments both break attachment mechanically (R-M2-23 makes
R-M2-15's "immediately preceding" testable and total). Attached trivia entries are REMOVED from the
table (ownership rule); unattached doc runs stay, not an error.
`DocLine.text` = the raw source slice of the trivia span minus the leading
`///`, no trimming (R-M2-19).

### 1.8 File split

Start as a single `src/parser.rs` (mirroring lexer.rs style, inline
`#[cfg(test)]` tests). Checkpoint after T5: if the file exceeds ~2500 lines,
T6 begins with a mechanical split into `src/parser/{mod,decl,expr,pat}.rs`
(mod: cursor/modes/recovery/module/imports/doc; decl: declarations + type
expressions; expr: Pratt + primaries + blocks/if/match/templates; pat:
patterns). No logic changes in the split commit-step; tests move with their
subject.

## 2. Ordered task breakdown (one Grok prompt each)

Dependencies are strictly linear: T1 → T2 → … → T8. Each task lands
compiling code with its own inline tests, green tree. Forms not yet
implemented in an intermediate task fail with an honest generic E0011 (never
a panic or a silent skip); those stubs are enumerated per task and burned
down by name.

Zero-warnings gate, ahead-of-caller helpers: some helpers land before their
first non-test caller (T1's `sync_block_item` has no caller until blocks
exist in T5; T3's `pattern`/`let_lhs` are called only from `#[cfg(test)]`
tests until T5), which would fail the per-task zero-warnings gate as
dead_code. The ONE sanctioned suppression: such a helper carries a
temporary `#[allow(dead_code)] // removed in T5` annotation naming the task
that wires its first caller. No other warning suppression is authorized,
and T5's definition of done includes: zero `#[allow(dead_code)]` remain in
`src/parser*`.

### T1 — skeleton: E-codes, cursor, modes, recovery, imports

Files: `src/diag.rs` (Code enum + `as_str` only), `src/parser.rs` (new),
`src/lib.rs` (one line).
Spec: §11.1 imports (ono-spec.md:1028-1050), §2.4/§2.6 (`from` contextual —
DECISIONS.md), PLAN.md item 1 + 14.

- Add Code variants E0011–E0027 per §1.6 with doc comments.
- `Parser` state, cursor, `with_mode`, `with_depth` (closure form per §1.2:
  increment, check limit 500 → E0024 Abort, run, decrement on both Ok and
  Err), `error` + `report`, `expect_lower`/`expect_upper`, the
  `delim_depth` counter in `bump` (delimiters AND template kinds:
  TemplateHead +1, TemplateTail saturating -1, TemplateMiddle net 0,
  TemplateComplete 0 — §1.2), `sync_decl`/`sync_block_item` (the absolute
  entry-depth recovery rule per §1.2 — record depth at construct entry,
  honor sync targets only at entry depth: the Newline target is consumed,
  closer targets are left unconsumed; clamp on a would-go-below-entry
  closer) with the progress invariant and its TWO ordered exceptions
  checked before the forced initial consume (Eof; enclosing closer at the
  error token — both per §1.2), `take_doc_run` per §1.7 (including the
  first-content-of-line check with its Newline/Eof exemption).
- `parse()` + `module()`: imports first (all three `ImportKind` forms;
  `import` after a declaration → E0012; item casing → E0023 with the
  "functions are called qualified" hint; alias casing → E0023); declaration
  dispatch stub: every decl keyword → E0011 "not yet implemented in this
  build" + `sync_decl`; a non-declaration token at module level → E0013.
- Inline tests: three import forms (AST equality); `import { parse } from
  "std/json"` E0023 + hint; `import "std/option" as Opt` E0023; import
  below a stub decl → E0012; recovery progress: two adjacent malformed
  DECLARATIONS — decl-keyword-led lines, e.g. `type = |` on two adjacent
  lines, matching PLAN.md's normative regression — yield exactly two
  diagnostics and terminate. (Non-keyword garbage lines are NOT a valid
  input for this test: `sync_decl` scans for the next line-start decl
  keyword, so arbitrary garbage syncs to Eof with one diagnostic.)

DoD: build+test green; `Code::as_str` total; no CLI change; no other file
touched.

### T2 — type expressions, `type` declarations, extern blocks

Files: `src/parser.rs` only.
Spec: §3.2 record types (:229), §3.3 (:278-326), §3.4 (:328-341; fence
interior :331-333, the Handler line itself :333:
`type Handler = (Request) => AsyncResult<Response, HttpError>`), §3.6
(:422-437), §12.2 (:1118-1159). Rulings R-M2-3, R-M2-4, R-M2-5, R-M2-18,
R-M2-20; export legality (E0022) and PLAN.md item 2/3.

- `type_expr`: Named + `type_args` (Skip mode; Ge split R-M2-20 — when
  expecting `>` and seeing `Ge`, consume as `Gt` and synthesize `Eq` at the
  second byte), Record (Skip mode), Function (`(T, U) => R`, `() => Nil`),
  Nil; `(Int)` with no `=>` → E0014 (R-M2-4); LowerIdent followed by `.` in
  type position → E0026 with the `import { type T, Ctor } from "…"` hint
  (the DECISIONS.md `http.HttpError` case — must NOT fall through to a
  generic E0011).
- `type_expr` — the recursive entry point — is wrapped in `with_depth`
  (R-M2-18: the ONE counter shared by expression/type/pattern/block
  recursion; the ruling is not expression-only). Definition of done
  includes: deeply nested type syntax (`type X = ` + ~600 × `List<`) yields
  E0024, never a stack overflow.
- `type_decl` RHS classification exactly per R-M2-3 (leading `|`; `{`/`(`/
  `Nil`; Upper+`(`; type-expr-then-`|` reinterpretation for bare Upper only);
  lone bare Upper = abstract (R-M2-5). `ctor()`: Shape (≥1 named field —
  never empty, M1 invariant), Payload, Nullary; `Name()` → E0014; mixed
  named/unnamed → E0014 citing §3.3's two forms.
- `generic_params` on both decl kinds; multi-line leading-`|` ADTs (the §2.4
  suppression pass already joined them — assert no Newline handling needed).
- `extern_decl`: Keep mode; `ExternFn` with `as` rename, required return type
  (missing → E0011 naming the requirement), labeled+annotated params
  (`Param`), member doc via `take_doc_run`.
- `decl()` export handling: `export` legal on Function/TypeAdt/TypeAbstract/
  Let only; `export extern` → E0022 via `report` AND the declaration still
  parses (not silently accepted with export dropped, not lost). The
  `export test` half of E0022 lands in T6 with `test_decl` itself — at T2
  the `test` keyword is still a stub, so "still parses" is unsatisfiable
  here.
- Inline tests: one per R-M2-3 classifier branch asserting AST shape (Named
  w/ args, nested generics `List<List<Int>>` — two `Gt` tokens, no GtGt token
  exists so no split needed — record RHS, `type X = Nil`, §3.4 Handler
  verbatim, `() => Nil`); all three ctor forms; single-line + multi-line
  ADT; generic abstract type; `type X = List<Int> | Y` → E0014; both §12.2
  extern blocks verbatim; extern-without-return-type; `Ge`-split unit
  (`type X = List<Int>= …` shape at type level: use `let` when available —
  keep as a type_args unit test here); `export extern` negative (E0022 +
  extern block still in the AST); type-position E0026: an annotation
  spelling `http.HttpError` → E0026 with the import hint asserted;
  type-position depth: `type X = ` + ~600 × `List<` → E0024, no crash
  (R-M2-18 wired into `type_expr`).

### T3 — patterns

Files: `src/parser.rs` only.
Spec: §4.5 (:556-595). Rulings R-M2-13, R-M2-18; PLAN.md items 9/10; frozen
pattern schema (`CtorPattern` neutral args, `ListRest` last-only by shape).

- `pattern()`: Wildcard, Binding, Literal (Int/Str/Bool/Nil), Ctor (Named/
  Bare args; nullary = bare Upper; `Ctor()` → E0019), Record (Pun/Named,
  Skip mode), List (`[]`, `[x]`, `[x, ...rest]`, `[x, ..._]`; rest not last
  → E0019), `p as name`. Float literal → E0019 + guards hint; `-` before Int
  → E0019 (R-M2-13). Trailing commas per R-M2-14.
- `pattern()` — the recursive entry point — is wrapped in `with_depth`
  (R-M2-18: the ONE counter shared by expression/type/pattern/block
  recursion; the ruling is not expression-only). Definition of done
  includes: a deeply nested pattern (~600 × `Some(`) yields E0024, never a
  stack overflow.
- `let_lhs()`: Name / Record / Ctor class only (LetLhs shape).
- Inline tests: one per form incl. nested patterns
  (`Rect(w: width, h: _)`, `{ name, active: a }`, `Some(42) as s`), plus all
  four negatives above and `..rest` (DotDot) misuse in a list pattern;
  pattern-position depth: ~600 × `Some(` nesting → E0024, no crash
  (R-M2-18 wired into `pattern`).

### T4 — Pratt expression core: operators, calls, simple primaries

Files: `src/parser.rs` only.
Spec: §4.3 (:481-521), §4.4 (:523-554), §2.6 keyword forms (:195-205), §4.6
lambdas (:597-609), §3.2 record literals, §6.3 (:773-787). Rulings R-M2-6,
R-M2-7, R-M2-8, R-M2-16, R-M2-17, R-M2-25 (new), R-M2-26 (new), R-M2-29
(new — guard carve-out, wired in T5), plus E0026/E0027 negatives.

- `expr_bp` with the §1.4 table; prefix `!`/`-`/`await`; binaries; `??`
  right-assoc; pipes with structural stage validation (Var / Field chain /
  CtorName / Call → pass; else E0015 with the §4.4 sentence); postfix `?`
  loop with the R-M2-16 stop-and-error rule (E0016).
- Level-1 postfix loop: `Call` + `call_args` (label on LowerIdent+Colon
  lookahead; `..e` spread; `...e` → E0027; bare otherwise), `.name`,
  `?.name`; `.Upper` AND `?.Upper` after any expression → E0026 with the
  import hint (the frozen OptField carries a LowerName, so `x?.Circle` must
  error here, never fall to a hint-less generic error).
- Primaries: literals, Nil, Var, CtorName, list literals (`[...xs]` →
  E0027), `paren_group_or_lambda` (R-M2-8 scan to matching `)` tracking
  `(`/`[`/`{` nesting; `=>` after → lambda with optional param annotations;
  `()` not before `=>` → E0011 "empty parentheses are not an expression");
  record literal via `is_record_open` (fields + `...spread`; `..p` → E0027
  from the RECORD path — DotDot is in the classifier set, ruling R-M2-32,
  §1.3; no puns);
  stray `=>` after any completed expression → E0020 hint via the GENERAL
  R-M2-8 rule, implemented once in the `expr_bp` loop (§1.4): module-level
  `let` values, record-field values, list elements, block items, call args,
  and group interiors all get the hint — no enumerated position list. The
  only exemptions are grammar-expected `=>` positions: match-arm arrows and
  the guard top level (`in_guard`, ruling R-M2-29, §4 — wired in T5). The
  lambda body parses with `expr_bp(0)` (§1.4 — body extends to the
  construct's end).
- Keyword forms: `return e` (full-expr operand; bare `return` → E0025,
  R-M2-7), `assert e` (full-expr operand), `panic(e)`/`inspect(e)` (exactly
  one parenthesized operand; zero/two/unparenthesized → E0025). `async` in
  expression position → E0011 (no async lambdas — new ruling R-M2-28).
- STUBS remaining after T4 (each → honest E0011): `{` block-classified
  openers, `if`, `match`, template tokens in primary position. Enumerated in
  the task report.
- Inline tests — the grouping asserts (AST shape, not just parses):
  `a ?? b ?? c` right; `a + b * c`; `!x.f`; relative ordering of levels
  5–8, which no other scheduled test spans: `a == b || c && d` ≡
  `Or(Eq(a, b), And(c, d))` and `a < b == c` ≡ `Eq(Lt(a, b), c)` (per
  §4.3 — swapping any two of the `<`/`==`/`&&`/`||` binding powers must
  fail at least one of these); keyword-form POSITIVES with operand shape
  asserted (the E0025 negatives alone never pin the happy path):
  `return Err(e)` ≡ `Return(Call(Err, [e]))`, `assert x == 1` with the
  full `Eq` operand, `panic(msg)` ≡ `Panic(Var(msg))`, `inspect(user)` ≡
  `Inspect(Var(user))`; `(e?) + 1`; `a + b?` ≡
  `(a + b)?`; `e? + 1` → E0016; `e?(x)` → E0016 with the `(e?)(x)` hint
  (the level-1 `(` stop in R-M2-16's total classification, §1.4 — never
  `Call(Propagate(e))`); `x |> f? |> g` → E0016; mixed `|>`/`|?>`
  left-assoc; `x |> Some`, `x |> a.b.c` pass; `x |> 5` → E0015;
  `(x) => x + 1 |> f` AST-asserted with the Pipe INSIDE the lambda body
  (the `expr_bp(0)` body clause, §1.4);
  `emp?.manager?.name ?? "no manager"` (§6.3 :782) OptField spine under one
  `??`; `await` groupings deferred to T7's fixture asserts but unit-test
  `await f(x: 1)?` here; call-arg forms incl. `..u` spread and labels;
  lambda spellings (zero/one/multi/annotated params); record-spread
  POSITIVE: `{ ...p, x: 1 }` with an AST assertion on the spread + field
  (the owed PLAN.md `...p` positive — the E0027 cases cover only the
  negatives); E0026 (both `.Upper` and `?.Upper`)/E0027/E0025 negatives.

### T5 — records-vs-blocks, blocks, `if`, `match`, templates

Files: `src/parser.rs` only.
Spec: §2.5 (:183-193), §4.2 (:466-479), §4.5 match (:556-563), §2.3
templates (:115-151). Rulings R-M2-9, R-M2-10, R-M2-11, R-M2-12, R-M2-14,
R-M2-27 (new), R-M2-29 (new), R-M2-31 (new — zero-arm match), R-M2-32 (new
— DotDot in the classifier); DECISIONS.md newline contract (hole rule,
classification lookahead).

- `record_or_block` everywhere `{` appears in expression position (general
  positions: both readings legal). `block()`: Keep mode; items
  newline-separated; `block_let` with `let_lhs` + annotation; last item must
  be an expression (ends with `let` → E0018, R-M2-10).
- `required_block(pos)`: R-M2-9 — any record-classified `{` (empty, `ident:`
  first, `...` first, `..` first per the §1.3 classifier set) → E0017 with
  per-position wording (`{ Nil }` hint on if/else branches only).
- `if_expr`: parenthesized condition required (R-M2-11); branches via
  `required_block`; `else` → block or `if` (frozen `ElseBranch`); `else 5` →
  E0011.
- `match_expr`: scrutinee `expr()` (a `{` scrutinee follows the general §2.5
  rule — new ruling R-M2-27), Skip-mode body, comma-separated arms
  `pattern (if guard)? => expr`, trailing comma, zero arms → E0011 (ruling
  R-M2-31).
  Guard rule (ruling R-M2-29, §4): "top level of a guard" is defined
  operationally — NOT inside any delimiter opened within the guard itself —
  and is carried by the named parser state `in_guard` (§1.2): `match_expr`
  sets it around the guard parse, and every `with_mode` push (every
  `(`/`[`/`{`/template-hole opened during the guard) saves, clears, and
  restores it. Crucially the flag SURVIVES operator recursion: in
  `Pro(n) if isBig(n) && (n > 10) => big()` the `&&`'s right operand starts
  at `(` while `in_guard` is still true (the group's own interior is
  cleared only AFTER the classification decision), so the R-M2-8 `(`-scan
  sees the disable and does NOT classify a lambda even though the arm's
  `=>` follows the `)`. A first-token-only disable fails exactly this case
  while passing both simpler positives. While `in_guard`
  is true, `=>` always terminates the guard — the R-M2-8 `(`-scan lambda
  classification and the E0020 stray-`=>` check are both disabled — so
  `Pro(seats) if seats > 10 => …` (ono-spec.md:561, verbatim),
  `Pro(n) if (n > 10) => big()`, and the `&&` case above all parse as
  guarded arms. Nested parens deeper inside the guard behave normally
  (`in_guard` cleared; a lambda-valued guard is ill-typed anyway — guards
  are Bool, M4's problem).
- `template(tag)`: assemble Head (expr Middle)* expr Tail / Complete into the
  alternating node; hole pushes Skip (blocks inside a hole push Keep on top —
  contract); tag folding in the postfix loop: just-parsed `Var` or
  `Field { base: Var }` span-adjacent to the template's first token →
  `TemplateTag::Bare`/`Qualified`; non-adjacent → E0021 adjacency hint;
  deeper path → E0021 depth.
- Burn down all T4 stubs; none remain. DoD addition (§2 preamble): zero
  `#[allow(dead_code)]` remain in `src/parser*` — T5 wires the first
  callers of `sync_block_item`, `pattern`, and `let_lhs`.
- Inline tests: `{ x: 1 }` record vs `{ x }` block-of-Var vs `{}` empty
  record; `if (c) {}` → E0017 on the THEN branch;
  `if (c) { Nil } else {}` → E0017 on the ELSE branch (the owed PLAN.md
  empty-else negative — spelled with a VALID then-block, because PLAN.md's
  inventory spelling `if (c) {} else {}` dies on the then-`{}` first and
  never reaches the else: the same first-error-per-construct reasoning as
  the record-branch split below); record-branch negatives as TWO tests, because Abort +
  first-error-per-construct means one construct yields one diagnostic (no
  local recovery inside `if_expr` — this plan chooses the split, not
  report-and-continue): `if (c) { x: 1 } else { y: 2 }` → E0017 on the THEN
  branch (first error only), and `if (c) { Nil } else { y: 2 }` → E0017 on
  the ELSE branch (reached via a valid then-block); `if c > 0 { … }` →
  E0011 (parens); else-if chain shape; block
  ending in `let` → E0018; `let x = f` NEWLINE `(y)` in a block = TWO items
  (§2.4 :173-174); `match x { }` → E0011; arm with guard + trailing comma;
  guard positives per R-M2-29: `Pro(seats) if seats > 10 =>
  showEnterprisePitch()` (spec :561 verbatim), `Pro(n) if (n > 10) =>
  big()`, and `Pro(n) if isBig(n) && (n > 10) => big()` (the
  operator-recursion case — kills a first-token-only `in_guard`
  implementation) — all three AST-asserted as guarded arms, not lambdas,
  not E0020;
  template with block-in-hole (Newlines kept inside the nested block);
  template with `inspect(user)` in a hole — the §2.3 spelling, AST-asserted
  as `Inspect` inside the hole (T4 pinned the bare form; this pins it in
  template position);
  tagged templates bare + qualified; `sql \`…\`` with a space → E0021;
  `a.b.c\`…\`` → E0021; multi-line record literal and record pattern and
  record type in context (mode-stack items 11).

### T6 — remaining declarations, doc attachment, spec17 parses

Files: `src/parser.rs` (split into `src/parser/{mod,decl,expr,pat}.rs` FIRST
if now past ~2500 lines — mechanical move, separate from new logic).
Spec: §5.1 (:615-670), §3.6 (:424-425), §8.1, §13.1 (:1271-1290), §17
(:1421-1464). Rulings R-M2-2, R-M2-15/19/23 wiring, R-M2-14 everywhere.

- `function_decl`: `async?` (from `decl()` dispatch), name, `generic_params`,
  params (label + REQUIRED `: Type` — DECISIONS.md; function-typed
  annotation `transform: (T) => U` per :425), optional return type, body via
  `required_block(Body)` (R-M2-9 body wording — `function f(): Nil {}` →
  E0017 body message, no `{ Nil }` hint).
- `let_decl`: plain name + optional annotation + `expr()`;
  `export let { a, b } = …` → the owed M1 negative (E0011 naming the
  module-level-plain-name rule).
- `test_decl`: `test "name" { … }` and `async test` (R-M2-2); body =
  `required_block(Body)`; `export test` → E0022 via `report` AND the test
  declaration still parses (moved here from T2 — the grammar it asserts
  lands in this task).
- Doc attachment wired to every declaration and extern member; export/doc
  dispatch complete.
- `module()` dispatch complete; `async` at module level peeks
  function/test.
- Inline tests: one per declaration form (per the PLAN.md inventory line:
  three import forms already in T1, `as` alias, export/doc variants, generic
  function + generic abstract type, async test); doc-run attaches / blank
  line detaches / interleaved `//` detaches (R-M2-23); trailing doc after
  code — `let a = 1 /// note` NEWLINE `let b = 2` — attaches to NOTHING:
  `b.doc` empty AND the DocComment still in the output trivia table
  (R-M2-23's first-content-of-line clause, §1.7); exact `DocLine.text`
  with leading space (R-M2-19); `let x: List<Int>= []` parses (R-M2-20) and
  `a >= b` still a comparison; required-param-annotation negative:
  `function f(x) { x }` errors naming the annotation requirement
  (DECISIONS.md: declared-function params REQUIRE `: Type`); `export test`
  → E0022 + the test decl still in the AST; `tests/fixtures/spec17.ono`
  parses with zero diagnostics (integration test may live in T7's file —
  here at minimum an inline smoke test reading the fixture).

### T7 — CLI wiring, harness extension, integration AST asserts

Files: `src/cli.rs`, `tests/corpus.rs` (pipeline fn only), `tests/cli.rs`,
`tests/parser.rs` (new), `tests/fixtures/*.ono` (new snippet fixtures),
`tests/spec17.rs` (extend).
Spec: fixture list below with line refs. Ruling R-M2-21 (phase gate).

- `cli.rs check`: after a clean lex, parse; report parse diagnostics through
  the existing render/cap/exit machinery; lex-diagnostic files do NOT parse
  (phase gate); caveat note shrinks to "typecheck not yet implemented".
- `tests/corpus.rs::pipeline`: same gate — lex; if diagnostics, return them;
  else parse and return parse diagnostics. Existing ok/err corpus stays
  green (ok files are all `let`-based — verified).
- `tests/cli.rs`: a parse-error file exits 1; clean file still 0; missing
  file still 2; AND the deep-nesting input (same shape as T8's
  `nesting_depth` fixture: `let x = ` + ~10k nested parens) fed to
  `ono check` exits 1 with E0024 on stderr — the process-level half of
  R-M2-18 that PLAN.md owes ("the diagnostic AND exit code 1"): only a
  spawned CLI proves no stack overflow, since test threads have different
  stack sizes than the real process and the corpus harness never spawns
  the CLI.
- New snippet fixtures (fixture convention per PLAN.md — record in
  DECISIONS.md). Citations below are exact fence-interior ranges — extract
  ONLY code inside a fence; never let a fixture span prose or cross fences.
  Module-level verbatim: §7.2 `loadConfig` (:837-842 — the fence INTERIOR
  only: the fence opens at :836 and closes at :843, and a verbatim
  extraction including :843 would contain a ``` line and fail to lex;
  :845-855 is prose plus a second fence), §12.1 `readUser`
  (:1079-1086), §12.2 both extern blocks (:1121-1129), and the §2.4
  continuation positives owed by PLAN.md as MODULE-LEVEL fixtures: the
  `let` pipeline-continuation example (:165-167) and the leading-`|` `type`
  example (:169-171). Body-wrapped verbatim: §4.4 pipelines (:536,
  :549-551); the three §8.3 `let` forms (:908, :911, :914 — three separate
  one-line snippets, wrapped individually or as one body); the §8.4
  bind-then-await snippet ending in bare `createReport(...)` (:935-939);
  §9.2 Cell (:967-969 — the fence INTERIOR: the fence opens at :966 and
  closes at :970; the interior starts at the `let` (:967) and MUST include
  :969 `pending |> cell.get |?> timer.cancel`, the mixed-pipe `|?>` line
  this fixture exists to cover per PLAN.md — a range that truncates it
  parses clean and loses the coverage silently).
  Note the §9.2 Cell snippet mixes a `let` line with bare expression lines,
  so the whole snippet is body-wrapped as one unit. Each fixture parses
  clean via a fixtures test in `tests/parser.rs`.
- `tests/parser.rs` AST spot-asserts: spec17 — 6 imports, `Row` shape decl,
  `decodeUsers` let whose value contains the multi-line record literal, the
  two async functions, the match with list patterns and template holes, the
  test block. Grouping asserts not already inline in T4:
  `await http.get(url: u)?` ≡ `(await …)?`; `?` after a 3-stage pipeline
  wraps the whole Pipe chain. Record-bodied lambda both spellings
  (`(x) => ({ value: x })` and unparenthesized §2.5). Trailing commas in
  each list form. §2.4's `let x = f` NEWLINE `(y)` two-items assert (if not
  already inline).

### T8 — corpus population + property tests

Files: `tests/corpus/ok/*.ono`, `tests/corpus/err/*.ono` (+ insta snapshots),
`tests/props.rs`.

- ok/ additions (names indicative): `parse_type_decls.ono`,
  `parse_extern.ono`, `parse_patterns.ono`, `parse_lambdas.ono`,
  `parse_templates_tagged.ono`, `parse_trailing_commas.ono`,
  `parse_newline_modes.ono` (multi-line record type + record pattern in a
  block `let`, plus a wrapped multi-line named import
  `import {` NEWLINE `type A,` NEWLINE `B,` NEWLINE `} from "x"` — the
  import-brace Skip context, ruling R-M2-30 §4), `parse_ge_split.ono`,
  `parse_continuation_lines.ono` (the §2.4 module-level continuation
  positives verbatim: the `let` pipeline example :165-167 and the
  leading-`|` `type` example :169-171 — also T7 fixtures; here they gate
  the corpus harness too).
- err/ — one file per negative from PLAN.md's inventory (each snapshot
  asserts code + message substance): `export_let_destructure`,
  `leading_pipe_expr`, `float_pattern`, `qualified_upper`
  (`shapes.Circle(x: 1)` expression position), `qualified_upper_type`
  (`http.HttpError` in a type annotation — the DECISIONS.md spelling; both
  files assert the `import { type T, Ctor } from "…"` hint), `else_value`,
  `if_unparen_cond`, `if_empty_block`, `if_empty_else`
  (`if (c) { Nil } else {}` — a VALID then-block so the else-`{}` is
  actually reached; this refines PLAN.md's inventory spelling
  `if (c) {} else {}`, which dies on the then-`{}` first and would
  duplicate `if_empty_block` — the same first-error-per-construct reason
  T5 split the record-branch cases. The two snapshots must be
  distinguishable: `if_empty_block` anchors its E0017 on the then branch,
  `if_empty_else` on the else branch), `if_record_branches` (split per T5: then-branch
  and else-branch files, one diagnostic each), `else_own_line`
  (`}` NEWLINE `else {` — `else` is not a §2.4 continuation token, so the
  conforming behavior is rejection; pinned so a Skip-leaning implementation
  cannot silently wrong-accept), `fn_body_record`, `fn_param_no_annotation`
  (`function f(x) { x }`), `block_ends_let`, `match_zero_arms`,
  `pipe_stage_literal`, `nullary_pattern_parens`, `neg_int_pattern`,
  `rest_not_last`, `template_tag_space`, `template_tag_depth`,
  `empty_parens`, `import_after_decl`, `module_level_expr`,
  `ctor_empty`, `ctor_mixed_params`, `keyword_binder`,
  `adt_after_generic` (`type X = List<Int> | Y`), `extern_no_return`,
  `paren_type`, `question_then_plus` (`e? + 1`), `question_then_call`
  (`e?(x)` → E0016 with the `(e?)(x)` hint — the level-1 `(` stop, §1.4),
  `pipeline_question_mid`
  (`x |> f? |> g`), `panic_zero_args`, `panic_two_args`, `panic_unparen`,
  `bare_return`, `import_function`, `import_alias_upper`, `export_extern`,
  `export_test`, `lambda_unparen_param` (spelled at MODULE level —
  `let f = x => x + 1` — pinning the general E0020 rule's hint in exactly
  the position a narrowed check would miss), `call_ellipsis_spread`,
  `record_dotdot_spread` (`{ ..p, x: 1 }` → E0027 with the `...p` hint,
  reachable because DotDot is in the record classifier set, ruling
  R-M2-32, §1.3),
  `list_spread`, `nesting_depth` (`let x = ` + ~10k nested parens → E0024,
  exit path never overflows; the nesting MUST sit in declaration position —
  a module-level bare `(` is E0013 per T1 and never recurses, so a
  module-level spelling exercises nothing), `nesting_depth_type`
  (`let x: ` + ~10k × `List<` → E0024, no crash — pins R-M2-18's wiring
  into `type_expr` at process level), `nesting_depth_pattern`
  (`let y = match x { ` + ~10k × `Some(` → E0024, no crash — pins
  R-M2-18's wiring into `pattern`; both sit in declaration position for
  the same E0013 reason as `nesting_depth`), `recovery_two_errors`
  (adjacent malformed declarations → one diagnostic each),
  `recovery_block_interior` (an error inside a Skip-mode construct within a
  block — e.g. a bare `,` inside a multi-line list in a block `let` —
  yields exactly ONE diagnostic for the broken construct: `sync_block_item`
  must skip past the construct's interior Newlines via the §1.2 absolute
  entry-depth rule — the enclosing `[` was consumed BEFORE the error, so
  only that rule keeps the scan inside the list — never resync
  mid-construct and cascade), `recovery_template_hole` (a block `let`
  whose multi-line template hole contains an error — e.g. a bare `,`
  across Newlines inside the hole — yields exactly ONE diagnostic: the
  TemplateHead consumed before the error holds the hole interior at
  entry+1 in `delim_depth` (§1.2 — template kinds count), so
  hole-interior Newlines are ignored and the enclosing TemplateTail clamps
  the scan; the snapshot must show a single diagnostic and never a
  mid-template resync).
- `tests/props.rs`: (a) full pipeline (lex, gate, parse) over arbitrary
  strings never panics and terminates; (b) parse diagnostics' spans always
  lie within the file; (c) deep-nesting generators embedding the nesting in
  DECLARATION position (same reason as the `nesting_depth` fixtures:
  module-level bare delimiters are E0013 and never recurse), one per
  recursion family sharing the R-M2-18 counter — expression position
  (`let x = ` + generated nested parens/brackets/braces), type position
  (`let x: ` + generated nested `List<`/record-type braces), and pattern
  position (`let y = match x { ` + generated nested `Some(`/list/record
  patterns) — each always yields E0024, never a crash.
- Snapshot review: run, read EVERY new snapshot, then accept. Judged, not
  bulk-accepted blind.

### T9 — documentation closeout (Claude-owned; NOT a Grok task)

Files: `DECISIONS.md`, `PLAN.md`.

- Copy rulings R-M2-1 … R-M2-20 (refined in place where implementation
  sharpened a detail — never silently diverged), the new rulings
  R-M2-21 … R-M2-32 (§4 below), the E-code table as implemented, and the
  fixture convention into DECISIONS.md.
- Update DECISIONS.md's record-vs-block classifier statement — it currently
  states §2.5's spec-exact set — to include DotDot per R-M2-32. Copying the
  ruling text alone is not enough; the older statement must not survive
  contradicting it.
- Extend DECISIONS.md's ONE normative statement of the newline token-stream
  contract with R-M2-30's two clauses — the named-import `{…}` Skip context
  and the ambient Keep base mode (§1.5) — the contract currently omits
  both.
- Tick the M2 checkbox; rewrite PLAN.md's NEXT section for M3 (formatter)
  at the same level of detail, including what the parser learned that the
  formatter needs (trivia semantics after doc-move, span fidelity,
  trailing-comma canon, record-vs-block canon, template raw-vs-cooked note
  if any) AND the R-M2-22 consumer gate M3 inherits: `ono fmt` on a file
  with parse diagnostics reports and exits 1, NEVER rewrites — the parser
  drops failed constructs from the Module, so formatting it would silently
  delete the user's declarations (law 4).

## 3. Test plan summary (the owed inventory, mapped)

- Unit tests: inline per task (T1–T6), M1 lexer style.
- Integration: `tests/parser.rs` (fixtures + AST shape asserts, T7),
  `tests/spec17.rs` extended, `tests/cli.rs` extended.
- Corpus: T8 file lists above; ok = zero diagnostics, err = insta snapshots.
- Property: T8 props.
- Every negative asserts code + message substance, not just "errored".

## 4. Spec-silent questions with proposed rulings (record in T9)

R-M2-1 … R-M2-20 are pre-ruled in PLAN.md's M2 section (its inline labels
are the complete enumeration — implementation copies them into DECISIONS.md,
refining in place only if reality contradicts a detail). New questions found
while planning, with proposed rulings:

- **R-M2-21 (phase gate):** the parser runs only on lex-clean files — CLI
  and corpus pipeline gate on empty lex diagnostics; `parse()` asserts the
  precondition, AND asserts the token stream's identity: the first token's
  span FileId equals `file.id` (§1.1). The identity assert is a BEST-EFFORT
  guard, not a type-level guarantee: `LexOutput`'s fields are pub and
  `FileId` is a plain u32 wrapper, so a mismatched `SourceFile`/`LexOutput`
  pairing remains constructible — two same-id files with different text, or
  a stream mixed after token 0, pass the assert while `DocLine` slicing and
  diagnostics render against the wrong source. The assert catches the
  realistic defect (a whole-output swap under distinct FileIds) at
  proportionate cost; true unrepresentability would require `parse()` to
  lex internally or an unforgeable witness type — deliberately not done,
  because the CLI's phase gate needs the lex diagnostics before deciding to
  parse. Applies PLAN.md's "never continue past a phase with errors" to
  lex→parse; garbage token streams would only manufacture cascade errors.
- **R-M2-22 (no error AST node):** the frozen schema has no error node; a
  failed construct records its diagnostic and is dropped (module-level: the
  decl; block-level: the item). The partial `Module` is safe because EVERY
  consumer of a Module accompanied by nonempty parse diagnostics is barred,
  named explicitly: M3 `ono fmt` reports the parse errors and exits 1,
  NEVER rewrites (reprinting a Module from which failed declarations were
  dropped would silently delete the user's code — law 4), and M4 check/
  typing keeps the same gate. Exit 1 is the mechanism; the bar on consumers
  is the rule.
- **R-M2-23 (doc-run adjacency, mechanical form):** attachment is judged by
  consecutive source line numbers ending exactly one line above the
  declaration's first token, AND every DocComment in the run must be the
  first content of its source line — mechanically: no token
  other than Newline or Eof begins on the trivia entry's line (equivalently:
  no token starts on that line before the trivia entry). Newline and Eof must
  be exempt because the lexer's Newline token span starts at the terminating
  `\n` itself, so `line_col` places a doc-only line's own Newline token on
  that very line — and an unterminated final line owns Eof; without the
  exemption no doc comment would ever attach. Blank lines AND interleaved
  `//` comments break attachment; a trailing doc after code
  (`let a = 1 /// note` on the line above `let b = 2` — `let`, `a`, `=`, `1`
  all begin on its line, so the clause rejects it) attaches to nothing and
  stays in the trivia table. (R-M2-15 named only blank lines; this makes
  the rule total, testable, and immune to the trailing-doc silent
  misattribution.)
- **R-M2-24 (E-code allocation):** table §1.6, E0011–E0027; final numbers as
  implemented.
- **R-M2-25 (`return`/`assert` operand precedence):** both parse a full
  lowest-precedence operand, so `return a + b` ≡ `return (a + b)` and
  `x ?? return Err(e)` groups as `x ?? (return Err(e))`. No dedicated error;
  the spec's "bare full expression to the construct's end" (R-M2-17) is the
  same rule seen from Keep-mode termination.
- **R-M2-26 (no expression-position type application):** `<` after an
  expression is always the comparison operator — the grammar has no turbofish
  and no spec example applies type arguments in expressions. Corollary:
  `a < b < c` parses left-associated and M4's typing rejects it; no
  parse-time chaining rule.
- **R-M2-27 (match scrutinee `{`):** no Rust-style restriction; the general
  §2.5 record-vs-block rule classifies a `{` scrutinee. `match { a: 1 } { … }`
  is grammatically legal.
- **R-M2-28 (no async lambdas):** `async` marks only `function` and `test`
  declarations (§8.1, §13.1; no spec lambda is async). `async` in expression
  position is a parse error.
- **R-M2-29 (match-guard `=>` termination):** at the top level of a
  match-guard expression, `=>` always terminates the guard: the R-M2-8
  `(`-scan lambda classification and the E0020 stray-`=>` check are both
  disabled there. "Top level" is defined operationally: NOT inside any
  delimiter or template hole opened within the guard itself, carried by the
  named parser state `in_guard` (§1.2) — set around the guard parse,
  saved/cleared/restored by every `with_mode` push, and therefore SURVIVING
  operator recursion: in `Pro(n) if isBig(n) && (n > 10) => big()` the
  `&&`'s right operand `(n > 10)` is still top level, so its `(`-scan must
  not classify a lambda even though the arm's `=>` follows the `)` — a
  first-token-only disable misparses exactly this case. Otherwise a
  parenthesized guard (`Pro(n) if (n > 10) =>`) scans to `)`, sees the
  arm's `=>`, and misparses as a lambda; and the spec's own unparenthesized
  guard (`Pro(seats) if seats > 10 =>`, ono-spec.md:561) would hit E0020 —
  both legal (guards are ordinary expressions, §4.5). Nested parens deeper
  in the guard behave normally (`in_guard` cleared); a lambda-valued guard
  is semantically ill-typed anyway (guards are Bool — M4). Corollary:
  E0020's stray-`=>` check is otherwise GENERAL (§1.4 — it fires wherever
  an expression just completed and `=>` follows), exempting only positions
  where the grammar itself expects `=>`: arm arrows and this guard top
  level.
- **R-M2-30 (newline contract: import braces + base mode):** the
  named-import `{…}` is a Newline-**Skip** context (`import { type A, B }
  from "x"` is a comma-separated list like every other Skip context, and
  `type A` is not a §2.4 continuation token, so a wrapped multi-line named
  import would otherwise die on a surviving interior Newline); and the
  ambient/base mode at module level is **Keep**, seeded as the bottom of
  the mode stack and never popped. Both are spec-silent, syntax-changing
  choices absent from DECISIONS.md's current contract statement — T9
  extends it with both clauses under this number.
- **R-M2-31 (zero-arm match is a parse error):** `match x { }` → E0011 at
  parse time. The spec states only the semantic exhaustiveness requirement
  and the frozen AST would permit an empty arm list; a match with no arms
  has nothing to be exhaustive over and can produce no value, so the
  simplest conforming choice rejects it at parse (law 5 — shift the error
  left). This originated as unlabeled prose in PLAN.md item 7, outside the
  R-M2-1…20 enumeration; numbered here so T9's copy mechanism records it.
- **R-M2-32 (DotDot in the record classifier):** `is_record_open`'s set is
  deliberately WIDER than ono-spec.md §2.5's exact classifier set
  (`identifier:` | `...` | `}`): a first-token `..` (DotDot) also
  classifies as a record open, so `{ ..p, … }` takes the RECORD path and
  dies on E0027 with the "`...p`" hint instead of a hint-less E0011 at
  `..` from the block path. Acknowledged consequence: in a required-block
  position, `function f(): Nil { ..p }` is record-classified and reports
  E0017 (record where a block is required) rather than E0027 — accepted:
  both diagnose the construct, and the classifier stays one shared
  predicate. DECISIONS.md's existing classifier statement records the
  spec-exact set; T9 must UPDATE that statement, not merely append this
  ruling beside it.

## 5. Non-goals (PLAN.md scope boundary — reject scope creep in review)

Type checking and name resolution (dotted-head, `Arg::Bare`/
`CtorPatternArg::Bare` classification stay neutral — M4) · E0631/E0632/E07xx
and all semantic E-codes · let-LHS recursive irrefutability (M4) ·
`?`/`return`-inside-lambda scoping checks (M4/M5) · formatter output (M3 —
but spans and trivia stay faithful; M3 consumes them) · codegen · stdlib
signatures · module graph / import resolution / cycle detection (M4) ·
`ono fmt`/`ono build` behavior changes · any lexer or AST change (frozen) ·
`ono test` runner, LSP, doc extraction (scope cuts, DECISIONS.md).

## 6. Exit checklist (from PLAN.md, condensed)

1. `cargo build` + `cargo test` green, `cargo fmt`-clean, zero warnings.
2. spec17.ono + every snippet fixture parse clean; AST spot-asserts pass.
3. Full §3 test inventory implemented and green; snapshots reviewed.
4. `ono check` exits 0/1/2 on parseable/unparseable/missing input; caveat
   shrunk.
5. DECISIONS.md carries R-M2-1…32, the E-code table, the extended newline
   contract (R-M2-30: import braces + Keep base mode), the updated
   record-vs-block classifier statement (R-M2-32: DotDot in the set), and
   the fixture convention; PLAN.md M2 ticked and M3 section rewritten
   (including the R-M2-22 fmt gate).

## Carried forward

Review findings that exceeded the per-stage review caps were handed to the
M2 gate and are recorded here verbatim for the audit trail. **Disposition:
all of them were addressed before the milestone closed** — the plan-stage
items by revising this document in place (the sections above carry the
corrected wording), the code-stage items in code-review round 3 (see
PLAN.md "DONE: M2" and rulings R-M2-49…51 plus the R-M2-18/R-M2-21
refinements in DECISIONS.md). Each item's resolution was re-verified at
gate time against the tree.

### Plan-stage findings

- **R-M2-23's mechanical doc-attachment predicate is falsified by Newline
  tokens: read literally, no doc comment ever attaches.**
  Verified: src/lexer.rs newline() emits a Newline token whose span starts
  at the terminating `\n`, and src/diag.rs line_col maps that offset onto
  the line being terminated, so a '/// doc'-only line always has a token
  (its own Newline; Eof on an unterminated final line) sharing its line —
  the clause 'mechanically: no token in the token stream shares the trivia
  entry's line' (docs/plans/M2-plan.md:297-299 and R-M2-23 at :770-778)
  rejects every doc run, contradicting the plan's own T6 positive tests and
  ono-spec.md doc semantics. Rewrite the mechanical clause in BOTH places
  (they must stay word-identical) to exempt structural tokens, e.g. 'no
  token other than Newline/Eof begins on the trivia entry's line' or
  equivalently 'no token starts on that line before the trivia entry'.
  Acceptance: '/// d' NL 'let x = 1' attaches under the rewritten rule by
  hand-trace against the lexer's actual token stream; 'let a = 1 /// note'
  NL 'let b = 2' still attaches to nothing; §1.7 and §4 R-M2-23 carry the
  same corrected wording (T9 copies §4 into DECISIONS.md verbatim).
  *Resolved: §1.7 and §4 now carry the Newline/Eof exemption word-identically;
  DECISIONS.md R-M2-23 matches.*
- **The cursor contract is self-contradictory: bump's mode behavior is
  unstated while recovery claims to scan 'RAW tokens — mode-agnostic — via
  bump'.**
  docs/plans/M2-plan.md:107-109 makes peek/nth mode-aware but annotates
  bump only with Eof saturation; :140-141 then claims both sync functions
  scan raw tokens via bump. If bump is raw, Skip-mode grammar code desyncs
  from peek (peek skips a Newline, bump consumes it); if bump is
  mode-aware, the 'mode-agnostic' claim holds only via an unstated
  invariant. Fix §1.2: (a) define bump as consuming exactly the token peek
  would return (mode-aware — the only reading that keeps peek/bump
  coherent), with delim_depth maintained across every token bump advances
  over; (b) state the invariant the recovery claim depends on: by the time
  sync_decl/sync_block_item run, every with_mode frame opened inside the
  failed construct has popped during Abort unwinding (with_mode restores on
  both Ok and Err), so the ambient mode at the catch site is Keep and the
  scan observes every raw Newline; (c) while editing that paragraph, also
  state the disposition of the Newline sync target — consumed by sync or
  left for the item loop (currently only the `}` target says 'left
  unconsumed'). Acceptance: no reading of §1.2 permits peek/bump
  disagreement in Skip mode, and the recovery paragraph's raw-scan claim is
  derived from a stated invariant rather than asserted.
  *Resolved: §1.2 defines bump as mode-aware (consumes exactly what peek
  returns), states the unwind invariant, and fixes the sync-target
  disposition.*
- **The recovery progress invariant and the below-entry-depth clamp
  contradict each other when the error token is the enclosing construct's
  closer (e.g. `let x = }` inside a block).**
  docs/plans/M2-plan.md:159-164 mandates consuming at least one token past
  the error before scanning (Eof the only exception), while :145-149's
  clamp says a closer taking delim_depth below entry stops sync with the
  closer unconsumed — but the clamp is specified only for the scanning
  phase. For `function f(): Nil {` NL `  let x = }` the forced initial
  consume eats the block's `}`, the following items get absorbed into f's
  body, and a spurious missing-`}` diagnostic cascades at Eof — violating
  the plan's own one-diagnostic-per-construct promise (:143-145, :155-156)
  and PLAN.md item 14. Fix the §1.2 recovery paragraph and
  R-M2-18-adjacent prose to order the rules explicitly: BEFORE the forced
  initial consume, if the current token is a closer that would take
  delim_depth below the entry value, consume nothing and return
  immediately — the enclosing closer becomes a second named exception to
  the progress invariant, with the termination argument stated (the
  decl/item loop exits on that closer, so no hang). Acceptance: hand-trace
  of `function f(): Nil {` NL `let x = }` NL `let y = 1` NL `}` yields
  exactly one diagnostic, `}` left for block() to consume, and `let y`
  parsed as an item of f's body correctly.
  *Resolved: §1.2 orders the clamp BEFORE the forced initial consume and
  names the enclosing closer as the second exception with a termination
  argument.*
- **Template holes are invisible to delim_depth, so an error inside a
  multi-line hole resyncs at a hole-interior Newline and cascades — the
  exact failure mode recovery_block_interior exists to prevent.**
  Hole delimiters live inside TemplateHead/Middle/Tail tokens
  (src/token.rs), never as LBrace/RBrace, so the §1.2 entry-depth rule
  (docs/plans/M2-plan.md:74-79, :137-157) treats a hole interior as entry
  depth: after an error inside a multi-line hole, sync_block_item honors
  the first hole-interior Newline, and the item loop then parses
  TemplateTail as a fresh item, emitting a cascade — found independently by
  two reviewers with concrete traces. Unlike generic `<…>` (deferred),
  template tokens ARE raw token kinds countable at the single consumption
  point. Fix: extend delim_depth maintenance in bump to template tokens —
  TemplateHead +1 (opens a hole), TemplateTail saturating −1 (closes one),
  TemplateMiddle net 0 (closes and opens), TemplateComplete 0 — so
  hole-interior Newlines sit above entry depth and an enclosing
  TemplateTail triggers the clamp like any enclosing closer. Add one T8 err
  corpus case (e.g. recovery_template_hole: a block let whose template hole
  contains a bare `,` across Newlines) asserting exactly ONE diagnostic.
  Acceptance: the fixture snapshot shows a single diagnostic and the trace
  never resyncs mid-template.
  *Resolved: delim_depth counts template tokens (§1.2);
  tests/corpus/err/recovery_template_hole.ono pins one diagnostic.*
- **R-M2-18 depth limiting is never wired into type or pattern recursion by
  any task text, and no scheduled test nests in type/pattern position — a
  reachable stack overflow ships with all listed tests green.**
  PLAN.md's R-M2-18 explicitly requires ONE counter 'shared by
  expression/type/pattern/block recursion', but T2's ruling list
  (docs/plans/M2-plan.md:380) cites only R-M2-3/4/5/20 and T3 only
  R-M2-13 — Grok prompts are built from task texts, so with_depth never
  reaches type_expr or pattern — and every scheduled deep-nesting test (T7
  CLI :609-616, nesting_depth fixture :693-695, prop (c) :705-711) nests
  parens after `let x = `, leaving `let x: ` + 10k×`List<` and
  `match x { ` + 10k×`Some(` free to overflow the stack (a crash violating
  the 0/1/2 exit contract and 'never a stack overflow'). Fix: add to T2's
  and T3's bullet lists and DoD the explicit requirement that type_expr and
  pattern (their recursive entry points) are wrapped in with_depth, citing
  R-M2-18 in each task's ruling list; extend T8's prop (c) (or add
  fixtures) with type-position and pattern-position deep-nesting generators
  asserting E0024, never a crash. Acceptance: T2/T3 task texts name
  with_depth wiring as definition-of-done items, and the T8 inventory
  contains at least one type-position and one pattern-position
  deep-nesting case.
  *Resolved: T2/T3 wrap type_expr/pattern in with_depth;
  nesting_depth_type.ono and nesting_depth_pattern.ono pin E0024.*
- **Two spec-silent, syntax-affecting choices carry no ruling number, so
  T9's copy mechanism never records them in DECISIONS.md: zero-arm match
  rejection and DotDot in the record classifier.**
  The zero-arm-match parse error (M2-plan.md:507, E0011) originates as
  unlabeled prose in PLAN.md item 7, outside the R-M2-1…20 enumeration
  PLAN.md declares complete, and the spec states only exhaustiveness while
  the frozen AST permits empty arms; the DotDot addition to is_record_open
  (:189-194) deviates from ono-spec.md §2.5's exact classifier set
  ('identifier:' or '...') to route `{ ..p }` at the E0027 hint —
  deliberate and defensible, but per the plan's own R-M2-30 standard both
  must carry ruling numbers, and T9 additionally needs to update
  DECISIONS.md's classifier statement (which currently states the
  spec-exact set). Fix: add two numbered rulings to §4 (next free numbers,
  e.g. R-M2-31 zero-arm match is a parse error — nothing to be exhaustive
  over; R-M2-32 DotDot deliberately in the record classifier set, with the
  E0017-vs-E0027 consequence for `function f(): Nil { ..p }`
  acknowledged), and extend T9's copy list plus its DECISIONS.md
  classifier-statement update to cover both. Acceptance: every
  parse-behavior choice in the plan not traceable to the spec or an
  existing ruling carries an R-number that T9's closeout list names.
  *Resolved: R-M2-31 and R-M2-32 numbered in §4 and recorded in
  DECISIONS.md; the classifier statement updated in place.*
- **No scheduled test pins the relative ordering of precedence levels 5-8,
  and no positive test exists for return/panic/inspect — swapping &&/|| or
  ==/< binding powers, or botching the three keyword forms, leaves the
  entire inventory green.**
  Verified: T4's grouping asserts (M2-plan.md:471-485) and T7's additions
  cover ??, +/*, prefix/postfix, pipes, and ?, but nothing spans
  comparisons vs ==/!= vs && vs ||; and grep confirms
  tests/fixtures/spec17.ono contains zero occurrences of
  return/panic/inspect, with only their malformed forms in the err corpus
  (:685-687) — yet 'operator precedence' and these keyword forms are
  milestone deliverables. Fix T4's inline test list: add AST-shape asserts
  `a == b || c && d` ≡ Or(Eq(a,b), And(c,d)) and `a < b == c` ≡
  Eq(Lt(a,b), c) (per ono-spec.md §4.3), plus positive asserts for
  ExprKind::Return, Panic, and Inspect including operand shape (e.g.
  `return Err(e)`, `panic(msg)`, `inspect(user)` inside a template hole
  would also cover the §2.3 spelling). Acceptance: an implementation with
  any two of levels 5-8 swapped, or with a broken return/panic/inspect
  parse, fails at least one scheduled test.
  *Resolved: src/parser/expr.rs unit tests assert both precedence shapes
  and positive Return/Panic/Inspect operand shapes.*
- **The if_empty_else err fixture (`if (c) {} else {}`) can never reach the
  else branch — Abort fires on the then-`{}` first — so the empty-else
  E0017 path is untested and the file duplicates if_empty_block.**
  The plan's own T5 analysis (M2-plan.md:537-543) establishes
  first-error-per-construct semantics and correctly split the record-branch
  tests for exactly this reason, but :671-672 keeps if_empty_else spelled
  `if (c) {} else {}`, whose diagnostic is identical to if_empty_block's
  (E0017 at the then branch). PLAN.md's inventory intent is 'both branches'
  covered. Fix: respell the if_empty_else fixture as
  `if (c) { Nil } else {}` (valid then-block so the else-`{}` is reached),
  noting in the T8 list that this refines PLAN.md's inventory spelling for
  the same reason T5 split the record-branch cases. Acceptance: the two
  fixtures produce distinguishable snapshots — if_empty_block's diagnostic
  anchors on the then branch, if_empty_else's on the else branch.
  *Resolved: if_empty_else respelled with a valid then-block; snapshots
  anchor on distinct branches.*
- **R-M2-21's prose overclaims: a first-token FileId assert does not make a
  mismatched SourceFile/LexOutput pairing 'unrepresentable', and T9 copies
  the false claim into DECISIONS.md as normative.**
  All three reviewers verified independently: LexOutput's fields are pub
  (src/lexer.rs), FileId is a plain pub u32 wrapper, and the corpus harness
  gives every file FileId(0), so streams mixing files after token 0 — or
  any two same-id files with different text — pass the assert while DocLine
  slicing and diagnostics render against the wrong source. The assert is a
  proportionate guard against the realistic whole-output swap; the defect
  is the claim (M2-plan.md:51-59, :752-760) that it is 'the law-1 mirror …
  making the pairing unrepresentable'. Fix: soften the prose in §1.1 and
  R-M2-21 to state honestly that this is a best-effort guard catching
  whole-stream swaps under distinct FileIds, that the pairing remains
  constructible (pub fields), and that true unrepresentability would
  require parse() lexing internally or an unforgeable witness —
  deliberately not done because the CLI's phase gate needs the lex
  diagnostics first. No code change. Acceptance: the ruling text T9 copies
  into DECISIONS.md contains no unrepresentability claim the type system
  does not actually enforce.
  *Resolved: §1.1 and R-M2-21 softened to 'best-effort … whole-output
  swap'; DECISIONS.md carries the honest wording.*

### Code-stage findings

- **Parser diagnostics embed raw, untruncated token payloads in messages —
  terminal-escape injection and O(literal) messages, violating the recorded
  renderer ruling.**
  src/parser/mod.rs:1073-1077 `describe_kind` interpolates the raw cooked
  payload for LowerIdent/UpperIdent/Str into Diagnostic.message, which
  src/diag.rs renders verbatim. DECISIONS.md's Renderer ruling (~lines
  216-228) is explicit: messages name control/invisible characters as
  U+XXXX (never embed them) and truncate an interpolated lexeme to a
  40-char prefix + `…`. The M1 lexer honors this via
  char_display/truncate_lexeme (src/lexer.rs:1094-1116, currently private
  `fn`s). Fix (Grok task): make char_display and truncate_lexeme
  pub(crate) in src/lexer.rs (law 6 — do NOT duplicate them), then in
  describe_kind route the Str/LowerIdent/UpperIdent payloads through a
  sanitize step that maps control/invisible chars to their U+XXXX names and
  truncates to 40 chars + `…` before interpolation (Int/Float are numeric
  and fine; template payloads are already elided). Acceptance: a file whose
  first line is a string literal containing ESC and BEL produces an E0013
  message with no raw control bytes on stderr (chars named as
  U+001B/U+0007 or per char_display's convention); a 200000-char string
  literal yields a message whose interpolated lexeme is ≤ 40 chars + `…`;
  cargo build && cargo test green; any snapshot diffs are read and are
  exactly the sanitization/truncation change.
  *Resolved: describe_kind sanitizes via the now-pub(crate)
  char_display/truncate_lexeme (src/parser/mod.rs sanitize_lexeme);
  module_expr_control_string.ono pins it.*
- **Quadratic parse time on unclosed parens: the lambda-vs-group lookahead
  rescans to EOF for every `(` that never closes.**
  src/parser/expr.rs:722-776 `looks_like_lambda` does an unbounded raw
  forward scan for the matching `)`; when the `(` is unclosed it runs to
  end-of-stream, and module-level recovery makes the next `let a = (…`
  rescan nearly the whole suffix — measured Θ(n²): 7.6s at 20k lines of
  `let a = (1`, 31.2s at 40k. A pasted malformed file hangs `ono check`,
  and M3 fmt will call the same parse. Fix (Grok task): make the
  classification O(1) amortized — the cleanest is a one-pass precomputed
  delimiter-match table built at Parser construction (stack-matching
  LParen/LBracket/LBrace/TemplateHead against
  RParen/RBracket/RBrace/TemplateTail exactly as the current loop counts
  them; unmatched openers map to None), so looks_like_lambda becomes a
  table lookup plus one peek for FatArrow after the matched RParen.
  Behavior must be bit-identical: `in_guard` still short-circuits false,
  non-RParen closers and unmatched opens classify as group. Acceptance:
  the 20k/40k `let a = (1` repro completes in well under 1s and scales
  ~linearly; full cargo test green with ZERO snapshot changes and zero
  lambda/group classification changes across the corpus and unit tests.
  *Resolved: precomputed `delim_match` table (src/parser/mod.rs
  build_delim_match) makes looks_like_lambda an O(1) lookup; zero snapshot
  changes.*
- **Generic extern functions (`function id<T>(x: T): T` in an extern block)
  fail with a generic E0011 and the spec-silent narrowing is unrecorded in
  DECISIONS.md.**
  src/parser/decl.rs:956-969 extern_fn_member expects LParen right after
  the foreign name/`as` rename, so a `<` gets generic E0011 'expected `(`
  to open extern function parameters'. ono-spec.md §3.6 (~line 1121) says
  type parameters are declared on `function` declarations and never
  excludes extern members (§12.2), while §12.2's examples are all
  monomorphic and Dynamic is its stated escape hatch — this is spec
  silence, and the frozen AST's ExternFn has no generics field, so the
  narrowing cannot be recovered in M4 without a schema amendment. Per hard
  rule 7, take the simplest conforming interpretation and record it. Fix:
  (a) add a numbered R-M2-xx ruling to DECISIONS.md stating extern member
  signatures are monomorphic (no `<…>`), citing §12.2's monomorphic
  examples and Dynamic as the escape hatch, and explicitly noting the
  frozen ExternFn schema consequence for M4; (b) Grok task: in
  extern_fn_member, detect `<` after the name and emit a pointed diagnostic
  (E0014 or E0011 with a help line like 'extern functions cannot declare
  type parameters; declare the foreign value at a concrete type or
  `Dynamic` (§12.2)') instead of the bare expected-`(` message; (c) add
  tests/corpus/err/extern_generic.ono pinning it. Acceptance: ruling
  recorded; the fixture snapshot shows the pointed message; build+tests
  green.
  *Resolved: R-M2-49 recorded; pointed diagnostic implemented;
  extern_generic.ono pins it.*
- **Payload-form constructors reject the optional trailing comma that
  R-M2-14 grants every comma list.**
  src/parser/decl.rs:857-871 — the payload branch of ctor() treats ANY
  comma after the single type as E0014, so `type Maybe = Some(Int,) | None`
  errors while the shape form `Rect(w: Float,)` parses clean. DECISIONS.md
  R-M2-14 (line 382) explicitly includes 'ctor fields', and PLAN.md's M3
  trailing-comma canon (mandatory on multi-line renderings) would have the
  formatter emit forms this parser rejects — a direct recorded-ruling
  violation that compounds into M3. Fix (Grok task): in the payload branch,
  after `p.eat(&TokenKind::Comma)`, treat comma-immediately-followed-by-
  RParen as the legal trailing comma (fall through to the expect RParen),
  keeping the E0014 two-forms diagnostic for a comma followed by anything
  else. Add an ok-corpus line (e.g. extend
  tests/corpus/ok/parse_trailing_commas.ono with
  `type Maybe2 = Some(Int,) | None2`). Acceptance: that fixture parses with
  zero diagnostics; tests/corpus/err/ctor_mixed_params snapshot unchanged;
  build+tests green.
  *Resolved: payload branch accepts the trailing comma;
  parse_trailing_commas.ono carries `type Maybe2 = Some2(Int,) | None2`.*
- **The Nil / record / function-type RHS arm of type_decl bypasses
  R-M2-3's malformed-union E0014 and retains the bogus declaration.**
  src/parser/decl.rs:681-695 — the `LBrace | LParen | Nil` arm returns the
  abstract decl without checking for a following `|`, so
  `type X = Nil | Y`, `type R = { value: Int } | Other`, and
  `type F = (Int) => Int | Other` fall to a generic module-loop E0011 AND
  the abstract decl stays in the Module, while the sibling general branch
  (decl.rs:755-764) correctly emits E0014 with the constructor-list
  explanation and drops the decl. DECISIONS.md R-M2-3 (line 338-344) rules
  'a `|` after any other type expr is E0014' with no carve-out. Fix (Grok
  task): after `self.type_expr()` in that arm, if `self.peek().kind` is
  Pipe, return Err via the identical E0014 error (same message text) as
  decl.rs:755-764, so the decl is dropped and recovery syncs. Add
  tests/corpus/err fixture(s), at minimum `type X = Nil | Y`. Acceptance:
  the fixture snapshot shows E0014 with the constructor-list message, no
  TypeAbstract decl retained (recovery consistent with the general
  branch), existing snapshots otherwise unchanged, build+tests green.
  *Resolved: the arm now emits the identical E0014 and drops the decl;
  type_union_nil.ono and type_union_record.ono pin it.*
- **False E0012 cascade: any stray non-declaration token at module level
  sets seen_decl, so a file's genuinely-first import is diagnosed 'import
  must appear before any declaration'.**
  src/parser/mod.rs:782-801 — the `_` arm sets `seen_decl = true` before
  emitting E0013, so `}\nimport "a"\nlet x = 1` produces E0013 for the `}`
  and then a factually false E0012 for the import. Misleading diagnostics
  violate law 4's actionable-context requirement. Fix (Grok task): in the
  `_` (E0013) arm, do NOT set seen_decl — only the declaration-keyword arms
  (Let/Function/Type/Extern/Test/Async/Export) mark a declaration as seen;
  a bare-expression/garbage prefix already got its own error and must not
  convert a following import into E0012. Acceptance: the repro yields
  exactly one E0013 and no E0012; the existing import-after-declaration
  E0012 fixture/tests still pass; add an err-corpus fixture pinning the
  no-cascade behavior; build+tests green.
  *Resolved: the `_` arm no longer sets seen_decl;
  module_garbage_then_import.ono pins the no-cascade behavior.*
- **Two diagnostic-code divergences from recorded rulings: bare `return`
  before a guard `=>` gets E0011 instead of R-M2-7's E0025, and a
  type-marked lowercase import item gets generic E0011 instead of
  R-M2-24's E0023 with the qualified-call hint.**
  (1) src/parser/expr.rs:1506-1518 is_bare_return_follower omits
  TokenKind::FatArrow, so `match x { y if return => Nil, _ => Nil }`
  reports E0011 at the arrow; at guard top level `=>` terminates the guard
  (R-M2-29), making this a bare return that R-M2-7 assigns E0025. No return
  operand can begin with `=>`, so adding FatArrow to the follower set
  cannot misfire. (2) src/parser/mod.rs:916-918 — after eating `type` in a
  named import item, expect_upper yields E0011 for
  `import { type parse } from "std/json"`, while the plain lowercase item
  path emits E0023 with the 'functions are called qualified' hint (R-M2-24
  allocates malformed imports to E0023, and the hint applies equally). Fix
  (Grok task, two small diffs): add FatArrow to is_bare_return_follower;
  in named_import_items, when the token after `type` is a LowerIdent, emit
  the same E0023 diagnostic (same hint text) as the plain lowercase-item
  case instead of expect_upper's E0011. Acceptance: both inputs produce the
  ruled codes, each pinned by an err-corpus fixture or unit test; no other
  snapshot changes; build+tests green.
  *Resolved: FatArrow added to the follower set; the `type`-marked
  lowercase item emits E0023; bare_return_guard.ono and
  import_type_lowercase.ono pin both.*
- **Milestone hygiene gaps: three recorded rulings have no pinning test,
  the missing-`from` E0023 branch is untested, and two spec-silent
  acceptances (empty record pattern `{}`, expression-position `Upper()`)
  are unrecorded.**
  Grep confirms nothing exercises R-M2-34 (`import {} from "x"` clean),
  R-M2-45 (`(_) => 1` is E0011), R-M2-46 (`extern "m" { }` clean), or the
  missing/misspelled-`from` E0023 branch at src/parser/mod.rs:816-829;
  DECISIONS.md promises a ruling for every spec-silent choice, yet `{}` as
  a record pattern (src/parser/pat.rs:254-271, accepted in match arms and
  let-LHS) and postfix `Upper()` calls in expression position (parse clean
  as Call{CtorName, []}) are both unrecorded. Fix: (a) I/DECISIONS owner
  adds two numbered rulings — empty record pattern accepted (same
  nothing-to-forbid class as R-M2-34/46), and expression-position
  nullary-ctor calls parse (representable; semantic rejection is M4's,
  mirroring R-M2-42/43's division of labor); (b) Grok task: add pinning
  tests/fixtures — ok fixtures for R-M2-34, R-M2-46, and empty `{}`
  pattern; err fixtures for R-M2-45 and a missing-`from` case like
  `import { A } fro "m"` (asserting E0023 and that a following declaration
  still parses); update PLAN.md corpus counts if it states them.
  Acceptance: each ruling has exactly one pinning test/fixture;
  DECISIONS.md rulings numbered and cross-referenced; build+tests green.
  *Resolved: R-M2-50/51 recorded; parse_import_empty.ono,
  parse_extern_empty.ono, parse_empty_record_pattern.ono,
  lambda_underscore_param.ono, and import_missing_from.ono pin them.*
- **Public parse() has an undocumented stack-size precondition: legal
  input within the depth-500 limit can overflow a default 8 MiB thread
  before E0024 fires.**
  src/parser/mod.rs:29 parse()'s doc states only the R-M2-21 phase gate;
  DECISIONS.md R-M2-18's own refinement records that ~410 nested paren
  levels overflow an 8 MiB debug stack, so inputs between ~410 and 500
  SIGSEGV a library caller on a default thread — the CLI (src/main.rs
  64 MiB thread) and every test harness privately compensate. Do NOT
  relitigate the 500 limit (recorded ruling); the gap is the implicit
  precondition (law 3). Fix (Grok task, doc-only): extend parse()'s doc
  comment with a second precondition paragraph — 'Stack: depth-limit-500
  inputs can require ~64 MiB of stack in debug builds; run on a dedicated
  large-stack thread as src/main.rs does (see R-M2-18)' — and add one
  sentence to the R-M2-18 entry in DECISIONS.md noting the precondition is
  now documented on the public entry. Acceptance: doc present on parse(),
  no behavior change, zero snapshot diffs, build+tests green. This matters
  now because M3/M4 will add new parse() call sites.
  *Resolved: parse()'s doc carries the Stack precondition paragraph;
  DECISIONS.md R-M2-18 notes it.*
