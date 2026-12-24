// Shared Uno runtime helpers (§14 / M6). Readable ESM; no minification.

/** Stop on a broken runtime invariant. Uno code has no way to call this. */
export function runtimeTrap(message) {
  const err = new Error(message);
  err.name = "UnoPanic";
  throw err;
}

export function inspect(value) {
  return inspectInner(value, new Set());
}

function inspectInner(value, seen) {
  if (value === undefined) return "undefined";
  if (value === null) return "null";
  if (typeof value === "boolean") return value ? "true" : "false";
  if (typeof value === "number") {
    if (Number.isNaN(value)) return "NaN";
    if (value === Infinity) return "Infinity";
    if (value === -Infinity) return "-Infinity";
    return String(value);
  }
  if (typeof value === "string") return JSON.stringify(value);
  if (typeof value === "function") return "<function>";
  if (typeof value !== "object") return String(value);
  if (seen.has(value)) return "<cycle>";
  seen.add(value);
  if (isList(value)) {
    const parts = value.map((v) => inspectInner(v, seen));
    seen.delete(value);
    return "[" + parts.join(", ") + "]";
  }
  if (isConstructor(value)) {
    const tagLabel = ctorName(value);
    const keys = Object.keys(value);
    if (keys.length === 0) {
      seen.delete(value);
      return tagLabel;
    }
    if (keys.length === 1 && keys[0] === "value") {
      const inner = inspectInner(value.value, seen);
      seen.delete(value);
      return `${tagLabel}(${inner})`;
    }
    const fields = keys
      .map((k) => `${k}: ${inspectInner(value[k], seen)}`)
      .join(", ");
    seen.delete(value);
    return `${tagLabel}(${fields})`;
  }
  const keys = Object.keys(value);
  const fields = keys
    .map((k) => `${k}: ${inspectInner(value[k], seen)}`)
    .join(", ");
  seen.delete(value);
  return `{ ${fields} }`;
}

function keysOnly(obj, expected) {
  const keys = Object.keys(obj);
  return keys.length === expected.length && expected.every((k) => keys.includes(k));
}

const UNO_HOST_HANDLE = Symbol.for("uno.host.handle");

// Canonical web List: a persistent real-time queue. The lazy front stream and
// rotation schedule share memoized tails; the rear is a strict reverse stream.
// Each prepend, append, head and tail does constant work, including across
// branches. No queue owns a predecessor queue or copies its elements.
//
// Host arrays normalize once (and are frozen at that boundary). A literal gets
// one owned array chunk whose suffixes share storage. Numeric JS reads remain
// available for extern code, but are linear: collection readers must iterate.
// The Proxy targets a frozen non-Array shell and never invents own properties,
// so freezing/enumerating it obeys ECMAScript invariants.
const LIST_TAG = Symbol.for("uno.List");
const LIST_STATE = Symbol.for("uno.List.state");
const arrayLists = new WeakMap();
const frozenValues = new WeakSet();

function stream({ item, next }) {
  let forced = false;
  let tail;
  return Object.freeze({
    item,
    next() {
      if (!forced) {
        tail = next();
        // Once forced, only the suffix is owned; release the rotation thunk's
        // front/rear captures instead of retaining consumed elements.
        next = null;
        forced = true;
      }
      return tail;
    },
  });
}

function arrayStream({ items, offset }) {
  return offset === items.length ? null : stream({ item: items[offset], next: () => arrayStream({ items, offset: offset + 1 }) });
}

function rotate({ front, rear, acc }) {
  if (front === null) return stream({ item: rear.item, next: () => acc });
  return stream({ item: front.item, next: () => rotate({
    front: front.next(), rear: rear.next, acc: stream({ item: rear.item, next: () => acc }),
  }) });
}

function scheduledQueue({ front, rear, schedule, frontLength, rearLength }) {
  // Before an operation, the queue's schedule has frontLength - rearLength
  // pending cells. Each append or tail consumes one credit; with none left,
  // the operation starts a rotation with exactly one more rear cell than
  // front cells. Subsequent operations force one rotation cell each, so even
  // persistent branches never pay for a full reversal.
  if (schedule !== null) {
    return makeList({ front, rear, schedule: schedule.next(), frontLength, rearLength });
  }
  const rotated = rotate({ front, rear, acc: null });
  return makeList({ front: rotated, rear: null, schedule: rotated, frontLength: frontLength + rearLength, rearLength: 0 });
}

class UnoList {
  constructor(state) {
    Object.defineProperty(this, LIST_STATE, { value: state });
    Object.defineProperty(this, LIST_TAG, { value: true });
    Object.freeze(this);
  }

  get length() {
    const state = this[LIST_STATE];
    return state.frontLength + state.rearLength;
  }

  *[Symbol.iterator]() {
    const state = this[LIST_STATE];
    for (let node = state.front; node !== null; node = node.next()) yield node.item;
    if (state.rear !== null) {
      const rear = [];
      for (let node = state.rear; node !== null; node = node.next) rear.push(node.item);
      for (let i = rear.length - 1; i >= 0; i--) yield rear[i];
    }
  }

  at(index) {
    if (index < 0) index += this.length;
    if (!Number.isSafeInteger(index) || index < 0 || index >= this.length) return undefined;
    let offset = 0;
    for (const item of this) {
      if (offset++ === index) return item;
    }
  }

  prepend(item) {
    freeze(item);
    const { front, rear, schedule, frontLength, rearLength } = this[LIST_STATE];
    return makeList({
      front: stream({ item, next: () => front }), rear,
      schedule: stream({ item, next: () => schedule }), frontLength: frontLength + 1, rearLength,
    });
  }

  append(item) {
    freeze(item);
    const state = this[LIST_STATE];
    return scheduledQueue({
      front: state.front, rear: Object.freeze({ item, next: state.rear }), schedule: state.schedule,
      frontLength: state.frontLength, rearLength: state.rearLength + 1,
    });
  }

  drop(count) {
    if (!Number.isSafeInteger(count) || count < 0) throw new TypeError("List drop count must be a nonnegative Int");
    let result = this;
    for (let i = 0; i < count && result.length !== 0; i++) {
      const state = result[LIST_STATE];
      result = scheduledQueue({
        front: state.front.next(), rear: state.rear, schedule: state.schedule,
        frontLength: state.frontLength - 1, rearLength: state.rearLength,
      });
    }
    return result;
  }

  // JS-facing adapters return ordinary arrays. Uno producers call list() once
  // on the completed output; no adapter mutates the persistent value.
  map(transform) { return Array.from(this, transform); }
  filter(where) { return Array.from(this).filter(where); }
  slice(from = 0, to = this.length) { return Array.from(this).slice(from, to); }
  some(where) {
    let index = 0;
    for (const item of this) if (where(item, index++, this)) return true;
    return false;
  }
  forEach(withFn) {
    let index = 0;
    for (const item of this) withFn(item, index++, this);
  }
  join(separator) { return Array.from(this).join(separator); }
  concat(...items) { return Array.from(this).concat(...items.map((item) => isList(item) ? Array.from(item) : item)); }
  toJSON() { return Array.from(this); }
}
Object.freeze(UnoList.prototype);

function makeList({ front, rear, schedule, frontLength, rearLength }) {
  const state = Object.freeze({ front, rear, schedule, frontLength, rearLength });
  return new Proxy(new UnoList(state), {
    get(target, property, receiver) {
      if (typeof property === "string" && /^(0|[1-9][0-9]*)$/.test(property)) {
        return target.at(Number(property));
      }
      return Reflect.get(target, property, receiver);
    },
  });
}

export function isList(value) {
  return Array.isArray(value) || (value !== null && typeof value === "object" && value[LIST_TAG] === true);
}

export function listAt(value, index) {
  return Array.isArray(value) ? value[index] : list(value).at(index);
}

export function listDrop(value, count) {
  return list(value).drop(count);
}

export function freeze(value) {
  if (value === null || typeof value !== "object") return value;
  // Proxies and other host capabilities expose behavior rather than immutable
  // Uno data. Freezing a Proxy shell after its ownKeys trap exposes source keys
  // violates ECMAScript invariants and destroys the capability's lifecycle.
  if (value[UNO_HOST_HANDLE] === true) return value;
  if (value[LIST_TAG] === true || frozenValues.has(value)) return value;
  // Web host handles and typed-array views must stay mutable.
  if (ArrayBuffer.isView(value)) {
    return value;
  }
  // Object.isFrozen only proves a shallow freeze. Remember values traversed
  // here so externally shallow-frozen records cannot smuggle mutable children
  // into a canonical List, while shared immutable children are visited once.
  frozenValues.add(value);
  try {
    if (Array.isArray(value)) {
      for (let i = 0; i < value.length; i++) freeze(value[i]);
    } else {
      for (const k of Object.keys(value)) freeze(value[k]);
    }
    return Object.freeze(value);
  } catch (error) {
    frozenValues.delete(value);
    throw error;
  }
}

export function eq(a, b) {
  return eqInner(a, b, new Map());
}

// Nominal marker keeps dictionaries distinct from lists while remaining
// non-serializing and stable across copied runtime modules.
export const DICT_TAG = Symbol.for("uno.Dict");

function eqInner(a, b, seen) {
  // IEEE equality: `-0.0 == 0.0`, which `Object.is` denies.
  if (typeof a === "number" && typeof b === "number") return a === b;
  if (Object.is(a, b)) return true;
  if (a === undefined || b === undefined) return a === b;
  if (a === null || b === null) return a === b;
  if (typeof a !== typeof b) return false;
  if (typeof a !== "object") return false;
  // Cycle guard: pair identity
  let map = seen.get(a);
  if (map && map.has(b)) return map.get(b);
  if (!map) {
    map = new Map();
    seen.set(a, map);
  }
  map.set(b, true);
  if (isList(a)) {
    if (!isList(b) || a.length !== b.length) {
      map.set(b, false);
      return false;
    }
    const right = b[Symbol.iterator]();
    for (const item of a) {
      if (!eqInner(item, right.next().value, seen)) {
        map.set(b, false);
        return false;
      }
    }
    map.set(b, true);
    return true;
  }
  if (isList(b)) {
    map.set(b, false);
    return false;
  }
  // Bytes is its own kind: byte content against Bytes only, never a record
  // or List that merely exposes the same index keys.
  if (a instanceof Uint8Array || b instanceof Uint8Array) {
    const equal = a instanceof Uint8Array && b instanceof Uint8Array && a.length === b.length
      && a.every((byte, index) => byte === b[index]);
    map.set(b, equal);
    return equal;
  }
  if (constructorIdentity(a) !== constructorIdentity(b)) {
    map.set(b, false);
    return false;
  }
  const ak = Object.keys(a).sort();
  const bk = Object.keys(b).sort();
  if (ak.length !== bk.length) {
    map.set(b, false);
    return false;
  }
  for (let i = 0; i < ak.length; i++) {
    if (ak[i] !== bk[i]) {
      map.set(b, false);
      return false;
    }
    if (!eqInner(a[ak[i]], b[bk[i]], seen)) {
      map.set(b, false);
      return false;
    }
  }
  map.set(b, true);
  return true;
}

// ── ADT constructor identity ────────────────────────────────────────────
//
// A constructor value carries its identity under one symbol-keyed slot that
// can never collide with a user field name; every string-keyed own property is
// payload. Each constructor name maps to one `Symbol.for("uno.ctor." + name)`
// so shims, codegen, and emitted modules share identity without string
// compares. Name-keyed (same ctor name ⇒ same identity), including across
// modules. Only the constructors below create the slot; readers use `isCtor`,
// `ctorName`, `ctorHasArity` and `ctorArg`.

const CTOR_PREFIX = "uno.ctor.";
// Private host primitive: readers use the behavior helpers below, never the slot.
const CTOR_IDENTITY = Symbol.for("uno.ctor.identity");
const nullaryCache = new Map();

function ctorTag(name) {
  return Symbol.for(CTOR_PREFIX + String(name));
}

/** Identity symbol of a constructor value, or null for any other value. */
function constructorIdentity(value) {
  if (value === null || typeof value !== "object" || !Object.hasOwn(value, CTOR_IDENTITY)) {
    return null;
  }
  const identity = value[CTOR_IDENTITY];
  const key = typeof identity === "symbol" ? Symbol.keyFor(identity) : undefined;
  if (typeof key !== "string" || !key.startsWith(CTOR_PREFIX)) {
    runtimeTrap("malformed constructor identity");
  }
  return identity;
}

function requireConstructorIdentity(value) {
  const identity = constructorIdentity(value);
  if (identity === null) runtimeTrap("constructor view on non-constructor");
  return identity;
}

/** True for any constructor value, whatever its name. */
export function isConstructor(value) {
  return constructorIdentity(value) !== null;
}

/** True when `value` is a constructor value named `name`; false for anything else. */
export function isCtor(value, name) {
  return constructorIdentity(value) === ctorTag(name);
}

/** Readable constructor name of a constructor value; traps on non-constructors. */
export function ctorName(value) {
  return requireConstructorIdentity(value).description.slice(CTOR_PREFIX.length);
}

/**
 * Nullary ADT value, interned per name.
 * @param {string} name
 */
export function nullaryCtor(name) {
  const key = String(name);
  let v = nullaryCache.get(key);
  if (!v) {
    v = Object.freeze({ [CTOR_IDENTITY]: ctorTag(key) });
    nullaryCache.set(key, v);
  }
  return v;
}

/**
 * Unary payload constructor with one `value` field.
 * @param {string} name
 * @param {unknown} value
 */
export function payloadCtor(name, value) {
  return Object.freeze({ value, [CTOR_IDENTITY]: ctorTag(name) });
}

/**
 * Multi-ctor shape value carrying `fields` (any field name is legal, including `tag`).
 * @param {string} name
 * @param {Record<string, unknown>} fields
 */
export function shapeCtor(name, fields) {
  return freeze({ ...fields, [CTOR_IDENTITY]: ctorTag(name) });
}

/** Check the declared constructor layout before projecting any matched fields. */
export function ctorHasArity(value, arity) {
  if (!Number.isSafeInteger(arity) || arity < 0) {
    runtimeTrap("constructor arity must be a nonnegative safe integer");
  }
  requireConstructorIdentity(value);
  return Object.keys(value).length === arity;
}

/** Positional pattern view over the same payload/shape constructor layout. */
export function ctorArg(value, index) {
  requireConstructorIdentity(value);
  const keys = Object.keys(value);
  if (!Number.isSafeInteger(index) || index < 0 || index >= keys.length) {
    runtimeTrap("constructor argument index out of range");
  }
  return value[keys[index]];
}

// Prelude ADT constructors (§14). The outer object is frozen; host values are
// governed by the boundary that created the payload.
export function Some(value) {
  return payloadCtor("Some", value);
}

export const None = nullaryCtor("None");

export function Ok(value) {
  return payloadCtor("Ok", value);
}

export function Err(value) {
  return payloadCtor("Err", value);
}

const SOME = ctorTag("Some");
const NONE = ctorTag("None");
const OK = ctorTag("Ok");
const ERR = ctorTag("Err");

export function isSome(v) {
  return constructorIdentity(v) === SOME;
}
export function isNone(v) {
  return constructorIdentity(v) === NONE;
}
export function isOk(v) {
  return constructorIdentity(v) === OK;
}
export function isErr(v) {
  return constructorIdentity(v) === ERR;
}

/** R-TOBOOL for ambient Bool and Option. */
export function toBool(value) {
  if (typeof value === "boolean") return value;
  if (isSome(value)) return true;
  if (isNone(value)) return false;
  runtimeTrap("no toBool implementation for value");
}

/** Ternary selection with Option truthy refinement (`opt ? opt : fallback`). */
export function truthySelect(condition, whenTrue, whenFalse) {
  if (!toBool(condition)) return whenFalse();
  const result = whenTrue();
  return isSome(condition) && result === condition ? condition.value : result;
}

function flattenOption(value) {
  return isSome(value) || isNone(value) ? value : Some(value);
}

/** `option?.field`: run only under Some and flatten an Option-valued field. */
export function optionalField(option, name) {
  if (isNone(option)) return None;
  if (!isSome(option)) runtimeTrap("?. requires an Option value");
  const value = option.value;
  if (value === null || typeof value !== "object") {
    runtimeTrap("optional field access requires a record payload");
  }
  if (!Object.prototype.hasOwnProperty.call(value, name)) {
    runtimeTrap(`record has no field ${JSON.stringify(name)}`);
  }
  return flattenOption(value[name]);
}

/** `option ?? fallback`: unwrap Some; evaluate fallback only for None. */
export function coalesce(option, fallback) {
  if (isSome(option)) return option.value;
  if (isNone(option)) return fallback();
  runtimeTrap("?? requires an Option value");
}

export async function coalesceAsync(option, fallback) {
  if (isSome(option)) return option.value;
  if (isNone(option)) return await fallback();
  runtimeTrap("?? requires an Option value");
}

/** `option |?> stage`: call stage only under Some and flatten its result. */
export function optionalPipe(option, stage) {
  if (isNone(option)) return None;
  if (!isSome(option)) runtimeTrap("|?> requires an Option value");
  return flattenOption(stage(option.value));
}

export async function optionalPipeAsync(option, stage) {
  if (isNone(option)) return None;
  if (!isSome(option)) runtimeTrap("|?> requires an Option value");
  return flattenOption(await stage(option.value));
}

/** Safe Uno indexing. Missing keys/indices are represented by Option. */
export function index(value, key) {
  if (value !== null && typeof value === "object" && value[DICT_TAG] === true) {
    for (let i = 0; i < value.entries.length; i++) {
      const pair = value.entries[i];
      if (eq(pair[0], key)) return Some(pair[1]);
    }
    return None;
  }
  if (isList(value)) {
    if (!Number.isSafeInteger(key)) runtimeTrap("list index must be an Int");
    return key >= 0 && key < value.length ? Some(listAt(value, key)) : None;
  }
  if (typeof value === "string") {
    if (!Number.isSafeInteger(key)) runtimeTrap("string index must be an Int");
    const chars = Array.from(value);
    return key >= 0 && key < chars.length ? Some(chars[key]) : None;
  }
  if (value !== null && typeof value === "object") {
    const property = String(key);
    return Object.prototype.hasOwnProperty.call(value, property)
      ? Some(value[property])
      : None;
  }
  runtimeTrap("indexing requires a list, string, or record");
}

/**
 * Deterministic identity token for a legal structural key, for host-side
 * keyed bookkeeping only (e.g. `ui.each` row ownership). Two values get the
 * same key exactly when `eq` holds, independent of property insertion order.
 * The format is not a wire protocol and has no inverse: constructors are never
 * revived from it, and persisted state goes through explicit Codecs.
 * Legal: String, Bool, finite numbers, null, canonical Lists, Bytes, records
 * and constructor values over legal fields. Everything else (undefined,
 * non-finite numbers, symbols, functions, Dicts, other host objects, cycles)
 * throws a TypeError rather than producing a lossy key.
 * @param {unknown} value
 * @returns {string}
 */
export function structuralKey(value) {
  return structuralKeyInner(value, new Set());
}

function structuralKeyInner(value, active) {
  switch (typeof value) {
    case "string": return "s" + JSON.stringify(value);
    case "boolean": return value ? "T" : "F";
    case "number":
      if (!Number.isFinite(value)) throw new TypeError("structuralKey: non-finite number");
      // `eq` treats -0 and 0 as equal, and both print as "0".
      return "n" + String(value);
    case "object": break;
    default: throw new TypeError("structuralKey: unsupported " + typeof value + " value");
  }
  if (value === null) return "z";
  if (active.has(value)) throw new TypeError("structuralKey: cyclic value");
  if (value instanceof Uint8Array) return "x" + Array.from(value, (b) => b.toString(16).padStart(2, "0")).join("");
  if (ArrayBuffer.isView(value) || value[DICT_TAG] === true || value[UNO_HOST_HANDLE] === true) {
    throw new TypeError("structuralKey: unsupported host value");
  }
  active.add(value);
  try {
    if (isList(value)) {
      return "[" + Array.from(value, (item) => structuralKeyInner(item, active)).join(",") + "]";
    }
    const fields = Object.keys(value).sort()
      .map((name) => JSON.stringify(name) + ":" + structuralKeyInner(value[name], active)).join(",");
    return (isConstructor(value) ? "C" + JSON.stringify(ctorName(value)) : "R") + "{" + fields + "}";
  } finally {
    active.delete(value);
  }
}

export function record(fields) {
  return freeze(fields);
}

export function list(items) {
  if (items !== null && typeof items === "object" && items[LIST_TAG] === true) return items;
  if (!Array.isArray(items)) throw new TypeError("List requires an array or a canonical List");
  const existing = arrayLists.get(items);
  if (existing !== undefined) return existing;
  const owned = items.slice();
  freeze(owned);
  freeze(items);
  const front = arrayStream({ items: owned, offset: 0 });
  const result = makeList({ front, rear: null, schedule: front, frontLength: owned.length, rearLength: 0 });
  arrayLists.set(items, result);
  return result;
}

// Checked numeric arithmetic → Result (R-ARITH-RESULT). Overflow and
// division-by-zero are Err values, not traps. Domain is the Ok payload type.
const MIN = Number.MIN_SAFE_INTEGER;
const MAX = Number.MAX_SAFE_INTEGER;

export const Overflow = nullaryCtor("Overflow");
export const DivisionByZero = nullaryCtor("DivisionByZero");

function domainBounds(domain) {
  switch (domain) {
    case "U8":
      return { min: 0, max: 255, int: true };
    case "U16":
      return { min: 0, max: 65535, int: true };
    case "U32":
      return { min: 0, max: 4294967295, int: true };
    case "I32":
      return { min: -2147483648, max: 2147483647, int: true };
    case "UInt":
      return { min: 0, max: MAX, int: true };
    case "Int":
      return { min: MIN, max: MAX, int: true };
    case "Float":
      return { min: null, max: null, int: false };
    default:
      return { min: MIN, max: MAX, int: true };
  }
}

function inDomain(n, bounds) {
  if (typeof n !== "number" || !Number.isFinite(n)) return false;
  if (bounds.int && !Number.isInteger(n)) return false;
  if (bounds.min !== null && n < bounds.min) return false;
  if (bounds.max !== null && n > bounds.max) return false;
  return true;
}

function okNum(n, bounds) {
  if (!inDomain(n, bounds)) return Err(Overflow);
  // Integer domains have a single zero; do not leak JavaScript's `-0` from
  // multiplication, division, remainder, or negation.
  return Ok(bounds.int && n === 0 ? 0 : n);
}

/** Truncate toward zero (JS |0 fails for large ints). */
function truncTowardZero(r) {
  return r < 0 ? Math.ceil(r) : Math.floor(r);
}

function isFiniteNumber(n) {
  return typeof n === "number" && Number.isFinite(n);
}

function isFiniteInt(n) {
  return isFiniteNumber(n) && Number.isInteger(n);
}

export function numAdd(a, b, domain) {
  // §4.3: String + String is concatenation (typechecked before emit).
  if (typeof a === "string" && isSome(b) && typeof b.value === "string") {
    return a + b.value;
  }
  if (isSome(a) && typeof a.value === "string" && typeof b === "string") {
    return a.value + b;
  }
  if (typeof a === "string" && typeof b === "string") return a + b;
  const bounds = domainBounds(domain ?? "Int");
  if (bounds.int) {
    // Operands may be a smaller width than the Ok domain (lub).
    if (!isFiniteInt(a) || !isFiniteInt(b)) return Err(Overflow);
    return okNum(a + b, bounds);
  }
  if (!isFiniteNumber(a) || !isFiniteNumber(b)) return Err(Overflow);
  const r = a + b;
  if (!Number.isFinite(r)) return Err(Overflow);
  return Ok(r);
}

export function numSub(a, b, domain) {
  const bounds = domainBounds(domain ?? "Int");
  if (bounds.int) {
    if (!isFiniteInt(a) || !isFiniteInt(b)) return Err(Overflow);
    return okNum(a - b, bounds);
  }
  if (!isFiniteNumber(a) || !isFiniteNumber(b)) return Err(Overflow);
  const r = a - b;
  if (!Number.isFinite(r)) return Err(Overflow);
  return Ok(r);
}

export function numMul(a, b, domain) {
  const bounds = domainBounds(domain ?? "Int");
  if (bounds.int) {
    if (!isFiniteInt(a) || !isFiniteInt(b)) return Err(Overflow);
    return okNum(a * b, bounds);
  }
  if (!isFiniteNumber(a) || !isFiniteNumber(b)) return Err(Overflow);
  const r = a * b;
  if (!Number.isFinite(r)) return Err(Overflow);
  return Ok(r);
}

export function numDiv(a, b, domain) {
  const bounds = domainBounds(domain ?? "Int");
  if (b === 0 || b === 0.0) return Err(DivisionByZero);
  if (bounds.int) {
    if (!isFiniteInt(a) || !isFiniteInt(b)) return Err(Overflow);
    return okNum(truncTowardZero(a / b), bounds);
  }
  if (!isFiniteNumber(a) || !isFiniteNumber(b)) return Err(Overflow);
  const r = a / b;
  if (!Number.isFinite(r)) return Err(Overflow);
  return Ok(r);
}

export function numRem(a, b, domain) {
  const bounds = domainBounds(domain ?? "Int");
  if (b === 0 || b === 0.0) return Err(DivisionByZero);
  if (bounds.int) {
    if (!isFiniteInt(a) || !isFiniteInt(b)) return Err(Overflow);
    return okNum(a % b, bounds);
  }
  if (!isFiniteNumber(a) || !isFiniteNumber(b)) return Err(Overflow);
  const r = a % b;
  if (!Number.isFinite(r)) return Err(Overflow);
  return Ok(r);
}

export function numNeg(a, domain) {
  const bounds = domainBounds(domain ?? "Int");
  if (bounds.int) {
    if (!isFiniteInt(a)) return Err(Overflow);
    return okNum(-a, bounds);
  }
  if (!isFiniteNumber(a)) return Err(Overflow);
  const r = -a;
  if (!Number.isFinite(r)) return Err(Overflow);
  return Ok(r);
}

// Propagation for `?`: throw a tagged object caught at function boundary.
export function prop(result) {
  if (isErr(result)) {
    throw { __uno_prop: result };
  }
  if (!isOk(result)) {
    runtimeTrap("? on non-Result");
  }
  return result.value;
}

// Default template tag: parts List<String>, holes already String via
// R-TEMPLATE-TOSTRING (`toString` of each hole's home module).
export function string(parts, holes) {
  let out = "";
  const partIterator = parts[Symbol.iterator]();
  for (const h of holes) {
    out += partIterator.next().value;
    if (typeof h !== "string") {
      runtimeTrap("template hole is not a String (missing toString at codegen?)");
    }
    out += h;
  }
  out += partIterator.next().value ?? "";
  return out;
}
