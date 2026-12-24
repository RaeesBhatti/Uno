// Reality coverage for reactor capacity and stale registration generations.

import "posix:net" as net
import {
  type =Reactor,
  type Listener,
  Listening,
  ListenFailed,
  LocalPort,
  LocalPortFailed,
  RegistrationClosed,
  RegistrationCloseFailed,
  ReactorClosed,
} from "posix:net"
import "posix:process"
import "posix:io"

/// Report a failed expectation and end the test program with status 1.
function fail(message: String): Never {
  io.eprint(message: message)
  return process.exit(code: 1)
}

type =Opened = Opened(reactor: =Reactor, listener: Listener)
type ProbeFailure = ProbeFailure(code: Int)

function closeReactor(reactor: =Reactor): void {
  return match net.close(reactor: reactor) {
    Ok(_) => void,
    Err(error) => fail(message: "reactor close failed: " + error.message),
  }
}

function open(reactor: =Reactor): Result<=Opened, ProbeFailure> {
  let address = match net.bindAddress(host: "127.0.0.1", port: 0) {
    Ok(found) => found,
    Err(_) => {
      closeReactor(reactor: reactor)
      return Err(ProbeFailure(code: 10))
    },
  }
  let pending = match net.backlog(maximumPending: 4) {
    Ok(found) => found,
    Err(_) => {
      closeReactor(reactor: reactor)
      return Err(ProbeFailure(code: 11))
    },
  }
  return match net.listen(reactor: reactor, address: address, backlog: pending) {
    Listening(=next, listener) => Ok(Opened(reactor: next, listener: listener)),
    ListenFailed(=next, _) => {
      closeReactor(reactor: next)
      produce Err(ProbeFailure(code: 12))
    },
  }
}

function closeListener(
  reactor: =Reactor,
  listener: Listener,
): Result<=Reactor, ProbeFailure> {
  return match net.closeListener(reactor: reactor, listener: listener) {
    RegistrationClosed(=next) => Ok(next),
    RegistrationCloseFailed(=next, _) => {
      closeReactor(reactor: next)
      produce Err(ProbeFailure(code: 13))
    },
  }
}

function main(): Int {
  let capacity = match net.capacity(maximumRegistrations: 1) {
    Ok(found) => found,
    Err(_) => return 1,
  }
  let =reactor = match net.create(capacity: capacity) {
    Ok(=created) => created,
    Err(_) => return 2,
  }
  let Opened(=withFirst, first) = match open(reactor: reactor) {
    Ok(=opened) => opened,
    Err(ProbeFailure(code)) => return code,
  }

  // A second live registration must fail without changing the first.
  let address = match net.bindAddress(host: "127.0.0.1", port: 0) {
    Ok(found) => found,
    Err(_) => return 3,
  }
  let pending = match net.backlog(maximumPending: 4) {
    Ok(found) => found,
    Err(_) => return 4,
  }
  let =afterCapacity = match net.listen(
    reactor: withFirst,
    address: address,
    backlog: pending,
  ) {
    Listening(=next, second) => {
      return match net.closeListener(reactor: next, listener: second) {
        RegistrationClosed(=closed) => {
          closeReactor(reactor: closed)
          produce 5
        },
        RegistrationCloseFailed(=closed, _) => {
          closeReactor(reactor: closed)
          produce 5
        },
      }
    },
    ListenFailed(=next, _) => next,
  }

  let =afterFirst = match closeListener(reactor: afterCapacity, listener: first) {
    Ok(=next) => next,
    Err(ProbeFailure(code)) => return code,
  }
  let Opened(=withSecond, second) = match open(reactor: afterFirst) {
    Ok(=opened) => opened,
    Err(ProbeFailure(code)) => return code,
  }

  // Slot 0 is reused, but `first` carries the previous generation.
  let =afterStale = match net.localPort(reactor: withSecond, listener: first) {
    LocalPortFailed(=next, _) => next,
    LocalPort(=next, _) => {
      closeReactor(reactor: next)
      return 6
    },
  }
  let =closed = match closeListener(reactor: afterStale, listener: second) {
    Ok(=next) => next,
    Err(ProbeFailure(code)) => return code,
  }
  match net.close(reactor: closed) {
    Err(_) => return 7,
    Ok(ReactorClosed) => void,
  }

  // An old token must not validate against another reactor even when both
  // allocate slot 0 at generation 1. The token retains the first compiler
  // identity allocation, so allocator address reuse cannot create an ABA.
  let =other = match net.create(capacity: capacity) {
    Ok(=created) => created,
    Err(_) => return 8,
  }
  let Opened(=otherOpen, otherListener) = match open(reactor: other) {
    Ok(=opened) => opened,
    Err(ProbeFailure(code)) => return code,
  }
  let =afterForeign = match net.localPort(reactor: otherOpen, listener: first) {
    LocalPortFailed(=next, _) => next,
    LocalPort(=next, _) => {
      closeReactor(reactor: next)
      return 9
    },
  }
  let =otherClosed = match closeListener(
    reactor: afterForeign,
    listener: otherListener,
  ) {
    Ok(=next) => next,
    Err(ProbeFailure(code)) => return code,
  }
  return match net.close(reactor: otherClosed) {
    Ok(ReactorClosed) => 0,
    Err(_) => 14,
  }
}
