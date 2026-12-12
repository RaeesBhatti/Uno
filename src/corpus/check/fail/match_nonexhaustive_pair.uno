type Pair =
  | Pair(left: Bool, right: Bool)

function score(pair: Pair): Int {
  return match pair | Pair(left: true, right: _) => 1 | Pair(left: false, right: true) => 0
}

export function main(): Int {
  return score(pair: Pair(left: false, right: false))
}
