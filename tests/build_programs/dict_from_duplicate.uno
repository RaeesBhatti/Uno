import "uno:dict"
import { Entry } from "uno:dict"
import "uno:list"

export function main(): Int {
  let first = dict.insert(dict: {}, key: "same", value: 1)
  let duplicateEntries = list.append(item: Entry(key: "same", value: 2), onto: dict.toList(dict: first))
  let values = dict.from(entries: duplicateEntries)

  return inspect(values) == "" ? 1 : 0
}
