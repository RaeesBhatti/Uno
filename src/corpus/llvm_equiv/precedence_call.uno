function value(seed: Int): Int {
  if (seed != 0) {
    return 1
  }
  return 0
}

export function main(): Int {
  if (2 < 10 && value(seed: 0) == 0) {
    return 42
  } else {
    return 1
  }
}
