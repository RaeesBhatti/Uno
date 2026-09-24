import "uno:dict"
import { type Dict } from "uno:dict"
// Non-empty dict.from must not ignore entries (was hardcoded empty).
// Build a non-empty entry list via insert+toList so we do not need a bare Entry ctor.
export function main(): Int {
  let d1 = dict.insert(dict: dict.from(entries: []), key: "a", value: 41)
  let ents = dict.toList(dict: d1)
  let d2: Dict<String, Int> = dict.from(entries: ents)
  return match dict.get(dict: d2, key: "a") {
    Some(v) => match v + 1 {
      Ok(n) => n,
      Err(_) => 0,
    },
    None => 0,
  }
}
