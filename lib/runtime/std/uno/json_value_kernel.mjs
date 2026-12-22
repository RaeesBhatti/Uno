import {
  Err,
  None,
  Ok,
  Some,
  isCtor,
  nullaryCtor,
  payloadCtor,
  isList,
  list,
} from "../../uno_runtime.mjs";
import { DecodeError, EncodeError } from "./core.web.mjs";
import { Entry, from as dictFrom, toList as dictToList } from "./dict.web.mjs";
import {
  orderedObject,
  parseJsonSource,
  stringifyEncoded,
} from "./json_host.web.mjs";

const JsonNull = nullaryCtor("JsonNull");
const JsonBool = (value) => payloadCtor("JsonBool", value);
const JsonInt = (value) => payloadCtor("JsonInt", value);
const JsonFloat = (value) => payloadCtor("JsonFloat", value);
const JsonString = (value) => payloadCtor("JsonString", value);
const JsonArray = (value) => payloadCtor("JsonArray", value);
const JsonObject = (value) => payloadCtor("JsonObject", value);

class JsonValueDecodeError extends Error {
  constructor(path, message) {
    super(message);
    this.path = path;
  }
}

class JsonValueEncodeError extends Error {
  constructor(path, message) {
    super(message);
    this.path = path;
  }
}

function childPath(parent, segment) {
  if (parent.length === 0) return segment;
  return segment.startsWith("[") ? parent + segment : `${parent}.${segment}`;
}

function fromHost(value, wirePath, orders, floatSyntax, path, depth) {
  if (value === null) return JsonNull;
  if (typeof value === "boolean") return JsonBool(value);
  if (typeof value === "string") return JsonString(value);
  if (typeof value === "number") {
    if (!Number.isFinite(value)) throw new JsonValueDecodeError(path, "invalid json number");
    const hadFloatSyntax = floatSyntax.has(JSON.stringify(wirePath));
    return !hadFloatSyntax && Number.isSafeInteger(value) ? JsonInt(value) : JsonFloat(value);
  }
  if (Array.isArray(value)) {
    if (depth >= 256) throw new JsonValueDecodeError(path, "JSON nesting limit exceeded");
    return JsonArray(list(value.map((item, index) =>
      fromHost(
        item,
        wirePath.concat(index),
        orders,
        floatSyntax,
        childPath(path, `[${index}]`),
        depth + 1,
      ))));
  }
  if (depth >= 256) throw new JsonValueDecodeError(path, "JSON nesting limit exceeded");
  const order = orders.get(JSON.stringify(wirePath)) ?? Object.keys(value);
  return JsonObject(dictFrom(order.map((key) =>
    Entry(key, fromHost(
      value[key],
      wirePath.concat(key),
      orders,
      floatSyntax,
      childPath(path, key),
      depth + 1,
    )))));
}

function toHost(value, depth, path) {
  if (value === JsonNull) return null;
  if (isCtor(value, "JsonBool")) {
    if (typeof value.value !== "boolean") throw new JsonValueEncodeError(path, "invalid JsonBool");
    return value.value;
  }
  if (isCtor(value, "JsonInt")) {
    if (!Number.isSafeInteger(value.value)) throw new JsonValueEncodeError(path, "invalid JsonInt");
    return value.value;
  }
  if (isCtor(value, "JsonFloat")) {
    if (typeof value.value !== "number" || !Number.isFinite(value.value)) {
      throw new JsonValueEncodeError(path, "invalid JsonFloat");
    }
    return value.value;
  }
  if (isCtor(value, "JsonString")) {
    if (typeof value.value !== "string") throw new JsonValueEncodeError(path, "invalid JsonString");
    return value.value;
  }
  if (isCtor(value, "JsonArray")) {
    if (depth >= 256) throw new JsonValueEncodeError(path, "JSON nesting limit exceeded");
    if (!isList(value.value)) throw new JsonValueEncodeError(path, "invalid JsonArray");
    return value.value.map((item, index) =>
      toHost(item, depth + 1, childPath(path, `[${index}]`)));
  }
  if (isCtor(value, "JsonObject")) {
    if (depth >= 256) throw new JsonValueEncodeError(path, "JSON nesting limit exceeded");
    const entries = dictToList(value.value);
    return orderedObject(entries.map((entry) => {
      if (typeof entry.key !== "string") {
        throw new JsonValueEncodeError(path, "invalid JsonObject key");
      }
      const fieldPath = childPath(path, entry.key);
      return [entry.key, toHost(entry.value, depth + 1, fieldPath)];
    }));
  }
  throw new JsonValueEncodeError(path, "expected json_value.Value");
}

// A UTF-16 unit takes one to three UTF-8 bytes, so only literals near `room`
// need an exact count.
export function quoted(text, room) {
  if (text.length + 2 > room) return None;
  const literal = JSON.stringify(text);
  if (literal.length > room) return None;
  if (literal.length * 3 > room && new TextEncoder().encode(literal).length > room) return None;
  return Some(literal);
}

export function parse(source) {
  const parsed = parseJsonSource(source, true);
  if (!parsed.ok) return Err(DecodeError(parsed.path, parsed.message));
  try {
    return Ok(fromHost(parsed.value, [], parsed.objectOrders, parsed.floatSyntax, "", 0));
  } catch (error) {
    return Err(DecodeError(
      error instanceof JsonValueDecodeError ? error.path : "",
      String(error && error.message ? error.message : error),
    ));
  }
}

export function stringify(value) {
  try {
    return Ok(stringifyEncoded(toHost(value, 0, "")));
  } catch (error) {
    return Err(EncodeError(
      typeof error?.path === "string" ? error.path : "",
      String(error && error.message ? error.message : error),
    ));
  }
}
