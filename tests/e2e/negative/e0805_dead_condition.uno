// E0805: always-true / always-false condition (R-FLOW-DEAD).

function f(): Int {
  let a = false
  if (a == true) {
    return 1
  }
  return 0
}
