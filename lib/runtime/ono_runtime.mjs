// Shared Ono runtime helpers (§14 / M6). Readable ESM; no minification.

export function panic(message) {
  const text =
    message === undefined || message === null ? "panic" : String(message);
  const err = new Error(text);
  err.name = "OnoPanic";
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

export function freeze(value) {
  if (value === null || typeof value !== "object") return value;
  if (Object.isFrozen(value)) return value;
  // Host handles must stay mutable: Node sockets/streams, typed arrays / Buffers.
  if (ArrayBuffer.isView(value) || (typeof Buffer !== "undefined" && Buffer.isBuffer(value))) {
    return value;
  }
  if (typeof value.pipe === "function" || value._handle != null || value._socket != null) {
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
// Each constructor name maps to one `Symbol.for("ono.ctor." + name)` so
// shims, codegen, and emitted modules share identity without string compares.
// Name-keyed (same ctor name ⇒ same Symbol), including across modules.

const CTOR_PREFIX = "ono.ctor.";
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

/** Attach `.tag` on a payload/shape constructor function for match / host checks. */
function withTag(fn, name) {
  fn.tag = ctorTag(name);
  return fn;
}

// Prelude ADT constructors (§14). Outer object frozen; payload not deep-frozen
// so host handles (sockets, buffers, …) stay mutable when wrapped in Ok/Some.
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

/**
 * JSON-safe view of Ono values: Symbol constructor tags → string names.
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
  return Ok(n);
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
    throw { __ono_prop: result };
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

