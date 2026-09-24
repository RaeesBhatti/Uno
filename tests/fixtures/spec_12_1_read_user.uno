import "uno:json"
import "uno:codec"
import "uno:schema"
import { type DecodeError } from "uno:core"
import { type Schema } from "uno:schema"

type User =
  | User(id: Int, name: String, email: Option<String>)

let user: Schema<User> = schema.shape(
  { id: schema.required(values: schema.int), name: schema.required(values: schema.string), email: schema.optional(values: schema.string) },
)

let userJson = json.codec(using: user)

function readUser(wire: String): Result<User, DecodeError> {
  return codec.decode(input: wire, using: userJson)
}
