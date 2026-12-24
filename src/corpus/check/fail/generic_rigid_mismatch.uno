type Switch =
  | On
  | Off

function choose<T, U>(flag: Switch, a: T, b: U): T {
  if (flag == On) {
    return a
  }

  return b
}

export function main(): Int {
  return choose(flag: On, a: 1, b: 2)
}
