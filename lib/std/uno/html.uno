// uno:html — target-neutral typed HTML tree and JSX renderer.
//
// This module deliberately contains no DOM or host effects. Native servers
// and web programs can build the same safe tree with Uno JSX; `web:ui` adds
// reactive browser bindings at the layer above it.

import "uno:list"
import "uno:string"

export type Prop = Prop(name: String, value: String)

export type VNode =
  | El(name: String, props: List<Prop>, children: List<VNode>)
  | Text(value: String)
  | Frag(children: List<VNode>)
  /// Trusted, already-rendered markup. Keep private data out of this boundary.
  | Raw(private html: String)

/// Lowercase JSX element constructor.
export function el(tag: String, props: List<Prop>, children: List<VNode>): VNode {
  requireSafeName(value: tag, kind: "tag")
  return El(name: tag, props: validateProps(props: props), children: children)
}

export function text(of: String): VNode {
  return Text(value: of)
}

/// JSX holes are VNode-only in the target-neutral renderer. Dynamic text must
/// be explicit (`${ui.text(of: value)}`), making trusted Raw impossible to
/// introduce accidentally through a String.
export function node(of: VNode): VNode {
  return of
}

export function frag(children: List<VNode>): VNode {
  return Frag(children: children)
}

export function raw(trustedHtml: String): VNode {
  return Raw(html: trustedHtml)
}

export function render(node: VNode): String {
  return match node {
    Text(value) => escape(value: value),
    Frag(children) => renderChildren(children: children),
    Raw(html) => html,
    El(name, props, children) => renderElement(
      name: name,
      props: props,
      children: children,
    ),
  }
}

export function escape(value: String): String {
  return escapeFrom(value: value, at: 0, output: "")
}

function validateProps(props: List<Prop>): List<Prop> {
  return match props {
    [] => [],
    [Prop(name, value), ...rest] => {
      requireSafeName(value: name, kind: "attribute")
      produce list.prepend(
        item: Prop(name: name, value: value),
        onto: validateProps(props: rest),
      )
    },
  }
}

function renderElement(
  name: String,
  props: List<Prop>,
  children: List<VNode>,
): String {
  let opening = "<" + name + renderProps(props: props)
  return if (isVoid(name: name) == 1) {
    produce opening + " />"
  } else if (name == "script" || name == "style") {
    produce opening + ">" + renderRawText(children: children) + "</" + name + ">"
  } else {
    produce opening + ">" + renderChildren(children: children) + "</" + name + ">"
  }
}

function renderChildren(children: List<VNode>): String {
  return match children {
    [] => "",
    [first, ...rest] => render(node: first) + renderChildren(children: rest),
  }
}

function renderRawText(children: List<VNode>): String {
  return match children {
    [] => "",
    [Text(value), ...rest] => escapeRawText(value: value) + renderRawText(children: rest),
    [_, ..._] => panic("uno:html script/style children must be text nodes"),
  }
}

function renderProps(props: List<Prop>): String {
  return match props {
    [] => "",
    [Prop(name, value), ...rest] => " " + name + "=\"" + escape(value: value) + "\""
      + renderProps(props: rest),
  }
}

function escapeFrom(value: String, at: Int, output: String): String {
  if (at >= string.length(of: value)) {
    return output
  }
  let next = match at + 1 | Ok(found) => found | Err(_) => string.length(of: value)
  let character = string.slice(of: value, from: at, to: next)
  let escaped = match character {
    "&" => "&amp;",
    "<" => "&lt;",
    ">" => "&gt;",
    "\"" => "&quot;",
    "'" => "&#39;",
    _ => character,
  }
  return escapeFrom(value: value, at: next, output: output + escaped)
}

function escapeRawText(value: String): String {
  return escapeRawTextFrom(value: value, at: 0, output: "")
}

function escapeRawTextFrom(value: String, at: Int, output: String): String {
  if (at >= string.length(of: value)) {
    return output
  }
  let afterPair = match at + 2 | Ok(found) => found | Err(_) => string.length(of: value)
  if (afterPair <= string.length(of: value)
    && string.slice(of: value, from: at, to: afterPair) == "</") {
    return escapeRawTextFrom(value: value, at: afterPair, output: output + "<\\/")
  }
  let next = match at + 1 | Ok(found) => found | Err(_) => string.length(of: value)
  return escapeRawTextFrom(
    value: value,
    at: next,
    output: output + string.slice(of: value, from: at, to: next),
  )
}

function requireSafeName(value: String, kind: String): void {
  if (value == "" || safeNameFrom(value: value, at: 0) == 0) {
    panic("uno:html unsafe " + kind + " name: " + value)
  }
  return void
}

function safeNameFrom(value: String, at: Int): Int {
  if (at >= string.length(of: value)) {
    return 1
  }
  let next = match at + 1 | Ok(found) => found | Err(_) => string.length(of: value)
  let character = string.slice(of: value, from: at, to: next)
  return if (safeNameCharacter(character: character) == 1) {
    produce safeNameFrom(value: value, at: next)
  } else {
    produce 0
  }
}

function safeNameCharacter(character: String): Int {
  return match character {
    "a" | "b" | "c" | "d" | "e" | "f" | "g" | "h" | "i" | "j"
    | "k" | "l" | "m" | "n" | "o" | "p" | "q" | "r" | "s" | "t"
    | "u" | "v" | "w" | "x" | "y" | "z"
    | "A" | "B" | "C" | "D" | "E" | "F" | "G" | "H" | "I" | "J"
    | "K" | "L" | "M" | "N" | "O" | "P" | "Q" | "R" | "S" | "T"
    | "U" | "V" | "W" | "X" | "Y" | "Z"
    | "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9"
    | "-" | "_" | ":" | "." => 1,
    _ => 0,
  }
}

function isVoid(name: String): Int {
  return match name {
    "area" | "base" | "br" | "col" | "embed" | "hr" | "img" | "input"
    | "link" | "meta" | "param" | "source" | "track" | "wbr" => 1,
    _ => 0,
  }
}
