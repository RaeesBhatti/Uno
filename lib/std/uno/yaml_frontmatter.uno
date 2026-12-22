import "uno:dict" as dict
import { type Dict } from "uno:dict"
import "uno:int" as int
import "uno:list" as list
import "uno:string" as string

export type YamlValue =
  | YamlNull
  | YamlBool(Bool)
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

type Lines =
  | Lines(front: List<String>, body: List<String>, closed: Bool)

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
  return indentAt(line, at: 0)
}

function indentAt(line: String, at: Int): Prefix {
  if (at < string.length(of: line) && string.slice(of: line, from: at, to: add(a: at, b: 1)) == " ") {
    return indentAt(line, at: add(a: at, b: 1))
  }

  return Prefix(indent: at, content: tail(text: line, count: at))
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
    [] => Lines(front: list.reverse(of: front), body: [], closed: false),
    [line, ...rest] => {
      if (trimLine(line) == "---") {
        produce Lines(front: list.reverse(of: front), body: rest, closed: true)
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
      if (!extracted.closed) {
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

      let colon = try match string.indexOf(of: current.content, needle: ":", from: 0) {
        Some(position) => Ok(position),
        None => Err(YamlError(message: "YAML mapping entry needs a colon")),
      }
      let key = string.trim(of: head(text: current.content, count: colon))
      if (key == "" || dict.get(dict: values, key)) {
        produce Err(YamlError(message: "empty or duplicate YAML mapping key"))
      }

      let inline = string.trim(of: tail(text: current.content, count: add(a: colon, b: 1)))
      let entry = try parseEntry(value: inline, following: rest, parentIndent: expected, depth)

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
      if (current.indent < expected) {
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

      let inline = string.trim(of: tail(text: current.content, count: 2))
      let mapping = inline == "" ? false : (match string.indexOf(of: inline, needle: ": ", from: 0) {
        Some(_) => true,
        None => string.slice(
          of: inline,
          from: sub(a: string.length(of: inline), b: 1),
          to: string.length(of: inline),
        ) == ":",
      })
      let entry = if (inline != "" && mapping && head(text: inline, count: 1) != "\"" && head(text: inline, count: 1) != "'") {
        let nextIndent = add(a: expected, b: 2)
        produce try parseBlock(
          lines: list.prepend(item: spaces(count: nextIndent, accumulated: "") + inline, onto: rest),
          expected: nextIndent,
          depth: add(a: depth, b: 1),
        )
      } else {
        produce try parseEntry(value: inline, following: rest, parentIndent: expected, depth)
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

function parseEntry(value: String, following: List<String>, parentIndent: Int, depth: Int): Result<Parsed, YamlError> {
  if (value == "|" || value == ">" || value == "|-" || value == ">-") {
    let block = collectBlock(lines: following, parentIndent, style: value, contentIndent: -1, accumulated: "")
    return Ok(Parsed(value: YamlString(block.value), rest: block.rest))
  }

  if (value == "") {
    return match meaningful(lines: following) {
      [] => Ok(Parsed(value: YamlNull, rest: following)),
      [line, ..._] => {
        let next = indent(line)
        if (next.indent <= parentIndent) {
          produce Ok(Parsed(value: YamlNull, rest: following))
        }

        produce parseBlock(lines: following, expected: next.indent, depth: add(a: depth, b: 1))
      },
    }
  }

  let scalar = try parseScalar(value)
  return Ok(Parsed(value: scalar, rest: following))
}

function collectBlock(lines: List<String>, parentIndent: Int, style: String, contentIndent: Int, accumulated: String): Block {
  return match lines {
    [] => Block(value: finishBlock(value: accumulated, style), rest: []),
    [line, ...rest] => {
      let current = indent(line)
      if (current.indent <= parentIndent && string.trim(of: line) != "") {
        produce Block(value: finishBlock(value: accumulated, style), rest: lines)
      }

      let baseIndent = contentIndent < 0 && string.trim(of: line) != "" ? current.indent : contentIndent
      let next = if (string.trim(of: line) == "") {
        produce accumulated + "\n"
      } else {
        let separator = accumulated == "" || head(text: style, count: 1) == "|" || string.slice(
          of: accumulated,
          from: sub(a: string.length(of: accumulated), b: 1),
          to: string.length(of: accumulated),
        ) == "\n" ? accumulated == "" ? "" : "\n" : " "
        let text = string.slice(of: line, from: baseIndent, to: string.length(of: line))

        produce accumulated + separator + text
      }

      produce collectBlock(lines: rest, parentIndent, style, contentIndent: baseIndent, accumulated: next)
    },
  }
}

function finishBlock(value: String, style: String): String {
  if (value == "") {
    return value
  }

  let trimmed = stripTrailingNewlines(value)
  return string.slice(of: style, from: 1, to: string.length(of: style)) == "-" ? trimmed : trimmed + "\n"
}

function stripTrailingNewlines(value: String): String {
  let length = string.length(of: value)
  return length > 0 && string.slice(of: value, from: sub(a: length, b: 1), to: length) == "\n" ? stripTrailingNewlines(value: string.slice(of: value, from: 0, to: sub(a: length, b: 1))) : value
}

function parseScalar(value: String): Result<YamlValue, YamlError> {
  let length = string.length(of: value)
  if (value == "null" || value == "~") {
    return Ok(YamlNull)
  }

  if (value == "true") {
    return Ok(YamlBool(true))
  }

  if (value == "false") {
    return Ok(YamlBool(false))
  }

  if (head(text: value, count: 1) == "\"") {
    if (length < 2 || string.slice(of: value, from: sub(a: length, b: 1), to: length) != "\"") {
      return Err(YamlError(message: "unterminated quoted YAML scalar"))
    }

    let inner = string.slice(of: value, from: 1, to: sub(a: length, b: 1))
    let decoded = try doubleQuoted(source: inner, at: 0, accumulated: "")

    return Ok(YamlString(decoded))
  }

  if (head(text: value, count: 1) == "'") {
    if (length < 2 || string.slice(of: value, from: sub(a: length, b: 1), to: length) != "'") {
      return Err(YamlError(message: "unterminated quoted YAML scalar"))
    }

    return Ok(
      YamlString(
        string.replaceAll(
          of: string.slice(of: value, from: 1, to: sub(a: length, b: 1)),
          target: "''",
          with: "'",
        ),
      ),
    )
  }

  if (head(text: value, count: 1) == "[") {
    if (length < 2 || string.slice(of: value, from: sub(a: length, b: 1), to: length) != "]") {
      return Err(YamlError(message: "unclosed YAML flow sequence"))
    }

    let inner = string.trim(of: string.slice(of: value, from: 1, to: sub(a: length, b: 1)))
    if (inner == "") {
      return Ok(YamlList([]))
    }

    let items = try parseFlowItems(source: inner, at: 0, current: "", quote: "", escaped: false, reversed: [])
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

function parseFlowItems(source: String, at: Int, current: String, quote: String, escaped: Bool, reversed: List<YamlValue>): Result<List<YamlValue>, YamlError> {
  if (at == string.length(of: source)) {
    if (quote != "" || string.trim(of: current) == "") {
      return Err(YamlError(message: "unterminated or empty YAML flow sequence item"))
    }

    let last = try parseScalar(value: string.trim(of: current))
    return Ok(list.reverse(of: list.prepend(item: last, onto: reversed)))
  }

  let character = string.slice(of: source, from: at, to: add(a: at, b: 1))
  let next = add(a: at, b: 1)
  if (character == "," && quote == "") {
    if (string.trim(of: current) == "") {
      return Err(YamlError(message: "empty YAML flow sequence item"))
    }

    let item = try parseScalar(value: string.trim(of: current))
    return parseFlowItems(
      source,
      at: next,
      current: "",
      quote: "",
      escaped: false,
      reversed: list.prepend(item, onto: reversed),
    )
  }

  let nextQuote = quoteAfter(quote, character, escaped)
  return parseFlowItems(
    source,
    at: next,
    current: current + character,
    quote: nextQuote,
    escaped: quote == "\"" && character == "\\" && !escaped,
    reversed,
  )
}

function quoteAfter(quote: String, character: String, escaped: Bool): String {
  if (escaped) {
    return quote
  }

  if (quote == "" && (character == "\"" || character == "'")) {
    return character
  }

  if (quote == character) {
    return ""
  }

  return quote
}
