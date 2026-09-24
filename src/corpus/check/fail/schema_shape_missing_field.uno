import "uno:schema" as schema
import { type Schema } from "uno:schema"

type User =
  | User(id: Int, name: String)

let user: Schema<User> = schema.shape({ id: schema.required(values: schema.int) })
