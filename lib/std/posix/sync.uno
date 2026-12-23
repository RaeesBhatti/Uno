// posix:sync — cancellation and snapshot publication between threads.
//
// Each primitive has one linear owner that changes its state and any number of
// immutable handles that observe it. Handles are ordinary values: closures may
// capture them and any thread may use them. The shared state lives until its
// last handle is gone, so an observer never outlives what it observes.

import "posix:stream" as streams
import { type =ReadStream } from "posix:stream"
import { type RawDescriptor } from "posix:descriptor"
import "posix:system" as system
import { type SystemError } from "posix:system"

type CancelRepresentation = CancelRepresentation
type CancelState = { CancelRepresentation } of CancelRepresentation

type SnapshotRepresentation = SnapshotRepresentation
type SnapshotState = { SnapshotRepresentation } of SnapshotRepresentation

extern "rt:posix/concurrency" {
  function cancelCreate(unused: Int): Result<CancelState, Int>
  function cancel as raiseCancel(state: CancelState): void
  function cancelIsCancelled(state: CancelState): Bool
  function cancelWakeup(state: CancelState): Result<RawDescriptor, Int>
  function snapshotCreate<T>(initial: T): Result<SnapshotState, Int>
  function snapshotPublish<T>(state: SnapshotState, next: T): void
  function snapshotRead<T>(state: SnapshotState): T
}

/// The authority to cancel. It must be closed, and closing it cancels, so no
/// thread can be left waiting for a signal that nobody can send any more.
export type =CancelSource = CancelSource(private state: CancelState)

/// Observes one cancellation from any thread.
export type CancelToken = CancelToken(private state: CancelState)

export type CancelStatus =
  | NotCancelled
  | Cancelled

export type =CancelPair = CancelPair(source: =CancelSource, token: CancelToken)

export function createCancel(unused: Int): Result<=CancelPair, SystemError> {
  return match cancelCreate(unused: unused) {
    Ok(state) => Ok(CancelPair(
      source: CancelSource(state: state),
      token: CancelToken(state: state),
    )),
    Err(code) => Err(failure(operation: "sync.createCancel", code: code)),
  }
}

/// Cancel every token and wake every wakeup stream. Cancellation is permanent,
/// so repeating it changes nothing.
export function cancel(source: =CancelSource): =CancelSource {
  let CancelSource(state) = source
  raiseCancel(state: state)
  return CancelSource(state: state)
}

/// Give up the authority to cancel, cancelling first when that has not happened.
export function closeCancel(source: =CancelSource): void {
  let CancelSource(state) = source
  raiseCancel(state: state)
  return void
}

/// Whether the source was cancelled, without waiting. `Cancelled` is final.
export function isCancelled(token: CancelToken): CancelStatus {
  let CancelToken(state) = token
  return if (cancelIsCancelled(state: state)) { produce Cancelled } else { produce NotCancelled }
}

/// Open a stream that never carries data and reaches its end on cancellation.
/// A reactor that adopts it reports `ReadChannelReady(closed: true)` from then
/// on. Each call opens an independent stream, so every waiting thread has its
/// own, and streams opened after cancellation are ready immediately.
export function cancelWakeupStream(token: CancelToken): Result<=ReadStream, SystemError> {
  let CancelToken(state) = token
  return match cancelWakeup(state: state) {
    Ok(descriptor) => Ok(streams.fromReadDescriptor(descriptor: descriptor)),
    Err(code) => Err(failure(operation: "sync.cancelWakeupStream", code: code)),
  }
}

/// The authority to replace a shared value.
export type =SnapshotWriter<T> = SnapshotWriter(private state: SnapshotState)

/// Reads the latest published value from any thread.
export type SnapshotReader<T> = SnapshotReader(private state: SnapshotState)

export type =SnapshotPair<T> = SnapshotPair(
  writer: =SnapshotWriter<T>,
  reader: SnapshotReader<T>,
)

export function createSnapshot<T>(initial: T): Result<=SnapshotPair<T>, SystemError> {
  return match snapshotCreate(initial: initial) {
    Ok(state) => Ok(SnapshotPair(
      writer: SnapshotWriter(state: state),
      reader: SnapshotReader(state: state),
    )),
    Err(code) => Err(failure(operation: "sync.createSnapshot", code: code)),
  }
}

/// Replace the shared value. A concurrent read returns either the previous
/// value or this one, always whole. Values already read are unaffected.
export function publish<T>(writer: =SnapshotWriter<T>, next: T): =SnapshotWriter<T> {
  let SnapshotWriter(state) = writer
  snapshotPublish(state: state, next: next)
  return SnapshotWriter(state: state)
}

/// End publication. Readers keep the last published value.
export function closeWriter<T>(writer: =SnapshotWriter<T>): void {
  let SnapshotWriter(_) = writer
  return void
}

/// The latest published value. One reader never sees publications out of order.
export function read<T>(reader: SnapshotReader<T>): T {
  let SnapshotReader(state) = reader
  return snapshotRead(state: state)
}

function failure(operation: String, code: Int): SystemError {
  return system.fromHostErrno(
    operation: operation,
    subject: None,
    code: code,
    message: operation + " failed with errno " + inspect(code),
  )
}
