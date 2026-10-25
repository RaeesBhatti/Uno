export function main(): Int {
  let inc = (n: Int) => match n + 1 {
    Ok(v) => v,
    Err(_) => 0,
  }
  let a = inc(n: 40)
  return inc(n: a)
}
