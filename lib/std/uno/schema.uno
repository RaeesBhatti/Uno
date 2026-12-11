// uno:schema — typed, composable descriptions of validated data.
//
// Schemas are ordinary Uno values. The native JSON boundary knows nothing
// about schemas: it only parses and writes the closed json_value.Value tree.

import "uno:core" as core
import "uno:dict" as dictLib
import "uno:int" as intLib
import "uno:list" as listLib
import "uno:string" as stringLib
import { type DecodeError, DecodeError, type EncodeError, EncodeError } from "uno:core"
import { type Dict, Entry } from "uno:dict"
import { type Value, JsonNull, JsonBool, JsonInt, JsonFloat, JsonString, JsonArray, JsonObject } from "uno:json_value"

/// A bidirectional description of values of type `T`.
export type Schema<T> = Schema(
  private decoder: (value: Value, depth: Int) => Result<T, DecodeError>,
  private encoder: (value: T, depth: Int) => Result<Value, EncodeError>,
)

/// Presence behavior for one named object field.
export type Field<T> = Field(
  private decoder: (value: Option<Value>, depth: Int) => Result<T, DecodeError>,
  private encoder: (value: T, depth: Int) => Result<Option<Value>, EncodeError>,
)

function failDecode<T>(message: String): Result<T, DecodeError> {
  return Err(DecodeError(path: "", message: message))
}

function decodeInt(value: Value, depth: Int): Result<Int, DecodeError> {
  return if (depth > 256) {
    produce failDecode(message: "schema nesting limit exceeded")
  } else {
    produce match value {
      JsonInt(number) => if (number >= -9007199254740991 && number <= 9007199254740991) {
        produce Ok(number)
      } else {
        produce failDecode(message: "expected safe Int")
      },
      _ => failDecode(message: "expected safe Int"),
    }
  }
}

function encodeInt(value: Int, depth: Int): Result<Value, EncodeError> {
  return if (depth > 256) {
    produce Err(EncodeError(path: "", message: "schema nesting limit exceeded"))
  } else if (value >= -9007199254740991 && value <= 9007199254740991) {
    produce Ok(JsonInt(value))
  } else {
    produce Err(EncodeError(path: "", message: "expected safe Int"))
  }
}

function decodeFloat(value: Value, depth: Int): Result<Float, DecodeError> {
  return if (depth > 256) {
    produce failDecode(message: "schema nesting limit exceeded")
  } else {
    produce match value {
      JsonFloat(number) => Ok(number),
      JsonInt(number) => Ok(intLib.toFloat(of: number)),
      _ => failDecode(message: "expected finite Float"),
    }
  }
}

function encodeFloat(value: Float, depth: Int): Result<Value, EncodeError> {
  return if (depth > 256) {
    produce Err(EncodeError(path: "", message: "schema nesting limit exceeded"))
  } else {
    produce Ok(JsonFloat(value))
  }
}

function decodeString(value: Value, depth: Int): Result<String, DecodeError> {
  return if (depth > 256) {
    produce failDecode(message: "schema nesting limit exceeded")
  } else {
    produce match value {
      JsonString(text) => Ok(text),
      _ => failDecode(message: "expected String"),
    }
  }
}

function encodeString(value: String, depth: Int): Result<Value, EncodeError> {
  return if (depth > 256) {
    produce Err(EncodeError(path: "", message: "schema nesting limit exceeded"))
  } else {
    produce Ok(JsonString(value))
  }
}

function decodeBool(value: Value, depth: Int): Result<Bool, DecodeError> {
  return if (depth > 256) {
    produce failDecode(message: "schema nesting limit exceeded")
  } else {
    produce match value {
      JsonBool(flag) => Ok(flag),
      _ => failDecode(message: "expected Bool"),
    }
  }
}

function encodeBool(value: Bool, depth: Int): Result<Value, EncodeError> {
  return if (depth > 256) {
    produce Err(EncodeError(path: "", message: "schema nesting limit exceeded"))
  } else {
    produce Ok(JsonBool(value))
  }
}

export let int: Schema<Int> = Schema(decoder: decodeInt, encoder: encodeInt)
export let float: Schema<Float> = Schema(decoder: decodeFloat, encoder: encodeFloat)
export let string: Schema<String> = Schema(decoder: decodeString, encoder: encodeString)
export let bool: Schema<Bool> = Schema(decoder: decodeBool, encoder: encodeBool)

export function decodeError(path: String, message: String): DecodeError {
  return core.makeDecodeError(path: path, message: message)
}

export function required<T>(values: Schema<T>): Field<T> {
  return Field(
    decoder: (input: Option<Value>, depth: Int) => match input {
      None => failDecode(message: "missing field"),
      Some(value) => decodeAt(value: value, using: values, depth: depth),
    },
    encoder: (value: T, depth: Int) => match encodeAt(
      value: value,
      using: values,
      depth: depth,
    ) {
      Ok(encoded) => Ok(Some(encoded)),
      Err(error) => Err(error),
    },
  )
}

export function optional<T>(values: Schema<T>): Field<Option<T>> {
  return Field(
    decoder: (input: Option<Value>, depth: Int) => match input {
      None => Ok(None),
      Some(value) => match decodeAt(value: value, using: values, depth: depth) {
        Ok(decoded) => Ok(Some(decoded)),
        Err(error) => Err(error),
      },
    },
    encoder: (value: Option<T>, depth: Int) => match value {
      None => Ok(None),
      Some(inner) => match encodeAt(value: inner, using: values, depth: depth) {
        Ok(encoded) => Ok(Some(encoded)),
        Err(error) => Err(error),
      },
    },
  )
}

export function nullable<T>(values: Schema<T>): Schema<Option<T>> {
  return Schema(
    decoder: (value: Value, depth: Int) => match value {
      JsonNull => Ok(None),
      _ => match decodeAt(value: value, using: values, depth: depth) {
        Ok(decoded) => Ok(Some(decoded)),
        Err(error) => Err(error),
      },
    },
    encoder: (value: Option<T>, depth: Int) => match value {
      None => Ok(JsonNull),
      Some(inner) => encodeAt(value: inner, using: values, depth: depth),
    },
  )
}

function prependDecodePath(error: DecodeError, segment: String): DecodeError {
  let separator = if (error.path == ""
    || stringLib.slice(of: error.path, from: 0, to: 1) == "[") {
    produce ""
  } else {
    produce "."
  }
  return DecodeError(
    path: segment + separator + error.path,
    message: error.message,
  )
}

function prependEncodePath(error: EncodeError, segment: String): EncodeError {
  let separator = if (error.path == ""
    || stringLib.slice(of: error.path, from: 0, to: 1) == "[") {
    produce ""
  } else {
    produce "."
  }
  return EncodeError(
    path: segment + separator + error.path,
    message: error.message,
  )
}

function decodeListItems<T>(
  rest: List<Value>,
  using: Schema<T>,
  index: Int,
  depth: Int,
): Result<List<T>, DecodeError> {
  return match rest {
    [] => Ok([]),
    [value, ...tail] => match decodeAt(value: value, using: using, depth: depth) {
      Err(error) => Err(prependDecodePath(
        error: error,
        segment: "[" + intLib.toString(of: index) + "]",
      )),
      Ok(decoded) => match decodeListItems(
        rest: tail,
        using: using,
        index: try match index + 1 {
          Ok(next) => Ok(next),
          Err(_) => Err(DecodeError(path: "", message: "list index overflow")),
        },
        depth: depth,
      ) {
        Err(error) => Err(error),
        Ok(decodedTail) => Ok(listLib.prepend(item: decoded, onto: decodedTail)),
      },
    },
  }
}

function encodeListItems<T>(
  rest: List<T>,
  using: Schema<T>,
  index: Int,
  depth: Int,
): Result<List<Value>, EncodeError> {
  return match rest {
    [] => Ok([]),
    [value, ...tail] => match encodeAt(value: value, using: using, depth: depth) {
      Err(error) => Err(prependEncodePath(
        error: error,
        segment: "[" + intLib.toString(of: index) + "]",
      )),
      Ok(encoded) => match encodeListItems(
        rest: tail,
        using: using,
        index: try match index + 1 {
          Ok(next) => Ok(next),
          Err(_) => Err(EncodeError(path: "", message: "list index overflow")),
        },
        depth: depth,
      ) {
        Err(error) => Err(error),
        Ok(encodedTail) => Ok(listLib.prepend(item: encoded, onto: encodedTail)),
      },
    },
  }
}

export function list<T>(of: Schema<T>): Schema<List<T>> {
  return Schema(
    decoder: (value: Value, depth: Int) => match value {
      JsonArray(items) => decodeListItems(rest: items, using: of, index: 0, depth: depth),
      _ => failDecode(message: "expected List"),
    },
    encoder: (values: List<T>, depth: Int) => match encodeListItems(
      rest: values,
      using: of,
      index: 0,
      depth: depth,
    ) {
      Ok(items) => Ok(JsonArray(items)),
      Err(error) => Err(error),
    },
  )
}

function decodeDictEntries<T>(
  rest: List<Entry<String, Value>>,
  using: Schema<T>,
  depth: Int,
): Result<List<Entry<String, T>>, DecodeError> {
  return match rest {
    [] => Ok([]),
    [entry, ...tail] => match decodeAt(value: entry.value, using: using, depth: depth) {
      Err(error) => Err(prependDecodePath(error: error, segment: entry.key)),
      Ok(decoded) => match decodeDictEntries(rest: tail, using: using, depth: depth) {
        Err(error) => Err(error),
        Ok(decodedTail) => Ok(listLib.prepend(
          item: Entry(key: entry.key, value: decoded),
          onto: decodedTail,
        )),
      },
    },
  }
}

function encodeDictEntries<T>(
  rest: List<Entry<String, T>>,
  using: Schema<T>,
  depth: Int,
): Result<List<Entry<String, Value>>, EncodeError> {
  return match rest {
    [] => Ok([]),
    [entry, ...tail] => match encodeAt(value: entry.value, using: using, depth: depth) {
      Err(error) => Err(prependEncodePath(error: error, segment: entry.key)),
      Ok(encoded) => match encodeDictEntries(rest: tail, using: using, depth: depth) {
        Err(error) => Err(error),
        Ok(encodedTail) => Ok(listLib.prepend(
          item: Entry(key: entry.key, value: encoded),
          onto: encodedTail,
        )),
      },
    },
  }
}

export function dict<T>(values: Schema<T>): Schema<Dict<String, T>> {
  return Schema(
    decoder: (value: Value, depth: Int) => match value {
      JsonObject(entries) => match decodeDictEntries(
        rest: dictLib.toList(dict: entries),
        using: values,
        depth: depth,
      ) {
        Ok(decoded) => Ok(dictLib.from(entries: decoded)),
        Err(error) => Err(error),
      },
      _ => failDecode(message: "expected object"),
    },
    encoder: (value: Dict<String, T>, depth: Int) => match encodeDictEntries(
      rest: dictLib.toList(dict: value),
      using: values,
      depth: depth,
    ) {
      Ok(encoded) => Ok(JsonObject(dictLib.from(entries: encoded))),
      Err(error) => Err(error),
    },
  )
}

export function transform<Wire, Decoded>(
  from: Schema<Wire>,
  decode: (input: Wire) => Result<Decoded, DecodeError>,
  encode: (value: Decoded) => Wire,
): Schema<Decoded> {
  return Schema(
    decoder: (value: Value, depth: Int) => match decodeAt(
      value: value,
      using: from,
      depth: depth,
    ) {
      Ok(wire) => decode(input: wire),
      Err(error) => Err(error),
    },
    encoder: (value: Decoded, depth: Int) => encodeAt(
      value: encode(value: value),
      using: from,
      depth: depth,
    ),
  )
}

/// Describe a named single-constructor shape. The checker replaces this call
/// with a specialized use of Schema's private constructor after proving the
/// exact field names and types.
export function shape<T, Fields>(fields: Fields): Schema<T> {
  return match [fields] {
    [] => panic("schema.shape lowering lost its fields"),
    [_, ..._] => panic("schema.shape must be lowered by the checker"),
  }
}

function stringIn(values: List<String>, wanted: String): Option<String> {
  return match values {
    [] => None,
    [value, ...rest] => value == wanted ? Some(value) : stringIn(values: rest, wanted: wanted),
  }
}

function validateShapeEntries(
  rest: List<Entry<String, Value>>,
  allowed: List<String>,
  members: Dict<String, Value>,
): Result<Dict<String, Value>, DecodeError> {
  return match rest {
    [] => Ok(members),
    [entry, ...tail] => match stringIn(values: allowed, wanted: entry.key) {
      Some(_) => validateShapeEntries(rest: tail, allowed: allowed, members: members),
      None => Err(DecodeError(path: entry.key, message: "unknown field")),
    },
  }
}

/// Compiler hook: assemble the decoder and encoder lowered from a checked
/// `schema.shape`. Generated code calls this hook rather than the private
/// `Schema` constructor, which the web module does not export.
function compilerShapeSchema<T>(
  decoder: (value: Value, depth: Int) => Result<T, DecodeError>,
  encoder: (value: T, depth: Int) => Result<Value, EncodeError>,
): Schema<T> {
  return Schema(decoder: decoder, encoder: encoder)
}

/// Compiler hook: validate and expose the members of a checked shape.
function compilerShapeMembers(
  value: Value,
  allowed: List<String>,
): Result<Dict<String, Value>, DecodeError> {
  return match value {
    JsonObject(members) => validateShapeEntries(
      rest: dictLib.toList(dict: members),
      allowed: allowed,
      members: members,
    ),
    _ => failDecode(message: "expected object"),
  }
}

/// Compiler hook: decode one member with its required/optional policy.
function compilerShapeDecodeField<T>(
  members: Dict<String, Value>,
  key: String,
  using: Field<T>,
  depth: Int,
): Result<T, DecodeError> {
  return match using.decoder(value: dictLib.get(dict: members, key: key), depth: depth) {
    Ok(value) => Ok(value),
    Err(error) => Err(prependDecodePath(error: error, segment: key)),
  }
}

/// Compiler hook: encode one member, prepending it to an entry accumulator.
function compilerShapeEncodeField<T>(
  entries: List<Entry<String, Value>>,
  key: String,
  value: T,
  using: Field<T>,
  depth: Int,
): Result<List<Entry<String, Value>>, EncodeError> {
  return match using.encoder(value: value, depth: depth) {
    Err(error) => Err(prependEncodePath(error: error, segment: key)),
    Ok(None) => Ok(entries),
    Ok(Some(encoded)) => Ok(listLib.prepend(
      item: Entry(key: key, value: encoded),
      onto: entries,
    )),
  }
}

/// Compiler hook: preserve declared field order after prepend accumulation.
function compilerShapeObject(
  reversedEntries: List<Entry<String, Value>>,
): Result<Value, EncodeError> {
  return Ok(JsonObject(dictLib.from(entries: listLib.reverse(of: reversedEntries))))
}

/// Execute a schema against an already parsed wire value.
export function decodeValue<T>(value: Value, using: Schema<T>): Result<T, DecodeError> {
  return decodeAt(value: value, using: using, depth: 0)
}

/// Encode a typed value into the closed wire tree.
export function encodeValue<T>(value: T, using: Schema<T>): Result<Value, EncodeError> {
  return encodeAt(value: value, using: using, depth: 0)
}

function decodeAt<T>(
  value: Value,
  using: Schema<T>,
  depth: Int,
): Result<T, DecodeError> {
  if (depth >= 256) {
    return failDecode(message: "schema nesting limit exceeded")
  }
  let next = match depth + 1 {
    Ok(value) => value,
    Err(_) => panic("schema decode depth overflow after bounded check"),
  }
  return using.decoder(value: value, depth: next)
}

function encodeAt<T>(
  value: T,
  using: Schema<T>,
  depth: Int,
): Result<Value, EncodeError> {
  if (depth >= 256) {
    return Err(EncodeError(path: "", message: "schema nesting limit exceeded"))
  }
  let next = match depth + 1 {
    Ok(value) => value,
    Err(_) => panic("schema encode depth overflow after bounded check"),
  }
  return using.encoder(value: value, depth: next)
}
