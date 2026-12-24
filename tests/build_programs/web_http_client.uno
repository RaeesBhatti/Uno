import "web:net/http_client" as http
import {
  type Request,
  Other,
  type Response,
  type Header,
  Header,
  type HttpClientError,
  Post,
  Get,
  Head,
} from "web:net/http_client"

export type Outcome =
  | Succeeded
  | Failed

export type Report =
  | Report(status: Int, outcome: Outcome, body: String, header: Option<String>)

export async function send(url: String): AsyncResult<Response, HttpClientError> {
  let input = try http.request(
      method: Post,
      url,
      headers: [Header(name: "X-Repeat", value: "one"), Header(name: "X-Repeat", value: "two"), Header(name: "x-repeat", value: "three")],
      body: "emitted request",
    )
  return await http.fetch(input: input)
}

export function report(response: Response): Result<Report, HttpClientError> {
  let header = try http.getHeader(headers: response.headers, name: "X-RESULT")
  return Ok(
    Report(
      status: http.status(response),
      outcome: http.toBool(of: response) ? Succeeded : Failed,
      body: http.text(response),
      header,
    ),
  )
}

export function lookup(headers: List<Header>, name: String): Result<Option<String>, HttpClientError> {
  return http.getHeader(headers, name)
}

export async function sendGet(url: String): AsyncResult<Response, HttpClientError> {
  return await http.fetch(input: http.get(url: url, headers: []))
}

export async function sendHead(url: String): AsyncResult<Response, HttpClientError> {
  return await http.fetch(input: http.head(url: url, headers: []))
}

export async function sendInvalidHeader(url: String): AsyncResult<Response, HttpClientError> {
  return await http.fetch(
    input: http.post(url, headers: [Header(name: "x-bad", value: "first\nsecond")], body: ""),
  )
}

export function main(): Int {
  return 0
}

export function make(url: String, method: String, body: String): Result<Request, HttpClientError> {
  return http.request(method: Other(name: method), url: url, headers: [], body: body)
}

export function makeGet(url: String, body: String): Result<Request, HttpClientError> {
  return http.request(method: Get, url: url, headers: [], body: body)
}

export function makeHead(url: String, body: String): Result<Request, HttpClientError> {
  return http.request(method: Head, url: url, headers: [], body: body)
}
