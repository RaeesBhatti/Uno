# LLVM ownership convention

The zero-C native backend uses one explicit ownership convention for generated
Ono values:

- An expression result is owned (`+1`). Scalars have no lifetime operation.
- Function parameters are borrowed for the dynamic call. A returned value is
  owned and transfers to the caller.
- A `let` transfers its initializer's owned value into its lexical slot. Reading
  a non-linear local retains; leaving the scope releases the slot.
- Returning an expression transfers that owned result after releasing every
  other live lexical slot. Reading a local first makes the returned reference
  independent of the slot release.
- Aggregate constructors borrow their arguments during the call and retain each
  stored child. Field, index, and constructor-payload projections retain their
  returned child.
- A closure retains every captured value in its environment. Its invocation
  borrows the closure, environment, and parameters and returns an owned value.
- Ordinary Ono and runtime helper calls borrow arguments and return an owned
  value. Compiler-generated temporaries are released after their last use.
- Direct host adapters borrow ordinary arguments for the synchronous call.
  Linear values are consumed only when the Ono signature says so; `*` explicitly
  borrows them. A host result becomes a fresh owned Ono value.

Ono aggregate graphs cannot form cycles. Values and fields are immutable; local
`let` bindings are sequential rather than recursive; named-function recursion
is a static code edge; and a lambda cannot capture the binding being initialized
with that lambda. Direct externs cannot construct or mutate Ono aggregate
internals. Consequently reference counting is complete for language values and
does not require a cycle collector.

The compiler-emitted `ono_arc_*` kernel implements this contract. It uses
atomic strong counts, releases owned children before freeing
their parent, and rejects overflow, underflow, and allocation failure loudly.
Every compiler-owned language object begins with the same three-word header:
the atomic strong count, an explicit object-kind discriminator, and the exact
managed-byte charge. Kind-specific immutable payload follows that header. The
child-array object is kind 1; public Strings, lists, records/ADTs, wrappers,
and closures use the same header and a destructor dispatch on that explicit
kind rather than layout guessing.
Destruction is iterative: after an object's strong count reaches zero, its dead
count word becomes an intrusive worklist link. Releasing a deeply nested
immutable graph therefore uses constant native stack and allocates no separate
worklist.
Kind `2` is the final String/Bytes backing shape. It stores the byte length and
packs UTF-8 state (`Unknown`, `Valid`, or `Invalid`) with the cached code-point
count in one atomic geometry word, so concurrent validation cannot expose a
state/count disagreement. It also stores an ASCII
flag, an absolute byte start, an optional retained root backing, a data pointer,
an accounted NUL cache, and a sparse geometry index with stride 32. Root values
store the sparse index and bytes in the same charged allocation; slices retain
one root and use an absolute offset, so slice-of-slice does not create a chain.
Managed-object tag 13 is the sole public String/Bytes representation. Strings,
lists, records/ADTs, wrappers, and closure environments were activated in one
compiler generation so an ARC parent can never hide a child with a different
ownership convention. No parallel C string or collector layout remains.
Kind `3` is the uniform backing object for `Some`, `Ok`, and `Err`. It owns one
child; projection returns a retained child. The public wrapper tag carries the
semantic variant, while this backing layout remains the same for all three
variants and participates in iterative destruction.
Kind `4` is the shared ADT/record backing: an immortal compiler-emitted schema
pointer plus an owned child array. A schema records the semantic public tag
(`ADT` or `Record`), constructor name, ordered field labels, and arity. Schema
identity—not a process-global text cache—defines nominal identity across
imported aliases; same-spelled constructors from different modules remain
distinct. Nullary constructors are immortal globals. Projection retains, and
structural equality compares schema identity and children.
Kind `5` is an immutable closure: a non-null compiler-emitted code pointer, a
checked arity, and one owned environment value. Invocation validates the object
kind and arity before calling the code pointer, borrows the environment and
arguments for that call, and returns the code's owned result. The closure owns
its environment until iterative destruction; named functions that need no
environment can later use immortal globals of this same shape.
Kind `6` is a persistent list node. Array nodes own a trailing item array;
prepend and append nodes own one item and the complete base `OnoVal`, including
its logical offset. Suffix views encode that offset in the value tag and retain
the same node, so dropping an array/append suffix is O(1), while dropping the
head of a prepend returns its exact owned base and keeps recursive map-shaped
work O(n). An optional accounted flat cache duplicates values without owning
them—the persistent graph remains their sole owner—and is released with the
node before its children. Empty lists are immortal globals.
Kind `7` is an unforgeable reference identity with no payload. `fresh`
explicitly allocates it; comparison is pointer identity, and ordinary ARC
owners keep the address unavailable for reuse until their last reference is
released.
Kind `8` is the header layout for a linear managed-memory reservation, but the
authority value is deliberately not an ARC object. It uses compiler-private
OnoVal tag `15`; generic retain/release bypass that tag, and only the explicit
reservation release and storage-adoption leaves recognize it. The header's
atomic active word is consumed by a `1 -> 0` compare-and-swap. It carries the
exact external byte charge and cannot be forged or copied by source code.
Reserving charges the common budget before a host allocation. Releasing the
token returns that charge; adopting malloc storage consumes the token, charges
only the new immutable backing header, retires only the token header, and
transfers the existing external charge to the backing destructor. There is
therefore no generic retain path, unaccounted builder lifetime, or double
reservation at freeze time.
ARC objects and compiler-owned external storage reserve their complete
allocation (including headers, alignment padding, and ownership metadata) from
one compiler-emitted managed-byte budget. The configured `ONO_MAX_HEAP_BYTES`
limit is parsed strictly and cached once. A failed host allocation rolls its
reservation back; the final release returns the exact stored charge.
An externally backed kind-2 root stores the adopted malloc pointer separately
from its immutable byte view. Destruction frees that pointer exactly once and
returns the combined header-plus-transferred charge. Adoption requires
`0 <= initializedBytes < reservedBytes`, a present pointer, and the caller's
explicit NUL byte at `storage[initializedBytes]`; it rejects an aliased
reservation and never silently writes caller storage. String promotion
additionally validates UTF-8, whereas arbitrary bytes retain `Unknown` UTF-8
state.
The private reservation tag is deliberately disjoint from ordinary ARC object
tags because it is a single-consume authority, not a shareable value. All
public managed values and compiler-owned external storage now use this one
compiler-emitted accounting path. The process-wide combined bound is exercised
under low heap limits; there is no collector counter or second C reservation
API with which it can disagree.
