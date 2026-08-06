// Host JSON parse / construct / stringify for ono:json.
import { Ok, Err, Some, None, freeze } from "../../runtime/ono_runtime.mjs";
import { DecodeError } from "./core.mjs";
import { Entry, from as dictFrom } from "../../runtime/std/ono/dict.mjs";

/**
 * @param {string} of
 */
export function parse(of) {
  try {
    const v = JSON.parse(of);
    return Ok(freezeJson(v));
  } catch (e) {
    return Err(DecodeError("", String(e && e.message ? e.message : e)));
  }
}

/**
 * @param {unknown} of
 * @returns {string}
 */
export function stringify(of) {
  return JSON.stringify(of, (_k, v) => {
    if (v === undefined) return null;
    return v;
  });
}

/** @param {string} of @returns {string} */
export function string(of) {
  return String(of);
}

/** @param {number} of @returns {number} */
export function int(of) {
  return Number(of);
}

/** @param {number} of @returns {number} */
export function float(of) {
  if (!Number.isFinite(of)) throw new TypeError("json.float: expected finite Float");
  return of;
}

/** @param {boolean} of @returns {boolean} */
export function bool(of) {
  return Boolean(of);
}

/** @param {unknown} _unused @returns {null} */
export function nullValue(_unused) {
  return null;
}

/**
 * Ono `List` is a frozen JS array at runtime.
 * @param {ReadonlyArray<unknown>} of
 */
export function array(of) {
  const xs = Array.isArray(of) ? of : [];
  return freeze(xs.map((v) => freezeJson(v)));
}

/**
 * Ono `Dict` at runtime is either:
 * - shape record `{ entries: Entry[] }` (emitted `ono:dict`), or
 * - frozen `[key, value][]` pairs (runtime fallback dict).
 * Entry is `{ key, value }`.
 * @param {unknown} entries
 */
export function object(entries) {
  const out = {};
  const list = dictEntriesList(entries);
  for (let i = 0; i < list.length; i++) {
    const pair = list[i];
    if (!pair || typeof pair !== "object") continue;
    let key;
    let value;
    if (Array.isArray(pair) && pair.length >= 2) {
      key = pair[0];
      value = pair[1];
    } else if (Object.prototype.hasOwnProperty.call(pair, "key")) {
      key = pair.key;
      value = pair.value;
    } else {
      continue;
    }
    if (key == null) continue;
    out[String(key)] = value;
  }
  return freezeJson(out);
}

/** @param {unknown} of @param {string} key */
export function get(of, key) {
  if (of === null || typeof of !== "object" || Array.isArray(of)) return None;
  return Object.prototype.hasOwnProperty.call(of, key) ? Some(of[key]) : None;
}

/** @param {unknown} of */
export function asString(of) {
  return typeof of === "string" ? Some(of) : None;
}

/** @param {unknown} of */
export function asInt(of) {
  return Number.isSafeInteger(of) ? Some(of) : None;
}

/** @param {unknown} of */
export function asFloat(of) {
  return typeof of === "number" && Number.isFinite(of) ? Some(of) : None;
}

/** @param {unknown} of */
export function asBool(of) {
  return typeof of === "boolean" ? Some(of) : None;
}

/** @param {unknown} of */
export function asList(of) {
  return Array.isArray(of) ? Some(of) : None;
}

/** @param {unknown} of */
export function asObject(of) {
  if (of === null || typeof of !== "object" || Array.isArray(of)) return None;
  return Some(dictFrom(Object.keys(of).map((key) => Entry(key, of[key]))));
}

/** @param {unknown} dict @returns {ReadonlyArray<unknown>} */
function dictEntriesList(dict) {
  if (dict == null) return [];
  if (Array.isArray(dict)) return dict;
  if (typeof dict === "object" && Array.isArray(dict.entries)) {
    return dict.entries;
  }
  return [];
}

function freezeJson(v) {
  if (v === null || typeof v !== "object") return v;
  if (Array.isArray(v)) {
    const out = v.map(freezeJson);
    return freeze(out);
  }
  const out = {};
  for (const k of Object.keys(v)) {
    out[k] = freezeJson(v[k]);
  }
  return freeze(out);
}
