function call<T>(value: T): Int {
  return value(x: 1)
}

export function main(): Int {
  return call(value: (x: Int) => x)
}
