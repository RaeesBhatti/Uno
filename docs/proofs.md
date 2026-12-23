# Proving Uno source-function laws

`uno prove` checks universal claims about eligible Uno functions against their
actual source definitions. A law states the claim once; a proof supplies erased
evidence for that claim. The current proof fragment deliberately rejects source
operations it cannot justify.

```sh
uno prove \
  --entry src/main.uno \
  --target posix \
  --laws proofs/compiler.laws.uno \
  --proofs proofs/compiler.proofs.uno
```

All four flags are required. The entry and target identify the production
source graph. The law root is the authoritative set of obligations; the proof
root must import it directly. A missing, duplicate, or unmatched proof fails.
The command exits 0 only when every selected law is proved, 1 for proof or
source diagnostics, and 2 for usage or I/O errors.

## Claim and evidence

```uno
// switch.laws.uno
import { type Switch } from "file:./switch.uno"
import "file:./switch.uno" as switch

export law toggleTwice(value: Switch):
  switch.toggle(value: switch.toggle(value: value)) == value
```

```uno
// switch.proofs.uno
import { type Switch, On, Off } from "file:./switch.uno"
import "file:./switch.laws.uno" as laws

proof laws.toggleTwice(value: Switch) {
  match value {
    On => by definition,
    Off => by definition,
  }
}
```

Parameters of a law mean **for every** value of those types. A proof names a
law by its canonical imported module/name and must use the same signature; it
does not repeat the claim. `by definition` closes a branch only if reducing
eligible source definitions establishes its equality. A structurally smaller
self-call supplies an induction hypothesis. `calc` checks every adjacent
equality, and `by congruence(using: namedLaw(...))` checks substitution through
an eligible pure call. Named lemma dependencies must be acyclic.
Proof-pattern binders must have distinct names from values already in scope;
the checker rejects shadowing so two independent theorem variables cannot
silently become one.

`uno check` type-checks law claims and proof terms but does **not** certify
their truth. Run `uno prove` for that gate. Ordinary runtime Uno code cannot
call an erased law. Proof declarations produce no executable functions in
either build target.

An import written for a law or proof is still an ordinary Uno module-graph
edge: on web, its unused binding is erased but the imported module still
initializes. Keep proof-only imports in separate law/proof roots when their
initializers should not be part of the executable entry graph.

For editor feedback, configure the four proof roots in LSP
`initialize.params.initializationOptions.unoProof` (see the
[LSP guide](uno-lsp.md)). The server checks open unsaved buffers through the
same verifier, publishes proof failures, and shows the expected goal and
hypotheses on hover. Invalid or unavailable graph input is reported as an
error; ordinary language features remain available without proof settings.

## Current proof boundary

The checked fragment handles comparable, inspectable ADTs, their constructors,
`Option<T>` with proof-eligible `T`, `List<Int>` and other eligible concrete
list element types, direct source calls, exhaustive unguarded matches, and
self-tail recursion with one fixed structurally decreasing parameter. Proof
recursion has the same fixed-descent discipline. Generic source functions may
be specialized at an eligible concrete call site; this does not establish a
polymorphic theorem for arbitrary `T`. The List constructor, `prepend`
(cons), and single-item `append` (snoc) rules are admitted only for the exact specified
`rt:uno/list` signatures. The checker rejects other `extern` or host calls,
I/O, async, panic, module-level values, higher-order or unknown calls,
arithmetic, dictionaries, unsupported generics, non-tail or unproved
recursion, and equality on any type containing `Float` (including abstract
wrappers). A resource limit yields "not proved", never success.

Target-specific source replacement is also checked: neither a web `implements`
override nor a whole-module `.web.mjs` replacement can be certified by
reducing its Uno fallback. In particular, the current `uno:list` reverse laws
are selected for the POSIX source graph; the JavaScript list shim is not
proved equivalent to them. The exact List
sequence rules are part of the source semantics, not proofs of their native
or web runtime implementations.

The result is a **source-function law, conditional on successful module
initialization**. It does not prove module startup, web/LLVM code generation,
Clang, runtime shims, or external systems. These are separate obligations;
the command reports zero trusted assumptions only for what the source proof
actually covers.

## Repository gate

The checked-in [compiler laws](../proofs/compiler.laws.uno) and
[proofs](../proofs/compiler.proofs.uno) cover four compiler helpers. The
[List laws](../proofs/list.laws.uno) and
[proofs](../proofs/list.proofs.uno) include a complete inductive
`reverseTwice` proof. Four accumulator/reverse lemmas live in the separately
named stdlib [law](../lib/std/uno/list.laws.uno) and
[proof](../lib/std/uno/list.proofs.uno) modules. They cite the actual internal
worker in [`uno:internal/list_impl`](../lib/std/uno/internal/list_impl.uno); the public
[`uno:list`](../lib/std/uno/list.uno) module stays focused on its runtime API.
The [HTTP client laws](../proofs/http_client.laws.uno) and
[proofs](../proofs/http_client.proofs.uno) state the RFC 9110 and RFC 9112
rules for response framing, connection reuse, retries and redirects over
[`uno:http/client_protocol`](../lib/std/uno/http/client_protocol.uno). The pooled
client in `posix:net/http_client` asks that module for its framing, reuse and
retry decisions. Its parsing of wire bytes, and the redirects of the TLS
worker, are tested against the same module by
[`http_client_spec_conformance.uno`](../tests/build_programs/http_client_spec_conformance.uno),
not proved.
Declarations and evidence erase from runtime output.
`./tools/validate.uno` runs every root through `uno prove` and also checks
false-law, bad-step, target-override, and import-erasure cases. Law changes
deserve independent review: a checker can establish a weakened statement,
but cannot decide whether it still captures the intended requirement.

The complete collection proof and dependency explanation are in the
[reverse-twice walkthrough](collection-proof-walkthrough.md). Broader proof
relations and contracts remain design work in the
[proof-first PRD](proof-first-prd.md).
