// The native `uno:dict` and `uno:json_value` kernels must agree with the Uno
// bodies they replace. The cases follow the branches of the kernels: every way a
// list can store its entries, few and many keys, and each JSON failure.

import "uno:dict" as dict
import { type Dict, type Entry, Entry } from "uno:dict"
import "uno:json_value" as json
import { type Value, JsonArray, JsonFloat, JsonInt, JsonNull, JsonObject, JsonString } from "uno:json_value"
import "uno:list" as list
import "uno:string" as string
import "uno:log"

type TestFailure = TestFailure(message: String)

type Check = Check(actual: String, expected: String)

function checks(): Result<Int, TestFailure> {
  try requireAll(checks: dictChecks())
  try requireAll(checks: parseChecks())
  try requireAll(checks: scanLimitChecks())
  try requireAll(checks: writeChecks())
  return Ok(0)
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

test "dict updates preserve order in every list representation" {
  return requireAll(checks: dictChecks())
}

test "json parsing reports exact values, paths and messages" {
  return requireAll(checks: parseChecks())
}

test "json object scanning stops at the input limit" {
  return requireAll(checks: scanLimitChecks())
}

test "json writing escapes, formats and limits" {
  return requireAll(checks: writeChecks())
}

function requireAll(checks: List<Check>): Result<void, TestFailure> {
  return Ok(match checks {
    [] => void,
    [check, ...rest] => {
      if (check.actual != check.expected) {
        try Err(TestFailure(message: "expected " + check.expected + ", found " + check.actual))
      }
      produce try requireAll(checks: rest)
    },
  })
}

function dictChecks(): List<Check> {
  let many = table(entries: numbered(count: 40, onto: []))
  let appended = grown(from: 0, to: 12, into: dict.empty())
  let prepended = table(entries: list.prepend(item: Entry(key: "first", value: 0), onto: dict.toList(dict: appended)))
  let viewed = match dict.toList(dict: many) {
    [_, _, ...rest] => table(entries: rest),
    _ => many,
  }
  let literal = { "b": 1, "a": 2 }
  return [
    Check(actual: shown(of: dict.insert(dict: dict.remove(dict: appended, key: "k3"), key: "k3", value: 9)), expected: "k0=0 k1=1 k2=2 k4=4 k5=5 k6=6 k7=7 k8=8 k9=9 k10=10 k11=11 k3=9"),
    Check(actual: shown(of: dict.insert(dict: appended, key: "k3", value: 9)), expected: "k0=0 k1=1 k2=2 k3=9 k4=4 k5=5 k6=6 k7=7 k8=8 k9=9 k10=10 k11=11"),
    Check(actual: shown(of: dict.remove(dict: prepended, key: "first")), expected: shown(of: appended)),
    Check(actual: inspect(dict.get(dict: prepended, key: "k11")), expected: "Some(11)"),
    Check(actual: inspect(dict.has(dict: viewed, key: "k1")) + inspect(dict.get(dict: viewed, key: "k2")), expected: "falseSome(2)"),
    Check(actual: inspect(dict.get(dict: many, key: "k39")) + inspect(dict.get(dict: many, key: "k40")), expected: "Some(39)None"),
    Check(actual: inspect(dict.remove(dict: many, key: "absent") == many), expected: "true"),
    Check(actual: inspect(dict.from(entries: dict.toList(dict: many)) == Ok(many)), expected: "true"),
    Check(actual: shown(of: dict.insert(dict: literal, key: "b", value: 3)), expected: "b=3 a=2"),
    Check(actual: shown(of: dict.remove(dict: literal, key: "absent")), expected: "b=1 a=2"),
    Check(actual: shown(of: dict.remove(dict: { "only": 1 }, key: "only")), expected: ""),
  ]
}

function table(entries: List<Entry<String, Int>>): Dict<String, Int> {
  return match dict.from(entries: entries) { Ok(value) => value, Err(_) => dict.empty() }
}

function numbered(count: Int, onto: List<Entry<String, Int>>): List<Entry<String, Int>> {
  if (count == 0) {
    return onto
  }
  let index = plus(left: count, right: -1)
  return numbered(count: index, onto: list.prepend(item: Entry(key: "k" + inspect(index), value: index), onto: onto))
}

function grown(from: Int, to: Int, into: Dict<String, Int>): Dict<String, Int> {
  return from == to
    ? into
    : grown(from: plus(left: from, right: 1), to: to, into: dict.insert(dict: into, key: "k" + inspect(from), value: from))
}

function shown(of: Dict<String, Int>): String {
  return string.join(
    items: list.map(over: dict.toList(dict: of), transform: (entry: Entry<String, Int>) => entry.key + "=" + inspect(entry.value)),
    separator: " ",
  )
}

function parseChecks(): List<Check> {
  let members = string.join(
    items: list.map(over: numbered(count: 20, onto: []), transform: (entry: Entry<String, Int>) => "\"" + entry.key + "\":" + inspect(entry.value)),
    separator: ",",
  )
  return [
    Check(actual: outcome(source: "{" + members + "}"), expected: "{" + members + "}"),
    Check(actual: outcome(source: "{\"o\":[{" + members + ",\"k17\":0}]}"), expected: "o[0].k17: duplicate field"),
    Check(actual: outcome(source: "{\"a\":1,\"\\u0061\":2}"), expected: "a: duplicate field"),
    Check(actual: outcome(source: "{\"a\" 1}"), expected: "a: expected ':'"),
    Check(actual: outcome(source: "{\"a\":[1,]}"), expected: "a[1]: expected json value"),
    Check(actual: outcome(source: "[[1 2]]"), expected: "[0]: expected ',' or ']'"),
    Check(actual: outcome(source: "{\"a\":1,}"), expected: ": expected string"),
    Check(actual: outcome(source: "{\"a\":1 2"), expected: ": expected ',' or '}'"),
    Check(actual: outcome(source: "[tru]"), expected: "[0]: invalid json value"),
    Check(actual: outcome(source: "1 2"), expected: ": trailing characters after json value"),
    Check(actual: outcome(source: ""), expected: ": expected json value"),
    Check(actual: outcome(source: "\"\\uD83D\\uDE03\\u00e9\\/\""), expected: "\"😃é/\""),
    Check(actual: outcome(source: "\"\\uD83D\""), expected: ": missing low surrogate after unicode escape"),
    Check(actual: outcome(source: "\"\\uD83D\\u0041\""), expected: ": invalid low surrogate in unicode escape"),
    Check(actual: outcome(source: "\"\\uDE03\""), expected: ": unexpected low surrogate in unicode escape"),
    Check(actual: outcome(source: "\"\\u12g4\""), expected: ": invalid unicode escape"),
    Check(actual: outcome(source: "\"\\x\""), expected: ": invalid string escape"),
    Check(actual: outcome(source: "\"\\n\\"), expected: ": unterminated string escape"),
    Check(actual: outcome(source: "\"abc"), expected: ": unterminated string"),
    Check(actual: outcome(source: "\"a\tb\""), expected: ": unescaped control character in string"),
    Check(actual: outcome(source: "[01]"), expected: "[0]: invalid json number"),
    Check(actual: outcome(source: "[-]"), expected: "[0]: invalid json number"),
    Check(actual: outcome(source: "[1.e1]"), expected: "[0]: invalid json number"),
    Check(actual: outcome(source: "1e400"), expected: ": invalid json number"),
    Check(actual: numberKind(source: "-9007199254740991"), expected: "int -9007199254740991"),
    Check(actual: numberKind(source: "9007199254740992"), expected: "float 9007199254740992"),
    Check(actual: numberKind(source: "1.0"), expected: "float 1"),
    Check(actual: numberKind(source: "-0"), expected: "int 0"),
  ]
}

function outcome(source: String): String {
  return match json.parse(source: source) {
    Ok(value) => written(value: value),
    Err(error) => error.path + ": " + error.message,
  }
}

function numberKind(source: String): String {
  return match json.parse(source: source) {
    Ok(JsonInt(value)) => "int " + written(value: JsonInt(value)),
    Ok(JsonFloat(value)) => "float " + written(value: JsonFloat(value)),
    Ok(_) => "not a number",
    Err(error) => error.message,
  }
}

/// json_object_scan.uno covers everything but the size limit on every target.
function scanLimitChecks(): List<Check> {
  let longest = match string.repeat(of: "x", count: 67108856) {
    Ok(text) => "{\"a\":\"" + text + "\"}",
    Err(_) => "",
  }
  return [
    Check(actual: scannedLength(source: longest), expected: "67108858"),
    Check(actual: scannedLength(source: longest + " "), expected: "None"),
  ]
}

function scannedLength(source: String): String {
  return match json.scanObjectOrdered(source: source, expectedKeys: ["a"]) {
    Some([value]) => inspect(string.utf8ByteLength(of: value)),
    _ => "None",
  }
}

function writeChecks(): List<Check> {
  return [
    Check(actual: written(value: JsonString("\"\\\u{8}\u{c}\n\u{d}\t\u{0}\u{1f}\u{7f}é")), expected: "\"\\\"\\\\\\b\\f\\n\\r\\t\\u0000\\u001f\u{7f}é\""),
    Check(actual: written(value: JsonArray([
      JsonFloat(0.1), JsonFloat(-0.0), JsonFloat(1e-6), JsonFloat(1e-7), JsonFloat(1e20), JsonFloat(1e21),
      JsonFloat(-123.456), JsonFloat(0.30000000000000004), JsonFloat(5e-324), JsonFloat(1.7976931348623157e308),
    ])), expected: "[0.1,0,0.000001,1e-7,100000000000000000000,1e+21,-123.456,0.30000000000000004,5e-324,1.7976931348623157e+308]"),
    Check(actual: written(value: JsonObject({ "n": unsafeInt() })), expected: "n: invalid JsonInt"),
    Check(actual: written(value: JsonObject({ "": JsonArray([]), "x": JsonNull })), expected: "{\"\":[],\"x\":null}"),
    Check(actual: quotes(text: "é\n", room: 5), expected: "None"),
    Check(actual: quotes(text: "é\n", room: 6), expected: "\"é\\n\""),
    Check(actual: quotes(text: "", room: -1), expected: "None"),
  ]
}

function unsafeInt(): Value {
  return JsonInt(plus(left: 9007199254740991, right: 1))
}

function written(value: Value): String {
  return match json.stringify(value: value) {
    Ok(text) => text,
    Err(error) => error.path + ": " + error.message,
  }
}

function quotes(text: String, room: Int): String {
  return match json.quoted(text: text, room: room) {
    Some(literal) => literal,
    None => "None",
  }
}

function plus(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => left,
  }
}
