export function main(): Int {
  let add = (a: Int, b: Int) => match a + b {
    Ok(v) => v,
    Err(_) => 0,
  }
  return add(a: 40, b: 2)
}
