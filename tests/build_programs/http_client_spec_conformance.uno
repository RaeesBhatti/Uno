// posix:net/http_client against a scripted loopback server, for every rule in
// proofs/http_client.laws.uno. Each response is sent as wire bytes, and the
// client must do what uno:http/client_protocol says about the same response:
// accept or refuse it, deliver exactly its body, and keep or close its
// connection. The server counts connections, so a connection that is reused or
// closed against the rules fails the case.
//
// requestPooled runs over plain TCP. start and startStream only speak TLS, so
// this program runs itself again with UNO_TLS_CA_BUNDLE naming the certificate
// below.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:http/client_protocol" as protocol
import {
  type HttpMethod,
  type HttpVersion,
  type StatusClass,
  type HeaderEvent,
  type OriginMatch,
  type ExchangePhase,
  type ExchangeEvent,
  MethodGet,
  MethodHead,
  MethodPost,
  MethodPut,
  MethodConnect,
  Http10,
  Http11,
  Interim100,
  SwitchingProtocols101,
  OtherInterim1xx,
  Success2xx,
  NoContent204,
  NotModified304,
  Redirect300,
  Redirect301,
  Redirect302,
  Redirect303,
  Redirect307,
  Redirect308,
  LengthZero,
  LengthPositive,
  CodingChunked,
  CodingOther,
  ConnKeepAlive,
  ConnClose,
  ConnOther,
  SeenValidContentLength,
  SeenConflictingContentLength,
  SeenInvalidContentLength,
  SeenTransferEncoding,
  SeenConnection,
  SeenOtherHeader,
  Reusable,
  MustClose,
  SameOrigin,
  CrossOrigin,
  HopsRemaining,
  KeepBody,
  DropBody,
  KeepCredentials,
  StripCredentials,
  FollowRedirect,
  DoNotRedirect,
  RedirectRejected,
  AwaitingHead,
  ReadingFixedBody,
  ReadingChunkHeader,
  ReadingToClose,
  ExchangeDone,
  ExchangeFailed,
  HeadReceived,
  FixedBodyComplete,
  PositiveChunkHeader,
  ChunkDataComplete,
  ZeroChunkHeader,
  TrailersComplete,
  TransportClosed,
} from "uno:http/client_protocol"
import "uno:int"
import "uno:list" as list
import "uno:string"
import "posix:channel" as channel
import {
  type =ChannelPair,
  type =Receiver,
  type ReceiveTicket,
  type SendTicket,
  ChannelPair,
} from "posix:channel"
import "posix:clock" as clock
import "posix:env" as env
import "posix:fs" as fs
import "posix:io" as io
import "posix:io/fd" as streams
import "posix:net" as net
import {
  type =Reactor,
  type Connection,
  type Event,
  type Listener,
  type WaitTimeout,
} from "posix:net"
import "posix:net/http_client" as client
import {
  type =ConnectionPool,
  type =StreamTask,
  type =Task,
  type ClientHeader,
  type ClientRequest,
  type HttpClientError,
  type Method,
  type PooledMethod,
  ClientResponse,
  HttpClientError,
  HttpGet,
  HttpPost,
  HttpPut,
  PooledGet,
  PooledHead,
  PooledPost,
} from "posix:net/http_client"
import "posix:net/tls" as tls
import { type =TlsStream, type ServerConfig } from "posix:net/tls"
import "posix:path" as hostPath
import "posix:process" as process
import {
  ChildProcess,
  Exited,
  InheritEnvironmentWith,
  InheritWorkingDirectory,
} from "posix:process"
import { type SystemError } from "posix:system"
import "posix:thread" as thread

/// Report a failed expectation and end the test program with status 1.
function fail(message: String): Never {
  io.eprint(message: message)
  return process.exit(code: 1)
}

// ── The server ─────────────────────────────────────────────────────────────

/// `{PORT}` in a reply stands for the server's port.
type Reply =
  | Reply(text: String)
  /// Sent as soon as the request's header fields have arrived.
  | EarlyReply(text: String)

type ConnectionEnd =
  /// The server closes the connection.
  | HangUp
  /// The server reads one more request and closes without an answer.
  | HangUpOnRequest
  /// The client must close the connection without sending anything more.
  | ExpectClose
  /// The client may still be sending a request body, and then must close.
  | Drain

type ScriptedConnection = ScriptedConnection(replies: List<Reply>, end: ConnectionEnd)

type Security =
  | PlainWire
  | TlsWire(config: ServerConfig)
  /// A CONNECT proxy that is its own origin: it sends `reply` to CONNECT and
  /// then follows the script over TLS on the same connection.
  | TunnelWire(reply: String, config: ServerConfig)

/// The requests as received, and what the client did against the script.
type ServerReport = ServerReport(requests: List<String>, faults: List<String>)

type =Peer =
  | PlainPeer(reactor: =Reactor, connection: Connection)
  | TlsPeer(stream: =TlsStream)

type =PeerRead =
  | PeerData(peer: =Peer, data: Bytes)
  | PeerClosed(reactor: =Reactor)
  | PeerSilent(reactor: =Reactor)

type =PeerWrite =
  | PeerWritten(peer: =Peer)
  | PeerLost(reactor: =Reactor)

type =RequestRead =
  | RequestRead(peer: =Peer, text: String)
  | RequestMissing(reactor: =Reactor, fault: String)

type =ConnectionServed = ConnectionServed(reactor: =Reactor, report: ServerReport)

type RequestExtent =
  | HeadOnly
  | HeadAndBody

let waitMilliseconds: Int = 5000

function serve(
  security: Security,
  script: List<ScriptedConnection>,
  ready: SendTicket<Int>,
  finished: ReceiveTicket<Int>,
): ServerReport {
  let nothing = ServerReport(requests: [], faults: [])
  return match net.create(capacity: need(value: net.capacity(maximumRegistrations: 2))) {
    Err(error) => fault(report: nothing, message: "server reactor: " + inspect(error)),
    Ok(=reactor) => match net.listen(
      reactor: reactor,
      address: need(value: net.bindAddress(host: "127.0.0.1", port: 0)),
      backlog: need(value: net.backlog(maximumPending: 8)),
    ) {
      ListenFailed(=failed, error) => {
        closeReactor(reactor: failed)
        produce fault(report: nothing, message: "server listen: " + inspect(error))
      },
      Listening(=listening, listener) => match net.localPort(
        reactor: listening,
        listener: listener,
      ) {
        LocalPortFailed(=failed, error) => {
          closeReactor(reactor: failed)
          produce fault(report: nothing, message: "server port: " + inspect(error))
        },
        LocalPort(=bound, port) => {
          announce(ready: ready, port: port)
          let ConnectionServed(reactor: =served, report: report) = serveConnections(
            reactor: bound,
            listener: listener,
            port: port,
            security: security,
            script: script,
            report: nothing,
          )
          awaitFinish(finished: finished)
          produce match net.accept(reactor: served, listener: listener) {
            AcceptWouldBlock(=quiet) => {
              closeReactor(reactor: quiet)
              produce report
            },
            Accepted(=busy, _) => {
              closeReactor(reactor: busy)
              produce fault(report: report, message: "the client opened an extra connection")
            },
            AcceptFailed(=failed, error) => {
              closeReactor(reactor: failed)
              produce fault(report: report, message: "server accept: " + inspect(error))
            },
          }
        },
      },
    },
  }
}

function announce(ready: SendTicket<Int>, port: Int): void {
  let =sender = match channel.claimSender(ticket: ready) {
    Ok(=claimed) => claimed,
    Err(error) => fail(message: "ready channel: " + inspect(error)),
  }
  return match channel.trySend(sender: sender, value: port) {
    Sent(=next) => channel.closeSender(sender: next),
    SendFull(=next) => channel.closeSender(sender: next),
    SendTimedOut(=next) => channel.closeSender(sender: next),
    SendClosed(=next) => channel.closeSender(sender: next),
  }
}

/// The main thread closes its end once the client is done.
function awaitFinish(finished: ReceiveTicket<Int>): void {
  let =receiver = match channel.claimReceiver(ticket: finished) {
    Ok(=claimed) => claimed,
    Err(error) => fail(message: "finish channel: " + inspect(error)),
  }
  return match channel.receive(
    receiver: receiver,
    timeout: need(value: streams.waitTimeout(milliseconds: 60000)),
  ) {
    Received(=next, _) => channel.closeReceiver(receiver: next),
    ReceiveEmpty(=next) => channel.closeReceiver(receiver: next),
    ReceiveTimedOut(=next) => channel.closeReceiver(receiver: next),
    ReceiveClosed(=next) => channel.closeReceiver(receiver: next),
  }
}

function serveConnections(
  reactor: =Reactor,
  listener: Listener,
  port: Int,
  security: Security,
  script: List<ScriptedConnection>,
  report: ServerReport,
): =ConnectionServed {
  return match script {
    [] => ConnectionServed(reactor: reactor, report: report),
    [next, ...rest] => match net.wait(
      reactor: reactor,
      timeout: need(value: net.waitTimeout(milliseconds: waitMilliseconds)),
    ) {
      WaitTimedOut(=quiet) => ConnectionServed(
        reactor: quiet,
        report: fault(report: report, message: "the client did not open an expected connection"),
      ),
      ReactorWaitFailed(=failed, error) => ConnectionServed(
        reactor: failed,
        report: fault(report: report, message: "server wait: " + inspect(error)),
      ),
      Ready(=woken, _) => match net.accept(reactor: woken, listener: listener) {
        AcceptWouldBlock(=again) => serveConnections(
          reactor: again,
          listener: listener,
          port: port,
          security: security,
          script: script,
          report: report,
        ),
        AcceptFailed(=failed, error) => ConnectionServed(
          reactor: failed,
          report: fault(report: report, message: "server accept: " + inspect(error)),
        ),
        Accepted(=accepted, connection) => {
          let ConnectionServed(reactor: =after, report: updated) = match security {
            PlainWire => serveReplies(
              peer: PlainPeer(reactor: accepted, connection: connection),
              port: port,
              replies: next.replies,
              end: next.end,
              report: report,
            ),
            TlsWire(config) => serveSecure(
              reactor: accepted,
              connection: connection,
              config: config,
              port: port,
              script: next,
              report: report,
            ),
            TunnelWire(reply, config) => serveTunnel(
              reactor: accepted,
              connection: connection,
              reply: reply,
              config: config,
              port: port,
              script: next,
              report: report,
            ),
          }
          produce serveConnections(
            reactor: after,
            listener: listener,
            port: port,
            security: security,
            script: rest,
            report: updated,
          )
        },
      },
    },
  }
}

function serveSecure(
  reactor: =Reactor,
  connection: Connection,
  config: ServerConfig,
  port: Int,
  script: ScriptedConnection,
  report: ServerReport,
): =ConnectionServed {
  return match tls.acceptServer(
    reactor: reactor,
    connection: connection,
    config: config,
    timeoutMilliseconds: waitMilliseconds,
  ) {
    ServerAcceptFailed(=failed, error) => ConnectionServed(
      reactor: failed,
      report: fault(report: report, message: "server handshake: " + inspect(error)),
    ),
    ServerAccepted(=session) => serveReplies(
      peer: TlsPeer(stream: session),
      port: port,
      replies: script.replies,
      end: script.end,
      report: report,
    ),
  }
}

function serveTunnel(
  reactor: =Reactor,
  connection: Connection,
  reply: String,
  config: ServerConfig,
  port: Int,
  script: ScriptedConnection,
  report: ServerReport,
): =ConnectionServed {
  return match readRequest(
    peer: PlainPeer(reactor: reactor, connection: connection),
    received: bytes.empty,
    extent: HeadOnly,
  ) {
    RequestMissing(=missing, message) => ConnectionServed(
      reactor: missing,
      report: fault(report: report, message: message),
    ),
    RequestRead(=asked, _) => match peerWrite(
      peer: asked,
      contents: bytes.fromUtf8(of: reply),
    ) {
      PeerLost(=lost) => ConnectionServed(
        reactor: lost,
        report: fault(report: report, message: "the client closed before the proxy's reply"),
      ),
      PeerWritten(TlsPeer(=session)) => ConnectionServed(
        reactor: peerClose(peer: TlsPeer(stream: session)),
        report: fault(report: report, message: "the proxy hop is not plain"),
      ),
      PeerWritten(PlainPeer(=open, tunnel)) => serveSecure(
        reactor: open,
        connection: tunnel,
        config: config,
        port: port,
        script: script,
        report: report,
      ),
    },
  }
}

function serveReplies(
  peer: =Peer,
  port: Int,
  replies: List<Reply>,
  end: ConnectionEnd,
  report: ServerReport,
): =ConnectionServed {
  return match replies {
    [] => endConnection(peer: peer, end: end, report: report),
    [reply, ...rest] => {
      let extent = match reply {
        Reply(_) => HeadAndBody,
        EarlyReply(_) => HeadOnly,
      }
      let text = match reply {
        Reply(value) => value,
        EarlyReply(value) => value,
      }
      produce match readRequest(peer: peer, received: bytes.empty, extent: extent) {
        RequestMissing(=reactor, message) => ConnectionServed(
          reactor: reactor,
          report: fault(report: report, message: message),
        ),
        RequestRead(=asked, request) => match peerWrite(
          peer: asked,
          contents: bytes.fromUtf8(of: string.replaceAll(
            of: text,
            target: "{PORT}",
            with: int.toString(of: port),
          )),
        ) {
          PeerLost(=reactor) => ConnectionServed(
            reactor: reactor,
            report: fault(report: report, message: "the client closed before its reply"),
          ),
          PeerWritten(=answered) => serveReplies(
            peer: answered,
            port: port,
            replies: rest,
            end: end,
            report: ServerReport(
              requests: list.append(item: request, onto: report.requests),
              faults: report.faults,
            ),
          ),
        },
      }
    },
  }
}

function endConnection(
  peer: =Peer,
  end: ConnectionEnd,
  report: ServerReport,
): =ConnectionServed {
  return match end {
    HangUp => ConnectionServed(reactor: peerClose(peer: peer), report: report),
    HangUpOnRequest => match readRequest(
      peer: peer,
      received: bytes.empty,
      extent: HeadAndBody,
    ) {
      RequestMissing(=reactor, message) => ConnectionServed(
        reactor: reactor,
        report: fault(report: report, message: message),
      ),
      RequestRead(=asked, request) => ConnectionServed(
        reactor: peerClose(peer: asked),
        report: ServerReport(
          requests: list.append(item: request, onto: report.requests),
          faults: report.faults,
        ),
      ),
    },
    ExpectClose => match peerRead(peer: peer) {
      PeerClosed(=reactor) => ConnectionServed(reactor: reactor, report: report),
      PeerSilent(=reactor) => ConnectionServed(
        reactor: reactor,
        report: fault(report: report, message: "the client kept a connection open"),
      ),
      PeerData(=busy, _) => ConnectionServed(
        reactor: peerClose(peer: busy),
        report: fault(report: report, message: "the client reused a connection"),
      ),
    },
    Drain => match peerRead(peer: peer) {
      PeerClosed(=reactor) => ConnectionServed(reactor: reactor, report: report),
      PeerSilent(=reactor) => ConnectionServed(
        reactor: reactor,
        report: fault(report: report, message: "the client kept a connection open"),
      ),
      PeerData(=busy, _) => endConnection(peer: busy, end: Drain, report: report),
    },
  }
}

function readRequest(peer: =Peer, received: Bytes, extent: RequestExtent): =RequestRead {
  let text = match bytes.toUtf8(of: received) {
    Some(value) => value,
    None => "",
  }
  let complete = match string.indexOf(of: text, needle: "\u{D}\n\u{D}\n", from: 0) {
    None => false,
    Some(end) => match extent {
      HeadOnly => true,
      HeadAndBody => string.length(of: text)
        >= add(left: end, right: add(left: 4, right: declaredLength(text: text))),
    },
  }
  if (complete) {
    return RequestRead(peer: peer, text: text)
  }
  return match peerRead(peer: peer) {
    PeerData(=next, chunk) => readRequest(
      peer: next,
      received: bytes.concat(left: received, right: chunk),
      extent: extent,
    ),
    PeerClosed(=reactor) => RequestMissing(
      reactor: reactor,
      fault: "the client closed instead of sending an expected request",
    ),
    PeerSilent(=reactor) => RequestMissing(
      reactor: reactor,
      fault: "the client did not send an expected request",
    ),
  }
}

function declaredLength(text: String): Int {
  let marker = "\nContent-Length: "
  return match string.indexOf(of: text, needle: marker, from: 0) {
    None => 0,
    Some(at) => {
      let from = add(left: at, right: string.length(of: marker))
      let to = match string.indexOf(of: text, needle: "\u{D}", from: from) {
        Some(end) => end,
        None => fail(message: "a complete head has no line end"),
      }
      produce match int.fromString(of: string.slice(of: text, from: from, to: to)) {
        Ok(length) => length,
        Err(_) => fail(message: "the client sent an invalid Content-Length"),
      }
    },
  }
}

function peerRead(peer: =Peer): =PeerRead {
  return match peer {
    PlainPeer(=reactor, connection) => plainRead(
      reactor: reactor,
      connection: connection,
      deadline: add(left: now(), right: waitMilliseconds),
    ),
    TlsPeer(=session) => match tls.read(
      stream: session,
      maximumBytes: 65536,
      timeoutMilliseconds: waitMilliseconds,
    ) {
      TlsData(=next, chunk) => PeerData(peer: TlsPeer(stream: next), data: chunk),
      TlsEnd(=next) => PeerClosed(reactor: peerClose(peer: TlsPeer(stream: next))),
      // The worker may close without close_notify after refusing a response.
      TlsReadFailed(=reactor, error) => if (string.contains(
        of: inspect(error),
        substring: "TimedOut",
      )) {
        produce PeerSilent(reactor: reactor)
      } else {
        produce PeerClosed(reactor: reactor)
      },
    },
  }
}

function plainRead(reactor: =Reactor, connection: Connection, deadline: Int): =PeerRead {
  return match net.read(reactor: reactor, connection: connection, maximumBytes: 65536) {
    ReadData(=next, chunk) => PeerData(
      peer: PlainPeer(reactor: next, connection: connection),
      data: chunk,
    ),
    ReadEnd(=next) => PeerClosed(
      reactor: peerClose(peer: PlainPeer(reactor: next, connection: connection)),
    ),
    // Closing with unread bytes resets the connection.
    ReadFailed(=next, _) => PeerClosed(
      reactor: peerClose(peer: PlainPeer(reactor: next, connection: connection)),
    ),
    ReadWouldBlock(=next) => if (now() >= deadline) {
      produce PeerSilent(
        reactor: peerClose(peer: PlainPeer(reactor: next, connection: connection)),
      )
    } else {
      produce match net.wait(
        reactor: next,
        timeout: need(value: net.waitTimeout(milliseconds: 100)),
      ) {
        Ready(=woken, _) => plainRead(
          reactor: woken,
          connection: connection,
          deadline: deadline,
        ),
        WaitTimedOut(=quiet) => plainRead(
          reactor: quiet,
          connection: connection,
          deadline: deadline,
        ),
        ReactorWaitFailed(=failed, error) => {
          closeReactor(reactor: failed)
          produce fail(message: "server wait: " + inspect(error))
        },
      }
    },
  }
}

function peerWrite(peer: =Peer, contents: Bytes): =PeerWrite {
  return match peer {
    // Replies are far smaller than a socket buffer.
    PlainPeer(=reactor, connection) => match net.write(
      reactor: reactor,
      connection: connection,
      contents: contents,
    ) {
      WriteProgress(=next, count) => if (count == bytes.length(of: contents)) {
        produce PeerWritten(peer: PlainPeer(reactor: next, connection: connection))
      } else {
        produce PeerLost(
          reactor: peerClose(peer: PlainPeer(reactor: next, connection: connection)),
        )
      },
      WriteWouldBlock(=next) => PeerLost(
        reactor: peerClose(peer: PlainPeer(reactor: next, connection: connection)),
      ),
      WriteFailed(=next, _) => PeerLost(
        reactor: peerClose(peer: PlainPeer(reactor: next, connection: connection)),
      ),
    },
    TlsPeer(=session) => match tls.write(
      stream: session,
      contents: contents,
      timeoutMilliseconds: waitMilliseconds,
    ) {
      TlsWritten(=next) => PeerWritten(peer: TlsPeer(stream: next)),
      TlsWriteFailed(=reactor, _) => PeerLost(reactor: reactor),
    },
  }
}

function peerClose(peer: =Peer): =Reactor {
  return match peer {
    PlainPeer(=reactor, connection) => match net.closeConnection(
      reactor: reactor,
      connection: connection,
    ) {
      RegistrationClosed(=next) => next,
      RegistrationCloseFailed(=next, _) => next,
    },
    TlsPeer(=session) => match tls.closeConnection(stream: session) {
      TlsConnectionClosed(=next) => next,
      TlsConnectionCloseFailed(=next, _) => next,
    },
  }
}

function closeReactor(reactor: =Reactor): void {
  return match net.close(reactor: reactor) {
    Ok(_) => void,
    Err(error) => fail(message: "cannot close a test reactor: " + inspect(error)),
  }
}

function fault(report: ServerReport, message: String): ServerReport {
  return ServerReport(
    requests: report.requests,
    faults: list.append(item: message, onto: report.faults),
  )
}

function openSignal(): =ChannelPair<Int> {
  let =opened: Result<=ChannelPair<Int>, SystemError> = channel.create(capacity: 1)
  return match opened {
    Ok(=pair) => pair,
    Err(error) => fail(message: "test channel: " + inspect(error)),
  }
}

function noServer(receiver: =Receiver<Int>): List<String> {
  channel.closeReceiver(receiver: receiver)
  return ["the server did not start"]
}

/// Run `talk` against a server that follows `script`.
function withServer(
  security: Security,
  script: List<ScriptedConnection>,
  talk: (port: Int) => List<String>,
): ServerReport {
  let ChannelPair(sender: =readySender, receiver: =readyReceiver) = openSignal()
  let ChannelPair(sender: =finishSender, receiver: =finishReceiver) = openSignal()
  let ready: SendTicket<Int> = channel.detachSender(sender: readySender)
  let finished: ReceiveTicket<Int> = channel.detachReceiver(receiver: finishReceiver)
  let =server = match thread.spawn(
    name: "http-peer",
    run: () => serve(security: security, script: script, ready: ready, finished: finished),
  ) {
    Ok(=started) => started,
    Err(error) => fail(message: "server thread: " + inspect(error)),
  }
  let failures = match channel.receive(
    receiver: readyReceiver,
    timeout: need(value: streams.waitTimeout(milliseconds: waitMilliseconds)),
  ) {
    Received(=next, port) => {
      channel.closeReceiver(receiver: next)
      produce talk(port: port)
    },
    ReceiveEmpty(=next) => noServer(receiver: next),
    ReceiveTimedOut(=next) => noServer(receiver: next),
    ReceiveClosed(=next) => noServer(receiver: next),
  }
  channel.closeSender(sender: finishSender)
  return match thread.join(thread: server) {
    Err(error) => fail(message: "server thread: " + inspect(error)),
    Ok(report) => ServerReport(
      requests: report.requests,
      faults: joined(left: failures, right: report.faults),
    ),
  }
}

// ── The clients ────────────────────────────────────────────────────────────

type Answer =
  | Answered(status: Int, headerBlock: String, body: String)
  | Failed(message: String)

type =PooledTalk = PooledTalk(pool: =ConnectionPool, answer: Answer)

function pooledAnswer(
  pool: =ConnectionPool,
  method: PooledMethod,
  port: Int,
  body: String,
): =PooledTalk {
  let request = need(value: client.pooledRequest(
    method: method,
    address: "http://127.0.0.1:" + int.toString(of: port) + "/",
    headers: [],
    body: bytes.fromUtf8(of: body),
    timeoutMilliseconds: waitMilliseconds,
    maximumResponseBytes: 65536,
  ))
  return match client.requestPooled(pool: pool, request: request) {
    PooledCompleted(=next, response) => PooledTalk(
      pool: next,
      answer: answered(response: response),
    ),
    PooledFailed(=next, HttpClientError(message)) => PooledTalk(
      pool: next,
      answer: Failed(message: message),
    ),
  }
}

function answered(response: ClientResponse): Answer {
  return Answered(
    status: response.status,
    headerBlock: response.headerBlock,
    body: text(of: response.body),
  )
}

/// Send each request on one pool, in order.
function pooledAnswers(port: Int, requests: List<PoolRequest>): List<Answer> {
  let config = need(value: client.poolConfig(
    maxIdlePerHost: 1,
    maxTotalIdle: 1,
    caBundlePath: None,
  ))
  let =pool = match client.openPool(config: config) {
    Ok(=opened) => opened,
    Err(error) => fail(message: "open pool: " + error.message),
  }
  return pooledAnswersFrom(pool: pool, port: port, requests: requests, answers: [])
}

type PoolRequest = PoolRequest(method: PooledMethod, body: String)

function pooledAnswersFrom(
  pool: =ConnectionPool,
  port: Int,
  requests: List<PoolRequest>,
  answers: List<Answer>,
): List<Answer> {
  return match requests {
    [] => {
      let PoolClosed = client.closePool(pool: pool)
      produce answers
    },
    [PoolRequest(method, body), ...rest] => {
      let PooledTalk(pool: =next, answer: answer) = pooledAnswer(
        pool: pool,
        method: method,
        port: port,
        body: body,
      )
      produce pooledAnswersFrom(
        pool: next,
        port: port,
        requests: rest,
        answers: list.append(item: answer, onto: answers),
      )
    },
  }
}

function secureRequest(
  method: Method,
  port: Int,
  body: String,
  maximumRedirects: Int,
): ClientRequest {
  return need(value: client.request(
    method: method,
    url: "https://127.0.0.1:" + int.toString(of: port) + "/start",
    headers: [
      requestHeader(name: "Authorization", value: "Bearer secret"),
      requestHeader(name: "Cookie", value: "session=1"),
      requestHeader(name: "Content-Type", value: "text/plain"),
      requestHeader(name: "content-language", value: "en"),
      requestHeader(name: "Digest", value: "sha-256=unchecked"),
      requestHeader(name: "X-Trace", value: "kept"),
    ],
    body: bytes.fromUtf8(of: body),
    timeoutMilliseconds: waitMilliseconds,
    maximumResponseBytes: 65536,
    maximumRedirects: maximumRedirects,
  ))
}

function requestHeader(name: String, value: String): ClientHeader {
  return need(value: client.header(name: name, value: value))
}

function openReactor(): =Reactor {
  return match net.create(capacity: need(value: net.capacity(maximumRegistrations: 2))) {
    Ok(=reactor) => reactor,
    Err(error) => fail(message: "client reactor: " + inspect(error)),
  }
}

let clientWait: WaitTimeout = need(value: net.waitTimeout(milliseconds: 10000))

function secureAnswer(request: ClientRequest): Answer {
  return match client.start(reactor: openReactor(), request: request) {
    RequestStartFailed(=reactor, error) => {
      closeReactor(reactor: reactor)
      produce Failed(message: error.message)
    },
    RequestStarted(=reactor, =task) => pollAnswer(reactor: reactor, task: task),
  }
}

function pollAnswer(reactor: =Reactor, task: =Task): Answer {
  return match net.wait(reactor: reactor, timeout: clientWait) {
    ReactorWaitFailed(=failed, error) => abandon(
      reactor: failed,
      task: task,
      message: inspect(error),
    ),
    WaitTimedOut(=quiet) => abandon(reactor: quiet, task: task, message: "client wait timed out"),
    Ready(=woken, event) => match client.poll(reactor: woken, task: task, event: event) {
      RequestPending(=next, =pending) => pollAnswer(reactor: next, task: pending),
      RequestCompleted(=next, response) => {
        closeReactor(reactor: next)
        produce answered(response: response)
      },
      RequestFailed(=next, error) => {
        closeReactor(reactor: next)
        produce Failed(message: error.message)
      },
    },
  }
}

function abandon(reactor: =Reactor, task: =Task, message: String): Answer {
  match client.cancel(reactor: reactor, task: task) {
    RequestCancelled(=next) => closeReactor(reactor: next),
    RequestCancelFailed(=next, _) => closeReactor(reactor: next),
  }
  return fail(message: "the client never finished: " + message)
}

function streamedAnswer(request: ClientRequest): Answer {
  return match client.startStream(reactor: openReactor(), request: request) {
    StreamStartFailed(=reactor, error) => {
      closeReactor(reactor: reactor)
      produce Failed(message: error.message)
    },
    StreamStarted(=reactor, =task) => awaitStream(
      reactor: reactor,
      task: task,
      soFar: Answered(status: 0, headerBlock: "", body: ""),
    ),
  }
}

function awaitStream(reactor: =Reactor, task: =StreamTask, soFar: Answer): Answer {
  return match net.wait(reactor: reactor, timeout: clientWait) {
    ReactorWaitFailed(=failed, error) => abandonStream(
      reactor: failed,
      task: task,
      message: inspect(error),
    ),
    WaitTimedOut(=quiet) => abandonStream(
      reactor: quiet,
      task: task,
      message: "client wait timed out",
    ),
    Ready(=woken, event) => stepStream(reactor: woken, task: task, event: event, soFar: soFar),
  }
}

function stepStream(
  reactor: =Reactor,
  task: =StreamTask,
  event: Event,
  soFar: Answer,
): Answer {
  return match client.pollStream(reactor: reactor, task: task, event: event) {
    StreamPending(=next, =pending) => awaitStream(reactor: next, task: pending, soFar: soFar),
    StreamHead(=next, =open, status, headerBlock) => stepStream(
      reactor: next,
      task: open,
      event: event,
      soFar: Answered(status: status, headerBlock: headerBlock, body: ""),
    ),
    StreamBodyChunk(=next, =open, chunk) => stepStream(
      reactor: next,
      task: open,
      event: event,
      soFar: match soFar {
        Answered(status, headerBlock, body) => Answered(
          status: status,
          headerBlock: headerBlock,
          body: body + text(of: chunk),
        ),
        Failed(message) => Failed(message: message),
      },
    ),
    StreamCompleted(=next) => {
      closeReactor(reactor: next)
      produce soFar
    },
    StreamFailed(=next, error) => {
      closeReactor(reactor: next)
      produce Failed(message: error.message)
    },
  }
}

function abandonStream(reactor: =Reactor, task: =StreamTask, message: String): Answer {
  match client.cancelStream(reactor: reactor, task: task) {
    RequestCancelled(=next) => closeReactor(reactor: next),
    RequestCancelFailed(=next, _) => closeReactor(reactor: next),
  }
  return fail(message: "the client never finished: " + message)
}

// ── Response cases ─────────────────────────────────────────────────────────

type ModelHead = ModelHead(
  version: HttpVersion,
  status: StatusClass,
  headers: List<HeaderEvent>,
)

type Expected =
  /// Delivered on a connection that carries the next request too.
  | Kept(status: Int, body: String)
  /// Delivered on a connection that the client then closes.
  | Closed(status: Int, body: String)
  | Refused

type ResponseCase = ResponseCase(
  name: String,
  method: HttpMethod,
  heads: List<ModelHead>,
  reply: String,
  end: ConnectionEnd,
  /// Where the model must be after `heads`, and what then reaches the client.
  reading: ExchangePhase,
  events: List<ExchangeEvent>,
  expected: Expected,
)

/// Status line and field lines, then the body bytes.
function wire(lines: List<String>, body: String): String {
  return string.join(items: lines, separator: "\u{D}\n") + "\u{D}\n\u{D}\n" + body
}

function chunkedHello(extension: String, trailers: String): String {
  return "3" + extension + "\u{D}\nhel\u{D}\n2\u{D}\nlo\u{D}\n0\u{D}\n" + trailers + "\u{D}\n"
}

let okReply: String = "HTTP/1.1 200 OK\u{D}\nContent-Length: 2\u{D}\n\u{D}\nok"

function head(status: StatusClass, headers: List<HeaderEvent>): ModelHead {
  return ModelHead(version: Http11, status: status, headers: headers)
}

let fixed: HeaderEvent = SeenValidContentLength(kind: LengthPositive)
let chunked: HeaderEvent = SeenTransferEncoding(coding: CodingChunked)
let keepAlive: HeaderEvent = SeenConnection(token: ConnKeepAlive)
let closing: HeaderEvent = SeenConnection(token: ConnClose)

function responseCase(
  name: String,
  heads: List<ModelHead>,
  reply: String,
  reading: ExchangePhase,
  events: List<ExchangeEvent>,
  expected: Expected,
): ResponseCase {
  return ResponseCase(
    name: name,
    method: MethodGet,
    heads: heads,
    reply: reply,
    end: ExpectClose,
    reading: reading,
    events: events,
    expected: expected,
  )
}

/// A response that the server cuts short by closing the connection.
function truncatedCase(
  name: String,
  headers: List<HeaderEvent>,
  reply: String,
  reading: ExchangePhase,
  events: List<ExchangeEvent>,
): ResponseCase {
  return ResponseCase(
    name: name,
    method: MethodGet,
    heads: [head(status: Success2xx, headers: headers)],
    reply: reply,
    end: HangUp,
    reading: reading,
    events: events,
    expected: Refused,
  )
}

let helloChunks: List<ExchangeEvent> = [
  PositiveChunkHeader,
  ChunkDataComplete,
  PositiveChunkHeader,
  ChunkDataComplete,
  ZeroChunkHeader,
  TrailersComplete,
]

let responseCases: List<ResponseCase> = [
  responseCase(
    name: "fixed length",
    heads: [head(status: Success2xx, headers: [fixed])],
    reply: wire(lines: ["HTTP/1.1 200 OK", "Content-Length: 5"], body: "hello"),
    reading: ReadingFixedBody(reuse: Reusable),
    events: [FixedBodyComplete],
    expected: Kept(status: 200, body: "hello"),
  ),
  responseCase(
    name: "zero length",
    heads: [head(status: Success2xx, headers: [SeenValidContentLength(kind: LengthZero)])],
    reply: wire(lines: ["HTTP/1.1 200 OK", "Content-Length: 0"], body: ""),
    reading: ReadingFixedBody(reuse: Reusable),
    events: [FixedBodyComplete],
    expected: Kept(status: 200, body: ""),
  ),
  responseCase(
    name: "Content-Length then Transfer-Encoding",
    heads: [head(status: Success2xx, headers: [fixed, chunked])],
    reply: wire(
      lines: ["HTTP/1.1 200 OK", "Content-Length: 5", "Transfer-Encoding: chunked"],
      body: chunkedHello(extension: "", trailers: ""),
    ),
    reading: ExchangeFailed,
    events: [],
    expected: Refused,
  ),
  responseCase(
    name: "Transfer-Encoding then Content-Length",
    heads: [head(status: Success2xx, headers: [chunked, SeenOtherHeader, fixed])],
    reply: wire(
      lines: [
        "HTTP/1.1 200 OK", "Transfer-Encoding: chunked", "X-Between: 1", "Content-Length: 5",
      ],
      body: chunkedHello(extension: "", trailers: ""),
    ),
    reading: ExchangeFailed,
    events: [],
    expected: Refused,
  ),
  responseCase(
    name: "differing Content-Length",
    heads: [head(status: Success2xx, headers: [fixed, SeenConflictingContentLength])],
    reply: wire(
      lines: ["HTTP/1.1 200 OK", "Content-Length: 5", "Content-Length: 7"],
      body: "hello",
    ),
    reading: ExchangeFailed,
    events: [],
    expected: Refused,
  ),
  responseCase(
    name: "repeated Content-Length",
    heads: [head(status: Success2xx, headers: [fixed, fixed])],
    reply: wire(
      lines: ["HTTP/1.1 200 OK", "Content-Length: 5", "Content-Length: 5"],
      body: "hello",
    ),
    reading: ReadingFixedBody(reuse: Reusable),
    events: [FixedBodyComplete],
    expected: Kept(status: 200, body: "hello"),
  ),
  responseCase(
    name: "signed Content-Length",
    heads: [head(status: Success2xx, headers: [SeenInvalidContentLength])],
    reply: wire(lines: ["HTTP/1.1 200 OK", "Content-Length: +5"], body: "hello"),
    reading: ExchangeFailed,
    events: [],
    expected: Refused,
  ),
  responseCase(
    name: "unsupported Transfer-Encoding",
    heads: [head(
      status: Success2xx,
      headers: [SeenTransferEncoding(coding: CodingOther)],
    )],
    reply: wire(lines: ["HTTP/1.1 200 OK", "Transfer-Encoding: gzip"], body: "hello"),
    reading: ExchangeFailed,
    events: [],
    expected: Refused,
  ),
  responseCase(
    name: "repeated Transfer-Encoding",
    heads: [head(status: Success2xx, headers: [chunked, chunked])],
    reply: wire(
      lines: ["HTTP/1.1 200 OK", "Transfer-Encoding: chunked", "Transfer-Encoding: chunked"],
      body: chunkedHello(extension: "", trailers: ""),
    ),
    reading: ExchangeFailed,
    events: [],
    expected: Refused,
  ),
  responseCase(
    name: "HTTP/1.0 with Transfer-Encoding",
    heads: [ModelHead(version: Http10, status: Success2xx, headers: [chunked])],
    reply: wire(
      lines: ["HTTP/1.0 200 OK", "Transfer-Encoding: chunked"],
      body: chunkedHello(extension: "", trailers: ""),
    ),
    reading: ExchangeFailed,
    events: [],
    expected: Refused,
  ),
  responseCase(
    name: "HTTP/1.0 with keep-alive",
    heads: [ModelHead(version: Http10, status: Success2xx, headers: [keepAlive, fixed])],
    reply: wire(
      lines: ["HTTP/1.0 200 OK", "Connection: keep-alive", "Content-Length: 5"],
      body: "hello",
    ),
    reading: ReadingFixedBody(reuse: MustClose),
    events: [FixedBodyComplete],
    expected: Closed(status: 200, body: "hello"),
  ),
  responseCase(
    name: "101 Switching Protocols",
    heads: [head(status: SwitchingProtocols101, headers: [SeenOtherHeader])],
    reply: wire(lines: ["HTTP/1.1 101 Switching Protocols", "Upgrade: h2c"], body: ""),
    reading: ExchangeFailed,
    events: [],
    expected: Refused,
  ),
  responseCase(
    name: "interim responses",
    heads: [
      head(status: Interim100, headers: []),
      head(status: OtherInterim1xx, headers: [SeenOtherHeader]),
      head(status: Success2xx, headers: [fixed]),
    ],
    reply: wire(lines: ["HTTP/1.1 100 Continue"], body: "")
      + wire(lines: ["HTTP/1.1 103 Early Hints", "Link: </a.css>; rel=preload"], body: "")
      + wire(lines: ["HTTP/1.1 200 OK", "Content-Length: 5"], body: "hello"),
    reading: ReadingFixedBody(reuse: Reusable),
    events: [FixedBodyComplete],
    expected: Kept(status: 200, body: "hello"),
  ),
  responseCase(
    name: "interim response that closes",
    heads: [
      head(status: Interim100, headers: [closing]),
      head(status: OtherInterim1xx, headers: [keepAlive]),
      head(status: Success2xx, headers: [keepAlive, fixed]),
    ],
    reply: wire(lines: ["HTTP/1.1 100 Continue", "Connection: close"], body: "")
      + wire(lines: ["HTTP/1.1 103 Early Hints", "Connection: keep-alive"], body: "")
      + wire(
        lines: ["HTTP/1.1 200 OK", "Connection: keep-alive", "Content-Length: 5"],
        body: "hello",
      ),
    reading: ReadingFixedBody(reuse: MustClose),
    events: [FixedBodyComplete],
    expected: Closed(status: 200, body: "hello"),
  ),
  responseCase(
    name: "interim response with Transfer-Encoding",
    heads: [
      head(status: Interim100, headers: [chunked]),
      head(status: Success2xx, headers: [fixed]),
    ],
    reply: wire(lines: ["HTTP/1.1 100 Continue", "Transfer-Encoding: chunked"], body: "")
      + wire(lines: ["HTTP/1.1 200 OK", "Content-Length: 5"], body: "hello"),
    reading: ReadingFixedBody(reuse: MustClose),
    events: [FixedBodyComplete],
    expected: Closed(status: 200, body: "hello"),
  ),
  responseCase(
    name: "interim response with Content-Length",
    heads: [
      head(status: OtherInterim1xx, headers: [fixed]),
      head(status: Success2xx, headers: [fixed]),
    ],
    reply: wire(lines: ["HTTP/1.1 103 Early Hints", "Content-Length: 5"], body: "")
      + wire(lines: ["HTTP/1.1 200 OK", "Content-Length: 5"], body: "hello"),
    reading: ReadingFixedBody(reuse: MustClose),
    events: [FixedBodyComplete],
    expected: Closed(status: 200, body: "hello"),
  ),
  responseCase(
    name: "interim response with both framings",
    heads: [
      head(status: Interim100, headers: [fixed, chunked]),
      head(status: Success2xx, headers: [fixed]),
    ],
    reply: wire(
      lines: ["HTTP/1.1 100 Continue", "Content-Length: 5", "Transfer-Encoding: chunked"],
      body: "",
    ) + wire(lines: ["HTTP/1.1 200 OK", "Content-Length: 5"], body: "hello"),
    reading: ExchangeFailed,
    events: [],
    expected: Refused,
  ),
  ResponseCase(
    name: "HEAD with a length",
    method: MethodHead,
    heads: [head(status: Success2xx, headers: [fixed])],
    reply: wire(lines: ["HTTP/1.1 200 OK", "Content-Length: 99999"], body: ""),
    end: ExpectClose,
    reading: ExchangeDone(reuse: Reusable),
    events: [],
    expected: Kept(status: 200, body: ""),
  ),
  ResponseCase(
    name: "HEAD with a transfer coding",
    method: MethodHead,
    heads: [head(status: Success2xx, headers: [chunked])],
    reply: wire(lines: ["HTTP/1.1 200 OK", "Transfer-Encoding: chunked"], body: ""),
    end: ExpectClose,
    reading: ExchangeDone(reuse: Reusable),
    events: [],
    expected: Kept(status: 200, body: ""),
  ),
  responseCase(
    name: "204",
    heads: [head(status: NoContent204, headers: [])],
    reply: wire(lines: ["HTTP/1.1 204 No Content", "X-A: 1"], body: ""),
    reading: ExchangeDone(reuse: Reusable),
    events: [],
    expected: Kept(status: 204, body: ""),
  ),
  responseCase(
    name: "204 with a zero length",
    heads: [head(status: NoContent204, headers: [SeenValidContentLength(kind: LengthZero)])],
    reply: wire(lines: ["HTTP/1.1 204 No Content", "Content-Length: 0"], body: ""),
    reading: ExchangeDone(reuse: Reusable),
    events: [],
    expected: Kept(status: 204, body: ""),
  ),
  responseCase(
    name: "204 with a body",
    heads: [head(status: NoContent204, headers: [fixed])],
    reply: wire(lines: ["HTTP/1.1 204 No Content", "Content-Length: 5"], body: "hello"),
    reading: ExchangeDone(reuse: MustClose),
    events: [],
    expected: Closed(status: 204, body: ""),
  ),
  responseCase(
    name: "204 with a transfer coding",
    heads: [head(status: NoContent204, headers: [chunked])],
    reply: wire(lines: ["HTTP/1.1 204 No Content", "Transfer-Encoding: chunked"], body: ""),
    reading: ExchangeDone(reuse: MustClose),
    events: [],
    expected: Closed(status: 204, body: ""),
  ),
  responseCase(
    name: "304 with a length",
    heads: [head(status: NotModified304, headers: [fixed])],
    reply: wire(lines: ["HTTP/1.1 304 Not Modified", "Content-Length: 99999"], body: ""),
    reading: ExchangeDone(reuse: Reusable),
    events: [],
    expected: Kept(status: 304, body: ""),
  ),
  responseCase(
    name: "close then keep-alive",
    heads: [head(status: Success2xx, headers: [closing, keepAlive, fixed])],
    reply: wire(
      lines: [
        "HTTP/1.1 200 OK", "Connection: close", "Connection: keep-alive", "Content-Length: 5",
      ],
      body: "hello",
    ),
    reading: ReadingFixedBody(reuse: MustClose),
    events: [FixedBodyComplete],
    expected: Closed(status: 200, body: "hello"),
  ),
  responseCase(
    name: "unknown connection option",
    heads: [head(
      status: Success2xx,
      headers: [SeenConnection(token: ConnOther), keepAlive, fixed],
    )],
    reply: wire(
      lines: [
        "HTTP/1.1 200 OK", "Connection: x-hop", "Connection: keep-alive", "Content-Length: 5",
      ],
      body: "hello",
    ),
    reading: ReadingFixedBody(reuse: MustClose),
    events: [FixedBodyComplete],
    expected: Closed(status: 200, body: "hello"),
  ),
  ResponseCase(
    name: "close-delimited",
    method: MethodGet,
    heads: [head(status: Success2xx, headers: [keepAlive])],
    reply: wire(lines: ["HTTP/1.1 200 OK", "Connection: keep-alive"], body: "hello"),
    end: HangUp,
    reading: ReadingToClose,
    events: [TransportClosed],
    expected: Closed(status: 200, body: "hello"),
  ),
  responseCase(
    name: "chunked with extension and trailer",
    heads: [head(status: Success2xx, headers: [chunked])],
    reply: wire(
      lines: ["HTTP/1.1 200 OK", "Transfer-Encoding: chunked"],
      body: chunkedHello(extension: ";name=\"value\"", trailers: "X-Sum: 1\u{D}\n"),
    ),
    reading: ReadingChunkHeader(reuse: Reusable),
    events: helloChunks,
    expected: Kept(status: 200, body: "hello"),
  ),
  truncatedCase(
    name: "truncated fixed body",
    headers: [fixed],
    reply: wire(lines: ["HTTP/1.1 200 OK", "Content-Length: 5"], body: "hel"),
    reading: ReadingFixedBody(reuse: Reusable),
    events: [TransportClosed],
  ),
  truncatedCase(
    name: "truncated chunk",
    headers: [chunked],
    reply: wire(lines: ["HTTP/1.1 200 OK", "Transfer-Encoding: chunked"], body: "5\u{D}\nhel"),
    reading: ReadingChunkHeader(reuse: Reusable),
    events: [PositiveChunkHeader, TransportClosed],
  ),
  truncatedCase(
    name: "chunked body without a last chunk",
    headers: [chunked],
    reply: wire(
      lines: ["HTTP/1.1 200 OK", "Transfer-Encoding: chunked"],
      body: "5\u{D}\nhello\u{D}\n",
    ),
    reading: ReadingChunkHeader(reuse: Reusable),
    events: [PositiveChunkHeader, ChunkDataComplete, TransportClosed],
  ),
  truncatedCase(
    name: "truncated trailers",
    headers: [chunked],
    reply: wire(
      lines: ["HTTP/1.1 200 OK", "Transfer-Encoding: chunked"],
      body: "5\u{D}\nhello\u{D}\n0\u{D}\nX-Sum: 1\u{D}\n",
    ),
    reading: ReadingChunkHeader(reuse: Reusable),
    events: [PositiveChunkHeader, ChunkDataComplete, ZeroChunkHeader, TransportClosed],
  ),
]

/// The phase that the model reaches after a case's response heads.
function modelPhase(
  method: HttpMethod,
  heads: List<ModelHead>,
  phase: ExchangePhase,
): ExchangePhase {
  return match heads {
    [] => phase,
    [ModelHead(version, status, headers), ...rest] => modelPhase(
      method: method,
      heads: rest,
      phase: protocol.stepExchange(
        phase: phase,
        event: HeadReceived(outcome: protocol.resolveResponseHead(
          method: method,
          version: version,
          status: status,
          headers: headers,
        )),
      ),
    ),
  }
}

/// The model must read the body that the case says, and must end where the wire
/// is expected to.
function modelDisagreement(case: ResponseCase): List<String> {
  let reading = modelPhase(
    method: case.method,
    heads: case.heads,
    phase: AwaitingHead(reuse: Reusable),
  )
  let ending = protocol.runExchange(phase: reading, events: case.events)
  let wanted = match case.expected {
    Refused => ExchangeFailed,
    Kept(_, _) => ExchangeDone(reuse: Reusable),
    Closed(_, _) => ExchangeDone(reuse: MustClose),
  }
  return joined(
    left: checkPhase(reached: reading, wanted: case.reading),
    right: checkPhase(reached: ending, wanted: wanted),
  )
}

function checkPhase(reached: ExchangePhase, wanted: ExchangePhase): List<String> {
  return if (reached == wanted) {
    produce []
  } else {
    produce ["the model reaches " + inspect(reached) + " instead of " + inspect(wanted)]
  }
}

function pooledMethod(method: HttpMethod): PooledMethod {
  return match method {
    MethodHead => PooledHead,
    MethodPost => PooledPost,
    _ => PooledGet,
  }
}

function pooledResponseCase(case: ResponseCase): List<String> {
  let script = match case.expected {
    Kept(_, _) => [ScriptedConnection(
      replies: [Reply(text: case.reply), Reply(text: okReply)],
      end: case.end,
    )],
    Closed(_, _) | Refused => [
      ScriptedConnection(replies: [Reply(text: case.reply)], end: case.end),
      ScriptedConnection(replies: [Reply(text: okReply)], end: ExpectClose),
    ],
  }
  let report = withServer(security: PlainWire, script: script, talk: (port: Int) =>
    match pooledAnswers(port: port, requests: [
      PoolRequest(method: pooledMethod(method: case.method), body: ""),
      PoolRequest(method: PooledGet, body: ""),
    ]) {
      [first, second] => joined(
        left: checkAnswer(answer: first, expected: case.expected),
        right: checkAnswer(answer: second, expected: Kept(status: 200, body: "ok")),
      ),
      _ => ["the pool lost an answer"],
    }
  )
  return joined(left: modelDisagreement(case: case), right: report.faults)
}

function checkAnswer(answer: Answer, expected: Expected): List<String> {
  let matches = match answer {
    Failed(_) => expected == Refused,
    Answered(status, _, body) => match expected {
      Kept(wantedStatus, wantedBody) => status == wantedStatus && body == wantedBody,
      Closed(wantedStatus, wantedBody) => status == wantedStatus && body == wantedBody,
      Refused => false,
    },
  }
  return if (matches) {
    produce []
  } else {
    produce ["expected " + inspect(expected) + ", got " + inspect(answer)]
  }
}

function secureResponseCase(case: ResponseCase, config: ServerConfig): List<String> {
  let report = withServer(
    security: TlsWire(config: config),
    script: [ScriptedConnection(replies: [Reply(text: case.reply)], end: match case.end {
      HangUp => HangUp,
      _ => Drain,
    })],
    talk: (port: Int) => {
      let request = secureRequest(method: HttpGet, port: port, body: "", maximumRedirects: 0)
      produce checkAnswer(answer: secureAnswer(request: request), expected: case.expected)
    },
  )
  return report.faults
}

// ── Pool cases ─────────────────────────────────────────────────────────────

/// One request to fill the pool, then one whose connection the server closes
/// without an answer.
function lostRequestCase(
  method: PooledMethod,
  body: String,
  second: List<ScriptedConnection>,
  expected: Expected,
): List<String> {
  let report = withServer(
    security: PlainWire,
    script: list.prepend(
      item: ScriptedConnection(replies: [Reply(text: okReply)], end: HangUpOnRequest),
      onto: second,
    ),
    talk: (port: Int) => match pooledAnswers(port: port, requests: [
      PoolRequest(method: PooledGet, body: ""),
      PoolRequest(method: method, body: body),
    ]) {
      [first, last] => joined(
        left: checkAnswer(answer: first, expected: Kept(status: 200, body: "ok")),
        right: checkAnswer(answer: last, expected: expected),
      ),
      _ => ["the pool lost an answer"],
    },
  )
  return report.faults
}

/// A GET on a reused connection whose answer starts and then breaks off. The
/// server has begun to answer, so the request must not be sent again.
function partialAnswerCase(partial: String): List<String> {
  let report = withServer(
    security: PlainWire,
    script: [ScriptedConnection(
      replies: [Reply(text: okReply), Reply(text: partial)],
      end: HangUp,
    )],
    talk: (port: Int) => match pooledAnswers(port: port, requests: [
      PoolRequest(method: PooledGet, body: ""),
      PoolRequest(method: PooledGet, body: ""),
    ]) {
      [first, second] => joined(
        left: checkAnswer(answer: first, expected: Kept(status: 200, body: "ok")),
        right: checkAnswer(answer: second, expected: Refused),
      ),
      _ => ["the pool lost an answer"],
    },
  )
  return report.faults
}

/// The first response is followed by bytes that belong to no response.
function strayBytesCase(reply: String, method: PooledMethod, expected: Expected): List<String> {
  let report = withServer(
    security: PlainWire,
    script: [
      ScriptedConnection(
        replies: [Reply(text: reply + "HTTP/1.1 200 OK\u{D}\nContent-Length: 6\u{D}\n\u{D}\npoison")],
        end: ExpectClose,
      ),
      ScriptedConnection(replies: [Reply(text: okReply)], end: ExpectClose),
    ],
    talk: (port: Int) => match pooledAnswers(port: port, requests: [
      PoolRequest(method: method, body: ""),
      PoolRequest(method: PooledGet, body: ""),
    ]) {
      [first, second] => joined(
        left: checkAnswer(answer: first, expected: expected),
        right: checkAnswer(answer: second, expected: Kept(status: 200, body: "ok")),
      ),
      _ => ["the pool lost an answer"],
    },
  )
  return report.faults
}

// ── Redirect cases ─────────────────────────────────────────────────────────

type RedirectStatus = RedirectStatus(code: Int, class: StatusClass)

let redirectStatuses: List<RedirectStatus> = [
  RedirectStatus(code: 300, class: Redirect300),
  RedirectStatus(code: 301, class: Redirect301),
  RedirectStatus(code: 302, class: Redirect302),
  RedirectStatus(code: 303, class: Redirect303),
  RedirectStatus(code: 307, class: Redirect307),
  RedirectStatus(code: 308, class: Redirect308),
]

type RedirectMethod = RedirectMethod(wire: Method, model: HttpMethod, name: String, body: String)

let redirectMethods: List<RedirectMethod> = [
  RedirectMethod(wire: HttpGet, model: MethodGet, name: "GET", body: ""),
  RedirectMethod(wire: HttpPost, model: MethodPost, name: "POST", body: "payload"),
  RedirectMethod(wire: HttpPut, model: MethodPut, name: "PUT", body: "payload"),
]

function redirectReply(code: Int, location: String): String {
  return wire(
    lines: [
      "HTTP/1.1 " + int.toString(of: code) + " Redirect",
      "Location: " + location,
      "Content-Length: 0",
    ],
    body: "",
  )
}

function redirectCase(
  method: RedirectMethod,
  status: RedirectStatus,
  origin: OriginMatch,
  config: ServerConfig,
): List<String> {
  let location = match origin {
    SameOrigin => "/target",
    // The same server under another host name is another origin.
    CrossOrigin => "https://localhost:{PORT}/target",
  }
  let report = withServer(
    security: TlsWire(config: config),
    script: [
      ScriptedConnection(
        replies: [Reply(text: redirectReply(code: status.code, location: location))],
        end: Drain,
      ),
      ScriptedConnection(replies: [Reply(text: okReply)], end: Drain),
    ],
    talk: (port: Int) => {
      let request = secureRequest(
        method: method.wire,
        port: port,
        body: method.body,
        maximumRedirects: 3,
      )
      produce checkAnswer(
        answer: secureAnswer(request: request),
        expected: Closed(status: 200, body: "ok"),
      )
    },
  )
  let followed = match report.requests {
    [first, second] => joined(
      left: checkRequest(
        request: first,
        line: method.name + " /start HTTP/1.1",
        body: method.body,
        credentials: Forwarded,
        contentHeaders: Forwarded,
      ),
      right: match protocol.decideRedirect(
        method: method.model,
        status: status.class,
        origin: origin,
        budget: HopsRemaining,
      ) {
        FollowRedirect(next, body, credentials) => checkRequest(
          request: second,
          line: (if (next == method.model) { produce method.name } else { produce "GET" })
            + " /target HTTP/1.1",
          body: match body {
            KeepBody => method.body,
            DropBody => "",
          },
          credentials: match credentials {
            KeepCredentials => Forwarded,
            StripCredentials => Withheld,
          },
          contentHeaders: match body {
            KeepBody => Forwarded,
            DropBody => Withheld,
          },
        ),
        DoNotRedirect => ["the model does not follow this redirect"],
        RedirectRejected => ["the model refuses this redirect"],
      },
    ),
    _ => ["the redirect was not followed"],
  }
  return joined(left: report.faults, right: followed)
}

type Forwarding =
  | Forwarded
  | Withheld

function forwarded(request: String, field: String): Forwarding {
  return string.contains(of: request, substring: field) ? Forwarded : Withheld
}

function checkRequest(
  request: String,
  line: String,
  body: String,
  credentials: Forwarding,
  contentHeaders: Forwarding,
): List<String> {
  let sentBody = match string.indexOf(of: request, needle: "\u{D}\n\u{D}\n", from: 0) {
    None => "",
    Some(at) => string.slice(
      of: request,
      from: add(left: at, right: 4),
      to: string.length(of: request),
    ),
  }
  let matches = string.stripPrefix(of: request, prefix: line + "\u{D}\n") != None
    && sentBody == body
    && forwarded(request: request, field: "Authorization: Bearer secret") == credentials
    && forwarded(request: request, field: "Cookie: session=1") == credentials
    && forwarded(request: request, field: "Content-Type: text/plain") == contentHeaders
    && forwarded(request: request, field: "content-language: en") == contentHeaders
    && forwarded(request: request, field: "Digest: sha-256") == contentHeaders
    && string.contains(of: request, substring: "X-Trace: kept")
    && string.contains(of: request, substring: "\nContent-Length: ") == (body != "")
  return if (matches) {
    produce []
  } else {
    produce ["expected " + line + " with body " + inspect(body) + ", credentials "
      + inspect(credentials) + " and content headers " + inspect(contentHeaders) + ", got "
      + inspect(request)]
  }
}

function largeBody(): String {
  return need(value: string.repeat(of: "0123456789", count: 60000))
}

function largeBodyCase(config: ServerConfig): List<String> {
  let report = withServer(
    security: TlsWire(config: config),
    script: [ScriptedConnection(replies: [Reply(text: okReply)], end: Drain)],
    talk: (port: Int) => {
      let request = secureRequest(
        method: HttpPost,
        port: port,
        body: largeBody(),
        maximumRedirects: 0,
      )
      produce checkAnswer(
        answer: secureAnswer(request: request),
        expected: Closed(status: 200, body: "ok"),
      )
    },
  )
  return joined(left: report.faults, right: checkLargeBody(request: list.last(of: report.requests)))
}

function checkLargeBody(request: Option<String>): List<String> {
  let whole = match request {
    None => false,
    Some(text) => string.stripSuffix(of: text, suffix: "\u{D}\n\u{D}\n" + largeBody()) != None,
  }
  return if (whole) { produce [] } else { produce ["the request body did not arrive whole"] }
}

/// A redirect that arrives while the body is still being sent repeats the body
/// from its start.
function largeRedirectCase(config: ServerConfig): List<String> {
  let report = withServer(
    security: TlsWire(config: config),
    script: [
      ScriptedConnection(
        replies: [EarlyReply(text: redirectReply(code: 307, location: "/target"))],
        end: Drain,
      ),
      ScriptedConnection(replies: [Reply(text: okReply)], end: Drain),
    ],
    talk: (port: Int) => {
      let request = secureRequest(
        method: HttpPost,
        port: port,
        body: largeBody(),
        maximumRedirects: 1,
      )
      produce checkAnswer(
        answer: secureAnswer(request: request),
        expected: Closed(status: 200, body: "ok"),
      )
    },
  )
  let repeated = match report.requests {
    [_, second] => checkLargeBody(request: Some(second)),
    _ => ["the redirect was not followed"],
  }
  return joined(left: report.faults, right: repeated)
}

function redirectBudgetCase(config: ServerConfig): List<String> {
  let again = redirectReply(code: 302, location: "/again")
  let report = withServer(
    security: TlsWire(config: config),
    script: [
      ScriptedConnection(replies: [Reply(text: again)], end: Drain),
      ScriptedConnection(replies: [Reply(text: again)], end: Drain),
    ],
    talk: (port: Int) => {
      let request = secureRequest(method: HttpGet, port: port, body: "", maximumRedirects: 1)
      produce checkAnswer(answer: secureAnswer(request: request), expected: Refused)
    },
  )
  return report.faults
}

function streamedCase(config: ServerConfig): List<String> {
  let report = withServer(
    security: TlsWire(config: config),
    script: [ScriptedConnection(
      replies: [Reply(text: wire(lines: ["HTTP/1.1 103 Early Hints"], body: "") + wire(
        lines: ["HTTP/1.1 200 OK", "Transfer-Encoding: chunked"],
        body: chunkedHello(extension: ";a=1", trailers: "X-Sum: 1\u{D}\n"),
      ))],
      end: Drain,
    )],
    talk: (port: Int) => {
      let request = secureRequest(method: HttpGet, port: port, body: "", maximumRedirects: 0)
      produce checkAnswer(
        answer: streamedAnswer(request: request),
        expected: Closed(status: 200, body: "hello"),
      )
    },
  )
  return report.faults
}

// ── CONNECT proxy cases ────────────────────────────────────────────────────

type ProxyCase = ProxyCase(
  name: String,
  heads: List<ModelHead>,
  reply: String,
  expected: ProxyExpected,
)

type ProxyExpected =
  | TunnelOpens
  /// The client's error must contain `reason`, not the status of a later head.
  | HeadRefusedFor(reason: String)

let rejectedByProxy: String = "HTTP/1.1 407 Proxy Authentication Required\u{D}\nContent-Length: 0\u{D}\n\u{D}\n"

let proxyCases: List<ProxyCase> = [
  ProxyCase(
    name: "101",
    heads: [head(status: SwitchingProtocols101, headers: [])],
    reply: wire(lines: ["HTTP/1.1 101 Switching Protocols"], body: "") + rejectedByProxy,
    expected: HeadRefusedFor(reason: "invalid response head (reason 5)"),
  ),
  ProxyCase(
    name: "103 with both framings",
    heads: [head(status: OtherInterim1xx, headers: [fixed, chunked])],
    reply: wire(
      lines: ["HTTP/1.1 103 Early Hints", "Content-Length: 5", "Transfer-Encoding: chunked"],
      body: "",
    ) + rejectedByProxy,
    expected: HeadRefusedFor(reason: "invalid response head (reason 6)"),
  ),
  ProxyCase(
    name: "HTTP/1.0 103 with Transfer-Encoding",
    heads: [ModelHead(version: Http10, status: OtherInterim1xx, headers: [chunked])],
    reply: wire(
      lines: ["HTTP/1.0 103 Early Hints", "Transfer-Encoding: chunked"],
      body: "",
    ) + rejectedByProxy,
    expected: HeadRefusedFor(reason: "unsupported Transfer-Encoding"),
  ),
  ProxyCase(
    name: "103 and 200 with ignored framing",
    // A caller reports the framing fields of a successful CONNECT as others.
    heads: [
      head(status: OtherInterim1xx, headers: []),
      head(status: Success2xx, headers: [SeenOtherHeader, SeenOtherHeader]),
    ],
    reply: wire(lines: ["HTTP/1.1 103 Early Hints"], body: "") + wire(
      lines: ["HTTP/1.1 200 OK", "Content-Length: 5", "Transfer-Encoding: chunked"],
      body: "",
    ),
    expected: TunnelOpens,
  ),
  ProxyCase(
    name: "204",
    heads: [head(status: NoContent204, headers: [])],
    reply: wire(lines: ["HTTP/1.1 204 No Content"], body: ""),
    expected: TunnelOpens,
  ),
]

function proxyCase(case: ProxyCase, config: ServerConfig): List<String> {
  let security = match case.expected {
    TunnelOpens => TunnelWire(reply: case.reply, config: config),
    HeadRefusedFor(_) => PlainWire,
  }
  let script = match case.expected {
    TunnelOpens => ScriptedConnection(replies: [Reply(text: okReply)], end: Drain),
    HeadRefusedFor(_) => ScriptedConnection(replies: [Reply(text: case.reply)], end: ExpectClose),
  }
  let report = withServer(security: security, script: [script], talk: (port: Int) => {
    let base = "127.0.0.1:" + int.toString(of: port)
    let request = need(value: client.requestViaConnectProxy(
      method: HttpGet,
      url: "https://" + base + "/start",
      headers: [],
      body: bytes.empty,
      timeoutMilliseconds: waitMilliseconds,
      maximumResponseBytes: 65536,
      maximumRedirects: 0,
      proxy: need(value: client.connectProxy(url: "http://" + base, headers: [])),
    ))
    let answer = secureAnswer(request: request)
    produce match case.expected {
      TunnelOpens => checkAnswer(answer: answer, expected: Closed(status: 200, body: "ok")),
      HeadRefusedFor(reason) => checkFailure(answer: answer, reason: reason),
    }
  })
  let reached = modelPhase(
    method: MethodConnect,
    heads: case.heads,
    phase: AwaitingHead(reuse: Reusable),
  )
  return joined(
    left: report.faults,
    right: checkPhase(reached: reached, wanted: match case.expected {
      // A tunnel is never an idle connection.
      TunnelOpens => ExchangeDone(reuse: MustClose),
      HeadRefusedFor(_) => ExchangeFailed,
    }),
  )
}

function checkFailure(answer: Answer, reason: String): List<String> {
  let matches = match answer {
    Answered(_, _, _) => false,
    Failed(message) => string.contains(of: message, substring: reason),
  }
  return if (matches) {
    produce []
  } else {
    produce ["expected a failure for " + inspect(reason) + ", got " + inspect(answer)]
  }
}

// ── The run ────────────────────────────────────────────────────────────────

/// Print one case and return how many of them failed.
function outcome(name: String, problems: List<String>): Int {
  return match problems {
    [] => {
      io.print(message: "PASS " + name)
      produce 0
    },
    _ => {
      io.eprint(message: "FAIL " + name + ": " + string.join(items: problems, separator: "; "))
      produce 1
    },
  }
}

function runPooledCases(): Int {
  let responses = list.fold(
    over: responseCases,
    from: 0,
    with: (failed: Int, case: ResponseCase) => add(
      left: failed,
      right: outcome(name: "pooled: " + case.name, problems: pooledResponseCase(case: case)),
    ),
  )
  let answersAgain = [ScriptedConnection(replies: [Reply(text: okReply)], end: ExpectClose)]
  return total(counts: [
    responses,
    outcome(name: "pooled: a lost GET is sent again", problems: lostRequestCase(
      method: PooledGet,
      body: "",
      second: answersAgain,
      expected: Kept(status: 200, body: "ok"),
    )),
    outcome(name: "pooled: a lost POST is not sent again", problems: lostRequestCase(
      method: PooledPost,
      body: "payload",
      second: [],
      expected: Refused,
    )),
    outcome(name: "pooled: a GET is not sent again after part of a head", problems: partialAnswerCase(
      partial: "HTTP/1.1 200 OK\u{D}\nContent-",
    )),
    outcome(name: "pooled: a GET is not sent again after an interim head", problems: partialAnswerCase(
      partial: "HTTP/1.1 100 Continue\u{D}\n\u{D}\n",
    )),
    outcome(name: "pooled: a GET is not sent again after part of a body", problems: partialAnswerCase(
      partial: "HTTP/1.1 200 OK\u{D}\nContent-Length: 5\u{D}\n\u{D}\nhel",
    )),
    outcome(name: "pooled: stray bytes after a fixed length", problems: strayBytesCase(
      reply: okReply,
      method: PooledGet,
      expected: Closed(status: 200, body: "ok"),
    )),
    outcome(name: "pooled: stray bytes after a chunked body", problems: strayBytesCase(
      reply: wire(
        lines: ["HTTP/1.1 200 OK", "Transfer-Encoding: chunked"],
        body: chunkedHello(extension: "", trailers: ""),
      ),
      method: PooledGet,
      expected: Closed(status: 200, body: "hello"),
    )),
    outcome(name: "pooled: stray bytes after a HEAD response", problems: strayBytesCase(
      reply: wire(lines: ["HTTP/1.1 200 OK", "Content-Length: 5"], body: ""),
      method: PooledHead,
      expected: Closed(status: 200, body: ""),
    )),
  ])
}

function runSecureCases(config: ServerConfig): Int {
  let responses = list.fold(
    over: responseCases,
    from: 0,
    // start cannot send HEAD.
    with: (failed: Int, case: ResponseCase) => if (case.method == MethodHead) {
      produce failed
    } else {
      produce add(left: failed, right: outcome(
        name: "secure: " + case.name,
        problems: secureResponseCase(case: case, config: config),
      ))
    },
  )
  let redirects = list.fold(
    over: redirectMethods,
    from: 0,
    with: (failed: Int, method: RedirectMethod) => list.fold(
      over: redirectStatuses,
      from: failed,
      with: (soFar: Int, status: RedirectStatus) => {
        let name = "secure: " + method.name + " " + int.toString(of: status.code)
        produce total(counts: [
          soFar,
          outcome(name: name + " to the same origin", problems: redirectCase(
            method: method,
            status: status,
            origin: SameOrigin,
            config: config,
          )),
          outcome(name: name + " to another origin", problems: redirectCase(
            method: method,
            status: status,
            origin: CrossOrigin,
            config: config,
          )),
        ])
      },
    ),
  )
  let proxied = list.fold(
    over: proxyCases,
    from: 0,
    with: (failed: Int, case: ProxyCase) => add(
      left: failed,
      right: outcome(name: "proxy: " + case.name, problems: proxyCase(case: case, config: config)),
    ),
  )
  return total(counts: [
    responses,
    redirects,
    proxied,
    outcome(name: "secure: large request body", problems: largeBodyCase(config: config)),
    outcome(
      name: "secure: 307 during the request body",
      problems: largeRedirectCase(config: config),
    ),
    outcome(name: "secure: too many redirects", problems: redirectBudgetCase(config: config)),
    outcome(name: "secure: streamed chunked response", problems: streamedCase(config: config)),
  ])
}

let secureArgument: String = "secure"

export function main(): Int {
  let executable = hostPath.display(path: need(value: hostPath.executablePath()))
  let certificatePath = executable + ".certificate.pem"
  let keyPath = executable + ".key.pem"
  return match env.args(unused: 0) {
    Ok([_, "secure"]) => match tls.serverConfig(
      certificateChainPath: certificatePath,
      privateKeyPath: keyPath,
    ) {
      Err(error) => fail(message: "server identity: " + inspect(error)),
      Ok(config) => exitCode(failed: runSecureCases(config: config)),
    },
    _ => {
      let pooled = runPooledCases()
      writeFile(path: certificatePath, contents: loopbackCertificate)
      writeFile(path: keyPath, contents: loopbackKey)
      let secure = runSelf(executable: executable, certificatePath: certificatePath)
      produce exitCode(failed: add(left: pooled, right: secure))
    },
  }
}

function runSelf(executable: String, certificatePath: String): Int {
  let trust = need(value: process.environmentVariable(
    name: "UNO_TLS_CA_BUNDLE",
    value: certificatePath,
  ))
  return match process.runInherited(
    command: need(value: process.command(program: executable, arguments: [secureArgument])),
    environment: InheritEnvironmentWith(overrides: [trust]),
    workingDirectory: InheritWorkingDirectory,
    family: ChildProcess,
  ) {
    Err(error) => fail(message: "secure cases: " + inspect(error)),
    Ok(RunStatusFinished(status)) => if (status == Exited(code: 0)) {
      produce 0
    } else {
      produce 1
    },
    Ok(RunStatusFinishedWithCleanupErrors(_, errors)) => fail(message: "secure cases: " + inspect(errors)),
    Ok(RunStatusWaitFailed(=child, error)) => process.abortAfterCleanupFailure(
      process: child,
      errors: [error],
      operation: "waiting for the secure cases",
    ),
    Ok(RunStatusWaitFailedWithCleanupErrors(=child, error, _)) => process.abortAfterCleanupFailure(
      process: child,
      errors: [error],
      operation: "waiting for the secure cases",
    ),
  }
}

function exitCode(failed: Int): Int {
  return if (failed == 0) { produce 0 } else { produce 1 }
}

function writeFile(path: String, contents: String): void {
  return match fs.writeText(
    path: need(value: hostPath.fromString(value: path)),
    contents: contents,
  ) {
    Ok(_) => void,
    Err(error) => fail(message: "cannot write " + path + ": " + inspect(error)),
  }
}

function text(of: Bytes): String {
  return match bytes.toUtf8(of: of) {
    Some(value) => value,
    None => "",
  }
}

function joined(left: List<String>, right: List<String>): List<String> {
  return list.fold(
    over: right,
    from: left,
    with: (all: List<String>, item: String) => list.append(item: item, onto: all),
  )
}

function total(counts: List<Int>): Int {
  return list.fold(over: counts, from: 0, with: (sum: Int, count: Int) => add(
    left: sum,
    right: count,
  ))
}

function add(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => left,
  }
}

function now(): Int {
  return need(value: clock.monotonicMilliseconds(unused: 0))
}

function need<T, E>(value: Result<T, E>): T {
  return match value {
    Ok(present) => present,
    Err(error) => fail(message: "test setup: " + inspect(error)),
  }
}

/// A self-signed identity for localhost and 127.0.0.1, made for this test and
/// valid until 2120. It protects nothing.
let loopbackCertificate: String =
  "-----BEGIN CERTIFICATE-----\n"
  + "MIIBeDCCAR2gAwIBAgIBATAKBggqhkjOPQQDAjAcMRowGAYDVQQDDBF1bm8tbG9v\n"
  + "cGJhY2stdGVzdDAgFw0yMDAxMDEwMDAwMDBaGA8yMTIwMDEwMTAwMDAwMFowHDEa\n"
  + "MBgGA1UEAwwRdW5vLWxvb3BiYWNrLXRlc3QwWTATBgcqhkjOPQIBBggqhkjOPQMB\n"
  + "BwNCAAQuDGTP9QqjZIPNcFqKOvW/d5Haleld3LQ8fyol5zUVmdaztJTTDf1ilIek\n"
  + "6fduhIiod6RJ0FYf6Nq9ikkK553Ho04wTDAaBgNVHREEEzARgglsb2NhbGhvc3SH\n"
  + "BH8AAAEwDwYDVR0TAQH/BAUwAwEB/zAdBgNVHQ4EFgQU5eIveoxtJB3N4lghrdUa\n"
  + "IhMQRnQwCgYIKoZIzj0EAwIDSQAwRgIhAP85Qh2p1obrEM3dwh0xwq6MZzNYf+Li\n"
  + "83wQWf+/0oB4AiEAstlRH15r3Rf7G4pfaaaDoeoE6ZPy58zn+hNhrD1REkI=\n"
  + "-----END CERTIFICATE-----\n"

let loopbackKey: String =
  "-----BEGIN PRIVATE KEY-----\n"
  + "MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgMBi6d2930s/S26s1\n"
  + "EUOT1oTu8qKqZiWZ+tZ2jvxGvGmhRANCAAQuDGTP9QqjZIPNcFqKOvW/d5Haleld\n"
  + "3LQ8fyol5zUVmdaztJTTDf1ilIek6fduhIiod6RJ0FYf6Nq9ikkK553H\n"
  + "-----END PRIVATE KEY-----\n"
