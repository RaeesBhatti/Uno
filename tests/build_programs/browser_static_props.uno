import "file:../../packages/web/browser/ui.uno" as ui
import { type VNode, type UiEvent, Prop } from "file:../../packages/web/browser/ui.uno"
import "file:../../packages/web/browser/reactive.uno" as reactive
import { type Store } from "file:../../packages/web/browser/reactive.uno"

function checkbox(value: String): VNode {
  return ui.el(tag: "input", props: [Prop(name: "type", value: "checkbox"), Prop(name: "checked", value: value)], children: [])
}

export function snapshot(value: String): String {
  return ui.renderHtml(node: checkbox(value: value))
}

export function mount(value: String, resume: Bool): void {
  let view = (state: Store<String>) => checkbox(value: reactive.snapshot(of: state))
  // R-RELEVANT: both callback parameters are named, so both are used.
  let update = (model: String, message: String) => model == message ? model : message
  let decode = (event: UiEvent) => inspect(event) == "" ? Some("") : None
  if (resume) {
    ui.resumeFineGrained(root: "#root", initial: value, view: view, update: update, decode: decode)
  } else {
    ui.startFineGrained(root: "#root", initial: value, view: view, update: update, decode: decode)
  }
  return void
}
