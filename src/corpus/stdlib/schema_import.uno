import "file:./schema_address.uno" as models
import { type Address } from "file:./schema_address.uno"
import "uno:json" as json
import "uno:codec" as codec
import "uno:schema" as schema
import { type Schema } from "uno:schema"

type User =
  | User(address: Address)

let user: Schema<User> = schema.shape({ address: schema.required(values: models.address) })

let userJson = json.codec(using: user)

export function main(): Int {
  let source = "{\"address\":{\"city\":\"Vancouver\"}}"
  return match codec.decode(input: source, using: userJson) {
    Err(_) => 0,
    Ok(value) => match codec.encode(value, using: userJson) {
      Err(_) => 0,
      Ok(encoded) => encoded == source ? 42 : 0,
    },
  }
}
