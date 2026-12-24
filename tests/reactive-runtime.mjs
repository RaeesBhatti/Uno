import {
  createStore,
  currentSignal,
  replaceStore,
  selectStore,
  snapshotStore,
  subscribeSignal,
  transitionStore,
} from "../packages/web/browser/reactive_shim.mjs";
import { runInNewContext } from "node:vm";
import { setFlagsFromString } from "node:v8";
import {
  attrSignal,
  eachSignal,
  textSignal,
} from "../packages/web/browser/reactive_ui_shim.mjs";
import {
  Entry,
  changeSince,
  from as checkedFrom,
  insert,
} from "../lib/runtime/std/uno/dict.web.mjs";
import {
  ctorArg,
  isCtor,
  nullaryCtor,
  shapeCtor,
  record,
  list,
  eq,
  structuralKey,
} from "../lib/runtime/uno_runtime.mjs";

const from = (entries) => checkedFrom(entries).value;

function assert(condition, message) {
  if (!condition) throw new Error(`reactive runtime: ${message}`);
}

const initialItems = from([
  Entry(1, Object.freeze({ title: "one", done: false })),
  Entry(2, Object.freeze({ title: "two", done: false })),
]);
assert(isCtor(Entry("key", "value"), "Entry"), "Dict Entry keeps its nominal constructor tag");
const initial = Object.freeze({
  chooseLeft: true,
  left: Object.freeze({ value: 10 }),
  right: Object.freeze({ value: 20 }),
  unrelated: 0,
  items: initialItems,
});
const store = createStore(initial);

let selectedRuns = 0;
const selected = selectStore(store, (model) => {
  selectedRuns += 1;
  return model.chooseLeft ? model.left.value : model.right.value;
});
let selectedNotifications = 0;
subscribeSignal(selected, () => {
  selectedNotifications += 1;
});

let itemRuns = 0;
const items = selectStore(store, (model) => {
  itemRuns += 1;
  return model.items;
});
let itemNotification = null;
subscribeSignal(items, (after, before) => {
  itemNotification = { after, before };
});

assert(currentSignal(selected) === 10, "initial selector value");
assert(selectedRuns === 1 && itemRuns === 1, "selectors evaluate exactly once initially");

replaceStore(store, Object.freeze({ ...initial, unrelated: 1 }));
assert(selectedRuns === 1, "an unrelated path must not recompute a selector");
assert(itemRuns === 1, "an unrelated path must not recompute a Dict selector");

const rightChanged = Object.freeze({
  ...initial,
  unrelated: 1,
  right: Object.freeze({ value: 21 }),
});
replaceStore(store, rightChanged);
assert(selectedRuns === 1, "an inactive dynamic dependency must not recompute");

const chooseRight = Object.freeze({ ...rightChanged, chooseLeft: false });
replaceStore(store, chooseRight);
assert(currentSignal(selected) === 21, "dynamic dependency switches atomically");
assert(selectedRuns === 2 && selectedNotifications === 1, "one relevant commit causes one recomputation");

const replacement = Object.freeze({ title: "one", done: true });
const nextItems = insert(initialItems, 1, replacement);
transitionStore(store, nextItems, (model, next) => Object.freeze({ ...model, items: next }));
assert(itemRuns === 2, "one Dict change causes one collection-selector recomputation");
assert(itemNotification !== null, "one Dict change notifies its subscriber");
const delta = changeSince(itemNotification.after, itemNotification.before);
assert(delta?.kind === "replace" && delta.key === 1, "Dict replacement retains an exact direct delta");
assert(selectedRuns === 2, "Dict changes do not invalidate an unrelated scalar selector");

// Pattern matching enumerates ADT constructor fields through ctorArg. Tracked
// projections must preserve those keys even though their Proxy target is an
// empty, shape-compatible shell around the frozen Uno value.
const Ready = nullaryCtor("ReactiveTestReady");
const initialControl = shapeCtor("ReactiveTestPending", { request: Ready });
const controlStore = createStore(Object.freeze({
  control: initialControl,
  unrelated: 0,
}));
let controlRuns = 0;
const request = selectStore(controlStore, (model) => {
  controlRuns += 1;
  assert(Object.keys(model.control).join(",") === "request", "tracked ADT keys");
  return ctorArg(model.control, 0);
});
assert(currentSignal(request) === Ready, "tracked ADT payload is readable by ctorArg");
replaceStore(controlStore, Object.freeze({ control: initialControl, unrelated: 1 }));
assert(controlRuns === 1, "unrelated state does not recompute an ADT payload selector");
const Failed = shapeCtor("ReactiveTestFailed", { message: "failed" });
replaceStore(controlStore, Object.freeze({
  control: shapeCtor("ReactiveTestPending", { request: Failed }),
  unrelated: 1,
}));
assert(currentSignal(request) === Failed, "ADT payload replacement invalidates its selector");
assert(controlRuns === 2, "ADT payload replacement recomputes exactly once");

// Detached projections are dormant. Structural bindings detach their obsolete
// subtree before the store reaches later selectors, so a projection that was
// valid only in the old branch must neither run nor throw after unsubscription.
const branchStore = createStore(Object.freeze({ kind: "open", draft: "answer" }));
let branchRuns = 0;
const branchDraft = selectStore(branchStore, (model) => {
  branchRuns += 1;
  if (model.kind !== "open") throw new Error("stale branch projection evaluated");
  return model.draft;
});
const detachBranch = subscribeSignal(branchDraft, () => {});
detachBranch();
replaceStore(branchStore, Object.freeze({ kind: "closed" }));
assert(branchRuns === 1, "an unsubscribed branch projection remains lazy");

// A Signal belongs to whoever can reach it. Unsubscribing or detaching one
// binding releases only that subscription; every other holder keeps a valid,
// live, reusable Signal.
const flush = () => new Promise((resolve) => queueMicrotask(resolve));
const sharedStore = createStore(Object.freeze({ name: "ada", title: "t1", unrelated: 0 }));
const sharedName = selectStore(sharedStore, (model) => model.name);
const labelA = textSignal(sharedName, (value) => "A:" + value);
const labelB = textSignal(sharedName, (value) => "B:" + value);
const titleAttr = attrSignal("title", sharedName, (value) => "T:" + value);
const writes = [];
const detachA = labelA.binding.attach(() => writes.push("A"));
const detachB = labelB.binding.attach(() => writes.push("B"));
const detachAttr = titleAttr.binding.attach(() => writes.push("attr"));
detachA();
assert(currentSignal(sharedName) === "ada", "detaching one binding leaves the shared Signal readable");
replaceStore(sharedStore, Object.freeze({ name: "grace", title: "t1", unrelated: 0 }));
await flush();
assert(labelB.binding.current === "B:grace", "a second text binding keeps updating after the first detaches");
assert(titleAttr.binding.current === "T:grace", "an attribute binding keeps updating after a text binding detaches");
assert(writes.includes("B") && writes.includes("attr") && !writes.includes("A"), "only attached sinks are written");
detachB();
detachAttr();
assert(currentSignal(sharedName) === "grace", "detaching every binding still leaves the user's Signal valid");

// A detached binding and its Signal are reusable, including in a later branch.
const reattach = [];
const detachAgain = labelA.binding.attach(() => reattach.push("A"));
assert(labelA.binding.current === "A:grace", "a reattached binding refreshes from the latest store value");
replaceStore(sharedStore, Object.freeze({ name: "linus", title: "t1", unrelated: 0 }));
await flush();
assert(labelA.binding.current === "A:linus" && reattach.length === 2, "a reattached binding is live again");
detachAgain();
detachAgain();
assert(currentSignal(sharedName) === "linus", "detaching twice is idempotent and releases only its own subscription");

// Repetitions share the same ownership rule.
const rowStore = createStore(Object.freeze({ rows: from([Entry("a", 1)]), other: 0 }));
const rowSignal = selectStore(rowStore, (model) => model.rows);
const rowText = (row) => shapeCtor("Text", { value: String(currentSignal(selectStore(row, (value) => value))) });
const repeatOne = eachSignal(rowSignal, (_key, row) => rowText(row));
const repeatTwo = eachSignal(rowSignal, (_key, row) => rowText(row));
const detachOne = repeatOne.repeat.attach(() => {});
const detachTwo = repeatTwo.repeat.attach(() => {});
detachOne();
replaceStore(rowStore, Object.freeze({ rows: insert(from([Entry("a", 1)]), "b", 2), other: 0 }));
assert(repeatTwo.repeat.rows.length === 2, "a second repetition keeps reconciling after the first detaches");
detachTwo();
assert(currentSignal(rowSignal) !== undefined, "detaching all repetitions leaves the Signal valid");
const detachRepeatAgain = repeatOne.repeat.attach(() => {});
assert(repeatOne.repeat.rows.length === 2, "a detached repetition reattaches and reconciles to the latest Dict");
detachRepeatAgain();

// A projection of the whole value follows it, whether or not it has properties.
for (const [before, after] of [["one", "two"], [Object.freeze({ x: 1 }), Object.freeze({ x: 2 })]]) {
  const wholeStore = createStore(before);
  const whole = selectStore(wholeStore, (value) => value);
  const wholeSeen = [];
  subscribeSignal(whole, (value) => wholeSeen.push(value));
  replaceStore(wholeStore, after);
  assert(currentSignal(whole) === after && wholeSeen.length === 1, "a projection of the whole value is live");
}

// A dormant Signal learns about missed commits from the immutable snapshot it
// last observed, so it needs neither store registration nor a revision counter.
const lazyStore = createStore(Object.freeze({ a: 1, b: 1 }));
let lazyRuns = 0;
const lazy = selectStore(lazyStore, (model) => { lazyRuns += 1; return model.a; });
replaceStore(lazyStore, Object.freeze({ a: 1, b: 2 }));
assert(currentSignal(lazy) === 1 && lazyRuns === 1, "a dormant Signal skips unrelated commits when read");
replaceStore(lazyStore, Object.freeze({ a: 2, b: 2 }));
assert(lazyRuns === 1, "a dormant Signal does not run on commit");
assert(currentSignal(lazy) === 2 && lazyRuns === 2, "a dormant Signal refreshes on read after a related commit");
const seen = [];
const stopLazy = subscribeSignal(lazy, (value) => seen.push(value));
const stopLazyToo = subscribeSignal(lazy, (value) => seen.push("second:" + value));
stopLazy();
stopLazy();
replaceStore(lazyStore, Object.freeze({ a: 3, b: 2 }));
assert(seen.join(",") === "second:3", "a subscription is released exactly once and independently");
stopLazyToo();
replaceStore(lazyStore, Object.freeze({ a: 4, b: 2 }));
assert(currentSignal(lazy) === 4, "a dormant Signal resubscribes against the latest snapshot");

// The Store retains subscribed observers only: unsubscribed projections are
// collectable, and a dormant projection never runs against a removed branch.
setFlagsFromString("--expose-gc");
const gc = runInNewContext("gc");
const retainStore = createStore(Object.freeze({ n: 0 }));
const retained = new Set();
(() => {
  for (let index = 0; index < 50; index += 1) {
    const signal = selectStore(retainStore, (model) => model.n + index);
    subscribeSignal(signal, () => {})();
    retained.add(new WeakRef(signal));
  }
})();
const kept = selectStore(retainStore, (model) => model.n);
const stopKept = subscribeSignal(kept, () => {});
await new Promise((resolve) => setTimeout(resolve, 0));
gc();
await new Promise((resolve) => setTimeout(resolve, 0));
gc();
assert([...retained].every((ref) => ref.deref() === undefined), "unsubscribed Signals are not retained by their Store");
replaceStore(retainStore, Object.freeze({ n: 1 }));
assert(currentSignal(kept) === 1, "a subscribed Signal stays live while collectable ones are reclaimed");
stopKept();

// Notification order is creation order, not ownership. Here the parent
// Signal was created first, so its subscriber detaches the child's only
// subscription before the child would be notified, and the child's projection,
// valid only for the open branch, never runs against the closed one.
const parentStore = createStore(Object.freeze({ kind: "open", draft: "x" }));
const parentKind = selectStore(parentStore, (model) => model.kind);
let childRuns = 0;
const childDraft = selectStore(parentStore, (model) => {
  childRuns += 1;
  if (model.kind !== "open") throw new Error("removed child evaluated");
  return model.draft;
});
let stopChild = subscribeSignal(childDraft, () => {});
subscribeSignal(parentKind, (kind) => { if (kind === "closed") stopChild(); });
replaceStore(parentStore, Object.freeze({ kind: "closed" }));
assert(childRuns === 1, "a child removed by its parent is not evaluated");
replaceStore(parentStore, Object.freeze({ kind: "open", draft: "y" }));
assert(currentSignal(childDraft) === "y" && childRuns === 2, "the removed child's Signal is reusable when its branch returns");

// Review reproduction: the attribute binding retained after the text binding
// detaches must receive its (microtask-scheduled) DOM write exactly once.
const reviewStore = createStore(Object.freeze({ label: "first" }));
const reviewSignal = selectStore(reviewStore, (model) => model.label);
const reviewText = textSignal(reviewSignal, (value) => value);
const reviewAttr = attrSignal("title", reviewSignal, (value) => value);
const detachReviewText = reviewText.binding.attach(() => {});
let reviewNotifications = 0;
const detachReviewAttr = reviewAttr.binding.attach(() => { reviewNotifications += 1; });
detachReviewText();
replaceStore(reviewStore, Object.freeze({ label: "second" }));
assert(reviewAttr.binding.current === "second" && currentSignal(reviewSignal) === "second", "retained attribute observes the shared Signal");
assert(reviewNotifications === 0, "attribute DOM writes are deferred to a microtask");
await flush();
assert(reviewNotifications === 1, "the retained attribute sink is written exactly once");
detachReviewAttr();

// Locked-in contract: subscribed Signals notify in creation order whatever
// order they were subscribed in. A Signal created before its would-be parent
// is notified before that parent; the Store does not infer ownership.
const orderStore = createStore(Object.freeze({ n: 0 }));
const firstCreated = selectStore(orderStore, (model) => model.n);
const secondCreated = selectStore(orderStore, (model) => model.n);
const order = [];
subscribeSignal(secondCreated, () => order.push("second"));
subscribeSignal(firstCreated, () => order.push("first"));
replaceStore(orderStore, Object.freeze({ n: 1 }));
assert(order.join(",") === "first,second", "notification follows creation order, not subscription order");

// Typed Uno carriers must not freeze or structurally serialize capabilities.
for (const embed of [
  (handle) => record({ nested: handle }),
  (handle) => list([handle]),
  (handle) => shapeCtor("ReactiveOwner", { handle }),
]) {
  const nestedStore = createStore(Object.freeze({ n: 0 }));
  embed(nestedStore);
  assert(!Object.isFrozen(nestedStore), "embedded Store stays mutable at its host boundary");
  const nestedSignal = selectStore(nestedStore, (model) => model.n);
  embed(nestedSignal);
  assert(!Object.isFrozen(nestedSignal), "embedded Signal stays mutable at its host boundary");
  replaceStore(nestedStore, Object.freeze({ n: 1 }));
  assert(currentSignal(nestedSignal) === 1, "embedded dormant Signal refreshes after replacement");
  const containingStore = createStore(record({ inner: nestedStore }));
  const projectedCapability = selectStore(containingStore, (model) => snapshotStore(model.inner).n);
  assert(currentSignal(projectedCapability) === 1, "projection keeps an embedded capability's prototype and brand");
  let rejected = false;
  try { structuralKey(nestedStore); } catch (error) { rejected = /unsupported host value/.test(error.message); }
  assert(rejected, "Store cannot serialize bookkeeping as a structural key");
  rejected = false;
  try { structuralKey(nestedSignal); } catch (error) { rejected = /unsupported host value/.test(error.message); }
  assert(rejected, "Signal cannot serialize bookkeeping as a structural key");
}
const leftCapability = createStore(0), rightCapability = createStore(0);
assert(!eq(leftCapability, rightCapability), "different Stores have different identity even at equal snapshots");
const sameProjector = (value) => value;
assert(!eq(selectStore(leftCapability, sameProjector), selectStore(rightCapability, sameProjector)), "different Signals have different identity");
assert(eq(leftCapability, leftCapability), "one capability equals itself");
let proxyEquality = false;
const proxyOwner = createStore(record({ nested: record({ n: 1 }) }));
selectStore(proxyOwner, (model) => { proxyEquality = eq(model.nested, record({ n: 1 })); return model.nested.n; });
assert(proxyEquality, "read-only snapshot projections retain structural equality");

console.log("reactive runtime: ok");
