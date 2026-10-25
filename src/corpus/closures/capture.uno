// Capturing closure: free var `base` must be closed over, not resolved as module get_.
export function main(): Int {
  let base = 40
  let addBase = (n: Int) => match n + base {
    Ok(v) => v,
    Err(_) => 0,
  }
  return addBase(n: 2)
}
