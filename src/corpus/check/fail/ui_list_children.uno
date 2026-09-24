import "web:ui"
import { type VNode } from "web:ui"
import "uno:list"

function row(value: String): VNode {
  return ui.el(tag: "li", props: [], children: [ui.node(of: value)])
}

export function view(values: List<String>): VNode {
  return ui.el(tag: "ul", props: [], children: [ui.node(of: list.map(over: values, transform: row))])
}
