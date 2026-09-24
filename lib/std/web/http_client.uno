// web:http_client — outbound HTTP over host fetch (Web Fetch API).
//
// Shaped after the Fetch API (Request / Response / fetch):
//   https://developer.mozilla.org/en-US/docs/Web/API/Request
//   https://developer.mozilla.org/en-US/docs/Web/API/Response
//   https://developer.mozilla.org/en-US/docs/Web/API/Window/fetch
//
// `headers` is a Dict for lookup; `headersRaw` is the ordered multi-value list
// on the wire. Constructors keep them in sync from a single input.

import "uno:string"
import "uno:list"
import "uno:dict"
import { type Dict, type Entry, Entry } from "uno:dict"

// ── Types ──────────────────────────────────────────────────────────────

export type Method =
  | Get
  | Post
  | Put
  | Delete
  | Head
  | Options
  | Patch
  | Other(name: String)

export type Header = Header(name: String, value: String)

/// Subset of the Fetch `RequestInit` dictionary (all fields required — no defaults).
export type RequestInit = RequestInit(
  method: Method,
  headers: Dict<String, String>,
  body: String,
)

/// Outbound request. URL is absolute (scheme + host + path + query).
export type Request = Request(
  method: Method,
  url: String,
  headers: Dict<String, String>,
  headersRaw: List<Header>,
  body: String,
)

/// Host response. Body is already read as UTF-8 text (no streaming yet).
export type Response = Response(
  ok: Bool,
  status: Int,
  statusText: String,
  url: String,
  headers: Dict<String, String>,
  headersRaw: List<Header>,
  body: String,
)

export type HttpClientError = HttpClientError(message: String)

/// Wire payload from the host before Dict/`ok` derivation.
type WireResponse = WireResponse(
  status: Int,
  statusText: String,
  url: String,
  headersRaw: List<Header>,
  body: String,
)

// ── Host boundary ──────────────────────────────────────────────────────

extern "./http_client_shim.mjs" {
  function fetch as rawFetch(
    method: String,
    url: String,
    headersRaw: List<Header>,
    body: String,
  ): AsyncResult<WireResponse, HttpClientError>
}

// ── fetch ──────────────────────────────────────────────────────────────

/// Perform a request. GET/HEAD omit the body on the wire.
export async function fetch(input: Request): AsyncResult<Response, HttpClientError> {
  if (string.length(of: input.url) == 0) {
    return Err(HttpClientError(message: "url is empty"))
  }
  let wire = try await rawFetch(
    method: methodName(method: input.method),
    url: input.url,
    headersRaw: input.headersRaw,
    body: input.body,
  )
  return Ok(responseFromWire(wire: wire))
}

// ── Request construction (new Request(url, init)) ──────────────────────

/// Like `new Request(url, init)`.
export function request(url: String, init: RequestInit): Request {
  return Request(
    method: init.method,
    url: url,
    headers: init.headers,
    headersRaw: rawFromDict(headers: init.headers),
    body: init.body,
  )
}

/// Build a headers dict from pairs (later entries win). Like `new Headers(init)`.
export function headers(init: List<Header>): Dict<String, String> {
  return dictFromRaw(raw: init)
}

/// Empty headers dict.
export let emptyHeaders: Dict<String, String> = dict.from(entries: [])

export function get(url: String, headers: Dict<String, String>): Request {
  return request(url: url, init: RequestInit(method: Get, headers: headers, body: ""))
}

export function head(url: String, headers: Dict<String, String>): Request {
  return request(url: url, init: RequestInit(method: Head, headers: headers, body: ""))
}

export function post(url: String, headers: Dict<String, String>, body: String): Request {
  return request(url: url, init: RequestInit(method: Post, headers: headers, body: body))
}

export function put(url: String, headers: Dict<String, String>, body: String): Request {
  return request(url: url, init: RequestInit(method: Put, headers: headers, body: body))
}

export function delete(url: String, headers: Dict<String, String>): Request {
  return request(url: url, init: RequestInit(method: Delete, headers: headers, body: ""))
}

// ── Response helpers ───────────────────────────────────────────────────

/// Body as text. (Already materialized; mirrors `Response.text()`.)
export function text(response: Response): String {
  return response.body
}

// ── Private ────────────────────────────────────────────────────────────

function responseFromWire(wire: WireResponse): Response {
  return Response(
    ok: wire.status >= 200 && wire.status < 300,
    status: wire.status,
    statusText: wire.statusText,
    url: wire.url,
    headers: dictFromRaw(raw: wire.headersRaw),
    headersRaw: wire.headersRaw,
    body: wire.body,
  )
}

function rawFromDict(headers: Dict<String, String>): List<Header> {
  return list.map(
    over: dict.toList(dict: headers),
    transform: (e: Entry<String, String>) => Header(name: e.key, value: e.value),
  )
}

function dictFromRaw(raw: List<Header>): Dict<String, String> {
  return foldRaw(raw: raw, into: dict.from(entries: []))
}

function foldRaw(raw: List<Header>, into: Dict<String, String>): Dict<String, String> {
  return match raw {
    [] => into,
    [h, ...rest] => foldRaw(
      raw: rest,
      into: dict.insert(dict: into, key: h.name, value: h.value),
    ),
  }
}

function methodName(method: Method): String {
  return match method {
    Get => "GET",
    Post => "POST",
    Put => "PUT",
    Delete => "DELETE",
    Head => "HEAD",
    Options => "OPTIONS",
    Patch => "PATCH",
    Other(name) => name,
  }
}
