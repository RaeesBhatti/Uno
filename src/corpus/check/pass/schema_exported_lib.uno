import "uno:schema" as schema
import { type Schema } from "uno:schema"

export type Address =
  | Address(city: String)

export let address: Schema<Address> = schema.shape({ city: schema.required(values: schema.string) })
