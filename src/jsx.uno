// JSX source lowering. JSX owns free-text lexing, so it is expanded before
// the ordinary Uno lexer sees characters such as `$` or Unicode prose.

import "uno:string"
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "file:./util.uno" as util
import { type Pred, Yes, No } from "file:./util.uno"

export type ExpandResult =
  | Expanded(source: String)
  | ExpandFailed(at: Int, message: String)

type ElementR = ElementR(ok: Pred, text: String, end: Int, at: Int, message: String)
type AttrR = AttrR(
  ok: Pred,
  props: String,
  args: String,
  end: Int,
  selfClosing: Pred,
  at: Int,
  message: String,
)
type ChildrenR = ChildrenR(ok: Pred, items: String, end: Int, at: Int, message: String)

type ExpandStep =
  | ExpandDone(result: ExpandResult)
  | ExpandContinue(pos: Int, segmentStart: Int, segmentCodepointStart: Int, acc: String, nextLt: Int, nextSlash: Int, nextQuote: Int)

type ScanMove =
  | ScanAdvance(pos: Int, segmentStart: Int, segmentCodepointStart: Int, acc: String)
  | ScanFailure(at: Int, message: String)

function isAsciiAlphaByte(b: Int): Pred {
  return if ((b >= 65 && b <= 90) || (b >= 97 && b <= 122)) { produce Yes } else { produce No }
}

function isAsciiAlnumByte(b: Int): Pred {
  return if ((b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122)) { produce Yes } else { produce No }
}

export function expand(source: String): ExpandResult {
  if (!string.contains(of: source, substring: "<")) {
    return Expanded(source: source)
  }
  let sourceBytes = bytes.fromUtf8(of: source)
  return expandChunks(source: source, sourceBytes: sourceBytes, pos: 0, segmentStart: 0, segmentCodepointStart: 0, acc: "", nextLt: -1, nextSlash: -1, nextQuote: -1)
}

function expandChunks(
  source: String,
  sourceBytes: Bytes,
  pos: Int,
  segmentStart: Int,
  segmentCodepointStart: Int,
  acc: String,
  nextLt: Int,
  nextSlash: Int,
  nextQuote: Int,
): ExpandResult {
  return match expandFrom(
    source: source,
    sourceBytes: sourceBytes,
    pos: pos,
    segmentStart: segmentStart,
    segmentCodepointStart: segmentCodepointStart,
    acc: acc,
    nextLt: nextLt,
    nextSlash: nextSlash,
    nextQuote: nextQuote,
    fuel: 4096,
  ) {
    ExpandDone(result: result) => result,
    ExpandContinue(pos: next, segmentStart: nextSegment, segmentCodepointStart: nextCodepoint, acc: nextAcc, nextLt: lt, nextSlash: slash, nextQuote: quote) => expandChunks(
      source: source,
      sourceBytes: sourceBytes,
      pos: next,
      segmentStart: nextSegment,
      segmentCodepointStart: nextCodepoint,
      acc: nextAcc,
      nextLt: lt,
      nextSlash: slash,
      nextQuote: quote,
    ),
  }
}

function expandFrom(
  source: String,
  sourceBytes: Bytes,
  pos: Int,
  segmentStart: Int,
  segmentCodepointStart: Int,
  acc: String,
  nextLt: Int,
  nextSlash: Int,
  nextQuote: Int,
  fuel: Int,
): ExpandStep {
  let n = bytes.length(of: sourceBytes)
  if (!(pos < n)) {
    return ExpandDone(result: Expanded(source: if (acc == "") {
      produce source
    } else {
      produce acc + byteText(sourceBytes: sourceBytes, from: segmentStart, to: n)
    }))
  }
  let lt = nextIndex(sourceBytes: sourceBytes, needle: "<", from: pos, cached: nextLt)
  if (!(lt < n)) {
    return ExpandDone(result: Expanded(source: if (acc == "") {
      produce source
    } else {
      produce acc + byteText(sourceBytes: sourceBytes, from: segmentStart, to: n)
    }))
  }
  let slash = nextIndex(sourceBytes: sourceBytes, needle: "/", from: pos, cached: nextSlash)
  let quote = nextIndex(sourceBytes: sourceBytes, needle: "\"", from: pos, cached: nextQuote)
  let at = minIndex(a: lt, b: minIndex(a: slash, b: quote))
  let move = if (at == slash && byteAt(sourceBytes: sourceBytes, at: next(i: at)) == 47) {
    let end = indexOrEnd(sourceBytes: sourceBytes, needle: "\n", from: at)
    produce ScanAdvance(pos: end, segmentStart: segmentStart, segmentCodepointStart: segmentCodepointStart, acc: acc)
  } else if (at == quote) {
    let end = quotedEndBytes(sourceBytes: sourceBytes, pos: next(i: at), nextQuote: -1, nextBackslash: -1)
    produce ScanAdvance(pos: end, segmentStart: segmentStart, segmentCodepointStart: segmentCodepointStart, acc: acc)
  } else if (at == lt && (byteAt(sourceBytes: sourceBytes, at: next(i: at)) == 62
    || isAsciiAlphaByte(b: byteAt(sourceBytes: sourceBytes, at: next(i: at))) == Yes)
    && (at == 0 || isAsciiAlnumByte(b: byteAt(sourceBytes: sourceBytes, at: prev(i: at))) == No)) {
    // Element parsers and diagnostics use Unicode code-point positions, not bytes.
    let codepointAt = add(i: segmentCodepointStart, n: string.length(of: byteText(sourceBytes: sourceBytes, from: segmentStart, to: at)))
    let el = element(source: source, pos: codepointAt)
    if (el.ok == Yes) {
      let endByte = add(i: at, n: bytes.length(of: bytes.fromUtf8(of: string.slice(of: source, from: codepointAt, to: el.end))))
      produce ScanAdvance(
        pos: endByte,
        segmentStart: endByte,
        segmentCodepointStart: el.end,
        acc: acc + byteText(sourceBytes: sourceBytes, from: segmentStart, to: at) + el.text,
      )
    } else {
      produce ScanFailure(at: el.at, message: el.message)
    }
  } else {
    produce ScanAdvance(pos: next(i: at), segmentStart: segmentStart, segmentCodepointStart: segmentCodepointStart, acc: acc)
  }
  return match move {
    ScanFailure(at: errorAt, message: message) => ExpandDone(result: ExpandFailed(at: errorAt, message: message)),
    ScanAdvance(pos: nextPos, segmentStart: nextSegment, segmentCodepointStart: nextCodepoint, acc: nextAcc) => if (fuel <= 1) {
      produce ExpandContinue(pos: nextPos, segmentStart: nextSegment, segmentCodepointStart: nextCodepoint, acc: nextAcc, nextLt: lt, nextSlash: slash, nextQuote: quote)
    } else {
      produce expandFrom(
        source: source,
        sourceBytes: sourceBytes,
        pos: nextPos,
        segmentStart: nextSegment,
        segmentCodepointStart: nextCodepoint,
        acc: nextAcc,
        nextLt: lt,
        nextSlash: slash,
        nextQuote: quote,
        fuel: match fuel - 1 {
          Ok(value) => value,
          Err(_) => 1,
        },
      )
    },
  }
}

function nextIndex(sourceBytes: Bytes, needle: String, from: Int, cached: Int): Int {
  return if (cached < from) {
    produce indexOrEnd(sourceBytes: sourceBytes, needle: needle, from: from)
  } else {
    produce cached
  }
}

function indexOrEnd(sourceBytes: Bytes, needle: String, from: Int): Int {
  return match bytes.indexOf(in: sourceBytes, needle: bytes.fromUtf8(of: needle), from: from) {
    Some(at) => at,
    None => bytes.length(of: sourceBytes),
  }
}

function minIndex(a: Int, b: Int): Int {
  return if (a < b) { produce a } else { produce b }
}

function byteAt(sourceBytes: Bytes, at: Int): Int {
  return match bytes.readU8(of: sourceBytes, at: at) {
    Ok(value) => value,
    Err(_) => -1,
  }
}

function byteText(sourceBytes: Bytes, from: Int, to: Int): String {
  let part = bytes.slice(of: sourceBytes, from: from, to: to)
  // Web's TextDecoder omits an initial BOM. A non-BOM sentinel makes it
  // decode every leading BOM, including consecutive ones, without changing text.
  if (byteAt(sourceBytes: sourceBytes, at: from) == 239 && byteAt(sourceBytes: sourceBytes, at: next(i: from)) == 187
    && byteAt(sourceBytes: sourceBytes, at: add(i: from, n: 2)) == 191 && add(i: from, n: 2) < to) {
    return match bytes.toUtf8(of: bytes.concat(left: bytes.fromUtf8(of: "x"), right: part)) {
      Some(text) => string.slice(of: text, from: 1, to: string.length(of: text)),
      None => "",
    }
  }
  return match bytes.toUtf8(of: part) {
    Some(text) => text,
    None => "",
  }
}

function quotedEndBytes(sourceBytes: Bytes, pos: Int, nextQuote: Int, nextBackslash: Int): Int {
  let quote = nextIndex(sourceBytes: sourceBytes, needle: "\"", from: pos, cached: nextQuote)
  let escape = nextIndex(sourceBytes: sourceBytes, needle: "\\", from: pos, cached: nextBackslash)
  let at = minIndex(a: quote, b: escape)
  if (!(at < bytes.length(of: sourceBytes))) {
    return at
  } else if (at == escape) {
    return quotedEndBytes(sourceBytes: sourceBytes, pos: add(i: at, n: 2), nextQuote: quote, nextBackslash: escape)
  } else {
    return next(i: at)
  }
}

function element(source: String, pos: Int): ElementR {
  let nameStart = next(i: pos)
  let fragment = if (util.charAt(s: source, i: nameStart) == ">") { produce Yes } else { produce No }
  let nameEnd = if (fragment == Yes) { produce nameStart } else { produce nameEndAt(source: source, pos: nameStart) }
  let name = string.slice(of: source, from: nameStart, to: nameEnd)
  if (fragment == No && string.length(of: name) == 0) {
    return badElement(at: pos, message: "expected a JSX tag name after `<`")
  } else {
    let attrs = if (fragment == Yes) {
      produce AttrR(ok: Yes, props: "", args: "", end: next(i: nameStart), selfClosing: No, at: pos, message: "")
    } else {
      produce attributes(source: source, pos: nameEnd, props: "", args: "")
    }
    if (attrs.ok == No) {
      return badElement(at: attrs.at, message: attrs.message)
    } else if (attrs.selfClosing == Yes) {
      return ElementR(
        ok: Yes,
        text: openCall(name: name, fragment: fragment, props: attrs.props, args: attrs.args, children: ""),
        end: attrs.end,
        at: pos,
        message: "",
      )
    } else {
      let children = childItems(
        source: source,
        pos: attrs.end,
        tag: name,
        raw: if (name == "script" || name == "style") { produce Yes } else { produce No },
        items: "",
      )
      if (children.ok == No) {
        return badElement(at: children.at, message: children.message)
      } else {
        return ElementR(
          ok: Yes,
          text: openCall(
            name: name,
            fragment: fragment,
            props: attrs.props,
            args: attrs.args,
            children: children.items,
          ),
          end: children.end,
          at: pos,
          message: "",
        )
      }
    }
  }
}

function attributes(source: String, pos: Int, props: String, args: String): AttrR {
  let p = skipSpace(source: source, pos: pos)
  if (startsAt(source: source, pos: p, text: "/>") == Yes) {
    return AttrR(ok: Yes, props: props, args: args, end: add(i: p, n: 2), selfClosing: Yes, at: p, message: "")
  } else if (util.charAt(s: source, i: p) == ">") {
    return AttrR(ok: Yes, props: props, args: args, end: next(i: p), selfClosing: No, at: p, message: "")
  } else {
    let end = attrNameEnd(source: source, pos: p)
    let name = string.slice(of: source, from: p, to: end)
    if (string.length(of: name) == 0) {
      return AttrR(ok: No, props: props, args: args, end: p, selfClosing: No, at: p, message: "expected a JSX attribute, `/>`, or `>`")
    } else {
      let eq = skipSpace(source: source, pos: end)
      let value = if (util.charAt(s: source, i: eq) == "=") {
        produce attrValue(source: source, pos: skipSpace(source: source, pos: next(i: eq)))
      } else {
        produce ElementR(ok: Yes, text: "\"true\"", end: eq, at: p, message: "")
      }
      if (value.ok == No) {
        return AttrR(ok: No, props: props, args: args, end: value.end, selfClosing: No, at: value.at, message: value.message)
      } else {
        let prop = "Prop(name: \"" + util.escapeLiteral(s: name) + "\", value: " + value.text + ")"
        let arg = name + ": " + value.text
        return attributes(
          source: source,
          pos: value.end,
          props: appendItem(acc: props, item: prop),
          args: appendItem(acc: args, item: arg),
        )
      }
    }
  }
}

function attrValue(source: String, pos: Int): ElementR {
  let ch = util.charAt(s: source, i: pos)
  if (ch == "\"") {
    let end = quotedEnd(source: source, pos: next(i: pos), escaped: No)
    if (end <= pos || util.charAt(s: source, i: prev(i: end)) != "\"") {
      return badElement(at: pos, message: "unterminated JSX string attribute")
    } else {
      let value = string.slice(of: source, from: next(i: pos), to: prev(i: end))
      return ElementR(ok: Yes, text: "\"" + util.escapeLiteral(s: value) + "\"", end: end, at: pos, message: "")
    }
  } else if (ch == "{") {
    let close = braceEnd(source: source, pos: next(i: pos), depth: 0, quoted: No, escaped: No)
    if (close < 0) {
      return badElement(at: pos, message: "unclosed JSX attribute expression")
    } else {
      let inner = string.slice(of: source, from: next(i: pos), to: close)
      return match expand(source: inner) {
        ExpandFailed(at: at, message: message) => badElement(at: add(i: pos, n: at), message: message),
        Expanded(source: value) => ElementR(ok: Yes, text: "(" + value + ")", end: next(i: close), at: pos, message: ""),
      }
    }
  } else {
    return badElement(at: pos, message: "expected a string or `{ expr }` after `=` in JSX")
  }
}

function childItems(source: String, pos: Int, tag: String, raw: Pred, items: String): ChildrenR {
  let close = "</" + tag + ">"
  if (startsAt(source: source, pos: pos, text: close) == Yes) {
    return ChildrenR(ok: Yes, items: items, end: add(i: pos, n: string.length(of: close)), at: pos, message: "")
  } else if (!(pos < string.length(of: source))) {
    return ChildrenR(ok: No, items: items, end: pos, at: pos, message: "unclosed JSX element; expected `" + close + "`")
  } else if (startsAt(source: source, pos: pos, text: "${") == Yes) {
    let closeBrace = braceEnd(source: source, pos: add(i: pos, n: 2), depth: 0, quoted: No, escaped: No)
    if (closeBrace < 0) {
      return ChildrenR(ok: No, items: items, end: pos, at: pos, message: "unclosed JSX `${…}` splice")
    } else {
      let inner = string.slice(of: source, from: add(i: pos, n: 2), to: closeBrace)
      return match expand(source: inner) {
        ExpandFailed(at: at, message: message) => ChildrenR(ok: No, items: items, end: pos, at: add(i: pos, n: at), message: message),
        Expanded(source: value) => childItems(
          source: source,
          pos: next(i: closeBrace),
          tag: tag,
          raw: raw,
          items: appendItem(acc: items, item: "ui.node(of: (" + value + "))"),
        ),
      }
    }
  } else if (raw == No && looksLikeJsx(source: source, pos: pos) == Yes) {
    let nested = element(source: source, pos: pos)
    if (nested.ok == No) {
      return ChildrenR(ok: No, items: items, end: pos, at: nested.at, message: nested.message)
    } else {
      return childItems(
        source: source,
        pos: nested.end,
        tag: tag,
        raw: raw,
        items: appendItem(acc: items, item: nested.text),
      )
    }
  } else {
    let end = textEnd(source: source, pos: pos, close: close, raw: raw)
    let value = string.slice(of: source, from: pos, to: end)
    let nextItems = if (hasContent(text: value, pos: 0) == Yes) {
      produce appendItem(
        acc: items,
        item: "ui.text(of: \"" + util.escapeLiteral(s: value) + "\")",
      )
    } else {
      produce items
    }
    if (end <= pos) {
      return ChildrenR(ok: No, items: items, end: pos, at: pos, message: "JSX scanner made no progress")
    } else {
      return childItems(source: source, pos: end, tag: tag, raw: raw, items: nextItems)
    }
  }
}

function openCall(name: String, fragment: Pred, props: String, args: String, children: String): String {
  if (fragment == Yes) {
    return "ui.frag(children: [" + children + "])"
  } else if (util.isUpperIdent(name: name) == Yes) {
    let withChildren = if (children == "") { produce args } else { produce appendItem(acc: args, item: "children: [" + children + "]") }
    return decapitalize(name: name) + "(" + withChildren + ")"
  } else {
    return "ui.el(tag: \"" + util.escapeLiteral(s: name) + "\", props: [" + props
      + "], children: [" + children + "])"
  }
}

function looksLikeJsx(source: String, pos: Int): Pred {
  if (util.charAt(s: source, i: pos) != "<") {
    return No
  } else {
    let ch = util.charAt(s: source, i: next(i: pos))
    if (!(ch == ">") && util.isAlpha(ch) == No) {
      return No
    } else if (pos > 0) {
      let before = util.charAt(s: source, i: prev(i: pos))
      if (util.isAlpha(ch: before) == Yes || util.isDigit(ch: before) == Yes) {
        return No
      } else {
        return Yes
      }
    } else {
      return Yes
    }
  }
}

function textEnd(source: String, pos: Int, close: String, raw: Pred): Int {
  if (!(pos < string.length(of: source))) {
    return pos
  } else if (startsAt(source: source, pos: pos, text: close) == Yes
    || startsAt(source: source, pos: pos, text: "${") == Yes
    || (raw == No && looksLikeJsx(source: source, pos: pos) == Yes)) {
    return pos
  } else {
    return textEnd(source: source, pos: next(i: pos), close: close, raw: raw)
  }
}

function braceEnd(source: String, pos: Int, depth: Int, quoted: Pred, escaped: Pred): Int {
  if (!(pos < string.length(of: source))) {
    return -1
  } else {
    let ch = util.charAt(s: source, i: pos)
    if (quoted == Yes) {
      if (escaped == Yes) {
        return braceEnd(source: source, pos: next(i: pos), depth: depth, quoted: Yes, escaped: No)
      } else if (ch == "\\") {
        return braceEnd(source: source, pos: next(i: pos), depth: depth, quoted: Yes, escaped: Yes)
      } else if (ch == "\"") {
        return braceEnd(source: source, pos: next(i: pos), depth: depth, quoted: No, escaped: No)
      } else {
        return braceEnd(source: source, pos: next(i: pos), depth: depth, quoted: Yes, escaped: No)
      }
    } else if (ch == "\"") {
      return braceEnd(source: source, pos: next(i: pos), depth: depth, quoted: Yes, escaped: No)
    } else if (ch == "{") {
      return braceEnd(source: source, pos: next(i: pos), depth: add(i: depth, n: 1), quoted: No, escaped: No)
    } else if (ch == "}") {
      if (depth == 0) { return pos } else { return braceEnd(source: source, pos: next(i: pos), depth: prev(i: depth), quoted: No, escaped: No) }
    } else {
      return braceEnd(source: source, pos: next(i: pos), depth: depth, quoted: No, escaped: No)
    }
  }
}

function quotedEnd(source: String, pos: Int, escaped: Pred): Int {
  if (!(pos < string.length(of: source))) {
    return pos
  } else {
    let ch = util.charAt(s: source, i: pos)
    if (escaped == Yes) {
      return quotedEnd(source: source, pos: next(i: pos), escaped: No)
    } else if (ch == "\\") {
      return quotedEnd(source: source, pos: next(i: pos), escaped: Yes)
    } else if (ch == "\"") {
      return next(i: pos)
    } else {
      return quotedEnd(source: source, pos: next(i: pos), escaped: No)
    }
  }
}

function startsAt(source: String, pos: Int, text: String): Pred {
  let end = add(i: pos, n: string.length(of: text))
  if (end > string.length(of: source)) { return No } else if (string.slice(of: source, from: pos, to: end) == text) { return Yes } else { return No }
}

function skipSpace(source: String, pos: Int): Int {
  let ch = util.charAt(s: source, i: pos)
  if (ch == " " || ch == "\t" || ch == "\n") { return skipSpace(source: source, pos: next(i: pos)) } else { return pos }
}

function nameEndAt(source: String, pos: Int): Int {
  let ch = util.charAt(s: source, i: pos)
  if (util.isAlpha(ch) == Yes || util.isDigit(ch) == Yes) { return nameEndAt(source: source, pos: next(i: pos)) } else { return pos }
}

function attrNameEnd(source: String, pos: Int): Int {
  let ch = util.charAt(s: source, i: pos)
  if (util.isAlpha(ch) == Yes || util.isDigit(ch) == Yes || ch == "-") { return attrNameEnd(source: source, pos: next(i: pos)) } else { return pos }
}

function hasContent(text: String, pos: Int): Pred {
  if (!(pos < string.length(of: text))) { return No } else {
    let ch = util.charAt(s: text, i: pos)
    if (ch == " " || ch == "\t" || ch == "\n") { return hasContent(text: text, pos: next(i: pos)) } else { return Yes }
  }
}

function appendItem(acc: String, item: String): String {
  if (acc == "") { return item } else { return acc + ", " + item }
}

function badElement(at: Int, message: String): ElementR {
  return ElementR(ok: No, text: "", end: at, at: at, message: message)
}

function add(i: Int, n: Int): Int { return match i + n { Ok(v) => v, Err(_) => i } }
function next(i: Int): Int { return add(i: i, n: 1) }
function prev(i: Int): Int { return match i - 1 { Ok(v) => v, Err(_) => 0 } }

function decapitalize(name: String): String {
  let first = util.charAt(s: name, i: 0)
  let rest = string.slice(of: name, from: 1, to: string.length(of: name))
  if (first == "A") { return "a" + rest }
  if (first == "B") { return "b" + rest }
  if (first == "C") { return "c" + rest }
  if (first == "D") { return "d" + rest }
  if (first == "E") { return "e" + rest }
  if (first == "F") { return "f" + rest }
  if (first == "G") { return "g" + rest }
  if (first == "H") { return "h" + rest }
  if (first == "I") { return "i" + rest }
  if (first == "J") { return "j" + rest }
  if (first == "K") { return "k" + rest }
  if (first == "L") { return "l" + rest }
  if (first == "M") { return "m" + rest }
  if (first == "N") { return "n" + rest }
  if (first == "O") { return "o" + rest }
  if (first == "P") { return "p" + rest }
  if (first == "Q") { return "q" + rest }
  if (first == "R") { return "r" + rest }
  if (first == "S") { return "s" + rest }
  if (first == "T") { return "t" + rest }
  if (first == "U") { return "u" + rest }
  if (first == "V") { return "v" + rest }
  if (first == "W") { return "w" + rest }
  if (first == "X") { return "x" + rest }
  if (first == "Y") { return "y" + rest }
  if (first == "Z") { return "z" + rest }
  return name
}
