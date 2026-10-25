// E0711 (R-CALL-LABELS): a function-typed parameter declared without labels
// cannot be called; every written call of a function value is labeled.
function twice(step: (Int) => Int, start: Int): Int {
  return step(step(start))
}

export function main(): Int { return twice(step: (n: Int) => n, start: 1) }
