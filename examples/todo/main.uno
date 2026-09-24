// Todo — transactional state + binding-level DOM updates.
//
//   uno build examples/todo/main.uno --target web --out examples/todo/dist
//   cd examples/todo && python3 -m http.server 8766

import "web:ui"
import { type VNode, type Prop, Prop, type UiEvent, Click, Input, Submit } from "web:ui"
import "web:app"
import "web:reactive" as reactive
import { type Store, type Signal } from "web:reactive"
import "uno:dict" as dict
import { type Dict, Entry } from "uno:dict"
import { Keep, Drop } from "uno:core"
import "uno:string"
import "uno:int"
import "uno:log"

// ── Model ──────────────────────────────────────────────────────────────

export type Todo = Todo(id: Int, title: String, done: Bool)

export type Model = Model(nextId: Int, items: Dict<Int, Todo>, draft: String)

export type Msg =
  | SetDraft(String)
  | Add
  /// Commit a title from form submit (live DOM value), not only prior Input.
  | AddFrom(String)
  | Toggle(id: Int)
  | ClearDone

export let initial: Model = Model(
  nextId: 3,
  items: dict.from(entries: [
    Entry(key: 1, value: Todo(id: 1, title: "Learn Uno JSX", done: false)),
    Entry(key: 2, value: Todo(id: 2, title: "Ship a todo demo", done: false)),
  ]),
  draft: "",
)

export function update(model: Model, msg: Msg): Model {
  return match msg {
    SetDraft(s) => Model(nextId: model.nextId, items: model.items, draft: s),
    Add => addTodo(model: model, title: model.draft),
    AddFrom(title) => addTodo(model: model, title: title),
    Toggle(id) => match dict.get(dict: model.items, key: id) {
      None => panic("todo: toggle referenced a missing id"),
      Some(todo) => Model(
        nextId: model.nextId,
        items: dict.insert(
          dict: model.items,
          key: id,
          value: Todo(id: todo.id, title: todo.title, done: !todo.done),
        ),
        draft: model.draft,
      ),
    },
    ClearDone => Model(
      nextId: model.nextId,
      items: dict.filter(
        over: model.items,
        where: (todo: Todo) => todo.done ? Drop : Keep,
      ),
      draft: model.draft,
    ),
  }
}

function addTodo(model: Model, title: String): Model {
  if (string.length(of: title) == 0) {
    return model
  }

  let id = model.nextId
  // Never reuse ids on overflow (invalid multi-id state).
  let n = match id + 1 {
    Ok(v) => v,
    Err(_) => panic("todo: nextId overflow"),
  }
  let item = Todo(id, title: title, done: false)

  return Model(
    nextId: n,
    items: dict.insert(dict: model.items, key: id, value: item),
    draft: "",
  )
}

/// Map DOM events (`data-action` / `data-payload`) to messages.
export function decodeEvent(event: UiEvent): Option<Msg> {
  return match event {
    Click(action, payload) => match action {
      "toggle" => match int.fromString(of: payload) | Ok(id) => Some(Toggle(id)) | Err(_) => None,
      "add" => Some(Add),
      "clear" => Some(ClearDone),
      _ => None,
    },
    Input(action, _, value) => match action | "draft" => Some(SetDraft(value)) | _ => None,
    // Use the live field value so autofill / submit without a prior input event still works.
    Submit(action, _, value) => match action {
      "add" => Some(AddFrom(value)),
      _ => None,
    },
  }
}

// ── View (JSX) ─────────────────────────────────────────────────────────

function todoRow(id: Int, todo: Store<Todo>): VNode {
  let done = reactive.select(from: todo, project: (item: Todo) => item.done)
  let title = reactive.select(from: todo, project: (item: Todo) => item.title)
  let idStr = int.toString(of: id)

  return ui.el(
    tag: "li",
    props: [
      ui.signalAttr(
        name: "class",
        of: done,
        render: (isDone: Bool) => isDone ? "todo done" : "todo",
      ),
      Prop(name: "data-id", value: idStr),
    ],
    children: [
      ui.el(
        tag: "input",
        props: [
          Prop(name: "class", value: "toggle"),
          Prop(name: "type", value: "checkbox"),
          Prop(name: "data-action", value: "toggle"),
          Prop(name: "data-payload", value: idStr),
          ui.signalBoolProperty(name: "checked", of: done),
        ],
        children: [],
      ),
      ui.el(
        tag: "span",
        props: [Prop(name: "title", value: "Todo title")],
        children: [ui.signalText(of: title, render: (value: String) => value)],
      ),
    ],
  )
}

function todoList(
  items: Signal<Dict<Int, Todo>>,
  hasItems: Signal<Bool>,
): VNode {
  return <>
    ${ui.el(
      tag: "p",
      props: [
        Prop(name: "class", value: "empty"),
        ui.signalBoolProperty(name: "hidden", of: hasItems),
      ],
      children: [ui.text(of: "Nothing here — add a todo.")],
    )}
    ${ui.el(
      tag: "ul",
      props: [Prop(name: "class", value: "todos")],
      children: [ui.each(over: items, render: todoRow)],
    )}
  </>
}

export function view(model: Store<Model>): VNode {
  let items = reactive.select(from: model, project: (state: Model) => state.items)
  let draft = reactive.select(from: model, project: (state: Model) => state.draft)
  let openLabel = reactive.select(
    from: model,
    project: (state: Model) => int.toString(of: countOpen(items: state.items)) + " open",
  )
  let hasItems = reactive.select(
    from: model,
    project: (state: Model) => match dict.length(of: state.items) | Ok(0) => false | Ok(_) => true | Err(_) => panic("todo: item count overflow"),
  )
  let draftInput = ui.el(
    tag: "input",
    props: [
      Prop(name: "class", value: "draft-input"),
      Prop(name: "type", value: "text"),
      Prop(name: "placeholder", value: "What needs doing?"),
      Prop(name: "data-action", value: "draft"),
      ui.signalAttr(name: "value", of: draft, render: (value: String) => value),
    ],
    children: [],
  )

  return <div class="app">
    <header>
      <h1>Uno todos</h1>
      <p class="sub">${ui.signalText(of: openLabel, render: (value: String) => value)}</p>
    </header>
    <section class="panel">
      <form class="composer" data-action="add">
        ${draftInput}
        <button type="submit" class="btn" data-action="add">
          Add
        </button>
      </form>
      ${todoList(items: items, hasItems: hasItems)}
      <p class="toolbar">
        <button type="button" class="btn ghost" data-action="clear">
          Clear done
        </button>
      </p>
    </section>
    <footer>
      <p>Transactional Uno state with binding-level DOM updates.</p>
    </footer>
  </div>
}

function countOpen(items: Dict<Int, Todo>): Int {
  return countOpenEntries(entries: dict.toList(dict: items))
}

function countOpenEntries(entries: List<Entry<Int, Todo>>): Int {
  return match entries {
    [] => 0,
    [entry, ...rest] => {
      let n = countOpenEntries(entries: rest)
      if (entry.value.done) {
        produce n
      }

      produce match n + 1 | Ok(v) => v | Err(_) => n
    },
  }
}

/// Browser entry: resume from SSR state blob when present (R-APP-RESUME).
export function boot(root: String): void {
  app.resumeFineGrained(
    root: root,
    stateElementId: app.stateElementId,
    initial: initial,
    view: view,
    update: update,
    decode: decodeEvent,
  )

  return void
}

/// Full HTML document for this app. Chrome (viewport, title, styles) is JSX
/// here; `web:app` only supplies the resume mount fragment.
export function renderSsr(model: Model): String {
  let state = reactive.store(initial: model)
  // DOCTYPE is not an element — prefix the rendered tree.
  return "<!DOCTYPE html>\n" + ui.renderHtml(node: document(model: model, state: state))
}

function document(model: Model, state: Store<Model>): VNode {
  return <html lang="en">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1" />
      <title>Uno Todo</title>
      <link rel="stylesheet" href="./style.css" />
    </head>
    <body>
      <div id="app" data-uno-ssr="1">${view(model: state)}</div>
      ${app.ssrState(model, elementId: app.stateElementId)}
      ${app.ssrBoot(entryModule: "./dist/main.mjs", root: "#app")}
    </body>
  </html>
}

/// CLI demo: scripted history → resumable HTML document.
export function main(): String {
  let m0 = initial
  let m1 = update(model: m0, msg: SetDraft("Write the README"))
  let m2 = update(model: m1, msg: Add)
  let m3 = update(model: m2, msg: Toggle(id: 1))
  let html = renderSsr(model: m3)
  log.info(message: "todo ssr bytes: " + (html |> string.length |> int.toString))

  return html
}
