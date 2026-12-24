// E0300: `panic` is an ordinary unbound name in a value position too.
export function main(): Int {
  return match 1 + 1 {
    Ok(value) => value,
    Err(_) => panic("cannot overflow"),
  }
}
