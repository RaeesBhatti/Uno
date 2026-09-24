import "uno:uint" as uint
import { Overflow } from "uno:core"

export function main(): Int {
  let zero: UInt = 0
  let maximum: UInt = 9007199254740991
  let one: UInt = 1
  let overflow: Result<UInt, ArithError> = maximum + one
  if (uint.toInt(of: zero) == 0 && overflow == Err(Overflow)) {
    return 0
  }

  return 1
}
