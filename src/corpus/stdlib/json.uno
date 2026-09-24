import "uno:json_value" as json
import { JsonInt } from "uno:json_value"

export function main(): Int {
  return match json.stringify(value: JsonInt(42)) {
    Err(_) => 0,
    Ok(text) => match json.parse(source: text) | Ok(JsonInt(42)) => 42 | _ => 0,
  }
}
