import { freeze, Ok, Err, Some, None, setLabels } from "../../ono_runtime.mjs";
import { DecodeError } from "./core.mjs";
import { Entry, from as dictFrom } from "./dict.mjs";

// Fallback runtime copy of lib/std/ono/json_shim.mjs (parse / construct / stringify).

export function parse(of) {
  try {
    const v = JSON.parse(of);
    return Ok(freezeJson(v));
  } catch (e) {
    return Err(DecodeError("", String(e && e.message ? e.message : e)));
  }
}

export function stringify(of) {
  return JSON.stringify(of, (_k, v) => {
    if (v === undefined) return null;
    return v;
  });
}

export function string(of) {
  return String(of);
}

export function int(of) {
  return Number(of);
}

export function float(of) {
  if (!Number.isFinite(of)) throw new TypeError("json.float: expected finite Float");
  return of;
}

export function bool(of) {
  return Boolean(of);
}

export function nullValue(_unused) {
  return null;
}

export function array(of) {
  const xs = Array.isArray(of) ? of : [];
  return freeze(xs.map((v) => freezeJson(v)));
}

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

export function get(of, key) {
  if (of === null || typeof of !== "object" || Array.isArray(of)) return None;
  return Object.prototype.hasOwnProperty.call(of, key) ? Some(of[key]) : None;
}

export function asString(of) {
  return typeof of === "string" ? Some(of) : None;
}

export function asInt(of) {
  return Number.isSafeInteger(of) ? Some(of) : None;
}

export function asFloat(of) {
  return typeof of === "number" && Number.isFinite(of) ? Some(of) : None;
}

export function asBool(of) {
  return typeof of === "boolean" ? Some(of) : None;
}

export function asList(of) {
  return Array.isArray(of) ? Some(of) : None;
}

export function asObject(of) {
  if (of === null || typeof of !== "object" || Array.isArray(of)) return None;
  return Some(dictFrom(Object.keys(of).map((key) => Entry(key, of[key]))));
}

setLabels(parse, ["of"]);
setLabels(stringify, ["of"]);
setLabels(string, ["of"]);
setLabels(int, ["of"]);
setLabels(float, ["of"]);
setLabels(bool, ["of"]);
setLabels(nullValue, ["unused"]);
setLabels(array, ["of"]);
setLabels(object, ["entries"]);
setLabels(get, ["of", "key"]);
setLabels(asString, ["of"]);
setLabels(asInt, ["of"]);
setLabels(asFloat, ["of"]);
setLabels(asBool, ["of"]);
setLabels(asList, ["of"]);
setLabels(asObject, ["of"]);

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
