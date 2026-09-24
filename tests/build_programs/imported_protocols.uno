import "file:./operator_home.uno" as money
import { type Money } from "file:./operator_home.uno"

export function main(): Int {
  let one: Money = money.make(cents: 20)
  let two: Money = money.make(cents: 22)
  let sum = match one + two | Ok(value) => value | Err(_) => money.make(cents: 0)
  if (`${sum}` == "Money(42)") {
    return 0
  } else {
    return 1
  }
}
