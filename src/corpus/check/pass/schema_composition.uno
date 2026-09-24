import "file:./schema_exported_lib.uno" as models
import { type Address } from "file:./schema_exported_lib.uno"
import "uno:schema" as schema
import { type Dict } from "uno:dict"
import { type Schema } from "uno:schema"

type User =
  | User(address: Address)

export let user: Schema<User> = schema.shape({ address: schema.required(values: models.address) })

export let counts: Schema<Dict<String, Int>> = schema.dict(values: schema.int)
