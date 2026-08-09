import {
  createStore,
  currentSignal,
  replaceStore,
  selectStore,
  subscribeSignal,
  transitionStore,
} from "../lib/std/web/reactive_shim.mjs";
import {
  Entry,
  changeSince,
  from,
  insert,
} from "../lib/runtime/std/ono/dict.web.mjs";
import {
  ctorArg,
  ctorTag,
  nullaryCtor,
  shapeCtor,
} from "../lib/runtime/ono_runtime.mjs";

function assert(condition, message) {
  if (!condition) throw new Error(`reactive runtime: ${message}`);
}

const initialItems = from([
  Entry(1, Object.freeze({ title: "one", done: false })),
  Entry(2, Object.freeze({ title: "two", done: false })),
]);
assert(Entry("key", "value").tag === ctorTag("Entry"), "Dict Entry keeps its nominal constructor tag");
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
// empty, shape-compatible shell around the frozen Ono value.
const Ready = nullaryCtor("ReactiveTestReady");
const initialControl = shapeCtor("ReactiveTestPending", { request: Ready });
const controlStore = createStore(Object.freeze({
  control: initialControl,
  unrelated: 0,
}));
let controlRuns = 0;
const request = selectStore(controlStore, (model) => {
  controlRuns += 1;
  assert(Object.keys(model.control).join(",") === "tag,request", "tracked ADT keys");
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
// valid only in the old branch must neither run nor panic after unsubscription.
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

console.log("reactive runtime: ok");
