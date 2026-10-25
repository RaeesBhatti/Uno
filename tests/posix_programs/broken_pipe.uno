// Real closed-pipe writes must return structured EPIPE from both managed paths.
import "uno:bytes" as bytes
import "posix:stream" as stream
import {
  type =Stream,
  Pipe,
  StreamClosed,
  StreamCloseFailed,
  StreamWriteFailed,
  StreamWriteProgress,
  StreamWriteWouldBlock,
} from "posix:stream"
import "posix:net" as net
import {
  type =Reactor,
  ChannelWriteFailed,
  ChannelWriteProgress,
  ChannelWriteWouldBlock,
  WriteChannelAdopted,
  WriteChannelAdoptFailed,
} from "posix:net"
import { type SystemError, BrokenPipe } from "posix:system"

extern "<errno.h>" for posix {
  constant "EPIPE" as brokenPipeCode: Int
}

function closeStream(owned: =Stream): void {
  return match stream.close(stream: owned) {
    StreamClosed => void,
    StreamCloseFailed(error) => panic("stream cleanup failed: " + inspect(error)),
  }
}

function closeReactor(reactor: =Reactor): void {
  return match net.close(reactor: reactor) {
    Ok(_) => void,
    Err(error) => panic("reactor cleanup failed: " + inspect(error)),
  }
}

function expectBrokenPipe(error: SystemError): Int {
  return match error.kind {
    BrokenPipe => match error.code {
      Some(code) => if (code == brokenPipeCode) { produce 0 } else { produce 1 },
      None => 2,
    },
    _ => 3,
  }
}

export function main(): Int {
  let =pair = match stream.pipe(unused: 0) {
    Ok(=opened) => opened,
    Err(error) => panic("pipe creation failed: " + inspect(error)),
  }
  let Pipe(read: =read, write: =write) = pair
  match stream.close(stream: read) {
    StreamClosed => void,
    StreamCloseFailed(error) => panic("pipe read close failed: " + inspect(error)),
  }
  let =remaining = match stream.write(stream: write, contents: bytes.fromUtf8(of: "x")) {
    StreamWriteFailed(=next, error) => if (expectBrokenPipe(error: error) == 0) {
      produce next
    } else {
      closeStream(owned: next)
      produce panic("stream.write did not report EPIPE: " + inspect(error))
    },
    StreamWriteProgress(=next, _) => {
      closeStream(owned: next)
      produce panic("closed pipe unexpectedly accepted stream write")
    },
    StreamWriteWouldBlock(=next) => {
      closeStream(owned: next)
      produce panic("closed pipe unexpectedly would block")
    },
  }
  let capacity = match net.capacity(maximumRegistrations: 1) {
    Ok(value) => value,
    Err(error) => panic(inspect(error)),
  }
  let =reactor = match net.create(capacity: capacity) {
    Ok(=created) => created,
    Err(error) => {
      closeStream(owned: remaining)
      produce panic(inspect(error))
    },
  }
  return match net.adoptWrite(reactor: reactor, stream: remaining) {
    WriteChannelAdoptFailed(=next, =unadopted, error) => {
      closeStream(owned: unadopted)
      closeReactor(reactor: next)
      produce panic("reactor pipe adoption failed: " + inspect(error))
    },
    WriteChannelAdopted(=next, channel) => match net.writeChannel(
      reactor: next,
      channel: channel,
      contents: bytes.fromUtf8(of: "x"),
    ) {
      ChannelWriteFailed(=afterWrite, error) => {
        closeReactor(reactor: afterWrite)
        produce expectBrokenPipe(error: error)
      },
      ChannelWriteProgress(=afterWrite, _) => {
        closeReactor(reactor: afterWrite)
        produce 4
      },
      ChannelWriteWouldBlock(=afterWrite) => {
        closeReactor(reactor: afterWrite)
        produce 5
      },
    },
  }
}
