
function freeze(x) { return Object.freeze(x); }
function Ok(value) { return freeze({ tag: "Ok", value }); }
function Err(value) { return freeze({ tag: "Err", value }); }
function Some(value) { return freeze({ tag: "Some", value }); }
const None = freeze({ tag: "None" });

function DecodeError(path, message) { return freeze({ tag: "DecodeError", path, message }); }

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
