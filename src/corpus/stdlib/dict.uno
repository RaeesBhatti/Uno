import "uno:dict"
import { Entry } from "uno:dict"
import { Keep, Drop } from "uno:core"

export function main(): Int {
  let seeded = { "seed": 1 }
  let d0 = dict.insert(dict: seeded, key: "seed", value: 2)
  let d1 = dict.insert(dict: d0, key: "a", value: 41)
  let d2 = dict.map(over: d1, transform: (key: String, value: Int) => key == "a" ? increment(value) : value)
  let d3 = dict.filter(over: d2, where: (value: Int) => value == 42 ? Keep : Drop)

  return match dict.length(of: d3) {
    Ok(1) => match dict.get(dict: d3, key: "a") | Some(value) => value | None => 0,
    Ok(_) => 0,
    Err(_) => 0,
  }
}

function increment(value: Int): Int {
  return match value + 1 | Ok(next) => next | Err(_) => value
}
