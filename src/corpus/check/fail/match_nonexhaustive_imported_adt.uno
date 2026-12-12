import { Circle, Square } from "file:./match_exhaustive_shapes_lib.uno"
import "file:./match_exhaustive_shapes_lib.uno" as shapes

export function main(): Int {
  return match shapes.make() | Circle(radius) => radius | Square(side) => side
}
