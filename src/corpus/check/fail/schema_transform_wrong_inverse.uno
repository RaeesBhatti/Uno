import { type DecodeError } from "uno:core"
import "uno:schema" as schema
import { type Schema } from "uno:schema"

type UserId =
  | UserId(value: Int)

function decodeId(value: Int): Result<UserId, DecodeError> {
  return Ok(UserId(value))
}

function wrongEncode(value: UserId): String {
  let UserId(_) = value
  return "id"
}

export let userId: Schema<UserId> = schema.transform(from: schema.int, decode: decodeId, encode: wrongEncode)
