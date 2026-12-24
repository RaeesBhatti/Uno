// Todo — transactional state + binding-level DOM updates.
//
//   uno build examples/todo/main.uno --target web --out examples/todo/dist
//   cd examples/todo && python3 -m http.server 8766

import "pkg:web/browser/ui"
import { type VNode, type Prop, Prop, type UiEvent, Click, Input, Submit, KeyDown, type PropertyState, PropertyOn, PropertyOff } from "pkg:web/browser/ui"
import "pkg:web/browser/app"
import "pkg:web/browser/reactive" as reactive
import { type Store, type Signal } from "pkg:web/browser/reactive"
import "uno:dict" as dict
import { type Dict, Entry } from "uno:dict"
import { Keep, Drop, type DecodeError, type EncodeError, EncodeError } from "uno:core"
import "uno:codec" as codec
import { type Codec } from "uno:codec"
import "uno:json" as json
import "uno:schema" as schema
import { type Schema } from "uno:schema"
import "uno:list" as list
import "uno:string"
import "uno:int"
import "uno:log"

// ── Model ──────────────────────────────────────────────────────────────

export type Completion =
  | Done
  | NotDone

export type Todo = Todo(id: Int, title: String, done: Completion)

export type Model = Model(nextId: Int, items: Dict<Int, Todo>, draft: String)

// JSON carries an ordered list; Dict's private runtime representation never
// crosses the boundary. Reconstruct keys from ids after checking uniqueness.
type State = State(nextId: Int, items: List<Todo>, draft: String)

let todoSchema: Schema<Todo> = schema.shape({
  id: schema.required(values: schema.int),
  title: schema.required(values: schema.string),
  done: schema.required(values: schema.flag(whenTrue: Done, whenFalse: NotDone)),
})
let stateSchema: Schema<State> = schema.shape({
  nextId: schema.required(values: schema.int),
  items: schema.required(values: schema.list(of: todoSchema)),
  draft: schema.required(values: schema.string),
})
let stateJson = json.codec(using: stateSchema)
let modelCodec: Codec<String, Model> = codec.make(
  decode: (input: String) => match codec.decode(input: input, using: stateJson) {
    Err(error) => Err(error),
    Ok(state) => match restoreItems(rest: state.items, nextId: state.nextId, into: dict.empty()) {
      Err(error) => Err(error),
      Ok(items) => Ok(Model(nextId: state.nextId, items: items, draft: state.draft)),
    },
  },
  encode: (model: Model) => {
    let state = State(
      nextId: model.nextId,
      items: list.map(over: dict.toList(dict: model.items), transform: (entry: Entry<Int, Todo>) => entry.value),
      draft: model.draft,
    )
    // The same identity validation applies to both directions. Reject invalid
    // server models before emitting markup that could not be resumed.
    let validated = restoreItems(rest: state.items, nextId: state.nextId, into: dict.empty())
    produce match validated {
      Err(error) => Err(EncodeError(path: error.path, message: error.message)),
      Ok(items) => if (items == model.items) {
        produce codec.encode(value: state, using: stateJson)
      } else {
        produce Err(EncodeError(path: "items", message: "todo keys must match their ids"))
      },
    }
  },
)

function restoreItems(
  rest: List<Todo>,
  nextId: Int,
  into: Dict<Int, Todo>,
): Result<Dict<Int, Todo>, DecodeError> {
  if (nextId <= 0) {
    return Err(schema.decodeError(path: "nextId", message: "expected positive nextId"))
  }
  return match rest {
    [] => Ok(into),
    [todo, ...tail] => if (todo.id <= 0 || todo.id >= nextId) {
      produce Err(schema.decodeError(path: "items", message: "todo ids must be positive and below nextId"))
    } else if (dict.has(dict: into, key: todo.id)) {
      produce Err(schema.decodeError(path: "items", message: "duplicate todo id"))
    } else {
      produce restoreItems(
        rest: tail,
        nextId: nextId,
        into: dict.insert(dict: into, key: todo.id, value: todo),
      )
    },
  }
}

export type Msg =
  | SetDraft(String)
  | Add
  /// Commit a title from form submit (live DOM value), not only prior Input.
  | AddFrom(String)
  | Toggle(id: Int)
  | ClearDone

export let initial: Model = Model(
  nextId: 3,
  items: {
    1: Todo(id: 1, title: "Learn Uno JSX", done: NotDone),
    2: Todo(id: 2, title: "Ship a todo demo", done: NotDone),
  },
  draft: "",
)

export function update(model: Model, msg: Msg): Model {
  return match msg {
    SetDraft(s) => Model(nextId: model.nextId, items: model.items, draft: s),
    Add => addTodo(model: model, title: model.draft),
    AddFrom(title) => addTodo(model: model, title: title),
    Toggle(id) => match dict.get(dict: model.items, key: id) {
      // A click can arrive after its item was cleared.
      None => model,
      Some(todo) => Model(
        nextId: model.nextId,
        items: dict.insert(
          dict: model.items,
          key: id,
          value: Todo(id: todo.id, title: todo.title, done: todo.done == Done ? NotDone : Done),
        ),
        draft: model.draft,
      ),
    },
    ClearDone => Model(
      nextId: model.nextId,
      items: dict.filter(
        over: model.items,
        where: (todo: Todo) => todo.done == Done ? Drop : Keep,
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
    Err(_) => id,
  }
  let item = Todo(id, title: title, done: NotDone)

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
    KeyDown(_, _, _, _, _, _, _) => None,
  }
}

// ── View (JSX) ─────────────────────────────────────────────────────────

function todoRow(id: Int, todo: Store<Todo>): VNode {
  let done = reactive.select(from: todo, project: (item: Todo) => item.done)
  let checked = reactive.select(from: todo, project: (item: Todo) => item.done == Done ? PropertyOn : PropertyOff)
  let title = reactive.select(from: todo, project: (item: Todo) => item.title)
  let idStr = int.toString(of: id)

  return ui.el(
    tag: "li",
    props: [
      ui.signalAttr(
        name: "class",
        of: done,
        render: (value: Completion) => value == Done ? "todo done" : "todo",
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
          ui.signalBoolProperty(name: "checked", of: checked),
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
  hideEmpty: Signal<PropertyState>,
): VNode {
  return <>
    ${ui.el(
      tag: "p",
      props: [
        Prop(name: "class", value: "empty"),
        ui.signalBoolProperty(name: "hidden", of: hideEmpty),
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
  let hideEmpty = reactive.select(
    from: model,
    project: (state: Model) => match dict.length(of: state.items) | Ok(0) => PropertyOff | Ok(_) => PropertyOn | Err(_) => PropertyOn,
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
      ${todoList(items: items, hideEmpty: hideEmpty)}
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
      if (entry.value.done == Done) {
        produce n
      }

      produce match n + 1 | Ok(v) => v | Err(_) => n
    },
  }
}

/// Browser entry: restore validated SSR state, or report why not and leave the
/// server-rendered DOM unchanged.
export function boot(root: String): void {
  let resumed = app.resumeFineGrained(
    root: root,
    stateElementId: app.stateElementId,
    using: modelCodec,
    view: view,
    update: update,
    decode: decodeEvent,
  )
  return match resumed {
    Ok(_) => void,
    Err(error) => log.error(message: "todo resume failed at " + error.path + ": " + error.message),
  }
}

/// Full HTML document for this app. Chrome (viewport, title, styles) is JSX
/// here; the optional browser app package only supplies the resume mount fragment.
export function renderSsr(model: Model): Result<String, EncodeError> {
  let state = reactive.store(initial: model)
  // DOCTYPE is not an element — prefix the rendered tree.
  let node = try document(model: model, state: state)
  return match ui.renderHtml(node: node) {
    Ok(html) => Ok("<!DOCTYPE html>\n" + html),
    Err(error) => Err(EncodeError(path: "html", message: error.message)),
  }
}

function document(model: Model, state: Store<Model>): Result<VNode, EncodeError> {
  let encoded = try app.ssrState(model: model, elementId: app.stateElementId, using: modelCodec)
  return Ok(<html lang="en">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1" />
      <title>Uno Todo</title>
      <link rel="stylesheet" href="./style.css" />
    </head>
    <body>
      <div id="app" data-uno-ssr="1">${view(model: state)}</div>
      ${encoded}
      ${app.ssrBoot(entryModule: "./dist/main.mjs", root: "#app")}
    </body>
  </html>)
}

/// CLI demo: scripted history → resumable HTML document.
export function main(): String {
  let m0 = initial
  let m1 = update(model: m0, msg: SetDraft("Write the README"))
  let m2 = update(model: m1, msg: Add)
  let m3 = update(model: m2, msg: Toggle(id: 1))
  return match renderSsr(model: m3) {
    Ok(html) => {
      log.info(message: "todo ssr bytes: " + (html |> string.length |> int.toString))
      produce html
    },
    Err(error) => {
      log.error(message: "todo SSR failed at " + error.path + ": " + error.message)
      produce ""
    },
  }
}
