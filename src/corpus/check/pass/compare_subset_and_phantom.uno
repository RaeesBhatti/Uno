type Choice =
  | Count
  | Callback((x: Int) => Int)

type Safe = { Count } of Choice

type Phantom<T> =
  | Marker
  | Box(count: Int)

function same(x: Safe, y: Safe): Int {
  return x == y ? 1 : 0
}

export function main(): Int {
  let c: Safe = Count
  let a: Phantom<(x: Int) => Int> = Marker
  let b: Phantom<(x: Int) => Int> = Box(count: 1)

  return same(x: c, y: c) == 1 && a != b ? 0 : 1
}
