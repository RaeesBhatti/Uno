// TCP peer closes normally; managed socket sends must eventually expose EPIPE.
import "uno:bytes" as bytes
import "uno:int" as int
import "posix:env" as env
import "posix:clock" as clock
import "posix:net/tcp" as socket
import {
  SocketEnd,
  SocketData,
  SocketReadFailed,
  SocketDetached,
} from "posix:net/tcp"
import "posix:net" as net
import {
  type =Reactor,
  type Connection,
  WriteFailed,
  WriteProgress,
  WriteWouldBlock,
} from "posix:net"
import { BrokenPipe } from "posix:system"

extern "<errno.h>" for posix {
  constant "EPIPE" as brokenPipeCode: Int
  constant "ECONNRESET" as connectionResetCode: Int
}

function closeReactor(reactor: =Reactor): void {
  return match net.close(reactor: reactor) {
    Ok(_) => void,
    Err(error) => panic("TCP reactor cleanup failed: " + inspect(error)),
  }
}

function writeClosed(reactor: =Reactor, connection: Connection, attempts: Int): Int {
  if (attempts == 0) {
    closeReactor(reactor: reactor)
    return panic("closed TCP peer never produced EPIPE")
  }
  return match net.write(
    reactor: reactor,
    connection: connection,
    contents: bytes.fromUtf8(of: "x"),
  ) {
    WriteFailed(=next, error) => match error.code {
      Some(code) => if (code == brokenPipeCode) {
        closeReactor(reactor: next)
        produce match error.kind { BrokenPipe => 0, _ => 1 }
      } else if (code == connectionResetCode) {
        // A TCP reset may be observed before the subsequent EPIPE. Retain the
        // production reactor authority and exercise its next actual send.
        produce nextWrite(reactor: next, connection: connection, attempts: attempts)
      } else {
        closeReactor(reactor: next)
        produce panic("unexpected TCP write error: " + inspect(error))
      },
      None => {
        closeReactor(reactor: next)
        produce panic("TCP write error lacks host errno")
      },
    },
    WriteProgress(=next, _) => nextWrite(reactor: next, connection: connection, attempts: attempts),
    WriteWouldBlock(=next) => nextWrite(reactor: next, connection: connection, attempts: attempts),
  }
}

function nextWrite(reactor: =Reactor, connection: Connection, attempts: Int): Int {
  match clock.sleepMilliseconds(milliseconds: 1) {
    Ok(_) => void,
    Err(error) => panic(inspect(error)),
  }
  return writeClosed(
    reactor: reactor,
    connection: connection,
    attempts: match attempts - 1 { Ok(value) => value, Err(_) => panic("attempt invariant") },
  )
}

export function main(): Int {
  let port = match env.get(name: "UNO_BROKEN_PIPE_PORT") {
    None => panic("missing TCP fixture port"),
    Some(value) => match int.fromString(of: value) {
      Ok(parsed) => parsed,
      Err(_) => panic("invalid TCP fixture port"),
    },
  }
  let =connected = match socket.connect(host: "127.0.0.1", port: port, timeoutMilliseconds: 5000) {
    Ok(=created) => created,
    Err(error) => panic("TCP connect failed: " + inspect(error)),
  }
  return match socket.read(socket: connected, maximumBytes: 1) {
    SocketEnd(=closedPeer) => {
      let SocketDetached(reactor: =reactor, handle: handle) = socket.detach(socket: closedPeer)
      produce writeClosed(reactor: reactor, connection: socket.connection(handle: handle), attempts: 100)
    },
    SocketData(=unexpected, _) => {
      match socket.close(socket: unexpected) {
        Ok(_) => void,
        Err(error) => panic("TCP cleanup failed: " + inspect(error)),
      }
      produce panic("closing TCP peer unexpectedly sent data")
    },
    SocketReadFailed(error) => panic("TCP EOF failed: " + inspect(error)),
  }
}
