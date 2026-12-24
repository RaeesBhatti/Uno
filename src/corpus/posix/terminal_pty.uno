import "posix:env" as fixtureEnv
import "uno:bytes"
import "uno:list" as list
import "uno:string"
import "posix:path"
import { type Path } from "posix:path"
import "posix:process" as process
import {
  type =Process,
  type ExitStatus,
  type Argument,
  Command,
  AtDirectory,
  InheritEnvironmentWith,
  BlockUntilExit,
  Exited,
  StillRunning,
  WaitFailed,
  Finished,
  ControlAccepted,
  ControlFailed,
  ForceTermination,
} from "posix:process"
import "posix:io/fd" as stream
import {
  type =ReadStream,
  type =WriteStream,
  StreamWriteProgress,
  StreamWriteWouldBlock,
  StreamWriteFailed,
  StreamData,
  StreamEnd,
  StreamReadWouldBlock,
  StreamReadFailed,
  ReadStreamReady,
  ReadStreamWaitTimedOut,
  ReadStreamWaitFailed,
  StreamClosed,
  StreamCloseFailed,
  type CloseStep,
} from "posix:io/fd"
import "posix:terminal" as terminal
import { type SystemError } from "posix:system"
import {
  type =TerminalControl,
  type =TerminalProcess,
  TerminalRequest,
  TerminalProcess,
  TerminalResized,
  TerminalResizeFailed,
  TerminalSpawned,
  TerminalSpawnedWithCleanupErrors,
  TerminalSpawnRejected,
  TerminalSpawnCleanupFailed,
} from "posix:terminal"
import "posix:io"

/// Report a failed expectation and end the test program with status 1.
function fail(message: String): Never {
  io.eprint(message: message)
  return process.exit(code: 1)
}

function requireClosed(step: CloseStep): void {
  return match step {
    StreamClosed => void,
    StreamCloseFailed(error) => fail(message: "stream close failed: " + error.message),
  }
}

export function main(): Int {
  let tempRoot = match fixtureEnv.get(name: "TMPDIR") { Ok(Some(value)) => value, _ => fail(message: "fixture requires TMPDIR") }
  let shell = match process.searchPath(name: "sh") {
    Err(error) => fail(message: error.message),
    Ok(found) => found,
  }
  let root = requiredPath(value: tempRoot)
  let environment = match process.environmentVariable(
    name: "UNO_TERMINAL",
    value: "inherited-with-override",
  ) {
    Err(error) => fail(message: error.message),
    Ok(found) => found,
  }
  let commandFlag = requiredArgument(value: "-c")
  let script = requiredArgument(
    value: "printf 'ready env:%s\\n' \"$UNO_TERMINAL\"; read value; printf 'got:%s\\n' \"$value\"",
  )
  let dimensions = match terminal.dimensions(columns: 80, rows: 24) {
    Err(error) => fail(message: error.message),
    Ok(found) => found,
  }
  return match terminal.spawn(request: TerminalRequest(
    command: Command(
      program: shell,
      arguments: [commandFlag, script],
    ),
    environment: InheritEnvironmentWith(overrides: [environment]),
    workingDirectory: AtDirectory(path: root),
    dimensions: dimensions,
  )) {
    TerminalSpawnRejected(error) => fail(message: error.message),
    TerminalSpawnCleanupFailed(=child, errors) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: "terminal_pty.spawn",
    ),
    TerminalSpawned(=spawned) => drive(terminalProcess: spawned),
    TerminalSpawnedWithCleanupErrors(=spawned, _) => drive(
      terminalProcess: spawned,
    ),
  }
}

function drive(terminalProcess: =TerminalProcess): Int {
  let TerminalProcess(
    process: =child,
    id: _,
    input: =input,
    output: =output,
    control: =control,
  ) = terminalProcess
  let resizedDimensions = match terminal.dimensions(columns: 100, rows: 30) {
    Err(error) => fail(message: error.message),
    Ok(found) => found,
  }
  let =resized = terminal.resize(control: control, dimensions: resizedDimensions)
  return match resized {
    TerminalResizeFailed(=nextControl, _) => cleanupRunning(
      child: child,
      input: input,
      output: output,
      control: nextControl,
      code: 11,
    ),
    TerminalResized(=nextControl) => sendInput(
      child: child,
      input: input,
      output: output,
      control: nextControl,
    ),
  }
}

function sendInput(
  child: =Process,
  input: =WriteStream,
  output: =ReadStream,
  control: =TerminalControl,
): Int {
  let =step = stream.write(stream: input, contents: bytes.fromUtf8(of: "hello\n"))
  return match step {
    StreamWriteProgress(=nextInput, count) => if (count == 6) {
      requireClosed(step: stream.close(stream: nextInput))
      produce collectOutput(
        child: child,
        output: output,
        control: control,
        collected: "",
        attemptsRemaining: 20,
      )
    } else {
      produce cleanupRunning(
        child: child,
        input: nextInput,
        output: output,
        control: control,
        code: 12,
      )
    },
    StreamWriteWouldBlock(=nextInput) => cleanupRunning(
      child: child,
      input: nextInput,
      output: output,
      control: control,
      code: 13,
    ),
    StreamWriteFailed(=nextInput, _) => cleanupRunning(
      child: child,
      input: nextInput,
      output: output,
      control: control,
      code: 14,
    ),
  }
}

function collectOutput(
  child: =Process,
  output: =ReadStream,
  control: =TerminalControl,
  collected: String,
  attemptsRemaining: Int,
): Int {
  let timeout = match stream.waitTimeout(milliseconds: 100) {
    Err(error) => fail(message: error.message),
    Ok(found) => found,
  }
  let =waited = stream.waitReadable(stream: output, timeout: timeout)
  return match waited {
    ReadStreamReady(=readyOutput) => readOutput(
      child: child,
      output: readyOutput,
      control: control,
      collected: collected,
      attemptsRemaining: attemptsRemaining,
    ),
    ReadStreamWaitTimedOut(=nextOutput) => if (attemptsRemaining > 0) {
      let remaining = match attemptsRemaining - 1 | Err(_) => 0 | Ok(found) => found
      produce collectOutput(
        child: child,
        output: nextOutput,
        control: control,
        collected: collected,
        attemptsRemaining: remaining,
      )
    } else {
      produce cleanupOutputFailure(
        child: child,
        output: nextOutput,
        control: control,
        code: 18,
      )
    },
    ReadStreamWaitFailed(=nextOutput, _) => cleanupOutputFailure(
      child: child,
      output: nextOutput,
      control: control,
      code: 19,
    ),
  }
}

function readOutput(
  child: =Process,
  output: =ReadStream,
  control: =TerminalControl,
  collected: String,
  attemptsRemaining: Int,
): Int {
  let =step = stream.read(stream: output, maximumBytes: 4096)
  return match step {
    StreamData(=nextOutput, contents) => {
      let text = match bytes.toUtf8(of: contents) | None => "" | Some(found) => found
      let combined = collected + text
      produce if (contains(text: combined, needle: "ready") == 1 &&
        contains(text: combined, needle: "got:hello") == 1) {
        produce finish(
          child: child,
          output: nextOutput,
          control: control,
          collected: combined,
        )
      } else {
        produce collectOutput(
          child: child,
          output: nextOutput,
          control: control,
          collected: combined,
          attemptsRemaining: attemptsRemaining,
        )
      }
    },
    StreamEnd(=nextOutput) => finish(
      child: child,
      output: nextOutput,
      control: control,
      collected: collected,
    ),
    StreamReadWouldBlock(=nextOutput) => collectOutput(
      child: child,
      output: nextOutput,
      control: control,
      collected: collected,
      attemptsRemaining: attemptsRemaining,
    ),
    StreamReadFailed(=nextOutput, _) => cleanupOutputFailure(
      child: child,
      output: nextOutput,
      control: control,
      code: 20,
    ),
  }
}

function finish(
  child: =Process,
  output: =ReadStream,
  control: =TerminalControl,
  collected: String,
): Int {
  return match process.wait(process: child, mode: BlockUntilExit) {
    StillRunning(=next) => abortFinishFailure(
      child: next,
      output: output,
      control: control,
      errors: [],
      operation: "terminal_pty.wait returned StillRunning for BlockUntilExit",
    ),
    WaitFailed(=next, error) => abortFinishFailure(
      child: next,
      output: output,
      control: control,
      errors: [error],
      operation: "terminal_pty.wait failed",
    ),
    Finished(status) => closeFinished(
      output: output,
      control: control,
      code: match status {
        Exited(0) => if (contains(text: collected, needle: "ready") == 1 &&
          contains(text: collected, needle: "env:inherited-with-override") == 1 &&
          contains(text: collected, needle: "got:hello") == 1) { produce 0 } else { produce 15 },
        _ => 16,
      },
    ),
  }
}

function cleanupOutputFailure(
  child: =Process,
  output: =ReadStream,
  control: =TerminalControl,
  code: Int,
): Int {
  let outputCode = match stream.close(stream: output) | StreamClosed => 0 | StreamCloseFailed(_) => 1
  let controlCode = match terminal.closeControl(control: control) | Ok(_) => 0 | Err(_) => 1
  let nextCode = if (outputCode == 0 && controlCode == 0) { produce code } else { produce 90 }
  return match process.signal(process: child, signal: ForceTermination) {
    ControlAccepted(=next) => reapFailure(child: next, code: nextCode),
    ControlFailed(=next, _) => reapFailure(child: next, code: nextCode),
  }
}

function closeFinished(
  output: =ReadStream,
  control: =TerminalControl,
  code: Int,
): Int {
  let outputCode = match stream.close(stream: output) {
    StreamClosed => 0,
    StreamCloseFailed(_) => 1,
  }
  let controlCode = match terminal.closeControl(control: control) {
    Ok(_) => 0,
    Err(_) => 1,
  }
  return if (outputCode == 0 && controlCode == 0) { produce code } else { produce 90 }
}

function cleanupRunning(
  child: =Process,
  input: =WriteStream,
  output: =ReadStream,
  control: =TerminalControl,
  code: Int,
): Int {
  let inputCode = match stream.close(stream: input) | StreamClosed => 0 | StreamCloseFailed(_) => 1
  let outputCode = match stream.close(stream: output) | StreamClosed => 0 | StreamCloseFailed(_) => 1
  let controlCode = match terminal.closeControl(control: control) | Ok(_) => 0 | Err(_) => 1
  let nextCode = if (inputCode == 0 && outputCode == 0 && controlCode == 0) {
    produce code
  } else {
    produce 91
  }
  return match process.signal(process: child, signal: ForceTermination) {
    ControlAccepted(=next) => reapFailure(child: next, code: nextCode),
    ControlFailed(=next, _) => reapFailure(child: next, code: nextCode),
  }
}

function reapFailure(child: =Process, code: Int): Int {
  return match process.wait(process: child, mode: BlockUntilExit) {
    StillRunning(=next) => process.abortAfterCleanupFailure(
      process: next,
      errors: [],
      operation: "terminal_pty.reap returned StillRunning for BlockUntilExit",
    ),
    WaitFailed(=next, error) => process.abortAfterCleanupFailure(
      process: next,
      errors: [error],
      operation: "terminal_pty.reap failed",
    ),
    Finished(_) => code,
  }
}

function abortFinishFailure(
  child: =Process,
  output: =ReadStream,
  control: =TerminalControl,
  errors: List<SystemError>,
  operation: String,
): Never {
  let afterOutput = match stream.close(stream: output) {
    StreamClosed => errors,
    StreamCloseFailed(error) => list.prepend(item: error, onto: errors),
  }
  let allErrors = match terminal.closeControl(control: control) {
    Ok(_) => afterOutput,
    Err(error) => list.prepend(item: error, onto: afterOutput),
  }
  return process.abortAfterCleanupFailure(
    process: child,
    errors: allErrors,
    operation: operation,
  )
}

function contains(text: String, needle: String): Int {
  return containsFrom(text: text, needle: needle, at: 0)
}

function containsFrom(text: String, needle: String, at: Int): Int {
  let length = string.length(of: text)
  let width = string.length(of: needle)
  if (at > match length - width | Err(_) => 0 | Ok(found) => found) {
    return 0
  }
  let end = match at + width | Err(_) => length | Ok(found) => found
  return if (string.slice(of: text, from: at, to: end) == needle) {
    produce 1
  } else {
    let next = match at + 1 | Err(_) => length | Ok(found) => found
    produce containsFrom(text: text, needle: needle, at: next)
  }
}

function requiredPath(value: String): Path {
  return match path.fromString(value: value) {
    Err(error) => fail(message: error.message),
    Ok(found) => found,
  }
}

function requiredArgument(value: String): Argument {
  return match process.argument(value: value) {
    Err(error) => fail(message: error.message),
    Ok(found) => found,
  }
}
