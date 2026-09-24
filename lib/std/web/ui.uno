// web:ui — virtual DOM nodes for JSX desugar + HTML rendering + browser apps.
//
// JSX lowers to:
//   <div class="x">hi</div>          →  ui.el(tag: "div", props: […], children: […])
//   <p>Hello ${name}</p>             →  free text + `${…}` splice
//   <TodoItem todo={t} />            →  todoItem(todo: t)  (PascalCase → camelCase)
//   <>…</>                           →  ui.frag(children: […])
//
// Children: free text, nested tags, or `${expr}` (attrs still use attr={expr}).
//
// Interactivity (R-UI-APP): pure `view` + `update`; mutable model only in the
// DOM shim. Wire events with `data-action` / `data-payload` attributes, then
// `decode: (UiEvent) => Option<Msg>` into app messages.

import "uno:list"
import { type Dict } from "uno:dict"
import "web:reactive" as reactive
import { type Store, type Signal } from "web:reactive"

/// Opaque host subscription used only inside VNode/Prop values.
export type Binding = Binding(private handle: String)

/// Opaque ordered-Dict repetition controller.
export type RepeatBinding = RepeatBinding(private handle: String)

export type Prop =
  | Prop(name: String, value: String)
  | BoundAttr(name: String, current: String, private binding: Binding)
  | BoundBoolProperty(name: String, current: Bool, private binding: Binding)

export type VNode =
  // Field is `name` (not `tag`) so the runtime ADT discriminant is not overwritten.
  | El(name: String, props: List<Prop>, children: List<VNode>)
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

/// Only `Text` nodes (R-ADT-SUBSET). Raw-text elements (`script` / `style`) take these.
export type TextVNode = { Text } of VNode

/// Browser event delivered by `startApp` (from `data-action` / `data-payload`).
export type UiEvent =
  | Click(action: String, payload: String)
  | Input(action: String, payload: String, value: String)
  | Submit(action: String, payload: String, value: String)
  | KeyDown(
    action: String,
    payload: String,
    key: String,
    control: Bool,
    alt: Bool,
    shift: Bool,
    meta: Bool,
  )

extern "./ui_dom_shim.mjs" {
  // Host owns: query root, listeners, `innerHTML`, mutable model cell, focus restore.
  // Uno owns: DOM kind → UiEvent → decode → update (`step` below).
  // `skipFirstPaint`: true when the root already holds SSR HTML (resumability).
  function startApp as rawStartApp<Model>(
    root: String,
    initial: Model,
    viewHtml: (Model) => String,
    step: (Model, String, String, String, String, Bool, Bool, Bool, Bool) => Option<Model>,
    skipFirstPaint: Bool,
  ): void
  // Validate names; throw (Uno panic) if unsafe — never emit unescaped injection.
  function requireSafeTagName(of: String): void
  function requireSafeAttrName(of: String): void
  // Single-pass host escape (avoids O(n²) pure-Uno char walk freezing paints).
  function escapeHtml as rawEscapeHtml(of: String): String
  function escapeRawText as rawEscapeRawText(of: String): String
  /// JSX hole normalization: String → Text, VNode → itself. Lists are rejected;
  /// repeated UI requires ordered Dict identity through `ui.each`.
  function coerceNode as rawCoerceNode<T>(of: T): VNode
}

extern "./reactive_ui_shim.mjs" {
  function textSignal as rawSignalText<T>(of: Signal<T>, render: (T) => String): VNode
  function nodeSignal as rawSignalNode<T>(of: Signal<T>, render: (T) => VNode): VNode
  function attrSignal as rawSignalAttr<T>(
    name: String,
    of: Signal<T>,
    render: (T) => String,
  ): Prop
  function boolPropertySignal as rawSignalBoolProperty(name: String, of: Signal<Bool>): Prop
  function eachSignal as rawEach<K, V>(
    over: Signal<Dict<K, V>>,
    render: (K, Store<V>) => VNode,
  ): VNode
  function startFineGrained as rawStartFineGrained<Model>(
    root: String,
    store: Store<Model>,
    vnode: VNode,
    step: (Model, String, String, String, String, Bool, Bool, Bool, Bool) => Option<Model>,
    allowResume: Bool,
  ): void
  function startManagedFineGrained as rawStartManagedFineGrained<Model, EventError>(
    root: String,
    store: Store<Model>,
    vnode: VNode,
    handle: (String, String, String, String, Bool, Bool, Bool, Bool) => AsyncResult<void, EventError>,
    allowResume: Bool,
  ): void
}

/// Host element (lowercase JSX tags).
export function el(tag: String, props: List<Prop>, children: List<VNode>): VNode {
  return El(name: tag, props, children)
}

/// Text node (string holes and literal text).
export function text(of: String): VNode {
  return Text(of)
}

/// Bind exactly one text node to a projected signal.
export function signalText<T>(of: Signal<T>, render: (T) => String): VNode {
  return rawSignalText(of, render)
}

/// Bind one projected VNode subtree to a signal. This is the escape hatch for
/// state whose DOM shape can change (for example parsed rich message parts).
/// Prefer `signalText`, bound properties, and `each` when the shape is stable.
export function signalNode<T>(of: Signal<T>, render: (T) => VNode): VNode {
  return rawSignalNode(of, render)
}

/// Bind one string-valued DOM attribute/property.
export function signalAttr<T>(name: String, of: Signal<T>, render: (T) => String): Prop {
  return rawSignalAttr(name, of, render)
}

/// Bind one boolean DOM property (and its reflected attribute).
export function signalBoolProperty(name: String, of: Signal<Bool>): Prop {
  return rawSignalBoolProperty(name, of)
}

/// Render a Signal<Dict> as a key-preserving repeated region. The callback is
/// invoked once for each new key and receives a Store scoped to that item.
export function each<K, V>(
  over: Signal<Dict<K, V>>,
  render: (K, Store<V>) => VNode,
): VNode {
  return rawEach(over, render)
}

export function node<T>(of: T): VNode {
  return rawCoerceNode(of)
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
export function raw(html: String): VNode {
  return Raw(html: html)
}

/// Render a tree to an HTML string (no DOM). Safe for SSR / CLI demos.
export function renderHtml(node: VNode): String {
  return match node {
    Text(s) => escapeHtml(s),
    BoundText(current, binding: _) => escapeHtml(s: current),
    BoundNode(current, binding: _) => renderHtml(node: current),
    Frag(children: cs) => renderChildren(cs),
    Repeated(children: cs, repeat: _) => renderChildren(cs),
    El(name, props, children) => renderEl(name, props, children),
    Raw(html) => html,
  }
}

/// Mount a binding-level reactive app. `view` runs once. After that, state
/// transitions invalidate only the Signal projections whose read paths changed;
/// their exact text/attribute/property/repetition sinks update in place.
export function startFineGrained<Model, Msg>(
  root: String,
  initial: Model,
  view: (Store<Model>) => VNode,
  update: (Model, Msg) => Model,
  decode: (UiEvent) => Option<Msg>,
): void {
  startFineGrainedMode(
    root: root,
    initial: initial,
    view: view,
    update: update,
    decode: decode,
    allowResume: false,
  )
  return void
}

/// Resume a server-rendered binding graph when the root carries
/// `data-uno-ssr="1"`. DOM/state mismatches fail loudly and rebuild the root.
export function resumeFineGrained<Model, Msg>(
  root: String,
  initial: Model,
  view: (Store<Model>) => VNode,
  update: (Model, Msg) => Model,
  decode: (UiEvent) => Option<Msg>,
): void {
  startFineGrainedMode(
    root: root,
    initial: initial,
    view: view,
    update: update,
    decode: decode,
    allowResume: true,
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
  view: (Store<Model>) => VNode,
  handle: (UiEvent) => AsyncResult<void, EventError>,
): void {
  startManagedFineGrainedMode(
    root: root,
    state: state,
    view: view,
    handle: handle,
    allowResume: false,
  )
  return void
}

/// Resume the managed binding graph from server-rendered DOM.
export function resumeManagedFineGrained<Model, EventError>(
  root: String,
  state: Store<Model>,
  view: (Store<Model>) => VNode,
  handle: (UiEvent) => AsyncResult<void, EventError>,
): void {
  startManagedFineGrainedMode(
    root: root,
    state: state,
    view: view,
    handle: handle,
    allowResume: true,
  )
  return void
}

function startManagedFineGrainedMode<Model, EventError>(
  root: String,
  state: Store<Model>,
  view: (Store<Model>) => VNode,
  handle: (UiEvent) => AsyncResult<void, EventError>,
  allowResume: Bool,
): void {
  let vnode = view(state)
  let wireHandler = (
    kind: String,
    action: String,
    payload: String,
    value: String,
    control: Bool,
    alt: Bool,
    shift: Bool,
    meta: Bool,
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
    None => Ok(void),
    Some(event) => handle(event),
  }
  rawStartManagedFineGrained(
    root: root,
    store: state,
    vnode: vnode,
    handle: wireHandler,
    allowResume: allowResume,
  )
  return void
}

function uiEvent(
  kind: String,
  action: String,
  payload: String,
  value: String,
  control: Bool,
  alt: Bool,
  shift: Bool,
  meta: Bool,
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
  view: (Store<Model>) => VNode,
  update: (Model, Msg) => Model,
  decode: (UiEvent) => Option<Msg>,
  allowResume: Bool,
): void {
  let state = reactive.store(initial)
  let vnode = view(state)
  let step = (
    model: Model,
    kind: String,
    action: String,
    payload: String,
    value: String,
    control: Bool,
    alt: Bool,
    shift: Bool,
    meta: Bool,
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
    allowResume: allowResume,
  )

  return void
}

/// Apply one browser event: map wire kind → `UiEvent` → `decode` → `update`.
/// Returns `None` when the kind is unknown or `decode` rejects the event.
///
/// `kind` is the host wire string: `"click"` | `"input"` | `"submit"`.
export function applyDomEvent<Model, Msg>(
  model: Model,
  kind: String,
  action: String,
  payload: String,
  value: String,
  control: Bool,
  alt: Bool,
  shift: Bool,
  meta: Bool,
  decode: (UiEvent) => Option<Msg>,
  update: (Model, Msg) => Model,
): Option<Model> {
  let event: Option<UiEvent> = match kind {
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

  return match event {
    None => None,
    Some(ev) => match decode(ev) {
      None => None,
      Some(msg) => Some(update(model, msg)),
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
/// Prefer `web:app` `resume` for SSR + resumable boot. This entry always paints
/// once from `initial` (CSR).
export function startApp<Model, Msg>(
  root: String,
  initial: Model,
  view: (Model) => VNode,
  update: (Model, Msg) => Model,
  decode: (UiEvent) => Option<Msg>,
): void {
  let viewHtml = (m: Model) => renderHtml(node: view(m))
  let step = (
    m: Model,
    kind: String,
    action: String,
    payload: String,
    value: String,
    control: Bool,
    alt: Bool,
    shift: Bool,
    meta: Bool,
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
  let skipFirstPaint = false
  rawStartApp(root, initial, viewHtml, step, skipFirstPaint)

  return void
}

/// Like `startApp`, but when `skipFirstPaint` is true the existing DOM under
/// `root` is kept until the first message (SSR resume — R-APP-RESUME).
export function startAppResumed<Model, Msg>(
  root: String,
  initial: Model,
  view: (Model) => VNode,
  update: (Model, Msg) => Model,
  decode: (UiEvent) => Option<Msg>,
  skipFirstPaint: Bool,
): void {
  let viewHtml = (m: Model) => renderHtml(node: view(m))
  let step = (
    m: Model,
    kind: String,
    action: String,
    payload: String,
    value: String,
    control: Bool,
    alt: Bool,
    shift: Bool,
    meta: Bool,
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
  rawStartApp(root, initial, viewHtml, step, skipFirstPaint)

  return void
}

function renderEl(name: String, props: List<Prop>, children: List<VNode>): String {
  requireSafeTagName(of: name)

  return match name {
    "area" | "base" | "br" | "col" | "embed" | "hr" | "img" | "input" | "link" | "meta" | "param" | "source" | "track" | "wbr" => "<" + name + renderProps(
      props,
    ) + " />",
    // script/style are raw-text elements: do not HTML-entity-escape body (JSON/JS/CSS
    // must round-trip). Only break `</script` / `</style` sequences.
    "script" | "style" => "<" + name + renderProps(props) + ">" + renderRawTextChildren(
      cs: requireTextChildren(cs: children),
    ) + "</" + name + ">",
    _ => "<" + name + renderProps(props) + ">" + renderChildren(cs: children) + "</" + name + ">",
  }
}

function renderChildren(cs: List<VNode>): String {
  return match cs | [] => "" | [h, ...rest] => renderHtml(node: h) + renderChildren(cs: rest)
}

/// Narrow general children to text-only. Panics on nested `El` / `Frag`
/// (invalid for raw-text elements). Prefer building `List<TextVNode>` at the source.
function requireTextChildren(cs: List<VNode>): List<TextVNode> {
  return match cs {
    [] => [],
    [Text(s), ...rest] => list.prepend(
      item: textNode(of: s),
      onto: requireTextChildren(cs: rest),
    ),
    [_, ..._] => panic("ui.renderHtml: script/style children must be text only"),
  }
}

/// Children of raw-text elements (`script` / `style`): only `TextVNode` (R-ADT-SUBSET).
/// Escape is breakout-only (`</` → `<\\/`), not full HTML entity encoding.
function renderRawTextChildren(cs: List<TextVNode>): String {
  return match cs {
    [] => "",
    [node, ...rest] => {
      let Text(s) = node
      produce escapeRawText(s: s) + renderRawTextChildren(cs: rest)
    },
  }
}

/// Prevent `</script` / `</style` from closing the element during HTML parse.
function escapeRawText(s: String): String {
  return rawEscapeRawText(of: s)
}

function renderProps(props: List<Prop>): String {
  return match props {
    [] => "",
    [Prop(name, value), ...rest] => {
      requireSafeAttrName(of: name)
      produce " " + name + "=\"" + escapeAttr(s: value) + "\"" + renderProps(props: rest)
    },
    [BoundAttr(name, current, binding: _), ...rest] => {
      requireSafeAttrName(of: name)
      produce " " + name + "=\"" + escapeAttr(s: current) + "\"" + renderProps(props: rest)
    },
    [BoundBoolProperty(name, current, binding: _), ...rest] => {
      requireSafeAttrName(of: name)
      produce if (current) {
        produce " " + name + "=\"\"" + renderProps(props: rest)
      } else {
        produce renderProps(props: rest)
      }
    },
    // List exhaust: rest after head always covered; keep wildcard for checker.
    _ => "",
  }
}

function escapeHtml(s: String): String {
  return rawEscapeHtml(of: s)
}

function escapeAttr(s: String): String {
  return escapeHtml(s)
}
