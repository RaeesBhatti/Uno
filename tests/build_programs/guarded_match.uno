function select(value: Int): Int {
  return match value {
    n if n > 8 => 42,
    _ => 0,
  }
}

export function main(): Int {
  let selected = select(value: 9)
  if (selected != 42) {
    panic("guarded match selected the wrong arm")
  }
  return 0
}
