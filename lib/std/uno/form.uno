// uno:form — application/x-www-form-urlencoded component codec (pure Uno).
// Decode: '+' → space, then %HH. Encode: encodeURIComponent-style (space as %20).

import "uno:string"
import "uno:int"
import "uno:bytes"
import "uno:list"
import "file:./url/percent.uno" as percent

export type FormError = FormError(message: String)

/// Decode one form-urlencoded component (e.g. value after '=').
export function decodeComponent(s: String): String {
  return decodeGo(s: s, i: 0, acc: "")
}

/// Decode a form component as UTF-8 and reject malformed percent escapes.
/// Request boundaries should use this operation; `decodeComponent` remains a
/// permissive compatibility helper for existing callers.
export function decodeComponentStrict(s: String): Result<String, FormError> {
  return match decodeBytes(s: s, i: 0, reverse: []) {
    Err(error) => Err(error),
    Ok(reverse) => match bytes.toUtf8(of: bytes.fromIntList(of: list.reverse(of: reverse))) {
      None => Err(FormError(message: "percent escapes are not valid UTF-8")),
      Some(value) => Ok(value),
    },
  }
}

function decodeBytes(
  s: String,
  i: Int,
  reverse: List<Int>,
): Result<List<Int>, FormError> {
  let len = string.length(of: s)
  if (i >= len) {
    return Ok(reverse)
  }
  let next = try formIndex(result: i + 1)
  let ch = string.slice(of: s, from: i, to: next)
  if (ch == "+") {
    return decodeBytes(s: s, i: next, reverse: list.prepend(item: 32, onto: reverse))
  }
  if (ch == "%") {
    let after = try formIndex(result: i + 3)
    if (after > len) {
      return Err(FormError(message: "incomplete percent escape"))
    }
    let firstAt = try formIndex(result: i + 1)
    let secondAt = try formIndex(result: i + 2)
    let first = string.slice(of: s, from: firstAt, to: secondAt)
    let second = string.slice(of: s, from: secondAt, to: after)
    return match percent.hexDigitValue(ch: first) {
      None => Err(FormError(message: "invalid percent escape")),
      Some(high) => match percent.hexDigitValue(ch: second) {
        None => Err(FormError(message: "invalid percent escape")),
        Some(low) => {
          let scaled = try formIndex(result: high * 16)
          let byte = try formIndex(result: scaled + low)
          produce decodeBytes(
            s: s,
            i: after,
            reverse: list.prepend(item: byte, onto: reverse),
          )
        },
      },
    }
  }
  let encoded = bytes.toIntList(of: bytes.fromUtf8(of: ch))
  return decodeBytes(
    s: s,
    i: next,
    reverse: prependForwardToReverse(values: encoded, reverse: reverse),
  )
}

function formIndex(result: Result<Int, ArithError>): Result<Int, FormError> {
  return match result {
    Err(_) => Err(FormError(message: "form component index overflow")),
    Ok(value) => Ok(value),
  }
}

function prependForwardToReverse(values: List<Int>, reverse: List<Int>): List<Int> {
  return match values {
    [] => reverse,
    [value, ...rest] => prependForwardToReverse(
      values: rest,
      reverse: list.prepend(item: value, onto: reverse),
    ),
  }
}

/// Encode one form-urlencoded component (encodeURIComponent-style).
export function encodeComponent(s: String): String {
  return match encodeGo(s: s, i: 0, acc: "") {
    Ok(v) => v,
    Err(_) => s,
  }
}

function decodeGo(s: String, i: Int, acc: String): String {
  let len = string.length(of: s)
  if (i >= len) {
    return acc
  }
  let next = match i + 1 | Ok(v) => v | Err(_) => len
  let ch = string.slice(of: s, from: i, to: next)
  if (ch == "+") {
    return decodeGo(s: s, i: next, acc: acc + " ")
  }
  if (ch == "%") {
    let i3 = match i + 3 | Ok(v) => v | Err(_) => len
    if (i3 > len) {
      return decodeGo(s: s, i: next, acc: acc + ch)
    }
    let hex = string.slice(of: s, from: i, to: i3)
    return match percent.percentDecode(input: hex) {
      Ok(decoded) => decodeGo(s: s, i: i3, acc: acc + decoded),
      Err(_) => decodeGo(s: s, i: next, acc: acc + ch),
    }
  }
  return decodeGo(s: s, i: next, acc: acc + ch)
}

function encodeGo(s: String, i: Int, acc: String): Result<String, ArithError> {
  let len = string.length(of: s)
  if (i >= len) {
    return Ok(acc)
  }
  let next = try i + 1
  let ch = string.slice(of: s, from: i, to: next)
  let piece = try encodeChar(ch: ch)
  return encodeGo(s: s, i: next, acc: acc + piece)
}

/// Unreserved: ALPHA / DIGIT / -_.!~*'()  (encodeURIComponent)
function encodeChar(ch: String): Result<String, ArithError> {
  if (isUnreserved(ch: ch) == 1) {
    return Ok(ch)
  }
  return match percent.asciiCharToByte(ch) {
    Some(b) => encodeByte(byte: b),
    None => Ok(ch),
  }
}

function isUnreserved(ch: String): Int {
  return match ch {
    "A" => 1,
    "B" => 1,
    "C" => 1,
    "D" => 1,
    "E" => 1,
    "F" => 1,
    "G" => 1,
    "H" => 1,
    "I" => 1,
    "J" => 1,
    "K" => 1,
    "L" => 1,
    "M" => 1,
    "N" => 1,
    "O" => 1,
    "P" => 1,
    "Q" => 1,
    "R" => 1,
    "S" => 1,
    "T" => 1,
    "U" => 1,
    "V" => 1,
    "W" => 1,
    "X" => 1,
    "Y" => 1,
    "Z" => 1,
    "a" => 1,
    "b" => 1,
    "c" => 1,
    "d" => 1,
    "e" => 1,
    "f" => 1,
    "g" => 1,
    "h" => 1,
    "i" => 1,
    "j" => 1,
    "k" => 1,
    "l" => 1,
    "m" => 1,
    "n" => 1,
    "o" => 1,
    "p" => 1,
    "q" => 1,
    "r" => 1,
    "s" => 1,
    "t" => 1,
    "u" => 1,
    "v" => 1,
    "w" => 1,
    "x" => 1,
    "y" => 1,
    "z" => 1,
    "0" => 1,
    "1" => 1,
    "2" => 1,
    "3" => 1,
    "4" => 1,
    "5" => 1,
    "6" => 1,
    "7" => 1,
    "8" => 1,
    "9" => 1,
    "-" => 1,
    "_" => 1,
    "." => 1,
    "!" => 1,
    "~" => 1,
    "*" => 1,
    "'" => 1,
    "(" => 1,
    ")" => 1,
    _ => 0,
  }
}

function encodeByte(byte: Int): Result<String, ArithError> {
  let hi = try byte / 16
  let lo = try byte % 16
  return Ok("%" + nibbleHex(n: hi) + nibbleHex(n: lo))
}

function nibbleHex(n: Int): String {
  return match n {
    0 => "0",
    1 => "1",
    2 => "2",
    3 => "3",
    4 => "4",
    5 => "5",
    6 => "6",
    7 => "7",
    8 => "8",
    9 => "9",
    10 => "A",
    11 => "B",
    12 => "C",
    13 => "D",
    14 => "E",
    15 => "F",
    _ => "0",
  }
}
