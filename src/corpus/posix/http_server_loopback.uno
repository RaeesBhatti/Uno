import "uno:bytes"
import "uno:http" as http
import { type Request, Request, Get } from "uno:http"
import "posix:http_server" as httpServer
import {
  type =Server,
  ClientConnected,
  HttpRequest,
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
            capacity: capacity,
            address: address,
            backlog: backlog,
          ) {
            Err(_) => 5,
            Ok(=opened) => withServer(server: opened, timeout: timeout),
          },
        },
      },
    },
  }
}

function withServer(server: =Server, timeout: WaitTimeout): Int {
  return match httpServer.localPort(server: server) {
    ServerPortFailed(=next, _) => finishServer(server: next, code: 6),
    ServerPort(=next, port) => match socket.connect(
      host: "127.0.0.1",
      port: port,
      timeoutMilliseconds: 2000,
    ) {
      Err(_) => finishServer(server: next, code: 7),
      Ok(=client) => sendRequest(server: next, client: client, timeout: timeout),
    },
  }
}

function sendRequest(server: =Server, client: =Socket, timeout: WaitTimeout): Int {
  return match socket.write(
    socket: client,
    contents: bytes.fromUtf8(
      of: "GET /health HTTP/1.1\u{D}\nHost: localhost\u{D}\nConnection: close\u{D}\n\u{D}\n",
    ),
  ) {
    SocketWriteFailed(_) => finishServer(server: server, code: 8),
    SocketWritten(=written) => awaitAccept(
      server: server,
      client: written,
      timeout: timeout,
      remaining: 10,
    ),
  }
}

function awaitAccept(
  server: =Server,
  client: =Socket,
  timeout: WaitTimeout,
  remaining: Int,
): Int {
  if (remaining == 0) {
    return finish(server: server, client: client, code: 9)
  }
  return match httpServer.next(server: server, timeout: timeout) {
    EventReady(=next, ClientConnected(_)) => awaitRequest(
      server: next,
      client: client,
      timeout: timeout,
      remaining: 10,
    ),
    EventReady(=next, _) => awaitAccept(
      server: next,
      client: client,
      timeout: timeout,
      remaining: previous(value: remaining),
    ),
    ServerWaitTimedOut(=next) => awaitAccept(
      server: next,
      client: client,
      timeout: timeout,
      remaining: previous(value: remaining),
    ),
    ServerFailed(=next, _) => finish(server: next, client: client, code: 10),
  }
}

function awaitRequest(
  server: =Server,
  client: =Socket,
  timeout: WaitTimeout,
  remaining: Int,
): Int {
  if (remaining == 0) {
    return finish(server: server, client: client, code: 11)
  }
  return match httpServer.next(server: server, timeout: timeout) {
    EventReady(=next, HttpRequest(connection, request)) => verifyAndRespond(
      server: next,
      client: client,
      connection: connection,
      request: request,
      timeout: timeout,
    ),
    EventReady(=next, _) => awaitRequest(
      server: next,
      client: client,
      timeout: timeout,
      remaining: previous(value: remaining),
    ),
    ServerWaitTimedOut(=next) => awaitRequest(
      server: next,
      client: client,
      timeout: timeout,
      remaining: previous(value: remaining),
    ),
    ServerFailed(=next, _) => finish(server: next, client: client, code: 12),
  }
}

function verifyAndRespond(
  server: =Server,
  client: =Socket,
  connection: Connection,
  request: Request,
  timeout: WaitTimeout,
): Int {
  let requestCode = match request {
    Request(method: Get, version: _, path: "/health", query: "", headers: _, body: body, host: _) =>
      if (bytes.length(of: body) == 0) { produce 0 } else { produce 13 },
    _ => 14,
  }
  if (requestCode != 0) {
    return finish(server: server, client: client, code: requestCode)
  }
  return match http.textResponse(
    status: 200,
    reason: "OK",
    contentType: "text/plain; charset=utf-8",
    body: "ok\n",
  ) {
    Err(_) => finish(server: server, client: client, code: 15),
    Ok(response) => match httpServer.respond(
      server: server,
      connection: connection,
      response: response,
      date: "Thu, 01 Jan 1970 00:00:00 GMT",
    ) {
      ActionRejected(=next, _) => finish(server: next, client: client, code: 16),
      ActionAccepted(=next) => awaitFlush(
        server: next,
        client: client,
        timeout: timeout,
        remaining: 10,
      ),
    },
  }
}

function awaitFlush(
  server: =Server,
  client: =Socket,
  timeout: WaitTimeout,
  remaining: Int,
): Int {
  if (remaining == 0) {
    return finish(server: server, client: client, code: 17)
  }
  return match httpServer.next(server: server, timeout: timeout) {
    EventReady(=next, ClientClosed(_)) => readResponse(server: next, client: client),
    EventReady(=next, _) => awaitFlush(
      server: next,
      client: client,
      timeout: timeout,
      remaining: previous(value: remaining),
    ),
    ServerWaitTimedOut(=next) => awaitFlush(
      server: next,
      client: client,
      timeout: timeout,
      remaining: previous(value: remaining),
    ),
    ServerFailed(=next, _) => finish(server: next, client: client, code: 18),
  }
}

function readResponse(server: =Server, client: =Socket): Int {
  return match socket.read(socket: client, maximumBytes: 4096) {
    SocketReadFailed(_) => finishServer(server: server, code: 19),
    SocketEnd(=next) => finish(server: server, client: next, code: 20),
    SocketData(=next, contents) => match bytes.toUtf8(of: contents) {
      Some(text) => if (text == "HTTP/1.1 200 OK\u{D}\nDate: Thu, 01 Jan 1970 00:00:00 GMT\u{D}\nConnection: close\u{D}\nContent-Length: 3\u{D}\ncontent-type: text/plain; charset=utf-8\u{D}\n\u{D}\nok\n") {
        produce finish(server: server, client: next, code: 0)
      } else {
        produce finish(server: server, client: next, code: 21)
      },
      None => finish(server: server, client: next, code: 22),
    },
  }
}

function previous(value: Int): Int {
  return match value - 1 | Ok(next) => next | Err(_) => 0
}

function finish(server: =Server, client: =Socket, code: Int): Int {
  return match socket.close(socket: client) {
    Ok(_) => finishServer(server: server, code: code),
    Err(_) => finishServer(server: server, code: code),
  }
}

function finishServer(server: =Server, code: Int): Int {
  return match httpServer.close(server: server) {
    Ok(_) => code,
    Err(_) => code,
  }
}
