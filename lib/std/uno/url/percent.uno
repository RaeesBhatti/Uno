// Percent-encode / percent-decode helpers (WHATWG URL §1.3 subset).
// ASCII-first: encode/decode operate on string code points via string.slice.
// Non-ASCII code points are left unchanged by encode; decode only expands
// %HH when the byte is in 0x00…0x7F (ASCII). Multi-byte UTF-8 percent
// sequences are not reassembled (documented limitation — no byte-array
// constructor in pure Uno std).
//
// Lookup tables are private module-level records (E0632 §3.2 R3: may rest
// inside the module; not on the public API). Queried with `table[key]`.

import "uno:string"
import "uno:int"
import "uno:option"

// ── Encode set (which characters become %HH) ───────────────────────────

export type EncodeSet =
  | EncodeC0
  | EncodeFragment
  | EncodeQuery
  | EncodeSpecialQuery
  | EncodePath
  | EncodeUserinfo

export function percentEncode(input: String, set: EncodeSet): Result<String, ArithError> {
  return percentEncodeFrom(input, set, from: 0, acc: "")
}

export function percentDecode(input: String): Result<String, ArithError> {
  return percentDecodeFrom(input, from: 0, acc: "")
}

// ── ASCII helpers (shared with host / url) ─────────────────────────────
/// A–Z / a–z → lowercase; missing → None via `table[ch]`.
let asciiAlphaLowerTable = {
  "a": "a",
  "b": "b",
  "c": "c",
  "d": "d",
  "e": "e",
  "f": "f",
  "g": "g",
  "h": "h",
  "i": "i",
  "j": "j",
  "k": "k",
  "l": "l",
  "m": "m",
  "n": "n",
  "o": "o",
  "p": "p",
  "q": "q",
  "r": "r",
  "s": "s",
  "t": "t",
  "u": "u",
  "v": "v",
  "w": "w",
  "x": "x",
  "y": "y",
  "z": "z",
  "A": "a",
  "B": "b",
  "C": "c",
  "D": "d",
  "E": "e",
  "F": "f",
  "G": "g",
  "H": "h",
  "I": "i",
  "J": "j",
  "K": "k",
  "L": "l",
  "M": "m",
  "N": "n",
  "O": "o",
  "P": "p",
  "Q": "q",
  "R": "r",
  "S": "s",
  "T": "t",
  "U": "u",
  "V": "v",
  "W": "w",
  "X": "x",
  "Y": "y",
  "Z": "z",
}

/// Lowercase if `ch` is ASCII A–Z / a–z; otherwise None.
export function asciiAlphaLower(ch: String): Option<String> {
  return asciiAlphaLowerTable[ch]
}
let hexDigitValueTable = {
  "0": 0,
  "1": 1,
  "2": 2,
  "3": 3,
  "4": 4,
  "5": 5,
  "6": 6,
  "7": 7,
  "8": 8,
  "9": 9,
  "a": 10,
  "b": 11,
  "c": 12,
  "d": 13,
  "e": 14,
  "f": 15,
  "A": 10,
  "B": 11,
  "C": 12,
  "D": 13,
  "E": 14,
  "F": 15,
}

export function hexDigitValue(ch: String): Option<Int> {
  return hexDigitValueTable[ch]
}
/// A–Z → a–z only.
let asciiLowerCharTable = {
  "A": "a",
  "B": "b",
  "C": "c",
  "D": "d",
  "E": "e",
  "F": "f",
  "G": "g",
  "H": "h",
  "I": "i",
  "J": "j",
  "K": "k",
  "L": "l",
  "M": "m",
  "N": "n",
  "O": "o",
  "P": "p",
  "Q": "q",
  "R": "r",
  "S": "s",
  "T": "t",
  "U": "u",
  "V": "v",
  "W": "w",
  "X": "x",
  "Y": "y",
  "Z": "z",
}

export function asciiLowerChar(ch: String): String {
  return match asciiLowerCharTable[ch] | Some(low) => low | None => ch
}

export function asciiLower(text: String): Result<String, ArithError> {
  return asciiLowerFrom(text, from: 0, acc: "")
}
let digitValueTable = {
  "0": 0,
  "1": 1,
  "2": 2,
  "3": 3,
  "4": 4,
  "5": 5,
  "6": 6,
  "7": 7,
  "8": 8,
  "9": 9,
}

export function digitValue(ch: String): Option<Int> {
  return digitValueTable[ch]
}
let asciiByteToCharTable = {
  0: "\u{0}",
  1: "\u{1}",
  2: "\u{2}",
  3: "\u{3}",
  4: "\u{4}",
  5: "\u{5}",
  6: "\u{6}",
  7: "\u{7}",
  8: "\u{8}",
  9: "\t",
  10: "\n",
  11: "\u{B}",
  12: "\u{C}",
  13: "\u{D}",
  14: "\u{E}",
  15: "\u{F}",
  16: "\u{10}",
  17: "\u{11}",
  18: "\u{12}",
  19: "\u{13}",
  20: "\u{14}",
  21: "\u{15}",
  22: "\u{16}",
  23: "\u{17}",
  24: "\u{18}",
  25: "\u{19}",
  26: "\u{1A}",
  27: "\u{1B}",
  28: "\u{1C}",
  29: "\u{1D}",
  30: "\u{1E}",
  31: "\u{1F}",
  32: " ",
  33: "!",
  34: "\"",
  35: "#",
  36: "$",
  37: "%",
  38: "&",
  39: "'",
  40: "(",
  41: ")",
  42: "*",
  43: "+",
  44: ",",
  45: "-",
  46: ".",
  47: "/",
  48: "0",
  49: "1",
  50: "2",
  51: "3",
  52: "4",
  53: "5",
  54: "6",
  55: "7",
  56: "8",
  57: "9",
  58: ":",
  59: ";",
  60: "<",
  61: "=",
  62: ">",
  63: "?",
  64: "@",
  65: "A",
  66: "B",
  67: "C",
  68: "D",
  69: "E",
  70: "F",
  71: "G",
  72: "H",
  73: "I",
  74: "J",
  75: "K",
  76: "L",
  77: "M",
  78: "N",
  79: "O",
  80: "P",
  81: "Q",
  82: "R",
  83: "S",
  84: "T",
  85: "U",
  86: "V",
  87: "W",
  88: "X",
  89: "Y",
  90: "Z",
  91: "[",
  92: "\\",
  93: "]",
  94: "^",
  95: "_",
  96: "`",
  97: "a",
  98: "b",
  99: "c",
  100: "d",
  101: "e",
  102: "f",
  103: "g",
  104: "h",
  105: "i",
  106: "j",
  107: "k",
  108: "l",
  109: "m",
  110: "n",
  111: "o",
  112: "p",
  113: "q",
  114: "r",
  115: "s",
  116: "t",
  117: "u",
  118: "v",
  119: "w",
  120: "x",
  121: "y",
  122: "z",
  123: "{",
  124: "|",
  125: "}",
  126: "~",
  127: "\u{7F}",
}

/// Map an ASCII byte 0…127 to a one-character string.
export function asciiByteToChar(byte: Int): Option<String> {
  return asciiByteToCharTable[byte]
}
let asciiCharToByteTable = {
  "\u{0}": 0,
  "\u{1}": 1,
  "\u{2}": 2,
  "\u{3}": 3,
  "\u{4}": 4,
  "\u{5}": 5,
  "\u{6}": 6,
  "\u{7}": 7,
  "\u{8}": 8,
  "\t": 9,
  "\n": 10,
  "\u{B}": 11,
  "\u{C}": 12,
  "\u{D}": 13,
  "\u{E}": 14,
  "\u{F}": 15,
  "\u{10}": 16,
  "\u{11}": 17,
  "\u{12}": 18,
  "\u{13}": 19,
  "\u{14}": 20,
  "\u{15}": 21,
  "\u{16}": 22,
  "\u{17}": 23,
  "\u{18}": 24,
  "\u{19}": 25,
  "\u{1A}": 26,
  "\u{1B}": 27,
  "\u{1C}": 28,
  "\u{1D}": 29,
  "\u{1E}": 30,
  "\u{1F}": 31,
  " ": 32,
  "!": 33,
  "\"": 34,
  "#": 35,
  "$": 36,
  "%": 37,
  "&": 38,
  "'": 39,
  "(": 40,
  ")": 41,
  "*": 42,
  "+": 43,
  ",": 44,
  "-": 45,
  ".": 46,
  "/": 47,
  "0": 48,
  "1": 49,
  "2": 50,
  "3": 51,
  "4": 52,
  "5": 53,
  "6": 54,
  "7": 55,
  "8": 56,
  "9": 57,
  ":": 58,
  ";": 59,
  "<": 60,
  "=": 61,
  ">": 62,
  "?": 63,
  "@": 64,
  "A": 65,
  "B": 66,
  "C": 67,
  "D": 68,
  "E": 69,
  "F": 70,
  "G": 71,
  "H": 72,
  "I": 73,
  "J": 74,
  "K": 75,
  "L": 76,
  "M": 77,
  "N": 78,
  "O": 79,
  "P": 80,
  "Q": 81,
  "R": 82,
  "S": 83,
  "T": 84,
  "U": 85,
  "V": 86,
  "W": 87,
  "X": 88,
  "Y": 89,
  "Z": 90,
  "[": 91,
  "\\": 92,
  "]": 93,
  "^": 94,
  "_": 95,
  "`": 96,
  "a": 97,
  "b": 98,
  "c": 99,
  "d": 100,
  "e": 101,
  "f": 102,
  "g": 103,
  "h": 104,
  "i": 105,
  "j": 106,
  "k": 107,
  "l": 108,
  "m": 109,
  "n": 110,
  "o": 111,
  "p": 112,
  "q": 113,
  "r": 114,
  "s": 115,
  "t": 116,
  "u": 117,
  "v": 118,
  "w": 119,
  "x": 120,
  "y": 121,
  "z": 122,
  "{": 123,
  "|": 124,
  "}": 125,
  "~": 126,
  "\u{7F}": 127,
}

/// Map a single character to its ASCII byte, if it is a known ASCII scalar.
export function asciiCharToByte(ch: String): Option<Int> {
  return asciiCharToByteTable[ch]
}

// ── Private: encode unit (literal or %HH) ──────────────────────────────

/// Encode one code point for `set`: either the character itself or `%HH`.
/// Non-ASCII scalars are left unchanged (ASCII-first limitation).
function encodeUnit(ch: String, set: EncodeSet): Result<String, ArithError> {
  return match asciiCharToByte(ch) {
    None => Ok(ch),
    Some(b) => match set {
      EncodeC0 => encodeC0Unit(ch, b),
      EncodeFragment => encodeFragmentUnit(ch, b),
      EncodeQuery => encodeQueryUnit(ch, b),
      EncodeSpecialQuery => encodeSpecialQueryUnit(ch, b),
      EncodePath => encodePathUnit(ch, b),
      EncodeUserinfo => encodeUserinfoUnit(ch, b),
    },
  }
}
function encodeC0Unit(ch: String, b: Int): Result<String, ArithError> {
  // C0 controls, DEL, and bytes outside printable ASCII U+0020…U+007E.
  if (b < 32 || b > 126) {
    return percentEncodeByte(byte: b)
  }

  return Ok(ch)
}

function encodeFragmentUnit(ch: String, b: Int): Result<String, ArithError> {
  if (b < 32 || b > 126) {
    return percentEncodeByte(byte: b)
  }

  return match ch {
    " " => percentEncodeByte(byte: b),
    "\"" => percentEncodeByte(byte: b),
    "<" => percentEncodeByte(byte: b),
    ">" => percentEncodeByte(byte: b),
    "`" => percentEncodeByte(byte: b),
    _ => Ok(ch),
  }
}

function encodeQueryUnit(ch: String, b: Int): Result<String, ArithError> {
  if (b < 32 || b > 126) {
    return percentEncodeByte(byte: b)
  }

  return match ch {
    " " => percentEncodeByte(byte: b),
    "\"" => percentEncodeByte(byte: b),
    "#" => percentEncodeByte(byte: b),
    "<" => percentEncodeByte(byte: b),
    ">" => percentEncodeByte(byte: b),
    _ => Ok(ch),
  }
}

function encodeSpecialQueryUnit(ch: String, b: Int): Result<String, ArithError> {
  if (b < 32 || b > 126) {
    return percentEncodeByte(byte: b)
  }

  return match ch {
    " " => percentEncodeByte(byte: b),
    "\"" => percentEncodeByte(byte: b),
    "#" => percentEncodeByte(byte: b),
    "<" => percentEncodeByte(byte: b),
    ">" => percentEncodeByte(byte: b),
    "'" => percentEncodeByte(byte: b),
    _ => Ok(ch),
  }
}

function encodePathUnit(ch: String, b: Int): Result<String, ArithError> {
  if (b < 32 || b > 126) {
    return percentEncodeByte(byte: b)
  }

  return match ch {
    " " => percentEncodeByte(byte: b),
    "\"" => percentEncodeByte(byte: b),
    "#" => percentEncodeByte(byte: b),
    "<" => percentEncodeByte(byte: b),
    ">" => percentEncodeByte(byte: b),
    "?" => percentEncodeByte(byte: b),
    "^" => percentEncodeByte(byte: b),
    "`" => percentEncodeByte(byte: b),
    "{" => percentEncodeByte(byte: b),
    "}" => percentEncodeByte(byte: b),
    _ => Ok(ch),
  }
}

function encodeUserinfoUnit(ch: String, b: Int): Result<String, ArithError> {
  if (b < 32 || b > 126) {
    return percentEncodeByte(byte: b)
  }

  return match ch {
    " " => percentEncodeByte(byte: b),
    "\"" => percentEncodeByte(byte: b),
    "#" => percentEncodeByte(byte: b),
    "<" => percentEncodeByte(byte: b),
    ">" => percentEncodeByte(byte: b),
    "?" => percentEncodeByte(byte: b),
    "^" => percentEncodeByte(byte: b),
    "`" => percentEncodeByte(byte: b),
    "{" => percentEncodeByte(byte: b),
    "}" => percentEncodeByte(byte: b),
    "/" => percentEncodeByte(byte: b),
    ":" => percentEncodeByte(byte: b),
    ";" => percentEncodeByte(byte: b),
    "=" => percentEncodeByte(byte: b),
    "@" => percentEncodeByte(byte: b),
    "[" => percentEncodeByte(byte: b),
    "\\" => percentEncodeByte(byte: b),
    "]" => percentEncodeByte(byte: b),
    "|" => percentEncodeByte(byte: b),
    _ => Ok(ch),
  }
}

let hexCharTable = {
  0: "0",
  1: "1",
  2: "2",
  3: "3",
  4: "4",
  5: "5",
  6: "6",
  7: "7",
  8: "8",
  9: "9",
  10: "A",
  11: "B",
  12: "C",
  13: "D",
  14: "E",
  15: "F",
}
function percentEncodeFrom(
  input: String,
  set: EncodeSet,
  from: Int,
  acc: String,
): Result<String, ArithError> {
  let len = string.length(of: input)
  if (from >= len) {
    return Ok(acc)
  }

  let ch = string.slice(of: input, from, to: try from + 1)
  let unit = try encodeUnit(ch, set)

  return percentEncodeFrom(input, set, from: try from + 1, acc: acc + unit)
}

function percentDecodeFrom(input: String, from: Int, acc: String): Result<String, ArithError> {
  let len = string.length(of: input)
  if (from >= len) {
    return Ok(acc)
  }

  let ch = string.slice(of: input, from, to: try from + 1)
  let fromPlus2 = try from + 2
  if (ch == "%" && fromPlus2 < len) {
    let h1 = string.slice(of: input, from: try from + 1, to: fromPlus2)
    let h2 = string.slice(of: input, from: fromPlus2, to: try from + 3)

    return match hexDigitValue(ch: h1) {
      None => percentDecodeFrom(input, from: try from + 1, acc: acc + ch),
      Some(v1) => match hexDigitValue(ch: h2) {
        None => percentDecodeFrom(input, from: try from + 1, acc: acc + ch),
        Some(v2) => {
          let scaled = try v1 * 16
          let byte = try scaled + v2

          produce match asciiByteToChar(byte) {
            None => {
              // Non-ASCII byte: keep the three characters.
              produce percentDecodeFrom(input, from: try from + 3, acc: acc + "%" + h1 + h2)
            },
            Some(decoded) => percentDecodeFrom(input, from: try from + 3, acc: acc + decoded),
          }
        },
      },
    }
  }

  return percentDecodeFrom(input, from: try from + 1, acc: acc + ch)
}

function percentEncodeByte(byte: Int): Result<String, ArithError> {
  let hi = try byte / 16
  let lo = try byte % 16

  return Ok("%" + hexChar(nibble: hi) + hexChar(nibble: lo))
}

function hexChar(nibble: Int): String {
  return match hexCharTable[nibble] | Some(c) => c | None => "0"
}

function asciiLowerFrom(text: String, from: Int, acc: String): Result<String, ArithError> {
  let len = string.length(of: text)
  if (from >= len) {
    return Ok(acc)
  }

  let ch = string.slice(of: text, from, to: try from + 1)
  return asciiLowerFrom(text, from: try from + 1, acc: acc + asciiLowerChar(ch))
}

