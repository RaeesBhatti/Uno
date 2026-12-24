function f(a: Int, b: Int, c: Int): Int {
  let positive = a > 0
  return if (positive == (b < c)) { produce 0 } else { produce 1 }
}
export function main(): Int { return f(a: 1, b: 1, c: 2) }
