type Kind =
  | First
  | Second
  | Third

function classify(kind: Kind): Int {
  return match kind | First => 1 | remaining => (match remaining | Second => 2 | Third => 3)
}

export function main(): Int {
  return classify(kind: Third) == 3 ? 0 : 1
}
