import "uno:dict" as dict
import { type Dict, Entry } from "uno:dict"

function size<K, V>(d: Dict<K, V>): Int {
  return match dict.length(of: d) | Ok(n) => n | Err(_) => 0
}

function total(d: Dict<I32, String>): Int {
  return size(d)
}

export function main(): Int {
  return total(d: dict.from(entries: []))
}
