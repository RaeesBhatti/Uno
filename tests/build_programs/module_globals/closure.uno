import "uno:identity" as identity
import { type Identity, SameIdentity, DifferentIdentity } from "uno:identity"

function create(seed: Identity): (unused: Int) => Identity {
  return (unused: Int) => {
    produce unused == 0 ? seed : identity.fresh()
  }
}

export let operation: (unused: Int) => Identity = create(seed: identity.fresh())

export function main(): Int {
  return match identity.compare(left: operation(unused: 0), right: operation(unused: 0)) {
    SameIdentity => 0,
    DifferentIdentity => 1,
  }
}
