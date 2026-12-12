type Shape =
  | Circle(radius: Int)
  | Square(side: Int)
  | Dot

function area(shape: Shape): Int {
  return match shape | Circle(radius) => radius | Square(side) => side
}

export function main(): Int {
  return area(shape: Dot)
}
