// `list.sort` is a stable merge sort on every target (toolchain request R4):
// equal keys keep their input order.
import "uno:list" as list
import { type Ordering, Less, Equal, Greater } from "uno:core"

type Item = Item(key: Int, label: String)

function byKey(left: Item, right: Item): Ordering {
  return left.key < right.key ? Less : left.key > right.key ? Greater : Equal
}

function labels(items: List<Item>): List<String> {
  return list.map(over: items, transform: (item: Item) => item.label)
}

export function main(): Int {
  let five = [Item(key: 1, label: "a"), Item(key: 1, label: "b"), Item(key: 1, label: "c"), Item(key: 1, label: "d"), Item(key: 0, label: "e")]
  if (labels(items: list.sort(over: five, by: byKey)) != ["e", "a", "b", "c", "d"]) { return 1 }
  let mixed = [Item(key: 2, label: "p"), Item(key: 1, label: "q"), Item(key: 2, label: "r"), Item(key: 1, label: "s"), Item(key: 2, label: "t"), Item(key: 0, label: "u"), Item(key: 1, label: "v")]
  if (labels(items: list.sort(over: mixed, by: byKey)) != ["u", "q", "s", "v", "p", "r", "t"]) { return 2 }
  return 0
}
