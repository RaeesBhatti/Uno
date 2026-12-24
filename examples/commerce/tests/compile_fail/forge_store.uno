// expect: E0634
// The cart store's map is private: carts change only through its actions.
import { Store } from "file:../../cart_store.uno"
import "uno:dict" as dict

export function main(): Int {
  return inspect(Store(carts: dict.empty())) == "" ? 1 : 0
}
