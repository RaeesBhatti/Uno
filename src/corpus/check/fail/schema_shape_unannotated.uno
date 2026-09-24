import "uno:schema" as schema

type User =
  | User(id: Int)

let user = schema.shape({ id: schema.required(values: schema.int) })
