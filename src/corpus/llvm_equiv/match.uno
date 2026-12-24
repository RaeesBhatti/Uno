export function pick(count: Int): Int {
  return match count > 0 {
    true => 42,
    false => 0,
  }
}
export function main(): Int {
  return pick(count: 1)
}
