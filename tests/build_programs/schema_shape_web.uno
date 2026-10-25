// `schema.shape` lowering must call an exported compiler hook on every target;
// the web module does not export the private `Schema` constructor (R7).
import "uno:schema" as schema
import { type Schema } from "uno:schema"
import "uno:json" as json
import "uno:codec" as codec

type Point = Point(x: Int, y: Int)

let point: Schema<Point> = schema.shape({
  x: schema.required(values: schema.int),
  y: schema.required(values: schema.int),
})

export function main(): Int {
  let decoded = codec.decode(input: "{\"x\":1,\"y\":2}", using: json.codec(using: point))
  if (decoded != Ok(Point(x: 1, y: 2))) { return 1 }
  let encoded = codec.encode(value: Point(x: 3, y: 4), using: json.codec(using: point))
  if (encoded != Ok("{\"x\":3,\"y\":4}")) { return 2 }
  return 0
}
