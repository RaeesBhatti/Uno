import "uno:schema" as schema
import { type Schema } from "uno:schema"

// Missing members only exist inside objects, so Field cannot be a list item.
let invalid: Schema<List<Option<String>>> = schema.list(
  of: schema.optional(values: schema.string),
)
