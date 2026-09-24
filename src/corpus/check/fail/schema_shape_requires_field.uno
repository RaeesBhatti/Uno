import "uno:schema" as schema
import { type Schema } from "uno:schema"

type User = User(id: Int)

// Object presence must be explicit: a Schema is not a Field.
let user: Schema<User> = schema.shape({ id: schema.int })
