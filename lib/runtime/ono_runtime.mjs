// Shared Ono runtime helpers (§14 / M6). Readable ESM; no minification.

export function panic(message) {
  const text =
    message === undefined || message === null ? "panic" : String(message);
  const err = new Error(text);
  err.name = "OnoPanic";
  throw err;
}

// R-NO-DONE: assert returns the pass-through value (left of comparison) on success.
export function assert(cond, value) {
  if (!cond) {
    panic("assertion failed");
  }
  return value;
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

// Checked Int arithmetic (safe-integer domain; overflow panics per §3.1).
const MIN = Number.MIN_SAFE_INTEGER;
const MAX = Number.MAX_SAFE_INTEGER;

function asInt(n, op) {
  if (typeof n !== "number" || !Number.isFinite(n) || !Number.isInteger(n)) {
    panic(`Int ${op}: non-integer operand`);
  }
  if (n < MIN || n > MAX) {
    panic(`Int ${op}: overflow`);
  }
  return n;
}

export function intAdd(a, b) {
  const x = asInt(a, "+");
  const y = asInt(b, "+");
  const r = x + y;
  if (r < MIN || r > MAX) panic("Int +: overflow");
  return r;
}

export function intSub(a, b) {
  const x = asInt(a, "-");
  const y = asInt(b, "-");
  const r = x - y;
  if (r < MIN || r > MAX) panic("Int -: overflow");
  return r;
}

export function intMul(a, b) {
  const x = asInt(a, "*");
  const y = asInt(b, "*");
  const r = x * y;
  if (r < MIN || r > MAX) panic("Int *: overflow");
  return r;
}

export function intDiv(a, b) {
  const x = asInt(a, "/");
  const y = asInt(b, "/");
  if (y === 0) panic("Int /: division by zero");
  // Truncate toward zero (JS |0 fails for large ints).
  const r = x / y;
  const t = r < 0 ? Math.ceil(r) : Math.floor(r);
  if (t < MIN || t > MAX) panic("Int /: overflow");
  return t;
}

export function intRem(a, b) {
  const x = asInt(a, "%");
  const y = asInt(b, "%");
  if (y === 0) panic("Int %: division by zero");
  const r = x % y;
  if (r < MIN || r > MAX) panic("Int %: overflow");
  return r;
}

export function intNeg(a) {
  const x = asInt(a, "unary -");
  const r = -x;
  if (r < MIN || r > MAX) panic("Int unary -: overflow");
  return r;
}

function bothSafeInts(a, b) {
  return (
    typeof a === "number" &&
    typeof b === "number" &&
    Number.isInteger(a) &&
    Number.isInteger(b) &&
    a >= MIN &&
    a <= MAX &&
    b >= MIN &&
    b <= MAX
  );
}

export function numAdd(a, b) {
  // §4.3: String + String is concatenation (typechecked before emit).
  if (typeof a === "string" && typeof b === "string") return a + b;
  if (bothSafeInts(a, b)) return intAdd(a, b);
  return a + b;
}

export function numSub(a, b) {
  if (bothSafeInts(a, b)) return intSub(a, b);
  return a - b;
}

export function numMul(a, b) {
  if (bothSafeInts(a, b)) return intMul(a, b);
  return a * b;
}

export function numDiv(a, b) {
  if (bothSafeInts(a, b)) return intDiv(a, b);
  return a / b;
}

export function numRem(a, b) {
  if (bothSafeInts(a, b)) return intRem(a, b);
  return a % b;
}

export function numNeg(a) {
  if (
    typeof a === "number" &&
    Number.isInteger(a) &&
    a >= MIN &&
    a <= MAX
  ) {
    return intNeg(a);
  }
  return -a;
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

// Default template tag: parts List<String>, holes List of displayable values.
export function string(parts, holes) {
  let out = "";
  for (let i = 0; i < holes.length; i++) {
    out += parts[i];
    out += displayHole(holes[i]);
  }
  out += parts[parts.length - 1] ?? "";
  return out;
}

function displayHole(v) {
  if (typeof v === "string") return v;
  if (typeof v === "number") return String(v);
  if (typeof v === "boolean") return v ? "true" : "false";
  panic("template hole is outside the default display set");
}

