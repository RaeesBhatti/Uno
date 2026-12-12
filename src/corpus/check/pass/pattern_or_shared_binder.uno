type Shape =
  | A(x: Int)
  | B(x: Int)

function read(shape: Shape): Int {
  return match shape | A(x: x) => x | B(x: x) => x
}

export function main(): Int {
  return read(shape: B(x: 0))
}
