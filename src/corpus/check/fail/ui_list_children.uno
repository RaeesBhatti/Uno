import "pkg:web/browser/ui"
import { type VNode } from "pkg:web/browser/ui"
import "uno:list"

function row(value: String): VNode {
  return ui.el(tag: "li", props: [], children: [ui.text(of: value)])
}

export function view(values: List<String>): VNode {
  return ui.el(tag: "ul", props: [], children: [ui.node(of: list.map(over: values, transform: row))])
}
