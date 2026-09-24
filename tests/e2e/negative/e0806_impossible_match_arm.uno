// E0806: match arm can never match a known-constant scrutinee (R-FLOW-DEAD).

function f(unused: Int): Int {
  unused
  let b = true
  return match b {
    true => 1,
    false => 0,
  }
}
