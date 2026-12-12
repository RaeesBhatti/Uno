import "uno:schema" as schema
import { type Schema } from "uno:schema"
import { type Public } from "file:./import_access_vault_lib.uno"

export let publicSchema: Schema<Public> = schema.shape({ value: schema.required(values: schema.int) })

export function main(): Int {
  return 0
}
