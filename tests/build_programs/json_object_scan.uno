// `json.scanObjectOrdered` must give one answer on every target, and must never
// accept a text that `json.parse` rejects.

import "uno:json_value" as json
import "uno:list" as list
import "uno:string" as string
import "uno:log"

type TestFailure = TestFailure(message: String)

type Case = Case(source: String, keys: List<String>, expected: Option<List<String>>)

function checks(): Result<Int, TestFailure> {
  try requireAll(cases: matches())
  try requireAll(cases: layoutMisses())
  try requireAll(cases: invalidValues())
  try requireAll(cases: depthLimits())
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

test "scanObjectOrdered returns the text of each value in order" {
  return requireAll(cases: matches())
}

test "scanObjectOrdered returns None for any other layout" {
  return requireAll(cases: layoutMisses())
}

test "scanObjectOrdered returns None for invalid JSON" {
  return requireAll(cases: invalidValues())
}

test "scanObjectOrdered applies the depth limit of parse" {
  return requireAll(cases: depthLimits())
}

function requireAll(cases: List<Case>): Result<void, TestFailure> {
  return Ok(match cases {
    [] => void,
    [case, ...rest] => {
      let found = json.scanObjectOrdered(source: case.source, expectedKeys: case.keys)
      let start = string.slice(of: case.source, from: 0, to: 80)
      if (found != case.expected) {
        try Err(TestFailure(message: "scan of " + start + " found " + string.slice(of: inspect(found), from: 0, to: 200)))
      }
      match json.parse(source: case.source) {
        Err(_) => found == None ? void : try Err(TestFailure(message: "scan accepted invalid JSON " + start)),
        Ok(_) => void,
      }
      produce try requireAll(cases: rest)
    },
  })
}

function one(value: String, expected: Option<List<String>>): Case {
  return Case(source: "{\"a\":" + value + "}", keys: ["a"], expected: expected)
}

function valid(value: String): Case {
  return one(value: value, expected: Some([value]))
}

function invalid(value: String): Case {
  return one(value: value, expected: None)
}

function matches(): List<Case> {
  let wideMembers = members(count: 40)
  return [
    Case(source: "{}", keys: [], expected: Some([])),
    Case(source: " {\n\t} \u{d}\n", keys: [], expected: Some([])),
    Case(source: "{\"id\":7,\"name\":\"n\",\"ok\":true}", keys: ["id", "name", "ok"], expected: Some(["7", "\"n\"", "true"])),
    Case(source: " { \"a\" : [ 1 , 2 ] ,\n\t\"b\"\u{d}: null } ", keys: ["a", "b"], expected: Some(["[ 1 , 2 ]", "null"])),
    Case(source: "{\"\":1,\"é😃\":2,\"a longer key\":3}", keys: ["", "é😃", "a longer key"], expected: Some(["1", "2", "3"])),
    Case(source: "{" + wideMembers + "}", keys: keys(count: 40), expected: Some(string.split(of: copies(of: "1,", count: 39) + "1", separator: ","))),
    valid(value: "\"\""),
    valid(value: "\"é, 😃 and }],: past one word\""),
    valid(value: "\"\\\"\\\\\\/\\b\\f\\n\\r\\t\\u00e9\\uD83D\\uDE03\""),
    valid(value: "\"\\\\ud800\""),
    valid(value: "false"),
    valid(value: "0"),
    valid(value: "-0"),
    valid(value: "-12.50"),
    valid(value: "9007199254740993"),
    valid(value: "0.30000000000000004"),
    valid(value: "1e5"),
    valid(value: "1.5E-400"),
    valid(value: digits(count: 309)),
    valid(value: "[]"),
    valid(value: "{}"),
    valid(value: "[[],{},[{\"b\":[0,\"x\"]}]]"),
    valid(value: "{\"b\":1,\"c\":{\"b\":2,\"c\":3}}"),
    valid(value: "{\"b\":1,\"\\u0062b\":2}"),
    valid(value: "[{" + wideMembers + "}]"),
  ]
}

function layoutMisses(): List<Case> {
  let two = "{\"a\":1,\"b\":2}"
  return [
    Case(source: two, keys: ["b", "a"], expected: None),
    Case(source: two, keys: ["a"], expected: None),
    Case(source: two, keys: [], expected: None),
    Case(source: two, keys: ["a", "b", "c"], expected: None),
    Case(source: two, keys: ["a", "bb"], expected: None),
    Case(source: two, keys: ["a\":1,\"b"], expected: None),
    Case(source: "{}", keys: ["a"], expected: None),
    Case(source: "{\"\\u0061\":1}", keys: ["a"], expected: None),
    Case(source: "{\"\\u0061\":1}", keys: ["\\u0061"], expected: None),
    Case(source: "{\"a\\n\":1}", keys: ["a\n"], expected: None),
    Case(source: "[1]", keys: [], expected: None),
    Case(source: "null", keys: [], expected: None),
    Case(source: "\"{}\"", keys: [], expected: None),
  ]
}

function invalidValues(): List<Case> {
  let wideMembers = members(count: 40)
  return [
    Case(source: "", keys: [], expected: None),
    Case(source: "{", keys: [], expected: None),
    Case(source: "{} x", keys: [], expected: None),
    Case(source: "{}}", keys: [], expected: None),
    Case(source: "\u{b}{}", keys: [], expected: None),
    Case(source: "{,}", keys: [], expected: None),
    Case(source: "{\"a\":1", keys: ["a"], expected: None),
    Case(source: "{\"a\":1,}", keys: ["a"], expected: None),
    Case(source: "{,\"a\":1}", keys: ["a"], expected: None),
    Case(source: "{\"a\":1}{", keys: ["a"], expected: None),
    Case(source: "{\"a\" 1}", keys: ["a"], expected: None),
    Case(source: "{\"a\"", keys: ["a"], expected: None),
    Case(source: "{\"a", keys: ["a"], expected: None),
    Case(source: "{a:1}", keys: ["a"], expected: None),
    Case(source: "{\"a\n\":1}", keys: ["a\n"], expected: None),
    Case(source: "{\"a\":1 \"b\":2}", keys: ["a", "b"], expected: None),
    Case(source: "{\"a\":1,\"a\":2}", keys: ["a", "a"], expected: None),
    Case(source: "{" + wideMembers + ",\"k7\":1}", keys: list.append(item: "k7", onto: keys(count: 40)), expected: None),
    invalid(value: ""),
    invalid(value: "tru"),
    invalid(value: "nulll"),
    invalid(value: "NaN"),
    invalid(value: "01"),
    invalid(value: "-"),
    invalid(value: "+1"),
    invalid(value: ".5"),
    invalid(value: "1."),
    invalid(value: "1.e1"),
    invalid(value: "1e"),
    invalid(value: "1e+"),
    invalid(value: "1e400"),
    invalid(value: "[-1e400]"),
    invalid(value: digits(count: 310)),
    invalid(value: "\""),
    invalid(value: "\"b\tc\""),
    invalid(value: "\"\\"),
    invalid(value: "\"\\x\""),
    invalid(value: "\"\\u12g4\""),
    invalid(value: "\"\\u12\""),
    // Web parses these to strings that are not well formed.
    invalid(value: "\"\\uD83D\""),
    invalid(value: "\"\\uDE03\""),
    invalid(value: "\"\\uD83D\\u0041\""),
    invalid(value: "\"\\uD83D\\n\""),
    invalid(value: "[{\"\\uDE03\\uD83D\":1}]"),
    invalid(value: "["),
    invalid(value: "[1,]"),
    invalid(value: "[1 2]"),
    invalid(value: "[1}"),
    invalid(value: "{\"b\":1]"),
    invalid(value: "{\"b\":1,}"),
    invalid(value: "{\"b\"}"),
    invalid(value: "{\"b\":1,\"b\":2}"),
    invalid(value: "{\"b\":1,\"\\u0062\":2}"),
    invalid(value: "[{" + wideMembers + ",\"k7\":1}]"),
  ]
}

/// The outermost object is one of the 256 containers that `parse` admits.
function depthLimits(): List<Case> {
  let deepest = nested(depth: 255)
  return [
    valid(value: deepest),
    invalid(value: "[" + deepest + "]"),
  ]
}

function nested(depth: Int): String {
  return copies(of: "[", count: depth) + copies(of: "]", count: depth)
}

function digits(count: Int): String {
  return copies(of: "1", count: count)
}

function copies(of: String, count: Int): String {
  return match string.repeat(of: of, count: count) {
    Ok(text) => text,
    Err(_) => "",
  }
}

function members(count: Int): String {
  return string.join(
    items: list.map(over: keys(count: count), transform: (key: String) => "\"" + key + "\":1"),
    separator: ",",
  )
}

function keys(count: Int): List<String> {
  return numbered(from: count, onto: [])
}

function numbered(from: Int, onto: List<String>): List<String> {
  return match from - 1 {
    Ok(index) => index < 0 ? onto : numbered(from: index, onto: list.prepend(item: "k" + inspect(index), onto: onto)),
    Err(_) => onto,
  }
}
