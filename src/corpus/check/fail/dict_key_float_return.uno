import "uno:dict" as dict
import { type Dict, Entry } from "uno:dict"

function size<K, V>(d: Dict<K, V>): Int {
  return match dict.length(of: d) | Ok(n) => n | Err(_) => 0
}

function build(key: Float): Dict<Float, Int> {
  return dict.from(entries: [Entry(key, value: 1)])
}

export function main(): Int {
  return size(d: build(key: 1.5))
}
