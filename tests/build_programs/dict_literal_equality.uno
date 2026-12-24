import "uno:dict" as dict
import { type Dict, Entry } from "uno:dict"
import "uno:json_value" as json
import { JsonInt, JsonObject } from "uno:json_value"
import "uno:log"

type Check = Check(actual: String, expected: String)

export function main(): Int {
  return failures(checks: equalityChecks())
}

function failures(checks: List<Check>): Int {
  return match checks {
    [] => 0,
    [check, ...rest] => {
      if (check.actual != check.expected) {
        log.error(message: "expected " + check.expected + ", found " + check.actual)
      }
      let others = failures(checks: rest)
      produce check.actual == check.expected ? others : 1
    },
  }
}

type Holder = Holder(name: String, table: Dict<String, Int>)

/// A literal is not a second kind of dict: equality, in both directions and inside
/// other values, and inspected text do not tell which way a dict was made.
function equalityChecks(): List<Check> {
  let none: Dict<String, Int> = {}
  let emptied: Dict<String, Int> = dict.empty()
  let literal = { "x": 4 }
  let inserted = dict.insert(dict: dict.empty(), key: "x", value: 4)
  let pair = { "x": 4, "y": 5 }
  let nested = { "outer": { "x": 4 } }
  let nestedBuilt = dict.insert(dict: dict.empty(), key: "outer", value: inserted)
  let listed = { "x": [literal] }
  let listedBuilt = dict.insert(dict: dict.empty(), key: "x", value: [inserted])
  return [
    Check(actual: inspect([none == emptied, emptied == none, none == dict.remove(dict: literal, key: "x")]), expected: "[true, true, true]"),
    Check(actual: inspect([literal == inserted, inserted == literal, literal == { "x": 4 }]), expected: "[true, true, true]"),
    Check(actual: inspect([dict.from(entries: dict.toList(dict: literal)) == Ok(literal), Ok(literal) == dict.from(entries: [Entry(key: "x", value: 4)])]), expected: "[true, true]"),
    Check(actual: inspect([pair == dict.insert(dict: literal, key: "y", value: 5), dict.remove(dict: pair, key: "y") == inserted]), expected: "[true, true]"),
    Check(actual: inspect([nested == nestedBuilt, nestedBuilt == nested, listed == listedBuilt, listedBuilt == listed]), expected: "[true, true, true, true]"),
    Check(actual: inspect([Some(literal) == Some(inserted), Holder(name: "a", table: literal) == Holder(name: "a", table: inserted)]), expected: "[true, true]"),
    Check(actual: inspect([JsonObject({ "a": JsonInt(1) }) == JsonObject(dict.insert(dict: dict.empty(), key: "a", value: JsonInt(1))), json.parse(source: "{\"a\":1}") == Ok(JsonObject({ "a": JsonInt(1) }))]), expected: "[true, true]"),
    Check(actual: inspect([dict.toList(dict: literal) == [Entry(key: "x", value: 4)], dict.toList(dict: literal) == dict.toList(dict: inserted)]), expected: "[true, true]"),
    Check(actual: inspect([literal == none, literal == { "x": 5 }, literal == { "y": 4 }, pair == { "y": 5, "x": 4 }, nested == { "outer": none }]), expected: "[false, false, false, false, false]"),
    Check(actual: inspect(literal) + inspect(none) + inspect(nested), expected: inspect(inserted) + inspect(emptied) + inspect(nestedBuilt)),
  ]
}
