import "uno:schema" as schema
import { type Schema } from "uno:schema"
import { type Token } from "file:./import_access_vault_lib.uno"

export let tokenSchema: Schema<Token> = schema.shape(
  { secret: schema.required(values: schema.int), label: schema.required(values: schema.string) },
)

export function main(): Int {
  return 0
}
