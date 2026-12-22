// uno:postgres_wire — pure PostgreSQL v3 framing and codecs.
// Transport, scheduling, TLS, and pooling deliberately live above/beside this
// module; no PostgreSQL protocol behavior is implemented in the native runtime.

import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "uno:list"
import "uno:string"

export type WireError = WireError(message: String)

export type Parameter =
  | TextParameter(value: String)
  | NullParameter

export type Field = Field(name: String, typeOid: Int, textFormat: Bool)

export type ErrorField = ErrorField(code: Int, value: String)

export type Notification = Notification(backendPid: Int, channel: String, payload: String)

/// Decode the body of an UnknownMessage with tag 65 (NotificationResponse).
export function parseNotification(body: Bytes): Result<Notification, WireError> {
  let pid = try readI32(body: body, at: 0)
  let channel = try readCString(body: body, at: 4)
  let payload = try readCString(body: body, at: channel.next)
  let _ = try requireLength(body: body, expected: payload.next)
  return Ok(Notification(
    backendPid: pid,
    channel: channel.value,
    payload: payload.value,
  ))
}

export type TransactionStatus =
  | Idle
  | InTransaction
  | FailedTransaction

export type Authentication =
  | AuthenticationOk
  | CleartextPassword
  | Sasl(mechanisms: List<String>)
  | SaslContinue(data: String)
  | SaslFinal(data: String)
  | UnsupportedAuthentication(code: Int, data: Bytes)

export type BackendMessage =
  | AuthenticationRequest(authentication: Authentication)
  | ErrorResponse(fields: List<ErrorField>)
  | NoticeResponse(fields: List<ErrorField>)
  | ParameterStatus(name: String, value: String)
  | BackendKeyData(processId: Int, secretKey: Int)
  | ReadyForQuery(status: TransactionStatus)
  | RowDescription(fields: List<Field>)
  | DataRow(cells: List<Option<Bytes>>)
  | CommandComplete(tag: String)
  | EmptyQueryResponse
  | ParseComplete
  | BindComplete
  | NoData
  | PortalSuspended
  | UnknownMessage(tag: Int, body: Bytes)

export type DecodeStep =
  | NeedMore
  | Decoded(message: BackendMessage, rest: Bytes)
  | DecodeFailed(error: WireError)

let maximumMessageBytes: Int = 67108864

function append(left: Bytes, right: Bytes): Bytes {
  return bytes.concat(left: left, right: right)
}

function add(left: Int, right: Int): Result<Int, WireError> {
  return match left + right {
    Ok(value) => Ok(value),
    Err(_) => Err(WireError(message: "PostgreSQL wire length overflow")),
  }
}

function subtract(left: Int, right: Int): Result<Int, WireError> {
  return match left - right {
    Ok(value) => Ok(value),
    Err(_) => Err(WireError(message: "PostgreSQL wire count underflow")),
  }
}

function requireLength(body: Bytes, expected: Int): Result<Int, WireError> {
  if (bytes.length(of: body) == expected) {
    return Ok(expected)
  }
  return Err(WireError(message: "PostgreSQL message has an invalid body length"))
}

function cstring(value: String): Bytes {
  return append(left: bytes.fromUtf8(of: value), right: bytes.u8(of: 0))
}

function tagged(tag: Int, body: Bytes): Result<Bytes, WireError> {
  let length = try add(left: bytes.length(of: body), right: 4)
  return Ok(append(
    left: bytes.u8(of: tag),
    right: append(left: bytes.i32Be(of: length), right: body),
  ))
}

/// StartupMessage with protocol 3.0 and an explicit user/database.
export function startup(user: String, database: String): Result<Bytes, WireError> {
  let userName = try withoutNul(value: user)
  let databaseName = try withoutNul(value: database)
  let body = append(
    left: bytes.i32Be(of: 196608),
    right: append(
      left: cstring(value: "user"),
      right: append(
        left: cstring(value: userName),
        right: append(
          left: cstring(value: "database"),
          right: append(left: cstring(value: databaseName), right: bytes.u8(of: 0)),
        ),
      ),
    ),
  )
  let length = try add(left: bytes.length(of: body), right: 4)
  return Ok(append(left: bytes.i32Be(of: length), right: body))
}

export function cleartextPassword(password: String): Result<Bytes, WireError> {
  let text = try withoutNul(value: password)
  return tagged(tag: 112, body: cstring(value: text))
}

export function saslInitial(
  mechanism: String,
  clientFirst: String,
): Result<Bytes, WireError> {
  let first = bytes.fromUtf8(of: clientFirst)
  return tagged(
    tag: 112,
    body: append(
      left: cstring(value: mechanism),
      right: append(
        left: bytes.i32Be(of: bytes.length(of: first)),
        right: first,
      ),
    ),
  )
}

export function saslResponse(clientFinal: String): Result<Bytes, WireError> {
  return tagged(tag: 112, body: bytes.fromUtf8(of: clientFinal))
}

export function simpleQuery(sql: String): Result<Bytes, WireError> {
  let text = try withoutNul(value: sql)
  return tagged(tag: 81, body: cstring(value: text))
}

/// SSLRequest: length 8 and request code 80877103 (0x04d2162f). The server
/// answers with one unframed byte, 'S' to begin TLS or 'N' to decline.
export function sslRequest(): Bytes {
  return append(left: bytes.i32Be(of: 8), right: bytes.i32Be(of: 80877103))
}

export function terminate(unused: Int): Result<Bytes, WireError> {
  if (unused != 0) {
    return Err(WireError(message: "postgres_wire.terminate expects sentinel 0"))
  }
  return tagged(tag: 88, body: bytes.empty)
}

/// Unnamed extended-query cycle. Values remain data, never SQL text:
/// Parse + Bind + Describe(portal) + Execute + Sync.
export function query(
  sql: String,
  parameters: List<Parameter>,
): Result<Bytes, WireError> {
  let parse = try parseMessage(name: "", sql: sql)
  let execution = try executionCycle(name: "", parameters: parameters)
  return Ok(append(left: parse, right: execution))
}

/// Create the named server-side statement `name`: Parse + Sync. The server
/// keeps it until `closeStatement` or the end of the session.
export function parseStatement(name: String, sql: String): Result<Bytes, WireError> {
  let statement = try statementName(name: name)
  let parse = try parseMessage(name: statement, sql: sql)
  let sync = try syncMessage()
  return Ok(append(left: parse, right: sync))
}

/// Run a statement created by `parseStatement` without parsing it again:
/// Bind + Describe(portal) + Execute + Sync. Describe is what makes the server
/// report the result columns.
export function executePrepared(
  name: String,
  parameters: List<Parameter>,
): Result<Bytes, WireError> {
  let statement = try statementName(name: name)
  return executionCycle(name: statement, parameters: parameters)
}

/// Drop a named statement: Close('S') + Sync. The server also answers
/// CloseComplete for a name that does not exist.
export function closeStatement(name: String): Result<Bytes, WireError> {
  let statement = try statementName(name: name)
  let closing = try tagged(
    tag: 67,
    body: append(left: bytes.u8(of: 83), right: cstring(value: statement)),
  )
  let sync = try syncMessage()
  return Ok(append(left: closing, right: sync))
}

/// Statement names travel as C strings, and PostgreSQL silently truncates
/// them to 63 bytes, so longer names could collide.
function statementName(name: String): Result<String, WireError> {
  let size = string.utf8ByteLength(of: name)
  if (size < 1 || size > 63) {
    return Err(WireError(message: "PostgreSQL statement name must be 1..63 UTF-8 bytes"))
  }
  return withoutNul(value: name)
}

/// A NUL would end the C string early and let the rest be read as protocol.
function withoutNul(value: String): Result<String, WireError> {
  return if (string.contains(of: value, substring: string.fromCodePoint(of: 0))) {
    produce Err(WireError(message: "PostgreSQL strings must not contain NUL"))
  } else {
    produce Ok(value)
  }
}

function syncMessage(): Result<Bytes, WireError> {
  return tagged(tag: 83, body: bytes.empty)
}

/// Parse with no parameter type hints; the server infers them.
function parseMessage(name: String, sql: String): Result<Bytes, WireError> {
  let text = try withoutNul(value: sql)
  return tagged(
    tag: 80,
    body: append(
      left: cstring(value: name),
      right: append(left: cstring(value: text), right: bytes.i16Be(of: 0)),
    ),
  )
}

/// Bind the statement `name` to the unnamed portal with text parameters and
/// results, then Describe(portal) + Execute + Sync.
function executionCycle(
  name: String,
  parameters: List<Parameter>,
): Result<Bytes, WireError> {
  let count = try list.length(of: parameters) |> mapLength
  if (count > 32767) {
    return Err(WireError(message: "PostgreSQL query has more than 32767 parameters"))
  }
  let encoded = try encodeParameters(parameters: parameters, acc: bytes.empty)
  let bind = try tagged(
    tag: 66,
    body: append(
      left: cstring(value: ""),
      right: append(
        left: cstring(value: name),
        right: append(
          left: bytes.i16Be(of: 0),
          right: append(
            left: bytes.i16Be(of: count),
            right: append(left: encoded, right: bytes.i16Be(of: 0)),
          ),
        ),
      ),
    ),
  )
  let describe = try tagged(
    tag: 68,
    body: append(left: bytes.u8(of: 80), right: bytes.u8(of: 0)),
  )
  let execute = try tagged(
    tag: 69,
    body: append(left: bytes.u8(of: 0), right: bytes.i32Be(of: 0)),
  )
  let sync = try syncMessage()
  return Ok(append(
    left: bind,
    right: append(
      left: describe,
      right: append(left: execute, right: sync),
    ),
  ))
}

function mapLength(value: Result<Int, ArithError>): Result<Int, WireError> {
  return match value {
    Ok(length) => Ok(length),
    Err(_) => Err(WireError(message: "PostgreSQL parameter count overflow")),
  }
}

function encodeParameters(
  parameters: List<Parameter>,
  acc: Bytes,
): Result<Bytes, WireError> {
  return match parameters {
    [] => Ok(acc),
    [parameter, ...rest] => match parameter {
      NullParameter => encodeParameters(
        parameters: rest,
        acc: append(left: acc, right: bytes.i32Be(of: -1)),
      ),
      TextParameter(value) => {
        let data = bytes.fromUtf8(of: value)
        let next = append(
          left: acc,
          right: append(
            left: bytes.i32Be(of: bytes.length(of: data)),
            right: data,
          ),
        )
        produce encodeParameters(parameters: rest, acc: next)
      },
    },
  }
}

export function decode(buffer: Bytes): DecodeStep {
  if (bytes.length(of: buffer) < 5) {
    return NeedMore
  }
  return match readU8(body: buffer, at: 0) {
    Err(error) => DecodeFailed(error: error),
    Ok(tag) => match readI32(body: buffer, at: 1) {
      Err(error) => DecodeFailed(error: error),
      Ok(length) => {
        if (length < 4 || length > maximumMessageBytes) {
          produce DecodeFailed(error: WireError(
            message: "invalid PostgreSQL backend message length",
          ))
        }
        produce match add(left: length, right: 1) {
          Err(error) => DecodeFailed(error: error),
          Ok(total) => if (bytes.length(of: buffer) < total) {
            produce NeedMore
          } else {
            let body = bytes.slice(of: buffer, from: 5, to: total)
            let rest = bytes.slice(
              of: buffer,
              from: total,
              to: bytes.length(of: buffer),
            )
            produce match decodeBody(tag: tag, body: body) {
              Err(error) => DecodeFailed(error: error),
              Ok(message) => Decoded(message: message, rest: rest),
            }
          },
        }
      },
    },
  }
}

function decodeBody(tag: Int, body: Bytes): Result<BackendMessage, WireError> {
  return match tag {
    82 => decodeAuthentication(body: body),
    69 => match decodeErrorFields(body: body, at: 0, acc: []) {
      Ok(fields) => Ok(ErrorResponse(fields: fields)),
      Err(error) => Err(error),
    },
    78 => match decodeErrorFields(body: body, at: 0, acc: []) {
      Ok(fields) => Ok(NoticeResponse(fields: fields)),
      Err(error) => Err(error),
    },
    83 => {
      let name = try readCString(body: body, at: 0)
      let value = try readCString(body: body, at: name.next)
      let _ = try requireLength(body: body, expected: value.next)
      produce Ok(ParameterStatus(name: name.value, value: value.value))
    },
    75 => {
      let _ = try requireLength(body: body, expected: 8)
      produce Ok(BackendKeyData(
        processId: try readI32(body: body, at: 0),
        secretKey: try readI32(body: body, at: 4),
      ))
    },
    90 => {
      let _ = try requireLength(body: body, expected: 1)
      produce match readU8(body: body, at: 0) {
        Ok(73) => Ok(ReadyForQuery(status: Idle)),
        Ok(84) => Ok(ReadyForQuery(status: InTransaction)),
        Ok(69) => Ok(ReadyForQuery(status: FailedTransaction)),
        Ok(_) => Err(WireError(message: "invalid ReadyForQuery status")),
        Err(error) => Err(error),
      }
    },
    84 => match decodeFields(body: body) {
      Ok(fields) => Ok(RowDescription(fields: fields)),
      Err(error) => Err(error),
    },
    68 => match decodeRow(body: body) {
      Ok(cells) => Ok(DataRow(cells: cells)),
      Err(error) => Err(error),
    },
    67 => match readCString(body: body, at: 0) {
      Ok(value) => if (value.next == bytes.length(of: body)) {
        produce Ok(CommandComplete(tag: value.value))
      } else {
        produce Err(WireError(message: "CommandComplete has trailing data"))
      },
      Err(error) => Err(error),
    },
    73 => emptyMessage(body: body, message: EmptyQueryResponse),
    49 => emptyMessage(body: body, message: ParseComplete),
    50 => emptyMessage(body: body, message: BindComplete),
    110 => emptyMessage(body: body, message: NoData),
    115 => emptyMessage(body: body, message: PortalSuspended),
    other => Ok(UnknownMessage(tag: other, body: body)),
  }
}

function emptyMessage(
  body: Bytes,
  message: BackendMessage,
): Result<BackendMessage, WireError> {
  return match requireLength(body: body, expected: 0) {
    Ok(_) => Ok(message),
    Err(error) => Err(error),
  }
}

function decodeAuthentication(body: Bytes): Result<BackendMessage, WireError> {
  let code = try readI32(body, at: 0)
  let data = bytes.slice(of: body, from: 4, to: bytes.length(of: body))
  return match code {
    0 => {
      let _ = try requireLength(body: body, expected: 4)
      produce Ok(AuthenticationRequest(authentication: AuthenticationOk))
    },
    3 => {
      let _ = try requireLength(body: body, expected: 4)
      produce Ok(AuthenticationRequest(authentication: CleartextPassword))
    },
    10 => match decodeStrings(body: data, at: 0, acc: []) {
      Ok(mechanisms) => Ok(AuthenticationRequest(authentication: Sasl(
        mechanisms: mechanisms,
      ))),
      Err(error) => Err(error),
    },
    11 => match bytes.toUtf8(of: data) {
      Some(value) => Ok(AuthenticationRequest(authentication: SaslContinue(
        data: value,
      ))),
      None => Err(WireError(message: "SASLContinue is not UTF-8")),
    },
    12 => match bytes.toUtf8(of: data) {
      Some(value) => Ok(AuthenticationRequest(authentication: SaslFinal(
        data: value,
      ))),
      None => Err(WireError(message: "SASLFinal is not UTF-8")),
    },
    other => Ok(AuthenticationRequest(authentication: UnsupportedAuthentication(
      code: other,
      data: data,
    ))),
  }
}

type CString = CString(value: String, next: Int)

function readCString(body: Bytes, at: Int): Result<CString, WireError> {
  return findCStringEnd(body: body, start: at, cursor: at)
}

function findCStringEnd(
  body: Bytes,
  start: Int,
  cursor: Int,
): Result<CString, WireError> {
  if (cursor >= bytes.length(of: body)) {
    return Err(WireError(message: "unterminated PostgreSQL C string"))
  }
  return match readU8(body, at: cursor) {
    Err(error) => Err(error),
    Ok(0) => match bytes.toUtf8(of: bytes.slice(of: body, from: start, to: cursor)) {
      None => Err(WireError(message: "PostgreSQL string is not UTF-8")),
      Some(value) => match add(left: cursor, right: 1) {
        Ok(next) => Ok(CString(value: value, next: next)),
        Err(error) => Err(error),
      },
    },
    Ok(_) => match add(left: cursor, right: 1) {
      Ok(next) => findCStringEnd(body: body, start: start, cursor: next),
      Err(error) => Err(error),
    },
  }
}

function decodeStrings(
  body: Bytes,
  at: Int,
  acc: List<String>,
): Result<List<String>, WireError> {
  if (at == bytes.length(of: body)) {
    return Ok(list.reverse(of: acc))
  }
  let value = try readCString(body: body, at: at)
  if (value.value == "") {
    return if (value.next == bytes.length(of: body)) {
      produce Ok(list.reverse(of: acc))
    } else {
      produce Err(WireError(message: "empty PostgreSQL string before list terminator"))
    }
  }
  return decodeStrings(
    body: body,
    at: value.next,
    acc: list.prepend(item: value.value, onto: acc),
  )
}

function decodeErrorFields(
  body: Bytes,
  at: Int,
  acc: List<ErrorField>,
): Result<List<ErrorField>, WireError> {
  let code = try readU8(body, at: at)
  if (code == 0) {
    let end = try add(left: at, right: 1)
    return if (end == bytes.length(of: body)) {
      produce Ok(list.reverse(of: acc))
    } else {
      produce Err(WireError(message: "ErrorResponse has trailing data"))
    }
  }
  let start = try add(left: at, right: 1)
  let value = try readCString(body: body, at: start)
  return decodeErrorFields(
    body: body,
    at: value.next,
    acc: list.prepend(item: ErrorField(code: code, value: value.value), onto: acc),
  )
}

function decodeFields(body: Bytes): Result<List<Field>, WireError> {
  let count = try readI16(body, at: 0)
  if (count < 0) {
    return Err(WireError(message: "negative RowDescription field count"))
  }
  return decodeFieldItems(body: body, at: 2, remaining: count, acc: [])
}

function decodeFieldItems(
  body: Bytes,
  at: Int,
  remaining: Int,
  acc: List<Field>,
): Result<List<Field>, WireError> {
  if (remaining == 0) {
    return if (at == bytes.length(of: body)) {
      produce Ok(list.reverse(of: acc))
    } else {
      produce Err(WireError(message: "RowDescription has trailing data"))
    }
  }
  let name = try readCString(body: body, at: at)
  let typeAt = try add(left: name.next, right: 6)
  let typeOid = try readI32(body, at: typeAt)
  let formatAt = try add(left: name.next, right: 16)
  let format = try readI16(body, at: formatAt)
  let next = try add(left: name.next, right: 18)
  let left = try subtract(left: remaining, right: 1)
  return decodeFieldItems(
    body: body,
    at: next,
    remaining: left,
    acc: list.prepend(
      item: Field(name: name.value, typeOid: typeOid, textFormat: format == 0),
      onto: acc,
    ),
  )
}

function decodeRow(body: Bytes): Result<List<Option<Bytes>>, WireError> {
  let count = try readI16(body, at: 0)
  if (count < 0) {
    return Err(WireError(message: "negative DataRow column count"))
  }
  return decodeCells(body: body, at: 2, remaining: count, acc: [])
}

function decodeCells(
  body: Bytes,
  at: Int,
  remaining: Int,
  acc: List<Option<Bytes>>,
): Result<List<Option<Bytes>>, WireError> {
  if (remaining == 0) {
    return if (at == bytes.length(of: body)) {
      produce Ok(list.reverse(of: acc))
    } else {
      produce Err(WireError(message: "DataRow has trailing data"))
    }
  }
  let length = try readI32(body, at: at)
  let dataAt = try add(left: at, right: 4)
  let left = try subtract(left: remaining, right: 1)
  if (length == -1) {
    return decodeCells(
      body: body,
      at: dataAt,
      remaining: left,
      acc: list.prepend(item: None, onto: acc),
    )
  }
  if (length < 0) {
    return Err(WireError(message: "invalid negative DataRow cell length"))
  }
  let end = try add(left: dataAt, right: length)
  if (end > bytes.length(of: body)) {
    return Err(WireError(message: "DataRow cell exceeds message body"))
  }
  return decodeCells(
    body: body,
    at: end,
    remaining: left,
    acc: list.prepend(
      item: Some(bytes.slice(of: body, from: dataAt, to: end)),
      onto: acc,
    ),
  )
}

function readI32(body: Bytes, at: Int): Result<Int, WireError> {
  return match bytes.readI32Be(of: body, at: at) {
    Ok(value) => Ok(value),
    Err(_) => Err(WireError(message: "PostgreSQL i32 is out of bounds")),
  }
}

function readI16(body: Bytes, at: Int): Result<Int, WireError> {
  return match bytes.readI16Be(of: body, at: at) {
    Ok(value) => Ok(value),
    Err(_) => Err(WireError(message: "PostgreSQL i16 is out of bounds")),
  }
}

function readU8(body: Bytes, at: Int): Result<Int, WireError> {
  return match bytes.readU8(of: body, at: at) {
    Ok(value) => Ok(value),
    Err(_) => Err(WireError(message: "PostgreSQL byte is out of bounds")),
  }
}
