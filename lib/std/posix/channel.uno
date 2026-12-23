// posix:channel — bounded queues that move immutable values between threads.
//
// A channel has any number of linear senders and exactly one linear receiver.
// Closures cannot capture linear values, so an endpoint crosses into another
// thread as a ticket: detach it here, capture the ticket, claim it there.
// Capacity is fixed, which makes a fast producer wait instead of growing memory.

import "posix:io/fd" as streams
import { type =ReadStream, type WaitTimeout } from "posix:io/fd"
import { type RawDescriptor } from "posix:ffi/descriptor"
import "posix:system" as system
import { type SystemError } from "posix:system"

type EndpointRepresentation = EndpointRepresentation
type Endpoint = { EndpointRepresentation } of EndpointRepresentation

extern "rt:posix/concurrency" {
  function channelCreate(capacity: Int): Result<Endpoint, Int>
  function channelAddSender(endpoint: Endpoint): Endpoint
  function channelClaim(ticket: Endpoint): Result<Endpoint, Int>
  function channelSend<T>(sender: Endpoint, value: T, timeoutMilliseconds: Int): Int
  function channelReceive<T>(receiver: Endpoint, timeoutMilliseconds: Int): Result<T, Int>
  function channelWakeup(receiver: Endpoint): Result<RawDescriptor, Int>
  function channelClose(endpoint: Endpoint): void
}

// How far a host transfer got: `UnoConcTransfer` in the native runtime.
let transferred: Int = 1
let closed: Int = 2

export type =Sender<T> = Sender(private endpoint: Endpoint)
export type =Receiver<T> = Receiver(private endpoint: Endpoint)

/// The right to become one sender or the receiver, held as an ordinary value.
/// The first claim takes it and later claims fail. A ticket that is dropped
/// without being claimed closes its side of the channel.
export type SendTicket<T> = SendTicket(private endpoint: Endpoint)
export type ReceiveTicket<T> = ReceiveTicket(private endpoint: Endpoint)

export type =ChannelPair<T> = ChannelPair(sender: =Sender<T>, receiver: =Receiver<T>)
export type =SenderPair<T> = SenderPair(sender: =Sender<T>, clone: =Sender<T>)

/// `trySend` reports a full channel as `SendFull`; `send` waits for space and
/// reports `SendTimedOut`. Only `Sent` transfers the value.
export type =SendStep<T> =
  | Sent(sender: =Sender<T>)
  | SendFull(sender: =Sender<T>)
  | SendTimedOut(sender: =Sender<T>)
  | SendClosed(sender: =Sender<T>)

/// `tryReceive` reports an empty channel as `ReceiveEmpty`; `receive` waits for
/// a value and reports `ReceiveTimedOut`. `ReceiveClosed` means that every
/// sender is closed and every value was received.
export type =ReceiveStep<T> =
  | Received(receiver: =Receiver<T>, value: T)
  | ReceiveEmpty(receiver: =Receiver<T>)
  | ReceiveTimedOut(receiver: =Receiver<T>)
  | ReceiveClosed(receiver: =Receiver<T>)

export type =WakeupStreamStep<T> =
  | WakeupStreamOpened(receiver: =Receiver<T>, stream: =ReadStream)
  | WakeupStreamFailed(receiver: =Receiver<T>, error: SystemError)

/// Create a channel that holds at most `capacity` values, which must be at
/// least one. The queue's storage counts toward `UNO_MAX_HEAP_BYTES`.
export function create<T>(capacity: Int): Result<=ChannelPair<T>, SystemError> {
  return match channelCreate(capacity: capacity) {
    Ok(endpoint) => Ok(ChannelPair(
      sender: Sender(endpoint: channelAddSender(endpoint: endpoint)),
      receiver: Receiver(endpoint: endpoint),
    )),
    Err(code) => Err(system.fromHostErrno(
      operation: "channel.create",
      subject: Some("capacity"),
      code: code,
      message: "Could not create a channel with capacity " + inspect(capacity),
    )),
  }
}

/// Add a sender. The channel stays open until every sender is closed.
export function cloneSender<T>(sender: =Sender<T>): =SenderPair<T> {
  let Sender(endpoint) = sender
  return SenderPair(
    sender: Sender(endpoint: endpoint),
    clone: Sender(endpoint: channelAddSender(endpoint: endpoint)),
  )
}

export function detachSender<T>(sender: =Sender<T>): SendTicket<T> {
  let Sender(endpoint) = sender
  return SendTicket(endpoint: endpoint)
}

export function claimSender<T>(ticket: SendTicket<T>): Result<=Sender<T>, SystemError> {
  let SendTicket(endpoint) = ticket
  return match channelClaim(ticket: endpoint) {
    Ok(claimed) => Ok(Sender(endpoint: claimed)),
    Err(code) => Err(claimFailure(operation: "channel.claimSender", code: code)),
  }
}

export function detachReceiver<T>(receiver: =Receiver<T>): ReceiveTicket<T> {
  let Receiver(endpoint) = receiver
  return ReceiveTicket(endpoint: endpoint)
}

export function claimReceiver<T>(ticket: ReceiveTicket<T>): Result<=Receiver<T>, SystemError> {
  let ReceiveTicket(endpoint) = ticket
  return match channelClaim(ticket: endpoint) {
    Ok(claimed) => Ok(Receiver(endpoint: claimed)),
    Err(code) => Err(claimFailure(operation: "channel.claimReceiver", code: code)),
  }
}

/// Send without waiting.
export function trySend<T>(sender: =Sender<T>, value: T): =SendStep<T> {
  let Sender(endpoint) = sender
  let outcome = channelSend(sender: endpoint, value: value, timeoutMilliseconds: 0)
  let =next: =Sender<T> = Sender(endpoint: endpoint)
  return if (outcome == transferred) {
    produce Sent(sender: next)
  } else if (outcome == closed) {
    produce SendClosed(sender: next)
  } else {
    produce SendFull(sender: next)
  }
}

/// Send, waiting up to `timeout` for space.
export function send<T>(sender: =Sender<T>, value: T, timeout: WaitTimeout): =SendStep<T> {
  let Sender(endpoint) = sender
  let outcome = channelSend(
    sender: endpoint,
    value: value,
    timeoutMilliseconds: streams.timeoutMilliseconds(timeout: timeout),
  )
  let =next: =Sender<T> = Sender(endpoint: endpoint)
  return if (outcome == transferred) {
    produce Sent(sender: next)
  } else if (outcome == closed) {
    produce SendClosed(sender: next)
  } else {
    produce SendTimedOut(sender: next)
  }
}

/// Receive without waiting. Values from one sender arrive in the order sent.
export function tryReceive<T>(receiver: =Receiver<T>): =ReceiveStep<T> {
  let Receiver(endpoint) = receiver
  return match channelReceive(receiver: endpoint, timeoutMilliseconds: 0) {
    Ok(value) => Received(receiver: Receiver(endpoint: endpoint), value: value),
    Err(outcome) => if (outcome == closed) {
      produce ReceiveClosed(receiver: Receiver(endpoint: endpoint))
    } else {
      produce ReceiveEmpty(receiver: Receiver(endpoint: endpoint))
    },
  }
}

/// Receive, waiting up to `timeout` for a value.
export function receive<T>(receiver: =Receiver<T>, timeout: WaitTimeout): =ReceiveStep<T> {
  let Receiver(endpoint) = receiver
  return match channelReceive(
    receiver: endpoint,
    timeoutMilliseconds: streams.timeoutMilliseconds(timeout: timeout),
  ) {
    Ok(value) => Received(receiver: Receiver(endpoint: endpoint), value: value),
    Err(outcome) => if (outcome == closed) {
      produce ReceiveClosed(receiver: Receiver(endpoint: endpoint))
    } else {
      produce ReceiveTimedOut(receiver: Receiver(endpoint: endpoint))
    },
  }
}

/// Open a stream that is readable while values are queued and reaches its end
/// once every sender is closed, for a reactor to adopt. When it is ready, call
/// `tryReceive` until it reports `ReceiveEmpty` or `ReceiveClosed`. Never read
/// the stream itself: `tryReceive` clears it, and reading would lose wakeups.
export function wakeupStream<T>(receiver: =Receiver<T>): =WakeupStreamStep<T> {
  let Receiver(endpoint) = receiver
  return match channelWakeup(receiver: endpoint) {
    Ok(descriptor) => WakeupStreamOpened(
      receiver: Receiver(endpoint: endpoint),
      stream: streams.fromReadDescriptor(descriptor: descriptor),
    ),
    Err(code) => WakeupStreamFailed(
      receiver: Receiver(endpoint: endpoint),
      error: system.fromHostErrno(
        operation: "channel.wakeupStream",
        subject: None,
        code: code,
        message: "Could not open a channel wakeup stream",
      ),
    ),
  }
}

/// Close one sender. Values it sent can still be received.
export function closeSender<T>(sender: =Sender<T>): void {
  let Sender(endpoint) = sender
  channelClose(endpoint: endpoint)
  return void
}

/// Close the receiving side. Queued values are dropped and waiting senders get
/// `SendClosed`.
export function closeReceiver<T>(receiver: =Receiver<T>): void {
  let Receiver(endpoint) = receiver
  channelClose(endpoint: endpoint)
  return void
}

function claimFailure(operation: String, code: Int): SystemError {
  return system.fromHostErrno(
    operation: operation,
    subject: Some("ticket"),
    code: code,
    message: "Could not claim the ticket; each ticket can be claimed only once",
  )
}
