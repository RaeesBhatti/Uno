// Streaming HTTP bodies end to end: the chunked/SSE/multipart codec in
// uno:http, chunked and SSE responses plus incremental request bodies over a
// real loopback posix:net/http, and, when UNO_HTTP_STREAM_URL names an
// HTTPS fixture (UNO_TLS_CA_BUNDLE trusting it), pull-based
// posix:net/http_client streams with cancellation.

import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "uno:int"
import "uno:list"
import "uno:string"
import "uno:http" as http
import {
  type HttpError,
  type Header,
  type MultipartEvent,
  type MultipartParser,
  KeepAlive,
  Close,
  SseEvent,
  PartStart,
  PartData,
  PartEnd,
  MultipartDone,
} from "uno:http"
import "posix:env" as env
import "posix:io" as io
import "posix:net/http" as httpServer
import {
  type =Server,
  type =ActionStep,
  type ClientEvent,
  ActionAccepted,
  ActionRejected,
  ProtocolError,
  ResponseTooLarge,
  InvalidServerState,
  HttpRequest,
  HttpStreamingRequest,
  HttpRejected,
  HttpBodyChunk,
  HttpBodyEnd,
  HttpResponseDrained,
  ClientClosed,
} from "posix:net/http"
import "posix:net/http_client" as httpClient
import {
  type =StreamTask,
  HttpGet,
  StreamStarted,
  StreamStartFailed,
  StreamPending,
  StreamHead,
  StreamBodyChunk,
  StreamCompleted,
  StreamFailed,
  RequestCancelled,
  RequestCancelFailed,
} from "posix:net/http_client"
import "posix:net" as net
import {
  type =Reactor,
  type Connection,
  type Event,
  type WaitTimeout,
  Ready,
  WaitTimedOut,
  ReactorWaitFailed,
} from "posix:net"
import "posix:net/tcp" as socket
import { type =Socket, type =WriteStep, SocketWritten, SocketWriteFailed } from "posix:net/tcp"

export function main(): Int {
  let codec = match codecChecks() {
    Ok(code) => code,
    Err(error) => {
      io.eprint(message: "codec check failed: " + inspect(error))
      produce 199
    },
  }
  if (codec != 0) { return codec }
  let loopback = loopbackChecks()
  if (loopback != 0) { return loopback }
  return clientStreamChecks()
}



type =Outcome = Outcome(server: =Server, code: Int)

function loopbackChecks(): Int {
  return match net.capacity(maximumRegistrations: 16) {
    Err(_) => 200,
    Ok(capacity) => match net.bindAddress(host: "127.0.0.1", port: 0) {
      Err(_) => 201,
      Ok(address) => match net.backlog(maximumPending: 8) {
        Err(_) => 202,
        Ok(backlog) => match net.waitTimeout(milliseconds: 100) {
          Err(_) => 203,
          Ok(timeout) => match httpServer.create(capacity: capacity, address: address, backlog: backlog) {
            Err(_) => 204,
            Ok(=server) => match httpServer.localPort(server: server) {
              ServerPortFailed(=next, _) => closeServer(server: next, code: 205),
              ServerPort(=next, port) => runScenarios(
                server: next, port: port, timeout: timeout, scenarios: allScenarios,
              ),
            },
          },
        },
      },
    },
  }
}

type Scenario =
  | ChunkedKeepAlive
  | ServerSentEvents
  | ChunkedRejections
  | ContentLengthUpload
  | ChunkedUpload
  | ChunkedUploadLimits
  /// Chunked framing received with the head that `beginStreamingBody` must
  /// reject before delivering anything.
  | MalformedChunkedBody(framing: String)
  | PipelinedAfterChunkedBody
  | ChunkQueueLimit

let nul: String = string.fromCodePoint(of: 0)

let allScenarios: List<Scenario> = [
  ChunkedKeepAlive, ServerSentEvents, ChunkedRejections,
  ContentLengthUpload, ChunkedUpload, ChunkedUploadLimits,
  MalformedChunkedBody(framing: "5;ext=a\n" + nul + "\u{D}bad\u{D}\nhello\u{D}\n0\u{D}\n\u{D}\n"),
  MalformedChunkedBody(framing: "5;ext=a\nb\u{D}\nhello\u{D}\n0\u{D}\n\u{D}\n"),
  MalformedChunkedBody(framing: "5;ext=" + string.fromCodePoint(of: 233) + "\u{D}\nhello\u{D}\n0\u{D}\n\u{D}\n"),
  MalformedChunkedBody(framing: "5\u{D}\nhello\u{D}\n0\u{D}\n:empty-name\u{D}\n\u{D}\n"),
  MalformedChunkedBody(framing: "5\u{D}\nhello\u{D}\n0\u{D}\n obs-folded: yes\u{D}\n\u{D}\n"),
  MalformedChunkedBody(framing: "5\u{D}\nhello\u{D}\n0\u{D}\nbad header name: val\u{D}\n\u{D}\n"),
  PipelinedAfterChunkedBody,
  ChunkQueueLimit,
]

function runScenarios(
  server: =Server,
  port: Int,
  timeout: WaitTimeout,
  scenarios: List<Scenario>,
): Int {
  return match scenarios {
    [] => closeServer(server: server, code: 0),
    [scenario, ...rest] => match socket.connect(host: "127.0.0.1", port: port, timeoutMilliseconds: 3000) {
      Err(_) => closeServer(server: server, code: 206),
      Ok(=connected) => match runScenario(server: server, client: connected, timeout: timeout, scenario: scenario) {
        Outcome(=next, 0) => runScenarios(server: next, port: port, timeout: timeout, scenarios: rest),
        Outcome(=next, code) => {
          io.eprint(message: "scenario " + inspect(scenario) + " failed with " + int.toString(of: code))
          produce closeServer(server: next, code: code)
        },
      },
    },
  }
}

function closeServer(server: =Server, code: Int): Int {
  return match httpServer.close(server: server) | Ok(_) => code | Err(_) => 207
}

let date: String = "Thu, 01 Jan 1970 00:00:00 GMT"

/// One server-side action. `Rejects` expects the wrapped action to be refused
/// while leaving the connection usable.
type Step =
  | BeginChunked
  | SendChunk(text: String)
  | SendBytes(size: Int)
  | Finish
  | BeginSse(headers: List<Header>)
  | SendSse(event: SseEvent)
  | Respond(status: Int, reason: String, body: String)
  | BeginBody(maximumBytes: Int)
  | CloseClient
  | Pump
  | Rejects(step: Step)
  | RejectsAsTooLarge(step: Step)

type =Performed = Performed(
  server: =Server,
  connection: Option<Connection>,
  events: List<ClientEvent>,
  failure: Option<String>,
)

/// Run `steps`. The first request event fixes the scenario's connection; a
/// request on any other connection fails the scenario, so keep-alive reuse
/// of one TCP connection is checked by every exchange.
function perform(
  server: =Server,
  connection: Option<Connection>,
  steps: List<Step>,
  timeout: WaitTimeout,
  reversed: List<ClientEvent>,
): =Performed {
  return match steps {
    [] => Performed(server: server, connection: connection, events: list.reverse(of: reversed), failure: None),
    [Pump, ...rest] => match pump(server: server, timeout: timeout, reversed: reversed, budget: 2000) {
      Performed(=next, _, events, None) => {
        let seen = match connection | Some(found) => Some(found) | None => requestConnection(events: events)
        let foreign = match seen {
          None => false,
          Some(found) => match requestConnection(events: events) {
            None => false,
            Some(requested) => requested != found,
          },
        }
        produce if (foreign) {
          produce Performed(
            server: next, connection: seen, events: events,
            failure: Some("a request arrived on a different connection"),
          )
        } else {
          produce perform(
            server: next, connection: seen, steps: rest, timeout: timeout,
            reversed: list.reverse(of: events),
          )
        }
      },
      Performed(=next, _, events, failure) => Performed(
        server: next, connection: connection, events: events, failure: failure,
      ),
    },
    [step, ...rest] => match connection {
      None => Performed(
        server: server, connection: connection, events: list.reverse(of: reversed),
        failure: Some(inspect(step) + " before any request"),
      ),
      Some(found) => match step {
        RejectsAsTooLarge(inner) => match apply(server: server, connection: found, step: inner) {
          ActionRejected(=next, ResponseTooLarge(_, _)) => perform(
            server: next, connection: Some(found), steps: rest, timeout: timeout, reversed: reversed,
          ),
          ActionRejected(=next, error) => Performed(
            server: next, connection: Some(found), events: list.reverse(of: reversed),
            failure: Some(inspect(inner) + " rejected without ResponseTooLarge: " + inspect(error)),
          ),
          ActionAccepted(=next) => Performed(
            server: next, connection: Some(found), events: list.reverse(of: reversed),
            failure: Some("expected ResponseTooLarge for " + inspect(inner)),
          ),
        },
        Rejects(inner) => match apply(server: server, connection: found, step: inner) {
          ActionRejected(=next, _) => perform(
            server: next, connection: Some(found), steps: rest, timeout: timeout, reversed: reversed,
          ),
          ActionAccepted(=next) => Performed(
            server: next, connection: Some(found), events: list.reverse(of: reversed),
            failure: Some("expected rejection of " + inspect(inner)),
          ),
        },
        _ => match apply(server: server, connection: found, step: step) {
          ActionAccepted(=next) => perform(
            server: next, connection: Some(found), steps: rest, timeout: timeout, reversed: reversed,
          ),
          ActionRejected(=next, error) => Performed(
            server: next, connection: Some(found), events: list.reverse(of: reversed),
            failure: Some(inspect(step) + " rejected: " + inspect(error)),
          ),
        },
      },
    },
  }
}

function apply(server: =Server, connection: Connection, step: Step): =ActionStep {
  return match step {
    BeginChunked => match http.header(name: "content-type", value: "text/plain") {
      Err(error) => ActionRejected(server: server, error: ProtocolError(error: error)),
      Ok(contentType) => httpServer.beginChunkedResponse(
        server: server, connection: connection, status: 200, reason: "OK",
        headers: [contentType], date: date,
      ),
    },
    SendChunk(text) => httpServer.sendChunk(
      server: server, connection: connection, chunk: bytes.fromUtf8(of: text),
    ),
    SendBytes(size) => httpServer.sendChunk(
      server: server, connection: connection, chunk: uploadBody(size: size),
    ),
    Finish => httpServer.finishChunkedResponse(server: server, connection: connection),
    BeginSse(headers) => httpServer.beginSseResponse(
      server: server, connection: connection, headers: headers, date: date,
    ),
    SendSse(event) => httpServer.sendSseEvent(server: server, connection: connection, event: event),
    Respond(status, reason, body) => match http.textResponse(
      status: status, reason: reason, contentType: "text/plain", body: body,
    ) {
      Err(error) => ActionRejected(server: server, error: ProtocolError(error: error)),
      Ok(response) => httpServer.respond(
        server: server, connection: connection, response: response, date: date,
      ),
    },
    BeginBody(maximumBytes) => httpServer.beginStreamingBody(
      server: server, connection: connection, maximumBodyBytes: maximumBytes,
    ),
    CloseClient => httpServer.closeClient(server: server, connection: connection),
    Pump | Rejects(_) | RejectsAsTooLarge(_) => ActionRejected(
      server: server, error: InvalidServerState(message: "not an action"),
    ),
  }
}

/// Advance the server until it is idle for one wait timeout.
function pump(
  server: =Server,
  timeout: WaitTimeout,
  reversed: List<ClientEvent>,
  budget: Int,
): =Performed {
  if (budget == 0) {
    return Performed(
      server: server, connection: None, events: list.reverse(of: reversed),
      failure: Some("server never went idle"),
    )
  }
  return match httpServer.next(server: server, timeout: timeout) {
    ServerWaitTimedOut(=next) => Performed(
      server: next, connection: None, events: list.reverse(of: reversed), failure: None,
    ),
    ServerFailed(=next, error) => Performed(
      server: next, connection: None, events: list.reverse(of: reversed),
      failure: Some("server failed: " + inspect(error)),
    ),
    EventReady(=next, event) => pump(
      server: next, timeout: timeout,
      reversed: list.prepend(item: event, onto: reversed),
      budget: match budget - 1 | Ok(left) => left | Err(_) => 0,
    ),
  }
}

type ChunkDetail =
  | ShowText
  | HideText

/// Events relevant to one scenario, rendered compactly. Body chunks show
/// their text only when `chunkText` is set.
function describe(events: List<ClientEvent>, chunkText: ChunkDetail, acc: String): String {
  return match events {
    [] => acc,
    [event, ...rest] => describe(events: rest, chunkText: chunkText, acc: acc + match event {
      HttpRequest(_, request) => "req " + request.path + ";",
      HttpStreamingRequest(_, request, _) => "stream " + request.path + ";",
      HttpRejected(_, _) => "rejected;",
      HttpBodyChunk(_, chunk) => if (chunkText == ShowText) { produce "chunk(" + text(of: chunk) + ");" } else { produce "" },
      HttpBodyEnd(_) => "end;",
      HttpResponseDrained(_) => "drained;",
      ClientClosed(_) => "closed;",
      _ => "",
    }),
  }
}

function requestConnection(events: List<ClientEvent>): Option<Connection> {
  return match events {
    [] => None,
    [HttpRequest(connection, _), ..._] => Some(connection),
    [HttpStreamingRequest(connection, _, _), ..._] => Some(connection),
    [_, ...rest] => requestConnection(events: rest),
  }
}

function bodyOf(events: List<ClientEvent>, reversed: List<Bytes>): Bytes {
  return match events {
    [] => bytes.concatAll(chunks: list.reverse(of: reversed)),
    [HttpBodyChunk(_, chunk), ...rest] => bodyOf(events: rest, reversed: list.prepend(item: chunk, onto: reversed)),
    [_, ...rest] => bodyOf(events: rest, reversed: reversed),
  }
}

function runScenario(server: =Server, client: =Socket, timeout: WaitTimeout, scenario: Scenario): =Outcome {
  return match scenario {
    ChunkedKeepAlive => exchange(
      server: server, client: client, timeout: timeout, connection: None,
      exchanges: [
        Exchange(
          send: "GET /stream HTTP/1.1\u{D}\nHost: x\u{D}\n\u{D}\n",
          steps: [
            Pump, BeginChunked, SendChunk(text: "hello "), SendChunk(text: ""),
            SendChunk(text: "world"), Pump, SendChunk(text: "!"), Finish, Pump,
          ],
          events: "req /stream;drained;",
          receive: ReadAtLeast(text: "HTTP/1.1 200 OK\u{D}\nDate: " + date + "\u{D}\nConnection: keep-alive\u{D}\n"
            + "Transfer-Encoding: chunked\u{D}\ncontent-type: text/plain\u{D}\n\u{D}\n"
            + "6\u{D}\nhello \u{D}\n5\u{D}\nworld\u{D}\n1\u{D}\n!\u{D}\n0\u{D}\n\u{D}\n"),
        ),
        // The same TCP connection carries the next request.
        Exchange(
          send: "GET /second HTTP/1.1\u{D}\nHost: x\u{D}\nConnection: close\u{D}\n\u{D}\n",
          steps: [Pump, Respond(status: 200, reason: "OK", body: "second"), Pump],
          events: "req /second;closed;",
          receive: ReadToEnd(text: plainResponse(connection: "close", body: "second")),
        ),
      ],
      code: 210,
    ),
    ServerSentEvents => exchange(
      server: server, client: client, timeout: timeout, connection: None,
      exchanges: [
        Exchange(
          send: "GET /events HTTP/1.1\u{D}\nHost: x\u{D}\nConnection: close\u{D}\n\u{D}\n",
          steps: [
            Pump,
            Rejects(step: SendSse(event: tick)),
            Rejects(step: BeginSse(headers: sseOwnedHeader)),
            BeginSse(headers: []),
            SendSse(event: tick),
            Rejects(step: SendSse(event: SseEvent(
              id: Some("a\nb"), event: None, data: "x", retryMilliseconds: None,
            ))),
            Rejects(step: BeginChunked),
            SendSse(event: SseEvent(id: None, event: None, data: "done", retryMilliseconds: None)),
            Finish,
            Rejects(step: Finish),
            Pump,
          ],
          events: "req /events;closed;",
          receive: ReadToEnd(text: "HTTP/1.1 200 OK\u{D}\nDate: " + date + "\u{D}\nConnection: close\u{D}\n"
            + "Transfer-Encoding: chunked\u{D}\ncontent-type: text/event-stream\u{D}\ncache-control: no-cache\u{D}\n\u{D}\n"
            + "2f\u{D}\nid: 1\nevent: tick\nretry: 1000\ndata: a\ndata: b\n\n\u{D}\n"
            + "c\u{D}\ndata: done\n\n\u{D}\n0\u{D}\n\u{D}\n"),
        ),
      ],
      code: 220,
    ),
    ChunkedRejections => exchange(
      server: server, client: client, timeout: timeout, connection: None,
      exchanges: [
        Exchange(
          send: "GET /old HTTP/1.0\u{D}\n\u{D}\n",
          steps: [
            Pump,
            Rejects(step: BeginChunked),
            Rejects(step: SendChunk(text: "x")),
            Rejects(step: Finish),
            Rejects(step: BeginBody(maximumBytes: 10)),
            Respond(status: 200, reason: "OK", body: "old"),
            Pump,
          ],
          events: "req /old;closed;",
          receive: ReadToEnd(text: plainResponse(connection: "close", body: "old")),
        ),
      ],
      code: 230,
    ),
    ContentLengthUpload => contentLengthUpload(server: server, client: client, timeout: timeout),
    ChunkedUpload => exchange(
      server: server, client: client, timeout: timeout, connection: None,
      exchanges: [
        Exchange(
          send: "POST /chunked HTTP/1.1\u{D}\nHost: x\u{D}\nTransfer-Encoding: chunked\u{D}\n\u{D}\n5\u{D}\nhello\u{D}\n",
          steps: [
            Pump, BeginBody(maximumBytes: 100), Rejects(step: BeginBody(maximumBytes: 100)),
            Rejects(step: Respond(status: 200, reason: "OK", body: "early")), Pump,
          ],
          events: "stream /chunked;chunk(hello);",
          receive: Nothing,
        ),
        Exchange(
          send: "6;ext=1\u{D}\n world\u{D}\n0\u{D}\nX-Trailer: y\u{D}\n\u{D}\n",
          steps: [Pump],
          events: "chunk( world);end;",
          receive: Nothing,
        ),
        Exchange(
          send: "",
          steps: [Respond(status: 200, reason: "OK", body: "hello world"), Pump],
          events: "",
          receive: ReadAtLeast(text: plainResponse(connection: "keep-alive", body: "hello world")),
        ),
        Exchange(
          send: "GET /next HTTP/1.1\u{D}\nHost: x\u{D}\nConnection: close\u{D}\n\u{D}\n",
          steps: [Pump, Respond(status: 200, reason: "OK", body: "next"), Pump],
          events: "req /next;closed;",
          receive: ReadToEnd(text: plainResponse(connection: "close", body: "next")),
        ),
      ],
      code: 250,
    ),
    MalformedChunkedBody(framing) => exchange(
      server: server, client: client, timeout: timeout, connection: None,
      exchanges: [
        Exchange(
          send: "POST /bad HTTP/1.1\u{D}\nHost: x\u{D}\nTransfer-Encoding: chunked\u{D}\n\u{D}\n" + framing,
          steps: [Pump, Rejects(step: BeginBody(maximumBytes: 100)), CloseClient, Pump],
          events: "stream /bad;",
          receive: ReadToEnd(text: ""),
        ),
      ],
      code: 270,
    ),
    // The pipelined request is far larger than the first body's framing
    // budget; only bytes of the chunked body itself count against it.
    PipelinedAfterChunkedBody => exchange(
      server: server, client: client, timeout: timeout, connection: None,
      exchanges: [
        Exchange(
          send: "POST /first HTTP/1.1\u{D}\nHost: x\u{D}\nTransfer-Encoding: chunked\u{D}\n\u{D}\n5\u{D}\nhello\u{D}\n0\u{D}\n\u{D}\n"
            + "POST /second HTTP/1.1\u{D}\nHost: x\u{D}\nConnection: close\u{D}\nContent-Length: 9000\u{D}\n\u{D}\n"
            + repeat(text: "y", count: 9000, acc: ""),
          steps: [Pump, BeginBody(maximumBytes: 5), Pump],
          events: "stream /first;chunk(hello);end;",
          receive: Nothing,
        ),
        Exchange(
          send: "",
          steps: [Respond(status: 200, reason: "OK", body: "first"), Pump],
          events: "req /second;",
          receive: ReadAtLeast(text: plainResponse(connection: "keep-alive", body: "first")),
        ),
        Exchange(
          send: "",
          steps: [Respond(status: 200, reason: "OK", body: "second"), Pump],
          events: "closed;",
          receive: ReadToEnd(text: plainResponse(connection: "close", body: "second")),
        ),
      ],
      code: 280,
    ),
    // Nothing is drained between the sends, so the second chunk would grow
    // the queue past 4 MiB; the response stays open for smaller chunks.
    ChunkQueueLimit => exchange(
      server: server, client: client, timeout: timeout, connection: None,
      exchanges: [
        Exchange(
          send: "GET /flood HTTP/1.1\u{D}\nHost: x\u{D}\n\u{D}\n",
          steps: [
            Pump, BeginChunked, SendBytes(size: 3145728),
            RejectsAsTooLarge(step: SendBytes(size: 2097152)), SendChunk(text: "tail"), CloseClient, Pump,
          ],
          events: "req /flood;",
          receive: Nothing,
        ),
      ],
      code: 290,
    ),
    ChunkedUploadLimits => exchange(
      server: server, client: client, timeout: timeout, connection: None,
      exchanges: [
        Exchange(
          send: "POST /big HTTP/1.1\u{D}\nHost: x\u{D}\nTransfer-Encoding: chunked\u{D}\n\u{D}\na\u{D}\n0123456789\u{D}\n",
          steps: [Pump, Rejects(step: BeginBody(maximumBytes: 4)), BeginBody(maximumBytes: 12), Pump],
          events: "stream /big;chunk(0123456789);",
          receive: Nothing,
        ),
        Exchange(
          send: "5\u{D}\nhello\u{D}\n0\u{D}\n\u{D}\n",
          steps: [Pump, Respond(status: 413, reason: "Content Too Large", body: "too large"), Pump],
          events: "rejected;closed;",
          receive: ReadToEnd(text: "HTTP/1.1 413 Content Too Large\u{D}\nDate: " + date
            + "\u{D}\nConnection: close\u{D}\nContent-Length: 9\u{D}\ncontent-type: text/plain\u{D}\n\u{D}\ntoo large"),
        ),
      ],
      code: 260,
    ),
  }
}

let tick: SseEvent = SseEvent(id: Some("1"), event: Some("tick"), data: "a\nb", retryMilliseconds: Some(1000))

let sseOwnedHeader: List<Header> = match http.header(name: "content-type", value: "text/html") {
  Ok(header) => [header],
  Err(_) => [],
}

function plainResponse(connection: String, body: String): String {
  return "HTTP/1.1 200 OK\u{D}\nDate: " + date + "\u{D}\nConnection: " + connection
    + "\u{D}\nContent-Length: " + int.toString(of: string.utf8ByteLength(of: body))
    + "\u{D}\ncontent-type: text/plain\u{D}\n\u{D}\n" + body
}

type Expected =
  | Nothing
  | ReadAtLeast(text: String)
  | ReadToEnd(text: String)

/// Client bytes to send, server steps to perform, the events those steps
/// must produce, and the exact bytes the client must then receive.
type Exchange = Exchange(send: String, steps: List<Step>, events: String, receive: Expected)

function exchange(
  server: =Server,
  client: =Socket,
  timeout: WaitTimeout,
  connection: Option<Connection>,
  exchanges: List<Exchange>,
  code: Int,
): =Outcome {
  return match exchanges {
    [] => finishClient(server: server, client: client, code: 0),
    [Exchange(send, steps, events, receive), ...rest] => match writeText(client: client, text: send) {
      SocketWriteFailed(_) => Outcome(server: server, code: code),
      SocketWritten(=written) => match perform(
        server: server, connection: connection, steps: steps, timeout: timeout, reversed: [],
      ) {
        Performed(=next, _, seen, Some(failure)) => {
          io.eprint(message: failure + " after events " + describe(events: seen, chunkText: ShowText, acc: ""))
          produce finishClient(server: next, client: written, code: code)
        },
        Performed(=next, known, seen, None) => {
          let rendered = describe(events: seen, chunkText: ShowText, acc: "")
          if (rendered != events) {
            io.eprint(message: "expected events " + inspect(events) + ", got " + inspect(rendered))
            produce finishClient(server: next, client: written, code: match code + 1 | Ok(c) => c | Err(_) => code)
          } else {
            produce match receiveExpected(client: written, expected: receive) {
              ClientReadFailed(message) => {
                io.eprint(message: "client read failed: " + message)
                produce Outcome(server: next, code: match code + 2 | Ok(c) => c | Err(_) => code)
              },
              ClientBytes(=after, received) => if (received != expectedText(expected: receive)) {
                io.eprint(message: "expected wire " + inspect(expectedText(expected: receive))
                  + ", got " + inspect(received))
                produce finishClient(server: next, client: after, code: match code + 3 | Ok(c) => c | Err(_) => code)
              } else {
                produce exchange(
                  server: next, client: after, timeout: timeout, connection: known,
                  exchanges: rest, code: match code + 4 | Ok(c) => c | Err(_) => code,
                )
              },
            }
          }
        },
      },
    },
  }
}

function expectedText(expected: Expected): String {
  return match expected | Nothing => "" | ReadAtLeast(value) => value | ReadToEnd(value) => value
}

type =ClientRead =
  | ClientBytes(socket: =Socket, received: String)
  | ClientReadFailed(message: String)

function receiveExpected(client: =Socket, expected: Expected): =ClientRead {
  return match expected {
    Nothing => ClientBytes(socket: client, received: ""),
    ReadAtLeast(value) => readAtLeast(
      client: client, length: string.utf8ByteLength(of: value), acc: bytes.empty,
    ),
    ReadToEnd(_) => readToEnd(client: client, acc: bytes.empty),
  }
}

function readAtLeast(client: =Socket, length: Int, acc: Bytes): =ClientRead {
  if (bytes.length(of: acc) >= length) {
    return ClientBytes(socket: client, received: text(of: acc))
  }
  return match socket.read(socket: client, maximumBytes: 65536) {
    SocketData(=next, data) => readAtLeast(client: next, length: length, acc: bytes.concat(left: acc, right: data)),
    SocketEnd(=next) => ClientBytes(socket: next, received: text(of: acc)),
    SocketReadFailed(error) => ClientReadFailed(message: inspect(error)),
  }
}

function readToEnd(client: =Socket, acc: Bytes): =ClientRead {
  return match socket.read(socket: client, maximumBytes: 65536) {
    SocketData(=next, data) => readToEnd(client: next, acc: bytes.concat(left: acc, right: data)),
    SocketEnd(=next) => ClientBytes(socket: next, received: text(of: acc)),
    SocketReadFailed(error) => ClientReadFailed(message: inspect(error)),
  }
}

function writeText(client: =Socket, text: String): =WriteStep {
  return writeBytes(client: client, contents: bytes.fromUtf8(of: text))
}

function writeBytes(client: =Socket, contents: Bytes): =WriteStep {
  if (bytes.length(of: contents) == 0) {
    return SocketWritten(socket: client)
  }
  return socket.write(socket: client, contents: contents)
}

function finishClient(server: =Server, client: =Socket, code: Int): =Outcome {
  return match socket.close(socket: client) {
    Ok(_) => Outcome(server: server, code: code),
    Err(_) => Outcome(server: server, code: if (code == 0) { produce 208 } else { produce code }),
  }
}

/// A body larger than the in-memory request limit streams through
/// `HttpBodyChunk` while the client is still uploading it; a pipelined request
/// follows the body on the same connection.
function contentLengthUpload(server: =Server, client: =Socket, timeout: WaitTimeout): =Outcome {
  let body = uploadBody(size: 1100000)
  let head = "POST /upload HTTP/1.1\u{D}\nHost: x\u{D}\nContent-Length: 1100000\u{D}\n\u{D}\n"
  return match writeBytes(
    client: client,
    contents: bytes.concat(left: bytes.fromUtf8(of: head), right: bytes.slice(of: body, from: 0, to: 1000)),
  ) {
    SocketWriteFailed(_) => Outcome(server: server, code: 240),
    SocketWritten(=written) => match perform(
      server: server, connection: None,
      steps: [Pump, Rejects(step: BeginBody(maximumBytes: 1099999)), BeginBody(maximumBytes: 1100000), Pump],
      timeout: timeout, reversed: [],
    ) {
      Performed(=next, _, _, Some(failure)) => {
        io.eprint(message: failure)
        produce finishClient(server: next, client: written, code: 241)
      },
      Performed(=next, None, _, None) => finishClient(server: next, client: written, code: 242),
      Performed(=next, Some(connection), events, None) => uploadRest(
        server: next, client: written, connection: connection, timeout: timeout,
        body: body, at: 1000, reversed: list.reverse(of: events),
      ),
    },
  }
}

function uploadRest(
  server: =Server,
  client: =Socket,
  connection: Connection,
  timeout: WaitTimeout,
  body: Bytes,
  at: Int,
  reversed: List<ClientEvent>,
): =Outcome {
  let length = bytes.length(of: body)
  if (at >= length) {
    let events = list.reverse(of: reversed)
    let rendered = describe(events: events, chunkText: HideText, acc: "")
    if (rendered != "stream /upload;end;") {
      io.eprint(message: "upload events: " + rendered)
      return finishClient(server: server, client: client, code: 243)
    }
    if (bodyOf(events: events, reversed: []) != body) {
      return finishClient(server: server, client: client, code: 244)
    }
    return exchange(
      server: server, client: client, timeout: timeout, connection: Some(connection),
      exchanges: [
        Exchange(
          send: "",
          steps: [Respond(status: 200, reason: "OK", body: "got"), Pump],
          events: "req /after;",
          receive: ReadAtLeast(text: plainResponse(connection: "keep-alive", body: "got")),
        ),
        Exchange(
          send: "",
          steps: [Respond(status: 200, reason: "OK", body: "after"), Pump],
          events: "closed;",
          receive: ReadToEnd(text: plainResponse(connection: "close", body: "after")),
        ),
      ],
      code: 245,
    )
  }
  let end = match at + 65536 | Ok(value) => if (value > length) { produce length } else { produce value } | Err(_) => length
  let slice = bytes.slice(of: body, from: at, to: end)
  // The pipelined request travels in the same write as the body's end.
  let contents = if (end == length) {
    produce bytes.concat(
      left: slice,
      right: bytes.fromUtf8(of: "GET /after HTTP/1.1\u{D}\nHost: x\u{D}\nConnection: close\u{D}\n\u{D}\n"),
    )
  } else {
    produce slice
  }
  return match writeBytes(client: client, contents: contents) {
    SocketWriteFailed(_) => Outcome(server: server, code: 246),
    SocketWritten(=written) => match pump(server: server, timeout: timeout, reversed: reversed, budget: 2000) {
      Performed(=next, _, _, Some(failure)) => {
        io.eprint(message: failure)
        produce finishClient(server: next, client: written, code: 247)
      },
      Performed(=next, _, events, None) => uploadRest(
        server: next, client: written, connection: connection, timeout: timeout,
        body: body, at: end, reversed: list.reverse(of: events),
      ),
    },
  }
}

function uploadBody(size: Int): Bytes {
  let block = bytes.fromIntList(of: byteRange(from: 0, to: 251, acc: []))
  return bytes.slice(of: repeatBytes(block: block, count: blocksFor(size: size), acc: []), from: 0, to: size)
}

function byteRange(from: Int, to: Int, acc: List<Int>): List<Int> {
  if (from >= to) { return list.reverse(of: acc) }
  return byteRange(from: match from + 1 | Ok(n) => n | Err(_) => to, to: to, acc: list.prepend(item: from, onto: acc))
}

function repeatBytes(block: Bytes, count: Int, acc: List<Bytes>): Bytes {
  if (count <= 0) { return bytes.concatAll(chunks: acc) }
  return repeatBytes(block: block, count: match count - 1 | Ok(n) => n | Err(_) => 0, acc: list.prepend(item: block, onto: acc))
}

function blocksFor(size: Int): Int {
  let whole = match size / 251 | Ok(n) => n | Err(_) => 0
  return match whole + 1 | Ok(n) => n | Err(_) => whole
}


/// `UNO_HTTP_STREAM_URL` is the fixture base URL. `<base>/chunks` must send
/// `chunk-0\n` .. `chunk-4\n` as separate writes with pauses between them;
/// `<base>/hang` must send `first\n` and then keep the response open.
function clientStreamChecks(): Int {
  return match env.get(name: "UNO_HTTP_STREAM_URL") {
    None => {
      io.print(message: "http_client stream checks skipped: UNO_HTTP_STREAM_URL is not set")
      produce 0
    },
    Some(base) => match streamOnce(url: base + "/chunks", mode: ReadToCompletion) {
      0 => streamOnce(url: base + "/hang", mode: CancelAfterFirstChunk),
      code => code,
    },
  }
}

type StreamMode = | ReadToCompletion | CancelAfterFirstChunk

/// What a stream has delivered so far. `chunks` counts StreamBodyChunk steps.
type Seen = Seen(status: Int, chunks: Int, body: String)

function streamOnce(url: String, mode: StreamMode): Int {
  return match net.capacity(maximumRegistrations: 4) {
    Err(_) => 300,
    Ok(capacity) => match net.waitTimeout(milliseconds: 10000) {
      Err(_) => 301,
      Ok(timeout) => match httpClient.request(
        method: HttpGet, url: url, headers: [], body: bytes.empty,
        timeoutMilliseconds: 10000, maximumResponseBytes: 1048576, maximumRedirects: 0,
      ) {
        Err(error) => {
          io.eprint(message: inspect(error))
          produce 302
        },
        Ok(request) => match net.create(capacity: capacity) {
          Err(_) => 303,
          Ok(=reactor) => match httpClient.startStream(reactor: reactor, request: request) {
            StreamStartFailed(=next, error) => {
              io.eprint(message: "startStream failed: " + inspect(error))
              produce closeReactor(reactor: next, code: 304)
            },
            StreamStarted(=next, =task) => awaitStream(
              reactor: next, task: task, timeout: timeout, mode: mode,
              seen: Seen(status: 0, chunks: 0, body: ""),
            ),
          },
        },
      },
    },
  }
}

function awaitStream(
  reactor: =Reactor,
  task: =StreamTask,
  timeout: WaitTimeout,
  mode: StreamMode,
  seen: Seen,
): Int {
  return match net.wait(reactor: reactor, timeout: timeout) {
    ReactorWaitFailed(=next, _) => cancelStream(reactor: next, task: task, code: 305),
    WaitTimedOut(=next) => cancelStream(reactor: next, task: task, code: 306),
    Ready(=next, event) => driveStream(
      reactor: next, task: task, event: event, timeout: timeout, mode: mode, seen: seen,
    ),
  }
}

/// Poll with one reactor event until the stream reports StreamPending.
function driveStream(
  reactor: =Reactor,
  task: =StreamTask,
  event: Event,
  timeout: WaitTimeout,
  mode: StreamMode,
  seen: Seen,
): Int {
  return match httpClient.pollStream(reactor: reactor, task: task, event: event) {
    StreamPending(=next, =pending) => awaitStream(
      reactor: next, task: pending, timeout: timeout, mode: mode, seen: seen,
    ),
    StreamHead(=next, =headed, status, _) => if (seen.status != 0) {
      produce cancelStream(reactor: next, task: headed, code: 307)
    } else {
      produce driveStream(
        reactor: next, task: headed, event: event, timeout: timeout, mode: mode,
        seen: Seen(status: status, chunks: seen.chunks, body: seen.body),
      )
    },
    StreamBodyChunk(=next, =more, chunk) => {
      let updated = Seen(
        status: seen.status,
        chunks: match seen.chunks + 1 | Ok(n) => n | Err(_) => seen.chunks,
        body: seen.body + text(of: chunk),
      )
      produce if (seen.status != 200) {
        produce cancelStream(reactor: next, task: more, code: 308)
      } else {
        produce match mode {
          CancelAfterFirstChunk => if (updated.body == "first\n") {
            io.print(message: "http_client stream: cancelled after the first chunk of an open response")
            produce cancelStream(reactor: next, task: more, code: 0)
          } else {
            produce cancelStream(reactor: next, task: more, code: 309)
          },
          ReadToCompletion => driveStream(
            reactor: next, task: more, event: event, timeout: timeout, mode: mode, seen: updated,
          ),
        }
      }
    },
    StreamCompleted(=next) => {
      let expected = "chunk-0\nchunk-1\nchunk-2\nchunk-3\nchunk-4\n"
      let code = match mode {
        CancelAfterFirstChunk => 310,
        // Separate writes with pauses arrive as separate chunks, before the
        // response completes.
        ReadToCompletion => if (seen.status == 200 && seen.body == expected && seen.chunks >= 3) {
          io.print(message: "http_client stream: " + int.toString(of: seen.chunks) + " body chunks before completion")
          produce 0
        } else {
          io.eprint(message: "stream delivered " + inspect(seen))
          produce 311
        },
      }
      produce closeReactor(reactor: next, code: code)
    },
    StreamFailed(=next, error) => {
      io.eprint(message: "stream failed: " + inspect(error))
      produce closeReactor(reactor: next, code: 312)
    },
  }
}

function cancelStream(reactor: =Reactor, task: =StreamTask, code: Int): Int {
  return match httpClient.cancelStream(reactor: reactor, task: task) {
    RequestCancelled(=next) => closeReactor(reactor: next, code: code),
    RequestCancelFailed(=next, error) => {
      io.eprint(message: "cancelStream failed: " + inspect(error))
      produce closeReactor(reactor: next, code: 313)
    },
  }
}

function closeReactor(reactor: =Reactor, code: Int): Int {
  return match net.close(reactor: reactor) | Ok(_) => code | Err(_) => 314
}


function codecChecks(): Result<Int, HttpError> {
  let chunkCode = chunkFramingCode()
  if (chunkCode != 0) { return Ok(chunkCode) }
  let headOk = try http.header(name: "content-type", value: "text/plain")
  let head = try http.formatChunkedResponseHead(
    status: 200, reason: "OK", headers: [headOk], connection: KeepAlive, date: testDate,
  )
  if (text(of: head) != "HTTP/1.1 200 OK\u{D}\nDate: " + testDate + "\u{D}\nConnection: keep-alive\u{D}\n"
    + "Transfer-Encoding: chunked\u{D}\ncontent-type: text/plain\u{D}\n\u{D}\n") {
    return Ok(104)
  }
  let noBody = http.formatChunkedResponseHead(
    status: 204, reason: "No Content", headers: [], connection: KeepAlive, date: testDate,
  )
  if (None == errorOf(result: noBody)) { return Ok(105) }
  let badReason = http.formatChunkedResponseHead(
    status: 200, reason: "O\u{D}\nX: y", headers: [], connection: Close, date: testDate,
  )
  if (None == errorOf(result: badReason)) { return Ok(106) }
  let sseCode = sseCode()
  if (sseCode != 0) { return Ok(sseCode) }
  let boundaryCode = boundaryCode()
  if (boundaryCode != 0) { return Ok(boundaryCode) }
  return Ok(multipartCode())
}

let testDate: String = "Thu, 01 Jan 1970 00:00:00 GMT"

function chunkFramingCode(): Int {
  if (text(of: http.encodeChunk(data: bytes.fromUtf8(of: "hello"))) != "5\u{D}\nhello\u{D}\n") { return 101 }
  let large = bytes.fromUtf8(of: repeat(text: "x", count: 300, acc: ""))
  let encoded = http.encodeChunk(data: large)
  if (text(of: bytes.slice(of: encoded, from: 0, to: 5)) != "12c\u{D}\n" || bytes.length(of: encoded) != 307) {
    return 102
  }
  if (bytes.length(of: http.encodeChunk(data: bytes.empty)) != 0
    || text(of: http.finalChunk()) != "0\u{D}\n\u{D}\n") {
    return 103
  }
  return 0
}

function sseCode(): Int {
  let wire = http.formatSseEvent(event: SseEvent(
    id: Some("7"),
    event: Some("update"),
    data: "line1\nline2\u{D}\nline3\u{D}line4",
    retryMilliseconds: Some(1500),
  ))
  let expected = "id: 7\nevent: update\nretry: 1500\ndata: line1\ndata: line2\ndata: line3\ndata: line4\n\n"
  if (match wire | Ok(value) => text(of: value) != expected | Err(_) => true) { return 110 }
  let plain = http.formatSseEvent(event: SseEvent(id: None, event: None, data: "", retryMilliseconds: None))
  if (match plain | Ok(value) => text(of: value) != "data: \n\n" | Err(_) => true) { return 111 }
  let trailing = http.formatSseEvent(event: SseEvent(id: None, event: None, data: "a\n", retryMilliseconds: None))
  if (match trailing | Ok(value) => text(of: value) != "data: a\ndata: \n\n" | Err(_) => true) { return 112 }
  let rejected = [
    SseEvent(id: Some("1\n2"), event: None, data: "x", retryMilliseconds: None),
    SseEvent(id: Some("1" + string.fromCodePoint(of: 0)), event: None, data: "x", retryMilliseconds: None),
    SseEvent(id: None, event: Some("a\u{D}b"), data: "x", retryMilliseconds: None),
    SseEvent(id: None, event: Some("a" + string.fromCodePoint(of: 0)), data: "x", retryMilliseconds: None),
    SseEvent(id: None, event: None, data: "x", retryMilliseconds: Some(-1)),
  ]
  return allSseRejected(events: rejected, code: 113)
}

function allSseRejected(events: List<SseEvent>, code: Int): Int {
  return match events {
    [] => 0,
    [event, ...rest] => if (None == errorOf(result: http.formatSseEvent(event: event))) {
      produce code
    } else {
      produce allSseRejected(events: rest, code: match code + 1 | Ok(next) => next | Err(_) => code)
    },
  }
}

function boundaryCode(): Int {
  let simple = http.extractMultipartBoundary(contentType: "multipart/form-data; boundary=AaB03x")
  if (simple != Ok("AaB03x")) { return 120 }
  let quoted = http.extractMultipartBoundary(
    contentType: "Multipart/Form-Data ; charset=utf-8; BOUNDARY=\"a b:\\c(d)\"",
  )
  if (quoted != Ok("a b:c(d)")) { return 121 }
  let rejected = [
    "text/plain; boundary=AaB03x",
    "multipart/form-data",
    "multipart/form-data; boundary=",
    "multipart/form-data; boundary=\"\"",
    "multipart/form-data; boundary=\"abc \"",
    "multipart/form-data; boundary=" + repeat(text: "a", count: 71, acc: ""),
    "multipart/form-data; boundary=a; boundary=b",
    "multipart/form-data; boundary=\"abc",
    "multipart/form-data; boundary=a{b",
    "multipart/form-data; boundary",
    "multipart/form-data; boundary =AaB03x",
    "multipart/form-data; boundary= AaB03x",
    "multipart/form-data; boundary=\"a" + string.fromCodePoint(of: 10) + "b\"",
  ]
  if (None == errorOf(result: http.extractMultipartBoundary(
    contentType: "multipart/form-data; boundary=" + repeat(text: "a", count: 70, acc: ""),
  )) == false) {
    return 122
  }
  return allBoundariesRejected(values: rejected, code: 123)
}

function allBoundariesRejected(values: List<String>, code: Int): Int {
  return match values {
    [] => 0,
    [value, ...rest] => if (None == errorOf(result: http.extractMultipartBoundary(contentType: value))) {
      produce code
    } else {
      produce allBoundariesRejected(values: rest, code: match code + 1 | Ok(next) => next | Err(_) => code)
    },
  }
}

let multipartBody: String = "preamble ignored\u{D}\n--AaB03x\u{D}\n"
  + "Content-Disposition: form-data; name=\"title\"\u{D}\n\u{D}\n"
  + "Hello, world\u{D}\n"
  + "--AaB03x  \t\u{D}\n"
  + "content-disposition: form-data; name=\"upload\"; filename=\"a \\\"q\\\".txt\"\u{D}\n"
  + "Content-Type: application/octet-stream\u{D}\n\u{D}\n"
  + "a\u{D}\n--AaB03\u{D}\n\u{D}\u{D}\n-\u{D}\n--aab03x--\u{D}\nz--AaB03x\u{D}\n\u{D}\n\u{D}\n"
  + "\u{D}\n--AaB03x\u{D}\n"
  + "Content-Disposition: form-data; name=\"empty\"\u{D}\n\u{D}\n"
  + "\u{D}\n--AaB03x--\u{D}\nepilogue ignored --AaB03x garbage"

let multipartSummary: String = "[title|-|-]Hello, world<end>"
  + "[upload|a \"q\".txt|application/octet-stream]"
  + "a\u{D}\n--AaB03\u{D}\n\u{D}\u{D}\n-\u{D}\n--aab03x--\u{D}\nz--AaB03x\u{D}\n\u{D}\n\u{D}\n<end>"
  + "[empty|-|-]<end><done>"

function multipartCode(): Int {
  let input = bytes.fromUtf8(of: multipartBody)
  let byteAtATime = parseMultipart(input: input, step: 1, maximumHeaderBytes: 1024, maximumParts: 3)
  if (byteAtATime != Ok(multipartSummary)) {
    io.eprint(message: "1-byte multipart: " + inspect(byteAtATime))
    return 130
  }
  let sixtyFour = parseMultipart(input: input, step: 64, maximumHeaderBytes: 1024, maximumParts: 3)
  if (sixtyFour != Ok(multipartSummary)) { return 131 }
  let whole = parseMultipart(input: input, step: 65536, maximumHeaderBytes: 1024, maximumParts: 3)
  if (whole != Ok(multipartSummary)) { return 132 }
  if (None == errorOf(result: parseMultipart(input: input, step: 7, maximumHeaderBytes: 1024, maximumParts: 2))) {
    return 133
  }
  if (None == errorOf(result: parseMultipart(input: input, step: 7, maximumHeaderBytes: 60, maximumParts: 3))) {
    return 134
  }
  let truncated = bytes.slice(of: input, from: 0, to: 200)
  if (None == errorOf(result: parseMultipart(input: truncated, step: 64, maximumHeaderBytes: 1024, maximumParts: 3))) {
    return 135
  }
  let malformed = [
    "--AaB03x\u{D}\nContent-Type: text/plain\u{D}\n\u{D}\nx\u{D}\n--AaB03x--",
    "--AaB03x\u{D}\n\u{D}\nx\u{D}\n--AaB03x--",
    "--AaB03x\u{D}\nContent-Disposition: attachment; name=\"a\"\u{D}\n\u{D}\nx\u{D}\n--AaB03x--",
    "--AaB03x\u{D}\nContent-Disposition: form-data; filename=\"a\"\u{D}\n\u{D}\nx\u{D}\n--AaB03x--",
    "--AaB03x\u{D}\nContent-Disposition: form-data; name=\"a\"\u{D}\n\u{D}\nx\u{D}\n--AaB03x-\u{D}\n",
    "--AaB03x\u{D}\nContent-Disposition: form-data; name=\"a\"\u{D}\nContent-Disposition: form-data; name=\"b\"\u{D}\n\u{D}\nx\u{D}\n--AaB03x--",
  ]
  let malformedCode = allMultipartRejected(values: malformed, code: 136)
  if (malformedCode != 0) { return malformedCode }
  return delimiterLineCode()
}

let partHead: String = "--AaB03x\u{D}\nContent-Disposition: form-data; name=\"f\"\u{D}\n\u{D}\n"

/// Only a whole delimiter line ends a part: look-alikes stay part data, a
/// close delimiter may end the input without CRLF, and transport padding is
/// bounded even when its line arrives complete.
function delimiterLineCode(): Int {
  let lookAlike = partHead + "hello\u{D}\n--AaB03xXYZ\u{D}\nworld\u{D}\n--AaB03x--\u{D}\n"
  let lookAlikeSummary = "[f|-|-]hello\u{D}\n--AaB03xXYZ\u{D}\nworld<end><done>"
  if (allSteps(text: lookAlike, expected: lookAlikeSummary, steps: [1, 3, 64, 65536]) != 0) { return 150 }
  let injected = partHead + "hello\u{D}\n--AaB03x--INJECTED\u{D}\n--AaB03x--"
  let injectedSummary = "[f|-|-]hello\u{D}\n--AaB03x--INJECTED<end><done>"
  if (allSteps(text: injected, expected: injectedSummary, steps: [1, 5, 64, 65536]) != 0) { return 151 }
  // A boundary look-alike opening the body is preamble text.
  let preambleOnly = "--AaB03xZ\u{D}\nContent-Disposition: form-data; name=\"a\"\u{D}\n\u{D}\nx\u{D}\n--AaB03x--"
  if (allSteps(text: preambleOnly, expected: "<done>", steps: [1, 65536]) != 0) { return 155 }
  let closedAtEnd = partHead + "x\u{D}\n--AaB03x-- \u{9}"
  if (allSteps(text: closedAtEnd, expected: "[f|-|-]x<end><done>", steps: [1, 64]) != 0) { return 152 }
  let padded = "--AaB03x" + repeat(text: " ", count: 500, acc: "") + "\u{D}\nContent-Disposition: form-data; name=\"f\"\u{D}\n\u{D}\nx\u{D}\n--AaB03x--"
  let paddedInput = bytes.fromUtf8(of: padded)
  if (None == errorOf(result: parseMultipart(input: paddedInput, step: 65536, maximumHeaderBytes: 64, maximumParts: 3))
    || None == errorOf(result: parseMultipart(input: paddedInput, step: 1, maximumHeaderBytes: 64, maximumParts: 3))) {
    return 153
  }
  let strict = [
    "--AaB03x\u{D}\nContent-Disposition: form-data; name=\"a" + string.fromCodePoint(of: 1) + "\"\u{D}\n\u{D}\nx\u{D}\n--AaB03x--",
    "--AaB03x\u{D}\nContent-Disposition: form-data; name=\"a\"\u{D}\nX-A: b" + string.fromCodePoint(of: 127) + "\u{D}\n\u{D}\nx\u{D}\n--AaB03x--",
    "--AaB03x\u{D}\nContent-Disposition: form-data; name =\"a\"\u{D}\n\u{D}\nx\u{D}\n--AaB03x--",
    "--AaB03x\u{D}\nContent-Disposition: form-data; name= \"a\"\u{D}\n\u{D}\nx\u{D}\n--AaB03x--",
    "--AaB03x\u{D}\nContent-Disposition: form-data; name=\"a\u{9}" + string.fromCodePoint(of: 27) + "b\"\u{D}\n\u{D}\nx\u{D}\n--AaB03x--",
  ]
  let strictCode = allMultipartRejected(values: strict, code: 160)
  if (strictCode != 0) { return strictCode }
  // HTAB is legal inside a quoted parameter.
  let tabbed = "--AaB03x\u{D}\nContent-Disposition: form-data; name=\"a\u{9}b\"\u{D}\n\u{D}\nx\u{D}\n--AaB03x--"
  return allSteps(text: tabbed, expected: "[a\u{9}b|-|-]x<end><done>", steps: [1, 65536])
}

function allSteps(text: String, expected: String, steps: List<Int>): Int {
  return match steps {
    [] => 0,
    [step, ...rest] => {
      let parsed = parseMultipart(input: bytes.fromUtf8(of: text), step: step, maximumHeaderBytes: 1024, maximumParts: 4)
      if (parsed != Ok(expected)) {
        io.eprint(message: "multipart step " + int.toString(of: step) + ": " + inspect(parsed))
        produce 1
      } else {
        produce allSteps(text: text, expected: expected, steps: rest)
      }
    },
  }
}

function allMultipartRejected(values: List<String>, code: Int): Int {
  return match values {
    [] => 0,
    [value, ...rest] => {
      let input = bytes.fromUtf8(of: value)
      let single = parseMultipart(input: input, step: 1, maximumHeaderBytes: 1024, maximumParts: 4)
      let bulk = parseMultipart(input: input, step: 4096, maximumHeaderBytes: 1024, maximumParts: 4)
      if (None == errorOf(result: single) || None == errorOf(result: bulk)) {
        produce code
      } else {
        produce allMultipartRejected(values: rest, code: match code + 1 | Ok(next) => next | Err(_) => code)
      }
    },
  }
}

function parseMultipart(
  input: Bytes,
  step: Int,
  maximumHeaderBytes: Int,
  maximumParts: Int,
): Result<String, HttpError> {
  let parser = try http.multipartStart(
    boundary: "AaB03x", maximumHeaderBytes: maximumHeaderBytes, maximumParts: maximumParts,
  )
  return feedMultipart(parser: parser, input: input, step: step, at: 0, summary: "")
}

function feedMultipart(
  parser: MultipartParser,
  input: Bytes,
  step: Int,
  at: Int,
  summary: String,
): Result<String, HttpError> {
  let length = bytes.length(of: input)
  if (at >= length) {
    let tail = try http.multipartFinish(parser: parser)
    return Ok(summarize(events: tail, acc: summary))
  }
  let end = match at + step | Ok(value) => if (value > length) { produce length } else { produce value } | Err(_) => length
  let fed = try http.multipartFeed(parser: parser, chunk: bytes.slice(of: input, from: at, to: end))
  return feedMultipart(
    parser: fed.parser,
    input: input,
    step: step,
    at: end,
    summary: summarize(events: fed.events, acc: summary),
  )
}

function summarize(events: List<MultipartEvent>, acc: String): String {
  return match events {
    [] => acc,
    [event, ...rest] => summarize(events: rest, acc: acc + match event {
      PartStart(name, filename, contentType, _) => "[" + name + "|"
        + (filename ?? "-") + "|" + (contentType ?? "-") + "]",
      PartData(data) => text(of: data),
      PartEnd => "<end>",
      MultipartDone => "<done>",
    }),
  }
}

function repeat(text: String, count: Int, acc: String): String {
  if (count <= 0) { return acc }
  return repeat(text: text, count: match count - 1 | Ok(next) => next | Err(_) => 0, acc: acc + text)
}

function text(of: Bytes): String {
  return match bytes.toUtf8(of: of) | Some(value) => value | None => "<invalid utf-8>"
}

function errorOf<T, E>(result: Result<T, E>): Option<E> {
  return match result | Ok(_) => None | Err(error) => Some(error)
}
