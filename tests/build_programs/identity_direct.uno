import "uno:identity" as identity

export function main(): Int {
  let first = identity.fresh()
  let alias = first
  let second = identity.fresh()

  return match identity.compare(left: first, right: alias) {
    SameIdentity => match identity.compare(left: first, right: second) | DifferentIdentity => 42 | SameIdentity => 2,
    DifferentIdentity => 1,
  }
}
