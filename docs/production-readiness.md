# Production readiness work

This is an active engineering record, not a release certification. The target
is a reproducible Linux self-hosted compiler, native servers and full-stack
browser applications, with real application ports and independent reviews.

## Current acceptance status: 2026-10-04

The workstation guard refused a no-op command because swap usage was about
3.9 GiB, above its 1 GiB admission ceiling. No build or native test was started
during this resumption, and neither the shared resource limits nor admission
thresholds were raised. JavaScript syntax and diff whitespace checks are the
only current validation of the new source changes.

The previous Linux compiler stages lived under `/tmp` and did not survive the
reset. The checked-in seed and all seven distinct historical/checkpoint seed
blobs inspected are macOS arm64. No installed Linux seed was found. Linux
LLVM/Clang remain available, but a seed recovery and fresh current-source fixed
point are prerequisites for release acceptance. The old pipe-lowering defect
is already repaired in current checker source; its executable acceptance is
pending rather than a confirmed remaining source defect.

Source fixes in this resumption cover formatter grouping, quoted record keys
and cooked CR, bound filesystem replacement, captured web-extern assembly, and
portable HTML construction. Linux compiler capacity now follows process CPU
affinity; the guard supplies affinity from the loaded finite kernel CPU budget.
The existing eager-module-values runner, CPU-affinity runner and HTML scaling
runner are included in the existing release gate. These are implementation and
coverage changes, not passing runtime evidence.

Further independent source review found public value interfaces published as
type holes. The existing complete-signature rule now covers exported values;
public codecs and positive fixtures use explicit existing types. Local/private
inference remains available. This is a deliberate public-interface compatibility
change, documented in the specification and DECISIONS.md, with CLI regressions
for declaration diagnostics, imported mismatches and rejection before output.

Reactive Store/Signal handles now use the existing host marker and identity
primitive when embedded in Uno carriers; projection proxies retain structural
equality. Ordinary library and temporary-directory failures now return CLI tool
errors, and distribution negatives require exit 2 without signal termination.
Static browser properties use HTML attribute semantics; typed boolean bindings
own boolean property values. A compiled real-Chromium regression compares SSR,
fresh mount and retained-node resume. Portable HTML now rejects void children
and classifies special elements with ASCII case-insensitive HTML semantics.
These changes have only source/syntax evidence so far.

The same audit also found private declarations could erase known types through
`THole`. Bare `()` type syntax now rejects at the parser; zero-parameter function
types remain valid. Explicit annotations, bodyless declarations and declared
parameters require complete types. Omitted private returns must infer without
holes; both lambda paths share contextual parameter/body checking. Ambiguous
private returns require annotation. Typed empty fold inputs and browser
filter/map composition preserve existing behavior without duplicate schemas.
This bounded closure preserves existing declared `TVar` semantics. Unresolved
call-site generic provenance, single-letter erasure and nominal generic arity
still need executable audit; this is not a claim of a complete inference proof.

Round-4 refutation found binding-time and validation-time private return
inference could disagree. Function checking now consumes the exact published
bound signature; forward/recursive inference that remains incomplete requires
an explicit return annotation. Completeness diagnostics have one owner per
omission. Regression fixtures cover both rejection and annotated/prior
declaration inference. The browser event decoder and legacy startup adapter
now also use their existing owners rather than duplicated implementations.

On 2026-10-05, the same build-admission block persisted across three goal turns:
swap usage remained about 4 GiB, and `tools/safe-build -- /usr/bin/true` refused
to launch. No guarded scopes were active, the checked-in seed remained Mach-O
arm64, and the recovery bundle contained no Linux executable or generated
LLVM/C artifacts. Further compiler/inference changes require actual executable
feedback. Resume when host admission permits the sequential seed reconstruction,
then establish the current-source fixed point and run the recorded gates.

Bootstrap now retains successful and failed source/library/stage snapshots under
ignored `dist/uno-bootstrap.*`. Archival reconstruction inputs, checksums and
their unresolved dependencies are preserved at
`~/.local/state/uno/recovery/2026-10-04/README.md`; no Linux executable has yet
been recovered. Historical commands in that bundle are data, not approved
replays or evidence of a runnable reconstruction.

Fresh correctness/design discovery and separate refutation are recorded in
`docs/reviews/2026-10-04-resumption.md`. Formatter trivia/source provenance,
seed recovery, guard abnormal-death tests, all affected compiled regressions,
and full native/browser/distribution release acceptance remain open.

## Package boundaries

- The toolchain owns syntax, checking, proofs, formatting, module identity,
  ESM/LLVM emission, native verification/linking and the compiler runtime ABI.
- Core primitives cover scalar values, immutable collections, results,
  identity, errors and the schema/codec boundary. Implementation helpers stay
  private. A portable import is not automatically a mandatory primitive.
- POSIX and browser modules provide their respective host capabilities.
- `packages/web` composes those capabilities into optional server and browser
  application behaviors. Routing, sessions, rendering policy and application
  state belong in libraries and applications, not compiler intrinsics.
- Browser UI, reactive stores and resumable applications now live in
  `packages/web/browser`, imported through ordinary `file:` modules. Their
  JavaScript shims use an explicit runtime import map; assembly binds that map
  to the compiler manifest's selected runtime, including relocated libraries.
- Development serving, asset assembly and rebuild orchestration belong in
  separate development tooling. There is no new package registry or network
  dependency resolver; ordinary checked `file:` modules remain usable.

There is one compiler, one module resolver and one runtime representation.
Portable HTML remains the template and escaping owner; the browser HTML
adapter consumes its rendered output. Application state uses explicit
`Codec<String, Model>` values rather than a second runtime-shape protocol.

## Initial findings and work

| Finding | Work | Evidence so far |
|---|---|---|
| macOS arm64 seed cannot execute on Linux x86_64 | Recover an untrusted temporary seed, then require current checks and a fixed point | Current unchanged compiler reaches matching IR, adapter C and Linux ELF fixed point at 384 MiB heap / 64 MiB stack; release gates remain active |
| LLVM and linker independently assume macOS | One closed native target snapshot flows through emission and linking | Real current-source native self-build and application builds pass |
| Installed compiler depends on caller's `lib` directory | Executable-relative versioned bundles; validate before atomic publication | Actual unrelated-project builds, strict root rejection, reinstalls and relocated distribution tests pass |
| Arbitrary JSON becomes typed resume state | One explicit application codec; errors before mounting | Compiled state roundtrips and real Chromium tokenizer checks pass; live Commerce mounts with the framed protocol |
| Same-origin WebSocket accepts cross-origin normalized URLs | Validate parsed document and destination origins before transport | Independently reproduced; 16 browser boundary tests pass |
| Browser crypto accepts malformed base64 and exceeds Web Crypto quota | Shared portable codec/random kernels | Real Web Crypto and malformed-input tests pass |
| User modules with the same basename overwrite web output | Canonical source-root-relative artifact identity | Canonical manifest and optional esbuild assembly preserve distinct module identities; real application bundles execute |
| Dict optimization metadata retains all predecessors | Weak predecessor hints without semantic history ownership | GC regression passes; 8,000 replacements of a 1,000-entry Dict retain about 0.14 MiB, previously about 84 MiB |
| List traversal repeatedly copies or searches suffixes | Canonical persistent browser Lists; native materialization with bounded cache ownership | Production runtime probes and compiled Commerce handlers pass; opaque mutable DOM bindings are branded and live browser mounting passes |
| Native crypto requires macOS `timingsafe_bcmp` | Byte comparison primitive with full-length volatile reads | Actual managed LLVM ABI tests pass; native application builds use the portable comparison primitive |

The browser Dict measurements are retained heap after GC between JavaScript
jobs. Weak references do not bound allocations within an uninterrupted job.
Native List forward traversal improves substantially, but alternating append
and head operations still copy growing cached snapshots. That remaining cost
needs further work and must not be described as constant-time append.

## Application ports

The selected upstreams are MIT-licensed Vercel Commerce and the Next.js Learn
dashboard. Their exact pinned commits and licenses belong with each port.

Commerce uses an explicitly selected local catalog provider and validates
cart lines against authoritative variants, stock and prices. An unavailable
checkout is an explicit application state, not a successful payment.

The dashboard uses real parameterized PostgreSQL persistence and explicit
local plaintext database configuration. It must not imply support for managed
TLS databases or compatibility with the upstream bcrypt credential format.
Authentication, selective payloads, malformed input and restart persistence
need real server/browser verification.

## Required release evidence

1. Current sources check and compile on this machine, then reach a verified
   bootstrap fixed point before replacing the seed.
2. Existing compiler, proof, native, web and LSP gates pass without weakened
   assertions or fake successes.
3. Installation works from unrelated directories and after prefix relocation;
   invalid or mismatched library roots fail explicitly.
4. Emitted web graphs preserve module identity and assemble extern dependencies
   completely. The optional assembler closes transitive JavaScript dependencies through esbuild; final release-gate integration remains under validation.
5. Both application ports run as native-server/browser applications, with
   database persistence, authentication and business rejection paths exercised.
6. Performance reports distinguish leaf-runtime probes from end-to-end
   compilation/application measurements and include retained memory.
7. Fresh independent correctness and design reviews cover the final tree after
   substantial changes. Findings are reproduced or refuted, clustered by cause,
   and either resolved or explicitly recorded as remaining work.

The process compatibility surface has been removed. Browser HTTP now owns one
header list and derives response success from status; private constructors
prevent disagreeing carriers. The compiler's correlated AST lists are being
migrated to typed entries through parser, checking, formatting, proofs and both
backends. Obsolete scalar sentinels and the remaining formatter trivia heuristic
still need cleanup. Root Rust harnesses remain until their valuable source
fixtures pass the migrated executable coverage.

The new legacy corpus runner preserves 173 reviewed fixtures. A rebuilt
formatter rejects malformed input with diagnostics, preserves exact source
bytes and writes no build artifacts. The runner exposed missing parser depth
guards, three earlier parser regressions, and incorrect root-file I/O statuses.
Those findings are being corrected at their canonical owners; intermediate
source migrations are not release candidates.

## Prior execution evidence, before the reset

Commerce passes native HTTP and emitted browser-handler integration. Live
browser navigation, variant selection, add/increase/remove cart actions,
visible unavailable checkout, and search have also run through actual controls.
A live-only mutable binding freeze defect was fixed at the canonical opaque
host-handle boundary and has a production regression test.

The optional native web server package passes real transport, HEAD, malformed
request, streaming-body rejection and fatal-error lifecycle tests. Managed
SIGPIPE writes return structured EPIPE, and child descriptor/signal isolation
passes real process tests. Native PTY request constants use explicit platform
ABI types.

Dashboard source checks, native/web builds, assembly, state vectors, public
routes, malformed HTTP and filesystem confinement pass. Its first authentication
run exposed a genuine native PBKDF2 performance problem: 100,000 iterations took
202.114 seconds. The existing OpenSSL provider now implements that native
operation; the identical digest takes about 44 milliseconds. External known
vectors, bounds, repeated managed-memory runs and host-failure cleanup tests
pass. The full real authentication, CSRF, CRUD, SQL injection, session revocation, and restart-persistence integration now passes at the normal compiler bounds. Live dashboard UI testing remains separate.

The checker now advances local block and match-arm bindings during result
synthesis. Imported record and subset schemas, closure labels and contextual
lambda parameter types flow through canonical metadata. The current-source
checker passes 201/201 corpus expectations at normal limits. A frozen foundation
compiler builds as a Linux ELF and checks its entire `src/main.uno` graph; its
self-rebuild exposed an argument-lowering invariant failure that remains under
investigation. This foundation is not the final working-tree fixed point.

The same foundation passes real CLI malformed-option rejection, one-entry build
ownership, root I/O classification, malformed-formatting rejection, and all 22
formatter goldens with idempotence. The browser runtime passes 33 leaf contracts,
and the optional asset assembler passes 22 real esbuild contracts. These do not
replace emitted-program and full application acceptance.

Independent review reproduced unbounded native server stack and heap growth
from recursive calls followed by ARC cleanup. The native backend now emits
owning tail-call bodies and borrowed C ABI wrappers; million-iteration, sanitizer
and real persistent-server tests are active. A separate review reproduced shared
browser `Signal` invalidation when one binding detached; subscription ownership
is being corrected at the optional browser package boundary.

The optional browser package now releases individual Signal subscriptions
without destroying shared projections. Dormant selections are not retained by
the Store, and production tests cover reuse, repeated subscriptions, conditional
branches and collection. Browser argument ordering also moves into checked
compiler lowering: the runtime's function-text reflection, guessed parameter
labels and overload-name fallback have been removed. Emitted acceptance awaits
a compiler and library built together from that change.

Independent refutation confirmed a separate native semantic defect: module-level
`let` getters recompute values, violating the specified eager, once-only module
initialization order. Identity, effectful initializers, unread exported values,
imported module effects and global callable values have real native/web probes.
The fix belongs to generated module initialization and the existing startup/ARC
lifecycle; a lazy cache would not satisfy the language contract.

The historical test inventory contains 499 Rust test functions, including
valuable embedded contracts beyond the 173 file fixtures. Further executable
ports preserve formatter trivia and meaning, file ownership and atomic edits,
iterative syntax depth, diagnostic budgets, flow narrowing and warning streams.
These tests expose active failures; the historical harnesses have not been
deleted or treated as obsolete merely because their Rust implementation is gone.

The full release run has exposed stale artifact assertions, transient proof
execution failures and additional native fixtures that require triage. No
production-ready claim or checked-in seed promotion has been made. After the
remaining fixes, pin one library source identity, rebuild to a fresh fixed point,
run all release gates, then request fresh independent review of the final tree.

## Formatter source ownership release blocker (2026-10-04)

The latest formatter edits group nested compact matches, retain the binding of
`return` and `produce` operands, quote record keys that cannot be bare
identifiers, encode cooked carriage returns with valid Uno escapes, and make
the host source snapshot private. Regressions were preserved before the source
edits. Only JavaScript syntax checks and scoped whitespace checks have run for
these edits; no current-source compiler or executable regression has validated
them. They are not formatter release acceptance.

The remaining trivia issue is a source ownership defect, not another layout
special case. `src/lexer.uno` currently returns only tokens and diagnostics,
discards line comments, and assigns token spans after `src/jsx.uno` has replaced
JSX with calls. `src/parser.uno` accepts an arbitrary token list and returns a
publicly constructible AST/diagnostics pair. It erases ordinary groups and has
no source-token roles for type, pattern, or field boundaries. Consequently the
AST printer cannot restore comments, raw literal carriers, required source
groups, or original JSX from that pair.

`pipeline.formatSource` still avoids printing when the source contains `//`,
`import {\n`, or ` = {\n`. This includes `//` inside string values and reports
success for noncanonical layout. The `comments.uno` and
`literal-comment-marker.uno` formatter fixtures preserve this rejection of the
current behavior. The bypass has not been replaced with another source-pattern
rule, token alignment heuristic, or a second lexer. The historical raw literal,
trivia, EOF, and grouping contracts also remain active.

The minimal proposed ownership contract is:

- Only the lexer constructs `LexResult`. Its semantic tokens, diagnostics, and
  private exact-source origin form one indivisible value. The origin owns the
  original source and ordered lossless carriers for raw literals, comments,
  delimiters, and JSX expansion provenance. Original-to-expanded segments are
  typed as unchanged source or JSX lowering, rather than guessed from call
  names. The existing JSX scanner remains the owner of JSX/free-text syntax.
- `parse(lexed: LexResult)` consumes that sealed value. It refuses lexical
  diagnostics before indexing and alone constructs `ParseResult`, transferring
  the same origin into private `ParsedSyntax`. A second independently supplied
  source or token list is absent, making source laundering impossible by
  construction. This preserves the exact-origin invariant of DECISIONS
  R-M3-14 without introducing two source authorities.
- The parser's concrete syntax records grammar owner, token role, group
  occurrence, and original JSX boundaries. Semantic AST consumers continue
  reading `module`; source printing consumes the parser-owned syntax witness.
  Only source-owned JSX prints as JSX. An arbitrary handwritten `ui.el` call
  retains its call spelling. No runtime JSX AST kind is required.
- The existing canonical printer must emit from these grammar-owned boundaries,
  preserving exact comment payload/order and doc attachment, required groups,
  and raw carriers. Layout and intentional if/match/argument rewrites must use
  those same anchors. Reparse, semantic behavior, and idempotence are executable
  regression assertions, not runtime fallback or repair mechanisms.

Completing this contract requires instrumenting the parser's expression, type,
pattern, import, extern, and declaration owners and converting the existing
string printer to origin-aware emission. A generic token rewriter cannot safely
substitute for those owners: the current printer intentionally changes tokens
for pure conditionals, early exits, compact matches, and argument shorthand.
A partial provenance field alone would not complete the formatter contract, so
no such field or broad unverified grammar migration has been introduced.

The initial direct parser consumers are `pipeline.checkSource`,
`pipeline.formatSource`, `pipeline.lspAnalyzeSource`, the module loader in
`src/modules.uno`, and `tests/build_programs/typed_ast_contract.uno`.
`check.namespaceIdentifier` and `tests/build_programs/lexer_trampoline.uno`
inspect lexical output and must be checked if lexical access changes. Checker,
proof, and emitter consumers of the semantic module should not need a new AST
representation merely to preserve source syntax.

The migration needs a runnable Linux compiler seed and executable grammar
feedback. Host swap/pressure currently bars compiler builds and test suites;
all future heavy commands must use `tools/safe-build` sequentially. First build
and check a compiler/library from matching current sources, then validate the
formatter with these commands, where `UNO_COMPILER` is the rebuilt executable
and `UNO_LIB` is its pinned matching library:

```sh
tools/safe-build -- node tests/formatter-semantics.mjs "$UNO_COMPILER" "$UNO_LIB"
tools/safe-build -- node tests/formatter-filesystem.mjs "$UNO_COMPILER" "$UNO_LIB"
tools/safe-build -- node tests/legacy-contracts.mjs "$UNO_COMPILER" "$UNO_LIB" format
tools/safe-build -- node tests/legacy-contracts.mjs "$UNO_COMPILER" "$UNO_LIB" filesystem
tools/safe-build -- node tests/fs-replaceable-file.mjs "$UNO_COMPILER" "$UNO_LIB"
tools/safe-build -- node tests/format-errors.mjs "$UNO_COMPILER" "$UNO_LIB"
```

Then run all existing formatter goldens and source-depth contracts through the
release gates. Add real boundary cases for source provenance/forgery rejection,
JSX versus equivalent handwritten calls, nested JSX expression comments,
comments next to punctuation and erased groups, exact raw carriers, and
malformed JSX without replacement. The special-mode and invalid-UTF-8
filesystem cases must preserve permissions and leave rejected inputs unchanged.
The filesystem owner is separately correcting temporary permission ordering
and inode verification; DECISIONS R-M3-12 deliberately excludes preserving
ownership, ACLs, xattrs, and flags. None of these pending contracts is marked
passed, and the known trivia bypass remains a release blocker.
