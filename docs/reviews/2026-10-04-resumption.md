# Uno resumption review: 2026-10-04

Object: the full dirty working tree against HEAD
`f497f8f52f247d2fbcad214806f1e19a2996ece7`, including new sources and tests.
Standards: AGENTS.md, DECISIONS.md and the prompting-subagents review principles.
Discovery reviewers used independent contexts: one Codex correctness reviewer
and one T3-owned Claude architecture reviewer. Separate fresh Codex refuters
examined filesystem claims and the architecture review's high findings.

No compiler, native, esbuild or browser acceptance was run. Host swap usage
exceeded safe-build admission. Reviewed test code and historical results do not
establish a current pass. Changes after discovery require fresh review.

| Finding | Disposition | Evidence and response |
| --- | --- | --- |
| Replacement checks pathname metadata, then reads another inode | Confirmed by source; fix implemented, runtime pending | `posix:fs` now verifies descriptor and no-follow name binding, metadata and exact bytes at load/reopen and before replacement. |
| Temporary permissions precede writing; temporary rename and cleanup lack identity proof | Independently refuted attempt confirmed findings; fix implemented, runtime pending | Creation/binding/sync phases keep the descriptor open. Loaded replacements start owner-only; final mode follows complete writes and precedes sync. Failures retain named temporaries with explicit diagnostics because portable unlink cannot atomically condition on inode identity. |
| Assembly rereads live declared shim source after compiler capture | Confirmed by source; fix implemented, esbuild acceptance pending | Emitted captured contents are the loading authority; origin directories resolve imports. Other captured shims and emitted runtime retain one identity. Uncaptured dependencies remain live assembly inputs. |
| HTML escaping/sibling rendering has quadratic native copying and retained recursive frames | Refutation confirmed copying and non-tail traversal; implementation work and stress tests added, execution pending | Existing portable renderer uses one worklist output interpreter for exact sizing and linear builder writing. Escape recursion itself was already tail-lowered; blanket claims about all recursion were rejected. |
| All handler errors stopping the server requires a new package error hierarchy | Fatal behavior confirmed but design claim refuted | Package contract/tests deliberately stop on handler failure. Commerce already distinguishes normal rejection from internal failure; dashboard chooses request-level internal error responses. Do not add a duplicate error authority without an application contract requiring it. |
| Invalid HTML names first fail during render | Refuted | Element/property constructors validate names, and private element fields prevent ordinary forging. Invalid script/style child kinds remain an explicit render rejection. |
| Commerce/dashboard falsely promise hydration without repaint | Refuted | Both app READMEs explicitly describe fresh mounts; Todo exercises structural resume. Raw browser boundaries are not structurally resumable. |
| Duplicate legacy startup adapters and broad browser exports | Narrowly confirmed; cleanup pending | Distinguish actual internal helpers from documented compatibility before removal. External non-use cannot be proven by repository search. |
| Runtime import metadata depends on checkout-root package.json | Confirmed source packaging limitation; pending | Standalone optional development-tool distribution needs an explicit colocated runtime import contract. Compiler distribution remains separate from optional framework/tool packaging. |
| Broader schema/package/event/opaque-handle design claims | Unconfirmed; pending focused investigation | Discovery raised additional medium/low concerns. No speculative schema hierarchy, normalization or API surface was added on confidence alone. |

The formatter's source-pattern bypass remains a confirmed blocker. The lexer
discards comments and expands JSX before token spans are assigned. A complete
concrete-syntax/provenance migration needs a runnable seed and parser/printer
feedback; a partial carrier or regex formatter would leave the invariant broken.
Completed grouping/key/string fixes and negative regressions remain in place.

Required next evidence: guarded old/new regression runs, fresh current-source
fixed point, full release gates, real HTTP/browser flows and sustained native
server probes, then fresh whole-tree independent discovery and refutation.

## Further source review and refutation: 2026-10-05

Fresh whole-tree Codex discovery reported two CLI error-classification paths:
temporary-directory failures and invalid library configuration aborted instead
of returning exit 2. Both were corrected at their existing owners. Library
success/failure uses the existing synchronized snapshot, shared across workers;
the CLI consumes failure before loading graphs. The old adapter's String
assertion was removed because it now stores the typed success/error value.
Negative distribution assertions now exclude SIGABRT explicitly.

A subsequent independent discovery found imported inferred exports published
with `TEHole`, allowing an integer export to satisfy an importer's String return
annotation. Separate source investigation confirmed this mechanism. The same
complete-interface rule already required by public functions/callables now
requires complete annotations for exported values, with declaration-level
E0311, typed-positive annotations and imported-mismatch regressions. This
intentionally changes the public export contract; private inference remains.
Historical Rust assertions expecting inferred public exports require honest
migration to the new contract rather than silently weakened assertions.

A fresh architecture discovery and separate refuter confirmed Store/Signal
freezing in normal Uno carriers. The reactive shim now marks capabilities using
the existing host protocol and supplies immutable identity from the existing
identity primitive. Generic projection equality was preserved: tracked proxies
also use the host marker, so shared runtime equality was not changed wholesale.
Embedding, refreshing, identity, key-rejection and projection-brand tests cover
the production runtime entry points. Private String carrier/inspection design
still needs a separate language-level opaque-type assessment.

Round-3 T3 refutation found no introduced defects in the response changes, but
confirmed static `checked="false"` differed between SSR/resume and fresh DOM
mount. Removing special string-to-property interpretations makes static Props
HTML attributes; typed boolean bindings retain their existing owner. The new
real-Chromium fixture compares all three paths. HTML void-child and case
disagreements were corrected in the existing HTML classifier/constructor, with
updated positive fixtures and explicit rejection vectors.

Remaining confirmed design concerns include the form submission's ambiguous
single-field protocol, duplicate legacy event/start adapters, optional tool
metadata's checkout-root dependency, and shim constructor access by field
insertion order. The resumable Raw-bridge claim was refuted as a contract bug:
both ports explicitly choose fresh mounts. Losing pre-bootstrap focus/input is
a consequence that still matters to future structural-view integration.
Consumer-side manifest validation was refuted as duplicate ownership: it is a
required check at the producer/consumer language boundary.

All new claims above are source-derived. No compiled acceptance, browser run,
old/new behavioral pass or performance measurement was executed during this
resumption. Source fixes still require new review and executable validation.

Further source refutation confirmed related private holes: explicit partial
annotations replace known initializer types, untyped declared parameters cannot
be resolved by call inference, and standalone lambdas could retain unknown
inputs. These now use the existing annotation/inference owners with one private
recursive hole predicate and shared lambda checker. The parser rejects bare
empty type syntax at its original boundary. Callback inputs may use complete
expected types; expected generic return typing still supports body inference.
Private return inference succeeds only without holes. Broader generic provenance
and nominal arity remain separate limitations.

The browser element constructor originally validated with an empty child list.
It now derives child text-capability/cardinality from VNode variants and passes
that projection to the portable constructor. Void children and invalid raw-text
child kinds therefore reject before DOM mounting without recursive snapshot
validation of every descendant.

Round-4 refutation confirmed a remaining private return-inference drift: early
binding could publish `TFun(..., THole)`, while later checking recomputed a
concrete return and accepted the declaration. Checking now consumes the bound
signature seen by callers, rejects missing/noncallable bindings explicitly,
and reports incomplete inference once. New forward/recursive rejection and
annotated/prior-declaration positives are wired into the CLI boundary harness.
Duplicated aggregate signature diagnostics were consolidated with parameter
and annotation validation. This fix has source and whitespace evidence only.
