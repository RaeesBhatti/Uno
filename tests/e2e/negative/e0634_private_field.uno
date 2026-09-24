// E0634: private shape field is not accessible outside its home module.
import "uno:set"
import { type Set } from "uno:set"

export function main(): Int {
  let s = set.from(items: [])
  let xs = s.items

  return 0
}
