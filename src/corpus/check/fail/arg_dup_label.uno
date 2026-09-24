export function add(left: Int, right: Int): Int {
  return match left + right { Ok(v) => v, Err(_) => 0 }
}
export function main(): Int {
  return add(left: 1, left: 2)
}
