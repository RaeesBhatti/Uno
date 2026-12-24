// posix:net — bounded nonblocking TCP reactor.
//
// The public API owns protocol-level validation and SystemError construction.
// The private Uno reactor kernel owns descriptors, poll storage, generations,
// and raw POSIX calls. No handwritten C network adapter participates.

import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "uno:ffi/storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:ffi/storage"
import "uno:string" as string
import {
  type HostSize,
} from "posix:ffi/memory"
import {
  type SystemError,
  SystemError,
  InvalidInput,
  ResourceLimit,
} from "posix:system"
import "posix:system" as system
import {
  type =ReadStream,
  type =WriteStream,
  StreamRegisteredRead,
  StreamRegisterReadFailed,
  StreamRegisteredWrite,
  StreamRegisterWriteFailed,
} from "posix:io/fd"
import "posix:io/fd" as streams
import {
  type =Kernel,
  type KernelListener,
  type KernelConnection,
  type KernelPendingConnection,
  type KernelReadChannel,
  type KernelWriteChannel,
  type KernelEvent,
  type =KernelReadStep,
  type =KernelListenStep,
  type =KernelWatchStep,
  type =KernelCloseStep,
  KernelFailure,
  KernelListening,
  KernelListenFailed,
  KernelConnected,
  KernelConnecting,
  KernelConnectFailed,
  KernelConnectionFinished,
  KernelConnectionPending,
  KernelFinishConnectFailed,
  KernelReady,
  KernelTimedOut,
  KernelWaitFailed,
  KernelAccepted,
  KernelAcceptFailed,
  KernelPort,
  KernelPortFailed,
  KernelRead,
  KernelWrite,
  KernelWatching,
  KernelWatchFailed,
  KernelRegistrationClosed,
  KernelRegistrationCloseFailed,
  KernelListenerEvent,
  KernelPendingEvent,
  KernelConnectionEvent,
  type FlagPresence,
  FlagPresent,
  FlagAbsent,
  type KernelChannelWatch,
  KernelWatchActive,
  KernelWatchPaused,
  KernelReadEvent,
  KernelWriteEvent,
} from "posix:internal/reactor_kernel"
import "posix:internal/reactor_kernel" as kernel

extern "<stdlib.h>" for posix {
  function "malloc" as hostAllocate(capacity: HostSize): =Storage
  function "free" as hostRelease(storage: =Storage): void
}

extern "<string.h>" for posix {
  type "int" as FillByte(value: Int)
  function "memset" as hostFill(
    destination: *Storage,
    value: FillByte,
    length: HostSize,
  ): void
}

extern "<errno.h>" for posix {
  variable "errno" as hostErrno: Int
  constant "EAGAIN" as errnoAgain: Int
  constant "EWOULDBLOCK" as errnoWouldBlock: Int
}

type =ReadBuffer = ReadBuffer(
  storage: =Storage,
  reservation: =Reservation,
  capacity: Int,
)
type =ReadBufferAllocation =
  | BufferAllocated(buffer: =ReadBuffer)
  | BufferAllocationFailed(code: Int)

type =KernelReadResult =
  | HostReadData(kernel: =Kernel, bytes: Bytes)
  | HostReadEnd(kernel: =Kernel)
  | HostReadWouldBlock(kernel: =Kernel)
  | HostReadFailed(kernel: =Kernel, error: SystemError)

export type =Reactor = Reactor(private kernel: =Kernel)

export type Listener = Listener(private kernel: KernelListener)
export type Connection = Connection(private kernel: KernelConnection)
export type PendingConnection = PendingConnection(private kernel: KernelPendingConnection)
export type ReadChannel = ReadChannel(private kernel: KernelReadChannel)
export type WriteChannel = WriteChannel(private kernel: KernelWriteChannel)

export type BindAddress = BindAddress(private host: String, private port: Int)
export type RemoteAddress = RemoteAddress(private host: String, private port: Int)
export type Backlog = Backlog(private value: Int)
export type Capacity = Capacity(private value: Int)
export type WaitTimeout = WaitTimeout(private milliseconds: Int)

export type Watch =
  | Paused
  | Readable
  | Writable
  | ReadableAndWritable

/// Whether an operation on a connection would make progress now.
export type Readiness =
  | IsReady
  | NotReady

/// Whether the host reported a hangup or error on the descriptor.
export type ClosedState =
  | HungUp
  | StillOpen

export type Event =
  | ListenerReady(listener: Listener)
  | PendingConnectionReady(connection: PendingConnection)
  | ConnectionReady(
      connection: Connection,
      readable: Readiness,
      writable: Readiness,
      closed: ClosedState,
    )
  | ReadChannelReady(channel: ReadChannel, closed: ClosedState)
  | WriteChannelReady(channel: WriteChannel, closed: ClosedState)

export type =AdoptReadStep =
  | ReadChannelAdopted(reactor: =Reactor, channel: ReadChannel)
  | ReadChannelAdoptFailed(
      reactor: =Reactor,
      stream: =ReadStream,
      error: SystemError,
    )

export type =AdoptWriteStep =
  | WriteChannelAdopted(reactor: =Reactor, channel: WriteChannel)
  | WriteChannelAdoptFailed(
      reactor: =Reactor,
      stream: =WriteStream,
      error: SystemError,
    )

export type =ChannelReadStep =
  | ChannelReadData(reactor: =Reactor, bytes: Bytes)
  | ChannelReadEnd(reactor: =Reactor)
  | ChannelReadWouldBlock(reactor: =Reactor)
  | ChannelReadFailed(reactor: =Reactor, error: SystemError)

export type =ChannelWriteStep =
  | ChannelWriteProgress(reactor: =Reactor, bytesWritten: Int)
  | ChannelWriteWouldBlock(reactor: =Reactor)
  | ChannelWriteFailed(reactor: =Reactor, error: SystemError)

export type =ListenStep =
  | Listening(reactor: =Reactor, listener: Listener)
  | ListenFailed(reactor: =Reactor, error: SystemError)

export type =ConnectStep =
  | ConnectedImmediately(reactor: =Reactor, connection: Connection)
  | Connecting(reactor: =Reactor, connection: PendingConnection)
  | ConnectFailed(reactor: =Reactor, error: SystemError)

export type =FinishConnectStep =
  | Connected(reactor: =Reactor, connection: Connection)
  | ConnectStillPending(reactor: =Reactor, connection: PendingConnection)
  | FinishConnectFailed(reactor: =Reactor, error: SystemError)

export type =WaitStep =
  | Ready(reactor: =Reactor, event: Event)
  | WaitTimedOut(reactor: =Reactor)
  | ReactorWaitFailed(reactor: =Reactor, error: SystemError)

export type =AcceptStep =
  | Accepted(reactor: =Reactor, connection: Connection)
  | AcceptWouldBlock(reactor: =Reactor)
  | AcceptFailed(reactor: =Reactor, error: SystemError)

export type =LocalPortStep =
  | LocalPort(reactor: =Reactor, port: Int)
  | LocalPortFailed(reactor: =Reactor, error: SystemError)

export type =ReadStep =
  | ReadData(reactor: =Reactor, bytes: Bytes)
  | ReadEnd(reactor: =Reactor)
  | ReadWouldBlock(reactor: =Reactor)
  | ReadFailed(reactor: =Reactor, error: SystemError)

export type =WriteStep =
  | WriteProgress(reactor: =Reactor, bytesWritten: Int)
  | WriteWouldBlock(reactor: =Reactor)
  | WriteFailed(reactor: =Reactor, error: SystemError)

export type =WatchStep =
  | Watching(reactor: =Reactor)
  | WatchFailed(reactor: =Reactor, error: SystemError)

export type =CloseStep =
  | RegistrationClosed(reactor: =Reactor)
  | RegistrationCloseFailed(reactor: =Reactor, error: SystemError)

export type ReactorClosed = | ReactorClosed

export function capacity(maximumRegistrations: Int): Result<Capacity, SystemError> {
  return if (maximumRegistrations < 1 || maximumRegistrations > 65536) {
    produce Err(invalid(
      operation: "net.capacity",
      message: "maximumRegistrations must be between 1 and 65536",
    ))
  } else {
    produce Ok(Capacity(value: maximumRegistrations))
  }
}

export function bindAddress(host: String, port: Int): Result<BindAddress, SystemError> {
  return if (string.contains(of: host, substring: "\u{0}")) {
    produce Err(invalid(operation: "net.bindAddress", message: "host must not contain NUL"))
  } else if (port < 0 || port > 65535) {
    produce Err(invalid(
      operation: "net.bindAddress",
      message: "port must be between 0 and 65535",
    ))
  } else {
    produce Ok(BindAddress(host: host, port: port))
  }
}

export function remoteAddress(host: String, port: Int): Result<RemoteAddress, SystemError> {
  return if (string.contains(of: host, substring: "\u{0}")) {
    produce Err(invalid(operation: "net.remoteAddress", message: "host must not contain NUL"))
  } else if (port < 1 || port > 65535) {
    produce Err(invalid(
      operation: "net.remoteAddress",
      message: "port must be between 1 and 65535",
    ))
  } else {
    produce Ok(RemoteAddress(host: host, port: port))
  }
}

export function backlog(maximumPending: Int): Result<Backlog, SystemError> {
  return if (maximumPending < 1 || maximumPending > 4096) {
    produce Err(invalid(
      operation: "net.backlog",
      message: "maximumPending must be between 1 and 4096",
    ))
  } else {
    produce Ok(Backlog(value: maximumPending))
  }
}

export function waitTimeout(milliseconds: Int): Result<WaitTimeout, SystemError> {
  return if (milliseconds < 0 || milliseconds > 86400000) {
    produce Err(invalid(
      operation: "net.waitTimeout",
      message: "milliseconds must be between 0 and 86400000",
    ))
  } else {
    produce Ok(WaitTimeout(milliseconds: milliseconds))
  }
}

/// `waitTimeout` for a computed duration: one outside 0…86400000 is clamped.
export function waitTimeoutClamped(milliseconds: Int): WaitTimeout {
  return WaitTimeout(milliseconds: milliseconds < 0 ? 0 : (milliseconds > 86400000 ? 86400000 : milliseconds))
}

export function create(capacity: Capacity): Result<=Reactor, SystemError> {
  let Capacity(value) = capacity
  return match kernel.create(capacity: value) {
    Ok(=created) => Ok(Reactor(kernel: created)),
    Err(KernelFailure(code)) => Err(hostFailure(operation: "net.create", code: code)),
  }
}

export function listen(
  reactor: =Reactor,
  address: BindAddress,
  backlog: Backlog,
): =ListenStep {
  let Reactor(=owned) = reactor
  let BindAddress(host, port) = address
  let Backlog(backlogValue) = backlog
  return listened(
    step: kernel.listen(reactor: owned, host: host, port: port, backlog: backlogValue),
    operation: "net.listen",
  )
}

/// `listen` with SO_REUSEPORT set before bind, so several processes (one per
/// core) can each listen on the same address. Linux balances new connections
/// across them; every cooperating listener must opt in. Kernels rejecting
/// `SO_REUSEPORT` at runtime return `ListenFailed`.
export function listenSharedPort(
  reactor: =Reactor,
  address: BindAddress,
  backlog: Backlog,
): =ListenStep {
  let Reactor(=owned) = reactor
  let BindAddress(host, port) = address
  let Backlog(backlogValue) = backlog
  return listened(
    step: kernel.listenSharedPort(reactor: owned, host: host, port: port, backlog: backlogValue),
    operation: "net.listenSharedPort",
  )
}

function listened(step: =KernelListenStep, operation: String): =ListenStep {
  return match step {
    KernelListening(=next, listener) => Listening(
      reactor: Reactor(kernel: next),
      listener: Listener(kernel: listener),
    ),
    KernelListenFailed(=next, code) => ListenFailed(
      reactor: Reactor(kernel: next),
      error: hostFailure(operation: operation, code: code),
    ),
  }
}

export function connect(reactor: =Reactor, address: RemoteAddress): =ConnectStep {
  let Reactor(=owned) = reactor
  let RemoteAddress(host, port) = address
  return match kernel.connect(reactor: owned, host: host, port: port) {
    KernelConnected(=next, connection) => ConnectedImmediately(
      reactor: Reactor(kernel: next),
      connection: Connection(kernel: connection),
    ),
    KernelConnecting(=next, connection) => Connecting(
      reactor: Reactor(kernel: next),
      connection: PendingConnection(kernel: connection),
    ),
    KernelConnectFailed(=next, code) => ConnectFailed(
      reactor: Reactor(kernel: next),
      error: hostFailure(operation: "net.connect", code: code),
    ),
  }
}

export function finishConnect(
  reactor: =Reactor,
  connection: PendingConnection,
): =FinishConnectStep {
  let Reactor(=owned) = reactor
  let PendingConnection(found) = connection
  return match kernel.finishConnect(reactor: owned, connection: found) {
    KernelConnectionFinished(=next, complete) => Connected(
      reactor: Reactor(kernel: next),
      connection: Connection(kernel: complete),
    ),
    KernelConnectionPending(=next, pending) => ConnectStillPending(
      reactor: Reactor(kernel: next),
      connection: PendingConnection(kernel: pending),
    ),
    KernelFinishConnectFailed(=next, code) => FinishConnectFailed(
      reactor: Reactor(kernel: next),
      error: hostFailure(operation: "net.finishConnect", code: code),
    ),
  }
}

function readiness(flag: FlagPresence): Readiness {
  return match flag {
    FlagPresent => IsReady,
    FlagAbsent => NotReady,
  }
}

function closedState(flag: FlagPresence): ClosedState {
  return match flag {
    FlagPresent => HungUp,
    FlagAbsent => StillOpen,
  }
}

function kernelWatch(watch: ChannelWatch): KernelChannelWatch {
  return match watch {
    WatchActive => KernelWatchActive,
    WatchPaused => KernelWatchPaused,
  }
}

export function wait(reactor: =Reactor, timeout: WaitTimeout): =WaitStep {
  let Reactor(=owned) = reactor
  let WaitTimeout(milliseconds) = timeout
  return match kernel.wait(reactor: owned, milliseconds: milliseconds) {
    KernelTimedOut(=next) => WaitTimedOut(reactor: Reactor(kernel: next)),
    KernelWaitFailed(=next, code) => ReactorWaitFailed(
      reactor: Reactor(kernel: next),
      error: hostFailure(operation: "net.wait", code: code),
    ),
    KernelReady(=next, event) => Ready(
      reactor: Reactor(kernel: next),
      event: publicEvent(event: event),
    ),
  }
}

function publicEvent(event: KernelEvent): Event {
  return match event {
    KernelListenerEvent(listener) => ListenerReady(listener: Listener(kernel: listener)),
    KernelPendingEvent(connection) => PendingConnectionReady(
      connection: PendingConnection(kernel: connection),
    ),
    KernelConnectionEvent(connection, readable, writable, closed) => ConnectionReady(
      connection: Connection(kernel: connection),
      readable: readiness(flag: readable),
      writable: readiness(flag: writable),
      closed: closedState(flag: closed),
    ),
    KernelReadEvent(channel, closed) => ReadChannelReady(
      channel: ReadChannel(kernel: channel),
      closed: closedState(flag: closed),
    ),
    KernelWriteEvent(channel, closed) => WriteChannelReady(
      channel: WriteChannel(kernel: channel),
      closed: closedState(flag: closed),
    ),
  }
}

export function accept(reactor: =Reactor, listener: Listener): =AcceptStep {
  let Reactor(=owned) = reactor
  let Listener(found) = listener
  return match kernel.accept(reactor: owned, listener: found) {
    KernelAccepted(=next, connection) => Accepted(
      reactor: Reactor(kernel: next),
      connection: Connection(kernel: connection),
    ),
    KernelAcceptFailed(=next, code) => if (
      code == errnoAgain || code == errnoWouldBlock
    ) {
      produce AcceptWouldBlock(reactor: Reactor(kernel: next))
    } else {
      produce AcceptFailed(
        reactor: Reactor(kernel: next),
        error: hostFailure(operation: "net.accept", code: code),
      )
    },
  }
}

export function localPort(reactor: =Reactor, listener: Listener): =LocalPortStep {
  let Reactor(=owned) = reactor
  let Listener(found) = listener
  return match kernel.localPort(reactor: owned, listener: found) {
    KernelPort(=next, port) => LocalPort(reactor: Reactor(kernel: next), port: port),
    KernelPortFailed(=next, code) => LocalPortFailed(
      reactor: Reactor(kernel: next),
      error: hostFailure(operation: "net.localPort", code: code),
    ),
  }
}

export function read(
  reactor: =Reactor,
  connection: Connection,
  maximumBytes: Int,
): =ReadStep {
  let Reactor(=owned) = reactor
  let Connection(found) = connection
  if (maximumBytes < 1 || maximumBytes > 67108864) {
    return ReadFailed(
      reactor: Reactor(kernel: owned),
      error: invalid(
        operation: "net.read",
        message: "maximumBytes must be between 1 and 67108864",
      ),
    )
  }
  return match allocateReadBuffer(capacity: maximumBytes) {
    BufferAllocationFailed(code) => ReadFailed(
      reactor: Reactor(kernel: owned),
      error: allocationFailure(operation: "net.read", code: code),
    ),
    BufferAllocated(=buffer) => wrapConnectionRead(read: readConnectionBuffer(
      owned: owned,
      connection: found,
      buffer: buffer,
      operation: "net.read",
    )),
  }
}

export function readChannel(
  reactor: =Reactor,
  channel: ReadChannel,
  maximumBytes: Int,
): =ChannelReadStep {
  let Reactor(=owned) = reactor
  let ReadChannel(found) = channel
  if (maximumBytes < 1 || maximumBytes > 67108864) {
    return ChannelReadFailed(
      reactor: Reactor(kernel: owned),
      error: invalid(
        operation: "net.readChannel",
        message: "maximumBytes must be between 1 and 67108864",
      ),
    )
  }
  return match allocateReadBuffer(capacity: maximumBytes) {
    BufferAllocationFailed(code) => ChannelReadFailed(
      reactor: Reactor(kernel: owned),
      error: allocationFailure(operation: "net.readChannel", code: code),
    ),
    BufferAllocated(=buffer) => wrapChannelRead(read: readChannelBuffer(
      owned: owned,
      channel: found,
      buffer: buffer,
      operation: "net.readChannel",
    )),
  }
}

function readConnectionBuffer(
  owned: =Kernel,
  connection: KernelConnection,
  buffer: =ReadBuffer,
  operation: String,
): =KernelReadResult {
  let ReadBuffer(=storage, =reservation, capacity) = buffer
  return finishRead(
    result: kernel.readConnection(
      reactor: owned,
      connection: connection,
      destination: storage,
      capacity: capacity,
    ),
    reservation: reservation,
    capacity: capacity,
    operation: operation,
  )
}

function readChannelBuffer(
  owned: =Kernel,
  channel: KernelReadChannel,
  buffer: =ReadBuffer,
  operation: String,
): =KernelReadResult {
  let ReadBuffer(=storage, =reservation, capacity) = buffer
  return finishRead(
    result: kernel.readChannel(
      reactor: owned,
      channel: channel,
      destination: storage,
      capacity: capacity,
    ),
    reservation: reservation,
    capacity: capacity,
    operation: operation,
  )
}

function finishRead(
  result: =KernelReadStep,
  reservation: =Reservation,
  capacity: Int,
  operation: String,
): =KernelReadResult {
  let KernelRead(=next, =storage, count, code) = result
  if (count > 0) {
    return HostReadData(
      kernel: next,
      bytes: freezeReadBuffer(
        buffer: ReadBuffer(
          storage: storage,
          reservation: reservation,
          capacity: capacity,
        ),
        initializedBytes: count,
      ),
    )
  }
  hostRelease(storage: storage)
  managedStorage.release(reservation: reservation)
  if (count == 0) {
    return HostReadEnd(kernel: next)
  }
  return if (code == errnoAgain || code == errnoWouldBlock) {
    produce HostReadWouldBlock(kernel: next)
  } else {
    produce HostReadFailed(
      kernel: next,
      error: hostFailure(operation: operation, code: code),
    )
  }
}

function wrapConnectionRead(read: =KernelReadResult): =ReadStep {
  return match read {
    HostReadData(=next, contents) => ReadData(
      reactor: Reactor(kernel: next),
      bytes: contents,
    ),
    HostReadEnd(=next) => ReadEnd(reactor: Reactor(kernel: next)),
    HostReadWouldBlock(=next) => ReadWouldBlock(reactor: Reactor(kernel: next)),
    HostReadFailed(=next, error) => ReadFailed(
      reactor: Reactor(kernel: next),
      error: error,
    ),
  }
}

function wrapChannelRead(read: =KernelReadResult): =ChannelReadStep {
  return match read {
    HostReadData(=next, contents) => ChannelReadData(
      reactor: Reactor(kernel: next),
      bytes: contents,
    ),
    HostReadEnd(=next) => ChannelReadEnd(reactor: Reactor(kernel: next)),
    HostReadWouldBlock(=next) => ChannelReadWouldBlock(reactor: Reactor(kernel: next)),
    HostReadFailed(=next, error) => ChannelReadFailed(
      reactor: Reactor(kernel: next),
      error: error,
    ),
  }
}

export function write(
  reactor: =Reactor,
  connection: Connection,
  contents: Bytes,
): =WriteStep {
  let Reactor(=owned) = reactor
  let Connection(found) = connection
  let KernelWrite(=next, count, code) = kernel.writeConnection(
    reactor: owned,
    connection: found,
    contents: contents,
    length: bytes.length(of: contents),
  )
  return if (count >= 0) {
    produce WriteProgress(reactor: Reactor(kernel: next), bytesWritten: count)
  } else if (code == errnoAgain || code == errnoWouldBlock) {
    produce WriteWouldBlock(reactor: Reactor(kernel: next))
  } else {
    produce WriteFailed(
      reactor: Reactor(kernel: next),
      error: hostFailure(operation: "net.write", code: code),
    )
  }
}

/// `write` for the suffix of `contents` starting at `from`, sent in place so a
/// partial write resumes without copying the rest. `from` equal to the length
/// writes nothing; a `from` outside `contents` is `WriteFailed`.
export function writeFrom(
  reactor: =Reactor,
  connection: Connection,
  contents: Bytes,
  from: Int,
): =WriteStep {
  let Reactor(=owned) = reactor
  let Connection(found) = connection
  let KernelWrite(=next, count, code) = kernel.writeConnectionFrom(
    reactor: owned,
    connection: found,
    contents: contents,
    from: from,
  )
  return if (count >= 0) {
    produce WriteProgress(reactor: Reactor(kernel: next), bytesWritten: count)
  } else if (code == errnoAgain || code == errnoWouldBlock) {
    produce WriteWouldBlock(reactor: Reactor(kernel: next))
  } else {
    produce WriteFailed(
      reactor: Reactor(kernel: next),
      error: hostFailure(operation: "net.writeFrom", code: code),
    )
  }
}

/// Send `head` followed by `body` in one writev(2) without concatenating or
/// copying either. `bytesWritten` counts across both; on partial progress the
/// caller resumes with the unwritten suffix (for example via `writeFrom`).
export function writePair(
  reactor: =Reactor,
  connection: Connection,
  head: Bytes,
  body: Bytes,
): =WriteStep {
  let Reactor(=owned) = reactor
  let Connection(found) = connection
  let KernelWrite(=next, count, code) = kernel.writeConnectionPair(
    reactor: owned,
    connection: found,
    head: head,
    body: body,
  )
  return if (count >= 0) {
    produce WriteProgress(reactor: Reactor(kernel: next), bytesWritten: count)
  } else if (code == errnoAgain || code == errnoWouldBlock) {
    produce WriteWouldBlock(reactor: Reactor(kernel: next))
  } else {
    produce WriteFailed(
      reactor: Reactor(kernel: next),
      error: hostFailure(operation: "net.writePair", code: code),
    )
  }
}

export function writeChannel(
  reactor: =Reactor,
  channel: WriteChannel,
  contents: Bytes,
): =ChannelWriteStep {
  let Reactor(=owned) = reactor
  let WriteChannel(found) = channel
  let KernelWrite(=next, count, code) = kernel.writeChannel(
    reactor: owned,
    channel: found,
    contents: contents,
    length: bytes.length(of: contents),
  )
  return if (count >= 0) {
    produce ChannelWriteProgress(
      reactor: Reactor(kernel: next),
      bytesWritten: count,
    )
  } else if (code == errnoAgain || code == errnoWouldBlock) {
    produce ChannelWriteWouldBlock(reactor: Reactor(kernel: next))
  } else {
    produce ChannelWriteFailed(
      reactor: Reactor(kernel: next),
      error: hostFailure(operation: "net.writeChannel", code: code),
    )
  }
}

export function watch(
  reactor: =Reactor,
  connection: Connection,
  interest: Watch,
): =WatchStep {
  let Reactor(=owned) = reactor
  let Connection(found) = connection
  let encoded = match interest {
    Paused => 0,
    Readable => 1,
    Writable => 2,
    ReadableAndWritable => 3,
  }
  return watchResult(
    operation: "net.watch",
    result: kernel.watchConnection(
      reactor: owned,
      connection: found,
      interest: encoded,
    ),
  )
}

/// Whether an adopted channel's readiness is reported.
export type ChannelWatch =
  | WatchActive
  | WatchPaused

export function watchReadChannel(
  reactor: =Reactor,
  channel: ReadChannel,
  watch: ChannelWatch,
): =WatchStep {
  let Reactor(=owned) = reactor
  let ReadChannel(found) = channel
  return watchResult(
    operation: "net.watchReadChannel",
    result: kernel.watchRead(reactor: owned, channel: found, active: kernelWatch(watch: watch)),
  )
}

export function watchWriteChannel(
  reactor: =Reactor,
  channel: WriteChannel,
  watch: ChannelWatch,
): =WatchStep {
  let Reactor(=owned) = reactor
  let WriteChannel(found) = channel
  return watchResult(
    operation: "net.watchWriteChannel",
    result: kernel.watchWrite(reactor: owned, channel: found, active: kernelWatch(watch: watch)),
  )
}

function watchResult(
  operation: String,
  result: =KernelWatchStep,
): =WatchStep {
  return match result {
    KernelWatching(=next) => Watching(reactor: Reactor(kernel: next)),
    KernelWatchFailed(=next, code) => WatchFailed(
      reactor: Reactor(kernel: next),
      error: hostFailure(operation: operation, code: code),
    ),
  }
}

export function closeListener(reactor: =Reactor, listener: Listener): =CloseStep {
  let Reactor(=owned) = reactor
  let Listener(found) = listener
  return closeResult(
    operation: "net.closeListener",
    result: kernel.closeListener(reactor: owned, listener: found),
  )
}

export function closePending(
  reactor: =Reactor,
  connection: PendingConnection,
): =CloseStep {
  let Reactor(=owned) = reactor
  let PendingConnection(found) = connection
  return closeResult(
    operation: "net.closePending",
    result: kernel.closePending(reactor: owned, connection: found),
  )
}

export function closeConnection(
  reactor: =Reactor,
  connection: Connection,
): =CloseStep {
  let Reactor(=owned) = reactor
  let Connection(found) = connection
  return closeResult(
    operation: "net.closeConnection",
    result: kernel.closeConnection(reactor: owned, connection: found),
  )
}

export function closeReadChannel(
  reactor: =Reactor,
  channel: ReadChannel,
): =CloseStep {
  let Reactor(=owned) = reactor
  let ReadChannel(found) = channel
  return closeResult(
    operation: "net.closeReadChannel",
    result: kernel.closeRead(reactor: owned, channel: found),
  )
}

export function closeWriteChannel(
  reactor: =Reactor,
  channel: WriteChannel,
): =CloseStep {
  let Reactor(=owned) = reactor
  let WriteChannel(found) = channel
  return closeResult(
    operation: "net.closeWriteChannel",
    result: kernel.closeWrite(reactor: owned, channel: found),
  )
}

function closeResult(
  operation: String,
  result: =KernelCloseStep,
): =CloseStep {
  return match result {
    KernelRegistrationClosed(=next) => RegistrationClosed(
      reactor: Reactor(kernel: next),
    ),
    KernelRegistrationCloseFailed(=next, code) => RegistrationCloseFailed(
      reactor: Reactor(kernel: next),
      error: hostFailure(operation: operation, code: code),
    ),
  }
}

export function adoptRead(
  reactor: =Reactor,
  stream: =ReadStream,
): =AdoptReadStep {
  let Reactor(=owned) = reactor
  return match streams.registerRead(reactor: owned, stream: stream) {
    StreamRegisteredRead(=next, channel) => ReadChannelAdopted(
      reactor: Reactor(kernel: next),
      channel: ReadChannel(kernel: channel),
    ),
    StreamRegisterReadFailed(=next, =remaining, code) => ReadChannelAdoptFailed(
      reactor: Reactor(kernel: next),
      stream: remaining,
      error: hostFailure(operation: "net.adoptRead", code: code),
    ),
  }
}

export function adoptWrite(
  reactor: =Reactor,
  stream: =WriteStream,
): =AdoptWriteStep {
  let Reactor(=owned) = reactor
  return match streams.registerWrite(reactor: owned, stream: stream) {
    StreamRegisteredWrite(=next, channel) => WriteChannelAdopted(
      reactor: Reactor(kernel: next),
      channel: WriteChannel(kernel: channel),
    ),
    StreamRegisterWriteFailed(=next, =remaining, code) => WriteChannelAdoptFailed(
      reactor: Reactor(kernel: next),
      stream: remaining,
      error: hostFailure(operation: "net.adoptWrite", code: code),
    ),
  }
}

export function close(reactor: =Reactor): Result<ReactorClosed, SystemError> {
  let Reactor(=owned) = reactor
  return match kernel.close(reactor: owned) {
    Ok(_) => Ok(ReactorClosed),
    Err(KernelFailure(code)) => Err(hostFailure(operation: "net.close", code: code)),
  }
}

function allocateReadBuffer(capacity: Int): =ReadBufferAllocation {
  let allocatedBytes = bufferAllocationSize(capacity: capacity)
  let =reservation = managedStorage.reserveClamped(bytes: allocatedBytes)
  let =storage = hostAllocate(capacity: HostSize(value: allocatedBytes))
  let code = hostErrno
  return match managedStorage.observe(storage: storage) {
    NullStorage(=missing) => {
      hostRelease(storage: missing)
      managedStorage.release(reservation: reservation)
      produce BufferAllocationFailed(code: code)
    },
    PresentStorage(=present) => BufferAllocated(buffer: ReadBuffer(
      storage: present,
      reservation: reservation,
      capacity: capacity,
    )),
  }
}

function bufferAllocationSize(capacity: Int): Int {
  return match capacity + 1 {
    Ok(value) => value,
    Err(_) => capacity,
  }
}

function freezeReadBuffer(buffer: =ReadBuffer, initializedBytes: Int): Bytes {
  let ReadBuffer(=storage, =reservation, capacity) = buffer
  // Adoption rejects a count outside the allocation.
  if (initializedBytes >= 0 && initializedBytes <= capacity) {
    hostFill(
      destination: *storage atBytes initializedBytes,
      value: FillByte(value: 0),
      length: HostSize(value: 1),
    )
  }
  return bytes.adoptStorage(
    storage: storage,
    initializedBytes: initializedBytes,
    reservation: reservation,
  )
}

function allocationFailure(operation: String, code: Int): SystemError {
  return SystemError(
    kind: ResourceLimit,
    operation: operation,
    subject: None,
    code: Some(code),
    message: "cannot allocate bounded network read buffer",
  )
}

function hostFailure(operation: String, code: Int): SystemError {
  return system.fromHostErrno(
    operation: operation,
    subject: None,
    code: code,
    message: operation + " failed with errno " + inspect(code),
  )
}

function invalid(operation: String, message: String): SystemError {
  return SystemError(
    kind: InvalidInput,
    operation: operation,
    subject: None,
    code: None,
    message: message,
  )
}
