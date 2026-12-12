import "uno:schema" as schema
import { type Schema } from "uno:schema"

type Row =
  | Row(id: Int)

export let rows: Schema<Row> = { completelyWrong: schema.required(values: schema.int) }
  |> schema.shape()

export function main(): Int {
  return 0
}
