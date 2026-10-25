function right(a: Option<Int>, b: Option<Int>, c: Int): Int {
  return a ?? (b ?? c)
}
export function main(): Int {
  return right(a: None, b: None, c: 0)
}
