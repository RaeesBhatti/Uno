type Box<T> =
  | Box(value: T)

function open(box: Box): Box<Int> {
  return box
}

export function main(): Int {
  return open(box: Box(value: 1)).value
}
