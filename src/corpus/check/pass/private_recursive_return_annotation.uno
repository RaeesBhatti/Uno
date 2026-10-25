function first(seed: Int): Int { return second(seed: seed) }
function second(seed: Int): Int {
  return if (seed == 0) { produce 7 } else { produce first(seed: seed) }
}
export function main(): Int {
  return if (first(seed: 0) == 7) { produce 0 } else { produce 1 }
}
