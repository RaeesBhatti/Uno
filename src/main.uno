// Self-hosted Uno compiler — CLI entry.
//
// Subcommands: check | fmt | build | prove | run | lsp | help | version
//
// Script mode (POSIX shebang):
//   #!/usr/bin/env uno
//   export function main(): Int { ... }
//
//   chmod +x app.uno && ./app.uno args...
//   # kernel invokes: uno /abs/app.uno args...
//   # equivalent:     uno run app.uno args...

import "uno:list"
import "uno:string"
import "uno:int"
import "posix:io"
import { Present, Missing } from "posix:fs"
import "posix:env"
import "posix:process"
import { LegacyCleanupFailed, RunResult } from "posix:process"
import "file:./host_fs.uno" as hostFs
import "file:./util.uno" as util
import { type Pred, Yes, No } from "file:./util.uno"
import "file:./pipeline.uno" as pipeline
import { type LspSession, type BuildTarget, Posix, Web } from "file:./pipeline.uno"

type ProveRequest = ProveRequest(
  entryPath: String,
  target: BuildTarget,
  lawPath: String,
  proofPath: String,
)

type ProveOptions = ProveOptions(
  entryPath: Option<String>,
  target: Option<BuildTarget>,
  lawPath: Option<String>,
  proofPath: Option<String>,
)

type ProveArgumentResult =
  | ProveArgumentsParsed(request: ProveRequest)
  | ProveArgumentsRejected(message: String)

export function main(): Int {
  let argv = env.args(unused: 0)
  return match list.tail(of: argv) {
    None => {
      printUsage(seed: 0)
      produce 2
    },
    Some(rest) => match list.head(of: rest) {
      None => {
        printUsage(seed: 0)
        produce 2
      },
      Some(cmd) => match list.tail(of: rest) {
        None => dispatch(cmd: cmd, args: []),
        Some(args) => dispatch(cmd: cmd, args: args),
      },
    },
  }
}

function printUsage(seed: Int): Int {
  if (seed != 0) {
    io.eprint(message: "printUsage expects the explicit unit sentinel 0")
  }
  io.eprint(message: "usage: uno <check|fmt|build|prove|run|lsp|help|version> ...")
  io.eprint(message: "  check <file.uno>...              typecheck module graph")
  io.eprint(message: "  fmt [--check] <file.uno>...      format (or check formatting)")
  io.eprint(message: "  build <file.uno> [--out dir] [--target posix|web]")
  io.eprint(message: "  prove --entry file.uno --target posix|web --laws file.laws.uno --proofs file.proofs.uno")
  io.eprint(message: "  run <file.uno> [args...]         check, compile POSIX, exec (shebang)")
  io.eprint(message: "  lsp                              Language Server (stdio)")
  io.eprint(message: "  help | version                   about this compiler")
  io.eprint(message: "")
  io.eprint(message: "POSIX shebang scripts:")
  io.eprint(message: "  #!/usr/bin/env uno")
  io.eprint(message: "  #!/usr/bin/env -S uno run")
  return 0
}

function dispatch(cmd: String, args: List<String>): Int {
  if (cmd == "check") {
    return cmdCheck(args: args)
  } else if (cmd == "fmt") {
    return cmdFmt(args: args)
  } else if (cmd == "build") {
    return cmdBuild(args: args)
  } else if (cmd == "prove") {
    return cmdProve(args: args)
  } else if (cmd == "run") {
    return cmdRun(args: args)
  } else if (cmd == "lsp") {
    return cmdLsp(seed: 0)
  } else if (cmd == "help" || cmd == "-h" || cmd == "--help") {
    printUsage(seed: 0)
    return 0
  } else if (cmd == "version" || cmd == "-V" || cmd == "--version") {
    io.print(message: "uno 0.1.0 (selfhost llvm)")
    return 0
  } else if (isScriptPath(path: cmd) == Yes) {
    // Shebang / direct: `uno script.uno args...` → run
    return cmdRun(args: list.prepend(item: cmd, onto: args))
  } else {
    io.eprint(message: "unknown subcommand `" + cmd + "`")
    printUsage(seed: 0)
    return 2
  }
}

/// True when `path` should be treated as a script to run (not a subcommand).
function isScriptPath(path: String): Pred {
  if (util.endsWith(s: path, suffix: ".uno") == Yes) {
    return Yes
  } else if (util.startsWith(s: path, prefix: "./") == Yes
    || util.startsWith(s: path, prefix: "/") == Yes
    || util.startsWith(s: path, prefix: "../") == Yes) {
    return match hostFs.presence(file: path) {
      Ok(Present) => Yes,
      Ok(Missing) => No,
      Err(error) => {
        io.eprint(message: "error: cannot inspect " + path + ": " + error.message)
        produce No
      },
    }
  } else {
    return No
  }
}

/// Check → POSIX compile to a temp dir → exec with remaining argv.
/// Exit code is the program's process exit code (or 1 on check fail, 2 on tool fail).
function cmdRun(args: List<String>): Int {
  return match list.head(of: args) {
    None => {
      io.eprint(message: "usage: uno run <file.uno> [args...]")
      produce 2
    },
    Some(path) => {
      let progArgs = match list.tail(of: args) {
        None => [],
        Some(t) => t,
      }
      let result = pipeline.checkPath(path: path)
      if (string.length(of: result.report) > 0) {
        io.eprint(message: result.report)
        produce 1
      } else {
        let outDir = mktempDir(prefix: "uno-run")
        if (string.length(of: outDir) == 0) {
          io.eprint(message: "error: could not create temp dir for uno run")
          produce 2
        } else {
          let bc = pipeline.buildPathQuiet(
            path: path,
            outDir: outDir,
            target: Posix,
          )
          if (bc != 0) {
            produce bc
          } else {
            let stem = fileStem(path: path)
            let bin = outDir + "/" + stem
            produce execProgram(bin: bin, args: progArgs)
          }
        }
      }
    },
  }
}

/// Run a POSIX binary with the caller's standard streams and return its exit
/// code. Long-running scripts must not enter the bounded-capture polling path:
/// it delays output and performs work for the entire child lifetime.
function execProgram(bin: String, args: List<String>): Int {
  return match process.runInheritLegacy(cmd: bin, args: args) {
    Err(e) => {
      io.eprint(message: "error: exec " + bin + ": " + e.message)
      produce 2
    },
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: "uno.execProgram",
    ),
    Ok(RunResult(exitCode, _, _)) => exitCode,
  }
}

function mktempDir(prefix: String): String {
  let tmpl = "/tmp/" + prefix + ".XXXXXX"
  return match process.runLegacy(cmd: "mktemp", args: ["-d", tmpl]) {
    Err(_) => "",
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: "uno.mktempDir",
    ),
    Ok(RunResult(exitCode, stdout, _)) => if (exitCode == 0) {
      produce trimNewline(s: stdout)
    } else {
      produce ""
    },
  }
}

function trimNewline(s: String): String {
  let n = string.length(of: s)
  if (n == 0) {
    return s
  } else {
    let last = string.slice(of: s, from: match n - 1 {
      Ok(v) => v,
      Err(_) => 0,
    }, to: n)
    if (last == "\n" || last == "\u{D}") {
      return string.slice(of: s, from: 0, to: match n - 1 {
        Ok(v) => v,
        Err(_) => 0,
      })
    } else {
      return s
    }
  }
}

/// Basename without final extension (path/to/app.uno → app).
function fileStem(path: String): String {
  let base = pathBasename(path: path)
  let n = string.length(of: base)
  return stripDotExt(s: base, i: n)
}

function pathBasename(path: String): String {
  return pathBasenameGo(path: path, i: 0, last: 0)
}

function pathBasenameGo(path: String, i: Int, last: Int): String {
  let n = string.length(of: path)
  if (i >= n) {
    return string.slice(of: path, from: last, to: n)
  } else {
    let ch = string.slice(of: path, from: i, to: match i + 1 {
      Ok(v) => v,
      Err(_) => n,
    })
    let next = match i + 1 {
      Ok(v) => v,
      Err(_) => i,
    }
    if (ch == "/") {
      return pathBasenameGo(path: path, i: next, last: next)
    } else {
      return pathBasenameGo(path: path, i: next, last: last)
    }
  }
}

function stripDotExt(s: String, i: Int): String {
  if (i <= 0) {
    return s
  } else {
    let j = match i - 1 {
      Ok(v) => v,
      Err(_) => 0,
    }
    let ch = string.slice(of: s, from: j, to: i)
    if (ch == ".") {
      return string.slice(of: s, from: 0, to: j)
    } else if (j == 0) {
      return s
    } else {
      return stripDotExt(s: s, i: j)
    }
  }
}

function cmdCheck(args: List<String>): Int {
  return match args {
    [] => {
      io.eprint(message: "usage: uno check <file.uno>...")
      produce 2
    },
    // Keep the common single-root path in-process. Each additional root gets a
    // fresh bounded process so one slow or crashing graph cannot suppress
    // diagnostics for the remaining roots.
    [path] => checkOne(path: path),
    _ => checkManyBounded(files: args, code: 0),
  }
}

function checkManyBounded(files: List<String>, code: Int): Int {
  return match files {
    [] => code,
    [path, ...rest] => {
      let next = pipeline.checkPathBounded(sourcePath: path)
      produce checkManyBounded(
        files: rest,
        code: if (next > code) { produce next } else { produce code },
      )
    },
  }
}

function checkOne(path: String): Int {
  // Multi-module graph check (file: deps included).
  let result = pipeline.checkPath(path: path)
  if (string.length(of: result.report) > 0) {
    io.eprint(message: result.report)
    return 1
  } else {
    io.print(message: path + ": ok")
    return 0
  }
}

function cmdFmt(args: List<String>): Int {
  let checkOnly = hasFlag(args: args, flag: "--check")
  let files = dropFlags(args: args)
  return match list.head(of: files) {
    None => {
      io.eprint(message: "usage: uno fmt [--check] <file.uno>...")
      produce 2
    },
    Some(_) => fmtMany(files: files, checkOnly: checkOnly, code: 0),
  }
}

function fmtMany(files: List<String>, checkOnly: Pred, code: Int): Int {
  return match files {
    [] => code,
    [path, ...rest] => {
      let next = fmtOne(path: path, checkOnly: checkOnly)
      produce fmtMany(
        files: rest,
        checkOnly: checkOnly,
        code: if (next > code) { produce next } else { produce code },
      )
    },
  }
}

function fmtOne(path: String, checkOnly: Pred): Int {
  let read = hostFs.readText(file: path, maximumBytes: 16777216)
  return match read {
    Err(e) => {
      io.eprint(message: "error: cannot read " + path + ": " + e.message)
      produce 2
    },
    Ok(source) => {
      let formatted = pipeline.formatSource(source: source)
      if (checkOnly == Yes) {
        if (formatted == source) {
          produce 0
        } else {
          io.eprint(message: path + ": needs formatting")
          produce 1
        }
      } else {
        let w = hostFs.writeText(file: path, contents: formatted)
        match w {
          Err(e) => {
            io.eprint(message: "error: cannot write " + path + ": " + e.message)
            produce 2
          },
          Ok(_) => {
            io.print(message: path + ": formatted")
            produce 0
          },
        }
      }
    },
  }
}

function cmdBuild(args: List<String>): Int {
  return match parseTarget(args: args) {
    InvalidBuildTarget(value) => {
      io.eprint(message: "error: unknown build target `" + value + "` (expected posix or web)")
      produce 2
    },
    ParsedBuildTarget(target) => {
      let outDir = parseOut(args: args)
      let files = dropFlags(args: args)
      produce match list.head(of: files) {
        None => {
          io.eprint(message: "usage: uno build <file.uno> [--out dir] [--target posix|web]")
          produce 2
        },
        Some(_) => match files {
          // A single build already validates its complete module graph before
          // emission. Avoid retaining a second full check graph in the arena.
          [path] => buildFiles(files: [path], outDir: outDir, target: target, code: 0),
          _ => {
            // For multiple entries, validate all of them before the first write so
            // a later bad input cannot leave a partial build.
            let clean = precheckBuildFiles(files: files)
            produce if (clean != 0) {
              produce clean
            } else {
              produce buildFiles(files: files, outDir: outDir, target: target, code: 0)
            }
          },
        },
      }
    },
  }
}

function cmdProve(args: List<String>): Int {
  return match parseProveArgs(args: args, options: ProveOptions(
    entryPath: None,
    target: None,
    lawPath: None,
    proofPath: None,
  )) {
    ProveArgumentsRejected(message) => {
      io.eprint(message: "error: " + message)
      io.eprint(message: "usage: uno prove --entry file.uno --target posix|web --laws file.laws.uno --proofs file.proofs.uno")
      produce 2
    },
    ProveArgumentsParsed(request) => pipeline.provePath(
      entryPath: request.entryPath,
      target: request.target,
      lawsPath: request.lawPath,
      proofsPath: request.proofPath,
    ),
  }
}

function parseProveArgs(args: List<String>, options: ProveOptions): ProveArgumentResult {
  return match args {
    [] => finishProveArgs(options: options),
    [flag] => ProveArgumentsRejected(message: "missing value for `" + flag + "`"),
    [flag, value, ...rest] => if (value == "") {
      produce ProveArgumentsRejected(message: "empty value for `" + flag + "` is not allowed")
    } else if (flag == "--entry") {
      produce match options.entryPath {
        Some(_) => ProveArgumentsRejected(message: "duplicate `--entry`"),
        None => parseProveArgs(
          args: rest,
          options: ProveOptions(
            entryPath: Some(value),
            target: options.target,
            lawPath: options.lawPath,
            proofPath: options.proofPath,
          ),
        ),
      }
    } else if (flag == "--target") {
      produce match options.target {
        Some(_) => ProveArgumentsRejected(message: "duplicate `--target`"),
        None => if (value == "posix") {
          produce parseProveArgs(
            args: rest,
            options: ProveOptions(
              entryPath: options.entryPath,
              target: Some(Posix),
              lawPath: options.lawPath,
              proofPath: options.proofPath,
            ),
          )
        } else if (value == "web") {
          produce parseProveArgs(
            args: rest,
            options: ProveOptions(
              entryPath: options.entryPath,
              target: Some(Web),
              lawPath: options.lawPath,
              proofPath: options.proofPath,
            ),
          )
        } else {
          produce ProveArgumentsRejected(message: "unknown prove target `" + value + "` (expected posix or web)")
        },
      }
    } else if (flag == "--laws") {
      produce match options.lawPath {
        Some(_) => ProveArgumentsRejected(message: "duplicate `--laws`"),
        None => parseProveArgs(
          args: rest,
          options: ProveOptions(
            entryPath: options.entryPath,
            target: options.target,
            lawPath: Some(value),
            proofPath: options.proofPath,
          ),
        ),
      }
    } else if (flag == "--proofs") {
      produce match options.proofPath {
        Some(_) => ProveArgumentsRejected(message: "duplicate `--proofs`"),
        None => parseProveArgs(
          args: rest,
          options: ProveOptions(
            entryPath: options.entryPath,
            target: options.target,
            lawPath: options.lawPath,
            proofPath: Some(value),
          ),
        ),
      }
    } else {
      produce ProveArgumentsRejected(message: "unknown prove option `" + flag + "`")
    },
  }
}

function finishProveArgs(options: ProveOptions): ProveArgumentResult {
  return match options.entryPath {
    None => ProveArgumentsRejected(message: "missing required `--entry`"),
    Some(entryPath) => match options.target {
      None => ProveArgumentsRejected(message: "missing required `--target`"),
      Some(target) => match options.lawPath {
        None => ProveArgumentsRejected(message: "missing required `--laws`"),
        Some(lawPath) => match options.proofPath {
          None => ProveArgumentsRejected(message: "missing required `--proofs`"),
          Some(proofPath) => ProveArgumentsParsed(request: ProveRequest(
            entryPath: entryPath,
            target: target,
            lawPath: lawPath,
            proofPath: proofPath,
          )),
        },
      },
    },
  }
}

function precheckBuildFiles(files: List<String>): Int {
  return match files {
    [] => 0,
    [path, ...rest] => {
      let checked = pipeline.checkPathBounded(sourcePath: path)
      if (checked != 0) {
        produce checked
      } else {
        produce precheckBuildFiles(files: rest)
      }
    },
  }
}

function buildFiles(
  files: List<String>,
  outDir: String,
  target: BuildTarget,
  code: Int,
): Int {
  return match files {
    [] => code,
    [path, ...rest] => {
      let built = pipeline.buildPath(path: path, outDir: outDir, target: target)
      produce if (built != 0) {
        produce built
      } else {
        produce buildFiles(
          files: rest,
          outDir: outDir,
          target: target,
          code: code,
        )
      }
    },
  }
}

function cmdLsp(seed: Int): Int {
  // Long-running LSP: under `uno lsp`, the Uno POSIX input module returns one
  // bounded Content-Length frame per call. Loop until exit / EOF.
  return lspLoop(seed: seed, session: pipeline.lspSessionInitialState(seed: seed))
}

function lspLoop(seed: Int, session: LspSession): Int {
  return match io.readLspMessage(unused: seed) {
    Err(_) => 0,
    Ok(body) => {
      let step = pipeline.lspSessionStep(body: body, seed: seed, session: session)
      let writeCode = lspWriteReply(reply: step.reply)
      if (writeCode != 0) {
        produce writeCode
      } else if (step.done == Yes) {
        produce 0
      } else {
        produce lspLoop(seed: seed, session: step.session)
      }
    },
  }
}

function lspWriteReply(reply: String): Int {
  if (string.length(of: reply) == 0) {
    return 0
  } else {
    return match io.write(message: reply) {
      Ok(_) => 0,
      Err(failure) => {
        io.eprint(message: "error: LSP output: " + failure.message)
        produce 2
      },
    }
  }
}

function hasFlag(args: List<String>, flag: String): Pred {
  return match args {
    [] => No,
    [h, ...t] => if (h == flag) {
      produce Yes
    } else {
      produce hasFlag(args: t, flag: flag)
    },
  }
}

function dropFlags(args: List<String>): List<String> {
  return dropFlagsGo(args: args, acc: [])
}

function dropFlagsGo(args: List<String>, acc: List<String>): List<String> {
  return match args {
    [] => acc,
    [h, ...t] => if (h == "--check" || h == "--target" || h == "--out") {
      if (h == "--target" || h == "--out") {
        produce match t {
          [] => acc,
          [_, ...t2] => dropFlagsGo(args: t2, acc: acc),
        }
      } else {
        produce dropFlagsGo(args: t, acc: acc)
      }
    } else if (util.startsWith(s: h, prefix: "-") == Yes) {
      produce dropFlagsGo(args: t, acc: acc)
    } else {
      produce dropFlagsGo(args: t, acc: list.append(item: h, onto: acc))
    },
  }
}

type BuildTargetArgument = ParsedBuildTarget(BuildTarget) | InvalidBuildTarget(String)

function parseTarget(args: List<String>): BuildTargetArgument {
  return parseTargetGo(args: args, cur: Posix)
}

function parseTargetGo(args: List<String>, cur: BuildTarget): BuildTargetArgument {
  return match args {
    [] => ParsedBuildTarget(cur),
    [h, ...t] => if (h == "--target") {
      produce match t {
        [] => InvalidBuildTarget("<missing>"),
        [v, ...t2] => if (v == "posix") {
          produce parseTargetGo(args: t2, cur: Posix)
        } else if (v == "web") {
          produce parseTargetGo(args: t2, cur: Web)
        } else {
          produce InvalidBuildTarget(v)
        },
      }
    } else {
      produce parseTargetGo(args: t, cur: cur)
    },
  }
}

function parseOut(args: List<String>): String {
  return parseOutGo(args: args, cur: "dist")
}

function parseOutGo(args: List<String>, cur: String): String {
  return match args {
    [] => cur,
    [h, ...t] => if (h == "--out") {
      produce match t {
        [] => cur,
        [v, ...t2] => parseOutGo(args: t2, cur: v),
      }
    } else {
      produce parseOutGo(args: t, cur: cur)
    },
  }
}
