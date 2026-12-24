import "posix:env" as fixtureEnv
// Real child execution through the tooling policy and canonical binary capture.
import "file:../../tools/lib.uno" as tools
import "uno:bytes" as bytes
import "uno:string" as string
import "posix:process" as process
import "posix:path" as path
import { type Path } from "posix:path"
import {
  Capture, Exited, Signaled, ExactEnvironment, AtDirectory, RunInput, RunClosedInput,
} from "posix:process"
import { SystemError, InvalidInput, ResourceLimit } from "posix:system"
import "uno:log"

type TestFailure = TestFailure(message: String)

function directory(): Result<Path, TestFailure> {
  let tempRoot = match fixtureEnv.get(name: "TMPDIR") { Ok(Some(value)) => value, _ => try Err(TestFailure(message: "fixture requires TMPDIR")) }
  return Ok(match path.fromString(value: tempRoot) {
    Err(error) => try Err(TestFailure(message: error.message)),
    Ok(value) => value,
  })
}

function checks(): Result<Int, TestFailure> {
  match process.command(program: "", arguments: []) {
    Err(SystemError(InvalidInput, "process.searchPath", _, _, _)) => void,
    Err(error) => try Err(TestFailure(message: "wrong command program error: " + inspect(error))),
    Ok(_) => try Err(TestFailure(message: "empty command program accepted")),
  }
  match process.command(program: "/bin/sh", arguments: ["\u{0}"]) {
    Err(SystemError(InvalidInput, "process.argument", _, _, _)) => void,
    Err(error) => try Err(TestFailure(message: "wrong command argument error: " + inspect(error))),
    Ok(_) => try Err(TestFailure(message: "NUL command argument accepted")),
  }
  let input = bytes.u8List(of: [0, 255, 65])
  let capture = tools.runCaptureBounded(
    cmd: "/bin/sh", args: ["-c", "test \"$PWD\" = \"$1\" || exit 9; /bin/cat; printf diagnostic >&2; exit 7", "uno-capture-cwd", path.display(path: try directory())],
    seconds: 2, environment: ExactEnvironment(variables: []), workingDirectory: AtDirectory(path: try directory()),
    input: RunInput(bytes: input), stdoutBytes: 3, stderrBytes: 10,
  )
  match capture {
    Ok(Capture(Exited(7), stdout, stderr)) => {
      if (stdout != input || stderr != bytes.fromUtf8(of: "diagnostic")) { try Err(TestFailure(message: "process capture contract assertion 1 failed")) }
    },
    Err(error) => try Err(TestFailure(message: "binary/stdin/context child failed: " + error.message)),
    Ok(other) => try Err(TestFailure(message: "unexpected capture: " + inspect(other))),
  }
  match tools.runCaptureBounded(
    cmd: "/bin/sh", args: ["-c", "kill -TERM $$"], seconds: 2,
    environment: ExactEnvironment(variables: []), workingDirectory: AtDirectory(path: try directory()),
    input: RunClosedInput, stdoutBytes: 0, stderrBytes: 0,
  ) {
    Ok(Capture(Signaled(signal), _, _)) => if (tools.exitCode(status: Signaled(signal: signal)) != 143) { try Err(TestFailure(message: "process capture contract assertion 2 failed")) },
    Err(error) => try Err(TestFailure(message: "signal child failed: " + error.message)),
    Ok(other) => try Err(TestFailure(message: "signal status was lost: " + inspect(other))),
  }
  match tools.runCaptureBounded(
    cmd: "/bin/sh", args: [], seconds: 0,
    environment: ExactEnvironment(variables: []), workingDirectory: AtDirectory(path: try directory()),
    input: RunClosedInput, stdoutBytes: 0, stderrBytes: 0,
  ) {
    Err(SystemError(InvalidInput, "process.runTimeout", _, _, _)) => void,
    Err(error) => try Err(TestFailure(message: "wrong invalid timeout error: " + inspect(error))),
    Ok(_) => { try Err(TestFailure(message: "process capture contract assertion 3 failed")) },
  }
  match tools.runCaptureBounded(
    cmd: "/bin/sh", args: ["-c", "printf diagnostic >&2; /bin/sleep 2"], seconds: 1,
    environment: ExactEnvironment(variables: []), workingDirectory: AtDirectory(path: try directory()),
    input: RunClosedInput, stdoutBytes: 0, stderrBytes: 10,
  ) {
    Err(SystemError(ResourceLimit, _, _, _, message)) => if (!string.contains(of: message, substring: "diagnostic")) { try Err(TestFailure(message: "process capture contract assertion 4 failed")) },
    Err(error) => try Err(TestFailure(message: "wrong time limit error: " + inspect(error))),
    Ok(_) => { try Err(TestFailure(message: "process capture contract assertion 5 failed")) },
  }
  match tools.runCaptureBounded(
    cmd: "/bin/sh", args: ["-c", "printf diagnostic >&2; printf abc"], seconds: 2,
    environment: ExactEnvironment(variables: []), workingDirectory: AtDirectory(path: try directory()),
    input: RunClosedInput, stdoutBytes: 1, stderrBytes: 10,
  ) {
    Err(SystemError(ResourceLimit, _, _, _, message)) => if (!string.contains(of: message, substring: "StdoutLimitExceeded")) { try Err(TestFailure(message: "process capture contract assertion 6 failed")) },
    Err(error) => try Err(TestFailure(message: "wrong output limit error: " + inspect(error))),
    Ok(_) => { try Err(TestFailure(message: "process capture contract assertion 7 failed")) },
  }
  return Ok(0)
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}
