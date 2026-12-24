import "uno:bytes" as bytes
import { type Ordering, Less, Equal, Greater } from "uno:core"
import { type Bytes } from "uno:bytes"
import "uno:crypto" as crypto
import { type CryptoError } from "uno:crypto"
import "uno:time/datetime" as datetime
import { type DateTime } from "uno:time/datetime"
import "uno:int" as int
import "uno:list" as list
import "uno:string" as string
import { AffixPresent } from "uno:string"

export type AwsCredentials = AwsCredentials(
  accessKeyId: String, secretAccessKey: String, sessionToken: Option<String>,
)
export type QueryParam = QueryParam(key: String, value: String)
export type Header = Header(name: String, value: String)
/// Why a request cannot be signed.
export type SigV4Error = SigV4Error(message: String)
export type SignedRequest = SignedRequest(
  authorization: String, amzDate: String, payloadHash: String, signedHeaders: String,
)

function plus(a: Int, b: Int): Int {
  return match a + b | Ok(value) => value | Err(_) => a
}
function div(a: Int, b: Int): Int {
  return match a / b | Ok(value) => value | Err(_) => a
}
function rem(a: Int, b: Int): Int {
  return match a % b | Ok(value) => value | Err(_) => a
}
function byteAt(source: Bytes, at: Int): Int {
  return match bytes.readU8(of: source, at: at) {
    Ok(value) => value,
    Err(_) => 0,
  }
}
function hexDigit(value: Int): String {
  return string.slice(of: "0123456789ABCDEF", from: value, to: plus(a: value, b: 1))
}
type EncodingClass = Unreserved | Reserved
function unreserved(value: Int): EncodingClass {
  return if ((value >= 65 && value <= 90) || (value >= 97 && value <= 122)
    || (value >= 48 && value <= 57) || value == 45 || value == 95 || value == 46 || value == 126) {
    produce Unreserved
  } else {
    produce Reserved
  }
}
type HexClass = HexDigit | NotHex
function hexClass(value: Int): HexClass {
  return value >= 48 && value <= 57 || value >= 65 && value <= 70 || value >= 97 && value <= 102 ? HexDigit : NotHex
}
/// How `/` is encoded: kept in a path, along with existing escapes, or escaped in a query.
type SlashEncoding =
  | KeepSlash
  | EscapeSlash

function octets(of: List<Int>): String {
  return match string.fromCodePoints(of: of) {
    Ok(text) => text,
    // Unreachable: callers pass ASCII.
    Err(_) => "",
  }
}

function encode(source: Bytes, at: Int, slash: SlashEncoding, accumulated: String): String {
  if (at == bytes.length(of: source)) {
    return accumulated
  }
  let octet = byteAt(source: source, at: at)
  if (slash == KeepSlash && octet == 37 && plus(a: at, b: 2) < bytes.length(of: source)) {
    let high = byteAt(source, at: plus(a: at, b: 1))
    let low = byteAt(source, at: plus(a: at, b: 2))
    if (hexClass(value: high) == HexDigit && hexClass(value: low) == HexDigit) {
      let escape = string.toUpperCase(of: octets(of: [high, low]))
      return encode(source, at: plus(a: at, b: 3), slash, accumulated: accumulated + "%" + escape)
    }
  }
  let part = if (unreserved(value: octet) == Unreserved || (slash == KeepSlash && octet == 47)) {
    produce octets(of: [octet])
  } else {
    produce "%" + hexDigit(value: div(a: octet, b: 16)) + hexDigit(value: rem(a: octet, b: 16))
  }
  return encode(source: source, at: plus(a: at, b: 1), slash: slash, accumulated: accumulated + part)
}
function uriEncode(value: String, slash: SlashEncoding): String {
  return encode(source: bytes.fromUtf8(of: value), at: 0, slash: slash, accumulated: "")
}
function normalizeSegments(parts: List<String>, reversed: List<String>): List<String> {
  return match parts {
    [] => list.reverse(of: reversed),
    [first, ...rest] => {
      let next = match first {
        "" | "." => reversed,
        ".." => match reversed | [] => [] | [_, ...tail] => tail,
        _ => list.prepend(item: first, onto: reversed),
      }
      produce normalizeSegments(parts: rest, reversed: next)
    },
  }
}
function canonicalPath(path: String, service: String): String {
  let absolute = string.startsWith(of: path, prefix: "/") == AffixPresent ? path : "/" + path
  if (service == "s3") {
    return uriEncode(value: absolute, slash: KeepSlash)
  }
  let segments = normalizeSegments(parts: string.split(of: absolute, separator: "/"), reversed: [])
  let trailing = segments != [] && string.endsWith(of: absolute, suffix: "/") == AffixPresent ? "/" : ""
  let normalized = "/" + string.join(items: segments, separator: "/") + trailing
  return string.replaceAll(of: uriEncode(value: normalized, slash: KeepSlash), target: "%", with: "%25")
}
function queryLess(left: QueryParam, right: QueryParam): Ordering {
  let keyOrder = string.compare(left: uriEncode(value: left.key, slash: EscapeSlash), right: uriEncode(value: right.key, slash: EscapeSlash))
  return match keyOrder {
    Equal => string.compare(left: uriEncode(value: left.value, slash: EscapeSlash), right: uriEncode(value: right.value, slash: EscapeSlash)),
    _ => keyOrder,
  }
}
function queryText(params: List<QueryParam>, accumulated: String): String {
  return match params {
    [] => accumulated,
    [first, ...rest] => {
      let separator = if (accumulated == "") { produce "" } else { produce "&" }
      produce queryText(
        params: rest,
        accumulated: accumulated + separator + uriEncode(value: first.key, slash: EscapeSlash)
          + "=" + uriEncode(value: first.value, slash: EscapeSlash),
      )
    },
  }
}
function headerLess(left: Header, right: Header): Ordering {
  return compareNames(left: bytes.fromUtf8(of: left.name), right: bytes.fromUtf8(of: right.name), at: 0)
}
function compareNames(left: Bytes, right: Bytes, at: Int): Ordering {
  if (at == bytes.length(of: left)) {
    return at == bytes.length(of: right) ? Equal : Less
  }
  if (at == bytes.length(of: right)) {
    return Greater
  }
  let a = byteAt(source: left, at)
  let b = byteAt(source: right, at)
  return a == b ? compareNames(left, right, at: plus(a: at, b: 1)) : a < b ? Less : Greater
}
function cleanWhitespace(value: String): String {
  let tabs = string.replaceAll(of: value, target: "\t", with: " ")
  return collapseWhitespace(parts: string.split(of: string.trim(of: tabs), separator: " "), accumulated: "")
}
function collapseWhitespace(parts: List<String>, accumulated: String): String {
  return match parts {
    [] => accumulated,
    ["", ...rest] => collapseWhitespace(parts: rest, accumulated: accumulated),
    [word, ...rest] => {
      let separator = if (accumulated == "") { produce "" } else { produce " " }
      produce collapseWhitespace(parts: rest, accumulated: accumulated + separator + word)
    },
  }
}
function canonicalHeaders(headers: List<Header>, accumulated: String): String {
  return match headers {
    [] => accumulated,
    [header, ...rest] => canonicalHeaders(
      headers: rest,
      accumulated: accumulated + header.name + ":" + header.value + "\n",
    ),
  }
}
function signedHeaderNames(headers: List<Header>, accumulated: String): String {
  return match headers {
    [] => accumulated,
    [header, ...rest] => {
      let separator = if (accumulated == "") { produce "" } else { produce ";" }
      produce signedHeaderNames(headers: rest, accumulated: accumulated + separator + header.name)
    },
  }
}
function normalizedHeaders(input: List<Header>): List<Header> {
  return list.map(over: input, transform: (header: Header) => Header(
    name: string.toLowerCase(of: string.trim(of: header.name)),
    value: cleanWhitespace(value: header.value),
  ))
}

function ensureExtraHeaders(headers: List<Header>): Result<void, SigV4Error> {
  return match headers {
    [] => Ok(void),
    [header, ...rest] => match string.toLowerCase(of: string.trim(of: header.name)) {
      "" => Err(SigV4Error(message: "SigV4 header name must not be blank")),
      "host" | "x-amz-date" | "x-amz-security-token" => Err(SigV4Error(
        message: "SigV4 reserved headers are added from host, timestamp and credentials",
      )),
      _ => ensureExtraHeaders(headers: rest),
    },
  }
}

function mergeHeaders(headers: List<Header>, reversed: List<Header>): List<Header> {
  return match headers {
    [] => list.reverse(of: reversed),
    [only] => list.reverse(of: list.prepend(item: only, onto: reversed)),
    [first, second, ...rest] => if (first.name == second.name) {
      produce mergeHeaders(
        headers: list.prepend(
          item: Header(name: first.name, value: first.value + "," + second.value),
          onto: rest,
        ),
        reversed: reversed,
      )
    } else {
      produce mergeHeaders(
        headers: list.prepend(item: second, onto: rest),
        reversed: list.prepend(item: first, onto: reversed),
      )
    },
  }
}
function digest(data: Bytes): Result<Bytes, SigV4Error> {
  // Keep the optimized one-shot kernel for inputs within its 64 MiB limit.
  if (bytes.length(of: data) <= 67108864) {
    return signing(result: crypto.sha256Sync(of: data))
  }
  let =hasher = crypto.sha256Update(hasher: crypto.sha256Start(), chunk: data)
  return signing(result: crypto.sha256Finish(hasher))
}
function mac(key: Bytes, data: String): Result<Bytes, SigV4Error> {
  return signing(result: crypto.hmacSha256Sync(key: key, data: bytes.fromUtf8(of: data)))
}
function signing(result: Result<Bytes, CryptoError>): Result<Bytes, SigV4Error> {
  return match result {
    Ok(value) => Ok(value),
    Err(error) => Err(SigV4Error(message: error.message)),
  }
}

function padded(value: Int, width: Int): String {
  return match string.padStart(of: int.toString(of: value), length: width, with: "0") {
    Ok(text) => text,
    // Unreachable: every width here is at most four.
    Err(_) => int.toString(of: value),
  }
}

/// The `x-amz-date` form of a UTC time, such as `20150830T123600Z`.
export function formatAwsAmzDate(dt: DateTime): String {
  return formatAwsDateStamp(dt: dt) + "T" + padded(value: dt.hour, width: 2)
    + padded(value: dt.minute, width: 2) + padded(value: dt.second, width: 2) + "Z"
}

/// The date in a SigV4 credential scope, such as `20150830`.
export function formatAwsDateStamp(dt: DateTime): String {
  return padded(value: dt.year, width: 4) + padded(value: dt.month, width: 2) + padded(value: dt.day, width: 2)
}

/// Callers must transmit `host`, `x-amz-date`, and, when present,
/// `x-amz-security-token` exactly as signed. `extraHeaders` excludes these.
/// `canonicalUri` is a raw or once-escaped path; valid %XX escapes are preserved
/// on the first encoding pass. Query keys and values are always raw. A blank or
/// reserved extra header name is an error.
export function signRequest(
  method: String, canonicalUri: String, queryParams: List<QueryParam>,
  host: String, extraHeaders: List<Header>, body: Bytes, region: String,
  service: String, credentials: AwsCredentials, timestampEpochSeconds: Int,
): Result<SignedRequest, SigV4Error> {
  try ensureExtraHeaders(headers: extraHeaders)
  let date = datetime.fromEpochSeconds(seconds: timestampEpochSeconds)
  let amzDate = formatAwsAmzDate(dt: date)
  let stamp = formatAwsDateStamp(dt: date)
  let bodyDigest = try digest(data: body)
  let payloadHash = crypto.encodeHex(of: bodyDigest)
  let base = [
    Header(name: "host", value: host),
    Header(name: "x-amz-date", value: amzDate),
  ]
  let withToken = match credentials.sessionToken {
    None => base,
    Some(token) => list.append(item: Header(name: "x-amz-security-token", value: token), onto: base),
  }
  let headers = mergeHeaders(
    headers: list.sort(
      over: normalizedHeaders(input: list.fold(
        over: withToken, from: extraHeaders,
        with: (accumulated: List<Header>, item: Header) => list.prepend(item, onto: accumulated),
      )),
      by: (left: Header, right: Header) => headerLess(left: left, right: right),
    ),
    reversed: [],
  )
  let signedHeaders = signedHeaderNames(headers: headers, accumulated: "")
  let canonical = string.toUpperCase(of: method) + "\n" + canonicalPath(path: canonicalUri, service) + "\n"
    + queryText(params: list.sort(over: queryParams, by: (left: QueryParam, right: QueryParam) => queryLess(left: left, right: right)), accumulated: "")
    + "\n" + canonicalHeaders(headers: headers, accumulated: "") + "\n"
    + signedHeaders + "\n" + payloadHash
  let scope = stamp + "/" + region + "/" + service + "/aws4_request"
  let canonicalDigest = try digest(data: bytes.fromUtf8(of: canonical))
  let toSign = "AWS4-HMAC-SHA256\n" + amzDate + "\n" + scope + "\n" + crypto.encodeHex(of: canonicalDigest)
  let dateKey = try mac(key: bytes.fromUtf8(of: "AWS4" + credentials.secretAccessKey), data: stamp)
  let regionKey = try mac(key: dateKey, data: region)
  let serviceKey = try mac(key: regionKey, data: service)
  let signingKey = try mac(key: serviceKey, data: "aws4_request")
  let signatureBytes = try mac(key: signingKey, data: toSign)
  let signature = crypto.encodeHex(of: signatureBytes)
  return Ok(SignedRequest(
    authorization: "AWS4-HMAC-SHA256 Credential=" + credentials.accessKeyId + "/" + scope
      + ", SignedHeaders=" + signedHeaders + ", Signature=" + signature,
    amzDate: amzDate, payloadHash: payloadHash, signedHeaders: signedHeaders,
  ))
}
