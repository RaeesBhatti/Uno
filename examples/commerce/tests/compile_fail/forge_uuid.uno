// expect: E0634
// Cart ids are random UUID v4 made by `cart_store.uuid`; none can be forged.
import { Uuid } from "file:../../cart_store.uno"

export function main(): Int {
  return inspect(Uuid(value: "not-a-uuid")) == "" ? 1 : 0
}
