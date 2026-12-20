// posix:http_client — bounded asynchronous HTTPS over the shared reactor.
// A native worker owns DNS, OpenSSL 3 TLS verification, and HTTP/1.1 framing;
// completion is delivered through a generation-checked reactor registration.
// Certificate and hostname verification are mandatory. Deployments using a
// private PKI may explicitly set UNO_TLS_CA_BUNDLE to a PEM trust bundle;
// otherwise the host system roots are used.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:list" as list
import "uno:string"
import "posix:env" as env
import "posix:http_transfer_worker" as transferKernel
import {
  type Config,
  type =TransferTask,
  Config,
  KernelStarted,
  KernelStartFailed,
  KernelFinished,
  KernelFinishFailed,
  KernelCancelled,
  KernelCancelFailed,
} from "posix:http_transfer_worker"
import "posix:net" as net
import {
  type =Reactor,
  type Event,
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
} from "posix:net"
import "posix:stream" as stream
import {
  type =ReadStream,
  type =WriteStream,
  StreamWriteProgress,
  StreamWriteWouldBlock,
  StreamWriteFailed,
  StreamClosed,
  StreamCloseFailed,
} from "posix:stream"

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
/// dispatchers such as Tilda Station; it does not read proxy environment
/// variables and has no implicit credentials.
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
  // Long-running coding-model turns can legitimately take several minutes.
  // Ten minutes matches Tilda's legacy model boundary while remaining finite,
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

export function start(reactor: =Reactor, request: ClientRequest): =StartStep {
  let ClientRequest(
    method, url, headerBlock, body, timeoutMilliseconds, maximumResponseBytes,
    maximumRedirects, proxyUrl, proxyHeaderBlock,
  ) = request
  let requestBytes = bytes.length(of: body)
  let caBundle = match env.get(name: "UNO_TLS_CA_BUNDLE") {
    None => "",
    Some(path) => path,
  }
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
    decompressResponse: true,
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
      active: true,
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
  return if (char == "\n" || char == string.fromCodePoint(of: 13)) {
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
