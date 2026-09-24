// Host ADT + parse / serialize (WHATWG URL §3 subset).
// Domain: ASCII lowercase only (no IDNA/UTS46). Non-ASCII domain → failure.
// IPv4: decimal dotted form (and ends-in-a-number style via last label).
// IPv6: simplified piece parser (hex pieces + :: compression); IPv4-tail deferred.
//
// No pure-proposition returns: scans return Option errors / parsed structure;
// HostParseMode selects domain vs opaque algorithms (not a Yes|No flag).

import "uno:string"
import "uno:int"
import "uno:list"
import "uno:option"
import "uno:result"
import "file:./percent.uno"
import { EncodeC0 } from "file:./percent.uno"

/// Map arithmetic failures onto host parse errors (used with `result.mapErr`).
function toHostInvalid(error: ArithError): HostError {
  return match error {
    Overflow => HostOverflow,
    DivisionByZero => HostDivisionByZero,
  }
}

export type Host =
  | Domain(String)
  | Ipv4(Int)
  | Ipv6(String)
  | Opaque(String)
  | Empty

export type HostError =
  | HostEmpty
  | HostInvalid
  | HostIpv6Unclosed
  | HostForbiddenCodePoint
  | HostOverflow
  | HostDivisionByZero

/// Selects host-parse algorithm: special-scheme domain/IPv4/IPv6 vs opaque-host.
export type HostParseMode =
  | DomainMode
  | OpaqueMode

/// Host parser. DomainMode → domain/IPv4/IPv6; OpaqueMode → opaque-host rules.
export function parse(input: String, mode: HostParseMode): Result<Host, HostError> {
  if (string.length(of: input) == 0) {
    return match mode | OpaqueMode => Ok(Empty) | DomainMode => Err(HostEmpty)
  }

  let first = string.slice(of: input, from: 0, to: 1)
  if (first == "[") {
    return parseBracketedIpv6(input)
  }

  return match mode {
    OpaqueMode => parseOpaque(input),
    DomainMode => parseDomainOrIpv4(input),
  }
}

function parseBracketedIpv6(input: String): Result<Host, HostError> {
  let len = string.length(of: input)
  let lastIdx = try len - 1 |> result.mapErr(to: toHostInvalid)
  let last = string.slice(of: input, from: lastIdx, to: len)
  if (last != "]") {
    return Err(HostIpv6Unclosed)
  }

  let end = try len - 1 |> result.mapErr(to: toHostInvalid)
  let inner = string.slice(of: input, from: 1, to: end)
  let addr = try parseIpv6(input: inner) |> result.mapErr(to: toHostInvalid)

  return match addr {
    None => Err(HostInvalid),
    Some(a) => Ok(Ipv6(a)),
  }
}

export function serialize(host: Host): Result<String, ArithError> {
  return match host {
    Empty => Ok(""),
    Domain(d) => Ok(d),
    Opaque(o) => Ok(o),
    Ipv4(n) => serializeIpv4(addr: n),
    Ipv6(s) => Ok("[" + s + "]"),
  }
}

// ── Domain / IPv4 ──────────────────────────────────────────────────────

function parseDomainOrIpv4(input: String): Result<Host, HostError> {
  let forbidden = try firstForbiddenHostCodePoint(text: input) |> result.mapErr(to: toHostInvalid)
  if (forbidden) {
    return Err(HostForbiddenCodePoint)
  }

  // Domain mode is ASCII-only (no IDNA / UTS46).
  let nonAscii = try firstNonAscii(text: input) |> result.mapErr(to: toHostInvalid)
  if (nonAscii) {
    return Err(HostInvalid)
  }

  let lower = try percent.asciiLower(text: input) |> result.mapErr(to: toHostInvalid)

  // Whole-string IPv4 wins; otherwise domain — unless a trailing numeric
  // label would be an "ends-in-a-number" form (reject as invalid host).
  let asIpv4 = try tryParseIpv4(input: lower) |> result.mapErr(to: toHostInvalid)
  return match asIpv4 {
    Some(address) => Ok(Ipv4(address)),
    None => {
      let trailing = try trailingNumericLabel(text: lower) |> result.mapErr(to: toHostInvalid)
      if (trailing) {
        produce Err(HostInvalid)
      } else {
        produce Ok(Domain(lower))
      }
    },
  }
}

function parseOpaque(input: String): Result<Host, HostError> {
  let forbidden = try firstForbiddenHostCodePoint(text: input) |> result.mapErr(to: toHostInvalid)
  if (forbidden) {
    return Err(HostForbiddenCodePoint)
  }

  let encoded = try percent.percentEncode(input, set: EncodeC0) |> result.mapErr(to: toHostInvalid)
  return Ok(Opaque(encoded))
}

/// First forbidden host code point, if any (payload is the character).
function firstForbiddenHostCodePoint(text: String): Result<Option<String>, ArithError> {
  return firstForbiddenFrom(text, from: 0)
}

function firstForbiddenFrom(text: String, from: Int): Result<Option<String>, ArithError> {
  let len = string.length(of: text)
  if (from >= len) {
    return Ok(None)
  }

  let ch = string.slice(of: text, from, to: try from + 1)
  return match ch {
    "\u{0}" => Ok(Some(ch)),
    "\u{9}" => Ok(Some(ch)),
    "\n" => Ok(Some(ch)),
    "\u{D}" => Ok(Some(ch)),
    " " => Ok(Some(ch)),
    "#" => Ok(Some(ch)),
    "/" => Ok(Some(ch)),
    ":" => Ok(Some(ch)),
    "<" => Ok(Some(ch)),
    ">" => Ok(Some(ch)),
    "?" => Ok(Some(ch)),
    "@" => Ok(Some(ch)),
    "[" => Ok(Some(ch)),
    "\\" => Ok(Some(ch)),
    "]" => Ok(Some(ch)),
    "^" => Ok(Some(ch)),
    "|" => Ok(Some(ch)),
    _ => firstForbiddenFrom(text, from: try from + 1),
  }
}

/// First non-ASCII scalar, if any (payload is the character).
function firstNonAscii(text: String): Result<Option<String>, ArithError> {
  return firstNonAsciiFrom(text, from: 0)
}

function firstNonAsciiFrom(text: String, from: Int): Result<Option<String>, ArithError> {
  let len = string.length(of: text)
  if (from >= len) {
    return Ok(None)
  }

  let ch = string.slice(of: text, from, to: try from + 1)
  if (percent.asciiCharToByte(ch)) {
    return firstNonAsciiFrom(text, from: try from + 1)
  }

  return Ok(Some(ch))
}

// ── IPv4 ───────────────────────────────────────────────────────────────

function tryParseIpv4(input: String): Result<Option<Int>, ArithError> {
  let parts = try splitDots(text: input)
  let n = try list.length(of: parts)
  if (n < 1 || n > 4) {
    return Ok(None)
  }

  return parseIpv4Parts(parts, index: 0, acc: 0)
}

function parseIpv4Parts(
  parts: List<String>,
  index: Int,
  acc: Int,
): Result<Option<Int>, ArithError> {
  return match parts {
    [] => Ok(Some(acc)),
    [part, ...rest] => {
      let remaining = try list.length(of: rest)
      produce match parseIpv4Number(text: part) {
        Err(e) => Err(e),
        Ok(None) => Ok(None),
        Ok(Some(num)) => {
          if (remaining == 0) {
            let maxLast = ipv4LastMax(partsBefore: index)
            if (num > maxLast) {
              produce Ok(None)
            }

            produce match acc + num {
              Err(e) => Err(e),
              Ok(sum) => Ok(Some(sum)),
            }
          }

          if (num > 255) {
            produce Ok(None)
          }

          let pow = pow256(exp: remaining)
          let scaled = try num * pow
          let nextAcc = try acc + scaled

          produce parseIpv4Parts(parts: rest, index: try index + 1, acc: nextAcc)
        },
      }
    },
  }
}

function ipv4LastMax(partsBefore: Int): Int {
  return match partsBefore {
    0 => 4294967295,
    1 => 16777215,
    2 => 65535,
    3 => 255,
    _ => 0,
  }
}

function pow256(exp: Int): Int {
  if (exp <= 0) {
    return 1
  }

  if (exp == 1) {
    return 256
  }

  if (exp == 2) {
    return 65536
  }

  if (exp == 3) {
    return 16777216
  }

  return 1
}

function parseIpv4Number(text: String): Result<Option<Int>, ArithError> {
  if (string.length(of: text) == 0) {
    return Ok(None)
  }

  return parseDecimal(text, from: 0, acc: 0)
}

function parseDecimal(text: String, from: Int, acc: Int): Result<Option<Int>, ArithError> {
  let len = string.length(of: text)
  if (from >= len) {
    return Ok(Some(acc))
  }

  let ch = string.slice(of: text, from, to: try from + 1)
  return match percent.digitValue(ch) {
    None => Ok(None),
    Some(d) => {
      let nextAcc = try acc * 10
      let nextAcc2 = try nextAcc + d

      produce parseDecimal(text, from: try from + 1, acc: nextAcc2)
    },
  }
}

/// Trailing label that is an ASCII number string (ends-in-a-number check).
/// Returns the label when present so callers can fail domain parse.
function trailingNumericLabel(text: String): Result<Option<String>, ArithError> {
  let parts = try splitDots(text)
  return match lastPart(parts) {
    None => Ok(None),
    Some(last) => {
      if (string.length(of: last) == 0) {
        produce match penultimatePart(parts) {
          None => Ok(None),
          Some(p) => asciiNumberString(text: p),
        }
      }

      produce asciiNumberString(text: last)
    },
  }
}

/// If `of` is non-empty and all digits, return it; otherwise None.
function asciiNumberString(text: String): Result<Option<String>, ArithError> {
  if (string.length(of: text) == 0) {
    return Ok(None)
  }

  return allDigitsOrNone(text, from: 0)
}

function allDigitsOrNone(text: String, from: Int): Result<Option<String>, ArithError> {
  let len = string.length(of: text)
  if (from >= len) {
    return Ok(Some(text))
  }

  let ch = string.slice(of: text, from, to: try from + 1)
  if (!percent.digitValue(ch)) {
    return Ok(None)
  }

  return allDigitsOrNone(text, from: try from + 1)
}

function splitDots(text: String): Result<List<String>, ArithError> {
  return splitDotsFrom(of: text, from: 0, start: 0, acc: [])
}

function splitDotsFrom(
  of: String,
  from: Int,
  start: Int,
  acc: List<String>,
): Result<List<String>, ArithError> {
  let len = string.length(of)
  if (from >= len) {
    let piece = string.slice(of, from: start, to: from)
    return Ok(list.append(item: piece, onto: acc))
  }

  let ch = string.slice(of, from, to: try from + 1)
  if (ch == ".") {
    let piece = string.slice(of, from: start, to: from)
    return splitDotsFrom(
      of,
      from: try from + 1,
      start: try from + 1,
      acc: list.append(item: piece, onto: acc),
    )
  }

  return splitDotsFrom(of, from: try from + 1, start, acc)
}

function lastPart(parts: List<String>): Option<String> {
  return list.last(of: parts)
}

function penultimatePart(parts: List<String>): Option<String> {
  return match list.tail(of: list.reverse(of: parts)) {
    None => None,
    Some(rest) => list.head(of: rest),
  }
}

function serializeIpv4(addr: Int): Result<String, ArithError> {
  let q0 = try addr / 16777216
  let b0 = try q0 % 256
  let q1 = try addr / 65536
  let b1 = try q1 % 256
  let q2 = try addr / 256
  let b2 = try q2 % 256
  let b3 = try addr % 256

  return Ok(
    int.toString(of: b0) + "." + int.toString(of: b1) + "." + int.toString(of: b2) + "." + int.toString(
      of: b3,
    ),
  )
}

// ── IPv6 (simplified) ──────────────────────────────────────────────────

function parseIpv6(input: String): Result<Option<String>, ArithError> {
  if (string.length(of: input) == 0) {
    return Ok(None)
  }

  return parseIpv6Pieces(input)
}

function parseIpv6Pieces(input: String): Result<Option<String>, ArithError> {
  let raw = try splitColons(text: input)
  let emptyCount = try countEmpty(parts: raw)
  if (emptyCount > 2) {
    return Ok(None)
  }

  return validateIpv6Parts(parts: raw, input)
}

function validateIpv6Parts(parts: List<String>, input: String): Result<Option<String>, ArithError> {
  return match checkPieces(parts, pieceCount: 0) {
    Err(e) => Err(e),
    Ok(None) => Ok(None),
    Ok(Some(n)) => {
      if (n > 8) {
        produce Ok(None)
      }

      if (n < 8) {
        produce match indexOfSubstring(hay: input, needle: "::", from: 0) {
          Err(e) => Err(e),
          Ok(found) => {
            if (!found) {
              produce Ok(None)
            }

            produce match percent.asciiLower(text: input) {
              Err(e) => Err(e),
              Ok(lower) => Ok(Some(lower)),
            }
          },
        }
      }

      produce match percent.asciiLower(text: input) {
        Err(e) => Err(e),
        Ok(lower) => Ok(Some(lower)),
      }
    },
  }
}

function indexOfSubstring(hay: String, needle: String, from: Int): Result<Option<Int>, ArithError> {
  let hLen = string.length(of: hay)
  let nLen = string.length(of: needle)
  let end = try from + nLen
  if (end > hLen) {
    return Ok(None)
  }

  let piece = string.slice(of: hay, from, to: end)
  if (piece == needle) {
    return Ok(Some(from))
  }

  return indexOfSubstring(hay, needle, from: try from + 1)
}

function checkPieces(parts: List<String>, pieceCount: Int): Result<Option<Int>, ArithError> {
  return match parts {
    [] => Ok(Some(pieceCount)),
    [p, ...rest] => {
      if (string.length(of: p) == 0) {
        produce checkPieces(parts: rest, pieceCount)
      }

      produce match parseHexPiece(text: p) {
        Err(e) => Err(e),
        Ok(piece) => !piece ? Ok(None) : checkPieces(parts: rest, pieceCount: try pieceCount + 1),
      }
    },
  }
}

/// Valid IPv6 hex piece (1–4 hex digits): returns the piece, else None.
function parseHexPiece(text: String): Result<Option<String>, ArithError> {
  let len = string.length(of: text)
  if (len < 1 || len > 4) {
    return Ok(None)
  }

  return allHexOrNone(text, from: 0)
}

function allHexOrNone(text: String, from: Int): Result<Option<String>, ArithError> {
  let len = string.length(of: text)
  if (from >= len) {
    return Ok(Some(text))
  }

  let ch = string.slice(of: text, from, to: try from + 1)
  if (!percent.hexDigitValue(ch)) {
    return Ok(None)
  }

  return allHexOrNone(text, from: try from + 1)
}

function splitColons(text: String): Result<List<String>, ArithError> {
  return splitColonsFrom(of: text, from: 0, start: 0, acc: [])
}

function splitColonsFrom(
  of: String,
  from: Int,
  start: Int,
  acc: List<String>,
): Result<List<String>, ArithError> {
  let len = string.length(of)
  if (from >= len) {
    let piece = string.slice(of, from: start, to: from)
    return Ok(list.append(item: piece, onto: acc))
  }

  let ch = string.slice(of, from, to: try from + 1)
  if (ch == ":") {
    let piece = string.slice(of, from: start, to: from)
    return splitColonsFrom(
      of,
      from: try from + 1,
      start: try from + 1,
      acc: list.append(item: piece, onto: acc),
    )
  }

  return splitColonsFrom(of, from: try from + 1, start, acc)
}

function countEmpty(parts: List<String>): Result<Int, ArithError> {
  return match parts {
    [] => Ok(0),
    [p, ...rest] => {
      if (string.length(of: p) == 0) {
        let restCount = try countEmpty(parts: rest)
        produce 1 + restCount
      }

      produce countEmpty(parts: rest)
    },
  }
}
