// Optional browser UI — virtual DOM nodes for JSX desugar + HTML rendering + browser apps.
//
// JSX lowers to:
//   <div class="x">hi</div>          →  ui.el(tag: "div", props: […], children: […])
//   <p>Hello ${ui.text(of: name)}</p> → free text + a typed node splice
//   <TodoItem todo={t} />            →  todoItem(todo: t)  (PascalCase → camelCase)
//   <>…</>                           →  ui.frag(children: […])
//
// Children: free text, nested tags, or `${expr}` (attrs still use attr={expr}).
//
// Interactivity (R-UI-APP): pure `view` + `update`; mutable model only in the
// DOM shim. Wire events with `data-action` / `data-payload` attributes, then
// `decode: (event: UiEvent) => Option<Msg>` into app messages.

import "uno:list"
import { Keep, Drop } from "uno:core"
import "uno:html" as html
import { type Node, type HtmlError } from "uno:html"
import { type Dict } from "uno:dict"
import "file:./reactive.uno" as reactive
import { type Store, type Signal } from "file:./reactive.uno"

/// Opaque host subscription used only inside VNode/Prop values.
export type Binding = Binding(private handle: String)

/// Opaque ordered-Dict repetition controller.
export type RepeatBinding = RepeatBinding(private handle: String)

/// A boolean DOM property such as `checked`, `disabled` or `hidden`.
export type PropertyState =
  | PropertyOn
  | PropertyOff

export type Prop =
  | Prop(name: String, value: String)
  | BoundAttr(name: String, current: String, private binding: Binding)
  | BoundBoolProperty(name: String, current: PropertyState, private binding: Binding)

export type VNode =
  // Element names are ordinary data; constructor identity uses the shared runtime slot.
  | El(private name: String, props: List<Prop>, children: List<VNode>)
  | Text(String)
  /// One text-node sink. Its signal reevaluates independently of the view.
  | BoundText(current: String, private binding: Binding)
  /// One independently replaceable subtree. Only this region is reconstructed
  /// when its projected value changes; the surrounding DOM remains retained.
  | BoundNode(current: VNode, private binding: Binding)
  | Frag(children: List<VNode>)
  /// Ordered Dict repetition. Retained keys preserve their DOM ranges.
  | Repeated(children: List<VNode>, private repeat: RepeatBinding)
  /// Trusted HTML already rendered by the caller — **not** escaped.
  /// Use only for SSR composition of pre-escaped fragments (e.g. document
  /// shell around view HTML). Never pass untrusted input.
  | Raw(html: String)
  /// An element that `el` rejected. Rendering or mounting the tree reports it.
  | Malformed(private error: HtmlError)

/// Only `Text` nodes (R-ADT-SUBSET). Raw-text elements (`script` / `style`) take these.
export type TextVNode = { Text } of VNode

/// Whether a modifier key was down when a key event fired.
export type KeyState =
  | Held
  | Released

/// How an app takes over its root: paint it, or keep server-rendered DOM.
export type Mount =
  | RenderFresh
  | ResumeExisting

/// Browser event delivered by `startApp` (from `data-action` / `data-payload`).
export type UiEvent =
  | Click(action: String, payload: String)
  | Input(action: String, payload: String, value: String)
  | Submit(action: String, payload: String, value: String)
  | KeyDown(
    action: String,
    payload: String,
    key: String,
    control: KeyState,
    alt: KeyState,
    shift: KeyState,
    meta: KeyState,
  )

extern "./ui_dom_shim.mjs" {
  // Host owns: query root, listeners, `innerHTML`, mutable model cell, focus restore.
  // Uno owns: DOM kind → UiEvent → decode → update (`step` below).
  // `ResumeExisting` keeps the root's SSR HTML until the first message.
  function startApp as rawStartApp<Model>(
    root: String,
    initial: Model,
    viewHtml: (model: Model) => Result<String, HtmlError>,
    step: (model: Model, kind: String, action: String, payload: String, value: String, control: KeyState, alt: KeyState, shift: KeyState, meta: KeyState) => Option<Model>,
    mount: Mount,
  ): void

}

extern "./reactive_ui_shim.mjs" {
  function textSignal as rawSignalText<T>(of: Signal<T>, render: (value: T) => String): VNode
  function nodeSignal as rawSignalNode<T>(of: Signal<T>, render: (value: T) => VNode): VNode
  function attrSignal as rawSignalAttr<T>(
    name: String,
    of: Signal<T>,
    render: (value: T) => String,
  ): Prop
  function boolPropertySignal as rawSignalBoolProperty(name: String, of: Signal<PropertyState>): Prop
  function eachSignal as rawEach<K, V>(
    over: Signal<Dict<K, V>>,
    render: (key: K, store: Store<V>) => VNode,
  ): VNode
  function startFineGrained as rawStartFineGrained<Model>(
    root: String,
    store: Store<Model>,
    vnode: VNode,
    step: (model: Model, kind: String, action: String, payload: String, value: String, control: KeyState, alt: KeyState, shift: KeyState, meta: KeyState) => Option<Model>,
    mount: Mount,
  ): void
  function startManagedFineGrained as rawStartManagedFineGrained<Model, EventError>(
    root: String,
    store: Store<Model>,
    vnode: VNode,
    handle: (kind: String, action: String, payload: String, value: String, control: KeyState, alt: KeyState, shift: KeyState, meta: KeyState) => AsyncResult<void, EventError>,
    mount: Mount,
  ): void
}

/// Host element (lowercase JSX tags).
export function el(tag: String, props: List<Prop>, children: List<VNode>): VNode {
  // Child grammar needs text capability and cardinality, not recursive
  // rendering of every subtree. Derive that projection from VNode variants
  // and let the portable element validation remain the grammar authority.
  let valid = html.validateElement(
    tag: tag,
    attributes: list.map(over: props, transform: (prop: Prop) => match prop {
      Prop(name, value: _) | BoundAttr(name, current: _, binding: _) | BoundBoolProperty(name, current: _, binding: _) => name,
    }),
    children: list.map(over: children, transform: (child: VNode) => match child {
      Text(value) => html.text(of: value),
      BoundText(current, binding: _) => html.text(of: current),
      _ => html.frag(children: []),
    }),
  )
  return match valid {
    Ok(_) => El(name: tag, props, children),
    Err(error) => Malformed(error: error),
  }
}

/// Text node (string holes and literal text).
export function text(of: String): VNode {
  return Text(of)
}

/// Bind exactly one text node to a projected signal.
export function signalText<T>(of: Signal<T>, render: (value: T) => String): VNode {
  return rawSignalText(of, render)
}

/// Bind one projected VNode subtree to a signal. This is the escape hatch for
/// state whose DOM shape can change (for example parsed rich message parts).
/// Prefer `signalText`, bound properties, and `each` when the shape is stable.
export function signalNode<T>(of: Signal<T>, render: (value: T) => VNode): VNode {
  return rawSignalNode(of, render)
}

/// Bind one string-valued DOM attribute/property. `el` validates its name.
export function signalAttr<T>(name: String, of: Signal<T>, render: (value: T) => String): Prop {
  return rawSignalAttr(name, of, render)
}

/// Bind one boolean DOM property (and its reflected attribute). `el` validates
/// its name.
export function signalBoolProperty(name: String, of: Signal<PropertyState>): Prop {
  return rawSignalBoolProperty(name, of)
}

/// Render a Signal<Dict> as a key-preserving repeated region. The callback is
/// invoked once for each new key and receives a Store scoped to that item.
export function each<K, V>(
  over: Signal<Dict<K, V>>,
  render: (key: K, store: Store<V>) => VNode,
): VNode {
  return rawEach(over, render)
}

/// JSX holes accept typed nodes. Convert dynamic strings with `text` and
/// render ordered Dict repetition with `each` before inserting the result.
export function node(of: VNode): VNode {
  return of
}

/// Text node as `TextVNode` (for raw-text element children).
export function textNode(of: String): TextVNode {
  return Text(of)
}

/// Fragment `<>…</>`.
export function frag(children: List<VNode>): VNode {
  return Frag(children)
}

/// Trusted pre-rendered HTML (no escaping). See `Raw`.
export function raw(trustedHtml: String): VNode {
  return Raw(html: trustedHtml)
}

/// Render a tree to an HTML string (no DOM). Safe for SSR / CLI demos.
export function renderHtml(node: VNode): Result<String, HtmlError> {
  return html.render(node: snapshotNode(node: node))
}

/// Mount a binding-level reactive app. `view` runs once. After that, state
/// transitions invalidate only the Signal projections whose read paths changed;
/// their exact text/attribute/property/repetition sinks update in place.
export function startFineGrained<Model, Msg>(
  root: String,
  initial: Model,
  view: (store: Store<Model>) => VNode,
  update: (model: Model, message: Msg) => Model,
  decode: (event: UiEvent) => Option<Msg>,
): void {
  startFineGrainedMode(
    root: root,
    initial: initial,
    view: view,
    update: update,
    decode: decode,
    mount: RenderFresh,
  )
  return void
}

/// Resume a server-rendered binding graph when the root carries
/// `data-uno-ssr="1"`. DOM/state mismatches fail loudly and rebuild the root.
export function resumeFineGrained<Model, Msg>(
  root: String,
  initial: Model,
  view: (store: Store<Model>) => VNode,
  update: (model: Model, message: Msg) => Model,
  decode: (event: UiEvent) => Option<Msg>,
): void {
  startFineGrainedMode(
    root: root,
    initial: initial,
    view: view,
    update: update,
    decode: decode,
    mount: ResumeExisting,
  )
  return void
}

/// Mount a fine-grained app whose Uno event handler may perform asynchronous
/// effects. The caller owns `state`; effects publish atomic replacements with
/// `reactive.replace` / `reactive.transition`. The view is still constructed
/// exactly once, and only invalidated signal sinks touch the DOM.
///
/// A returned `Err` is reported by the host and is never silently discarded.
export function startManagedFineGrained<Model, EventError>(
  root: String,
  state: Store<Model>,
  view: (store: Store<Model>) => VNode,
  handle: (event: UiEvent) => AsyncResult<void, EventError>,
): void {
  startManagedFineGrainedMode(
    root: root,
    state: state,
    view: view,
    handle: handle,
    mount: RenderFresh,
  )
  return void
}

/// Resume the managed binding graph from server-rendered DOM.
export function resumeManagedFineGrained<Model, EventError>(
  root: String,
  state: Store<Model>,
  view: (store: Store<Model>) => VNode,
  handle: (event: UiEvent) => AsyncResult<void, EventError>,
): void {
  startManagedFineGrainedMode(
    root: root,
    state: state,
    view: view,
    handle: handle,
    mount: ResumeExisting,
  )
  return void
}

async function noEvent<EventError>(): AsyncResult<void, EventError> {
  return Ok(void)
}

function startManagedFineGrainedMode<Model, EventError>(
  root: String,
  state: Store<Model>,
  view: (store: Store<Model>) => VNode,
  handle: (event: UiEvent) => AsyncResult<void, EventError>,
  mount: Mount,
): void {
  let vnode = view(store: state)
  let wireHandler = (
    kind: String,
    action: String,
    payload: String,
    value: String,
    control: KeyState,
    alt: KeyState,
    shift: KeyState,
    meta: KeyState,
  ) => match uiEvent(
    kind: kind,
    action: action,
    payload: payload,
    value: value,
    control: control,
    alt: alt,
    shift: shift,
    meta: meta,
  ) {
    None => noEvent(),
    Some(event) => handle(event: event),
  }
  rawStartManagedFineGrained(
    root: root,
    store: state,
    vnode: vnode,
    handle: wireHandler,
    mount: mount,
  )
  return void
}

function uiEvent(
  kind: String,
  action: String,
  payload: String,
  value: String,
  control: KeyState,
  alt: KeyState,
  shift: KeyState,
  meta: KeyState,
): Option<UiEvent> {
  return match kind {
    "click" => Some(Click(action: action, payload: payload)),
    "input" => Some(Input(action: action, payload: payload, value: value)),
    "submit" => Some(Submit(action: action, payload: payload, value: value)),
    "keydown" => Some(KeyDown(
      action: action,
      payload: payload,
      key: value,
      control: control,
      alt: alt,
      shift: shift,
      meta: meta,
    )),
    _ => None,
  }
}

function startFineGrainedMode<Model, Msg>(
  root: String,
  initial: Model,
  view: (store: Store<Model>) => VNode,
  update: (model: Model, message: Msg) => Model,
  decode: (event: UiEvent) => Option<Msg>,
  mount: Mount,
): void {
  let state = reactive.store(initial)
  let vnode = view(store: state)
  let step = (
    model: Model,
    kind: String,
    action: String,
    payload: String,
    value: String,
    control: KeyState,
    alt: KeyState,
    shift: KeyState,
    meta: KeyState,
  ) => applyDomEvent(
    model: model,
    kind: kind,
    action: action,
    payload: payload,
    value: value,
    control: control,
    alt: alt,
    shift: shift,
    meta: meta,
    decode: decode,
    update: update,
  )
  rawStartFineGrained(
    root: root,
    store: state,
    vnode: vnode,
    step: step,
    mount: mount,
  )

  return void
}

/// Apply one browser event: map wire kind → `UiEvent` → `decode` → `update`.
/// Returns `None` when the kind is unknown or `decode` rejects the event.
///
/// `kind` is the host wire string: `"click"` | `"input"` | `"submit"` | `"keydown"`.
export function applyDomEvent<Model, Msg>(
  model: Model,
  kind: String,
  action: String,
  payload: String,
  value: String,
  control: KeyState,
  alt: KeyState,
  shift: KeyState,
  meta: KeyState,
  decode: (event: UiEvent) => Option<Msg>,
  update: (model: Model, message: Msg) => Model,
): Option<Model> {
  let event = uiEvent(
    kind: kind,
    action: action,
    payload: payload,
    value: value,
    control: control,
    alt: alt,
    shift: shift,
    meta: meta,
  )

  return match event {
    None => None,
    Some(ev) => match decode(event: ev) {
      None => None,
      Some(msg) => Some(update(model: model, message: msg)),
    },
  }
}

/// Mount an interactive app at `root` (CSS selector). Mutable model is held only
/// in the browser shim (§9.2). TEA step logic lives here; the shim only does DOM I/O.
///
/// Event protocol on the rendered HTML:
/// - `[data-action]` click → `Click(action, payload)` (`data-payload` optional)
/// - `input`/`textarea` with `[data-action]` → `Input(action, payload, value)`
/// - `form[data-action]` submit → `Submit(action, payload, value)`
/// - `[data-key-action]` keydown → `KeyDown(action, payload, key, modifiers)`
///
/// Prefer `browser app` `resume` for SSR + resumable boot. This entry always paints
/// once from `initial` (CSR).
export function startApp<Model, Msg>(
  root: String,
  initial: Model,
  view: (model: Model) => VNode,
  update: (model: Model, message: Msg) => Model,
  decode: (event: UiEvent) => Option<Msg>,
): void {
  startAppResumed(
    root: root,
    initial: initial,
    view: view,
    update: update,
    decode: decode,
    mount: RenderFresh,
  )
  return void
}

/// Like `startApp`, but with `ResumeExisting` the existing DOM under
/// `root` is kept until the first message (SSR resume — R-APP-RESUME).
export function startAppResumed<Model, Msg>(
  root: String,
  initial: Model,
  view: (model: Model) => VNode,
  update: (model: Model, message: Msg) => Model,
  decode: (event: UiEvent) => Option<Msg>,
  mount: Mount,
): void {
  let viewHtml = (m: Model) => renderHtml(node: view(model: m))
  let step = (
    m: Model,
    kind: String,
    action: String,
    payload: String,
    value: String,
    control: KeyState,
    alt: KeyState,
    shift: KeyState,
    meta: KeyState,
  ) => applyDomEvent(
    model: m,
    kind: kind,
    action: action,
    payload: payload,
    value: value,
    control: control,
    alt: alt,
    shift: shift,
    meta: meta,
    decode: decode,
    update: update,
  )
  rawStartApp(
    root: root,
    initial: initial,
    viewHtml: viewHtml,
    step: step,
    mount: mount,
  )

  return void
}

// This adapter observes the VNode's captured SSR snapshot. Mutable browser
// handles retain their DOM lifecycle in the host; HTML grammar and rendering
// belong exclusively to the portable Node constructors and renderer.
function snapshotNode(node: VNode): Node {
  return match node {
    Text(value) => html.text(of: value),
    BoundText(current, binding: _) => html.text(of: current),
    BoundNode(current, binding: _) => snapshotNode(node: current),
    Frag(children) => html.frag(children: list.map(
      over: children,
      transform: (child: VNode) => snapshotNode(node: child),
    )),
    Repeated(children, repeat: _) => html.frag(children: list.map(
      over: children,
      transform: (child: VNode) => snapshotNode(node: child),
    )),
    El(name, props, children) => snapshotElement(
      name: name,
      props: props,
      children: list.map(
        over: children,
        transform: (child: VNode) => snapshotNode(node: child),
      ),
    ),
    Raw(markup) => html.raw(trustedHtml: markup),
    Malformed(error) => html.malformed(error: error),
  }
}

function snapshotElement(
  name: String,
  props: List<Prop>,
  children: List<Node>,
): Node {
  let retained = list.filter(
    over: props,
    where: (prop: Prop) => match prop {
      BoundBoolProperty(name: _, current: current, binding: _) => current == PropertyOn ? Keep : Drop,
      _ => Keep,
    },
  )
  let attributes = list.map(
    over: retained,
    transform: (prop: Prop) => match prop {
      Prop(name, value) => html.prop(name: name, value: value),
      BoundAttr(name, current, binding: _) => html.prop(name: name, value: current),
      BoundBoolProperty(name, current: _, binding: _) => html.prop(name: name, value: ""),
    },
  )
  return html.el(tag: name, props: attributes, children: children)
}
