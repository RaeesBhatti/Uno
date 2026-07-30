import { freeze, Ok, Err } from "../../ono_runtime.mjs";
import { DecodeError } from "./core.mjs";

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
