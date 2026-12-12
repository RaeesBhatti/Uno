import { type Dict } from "uno:dict"

export function main(): Int {
  let counts: Dict<String, Int> = { "a": 1, "b": "two" }
  inspect(counts)

  return 0
}
