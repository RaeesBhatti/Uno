# The ten commandments
These are the laws for writing good software that must be adhered to in this codebase.

## 1. Invalid states must be unrepresentable
Use the type system to its fullest extent. Use schemas to serialize and deserialize data when interacting with external systems like external APIs. Types and schemas must be designed in a way to make invalid states unrepresentable for any data that is used within our systems (including frontend <-> backend). If two values must not disagree with each other but can, it is a design flaw.

## 2. Reduce abstractions
Every abstraction is a maintenance burden, yet abstractions are necessary for building large software. The goal isn't to avoid them — it's to make sure each one is warranted, sits at the right layer, and has the right shape. Over-abstraction usually shows up as extra parameters, functions, and methods introduced to handle a single case. The minimum threshold for an abstraction is two: if something is only used once, don't abstract it — inline it.

## 3. Explicit over implicit
Be skeptical of callers, payloads, env vars, config, DB state, and library defaults. Encode invariants in schemas; validate at boundaries; make violations loud.

- Functions must require the data needed for correct behavior and return a complete result or an explicit error. No optional params, partial results, implicit defaults, or fallback logic unless truly necessary.
- Third-party config must be set deliberately — never inherit silent library defaults.
- Named parameters always — do not rely on argument ordering.

## 4. Errors must never be silent
Log every error with actionable context (severity may vary). Never hide failures behind placeholder values (`''`, `0`, `undefined`), silent fallbacks, or fake success paths. If the system can't produce a correct result, it must say so.

## 5. Shift errors left
The best error is a compile-time error: the developer sees it immediately and fixes it once, forever. Next best is a save-time error, caught while the user is still editing — they can correct the problem before the data is persisted and ever reaches runtime. Runtime errors are the worst: they demand the most debugging time, depend on context that may not have been captured, and require deploying changes that may not even fix the data retroactively.
Runtime errors still matter — an invariant that breaks must produce an error — but the goal is to catch each invariant as early in the stack as possible.

## 6. One schema, one source of truth
Define each schema once; derive sub-schemas and types from it. If you feel the need to duplicate, refactor instead.

## 7. Minimal public surface
Keep modules and helpers private by default. Don't export Input/Output types that can be inferred from the function signature. Export stable constructors and behaviors, not implementation details.

## 8. Network cost asymmetry
- **Server ↔ DB / Worker ↔ Worker (service bindings)**: Over-fetching is fine — the code to be picky costs more than the bytes.
- **Server → Client**: Be selective. Don't send large payloads for client-side filtering.

## 9. Consistency is a feature
Code organization, API design, folder structure, validation, error handling, and tests should follow repeatable patterns. Patterns make the codebase legible to humans and agents.

## 10. Test against reality
- Exercise real production code; only mock truly external, nondeterministic, or unavailable boundaries.
- When isolating third-party integrations, mock transport/network, not the SDK.
- Prefer real filesystem and database APIs over mocks.
- **Test the negative space**: verify what the system must reject, not just what it accepts.

## Build resource policy on this Linux workstation

- Run compiler builds, bootstrap stages, native tests, benchmarks and test suites
  through `tools/safe-build -- <command> [arguments...]`. This is optional host
  development tooling, not part of Uno's language or application runtime.
- At most two guarded heavy commands run at once across agents and worktrees,
  inside the one aggregate build budget; the guard admits a second only while the
  build slice uses at most half its memory high mark. Read-only source reviews
  may proceed independently. Do not bypass the build slots; use
  `tools/safe-build --wait-lock SECONDS -- <command>` to queue for one.
- Long-running inspection servers and browsers that must run alongside builds
  use `tools/safe-build --service SECONDS -- <command>` (no build lock, explicit
  runtime limit). Do not run them unguarded inside the agent host's cgroup.
- The installed user slices (versioned in `tools/*.slice`) apply finite shared budgets to all descendants, all
  with zero swap: `uno-build.slice` 8 GiB memory high, 10 GiB maximum, eight CPU
  equivalents, 1024 tasks; `uno-dev.slice` 3 GiB high, 4 GiB maximum, four CPU
  equivalents; their parent `uno.slice` caps all Uno work at 12 GiB and ten CPU
  equivalents. This leaves the desktop, agents and the `tilda-ci` container
  (8 GiB, six CPUs) room on the 27.6 GiB / 16 CPU host. Do not raise these limits
  without the user's approval, run uncapped compiler children, or create
  separate per-agent budgets to circumvent the aggregate limit.
- Each guarded command gets its own on-disk `TMPDIR` under `~/.cache/uno/t/`
  (removed when the command succeeds, kept for 48 hours when it fails); do not
  hard-code `/tmp`, whose tmpfs pages count against the memory budget.
- The guard refuses work unless its slice maximum plus a 3 GiB host reserve is
  available, or with existing swap/pressure (with `--wait-lock` it waits for
  admission until that deadline instead of refusing at once); it stops its own
  scope when the host becomes pressured, and retains telemetry in
  `~/.local/state/uno/runs/`. Do not automatically retry pressure/OOM/timeout
  failures. Inspect the telemetry and reduce or restructure the work first.
- Keep incident evidence and validated bootstrap artifacts outside `/tmp` when
  they must survive a reboot. Do not stop or reconfigure unrelated user workloads.
