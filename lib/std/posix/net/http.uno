// posix:net/http — single-owner HTTP/raw-protocol server over posix:net.
//
// There is one linear reactor owner. Per-connection state lives in a recursive
// linear collection keyed by opaque connection identity; callbacks never share
// a socket or database handle. HTTP parsing itself remains portable Uno code.

import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "uno:int"
import "uno:list"
import "uno:string"
import "uno:http" as http
import {
  type Request,
  type Response,
  type Header,
  type HttpError,
  type ConnectionPolicy,
  HttpError,
  type StreamingBody,
  type Method,
  type Version,
  type SseEvent,
  Close,
  Head,
  Http11,
  ContentLengthBody,
  ChunkedBody,
  NeedMore,
  RequestReady,
  StreamingRequestReady,
  Rejected,
} from "uno:http"
import "posix:net" as net
import "posix:env" as env
import {
  type =Reactor,
  type =ListenStep,
  type Listener,
  type Connection,
  type BindAddress,
  type Backlog,
  type Capacity,
  type WaitTimeout,
  type Event,
  type Watch,
  type ReadChannel,
  type WriteChannel,
  ConnectionReady,
  ReadChannelReady,
  WriteChannelReady,
  WriteChannelAdopted,
  WriteChannelAdoptFailed,
  ReadChannelAdopted,
  ReadChannelAdoptFailed,
  RegistrationClosed,
  RegistrationCloseFailed,
  ChannelReadData,
  ChannelReadEnd,
  ChannelReadWouldBlock,
  ChannelReadFailed,
  ChannelWriteProgress,
  ChannelWriteWouldBlock,
  ChannelWriteFailed,
  Watching,
  WatchFailed,
  Readable,
  Writable,
  ReadableAndWritable,
  Paused,
  type Readiness,
  IsReady,
  NotReady,
  type ClosedState,
  HungUp,
  StillOpen,
  WatchActive,
  WatchPaused,
} from "posix:net"
import "posix:io/fd" as stream
import "posix:internal/cleanup" as failures
import "posix:internal/http_transfer_worker" as transferKernel
import {
  type Config,
  Config,
  RawResponse,
  type =TransferTask,
  KernelStarted,
  KernelStartFailed,
  KernelFinished,
  KernelFinishFailed,
  KernelCancelled,
  KernelCancelFailed,
} from "posix:internal/http_transfer_worker"
import { type SystemError } from "posix:system"

export type ServerError =
  | NetworkError(error: SystemError)
  | ProtocolError(error: HttpError)
  | TransferFailure(error: TransferError)
  | InvalidServerState(message: String)
  | ResponseTooLarge(serializedBytes: Int, maximumBytes: Int)

export type ClientEvent =
  | ClientConnected(connection: Connection)
  | HttpRequest(connection: Connection, request: Request)
  /// A request whose body is intentionally not accumulated in memory.
  /// `request.body` is the already-read prefix and the connection is paused;
  /// the application must either hand it to a bounded streaming consumer or
  /// respond and close the connection.
  | HttpStreamingRequest(
    connection: Connection,
    request: Request,
    framing: StreamingBody,
  )
  | HttpRejected(connection: Connection, error: HttpError)
  | HttpTransferCompleted(
    connection: Connection,
    status: Int,
    uploadedBytes: Int,
    downloadedBytes: Int,
  )
  | HttpTransferFailed(connection: Connection, error: TransferError)
  /// Decoded request body bytes after `beginStreamingBody`, in order. The
  /// chunks together are the complete body, including any prefix that
  /// `HttpStreamingRequest` carried in `request.body`.
  | HttpBodyChunk(connection: Connection, chunk: Bytes)
  /// The streamed request body is complete and its framing consumed. The
  /// connection awaits an ordinary or chunked response and then follows the
  /// request's own keep-alive policy.
  | HttpBodyEnd(connection: Connection)
  /// Every byte queued by `beginChunkedResponse`, `sendChunk` or
  /// `sendSseEvent` has been written to the socket; producers that stream
  /// large bodies send their next chunk after this event.
  | HttpResponseDrained(connection: Connection)
  | RawData(connection: Connection, bytes: Bytes)
  | RawWriteCompleted(connection: Connection)
  | ClientClosed(connection: Connection)
  /// A readiness event for a registration owned by another protocol state
  /// machine sharing this reactor (PostgreSQL, TLS, PTY, and so on).
  | ForeignNetworkEvent(event: Event)

export type =Server = Server(
  private reactor: =Reactor,
  private listener: Listener,
  private clients: =Clients,
)

/// Linear HTTP protocol state while the shared reactor is being advanced by
/// another protocol. It cannot be forged or inspected by callers.
export type =ServerState = ServerState(
  private listener: Listener,
  private clients: =Clients,
)

export type =DetachStep = ServerDetached(
  reactor: =Reactor,
  state: =ServerState,
)

type =ClientState =
  | ReadingHttp(buffer: Bytes)
  | AwaitingHttpResponse(buffer: Bytes, policy: ConnectionPolicy, request: AwaitedRequest)
  /// `head` then `body` are queued as one byte sequence, of which `offset`
  /// bytes are sent. Resuming slices only `head`, never `body`.
  | Writing(head: Bytes, body: Bytes, offset: Int, resume: ResumeAfterWrite)
  | ReadingRaw
  | Closing
  | Transferring(transfer: =TransferState)
  /// Reading a request body after `beginStreamingBody`. Non-empty `ready`
  /// bytes are decoded but not yet delivered; the socket is then watched for
  /// writability only, so the next wait delivers them before reading more.
  | ReadingBody(
    reader: BodyReader,
    ready: Bytes,
    line: RequestLine,
    policy: ConnectionPolicy,
  )
  /// The body framing is consumed; `ready` (if any) and then `HttpBodyEnd`
  /// are still to be delivered. `rest` holds pipelined bytes.
  | BodyFinished(
    ready: Bytes,
    rest: Bytes,
    line: RequestLine,
    policy: ConnectionPolicy,
  )
  /// A chunked response is open. `pending` from `offset` is queued for the
  /// socket; `buffer` holds pipelined request bytes for after the response.
  | StreamingResponse(
    pending: Bytes,
    offset: Int,
    buffer: Bytes,
    policy: ConnectionPolicy,
  )

type RequestLine = RequestLine(method: Method, version: Version)

/// What the request a connection is paused on permits beyond one complete
/// response.
type AwaitedRequest =
  | RejectedRequest
  | CompleteRequest(line: RequestLine)
  /// `prefix` is `request.body` from `HttpStreamingRequest`: decoded body
  /// bytes for Content-Length framing, raw chunked framing otherwise.
  | UnreadBodyRequest(
    line: RequestLine,
    prefix: Bytes,
    framing: StreamingBody,
    policyAfterBody: ConnectionPolicy,
  )

type BodyReader =
  | FixedBodyReader(remainingBytes: Int)
  | ChunkedBodyReader(decoder: ChunkDecoder)

type BodyProgress =
  | BodyContinues(reader: BodyReader, decoded: Bytes)
  | BodyComplete(decoded: Bytes, rest: Bytes)
  | BodyInvalid(error: HttpError)

export type TransferMethod =
  | TransferGet
  | TransferPost
  | TransferPut
  | TransferPatch
  | TransferDelete

export type TransferHeader = TransferHeader(private value: Header)

type BodyCoding =
  | ChunkedCoding
  | LengthCoding

/// An HTTPS transfer request owns only the bounded body prefix already read by
/// the server. Ordinary Uno code decodes the remaining framing and pumps both
/// socket directions; the native kernel sees only decoded body/event pipes.
export type TransferRequest = TransferRequest(
  private method: String,
  private url: String,
  private headerBlock: String,
  private initialBody: Bytes,
  private remainingBodyBytes: Int,
  private coding: BodyCoding,
  private continueResponse: Bytes,
  private failureResponse: Bytes,
  private timeoutMilliseconds: Int,
  private maximumRequestBytes: Int,
  private maximumResponseBytes: Int,
)

export type TransferError = TransferError(message: String)

/// Whether any part of the client's response has been sent.
type ResponseProgress =
  | ResponseStarted
  | ResponsePending

type =TransferState = TransferState(
  task: =TransferTask,
  input: TransferInput,
  events: TransferEvents,
  output: TransferOutput,
  failureResponse: Bytes,
  progress: ResponseProgress,
)

type =Clients =
  | NoClients
  | MoreClient(connection: Connection, state: =ClientState, rest: =Clients)

type =TakeClient =
  | ClientMissing(clients: =Clients)
  | ClientTaken(state: =ClientState, clients: =Clients)

function takeClient(clients: =Clients, connection: Connection): =TakeClient {
  return match clients {
    NoClients => ClientMissing(clients: NoClients),
    MoreClient(current, =state, =rest) => if (current == connection) {
      produce ClientTaken(state: state, clients: rest)
    } else {
      produce match takeClient(clients: rest, connection: connection) {
        ClientMissing(=tail) => ClientMissing(clients: MoreClient(
          connection: current, state: state, rest: tail,
        )),
        ClientTaken(=found, =tail) => ClientTaken(
          state: found,
          clients: MoreClient(connection: current, state: state, rest: tail),
        ),
      }
    },
  }
}

function putClient(
  clients: =Clients,
  connection: Connection,
  state: =ClientState,
): =Clients {
  return MoreClient(connection: connection, state: state, rest: clients)
}

type TransferInput =
  | FixedTransferInput(
    channel: WriteChannel,
    pending: Bytes,
    offset: Int,
    remainingSocketBytes: Int,
  )
  | FixedTransferWaiting(channel: WriteChannel, remainingSocketBytes: Int)
  | ChunkedTransferInput(
    channel: WriteChannel,
    decoder: ChunkDecoder,
    pending: Bytes,
    offset: Int,
  )
  | ChunkedTransferWaiting(channel: WriteChannel, decoder: ChunkDecoder)
  | TransferInputClosed

type TransferEvents = TransferEvents(channel: ReadChannel, buffer: Bytes)

type TransferOutput =
  | TransferOutputIdle
  | TransferOutputWriting(
    contents: Bytes,
    offset: Int,
    after: TransferOutputAfter,
  )

type TransferOutputAfter =
  | ContinueTransferOutput
  | FailTransferOutput(error: TransferError)

type ChunkDecoder = ChunkDecoder(
  buffer: Bytes,
  phase: ChunkPhase,
  uploadedBytes: Int,
  wireBytes: Int,
  trailerBytes: Int,
  maximumRequestBytes: Int,
  maximumWireBytes: Int,
)

type ChunkPhase =
  | ChunkSize
  | ChunkData(remaining: Int)
  | ChunkDataCrlf
  | ChunkTrailers

type ChunkAdvance =
  | ChunkPrepared(decoder: ChunkDecoder, bytes: Bytes)
  | ChunkNeedsInput(decoder: ChunkDecoder)
  | ChunkFinished(uploadedBytes: Int, rest: Bytes)
  | ChunkInvalid(error: TransferError)

export type =TransferStep =
  | TransferStarted(server: =Server)
  | TransferStartRejected(server: =Server, error: ServerError)

type ResumeAfterWrite =
  | ResumeHttp(buffer: Bytes, policy: ConnectionPolicy)
  | ResumeRaw(buffer: Bytes)

export type =OpenStep =
  | ServerOpened(server: =Server)
  | ServerOpenFailed(reactor: =Reactor, error: ServerError)

export type =PortStep =
  | ServerPort(server: =Server, port: Int)
  | ServerPortFailed(server: =Server, error: ServerError)

export type =NextStep =
  | EventReady(server: =Server, event: ClientEvent)
  | ServerWaitTimedOut(server: =Server)
  | ServerFailed(server: =Server, error: ServerError)

export type =ActionStep =
  | ActionAccepted(server: =Server)
  | ActionRejected(server: =Server, error: ServerError)

export type ServerClosed = | ServerClosed

/// Temporarily transfer the reactor to another protocol state machine.
export function detach(server: =Server): =DetachStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return ServerDetached(
    reactor: reactor,
    state: ServerState(listener: listener, clients: clients),
  )
}

/// Return the shared reactor to the HTTP state machine.
export function attach(reactor: =Reactor, state: =ServerState): =Server {
  let ServerState(listener: listener, clients: =clients) = state
  return Server(reactor: reactor, listener: listener, clients: clients)
}

export function open(
  reactor: =Reactor,
  address: BindAddress,
  backlog: Backlog,
): =OpenStep {
  return opened(step: net.listen(reactor: reactor, address: address, backlog: backlog))
}

/// `open` over `net.listenSharedPort`: each worker process opens its own
/// Server on the same address, and Linux spreads connections across them.
export function openSharedPort(
  reactor: =Reactor,
  address: BindAddress,
  backlog: Backlog,
): =OpenStep {
  return opened(step: net.listenSharedPort(reactor: reactor, address: address, backlog: backlog))
}

function opened(step: =ListenStep): =OpenStep {
  return match step {
    Listening(=next, listener) => ServerOpened(server: Server(
      reactor: next,
      listener: listener,
      clients: NoClients,
    )),
    ListenFailed(=next, error) => ServerOpenFailed(
      reactor: next,
      error: NetworkError(error: error),
    ),
  }
}

/// Convenience constructor that still validates capacity at the boundary.
export function create(
  capacity: Capacity,
  address: BindAddress,
  backlog: Backlog,
): Result<=Server, ServerError> {
  return created(capacity: capacity, address: address, backlog: backlog, sharing: Exclusive)
}

/// `create` over `openSharedPort`; Linux spreads connections across the
/// cooperating Servers.
export function createSharedPort(
  capacity: Capacity,
  address: BindAddress,
  backlog: Backlog,
): Result<=Server, ServerError> {
  return created(capacity: capacity, address: address, backlog: backlog, sharing: SharedPort)
}

type PortSharing = | Exclusive | SharedPort

function created(
  capacity: Capacity,
  address: BindAddress,
  backlog: Backlog,
  sharing: PortSharing,
): Result<=Server, ServerError> {
  return match net.create(capacity: capacity) {
    Err(error) => Err(NetworkError(error: error)),
    Ok(=reactor) => {
      let =step = match sharing {
        Exclusive => open(reactor: reactor, address: address, backlog: backlog),
        SharedPort => openSharedPort(reactor: reactor, address: address, backlog: backlog),
      }
      produce match step {
        ServerOpened(=server) => Ok(server),
        ServerOpenFailed(=afterOpen, error) => {
          match net.close(reactor: afterOpen) {
            Ok(_) => void,
            // The server never opened, so the open failure is the cause.
            Err(_) => void,
          }
          produce Err(error)
        },
      }
    },
  }
}

export function localPort(server: =Server): =PortStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match net.localPort(reactor: reactor, listener: listener) {
    LocalPort(=next, port) => ServerPort(
      server: Server(reactor: next, listener: listener, clients: clients),
      port: port,
    ),
    LocalPortFailed(=next, error) => ServerPortFailed(
      server: Server(reactor: next, listener: listener, clients: clients),
      error: NetworkError(error: error),
    ),
  }
}

/// Construct an end-to-end origin header. URL identity, framing, Expect, and
/// hop-by-hop fields remain owned by the transfer implementation.
export function transferHeader(
  name: String,
  value: String,
): Result<TransferHeader, TransferError> {
  return match http.header(name: name, value: value) {
    Err(error) => Err(TransferError(message: "invalid HTTPS transfer header: " + inspect(error))),
    Ok(header) => match http.formatOriginRequestHeaders(headers: [header]) {
      Err(error) => Err(TransferError(message: "invalid HTTPS transfer header: " + inspect(error))),
      Ok(_) => Ok(TransferHeader(value: header)),
    },
  }
}

/// Whether the client sent `Expect: 100-continue`, so the relay must answer it
/// before the body arrives.
export type ContinueExpectation =
  | ExpectsContinue
  | NoExpectation

export function transferRequest(
  method: TransferMethod,
  url: String,
  headers: List<TransferHeader>,
  initialBody: Bytes,
  framing: StreamingBody,
  expectation: ContinueExpectation,
  timeoutMilliseconds: Int,
  maximumRequestBytes: Int,
  maximumResponseBytes: Int,
): Result<TransferRequest, TransferError> {
  if (string.length(of: url) < 9 || string.length(of: url) > 8192
    || string.slice(of: url, from: 0, to: 8) != "https://") {
    return Err(TransferError(message: "transfer URL must be an https:// URL of at most 8192 characters"))
  }
  let remainingBodyBytes = match framing {
    ContentLengthBody(remaining) => remaining,
    ChunkedBody => 0,
  }
  if (remainingBodyBytes < 0) {
    return Err(TransferError(message: "remainingBodyBytes cannot be negative"))
  }
  if (timeoutMilliseconds < 1 || timeoutMilliseconds > 300000) {
    return Err(TransferError(message: "transfer timeout must be between 1 and 300000 milliseconds"))
  }
  if (maximumRequestBytes < 1 || maximumRequestBytes > 268435456
    || maximumResponseBytes < 1 || maximumResponseBytes > 268435456) {
    return Err(TransferError(message: "transfer request and response bounds must be between 1 byte and 256 MiB"))
  }
  let totalBody = match framing {
    ChunkedBody => 0,
    ContentLengthBody(_) => try transferArithmetic(
      result: bytes.length(of: initialBody) + remainingBodyBytes,
      message: "transfer request body length overflow",
    ),
  }
  if (match framing | ContentLengthBody(_) => totalBody > maximumRequestBytes | ChunkedBody => false) {
    return Err(TransferError(message: "transfer request body exceeds its configured bound"))
  }
  if (match method {
    TransferGet => match framing {
      ChunkedBody => true,
      ContentLengthBody(_) => totalBody != 0,
    },
    _ => false,
  }) {
    return Err(TransferError(message: "GET transfer requests cannot carry a body"))
  }
  let headerBlock = try formatTransferHeaders(headers: headers)
  return Ok(TransferRequest(
    method: match method {
      TransferGet => "GET",
      TransferPost => "POST",
      TransferPut => "PUT",
      TransferPatch => "PATCH",
      TransferDelete => "DELETE",
    },
    url: url,
    headerBlock: headerBlock,
    initialBody: initialBody,
    remainingBodyBytes: remainingBodyBytes,
    coding: match framing | ChunkedBody => ChunkedCoding | ContentLengthBody(_) => LengthCoding,
    continueResponse: if (expectation == ExpectsContinue) {
      produce bytes.fromUtf8(of: "HTTP/1.1 100 Continue\u{D}\n\u{D}\n")
    } else {
      produce bytes.empty
    },
    failureResponse: transferFailureResponse(unused: 0),
    timeoutMilliseconds: timeoutMilliseconds,
    maximumRequestBytes: maximumRequestBytes,
    maximumResponseBytes: maximumResponseBytes,
  ))
}

/// Connect a paused HTTP request to the generic bounded HTTPS transfer kernel. The
/// socket remains owned by this Uno state machine: Uno decodes request framing,
/// pumps both directions, and decides what is sent to the client.
export function transferHttps(
  server: =Server,
  connection: Connection,
  request: TransferRequest,
): =TransferStep {
  return match env.get(name: "UNO_TLS_CA_BUNDLE") {
    Err(error) => TransferStartRejected(
      server: server,
      error: TransferFailure(error: TransferError(message: error.message)),
    ),
    Ok(None) => transferTrusting(server: server, connection: connection, request: request, caBundle: ""),
    Ok(Some(path)) => transferTrusting(server: server, connection: connection, request: request, caBundle: path),
  }
}

/// `caBundle` is the path of the trusted certificates, or "" for the system's.
function transferTrusting(
  server: =Server,
  connection: Connection,
  request: TransferRequest,
  caBundle: String,
): =TransferStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match takeClient(clients: clients, connection: connection) {
    ClientMissing(=rest) => TransferStartRejected(
      server: Server(reactor: reactor, listener: listener, clients: rest),
      error: InvalidServerState(message: "connection is not awaiting an HTTP transfer"),
    ),
    ClientTaken(=state, =rest) => match state {
      AwaitingHttpResponse(buffer, policy, request: awaited) => startTransfer(
        reactor: reactor,
        listener: listener,
        clients: rest,
        connection: connection,
        request: request,
        caBundle: caBundle,
        resumeBuffer: buffer,
        resumePolicy: policy,
        resumeRequest: awaited,
      ),
      =other => TransferStartRejected(
        server: Server(
          reactor: reactor,
          listener: listener,
          clients: putClient(clients: rest, connection: connection, state: other),
        ),
        error: InvalidServerState(message: "connection is not awaiting an HTTP transfer"),
      ),
    },
  }
}

function startTransfer(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  request: TransferRequest,
  caBundle: String,
  resumeBuffer: Bytes,
  resumePolicy: ConnectionPolicy,
  resumeRequest: AwaitedRequest,
): =TransferStep {
  let TransferRequest(
    method, url, headerBlock, initialBody, remainingBodyBytes, coding,
    continueResponse, failureResponse, timeoutMilliseconds,
    maximumRequestBytes, maximumResponseBytes,
  ) = request
  let contentLength = if (coding == ChunkedCoding) {
    produce -1
  } else {
    produce match bytes.length(of: initialBody) + remainingBodyBytes {
      Ok(value) => value,
      Err(_) => -1,
    }
  }
  return match transferKernel.start(config: Config(
    method: method,
    url: url,
    headerBlock: headerBlock,
    contentLength: contentLength,
    timeoutMilliseconds: timeoutMilliseconds,
    maximumRequestBytes: maximumRequestBytes,
    maximumResponseBytes: maximumResponseBytes,
    maximumResponseHeaderBytes: 65536,
    maximumRedirects: 0,
    decoding: RawResponse,
    proxyUrl: "",
    proxyHeaderBlock: "",
    userAgent: "Uno/1 native-http-transfer-kernel",
    caBundle: caBundle,
  )) {
    KernelStartFailed(message) => TransferStartRejected(
      server: Server(
        reactor: reactor,
        listener: listener,
        clients: putClient(
          clients: clients,
          connection: connection,
          state: AwaitingHttpResponse(
            buffer: resumeBuffer,
            policy: resumePolicy,
            request: resumeRequest,
          ),
        ),
      ),
      error: TransferFailure(error: TransferError(message: message)),
    ),
    KernelStarted(=task, =body, =events) => match net.adoptWrite(
      reactor: reactor,
      stream: body,
    ) {
      WriteChannelAdoptFailed(=afterAdopt, =returnedBody, error) => {
        let bodyClosed = failures.withCloseStep(error: error, step: stream.close(stream: returnedBody))
        let eventsClosed = failures.withCloseStep(error: bodyClosed, step: stream.close(stream: events))
        let failure = cancelAfterFailure(task: task, error: eventsClosed)
        produce TransferStartRejected(
          server: Server(
            reactor: afterAdopt,
            listener: listener,
            clients: putClient(
              clients: clients,
              connection: connection,
              state: AwaitingHttpResponse(
                buffer: resumeBuffer,
                policy: resumePolicy,
                request: resumeRequest,
              ),
            ),
          ),
          error: NetworkError(error: failure),
        )
      },
      WriteChannelAdopted(=afterBody, bodyChannel) => match net.adoptRead(
        reactor: afterBody,
        stream: events,
      ) {
        ReadChannelAdoptFailed(=afterAdopt, =returnedEvents, error) => {
          let eventsClosed = failures.withCloseStep(error: error, step: stream.close(stream: returnedEvents))
          let failure = cancelAfterFailure(task: task, error: eventsClosed)
          produce match net.closeWriteChannel(
            reactor: afterAdopt,
            channel: bodyChannel,
          ) {
            RegistrationClosed(=afterClose) | RegistrationCloseFailed(=afterClose, _) =>
              TransferStartRejected(
                server: Server(
                  reactor: afterClose,
                  listener: listener,
                  clients: putClient(
                    clients: clients,
                    connection: connection,
                    state: AwaitingHttpResponse(
                      buffer: resumeBuffer,
                      policy: resumePolicy,
                      request: resumeRequest,
                    ),
                  ),
                ),
                error: NetworkError(error: failure),
              ),
          }
        },
        ReadChannelAdopted(=afterEvents, eventChannel) => {
          let input = if (coding == ChunkedCoding) {
            produce ChunkedTransferInput(
              channel: bodyChannel,
              decoder: startChunkDecoder(initial: initialBody, maximumPayloadBytes: maximumRequestBytes),
              pending: bytes.empty,
              offset: 0,
            )
          } else {
            produce FixedTransferInput(
              channel: bodyChannel,
              pending: initialBody,
              offset: 0,
              remainingSocketBytes: remainingBodyBytes,
            )
          }
          let output = if (bytes.length(of: continueResponse) == 0) {
            produce TransferOutputIdle
          } else {
            produce TransferOutputWriting(
              contents: continueResponse,
              offset: 0,
              after: ContinueTransferOutput,
            )
          }
          let =transfer = TransferState(
            task: task,
            input: input,
            events: TransferEvents(channel: eventChannel, buffer: bytes.empty),
            output: output,
            failureResponse: failureResponse,
            progress: ResponsePending,
          )
          produce match net.watchWriteChannel(
            reactor: afterEvents, channel: bodyChannel, watch: WatchActive,
          ) {
            WatchFailed(=afterBodyWatch, error) => rejectStartedTransfer(
              reactor: afterBodyWatch,
              listener: listener,
              clients: clients,
              connection: connection,
              transfer: transfer,
              error: NetworkError(error: error),
            ),
            Watching(=afterBodyWatch) => match net.watch(
              reactor: afterBodyWatch,
              connection: connection,
              interest: if (bytes.length(of: continueResponse) == 0) {
                produce Paused
              } else {
                produce Writable
              },
            ) {
              WatchFailed(=afterWatch, error) => rejectStartedTransfer(
                reactor: afterWatch,
                listener: listener,
                clients: clients,
                connection: connection,
                transfer: transfer,
                error: NetworkError(error: error),
              ),
              Watching(=afterWatch) => TransferStarted(server: Server(
                reactor: afterWatch,
                listener: listener,
                clients: putClient(
                  clients: clients,
                  connection: connection,
                  state: Transferring(transfer: transfer),
                ),
              )),
            },
          }
        },
      },
    },
  }
}

function rejectStartedTransfer(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  error: ServerError,
): =TransferStep {
  let =after = discardTransfer(reactor: reactor, transfer: transfer)
  let ClosedTracking(=closed, =remaining) = closeTracking(
    reactor: after, clients: clients, connection: connection,
  )
  return TransferStartRejected(
    server: Server(reactor: closed, listener: listener, clients: remaining),
    error: error,
  )
}

function unwrapTransferHeaders(
  headers: List<TransferHeader>,
  acc: List<Header>,
): List<Header> {
  return match headers {
    [] => acc,
    [TransferHeader(value), ...rest] => unwrapTransferHeaders(
      headers: rest,
      acc: list.append(item: value, onto: acc),
    ),
  }
}

function formatTransferHeaders(headers: List<TransferHeader>): Result<String, TransferError> {
  return match http.formatOriginRequestHeaders(
    headers: unwrapTransferHeaders(headers: headers, acc: []),
  ) {
    Err(error) => Err(TransferError(message: inspect(error))),
    Ok(value) => Ok(value),
  }
}

function transferArithmetic(
  result: Result<Int, ArithError>,
  message: String,
): Result<Int, TransferError> {
  return match result {
    Err(_) => Err(TransferError(message: message)),
    Ok(value) => Ok(value),
  }
}

function transferFailureResponse(unused: Int): Bytes {
  let body = if (unused == 0) { produce "upstream transfer failed\n" } else { produce "" }
  return bytes.fromUtf8(
    of: "HTTP/1.1 502 Bad Gateway\u{D}\n" +
      "Content-Type: text/plain; charset=utf-8\u{D}\n" +
      "Cache-Control: no-cache\u{D}\n" +
      "Connection: close\u{D}\n" +
      "Content-Length: 25\u{D}\n\u{D}\n" + body,
  )
}

export function next(server: =Server, timeout: WaitTimeout): =NextStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match net.wait(reactor: reactor, timeout: timeout) {
    WaitTimedOut(=nextReactor) => ServerWaitTimedOut(server: Server(
      reactor: nextReactor,
      listener: listener,
      clients: clients,
    )),
    ReactorWaitFailed(=nextReactor, error) => ServerFailed(
      server: Server(reactor: nextReactor, listener: listener, clients: clients),
      error: NetworkError(error: error),
    ),
    Ready(=nextReactor, event) => handleNetworkEvent(
      server: Server(reactor: nextReactor, listener: listener, clients: clients),
      event: event,
      timeout: timeout,
    ),
  }
}

/// Queue an HTTP response. Only the connection which produced an outstanding
/// request can transition to writing, preventing double responses.
export function respond(
  server: =Server,
  connection: Connection,
  response: Response,
  date: String,
): =ActionStep {
  return respondFramed(
    server: server, connection: connection, response: response, date: date,
    shape: FullResponse, bound: Unbounded,
  )
}

/// Queue the headers for a HEAD response. `response` still describes the GET
/// representation, so Content-Length remains truthful while no body is sent.
export function respondHead(
  server: =Server,
  connection: Connection,
  response: Response,
  date: String,
): =ActionStep {
  return respondFramed(
    server: server, connection: connection, response: response, date: date,
    shape: HeadersOnly, bound: Unbounded,
  )
}

/// `respond`, formatting once and rejecting with ResponseTooLarge (the
/// connection keeps awaiting its response) when the serialized response for
/// this connection exceeds `maximumBytes`.
export function respondWithin(
  server: =Server,
  connection: Connection,
  response: Response,
  date: String,
  maximumBytes: Int,
): =ActionStep {
  return respondFramed(
    server: server, connection: connection, response: response, date: date,
    shape: FullResponse, bound: AtMost(bytes: maximumBytes),
  )
}

/// `respondHead` with the same bound as `respondWithin`: the bound covers the
/// complete GET representation, so HEAD cannot reveal what GET would refuse.
export function respondHeadWithin(
  server: =Server,
  connection: Connection,
  response: Response,
  date: String,
  maximumBytes: Int,
): =ActionStep {
  return respondFramed(
    server: server, connection: connection, response: response, date: date,
    shape: HeadersOnly, bound: AtMost(bytes: maximumBytes),
  )
}

type ResponseShape = | FullResponse | HeadersOnly
type ResponseBound = | Unbounded | AtMost(bytes: Int)

function respondFramed(
  server: =Server,
  connection: Connection,
  response: Response,
  date: String,
  shape: ResponseShape,
  bound: ResponseBound,
): =ActionStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match takeClient(clients: clients, connection: connection) {
    ClientMissing(=rest) => ActionRejected(
      server: Server(reactor: reactor, listener: listener, clients: rest),
      error: InvalidServerState(message: "connection is not awaiting an HTTP response"),
    ),
    ClientTaken(=state, =rest) => match state {
      AwaitingHttpResponse(buffer, policy, request) => match frameResponse(
        response: response, policy: policy, date: date, shape: shape, bound: bound,
      ) {
        Err(error) => ActionRejected(
          server: Server(
            reactor: reactor,
            listener: listener,
            clients: putClient(
              clients: rest, connection: connection,
              state: AwaitingHttpResponse(buffer: buffer, policy: policy, request: request),
            ),
          ),
          error: error,
        ),
        Ok(FramedResponse(head, body)) => queueWrite(
          reactor: reactor,
          listener: listener,
          clients: rest,
          connection: connection,
          head: head,
          body: body,
          resume: ResumeHttp(buffer: buffer, policy: policy),
          restore: AwaitingHttpResponse(buffer: buffer, policy: policy, request: request),
        ),
      },
      =other => ActionRejected(
        server: Server(
          reactor: reactor,
          listener: listener,
          clients: putClient(clients: rest, connection: connection, state: other),
        ),
        error: InvalidServerState(message: "connection is not awaiting an HTTP response"),
      ),
    },
  }
}

type FramedResponse = FramedResponse(head: Bytes, body: Bytes)

function frameResponse(
  response: Response,
  policy: ConnectionPolicy,
  date: String,
  shape: ResponseShape,
  bound: ResponseBound,
): Result<FramedResponse, ServerError> {
  return match http.formatHeadResponse(response: response, connection: policy, date: date) {
    Err(error) => Err(ProtocolError(error: error)),
    Ok(head) => match bytes.length(of: head) + http.bodyLength(of: response) {
      Err(_) => Err(InvalidServerState(message: "serialized response size overflows Int")),
      Ok(serialized) => {
        let framed = FramedResponse(
          head: head,
          body: match shape {
            FullResponse => http.body(of: response),
            HeadersOnly => bytes.empty,
          },
        )
        produce match bound {
          Unbounded => Ok(framed),
          AtMost(maximumBytes) => if (serialized > maximumBytes) {
            produce Err(ResponseTooLarge(
              serializedBytes: serialized,
              maximumBytes: maximumBytes,
            ))
          } else {
            produce Ok(framed)
          },
        }
      },
    },
  }
}

/// Atomically queues the 101 response and changes the post-write state to raw
/// bytes. HTTP and WebSocket parsing therefore cannot both own a connection.
export function switchProtocol(
  server: =Server,
  connection: Connection,
  headers: List<Header>,
  date: String,
): =ActionStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match takeClient(clients: clients, connection: connection) {
    ClientMissing(=rest) => ActionRejected(
      server: Server(reactor: reactor, listener: listener, clients: rest),
      error: InvalidServerState(message: "connection is not awaiting an HTTP upgrade response"),
    ),
    ClientTaken(=state, =rest) => match state {
      AwaitingHttpResponse(buffer, policy, request) => match http.formatSwitchingProtocols(
      headers: headers,
      date: date,
    ) {
      Err(error) => ActionRejected(
        server: Server(
          reactor: reactor,
          listener: listener,
          clients: putClient(
            clients: rest, connection: connection,
            state: AwaitingHttpResponse(buffer: buffer, policy: policy, request: request),
          ),
        ),
        error: ProtocolError(error: error),
      ),
      Ok(wire) => queueWrite(
        reactor: reactor,
        listener: listener,
        clients: rest,
        connection: connection,
        head: wire,
        body: bytes.empty,
        resume: ResumeRaw(buffer: buffer),
        restore: AwaitingHttpResponse(buffer: buffer, policy: policy, request: request),
      ),
      },
      =other => ActionRejected(
        server: Server(
          reactor: reactor,
          listener: listener,
          clients: putClient(clients: rest, connection: connection, state: other),
        ),
        error: InvalidServerState(message: "connection is not awaiting an HTTP upgrade response"),
      ),
    },
  }
}

/// Open a chunked (RFC 9112 §7.1) response for the request this connection
/// is paused on, which must be HTTP/1.1 and not HEAD. Send the body with
/// `sendChunk` or `sendSseEvent` and end it with `finishChunkedResponse`;
/// `HttpResponseDrained` reports when everything queued has been written.
export function beginChunkedResponse(
  server: =Server,
  connection: Connection,
  status: Int,
  reason: String,
  headers: List<Header>,
  date: String,
): =ActionStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match takeClient(clients: clients, connection: connection) {
    ClientMissing(=rest) => ActionRejected(
      server: Server(reactor: reactor, listener: listener, clients: rest),
      error: InvalidServerState(message: "connection is not awaiting an HTTP response"),
    ),
    ClientTaken(=state, =rest) => match state {
      AwaitingHttpResponse(buffer, policy, request) => {
        let head = match chunkedRequestLine(request: request) {
          None => Err(InvalidServerState(
            message: "chunked responses require an HTTP/1.1 request other than HEAD",
          )),
          Some(_) => match http.formatChunkedResponseHead(
            status: status, reason: reason, headers: headers, connection: policy, date: date,
          ) {
            Err(error) => Err(ProtocolError(error: error)),
            Ok(wire) => Ok(wire),
          },
        }
        produce match head {
          Err(error) => ActionRejected(
            server: Server(
              reactor: reactor,
              listener: listener,
              clients: putClient(
                clients: rest, connection: connection,
                state: AwaitingHttpResponse(buffer: buffer, policy: policy, request: request),
              ),
            ),
            error: error,
          ),
          Ok(wire) => queueStreamingResponse(
            reactor: reactor, listener: listener, clients: rest, connection: connection,
            pending: wire, buffer: buffer, policy: policy,
            restore: AwaitingHttpResponse(buffer: buffer, policy: policy, request: request),
          ),
        }
      },
      =other => ActionRejected(
        server: Server(
          reactor: reactor,
          listener: listener,
          clients: putClient(clients: rest, connection: connection, state: other),
        ),
        error: InvalidServerState(message: "connection is not awaiting an HTTP response"),
      ),
    },
  }
}

/// Unsent bytes a chunked response may queue on one connection. A client that
/// reads slowly makes further chunks fail with `ResponseTooLarge` (the
/// response stays open) until `HttpResponseDrained`.
let maximumQueuedResponseBytes: Int = 4194304

/// Queue one chunk of an open chunked response. An empty chunk is accepted
/// and sends nothing, so it can never terminate the body early. The unsent
/// queue is bounded by 4 MiB per connection.
export function sendChunk(
  server: =Server,
  connection: Connection,
  chunk: Bytes,
): =ActionStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match takeClient(clients: clients, connection: connection) {
    ClientMissing(=rest) => ActionRejected(
      server: Server(reactor: reactor, listener: listener, clients: rest),
      error: InvalidServerState(message: "connection is not streaming a chunked response"),
    ),
    ClientTaken(=state, =rest) => match state {
      StreamingResponse(pending, offset, buffer, policy) => {
        let unsent = bytes.slice(of: pending, from: offset, to: bytes.length(of: pending))
        let encoded = http.encodeChunk(data: chunk)
        let queued = match bytes.length(of: unsent) + bytes.length(of: encoded) {
          Ok(total) => total,
          Err(_) => -1,
        }
        if (bytes.length(of: chunk) == 0) {
          produce ActionAccepted(server: Server(
            reactor: reactor,
            listener: listener,
            clients: putClient(
              clients: rest, connection: connection,
              state: StreamingResponse(pending: pending, offset: offset, buffer: buffer, policy: policy),
            ),
          ))
        } else if (queued < 0 || queued > maximumQueuedResponseBytes) {
          produce ActionRejected(
            server: Server(
              reactor: reactor,
              listener: listener,
              clients: putClient(
                clients: rest, connection: connection,
                state: StreamingResponse(pending: pending, offset: offset, buffer: buffer, policy: policy),
              ),
            ),
            error: ResponseTooLarge(serializedBytes: queued, maximumBytes: maximumQueuedResponseBytes),
          )
        } else {
          produce queueStreamingResponse(
            reactor: reactor, listener: listener, clients: rest, connection: connection,
            pending: bytes.concat(left: unsent, right: encoded),
            buffer: buffer,
            policy: policy,
            restore: StreamingResponse(pending: pending, offset: offset, buffer: buffer, policy: policy),
          )
        }
      },
      =other => ActionRejected(
        server: Server(
          reactor: reactor,
          listener: listener,
          clients: putClient(clients: rest, connection: connection, state: other),
        ),
        error: InvalidServerState(message: "connection is not streaming a chunked response"),
      ),
    },
  }
}

/// Queue the terminating chunk. Once it is written the connection reads its
/// next request or closes, as the request's connection policy requires.
export function finishChunkedResponse(server: =Server, connection: Connection): =ActionStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match takeClient(clients: clients, connection: connection) {
    ClientMissing(=rest) => ActionRejected(
      server: Server(reactor: reactor, listener: listener, clients: rest),
      error: InvalidServerState(message: "connection is not streaming a chunked response"),
    ),
    ClientTaken(=state, =rest) => match state {
      StreamingResponse(pending, offset, buffer, policy) => queueWrite(
        reactor: reactor,
        listener: listener,
        clients: rest,
        connection: connection,
        head: bytes.empty,
        body: bytes.concat(
          left: bytes.slice(of: pending, from: offset, to: bytes.length(of: pending)),
          right: http.finalChunk(),
        ),
        resume: ResumeHttp(buffer: buffer, policy: policy),
        restore: StreamingResponse(pending: pending, offset: offset, buffer: buffer, policy: policy),
      ),
      =other => ActionRejected(
        server: Server(
          reactor: reactor,
          listener: listener,
          clients: putClient(clients: rest, connection: connection, state: other),
        ),
        error: InvalidServerState(message: "connection is not streaming a chunked response"),
      ),
    },
  }
}

/// Open a `200 OK` server-sent event stream: `beginChunkedResponse` with
/// `Content-Type: text/event-stream` and `Cache-Control: no-cache`, which
/// `headers` must therefore not contain.
export function beginSseResponse(
  server: =Server,
  connection: Connection,
  headers: List<Header>,
  date: String,
): =ActionStep {
  return match sseHeaders(headers: headers) {
    Err(error) => ActionRejected(server: server, error: ProtocolError(error: error)),
    Ok(all) => beginChunkedResponse(
      server: server, connection: connection, status: 200, reason: "OK",
      headers: all, date: date,
    ),
  }
}

/// Queue one event on a response opened by `beginSseResponse`.
export function sendSseEvent(
  server: =Server,
  connection: Connection,
  event: SseEvent,
): =ActionStep {
  return match http.formatSseEvent(event: event) {
    Err(error) => ActionRejected(server: server, error: ProtocolError(error: error)),
    Ok(wire) => sendChunk(server: server, connection: connection, chunk: wire),
  }
}

/// Read the body of the `HttpStreamingRequest` this connection is paused on.
/// The decoded body (its `request.body` prefix included) arrives as
/// `HttpBodyChunk` events and then `HttpBodyEnd`, after which the connection
/// awaits a response and keeps the request's own connection policy. A
/// Content-Length body larger than `maximumBodyBytes`, or chunked framing
/// already received with the head that is invalid or exceeds it, is rejected
/// here and the connection keeps awaiting a response. Chunked framing read
/// later that is invalid or grows past the bound produces `HttpRejected`, and
/// the connection then awaits a response before closing.
/// `Expect: 100-continue` is not answered; such clients send the body after
/// their own timeout.
export function beginStreamingBody(
  server: =Server,
  connection: Connection,
  maximumBodyBytes: Int,
): =ActionStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match takeClient(clients: clients, connection: connection) {
    ClientMissing(=rest) => ActionRejected(
      server: Server(reactor: reactor, listener: listener, clients: rest),
      error: InvalidServerState(message: "connection has no unread streaming request body"),
    ),
    ClientTaken(=state, =rest) => match state {
      AwaitingHttpResponse(buffer, policy, request) => match request {
        UnreadBodyRequest(line, prefix, framing, policyAfterBody) => match startBody(
          prefix: prefix, framing: framing, buffer: buffer, maximumBodyBytes: maximumBodyBytes,
        ) {
          Err(error) => ActionRejected(
            server: Server(
              reactor: reactor,
              listener: listener,
              clients: putClient(
                clients: rest, connection: connection,
                state: AwaitingHttpResponse(buffer: buffer, policy: policy, request: request),
              ),
            ),
            error: error,
          ),
          Ok(BodyContinues(reader, decoded)) => watchClient(
            reactor: reactor, listener: listener, clients: rest, connection: connection,
            interest: if (bytes.length(of: decoded) == 0) { produce Readable } else { produce Writable },
            state: ReadingBody(reader: reader, ready: decoded, line: line, policy: policyAfterBody),
            restore: AwaitingHttpResponse(buffer: buffer, policy: policy, request: request),
          ),
          Ok(BodyComplete(decoded, remaining)) => watchClient(
            reactor: reactor, listener: listener, clients: rest, connection: connection,
            interest: Writable,
            state: BodyFinished(ready: decoded, rest: remaining, line: line, policy: policyAfterBody),
            restore: AwaitingHttpResponse(buffer: buffer, policy: policy, request: request),
          ),
          Ok(BodyInvalid(error)) => ActionRejected(
            server: Server(
              reactor: reactor,
              listener: listener,
              clients: putClient(
                clients: rest, connection: connection,
                state: AwaitingHttpResponse(buffer: buffer, policy: policy, request: request),
              ),
            ),
            error: ProtocolError(error: error),
          ),
        },
        _ => ActionRejected(
          server: Server(
            reactor: reactor,
            listener: listener,
            clients: putClient(
              clients: rest, connection: connection,
              state: AwaitingHttpResponse(buffer: buffer, policy: policy, request: request),
            ),
          ),
          error: InvalidServerState(message: "connection has no unread streaming request body"),
        ),
      },
      =other => ActionRejected(
        server: Server(
          reactor: reactor,
          listener: listener,
          clients: putClient(clients: rest, connection: connection, state: other),
        ),
        error: InvalidServerState(message: "connection has no unread streaming request body"),
      ),
    },
  }
}

function chunkedRequestLine(request: AwaitedRequest): Option<RequestLine> {
  let answered = match request {
    RejectedRequest => None,
    CompleteRequest(line) => Some(line),
    UnreadBodyRequest(line, _, _, _) => Some(line),
  }
  return match answered {
    Some(RequestLine(method: Head, version: _)) => None,
    Some(RequestLine(method: method, version: Http11)) => Some(RequestLine(method: method, version: Http11)),
    _ => None,
  }
}

function sseHeaders(headers: List<Header>): Result<List<Header>, HttpError> {
  let owned = match http.getHeader(headers: headers, name: "content-type") {
    Some(_) => true,
    None => match http.getHeader(headers: headers, name: "cache-control") | Some(_) => true | None => false,
  }
  if (owned) {
    return Err(HttpError(message: "server-sent event responses own Content-Type and Cache-Control"))
  }
  let contentType = try http.header(name: "content-type", value: "text/event-stream")
  let cacheControl = try http.header(name: "cache-control", value: "no-cache")
  return Ok(list.prepend(item: contentType, onto: list.prepend(item: cacheControl, onto: headers)))
}

/// Begin decoding an unread body. Chunked framing keeps everything after
/// the request head in `prefix`, so it is decoded here before any read.
function startBody(
  prefix: Bytes,
  framing: StreamingBody,
  buffer: Bytes,
  maximumBodyBytes: Int,
): Result<BodyProgress, ServerError> {
  if (maximumBodyBytes < 0) {
    return Err(InvalidServerState(message: "maximumBodyBytes must not be negative"))
  }
  return match framing {
    ChunkedBody => Ok(decodeChunks(
      decoder: startChunkDecoder(
        initial: bytes.concat(left: prefix, right: buffer),
        maximumPayloadBytes: maximumBodyBytes,
      ),
      reversed: [],
    )),
    ContentLengthBody(remaining) => match bytes.length(of: prefix) + remaining {
      Err(_) => Err(InvalidServerState(message: "declared request body length overflows Int")),
      Ok(declared) => if (declared > maximumBodyBytes) {
        produce Err(ProtocolError(error: HttpError(
          message: "request body of " + int.toString(of: declared)
            + " bytes exceeds maximumBodyBytes " + int.toString(of: maximumBodyBytes),
        )))
      } else if (remaining == 0) {
        produce Ok(BodyComplete(decoded: prefix, rest: buffer))
      } else {
        produce Ok(BodyContinues(reader: FixedBodyReader(remainingBytes: remaining), decoded: prefix))
      },
    },
  }
}

function decodeBody(reader: BodyReader, input: Bytes): BodyProgress {
  return match reader {
    FixedBodyReader(remaining) => {
      let length = bytes.length(of: input)
      if (length >= remaining) {
        produce BodyComplete(
          decoded: bytes.slice(of: input, from: 0, to: remaining),
          rest: bytes.slice(of: input, from: remaining, to: length),
        )
      } else {
        produce match remaining - length {
          Err(_) => BodyInvalid(error: HttpError(message: "request body length underflow")),
          Ok(left) => BodyContinues(reader: FixedBodyReader(remainingBytes: left), decoded: input),
        }
      }
    },
    ChunkedBodyReader(decoder) => decodeChunks(
      decoder: appendChunkInput(decoder: decoder, chunk: input),
      reversed: [],
    ),
  }
}

function decodeChunks(decoder: ChunkDecoder, reversed: List<Bytes>): BodyProgress {
  return match advanceChunk(decoder: decoder) {
    ChunkPrepared(nextDecoder, data) => decodeChunks(
      decoder: nextDecoder,
      reversed: list.prepend(item: data, onto: reversed),
    ),
    ChunkNeedsInput(nextDecoder) => BodyContinues(
      reader: ChunkedBodyReader(decoder: nextDecoder),
      decoded: bytes.concatAll(chunks: list.reverse(of: reversed)),
    ),
    ChunkFinished(_, rest) => BodyComplete(
      decoded: bytes.concatAll(chunks: list.reverse(of: reversed)),
      rest: rest,
    ),
    ChunkInvalid(error) => BodyInvalid(error: HttpError(message: error.message)),
  }
}

/// Install `state` under `interest`, or keep `restore` when the reactor
/// refuses the new interest.
function watchClient(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  interest: Watch,
  state: =ClientState,
  restore: =ClientState,
): =ActionStep {
  return match net.watch(reactor: reactor, connection: connection, interest: interest) {
    WatchFailed(=next, error) => {
      dropClientState(state: state)
      produce ActionRejected(
        server: Server(
          reactor: next,
          listener: listener,
          clients: putClient(clients: clients, connection: connection, state: restore),
        ),
        error: NetworkError(error: error),
      )
    },
    Watching(=next) => {
      dropClientState(state: restore)
      produce ActionAccepted(server: Server(
        reactor: next,
        listener: listener,
        clients: putClient(clients: clients, connection: connection, state: state),
      ))
    },
  }
}

function queueStreamingResponse(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  pending: Bytes,
  buffer: Bytes,
  policy: ConnectionPolicy,
  restore: =ClientState,
): =ActionStep {
  return watchClient(
    reactor: reactor, listener: listener, clients: clients, connection: connection,
    interest: Writable,
    state: StreamingResponse(pending: pending, offset: 0, buffer: buffer, policy: policy),
    restore: restore,
  )
}

export function writeRaw(
  server: =Server,
  connection: Connection,
  contents: Bytes,
): =ActionStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match takeClient(clients: clients, connection: connection) {
    ClientMissing(=rest) => ActionRejected(
      server: Server(reactor: reactor, listener: listener, clients: rest),
      error: InvalidServerState(message: "connection is not in raw protocol mode"),
    ),
    ClientTaken(=state, =rest) => match state {
      ReadingRaw => queueWrite(
        reactor: reactor,
        listener: listener,
        clients: rest,
        connection: connection,
        head: bytes.empty,
        body: contents,
        resume: ResumeRaw(buffer: bytes.empty),
        restore: ReadingRaw,
      ),
      =other => ActionRejected(
        server: Server(
          reactor: reactor,
          listener: listener,
          clients: putClient(clients: rest, connection: connection, state: other),
        ),
        error: InvalidServerState(message: "connection is not in raw protocol mode"),
      ),
    },
  }
}

export function closeClient(server: =Server, connection: Connection): =ActionStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match takeClient(clients: clients, connection: connection) {
    ClientMissing(=rest) => ActionRejected(
      server: Server(reactor: reactor, listener: listener, clients: rest),
      error: InvalidServerState(message: "connection is not registered"),
    ),
    ClientTaken(=state, =rest) => match state {
    Transferring(=transfer) => {
      let =afterTransfer = discardTransfer(reactor: reactor, transfer: transfer)
      produce match net.closeConnection(reactor: afterTransfer, connection: connection) {
        RegistrationClosed(=next) => ActionAccepted(server: Server(
          reactor: next,
          listener: listener,
          clients: rest,
        )),
        RegistrationCloseFailed(=next, error) => ActionRejected(
          server: Server(
            reactor: next,
            listener: listener,
            clients: putClient(
              clients: rest, connection: connection, state: Closing,
            ),
          ),
          error: NetworkError(error: error),
        ),
      }
    },
    =other => match net.closeConnection(reactor: reactor, connection: connection) {
        RegistrationClosed(=next) => {
          dropClientState(state: other)
          produce ActionAccepted(server: Server(
            reactor: next, listener: listener, clients: rest,
          ))
        },
        RegistrationCloseFailed(=next, error) => ActionRejected(
          server: Server(
            reactor: next,
            listener: listener,
            clients: putClient(clients: rest, connection: connection, state: other),
          ),
          error: NetworkError(error: error),
        ),
      },
    },
  }
}

export function close(server: =Server): Result<ServerClosed, ServerError> {
  let Server(reactor: =reactor, listener: _, clients: =clients) = server
  let =afterTransfers = discardTransfers(reactor: reactor, clients: clients)
  return match net.close(reactor: afterTransfers) {
    Ok(_) => Ok(ServerClosed),
    Err(error) => Err(NetworkError(error: error)),
  }
}

function discardTransfers(
  reactor: =Reactor,
  clients: =Clients,
): =Reactor {
  return match clients {
    NoClients => reactor,
    MoreClient(_, =state, =rest) => match state {
      Transferring(=transfer) => discardTransfers(
        reactor: discardTransfer(reactor: reactor, transfer: transfer),
        clients: rest,
      ),
      =other => {
        dropClientState(state: other)
        produce discardTransfers(reactor: reactor, clients: rest)
      },
    },
  }
}

/// Stop a worker whose exchange nobody is waiting for any more, so there is no
/// event left to carry a cancellation failure.
function abandonTransfer(task: =TransferTask): void {
  return match transferKernel.cancel(task: task) {
    KernelCancelled => void,
    KernelCancelFailed(_) => void,
  }
}

/// Stop a worker after another failure, reporting a cancellation failure too.
function cancelAfterFailure(task: =TransferTask, error: SystemError): SystemError {
  return match transferKernel.cancel(task: task) {
    KernelCancelled => error,
    KernelCancelFailed(message) => failures.withCleanupFailure(error: error, cleanup: "kernel cancel failed: " + message),
  }
}

function dropClientState(state: =ClientState): void {
  return match state {
    ReadingHttp(_) | AwaitingHttpResponse(_, _, _) | Writing(_, _, _, _) | ReadingRaw | Closing
      | ReadingBody(_, _, _, _) | BodyFinished(_, _, _, _) | StreamingResponse(_, _, _, _) => void,
    Transferring(=transfer) => {
      let TransferState(=task, _, _, _, _, _) = transfer
      produce abandonTransfer(task: task)
    },
  }
}

function handleNetworkEvent(
  server: =Server,
  event: Event,
  timeout: WaitTimeout,
): =NextStep {
  return match event {
    ListenerReady(listener: _) => acceptOne(server: server, timeout: timeout),
    PendingConnectionReady(connection: _) => EventReady(
      server: server,
      event: ForeignNetworkEvent(event: event),
    ),
    ConnectionReady(connection, readable, writable, closed) => serviceConnection(
      server: server,
      connection: connection,
      readable: readable,
      writable: writable,
      closed: closed,
      timeout: timeout,
    ),
    ReadChannelReady(channel, _) => serviceTransferReadEvent(
      server: server,
      event: event,
      ready: channel,
      timeout: timeout,
    ),
    WriteChannelReady(channel, _) => serviceTransferWriteEvent(
      server: server,
      event: event,
      ready: channel,
      timeout: timeout,
    ),
    // The reactor is shared with PostgreSQL, subprocess channels, HTTPS
    // workers, and application-owned sockets. HTTP must return every event it
    // does not own instead of treating the closed Event ADT as HTTP-exclusive.
    _ => EventReady(
      server: server,
      event: ForeignNetworkEvent(event: event),
    ),
  }
}

type =TransferTake =
  | TransferMissing(clients: =Clients)
  | TransferTaken(
    connection: Connection,
    transfer: =TransferState,
    clients: =Clients,
  )

type =TransferMatch =
  | TransferMatches(transfer: =TransferState)
  | TransferDiffers(transfer: =TransferState)

function serviceTransferReadEvent(
  server: =Server,
  event: Event,
  ready: ReadChannel,
  timeout: WaitTimeout,
): =NextStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match takeTransferRead(clients: clients, ready: ready) {
    TransferMissing(=rest) => EventReady(
      server: Server(reactor: reactor, listener: listener, clients: rest),
      event: ForeignNetworkEvent(event: event),
    ),
    TransferTaken(connection, =transfer, =rest) => readTransferEvents(
      reactor: reactor,
      listener: listener,
      clients: rest,
      connection: connection,
      transfer: transfer,
      timeout: timeout,
    ),
  }
}

function serviceTransferWriteEvent(
  server: =Server,
  event: Event,
  ready: WriteChannel,
  timeout: WaitTimeout,
): =NextStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match takeTransferWrite(clients: clients, ready: ready) {
    TransferMissing(=rest) => EventReady(
      server: Server(reactor: reactor, listener: listener, clients: rest),
      event: ForeignNetworkEvent(event: event),
    ),
    TransferTaken(connection, =transfer, =rest) => writeTransferInput(
      reactor: reactor,
      listener: listener,
      clients: rest,
      connection: connection,
      transfer: transfer,
      timeout: timeout,
    ),
  }
}

function transferResponseHead(status: Int, headerBlock: String): Bytes {
  let validStatus = if (status >= 100 && status <= 999) { produce status } else { produce 502 }
  let reason = transferReason(status: validStatus)
  return match http.formatCloseDelimitedResponseHead(
    status: validStatus,
    reason: reason,
    upstreamHeaderBlock: headerBlock,
  ) {
    Ok(head) => head,
    Err(_) => bytes.fromUtf8(
      of: "HTTP/1.1 502 Bad Gateway\u{D}\n" +
        "Content-Type: application/octet-stream\u{D}\n" +
        "Connection: close\u{D}\n\u{D}\n",
    ),
  }
}

function transferReason(status: Int): String {
  return match status {
    200 => "OK",
    201 => "Created",
    204 => "No Content",
    400 => "Bad Request",
    401 => "Unauthorized",
    403 => "Forbidden",
    404 => "Not Found",
    405 => "Method Not Allowed",
    409 => "Conflict",
    410 => "Gone",
    413 => "Payload Too Large",
    422 => "Unprocessable Content",
    429 => "Too Many Requests",
    500 => "Internal Server Error",
    502 => "Bad Gateway",
    503 => "Service Unavailable",
    504 => "Gateway Timeout",
    _ => "Upstream Response",
  }
}

function takeTransferRead(
  clients: =Clients,
  ready: ReadChannel,
): =TransferTake {
  return match clients {
    NoClients => TransferMissing(clients: NoClients),
    MoreClient(connection, =state, =rest) => match state {
      Transferring(=transfer) => match transferMatchesRead(
        transfer: transfer, ready: ready,
      ) {
        TransferMatches(=found) => TransferTaken(
          connection: connection, transfer: found, clients: rest,
        ),
        TransferDiffers(=kept) => rebuildTransferRead(
          connection: connection, state: Transferring(transfer: kept),
          rest: rest, ready: ready,
        ),
      },
      =other => rebuildTransferRead(
        connection: connection, state: other, rest: rest, ready: ready,
      ),
    },
  }
}

function rebuildTransferRead(
  connection: Connection,
  state: =ClientState,
  rest: =Clients,
  ready: ReadChannel,
): =TransferTake {
  return match takeTransferRead(clients: rest, ready: ready) {
    TransferMissing(=tail) => TransferMissing(clients: MoreClient(
      connection: connection, state: state, rest: tail,
    )),
    TransferTaken(foundConnection, =transfer, =tail) => TransferTaken(
      connection: foundConnection,
      transfer: transfer,
      clients: MoreClient(connection: connection, state: state, rest: tail),
    ),
  }
}

function takeTransferWrite(
  clients: =Clients,
  ready: WriteChannel,
): =TransferTake {
  return match clients {
    NoClients => TransferMissing(clients: NoClients),
    MoreClient(connection, =state, =rest) => match state {
      Transferring(=transfer) => match transferMatchesWrite(
        transfer: transfer, ready: ready,
      ) {
        TransferMatches(=found) => TransferTaken(
          connection: connection, transfer: found, clients: rest,
        ),
        TransferDiffers(=kept) => rebuildTransferWrite(
          connection: connection, state: Transferring(transfer: kept),
          rest: rest, ready: ready,
        ),
      },
      =other => rebuildTransferWrite(
        connection: connection, state: other, rest: rest, ready: ready,
      ),
    },
  }
}

function rebuildTransferWrite(
  connection: Connection,
  state: =ClientState,
  rest: =Clients,
  ready: WriteChannel,
): =TransferTake {
  return match takeTransferWrite(clients: rest, ready: ready) {
    TransferMissing(=tail) => TransferMissing(clients: MoreClient(
      connection: connection, state: state, rest: tail,
    )),
    TransferTaken(foundConnection, =transfer, =tail) => TransferTaken(
      connection: foundConnection,
      transfer: transfer,
      clients: MoreClient(connection: connection, state: state, rest: tail),
    ),
  }
}

function transferMatchesRead(
  transfer: =TransferState,
  ready: ReadChannel,
): =TransferMatch {
  let TransferState(=task, input, events, output, failure, started) = transfer
  let TransferEvents(channel, _) = events
  let =rebuilt = TransferState(
    task: task, input: input, events: events, output: output,
    failureResponse: failure, progress: started,
  )
  return if (channel == ready) {
    produce TransferMatches(transfer: rebuilt)
  } else {
    produce TransferDiffers(transfer: rebuilt)
  }
}

function transferMatchesWrite(
  transfer: =TransferState,
  ready: WriteChannel,
): =TransferMatch {
  let TransferState(=task, input, events, output, failure, started) = transfer
  let matched = match transferInputChannel(input: input) {
    Some(channel) => channel == ready,
    None => false,
  }
  let =rebuilt = TransferState(
    task: task, input: input, events: events, output: output,
    failureResponse: failure, progress: started,
  )
  return if (matched) {
    produce TransferMatches(transfer: rebuilt)
  } else {
    produce TransferDiffers(transfer: rebuilt)
  }
}

function transferInputChannel(input: TransferInput): Option<WriteChannel> {
  return match input {
    FixedTransferInput(channel, _, _, _) | FixedTransferWaiting(channel, _) |
    ChunkedTransferInput(channel, _, _, _) | ChunkedTransferWaiting(channel, _) => Some(channel),
    TransferInputClosed => None,
  }
}

function readTransferEvents(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  timeout: WaitTimeout,
): =NextStep {
  let TransferState(=task, input, events, output, failure, started) = transfer
  let TransferEvents(channel, buffered) = events
  return match net.readChannel(
    reactor: reactor,
    channel: channel,
    maximumBytes: 65536,
  ) {
    ChannelReadWouldBlock(=next) => continueTransfer(
      reactor: next, listener: listener, clients: clients,
      connection: connection, transfer: TransferState(
        task: task, input: input, events: events, output: output,
        failureResponse: failure, progress: started,
      ), timeout: timeout,
    ),
    ChannelReadFailed(=next, error) => failTransfer(
      reactor: next, listener: listener, clients: clients,
      connection: connection, transfer: TransferState(
        task: task, input: input, events: events, output: output,
        failureResponse: failure, progress: started,
      ),
      error: TransferError(message: "cannot read native transfer events: " + inspect(error)),
    ),
    ChannelReadEnd(=next) => failTransfer(
      reactor: next, listener: listener, clients: clients,
      connection: connection, transfer: TransferState(
        task: task, input: input, events: events, output: output,
        failureResponse: failure, progress: started,
      ),
      error: TransferError(message: "native transfer event stream ended without a terminal event"),
    ),
    ChannelReadData(=next, chunk) => consumeTransferEvent(
      reactor: next,
      listener: listener,
      clients: clients,
      connection: connection,
      transfer: TransferState(
        task: task,
        input: input,
        events: TransferEvents(
          channel: channel,
          buffer: bytes.concat(left: buffered, right: chunk),
        ),
        output: output,
        failureResponse: failure,
        progress: started,
      ),
      timeout: timeout,
    ),
  }
}

function consumeTransferEvent(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  timeout: WaitTimeout,
): =NextStep {
  let TransferState(=task, input, events, output, failure, started) = transfer
  let TransferEvents(channel, buffer) = events
  if (bytes.length(of: buffer) < 5) {
    return continueTransfer(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: TransferState(
        task: task, input: input, events: events, output: output,
        failureResponse: failure, progress: started,
      ), timeout: timeout,
    )
  }
  let kind = match bytes.readU8(of: buffer, at: 0) {
    Err(_) => 0,
    Ok(value) => value,
  }
  let payloadLength = match bytes.readI32Be(of: buffer, at: 1) {
    Err(_) => -1,
    Ok(value) => value,
  }
  if (payloadLength < 0 || payloadLength > 65540) {
    return failTransfer(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: TransferState(
        task: task, input: input, events: events, output: output,
        failureResponse: failure, progress: started,
      ),
      error: TransferError(message: "invalid native transfer event length"),
    )
  }
  let frameEnd = match payloadLength + 5 {
    Err(_) => -1,
    Ok(value) => value,
  }
  if (bytes.length(of: buffer) < frameEnd) {
    return continueTransfer(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: TransferState(
        task: task, input: input, events: events, output: output,
        failureResponse: failure, progress: started,
      ), timeout: timeout,
    )
  }
  let payload = bytes.slice(of: buffer, from: 5, to: frameEnd)
  let rest = bytes.slice(of: buffer, from: frameEnd, to: bytes.length(of: buffer))
  let =nextTransfer = TransferState(
    task: task,
    input: input,
    events: TransferEvents(channel: channel, buffer: rest),
    output: output,
    failureResponse: failure,
    progress: started,
  )
  return if (kind == 1) {
    produce consumeTransferHead(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: nextTransfer, payload: payload,
      timeout: timeout,
    )
  } else if (kind == 2) {
    produce if (started == ResponsePending) {
      produce failTransfer(
        reactor: reactor, listener: listener, clients: clients,
        connection: connection, transfer: nextTransfer,
        error: TransferError(message: "native transfer body preceded its response head"),
      )
    } else {
      produce queueTransferOutput(
        reactor: reactor, listener: listener, clients: clients,
        connection: connection, transfer: nextTransfer,
        contents: payload, progress: ResponseStarted,
        after: ContinueTransferOutput, timeout: timeout,
      )
    }
  } else if (kind == 3) {
    produce consumeTransferDone(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: nextTransfer, payload: payload,
    )
  } else if (kind == 4) {
    produce failTransfer(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: nextTransfer,
      error: TransferError(message: transferKernel.failureMessage(payload: payload)),
    )
  } else {
    produce failTransfer(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: nextTransfer,
      error: TransferError(message: "unknown native transfer event kind"),
    )
  }
}

function consumeTransferHead(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  payload: Bytes,
  timeout: WaitTimeout,
): =NextStep {
  let TransferState(=task, input, events, output, failure, started) = transfer
  let =rebuilt = TransferState(
    task: task, input: input, events: events, output: output,
    failureResponse: failure, progress: started,
  )
  if (started == ResponseStarted || bytes.length(of: payload) < 4) {
    return failTransfer(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: rebuilt,
      error: TransferError(message: "invalid or duplicate native transfer response head"),
    )
  }
  let status = match bytes.readI32Be(of: payload, at: 0) {
    Err(_) => 0,
    Ok(value) => value,
  }
  return match bytes.toUtf8(of: bytes.slice(
    of: payload, from: 4, to: bytes.length(of: payload),
  )) {
    None => failTransfer(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: rebuilt,
      error: TransferError(message: "upstream response headers are not valid UTF-8"),
    ),
    Some(headerBlock) => queueTransferOutput(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: rebuilt,
      contents: transferResponseHead(status: status, headerBlock: headerBlock),
      progress: ResponseStarted,
      after: ContinueTransferOutput,
      timeout: timeout,
    ),
  }
}

function consumeTransferDone(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  payload: Bytes,
): =NextStep {
  let TransferState(=task, input, events, output, failure, started) = transfer
  if (bytes.length(of: payload) != 12 || started == ResponsePending) {
    return failTransfer(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: TransferState(
        task: task, input: input, events: events, output: output,
        failureResponse: failure, progress: started,
      ),
      error: TransferError(message: "invalid native transfer completion event"),
    )
  }
  let status = match bytes.readI32Be(of: payload, at: 0) | Err(_) => 0 | Ok(value) => value
  let uploaded = match bytes.readI32Be(of: payload, at: 4) | Err(_) => 0 | Ok(value) => value
  let downloaded = match bytes.readI32Be(of: payload, at: 8) | Err(_) => 0 | Ok(value) => value
  let finished = transferKernel.finish(task: task)
  let =afterChannels = closeTransferChannels(
    reactor: reactor, input: input, events: events,
  )
  let ClosedTracking(=afterConnection, =remaining) = closeTracking(
    reactor: afterChannels, clients: clients, connection: connection,
  )
  return EventReady(
    server: Server(
      reactor: afterConnection,
      listener: listener,
      clients: remaining,
    ),
    event: match finished {
      KernelFinished => HttpTransferCompleted(
        connection: connection,
        status: status,
        uploadedBytes: uploaded,
        downloadedBytes: downloaded,
      ),
      KernelFinishFailed(message) => HttpTransferFailed(
        connection: connection,
        error: TransferError(message: "kernel finish failed: " + message),
      ),
    },
  )
}

function queueTransferOutput(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  contents: Bytes,
  progress: ResponseProgress,
  after: TransferOutputAfter,
  timeout: WaitTimeout,
): =NextStep {
  let TransferState(=task, input, events, _, failure, _) = transfer
  let TransferEvents(eventChannel, _) = events
  let =queued = TransferState(
    task: task,
    input: input,
    events: events,
    output: TransferOutputWriting(contents: contents, offset: 0, after: after),
    failureResponse: failure,
    progress: progress,
  )
  return match net.watchReadChannel(
    reactor: reactor, channel: eventChannel, watch: WatchPaused,
  ) {
    WatchFailed(=next, error) => failTransferImmediately(
      reactor: next, listener: listener, clients: clients,
      connection: connection, transfer: queued,
      error: TransferError(message: "cannot pause transfer events: " + inspect(error)),
    ),
    Watching(=afterEvents) => match net.watch(
      reactor: afterEvents,
      connection: connection,
      interest: connectionInterest(input: input, writing: WritingOutput),
    ) {
      WatchFailed(=next, error) => failTransferImmediately(
        reactor: next, listener: listener, clients: clients,
        connection: connection, transfer: queued,
        error: TransferError(message: "cannot write transferred response: " + inspect(error)),
      ),
      Watching(=next) => continueTransfer(
        reactor: next, listener: listener, clients: clients,
        connection: connection, transfer: queued, timeout: timeout,
      ),
    },
  }
}

function writeTransferOutput(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  timeout: WaitTimeout,
): =NextStep {
  let TransferState(=task, input, events, output, failure, started) = transfer
  return match output {
    TransferOutputIdle => continueTransfer(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: TransferState(
        task: task, input: input, events: events,
        output: TransferOutputIdle, failureResponse: failure,
        progress: started,
      ), timeout: timeout,
    ),
    TransferOutputWriting(contents, offset, after) => match net.writeFrom(
      reactor: reactor,
      connection: connection,
      contents: contents,
      from: offset,
    ) {
      WriteFailed(=next, error) => failTransferImmediately(
        reactor: next, listener: listener, clients: clients,
        connection: connection, transfer: TransferState(
          task: task, input: input, events: events, output: output,
          failureResponse: failure, progress: started,
        ),
        error: TransferError(message: "cannot write transferred response: " + inspect(error)),
      ),
      WriteWouldBlock(=next) => continueTransfer(
        reactor: next, listener: listener, clients: clients,
        connection: connection, transfer: TransferState(
          task: task, input: input, events: events, output: output,
          failureResponse: failure, progress: started,
        ), timeout: timeout,
      ),
      WriteProgress(=next, count) => match offset + count {
        Err(_) => failTransferImmediately(
          reactor: next, listener: listener, clients: clients,
          connection: connection, transfer: TransferState(
            task: task, input: input, events: events, output: output,
            failureResponse: failure, progress: started,
          ),
          error: TransferError(message: "transferred response write offset overflow"),
        ),
        Ok(nextOffset) => if (nextOffset < bytes.length(of: contents)) {
          produce continueTransfer(
            reactor: next, listener: listener, clients: clients,
            connection: connection,
            transfer: TransferState(
              task: task,
              input: input,
              events: events,
              output: TransferOutputWriting(
                contents: contents, offset: nextOffset, after: after,
              ),
              failureResponse: failure,
              progress: started,
            ),
            timeout: timeout,
          )
        } else {
          produce finishTransferOutput(
            reactor: next, listener: listener, clients: clients,
            connection: connection, transfer: TransferState(
              task: task, input: input, events: events, output: output,
              failureResponse: failure, progress: started,
            ),
            after: after, timeout: timeout,
          )
        },
      },
    },
  }
}

function finishTransferOutput(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  after: TransferOutputAfter,
  timeout: WaitTimeout,
): =NextStep {
  let TransferState(=task, input, events, _, failure, started) = transfer
  return match after {
    FailTransferOutput(error) => finishTransferFailure(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: TransferState(
        task: task, input: input, events: events, output: TransferOutputIdle,
        failureResponse: failure, progress: started,
      ), error: error,
    ),
    ContinueTransferOutput => {
      let TransferEvents(eventChannel, eventBuffer) = events
      let =resumed = TransferState(
        task: task,
        input: input,
        events: events,
        output: TransferOutputIdle,
        failureResponse: failure,
        progress: started,
      )
      produce match net.watchReadChannel(
        reactor: reactor, channel: eventChannel, watch: WatchActive,
      ) {
        WatchFailed(=next, error) => failTransferImmediately(
          reactor: next, listener: listener, clients: clients,
          connection: connection, transfer: resumed,
          error: TransferError(message: "cannot resume transfer events: " + inspect(error)),
        ),
        Watching(=afterEvents) => match net.watch(
          reactor: afterEvents,
          connection: connection,
          interest: connectionInterest(input: input, writing: OutputIdle),
        ) {
          WatchFailed(=next, error) => failTransferImmediately(
            reactor: next, listener: listener, clients: clients,
            connection: connection, transfer: resumed,
            error: TransferError(message: "cannot resume transfer socket: " + inspect(error)),
          ),
          Watching(=next) => if (bytes.length(of: eventBuffer) >= 5) {
            produce consumeTransferEvent(
              reactor: next, listener: listener, clients: clients,
              connection: connection, transfer: resumed, timeout: timeout,
            )
          } else {
            produce continueTransfer(
              reactor: next, listener: listener, clients: clients,
              connection: connection, transfer: resumed, timeout: timeout,
            )
          },
        },
      }
    },
  }
}

type OutputActivity =
  | WritingOutput
  | OutputIdle

function connectionInterest(input: TransferInput, writing: OutputActivity): Watch {
  let reading = match input {
    FixedTransferWaiting(_, _) | ChunkedTransferWaiting(_, _) => true,
    _ => false,
  }
  return if (reading && writing == WritingOutput) {
    produce ReadableAndWritable
  } else if (reading) {
    produce Readable
  } else if (writing == WritingOutput) {
    produce Writable
  } else {
    produce Paused
  }
}

function continueTransfer(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  timeout: WaitTimeout,
): =NextStep {
  return next(
    server: Server(
      reactor: reactor,
      listener: listener,
      clients: putClient(
        clients: clients, connection: connection,
        state: Transferring(transfer: transfer),
      ),
    ),
    timeout: timeout,
  )
}

function writeTransferInput(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  timeout: WaitTimeout,
): =NextStep {
  let TransferState(=task, input, events, output, failure, started) = transfer
  let =rebuilt = TransferState(
    task: task, input: input, events: events, output: output,
    failureResponse: failure, progress: started,
  )
  return match input {
    FixedTransferInput(channel, pending, offset, remaining) =>
      writePreparedTransferInput(
        reactor: reactor, listener: listener, clients: clients,
        connection: connection, transfer: rebuilt,
        channel: channel, pending: pending, offset: offset,
        after: FixedInputWritten(remainingSocketBytes: remaining),
        timeout: timeout,
      ),
    ChunkedTransferInput(channel, decoder, pending, offset) =>
      writePreparedTransferInput(
        reactor: reactor, listener: listener, clients: clients,
        connection: connection, transfer: rebuilt,
        channel: channel, pending: pending, offset: offset,
        after: ChunkInputWritten(decoder: decoder),
        timeout: timeout,
      ),
    FixedTransferWaiting(_, _) | ChunkedTransferWaiting(_, _) | TransferInputClosed =>
      continueTransfer(
        reactor: reactor, listener: listener, clients: clients,
        connection: connection, transfer: rebuilt, timeout: timeout,
      ),
  }
}

type InputWritten =
  | FixedInputWritten(remainingSocketBytes: Int)
  | ChunkInputWritten(decoder: ChunkDecoder)

function writePreparedTransferInput(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  channel: WriteChannel,
  pending: Bytes,
  offset: Int,
  after: InputWritten,
  timeout: WaitTimeout,
): =NextStep {
  if (offset >= bytes.length(of: pending)) {
    return prepareNextTransferInput(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: transfer,
      channel: channel, after: after, timeout: timeout,
    )
  }
  return match net.writeChannel(
    reactor: reactor,
    channel: channel,
    contents: bytes.slice(
      of: pending, from: offset, to: bytes.length(of: pending),
    ),
  ) {
    ChannelWriteWouldBlock(=next) => continueTransfer(
      reactor: next, listener: listener, clients: clients,
      connection: connection, transfer: transfer, timeout: timeout,
    ),
    // The worker stops reading the body when the origin answers early and
    // then closes the pipe; its terminal event decides the outcome, so stop
    // feeding the body instead of failing the relay here.
    ChannelWriteFailed(=next, _) => closeTransferInput(
      reactor: next, listener: listener, clients: clients,
      connection: connection, transfer: transfer, channel: channel,
      timeout: timeout,
    ),
    ChannelWriteProgress(=next, count) => match offset + count {
      Err(_) => failTransfer(
        reactor: next, listener: listener, clients: clients,
        connection: connection, transfer: transfer,
        error: TransferError(message: "native transfer body write offset overflow"),
      ),
      Ok(nextOffset) => if (nextOffset < bytes.length(of: pending)) {
        let input = match after {
          FixedInputWritten(remaining) => FixedTransferInput(
            channel: channel, pending: pending, offset: nextOffset,
            remainingSocketBytes: remaining,
          ),
          ChunkInputWritten(decoder) => ChunkedTransferInput(
            channel: channel, decoder: decoder, pending: pending, offset: nextOffset,
          ),
        }
        produce continueTransfer(
          reactor: next, listener: listener, clients: clients,
          connection: connection,
          transfer: withTransferInput(transfer: transfer, input: input),
          timeout: timeout,
        )
      } else {
        produce prepareNextTransferInput(
          reactor: next, listener: listener, clients: clients,
          connection: connection, transfer: transfer,
          channel: channel, after: after, timeout: timeout,
        )
      },
    },
  }
}

function prepareNextTransferInput(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  channel: WriteChannel,
  after: InputWritten,
  timeout: WaitTimeout,
): =NextStep {
  return match after {
    FixedInputWritten(remaining) => if (remaining == 0) {
      produce closeTransferInput(
        reactor: reactor, listener: listener, clients: clients,
        connection: connection, transfer: transfer, channel: channel,
        timeout: timeout,
      )
    } else {
      produce waitForTransferSocket(
        reactor: reactor, listener: listener, clients: clients,
        connection: connection, transfer: withTransferInput(
          transfer: transfer,
          input: FixedTransferWaiting(
            channel: channel, remainingSocketBytes: remaining,
          ),
        ),
        channel: channel,
        timeout: timeout,
      )
    },
    ChunkInputWritten(decoder) => match advanceChunk(decoder: decoder) {
      ChunkInvalid(error) => failTransfer(
        reactor: reactor, listener: listener, clients: clients,
        connection: connection, transfer: transfer, error: error,
      ),
      ChunkFinished(_, _) => closeTransferInput(
        reactor: reactor, listener: listener, clients: clients,
        connection: connection, transfer: transfer, channel: channel,
        timeout: timeout,
      ),
      ChunkNeedsInput(nextDecoder) => waitForTransferSocket(
        reactor: reactor, listener: listener, clients: clients,
        connection: connection,
        transfer: withTransferInput(
          transfer: transfer,
          input: ChunkedTransferWaiting(channel: channel, decoder: nextDecoder),
        ),
        channel: channel,
        timeout: timeout,
      ),
      ChunkPrepared(nextDecoder, contents) => continueTransfer(
        reactor: reactor, listener: listener, clients: clients,
        connection: connection,
        transfer: withTransferInput(
          transfer: transfer,
          input: ChunkedTransferInput(
            channel: channel,
            decoder: nextDecoder,
            pending: contents,
            offset: 0,
          ),
        ),
        timeout: timeout,
      ),
    },
  }
}

function waitForTransferSocket(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  channel: WriteChannel,
  timeout: WaitTimeout,
): =NextStep {
  let TransferState(=task, input, events, output, failure, started) = transfer
  let writing = match output | TransferOutputIdle => OutputIdle | TransferOutputWriting(_, _, _) => WritingOutput
  let =rebuilt = TransferState(
    task: task, input: input, events: events, output: output,
    failureResponse: failure, progress: started,
  )
  return match net.watchWriteChannel(
    reactor: reactor, channel: channel, watch: WatchPaused,
  ) {
    WatchFailed(=next, error) => failTransfer(
      reactor: next, listener: listener, clients: clients,
      connection: connection, transfer: rebuilt,
      error: TransferError(message: "cannot pause transfer body pipe: " + inspect(error)),
    ),
    Watching(=afterBody) => match net.watch(
      reactor: afterBody,
      connection: connection,
      interest: connectionInterest(input: input, writing: writing),
    ) {
      WatchFailed(=next, error) => failTransfer(
        reactor: next, listener: listener, clients: clients,
        connection: connection, transfer: rebuilt,
        error: TransferError(message: "cannot resume transfer request socket: " + inspect(error)),
      ),
      Watching(=next) => continueTransfer(
        reactor: next, listener: listener, clients: clients,
        connection: connection, transfer: rebuilt, timeout: timeout,
      ),
    },
  }
}

function closeTransferInput(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  channel: WriteChannel,
  timeout: WaitTimeout,
): =NextStep {
  let TransferState(=task, input, events, output, failure, started) = transfer
  let writing = match output | TransferOutputIdle => OutputIdle | TransferOutputWriting(_, _, _) => WritingOutput
  let =rebuilt = TransferState(
    task: task, input: input, events: events, output: output,
    failureResponse: failure, progress: started,
  )
  return match net.closeWriteChannel(reactor: reactor, channel: channel) {
    RegistrationCloseFailed(=next, error) => failTransfer(
      reactor: next, listener: listener, clients: clients,
      connection: connection, transfer: withTransferInput(
        transfer: rebuilt, input: TransferInputClosed,
      ),
      error: TransferError(message: "cannot finish native transfer body: " + inspect(error)),
    ),
    RegistrationClosed(=next) => {
      let =closed = withTransferInput(
        transfer: rebuilt, input: TransferInputClosed,
      )
      produce match net.watch(
        reactor: next,
        connection: connection,
        interest: connectionInterest(
          input: TransferInputClosed,
          writing: writing,
        ),
      ) {
        WatchFailed(=afterWatch, error) => failTransfer(
          reactor: afterWatch, listener: listener, clients: clients,
          connection: connection, transfer: closed,
          error: TransferError(message: "cannot pause completed transfer input: " + inspect(error)),
        ),
        Watching(=afterWatch) => continueTransfer(
          reactor: afterWatch, listener: listener, clients: clients,
          connection: connection, transfer: closed, timeout: timeout,
        ),
      }
    },
  }
}

function withTransferInput(transfer: =TransferState, input: TransferInput): =TransferState {
  let TransferState(=task, _, events, output, failure, started) = transfer
  return TransferState(
    task: task,
    input: input,
    events: events,
    output: output,
    failureResponse: failure,
    progress: started,
  )
}

function readTransferInput(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  timeout: WaitTimeout,
): =NextStep {
  let TransferState(=task, input, events, output, failure, started) = transfer
  let maximum = match input {
    FixedTransferWaiting(_, remaining) => if (remaining < 65536) {
      produce remaining
    } else {
      produce 65536
    },
    ChunkedTransferWaiting(_, _) => 65536,
    _ => 0,
  }
  let =rebuilt = TransferState(
    task: task, input: input, events: events, output: output,
    failureResponse: failure, progress: started,
  )
  if (maximum < 1) {
    return continueTransfer(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: rebuilt, timeout: timeout,
    )
  }
  return match net.read(
    reactor: reactor, connection: connection, maximumBytes: maximum,
  ) {
    ReadWouldBlock(=next) => continueTransfer(
      reactor: next, listener: listener, clients: clients,
      connection: connection, transfer: rebuilt, timeout: timeout,
    ),
    ReadFailed(=next, error) => failTransfer(
      reactor: next, listener: listener, clients: clients,
      connection: connection, transfer: rebuilt,
      error: TransferError(message: "cannot read transferred request body: " + inspect(error)),
    ),
    ReadEnd(=next) => failTransfer(
      reactor: next, listener: listener, clients: clients,
      connection: connection, transfer: rebuilt,
      error: TransferError(message: "client request body ended inside its framing"),
    ),
    ReadData(=next, chunk) => acceptTransferInputChunk(
      reactor: next, listener: listener, clients: clients,
      connection: connection, transfer: rebuilt, chunk: chunk,
      timeout: timeout,
    ),
  }
}

function acceptTransferInputChunk(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  chunk: Bytes,
  timeout: WaitTimeout,
): =NextStep {
  let TransferState(=task, input, events, output, failure, started) = transfer
  let =rebuilt = TransferState(
    task: task, input: input, events: events, output: output,
    failureResponse: failure, progress: started,
  )
  return match input {
    FixedTransferWaiting(channel, remaining) => {
      let nextRemaining = match remaining - bytes.length(of: chunk) {
        Err(_) => -1,
        Ok(value) => value,
      }
      if (nextRemaining < 0) {
        produce failTransfer(
          reactor: reactor, listener: listener, clients: clients,
          connection: connection, transfer: rebuilt,
          error: TransferError(message: "received more than the declared request body"),
        )
      } else {
        let =nextTransfer = withTransferInput(
          transfer: rebuilt,
          input: FixedTransferInput(
            channel: channel, pending: chunk, offset: 0,
            remainingSocketBytes: nextRemaining,
          ),
        )
        produce resumeTransferBodyPipe(
          reactor: reactor, listener: listener, clients: clients,
          connection: connection, transfer: nextTransfer,
          channel: channel, timeout: timeout,
        )
      }
    },
    ChunkedTransferWaiting(channel, decoder) => {
      let =nextTransfer = withTransferInput(
        transfer: rebuilt,
        input: ChunkedTransferInput(
          channel: channel,
          decoder: appendChunkInput(decoder: decoder, chunk: chunk),
          pending: bytes.empty,
          offset: 0,
        ),
      )
      produce resumeTransferBodyPipe(
        reactor: reactor, listener: listener, clients: clients,
        connection: connection, transfer: nextTransfer,
        channel: channel, timeout: timeout,
      )
    },
    _ => failTransfer(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: rebuilt,
      error: TransferError(message: "transfer socket became readable outside an input state"),
    ),
  }
}

function resumeTransferBodyPipe(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  channel: WriteChannel,
  timeout: WaitTimeout,
): =NextStep {
  let TransferState(=task, input, events, output, failure, started) = transfer
  let writing = match output | TransferOutputIdle => OutputIdle | TransferOutputWriting(_, _, _) => WritingOutput
  let =rebuilt = TransferState(
    task: task, input: input, events: events, output: output,
    failureResponse: failure, progress: started,
  )
  return match net.watchWriteChannel(
    reactor: reactor, channel: channel, watch: WatchActive,
  ) {
    WatchFailed(=next, error) => failTransfer(
      reactor: next, listener: listener, clients: clients,
      connection: connection, transfer: rebuilt,
      error: TransferError(message: "cannot resume transfer body pipe: " + inspect(error)),
    ),
    Watching(=afterBody) => match net.watch(
      reactor: afterBody,
      connection: connection,
      interest: connectionInterest(input: input, writing: writing),
    ) {
      WatchFailed(=next, error) => failTransfer(
        reactor: next, listener: listener, clients: clients,
        connection: connection, transfer: rebuilt,
        error: TransferError(message: "cannot pause transfer request socket: " + inspect(error)),
      ),
      Watching(=next) => continueTransfer(
        reactor: next, listener: listener, clients: clients,
        connection: connection, transfer: rebuilt, timeout: timeout,
      ),
    },
  }
}

/// Chunk framing may add at most half the payload bound plus 8 KiB of size
/// lines, extensions and trailers before the decoder rejects the body.
function startChunkDecoder(initial: Bytes, maximumPayloadBytes: Int): ChunkDecoder {
  let halfMaximum = match maximumPayloadBytes / 2 {
    Err(_) => 0,
    Ok(value) => value,
  }
  let maximumWireBytes = match maximumPayloadBytes + halfMaximum {
    Err(_) => maximumPayloadBytes,
    Ok(partial) => match partial + 8192 | Err(_) => partial | Ok(value) => value,
  }
  return ChunkDecoder(
    buffer: initial,
    phase: ChunkSize,
    uploadedBytes: 0,
    wireBytes: 0,
    trailerBytes: 0,
    maximumRequestBytes: maximumPayloadBytes,
    maximumWireBytes: maximumWireBytes,
  )
}

function appendChunkInput(decoder: ChunkDecoder, chunk: Bytes): ChunkDecoder {
  let ChunkDecoder(
    buffer, phase, uploaded, wire, trailers, maximumRequest, maximumWire,
  ) = decoder
  return ChunkDecoder(
    buffer: bytes.concat(left: buffer, right: chunk),
    phase: phase,
    uploadedBytes: uploaded,
    wireBytes: wire,
    trailerBytes: trailers,
    maximumRequestBytes: maximumRequest,
    maximumWireBytes: maximumWire,
  )
}

function advanceChunk(decoder: ChunkDecoder): ChunkAdvance {
  let ChunkDecoder(
    buffer, phase, uploaded, wire, trailers, maximumRequest, maximumWire,
  ) = decoder
  if (wire < 0 || wire > maximumWire) {
    return ChunkInvalid(error: TransferError(
      message: "chunked transfer framing exceeded its configured wire bound",
    ))
  }
  return match phase {
    ChunkSize => match chunkLine(buffer: buffer) {
      ChunkLineNeeded => if (bytes.length(of: buffer) > 8194) {
        produce ChunkInvalid(error: TransferError(
          message: "chunked transfer line exceeds 8192 bytes",
        ))
      } else {
        produce chunkNeedsInput(decoder: decoder)
      },
      ChunkLineInvalid(message) => ChunkInvalid(error: TransferError(message: message)),
      ChunkLineReady(line, rest) => match parseChunkSize(
        line: line, at: 0, value: 0, digits: 0,
      ) {
        Err(error) => ChunkInvalid(error: error),
        Ok(size) => if (size > match maximumRequest - uploaded | Err(_) => -1 | Ok(value) => value) {
          produce ChunkInvalid(error: TransferError(
            message: "chunked transfer request exceeded its configured payload bound",
          ))
        } else {
          produce advanceChunk(decoder: ChunkDecoder(
            buffer: rest,
            phase: if (size == 0) { produce ChunkTrailers } else { produce ChunkData(remaining: size) },
            uploadedBytes: uploaded,
            wireBytes: consumedWire(wire: wire, line: line),
            trailerBytes: trailers,
            maximumRequestBytes: maximumRequest,
            maximumWireBytes: maximumWire,
          ))
        },
      },
    },
    ChunkData(remaining) => if (bytes.length(of: buffer) == 0) {
      produce ChunkNeedsInput(decoder: decoder)
    } else {
      let take = if (remaining < bytes.length(of: buffer)) {
        produce remaining
      } else {
        produce bytes.length(of: buffer)
      }
      let nextUploaded = match uploaded + take | Err(_) => -1 | Ok(value) => value
      if (nextUploaded < 0 || nextUploaded > maximumRequest) {
        produce ChunkInvalid(error: TransferError(
          message: "chunked transfer request exceeded its configured payload bound",
        ))
      } else {
        let nextRemaining = match remaining - take | Err(_) => -1 | Ok(value) => value
        produce ChunkPrepared(
          decoder: ChunkDecoder(
            buffer: bytes.slice(of: buffer, from: take, to: bytes.length(of: buffer)),
            phase: if (nextRemaining == 0) { produce ChunkDataCrlf } else {
              produce ChunkData(remaining: nextRemaining)
            },
            uploadedBytes: nextUploaded,
            wireBytes: match wire + take | Err(_) => -1 | Ok(value) => value,
            trailerBytes: trailers,
            maximumRequestBytes: maximumRequest,
            maximumWireBytes: maximumWire,
          ),
          bytes: bytes.slice(of: buffer, from: 0, to: take),
        )
      }
    },
    ChunkDataCrlf => if (bytes.length(of: buffer) < 2) {
      produce chunkNeedsInput(decoder: decoder)
    } else if (byteAt(contents: buffer, at: 0) != 13 || byteAt(contents: buffer, at: 1) != 10) {
      produce ChunkInvalid(error: TransferError(message: "chunk data is not followed by CRLF"))
    } else {
      produce advanceChunk(decoder: ChunkDecoder(
        buffer: bytes.slice(of: buffer, from: 2, to: bytes.length(of: buffer)),
        phase: ChunkSize,
        uploadedBytes: uploaded,
        wireBytes: match wire + 2 | Err(_) => -1 | Ok(value) => value,
        trailerBytes: trailers,
        maximumRequestBytes: maximumRequest,
        maximumWireBytes: maximumWire,
      ))
    },
    ChunkTrailers => match chunkLine(buffer: buffer) {
      ChunkLineNeeded => if (bytes.length(of: buffer) > 8194) {
        produce ChunkInvalid(error: TransferError(
          message: "chunked transfer trailer line exceeds 8192 bytes",
        ))
      } else {
        produce chunkNeedsInput(decoder: decoder)
      },
      ChunkLineInvalid(message) => ChunkInvalid(error: TransferError(message: message)),
      ChunkLineReady(line, rest) => if (bytes.length(of: line) == 0) {
        produce ChunkFinished(uploadedBytes: uploaded, rest: rest)
      } else {
        let nextTrailers = match trailers + bytes.length(of: line) {
          Err(_) => 8193,
          Ok(value) => value,
        }
        if (nextTrailers > 8192 || validTrailerLine(line: line) == 0) {
          produce ChunkInvalid(error: TransferError(message: "invalid or oversized chunk trailer"))
        } else {
          produce advanceChunk(decoder: ChunkDecoder(
            buffer: rest,
            phase: ChunkTrailers,
            uploadedBytes: uploaded,
            wireBytes: consumedWire(wire: wire, line: line),
            trailerBytes: nextTrailers,
            maximumRequestBytes: maximumRequest,
            maximumWireBytes: maximumWire,
          ))
        }
      },
    },
  }
}

/// `wireBytes` counts only bytes this body has consumed, so pipelined bytes of
/// a following request never count against it; bytes still buffered for an
/// incomplete body do.
function chunkNeedsInput(decoder: ChunkDecoder): ChunkAdvance {
  return match decoder.wireBytes + bytes.length(of: decoder.buffer) {
    Ok(pending) => if (pending > decoder.maximumWireBytes) {
      produce ChunkInvalid(error: TransferError(
        message: "chunked transfer framing exceeded its configured wire bound",
      ))
    } else {
      produce ChunkNeedsInput(decoder: decoder)
    },
    Err(_) => ChunkInvalid(error: TransferError(
      message: "chunked transfer framing exceeded its configured wire bound",
    )),
  }
}

/// A consumed line plus its CRLF; -1 (rejected) on overflow.
function consumedWire(wire: Int, line: Bytes): Int {
  return match wire + bytes.length(of: line) {
    Err(_) => -1,
    Ok(partial) => match partial + 2 | Err(_) => -1 | Ok(value) => value,
  }
}

type ChunkLine =
  | ChunkLineNeeded
  | ChunkLineReady(line: Bytes, rest: Bytes)
  | ChunkLineInvalid(message: String)

function chunkLine(buffer: Bytes): ChunkLine {
  return match bytes.indexOf(
    in: buffer, needle: bytes.u8List(of: [13, 10]), from: 0,
  ) {
    None => ChunkLineNeeded,
    Some(end) => if (end > 8192) {
      produce ChunkLineInvalid(message: "chunked transfer line exceeds 8192 bytes")
    } else {
      let after = match end + 2 | Err(_) => bytes.length(of: buffer) | Ok(value) => value
      produce ChunkLineReady(
        line: bytes.slice(of: buffer, from: 0, to: end),
        rest: bytes.slice(of: buffer, from: after, to: bytes.length(of: buffer)),
      )
    },
  }
}

function parseChunkSize(
  line: Bytes,
  at: Int,
  value: Int,
  digits: Int,
): Result<Int, TransferError> {
  if (at == bytes.length(of: line) || byteAt(contents: line, at: at) == 59) {
    if (digits == 0) {
      return Err(TransferError(message: "missing chunk size"))
    }
    if (fieldBytes(line: line, at: at, end: bytes.length(of: line), obsText: AsciiText) == 0) {
      return Err(TransferError(message: "chunk extension contains a control or non-ASCII byte"))
    }
    return Ok(value)
  }
  let byte = byteAt(contents: line, at: at)
  let digit = match byte {
    48 => Ok(0), 49 => Ok(1), 50 => Ok(2), 51 => Ok(3),
    52 => Ok(4), 53 => Ok(5), 54 => Ok(6), 55 => Ok(7),
    56 => Ok(8), 57 => Ok(9),
    65 | 97 => Ok(10), 66 | 98 => Ok(11), 67 | 99 => Ok(12),
    68 | 100 => Ok(13), 69 | 101 => Ok(14), 70 | 102 => Ok(15),
    _ => Err(TransferError(message: "invalid chunk size")),
  }
  return match digit {
    Err(error) => Err(error),
    Ok(found) => match value * 16 {
      Err(_) => Err(TransferError(message: "chunk size overflow")),
      Ok(multiplied) => match multiplied + found {
        Err(_) => Err(TransferError(message: "chunk size overflow")),
        Ok(nextValue) => match at + 1 {
          Err(_) => Err(TransferError(message: "chunk size overflow")),
          Ok(nextAt) => match digits + 1 {
            Err(_) => Err(TransferError(message: "chunk size overflow")),
            Ok(nextDigits) => parseChunkSize(
              line: line, at: nextAt, value: nextValue, digits: nextDigits,
            ),
          },
        },
      },
    },
  }
}

/// A trailer field line: a non-empty RFC 9110 token name, ':', and a value of
/// HTAB, visible ASCII, SP or obs-text. 1 when valid, otherwise 0.
function validTrailerLine(line: Bytes): Int {
  return match bytes.indexOf(in: line, needle: bytes.u8(of: 58), from: 0) {
    None | Some(0) => 0,
    Some(colon) => if (tokenBytes(line: line, at: 0, end: colon) == 1) {
      produce match colon + 1 {
        Ok(valueAt) => fieldBytes(line: line, at: valueAt, end: bytes.length(of: line), obsText: AllowObsText),
        Err(_) => 0,
      }
    } else {
      produce 0
    },
  }
}

/// 1 when every byte in [at, end) is an RFC 9110 tchar, otherwise 0.
function tokenBytes(line: Bytes, at: Int, end: Int): Int {
  if (at >= end) { return 1 }
  let byte = byteAt(contents: line, at: at)
  let token = (byte >= 97 && byte <= 122) || (byte >= 65 && byte <= 90)
    || (byte >= 48 && byte <= 57)
    || byte == 33 || byte == 35 || byte == 36 || byte == 37 || byte == 38
    || byte == 39 || byte == 42 || byte == 43 || byte == 45 || byte == 46
    || byte == 94 || byte == 95 || byte == 96 || byte == 124 || byte == 126
  if (!token) { return 0 }
  return match at + 1 | Ok(next) => tokenBytes(line: line, at: next, end: end) | Err(_) => 0
}

type ObsText =
  | AllowObsText
  | AsciiText

/// 1 when every byte in [at, end) is HTAB, SP or visible ASCII (and, with
/// `obsText`, a byte of 0x80 or above), otherwise 0.
function fieldBytes(line: Bytes, at: Int, end: Int, obsText: ObsText): Int {
  if (at >= end) { return 1 }
  let byte = byteAt(contents: line, at: at)
  let allowed = byte == 9 || (byte >= 32 && byte <= 126) || (obsText == AllowObsText && byte >= 128)
  if (!allowed) { return 0 }
  return match at + 1 | Ok(next) => fieldBytes(line: line, at: next, end: end, obsText: obsText) | Err(_) => 0
}

function byteAt(contents: Bytes, at: Int): Int {
  return match bytes.readU8(of: contents, at: at) {
    Err(_) => -1,
    Ok(value) => value,
  }
}

function failTransfer(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  error: TransferError,
): =NextStep {
  let TransferState(=task, input, events, output, failure, started) = transfer
  let =rebuilt = TransferState(
    task: task, input: input, events: events, output: output,
    failureResponse: failure, progress: started,
  )
  return if (started == ResponsePending && bytes.length(of: failure) > 0) {
    produce queueTransferOutput(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: rebuilt,
      contents: failure,
      progress: ResponsePending,
      after: FailTransferOutput(error: error),
      timeout: net.waitTimeoutClamped(milliseconds: 30000),
    )
  } else {
    produce finishTransferFailure(
      reactor: reactor, listener: listener, clients: clients,
      connection: connection, transfer: rebuilt, error: error,
    )
  }
}

function failTransferImmediately(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  error: TransferError,
): =NextStep {
  return finishTransferFailure(
    reactor: reactor, listener: listener, clients: clients,
    connection: connection, transfer: transfer, error: error,
  )
}

function finishTransferFailure(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  transfer: =TransferState,
  error: TransferError,
): =NextStep {
  let TransferState(=task, input, events, _, _, _) = transfer
  let reported = match transferKernel.cancel(task: task) {
    KernelCancelled => error,
    KernelCancelFailed(message) => TransferError(message: error.message + "; kernel cancel failed: " + message),
  }
  let =afterChannels = closeTransferChannels(
    reactor: reactor, input: input, events: events,
  )
  let ClosedTracking(=afterConnection, =remaining) = closeTracking(
    reactor: afterChannels, clients: clients, connection: connection,
  )
  return EventReady(
    server: Server(
      reactor: afterConnection,
      listener: listener,
      clients: remaining,
    ),
    event: HttpTransferFailed(connection: connection, error: reported),
  )
}

function discardTransfer(reactor: =Reactor, transfer: =TransferState): =Reactor {
  let TransferState(=task, input, events, _, _, _) = transfer
  abandonTransfer(task: task)
  return closeTransferChannels(reactor: reactor, input: input, events: events)
}

function closeTransferChannels(
  reactor: =Reactor,
  input: TransferInput,
  events: TransferEvents,
): =Reactor {
  let =afterBody = match transferInputChannel(input: input) {
    None => reactor,
    Some(channel) => match net.closeWriteChannel(
      reactor: reactor, channel: channel,
    ) {
      RegistrationClosed(=next) | RegistrationCloseFailed(=next, _) => next,
    },
  }
  let TransferEvents(eventChannel, _) = events
  return match net.closeReadChannel(
    reactor: afterBody, channel: eventChannel,
  ) {
    RegistrationClosed(=next) | RegistrationCloseFailed(=next, _) => next,
  }
}

function acceptOne(server: =Server, timeout: WaitTimeout): =NextStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match net.accept(reactor: reactor, listener: listener) {
    AcceptWouldBlock(=afterAccept) => next(
      server: Server(reactor: afterAccept, listener: listener, clients: clients),
      timeout: timeout,
    ),
    AcceptFailed(=next, error) => ServerFailed(
      server: Server(reactor: next, listener: listener, clients: clients),
      error: NetworkError(error: error),
    ),
    Accepted(=next, connection) => EventReady(
      server: Server(
        reactor: next,
        listener: listener,
        clients: putClient(
          clients: clients, connection: connection,
          state: ReadingHttp(buffer: bytes.empty),
        ),
      ),
      event: ClientConnected(connection: connection),
    ),
  }
}

function serviceConnection(
  server: =Server,
  connection: Connection,
  readable: Readiness,
  writable: Readiness,
  closed: ClosedState,
  timeout: WaitTimeout,
): =NextStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match takeClient(clients: clients, connection: connection) {
    ClientMissing(=rest) => EventReady(
      server: Server(reactor: reactor, listener: listener, clients: rest),
      event: ForeignNetworkEvent(event: ConnectionReady(
        connection: connection,
        readable: readable,
        writable: writable,
        closed: closed,
      )),
    ),
    ClientTaken(=state, =rest) => if (closed == HungUp) {
      produce match state {
        Transferring(=transfer) => finishTransferFailure(
          reactor: reactor,
          listener: listener,
          clients: rest,
          connection: connection,
          transfer: transfer,
          error: TransferError(message: "client disconnected during HTTPS transfer"),
        ),
        =other => {
          dropClientState(state: other)
          produce closeForEvent(
            reactor: reactor, listener: listener, clients: rest,
            connection: connection,
          )
        },
      }
    } else {
      produce match state {
        ReadingHttp(buffer) => if (readable == IsReady) {
          produce readHttp(
            reactor: reactor,
            listener: listener,
            clients: rest,
            connection: connection,
            buffer: buffer,
            timeout: timeout,
          )
        } else {
          produce next(
            server: Server(
              reactor: reactor, listener: listener,
              clients: putClient(
                clients: rest, connection: connection,
                state: ReadingHttp(buffer: buffer),
              ),
            ),
            timeout: timeout,
          )
        },
        ReadingRaw => if (readable == IsReady) {
          produce readRaw(
            reactor: reactor,
            listener: listener,
            clients: rest,
            connection: connection,
            timeout: timeout,
          )
        } else {
          produce next(
            server: Server(
              reactor: reactor, listener: listener,
              clients: putClient(clients: rest, connection: connection, state: ReadingRaw),
            ),
            timeout: timeout,
          )
        },
        Writing(head, body, offset, resume) => if (writable == IsReady) {
          produce flushWrite(
            reactor: reactor,
            listener: listener,
            clients: rest,
            connection: connection,
            head: head,
            body: body,
            offset: offset,
            resume: resume,
            timeout: timeout,
          )
        } else {
          produce next(
            server: Server(
              reactor: reactor, listener: listener,
              clients: putClient(
                clients: rest, connection: connection,
                state: Writing(head: head, body: body, offset: offset, resume: resume),
              ),
            ),
            timeout: timeout,
          )
        },
        AwaitingHttpResponse(buffer, policy, request) => ServerFailed(
          server: Server(
            reactor: reactor, listener: listener,
            clients: putClient(
              clients: rest, connection: connection,
              state: AwaitingHttpResponse(buffer: buffer, policy: policy, request: request),
            ),
          ),
          error: InvalidServerState(message: "paused HTTP connection produced readiness"),
        ),
        ReadingBody(reader, ready, line, policy) => if (bytes.length(of: ready) > 0) {
          produce deliverBodyChunk(
            reactor: reactor, listener: listener, clients: rest, connection: connection,
            chunk: ready,
            state: ReadingBody(reader: reader, ready: bytes.empty, line: line, policy: policy),
            undelivered: ReadingBody(reader: reader, ready: ready, line: line, policy: policy),
            interest: Readable,
          )
        } else if (readable == IsReady) {
          produce readBody(
            reactor: reactor, listener: listener, clients: rest, connection: connection,
            reader: reader, line: line, policy: policy, timeout: timeout,
          )
        } else {
          produce next(
            server: Server(
              reactor: reactor, listener: listener,
              clients: putClient(
                clients: rest, connection: connection,
                state: ReadingBody(reader: reader, ready: ready, line: line, policy: policy),
              ),
            ),
            timeout: timeout,
          )
        },
        BodyFinished(ready, remaining, line, policy) => if (bytes.length(of: ready) > 0) {
          produce deliverBodyChunk(
            reactor: reactor, listener: listener, clients: rest, connection: connection,
            chunk: ready,
            state: BodyFinished(ready: bytes.empty, rest: remaining, line: line, policy: policy),
            undelivered: BodyFinished(ready: ready, rest: remaining, line: line, policy: policy),
            interest: Writable,
          )
        } else {
          produce pauseForHttpEvent(
            reactor: reactor, listener: listener, clients: rest, connection: connection,
            buffer: remaining, policy: policy, request: CompleteRequest(line: line),
            event: HttpBodyEnd(connection: connection),
          )
        },
        StreamingResponse(pending, offset, buffer, policy) => if (
          writable == IsReady && offset < bytes.length(of: pending)
        ) {
          produce flushStreamingResponse(
            reactor: reactor, listener: listener, clients: rest, connection: connection,
            pending: pending, offset: offset, buffer: buffer, policy: policy,
            timeout: timeout,
          )
        } else {
          produce next(
            server: Server(
              reactor: reactor, listener: listener,
              clients: putClient(
                clients: rest, connection: connection,
                state: StreamingResponse(
                  pending: pending, offset: offset, buffer: buffer, policy: policy,
                ),
              ),
            ),
            timeout: timeout,
          )
        },
        Closing => closeForEvent(
          reactor: reactor,
          listener: listener,
          clients: rest,
          connection: connection,
        ),
        Transferring(=transfer) => {
          let TransferState(=task, input, events, output, failure, started) = transfer
          let hasOutput = match output | TransferOutputWriting(_, _, _) => true | TransferOutputIdle => false
          let needsInput = match input | FixedTransferWaiting(_, _) | ChunkedTransferWaiting(_, _) => true | _ => false
          let =rebuilt = TransferState(
            task: task, input: input, events: events, output: output,
            failureResponse: failure, progress: started,
          )
          produce if (writable == IsReady && hasOutput) {
            produce writeTransferOutput(
              reactor: reactor, listener: listener, clients: rest,
              connection: connection, transfer: rebuilt, timeout: timeout,
            )
          } else if (readable == IsReady && needsInput) {
            produce readTransferInput(
              reactor: reactor, listener: listener, clients: rest,
              connection: connection, transfer: rebuilt, timeout: timeout,
            )
          } else {
            produce continueTransfer(
              reactor: reactor, listener: listener, clients: rest,
              connection: connection, transfer: rebuilt, timeout: timeout,
            )
          }
        },
      }
    },
  }
}

function readHttp(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  buffer: Bytes,
  timeout: WaitTimeout,
): =NextStep {
  return match net.read(reactor: reactor, connection: connection, maximumBytes: 65536) {
    ReadEnd(=afterRead) => closeForEvent(reactor: afterRead, listener: listener, clients: clients, connection: connection),
    ReadFailed(=afterRead, error) => ServerFailed(
      server: Server(
        reactor: afterRead, listener: listener,
        clients: putClient(
          clients: clients, connection: connection,
          state: ReadingHttp(buffer: buffer),
        ),
      ),
      error: NetworkError(error: error),
    ),
    ReadWouldBlock(=afterRead) => next(
      server: Server(
        reactor: afterRead, listener: listener,
        clients: putClient(
          clients: clients, connection: connection,
          state: ReadingHttp(buffer: buffer),
        ),
      ),
      timeout: timeout,
    ),
    ReadData(=afterRead, chunk) => consumeHttp(
      server: Server(reactor: afterRead, listener: listener, clients: clients),
      connection: connection,
      buffer: bytes.concat(left: buffer, right: chunk),
      timeout: timeout,
    ),
  }
}

function consumeHttp(
  server: =Server,
  connection: Connection,
  buffer: Bytes,
  timeout: WaitTimeout,
): =NextStep {
  let Server(reactor: =reactor, listener: listener, clients: =clients) = server
  return match http.feed(buffer: buffer) {
    NeedMore => next(
      server: Server(
        reactor: reactor,
        listener: listener,
        clients: putClient(
          clients: clients, connection: connection,
          state: ReadingHttp(buffer: buffer),
        ),
      ),
      timeout: timeout,
    ),
    Rejected(error) => pauseForHttpEvent(
      reactor: reactor,
      listener: listener,
      clients: clients,
      connection: connection,
      buffer: bytes.empty,
      policy: Close,
      request: RejectedRequest,
      event: HttpRejected(connection: connection, error: error),
    ),
    RequestReady(request, rest) => match http.connectionPolicy(request: request) {
      Err(error) => pauseForHttpEvent(
        reactor: reactor,
        listener: listener,
        clients: clients,
        connection: connection,
        buffer: bytes.empty,
        policy: Close,
        request: RejectedRequest,
        event: HttpRejected(connection: connection, error: error),
      ),
      Ok(policy) => pauseForHttpEvent(
        reactor: reactor,
        listener: listener,
        clients: clients,
        connection: connection,
        buffer: rest,
        policy: policy,
        request: CompleteRequest(line: RequestLine(method: request.method, version: request.version)),
        event: HttpRequest(connection: connection, request: request),
      ),
    },
    StreamingRequestReady(request, framing, rest) => match http.connectionPolicy(request: request) {
      Err(error) => pauseForHttpEvent(
        reactor: reactor,
        listener: listener,
        clients: clients,
        connection: connection,
        buffer: bytes.empty,
        policy: Close,
        request: RejectedRequest,
        event: HttpRejected(connection: connection, error: error),
      ),
      Ok(policyAfterBody) => pauseForHttpEvent(
        reactor: reactor,
        listener: listener,
        clients: clients,
        connection: connection,
        buffer: rest,
        // Until `beginStreamingBody` consumes the rest of this message,
        // closing is the only framing-safe way to answer it.
        policy: Close,
        request: UnreadBodyRequest(
          line: RequestLine(method: request.method, version: request.version),
          prefix: request.body,
          framing: framing,
          policyAfterBody: policyAfterBody,
        ),
        event: HttpStreamingRequest(
          connection: connection,
          request: request,
          framing: framing,
        ),
      ),
    },
  }
}

function pauseForHttpEvent(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  buffer: Bytes,
  policy: ConnectionPolicy,
  request: AwaitedRequest,
  event: ClientEvent,
): =NextStep {
  return match net.watch(reactor: reactor, connection: connection, interest: Paused) {
    WatchFailed(=next, error) => ServerFailed(
      server: Server(
        reactor: next,
        listener: listener,
        clients: putClient(
          clients: clients, connection: connection,
          state: AwaitingHttpResponse(buffer: buffer, policy: policy, request: request),
        ),
      ),
      error: NetworkError(error: error),
    ),
    Watching(=next) => EventReady(
      server: Server(
        reactor: next,
        listener: listener,
        clients: putClient(
          clients: clients, connection: connection,
          state: AwaitingHttpResponse(buffer: buffer, policy: policy, request: request),
        ),
      ),
      event: event,
    ),
  }
}

function readRaw(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  timeout: WaitTimeout,
): =NextStep {
  return match net.read(reactor: reactor, connection: connection, maximumBytes: 65536) {
    ReadEnd(=next) => closeForEvent(reactor: next, listener: listener, clients: clients, connection: connection),
    ReadWouldBlock(=afterRead) => next(
      server: Server(
        reactor: afterRead, listener: listener,
        clients: putClient(clients: clients, connection: connection, state: ReadingRaw),
      ),
      timeout: timeout,
    ),
    ReadFailed(=next, error) => ServerFailed(
      server: Server(
        reactor: next, listener: listener,
        clients: putClient(clients: clients, connection: connection, state: ReadingRaw),
      ),
      error: NetworkError(error: error),
    ),
    ReadData(=next, contents) => EventReady(
      server: Server(
        reactor: next, listener: listener,
        clients: putClient(clients: clients, connection: connection, state: ReadingRaw),
      ),
      event: RawData(connection: connection, bytes: contents),
    ),
  }
}

function queueWrite(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  head: Bytes,
  body: Bytes,
  resume: ResumeAfterWrite,
  restore: =ClientState,
): =ActionStep {
  return match net.watch(reactor: reactor, connection: connection, interest: Writable) {
    WatchFailed(=next, error) => ActionRejected(
      server: Server(
        reactor: next,
        listener: listener,
        clients: putClient(clients: clients, connection: connection, state: restore),
      ),
      error: NetworkError(error: error),
    ),
    Watching(=next) => {
      dropClientState(state: restore)
      produce ActionAccepted(server: Server(
        reactor: next,
        listener: listener,
        clients: putClient(
          clients: clients, connection: connection,
          state: Writing(head: head, body: body, offset: 0, resume: resume),
        ),
      ))
    },
  }
}

/// Where byte `offset` of `head` then `body` falls in `body`; negative while
/// part of `head` is still unsent.
function bodyPosition(head: Bytes, offset: Int): Int {
  return match offset - bytes.length(of: head) {
    Ok(position) => position,
    Err(_) => offset,
  }
}

function flushWrite(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  head: Bytes,
  body: Bytes,
  offset: Int,
  resume: ResumeAfterWrite,
  timeout: WaitTimeout,
): =NextStep {
  let position = bodyPosition(head: head, offset: offset)
  let =written = if (position < 0) {
    produce net.writePair(
      reactor: reactor,
      connection: connection,
      head: bytes.slice(of: head, from: offset, to: bytes.length(of: head)),
      body: body,
    )
  } else {
    produce net.writeFrom(
      reactor: reactor,
      connection: connection,
      contents: body,
      from: position,
    )
  }
  return match written {
    WriteFailed(=afterWrite, error) => ServerFailed(
      server: Server(
        reactor: afterWrite, listener: listener,
        clients: putClient(
          clients: clients, connection: connection,
          state: Writing(head: head, body: body, offset: offset, resume: resume),
        ),
      ),
      error: NetworkError(error: error),
    ),
    WriteWouldBlock(=afterWrite) => next(
      server: Server(
        reactor: afterWrite, listener: listener,
        clients: putClient(
          clients: clients, connection: connection,
          state: Writing(head: head, body: body, offset: offset, resume: resume),
        ),
      ),
      timeout: timeout,
    ),
    WriteProgress(=afterWrite, count) => match offset + count {
      Err(_) => ServerFailed(
        server: Server(
          reactor: afterWrite,
          listener: listener,
          clients: putClient(
            clients: clients, connection: connection,
            state: Writing(head: head, body: body, offset: offset, resume: resume),
          ),
        ),
        error: InvalidServerState(message: "HTTP write offset overflow"),
      ),
      Ok(nextOffset) => if (
        bodyPosition(head: head, offset: nextOffset) < bytes.length(of: body)
      ) {
          produce next(
            server: Server(
            reactor: afterWrite,
            listener: listener,
            clients: putClient(
              clients: clients, connection: connection,
              state: Writing(head: head, body: body, offset: nextOffset, resume: resume),
            ),
          ),
          timeout: timeout,
        )
      } else {
        produce resumeAfterWrite(
          reactor: afterWrite,
          listener: listener,
          clients: clients,
          connection: connection,
          resume: resume,
          timeout: timeout,
        )
      },
    },
  }
}

function resumeAfterWrite(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  resume: ResumeAfterWrite,
  timeout: WaitTimeout,
): =NextStep {
  return match resume {
    ResumeRaw(buffer) => match net.watch(reactor: reactor, connection: connection, interest: Readable) {
      WatchFailed(=next, error) => ServerFailed(
        server: Server(
          reactor: next,
          listener: listener,
          clients: putClient(clients: clients, connection: connection, state: ReadingRaw),
        ),
        error: NetworkError(error: error),
      ),
      Watching(=next) => if (bytes.length(of: buffer) == 0) {
        produce EventReady(
          server: Server(
            reactor: next,
            listener: listener,
            clients: putClient(clients: clients, connection: connection, state: ReadingRaw),
          ),
          event: RawWriteCompleted(connection: connection),
        )
      } else {
        produce EventReady(
          server: Server(
            reactor: next,
            listener: listener,
            clients: putClient(clients: clients, connection: connection, state: ReadingRaw),
          ),
          event: RawData(connection: connection, bytes: buffer),
        )
      },
    },
    ResumeHttp(_, Close) => closeForEvent(
      reactor: reactor,
      listener: listener,
      clients: clients,
      connection: connection,
    ),
    ResumeHttp(buffer, _) => match net.watch(
      reactor: reactor,
      connection: connection,
      interest: Readable,
    ) {
      WatchFailed(=next, error) => ServerFailed(
        server: Server(
          reactor: next,
          listener: listener,
          clients: putClient(
            clients: clients, connection: connection,
            state: ReadingHttp(buffer: buffer),
          ),
        ),
        error: NetworkError(error: error),
      ),
      Watching(=next) => consumeHttp(
        server: Server(
          reactor: next,
          listener: listener,
          clients: clients,
        ),
        connection: connection,
        buffer: buffer,
        timeout: timeout,
      ),
    },
  }
}

type =ClosedTracking = ClosedTracking(
  reactor: =Reactor,
  clients: =Clients,
)

function closeTracking(
  reactor: =Reactor,
  clients: =Clients,
  connection: Connection,
): =ClosedTracking {
  return match net.closeConnection(reactor: reactor, connection: connection) {
    RegistrationClosed(=next) => ClosedTracking(
      reactor: next,
      clients: clients,
    ),
    RegistrationCloseFailed(=next, _) => ClosedTracking(
      reactor: next,
      clients: putClient(
        clients: clients, connection: connection, state: Closing,
      ),
    ),
  }
}

function closeForEvent(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
): =NextStep {
  return match net.closeConnection(reactor: reactor, connection: connection) {
    RegistrationClosed(=next) => EventReady(
      server: Server(
        reactor: next,
        listener: listener,
        clients: clients,
      ),
      event: ClientClosed(connection: connection),
    ),
    RegistrationCloseFailed(=next, error) => ServerFailed(
      server: Server(
        reactor: next,
        listener: listener,
        clients: putClient(
          clients: clients, connection: connection, state: Closing,
        ),
      ),
      error: NetworkError(error: error),
    ),
  }
}

function readBody(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  reader: BodyReader,
  line: RequestLine,
  policy: ConnectionPolicy,
  timeout: WaitTimeout,
): =NextStep {
  let maximum = match reader {
    FixedBodyReader(remaining) => if (remaining < 65536) { produce remaining } else { produce 65536 },
    ChunkedBodyReader(_) => 65536,
  }
  return match net.read(reactor: reactor, connection: connection, maximumBytes: maximum) {
    ReadEnd(=afterRead) => closeForEvent(
      reactor: afterRead, listener: listener, clients: clients, connection: connection,
    ),
    ReadFailed(=afterRead, error) => ServerFailed(
      server: Server(
        reactor: afterRead, listener: listener,
        clients: putClient(
          clients: clients, connection: connection,
          state: ReadingBody(reader: reader, ready: bytes.empty, line: line, policy: policy),
        ),
      ),
      error: NetworkError(error: error),
    ),
    ReadWouldBlock(=afterRead) => next(
      server: Server(
        reactor: afterRead, listener: listener,
        clients: putClient(
          clients: clients, connection: connection,
          state: ReadingBody(reader: reader, ready: bytes.empty, line: line, policy: policy),
        ),
      ),
      timeout: timeout,
    ),
    ReadData(=afterRead, data) => match decodeBody(reader: reader, input: data) {
      BodyContinues(nextReader, decoded) => {
        let =server = Server(
          reactor: afterRead, listener: listener,
          clients: putClient(
            clients: clients, connection: connection,
            state: ReadingBody(reader: nextReader, ready: bytes.empty, line: line, policy: policy),
          ),
        )
        produce if (bytes.length(of: decoded) == 0) {
          produce next(server: server, timeout: timeout)
        } else {
          produce EventReady(server: server, event: HttpBodyChunk(connection: connection, chunk: decoded))
        }
      },
      BodyComplete(decoded, rest) => if (bytes.length(of: decoded) == 0) {
        produce pauseForHttpEvent(
          reactor: afterRead, listener: listener, clients: clients, connection: connection,
          buffer: rest, policy: policy, request: CompleteRequest(line: line),
          event: HttpBodyEnd(connection: connection),
        )
      } else {
        produce deliverBodyChunk(
          reactor: afterRead, listener: listener, clients: clients, connection: connection,
          chunk: decoded,
          state: BodyFinished(ready: bytes.empty, rest: rest, line: line, policy: policy),
          undelivered: BodyFinished(ready: decoded, rest: rest, line: line, policy: policy),
          interest: Writable,
        )
      },
      BodyInvalid(error) => pauseForHttpEvent(
        reactor: afterRead, listener: listener, clients: clients, connection: connection,
        buffer: bytes.empty, policy: Close, request: RejectedRequest,
        event: HttpRejected(connection: connection, error: error),
      ),
    },
  }
}

/// Deliver decoded body bytes and move to `state` under `interest`. A
/// writable interest makes the next wait return at once, so a pending
/// `HttpBodyEnd` is delivered without further input from the client. If the
/// interest cannot be changed, the connection keeps `undelivered`, which
/// still holds the chunk.
function deliverBodyChunk(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  chunk: Bytes,
  state: =ClientState,
  undelivered: =ClientState,
  interest: Watch,
): =NextStep {
  return match net.watch(reactor: reactor, connection: connection, interest: interest) {
    WatchFailed(=next, error) => {
      dropClientState(state: state)
      produce ServerFailed(
        server: Server(
          reactor: next,
          listener: listener,
          clients: putClient(clients: clients, connection: connection, state: undelivered),
        ),
        error: NetworkError(error: error),
      )
    },
    Watching(=next) => {
      dropClientState(state: undelivered)
      produce EventReady(
        server: Server(
          reactor: next,
          listener: listener,
          clients: putClient(clients: clients, connection: connection, state: state),
        ),
        event: HttpBodyChunk(connection: connection, chunk: chunk),
      )
    },
  }
}

function flushStreamingResponse(
  reactor: =Reactor,
  listener: Listener,
  clients: =Clients,
  connection: Connection,
  pending: Bytes,
  offset: Int,
  buffer: Bytes,
  policy: ConnectionPolicy,
  timeout: WaitTimeout,
): =NextStep {
  return match net.writeFrom(
    reactor: reactor,
    connection: connection,
    contents: pending,
    from: offset,
  ) {
    WriteFailed(=afterWrite, error) => ServerFailed(
      server: Server(
        reactor: afterWrite, listener: listener,
        clients: putClient(
          clients: clients, connection: connection,
          state: StreamingResponse(pending: pending, offset: offset, buffer: buffer, policy: policy),
        ),
      ),
      error: NetworkError(error: error),
    ),
    WriteWouldBlock(=afterWrite) => next(
      server: Server(
        reactor: afterWrite, listener: listener,
        clients: putClient(
          clients: clients, connection: connection,
          state: StreamingResponse(pending: pending, offset: offset, buffer: buffer, policy: policy),
        ),
      ),
      timeout: timeout,
    ),
    WriteProgress(=afterWrite, count) => match offset + count {
      Err(_) => ServerFailed(
        server: Server(
          reactor: afterWrite, listener: listener,
          clients: putClient(
            clients: clients, connection: connection,
            state: StreamingResponse(pending: pending, offset: offset, buffer: buffer, policy: policy),
          ),
        ),
        error: InvalidServerState(message: "HTTP write offset overflow"),
      ),
      Ok(nextOffset) => if (nextOffset < bytes.length(of: pending)) {
        produce next(
          server: Server(
            reactor: afterWrite, listener: listener,
            clients: putClient(
              clients: clients, connection: connection,
              state: StreamingResponse(
                pending: pending, offset: nextOffset, buffer: buffer, policy: policy,
              ),
            ),
          ),
          timeout: timeout,
        )
      } else {
        produce match net.watch(reactor: afterWrite, connection: connection, interest: Paused) {
          // A drained stream left watching for writability would spin, so a
          // connection whose interest cannot be paused is closed.
          WatchFailed(=afterWatch, error) => {
            let ClosedTracking(=afterClose, =remaining) = closeTracking(
              reactor: afterWatch, clients: clients, connection: connection,
            )
            produce ServerFailed(
              server: Server(reactor: afterClose, listener: listener, clients: remaining),
              error: NetworkError(error: error),
            )
          },
          Watching(=afterWatch) => EventReady(
            server: Server(
              reactor: afterWatch, listener: listener,
              clients: putClient(
                clients: clients, connection: connection,
                state: StreamingResponse(pending: bytes.empty, offset: 0, buffer: buffer, policy: policy),
              ),
            ),
            event: HttpResponseDrained(connection: connection),
          ),
        }
      },
    },
  }
}
