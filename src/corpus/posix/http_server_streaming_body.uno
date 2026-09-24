// Oversized request bodies are surfaced after one bounded socket read instead
// of being accumulated in the managed heap. A rejecting application can send
// a framing-safe response and close without draining the advertised body.

import "uno:bytes"
import "uno:string"
import "uno:http" as http
import { type Request, Request, Post, ContentLengthBody } from "uno:http"
import "posix:http_server" as httpServer
import {
  type =Server,
  ClientConnected,
  HttpStreamingRequest,
  ClientClosed,
} from "posix:http_server"
import { type Connection, type WaitTimeout } from "posix:net"
import "posix:net" as net
import "posix:socket" as socket
import { type =Socket } from "posix:socket"

export function main(): Int {
  return match net.capacity(maximumRegistrations: 8) {
    Err(_) => 1,
    Ok(capacity) => match net.bindAddress(host: "127.0.0.1", port: 0) {
      Err(_) => 2,
      Ok(address) => match net.backlog(maximumPending: 4) {
        Err(_) => 3,
        Ok(backlog) => match net.waitTimeout(milliseconds: 2000) {
          Err(_) => 4,
          Ok(timeout) => match httpServer.create(
            capacity: capacity, address: address, backlog: backlog,
          ) {
            Err(_) => 5,
            Ok(=server) => match httpServer.localPort(server: server) {
              ServerPortFailed(=next, _) => finishServer(server: next, code: 6),
              ServerPort(=next, port) => match socket.connect(
                host: "127.0.0.1", port: port, timeoutMilliseconds: 2000,
              ) {
                Err(_) => finishServer(server: next, code: 7),
                Ok(=client) => sendLargeHead(
                  server: next, client: client, timeout: timeout,
                ),
              },
            },
          },
        },
      },
    },
  }
}

function sendLargeHead(server: =Server, client: =Socket, timeout: WaitTimeout): Int {
  return match socket.write(
    socket: client,
    contents: bytes.fromUtf8(of:
      "POST /git/o/r.git/git-upload-pack HTTP/1.1\u{D}\n" +
      "Host: localhost\u{D}\nContent-Length: 1048577\u{D}\n\u{D}\nabc",
    ),
  ) {
    SocketWriteFailed(_) => finishServer(server: server, code: 8),
    SocketWritten(=written) => awaitStreaming(
      server: server, client: written, timeout: timeout, remaining: 10,
    ),
  }
}

function awaitStreaming(
  server: =Server,
  client: =Socket,
  timeout: WaitTimeout,
  remaining: Int,
): Int {
  if (remaining == 0) { return finish(server: server, client: client, code: 9) }
  return match httpServer.next(server: server, timeout: timeout) {
    EventReady(=next, ClientConnected(_)) => awaitStreaming(
      server: next, client: client, timeout: timeout, remaining: previous(value: remaining),
    ),
    EventReady(=next, HttpStreamingRequest(
      connection,
      request,
      ContentLengthBody(bodyRemaining),
    )) =>
      verifyAndReject(
        server: next,
        client: client,
        connection: connection,
        request: request,
        bodyRemaining: bodyRemaining,
        timeout: timeout,
      ),
    EventReady(=next, _) | ServerWaitTimedOut(=next) => awaitStreaming(
      server: next, client: client, timeout: timeout, remaining: previous(value: remaining),
    ),
    ServerFailed(=next, _) => finish(server: next, client: client, code: 10),
  }
}

function verifyAndReject(
  server: =Server,
  client: =Socket,
  connection: Connection,
  request: Request,
  bodyRemaining: Int,
  timeout: WaitTimeout,
): Int {
  let valid = match request {
    Request(
      method: Post,
      version: _,
      path: "/git/o/r.git/git-upload-pack",
      query: "",
      headers: _,
      body: body,
      host: Some("localhost"),
    ) => bodyRemaining == 1048574 && bytes.toIntList(of: body) == [97, 98, 99],
    _ => false,
  }
  if (!valid) { return finish(server: server, client: client, code: 11) }
  return match http.textResponse(
    status: 413,
    reason: "Payload Too Large",
    contentType: "text/plain; charset=utf-8",
    body: "too large\n",
  ) {
    Err(_) => finish(server: server, client: client, code: 12),
    Ok(response) => match httpServer.respond(
      server: server,
      connection: connection,
      response: response,
      date: "Thu, 01 Jan 1970 00:00:00 GMT",
    ) {
      ActionRejected(=next, _) => finish(server: next, client: client, code: 13),
      ActionAccepted(=next) => awaitClose(
        server: next, client: client, timeout: timeout, remaining: 10,
      ),
    },
  }
}

function awaitClose(
  server: =Server,
  client: =Socket,
  timeout: WaitTimeout,
  remaining: Int,
): Int {
  if (remaining == 0) { return finish(server: server, client: client, code: 14) }
  return match httpServer.next(server: server, timeout: timeout) {
    EventReady(=next, ClientClosed(_)) => readResponse(server: next, client: client),
    EventReady(=next, _) | ServerWaitTimedOut(=next) => awaitClose(
      server: next, client: client, timeout: timeout, remaining: previous(value: remaining),
    ),
    ServerFailed(=next, _) => finish(server: next, client: client, code: 15),
  }
}

function readResponse(server: =Server, client: =Socket): Int {
  return match socket.read(socket: client, maximumBytes: 4096) {
    SocketReadFailed(_) => finishServer(server: server, code: 16),
    SocketEnd(=next) => finish(server: server, client: next, code: 16),
    SocketData(=next, contents) => match bytes.toUtf8(of: contents) {
      Some(text) => if (contains(text: text, needle: "HTTP/1.1 413 Payload Too Large") == 1) {
        produce finish(server: server, client: next, code: 0)
      } else {
        produce finish(server: server, client: next, code: 17)
      },
      None => finish(server: server, client: next, code: 18),
    },
  }
}

function contains(text: String, needle: String): Int {
  return containsAt(text: text, needle: needle, at: 0)
}

function containsAt(text: String, needle: String, at: Int): Int {
  let end = match at + string.length(of: needle) | Err(_) => string.length(of: text) | Ok(value) => value
  if (end <= string.length(of: text)
    && string.slice(of: text, from: at, to: end) == needle) { return 1 }
  if (at >= string.length(of: text)) { return 0 }
  return match at + 1 | Err(_) => 0 | Ok(next) => containsAt(text: text, needle: needle, at: next)
}

function previous(value: Int): Int {
  return match value - 1 | Ok(next) => next | Err(_) => 0
}

function finish(server: =Server, client: =Socket, code: Int): Int {
  return match socket.close(socket: client) {
    Ok(_) | Err(_) => finishServer(server: server, code: code),
  }
}

function finishServer(server: =Server, code: Int): Int {
  return match httpServer.close(server: server) | Ok(_) | Err(_) => code
}
