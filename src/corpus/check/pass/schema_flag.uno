import "uno:codec" as codec
import "uno:json" as json
import "uno:schema" as schema
import { type Schema } from "uno:schema"

type Email =
  | EmailVerified
  | EmailUnverified

type User =
  | User(name: String, email: Email)

let userSchema: Schema<User> = schema.shape(
  { name: schema.required(values: schema.string), email: schema.required(values: schema.flag(whenTrue: EmailVerified, whenFalse: EmailUnverified)) },
)

export function main(): Int {
  let users = json.codec(using: userSchema)
  return match codec.decode(input: "{\"name\":\"a\",\"email\":true}", using: users) {
    Err(_) => 1,
    Ok(user) => user.email == EmailVerified ? 0 : 2,
  }
}
