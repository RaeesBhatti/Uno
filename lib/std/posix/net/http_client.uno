// posix:net/http_client — bounded asynchronous HTTPS over the shared reactor.
// A native worker owns DNS, OpenSSL 3 TLS verification, and HTTP/1.1 framing;
// completion is delivered through a generation-checked reactor registration.
// Certificate and hostname verification are mandatory. Deployments using a
// private PKI may explicitly set UNO_TLS_CA_BUNDLE to a PEM trust bundle;
// otherwise the host system roots are used.
//
// `ConnectionPool` is a separate, blocking HTTP/1.1 client written over
// posix:net and posix:net/tls. It keeps connections alive between requests and
// takes its trust bundle only from `poolConfig`. It parses responses here, but
// uno:http/client_protocol decides what they mean: body framing, connection
// reuse and retries.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:http" as http
import { type Header, type HttpError, HttpError } from "uno:http"
import "uno:http/client_protocol" as protocol
import {
  type HttpMethod,
  type StatusClass,
  type LengthKind,
  type HeaderEvent,
  type RejectReason,
  type PoolReuse,
  type BodyFraming,
  type FailurePoint,
  type RetryBudget,
  MethodGet,
  MethodHead,
  MethodPost,
  MethodPut,
  MethodPatch,
  MethodDelete,
  MethodOptions,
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
  OtherFinal,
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
  InvalidContentLength,
  ConflictingContentLength,
  UnsupportedTransferCoding,
  RepeatedTransferCoding,
  ConflictingFraming,
  CodingBeforeHttp11,
  UnrequestedProtocolSwitch,
  Reusable,
  MustClose,
  NoBody,
  FixedLength,
  Chunked,
  CloseDelimited,
  InterimResponse,
  FinalResponse,
  RejectedResponse,
  UploadComplete,
  TransportClean,
  TransportDirty,
  BeforeResponse,
  DuringResponse,
  BudgetRemaining,
  BudgetExhausted,
  RetryOnNew,
  NoRetry,
} from "uno:http/client_protocol"
import "uno:int"
import "uno:list" as list
import "uno:string"
import "uno:url" as urlSyntax
import { type Url } from "uno:url"
import "posix:clock" as clock
import "posix:env" as env
import "posix:internal/http_transfer_worker" as transferKernel
import {
  type Config,
  type =TransferTask,
  Config,
  DecodeResponse,
  KernelStarted,
  KernelStartFailed,
  KernelFinished,
  KernelFinishFailed,
  KernelCancelled,
  KernelCancelFailed,
} from "posix:internal/http_transfer_worker"
import "posix:net" as net
import {
  type =Reactor,
  type Connection,
  type WaitTimeout,
  type Event,
  Readable,
  Writable,
  type ReadChannel,
  type WriteChannel,
  ReadChannelReady,
  WriteChannelReady,
  WriteChannelAdopted,
  WriteChannelAdoptFailed,
  ReadChannelAdopted,
  ReadChannelAdoptFailed,
  ChannelReadData,
  ChannelReadEnd,
  ChannelReadWouldBlock,
  ChannelReadFailed,
  ChannelWriteProgress,
  ChannelWriteWouldBlock,
  ChannelWriteFailed,
  RegistrationClosed,
  RegistrationCloseFailed,
  Watching,
  WatchFailed,
  WatchActive,
} from "posix:net"
import "posix:net/tcp" as tcp
import { SocketDetached } from "posix:net/tcp"
import "posix:io/fd" as stream
import {
  type =ReadStream,
  type =WriteStream,
  StreamWriteProgress,
  StreamWriteWouldBlock,
  StreamWriteFailed,
  StreamClosed,
  StreamCloseFailed,
} from "posix:io/fd"
import "posix:net/tls" as tls
import {
  type =ClientContext,
  type =TlsStream,
  ClientContextConnected,
  ClientContextConnectFailed,
  ClosedWithContext,
  TlsClosed,
  TlsData,
  TlsEnd,
  TlsReadFailed,
  TlsWritten,
  TlsWriteFailed,
  TlsIdle,
  TlsNotIdle,
} from "posix:net/tls"

export type Method =
  | HttpGet
  | HttpPost
  | HttpPut
  | HttpPatch
  | HttpDelete

export type ClientHeader = ClientHeader(private name: String, private value: String)

/// Explicit HTTP CONNECT proxy configuration. Proxy headers are sent only to
/// the proxy during tunnel establishment; they are never forwarded to the
/// HTTPS origin. TLS verification remains against the origin URL.
export type ConnectProxy = ConnectProxy(
  private url: String,
  private headerBlock: String,
)

export type ClientRequest = ClientRequest(
  private method: String,
  private url: String,
  private headerBlock: String,
  private body: Bytes,
  private timeoutMilliseconds: Int,
  private maximumResponseBytes: Int,
  private maximumRedirects: Int,
  private proxyUrl: String,
  private proxyHeaderBlock: String,
)

export type ClientResponse = ClientResponse(
  status: Int,
  headerBlock: String,
  body: Bytes,
)

export type HttpClientError = HttpClientError(message: String)

type RequestBody =
  | RequestBodyClosed
  | RequestBodyWriting(channel: WriteChannel, contents: Bytes, offset: Int)

type ResponseState =
  | AwaitingResponseHead
  | ReceivingResponse(
    status: Int,
    headerBlock: String,
    reversedBody: List<Bytes>,
    bodyBytes: Int,
  )

export type =Task = Task(
  private kernel: =TransferTask,
  private body: RequestBody,
  private events: ReadChannel,
  private eventBuffer: Bytes,
  private response: ResponseState,
  private requestBodyBytes: Int,
  private maximumResponseBytes: Int,
)

export type =StartStep =
  | RequestStarted(reactor: =Reactor, task: =Task)
  | RequestStartFailed(reactor: =Reactor, error: HttpClientError)

export type =PollStep =
  | RequestPending(reactor: =Reactor, task: =Task)
  | RequestCompleted(reactor: =Reactor, response: ClientResponse)
  | RequestFailed(reactor: =Reactor, error: HttpClientError)

export type =CancelStep =
  | RequestCancelled(reactor: =Reactor)
  | RequestCancelFailed(reactor: =Reactor, error: HttpClientError)

export function header(name: String, value: String): Result<ClientHeader, HttpClientError> {
  return if (name == "" || string.length(of: name) > 256) {
    produce invalid(message: "header name must contain 1..256 characters")
  } else if (string.length(of: value) > 8192) {
    produce invalid(message: "header value exceeds 8192 characters")
  } else if (containsLineBreak(text: name, at: 0) == 1 ||
    containsLineBreak(text: value, at: 0) == 1) {
    produce invalid(message: "header name and value must not contain line breaks")
  } else {
    produce Ok(ClientHeader(name: name, value: value))
  }
}

/// A bounded HTTPS request for `start` or `startStream`. A 303, or a 301 or 302
/// after POST, is followed with GET, without the body and the `Content-*` headers
/// that describe it. Any other redirect repeats the method and body, so a request
/// with a body and `maximumRedirects` above 0 keeps a second copy of that body
/// while it runs.
export function request(
  method: Method,
  url: String,
  headers: List<ClientHeader>,
  body: Bytes,
  timeoutMilliseconds: Int,
  maximumResponseBytes: Int,
  maximumRedirects: Int,
): Result<ClientRequest, HttpClientError> {
  return buildRequest(
    method: method,
    url: url,
    headers: headers,
    body: body,
    timeoutMilliseconds: timeoutMilliseconds,
    maximumResponseBytes: maximumResponseBytes,
    maximumRedirects: maximumRedirects,
    proxyUrl: "",
    proxyHeaderBlock: "",
  )
}

/// Construct a CONNECT proxy whose URL and authentication/identity headers
/// are supplied explicitly. This is suitable for policy-enforcing egress
/// dispatchers; it does not read proxy environment variables and has no
/// implicit credentials.
export function connectProxy(
  url: String,
  headers: List<ClientHeader>,
): Result<ConnectProxy, HttpClientError> {
  let length = string.length(of: url)
  let validScheme = (length >= 8 && string.slice(of: url, from: 0, to: 7) == "http://") ||
    (length >= 9 && string.slice(of: url, from: 0, to: 8) == "https://")
  if (!validScheme || length > 8192) {
    return invalid(message: "CONNECT proxy URL must be an http(s) URL of at most 8192 characters")
  }
  let headerBlock = try serializeHeaders(headers: headers, acc: "", size: 0)
  return Ok(ConnectProxy(url: url, headerBlock: headerBlock))
}

/// Build a bounded HTTPS request tunneled through an explicit CONNECT proxy.
/// The origin request headers and CONNECT proxy headers are distinct types at
/// this boundary so secrets cannot accidentally cross between them.
export function requestViaConnectProxy(
  method: Method,
  url: String,
  headers: List<ClientHeader>,
  body: Bytes,
  timeoutMilliseconds: Int,
  maximumResponseBytes: Int,
  maximumRedirects: Int,
  proxy: ConnectProxy,
): Result<ClientRequest, HttpClientError> {
  let ConnectProxy(proxyUrl, proxyHeaderBlock) = proxy
  return buildRequest(
    method: method,
    url: url,
    headers: headers,
    body: body,
    timeoutMilliseconds: timeoutMilliseconds,
    maximumResponseBytes: maximumResponseBytes,
    maximumRedirects: maximumRedirects,
    proxyUrl: proxyUrl,
    proxyHeaderBlock: proxyHeaderBlock,
  )
}

function buildRequest(
  method: Method,
  url: String,
  headers: List<ClientHeader>,
  body: Bytes,
  timeoutMilliseconds: Int,
  maximumResponseBytes: Int,
  maximumRedirects: Int,
  proxyUrl: String,
  proxyHeaderBlock: String,
): Result<ClientRequest, HttpClientError> {
  if (string.length(of: url) < 9 || string.length(of: url) > 8192 ||
    string.slice(of: url, from: 0, to: 8) != "https://") {
    return invalid(message: "URL must be an https:// URL of at most 8192 characters")
  }
  try validateLimits(
    body: body,
    timeoutMilliseconds: timeoutMilliseconds,
    maximumResponseBytes: maximumResponseBytes,
  )
  if (maximumRedirects < 0 || maximumRedirects > 10) {
    return invalid(message: "maximumRedirects must be between 0 and 10")
  }
  let headerBlock = try serializeHeaders(headers: headers, acc: "", size: 0)
  return Ok(ClientRequest(
    method: methodName(method: method),
    url: url,
    headerBlock: headerBlock,
    body: body,
    timeoutMilliseconds: timeoutMilliseconds,
    maximumResponseBytes: maximumResponseBytes,
    maximumRedirects: maximumRedirects,
    proxyUrl: proxyUrl,
    proxyHeaderBlock: proxyHeaderBlock,
  ))
}

function validateLimits(
  body: Bytes,
  timeoutMilliseconds: Int,
  maximumResponseBytes: Int,
): Result<void, HttpClientError> {
  // Long-running coding-model turns can legitimately take several minutes.
  // Ten minutes covers slow model responses while remaining finite,
  // cancellable through the reactor, and far below an unbounded socket wait.
  if (timeoutMilliseconds < 1 || timeoutMilliseconds > 600000) {
    return invalid(message: "timeoutMilliseconds must be between 1 and 600000")
  }
  if (maximumResponseBytes < 1 || maximumResponseBytes > 67108864) {
    return invalid(message: "maximumResponseBytes must be between 1 and 67108864")
  }
  if (bytes.length(of: body) > 67108864) {
    return invalid(message: "request body exceeds 67108864 bytes")
  }
  return Ok(void)
}

export function start(reactor: =Reactor, request: ClientRequest): =StartStep {
  return match env.get(name: "UNO_TLS_CA_BUNDLE") {
    Err(error) => RequestStartFailed(reactor: reactor, error: HttpClientError(message: error.message)),
    Ok(None) => startTrusting(reactor: reactor, request: request, caBundle: ""),
    Ok(Some(path)) => startTrusting(reactor: reactor, request: request, caBundle: path),
  }
}

/// `caBundle` is the path of the trusted certificates, or "" for the system's.
function startTrusting(reactor: =Reactor, request: ClientRequest, caBundle: String): =StartStep {
  let ClientRequest(
    method, url, headerBlock, body, timeoutMilliseconds, maximumResponseBytes,
    maximumRedirects, proxyUrl, proxyHeaderBlock,
  ) = request
  let requestBytes = bytes.length(of: body)
  return match transferKernel.start(config: Config(
    method: method,
    url: url,
    headerBlock: headerBlock,
    contentLength: requestBytes,
    timeoutMilliseconds: timeoutMilliseconds,
    maximumRequestBytes: if (requestBytes == 0) { produce 1 } else { produce requestBytes },
    maximumResponseBytes: maximumResponseBytes,
    maximumResponseHeaderBytes: 262144,
    maximumRedirects: maximumRedirects,
    decoding: DecodeResponse,
    proxyUrl: proxyUrl,
    proxyHeaderBlock: proxyHeaderBlock,
    userAgent: "Uno/1 native-http-client",
    caBundle: caBundle,
  )) {
    KernelStartFailed(message) => RequestStartFailed(
      reactor: reactor,
      error: HttpClientError(message: message),
    ),
    KernelStarted(=kernel, =bodyStream, =eventStream) => prepareClientBody(
      reactor: reactor,
      kernel: kernel,
      bodyStream: bodyStream,
      eventStream: eventStream,
      contents: body,
      requestBytes: requestBytes,
      maximumResponseBytes: maximumResponseBytes,
    ),
  }
}

export function poll(reactor: =Reactor, task: =Task, event: Event): =PollStep {
  let Task(
    =kernel, body, events, eventBuffer, response,
    requestBodyBytes, maximumResponseBytes,
  ) = task
  return match event {
    WriteChannelReady(ready, _) => match body {
      RequestBodyClosed => pending(
        reactor: reactor, kernel: kernel, body: RequestBodyClosed,
        events: events, eventBuffer: eventBuffer, response: response,
        requestBodyBytes: requestBodyBytes,
        maximumResponseBytes: maximumResponseBytes,
      ),
      RequestBodyWriting(channel, contents, offset) => if (channel == ready) {
        produce writeRequestBody(
          reactor: reactor, kernel: kernel, channel: channel,
          contents: contents, offset: offset, events: events,
          eventBuffer: eventBuffer, response: response,
          requestBodyBytes: requestBodyBytes,
          maximumResponseBytes: maximumResponseBytes,
        )
      } else {
        produce pending(
          reactor: reactor, kernel: kernel,
          body: RequestBodyWriting(channel: channel, contents: contents, offset: offset),
          events: events, eventBuffer: eventBuffer, response: response,
          requestBodyBytes: requestBodyBytes,
          maximumResponseBytes: maximumResponseBytes,
        )
      },
    },
    ReadChannelReady(ready, _) => if (ready == events) {
      produce readResponseEvents(
        reactor: reactor, kernel: kernel, body: body, events: events,
        eventBuffer: eventBuffer, response: response,
        requestBodyBytes: requestBodyBytes,
        maximumResponseBytes: maximumResponseBytes,
      )
    } else {
      produce pending(
        reactor: reactor, kernel: kernel, body: body, events: events,
        eventBuffer: eventBuffer, response: response,
        requestBodyBytes: requestBodyBytes,
        maximumResponseBytes: maximumResponseBytes,
      )
    },
    _ => pending(
      reactor: reactor, kernel: kernel, body: body, events: events,
      eventBuffer: eventBuffer, response: response,
      requestBodyBytes: requestBodyBytes,
      maximumResponseBytes: maximumResponseBytes,
    ),
  }
}

export function cancel(reactor: =Reactor, task: =Task): =CancelStep {
  let Task(=kernel, body, events, _, _, _, _) = task
  let kernelError = match transferKernel.cancel(task: kernel) {
    KernelCancelled => None,
    KernelCancelFailed(message) => Some(message),
  }
  let =closed = closeClientChannels(
    reactor: reactor,
    body: body,
    events: events,
  )
  return match closed {
    ClientChannelsClosed(=next) => match kernelError {
      None => RequestCancelled(reactor: next),
      Some(message) => RequestCancelFailed(
        reactor: next,
        error: HttpClientError(message: message),
      ),
    },
    ClientChannelCloseFailed(=next, closeMessage) => RequestCancelFailed(
      reactor: next,
      error: HttpClientError(message: match kernelError {
        None => closeMessage,
        Some(message) => message + "; " + closeMessage,
      }),
    ),
  }
}

/// A request whose response is delivered incrementally by `pollStream`
/// instead of being collected into one `ClientResponse`.
export type =StreamTask = StreamTask(private task: =Task)

export type =StreamStartStep =
  | StreamStarted(reactor: =Reactor, task: =StreamTask)
  | StreamStartFailed(reactor: =Reactor, error: HttpClientError)

/// Every step other than `StreamPending` may leave further decoded frames
/// buffered in the task: call `pollStream` again (with the same event) until
/// it returns `StreamPending` before waiting on the reactor.
export type =StreamPollStep =
  | StreamPending(reactor: =Reactor, task: =StreamTask)
  | StreamHead(reactor: =Reactor, task: =StreamTask, status: Int, headerBlock: String)
  | StreamBodyChunk(reactor: =Reactor, task: =StreamTask, chunk: Bytes)
  | StreamCompleted(reactor: =Reactor)
  | StreamFailed(reactor: =Reactor, error: HttpClientError)

/// `start` for a streamed response. `maximumResponseBytes` still bounds the
/// total body, which is never held in memory by the stream.
export function startStream(reactor: =Reactor, request: ClientRequest): =StreamStartStep {
  return match start(reactor: reactor, request: request) {
    RequestStarted(=next, =task) => StreamStarted(reactor: next, task: StreamTask(task: task)),
    RequestStartFailed(=next, error) => StreamStartFailed(reactor: next, error: error),
  }
}

/// Advance a streamed request by at most one response frame: the head, one
/// body chunk as the worker delivered it, or the terminal outcome.
export function pollStream(reactor: =Reactor, task: =StreamTask, event: Event): =StreamPollStep {
  let StreamTask(=inner) = task
  let Task(
    =kernel, body, events, eventBuffer, response,
    requestBodyBytes, maximumResponseBytes,
  ) = inner
  let readable = match event {
    ReadChannelReady(ready, _) => ready == events,
    _ => false,
  }
  return match takeResponseFrame(buffer: eventBuffer, maximumResponseBytes: maximumResponseBytes) {
    FrameReady(kind, payload, rest) => streamFrame(
      reactor: reactor, kernel: kernel, body: body, events: events,
      kind: kind, payload: payload, rest: rest, response: response,
      requestBodyBytes: requestBodyBytes,
      maximumResponseBytes: maximumResponseBytes,
    ),
    FrameInvalid(message) => streamOutcome(step: abortRequest(
      reactor: reactor, kernel: kernel, body: body, events: events,
      message: message,
    )),
    FrameIncomplete => if (readable) {
      produce readStreamEvents(
        reactor: reactor, kernel: kernel, body: body, events: events,
        eventBuffer: eventBuffer, response: response,
        requestBodyBytes: requestBodyBytes,
        maximumResponseBytes: maximumResponseBytes,
      )
    } else {
      produce streamOutcome(step: poll(
        reactor: reactor,
        task: Task(
          kernel: kernel, body: body, events: events,
          eventBuffer: eventBuffer, response: response,
          requestBodyBytes: requestBodyBytes,
          maximumResponseBytes: maximumResponseBytes,
        ),
        event: event,
      ))
    },
  }
}

/// Cancel a streamed request at any point, including mid-body.
export function cancelStream(reactor: =Reactor, task: =StreamTask): =CancelStep {
  let StreamTask(=inner) = task
  return cancel(reactor: reactor, task: inner)
}

function streamOutcome(step: =PollStep): =StreamPollStep {
  return match step {
    RequestPending(=next, =task) => StreamPending(reactor: next, task: StreamTask(task: task)),
    // The response body was delivered by StreamBodyChunk steps; the
    // completed response carries only the validated head and counters.
    RequestCompleted(=next, _) => StreamCompleted(reactor: next),
    RequestFailed(=next, error) => StreamFailed(reactor: next, error: error),
  }
}

function readStreamEvents(
  reactor: =Reactor,
  kernel: =TransferTask,
  body: RequestBody,
  events: ReadChannel,
  eventBuffer: Bytes,
  response: ResponseState,
  requestBodyBytes: Int,
  maximumResponseBytes: Int,
): =StreamPollStep {
  return match net.readChannel(reactor: reactor, channel: events, maximumBytes: 65536) {
    ChannelReadWouldBlock(=next) => streamOutcome(step: pending(
      reactor: next, kernel: kernel, body: body, events: events,
      eventBuffer: eventBuffer, response: response,
      requestBodyBytes: requestBodyBytes,
      maximumResponseBytes: maximumResponseBytes,
    )),
    ChannelReadEnd(=next) => streamOutcome(step: abortRequest(
      reactor: next, kernel: kernel, body: body, events: events,
      message: "native HTTPS response event stream ended without completion",
    )),
    ChannelReadFailed(=next, error) => streamOutcome(step: abortRequest(
      reactor: next, kernel: kernel, body: body, events: events,
      message: "cannot read native HTTPS response events: " + inspect(error),
    )),
    ChannelReadData(=next, chunk) => {
      let buffer = bytes.concat(left: eventBuffer, right: chunk)
      produce match takeResponseFrame(buffer: buffer, maximumResponseBytes: maximumResponseBytes) {
        FrameReady(kind, payload, rest) => streamFrame(
          reactor: next, kernel: kernel, body: body, events: events,
          kind: kind, payload: payload, rest: rest, response: response,
          requestBodyBytes: requestBodyBytes,
          maximumResponseBytes: maximumResponseBytes,
        ),
        FrameInvalid(message) => streamOutcome(step: abortRequest(
          reactor: next, kernel: kernel, body: body, events: events,
          message: message,
        )),
        FrameIncomplete => streamOutcome(step: pending(
          reactor: next, kernel: kernel, body: body, events: events,
          eventBuffer: buffer, response: response,
          requestBodyBytes: requestBodyBytes,
          maximumResponseBytes: maximumResponseBytes,
        )),
      }
    },
  }
}

// Body frames only advance `bodyBytes`; `reversedBody` stays empty, so the
// completion check of `consumeResponseDone` validates the streamed total.
function streamFrame(
  reactor: =Reactor,
  kernel: =TransferTask,
  body: RequestBody,
  events: ReadChannel,
  kind: Int,
  payload: Bytes,
  rest: Bytes,
  response: ResponseState,
  requestBodyBytes: Int,
  maximumResponseBytes: Int,
): =StreamPollStep {
  if (kind == 1) {
    return match response {
      ReceivingResponse(_, _, _, _) => streamOutcome(step: abortRequest(
        reactor: reactor, kernel: kernel, body: body, events: events,
        message: "native HTTPS transfer emitted a duplicate response head",
      )),
      AwaitingResponseHead => match parseResponseHead(payload: payload) {
        Err(error) => streamOutcome(step: abortRequest(
          reactor: reactor, kernel: kernel, body: body, events: events,
          message: error.message,
        )),
        Ok(ResponseHead(status, headerBlock)) => StreamHead(
          reactor: reactor,
          task: StreamTask(task: Task(
            kernel: kernel, body: body, events: events, eventBuffer: rest,
            response: ReceivingResponse(
              status: status, headerBlock: headerBlock, reversedBody: [], bodyBytes: 0,
            ),
            requestBodyBytes: requestBodyBytes,
            maximumResponseBytes: maximumResponseBytes,
          )),
          status: status,
          headerBlock: headerBlock,
        ),
      },
    }
  }
  if (kind == 2) {
    return match response {
      AwaitingResponseHead => streamOutcome(step: abortRequest(
        reactor: reactor, kernel: kernel, body: body, events: events,
        message: "native HTTPS response body preceded its response head",
      )),
      ReceivingResponse(status, headerBlock, reversedBody, bodyBytes) => match
        bodyBytes + bytes.length(of: payload) {
        Err(_) => streamOutcome(step: abortRequest(
          reactor: reactor, kernel: kernel, body: body, events: events,
          message: "HTTPS response body size overflow",
        )),
        Ok(nextBytes) => if (nextBytes > maximumResponseBytes) {
          produce streamOutcome(step: abortRequest(
            reactor: reactor, kernel: kernel, body: body, events: events,
            message: "HTTPS response body exceeded configured bound",
          ))
        } else {
          produce StreamBodyChunk(
            reactor: reactor,
            task: StreamTask(task: Task(
              kernel: kernel, body: body, events: events, eventBuffer: rest,
              response: ReceivingResponse(
                status: status, headerBlock: headerBlock,
                reversedBody: reversedBody, bodyBytes: nextBytes,
              ),
              requestBodyBytes: requestBodyBytes,
              maximumResponseBytes: maximumResponseBytes,
            )),
            chunk: payload,
          )
        },
      },
    }
  }
  if (kind == 3) {
    return streamOutcome(step: consumeResponseDone(
      reactor: reactor, kernel: kernel, body: body, events: events,
      payload: payload, response: response,
      requestBodyBytes: requestBodyBytes,
      maximumResponseBytes: maximumResponseBytes,
    ))
  }
  if (kind == 4) {
    return streamOutcome(step: finishRequestFailure(
      reactor: reactor, kernel: kernel, body: body, events: events,
      message: transferKernel.failureMessage(payload: payload),
    ))
  }
  return streamOutcome(step: abortRequest(
    reactor: reactor, kernel: kernel, body: body, events: events,
    message: "unknown native HTTPS response event kind",
  ))
}

type =PreparedBody =
  | PreparedBodyClosed
  | PreparedBodyPending(stream: =WriteStream, offset: Int)
  | PrepareBodyFailed(message: String)

type =ClientChannelsClosed =
  | ClientChannelsClosed(reactor: =Reactor)
  | ClientChannelCloseFailed(reactor: =Reactor, message: String)

function prepareClientBody(
  reactor: =Reactor,
  kernel: =TransferTask,
  bodyStream: =WriteStream,
  eventStream: =ReadStream,
  contents: Bytes,
  requestBytes: Int,
  maximumResponseBytes: Int,
): =StartStep {
  let =prepared = if (requestBytes == 0) {
    produce match stream.close(stream: bodyStream) {
      StreamClosed => PreparedBodyClosed,
      StreamCloseFailed(error) => PrepareBodyFailed(
        message: "cannot close empty HTTPS request body: " + inspect(error),
      ),
    }
  } else {
    // Prime the nonblocking pipe once. Small bodies avoid consuming a second
    // reactor registration; large bodies remain asynchronous after this one
    // bounded write attempt.
    produce match stream.write(stream: bodyStream, contents: contents) {
      StreamWriteFailed(=returned, error) => {
        let closeMessage = match stream.close(stream: returned) {
          StreamClosed => "",
          StreamCloseFailed(closeError) => "; close failed: " + inspect(closeError),
        }
        produce PrepareBodyFailed(
          message: "cannot write HTTPS request body: " + inspect(error) + closeMessage,
        )
      },
      StreamWriteWouldBlock(=returned) => PreparedBodyPending(
        stream: returned,
        offset: 0,
      ),
      StreamWriteProgress(=returned, bytesWritten) => if (
        bytesWritten <= 0 || bytesWritten > requestBytes
      ) {
        let closeMessage = match stream.close(stream: returned) {
          StreamClosed => "",
          StreamCloseFailed(error) => "; close failed: " + inspect(error),
        }
        produce PrepareBodyFailed(
          message: "native request body pipe reported invalid progress" + closeMessage,
        )
      } else if (bytesWritten == requestBytes) {
        produce match stream.close(stream: returned) {
          StreamClosed => PreparedBodyClosed,
          StreamCloseFailed(error) => PrepareBodyFailed(
            message: "cannot finish HTTPS request body: " + inspect(error),
          ),
        }
      } else {
        produce PreparedBodyPending(stream: returned, offset: bytesWritten)
      },
    }
  }
  return match prepared {
    PrepareBodyFailed(message) => {
      let eventClose = match stream.close(stream: eventStream) {
        StreamClosed => "",
        StreamCloseFailed(error) => "; event close failed: " + inspect(error),
      }
      let cancelMessage = match transferKernel.cancel(task: kernel) {
        KernelCancelled => "",
        KernelCancelFailed(error) => "; kernel cancel failed: " + error,
      }
      produce RequestStartFailed(
        reactor: reactor,
        error: HttpClientError(message: message + eventClose + cancelMessage),
      )
    },
    PreparedBodyClosed => adoptClientEvents(
      reactor: reactor, kernel: kernel, body: RequestBodyClosed,
      eventStream: eventStream, requestBodyBytes: requestBytes,
      maximumResponseBytes: maximumResponseBytes,
    ),
    PreparedBodyPending(=pendingStream, offset) => match net.adoptWrite(
      reactor: reactor,
      stream: pendingStream,
    ) {
      WriteChannelAdoptFailed(=next, =returned, error) => {
        let bodyClose = match stream.close(stream: returned) {
          StreamClosed => "",
          StreamCloseFailed(closeError) => "; body close failed: " + inspect(closeError),
        }
        let eventClose = match stream.close(stream: eventStream) {
          StreamClosed => "",
          StreamCloseFailed(closeError) => "; event close failed: " + inspect(closeError),
        }
        let cancelMessage = match transferKernel.cancel(task: kernel) {
          KernelCancelled => "",
          KernelCancelFailed(message) => "; kernel cancel failed: " + message,
        }
        produce RequestStartFailed(
          reactor: next,
          error: HttpClientError(
            message: "cannot register HTTPS request body: " + inspect(error)
              + bodyClose + eventClose + cancelMessage,
          ),
        )
      },
      WriteChannelAdopted(=next, channel) => adoptClientEvents(
        reactor: next,
        kernel: kernel,
        body: RequestBodyWriting(channel: channel, contents: contents, offset: offset),
        eventStream: eventStream,
        requestBodyBytes: requestBytes,
        maximumResponseBytes: maximumResponseBytes,
      ),
    },
  }
}

function adoptClientEvents(
  reactor: =Reactor,
  kernel: =TransferTask,
  body: RequestBody,
  eventStream: =ReadStream,
  requestBodyBytes: Int,
  maximumResponseBytes: Int,
): =StartStep {
  return match net.adoptRead(reactor: reactor, stream: eventStream) {
    ReadChannelAdoptFailed(=next, =returned, error) => {
      let eventClose = match stream.close(stream: returned) {
        StreamClosed => "",
        StreamCloseFailed(closeError) => "; event close failed: " + inspect(closeError),
      }
      let =closed = closeClientBodyChannel(reactor: next, body: body)
      let cancelMessage = match transferKernel.cancel(task: kernel) {
        KernelCancelled => "",
        KernelCancelFailed(message) => "; kernel cancel failed: " + message,
      }
      produce match closed {
        ClientChannelsClosed(=afterClose) => RequestStartFailed(
          reactor: afterClose,
          error: HttpClientError(
            message: "cannot register HTTPS response events: " + inspect(error)
              + eventClose + cancelMessage,
          ),
        ),
        ClientChannelCloseFailed(=afterClose, closeMessage) => RequestStartFailed(
          reactor: afterClose,
          error: HttpClientError(
            message: "cannot register HTTPS response events: " + inspect(error)
              + eventClose + cancelMessage + "; " + closeMessage,
          ),
        ),
      }
    },
    ReadChannelAdopted(=next, events) => enableClientBody(
      reactor: next, kernel: kernel, body: body, events: events,
      requestBodyBytes: requestBodyBytes,
      maximumResponseBytes: maximumResponseBytes,
    ),
  }
}

function enableClientBody(
  reactor: =Reactor,
  kernel: =TransferTask,
  body: RequestBody,
  events: ReadChannel,
  requestBodyBytes: Int,
  maximumResponseBytes: Int,
): =StartStep {
  return match body {
    RequestBodyClosed => RequestStarted(
      reactor: reactor,
      task: Task(
        kernel: kernel, body: RequestBodyClosed, events: events,
        eventBuffer: bytes.empty, response: AwaitingResponseHead,
        requestBodyBytes: requestBodyBytes,
        maximumResponseBytes: maximumResponseBytes,
      ),
    ),
    RequestBodyWriting(channel, contents, offset) => match net.watchWriteChannel(
      reactor: reactor,
      channel: channel,
      watch: WatchActive,
    ) {
      Watching(=next) => RequestStarted(
        reactor: next,
        task: Task(
          kernel: kernel,
          body: RequestBodyWriting(channel: channel, contents: contents, offset: offset),
          events: events, eventBuffer: bytes.empty,
          response: AwaitingResponseHead,
          requestBodyBytes: requestBodyBytes,
          maximumResponseBytes: maximumResponseBytes,
        ),
      ),
      WatchFailed(=next, error) => startCleanupRegistered(
        reactor: next, kernel: kernel,
        body: RequestBodyWriting(channel: channel, contents: contents, offset: offset),
        events: events,
        message: "cannot watch HTTPS request body: " + inspect(error),
      ),
    },
  }
}

function startCleanupRegistered(
  reactor: =Reactor,
  kernel: =TransferTask,
  body: RequestBody,
  events: ReadChannel,
  message: String,
): =StartStep {
  let cancelMessage = match transferKernel.cancel(task: kernel) {
    KernelCancelled => "",
    KernelCancelFailed(error) => "; kernel cancel failed: " + error,
  }
  let =closed = closeClientChannels(reactor: reactor, body: body, events: events)
  return match closed {
    ClientChannelsClosed(=next) => RequestStartFailed(
      reactor: next,
      error: HttpClientError(message: message + cancelMessage),
    ),
    ClientChannelCloseFailed(=next, closeMessage) => RequestStartFailed(
      reactor: next,
      error: HttpClientError(message: message + cancelMessage + "; " + closeMessage),
    ),
  }
}

function pending(
  reactor: =Reactor,
  kernel: =TransferTask,
  body: RequestBody,
  events: ReadChannel,
  eventBuffer: Bytes,
  response: ResponseState,
  requestBodyBytes: Int,
  maximumResponseBytes: Int,
): =PollStep {
  return RequestPending(
    reactor: reactor,
    task: Task(
      kernel: kernel, body: body, events: events,
      eventBuffer: eventBuffer, response: response,
      requestBodyBytes: requestBodyBytes,
      maximumResponseBytes: maximumResponseBytes,
    ),
  )
}

function writeRequestBody(
  reactor: =Reactor,
  kernel: =TransferTask,
  channel: WriteChannel,
  contents: Bytes,
  offset: Int,
  events: ReadChannel,
  eventBuffer: Bytes,
  response: ResponseState,
  requestBodyBytes: Int,
  maximumResponseBytes: Int,
): =PollStep {
  return match net.writeChannel(
    reactor: reactor,
    channel: channel,
    contents: bytes.slice(of: contents, from: offset, to: requestBodyBytes),
  ) {
    ChannelWriteWouldBlock(=next) => pending(
      reactor: next, kernel: kernel,
      body: RequestBodyWriting(channel: channel, contents: contents, offset: offset),
      events: events, eventBuffer: eventBuffer, response: response,
      requestBodyBytes: requestBodyBytes,
      maximumResponseBytes: maximumResponseBytes,
    ),
    // The worker stops reading the body when the origin answers early (for
    // example 413 before consuming the upload) and then closes the pipe. Its
    // terminal event, not this write error, decides the outcome: a worker
    // that still needed the body reports the short upload itself.
    ChannelWriteFailed(=next, _) => match net.closeWriteChannel(reactor: next, channel: channel) {
      RegistrationClosed(=afterClose) => pending(
        reactor: afterClose, kernel: kernel, body: RequestBodyClosed,
        events: events, eventBuffer: eventBuffer, response: response,
        requestBodyBytes: requestBodyBytes,
        maximumResponseBytes: maximumResponseBytes,
      ),
      RegistrationCloseFailed(=afterClose, error) => abortRequest(
        reactor: afterClose, kernel: kernel, body: RequestBodyClosed,
        events: events,
        message: "cannot close HTTPS request body after the transfer stopped reading it: "
          + inspect(error),
      ),
    },
    ChannelWriteProgress(=next, count) => match offset + count {
      Err(_) => abortRequest(
        reactor: next, kernel: kernel,
        body: RequestBodyWriting(channel: channel, contents: contents, offset: offset),
        events: events,
        message: "HTTPS request body offset overflow",
      ),
      Ok(nextOffset) => if (count <= 0 || nextOffset > requestBodyBytes) {
        produce abortRequest(
          reactor: next, kernel: kernel,
          body: RequestBodyWriting(channel: channel, contents: contents, offset: offset),
          events: events,
          message: "native request body channel reported invalid progress",
        )
      } else if (nextOffset == requestBodyBytes) {
        produce match net.closeWriteChannel(reactor: next, channel: channel) {
          RegistrationClosed(=afterClose) => pending(
            reactor: afterClose, kernel: kernel, body: RequestBodyClosed,
            events: events, eventBuffer: eventBuffer, response: response,
            requestBodyBytes: requestBodyBytes,
            maximumResponseBytes: maximumResponseBytes,
          ),
          RegistrationCloseFailed(=afterClose, error) => abortRequest(
            reactor: afterClose, kernel: kernel, body: RequestBodyClosed,
            events: events,
            message: "cannot finish HTTPS request body: " + inspect(error),
          ),
        }
      } else {
        produce pending(
          reactor: next, kernel: kernel,
          body: RequestBodyWriting(
            channel: channel, contents: contents, offset: nextOffset,
          ),
          events: events, eventBuffer: eventBuffer, response: response,
          requestBodyBytes: requestBodyBytes,
          maximumResponseBytes: maximumResponseBytes,
        )
      },
    },
  }
}

function readResponseEvents(
  reactor: =Reactor,
  kernel: =TransferTask,
  body: RequestBody,
  events: ReadChannel,
  eventBuffer: Bytes,
  response: ResponseState,
  requestBodyBytes: Int,
  maximumResponseBytes: Int,
): =PollStep {
  return match net.readChannel(
    reactor: reactor,
    channel: events,
    maximumBytes: 65536,
  ) {
    ChannelReadWouldBlock(=next) => pending(
      reactor: next, kernel: kernel, body: body, events: events,
      eventBuffer: eventBuffer, response: response,
      requestBodyBytes: requestBodyBytes,
      maximumResponseBytes: maximumResponseBytes,
    ),
    ChannelReadEnd(=next) => abortRequest(
      reactor: next, kernel: kernel, body: body, events: events,
      message: "native HTTPS response event stream ended without completion",
    ),
    ChannelReadFailed(=next, error) => abortRequest(
      reactor: next, kernel: kernel, body: body, events: events,
      message: "cannot read native HTTPS response events: " + inspect(error),
    ),
    ChannelReadData(=next, chunk) => consumeResponseFrames(
      reactor: next, kernel: kernel, body: body, events: events,
      buffer: bytes.concat(left: eventBuffer, right: chunk),
      response: response, requestBodyBytes: requestBodyBytes,
      maximumResponseBytes: maximumResponseBytes,
    ),
  }
}

function consumeResponseFrames(
  reactor: =Reactor,
  kernel: =TransferTask,
  body: RequestBody,
  events: ReadChannel,
  buffer: Bytes,
  response: ResponseState,
  requestBodyBytes: Int,
  maximumResponseBytes: Int,
): =PollStep {
  return match takeResponseFrame(buffer: buffer, maximumResponseBytes: maximumResponseBytes) {
    FrameIncomplete => pending(
      reactor: reactor, kernel: kernel, body: body, events: events,
      eventBuffer: buffer, response: response,
      requestBodyBytes: requestBodyBytes,
      maximumResponseBytes: maximumResponseBytes,
    ),
    FrameInvalid(message) => abortRequest(
      reactor: reactor, kernel: kernel, body: body, events: events,
      message: message,
    ),
    FrameReady(kind, payload, rest) => if (kind == 1) {
      produce consumeResponseHead(
        reactor: reactor, kernel: kernel, body: body, events: events,
        payload: payload, rest: rest, response: response,
        requestBodyBytes: requestBodyBytes,
        maximumResponseBytes: maximumResponseBytes,
      )
    } else if (kind == 2) {
      produce consumeResponseBody(
        reactor: reactor, kernel: kernel, body: body, events: events,
        payload: payload, rest: rest, response: response,
        requestBodyBytes: requestBodyBytes,
        maximumResponseBytes: maximumResponseBytes,
      )
    } else if (kind == 3) {
      produce consumeResponseDone(
        reactor: reactor, kernel: kernel, body: body, events: events,
        payload: payload, response: response,
        requestBodyBytes: requestBodyBytes,
        maximumResponseBytes: maximumResponseBytes,
      )
    } else if (kind == 4) {
      produce finishRequestFailure(
        reactor: reactor, kernel: kernel, body: body, events: events,
        message: transferKernel.failureMessage(payload: payload),
      )
    } else {
      produce abortRequest(
        reactor: reactor, kernel: kernel, body: body, events: events,
        message: "unknown native HTTPS response event kind",
      )
    },
  }
}

/// One worker event frame: a kind byte, a big-endian payload length, then
/// the payload (1 head, 2 body bytes, 3 completion, 4 failure).
type ResponseFrame =
  | FrameIncomplete
  | FrameInvalid(message: String)
  | FrameReady(kind: Int, payload: Bytes, rest: Bytes)

function takeResponseFrame(buffer: Bytes, maximumResponseBytes: Int): ResponseFrame {
  if (bytes.length(of: buffer) < 5) {
    return FrameIncomplete
  }
  let kind = match bytes.readU8(of: buffer, at: 0) {
    Err(_) => -1,
    Ok(value) => value,
  }
  let payloadLength = match bytes.readI32Be(of: buffer, at: 1) {
    Err(_) => -1,
    Ok(value) => value,
  }
  let maximumFrameBytes = if (maximumResponseBytes > 262148) {
    produce maximumResponseBytes
  } else {
    produce 262148
  }
  if (payloadLength < 0 || payloadLength > maximumFrameBytes) {
    return FrameInvalid(message: "invalid native HTTPS response event length")
  }
  let frameEnd = match payloadLength + 5 {
    Err(_) => -1,
    Ok(value) => value,
  }
  if (frameEnd < 5) {
    return FrameInvalid(message: "native HTTPS response frame length overflow")
  }
  if (bytes.length(of: buffer) < frameEnd) {
    return FrameIncomplete
  }
  return FrameReady(
    kind: kind,
    payload: bytes.slice(of: buffer, from: 5, to: frameEnd),
    rest: bytes.slice(of: buffer, from: frameEnd, to: bytes.length(of: buffer)),
  )
}

function consumeResponseHead(
  reactor: =Reactor,
  kernel: =TransferTask,
  body: RequestBody,
  events: ReadChannel,
  payload: Bytes,
  rest: Bytes,
  response: ResponseState,
  requestBodyBytes: Int,
  maximumResponseBytes: Int,
): =PollStep {
  return match response {
    ReceivingResponse(_, _, _, _) => abortRequest(
      reactor: reactor, kernel: kernel, body: body, events: events,
      message: "native HTTPS transfer emitted a duplicate response head",
    ),
    AwaitingResponseHead => match parseResponseHead(payload: payload) {
      Err(error) => abortRequest(
        reactor: reactor, kernel: kernel, body: body, events: events,
        message: error.message,
      ),
      Ok(ResponseHead(status, headerBlock)) => consumeResponseFrames(
        reactor: reactor, kernel: kernel, body: body, events: events,
        buffer: rest,
        response: ReceivingResponse(
          status: status, headerBlock: headerBlock,
          reversedBody: [], bodyBytes: 0,
        ),
        requestBodyBytes: requestBodyBytes,
        maximumResponseBytes: maximumResponseBytes,
      ),
    },
  }
}

type ResponseHead = ResponseHead(status: Int, headerBlock: String)

function parseResponseHead(payload: Bytes): Result<ResponseHead, HttpClientError> {
  if (bytes.length(of: payload) < 4 || bytes.length(of: payload) > 262148) {
    return invalid(message: "invalid native HTTPS response head")
  }
  let status = match bytes.readI32Be(of: payload, at: 0) {
    Err(_) => 0,
    Ok(value) => value,
  }
  if (status < 100 || status > 999) {
    return invalid(message: "native HTTPS transfer emitted an invalid response status")
  }
  return match bytes.toUtf8(of: bytes.slice(of: payload, from: 4, to: bytes.length(of: payload))) {
    None => invalid(message: "HTTPS response headers are not valid UTF-8"),
    Some(headerBlock) => Ok(ResponseHead(status: status, headerBlock: headerBlock)),
  }
}

function consumeResponseBody(
  reactor: =Reactor,
  kernel: =TransferTask,
  body: RequestBody,
  events: ReadChannel,
  payload: Bytes,
  rest: Bytes,
  response: ResponseState,
  requestBodyBytes: Int,
  maximumResponseBytes: Int,
): =PollStep {
  return match response {
    AwaitingResponseHead => abortRequest(
      reactor: reactor, kernel: kernel, body: body, events: events,
      message: "native HTTPS response body preceded its response head",
    ),
    ReceivingResponse(status, headerBlock, reversedBody, bodyBytes) => match
      bodyBytes + bytes.length(of: payload) {
      Err(_) => abortRequest(
        reactor: reactor, kernel: kernel, body: body, events: events,
        message: "HTTPS response body size overflow",
      ),
      Ok(nextBytes) => if (nextBytes > maximumResponseBytes) {
        produce abortRequest(
          reactor: reactor, kernel: kernel, body: body, events: events,
          message: "HTTPS response body exceeded configured bound",
        )
      } else {
        produce consumeResponseFrames(
          reactor: reactor, kernel: kernel, body: body, events: events,
          buffer: rest,
          response: ReceivingResponse(
            status: status,
            headerBlock: headerBlock,
            reversedBody: list.prepend(item: payload, onto: reversedBody),
            bodyBytes: nextBytes,
          ),
          requestBodyBytes: requestBodyBytes,
          maximumResponseBytes: maximumResponseBytes,
        )
      },
    },
  }
}

function consumeResponseDone(
  reactor: =Reactor,
  kernel: =TransferTask,
  body: RequestBody,
  events: ReadChannel,
  payload: Bytes,
  response: ResponseState,
  requestBodyBytes: Int,
  maximumResponseBytes: Int,
): =PollStep {
  if (bytes.length(of: payload) != 12) {
    return abortRequest(
      reactor: reactor, kernel: kernel, body: body, events: events,
      message: "invalid native HTTPS completion event",
    )
  }
  let status = match bytes.readI32Be(of: payload, at: 0) {
    Err(_) => 0,
    Ok(value) => value,
  }
  let uploaded = match bytes.readI32Be(of: payload, at: 4) {
    Err(_) => -1,
    Ok(value) => value,
  }
  let downloaded = match bytes.readI32Be(of: payload, at: 8) {
    Err(_) => -1,
    Ok(value) => value,
  }
  return match response {
    AwaitingResponseHead => abortRequest(
      reactor: reactor, kernel: kernel, body: body, events: events,
      message: "native HTTPS transfer completed without a response head",
    ),
    // `uploaded` is below the request size only when the origin sent its
    // final response before consuming the whole body.
    ReceivingResponse(headStatus, headerBlock, reversedBody, bodyBytes) => if (
      status != headStatus || uploaded < 0 || uploaded > requestBodyBytes
        || downloaded != bodyBytes
        || bodyBytes > maximumResponseBytes
    ) {
      produce abortRequest(
        reactor: reactor, kernel: kernel, body: body, events: events,
        message: "native HTTPS completion counters disagree with collected response",
      )
    } else {
      produce finishRequestSuccess(
        reactor: reactor, kernel: kernel, body: body, events: events,
        response: ClientResponse(
          status: status,
          headerBlock: headerBlock,
          body: bytes.concatAll(chunks: list.reverse(of: reversedBody)),
        ),
      )
    },
  }
}

function finishRequestSuccess(
  reactor: =Reactor,
  kernel: =TransferTask,
  body: RequestBody,
  events: ReadChannel,
  response: ClientResponse,
): =PollStep {
  let =closed = closeClientChannels(reactor: reactor, body: body, events: events)
  let finishError = match transferKernel.finish(task: kernel) {
    KernelFinished => None,
    KernelFinishFailed(message) => Some(message),
  }
  return match closed {
    ClientChannelsClosed(=next) => match finishError {
      None => RequestCompleted(reactor: next, response: response),
      Some(message) => RequestFailed(
        reactor: next,
        error: HttpClientError(message: message),
      ),
    },
    ClientChannelCloseFailed(=next, closeMessage) => RequestFailed(
      reactor: next,
      error: HttpClientError(message: match finishError {
        None => closeMessage,
        Some(message) => message + "; " + closeMessage,
      }),
    ),
  }
}

function finishRequestFailure(
  reactor: =Reactor,
  kernel: =TransferTask,
  body: RequestBody,
  events: ReadChannel,
  message: String,
): =PollStep {
  let =closed = closeClientChannels(reactor: reactor, body: body, events: events)
  let finishMessage = match transferKernel.finish(task: kernel) {
    KernelFinished => "",
    KernelFinishFailed(error) => "; kernel finish failed: " + error,
  }
  return match closed {
    ClientChannelsClosed(=next) => RequestFailed(
      reactor: next,
      error: HttpClientError(message: message + finishMessage),
    ),
    ClientChannelCloseFailed(=next, closeMessage) => RequestFailed(
      reactor: next,
      error: HttpClientError(message: message + finishMessage + "; " + closeMessage),
    ),
  }
}

function abortRequest(
  reactor: =Reactor,
  kernel: =TransferTask,
  body: RequestBody,
  events: ReadChannel,
  message: String,
): =PollStep {
  let cancelMessage = match transferKernel.cancel(task: kernel) {
    KernelCancelled => "",
    KernelCancelFailed(error) => "; kernel cancel failed: " + error,
  }
  let =closed = closeClientChannels(reactor: reactor, body: body, events: events)
  return match closed {
    ClientChannelsClosed(=next) => RequestFailed(
      reactor: next,
      error: HttpClientError(message: message + cancelMessage),
    ),
    ClientChannelCloseFailed(=next, closeMessage) => RequestFailed(
      reactor: next,
      error: HttpClientError(message: message + cancelMessage + "; " + closeMessage),
    ),
  }
}

function closeClientBodyChannel(
  reactor: =Reactor,
  body: RequestBody,
): =ClientChannelsClosed {
  return match body {
    RequestBodyClosed => ClientChannelsClosed(reactor: reactor),
    RequestBodyWriting(channel, _, _) => match net.closeWriteChannel(
      reactor: reactor,
      channel: channel,
    ) {
      RegistrationClosed(=next) => ClientChannelsClosed(reactor: next),
      RegistrationCloseFailed(=next, error) => ClientChannelCloseFailed(
        reactor: next,
        message: "cannot close HTTPS request body channel: " + inspect(error),
      ),
    },
  }
}

function closeClientChannels(
  reactor: =Reactor,
  body: RequestBody,
  events: ReadChannel,
): =ClientChannelsClosed {
  let =bodyClosed = closeClientBodyChannel(reactor: reactor, body: body)
  return match bodyClosed {
    ClientChannelsClosed(=afterBody) => match net.closeReadChannel(
      reactor: afterBody,
      channel: events,
    ) {
      RegistrationClosed(=next) => ClientChannelsClosed(reactor: next),
      RegistrationCloseFailed(=next, error) => ClientChannelCloseFailed(
        reactor: next,
        message: "cannot close HTTPS response event channel: " + inspect(error),
      ),
    },
    ClientChannelCloseFailed(=afterBody, bodyMessage) => match net.closeReadChannel(
      reactor: afterBody,
      channel: events,
    ) {
      RegistrationClosed(=next) => ClientChannelCloseFailed(
        reactor: next,
        message: bodyMessage,
      ),
      RegistrationCloseFailed(=next, error) => ClientChannelCloseFailed(
        reactor: next,
        message: bodyMessage + "; cannot close HTTPS response event channel: "
          + inspect(error),
      ),
    },
  }
}

function methodName(method: Method): String {
  return match method {
    HttpGet => "GET",
    HttpPost => "POST",
    HttpPut => "PUT",
    HttpPatch => "PATCH",
    HttpDelete => "DELETE",
  }
}

function serializeHeaders(
  headers: List<ClientHeader>,
  acc: String,
  size: Int,
): Result<String, HttpClientError> {
  return match headers {
    [] => Ok(acc),
    [ClientHeader(name, value), ...rest] => {
      let line = name + ": " + value + "\n"
      let nextSize = try headerSize(value: size + string.utf8ByteLength(of: line))
      if (nextSize > 65536) {
        produce invalid(message: "serialized request headers exceed 64 KiB")
      } else {
        produce serializeHeaders(headers: rest, acc: acc + line, size: nextSize)
      }
    },
  }
}

function containsLineBreak(text: String, at: Int): Int {
  if (at >= string.length(of: text)) { return 0 }
  let next = match at + 1 | Err(_) => string.length(of: text) | Ok(value) => value
  let char = string.slice(of: text, from: at, to: next)
  return if (char == "\n" || char == "\u{D}") {
    produce 1
  } else {
    produce containsLineBreak(text: text, at: next)
  }
}

function headerSize(value: Result<Int, ArithError>): Result<Int, HttpClientError> {
  return match value {
    Err(_) => invalid(message: "header block size overflow"),
    Ok(found) => Ok(found),
  }
}

function invalid<T>(message: String): Result<T, HttpClientError> {
  return Err(HttpClientError(message: message))
}

// ── Keep-alive connection pool ─────────────────────────────────────────

export type PooledMethod =
  | PooledGet
  | PooledHead
  | PooledOptions
  | PooledPost
  | PooledPut
  | PooledPatch
  | PooledDelete

type OriginScheme =
  | HttpsOrigin
  | HttpOrigin

/// Where a connection leads. A pool has exactly one trust configuration, so
/// connections with equal origins are interchangeable.
type Origin = Origin(scheme: OriginScheme, host: String, port: Int)

/// A validated request, already serialized: every request that can be built
/// can be sent.
export type PooledRequest = PooledRequest(
  private origin: Origin,
  private method: PooledMethod,
  private message: Bytes,
  private timeoutMilliseconds: Int,
  private maximumResponseBytes: Int,
)

export type PoolConfig = PoolConfig(
  private maxIdlePerHost: Int,
  private maxTotalIdle: Int,
  private caBundlePath: Option<String>,
)

/// Bounded idle HTTP/1.1 connections plus one TLS context that loads the trust
/// bundle once. A pool runs one request at a time; it is not a concurrency
/// limit.
export type =ConnectionPool = ConnectionPool(
  private maxIdlePerHost: Int,
  private maxTotalIdle: Int,
  private context: =ClientContext,
  private idle: =IdleConnections,
)

/// The pool is returned either way and stays usable.
export type =PooledStep =
  | PooledCompleted(pool: =ConnectionPool, response: ClientResponse)
  | PooledFailed(pool: =ConnectionPool, error: HttpClientError)

export type PoolClosed = | PoolClosed

/// Every transport owns a private reactor with one registration.
type =Transport =
  | PlainTransport(reactor: =Reactor, connection: Connection)
  | TlsTransport(stream: =TlsStream)

/// Most recently used first.
type =IdleConnections =
  | NoIdle
  | IdleConnection(origin: Origin, transport: =Transport, older: =IdleConnections)

type =TakeIdleStep =
  | TookIdle(transport: =Transport, rest: =IdleConnections)
  | NoneIdle(rest: =IdleConnections)

type =TrimmedIdle = TrimmedIdle(context: =ClientContext, idle: =IdleConnections)

type =OpenTransportStep =
  | TransportOpened(context: =ClientContext, transport: =Transport)
  | TransportOpenFailed(context: =ClientContext, message: String)

/// Failed steps have already released the transport.
type =ProbeStep =
  | TransportIdle(transport: =Transport)
  | TransportStale

type =SendTransportStep =
  | TransportSent(transport: =Transport)
  | TransportSendFailed(message: String)

type =ReceiveTransportStep =
  | TransportData(transport: =Transport, bytes: Bytes)
  | TransportEnd(transport: =Transport)
  | TransportReceiveFailed(message: String)

type =ExchangeStep =
  | Exchanged(transport: =Transport, response: ClientResponse, reuse: PoolReuse)
  | ExchangeFailed(message: String, at: FailurePoint)

type PooledResponseHead =
  | InterimHead(reuse: PoolReuse)
  | FinalHead(head: FinalHeadParts)

/// `contentLength` is present whenever `framing` is `FixedLength`.
type FinalHeadParts = FinalHeadParts(
  status: Int,
  headerBlock: String,
  framing: BodyFraming,
  contentLength: Option<Int>,
  reuse: PoolReuse,
)

/// What one response's header lines say, last line first.
type HeadFields = HeadFields(contentLength: Option<Int>, reversedEvents: List<HeaderEvent>)

/// `at` is the first unread offset of `buffer`.
type =BodyStep =
  | BodyRead(transport: =Transport, buffer: Bytes, at: Int, reversedBody: List<Bytes>)
  | BodyFailed(message: String)

type =LineStep =
  | LineRead(transport: =Transport, buffer: Bytes, at: Int, line: Bytes)
  | LineFailed(message: String)

let maximumResponseHeadBytes: Int = 262144
let maximumChunkLineBytes: Int = 8192
let responseReadBytes: Int = 65536
let crlf: Bytes = bytes.u8List(of: [13, 10])
let headEnd: Bytes = bytes.u8List(of: [13, 10, 13, 10])

/// `maxIdlePerHost` of 0 disables reuse. A pool runs one request at a time, so
/// it never holds more than one idle connection per origin; `maxTotalIdle` is
/// the bound that evicts, oldest first. `caBundlePath` replaces the system
/// roots with an explicit PEM bundle.
export function poolConfig(
  maxIdlePerHost: Int,
  maxTotalIdle: Int,
  caBundlePath: Option<String>,
): Result<PoolConfig, HttpClientError> {
  if (maxIdlePerHost < 0 || maxIdlePerHost > 1024) {
    return invalid(message: "maxIdlePerHost must be between 0 and 1024")
  }
  if (maxTotalIdle < 0 || maxTotalIdle > 1024) {
    return invalid(message: "maxTotalIdle must be between 0 and 1024")
  }
  return Ok(PoolConfig(
    maxIdlePerHost: maxIdlePerHost,
    maxTotalIdle: maxTotalIdle,
    caBundlePath: caBundlePath,
  ))
}

/// Load the trust bundle, so a bad one fails here and not on a request.
export function openPool(config: PoolConfig): Result<=ConnectionPool, HttpClientError> {
  return match tls.openClientContextForAnyServer(caBundlePath: config.caBundlePath) {
    Err(error) => Err(HttpClientError(
      message: "cannot open the connection pool: " + inspect(error),
    )),
    Ok(=context) => Ok(ConnectionPool(
      maxIdlePerHost: config.maxIdlePerHost,
      maxTotalIdle: config.maxTotalIdle,
      context: context,
      idle: NoIdle,
    )),
  }
}

/// Close every idle connection. A TLS connection waits up to 250 ms for the
/// server's close_notify.
export function closePool(pool: =ConnectionPool): PoolClosed {
  let ConnectionPool(maxIdlePerHost: _, maxTotalIdle: _, context: =context, idle: =idle) = pool
  return closeIdle(context: context, idle: idle)
}

function closeIdle(context: =ClientContext, idle: =IdleConnections): PoolClosed {
  return match idle {
    NoIdle => {
      let TlsClosed = tls.closeClientContext(context: context)
      produce PoolClosed
    },
    IdleConnection(_, =transport, =older) => closeIdle(
      context: closeTransport(context: context, transport: transport),
      idle: older,
    ),
  }
}

/// An http:// or https:// request for `requestPooled`. `timeoutMilliseconds`
/// bounds the whole request, including a retry. Redirects are returned, not
/// followed, and the body is returned as sent, without content decoding. Host,
/// framing and connection headers belong to the client and are rejected.
export function pooledRequest(
  method: PooledMethod,
  address: String,
  headers: List<ClientHeader>,
  body: Bytes,
  timeoutMilliseconds: Int,
  maximumResponseBytes: Int,
): Result<PooledRequest, HttpClientError> {
  try validateLimits(
    body: body,
    timeoutMilliseconds: timeoutMilliseconds,
    maximumResponseBytes: maximumResponseBytes,
  )
  if (string.length(of: address) > 8192) {
    return invalid(message: "URL exceeds 8192 characters")
  }
  let parsed = match urlSyntax.parseAbsolute(input: address) {
    Ok(value) => Ok(value),
    Err(error) => invalid(message: "invalid URL: " + inspect(error)),
  }
  let target = try parsed
  let origin = try requestOrigin(target: target)
  let authority = try urlText(value: urlSyntax.hostString(url: target))
  let path = try urlText(value: urlSyntax.pathname(url: target))
  let validated = try validatedHeaders(headers: headers, reversed: [])
  let block = match http.formatOriginRequestHeaders(headers: validated) {
    Ok(value) => Ok(value),
    Err(HttpError(message)) => invalid(message: message),
  }
  let headerLines = try block
  let requestTarget = encodeTarget(text: path + urlSyntax.search(url: target))
  let head = methodText(method: method) + " " + requestTarget + " HTTP/1.1\u{D}\n"
    + "Host: " + authority + match target.port {
      None => "",
      Some(port) => ":" + int.toString(of: port),
    } + "\u{D}\n"
    + match http.getHeader(headers: validated, name: "user-agent") {
      Some(_) => "",
      None => "User-Agent: Uno/1 native-http-client\u{D}\n",
    }
    + string.replaceAll(of: headerLines, target: "\n", with: "\u{D}\n")
    + contentLengthLine(method: method, length: bytes.length(of: body))
    + "\u{D}\n"
  return Ok(PooledRequest(
    origin: origin,
    method: method,
    message: bytes.concat(left: bytes.fromUtf8(of: head), right: body),
    timeoutMilliseconds: timeoutMilliseconds,
    maximumResponseBytes: maximumResponseBytes,
  ))
}

/// Percent-encode every byte that is not visible ASCII (RFC 9112 section 3.2);
/// uno:url leaves non-ASCII characters as they are.
function encodeTarget(text: String): String {
  let encoded = bytes.fromUtf8(of: text)
  return string.join(
    items: list.reverse(of: encodeTargetFrom(encoded: encoded, start: 0, at: 0, reversed: [])),
    separator: "",
  )
}

function encodeTargetFrom(
  encoded: Bytes,
  start: Int,
  at: Int,
  reversed: List<String>,
): List<String> {
  return match bytes.readU8(of: encoded, at: at) {
    Err(_) => list.prepend(
      item: visibleText(encoded: encoded, from: start, to: at),
      onto: reversed,
    ),
    Ok(byte) => if (byte > 32 && byte < 127) {
      produce encodeTargetFrom(
        encoded: encoded,
        start: start,
        at: plus(left: at, right: 1),
        reversed: reversed,
      )
    } else {
      let next = plus(left: at, right: 1)
      let visible = list.prepend(
        item: visibleText(encoded: encoded, from: start, to: at),
        onto: reversed,
      )
      produce encodeTargetFrom(
        encoded: encoded,
        start: next,
        at: next,
        reversed: list.prepend(item: percentByte(byte: byte), onto: visible),
      )
    },
  }
}

function visibleText(encoded: Bytes, from: Int, to: Int): String {
  return match bytes.toUtf8(of: bytes.slice(of: encoded, from: from, to: to)) {
    Some(text) => text,
    None => "",
  }
}

function percentByte(byte: Int): String {
  let low = match byte % 16 {
    Ok(value) => value,
    Err(_) => byte,
  }
  let high = match minus(left: byte, right: low) / 16 {
    Ok(value) => value,
    Err(_) => 0,
  }
  return "%" + hexDigit(value: high) + hexDigit(value: low)
}

function hexDigit(value: Int): String {
  return string.slice(of: "0123456789ABCDEF", from: value, to: plus(left: value, right: 1))
}

function requestOrigin(target: Url): Result<Origin, HttpClientError> {
  if (target.username != "" || target.password != "") {
    return invalid(message: "URL must not contain credentials; send an Authorization header")
  }
  let bracketed = try urlText(value: urlSyntax.hostString(url: target))
  if (bracketed == "") {
    return invalid(message: "URL must name a host")
  }
  let host = match string.stripPrefix(of: bracketed, prefix: "[") {
    None => bracketed,
    Some(opened) => match string.stripSuffix(of: opened, suffix: "]") {
      None => bracketed,
      Some(literal) => literal,
    },
  }
  return match target.scheme {
    "https" => Ok(Origin(scheme: HttpsOrigin, host: host, port: portOr(target: target, default: 443))),
    "http" => Ok(Origin(scheme: HttpOrigin, host: host, port: portOr(target: target, default: 80))),
    _ => invalid(message: "URL must use http:// or https://"),
  }
}

function portOr(target: Url, default: Int): Int {
  return match target.port {
    Some(port) => port,
    None => default,
  }
}

function urlText(value: Result<String, ArithError>): Result<String, HttpClientError> {
  return match value {
    Ok(text) => Ok(text),
    Err(_) => invalid(message: "URL is too long to serialize"),
  }
}

function validatedHeaders(
  headers: List<ClientHeader>,
  reversed: List<Header>,
): Result<List<Header>, HttpClientError> {
  return match headers {
    [] => Ok(list.reverse(of: reversed)),
    [ClientHeader(name, value), ...rest] => match http.header(name: name, value: value) {
      Err(HttpError(message)) => invalid(message: message),
      Ok(valid) => validatedHeaders(
        headers: rest,
        reversed: list.prepend(item: valid, onto: reversed),
      ),
    },
  }
}

function contentLengthLine(method: PooledMethod, length: Int): String {
  let line = "Content-Length: " + int.toString(of: length) + "\u{D}\n"
  return match method {
    PooledPost | PooledPut | PooledPatch => line,
    PooledGet | PooledHead | PooledOptions | PooledDelete => if (length == 0) {
      produce ""
    } else {
      produce line
    },
  }
}

function methodText(method: PooledMethod): String {
  return match method {
    PooledGet => "GET",
    PooledHead => "HEAD",
    PooledOptions => "OPTIONS",
    PooledPost => "POST",
    PooledPut => "PUT",
    PooledPatch => "PATCH",
    PooledDelete => "DELETE",
  }
}

/// Run one request, blocking until its whole response has arrived. An idle
/// connection to the same origin is reused if it is still quiet and open. A
/// server may still close it as the request is being sent: when that happens
/// before any response byte, GET, HEAD and OPTIONS are sent once more on a new
/// connection, and any other method fails, because the server may already have
/// acted on it.
///
/// Connecting goes through posix:net/tcp, which moves on to a host's next
/// address only when one fails immediately, not when it later refuses.
export function requestPooled(pool: =ConnectionPool, request: PooledRequest): =PooledStep {
  return match deadlineAfter(milliseconds: request.timeoutMilliseconds) {
    Err(error) => PooledFailed(pool: pool, error: error),
    Ok(deadline) => exchangeOnIdle(pool: pool, request: request, deadline: deadline),
  }
}

function exchangeOnIdle(
  pool: =ConnectionPool,
  request: PooledRequest,
  deadline: Int,
): =PooledStep {
  let ConnectionPool(
    maxIdlePerHost: maxIdlePerHost,
    maxTotalIdle: maxTotalIdle,
    context: =context,
    idle: =idle,
  ) = pool
  return match takeIdle(idle: idle, origin: request.origin) {
    NoneIdle(=rest) => exchangeOnNew(
      pool: ConnectionPool(
        maxIdlePerHost: maxIdlePerHost,
        maxTotalIdle: maxTotalIdle,
        context: context,
        idle: rest,
      ),
      request: request,
      deadline: deadline,
    ),
    TookIdle(=taken, =rest) => {
      let =remaining = ConnectionPool(
        maxIdlePerHost: maxIdlePerHost,
        maxTotalIdle: maxTotalIdle,
        context: context,
        idle: rest,
      )
      produce match probeTransport(transport: taken) {
        TransportStale => exchangeOnIdle(pool: remaining, request: request, deadline: deadline),
        TransportIdle(=transport) => match exchange(
          transport: transport,
          request: request,
          deadline: deadline,
        ) {
          Exchanged(=used, response, reuse) => complete(
            pool: remaining,
            origin: request.origin,
            transport: used,
            response: response,
            reuse: reuse,
          ),
          ExchangeFailed(message, at) => match protocol.decideRetry(
            method: protocolMethod(method: request.method),
            at: at,
            budget: retryBudget(deadline: deadline),
          ) {
            RetryOnNew => exchangeOnNew(pool: remaining, request: request, deadline: deadline),
            NoRetry => PooledFailed(pool: remaining, error: HttpClientError(message: message)),
          },
        },
      }
    },
  }
}

/// A request that timed out reports that instead of a failed retry.
function retryBudget(deadline: Int): RetryBudget {
  return match remainingMilliseconds(deadline: deadline) {
    Ok(_) => BudgetRemaining,
    Err(_) => BudgetExhausted,
  }
}

function protocolMethod(method: PooledMethod): HttpMethod {
  return match method {
    PooledGet => MethodGet,
    PooledHead => MethodHead,
    PooledOptions => MethodOptions,
    PooledPost => MethodPost,
    PooledPut => MethodPut,
    PooledPatch => MethodPatch,
    PooledDelete => MethodDelete,
  }
}

function exchangeOnNew(
  pool: =ConnectionPool,
  request: PooledRequest,
  deadline: Int,
): =PooledStep {
  let ConnectionPool(
    maxIdlePerHost: maxIdlePerHost,
    maxTotalIdle: maxTotalIdle,
    context: =context,
    idle: =idle,
  ) = pool
  return match openTransport(context: context, origin: request.origin, deadline: deadline) {
    TransportOpenFailed(=next, message) => PooledFailed(
      pool: ConnectionPool(
        maxIdlePerHost: maxIdlePerHost,
        maxTotalIdle: maxTotalIdle,
        context: next,
        idle: idle,
      ),
      error: HttpClientError(message: message),
    ),
    TransportOpened(=next, =transport) => {
      let =remaining = ConnectionPool(
        maxIdlePerHost: maxIdlePerHost,
        maxTotalIdle: maxTotalIdle,
        context: next,
        idle: idle,
      )
      produce match exchange(transport: transport, request: request, deadline: deadline) {
        ExchangeFailed(message, _) => PooledFailed(
          pool: remaining,
          error: HttpClientError(message: message),
        ),
        Exchanged(=used, response, reuse) => complete(
          pool: remaining,
          origin: request.origin,
          transport: used,
          response: response,
          reuse: reuse,
        ),
      }
    },
  }
}

/// Keep or close the connection of a finished exchange.
function complete(
  pool: =ConnectionPool,
  origin: Origin,
  transport: =Transport,
  response: ClientResponse,
  reuse: PoolReuse,
): =PooledStep {
  let ConnectionPool(
    maxIdlePerHost: maxIdlePerHost,
    maxTotalIdle: maxTotalIdle,
    context: =context,
    idle: =idle,
  ) = pool
  if (reuse == MustClose || maxIdlePerHost == 0 || maxTotalIdle == 0) {
    return PooledCompleted(
      pool: ConnectionPool(
        maxIdlePerHost: maxIdlePerHost,
        maxTotalIdle: maxTotalIdle,
        context: closeTransport(context: context, transport: transport),
        idle: idle,
      ),
      response: response,
    )
  }
  let TrimmedIdle(context: =next, idle: =kept) = trimIdle(
    context: context,
    idle: idle,
    origin: origin,
    originRoom: minus(left: maxIdlePerHost, right: 1),
    totalRoom: minus(left: maxTotalIdle, right: 1),
  )
  return PooledCompleted(
    pool: ConnectionPool(
      maxIdlePerHost: maxIdlePerHost,
      maxTotalIdle: maxTotalIdle,
      context: next,
      idle: IdleConnection(origin: origin, transport: transport, older: kept),
    ),
    response: response,
  )
}

function takeIdle(idle: =IdleConnections, origin: Origin): =TakeIdleStep {
  return match idle {
    NoIdle => NoneIdle(rest: NoIdle),
    IdleConnection(found, =transport, =older) => if (found == origin) {
      produce TookIdle(transport: transport, rest: older)
    } else {
      produce match takeIdle(idle: older, origin: origin) {
        NoneIdle(=rest) => NoneIdle(
          rest: IdleConnection(origin: found, transport: transport, older: rest),
        ),
        TookIdle(=taken, =rest) => TookIdle(
          transport: taken,
          rest: IdleConnection(origin: found, transport: transport, older: rest),
        ),
      }
    },
  }
}

/// Close the oldest connections beyond the room left for `origin` and for the
/// whole pool.
function trimIdle(
  context: =ClientContext,
  idle: =IdleConnections,
  origin: Origin,
  originRoom: Int,
  totalRoom: Int,
): =TrimmedIdle {
  return match idle {
    NoIdle => TrimmedIdle(context: context, idle: NoIdle),
    IdleConnection(found, =transport, =older) => if (
      totalRoom == 0 || (found == origin && originRoom == 0)
    ) {
      produce trimIdle(
        context: closeTransport(context: context, transport: transport),
        idle: older,
        origin: origin,
        originRoom: originRoom,
        totalRoom: totalRoom,
      )
    } else {
      let TrimmedIdle(context: =next, idle: =kept) = trimIdle(
        context: context,
        idle: older,
        origin: origin,
        originRoom: if (found == origin) {
          produce minus(left: originRoom, right: 1)
        } else {
          produce originRoom
        },
        totalRoom: minus(left: totalRoom, right: 1),
      )
      produce TrimmedIdle(
        context: next,
        idle: IdleConnection(origin: found, transport: transport, older: kept),
      )
    },
  }
}

function openTransport(
  context: =ClientContext,
  origin: Origin,
  deadline: Int,
): =OpenTransportStep {
  return match remainingMilliseconds(deadline: deadline) {
    Err(HttpClientError(message)) => TransportOpenFailed(context: context, message: message),
    Ok(connectTimeout) => match tcp.connect(
      host: origin.host,
      port: origin.port,
      timeoutMilliseconds: connectTimeout,
    ) {
      Err(error) => TransportOpenFailed(
        context: context,
        message: "cannot connect to " + origin.host + ": " + inspect(error),
      ),
      Ok(=socket) => {
        let SocketDetached(reactor: =reactor, handle: handle) = tcp.detach(socket: socket)
        let connection = tcp.connection(handle: handle)
        produce if (origin.scheme == HttpsOrigin) {
          produce secureTransport(
            context: context,
            reactor: reactor,
            connection: connection,
            host: origin.host,
            deadline: deadline,
          )
        } else {
          produce TransportOpened(
            context: context,
            transport: PlainTransport(reactor: reactor, connection: connection),
          )
        }
      },
    },
  }
}

function secureTransport(
  context: =ClientContext,
  reactor: =Reactor,
  connection: Connection,
  host: String,
  deadline: Int,
): =OpenTransportStep {
  return match remainingMilliseconds(deadline: deadline) {
    Err(HttpClientError(message)) => {
      releaseReactor(reactor: reactor)
      produce TransportOpenFailed(context: context, message: message)
    },
    Ok(handshakeTimeout) => match tls.connectClientWithContext(
      context: context,
      reactor: reactor,
      connection: connection,
      serverName: host,
      timeoutMilliseconds: handshakeTimeout,
    ) {
      ClientContextConnectFailed(=next, =failed, error) => {
        releaseReactor(reactor: failed)
        produce TransportOpenFailed(
          context: next,
          message: "cannot establish TLS with " + host + ": " + inspect(error),
        )
      },
      ClientContextConnected(=next, =session) => TransportOpened(
        context: next,
        transport: TlsTransport(stream: session),
      ),
    },
  }
}

/// Everything the caller needed has arrived by now, so an unclean close loses
/// no data and is not reported.
function closeTransport(context: =ClientContext, transport: =Transport): =ClientContext {
  return match transport {
    PlainTransport(=reactor, _) => {
      releaseReactor(reactor: reactor)
      produce context
    },
    TlsTransport(=session) => {
      let ClosedWithContext(context: =next, result: _) = tls.closeWithContext(
        context: context,
        stream: session,
      )
      produce next
    },
  }
}

/// An idle connection must be silent. EOF means the server closed it, and any
/// data would be taken for the start of the next response.
function probeTransport(transport: =Transport): =ProbeStep {
  return match transport {
    TlsTransport(=session) => match tls.probeIdle(stream: session) {
      TlsIdle(=quiet) => TransportIdle(transport: TlsTransport(stream: quiet)),
      TlsNotIdle(=reactor, _) => {
        releaseReactor(reactor: reactor)
        produce TransportStale
      },
    },
    PlainTransport(=reactor, connection) => match net.read(
      reactor: reactor,
      connection: connection,
      maximumBytes: 1,
    ) {
      ReadWouldBlock(=next) => TransportIdle(
        transport: PlainTransport(reactor: next, connection: connection),
      ),
      ReadData(=next, _) => {
        releaseReactor(reactor: next)
        produce TransportStale
      },
      ReadEnd(=next) => {
        releaseReactor(reactor: next)
        produce TransportStale
      },
      ReadFailed(=next, _) => {
        releaseReactor(reactor: next)
        produce TransportStale
      },
    },
  }
}

function sendTransport(
  transport: =Transport,
  contents: Bytes,
  deadline: Int,
): =SendTransportStep {
  return match transport {
    PlainTransport(=reactor, connection) => sendPlain(
      reactor: reactor,
      connection: connection,
      contents: contents,
      offset: 0,
      deadline: deadline,
    ),
    TlsTransport(=session) => match remainingMilliseconds(deadline: deadline) {
      Err(HttpClientError(message)) => {
        discardSession(session: session)
        produce TransportSendFailed(message: message)
      },
      Ok(timeout) => match tls.write(
        stream: session,
        contents: contents,
        timeoutMilliseconds: timeout,
      ) {
        TlsWritten(=next) => TransportSent(transport: TlsTransport(stream: next)),
        TlsWriteFailed(=reactor, error) => {
          releaseReactor(reactor: reactor)
          produce TransportSendFailed(message: "cannot send HTTP request: " + inspect(error))
        },
      },
    },
  }
}

function sendPlain(
  reactor: =Reactor,
  connection: Connection,
  contents: Bytes,
  offset: Int,
  deadline: Int,
): =SendTransportStep {
  if (offset == bytes.length(of: contents)) {
    return TransportSent(transport: PlainTransport(reactor: reactor, connection: connection))
  }
  return match net.writeFrom(
    reactor: reactor,
    connection: connection,
    contents: contents,
    from: offset,
  ) {
    WriteProgress(=next, count) => sendPlain(
      reactor: next,
      connection: connection,
      contents: contents,
      offset: plus(left: offset, right: count),
      deadline: deadline,
    ),
    WriteFailed(=next, error) => sendFailed(reactor: next, message: inspect(error)),
    WriteWouldBlock(=next) => match remainingWait(deadline: deadline) {
      Err(HttpClientError(message)) => sendFailed(reactor: next, message: message),
      Ok(timeout) => match net.watch(
        reactor: next,
        connection: connection,
        interest: Writable,
      ) {
        WatchFailed(=failed, error) => sendFailed(reactor: failed, message: inspect(error)),
        Watching(=watching) => match net.wait(reactor: watching, timeout: timeout) {
          ReactorWaitFailed(=failed, error) => sendFailed(
            reactor: failed,
            message: inspect(error),
          ),
          WaitTimedOut(=expired) => sendFailed(reactor: expired, message: timedOut),
          Ready(=ready, _) => match net.watch(
            reactor: ready,
            connection: connection,
            interest: Readable,
          ) {
            WatchFailed(=failed, error) => sendFailed(reactor: failed, message: inspect(error)),
            Watching(=restored) => sendPlain(
              reactor: restored,
              connection: connection,
              contents: contents,
              offset: offset,
              deadline: deadline,
            ),
          },
        },
      },
    },
  }
}

/// Close a connection whose outcome is already decided.
function releaseReactor(reactor: =Reactor): void {
  return match net.close(reactor: reactor) {
    Ok(_) => void,
    Err(_) => void,
  }
}

function sendFailed(reactor: =Reactor, message: String): =SendTransportStep {
  releaseReactor(reactor: reactor)
  return TransportSendFailed(message: "cannot send HTTP request: " + message)
}

function receiveTransport(transport: =Transport, deadline: Int): =ReceiveTransportStep {
  return match transport {
    PlainTransport(=reactor, connection) => receivePlain(
      reactor: reactor,
      connection: connection,
      deadline: deadline,
    ),
    TlsTransport(=session) => match remainingMilliseconds(deadline: deadline) {
      Err(HttpClientError(message)) => {
        discardSession(session: session)
        produce TransportReceiveFailed(message: message)
      },
      Ok(timeout) => match tls.read(
        stream: session,
        maximumBytes: responseReadBytes,
        timeoutMilliseconds: timeout,
      ) {
        TlsData(=next, chunk) => TransportData(
          transport: TlsTransport(stream: next),
          bytes: chunk,
        ),
        TlsEnd(=next) => TransportEnd(transport: TlsTransport(stream: next)),
        TlsReadFailed(=reactor, error) => {
          releaseReactor(reactor: reactor)
          produce TransportReceiveFailed(
            message: "cannot read HTTP response: " + inspect(error),
          )
        },
      },
    },
  }
}

function receivePlain(
  reactor: =Reactor,
  connection: Connection,
  deadline: Int,
): =ReceiveTransportStep {
  return match remainingWait(deadline: deadline) {
    Err(HttpClientError(message)) => receiveFailed(reactor: reactor, message: message),
    Ok(timeout) => match net.read(
      reactor: reactor,
      connection: connection,
      maximumBytes: responseReadBytes,
    ) {
      ReadData(=next, chunk) => TransportData(
        transport: PlainTransport(reactor: next, connection: connection),
        bytes: chunk,
      ),
      ReadEnd(=next) => TransportEnd(
        transport: PlainTransport(reactor: next, connection: connection),
      ),
      ReadFailed(=next, error) => receiveFailed(reactor: next, message: inspect(error)),
      ReadWouldBlock(=next) => match net.wait(reactor: next, timeout: timeout) {
        Ready(=ready, _) => receivePlain(
          reactor: ready,
          connection: connection,
          deadline: deadline,
        ),
        WaitTimedOut(=expired) => receiveFailed(reactor: expired, message: timedOut),
        ReactorWaitFailed(=failed, error) => receiveFailed(
          reactor: failed,
          message: inspect(error),
        ),
      },
    },
  }
}

function receiveFailed(reactor: =Reactor, message: String): =ReceiveTransportStep {
  releaseReactor(reactor: reactor)
  return TransportReceiveFailed(message: "cannot read HTTP response: " + message)
}

let timedOut: String = "HTTP request timed out"

function deadlineAfter(milliseconds: Int): Result<Int, HttpClientError> {
  return match clock.monotonicMilliseconds(unused: 0) {
    Err(error) => invalid(message: "cannot read the monotonic clock: " + inspect(error)),
    Ok(now) => Ok(plus(left: now, right: milliseconds)),
  }
}

/// At least 1, or an error once the deadline has passed.
function remainingMilliseconds(deadline: Int): Result<Int, HttpClientError> {
  return match clock.monotonicMilliseconds(unused: 0) {
    Err(error) => invalid(message: "cannot read the monotonic clock: " + inspect(error)),
    Ok(now) => if (now >= deadline) {
      produce invalid(message: timedOut)
    } else {
      produce Ok(minus(left: deadline, right: now))
    },
  }
}

function remainingWait(deadline: Int): Result<WaitTimeout, HttpClientError> {
  let milliseconds = try remainingMilliseconds(deadline: deadline)
  return match net.waitTimeout(milliseconds: milliseconds) {
    Ok(timeout) => Ok(timeout),
    Err(error) => invalid(message: inspect(error)),
  }
}

// Offsets, sizes and millisecond deadlines here are bounded far below the
// integer range, so overflow is a broken invariant.
function plus(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => left,
  }
}

function minus(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => left,
  }
}

function exchange(
  transport: =Transport,
  request: PooledRequest,
  deadline: Int,
): =ExchangeStep {
  return match sendTransport(
    transport: transport,
    contents: request.message,
    deadline: deadline,
  ) {
    TransportSendFailed(message) => ExchangeFailed(message: message, at: BeforeResponse),
    TransportSent(=sent) => readResponse(
      transport: sent,
      buffer: bytes.empty,
      scanned: 0,
      headBytes: 0,
      reuse: Reusable,
      request: request,
      deadline: deadline,
    ),
  }
}

/// A response this client will not accept: its connection cannot be trusted
/// to be at a message boundary.
function rejectResponse(transport: =Transport, message: String): =ExchangeStep {
  discardTransport(transport: transport)
  return ExchangeFailed(message: message, at: DuringResponse)
}

/// The exchange already failed, and peers commonly end TCP without a TLS
/// close_notify, so a close error adds nothing to the reported failure.
function discardSession(session: =TlsStream): void {
  return match tls.close(stream: session) {
    Ok(_) => void,
    Err(_) => void,
  }
}

function discardTransport(transport: =Transport): void {
  return match transport {
    PlainTransport(=reactor, _) => releaseReactor(reactor: reactor),
    TlsTransport(=session) => discardSession(session: session),
  }
}

/// Read heads until the final one, skipping 1xx responses. `scanned` is where
/// the search for the end of the head resumes, and `headBytes` counts the
/// heads already skipped, so together they stay within one bound. `reuse` is
/// what those heads left of the connection.
function readResponse(
  transport: =Transport,
  buffer: Bytes,
  scanned: Int,
  headBytes: Int,
  reuse: PoolReuse,
  request: PooledRequest,
  deadline: Int,
): =ExchangeStep {
  let length = bytes.length(of: buffer)
  return match bytes.indexOf(in: buffer, needle: headEnd, from: scanned) {
    None => if (plus(left: headBytes, right: length) > maximumResponseHeadBytes) {
      produce rejectResponse(
        transport: transport,
        message: "HTTP response headers exceed 262144 bytes",
      )
    } else {
      produce match receiveTransport(transport: transport, deadline: deadline) {
        TransportReceiveFailed(message) => ExchangeFailed(
          message: message,
          at: if (length == 0 && headBytes == 0) {
            produce BeforeResponse
          } else {
            produce DuringResponse
          },
        ),
        TransportEnd(=ended) => {
          discardTransport(transport: ended)
          produce ExchangeFailed(
            message: "server closed the connection before a complete HTTP response head",
            at: if (length == 0 && headBytes == 0) {
              produce BeforeResponse
            } else {
              produce DuringResponse
            },
          )
        },
        TransportData(=next, chunk) => readResponse(
          transport: next,
          buffer: bytes.concat(left: buffer, right: chunk),
          // The terminator may straddle the two reads.
          scanned: if (length > 3) {
            produce minus(left: length, right: 3)
          } else {
            produce 0
          },
          headBytes: headBytes,
          reuse: reuse,
          request: request,
          deadline: deadline,
        ),
      }
    },
    Some(end) => {
      let bodyAt = plus(left: end, right: 4)
      let consumed = plus(left: headBytes, right: bodyAt)
      produce if (consumed > maximumResponseHeadBytes) {
        produce rejectResponse(
          transport: transport,
          message: "HTTP response headers exceed 262144 bytes",
        )
      } else {
        produce match parsePooledHead(
          head: bytes.slice(of: buffer, from: 0, to: end),
          method: request.method,
        ) {
          Err(error) => rejectResponse(transport: transport, message: error.message),
          Ok(InterimHead(later)) => readResponse(
            transport: transport,
            buffer: bytes.slice(of: buffer, from: bodyAt, to: length),
            scanned: 0,
            headBytes: consumed,
            reuse: protocol.carryReuse(earlier: reuse, later: later),
            request: request,
            deadline: deadline,
          ),
          Ok(FinalHead(head)) => readBody(
            transport: transport,
            buffer: buffer,
            at: bodyAt,
            head: head,
            headReuse: protocol.carryReuse(earlier: reuse, later: head.reuse),
            maximumResponseBytes: request.maximumResponseBytes,
            deadline: deadline,
          ),
        }
      }
    },
  }
}

function readBody(
  transport: =Transport,
  buffer: Bytes,
  at: Int,
  head: FinalHeadParts,
  headReuse: PoolReuse,
  maximumResponseBytes: Int,
  deadline: Int,
): =ExchangeStep {
  let =body = match head.framing {
    NoBody => BodyRead(transport: transport, buffer: buffer, at: at, reversedBody: []),
    FixedLength => {
      produce match head.contentLength {
        None => {
          discardTransport(transport: transport)
          produce BodyFailed(message: "fixed-length HTTP response has no Content-Length")
        },
        Some(length) => if (length > maximumResponseBytes) {
          discardTransport(transport: transport)
          produce BodyFailed(message: bodyTooLarge)
        } else {
          produce readExactly(
            transport: transport,
            buffer: buffer,
            at: at,
            remaining: length,
            reversedBody: [],
            deadline: deadline,
          )
        },
      }
    },
    Chunked => readPooledChunks(
      transport: transport,
      buffer: buffer,
      at: at,
      reversedBody: [],
      room: maximumResponseBytes,
      deadline: deadline,
    ),
    CloseDelimited => readToEnd(
      transport: transport,
      buffer: buffer,
      at: at,
      reversedBody: [],
      room: maximumResponseBytes,
      deadline: deadline,
    ),
  }
  return match body {
    BodyFailed(message) => ExchangeFailed(message: message, at: DuringResponse),
    BodyRead(=finished, rest, end, reversedBody) => Exchanged(
      transport: finished,
      response: ClientResponse(
        status: head.status,
        headerBlock: head.headerBlock,
        body: bytes.concatAll(chunks: list.reverse(of: reversedBody)),
      ),
      reuse: protocol.finalPoolReuse(
        framing: head.framing,
        headReuse: headReuse,
        // The request was sent whole before its response was read.
        uploadCompleted: UploadComplete,
        // Bytes past the response would be taken for the start of the next one.
        transportClean: if (end == bytes.length(of: rest)) {
          produce TransportClean
        } else {
          produce TransportDirty
        },
      ),
    ),
  }
}

let bodyTooLarge: String = "HTTP response body exceeded maximumResponseBytes"

function readExactly(
  transport: =Transport,
  buffer: Bytes,
  at: Int,
  remaining: Int,
  reversedBody: List<Bytes>,
  deadline: Int,
): =BodyStep {
  if (remaining == 0) {
    return BodyRead(transport: transport, buffer: buffer, at: at, reversedBody: reversedBody)
  }
  let length = bytes.length(of: buffer)
  let available = minus(left: length, right: at)
  if (available > 0) {
    let taken = if (available > remaining) { produce remaining } else { produce available }
    let end = plus(left: at, right: taken)
    return readExactly(
      transport: transport,
      buffer: buffer,
      at: end,
      remaining: minus(left: remaining, right: taken),
      reversedBody: list.prepend(
        item: bytes.slice(of: buffer, from: at, to: end),
        onto: reversedBody,
      ),
      deadline: deadline,
    )
  }
  return match receiveTransport(transport: transport, deadline: deadline) {
    TransportReceiveFailed(message) => BodyFailed(message: message),
    TransportEnd(=ended) => {
      discardTransport(transport: ended)
      produce BodyFailed(message: "server closed the connection inside an HTTP response body")
    },
    TransportData(=next, chunk) => readExactly(
      transport: next,
      buffer: chunk,
      at: 0,
      remaining: remaining,
      reversedBody: reversedBody,
      deadline: deadline,
    ),
  }
}

/// A body delimited by the end of the connection. Over TLS only close_notify
/// ends it; a bare TCP close is a read failure, so truncation is detected.
function readToEnd(
  transport: =Transport,
  buffer: Bytes,
  at: Int,
  reversedBody: List<Bytes>,
  room: Int,
  deadline: Int,
): =BodyStep {
  let length = bytes.length(of: buffer)
  let available = minus(left: length, right: at)
  if (available > room) {
    discardTransport(transport: transport)
    return BodyFailed(message: bodyTooLarge)
  }
  let collected = list.prepend(
    item: bytes.slice(of: buffer, from: at, to: length),
    onto: reversedBody,
  )
  return match receiveTransport(transport: transport, deadline: deadline) {
    TransportReceiveFailed(message) => BodyFailed(message: message),
    TransportEnd(=ended) => BodyRead(
      transport: ended,
      buffer: bytes.empty,
      at: 0,
      reversedBody: collected,
    ),
    TransportData(=next, chunk) => readToEnd(
      transport: next,
      buffer: chunk,
      at: 0,
      reversedBody: collected,
      room: minus(left: room, right: available),
      deadline: deadline,
    ),
  }
}

/// RFC 9112 section 7.1. `room` is how much more body the caller accepts.
function readPooledChunks(
  transport: =Transport,
  buffer: Bytes,
  at: Int,
  reversedBody: List<Bytes>,
  room: Int,
  deadline: Int,
): =BodyStep {
  return match readLine(transport: transport, buffer: buffer, at: at, deadline: deadline) {
    LineFailed(message) => BodyFailed(message: message),
    LineRead(=afterSize, sized, dataAt, line) => match chunkSize(line: line) {
      None => {
        discardTransport(transport: afterSize)
        produce BodyFailed(message: "invalid HTTP chunk size")
      },
      Some(0) => skipTrailers(
        transport: afterSize,
        buffer: sized,
        at: dataAt,
        reversedBody: reversedBody,
        room: maximumResponseHeadBytes,
        deadline: deadline,
      ),
      Some(size) => if (size > room) {
        discardTransport(transport: afterSize)
        produce BodyFailed(message: bodyTooLarge)
      } else {
        produce match readExactly(
          transport: afterSize,
          buffer: sized,
          at: dataAt,
          remaining: size,
          reversedBody: reversedBody,
          deadline: deadline,
        ) {
          BodyFailed(message) => BodyFailed(message: message),
          BodyRead(=afterData, filled, dataEnd, collected) => match readLine(
            transport: afterData,
            buffer: filled,
            at: dataEnd,
            deadline: deadline,
          ) {
            LineFailed(message) => BodyFailed(message: message),
            LineRead(=afterChunk, rest, next, terminator) => if (
              bytes.length(of: terminator) == 0
            ) {
              produce readPooledChunks(
                transport: afterChunk,
                buffer: rest,
                at: next,
                reversedBody: collected,
                room: minus(left: room, right: size),
                deadline: deadline,
              )
            } else {
              discardTransport(transport: afterChunk)
              produce BodyFailed(message: "HTTP chunk is longer than its declared size")
            },
          },
        }
      },
    },
  }
}

/// Trailer fields are discarded: none of them may change the framing.
function skipTrailers(
  transport: =Transport,
  buffer: Bytes,
  at: Int,
  reversedBody: List<Bytes>,
  room: Int,
  deadline: Int,
): =BodyStep {
  return match readLine(transport: transport, buffer: buffer, at: at, deadline: deadline) {
    LineFailed(message) => BodyFailed(message: message),
    LineRead(=next, rest, end, line) => {
      let used = plus(left: bytes.length(of: line), right: 2)
      produce if (used == 2) {
        produce BodyRead(transport: next, buffer: rest, at: end, reversedBody: reversedBody)
      } else if (used > room) {
        discardTransport(transport: next)
        produce BodyFailed(message: "HTTP trailers exceed 262144 bytes")
      } else {
        produce skipTrailers(
          transport: next,
          buffer: rest,
          at: end,
          reversedBody: reversedBody,
          room: minus(left: room, right: used),
          deadline: deadline,
        )
      }
    },
  }
}

/// One CRLF-terminated line without its terminator. A bare CR or LF, or a
/// NUL, is an error: implementations disagree on whether it ends the line, which is how
/// chunked messages are smuggled.
function readLine(
  transport: =Transport,
  buffer: Bytes,
  at: Int,
  deadline: Int,
): =LineStep {
  return match bytes.indexOf(in: buffer, needle: crlf, from: at) {
    Some(end) => {
      let line = bytes.slice(of: buffer, from: at, to: end)
      produce if (bytes.length(of: line) > maximumChunkLineBytes || forbiddenOctets(in: line) > 0) {
        discardTransport(transport: transport)
        produce LineFailed(message: "invalid HTTP chunk line")
      } else {
        produce LineRead(
          transport: transport,
          buffer: buffer,
          at: plus(left: end, right: 2),
          line: line,
        )
      }
    },
    None => {
      let unread = bytes.slice(of: buffer, from: at, to: bytes.length(of: buffer))
      produce if (bytes.length(of: unread) > maximumChunkLineBytes) {
        discardTransport(transport: transport)
        produce LineFailed(message: "invalid HTTP chunk line")
      } else {
        produce match receiveTransport(transport: transport, deadline: deadline) {
          TransportReceiveFailed(message) => LineFailed(message: message),
          TransportEnd(=ended) => {
            discardTransport(transport: ended)
            produce LineFailed(
              message: "server closed the connection inside a chunked HTTP response",
            )
          },
          TransportData(=next, chunk) => readLine(
            transport: next,
            buffer: bytes.concat(left: unread, right: chunk),
            at: 0,
            deadline: deadline,
          ),
        }
      }
    },
  }
}

/// Whether a line that was split on CRLF still contains CR, LF or NUL.
function forbiddenOctets(in: Bytes): Int {
  let carriageReturn = bytes.indexOf(in: in, needle: bytes.u8(of: 13), from: 0)
  let lineFeed = bytes.indexOf(in: in, needle: bytes.u8(of: 10), from: 0)
  let nul = bytes.indexOf(in: in, needle: bytes.u8(of: 0), from: 0)
  return if (carriageReturn == None && lineFeed == None && nul == None) {
    produce 0
  } else {
    produce 1
  }
}

/// chunk-size [ BWS ";" chunk-ext ]
function chunkSize(line: Bytes): Option<Int> {
  let end = digitsEnd(of: line, at: 0, radix: 16)
  let extension = skipBlanks(of: line, at: end)
  let extended = match bytes.readU8(of: line, at: extension) {
    Ok(59) => true,
    _ => false,
  }
  return if (end == bytes.length(of: line) || extended) {
    produce digits(of: line, from: 0, to: end, radix: 16)
  } else {
    produce None
  }
}

function skipBlanks(of: Bytes, at: Int): Int {
  return match bytes.readU8(of: of, at: at) {
    Ok(32) | Ok(9) => skipBlanks(of: of, at: plus(left: at, right: 1)),
    _ => at,
  }
}

function digitsEnd(of: Bytes, at: Int, radix: Int): Int {
  return match digitAt(of: of, at: at, radix: radix) {
    None => at,
    Some(_) => digitsEnd(of: of, at: plus(left: at, right: 1), radix: radix),
  }
}

/// The number spelled by exactly the digits in [from, to), or None when there
/// are none, one is invalid, or there are more than 12.
function digits(of: Bytes, from: Int, to: Int, radix: Int): Option<Int> {
  let count = minus(left: to, right: from)
  return if (count < 1 || count > 12) {
    produce None
  } else {
    produce digitsFrom(of: of, at: from, to: to, radix: radix, value: 0)
  }
}

function digitsFrom(of: Bytes, at: Int, to: Int, radix: Int, value: Int): Option<Int> {
  if (at == to) {
    return Some(value)
  }
  return match digitAt(of: of, at: at, radix: radix) {
    None => None,
    Some(digit) => match value * radix {
      Err(_) => None,
      Ok(scaled) => digitsFrom(
        of: of,
        at: plus(left: at, right: 1),
        to: to,
        radix: radix,
        value: plus(left: scaled, right: digit),
      ),
    },
  }
}

function digitAt(of: Bytes, at: Int, radix: Int): Option<Int> {
  return match bytes.readU8(of: of, at: at) {
    Err(_) => None,
    Ok(code) => if (code >= 48 && code <= 57) {
      produce Some(minus(left: code, right: 48))
    } else if (radix == 16 && code >= 97 && code <= 102) {
      produce Some(minus(left: code, right: 87))
    } else if (radix == 16 && code >= 65 && code <= 70) {
      produce Some(minus(left: code, right: 55))
    } else {
      produce None
    },
  }
}

/// Parse a status line and header lines, without the final empty line.
function parsePooledHead(head: Bytes, method: PooledMethod): Result<PooledResponseHead, HttpClientError> {
  let decoded = match bytes.toUtf8(of: head) {
    None => invalid(message: "HTTP response headers are not valid UTF-8"),
    Some(value) => Ok(value),
  }
  let text = try decoded
  return match string.split(of: text, separator: "\u{D}\n") {
    [] => invalid(message: "HTTP response head is empty"),
    [statusLine, ...lines] => {
      let version = string.slice(of: statusLine, from: 0, to: 9)
      let encoded = bytes.fromUtf8(of: statusLine)
      let separator = bytes.readU8(of: encoded, at: 12)
      let validEnd = separator == Ok(32) || bytes.length(of: encoded) == 12
      let status = match digits(of: encoded, from: 9, to: 12, radix: 10) {
        Some(value) => value,
        None => 0,
      }
      produce if ((version != "HTTP/1.1 " && version != "HTTP/1.0 ") || !validEnd
        || status < 100 || forbiddenOctets(in: encoded) > 0) {
        produce invalid(message: "invalid HTTP response status line")
      } else {
        let fields = try readFields(
          lines: lines,
          fields: HeadFields(contentLength: None, reversedEvents: []),
        )
        produce match protocol.resolveResponseHead(
          method: protocolMethod(method: method),
          version: if (version == "HTTP/1.0 ") { produce Http10 } else { produce Http11 },
          status: statusClass(status: status),
          headers: list.reverse(of: fields.reversedEvents),
        ) {
          RejectedResponse(reason) => invalid(message: rejectionMessage(reason: reason)),
          InterimResponse(reuse) => Ok(InterimHead(reuse: reuse)),
          FinalResponse(framing, reuse) => Ok(FinalHead(head: FinalHeadParts(
            status: status,
            headerBlock: headerText(lines: lines),
            framing: framing,
            contentLength: fields.contentLength,
            reuse: reuse,
          ))),
        }
      }
    },
  }
}

function headerText(lines: List<String>): String {
  return match lines {
    [] => "",
    _ => string.join(items: lines, separator: "\u{D}\n") + "\u{D}\n",
  }
}

/// `status` has three digits and is at least 100.
function statusClass(status: Int): StatusClass {
  return match status {
    100 => Interim100,
    101 => SwitchingProtocols101,
    204 => NoContent204,
    300 => Redirect300,
    301 => Redirect301,
    302 => Redirect302,
    303 => Redirect303,
    304 => NotModified304,
    307 => Redirect307,
    308 => Redirect308,
    _ => if (status < 200) {
      produce OtherInterim1xx
    } else if (status < 300) {
      produce Success2xx
    } else {
      produce OtherFinal
    },
  }
}

function rejectionMessage(reason: RejectReason): String {
  return match reason {
    InvalidContentLength => "invalid HTTP Content-Length",
    ConflictingContentLength => "conflicting HTTP Content-Length values",
    UnsupportedTransferCoding => "unsupported HTTP Transfer-Encoding",
    RepeatedTransferCoding => "repeated HTTP Transfer-Encoding",
    ConflictingFraming => "HTTP response has conflicting message framing",
    CodingBeforeHttp11 => "HTTP/1.0 response has a Transfer-Encoding",
    UnrequestedProtocolSwitch => "server switched protocols without being asked to",
  }
}

function readFields(
  lines: List<String>,
  fields: HeadFields,
): Result<HeadFields, HttpClientError> {
  return match lines {
    [] => Ok(fields),
    [line, ...rest] => {
      let next = try readField(line: line, fields: fields)
      produce readFields(lines: rest, fields: next)
    },
  }
}

/// A line without a valid field name directly before its colon is rejected,
/// which covers obsolete line folding and whitespace before the colon.
function readField(line: String, fields: HeadFields): Result<HeadFields, HttpClientError> {
  // `http.header` checks this too, but refuses the framing fields below.
  if (forbiddenOctets(in: bytes.fromUtf8(of: line)) > 0) {
    return invalid(message: "HTTP response header contains CR, LF, or NUL")
  }
  let colon = match string.indexOf(of: line, needle: ":", from: 0) {
    None => 0,
    Some(at) => at,
  }
  let name = asciiLowerCase(text: string.slice(of: line, from: 0, to: colon))
  let value = trimBlanks(text: string.slice(
    of: line,
    from: plus(left: colon, right: 1),
    to: string.length(of: line),
  ))
  return match name {
    "content-length" => Ok(readContentLength(value: value, fields: fields)),
    "transfer-encoding" => Ok(sawHeader(fields: fields, event: SeenTransferEncoding(
      coding: if (asciiLowerCase(text: value) == "chunked") {
        produce CodingChunked
      } else {
        produce CodingOther
      },
    ))),
    "connection" => Ok(sawHeader(fields: fields, event: SeenConnection(
      token: match asciiLowerCase(text: value) {
        "keep-alive" => ConnKeepAlive,
        "close" => ConnClose,
        // A list of options is not taken apart: at least one is not keep-alive,
        // or the line is unusual enough to close after.
        _ => ConnOther,
      },
    ))),
    _ => match http.header(name: name, value: value) {
      Ok(_) => Ok(sawHeader(fields: fields, event: SeenOtherHeader)),
      Err(HttpError(message)) => invalid(message: "invalid HTTP response header: " + message),
    },
  }
}

function sawHeader(fields: HeadFields, event: HeaderEvent): HeadFields {
  return HeadFields(
    contentLength: fields.contentLength,
    reversedEvents: list.prepend(item: event, onto: fields.reversedEvents),
  )
}

function readContentLength(value: String, fields: HeadFields): HeadFields {
  let encoded = bytes.fromUtf8(of: value)
  return match digits(of: encoded, from: 0, to: bytes.length(of: encoded), radix: 10) {
    None => sawHeader(fields: fields, event: SeenInvalidContentLength),
    Some(length) => match fields.contentLength {
      Some(earlier) => sawHeader(fields: fields, event: if (earlier == length) {
        produce SeenValidContentLength(kind: lengthKind(length: length))
      } else {
        produce SeenConflictingContentLength
      }),
      None => HeadFields(
        contentLength: Some(length),
        reversedEvents: list.prepend(
          item: SeenValidContentLength(kind: lengthKind(length: length)),
          onto: fields.reversedEvents,
        ),
      ),
    },
  }
}

function lengthKind(length: Int): LengthKind {
  return if (length == 0) { produce LengthZero } else { produce LengthPositive }
}

/// Text that is not ASCII is returned unchanged, so it can never equal an ASCII
/// token: Unicode lowercasing would turn U+212A (Kelvin sign) into "k".
function asciiLowerCase(text: String): String {
  return if (string.length(of: text) == string.utf8ByteLength(of: text)) {
    produce string.toLowerCase(of: text)
  } else {
    produce text
  }
}

/// Optional whitespace around a field value is SP and HTAB only.
function trimBlanks(text: String): String {
  let encoded = bytes.fromUtf8(of: text)
  let from = skipBlanks(of: encoded, at: 0)
  let to = blanksBefore(of: encoded, end: bytes.length(of: encoded), from: from)
  return match bytes.toUtf8(of: bytes.slice(of: encoded, from: from, to: to)) {
    Some(value) => value,
    None => "",
  }
}

function blanksBefore(of: Bytes, end: Int, from: Int): Int {
  if (end <= from) {
    return from
  }
  let last = minus(left: end, right: 1)
  return match bytes.readU8(of: of, at: last) {
    Ok(32) | Ok(9) => blanksBefore(of: of, end: last, from: from),
    _ => end,
  }
}
