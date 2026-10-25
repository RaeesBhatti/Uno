export function present(value: Option<Int>): Int {
  if (value) { return value }
  return 0
}
export function afterNone(value: Option<Int>): Int {
  if (value == None) { return 0 }
  return value
}
export function afterNot(value: Option<Int>): Int {
  if (!value) { return 0 }
  return value
}
export function pair(left: Option<Int>, right: Option<Int>): List<Int> {
  if (left == None) { return [] }
  if (right == None) { return [] }
  return [left, right]
}
export function conjunction(left: Option<Int>, right: Option<Int>): List<Int> {
  if (left && right) { return [left, right] }
  return []
}
export function disjunction(left: Option<Int>, right: Option<Int>): List<Int> {
  if (!left || !right) { return [] }
  return [left, right]
}
export function main(): Int {
  if (present(value: Some(7)) != 7 || present(value: None) != 0) { panic("Option presence changed") }
  if (afterNone(value: Some(8)) != 8 || afterNone(value: None) != 0) { panic("None fallthrough changed") }
  if (afterNot(value: Some(9)) != 9 || afterNot(value: None) != 0) { panic("negated presence changed") }
  if (pair(left: Some(1), right: Some(2)) != [1, 2] || pair(left: None, right: Some(2)) != []) { panic("chained fallthrough changed") }
  if (conjunction(left: Some(3), right: Some(4)) != [3, 4] || conjunction(left: Some(3), right: None) != []) { panic("conjunction changed") }
  if (disjunction(left: Some(5), right: Some(6)) != [5, 6] || disjunction(left: None, right: Some(6)) != []) { panic("disjunction changed") }
  return 0
}
