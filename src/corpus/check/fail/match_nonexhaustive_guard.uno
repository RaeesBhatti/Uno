type Shape =
  | Circle(radius: Int)
  | Dot

function score(shape: Shape, flag: Int): Int {
  return match shape | Circle(radius) if flag > 0 => radius | Dot => 0
}

export function main(): Int {
  return score(shape: Circle(radius: 1), flag: 0)
}
