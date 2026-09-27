# Uno proof-first verification — product requirements

**Status:** Stages 1–4 implemented for a conservative source fragment,
including a checked `reverseTwice(List<Int>)` proof. Stage 5 is a design
progression, not accepted syntax. The checked examples and current limits are
documented in [`proofs.md`](proofs.md).

## Summary

Uno should make universal, mechanically checked laws a primary way to specify
program behavior. A reader should be able to understand a law without reading
its proof, and follow a proof as a short explanation: cases, named intermediate
facts, and explicit chains of reasoning. The first release should prove facts
about the *actual Uno functions being shipped*, not a separately maintained
model of them. A source-function law describes an eligible call **after its
module has initialized**; it does not establish that initialization succeeds.

This is a proof-first direction, not a claim that executable verification can
disappear. Source proofs do not presently establish correctness of Uno's web
or LLVM backends, Clang, runtimes, or external systems. Compiler conformance
and host-boundary checks remain necessary until those links are verified.

## Context and problem

- The language specification describes `test` blocks and a future `uno test`
  command (§13.1 and §15), but the current CLI has no test runner. This PRD
  does not require implementing one first.
- Uno already has immutable data, ADTs, exhaustive matching, nominal abstract
  types, and typed `Option`/`Result`. These should carry invariants before a
  separate proof is requested.
- Ordinary Uno functions do not track effects (§9.1), can panic or diverge,
  and `extern` signatures are trusted assertions (§12.2). A sound proof feature
  cannot reason about arbitrary calls as though they were pure and total.
- A sample-based test establishes a fact about selected executions. The desired
  feature establishes a law for every value in a stated domain, subject to a
  precise source-language semantics and an explicit trust boundary.

## Goals

1. Express enduring program requirements as concise, reviewable `law`
   declarations. Parameters mean **for every** value of their types.
2. Require a separately checkable `proof` for each law in the selected proof
   root's import graph. A proof names its law; it cannot restate or subtly
   change the proposition.
3. Make proofs readable to an Uno programmer: reuse `match` and labeled calls;
   add only a small vocabulary for equational steps and named lemmas.
4. Check laws against canonical, type-checked production definitions and all
   function-call dependencies used by the claim.
   Changes to a referenced definition must invalidate or recheck dependent
   proofs.
5. Fail closed on open goals, unsupported constructs, unproved termination,
   unknown calls, external assumptions, and resource limits. Report why a
   claim was not proved, with source spans and the remaining goal.
6. Erase proof declarations and evidence from web and POSIX output.
7. Provide an explicit `uno prove --entry <program.uno> --target <posix|web>
   --laws <law-root.laws.uno> --proofs <proof-root.proofs.uno>` command suitable for a
   required repository gate; integrate goal/diagnostic feedback into
   `uno lsp`.

## Non-goals for the first release

- Full dependent types in executable Uno, general theorem proving, or a tactic
  macro language.
- Proving arbitrary I/O, async, `extern`, host APIs, panic behavior, or
  potentially nonterminating computation.
- Proving that module initialization or whole-program startup succeeds. A
  function law is conditional on a successfully initialized module; a startup
  guarantee needs its own explicit obligation in a later release.
- Proving the emitted JavaScript or POSIX executable equivalent to Uno source.
- Treating an SMT solver's `yes` response or a finite set of examples as proof.
- Replacing the existing compiler/runtime conformance gates with proof files.
- A second parser, name resolver, function model, or schema for proof code.

## Product principles

1. **Types first.** An abstract `UserId` constructed only by validation is
   preferable to a recurring theorem that every caller validated a raw `Int`.
2. **One claim, one owner.** The law owns the statement; the proof supplies
   evidence. Implementations, laws, and proofs refer to the same module graph.
3. **No hidden trust.** The gate reports a law as proved only when its complete
   dependency closure is accepted without holes or external axioms.
4. **Proofs are explanations.** Prefer a named lemma over a long chain; show
   important transformations and let checked automation handle routine ones.
5. **One meaning for existing syntax.** Runtime `==` keeps its current
   comparable-type `Bool` semantics. The first release may prove that such a
   Boolean expression is always `true`; it must not silently reinterpret
   `==` as a different, generic logical equality.
6. **Source-level honesty.** Output must identify a proved source-function
   law as conditional on successful module initialization, not claim a
   "native/web program verified" until startup and compilation preservation
   are established.

## Proposed author experience

Law and proof modules use the `.laws.uno` and `.proofs.uno` filename suffixes.
The gate names both roots explicitly:

```sh
uno prove --entry app.uno --target posix --laws app.laws.uno --proofs app.proofs.uno
```

The law root is the authority for the obligations, including laws in its
transitive imports. The proof root imports that law root and supplies evidence.
The entry and target select the same source module graph as the corresponding
`uno build`; every production definition a law cites must resolve to a
canonical module identity in that graph. Otherwise the gate rejects the law
rather than proving a different, unshipped implementation. A project with
multiple entries or targets runs a gate for each claimed production graph on
the same source revision and compiler version used for its build. This binds
**source coverage**, not the correctness of generated artifacts.

`uno prove` rejects a missing import, an empty law set, or missing or duplicate
proofs; dropping a law import from the proof root cannot make a law disappear
from the gate. A cross-file proof qualifies the law with its imported module
name; the compiler resolves that name to the canonical module identity, so an
identically named law in another module
cannot be discharged accidentally:

```uno
// switch.uno — production declarations
export type Switch = On | Off
export function toggle(value: Switch): Switch {
  return match value { On => Off, Off => On }
}

// switch.laws.uno — claim
import { type Switch } from "file:./switch.uno"
import "file:./switch.uno" as switch

export law toggleTwice(value: Switch):
  switch.toggle(value: switch.toggle(value: value)) == value

// switch.proofs.uno — evidence
import { type Switch, On, Off } from "file:./switch.uno"
import "file:./switch.laws.uno" as laws

proof laws.toggleTwice(value: Switch) {
  match value {
    On => by definition,
    Off => by definition,
  }
}
```

The same-module examples below omit the qualifier. Teams can keep law changes
human-owned in review while allowing implementation and proof changes
together. The compiler cannot decide whether a weakened statement still
captures the intended requirement; review of law diffs remains essential.

The first-release `law` body is a `Bool` expression whose truth is the claim.
This limits initial examples to comparable types, but makes existing operators
unambiguous. A `law` is not an ordinary Uno function returning pure `Bool`;
`proof` is erased evidence. To use a proved `a == b` as a rewrite, the kernel
must validate the connection between Uno's specified structural equality
and equality of eligible values. In particular, `congruence` may substitute
equals inside another eligible pure function, but not inside an effectful or
unknown call. The MVP excludes `Float`, whose IEEE equality makes a generic
reflection rule unsound. This exclusion is **recursive through the entire
operand type**, including ADT/record fields, lists, `Option`/`Result`, and
abstract types' underlying representations: a `Box` containing `NaN` cannot
acquire a reflexivity proof by hiding the `Float`. The exact punctuation
below is a design sketch; these semantic distinctions are requirements.

```uno
type Switch = On | Off

function toggle(value: Switch): Switch {
  return match value { On => Off, Off => On }
}

law toggleTwice(value: Switch):
  toggle(value: toggle(value: value)) == value

proof toggleTwice(value: Switch) {
  match value {
    On => by definition,
    Off => by definition,
  }
}
```

`by definition` may close a goal only when reduction of eligible definitions
actually establishes it. `match` exposes all constructor cases. A recursive
proof call may serve as an induction hypothesis only when its argument is
structurally smaller and the kernel validates that descent. The separate-file
sketch above is about name resolution; it does not introduce a second copy of
the law statement into the proof.

```uno
type Chain = End | Link(rest: Chain)

function drain(value: Chain): Chain {
  return match value {
    End => End,
    Link(rest) => drain(value: rest),
  }
}

law drainEnds(value: Chain):
  drain(value: value) == End

proof drainEnds(value: Chain) {
  match value {
    End => by definition,
    Link(rest) => drainEnds(value: rest),
  }
}
```

`Chain` and `drain` use existing Uno type, constructor, match, and self-tail-call
forms. The recursive function is stack-safe by Uno's self-tail-call guarantee;
the recursive proof is checked by structural descent on its fixed `value`
parameter, which receives `rest` in the recursive call.

The next example is a complete proof that composes a named lemma with a
tail-recursive state machine. `toggle` and `toggleTwice` are defined above.

```uno
type Flips = Done | Flip(rest: Flips)

function replay(state: Switch, flips: Flips): Switch {
  return match flips {
    Done => state,
    Flip(rest) => replay(state: toggle(value: state), flips: rest),
  }
}

law twoFlipsCancel(state: Switch, rest: Flips):
  replay(state: state, flips: Flip(rest: Flip(rest: rest)))
  == replay(state: state, flips: rest)

proof twoFlipsCancel(state: Switch, rest: Flips) {
  calc {
    replay(state: state, flips: Flip(rest: Flip(rest: rest)))
    == replay(state: toggle(value: toggle(value: state)), flips: rest)
      by definition
    == replay(state: state, flips: rest)
      by congruence(using: toggleTwice(value: state))
  }
}
```

The formatter should preserve the visual claim/reason structure of `calc`.
Each displayed step must have checked evidence. It must not accept a step
because the final expression happens to match the goal.

For larger proofs, named intermediate lemmas keep the public story small.
The checked collection goal uses the actual single-item `uno:list.append`
(snoc), `prepend` (cons), and tail-recursive `reverseGo` implementation:

```uno
law reverseTwice(items: List<Int>):
  list.reverse(of: list.reverse(of: items)) == items
```

The [complete checked source and formatted proof](collection-proof-walkthrough.md)
use four short source lemmas, then cite `reversePrepend` and `reverseAppend`
by name in the final induction. Uno still rejects spread in list *expressions*
such as `[head, ...tail]`, and there is no whole-list concatenation API in
this example. The exact `rt:uno/list` constructor contracts are specified
source semantics; correspondence of native/web implementations is outside the
source proof. Web `implements` and whole-module `.web.mjs` replacements are
rejected rather than silently proven from their Uno fallbacks.

## Progression beyond the first release

The following laws show the desired range. Their proof-only relations and
conditional-law syntax require separate design and are **not** MVP syntax.

### Complete specifications, not attractive fragments

```uno
law sortIsOrdered(items: List<Int>):
  Ordered(sort(items: items))

law sortKeepsItems(items: List<Int>):
  Permutation(sort(items: items), items)
```

`Ordered` and `Permutation` must be defined proof relations with inspectable
meaning. The first law alone permits `sort` to return `[]` for every input.
Stability, when promised, needs a third law about equal-key relative order.

### Compositional state-machine laws

```uno
law replayAppend(state: Signal, before: List<Action>, after: List<Action>):
  replay(state: state, actions: append(left: before, right: after))
  == replay(
    state: replay(state: state, actions: before),
    actions: after,
  )

law finalStopIsRed(state: Signal, actions: List<Action>):
  replay(
    state: state,
    actions: append(left: actions, right: [Stop]),
  ) == Red
```

The second law should follow from `replayAppend` and the definition of `Stop`,
regardless of the earlier history. This is the target readability pattern:
short public laws and short, named composition steps.

### Conditional postconditions

```uno
law transferConservesValue(
  before: Ledger,
  from: AccountId,
  to: AccountId,
  amount: UInt,
  after: Ledger,
)
when transfer(
  ledger: before,
  from: from,
  to: to,
  amount: amount,
) == Ok(after):
  total(of: after) == total(of: before)
```

`when` is proposed explicit implication syntax. A proof must account for
`Result` and bounded arithmetic, rather than assume unbounded numbers or an
always-successful transfer.

### Boundary-aware round trips

```uno
law jsonRoundTrip(user: User, text: String)
when encode(value: user) == Ok(text):
  decode(text: text) == Ok(user)
```

The premise is necessary because Uno's codec encoder can return `Err`, for
example on resource bounds; not every `User` is unconditionally encodable.
This is provable only when the referenced encoder and decoder have eligible
Uno definitions or a separately verified boundary contract. A trusted host
shim alone must not make `uno prove` report success.

## Verification architecture

1. Extend the existing lexer/parser, AST, module graph, checker, formatter, and
   LSP. Law and proof names resolve through the same imports as production
   code. Do not create a second definition of a function's meaning.
2. Derive a conservative **proof-eligible** classification from typed function
   calls. Initially
   allow immutable ADTs, exhaustive matches, ordinary pure expressions, and
   recursion that is both structurally decreasing and stack-safe under Uno's
   source semantics. Uno guarantees stack safety for self-tail calls, not for
   arbitrary structural recursion. `Option` and `Result` are ordinary data
   and may be eligible when their constructors and operations have specified
   source semantics. Reject transitive `extern` calls, host effects, panic,
   async, unproved or stack-unsafe recursion, unsupported primitives, and
   unsupported numeric/float semantics. A law or called function that reads a
   module-level `let` is ineligible until that value has proof-safe semantics.
   Eager initializers elsewhere in the import graph are **not silently
   proved**: the law's contract explicitly begins after successful module
   initialization. For the MVP, each
   recursive function and recursive proof has **one fixed, named decreasing
   parameter** selected for the entire definition. Every self-call must pass
   a strict structural subpart in that same parameter; shrinking a different
   parameter on a different call does not count. If no unique parameter can
   be established, reject the definition. Mutual recursion and more general
   well-founded or lexicographic measures are deferred.
3. Elaborate readable proof syntax into a small evidence representation.
   A deterministic kernel checks the evidence and the source definitions it
   depends on. Reduction and equality rules used to accept a proof belong in
   that trusted kernel, not in an unchecked tactic or compiler hint. Its MVP
   rules include reflexivity, symmetry, transitivity, congruence for eligible
   pure functions, structural case analysis/induction, and the specified
   relationship between eligible runtime equality and proof equality.
   Universal law parameters and proof-pattern fields must retain distinct
   symbolic identities; source binder spelling must not merge independent
   values. The first release rejects a pattern binder that shadows any
   in-scope proof value.
   Named-lemma dependencies must be acyclic; the sole MVP recursive evidence
   form is a structurally decreasing self-call. Two laws citing each other
   cannot constitute evidence.
4. Produce a checkable result bound to the exact target-specific entry graph,
   transitive source definitions, and law statement. Caches may accelerate
   verification only when their keys include this complete dependency
   identity; a stale success is an error.
5. Erase proof declarations before both backends. Verification does not change
   runtime representations or public executable APIs.

No `assume`, `admit`, placeholder, timeout, or solver result may count as a
completed proof. An editor may show open goals during drafting, but the CLI
gate must fail and identify each one. Resource exhaustion means **unknown / not
proved**, never success.

## Diagnostics and editor requirements

- For a failed step, show the law name, source location, hypotheses in scope,
  expected goal, and the expression or fact actually established.
- For an ineligible dependency, show the call path to the first unsupported
  operation. Do not replace this with a generic "cannot prove" message.
- For recursion, identify the call whose argument has not been shown to shrink.
- For equality, identify any nested type component that makes the reflection
  rule unavailable (for example, an abstract field backed by `Float`).
- For a missing proof, point at the law declaration.
- The LSP should expose goals at the cursor and update them after edits using
  the same checking path as `uno prove`.
- `uno prove` should summarize laws proved, laws open/rejected, and whether any
  trusted assumptions were involved. In the first release, the latter count
  must be zero for success.

## Delivery sequence and acceptance criteria

### 1. Semantics and proof eligibility

Specify a small source fragment and its reduction rules, including exact ADT
matching, equality, and the treatment of errors. The checker rejects a law
that reaches an unsupported construct, `extern`, panic, or nonterminating
recursion. It reports the dependency path.

### 2. Equational laws and a strict CLI gate

Implement `law`, `proof`, `match`, `by definition`, structurally decreasing
proof calls, named lemma use, `congruence`, and `calc` for the first fragment.
The toggle, drain, and two-flip examples above pass. A false toggle law, a
missing or duplicate proof, a bad `calc` step, a nondecreasing proof call, a multi-parameter
recursion that alternates which parameter shrinks, a cycle of named lemmas,
and a law weakened in only the proof all fail. A proof that binds a constructor
field under the name of another law parameter, or reuses one binder name for
two independently matched fields, must fail rather than proving their equality.
Equality involving a `Float`
inside an ADT or abstract type, a reference to an unsupported module-level
value, or an unsupported host call also fails with its dependency path.
Omitting the law-root import
from the proof root or selecting a law root with no laws fails rather than
reporting zero laws proved. A law whose cited production module is not in the
selected entry/target graph also fails.

Rechecking after a referenced function edit cannot reuse stale success.
Proof artifacts do not appear in either build target.

### 3. Readability tooling

Formatter and LSP preserve and explain the proof structure. An Uno reader can
follow the checked toggle, drain, and two-flip examples without inspecting a
generated term. The error for each negative example identifies its actual
failed obligation. Validate through the real `uno prove` entry point, not an
internal mock of the kernel.

### 4. Collection proofs and complex readability

Specify a source-level, proof-eligible path for constructing and inspecting
lists that corresponds to production behavior. This may make a carefully
specified list operation a language primitive or express it in Uno, but must
not introduce a second implementation that proofs inspect while programs use
the existing `extern` path. Prove a stack-safe production collection law that
requires multiple named lemmas; `reverseTwice` with a complete proof is the
target example. Publish the entire checked source and its formatted proof as
a readability fixture. Readers who did not write it should be able to state
the law, explain each nontrivial step, and identify its assumptions without
opening generated evidence. The claim that Uno supports readable *complex*
proofs is not satisfied by the smaller MVP examples alone.

### 5. Broader propositions and contracts

Only after the first fragment works, design proof relations such as `Ordered`
and `Permutation`, conditional laws, generic logical equality, arithmetic
proofs, and explicit boundary contracts. Each added construct must retain a
small kernel rule or produce kernel-checkable evidence.

The chosen direction is an **erased proposition AST**, not a runtime `Prop`
value or a `Bool`-returning law function. Start with runtime-Bool claims (the
existing bridge), a separately spelled typed logical equality such as `≡`,
relation applications, conjunction, and implication. `==` keeps its existing
runtime meaning. Generic logical equality can have reflexivity, symmetry, and
transitivity without any automatic conversion to runtime `==`; in particular,
Float prevents a general bridge because `NaN == NaN` is false. Relation names,
arguments, and introduction/elimination evidence must be checked against the
same module graph. `Ordered` and `Permutation` are not axioms or opaque
Bool-valued predicates: they require inspectable recursive or inductive rules,
and `Permutation` must account for reordering, not only equal positions.

The proposed `when` form elaborates to implication. Its premise enters the
proof context only as the exact typed hypothesis stated by the law; it does
not establish the conclusion. Branch refinement over `Result` may discharge
an impossible case only after checked reduction and constructor disjointness.
Unsupported effects, arithmetic, list operations, or extern boundaries remain
open obligations. No boundary contract counts as a zero-assumption proof until
its implementation is independently established.

## Open design decisions

1. **Logical equality for arbitrary `T`.** Existing `==` returns `Bool` only
   for comparable types. The first release preserves that meaning and uses
   concrete comparable examples. A later proof-only equality needs an explicit
   spelling and defined relationship to runtime `==`, especially for `Float`.
2. **Proposition surface.** Decide whether relations are declared in a separate
   erased `Prop` sort or through a smaller dedicated proof grammar. Neither
   may leak into runtime data or create a second truth about a value.
3. **Automation.** Decide which routine rewrites may be automatic and how to
   display the evidence when a proof is read in an editor. Automation must
   never enlarge the trusted checker.
4. **Compilation assurance.** Source proofs do not cover web/LLVM output.
   A later initiative must choose verified compilation or translation
   validation before claiming executable-level guarantees.

## References

- Uno language and type rules: [`../uno-spec.md`](../uno-spec.md),
  [`type-system.md`](type-system.md), [`../src/README.md`](../src/README.md).
- Bend's law/proof workflow and its explicitly stated limitations:
  <https://github.com/bendlang/bend/blob/main/guide/GUIDE.md>.
- Lean's checked proof terms and trust model:
  <https://lean-lang.org/doc/reference/latest/Tactic-Proofs/>.
- Isabelle/Isar's structured proof language:
  <https://isabelle.in.tum.de/doc/isar-ref.pdf>.
- Dafny's use of named lemmas:
  <https://dafny.org/latest/OnlineTutorial/Lemmas>.
- F*'s separation of total and divergent computations:
  <https://fstar-lang.org/tutorial/book/part4/part4_div.html>.
- The additional verified-compilation problem: <https://compcert.org/>.
