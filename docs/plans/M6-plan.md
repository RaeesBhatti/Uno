# M6 plan — codegen + runtime (`uno build`)

Status: **active deliverable**. Full scope; no reductions.

Authority (in order): `uno-spec.md` (esp. §5.4, §8, §11–§14, §17) →
`PLAN.md` M6 → `DECISIONS.md` → `AGENTS.md` → live source.

## 0. Milestone definition (PLAN.md)

M6 ships:

1. **ESM emission** per §14 representations (readable ES modules, one per Uno module)
2. **Self-tail-call elimination** → `while` (§5.4) — lexically same function only
3. **`?` → early return** of `Err` (§7.2 / §14)
4. **Match compilation** → chained conditionals on `tag` / length / value (§14)
5. **`runtime/std/*.mjs`** implementing the Uno-side signatures in `src/check/stdlib.rs`
6. **`uno build`** + **node execution** of real programs (fixtures / §17-class)

Inherit **R-M2-22 dirty gate**: never emit from a module with any lex/parse/type
diagnostics. Errors must be loud (AGENTS.md law 4).

## 1. Project cuts that still apply (do not implement)

From DECISIONS.md / PLAN scope boundary (conscious cuts, not silent):

- **No** `.d.ts` emission (spec §14 mentions it; project cut)
- **No** source maps (spec §14 mentions them; project cut)
- **No** `uno test` runner (test blocks are typechecked; **stripped from build output**)
- **No** package manager / `uno doc` / `--check-externs`
- **No** full `web/*` DOM surface — **do** ship `web/http` enough for §17 / fixtures
  (matches M4 stdlib stub)
- Host remains **aarch64-apple-darwin only** for the compiler binary

Record any M6-specific silent-spec choices as **R-M6-*** in DECISIONS.md.

## 2. Representations (§14) — normative for emit + runtime

| Uno | JS |
|-----|-----|
| `Bool` | `true` / `false` |
| `Int` / `Float` | number (Int: safe-integer; overflow panics per §3.1) |
| `String` | string |
| `Nil` | `undefined` |
| `List<T>` | **frozen** array |
| record / single-ctor shape | **frozen** plain object (no tag) |
| multi-ctor ADT nullary | `Object.freeze({ tag: "None" })` |
| multi-ctor payload | `Object.freeze({ tag: "Some", value: … })` |
| multi-ctor shape | `Object.freeze({ tag: "Circle", radius: 2.0, … })` |
| abstract type | **underlying representation only** (erasure) |
| `Cell<T>` | `{ value: T }` (mutable `.value`; not frozen) |
| `Option` / `Result` | multi-ctor ADT tags `Some`/`None`, `Ok`/`Err` |
| `AsyncResult<T,E>` | `Promise` resolving to Result-shaped value **or** a thin runtime
  wrapper — pick one, document R-M6; must preserve `await` → Result (R-M4-2)
  and `?` after await |

`Dynamic` / extern handles: opaque JS values as declared.

Equality (`==` / `!=`): structural per §10 for comparable types — implement in
runtime helper used by emitted `==` (or inline for primitives).

## 3. Emission rules

### 3.1 Modules and imports

- One `.uno` → one `.mjs` under the build output directory.
- `import "std/list"` → `import * as list from "<runtime-root>/std/list.mjs"`
  (path resolution: relative from output file to installed/copied runtime, or
  absolute file URL — document R-M6; must work under node).
- User imports `import "foo/bar"` resolve like the checker module graph
  (relative to importer / project root). Emit relative ESM imports between
  user modules.
- Named type/ctor imports: re-export or bind constructors as needed so
  `Ok` / `Some` / user ctors work (prelude + imported ctors).
- Labeled calls → **positional** argument order from `CallProtocol`
  (declaration order). Pipes desugar to calls (first arg filled). Templates
  desugar to `string` default tag or custom tag call (§2.3).

### 3.2 Declarations

- `function` / `export function` → `function` / `export function` (or `export
  async function` when `async`).
- `let` / `export let` → `const` bindings (Uno data is immutable except Cell).
- ADT type decls → emit constructor functions + tags as needed (no types in JS).
- Abstract types → no runtime type object; constructors/projections as identity
  or thin wrappers per underlying.
- `extern` blocks → bind to foreign ESM module name from the extern decl;
  members map `as` aliases.
- `test` blocks → **omit** from build output.

### 3.3 Control and sugar

- **Self-tail call** (call in tail position to the **lexically same** function
  name): rewrite body to `while (true)` with parameter rebinding (§5.4). Mutual
  recursion is not eliminated (spec).
- **`expr?`**: evaluate `expr` (must be Result); on `Err` `return` that Err
  value from the enclosing function; on `Ok` yield `value`.
- **`match`**: emit if/else or switch on `tag`, list length, literals; bind
  pattern variables via destructuring / temps.
- **`await`**: await AsyncResult/Promise; produce Result per R-M4-2.
- **`return` / `panic` / `assert` / `inspect`**: map to return / runtime panic /
  assert / inspect helpers.
- Operators: map §4.3 table to JS; use runtime for checked int ops where needed.

### 3.4 `main` (§8.5)

Exported `main` shapes already enforced by M5. Build/runtime:

- After loading the entry module, if `main` is exported, node entry may call it.
- `uno build` produces modules; document how to run entry (e.g. `node --eval
  'import("./out/main.mjs").then(m => m.main())'` or a small runner). Prefer a
  clear `uno build` contract that writes runnable ESM; optional thin
  `runtime/run_main.mjs` helper is fine.

## 4. Runtime surface (must match `src/check/stdlib.rs`)

Implement JS for every export the checker knows about in:

| Module | File |
|--------|------|
| `std/bool` | `runtime/std/bool.mjs` |
| `std/int` | `runtime/std/int.mjs` |
| `std/float` | `runtime/std/float.mjs` |
| `std/string` | `runtime/std/string.mjs` |
| `std/list` | `runtime/std/list.mjs` |
| `std/dict` | `runtime/std/dict.mjs` |
| `std/set` | `runtime/std/set.mjs` |
| `std/option` | `runtime/std/option.mjs` |
| `std/result` | `runtime/std/result.mjs` |
| `std/asyncresult` | `runtime/std/asyncresult.mjs` |
| `std/cell` | `runtime/std/cell.mjs` |
| `std/decode` | `runtime/std/decode.mjs` |
| `std/json` | `runtime/std/json.mjs` |
| `std/log` | `runtime/std/log.mjs` |
| `web/http` | `runtime/web/http.mjs` (fixture-grade) |

Also ship thin Node bindings (PLAN in-scope):

| Module | File |
|--------|------|
| `std/fs` | `runtime/std/fs.mjs` |
| `std/timer` | `runtime/std/timer.mjs` |

If checker signatures for `fs`/`timer` are missing, **add matching signatures
to `stdlib.rs`** so types and runtime cannot disagree (PLAN: one table).

Shared helpers: `runtime/uno_runtime.mjs` (or similar) for:

- `panic(message)`, stack-ish message
- `assert(cond)`, `inspect(value)`
- ADT constructors helpers if useful
- deep freeze for lists/records
- structural `eq` for `==`

**Stack-safe list/dict algorithms** where the spec requires (stdlib on large
inputs — use iteration, not naïve recursion).

## 5. CLI: `uno build`

```
uno build <file.uno>... [--out <dir>]
```

Proposed contract (record R-M6 in DECISIONS):

- Default `--out` = `./dist` (or `uno-out`) — pick one, document.
- For each entry file: lex → parse → typecheck (multi-file graph as checker).
- On any diagnostic: render like `check`, exit 1, **write nothing** for dirty
  modules (or write nothing at all for the invocation — prefer fail closed:
  if any input dirty, emit nothing).
- On success: emit `.mjs` for the entry and all user-module dependencies;
  ensure runtime files are available (copy `runtime/` into out or emit imports
  pointing at a stable runtime path relative to the repo / `UNO_RUNTIME`).
- Exit 0 on full success; 2 on usage/IO.
- Remove the "not implemented until M6" stub.

## 6. Compiler layout

Suggested modules (each ≤ 5,000 lines; update `tests/source_layout.rs` +
allowlist):

```
src/codegen/mod.rs       — public: emit_module / emit_program / BuildResult
src/codegen/emit.rs      — declaration / expression emission
src/codegen/match_emit.rs
src/codegen/tail.rs      — self-tail-call detection + while rewrite
src/codegen/runtime_path.rs
src/codegen/tests.rs     — unit tests (optional #[cfg(test)] here or tests/)
```

Wire:

- `src/lib.rs` → `pub mod codegen;`
- `src/cli.rs` → real `build` command
- Zero new crates for codegen (core stays zero-dep; serde remains LSP-only)

Public surface: minimal (law 7). Prefer:

```rust
pub fn emit_module(/* checked module + protocols + path */) -> Result<String, EmitError>;
```

Do **not** invent a second AST; consume `ast::Module` + `CallProtocols`.

## 7. Tests (reality — law 10)

### 7.1 Rust

- `tests/codegen_basic.rs` — emit snippets: literals, records, lists, ADTs,
  match, `?`, self-tail sum, pipes, labeled→positional.
- `tests/build_cli.rs` or extend `tests/cli.rs` — build exit codes; dirty never
  writes; clean writes `.mjs`.
- Negative: parse/type error files leave out dir unchanged.
- `tests/source_layout.rs` inventory includes all new `src/codegen/**`.

### 7.2 Node execution (required)

- After `uno build` on programs under `tests/fixtures/` that are executable
  (or dedicated `tests/build_programs/*.uno`), run with `node` and assert
  stdout / exit.
- Minimum executable suite:
  - pure functions (list map/filter, match, tail-sum)
  - Result/`?` early return
  - Cell read/write
  - json parse/print roundtrip if signatures allow
  - At least one multi-file user import if graph supports it
- §17 `spec17.uno` must **typecheck + emit**; node run may mock `web/http` via
  the runtime stub (document). Prefer making `web/http` return a deterministic
  fixture payload so `main` can complete under node.

### 7.3 Stdlib agreement

- Table-driven test: every `stdlib.rs` export name has a corresponding export
  in the `.mjs` file (parse export names or maintain a shared list in the test).
- Spot-check behavioral tests in node for list/result/option/int.

## 8. Docs updates

- `PLAN.md`: tick M6; rewrite section as DONE with file list + DoD.
- `DECISIONS.md`: R-M6-* (out dir, AsyncResult representation, runtime path, build
  CLI, cuts reaffirmed for maps/.d.ts).
- `README.md`: `uno build` usage + how to run under node.

## 9. Exit criteria (all required)

- [ ] `cargo build` + `cargo test` green; no new warnings in compiler core
- [ ] `uno build` implements full contract (no M6 stub)
- [ ] ESM matches §14 tags/freeze/erasure rules
- [ ] Self-tail-call → while proven by a deep-recursion test that would stack
      overflow without elimination
- [ ] `?` early-return proven by node test
- [ ] Match proven by node test
- [ ] `runtime/std/*.mjs` (+ web/http, fs, timer) present and aligned with
      checker signatures
- [ ] Real fixtures emit; node runs dedicated programs successfully
- [ ] Dirty gate: never emit on diagnostics
- [ ] source_layout + allowlist updated; modules ≤ 5k lines
- [ ] DECISIONS + PLAN + README updated

## 10. Non-goals / do not fuzz

- No infinite property fuzz of JS output
- No browser DOM
- No debugger DAP
- No optimizing compiler beyond readable ESM + required transforms
- No reducing stdlib surface below §0 / PLAN list above
