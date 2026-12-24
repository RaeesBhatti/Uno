// pkg:postgres/client — linear PostgreSQL v3 client over posix:net/tcp or posix:net/tls.
// Framing and authentication are Uno code. The native boundary remains TCP,
// bounded waiting, bytes, and portable cryptographic kernels.

import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "uno:crypto" as crypto
import { type CryptoError, CryptoError } from "uno:crypto"
import "uno:identity" as identities
import { type Identity, SameIdentity, DifferentIdentity } from "uno:identity"
import "uno:int"
import "uno:list"
import "file:./wire.uno" as wire
import {
  type Parameter,
  type BatchStatement,
  BatchStatement,
  type Notification,
  type Field,
  type ErrorField,
  type BackendMessage,
  type TransactionStatus,
  Idle,
  InTransaction,
  FailedTransaction,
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
  NeedMoreAt,
  DecodedAt,
  DecodeFailedAt,
} from "file:./wire.uno"
import "uno:string"
import "posix:clock" as clock
import "posix:net/tcp" as tcp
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
} from "posix:net/tcp"
import "posix:net/tls" as tls
import {
  type =TlsStream,
  type =TlsExchange,
  type =ClientContext,
  type TlsError,
  ClientConnected,
  ClientConnectFailed,
  TlsData,
  TlsEnd,
  TlsReadFailed,
  TlsWritten,
  TlsWriteFailed,
  TlsReadData,
  TlsReadTimedOut,
  TlsReadEof,
  TlsReadTimeoutFailed,
  TlsExchangeStarted,
  TlsExchangeStartFailed,
  TlsExchangeData,
  TlsExchangeWritten,
  TlsExchangeEof,
  TlsExchangeFailed,
  ClientContextConnectFailed,
  ClientContextConnected,
  TlsClosed,
} from "posix:net/tls"
import "posix:net" as net
import {
  type =Reactor,
  type Event,
  type Connection,
  type WaitTimeout,
  ConnectionReady,
  Ready,
  WaitTimedOut,
  ReactorWaitFailed,
  RegistrationClosed,
  RegistrationCloseFailed,
  ReadData,
  ReadEnd,
  ReadWouldBlock,
  ReadFailed,
  WriteProgress,
  WriteWouldBlock,
  WriteFailed,
  Watching,
  WatchFailed,
  Readable,
  Writable,
  ReadableAndWritable,
  IsReady,
  NotReady,
  HungUp,
  StillOpen,
} from "posix:net"
import { type SystemError, SystemError, TimedOut } from "posix:system"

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
  private pendingNotifications: NotificationQueue,
  /// The pool that opened this session, if any.
  private pool: Option<Identity>,
)

export type =ClientStatusStep = ClientStatus(
  client: =Client,
  status: TransactionStatus,
)

export function inspectTransactionStatus(client: =Client): =ClientStatusStep {
  let Client(
    link: =link, buffer: buffer, transactionStatus: status,
    pendingNotifications: pending, pool: pool,
  ) = client
  return ClientStatus(
    client: Client(
      link: link, buffer: buffer, transactionStatus: status,
      pendingNotifications: pending, pool: pool,
    ),
    status: status,
  )
}

export type =ClientNotificationsStep = ClientNotifications(
  client: =Client,
  notifications: List<Notification>,
)

/// Take the notifications that arrived during this client's commands, oldest
/// first. A client that runs LISTEN must call this between commands: unread
/// notifications above 64 MiB end the connection. Use a listener to wait for
/// notifications instead.
export function takeNotifications(client: =Client): =ClientNotificationsStep {
  let Client(
    link: =link, buffer: buffer, transactionStatus: status,
    pendingNotifications: pending, pool: pool,
  ) = client
  return ClientNotifications(
    client: Client(
      link: link, buffer: buffer, transactionStatus: status,
      pendingNotifications: noNotifications, pool: pool,
    ),
    notifications: queuedNotifications(queue: pending),
  )
}

/// Every recoverable query outcome returns the linear client. A transport or
/// protocol failure closes it and therefore cannot masquerade as reusable.
export type =QueryStep =
  | QuerySucceeded(client: =Client, result: QueryResult)
  | QueryRejected(client: =Client, fields: List<ErrorField>)
  | QueryInvalid(client: =Client, error: PostgresError)
  | QueryConnectionLost(error: PostgresError)

export type BatchQuery = BatchQuery(
  sql: String,
  parameters: List<Parameter>,
)

/// Outcome of a pipelined extended-query batch.
///
/// On `BatchRejected`, the client has already drained through `ReadyForQuery`
/// and is immediately usable for the next command. `index` is `Some(i)` when
/// statement `i` (0-based) failed before completing, or `None` when a
/// `Sync`/commit-level failure (such as a `DEFERRABLE INITIALLY DEFERRED`
/// constraint violation) occurred after all statements completed.
export type =BatchQueryStep =
  | BatchSucceeded(client: =Client, results: List<QueryResult>)
  | BatchRejected(client: =Client, index: Option<Int>, fields: List<ErrorField>)
  | BatchInvalid(client: =Client, error: PostgresError)
  | BatchConnectionLost(error: PostgresError)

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

export type =TransactionStep =
  | TransactionSucceeded(client: =Client, status: TransactionStatus)
  /// `commit` ended a transaction that an earlier error had aborted. The server
  /// rolled it back without reporting an error; nothing was committed.
  | TransactionRolledBack(client: =Client, status: TransactionStatus)
  | TransactionRejected(client: =Client, fields: List<ErrorField>)
  | TransactionInvalid(client: =Client, error: PostgresError)
  | TransactionConnectionLost(error: PostgresError)

function transaction(client: =Client, sql: String): =TransactionStep {
  return match query(client: client, sql: sql, parameters: []) {
    QuerySucceeded(=next, result) => TransactionSucceeded(
      client: next,
      status: result.transactionStatus,
    ),
    QueryRejected(=next, fields) => TransactionRejected(client: next, fields: fields),
    QueryInvalid(=next, error) => TransactionInvalid(client: next, error: error),
    QueryConnectionLost(error) => TransactionConnectionLost(error: error),
  }
}

export function begin(client: =Client): =TransactionStep {
  return transaction(client: client, sql: "BEGIN")
}

export function commit(client: =Client): =TransactionStep {
  return match query(client: client, sql: "COMMIT", parameters: []) {
    QuerySucceeded(=next, result) => if (result.commandTag == "COMMIT") {
      produce TransactionSucceeded(client: next, status: result.transactionStatus)
    } else {
      produce TransactionRolledBack(client: next, status: result.transactionStatus)
    },
    QueryRejected(=next, fields) => TransactionRejected(client: next, fields: fields),
    QueryInvalid(=next, error) => TransactionInvalid(client: next, error: error),
    QueryConnectionLost(error) => TransactionConnectionLost(error: error),
  }
}

export function rollback(client: =Client): =TransactionStep {
  return transaction(client: client, sql: "ROLLBACK")
}

type =IdleClients =
  | NoIdleClients
  | IdleClient(client: =Client, rest: =IdleClients)

type =PoolTransport =
  | PoolPlain
  | PoolEncrypted(context: =ClientContext)

/// `count` is always the idle clients plus the leases not yet returned.
export type =ConnectionPool = ConnectionPool(
  private identity: Identity,
  private configuration: Config,
  private transport: =PoolTransport,
  private maximum: Int,
  private count: Int,
  private idle: =IdleClients,
)

/// One occupied pool slot. Being linear, it must go back to its pool through
/// `release` or `releaseLost`, so a lost connection cannot leak the slot.
export type =PoolLease = PoolLease(private pool: Identity)

export type =PoolAcquireStep =
  | PoolAcquired(pool: =ConnectionPool, lease: =PoolLease, client: =Client)
  | PoolExhausted(pool: =ConnectionPool)
  | PoolAcquireFailed(pool: =ConnectionPool, error: PostgresError)

export type =PoolReleaseStep =
  | PoolReleased(pool: =ConnectionPool)
  | PoolDiscarded(pool: =ConnectionPool, error: PostgresError)
  | PoolForeign(pool: =ConnectionPool, lease: =PoolLease, client: =Client)

export type =LeaseReleaseStep =
  | LeaseReleased(pool: =ConnectionPool)
  | LeaseForeign(pool: =ConnectionPool, lease: =PoolLease)

type =PoolTransportStep =
  | PoolTransportConnected(transport: =PoolTransport, client: =Client)
  | PoolTransportFailed(transport: =PoolTransport, error: PostgresError)

async function connectPoolTransport(
  configuration: Config,
  transport: =PoolTransport,
): AsyncResult<=PoolTransportStep, PostgresError> {
  return match transport {
    PoolPlain => match await connect(configuration: configuration) {
      Ok(=client) => Ok(PoolTransportConnected(
        transport: PoolPlain, client: client,
      )),
      Err(error) => Ok(PoolTransportFailed(transport: PoolPlain, error: error)),
    },
    PoolEncrypted(=context) => await connectPoolEncrypted(
      configuration: configuration, context: context,
    ),
  }
}

async function connectPoolEncrypted(
  configuration: Config,
  context: =ClientContext,
): AsyncResult<=PoolTransportStep, PostgresError> {
  let Config(
    host: host, port: port, user: user, password: password,
    database: database, timeoutMilliseconds: timeoutMilliseconds,
  ) = configuration
  return match tcp.connect(
    host: host, port: port, timeoutMilliseconds: timeoutMilliseconds,
  ) {
    Err(error) => Ok(PoolTransportFailed(
      transport: PoolEncrypted(context: context), error: Transport(error: error),
    )),
    Ok(=socket) => match tcp.write(
      socket: socket, contents: wire.sslRequest(),
    ) {
      SocketWriteFailed(error) => Ok(PoolTransportFailed(
        transport: PoolEncrypted(context: context), error: Transport(error: error),
      )),
      SocketWritten(=requested) => match tcp.read(
        socket: requested, maximumBytes: 1,
      ) {
        SocketReadFailed(error) => Ok(PoolTransportFailed(
          transport: PoolEncrypted(context: context), error: Transport(error: error),
        )),
        SocketEnd(=ended) => {
          abandonSocket(socket: ended)
          produce Ok(PoolTransportFailed(
            transport: PoolEncrypted(context: context), error: ConnectionClosed,
          ))
        },
        SocketData(=answered, reply) => match bytes.toIntList(of: reply) {
          [83] => {
            let SocketDetached(reactor: =reactor, handle: handle) = tcp.detach(
              socket: answered,
            )
            produce match tls.connectClientWithContext(
              context: context,
              reactor: reactor,
              connection: tcp.connection(handle: handle),
              serverName: host,
              timeoutMilliseconds: timeoutMilliseconds,
            ) {
              ClientContextConnectFailed(=nextContext, =remaining, error) => {
                abandonReactor(reactor: remaining)
                produce Ok(PoolTransportFailed(
                  transport: PoolEncrypted(context: nextContext),
                  error: Tls(error: error),
                ))
              },
              ClientContextConnected(=nextContext, =stream) => match await startSession(
                link: Encrypted(
                  stream: stream, timeoutMilliseconds: timeoutMilliseconds,
                ),
                user: user, password: password, database: database,
              ) {
                Ok(=client) => Ok(PoolTransportConnected(
                  transport: PoolEncrypted(context: nextContext), client: client,
                )),
                Err(error) => Ok(PoolTransportFailed(
                  transport: PoolEncrypted(context: nextContext), error: error,
                )),
              },
            }
          },
          [78] => {
            abandonSocket(socket: answered)
            produce Ok(PoolTransportFailed(
              transport: PoolEncrypted(context: context), error: TlsRefused,
            ))
          },
          _ => {
            abandonSocket(socket: answered)
            produce Ok(PoolTransportFailed(
              transport: PoolEncrypted(context: context),
              error: Protocol(message: "unexpected PostgreSQL SSLRequest response"),
            ))
          },
        },
      },
    },
  }
}

export function openPool(
  configuration: Config,
  maxConnections: Int,
): Result<=ConnectionPool, ConfigError> {
  if (maxConnections < 1 || maxConnections > 32) {
    return Err(ConfigError(message: "PostgreSQL pool size must be 1..32"))
  }
  return Ok(ConnectionPool(
    identity: identities.fresh(),
    configuration: configuration,
    transport: PoolPlain,
    maximum: maxConnections,
    count: 0,
    idle: NoIdleClients,
  ))
}

export function openPoolTls(
  configuration: Config,
  tlsConfiguration: TlsConfig,
  maxConnections: Int,
): Result<=ConnectionPool, PostgresError> {
  if (maxConnections < 1 || maxConnections > 32) {
    return Err(Protocol(message: "PostgreSQL pool size must be 1..32"))
  }
  let TlsConfig(caBundlePath: path) = tlsConfiguration
  return match tls.openClientContextForAnyServer(caBundlePath: path) {
    Err(error) => Err(Tls(error: error)),
    Ok(=context) => Ok(ConnectionPool(
      identity: identities.fresh(),
      configuration: configuration,
      transport: PoolEncrypted(context: context),
      maximum: maxConnections,
      count: 0,
      idle: NoIdleClients,
    )),
  }
}

export async function acquire(pool: =ConnectionPool): AsyncResult<=PoolAcquireStep, PostgresError> {
  let ConnectionPool(
    identity: identity,
    configuration: configuration,
    transport: =transport,
    maximum: maximum,
    count: count,
    idle: =idle,
  ) = pool
  return match idle {
    IdleClient(=client, =rest) => Ok(PoolAcquired(
      pool: ConnectionPool(
        identity: identity,
        configuration: configuration,
        transport: transport,
        maximum: maximum,
        count: count,
        idle: rest,
      ),
      lease: PoolLease(pool: identity),
      client: client,
    )),
    NoIdleClients => if (count >= maximum) {
      produce Ok(PoolExhausted(pool: ConnectionPool(
        identity: identity,
        configuration: configuration,
        transport: transport,
        maximum: maximum,
        count: count,
        idle: NoIdleClients,
      )))
    } else {
      let =opened = await connectPoolTransport(
        configuration: configuration, transport: transport,
      )
      produce match opened {
        Ok(PoolTransportConnected(=nextTransport, =client)) => Ok(PoolAcquired(
          pool: ConnectionPool(
            identity: identity,
            configuration: configuration,
            transport: nextTransport,
            maximum: maximum,
            count: poolIncrement(count: count),
            idle: NoIdleClients,
          ),
          lease: PoolLease(pool: identity),
          client: pooledClient(client: client, pool: identity),
        )),
        Ok(PoolTransportFailed(=nextTransport, error)) => Ok(PoolAcquireFailed(
          pool: ConnectionPool(
            identity: identity,
            configuration: configuration,
            transport: nextTransport,
            maximum: maximum,
            count: count,
            idle: NoIdleClients,
          ),
          error: error,
        )),
        Err(error) => Err(error),
      }
    },
  }
}

function pooledClient(client: =Client, pool: Identity): =Client {
  let Client(
    link: =link, buffer: buffer, transactionStatus: status,
    pendingNotifications: pending, pool: _,
  ) = client
  return Client(
    link: link, buffer: buffer, transactionStatus: status,
    pendingNotifications: pending, pool: Some(pool),
  )
}

/// Return a live client and its lease. An open transaction is rolled back and
/// unread notifications are dropped before the client is reused; a client that
/// cannot be reused is closed (`PoolDiscarded`) and its slot freed. A lease or
/// client of another pool is handed back untouched (`PoolForeign`).
export function release(
  pool: =ConnectionPool,
  lease: =PoolLease,
  client: =Client,
): =PoolReleaseStep {
  let ConnectionPool(
    identity: identity,
    configuration: configuration,
    transport: =transport,
    maximum: maximum,
    count: count,
    idle: =idle,
  ) = pool
  let PoolLease(pool: leasedFrom) = lease
  let Client(
    link: =link, buffer: buffer, transactionStatus: status,
    pendingNotifications: pending, pool: openedBy,
  ) = client
  if (issuedBy(pool: identity, owner: Some(leasedFrom)) == Foreign || issuedBy(pool: identity, owner: openedBy) == Foreign) {
    return PoolForeign(
      pool: ConnectionPool(
        identity: identity,
        configuration: configuration,
        transport: transport,
        maximum: maximum,
        count: count,
        idle: idle,
      ),
      lease: PoolLease(pool: leasedFrom),
      client: Client(
        link: link, buffer: buffer, transactionStatus: status,
        pendingNotifications: pending, pool: openedBy,
      ),
    )
  }
  return match reusableClient(client: Client(
    link: link, buffer: buffer, transactionStatus: status,
    pendingNotifications: noNotifications, pool: openedBy,
  )) {
    Ok(=ready) => PoolReleased(pool: ConnectionPool(
      identity: identity,
      configuration: configuration,
      transport: transport,
      maximum: maximum,
      count: count,
      idle: IdleClient(client: ready, rest: idle),
    )),
    Err(error) => PoolDiscarded(
      pool: ConnectionPool(
        identity: identity,
        configuration: configuration,
        transport: transport,
        maximum: maximum,
        count: poolDecrement(count: count),
        idle: idle,
      ),
      error: error,
    ),
  }
}

/// Free the slot of a client that no longer exists, because an operation
/// reported its connection lost or the caller closed it. A lease of another pool
/// is handed back untouched (`LeaseForeign`).
export function releaseLost(pool: =ConnectionPool, lease: =PoolLease): =LeaseReleaseStep {
  let ConnectionPool(
    identity: identity,
    configuration: configuration,
    transport: =transport,
    maximum: maximum,
    count: count,
    idle: =idle,
  ) = pool
  let PoolLease(pool: leasedFrom) = lease
  let origin = issuedBy(pool: identity, owner: Some(leasedFrom))
  let =current = ConnectionPool(
    identity: identity,
    configuration: configuration,
    transport: transport,
    maximum: maximum,
    count: origin == Issued ? poolDecrement(count: count) : count,
    idle: idle,
  )
  return match origin {
    Issued => LeaseReleased(pool: current),
    Foreign => LeaseForeign(pool: current, lease: PoolLease(pool: leasedFrom)),
  }
}

type PoolOrigin = Issued | Foreign

function issuedBy(pool: Identity, owner: Option<Identity>): PoolOrigin {
  return match owner {
    None => Foreign,
    Some(issuer) => match identities.compare(left: pool, right: issuer) {
      SameIdentity => Issued,
      DifferentIdentity => Foreign,
    },
  }
}

/// Prove the session still answers and is outside any transaction, or close it.
function reusableClient(client: =Client): Result<=Client, PostgresError> {
  let ClientStatus(=current, status) = inspectTransactionStatus(client: client)
  return match query(
    client: current,
    sql: match status {
      Idle => "SELECT 1",
      _ => "ROLLBACK",
    },
    parameters: [],
  ) {
    QuerySucceeded(=ready, result) => match result.transactionStatus {
      Idle => Ok(ready),
      _ => {
        abandonClient(client: ready)
        produce Err(Protocol(message: "PostgreSQL pool session remained in a transaction"))
      },
    },
    QueryRejected(=failed, fields) => {
      abandonClient(client: failed)
      produce Err(Server(fields: fields))
    },
    QueryInvalid(=failed, error) => {
      abandonClient(client: failed)
      produce Err(error)
    },
    QueryConnectionLost(error) => Err(error),
  }
}

/// Close every idle client. Return outstanding leases first: only their pool
/// can consume them.
export function closePool(pool: =ConnectionPool): Result<ClientClosed, PostgresError> {
  let ConnectionPool(
    identity: _,
    configuration: _,
    transport: =transport,
    maximum: _,
    count: _,
    idle: =idle,
  ) = pool
  let result = closePoolIdle(clients: idle, firstError: None)
  match transport {
    PoolPlain => void,
    PoolEncrypted(=context) => {
      let TlsClosed = tls.closeClientContext(context: context)
      produce void
    },
  }
  return result
}

function closePoolIdle(
  clients: =IdleClients,
  firstError: Option<PostgresError>,
): Result<ClientClosed, PostgresError> {
  return match clients {
    NoIdleClients => match firstError {
      None => Ok(ClientClosed),
      Some(error) => Err(error),
    },
    IdleClient(=client, =rest) => {
      let outcome = close(client: client)
      produce closePoolIdle(clients: rest, firstError: match outcome {
        Ok(_) => firstError,
        Err(error) => match firstError {
          None => Some(error),
          Some(existing) => Some(existing),
        },
      })
    },
  }
}

function poolIncrement(count: Int): Int {
  return match count + 1 {
    Ok(value) => value,
    Err(_) => count,
  }
}

function poolDecrement(count: Int): Int {
  return match count - 1 {
    Ok(value) => value,
    Err(_) => count,
  }
}

export type ClientClosed = | ClientClosed

/// Protocol state separated from the reactor. The constructor stays private;
/// `SharedPool` is the public linear owner and prevents concurrent reuse of a
/// PostgreSQL session.
type SharedSession = SharedSession(
  socket: SocketHandle,
  buffer: Bytes,
  transactionStatus: TransactionStatus,
  pendingNotifications: NotificationQueue,
)

/// Notifications that arrived during a command and are not yet handed to the
/// application. `newest` is in reverse order of arrival.
type NotificationQueue = NotificationQueue(
  oldest: List<QueuedNotification>,
  newest: List<QueuedNotification>,
  size: Int,
)

type QueuedNotification = QueuedNotification(notification: Notification, size: Int)

type DequeuedNotification = DequeuedNotification(
  notification: Notification,
  rest: NotificationQueue,
)

/// What a session outside any command has already received.
type ReceivedStep =
  | ReceivedNotification(
    notification: Notification,
    buffer: Bytes,
    pendingNotifications: NotificationQueue,
  )
  /// No notification is queued and `buffer` holds no complete message.
  | ReceivedNothing(buffer: Bytes)
  | ReceivedFailure(error: PostgresError)

let noNotifications: NotificationQueue = NotificationQueue(oldest: [], newest: [], size: 0)

function dequeueNotification(queue: NotificationQueue): Option<DequeuedNotification> {
  let NotificationQueue(oldest: oldest, newest: newest, size: size) = queue
  return match oldest {
    [first, ...rest] => Some(DequeuedNotification(
      notification: first.notification,
      rest: NotificationQueue(
        oldest: rest,
        newest: newest,
        size: match size - first.size {
          Ok(value) => value,
          Err(_) => size,
        },
      ),
    )),
    [] => match newest {
      [] => None,
      _ => dequeueNotification(queue: NotificationQueue(
        oldest: list.reverse(of: newest), newest: [], size: size,
      )),
    },
  }
}

function queuedNotifications(queue: NotificationQueue): List<Notification> {
  return list.reverse(of: collectNotifications(queue: queue, newest: []))
}

function collectNotifications(
  queue: NotificationQueue,
  newest: List<Notification>,
): List<Notification> {
  return match dequeueNotification(queue: queue) {
    None => newest,
    Some(DequeuedNotification(notification, rest)) => collectNotifications(
      queue: rest,
      newest: list.prepend(item: notification, onto: newest),
    ),
  }
}

/// Queue a notification that arrived in the middle of a command. Any other
/// message is an error described by `unexpected`.
function queueNotification(
  message: BackendMessage,
  pending: NotificationQueue,
  unexpected: String,
): Result<NotificationQueue, PostgresError> {
  return match message {
    UnknownMessage(tag, body) => if (tag == notificationTag) {
      let length = bytes.length(of: body)
      let size = match pending.size + length {
        Ok(value) => value,
        Err(_) => pending.size,
      }
      produce if (size > maximumBufferedBytes) {
        produce Err(Protocol(message: "unread PostgreSQL notifications exceed 67108864 bytes"))
      } else {
        produce match wire.parseNotification(body: body) {
          Err(error) => Err(Protocol(message: error.message)),
          Ok(notification) => Ok(NotificationQueue(
            oldest: pending.oldest,
            newest: list.prepend(
              item: QueuedNotification(notification: notification, size: length),
              onto: pending.newest,
            ),
            size: size,
          )),
        }
      }
    } else {
      produce Err(Protocol(message: unexpected))
    },
    _ => Err(Protocol(message: unexpected)),
  }
}

/// The next notification a listening session already holds: first those queued
/// during commands, then those in the unread buffer.
function nextReceived(buffer: Bytes, pending: NotificationQueue): ReceivedStep {
  return match dequeueNotification(queue: pending) {
    Some(DequeuedNotification(notification, rest)) => ReceivedNotification(
      notification: notification,
      buffer: buffer,
      pendingNotifications: rest,
    ),
    None => match wire.decode(buffer: buffer) {
      NeedMore => ReceivedNothing(buffer: buffer),
      DecodeFailed(error) => ReceivedFailure(error: Protocol(message: error.message)),
      Decoded(message, rest) => match message {
        NoticeResponse(_) | ParameterStatus(_, _) => nextReceived(
          buffer: rest, pending: noNotifications,
        ),
        // For example an administrator ending the session (57P01).
        ErrorResponse(fields) => ReceivedFailure(error: Server(fields: fields)),
        _ => match queueNotification(
          message: message,
          pending: noNotifications,
          unexpected: "unexpected PostgreSQL listener response",
        ) {
          Err(error) => ReceivedFailure(error: error),
          Ok(queued) => nextReceived(buffer: rest, pending: queued),
        },
      },
    },
  }
}

/// A monotonic deadline bounds a whole operation, however many events or
/// partial messages arrive before it completes.
function deadlineAfter(milliseconds: Int): Result<Int, PostgresError> {
  return match clock.monotonicMilliseconds(unused: 0) {
    Err(error) => Err(Transport(error: error)),
    Ok(now) => match now + milliseconds {
      Ok(deadline) => Ok(deadline),
      Err(_) => Err(Protocol(message: "PostgreSQL timeout exceeds the range of the monotonic clock")),
    },
  }
}

/// Milliseconds until `deadline`, or 0 once it has passed.
function millisecondsUntil(deadline: Int): Result<Int, PostgresError> {
  return match clock.monotonicMilliseconds(unused: 0) {
    Err(error) => Err(Transport(error: error)),
    Ok(now) => if (now >= deadline) {
      produce Ok(0)
    } else {
      produce match deadline - now {
        Ok(left) => Ok(left),
        Err(_) => Ok(0),
      }
    },
  }
}

export type =Listener = Listener(
  private session: SharedSession,
  private timeoutMilliseconds: Int,
)

export type =ListenerOpenStep =
  | ListenerOpened(reactor: =Reactor, listener: =Listener)
  | ListenerOpenFailed(error: PostgresError)

export type =ListenerCommandStep =
  | ListenerCommandSucceeded(reactor: =Reactor, listener: =Listener)
  | ListenerCommandRejected(reactor: =Reactor, listener: =Listener, fields: List<ErrorField>)
  | ListenerCommandInvalid(reactor: =Reactor, listener: =Listener, error: PostgresError)
  | ListenerCommandFailed(reactor: =Reactor, error: PostgresError)

export type =ListenerPollStep =
  | NotificationReceived(reactor: =Reactor, listener: =Listener, notification: Notification)
  | ListenerPending(reactor: =Reactor, listener: =Listener)
  | ListenerFailed(reactor: =Reactor, error: PostgresError)

export type =ListenerDrainStep =
  | ListenerDrained(listener: =Listener, notification: Notification)
  | ListenerEmpty(listener: =Listener)
  /// The session is unusable. The listener is returned because its connection
  /// is still registered: release it with `closeListener`.
  | ListenerDrainFailed(listener: =Listener, error: PostgresError)

export type =ListenerCloseStep =
  | ListenerClosed(reactor: =Reactor)
  | ListenerCloseFailed(reactor: =Reactor, error: PostgresError)

function channelName(channel: String): Result<String, PostgresError> {
  let length = string.utf8ByteLength(of: channel)
  if (length < 1 || length > 63) {
    return Err(Protocol(message: "PostgreSQL channel must be 1..63 ASCII bytes"))
  }
  return if (validChannelCharacters(
    characters: string.codePoints(of: channel),
    first: FirstCharacter,
  ) == 1) {
    produce Ok(channel)
  } else {
    produce Err(Protocol(message: "PostgreSQL channel must match [a-zA-Z_][a-zA-Z0-9_]*"))
  }
}

type CharacterPosition =
  | FirstCharacter
  | LaterCharacter

function validChannelCharacters(characters: List<Int>, first: CharacterPosition): Int {
  return match characters {
    [] => 1,
    [character, ...rest] => if (
      (character >= 65 && character <= 90)
      || (character >= 97 && character <= 122)
      || character == 95
      || (first == LaterCharacter && character >= 48 && character <= 57)
    ) {
      produce validChannelCharacters(characters: rest, first: LaterCharacter)
    } else {
      produce 0
    },
  }
}

export async function openListener(
  reactor: =Reactor,
  configuration: Config,
): AsyncResult<=ListenerOpenStep, PostgresError> {
  let Config(
    host: _, port: _, user: _, password: _, database: _,
    timeoutMilliseconds: timeoutMilliseconds,
  ) = configuration
  return match await openSharedPool(reactor: reactor, configuration: configuration) {
    Err(error) => Err(error),
    Ok(SharedPoolOpenFailed(error)) => Ok(ListenerOpenFailed(error: error)),
    Ok(SharedPoolOpened(=ready, =pool)) => {
      let SharedPool(idle: sessions, active: _) = pool
      produce match sessions {
        [session] => Ok(ListenerOpened(
          reactor: ready,
          listener: Listener(session: session, timeoutMilliseconds: timeoutMilliseconds),
        )),
        _ => {
          abandonReactor(reactor: ready)
          produce Ok(ListenerOpenFailed(error: Protocol(message: "PostgreSQL listener did not open exactly one session")))
        },
      }
    },
  }
}

/// Run LISTEN within the configured timeout, waiting on the caller's reactor.
/// Events of other registrations are not reported while it waits; readiness is
/// level-triggered, so the caller's next wait sees them again. Notifications
/// that arrive meanwhile are kept: read them with `drainNotification`.
export function listenChannel(
  reactor: =Reactor,
  listener: =Listener,
  channel: String,
): =ListenerCommandStep {
  return channelCommand(
    reactor: reactor, listener: listener, channel: channel, verb: "LISTEN ",
  )
}

export function unlistenChannel(
  reactor: =Reactor,
  listener: =Listener,
  channel: String,
): =ListenerCommandStep {
  return channelCommand(
    reactor: reactor, listener: listener, channel: channel, verb: "UNLISTEN ",
  )
}

function channelCommand(
  reactor: =Reactor,
  listener: =Listener,
  channel: String,
  verb: String,
): =ListenerCommandStep {
  let selected = channelName(channel: channel)
  return match selected {
    Err(error) => ListenerCommandInvalid(reactor: reactor, listener: listener, error: error),
    Ok(name) => {
      let Listener(session: session, timeoutMilliseconds: timeoutMilliseconds) = listener
      produce match deadlineAfter(milliseconds: timeoutMilliseconds) {
        Err(error) => ListenerCommandInvalid(
          reactor: reactor,
          listener: Listener(session: session, timeoutMilliseconds: timeoutMilliseconds),
          error: error,
        ),
        Ok(deadline) => awaitListenerCommand(
          step: startToPoll(step: startSharedQuery(
            reactor: reactor,
            pool: SharedPool(idle: [session], active: None),
            sql: verb + "\"" + name + "\"",
            parameters: [],
          )),
          connection: tcp.connection(handle: session.socket),
          timeoutMilliseconds: timeoutMilliseconds,
          deadline: deadline,
        ),
      }
    },
  }
}

function awaitListenerCommand(
  step: =SharedQueryPollStep,
  connection: Connection,
  timeoutMilliseconds: Int,
  deadline: Int,
): =ListenerCommandStep {
  return match step {
    SharedQueryFailed(=reactor, =pool, error) => failListenerCommand(
      reactor: reactor, pool: pool, error: error,
    ),
    SharedQueryPending(=reactor, =pool) => match millisecondsUntil(deadline: deadline) {
      Err(error) => failListenerCommand(reactor: reactor, pool: pool, error: error),
      Ok(0) => failListenerCommand(
        reactor: reactor, pool: pool, error: listenerCommandTimedOut,
      ),
      Ok(left) => match net.waitTimeout(milliseconds: left) {
        Err(error) => failListenerCommand(reactor: reactor, pool: pool, error: Transport(error: error)),
        Ok(timeout) => match net.wait(reactor: reactor, timeout: timeout) {
          Ready(=next, event) => match eventFor(connection: connection, event: event) {
            Err(error) => failListenerCommand(reactor: next, pool: pool, error: error),
            Ok(own) => awaitListenerCommand(
              step: pollSharedQuery(reactor: next, pool: pool, event: own),
              connection: connection,
              timeoutMilliseconds: timeoutMilliseconds,
              deadline: deadline,
            ),
          },
          WaitTimedOut(=next) => failListenerCommand(
            reactor: next, pool: pool, error: listenerCommandTimedOut,
          ),
          ReactorWaitFailed(=next, error) => failListenerCommand(
            reactor: next, pool: pool, error: Transport(error: error),
          ),
        },
      },
    },
    SharedQuerySucceeded(=reactor, =pool, _) => recoverListener(
      reactor: reactor, pool: pool, rejected: None,
      timeoutMilliseconds: timeoutMilliseconds,
    ),
    SharedQueryRejected(=reactor, =pool, fields) => recoverListener(
      reactor: reactor, pool: pool, rejected: Some(fields),
      timeoutMilliseconds: timeoutMilliseconds,
    ),
  }
}

let listenerCommandTimedOut: PostgresError = Protocol(
  message: "PostgreSQL listener command timed out",
)

/// While another registration on a shared reactor stays ready, every wait
/// returns at once and nobody consumes that readiness. Pause for 1 ms, then try
/// this connection directly, instead of spinning until it progresses.
function eventFor(connection: Connection, event: Event): Result<Event, PostgresError> {
  let own = match event {
    ConnectionReady(ready, _, _, _) => ready == connection,
    _ => false,
  }
  if (own) {
    return Ok(event)
  }
  return match clock.sleepMilliseconds(milliseconds: 1) {
    Err(error) => Err(Transport(error: error)),
    Ok(_) => Ok(ConnectionReady(
      connection: connection, readable: IsReady, writable: IsReady, closed: StillOpen,
    )),
  }
}

function failListenerCommand(
  reactor: =Reactor,
  pool: =SharedPool,
  error: PostgresError,
): =ListenerCommandStep {
  return match closeSharedPool(reactor: reactor, pool: pool) {
    SharedPoolClosed(=next) => ListenerCommandFailed(reactor: next, error: error),
    SharedPoolCloseFailed(=next, _) => ListenerCommandFailed(reactor: next, error: error),
  }
}

function recoverListener(
  reactor: =Reactor,
  pool: =SharedPool,
  rejected: Option<List<ErrorField>>,
  timeoutMilliseconds: Int,
): =ListenerCommandStep {
  let SharedPool(idle: sessions, active: _) = pool
  return match sessions {
    [session] => match rejected {
      None => ListenerCommandSucceeded(
        reactor: reactor, listener: Listener(
          session: session, timeoutMilliseconds: timeoutMilliseconds,
        ),
      ),
      Some(fields) => ListenerCommandRejected(
        reactor: reactor, listener: Listener(
          session: session, timeoutMilliseconds: timeoutMilliseconds,
        ), fields: fields,
      ),
    },
    _ => ListenerCommandFailed(reactor: reactor, error: Protocol(message: "PostgreSQL listener lost its session")),
  }
}

/// Advance the listener for one reactor event, returning at most one
/// notification. The server can send several at once, and those already received
/// raise no further event: after `NotificationReceived` or a listener command,
/// call `drainNotification` until `ListenerEmpty` before waiting again.
export function pollListener(
  reactor: =Reactor,
  listener: =Listener,
  event: Event,
): =ListenerPollStep {
  let Listener(session: session, timeoutMilliseconds: timeoutMilliseconds) = listener
  return match nextReceived(buffer: session.buffer, pending: session.pendingNotifications) {
    ReceivedNotification(notification, buffer, pending) => NotificationReceived(
      reactor: reactor,
      listener: Listener(
        session: receivedInto(session: session, buffer: buffer, pending: pending),
        timeoutMilliseconds: timeoutMilliseconds,
      ),
      notification: notification,
    ),
    ReceivedFailure(error) => failListener(reactor: reactor, session: session, error: error),
    ReceivedNothing(buffer) => {
      let waiting = receivedInto(session: session, buffer: buffer, pending: noNotifications)
      let ready = match event {
        ConnectionReady(connection, readable, _, closed) => (
          connection == tcp.connection(handle: session.socket) && (readable == IsReady || closed == HungUp)
        ),
        _ => false,
      }
      produce if (ready) {
        produce readListener(
          reactor: reactor, session: waiting, timeoutMilliseconds: timeoutMilliseconds,
        )
      } else {
        produce ListenerPending(reactor: reactor, listener: Listener(
          session: waiting, timeoutMilliseconds: timeoutMilliseconds,
        ))
      }
    },
  }
}

function receivedInto(
  session: SharedSession,
  buffer: Bytes,
  pending: NotificationQueue,
): SharedSession {
  return SharedSession(
    socket: session.socket,
    buffer: buffer,
    transactionStatus: session.transactionStatus,
    pendingNotifications: pending,
  )
}

/// Take the next notification this listener already received, without reading
/// from its connection.
export function drainNotification(listener: =Listener): =ListenerDrainStep {
  let Listener(session: session, timeoutMilliseconds: timeoutMilliseconds) = listener
  return match nextReceived(buffer: session.buffer, pending: session.pendingNotifications) {
    ReceivedNotification(notification, buffer, pending) => ListenerDrained(
      listener: Listener(
        session: receivedInto(session: session, buffer: buffer, pending: pending),
        timeoutMilliseconds: timeoutMilliseconds,
      ),
      notification: notification,
    ),
    ReceivedNothing(buffer) => ListenerEmpty(listener: Listener(
      session: receivedInto(session: session, buffer: buffer, pending: noNotifications),
      timeoutMilliseconds: timeoutMilliseconds,
    )),
    ReceivedFailure(error) => ListenerDrainFailed(
      listener: Listener(session: session, timeoutMilliseconds: timeoutMilliseconds),
      error: error,
    ),
  }
}

function readListener(
  reactor: =Reactor,
  session: SharedSession,
  timeoutMilliseconds: Int,
): =ListenerPollStep {
  return match net.read(
    reactor: reactor,
    connection: tcp.connection(handle: session.socket),
    maximumBytes: 65536,
  ) {
    ReadData(=next, chunk) => {
      let combined = bytes.concat(left: session.buffer, right: chunk)
      produce if (bytes.length(of: combined) > maximumBufferedBytes) {
        produce failListener(
          reactor: next,
          session: session,
          error: Protocol(message: "PostgreSQL notification buffer exceeds limit"),
        )
      } else {
        produce pollListener(
          reactor: next,
          listener: Listener(
            session: receivedInto(
              session: session, buffer: combined, pending: session.pendingNotifications,
            ),
            timeoutMilliseconds: timeoutMilliseconds,
          ),
          event: ConnectionReady(
            connection: tcp.connection(handle: session.socket),
            readable: IsReady, writable: NotReady, closed: StillOpen,
          ),
        )
      }
    },
    ReadWouldBlock(=next) => ListenerPending(
      reactor: next, listener: Listener(
        session: session, timeoutMilliseconds: timeoutMilliseconds,
      ),
    ),
    ReadEnd(=next) => failListener(
      reactor: next, session: session, error: ConnectionClosed,
    ),
    ReadFailed(=next, error) => failListener(
      reactor: next, session: session, error: Transport(error: error),
    ),
  }
}

function failListener(
  reactor: =Reactor,
  session: SharedSession,
  error: PostgresError,
): =ListenerPollStep {
  return match net.closeConnection(
    reactor: reactor, connection: tcp.connection(handle: session.socket),
  ) {
    RegistrationClosed(=next) => ListenerFailed(reactor: next, error: error),
    RegistrationCloseFailed(=next, _) => ListenerFailed(reactor: next, error: error),
  }
}

export function closeListener(
  reactor: =Reactor,
  listener: =Listener,
): =ListenerCloseStep {
  let Listener(session: session, timeoutMilliseconds: _) = listener
  return match net.closeConnection(
    reactor: reactor, connection: tcp.connection(handle: session.socket),
  ) {
    RegistrationClosed(=next) => ListenerClosed(reactor: next),
    RegistrationCloseFailed(=next, error) => ListenerCloseFailed(
      reactor: next, error: Transport(error: error),
    ),
  }
}

export type =TlsListener = TlsListener(private client: =Client)

export type =TlsListenerCommandStep =
  | TlsListenerCommandSucceeded(listener: =TlsListener)
  | TlsListenerCommandRejected(listener: =TlsListener, fields: List<ErrorField>)
  | TlsListenerCommandInvalid(listener: =TlsListener, error: PostgresError)
  | TlsListenerCommandFailed(error: PostgresError)

export type =TlsNotificationStep =
  | TlsNotificationReceived(listener: =TlsListener, notification: Notification)
  | TlsNotificationPending(listener: =TlsListener)
  /// The wait was not attempted; the listener is unaffected.
  | TlsNotificationInvalid(listener: =TlsListener, error: PostgresError)
  | TlsListenerFailed(error: PostgresError)

export async function openListenerTls(
  configuration: Config,
  tlsConfiguration: TlsConfig,
): AsyncResult<=TlsListener, PostgresError> {
  return match await connectTls(
    configuration: configuration, tlsConfiguration: tlsConfiguration,
  ) {
    Ok(=client) => Ok(TlsListener(client: client)),
    Err(error) => Err(error),
  }
}

export function listenChannelTls(
  listener: =TlsListener,
  channel: String,
): =TlsListenerCommandStep {
  return tlsChannelCommand(listener: listener, channel: channel, verb: "LISTEN ")
}

export function unlistenChannelTls(
  listener: =TlsListener,
  channel: String,
): =TlsListenerCommandStep {
  return tlsChannelCommand(listener: listener, channel: channel, verb: "UNLISTEN ")
}

function tlsChannelCommand(
  listener: =TlsListener,
  channel: String,
  verb: String,
): =TlsListenerCommandStep {
  return match channelName(channel: channel) {
    Err(error) => TlsListenerCommandInvalid(listener: listener, error: error),
    Ok(name) => {
      let TlsListener(=client) = listener
      produce match query(
        client: client, sql: verb + "\"" + name + "\"", parameters: [],
      ) {
        QuerySucceeded(=next, _) => TlsListenerCommandSucceeded(
          listener: TlsListener(client: next),
        ),
        QueryRejected(=next, fields) => TlsListenerCommandRejected(
          listener: TlsListener(client: next), fields: fields,
        ),
        QueryInvalid(=next, error) => TlsListenerCommandInvalid(
          listener: TlsListener(client: next), error: error,
        ),
        QueryConnectionLost(error) => TlsListenerCommandFailed(error: error),
      }
    },
  }
}

/// Return the next notification, waiting at most `timeoutMilliseconds`
/// (1..86400000) in total. One already received is returned without waiting.
export function waitNotification(
  listener: =TlsListener,
  timeoutMilliseconds: Int,
): =TlsNotificationStep {
  if (timeoutMilliseconds < 1 || timeoutMilliseconds > 86400000) {
    return TlsNotificationInvalid(listener: listener, error: Protocol(
      message: "PostgreSQL notification timeout must be between 1 and 86400000 milliseconds",
    ))
  }
  return match deadlineAfter(milliseconds: timeoutMilliseconds) {
    Err(error) => TlsNotificationInvalid(listener: listener, error: error),
    Ok(deadline) => waitNotificationUntil(listener: listener, deadline: deadline),
  }
}

function waitNotificationUntil(listener: =TlsListener, deadline: Int): =TlsNotificationStep {
  let TlsListener(=client) = listener
  let Client(
    link: =link, buffer: buffer, transactionStatus: status,
    pendingNotifications: pending, pool: pool,
  ) = client
  return match nextReceived(buffer: buffer, pending: pending) {
    ReceivedNotification(notification, rest, remaining) => TlsNotificationReceived(
      listener: TlsListener(client: Client(
        link: link, buffer: rest, transactionStatus: status,
        pendingNotifications: remaining, pool: pool,
      )),
      notification: notification,
    ),
    ReceivedFailure(error) => {
      abandonLink(link: link)
      produce TlsListenerFailed(error: error)
    },
    ReceivedNothing(rest) => match link {
      Plain(=reactor, _, _) => {
        abandonReactor(reactor: reactor)
        produce TlsListenerFailed(error: Protocol(message: "TLS listener was not encrypted"))
      },
      Encrypted(=stream, commandTimeout) => match millisecondsUntil(deadline: deadline) {
        Err(error) => {
          abandonSession(stream: stream)
          produce TlsListenerFailed(error: error)
        },
        Ok(0) => TlsNotificationPending(listener: TlsListener(client: Client(
          link: Encrypted(stream: stream, timeoutMilliseconds: commandTimeout),
          buffer: rest, transactionStatus: status,
          pendingNotifications: noNotifications, pool: pool,
        ))),
        Ok(left) => match tls.readOrTimeout(stream: stream, timeoutMilliseconds: left) {
          TlsReadData(=next, data) => {
            let combined = bytes.concat(left: rest, right: data)
            produce if (bytes.length(of: combined) > maximumBufferedBytes) {
              abandonSession(stream: next)
              produce TlsListenerFailed(error: Protocol(
                message: "PostgreSQL notification buffer exceeds limit",
              ))
            } else {
              produce waitNotificationUntil(
                listener: TlsListener(client: Client(
                  link: Encrypted(stream: next, timeoutMilliseconds: commandTimeout),
                  buffer: combined, transactionStatus: status,
                  pendingNotifications: noNotifications, pool: pool,
                )),
                deadline: deadline,
              )
            }
          },
          TlsReadTimedOut(=next) => TlsNotificationPending(
            listener: TlsListener(client: Client(
              link: Encrypted(stream: next, timeoutMilliseconds: commandTimeout),
              buffer: rest, transactionStatus: status,
              pendingNotifications: noNotifications, pool: pool,
            )),
          ),
          TlsReadEof(=next) => {
            abandonSession(stream: next)
            produce TlsListenerFailed(error: ConnectionClosed)
          },
          TlsReadTimeoutFailed(=reactor, error) => {
            abandonReactor(reactor: reactor)
            produce TlsListenerFailed(error: Tls(error: error))
          },
        },
      },
    },
  }
}

export function closeTlsListener(listener: =TlsListener): Result<ClientClosed, PostgresError> {
  let TlsListener(=client) = listener
  return close(client: client)
}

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

type =MessageAtStep =
  | MessageAtReceived(
    link: =Link,
    message: BackendMessage,
    buffer: Bytes,
    nextOffset: Int,
  )
  | MessageAtFailed(error: PostgresError)

type BatchConversion = BatchConversion(
  statements: List<BatchStatement>,
  count: Int,
)

type BatchEntry = BatchEntry(
  fields: List<Field>,
  rows: List<Row>,
  commandTag: String,
)

type BatchRejection = BatchRejection(
  index: Option<Int>,
  fields: List<ErrorField>,
)

type BatchPhase =
  | AwaitingParseComplete
  | AwaitingBindComplete
  | AwaitingDescribe
  | AwaitingRowsOrComplete
  | AwaitingNoDataComplete
  | AwaitingReadyForQuery

type BatchState = BatchState(
  expectedCount: Int,
  completedCount: Int,
  completed: List<BatchEntry>,
  phase: BatchPhase,
  fields: List<Field>,
  rows: List<Row>,
  rejected: Option<BatchRejection>,
  pending: NotificationQueue,
)

type BatchStepOutcome =
  | BatchContinue(state: BatchState)
  | BatchFinishedSucceeded(
    results: List<QueryResult>,
    status: TransactionStatus,
    pending: NotificationQueue,
  )
  | BatchFinishedRejected(
    index: Option<Int>,
    fields: List<ErrorField>,
    status: TransactionStatus,
    pending: NotificationQueue,
  )
  | BatchProtocolError(error: PostgresError)

/// The byte stream under one PostgreSQL session. Protocol code is written
/// once against this transport.
type =Link =
  | Plain(reactor: =Reactor, handle: SocketHandle, timeout: WaitTimeout)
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
// CloseComplete ('3'), which pkg:postgres/wire decodes as UnknownMessage.
let closeCompleteTag: Int = 51
let notificationTag: Int = 65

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
      || string.contains(of: path, substring: "\u{0}")) {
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
  return match net.waitTimeout(milliseconds: timeoutMilliseconds) {
    Err(error) => Err(Transport(error: error)),
    Ok(timeout) => match tcp.connect(
      host: host,
      port: port,
      timeoutMilliseconds: timeoutMilliseconds,
    ) {
      Err(error) => Err(Transport(error: error)),
      Ok(=connected) => {
        let SocketDetached(reactor: =reactor, handle: handle) = tcp.detach(socket: connected)
        produce await startSession(
          link: Plain(reactor: reactor, handle: handle, timeout: timeout),
          user: user,
          password: password,
          database: database,
        )
      },
    },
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
            abandonSocket(socket: ended)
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
              abandonSocket(socket: answered)
              produce Err(TlsRefused)
            },
            _ => {
              abandonSocket(socket: answered)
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
      abandonLink(link: link)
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
  return match net.waitTimeout(milliseconds: timeoutMilliseconds) {
    Err(error) => {
      abandonReactor(reactor: reactor)
      produce Err(Transport(error: error))
    },
    Ok(timeout) => match tcp.connectOn(
      reactor: reactor,
      host: host,
      port: port,
      timeoutMilliseconds: timeoutMilliseconds,
    ) {
      SocketConnectFailed(=remaining, error) => {
        abandonReactor(reactor: remaining)
        produce Err(Transport(error: error))
      },
      SocketConnected(=connected) => {
        let SocketDetached(reactor: =nextReactor, handle: handle) = tcp.detach(
          socket: connected,
        )
        produce await startSession(
          link: Plain(reactor: nextReactor, handle: handle, timeout: timeout),
          user: user,
          password: password,
          database: database,
        )
      },
    },
  }
}

function detachShared(client: =Client): =SharedPoolOpenStep {
  let Client(
    link: =connected, buffer: buffer, transactionStatus: status,
    pendingNotifications: pending, pool: _,
  ) = client
  return match connected {
    Plain(=reactor, handle, _) => SharedPoolOpened(
      reactor: reactor,
      pool: SharedPool(
        idle: [SharedSession(
          socket: handle, buffer: buffer, transactionStatus: status,
          pendingNotifications: pending,
        )],
        active: None,
      ),
    ),
    // connectShared only establishes plaintext sessions; a TLS session owns
    // its engine and cannot be detached onto a shared reactor.
    Encrypted(=stream, _) => {
      abandonSession(stream: stream)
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

/// Pipeline multiple parameterized statements over one extended-query cycle
/// (`Parse` + `Bind` + `Describe` + `Execute` per statement, followed by a
/// single trailing `Sync`), draining incoming responses while sending so large
/// pipelined requests and result sets cannot deadlock on TCP buffers.
///
/// Because PostgreSQL shares one `Sync` across the batch, when the connection
/// is not already in an explicit transaction the server executes the batch in
/// an implicit transaction block: a mid-batch failure rolls back earlier
/// statements in the batch and skips remaining statements until `Sync`, while
/// a deferred constraint violation fails at `Sync` after all statements finish
/// (`BatchRejected` with `index: None`). Explicit `BEGIN`/`COMMIT` statements
/// override implicit transaction boundaries. Every `QueryResult.transactionStatus`
/// in `BatchSucceeded.results` reflects the batch's final `ReadyForQuery`
/// status. An empty list succeeds immediately without network I/O.
export function queryBatch(
  client: =Client,
  queries: List<BatchQuery>,
): =BatchQueryStep {
  return match queries {
    [] => BatchSucceeded(client: client, results: []),
    _ => match convertBatchQueries(queries: queries, reversed: [], count: 0) {
      Err(error) => BatchInvalid(client: client, error: error),
      Ok(BatchConversion(statements, expectedCount)) => match wire.queryBatch(
        statements: statements,
      ) {
        Err(error) => BatchInvalid(client: client, error: Protocol(message: error.message)),
        Ok(contents) => {
          let Client(
            link: =connected, buffer: buffer, transactionStatus: _,
            pendingNotifications: pending, pool: pool,
          ) = client
          let initialState = BatchState(
            expectedCount: expectedCount,
            completedCount: 0,
            completed: [],
            phase: AwaitingParseComplete,
            fields: [],
            rows: [],
            rejected: None,
            pending: pending,
          )
          produce match connected {
            Plain(=reactor, handle, timeout) => drivePlainBatch(
              reactor: reactor,
              handle: handle,
              timeout: timeout,
              pool: pool,
              contents: contents,
              writeOffset: 0,
              interest: AwaitingRead,
              buffer: buffer,
              readOffset: 0,
              state: initialState,
            ),
            Encrypted(=stream, timeoutMilliseconds) => match tls.startExchange(
              stream: stream,
              contents: contents,
              timeoutMilliseconds: timeoutMilliseconds,
            ) {
              TlsExchangeStartFailed(=reactor, error) => {
                abandonReactor(reactor: reactor)
                produce BatchConnectionLost(error: Tls(error: error))
              },
              TlsExchangeStarted(=exchange) => driveTlsBatchExchange(
                exchange: exchange,
                timeoutMilliseconds: timeoutMilliseconds,
                pool: pool,
                buffer: buffer,
                readOffset: 0,
                state: initialState,
              ),
            },
          }
        },
      },
    },
  }
}

function convertBatchQueries(
  queries: List<BatchQuery>,
  reversed: List<BatchStatement>,
  count: Int,
): Result<BatchConversion, PostgresError> {
  return match queries {
    [] => Ok(BatchConversion(
      statements: list.reverse(of: reversed),
      count: count,
    )),
    [BatchQuery(sql, parameters), ...rest] => match count + 1 {
      Err(_) => Err(Protocol(message: "PostgreSQL batch statement count overflow")),
      Ok(nextCount) => convertBatchQueries(
        queries: rest,
        reversed: list.prepend(
          item: BatchStatement(sql: sql, parameters: parameters),
          onto: reversed,
        ),
        count: nextCount,
      ),
    },
  }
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
      let Client(
        link: =connected, buffer: buffer, transactionStatus: _,
        pendingNotifications: pending, pool: pool,
      ) = client
      produce match send(link: connected, contents: contents) {
        SendFailed(error) => QueryConnectionLost(error: error),
        Sent(=afterWrite) => collectQuery(
          link: afterWrite,
          buffer: buffer,
          offset: 0,
          pending: pending,
          pool: pool,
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
      let Client(
        link: =connected, buffer: buffer, transactionStatus: _,
        pendingNotifications: pending, pool: pool,
      ) = client
      produce match send(link: connected, contents: contents) {
        SendFailed(error) => CommandConnectionLost(error: error),
        Sent(=afterWrite) => collectCommand(
          link: afterWrite,
          buffer: buffer,
          offset: 0,
          pending: pending,
          pool: pool,
          command: command,
          acknowledgement: Unacknowledged,
          rejected: None,
        ),
      }
    },
  }
}

type Acknowledgement =
  | Acknowledged
  | Unacknowledged

/// Read through ReadyForQuery, so the next request starts synchronized after
/// both success and an SQL error.
function collectCommand(
  link: =Link,
  buffer: Bytes,
  offset: Int,
  pending: NotificationQueue,
  pool: Option<Identity>,
  command: StatementCommand,
  acknowledgement: Acknowledgement,
  rejected: Option<List<ErrorField>>,
): =CommandStep {
  return match receiveAt(link: link, buffer: buffer, offset: offset) {
    MessageAtFailed(error) => CommandConnectionLost(error: error),
    MessageAtReceived(=next, message, nextBuffer, nextOffset) => match message {
      NoticeResponse(_) | ParameterStatus(_, _) => collectCommand(
        link: next,
        buffer: nextBuffer,
        offset: nextOffset,
        pending: pending,
        pool: pool,
        command: command,
        acknowledgement: acknowledgement,
        rejected: rejected,
      ),
      ErrorResponse(fields) => collectCommand(
        link: next,
        buffer: nextBuffer,
        offset: nextOffset,
        pending: pending,
        pool: pool,
        command: command,
        acknowledgement: acknowledgement,
        rejected: Some(fields),
      ),
      ReadyForQuery(status) => {
        let rest = compactBuffer(buffer: nextBuffer, offset: nextOffset)
        produce match rejected {
          Some(fields) => CommandRejected(
            client: Client(
              link: next, buffer: rest, transactionStatus: status,
              pendingNotifications: pending, pool: pool,
            ),
            fields: fields,
          ),
          None => if (acknowledgement == Acknowledged) {
            produce CommandSucceeded(
              client: Client(
                link: next, buffer: rest, transactionStatus: status,
                pendingNotifications: pending, pool: pool,
              ),
            )
          } else {
            abandonLink(link: next)
            produce CommandConnectionLost(error: Protocol(
              message: "PostgreSQL did not acknowledge a prepared-statement command",
            ))
          },
        }
      },
      _ => if (acknowledgedCommand(message: message) == Some(command)) {
        produce collectCommand(
          link: next,
          buffer: nextBuffer,
          offset: nextOffset,
          pending: pending,
          pool: pool,
          command: command,
          acknowledgement: Acknowledged,
          rejected: rejected,
        )
      } else {
        produce match queueNotification(
          message: message,
          pending: pending,
          unexpected: "unexpected PostgreSQL prepared-statement response",
        ) {
          Ok(queued) => collectCommand(
            link: next,
            buffer: nextBuffer,
            offset: nextOffset,
            pending: queued,
            pool: pool,
            command: command,
            acknowledgement: acknowledgement,
            rejected: rejected,
          ),
          Err(error) => {
            abandonLink(link: next)
            produce CommandConnectionLost(error: error)
          },
        }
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
        Sending(_, _) => if (writable == IsReady) {
          produce startToPoll(step: driveSharedSend(
            reactor: reactor,
            idle: idle,
            operation: operation,
          ))
        } else if (closed == HungUp) {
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
        Receiving => if (readable == IsReady || closed == HungUp) {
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
            session: receivedInto(
              session: session, buffer: combined, pending: session.pendingNotifications,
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
  return decodeSharedAvailableAt(
    reactor: reactor,
    idle: idle,
    operation: operation,
    offset: 0,
  )
}

function decodeSharedAvailableAt(
  reactor: =Reactor,
  idle: List<SharedSession>,
  operation: QueryOperation,
  offset: Int,
): =SharedQueryPollStep {
  let QueryOperation(
    session: session,
    phase: _,
    fields: fields,
    rows: rows,
    commandTag: commandTag,
    rejected: rejected,
  ) = operation
  return match wire.decodeAt(buffer: session.buffer, offset: offset) {
    NeedMoreAt => watchSharedRead(
      reactor: reactor,
      idle: idle,
      operation: receivingOperation(
        session: receivedInto(
          session: session,
          buffer: compactBuffer(buffer: session.buffer, offset: offset),
          pending: session.pendingNotifications,
        ),
        fields: fields,
        rows: rows,
        commandTag: commandTag,
        rejected: rejected,
      ),
    ),
    DecodeFailedAt(error) => closeSharedPoll(
      reactor: reactor,
      idle: idle,
      session: session,
      error: Protocol(message: error.message),
    ),
    DecodedAt(message, nextOffset) => consumeSharedMessage(
      reactor: reactor,
      idle: idle,
      session: session,
      offset: nextOffset,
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
  offset: Int,
  fields: List<Field>,
  rows: List<Row>,
  commandTag: String,
  rejected: Option<List<ErrorField>>,
  message: BackendMessage,
): =SharedQueryPollStep {
  return match message {
    RowDescription(nextFields) => decodeSharedAvailableAt(
      reactor: reactor,
      idle: idle,
      operation: receivingOperation(
        session: session, fields: nextFields, rows: rows,
        commandTag: commandTag, rejected: rejected,
      ),
      offset: offset,
    ),
    DataRow(cells) => decodeSharedAvailableAt(
      reactor: reactor,
      idle: idle,
      operation: receivingOperation(
        session: session,
        fields: fields,
        rows: list.prepend(item: Row(cells: cells), onto: rows),
        commandTag: commandTag,
        rejected: rejected,
      ),
      offset: offset,
    ),
    CommandComplete(tag) => decodeSharedAvailableAt(
      reactor: reactor,
      idle: idle,
      operation: receivingOperation(
        session: session, fields: fields, rows: rows,
        commandTag: tag, rejected: rejected,
      ),
      offset: offset,
    ),
    ErrorResponse(errorFields) => decodeSharedAvailableAt(
      reactor: reactor,
      idle: idle,
      operation: receivingOperation(
        session: session, fields: fields, rows: rows,
        commandTag: commandTag, rejected: Some(errorFields),
      ),
      offset: offset,
    ),
    ReadyForQuery(status) => {
      let ready = SharedSession(
        socket: session.socket,
        buffer: compactBuffer(buffer: session.buffer, offset: offset),
        transactionStatus: status,
        pendingNotifications: session.pendingNotifications,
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
      decodeSharedAvailableAt(
        reactor: reactor,
        idle: idle,
        operation: receivingOperation(
          session: session, fields: fields, rows: rows,
          commandTag: commandTag, rejected: rejected,
        ),
        offset: offset,
      ),
    PortalSuspended => closeSharedPoll(
      reactor: reactor,
      idle: idle,
      session: session,
      error: Protocol(message: "unexpected PortalSuspended for unbounded execute"),
    ),
    _ => match queueNotification(
      message: message,
      pending: session.pendingNotifications,
      unexpected: "unexpected PostgreSQL query response",
    ) {
      Ok(queued) => decodeSharedAvailableAt(
        reactor: reactor,
        idle: idle,
        operation: receivingOperation(
          session: receivedInto(session: session, buffer: session.buffer, pending: queued),
          fields: fields, rows: rows,
          commandTag: commandTag, rejected: rejected,
        ),
        offset: offset,
      ),
      Err(error) => closeSharedPoll(
        reactor: reactor,
        idle: idle,
        session: session,
        error: error,
      ),
    },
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

export type =SharedNotificationsStep = SharedNotifications(
  pool: =SharedPool,
  notifications: List<Notification>,
)

/// `takeNotifications` for a shared pool. A query still in progress keeps its
/// notifications until it completes.
export function takeSharedNotifications(pool: =SharedPool): =SharedNotificationsStep {
  let SharedPool(idle: idle, active: active) = pool
  return SharedNotifications(
    pool: SharedPool(
      idle: list.map(over: idle, transform: (item) => receivedInto(
        session: item, buffer: item.buffer, pending: noNotifications,
      )),
      active: active,
    ),
    notifications: list.reverse(of: list.fold(
      over: idle,
      from: [],
      with: (accumulated, item) => collectNotifications(
        queue: item.pendingNotifications, newest: accumulated,
      ),
    )),
  )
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
  let Client(
    link: =connected, buffer: _, transactionStatus: _,
    pendingNotifications: _, pool: _,
  ) = client
  return match wire.terminate(unused: 0) {
    Err(error) => {
      abandonLink(link: connected)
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
      abandonLink(link: next)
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
      abandonLink(link: next)
        produce Err(Authentication(message: "server does not offer SCRAM-SHA-256"))
      },
      ErrorResponse(fields) => {
      abandonLink(link: next)
        produce Err(Server(fields: fields))
      },
      _ => {
      abandonLink(link: next)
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
      abandonLink(link: link)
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
      abandonLink(link: link)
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
      abandonLink(link: next)
        produce Err(Server(fields: fields))
      },
      AuthenticationRequest(authentication: SaslContinue(serverFirst)) => match parseScram(
        value: serverFirst,
      ) {
        Err(ScramError(message)) => {
      abandonLink(link: next)
          produce Err(Authentication(message: message))
        },
        Ok(attributes) => match scramChallenge(
          attributes: attributes,
          clientNonce: clientNonce,
        ) {
          Err(ScramError(message)) => {
      abandonLink(link: next)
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
                abandonLink(link: next)
                produce Err(error)
              },
              Ok(proof) => match wire.saslResponse(
                clientFinal: proof.clientFinal,
              ) {
                Err(error) => {
                  abandonLink(link: next)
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
      abandonLink(link: next)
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
      abandonLink(link: next)
          produce Err(Authentication(message: message))
        },
        Ok(attributes) => match attributes.error {
          Some(message) => {
      abandonLink(link: next)
            produce Err(Authentication(message: "SCRAM server error: " + message))
          },
          None => match attributes.verifier {
            Some(verifier) => if (verifier == expectedServerSignature) {
              produce await authenticateAfterScram(link: next, buffer: rest)
            } else {
      abandonLink(link: next)
              produce Err(Authentication(message: "SCRAM server signature mismatch"))
            },
            None => {
      abandonLink(link: next)
              produce Err(Authentication(message: "SCRAM final message lacks verifier"))
            },
          },
        },
      },
      ErrorResponse(fields) => {
      abandonLink(link: next)
        produce Err(Server(fields: fields))
      },
      _ => {
      abandonLink(link: next)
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
      abandonLink(link: next)
        produce Err(Server(fields: fields))
      },
      _ => {
      abandonLink(link: next)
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
        pendingNotifications: noNotifications,
        pool: None,
      )),
      ParameterStatus(_, _) => await drainStartup(link: next, buffer: rest),
      BackendKeyData(_, _) => await drainStartup(link: next, buffer: rest),
      NoticeResponse(_) => await drainStartup(link: next, buffer: rest),
      ErrorResponse(fields) => {
      abandonLink(link: next)
        produce Err(Server(fields: fields))
      },
      _ => {
      abandonLink(link: next)
        produce Err(Protocol(message: "unexpected PostgreSQL startup drain message"))
      },
    },
  }
}

function collectQuery(
  link: =Link,
  buffer: Bytes,
  offset: Int,
  pending: NotificationQueue,
  pool: Option<Identity>,
  fields: List<Field>,
  rows: List<Row>,
  commandTag: String,
  rejected: Option<List<ErrorField>>,
): =QueryStep {
  return match receiveAt(link: link, buffer: buffer, offset: offset) {
    MessageAtFailed(error) => QueryConnectionLost(error: error),
    MessageAtReceived(=next, message, nextBuffer, nextOffset) => match message {
      RowDescription(nextFields) => collectQuery(
        link: next,
        buffer: nextBuffer,
        offset: nextOffset,
        pending: pending,
        pool: pool,
        fields: nextFields,
        rows: rows,
        commandTag: commandTag,
        rejected: rejected,
      ),
      DataRow(cells) => collectQuery(
        link: next,
        buffer: nextBuffer,
        offset: nextOffset,
        pending: pending,
        pool: pool,
        fields: fields,
        rows: list.prepend(item: Row(cells: cells), onto: rows),
        commandTag: commandTag,
        rejected: rejected,
      ),
      CommandComplete(tag) => collectQuery(
        link: next,
        buffer: nextBuffer,
        offset: nextOffset,
        pending: pending,
        pool: pool,
        fields: fields,
        rows: rows,
        commandTag: tag,
        rejected: rejected,
      ),
      ErrorResponse(errorFields) => collectQuery(
        link: next,
        buffer: nextBuffer,
        offset: nextOffset,
        pending: pending,
        pool: pool,
        fields: fields,
        rows: rows,
        commandTag: commandTag,
        rejected: Some(errorFields),
      ),
      ReadyForQuery(status) => {
        let =client = Client(
          link: next,
          buffer: compactBuffer(buffer: nextBuffer, offset: nextOffset),
          transactionStatus: status,
          pendingNotifications: pending,
          pool: pool,
        )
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
      // The server may report a changed parameter at any time, for example
      // after SET or a configuration reload.
      ParseComplete | BindComplete | NoData | EmptyQueryResponse | NoticeResponse(_)
        | ParameterStatus(_, _) => collectQuery(
        link: next,
        buffer: nextBuffer,
        offset: nextOffset,
        pending: pending,
        pool: pool,
        fields: fields,
        rows: rows,
        commandTag: commandTag,
        rejected: rejected,
      ),
      PortalSuspended => {
      abandonLink(link: next)
        produce QueryConnectionLost(error: Protocol(
          message: "unexpected PortalSuspended for unbounded execute",
        ))
      },
      _ => match queueNotification(
        message: message,
        pending: pending,
        unexpected: "unexpected PostgreSQL query response",
      ) {
        Ok(queued) => collectQuery(
          link: next,
          buffer: nextBuffer,
          offset: nextOffset,
          pending: queued,
          pool: pool,
          fields: fields,
          rows: rows,
          commandTag: commandTag,
          rejected: rejected,
        ),
        Err(error) => {
          abandonLink(link: next)
          produce QueryConnectionLost(error: error)
        },
      },
    },
  }
}

function timeoutError(operation: String): SystemError {
  return SystemError(
    kind: TimedOut,
    operation: operation,
    subject: None,
    code: None,
    message: "operation timed out",
  )
}

function appendReceivedChunk(
  remaining: Bytes,
  chunk: Bytes,
): Result<Bytes, PostgresError> {
  return match bytes.length(of: remaining) + bytes.length(of: chunk) {
    Err(_) => Err(Protocol(message: "PostgreSQL receive buffer overflow")),
    Ok(length) => if (length > maximumBufferedBytes) {
      produce Err(Protocol(message: "PostgreSQL receive buffer exceeds 64 MiB"))
    } else if (bytes.length(of: remaining) == 0) {
      produce Ok(chunk)
    } else {
      produce Ok(bytes.concat(left: remaining, right: chunk))
    },
  }
}

function completeBatchStatement(
  state: BatchState,
  entry: BatchEntry,
): BatchStepOutcome {
  return match state.completedCount + 1 {
    Err(_) => BatchProtocolError(error: Protocol(
      message: "PostgreSQL batch response count overflow",
    )),
    Ok(nextCompletedCount) => if (nextCompletedCount > state.expectedCount) {
      produce BatchProtocolError(error: Protocol(
        message: "PostgreSQL batch returned more results than statements",
      ))
    } else {
      let nextPhase = if (nextCompletedCount == state.expectedCount) {
        produce AwaitingReadyForQuery
      } else {
        produce AwaitingParseComplete
      }
      produce BatchContinue(state: BatchState(
        expectedCount: state.expectedCount,
        completedCount: nextCompletedCount,
        completed: list.prepend(item: entry, onto: state.completed),
        phase: nextPhase,
        fields: [],
        rows: [],
        rejected: None,
        pending: state.pending,
      ))
    },
  }
}

type SendState =
  | SendComplete
  | SendOutstanding

function stepBatchMessage(
  state: BatchState,
  message: BackendMessage,
  sendState: SendState,
): BatchStepOutcome {
  return match message {
    NoticeResponse(_) | ParameterStatus(_, _) => BatchContinue(state: state),
    PortalSuspended => BatchProtocolError(error: Protocol(
      message: "unexpected PortalSuspended for unbounded execute",
    )),
    ReadyForQuery(status) => if (sendState == SendOutstanding) {
      produce BatchProtocolError(error: Protocol(
        message: "unexpected PostgreSQL ReadyForQuery before batch write completed",
      ))
    } else {
      produce match state.rejected {
        Some(BatchRejection(index, errorFields)) => BatchFinishedRejected(
          index: index,
          fields: errorFields,
          status: status,
          pending: state.pending,
        ),
        None => if (state.phase == AwaitingReadyForQuery
          && state.completedCount == state.expectedCount) {
          produce BatchFinishedSucceeded(
            results: finalizeBatchResults(
              entries: state.completed,
              status: status,
              acc: [],
            ),
            status: status,
            pending: state.pending,
          )
        } else {
          produce BatchProtocolError(error: Protocol(
            message: "PostgreSQL batch ended before all statements completed",
          ))
        },
      }
    },
    ErrorResponse(errorFields) => match state.rejected {
      Some(existing) => BatchContinue(state: BatchState(
        expectedCount: state.expectedCount,
        completedCount: state.completedCount,
        completed: state.completed,
        phase: AwaitingReadyForQuery,
        fields: [],
        rows: [],
        rejected: Some(existing),
        pending: state.pending,
      )),
      None => {
        let errorIndex = if (state.phase == AwaitingReadyForQuery) {
          produce None
        } else {
          produce Some(state.completedCount)
        }
        produce BatchContinue(state: BatchState(
          expectedCount: state.expectedCount,
          completedCount: state.completedCount,
          completed: state.completed,
          phase: AwaitingReadyForQuery,
          fields: [],
          rows: [],
          rejected: Some(BatchRejection(index: errorIndex, fields: errorFields)),
          pending: state.pending,
        ))
      },
    },
    ParseComplete => match state.rejected {
      Some(_) => BatchProtocolError(error: Protocol(
        message: "unexpected PostgreSQL ParseComplete after ErrorResponse",
      )),
      None => match state.phase {
        AwaitingParseComplete => BatchContinue(state: BatchState(
          expectedCount: state.expectedCount,
          completedCount: state.completedCount,
          completed: state.completed,
          phase: AwaitingBindComplete,
          fields: [],
          rows: [],
          rejected: None,
          pending: state.pending,
        )),
        _ => BatchProtocolError(error: Protocol(
          message: "unexpected PostgreSQL ParseComplete",
        )),
      },
    },
    BindComplete => match state.rejected {
      Some(_) => BatchProtocolError(error: Protocol(
        message: "unexpected PostgreSQL BindComplete after ErrorResponse",
      )),
      None => match state.phase {
        AwaitingBindComplete => BatchContinue(state: BatchState(
          expectedCount: state.expectedCount,
          completedCount: state.completedCount,
          completed: state.completed,
          phase: AwaitingDescribe,
          fields: [],
          rows: [],
          rejected: None,
          pending: state.pending,
        )),
        _ => BatchProtocolError(error: Protocol(
          message: "unexpected PostgreSQL BindComplete",
        )),
      },
    },
    RowDescription(nextFields) => match state.rejected {
      Some(_) => BatchProtocolError(error: Protocol(
        message: "unexpected PostgreSQL RowDescription after ErrorResponse",
      )),
      None => match state.phase {
        AwaitingDescribe => BatchContinue(state: BatchState(
          expectedCount: state.expectedCount,
          completedCount: state.completedCount,
          completed: state.completed,
          phase: AwaitingRowsOrComplete,
          fields: nextFields,
          rows: [],
          rejected: None,
          pending: state.pending,
        )),
        _ => BatchProtocolError(error: Protocol(
          message: "unexpected PostgreSQL RowDescription",
        )),
      },
    },
    NoData => match state.rejected {
      Some(_) => BatchProtocolError(error: Protocol(
        message: "unexpected PostgreSQL NoData after ErrorResponse",
      )),
      None => match state.phase {
        AwaitingDescribe => BatchContinue(state: BatchState(
          expectedCount: state.expectedCount,
          completedCount: state.completedCount,
          completed: state.completed,
          phase: AwaitingNoDataComplete,
          fields: [],
          rows: [],
          rejected: None,
          pending: state.pending,
        )),
        _ => BatchProtocolError(error: Protocol(
          message: "unexpected PostgreSQL NoData",
        )),
      },
    },
    DataRow(cells) => match state.rejected {
      Some(_) => BatchProtocolError(error: Protocol(
        message: "unexpected PostgreSQL DataRow after ErrorResponse",
      )),
      None => match state.phase {
        AwaitingRowsOrComplete => BatchContinue(state: BatchState(
          expectedCount: state.expectedCount,
          completedCount: state.completedCount,
          completed: state.completed,
          phase: AwaitingRowsOrComplete,
          fields: state.fields,
          rows: list.prepend(item: Row(cells: cells), onto: state.rows),
          rejected: None,
          pending: state.pending,
        )),
        _ => BatchProtocolError(error: Protocol(
          message: "unexpected PostgreSQL DataRow",
        )),
      },
    },
    CommandComplete(tag) => match state.rejected {
      Some(_) => BatchProtocolError(error: Protocol(
        message: "unexpected PostgreSQL CommandComplete after ErrorResponse",
      )),
      None => match state.phase {
        AwaitingRowsOrComplete | AwaitingNoDataComplete => completeBatchStatement(
          state: state,
          entry: BatchEntry(
            fields: state.fields,
            rows: list.reverse(of: state.rows),
            commandTag: tag,
          ),
        ),
        _ => BatchProtocolError(error: Protocol(
          message: "unexpected PostgreSQL CommandComplete",
        )),
      },
    },
    EmptyQueryResponse => match state.rejected {
      Some(_) => BatchProtocolError(error: Protocol(
        message: "unexpected PostgreSQL EmptyQueryResponse after ErrorResponse",
      )),
      None => match state.phase {
        AwaitingNoDataComplete => completeBatchStatement(
          state: state,
          entry: BatchEntry(fields: [], rows: [], commandTag: ""),
        ),
        _ => BatchProtocolError(error: Protocol(
          message: "unexpected PostgreSQL EmptyQueryResponse",
        )),
      },
    },
    _ => match queueNotification(
      message: message,
      pending: state.pending,
      unexpected: "unexpected PostgreSQL batch query response",
    ) {
      Ok(queued) => BatchContinue(state: BatchState(
        expectedCount: state.expectedCount,
        completedCount: state.completedCount,
        completed: state.completed,
        phase: state.phase,
        fields: state.fields,
        rows: state.rows,
        rejected: state.rejected,
        pending: queued,
      )),
      Err(error) => BatchProtocolError(error: error),
    },
  }
}

/// Whether the reactor also watches the connection for writability.
type WriteInterest =
  | AwaitingWrite
  | AwaitingRead

function drivePlainBatch(
  reactor: =Reactor,
  handle: SocketHandle,
  timeout: WaitTimeout,
  pool: Option<Identity>,
  contents: Bytes,
  writeOffset: Int,
  interest: WriteInterest,
  buffer: Bytes,
  readOffset: Int,
  state: BatchState,
): =BatchQueryStep {
  let totalWrite = bytes.length(of: contents)
  let sendState = writeOffset >= totalWrite ? SendComplete : SendOutstanding
  return match wire.decodeAt(buffer: buffer, offset: readOffset) {
    DecodeFailedAt(error) => {
      abandonReactor(reactor: reactor)
      produce BatchConnectionLost(error: Protocol(message: error.message))
    },
    DecodedAt(message, nextReadOffset) => match stepBatchMessage(
      state: state,
      message: message,
      sendState: sendState,
    ) {
      BatchContinue(nextState) => drivePlainBatch(
        reactor: reactor,
        handle: handle,
        timeout: timeout,
        pool: pool,
        contents: contents,
        writeOffset: writeOffset,
        interest: interest,
        buffer: buffer,
        readOffset: nextReadOffset,
        state: nextState,
      ),
      BatchProtocolError(error) => {
        abandonReactor(reactor: reactor)
        produce BatchConnectionLost(error: error)
      },
      BatchFinishedSucceeded(results, status, pending) => BatchSucceeded(
        client: Client(
          link: Plain(reactor: reactor, handle: handle, timeout: timeout),
          buffer: compactBuffer(buffer: buffer, offset: nextReadOffset),
          transactionStatus: status,
          pendingNotifications: pending,
          pool: pool,
        ),
        results: results,
      ),
      BatchFinishedRejected(index, fields, status, pending) => BatchRejected(
        client: Client(
          link: Plain(reactor: reactor, handle: handle, timeout: timeout),
          buffer: compactBuffer(buffer: buffer, offset: nextReadOffset),
          transactionStatus: status,
          pendingNotifications: pending,
          pool: pool,
        ),
        index: index,
        fields: fields,
      ),
    },
    NeedMoreAt => {
      let remaining = compactBuffer(buffer: buffer, offset: readOffset)
      let connection = tcp.connection(handle: handle)
      produce if (sendState == SendOutstanding) {
        produce match net.writeFrom(
          reactor: reactor,
          connection: connection,
          contents: contents,
          from: writeOffset,
        ) {
          WriteProgress(=afterWrite, count) => match writeOffset + count {
            Err(_) => {
              abandonReactor(reactor: afterWrite)
              produce BatchConnectionLost(error: Protocol(
                message: "PostgreSQL batch write offset overflow",
              ))
            },
            Ok(nextWriteOffset) => if (nextWriteOffset >= totalWrite && interest == AwaitingWrite) {
              produce match net.watch(
                reactor: afterWrite,
                connection: connection,
                interest: Readable,
              ) {
                WatchFailed(=failed, error) => {
                  abandonReactor(reactor: failed)
                  produce BatchConnectionLost(error: Transport(error: error))
                },
                Watching(=afterReset) => drivePlainBatch(
                  reactor: afterReset,
                  handle: handle,
                  timeout: timeout,
                  pool: pool,
                  contents: contents,
                  writeOffset: nextWriteOffset,
                  interest: AwaitingRead,
                  buffer: remaining,
                  readOffset: 0,
                  state: state,
                ),
              }
            } else {
              produce drivePlainBatch(
                reactor: afterWrite,
                handle: handle,
                timeout: timeout,
                pool: pool,
                contents: contents,
                writeOffset: nextWriteOffset,
                interest: interest,
                buffer: remaining,
                readOffset: 0,
                state: state,
              )
            },
          },
          WriteFailed(=afterWrite, error) => {
            abandonReactor(reactor: afterWrite)
            produce BatchConnectionLost(error: Transport(error: error))
          },
          WriteWouldBlock(=afterWrite) => match net.read(
            reactor: afterWrite,
            connection: connection,
            maximumBytes: 65536,
          ) {
            ReadData(=afterRead, chunk) => match appendReceivedChunk(
              remaining: remaining,
              chunk: chunk,
            ) {
              Err(error) => {
                abandonReactor(reactor: afterRead)
                produce BatchConnectionLost(error: error)
              },
              Ok(nextBuffer) => drivePlainBatch(
                reactor: afterRead,
                handle: handle,
                timeout: timeout,
                pool: pool,
                contents: contents,
                writeOffset: writeOffset,
                interest: interest,
                buffer: nextBuffer,
                readOffset: 0,
                state: state,
              ),
            },
            ReadEnd(=afterRead) => {
              abandonReactor(reactor: afterRead)
              produce BatchConnectionLost(error: ConnectionClosed)
            },
            ReadFailed(=afterRead, error) => {
              abandonReactor(reactor: afterRead)
              produce BatchConnectionLost(error: Transport(error: error))
            },
            ReadWouldBlock(=afterRead) => if (interest == AwaitingWrite) {
              produce waitPlainBatch(
                reactor: afterRead,
                handle: handle,
                timeout: timeout,
                pool: pool,
                contents: contents,
                writeOffset: writeOffset,
                buffer: remaining,
                state: state,
              )
            } else {
              produce match net.watch(
                reactor: afterRead,
                connection: connection,
                interest: ReadableAndWritable,
              ) {
                WatchFailed(=failed, error) => {
                  abandonReactor(reactor: failed)
                  produce BatchConnectionLost(error: Transport(error: error))
                },
                Watching(=afterWatch) => waitPlainBatch(
                  reactor: afterWatch,
                  handle: handle,
                  timeout: timeout,
                  pool: pool,
                  contents: contents,
                  writeOffset: writeOffset,
                  buffer: remaining,
                  state: state,
                ),
              }
            },
          },
        }
      } else {
        produce match plainReadChunk(
          reactor: reactor,
          handle: handle,
          timeout: timeout,
        ) {
          ChunkFailed(error) => BatchConnectionLost(error: error),
          ChunkEnd(=ended) => {
            abandonLink(link: ended)
            produce BatchConnectionLost(error: ConnectionClosed)
          },
          Chunk(=nextLink, chunk) => match nextLink {
            Plain(=nextReactor, nextHandle, nextTimeout) => match appendReceivedChunk(
              remaining: remaining,
              chunk: chunk,
            ) {
              Err(error) => {
                abandonReactor(reactor: nextReactor)
                produce BatchConnectionLost(error: error)
              },
              Ok(nextBuffer) => drivePlainBatch(
                reactor: nextReactor,
                handle: nextHandle,
                timeout: nextTimeout,
                pool: pool,
                contents: contents,
                writeOffset: writeOffset,
                interest: AwaitingRead,
                buffer: nextBuffer,
                readOffset: 0,
                state: state,
              ),
            },
            Encrypted(=stream, _) => {
              abandonSession(stream: stream)
              produce BatchConnectionLost(error: Protocol(
                message: "unexpected encrypted link in plaintext batch",
              ))
            },
          },
        }
      }
    },
  }
}

function waitPlainBatch(
  reactor: =Reactor,
  handle: SocketHandle,
  timeout: WaitTimeout,
  pool: Option<Identity>,
  contents: Bytes,
  writeOffset: Int,
  buffer: Bytes,
  state: BatchState,
): =BatchQueryStep {
  return match net.wait(reactor: reactor, timeout: timeout) {
    Ready(=afterWait, _) => drivePlainBatch(
      reactor: afterWait,
      handle: handle,
      timeout: timeout,
      pool: pool,
      contents: contents,
      writeOffset: writeOffset,
      interest: AwaitingWrite,
      buffer: buffer,
      readOffset: 0,
      state: state,
    ),
    WaitTimedOut(=afterWait) => {
      abandonReactor(reactor: afterWait)
      produce BatchConnectionLost(error: Transport(
        error: timeoutError(operation: "postgres.queryBatch"),
      ))
    },
    ReactorWaitFailed(=afterWait, error) => {
      abandonReactor(reactor: afterWait)
      produce BatchConnectionLost(error: Transport(error: error))
    },
  }
}

function driveTlsBatchExchange(
  exchange: =TlsExchange,
  timeoutMilliseconds: Int,
  pool: Option<Identity>,
  buffer: Bytes,
  readOffset: Int,
  state: BatchState,
): =BatchQueryStep {
  return match wire.decodeAt(buffer: buffer, offset: readOffset) {
    DecodeFailedAt(error) => {
      abandonExchange(exchange: exchange)
      produce BatchConnectionLost(error: Protocol(message: error.message))
    },
    DecodedAt(message, nextReadOffset) => match stepBatchMessage(
      state: state,
      message: message,
      sendState: SendOutstanding,
    ) {
      BatchContinue(nextState) => driveTlsBatchExchange(
        exchange: exchange,
        timeoutMilliseconds: timeoutMilliseconds,
        pool: pool,
        buffer: buffer,
        readOffset: nextReadOffset,
        state: nextState,
      ),
      BatchProtocolError(error) => {
        abandonExchange(exchange: exchange)
        produce BatchConnectionLost(error: error)
      },
      BatchFinishedSucceeded(_, _, _) | BatchFinishedRejected(_, _, _, _) => {
        abandonExchange(exchange: exchange)
        produce BatchConnectionLost(error: Protocol(
          message: "unexpected PostgreSQL ReadyForQuery before batch write completed",
        ))
      },
    },
    NeedMoreAt => {
      let remaining = compactBuffer(buffer: buffer, offset: readOffset)
      produce match tls.stepExchange(exchange: exchange) {
        TlsExchangeData(=nextExchange, chunk) => match appendReceivedChunk(
          remaining: remaining,
          chunk: chunk,
        ) {
          Err(error) => {
            abandonExchange(exchange: nextExchange)
            produce BatchConnectionLost(error: error)
          },
          Ok(nextBuffer) => driveTlsBatchExchange(
            exchange: nextExchange,
            timeoutMilliseconds: timeoutMilliseconds,
            pool: pool,
            buffer: nextBuffer,
            readOffset: 0,
            state: state,
          ),
        },
        TlsExchangeWritten(=stream) => collectTlsBatchAfterWrite(
          stream: stream,
          timeoutMilliseconds: timeoutMilliseconds,
          pool: pool,
          buffer: remaining,
          readOffset: 0,
          state: state,
        ),
        TlsExchangeEof(=reactor) => {
          abandonReactor(reactor: reactor)
          produce BatchConnectionLost(error: ConnectionClosed)
        },
        TlsExchangeFailed(=reactor, error) => {
          abandonReactor(reactor: reactor)
          produce BatchConnectionLost(error: Tls(error: error))
        },
      }
    },
  }
}

function collectTlsBatchAfterWrite(
  stream: =TlsStream,
  timeoutMilliseconds: Int,
  pool: Option<Identity>,
  buffer: Bytes,
  readOffset: Int,
  state: BatchState,
): =BatchQueryStep {
  return match wire.decodeAt(buffer: buffer, offset: readOffset) {
    DecodeFailedAt(error) => {
      abandonSession(stream: stream)
      produce BatchConnectionLost(error: Protocol(message: error.message))
    },
    DecodedAt(message, nextReadOffset) => match stepBatchMessage(
      state: state,
      message: message,
      sendState: SendComplete,
    ) {
      BatchContinue(nextState) => collectTlsBatchAfterWrite(
        stream: stream,
        timeoutMilliseconds: timeoutMilliseconds,
        pool: pool,
        buffer: buffer,
        readOffset: nextReadOffset,
        state: nextState,
      ),
      BatchProtocolError(error) => {
        abandonSession(stream: stream)
        produce BatchConnectionLost(error: error)
      },
      BatchFinishedSucceeded(results, status, pending) => BatchSucceeded(
        client: Client(
          link: Encrypted(stream: stream, timeoutMilliseconds: timeoutMilliseconds),
          buffer: compactBuffer(buffer: buffer, offset: nextReadOffset),
          transactionStatus: status,
          pendingNotifications: pending,
          pool: pool,
        ),
        results: results,
      ),
      BatchFinishedRejected(index, fields, status, pending) => BatchRejected(
        client: Client(
          link: Encrypted(stream: stream, timeoutMilliseconds: timeoutMilliseconds),
          buffer: compactBuffer(buffer: buffer, offset: nextReadOffset),
          transactionStatus: status,
          pendingNotifications: pending,
          pool: pool,
        ),
        index: index,
        fields: fields,
      ),
    },
    NeedMoreAt => {
      let remaining = compactBuffer(buffer: buffer, offset: readOffset)
      produce match tls.read(
        stream: stream,
        maximumBytes: 65536,
        timeoutMilliseconds: timeoutMilliseconds,
      ) {
        TlsReadFailed(=reactor, error) => {
          abandonReactor(reactor: reactor)
          produce BatchConnectionLost(error: Tls(error: error))
        },
        TlsEnd(=ended) => {
          abandonSession(stream: ended)
          produce BatchConnectionLost(error: ConnectionClosed)
        },
        TlsData(=nextStream, chunk) => match appendReceivedChunk(
          remaining: remaining,
          chunk: chunk,
        ) {
          Err(error) => {
            abandonSession(stream: nextStream)
            produce BatchConnectionLost(error: error)
          },
          Ok(nextBuffer) => collectTlsBatchAfterWrite(
            stream: nextStream,
            timeoutMilliseconds: timeoutMilliseconds,
            pool: pool,
            buffer: nextBuffer,
            readOffset: 0,
            state: state,
          ),
        },
      }
    },
  }
}

function finalizeBatchResults(
  entries: List<BatchEntry>,
  status: TransactionStatus,
  acc: List<QueryResult>,
): List<QueryResult> {
  return match entries {
    [] => acc,
    [BatchEntry(fields, rows, commandTag), ...rest] => finalizeBatchResults(
      entries: rest,
      status: status,
      acc: list.prepend(
        item: QueryResult(
          fields: fields,
          rows: rows,
          commandTag: commandTag,
          transactionStatus: status,
        ),
        onto: acc,
      ),
    ),
  }
}

function plainSendFrom(
  reactor: =Reactor,
  handle: SocketHandle,
  timeout: WaitTimeout,
  contents: Bytes,
  offset: Int,
): =SendStep {
  if (offset >= bytes.length(of: contents)) {
    return Sent(link: Plain(reactor: reactor, handle: handle, timeout: timeout))
  }
  let connection = tcp.connection(handle: handle)
  return match net.writeFrom(
    reactor: reactor,
    connection: connection,
    contents: contents,
    from: offset,
  ) {
    WriteProgress(=next, count) => match offset + count {
      Ok(nextOffset) => plainSendFrom(
        reactor: next,
        handle: handle,
        timeout: timeout,
        contents: contents,
        offset: nextOffset,
      ),
      Err(_) => {
        abandonReactor(reactor: next)
        produce SendFailed(error: Transport(
          error: timeoutError(operation: "socket.write"),
        ))
      },
    },
    WriteFailed(=next, error) => {
      abandonReactor(reactor: next)
      produce SendFailed(error: Transport(error: error))
    },
    WriteWouldBlock(=next) => match net.watch(
      reactor: next,
      connection: connection,
      interest: Writable,
    ) {
      WatchFailed(=afterWatch, error) => {
        abandonReactor(reactor: afterWatch)
        produce SendFailed(error: Transport(error: error))
      },
      Watching(=afterWatch) => match net.wait(
        reactor: afterWatch,
        timeout: timeout,
      ) {
        Ready(=afterWait, _) => match net.watch(
          reactor: afterWait,
          connection: connection,
          interest: Readable,
        ) {
          WatchFailed(=afterReset, error) => {
            abandonReactor(reactor: afterReset)
            produce SendFailed(error: Transport(error: error))
          },
          Watching(=afterReset) => plainSendFrom(
            reactor: afterReset,
            handle: handle,
            timeout: timeout,
            contents: contents,
            offset: offset,
          ),
        },
        WaitTimedOut(=afterWait) => {
          abandonReactor(reactor: afterWait)
          produce SendFailed(error: Transport(
            error: timeoutError(operation: "socket.write"),
          ))
        },
        ReactorWaitFailed(=afterWait, error) => {
          abandonReactor(reactor: afterWait)
          produce SendFailed(error: Transport(error: error))
        },
      },
    },
  }
}

function plainReadChunk(
  reactor: =Reactor,
  handle: SocketHandle,
  timeout: WaitTimeout,
): =ChunkStep {
  return match net.read(
    reactor: reactor,
    connection: tcp.connection(handle: handle),
    maximumBytes: 65536,
  ) {
    ReadData(=next, chunk) => Chunk(
      link: Plain(reactor: next, handle: handle, timeout: timeout),
      bytes: chunk,
    ),
    ReadEnd(=next) => ChunkEnd(
      link: Plain(reactor: next, handle: handle, timeout: timeout),
    ),
    ReadFailed(=next, error) => {
      abandonReactor(reactor: next)
      produce ChunkFailed(error: Transport(error: error))
    },
    ReadWouldBlock(=next) => match net.wait(reactor: next, timeout: timeout) {
      Ready(=afterWait, _) => plainReadChunk(
        reactor: afterWait,
        handle: handle,
        timeout: timeout,
      ),
      WaitTimedOut(=afterWait) => {
        abandonReactor(reactor: afterWait)
        produce ChunkFailed(error: Transport(
          error: timeoutError(operation: "socket.read"),
        ))
      },
      ReactorWaitFailed(=afterWait, error) => {
        abandonReactor(reactor: afterWait)
        produce ChunkFailed(error: Transport(error: error))
      },
    },
  }
}

function send(link: =Link, contents: Bytes): =SendStep {
  return match link {
    Plain(=reactor, handle, timeout) => plainSendFrom(
      reactor: reactor,
      handle: handle,
      timeout: timeout,
      contents: contents,
      offset: 0,
    ),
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
        abandonReactor(reactor: reactor)
        produce SendFailed(error: Tls(error: error))
      },
    },
  }
}

function readChunk(link: =Link): =ChunkStep {
  return match link {
    Plain(=reactor, handle, timeout) => plainReadChunk(
      reactor: reactor,
      handle: handle,
      timeout: timeout,
    ),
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
        abandonReactor(reactor: reactor)
        produce ChunkFailed(error: Tls(error: error))
      },
    },
  }
}

// Each `abandon` releases a resource whose exchange already failed. The failure
// the caller returns is the cause; a close error on the dead connection only
// restates it.

function abandonReactor(reactor: =Reactor): void {
  return match net.close(reactor: reactor) {
    Ok(_) => void,
    Err(_) => void,
  }
}

function abandonSocket(socket: =Socket): void {
  return match tcp.close(socket: socket) {
    Ok(_) => void,
    Err(_) => void,
  }
}

function abandonSession(stream: =TlsStream): void {
  return match tls.close(stream: stream) {
    Ok(_) => void,
    Err(_) => void,
  }
}

function abandonExchange(exchange: =TlsExchange): void {
  return match tls.abortExchange(exchange: exchange) {
    Ok(_) => void,
    Err(_) => void,
  }
}

function abandonLink(link: =Link): void {
  return match closeLink(link: link) {
    Ok(_) => void,
    Err(_) => void,
  }
}

function abandonClient(client: =Client): void {
  return match close(client: client) {
    Ok(_) => void,
    Err(_) => void,
  }
}

function closeLink(link: =Link): Result<ClientClosed, PostgresError> {
  return match link {
    Plain(=reactor, _, _) => match net.close(reactor: reactor) {
      Ok(_) => Ok(ClientClosed),
      Err(error) => Err(Transport(error: error)),
    },
    Encrypted(=stream, _) => match tls.close(stream: stream) {
      Ok(_) => Ok(ClientClosed),
      Err(error) => Err(Tls(error: error)),
    },
  }
}

function compactBuffer(buffer: Bytes, offset: Int): Bytes {
  let length = bytes.length(of: buffer)
  if (offset <= 0) {
    return buffer
  }
  if (offset >= length) {
    return bytes.empty
  }
  return bytes.slice(of: buffer, from: offset, to: length)
}

function receiveAt(link: =Link, buffer: Bytes, offset: Int): =MessageAtStep {
  return match wire.decodeAt(buffer: buffer, offset: offset) {
    DecodedAt(message, nextOffset) => MessageAtReceived(
      link: link,
      message: message,
      buffer: buffer,
      nextOffset: nextOffset,
    ),
    DecodeFailedAt(error) => {
      abandonLink(link: link)
      produce MessageAtFailed(error: Protocol(message: error.message))
    },
    NeedMoreAt => {
      let remaining = compactBuffer(buffer: buffer, offset: offset)
      produce match readChunk(link: link) {
        ChunkFailed(error) => MessageAtFailed(error: error),
        ChunkEnd(=ended) => {
          abandonLink(link: ended)
          produce MessageAtFailed(error: ConnectionClosed)
        },
        Chunk(=next, chunk) => match bytes.length(of: remaining) + bytes.length(of: chunk) {
          Err(_) => {
            abandonLink(link: next)
            produce MessageAtFailed(error: Protocol(message: "PostgreSQL receive buffer overflow"))
          },
          Ok(length) => if (length > maximumBufferedBytes) {
            abandonLink(link: next)
            produce MessageAtFailed(error: Protocol(
              message: "PostgreSQL receive buffer exceeds 64 MiB",
            ))
          } else {
            let nextBuffer = if (bytes.length(of: remaining) == 0) {
              produce chunk
            } else {
              produce bytes.concat(left: remaining, right: chunk)
            }
            produce receiveAt(
              link: next,
              buffer: nextBuffer,
              offset: 0,
            )
          },
        },
      }
    },
  }
}

function receive(link: =Link, buffer: Bytes): =MessageStep {
  return match receiveAt(link: link, buffer: buffer, offset: 0) {
    MessageAtFailed(error) => MessageFailed(error: error),
    MessageAtReceived(=next, message, nextBuffer, nextOffset) => MessageReceived(
      link: next,
      message: message,
      rest: compactBuffer(buffer: nextBuffer, offset: nextOffset),
    ),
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
