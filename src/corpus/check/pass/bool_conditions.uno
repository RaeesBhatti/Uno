// Where a Bool stays legal: conditions, operators, guards, local bindings, and
// the JSON wire value.
import "uno:json_value" as jsonValue
import { type Value, JsonBool } from "uno:json_value"
import "uno:list" as list
import { Keep, Drop } from "uno:core"

type Mode =
  | On
  | Off

function describe(mode: Mode, count: Int): Int {
  let positive = count > 0
  let both: Bool = positive && mode == On
  if (!both || count == 7) {
    return 0
  }
  return match count {
    n if n >= 3 && positive => 3,
    _ => mode == On ? 1 : 2,
  }
}

function wire(mode: Mode): Value {
  return JsonBool(mode == On)
}

export function main(): Int {
  let kept = list.filter(over: [1, 2, 3], where: (item: Int) => item > 1 ? Keep : Drop)
  let text = match jsonValue.stringify(value: wire(mode: On)) | Ok(value) => value | Err(_) => ""
  let truth = JsonBool(true) == wire(mode: On)
  return if (kept == [2, 3] && text == "true" && truth) { produce describe(mode: On, count: 1) } else { produce 0 }
}
