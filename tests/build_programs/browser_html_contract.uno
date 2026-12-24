// Optional browser bindings snapshot through the canonical portable renderer.
import "uno:html" as html
import { type HtmlError } from "uno:html"
import "pkg:web/browser/ui" as ui
import { type VNode, Prop, type PropertyState, PropertyOn, PropertyOff } from "pkg:web/browser/ui"
import "pkg:web/browser/reactive" as reactive
import { type Store } from "pkg:web/browser/reactive"
import { type Dict } from "uno:dict"

/// Markup, or the reason it was refused behind a prefix no markup starts with.
function outcome(rendered: Result<String, HtmlError>): String {
  return match rendered {
    Ok(markup) => markup,
    Err(error) => "refused: " + error.message,
  }
}

export function portable(tag: String, attribute: String, body: String): String {
  return outcome(rendered: html.render(node: html.el(
    tag: tag,
    props: [html.prop(name: attribute, value: "<&\"'")],
    children: if (body == "") { produce [] } else { produce [html.text(of: body)] },
  )))
}

export function browser(tag: String, attribute: String, body: String): String {
  return outcome(rendered: ui.renderHtml(node: ui.el(
    tag: tag,
    props: [Prop(name: attribute, value: "<&\"'")],
    children: if (body == "") { produce [] } else { produce [ui.text(of: body)] },
  )))
}

export function portableRaw(markup: String): String {
  return outcome(rendered: html.render(node: html.frag(children: [html.text(of: "<&"), html.raw(trustedHtml: markup)])))
}

export function browserRaw(markup: String): String {
  return outcome(rendered: ui.renderHtml(node: ui.frag(children: [ui.text(of: "<&"), ui.raw(trustedHtml: markup)])))
}

export function invalidPortableScript(): String {
  return outcome(rendered: html.render(node: html.el(tag: "script", props: [], children: [html.raw(trustedHtml: "bad")])))
}

export function invalidBrowserScript(): String {
  return outcome(rendered: ui.renderHtml(node: ui.el(tag: "script", props: [], children: [ui.raw(trustedHtml: "bad")])))
}

export function invalidVoidBrowser(): String {
  return outcome(rendered: ui.renderHtml(node: ui.el(tag: "INPUT", props: [], children: [ui.text(of: "bad")])))
}

export function invalidFalseProperty(name: String): String {
  let state = reactive.store(initial: PropertyOff)
  let selected = reactive.select(from: state, project: (value: PropertyState) => value)
  return outcome(rendered: ui.renderHtml(node: ui.el(
    tag: "input",
    props: [ui.signalBoolProperty(name: name, of: selected)],
    children: [],
  )))
}

export function snapshot(): String {
  let label = reactive.store(initial: "<&label")
  let labelSignal = reactive.select(from: label, project: (value: String) => value)
  let checked = reactive.store(initial: PropertyOn)
  let checkedSignal = reactive.select(from: checked, project: (value: PropertyState) => value)
  let disabled = reactive.store(initial: PropertyOff)
  let disabledSignal = reactive.select(from: disabled, project: (value: PropertyState) => value)
  let rows = reactive.store(initial: { "a": "one&", "b": "two<" })
  let rowsSignal = reactive.select(from: rows, project: (value: Dict<String, String>) => value)
  let repeated = ui.each(over: rowsSignal, render: (key: String, row: Store<String>) => ui.el(
    tag: "li", props: [Prop(name: "data-key", value: key)], children: [ui.text(of: reactive.snapshot(of: row))],
  ))
  let nodes: List<VNode> = [
    ui.signalText(of: labelSignal, render: (value: String) => value),
    ui.signalNode(of: labelSignal, render: (value: String) => ui.el(tag: "strong", props: [], children: [ui.text(of: value)])),
    ui.el(tag: "input", props: [
      ui.signalAttr(name: "title", of: labelSignal, render: (value: String) => value),
      ui.signalBoolProperty(name: "checked", of: checkedSignal),
      ui.signalBoolProperty(name: "disabled", of: disabledSignal),
    ], children: []),
    ui.el(tag: "ul", props: [], children: [repeated]),
  ]
  return outcome(rendered: ui.renderHtml(node: ui.frag(children: nodes)))
}

export function main(): Int {
  return 0
}
