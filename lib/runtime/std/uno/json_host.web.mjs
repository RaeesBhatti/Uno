// Web-only JSON text primitives. Typed schema traversal lives in schema.uno;
// this module contains only the host operations for which browsers have a
// highly optimized implementation.

const MAX_JSON_BYTES = 64 * 1024 * 1024;
const MAX_JSON_DEPTH = 256;
const ORDERED_OBJECT = Symbol("uno.json.orderedObject");

function nestedPath(parent, segment) {
  if (parent.length === 0) return segment;
  return segment.startsWith("[") ? parent + segment : `${parent}.${segment}`;
}

function encodingError(path, message) {
  const error = new Error(message);
  error.path = path;
  return error;
}

function utf8ByteLength(value) {
  let bytes = 0;
  for (let index = 0; index < value.length; index++) {
    const unit = value.charCodeAt(index);
    if (unit <= 0x7f) bytes++;
    else if (unit <= 0x7ff) bytes += 2;
    else if (unit >= 0xd800 && unit <= 0xdbff
        && index + 1 < value.length
        && value.charCodeAt(index + 1) >= 0xdc00
        && value.charCodeAt(index + 1) <= 0xdfff) {
      bytes += 4;
      index++;
    } else bytes += 3;
    if (bytes > MAX_JSON_BYTES) return bytes;
  }
  return bytes;
}

function jsonBoundaryError(source) {
  if (utf8ByteLength(source) > MAX_JSON_BYTES) return "json input limit exceeded";
  let depth = 0;
  let quoted = false;
  let escaped = false;
  for (let index = 0; index < source.length; index++) {
    const char = source[index];
    if (quoted) {
      if (escaped) escaped = false;
      else if (char === "\\") escaped = true;
      else if (char === '"') quoted = false;
    } else if (char === '"') {
      quoted = true;
    } else if (char === "{" || char === "[") {
      depth++;
      if (depth > MAX_JSON_DEPTH) return "JSON nesting limit exceeded";
    } else if (char === "}" || char === "]") {
      depth--;
    }
  }
  return null;
}

// JSON.parse keeps the last duplicate object key. Uno rejects duplicate wire
// keys and preserves source order, including integer-looking keys, so inspect
// the syntax-validated source once without constructing another value tree.
function inspectJsonObjects(source, preserveOrder) {
  let at = 0;
  const objectOrders = new Map();
  const floatSyntax = new Set();

  function skipWhitespace() {
    while (at < source.length && /\s/.test(source[at])) at++;
  }

  function readString() {
    const start = at;
    at++;
    let escaped = false;
    while (at < source.length) {
      const char = source[at++];
      if (escaped) escaped = false;
      else if (char === "\\") escaped = true;
      else if (char === '"') break;
    }
    return JSON.parse(source.slice(start, at));
  }

  function childPath(parent, segment) {
    if (parent.length === 0) return segment;
    return segment.startsWith("[") ? parent + segment : `${parent}.${segment}`;
  }

  function scanValue(path, wirePath) {
    skipWhitespace();
    const first = source[at];
    if (first === "{") {
      at++;
      skipWhitespace();
      const keys = new Set();
      const order = preserveOrder ? [] : null;
      if (preserveOrder) objectOrders.set(JSON.stringify(wirePath), order);
      if (source[at] === "}") { at++; return null; }
      while (at < source.length) {
        skipWhitespace();
        const key = readString();
        const fieldPath = childPath(path, key);
        if (keys.has(key)) return fieldPath;
        keys.add(key);
        if (preserveOrder) order.push(key);
        skipWhitespace();
        at++;
        const nested = scanValue(fieldPath, wirePath.concat(key));
        if (nested !== null) return nested;
        skipWhitespace();
        if (source[at] === "}") { at++; return null; }
        at++;
      }
    } else if (first === "[") {
      at++;
      skipWhitespace();
      if (source[at] === "]") { at++; return null; }
      let index = 0;
      while (at < source.length) {
        const nested = scanValue(childPath(path, `[${index}]`), wirePath.concat(index));
        if (nested !== null) return nested;
        index++;
        skipWhitespace();
        if (source[at] === "]") { at++; return null; }
        at++;
      }
    } else if (first === '"') {
      readString();
    } else {
      const start = at;
      while (at < source.length && !/[,}\]\s]/.test(source[at])) at++;
      if (first === "-" || (first >= "0" && first <= "9")) {
        const token = source.slice(start, at);
        if (/[.eE]/.test(token)) floatSyntax.add(JSON.stringify(wirePath));
      }
    }
    return null;
  }

  return { duplicatePath: scanValue("", []), objectOrders, floatSyntax };
}

export function parseJsonSource(input, preserveOrder) {
  if (typeof input !== "string") {
    return { ok: false, path: "", message: "expected String input" };
  }
  const boundaryError = jsonBoundaryError(input);
  if (boundaryError !== null) return { ok: false, path: "", message: boundaryError };
  let value;
  try {
    value = JSON.parse(input);
  } catch (error) {
    return {
      ok: false,
      path: "",
      message: String(error && error.message ? error.message : error),
    };
  }
  const inspection = inspectJsonObjects(input, preserveOrder);
  if (inspection.duplicatePath !== null) {
    return { ok: false, path: inspection.duplicatePath, message: "duplicate field" };
  }
  return {
    ok: true,
    value,
    objectOrders: inspection.objectOrders,
    floatSyntax: inspection.floatSyntax,
  };
}

export function orderedObject(entries) {
  return { [ORDERED_OBJECT]: entries };
}

export function stringifyEncoded(value) {
  const writer = { chunks: [], pending: [], pendingBytes: 0, bytes: 0 };

  function flush() {
    if (writer.pending.length === 0) return;
    writer.chunks.push(writer.pending.join(""));
    writer.pending = [];
    writer.pendingBytes = 0;
  }

  function append(text, path) {
    const bytes = utf8ByteLength(text);
    writer.bytes += bytes;
    if (writer.bytes > MAX_JSON_BYTES) {
      throw encodingError(path, "JSON output limit exceeded");
    }
    writer.pending.push(text);
    writer.pendingBytes += bytes;
    if (writer.pending.length >= 4096 || writer.pendingBytes >= 64 * 1024) flush();
  }

  function write(current, depth, path) {
    if (current === null || typeof current === "boolean" || typeof current === "number"
        || typeof current === "string") {
      append(JSON.stringify(current), path);
      return;
    }
    if (Array.isArray(current)) {
      if (depth >= MAX_JSON_DEPTH) throw new Error("JSON nesting limit exceeded");
      append("[", path);
      for (let index = 0; index < current.length; index++) {
        if (index !== 0) append(",", path);
        write(current[index], depth + 1, nestedPath(path, `[${index}]`));
      }
      append("]", path);
      return;
    }
    if (current !== null && typeof current === "object" && ORDERED_OBJECT in current) {
      if (depth >= MAX_JSON_DEPTH) throw new Error("JSON nesting limit exceeded");
      append("{", path);
      const entries = current[ORDERED_OBJECT];
      for (let index = 0; index < entries.length; index++) {
        const fieldPath = nestedPath(path, entries[index][0]);
        if (index !== 0) append(",", path);
        append(JSON.stringify(entries[index][0]), fieldPath);
        append(":", fieldPath);
        write(entries[index][1], depth + 1, fieldPath);
      }
      append("}", path);
      return;
    }
    throw new TypeError("invalid encoded JSON value");
  }

  write(value, 0, "");
  flush();
  return writer.chunks.join("");
}
