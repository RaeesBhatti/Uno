// R-LINEAR: `<=` remains less-or-equal in expression position (not type split).
function cmp(a: Int, b: Int): Int {
  return if (a <= b) {
    produce 1
  } else {
    produce 0
  }
}

function main(): Int {
  return cmp(a: 1, b: 2)
}
