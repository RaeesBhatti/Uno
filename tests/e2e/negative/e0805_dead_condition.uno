// E0805: always-true / always-false condition (R-FLOW-DEAD).

function f(unused: Int): Int {
  unused
  let a = false
  if (a == true) {
    return 1
  }
  return 0
}
