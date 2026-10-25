import "file:../../packages/web/browser/ui.uno"
import { type VNode, type UiEvent, Click } from "file:../../packages/web/browser/ui.uno"
import "file:../../packages/web/browser/reactive.uno" as reactive
import { type Store } from "file:../../packages/web/browser/reactive.uno"
import "uno:int"

type Model =
  | Model(count: Int)

type EventError =
  | EventError

function view(model: Store<Model>): VNode {
  let count = reactive.select(from: model, project: (value: Model) => value.count)
  return ui.el(
    tag: "button",
    props: [],
    children: [ui.signalText(of: count, render: (value: Int) => int.toString(of: value))],
  )
}

async function handle(state: Store<Model>, event: UiEvent): AsyncResult<void, EventError> {
  let current = reactive.snapshot(of: state)
  let increment = match event | Click(action, payload) => action == payload ? 1 : 1 | _ => 1
  reactive.replace(
    in: state,
    value: Model(count: match current.count + increment | Ok(value) => value | Err(_) => current.count),
  )

  return Ok(void)
}

export function boot(root: String): void {
  let state = 0 |> Model |> reactive.store
  ui.startManagedFineGrained(root, state, view, handle: (event: UiEvent) => handle(state, event))

  return void
}

export function main(): Int {
  return 0
}
