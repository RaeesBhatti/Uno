// Bootstrap regression: relational operators bind tighter than boolean `&&`.
// A broken generation parsed this as `2 < (10 && true)` and returned 1.
function choose(value: Int): Int {
  if ((value < 10) && true) {
    return 42
  } else {
    return 1
  }
}

export function main(): Int {
  return choose(value: 2)
}
