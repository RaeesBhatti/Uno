export function main(): Int {
  let addOne = (n: Int) => match n + 1 {
    Ok(v) => v,
    Err(_) => n,
  }
  return addOne(n: 41)
}
