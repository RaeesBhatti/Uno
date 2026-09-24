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
  return match findHeaderEnd(buffer: buffer, at: 0) {
    Err(error) => Rejected(error: error),
    Ok(None) => if (bytes.length(of: buffer) > maximumHeaderBytes) {
      produce Rejected(error: HttpError(message: "HTTP header block exceeds 8192 bytes"))
    } else {
      produce NeedMore
    },
    Ok(Some(headerAt)) => match checkedAdd(left: headerAt, right: 4) {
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
  return match validateHeaderOctets(value: headerBytes, at: 0) {
    Err(error) => Rejected(error: error),
    Ok(_) => match bytes.toUtf8(of: headerBytes) {
      None => Rejected(error: HttpError(message: "HTTP headers are not valid ASCII")),
      Some(head) => match parseHead(head: head) {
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
  return match url.parseRequestTarget(target: parsed.target) {
    Err(error) => Err(HttpError(message: "invalid HTTP request-target: " + inspect(error))),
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

/// Looks up a normalized header name. Duplicate security-sensitive headers
/// are rejected during parsing, so the first value is authoritative.
export function getHeader(headers: List<Header>, name: String): Option<String> {
  let normalized = match asciiLower(text: name, at: 0, acc: "") {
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
  let normalized = try asciiLower(text: name, at: 0, acc: "")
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
  try validateHeaderValue(value: value, at: 0)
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
  try validateReason(reason: reason, at: 0)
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
  let Response(status: status, reason: reason, headers: headers, body: body) = response
  try validateHeaderValue(value: date, at: 0)
  let connectionValue = match connection | Close => "close" | KeepAlive => "keep-alive"
  let start = "HTTP/1.1 " + int.toString(of: status) + " " + reason + crlf +
    "Date: " + date + crlf +
    "Connection: " + connectionValue + crlf +
    "Content-Length: " + int.toString(of: bytes.length(of: body)) + crlf
  let head = try formatHeaders(headers: headers, acc: start)
  return Ok(bytes.concat(left: bytes.fromUtf8(of: head + crlf), right: body))
}

/// HEAD uses the GET representation's Content-Length while omitting its body.
/// Keeping this in the codec prevents servers from accidentally reporting a
/// zero-length representation or sending bytes forbidden by RFC semantics.
export function formatHeadResponse(
  response: Response,
  connection: ConnectionPolicy,
  date: String,
): Result<Bytes, HttpError> {
  let Response(status: status, reason: reason, headers: headers, body: body) = response
  try validateHeaderValue(value: date, at: 0)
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
  try validateReason(reason: reason, at: 0)
  let parsed = try parseHeaderBlock(
    block: upstreamHeaderBlock,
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
  try validateHeaderValue(value: date, at: 0)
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

function parseHead(head: String): Result<ParsedHead, HttpError> {
  let lineAt = try indexOf(text: head, needle: crlf, from: 0)
  let line = match lineAt {
    None => head,
    Some(at) => string.slice(of: head, from: 0, to: at),
  }
  let headerBlock = match lineAt {
    None => "",
    Some(at) => string.slice(
      of: head,
      from: try checkedAdd(left: at, right: 2),
      to: string.length(of: head),
    ),
  }
  let lineParts = try parseRequestLine(line: line)
  let headers = try parseHeaderBlock(block: headerBlock, from: 0, acc: [])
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

function parseHeaderBlock(
  block: String,
  from: Int,
  acc: List<Header>,
): Result<List<Header>, HttpError> {
  if (from == string.length(of: block)) {
    return Ok(acc)
  }
  let lineAt = try indexOf(text: block, needle: crlf, from: from)
  let end = match lineAt | None => string.length(of: block) | Some(at) => at
  let line = string.slice(of: block, from: from, to: end)
  if (line == "") {
    return Err(HttpError(message: "malformed or obsolete-folded HTTP header"))
  }
  let first = try character(text: line, at: 0)
  if (first == " " || first == "\u{9}") {
    return Err(HttpError(message: "malformed or obsolete-folded HTTP header"))
  }
  let parsed = try parseHeaderLine(line: line)
  let next = match lineAt {
    None => string.length(of: block),
    Some(at) => try checkedAdd(left: at, right: 2),
  }
  return parseHeaderBlock(
    block: block,
    from: next,
    acc: list.append(item: parsed, onto: acc),
  )
}

function parseHeaderLine(line: String): Result<Header, HttpError> {
  let colon = try indexOf(text: line, needle: ":", from: 0)
  return match colon {
    None => Err(HttpError(message: "HTTP header is missing ':'")),
    Some(at) => {
      let name = string.slice(of: line, from: 0, to: at)
      let normalized = try validateAndNormalizeName(name: name)
      let valueAt = try checkedAdd(left: at, right: 1)
      let value = try trimOws(text: string.slice(of: line, from: valueAt, to: string.length(of: line)))
      try validateHeaderValue(value: value, at: 0)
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
        let normalized = try asciiLower(text: value, at: 0, acc: "")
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
  let normalized = try asciiLower(text: piece, at: 0, acc: "")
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

function formatHeaders(headers: List<Header>, acc: String): Result<String, HttpError> {
  return match headers {
    [] => Ok(acc),
    [Header(name: name, value: value), ...rest] => {
      let normalized = try validateAndNormalizeName(name: name)
      try validateHeaderValue(value: value, at: 0)
      if (
        normalized == "content-length" ||
        normalized == "transfer-encoding" ||
        normalized == "connection"
      ) {
        produce Err(HttpError(message: "HTTP framing header is managed by the codec: " + normalized))
      } else {
        produce formatHeaders(headers: rest, acc: acc + normalized + ": " + value + crlf)
      }
    },
  }
}

function findHeaderEnd(buffer: Bytes, at: Int): Result<Option<Int>, HttpError> {
  let end = try checkedAdd(left: at, right: 4)
  if (end > bytes.length(of: buffer)) {
    return Ok(None)
  }
  let a = try readByte(buffer: buffer, at: at)
  let b = try readByte(buffer: buffer, at: try checkedAdd(left: at, right: 1))
  let c = try readByte(buffer: buffer, at: try checkedAdd(left: at, right: 2))
  let d = try readByte(buffer: buffer, at: try checkedAdd(left: at, right: 3))
  if (a == 13 && b == 10 && c == 13 && d == 10) {
    return Ok(Some(at))
  }
  return findHeaderEnd(buffer: buffer, at: try checkedAdd(left: at, right: 1))
}

function validateHeaderOctets(value: Bytes, at: Int): Result<void, HttpError> {
  if (at == bytes.length(of: value)) {
    return Ok(void)
  }
  let byte = try readByte(buffer: value, at: at)
  if (!(byte == 9 || byte == 10 || byte == 13 || (byte >= 32 && byte <= 126))) {
    return Err(HttpError(message: "HTTP header contains a forbidden octet"))
  }
  return validateHeaderOctets(value: value, at: try checkedAdd(left: at, right: 1))
}

function readByte(buffer: Bytes, at: Int): Result<Int, HttpError> {
  return match bytes.readU8(of: buffer, at: at) {
    Ok(value) => Ok(value),
    Err(_) => Err(HttpError(message: "HTTP byte index is out of range")),
  }
}

function validateAndNormalizeName(name: String): Result<String, HttpError> {
  if (name == "") {
    return Err(HttpError(message: "HTTP header name must not be empty"))
  }
  try validateName(text: name, at: 0)
  return asciiLower(text: name, at: 0, acc: "")
}

function validateName(text: String, at: Int): Result<void, HttpError> {
  if (at == string.length(of: text)) {
    return Ok(void)
  }
  let ch = try character(text: text, at: at)
  return match ch {
    "(" | ")" | "<" | ">" | "@" | "," | ";" | ":" | "\\" | "\"" |
    "/" | "[" | "]" | "?" | "=" | "{" | "}" | " " | "\u{9}" =>
      Err(HttpError(message: "HTTP header name contains a separator")),
    _ => validateName(text: text, at: try checkedAdd(left: at, right: 1)),
  }
}

function validateHeaderValue(value: String, at: Int): Result<void, HttpError> {
  if (at == string.length(of: value)) {
    return Ok(void)
  }
  let ch = try character(text: value, at: at)
  if (ch == "\u{D}" || ch == "\n" || ch == "\u{0}") {
    return Err(HttpError(message: "HTTP header value contains CR, LF, or NUL"))
  }
  return validateHeaderValue(value: value, at: try checkedAdd(left: at, right: 1))
}

function validateReason(reason: String, at: Int): Result<void, HttpError> {
  if (at == string.length(of: reason)) {
    return Ok(void)
  }
  let ch = try character(text: reason, at: at)
  if (ch == "\u{D}" || ch == "\n") {
    return Err(HttpError(message: "HTTP reason phrase contains CR or LF"))
  }
  return validateReason(reason: reason, at: try checkedAdd(left: at, right: 1))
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
  let end = try checkedAdd(left: from, right: string.length(of: needle))
  if (end > string.length(of: text)) {
    return Ok(None)
  }
  if (string.slice(of: text, from: from, to: end) == needle) {
    return Ok(Some(from))
  }
  return indexOf(text: text, needle: needle, from: try checkedAdd(left: from, right: 1))
}

function character(text: String, at: Int): Result<String, HttpError> {
  let end = try checkedAdd(left: at, right: 1)
  if (end > string.length(of: text)) {
    return Err(HttpError(message: "HTTP string index is out of range"))
  }
  return Ok(string.slice(of: text, from: at, to: end))
}

function asciiLower(text: String, at: Int, acc: String): Result<String, HttpError> {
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
  return asciiLower(text: text, at: try checkedAdd(left: at, right: 1), acc: acc + lower)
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
