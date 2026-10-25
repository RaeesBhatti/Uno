function prior(seed: Int): Int { return seed }
function inferred(seed: Int) { return prior(seed: seed) }
export function main(): Int {
  return if (inferred(seed: 7) == 7) { produce 0 } else { produce 1 }
}
