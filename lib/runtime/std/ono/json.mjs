import { freeze, Ok, Err } from "../../ono_runtime.mjs";
import { DecodeError } from "./decode.mjs";

// json.parse returns a frozen JS value (typed as JsonValue in Ono).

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
