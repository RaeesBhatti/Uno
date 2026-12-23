// Shared helpers for the self-hosted Uno compiler.

import "uno:string"
import "uno:int"
import { type ParseError } from "uno:int"
import "uno:list"

/// Domain yes/no (R-NO-PROP: functions must not return pure Bool).
export type Pred =
  | Yes
  | No

export function predIsYes(p: Pred): Pred {
  return p
}

/// Char at code-point index (empty if out of range).
export function charAt(s: String, i: Int): String {
  if (i < 0) {
    return ""
  } else {
    return match i + 1 {
      Err(_) => "",
      // The native slice clamps both endpoints to the source length, so this
      // produces the same empty result for an out-of-range index without a
      // separate managed length query and comparison on every source byte.
      Ok(next) => string.slice(of: s, from: i, to: next),
    }
  }
}

export function isDigit(ch: String): Pred {
  let b = string.firstUtf8Byte(of: ch)
  return if (b >= 48 && b <= 57) { produce Yes } else { produce No }
}

export function isHex(ch: String): Pred {
  let b = string.firstUtf8Byte(of: ch)
  return if ((b >= 48 && b <= 57) || (b >= 97 && b <= 102) || (b >= 65 && b <= 70)) {
    produce Yes
  } else {
    produce No
  }
}

export function isAlpha(ch: String): Pred {
  let b = string.firstUtf8Byte(of: ch)
  return if ((b >= 97 && b <= 122) || (b >= 65 && b <= 90)) {
    produce Yes
  } else {
    produce No
  }
}

export function isIdentStart(ch: String): Pred {
  let b = string.firstUtf8Byte(of: ch)
  return if ((b >= 97 && b <= 122) || (b >= 65 && b <= 90) || b == 95) {
    produce Yes
  } else {
    produce No
  }
}

export function isIdentContinue(ch: String): Pred {
  let b = string.firstUtf8Byte(of: ch)
  return if ((b >= 97 && b <= 122) || (b >= 65 && b <= 90) || (b >= 48 && b <= 57) || b == 95) {
    produce Yes
  } else {
    produce No
  }
}

/// Whether `path` is `<scheme>:<name>` with a canonical module name: one or more
/// `/`-separated segments of `a-z`, `0-9`, `_` and inner `.`, without the
/// `.uno` suffix. Each module then has exactly one name, on case-insensitive
/// filesystems too, so its types and web artifacts have one identity.
export function hasCanonicalModuleName(path: String, scheme: String): Pred {
  return if (startsWith(s: path, prefix: scheme) == Yes && endsWith(s: path, suffix: ".uno") == No) {
    produce canonicalSegment(path: path, at: string.length(of: scheme), start: string.length(of: scheme))
  } else {
    produce No
  }
}

function canonicalSegment(path: String, at: Int, start: Int): Pred {
  let atEnd = at == string.length(of: path)
  let ch = if (atEnd) { produce "/" } else { produce charAt(s: path, i: at) }
  let next = match at + 1 { Ok(value) => value, Err(_) => panic("module name length overflow") }
  if (ch == "/") {
    return if (at == start) { produce No } else if (atEnd) { produce Yes } else {
      produce canonicalSegment(path: path, at: next, start: next)
    }
  }
  let b = string.firstUtf8Byte(of: ch)
  return if ((b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 95 || (b == 46 && at != start)) {
    produce canonicalSegment(path: path, at: next, start: start)
  } else {
    produce No
  }
}

export function isWhitespace(ch: String): Pred {
  let b = string.firstUtf8Byte(of: ch)
  return if (b == 32 || b == 9) { produce Yes } else { produce No }
}

export function isUpperIdent(name: String): Pred {
  let b = string.firstUtf8Byte(of: name)
  return if (b >= 65 && b <= 90) { produce Yes } else { produce No }
}

export function startsWith(s: String, prefix: String): Pred {
  let n = string.length(of: prefix)
  let m = string.length(of: s)
  if (n > m) {
    return No
  } else if (string.slice(of: s, from: 0, to: n) == prefix) {
    return Yes
  } else {
    return No
  }
}

export function contains(s: String, needle: String): Pred {
  return if (string.contains(of: s, substring: needle)) { produce Yes } else { produce No }
}

export function endsWith(s: String, suffix: String): Pred {
  let n = string.length(of: suffix)
  let m = string.length(of: s)
  if (n > m) {
    return No
  } else {
    // Prefer add-based from: m = from + n ⇒ from = m - n without relying on sub Result arms alone.
    let from = match m - n {
      Ok(v) => v,
      Err(_) => 0,
    }
    let slice = string.slice(of: s, from: from, to: m)
    if (slice == suffix) {
      return Yes
    } else {
      return No
    }
  }
}

export function intToString(n: Int): String {
  return int.toString(of: n)
}

export function parseIntDecimal(s: String): Result<Int, ParseError> {
  return int.fromString(of: s)
}

export function join(parts: List<String>, sep: String): String {
  return joinGo(rest: parts, sep: sep, acc: "", first: Yes)
}

function joinGo(rest: List<String>, sep: String, acc: String, first: Pred): String {
  return match rest {
    [] => acc,
    [h, ...t] => joinGo(
      rest: t,
      sep: sep,
      acc: match first {
        Yes => h,
        No => acc + sep + h,
      },
      first: No,
    ),
  }
}

export function escapeLiteral(s: String): String {
  return escapeGo(rest: s, acc: "")
}

function escapeGo(rest: String, acc: String): String {
  let n = string.length(of: rest)
  if (n == 0) {
    return acc
  } else {
    let ch = charAt(s: rest, i: 0)
    let more = string.slice(of: rest, from: 1, to: n)
    let piece = if (ch == "\\") {
      produce "\\\\"
    } else if (ch == "\"") {
      produce "\\\""
    } else if (ch == "\n") {
      produce "\\n"
    } else if (ch == "\u{D}") {
      // Uno rejects raw carriage returns and has no \r string escape.
      produce "\\u{D}"
    } else if (ch == "\t") {
      produce "\\t"
    } else {
      produce ch
    }
    return escapeGo(rest: more, acc: acc + piece)
  }
}
