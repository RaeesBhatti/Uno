import { type Narrow, First, Second, Third } from "file:./match_residual_kind_lib.uno"

function classify(kind: Narrow): Int {
  return match kind | First => 1 | remaining => (match remaining | Second => 2 | Third => 3)
}

export function main(): Int {
  return classify(kind: Third) == 3 ? 0 : 1
}
