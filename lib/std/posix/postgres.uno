// posix:postgres — linear PostgreSQL v3 client over posix:socket or posix:tls.
// Framing and authentication are Uno code. The native boundary remains TCP,
// bounded waiting, bytes, and portable cryptographic kernels.

import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "uno:crypto" as crypto
import { type CryptoError, CryptoError } from "uno:crypto"
import "uno:int"
import "uno:list"
import "uno:postgres_wire" as wire
import {
  type Parameter,
  type Field,
  type ErrorField,
  type BackendMessage,
  type TransactionStatus,
  type WireError,
  AuthenticationRequest,
  AuthenticationOk,
  CleartextPassword,
  Sasl,
  SaslContinue,
  SaslFinal,
  UnsupportedAuthentication,
  ErrorResponse,
  NoticeResponse,
  ParameterStatus,
  BackendKeyData,
  ReadyForQuery,
  RowDescription,
  DataRow,
  CommandComplete,
  EmptyQueryResponse,
  ParseComplete,
  BindComplete,
  NoData,
  PortalSuspended,
  UnknownMessage,
  NeedMore,
  Decoded,
  DecodeFailed,
} from "uno:postgres_wire"
import "uno:string"
import "posix:socket" as tcp
import {
  type =Socket,
  type SocketHandle,
  SocketData,
  SocketEnd,
  SocketReadFailed,
  SocketWritten,
  SocketWriteFailed,
  SocketConnected,
  SocketConnectFailed,
  SocketDetached,
} from "posix:socket"
import "posix:tls" as tls
import {
  type =TlsStream,
  type TlsError,
  ClientConnected,
  ClientConnectFailed,
  TlsData,
  TlsEnd,
  TlsReadFailed,
  TlsWritten,
  TlsWriteFailed,
} from "posix:tls"
import "posix:net" as net
import {
  type =Reactor,
  type Event,
  type Connection,
  ConnectionReady,
  Readable,
  Writable,
} from "posix:net"
import { type SystemError } from "posix:system"

export type PostgresError =
  | Transport(error: SystemError)
  | Protocol(message: String)
  | Authentication(message: String)
  | Server(fields: List<ErrorField>)
  | Cryptography(message: String)
  | ConnectionClosed
  /// TLS setup, verification, or record-layer failure (`connectTls` only).
  | Tls(error: TlsError)
  /// The server answered SSLRequest with 'N'. `connectTls` never falls back
  /// to plaintext.
  | TlsRefused

/// Validated connection settings. Password and timeout are mandatory; there
/// are no environment-derived or silent defaults.
export type Config = Config(
  private host: String,
  private port: Int,
  private user: String,
  private password: String,
  private database: String,
  private timeoutMilliseconds: Int,
)

export type ConfigError = ConfigError(message: String)

/// TLS policy for `connectTls`: the server certificate must chain to
/// `caBundlePath` (a PEM bundle) or, when absent, the system roots, and must
/// name the configured host.
export type TlsConfig = TlsConfig(private caBundlePath: Option<String>)

export type Row = Row(cells: List<Option<Bytes>>)

export type QueryResult = QueryResult(
  fields: List<Field>,
  rows: List<Row>,
  commandTag: String,
  transactionStatus: TransactionStatus,
)

export type =Client = Client(
  private link: =Link,
  private buffer: Bytes,
  private transactionStatus: TransactionStatus,
)

/// Every recoverable query outcome returns the linear client. A transport or
/// protocol failure closes it and therefore cannot masquerade as reusable.
export type =QueryStep =
  | QuerySucceeded(client: =Client, result: QueryResult)
  | QueryRejected(client: =Client, fields: List<ErrorField>)
  | QueryInvalid(client: =Client, error: PostgresError)
  | QueryConnectionLost(error: PostgresError)

/// `PrepareRejected` leaves the statement undefined and the client usable.
export type =PrepareStep =
  | Prepared(client: =Client)
  | PrepareRejected(client: =Client, fields: List<ErrorField>)
  | PrepareInvalid(client: =Client, error: PostgresError)
  | PrepareConnectionLost(error: PostgresError)

export type =DeallocateStep =
  | Deallocated(client: =Client)
  | DeallocateRejected(client: =Client, fields: List<ErrorField>)
  | DeallocateInvalid(client: =Client, error: PostgresError)
  | DeallocateConnectionLost(error: PostgresError)

export type ClientClosed = | ClientClosed

/// Protocol state separated from the reactor. The constructor stays private;
/// `SharedPool` is the public linear owner and prevents concurrent reuse of a
/// PostgreSQL session.
type SharedSession = SharedSession(
  socket: SocketHandle,
  buffer: Bytes,
  transactionStatus: TransactionStatus,
)

type QueryPhase =
  | Sending(contents: Bytes, offset: Int)
  | Receiving

type QueryOperation = QueryOperation(
  session: SharedSession,
  phase: QueryPhase,
  fields: List<Field>,
  rows: List<Row>,
  commandTag: String,
  rejected: Option<List<ErrorField>>,
)

export type =SharedPool = SharedPool(
  private idle: List<SharedSession>,
  private active: Option<QueryOperation>,
)

export type =SharedPoolOpenStep =
  | SharedPoolOpened(reactor: =Reactor, pool: =SharedPool)
  /// Opening is all-or-nothing; the reactor is closed on failure because a
  /// partially authenticated pool cannot be represented as usable state.
  | SharedPoolOpenFailed(error: PostgresError)

export type =SharedQueryStartStep =
  | SharedQueryStarted(reactor: =Reactor, pool: =SharedPool)
  | SharedQueryBusy(reactor: =Reactor, pool: =SharedPool)
  | SharedQueryInvalid(
    reactor: =Reactor,
    pool: =SharedPool,
    error: PostgresError,
  )
  | SharedQueryConnectionLost(
    reactor: =Reactor,
    pool: =SharedPool,
    error: PostgresError,
  )

export type =SharedQueryPollStep =
  | SharedQueryPending(reactor: =Reactor, pool: =SharedPool)
  | SharedQuerySucceeded(
    reactor: =Reactor,
    pool: =SharedPool,
    result: QueryResult,
  )
  | SharedQueryRejected(
    reactor: =Reactor,
    pool: =SharedPool,
    fields: List<ErrorField>,
  )
  | SharedQueryFailed(
    reactor: =Reactor,
    pool: =SharedPool,
    error: PostgresError,
  )

export type =SharedPoolCloseStep =
  | SharedPoolClosed(reactor: =Reactor)
  | SharedPoolCloseFailed(reactor: =Reactor, error: PostgresError)

type =MessageStep =
  | MessageReceived(link: =Link, message: BackendMessage, rest: Bytes)
  | MessageFailed(error: PostgresError)

/// The byte stream under one PostgreSQL session. Protocol code is written
/// once against this transport.
type =Link =
  | Plain(socket: =Socket)
  | Encrypted(stream: =TlsStream, timeoutMilliseconds: Int)

type =ChunkStep =
  | Chunk(link: =Link, bytes: Bytes)
  | ChunkEnd(link: =Link)
  | ChunkFailed(error: PostgresError)

type =SendStep =
  | Sent(link: =Link)
  | SendFailed(error: PostgresError)

type =CommandStep =
  | CommandSucceeded(client: =Client)
  | CommandRejected(client: =Client, fields: List<ErrorField>)
  | CommandInvalid(client: =Client, error: PostgresError)
  | CommandConnectionLost(error: PostgresError)

/// Which acknowledgement a Parse + Sync or Close + Sync cycle must receive.
type StatementCommand =
  | Preparing
  | Deallocating

type ScramState = ScramState(
  clientFirstBare: String,
  serverFirst: String,
  serverNonce: String,
  expectedServerSignature: String,
)

type ScramAttributes = ScramAttributes(
  nonce: Option<String>,
  salt: Option<String>,
  iterations: Option<String>,
  verifier: Option<String>,
  error: Option<String>,
)

type ScramError = ScramError(message: String)

let maximumBufferedBytes: Int = 67108864
// CloseComplete ('3'), which uno:postgres_wire decodes as UnknownMessage.
let closeCompleteTag: Int = 51

export function config(
  host: String,
  port: Int,
  user: String,
  password: String,
  database: String,
  timeoutMilliseconds: Int,
): Result<Config, ConfigError> {
  if (string.length(of: host) == 0) {
    return Err(ConfigError(message: "PostgreSQL host must not be empty"))
  }
  if (port < 1 || port > 65535) {
    return Err(ConfigError(message: "PostgreSQL port must be between 1 and 65535"))
  }
  if (string.length(of: user) == 0) {
    return Err(ConfigError(message: "PostgreSQL user must not be empty"))
  }
  if (string.length(of: database) == 0) {
    return Err(ConfigError(message: "PostgreSQL database must not be empty"))
  }
  if (timeoutMilliseconds < 1 || timeoutMilliseconds > 86400000) {
    return Err(ConfigError(
      message: "PostgreSQL timeout must be between 1 and 86400000 milliseconds",
    ))
  }
  return Ok(Config(
    host: host,
    port: port,
    user: user,
    password: password,
    database: database,
    timeoutMilliseconds: timeoutMilliseconds,
  ))
}

export function tlsConfig(caBundlePath: Option<String>): Result<TlsConfig, ConfigError> {
  return match caBundlePath {
    None => Ok(TlsConfig(caBundlePath: None)),
    Some(path) => if (string.length(of: path) == 0
      || string.contains(of: path, substring: string.fromCodePoint(of: 0))) {
      produce Err(ConfigError(message: "PostgreSQL TLS CA bundle path must be non-empty and NUL-free"))
    } else {
      produce Ok(TlsConfig(caBundlePath: Some(path)))
    },
  }
}

/// TCP connect, startup, SCRAM/cleartext authentication, and startup drain
/// over plaintext. Use `connectTls` for an encrypted, verified session.
export async function connect(
  configuration: Config,
): AsyncResult<=Client, PostgresError> {
  let Config(
    host: host,
    port: port,
    user: user,
    password: password,
    database: database,
    timeoutMilliseconds: timeoutMilliseconds,
  ) = configuration
  return match tcp.connect(
    host: host,
    port: port,
    timeoutMilliseconds: timeoutMilliseconds,
  ) {
    Err(error) => Err(Transport(error: error)),
    Ok(=connected) => await startSession(
      link: Plain(socket: connected),
      user: user,
      password: password,
      database: database,
    ),
  }
}

/// TCP connect, PostgreSQL SSLRequest, then a TLS 1.2+ session verified
/// against the configured host (DNS name or IP literal) before startup and
/// authentication. A server that declines TLS is an error (`TlsRefused`);
/// there is never a plaintext fallback.
export async function connectTls(
  configuration: Config,
  tlsConfiguration: TlsConfig,
): AsyncResult<=Client, PostgresError> {
  let Config(
    host: host,
    port: port,
    user: user,
    password: password,
    database: database,
    timeoutMilliseconds: timeoutMilliseconds,
  ) = configuration
  let TlsConfig(caBundlePath: caBundlePath) = tlsConfiguration
  return match tls.clientConfig(serverName: host, caBundlePath: caBundlePath) {
    Err(error) => Err(Tls(error: error)),
    Ok(clientConfig) => match tcp.connect(
      host: host,
      port: port,
      timeoutMilliseconds: timeoutMilliseconds,
    ) {
      Err(error) => Err(Transport(error: error)),
      Ok(=connected) => match tcp.write(socket: connected, contents: wire.sslRequest()) {
        SocketWriteFailed(error) => Err(Transport(error: error)),
        // Read exactly one byte: anything the server sends after 'S' must
        // arrive inside TLS, never as injected plaintext.
        SocketWritten(=requested) => match tcp.read(socket: requested, maximumBytes: 1) {
          SocketReadFailed(error) => Err(Transport(error: error)),
          SocketEnd(=ended) => {
            let _ = tcp.close(socket: ended)
            produce Err(ConnectionClosed)
          },
          SocketData(=answered, reply) => match bytes.toIntList(of: reply) {
            [83] => match tls.connectClient(
              socket: answered,
              config: clientConfig,
              timeoutMilliseconds: timeoutMilliseconds,
            ) {
              ClientConnectFailed(error) => Err(Tls(error: error)),
              ClientConnected(=stream) => await startSession(
                link: Encrypted(stream: stream, timeoutMilliseconds: timeoutMilliseconds),
                user: user,
                password: password,
                database: database,
              ),
            },
            [78] => {
              let _ = tcp.close(socket: answered)
              produce Err(TlsRefused)
            },
            _ => {
              let _ = tcp.close(socket: answered)
              produce Err(Protocol(message: "unexpected PostgreSQL SSLRequest response"))
            },
          },
        },
      },
    },
  }
}

async function startSession(
  link: =Link,
  user: String,
  password: String,
  database: String,
): AsyncResult<=Client, PostgresError> {
  return match wire.startup(user: user, database: database) {
    Err(error) => {
      let _ = closeLink(link: link)
      produce Err(Protocol(message: error.message))
    },
    Ok(startup) => match send(link: link, contents: startup) {
      SendFailed(error) => Err(error),
      Sent(=afterStartup) => await authenticate(
        link: afterStartup,
        buffer: bytes.empty,
        user: user,
        password: password,
      ),
    },
  }
}

/// Establish one PostgreSQL session on an application-owned reactor during
/// startup, then return it as detached protocol state.
async function connectShared(
  reactor: =Reactor,
  configuration: Config,
): AsyncResult<=Client, PostgresError> {
  let Config(
    host: host,
    port: port,
    user: user,
    password: password,
    database: database,
    timeoutMilliseconds: timeoutMilliseconds,
  ) = configuration
  return match tcp.connectOn(
    reactor: reactor,
    host: host,
    port: port,
    timeoutMilliseconds: timeoutMilliseconds,
  ) {
    SocketConnectFailed(=remaining, error) => {
      let _ = net.close(reactor: remaining)
      produce Err(Transport(error: error))
    },
    SocketConnected(=connected) => await startSession(
      link: Plain(socket: connected),
      user: user,
      password: password,
      database: database,
    ),
  }
}

function detachShared(client: =Client): =SharedPoolOpenStep {
  let Client(link: =connected, buffer: buffer, transactionStatus: status) = client
  return match connected {
    Plain(=socket) => {
      let SocketDetached(reactor: =reactor, handle: handle) = tcp.detach(socket: socket)
      produce SharedPoolOpened(
        reactor: reactor,
        pool: SharedPool(
          idle: [SharedSession(socket: handle, buffer: buffer, transactionStatus: status)],
          active: None,
        ),
      )
    },
    // connectShared only establishes plaintext sessions; a TLS session owns
    // its engine and cannot be detached onto a shared reactor.
    Encrypted(=stream, _) => {
      let _ = tls.close(stream: stream)
      produce SharedPoolOpenFailed(error: Protocol(
        message: "TLS sessions cannot join a shared PostgreSQL pool",
      ))
    },
  }
}

/// Create the first nonblocking pool session on an existing reactor. Pool
/// growth is a Uno-level policy and can be layered without another runtime
/// primitive; the initial implementation intentionally starts with one
/// serialized PostgreSQL protocol stream.
export async function openSharedPool(
  reactor: =Reactor,
  configuration: Config,
): AsyncResult<=SharedPoolOpenStep, PostgresError> {
  return match await connectShared(reactor: reactor, configuration: configuration) {
    Err(error) => Ok(SharedPoolOpenFailed(error: error)),
    Ok(=client) => Ok(detachShared(client: client)),
  }
}

export function query(
  client: =Client,
  sql: String,
  parameters: List<Parameter>,
): =QueryStep {
  return runQuery(client: client, request: wire.query(sql: sql, parameters: parameters))
}

/// Parse `sql` once on the server as the statement `name` (1..63 UTF-8 bytes),
/// for repeated `executePrepared` calls on this client. The statement lasts
/// until `deallocate` or the end of the session; the server rejects a name
/// that is already in use.
export function prepare(client: =Client, name: String, sql: String): =PrepareStep {
  return match runCommand(
    client: client,
    request: wire.parseStatement(name: name, sql: sql),
    command: Preparing,
  ) {
    CommandSucceeded(=next) => Prepared(client: next),
    CommandRejected(=next, fields) => PrepareRejected(client: next, fields: fields),
    CommandInvalid(=next, error) => PrepareInvalid(client: next, error: error),
    CommandConnectionLost(error) => PrepareConnectionLost(error: error),
  }
}

/// `query` for a statement created by `prepare`: the server binds and runs it
/// without parsing the SQL again.
export function executePrepared(
  client: =Client,
  name: String,
  parameters: List<Parameter>,
): =QueryStep {
  return runQuery(
    client: client,
    request: wire.executePrepared(name: name, parameters: parameters),
  )
}

/// Drop a prepared statement. PostgreSQL also accepts a name that is not
/// prepared.
export function deallocate(client: =Client, name: String): =DeallocateStep {
  return match runCommand(
    client: client,
    request: wire.closeStatement(name: name),
    command: Deallocating,
  ) {
    CommandSucceeded(=next) => Deallocated(client: next),
    CommandRejected(=next, fields) => DeallocateRejected(client: next, fields: fields),
    CommandInvalid(=next, error) => DeallocateInvalid(client: next, error: error),
    CommandConnectionLost(error) => DeallocateConnectionLost(error: error),
  }
}

function runQuery(client: =Client, request: Result<Bytes, WireError>): =QueryStep {
  return match request {
    Err(error) => QueryInvalid(client: client, error: Protocol(message: error.message)),
    Ok(contents) => {
      let Client(link: =connected, buffer: buffer, transactionStatus: _) = client
      produce match send(link: connected, contents: contents) {
        SendFailed(error) => QueryConnectionLost(error: error),
        Sent(=afterWrite) => collectQuery(
          link: afterWrite,
          buffer: buffer,
          fields: [],
          rows: [],
          commandTag: "",
          rejected: None,
        ),
      }
    },
  }
}

function runCommand(
  client: =Client,
  request: Result<Bytes, WireError>,
  command: StatementCommand,
): =CommandStep {
  return match request {
    Err(error) => CommandInvalid(client: client, error: Protocol(message: error.message)),
    Ok(contents) => {
      let Client(link: =connected, buffer: buffer, transactionStatus: _) = client
      produce match send(link: connected, contents: contents) {
        SendFailed(error) => CommandConnectionLost(error: error),
        Sent(=afterWrite) => collectCommand(
          link: afterWrite,
          buffer: buffer,
          command: command,
          acknowledged: false,
          rejected: None,
        ),
      }
    },
  }
}

/// Read through ReadyForQuery, so the next request starts synchronized after
/// both success and an SQL error.
function collectCommand(
  link: =Link,
  buffer: Bytes,
  command: StatementCommand,
  acknowledged: Bool,
  rejected: Option<List<ErrorField>>,
): =CommandStep {
  return match receive(link: link, buffer: buffer) {
    MessageFailed(error) => CommandConnectionLost(error: error),
    MessageReceived(=next, message, rest) => match message {
      NoticeResponse(_) | ParameterStatus(_, _) => collectCommand(
        link: next,
        buffer: rest,
        command: command,
        acknowledged: acknowledged,
        rejected: rejected,
      ),
      ErrorResponse(fields) => collectCommand(
        link: next,
        buffer: rest,
        command: command,
        acknowledged: acknowledged,
        rejected: Some(fields),
      ),
      ReadyForQuery(status) => match rejected {
        Some(fields) => CommandRejected(
          client: Client(link: next, buffer: rest, transactionStatus: status),
          fields: fields,
        ),
        None => if (acknowledged) {
          produce CommandSucceeded(
            client: Client(link: next, buffer: rest, transactionStatus: status),
          )
        } else {
          let _ = closeLink(link: next)
          produce CommandConnectionLost(error: Protocol(
            message: "PostgreSQL did not acknowledge a prepared-statement command",
          ))
        },
      },
      _ => if (acknowledgedCommand(message: message) == Some(command)) {
        produce collectCommand(
          link: next,
          buffer: rest,
          command: command,
          acknowledged: true,
          rejected: rejected,
        )
      } else {
        let _ = closeLink(link: next)
        produce CommandConnectionLost(error: Protocol(
          message: "unexpected PostgreSQL prepared-statement response",
        ))
      },
    },
  }
}

function acknowledgedCommand(message: BackendMessage): Option<StatementCommand> {
  return match message {
    ParseComplete => Some(Preparing),
    UnknownMessage(tag, body) => if (tag == closeCompleteTag && bytes.length(of: body) == 0) {
      produce Some(Deallocating)
    } else {
      produce None
    },
    _ => None,
  }
}

/// Begin one extended-protocol query without waiting for PostgreSQL. The
/// caller returns to its reactor loop and feeds foreign readiness events to
/// `pollSharedQuery`.
export function startSharedQuery(
  reactor: =Reactor,
  pool: =SharedPool,
  sql: String,
  parameters: List<Parameter>,
): =SharedQueryStartStep {
  let SharedPool(idle: idle, active: active) = pool
  return match active {
    Some(operation) => SharedQueryBusy(
      reactor: reactor,
      pool: SharedPool(idle: idle, active: Some(operation)),
    ),
    None => match idle {
      [] => SharedQueryConnectionLost(
        reactor: reactor,
        pool: SharedPool(idle: [], active: None),
        error: ConnectionClosed,
      ),
      [session, ...rest] => match wire.query(sql: sql, parameters: parameters) {
        Err(error) => SharedQueryInvalid(
          reactor: reactor,
          pool: SharedPool(idle: idle, active: None),
          error: Protocol(message: error.message),
        ),
        Ok(contents) => driveSharedSend(
          reactor: reactor,
          idle: rest,
          operation: QueryOperation(
            session: session,
            phase: Sending(contents: contents, offset: 0),
            fields: [],
            rows: [],
            commandTag: "",
            rejected: None,
          ),
        ),
      },
    },
  }
}

function driveSharedSend(
  reactor: =Reactor,
  idle: List<SharedSession>,
  operation: QueryOperation,
): =SharedQueryStartStep {
  let QueryOperation(
    session: session,
    phase: phase,
    fields: fields,
    rows: rows,
    commandTag: commandTag,
    rejected: rejected,
  ) = operation
  return match phase {
    Receiving => SharedQueryInvalid(
      reactor: reactor,
      pool: SharedPool(idle: list.prepend(item: session, onto: idle), active: None),
      error: Protocol(message: "cannot send a query already receiving"),
    ),
    Sending(contents, offset) => if (offset == bytes.length(of: contents)) {
      produce match net.watch(
        reactor: reactor,
        connection: tcp.connection(handle: session.socket),
        interest: Readable,
      ) {
        WatchFailed(=next, error) => closeSharedStart(
          reactor: next,
          idle: idle,
          session: session,
          error: Transport(error: error),
        ),
        Watching(=next) => SharedQueryStarted(
          reactor: next,
          pool: SharedPool(
            idle: idle,
            active: Some(QueryOperation(
              session: session,
              phase: Receiving,
              fields: fields,
              rows: rows,
              commandTag: commandTag,
              rejected: rejected,
            )),
          ),
        ),
      }
    } else {
      produce match net.write(
        reactor: reactor,
        connection: tcp.connection(handle: session.socket),
        contents: bytes.slice(of: contents, from: offset, to: bytes.length(of: contents)),
      ) {
        WriteFailed(=next, error) => closeSharedStart(
          reactor: next,
          idle: idle,
          session: session,
          error: Transport(error: error),
        ),
        WriteWouldBlock(=next) => match net.watch(
          reactor: next,
          connection: tcp.connection(handle: session.socket),
          interest: Writable,
        ) {
          WatchFailed(=afterWatch, error) => closeSharedStart(
            reactor: afterWatch,
            idle: idle,
            session: session,
            error: Transport(error: error),
          ),
          Watching(=afterWatch) => SharedQueryStarted(
            reactor: afterWatch,
            pool: SharedPool(
              idle: idle,
              active: Some(QueryOperation(
                session: session,
                phase: Sending(contents: contents, offset: offset),
                fields: fields,
                rows: rows,
                commandTag: commandTag,
                rejected: rejected,
              )),
            ),
          ),
        },
        WriteProgress(=next, bytesWritten) => match offset + bytesWritten {
          Err(_) => closeSharedStart(
            reactor: next,
            idle: idle,
            session: session,
            error: Protocol(message: "PostgreSQL write offset overflow"),
          ),
          Ok(nextOffset) => driveSharedSend(
            reactor: next,
            idle: idle,
            operation: QueryOperation(
              session: session,
              phase: Sending(contents: contents, offset: nextOffset),
              fields: fields,
              rows: rows,
              commandTag: commandTag,
              rejected: rejected,
            ),
          ),
        },
      }
    },
  }
}

function closeSharedStart(
  reactor: =Reactor,
  idle: List<SharedSession>,
  session: SharedSession,
  error: PostgresError,
): =SharedQueryStartStep {
  return match net.closeConnection(
    reactor: reactor,
    connection: tcp.connection(handle: session.socket),
  ) {
    RegistrationClosed(=next) => SharedQueryConnectionLost(
      reactor: next,
      pool: SharedPool(idle: idle, active: None),
      error: error,
    ),
    RegistrationCloseFailed(=next, closeError) => SharedQueryConnectionLost(
      reactor: next,
      pool: SharedPool(idle: idle, active: None),
      error: Transport(error: closeError),
    ),
  }
}

/// Advance the active query for one reactor readiness event. Events for other
/// registrations leave the query unchanged.
export function pollSharedQuery(
  reactor: =Reactor,
  pool: =SharedPool,
  event: Event,
): =SharedQueryPollStep {
  let SharedPool(idle: idle, active: active) = pool
  return match active {
    None => SharedQueryFailed(
      reactor: reactor,
      pool: SharedPool(idle: idle, active: None),
      error: Protocol(message: "no PostgreSQL query is active"),
    ),
    Some(operation) => pollSharedOperation(
      reactor: reactor,
      idle: idle,
      operation: operation,
      event: event,
    ),
  }
}

function pollSharedOperation(
  reactor: =Reactor,
  idle: List<SharedSession>,
  operation: QueryOperation,
  event: Event,
): =SharedQueryPollStep {
  let QueryOperation(
    session: session,
    phase: phase,
    fields: _,
    rows: _,
    commandTag: _,
    rejected: _,
  ) = operation
  return match event {
    ConnectionReady(connection, readable, writable, closed) => if (
      connection != tcp.connection(handle: session.socket)
    ) {
      produce SharedQueryPending(
        reactor: reactor,
        pool: SharedPool(idle: idle, active: Some(operation)),
      )
    } else {
      produce match phase {
        Sending(_, _) => if (writable) {
          produce startToPoll(step: driveSharedSend(
            reactor: reactor,
            idle: idle,
            operation: operation,
          ))
        } else if (closed) {
          produce closeSharedPoll(
            reactor: reactor,
            idle: idle,
            session: session,
            error: ConnectionClosed,
          )
        } else {
          produce SharedQueryPending(
            reactor: reactor,
            pool: SharedPool(idle: idle, active: Some(operation)),
          )
        },
        Receiving => if (readable || closed) {
          produce readSharedAvailable(
            reactor: reactor,
            idle: idle,
            operation: operation,
          )
        } else {
          produce SharedQueryPending(
            reactor: reactor,
            pool: SharedPool(idle: idle, active: Some(operation)),
          )
        },
      }
    },
    _ => SharedQueryPending(
      reactor: reactor,
      pool: SharedPool(idle: idle, active: Some(operation)),
    ),
  }
}

function startToPoll(step: =SharedQueryStartStep): =SharedQueryPollStep {
  return match step {
    SharedQueryStarted(=reactor, =pool) => SharedQueryPending(
      reactor: reactor,
      pool: pool,
    ),
    SharedQueryBusy(=reactor, =pool) => SharedQueryFailed(
      reactor: reactor,
      pool: pool,
      error: Protocol(message: "PostgreSQL query became busy while resuming"),
    ),
    SharedQueryInvalid(=reactor, =pool, error) => SharedQueryFailed(
      reactor: reactor,
      pool: pool,
      error: error,
    ),
    SharedQueryConnectionLost(=reactor, =pool, error) => SharedQueryFailed(
      reactor: reactor,
      pool: pool,
      error: error,
    ),
  }
}

function readSharedAvailable(
  reactor: =Reactor,
  idle: List<SharedSession>,
  operation: QueryOperation,
): =SharedQueryPollStep {
  let QueryOperation(
    session: session,
    phase: _,
    fields: fields,
    rows: rows,
    commandTag: commandTag,
    rejected: rejected,
  ) = operation
  return match net.read(
    reactor: reactor,
    connection: tcp.connection(handle: session.socket),
    maximumBytes: 65536,
  ) {
    ReadEnd(=next) => closeSharedPoll(
      reactor: next,
      idle: idle,
      session: session,
      error: ConnectionClosed,
    ),
    ReadFailed(=next, error) => closeSharedPoll(
      reactor: next,
      idle: idle,
      session: session,
      error: Transport(error: error),
    ),
    ReadWouldBlock(=next) => watchSharedRead(
      reactor: next,
      idle: idle,
      operation: operation,
    ),
    ReadData(=next, chunk) => {
      let combined = bytes.concat(left: session.buffer, right: chunk)
      produce if (bytes.length(of: combined) > maximumBufferedBytes) {
        produce closeSharedPoll(
          reactor: next,
          idle: idle,
          session: session,
          error: Protocol(message: "PostgreSQL response exceeds 67108864 buffered bytes"),
        )
      } else {
        produce decodeSharedAvailable(
          reactor: next,
          idle: idle,
          operation: QueryOperation(
            session: SharedSession(
              socket: session.socket,
              buffer: combined,
              transactionStatus: session.transactionStatus,
            ),
            phase: Receiving,
            fields: fields,
            rows: rows,
            commandTag: commandTag,
            rejected: rejected,
          ),
        )
      }
    },
  }
}

function watchSharedRead(
  reactor: =Reactor,
  idle: List<SharedSession>,
  operation: QueryOperation,
): =SharedQueryPollStep {
  let QueryOperation(session: session, phase: _, fields: _, rows: _, commandTag: _, rejected: _) = operation
  return match net.watch(
    reactor: reactor,
    connection: tcp.connection(handle: session.socket),
    interest: Readable,
  ) {
    WatchFailed(=next, error) => closeSharedPoll(
      reactor: next,
      idle: idle,
      session: session,
      error: Transport(error: error),
    ),
    Watching(=next) => SharedQueryPending(
      reactor: next,
      pool: SharedPool(idle: idle, active: Some(operation)),
    ),
  }
}

function decodeSharedAvailable(
  reactor: =Reactor,
  idle: List<SharedSession>,
  operation: QueryOperation,
): =SharedQueryPollStep {
  let QueryOperation(
    session: session,
    phase: _,
    fields: fields,
    rows: rows,
    commandTag: commandTag,
    rejected: rejected,
  ) = operation
  return match wire.decode(buffer: session.buffer) {
    NeedMore => watchSharedRead(
      reactor: reactor,
      idle: idle,
      operation: operation,
    ),
    DecodeFailed(error) => closeSharedPoll(
      reactor: reactor,
      idle: idle,
      session: session,
      error: Protocol(message: error.message),
    ),
    Decoded(message, rest) => consumeSharedMessage(
      reactor: reactor,
      idle: idle,
      session: SharedSession(
        socket: session.socket,
        buffer: rest,
        transactionStatus: session.transactionStatus,
      ),
      fields: fields,
      rows: rows,
      commandTag: commandTag,
      rejected: rejected,
      message: message,
    ),
  }
}

function consumeSharedMessage(
  reactor: =Reactor,
  idle: List<SharedSession>,
  session: SharedSession,
  fields: List<Field>,
  rows: List<Row>,
  commandTag: String,
  rejected: Option<List<ErrorField>>,
  message: BackendMessage,
): =SharedQueryPollStep {
  return match message {
    RowDescription(nextFields) => decodeSharedAvailable(
      reactor: reactor,
      idle: idle,
      operation: receivingOperation(
        session: session, fields: nextFields, rows: rows,
        commandTag: commandTag, rejected: rejected,
      ),
    ),
    DataRow(cells) => decodeSharedAvailable(
      reactor: reactor,
      idle: idle,
      operation: receivingOperation(
        session: session,
        fields: fields,
        rows: list.prepend(item: Row(cells: cells), onto: rows),
        commandTag: commandTag,
        rejected: rejected,
      ),
    ),
    CommandComplete(tag) => decodeSharedAvailable(
      reactor: reactor,
      idle: idle,
      operation: receivingOperation(
        session: session, fields: fields, rows: rows,
        commandTag: tag, rejected: rejected,
      ),
    ),
    ErrorResponse(errorFields) => decodeSharedAvailable(
      reactor: reactor,
      idle: idle,
      operation: receivingOperation(
        session: session, fields: fields, rows: rows,
        commandTag: commandTag, rejected: Some(errorFields),
      ),
    ),
    ReadyForQuery(status) => {
      let ready = SharedSession(
        socket: session.socket,
        buffer: session.buffer,
        transactionStatus: status,
      )
      let =pool = SharedPool(
        idle: list.prepend(item: ready, onto: idle),
        active: None,
      )
      produce match rejected {
        Some(errorFields) => SharedQueryRejected(
          reactor: reactor,
          pool: pool,
          fields: errorFields,
        ),
        None => SharedQuerySucceeded(
          reactor: reactor,
          pool: pool,
          result: QueryResult(
            fields: fields,
            rows: list.reverse(of: rows),
            commandTag: commandTag,
            transactionStatus: status,
          ),
        ),
      }
    },
    // The server may report a changed parameter at any time, for example
    // after SET or a configuration reload.
    ParseComplete | BindComplete | NoData | EmptyQueryResponse | NoticeResponse(_)
      | ParameterStatus(_, _) =>
      decodeSharedAvailable(
        reactor: reactor,
        idle: idle,
        operation: receivingOperation(
          session: session, fields: fields, rows: rows,
          commandTag: commandTag, rejected: rejected,
        ),
      ),
    PortalSuspended => closeSharedPoll(
      reactor: reactor,
      idle: idle,
      session: session,
      error: Protocol(message: "unexpected PortalSuspended for unbounded execute"),
    ),
    _ => closeSharedPoll(
      reactor: reactor,
      idle: idle,
      session: session,
      error: Protocol(message: "unexpected PostgreSQL query response"),
    ),
  }
}

function receivingOperation(
  session: SharedSession,
  fields: List<Field>,
  rows: List<Row>,
  commandTag: String,
  rejected: Option<List<ErrorField>>,
): QueryOperation {
  return QueryOperation(
    session: session,
    phase: Receiving,
    fields: fields,
    rows: rows,
    commandTag: commandTag,
    rejected: rejected,
  )
}

function closeSharedPoll(
  reactor: =Reactor,
  idle: List<SharedSession>,
  session: SharedSession,
  error: PostgresError,
): =SharedQueryPollStep {
  return match net.closeConnection(
    reactor: reactor,
    connection: tcp.connection(handle: session.socket),
  ) {
    RegistrationClosed(=next) => SharedQueryFailed(
      reactor: next,
      pool: SharedPool(idle: idle, active: None),
      error: error,
    ),
    RegistrationCloseFailed(=next, closeError) => SharedQueryFailed(
      reactor: next,
      pool: SharedPool(idle: idle, active: None),
      error: Transport(error: closeError),
    ),
  }
}

/// Close every detached session while preserving the shared reactor for the
/// other protocols that still own registrations.
export function closeSharedPool(
  reactor: =Reactor,
  pool: =SharedPool,
): =SharedPoolCloseStep {
  let SharedPool(idle: idle, active: active) = pool
  let sessions = match active {
    None => idle,
    Some(QueryOperation(session: session, phase: _, fields: _, rows: _, commandTag: _, rejected: _)) =>
      list.prepend(item: session, onto: idle),
  }
  return closeSharedSessions(
    reactor: reactor,
    sessions: sessions,
    firstError: None,
  )
}

function closeSharedSessions(
  reactor: =Reactor,
  sessions: List<SharedSession>,
  firstError: Option<PostgresError>,
): =SharedPoolCloseStep {
  return match sessions {
    [] => match firstError {
      None => SharedPoolClosed(reactor: reactor),
      Some(error) => SharedPoolCloseFailed(reactor: reactor, error: error),
    },
    [session, ...rest] => match net.closeConnection(
      reactor: reactor,
      connection: tcp.connection(handle: session.socket),
    ) {
      RegistrationClosed(=next) => closeSharedSessions(
        reactor: next,
        sessions: rest,
        firstError: firstError,
      ),
      RegistrationCloseFailed(=next, error) => closeSharedSessions(
        reactor: next,
        sessions: rest,
        firstError: match firstError {
          Some(existing) => Some(existing),
          None => Some(Transport(error: error)),
        },
      ),
    },
  }
}

export function close(client: =Client): Result<ClientClosed, PostgresError> {
  let Client(link: =connected, buffer: _, transactionStatus: _) = client
  return match wire.terminate(unused: 0) {
    Err(error) => {
      let _ = closeLink(link: connected)
      produce Err(Protocol(message: error.message))
    },
    Ok(message) => match send(link: connected, contents: message) {
      SendFailed(error) => Err(error),
      Sent(=afterWrite) => closeLink(link: afterWrite),
    },
  }
}

async function authenticate(
  link: =Link,
  buffer: Bytes,
  user: String,
  password: String,
): AsyncResult<=Client, PostgresError> {
  return match receive(link: link, buffer: buffer) {
    MessageFailed(error) => Err(error),
    MessageReceived(=next, message, rest) => match message {
      AuthenticationRequest(authentication: AuthenticationOk) => await drainStartup(
        link: next,
        buffer: rest,
      ),
      AuthenticationRequest(authentication: CleartextPassword) => match wire.cleartextPassword(
        password: password,
      ) {
        Err(error) => {
      let _ = closeLink(link: next)
          produce Err(Protocol(message: error.message))
        },
        Ok(response) => match send(link: next, contents: response) {
          SendFailed(error) => Err(error),
          Sent(=afterPassword) => await authenticate(
            link: afterPassword,
            buffer: rest,
            user: user,
            password: password,
          ),
        },
      },
      AuthenticationRequest(authentication: Sasl(mechanisms)) => if (contains(
        values: mechanisms,
        expected: "SCRAM-SHA-256",
      ) == 1) {
        produce await beginScram(
          link: next,
          buffer: rest,
          user: user,
          password: password,
        )
      } else {
      let _ = closeLink(link: next)
        produce Err(Authentication(message: "server does not offer SCRAM-SHA-256"))
      },
      ErrorResponse(fields) => {
      let _ = closeLink(link: next)
        produce Err(Server(fields: fields))
      },
      _ => {
      let _ = closeLink(link: next)
        produce Err(Protocol(message: "unexpected PostgreSQL startup message"))
      },
    },
  }
}

async function beginScram(
  link: =Link,
  buffer: Bytes,
  user: String,
  password: String,
): AsyncResult<=Client, PostgresError> {
  return match crypto.randomBytes(count: 18) {
    Err(CryptoError(message)) => {
      let _ = closeLink(link: link)
      produce Err(Cryptography(message: message))
    },
    Ok(random) => {
      let nonce = crypto.encodeBase64(of: random)
      let bare = "n=" + escapeUsername(value: user) + ",r=" + nonce
      let first = "n,," + bare
      produce match wire.saslInitial(
        mechanism: "SCRAM-SHA-256",
        clientFirst: first,
      ) {
        Err(error) => {
      let _ = closeLink(link: link)
          produce Err(Protocol(message: error.message))
        },
        Ok(response) => match send(link: link, contents: response) {
          SendFailed(error) => Err(error),
          Sent(=afterFirst) => await continueScram(
            link: afterFirst,
            buffer: buffer,
            password: password,
            clientNonce: nonce,
            clientFirstBare: bare,
          ),
        },
      }
    },
  }
}

async function continueScram(
  link: =Link,
  buffer: Bytes,
  password: String,
  clientNonce: String,
  clientFirstBare: String,
): AsyncResult<=Client, PostgresError> {
  return match receive(link: link, buffer: buffer) {
    MessageFailed(error) => Err(error),
    MessageReceived(=next, message, rest) => match message {
      ErrorResponse(fields) => {
      let _ = closeLink(link: next)
        produce Err(Server(fields: fields))
      },
      AuthenticationRequest(authentication: SaslContinue(serverFirst)) => match parseScram(
        value: serverFirst,
      ) {
        Err(ScramError(message)) => {
      let _ = closeLink(link: next)
          produce Err(Authentication(message: message))
        },
        Ok(attributes) => match scramChallenge(
          attributes: attributes,
          clientNonce: clientNonce,
        ) {
          Err(ScramError(message)) => {
      let _ = closeLink(link: next)
            produce Err(Authentication(message: message))
          },
          Ok(challenge) => {
            let proofResult = await proveScram(
            password: password,
            clientFirstBare: clientFirstBare,
            serverFirst: serverFirst,
            serverNonce: challenge.nonce,
            saltBase64: challenge.salt,
            iterations: challenge.iterations,
            )
            produce match proofResult {
              Err(error) => {
                let _ = closeLink(link: next)
                produce Err(error)
              },
              Ok(proof) => match wire.saslResponse(
                clientFinal: proof.clientFinal,
              ) {
                Err(error) => {
                  let _ = closeLink(link: next)
                  produce Err(Protocol(message: error.message))
                },
                Ok(response) => match send(link: next, contents: response) {
                  SendFailed(error) => Err(error),
                  Sent(=afterProof) => await finishScram(
                    link: afterProof,
                    buffer: rest,
                    expectedServerSignature: proof.expectedServerSignature,
                  ),
                },
              },
            }
          },
        },
      },
      _ => {
      let _ = closeLink(link: next)
        produce Err(Authentication(message: "expected PostgreSQL SASLContinue"))
      },
    },
  }
}

type Challenge = Challenge(nonce: String, salt: String, iterations: Int)

type ScramProof = ScramProof(
  clientFinal: String,
  expectedServerSignature: String,
)

function scramChallenge(
  attributes: ScramAttributes,
  clientNonce: String,
): Result<Challenge, ScramError> {
  let ScramAttributes(
    nonce: nonce,
    salt: salt,
    iterations: iterations,
    verifier: _,
    error: error,
  ) = attributes
  return match error {
    Some(message) => Err(ScramError(message: "SCRAM server error: " + message)),
    None => match nonce {
      None => Err(ScramError(message: "SCRAM challenge is missing nonce")),
      Some(serverNonce) => if (startsWith(value: serverNonce, prefix: clientNonce) == 0) {
        produce Err(ScramError(message: "SCRAM server nonce does not extend client nonce"))
      } else {
        produce match salt {
          None => Err(ScramError(message: "SCRAM challenge is missing salt")),
          Some(saltValue) => match iterations {
            None => Err(ScramError(message: "SCRAM challenge is missing iteration count")),
            Some(text) => match int.fromString(of: text) {
              Err(_) => Err(ScramError(message: "SCRAM iteration count is not an integer")),
              Ok(count) => if (count < 1 || count > 1000000) {
                produce Err(ScramError(
                  message: "SCRAM iteration count is outside 1..1000000",
                ))
              } else {
                produce Ok(Challenge(
                  nonce: serverNonce,
                  salt: saltValue,
                  iterations: count,
                ))
              },
            },
          },
        }
      },
    },
  }
}

async function proveScram(
  password: String,
  clientFirstBare: String,
  serverFirst: String,
  serverNonce: String,
  saltBase64: String,
  iterations: Int,
): AsyncResult<ScramProof, PostgresError> {
  let salt = try crypto.decodeBase64(of: saltBase64) |> mapCrypto
  let saltedResult = await crypto.pbkdf2Sha256(
    password: bytes.fromUtf8(of: password),
    salt: salt,
    iterations: iterations,
    keyLength: 32,
  )
  let salted = try mapCrypto(result: saltedResult)
  let clientKeyResult = await crypto.hmacSha256(
    key: salted,
    data: bytes.fromUtf8(of: "Client Key"),
  )
  let clientKey = try mapCrypto(result: clientKeyResult)
  let storedKeyResult = await crypto.sha256(of: clientKey)
  let storedKey = try mapCrypto(result: storedKeyResult)
  let withoutProof = "c=biws,r=" + serverNonce
  let authenticationMessage = clientFirstBare + "," + serverFirst + "," + withoutProof
  let clientSignatureResult = await crypto.hmacSha256(
    key: storedKey,
    data: bytes.fromUtf8(of: authenticationMessage),
  )
  let clientSignature = try mapCrypto(result: clientSignatureResult)
  let proof = try crypto.xor(left: clientKey, right: clientSignature) |> mapCrypto
  let serverKeyResult = await crypto.hmacSha256(
    key: salted,
    data: bytes.fromUtf8(of: "Server Key"),
  )
  let serverKey = try mapCrypto(result: serverKeyResult)
  let serverSignatureResult = await crypto.hmacSha256(
    key: serverKey,
    data: bytes.fromUtf8(of: authenticationMessage),
  )
  let serverSignature = try mapCrypto(result: serverSignatureResult)
  let finalMessage = withoutProof + ",p=" + crypto.encodeBase64(of: proof)
  return Ok(ScramProof(
    clientFinal: finalMessage,
    expectedServerSignature: crypto.encodeBase64(of: serverSignature),
  ))
}

function mapCrypto(result: Result<Bytes, CryptoError>): Result<Bytes, PostgresError> {
  return match result {
    Ok(value) => Ok(value),
    Err(CryptoError(message)) => Err(Cryptography(message: message)),
  }
}

async function finishScram(
  link: =Link,
  buffer: Bytes,
  expectedServerSignature: String,
): AsyncResult<=Client, PostgresError> {
  return match receive(link: link, buffer: buffer) {
    MessageFailed(error) => Err(error),
    MessageReceived(=next, message, rest) => match message {
      AuthenticationRequest(authentication: SaslFinal(serverFinal)) => match parseScram(
        value: serverFinal,
      ) {
        Err(ScramError(message)) => {
      let _ = closeLink(link: next)
          produce Err(Authentication(message: message))
        },
        Ok(attributes) => match attributes.error {
          Some(message) => {
      let _ = closeLink(link: next)
            produce Err(Authentication(message: "SCRAM server error: " + message))
          },
          None => match attributes.verifier {
            Some(verifier) => if (verifier == expectedServerSignature) {
              produce await authenticateAfterScram(link: next, buffer: rest)
            } else {
      let _ = closeLink(link: next)
              produce Err(Authentication(message: "SCRAM server signature mismatch"))
            },
            None => {
      let _ = closeLink(link: next)
              produce Err(Authentication(message: "SCRAM final message lacks verifier"))
            },
          },
        },
      },
      ErrorResponse(fields) => {
      let _ = closeLink(link: next)
        produce Err(Server(fields: fields))
      },
      _ => {
      let _ = closeLink(link: next)
        produce Err(Authentication(message: "expected PostgreSQL SASLFinal"))
      },
    },
  }
}

async function authenticateAfterScram(
  link: =Link,
  buffer: Bytes,
): AsyncResult<=Client, PostgresError> {
  return match receive(link: link, buffer: buffer) {
    MessageFailed(error) => Err(error),
    MessageReceived(=next, message, rest) => match message {
      AuthenticationRequest(authentication: AuthenticationOk) => await drainStartup(
        link: next,
        buffer: rest,
      ),
      ErrorResponse(fields) => {
      let _ = closeLink(link: next)
        produce Err(Server(fields: fields))
      },
      _ => {
      let _ = closeLink(link: next)
        produce Err(Authentication(message: "expected AuthenticationOk after SCRAM"))
      },
    },
  }
}

async function drainStartup(
  link: =Link,
  buffer: Bytes,
): AsyncResult<=Client, PostgresError> {
  return match receive(link: link, buffer: buffer) {
    MessageFailed(error) => Err(error),
    MessageReceived(=next, message, rest) => match message {
      ReadyForQuery(status) => Ok(Client(
        link: next,
        buffer: rest,
        transactionStatus: status,
      )),
      ParameterStatus(_, _) => await drainStartup(link: next, buffer: rest),
      BackendKeyData(_, _) => await drainStartup(link: next, buffer: rest),
      NoticeResponse(_) => await drainStartup(link: next, buffer: rest),
      ErrorResponse(fields) => {
      let _ = closeLink(link: next)
        produce Err(Server(fields: fields))
      },
      _ => {
      let _ = closeLink(link: next)
        produce Err(Protocol(message: "unexpected PostgreSQL startup drain message"))
      },
    },
  }
}

function collectQuery(
  link: =Link,
  buffer: Bytes,
  fields: List<Field>,
  rows: List<Row>,
  commandTag: String,
  rejected: Option<List<ErrorField>>,
): =QueryStep {
  return match receive(link: link, buffer: buffer) {
    MessageFailed(error) => QueryConnectionLost(error: error),
    MessageReceived(=next, message, rest) => match message {
      RowDescription(nextFields) => collectQuery(
        link: next,
        buffer: rest,
        fields: nextFields,
        rows: rows,
        commandTag: commandTag,
        rejected: rejected,
      ),
      DataRow(cells) => collectQuery(
        link: next,
        buffer: rest,
        fields: fields,
        rows: list.prepend(item: Row(cells: cells), onto: rows),
        commandTag: commandTag,
        rejected: rejected,
      ),
      CommandComplete(tag) => collectQuery(
        link: next,
        buffer: rest,
        fields: fields,
        rows: rows,
        commandTag: tag,
        rejected: rejected,
      ),
      ErrorResponse(errorFields) => collectQuery(
        link: next,
        buffer: rest,
        fields: fields,
        rows: rows,
        commandTag: commandTag,
        rejected: Some(errorFields),
      ),
      ReadyForQuery(status) => {
        let =client = Client(link: next, buffer: rest, transactionStatus: status)
        produce match rejected {
          Some(errorFields) => QueryRejected(client: client, fields: errorFields),
          None => QuerySucceeded(
            client: client,
            result: QueryResult(
              fields: fields,
              rows: list.reverse(of: rows),
              commandTag: commandTag,
              transactionStatus: status,
            ),
          ),
        }
      },
      ParseComplete => collectQuery(
        link: next,
        buffer: rest,
        fields: fields,
        rows: rows,
        commandTag: commandTag,
        rejected: rejected,
      ),
      BindComplete => collectQuery(
        link: next,
        buffer: rest,
        fields: fields,
        rows: rows,
        commandTag: commandTag,
        rejected: rejected,
      ),
      NoData => collectQuery(
        link: next,
        buffer: rest,
        fields: fields,
        rows: rows,
        commandTag: commandTag,
        rejected: rejected,
      ),
      EmptyQueryResponse => collectQuery(
        link: next,
        buffer: rest,
        fields: fields,
        rows: rows,
        commandTag: commandTag,
        rejected: rejected,
      ),
      PortalSuspended => {
      let _ = closeLink(link: next)
        produce QueryConnectionLost(error: Protocol(
          message: "unexpected PortalSuspended for unbounded execute",
        ))
      },
      // The server may report a changed parameter at any time, for example
      // after SET or a configuration reload.
      NoticeResponse(_) | ParameterStatus(_, _) => collectQuery(
        link: next,
        buffer: rest,
        fields: fields,
        rows: rows,
        commandTag: commandTag,
        rejected: rejected,
      ),
      _ => {
      let _ = closeLink(link: next)
        produce QueryConnectionLost(error: Protocol(
          message: "unexpected PostgreSQL query response",
        ))
      },
    },
  }
}

function send(link: =Link, contents: Bytes): =SendStep {
  return match link {
    Plain(=socket) => match tcp.write(socket: socket, contents: contents) {
      SocketWritten(=next) => Sent(link: Plain(socket: next)),
      SocketWriteFailed(error) => SendFailed(error: Transport(error: error)),
    },
    Encrypted(=stream, timeoutMilliseconds) => match tls.write(
      stream: stream,
      contents: contents,
      timeoutMilliseconds: timeoutMilliseconds,
    ) {
      TlsWritten(=next) => Sent(link: Encrypted(
        stream: next,
        timeoutMilliseconds: timeoutMilliseconds,
      )),
      TlsWriteFailed(=reactor, error) => {
        let _ = net.close(reactor: reactor)
        produce SendFailed(error: Tls(error: error))
      },
    },
  }
}

function readChunk(link: =Link): =ChunkStep {
  return match link {
    Plain(=socket) => match tcp.read(socket: socket, maximumBytes: 65536) {
      SocketData(=next, chunk) => Chunk(link: Plain(socket: next), bytes: chunk),
      SocketEnd(=ended) => ChunkEnd(link: Plain(socket: ended)),
      SocketReadFailed(error) => ChunkFailed(error: Transport(error: error)),
    },
    Encrypted(=stream, timeoutMilliseconds) => match tls.read(
      stream: stream,
      maximumBytes: 65536,
      timeoutMilliseconds: timeoutMilliseconds,
    ) {
      TlsData(=next, chunk) => Chunk(
        link: Encrypted(stream: next, timeoutMilliseconds: timeoutMilliseconds),
        bytes: chunk,
      ),
      TlsEnd(=ended) => ChunkEnd(link: Encrypted(
        stream: ended,
        timeoutMilliseconds: timeoutMilliseconds,
      )),
      TlsReadFailed(=reactor, error) => {
        let _ = net.close(reactor: reactor)
        produce ChunkFailed(error: Tls(error: error))
      },
    },
  }
}

function closeLink(link: =Link): Result<ClientClosed, PostgresError> {
  return match link {
    Plain(=socket) => match tcp.close(socket: socket) {
      Ok(_) => Ok(ClientClosed),
      Err(error) => Err(Transport(error: error)),
    },
    Encrypted(=stream, _) => match tls.close(stream: stream) {
      Ok(_) => Ok(ClientClosed),
      Err(error) => Err(Tls(error: error)),
    },
  }
}

function receive(link: =Link, buffer: Bytes): =MessageStep {
  return match wire.decode(buffer: buffer) {
    Decoded(message, rest) => MessageReceived(
      link: link,
      message: message,
      rest: rest,
    ),
    DecodeFailed(error) => {
      let _ = closeLink(link: link)
      produce MessageFailed(error: Protocol(message: error.message))
    },
    NeedMore => match readChunk(link: link) {
      ChunkFailed(error) => MessageFailed(error: error),
      ChunkEnd(=ended) => {
        let _ = closeLink(link: ended)
        produce MessageFailed(error: ConnectionClosed)
      },
      Chunk(=next, chunk) => match bytes.length(of: buffer) + bytes.length(of: chunk) {
        Err(_) => {
          let _ = closeLink(link: next)
          produce MessageFailed(error: Protocol(message: "PostgreSQL receive buffer overflow"))
        },
        Ok(length) => if (length > maximumBufferedBytes) {
          let _ = closeLink(link: next)
          produce MessageFailed(error: Protocol(
            message: "PostgreSQL receive buffer exceeds 64 MiB",
          ))
        } else {
          produce receive(
            link: next,
            buffer: bytes.concat(left: buffer, right: chunk),
          )
        },
      },
    },
  }
}

function contains(values: List<String>, expected: String): Int {
  return match values {
    [] => 0,
    [value, ...rest] => if (value == expected) {
      produce 1
    } else {
      produce contains(values: rest, expected: expected)
    },
  }
}

function startsWith(value: String, prefix: String): Int {
  let length = string.length(of: prefix)
  return if (string.length(of: value) < length) {
    produce 0
  } else {
    produce if (string.slice(of: value, from: 0, to: length) == prefix) {
      produce 1
    } else {
      produce 0
    }
  }
}

function escapeUsername(value: String): String {
  return replace(
    value: replace(value: value, needle: "=", replacement: "=3D"),
    needle: ",",
    replacement: "=2C",
  )
}

function replace(
  value: String,
  needle: String,
  replacement: String,
): String {
  return replaceFrom(
    value: value,
    needle: needle,
    replacement: replacement,
    at: 0,
    acc: "",
  )
}

function replaceFrom(
  value: String,
  needle: String,
  replacement: String,
  at: Int,
  acc: String,
): String {
  let length = string.length(of: value)
  if (at >= length) {
    return acc
  }
  let needleLength = string.length(of: needle)
  let candidateEnd = match at + needleLength {
    Ok(end) => end,
    Err(_) => length,
  }
  if (candidateEnd <= length
    && string.slice(of: value, from: at, to: candidateEnd) == needle) {
    return replaceFrom(
      value: value,
      needle: needle,
      replacement: replacement,
      at: candidateEnd,
      acc: acc + replacement,
    )
  }
  let next = match at + 1 {
    Ok(index) => index,
    Err(_) => length,
  }
  return replaceFrom(
    value: value,
    needle: needle,
    replacement: replacement,
    at: next,
    acc: acc + string.slice(of: value, from: at, to: next),
  )
}

function parseScram(value: String): Result<ScramAttributes, ScramError> {
  return parseScramFrom(
    value: value,
    at: 0,
    attributes: ScramAttributes(
      nonce: None,
      salt: None,
      iterations: None,
      verifier: None,
      error: None,
    ),
  )
}

function parseScramFrom(
  value: String,
  at: Int,
  attributes: ScramAttributes,
): Result<ScramAttributes, ScramError> {
  let length = string.length(of: value)
  if (at == length) {
    return Ok(attributes)
  }
  let equals = findCharacter(value: value, character: "=", at: at)
  return match equals {
    None => Err(ScramError(message: "malformed SCRAM attribute")),
    Some(separator) => {
      let key = string.slice(of: value, from: at, to: separator)
      let start = match separator + 1 {
        Ok(index) => index,
        Err(_) => length,
      }
      let comma = findCharacter(value: value, character: ",", at: start)
      let end = match comma {
        None => length,
        Some(index) => index,
      }
      let attributeValue = string.slice(of: value, from: start, to: end)
      let next = match comma {
        None => length,
        Some(index) => match index + 1 {
          Ok(after) => after,
          Err(_) => length,
        },
      }
      produce match setScramAttribute(
        attributes: attributes,
        key: key,
        value: attributeValue,
      ) {
        Err(error) => Err(error),
        Ok(updated) => parseScramFrom(value: value, at: next, attributes: updated),
      }
    },
  }
}

function setScramAttribute(
  attributes: ScramAttributes,
  key: String,
  value: String,
): Result<ScramAttributes, ScramError> {
  let ScramAttributes(
    nonce: nonce,
    salt: salt,
    iterations: iterations,
    verifier: verifier,
    error: error,
  ) = attributes
  return match key {
    "r" => match nonce {
      Some(_) => Err(ScramError(message: "duplicate SCRAM nonce attribute")),
      None => Ok(ScramAttributes(
        nonce: Some(value), salt, iterations, verifier, error,
      )),
    },
    "s" => match salt {
      Some(_) => Err(ScramError(message: "duplicate SCRAM salt attribute")),
      None => Ok(ScramAttributes(
        nonce, salt: Some(value), iterations, verifier, error,
      )),
    },
    "i" => match iterations {
      Some(_) => Err(ScramError(message: "duplicate SCRAM iteration attribute")),
      None => Ok(ScramAttributes(
        nonce, salt, iterations: Some(value), verifier, error,
      )),
    },
    "v" => match verifier {
      Some(_) => Err(ScramError(message: "duplicate SCRAM verifier attribute")),
      None => Ok(ScramAttributes(
        nonce, salt, iterations, verifier: Some(value), error,
      )),
    },
    "e" => match error {
      Some(_) => Err(ScramError(message: "duplicate SCRAM error attribute")),
      None => Ok(ScramAttributes(
        nonce, salt, iterations, verifier, error: Some(value),
      )),
    },
    _ => Ok(attributes),
  }
}

function findCharacter(
  value: String,
  character: String,
  at: Int,
): Option<Int> {
  if (at >= string.length(of: value)) {
    return None
  }
  let next = match at + 1 {
    Ok(index) => index,
    Err(_) => string.length(of: value),
  }
  return if (string.slice(of: value, from: at, to: next) == character) {
    produce Some(at)
  } else {
    produce findCharacter(value: value, character: character, at: next)
  }
}
