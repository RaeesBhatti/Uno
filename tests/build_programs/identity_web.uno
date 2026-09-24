import "uno:identity" as identity

export function main(): Int {
  let first = identity.fresh()
  let alias = first
  let second = identity.fresh()
  let identityApi = match identity.compare(left: first, right: alias) {
    SameIdentity => match identity.compare(left: first, right: second) | DifferentIdentity => 0 | SameIdentity => 2,
    DifferentIdentity => 1,
  }
  if (identityApi != 0) {
    return identityApi
  }

  if (first == second) {
    return 3
  }

  return 0
}
