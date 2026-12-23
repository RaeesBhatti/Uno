// posix:thread — one operating-system thread per value, always joined.
//
// Use a thread for work that runs until told to stop, such as a reactor loop.
// For batches of finite jobs use posix:parallel.

import "posix:system" as system
import { type SystemError } from "posix:system"

type ThreadRepresentation = ThreadRepresentation
type ThreadState = { ThreadRepresentation } of ThreadRepresentation

extern "rt:posix/concurrency" {
  function threadSpawn<T>(name: String, run: () => T): Result<ThreadState, Int>
  function threadJoin<T>(state: ThreadState): Result<T, Int>
}

/// A started thread. It is linear, so every thread is joined.
export type =Thread<T> = Thread(private state: ThreadState)

/// Start `run` on a new thread, or fail without running it. `run` cannot
/// capture linear values: open resources inside it, or pass a channel ticket.
/// Debuggers and process monitors show `name`, cut to the host's limit (15
/// bytes on Linux). `UNO_STACK_SIZE` sets the thread's stack size.
export function spawn<T>(name: String, run: () => T): Result<=Thread<T>, SystemError> {
  return match threadSpawn(name: name, run: run) {
    Ok(state) => Ok(Thread(state: state)),
    Err(code) => Err(system.fromHostErrno(
      operation: "thread.spawn",
      subject: Some(name),
      code: code,
      message: "Could not start thread " + name,
    )),
  }
}

/// Wait for the thread to finish and take its result.
export function join<T>(thread: =Thread<T>): Result<T, SystemError> {
  let Thread(state) = thread
  return match threadJoin(state: state) {
    Ok(value) => Ok(value),
    Err(code) => Err(system.fromHostErrno(
      operation: "thread.join",
      subject: None,
      code: code,
      message: "Could not join thread",
    )),
  }
}
