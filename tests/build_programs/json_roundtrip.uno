import "uno:json_value" as json
import "uno:dict" as dict
import "uno:log"
import "uno:result"
import { JsonArray, JsonBool, JsonInt, JsonObject } from "uno:json_value"

type TestFailure =
  | TestFailure(message: String)

function checks(): Result<Int, TestFailure> {
  let raw = "[1, 2, 3, true]"
  return Ok(
    match json.parse(source: raw) {
      Ok(v) => {
        let text = match json.stringify(value: v) {
          Ok(found) => found,
          Err(e) => try Err(TestFailure(message: "json stringify failed: " + inspect(e))),
        }
        if (!(text == "[1,2,3,true]")) {
          try Err(TestFailure(message: "assertion failed"))
        }
        match v {
          JsonArray([_, _, _, JsonBool(true)]) => void,
          _ => try Err(TestFailure(message: "json list shape mismatch")),
        }
        let objectValue = match json.parse(source: "{\"first\":1,\"second\":true}") {
          Ok(found) => found,
          Err(e) => try Err(TestFailure(message: "json object parse failed: " + inspect(e))),
        }
        match objectValue {
          JsonObject(members) => match dict.toList(dict: members) {
            [first, second] => {
              if (!(first.key == "first" && second.key == "second")) {
                try Err(TestFailure(message: "json object key order changed"))
              }
              match first.value {
                JsonInt(1) => void,
                _ => try Err(TestFailure(message: "integer changed")),
              }
              match second.value {
                JsonBool(true) => void,
                _ => try Err(TestFailure(message: "boolean changed")),
              }
            },
            _ => try Err(TestFailure(message: "json object member shape mismatch")),
          },
          _ => try Err(TestFailure(message: "json object projection failed")),
        }
        match json.parse(source: "{}") {
          Ok(JsonObject(emptyMembers)) => match dict.toList(dict: emptyMembers) {
            [] => void,
            _ => try Err(TestFailure(message: "empty json object gained members")),
          },
          _ => try Err(TestFailure(message: "empty json object was not recognized")),
        }
        match v {
          JsonObject(_) => try Err(TestFailure(message: "array accepted as object")),
          _ => void,
        }

        produce 0
      },
      Err(e) => try Err(TestFailure(message: "json parse failed: " + inspect(e))),
    },
  )
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}
