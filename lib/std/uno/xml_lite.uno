import "uno:int" as int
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

type ParsedAttrs =
  | ParsedAttrs(attributes: List<XmlAttr>, at: Int, selfClosing: Bool)

type ParsedChildren =
  | ParsedChildren(children: List<XmlNode>, at: Int)

function add(a: Int, b: Int): Int {
  return match a + b | Ok(value) => value | Err(_) => panic("XML input index overflow")
}

function ch(source: String, at: Int): String {
  return string.slice(of: source, from: at, to: add(a: at, b: 1))
}

function prefix(source: String, at: Int, wanted: String): Predicate {
  return string.slice(of: source, from: at, to: add(a: at, b: string.length(of: wanted))) == wanted ? Yes : No
}

function space(value: String): Predicate {
  return value == " " || value == "\t" || value == string.fromCodePoint(of: 13) || value == "\n" ? Yes : No
}

function skipSpace(source: String, at: Int): Int {
  return at < string.length(of: source) && space(value: ch(source, at)) == Yes ? skipSpace(source, at: add(a: at, b: 1)) : at
}

function nameChar(value: String): Predicate {
  let allowed = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_:-."
  return match string.indexOf(of: allowed, needle: value, from: 0) | Some(_) => Yes | None => No
}

function parseName(source: String, at: Int): Result<ParsedString, XmlError> {
  let end = nameEnd(source, at)
  let first = ch(source, at)
  if (end == at || !string.indexOf(
    of: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_:",
    needle: first,
    from: 0,
  )) {
    return Err(XmlError(message: "expected XML name"))
  }

  return Ok(ParsedString(value: string.slice(of: source, from: at, to: end), at: end))
}

function nameEnd(source: String, at: Int): Int {
  return at < string.length(of: source) && nameChar(value: ch(source, at)) == Yes ? nameEnd(source, at: add(a: at, b: 1)) : at
}

function entity(raw: String): Result<String, XmlError> {
  return match raw {
    "lt" => Ok("<"),
    "gt" => Ok(">"),
    "amp" => Ok("&"),
    "quot" => Ok("\""),
    "apos" => Ok("'"),
    _ => match prefix(source: raw, at: 0, wanted: "#x") {
      Yes => codePoint(number: string.slice(of: raw, from: 2, to: string.length(of: raw)), base: 16),
      No => match prefix(source: raw, at: 0, wanted: "#X") {
        Yes => codePoint(number: string.slice(of: raw, from: 2, to: string.length(of: raw)), base: 16),
        No => match prefix(source: raw, at: 0, wanted: "#") {
          Yes => codePoint(number: string.slice(of: raw, from: 1, to: string.length(of: raw)), base: 10),
          No => Err(XmlError(message: "unknown XML entity")),
        },
      },
    },
  }
}

function codePoint(number: String, base: Int): Result<String, XmlError> {
  if (number == "") {
    return Err(XmlError(message: "empty numeric XML entity"))
  }

  let value = try readNumber(source: number, at: 0, base, acc: 0)
  if (value == 0 || value > 1114111 || value >= 55296 && value <= 57343 || value < 32 && value != 9 && value != 10 && value != 13) {
    return Err(XmlError(message: "invalid XML code point"))
  }

  return Ok(string.fromCodePoint(of: value))
}

function readNumber(source: String, at: Int, base: Int, acc: Int): Result<Int, XmlError> {
  if (at == string.length(of: source)) {
    return Ok(acc)
  }

  let digit = try match string.indexOf(of: "0123456789abcdef", needle: string.toLowerCase(of: ch(source, at)), from: 0) {
    Some(value) => Ok(value),
    None => Err(XmlError(message: "invalid numeric XML entity")),
  }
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

function decode(source: String, at: Int, accumulated: String): Result<String, XmlError> {
  if (at == string.length(of: source)) {
    return Ok(accumulated)
  }

  if (ch(source, at) == "&") {
    let stop = try match string.indexOf(of: source, needle: ";", from: add(a: at, b: 1)) {
      Some(value) => Ok(value),
      None => Err(XmlError(message: "unterminated XML entity")),
    }
    let value = try entity(raw: string.slice(of: source, from: add(a: at, b: 1), to: stop))

    return decode(source, at: add(a: stop, b: 1), accumulated: accumulated + value)
  }

  if (ch(source, at) == "<") {
    return Err(XmlError(message: "unexpected XML markup"))
  }

  return decode(source, at: add(a: at, b: 1), accumulated: accumulated + ch(source, at))
}

function quoted(source: String, at: Int): Result<ParsedString, XmlError> {
  let quote = ch(source, at)
  if (quote != "\"" && quote != "'") {
    return Err(XmlError(message: "XML attribute value must be quoted"))
  }

  let end = try match string.indexOf(of: source, needle: quote, from: add(a: at, b: 1)) {
    Some(value) => Ok(value),
    None => Err(XmlError(message: "unterminated XML attribute")),
  }
  let value = try decode(source: string.slice(of: source, from: add(a: at, b: 1), to: end), at: 0, accumulated: "")

  return Ok(ParsedString(value, at: add(a: end, b: 1)))
}

function attrs(source: String, at: Int, reversed: List<XmlAttr>): Result<ParsedAttrs, XmlError> {
  let position = skipSpace(source, at)
  if (prefix(source, at: position, wanted: "/>") == Yes) {
    return Ok(
      ParsedAttrs(
        attributes: list.reverse(of: reversed),
        at: add(a: position, b: 2),
        selfClosing: true,
      ),
    )
  }

  if (prefix(source, at: position, wanted: ">") == Yes) {
    return Ok(
      ParsedAttrs(
        attributes: list.reverse(of: reversed),
        at: add(a: position, b: 1),
        selfClosing: false,
      ),
    )
  }

  if (position == at || position >= string.length(of: source)) {
    return Err(XmlError(message: "invalid XML start tag"))
  }

  let name = try parseName(source, at: position)
  if (findAttr(attributes: reversed, name: name.value)) {
    return Err(XmlError(message: "duplicate XML attribute"))
  }

  let equal = skipSpace(source, at: name.at)
  if (ch(source, at: equal) != "=") {
    return Err(XmlError(message: "XML attribute is missing ="))
  }

  let value = try quoted(source, at: skipSpace(source, at: add(a: equal, b: 1)))
  return attrs(
    source,
    at: value.at,
    reversed: list.prepend(item: XmlAttr(name: name.value, value: value.value), onto: reversed),
  )
}

function findAttr(attributes: List<XmlAttr>, name: String): Option<XmlAttr> {
  return match attributes {
    [] => None,
    [first, ...rest] => first.name == name ? Some(first) : findAttr(attributes: rest, name),
  }
}

function skipComment(source: String, at: Int): Result<Int, XmlError> {
  let end = try match string.indexOf(of: source, needle: "-->", from: add(a: at, b: 4)) {
    Some(value) => Ok(value),
    None => Err(XmlError(message: "unterminated XML comment")),
  }
  return Ok(add(a: end, b: 3))
}

function children(source: String, at: Int, parent: String, depth: Int, reversed: List<XmlNode>): Result<ParsedChildren, XmlError> {
  if (at >= string.length(of: source)) {
    return Err(XmlError(message: "unclosed XML element"))
  }

  if (prefix(source, at, wanted: "</") == Yes) {
    let closing = try parseName(source, at: add(a: at, b: 2))
    let end = skipSpace(source, at: closing.at)
    if (closing.value != parent || !(prefix(source, at: end, wanted: ">") == Yes)) {
      return Err(XmlError(message: "mismatched XML closing tag"))
    }

    return Ok(ParsedChildren(children: list.reverse(of: reversed), at: add(a: end, b: 1)))
  }

  if (prefix(source, at, wanted: "<!--") == Yes) {
    let next = try skipComment(source, at)
    return children(source, at: next, parent, depth, reversed)
  }

  if (prefix(source, at, wanted: "<![CDATA[") == Yes) {
    let end = try match string.indexOf(of: source, needle: "]]>", from: add(a: at, b: 9)) {
      Some(value) => Ok(value),
      None => Err(XmlError(message: "unterminated CDATA")),
    }
    let value = string.slice(of: source, from: add(a: at, b: 9), to: end)

    return children(
      source,
      at: add(a: end, b: 3),
      parent,
      depth,
      reversed: list.prepend(item: XmlText(value), onto: reversed),
    )
  }

  if (prefix(source, at, wanted: "<") == Yes) {
    let element = try parseElement(source, at, depth: add(a: depth, b: 1))
    return children(
      source,
      at: element.at,
      parent,
      depth,
      reversed: list.prepend(item: element.node, onto: reversed),
    )
  }

  let end = try match string.indexOf(of: source, needle: "<", from: at) {
    Some(value) => Ok(value),
    None => Err(XmlError(message: "unclosed XML element")),
  }
  let text = try decode(source: string.slice(of: source, from: at, to: end), at: 0, accumulated: "")

  return children(
    source,
    at: end,
    parent,
    depth,
    reversed: list.prepend(item: XmlText(text), onto: reversed),
  )
}

function parseElement(source: String, at: Int, depth: Int): Result<Parsed, XmlError> {
  if (depth > 128) {
    return Err(XmlError(message: "XML nesting exceeds 128 levels"))
  }

  if (!(prefix(source, at, wanted: "<") == Yes)) {
    return Err(XmlError(message: "expected XML element"))
  }

  let name = try parseName(source, at: add(a: at, b: 1))
  let attributes = try attrs(source, at: name.at, reversed: [])
  if (attributes.selfClosing) {
    return Ok(
      Parsed(
        node: XmlElement(name: name.value, attributes: attributes.attributes, children: []),
        at: attributes.at,
      ),
    )
  }

  let contents = try children(source, at: attributes.at, parent: name.value, depth, reversed: [])
  return Ok(
    Parsed(
      node: XmlElement(name: name.value, attributes: attributes.attributes, children: contents.children),
      at: contents.at,
    ),
  )
}

export function parse(source: String): Result<XmlNode, XmlError> {
  let beginning = skipSpace(source, at: 0)
  if (prefix(source, at: beginning, wanted: "<?xml") == Yes && !string.indexOf(of: source, needle: "?>", from: beginning)) {
    return Err(XmlError(message: "unterminated XML declaration"))
  }

  let afterDeclaration = if (prefix(source, at: beginning, wanted: "<?xml") == Yes) {
    let end = match string.indexOf(of: source, needle: "?>", from: beginning) {
      Some(value) => value,
      None => panic("XML declaration was validated"),
    }
    produce skipSpace(source, at: add(a: end, b: 2))
  } else {
    produce beginning
  }
  let start = try skipLeadingComments(source, at: afterDeclaration)
  let root = try parseElement(source, at: start, depth: 1)
  let after = try skipLeadingComments(source, at: skipSpace(source, at: root.at))
  if (after != string.length(of: source)) {
    return Err(XmlError(message: "trailing XML content"))
  }

  return Ok(root.node)
}

function skipLeadingComments(source: String, at: Int): Result<Int, XmlError> {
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
      XmlElement(_, _, children) => Some(textContent(nodes: children, accumulated: "")),
      XmlText(_) => None,
    },
  }
}

function textContent(nodes: List<XmlNode>, accumulated: String): String {
  return match nodes {
    [] => accumulated,
    [first, ...rest] => match first {
      XmlText(value) => textContent(nodes: rest, accumulated: accumulated + value),
      XmlElement(_, _, nested) => textContent(
        nodes: rest,
        accumulated: accumulated + textContent(nodes: nested, accumulated: ""),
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
