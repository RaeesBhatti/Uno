import { type Dict } from "uno:dict"

export function main(): Int {
  let counts: Dict<String, Int> = { "a": 1, "b": "two" }
  return inspect(counts) == "" ? 1 : 0
}
