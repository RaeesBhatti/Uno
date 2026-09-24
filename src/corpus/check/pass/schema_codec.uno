import "uno:codec" as codec
import { type Codec } from "uno:codec"
import { type DecodeError, type EncodeError } from "uno:core"
import "uno:json" as json
import "uno:schema" as schema

let integerJson: Codec<String, Int> = json.codec(using: schema.int)

export function decodeInteger(source: String): Result<Int, DecodeError> {
  return codec.decode(input: source, using: integerJson)
}

export function encodeInteger(value: Int): Result<String, EncodeError> {
  return codec.encode(value, using: integerJson)
}
