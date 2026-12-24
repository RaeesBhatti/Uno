type Side =
  | Raised
  | Lowered

type Pair =
  | Pair(left: Side, right: Side)

function score(pair: Pair): Int {
  return match pair | Pair(left: Raised, right: _) => 1 | Pair(left: Lowered, right: Raised) => 0
}

export function main(): Int {
  return score(pair: Pair(left: Lowered, right: Lowered))
}
