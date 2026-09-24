import "uno:json_value" as json
import "uno:dict" as dict
import "uno:log"
import "uno:result"
import { JsonArray, JsonBool, JsonInt, JsonObject } from "uno:json_value"

export function main(): Int {
  let raw = "[1, 2, 3, true]"
  return match json.parse(source: raw) {
    Ok(v) => {
      let text = match json.stringify(value: v) {
        Ok(found) => found,
        Err(e) => panic("json stringify failed: " + inspect(e)),
      }
      if (!(text == "[1,2,3,true]")) {
        panic("assertion failed")
      }

      match v {
        JsonArray([_, _, _, JsonBool(true)]) => void,
        _ => panic("json list shape mismatch"),
      }
      let objectValue = match json.parse(source: "{\"first\":1,\"second\":true}") {
        Ok(found) => found,
        Err(e) => panic("json object parse failed: " + inspect(e)),
      }
      match objectValue {
        JsonObject(members) => match dict.toList(dict: members) {
          [first, second] => {
            if (!(first.key == "first" && second.key == "second")) {
              panic("json object key order changed")
            }

            match first.value | JsonInt(1) => void | _ => panic("integer changed")
            match second.value | JsonBool(true) => void | _ => panic("boolean changed")
          },
          _ => panic("json object member shape mismatch"),
        },
        _ => panic("json object projection failed"),
      }
      match json.parse(source: "{}") {
        Ok(JsonObject(emptyMembers)) => match dict.toList(dict: emptyMembers) {
          [] => void,
          _ => panic("empty json object gained members"),
        },
        _ => panic("empty json object was not recognized"),
      }
      match v | JsonObject(_) => panic("array accepted as object") | _ => void

      produce 0
    },
    Err(e) => panic("json parse failed: " + inspect(e)),
  }
}
