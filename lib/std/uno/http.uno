// uno:http — bounded, incremental HTTP/1.1 request/response codec.
//
// This module owns wire parsing only. Sockets, TLS, routing, and application
// state remain separate. Bodies stay as Bytes so binary uploads do not pass
// through UTF-8 strings or incur whole-buffer conversions.

import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "uno:int"
import "uno:list"
import "uno:string"
import "uno:url"
import { RequestTarget } from "uno:url"

export type Method =
  | Get
  | Post
  | Put
  | Delete
  | Head
  | Options
  | Patch
  | Connect
  | Trace
  | CustomMethod(name: String)

export type Version = | Http10 | Http11

/// Parsed header names are normalized to lowercase ASCII.
/// Header construction is deliberately opaque. Requests expose parsed
/// headers for lookup, while responses can only receive values validated by
/// `header`; callers cannot forge framing headers or inject invalid names.
export type Header = Header(private name: String, private value: String)

export type Request = Request(
  method: Method,
  version: Version,
  path: String,
  query: String,
  headers: List<Header>,
  body: Bytes,
  host: Option<String>,
)

/// Response framing is derived from this value. Callers cannot supply a
/// second Content-Length or Transfer-Encoding framing source.
export type Response = Response(
  private status: Int,
  private reason: String,
  private headers: List<Header>,
  private body: Bytes,
)

export type ConnectionPolicy = | Close | KeepAlive

export type HttpError = HttpError(message: String)

/// Framing for a body transferred out of the bounded request parser. A fixed
/// body carries the exact unread byte count; a chunked body is decoded by the
/// streaming consumer under its own payload bound.
export type StreamingBody =
  | ContentLengthBody(remainingBodyBytes: Int)
  | ChunkedBody

export type Feed =
  | NeedMore
  | RequestReady(request: Request, rest: Bytes)
  /// Headers for a request whose declared body exceeds the ordinary in-memory
  /// limit. `request.body` is the bounded prefix already received,
  /// `remainingBodyBytes` must be consumed from the connection, and `rest` is
  /// non-empty only when a caller supplied the complete oversized request in
  /// one buffer. Servers can hand this shape to a streaming or spooling sink
  /// without first allocating the complete body in Uno's heap.
  | StreamingRequestReady(
    request: Request,
    framing: StreamingBody,
    rest: Bytes,
  )
  | Rejected(error: HttpError)

export let maximumHeaderBytes: Int = 8192
export let maximumBodyBytes: Int = 1048576

let crlf: String = "\u{D}\n"
let headerTerminator: Bytes = bytes.fromUtf8(of: "\u{D}\n\u{D}\n")
let crlfBytes: Bytes = bytes.fromUtf8(of: crlf)
let colonBytes: Bytes = bytes.fromUtf8(of: ":")
let forbiddenHeaderOctets: List<Bytes> = [
  bytes.fromIntList(of: [0]), bytes.fromIntList(of: [1]), bytes.fromIntList(of: [2]),
  bytes.fromIntList(of: [3]), bytes.fromIntList(of: [4]), bytes.fromIntList(of: [5]),
  bytes.fromIntList(of: [6]), bytes.fromIntList(of: [7]), bytes.fromIntList(of: [8]),
  bytes.fromIntList(of: [11]), bytes.fromIntList(of: [12]), bytes.fromIntList(of: [14]),
  bytes.fromIntList(of: [15]), bytes.fromIntList(of: [16]), bytes.fromIntList(of: [17]),
  bytes.fromIntList(of: [18]), bytes.fromIntList(of: [19]), bytes.fromIntList(of: [20]),
  bytes.fromIntList(of: [21]), bytes.fromIntList(of: [22]), bytes.fromIntList(of: [23]),
  bytes.fromIntList(of: [24]), bytes.fromIntList(of: [25]), bytes.fromIntList(of: [26]),
  bytes.fromIntList(of: [27]), bytes.fromIntList(of: [28]), bytes.fromIntList(of: [29]),
  bytes.fromIntList(of: [30]), bytes.fromIntList(of: [31]), bytes.fromIntList(of: [127]),
]

type ParsedHead = ParsedHead(
  method: Method,
  version: Version,
  target: String,
  headers: List<Header>,
  framing: StreamingBody,
  host: Option<String>,
)

type Token = Token(value: String, next: Int)

/// Incrementally parses at most one request. The unconsumed tail is returned
/// explicitly, allowing pipelining without hidden connection buffers.
export function feed(buffer: Bytes): Feed {
  return match findHeaderEnd(buffer: buffer) {
    None => if (bytes.length(of: buffer) > maximumHeaderBytes) {
      produce Rejected(error: HttpError(message: "HTTP header block exceeds 8192 bytes"))
    } else {
      produce NeedMore
    },
    Some(headerAt) => match checkedAdd(left: headerAt, right: 4) {
      Err(error) => Rejected(error: error),
      Ok(bodyAt) => if (bodyAt > maximumHeaderBytes) {
        produce Rejected(error: HttpError(message: "HTTP header block exceeds 8192 bytes"))
      } else {
        produce feedHead(buffer: buffer, headerAt: headerAt, bodyAt: bodyAt)
      },
    },
  }
}

function feedHead(buffer: Bytes, headerAt: Int, bodyAt: Int): Feed {
  let headerBytes = bytes.slice(of: buffer, from: 0, to: headerAt)
  return match validateHeaderOctets(value: headerBytes) {
    Err(error) => Rejected(error: error),
    Ok(head) => match parseHead(head: head, encoded: headerBytes) {
      Err(error) => Rejected(error: error),
      Ok(parsed) => match parsed.framing {
        ChunkedBody => finishChunkedStreamingRequest(
          buffer: buffer,
          parsed: parsed,
          bodyAt: bodyAt,
        ),
        ContentLengthBody(contentLength) => if (contentLength > maximumBodyBytes) {
          produce finishStreamingRequest(
            buffer: buffer,
            parsed: parsed,
            bodyAt: bodyAt,
            contentLength: contentLength,
          )
        } else {
          produce match checkedAdd(left: bodyAt, right: contentLength) {
            Err(error) => Rejected(error: error),
            Ok(messageEnd) => if (bytes.length(of: buffer) < messageEnd) {
              produce NeedMore
            } else {
              produce finishRequest(buffer: buffer, parsed: parsed, bodyAt: bodyAt, messageEnd: messageEnd)
            },
          }
        },
      },
    },
  }
}

function finishStreamingRequest(
  buffer: Bytes,
  parsed: ParsedHead,
  bodyAt: Int,
  contentLength: Int,
): Feed {
  return match bytes.length(of: buffer) - bodyAt {
    Err(_) => Rejected(error: HttpError(message: "HTTP body prefix underflow")),
    Ok(available) => {
      let prefixLength = if (available < contentLength) {
        produce available
      } else {
        produce contentLength
      }
      produce match checkedAdd(left: bodyAt, right: prefixLength) {
        Err(error) => Rejected(error: error),
        Ok(messageEnd) => match contentLength - prefixLength {
          Err(_) => Rejected(error: HttpError(message: "HTTP body remainder underflow")),
          Ok(remaining) => match requestFromParsed(
            parsed: parsed,
            body: bytes.slice(of: buffer, from: bodyAt, to: messageEnd),
          ) {
            Err(error) => Rejected(error: error),
            Ok(request) => StreamingRequestReady(
              request: request,
              framing: ContentLengthBody(remainingBodyBytes: remaining),
              rest: if (remaining == 0) {
                produce bytes.slice(of: buffer, from: messageEnd, to: bytes.length(of: buffer))
              } else {
                produce bytes.empty
              },
            ),
          },
        },
      }
    },
  }
}

function finishChunkedStreamingRequest(
  buffer: Bytes,
  parsed: ParsedHead,
  bodyAt: Int,
): Feed {
  return match requestFromParsed(
    parsed: parsed,
    // Chunk framing is preserved for the streaming consumer; it cannot be
    // split from pipelined bytes until the terminating chunk is decoded.
    body: bytes.slice(of: buffer, from: bodyAt, to: bytes.length(of: buffer)),
  ) {
    Err(error) => Rejected(error: error),
    Ok(request) => StreamingRequestReady(
      request: request,
      framing: ChunkedBody,
      rest: bytes.empty,
    ),
  }
}

function finishRequest(buffer: Bytes, parsed: ParsedHead, bodyAt: Int, messageEnd: Int): Feed {
  return match requestFromParsed(
    parsed: parsed,
    body: bytes.slice(of: buffer, from: bodyAt, to: messageEnd),
  ) {
    Err(error) => Rejected(error: error),
    Ok(request) => RequestReady(
      request: request,
      rest: bytes.slice(of: buffer, from: messageEnd, to: bytes.length(of: buffer)),
    ),
  }
}

function requestFromParsed(
  parsed: ParsedHead,
  body: Bytes,
): Result<Request, HttpError> {
  let target = match canonicalOriginForm(target: parsed.target) {
    Some(simple) => Ok(simple),
    None => match url.parseRequestTarget(target: parsed.target) {
      Err(error) => Err(HttpError(message: "invalid HTTP request-target: " + inspect(error))),
      Ok(parsedTarget) => Ok(parsedTarget),
    },
  }
  return match target {
    Err(error) => Err(error),
    Ok(RequestTarget(path: path, query: query)) => Ok(Request(
      method: parsed.method,
      version: parsed.version,
      path: path,
      query: query,
      headers: parsed.headers,
      body: body,
      host: parsed.host,
    )),
  }
}

type TargetScan =
  | ScanPath(segmentLength: Int, segmentDots: Int)
  | ScanQuery(queryAt: Int)

/// Origin-form targets that WHATWG URL parsing returns unchanged: `/` then
/// unreserved or sub-delimiter path bytes with no dot segments, and an
/// optional query of the same bytes. Anything else (percent-encoding, `//`,
/// `\`, dot segments, non-ASCII, `?` or `'` in the query) takes the full
/// URL parser.
function canonicalOriginForm(target: String): Option<RequestTarget> {
  let encoded = bytes.fromUtf8(of: target)
  let length = bytes.length(of: encoded)
  let first = match bytes.readU8(of: encoded, at: 0) | Ok(byte) => byte | Err(_) => 0
  let second = match bytes.readU8(of: encoded, at: 1) | Ok(byte) => byte | Err(_) => 0
  if (first != 47 || second == 47) {
    return None
  }
  return match scanOriginForm(
    encoded: encoded,
    at: 1,
    length: length,
    scan: ScanPath(segmentLength: 0, segmentDots: 0),
  ) {
    None => None,
    Some(ScanPath(_, _)) => Some(RequestTarget(path: target, query: "")),
    Some(ScanQuery(queryAt)) => match queryAt + 1 {
      Err(_) => None,
      Ok(queryStart) => Some(RequestTarget(
        path: string.slice(of: target, from: 0, to: queryAt),
        query: string.slice(of: target, from: queryStart, to: length),
      )),
    },
  }
}

function scanOriginForm(
  encoded: Bytes,
  at: Int,
  length: Int,
  scan: TargetScan,
): Option<TargetScan> {
  if (at == length) {
    return match scan {
      ScanPath(segmentLength, segmentDots) => if (dotSegment(length: segmentLength, dots: segmentDots)) {
        produce None
      } else {
        produce Some(scan)
      },
      ScanQuery(_) => Some(scan),
    }
  }
  let byte = match bytes.readU8(of: encoded, at: at) | Ok(value) => value | Err(_) => 0
  let next = match at + 1 | Ok(value) => value | Err(_) => length
  return match scan {
    ScanQuery(_) => if (canonicalTargetByte(byte: byte)) {
      produce scanOriginForm(encoded: encoded, at: next, length: length, scan: scan)
    } else {
      produce None
    },
    ScanPath(segmentLength, segmentDots) => if (byte == 47 || byte == 63) {
      produce if (dotSegment(length: segmentLength, dots: segmentDots)) {
        produce None
      } else if (byte == 63) {
        produce scanOriginForm(encoded: encoded, at: next, length: length, scan: ScanQuery(queryAt: at))
      } else {
        produce scanOriginForm(
          encoded: encoded, at: next, length: length,
          scan: ScanPath(segmentLength: 0, segmentDots: 0),
        )
      }
    } else if (canonicalTargetByte(byte: byte)) {
      produce scanOriginForm(
        encoded: encoded, at: next, length: length,
        scan: ScanPath(
          segmentLength: match segmentLength + 1 | Ok(value) => value | Err(_) => segmentLength,
          segmentDots: if (byte == 46) {
            produce match segmentDots + 1 | Ok(value) => value | Err(_) => segmentDots
          } else {
            produce segmentDots
          },
        ),
      )
    } else {
      produce None
    },
  }
}

/// Some(length) when a path segment is `.` or `..`.
function dotSegment(length: Int, dots: Int): Option<Int> {
  return length == dots && (length == 1 || length == 2) ? Some(length) : None
}

/// Some(byte) for ALPHA DIGIT - . _ ~ ! $ & ( ) * + , ; = : @ /
function canonicalTargetByte(byte: Int): Option<Int> {
  return (byte >= 97 && byte <= 122) || (byte >= 65 && byte <= 90)
    || (byte >= 48 && byte <= 57)
    || byte == 45 || byte == 46 || byte == 95 || byte == 126 || byte == 33
    || byte == 36 || byte == 38 || byte == 40 || byte == 41 || byte == 42
    || byte == 43 || byte == 44 || byte == 59 || byte == 61 || byte == 58
    || byte == 64 || byte == 47 ? Some(byte) : None
}

/// Looks up a normalized header name. Duplicate security-sensitive headers
/// are rejected during parsing, so the first value is authoritative.
export function getHeader(headers: List<Header>, name: String): Option<String> {
  let normalized = match asciiLower(text: name) {
    Ok(value) => value,
    Err(_) => name,
  }
  return getHeaderFrom(headers: headers, name: normalized)
}

/// Looks up a header only when it occurs at most once. Use this for headers
/// whose ambiguity changes authentication, routing, or protocol negotiation.
/// HTTP permits repeated fields in general, so the codec does not reject all
/// duplicates while parsing.
export function getSingleHeader(
  headers: List<Header>,
  name: String,
): Result<Option<String>, HttpError> {
  let normalized = try asciiLower(text: name)
  return singleHeader(headers: headers, name: normalized)
}

/// Derives persistence from the request version and Connection tokens.
export function connectionPolicy(request: Request): Result<ConnectionPolicy, HttpError> {
  let Request(
    method: _, version: version, path: _, query: _, headers: headers,
    body: _, host: _,
  ) = request
  let value = getHeader(headers: headers, name: "connection")
  let close = try headerHasToken(value: value, token: "close")
  let keepAlive = try headerHasToken(value: value, token: "keep-alive")
  return match version {
    Http11 => if (close) { produce Ok(Close) } else { produce Ok(KeepAlive) },
    Http10 => if (keepAlive) { produce Ok(KeepAlive) } else { produce Ok(Close) },
  }
}

export function header(name: String, value: String): Result<Header, HttpError> {
  let normalized = try validateAndNormalizeName(name: name)
  try validateHeaderValue(value: value)
  if (normalized == "content-length" || normalized == "transfer-encoding" || normalized == "connection") {
    return Err(HttpError(message: "HTTP framing header is managed by the codec: " + normalized))
  }
  return Ok(Header(name: normalized, value: value))
}

/// Serialize explicitly constructed end-to-end headers for a native origin
/// request. Host and hop-by-hop/framing fields are owned by the URL and HTTP
/// transport, so callers cannot create two disagreeing sources of truth.
export function formatOriginRequestHeaders(
  headers: List<Header>,
): Result<String, HttpError> {
  return formatOriginRequestHeadersFrom(headers: headers, acc: "", size: 0)
}

function formatOriginRequestHeadersFrom(
  headers: List<Header>,
  acc: String,
  size: Int,
): Result<String, HttpError> {
  return match headers {
    [] => Ok(acc),
    [Header(name, value), ...rest] => {
      if (name == "host" || name == "expect" || name == "proxy-connection"
        || name == "keep-alive" || name == "te" || name == "trailer"
        || name == "upgrade") {
        produce Err(HttpError(message: "HTTP transport owns request header: " + name))
      } else {
        let line = name + ": " + value + "\n"
        let nextSize = try checkedAdd(left: size, right: string.utf8ByteLength(of: line))
        if (nextSize > 65536) {
          produce Err(HttpError(message: "serialized request headers exceed 65536 bytes"))
        } else {
          produce formatOriginRequestHeadersFrom(
            headers: rest,
            acc: acc + line,
            size: nextSize,
          )
        }
      }
    },
  }
}

export function response(
  status: Int,
  reason: String,
  headers: List<Header>,
  body: Bytes,
): Result<Response, HttpError> {
  if (status < 100 || status > 999) {
    return Err(HttpError(message: "HTTP status must be between 100 and 999"))
  }
  try validateReason(reason: reason)
  return Ok(Response(status: status, reason: reason, headers: headers, body: body))
}

export function textResponse(
  status: Int,
  reason: String,
  contentType: String,
  body: String,
): Result<Response, HttpError> {
  let contentTypeHeader = try header(name: "content-type", value: contentType)
  return response(
    status: status,
    reason: reason,
    headers: [contentTypeHeader],
    body: bytes.fromUtf8(of: body),
  )
}

export function formatResponse(
  response: Response,
  connection: ConnectionPolicy,
  date: String,
): Result<Bytes, HttpError> {
  let head = try formatResponseHead(response: response, connection: connection, date: date)
  return Ok(bytes.concat(left: head, right: response.body))
}

/// HEAD uses the GET representation's Content-Length while omitting its body.
/// Keeping this in the codec prevents servers from accidentally reporting a
/// zero-length representation or sending bytes forbidden by RFC semantics.
export function formatHeadResponse(
  response: Response,
  connection: ConnectionPolicy,
  date: String,
): Result<Bytes, HttpError> {
  return formatResponseHead(response: response, connection: connection, date: date)
}

/// Body length of the GET representation, which a HEAD response announces
/// without sending.
export function bodyLength(of: Response): Int {
  return bytes.length(of: of.body)
}

function formatResponseHead(
  response: Response,
  connection: ConnectionPolicy,
  date: String,
): Result<Bytes, HttpError> {
  let Response(status: status, reason: reason, headers: headers, body: body) = response
  try validateHeaderValue(value: date)
  let connectionValue = match connection | Close => "close" | KeepAlive => "keep-alive"
  let start = "HTTP/1.1 " + int.toString(of: status) + " " + reason + crlf +
    "Date: " + date + crlf +
    "Connection: " + connectionValue + crlf +
    "Content-Length: " + int.toString(of: bytes.length(of: body)) + crlf
  let head = try formatHeaders(headers: headers, acc: start)
  return Ok(bytes.fromUtf8(of: head + crlf))
}

/// Format a response whose body is streamed until the connection closes.
/// Upstream framing and hop-by-hop headers are removed in Uno; the native TLS
/// transport receives only the resulting opaque head bytes.
export function formatCloseDelimitedResponseHead(
  status: Int,
  reason: String,
  upstreamHeaderBlock: String,
): Result<Bytes, HttpError> {
  if (status < 100 || status > 999) {
    return Err(HttpError(message: "HTTP status must be between 100 and 999"))
  }
  try validateReason(reason: reason)
  let parsed = try parseHeaderBlock(
    encoded: bytes.fromUtf8(of: upstreamHeaderBlock),
    from: 0,
    acc: [],
  )
  let headers = forwardCloseDelimitedHeaders(headers: parsed, acc: [])
  let start = "HTTP/1.1 " + int.toString(of: status) + " " + reason + crlf +
    "Connection: close" + crlf
  let head = try formatHeaders(headers: headers, acc: start)
  return Ok(bytes.fromUtf8(of: head + crlf))
}

function forwardCloseDelimitedHeaders(
  headers: List<Header>,
  acc: List<Header>,
): List<Header> {
  return match headers {
    [] => acc,
    [Header(name, value), ...rest] => if (name == "connection"
      || name == "keep-alive" || name == "proxy-connection"
      || name == "transfer-encoding" || name == "content-length"
      || name == "te" || name == "trailer" || name == "upgrade") {
      produce forwardCloseDelimitedHeaders(headers: rest, acc: acc)
    } else {
      produce forwardCloseDelimitedHeaders(
        headers: rest,
        acc: list.append(item: Header(name: name, value: value), onto: acc),
      )
    },
  }
}

/// Formats the only response shape that transfers a connection to another
/// protocol. The status and Connection semantics cannot disagree with the
/// server state transition.
export function formatSwitchingProtocols(
  headers: List<Header>,
  date: String,
): Result<Bytes, HttpError> {
  try validateHeaderValue(value: date)
  return match getHeader(headers: headers, name: "upgrade") {
    None => Err(HttpError(message: "101 response requires an Upgrade header")),
    Some("") => Err(HttpError(message: "101 Upgrade header must not be empty")),
    Some(_) => {
      let start = "HTTP/1.1 101 Switching Protocols" + crlf +
        "Date: " + date + crlf + "Connection: Upgrade" + crlf
      let head = try formatHeaders(headers: headers, acc: start)
      produce Ok(bytes.fromUtf8(of: head + crlf))
    },
  }
}

// `head` is validated ASCII, so its byte offsets in `encoded` are also its
// character offsets.
function parseHead(head: String, encoded: Bytes): Result<ParsedHead, HttpError> {
  let lineAt = bytes.indexOf(in: encoded, needle: crlfBytes, from: 0)
  let line = match lineAt {
    None => head,
    Some(at) => string.slice(of: head, from: 0, to: at),
  }
  let lineParts = try parseRequestLine(line: line)
  let headers = match lineAt {
    None => [],
    Some(at) => try parseHeaderBlock(
      encoded: encoded,
      from: try checkedAdd(left: at, right: 2),
      acc: [],
    ),
  }
  let framing = try requestFraming(headers: headers, version: lineParts.version)
  let host = try singleHeader(headers: headers, name: "host")
  try requireHost(version: lineParts.version, host: host)
  return Ok(ParsedHead(
    method: lineParts.method,
    version: lineParts.version,
    target: lineParts.target,
    headers: headers,
    framing: framing,
    host: host,
  ))
}

type LineParts = LineParts(method: Method, target: String, version: Version)

function parseRequestLine(line: String): Result<LineParts, HttpError> {
  let first = try takeToken(text: line, at: 0)
  let secondAt = try skipSpaces(text: line, at: first.next)
  let second = try takeToken(text: line, at: secondAt)
  let thirdAt = try skipSpaces(text: line, at: second.next)
  let third = try takeToken(text: line, at: thirdAt)
  let end = try skipSpaces(text: line, at: third.next)
  if (end != string.length(of: line)) {
    return Err(HttpError(message: "malformed HTTP request line"))
  }
  let method = match first.value {
    "GET" => Get,
    "POST" => Post,
    "PUT" => Put,
    "DELETE" => Delete,
    "HEAD" => Head,
    "OPTIONS" => Options,
    "PATCH" => Patch,
    "CONNECT" => Connect,
    "TRACE" => Trace,
    other => CustomMethod(name: other),
  }
  let version = try parseVersion(value: third.value)
  return Ok(LineParts(method: method, target: second.value, version: version))
}

// Lines and fields are split at ASCII CR LF and ':', which are always UTF-8
// sequence boundaries, so every slice decodes even for non-ASCII values.
function parseHeaderBlock(
  encoded: Bytes,
  from: Int,
  acc: List<Header>,
): Result<List<Header>, HttpError> {
  let length = bytes.length(of: encoded)
  if (from == length) {
    return Ok(acc)
  }
  let lineAt = bytes.indexOf(in: encoded, needle: crlfBytes, from: from)
  let end = match lineAt | None => length | Some(at) => at
  if (end == from) {
    return Err(HttpError(message: "malformed or obsolete-folded HTTP header"))
  }
  let first = try readByte(buffer: encoded, at: from)
  if (first == 32 || first == 9) {
    return Err(HttpError(message: "malformed or obsolete-folded HTTP header"))
  }
  let parsed = try parseHeaderLine(encoded: encoded, from: from, end: end)
  let next = match lineAt {
    None => length,
    Some(at) => try checkedAdd(left: at, right: 2),
  }
  return parseHeaderBlock(
    encoded: encoded,
    from: next,
    acc: list.append(item: parsed, onto: acc),
  )
}

function utf8Slice(of: Bytes, from: Int, to: Int): Result<String, HttpError> {
  return match bytes.toUtf8(of: bytes.slice(of: of, from: from, to: to)) {
    Some(text) => Ok(text),
    None => Err(HttpError(message: "HTTP header is not valid UTF-8")),
  }
}

function parseHeaderLine(
  encoded: Bytes,
  from: Int,
  end: Int,
): Result<Header, HttpError> {
  let colon = match bytes.indexOf(in: encoded, needle: colonBytes, from: from) {
    Some(at) => if (at < end) { produce Some(at) } else { produce None },
    None => None,
  }
  return match colon {
    None => Err(HttpError(message: "HTTP header is missing ':'")),
    Some(at) => {
      let name = try utf8Slice(of: encoded, from: from, to: at)
      let normalized = try validateAndNormalizeName(name: name)
      let valueAt = try checkedAdd(left: at, right: 1)
      let value = try trimOws(text: try utf8Slice(of: encoded, from: valueAt, to: end))
      try validateHeaderValue(value: value)
      produce Ok(Header(name: normalized, value: value))
    },
  }
}

function requestFraming(
  headers: List<Header>,
  version: Version,
): Result<StreamingBody, HttpError> {
  let transferEncoding = try singleHeader(headers: headers, name: "transfer-encoding")
  let contentLength = try singleHeader(headers: headers, name: "content-length")
  return match transferEncoding {
    None => Ok(ContentLengthBody(remainingBodyBytes: match contentLength {
      None => 0,
      Some(value) => try parseLength(text: value, at: 0, acc: 0),
    })),
    Some(value) => {
      if (match contentLength | Some(_) => true | None => false) {
        produce Err(HttpError(message: "HTTP request cannot combine Content-Length and Transfer-Encoding"))
      } else {
        let normalized = try asciiLower(text: value)
        produce if (normalized != "chunked") {
          produce Err(HttpError(message: "only Transfer-Encoding: chunked is supported"))
        } else {
          produce match version {
            Http10 => Err(HttpError(message: "chunked transfer coding requires HTTP/1.1")),
            Http11 => Ok(ChunkedBody),
          }
        }
      }
    },
  }
}

function requireHost(version: Version, host: Option<String>): Result<void, HttpError> {
  return match version {
    Http10 => Ok(void),
    Http11 => match host {
      None => Err(HttpError(message: "HTTP/1.1 requires exactly one Host header")),
      Some("") => Err(HttpError(message: "HTTP/1.1 Host header must not be empty")),
      Some(_) => Ok(void),
    },
  }
}

function parseVersion(value: String): Result<Version, HttpError> {
  return match value {
    "HTTP/1.0" => Ok(Http10),
    "HTTP/1.1" => Ok(Http11),
    _ => Err(HttpError(message: "unsupported HTTP version")),
  }
}

function singleHeader(headers: List<Header>, name: String): Result<Option<String>, HttpError> {
  return singleHeaderFrom(headers: headers, name: name, found: None)
}

function singleHeaderFrom(
  headers: List<Header>,
  name: String,
  found: Option<String>,
): Result<Option<String>, HttpError> {
  return match headers {
    [] => Ok(found),
    [Header(name: current, value: value), ...rest] => if (current == name) {
      produce match found {
        Some(_) => Err(HttpError(message: "duplicate HTTP " + name + " header")),
        None => singleHeaderFrom(headers: rest, name: name, found: Some(value)),
      }
    } else {
      produce singleHeaderFrom(headers: rest, name: name, found: found)
    },
  }
}

function getHeaderFrom(headers: List<Header>, name: String): Option<String> {
  return match headers {
    [] => None,
    [Header(name: current, value: value), ...rest] => if (current == name) {
      produce Some(value)
    } else {
      produce getHeaderFrom(headers: rest, name: name)
    },
  }
}

function headerHasToken(value: Option<String>, token: String): Result<Bool, HttpError> {
  return match value {
    None => Ok(false),
    Some(text) => headerHasTokenFrom(text: text, token: token, from: 0),
  }
}

function headerHasTokenFrom(text: String, token: String, from: Int): Result<Bool, HttpError> {
  if (from >= string.length(of: text)) {
    return Ok(false)
  }
  let comma = try indexOf(text: text, needle: ",", from: from)
  let end = match comma | None => string.length(of: text) | Some(at) => at
  let piece = try trimOws(text: string.slice(of: text, from: from, to: end))
  let normalized = try asciiLower(text: piece)
  if (normalized == token) {
    return Ok(true)
  }
  return match comma {
    None => Ok(false),
    Some(at) => headerHasTokenFrom(
      text: text,
      token: token,
      from: try checkedAdd(left: at, right: 1),
    ),
  }
}

// Header values are validated and names normalized by their only
// constructors (`header` and the request parser), so formatting re-checks only
// the codec-owned framing names a parsed request header could still carry.
function formatHeaders(headers: List<Header>, acc: String): Result<String, HttpError> {
  return match headers {
    [] => Ok(acc),
    [Header(name: name, value: value), ...rest] => if (
      name == "content-length" ||
      name == "transfer-encoding" ||
      name == "connection"
    ) {
      produce Err(HttpError(message: "HTTP framing header is managed by the codec: " + name))
    } else {
      produce formatHeaders(headers: rest, acc: acc + name + ": " + value + crlf)
    },
  }
}

// A terminator starting beyond the header limit is rejected either way, so
// the search never scans an in-memory body.
function findHeaderEnd(buffer: Bytes): Option<Int> {
  let length = bytes.length(of: buffer)
  let searched = if (length > maximumHeaderBytes) {
    produce bytes.slice(of: buffer, from: 0, to: maximumHeaderBytes)
  } else {
    produce buffer
  }
  return bytes.indexOf(in: searched, needle: headerTerminator, from: 0)
}

// Header octets must be HTAB, LF, CR, or visible ASCII and SP. Valid UTF-8
// whose code-point count equals its byte count is ASCII; the remaining
// forbidden octets are the other C0 controls and DEL, found natively.
function validateHeaderOctets(value: Bytes): Result<String, HttpError> {
  let forbidden = HttpError(message: "HTTP header contains a forbidden octet")
  return match bytes.toUtf8(of: value) {
    None => Err(forbidden),
    Some(text) => if (string.length(of: text) != bytes.length(of: value)) {
      produce Err(forbidden)
    } else {
      produce match firstOctet(value: value, needles: forbiddenHeaderOctets) {
        Some(_) => Err(forbidden),
        None => Ok(text),
      }
    },
  }
}

function firstOctet(value: Bytes, needles: List<Bytes>): Option<Int> {
  return match needles {
    [] => None,
    [needle, ...rest] => match bytes.indexOf(in: value, needle: needle, from: 0) {
      Some(at) => Some(at),
      None => firstOctet(value: value, needles: rest),
    },
  }
}

function readByte(buffer: Bytes, at: Int): Result<Int, HttpError> {
  return match bytes.readU8(of: buffer, at: at) {
    Ok(value) => Ok(value),
    Err(_) => Err(HttpError(message: "HTTP byte index is out of range")),
  }
}

/// Lowercase forms of frequent field names, matched in their canonical and
/// lowercase spellings. These are known tokens, so they need no validation.
function knownFieldName(name: String): Option<String> {
  return match name {
    "Host" | "host" => Some("host"),
    "User-Agent" | "user-agent" => Some("user-agent"),
    "Accept" | "accept" => Some("accept"),
    "Accept-Encoding" | "accept-encoding" => Some("accept-encoding"),
    "Accept-Language" | "accept-language" => Some("accept-language"),
    "Connection" | "connection" => Some("connection"),
    "Content-Length" | "content-length" => Some("content-length"),
    "Content-Type" | "content-type" => Some("content-type"),
    "Cookie" | "cookie" => Some("cookie"),
    "Authorization" | "authorization" => Some("authorization"),
    "Referer" | "referer" => Some("referer"),
    "Origin" | "origin" => Some("origin"),
    "Cache-Control" | "cache-control" => Some("cache-control"),
    "Pragma" | "pragma" => Some("pragma"),
    "Upgrade" | "upgrade" => Some("upgrade"),
    "Upgrade-Insecure-Requests" | "upgrade-insecure-requests" => Some("upgrade-insecure-requests"),
    "If-None-Match" | "if-none-match" => Some("if-none-match"),
    "If-Modified-Since" | "if-modified-since" => Some("if-modified-since"),
    "Transfer-Encoding" | "transfer-encoding" => Some("transfer-encoding"),
    "Keep-Alive" | "keep-alive" => Some("keep-alive"),
    "Range" | "range" => Some("range"),
    "Expect" | "expect" => Some("expect"),
    "TE" | "te" => Some("te"),
    "DNT" | "dnt" => Some("dnt"),
    "Sec-WebSocket-Key" | "sec-websocket-key" => Some("sec-websocket-key"),
    "Sec-WebSocket-Version" | "sec-websocket-version" => Some("sec-websocket-version"),
    "Sec-WebSocket-Protocol" | "sec-websocket-protocol" => Some("sec-websocket-protocol"),
    "Sec-WebSocket-Extensions" | "sec-websocket-extensions" => Some("sec-websocket-extensions"),
    "X-Forwarded-For" | "x-forwarded-for" => Some("x-forwarded-for"),
    "X-Forwarded-Proto" | "x-forwarded-proto" => Some("x-forwarded-proto"),
    "X-Request-ID" | "x-request-id" => Some("x-request-id"),
    _ => None,
  }
}

function validateAndNormalizeName(name: String): Result<String, HttpError> {
  return match knownFieldName(name: name) {
    Some(lower) => Ok(lower),
    None => if (name == "") {
      produce Err(HttpError(message: "HTTP header name must not be empty"))
    } else {
      try validateName(text: name)
      produce asciiLower(text: name)
    },
  }
}

// The validators scan UTF-8 bytes. A field name is an RFC 9110 token, so
// every byte must be a tchar; CTLs, separators and non-ASCII are rejected.
// The value checks look only for ASCII bytes, which never occur inside a
// multi-byte UTF-8 sequence.
function validateName(text: String): Result<void, HttpError> {
  return validateNameBytes(value: bytes.fromUtf8(of: text), at: 0)
}

function validateNameBytes(value: Bytes, at: Int): Result<void, HttpError> {
  if (at == bytes.length(of: value)) {
    return Ok(void)
  }
  let byte = try readByte(buffer: value, at: at)
  return match tokenByte(byte: byte) {
    None => Err(HttpError(message: "HTTP header name contains a non-token character")),
    Some(_) => validateNameBytes(value: value, at: try checkedAdd(left: at, right: 1)),
  }
}

/// Some(byte) for RFC 9110 tchar: ! # $ % & ' * + - . ^ _ ` | ~ DIGIT ALPHA
function tokenByte(byte: Int): Option<Int> {
  return (byte >= 97 && byte <= 122) || (byte >= 65 && byte <= 90)
    || (byte >= 48 && byte <= 57)
    || byte == 33 || byte == 35 || byte == 36 || byte == 37 || byte == 38
    || byte == 39 || byte == 42 || byte == 43 || byte == 45 || byte == 46
    || byte == 94 || byte == 95 || byte == 96 || byte == 124 || byte == 126 ? Some(byte) : None
}

function validateHeaderValue(value: String): Result<void, HttpError> {
  return match firstLineBreak(value: bytes.fromUtf8(of: value), at: 0, rejectNul: true) {
    Some(_) => Err(HttpError(message: "HTTP header value contains CR, LF, or NUL")),
    None => Ok(void),
  }
}

function validateReason(reason: String): Result<void, HttpError> {
  return match firstLineBreak(value: bytes.fromUtf8(of: reason), at: 0, rejectNul: false) {
    Some(_) => Err(HttpError(message: "HTTP reason phrase contains CR or LF")),
    None => Ok(void),
  }
}

function firstLineBreak(value: Bytes, at: Int, rejectNul: Bool): Option<Int> {
  return match bytes.readU8(of: value, at: at) {
    Err(_) => None,
    Ok(byte) => if (byte == 13 || byte == 10 || (rejectNul && byte == 0)) {
      produce Some(at)
    } else {
      produce match at + 1 {
        Ok(next) => firstLineBreak(value: value, at: next, rejectNul: rejectNul),
        Err(_) => None,
      }
    },
  }
}

function parseLength(text: String, at: Int, acc: Int): Result<Int, HttpError> {
  if (text == "") {
    return Err(HttpError(message: "HTTP Content-Length must not be empty"))
  }
  if (at == string.length(of: text)) {
    return Ok(acc)
  }
  let ch = try character(text: text, at: at)
  let digit = try decimalDigit(value: ch)
  let scaled = try checkedMultiply(left: acc, right: 10)
  let next = try checkedAdd(left: scaled, right: digit)
  return parseLength(text: text, at: try checkedAdd(left: at, right: 1), acc: next)
}

function takeToken(text: String, at: Int): Result<Token, HttpError> {
  if (at >= string.length(of: text)) {
    return Err(HttpError(message: "malformed HTTP request line"))
  }
  return takeTokenFrom(text: text, start: at, at: at)
}

function takeTokenFrom(text: String, start: Int, at: Int): Result<Token, HttpError> {
  if (at == string.length(of: text)) {
    return Ok(Token(value: string.slice(of: text, from: start, to: at), next: at))
  }
  let ch = try character(text: text, at: at)
  if (ch == " ") {
    return Ok(Token(value: string.slice(of: text, from: start, to: at), next: at))
  }
  return takeTokenFrom(text: text, start: start, at: try checkedAdd(left: at, right: 1))
}

function skipSpaces(text: String, at: Int): Result<Int, HttpError> {
  if (at == string.length(of: text)) {
    return Ok(at)
  }
  let ch = try character(text: text, at: at)
  if (ch == " ") {
    return skipSpaces(text: text, at: try checkedAdd(left: at, right: 1))
  }
  return Ok(at)
}

function trimOws(text: String): Result<String, HttpError> {
  let start = try trimStart(text: text, at: 0)
  let end = try trimEnd(text: text, at: string.length(of: text))
  return if (start >= end) { produce Ok("") } else { produce Ok(string.slice(of: text, from: start, to: end)) }
}

function trimStart(text: String, at: Int): Result<Int, HttpError> {
  if (at == string.length(of: text)) { return Ok(at) }
  let ch = try character(text: text, at: at)
  return if (ch == " " || ch == "\u{9}") {
    produce trimStart(text: text, at: try checkedAdd(left: at, right: 1))
  } else { produce Ok(at) }
}

function trimEnd(text: String, at: Int): Result<Int, HttpError> {
  if (at == 0) { return Ok(0) }
  let previous = try checkedSubtract(left: at, right: 1)
  let ch = try character(text: text, at: previous)
  return if (ch == " " || ch == "\u{9}") {
    produce trimEnd(text: text, at: previous)
  } else { produce Ok(at) }
}

function indexOf(text: String, needle: String, from: Int): Result<Option<Int>, HttpError> {
  let first = try character(text: needle, at: 0)
  return indexOfFrom(text: text, needle: needle, first: first, from: from)
}

// Single-character slices are interned by the runtime, so rejecting a
// position on its first character allocates nothing.
function indexOfFrom(
  text: String,
  needle: String,
  first: String,
  from: Int,
): Result<Option<Int>, HttpError> {
  let end = try checkedAdd(left: from, right: string.length(of: needle))
  if (end > string.length(of: text)) {
    return Ok(None)
  }
  let next = try checkedAdd(left: from, right: 1)
  if (string.slice(of: text, from: from, to: next) == first
    && string.slice(of: text, from: from, to: end) == needle) {
    return Ok(Some(from))
  }
  return indexOfFrom(text: text, needle: needle, first: first, from: next)
}

function character(text: String, at: Int): Result<String, HttpError> {
  let end = try checkedAdd(left: at, right: 1)
  if (end > string.length(of: text)) {
    return Err(HttpError(message: "HTTP string index is out of range"))
  }
  return Ok(string.slice(of: text, from: at, to: end))
}

// For ASCII text the Unicode default lowercase mapping is exactly the ASCII
// mapping; other text keeps its non-ASCII characters unchanged.
function asciiLower(text: String): Result<String, HttpError> {
  return match knownFieldName(name: text) {
    Some(lower) => Ok(lower),
    None => if (string.length(of: text) == string.utf8ByteLength(of: text)) {
      produce Ok(string.toLowerCase(of: text))
    } else {
      produce asciiLowerFrom(text: text, at: 0, acc: "")
    },
  }
}

function asciiLowerFrom(text: String, at: Int, acc: String): Result<String, HttpError> {
  if (at == string.length(of: text)) {
    return Ok(acc)
  }
  let ch = try character(text: text, at: at)
  let lower = match ch {
    "A" => "a", "B" => "b", "C" => "c", "D" => "d", "E" => "e", "F" => "f",
    "G" => "g", "H" => "h", "I" => "i", "J" => "j", "K" => "k", "L" => "l",
    "M" => "m", "N" => "n", "O" => "o", "P" => "p", "Q" => "q", "R" => "r",
    "S" => "s", "T" => "t", "U" => "u", "V" => "v", "W" => "w", "X" => "x",
    "Y" => "y", "Z" => "z", other => other,
  }
  return asciiLowerFrom(text: text, at: try checkedAdd(left: at, right: 1), acc: acc + lower)
}

function checkedAdd(left: Int, right: Int): Result<Int, HttpError> {
  return match left + right {
    Ok(value) => Ok(value),
    Err(_) => Err(HttpError(message: "HTTP size arithmetic overflow")),
  }
}

function checkedSubtract(left: Int, right: Int): Result<Int, HttpError> {
  return match left - right {
    Ok(value) => Ok(value),
    Err(_) => Err(HttpError(message: "HTTP size arithmetic underflow")),
  }
}

function checkedMultiply(left: Int, right: Int): Result<Int, HttpError> {
  return match left * right {
    Ok(value) => Ok(value),
    Err(_) => Err(HttpError(message: "HTTP size arithmetic overflow")),
  }
}

function decimalDigit(value: String): Result<Int, HttpError> {
  return match value {
    "0" => Ok(0), "1" => Ok(1), "2" => Ok(2), "3" => Ok(3), "4" => Ok(4),
    "5" => Ok(5), "6" => Ok(6), "7" => Ok(7), "8" => Ok(8), "9" => Ok(9),
    _ => Err(HttpError(message: "HTTP Content-Length is not a decimal integer")),
  }
}
