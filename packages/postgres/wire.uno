// pkg:postgres/wire — pure PostgreSQL v3 framing and codecs.
// Transport, scheduling, TLS, and pooling deliberately live above/beside this
// module; no PostgreSQL protocol behavior is implemented in the native runtime.

import "uno:bytes/builder" as bb
import {
  type =ByteBuilder,
  type =ByteBuilderStep,
  type ByteBuilderError,
  Appended,
  BuilderFailed,
  InvalidCapacity,
  LimitExceeded,
  ValueOutOfRange,
} from "uno:bytes/builder"
import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "uno:list"
import "uno:string"

export type WireError = WireError(message: String)

export type Parameter =
  | TextParameter(value: String)
  | NullParameter

export type BatchStatement = BatchStatement(
  sql: String,
  parameters: List<Parameter>,
)

export type ColumnFormat =
  | TextFormat
  | BinaryFormat

export type Field = Field(name: String, typeOid: Int, format: ColumnFormat)

export type ErrorField = ErrorField(code: Int, value: String)

export type Notification = Notification(backendPid: Int, channel: String, payload: String)

/// Decode the body of an UnknownMessage with tag 65 (NotificationResponse).
export function parseNotification(body: Bytes): Result<Notification, WireError> {
  let pid = try readI32(body: body, at: 0)
  let channel = try readCString(body: body, at: 4)
  let payload = try readCString(body: body, at: channel.next)
  try requireLength(body: body, expected: payload.next)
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

export type DecodeAtStep =
  | NeedMoreAt
  | DecodedAt(message: BackendMessage, nextOffset: Int)
  | DecodeFailedAt(error: WireError)

type =WireBuildStep =
  | WireBuilt(builder: =ByteBuilder)
  | WireBuildFailed(builder: =ByteBuilder, error: WireError)

type ParameterSummary = ParameterSummary(count: Int, byteLength: Int)
type MeasuredBind = MeasuredBind(count: Int, bindLength: Int)

let maximumMessageBytes: Int = 67108864
let maxWireI32: Int = 2147483647
let nulByte: Bytes = bytes.u8(of: 0)
let nulString: String = string.fromCodePoint(of: 0)
let parseTagByte: Bytes = bytes.u8(of: 80)
let bindTagByte: Bytes = bytes.u8(of: 66)
let i16Zero: Bytes = bytes.i16Be(of: 0)
let i32NegOne: Bytes = bytes.i32Be(of: -1)
/// Describe(portal "") + Execute(portal "", max_rows 0).
let describeExecuteUnnamed: Bytes = bytes.fromIntList(of: [
  68, 0, 0, 0, 6, 80, 0,
  69, 0, 0, 0, 9, 0, 0, 0, 0, 0,
])
/// Sync message: tag 'S' (83), length 4.
let syncFrame: Bytes = bytes.fromIntList(of: [83, 0, 0, 0, 4])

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

function requireLength(body: Bytes, expected: Int): Result<void, WireError> {
  if (bytes.length(of: body) == expected) {
    return Ok(void)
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
  let parseLength = try measureParse(name: "", sql: sql)
  let bind = try measureBind(name: "", parameters: parameters)
  let parseTotal = try add(left: 1, right: parseLength)
  let bindTotal = try add(left: 1, right: bind.bindLength)
  let prefix = try add(left: parseTotal, right: bindTotal)
  let totalBytes = try add(left: prefix, right: 22)
  if (totalBytes > bb.maxCapacityBytes) {
    let c1 = appendParseChunks(
      name: "",
      sql: sql,
      parseLength: parseLength,
      reversed: [],
    )
    let c2 = appendExecutionUnnamedChunks(
      name: "",
      parameters: parameters,
      count: bind.count,
      bindLength: bind.bindLength,
      reversed: c1,
    )
    return Ok(bytes.concatAll(chunks: list.reverse(
      of: list.prepend(item: syncFrame, onto: c2),
    )))
  }
  return match createBuilder(maximumBytes: totalBytes) {
    Err(error) => Err(error),
    Ok(=builder) => finishBuild(step: match appendParse(
      builder: builder,
      name: "",
      sql: sql,
    ) {
      WireBuildFailed(=failed, error) => WireBuildFailed(builder: failed, error: error),
      WireBuilt(=afterParse) => match appendExecutionUnnamed(
        builder: afterParse,
        name: "",
        parameters: parameters,
      ) {
        WireBuildFailed(=failed, error) => WireBuildFailed(builder: failed, error: error),
        WireBuilt(=afterExec) => liftStep(step: bb.appendBytes(
          builder: afterExec,
          data: syncFrame,
        )),
      },
    }),
  }
}

/// Pipelined extended-query batch: Parse("") + Bind("", "") + Describe('P', "")
/// + Execute("", 0) for each statement, followed by a single Sync.
/// Returns `Ok(bytes.empty)` for an empty list.
export function queryBatch(
  statements: List<BatchStatement>,
): Result<Bytes, WireError> {
  return match statements {
    [] => Ok(bytes.empty),
    _ => {
      let totalBytes = try measureBatch(statements: statements, totalBytes: 0)
      produce if (totalBytes > bb.maxCapacityBytes) {
        let chunks = try appendBatchChunks(statements: statements, reversed: [])
        produce Ok(bytes.concatAll(chunks: list.reverse(
          of: list.prepend(item: syncFrame, onto: chunks),
        )))
      } else {
        produce match createBuilder(maximumBytes: totalBytes) {
          Err(error) => Err(error),
          Ok(=builder) => finishBuild(step: match appendBatchStatements(
            builder: builder,
            statements: statements,
          ) {
            WireBuildFailed(=failed, error) => WireBuildFailed(builder: failed, error: error),
            WireBuilt(=afterBatch) => liftStep(step: bb.appendBytes(
              builder: afterBatch,
              data: syncFrame,
            )),
          }),
        }
      }
    },
  }
}

/// Create the named server-side statement `name`: Parse + Sync. The server
/// keeps it until `closeStatement` or the end of the session.
export function parseStatement(name: String, sql: String): Result<Bytes, WireError> {
  let statement = try statementName(name: name)
  let parseLength = try measureParse(name: statement, sql: sql)
  let totalBytes = try add(left: parseLength, right: 6)
  if (totalBytes > bb.maxCapacityBytes) {
    let chunks = appendParseChunks(
      name: statement,
      sql: sql,
      parseLength: parseLength,
      reversed: [],
    )
    return Ok(bytes.concatAll(chunks: list.reverse(
      of: list.prepend(item: syncFrame, onto: chunks),
    )))
  }
  return match createBuilder(maximumBytes: totalBytes) {
    Err(error) => Err(error),
    Ok(=builder) => finishBuild(step: match appendParse(
      builder: builder,
      name: statement,
      sql: sql,
    ) {
      WireBuildFailed(=failed, error) => WireBuildFailed(builder: failed, error: error),
      WireBuilt(=afterParse) => liftStep(step: bb.appendBytes(
        builder: afterParse,
        data: syncFrame,
      )),
    }),
  }
}

/// Run a statement created by `parseStatement` without parsing it again:
/// Bind + Describe(portal) + Execute + Sync. Describe is what makes the server
/// report the result columns.
export function executePrepared(
  name: String,
  parameters: List<Parameter>,
): Result<Bytes, WireError> {
  let statement = try statementName(name: name)
  let bind = try measureBind(name: statement, parameters: parameters)
  let bindTotal = try add(left: 1, right: bind.bindLength)
  let totalBytes = try add(left: bindTotal, right: 22)
  if (totalBytes > bb.maxCapacityBytes) {
    let chunks = appendExecutionUnnamedChunks(
      name: statement,
      parameters: parameters,
      count: bind.count,
      bindLength: bind.bindLength,
      reversed: [],
    )
    return Ok(bytes.concatAll(chunks: list.reverse(
      of: list.prepend(item: syncFrame, onto: chunks),
    )))
  }
  return match createBuilder(maximumBytes: totalBytes) {
    Err(error) => Err(error),
    Ok(=builder) => finishBuild(step: match appendExecutionUnnamed(
      builder: builder,
      name: statement,
      parameters: parameters,
    ) {
      WireBuildFailed(=failed, error) => WireBuildFailed(builder: failed, error: error),
      WireBuilt(=afterExec) => liftStep(step: bb.appendBytes(
        builder: afterExec,
        data: syncFrame,
      )),
    }),
  }
}

/// Drop a named statement: Close('S') + Sync. The server also answers
/// CloseComplete for a name that does not exist.
export function closeStatement(name: String): Result<Bytes, WireError> {
  let statement = try statementName(name: name)
  let closing = try tagged(
    tag: 67,
    body: append(left: bytes.u8(of: 83), right: cstring(value: statement)),
  )
  return Ok(append(left: closing, right: syncFrame))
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
  return if (string.contains(of: value, substring: nulString)) {
    produce Err(WireError(message: "PostgreSQL strings must not contain NUL"))
  } else {
    produce Ok(value)
  }
}

function createBuilder(maximumBytes: Int): Result<=ByteBuilder, WireError> {
  return match bb.create(maximumBytes: maximumBytes) {
    Ok(=builder) => Ok(builder),
    Err(error) => Err(mapBuilderError(error: error)),
  }
}

function measureParse(name: String, sql: String): Result<Int, WireError> {
  let checkedSql = try withoutNul(value: sql)
  let nameBytes = string.utf8ByteLength(of: name)
  let sqlBytes = string.utf8ByteLength(of: checkedSql)
  let partial = try add(left: 8, right: nameBytes)
  let length = try add(left: partial, right: sqlBytes)
  if (length > maxWireI32) {
    return Err(WireError(message: "PostgreSQL wire length overflow"))
  }
  return Ok(length)
}

function measureBind(
  name: String,
  parameters: List<Parameter>,
): Result<MeasuredBind, WireError> {
  let summary = try measureParameters(parameters: parameters, count: 0, byteLength: 0)
  let nameBytes = string.utf8ByteLength(of: name)
  let partial = try add(left: 12, right: nameBytes)
  let bindLength = try add(left: partial, right: summary.byteLength)
  if (bindLength > maxWireI32) {
    return Err(WireError(message: "PostgreSQL wire length overflow"))
  }
  return Ok(MeasuredBind(count: summary.count, bindLength: bindLength))
}

function measureBatch(
  statements: List<BatchStatement>,
  totalBytes: Int,
): Result<Int, WireError> {
  return match statements {
    [] => add(left: totalBytes, right: 5),
    [BatchStatement(sql, parameters), ...rest] => {
      let parseLength = try measureParse(name: "", sql: sql)
      let bind = try measureBind(name: "", parameters: parameters)
      let parseTotal = try add(left: 1, right: parseLength)
      let bindTotal = try add(left: 1, right: bind.bindLength)
      let stmtHead = try add(left: parseTotal, right: bindTotal)
      let stmtTotal = try add(left: stmtHead, right: 17)
      let nextTotal = try add(left: totalBytes, right: stmtTotal)
      produce measureBatch(statements: rest, totalBytes: nextTotal)
    },
  }
}

function pushChunk(chunk: Bytes, reversed: List<Bytes>): List<Bytes> {
  return if (bytes.length(of: chunk) == 0) {
    produce reversed
  } else {
    produce list.prepend(item: chunk, onto: reversed)
  }
}

function appendParseChunks(
  name: String,
  sql: String,
  parseLength: Int,
  reversed: List<Bytes>,
): List<Bytes> {
  let r1 = list.prepend(item: parseTagByte, onto: reversed)
  let r2 = list.prepend(item: bytes.i32Be(of: parseLength), onto: r1)
  let r3 = pushChunk(chunk: bytes.fromUtf8(of: name), reversed: r2)
  let r4 = list.prepend(item: nulByte, onto: r3)
  let r5 = pushChunk(chunk: bytes.fromUtf8(of: sql), reversed: r4)
  let r6 = list.prepend(item: nulByte, onto: r5)
  return list.prepend(item: i16Zero, onto: r6)
}

function appendParameterChunks(
  parameters: List<Parameter>,
  reversed: List<Bytes>,
): List<Bytes> {
  return match parameters {
    [] => reversed,
    [parameter, ...rest] => match parameter {
      NullParameter => appendParameterChunks(
        parameters: rest,
        reversed: list.prepend(item: i32NegOne, onto: reversed),
      ),
      TextParameter(value) => {
        let data = bytes.fromUtf8(of: value)
        let withLen = list.prepend(
          item: bytes.i32Be(of: bytes.length(of: data)),
          onto: reversed,
        )
        produce appendParameterChunks(
          parameters: rest,
          reversed: pushChunk(chunk: data, reversed: withLen),
        )
      },
    },
  }
}

function appendExecutionUnnamedChunks(
  name: String,
  parameters: List<Parameter>,
  count: Int,
  bindLength: Int,
  reversed: List<Bytes>,
): List<Bytes> {
  let r1 = list.prepend(item: bindTagByte, onto: reversed)
  let r2 = list.prepend(item: bytes.i32Be(of: bindLength), onto: r1)
  let r3 = list.prepend(item: nulByte, onto: r2)
  let r4 = pushChunk(chunk: bytes.fromUtf8(of: name), reversed: r3)
  let r5 = list.prepend(item: nulByte, onto: r4)
  let r6 = list.prepend(item: i16Zero, onto: r5)
  let r7 = list.prepend(item: bytes.i16Be(of: count), onto: r6)
  let r8 = appendParameterChunks(parameters: parameters, reversed: r7)
  let r9 = list.prepend(item: i16Zero, onto: r8)
  return list.prepend(item: describeExecuteUnnamed, onto: r9)
}

function appendBatchChunks(
  statements: List<BatchStatement>,
  reversed: List<Bytes>,
): Result<List<Bytes>, WireError> {
  return match statements {
    [] => Ok(reversed),
    [BatchStatement(sql, parameters), ...rest] => {
      let parseLength = try measureParse(name: "", sql: sql)
      let bind = try measureBind(name: "", parameters: parameters)
      let r1 = appendParseChunks(
        name: "",
        sql: sql,
        parseLength: parseLength,
        reversed: reversed,
      )
      let r2 = appendExecutionUnnamedChunks(
        name: "",
        parameters: parameters,
        count: bind.count,
        bindLength: bind.bindLength,
        reversed: r1,
      )
      produce appendBatchChunks(statements: rest, reversed: r2)
    },
  }
}

function mapBuilderError(error: ByteBuilderError): WireError {
  return match error {
    InvalidCapacity => WireError(message: "invalid PostgreSQL wire buffer capacity"),
    LimitExceeded => WireError(message: "PostgreSQL wire message exceeds 64 MiB"),
    ValueOutOfRange => WireError(message: "PostgreSQL wire integer out of range"),
  }
}

function liftStep(step: =ByteBuilderStep): =WireBuildStep {
  return match step {
    Appended(=builder) => WireBuilt(builder: builder),
    BuilderFailed(=builder, error) => WireBuildFailed(
      builder: builder,
      error: mapBuilderError(error: error),
    ),
  }
}

function finishBuild(step: =WireBuildStep): Result<Bytes, WireError> {
  return match step {
    WireBuilt(=builder) => Ok(bb.finish(builder: builder)),
    WireBuildFailed(=builder, error) => {
      bb.discard(builder: builder)
      produce Err(error)
    },
  }
}

function pushCString(builder: =ByteBuilder, text: String): =WireBuildStep {
  return match bb.appendUtf8(builder: builder, text: text) {
    BuilderFailed(=failed, error) => WireBuildFailed(
      builder: failed,
      error: mapBuilderError(error: error),
    ),
    Appended(=afterText) => liftStep(step: bb.appendU8(builder: afterText, value: 0)),
  }
}

/// Parse with no parameter type hints; the server infers them.
function appendParse(
  builder: =ByteBuilder,
  name: String,
  sql: String,
): =WireBuildStep {
  return match withoutNul(value: sql) {
    Err(error) => WireBuildFailed(builder: builder, error: error),
    Ok(checkedSql) => {
      let nameBytes = string.utf8ByteLength(of: name)
      let sqlBytes = string.utf8ByteLength(of: checkedSql)
      produce match add(left: 8, right: nameBytes) {
        Err(error) => WireBuildFailed(builder: builder, error: error),
        Ok(partial) => match add(left: partial, right: sqlBytes) {
          Err(error) => WireBuildFailed(builder: builder, error: error),
          Ok(length) => match bb.appendU8(builder: builder, value: 80) {
            BuilderFailed(=failed, error) => WireBuildFailed(
              builder: failed,
              error: mapBuilderError(error: error),
            ),
            Appended(=afterTag) => match bb.appendI32Be(builder: afterTag, value: length) {
              BuilderFailed(=failed, error) => WireBuildFailed(
                builder: failed,
                error: mapBuilderError(error: error),
              ),
              Appended(=afterLen) => match pushCString(builder: afterLen, text: name) {
                WireBuildFailed(=failed, error) => WireBuildFailed(builder: failed, error: error),
                WireBuilt(=afterName) => match pushCString(builder: afterName, text: checkedSql) {
                  WireBuildFailed(=failed, error) => WireBuildFailed(builder: failed, error: error),
                  WireBuilt(=afterSql) => liftStep(step: bb.appendU16Be(builder: afterSql, value: 0)),
                },
              },
            },
          },
        },
      }
    },
  }
}

function measureParameters(
  parameters: List<Parameter>,
  count: Int,
  byteLength: Int,
): Result<ParameterSummary, WireError> {
  return match parameters {
    [] => Ok(ParameterSummary(count: count, byteLength: byteLength)),
    [parameter, ...rest] => {
      let nextCount = try add(left: count, right: 1)
      if (nextCount > 32767) {
        produce Err(WireError(message: "PostgreSQL query has more than 32767 parameters"))
      }
      let extra = try match parameter {
        NullParameter => Ok(4),
        TextParameter(value) => {
          let size = string.utf8ByteLength(of: value)
          produce if (size > 2147483647) {
            produce Err(WireError(message: "PostgreSQL wire length overflow"))
          } else {
            produce add(left: 4, right: size)
          }
        },
      }
      let nextBytes = try add(left: byteLength, right: extra)
      produce measureParameters(
        parameters: rest,
        count: nextCount,
        byteLength: nextBytes,
      )
    },
  }
}

function appendParameters(
  builder: =ByteBuilder,
  parameters: List<Parameter>,
): =WireBuildStep {
  return match parameters {
    [] => WireBuilt(builder: builder),
    [parameter, ...rest] => match parameter {
      NullParameter => match bb.appendI32Be(builder: builder, value: -1) {
        BuilderFailed(=failed, error) => WireBuildFailed(
          builder: failed,
          error: mapBuilderError(error: error),
        ),
        Appended(=next) => appendParameters(builder: next, parameters: rest),
      },
      TextParameter(value) => {
        let size = string.utf8ByteLength(of: value)
        produce match bb.appendI32Be(builder: builder, value: size) {
          BuilderFailed(=failed, error) => WireBuildFailed(
            builder: failed,
            error: mapBuilderError(error: error),
          ),
          Appended(=afterLen) => match bb.appendUtf8(builder: afterLen, text: value) {
            BuilderFailed(=failed, error) => WireBuildFailed(
              builder: failed,
              error: mapBuilderError(error: error),
            ),
            Appended(=afterData) => appendParameters(builder: afterData, parameters: rest),
          },
        }
      },
    },
  }
}

/// Bind the statement `name` to the unnamed portal with text parameters and
/// results, then Describe(portal) + Execute(portal, 0).
function appendExecutionUnnamed(
  builder: =ByteBuilder,
  name: String,
  parameters: List<Parameter>,
): =WireBuildStep {
  return match measureParameters(parameters: parameters, count: 0, byteLength: 0) {
    Err(error) => WireBuildFailed(builder: builder, error: error),
    Ok(summary) => {
      let nameBytes = string.utf8ByteLength(of: name)
      produce match add(left: 12, right: nameBytes) {
        Err(error) => WireBuildFailed(builder: builder, error: error),
        Ok(partial) => match add(left: partial, right: summary.byteLength) {
          Err(error) => WireBuildFailed(builder: builder, error: error),
          Ok(bindLength) => match bb.appendU8(builder: builder, value: 66) {
            BuilderFailed(=failed, error) => WireBuildFailed(
              builder: failed,
              error: mapBuilderError(error: error),
            ),
            Appended(=b1) => match bb.appendI32Be(builder: b1, value: bindLength) {
              BuilderFailed(=failed, error) => WireBuildFailed(
                builder: failed,
                error: mapBuilderError(error: error),
              ),
              Appended(=b2) => match bb.appendU8(builder: b2, value: 0) {
                BuilderFailed(=failed, error) => WireBuildFailed(
                  builder: failed,
                  error: mapBuilderError(error: error),
                ),
                Appended(=b3) => match pushCString(builder: b3, text: name) {
                  WireBuildFailed(=failed, error) => WireBuildFailed(builder: failed, error: error),
                  WireBuilt(=b4) => match bb.appendU16Be(builder: b4, value: 0) {
                    BuilderFailed(=failed, error) => WireBuildFailed(
                      builder: failed,
                      error: mapBuilderError(error: error),
                    ),
                    Appended(=b5) => match bb.appendU16Be(builder: b5, value: summary.count) {
                      BuilderFailed(=failed, error) => WireBuildFailed(
                        builder: failed,
                        error: mapBuilderError(error: error),
                      ),
                      Appended(=b6) => match appendParameters(builder: b6, parameters: parameters) {
                        WireBuildFailed(=failed, error) => WireBuildFailed(builder: failed, error: error),
                        WireBuilt(=b7) => match bb.appendU16Be(builder: b7, value: 0) {
                          BuilderFailed(=failed, error) => WireBuildFailed(
                            builder: failed,
                            error: mapBuilderError(error: error),
                          ),
                          Appended(=b8) => liftStep(step: bb.appendBytes(
                            builder: b8,
                            data: describeExecuteUnnamed,
                          )),
                        },
                      },
                    },
                  },
                },
              },
            },
          },
        },
      }
    },
  }
}

function appendBatchStatements(
  builder: =ByteBuilder,
  statements: List<BatchStatement>,
): =WireBuildStep {
  return match statements {
    [] => WireBuilt(builder: builder),
    [BatchStatement(sql, parameters), ...rest] => match appendParse(
      builder: builder,
      name: "",
      sql: sql,
    ) {
      WireBuildFailed(=failed, error) => WireBuildFailed(builder: failed, error: error),
      WireBuilt(=afterParse) => match appendExecutionUnnamed(
        builder: afterParse,
        name: "",
        parameters: parameters,
      ) {
        WireBuildFailed(=failed, error) => WireBuildFailed(builder: failed, error: error),
        WireBuilt(=afterExec) => appendBatchStatements(
          builder: afterExec,
          statements: rest,
        ),
      },
    },
  }
}

export function decode(buffer: Bytes): DecodeStep {
  return match decodeAt(buffer: buffer, offset: 0) {
    NeedMoreAt => NeedMore,
    DecodeFailedAt(error) => DecodeFailed(error: error),
    DecodedAt(message, nextOffset) => Decoded(
      message: message,
      rest: if (nextOffset == bytes.length(of: buffer)) {
        produce bytes.empty
      } else {
        produce bytes.slice(
          of: buffer,
          from: nextOffset,
          to: bytes.length(of: buffer),
        )
      },
    ),
  }
}

/// Cursor-based backend message decoder. Reads directly from `buffer` starting
/// at `offset` without copying the remaining tail of `buffer`.
export function decodeAt(buffer: Bytes, offset: Int): DecodeAtStep {
  let bufferLength = bytes.length(of: buffer)
  if (offset < 0 || offset > bufferLength) {
    return DecodeFailedAt(error: WireError(message: "invalid PostgreSQL decode offset"))
  }
  return match subtract(left: bufferLength, right: offset) {
    Err(error) => DecodeFailedAt(error: error),
    Ok(available) => if (available < 5) {
      produce NeedMoreAt
    } else {
      produce match readU8(body: buffer, at: offset) {
        Err(error) => DecodeFailedAt(error: error),
        Ok(tag) => match add(left: offset, right: 1) {
          Err(error) => DecodeFailedAt(error: error),
          Ok(lengthAt) => match readI32(body: buffer, at: lengthAt) {
            Err(error) => DecodeFailedAt(error: error),
            Ok(length) => {
              if (length < 4 || length > maximumMessageBytes) {
                produce DecodeFailedAt(error: WireError(
                  message: "invalid PostgreSQL backend message length",
                ))
              }
              produce match add(left: length, right: 1) {
                Err(error) => DecodeFailedAt(error: error),
                Ok(total) => if (available < total) {
                  produce NeedMoreAt
                } else {
                  produce match add(left: offset, right: 5) {
                    Err(error) => DecodeFailedAt(error: error),
                    Ok(bodyStart) => match add(left: offset, right: total) {
                      Err(error) => DecodeFailedAt(error: error),
                      Ok(nextOffset) => match decodeBodyRange(
                        tag: tag,
                        buffer: buffer,
                        start: bodyStart,
                        end: nextOffset,
                      ) {
                        Err(error) => DecodeFailedAt(error: error),
                        Ok(message) => DecodedAt(message: message, nextOffset: nextOffset),
                      },
                    },
                  }
                },
              }
            },
          },
        },
      }
    },
  }
}

function decodeBodyRange(
  tag: Int,
  buffer: Bytes,
  start: Int,
  end: Int,
): Result<BackendMessage, WireError> {
  return match tag {
    82 => decodeAuthentication(
      body: if (start == end) {
        produce bytes.empty
      } else {
        produce bytes.slice(of: buffer, from: start, to: end)
      },
    ),
    69 => match decodeErrorFieldsRange(buffer: buffer, at: start, end: end, acc: []) {
      Ok(fields) => Ok(ErrorResponse(fields: fields)),
      Err(error) => Err(error),
    },
    78 => match decodeErrorFieldsRange(buffer: buffer, at: start, end: end, acc: []) {
      Ok(fields) => Ok(NoticeResponse(fields: fields)),
      Err(error) => Err(error),
    },
    83 => {
      let name = try readCStringRange(buffer: buffer, at: start, end: end)
      let value = try readCStringRange(buffer: buffer, at: name.next, end: end)
      try requireExact(actual: value.next, expected: end)
      produce Ok(ParameterStatus(name: name.value, value: value.value))
    },
    75 => {
      try requireRangeLength(start: start, end: end, expected: 8)
      let secretAt = try add(left: start, right: 4)
      let processId = try readI32(body: buffer, at: start)
      let secretKey = try readI32(body: buffer, at: secretAt)
      produce Ok(BackendKeyData(
        processId: processId,
        secretKey: secretKey,
      ))
    },
    90 => {
      try requireRangeLength(start: start, end: end, expected: 1)
      produce match readU8(body: buffer, at: start) {
        Ok(73) => Ok(ReadyForQuery(status: Idle)),
        Ok(84) => Ok(ReadyForQuery(status: InTransaction)),
        Ok(69) => Ok(ReadyForQuery(status: FailedTransaction)),
        Ok(_) => Err(WireError(message: "invalid ReadyForQuery status")),
        Err(error) => Err(error),
      }
    },
    84 => match decodeFieldsRange(buffer: buffer, start: start, end: end) {
      Ok(fields) => Ok(RowDescription(fields: fields)),
      Err(error) => Err(error),
    },
    68 => match decodeRowRange(buffer: buffer, start: start, end: end) {
      Ok(cells) => Ok(DataRow(cells: cells)),
      Err(error) => Err(error),
    },
    67 => match readCStringRange(buffer: buffer, at: start, end: end) {
      Ok(value) => if (value.next == end) {
        produce Ok(CommandComplete(tag: value.value))
      } else {
        produce Err(WireError(message: "CommandComplete has trailing data"))
      },
      Err(error) => Err(error),
    },
    73 => emptyMessageRange(start: start, end: end, message: EmptyQueryResponse),
    49 => emptyMessageRange(start: start, end: end, message: ParseComplete),
    50 => emptyMessageRange(start: start, end: end, message: BindComplete),
    110 => emptyMessageRange(start: start, end: end, message: NoData),
    115 => emptyMessageRange(start: start, end: end, message: PortalSuspended),
    other => Ok(UnknownMessage(
      tag: other,
      body: if (start == end) {
        produce bytes.empty
      } else {
        produce bytes.slice(of: buffer, from: start, to: end)
      },
    )),
  }
}

function requireExact(actual: Int, expected: Int): Result<void, WireError> {
  if (actual == expected) {
    return Ok(void)
  }
  return Err(WireError(message: "PostgreSQL message has an invalid body length"))
}

function requireRangeLength(
  start: Int,
  end: Int,
  expected: Int,
): Result<void, WireError> {
  let actual = try subtract(left: end, right: start)
  return requireExact(actual: actual, expected: expected)
}

function emptyMessageRange(
  start: Int,
  end: Int,
  message: BackendMessage,
): Result<BackendMessage, WireError> {
  return match requireRangeLength(start: start, end: end, expected: 0) {
    Ok(_) => Ok(message),
    Err(error) => Err(error),
  }
}

function decodeAuthentication(body: Bytes): Result<BackendMessage, WireError> {
  let code = try readI32(body, at: 0)
  let data = bytes.slice(of: body, from: 4, to: bytes.length(of: body))
  return match code {
    0 => {
      try requireLength(body: body, expected: 4)
      produce Ok(AuthenticationRequest(authentication: AuthenticationOk))
    },
    3 => {
      try requireLength(body: body, expected: 4)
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
  return readCStringRange(buffer: body, at: at, end: bytes.length(of: body))
}

function readCStringRange(
  buffer: Bytes,
  at: Int,
  end: Int,
): Result<CString, WireError> {
  if (at >= end) {
    return Err(WireError(message: "unterminated PostgreSQL C string"))
  }
  return match bytes.indexOf(in: buffer, needle: nulByte, from: at) {
    None => Err(WireError(message: "unterminated PostgreSQL C string")),
    Some(cursor) => if (cursor >= end) {
      produce Err(WireError(message: "unterminated PostgreSQL C string"))
    } else {
      let next = try add(left: cursor, right: 1)
      produce if (cursor == at) {
        produce Ok(CString(value: "", next: next))
      } else {
        produce match bytes.toUtf8(of: bytes.slice(of: buffer, from: at, to: cursor)) {
          None => Err(WireError(message: "PostgreSQL string is not UTF-8")),
          Some(value) => Ok(CString(value: value, next: next)),
        }
      }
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

function decodeErrorFieldsRange(
  buffer: Bytes,
  at: Int,
  end: Int,
  acc: List<ErrorField>,
): Result<List<ErrorField>, WireError> {
  let code = try readU8InRange(buffer: buffer, at: at, end: end)
  if (code == 0) {
    let finished = try add(left: at, right: 1)
    return if (finished == end) {
      produce Ok(list.reverse(of: acc))
    } else {
      produce Err(WireError(message: "ErrorResponse has trailing data"))
    }
  }
  let start = try add(left: at, right: 1)
  let value = try readCStringRange(buffer: buffer, at: start, end: end)
  return decodeErrorFieldsRange(
    buffer: buffer,
    at: value.next,
    end: end,
    acc: list.prepend(item: ErrorField(code: code, value: value.value), onto: acc),
  )
}

function decodeFieldsRange(
  buffer: Bytes,
  start: Int,
  end: Int,
): Result<List<Field>, WireError> {
  let count = try readI16InRange(buffer: buffer, at: start, end: end)
  if (count < 0) {
    return Err(WireError(message: "negative RowDescription field count"))
  }
  let first = try add(left: start, right: 2)
  return decodeFieldItemsRange(
    buffer: buffer,
    at: first,
    end: end,
    remaining: count,
    acc: [],
  )
}

function decodeFieldItemsRange(
  buffer: Bytes,
  at: Int,
  end: Int,
  remaining: Int,
  acc: List<Field>,
): Result<List<Field>, WireError> {
  if (remaining == 0) {
    return if (at == end) {
      produce Ok(list.reverse(of: acc))
    } else {
      produce Err(WireError(message: "RowDescription has trailing data"))
    }
  }
  let name = try readCStringRange(buffer: buffer, at: at, end: end)
  let typeAt = try add(left: name.next, right: 6)
  let typeOid = try readI32InRange(buffer: buffer, at: typeAt, end: end)
  let formatAt = try add(left: name.next, right: 16)
  let format = try readI16InRange(buffer: buffer, at: formatAt, end: end)
  let next = try add(left: name.next, right: 18)
  let left = try subtract(left: remaining, right: 1)
  return decodeFieldItemsRange(
    buffer: buffer,
    at: next,
    end: end,
    remaining: left,
    acc: list.prepend(
      item: Field(name: name.value, typeOid: typeOid, format: format == 0 ? TextFormat : BinaryFormat),
      onto: acc,
    ),
  )
}

function decodeRowRange(
  buffer: Bytes,
  start: Int,
  end: Int,
): Result<List<Option<Bytes>>, WireError> {
  let count = try readI16InRange(buffer: buffer, at: start, end: end)
  if (count < 0) {
    return Err(WireError(message: "negative DataRow column count"))
  }
  let first = try add(left: start, right: 2)
  return decodeCellsRange(
    buffer: buffer,
    at: first,
    end: end,
    remaining: count,
    acc: [],
  )
}

function decodeCellsRange(
  buffer: Bytes,
  at: Int,
  end: Int,
  remaining: Int,
  acc: List<Option<Bytes>>,
): Result<List<Option<Bytes>>, WireError> {
  if (remaining == 0) {
    return if (at == end) {
      produce Ok(list.reverse(of: acc))
    } else {
      produce Err(WireError(message: "DataRow has trailing data"))
    }
  }
  let length = try readI32InRange(buffer: buffer, at: at, end: end)
  let dataAt = try add(left: at, right: 4)
  let left = try subtract(left: remaining, right: 1)
  if (length == -1) {
    return decodeCellsRange(
      buffer: buffer,
      at: dataAt,
      end: end,
      remaining: left,
      acc: list.prepend(item: None, onto: acc),
    )
  }
  if (length < 0) {
    return Err(WireError(message: "invalid negative DataRow cell length"))
  }
  let cellEnd = try add(left: dataAt, right: length)
  if (cellEnd > end) {
    return Err(WireError(message: "DataRow cell exceeds message body"))
  }
  let cell = if (length == 0) {
    produce bytes.empty
  } else {
    produce bytes.slice(of: buffer, from: dataAt, to: cellEnd)
  }
  return decodeCellsRange(
    buffer: buffer,
    at: cellEnd,
    end: end,
    remaining: left,
    acc: list.prepend(item: Some(cell), onto: acc),
  )
}

function readI32InRange(buffer: Bytes, at: Int, end: Int): Result<Int, WireError> {
  let needed = try add(left: at, right: 4)
  if (needed > end) {
    return Err(WireError(message: "PostgreSQL i32 is out of bounds"))
  }
  return readI32(body: buffer, at: at)
}

function readI16InRange(buffer: Bytes, at: Int, end: Int): Result<Int, WireError> {
  let needed = try add(left: at, right: 2)
  if (needed > end) {
    return Err(WireError(message: "PostgreSQL i16 is out of bounds"))
  }
  return readI16(body: buffer, at: at)
}

function readU8InRange(buffer: Bytes, at: Int, end: Int): Result<Int, WireError> {
  if (at >= end) {
    return Err(WireError(message: "PostgreSQL byte is out of bounds"))
  }
  return readU8(body: buffer, at: at)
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
