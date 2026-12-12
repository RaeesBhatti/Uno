type Shape =
  | Circle(radius: Int)
  | Square(side: Int)

function radius(shape: Shape): Int {
  return shape.radius
}

export function main(): Int {
  return radius(shape: Square(side: 2))
}
