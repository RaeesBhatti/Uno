// expect: E0634
// Only `money.currencyFromCode` makes a Currency (the supported table).
import { Currency } from "file:../../money.uno"

export function main(): Int {
  return inspect(Currency(code: "XXX", symbol: "?")) == "" ? 1 : 0
}
