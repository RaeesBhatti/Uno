// expect: E0401
// A product always has a first variant: `Variants` cannot be built from a list.
import { Variants } from "file:../../product.uno"

export function main(): Int {
  let _ = Variants(first: [], rest: [])
  return 0
}
