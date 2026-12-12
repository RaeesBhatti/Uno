import "uno:dict" as dict
import { type Dict, Entry } from "uno:dict"

function size<K, V>(d: Dict<K, V>): Int {
  return match dict.length(of: d) | Ok(n) => n | Err(_) => 0
}

type Index<K> =
  | Index(d: Dict<K, Int>)

function index<K>(item: K): Index<K> {
  return Index(d: dict.from(entries: [Entry(key: item, value: 1)]))
}

export function main(): Int {
  let annotated: Index<Float> = index(item: 3.5)
  return size(d: annotated.d)
}
