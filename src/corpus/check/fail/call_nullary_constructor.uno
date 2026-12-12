type Value =
  | Empty
  | Full(n: Int)

function make(): Value {
  return Empty(1)
}

export function main(): Int {
  return match make() | Empty => 0 | Full(n) => n
}
