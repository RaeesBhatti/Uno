// uno:html — target-neutral typed HTML tree and JSX renderer.
//
// This module deliberately contains no DOM or host effects. Native servers
// and web programs can build the same safe tree with Uno JSX; the optional UI package adds
// reactive browser bindings at the layer above it.

import "uno:list"
import "uno:string"
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:text/builder" as textBuilder
import { type =Builder, Appended, LimitExceeded } from "uno:text/builder"

export type Prop = Prop(name: String, value: String)

/// Why a tree is not HTML: an unsafe tag or attribute name, or children that the
/// element cannot have.
export type HtmlError = HtmlError(message: String)

export type Node =
  | El(private name: String, props: List<Prop>, children: List<Node>)
  | Text(value: String)
  | Frag(children: List<Node>)
  /// Trusted, already-rendered markup. Keep private data out of this boundary.
  | Raw(private html: String)
  /// An element that `el` rejected. `render` reports `error` for the whole tree.
  | Malformed(private error: HtmlError)

/// JSX element constructor. HTML grammar is ASCII case-insensitive; output
/// preserves the supplied spelling. An invalid element becomes a node that
/// `render` rejects.
export function el(tag: String, props: List<Prop>, children: List<Node>): Node {
  return match validElement(tag: tag, props: props, children: children) {
    Ok(_) => El(name: tag, props: props, children: children),
    Err(error) => Malformed(error: error),
  }
}

function validElement(tag: String, props: List<Prop>, children: List<Node>): Result<void, HtmlError> {
  try requireSafeName(value: tag, kind: "tag")
  try validateProps(props: props)
  return requireChildren(tag: tag, children: children)
}

/// Whether `el` accepts this element. Adapters with their own node type apply
/// the same HTML grammar without building a `Node`.
export function validateElement(tag: String, attributes: List<String>, children: List<Node>): Result<void, HtmlError> {
  try requireSafeName(value: tag, kind: "tag")
  try validateAttributes(names: attributes)
  return requireChildren(tag: tag, children: children)
}

function validateAttributes(names: List<String>): Result<void, HtmlError> {
  return match names {
    [] => Ok(void),
    [name, ...rest] => match requireSafeName(value: name, kind: "attribute") {
      Err(error) => Err(error),
      Ok(_) => validateAttributes(names: rest),
    },
  }
}
function requireChildren(tag: String, children: List<Node>): Result<void, HtmlError> {
  return match classifyElement(name: tag) {
    VoidElement => match children {
      [] => Ok(void),
      [_, ..._] => Err(HtmlError(message: "void element `" + tag + "` must not have children")),
    },
    RawTextElement => validateRawChildren(children: children),
    NormalElement => Ok(void),
  }
}

/// Construct an attribute. `el` validates its name.
export function prop(name: String, value: String): Prop {
  return Prop(name: name, value: value)
}

export function text(of: String): Node {
  return Text(value: of)
}

/// JSX holes are Node-only in the target-neutral renderer. Dynamic text must
/// be explicit (`${ui.text(of: value)}`), making trusted Raw impossible to
/// introduce accidentally through a String.
export function node(of: Node): Node {
  return of
}

export function frag(children: List<Node>): Node {
  return Frag(children: children)
}

/// A node that `render` rejects with `error`, for adapters with their own node type.
export function malformed(error: HtmlError): Node {
  return Malformed(error: error)
}

export function raw(trustedHtml: String): Node {
  return Raw(html: trustedHtml)
}

export function render(node: Node): Result<String, HtmlError> {
  return renderTasks(tasks: [Visit(node: node)])
}

export function escape(value: String): String {
  return match renderTasks(tasks: [scan(value: value)]) {
    Ok(escaped) => escaped,
    // Unreachable: only an element can be malformed.
    Err(_) => "",
  }
}

type RawBoundary = AfterLessThan | NoLessThan

// A pending list represents traversal continuations on the heap. Siblings,
// properties and deep trees all advance through the same self-tail loop.
type Task =
  | Visit(node: Node)
  | Children(nodes: List<Node>)
  | RawChildren(nodes: List<Node>, boundary: RawBoundary)
  | RawScan(source: String, input: Bytes, at: Int, end: Int, remaining: List<Node>, boundary: RawBoundary)
  | Properties(props: List<Prop>)
  | AfterOpening(name: String, children: List<Node>)
  | Closing(name: String)
  | Literal(value: String)
  | Scan(source: String, input: Bytes, at: Int, end: Int, specials: Specials)

// `Slice` copies a run of source bytes that needs no escaping; one output
// step per run instead of one per byte (toolchain request R6).
type Output =
  | End
  | Chunk(value: String, pending: List<Task>)
  | Slice(source: String, from: Int, to: Int, pending: List<Task>)
  | Rejected(error: HtmlError)

function scan(value: String): Task {
  let input = bytes.fromUtf8(of: value)
  let end = bytes.length(of: input)
  return Scan(source: value, input: input, at: 0, end: end, specials: nextSpecials(
    specials: Specials(amp: -1, lt: -1, gt: -1, quot: -1, apos: -1), input: input, at: 0, end: end,
  ))
}

// Offsets of the next byte of each kind that text escaping rewrites (`end`
// when none remains). Each is searched natively and only after it has been
// passed, so scanning a value stays linear in its length.
type Specials = Specials(amp: Int, lt: Int, gt: Int, quot: Int, apos: Int)

let ampersand: Bytes = bytes.fromUtf8(of: "&")
let lessThan: Bytes = bytes.fromUtf8(of: "<")
let greaterThan: Bytes = bytes.fromUtf8(of: ">")
let quotation: Bytes = bytes.fromUtf8(of: "\"")
let apostrophe: Bytes = bytes.fromUtf8(of: "'")

function nextSpecials(specials: Specials, input: Bytes, at: Int, end: Int): Specials {
  return Specials(
    amp: nextAt(previous: specials.amp, needle: ampersand, input: input, at: at, end: end),
    lt: nextAt(previous: specials.lt, needle: lessThan, input: input, at: at, end: end),
    gt: nextAt(previous: specials.gt, needle: greaterThan, input: input, at: at, end: end),
    quot: nextAt(previous: specials.quot, needle: quotation, input: input, at: at, end: end),
    apos: nextAt(previous: specials.apos, needle: apostrophe, input: input, at: at, end: end),
  )
}

function nextAt(previous: Int, needle: Bytes, input: Bytes, at: Int, end: Int): Int {
  return if (previous >= at) { produce previous } else {
    produce match bytes.indexOf(in: input, needle: needle, from: at) {
      Some(found) => found,
      None => end,
    }
  }
}

function smallest(left: Int, right: Int): Int {
  return if (left < right) { produce left } else { produce right }
}

/// Offset just after the first `<` at or after `at`, or `end`. A raw run
/// stops there so the next step can inspect the byte that follows `<`.
function rawRunEnd(input: Bytes, at: Int, end: Int): Int {
  return match bytes.indexOf(in: input, needle: lessThan, from: at) {
    Some(found) => exactAdd(left: found, right: 1),
    None => end,
  }
}

// The size pass and write pass consume this one serialization authority.
// UTF-8 conversion happens once per source value per pass, never per byte.
function nextOutput(tasks: List<Task>): Output {
  return match tasks {
    [] => End,
    [Literal(value), ...rest] => Chunk(value: value, pending: rest),
    [Visit(Text(value)), ...rest] => nextOutput(tasks: list.prepend(item: scan(value: value), onto: rest)),
    [Visit(Raw(html)), ...rest] => Chunk(value: html, pending: rest),
    [Visit(Malformed(error)), ..._] => Rejected(error: error),
    [Visit(Frag(children)), ...rest] => nextOutput(tasks: list.prepend(item: Children(nodes: children), onto: rest)),
    [Visit(El(name, props, children)), ...rest] => Chunk(value: "<", pending: list.prepend(
      item: Literal(value: name), onto: list.prepend(
        item: Properties(props: props), onto: list.prepend(
          item: AfterOpening(name: name, children: children), onto: rest,
        ),
      ),
    )),
    [Children([]), ...rest] => nextOutput(tasks: rest),
    [Children([first, ...remaining]), ...rest] => nextOutput(tasks: list.prepend(
      item: Visit(node: first), onto: list.prepend(item: Children(nodes: remaining), onto: rest),
    )),
    [RawChildren([], _), ...rest] => nextOutput(tasks: rest),
    [RawChildren([Text(value), ...remaining], boundary), ...rest] => {
      let input = bytes.fromUtf8(of: value)
      produce nextOutput(tasks: list.prepend(item: RawScan(
        source: value, input: input, at: 0, end: bytes.length(of: input), remaining: remaining, boundary: boundary,
      ), onto: rest))
    },
    [RawChildren([_, ..._], _), ..._] => Rejected(error: rawChildrenError),
    // Raw children are one tokenizer stream. Carry the last input byte across
    // empty and nonempty Text nodes; generated Closing tasks never enter it.
    [RawScan(source, input, at, end, remaining, boundary), ...rest] => if (at == end) {
      produce nextOutput(tasks: list.prepend(item: RawChildren(nodes: remaining, boundary: boundary), onto: rest))
    } else if (boundary == AfterLessThan && byteAt(input: input, at: at) == 47) {
      produce Chunk(value: "\\/", pending: list.prepend(item: RawScan(
        source: source, input: input, at: exactAdd(left: at, right: 1), end: end, remaining: remaining, boundary: NoLessThan,
      ), onto: rest))
    } else {
      let stop = rawRunEnd(input: input, at: at, end: end)
      let last = byteAt(input: input, at: match stop - 1 { Ok(value) => value, Err(_) => stop })
      produce Slice(source: source, from: at, to: stop, pending: list.prepend(item: RawScan(
        source: source, input: input, at: stop, end: end, remaining: remaining,
        boundary: if (last == 60) { produce AfterLessThan } else { produce NoLessThan },
      ), onto: rest))
    },
    [Properties([]), ...rest] => nextOutput(tasks: rest),
    [Properties([Prop(name, value), ...remaining]), ...rest] => Chunk(value: " ", pending: list.prepend(
      item: Literal(value: name), onto: list.prepend(
        item: Literal(value: "=\""), onto: list.prepend(
          item: scan(value: value), onto: list.prepend(
            item: Literal(value: "\""), onto: list.prepend(item: Properties(props: remaining), onto: rest),
          ),
        ),
      ),
    )),
    [AfterOpening(name, children), ...rest] => match classifyElement(name: name) {
      VoidElement => Chunk(value: " />", pending: rest),
      RawTextElement => Chunk(value: ">", pending: list.prepend(
        item: RawChildren(nodes: children, boundary: NoLessThan), onto: list.prepend(item: Closing(name: name), onto: rest),
      )),
      NormalElement => Chunk(value: ">", pending: list.prepend(
        item: Children(nodes: children), onto: list.prepend(item: Closing(name: name), onto: rest),
      )),
    },
    [Closing(name), ...rest] => Chunk(value: "</", pending: list.prepend(
      item: Literal(value: name), onto: list.prepend(item: Literal(value: ">"), onto: rest),
    )),
    [Scan(source, input, at, end, specials), ...rest] => if (at == end) {
      produce nextOutput(tasks: rest)
    } else {
      let current = nextSpecials(specials: specials, input: input, at: at, end: end)
      let stop = smallest(left: smallest(left: smallest(left: current.amp, right: current.lt), right: smallest(left: current.gt, right: current.quot)), right: current.apos)
      produce if (stop > at) {
        produce Slice(source: source, from: at, to: stop, pending: list.prepend(item: Scan(source: source, input: input, at: stop, end: end, specials: current), onto: rest))
      } else {
        let pending = list.prepend(item: Scan(source: source, input: input, at: exactAdd(left: at, right: 1), end: end, specials: current), onto: rest)
        produce match byteAt(input: input, at: at) {
          38 => Chunk(value: "&amp;", pending: pending),
          60 => Chunk(value: "&lt;", pending: pending),
          62 => Chunk(value: "&gt;", pending: pending),
          34 => Chunk(value: "&quot;", pending: pending),
          _ => Chunk(value: "&#39;", pending: pending),
        }
      }
    },
  }
}

function renderTasks(tasks: List<Task>): Result<String, HtmlError> {
  let size = try outputSize(tasks: tasks, size: 0)
  return writeOutput(tasks: tasks, builder: textBuilder.create(
    maximumBytes: size,
    firstAllocationBytes: exactAdd(left: size, right: 1),
  ))
}

function outputSize(tasks: List<Task>, size: Int): Result<Int, HtmlError> {
  return match nextOutput(tasks: tasks) {
    End => Ok(size),
    Rejected(error) => Err(error),
    Chunk(value, pending) => outputSize(tasks: pending, size: exactAdd(left: size, right: string.utf8ByteLength(of: value))),
    Slice(_, from, to, pending) => outputSize(tasks: pending, size: exactAdd(left: size, right: match to - from { Ok(value) => value, Err(_) => to })),
  }
}

function writeOutput(tasks: List<Task>, builder: =Builder): Result<String, HtmlError> {
  return match nextOutput(tasks: tasks) {
    End => match textBuilder.finish(builder: builder) {
      Ok(text) => Ok(text),
      Err(_) => Err(HtmlError(message: "rendered HTML is not UTF-8")),
    },
    Rejected(error) => {
      textBuilder.discard(builder: builder)
      produce Err(error)
    },
    Chunk(value, pending) => match textBuilder.appendSlice(builder: builder, source: value, from: 0, to: string.utf8ByteLength(of: value)) {
      Appended(=next) => writeOutput(tasks: pending, builder: next),
      LimitExceeded(=owner) => {
        textBuilder.discard(builder: owner)
        produce Err(HtmlError(message: "rendered HTML exceeds its measured size"))
      },
    },
    Slice(source, from, to, pending) => match textBuilder.appendSlice(builder: builder, source: source, from: from, to: to) {
      Appended(=next) => writeOutput(tasks: pending, builder: next),
      LimitExceeded(=owner) => {
        textBuilder.discard(builder: owner)
        produce Err(HtmlError(message: "rendered HTML exceeds its measured size"))
      },
    },
  }
}

function byteAt(input: Bytes, at: Int): Int {
  return match bytes.readU8(of: input, at: at) {
    Ok(value) => value,
    Err(_) => 0,
  }
}

function exactAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => left,
  }
}

function validateProps(props: List<Prop>): Result<void, HtmlError> {
  return match props {
    [] => Ok(void),
    [Prop(name, _), ...rest] => match requireSafeName(value: name, kind: "attribute") {
      Err(error) => Err(error),
      Ok(_) => validateProps(props: rest),
    },
  }
}

function requireSafeName(value: String, kind: String): Result<void, HtmlError> {
  let input = bytes.fromUtf8(of: value)
  let end = bytes.length(of: input)
  if (end == 0) {
    return Err(HtmlError(message: "empty " + kind + " name"))
  }
  let first = byteAt(input: input, at: 0)
  let validStart = if (kind == "tag") {
    produce safeNameLetter(character: first)
  } else {
    produce if (first == 95 || first == 58) {
      produce 1
    } else {
      produce safeNameLetter(character: first)
    }
  }
  if (validStart == 0 || safeNameFrom(input: input, at: 1, end: end) == 0) {
    return Err(HtmlError(message: "unsafe " + kind + " name: " + value))
  }
  return Ok(void)
}

function safeNameLetter(character: Int): Int {
  return if ((character >= 65 && character <= 90) || (character >= 97 && character <= 122)) {
    produce 1
  } else { produce 0 }
}

function safeNameFrom(input: Bytes, at: Int, end: Int): Int {
  if (at == end) {
    return 1
  }
  let next = exactAdd(left: at, right: 1)
  let character = byteAt(input: input, at: at)
  return if (safeNameCharacter(character: character) == 1) {
    produce safeNameFrom(input: input, at: next, end: end)
  } else {
    produce 0
  }
}

function safeNameCharacter(character: Int): Int {
  return if (safeNameLetter(character: character) == 1 || (character >= 48 && character <= 57)) {
    produce 1
  } else {
    produce match character {
      45 | 95 | 58 | 46 => 1,
      _ => 0,
    }
  }
}

type ElementKind = NormalElement | VoidElement | RawTextElement

// Both construction and serialization derive grammar from the sole stored
// name. No independently stored category can disagree with caller spelling.
// The name is already safe, so it is ASCII and lowercases by ASCII rules.
function classifyElement(name: String): ElementKind {
  return match string.toLowerCase(of: name) {
    "area" | "base" | "br" | "col" | "embed" | "hr" | "img" | "input"
    | "link" | "meta" | "param" | "source" | "track" | "wbr" => VoidElement,
    "script" | "style" => RawTextElement,
    _ => NormalElement,
  }
}

let rawChildrenError: HtmlError = HtmlError(message: "script/style children must be text nodes")

function validateRawChildren(children: List<Node>): Result<void, HtmlError> {
  return match children {
    [] => Ok(void),
    [Text(_), ...rest] => validateRawChildren(children: rest),
    [_, ..._] => Err(rawChildrenError),
  }
}
