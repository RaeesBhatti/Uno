import "uno:schema" as schema
import { type Schema } from "uno:schema"

export type User =
  | User(id: Int, name: String, email: Option<String>)

export let user: Schema<User> = schema.shape(
  { id: schema.required(values: schema.int), name: schema.required(values: schema.string), email: schema.optional(values: schema.string) },
)
