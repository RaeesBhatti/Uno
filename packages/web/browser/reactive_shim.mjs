// Transactional path-tracked state for browser reactive.
// Mutable bookkeeping is deliberately confined to this host boundary.

import { changeSince as dictChangeSince } from "#uno-runtime/dict";
import { ctorName, isConstructor, isList } from "#uno-runtime";
import { fresh as freshIdentity } from "#uno-runtime/identity";

const MAX_CHANGED_PATHS = 4096;
const RAW = Symbol("uno.reactive.raw");
const HOST_HANDLE = Symbol.for("uno.host.handle");
// Constructor identity is not a string-keyed field, so it has its own path
// segment that no Uno field name can spell.
const CTOR_PATH = "\0ctor";

// A Store retains only the Signals that currently have subscribers. A Signal
// with no subscriber is owned by whoever can reach it and remembers the
// immutable snapshot it last observed, so the next read compares that snapshot
// with the current one instead of depending on registration in the Store.
class StoreHandle {
  constructor(value) {
    Object.defineProperty(this, HOST_HANDLE, { value: true });
    Object.defineProperty(this, "identity", { value: freshIdentity(), enumerable: true });
    this.value = value;
    this.subscribed = new Set();
    this.nextId = 0;
  }
}

class SignalHandle {
  constructor(store, project) {
    Object.defineProperty(this, HOST_HANDLE, { value: true });
    Object.defineProperty(this, "identity", { value: freshIdentity(), enumerable: true });
    this.store = store;
    this.project = project;
    this.id = store.nextId++;
    this.dependencies = new Set();
    this.subscribers = new Set();
    this.value = undefined;
    this.observed = store.value;
    this.evaluate();
  }

  evaluate() {
    const observed = this.store.value;
    const dependencies = new Set();
    const projected = this.project(tracked(observed, "", dependencies, new WeakMap()));
    // No property read shows that a projection used the whole value: a value that
    // is not an object has none, and `(model) => model` performs none.
    if (observed === null || typeof observed !== "object" || unwrap(projected) === observed) dependencies.add("");
    this.dependencies = dependencies;
    this.value = unwrap(projected);
    this.observed = observed;
  }

  // Bring this Signal up to the Store's current snapshot, re-running the
  // projection only when a changed path intersects what it last read. A
  // dormant Signal reaches here lazily, so a projection that was valid only in
  // a removed branch never runs unless someone reads it again.
  refresh(commit = null) {
    if (this.observed === this.store.value) return false;
    // A Signal that observed the commit's predecessor reuses the commit's diff.
    let changed;
    if (commit !== null && commit.before === this.observed) {
      changed = commit.changed;
    } else {
      changed = new Set();
      collectChanges(this.observed, this.store.value, "", changed, new WeakMap());
    }
    if (!intersectsAny(this.dependencies, changed)) {
      this.observed = this.store.value;
      return false;
    }
    this.evaluate();
    return true;
  }

  // Returns the previous value when the observable value changed, else the
  // unchanged marker.
  update(commit) {
    const previous = this.value;
    this.refresh(commit);
    return Object.is(previous, this.value) ? UNCHANGED : previous;
  }

  subscribe(subscriber) {
    this.refresh();
    const subscription = { subscriber };
    this.subscribers.add(subscription);
    this.store.subscribed.add(this);
    return () => {
      this.subscribers.delete(subscription);
      if (this.subscribers.size === 0) this.store.subscribed.delete(this);
    };
  }
}

const UNCHANGED = Symbol("uno.reactive.unchanged");

function assertStore(value) {
  if (!(value instanceof StoreHandle)) {
    throw new TypeError("browser reactive expected a Store created by reactive.store");
  }
  return value;
}

function assertSignal(value) {
  if (!(value instanceof SignalHandle)) {
    throw new TypeError("browser reactive expected a Signal created by reactive.select");
  }
  return value;
}

function unwrap(value) {
  return value && typeof value === "object" && value[RAW] !== undefined ? value[RAW] : value;
}

function tracked(value, path, dependencies, cache) {
  if (value === null || typeof value !== "object") return value;
  // Capabilities retain their host identity; only immutable model data is
  // projected. Proxying a Store/Signal would erase its prototype and brand.
  if (value[HOST_HANDLE] === true) return value;
  const cached = cache.get(value);
  if (cached) return cached;
  // Uno values are frozen. Proxying the value itself and returning a projected
  // child would violate ECMAScript's non-configurable-property invariants, so
  // use an empty shape-compatible shell and read from the immutable source.
  const shell = Array.isArray(value) ? [] : {};
  const proxy = new Proxy(shell, {
    get(_target, property) {
      if (property === RAW) return value;
      if (property === HOST_HANDLE) return true;
      if (isList(value) && !Array.isArray(value)) {
        if (property === Symbol.iterator) return function* () {
          let index = 0;
          for (const item of value) {
            const itemPath = pathJoin(path, String(index++));
            dependencies.add(itemPath);
            yield tracked(item, itemPath, dependencies, cache);
          }
          dependencies.add(pathJoin(path, "length"));
        };
        // A persistent suffix changes the meaning of each numeric position.
        // Observe the collection when producing a derived List rather than
        // assigning the suffix's positions to the source's positions.
        if (property === "drop" || property === "prepend" || property === "append") {
          dependencies.add(path);
          return value[property].bind(value);
        }
      }
      if (typeof property !== "string") {
        // Constructor identity is a runtime-private symbol slot, so any other
        // symbol read (isCtor/ctorName/ctorArg on this projection) depends on
        // the node's constructor identity, not on its string-keyed fields.
        dependencies.add(pathJoin(path, CTOR_PATH));
        return Reflect.get(value, property);
      }
      const childPath = path === "" ? property : path + "." + property;
      dependencies.add(childPath);
      return tracked(Reflect.get(value, property), childPath, dependencies, cache);
    },
    // Uno pattern matching obtains constructor payloads through `ctorArg`,
    // which enumerates the constructor's fields.  A proxy over an empty shell
    // must therefore expose the immutable source's keys and descriptors; if it
    // does not, a correctly tagged ADT looks nullary and matching panics.  Key
    // enumeration depends on the whole object shape, while subsequent field
    // reads record their narrower paths as usual.
    ownKeys() {
      dependencies.add(path);
      return Reflect.ownKeys(value);
    },
    getOwnPropertyDescriptor(_target, property) {
      const descriptor = Reflect.getOwnPropertyDescriptor(value, property);
      if (!descriptor) return undefined;
      return {
        configurable: true,
        enumerable: descriptor.enumerable,
        writable: false,
        value: descriptor.value,
      };
    },
    set() {
      throw new TypeError("browser reactive projections are read-only");
    },
    deleteProperty() {
      throw new TypeError("browser reactive projections are read-only");
    },
  });
  cache.set(value, proxy);
  return proxy;
}

function pathIntersects(left, right) {
  if (left === "" || right === "") return true;
  return (
    left === right ||
    left.startsWith(right + ".") ||
    right.startsWith(left + ".")
  );
}

function intersectsAny(dependencies, changed) {
  for (const dependency of dependencies) {
    for (const path of changed) {
      if (pathIntersects(dependency, path)) return true;
    }
  }
  return false;
}

function recordChange(changed, path) {
  if (changed.size >= MAX_CHANGED_PATHS) {
    changed.clear();
    changed.add("");
    return false;
  }
  changed.add(path);
  return true;
}

function collectChanges(before, after, path, changed, seen) {
  if (Object.is(before, after) || changed.has("")) return;
  if (
    before === null ||
    after === null ||
    typeof before !== "object" ||
    typeof after !== "object" ||
    isList(before) !== isList(after)
  ) {
    recordChange(changed, path);
    return;
  }

  // Ordered Dict operations carry an unforgeable direct-successor delta. It
  // lets a one-key update invalidate collection observers without walking all
  // entries. The repeat runtime consumes the same delta to update one row.
  if (dictChangeSince(after, before) !== null) {
    recordChange(changed, pathJoin(path, "entries"));
    return;
  }

  let afterSeen = seen.get(before);
  if (afterSeen && afterSeen.has(after)) return;
  if (!afterSeen) {
    afterSeen = new WeakSet();
    seen.set(before, afterSeen);
  }
  afterSeen.add(after);

  if (isList(before)) {
    if (before.length !== after.length && !recordChange(changed, pathJoin(path, "length"))) return;
    const count = Math.max(before.length, after.length);
    const beforeItems = before[Symbol.iterator]();
    const afterItems = after[Symbol.iterator]();
    for (let index = 0; index < count; index++) {
      collectChanges(beforeItems.next().value, afterItems.next().value, pathJoin(path, String(index)), changed, seen);
      if (changed.has("")) return;
    }
    return;
  }

  if (constructorChanged(before, after) && !recordChange(changed, pathJoin(path, CTOR_PATH))) return;
  const keys = new Set([...Object.keys(before), ...Object.keys(after)]);
  for (const key of keys) {
    if (!Object.prototype.hasOwnProperty.call(before, key) || !Object.prototype.hasOwnProperty.call(after, key)) {
      if (!recordChange(changed, pathJoin(path, key))) return;
      continue;
    }
    collectChanges(before[key], after[key], pathJoin(path, key), changed, seen);
    if (changed.has("")) return;
  }
}

function constructorChanged(before, after) {
  const constructor = isConstructor(before);
  return constructor !== isConstructor(after) || (constructor && ctorName(before) !== ctorName(after));
}

function pathJoin(parent, child) {
  return parent === "" ? child : parent + "." + child;
}

export function createStore(initial) {
  return new StoreHandle(initial);
}

export function snapshotStore(of) {
  return assertStore(of).value;
}

export function selectStore(from, project) {
  if (typeof project !== "function") throw new TypeError("reactive.select project must be a function");
  return new SignalHandle(assertStore(from), project);
}

export function currentSignal(of) {
  const handle = assertSignal(of);
  handle.refresh();
  return handle.value;
}

export function subscribeSignal(signal, subscriber) {
  return assertSignal(signal).subscribe(subscriber);
}

export function replaceStore(store, value) {
  const handle = assertStore(store);
  const changed = new Set();
  collectChanges(handle.value, value, "", changed, new WeakMap());
  if (changed.size === 0) return false;
  const commit = { before: handle.value, changed };
  handle.value = value;
  // Subscribed Signals are notified in creation order, the order the Store has
  // always used. That is a deterministic order between Signals, not an
  // ownership graph: it does not say which Signal's subscriber removes which
  // other Signal's subscription, so a projection that stays subscribed must be
  // valid for every committed snapshot.
  for (const signal of [...handle.subscribed].sort((left, right) => left.id - right.id)) {
    if (!signal.subscribers.size) continue;
    const previous = signal.update(commit);
    if (previous === UNCHANGED) continue;
    for (const { subscriber } of [...signal.subscribers]) subscriber(signal.value, previous);
  }
  return true;
}

export function transitionStore(store, message, update) {
  const handle = assertStore(store);
  if (typeof update !== "function") throw new TypeError("reactive.transition update must be a function");
  return replaceStore(handle, update(handle.value, message));
}
