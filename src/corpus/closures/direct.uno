export function main(): Int {
  return ((n: Int) => match n + 1 { Ok(v) => v, Err(_) => 0 })(n: 41)
}
