import { JsonNull } from "uno:json_value"
import "uno:schema" as schema

function same(x: Int): Int {
  return x
}

function zero(x: Int): Int {
  return x * 0 == Ok(0) ? 0 : 1
}

export function main(): Int {
  let handlers = schema.flag(whenTrue: same, whenFalse: zero)
  return match schema.decodeValue(value: JsonNull, using: handlers) | Ok(_) => 1 | Err(_) => 0
}
