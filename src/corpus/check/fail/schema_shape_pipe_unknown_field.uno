// A piped `schema.shape` is checked exactly like the written call (E0864).
import "uno:schema" as schema
import { type Schema } from "uno:schema"

type User =
  | User(id: Int)

let user: Schema<User> = { id: schema.required(values: schema.int), name: schema.required(values: schema.string) } |> schema.shape
