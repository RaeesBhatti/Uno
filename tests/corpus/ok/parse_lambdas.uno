// Lambda spellings: empty params, single/multi, annotated, record-bodied (both forms).
let id = (x) => x
let add = (x, y) => x + y
let typed = (
  x: Int,
  y: String,
) => {
  y
  produce x
}
let zero = () => 0
let recordParen = (x) => ({ value: x })
let recordBare = (x) => ({ value: x })
let nested = (f) => (x) => f(x)

// R-RELEVANT: module lets must be observed.
export function main(): Int {
  id
  add
  typed
  zero
  recordParen
  recordBare
  nested

  return 0
}
