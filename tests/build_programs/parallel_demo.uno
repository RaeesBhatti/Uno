import "posix:clock" as clock
import { Slept } from "posix:clock"
import "posix:net/http" as httpServer
import { type =Server, HttpRequest } from "posix:net/http"
import "posix:net" as net
import { type WaitTimeout } from "posix:net"
import "posix:parallel" as parallel
import "posix:net/tcp" as socket
import { type =Socket } from "posix:net/tcp"
import { type SystemError, InvalidInput } from "posix:system"
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:crypto" as crypto
import "uno:dict" as dict
import { Entry } from "uno:dict"
import "uno:http" as http
import { type Response, Close } from "uno:http"
import "uno:json_value" as json
import "uno:list" as list
import "uno:string" as string
import "uno:uuid" as uuid
import "posix:process"
import "posix:io"

/// Report a failed expectation and end the test program with status 1.
function fail(message: String): Never {
  io.eprint(message: message)
  return process.exit(code: 1)
}

extern "<errno.h>" for posix {
  constant "EINVAL" as invalidArgument: Int
}

extern "<dirent.h>" for posix {
  type "DIR *" as Directory
  type "struct dirent *" as DirectoryEntry
  type "int" as CInt(value: Int)
  constant "NULL" as noDirectory: Directory
  constant "NULL" as noEntry: DirectoryEntry
  function "opendir" as openDirectory(path: *String): Directory
  function "readdir" as nextEntry(directory: Directory): DirectoryEntry
  function "closedir" as closeDirectory(directory: Directory): CInt
}

type Check = Passed | Failed

export function main(): Int {
  if (expect(result: parallel.availableProcessors()) < 1) { return 1 }
  if (rejects(count: 0) != Passed || rejects(count: -1) != Passed) { return 2 }
  if (ordered(count: 0) != Passed || ordered(count: 1) != Passed
    || ordered(count: 16) != Passed || ordered(count: 1000) != Passed) {
    return 3
  }
  let nested = parallel.map(items: ["a", "b"], maxWorkers: 2, run: (prefix) => expect(
    result: parallel.map(items: ["1", "2"], maxWorkers: 2, run: (suffix) => prefix + suffix),
  ))
  if (expect(result: nested) != [["a1", "a2"], ["b1", "b2"]]) { return 4 }
  let before = descriptorCount()
  if (sharedPort() != Passed) { return 5 }
  return descriptorCount() == before ? 0 : 6
}

function expect<T, E>(result: Result<T, E>): T {
  return match result | Ok(value) => value | Err(error) => fail(message: inspect(error))
}

function rejects(count: Int): Check {
  let empty = parallel.map(items: [], maxWorkers: count, run: (x: Int) => x)
  let workers = parallel.runWorkers(count: count, run: (id) => id)
  return invalid(result: empty) == Passed && invalid(result: workers) == Passed ? Passed : Failed
}

function invalid(result: Result<List<Int>, SystemError>): Check {
  return match result {
    Err(error) => error.kind == InvalidInput && error.code == Some(invalidArgument) ? Passed : Failed,
    Ok(_) => Failed,
  }
}

function ordered(count: Int): Check {
  let inputs = numbers(count: count, into: [])
  let expected = list.map(over: inputs, transform: (n) => digest(n: n))
  return list.fold(
    over: [1, 2, 4, 8],
    from: Passed,
    with: (valid, workers) => valid == Passed && expect(result: parallel.map(
      items: inputs,
      maxWorkers: workers,
      run: (n) => digest(n: n),
    )) == expected ? Passed : Failed,
  )
}

function numbers(count: Int, into: List<Int>): List<Int> {
  if (count == 0) { return into }
  return numbers(count: expect(result: count - 1), into: list.prepend(item: count, onto: into))
}

function digest(n: Int): Bytes {
  let id = expect(result: uuid.parse(text: "123e4567-e89b-12d3-a456-426614174000"))
  let entries = expect(result: dict.from(entries: [Entry(key: n, value: uuid.toString(of: id))]))
  let text = match dict.get(dict: entries, key: n) {
    Some(value) => string.toUpperCase(of: "straße/" + value),
    None => fail(message: "missing key"),
  }
  let source = "{\"id\":\"" + text + "\",\"index\":" + inspect(n) + ",\"metrics\":[0.25,true,null]}"
  let value = expect(result: json.parse(source: source))
  let data = bytes.fromUtf8(of: expect(result: json.stringify(value: value)))
  let key = expect(result: crypto.sha256Sync(of: data))
  return expect(result: crypto.hmacSha256Sync(key: key, data: data))
}

// Use a kernel-assigned port instead of a fixed test port. Two listeners
// serve independent client loops; an idle timeout bounds shutdown even if a
// client fails. A late listener can start after all requests have completed.
function sharedPort(): Check {
  let port = match httpServer.localPort(server: open(port: 0)) {
    ServerPortFailed(=failed, _) => stop(server: failed, served: -1),
    ServerPort(=probe, assigned) => stop(server: probe, served: assigned),
  }
  if (port < 1) { return Failed }
  let results = parallel.runWorkers(count: 4, run: (id) => if (id < 2) {
    produce serve(
      server: open(port: port),
      timeout: expect(result: net.waitTimeout(milliseconds: 750)),
      served: 0,
    )
  } else {
    produce requests(port: port, remaining: 32, retries: 100) == Passed ? id : -1
  })
  return match expect(result: results) {
    [first, second, 2, 3] => first >= 0 && second >= 0 && first + second == Ok(64) ? Passed : Failed,
    _ => Failed,
  }
}

function open(port: Int): =Server {
  return match httpServer.createSharedPort(
    capacity: expect(result: net.capacity(maximumRegistrations: 64)),
    address: expect(result: net.bindAddress(host: "127.0.0.1", port: port)),
    backlog: expect(result: net.backlog(maximumPending: 32)),
  ) {
    Ok(=listener) => listener,
    Err(error) => fail(message: inspect(error)),
  }
}

let date: String = "Sat, 01 Jan 2000 00:00:00 GMT"
let reply: Response = expect(result: http.response(
  status: 200, reason: "OK", headers: [], body: bytes.fromUtf8(of: "hello"),
))

function serve(server: =Server, timeout: WaitTimeout, served: Int): Int {
  return match httpServer.next(server: server, timeout: timeout) {
    ServerFailed(=failed, _) => stop(server: failed, served: -1),
    ServerWaitTimedOut(=idle) => stop(server: idle, served: served),
    EventReady(=next, event) => match event {
      HttpRequest(connection, _) => match httpServer.respond(
        server: next, connection: connection, response: reply, date: date,
      ) {
        ActionRejected(=failed, _) => stop(server: failed, served: -1),
        ActionAccepted(=ready) => serve(
          server: ready, timeout: timeout, served: expect(result: served + 1),
        ),
      },
      _ => serve(server: next, timeout: timeout, served: served),
    },
  }
}

function stop(server: =Server, served: Int): Int {
  return match httpServer.close(server: server) | Ok(_) => served | Err(_) => -1
}

function requests(port: Int, remaining: Int, retries: Int): Check {
  if (remaining == 0) { return Passed }
  return match socket.connect(host: "127.0.0.1", port: port, timeoutMilliseconds: 2000) {
    Err(_) => if (retries == 0) {
      produce Failed
    } else {
      let Slept = expect(result: clock.sleepMilliseconds(milliseconds: 5))
      produce requests(port: port, remaining: remaining, retries: expect(result: retries - 1))
    },
    Ok(=client) => match socket.write(
      socket: client,
      contents: bytes.fromUtf8(of: "GET / HTTP/1.1\u{D}\nHost: localhost\u{D}\nConnection: close\u{D}\n\u{D}\n"),
    ) {
      SocketWriteFailed(_) => Failed,
      SocketWritten(=sent) => if (readReply(client: sent, received: bytes.empty) == Passed) {
        produce requests(port: port, remaining: expect(result: remaining - 1), retries: 0)
      } else {
        produce Failed
      },
    },
  }
}

function readReply(client: =Socket, received: Bytes): Check {
  return match socket.read(socket: client, maximumBytes: 1024) {
    SocketReadFailed(_) => Failed,
    SocketData(=next, data) => readReply(
      client: next, received: bytes.concat(left: received, right: data),
    ),
    SocketEnd(=done) => match socket.close(socket: done) {
      Err(_) => Failed,
      Ok(_) => http.formatResponse(response: reply, connection: Close, date: date) == Ok(received)
        ? Passed : Failed,
    },
  }
}

function descriptorCount(): Int {
  let path = "/dev/fd"
  let opened = openDirectory(path: *path)
  let directory = if (opened == noDirectory) {
    let proc = "/proc/self/fd"
    produce openDirectory(path: *proc)
  } else {
    produce opened
  }
  if (directory == noDirectory) { return fail(message: "cannot inspect open descriptors") }
  let count = entries(directory: directory, count: 0)
  if (closeDirectory(directory: directory).value != 0) { return fail(message: "closedir failed") }
  return count
}

function entries(directory: Directory, count: Int): Int {
  if (nextEntry(directory: directory) == noEntry) { return count }
  return entries(directory: directory, count: expect(result: count + 1))
}
