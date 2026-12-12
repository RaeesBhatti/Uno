export type Shape =
  | Circle(radius: Int)
  | Square(side: Int)
  | Dot

export function make(): Shape {
  return Dot
}
