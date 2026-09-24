// uno:identity — unforgeable, lifetime-safe reference identity.
//
// Identity has no serial form, numeric address, ordering, or public
// constructor. `fresh` allocates one compiler-owned zero-child object. Copies
// share that object through normal ARC ownership, so an identity's address
// cannot be reused while any copy remains. Comparison deliberately returns a
// domain ADT rather than making identity an incidental Bool convention.

type IdentityRepresentation = IdentityRepresentation

export type Identity = { IdentityRepresentation } of IdentityRepresentation

export type IdentityComparison =
  | SameIdentity
  | DifferentIdentity

extern "rt:compiler/identity" {
  function rawFresh(unused: Int): Identity
  function rawSame(
    left: Identity,
    right: Identity,
  ): Bool
}

export function fresh(): Identity {
  return rawFresh(unused: 0)
}

export function compare(
  left: Identity,
  right: Identity,
): IdentityComparison {
  return if (rawSame(left: left, right: right)) {
    produce SameIdentity
  } else {
    produce DifferentIdentity
  }
}
