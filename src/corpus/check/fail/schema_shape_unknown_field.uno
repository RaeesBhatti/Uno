import "uno:schema" as schema
import { type Schema } from "uno:schema"

type User =
  | User(id: Int)

let user: Schema<User> = schema.shape(
  { id: schema.required(values: schema.int), name: schema.required(values: schema.string) },
)
