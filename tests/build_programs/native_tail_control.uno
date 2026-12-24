// Real native tail transfer through direct, mutual and captured function calls.
import "uno:int" as int
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:string" as string
import "posix:env" as env
import "posix:io" as io
import "posix:process"

/// Report a failed expectation and end the test program with status 1.
function fail(message: String): Never {
  io.eprint(message: message)
  return process.exit(code: 1)
}

extern "<string.h>" for posix {
  type "size_t" as HostSize(value: Int)
  type "int" as HostStatus(value: Int)
  function "memcmp" as compare(left: *Bytes, right: *Bytes, length: HostSize): HostStatus
}

function freshBytes(): Bytes { return bytes.u8List(of: [0, 1, 2, 255]) }

function borrowed(remaining: Int): Int {
  if (remaining == 0) { return 42 }
  let left = freshBytes()
  let right = freshBytes()
  let result = compare(left: *left, right: *right, length: HostSize(value: 4))
  if (result.value != 0) { return 1 }
  return match remaining - 1 {
    Ok(next) => borrowed(remaining: next),
    Err(error) => fail(message: "borrow probe counter underflow: " + inspect(error)),
  }
}

function scalar(remaining: Int): Int {
  if (remaining == 0) { return 42 }
  return match remaining - 1 {
    Ok(next) => scalar(remaining: next),
    Err(error) => fail(message: "scalar counter underflow: " + inspect(error)),
  }
}

function left(remaining: Int): Int {
  if (remaining == 0) { return 42 }
  return right(remaining: remaining, first: 1, second: 2, third: 3, fourth: 4, fifth: 5)
}

function right(remaining: Int, first: Int, second: Int, third: Int, fourth: Int, fifth: Int): Int {
  if (first != 1 || second != 2 || third != 3 || fourth != 4 || fifth != 5) { return 1 }
  return match remaining - 1 {
    Ok(next) => left(remaining: next),
    Err(error) => fail(message: "mutual counter underflow: " + inspect(error)),
  }
}

function owned(remaining: Int, state: String, captured: () => String): String {
  if (remaining == 0) { return state + captured() }
  let next = match remaining - 1 {
    Ok(value) => value,
    Err(error) => fail(message: "owned counter underflow: " + inspect(error)),
  }
  let replacement = "state=" + int.toString(of: next)
  return owned(remaining: next, state: replacement, captured: captured)
}

function makeRunner(token: String): (remaining: Int) => Int {
  return (remaining: Int) => if (remaining == 0) {
    produce if (token == "captured") { produce 42 } else { produce 1 }
  } else {
    let next = match remaining - 1 {
      Ok(value) => value,
      Err(error) => fail(message: "closure counter underflow: " + inspect(error)),
    }
    produce bounce(remaining: next, run: makeRunner(token: token))
  }

}

function bounce(remaining: Int, run: (remaining: Int) => Int): Int {
  return run(remaining)
}

function wide(first: Int, second: Int, third: Int, fourth: Int, fifth: Int): Int {
  return if (first == 1 && second == 2 && third == 3 && fourth == 4 && fifth == 32) { produce 42 } else { produce 1 }
}

function makeWideRunner(token: String): (remaining: Int, first: String, second: String, third: String, fourth: String) => Int {
  return (remaining: Int, first: String, second: String, third: String, fourth: String) => if (remaining == 0) {
    produce if (token == "captured" && first == "one" && second == "two" && third == "three" && fourth == "four") { produce 42 } else { produce 1 }
  } else {
    let next = match remaining - 1 {
      Ok(value) => value,
      Err(error) => fail(message: "wide closure counter underflow: " + inspect(error)),
    }
    produce bounceWide(remaining: next, first: first, second: second, third: third, fourth: fourth, run: makeWideRunner(token: token))
  }
}

function bounceWide(remaining: Int, first: String, second: String, third: String, fourth: String, run: (remaining: Int, first: String, second: String, third: String, fourth: String) => Int): Int {
  return run(remaining, first, second, third, fourth)
}

type ProbeError = | ExpectedError

function failValue(): Result<Int, ProbeError> {
  return Err(ExpectedError)
}

function accepts(first: String, second: Int): Result<Int, ProbeError> {
  if (string.length(of: first) == 0) { return Err(ExpectedError) }
  return Ok(second)
}

function laterArgumentFails(remaining: Int): Result<Int, ProbeError> {
  return accepts(first: "owned-argument=" + int.toString(of: remaining), second: try failValue())
}

function earlyErrors(remaining: Int): Int {
  if (remaining == 0) { return 42 }
  return match laterArgumentFails(remaining: remaining) {
    Ok(value) => fail(message: "argument failure unexpectedly returned " + int.toString(of: value)),
    Err(ExpectedError) => match remaining - 1 {
      Ok(next) => earlyErrors(remaining: next),
      Err(error) => fail(message: "error probe counter underflow: " + inspect(error)),
    },
  }
}

export function main(): Int {
  let mode = match env.get(name: "UNO_TAIL_PROBE") {
    Ok(Some(value)) => value,
    Ok(None) => fail(message: "UNO_TAIL_PROBE is required"),
    Err(error) => fail(message: error.message),
  }
  let count = 1000000
  let result = if (mode == "scalar") {
    produce scalar(remaining: count)
  } else if (mode == "mutual") {
    produce left(remaining: count)
  } else if (mode == "owned") {
    let token = "captured"
    let captured = () => token
    let result = owned(remaining: count, state: "initial", captured: captured)
    produce if (result == "state=0captured") { produce 42 } else { produce 1 }
  } else if (mode == "closure") {
    produce bounce(remaining: count, run: makeRunner(token: "captured"))
  } else if (mode == "arity") {
    let reference = wide
    let referenced = reference(first: 1, second: 2, third: 3, fourth: 4, fifth: 32)
    if (referenced != 42) { produce fail(message: "five-argument function reference failed") }
    produce bounceWide(remaining: 0, first: "one", second: "two", third: "three", fourth: "four", run: makeWideRunner(token: "captured"))
  } else if (mode == "borrow") {
    produce borrowed(remaining: count)
  } else if (mode == "argument-error") {
    produce earlyErrors(remaining: count)
  } else if (mode == "closure-wide") {
    produce bounceWide(remaining: count, first: "one", second: "two", third: "three", fourth: "four", run: makeWideRunner(token: "captured"))
  } else {
    produce fail(message: "unknown UNO_TAIL_PROBE: " + mode)
  }
  if (result != 42) { return result }
  io.print(message: "PASS native tail " + mode + " " + int.toString(of: count))
  return 0
}
