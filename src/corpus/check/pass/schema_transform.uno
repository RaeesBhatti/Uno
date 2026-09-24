import { type DecodeError } from "uno:core"
import "uno:schema" as schema
import { type Schema } from "uno:schema"
import "uno:string"

export type NonEmptyString =
  | NonEmptyString(private value: String)

function decodeNonEmpty(value: String): Result<NonEmptyString, DecodeError> {
  if (string.length(of: value) > 0) {
    return Ok(NonEmptyString(value))
  }

  return Err(schema.decodeError(path: "", message: "expected non-empty string"))
}

function encodeNonEmpty(value: NonEmptyString): String {
  return value.value
}

export let nonEmptyString: Schema<NonEmptyString> = schema.transform(from: schema.string, decode: decodeNonEmpty, encode: encodeNonEmpty)
