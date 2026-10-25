// expect: E0634
// Only `money.currencyFromCode` makes a Currency (the supported table).
import { Currency } from "file:../../money.uno"

export function main(): Int {
  let _ = Currency(code: "XXX", symbol: "?")
  return 0
}
