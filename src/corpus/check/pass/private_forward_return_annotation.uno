function first(seed: Int): Int { return later(seed: seed) }
function later(seed: Int): Int { return seed }
export function main(): Int {
  return if (first(seed: 7) == 7) { produce 0 } else { produce 1 }
}
