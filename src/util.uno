// Shared helpers for the self-hosted Uno compiler.

import "uno:string"
import "uno:int"
import { type ParseError } from "uno:int"
import "uno:list"
import { type Ordering, Less, Equal, Greater } from "uno:core"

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
  if (ch == "0" || ch == "1" || ch == "2" || ch == "3" || ch == "4"
    || ch == "5" || ch == "6" || ch == "7" || ch == "8" || ch == "9") {
    return Yes
  } else {
    return No
  }
}

export function isHex(ch: String): Pred {
  if (isDigit(ch) == Yes) {
    return Yes
  } else if (ch == "a" || ch == "b" || ch == "c" || ch == "d" || ch == "e" || ch == "f"
    || ch == "A" || ch == "B" || ch == "C" || ch == "D" || ch == "E" || ch == "F") {
    return Yes
  } else {
    return No
  }
}

function inRange(ch: String, lo: String, hi: String): Pred {
  if (string.compare(left: ch, right: lo) != Less
    && string.compare(left: ch, right: hi) != Greater) {
    return Yes
  } else {
    return No
  }
}

export function isAlpha(ch: String): Pred {
  if (inRange(ch: ch, lo: "a", hi: "z") == Yes) {
    return Yes
  } else if (inRange(ch: ch, lo: "A", hi: "Z") == Yes) {
    return Yes
  } else {
    return No
  }
}

export function isIdentStart(ch: String): Pred {
  if (isAlpha(ch) == Yes) {
    return Yes
  } else if (ch == "_") {
    return Yes
  } else {
    return No
  }
}

export function isIdentContinue(ch: String): Pred {
  if (isIdentStart(ch) == Yes) {
    return Yes
  } else if (isDigit(ch) == Yes) {
    return Yes
  } else {
    return No
  }
}

export function isWhitespace(ch: String): Pred {
  if (ch == " " || ch == "\t") {
    return Yes
  } else {
    return No
  }
}

export function isUpperIdent(name: String): Pred {
  return inRange(ch: charAt(s: name, i: 0), lo: "A", hi: "Z")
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
  let n = string.length(of: s)
  let m = string.length(of: needle)
  if (m == 0) {
    return Yes
  } else if (m > n) {
    return No
  } else {
    return containsAt(s: s, needle: needle, i: 0, limit: match n - m {
      Ok(v) => v,
      Err(_) => 0,
    })
  }
}

function containsAt(s: String, needle: String, i: Int, limit: Int): Pred {
  let m = string.length(of: needle)
  let end = match i + m { Ok(v) => v, Err(_) => i }
  if (string.slice(of: s, from: i, to: end) == needle) {
    return Yes
  } else if (!(i < limit)) {
    return No
  } else {
    return containsAt(
      s: s,
      needle: needle,
      i: match i + 1 { Ok(v) => v, Err(_) => limit },
      limit: limit,
    )
  }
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
