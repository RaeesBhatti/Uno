import "file:./private_handle.uno" as handle
import { Handle } from "file:./private_handle.uno"

export function main(): Int {
  let forged = Handle(raw: 1)
  return handle.value(of: forged)
}
