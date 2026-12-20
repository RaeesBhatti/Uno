// Optional native application serving. Transport, parsing and response framing
// remain owned by posix:http_server, posix:net and uno:http.
import "uno:http" as http
import { type Request, type Response, Head } from "uno:http"
import "posix:http_server" as native
import {
  type =Server,
  ServerPort,
  ServerPortFailed,
  EventReady,
  ServerWaitTimedOut,
  ServerFailed,
  ActionAccepted,
  ActionRejected,
  ClientConnected,
  ClientClosed,
  HttpRequest,
  HttpRejected,
  HttpStreamingRequest,
  ProtocolError,
  ResponseTooLarge,
} from "posix:http_server"
import { type BindAddress, type Capacity, type Backlog, type WaitTimeout, type Connection } from "posix:net"
import "posix:io"

export type Error = Error(operation: String, context: String, message: String)
export type IdlePolicy = | WaitForRequests | StopWhenIdle
export type Config = Config(
  private address: BindAddress,
  private capacity: Capacity,
  private backlog: Backlog,
  private waitTimeout: WaitTimeout,
  private idle: IdlePolicy,
  private maximumResponseBytes: Int,
)
export type =Running = Running(private server: =Server, private config: Config)
export type =Opened = Opened(running: =Running, port: Int)
export type RequestContext<State> = RequestContext(state: State, request: Request)
export type Transition<State> = Transition(state: State, response: Response)

/// Network values must come from the validated posix:net constructors. The
/// response limit includes headers and the entire GET representation for HEAD.
export function config(
  address: BindAddress,
  capacity: Capacity,
  backlog: Backlog,
  waitTimeout: WaitTimeout,
  idle: IdlePolicy,
  maximumResponseBytes: Int,
): Result<Config, Error> {
  if (maximumResponseBytes < 1) {
    let error = Error(
      operation: "web.config", context: "configuration",
      message: "maximumResponseBytes must be positive",
    )
    io.eprint(message: inspect(error))
    return Err(error)
  }
  return Ok(Config(
    address: address, capacity: capacity, backlog: backlog,
    waitTimeout: waitTimeout, idle: idle,
    maximumResponseBytes: maximumResponseBytes,
  ))
}

/// Open exactly one native Server and return its actual port, including when
/// the caller deliberately binds port zero. No socket owner reaches a handler.
export function open(config: Config): Result<=Opened, Error> {
  return match native.create(
    capacity: config.capacity, address: config.address, backlog: config.backlog,
  ) {
    Err(cause) => {
      let error = Error(
        operation: "web.open",
        context: "address=" + inspect(config.address) + " capacity=" + inspect(config.capacity)
          + " backlog=" + inspect(config.backlog),
        message: inspect(cause),
      )
      io.eprint(message: inspect(error))
      produce Err(error)
    },
    Ok(=server) => match native.localPort(server: server) {
      ServerPortFailed(=next, cause) => fail(
        server: next,
        error: Error(operation: "web.localPort", context: "listener", message: inspect(cause)),
      ),
      ServerPort(=next, port) => Ok(Opened(
        running: Running(server: next, config: config), port: port,
      )),
    },
  }
}

export function close(running: =Running): Result<void, Error> {
  let Running(=server, _) = running
  return closeServer(server: server)
}

/// Requests run serially. Only an accepted response publishes the handler's
/// complete next state. Errors terminate serving and close all registrations;
/// external effects performed by a handler cannot be rolled back by this API.
export async function serve<State>(
  running: =Running,
  state: State,
  handle: (context: RequestContext<State>) => AsyncResult<Transition<State>, Error>,
  date: (unused: void) => Result<String, Error>,
): AsyncResult<State, Error> {
  let Running(=server, config) = running
  return match native.next(server: server, timeout: config.waitTimeout) {
    ServerFailed(=next, cause) => fail(
      server: next,
      error: Error(operation: "web.next", context: "listener and active connections", message: inspect(cause)),
    ),
    ServerWaitTimedOut(=next) => match config.idle {
      StopWhenIdle => match closeServer(server: next) {
        Err(error) => Err(error),
        Ok(_) => Ok(state),
      },
      WaitForRequests => await serve(
        running: Running(server: next, config: config),
        state: state, handle: handle, date: date,
      ),
    },
    EventReady(=next, event) => match event {
      ClientConnected(_) | ClientClosed(_) => await serve(
        running: Running(server: next, config: config),
        state: state, handle: handle, date: date,
      ),
      HttpRequest(connection, request) => {
        let context = requestContext(connection: connection, request: request)
        produce match await handle(context: RequestContext(state: state, request: request)) {
          Err(cause) => fail(
            server: next,
            error: Error(operation: "web.handle", context: context, message: inspect(cause)),
          ),
          Ok(Transition(after, response)) => await send(
            server: next, config: config, connection: connection,
            request: Some(request), response: response, context: context,
            state: after, handle: handle, date: date,
          ),
        }
      },
      HttpRejected(connection, cause) => {
        let context = "connection=" + inspect(connection) + " malformed HTTP request"
        io.eprint(message: "web.reject " + context + " error=" + inspect(cause))
        produce match http.textResponse(
          status: 400, reason: "Bad Request", contentType: "text/plain; charset=utf-8",
          body: "Bad Request\n",
        ) {
          Err(error) => fail(server: next, error: Error(
            operation: "web.reject", context: context, message: inspect(error),
          )),
          Ok(response) => await send(
            server: next, config: config, connection: connection,
            request: None, response: response, context: context,
            state: state, handle: handle, date: date,
          ),
        }
      },
      HttpStreamingRequest(connection, request, framing) => {
        let context = requestContext(connection: connection, request: request)
        io.eprint(message: "web.reject " + context + " unsupported streaming body=" + inspect(framing))
        produce match http.textResponse(
          status: 413, reason: "Content Too Large", contentType: "text/plain; charset=utf-8",
          body: "Streaming request bodies are not accepted\n",
        ) {
          Err(error) => fail(server: next, error: Error(
            operation: "web.reject", context: context, message: inspect(error),
          )),
          Ok(response) => await send(
            server: next, config: config, connection: connection,
            request: Some(request), response: response, context: context,
            state: state, handle: handle, date: date,
          ),
        }
      },
      other => fail(server: next, error: Error(
        operation: "web.next", context: inspect(other),
        message: "unexpected event for an HTTP-only application server",
      )),
    },
  }
}

async function send<State>(
  server: =Server,
  config: Config,
  connection: Connection,
  request: Option<Request>,
  response: Response,
  context: String,
  state: State,
  handle: (context: RequestContext<State>) => AsyncResult<Transition<State>, Error>,
  date: (unused: void) => Result<String, Error>,
): AsyncResult<State, Error> {
  return match date(unused: void) {
    Err(cause) => fail(server: server, error: Error(
      operation: "web.date", context: context, message: inspect(cause),
    )),
    Ok(timestamp) => {
      // posix:http_server formats once, validating the response and measuring
      // the bounded wire representation (the complete GET representation for
      // HEAD) before anything is queued.
      let limit = config.maximumResponseBytes
      let =action = match request {
        Some(value) => match value.method {
          Head => native.respondHeadWithin(
            server: server, connection: connection, response: response,
            date: timestamp, maximumBytes: limit,
          ),
          _ => native.respondWithin(
            server: server, connection: connection, response: response,
            date: timestamp, maximumBytes: limit,
          ),
        },
        None => native.respondWithin(
          server: server, connection: connection, response: response,
          date: timestamp, maximumBytes: limit,
        ),
      }
      produce match action {
        ActionRejected(=next, ResponseTooLarge(_, _)) => fail(server: next, error: Error(
          operation: "web.response", context: context,
          message: "serialized response exceeds maximumResponseBytes",
        )),
        ActionRejected(=next, ProtocolError(cause)) => fail(server: next, error: Error(
          operation: "web.response", context: context, message: inspect(cause),
        )),
        ActionRejected(=next, cause) => fail(server: next, error: Error(
          operation: "web.respond", context: context, message: inspect(cause),
        )),
        ActionAccepted(=next) => await serve(
          running: Running(server: next, config: config),
          state: state, handle: handle, date: date,
        ),
      }
    },
  }
}

function requestContext(connection: Connection, request: Request): String {
  return "connection=" + inspect(connection) + " method=" + inspect(request.method)
    + " path=" + inspect(request.path) + " query=" + inspect(request.query)
}

function closeServer(server: =Server): Result<void, Error> {
  return match native.close(server: server) {
    Ok(_) => Ok(void),
    Err(cause) => {
      let error = Error(operation: "web.close", context: "listener and active connections", message: inspect(cause))
      io.eprint(message: inspect(error))
      produce Err(error)
    },
  }
}

function fail<T>(server: =Server, error: Error): Result<T, Error> {
  io.eprint(message: inspect(error))
  return match closeServer(server: server) {
    Ok(_) => Err(error),
    Err(cleanup) => Err(Error(
      operation: error.operation, context: error.context,
      message: error.message + "; cleanup failed: " + inspect(cleanup),
    )),
  }
}
