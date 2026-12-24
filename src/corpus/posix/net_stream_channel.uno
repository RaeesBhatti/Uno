import "uno:bytes"
import "posix:net" as net
import {
  type =Reactor,
  type ReadChannel,
  type WriteChannel,
  type WaitTimeout,
  ReactorClosed,
  WriteChannelReady,
  ReadChannelReady,
  WriteChannelAdopted,
  WriteChannelAdoptFailed,
  ReadChannelAdopted,
  ReadChannelAdoptFailed,
  ChannelWriteProgress,
  ChannelWriteWouldBlock,
  ChannelWriteFailed,
  ChannelReadData,
  ChannelReadEnd,
  ChannelReadWouldBlock,
  ChannelReadFailed,
  Watching,
  WatchFailed,
  Ready,
  WaitTimedOut,
  ReactorWaitFailed,
  RegistrationClosed,
  RegistrationCloseFailed,
  WatchActive,
  WatchPaused,
} from "posix:net"
import "posix:io/fd" as stream
import { type =Pipe, Pipe, type =ReadStream, type =WriteStream, StreamClosed, StreamCloseFailed } from "posix:io/fd"
import "posix:process"
import "posix:io"

/// Report a failed expectation and end the test program with status 1.
function fail(message: String): Never {
  io.eprint(message: message)
  return process.exit(code: 1)
}

function closeReadEnd(end: =ReadStream): void {
  return match stream.close(stream: end) {
    StreamClosed => void,
    StreamCloseFailed(error) => fail(message: "pipe close failed: " + error.message),
  }
}

function closeWriteEnd(end: =WriteStream): void {
  return match stream.close(stream: end) {
    StreamClosed => void,
    StreamCloseFailed(error) => fail(message: "pipe close failed: " + error.message),
  }
}

function closeReactor(reactor: =Reactor): void {
  return match net.close(reactor: reactor) {
    Ok(_) => void,
    Err(error) => fail(message: "reactor close failed: " + error.message),
  }
}

function closeRead(
  reactor: =Reactor,
  channel: ReadChannel,
): =Reactor {
  return match net.closeReadChannel(reactor: reactor, channel: channel) {
    RegistrationClosed(=next) => next,
    RegistrationCloseFailed(=next, _) => next,
  }
}

function finish(
  reactor: =Reactor,
  readChannel: ReadChannel,
  writeChannel: WriteChannel,
  code: Int,
): Int {
  let =afterRead = closeRead(reactor: reactor, channel: readChannel)
  let =afterWrite = match net.closeWriteChannel(
    reactor: afterRead,
    channel: writeChannel,
  ) {
    RegistrationClosed(=next) => next,
    RegistrationCloseFailed(=next, _) => next,
  }
  return match net.close(reactor: afterWrite) {
    Err(_) => 100,
    Ok(ReactorClosed) => code,
  }
}

function readReady(
  reactor: =Reactor,
  readChannel: ReadChannel,
  writeChannel: WriteChannel,
  timeout: WaitTimeout,
): Int {
  return match net.readChannel(
    reactor: reactor,
    channel: readChannel,
    maximumBytes: 64,
  ) {
    ChannelReadData(=next, found) => finish(
      reactor: next,
      readChannel: readChannel,
      writeChannel: writeChannel,
      code: match bytes.toUtf8(of: found) {
        Some("channel-ok") => 0,
        _ => 20,
      },
    ),
    ChannelReadEnd(=next) => finish(
      reactor: next,
      readChannel: readChannel,
      writeChannel: writeChannel,
      code: 21,
    ),
    ChannelReadWouldBlock(=next) => match net.wait(
      reactor: next,
      timeout: timeout,
    ) {
      Ready(=afterWait, ReadChannelReady(_, _)) => readReady(
        reactor: afterWait,
        readChannel: readChannel,
        writeChannel: writeChannel,
        timeout: timeout,
      ),
      Ready(=afterWait, _) => finish(
        reactor: afterWait,
        readChannel: readChannel,
        writeChannel: writeChannel,
        code: 22,
      ),
      WaitTimedOut(=afterWait) => finish(
        reactor: afterWait,
        readChannel: readChannel,
        writeChannel: writeChannel,
        code: 23,
      ),
      ReactorWaitFailed(=afterWait, _) => finish(
        reactor: afterWait,
        readChannel: readChannel,
        writeChannel: writeChannel,
        code: 24,
      ),
    },
    ChannelReadFailed(=next, _) => finish(
      reactor: next,
      readChannel: readChannel,
      writeChannel: writeChannel,
      code: 25,
    ),
  }
}

function afterWrite(
  reactor: =Reactor,
  readChannel: ReadChannel,
  writeChannel: WriteChannel,
  timeout: WaitTimeout,
): Int {
  return match net.watchWriteChannel(
    reactor: reactor,
    channel: writeChannel,
    watch: WatchPaused,
  ) {
    WatchFailed(=next, _) => finish(
      reactor: next,
      readChannel: readChannel,
      writeChannel: writeChannel,
      code: 15,
    ),
    Watching(=next) => readReady(
      reactor: next,
      readChannel: readChannel,
      writeChannel: writeChannel,
      timeout: timeout,
    ),
  }
}

function writeReady(
  reactor: =Reactor,
  readChannel: ReadChannel,
  writeChannel: WriteChannel,
  timeout: WaitTimeout,
): Int {
  return match net.writeChannel(
    reactor: reactor,
    channel: writeChannel,
    contents: bytes.fromUtf8(of: "channel-ok"),
  ) {
    ChannelWriteProgress(=next, 10) => afterWrite(
      reactor: next,
      readChannel: readChannel,
      writeChannel: writeChannel,
      timeout: timeout,
    ),
    ChannelWriteProgress(=next, _) => finish(
      reactor: next,
      readChannel: readChannel,
      writeChannel: writeChannel,
      code: 12,
    ),
    ChannelWriteWouldBlock(=next) => match net.wait(
      reactor: next,
      timeout: timeout,
    ) {
      Ready(=afterWait, WriteChannelReady(_, _)) => writeReady(
        reactor: afterWait,
        readChannel: readChannel,
        writeChannel: writeChannel,
        timeout: timeout,
      ),
      Ready(=afterWait, _) => finish(
        reactor: afterWait,
        readChannel: readChannel,
        writeChannel: writeChannel,
        code: 13,
      ),
      WaitTimedOut(=afterWait) => finish(
        reactor: afterWait,
        readChannel: readChannel,
        writeChannel: writeChannel,
        code: 14,
      ),
      ReactorWaitFailed(=afterWait, _) => finish(
        reactor: afterWait,
        readChannel: readChannel,
        writeChannel: writeChannel,
        code: 15,
      ),
    },
    ChannelWriteFailed(=next, _) => finish(
      reactor: next,
      readChannel: readChannel,
      writeChannel: writeChannel,
      code: 16,
    ),
  }
}

function runChannels(
  reactor: =Reactor,
  readChannel: ReadChannel,
  writeChannel: WriteChannel,
  timeout: WaitTimeout,
): Int {
  return match net.watchWriteChannel(
    reactor: reactor,
    channel: writeChannel,
    watch: WatchActive,
  ) {
    WatchFailed(=next, _) => finish(
      reactor: next,
      readChannel: readChannel,
      writeChannel: writeChannel,
      code: 10,
    ),
    Watching(=next) => writeReady(
      reactor: next,
      readChannel: readChannel,
      writeChannel: writeChannel,
      timeout: timeout,
    ),
  }
}

function adoptPipe(
  reactor: =Reactor,
  pipe: =Pipe,
  timeout: WaitTimeout,
): Int {
  let Pipe(read: =reader, write: =writer) = pipe
  return match net.adoptRead(reactor: reactor, stream: reader) {
    ReadChannelAdoptFailed(=next, =remaining, _) => {
      closeReadEnd(end: remaining)
      closeWriteEnd(end: writer)
      closeReactor(reactor: next)
      produce 6
    },
    ReadChannelAdopted(=next, readChannel) => match net.adoptWrite(
      reactor: next,
      stream: writer,
    ) {
      WriteChannelAdoptFailed(=afterWrite, =remaining, _) => {
        closeWriteEnd(end: remaining)
        let =afterRead = closeRead(reactor: afterWrite, channel: readChannel)
        closeReactor(reactor: afterRead)
        produce 7
      },
      WriteChannelAdopted(=afterWrite, writeChannel) => runChannels(
        reactor: afterWrite,
        readChannel: readChannel,
        writeChannel: writeChannel,
        timeout: timeout,
      ),
    },
  }
}

export function main(): Int {
  return match net.capacity(maximumRegistrations: 2) {
    Err(_) => 1,
    Ok(capacity) => match net.waitTimeout(milliseconds: 1000) {
      Err(_) => 2,
      Ok(timeout) => match net.create(capacity: capacity) {
        Err(_) => 3,
        Ok(=reactor) => match stream.pipe(unused: 0) {
          Err(_) => {
            closeReactor(reactor: reactor)
            produce 4
          },
          Ok(=pipe) => adoptPipe(reactor: reactor, pipe: pipe, timeout: timeout),
        },
      },
    },
  }
}
