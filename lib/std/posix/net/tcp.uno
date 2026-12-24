// posix:net/tcp — sequential nonblocking TCP connection built on posix:net.
// This is a Uno abstraction, not an additional runtime primitive.

import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "posix:net"
import {
  type =Reactor,
  type Connection,
  type PendingConnection,
  type WaitTimeout,
  Writable,
  Readable,
} from "posix:net"
import { type SystemError, SystemError, TimedOut } from "posix:system"
import "posix:internal/cleanup" as failures

export type =Socket = Socket(
  private reactor: =Reactor,
  private connection: Connection,
  private timeout: WaitTimeout,
)

export type SocketHandle = SocketHandle(
  private connection: Connection,
  private timeout: WaitTimeout,
)

export type =SocketDetachStep = SocketDetached(
  reactor: =Reactor,
  handle: SocketHandle,
)

export type =ConnectOnStep =
  | SocketConnected(socket: =Socket)
  | SocketConnectFailed(reactor: =Reactor, error: SystemError)

export type =ReadStep =
  | SocketData(socket: =Socket, bytes: Bytes)
  | SocketEnd(socket: =Socket)
  | SocketReadFailed(error: SystemError)

export type =WriteStep =
  | SocketWritten(socket: =Socket)
  | SocketWriteFailed(error: SystemError)

export type SocketClosed = | SocketClosed

type =AwaitConnectStep =
  | AwaitConnected(reactor: =Reactor, connection: Connection)
  | AwaitConnectFailed(error: SystemError)

type =AwaitConnectOnStep =
  | AwaitConnectedOn(reactor: =Reactor, connection: Connection)
  | AwaitConnectFailedOn(reactor: =Reactor, error: SystemError)

export function detach(socket: =Socket): =SocketDetachStep {
  let Socket(reactor: =reactor, connection: connection, timeout: timeout) = socket
  return SocketDetached(
    reactor: reactor,
    handle: SocketHandle(connection: connection, timeout: timeout),
  )
}

/// Registration identity used by protocol state machines sharing a reactor.
/// The descriptor remains inaccessible and owned by the linear reactor.
export function connection(handle: SocketHandle): Connection {
  return handle.connection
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

/// Release the reactor of a failed operation, reporting a close failure too.
function closeAfterFailure(reactor: =Reactor, error: SystemError): SystemError {
  return match net.close(reactor: reactor) {
    Ok(_) => error,
    Err(closing) => failures.withCleanupFailure(error: error, cleanup: closing.message),
  }
}

function awaitConnect(
  reactor: =Reactor,
  pending: PendingConnection,
  timeout: WaitTimeout,
): =AwaitConnectStep {
  // SO_ERROR may transiently report zero before a nonblocking connect has
  // become writable. Wait for readiness first, then inspect SO_ERROR.
  return match net.wait(reactor: reactor, timeout: timeout) {
    Ready(=afterWait, _) => match net.finishConnect(
      reactor: afterWait,
      connection: pending,
    ) {
      Connected(=next, connection) => AwaitConnected(
        reactor: next,
        connection: connection,
      ),
      FinishConnectFailed(=next, error) => AwaitConnectFailed(
        error: closeAfterFailure(reactor: next, error: error),
      ),
      ConnectStillPending(=next, waiting) => awaitConnect(
        reactor: next,
        pending: waiting,
        timeout: timeout,
      ),
    },
    WaitTimedOut(=afterWait) => AwaitConnectFailed(
      error: closeAfterFailure(reactor: afterWait, error: timeoutError(operation: "socket.connect")),
    ),
    ReactorWaitFailed(=afterWait, error) => AwaitConnectFailed(
      error: closeAfterFailure(reactor: afterWait, error: error),
    ),
  }
}

function awaitConnectOn(
  reactor: =Reactor,
  pending: PendingConnection,
  timeout: WaitTimeout,
): =AwaitConnectOnStep {
  return match net.wait(reactor: reactor, timeout: timeout) {
    Ready(=afterWait, PendingConnectionReady(ready)) => if (ready == pending) {
      produce match net.finishConnect(reactor: afterWait, connection: pending) {
        Connected(=next, connection) => AwaitConnectedOn(
          reactor: next,
          connection: connection,
        ),
        FinishConnectFailed(=next, error) => AwaitConnectFailedOn(
          reactor: next,
          error: error,
        ),
        ConnectStillPending(=next, waiting) => awaitConnectOn(
          reactor: next,
          pending: waiting,
          timeout: timeout,
        ),
      }
    } else {
      produce awaitConnectOn(reactor: afterWait, pending: pending, timeout: timeout)
    },
    Ready(=afterWait, _) => awaitConnectOn(
      reactor: afterWait,
      pending: pending,
      timeout: timeout,
    ),
    WaitTimedOut(=afterWait) => match net.closePending(
      reactor: afterWait,
      connection: pending,
    ) {
      RegistrationClosed(=next) => AwaitConnectFailedOn(
        reactor: next,
        error: timeoutError(operation: "socket.connect"),
      ),
      RegistrationCloseFailed(=next, error) => AwaitConnectFailedOn(
        reactor: next,
        error: error,
      ),
    },
    ReactorWaitFailed(=afterWait, error) => match net.closePending(
      reactor: afterWait,
      connection: pending,
    ) {
      RegistrationClosed(=next) => AwaitConnectFailedOn(reactor: next, error: error),
      RegistrationCloseFailed(=next, closeError) => AwaitConnectFailedOn(
        reactor: next,
        error: closeError,
      ),
    },
  }
}

/// Synchronously establish a socket on an existing reactor. This is intended
/// for startup before the application begins dispatching readiness events;
/// runtime outbound connections should use `posix:net` as a state machine.
export function connectOn(
  reactor: =Reactor,
  host: String,
  port: Int,
  timeoutMilliseconds: Int,
): =ConnectOnStep {
  return match net.remoteAddress(host: host, port: port) {
    Err(error) => SocketConnectFailed(reactor: reactor, error: error),
    Ok(address) => match net.waitTimeout(milliseconds: timeoutMilliseconds) {
      Err(error) => SocketConnectFailed(reactor: reactor, error: error),
      Ok(timeout) => match net.connect(reactor: reactor, address: address) {
        ConnectFailed(=next, error) => SocketConnectFailed(reactor: next, error: error),
        ConnectedImmediately(=next, connection) => SocketConnected(socket: Socket(
          reactor: next,
          connection: connection,
          timeout: timeout,
        )),
        Connecting(=next, pending) => match awaitConnectOn(
          reactor: next,
          pending: pending,
          timeout: timeout,
        ) {
          AwaitConnectFailedOn(=afterConnect, error) => SocketConnectFailed(
            reactor: afterConnect,
            error: error,
          ),
          AwaitConnectedOn(=afterConnect, connection) => SocketConnected(socket: Socket(
            reactor: afterConnect,
            connection: connection,
            timeout: timeout,
          )),
        },
      },
    },
  }
}

export function connect(
  host: String,
  port: Int,
  timeoutMilliseconds: Int,
): Result<=Socket, SystemError> {
  return match net.capacity(maximumRegistrations: 1) {
    Err(error) => Err(error),
    Ok(capacity) => match net.remoteAddress(host: host, port: port) {
      Err(error) => Err(error),
      Ok(address) => match net.waitTimeout(milliseconds: timeoutMilliseconds) {
        Err(error) => Err(error),
        Ok(timeout) => match net.create(capacity: capacity) {
          Err(error) => Err(error),
          Ok(=reactor) => match net.connect(reactor: reactor, address: address) {
            ConnectFailed(=next, error) => Err(closeAfterFailure(reactor: next, error: error)),
            ConnectedImmediately(=next, connection) => Ok(Socket(
              reactor: next,
              connection: connection,
              timeout: timeout,
            )),
            Connecting(=next, pending) => match awaitConnect(
              reactor: next,
              pending: pending,
              timeout: timeout,
            ) {
              AwaitConnectFailed(error) => Err(error),
              AwaitConnected(=afterConnect, connection) => Ok(Socket(
                reactor: afterConnect,
                connection: connection,
                timeout: timeout,
              )),
            },
          },
        },
      },
    },
  }
}

export function read(socket: =Socket, maximumBytes: Int): =ReadStep {
  let Socket(reactor: =reactor, connection: connection, timeout: timeout) = socket
  return readFrom(
    reactor: reactor,
    connection: connection,
    timeout: timeout,
    maximumBytes: maximumBytes,
  )
}

function readFrom(
  reactor: =Reactor,
  connection: Connection,
  timeout: WaitTimeout,
  maximumBytes: Int,
): =ReadStep {
  return match net.read(
    reactor: reactor,
    connection: connection,
    maximumBytes: maximumBytes,
  ) {
    ReadData(=next, value) => SocketData(
      socket: Socket(reactor: next, connection: connection, timeout: timeout),
      bytes: value,
    ),
    ReadEnd(=next) => SocketEnd(socket: Socket(
      reactor: next,
      connection: connection,
      timeout: timeout,
    )),
    ReadFailed(=next, error) => SocketReadFailed(
      error: closeAfterFailure(reactor: next, error: error),
    ),
    ReadWouldBlock(=next) => match net.wait(reactor: next, timeout: timeout) {
      Ready(=afterWait, _) => readFrom(
        reactor: afterWait,
        connection: connection,
        timeout: timeout,
        maximumBytes: maximumBytes,
      ),
      WaitTimedOut(=afterWait) => SocketReadFailed(
        error: closeAfterFailure(reactor: afterWait, error: timeoutError(operation: "socket.read")),
      ),
      ReactorWaitFailed(=afterWait, error) => SocketReadFailed(
        error: closeAfterFailure(reactor: afterWait, error: error),
      ),
    },
  }
}

export function write(socket: =Socket, contents: Bytes): =WriteStep {
  let Socket(reactor: =reactor, connection: connection, timeout: timeout) = socket
  return writeFrom(
    reactor: reactor,
    connection: connection,
    timeout: timeout,
    contents: contents,
    offset: 0,
  )
}

function writeFrom(
  reactor: =Reactor,
  connection: Connection,
  timeout: WaitTimeout,
  contents: Bytes,
  offset: Int,
): =WriteStep {
  if (offset == bytes.length(of: contents)) {
    return SocketWritten(socket: Socket(
      reactor: reactor,
      connection: connection,
      timeout: timeout,
    ))
  }
  return match net.write(
    reactor: reactor,
    connection: connection,
    contents: bytes.slice(
      of: contents,
      from: offset,
      to: bytes.length(of: contents),
    ),
  ) {
    WriteProgress(=next, count) => match offset + count {
      Ok(nextOffset) => writeFrom(
        reactor: next,
        connection: connection,
        timeout: timeout,
        contents: contents,
        offset: nextOffset,
      ),
      Err(_) => SocketWriteFailed(
        error: closeAfterFailure(reactor: next, error: timeoutError(operation: "socket.write")),
      ),
    },
    WriteFailed(=next, error) => SocketWriteFailed(
      error: closeAfterFailure(reactor: next, error: error),
    ),
    WriteWouldBlock(=next) => match net.watch(
      reactor: next,
      connection: connection,
      interest: Writable,
    ) {
      WatchFailed(=afterWatch, error) => SocketWriteFailed(
        error: closeAfterFailure(reactor: afterWatch, error: error),
      ),
      Watching(=afterWatch) => match net.wait(
        reactor: afterWatch,
        timeout: timeout,
      ) {
        Ready(=afterWait, _) => match net.watch(
          reactor: afterWait,
          connection: connection,
          interest: Readable,
        ) {
          WatchFailed(=afterReset, error) => SocketWriteFailed(
            error: closeAfterFailure(reactor: afterReset, error: error),
          ),
          Watching(=afterReset) => writeFrom(
            reactor: afterReset,
            connection: connection,
            timeout: timeout,
            contents: contents,
            offset: offset,
          ),
        },
        WaitTimedOut(=afterWait) => SocketWriteFailed(
          error: closeAfterFailure(reactor: afterWait, error: timeoutError(operation: "socket.write")),
        ),
        ReactorWaitFailed(=afterWait, error) => SocketWriteFailed(
          error: closeAfterFailure(reactor: afterWait, error: error),
        ),
      },
    },
  }
}

export function close(socket: =Socket): Result<SocketClosed, SystemError> {
  let Socket(reactor: =reactor, connection: _, timeout: _) = socket
  return match net.close(reactor: reactor) {
    Ok(_) => Ok(SocketClosed),
    Err(error) => Err(error),
  }
}
