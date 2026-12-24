// R-NO-DISCARD: `void` and `Never` are the only discardable types, in every
// statement position.
import "uno:log" as log

type Outcome = Done | Pending

type Failure = Failure(message: String)

type Point = Point(x: Int, y: Int)

let _ = announce(message: "loaded")

function announce(message: String): void {
  return log.info(message)
}

function require(condition: Bool): Result<void, Failure> {
  return condition ? Ok(void) : Err(Failure(message: "required"))
}

function stop(reason: String): Never {
  return panic(reason)
}

function observe(outcome: Outcome, ready: Bool): void {
  match outcome {
    Done => announce(message: "done"),
    Pending => void,
  }
  match outcome {
    Done => { announce(message: "done") },
    Pending => if (ready) { announce(message: "ready") },
  }
  if (ready) {
    log.warn(message: "ready")
  } else {
    stop(reason: "never ready")
  }
  ready ? announce(message: "yes") : void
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
  observe(outcome: Done, ready: true)
  handled(result: Ok(1))
  try require(condition: true)
  return Ok(sum(point: Point(x: 0, y: 1), values: [1]))
}
