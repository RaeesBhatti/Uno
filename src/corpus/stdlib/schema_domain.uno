import { type DecodeError } from "uno:core"
import "uno:schema" as schema
import { type Schema } from "uno:schema"
import "uno:string"

export type NonEmptyString =
  | NonEmptyString(private value: String)

export type Email =
  | Email(private value: String)

function decodeNonEmpty(value: String): Result<NonEmptyString, DecodeError> {
  if (string.length(of: value) > 0) {
    return Ok(NonEmptyString(value))
  }

  return Err(schema.decodeError(path: "", message: "expected non-empty string"))
}

function encodeNonEmpty(value: NonEmptyString): String {
  return value.value
}

function decodeEmail(value: String): Result<Email, DecodeError> {
  if (string.length(of: value) > 2 && string.contains(of: value, substring: "@")) {
    return Ok(Email(value))
  }

  return Err(schema.decodeError(path: "", message: "expected email address"))
}

function encodeEmail(value: Email): String {
  return value.value
}

export let nonEmptyString: Schema<NonEmptyString> = schema.transform(from: schema.string, decode: decodeNonEmpty, encode: encodeNonEmpty)

export let email: Schema<Email> = schema.transform(from: schema.string, decode: decodeEmail, encode: encodeEmail)
