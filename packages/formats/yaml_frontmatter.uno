import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:dict" as dict
import { type Dict } from "uno:dict"
import "uno:int" as int
import "uno:list" as list
import "uno:string" as string

export type YamlValue =
  | YamlNull
  | YamlTrue
  | YamlFalse
  | YamlInt(Int)
  | YamlString(String)
  | YamlList(List<YamlValue>)
  | YamlMap(Dict<String, YamlValue>)

export type YamlError =
  | YamlError(message: String)

export type Frontmatter =
  | Frontmatter(value: Option<YamlValue>, body: String)

type Parsed =
  | Parsed(value: YamlValue, rest: List<String>)

type Block =
  | Block(value: String, rest: List<String>)

type FrontmatterEnd =
  | DelimiterFound
  | DelimiterMissing

type Lines =
  | Lines(front: List<String>, body: List<String>, closed: FrontmatterEnd)

type Prefix =
  | Prefix(indent: Int, content: String)

function add(a: Int, b: Int): Int {
  return match a + b | Ok(value) => value | Err(_) => panic("YAML index overflow")
}

function sub(a: Int, b: Int): Int {
  return match a - b | Ok(value) => value | Err(_) => panic("YAML index overflow")
}

function head(text: String, count: Int): String {
  return string.slice(of: text, from: 0, to: count)
}

function tail(text: String, count: Int): String {
  return string.slice(of: text, from: count, to: string.length(of: text))
}

function trimLine(line: String): String {
  return string.trimEnd(of: line)
}

function indent(line: String): Prefix {
  let count = indentAt(line: bytes.fromUtf8(of: line), at: 0)
  return Prefix(indent: count, content: tail(text: line, count))
}

function byteAt(source: Bytes, at: Int): Int {
  return match bytes.readU8(of: source, at) | Ok(value) => value | Err(_) => -1
}

function indentAt(line: Bytes, at: Int): Int {
  return byteAt(source: line, at) == 32 ? indentAt(line, at: add(a: at, b: 1)) : at
}

function span(source: Bytes, start: Int, end: Int): String {
  return match bytes.toUtf8(of: bytes.slice(of: source, from: start, to: end)) {
    Some(text) => string.trim(of: text),
    None => panic("YAML UTF-8 boundary invariant"),
  }
}

function quotedEnd(source: Bytes, at: Int, quote: Int): Result<Int, YamlError> {
  let character = byteAt(source, at)
  if (character < 0) {
    return Err(YamlError(message: "unterminated quoted YAML scalar"))
  }
  let next = add(a: at, b: 1)
  if (quote == 34 && character == 92 || quote == 39 && character == 39 && byteAt(source, at: next) == 39) {
    return quotedEnd(source, at: add(a: next, b: 1), quote)
  }
  return character == quote ? Ok(next) : quotedEnd(source, at: next, quote)
}

type Field = MappingKey | InlineValue | FlowItem

type ScalarPosition =
  | ScalarStart
  | ScalarInterior

// Quotes are syntax only at the start of a scalar. Skip a whole quoted
// scalar so escaped delimiters and doubled single quotes stay inside it.
function fieldEnd(source: Bytes, at: Int, field: Field, nesting: Int, initial: ScalarPosition): Result<Int, YamlError> {
  let character = byteAt(source, at)
  if (character < 0) {
    return Ok(at)
  }
  let next = add(a: at, b: 1)
  if (initial == ScalarStart && (character == 34 || character == 39)) {
    let end = try quotedEnd(source, at: next, quote: character)
    return fieldEnd(source, at: end, field, nesting, initial: ScalarInterior)
  }
  if (character == 35 && nesting == 0) {
    let previous = byteAt(source, at: sub(a: at, b: 1))
    if (at == 0 || previous == 32 || previous == 9) {
      return Ok(field == MappingKey ? bytes.length(of: source) : at)
    }
  }
  if (field == MappingKey && character == 58 && nesting == 0) {
    let after = byteAt(source, at: next)
    if (after == 32 || after == 9 || after < 0) {
      return Ok(at)
    }
  }
  if (character == 44 && nesting == 0 && field == FlowItem) {
    return Ok(at)
  }
  if (character == 91 && initial == ScalarStart) {
    return fieldEnd(source, at: next, field, nesting: add(a: nesting, b: 1), initial: ScalarStart)
  }
  if (character == 93 && nesting > 0) {
    return fieldEnd(source, at: next, field, nesting: sub(a: nesting, b: 1), initial: ScalarInterior)
  }
  let start = initial == ScalarStart && (character == 32 || character == 9) || nesting > 0 && character == 44
  return fieldEnd(source, at: next, field, nesting, initial: start ? ScalarStart : ScalarInterior)
}

function inlineValue(text: String): Result<String, YamlError> {
  let source = bytes.fromUtf8(of: text)
  let end = try fieldEnd(source, at: 0, field: InlineValue, nesting: 0, initial: ScalarStart)
  return Ok(span(source, start: 0, end))
}

function meaningful(lines: List<String>): List<String> {
  return match lines {
    [] => [],
    [line, ...rest] => {
      let value = string.trim(of: line)
      if (value == "" || head(text: value, count: 1) == "#") {
        produce meaningful(lines: rest)
      }

      produce lines
    },
  }
}

function untilFence(lines: List<String>, front: List<String>): Lines {
  return match lines {
    [] => Lines(front: list.reverse(of: front), body: [], closed: DelimiterMissing),
    [line, ...rest] => {
      if (trimLine(line) == "---") {
        produce Lines(front: list.reverse(of: front), body: rest, closed: DelimiterFound)
      }

      produce untilFence(lines: rest, front: list.prepend(item: line, onto: front))
    },
  }
}

export function extractFrontmatter(document: String): Result<Frontmatter, YamlError> {
  let clean = head(text: document, count: 1) == string.fromCodePoint(of: 65279) ? tail(text: document, count: 1) : document
  let normalized = string.replaceAll(of: clean, target: string.fromCodePoint(of: 13) + "\n", with: "\n")
  let lines = string.split(of: normalized, separator: "\n")

  return match lines {
    ["---", ...rest] => {
      let extracted = untilFence(lines: rest, front: [])
      if (extracted.closed == DelimiterMissing) {
        produce Err(YamlError(message: "frontmatter is missing a closing --- line"))
      }

      let first = meaningful(lines: extracted.front)
      let parsed = if (first == []) {
        produce YamlMap(dict.from(entries: []))
      } else {
        let value = try parseBlock(lines: first, expected: 0, depth: 0)
        produce try finishMapping(parsed: value)
      }

      produce Ok(
        Frontmatter(
          value: Some(parsed),
          body: string.trim(of: string.join(items: extracted.body, separator: "\n")),
        ),
      )
    },
    _ => Ok(Frontmatter(value: None, body: document)),
  }
}

function finishMapping(parsed: Parsed): Result<YamlValue, YamlError> {
  if (meaningful(lines: parsed.rest) != []) {
    return Err(YamlError(message: "unexpected YAML indentation or trailing content"))
  }

  return match parsed.value {
    YamlMap(_) => Ok(parsed.value),
    _ => Err(YamlError(message: "frontmatter must be a mapping")),
  }
}

function parseBlock(lines: List<String>, expected: Int, depth: Int): Result<Parsed, YamlError> {
  if (depth > 64) {
    return Err(YamlError(message: "frontmatter nesting exceeds 64 levels"))
  }

  let nonempty = meaningful(lines)
  return match nonempty {
    [] => Ok(Parsed(value: YamlNull, rest: [])),
    [line, ..._] => {
      let prefix = indent(line)
      if (prefix.indent != expected) {
        produce Err(YamlError(message: "invalid YAML indentation"))
      }

      if (head(text: prefix.content, count: 2) == "- ") {
        produce parseSequence(lines: nonempty, expected, depth, reversed: [])
      }

      produce parseMapping(lines: nonempty, expected, depth, values: dict.from(entries: []))
    },
  }
}

function parseMapping(lines: List<String>, expected: Int, depth: Int, values: Dict<String, YamlValue>): Result<Parsed, YamlError> {
  return match meaningful(lines) {
    [] => Ok(Parsed(value: YamlMap(values), rest: [])),
    [line, ...rest] => {
      let current = indent(line)
      if (current.indent < expected) {
        produce Ok(Parsed(value: YamlMap(values), rest: list.prepend(item: line, onto: rest)))
      }

      if (current.indent > expected || head(text: current.content, count: 2) == "- ") {
        produce Err(YamlError(message: "unexpected YAML indentation or sequence"))
      }

      let source = bytes.fromUtf8(of: current.content)
      let colon = try fieldEnd(source, at: 0, field: MappingKey, nesting: 0, initial: ScalarStart)
      if (colon == bytes.length(of: source)) {
        produce Err(YamlError(message: "YAML mapping entry needs a colon"))
      }
      let key = try unquote(value: span(source, start: 0, end: colon))
      if (key == "" || dict.get(dict: values, key)) {
        produce Err(YamlError(message: "empty or duplicate YAML mapping key"))
      }

      let inline = try inlineValue(text: span(source, start: add(a: colon, b: 1), end: bytes.length(of: source)))
      let entry = try parseEntry(value: inline, following: rest, parentIndent: expected, depth, indentless: IndentlessAllowed)

      produce parseMapping(
        lines: entry.rest,
        expected,
        depth,
        values: dict.insert(dict: values, key, value: entry.value),
      )
    },
  }
}

function parseSequence(lines: List<String>, expected: Int, depth: Int, reversed: List<YamlValue>): Result<Parsed, YamlError> {
  return match meaningful(lines) {
    [] => Ok(Parsed(value: YamlList(list.reverse(of: reversed)), rest: [])),
    [line, ...rest] => {
      let current = indent(line)
      if (current.indent < expected || current.indent == expected && head(text: current.content, count: 2) != "- ") {
        produce Ok(
          Parsed(
            value: YamlList(list.reverse(of: reversed)),
            rest: list.prepend(item: line, onto: rest),
          ),
        )
      }

      if (current.indent != expected || head(text: current.content, count: 2) != "- ") {
        produce Err(YamlError(message: "invalid YAML sequence item indentation"))
      }

      let text = string.trim(of: tail(text: current.content, count: 2))
      let source = bytes.fromUtf8(of: text)
      let colon = try fieldEnd(source, at: 0, field: MappingKey, nesting: 0, initial: ScalarStart)
      let entry = if (colon < bytes.length(of: source)) {
        let nextIndent = add(a: expected, b: 2)
        produce try parseBlock(
          lines: list.prepend(item: spaces(count: nextIndent, accumulated: "") + text, onto: rest),
          expected: nextIndent,
          depth: add(a: depth, b: 1),
        )
      } else {
        let inline = try inlineValue(text)
        produce try parseEntry(value: inline, following: rest, parentIndent: expected, depth, indentless: IndentRequired)
      }

      produce parseSequence(
        lines: entry.rest,
        expected,
        depth,
        reversed: list.prepend(item: entry.value, onto: reversed),
      )
    },
  }
}

function spaces(count: Int, accumulated: String): String {
  return count == 0 ? accumulated : spaces(count: sub(a: count, b: 1), accumulated: accumulated + " ")
}

/// Whether a mapping value's sequence may start at the mapping's own indentation.
type SequenceIndent =
  | IndentlessAllowed
  | IndentRequired

function parseEntry(value: String, following: List<String>, parentIndent: Int, depth: Int, indentless: SequenceIndent): Result<Parsed, YamlError> {
  if (value == "|" || value == ">" || value == "|-" || value == ">-") {
    let block = try collectBlock(lines: following, parentIndent, style: value, contentIndent: -1, accumulated: "", blanks: "")
    return Ok(Parsed(value: YamlString(block.value), rest: block.rest))
  }

  if (value == "") {
    return match meaningful(lines: following) {
      [] => Ok(Parsed(value: YamlNull, rest: following)),
      [line, ..._] => {
        let next = indent(line)
        let sequence = indentless == IndentlessAllowed && next.indent == parentIndent && head(text: next.content, count: 2) == "- "
        if (next.indent <= parentIndent && !sequence) {
          produce Ok(Parsed(value: YamlNull, rest: following))
        }

        produce parseBlock(lines: following, expected: next.indent, depth: add(a: depth, b: 1))
      },
    }
  }

  let scalar = try parseScalar(value, depth)
  return Ok(Parsed(value: scalar, rest: following))
}

function collectBlock(lines: List<String>, parentIndent: Int, style: String, contentIndent: Int, accumulated: String, blanks: String): Result<Block, YamlError> {
  return match lines {
    [] => Ok(Block(value: finishBlock(value: accumulated, style), rest: [])),
    [line, ...rest] => {
      if (string.trim(of: line) == "") {
        produce collectBlock(lines: rest, parentIndent, style, contentIndent, accumulated, blanks: blanks + "\n")
      }
      let current = indent(line)
      if (current.indent <= parentIndent) {
        produce Ok(Block(value: finishBlock(value: accumulated, style), rest: lines))
      }
      if (current.indent < contentIndent) {
        produce Err(YamlError(message: "invalid YAML block scalar indentation"))
      }
      let baseIndent = contentIndent < 0 ? current.indent : contentIndent
      let separator = if (contentIndent < 0) {
        produce blanks
      } else if (head(text: style, count: 1) == "|") {
        produce "\n" + blanks
      } else {
        produce blanks == "" ? " " : blanks
      }
      let next = accumulated + separator + tail(text: line, count: baseIndent)
      produce collectBlock(lines: rest, parentIndent, style, contentIndent: baseIndent, accumulated: next, blanks: "")
    },
  }
}

function finishBlock(value: String, style: String): String {
  return value == "" || style == "|-" || style == ">-" ? value : value + "\n"
}

function unquote(value: String): Result<String, YamlError> {
  let quote = head(text: value, count: 1)
  if (quote != "\"" && quote != "'") {
    return Ok(value)
  }
  let source = bytes.fromUtf8(of: value)
  let end = try quotedEnd(source, at: 1, quote: byteAt(source, at: 0))
  if (end != bytes.length(of: source)) {
    return Err(YamlError(message: "unexpected text after quoted YAML scalar"))
  }
  let inner = string.slice(of: value, from: 1, to: sub(a: string.length(of: value), b: 1))
  return quote == "'" ? Ok(string.replaceAll(of: inner, target: "''", with: "'")) : doubleQuoted(source: inner, at: 0, accumulated: "")
}

function parseScalar(value: String, depth: Int): Result<YamlValue, YamlError> {
  let length = string.length(of: value)
  if (value == "null" || value == "~") {
    return Ok(YamlNull)
  }

  if (value == "true") {
    return Ok(YamlTrue)
  }

  if (value == "false") {
    return Ok(YamlFalse)
  }

  if (head(text: value, count: 1) == "\"" || head(text: value, count: 1) == "'") {
    let decoded = try unquote(value)
    return Ok(YamlString(decoded))
  }

  if (head(text: value, count: 1) == "[") {
    if (depth >= 64) {
      return Err(YamlError(message: "frontmatter nesting exceeds 64 levels"))
    }
    if (length < 2 || string.slice(of: value, from: sub(a: length, b: 1), to: length) != "]") {
      return Err(YamlError(message: "unclosed YAML flow sequence"))
    }

    let inner = string.trim(of: string.slice(of: value, from: 1, to: sub(a: length, b: 1)))
    if (inner == "") {
      return Ok(YamlList([]))
    }

    let items = try parseFlowItems(source: bytes.fromUtf8(of: inner), at: 0, depth: add(a: depth, b: 1), reversed: [])
    return Ok(YamlList(items))
  }

  if (head(text: value, count: 1) == "{" || head(text: value, count: 1) == "*") {
    return Err(YamlError(message: "unsupported YAML flow map or alias"))
  }

  return match int.fromString(of: value) {
    Ok(number) => Ok(YamlInt(number)),
    Err(_) => Ok(YamlString(value)),
  }
}

function doubleQuoted(source: String, at: Int, accumulated: String): Result<String, YamlError> {
  if (at == string.length(of: source)) {
    return Ok(accumulated)
  }

  let character = string.slice(of: source, from: at, to: add(a: at, b: 1))
  if (character != "\\") {
    return doubleQuoted(source, at: add(a: at, b: 1), accumulated: accumulated + character)
  }

  let escapedAt = add(a: at, b: 1)
  if (escapedAt == string.length(of: source)) {
    return Err(YamlError(message: "trailing YAML escape"))
  }

  let escaped = string.slice(of: source, from: escapedAt, to: add(a: escapedAt, b: 1))
  let decoded = try match escaped {
    "\\" => Ok("\\"),
    "\"" => Ok("\""),
    "/" => Ok("/"),
    "n" => Ok("\n"),
    "t" => Ok("\t"),
    "r" => Ok(string.fromCodePoint(of: 13)),
    "0" => Ok(string.fromCodePoint(of: 0)),
    _ => Err(YamlError(message: "unsupported YAML quoted escape")),
  }

  return doubleQuoted(source, at: add(a: at, b: 2), accumulated: accumulated + decoded)
}

function parseFlowItems(source: Bytes, at: Int, depth: Int, reversed: List<YamlValue>): Result<List<YamlValue>, YamlError> {
  if (at >= bytes.length(of: source)) {
    return Ok(list.reverse(of: reversed))
  }
  let end = try fieldEnd(source, at, field: FlowItem, nesting: 0, initial: ScalarStart)
  let current = span(source, start: at, end)
  if (current == "") {
    return Err(YamlError(message: "empty YAML flow sequence item"))
  }
  let item = try parseScalar(value: current, depth)
  return parseFlowItems(
    source,
    at: add(a: end, b: 1),
    depth,
    reversed: list.prepend(item, onto: reversed),
  )
}
