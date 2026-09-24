export function main(): Int {
  return match Ok(void) {
    Ok(void) => 0,
    _ => 1,
  }
}
