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
  if (Object.prototype.hasOwnProperty.call(value, "tag")) {
    const tag = value.tag;
    const keys = Object.keys(value).filter((k) => k !== "tag");
    if (keys.length === 0) {
      seen.delete(value);
      return tag;
    }
    if (keys.length === 1 && keys[0] === "value") {
      const inner = inspectInner(value.value, seen);
      seen.delete(value);
      return `${tag}(${inner})`;
    }
    const fields = keys
      .map((k) => `${k}: ${inspectInner(value[k], seen)}`)
      .join(", ");
    seen.delete(value);
    return `${tag}(${fields})`;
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

// Prelude ADT constructors (§14 multi-ctor tags).
// Outer object is frozen; payload is not deep-frozen so host handles (sockets,
// buffers, …) stay mutable when wrapped in Ok/Some.
export function Some(value) {
  return Object.freeze({ tag: "Some", value });
}

export const None = Object.freeze({ tag: "None" });

export function Ok(value) {
  return Object.freeze({ tag: "Ok", value });
}

export function Err(value) {
  return Object.freeze({ tag: "Err", value });
}

export function payloadCtor(tag, value) {
  return Object.freeze({ tag, value });
}

export function nullaryCtor(tag) {
  return Object.freeze({ tag });
}

export function shapeCtor(tag, fields) {
  return freeze({ tag, ...fields });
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
  if (result && result.tag === "Err") {
    throw { __ono_prop: result };
  }
  if (!result || result.tag !== "Ok") {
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

