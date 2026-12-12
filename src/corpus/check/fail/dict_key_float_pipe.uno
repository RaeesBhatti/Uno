import "uno:dict" as dict
import { type Dict, Entry } from "uno:dict"

function size<K, V>(d: Dict<K, V>): Int {
  return match dict.length(of: d) | Ok(n) => n | Err(_) => 0
}

export function main(): Int {
  let d = [Entry(key: 1.5, value: "a")] |> dict.from
  return size(d)
}
