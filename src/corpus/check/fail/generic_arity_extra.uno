type Box<T> =
  | Box(value: T)

function keep(box: Box<Int, String>): Box<Int, String> {
  return box
}

export function main(): Int {
  return 0
}
