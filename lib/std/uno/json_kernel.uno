// JSON parsing/writing is the target boundary. Typed schema traversal remains
// ordinary Uno and is shared by native and web builds.

import { type DecodeError, type EncodeError } from "uno:core"
import { type Schema } from "uno:schema"
import "uno:json_value" as jsonValue
import "uno:schema" as schema

export function decode<T>(input: String, using: Schema<T>): Result<T, DecodeError> {
  return match jsonValue.parse(source: input) {
    Ok(value) => schema.decodeValue(value: value, using: using),
    Err(error) => Err(error),
  }
}

export function encode<T>(value: T, using: Schema<T>): Result<String, EncodeError> {
  return match schema.encodeValue(value: value, using: using) {
    Ok(encoded) => jsonValue.stringify(value: encoded),
    Err(error) => Err(error),
  }
}
