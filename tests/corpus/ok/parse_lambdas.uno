// Lambda spellings: empty params, single/multi, annotated, record-bodied (both forms).
let id = (x) => x
let add = (x, y) => x + y
let typed = (
  x: Int,
  y: String,
) => {
  produce y == "" ? 0 : x
}
let zero = () => 0
let recordParen = (x) => ({ value: x })
let recordBare = (x) => ({ value: x })
let nested = (f) => (x) => f(x)

// R-RELEVANT: module lets must be observed.
export function main(): Int {
  let shown = [inspect(id), inspect(add), inspect(typed), inspect(zero), inspect(recordParen), inspect(recordBare), inspect(nested)]
  return shown == [] ? 1 : 0
}
