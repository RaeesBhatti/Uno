// R-RETURN-VALUE-REGION: return is illegal inside value regions (use produce).
function f(x: Int): Int {
  let y = if (x < 0) {
    return 0
  } else {
    produce 1
  }
  return 999
}
