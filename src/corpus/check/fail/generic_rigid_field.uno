type Named =
  | Named(name: Int)

function field<T>(value: T): Int {
  return value.name
}

export function main(): Int {
  return field(value: Named(name: 1))
}
