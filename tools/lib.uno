// Shared helpers for Uno POSIX tooling (replaces bash scripts).

import "uno:list"
import "uno:string"
import "uno:int"
import "posix:io"
import { Present, Missing } from "posix:fs"
import "posix:env"
import "posix:process"
import "file:../src/host_fs.uno" as hostFs
import { type IoError } from "posix:io"
import { type =RunResult, RunResult, LegacyCleanupFailed } from "posix:process"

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
    if (ch == " " || ch == "\n" || ch == "" || ch == "\t") {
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
    if (ch == " " || ch == "\n" || ch == "" || ch == "\t") {
      return trimRightGo(s: s, n: i)
    } else {
      return string.slice(of: s, from: 0, to: n)
    }
  }
}

/// Split on newlines (drops empty trailing line).
export function lines(s: String): List<String> {
  return linesGo(s: s, i: 0, start: 0, acc: [])
}

function linesGo(s: String, i: Int, start: Int, acc: List<String>): List<String> {
  let n = string.length(of: s)
  if (i >= n) {
    if (start < n) {
      return list.append(item: string.slice(of: s, from: start, to: n), onto: acc)
    } else {
      return acc
    }
  } else {
    let ch = string.slice(of: s, from: i, to: match i + 1 {
      Ok(v) => v,
      Err(_) => n,
    })
    if (ch == "\n") {
      let line = string.slice(of: s, from: start, to: i)
      let next = match i + 1 {
        Ok(v) => v,
        Err(_) => i,
      }
      // Drop a trailing carriage return.
      let clean = if (string.length(of: line) > 0
        && string.slice(
          of: line,
          from: match string.length(of: line) - 1 {
            Ok(v) => v,
            Err(_) => 0,
          },
          to: string.length(of: line),
        ) == "") {
        produce string.slice(
          of: line,
          from: 0,
          to: match string.length(of: line) - 1 {
            Ok(v) => v,
            Err(_) => 0,
          },
        )
      } else {
        produce line
      }
      return linesGo(
        s: s,
        i: next,
        start: next,
        acc: list.append(item: clean, onto: acc),
      )
    } else {
      return linesGo(
        s: s,
        i: match i + 1 {
          Ok(v) => v,
          Err(_) => i,
        },
        start: start,
        acc: acc,
      )
    }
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

/// Run and return exit code (field access only within this match arm).
export function runExit(cmd: String, args: List<String>): Int {
  return match process.runLegacy(cmd: cmd, args: args) {
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: "tools.runExit",
    ),
    Ok(RunResult(exitCode, _, _)) => exitCode,
    Err(e) => {
      io.eprint(message: "spawn failed: " + e.message)
      produce 2
    },
  }
}

/// Run a potentially untrusted compiler/program behind a hard wall-clock bound.
/// Exit 124 is GNU timeout's stable timeout result; 137 means its kill grace
/// elapsed. The timeout executable is explicit and overridable for non-Homebrew
/// hosts instead of relying on shell PATH behavior.
export function runExitBounded(
  cmd: String,
  args: List<String>,
  seconds: Int,
): Int {
  let timeoutBin = match env.get(name: "UNO_TIMEOUT_BIN") {
    Some(path) => path,
    None => if (fileExists(path: "/opt/homebrew/bin/timeout") == Yes) {
      produce "/opt/homebrew/bin/timeout"
    } else {
      produce "/usr/bin/timeout"
    },
  }
  let withCmd = list.prepend(item: cmd, onto: args)
  let withDuration = list.prepend(
    item: intStr(n: seconds) + "s",
    onto: withCmd,
  )
  let boundedArgs = list.prepend(item: "--kill-after=2s", onto: withDuration)
  return match process.runLegacy(cmd: timeoutBin, args: boundedArgs) {
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: "tools.runExitBounded",
    ),
    Ok(RunResult(exitCode, _, _)) => exitCode,
    Err(e) => {
      io.eprint(
        message: "bounded spawn failed: " + e.message + " (timeout=" + timeoutBin + ")",
      )
      produce 2
    },
  }
}

/// Run a bounded command while preserving its complete, explicit result.
/// Diagnostic gates use this instead of treating an arbitrary nonzero exit as
/// proof of the particular rejection they intended to test.
export function runCaptureBounded(
  cmd: String,
  args: List<String>,
  seconds: Int,
): Result<=RunResult, IoError> {
  let timeoutBin = match env.get(name: "UNO_TIMEOUT_BIN") {
    Some(path) => path,
    None => if (fileExists(path: "/opt/homebrew/bin/timeout") == Yes) {
      produce "/opt/homebrew/bin/timeout"
    } else {
      produce "/usr/bin/timeout"
    },
  }
  let withCmd = list.prepend(item: cmd, onto: args)
  let withDuration = list.prepend(
    item: intStr(n: seconds) + "s",
    onto: withCmd,
  )
  let boundedArgs = list.prepend(item: "--kill-after=2s", onto: withDuration)
  return process.runLegacy(cmd: timeoutBin, args: boundedArgs)
}

/// Bounded command with inherited stdio for long-running build steps.
export function runInheritBounded(
  cmd: String,
  args: List<String>,
  seconds: Int,
): Int {
  let timeoutBin = match env.get(name: "UNO_TIMEOUT_BIN") {
    Some(path) => path,
    None => if (fileExists(path: "/opt/homebrew/bin/timeout") == Yes) {
      produce "/opt/homebrew/bin/timeout"
    } else {
      produce "/usr/bin/timeout"
    },
  }
  let withCmd = list.prepend(item: cmd, onto: args)
  let withDuration = list.prepend(
    item: intStr(n: seconds) + "s",
    onto: withCmd,
  )
  let boundedArgs = list.prepend(item: "--kill-after=2s", onto: withDuration)
  return match process.runInheritLegacy(cmd: timeoutBin, args: boundedArgs) {
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: "tools.runInheritBounded",
    ),
    Ok(RunResult(exitCode, _, _)) => exitCode,
    Err(e) => {
      io.eprint(
        message: "bounded spawn failed: " + e.message + " (timeout=" + timeoutBin + ")",
      )
      produce 2
    },
  }
}

/// Bounded command whose trimmed stdout is required by the caller.
/// Failures are logged and represented by an empty string.
export function runStdoutBounded(
  cmd: String,
  args: List<String>,
  seconds: Int,
): String {
  let timeoutBin = match env.get(name: "UNO_TIMEOUT_BIN") {
    Some(path) => path,
    None => if (fileExists(path: "/opt/homebrew/bin/timeout") == Yes) {
      produce "/opt/homebrew/bin/timeout"
    } else {
      produce "/usr/bin/timeout"
    },
  }
  let withCmd = list.prepend(item: cmd, onto: args)
  let withDuration = list.prepend(
    item: intStr(n: seconds) + "s",
    onto: withCmd,
  )
  let boundedArgs = list.prepend(item: "--kill-after=2s", onto: withDuration)
  return match process.runLegacy(cmd: timeoutBin, args: boundedArgs) {
    Err(e) => {
      io.eprint(message: "bounded spawn failed: " + e.message + " (command=" + cmd + ")")
      produce ""
    },
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: "tools.runStdoutBounded",
    ),
    Ok(RunResult(exitCode, stdout, stderr)) => if (exitCode == 0) {
      produce trim(s: stdout)
    } else {
      io.eprint(
        message: "command failed: " + cmd + " exit=" + intStr(n: exitCode)
          + " " + trim(s: stderr),
      )
      produce ""
    },
  }
}

/// Run and return trimmed stdout when exit code is 0; else empty.
export function runStdout(cmd: String, args: List<String>): String {
  return match process.runLegacy(cmd: cmd, args: args) {
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: "tools.runStdout",
    ),
    Ok(RunResult(exitCode, stdout, _)) => if (exitCode == 0) {
      produce trim(s: stdout)
    } else {
      produce ""
    },
    Err(_) => "",
  }
}

/// Run; return exit code, and print stderr on failure. Prefer runExit/runStdout.
export function runOk(cmd: String, args: List<String>): Pred {
  return match process.runLegacy(cmd: cmd, args: args) {
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: "tools.runOk",
    ),
    Ok(RunResult(exitCode, _, _)) => if (exitCode == 0) {
      produce Yes
    } else {
      produce No
    },
    Err(_) => No,
  }
}

export function mkdirp(path: String): Int {
  return runExit(cmd: "mkdir", args: ["-p", path])
}

export function rmrf(path: String): Int {
  return runExit(cmd: "rm", args: ["-rf", path])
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
      let _ = runExit(cmd: "rm", args: ["-f", temp])
      io.eprint(message: "atomic copy failed: " + from + " → " + to)
      return copied
    } else {
      let moved = runExit(cmd: "mv", args: ["-f", temp, to])
      if (moved != 0) {
        let _ = runExit(cmd: "rm", args: ["-f", temp])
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

/// Create a unique temp directory; returns path or empty on failure.
export function tmpDir(prefix: String): String {
  // Inline process.runLegacy (avoid re-wrapping RunResult across helpers — field
  // access on returned records has been flaky under selfhost emit).
  let tmpl = "/tmp/" + prefix + ".XXXXXX"
  return match process.runLegacy(cmd: "mktemp", args: ["-d", tmpl]) {
    Err(e) => {
      io.eprint(message: "mktemp spawn failed: " + e.message)
      produce ""
    },
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: "tools.tmpDir",
    ),
    Ok(RunResult(exitCode, stdout, stderr)) => if (exitCode == 0) {
      produce trim(s: stdout)
    } else {
      io.eprint(message: "mktemp exit=" + intStr(n: exitCode) + " " + stderr)
      produce ""
    },
  }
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
  return match list.tail(of: env.args(unused: unused)) {
    None => [],
    Some(t) => t,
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
      Some(p) => p,
      None => "./bin/uno",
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
