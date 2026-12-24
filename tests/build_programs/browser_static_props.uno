import "pkg:web/browser/ui" as ui
import { type VNode, type UiEvent, type Mount, RenderFresh, ResumeExisting, Prop } from "pkg:web/browser/ui"
import "pkg:web/browser/reactive" as reactive
import { type Store } from "pkg:web/browser/reactive"

function checkbox(value: String): VNode {
  return ui.el(tag: "input", props: [Prop(name: "type", value: "checkbox"), Prop(name: "checked", value: value)], children: [])
}

export function snapshot(value: String): String {
  return match ui.renderHtml(node: checkbox(value: value)) | Ok(markup) => markup | Err(error) => error.message
}

export function mountFresh(value: String): void {
  return start(value: value, mount: RenderFresh)
}

export function mountResumed(value: String): void {
  return start(value: value, mount: ResumeExisting)
}

function start(value: String, mount: Mount): void {
  let view = (state: Store<String>) => checkbox(value: reactive.snapshot(of: state))
  // R-RELEVANT: both callback parameters are named, so both are used.
  let update = (model: String, message: String) => model == message ? model : message
  let decode = (event: UiEvent) => inspect(event) == "" ? Some("") : None
  if (mount == ResumeExisting) {
    ui.resumeFineGrained(root: "#root", initial: value, view: view, update: update, decode: decode)
  } else {
    ui.startFineGrained(root: "#root", initial: value, view: view, update: update, decode: decode)
  }
  return void
}
