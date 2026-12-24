import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:list" as list
import "uno:string" as string

export type XmlAttr =
  | XmlAttr(name: String, value: String)

export type XmlNode =
  | XmlElement(name: String, attributes: List<XmlAttr>, children: List<XmlNode>)
  | XmlText(String)

export type XmlError =
  | XmlError(message: String)

type Predicate =
  | Yes
  | No

type Parsed =
  | Parsed(node: XmlNode, at: Int)

type ParsedString =
  | ParsedString(value: String, at: Int)

type ElementTag =
  | SelfClosing
  | OpenTag

type ParsedAttrs =
  | ParsedAttrs(attributes: List<XmlAttr>, at: Int, tag: ElementTag)

function add(a: Int, b: Int): Int {
  return match a + b | Ok(value) => value | Err(_) => a
}

let markup = bytes.fromUtf8(of: "<")
let ampersand = bytes.fromUtf8(of: "&")
let semicolon = bytes.fromUtf8(of: ";")
let cdataEnd = bytes.fromUtf8(of: "]]>")
let bom = "\u{FEFF}"
let noAttributes: List<XmlAttr> = []
let noChildren: List<XmlNode> = []
let noParts: List<String> = []

function ch(source: Bytes, at: Int): Int {
  return match bytes.readU8(of: source, at) | Ok(value) => value | Err(_) => -1
}

// All span boundaries are ASCII delimiters in a UTF-8 source. A decoder may
// consume a leading BOM, but inside the document it is ordinary text.
function span(source: Bytes, at: Int, end: Int): String {
  return utf8(part: bytes.slice(of: source, from: at, to: end))
}

function utf8(part: Bytes): String {
  let value = match bytes.toUtf8(of: part) {
    Some(text) => text,
    None => "",
  }
  return ch(source: part, at: 0) == 239 && string.utf8ByteLength(of: value) < bytes.length(of: part) ? bom + value : value
}

function prefix(source: Bytes, at: Int, wanted: String): Predicate {
  let needle = bytes.fromUtf8(of: wanted)
  return bytes.slice(of: source, from: at, to: add(a: at, b: bytes.length(of: needle))) == needle ? Yes : No
}

function skipSpace(source: Bytes, at: Int): Int {
  return match ch(source, at) {
    9 | 10 | 13 | 32 => skipSpace(source, at: add(a: at, b: 1)),
    _ => at,
  }
}

function nameStart(value: Int): Predicate {
  return value >= 65 && value <= 90 || value >= 97 && value <= 122 || value == 95 || value == 58 ? Yes : No
}

function parseName(source: Bytes, at: Int): Result<Int, XmlError> {
  if (nameStart(value: ch(source, at)) == No) {
    return Err(XmlError(message: "expected XML name"))
  }

  return Ok(nameEnd(source, at: add(a: at, b: 1)))
}

function nameEnd(source: Bytes, at: Int): Int {
  let value = ch(source, at)
  return nameStart(value) == Yes || value >= 48 && value <= 57 || value == 45 || value == 46 ? nameEnd(source, at: add(a: at, b: 1)) : at
}

function entity(raw: String): Result<String, XmlError> {
  return match raw {
    "lt" => Ok("<"),
    "gt" => Ok(">"),
    "amp" => Ok("&"),
    "quot" => Ok("\""),
    "apos" => Ok("'"),
    _ => {
      let number = bytes.fromUtf8(of: raw)
      if (ch(source: number, at: 0) != 35) {
        produce Err(XmlError(message: "unknown XML entity"))
      }
      let radix = ch(source: number, at: 1)
      produce radix == 120 || radix == 88 ? codePoint(number, at: 2, base: 16) : codePoint(number, at: 1, base: 10)
    },
  }
}

function codePoint(number: Bytes, at: Int, base: Int): Result<String, XmlError> {
  if (at == bytes.length(of: number)) {
    return Err(XmlError(message: "empty numeric XML entity"))
  }

  let value = try readNumber(source: number, at, base, acc: 0)
  if (value == 65534 || value == 65535 || value > 1114111 || value >= 55296 && value <= 57343 || value < 32 && value != 9 && value != 10 && value != 13) {
    return Err(XmlError(message: "invalid XML code point"))
  }

  return match string.fromCodePoint(of: value) {
    Ok(text) => Ok(text),
    Err(_) => Err(XmlError(message: "invalid XML code point")),
  }
}

function readNumber(source: Bytes, at: Int, base: Int, acc: Int): Result<Int, XmlError> {
  if (at == bytes.length(of: source)) {
    return Ok(acc)
  }

  let octet = ch(source, at)
  let digit = if (octet >= 48 && octet <= 57) {
    produce add(a: octet, b: -48)
  } else if (octet >= 65 && octet <= 70) {
    produce add(a: octet, b: -55)
  } else if (octet >= 97 && octet <= 102) {
    produce add(a: octet, b: -87)
  } else { produce 16 }
  if (digit >= base || acc > 1114111) {
    return Err(XmlError(message: "invalid numeric XML entity"))
  }

  let product = try match acc * base {
    Ok(value) => Ok(value),
    Err(_) => Err(XmlError(message: "numeric XML entity overflow")),
  }
  let next = try match product + digit {
    Ok(value) => Ok(value),
    Err(_) => Err(XmlError(message: "numeric XML entity overflow")),
  }

  return readNumber(source, at: add(a: at, b: 1), base, acc: next)
}

function decode(source: Bytes, at: Int, reversed: List<String>): Result<String, XmlError> {
  return match bytes.indexOf(in: source, needle: ampersand, from: at) {
    None => {
      if (at == 0) {
        produce Ok(utf8(part: source))
      }
      let last = span(source, at, end: bytes.length(of: source))
      produce Ok(string.join(items: list.reverse(of: list.prepend(item: last, onto: reversed)), separator: ""))
    },
    Some(start) => {
      let after = add(a: start, b: 1)
      let stop = try match bytes.indexOf(in: source, needle: semicolon, from: after) {
        Some(value) => Ok(value),
        None => Err(XmlError(message: "unterminated XML entity")),
      }
      let value = try entity(raw: span(source, at: after, end: stop))
      let parts = list.prepend(item: span(source, at, end: start), onto: reversed)
      produce decode(source, at: add(a: stop, b: 1), reversed: list.prepend(item: value, onto: parts))
    },
  }
}

function quoted(source: Bytes, at: Int): Result<ParsedString, XmlError> {
  let quote = ch(source, at)
  if (quote != 34 && quote != 39) {
    return Err(XmlError(message: "XML attribute value must be quoted"))
  }

  let start = add(a: at, b: 1)
  let end = try match bytes.indexOf(in: source, needle: bytes.slice(of: source, from: at, to: start), from: start) {
    Some(value) => Ok(value),
    None => Err(XmlError(message: "unterminated XML attribute")),
  }
  let raw = bytes.slice(of: source, from: start, to: end)
  if (bytes.indexOf(in: raw, needle: markup, from: 0)) {
    return Err(XmlError(message: "unexpected XML markup"))
  }
  let value = try decode(source: raw, at: 0, reversed: noParts)

  return Ok(ParsedString(value, at: add(a: end, b: 1)))
}

function attrs(source: Bytes, at: Int, reversed: List<XmlAttr>): Result<ParsedAttrs, XmlError> {
  let position = skipSpace(source, at)
  let delimiter = ch(source, at: position)
  if (delimiter == 47 && ch(source, at: add(a: position, b: 1)) == 62) {
    return Ok(
      ParsedAttrs(
        attributes: list.reverse(of: reversed),
        at: add(a: position, b: 2),
        tag: SelfClosing,
      ),
    )
  }

  if (delimiter == 62) {
    return Ok(
      ParsedAttrs(
        attributes: list.reverse(of: reversed),
        at: add(a: position, b: 1),
        tag: OpenTag,
      ),
    )
  }

  if (position == at || position >= bytes.length(of: source)) {
    return Err(XmlError(message: "invalid XML start tag"))
  }

  let end = try parseName(source, at: position)
  let name = span(source, at: position, end)
  if (findAttr(attributes: reversed, name)) {
    return Err(XmlError(message: "duplicate XML attribute"))
  }

  let equal = skipSpace(source, at: end)
  if (ch(source, at: equal) != 61) {
    return Err(XmlError(message: "XML attribute is missing ="))
  }

  let value = try quoted(source, at: skipSpace(source, at: add(a: equal, b: 1)))
  return attrs(
    source,
    at: value.at,
    reversed: list.prepend(item: XmlAttr(name, value: value.value), onto: reversed),
  )
}

function findAttr(attributes: List<XmlAttr>, name: String): Option<XmlAttr> {
  return match attributes {
    [] => None,
    [first, ...rest] => first.name == name ? Some(first) : findAttr(attributes: rest, name),
  }
}

function skipComment(source: Bytes, at: Int): Result<Int, XmlError> {
  let end = try match bytes.indexOf(in: source, needle: bytes.fromUtf8(of: "--"), from: add(a: at, b: 4)) {
    Some(value) => Ok(value),
    None => Err(XmlError(message: "unterminated XML comment")),
  }
  if (ch(source, at: add(a: end, b: 2)) != 62) {
    return Err(XmlError(message: "invalid -- in XML comment"))
  }
  return Ok(add(a: end, b: 3))
}

function characterData(raw: Bytes): Result<String, XmlError> {
  let value = utf8(part: raw)
  if (string.contains(of: value, substring: "]]>")) {
    return Err(XmlError(message: "unexpected ]]> in XML text"))
  }
  return string.contains(of: value, substring: "&") ? decode(source: raw, at: 0, reversed: noParts) : Ok(value)
}

function children(source: Bytes, at: Int, parent: String, attributes: List<XmlAttr>, depth: Int, nodes: List<XmlNode>): Result<Parsed, XmlError> {
  let tag = try match bytes.indexOf(in: source, needle: markup, from: at) {
    Some(value) => Ok(value),
    None => Err(XmlError(message: "unclosed XML element")),
  }
  let beforeTag = if (tag == at) {
    produce nodes
  } else {
    let text = try characterData(raw: bytes.slice(of: source, from: at, to: tag))
    produce list.append(item: XmlText(text), onto: nodes)
  }
  let nextByte = ch(source, at: add(a: tag, b: 1))
  if (nextByte == 47) {
    let start = add(a: tag, b: 2)
    let afterName = add(a: start, b: string.length(of: parent))
    let end = skipSpace(source, at: afterName)
    if (ch(source, at: end) != 62 || prefix(source, at: start, wanted: parent) == No) {
      return Err(XmlError(message: "mismatched XML closing tag"))
    }

    return Ok(Parsed(node: XmlElement(name: parent, attributes, children: beforeTag), at: add(a: end, b: 1)))
  }

  if (nextByte == 33 && prefix(source, at: tag, wanted: "<!--") == Yes) {
    let next = try skipComment(source, at: tag)
    return children(source, at: next, parent, attributes, depth, nodes: beforeTag)
  }

  if (nextByte == 33 && prefix(source, at: tag, wanted: "<![CDATA[") == Yes) {
    let end = try match bytes.indexOf(in: source, needle: cdataEnd, from: add(a: tag, b: 9)) {
      Some(value) => Ok(value),
      None => Err(XmlError(message: "unterminated CDATA")),
    }
    let value = span(source, at: add(a: tag, b: 9), end)

    return children(
      source,
      at: add(a: end, b: 3),
      parent,
      attributes,
      depth,
      nodes: list.append(item: XmlText(value), onto: beforeTag),
    )
  }

  let element = try parseElement(source, at: tag, depth: add(a: depth, b: 1))
  return children(
    source,
    at: element.at,
    parent,
    attributes,
    depth,
    nodes: list.append(item: element.node, onto: beforeTag),
  )
}

function parseElement(source: Bytes, at: Int, depth: Int): Result<Parsed, XmlError> {
  if (depth > 128) {
    return Err(XmlError(message: "XML nesting exceeds 128 levels"))
  }

  let start = add(a: at, b: 1)
  let end = try parseName(source, at: start)
  let name = span(source, at: start, end)
  if (ch(source, at: end) == 62) {
    return children(source, at: add(a: end, b: 1), parent: name, attributes: noAttributes, depth, nodes: noChildren)
  }
  let attributes = try attrs(source, at: end, reversed: noAttributes)
  if (attributes.tag == SelfClosing) {
    return Ok(
      Parsed(
        node: XmlElement(name, attributes: attributes.attributes, children: noChildren),
        at: attributes.at,
      ),
    )
  }

  return children(source, at: attributes.at, parent: name, attributes: attributes.attributes, depth, nodes: noChildren)
}

export function parse(source: String): Result<XmlNode, XmlError> {
  let input = bytes.fromUtf8(of: source)
  let beginning = prefix(source: input, at: 0, wanted: bom) == Yes ? 3 : 0
  let afterDeclaration = if (prefix(source: input, at: beginning, wanted: "<?xml") == Yes) {
    let end = try match bytes.indexOf(in: input, needle: bytes.fromUtf8(of: "?>"), from: beginning) {
      Some(value) => Ok(value),
      None => Err(XmlError(message: "unterminated XML declaration")),
    }
    produce add(a: end, b: 2)
  } else {
    produce beginning
  }
  let start = try skipLeadingComments(source: input, at: skipSpace(source: input, at: afterDeclaration))
  if (ch(source: input, at: start) != 60) {
    return Err(XmlError(message: "expected XML element"))
  }
  let root = try parseElement(source: input, at: start, depth: 1)
  let after = try skipLeadingComments(source: input, at: skipSpace(source: input, at: root.at))
  if (after != bytes.length(of: input)) {
    return Err(XmlError(message: "trailing XML content"))
  }

  return Ok(root.node)
}

function skipLeadingComments(source: Bytes, at: Int): Result<Int, XmlError> {
  if (prefix(source, at, wanted: "<!--") == Yes) {
    let next = try skipComment(source, at)
    return skipLeadingComments(source, at: skipSpace(source, at: next))
  }

  return Ok(at)
}

export function childrenByTag(of: XmlNode, tag: String): List<XmlNode> {
  return match of {
    XmlText(_) => [],
    XmlElement(_, _, children) => collectByTag(nodes: children, tag, reversed: []),
  }
}

function collectByTag(nodes: List<XmlNode>, tag: String, reversed: List<XmlNode>): List<XmlNode> {
  return match nodes {
    [] => list.reverse(of: reversed),
    [first, ...rest] => match first {
      XmlElement(name, _, _) => collectByTag(
        nodes: rest,
        tag,
        reversed: name == tag ? list.prepend(item: first, onto: reversed) : reversed,
      ),
      XmlText(_) => collectByTag(nodes: rest, tag, reversed),
    },
  }
}

export function childText(of: XmlNode, tag: String): Option<String> {
  return match childrenByTag(of, tag) {
    [] => None,
    [first, ..._] => match first {
      XmlElement(_, _, children) => Some(textContent(nodes: children, reversed: [])),
      XmlText(_) => None,
    },
  }
}

function textContent(nodes: List<XmlNode>, reversed: List<String>): String {
  return match nodes {
    [] => string.join(items: list.reverse(of: reversed), separator: ""),
    [first, ...rest] => match first {
      XmlText(value) => textContent(nodes: rest, reversed: list.prepend(item: value, onto: reversed)),
      XmlElement(_, _, nested) => textContent(
        nodes: list.fold(
          over: list.reverse(of: nested),
          from: rest,
          with: (accumulated: List<XmlNode>, item: XmlNode) => list.prepend(item, onto: accumulated),
        ),
        reversed,
      ),
    },
  }
}

export function escapeXml(text: String): String {
  return string.replaceAll(
    of: string.replaceAll(
      of: string.replaceAll(
        of: string.replaceAll(
          of: string.replaceAll(of: text, target: "&", with: "&amp;"),
          target: "<",
          with: "&lt;",
        ),
        target: ">",
        with: "&gt;",
      ),
      target: "\"",
      with: "&quot;",
    ),
    target: "'",
    with: "&apos;",
  )
}
