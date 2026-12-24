// Shared helpers for Uno POSIX tooling (replaces bash scripts).

import "uno:list"
import "uno:string"
import "uno:int"
import "posix:io"
import { Present, Missing } from "posix:fs"
import "posix:env"
import "posix:process"
import "file:../src/host_fs.uno" as hostFs
import {
  type Capture, type Command, type ExitStatus, Capture, type Environment, type WorkingDirectory, type RunInput,
  InheritEnvironment, InheritWorkingDirectory, RunClosedInput, RunRequest,
  ChildProcess, Exited, Signaled, RunStatusFinished, RunStatusWaitFailed,
  RunStatusFinishedWithCleanupErrors, RunStatusWaitFailedWithCleanupErrors,
} from "posix:process"
import { type SystemError } from "posix:system"
import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes

export type Pred = | Yes | No

type ContainsStep =
  | ContainsFound
  | ContainsAbsent
  | ContainsContinue(at: Int)

export function startsWith(s: String, prefix: String): Pred {
  let n = string.length(of: prefix)
  let m = string.length(of: s)
  if (n > m) {
    return No
  } else if (string.slice(of: s, from: 0, to: n) == prefix) {
    return Yes
  } else {
    return No
  }
}

export function contains(s: String, needle: String): Pred {
  let nlen = string.length(of: needle)
  let slen = string.length(of: s)
  if (nlen == 0) {
    return Yes
  } else if (nlen > slen) {
    return No
  } else {
    return containsChunks(s: s, needle: needle, at: 0, maximum: match slen - nlen {
      Ok(v) => v,
      Err(_) => 0,
    })
  }
}

function containsChunks(s: String, needle: String, at: Int, maximum: Int): Pred {
  return match containsChunk(
    s: s,
    needle: needle,
    at: at,
    maximum: maximum,
    fuel: 4096,
  ) {
    ContainsFound => Yes,
    ContainsAbsent => No,
    ContainsContinue(at: next) => containsChunks(
      s: s,
      needle: needle,
      at: next,
      maximum: maximum,
    ),
  }
}

function containsChunk(
  s: String,
  needle: String,
  at: Int,
  maximum: Int,
  fuel: Int,
): ContainsStep {
  if (at > maximum) {
    return ContainsAbsent
  }
  let nlen = string.length(of: needle)
  let slice = string.slice(of: s, from: at, to: match at + nlen {
    Ok(v) => v,
    Err(_) => string.length(of: s),
  })
  if (slice == needle) {
    return ContainsFound
  }
  let next = match at + 1 {
    Ok(v) => v,
    Err(_) => at,
  }
  if (fuel <= 1) {
    return ContainsContinue(at: next)
  } else {
    return containsChunk(
      s: s,
      needle: needle,
      at: next,
      maximum: maximum,
      fuel: match fuel - 1 { Ok(v) => v, Err(_) => 1 },
    )
  }
}

export function trim(s: String): String {
  return trimRight(s: trimLeft(s: s))
}

function trimLeft(s: String): String {
  let n = string.length(of: s)
  return trimLeftGo(s: s, i: 0, n: n)
}

function trimLeftGo(s: String, i: Int, n: Int): String {
  if (i >= n) {
    return ""
  } else {
    let ch = string.slice(of: s, from: i, to: match i + 1 {
      Ok(v) => v,
      Err(_) => n,
    })
    if (ch == " " || ch == "\n" || ch == "\u{D}" || ch == "\t") {
      return trimLeftGo(
        s: s,
        i: match i + 1 {
          Ok(v) => v,
          Err(_) => i,
        },
        n: n,
      )
    } else {
      return string.slice(of: s, from: i, to: n)
    }
  }
}

function trimRight(s: String): String {
  let n = string.length(of: s)
  return trimRightGo(s: s, n: n)
}

function trimRightGo(s: String, n: Int): String {
  if (n <= 0) {
    return ""
  } else {
    let i = match n - 1 {
      Ok(v) => v,
      Err(_) => 0,
    }
    let ch = string.slice(of: s, from: i, to: n)
    if (ch == " " || ch == "\n" || ch == "\u{D}" || ch == "\t") {
      return trimRightGo(s: s, n: i)
    } else {
      return string.slice(of: s, from: 0, to: n)
    }
  }
}

/// Split LF-delimited text, dropping the final empty segment and a CR before LF.
/// Byte offsets keep each source scan linear and avoid per-character recursion.
export function lines(s: String): List<String> {
  return splitLines(contents: bytes.fromUtf8(of: s), start: 0, reversed: [])
}

function splitLines(contents: Bytes, start: Int, reversed: List<String>): List<String> {
  return match bytes.indexOf(in: contents, needle: bytes.u8(of: 10), from: start) {
    None => if (start == bytes.length(of: contents)) {
      produce list.reverse(of: reversed)
    } else {
      let finalLine = outputText(contents: bytes.slice(of: contents, from: start, to: bytes.length(of: contents)), operation: "tools.lines final segment")
      produce list.reverse(of: list.prepend(item: finalLine, onto: reversed))
    },
    Some(end) => {
      let cleanEnd = if (end > start) {
        let previous = match end - 1 { Ok(value) => value, Err(_) => start }
        produce match bytes.readU8(of: contents, at: previous) {
          Ok(13) => previous,
          Ok(_) => end,
          Err(_) => end,
        }
      } else { produce end }
      let line = outputText(contents: bytes.slice(of: contents, from: start, to: cleanEnd), operation: "tools.lines segment")
      let next = match end + 1 { Ok(value) => value, Err(_) => end }
      produce splitLines(contents: contents, start: next, reversed: list.prepend(item: line, onto: reversed))
    },
  }
}

/// Index of first ASCII space, or -1.
function indexOfSpace(s: String): Int {
  return indexOfSpaceGo(s: s, i: 0)
}

function indexOfSpaceGo(s: String, i: Int): Int {
  let n = string.length(of: s)
  if (i >= n) {
    return -1
  } else {
    let ch = string.slice(of: s, from: i, to: match i + 1 {
      Ok(v) => v,
      Err(_) => n,
    })
    if (ch == " " || ch == "\t") {
      return i
    } else {
      return indexOfSpaceGo(
        s: s,
        i: match i + 1 {
          Ok(v) => v,
          Err(_) => i,
        },
      )
    }
  }
}

/// First whitespace-separated field.
export function firstField(s: String): String {
  let t = trim(s: s)
  let sp = indexOfSpace(s: t)
  if (sp < 0) {
    return t
  } else {
    return string.slice(of: t, from: 0, to: sp)
  }
}

export function secondField(s: String): String {
  let t = trim(s: s)
  let sp = indexOfSpace(s: t)
  if (sp < 0) {
    return ""
  } else {
    return trim(s: string.slice(of: t, from: match sp + 1 {
      Ok(v) => v,
      Err(_) => sp,
    }, to: string.length(of: t)))
  }
}

/// Convert a child observation to the conventional CLI exit status. Signal
/// numbers are small; 255 stands for one that could not be represented.
export function exitCode(status: ExitStatus): Int {
  return match status {
    Exited(code) => code,
    Signaled(signal) => match 128 + signal {
      Ok(code) => code,
      Err(_) => 255,
    },
  }
}

/// Decode output as text. Output that is not UTF-8 is described instead, with
/// its bytes, so it reads as a failure and matches no expected text.
export function outputText(contents: Bytes, operation: String): String {
  return match bytes.toUtf8(of: contents) {
    Some(text) => text,
    None => operation + ": process output is not valid UTF-8; bytes=" + inspect(contents),
  }
}

/// Diagnostic capture requires every execution and resource choice.
export function runCaptureBounded(
  cmd: String, args: List<String>, seconds: Int,
  environment: Environment, workingDirectory: WorkingDirectory, input: RunInput,
  stdoutBytes: Int, stderrBytes: Int,
): Result<Capture, SystemError> {
  return match process.command(program: cmd, arguments: args) {
    Err(error) => Err(error),
    Ok(command) => match process.runTimeout(milliseconds: milliseconds(seconds: seconds)) {
      Err(error) => Err(error),
      Ok(timeout) => match process.outputLimit(bytes: stdoutBytes) {
        Err(error) => Err(error),
        Ok(stdoutLimit) => match process.outputLimit(bytes: stderrBytes) {
          Err(error) => Err(error),
          Ok(stderrLimit) => match process.run(request: RunRequest(
              command: command, environment: environment, workingDirectory: workingDirectory,
              input: input, timeout: timeout, stdoutLimit: stdoutLimit, stderrLimit: stderrLimit,
          )) {
            Err(error) => Err(error),
            Ok(=outcome) => process.completedCapture(outcome: outcome, operation: "tools command " + cmd),
          },
        },
      },
    },
  }
}

/// A duration too long to express in milliseconds stays far above the limit
/// that `process.runTimeout` accepts, so it is rejected there.
function milliseconds(seconds: Int): Int {
  return match seconds * 1000 {
    Ok(value) => value,
    Err(_) => seconds,
  }
}

/// Exit status for a command that could not run at all, as shells report it.
let notRun = 127

function commandNotRun(message: String): Int {
  io.eprint(message: "error: " + message)
  return notRun
}

/// Tool commands have a deliberate five-minute, 4 MiB diagnostic policy. A
/// command that cannot run is reported and counts as exit status 127.
export function runExit(cmd: String, args: List<String>): Int {
  return runExitBounded(cmd: cmd, args: args, seconds: 300)
}

export function runExitBounded(cmd: String, args: List<String>, seconds: Int): Int {
  return match runCaptureBounded(
    cmd: cmd, args: args, seconds: seconds,
    environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory, input: RunClosedInput,
    stdoutBytes: 4194304, stderrBytes: 4194304,
  ) {
    Err(error) => commandNotRun(message: "cannot execute " + cmd + ": " + error.message),
    Ok(Capture(status, _, stderr)) => {
      let code = exitCode(status: status)
      if (code != 0) { io.eprint(message: cmd + " failed: " + inspect(status) + "; stderr=" + outputText(contents: stderr, operation: cmd + " stderr")) }
      produce code
    },
  }
}

/// Inherited streams require an external timer because runInherited is unbounded.
/// The timeout command is an explicit PATH program; missing installation is an error.
export function runInheritBounded(cmd: String, args: List<String>, seconds: Int): Int {
  let request = match process.runTimeout(milliseconds: milliseconds(seconds: seconds)) {
    Err(error) => Err(error),
    Ok(_) => process.command(program: "timeout", arguments: list.prepend(
      item: "--kill-after=2s",
      onto: list.prepend(item: intStr(n: seconds) + "s", onto: list.prepend(item: cmd, onto: args)),
    )),
  }
  return match request {
    Err(error) => commandNotRun(message: "invalid inherited command " + cmd + ": " + error.message),
    Ok(command) => runInheritedCommand(cmd: cmd, command: command),
  }
}

function runInheritedCommand(cmd: String, command: Command): Int {
  return match process.runInherited(command: command, environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory, family: ChildProcess) {
    Err(error) => commandNotRun(message: "cannot execute inherited command " + cmd + ": " + error.message),
    Ok(RunStatusFinished(status)) => exitCode(status: status),
    Ok(RunStatusFinishedWithCleanupErrors(status, errors)) => commandNotRun(
      message: cmd + " completed with cleanup errors: " + inspect(status) + "; " + inspect(errors),
    ),
    Ok(RunStatusWaitFailed(=child, error)) => process.abortAfterCleanupFailure(process: child, errors: [error], operation: "tools inherited " + cmd),
    Ok(RunStatusWaitFailedWithCleanupErrors(=child, error, errors)) => process.abortAfterCleanupFailure(process: child, errors: list.prepend(item: error, onto: errors), operation: "tools inherited " + cmd),
  }
}

/// Trimmed standard output of a command that succeeded. A failure is reported
/// on standard error and yields "", which callers treat as failure.
export function runStdoutBounded(cmd: String, args: List<String>, seconds: Int): String {
  return match runCaptureBounded(
    cmd: cmd, args: args, seconds: seconds,
    environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory, input: RunClosedInput,
    stdoutBytes: 4194304, stderrBytes: 4194304,
  ) {
    Err(error) => {
      io.eprint(message: "error: cannot capture " + cmd + ": " + error.message)
      produce ""
    },
    Ok(Capture(Exited(0), stdout, _)) => trim(s: outputText(contents: stdout, operation: cmd)),
    Ok(Capture(status, stdout, stderr)) => {
      io.eprint(message: cmd + " failed: " + inspect(status) + "; stdout=" + inspect(stdout)
        + "; stderr=" + outputText(contents: stderr, operation: cmd + " stderr"))
      produce ""
    },
  }
}

export function runStdout(cmd: String, args: List<String>): String {
  return runStdoutBounded(cmd: cmd, args: args, seconds: 300)
}

export function mkdirp(path: String): Int {
  return runExit(cmd: "mkdir", args: ["-p", path])
}

export function rmrf(path: String): Int {
  return runExit(cmd: "rm", args: ["-rf", path])
}

function removeTemp(path: String): void {
  if (runExit(cmd: "rm", args: ["-f", path]) != 0) {
    io.eprint(message: "warning: could not remove temporary file " + path)
  }
  return void
}

export function cp(from: String, to: String): Int {
  // Never truncate a destination executable in place. Editors commonly keep
  // the installed Uno LSP mapped while build-all promotes a new compiler;
  // mutating that live Mach-O inode makes macOS kill later launches during
  // code-signature validation. A same-directory rename is atomic and leaves
  // existing processes on the old inode.
  let temp = runStdoutBounded(
    cmd: "mktemp",
    args: [to + ".tmp.XXXXXX"],
    seconds: 10,
  )
  if (string.length(of: temp) == 0) {
    io.eprint(message: "atomic copy failed to create sibling temp for " + to)
    return 2
  } else {
    let copied = runExit(cmd: "cp", args: ["-p", from, temp])
    if (copied != 0) {
      removeTemp(path: temp)
      io.eprint(message: "atomic copy failed: " + from + " → " + to)
      return copied
    } else {
      let moved = runExit(cmd: "mv", args: ["-f", temp, to])
      if (moved != 0) {
        removeTemp(path: temp)
        io.eprint(message: "atomic copy rename failed: " + temp + " → " + to)
        return moved
      } else {
        return 0
      }
    }
  }
}

export function chmodX(path: String): Int {
  return runExit(cmd: "chmod", args: ["+x", path])
}

/// Create a unique temp directory, or report why not and return "".
export function tmpDir(prefix: String): String {
  return runStdoutBounded(cmd: "mktemp", args: ["-d", "-t", prefix + ".XXXXXX"], seconds: 10)
}

export function fileExists(path: String): Pred {
  return match hostFs.presence(file: path) {
    Ok(Present) => Yes,
    Ok(Missing) => No,
    Err(error) => {
      io.eprint(message: "error: cannot inspect " + path + ": " + error.message)
      produce No
    },
  }
}

/// argv without the process name (for shebang scripts: user args only after run).
export function scriptArgs(unused: Int): List<String> {
  return match env.args(unused: unused) {
    Ok(found) => match list.tail(of: found) {
      None => [],
      Some(t) => t,
    },
    Err(error) => {
      io.eprint(message: "error: " + error.message)
      produce process.exit(code: 2)
    },
  }
}

/// Optional first CLI arg as compiler path; else UNO_BIN / repository seed.
export function resolveUnoFromArgs(args: List<String>): String {
  return match list.head(of: args) {
    None => resolveUno(arg: None),
    Some(p) => p,
  }
}

export function resolveUno(arg: Option<String>): String {
  return match arg {
    Some(p) => p,
    None => match env.get(name: "UNO_BIN") {
      Ok(Some(p)) => p,
      Ok(None) => "./bin/uno",
      Err(error) => {
        io.eprint(message: "error: " + error.message)
        produce process.exit(code: 2)
      },
    },
  }
}

export function ensureUno(bin: String): Int {
  if (string.length(of: bin) == 0 || fileExists(path: bin) == No) {
    io.eprint(message: "error: no selfhosted uno binary (set UNO_BIN or pass path; expected bin/uno)")
    return 2
  } else {
    return 0
  }
}

export function intStr(n: Int): String {
  return int.toString(of: n)
}

export function stackEnvNote(unused: Int): Int {
  // Documented defaults; child processes inherit ambient env unchanged.
  if (unused != 0) {
    io.eprint(message: "stackEnvNote expects the explicit unit sentinel 0")
  }
  return 0
}
