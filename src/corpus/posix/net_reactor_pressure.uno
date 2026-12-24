// Run with a small UNO_MAX_HEAP_BYTES to prove reactor storage is released.

import "posix:net" as net
import {
  Listening,
  ListenFailed,
  RegistrationClosed,
  RegistrationCloseFailed,
  ReactorClosed,
  type =Reactor,
} from "posix:net"
import "posix:process"
import "posix:io"

/// Report a failed expectation and end the test program with status 1.
function fail(message: String): Never {
  io.eprint(message: message)
  return process.exit(code: 1)
}

function closeReactor(reactor: =Reactor): void {
  return match net.close(reactor: reactor) {
    Ok(_) => void,
    Err(error) => fail(message: "reactor close failed: " + error.message),
  }
}

function once(): Int {
  let capacity = match net.capacity(maximumRegistrations: 4) {
    Ok(found) => found,
    Err(_) => return 1,
  }
  let address = match net.bindAddress(host: "127.0.0.1", port: 0) {
    Ok(found) => found,
    Err(_) => return 2,
  }
  let backlog = match net.backlog(maximumPending: 4) {
    Ok(found) => found,
    Err(_) => return 3,
  }
  let =reactor = match net.create(capacity: capacity) {
    Ok(=created) => created,
    Err(_) => return 4,
  }
  let =afterListener = match net.listen(
    reactor: reactor,
    address: address,
    backlog: backlog,
  ) {
    ListenFailed(=next, _) => {
      closeReactor(reactor: next)
      return 5
    },
    Listening(=next, listener) => match net.closeListener(
      reactor: next,
      listener: listener,
    ) {
      RegistrationClosed(=closed) => closed,
      RegistrationCloseFailed(=closed, _) => {
        closeReactor(reactor: closed)
        return 6
      },
    },
  }
  match net.close(reactor: afterListener) {
    Ok(ReactorClosed) => return 0,
    Err(_) => return 7,
  }
}

function cycle(remaining: Int): Int {
  if (remaining == 0) {
    return 0
  }
  let code = once()
  if (code != 0) {
    return code
  }
  return cycle(
    remaining: match remaining - 1 { Ok(next) => next, Err(_) => 0 },
  )
}

function main(): Int {
  return cycle(remaining: 100000)
}
