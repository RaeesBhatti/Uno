// posix:io/stream — uniform linear byte sources and sinks.
//
// A ByteSource or ByteSink wraps exactly one owned transport (file, stream,
// TLS session, or memory) so bounded streaming code — copies, digests,
// parsers — is written once against the pair. Every step returns the wrapper,
// and `close*` / `release*` consume it exactly once. Pipelines hold at most
// one chunk at a time.

import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "uno:list" as list
import "posix:fs" as fs
import {
  type =ReadFile,
  type =WriteFile,
  ReadChunk,
  ReadEnd,
  ReadFailed,
  WriteComplete,
  WriteFailed,
} from "posix:fs"
import "posix:io/fd" as streams
import {
  type =ReadStream,
  type =WriteStream,
  type =Stream,
  type WaitTimeout,
  StreamData,
  StreamEnd,
  StreamReadWouldBlock,
  StreamReadFailed,
  StreamWriteProgress,
  StreamWriteWouldBlock,
  StreamWriteFailed,
  ReadStreamReady,
  ReadStreamWaitTimedOut,
  ReadStreamWaitFailed,
  WriteStreamReady,
  WriteStreamWaitTimedOut,
  WriteStreamWaitFailed,
  StreamClosed,
  StreamCloseFailed,
} from "posix:io/fd"
import "posix:net/tls" as tls
import {
  type =TlsStream,
  type TlsError,
  TlsData,
  TlsEnd,
  TlsReadFailed,
  TlsWritten,
  TlsWriteFailed,
} from "posix:net/tls"
import "posix:clock" as clock
import "posix:net" as net
import { type =Reactor } from "posix:net"
import { type SystemError } from "posix:system"

let maximumChunkBytes: Int = 67108864

/// `posix:net/tls.read` rejects larger requests by abandoning the session.
let maximumTlsReadBytes: Int = 16777216

export type StreamIoError =
  | IoSystemFailure(error: SystemError)
  | IoTlsFailure(error: TlsError)
  /// A nonblocking stream stayed unready for its whole wait timeout.
  | IoTimedOut(operation: String)
  /// The data exceeded an explicit byte bound.
  | IoLimitExceeded(maximumBytes: Int)
  /// A `foldChunks` step rejected a chunk.
  | IoStepFailed(message: String)
  | IoInvalidArgument(message: String)
  /// The wrapped TLS session failed earlier; only its reactor remains.
  | IoTransportFailed(message: String)

export type IoClosed = | IoClosed

export type =ByteSource =
  | FileSource(private file: =ReadFile)
  | StreamSource(private stream: =ReadStream, private timeout: WaitTimeout)
  | TlsSource(private session: =TlsStream, private timeoutMilliseconds: Int)
  | FailedTlsSource(private reactor: =Reactor)
  | BytesSource(private contents: Bytes, private offset: Int)
  | TakeSource(private inner: =ByteSource, private remaining: Int)
  | LimitSource(
      private inner: =ByteSource,
      private remaining: Int,
      private maximumBytes: Int,
    )
  /// A `limitSource` that already overflowed; every later read fails again.
  | ExceededSource(private inner: =ByteSource, private maximumBytes: Int)
  /// Bytes returned to the front of a source (by `unread` or a failed copy).
  | PrefixedSource(private prefix: Bytes, private inner: =ByteSource)

export type =ByteSink =
  | FileSink(private file: =WriteFile)
  | StreamSink(private stream: =WriteStream, private timeout: WaitTimeout)
  | TlsSink(private session: =TlsStream, private timeoutMilliseconds: Int)
  | FailedTlsSink(private reactor: =Reactor)
  | BytesSink(
      private reversed: List<Bytes>,
      private length: Int,
      private maximumBytes: Int,
    )

export type =SourceReadStep =
  | SourceChunk(source: =ByteSource, bytes: Bytes)
  | SourceEnd(source: =ByteSource)
  | SourceFailed(source: =ByteSource, error: StreamIoError)

/// `writeChunk` writes the whole chunk or fails; `bytesWritten` is the
/// prefix of the failed chunk that did reach the transport. A TLS sink always
/// reports 0 on failure because `posix:net/tls.write` does not report partial
/// progress across its internal records.
export type =SinkWriteStep =
  | SinkWritten(sink: =ByteSink)
  | SinkFailed(sink: =ByteSink, bytesWritten: Int, error: StreamIoError)

export type =CopyStep =
  | Copied(from: =ByteSource, to: =ByteSink, bytesCopied: Int)
  | CopyFailed(
      from: =ByteSource,
      to: =ByteSink,
      bytesCopied: Int,
      error: StreamIoError,
    )

export type =FoldStep<S> =
  | Folded(from: =ByteSource, state: S, bytesRead: Int)
  | FoldFailed(from: =ByteSource, bytesRead: Int, error: StreamIoError)

/// The transport inside a source, handed back without closing it.
export type =ReleasedSource =
  | ReleasedFile(file: =ReadFile)
  | ReleasedStream(stream: =ReadStream)
  | ReleasedTls(session: =TlsStream)
  | ReleasedTlsReactor(reactor: =Reactor)
  | ReleasedBytes(remaining: Bytes)
  /// Unread bytes that precede everything still in `source`.
  | ReleasedPrefixed(pending: Bytes, source: =ReleasedSource)

/// The transport inside a sink, handed back without closing it.
export type =ReleasedSink =
  | ReleasedFileSink(file: =WriteFile)
  | ReleasedStreamSink(stream: =WriteStream)
  | ReleasedTlsSink(session: =TlsStream)
  | ReleasedTlsSinkReactor(reactor: =Reactor)
  | ReleasedBytesSink(bytes: Bytes)

export function sourceFromFile(file: =ReadFile): =ByteSource {
  return FileSource(file: file)
}

/// Nonblocking streams wait up to `timeout` for readiness on each read.
export function sourceFromStream(stream: =ReadStream, timeout: WaitTimeout): =ByteSource {
  return StreamSource(stream: stream, timeout: timeout)
}

/// Each read is bounded by `timeoutMilliseconds`. If the TLS session fails,
/// the source keeps only its reactor; `closeSource` closes that reactor.
export function sourceFromTls(session: =TlsStream, timeoutMilliseconds: Int): =ByteSource {
  return TlsSource(session: session, timeoutMilliseconds: timeoutMilliseconds)
}

export function sourceFromBytes(contents: Bytes): =ByteSource {
  return BytesSource(contents: contents, offset: 0)
}

/// Truncate: end after `maximumBytes`, leaving any later bytes unread in the
/// wrapped source. A negative bound fails on the first read.
export function take(source: =ByteSource, maximumBytes: Int): =ByteSource {
  return TakeSource(inner: source, remaining: maximumBytes)
}

/// Reject: fail with `IoLimitExceeded` as soon as the wrapped source yields
/// more than `maximumBytes` in total. A negative bound fails on the first read.
export function limitSource(source: =ByteSource, maximumBytes: Int): =ByteSource {
  return LimitSource(inner: source, remaining: maximumBytes, maximumBytes: maximumBytes)
}

export function sinkFromFile(file: =WriteFile): =ByteSink {
  return FileSink(file: file)
}

/// Nonblocking streams wait up to `timeout` for writability under
/// backpressure.
export function sinkFromStream(stream: =WriteStream, timeout: WaitTimeout): =ByteSink {
  return StreamSink(stream: stream, timeout: timeout)
}

/// Each chunk write is bounded by `timeoutMilliseconds`. If the TLS session
/// fails, the sink keeps only its reactor; `closeSink` closes that reactor.
export function sinkFromTls(session: =TlsStream, timeoutMilliseconds: Int): =ByteSink {
  return TlsSink(session: session, timeoutMilliseconds: timeoutMilliseconds)
}

/// An in-memory sink holding at most `maximumBytes` (0 through 64 MiB).
export function sinkToBytes(maximumBytes: Int): Result<=ByteSink, StreamIoError> {
  return if (maximumBytes < 0 || maximumBytes > maximumChunkBytes) {
    produce Err(IoInvalidArgument(message: "maximumBytes must be between 0 and 67108864"))
  } else {
    produce Ok(BytesSink(reversed: [], length: 0, maximumBytes: maximumBytes))
  }
}

/// Read at most `maximumBytes` (1 through 64 MiB). Nonblocking streams wait
/// for readiness, so `SourceChunk` always carries at least one byte.
export function readChunk(source: =ByteSource, maximumBytes: Int): =SourceReadStep {
  if (maximumBytes < 1 || maximumBytes > maximumChunkBytes) {
    return SourceFailed(
      source: source,
      error: IoInvalidArgument(message: "maximumBytes must be between 1 and 67108864"),
    )
  }
  return match source {
    FileSource(=file) => match fs.read(file: file, maximumBytes: maximumBytes) {
      ReadChunk(=next, contents) => SourceChunk(source: FileSource(file: next), bytes: contents),
      ReadEnd(=next) => SourceEnd(source: FileSource(file: next)),
      ReadFailed(=next, error) => SourceFailed(
        source: FileSource(file: next),
        error: IoSystemFailure(error: error),
      ),
    },
    StreamSource(=owned, timeout) => readStream(
      stream: owned,
      timeout: timeout,
      maximumBytes: maximumBytes,
      deadline: None,
    ),
    TlsSource(=session, milliseconds) => match tls.read(
      stream: session,
      maximumBytes: if (maximumBytes > maximumTlsReadBytes) {
        produce maximumTlsReadBytes
      } else {
        produce maximumBytes
      },
      timeoutMilliseconds: milliseconds,
    ) {
      TlsData(=next, contents) => SourceChunk(
        source: TlsSource(session: next, timeoutMilliseconds: milliseconds),
        bytes: contents,
      ),
      TlsEnd(=next) => SourceEnd(
        source: TlsSource(session: next, timeoutMilliseconds: milliseconds),
      ),
      TlsReadFailed(=reactor, error) => SourceFailed(
        source: FailedTlsSource(reactor: reactor),
        error: IoTlsFailure(error: error),
      ),
    },
    FailedTlsSource(=reactor) => SourceFailed(
      source: FailedTlsSource(reactor: reactor),
      error: IoTransportFailed(message: "the TLS session behind this source already failed"),
    ),
    BytesSource(contents, offset) => {
      let length = bytes.length(of: contents)
      produce if (offset >= length) {
        produce SourceEnd(source: BytesSource(contents: contents, offset: offset))
      } else {
        let end = if (maximumBytes >= exactDifference(left: length, right: offset)) {
          produce length
        } else {
          produce exactSum(left: offset, right: maximumBytes)
        }
        produce SourceChunk(
          source: BytesSource(contents: contents, offset: end),
          bytes: bytes.slice(of: contents, from: offset, to: end),
        )
      }
    },
    TakeSource(=inner, remaining) => readTake(
      inner: inner,
      remaining: remaining,
      maximumBytes: maximumBytes,
    ),
    LimitSource(=inner, remaining, limit) => readLimited(
      inner: inner,
      remaining: remaining,
      limit: limit,
      maximumBytes: maximumBytes,
    ),
    ExceededSource(=inner, limit) => SourceFailed(
      source: ExceededSource(inner: inner, maximumBytes: limit),
      error: IoLimitExceeded(maximumBytes: limit),
    ),
    PrefixedSource(prefix, =inner) => {
      let length = bytes.length(of: prefix)
      produce if (length == 0) {
        produce readChunk(source: inner, maximumBytes: maximumBytes)
      } else if (maximumBytes >= length) {
        produce SourceChunk(source: inner, bytes: prefix)
      } else {
        produce SourceChunk(
          source: PrefixedSource(
            prefix: bytes.slice(of: prefix, from: maximumBytes, to: length),
            inner: inner,
          ),
          bytes: bytes.slice(of: prefix, from: 0, to: maximumBytes),
        )
      }
    },
  }
}

/// Return `contents` to the front of `source`: the next reads yield them
/// before anything else. Useful for parsers that read past a boundary.
export function unread(source: =ByteSource, contents: Bytes): =ByteSource {
  if (bytes.length(of: contents) == 0) {
    return source
  }
  return match source {
    PrefixedSource(prefix, =inner) => PrefixedSource(
      prefix: bytes.concat(left: contents, right: prefix),
      inner: inner,
    ),
    =other => PrefixedSource(prefix: contents, inner: other),
  }
}

type Wait =
  | WaitFor(timeout: WaitTimeout, deadline: Int)
  | WaitExpired
  | WaitClockFailed(error: SystemError)

/// One monotonic deadline per chunk: the first wait gets the full timeout and
/// later wakeups only what is left, so spurious readiness cannot extend it.
function nextWait(timeout: WaitTimeout, deadline: Option<Int>): Wait {
  return match clock.monotonicMilliseconds(unused: 0) {
    Err(error) => WaitClockFailed(error: error),
    Ok(now) => match deadline {
      None => WaitFor(
        timeout: timeout,
        deadline: exactSum(left: now, right: streams.timeoutMilliseconds(timeout: timeout)),
      ),
      Some(end) => if (now >= end) {
        produce WaitExpired
      } else {
        produce match streams.waitTimeout(milliseconds: exactDifference(left: end, right: now)) {
          Ok(left) => WaitFor(timeout: left, deadline: end),
          Err(error) => WaitClockFailed(error: error),
        }
      },
    },
  }
}

function readStream(
  stream: =ReadStream,
  timeout: WaitTimeout,
  maximumBytes: Int,
  deadline: Option<Int>,
): =SourceReadStep {
  return match streams.read(stream: stream, maximumBytes: maximumBytes) {
    StreamData(=next, contents) => SourceChunk(
      source: StreamSource(stream: next, timeout: timeout),
      bytes: contents,
    ),
    StreamEnd(=next) => SourceEnd(source: StreamSource(stream: next, timeout: timeout)),
    StreamReadFailed(=next, error) => SourceFailed(
      source: StreamSource(stream: next, timeout: timeout),
      error: IoSystemFailure(error: error),
    ),
    StreamReadWouldBlock(=next) => match nextWait(timeout: timeout, deadline: deadline) {
      WaitExpired => SourceFailed(
        source: StreamSource(stream: next, timeout: timeout),
        error: IoTimedOut(operation: "io_stream.readChunk"),
      ),
      WaitClockFailed(error) => SourceFailed(
        source: StreamSource(stream: next, timeout: timeout),
        error: IoSystemFailure(error: error),
      ),
      WaitFor(left, end) => match streams.waitReadable(stream: next, timeout: left) {
        ReadStreamReady(=ready) => readStream(
          stream: ready,
          timeout: timeout,
          maximumBytes: maximumBytes,
          deadline: Some(end),
        ),
        ReadStreamWaitTimedOut(=waited) => SourceFailed(
          source: StreamSource(stream: waited, timeout: timeout),
          error: IoTimedOut(operation: "io_stream.readChunk"),
        ),
        ReadStreamWaitFailed(=waited, error) => SourceFailed(
          source: StreamSource(stream: waited, timeout: timeout),
          error: IoSystemFailure(error: error),
        ),
      },
    },
  }
}

function readTake(inner: =ByteSource, remaining: Int, maximumBytes: Int): =SourceReadStep {
  if (remaining < 0) {
    return SourceFailed(
      source: TakeSource(inner: inner, remaining: remaining),
      error: IoInvalidArgument(message: "take maximumBytes must not be negative"),
    )
  }
  if (remaining == 0) {
    return SourceEnd(source: TakeSource(inner: inner, remaining: 0))
  }
  let request = if (maximumBytes < remaining) { produce maximumBytes } else { produce remaining }
  return match readChunk(source: inner, maximumBytes: request) {
    SourceChunk(=next, contents) => SourceChunk(
      source: TakeSource(
        inner: next,
        remaining: exactDifference(left: remaining, right: bytes.length(of: contents)),
      ),
      bytes: contents,
    ),
    SourceEnd(=next) => SourceEnd(source: TakeSource(inner: next, remaining: remaining)),
    SourceFailed(=next, error) => SourceFailed(
      source: TakeSource(inner: next, remaining: remaining),
      error: error,
    ),
  }
}

function readLimited(
  inner: =ByteSource,
  remaining: Int,
  limit: Int,
  maximumBytes: Int,
): =SourceReadStep {
  if (remaining < 0) {
    return SourceFailed(
      source: LimitSource(inner: inner, remaining: remaining, maximumBytes: limit),
      error: IoInvalidArgument(message: "limitSource maximumBytes must not be negative"),
    )
  }
  // One byte past the bound is requested so overflow is detected even when
  // the remaining budget is exactly zero.
  let request = if (maximumBytes <= remaining) { produce maximumBytes } else { produce exactSum(left: remaining, right: 1) }
  return match readChunk(source: inner, maximumBytes: request) {
    SourceChunk(=next, contents) => {
      let length = bytes.length(of: contents)
      produce if (length > remaining) {
        produce SourceFailed(
          source: ExceededSource(inner: next, maximumBytes: limit),
          error: IoLimitExceeded(maximumBytes: limit),
        )
      } else {
        produce SourceChunk(
          source: LimitSource(
            inner: next,
            remaining: exactDifference(left: remaining, right: length),
            maximumBytes: limit,
          ),
          bytes: contents,
        )
      }
    },
    SourceEnd(=next) => SourceEnd(
      source: LimitSource(inner: next, remaining: remaining, maximumBytes: limit),
    ),
    SourceFailed(=next, error) => SourceFailed(
      source: LimitSource(inner: next, remaining: remaining, maximumBytes: limit),
      error: error,
    ),
  }
}

/// Write the whole chunk, resuming partial writes and waiting out
/// backpressure on nonblocking streams.
export function writeChunk(sink: =ByteSink, chunk: Bytes): =SinkWriteStep {
  return match sink {
    FileSink(=file) => match fs.write(file: file, contents: chunk) {
      WriteComplete(=next, _) => SinkWritten(sink: FileSink(file: next)),
      WriteFailed(=next, written, error) => SinkFailed(
        sink: FileSink(file: next),
        bytesWritten: written,
        error: IoSystemFailure(error: error),
      ),
    },
    StreamSink(=owned, timeout) => writeStream(
      stream: owned,
      timeout: timeout,
      chunk: chunk,
      offset: 0,
      deadline: None,
    ),
    TlsSink(=session, milliseconds) => if (bytes.length(of: chunk) == 0) {
      produce SinkWritten(sink: TlsSink(session: session, timeoutMilliseconds: milliseconds))
    } else {
      produce match tls.write(
        stream: session,
        contents: chunk,
        timeoutMilliseconds: milliseconds,
      ) {
        TlsWritten(=next) => SinkWritten(
          sink: TlsSink(session: next, timeoutMilliseconds: milliseconds),
        ),
        TlsWriteFailed(=reactor, error) => SinkFailed(
          sink: FailedTlsSink(reactor: reactor),
          bytesWritten: 0,
          error: IoTlsFailure(error: error),
        ),
      }
    },
    FailedTlsSink(=reactor) => SinkFailed(
      sink: FailedTlsSink(reactor: reactor),
      bytesWritten: 0,
      error: IoTransportFailed(message: "the TLS session behind this sink already failed"),
    ),
    BytesSink(reversed, length, limit) => {
      let chunkLength = bytes.length(of: chunk)
      produce if (chunkLength > exactDifference(left: limit, right: length)) {
        produce SinkFailed(
          sink: BytesSink(reversed: reversed, length: length, maximumBytes: limit),
          bytesWritten: 0,
          error: IoLimitExceeded(maximumBytes: limit),
        )
      } else if (chunkLength == 0) {
        produce SinkWritten(
          sink: BytesSink(reversed: reversed, length: length, maximumBytes: limit),
        )
      } else {
        produce SinkWritten(sink: BytesSink(
          reversed: list.prepend(item: chunk, onto: reversed),
          length: exactSum(left: length, right: chunkLength),
          maximumBytes: limit,
        ))
      }
    },
  }
}

function writeStream(
  stream: =WriteStream,
  timeout: WaitTimeout,
  chunk: Bytes,
  offset: Int,
  deadline: Option<Int>,
): =SinkWriteStep {
  let length = bytes.length(of: chunk)
  if (offset >= length) {
    return SinkWritten(sink: StreamSink(stream: stream, timeout: timeout))
  }
  let pending = if (offset == 0) {
    produce chunk
  } else {
    produce bytes.slice(of: chunk, from: offset, to: length)
  }
  return match streams.write(stream: stream, contents: pending) {
    StreamWriteProgress(=next, count) => if (count <= 0) {
      produce SinkFailed(
        sink: StreamSink(stream: next, timeout: timeout),
        bytesWritten: offset,
        error: IoTransportFailed(message: "stream write made no progress"),
      )
    } else {
      produce writeStream(
        stream: next,
        timeout: timeout,
        chunk: chunk,
        offset: exactSum(left: offset, right: count),
        deadline: deadline,
      )
    },
    StreamWriteFailed(=next, error) => SinkFailed(
      sink: StreamSink(stream: next, timeout: timeout),
      bytesWritten: offset,
      error: IoSystemFailure(error: error),
    ),
    StreamWriteWouldBlock(=next) => match nextWait(timeout: timeout, deadline: deadline) {
      WaitExpired => SinkFailed(
        sink: StreamSink(stream: next, timeout: timeout),
        bytesWritten: offset,
        error: IoTimedOut(operation: "io_stream.writeChunk"),
      ),
      WaitClockFailed(error) => SinkFailed(
        sink: StreamSink(stream: next, timeout: timeout),
        bytesWritten: offset,
        error: IoSystemFailure(error: error),
      ),
      WaitFor(left, end) => match streams.waitWritable(stream: next, timeout: left) {
        WriteStreamReady(=ready) => writeStream(
          stream: ready,
          timeout: timeout,
          chunk: chunk,
          offset: offset,
          deadline: Some(end),
        ),
        WriteStreamWaitTimedOut(=waited) => SinkFailed(
          sink: StreamSink(stream: waited, timeout: timeout),
          bytesWritten: offset,
          error: IoTimedOut(operation: "io_stream.writeChunk"),
        ),
        WriteStreamWaitFailed(=waited, error) => SinkFailed(
          sink: StreamSink(stream: waited, timeout: timeout),
          bytesWritten: offset,
          error: IoSystemFailure(error: error),
        ),
      },
    },
  }
}

/// Stream bounded chunks from any source to any sink, holding one chunk at a
/// time. If the source holds more than `maximumBytes`, exactly the first
/// `maximumBytes` are written and the copy fails with `IoLimitExceeded`.
/// No byte is lost on failure: whatever was read but not written is returned
/// to the front of `from`. `chunkSize` is 1 through 64 MiB.
export function copy(
  from: =ByteSource,
  to: =ByteSink,
  chunkSize: Int,
  maximumBytes: Int,
): =CopyStep {
  if (chunkSize < 1 || chunkSize > maximumChunkBytes || maximumBytes < 0) {
    return CopyFailed(
      from: from,
      to: to,
      bytesCopied: 0,
      error: IoInvalidArgument(
        message: "chunkSize must be between 1 and 67108864 and maximumBytes must not be negative",
      ),
    )
  }
  return copyFrom(
    from: from,
    to: to,
    chunkSize: chunkSize,
    maximumBytes: maximumBytes,
    copied: 0,
  )
}

function copyFrom(
  from: =ByteSource,
  to: =ByteSink,
  chunkSize: Int,
  maximumBytes: Int,
  copied: Int,
): =CopyStep {
  let remaining = exactDifference(left: maximumBytes, right: copied)
  return match readChunk(
    source: from,
    maximumBytes: boundedRequest(chunkSize: chunkSize, remaining: remaining),
  ) {
    SourceEnd(=source) => Copied(from: source, to: to, bytesCopied: copied),
    SourceFailed(=source, error) => CopyFailed(
      from: source,
      to: to,
      bytesCopied: copied,
      error: error,
    ),
    SourceChunk(=source, contents) => {
      let length = bytes.length(of: contents)
      let allowed = if (length > remaining) { produce remaining } else { produce length }
      // Every byte that does not reach the sink goes back onto the source.
      produce if (allowed == 0) {
        produce CopyFailed(
          from: unread(source: source, contents: contents),
          to: to,
          bytesCopied: copied,
          error: IoLimitExceeded(maximumBytes: maximumBytes),
        )
      } else {
        produce match writeChunk(
          sink: to,
          chunk: if (allowed == length) {
            produce contents
          } else {
            produce bytes.slice(of: contents, from: 0, to: allowed)
          },
        ) {
          SinkWritten(=sink) => if (allowed < length) {
            produce CopyFailed(
              from: unread(
                source: source,
                contents: bytes.slice(of: contents, from: allowed, to: length),
              ),
              to: sink,
              bytesCopied: exactSum(left: copied, right: allowed),
              error: IoLimitExceeded(maximumBytes: maximumBytes),
            )
          } else {
            produce copyFrom(
              from: source,
              to: sink,
              chunkSize: chunkSize,
              maximumBytes: maximumBytes,
              copied: exactSum(left: copied, right: length),
            )
          },
          SinkFailed(=sink, written, error) => CopyFailed(
            from: unread(
              source: source,
              contents: bytes.slice(of: contents, from: written, to: length),
            ),
            to: sink,
            bytesCopied: exactSum(left: copied, right: written),
            error: error,
          ),
        }
      }
    },
  }
}

/// Feed every chunk of `from` to `step` in order, holding one chunk at a
/// time. A step error stops the fold with `IoStepFailed` (that chunk is
/// consumed); more than `maximumBytes` in total stops it with
/// `IoLimitExceeded`, leaving the rejected chunk unread on the source.
export function foldChunks<S>(
  from: =ByteSource,
  initial: S,
  chunkSize: Int,
  maximumBytes: Int,
  step: (state: S, chunk: Bytes) => Result<S, String>,
): =FoldStep<S> {
  if (chunkSize < 1 || chunkSize > maximumChunkBytes || maximumBytes < 0) {
    return FoldFailed(
      from: from,
      bytesRead: 0,
      error: IoInvalidArgument(
        message: "chunkSize must be between 1 and 67108864 and maximumBytes must not be negative",
      ),
    )
  }
  return foldFrom(
    from: from,
    state: initial,
    chunkSize: chunkSize,
    maximumBytes: maximumBytes,
    consumed: 0,
    step: step,
  )
}

function foldFrom<S>(
  from: =ByteSource,
  state: S,
  chunkSize: Int,
  maximumBytes: Int,
  consumed: Int,
  step: (state: S, chunk: Bytes) => Result<S, String>,
): =FoldStep<S> {
  let remaining = exactDifference(left: maximumBytes, right: consumed)
  return match readChunk(
    source: from,
    maximumBytes: boundedRequest(chunkSize: chunkSize, remaining: remaining),
  ) {
    SourceEnd(=source) => Folded(from: source, state: state, bytesRead: consumed),
    SourceFailed(=source, error) => FoldFailed(from: source, bytesRead: consumed, error: error),
    SourceChunk(=source, contents) => if (bytes.length(of: contents) > remaining) {
      produce FoldFailed(
        from: unread(source: source, contents: contents),
        bytesRead: consumed,
        error: IoLimitExceeded(maximumBytes: maximumBytes),
      )
    } else {
      let total = exactSum(left: consumed, right: bytes.length(of: contents))
      produce match step(state: state, chunk: contents) {
        Ok(next) => foldFrom(
          from: source,
          state: next,
          chunkSize: chunkSize,
          maximumBytes: maximumBytes,
          consumed: total,
          step: step,
        ),
        Err(message) => FoldFailed(
          from: source,
          bytesRead: total,
          error: IoStepFailed(message: message),
        ),
      }
    },
  }
}

/// Drain `from` into one `Bytes` of at most `maximumBytes`, then close it.
/// A read failure still closes the source and reports the read failure.
export function collect(
  from: =ByteSource,
  chunkSize: Int,
  maximumBytes: Int,
): Result<Bytes, StreamIoError> {
  return match foldChunks(
    from: from,
    initial: [],
    chunkSize: chunkSize,
    maximumBytes: maximumBytes,
    step: (state: List<Bytes>, chunk: Bytes) => Ok(list.prepend(item: chunk, onto: state)),
  ) {
    Folded(=source, reversed, _) => match closeSource(source: source) {
      Ok(_) => Ok(bytes.concatAll(chunks: list.reverse(of: reversed))),
      Err(error) => Err(error),
    },
    FoldFailed(=source, _, error) => {
      // The fold's own failure is the cause; it stays the reported error.
      match closeSource(source: source) {
        Ok(_) => void,
        Err(_) => void,
      }
      produce Err(error)
    },
  }
}

/// Close the wrapped transport. A TLS source sends close_notify and closes
/// its reactor; use `releaseSource` to keep a shared reactor instead.
export function closeSource(source: =ByteSource): Result<IoClosed, StreamIoError> {
  return closeReleased(released: releaseSource(source: source))
}

function closeReleased(released: =ReleasedSource): Result<IoClosed, StreamIoError> {
  return match released {
    ReleasedFile(=file) => match fs.close(file: file) {
      Ok(_) => Ok(IoClosed),
      Err(error) => Err(IoSystemFailure(error: error)),
    },
    ReleasedStream(=owned) => closeStream(stream: owned),
    ReleasedTls(=session) => match tls.close(stream: session) {
      Ok(_) => Ok(IoClosed),
      Err(error) => Err(IoTlsFailure(error: error)),
    },
    ReleasedTlsReactor(=reactor) => closeReactor(reactor: reactor),
    ReleasedBytes(_) => Ok(IoClosed),
    ReleasedPrefixed(_, =inner) => closeReleased(released: inner),
  }
}

/// Close the wrapped transport. A TLS sink sends close_notify and closes its
/// reactor; an in-memory sink discards its contents.
export function closeSink(sink: =ByteSink): Result<IoClosed, StreamIoError> {
  return match releaseSink(sink: sink) {
    ReleasedFileSink(=file) => match fs.close(file: file) {
      Ok(_) => Ok(IoClosed),
      Err(error) => Err(IoSystemFailure(error: error)),
    },
    ReleasedStreamSink(=owned) => closeStream(stream: owned),
    ReleasedTlsSink(=session) => match tls.close(stream: session) {
      Ok(_) => Ok(IoClosed),
      Err(error) => Err(IoTlsFailure(error: error)),
    },
    ReleasedTlsSinkReactor(=reactor) => closeReactor(reactor: reactor),
    ReleasedBytesSink(_) => Ok(IoClosed),
  }
}

/// Consume a `sinkToBytes` sink and return everything written to it. Any
/// other sink is closed and reported as an invalid argument.
export function finishBytesSink(sink: =ByteSink): Result<Bytes, StreamIoError> {
  return match sink {
    BytesSink(reversed, _, _) => Ok(bytes.concatAll(chunks: list.reverse(of: reversed))),
    =other => {
      let requirement = "finishBytesSink requires a sink from sinkToBytes"
      produce match closeSink(sink: other) {
        Ok(_) => Err(IoInvalidArgument(message: requirement)),
        Err(error) => Err(IoInvalidArgument(message: requirement + "; closing the sink failed: " + inspect(error))),
      }
    },
  }
}

/// Hand back the innermost transport without closing it. `take` and
/// `limitSource` wrappers are removed; a bytes source returns its unread rest,
/// and bytes returned by `unread` or a failed copy come back as
/// `ReleasedPrefixed` so none are lost.
export function releaseSource(source: =ByteSource): =ReleasedSource {
  return match source {
    FileSource(=file) => ReleasedFile(file: file),
    StreamSource(=owned, _) => ReleasedStream(stream: owned),
    TlsSource(=session, _) => ReleasedTls(session: session),
    FailedTlsSource(=reactor) => ReleasedTlsReactor(reactor: reactor),
    BytesSource(contents, offset) => ReleasedBytes(
      remaining: bytes.slice(of: contents, from: offset, to: bytes.length(of: contents)),
    ),
    TakeSource(=inner, _) => releaseSource(source: inner),
    LimitSource(=inner, _, _) => releaseSource(source: inner),
    ExceededSource(=inner, _) => releaseSource(source: inner),
    PrefixedSource(prefix, =inner) => match releaseSource(source: inner) {
      ReleasedBytes(rest) => ReleasedBytes(remaining: bytes.concat(left: prefix, right: rest)),
      ReleasedPrefixed(pending, =deeper) => ReleasedPrefixed(
        pending: bytes.concat(left: prefix, right: pending),
        source: deeper,
      ),
      =other => ReleasedPrefixed(pending: prefix, source: other),
    },
  }
}

/// Hand back the wrapped transport without closing it. An in-memory sink
/// returns everything written so far.
export function releaseSink(sink: =ByteSink): =ReleasedSink {
  return match sink {
    FileSink(=file) => ReleasedFileSink(file: file),
    StreamSink(=owned, _) => ReleasedStreamSink(stream: owned),
    TlsSink(=session, _) => ReleasedTlsSink(session: session),
    FailedTlsSink(=reactor) => ReleasedTlsSinkReactor(reactor: reactor),
    BytesSink(reversed, _, _) => ReleasedBytesSink(
      bytes: bytes.concatAll(chunks: list.reverse(of: reversed)),
    ),
  }
}

function closeStream(stream: =Stream): Result<IoClosed, StreamIoError> {
  return match streams.close(stream: stream) {
    StreamClosed => Ok(IoClosed),
    StreamCloseFailed(error) => Err(IoSystemFailure(error: error)),
  }
}

function closeReactor(reactor: =Reactor): Result<IoClosed, StreamIoError> {
  return match net.close(reactor: reactor) {
    Ok(_) => Ok(IoClosed),
    Err(error) => Err(IoSystemFailure(error: error)),
  }
}

function boundedRequest(chunkSize: Int, remaining: Int): Int {
  return if (remaining >= chunkSize) {
    produce chunkSize
  } else {
    produce exactSum(left: remaining, right: 1)
  }
}

function exactSum(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("io_stream byte count overflow"),
  }
}

function exactDifference(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("io_stream byte count overflow"),
  }
}
