// web:net/http_client — outbound HTTP over the optional host Fetch API.
// Each message has one header list. Fetch Headers owns case folding and
// duplicate joining; lookup uses the same host behavior as transmission.

import "uno:string"
import "uno:log" as log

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

/// Only validated names for methods that can carry a body enter this carrier.
type BodyMethod = BodyMethod(private name: String)

/// GET and HEAD have no body field; a bodied request requires a validated method.
/// All constructors are private. Use `request` or the known-method helpers.
export type Request =
  | GetRequest(url: String, private headers: List<Header>)
  | HeadRequest(url: String, private headers: List<Header>)
  | BodiedRequest(private method: BodyMethod, url: String, private headers: List<Header>, body: String)

/// A response can only originate at the Fetch boundary. Body is UTF-8 text.
/// Success is derived from its authoritative status with `toBool`.
export type Response = Response(
  private status: Int,
  statusText: String,
  url: String,
  headers: List<Header>,
  body: String,
)

export type HttpClientError = HttpClientError(message: String)

extern "./http_client_shim.mjs" {
  function fetch as rawFetch(
    method: String,
    url: String,
    headers: List<Header>,
    body: Option<String>,
  ): AsyncResult<Response, HttpClientError>
  function requestMethod as rawRequestMethod(method: String, url: String): Result<String, HttpClientError>
  function getHeader as rawGetHeader(
    headers: List<Header>,
    name: String,
  ): Result<Option<String>, HttpClientError>
}

/// Perform a validated request. No caller body is discarded by transmission.
export async function fetch(input: Request): AsyncResult<Response, HttpClientError> {
  return match input {
    GetRequest(url: url, headers: headers) => await send(method: "GET", url: url, headers: headers, body: None),
    HeadRequest(url: url, headers: headers) => await send(method: "HEAD", url: url, headers: headers, body: None),
    BodiedRequest(method: method, url: url, headers: headers, body: body) => await send(method: method.name, url: url, headers: headers, body: Some(body)),
  }
}

async function send(method: String, url: String, headers: List<Header>, body: Option<String>): AsyncResult<Response, HttpClientError> {
  if (string.length(of: url) == 0) {
    log.error(message: "http_client.fetch: url is empty")
    return Err(HttpClientError(message: "http_client.fetch: url is empty"))
  }
  return await rawFetch(method: method, url: url, headers: headers, body: body)
}

/// Fetch validates and normalizes the method once. An empty input body means
/// absence for GET/HEAD; any nonempty body is an explicit construction error.
export function request(method: Method, url: String, headers: List<Header>, body: String): Result<Request, HttpClientError> {
  let normalized = try rawRequestMethod(method: methodName(method: method), url: url)
  return match normalized {
    "GET" => { try requireNoBody(method: normalized, body: body)
      produce Ok(GetRequest(url: url, headers: headers))
    },
    "HEAD" => { try requireNoBody(method: normalized, body: body)
      produce Ok(HeadRequest(url: url, headers: headers))
    },
    name => Ok(BodiedRequest(method: BodyMethod(name: name), url: url, headers: headers, body: body)),
  }
}

function requireNoBody(method: String, body: String): Result<void, HttpClientError> {
  if (string.length(of: body) != 0) {
    let message = "http_client.request: " + method + " cannot have a body"
    log.error(message: message)
    return Err(HttpClientError(message: message))
  }
  return Ok(void)
}

export function get(url: String, headers: List<Header>): Request {
  return GetRequest(url: url, headers: headers)
}

export function head(url: String, headers: List<Header>): Request {
  return HeadRequest(url: url, headers: headers)
}

export function post(url: String, headers: List<Header>, body: String): Request {
  return BodiedRequest(method: BodyMethod(name: "POST"), url: url, headers: headers, body: body)
}

export function put(url: String, headers: List<Header>, body: String): Request {
  return BodiedRequest(method: BodyMethod(name: "PUT"), url: url, headers: headers, body: body)
}

export function delete(url: String, headers: List<Header>): Request {
  return BodiedRequest(method: BodyMethod(name: "DELETE"), url: url, headers: headers, body: "")
}

/// Case-insensitive Fetch lookup. Repeated values are joined by Fetch Headers.
/// Missing names produce None; invalid names/values produce HttpClientError.
export function getHeader(headers: List<Header>, name: String): Result<Option<String>, HttpClientError> {
  return rawGetHeader(headers: headers, name: name)
}

export function status(response: Response): Int {
  return response.status
}

/// Fetch success is exactly a status in the range 200..299.
export function toBool(of: Response): Bool {
  return of.status >= 200 && of.status < 300
}

/// Body as text, already materialized by Fetch.
export function text(response: Response): String {
  return response.body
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
