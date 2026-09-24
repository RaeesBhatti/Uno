export function pick(b: Bool): Int {
  return match b {
    true => 42,
    false => 0,
  }
}
export function main(): Int {
  return pick(b: true)
}
