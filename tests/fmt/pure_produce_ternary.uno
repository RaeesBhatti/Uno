function f(x: Option<Int>): Int {
  let q = if (x) {
    produce x
  } else {
    produce 0
  }
  return q
}
