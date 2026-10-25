// E0311: a mutually recursive interface must be complete when it is bound.
function first(seed: Int) { return second(seed: seed) }
function second(seed: Int): Int {
  return if (seed == 0) { produce 7 } else { produce first(seed: seed) }
}
export function wrong(seed: Int): String { return first(seed: seed) }
