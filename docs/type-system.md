# Uno type system — carriers, brands, and JSON

*Normative companion to `uno-spec.md` (draft 0.11). This document defines the
scalar / binary / JSON layering for Uno's JS-native, erasable representation
with strict surface types. Where this document and the language reference
overlap, they must agree; this file owns the carrier/brand rationale and the
JSON layering.*

**Shipping invariants (aligned with the compiler):**
- **No `Nil` / unit type.** Empty payloads are not a builtin escape hatch.
- **No `Cell`.** Uno data and bindings are immutable; platform handles hold OS state.
- **One type `Bool`.** Values `true` and `false` both have type `Bool`. There
  are **no** singleton types `True` / `False`, and **no** equation
  `Bool = True | False`.
- **No anonymous unions.** There is no type former `A | B` (TypeScript-style).
  Multi-way choice is **declared ADTs** only (nominal, tagged, matched).
- **Language carriers:** `Bool`, `Int`, `UInt`, `Float`, `String`, `Never`,
  `Bytes`. Fixed widths (`U8`…`I32`) are abstract types in std.
- **Empty success:** `void` when a function has nothing to report; a domain
  nullary ADT token (`Written`, `ReactorClosed`, …) when a named proof is
  needed — **no** ambient `Done`/`std/done` (R-NO-DONE).
- **Only `void` and `Never` may be dropped** (R-NO-DISCARD, **E0423**). `let _ = e`
  is not an exception.
  `main` returns any `T` | `Result<T, E>` | `AsyncResult<T, E>`.
- **A value `if` requires `else`.** Only an `if` used as a statement may omit it.
- **Nominal walls are private-field shapes today.** `type Name = Carrier`
  equations are rejected with **E0633** (§9); write
  `type Port = Port(private value: Int)` instead.
- **Dict/Set keys** are `Int`, `UInt`, `String`, `Bool`, or `U8`…`I32`; any
  other key type is **E0811** (§10).

## 1. Goals

1. **Readable, fast JavaScript** — everyday values are `boolean`, `number`,
   `string`, and (for bulk binary) `Uint8Array`. (`undefined` appears only as
   an FFI/JS detail, not as a Uno value type.)
2. **Strict Uno types** — no silent int/float mixing; domain values are
   unforgeable outside their home module; **no silently dropped value** (E0423).
3. **Fine-grained data when needed** — fixed-width integers and `Bytes` for
   packing, wire formats, and bit ops.
4. **Userland depth** — refinements (`Port`, `Percentage`, `UserId`,
   `Deleted`) are ordinary abstract types, not language extensions.
5. **Functional pressure** — APIs name outcomes. Absence is `Option`;
   failure is `Result`; empty success is `void`, or a **domain nullary ADT**
   token (`Written`, …) when named, and not a Bool brand
   (R-NO-PROP / R-NO-DONE).
6. **Sums are declared, not structural** — multi-way data is an ADT you name
   and `match`; not an untagged `Int | String`.

Types enforce safety. Many checks and all brands **erase** in the emitted JS.

## 2. Layers

```text
Domain brands & proofs (userland / optional std)
  Port, Percentage, UserId, Deleted, Written, …
        │  abstract type = carrier + parse / project / decoder
        │  empty proof    = abstract type over Bool (construct only true)
        ▼
Carriers (language + std)
  Bool  String
  Int   UInt   Float
  U8    U16    U32   I32    (I8 / I16 optional)
  Bytes
        │  erase
        ▼
JavaScript
  boolean | number | string | Uint8Array
  (+ undefined only at raw JS boundaries, never as Uno Nil)
```

Only a **small carrier set** is privileged. Meaning lives in **abstract types**
and **ADTs**.

## 3. Representation (normative)

| Uno | JS |
|-----|-----|
| `Bool` | `boolean` |
| `Int`, `UInt`, `Float`, fixed widths, numeric brands | `number` |
| `String`, string brands | `string` |
| `Bytes` | `Uint8Array` |
| Brands over `Bool` that only expose `true` (e.g. `Deleted`) | `true` (erased) |
| Multi-constructor ADTs | frozen `{ tag, … }` objects |
| Single-constructor shapes / records | frozen plain objects (no tag) |
| `List<T>` | frozen array |
| `None` | `{ tag: "None" }` |
| `Some(v)` | `{ tag: "Some", value: v }` |
| `Ok(v)` / `Err(e)` | tagged objects likewise |

**Erasure guarantee:** an abstract type has zero runtime existence. `Port` *is*
its underlying carrier in the output. Naming costs nothing.

**Internal numeric carrier:** all numeric Uno types share one JS `number`
(IEEE-754 binary64). There is no separate heap int or float object.

`Number` as a public everyday type is **not** part of the app surface. It may
exist only inside std/FFI shims if needed. Application code uses `Int`,
`UInt`, and `Float`.

## 4. Language primitives

### 4.1 `Bool` — one type

```text
Bool                 // values: true, false
true  : Bool
false : Bool
```

| Type | Inhabitants | JS |
|------|-------------|-----|
| `Bool` | `true`, `false` | `boolean` |

Normative rules:

1. **`Bool` is a single primitive type.** There are no types named `True` or
   `False`.
2. **Literals:** `true` and `false` both have type `Bool`.
3. **Discrimination:** `if` / `match` on a `Bool` select a branch by **value**.
   They do **not** introduce singleton types in the arms.
4. **No third boolean.** No `Nil`-as-bool, no nullish bool.
5. **`true` / `false` are not type names** and not constructors of a user-visible
   sum type `True | False`.

```ts
function label(count: Int): String {
  let empty = count == 0
  return empty ? "none" : "some"
}
```

Logical operators `!` / `&&` / `||` are language primitives. A function must not
return `Bool`, and no parameter, stored field, record-literal field or exported
value may contain one (R-NO-PROP / E0410). Compute the condition where it is used,
and pass a named outcome:

```ts
type Visibility =
  | Shown
  | Hidden

function panel(title: String, visibility: Visibility): Node { … }
```

### 4.2 Other primitives

| Type | Role |
|------|------|
| `String` | Text. Default length/ops count Unicode **code points**; expose UTF-16 length for FFI when required. |
| `Never` | No value (`return`, the propagating arm of `try`, a call that never returns such as `process.exit`). Not a runtime scalar. **Uninhabited**, not unit. Nameable only as the return annotation of a diverging function or extern function (E0311 elsewhere). |

| `void` | Nothing to report. Its only value is written `void`. With `Never`, the only type a statement may drop (E0423). |

**There is no `Nil`, `Unit`, or `()`.**

No `null` scalar. Absence of a `T` is **`Option<T>`** (`None` | `Some(T)`).
JSON `null` is handled only in the JSON layer (§10).

### 4.3 `void` says there is nothing to report

A function returns `void` when its caller has nothing to decide: `log.info`,
`io.print`, releasing memory. An operation that can fail, or whose outcome a
caller could act on, returns that outcome, and R-NO-DISCARD makes the caller
handle it.

| Need | Use |
|------|-----|
| Optional value of type `T` | `Option<T>` |
| Success with payload `T`, or error `E` | `Result<T, E>` |
| Success with **no** payload, or error `E` | `Result<void, E>`, or `Result<Proof, E>` where `Proof` is a **nullary ADT** token |
| Side-effecting operation | `void` if it has no outcome to report; otherwise a named token, an updated value, `Result`, or `Option` |
| `main` / process entry | e.g. `Result<T, E>` or `AsyncResult<T, E>` for any payload `T` — not `Nil`/`Done` |
| Unreachable / diverging | `Never` |

**Empty success is `void`, a nullary ADT or an opaque non-Bool brand, not abstract Bool.**
Functions must not return pure `Bool` (or Bool-equation abstract types) — see
R-NO-PROP / E0410. Domain ADTs, including two-nullary sums (`Close|KeepAlive`),
are allowed as results, parameters and fields. **Bool is for conditions**, not
APIs or data models.

```ts
// deleted.uno
export type Deleted =
  | Deleted

export function deleted(): Deleted { Deleted }

// written.uno — std/fs uses the same shape
export type Written =
  | Written

export function written(): Written { Written }

function save(doc: Doc): Result<Deleted, IoError> { … }
function write(path: Path, bytes: Bytes): Result<Written, IoError> { … }

// Deleted and Written do not unify
// Runtime: { tag: "Deleted" } / { tag: "Written" }
```

Why this shape:

- **`Bool` stays one type** for conditions and comparisons — not a proof carrier.
- **Nullary ADTs name the outcome**; home modules mint the only inhabitant.
- **Erasure is a frozen tag object** — readable JS, matchable if needed.
- Do **not** return `Bool` from a function, take it as a parameter, or store it
  in a field (E0410). Domain ADTs (including
  two-nullary sums) are fine as results.

**Discouraged:** abstract `type X = Bool` for empty success; `Result<Bool, E>`
for “done”. Prefer named domain constructors over raw `Bool` returns.

**FFI:** A JS function that returns `undefined` is shimmed into Uno as a
**named token**, `Result`, or `Option` at the boundary—not imported as
`Nil`. The trust surface stays the `extern` block and its shim.

## 5. Sums: ADTs only — no anonymous unions

### 5.1 Allowed — declared ADTs (nominal, tagged)

```ts
type Middle =
  | Audio(stt: SttOp, retrans: RetransOp)
  | Silent(textIn: TextInOp)

type Something =
  | Num(Int)
  | Text(String)
```

- Introduction: **constructors** only (`Audio(…)`, `Num(3)`).
- Elimination: exhaustive **`match`** on tags.
- Runtime: tagged objects (except as specified for single-constructor shapes).
- A bare `Int` is **not** a `Something`; wrap with `Num`.

This is the **only** general multi-way choice mechanism for domain data.
Built-ins `Option` and `Result` are the same kind of type.

### 5.2 Forbidden — anonymous / structural unions

```ts
// NOT Uno — rejected
type Something = Int | String
type Flag = True | False          // True/False are not types
type Node = A | B | C             // unless this is ADT constructor syntax
```

There is **no** type operator “`|` between arbitrary types” that means untagged
union (TypeScript style).

| | ADT `Num(Int) \| Text(String)` | Union `Int \| String` |
|--|--------------------------------|------------------------|
| Tag | yes | no |
| Bare `Int` is inhabitant? | no | yes |
| `match` | on constructor | runtime/`typeof` style |
| Nominal name | yes (`Something`) | often structural |

**Control flow / multi-topology:** use an ADT + `match`, not a `Bool` flag plus
callback refinement, and not an anonymous union of record shapes.

**Narrowing policy:** refinement does **not** cross function/callback parameter
boundaries. Branch-local types come from **`match` arms** (and ordinary `if` on
values), not from CFA into HOFs.

## 6. Numeric carriers (std abstract types over `number`)

Same representation; different invariants and operations. No implicit
conversion between them.

| Type | Invariant | Role |
|------|-----------|------|
| `Int` | `Number.isSafeInteger` — integral in ±(2⁵³−1) | Default signed integer |
| `UInt` | safe integer and `≥ 0` | Counts, lengths, indices |
| `Float` | any IEEE-754 binary64 (including NaN / ±Infinity unless refined) | Continuous math |

### 6.1 Literals

| Literal form | Type |
|--------------|------|
| Integral, in safe range (`42`, `0xFF`) | `Int` |
| Has `.` or exponent (`3.14`, `1.0`, `1e3`) | `Float` |

Literals outside the safe integer range are a **compile error**.

### 6.2 Operations (summary)

- **`Float`:** IEEE arithmetic (`+`, `-`, `*`, `/`, …).
- **`Int` / `UInt`:** integer arithmetic; division truncates toward zero.
  Overflow of the safe-integer range and division by zero are not silent:
  every operator returns `Result<Int, ArithError>`.
- **Bitwise ops** are not defined on bare `Int` / `UInt` / `Float`. Convert to
  `U32` / `I32` (or use `Bytes`) first.
- Operators do not cross abstract-type walls (§9).

### 6.3 Explicit conversion

All numeric conversions are **addressed** (named functions). No casts.

```text
Int  ↔  UInt     (Result if sign / range fails)
Int  →  Float    (total)
Float → Int      (Result: not a safe integer)
fixed widths ↔ Int / UInt / each other   (narrow: Result; widen: total when range allows)
I32  ↔  U32      bit-reinterpret (named ops, not silent cast)
```

## 7. Fixed-width integers (std abstract over `number`)

For wire formats, packing, and bit-level work—not default loop indices.

| Type | Range |
|------|--------|
| `U8` | 0…255 |
| `U16` | 0…65535 |
| `U32` | 0…2³²−1 |
| `I32` | −2³¹…2³¹−1 |
| `I8`, `I16` | optional symmetry |

`Byte` is **`U8`** (one type; two spellings only in prose if needed).

**Fixed-width arithmetic is not closed under `+`.** Std offers explicit
families, e.g.:

- checked: `u8.add` → `Result<U8, _>`
- wrapping: `u8.addWrap` → `U8` (e.g. `(a + b) & 0xff`)
- widening: `u8.toUInt` → `UInt`

Bitwise family on `U32` / `I32` (and bulk ops on `Bytes`).

**Out of scope for v1:** `U64` / `I64` as default carriers (would need a
`BigInt` story).

## 8. Binary: `Bytes`

| Type | Meaning | JS |
|------|---------|-----|
| `Bytes` | Contiguous byte sequence | `Uint8Array` |

Not `List<U8>` (wrong cost model). Not `List<Bool>`.

Std provides length (`UInt`), slice, concat, and endian get/set for `U8` /
`U16` / `U32` / `I32` / `Float` (and pack helpers from `Int` / `UInt` where
defined).

String ↔ UTF-8:

```text
string.toUtf8 : String → Bytes
string.fromUtf8 : Bytes → Result<String, _>
```

## 9. Abstract types (userland brands)

> **Implementation status.** The compiler rejects `type Name = Carrier` with
> **E0633**; the equation-based mechanism and examples below are design intent.
> The shipping brand is a single-constructor shape whose fields are private:
> `export type Port = Port(private value: Int)`. The defining module constructs
> and reads it freely; other modules use only its exported API, and
> constructing it or reading `value` there is **E0634**.

Mechanism (design intent): **`type Name = Carrier`** is abstract (home-module wall).

- **Inside the home module:** `Name` and `Carrier` are the same type.
- **Outside:** opaque — no construction, conversion, field access, or
  operators except via exports.
- **Runtime:** erased to the carrier’s JS representation.
- **Possession is proof:** values leave only through the module API.

### 9.1 Recommended module surface

For each brand:

1. `export type T = Carrier`
2. `parse` / `tryFrom` → `Result<T, E>` (preferred door in)
3. Projection to carrier when escape is required (`toInt`, …) — identity,
   erased
4. `schema: Schema<T>` when values cross structured codec boundaries
5. Only domain ops that are actually needed (e.g. `meters.add`)

### 9.2 Shared helpers (std)

`std/refine` (or equivalent) provides reusable predicates, not new nominal
types:

- `intInRange`, `uintInRange`, `floatInRange`
- `nonEmptyString`, etc.

Each brand still declares its own `type` line (the wall is the module). There
are no const-generic `InRange<1, 65535>` types in v1.

### 9.3 Examples

```ts
// port.uno
export type Port = Int

export function parse(of: Int): Result<Port, OutOfRange> {
  refine.intInRange(of: of, min: 1, max: 65535)
}

export function toInt(port: Port): Int { port }

export let schema: Schema<Port> = schema.transform(
  from: schema.int,
  decode: parse,
  encode: toInt,
)
```

```ts
// percentage.uno
export type Percentage = Float

export function parse(of: Float): Result<Percentage, _> { /* finite, 0…1 */ }
export function toFloat(value: Percentage): Float { value }

export let schema: Schema<Percentage> = schema.transform(
  from: schema.float,
  decode: parse,
  encode: toFloat,
)
```

```ts
// ids.uno
export type UserId = UserId(val: Int)

export function parse(of: Int): Result<UserId, _> { /* > 0 */ }
export function toInt(id: UserId): Int { id }
export let schema: Schema<UserId> = schema.transform(
  from: schema.int,
  decode: parse,
  encode: toInt,
)
```

```ts
// deleted.uno — empty success proof
export type Deleted = | Deleted
```

Domain brands encode **meaning** (`Port`), not merely width (`U16`). Width is
chosen at pack/JSON edges.

## 10. Structural types

Built-ins used with carriers and brands:

| Type | Notes |
|------|--------|
| `Option<T>` | `None` \| `Some(T)` — optional **payload of type T** (ADT) |
| `Result<T, E>` | `Ok(T)` \| `Err(E)` — success **payload T** or error **E** (ADT) |
| `List<T>` | Immutable, array-backed; `T` must be a real type (no unit filler) |
| `Dict<K, V>` | `K` ∈ `Int`, `UInt`, `String`, `Bool`, `U8`, `U16`, `U32`, `I8`, `I16`, `I32`; `Float`, `Bytes`, ADTs, records and functions are **E0811** |
| `Set<T>` | Same key restrictions as `Dict` |
| `AsyncResult<T, E>` | Typed future; completes `Ok(T)` or `Err(E)` — same no-unit rule as `Result` |


Records, **declared ADTs**, abstract-over-record/function handles, generics, and
bidirectional checking follow the language core (`uno-spec.md`, adjusted for
no `Nil`, one `Bool`, no anonymous unions).

**Anonymity may flow, not rest:** anonymous records are for parameters,
returns, locals, and carriers (`Option` / `Result` / `AsyncResult`). Data that rests
uses declared types (including brands and shapes).

### 10.1 Empty success pattern

```ts
export type Deleted = | Deleted

function deleteUser(id: UserId): Result<Deleted, DbError> { … }

function insert(row: Row): Result<RowId, DbError> { … }

function find(id: UserId): Option<User> { … }

function load(id: UserId): Result<Option<User>, IoError> { … }
```

Std helpers with no outcome to report return `void`; the others return a
`Result`, a small nullary ADT token, or the affected value, e.g.:

```text
log.info(…)   →  void
io.print(…)   →  void
io.write(…)   →  Result<Written, IoError>
```

Mutable accumulation (buffers, sockets) lives in **platform shims**, not Uno
values. Std signatures name every outcome a caller could act on.

### 10.2 Function types carry call labels

A function type names its parameters — `(item: T) => U`,
`(accumulated: A, item: T) => A` — because every written call is labeled,
including calls of lambdas, function-typed parameters, and function-typed
fields (`uno-spec.md` §5.2, R-CALL-LABELS). The labels are the call protocol,
not part of the type's identity: `(item: Int) => Int` and `(value: Int) => Int`
are the same type, a lambda may name its parameters differently from the type
it is checked against, and generated code passes arguments by position. A value
whose type has no labels (`(Int) => Int`) cannot be called with arguments
(E0711) until its type, or the `let` annotation that binds it, names them.

## 11. Schemas, codecs, and JSON

External formats are **boundary grammars**, not the app’s type system.

### 11.1 Schema is the structural contract

`Schema<T>` describes which structural values produce `T` and how a valid `T`
returns to that structure. Primitive schemas cover `Bool`, `Int`, `Float`, and
`String`; `list`, `dict`, `object`, `nullable`, and `transform` compose them.
`schema.flag(whenTrue:, whenFalse:)` decodes a JSON boolean straight into two
domain values, so no field or `transform` callback handles a `Bool`. Two equal
values are an error on every decode and encode.
Domain invariants belong in nominal types and enter a schema through
`schema.transform`, never through generic validators that still return a plain
carrier type.

Object-member presence has its own `Field<T>` type:

```ts
type User = User(id: Int, nickname: Option<String>, note: Option<String>)

let user: Schema<User> = schema.shape({
  id: schema.required(values: schema.int),
  nickname: schema.optional(values: schema.string),
  note: schema.required(values: schema.nullable(values: schema.string)),
})
```

`optional` means the member may be omitted. `nullable` means an explicit wire
null and remains a real `Schema<Option<T>>`, valid at any position. Missing and
null are therefore never conflated.

### 11.2 Codecs execute formats

`Codec<Wire, Value>` is a first-class bidirectional mapping:

```ts
let userJson: Codec<String, User> = json.codec(using: user)
let decoded = codec.decode(input: source, using: userJson)
let encoded = codec.encode(value: value, using: userJson)
```

Decode and encode both return typed errors. Known JSON shapes go directly
between `String` and the domain value; they do not allocate a dynamic JSON tree.
Other formats may expose their own `Codec<Wire, Value>` constructors while
sharing the execution API.

### 11.3 Dynamic JSON is explicit

Only code that genuinely does not know the shape imports `uno:json_value`:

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

`json_value.parse(source:)` and `json_value.stringify(value:)` are fallible;
callers inspect `Value` by exhaustive pattern matching. JSON numbers outside
the safe Uno `Int` range use `JsonFloat`; `NaN` and infinities are rejected.
Duplicate object keys are rejected and object/Dict insertion order is
preserved.

`json_value.scanObjectOrdered(source:, expectedKeys:)` suits many objects of one
layout. When the keys of the object are exactly `expectedKeys`, in that order and
without escapes, it returns the JSON text of each value. It returns `None` for
any other text, including all invalid JSON; fall back to `parse`, which also
reports what is wrong. On POSIX a scan is faster than `parse`; on Web it costs
more.

**Binary in JSON:** not a leaf — base64 is a `String` transformed to a nominal
`Bytes` representation at the schema boundary.

## 12. Conversion lattice (carriers)

```text
        Float
          ▲
          │ toFloat (total from ints)
          │ toInt / trunc / floor (Result)
          │
    Int ◄─┼─► UInt
     ▲    │    ▲
     │    │    │
    I32  U32  U16  U8
          │
        Bytes   (endian pack / unpack)
```

Domain brands convert **only** through their home module.

## 13. Codegen examples

Uno:

```ts
function scale(count: Int, factor: Float): Float {
  float.mul(of: int.toFloat(of: count), and: factor)
}
```

JS:

```js
function scale(count, factor) {
  return count * factor;
}
```

Uno:

```ts
function packRgb(r: U8, g: U8, b: U8): U32 {
  /* u32 ors/shifts of widened channels */
}
```

JS (sketch):

```js
function packRgb(r, g, b) {
  return ((r << 16) | (g << 8) | b) >>> 0;
}
```

Checks remain at **constructors**, **narrowings**, and **checked ops**—not on
every erased brand use.

## 14. Std map (minimal)

```text
Primitives:     Bool  String  Never

std/bool        ops on Bool
std/int         Int
std/uint        UInt
std/float       Float
std/u8          U8   (= Byte)
std/u16         U16
std/u32         U32
std/i32         I32
std/bytes       Bytes
std/string      string ops
std/refine      range / non-empty helpers
uno/schema      Schema, Field, structural composition
uno/codec       Codec execution
uno/json        Schema<T> → Codec<String, T>
uno/json_value  dynamic JSON Value, parse, stringify, scanObjectOrdered
std/option      Option, None, Some, helpers
std/result      Result, Ok, Err, helpers
uno/bytes/      builder: bounded binary construction
uno/text/       builder, bounded, unicode, regex, glob
uno/time/       date, datetime
uno/ffi/        storage: accounting for host-allocated memory

(+ List Dict Set AsyncResult Schema Codec; user ADTs)
```

Optional later std brands (same mechanism as userland): e.g. `Port`,
`DurationMs`, proof brands over `Bool`.

## 15. Non-goals (this document)

- A `Nil` / `Unit` type besides `void`
- Singleton types `True` / `False`, or `Bool = True | False`
- Anonymous / structural unions `A | B` (TypeScript-style)
- CFA-style narrowing into callback parameters
- Empty nullary ADTs as the preferred “done” pattern (use brands over `Bool`)
- Replacing every expression rule in `uno-spec.md` in full
- Bit-surface language (`List<Bool>` as numbers)
- Implicit numeric conversions
- `BigInt` / `U64` as default integers
- Macros that auto-derive full carrier op sets onto brands (would weaken
  safety)
- Treating `None` as a generic void return

## 16. Design summary

**Carriers are few and JS-native. `Bool` is one type (`true` / `false`). Brands
are abstract types. Multi-way data is declared ADTs only—no anonymous unions.
JSON is a closed ADT tree decoded into carriers and brands. There is no unit
type—`Option` and `Result` carry optional and fallible data; empty successes
are abstract types over `Bool` that only expose `true`. Erasure keeps output
readable and fast; the type checker keeps APIs strict and intentional.**
