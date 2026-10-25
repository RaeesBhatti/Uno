import "uno:identity" as identity
import { SameIdentity, DifferentIdentity } from "uno:identity"

let token = identity.fresh()

export function main(): Int {
  return match identity.compare(left: token, right: token) {
    SameIdentity => 0,
    DifferentIdentity => 1,
  }
}
