// A view that cannot be mounted must change nothing: no node, no subscription and
// no part of a view that is already on the page.
import assert from "node:assert/strict";

import { replaceStore, createStore, selectStore } from "../packages/web/browser/reactive_shim.mjs";
import { eachSignal, nodeSignal, startFineGrained, textSignal } from "../packages/web/browser/reactive_ui_shim.mjs";
import { Entry, from, insert } from "../lib/runtime/std/uno/dict.web.mjs";
import { nullaryCtor, shapeCtor } from "../lib/runtime/uno_runtime.mjs";

const dict = (entries) => from(entries).value;

// The few DOM operations the shim uses, with a count of changes to any tree.
let mutations = 0;

class FakeNode {
  constructor(name, data = "") {
    this.name = name;
    this.data = data;
    this.parent = null;
    this.childNodes = [];
    this.attributes = new Map();
  }
  get firstChild() { return this.childNodes[0] ?? null; }
  get nextSibling() {
    if (this.parent === null) return null;
    return this.parent.childNodes[this.parent.childNodes.indexOf(this) + 1] ?? null;
  }
  remove() {
    if (this.parent === null) return;
    mutations += 1;
    this.parent.childNodes.splice(this.parent.childNodes.indexOf(this), 1);
    this.parent = null;
  }
  insertBefore(node, before) {
    if (node.name === "#fragment") {
      for (const child of [...node.childNodes]) this.insertBefore(child, before);
      return;
    }
    node.remove();
    mutations += 1;
    const at = before === null ? this.childNodes.length : this.childNodes.indexOf(before);
    assert.notEqual(at, -1, "insertBefore reference belongs to this parent");
    this.childNodes.splice(at, 0, node);
    node.parent = this;
  }
  appendChild(node) { this.insertBefore(node, null); }
  replaceChildren() {
    mutations += 1;
    for (const child of [...this.childNodes]) child.remove();
  }
  setAttribute(name, value) { this.attributes.set(name, value); }
  getAttribute(name) { return this.attributes.get(name) ?? null; }
  removeAttribute(name) { this.attributes.delete(name); }
  addEventListener() {}
  get text() {
    if (this.name === "#text") return this.data;
    return this.name === "#comment" ? "" : this.childNodes.map((child) => child.text).join("");
  }
}

let root;
globalThis.document = {
  querySelector: () => root,
  createElement: (name) => new FakeNode(name),
  createTextNode: (data) => new FakeNode("#text", data),
  createComment: (data) => new FakeNode("#comment", data),
  createDocumentFragment: () => new FakeNode("#fragment"),
};

const reported = [];
console.error = (...parts) => reported.push(parts);

const text = (value) => shapeCtor("Text", { value });
const frag = (...children) => shapeCtor("Frag", { children });
const element = (name, ...children) => shapeCtor("El", { name, props: [], children });
const malformed = shapeCtor("Malformed", { error: { message: "empty tag name" } });
const cannotMount = /cannot mount this view: empty tag name/;

function page() {
  root = new FakeNode("main");
  root.appendChild(new FakeNode("#text", "server view"));
  mutations = 0;
  reported.length = 0;
}

function start(store, vnode, mode = "ReplaceExisting") {
  startFineGrained("main", store, vnode, () => { throw new Error("no event expected"); }, nullaryCtor(mode));
}

const settled = () => new Promise((resolve) => setTimeout(resolve, 0));

// Initial mounts: wherever the malformed part is, the page keeps its content and
// the store has no subscriber left to run a renderer.
const bound = (store, onRender) => textSignal(selectStore(store, (model) => model.label), (value) => {
  onRender();
  return value;
});
for (const [name, broken] of [
  ["sibling", () => malformed],
  ["nested child", () => element("section", text("a"), element("p", malformed))],
  ["bound node", (store) => nodeSignal(selectStore(store, (model) => model.label), () => malformed)],
  ["repeated row", (store) => eachSignal(selectStore(store, (model) => model.rows), () => malformed)],
]) {
  for (const mode of ["ReplaceExisting", "ResumeExisting"]) {
    page();
    root.setAttribute("data-uno-ssr", "1");
    let renders = 0;
    const model = Object.freeze({ label: "one", rows: dict([Entry("a", 1)]) });
    const store = createStore(model);
    const view = frag(bound(store, () => { renders += 1; }), broken(store));
    const before = renders;
    assert.throws(() => start(store, view, mode), cannotMount, name);
    replaceStore(store, Object.freeze({ ...model, label: "two" }));
    await settled();
    assert.equal(mutations, 0, name + ": the document did not change");
    assert.equal(root.text, "server view", name + ": the page keeps its content");
    assert.equal(renders, before, name + ": no renderer is still subscribed");
  }
}

// A binding that turned malformed between construction and mounting is caught too.
{
  page();
  const store = createStore(Object.freeze({ kind: "good" }));
  const view = frag(text("a"), nodeSignal(selectStore(store, (model) => model.kind), (value) => value === "good" ? text(value) : malformed));
  replaceStore(store, Object.freeze({ kind: "bad" }));
  assert.throws(() => start(store, view), cannotMount);
  assert.equal(mutations, 0);
}

// A malformed update keeps the mounted view, reports itself, and recovers.
{
  page();
  const store = createStore(Object.freeze({ kind: "good", label: "one" }));
  const kind = selectStore(store, (model) => model.kind);
  const label = selectStore(store, (model) => model.label);
  start(store, element("section", nodeSignal(kind, (value) => value === "bad"
    ? frag(text("partial"), malformed)
    : frag(text(value + ":"), textSignal(label, (current) => current)))));
  assert.equal(root.text, "good:one");

  mutations = 0;
  replaceStore(store, Object.freeze({ kind: "bad", label: "one" }));
  await settled();
  assert.equal(root.text, "good:one", "the previous view stays");
  assert.equal(mutations, 0);
  assert.equal(reported.length, 1);
  assert.match(String(reported[0].at(-1)), cannotMount);

  replaceStore(store, Object.freeze({ kind: "bad", label: "two" }));
  await settled();
  assert.equal(root.text, "good:two", "the previous view is still live");
  replaceStore(store, Object.freeze({ kind: "best", label: "three" }));
  await settled();
  assert.equal(root.text, "best:three", "a view that can be mounted replaces it");
}

// A malformed new row leaves every mounted row in place, and other sinks still run.
{
  page();
  const rows = (...keys) => dict(keys.map((key) => Entry(key, key)));
  const store = createStore(Object.freeze({ rows: rows("a", "b"), label: "one" }));
  start(store, frag(
    eachSignal(selectStore(store, (model) => model.rows), (key) => key === "bad" ? malformed : text(key)),
    textSignal(selectStore(store, (model) => model.label), (value) => value),
  ));
  assert.equal(root.text, "abone");
  replaceStore(store, Object.freeze({ rows: rows("b", "bad", "c"), label: "two" }));
  await settled();
  assert.equal(root.text, "abtwo", "the previous rows stay");
  assert.equal(reported.length, 1);
  replaceStore(store, Object.freeze({ rows: rows("c", "b"), label: "two" }));
  await settled();
  assert.equal(root.text, "cbtwo", "the next rows that can be mounted replace them");
}

// A rejected list update keeps the row and store that are on the page, so later
// updates of the same key still reach it, one by one or in one batch.
{
  page();
  const table = (...entries) => dict(entries.map(([key, value]) => Entry(key, value)));
  const store = createStore(Object.freeze({ rows: table(["a", "one"]) }));
  const show = (...entries) => replaceStore(store, Object.freeze({ rows: table(...entries) }));
  start(store, eachSignal(selectStore(store, (model) => model.rows), (key, value) => key === "bad"
    ? malformed
    : textSignal(selectStore(value, (current) => current), (current) => current)));
  assert.equal(root.text, "one");
  show(["bad", "x"]);
  await settled();
  assert.equal(root.text, "one", "the rejected update leaves the row");
  assert.equal(reported.length, 1);
  for (const value of ["two", "three"]) {
    show(["a", value]);
    await settled();
    assert.equal(root.text, value, "the kept row is still live");
  }

  // The new row is validated with the update that brings it, never half applied.
  show(["a", "four"], ["bad", "x"]);
  await settled();
  assert.equal(root.text, "three", "a rejected update changes no row");
  replaceStore(store, Object.freeze({ rows: insert(insert(table(["a", "four"], ["bad", "x"]), "c", "c"), "c", "d") }));
  await settled();
  assert.equal(root.text, "three", "an update on top of a rejected one is checked whole");
  show(["a", "five"], ["c", "six"]);
  await settled();
  assert.equal(root.text, "fivesix");

  // Removed and added again before the page is written: the new store is used.
  show(["c", "six"]);
  show(["a", "seven"], ["c", "six"]);
  await settled();
  assert.equal(root.text, "sevensix");
  show(["a", "eight"], ["c", "six"]);
  await settled();
  assert.equal(root.text, "eightsix");
}

// An append whose predecessor was rejected is not taken as a one-row change.
{
  page();
  const first = dict([Entry("a", "a")]);
  const second = insert(first, "bad", "bad");
  const third = insert(second, "c", "c");
  const store = createStore(Object.freeze({ rows: first }));
  start(store, eachSignal(selectStore(store, (model) => model.rows), (key) => key === "bad" ? malformed : text(key)));
  for (const rows of [second, third]) {
    replaceStore(store, Object.freeze({ rows }));
    await settled();
    assert.equal(root.text, "a");
  }
  assert.equal(reported.length, 2);
  replaceStore(store, Object.freeze({ rows: dict([Entry("a", "a"), Entry("c", "c")]) }));
  await settled();
  assert.equal(root.text, "ac");
}

// A binding whose last update was rejected mounts again once its value is valid,
// although the value changed back while nothing was subscribed.
{
  page();
  const store = createStore(Object.freeze({ outer: "visible", inner: "ok" }));
  const set = async (outer, inner) => {
    replaceStore(store, Object.freeze({ outer, inner }));
    await settled();
  };
  const inner = nodeSignal(selectStore(store, (model) => model.inner), (value) => value === "bad" ? malformed : text(value));
  start(store, nodeSignal(selectStore(store, (model) => model.outer), (value) => value === "visible" ? frag(inner) : text(value)));
  assert.equal(root.text, "ok");
  await set("visible", "bad");
  assert.equal(root.text, "ok");
  await set("hidden", "bad");
  assert.equal(root.text, "hidden");
  await set("hidden", "ok");
  await set("visible", "ok");
  assert.equal(root.text, "ok");
  assert.equal(reported.length, 1, "only the malformed update is reported");
}

process.stdout.write("PASS a view that cannot be mounted changes neither the document nor any subscription\n");
