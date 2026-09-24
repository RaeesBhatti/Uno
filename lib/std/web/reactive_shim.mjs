// Transactional path-tracked state for web:reactive.
// Mutable bookkeeping is deliberately confined to this host boundary.

import { changeSince as dictChangeSince } from "../../runtime/std/uno/dict.web.mjs";

const MAX_CHANGED_PATHS = 4096;
const RAW = Symbol("uno.reactive.raw");
const HOST_HANDLE = Symbol.for("uno.host.handle");

class StoreHandle {
  constructor(value) {
    this.value = value;
    this.signals = new Set();
  }
}

class SignalHandle {
  constructor(store, project) {
    this.store = store;
    this.project = project;
    this.dependencies = new Set();
    this.subscribers = new Set();
    this.value = undefined;
    this.dirty = false;
    this.disposed = false;
    this.evaluate();
    store.signals.add(this);
  }

  evaluate() {
    if (this.disposed) throw new TypeError("web:reactive cannot evaluate a disposed Signal");
    const dependencies = new Set();
    const projected = this.project(tracked(this.store.value, "", dependencies, new WeakMap()));
    this.dependencies = dependencies;
    this.value = unwrap(projected);
    this.dirty = false;
  }

  invalidate(changed) {
    if (this.disposed || !intersectsAny(this.dependencies, changed)) return;
    // A detached branch has no observable sink. Keep it lazy so a structural
    // parent can remove it transactionally without evaluating projections that
    // are no longer valid for the new branch. If it is read or attached again,
    // currentSignal/subscribeSignal refresh it against the latest store value.
    if (this.subscribers.size === 0) {
      this.dirty = true;
      return;
    }
    const previous = this.value;
    this.evaluate();
    if (Object.is(previous, this.value)) return;
    for (const subscriber of [...this.subscribers]) subscriber(this.value, previous);
  }

  dispose() {
    if (this.disposed) return;
    this.disposed = true;
    this.subscribers.clear();
    this.dependencies.clear();
    this.store.signals.delete(this);
  }
}

function assertStore(value) {
  if (!(value instanceof StoreHandle)) {
    throw new TypeError("web:reactive expected a Store created by reactive.store");
  }
  return value;
}

function assertSignal(value) {
  if (!(value instanceof SignalHandle)) {
    throw new TypeError("web:reactive expected a Signal created by reactive.select");
  }
  return value;
}

function unwrap(value) {
  return value && typeof value === "object" && value[RAW] !== undefined ? value[RAW] : value;
}

function tracked(value, path, dependencies, cache) {
  if (value === null || typeof value !== "object") return value;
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
      if (typeof property !== "string") return Reflect.get(value, property);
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
      throw new TypeError("web:reactive projections are read-only");
    },
    deleteProperty() {
      throw new TypeError("web:reactive projections are read-only");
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
    Array.isArray(before) !== Array.isArray(after)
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

  if (Array.isArray(before)) {
    if (before.length !== after.length && !recordChange(changed, pathJoin(path, "length"))) return;
    const count = Math.max(before.length, after.length);
    for (let index = 0; index < count; index++) {
      collectChanges(before[index], after[index], pathJoin(path, String(index)), changed, seen);
      if (changed.has("")) return;
    }
    return;
  }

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
  if (handle.disposed) throw new TypeError("web:reactive cannot read a disposed Signal");
  if (handle.dirty) handle.evaluate();
  return handle.value;
}

export function subscribeSignal(signal, subscriber) {
  const handle = assertSignal(signal);
  if (handle.disposed) throw new TypeError("web:reactive cannot subscribe to a disposed Signal");
  if (handle.dirty) handle.evaluate();
  handle.subscribers.add(subscriber);
  return () => handle.subscribers.delete(subscriber);
}

export function disposeSignal(signal) {
  assertSignal(signal).dispose();
}

export function replaceStore(store, value) {
  const handle = assertStore(store);
  const changed = new Set();
  collectChanges(handle.value, value, "", changed, new WeakMap());
  if (changed.size === 0) return false;
  handle.value = value;
  for (const signal of [...handle.signals]) signal.invalidate(changed);
  return true;
}

export function transitionStore(store, message, update) {
  const handle = assertStore(store);
  if (typeof update !== "function") throw new TypeError("reactive.transition update must be a function");
  return replaceStore(handle, update(handle.value, message));
}
