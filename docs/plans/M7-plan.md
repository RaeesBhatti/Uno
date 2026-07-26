# M7 plan — hardening (end-to-end deliverable)

Status: **DONE**. Full scope delivered; see `.context/ono-m7/IMPLEMENTATION-REPORT.md`.

Authority: `ono-spec.md` → `PLAN.md` M7 → `DECISIONS.md` → `AGENTS.md` → live tree.

## 0. Milestone definition (PLAN.md)

M7 is **hardening**, not a new language feature milestone:

> end-to-end: `check` / `fmt` / `build` on a suite of **spec-derived programs**
> (**positive and negative** — commandment 10: test the negative space),
> **fix everything found**, **final self-verification** of the deliverable.

The whole-project deliverable (PLAN header) must hold after M7:

- `ono check` rejects ill-typed programs with good errors
- `ono fmt` is the one canonical style
- `ono build` emits ESM that runs correctly under node
- Real programs from `ono-spec.md` / fixtures work end-to-end

## 1. What “full scope” means for M7

### 1.1 Positive E2E matrix (required)

For **every** positive program source below, automated tests must prove:

| Stage | Requirement |
|-------|-------------|
| **check** | exit 0; no diagnostics |
| **fmt --check** | exit 0 (already canonical) **or** after `fmt`, re-check + re-fmt idempotent |
| **build** | exit 0; emits `.mjs` + runtime under `--out` |
| **node** (when the program has `export … main` or a dedicated runner contract) | process succeeds; assert known stdout / no panic |

**Positive sources (minimum — expand if gaps found):**

1. All `tests/fixtures/*.ono` that are **closed programs** (already typecheck-clean per M4/M5). Incomplete snippet fixtures that intentionally fail typecheck stay in the **negative** or **parse-only** bucket — do not weaken them.
2. All `tests/build_programs/*.ono`
3. All `tests/corpus/ok/*.ono` — at least **parse + fmt --check**; those that typecheck clean must also **check**; those that form closed runnable units should **build** (or document why not with a recorded R-M7 ruling if truly not executable without a harness).
4. **New** `tests/e2e/positive/` (or equivalent) programs derived from major spec sections if current fixtures leave gaps: at least one covering each of:
   - ADTs + match exhaustiveness (positive)
   - pipes + labels
   - `?` / Result
   - async/await + AsyncResult
   - Cell mutation
   - abstract types
   - extern (typecheck + emit bind)
   - multi-file imports
   - self-tail recursion (already `tail_sum` — keep)
   - §17 `spec17.ono` build + node under mock http

### 1.2 Negative space matrix (required — commandment 10)

Automated tests must prove the **reject** paths:

| Class | Sources | Tools | Expected |
|-------|---------|-------|----------|
| Lex errors | corpus/err + new if needed | check, fmt, build | exit 1; diagnostics; **fmt never rewrites**; **build writes nothing** |
| Parse errors | corpus/err + cli cases | check, fmt, build | same dirty gate |
| Type errors | new `tests/e2e/negative/*.ono` (or structured cases) covering **each M4/M5 code family**: E0300, E0311, E0401, E0501/E0502, E0601, E0631, E0632, E0711–E0714, E0801, E0802, E0810, E0811, E0820, E0830, E0840, E0841 | check exit 1; build exit 1 no emit; fmt: if parse-clean, may format **or** project may refuse type-dirty — **record R-M7** (recommended: fmt is syntax-only per R-M2-22, type-dirty parse-clean **may** format; build must not emit) |
| CLI usage / IO | missing files, bad flags, non-utf8 | check/fmt/build | exit 2 |
| Mixed severity | existing cli mixed tests | max severity exit |

Negative fixtures must be **real `.ono` files** on disk (law 10: not only string literals buried in tests — strings OK *in addition*, not *instead*).

### 1.3 Cross-tool invariants (required)

1. **Dirty never mutates:** fmt on dirty leaves bytes identical; build on dirty leaves out dir free of new `.mjs` for that run.
2. **fmt idempotence** on all positive fixtures/corpus/ok (already partially covered — must stay green).
3. **fmt → check:** format then typecheck still clean for closed programs.
4. **fmt → build → node:** format (rewrite) then build then node matches expected behavior for build_programs.
5. **check → build:** typecheck-clean implies build succeeds for closed programs (no silent codegen abort).
6. **stdlib agreement:** keep/extend the M6 export alignment test (checker ↔ runtime).

### 1.4 Diagnostic quality (required)

- Every negative type fixture asserts **stable diagnostic codes** (not only “nonzero exit”).
- Messages remain actionable; hints only when correct (§15).
- No phase continues past hard errors into fake success (law 4).

### 1.5 Final self-verification (required)

Ship a single automated gate, e.g. `tests/e2e_deliverable.rs` or `tests/m7_hardening.rs`, that:

1. Walks positive + negative inventories
2. Runs the matrix above
3. Fails closed on any miss

Plus update:

- `PLAN.md` — M7 checkbox + DONE section
- `DECISIONS.md` — R-M7-* rulings discovered during hardening
- `README.md` — deliverable status / how to run the suite
- `.context/ono-m7/IMPLEMENTATION-REPORT.md` — inventory of programs, bugs fixed

### 1.6 Fix everything found (required)

While building the suite, **every** failure is a bug:

- Compiler/runtime/codegen/fmt/check bugs → fix in source
- Fixture wrong (outdated vs language) → fix fixture **only** if the language/ruling is already decided; never weaken the language to pass a bad fixture without DECISIONS
- Missing runtime export → fix runtime or stdlib together

Do **not** skip failing fixtures with `#[ignore]` without a DECISIONS ruling.

## 2. Out of scope (project cuts — do not expand)

- `ono test` runner, LSP features, package manager, `.d.ts`, source maps
- Full browser `web/*` DOM
- New language features beyond fixing compliance bugs
- Infinite fuzz / property explosion (keep bounded corpus + e2e)

## 3. Suggested layout

```
tests/e2e/
  positive/           # optional new closed programs
  negative/           # one file per diagnostic family (or clear names)
  README.md           # inventory table
tests/e2e_deliverable.rs   # or m7_hardening.rs — the matrix driver
docs/plans/M7-plan.md
.context/ono-m7/
```

Reuse existing fixtures and `tests/build_programs/` — do not duplicate without reason.

## 4. Exit criteria (all required)

- [x] `cargo test` green (entire suite)
- [x] Positive E2E matrix green for all closed fixtures + build_programs + §17
- [x] Negative matrix green: dirty gates + type-error codes + CLI exit 2
- [x] Cross-tool invariants tested
- [x] All bugs found during suite construction fixed (or ruled in DECISIONS)
- [x] PLAN M7 ticked DONE; DECISIONS R-M7-*; README updated
- [x] source_layout still green; no file > 5000 lines
- [x] Final self-verification test is the durable gate (not a one-off shell script only)

## 5. Method

1. Inventory current fixtures / gaps
2. Implement e2e driver + negative files
3. Run → fix → run until green
4. Self-verify deliverable definition
5. Write implementation report
