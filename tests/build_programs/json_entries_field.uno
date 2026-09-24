import "uno:json_value" as json
import "uno:dict" as dict
import { Entry } from "uno:dict"
import { JsonArray, JsonObject, JsonString } from "uno:json_value"

export function main(): Int {
  let value = JsonObject({ "entries": JsonArray([]), "name": JsonString("value") })
  return match json.stringify(value) | Ok("{\"entries\":[],\"name\":\"value\"}") => 0 | _ => 1
}
