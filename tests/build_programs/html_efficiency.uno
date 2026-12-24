// Compile this fixture for both targets; every path calls the canonical owner.
import "uno:html" as html
import { type Node, type Prop } from "uno:html"
import "uno:list" as list
import "uno:text/builder" as textBuilder
import { type =Builder, Appended, LimitExceeded } from "uno:text/builder"
import "uno:log"

type TestFailure = TestFailure(message: String)

function add(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => left,
  }
}

function copies(remaining: Int, value: String, size: Int, builder: =Builder): String {
  if (remaining == 0) {
    return match textBuilder.finish(builder: builder) | Ok(text) => text | Err(_) => "fixture is not UTF-8"
  }
  return match textBuilder.appendSlice(builder: builder, source: value, from: 0, to: size) {
    Appended(=next) => copies(remaining: add(left: remaining, right: -1), value: value, size: size, builder: next),
    LimitExceeded(=owner) => {
      textBuilder.discard(builder: owner)
      produce "fixture exceeds its derived bound"
    },
  }
}

export function input(count: Int): String {
  let size = match count * 8 { Ok(value) => value, Err(_) => count }
  return copies(remaining: count, value: "🙂<&\"'", size: 8, builder: textBuilder.create(maximumBytes: size, firstAllocationBytes: add(left: size, right: 1)))
}

function rawInput(count: Int): String {
  let size = match count * 14 { Ok(value) => value, Err(_) => count }
  return copies(remaining: count, value: "🙂</style><&", size: 14, builder: textBuilder.create(maximumBytes: size, firstAllocationBytes: add(left: size, right: 1)))
}

function siblings(remaining: Int, nodes: List<Node>): Node {
  if (remaining == 0) { return html.frag(children: nodes) }
  return siblings(remaining: add(left: remaining, right: -1), nodes: list.prepend(item: html.text(of: "🙂<&\"'"), onto: nodes))
}

function nest(remaining: Int, tree: Node): Node {
  if (remaining == 0) { return tree }
  return nest(remaining: add(left: remaining, right: -1), tree: html.el(tag: "i", props: [], children: [tree]))
}

function properties(remaining: Int, props: List<Prop>): Node {
  if (remaining == 0) { return html.el(tag: "input", props: props, children: []) }
  return properties(remaining: add(left: remaining, right: -1), props: list.prepend(item: html.prop(name: "data-x", value: "🙂<&\"'"), onto: props))
}

export function tree(kind: String, count: Int): Node {
  return match kind {
    "siblings" => siblings(remaining: count, nodes: []),
    "depth" => nest(remaining: count, tree: html.text(of: "🙂<&\"'")),
    "props" => properties(remaining: count, props: []),
    "raw" => html.el(tag: "script", props: [], children: [html.text(of: rawInput(count: count))]),
    _ => html.text(of: "unknown HTML fixture tree: " + kind),
  }
}

/// Markup, or the reason it was refused behind a prefix no markup starts with.
function rendered(node: Node): String {
  return match html.render(node: node) {
    Ok(markup) => markup,
    Err(error) => "refused: " + error.message,
  }
}

export function renderTree(of: Node): String { return rendered(node: of) }
export function escape(of: String): String { return html.escape(value: of) }

export function invalidRaw(): String {
  return rendered(node: html.el(tag: "script", props: [], children: [html.frag(children: [html.text(of: "bad")])]))
}

export function invalidChildren(tag: String, kind: String): String {
  let child = match kind {
    "text" => html.text(of: "bad"),
    "empty-text" => html.text(of: ""),
    "raw" => html.raw(trustedHtml: "bad"),
    "fragment" => html.frag(children: []),
    "element" => html.el(tag: "b", props: [], children: []),
    _ => html.text(of: "unknown invalid HTML child fixture: " + kind),
  }
  return rendered(node: html.el(tag: tag, props: [], children: [child]))
}

export function invalidSplitRaw(): String {
  return rendered(node: html.el(tag: "style", props: [], children: [
    html.text(of: "🙂<"), html.text(of: ""), html.frag(children: [html.text(of: "/style>")]),
  ]))
}

export function splitRaw(tag: String): String {
  return rendered(node: html.el(tag: tag, props: [], children: [
    html.text(of: ""), html.text(of: "🙂<"), html.text(of: ""), html.text(of: "/"),
    html.text(of: "ScRiPt><p>injected🙂<"), html.text(of: ""), html.text(of: "/style>"),
    html.text(of: "<"), html.text(of: "<"), html.text(of: "/"), html.text(of: "x>"),
    html.text(of: "<"), html.text(of: ""),
  ]))
}

export function splitClosing(): String {
  return rendered(node: html.el(tag: "script", props: [], children: [html.text(of: "<"), html.text(of: "/script><p>injected")]))
}

export function element(tag: String, attribute: String, value: String): String {
  return rendered(node: html.el(tag: tag, props: [html.prop(name: attribute, value: value)], children: [html.text(of: value)]))
}

function checkVoids(tags: List<String>): Result<void, TestFailure> {
  return Ok(match tags {
    [] => void,
    [tag, ...rest] => {
      if (rendered(node: html.el(tag: tag, props: [], children: [])) != "<" + tag + " />") {
        try Err(TestFailure(message: "HTML void element changed: " + tag))
      }
      produce try checkVoids(tags: rest)
    },
  })
}

function checkRawTags(tags: List<String>): Result<void, TestFailure> {
  return Ok(match tags {
    [] => void,
    [tag, ...rest] => {
      if (splitRaw(tag: tag) != "<" + tag + ">🙂<\\/ScRiPt><p>injected🙂<\\/style><<\\/x><</" + tag + ">") {
        try Err(TestFailure(message: "case-insensitive raw element grammar changed: " + tag))
      }
      produce try checkRawTags(tags: rest)
    },
  })
}

export function snapshot(): String {
  return rendered(node: html.frag(children: [
    html.text(of: "🙂中文é<&>\"'\u{0}\u{D}\n"),
    html.el(tag: "div", props: [html.prop(name: "title", value: "🙂<&>\"'")], children: [
      html.frag(children: [html.raw(trustedHtml: "<b>trusted</b>"), html.text(of: "x&")]),
    ]),
    html.el(tag: "input", props: [], children: []),
    html.el(tag: "script", props: [], children: [html.text(of: "🙂</ScRiPt><&>\"'"), html.text(of: "<"), html.text(of: "/script>")]),
    html.el(tag: "style", props: [], children: [html.text(of: "a</style>🙂")]),
    html.el(tag: "SCRIPT", props: [], children: [html.text(of: "</SCRIPT>")]),
  ]))
}

function checks(): Result<Int, TestFailure> {
  try checkVoids(tags: ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr", "AREA", "BASE", "BR", "COL", "EMBED", "HR", "IMG", "INPUT", "LINK", "META", "PARAM", "SOURCE", "TRACK", "WBR", "InPuT", "Br"])
  try checkRawTags(tags: ["script", "SCRIPT", "ScRiPt", "style", "STYLE", "sTyLe"])
  if (escape(of: "") != "" || renderTree(of: html.frag(children: [])) != "") { try Err(TestFailure(message: "empty HTML changed")) }
  if (escape(of: "🙂中文é<&>\"'") != "🙂中文é&lt;&amp;&gt;&quot;&#39;") { try Err(TestFailure(message: "HTML Unicode escaping changed")) }
  if (snapshot() != "🙂中文é&lt;&amp;&gt;&quot;&#39;\u{0}\u{D}\n<div title=\"🙂&lt;&amp;&gt;&quot;&#39;\"><b>trusted</b>x&amp;</div><input /><script>🙂<\\/ScRiPt><&>\"'<\\/script></script><style>a<\\/style>🙂</style><SCRIPT><\\/SCRIPT></SCRIPT>") { try Err(TestFailure(message: "HTML snapshot changed")) }
  if (splitClosing() != "<script><\\/script><p>injected</script>") { try Err(TestFailure(message: "split raw closing delimiter escaped incorrectly")) }
  if (splitRaw(tag: "script") != "<script>🙂<\\/ScRiPt><p>injected🙂<\\/style><<\\/x><</script>") { try Err(TestFailure(message: "script raw boundary state changed")) }
  if (splitRaw(tag: "style") != "<style>🙂<\\/ScRiPt><p>injected🙂<\\/style><<\\/x><</style>") { try Err(TestFailure(message: "style raw boundary state changed")) }
  return Ok(0)
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}
