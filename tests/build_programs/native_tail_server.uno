// Native tail-control regression through the genuine optional package.
import "pkg:web/server" as web
import {
  type Config, type Error, Error, Opened,
  type RequestContext, type Transition, Transition, WaitForRequests,
} from "pkg:web/server"
import "uno:http" as http
import { Head } from "uno:http"
import "uno:bytes"
import "uno:int"
import "posix:net" as net
import "posix:io"
import "posix:env"
import { type SystemError } from "posix:system"

export async function main(): AsyncResult<Int, Error> {
  let mode = try match env.get(name: "UNO_WEB_TEST_MODE") {
    Ok(Some(value)) => Ok(value),
    Ok(None) => {
      let error = Error(operation: "fixture.config", context: "environment", message: "UNO_WEB_TEST_MODE is required")
      io.eprint(message: inspect(error))
      produce Err(error)
    },
    Err(error) => Err(Error(operation: "fixture.config", context: "environment", message: error.message)),
  }
  if (mode != "requests" && mode != "failure" && mode != "response-limit" && mode != "invalid-config" && mode != "idle") {
    let error = Error(operation: "fixture.config", context: "environment", message: "unknown UNO_WEB_TEST_MODE: " + mode)
    io.eprint(message: inspect(error))
    return Err(error)
  }
  let config = try configuration(mode: mode)
  let Opened(=running, port) = try web.open(config: config)
  io.print(message: "LISTEN " + int.toString(of: port))
  return match await web.serve(
    running: running, state: 0, handle: handle, date: timestamp,
  ) {
    Err(error) => {
      io.eprint(message: "FIXTURE_FAILED " + inspect(error))
      produce Ok(1)
    },
    Ok(state) => {
      io.print(message: "FINISHED " + int.toString(of: state))
      produce Ok(0)
    },
  }
}

function configuration(mode: String): Result<Config, Error> {
  let address = try systemResult(of: net.bindAddress(host: "127.0.0.1", port: 0))
  let capacity = try systemResult(of: net.capacity(maximumRegistrations: 8))
  let backlog = try systemResult(of: net.backlog(maximumPending: 4))
  let waitTimeout = try systemResult(of: net.waitTimeout(milliseconds: if (mode == "idle") { produce 0 } else { produce 5000 }))
  return web.config(
    address: address, capacity: capacity, backlog: backlog,
    waitTimeout: waitTimeout, idle: WaitForRequests,
    maximumResponseBytes: if (mode == "invalid-config") { produce 0 } else { produce 512 },
  )
}

function systemResult<T>(of: Result<T, SystemError>): Result<T, Error> {
  return match of {
    Ok(value) => Ok(value),
    Err(cause) => {
      let error = Error(operation: "fixture.config", context: "network configuration", message: inspect(cause))
      io.eprint(message: inspect(error))
      produce Err(error)
    },
  }
}

function timestamp(unit: void): Result<String, Error> {
  unit
  return Ok("Thu, 01 Jan 1970 00:00:00 GMT")
}

async function handle(input: RequestContext<Int>): AsyncResult<Transition<Int>, Error> {
  if (input.request.path == "/fail") {
    return Err(Error(operation: "fixture.handle", context: "/fail", message: "deliberate application failure"))
  }
  let state = try match input.request.method {
    Head => Ok(input.state),
    _ => match input.state + 1 {
      Ok(value) => Ok(value),
      Err(error) => Err(Error(operation: "fixture.handle", context: input.request.path, message: inspect(error))),
    },
  }
  let body = if (input.request.path == "/large") {
    produce largeBody(remaining: 1024, acc: "")
  } else {
    produce "request=" + int.toString(of: state)
  }
  let header = try match http.header(name: "x-application", value: "uno-web-package") {
    Ok(value) => Ok(value),
    Err(error) => Err(Error(operation: "fixture.header", context: input.request.path, message: inspect(error))),
  }
  let contentType = try match http.header(name: "content-type", value: "text/plain; charset=utf-8") {
    Ok(value) => Ok(value),
    Err(error) => Err(Error(operation: "fixture.header", context: input.request.path, message: inspect(error))),
  }
  return match http.response(status: 200, reason: "OK", headers: [header, contentType], body: bytes.fromUtf8(of: body)) {
    Err(error) => Err(Error(operation: "fixture.response", context: input.request.path, message: inspect(error))),
    Ok(response) => Ok(Transition(state: state, response: response)),
  }
}

function largeBody(remaining: Int, acc: String): String {
  if (remaining == 0) { return acc }
  return match remaining - 1 {
    Ok(next) => largeBody(remaining: next, acc: acc + "x"),
    Err(_) => acc,
  }
}
