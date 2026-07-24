import { Ok, Err, freeze } from "../runtime/ono_runtime.mjs";

function DecodeError(path, message) {
  return freeze({ tag: "DecodeError", path, message });
}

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
