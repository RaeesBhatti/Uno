# The Uno Language Specification

*Draft 0.15 — 2026-07-22. Supersedes draft 0.14. "Uno" remains a working title.*

*Reconciled with the self-hosted compiler (2026-12): as of `d13fc3e`,
propagation is prefix `try` (§7.2), not postfix `?`; `type A = B` equations
are rejected (E0633, §3.4); Dict/Set keys follow §10.2. The later `uno test`
command runs `test` blocks (§13.1). Where an older passage still differs from a section marked
"Implementation status", the status text describes the compiler.*

*Current target model: Uno has exactly two build targets, `posix` and `web`.
The corresponding host packages are `posix:*` and `web:*`; portable packages
remain under `uno:*`. The former Node.js target and `nodejs:*` packages have
been removed.*

*Changes from 0.14, in brief: **Nullary functions are illegal** except `main` and
`extern` signatures (**E0411** / R-NO-NULLARY-FN). A parameter-less pure body is a
module `let` value, not a function.*

*Changes from 0.13, in brief: **Host I/O is not language stdlib.** Removed `std/fs`,
`std/timer`, and `web/http` from the builtin table and runtime. `uno:*` is portable
only; host APIs use target-specific `posix:*` or `web:*` packages. Nested
`uno:web/…` is illegal.*

*Changes from 0.11, in brief: **Imports use schemes** `uno:`, `posix:`, `web:`,
and `file:` (replacing bare package and path forms). `pkg:` was added later for
first-party packages (§11.1).*

*Changes from 0.10, in brief: **`Cell` is removed.** There is no mutable Uno
value type. Bindings and data are immutable; mutable state lives only inside
platform handles (`extern` / abstract types). Streaming accumulation is a
platform concern (e.g. `onDataUntil`), not app-side cells.*

*Changes from 0.9, in brief: **`Nil` is removed.** There is no unit type or
value. **R-NO-DONE:** no ambient empty-success type (`Done` / `done()` / `std/done`).
`main` / `test` return any success payload `T` | `Result<T, E>` | `AsyncResult<T, E>`.
Domain nullary ADTs (`Written`, `ReactorClosed`, `Handled`, module-local tokens) stay
where a named proof of progress is needed. **A value `if` requires `else`.**
Language carriers add **`UInt`** and **`Bytes`**; fixed widths live in
`std/u8`…`std/i32`. **R-NO-PROP:** functions
must not return pure `Bool`, and no parameter, lambda parameter, stored field,
record-literal field or exported value may have a type containing `Bool` — E0410. Domain ADTs including two-nullary
sums are allowed in every position. Normative companion:
`docs/type-system.md`.*

*Changes from 0.8, in brief: **`Dynamic` is removed.** Opacity is abstract types
(§3.4) and ADTs only. Known wire shapes use `Schema<T>` and first-class
`Codec<Wire, T>` values; genuinely unknown JSON uses the closed
`uno:json_value.Value` ADT. Extern signatures declare concrete or abstract
types; foreign handles are abstract brands.*

*Changes from 0.7, in brief: **anonymity may flow, but not rest.** A function's
parameter list now formally denotes an anonymous record type — labels are its
fields, the body receives it destructured, calls construct it, and **call-site
punning** follows (`addEvens(first, second)` — bare identifiers are puns, never
positions). The pipe fills the first-declared field. **Anonymous records are
values only** (§3.2): `{ field: expr }` literals are fine; `{ field: Type }` in
type position is **E0632**. Named shapes carry structure across signatures and
exports. Storage builtins still ban anonymous record *elements* (R2). (Former
`Cell` storage is gone.) Shape types gain constructor-spread update
(`User(..u, membership: Lapsed)`); `schema.shape` targets declared shapes;
variadics are named `List` parameters; hot tasks make
bind-then-await the heterogeneous parallelism idiom.*

*Changes from 0.6, in brief: **the trust surface is developer-owned.** Extern
declarations may claim any Uno type and are trusted as written — the language
performs no boundary validation; an extern block is its author's assertion that
the foreign code honors Uno's runtime representations (§12.2). Guarantee 1 is
reworded honestly: sound modulo extern declarations, with the whole
trust surface greppable as `extern`. The stdlib ships spec-typed platform
bindings (`web/*` carries the DOM spec's types); schemas and codecs validate
wire data. Extern blocks gain `as`-renames.*

*Changes from 0.5, in brief: **the mental-execution law.** Dot-invoked behavior is
deleted in every variant — the dot reads data, never invokes behavior. Behavior is
always addressed: `module.verb(...)` or same-file bare calls, chained with pipes.
**Labels are total**: every argument written at a call site is labeled; the piped
subject is the only unlabeled flow, and it is unwritten (`x |> f(...)` fills `f`'s
first parameter). Postfix `?` now scopes over an entire pipeline (the rebind idiom
retires); the Option-pipe `|?>` runs a stage only under `Some`, with the
flattening law. Templates are tag functions: the built-in default tag accepts any hole type
`T` whose home module exports `toString(of: T): String`; custom tags are named
at the expression. The old §6 resolution machinery (home modules as method sets,
collision bans, method-miss errors) is deleted wholesale, not replaced.*

> Uno is a small, sound, expression-oriented functional language with a syntax
> deliberately close to TypeScript. It compiles to readable JavaScript (ES modules).
> This document is the language specification: every rule an implementer needs, with
> examples. Design rationale lives in the v0.1 design document and the review record.

---

## 1. Guarantees

A Uno program that compiles has these properties:

1. **Types are true, up to the trust you extend at the FFI.** Inside the
   language there is no `any`, no cast, no assertion. At the boundary, `extern`
declarations are **trusted assertions by their author** (§12.2): the entire
   trust surface of a program is its `extern` blocks — explicit, enumerable,
   greppable, developer-owned. Uno is *sound modulo extern
   declarations*. The stdlib's platform bindings carry the platform's types; schemas
   and codecs (§12.1) validate structured wire data.
2. **Absence is typed.** No `null`, no `undefined`. `Option<T>` is the only encoding
   of "maybe no value."
3. **Failure is typed.** No exceptions in normal control flow; fallible functions
   return `Result<T, E>`. No expression aborts the program (§7.4).
4. **Bindings never change; data never mutates.** There is no assignment, no
   mutable capture, and no `Cell`. Mutable state lives only inside platform
   handles (abstract types / `extern`) (§9.2).
5. **Matches are total.** `match` must cover every case or include a wildcard arm.
6. **Self-tail calls never grow the stack.** Guaranteed elimination, §5.4.
7. **A name is a claim.** Every `type` declaration creates identity: possession of
   an abstract value is proof it passed through its home module's API (§3.4).
   There is no named transparency — anonymous types (§3.2) are the only
   transparent ones. **Anonymous records are values only** (§3.2): you may write
   `{ x: 1 }` as a literal (including private module-level `let`s) but never as a
   type (`{ x: Int }` in parameters, returns, or annotations). Shapes that need
   a type use a named declaration.

Two design laws govern every feature:

- **One meaning, many familiar spellings** — every sugar (`?.`, `??`, `try`,
  `return`, `await`, `|>`, `|?>`, templates) desugars to the single
  expression/ADT core, and sugar is admitted only when its semantics are exactly
  the core's.
- **The mental-execution law** — a reader must be able to run the program in
  their head using only (a) the fixed rules of the language and (b) the text
  visible at the expression. No construct resolves a name by consulting context:
  not the receiver's type, not the import block, not file scope beyond the
  visible qualifier. Consequences: **the dot reads data and never invokes
  behavior; behavior always carries its address** (`result.mapErr(…)`) or is
  defined on the same page (bare calls to same-file functions); **and every
  written argument carries its name** (§5.1) — the reader never counts
  positions. If understanding a line requires a reference check, the construct
  is wrong.

---

## 2. Lexical structure

### 2.1 Comments

```ts
// line comment
/// doc comment — attaches to the following declaration; extracted by `uno doc`
```

There are no block comments.

### 2.2 Identifiers and the naming law

Casing is **syntax**, not convention:

- `PascalCase` — types and constructors, **required**: `User`, `Some`, `HttpError`.
- `camelCase` — values, functions, parameters, fields, modules, **required**: `userName`, `mapErr`.

This is what makes patterns unambiguous (§4.5): in a pattern, a PascalCase name is
always a constructor, a camelCase name is always a fresh binding. `free` can never
be a typo for the constructor `Free`.

### 2.3 Literals and templates

```ts
42          1_000_000       0xFF          // Int
3.14        1.0             6.02e23       // Float (a `.` or exponent makes it Float)
true  false                               // Bool
"hello"     "line\nbreak"   "\u{1F600}"   // String (escapes: \n \t \\ \" \u{…})
`${count} users online`                   // template — default tag, see below
sql`select * from ${table}`               // tagged template — tag named at the site
[1, 2, 3]                                 // List
{ x: 1.0, y: 2.0 }                        // record
void                                      // the only value of `void`: nothing to report
```

`1` is always `Int`; `1.0` is always `Float`. There are no polymorphic numeric
literals and no suffixes.

**Templates are tag functions.** Every template has a tag; holes are checked
against what the tag accepts:

- An **untagged** template uses the **built-in default rule** — it is not a tag
  function (no function type could accept the heterogeneous set): it produces
  `String`. Each hole of type `T` is legal only when the module that owns `T`
  defines `toString(of: T): String` (**R-TEMPLATE-TOSTRING**): language
  scalars / fixed-width carriers use their companion packages (`std/int`,
  `std/string`, …); named types (ADT / abstract) use the type's home module.
  The hole desugars to that call, so stringification is always a named
  function the reader can find. Types with no home (anonymous records,
  functions, `void`) cannot be holes; missing `toString` is E0820 (convert
  explicitly, e.g. `` `${inspect(user)}` ``).
- A **tagged** template names its tag at the expression — a same-file or
  module-qualified **declared function**, so the meaning is on the page. The
  tag contract is a *declaration requirement*, not a type: the tag's
  first-declared parameter receives the literal parts (`List<String>`), and it
  declares a parameter labeled `holes:` (`List<H>`). ``tag`a${h}b` `` desugars
  to the pipe `["a", "b"] |> tag(holes: [h])` — the piped value is the one
  sanctioned unlabeled flow (§5.1), so the sugar's semantics are exactly the
  core's (§1). As a function type (§5.2) the tag is
  `(parts: List<String>, holes: List<H>) => R` (its first label is whatever the
  tag declares), fixing the hole type `H` and the template's
  result `R`. (Heterogeneous holes are encoded by making `H` an ADT of the
  tag's module — and `H` can never be a record: `List<record>` is E0632, §3.2.)

### 2.4 Line termination and continuation

Newlines terminate constructs (expressions and declarations alike). There is
exactly **one continuation rule**, stated here so it cannot be mistaken for ASI:

> A line whose first token is one of the continuation tokens
> `|>  |?>  .  ?.  ??  |  +  -  *  /  %  ==  !=  <  <=  >  >=  &&  ||  =>`
> continues the previous line's construct. Nothing else does. `|` continues only
> `type` declarations (it is not an expression operator); every other token
> continues expressions.

```ts
let names = users
  |> list.filter(where: isActive)     // continues: leading |>
  |> list.map(transform: displayName)

type Shape =
  | Circle(radius: Float)             // continues the type declaration: leading |
  | Rect(w: Float, h: Float)

let x = f
(y)          // does NOT continue: two expressions — `f`, then `(y)`. Likely an error you want.
```

Consequences worth knowing: `(` and `[` never continue a line — calls that need
wrapping break *inside* the parentheses, which is where the formatter puts them.
And because `-` is a continuation token, a line can never *begin* with unary
negation (`-x` after a complete expression is subtraction); write `0 - x` or
parenthesize on the previous line. The formatter never produces either ambiguity.

### 2.5 Blocks vs records

`{` opens a record literal only where an expression is expected AND the first token
inside is `identifier:` or `...`. Otherwise `{` opens a block. The one ambiguous
case is an empty `{}` — that is always the empty record; there is **no empty
block** and **no unit type** (and note `if (c) {}` is a parse/type error). The grammar
does not require parentheses around record-bodied lambdas — `(x) => { value: x }`
parses as a record by the rule above — but the formatter always writes
`(x) => ({ value: x })` for the reader's benefit. (Labeled call arguments never
collide with this rule: `name:` inside `f(…)` argument position is a label, `name:`
directly after `{` in expression position is a record field.)

### 2.6 Keywords

```
let function type export import from as if else match return
async await extern test inspect discard true false
```

`from` is contextual: reserved only inside `import` forms; elsewhere it is an
ordinary identifier. `inspect` is a **keyword expression-form** with call-like
syntax (§10.3), not a stdlib function — its operand is exempt from the labeling
rule the way operator operands are.
`law`, `proof`, `calc`, `by`, `definition`, and `congruence` are contextual
proof words (§13.2); they remain usable as ordinary identifiers outside their
proof-syntax positions.

---

## 3. Types

### 3.1 Primitives — honest edition

| Type | Companion module | Semantics |
|---|---|---|
| `Bool` | `std/bool` | `true` / `false` |
| `Int` | `std/int` | JS safe-integer semantics: integral values in ±(2⁵³−1), stored as JS numbers. Literals outside the range are a **compile error**. Numeric `+ - * / %` and non-literal unary `-` yield **`Result<Ok, ArithError>`** (R-ARITH-RESULT): overflow and division-by-zero are `Err`; Ok type is the lub of the operands (fixed-width preserved when both sides match). `/` truncates toward zero. Helpers: `int.toString`, `int.toFloat`. |
| `UInt` | `std/uint` | Safe integer ≥ 0 (same JS number carrier). No bare integral literal of this type — use `uint.fromInt` / `uint.from`. Arithmetic is closed: `UInt` op `UInt` only. |
| `Float` | `std/float` | IEEE-754 double. `0.0 / 0.0` is `NaN`; `1.0 / 0.0` is `Infinity`. `float.nan`, `float.infinity` are provided; there are no NaN/Infinity literals. |
| `String` | `std/string` | The JS string type. `string.length` and all `std/string` functions count **Unicode code points** unless a function's doc says otherwise; `string.utf16Length` exposes the raw JS length for FFI work. Strings are immutable. |
| `Bytes` | `std/bytes` | Contiguous bytes → JS `Uint8Array`. Construct via `std/bytes` (no dedicated literal in v1). Not a Dict/Set key. |
| `Never` | — | The type of expressions that do not produce a value: `return e`, the propagating arm of `try`, and a call to a function that never returns, such as `posix:process` `exit`. `Never` unifies with every type — this is what makes `let port = match int.fromString(of: text) { Ok(n) => n, Err(_) => process.exit(code: 2) }` well-typed (`port : Int`). `Never` may be named only as the return annotation of a diverging `function` or extern function (`function usage(message: String): Never`); anywhere else (parameters, `let` annotations, type arguments) it is **E0311**. There is **no** `Nil` / unit type. |

A **companion module** names where the stdlib's functions *for* a language
scalar live (`int.toString`, `string.compare`). That association is **semantic
for untagged templates** (R-TEMPLATE-TOSTRING): default-tag holes of type `T`
require `toString(of: T): String` on T's companion / home module. Otherwise the
companion confers nothing on the type. The only other semantic role a module
plays for a type is the abstraction equation scope of §3.4.

No implicit coercion exists anywhere. `1 + 1.5` and `"n = " + 3` are type errors.

### 3.2 Records — anonymous, structural, and only in motion

```ts
let point = { x: 1.0, y: 2.0 }          // a local: flow
let moved = { ...point, x: 3.0 }        // spread update: same fields, same types
let { x, y } = moved                    // destructuring — irrefutable in let (§4.5)
```

> **Anonymous records are values only.** A written `{ … }` is always a **value**
> (literal). It is never a type expression. Inference may still give a value a
> structural record type; you simply cannot *write* that type. When a shape needs
> a name in a signature or on the public API, declare a type (§3.3).

**Value positions** (legal): record literals, punning, and spread; local and
**private module-level** `let` bindings that *hold* record values; destructuring
patterns (`let { x, y } = r`; an empty `let {} = r` binds nothing and is
**E0423**, §4.2); fold accumulators built as
values (`from: { sum: 0, count: 0 }`); nested record values. Parameter *lists*
still *denote* an anonymous record for labeling (§5.1) — that is call-site sugar,
not a written `{ x: Int }` type.

**E0632 — anonymous records cannot be used as types / need a name:**

- **R0 — never as a type.** `{ field: Type }` is **E0632** in parameters,
  returns, annotations, type-decl fields, and under `Option`/`Result`/…  
  Use a value literal or a named type (`type Point = Point(x: Int, y: Int)`).
- **R1 — inside `type` declarations**: same as R0 for nested records.
  Self-brands remain `type Bytes = Bytes` only (§3.4 / R-NO-TYPE-EQ).
- **R2 — storage builtins** `List` / `Dict` / `Set`: no anonymous record
  elements, written or inferred (`[{ name: "ana" }]` is E0632).
- **R3 — public API.** Private module-level record **values** may rest
  (`let digits = { "0": 0, … }`). **Exported** bindings must not have an
  anonymous record type. To export a shape, name it.

Mechanics:

- Records are structural (same field names and types — same type) and closed;
  spread update may neither add, remove, nor retype fields. **Records cannot be
  named as type aliases** (§16); a named shape is an ADT (§3.3).
- Dot on a record is field access (§6). Field types may be functions;
  `handlers.cancel(task: t)` is field access followed by an ordinary labeled call
  of a function *value* (§5.2).
- Inference note: `(p) => p.x` alone has no principal type (records are closed,
  no row polymorphism). Annotate with a **named** type, or let a call site fix
  `p` from a record **value** context.

### 3.3 ADTs — declared public structure

```ts
type Shape =
  | Circle(radius: Float)
  | Rect(w: Float, h: Float)

type Plan = Free | Pro(seats: Int)

type Membership = Active | Lapsed

type User = User(name: String, membership: Membership)   // single-constructor shape type
```

Declaring constructors is *choosing a public structure*: exporting the type exports
its constructors, its matchability, and (for single-constructor types) its fields.
To have a type without public structure, use an abstract type (§3.4).
Every constructor's payload or named field types must be recursively complete,
including private types and private fields; constructors have no inference body.
A nullary constructor has no field types to declare. Bare `()` is invalid type
syntax (**E0011**); a zero-parameter function type is `() => ReturnType`.

Constructor forms:

- **Shape form** — one or more **named** parameters: `Rect(w: Float, h: Float)`.
  Construction uses labels (`Rect(w: 3.0, h: 4.0)`), patterns pun or rename
  (§4.5), and — for single-constructor types — **the named parameters are the
  type's fields**: `user.name` is field access. Multi-constructor types have no
  fields; use `match`.
- **Payload form** — exactly one **unnamed** parameter, allowed **only in
  multi-constructor types**: `Some(T)`, `Ok(T)`, `Err(E)`. The declaration names
  no parameter, so there is no label to write: construction and patterns are
  bare — `Some(x)`, `Ok(v)`. (This is the one place an argument appears
  unlabeled, and it is unlabeled because no name exists — consistent with
  "labels live on declarations," §5.2.)
- **Nullary** — no parameters: `Free`, `None`.

A single-constructor type whose only constructor has an unnamed payload is a
**compile error** with a pointed hint — that declaration is an abstract type
wearing the wrong clothes:

```ts
type UserId = UserId(Int)
// ✗ error[E0631]: a single-constructor type with an unnamed payload adds a wrapper
//   where the language has a wall.  hint: type UserId = Int   (§3.4)
```

Shape values update by **constructor spread** — the resting counterpart of
record spread: `User(..u, membership: Lapsed)` builds a new `User` from `u` with
`membership` replaced (same fields, same types; §4.5's patterns are the read side).

Constructors are functions (`Circle(radius: 2.0)`; as *values* they keep their
field labels, `make(radius: 2.0)` — §5.2). A user type's **home module**
is the module whose source text contains its `type` declaration; re-exporting never
changes it.

A shape field may be marked `private`, for example
`Handle(private identity: HostIdentity)`. The home module may construct,
project, and pattern-match that constructor. Every other module receives
**E0634** if it names the constructor in a construction or pattern, imports the
constructor by name, or projects the private field. The type itself remains a
valid public API type. Privacy is preserved in formatted source and module
metadata; it is not erased after parsing. A private field hides access to its
value, while an opaque field type separately prevents scalar forgery. POSIX
resource capabilities require both properties.

### 3.4 Abstract types — a name is a wall

> **Implementation status.** The equation form `type Name = T` described below
> is deferred: the compiler rejects every equation to another type with
> **E0633** (`type UserId = Int` included). The shipping nominal wall is a
> single-constructor shape with private fields:
>
> ```uno
> // ids.uno
> export type UserId = UserId(private value: Int)
>
> export function parse(n: Int): Option<UserId> {
>   return n > 0 ? Some(UserId(value: n)) : None
> }
>
> export function toInt(id: UserId): Int {
>   return id.value
> }
> ```
>
> Inside the defining module the constructor and every field are ordinary.
> Another module may name the type and call the exported API, but constructing
> `UserId(value: …)` or reading `id.value` there is **E0634**; possession is
> still proof. Self-brands for host values (`type Conn = Conn`) remain legal.
> A single constructor with an unnamed payload (`type UserId = UserId(Int)`) is
> **E0631**. The rest of this section records the design intent for equations.

```ts
type UserId = Int
type Token  = { hash: String, expires: Int }
type Handler = (request: Request) => AsyncResult<Response, HttpError>
```

> `type Name = T`, where the right-hand side is an existing type (not a
> constructor list), declares an **abstract type**. **Inside the declaring
> module, the equation is in scope: `Name` and `T` are the same type. Outside,
> `Name` is opaque — no equation, no conversion, no construction, no field access,
> no exceptions.** The module boundary is the abstraction boundary.

```ts
// ids.uno
export type UserId = Int

export function parse(n: Int): Result<UserId, IdError> {
  if (n > 0) { Ok(n) } else { Err(NotPositive) }   // inside: n IS a UserId
}
export function toInt(id: UserId): Int { id }       // identity — erased in output
export let schema: Schema<UserId> = schema.transform(
  from: schema.int,
  decode: parse,
  encode: toInt,
)
```

```ts
// elsewhere
import "ids"
let id = try ids.parse(n: 7)  // the only door in
banUser(id: id)               // ✓
banUser(id: 7)                // ✗ expected UserId, got Int
let m = id + 1                // ✗ UserId is not Int out here
ids.toInt(id: id)             // ✓ the exported API is the entire surface
```

Rules and consequences:

- **No constructor exists** — there is nothing to wrap or unwrap, at any layer.
  An abstract type has zero runtime existence: `UserId` *is* `Int` in the output
  (§14). This is the erasure guarantee: naming costs nothing.
- Possession is proof: outside code can only obtain the value through exported
  functions, so an abstract value has always passed the home module's API
  ("parse, don't validate", enforced rather than encouraged).
- Inside the home module, a bare name refers to the file's own definition
  (ordinary lexical scope) — so delegation reaches the underlying type's
  companion **qualified**: `export function toString(id: UserId): String {
  int.toString(of: id) }` (a bare `toString(id: id)` in that body would call
  itself).
- The home module owns the full lifecycle: constructors-of-sorts (`parse`, `of`),
  projections (`toInt`), and **the schema** — outside modules cannot construct,
  so they cannot decode; exporting `schema` is the normative convention (§13).
- Abstracting over a record or function hides it wholly: no field access, no
  calling, outside. An abstract function type is used through an exported
  invoker (`handler.handle(h, request: req)`), which buys representation freedom.
- Abstracting over a private ADT is how a module ships matchable structure
  internally but a sealed handle externally.
- Honest cost, stated: operators don't cross the wall. `type Meters = Float`
  means `m1 + m2` is a type error outside `meters.uno`; unit arithmetic is
  exported functions or nothing. Units are modules with APIs.
- Internal candor: inside the home module, `UserId` and a sibling
  `type OrderId = Int` are both just `Int` — the wall protects the API, not the
  author. Keep abstraction modules small.

**There are no type aliases.** Anonymity is the only transparency (§3.2); if any
`Int` is acceptable, the type is `Int`. Two names for one type, or a name that
means nothing, are the confusions this section exists to delete. (The one job
aliases did that nothing else covers — abbreviating a long function type used
casually within one module — is deliberately unserved; write it out, or promote
it to an abstract type with an invoker. Revisit trigger recorded in §16.)

### 3.5 Built-in generic types

| Type | Companion module | Notes |
|---|---|---|
| `Option<T>` | `std/option` | `Some(T) \| None` — payload/nullary forms |
| `Result<T, E>` | `std/result` | `Ok(T) \| Err(E)`; **`E` must not be a language scalar** (R-RESULT-ERR / E0416) |
| `List<T>` | `std/list` | immutable, array-backed; literal `[1, 2, 3]` |
| `Dict<K, V>` | `std/dict` | immutable map; `K` restricted, §10.2 |
| `Set<T>` | `std/set` | immutable set; `T` restricted as Dict keys, §10.2 |
| `AsyncResult<T, E>` | `std/asyncresult` | typed future, §8 |
| `Schema<T>` | `uno:schema` | validated structural description, §12.1 |
| `Field<T>` | `uno:schema` | object-member presence policy, §12.1 |
| `Codec<Wire, T>` | `uno:codec` | executable bidirectional format mapping, §12.1 |

There are **no tuples**. Where other languages return pairs, Uno returns a record:
`function divMod(of: Int, by: Int): { div: Int, mod: Int }`. (Names beat positions —
the same conviction that drives §5.1.)

`List` cost model (normative): index and length O(1); `map`/`filter`/`fold` O(n);
prepend, append, and update O(n) (copy). **Design intent, normative for the
stdlib:** element-at-a-time list building must never be necessary — `std/list`
provides the bulk constructors (`unfold`, `mapAccum`, `generate`, `repeat`, ranges)
that the runtime implements with an internal mutable buffer, which no O(n)-per-step
user recursion can match. Reach for those, not hand-rolled accumulation.

### 3.6 Generics and inference

```ts
export function map<T, U>(of: List<T>, transform: (item: T) => U): List<U> { ... }
```

- Type parameters are declared in `<...>` on `function` and `type` declarations
  (both forms — `type Tagged<T> = T` is a generic abstract type).
- Checking is **bidirectional**: types flow both out of expressions and *into*
  lambda parameters from expected types. A lambda input requires an explicit
  type or an expected parameter type without unresolved type holes. Annotated
  bindings and callback arguments supply that context. An uncontextual stored
  lambda cannot infer its parameters from future calls (**E0311**).
- Every declared function parameter has an explicit complete type. A private
  function may omit its return annotation only when its published declaration
  signature infers a return type without unresolved holes; otherwise the
  declaration is **E0311**. Checking uses that same bound signature. An omitted
  return depending on a later declaration or unresolved recursion requires an
  explicit annotation; a later checking environment does not re-infer it.
  Empty or partial carriers such as `None`, `[]` and `Ok(value)` may require
  an explicit return annotation to determine their missing type arguments.
- Exported module-level functions require explicit complete parameter and return
  types. Exported `let` values require an explicit complete type annotation,
  including scalar, aggregate and callable values. Missing annotations are
  **E0311** at the exporting declaration. Imported interfaces use
  these declared types; private module bindings and locals retain inference.
- All explicitly present annotations and all bodyless constructor/extern
  signatures must be complete. Malformed or empty type syntax is **E0011**;
  declarations or constructed type interfaces retaining unresolved holes are
  **E0311**. Builtin aggregates such as `List`, `Option` and `Result` reject
  missing or wrong-arity arguments when type conversion would retain holes.
- These checks close unresolved type-hole erasure. Existing declared generic
  semantics remain; unresolved call-generic provenance and nominal generic
  arity remain separate compiler audits, not guarantees of this rule.
- Values of a type-parameter type have no fields.

---

## 4. Expressions

### 4.1 Bindings

One keyword, `let`. No reassignment anywhere (`x = y` is not a form in the grammar).
Shadowing is legal and idiomatic — but note it is *rebinding*, observable with closures:

```ts
let x = 1
let f = () => x
let x = 2
f()              // 1 — f captured the first binding. Shadowing is not mutation.
```

**No binder of any kind — `let`, function parameter, lambda parameter, pattern
binding — may bind a name currently bound to an imported module.** This keeps
`json.parse(...)` meaning the same thing on every line of a file, and makes the
head of every dotted path classifiable by scope alone: module name → qualified
call; anything else → a value, and the dot reads a field (§6).

Module-level `let` is allowed, evaluated top-to-bottom at module load; module-level
bindings may be exported. Mutual recursion is legal between `function` declarations
(they are hoisted within their module) but not between module-level `let` bindings.
Reading a module `let` in an initializer above its declaration is **E0300**
("read before it is initialized").
An exported binding declares its complete interface, for example
`export let answer: Int = 7`; `export let answer = 7` is **E0311** even when the
initializer has an obvious scalar type. This is a public API constraint, not a
restriction on local or private value inference (§3.6). A private unannotated
module `let` is inferred from its initializer and must infer completely:
`let limit = 3` is fine, `let items = []` is **E0311**.

`let _ = e` binds nothing. It does not count as a use of the names in `e`
(**E0414**), and it does not make a discard legal (**E0423**, §4.2).

### 4.2 Blocks and `if`

A block used as a value yields it with `produce`. An `if` used as a value
**requires `else`**, and both branches must produce the same type. An `if` used as
a statement runs its branches for their effects and may omit `else`:

```ts
let label = if (n > 0) { produce "positive" } else { produce "non-positive" }
if (verbose) { log.info(message: "starting") }
```

**A dropped value is an error (R-NO-DISCARD).** An expression evaluated only for
its effects must have type `void` or `Never`. Dropping any other value is
**E0423**, in every place that would drop one:

- a statement in a block, including one inside a branch of a statement-position `if`;
- an arm of a statement-position `match`, including whatever the arm produces;
- `let _ = e`, in a block or at module level.

```ts
save(user)                      // E0423: value of type `Result<UserId, DbError>` is discarded
let _ = save(user)              // E0423: `let _` is not an escape hatch
match save(user) {              // handled: each outcome says what happens
  Ok(_) => void,
  Err(error) => log.warn(message: error.message),
}
try flush(of: buffer)           // fine: the success payload is `void`
log.info(message: "saved")      // fine: returns `void`
```

A `_` inside a pattern (`Some(_)`, `let Point(x, _) = p`, `[_, ...rest]`) ignores
part of a value the program is handling and stays legal. A dropped linear value
is **E0419**, not E0423. At module level, where no binding may be linear,
`let _ = open()` with a linear result is **E0421**.

Evaluation is strict, left-to-right, everywhere: function arguments (in their
*written* order, even when labels are reordered — see §5.1), record fields, list
elements, operator operands, pipeline stages.

### 4.3 Operators and precedence

From tightest to loosest ( * = right-associative):

```
1.  postfix calls & dots:  f(args)   x.field   x?.field
2.  prefix:                !   -   await
3.  * / %
4.  + -
5.  < <= > >=
6.  == !=
7.  &&
8.  ||
9.  ??                     *
10. |>   |?>               (left-associative, mixable)
11. prefix propagation:    try e   (operand extends to the end of the expression)
12. =>  (lambda body)      *
```

Prefix `try` takes **everything to its right**, deliberately — it is looser than
pipes. Consequences, straight from the table with no exceptions:

- `try await http.get(url: u)` ≡ `try (await http.get(url: u))` — the §8.3
  ruling is a corollary.
- **`try` scopes over an entire pipeline**:
  `try codec.decode(input: source, using: configJson) |> result.mapErr(to: (e) => BadConfig(message: e.message))`
  propagates the whole pipeline's Result.
- The idiom is **`try` starts a binding** (§7.2); `uno fmt` warns when `try` is
  nested inside another expression rather than being a `let` value, a
  statement, or a `return`/`produce` operand. There is no postfix `?`
  propagation; `x ? a : b` is the conditional expression.

Other rules:

- Arithmetic `+ - * / %` (and non-literal unary `-`): numeric operands in the
  same lane (`UInt`/`Float` closed; integer family `U8`…`I32`/`Int` with Ok =
  lub). Result type is **`Result<Ok, ArithError>`** (R-ARITH-RESULT). `+`
  additionally concatenates `String + String` → `String`. These are **built-in
  resolutions over a closed set**, not user-extensible overloading; when the
  operand type is undetermined (`(a, b) => a + b` with no context), defaulting is
  to `Int` (or a compile error when that fails). Abstract types are outside the
  closed set outside their home module (§3.4). Bitwise ops live on fixed-width /
  `Bytes` modules, not bare `Int`/`UInt`/`Float`.
- `== !=`: structural equality, §10.
- `&& || !`: `Bool` only, short-circuit.
- `?.` and `??` are single tokens. `x?.f` never lexes as `x ? .f`.

### 4.4 Pipes — the flow of behavior

> `x |> f(a: 1)` calls `f` with `x` as its **first parameter** and the labeled
> arguments filling the rest. This is a **context-free rewrite**: one fixed rule,
> no name resolution — which is why it passes the mental-execution law where
> dot-invocation could not. **The piped value is the only argument that is ever
> unlabeled — and it is unwritten.**

The right side must be a call or a (possibly module-qualified) function name:
`x |> normalize` calls `normalize` with `x` as its first parameter;
`xs |> list.reverse` likewise.

```ts
users |> list.filter(where: isActive) |> list.map(transform: displayName) |> list.sort(by: byName)

let loaded = try codec.decode(input: source, using: configJson)  // try takes the pipeline
  |> result.mapErr(to: (e) => BadConfig(message: e.message))
```

**The Option-pipe `|?>`** runs its stage only under `Some`, with the flattening
law: `opt |?> f(args)` is `None` when `opt` is `None`; otherwise it applies `f`
with the payload as first parameter and, if the stage's own result is an
`Option`, **flattens** — `Option<Option<U>>` never appears. Each `|?>` stage is
independently marked; `|>` and `|?>` mix freely, and a `|>` after an
Option-carrying stage pipes the `Option` itself:

```ts
maybeTimer |?> timer.cancel                                   // Option<Timer> → Option<Cancelled>
document.query(selector: "#save") |?> element.on(event: Click, handler: save)
config.port |?> net.validatePort |?> net.connect            // flattening: stays Option<Conn>
```

(Precedent: Clojure's `some->`. `|?>` is to pipelines what `?.` is to fields.)

### 4.5 `match` and the pattern grammar

```ts
match user.plan {
  Free                        => showUpgradeBanner(),
  Pro(seats) if seats > 10    => showEnterprisePitch(),
  Pro(_)                      => 0,
}
```

Pattern forms:

```
_                       wildcard
name                    binding (always camelCase — §2.2 makes this unambiguous)
42  "yes"  true  false  literal (Int, String, Bool — not Float)
Some(p)                 payload constructor: positional subpattern
Circle(radius)          shape constructor: named parameters, punned…
Rect(w: width, h: _)    …or `name: subpattern`; any SUBSET may be matched
Free                    nullary constructor
{ name, active: a }     record: punned binding, or field: subpattern (subset ok)
[]  [x]  [x, ...rest]   list: exact or head/rest; rest takes a binding or `_`,
                        last position only
p as name               bind the whole value while matching p
p | q | r               or-pattern — arm matches if any alternative matches
```

Rules:

- **Exhaustiveness is required** (**E0801**, listing the missing patterns), and
  an arm that earlier unguarded arms already cover is **E0802**. The checker
  uses Maranget-style usefulness over the full pattern matrix; each
  or-pattern alternative is checked on its own, so an alternative already
  covered makes its arm redundant. Guarded arms (`if …`) never count toward
  exhaustiveness. Or-patterns cover the union of their alternatives
  (`"a" | "b"` covers both; `Get | Head` covers both constructors). A
  catch-all binder is typed as the **remaining** constructors, so a nested
  `match` on it need only cover those.
- **Or-patterns** (`p | q`) are outermost among pattern forms: `as` binds
  tighter, so `"a" | "b" as x` means `"a" | ("b" as x)`. All alternatives of an
  or-pattern must bind the **same set of names** with unifiable types
  (Rust-style); `Some(x) | None` is an error because `x` is only on the left.
  Or-patterns appear only in match-arm position (not `let` / parameters).
- No Float literals in patterns (Float equality is too sharp a knife — match
  on ranges with guards).
- Arms are expressions; no fallthrough.
- `match` on `Int`, `String`, `Bool` requires a wildcard or full coverage (`Bool`
  can be covered by `true`/`false`).
- Abstract types (§3.4) have no patterns outside their home module (there is
  nothing to match); inside, the equation is in scope and the underlying type's
  patterns apply.
- A `let` pattern must be irrefutable for its value's type: record patterns
  (§3.2) and single-constructor shape patterns (`let User(name) = u`). A
  refutable `let` is **E0801** (`let Some(x) = o` with `o : Option<Int>`
  names the missing `None`). A pattern is also accepted when the value is
  statically known to match (`let Some(x) = Some(y)`). Everything else must
  `match`.

### 4.6 Lambdas and `return`

```ts
let double = (x: Int) => x * 2
let bump   = (p: { x: Float }) => ({ ...p, x: p.x + 1.0 })
```

Lambda parameter names are the lambda's call labels (§5.2):
`double(x: 21)`. A lambda is a value, not a declaration. A lambda's value is **its body expression**
(no `return` in lambdas — `return` inside a lambda is a compile error).

**`function` bodies require `return` on every path.** The last expression
of a block is **not** automatically the function result. (A `test` body may
also complete without `return`; see §13.1.) Write `return e`. `return`
is a **statement**: it may stand as a block item, including inside the
branches of a statement-position `if`. A `match` arm is a value region, so
`return` there is **E0841**, as it is in any value subexpression
(`n + (return 1)`, a `produce` block); write `return match … { … }` instead. `try` (§7.2) is legal only in a
`function` body that returns `Result` (or, after `await`, an `async` one);
in a lambda or a `test` block it is **E0840**.

```ts
export function abs(of: Int): Int {
  if (of < 0) { return 0 - of } else { return of }
}

export function sum(of: List<Int>, acc: Int): Int {
  match of {
    [] => return acc,
    [x, ...rest] => return sum(of: rest, acc: acc + x),  // self-tail via return
  }
}
```


---

## 5. Functions

### 5.1 Parameter lists are record types; labels are total

```ts
export function slice(of: String, from: Int, to: Int): String { ... }
//                   └─ denotes the record type { of: String, from: Int, to: Int } ─┘

string.slice(of: s, from: 2, to: 5)        // a call CONSTRUCTS that record — labels are fields
s |> string.slice(from: 2, to: 5)          // pipe fills the first-declared field, unwritten
string.slice(from: 2, of: s, to: 5)        // fields are order-free; formatter normalizes
```

> **A declaration's parameter list denotes an anonymous record type** (§3.2);
> the parentheses are its delimiter, and the body receives it **destructured** —
> the parameter list is an irrefutable record pattern, which is why each name
> is in scope. A call site constructs that record: **every written argument is
> labeled with its field name — positional arguments do not exist.** The only
> unlabeled flow is the piped value (`x |> f(…)`, `x |?> f(…)`), which fills
> the first-declared field and is not written at the argument list. Return
> types are the same kind of boundary and may be records too (§3.2).
> (Payload-form constructors, which declare no parameter name, and
> keyword-forms/operators are outside the rule by construction — §3.3, §2.6.)

```ts
http.get("/api/users")                       // ✗ E0711: unlabeled argument
http.get(url: "/api/users")                  // ✓
"/api/users" |> http.get                     // ✓ — the pipe is the other spelling
list.filter(of: users, where: (u) => if (u.membership == Active) { Some(u) } else { None })

let first  = config.threshold                // collection = variables named for their fields…
let second = counts |> list.length
addEvens(first, second)                      // ✓ …then PUNNING: a bare identifier in argument
addEvens(second, first)                      // ✓ position is always a pun (label = its name);
                                             //   identical meaning — positions do not exist
```

Rules and consequences:

- Labels are checked syntax: an unlabeled, missing, unknown, or duplicated label
  is a compile error (E0711/E0712/E0713) naming the declaration.
- **Punning**: a bare identifier argument passes the variable whose name is the
  field — unambiguous because no positional reading exists. Name your locals
  after the fields they will fill and collection ceremony vanishes; bridge
  mismatched names with rename-destructuring (`let { added: total } = …`).
- Written arguments (punned or labeled) may appear in any order — names are the
  identity. **Side effects still run in written order** (§4.2); the formatter
  normalizes to declaration order and warns when that would move an effectful
  argument.
- **Parameter names are API.** Renaming a parameter is a breaking change, exactly
  like renaming the function. The first-declared field is doubly load-bearing: a
  label in plain calls *and* the slot pipes fill — name it to read both ways
  (`of:`, `url:`, `path:`, `selector:` — §13).
- Fixed arity; no default parameters; no rest parameters; no currying; **no
  variadics** — a function that would be variadic elsewhere takes a named
  `List` parameter (§13). Partial application is a lambda:
  `(x) => f(of: x, scale: 2.0)`. Optionality is an `Option`-typed field,
  passed explicitly: `connect(to: host, retries: None)`.

### 5.2 Labels are the call protocol of every function

Every written call carries labels — calls of declared functions, and calls of
function **values** alike. A function type names its parameters:
`(of: String, from: Int, to: Int) => String`. The labels are part of how a
value is *called*, not of what it *is*: two function types that differ only in
their labels are the same type, and compiled code passes arguments by position
in declaration order on every target. Consequences:

- A lambda, a function-typed parameter, a function-typed record field
  (`handlers.cancel(task: t)`), and a declared function used as a value are all
  called with labels, which follow §5.1 exactly: punning, any written order
  (normalized to the type's declaration order), side effects in written order.

  ```ts
  function twice(step: (value: Int) => Int, start: Int): Int {
    return step(value: step(value: start))
  }
  let add = (left: Int, right: Int) => left + right
  add(right: 2, left: 40)                      // ✓ — labels are the protocol
  add(40, 2)                                   // ✗ E0711: unlabeled argument
  ```

- The labels used at a call are those of the callee's **static type**. A lambda
  passed where a function type is expected may name its own parameters
  differently; no label compatibility is checked between them
  (`list.map(over: xs, transform: (u) => u.name)` is called inside `list.map`
  as `transform(item: x)`).
- A declared function used as a value keeps its declared labels:
  `let cut = string.slice` is called `cut(of: s, from: 2, to: 5)`.
- An unlabeled function type such as `(Int) => Int` is still a type, but a value
  of that type cannot be called with arguments (E0711) until its type names the
  parameters. A `let` annotated with an unlabeled function type takes the
  labels of the lambda or declared function it binds
  (`let inc: (Int) => Int = (n: Int) => n + 1` is called `inc(n: 1)`).
- Payload-form constructors declare no parameter names, so a direct
  constructor call stays positional (`Some(x)`, §3.3). The same constructor as
  a value has an unlabeled type; wrap it (`(value: T) => Some(value)`) or bind
  it under a labeled annotation to call it.
- **Behavior is addressed** (the mental-execution law): a function is called
  bare only when it is defined in the current file (`slice(of: s, from: 2, to: 5)`
  inside its own module); everything else is module-qualified. Unqualified
  function imports do not exist. A module-qualified function name is itself a
  value: `list.sort(of: xs, by: string.compare)`. Functions cannot be compared
  with `==` (§10.1) and cross the FFI only as callbacks (§12.4).

### 5.3 Purity is not tracked

Any function may perform effects (log, fetch, DOM). What no function may do is
mutate Uno data. §9.

### 5.4 Tail calls — the guarantee

> A call in tail position to the **lexically same function** compiles to a loop.
> Guaranteed, on every target, at every optimization level.

```ts
function sum(of: List<Int>, acc: Int): Int {
  match of {
    []           => acc,
    [x, ...rest] => sum(of: rest, acc: acc + x),    // self-tail call: constant stack
  }
}
```

Mutual tail recursion is **not** eliminated (a documented limitation — restructure
into one function with an ADT state parameter). Non-tail recursion deeper than the
stack **stops the program** (§7.4). The stdlib's own list/dict functions are
stack-safe on arbitrarily large inputs.

---

## 6. The dot is data

Uno has no classes, no `this`, and **no methods — in any form**. The dot never
invokes behavior; it reads structure off a value. There is no resolution rule
because there is nothing to resolve: what a dot means is decided by the fixed
grammar and the receiver's structure, never by scope, imports, or any module.

### 6.1 Field access

`x.f` reads field `f`:

- of a record (§3.2): `point.x`, `e.message`;
- of a single-constructor shape type (§3.3): `user.name`;
- of an abstract-over-record type **inside** its home module (§3.4 equation).

That is the complete list. `x.f(args)` is field access followed by an ordinary
call of the field's *value* — legal exactly when the field is function-typed
(`handlers.cancel(task: t)`), labeled per §5.2, and unambiguous because the dot has
no second meaning. A dotted path's head is classifiable by scope alone (§4.1):
module name → qualified call (`list.map(…)`, `json.codec(…)`); anything else → a
value, and every subsequent `.name` is a field.

Multi-constructor ADTs, abstract types (outside), primitives, built-in generics,
functions, and type-parameter values have **no fields** — a dot on them is a
compile error naming the type and suggesting the addressed spelling:

```ts
users.filter(where: isActive)
// ✗ error[E0601]: List<User> has no fields — the dot reads data, it does not
//   call functions.  hint: users |> list.filter(where: isActive)
```

### 6.2 The known-receiver rule (fields only)

> Field access requires the receiver's type to be **determined at the dot**. A
> lambda parameter gets its type from the expected type of the lambda
> (bidirectional checking); if nothing supplies one, the program is rejected with
> a request for an annotation.

```ts
users |> list.filter(where: (u) => if (u.membership == Active) { Some(u) } else { None })
let getName = (u) => u.name                       // ✗ receiver type unknown — annotate:
let getName = (u: { name: String }) => u.name     // ✓
```

This is the language's only context-sensitive dot rule, and it is about *data
shape*, not behavior. Uno does not claim principal types for expressions
containing field access on undetermined receivers, `+` on undetermined operands
(§4.3), or empty literals. Everything else infers.

### 6.3 `?.` — lifted field access

> `x?.f` requires `x : Option<T>` and `f` a field of `T`. Under `Some`, reads
> the field; if the field's own type is `Option<U>`, the result **flattens** to
> `Option<U>`; otherwise `Option<R>`. A `?.` chain's tail short-circuits as a
> whole; `??` defaults an `Option` (right-associative, so
> `a ?? b ?? c` requires `b : Option<T>`, `c : T`).

```ts
emp?.manager?.name ?? "no manager"
// manager: Option<Employee> field → flatten → Option<Employee>; ?.name: Option<String>; ?? : String
```

`x?.f` where `x` is not an `Option` is a compile error ("did you mean `.`?").
For *behavior* on an Option, use the Option-pipe: `opt |?> timer.cancel` (§4.4).

### 6.4 The formatter law (mechanical)

> Pipelines wrap with leading `|>` / `|?>`, one stage per line; a leading `try`
> stays on the binding's first line. Field paths never wrap (they are short by
> construction). Labeled arguments are normalized to declaration order (§5.1).

```ts
let port = try loadConfig(source: source) |> result.map(transform: (c) => c.port)   // fits: one line

let names = users                                             // wrapped pipeline
  |> list.filter(where: isActive)
  |> list.map(transform: displayName)
  |> list.sort(by: byName)

let port = config.port                                        // fields, then behavior
  |?> net.validatePort
  |?> net.connect(timeout: ms(of: 500))
```

Reading rhythm: fields at the margins read data; pipelines are the visible spine
of behavior, every verb carrying its address, every written argument carrying its
name; `try` marks, at the start of a binding, exactly where failure exits.

---

## 7. Option and Result

### 7.1 Option

```ts
match document.query(selector: "#greeting") {
  Some(el) => element.setText(of: el, to: "Hello!"),
  None     => 0,
}

document.query(selector: "#greeting") |?> element.setText(to: "Hello!")   // same, when None is fine
```

No `!` assertion exists, and no function unwraps an `Option` by stopping the
program. Handle `None` with `match`, or turn it into an `Err` there.

### 7.2 Result and `try`

```uno
type Config = Config(port: Int)

type ConfigError = | BadConfig(message: String)

let config: Schema<Config> = schema.shape({
  port: schema.required(values: schema.int),
})
let configJson = json.codec(using: config)

function loadConfig(source: String): Result<Config, ConfigError> {
  let loaded = try codec.decode(input: source, using: configJson)
    |> result.mapErr(to: (e) => BadConfig(message: e.message))
  return Ok(loaded)
}
```

`try expr` requires `expr : Result<T, E>` (**E0840** otherwise — an `Option` or
an unawaited `AsyncResult` is not accepted); it evaluates to `T` on `Ok` and
otherwise returns `Err(e)` from the enclosing `function`, whose error type must
unify with `E` (convert with `result.mapErr` first). In `async` functions the
exit early-completes the `AsyncResult` with `Err(e)` (§8.1). Because `try` is
looser than pipes (§4.3), it takes the whole pipeline on its right.

**`try` is legal only directly in a `function` body** — never inside a lambda
and never in a `test` block (**E0840**). Inside lambdas, keep the `Result` and
decide afterwards, where a `match` names the failure semantics you actually
mean:

```uno
export function loadAll(sources: List<String>): List<Result<Config, ConfigError>> {
  return sources |> list.map(transform: (source: String) => loadConfig(source: source))
}
```

**The idiom (formatter-warned): `try` starts a binding.** One fallible step per
line, `try` first, next step starts with a name:

```uno
export function port(source: String): Result<Int, ConfigError> {
  let loaded = try loadConfig(source: source)
  return Ok(loaded.port)
}
```

(The examples in this section check together with `uno:codec`, `uno:json`,
`uno:list`, `uno:result`, `uno:schema` and `type Schema` imported.)

`try` never converts error types implicitly; the visible `result.mapErr(to: …)`
stages are a deliberate, documented cost (no type classes ⇒ no `From`).

### 7.3 There is no `catch` or `throw`.

### 7.4 There is no `panic`.

No expression aborts the program, and there is no `assert`. `panic` is not a
keyword or a prelude name: `panic("…")` is an unbound value (**E0300**) unless
the program declares its own `panic`.

- A function that can fail returns `Result` with an error type that names the
  failure. This includes stdlib functions given arguments they cannot accept.
- A branch that cannot be reached still needs a value. Prefer a shape that has no
  such branch, such as matching a list instead of indexing it. Otherwise return a
  value that is safe to continue with, or an `Err`.
- A host program that must stop reports the error in `main` and returns a
  nonzero `Int`, or calls `posix:process` `exit` or `abort`, whose return type is
  `Never`.

The runtime itself stops a program that cannot continue: managed memory or its
budget is exhausted, the stack is exhausted, or an extern broke its contract
(§12.3). It prints `uno panic: <reason>` on standard error and aborts on `posix`;
on `web` it throws an `Error`. A program cannot start or catch such a stop.

---

## 8. Async: AsyncResult

### 8.1 The type

`AsyncResult<T, E>` is a typed future that completes `Ok(T)` or `Err(E)` — never an
untyped rejection. `async function f(...): AsyncResult<T, E>` bodies produce
`Result<T, E>` values (`Ok(...)`/`Err(...)`), and calling `f` starts the task.
Inside an `async` function, `try` (after `await`) early-completes the task with `Err(e)`.
`Result` and `AsyncResult` never convert implicitly: returning an `AsyncResult` from a
`Result` function is a type error, and `try` on an unawaited task is **E0840**.

### 8.2 `await`

> `await t` requires `t : AsyncResult<T, E>` (**E0401** for a plain `Result`) and
> evaluates to **`Result<T, E>`**. Legal only inside `async` functions (**E0840**).

Making `await` yield the `Result` (rather than magically unwrapping) is what makes
the next section a table consequence.

### 8.3 `await`, pipes, and `try` — corollaries, not rules

Prefix `await` binds its postfix operand (level 2); pipes chain looser (level
10); `try` takes everything (level 11). So:

```ts
let resp = try await http.get(url: "/api/users")
//         ≡ try (await http.get(url: "/api/users")) — Result in, payload out

let resp = try await http.get(url: "/api/users") |> result.mapErr(to: tag)
//         await first, then the Result flows through the pipeline, then try exits

let t2   = http.get(url: "/api/users") |> task.mapErr(to: tag)   // transform the PENDING task
```

The old task-vs-result `mapErr` trap is **unwritable**: every `mapErr` carries
its address, so there is no spelling that silently picks the other one.

### 8.4 Combinators and cancellation

`task.all : (of: List<AsyncResult<T, E>>) => AsyncResult<List<T>, E>` — first `Err` wins;
cancellation is **requested** for the rest, and each observes it at its next
`await` point; a task with no remaining `await` points runs to completion and its
result is discarded. `task.race`, `task.map`, `task.mapErr` likewise. Cancellation
is cooperative: `task.controller()` returns `{ task: ..., cancel: ... }`; a
cancelled task completes `Err` with the cancellation error at its next `await`.
There are no finalizers in this draft; hold resources in scopes that observe the
`Result`.

**Heterogeneous parallelism needs no combinator** — tasks are hot (§8.1), so
bind, then await:

```ts
let userT  = fetchUser(id)          // starts now
let quotaT = fetchQuota(plan)       // starts now — both in flight
let user   = try await userT
let quota  = try await quotaT      // wall time: the max, not the sum
createReport(user, quota, format: Pdf)
```

Variables collect pending values the same way they collect values (§5.1's
punning completes the idiom). The visible trade: an early `Err` exit leaves the
other task running to completion, its result discarded — automatic
cancel-on-first-failure exists only in the homogeneous `task.all(of: […])`, or
explicitly via `task.controller()`.

### 8.5 Entry point

An executable module exports `main`, of type `() => T`, `() => Result<T, E>`,
or `() => AsyncResult<T, E>` for any success payload `T` (R-NO-DONE: no ambient unit).
The runtime runs it; an `Err` is printed via `inspect` (§10.3) and the process
exits with status 1. Non-`Err` success values (including bare `T` and `Ok(T)`)
exit cleanly.

---

## 9. Effects and mutation

### 9.1 Effects are unrestricted; mutation is deleted

Uno does not track effects. Any function may log, fetch, or touch the DOM. No
function can mutate Uno data — there is no assignment form, no mutable field,
no mutable capture.

### 9.2 No mutable Uno values

There is **no** `Cell`, no assignment, and no mutable capture. Platform APIs may
hold mutable state behind abstract handles (`Conn`, `Timer`, file streams); that
state is not a Uno value and is not readable except through the handle's API.

---


---

## 10. Equality

### 10.1 `==` / `!=`

Structural, same-type-only (comparing different types is a compile error — and an
abstract type is a different type from its underlying, outside its home module).
**Comparability is a recursive built-in constraint**: a type is comparable iff
every component type is (an abstract type inherits
its underlying type's comparability — the *equation* is hidden, the *capability*
is not, so `UserId == UserId` works everywhere). `==` at a type containing a
function or `AsyncResult` anywhere in its structure is a compile error, and the
message names the offending field path. Normative cases:

| Type | `==` means |
|---|---|
| `Int`, `UInt`, `Bool`, `String` | value equality |
| `Float` | IEEE: `NaN == NaN` is **false**; `-0.0 == 0.0` is **true** |
| records, ADTs, `Option`, `Result`, `List`, `Dict`, `Set` | recursive structural equality of contents (components must be comparable) |
| abstract types | the underlying type's equality (same values, same answer) |
| functions, `AsyncResult` | **compile error** — not comparable |

So `handlers == handlers` (a record with a function-valued field, §3.2) is rejected
at compile time with the field path. Generic code that needs equality takes a
comparison function parameter, or use structural `list.find(of: xs, item: x)`.

### 10.2 Dict and Set keys

`Dict<K, V>` and `Set<T>` require the key/element type ∈ {`Int`, `UInt`, `String`,
`Bool`, `U8`, `U16`, `U32`, `I8`, `I16`, `I32`} (built-in constraint). Every other
key type is **E0811** wherever the type is written or instantiated: `Float`
(NaN would poison lookup), `Bytes`, ADTs and shapes, records, and function
types. Key by a scalar identity instead. A generic key parameter must already
be a Dict/Set key in the enclosing function's signature.

### 10.3 Debug representation

`inspect(x)` (a keyword expression-form — callable everywhere with no
import, returns `String`) renders any value for humans; functions render as
`<function>`; abstract types render as their underlying value
(erasure means the runtime cannot know the name — a debugging trade of §3.4's
zero-cost guarantee). It is for logs, tests, and the `main` error printer — not a
serialization format. This settles "printing without type classes": one
compiler-derived form, not user-extensible.

---

## 11. Modules

### 11.1 Files, imports, exports, prelude

One file = one module. Imports are qualified, and types are always imported
*marked*:

```ts
import "uno:list"                            // binds `list` for qualified calls
import "uno:option" as opt                   // alias binding
import "web:crypto"                         // web platform package
import "posix:io"                          // POSIX platform package
import "pkg:formats/xml"                    // first-party package
import "file:./http.uno"                              // user module — path form required
import { type Account, Circle, Rect } from "file:./geo/shapes.uno"
//        └ types marked `type` ┘  └ constructors, plain ┘   — never functions
```

**Import schemes (required):** every import string uses a scheme.

- `uno:<name>` — **portable** language packages only (`uno:list` → `std/list`
  signature table and runtime). A nested name groups related modules
  (`uno:url/percent` → `lib/std/uno/url/percent.uno`); host packages are never
  nested here (`uno:web/http` is illegal).
- `web:<name>` — browser platform packages (`web:crypto` → `lib/std/web/crypto.uno`)
- `posix:<name>` — POSIX platform packages (`posix:io` → `lib/std/posix/io.uno`)
- `pkg:<name>` — official first-party packages, distributed beside the standard
  library (`pkg:formats/xml` → `packages/formats/xml.uno`). A package is available
  to a target when everything it imports is.
- `file:<path>` — user modules; path must be relative (`file:./http.uno`) or absolute,
  and must include the `.uno` extension (no implicit suffix)
  (`file:/…`)

The name in a `uno:`, `web:`, `posix:` or `pkg:` import is canonical: lowercase
segments of letters, digits, `_` and inner `.`, separated by single `/`s. Any
other spelling of the module, such as `pkg:./formats/xml`, `uno:url//percent` or
`uno:list.uno`, is E0502.

Bare forms (`std/list`, `./http`, `http`, `web/crypto`) are illegal (E0502). The
binder for a plain import is the last path segment (`uno:list` → `list`,
`file:./http.uno` → `http`).

**Private standard-library modules:** a module under an `internal/` directory of
`uno:`, `posix:` or `web:` is an implementation detail. Only standard-library
modules may import it; from any other module, packages included, the import is
**E0318**, whether written with its scheme or as a `file:` path.

**The prelude is closed and memorizable**: the constructors `Some`, `None`, `Ok`,
`Err`, and the names of the built-in types (§3.1, §3.5) are ambient in every module.
Nothing else is, and nothing will be added — if a name is ambient, it is one of
those.

Functions are called qualified (`list.map(...)`) or bare when defined in the
current module (§5.2); **unqualified function imports do not exist** — that is
the mental-execution law's import rule: behavior on the page either carries its
address or is defined on the page. `export` marks functions, types, and
module-level `let` bindings; everything else is private. There are no default
exports. No binder may reuse an imported module's name (§4.1).

### 11.2 Home-module recap

The module lexically containing a `type` declaration is that type's home module
forever (§3.3, §3.4). Its sole semantic significance is the abstraction equation
scope of §3.4 (and, socially, the §13 lifecycle convention). Companion-module
columns in §3.1/§3.5 are documentation of where stdlib functions live — nothing
more.

### 11.3 No cycles

The module graph — whose edges are exactly the written imports, nothing implicit —
must be acyclic. The cycle error prints the chain.

---

## 12. FFI

> **The trust model in one sentence: the developer decides.** An `extern`
> declaration is its author's assertion, trusted as written; the stdlib ships
> platform bindings; schemas and codecs validate structured wire data. There
> is **no `Dynamic` type** — opacity is abstract
> types (§3.4). The language never imposes a trust policy; it makes every
> trust point visible.

### 12.1 Schemas and codecs — validating wire data

```ts
import "uno:codec"
import "uno:json"
import "uno:schema"
import { type Codec } from "uno:codec"
import { type Schema } from "uno:schema"

type User = User(id: Int, name: String, email: Option<String>)

let user: Schema<User> = schema.shape({
  id: schema.required(values: schema.int),
  name: schema.required(values: schema.string),
  email: schema.optional(values: schema.string),
})

let userJson: Codec<String, User> = json.codec(using: user)

function readUser(
  source: String,
): Result<User, DecodeError> {
  return codec.decode(input: source, using: userJson)
}
```

`Schema<T>` is a bidirectional, composable description of valid structural
data. Its primitive schemas are `schema.int`, `float`, `string`, and `bool`;
`schema.flag(whenTrue: Verified, whenFalse: Unverified)` maps JSON `true` and
`false` to two domain values, since a field cannot store a `Bool` (R-NO-PROP).
It compares with `==`, and returns an error if the two values are equal;
`schema.list`, `dict`, `shape`, `nullable`, and `transform` compose them.
`schema.transform` is the door into an invariant-preserving abstract or domain
type: decoding may return `DecodeError`, while encoding back to the structural
carrier is total.

Object-member presence is not a schema. `schema.required(values:)` and
`schema.optional(values:)` return `Field<T>` values usable only in
`schema.shape`. `optional` means an omitted member and maps it to `None`;
present JSON `null` remains invalid unless the member's value schema is
`schema.nullable(values:)`. `nullable` returns `Schema<Option<T>>`, so explicit
null is representable at the root, in lists, dictionaries, and object members.

`Codec<Wire, Value>` is the executable, first-class bidirectional mapping.
Format modules construct codecs; `uno:codec` alone executes them:
`codec.decode(input:, using:)` returns `Result<Value, DecodeError>` and
`codec.encode(value:, using:)` returns `Result<Wire, EncodeError>`.
`json.codec(using:)` interprets a `Schema<T>` as `Codec<String, T>`.
JSON text is first parsed into the closed, bounded `json_value.Value` ADT;
ordinary Uno schema closures then validate that tree into the domain value.
Encoding performs the inverse traversal before the bounded JSON writer runs.
Both schema directions reject nesting beyond 256 levels with a structured
`DecodeError` / `EncodeError`. Native builds keep only the bounded JSON token
parser and output builder below Uno; web builds replace that same narrow
boundary with `JSON.parse` / `JSON.stringify`.

### 12.2 `extern` — trusted declarations

```ts
extern "./dom-shim.js" {
  function querySelector(selector: String): Option<Element>   // platform type,
  function inputValue(node: InputElement): String             // declared as such
  function setText as shimSetText(node: Element, text: String): String  // `as` rename
}

extern "luxon" {
  function fromISO(s: String): String       // concrete (or abstract) type only
}

function rawParse(source: String): Result<Value, DecodeError> {
  return nativeParse(source: source)         // ordinary Uno/POSIX fallback
}

extern "./json-value-shim.mjs" for web implements {
  parse as rawParse                          // foreign export as Uno fallback
}
```

An `extern` declaration may claim **any Uno type** (concrete or abstract), and
it is **trusted as written**: the binding author's assertion that foreign code
honors Uno's runtime representations (§14). The language performs **no boundary
validation** — if you declare `querySelector` returns `Option<Element>`,
verifying that is on you (and on the shim: JS `null` is *not* a Uno `None`).
The `web/*` stdlib modules are such bindings: platform types, declared once,
vetted once. Opaque host handles are **abstract types** in their home module
(§3.4), not a language-level untyped value.

Every bodyless `extern` function declares complete parameter and return types;
missing annotations and empty type syntax are **E0011** in the extern grammar.
Incomplete constructed interfaces are **E0311** at checking. Explicit
`void`, declared generic types and an empty parameter list with a complete
return type satisfy this rule. Target `implements` blocks reference ordinary
Uno function bodies and retain those functions' inference rules.

The target-qualified form does not declare another function or repeat a type.
Each member names a foreign export and the existing, same-module Uno function
it implements. That Uno function is the single source of truth for its
signature, documentation, LSP information, and non-web body. A missing fallback,
an empty implementation block, or two web implementations for one fallback is
E0503. For a web build the fallback body is not emitted and the imported binding
takes its place; every other target ignores the block and compiles the fallback.
Selection is compile-time only: there is no runtime probing or silent fallback.
Failure to resolve the foreign module is therefore a web build error.

The trade, stated plainly: a wrong extern declaration or target implementation can corrupt the interior.
Mitigations are structural: the trust surface is the program's `extern` blocks;
the stdlib is the vetted base layer; schemas and codecs validate wire data. Tooling MAY
offer opt-in `uno dev --check-externs` — debugging aid, never a semantics.

Mechanics: ordinary extern functions describe a target ABI and are called
**positionally** — labels do not exist at the boundary (declare-and-wrap in a
labeled Uno function when a binding's call sites deserve better). `as`
renames the Uno-side binding (avoiding §3.4-style self-reference in wrapper
modules). An `extern` block binds to the **named exports** of the foreign
module — a package that ships its API as a default export is bound through a
one-line JS shim that re-exports it by name (the same place representation and
throw-catching shims live, §12.3); Uno itself never expresses a default
import.

Target implementations preserve the Uno fallback's labels for Uno callers;
only the selected shim export itself is positional at the foreign boundary.
The standard library uses this form to keep public codecs in Uno while using
engine primitives such as `JSON.parse` and controlled `JSON.stringify` inside
private web shims. Those host primitives are not public stdlib functions.

For POSIX, a direct declaration may instead expose a C header's raw primitives.
This form is private by default and makes conversions visible in Uno source:

```uno
extern "./buffer_host.h" for posix {
  type "int" as =FileDescriptor
  type "size_t" as HostSize(value: Int)
  type "ssize_t" as HostSignedSize(value: Int)
  type "void *" as BufferStorage
  constant "NULL" as nullStorage: BufferStorage
  variable "errno" as hostErrno: Int
  function "read" as hostRead(
    descriptor: *=FileDescriptor,
    destination: *BufferStorage,
    capacity: HostSize,
  ): HostSignedSize
}
```

One module may make an ABI identity available to sibling POSIX modules with
`export type "int" as =FileDescriptor` inside the direct extern block. An
explicit `import { type =FileDescriptor } ...` retains the defining module's
nominal identity, linearity, and original C spelling; it does not expose a
constructor or integer coercion.

An imported type without a carrier is opaque. An integral carrier declaration
`type "C" as T(value: Int)` provides exactly the explicit constructor `T(value:
Int)` and field `value: Int`; both are identity transport, and the generated C
translation unit statically proves that `C` is an integral one-word type.
`constant` imports a C constant expression. `variable` evaluates to a fresh read
of the named host variable at every source use.

`*` is an extern-only scoped borrow. It must appear on both the direct POSIX
extern parameter and its corresponding named-local call argument. It neither
dereferences an ordinary opaque value: `destination: *BufferStorage` above still
has exact C type `void *`, not `void **`. A linear scalar declaration may use
`descriptor: *=FileDescriptor`; its C parameter remains the declared scalar
type such as `int`, not `int *`. Addressable external storage instead spells its
borrowed parameter `output: *Timespec`; there `*` lends the address of the
storage object. The checker rejects `*` elsewhere, missing or extra markers,
and borrowing a temporary expression. Calls are synchronous, so the host may
use the value or address only for that call. Allocation, null handling, `errno`
snapshotting, retry, ownership, release, and public error construction are
ordinary Uno code rather than implicit extern behavior.

Caller-owned C memory is available only inside a direct POSIX extern block:

```uno
storage "struct timespec" as =Timespec {
  zeroed as makeTimespec(): =Timespec
  get "tv_sec" as seconds(of: *Timespec): Time
  set "tv_sec" as setSeconds(of: *Timespec, to: Time): void
  end as releaseTimespec(of: =Timespec): void
}
```

Storage is always private and linear. `zeroed` is its explicit construction;
`get` and `set` name the only permitted scalar/member/fixed-slot access; and
`end` explicitly consumes its backing allocation without invoking a C resource
destructor. Ordinary linear Uno types must represent any initialized/destroyed
C-resource states. There is no general pointer, offset, or dereference syntax.

`storage "T" array` is bounded dynamic storage of C elements. Its `zeroed`
constructor takes an explicit `capacity: Int`. Allocation and every `index`
operation check negative values, multiplication/address overflow, capacity, and
the configured heap limit. `set index` consumes a linear pointer element into
the array. `take index` is permitted only for such a linear element and reads
and clears its slot indivisibly. The compiler does not marshal a Uno list,
duplicate a string, read `errno`, free an element, or construct a `Result`.

A non-owning, null-terminated host array instead uses `view`:

```uno
view "char **" as EnvironmentView {
  get index as entry(of: EnvironmentView, index: Int): CStringPointer
}
```

Views are private, non-linear, and POSIX-extern-only. They permit indexed read
and no construction, mutation, take, or end. A returned element is non-owning;
Uno must stop at the host sentinel and explicitly duplicate any value it wants
to retain. Storage and view operations are not general Uno syntax and cannot
appear outside their enclosing direct POSIX extern declaration.

`*Bytes` passes only a synchronous `const void *` view of immutable byte
contents. Required byte counts remain separate explicit parameters; the extern
adapter never manufactures one.

Linearity follows ownership rather than C representation. Owned file, pipe,
and terminal descriptors are linear and are borrowed by non-consuming host
operations before being consumed by `close`. Borrowed process-global
descriptors such as stdout and stderr remain copyable. A PID may likewise be a
copyable identity stored inside a linear process capability: the identity is
not itself the authority to signal, detach, or reap the process.

### 12.3 Exceptions at the boundary

Every extern call is wrapped: **a synchronous throw from an extern function
stops the program** (§7.4), carrying the JS error's message — an undeclared throw is a bug *in the
binding*. (This is not a trust policy but a representation fact: Uno has no
exceptions, so an escaping throw has no type to arrive at.) Bindings that expect
throws catch on the JS side and return encoded results, or declare `AsyncResult`. A
rejected foreign Promise completes the `AsyncResult` with `Err` at the declared error
type (`web/http` uses `HttpError`, §13).

### 12.4 Functions across the boundary

Uno functions passed to extern code are wrapped so that JS calling conventions
hold (Uno code inside the callback cannot throw). Extern
functions passed into Uno arrive typed as declared — trusted per §12.2, like
every extern claim.

### 12.5 Calling Uno from JS

`uno build` emits ES modules plus `.d.ts`, containing **named exports only —
no emitted module ever has a default export**, so the no-default rule (§11.1)
holds on both sides of the boundary. Exported functions keep their shapes
and are called positionally from JS (labels are Uno-side syntax; the `.d.ts`
carries the parameter names as documentation): records become plain frozen
objects, `List` a frozen array, `Option<T>`/`Result` tagged objects (§14).
**Abstract types cross as their underlying representation, and the emitted
`.d.ts` brands them** (`type UserId = number & { __uno: "UserId" }`) so
TypeScript consumers inherit the nominal wall. JS `null`/`undefined` at the
boundary is the shim's job; schema optionality applies only to format codecs,
not arbitrary extern values.

---

## 13. Standard library

Data-first throughout — the subject comes first, so values flow through pipes,
and every written argument's name is call-site syntax (§5.1). Core modules:

```
std/bool  std/int  std/uint  std/float  std/string  std/bytes
std/list  std/dict  std/set  std/option  std/result  std/asyncresult
uno/schema  uno/codec  uno/json  uno/json_value  std/log  std/refine
std/u8  std/u16  std/u32  std/i32
```

Host I/O is **not** under `std/` / `uno:` (no `fs`, `timer`, or `web/*` in the
language table). Use `posix:*` or `web:*` platform packages, `pkg:*` first-party
packages, or user `extern`.

Conventions (normative):

- Every partial operation returns `Option` or `Result` (`list.first : Option`,
  `string.toInt : Option`, `dict.get : Option`).
- No stdlib function throws or stops the program on bad arguments; it returns
  `Result`, or its documentation says how it clamps them (§7.4).
- **Variadics are named `List` parameters**: a function that would be variadic
  elsewhere takes one — `task.all(of: […])`, `string.concat(parts: […])`,
  `dict.from(entries: […])`, `set.from(items: […])`. Arity families (`par2`/`par3`/…) are variadics in
  costume and fail review.
- **The two-position naming principle**: a function is read in two positions —
  the fully-labeled plain call `module.verb(of: subject, label: arg)` and the
  pipe `subject |> module.verb(label: arg)` — and each label is a joint in the
  sentence. Names and labels must read in both, **including the first
  parameter's label**, which appears in plain calls and vanishes in pipes.
  Exemplars, normative for stdlib style:
  `list.filter(of: xs, where: (T)->Option<T>)` · `list.map(of: xs, transform: f)` ·
  `list.sort(of: xs, by: cmp)` · `list.take(of: xs, count: 10)` ·
  `result.mapErr(of: r, to: f)` · `codec.decode(input: s, using: c)` ·
  `string.slice(of: s, from: 2, to: 5)` ·
  `string.replacing(of: s, target: "a", with: "b")` ·
  `string.split(of: s, separator: ",")` — a label like `f:` or `arg:` that names
  the parameter's *kind* instead of its *role* fails review. Generic subjects
  take `of:`; subjects with a sharper role take its name (`path:`, `message:`).
- **A module that declares an abstract type exports its lifecycle**: the
  constructors-of-sorts (`parse`, `of`), the projections (`toInt`), and **the
  schema** — outside modules cannot construct, so they cannot decode; an
  abstract type without an exported schema cannot cross a codec boundary, and that had
  better be intentional.
- **Dynamic JSON is separate from typed JSON.** `uno:json` has one job:
  `json.codec(using: Schema<T>) : Codec<String, T>`. When a program genuinely
  does not know the shape, `uno:json_value` exposes the finite grammar:

  ```ts
  type Value =
    | JsonNull
    | JsonBool(Bool)
    | JsonInt(Int)
    | JsonFloat(Float)
    | JsonString(String)
    | JsonArray(List<Value>)
    | JsonObject(Dict<String, Value>)
  ```

  `json_value.parse(source:)` and `json_value.stringify(value:)` are fallible
  and bounded. `Value` is ordinary data and is inspected with exhaustive
  pattern matching. It is not part of the typed schema path and should not be
  allocated merely as an intermediate representation.
- **Platform packages** (`posix:*` and `web:*`) are **not** listed here as
  language stdlib. They are Uno modules with `extern` (Option B wrappers) under
  `lib/`, resolved by scheme. See §12.2 for the extern trust model. The native
  HTTPS client (`posix:net/http_client`) speaks HTTP/1.1 in Uno over OpenSSL 3
  `libssl` loaded at run time with `dlopen`; it does not use `libcurl`.

### 13.1 Testing

`test` blocks are checked with their module and run by `uno test`. The
proof-first path for universal claims is §13.2.

```ts
test "sorting is stable" {
  let out = sample |> list.sortBy(key: byAge)
  // check: list.map(of: out, transform: (u) => u.name) == ["ana", "bo", "cy"]
}
```

A `test` block is checked like a function body returning any coherent success
payload `T` or `Result<T, E>`; `return` targets the block, and a body may
also complete without `return` (it then passes). `try` is
not available in a test (**E0840**); match on the `Result` or `return` it. There are no `async` test blocks. A test **fails on
an `Err` result**, printed via `inspect`, or when its process ends before the body
does; any other returned value (including
`false`) passes. State a check as a `return` of a `Result`, for example
`return x == y ? Ok(void) : Err(Mismatch(found: x))`; helpers that check several
things return `Result` too. Test blocks never reach build
output. A sample test does not establish a law for every typed input.

`uno test [--filter TEXT] [--native-profile release|fast] [--] <file.uno|dir>...`
checks each source's POSIX module graph as `uno check` does (so a source that
imports `web:*` is rejected; tests run only on the `posix` target), compiles one
harness per source, and runs each selected test in its own process, so a test
that ends its process fails only itself. A directory stands for the `*.uno` files below it that
declare a `test` block or do not parse (hidden entries and `node_modules` are
skipped). A test whose body completes without `return` passes; a test that
returns a linear value cannot be rendered and its source is rejected.
`--filter` keeps tests whose name contains the text; the default profile is
`release`. Each test prints `PASS <file>: <name>` or `FAIL <file>: <name>`
followed by the returned `Err`, or how the process ended, and the test's own output; the
run ends with `N passed, M failed`. The exit status is 0 only when every
selected test passed, 1 when a test failed, a source was rejected by the
checker, or no test ran, and 2 for argument errors or tool and I/O failures.

### 13.2 Source-function laws and proofs

`law` states one Boolean equality claim for every typed argument; `proof`
names that law and supplies erased evidence without restating the claim.
These are proof-only declarations, not ordinary functions returning `Bool`.
An exported law can be proved in another file via a qualified imported name.
Source files containing law declarations use the `*.laws.uno` suffix, and
files containing proof declarations use `*.proofs.uno`.

```uno
// switch.laws.uno
export law toggleTwice(value: Switch):
  toggle(value: toggle(value: value)) == value
```

```uno
// switch.proofs.uno
import "file:./switch.laws.uno" as laws

proof laws.toggleTwice(value: Switch) {
  match value {
    On => by definition,
    Off => by definition,
  }
}
```

The first proof fragment checks `by definition`, exhaustive constructor
`match`, structurally decreasing self-calls, named law use, and stepwise `calc`
with `by congruence(using: lawCall(...))`. Every adjacent calculation step
requires evidence. Pattern binders may not shadow in-scope proof values; two
independent values must never share one symbolic identity. Open goals,
unsupported constructs, and exhausted verification resources fail closed.

The current fragment admits inspectable ADTs, `Option<T>` and `List<T>` over
eligible concrete `T`, and direct pure source calls with stack-safe structural
self-recursion. It admits the exact specified `rt:uno/list` prepend/append
sequence primitives while rejecting other `extern` calls, effects, async,
module-level values, unsupported arithmetic/dictionaries, and
unresolved or non-tail recursion. It rejects `Float` anywhere within a
compared value. A target-specific `implements` or whole-module `.web.mjs`
override cannot be proved from its Uno fallback source. Runtime `==` keeps
its ordinary `Bool` meaning; the verifier checks that the equality holds
universally only for
eligible comparable types. See [the proof guide](docs/proofs.md) for the exact
command and supported workflow.

A proved law describes an eligible source-function call **conditional on
successful module initialization**. It does not prove startup, target code
generation, runtime shims, or external systems.

---

## 14. Compilation model

> **The representation principle: a value carries exactly the information the
> program can branch on.** Tags exist to discriminate constructors; where there
> is nothing to discriminate, there is nothing at runtime.

- **Output**: readable ES modules, one per Uno module, plus `.d.ts`. Labeled
  calls emit as plain positional calls (`result.mapErr(x, f)`); pipes and
  templates emit as the calls they desugar to; the sugar has no runtime.
- **Representations**:
  - records → frozen objects;
  - **abstract types → the underlying type's representation, period** (a `UserId`
    *is* a number; construction, projection, and equality are identity/primitive
    operations — §3.4's zero-cost guarantee);
  - multi-constructor ADTs → frozen objects: nullary `{ tag: "None" }`; payload
    `{ tag: "Some", value: 7 }`; shape `{ tag: "Circle", radius: 2.0 }`;
  - **single-constructor shape types → tag-free frozen objects**, representationally
    identical to records (nothing to discriminate);
  - `List` → frozen arrays; `Int`/`UInt`/`Float` → numbers; `String` → strings;
    `Bytes` → `Uint8Array`; nullary ADT tokens (e.g. `Written`) → `{ tag }`;
    There is **no** Uno `Nil` → `undefined` mapping;
    JS `undefined` appears only at raw FFI boundaries. `void` → `null`.
- **Self-tail calls** → `while` loops (§5.4). **`try`** → early return. **`match`** →
  chained conditionals on `tag` (multi-constructor ADTs) or on length/value (list
  and literal patterns), with destructuring.
- Source maps always.

---

## 15. Tooling

The self-hosted binary provides `check`, `fmt`, `build`, `run`, `test` (§13.1),
`lsp`, and `prove`. The proof command requires `--entry`, `--target posix|web`,
`--laws`, and `--proofs` with no implicit root or target. `uno doc` and the
package manager (`uno add` — packages under the `@uno/` convention with a
`uno.json` manifest) remain future tooling, not current commands.

Error-message budget (normative examples):

```
error[E0601]: List<User> has no fields
   users.filter(where: isActive)
         ^^^^^^ the dot reads data; behavior carries its address
   help: users |> list.filter(where: isActive)

error[E0311]: cannot type `.name` — the type of `u` is not known here
   let getName = (u) => u.name
                        ^^ annotate the parameter: (u: { name: String, … }) => …
                           or let a call site determine it before this line

error[E0631]: a single-constructor type with an unnamed payload needs a field name
   type UserId = UserId(Int)
                 ^^^^^^^^^^^
   help: name the constructor payload field, e.g. type UserId = UserId(private value: Int) (§3.4)

error[E0632]: anonymous records cannot be used as types
   function f(p: { x: Int }): Int { return p.x }
                 ^^^^^^^^^^
   help: use a record value, or declare type Point = Point(x: Int) for signatures

error[E0632]: anonymous record cannot appear in the module's public API
   export let sessions = { user: name, started: now }
   help: keep the binding private, or declare a named type for the public surface

error[E0711]: unlabeled argument in call to `http.get`
   http.get("/api/users")
            ^^^^^^^^^^^^ declared as get(url: String)
   help: http.get(url: "/api/users")   ·   "/api/users" |> http.get

error[E0641]: `|?>` requires an Option on its left
   users |?> list.first
   ^^^^^ users : List<User>
   help: for a plain pipe, use |> ; |?> runs its stage only under Some
```

Hints are offered only when the suggested edit compiles (scope- and type-checked).

---

## 16. Deletions

From JavaScript/TypeScript: `null`/`undefined` (→ Option) · exceptions
(→ Result) · classes/`this`/prototypes (→ records + modules + pipes) · **method
syntax on values** (→ the mental-execution law: the dot reads data; behavior
carries its address — `x |> module.verb(…)`) · mutation & reassignment ·
implicit coercion & `===` (nothing left to distinguish) · `any`/casts/`!`
(soundness is the product) · type-level metaprogramming · `for`/`while` loops (a
loop that can't mutate is a worse `fold`; §5.4 makes loop-shaped — self-tail —
recursion safe, and §3.5's bulk constructors cover the rest) ·
getters/setters/Proxy/reflection · default exports · circular imports ·
decorators/macros · `switch` (→ match) · block comments · **positional
arguments, period** (→ labels are total; the piped subject is the only unlabeled
flow, and it is unwritten) · **type aliases** (→ a name is a claim of identity;
anonymous types are the only transparency; the one unserved alias job — casually
abbreviating a long function type — is the recorded revisit trigger, and the
answer would be a callable abstraction, not aliases).

From the ML/Rust tradition: type classes (pass functions; built-in closed-set
constraints for operators, `==`, Dict/Set keys, the default template tag) ·
currying · custom operators · effect tracking · tuples (→ records) · implicit
error conversion in `try` (`From`) — visible `result.mapErr(to: …)` stages are the price ·
label-carrying function types (Swift tried; labels live on declarations only,
§5.2) · **transparent newtypes and `Deref`-style method inheritance** (→ §3.4:
abstraction is the only nominal-over-existing mechanism, and the wall has no
holes). (Or-patterns returned in a later draft — see §4.5 / R-OR-PATTERN.)

From earlier drafts of this language: "fields shadow methods" (0.3) and the
definition-site collision ban E0621 (0.3–0.5) · `?.`-as-map (→ §6.3 flattening) ·
`#(…)` tuples · "full HM with principal types everywhere" (→ §6.2's honest
story) · postfix `?` in every form (tight 0.2, pipe-tight 0.3–0.5, pipeline-wide
later) — prefix `try` now takes the whole pipeline, and the `{ … }?` group and
rebind-to-propagate idiom retire with it · record-wrapped constructor payloads (→ §3.3 shape-form constructors) ·
config-record parameter advice (→ labels) · wrapper-form constructors
(`type X = X(Int)`, → §3.4 abstract types, E0631) · the `opaque` keyword (→
opacity is what `type` means) · the `alias` keyword (→ deleted with aliases) ·
runtime tags on undiscriminated types (→ §14) · **the runtime-validated extern
boundary** (0.5–0.6) — the language imposed one trust policy; 0.7 hands the
trust surface to the developer: declarations are trusted as written, the
stdlib is the vetted base layer, decoders are the paranoia dial (§12) · **the
positional subject**
(0.4–0.5) — the exemption existed to serve dot-calls; with dots gone it retreats
into the pipe, and plain calls are fully labeled · **dot-invoked behavior in
every grain** — home-module methods (0.3–0.5), lexical dot-application,
module-tier dot, and built-in member tables were each specified, reviewed, and
rejected against the mental-execution law: resolution-by-type is hidden OO,
resolution-by-scope is a reference check, and a member table is a second stdlib
in the reader's head. The dot reads data. Behavior is addressed. · **resting
anonymous records** (0.2–0.8) — records are **values only** (§3.2 R0): literals
and inference, never written types; private module-level values may rest; public
API and storage require named types (E0632).

---

## 17. A complete program

This is `tests/fixtures/spec17.uno`, which `uno check` accepts.

```uno
import "uno:list"
import { Keep, Drop } from "uno:core"
import "uno:log"
import "uno:string"
import "uno:json"
import "uno:codec"
import "uno:schema"
import { type Schema } from "uno:schema"
import "uno:result"

type Membership =
  | Active
  | Inactive

type Row = Row(name: String, active: Membership)

type DemoError =
  | JsonFailed(message: String)
  | DecodeFailed(message: String)

let row: Schema<Row> = schema.shape({
  name: schema.required(values: schema.string),
  active: schema.required(values: schema.flag(whenTrue: Active, whenFalse: Inactive)),
})
let usersJson = json.codec(using: schema.list(of: row))

function activeNames(of: List<Row>): List<String> {
  return of
    |> list.filter(where: (u) => u.active == Active ? Keep : Drop)
    |> list.map(transform: (u) => u.name)
    |> list.sort(by: string.compare)
}

export function main(): Result<Int, DemoError> {
  let users = try codec.decode(
    input: "[{\"name\":\"ana\",\"active\":true},{\"name\":\"bo\",\"active\":false}]",
    using: usersJson,
  )
    |> result.mapErr(to: (e) => JsonFailed(message: "json: " + e.message))
  let names = activeNames(of: users)

  return match names {
    [] => {
      log.info(message: "nobody's here")
      produce Ok(0)
    },
    [only] => {
      log.info(message: `just ${only}`)
      produce Ok(0)
    },
    many => {
      let n = match list.length(of: many) {
        Ok(v) => v,
        Err(_) => {
          produce 0
        },
      }
      log.info(message: `${n} users online`)

      produce Ok(0)
    },
  }
}

test "inactive users are excluded" {
  let out = [Row(name: "ana", active: Active), Row(name: "bo", active: Inactive)]
    |> list.filter(where: (u) => u.active == Active ? Keep : Drop)
    |> list.map(transform: (u) => u.name)
  return out == ["ana"] ? Ok(void) : Err(DecodeFailed(message: "assertion failed"))
}
```

Line-by-line legality: every qualified call's module is imported, and nothing
else can be called (§11.1); `Ok` is prelude, and `Ok(0)` is a payload-form
constructor — bare by construction, since its declaration names no parameter
(§3.3); **every written argument is labeled** (§5.1 — `input:`, `using:`,
`to:`, `message:`, `values:`, `where:`, `transform:`, `by:`, `of:`), and piped
subjects are unwritten; `try` takes the whole pipeline on its right and
starts its binding (§4.3, §7.2); the error type is the domain ADT `DemoError`,
never a scalar; every dot in the program reads a field —
`u.active` and `u.name` on the shape type `Row`, `e.message` on
`DecodeError` (§6.1, §13, §12.1); the template holes `only`
(String) and `n` (Int) are accepted by the default tag via home
`toString` (R-TEMPLATE-TOSTRING / §2.3); **the wire rows rest in a `List`, so the flow/rest
rule forces their name** — `Row` — and `schema.shape` targets it (§3.2 R2,
§12.1); the test fixture is a `List<Row>` for the same reason; lambdas are
typed by the signatures of the functions receiving them (§6.2); `main` matches
§8.5; the test block returns a `Result`; equality checks use
comparable types (§13.1, §10.1).
