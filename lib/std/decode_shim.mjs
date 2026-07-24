
function freeze(x) { return Object.freeze(x); }
function Ok(value) { return freeze({ tag: "Ok", value }); }
function Err(value) { return freeze({ tag: "Err", value }); }
function Some(value) { return freeze({ tag: "Some", value }); }
const None = freeze({ tag: "None" });


export function DecodeError(path, message) {
  return freeze({ tag: "DecodeError", path, message });
}

// Decoders refine wire values (JSON / host payloads) to Ono types.
// There is no Dynamic type — entry points are decode.parse(JsonValue, …)
// and platform helpers like http.json.

const intDecoder = (input) => {
  if (typeof input === "number" && Number.isInteger(input)) return Ok(input);
  return Err(DecodeError("", "expected Int"));
};

const floatDecoder = (input) => {
  if (typeof input === "number") return Ok(input);
  return Err(DecodeError("", "expected Float"));
};

const stringDecoder = (input) => {
  if (typeof input === "string") return Ok(input);
  return Err(DecodeError("", "expected String"));
};

const boolDecoder = (input) => {
  if (typeof input === "boolean") return Ok(input);
  return Err(DecodeError("", "expected Bool"));
};

export function list(of) {
  return (input) => {
    if (!Array.isArray(input)) return Err(DecodeError("", "expected List"));
    const out = [];
    for (let i = 0; i < input.length; i++) {
      const r = of(input[i]);
      if (r.tag === "Err") {
        return Err(
          DecodeError(
            `[${i}]${r.value.path ? "." + r.value.path : ""}`,
            r.value.message,
          ),
        );
      }
      out.push(r.value);
    }
    return Ok(freeze(out));
  };
}

export function option(of) {
  return (input) => {
    if (input === null || input === undefined) return Ok(None);
    const r = of(input);
    if (r.tag === "Err") return r;
    return Ok(Some(r.value));
  };
}

export function parse(of, using) {
  return using(of);
}

export function map(of, transform) {
  return (input) => {
    const r = of(input);
    if (r.tag === "Err") return r;
    return Ok(transform(r.value));
  };
}

export function attempt(of, withFn) {
  return (input) => {
    const r = of(input);
    if (r.tag === "Err") return r;
    return withFn(r.value);
  };
}

// shape(of: ctor, fields: { field: Decoder }) — ctor is a shape constructor fn.
export function shape(of, fields) {
  return (input) => {
    if (input === null || typeof input !== "object" || Array.isArray(input)) {
      return Err(DecodeError("", "expected object"));
    }
    const built = {};
    for (const key of Object.keys(fields)) {
      if (!(key in input)) {
        return Err(DecodeError(key, "missing field"));
      }
      const r = fields[key](input[key]);
      if (r.tag === "Err") {
        const p = r.value.path ? `${key}.${r.value.path}` : key;
        return Err(DecodeError(p, r.value.message));
      }
      built[key] = r.value;
    }
    // Call shape ctor with positional field values in key order of `fields`.
    const labels = Object.keys(fields);
    const args = labels.map((k) => built[k]);
    return Ok(of(...args));
  };
}

export function record(fields) {
  return (input) => {
    if (input === null || typeof input !== "object" || Array.isArray(input)) {
      return Err(DecodeError("", "expected object"));
    }
    const built = {};
    for (const key of Object.keys(fields)) {
      if (!(key in input)) {
        return Err(DecodeError(key, "missing field"));
      }
      const r = fields[key](input[key]);
      if (r.tag === "Err") {
        const p = r.value.path ? `${key}.${r.value.path}` : key;
        return Err(DecodeError(p, r.value.message));
      }
      built[key] = r.value;
    }
    return Ok(freeze(built));
  };
}

export function int() { return intDecoder; }
export function float() { return floatDecoder; }
export function string() { return stringDecoder; }
export function bool() { return boolDecoder; }
