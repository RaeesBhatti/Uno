// uno:schema — typed, composable descriptions of validated data.
//
// Schemas are ordinary Uno values. Decoding validates the closed
// json_value.Value tree. Encoding either builds that tree or, for `uno:json`,
// writes the JSON text directly.

import "uno:core" as core
import "uno:dict" as dictLib
import "uno:int" as intLib
import "uno:float" as floatLib
import "uno:json_value" as jsonValue
import "uno:list" as listLib
import "uno:string" as stringLib
import { type DecodeError, DecodeError, type EncodeError, EncodeError } from "uno:core"
import { type Dict, Entry } from "uno:dict"
import { type Value, JsonNull, JsonBool, JsonInt, JsonFloat, JsonString, JsonArray, JsonObject } from "uno:json_value"

/// Why a schema stopped writing JSON text. `NeedsTree` hands the whole document
/// to the tree encoder: it alone reports where output passed the limit, and
/// numbers that JSON cannot represent.
type TextStop =
  | InvalidText(error: EncodeError)
  | NeedsTree

/// A bidirectional description of values of type `T`. `writer` returns the text
/// that `json_value.stringify` would produce for the encoder's tree, and stops
/// before building more than `room` bytes of it.
export type Schema<T> = Schema(
  private decoder: (value: Value, depth: Int) => Result<T, DecodeError>,
  private encoder: (value: T, depth: Int) => Result<Value, EncodeError>,
  private writer: (value: T, depth: Int, room: Int) => Result<String, TextStop>,
)

/// Presence behavior for one named object field. `writer` appends the member to
/// `text`, an object without its closing brace; `opening` is the member's key
/// literal and `following` the same literal after a comma. `room` bounds the
/// closed object.
export type Field<T> = Field(
  private decoder: (value: Option<Value>, depth: Int) => Result<T, DecodeError>,
  private encoder: (value: T, depth: Int) => Result<Option<Value>, EncodeError>,
  private writer: (text: String, key: String, opening: String, following: String, value: T, depth: Int, room: Int) => Result<String, TextStop>,
)

// The output limit of `json_value.stringify`.
let maxJsonBytes: Int = 67108864

function failDecode<T>(message: String): Result<T, DecodeError> {
  return Err(DecodeError(path: "", message: message))
}

/// `room` once `text` is written; negative when it does not fit.
function roomAfter(room: Int, text: String): Int {
  return minus(left: room, right: stringLib.utf8ByteLength(of: text))
}

function minus(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => left,
  }
}

function fitted(text: String, room: Int): Result<String, TextStop> {
  return stringLib.utf8ByteLength(of: text) > room ? Err(NeedsTree) : Ok(text)
}

function failText<T>(message: String): Result<T, TextStop> {
  return Err(InvalidText(error: EncodeError(path: "", message: message)))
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

function writeInt(value: Int, depth: Int, room: Int): Result<String, TextStop> {
  return if (depth > 256) {
    produce failText(message: "schema nesting limit exceeded")
  } else if (value >= -9007199254740991 && value <= 9007199254740991) {
    produce fitted(text: intLib.toString(of: value), room: room)
  } else {
    produce failText(message: "expected safe Int")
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

function writeFloat(value: Float, depth: Int, room: Int): Result<String, TextStop> {
  return if (depth > 256) {
    produce failText(message: "schema nesting limit exceeded")
  } else if (value >= -1.7976931348623157e308 && value <= 1.7976931348623157e308) {
    produce fitted(text: floatLib.toString(of: value), room: room)
  } else {
    produce Err(NeedsTree)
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

function writeString(value: String, depth: Int, room: Int): Result<String, TextStop> {
  return if (depth > 256) {
    produce failText(message: "schema nesting limit exceeded")
  } else {
    produce quotedText(text: value, room: room)
  }
}

function quotedText(text: String, room: Int): Result<String, TextStop> {
  return match jsonValue.quoted(text: text, room: room) {
    Some(literal) => Ok(literal),
    None => Err(NeedsTree),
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

function writeBool(value: Bool, depth: Int, room: Int): Result<String, TextStop> {
  return if (depth > 256) {
    produce failText(message: "schema nesting limit exceeded")
  } else {
    produce fitted(text: value ? "true" : "false", room: room)
  }
}

export let int: Schema<Int> = Schema(decoder: decodeInt, encoder: encodeInt, writer: writeInt)
export let float: Schema<Float> = Schema(decoder: decodeFloat, encoder: encodeFloat, writer: writeFloat)
export let string: Schema<String> = Schema(decoder: decodeString, encoder: encodeString, writer: writeString)
export let bool: Schema<Bool> = Schema(decoder: decodeBool, encoder: encodeBool, writer: writeBool)

/// JSON `true` and `false` as the two domain values they stand for:
/// `schema.flag(whenTrue: EmailVerified, whenFalse: EmailUnverified)`. A value
/// that is neither of them does not encode. Two equal values cannot keep `true`
/// apart from `false`, so such a schema neither decodes nor encodes.
export function flag<T>(whenTrue: T, whenFalse: T): Schema<T> {
  return Schema(
    decoder: (value: Value, depth: Int) => if (whenTrue == whenFalse) {
      produce failDecode(message: equalFlagValues)
    } else {
      produce match decodeBool(value: value, depth: depth) {
        Ok(decoded) => Ok(decoded ? whenTrue : whenFalse),
        Err(error) => Err(error),
      }
    },
    encoder: (value: T, depth: Int) => if (whenTrue == whenFalse) {
      produce Err(EncodeError(path: "", message: equalFlagValues))
    } else if (value == whenTrue) {
      produce encodeBool(value: true, depth: depth)
    } else if (value == whenFalse) {
      produce encodeBool(value: false, depth: depth)
    } else {
      produce Err(EncodeError(path: "", message: unknownFlagValue))
    },
    writer: (value: T, depth: Int, room: Int) => if (whenTrue == whenFalse) {
      produce failText(message: equalFlagValues)
    } else if (value == whenTrue) {
      produce writeBool(value: true, depth: depth, room: room)
    } else if (value == whenFalse) {
      produce writeBool(value: false, depth: depth, room: room)
    } else {
      produce failText(message: unknownFlagValue)
    },
  )
}

let equalFlagValues = "the two flag values are equal"
let unknownFlagValue = "expected one of the two flag values"

export function decodeError(path: String, message: String): DecodeError {
  return core.makeDecodeError(path: path, message: message)
}

function writeMember<T>(
  text: String,
  key: String,
  prefix: String,
  value: T,
  using: Schema<T>,
  depth: Int,
  room: Int,
): Result<String, TextStop> {
  let beforeValue = roomAfter(room: roomAfter(room: room, text: text), text: prefix)
  return match writeAt(
    value: value,
    using: using,
    depth: depth,
    room: minus(left: beforeValue, right: 1),
  ) {
    Ok(member) => Ok(text + (prefix + member)),
    Err(stop) => Err(stoppedInside(stop: stop, segment: key)),
  }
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
    writer: (text: String, key: String, opening: String, following: String, value: T, depth: Int, room: Int) => writeMember(
      text: text,
      key: key,
      prefix: text == "{" ? opening : following,
      value: value,
      using: values,
      depth: depth,
      room: room,
    ),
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
    writer: (text: String, key: String, opening: String, following: String, value: Option<T>, depth: Int, room: Int) => match value {
      None => Ok(text),
      Some(inner) => writeMember(
        text: text,
        key: key,
        prefix: text == "{" ? opening : following,
        value: inner,
        using: values,
        depth: depth,
        room: room,
      ),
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
    writer: (value: Option<T>, depth: Int, room: Int) => match value {
      None => fitted(text: "null", room: room),
      Some(inner) => writeAt(value: inner, using: values, depth: depth, room: room),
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

function stoppedInside(stop: TextStop, segment: String): TextStop {
  return match stop {
    InvalidText(error) => InvalidText(error: prependEncodePath(error: error, segment: segment)),
    NeedsTree => NeedsTree,
  }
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

/// Bytes gathered in one string before the next batch starts. Batches keep long
/// collections linear without a list node for every element.
let batchBytes: Int = 4096

/// Finish a collection whose `batch` follows the full batches in `reversed`.
function closedText(reversed: List<String>, batch: String, close: String): String {
  return match reversed {
    [] => batch + close,
    _ => stringLib.join(
      items: listLib.reverse(of: listLib.prepend(item: batch + close, onto: reversed)),
      separator: "",
    ),
  }
}

/// `room` excludes the closing bracket; it was `batchRoom` when `batch` began.
function writeListItems<T>(
  rest: List<T>,
  using: Schema<T>,
  index: Int,
  depth: Int,
  reversed: List<String>,
  batch: String,
  batchRoom: Int,
  room: Int,
): Result<String, TextStop> {
  return match rest {
    [] => room < 0 ? Err(NeedsTree) : Ok(closedText(reversed: reversed, batch: batch, close: "]")),
    [value, ...tail] => {
      let comma = index == 0 ? "" : ","
      let itemRoom = index == 0 ? room : minus(left: room, right: 1)
      produce match writeAt(value: value, using: using, depth: depth, room: itemRoom) {
        Err(stop) => Err(stoppedInside(
          stop: stop,
          segment: "[" + intLib.toString(of: index) + "]",
        )),
        Ok(text) => {
          let extended = batch + (comma + text)
          let remaining = roomAfter(room: itemRoom, text: text)
          let full = minus(left: batchRoom, right: remaining) >= batchBytes
          let nextIndex = try match index + 1 {
            Ok(next) => Ok(next),
            Err(_) => failText(message: "list index overflow"),
          }
          produce writeListItems(
            rest: tail,
            using: using,
            index: nextIndex,
            depth: depth,
            reversed: full ? listLib.prepend(item: extended, onto: reversed) : reversed,
            batch: full ? "" : extended,
            batchRoom: full ? remaining : batchRoom,
            room: remaining,
          )
        },
      }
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
    writer: (values: List<T>, depth: Int, room: Int) => writeListItems(
      rest: values,
      using: of,
      index: 0,
      depth: depth,
      reversed: [],
      batch: "[",
      batchRoom: minus(left: room, right: 2),
      room: minus(left: room, right: 2),
    ),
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

/// `room` excludes the closing brace; it was `batchRoom` when `batch` began.
function writeDictEntries<T>(
  rest: List<Entry<String, T>>,
  using: Schema<T>,
  depth: Int,
  reversed: List<String>,
  batch: String,
  batchRoom: Int,
  room: Int,
): Result<String, TextStop> {
  return match rest {
    [] => room < 0 ? Err(NeedsTree) : Ok(closedText(reversed: reversed, batch: batch, close: "}")),
    [entry, ...tail] => match writeAt(value: entry.value, using: using, depth: depth, room: room) {
      Err(stop) => Err(stoppedInside(stop: stop, segment: entry.key)),
      Ok(text) => {
        let comma = batch == "{" ? "" : ","
        let keyRoom = roomAfter(room: roomAfter(room: room, text: text), text: comma + ":")
        let key = try quotedText(text: entry.key, room: keyRoom)
        let extended = batch + (comma + key + ":" + text)
        let remaining = roomAfter(room: keyRoom, text: key)
        let full = minus(left: batchRoom, right: remaining) >= batchBytes
        produce writeDictEntries(
          rest: tail,
          using: using,
          depth: depth,
          reversed: full ? listLib.prepend(item: extended, onto: reversed) : reversed,
          batch: full ? "" : extended,
          batchRoom: full ? remaining : batchRoom,
          room: remaining,
        )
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
        Ok(decoded) => match dictLib.from(entries: decoded) {
          Ok(entries) => Ok(entries),
          Err(DuplicateKey) => failDecode(message: "duplicate object key"),
        },
        Err(error) => Err(error),
      },
      _ => failDecode(message: "expected object"),
    },
    encoder: (value: Dict<String, T>, depth: Int) => match encodeDictEntries(
      rest: dictLib.toList(dict: value),
      using: values,
      depth: depth,
    ) {
      Ok(encoded) => encodedObject(entries: encoded),
      Err(error) => Err(error),
    },
    writer: (value: Dict<String, T>, depth: Int, room: Int) => writeDictEntries(
      rest: dictLib.toList(dict: value),
      using: values,
      depth: depth,
      reversed: [],
      batch: "{",
      batchRoom: minus(left: room, right: 2),
      room: minus(left: room, right: 2),
    ),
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
    writer: (value: Decoded, depth: Int, room: Int) => writeAt(
      value: encode(value: value),
      using: from,
      depth: depth,
      room: room,
    ),
  )
}

/// Describe a named single-constructor shape. The checker replaces this call
/// with a specialized use of Schema's private constructor after proving the
/// exact field names and types. Only `fields` names those members, so the
/// schema below, which no checked program reaches, can only reject.
export function shape<T, Fields>(fields: Fields): Schema<T> {
  let reason = "schema.shape was not specialized for " + inspect(fields)
  return Schema(
    decoder: (value: Value, depth: Int) => failDecode(message: reason + ": " + inspect(value) + " at depth " + inspect(depth)),
    encoder: (value: T, depth: Int) => Err(EncodeError(path: "$", message: reason + ": " + inspect(value) + " at depth " + inspect(depth))),
    writer: (value: T, depth: Int, room: Int) => Err(InvalidText(error: EncodeError(
      path: "$", message: reason + ": " + inspect(value) + " at depth " + inspect(depth) + " with room " + inspect(room),
    ))),
  )
}

/// The names after `wanted`, or None when `names` lacks it.
function namesAfter(names: List<String>, wanted: String): Option<List<String>> {
  return match names {
    [] => None,
    [name, ...rest] => name == wanted ? Some(rest) : namesAfter(names: rest, wanted: wanted),
  }
}

/// Check every entry against `allowed`. Members usually arrive in declared
/// order, so `upcoming` resumes behind the previous match and only an
/// out-of-order member searches from the start.
function validateShapeEntries(
  rest: List<Entry<String, Value>>,
  upcoming: List<String>,
  allowed: List<String>,
  members: Dict<String, Value>,
): Result<Dict<String, Value>, DecodeError> {
  return match rest {
    [] => Ok(members),
    [entry, ...tail] => {
      let found = match namesAfter(names: upcoming, wanted: entry.key) {
        Some(names) => Some(names),
        None => namesAfter(names: allowed, wanted: entry.key),
      }
      produce match found {
        Some(names) => validateShapeEntries(rest: tail, upcoming: names, allowed: allowed, members: members),
        None => Err(DecodeError(path: entry.key, message: "unknown field")),
      }
    },
  }
}

/// Compiler hook: assemble the closures lowered from a checked `schema.shape`.
/// Generated code calls this hook rather than the private `Schema` constructor,
/// which the web module does not export.
function compilerShapeTextSchema<T>(
  decoder: (value: Value, depth: Int) => Result<T, DecodeError>,
  encoder: (value: T, depth: Int) => Result<Value, EncodeError>,
  writer: (value: T, depth: Int, room: Int) => Result<String, TextStop>,
): Schema<T> {
  return Schema(
    decoder: decoder,
    encoder: encoder,
    writer: (value: T, depth: Int, room: Int) => shapeText(
      writer: writer,
      value: value,
      depth: depth,
      room: room,
    ),
  )
}

/// Check the room of an empty object, which no member checks. A lowered writer's
/// `try` unwinds here on web, not into its caller's match.
function shapeText<T>(
  writer: (value: T, depth: Int, room: Int) => Result<String, TextStop>,
  value: T,
  depth: Int,
  room: Int,
): Result<String, TextStop> {
  if (room < 2) {
    return Err(NeedsTree)
  }
  return writer(value: value, depth: depth, room: room)
}

/// Compiler hook of compilers that lower no writer, kept so that one can build
/// this library. Its shapes are written from their tree.
function compilerShapeSchema<T>(
  decoder: (value: Value, depth: Int) => Result<T, DecodeError>,
  encoder: (value: T, depth: Int) => Result<Value, EncodeError>,
): Schema<T> {
  return compilerShapeTextSchema(
    decoder: decoder,
    encoder: encoder,
    writer: (value: T, depth: Int, room: Int) => treeText(
      encoded: encodedShape(encoder: encoder, value: value, depth: depth),
      room: room,
    ),
  )
}

/// A lowered encoder's `try` unwinds here on web, not into its caller's match.
function encodedShape<T>(
  encoder: (value: T, depth: Int) => Result<Value, EncodeError>,
  value: T,
  depth: Int,
): Result<Value, EncodeError> {
  return encoder(value: value, depth: depth)
}

function treeText(
  encoded: Result<Value, EncodeError>,
  room: Int,
): Result<String, TextStop> {
  return match encoded {
    Err(error) => Err(InvalidText(error: error)),
    Ok(tree) => match jsonValue.stringify(value: tree) {
      Ok(text) => fitted(text: text, room: room),
      Err(_) => Err(NeedsTree),
    },
  }
}

/// Compiler hook: validate and expose the members of a checked shape.
function compilerShapeMembers(
  value: Value,
  allowed: List<String>,
): Result<Dict<String, Value>, DecodeError> {
  return match value {
    JsonObject(members) => validateShapeEntries(
      rest: dictLib.toList(dict: members),
      upcoming: allowed,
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
  return encodedObject(entries: listLib.reverse(of: reversedEntries))
}

function encodedObject(entries: List<Entry<String, Value>>): Result<Value, EncodeError> {
  return match dictLib.from(entries: entries) {
    Ok(members) => Ok(JsonObject(members)),
    Err(DuplicateKey) => Err(EncodeError(path: "$", message: "duplicate object key")),
  }
}

/// Execute a schema against an already parsed wire value.
export function decodeValue<T>(value: Value, using: Schema<T>): Result<T, DecodeError> {
  return decodeAt(value: value, using: using, depth: 0)
}

/// Encode a typed value into the closed wire tree.
export function encodeValue<T>(value: T, using: Schema<T>): Result<Value, EncodeError> {
  return encodeAt(value: value, using: using, depth: 0)
}

/// Encode a typed value as JSON text, with the bytes and errors of
/// `json_value.stringify` applied to `encodeValue`.
export function encodeJson<T>(value: T, using: Schema<T>): Result<String, EncodeError> {
  return match writeAt(value: value, using: using, depth: 0, room: maxJsonBytes) {
    Ok(text) => Ok(text),
    Err(InvalidText(error)) => Err(error),
    Err(NeedsTree) => encodeJsonTree(value: value, using: using),
  }
}

function encodeJsonTree<T>(value: T, using: Schema<T>): Result<String, EncodeError> {
  return match encodeValue(value: value, using: using) {
    Ok(encoded) => jsonValue.stringify(value: encoded),
    Err(error) => Err(error),
  }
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
    Err(_) => depth,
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
    Err(_) => depth,
  }
  return using.encoder(value: value, depth: next)
}

function writeAt<T>(
  value: T,
  using: Schema<T>,
  depth: Int,
  room: Int,
): Result<String, TextStop> {
  if (depth >= 256) {
    return failText(message: "schema nesting limit exceeded")
  }
  let next = match depth + 1 {
    Ok(value) => value,
    Err(_) => depth,
  }
  return using.writer(value: value, depth: next, room: room)
}
