// E0713 (R-CALL-LABELS): calls of a labeled function value use its labels.
function apply(step: (value: Int) => Int, start: Int): Int {
  return step(other: start)
}

export function main(): Int { return apply(step: (n: Int) => n, start: 1) }
