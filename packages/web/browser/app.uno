// browser app — resumable fullstack TEA (Qwik-inspired, Uno philosophy).
//
// Model / update / view stay pure. Mutable state lives only in the DOM shim.
// Interactivity is declarative (`data-action` / `data-payload`) — no handler
// closures to serialize. Resumability is: SSR mount + encoded model + attach
// listeners without replaying init or re-painting until the first message.
//
// Framework owns only the resume wire protocol (as VNodes — compose with JSX):
//   app.ssrRoot / ssrState / ssrBoot / ssrMount
//   app.resume
//
// Document chrome (doctype, lang, charset, viewport, title, styles, layout)
// is the app's concern — wrap `ssrMount` (or the pieces) in your own JSX tree
// and call `ui.renderHtml`.
//
// See R-APP-RESUME in DECISIONS.md.

import "file:./ui.uno"
import { type VNode, type Prop, Prop, type UiEvent, RenderFresh, ResumeExisting } from "file:./ui.uno"
import "file:./reactive.uno" as reactive
import { type Store } from "file:./reactive.uno"
import "uno:codec" as codec
import { type Codec } from "uno:codec"
import "file:../script_state.uno" as scriptState
import { type DecodeError, type EncodeError } from "uno:core"
import "uno:log" as log

/// Element id for the resume state blob (`type="application/uno-state"`).
export let stateElementId: String = "uno-state"

extern "./app_shim.mjs" {
  function jsStringLiteral as rawJsStringLiteral(of: String): String
  function readState as rawReadState(stateElementId: String): Result<String, DecodeError>
  function hasSsrRoot as rawHasSsrRoot(root: String): Bool
}

/// Restore a validated model without mounting or selecting a rendering policy.
/// Applications can explicitly mount portable HTML or resume browser bindings
/// after the shared script-state frame and model codec both succeed. Failure
/// leaves the DOM untouched; unframed legacy state is an explicit error.
export function restoreState<Model>(
  stateElementId: String,
  using: Codec<String, Model>,
): Result<Model, DecodeError> {
  let loaded = match rawReadState(stateElementId: stateElementId) {
    Err(error) => Err(error),
    Ok(text) => match scriptState.decode(of: text) {
      Err(error) => Err(error),
      Ok(wire) => codec.decode(input: wire, using: using),
    },
  }
  return match loaded {
    Ok(model) => Ok(model),
    Err(error) => {
      log.error(message: "app resume state " + stateElementId + " at " + error.path + ": " + error.message)
      produce Err(error)
    },
  }
}

/// Restore validated state before constructing the binding graph. Missing or
/// invalid state returns an error without creating a Store or changing the DOM.
export function resumeFineGrained<Model, Msg>(
  root: String,
  stateElementId: String,
  using: Codec<String, Model>,
  view: (store: Store<Model>) => VNode,
  update: (model: Model, message: Msg) => Model,
  decode: (event: UiEvent) => Option<Msg>,
): Result<void, DecodeError> {
  let model = try restoreState(stateElementId: stateElementId, using: using)
  ui.resumeFineGrained(
    root: root,
    initial: model,
    view: view,
    update: update,
    decode: decode,
  )
  return Ok(void)
}

/// Restore an effectful app atomically before constructing its Store and
/// binding graph. Initialization runs only after successful state restoration.
export function resumeManagedFineGrained<Model, EventError>(
  root: String,
  stateElementId: String,
  using: Codec<String, Model>,
  view: (store: Store<Model>) => VNode,
  handle: (store: Store<Model>, event: UiEvent) => AsyncResult<void, EventError>,
  initialize: (store: Store<Model>) => void,
): Result<void, DecodeError> {
  let model = try restoreState(stateElementId: stateElementId, using: using)
  let state = reactive.store(initial: model)
  ui.resumeManagedFineGrained(
    root: root,
    state: state,
    view: view,
    handle: (event: UiEvent) => handle(store: state, event: event),
  )
  initialize(store: state)
  return Ok(void)
}

/// Restore the model through the required codec and attach TEA listeners.
/// State errors leave existing SSR DOM untouched and return an explicit error.
/// `stateElementId` must match the id supplied to `ssrState`.
export function resume<Model, Msg>(
  root: String,
  stateElementId: String,
  using: Codec<String, Model>,
  view: (model: Model) => VNode,
  update: (model: Model, message: Msg) => Model,
  decode: (event: UiEvent) => Option<Msg>,
): Result<void, DecodeError> {
  let model = try restoreState(stateElementId: stateElementId, using: using)
  ui.startAppResumed(
    root: root,
    initial: model,
    view: view,
    update: update,
    decode: decode,
    mount: rawHasSsrRoot(root: root) ? ResumeExisting : RenderFresh,
  )
  return Ok(void)
}

/// SSR-marked mount root: rendered `view(model)` inside `#rootId` with
/// `data-uno-ssr="1"` so the client can skip the first paint.
export function ssrRoot<Model>(rootId: String, model: Model, view: (model: Model) => VNode): VNode {
  return <div id={rootId} data-uno-ssr="1">${view(model: model)}</div>
}

/// Encode the model once through the same codec used for client restoration,
/// then frame arbitrary codec text through portable pkg:web/script_state.
/// Encoding failure returns an error before a state script can be rendered.
export function ssrState<Model>(
  model: Model,
  elementId: String,
  using: Codec<String, Model>,
): Result<VNode, EncodeError> {
  let encoded = match codec.encode(value: model, using: using) {
    Err(error) => Err(error),
    Ok(wire) => scriptState.encode(of: wire),
  }
  return match encoded {
    Ok(encoded) => Ok(<script type="application/uno-state" id={elementId}>${ui.text(of: encoded)}</script>),
    Err(error) => {
      log.error(message: "app SSR state " + elementId + " at " + error.path + ": " + error.message)
      produce Err(error)
    },
  }
}

/// Module boot script: `import { boot } from entryModule; boot(root)`.
/// `root` is the query selector passed to `boot` / `resume` (e.g. `"#app"`).
/// The module must export `boot(root: String): void` that calls `app.resume`.
export function ssrBoot(entryModule: String, root: String): VNode {
  // Inline JS with host punctuation; Uno values enter only via `${…}` splices.
  return <script type="module">
import { boot } from ${ui.text(of: rawJsStringLiteral(of: entryModule))};
boot(${ui.text(of: rawJsStringLiteral(of: root))});
</script>
}

/// Root + state + boot as a fragment — no document shell. Apps wrap this in
/// their own JSX document (viewport, title, styles, lang, …).
export function ssrMount<Model>(
  rootId: String,
  model: Model,
  view: (model: Model) => VNode,
  entryModule: String,
  stateElementId: String,
  using: Codec<String, Model>,
): Result<VNode, EncodeError> {
  let state = try ssrState(model: model, elementId: stateElementId, using: using)
  return Ok(<>
    ${ssrRoot(rootId: rootId, model: model, view: view)}
    ${state}
    ${ssrBoot(entryModule: entryModule, root: "#" + rootId)}
  </>)
}
