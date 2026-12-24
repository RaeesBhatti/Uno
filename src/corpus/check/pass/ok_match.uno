export function pick(count: Int): Int {
  return match count > 0 {
    true => 1,
    false => 0,
  }
}
export function main(): Int {
  return pick(count: 1)
}
