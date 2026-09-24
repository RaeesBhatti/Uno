import "uno:json_value" as json
import { JsonFloat, JsonInt } from "uno:json_value"

export function main(): Int {
  let unicode = match json.parse(source: "[\"é\",true,{\"雪\":\"値\"}]") {
    Ok(value) => match json.stringify(value) | Ok("[\"é\",true,{\"雪\":\"値\"}]") => 1 | _ => 0,
    Err(_) => 0,
  }
  let escaped = match json.parse(source: "{\"text\":\"\\b\\f\\n\\r\\t\\uD83D\\uDE03\"}") {
    Ok(value) => match json.stringify(value) | Ok("{\"text\":\"\\b\\f\\n\\r\\t😃\"}") => 1 | _ => 0,
    Err(_) => 0,
  }
  let integerBoundary = match json.parse(source: "9007199254740991") {
    Ok(JsonInt(9007199254740991)) => 1,
    Ok(_) => 0,
    Err(_) => 0,
  }
  let unsafeInteger = match json.parse(source: "9007199254740992") | Ok(JsonFloat(_)) => 1 | Ok(_) => 0 | Err(_) => 0
  let fractionalZero = match json.parse(source: "1e-4000") | Ok(JsonFloat(_)) => 1 | Ok(_) => 0 | Err(_) => 0
  let overflowRejected = match json.parse(source: "1e400") {
    Err(error) => error.path == "" && error.message == "invalid json number" ? 1 : 0,
    Ok(_) => 0,
  }
  let duplicateRejected = match json.parse(source: "{\"outer\":{\"x\":1,\"x\":2}}") {
    Err(error) => error.path == "outer.x" && error.message == "duplicate field" ? 1 : 0,
    Ok(_) => 0,
  }
  let arrayCommaRejected = match json.parse(source: "[1,]") | Err(_) => 1 | Ok(_) => 0
  let objectCommaRejected = match json.parse(source: "{\"a\":1,}") | Err(_) => 1 | Ok(_) => 0
  let depth256 = match 256 |> nestedEmpty |> json.parse {
    Ok(value) => match json.stringify(value) | Ok(_) => 1 | Err(_) => 0,
    Err(_) => 0,
  }
  let depth257 = match 257 |> nestedEmpty |> json.parse {
    Err(error) => error.message == "JSON nesting limit exceeded" ? 1 : 0,
    Ok(_) => 0,
  }
  let scalarDepth256 = match 256 |> nestedScalar |> json.parse {
    Ok(value) => match json.stringify(value) | Ok(_) => 1 | Err(_) => 0,
    Err(_) => 0,
  }
  let scalarDepth257 = match 257 |> nestedScalar |> json.parse {
    Err(error) => error.message == "JSON nesting limit exceeded" ? 1 : 0,
    Ok(_) => 0,
  }

  return unicode == 1 && escaped == 1 && integerBoundary == 1 && unsafeInteger == 1 && fractionalZero == 1 && overflowRejected == 1 && duplicateRejected == 1 && arrayCommaRejected == 1 && objectCommaRejected == 1 && depth256 == 1 && depth257 == 1 && scalarDepth256 == 1 && scalarDepth257 == 1 ? 42 : 1
}

function nestedScalar(remaining: Int): String {
  if (remaining <= 0) {
    return "0"
  }

  return "[" + nestedScalar(remaining: match remaining - 1 | Ok(value) => value | Err(_) => 0) + "]"
}

function nestedEmpty(remaining: Int): String {
  if (remaining <= 1) {
    return "[]"
  }

  return "[" + nestedEmpty(remaining: match remaining - 1 | Ok(value) => value | Err(_) => 1) + "]"
}
