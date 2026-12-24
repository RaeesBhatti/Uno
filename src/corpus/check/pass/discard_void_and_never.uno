// R-NO-DISCARD: `void` and `Never` are the only discardable types, in every
// statement position.
import "uno:log" as log
import "posix:process" as process

type Outcome = Done | Pending

type Readiness = Ready | Waiting

type Failure = Failure(message: String)

type Point = Point(x: Int, y: Int)

let _ = announce(message: "loaded")

function announce(message: String): void {
  return log.info(message)
}

function require(readiness: Readiness): Result<void, Failure> {
  return readiness == Ready ? Ok(void) : Err(Failure(message: "required"))
}

function stop(reason: String): Never {
  log.error(message: reason)
  return process.exit(code: 1)
}

function observe(outcome: Outcome, readiness: Readiness): void {
  match outcome {
    Done => announce(message: "done"),
    Pending => void,
  }
  match outcome {
    Done => { announce(message: "done") },
    Pending => if (readiness == Ready) { announce(message: "ready") },
  }
  if (readiness == Ready) {
    log.warn(message: "ready")
  } else {
    stop(reason: "never ready")
  }
  readiness == Ready ? announce(message: "yes") : void
  return void
}

function handled(result: Result<Int, Failure>): void {
  match result {
    Ok(_) => void,
    Err(_) => void,
  }
  return void
}

/// Wildcards inside a pattern ignore part of a value the program handles.
function sum(point: Point, values: List<Int>): Int {
  let Point(x, _) = point
  return match values {
    [_, ...rest] => rest == [] ? x : 0,
    [] => 0,
  }
}

export function main(): Result<Int, Failure> {
  let _ = announce(message: "started")
  announce(message: "running")
  observe(outcome: Done, readiness: Ready)
  handled(result: Ok(1))
  try require(readiness: Ready)
  return Ok(sum(point: Point(x: 0, y: 1), values: [1]))
}
