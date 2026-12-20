import "posix:http_server" as httpServer
import { type =Server, ClientConnected } from "posix:http_server"
import { type BindAddress, type Backlog, type Capacity, type WaitTimeout } from "posix:net"
import "posix:net" as net
import "posix:socket" as socket

// Two shared-port Servers bind one address, an exclusive Server cannot join
// them, and the host hands connections to both shared listeners.
export function main(): Int {
  return match net.capacity(maximumRegistrations: 128) {
    Err(_) => 1,
    Ok(capacity) => match net.bindAddress(host: "127.0.0.1", port: 0) {
      Err(_) => 2,
      Ok(address) => match net.backlog(maximumPending: 64) {
        Err(_) => 3,
        Ok(backlog) => match net.waitTimeout(milliseconds: 20) {
          Err(_) => 4,
          Ok(timeout) => match httpServer.createSharedPort(
            capacity: capacity, address: address, backlog: backlog,
          ) {
            Err(_) => 5,
            Ok(=first) => withFirst(
              first: first, capacity: capacity, backlog: backlog, timeout: timeout,
            ),
          },
        },
      },
    },
  }
}

function withFirst(
  first: =Server,
  capacity: Capacity,
  backlog: Backlog,
  timeout: WaitTimeout,
): Int {
  return match httpServer.localPort(server: first) {
    ServerPortFailed(=next, _) => closeOne(server: next, code: 6),
    ServerPort(=next, port) => match net.bindAddress(host: "127.0.0.1", port: port) {
      Err(_) => closeOne(server: next, code: 7),
      Ok(shared) => match httpServer.createSharedPort(
        capacity: capacity, address: shared, backlog: backlog,
      ) {
        Err(_) => closeOne(server: next, code: 8),
        Ok(=second) => withBoth(
          first: next, second: second, capacity: capacity, address: shared,
          backlog: backlog, port: port, timeout: timeout,
        ),
      },
    },
  }
}

function withBoth(
  first: =Server,
  second: =Server,
  capacity: Capacity,
  address: BindAddress,
  backlog: Backlog,
  port: Int,
  timeout: WaitTimeout,
): Int {
  return match httpServer.create(capacity: capacity, address: address, backlog: backlog) {
    Ok(=intruder) => closeBoth(first: first, second: second, code: closeOne(server: intruder, code: 9)),
    Err(_) => distribute(
      first: first, second: second, port: port, timeout: timeout,
      firstSeen: false, secondSeen: false, remaining: 64,
    ),
  }
}

function distribute(
  first: =Server,
  second: =Server,
  port: Int,
  timeout: WaitTimeout,
  firstSeen: Bool,
  secondSeen: Bool,
  remaining: Int,
): Int {
  if (firstSeen && secondSeen) {
    return closeBoth(first: first, second: second, code: 0)
  }
  if (remaining == 0) {
    return closeBoth(first: first, second: second, code: 10)
  }
  let connected = match socket.connect(host: "127.0.0.1", port: port, timeoutMilliseconds: 2000) {
    Err(_) => false,
    Ok(=client) => match socket.close(socket: client) | Ok(_) => true | Err(_) => false,
  }
  if (!connected) {
    return closeBoth(first: first, second: second, code: 11)
  }
  return match httpServer.next(server: first, timeout: timeout) {
    ServerFailed(=afterFirst, _) => closeBoth(first: afterFirst, second: second, code: 12),
    ServerWaitTimedOut(=afterFirst) => pollSecond(
      first: afterFirst, second: second, port: port, timeout: timeout,
      firstSeen: firstSeen, secondSeen: secondSeen, remaining: remaining,
    ),
    EventReady(=afterFirst, event) => pollSecond(
      first: afterFirst, second: second, port: port, timeout: timeout,
      firstSeen: firstSeen || match event | ClientConnected(_) => true | _ => false,
      secondSeen: secondSeen, remaining: remaining,
    ),
  }
}

function pollSecond(
  first: =Server,
  second: =Server,
  port: Int,
  timeout: WaitTimeout,
  firstSeen: Bool,
  secondSeen: Bool,
  remaining: Int,
): Int {
  let next = match remaining - 1 | Ok(value) => value | Err(_) => 0
  return match httpServer.next(server: second, timeout: timeout) {
    ServerFailed(=afterSecond, _) => closeBoth(first: first, second: afterSecond, code: 13),
    ServerWaitTimedOut(=afterSecond) => distribute(
      first: first, second: afterSecond, port: port, timeout: timeout,
      firstSeen: firstSeen, secondSeen: secondSeen, remaining: next,
    ),
    EventReady(=afterSecond, event) => distribute(
      first: first, second: afterSecond, port: port, timeout: timeout,
      firstSeen: firstSeen,
      secondSeen: secondSeen || match event | ClientConnected(_) => true | _ => false,
      remaining: next,
    ),
  }
}

function closeBoth(first: =Server, second: =Server, code: Int): Int {
  return closeOne(server: second, code: closeOne(server: first, code: code))
}

function closeOne(server: =Server, code: Int): Int {
  return match httpServer.close(server: server) {
    Ok(_) => code,
    Err(_) => if (code == 0) { produce 14 } else { produce code },
  }
}
