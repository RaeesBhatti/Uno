import "uno:identity" as identity
import { SameIdentity, DifferentIdentity } from "uno:identity"
import "file:./closure.uno" as closure

export function main(): Int {
  let operation = closure.operation
  return match identity.compare(left: closure.operation(unused: 0), right: operation(unused: 0)) {
    SameIdentity => 0,
    DifferentIdentity => 1,
  }
}
