import "file:../../../../packages/web/browser/ui.uno"
import { type VNode } from "file:../../../../packages/web/browser/ui.uno"
import "uno:list"

function row(value: String): VNode {
  return ui.el(tag: "li", props: [], children: [ui.text(of: value)])
}

export function view(values: List<String>): VNode {
  return ui.el(tag: "ul", props: [], children: [ui.node(of: list.map(over: values, transform: row))])
}
