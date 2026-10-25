// expect: E0634
// Prices cannot be forged (e.g. negative): `Money`'s cents are private to
// money.uno, whose `money` constructor rejects negative amounts.
import "file:../../money.uno" as money
import "posix:io" as io
import { Money } from "file:../../money.uno"

export function main(): Int {
  let usd = match money.currencyFromCode(code: "USD") | Ok(value) => value | Err(error) => panic(error.message)
  io.print(message: inspect(Money(cents: -5, currency: usd)))
  return 0
}
