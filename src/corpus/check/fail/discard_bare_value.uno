// E0423: a statement expression may drop only `void` or `Never`.
function count(from: Int): Int {
  return from
}

export function main(): Int {
  count(from: 1)
  return 0
}
