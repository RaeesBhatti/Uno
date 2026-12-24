import "uno:dict"
import { Entry, DuplicateKey } from "uno:dict"
import "uno:list"

export function main(): Int {
  let first = dict.insert(dict: {}, key: "same", value: 1)
  let duplicateEntries = list.append(item: Entry(key: "same", value: 2), onto: dict.toList(dict: first))

  return dict.from(entries: duplicateEntries) == Err(DuplicateKey) ? 0 : 1
}
