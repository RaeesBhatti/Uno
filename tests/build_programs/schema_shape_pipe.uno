// `schema.shape` reached through a pipe is the same call as the written form
// (§5.1: the piped value fills the first-declared field). Its lowering used to
// panic ("checked call parameter has no argument during lowering").
import "uno:schema" as schema
import { type Schema } from "uno:schema"
import "uno:json" as json
import "uno:codec" as codec

type Point = Point(x: Int, y: Int)

let point: Schema<Point> = {
  x: schema.required(values: schema.int),
  y: schema.required(values: schema.int),
} |> schema.shape

export function main(): Int {
  let decoded = codec.decode(input: "{\"x\":1,\"y\":2}", using: json.codec(using: point))
  if (decoded != Ok(Point(x: 1, y: 2))) { return 1 }
  let encoded = codec.encode(value: Point(x: 3, y: 4), using: json.codec(using: point))
  if (encoded != Ok("{\"x\":3,\"y\":4}")) { return 2 }
  return 0
}
