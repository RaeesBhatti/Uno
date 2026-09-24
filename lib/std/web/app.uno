// web:app — resumable fullstack TEA (Qwik-inspired, Uno philosophy).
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

import "web:ui"
import { type VNode, type Prop, Prop, type UiEvent } from "web:ui"
import "web:reactive" as reactive
import { type Store } from "web:reactive"
import "uno:string"
import { type DecodeError } from "uno:core"

/// Default element id for the resume state blob (`type="application/uno-state"`).
export let stateElementId: String = "uno-state"

type LoadedState<T> = LoadedState(model: T, valid: Bool)

extern "./app_shim.mjs" {
  function encodeState as rawEncode<T>(of: T): String
  function decodeState as rawDecode<T>(of: String): Result<T, DecodeError>
  function jsStringLiteral as rawJsStringLiteral(of: String): String
  function loadFineState as rawLoadFineState<Model>(
    root: String,
    stateElementId: String,
    fallback: Model,
  ): LoadedState<Model>
  // Host: load state blob + SSR skip flag; TEA step is closed in Uno.
  // Skip-first-paint only when state decodes successfully (fail closed).
  function resumeApp as rawResumeApp<Model>(
    root: String,
    stateElementId: String,
    fallback: Model,
    viewHtml: (Model) => String,
    step: (Model, String, String, String, String) => Option<Model>,
  ): void
}

/// Resume a binding-level app from its serialized model. A valid SSR state
/// enables structural DOM reuse; missing/corrupt state explicitly rebuilds
/// from `initial` so model and DOM cannot diverge.
export function resumeFineGrained<Model, Msg>(
  root: String,
  stateElementId: String,
  initial: Model,
  view: (Store<Model>) => VNode,
  update: (Model, Msg) => Model,
  decode: (UiEvent) => Option<Msg>,
): void {
  let loaded = rawLoadFineState(
    root: root,
    stateElementId: stateElementId,
    fallback: initial,
  )
  if (loaded.valid) {
    ui.resumeFineGrained(
      root: root,
      initial: loaded.model,
      view: view,
      update: update,
      decode: decode,
    )
  } else {
    ui.startFineGrained(
      root: root,
      initial: loaded.model,
      view: view,
      update: update,
      decode: decode,
    )
  }

  return void
}

/// Resume an effectful fine-grained application. State restoration happens
/// before the Store is created, so the event handler and every Signal observe
/// the same atomic root. Invalid state rebuilds explicitly from `initial`.
export function resumeManagedFineGrained<Model, EventError>(
  root: String,
  stateElementId: String,
  initial: Model,
  view: (Store<Model>) => VNode,
  handle: (Store<Model>, UiEvent) => AsyncResult<void, EventError>,
  initialize: (Store<Model>) => void,
): void {
  let loaded = rawLoadFineState(
    root: root,
    stateElementId: stateElementId,
    fallback: initial,
  )
  let state = reactive.store(initial: loaded.model)
  let receive = (event: UiEvent) => handle(state, event)
  // Bind the branch result so even a compiler predating the non-tail-if
  // emitter fix cannot return before `initialize` while bootstrapping itself.
  let resumed = if (loaded.valid) {
    ui.resumeManagedFineGrained(
      root: root,
      state: state,
      view: view,
      handle: receive,
    )
    produce true
  } else {
    ui.startManagedFineGrained(
      root: root,
      state: state,
      view: view,
      handle: receive,
    )
    produce false
  }
  initialize(state)
  return if (resumed) { produce void } else { produce void }
}

/// Serialize model for the resume blob (JSON of Uno runtime shapes).
export function encodeState<T>(of: T): String {
  return rawEncode(of)
}

/// Inverse of `encodeState` (trust surface: same shapes the app produced).
export function decodeState<T>(of: String): Result<T, DecodeError> {
  return rawDecode(of)
}

/// Client entry: restore model from the state element (if present), attach
/// listeners, skip first paint when the root was SSR'd **and** state decoded.
/// Missing/corrupt state logs and repaints from `initial` (no model/DOM desync).
///
/// `stateElementId` must match the id used in `ssrState` (default: `app.stateElementId`).
export function resume<Model, Msg>(
  root: String,
  stateElementId: String,
  initial: Model,
  view: (Model) => VNode,
  update: (Model, Msg) => Model,
  decode: (UiEvent) => Option<Msg>,
): void {
  let viewHtml = (m: Model) => ui.renderHtml(node: view(m))
  let step = (
    m: Model,
    kind: String,
    action: String,
    payload: String,
    value: String,
  ) => ui.applyDomEvent(
    model: m,
    kind: kind,
    action: action,
    payload: payload,
    value: value,
    control: false,
    alt: false,
    shift: false,
    meta: false,
    decode: decode,
    update: update,
  )
  let fallback = initial
  rawResumeApp(root, stateElementId, fallback, viewHtml, step)

  return void
}

/// SSR-marked mount root: rendered `view(model)` inside `#rootId` with
/// `data-uno-ssr="1"` so the client can skip the first paint.
export function ssrRoot<Model>(rootId: String, model: Model, view: (Model) => VNode): VNode {
  return <div id={rootId} data-uno-ssr="1">${view(model)}</div>
}

/// State script: JSON model for `app.resume`. Place anywhere the boot script
/// can find by id. Default id is `app.stateElementId`.
export function ssrState<Model>(model: Model, elementId: String): VNode {
  // R-JSX-EMBED: free body + `${…}` splice (String→Text at the raw-text boundary).
  return <script type="application/uno-state" id={elementId}>${encodeState(of: model)}</script>
}

/// Module boot script: `import { boot } from entryModule; boot(root)`.
/// `root` is the query selector passed to `boot` / `resume` (e.g. `"#app"`).
/// The module must export `boot(root: String): void` that calls `app.resume`.
export function ssrBoot(entryModule: String, root: String): VNode {
  // Inline JS with host punctuation; Uno values enter only via `${…}` splices.
  return <script type="module">
import { boot } from ${rawJsStringLiteral(of: entryModule)};
boot(${rawJsStringLiteral(of: root)});
</script>
}

/// Root + state + boot as a fragment — no document shell. Apps wrap this in
/// their own JSX document (viewport, title, styles, lang, …).
export function ssrMount<Model>(
  rootId: String,
  model: Model,
  view: (Model) => VNode,
  entryModule: String,
  stateElementId: String,
): VNode {
  return <>
    ${ssrRoot(rootId, model, view)}
    ${ssrState(model, elementId: stateElementId)}
    ${ssrBoot(entryModule, root: "#" + rootId)}
  </>
}
