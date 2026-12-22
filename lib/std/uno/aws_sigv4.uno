import "uno:bytes" as bytes
import { type Ordering, Equal } from "uno:core"
import { type Bytes } from "uno:bytes"
import "uno:crypto" as crypto
import "uno:datetime" as datetime
import "uno:int" as int
import "uno:list" as list
import "uno:string" as string

export type AwsCredentials = AwsCredentials(
  accessKeyId: String, secretAccessKey: String, sessionToken: Option<String>,
)
export type QueryParam = QueryParam(key: String, value: String)
export type Header = Header(name: String, value: String)
export type SignedRequest = SignedRequest(
  authorization: String, amzDate: String, payloadHash: String, signedHeaders: String,
)

function plus(a: Int, b: Int): Int {
  return match a + b | Ok(value) => value | Err(_) => panic("SigV4 size overflow")
}
function div(a: Int, b: Int): Int {
  return match a / b | Ok(value) => value | Err(_) => panic("SigV4 division invariant")
}
function rem(a: Int, b: Int): Int {
  return match a % b | Ok(value) => value | Err(_) => panic("SigV4 division invariant")
}
function byteAt(source: Bytes, at: Int): Int {
  return match bytes.readU8(of: source, at: at) {
    Ok(value) => value,
    Err(_) => panic("SigV4 byte index invariant"),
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
function encode(source: Bytes, at: Int, slash: Bool, accumulated: String): String {
  if (at == bytes.length(of: source)) {
    return accumulated
  }
  let octet = byteAt(source: source, at: at)
  let part = if (unreserved(value: octet) == Unreserved || (slash && octet == 47)) {
    produce string.fromCodePoint(of: octet)
  } else {
    produce "%" + hexDigit(value: div(a: octet, b: 16)) + hexDigit(value: rem(a: octet, b: 16))
  }
  return encode(source: source, at: plus(a: at, b: 1), slash: slash, accumulated: accumulated + part)
}
function uriEncode(value: String, slash: Bool): String {
  return encode(source: bytes.fromUtf8(of: value), at: 0, slash: slash, accumulated: "")
}
function queryLess(left: QueryParam, right: QueryParam): Ordering {
  let keyOrder = string.compare(left: uriEncode(value: left.key, slash: false), right: uriEncode(value: right.key, slash: false))
  return match keyOrder {
    Equal => string.compare(left: uriEncode(value: left.value, slash: false), right: uriEncode(value: right.value, slash: false)),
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
        accumulated: accumulated + separator + uriEncode(value: first.key, slash: false)
          + "=" + uriEncode(value: first.value, slash: false),
      )
    },
  }
}
function headerLess(left: Header, right: Header): Ordering {
  return string.compare(left: left.name, right: right.name)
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

function ensureExtraHeaders(headers: List<Header>): void {
  return match headers {
    [] => void,
    [header, ...rest] => {
      let name = string.toLowerCase(of: string.trim(of: header.name))
      if (name == "host" || name == "x-amz-date" || name == "x-amz-security-token") {
        panic("SigV4 reserved headers are added from host, timestamp and credentials")
      }
      ensureExtraHeaders(headers: rest)
      produce void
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
function digest(data: Bytes): Bytes {
  return match crypto.sha256Sync(of: data) {
    Ok(value) => value,
    Err(_) => panic("SigV4 payload exceeds synchronous SHA-256 bounds"),
  }
}
function mac(key: Bytes, data: String): Bytes {
  return match crypto.hmacSha256Sync(key: key, data: bytes.fromUtf8(of: data)) {
    Ok(value) => value,
    Err(_) => panic("SigV4 HMAC input exceeds synchronous bounds"),
  }
}

/// Callers must transmit `host`, `x-amz-date`, and, when present,
/// `x-amz-security-token` exactly as signed. `extraHeaders` excludes these.
export function signRequest(
  method: String, canonicalUri: String, queryParams: List<QueryParam>,
  host: String, extraHeaders: List<Header>, body: Bytes, region: String,
  service: String, credentials: AwsCredentials, timestampEpochSeconds: Int,
): SignedRequest {
  ensureExtraHeaders(headers: extraHeaders)
  let date = datetime.fromEpochSeconds(seconds: timestampEpochSeconds)
  let amzDate = datetime.formatAwsAmzDate(dt: date)
  let stamp = datetime.formatAwsDateStamp(dt: date)
  let payloadHash = crypto.encodeHex(of: digest(data: body))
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
        over: extraHeaders, from: withToken,
        with: (accumulated: List<Header>, item: Header) => list.append(item: item, onto: accumulated),
      )),
      by: (left: Header, right: Header) => headerLess(left: left, right: right),
    ),
    reversed: [],
  )
  let signedHeaders = signedHeaderNames(headers: headers, accumulated: "")
  let path = if (canonicalUri == "") { produce "/" } else { produce canonicalUri }
  let canonical = method + "\n" + uriEncode(value: path, slash: true) + "\n"
    + queryText(params: list.sort(over: queryParams, by: (left: QueryParam, right: QueryParam) => queryLess(left: left, right: right)), accumulated: "")
    + "\n" + canonicalHeaders(headers: headers, accumulated: "") + "\n"
    + signedHeaders + "\n" + payloadHash
  let scope = stamp + "/" + region + "/" + service + "/aws4_request"
  let toSign = "AWS4-HMAC-SHA256\n" + amzDate + "\n" + scope + "\n"
    + crypto.encodeHex(of: digest(data: bytes.fromUtf8(of: canonical)))
  let dateKey = mac(key: bytes.fromUtf8(of: "AWS4" + credentials.secretAccessKey), data: stamp)
  let regionKey = mac(key: dateKey, data: region)
  let serviceKey = mac(key: regionKey, data: service)
  let signingKey = mac(key: serviceKey, data: "aws4_request")
  let signature = crypto.encodeHex(of: mac(key: signingKey, data: toSign))
  return SignedRequest(
    authorization: "AWS4-HMAC-SHA256 Credential=" + credentials.accessKeyId + "/" + scope
      + ", SignedHeaders=" + signedHeaders + ", Signature=" + signature,
    amzDate: amzDate, payloadHash: payloadHash, signedHeaders: signedHeaders,
  )
}
