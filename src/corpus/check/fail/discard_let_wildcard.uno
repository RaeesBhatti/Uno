// E0423: `let _` is not an escape hatch from R-NO-DISCARD.
function count(from: Int): Int {
  return from
}

export function main(): Int {
  let _ = count(from: 1)
  return 0
}
