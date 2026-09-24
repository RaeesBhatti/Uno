// POSIX codegen regression for exhaustive dynamic JSON values.
import "uno:json_value" as json
import { type Value, JsonArray, JsonInt, JsonObject, JsonString } from "uno:json_value"
import "uno:dict" as dict
import "uno:list" as list
import "posix:io"

export function main(): Int {
  return match json.parse(
    source: "{\"method\":\"initialize\",\"id\":7,\"items\":[1],\"text\":\"\\u03bb\\ud83d\\ude80\"}",
  ) {
    Err(_) => 1,
    Ok(root) => match member(root: root, key: "method") {
      Some(JsonString("initialize")) => validateFields(root: root),
      Some(_) => 4,
      None => 2,
    },
  }
}

function member(root: Value, key: String): Option<Value> {
  return match root {
    JsonObject(fields) => dict.get(dict: fields, key: key),
    _ => None,
  }
}

function validateFields(root: Value): Int {
  return match member(root: root, key: "id") {
    Some(JsonInt(7)) => match member(root: root, key: "items") {
      Some(JsonArray(items)) => match list.length(of: items) {
        Ok(1) => validateUnicode(root: root),
        _ => 9,
      },
      _ => 8,
    },
    _ => 6,
  }
}

function validateUnicode(root: Value): Int {
  return match member(root: root, key: "text") {
    Some(JsonString("λ🚀")) => match json.parse(source: "\"\\ud800\"") {
      Err(_) => {
        io.print(message: "dynamic json and unicode: ok")
        produce 0
      },
      Ok(_) => 12,
    },
    _ => 11,
  }
}
