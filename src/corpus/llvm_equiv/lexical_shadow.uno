function choose(seed: Int): Option<Int> {
  return Some(seed)
}

export function main(): Int {
  let value = 42
  let inner = match choose(seed: 0) {
    Some(value) => value,
    None => 1,
  }
  return inner == 0 ? value : inner
}
