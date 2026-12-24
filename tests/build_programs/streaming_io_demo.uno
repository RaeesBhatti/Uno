// Track P1 streaming I/O: reusable IoBuffer reads, vectored writes, Linux
// sendfile, and composable ByteSource/ByteSink pipelines over real files,
// pipes, and loopback TCP. Runs as `uno run` (main) and `uno test`.
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:crypto" as crypto
import "uno:list" as list
import "posix:env" as env
import "posix:io" as io
import "posix:path" as path
import { type Path } from "posix:path"
import "posix:process" as process
import { InheritEnvironment, InheritWorkingDirectory, ChildProcess } from "posix:process"
import { type SystemError, InvalidInput } from "posix:system"
import "posix:io/buffer" as ioBuffer
import { type =IoBuffer, type =BufferCapacity } from "posix:io/buffer"
import "posix:fs" as fs
import { type =ReadFile, type =WriteFile } from "posix:fs"
import "posix:io/fd" as streams
import { type =ReadStream, type =WriteStream } from "posix:io/fd"
import "posix:net" as net
import {
  type =Reactor,
  type Listener,
  type Connection,
  type PendingConnection,
  type WaitTimeout,
} from "posix:net"
import { type =TlsStream } from "posix:net/tls"
import "posix:io/stream" as ioStream
import {
  type =ByteSource,
  type =ByteSink,
  type StreamIoError,
  type IoClosed,
  type =FoldStep,
  type =ReleasedSource,
  IoLimitExceeded,
  IoStepFailed,
  IoTimedOut,
  IoInvalidArgument,
} from "posix:io/stream"

/// Report a failed expectation and end the test program with status 1.
function fail(message: String): Never {
  io.eprint(message: message)
  return process.exit(code: 1)
}

type Outcome = Pass(summary: String) | Fail(message: String)

// Shared helpers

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

function pathOf(value: String): Path {
  return match path.fromString(value: value) {
    Ok(found) => found,
    Err(error) => fail(message: "invalid test path " + value + ": " + error.message),
  }
}

function runHelper(program: String, arguments: List<String>): Int {
  return match process.command(program: program, arguments: arguments) {
    Err(error) => fail(message: "invalid helper command: " + error.message),
    Ok(command) => match process.runInherited(
      command: command,
      environment: InheritEnvironment,
      workingDirectory: InheritWorkingDirectory,
      family: ChildProcess,
    ) {
      Err(error) => fail(message: "helper spawn failed: " + error.message),
      Ok(RunStatusFinished(Exited(code))) => code,
      Ok(RunStatusFinished(Signaled(signal))) => fail(message: "helper signaled " + inspect(signal)),
      Ok(RunStatusFinishedWithCleanupErrors(_, errors)) => fail(message: "helper cleanup failed: " + inspect(errors)),
      Ok(RunStatusWaitFailed(=child, error)) => process.abortAfterCleanupFailure(
        process: child,
        errors: [error],
        operation: "streaming_io helper",
      ),
      Ok(RunStatusWaitFailedWithCleanupErrors(=child, error, errors)) => process.abortAfterCleanupFailure(
        process: child,
        errors: list.prepend(item: error, onto: errors),
        operation: "streaming_io helper",
      ),
    },
  }
}

/// Run `scenario` inside a fresh private scratch directory, then remove it.
function withScratch(label: String, scenario: (root: String) => Outcome): Outcome {
  let base = match env.get(name: "TMPDIR") {
    Ok(Some(value)) => value,
    Ok(None) => "/tmp",
    Err(error) => fail(message: error.message),
  }
  let suffix = match crypto.randomHex(byteCount: 8) {
    Ok(value) => value,
    Err(error) => fail(message: "randomHex failed: " + error.message),
  }
  let root = base + "/uno-streaming-io-" + label + "-" + suffix
  if (runHelper(program: "mkdir", arguments: ["-p", root]) != 0) {
    return Fail(message: "cannot create scratch directory " + root)
  }
  let outcome = scenario(root: root)
  if (runHelper(program: "rm", arguments: ["-rf", root]) != 0) {
    return Fail(message: "cannot remove scratch directory " + root)
  }
  return outcome
}

/// Random data with a prime period (4093), so a dropped, duplicated, or
/// reordered chunk can never compare equal.
function patterned(length: Int): Bytes {
  let seed = match crypto.randomBytes(count: 4093) {
    Ok(value) => value,
    Err(error) => fail(message: "randomBytes failed: " + error.message),
  }
  return bytes.slice(of: grow(value: seed, length: length), from: 0, to: length)
}

function grow(value: Bytes, length: Int): Bytes {
  return if (bytes.length(of: value) >= length) {
    produce value
  } else {
    produce grow(value: bytes.concat(left: value, right: value), length: length)
  }
}

function digest(of: Bytes): String {
  return match crypto.sha256Sync(of: of) {
    Ok(value) => crypto.encodeHex(of: value),
    Err(error) => fail(message: "sha256 failed: " + error.message),
  }
}

function joined(reversed: List<Bytes>): Bytes {
  return bytes.concatAll(chunks: list.reverse(of: reversed))
}

function writeFixture(at: String, contents: Bytes): Outcome {
  return match fs.writeBytes(path: pathOf(value: at), contents: contents) {
    Ok(_) => Pass(summary: at),
    Err(error) => Fail(message: "write fixture " + at + ": " + error.message),
  }
}

/// Exact equality, reported through length and SHA-256.
function sameBytes(label: String, actual: Bytes, expected: Bytes): Outcome {
  return if (bytes.length(of: actual) != bytes.length(of: expected)) {
    produce Fail(message: label + ": length " + inspect(bytes.length(of: actual))
      + " != expected " + inspect(bytes.length(of: expected)))
  } else if (digest(of: actual) != digest(of: expected)) {
    produce Fail(message: label + ": SHA-256 mismatch")
  } else if (actual != expected) {
    produce Fail(message: label + ": byte mismatch")
  } else {
    produce Pass(summary: label + " sha256=" + digest(of: actual))
  }
}

function sameFile(label: String, at: String, expected: Bytes): Outcome {
  return match fs.readBytes(path: pathOf(value: at), maximumBytes: 67108864) {
    Err(error) => Fail(message: "read fixture " + at + ": " + error.message),
    Ok(actual) => sameBytes(label: label, actual: actual, expected: expected),
  }
}

/// The first failure, or every summary joined.
function all(outcomes: List<Outcome>): Outcome {
  return joinOutcomes(outcomes: outcomes, joinedSoFar: "")
}

function joinOutcomes(outcomes: List<Outcome>, joinedSoFar: String): Outcome {
  return match outcomes {
    [] => Pass(summary: joinedSoFar),
    [Fail(message), ..._] => Fail(message: message),
    [Pass(summary), ...rest] => joinOutcomes(
      outcomes: rest,
      joinedSoFar: if (joinedSoFar == "") { produce summary } else { produce joinedSoFar + "; " + summary },
    ),
  }
}

type Verdict =
  | Holds
  | Broken

function expect(holds: Verdict, label: String): Outcome {
  return if (holds == Holds) {
    produce Pass(summary: label)
  } else {
    produce Fail(message: label)
  }
}

function expectInvalid(error: SystemError, label: String): Outcome {
  return match error.kind {
    InvalidInput => Pass(summary: label),
    _ => Fail(message: label + ": expected InvalidInput, got " + error.message),
  }
}

function note(failures: List<String>, outcome: Outcome): List<String> {
  return match outcome {
    Pass(_) => failures,
    Fail(message) => list.prepend(item: message, onto: failures),
  }
}

function verdict(failures: List<String>, summary: String): Outcome {
  return match list.reverse(of: failures) {
    [] => Pass(summary: summary),
    [first, ..._] => Fail(message: first),
  }
}

function closeRead(file: =ReadFile): void {
  return match fs.close(file: file) {
    Ok(_) => void,
    Err(error) => fail(message: "closeRead: " + error.message),
  }
}

function closeWrite(file: =WriteFile): void {
  return match fs.close(file: file) {
    Ok(_) => void,
    Err(error) => fail(message: "closeWrite: " + error.message),
  }
}

function closeReadStream(stream: =ReadStream): void {
  return match streams.close(stream: stream) {
    StreamClosed => void,
    StreamCloseFailed(error) => fail(message: "closeReadStream: " + error.message),
  }
}

function closeWriteStream(stream: =WriteStream): void {
  return match streams.close(stream: stream) {
    StreamClosed => void,
    StreamCloseFailed(error) => fail(message: "closeWriteStream: " + error.message),
  }
}

// The scenario already failed when it abandons a pipeline end; its own message
// is the result.
function abandonSource(source: =ByteSource): void {
  return match ioStream.closeSource(source: source) {
    Ok(_) => void,
    Err(_) => void,
  }
}

function abandonSink(sink: =ByteSink): void {
  return match ioStream.closeSink(sink: sink) {
    Ok(_) => void,
    Err(_) => void,
  }
}

function abandonReactor(reactor: =Reactor): void {
  return match net.close(reactor: reactor) {
    Ok(_) => void,
    Err(_) => void,
  }
}

/// A ByteSource over a nonblocking stream with a readiness timeout.
function streamSource(stream: =ReadStream, milliseconds: Int): =ByteSource {
  return ioStream.sourceFromStream(
    stream: stream,
    timeout: match streams.waitTimeout(milliseconds: milliseconds) {
      Ok(value) => value,
      Err(error) => fail(message: "waitTimeout: " + error.message),
    },
  )
}

function streamSink(stream: =WriteStream, milliseconds: Int): =ByteSink {
  return ioStream.sinkFromStream(
    stream: stream,
    timeout: match streams.waitTimeout(milliseconds: milliseconds) {
      Ok(value) => value,
      Err(error) => fail(message: "waitTimeout: " + error.message),
    },
  )
}

function describe(error: StreamIoError): String {
  return inspect(error)
}

/// Varied chunk sizes, including empty chunks and one 200 KiB chunk, cut from
/// `data` front to back. Concatenated, the chunks equal `data`.
function cutChunks(data: Bytes, sizes: List<Int>): List<Bytes> {
  return list.reverse(of: cutFrom(data: data, offset: 0, sizes: sizes, cycle: sizes, acc: []))
}

function cutFrom(
  data: Bytes,
  offset: Int,
  sizes: List<Int>,
  cycle: List<Int>,
  acc: List<Bytes>,
): List<Bytes> {
  let length = bytes.length(of: data)
  if (offset >= length) {
    return acc
  }
  return match sizes {
    [] => cutFrom(data: data, offset: offset, sizes: cycle, cycle: cycle, acc: acc),
    [size, ...rest] => {
      let end = if (plus(left: offset, right: size) > length) {
        produce length
      } else {
        produce plus(left: offset, right: size)
      }
      produce cutFrom(
        data: data,
        offset: end,
        sizes: rest,
        cycle: cycle,
        acc: list.prepend(item: bytes.slice(of: data, from: offset, to: end), onto: acc),
      )
    },
  }
}

let chunkSizes: List<Int> = [0, 1, 17, 0, 4096, 1500, 3, 900, 0, 777, 2, 5, 64, 128, 333, 0, 204800]

// IoBuffer reuse over files: 10,000+ reads through one allocation

type =FileRelay =
  | FileRelayed(input: =ReadFile, output: =WriteFile, buffer: =IoBuffer, reads: Int)
  | FileRelayFailed(input: =ReadFile, output: =WriteFile, buffer: =IoBuffer, message: String)

function relayFile(
  input: =ReadFile,
  output: =WriteFile,
  buffer: =IoBuffer,
  chunkSize: Int,
  reads: Int,
): =FileRelay {
  return match fs.readInto(file: input, buffer: buffer, maximumBytes: chunkSize) {
    FileBufferEnd(=nextInput, =nextBuffer) => FileRelayed(
      input: nextInput,
      output: output,
      buffer: nextBuffer,
      reads: reads,
    ),
    FileBufferFailed(=nextInput, =nextBuffer, error) => FileRelayFailed(
      input: nextInput,
      output: output,
      buffer: nextBuffer,
      message: "readInto: " + error.message,
    ),
    FileBufferData(=nextInput, =nextBuffer, count) => match fs.writeBuffer(
      file: output,
      buffer: nextBuffer,
      from: 0,
      to: count,
    ) {
      FileBufferWritten(=nextOutput, =afterWrite, written) => if (written != count || count > chunkSize) {
        produce FileRelayFailed(
          input: nextInput,
          output: nextOutput,
          buffer: afterWrite,
          message: "writeBuffer wrote " + inspect(written) + " of " + inspect(count),
        )
      } else {
        produce relayFile(
          input: nextInput,
          output: nextOutput,
          buffer: afterWrite,
          chunkSize: chunkSize,
          reads: plus(left: reads, right: 1),
        )
      },
      FileBufferWriteFailed(=nextOutput, =afterWrite, _, error) => FileRelayFailed(
        input: nextInput,
        output: nextOutput,
        buffer: afterWrite,
        message: "writeBuffer: " + error.message,
      ),
    },
  }
}

function fileBufferReuse(root: String): Outcome {
  let data = patterned(length: 3145851)
  let source = root + "/source.bin"
  let target = root + "/target.bin"
  return match writeFixture(at: source, contents: data) {
    Fail(message) => Fail(message: message),
    Pass(_) => match ioBuffer.create(capacity: 300) {
      Err(error) => Fail(message: "create: " + error.message),
      Ok(=buffer) => match fs.openRead(path: pathOf(value: source)) {
        Err(error) => {
          ioBuffer.release(buffer: buffer)
          produce Fail(message: "openRead: " + error.message)
        },
        Ok(=input) => match fs.createWrite(path: pathOf(value: target)) {
          Err(error) => {
            ioBuffer.release(buffer: buffer)
            closeRead(file: input)
            produce Fail(message: "createWrite: " + error.message)
          },
          Ok(=output) => finishFileRelay(
            relay: relayFile(
              input: input,
              output: output,
              buffer: buffer,
              chunkSize: 300,
              reads: 0,
            ),
            target: target,
            data: data,
          ),
        },
      },
    },
  }
}

function finishFileRelay(relay: =FileRelay, target: String, data: Bytes): Outcome {
  return match relay {
    FileRelayFailed(=input, =output, =buffer, message) => {
      ioBuffer.release(buffer: buffer)
      closeRead(file: input)
      closeWrite(file: output)
      produce Fail(message: message)
    },
    FileRelayed(=input, =output, =buffer, reads) => {
      ioBuffer.release(buffer: buffer)
      closeRead(file: input)
      produce match fs.close(file: output) {
        Err(error) => Fail(message: "close output: " + error.message),
        Ok(_) => all(outcomes: [
          expect(holds: reads >= 10000 ? Holds : Broken, label: "10,000+ readInto calls (" + inspect(reads) + ")"),
          sameFile(label: "3 MiB file relayed through one 300-byte IoBuffer", at: target, expected: data),
        ]),
      }
    },
  }
}

// IoBuffer contracts: bounds, short reads, EOF, copyOut

type ReadExpectation =
  | ExpectData(count: Int)
  | ExpectEnd
  | ExpectInvalid

type =FileProbe = FileProbe(
  file: =ReadFile,
  buffer: =IoBuffer,
  failures: List<String>,
  copies: List<Bytes>,
)

function probeRead(probe: =FileProbe, maximumBytes: Int, expected: ReadExpectation): =FileProbe {
  let FileProbe(=file, =buffer, failures, copies) = probe
  let label = "readInto(" + inspect(maximumBytes) + ") expected " + inspect(expected)
  return match fs.readInto(file: file, buffer: buffer, maximumBytes: maximumBytes) {
    FileBufferData(=next, =afterRead, count) => match expected {
      ExpectData(wanted) => if (count == wanted) {
        produce probeCopy(
          probe: FileProbe(file: next, buffer: afterRead, failures: failures, copies: copies),
          length: count,
        )
      } else {
        produce FileProbe(
          file: next,
          buffer: afterRead,
          failures: list.prepend(item: label + ", read " + inspect(count), onto: failures),
          copies: copies,
        )
      },
      _ => FileProbe(
        file: next,
        buffer: afterRead,
        failures: list.prepend(item: label + ", read " + inspect(count), onto: failures),
        copies: copies,
      ),
    },
    FileBufferEnd(=next, =afterRead) => FileProbe(
      file: next,
      buffer: afterRead,
      failures: match expected {
        ExpectEnd => failures,
        _ => list.prepend(item: label + ", got EOF", onto: failures),
      },
      copies: copies,
    ),
    FileBufferFailed(=next, =afterRead, error) => FileProbe(
      file: next,
      buffer: afterRead,
      failures: match expected {
        ExpectInvalid => note(failures: failures, outcome: expectInvalid(error: error, label: label)),
        _ => list.prepend(item: label + ", failed: " + error.message, onto: failures),
      },
      copies: copies,
    ),
  }
}

function probeCopy(probe: =FileProbe, length: Int): =FileProbe {
  let FileProbe(=file, =buffer, failures, copies) = probe
  return match ioBuffer.copyOut(buffer: buffer, length: length) {
    CopiedOut(=next, contents) => FileProbe(
      file: file,
      buffer: next,
      failures: failures,
      copies: list.prepend(item: contents, onto: copies),
    ),
    CopyOutFailed(=next, error) => FileProbe(
      file: file,
      buffer: next,
      failures: list.prepend(item: "copyOut(" + inspect(length) + "): " + error.message, onto: failures),
      copies: copies,
    ),
  }
}

function probeCopyRejected(probe: =FileProbe, length: Int): =FileProbe {
  let FileProbe(=file, =buffer, failures, copies) = probe
  return match ioBuffer.copyOut(buffer: buffer, length: length) {
    CopiedOut(=next, _) => FileProbe(
      file: file,
      buffer: next,
      failures: list.prepend(item: "copyOut(" + inspect(length) + ") was accepted", onto: failures),
      copies: copies,
    ),
    CopyOutFailed(=next, error) => FileProbe(
      file: file,
      buffer: next,
      failures: note(
        failures: failures,
        outcome: expectInvalid(error: error, label: "copyOut(" + inspect(length) + ")"),
      ),
      copies: copies,
    ),
  }
}

function rejectsCapacity(capacity: Int): Outcome {
  return match ioBuffer.create(capacity: capacity) {
    Ok(=unexpected) => {
      ioBuffer.release(buffer: unexpected)
      produce Fail(message: "create(" + inspect(capacity) + ") was accepted")
    },
    Err(error) => expectInvalid(error: error, label: "create(" + inspect(capacity) + ")"),
  }
}

function fileBufferContracts(root: String): Outcome {
  let data = patterned(length: 5000)
  let source = root + "/short.bin"
  let empty = root + "/empty.bin"
  let fixtures = all(outcomes: [
    writeFixture(at: source, contents: data),
    writeFixture(at: empty, contents: bytes.empty),
    rejectsCapacity(capacity: 0),
    rejectsCapacity(capacity: 67108865),
  ])
  return match fixtures {
    Fail(message) => Fail(message: message),
    Pass(_) => match ioBuffer.create(capacity: 65536) {
      Err(error) => Fail(message: "create: " + error.message),
      Ok(=buffer) => fileBufferProbes(
        observed: ioBuffer.capacity(buffer: buffer),
        source: source,
        empty: empty,
        data: data,
      ),
    },
  }
}

function fileBufferProbes(observed: =BufferCapacity, source: String, empty: String, data: Bytes): Outcome {
  let BufferCapacity(=sized, capacity) = observed
  return match fs.openRead(path: pathOf(value: source)) {
          Err(error) => {
            ioBuffer.release(buffer: sized)
            produce Fail(message: "openRead: " + error.message)
          },
          Ok(=input) => {
            let =probe = FileProbe(
              file: input,
              buffer: sized,
              failures: if (capacity == 65536) { produce [] } else { produce ["capacity observation"] },
              copies: [],
            )
            let =checked = probeRead(probe: probe, maximumBytes: 0, expected: ExpectInvalid)
            let =checkedLarge = probeRead(probe: checked, maximumBytes: 65537, expected: ExpectInvalid)
            let =shortRead = probeRead(probe: checkedLarge, maximumBytes: 1000, expected: ExpectData(count: 1000))
            let =restRead = probeRead(probe: shortRead, maximumBytes: 65536, expected: ExpectData(count: 4000))
            let =atEnd = probeRead(probe: restRead, maximumBytes: 65536, expected: ExpectEnd)
            let =negative = probeCopyRejected(probe: atEnd, length: -1)
            let =oversized = probeCopyRejected(probe: negative, length: 65537)
            let =emptyCopy = probeCopy(probe: oversized, length: 0)
            let FileProbe(=file, =finalBuffer, failures, copies) = emptyCopy
            closeRead(file: file)
            produce match fs.openRead(path: pathOf(value: empty)) {
              Err(error) => {
                ioBuffer.release(buffer: finalBuffer)
                produce Fail(message: "openRead empty: " + error.message)
              },
              Ok(=emptyInput) => {
                let FileProbe(=emptyFile, =lastBuffer, allFailures, _) = probeRead(
                  probe: FileProbe(file: emptyInput, buffer: finalBuffer, failures: failures, copies: []),
                  maximumBytes: 4096,
                  expected: ExpectEnd,
                )
                ioBuffer.release(buffer: lastBuffer)
                closeRead(file: emptyFile)
                produce match verdict(failures: allFailures, summary: "") {
                  Fail(message) => Fail(message: message),
                  Pass(_) => match copies {
                    [emptyBytes, rest, first] => all(outcomes: [
                      expect(holds: bytes.length(of: emptyBytes) == 0 ? Holds : Broken, label: "copyOut(0) is empty"),
                      sameBytes(
                        label: "1000-byte short read + 4000-byte rest + EOF + bounds",
                        actual: bytes.concat(left: first, right: rest),
                        expected: data,
                      ),
                    ]),
                    _ => Fail(message: "expected three copies, got " + inspect(copies)),
                  },
                }
              },
            }
          },
  }
}

// Pipes: stream.writeChunks (writev) + stream.readInto into one buffer

type =PipePump = PipePump(
  read: =ReadStream,
  write: =WriteStream,
  buffer: =IoBuffer,
  pending: List<Bytes>,
  received: List<Bytes>,
  reads: Int,
  writes: Int,
  rounds: Int,
  failures: List<String>,
)

type DrainEnd =
  | StreamEnded
  | StreamOpen

type =Drain =
  | Drained(read: =ReadStream, buffer: =IoBuffer, received: List<Bytes>, reads: Int, ended: DrainEnd)
  | DrainFailed(read: =ReadStream, buffer: =IoBuffer, received: List<Bytes>, reads: Int, message: String)

function drainPipe(
  read: =ReadStream,
  buffer: =IoBuffer,
  received: List<Bytes>,
  reads: Int,
  capacity: Int,
): =Drain {
  return match streams.readInto(stream: read, buffer: buffer, maximumBytes: capacity) {
    StreamBufferWouldBlock(=next, =afterRead) => Drained(
      read: next,
      buffer: afterRead,
      received: received,
      reads: reads,
      ended: StreamOpen,
    ),
    StreamBufferEnd(=next, =afterRead) => Drained(
      read: next,
      buffer: afterRead,
      received: received,
      reads: reads,
      ended: StreamEnded,
    ),
    StreamBufferFailed(=next, =afterRead, error) => DrainFailed(
      read: next,
      buffer: afterRead,
      received: received,
      reads: reads,
      message: "readInto: " + error.message,
    ),
    StreamBufferData(=next, =afterRead, count) => match ioBuffer.copyOut(buffer: afterRead, length: count) {
      CopyOutFailed(=afterCopy, error) => DrainFailed(
        read: next,
        buffer: afterCopy,
        received: received,
        reads: reads,
        message: "copyOut: " + error.message,
      ),
      CopiedOut(=afterCopy, contents) => drainPipe(
        read: next,
        buffer: afterCopy,
        received: list.prepend(item: contents, onto: received),
        reads: plus(left: reads, right: 1),
        capacity: capacity,
      ),
    },
  }
}

function pumpPipe(pump: =PipePump): =PipePump {
  let PipePump(=read, =write, =buffer, pending, received, reads, writes, rounds, failures) = pump
  if (ioBuffer.chunksLength(chunks: pending) == 0 || rounds > 100000) {
    return PipePump(
      read: read,
      write: write,
      buffer: buffer,
      pending: pending,
      received: received,
      reads: reads,
      writes: writes,
      rounds: rounds,
      failures: if (rounds > 100000) {
        produce list.prepend(item: "pipe pump did not finish", onto: failures)
      } else {
        produce failures
      },
    )
  }
  let WriteRound(=afterWrite, remaining, writeFailure) = match streams.writeChunks(
    stream: write,
    chunks: pending,
  ) {
    StreamWriteProgress(=next, count) => WriteRound(
      stream: next,
      pending: ioBuffer.advanceChunks(chunks: pending, count: count),
      failure: None,
    ),
    StreamWriteWouldBlock(=next) => WriteRound(stream: next, pending: pending, failure: None),
    StreamWriteFailed(=next, error) => WriteRound(
      stream: next,
      pending: pending,
      failure: Some("writeChunks: " + error.message),
    ),
  }
  return match writeFailure {
    Some(message) => PipePump(
      read: read,
      write: afterWrite,
      buffer: buffer,
      pending: [],
      received: received,
      reads: reads,
      writes: plus(left: writes, right: 1),
      rounds: rounds,
      failures: list.prepend(item: message, onto: failures),
    ),
    None => match drainPipe(read: read, buffer: buffer, received: received, reads: reads, capacity: 2048) {
      Drained(=afterRead, =afterBuffer, nextReceived, nextReads, _) => pumpPipe(pump: PipePump(
        read: afterRead,
        write: afterWrite,
        buffer: afterBuffer,
        pending: remaining,
        received: nextReceived,
        reads: nextReads,
        writes: plus(left: writes, right: 1),
        rounds: plus(left: rounds, right: 1),
        failures: failures,
      )),
      DrainFailed(=afterRead, =afterBuffer, nextReceived, nextReads, message) => PipePump(
        read: afterRead,
        write: afterWrite,
        buffer: afterBuffer,
        pending: [],
        received: nextReceived,
        reads: nextReads,
        writes: plus(left: writes, right: 1),
        rounds: rounds,
        failures: list.prepend(item: message, onto: failures),
      ),
    },
  }
}

type =WriteRound = WriteRound(stream: =WriteStream, pending: List<Bytes>, failure: Option<String>)

/// After the writer is closed, every remaining byte is readable and EOF follows.
function drainToEnd(
  read: =ReadStream,
  buffer: =IoBuffer,
  received: List<Bytes>,
  reads: Int,
  capacity: Int,
): =Drain {
  return match drainPipe(read: read, buffer: buffer, received: received, reads: reads, capacity: capacity) {
    Drained(=next, =afterBuffer, nextReceived, nextReads, ended) => if (ended == StreamEnded) {
      produce Drained(read: next, buffer: afterBuffer, received: nextReceived, reads: nextReads, ended: StreamEnded)
    } else {
      produce DrainFailed(
        read: next,
        buffer: afterBuffer,
        received: nextReceived,
        reads: nextReads,
        message: "closed pipe reported EAGAIN before EOF",
      )
    },
    DrainFailed(=next, =afterBuffer, nextReceived, nextReads, message) => DrainFailed(
      read: next,
      buffer: afterBuffer,
      received: nextReceived,
      reads: nextReads,
      message: message,
    ),
  }
}

function emptyWritesOnPipe(write: =WriteStream): =WriteRound {
  return match streams.writeChunks(stream: write, chunks: []) {
    StreamWriteProgress(=next, 0) => match streams.writeChunks(
      stream: next,
      chunks: [bytes.empty, bytes.empty],
    ) {
      StreamWriteProgress(=afterEmpty, 0) => WriteRound(stream: afterEmpty, pending: [], failure: None),
      StreamWriteProgress(=afterEmpty, _) => WriteRound(
        stream: afterEmpty,
        pending: [],
        failure: Some("all-empty writeChunks wrote bytes"),
      ),
      StreamWriteWouldBlock(=afterEmpty) => WriteRound(
        stream: afterEmpty,
        pending: [],
        failure: Some("all-empty writeChunks blocked"),
      ),
      StreamWriteFailed(=afterEmpty, error) => WriteRound(
        stream: afterEmpty,
        pending: [],
        failure: Some("all-empty writeChunks: " + error.message),
      ),
    },
    StreamWriteProgress(=next, _) => WriteRound(stream: next, pending: [], failure: Some("empty writeChunks wrote bytes")),
    StreamWriteWouldBlock(=next) => WriteRound(stream: next, pending: [], failure: Some("empty writeChunks blocked")),
    StreamWriteFailed(=next, error) => WriteRound(
      stream: next,
      pending: [],
      failure: Some("empty writeChunks: " + error.message),
    ),
  }
}

function pipeWritevReadInto(): Outcome {
  let data = patterned(length: 1048576)
  let chunks = cutChunks(data: data, sizes: chunkSizes)
  return match streams.pipe(unused: 0) {
    Err(error) => Fail(message: "pipe: " + error.message),
    Ok(Pipe(read: =read, write: =write)) => match ioBuffer.create(capacity: 2048) {
      Err(error) => {
        closeReadStream(stream: read)
        closeWriteStream(stream: write)
        produce Fail(message: "create: " + error.message)
      },
      Ok(=buffer) => {
        let WriteRound(=checkedWrite, _, emptyFailure) = emptyWritesOnPipe(write: write)
        let PipePump(=afterRead, =afterWrite, =afterBuffer, _, received, reads, writes, _, failures) = pumpPipe(
          pump: PipePump(
            read: read,
            write: checkedWrite,
            buffer: buffer,
            pending: chunks,
            received: [],
            reads: 0,
            writes: 0,
            rounds: 0,
            failures: match emptyFailure {
              None => [],
              Some(message) => [message],
            },
          ),
        )
        closeWriteStream(stream: afterWrite)
        produce match drainToEnd(read: afterRead, buffer: afterBuffer, received: received, reads: reads, capacity: 2048) {
          DrainFailed(=finalRead, =finalBuffer, _, _, message) => {
            ioBuffer.release(buffer: finalBuffer)
            closeReadStream(stream: finalRead)
            produce Fail(message: message)
          },
          Drained(=finalRead, =finalBuffer, allReceived, allReads, _) => {
            ioBuffer.release(buffer: finalBuffer)
            closeReadStream(stream: finalRead)
            produce match verdict(failures: failures, summary: "") {
              Fail(message) => Fail(message: message),
              Pass(_) => all(outcomes: [
                expect(holds: allReads >= 500 ? Holds : Broken, label: inspect(allReads) + " readInto calls into one 2 KiB buffer"),
                expect(
                  holds: countChunks(chunks: chunks, count: 0) > 64 ? Holds : Broken,
                  label: "more than 64 chunks (IOV_MAX batching) over " + inspect(writes) + " writeChunks calls",
                ),
                sameBytes(label: "1 MiB of mixed chunks through a pipe", actual: joined(reversed: allReceived), expected: data),
              ]),
            }
          },
        }
      },
    },
  }
}

function countChunks(chunks: List<Bytes>, count: Int): Int {
  return match chunks {
    [] => count,
    [_, ...rest] => countChunks(chunks: rest, count: plus(left: count, right: 1)),
  }
}

// stream.writeBuffer: echo a pipe's bytes back through the same IoBuffer

type =Echo = Echo(read: =ReadStream, write: =WriteStream, buffer: =IoBuffer, failures: List<String>)

function echoThroughBuffer(echo: =Echo, payload: Bytes): =Echo {
  let Echo(=read, =write, =buffer, failures) = echo
  return match streams.write(stream: write, contents: payload) {
    StreamWriteProgress(=afterWrite, count) => match streams.readInto(stream: read, buffer: buffer, maximumBytes: 64) {
      StreamBufferData(=afterRead, =filled, got) => match streams.writeBuffer(stream: afterWrite, buffer: filled, from: 2, to: got) {
        StreamBufferWritten(=echoed, =afterEcho, written) => Echo(
          read: afterRead,
          write: echoed,
          buffer: afterEcho,
          failures: if (count == bytes.length(of: payload) && got == count && written == minus(left: got, right: 2)) {
            produce failures
          } else {
            produce list.prepend(item: "echo counts " + inspect([count, got, written]), onto: failures)
          },
        ),
        StreamBufferWriteWouldBlock(=echoed, =afterEcho) => Echo(
          read: afterRead,
          write: echoed,
          buffer: afterEcho,
          failures: list.prepend(item: "writeBuffer blocked", onto: failures),
        ),
        StreamBufferWriteFailed(=echoed, =afterEcho, error) => Echo(
          read: afterRead,
          write: echoed,
          buffer: afterEcho,
          failures: list.prepend(item: "writeBuffer: " + error.message, onto: failures),
        ),
      },
      StreamBufferEnd(=afterRead, =filled) => Echo(read: afterRead, write: afterWrite, buffer: filled, failures: list.prepend(item: "unexpected EOF", onto: failures)),
      StreamBufferWouldBlock(=afterRead, =filled) => Echo(read: afterRead, write: afterWrite, buffer: filled, failures: list.prepend(item: "readInto blocked", onto: failures)),
      StreamBufferFailed(=afterRead, =filled, error) => Echo(read: afterRead, write: afterWrite, buffer: filled, failures: list.prepend(item: error.message, onto: failures)),
    },
    StreamWriteWouldBlock(=afterWrite) => Echo(read: read, write: afterWrite, buffer: buffer, failures: list.prepend(item: "write blocked", onto: failures)),
    StreamWriteFailed(=afterWrite, error) => Echo(read: read, write: afterWrite, buffer: buffer, failures: list.prepend(item: error.message, onto: failures)),
  }
}

function rejectRange(echo: =Echo, from: Int, to: Int): =Echo {
  let Echo(=read, =write, =buffer, failures) = echo
  let label = "writeBuffer(" + inspect(from) + ", " + inspect(to) + ")"
  return match streams.writeBuffer(stream: write, buffer: buffer, from: from, to: to) {
    StreamBufferWriteFailed(=next, =after, error) => Echo(
      read: read,
      write: next,
      buffer: after,
      failures: note(failures: failures, outcome: expectInvalid(error: error, label: label)),
    ),
    StreamBufferWritten(=next, =after, _) => Echo(read: read, write: next, buffer: after, failures: list.prepend(item: label + " accepted", onto: failures)),
    StreamBufferWriteWouldBlock(=next, =after) => Echo(read: read, write: next, buffer: after, failures: list.prepend(item: label + " blocked", onto: failures)),
  }
}

function pipeWriteBuffer(): Outcome {
  let payload = bytes.fromUtf8(of: "0123456789abcdef")
  return match streams.pipe(unused: 0) {
    Err(error) => Fail(message: "pipe: " + error.message),
    Ok(Pipe(read: =read, write: =write)) => match ioBuffer.create(capacity: 64) {
      Err(error) => {
        closeReadStream(stream: read)
        closeWriteStream(stream: write)
        produce Fail(message: "create: " + error.message)
      },
      Ok(=buffer) => {
        let =echoed = echoThroughBuffer(echo: Echo(read: read, write: write, buffer: buffer, failures: []), payload: payload)
        let =negative = rejectRange(echo: echoed, from: -1, to: 4)
        let =emptyRange = rejectRange(echo: negative, from: 4, to: 4)
        let Echo(=finalRead, =finalWrite, =finalBuffer, failures) = rejectRange(echo: emptyRange, from: 0, to: 65)
        ioBuffer.release(buffer: finalBuffer)
        closeWriteStream(stream: finalWrite)
        produce match ioStream.collect(from: streamSource(stream: finalRead, milliseconds: 1000), chunkSize: 64, maximumBytes: 64) {
          Err(error) => Fail(message: "collect: " + describe(error: error)),
          Ok(echoedBytes) => match verdict(failures: failures, summary: "") {
            Fail(message) => Fail(message: message),
            Pass(_) => sameBytes(
              label: "stream.writeBuffer echoes an IoBuffer range; invalid ranges rejected",
              actual: echoedBytes,
              expected: bytes.slice(of: payload, from: 2, to: 16),
            ),
          },
        }
      },
    },
  }
}

// Files: fs.writeChunks (writev) with empty and >128 KiB chunks

function fileWriteChunks(root: String): Outcome {
  let data = patterned(length: 1500000)
  let chunks = cutChunks(data: data, sizes: chunkSizes)
  let target = root + "/chunks.bin"
  return match fs.createWrite(path: pathOf(value: target)) {
    Err(error) => Fail(message: "createWrite: " + error.message),
    Ok(=file) => match fs.writeChunks(file: file, chunks: []) {
      WriteFailed(=afterEmpty, _, error) => {
        closeWrite(file: afterEmpty)
        produce Fail(message: "empty writeChunks: " + error.message)
      },
      WriteComplete(=afterEmpty, emptyCount) => match fs.writeChunks(file: afterEmpty, chunks: chunks) {
        WriteFailed(=afterChunks, written, error) => {
          closeWrite(file: afterChunks)
          produce Fail(message: "writeChunks after " + inspect(written) + ": " + error.message)
        },
        WriteComplete(=afterChunks, written) => match fs.close(file: afterChunks) {
          Err(error) => Fail(message: "close: " + error.message),
          Ok(_) => all(outcomes: [
            expect(holds: emptyCount == 0 ? Holds : Broken, label: "fs.writeChunks([]) writes 0 bytes"),
            expect(holds: written == 1500000 ? Holds : Broken, label: "fs.writeChunks reported " + inspect(written) + " bytes"),
            sameFile(label: "fs.writeChunks of mixed chunks", at: target, expected: data),
          ]),
        },
      },
    },
  }
}

// Loopback TCP: net.writePair (2-iovec writev), head + 4 MiB body

type =NetPump = NetPump(
  reactor: =Reactor,
  pending: List<Bytes>,
  received: List<Bytes>,
  receivedBytes: Int,
  pairCalls: Int,
  partials: Int,
  rounds: Int,
  failures: List<String>,
)

type =NetRead = NetRead(reactor: =Reactor, received: List<Bytes>, receivedBytes: Int, failure: Option<String>)

function drainSocket(
  reactor: =Reactor,
  server: Connection,
  received: List<Bytes>,
  receivedBytes: Int,
): =NetRead {
  return match net.read(reactor: reactor, connection: server, maximumBytes: 262144) {
    ReadData(=next, contents) => drainSocket(
      reactor: next,
      server: server,
      received: list.prepend(item: contents, onto: received),
      receivedBytes: plus(left: receivedBytes, right: bytes.length(of: contents)),
    ),
    ReadWouldBlock(=next) => NetRead(reactor: next, received: received, receivedBytes: receivedBytes, failure: None),
    ReadEnd(=next) => NetRead(
      reactor: next,
      received: received,
      receivedBytes: receivedBytes,
      failure: Some("server saw EOF early"),
    ),
    ReadFailed(=next, error) => NetRead(
      reactor: next,
      received: received,
      receivedBytes: receivedBytes,
      failure: Some("net.read: " + error.message),
    ),
  }
}

type =NetWrite = NetWrite(reactor: =Reactor, pending: List<Bytes>, written: Int, failure: Option<String>)

function writePending(reactor: =Reactor, client: Connection, pending: List<Bytes>): =NetWrite {
  let head = match pending {
    [first, ..._] => first,
    [] => bytes.empty,
  }
  let body = match pending {
    [_, second, ..._] => second,
    _ => bytes.empty,
  }
  return match net.writePair(reactor: reactor, connection: client, head: head, body: body) {
    WriteProgress(=next, count) => NetWrite(
      reactor: next,
      pending: ioBuffer.advanceChunks(chunks: pending, count: count),
      written: count,
      failure: None,
    ),
    WriteWouldBlock(=next) => NetWrite(reactor: next, pending: pending, written: 0, failure: None),
    WriteFailed(=next, error) => NetWrite(
      reactor: next,
      pending: pending,
      written: 0,
      failure: Some("writePair: " + error.message),
    ),
  }
}

function pumpSocket(
  pump: =NetPump,
  client: Connection,
  server: Connection,
  total: Int,
  timeout: WaitTimeout,
): =NetPump {
  let NetPump(=reactor, pending, received, receivedBytes, pairCalls, partials, rounds, failures) = pump
  if (receivedBytes >= total || rounds > 20000) {
    return NetPump(
      reactor: reactor,
      pending: pending,
      received: received,
      receivedBytes: receivedBytes,
      pairCalls: pairCalls,
      partials: partials,
      rounds: rounds,
      failures: if (receivedBytes >= total) {
        produce failures
      } else {
        produce list.prepend(item: "socket pump did not finish", onto: failures)
      },
    )
  }
  let NetWrite(=afterWrite, remaining, written, writeFailure) = if (ioBuffer.chunksLength(chunks: pending) == 0) {
    produce NetWrite(reactor: reactor, pending: pending, written: 0, failure: None)
  } else {
    produce writePending(reactor: reactor, client: client, pending: pending)
  }
  let requested = match pending {
    [first, second, ..._] => plus(left: bytes.length(of: first), right: bytes.length(of: second)),
    [first] => bytes.length(of: first),
    [] => 0,
  }
  let calls = if (ioBuffer.chunksLength(chunks: pending) == 0) { produce pairCalls } else { produce plus(left: pairCalls, right: 1) }
  let partial = if (written > 0 && written < requested) { produce plus(left: partials, right: 1) } else { produce partials }
  return match writeFailure {
    Some(message) => NetPump(
      reactor: afterWrite,
      pending: remaining,
      received: received,
      receivedBytes: total,
      pairCalls: calls,
      partials: partial,
      rounds: rounds,
      failures: list.prepend(item: message, onto: failures),
    ),
    None => continueSocket(
      read: drainSocket(reactor: afterWrite, server: server, received: received, receivedBytes: receivedBytes),
      remaining: remaining,
      written: written,
      receivedBefore: receivedBytes,
      calls: calls,
      partial: partial,
      rounds: rounds,
      failures: failures,
      client: client,
      server: server,
      total: total,
      timeout: timeout,
    ),
  }
}

function continueSocket(
  read: =NetRead,
  remaining: List<Bytes>,
  written: Int,
  receivedBefore: Int,
  calls: Int,
  partial: Int,
  rounds: Int,
  failures: List<String>,
  client: Connection,
  server: Connection,
  total: Int,
  timeout: WaitTimeout,
): =NetPump {
  let NetRead(=afterRead, nextReceived, nextBytes, readFailure) = read
  return match readFailure {
        Some(message) => NetPump(
          reactor: afterRead,
          pending: remaining,
          received: nextReceived,
          receivedBytes: total,
          pairCalls: calls,
          partials: partial,
          rounds: rounds,
          failures: list.prepend(item: message, onto: failures),
        ),
        None => {
          let =rested = if (written == 0 && nextBytes == receivedBefore) {
            produce match net.wait(reactor: afterRead, timeout: timeout) {
              Ready(=next, _) => next,
              WaitTimedOut(=next) => next,
              ReactorWaitFailed(=next, _) => next,
            }
          } else {
            produce afterRead
          }
          produce pumpSocket(
            pump: NetPump(
              reactor: rested,
              pending: remaining,
              received: nextReceived,
              receivedBytes: nextBytes,
              pairCalls: calls,
              partials: partial,
              rounds: plus(left: rounds, right: 1),
              failures: failures,
            ),
            client: client,
            server: server,
            total: total,
            timeout: timeout,
          )
        },
  }
}

type =ClientStep =
  | ClientReady(reactor: =Reactor, connection: Connection)
  | ClientFailed(reactor: =Reactor, message: String)

type =ServerStep =
  | ServerReady(reactor: =Reactor, connection: Connection)
  | ServerFailed(reactor: =Reactor, message: String)

function awaitClient(
  reactor: =Reactor,
  pending: PendingConnection,
  timeout: WaitTimeout,
  remaining: Int,
): =ClientStep {
  if (remaining == 0) {
    return ClientFailed(reactor: reactor, message: "connect timed out")
  }
  return match net.finishConnect(reactor: reactor, connection: pending) {
    Connected(=next, connection) => ClientReady(reactor: next, connection: connection),
    FinishConnectFailed(=next, error) => ClientFailed(reactor: next, message: error.message),
    ConnectStillPending(=next, waiting) => match net.wait(reactor: next, timeout: timeout) {
      Ready(=afterWait, _) => awaitClient(reactor: afterWait, pending: waiting, timeout: timeout, remaining: minus(left: remaining, right: 1)),
      WaitTimedOut(=afterWait) => awaitClient(reactor: afterWait, pending: waiting, timeout: timeout, remaining: minus(left: remaining, right: 1)),
      ReactorWaitFailed(=afterWait, error) => ClientFailed(reactor: afterWait, message: error.message),
    },
  }
}

function awaitServer(
  reactor: =Reactor,
  listener: Listener,
  timeout: WaitTimeout,
  remaining: Int,
): =ServerStep {
  if (remaining == 0) {
    return ServerFailed(reactor: reactor, message: "accept timed out")
  }
  return match net.accept(reactor: reactor, listener: listener) {
    Accepted(=next, connection) => ServerReady(reactor: next, connection: connection),
    AcceptFailed(=next, error) => ServerFailed(reactor: next, message: error.message),
    AcceptWouldBlock(=next) => match net.wait(reactor: next, timeout: timeout) {
      Ready(=afterWait, _) => awaitServer(reactor: afterWait, listener: listener, timeout: timeout, remaining: minus(left: remaining, right: 1)),
      WaitTimedOut(=afterWait) => awaitServer(reactor: afterWait, listener: listener, timeout: timeout, remaining: minus(left: remaining, right: 1)),
      ReactorWaitFailed(=afterWait, error) => ServerFailed(reactor: afterWait, message: error.message),
    },
  }
}

function closeRegistration(reactor: =Reactor, connection: Connection): =Reactor {
  return match net.closeConnection(reactor: reactor, connection: connection) {
    RegistrationClosed(=next) => next,
    RegistrationCloseFailed(=next, _) => next,
  }
}

function closeListenerAndReactor(reactor: =Reactor, listener: Listener): void {
  let =afterListener = match net.closeListener(reactor: reactor, listener: listener) {
    RegistrationClosed(=next) => next,
    RegistrationCloseFailed(=next, _) => next,
  }
  return match net.close(reactor: afterListener) {
    Ok(_) => void,
    Err(error) => fail(message: "closeListenerAndReactor: " + error.message),
  }
}

function failReactor(reactor: =Reactor, message: String): Outcome {
  return match net.close(reactor: reactor) {
    Ok(_) => Fail(message: message),
    Err(error) => Fail(message: message + "; reactor close: " + error.message),
  }
}

function socketWritePair(): Outcome {
  return match net.capacity(maximumRegistrations: 8) {
    Err(error) => Fail(message: error.message),
    Ok(capacity) => match net.bindAddress(host: "127.0.0.1", port: 0) {
      Err(error) => Fail(message: error.message),
      Ok(address) => match net.backlog(maximumPending: 8) {
        Err(error) => Fail(message: error.message),
        Ok(backlog) => match net.waitTimeout(milliseconds: 20) {
          Err(error) => Fail(message: error.message),
          Ok(timeout) => match net.create(capacity: capacity) {
            Err(error) => Fail(message: error.message),
            Ok(=reactor) => match net.listen(reactor: reactor, address: address, backlog: backlog) {
              ListenFailed(=next, error) => failReactor(reactor: next, message: "listen: " + error.message),
              Listening(=next, listener) => match net.localPort(reactor: next, listener: listener) {
                LocalPortFailed(=afterPort, error) => failReactor(reactor: afterPort, message: error.message),
                LocalPort(=afterPort, port) => connectLoopback(
                  reactor: afterPort,
                  listener: listener,
                  timeout: timeout,
                  port: port,
                ),
              },
            },
          },
        },
      },
    },
  }
}

function connectLoopback(reactor: =Reactor, listener: Listener, timeout: WaitTimeout, port: Int): Outcome {
  return match net.remoteAddress(host: "127.0.0.1", port: port) {
    Err(error) => failReactor(reactor: reactor, message: error.message),
    Ok(remote) => match net.connect(reactor: reactor, address: remote) {
      ConnectFailed(=next, error) => failReactor(reactor: next, message: "connect: " + error.message),
      ConnectedImmediately(=next, client) => acceptLoopback(reactor: next, listener: listener, client: client, timeout: timeout),
      Connecting(=next, pending) => match awaitClient(reactor: next, pending: pending, timeout: timeout, remaining: 200) {
        ClientFailed(=afterClient, message) => failReactor(reactor: afterClient, message: message),
        ClientReady(=afterClient, client) => acceptLoopback(
          reactor: afterClient,
          listener: listener,
          client: client,
          timeout: timeout,
        ),
      },
    },
  }
}

function acceptLoopback(reactor: =Reactor, listener: Listener, client: Connection, timeout: WaitTimeout): Outcome {
  return match awaitServer(reactor: reactor, listener: listener, timeout: timeout, remaining: 200) {
    ServerFailed(=next, message) => failReactor(reactor: next, message: message),
    ServerReady(=next, server) => {
      let head = bytes.fromUtf8(of: "HTTP/1.1 200 OK\ncontent-type: application/octet-stream\ncontent-length: 4194304\n\n")
      let body = patterned(length: 4194304)
      let total = plus(left: bytes.length(of: head), right: bytes.length(of: body))
      // An empty pair is a zero-byte progress, never an error.
      let NetWrite(=afterEmpty, _, emptyWritten, emptyFailure) = writePending(
        reactor: next,
        client: client,
        pending: [bytes.empty, bytes.empty],
      )
      let NetPump(=afterPump, _, received, receivedBytes, pairCalls, partials, _, failures) = pumpSocket(
        pump: NetPump(
          reactor: afterEmpty,
          pending: [head, body],
          received: [],
          receivedBytes: 0,
          pairCalls: 0,
          partials: 0,
          rounds: 0,
          failures: match emptyFailure {
            None => [],
            Some(message) => [message],
          },
        ),
        client: client,
        server: server,
        total: total,
        timeout: timeout,
      )
      let =afterClient = closeRegistration(reactor: afterPump, connection: client)
      let =afterServer = closeRegistration(reactor: afterClient, connection: server)
      closeListenerAndReactor(reactor: afterServer, listener: listener)
      produce match verdict(failures: failures, summary: "") {
        Fail(message) => Fail(message: message),
        Pass(_) => all(outcomes: [
          expect(holds: emptyWritten == 0 ? Holds : Broken, label: "empty writePair wrote 0 bytes"),
          expect(holds: receivedBytes == total ? Holds : Broken, label: "received " + inspect(receivedBytes) + " bytes"),
          sameBytes(
            label: "net.writePair head + 4 MiB body over loopback in " + inspect(pairCalls)
              + " calls (" + inspect(partials) + " partial)",
            actual: joined(reversed: received),
            expected: bytes.concat(left: head, right: body),
          ),
        ]),
      }
    },
  }
}

// fs.sendFile: multi-megabyte zero-copy transfer into a pipe, plus bounds

type =SendPump = SendPump(
  input: =ReadFile,
  read: =ReadStream,
  write: =WriteStream,
  buffer: =IoBuffer,
  sent: Int,
  calls: Int,
  received: List<Bytes>,
  reads: Int,
  rounds: Int,
  failures: List<String>,
)

function pumpSendFile(pump: =SendPump, total: Int): =SendPump {
  let SendPump(=input, =read, =write, =buffer, sent, calls, received, reads, rounds, failures) = pump
  if (sent >= total || rounds > 100000) {
    return SendPump(
      input: input,
      read: read,
      write: write,
      buffer: buffer,
      sent: sent,
      calls: calls,
      received: received,
      reads: reads,
      rounds: rounds,
      failures: if (sent >= total) {
        produce failures
      } else {
        produce list.prepend(item: "sendFile pump did not finish", onto: failures)
      },
    )
  }
  let SendRound(=afterInput, =afterWrite, moved, failure) = match fs.sendFile(
    from: input,
    to: write,
    offset: None,
    count: minus(left: total, right: sent),
  ) {
    SendFileProgress(=from, =to, count) => SendRound(from: from, to: to, moved: count, failure: None),
    SendFileWouldBlock(=from, =to) => SendRound(from: from, to: to, moved: 0, failure: None),
    SendFileEnd(=from, =to) => SendRound(from: from, to: to, moved: 0, failure: Some("premature SendFileEnd")),
    SendFileFailed(=from, =to, error) => SendRound(from: from, to: to, moved: 0, failure: Some("sendFile: " + error.message)),
  }
  return match failure {
    Some(message) => SendPump(
      input: afterInput,
      read: read,
      write: afterWrite,
      buffer: buffer,
      sent: total,
      calls: plus(left: calls, right: 1),
      received: received,
      reads: reads,
      rounds: rounds,
      failures: list.prepend(item: message, onto: failures),
    ),
    None => match drainPipe(read: read, buffer: buffer, received: received, reads: reads, capacity: 65536) {
      Drained(=afterRead, =afterBuffer, nextReceived, nextReads, _) => pumpSendFile(
        pump: SendPump(
          input: afterInput,
          read: afterRead,
          write: afterWrite,
          buffer: afterBuffer,
          sent: plus(left: sent, right: moved),
          calls: plus(left: calls, right: 1),
          received: nextReceived,
          reads: nextReads,
          rounds: plus(left: rounds, right: 1),
          failures: failures,
        ),
        total: total,
      ),
      DrainFailed(=afterRead, =afterBuffer, nextReceived, nextReads, message) => SendPump(
        input: afterInput,
        read: afterRead,
        write: afterWrite,
        buffer: afterBuffer,
        sent: total,
        calls: plus(left: calls, right: 1),
        received: nextReceived,
        reads: nextReads,
        rounds: rounds,
        failures: list.prepend(item: message, onto: failures),
      ),
    },
  }
}

type =SendRound = SendRound(from: =ReadFile, to: =WriteStream, moved: Int, failure: Option<String>)

function sendFileToPipe(root: String): Outcome {
  let data = patterned(length: 5242887)
  let source = root + "/send.bin"
  return match writeFixture(at: source, contents: data) {
    Fail(message) => Fail(message: message),
    Pass(_) => match fs.openRead(path: pathOf(value: source)) {
      Err(error) => Fail(message: "openRead: " + error.message),
      Ok(=input) => match streams.pipe(unused: 0) {
        Err(error) => {
          closeRead(file: input)
          produce Fail(message: "pipe: " + error.message)
        },
        Ok(Pipe(read: =read, write: =write)) => match ioBuffer.create(capacity: 65536) {
          Err(error) => {
            closeRead(file: input)
            closeReadStream(stream: read)
            closeWriteStream(stream: write)
            produce Fail(message: "create: " + error.message)
          },
          Ok(=buffer) => {
            let SendPump(=afterInput, =afterRead, =afterWrite, =afterBuffer, sent, calls, received, reads, _, failures) = pumpSendFile(
              pump: SendPump(
                input: input,
                read: read,
                write: write,
                buffer: buffer,
                sent: 0,
                calls: 0,
                received: [],
                reads: 0,
                rounds: 0,
                failures: [],
              ),
              total: 5242887,
            )
            // The source is exhausted: one more call reports EOF.
            let SendRound(=endInput, =endWrite, _, endFailure) = match fs.sendFile(
              from: afterInput,
              to: afterWrite,
              offset: None,
              count: 4096,
            ) {
              SendFileEnd(=from, =to) => SendRound(from: from, to: to, moved: 0, failure: None),
              SendFileProgress(=from, =to, count) => SendRound(from: from, to: to, moved: count, failure: Some("sent past EOF")),
              SendFileWouldBlock(=from, =to) => SendRound(from: from, to: to, moved: 0, failure: Some("EOF reported as WouldBlock")),
              SendFileFailed(=from, =to, error) => SendRound(from: from, to: to, moved: 0, failure: Some("EOF sendFile: " + error.message)),
            }
            closeRead(file: endInput)
            closeWriteStream(stream: endWrite)
            produce match drainToEnd(read: afterRead, buffer: afterBuffer, received: received, reads: reads, capacity: 65536) {
              DrainFailed(=finalRead, =finalBuffer, _, _, message) => {
                ioBuffer.release(buffer: finalBuffer)
                closeReadStream(stream: finalRead)
                produce Fail(message: message)
              },
              Drained(=finalRead, =finalBuffer, allReceived, _, _) => {
                ioBuffer.release(buffer: finalBuffer)
                closeReadStream(stream: finalRead)
                produce match verdict(
                  failures: match endFailure {
                    None => failures,
                    Some(message) => list.prepend(item: message, onto: failures),
                  },
                  summary: "",
                ) {
                  Fail(message) => Fail(message: message),
                  Pass(_) => all(outcomes: [
                    expect(holds: sent == 5242887 ? Holds : Broken, label: "sendFile moved " + inspect(sent) + " bytes"),
                    sameBytes(
                      label: "5 MiB sendFile into a pipe over " + inspect(calls) + " calls",
                      actual: joined(reversed: allReceived),
                      expected: data,
                    ),
                  ]),
                }
              },
            }
          },
        },
      },
    },
  }
}

type SendExpectation =
  | ExpectSent(count: Int)
  | ExpectSendEnd
  | ExpectSendInvalid

type =SendProbe = SendProbe(from: =ReadFile, to: =WriteStream, failures: List<String>)

function probeSend(probe: =SendProbe, offset: Option<Int>, count: Int, expected: SendExpectation): =SendProbe {
  let SendProbe(=from, =to, failures) = probe
  let label = "sendFile(" + inspect(offset) + ", " + inspect(count) + ") expected " + inspect(expected)
  return match fs.sendFile(from: from, to: to, offset: offset, count: count) {
    SendFileProgress(=nextFrom, =nextTo, sent) => SendProbe(
      from: nextFrom,
      to: nextTo,
      failures: match expected {
        ExpectSent(wanted) => if (wanted == sent) {
          produce failures
        } else {
          produce list.prepend(item: label + ", sent " + inspect(sent), onto: failures)
        },
        _ => list.prepend(item: label + ", sent " + inspect(sent), onto: failures),
      },
    ),
    SendFileEnd(=nextFrom, =nextTo) => SendProbe(
      from: nextFrom,
      to: nextTo,
      failures: match expected {
        ExpectSendEnd => failures,
        _ => list.prepend(item: label + ", got EOF", onto: failures),
      },
    ),
    SendFileWouldBlock(=nextFrom, =nextTo) => SendProbe(
      from: nextFrom,
      to: nextTo,
      failures: list.prepend(item: label + ", got WouldBlock", onto: failures),
    ),
    SendFileFailed(=nextFrom, =nextTo, error) => SendProbe(
      from: nextFrom,
      to: nextTo,
      failures: match expected {
        ExpectSendInvalid => note(failures: failures, outcome: expectInvalid(error: error, label: label)),
        _ => list.prepend(item: label + ", failed: " + error.message, onto: failures),
      },
    ),
  }
}

function probePosition(probe: =SendProbe, expected: Bytes): =SendProbe {
  let SendProbe(=from, =to, failures) = probe
  return match fs.read(file: from, maximumBytes: bytes.length(of: expected)) {
    ReadChunk(=next, contents) => SendProbe(
      from: next,
      to: to,
      failures: if (contents == expected) {
        produce failures
      } else {
        produce list.prepend(item: "positioned sendFile moved the file position", onto: failures)
      },
    ),
    ReadEnd(=next) => SendProbe(from: next, to: to, failures: list.prepend(item: "unexpected EOF", onto: failures)),
    ReadFailed(=next, error) => SendProbe(from: next, to: to, failures: list.prepend(item: error.message, onto: failures)),
  }
}

function sendFileBounds(root: String): Outcome {
  let data = patterned(length: 2097152)
  let length = bytes.length(of: data)
  let source = root + "/bounds.bin"
  let target = root + "/bounds.out"
  return match writeFixture(at: source, contents: data) {
    Fail(message) => Fail(message: message),
    Pass(_) => match fs.openRead(path: pathOf(value: source)) {
      Err(error) => Fail(message: "openRead: " + error.message),
      Ok(=input) => match fs.createWrite(path: pathOf(value: target)) {
        Err(error) => {
          closeRead(file: input)
          produce Fail(message: "createWrite: " + error.message)
        },
        Ok(=output) => {
          let =start = SendProbe(from: input, to: fs.intoWriteStream(file: output), failures: [])
          let =ranged = probeSend(probe: start, offset: Some(1000), count: 5000, expected: ExpectSent(count: 5000))
          let =unmoved = probePosition(probe: ranged, expected: bytes.slice(of: data, from: 0, to: 10))
          let =clamped = probeSend(
            probe: unmoved,
            offset: Some(minus(left: length, right: 100)),
            count: 5000,
            expected: ExpectSent(count: 100),
          )
          let =atEnd = probeSend(probe: clamped, offset: Some(length), count: 10, expected: ExpectSendEnd)
          let =zero = probeSend(probe: atEnd, offset: None, count: 0, expected: ExpectSendInvalid)
          let =negative = probeSend(probe: zero, offset: Some(-1), count: 10, expected: ExpectSendInvalid)
          let =huge = probeSend(probe: negative, offset: None, count: 2147479553, expected: ExpectSendInvalid)
          let =positioned = probeSend(probe: huge, offset: None, count: 20, expected: ExpectSent(count: 20))
          let SendProbe(=finalInput, =finalOutput, failures) = positioned
          closeRead(file: finalInput)
          closeWriteStream(stream: finalOutput)
          produce match verdict(failures: failures, summary: "") {
            Fail(message) => Fail(message: message),
            Pass(_) => sameFile(
              label: "sendFile offset/count bounds, EOF clamp, position semantics",
              at: target,
              expected: bytes.concatAll(chunks: [
                bytes.slice(of: data, from: 1000, to: 6000),
                bytes.slice(of: data, from: minus(left: length, right: 100), to: length),
                bytes.slice(of: data, from: 10, to: 30),
              ]),
            ),
          }
        },
      },
    },
  }
}

// posix:io/stream: File -> Pipe -> File (10+ MiB), Bytes -> File, folds, limits

/// Strip a `take` wrapper and rewrap the transport it covered.
function untake(source: =ByteSource, milliseconds: Int): =ByteSource {
  return rewrap(released: ioStream.releaseSource(source: source), milliseconds: milliseconds)
}

function rewrap(released: =ReleasedSource, milliseconds: Int): =ByteSource {
  return match released {
    ReleasedFile(=file) => ioStream.sourceFromFile(file: file),
    ReleasedStream(=stream) => streamSource(stream: stream, milliseconds: milliseconds),
    ReleasedTls(=session) => ioStream.sourceFromTls(session: session, timeoutMilliseconds: 1000),
    ReleasedTlsReactor(=reactor) => {
      abandonReactor(reactor: reactor)
      produce ioStream.sourceFromBytes(contents: bytes.empty)
    },
    ReleasedBytes(rest) => ioStream.sourceFromBytes(contents: rest),
    ReleasedPrefixed(pending, =inner) => ioStream.unread(
      source: rewrap(released: inner, milliseconds: milliseconds),
      contents: pending,
    ),
  }
}

type =Relay = Relay(
  fileSource: =ByteSource,
  pipeSink: =ByteSink,
  pipeSource: =ByteSource,
  fileSink: =ByteSink,
  moved: Int,
  rounds: Int,
  failures: List<String>,
)

/// Single-threaded relay: each round copies at most 48 KiB from the file
/// into the pipe, then exactly that many bytes from the pipe into the output.
function relayThroughPipe(relay: =Relay, milliseconds: Int): =Relay {
  let Relay(=fileSource, =pipeSink, =pipeSource, =fileSink, moved, rounds, failures) = relay
  return match ioStream.copy(
    from: ioStream.take(source: fileSource, maximumBytes: 49152),
    to: pipeSink,
    chunkSize: 16384,
    maximumBytes: 49152,
  ) {
    CopyFailed(=from, =to, _, error) => Relay(
      fileSource: from,
      pipeSink: to,
      pipeSource: pipeSource,
      fileSink: fileSink,
      moved: moved,
      rounds: rounds,
      failures: list.prepend(item: "file->pipe: " + describe(error: error), onto: failures),
    ),
    Copied(=from, =to, 0) => Relay(
      fileSource: untake(source: from, milliseconds: milliseconds),
      pipeSink: to,
      pipeSource: pipeSource,
      fileSink: fileSink,
      moved: moved,
      rounds: rounds,
      failures: failures,
    ),
    Copied(=from, =to, count) => match ioStream.copy(
      from: ioStream.take(source: pipeSource, maximumBytes: count),
      to: fileSink,
      chunkSize: 16384,
      maximumBytes: count,
    ) {
      CopyFailed(=pipeFrom, =fileTo, _, error) => Relay(
        fileSource: from,
        pipeSink: to,
        pipeSource: pipeFrom,
        fileSink: fileTo,
        moved: moved,
        rounds: rounds,
        failures: list.prepend(item: "pipe->file: " + describe(error: error), onto: failures),
      ),
      Copied(=pipeFrom, =fileTo, relayed) => relayThroughPipe(
        relay: Relay(
          fileSource: untake(source: from, milliseconds: milliseconds),
          pipeSink: to,
          pipeSource: untake(source: pipeFrom, milliseconds: milliseconds),
          fileSink: fileTo,
          moved: plus(left: moved, right: relayed),
          rounds: plus(left: rounds, right: 1),
          failures: if (relayed == count) {
            produce failures
          } else {
            produce list.prepend(item: "pipe->file relayed " + inspect(relayed) + " of " + inspect(count), onto: failures)
          },
        ),
        milliseconds: milliseconds,
      ),
    },
  }
}

function closeOutcome(result: Result<IoClosed, StreamIoError>, label: String): Outcome {
  return match result {
    Ok(_) => Pass(summary: label),
    Err(error) => Fail(message: label + ": " + describe(error: error)),
  }
}

function copyFilePipeFile(root: String): Outcome {
  let data = patterned(length: 10485893)
  let source = root + "/relay.in"
  let target = root + "/relay.out"
  return match writeFixture(at: source, contents: data) {
    Fail(message) => Fail(message: message),
    Pass(_) => match fs.openRead(path: pathOf(value: source)) {
      Err(error) => Fail(message: "openRead: " + error.message),
      Ok(=input) => match fs.createWrite(path: pathOf(value: target)) {
        Err(error) => {
          closeRead(file: input)
          produce Fail(message: "createWrite: " + error.message)
        },
        Ok(=output) => match streams.pipe(unused: 0) {
          Err(error) => {
            closeRead(file: input)
            closeWrite(file: output)
            produce Fail(message: "pipe: " + error.message)
          },
          Ok(Pipe(read: =read, write: =write)) => {
            let Relay(=fileSource, =pipeSink, =pipeSource, =fileSink, moved, rounds, failures) = relayThroughPipe(
              relay: Relay(
                fileSource: ioStream.sourceFromFile(file: input),
                pipeSink: streamSink(stream: write, milliseconds: 2000),
                pipeSource: streamSource(stream: read, milliseconds: 2000),
                fileSink: ioStream.sinkFromFile(file: output),
                moved: 0,
                rounds: 0,
                failures: [],
              ),
              milliseconds: 2000,
            )
            let closes = all(outcomes: [
              closeOutcome(result: ioStream.closeSource(source: fileSource), label: "close file source"),
              closeOutcome(result: ioStream.closeSink(sink: pipeSink), label: "close pipe sink"),
              closeOutcome(result: ioStream.closeSource(source: pipeSource), label: "close pipe source"),
              closeOutcome(result: ioStream.closeSink(sink: fileSink), label: "close file sink"),
            ])
            produce match verdict(failures: failures, summary: "") {
              Fail(message) => Fail(message: message),
              Pass(_) => all(outcomes: [
                closes,
                expect(holds: moved == 10485893 ? Holds : Broken, label: "relayed " + inspect(moved) + " bytes"),
                sameFile(
                  label: "io_stream.copy File -> Pipe -> File, 10 MiB in " + inspect(rounds) + " bounded rounds",
                  at: target,
                  expected: data,
                ),
              ]),
            }
          },
        },
      },
    },
  }
}

function copyBytesToFile(root: String): Outcome {
  let data = patterned(length: 1048583)
  let target = root + "/from-bytes.bin"
  return match fs.createWrite(path: pathOf(value: target)) {
    Err(error) => Fail(message: "createWrite: " + error.message),
    Ok(=output) => match ioStream.copy(
      from: ioStream.sourceFromBytes(contents: data),
      to: ioStream.sinkFromFile(file: output),
      chunkSize: 65536,
      maximumBytes: 2097152,
    ) {
      CopyFailed(=from, =to, _, error) => {
        abandonSource(source: from)
        abandonSink(sink: to)
        produce Fail(message: "copy: " + describe(error: error))
      },
      Copied(=from, =to, count) => all(outcomes: [
        closeOutcome(result: ioStream.closeSource(source: from), label: "close bytes source"),
        closeOutcome(result: ioStream.closeSink(sink: to), label: "close file sink"),
        expect(holds: count == 1048583 ? Holds : Broken, label: "copied " + inspect(count)),
        sameFile(label: "io_stream.copy Bytes -> File", at: target, expected: data),
      ]),
    },
  }
}

// Streaming checksum (Adler-32) plugged into foldChunks

type Adler = Adler(low: Int, high: Int)

function reduce(value: Int): Int {
  return if (value >= 65521) { produce minus(left: value, right: 65521) } else { produce value }
}

function adlerByte(state: Adler, value: Int): Adler {
  let low = reduce(value: plus(left: state.low, right: value))
  return Adler(low: low, high: reduce(value: plus(left: state.high, right: low)))
}

function adlerOf(state: Adler, chunk: Bytes): Adler {
  return list.fold(
    over: bytes.toIntList(of: chunk),
    from: state,
    with: (accumulated, item) => adlerByte(state: accumulated, value: item),
  )
}

let adlerStart: Adler = Adler(low: 1, high: 0)

function foldOutcome(step: =FoldStep<Adler>, expected: Adler, label: String): Outcome {
  return match step {
    Folded(=from, state, count) => all(outcomes: [
      closeOutcome(result: ioStream.closeSource(source: from), label: "close " + label),
      expect(holds: state == expected ? Holds : Broken, label: label + " Adler-32 over " + inspect(count) + " bytes"),
    ]),
    FoldFailed(=from, _, error) => {
      abandonSource(source: from)
      produce Fail(message: label + ": " + describe(error: error))
    },
  }
}

function foldSources(root: String): Outcome {
  let data = patterned(length: 1048576)
  let small = bytes.slice(of: data, from: 0, to: 50000)
  let source = root + "/fold.bin"
  let expected = adlerOf(state: adlerStart, chunk: data)
  let expectedSmall = adlerOf(state: adlerStart, chunk: small)
  return match writeFixture(at: source, contents: data) {
    Fail(message) => Fail(message: message),
    Pass(_) => match fs.openRead(path: pathOf(value: source)) {
      Err(error) => Fail(message: "openRead: " + error.message),
      Ok(=input) => {
        let fromFile = foldOutcome(
          step: ioStream.foldChunks(
            from: ioStream.sourceFromFile(file: input),
            initial: adlerStart,
            chunkSize: 65536,
            maximumBytes: 1048576,
            step: (state, chunk) => Ok(adlerOf(state: state, chunk: chunk)),
          ),
          expected: expected,
          label: "File",
        )
        let fromBytes = foldOutcome(
          step: ioStream.foldChunks(
            from: ioStream.sourceFromBytes(contents: data),
            initial: adlerStart,
            chunkSize: 1000,
            maximumBytes: 1048576,
            step: (state, chunk) => Ok(adlerOf(state: state, chunk: chunk)),
          ),
          expected: expected,
          label: "Bytes",
        )
        let fromPipe = match streams.pipe(unused: 0) {
          Err(error) => Fail(message: "pipe: " + error.message),
          Ok(Pipe(read: =read, write: =write)) => match streams.writeChunks(
            stream: write,
            chunks: cutChunks(data: small, sizes: chunkSizes),
          ) {
            StreamWriteProgress(=afterWrite, count) => {
              closeWriteStream(stream: afterWrite)
              produce if (count != 50000) {
                closeReadStream(stream: read)
                produce Fail(message: "pipe accepted " + inspect(count) + " of 50000")
              } else {
                produce foldOutcome(
                  step: ioStream.foldChunks(
                    from: streamSource(stream: read, milliseconds: 1000),
                    initial: adlerStart,
                    chunkSize: 4096,
                    maximumBytes: 50000,
                    step: (state, chunk) => Ok(adlerOf(state: state, chunk: chunk)),
                  ),
                  expected: expectedSmall,
                  label: "Pipe",
                )
              }
            },
            StreamWriteWouldBlock(=afterWrite) => {
              closeWriteStream(stream: afterWrite)
              closeReadStream(stream: read)
              produce Fail(message: "pipe write blocked")
            },
            StreamWriteFailed(=afterWrite, error) => {
              closeWriteStream(stream: afterWrite)
              closeReadStream(stream: read)
              produce Fail(message: "pipe write: " + error.message)
            },
          },
        }
        // A step can stop the fold; the source is still returned.
        let stopped = match ioStream.foldChunks(
          from: ioStream.sourceFromBytes(contents: data),
          initial: 0,
          chunkSize: 4096,
          maximumBytes: 1048576,
          step: (seen: Int, chunk: Bytes) => if (seen >= 8192) {
            produce Err("checksum budget reached")
          } else {
            produce Ok(plus(left: seen, right: bytes.length(of: chunk)))
          },
        ) {
          FoldFailed(=from, consumed, IoStepFailed("checksum budget reached")) => all(outcomes: [
            closeOutcome(result: ioStream.closeSource(source: from), label: "close stopped source"),
            expect(holds: consumed == 12288 ? Holds : Broken, label: "step error after " + inspect(consumed) + " bytes"),
          ]),
          FoldFailed(=from, _, error) => {
            abandonSource(source: from)
            produce Fail(message: "unexpected fold error " + describe(error: error))
          },
          Folded(=from, _, _) => {
            abandonSource(source: from)
            produce Fail(message: "step error did not stop the fold")
          },
        }
        produce all(outcomes: [fromFile, fromBytes, fromPipe, stopped])
      },
    },
  }
}

function expectLimit(result: Result<Bytes, StreamIoError>, limit: Int, label: String): Outcome {
  return match result {
    Err(IoLimitExceeded(found)) => expect(holds: found == limit ? Holds : Broken, label: label),
    Err(error) => Fail(message: label + ": " + describe(error: error)),
    Ok(value) => Fail(message: label + ": accepted " + inspect(bytes.length(of: value)) + " bytes"),
  }
}

function expectCollected(result: Result<Bytes, StreamIoError>, expected: Bytes, label: String): Outcome {
  return match result {
    Ok(value) => sameBytes(label: label, actual: value, expected: expected),
    Err(error) => Fail(message: label + ": " + describe(error: error)),
  }
}

function limitsAndErrors(root: String): Outcome {
  let data = patterned(length: 1000)
  let collectLimits = all(outcomes: [
    expectLimit(
      result: ioStream.collect(
        from: ioStream.limitSource(source: ioStream.sourceFromBytes(contents: data), maximumBytes: 999),
        chunkSize: 64,
        maximumBytes: 5000,
      ),
      limit: 999,
      label: "limitSource rejects 1000 bytes over a 999-byte bound",
    ),
    expectCollected(
      result: ioStream.collect(
        from: ioStream.limitSource(source: ioStream.sourceFromBytes(contents: data), maximumBytes: 1000),
        chunkSize: 64,
        maximumBytes: 5000,
      ),
      expected: data,
      label: "limitSource accepts exactly its bound",
    ),
    expectCollected(
      result: ioStream.collect(
        from: ioStream.take(source: ioStream.sourceFromBytes(contents: data), maximumBytes: 10),
        chunkSize: 64,
        maximumBytes: 5000,
      ),
      expected: bytes.slice(of: data, from: 0, to: 10),
      label: "take truncates",
    ),
    expectLimit(
      result: ioStream.collect(from: ioStream.sourceFromBytes(contents: data), chunkSize: 64, maximumBytes: 999),
      limit: 999,
      label: "collect rejects past maximumBytes",
    ),
    match ioStream.collect(
      from: ioStream.limitSource(source: ioStream.sourceFromBytes(contents: data), maximumBytes: -1),
      chunkSize: 64,
      maximumBytes: 5000,
    ) {
      Err(IoInvalidArgument(_)) => Pass(summary: "negative limit rejected"),
      _ => Fail(message: "negative limit accepted"),
    },
  ])
  // copy stops before writing past maximumBytes; the sink holds exactly 500.
  let copyLimit = match ioStream.sinkToBytes(maximumBytes: 5000) {
    Err(error) => Fail(message: describe(error: error)),
    Ok(=sink) => match ioStream.copy(
      from: ioStream.sourceFromBytes(contents: data),
      to: sink,
      chunkSize: 64,
      maximumBytes: 500,
    ) {
      CopyFailed(=from, =to, copied, IoLimitExceeded(500)) => {
        let rest = ioStream.collect(from: from, chunkSize: 64, maximumBytes: 5000)
        produce match ioStream.finishBytesSink(sink: to) {
          Ok(collected) => all(outcomes: [
            expect(holds: copied == 500 ? Holds : Broken, label: "copy stopped at " + inspect(copied)),
            sameBytes(label: "copy limit keeps the bounded prefix", actual: collected, expected: bytes.slice(of: data, from: 0, to: 500)),
            expectCollected(result: rest, expected: bytes.slice(of: data, from: 500, to: 1000), label: "copy limit leaves the rest unread"),
          ]),
          Err(error) => Fail(message: describe(error: error)),
        }
      },
      CopyFailed(=from, =to, _, error) => {
        abandonSource(source: from)
        abandonSink(sink: to)
        produce Fail(message: "copy limit: " + describe(error: error))
      },
      Copied(=from, =to, _) => {
        abandonSource(source: from)
        abandonSink(sink: to)
        produce Fail(message: "copy ignored maximumBytes")
      },
    },
  }
  let sinkLimit = match ioStream.sinkToBytes(maximumBytes: 100) {
    Err(error) => Fail(message: describe(error: error)),
    Ok(=sink) => match ioStream.writeChunk(sink: sink, chunk: bytes.slice(of: data, from: 0, to: 101)) {
      SinkFailed(=after, 0, IoLimitExceeded(100)) => closeOutcome(
        result: ioStream.closeSink(sink: after),
        label: "sinkToBytes rejects overflow",
      ),
      SinkFailed(=after, _, error) => {
        abandonSink(sink: after)
        produce Fail(message: "sink overflow: " + describe(error: error))
      },
      SinkWritten(=after) => {
        abandonSink(sink: after)
        produce Fail(message: "sinkToBytes accepted overflow")
      },
    },
  }
  let invalidSink = match ioStream.sinkToBytes(maximumBytes: -1) {
    Ok(=sink) => {
      abandonSink(sink: sink)
      produce Fail(message: "sinkToBytes(-1) accepted")
    },
    Err(_) => Pass(summary: "sinkToBytes(-1) rejected"),
  }
  let invalidRead = match ioStream.readChunk(source: ioStream.sourceFromBytes(contents: data), maximumBytes: 0) {
    SourceFailed(=after, IoInvalidArgument(_)) => closeOutcome(
      result: ioStream.closeSource(source: after),
      label: "readChunk(0) rejected",
    ),
    SourceFailed(=after, _) => {
      abandonSource(source: after)
      produce Fail(message: "readChunk(0) wrong error")
    },
    SourceChunk(=after, _) => {
      abandonSource(source: after)
      produce Fail(message: "readChunk(0) accepted")
    },
    SourceEnd(=after) => {
      abandonSource(source: after)
      produce Fail(message: "readChunk(0) ended")
    },
  }
  // An idle nonblocking pipe times out instead of spinning or blocking.
  let timedOut = match streams.pipe(unused: 0) {
    Err(error) => Fail(message: "pipe: " + error.message),
    Ok(Pipe(read: =read, write: =write)) => {
      let =source = streamSource(stream: read, milliseconds: 10)
      let outcome = match ioStream.readChunk(source: source, maximumBytes: 4096) {
        SourceFailed(=after, IoTimedOut(_)) => closeOutcome(
          result: ioStream.closeSource(source: after),
          label: "idle pipe source times out",
        ),
        SourceFailed(=after, error) => {
          abandonSource(source: after)
          produce Fail(message: "idle pipe: " + describe(error: error))
        },
        SourceChunk(=after, _) => {
          abandonSource(source: after)
          produce Fail(message: "idle pipe produced data")
        },
        SourceEnd(=after) => {
          abandonSource(source: after)
          produce Fail(message: "idle pipe ended")
        },
      }
      closeWriteStream(stream: write)
      produce outcome
    },
  }
  let wrongSink = match fs.createWrite(path: pathOf(value: root + "/not-bytes.bin")) {
    Err(error) => Fail(message: error.message),
    Ok(=file) => match ioStream.finishBytesSink(sink: ioStream.sinkFromFile(file: file)) {
      Err(IoInvalidArgument(_)) => Pass(summary: "finishBytesSink rejects a file sink and closes it"),
      Err(error) => Fail(message: describe(error: error)),
      Ok(_) => Fail(message: "finishBytesSink accepted a file sink"),
    },
  }
  return all(outcomes: [collectLimits, copyLimit, sinkLimit, invalidSink, invalidRead, timedOut, wrongSink])
}


function zeroed(length: Int): Bytes {
  return bytes.slice(of: grow(value: bytes.u8(of: 0), length: length), from: 0, to: length)
}

function freshBufferIsZeroed(): Outcome {
  // Dirty the heap first so a non-zeroing allocator would likely reuse it.
  if (patterned(length: 65536) == bytes.empty) {
    return Fail(message: "no dirty bytes")
  }
  return match ioBuffer.create(capacity: 4096) {
    Err(error) => Fail(message: "create: " + error.message),
    Ok(=buffer) => match ioBuffer.copyOut(buffer: buffer, length: 4096) {
      CopiedOut(=after, contents) => {
        ioBuffer.release(buffer: after)
        produce sameBytes(label: "a fresh IoBuffer reads back as zeros", actual: contents, expected: zeroed(length: 4096))
      },
      CopyOutFailed(=after, error) => {
        ioBuffer.release(buffer: after)
        produce Fail(message: "copyOut: " + error.message)
      },
    },
  }
}

type =LimitProbe = LimitProbe(source: =ByteSource, failures: List<String>, delivered: Int)

type LimitState =
  | LimitExceeded
  | WithinLimit

function probeLimit(probe: =LimitProbe, expected: LimitState): =LimitProbe {
  let LimitProbe(=source, failures, delivered) = probe
  return match ioStream.readChunk(source: source, maximumBytes: 64) {
    SourceChunk(=next, contents) => LimitProbe(
      source: next,
      failures: if (expected == LimitExceeded) {
        produce list.prepend(item: "exceeded limitSource yielded " + inspect(bytes.length(of: contents)) + " more bytes", onto: failures)
      } else {
        produce failures
      },
      delivered: plus(left: delivered, right: bytes.length(of: contents)),
    ),
    SourceEnd(=next) => LimitProbe(
      source: next,
      failures: list.prepend(item: "limitSource reported a false end", onto: failures),
      delivered: delivered,
    ),
    SourceFailed(=next, IoLimitExceeded(100)) => LimitProbe(
      source: next,
      failures: if (expected == LimitExceeded) {
        produce failures
      } else {
        produce list.prepend(item: "limitSource failed early", onto: failures)
      },
      delivered: delivered,
    ),
    SourceFailed(=next, error) => LimitProbe(
      source: next,
      failures: list.prepend(item: "limitSource: " + describe(error: error), onto: failures),
      delivered: delivered,
    ),
  }
}

function stickyLimit(): Outcome {
  let =start = LimitProbe(
    source: ioStream.limitSource(source: ioStream.sourceFromBytes(contents: patterned(length: 1000)), maximumBytes: 100),
    failures: [],
    delivered: 0,
  )
  let =first = probeLimit(probe: start, expected: WithinLimit)
  let =overflow = probeLimit(probe: first, expected: LimitExceeded)
  let =again = probeLimit(probe: overflow, expected: LimitExceeded)
  let LimitProbe(=source, failures, delivered) = probeLimit(probe: again, expected: LimitExceeded)
  let closed = closeOutcome(result: ioStream.closeSource(source: source), label: "close exceeded source")
  return match verdict(failures: failures, summary: "") {
    Fail(message) => Fail(message: message),
    Pass(_) => all(outcomes: [
      closed,
      expect(holds: delivered == 64 ? Holds : Broken, label: "limitSource stays failed after IoLimitExceeded (delivered " + inspect(delivered) + ")"),
    ]),
  }
}

/// Copy `input` into a bounded in-memory sink and check what each side holds.
function losslessCopy(
  input: String,
  sinkBytes: Int,
  chunkSize: Int,
  maximumBytes: Int,
  expectedCopied: Int,
  expectedLimit: Int,
  label: String,
): Outcome {
  let contents = bytes.fromUtf8(of: input)
  return match ioStream.sinkToBytes(maximumBytes: sinkBytes) {
    Err(error) => Fail(message: describe(error: error)),
    Ok(=sink) => match ioStream.copy(
      from: ioStream.sourceFromBytes(contents: contents),
      to: sink,
      chunkSize: chunkSize,
      maximumBytes: maximumBytes,
    ) {
      CopyFailed(=from, =to, copied, IoLimitExceeded(limit)) => {
        let unread = ioStream.collect(from: from, chunkSize: 64, maximumBytes: 64)
        produce match ioStream.finishBytesSink(sink: to) {
          Err(error) => Fail(message: describe(error: error)),
          Ok(written) => all(outcomes: [
            expect(holds: copied == expectedCopied && limit == expectedLimit ? Holds : Broken, label: label + ": copied " + inspect(copied) + ", limit " + inspect(limit)),
            sameBytes(label: label + " sink", actual: written, expected: bytes.slice(of: contents, from: 0, to: copied)),
            expectCollected(
              result: unread,
              expected: bytes.slice(of: contents, from: copied, to: bytes.length(of: contents)),
              label: label + " unwritten bytes stay readable",
            ),
          ]),
        }
      },
      CopyFailed(=from, =to, _, error) => {
        abandonSource(source: from)
        abandonSink(sink: to)
        produce Fail(message: label + ": " + describe(error: error))
      },
      Copied(=from, =to, _) => {
        abandonSource(source: from)
        abandonSink(sink: to)
        produce Fail(message: label + ": copy unexpectedly succeeded")
      },
    },
  }
}

function unreadAndRelease(): Outcome {
  let =prefixed = ioStream.unread(
    source: ioStream.unread(source: ioStream.sourceFromBytes(contents: bytes.fromUtf8(of: "EF")), contents: bytes.fromUtf8(of: "CD")),
    contents: bytes.fromUtf8(of: "AB"),
  )
  return match ioStream.readChunk(source: prefixed, maximumBytes: 3) {
    SourceChunk(=next, first) => match ioStream.releaseSource(source: next) {
      ReleasedBytes(rest) => all(outcomes: [
        sameBytes(label: "unread bytes are read first", actual: first, expected: bytes.fromUtf8(of: "ABC")),
        sameBytes(label: "releaseSource keeps unread bytes", actual: rest, expected: bytes.fromUtf8(of: "DEF")),
      ]),
      =other => all(outcomes: [rewrapClose(released: other), Fail(message: "unexpected released shape")]),
    },
    SourceEnd(=next) => {
      abandonSource(source: next)
      produce Fail(message: "unread source ended")
    },
    SourceFailed(=next, error) => {
      abandonSource(source: next)
      produce Fail(message: describe(error: error))
    },
  }
}

function rewrapClose(released: =ReleasedSource): Outcome {
  return closeOutcome(
    result: ioStream.closeSource(source: rewrap(released: released, milliseconds: 1000)),
    label: "close",
  )
}

function reviewRegressions(): Outcome {
  return all(outcomes: [
    freshBufferIsZeroed(),
    stickyLimit(),
    losslessCopy(input: "ABCDE", sinkBytes: 2, chunkSize: 64, maximumBytes: 100, expectedCopied: 0, expectedLimit: 2, label: "copy ABCDE into a 2-byte sink"),
    losslessCopy(input: "ABCDEFGH", sinkBytes: 5, chunkSize: 3, maximumBytes: 100, expectedCopied: 3, expectedLimit: 5, label: "copy ABCDEFGH in 3-byte chunks into a 5-byte sink"),
    losslessCopy(input: "ABCDE", sinkBytes: 10, chunkSize: 64, maximumBytes: 0, expectedCopied: 0, expectedLimit: 0, label: "copy with maximumBytes 0"),
    unreadAndRelease(),
  ])
}

// TLS sessions compose through the same API (type-checked; no live peer).

/// Stream a response body to a TLS peer in bounded chunks, then close it.
export function sendOverTls(session: =TlsStream, body: Bytes): Result<Int, StreamIoError> {
  return match ioStream.copy(
    from: ioStream.sourceFromBytes(contents: body),
    to: ioStream.sinkFromTls(session: session, timeoutMilliseconds: 5000),
    chunkSize: 16384,
    maximumBytes: 67108864,
  ) {
    Copied(=from, =to, count) => {
      abandonSource(source: from)
      produce match ioStream.closeSink(sink: to) {
        Ok(_) => Ok(count),
        Err(error) => Err(error),
      }
    },
    CopyFailed(=from, =to, _, error) => {
      abandonSource(source: from)
      abandonSink(sink: to)
      produce Err(error)
    },
  }
}

/// Checksum at most 16 MiB received from a TLS peer without buffering it.
export function checksumFromTls(session: =TlsStream): Result<Int, StreamIoError> {
  return match ioStream.foldChunks(
    from: ioStream.limitSource(
      source: ioStream.sourceFromTls(session: session, timeoutMilliseconds: 5000),
      maximumBytes: 16777216,
    ),
    initial: adlerStart,
    chunkSize: 65536,
    maximumBytes: 16777216,
    step: (state, chunk) => Ok(adlerOf(state: state, chunk: chunk)),
  ) {
    Folded(=from, state, _) => match ioStream.closeSource(source: from) {
      Ok(_) => Ok(plus(left: state.low, right: state.high)),
      Err(error) => Err(error),
    },
    FoldFailed(=from, _, error) => {
      abandonSource(source: from)
      produce Err(error)
    },
  }
}

// Entry points

function scenario(name: String): Outcome {
  return match name {
    "file-buffer-reuse" => withScratch(label: name, scenario: fileBufferReuse),
    "file-buffer-contracts" => withScratch(label: name, scenario: fileBufferContracts),
    "pipe-writev-readinto" => pipeWritevReadInto(),
    "pipe-writebuffer" => pipeWriteBuffer(),
    "file-writechunks" => withScratch(label: name, scenario: fileWriteChunks),
    "socket-writepair" => socketWritePair(),
    "sendfile-pipe" => withScratch(label: name, scenario: sendFileToPipe),
    "sendfile-bounds" => withScratch(label: name, scenario: sendFileBounds),
    "copy-file-pipe-file" => withScratch(label: name, scenario: copyFilePipeFile),
    "copy-bytes-file" => withScratch(label: name, scenario: copyBytesToFile),
    "fold-sources" => withScratch(label: name, scenario: foldSources),
    "limits-and-errors" => withScratch(label: name, scenario: limitsAndErrors),
    "review-regressions" => reviewRegressions(),
    _ => Fail(message: "unknown scenario " + name),
  }
}

let scenarios: List<String> = [
  "file-buffer-reuse",
  "file-buffer-contracts",
  "pipe-writev-readinto",
  "pipe-writebuffer",
  "file-writechunks",
  "socket-writepair",
  "sendfile-pipe",
  "sendfile-bounds",
  "copy-file-pipe-file",
  "copy-bytes-file",
  "fold-sources",
  "limits-and-errors",
  "review-regressions",
]


test "IoBuffer reuse across 10,000+ file reads" {
  return match scenario(name: "file-buffer-reuse") {
    Pass(_) => true,
    Fail(message) => fail(message: message),
  }
}

test "IoBuffer bounds, short reads, EOF and copyOut" {
  return match scenario(name: "file-buffer-contracts") {
    Pass(_) => true,
    Fail(message) => fail(message: message),
  }
}

test "stream.writeChunks and stream.readInto over a pipe" {
  return match scenario(name: "pipe-writev-readinto") {
    Pass(_) => true,
    Fail(message) => fail(message: message),
  }
}

test "stream.writeBuffer echoes an IoBuffer range" {
  return match scenario(name: "pipe-writebuffer") {
    Pass(_) => true,
    Fail(message) => fail(message: message),
  }
}

test "fs.writeChunks with empty and large chunks" {
  return match scenario(name: "file-writechunks") {
    Pass(_) => true,
    Fail(message) => fail(message: message),
  }
}

test "net.writePair over loopback TCP" {
  return match scenario(name: "socket-writepair") {
    Pass(_) => true,
    Fail(message) => fail(message: message),
  }
}

test "fs.sendFile multi-megabyte transfer into a pipe" {
  return match scenario(name: "sendfile-pipe") {
    Pass(_) => true,
    Fail(message) => fail(message: message),
  }
}

test "fs.sendFile offset and count bounds" {
  return match scenario(name: "sendfile-bounds") {
    Pass(_) => true,
    Fail(message) => fail(message: message),
  }
}

test "io_stream.copy File to Pipe to File" {
  return match scenario(name: "copy-file-pipe-file") {
    Pass(_) => true,
    Fail(message) => fail(message: message),
  }
}

test "io_stream.copy Bytes to File" {
  return match scenario(name: "copy-bytes-file") {
    Pass(_) => true,
    Fail(message) => fail(message: message),
  }
}

test "io_stream.foldChunks over File, Bytes and Pipe" {
  return match scenario(name: "fold-sources") {
    Pass(_) => true,
    Fail(message) => fail(message: message),
  }
}

test "review regressions: zeroed buffer, sticky limit, lossless copy" {
  return match scenario(name: "review-regressions") {
    Pass(_) => true,
    Fail(message) => fail(message: message),
  }
}

test "io_stream limits and error paths" {
  return match scenario(name: "limits-and-errors") {
    Pass(_) => true,
    Fail(message) => fail(message: message),
  }
}

function runAll(names: List<String>, failed: Int): Int {
  return match names {
    [] => failed,
    [name, ...rest] => match scenario(name: name) {
      Pass(summary) => {
        io.print(message: "PASS " + name + ": " + summary)
        produce runAll(names: rest, failed: failed)
      },
      Fail(message) => {
        io.eprint(message: "FAIL " + name + ": " + message)
        produce runAll(names: rest, failed: plus(left: failed, right: 1))
      },
    },
  }
}

export function main(): Int {
  let failed = runAll(names: scenarios, failed: 0)
  io.print(message: inspect(minus(left: 13, right: failed)) + "/13 streaming I/O scenarios passed")
  return failed
}
