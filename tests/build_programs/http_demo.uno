import "uno:bytes"
import "uno:http" as http
import {
  RequestReady,
  StreamingRequestReady,
  ContentLengthBody,
  ChunkedBody,
  NeedMore,
  Rejected,
  Request,
  Post,
  KeepAlive,
  type Feed,
  type HttpError,
} from "uno:http"

export function main(): Result<Int, HttpError> {
  let prefix = bytes.fromUtf8(
    of: "POST /todos?open=1 HTTP/1.1\u{D}\nHost: example.test\u{D}\nContent-Length: 3\u{D}\n\u{D}\na",
  )
  let prefixCode = match http.feed(buffer: prefix) | NeedMore => 0 | _ => 1
  if (prefixCode != 0) {
    return Ok(prefixCode)
  }
  let complete = bytes.concat(
    left: prefix,
    right: bytes.fromIntList(of: [0, 255]),
  )
  let requestCode = verifyRequest(feed: http.feed(buffer: complete))
  if (requestCode != 0) {
    return Ok(requestCode)
  }
  let duplicateLength = bytes.fromUtf8(
    of: "POST / HTTP/1.1\u{D}\nHost: x\u{D}\nContent-Length: 0\u{D}\nContent-Length: 0\u{D}\n\u{D}\n",
  )
  let duplicateCode = rejectionCode(feed: http.feed(buffer: duplicateLength), failure: 7)
  if (duplicateCode != 0) { return Ok(duplicateCode) }
  let transferEncoding = bytes.fromUtf8(
    of: "POST / HTTP/1.1\u{D}\nHost: x\u{D}\nTransfer-Encoding: chunked\u{D}\n\u{D}\n",
  )
  let transferCode = match http.feed(buffer: transferEncoding) {
    StreamingRequestReady(
      request: Request(method: Post, version: _, path: "/", query: "", headers: _, body: body, host: Some("x")),
      framing: ChunkedBody,
      rest: rest,
    ) => if (bytes.length(of: body) == 0 && bytes.length(of: rest) == 0) { produce 0 } else { produce 8 },
    _ => 8,
  }
  if (transferCode != 0) { return Ok(transferCode) }
  let ambiguousFraming = bytes.fromUtf8(
    of: "POST / HTTP/1.1\u{D}\nHost: x\u{D}\nContent-Length: 0\u{D}\nTransfer-Encoding: chunked\u{D}\n\u{D}\n",
  )
  let ambiguousCode = rejectionCode(feed: http.feed(buffer: ambiguousFraming), failure: 14)
  if (ambiguousCode != 0) { return Ok(ambiguousCode) }
  let missingHost = bytes.fromUtf8(of: "GET / HTTP/1.1\u{D}\n\u{D}\n")
  let hostCode = rejectionCode(feed: http.feed(buffer: missingHost), failure: 9)
  if (hostCode != 0) { return Ok(hostCode) }
  let largePrefix = bytes.fromUtf8(
    of: "POST /git/o/r.git/git-upload-pack HTTP/1.1\u{D}\nHost: example.test\u{D}\nContent-Length: 1048577\u{D}\n\u{D}\nabc",
  )
  let streamingCode = match http.feed(buffer: largePrefix) {
    StreamingRequestReady(
      request: Request(
        method: Post,
        version: _,
        path: "/git/o/r.git/git-upload-pack",
        query: "",
        headers: _,
        body: body,
        host: Some("example.test"),
      ),
      framing: ContentLengthBody(1048574),
      rest: rest,
    ) => if (bytes.toIntList(of: body) == [97, 98, 99]
      && bytes.length(of: rest) == 0) { produce 0 } else { produce 10 },
    _ => 11,
  }
  if (streamingCode != 0) { return Ok(streamingCode) }
  let contentType = try http.header(name: "content-type", value: "application/octet-stream")
  let response = try http.response(
    status: 200,
    reason: "OK",
    headers: [contentType],
    body: bytes.fromIntList(of: [0, 255]),
  )
  let wire = try http.formatResponse(
    response: response,
    connection: KeepAlive,
    date: "Thu, 01 Jan 1970 00:00:00 GMT",
  )
  return if (bytes.length(of: wire) > 2) { produce Ok(0) } else { produce Ok(13) }
}

function verifyRequest(feed: Feed): Int {
  return match feed {
    RequestReady(request: Request(
      method: Post,
      version: _,
      path: "/todos",
      query: "open=1",
      headers: headers,
      body: body,
      host: Some("example.test"),
    ), rest: rest) => {
      if (bytes.length(of: rest) != 0) {
        produce 2
      }
      if (bytes.toIntList(of: body) != [97, 0, 255]) {
        produce 4
      }
      if (http.getHeader(headers: headers, name: "HOST") != Some("example.test")) {
        produce 5
      }
      produce 0
    },
    _ => 3,
  }
}

function rejectionCode(feed: Feed, failure: Int): Int {
  return match feed | Rejected(_) => 0 | _ => failure
}
