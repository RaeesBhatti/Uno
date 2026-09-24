// Shared Uno runtime helpers (§14 / M6). Readable ESM; no minification.

export function panic(message) {
  const text =
    message === undefined || message === null ? "panic" : String(message);
  const err = new Error(text);
  err.name = "UnoPanic";
  throw err;
}

export function inspect(value) {
  return inspectInner(value, new Set());
}

const functionLabels = new WeakMap();

export function setLabels(fn, labels) {
  if (typeof fn !== "function" || !Array.isArray(labels)) {
    throw new TypeError("setLabels expects a function and label array");
  }
  functionLabels.set(fn, Object.freeze(labels.slice()));
  return fn;
}

export function reorderArgs(fn, labels, args) {
  let protocol = functionLabels.get(fn);
  if (!protocol && typeof fn === "function") {
    const source = Function.prototype.toString.call(fn);
    const match = source.match(/^[^(]*\(([^)]*)\)/);
    if (match) {
      protocol = match[1]
        .split(",")
        .map((part) => part.trim().replace(/^\.\.\./, "").split("=")[0].trim())
        .filter((part) => part.length > 0);
      functionLabels.set(fn, Object.freeze(protocol));
    }
  }
  if (!protocol) return args;
  const used = new Set();
  const ordered = [];
  for (const expected of protocol) {
    let found = -1;
    for (let i = 0; i < labels.length; i++) {
      if (!used.has(i) && labels[i] === expected) {
        found = i;
        break;
      }
    }
    if (found < 0) {
      for (let i = 0; i < labels.length; i++) {
        // Bare variables carry their identifier as a potential label pun.
        // When it is not part of this function's protocol, it is positional.
        if (!used.has(i) && (labels[i] === "" || !protocol.includes(labels[i]))) {
          found = i;
          break;
        }
      }
    }
    if (found < 0) return args;
    used.add(found);
    ordered.push(args[found]);
  }
  return used.size === args.length ? ordered : args;
}

export function namedCall(fn, labels, args) {
  return fn(...reorderArgs(fn, labels, args));
}

export function namedMethod(receiver, name, labels, args) {
  let fn = receiver[name];
  if (typeof fn !== "function") {
    // Source-backed overloads use a signature-qualified export so several
    // functions named `add`, for example, can coexist. Optimized web runtime
    // modules implement the same checked protocol once under its public name.
    // Lowering has already selected the exact signature, so erasing only that
    // compiler suffix at this host boundary is unambiguous.
    const match = /^__uno_(?:operator|protocol)_([^_]+)_/.exec(name);
    if (match !== null) fn = receiver[match[1]];
  }
  if (typeof fn !== "function") {
    throw new TypeError(`Uno module method ${name} is not implemented`);
  }
  return fn.apply(receiver, reorderArgs(fn, labels, args));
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
  if (Array.isArray(value)) {
    const parts = value.map((v) => inspectInner(v, seen));
    seen.delete(value);
    return "[" + parts.join(", ") + "]";
  }
  if (
    Object.prototype.hasOwnProperty.call(value, "tag") &&
    typeof value.tag === "symbol"
  ) {
    const tagLabel = ctorName(value.tag);
    const keys = Object.keys(value).filter((k) => k !== "tag");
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

export function freeze(value) {
  if (value === null || typeof value !== "object") return value;
  // Proxies and other host capabilities expose behavior rather than immutable
  // Uno data. Freezing a Proxy shell after its ownKeys trap exposes source keys
  // violates ECMAScript invariants and destroys the capability's lifecycle.
  if (value[UNO_HOST_HANDLE] === true) return value;
  if (Object.isFrozen(value)) return value;
  // Web host handles and typed-array views must stay mutable.
  if (ArrayBuffer.isView(value)) {
    return value;
  }
  if (Array.isArray(value)) {
    for (let i = 0; i < value.length; i++) {
      freeze(value[i]);
    }
    return Object.freeze(value);
  }
  for (const k of Object.keys(value)) {
    freeze(value[k]);
  }
  return Object.freeze(value);
}

export function eq(a, b) {
  return eqInner(a, b, new Map());
}

// Nominal marker keeps dictionaries distinct from lists while remaining
// non-serializing and stable across copied runtime modules.
export const DICT_TAG = Symbol.for("uno.Dict");

function eqInner(a, b, seen) {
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
  if (Array.isArray(a)) {
    if (!Array.isArray(b) || a.length !== b.length) {
      map.set(b, false);
      return false;
    }
    for (let i = 0; i < a.length; i++) {
      if (!eqInner(a[i], b[i], seen)) {
        map.set(b, false);
        return false;
      }
    }
    map.set(b, true);
    return true;
  }
  if (Array.isArray(b)) {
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

// ── ADT constructor identity (unique Symbols; never string tags) ────────
//
// Each constructor name maps to one `Symbol.for("uno.ctor." + name)` so
// shims, codegen, and emitted modules share identity without string compares.
// Name-keyed (same ctor name ⇒ same Symbol), including across modules.

const CTOR_PREFIX = "uno.ctor.";
const nullaryCache = new Map();

/** @param {string} name constructor name (e.g. `"Some"`, `"NotFound"`) */
export function ctorTag(name) {
  return Symbol.for(CTOR_PREFIX + String(name));
}

/** Readable constructor name from an in-memory Symbol tag. */
export function ctorName(tag) {
  if (typeof tag !== "symbol") {
    panic("ctorName: expected Symbol constructor tag");
  }
  const d = tag.description || "";
  return d.startsWith(CTOR_PREFIX) ? d.slice(CTOR_PREFIX.length) : d;
}

/**
 * Nullary ADT value `{ tag: Symbol }`, interned per name.
 * @param {string} name
 */
export function nullaryCtor(name) {
  const key = String(name);
  let v = nullaryCache.get(key);
  if (!v) {
    v = Object.freeze({ tag: ctorTag(key) });
    nullaryCache.set(key, v);
  }
  return v;
}

/**
 * Unary payload constructor `{ tag: Symbol, value }`.
 * @param {string} name
 * @param {unknown} value
 */
export function payloadCtor(name, value) {
  return Object.freeze({ tag: ctorTag(name), value });
}

/**
 * Multi-ctor shape value `{ tag: Symbol, ...fields }`.
 * @param {string} name
 * @param {Record<string, unknown>} fields
 */
export function shapeCtor(name, fields) {
  return freeze({ tag: ctorTag(name), ...fields });
}

/** Positional pattern view over payload/shape constructor fields. */
export function ctorArg(value, index) {
  if (value === null || typeof value !== "object") {
    panic("constructor argument read on non-constructor");
  }
  const keys = Object.keys(value).filter((key) => key !== "tag");
  // Payload constructors have exactly one storage field. A shape is allowed
  // to declare a field literally named `value` (e.g. Prop(name, value)); the
  // old property-only test confused that shape with a payload and returned
  // its second field for positional argument zero.
  if (
    index === 0 &&
    keys.length === 1 &&
    keys[0] === "value"
  ) {
    return value.value;
  }
  if (index < 0 || index >= keys.length) {
    panic("constructor argument index out of range");
  }
  return value[keys[index]];
}

/** Attach `.tag` on a payload/shape constructor function for match / host checks. */
function withTag(fn, name) {
  fn.tag = ctorTag(name);
  return fn;
}

// Prelude ADT constructors (§14). The outer object is frozen; host values are
// governed by the boundary that created the payload.
export const Some = withTag(function Some(value) {
  return Object.freeze({ tag: Some.tag, value });
}, "Some");

export const None = nullaryCtor("None");

export const Ok = withTag(function Ok(value) {
  return Object.freeze({ tag: Ok.tag, value });
}, "Ok");

export const Err = withTag(function Err(value) {
  return Object.freeze({ tag: Err.tag, value });
}, "Err");

export function isSome(v) {
  return v != null && typeof v === "object" && v.tag === Some.tag;
}
export function isNone(v) {
  return v != null && typeof v === "object" && v.tag === None.tag;
}
export function isOk(v) {
  return v != null && typeof v === "object" && v.tag === Ok.tag;
}
export function isErr(v) {
  return v != null && typeof v === "object" && v.tag === Err.tag;
}

/** R-TOBOOL for ambient Bool and Option. */
export function toBool(value) {
  if (typeof value === "boolean") return value;
  if (isSome(value)) return true;
  if (isNone(value)) return false;
  panic("no toBool implementation for value");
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
  if (!isSome(option)) panic("?. requires an Option value");
  const value = option.value;
  if (value === null || typeof value !== "object") {
    panic("optional field access requires a record payload");
  }
  if (!Object.prototype.hasOwnProperty.call(value, name)) {
    panic(`record has no field ${JSON.stringify(name)}`);
  }
  return flattenOption(value[name]);
}

/** `option ?? fallback`: unwrap Some; evaluate fallback only for None. */
export function coalesce(option, fallback) {
  if (isSome(option)) return option.value;
  if (isNone(option)) return fallback();
  panic("?? requires an Option value");
}

export async function coalesceAsync(option, fallback) {
  if (isSome(option)) return option.value;
  if (isNone(option)) return await fallback();
  panic("?? requires an Option value");
}

/** `option |?> stage`: call stage only under Some and flatten its result. */
export function optionalPipe(option, stage) {
  if (isNone(option)) return None;
  if (!isSome(option)) panic("|?> requires an Option value");
  return flattenOption(stage(option.value));
}

export async function optionalPipeAsync(option, stage) {
  if (isNone(option)) return None;
  if (!isSome(option)) panic("|?> requires an Option value");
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
  if (Array.isArray(value)) {
    if (!Number.isSafeInteger(key)) panic("list index must be an Int");
    return key >= 0 && key < value.length ? Some(value[key]) : None;
  }
  if (typeof value === "string") {
    if (!Number.isSafeInteger(key)) panic("string index must be an Int");
    const chars = Array.from(value);
    return key >= 0 && key < chars.length ? Some(chars[key]) : None;
  }
  if (value !== null && typeof value === "object") {
    const property = String(key);
    return Object.prototype.hasOwnProperty.call(value, property)
      ? Some(value[property])
      : None;
  }
  panic("indexing requires a list, string, or record");
}

/**
 * JSON-safe view of Uno values: Symbol constructor tags → string names.
 * Used by state blobs / wire edges only — in-memory values keep Symbols.
 * @param {unknown} value
 */
export function toWire(value) {
  return toWireInner(value, new Set());
}

function toWireInner(value, seen) {
  if (value === undefined) return null;
  if (value === null || typeof value !== "object") return value;
  if (seen.has(value)) return null;
  if (Array.isArray(value)) {
    seen.add(value);
    const out = value.map((v) => toWireInner(v, seen));
    seen.delete(value);
    return out;
  }
  seen.add(value);
  const out = {};
  // Only Symbol tags are ADT discriminators; a string field named `tag` is data.
  const isAdt = Object.prototype.hasOwnProperty.call(value, "tag") && typeof value.tag === "symbol";
  if (isAdt) {
    out.tag = ctorName(value.tag);
  }
  for (const k of Object.keys(value)) {
    if (k === "tag" && isAdt) continue;
    out[k] = toWireInner(value[k], seen);
  }
  seen.delete(value);
  return out;
}

/**
 * Revive a JSON parse tree: wire string `tag` names → in-memory Symbols.
 * @param {unknown} value
 */
export function fromWire(value) {
  if (value === null || typeof value !== "object") return value;
  if (Array.isArray(value)) {
    return freeze(value.map(fromWire));
  }
  const out = {};
  const wireTag =
    Object.prototype.hasOwnProperty.call(value, "tag") && typeof value.tag === "string"
      ? value.tag
      : null;
  if (wireTag !== null) {
    out.tag = ctorTag(wireTag);
  }
  for (const k of Object.keys(value)) {
    if (k === "tag" && wireTag !== null) continue;
    out[k] = fromWire(value[k]);
  }
  return freeze(out);
}

export function record(fields) {
  return freeze(fields);
}

export function list(items) {
  return freeze(items.slice());
}

// Checked numeric arithmetic → Result (R-ARITH-RESULT). Overflow and
// division-by-zero are Err values, not panics. Domain is the Ok payload type.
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
    panic("? on non-Result");
  }
  return result.value;
}

// Default template tag: parts List<String>, holes already String via
// R-TEMPLATE-TOSTRING (`toString` of each hole's home module).
export function string(parts, holes) {
  let out = "";
  for (let i = 0; i < holes.length; i++) {
    out += parts[i];
    const h = holes[i];
    if (typeof h !== "string") {
      panic("template hole is not a String (missing toString at codegen?)");
    }
    out += h;
  }
  out += parts[parts.length - 1] ?? "";
  return out;
}
