import "uno:dict"
import { DuplicateKey, Entry } from "uno:dict"
import "uno:list"
// `dict.from` keeps every entry of a list and refuses a repeated key.
export function main(): Int {
  let d1 = dict.insert(dict: dict.empty(), key: "a", value: 41)
  let ents = dict.toList(dict: d1)
  if (dict.from(entries: list.append(item: Entry(key: "a", value: 1), onto: ents)) != Err(DuplicateKey)) {
    return 1
  }
  return match dict.from(entries: ents) {
    Err(_) => 0,
    Ok(d2) => match dict.get(dict: d2, key: "a") {
      Some(v) => match v + 1 {
        Ok(n) => n,
        Err(_) => 0,
      },
      None => 0,
    },
  }
}
