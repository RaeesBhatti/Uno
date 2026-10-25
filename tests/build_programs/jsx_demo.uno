import "file:../../packages/web/browser/ui.uno"
import { Prop } from "file:../../packages/web/browser/ui.uno"

export function main(): Int {
  let node = ui.el(
    tag: "div",
    props: [Prop(name: "data-id", value: "7")],
    children: [ui.text(of: "Hi — "), ui.node(of: ui.text(of: "there")), "!" |> ui.text |> ui.node],
  )
  let html = ui.renderHtml(node)
  if (html == "<div data-id=\"7\">Hi — there!</div>") {
    return 0
  }

  return 1
}
