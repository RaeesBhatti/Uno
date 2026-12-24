// Real TLS smoke for the native streaming relay. This is intentionally not a
// hermetic gate because it reaches httpbin.org; CI can run it in networked
// environments while the local protocol/bounds tests remain deterministic.

import "uno:bytes"
import { type Request, ChunkedBody } from "uno:http"
import "uno:string"
import "posix:net/http" as httpServer
import {
  type =Server,
  type TransferError,
  type TransferHeader,
  ClientConnected,
  HttpStreamingRequest,
  HttpTransferCompleted,
  HttpTransferFailed,
  TransferPost,
  TransferStarted,
  TransferStartRejected,
  NoExpectation,
} from "posix:net/http"
import "posix:net" as net
import { type Connection, type WaitTimeout } from "posix:net"
import "posix:net/tcp" as socket
import { type =Socket } from "posix:net/tcp"
import "posix:process"
import "posix:io"

/// Report a failed expectation and end the test program with status 1.
function fail(message: String): Never {
  io.eprint(message: message)
  return process.exit(code: 1)
}

export function main(): Int {
  return match net.capacity(maximumRegistrations: 8) {
    Err(_) => 1,
    Ok(capacity) => match net.bindAddress(host: "127.0.0.1", port: 0) {
      Err(_) => 2,
      Ok(address) => match net.backlog(maximumPending: 4) {
        Err(_) => 3,
        Ok(backlog) => match net.waitTimeout(milliseconds: 15000) {
          Err(_) => 4,
          Ok(timeout) => match httpServer.create(
            capacity: capacity, address: address, backlog: backlog,
          ) {
            Err(_) => 5,
            Ok(=opened) => match httpServer.localPort(server: opened) {
              ServerPortFailed(=next, _) => finishServer(server: next, code: 6),
              ServerPort(=next, port) => match socket.connect(
                host: "127.0.0.1", port: port, timeoutMilliseconds: 5000,
              ) {
                Err(_) => finishServer(server: next, code: 7),
                Ok(=client) => sendRequest(server: next, client: client, timeout: timeout),
              },
            },
          },
        },
      },
    },
  }
}

function sendRequest(server: =Server, client: =Socket, timeout: WaitTimeout): Int {
  return match socket.write(
    socket: client,
    contents: bytes.fromUtf8(of:
      "POST /relay HTTP/1.1\u{D}\nHost: localhost\u{D}\n" +
      "Transfer-Encoding: chunked\u{D}\nContent-Type: application/octet-stream\u{D}\n" +
      "Connection: close\u{D}\n\u{D}\n" +
      "3\u{D}\nabc\u{D}\n3\u{D}\ndef\u{D}\n0\u{D}\nX-Test: done\u{D}\n\u{D}\n",
    ),
  ) {
    SocketWriteFailed(_) => finishServer(server: server, code: 8),
    SocketWritten(=next) => awaitRequest(
      server: server, client: next, timeout: timeout, remaining: 10,
    ),
  }
}

function awaitRequest(
  server: =Server,
  client: =Socket,
  timeout: WaitTimeout,
  remaining: Int,
): Int {
  if (remaining == 0) { return finish(server: server, client: client, code: 9) }
  return match httpServer.next(server: server, timeout: timeout) {
    EventReady(=next, ClientConnected(_)) => awaitRequest(
      server: next, client: client, timeout: timeout, remaining: previous(value: remaining),
    ),
    EventReady(=next, HttpStreamingRequest(connection, request, ChunkedBody)) => startRelay(
      server: next, client: client, connection: connection, request: request, timeout: timeout,
    ),
    EventReady(=next, _) | ServerWaitTimedOut(=next) => awaitRequest(
      server: next, client: client, timeout: timeout, remaining: previous(value: remaining),
    ),
    ServerFailed(=next, _) => finish(server: next, client: client, code: 10),
  }
}

function startRelay(
  server: =Server,
  client: =Socket,
  connection: Connection,
  request: Request,
  timeout: WaitTimeout,
): Int {
  return match httpServer.transferRequest(
    method: TransferPost,
    url: "https://httpbin.org/post",
    headers: [
      requireHeader(result: httpServer.transferHeader(
        name: "user-agent", value: "uno-http-relay-smoke/1",
      )),
      requireHeader(result: httpServer.transferHeader(
        name: "content-type", value: "application/octet-stream",
      )),
    ],
    initialBody: request.body,
    framing: ChunkedBody,
    expectation: NoExpectation,
    timeoutMilliseconds: 10000,
    maximumRequestBytes: 1048576,
    maximumResponseBytes: 1048576,
  ) {
    Err(_) => finish(server: server, client: client, code: 11),
    Ok(request) => match httpServer.transferHttps(
      server: server, connection: connection, request: request,
    ) {
      TransferStartRejected(=next, _) => finish(server: next, client: client, code: 12),
      TransferStarted(=next) => awaitRelay(
        server: next, client: client, timeout: timeout, remaining: 10,
      ),
    },
  }
}

function awaitRelay(
  server: =Server,
  client: =Socket,
  timeout: WaitTimeout,
  remaining: Int,
): Int {
  if (remaining == 0) { return finish(server: server, client: client, code: 13) }
  return match httpServer.next(server: server, timeout: timeout) {
    EventReady(=next, HttpTransferCompleted(_, 200, 6, downloaded)) => if (downloaded > 0) {
      produce readResponse(server: next, client: client)
    } else {
      produce finish(server: next, client: client, code: 14)
    },
    EventReady(=next, HttpTransferFailed(_, _)) => finish(server: next, client: client, code: 15),
    EventReady(=next, _) | ServerWaitTimedOut(=next) => awaitRelay(
      server: next, client: client, timeout: timeout, remaining: previous(value: remaining),
    ),
    ServerFailed(=next, _) => finish(server: next, client: client, code: 16),
  }
}

function readResponse(server: =Server, client: =Socket): Int {
  return match socket.read(socket: client, maximumBytes: 1048576) {
    SocketReadFailed(_) => finishServer(server: server, code: 17),
    SocketEnd(=next) => finish(server: server, client: next, code: 18),
    SocketData(=next, contents) => match bytes.toUtf8(of: contents) {
      Some(text) => if (startsWith(text: text, prefix: "HTTP/1.1 200 OK") == 1
        && contains(text: text, needle: "abcdef") == 1) {
        produce finish(server: server, client: next, code: 0)
      } else {
        produce finish(server: server, client: next, code: 19)
      },
      None => finish(server: server, client: next, code: 20),
    },
  }
}

function requireHeader(
  result: Result<TransferHeader, TransferError>,
): TransferHeader {
  return match result | Err(error) => fail(message: inspect(error)) | Ok(value) => value
}

function startsWith(text: String, prefix: String): Int {
  if (string.length(of: text) < string.length(of: prefix)) { return 0 }
  return if (string.slice(of: text, from: 0, to: string.length(of: prefix)) == prefix) {
    produce 1
  } else {
    produce 0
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
