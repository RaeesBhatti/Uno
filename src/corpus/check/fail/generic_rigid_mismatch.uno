function choose<T, U>(flag: Bool, a: T, b: U): T {
  if (flag) {
    return a
  }

  return b
}

export function main(): Int {
  return choose(flag: true, a: 1, b: 2)
}
