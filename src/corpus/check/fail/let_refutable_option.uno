function unwrap(value: Option<Int>): Int {
  let Some(n) = value
  return n
}

export function main(): Int {
  return unwrap(value: None)
}
