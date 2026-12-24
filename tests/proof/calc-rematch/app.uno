export type Side =
  | Up
  | Down

export type Shape =
  | Dot(n: Int)
  | Flag(b: Side)

export function emptyInts(s: Shape): List<Int> {
  return match s | Dot(_) => [] | Flag(_) => []
}

export function emptyStrings(s: Shape): List<String> {
  return match s | Dot(_) => [] | Flag(_) => []
}

export function emptyFloats(s: Shape): List<Float> {
  return match s | Dot(_) => [] | Flag(_) => []
}

export function flip(s: Shape): Shape {
  return match s | Dot(_) => Flag(b: Up) | Flag(_) => Dot(n: 0)
}

export function tag(s: Shape): Int {
  return match s | Dot(_) => 0 | Flag(_) => 1
}

export function main(): Int {
  let s = Dot(n: 1)
  return match emptyInts(s: flip(s)) {
    [] => match emptyStrings(s) | [] => (match emptyFloats(s) | [] => 0 | [_, ..._] => 1) | [_, ..._] => 2,
    [_, ..._] => 3,
  }
}
