// Self-hosted Uno compiler — CLI entry.
//
// Subcommands: check | fmt | build | prove | run | test | lsp | help | version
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
import { type SystemError } from "posix:system"
import {
  type Command, Capture, Exited, Signaled, ChildProcess, InheritEnvironment, InheritWorkingDirectory,
  RunClosedInput, RunRequest, RunStatusFinished, RunStatusWaitFailed,
  RunStatusFinishedWithCleanupErrors, RunStatusWaitFailedWithCleanupErrors,
} from "posix:process"
import "uno:bytes" as bytes
import "file:./diag.uno" as diag
import { type Span } from "file:./diag.uno"
import "file:./host_fs.uno" as hostFs
import "file:./util.uno" as util
import { type Pred, Yes, No } from "file:./util.uno"
import "file:./pipeline.uno" as pipeline
import "file:./modules.uno" as modules
import "file:./version.uno" as version
import {
  type LspSession, type BuildTarget, Posix, Web,
  type NativeProfile, NativeRelease, type BuildArtifact, WebArtifact, NativeArtifact, Formatted, type BuildFailure, BuildFailure,
  TestFile, TestDirectory, TestFileRan, TestFileWithoutTests, TestFileRejected,
} from "file:./pipeline.uno"
import "file:./native_cache.uno" as runCache
import { type RunCache } from "file:./native_cache.uno"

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

type ArgumentError = ArgumentError(message: String)

type SourceList = SourceList(first: String, rest: List<String>)

type BuildRequest = BuildRequest(source: String, artifact: BuildArtifact, outDir: String)

/// `uno run` always names its native profile and cache root explicitly in
/// this record; omitted CLI options are resolved once in `parseRunArgs`.
type RunInvocation = RunInvocation(
  source: String,
  programArguments: List<String>,
  profile: NativeProfile,
  cacheRoot: Option<String>,
)

type FmtRequest = FmtRequest(sources: SourceList, checkOnly: Pred)

/// `uno test` resolves its native profile once in `parseTestArgs`.
type TestRequest = TestRequest(inputs: SourceList, filter: Option<String>, profile: NativeProfile)

/// Running totals across every test source; `exitCode` is the worst source
/// rejection so far (1 checker, 2 tool or I/O), 0 when none was rejected.
type TestTotals = TestTotals(passed: Int, failed: Int, rejected: Int, exitCode: Int)

export function main(): Int {
  return match env.args(unused: 0) {
    Ok(argv) => runCommand(argv: argv),
    Err(error) => {
      io.eprint(message: "error: " + error.message)
      produce 2
    },
  }
}

function runCommand(argv: List<String>): Int {
  return match list.tail(of: argv) {
    None => {
      printUsage()
      produce 2
    },
    Some(rest) => match list.head(of: rest) {
      None => {
        printUsage()
        produce 2
      },
      Some(cmd) => match list.tail(of: rest) {
        None => dispatch(cmd: cmd, args: []),
        Some(args) => dispatch(cmd: cmd, args: args),
      },
    },
  }
}

function printUsage(): void {
  io.eprint(message: "usage: uno <check|fmt|build|prove|run|test|lsp|help|version> ...")
  io.eprint(message: "  check [--] <file.uno>...         typecheck module graph")
  io.eprint(message: "  fmt [--check] [--] <file.uno>... format (or check formatting)")
  io.eprint(message: "  build [--out dir] [--target posix|web] [--native-profile release|fast] [--] <file.uno>")
  io.eprint(message: "                                   one entry, one output dir")
  io.eprint(message: "                                   defaults: --out dist, --target posix, --native-profile release")
  io.eprint(message: "  prove --entry file.uno --target posix|web --laws file.laws.uno --proofs file.proofs.uno")
  io.eprint(message: "  run [--native-profile release|fast] [--cache-dir DIR] [--] <file.uno> [args...]")
  io.eprint(message: "                                   check, compile POSIX (cached link), exec (shebang)")
  io.eprint(message: "                                   args after the source belong to the program")
  io.eprint(message: "  test [--filter TEXT] [--native-profile release|fast] [--] <file.uno|dir>...")
  io.eprint(message: "                                   run `test` blocks (a dir means its *.uno files with tests)")
  io.eprint(message: "                                   one process per test; exit 0 iff every selected test passes")
  io.eprint(message: "  lsp                              Language Server (stdio)")
  io.eprint(message: "  help | version                   about this compiler")
  io.eprint(message: "")
  io.eprint(message: "POSIX shebang scripts:")
  io.eprint(message: "  #!/usr/bin/env uno")
  io.eprint(message: "  #!/usr/bin/env -S uno run")
  return void
}

function dispatch(cmd: String, args: List<String>): Int {
  if (cmd == "help" || cmd == "-h" || cmd == "--help") {
    printUsage()
    return 0
  }
  if (cmd == "version" || cmd == "-V" || cmd == "--version") {
    io.print(message: "uno " + version.release + " (selfhost llvm)")
    return 0
  }
  return match modules.libraryRoot() {
    Err(error) => { io.eprint(message: "error: " + error.message) produce 2 },
    Ok(_) => if (cmd == "check") {
      produce cmdCheck(args: args)
    } else if (cmd == "fmt") {
      produce cmdFmt(args: args)
    } else if (cmd == "build") {
      produce cmdBuild(args: args)
    } else if (cmd == "prove") {
      produce cmdProve(args: args)
    } else if (cmd == "run") {
      produce cmdRun(args: args)
    } else if (cmd == "test") {
      produce cmdTest(args: args)
    } else if (cmd == "lsp") {
      produce cmdLsp(seed: 0)
    } else if (isScriptPath(path: cmd) == Yes) {
      // Shebang / direct: `uno script.uno args...` → run
      produce cmdRun(args: list.prepend(item: cmd, onto: args))
    } else {
      io.eprint(message: "unknown subcommand `" + cmd + "`")
      printUsage()
      produce 2
    },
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
  return match parseRunArgs(args: args, profile: None, cacheRoot: None) {
    Err(error) => rejectArguments(message: error.message, usage: runUsage),
    Ok(invocation) => match runCacheRoot(configured: invocation.cacheRoot) {
      Err(error) => { io.eprint(message: "error: " + error.message) produce 2 },
      Ok(root) => match runCache.open(root: root) {
        Err(error) => { io.eprint(message: "error: run cache: " + error.message) produce 2 },
        Ok(cache) => match runCache.createWorkDirectory(cache: cache) {
          Err(error) => { io.eprint(message: "error: run cache: " + error.message) produce 2 },
          Ok(workDir) => {
            // The work directory never outlives the build: it is removed on
            // success and on every build failure before the program starts.
            let built = buildRunBinary(cache: cache, invocation: invocation, workDir: workDir)
            produce match runCache.removeWorkDirectory(cache: cache, directory: workDir) {
              Err(error) => {
                io.eprint(message: "error: run cache cleanup: " + error.message)
                produce 2
              },
              Ok(_) => match built {
                Err(failure) => failure.exitCode,
                Ok(binary) => execProgram(bin: binary, args: invocation.programArguments),
              },
            }
          },
        },
      },
    },
  }
}

type CacheLocationError = CacheLocationError(message: String)

let runUsage: String = "uno run [--native-profile release|fast] [--cache-dir DIR] [--] <file.uno> [args...]"

/// Build into `workDir`, reusing the content-addressed cache for the link.
function buildRunBinary(cache: RunCache, invocation: RunInvocation, workDir: String): Result<String, BuildFailure> {
  let tools = try pipeline.nativeCacheTools()
  let sourceKey = try match runCache.sourceKey(cache: cache, source: invocation.source, profile: invocation.profile, tools: tools) {
    Err(error) => { io.eprint(message: "error: source cache: " + error.message) produce Err(BuildFailure(exitCode: 2)) },
    Ok(value) => Ok(value),
  }
  let hit: Option<String> = try match runCache.sourceLookup(cache: cache, key: sourceKey, directory: workDir, stem: modules.pathStem(path: invocation.source)) {
    Err(error) => { io.eprint(message: "error: source cache: " + error.message) produce Err(BuildFailure(exitCode: 2)) },
    Ok(value) => Ok(value),
  }
  return match hit {
    Some(binary) => Ok(binary),
    None => {
  let prepared = try pipeline.prepareNativeForProfile(path: invocation.source, outDir: workDir, profile: invocation.profile)
  let key = try match runCache.key(cache: cache, inputs: pipeline.nativeBuildInputs(prepared: prepared, profile: invocation.profile), profile: invocation.profile) {
    Err(error) => { io.eprint(message: "error: run cache: " + error.message) produce Err(BuildFailure(exitCode: 2)) },
    Ok(value) => Ok(value),
  }
  let binary: Option<String> = try match runCache.lookup(cache: cache, key: key) {
    Err(error) => { io.eprint(message: "warning: run cache: " + error.message + "; rebuilding") produce Ok(None) },
    Ok(value) => Ok(value),
  }
  let linkedBinary = try match binary {
    Some(value) => {
      // The graph cache and `build --out` retain all artifacts, even when
      // this invocation reuses the existing link cache.
      try match runCache.copyBinary(binary: value, destination: pipeline.nativeBinary(prepared: prepared)) {
        Err(error) => { io.eprint(message: "error: run cache: " + error.message) produce Err(BuildFailure(exitCode: 2)) },
        Ok(_) => Ok(void),
      }
      produce Ok(value)
    },
    None => {
      let linked = pipeline.linkNative(prepared: prepared, profile: invocation.profile)
      produce if (linked != 0) { produce Err(BuildFailure(exitCode: linked)) } else {
        produce match runCache.store(cache: cache, key: key, binary: pipeline.nativeBinary(prepared: prepared)) {
        Err(error) => { io.eprint(message: "error: run cache: " + error.message) produce Err(BuildFailure(exitCode: 2)) },
        Ok(value) => Ok(value),
        }
      }
    },
  }
  try pipeline.writeNativeManifest(prepared: prepared, profile: invocation.profile)
  // A cache publication failure does not invalidate a successful native
  // compilation; it is reported and the next invocation rebuilds.
  match runCache.sourceStore(cache: cache, key: sourceKey, prepared: prepared, profile: invocation.profile, directory: workDir, binary: linkedBinary) {
    Err(error) => io.eprint(message: "warning: source cache: " + error.message + "; next invocation will rebuild"),
    Ok(_) => void,
  }
  produce Ok(linkedBinary)
    },
  }
}

/// The cache root is explicit: `--cache-dir`, else the XDG cache directory,
/// else `$HOME/.cache`. With none of these there is no location to use.
function runCacheRoot(configured: Option<String>): Result<String, CacheLocationError> {
  return match configured {
    Some(root) => Ok(root),
    None => match env.get(name: "XDG_CACHE_HOME") {
      Err(error) => Err(CacheLocationError(message: error.message)),
      Ok(Some(base)) => if (util.startsWith(s: base, prefix: "/") == Yes) {
        produce Ok(base + "/uno/run-v1")
      } else {
        produce Err(CacheLocationError(message: "XDG_CACHE_HOME must be absolute for the uno run cache; pass --cache-dir DIR"))
      },
      Ok(None) => match env.get(name: "HOME") {
        Err(error) => Err(CacheLocationError(message: error.message)),
        Ok(Some(home)) => if (util.startsWith(s: home, prefix: "/") == Yes) {
          produce Ok(home + "/.cache/uno/run-v1")
        } else {
          produce Err(CacheLocationError(message: "HOME must be absolute for the uno run cache; pass --cache-dir DIR"))
        },
        Ok(None) => Err(CacheLocationError(message: "no uno run cache location: set HOME or XDG_CACHE_HOME, or pass --cache-dir DIR")),
      },
    },
  }
}

/// Everything after the source is the program's argv and is never interpreted.
function parseRunArgs(args: List<String>, profile: Option<NativeProfile>, cacheRoot: Option<String>): Result<RunInvocation, ArgumentError> {
  return match args {
    [] => Err(ArgumentError(message: "missing source file")),
    [flag, ...rest] => if (flag == "--") {
      produce match rest {
        [] => Err(ArgumentError(message: "missing source file after `--`")),
        [source, ...programArguments] => runInvocation(source: source, programArguments: programArguments, profile: profile, cacheRoot: cacheRoot),
      }
    } else if (flag == "--native-profile") {
      produce match profile {
        Some(_) => Err(ArgumentError(message: "duplicate `--native-profile`")),
        None => match rest {
          [] => Err(ArgumentError(message: "missing value for `--native-profile`")),
          [value, ...after] => match pipeline.parseNativeProfile(value: value) {
            None => Err(ArgumentError(message: "unknown native profile `" + value + "` (expected release or fast)")),
            Some(selected) => parseRunArgs(args: after, profile: Some(selected), cacheRoot: cacheRoot),
          },
        },
      }
    } else if (flag == "--cache-dir") {
      produce match cacheRoot {
        Some(_) => Err(ArgumentError(message: "duplicate `--cache-dir`")),
        None => match rest {
          [] => Err(ArgumentError(message: "missing value for `--cache-dir`")),
          [value, ...after] => if (util.startsWith(s: value, prefix: "/") == No) {
            produce Err(ArgumentError(message: "`--cache-dir` must be an absolute path, got `" + value + "`"))
          } else {
            produce parseRunArgs(args: after, profile: profile, cacheRoot: Some(value))
          },
        },
      }
    } else if (util.startsWith(s: flag, prefix: "-") == Yes) {
      produce Err(ArgumentError(message: "unknown run option `" + flag + "` (use `--` before a source starting with `-`)"))
    } else {
      produce runInvocation(source: flag, programArguments: rest, profile: profile, cacheRoot: cacheRoot)
    },
  }
}

/// `release` is the documented default profile, resolved here once.
function runInvocation(source: String, programArguments: List<String>, profile: Option<NativeProfile>, cacheRoot: Option<String>): Result<RunInvocation, ArgumentError> {
  return if (source == "") {
    produce Err(ArgumentError(message: "empty source path"))
  } else {
    produce Ok(RunInvocation(
      source: source,
      programArguments: programArguments,
      profile: match profile { Some(value) => value, None => NativeRelease },
      cacheRoot: cacheRoot,
    ))
  }
}

let testUsage: String = "uno test [--filter TEXT] [--native-profile release|fast] [--] <file.uno|dir>..."

/// Each test source is compiled into its own run-cache work directory, which
/// is removed before the next source starts.
function cmdTest(args: List<String>): Int {
  return match parseTestArgs(args: args, filter: None, profile: None, sources: [], optionsEnded: No) {
    Err(error) => rejectArguments(message: error.message, usage: testUsage),
    Ok(request) => match runCacheRoot(configured: None) {
      // `uno test` has no `--cache-dir`; only the environment selects its cache.
      Err(_) => { io.eprint(message: "error: uno test needs a build cache: set an absolute XDG_CACHE_HOME or HOME") produce 2 },
      Ok(root) => match runCache.open(root: root) {
        Err(error) => { io.eprint(message: "error: run cache: " + error.message) produce 2 },
        Ok(cache) => {
          let totals = list.fold(
            over: list.prepend(item: request.inputs.first, onto: request.inputs.rest),
            from: TestTotals(passed: 0, failed: 0, rejected: 0, exitCode: 0),
            with: (acc: TestTotals, input: String) => match pipeline.testInput(path: input) {
              Err(failure) => testRejected(totals: acc, exitCode: failure.exitCode),
              Ok(TestFile(path)) => testSource(cache: cache, request: request, path: path, explicit: Yes, totals: acc),
              Ok(TestDirectory(path, files)) => match files {
                [] => {
                  io.print(message: "note: " + pipeline.testDisplay(text: path) + ": no `.uno` file declares a `test` block or fails to parse")
                  produce acc
                },
                _ => list.fold(over: files, from: acc, with: (inner: TestTotals, file: String) => testSource(cache: cache, request: request, path: file, explicit: No, totals: inner)),
              },
            },
          )
          io.print(message: util.intToString(n: totals.passed) + " passed, " + util.intToString(n: totals.failed) + " failed"
            + if (totals.rejected == 0) { produce "" } else { produce "; " + util.intToString(n: totals.rejected) + " source(s) could not be tested" })
          produce if (totals.exitCode != 0) {
            produce totals.exitCode
          } else if (totals.failed > 0) {
            produce 1
          } else if (totals.passed == 0) {
            io.eprint(message: match request.filter {
              None => "error: no tests ran",
              Some(text) => "error: no test name contains `" + text + "`",
            })
            produce 1
          } else {
            produce 0
          }
        },
      },
    },
  }
}

function testSource(cache: RunCache, request: TestRequest, path: String, explicit: Pred, totals: TestTotals): TestTotals {
  return match runCache.createWorkDirectory(cache: cache) {
    Err(error) => {
      io.eprint(message: "error: run cache: " + error.message)
      produce testRejected(totals: totals, exitCode: 2)
    },
    Ok(workDir) => {
      let result = pipeline.runTestFile(path: path, filter: request.filter, profile: request.profile, workDir: workDir)
      let counted = match result {
        TestFileRan(passed, failed) => TestTotals(
          passed: match totals.passed + passed { Ok(value) => value, Err(_) => totals.passed },
          failed: match totals.failed + failed { Ok(value) => value, Err(_) => totals.failed },
          rejected: totals.rejected,
          exitCode: totals.exitCode,
        ),
        TestFileWithoutTests => {
          // Directory discovery yields only sources with tests or parse errors.
          if (explicit == Yes) {
            io.print(message: "note: " + pipeline.testDisplay(text: path) + ": declares no `test` blocks")
          }
          produce totals
        },
        TestFileRejected(exitCode) => testRejected(totals: totals, exitCode: exitCode),
      }
      // A cleanup failure is a tool error; the source's own result is already counted.
      produce match runCache.removeWorkDirectory(cache: cache, directory: workDir) {
        Err(error) => {
          io.eprint(message: "error: run cache cleanup: " + error.message)
          produce TestTotals(passed: counted.passed, failed: counted.failed, rejected: counted.rejected, exitCode: 2)
        },
        Ok(_) => counted,
      }
    },
  }
}

function testRejected(totals: TestTotals, exitCode: Int): TestTotals {
  return TestTotals(
    passed: totals.passed,
    failed: totals.failed,
    rejected: match totals.rejected + 1 { Ok(value) => value, Err(_) => totals.rejected },
    exitCode: if (exitCode > totals.exitCode) { produce exitCode } else { produce totals.exitCode },
  )
}

/// `release` is the default native profile, as for `uno build` and `uno run`.
function parseTestArgs(
  args: List<String>,
  filter: Option<String>,
  profile: Option<NativeProfile>,
  sources: List<String>,
  optionsEnded: Pred,
): Result<TestRequest, ArgumentError> {
  return match args {
    [] => match finishSources(sources: sources) {
      Err(error) => Err(error),
      Ok(inputs) => Ok(TestRequest(inputs: inputs, filter: filter, profile: match profile { Some(value) => value, None => NativeRelease })),
    },
    [arg, ...rest] => if (optionsEnded == No && arg == "--") {
      produce parseTestArgs(args: rest, filter: filter, profile: profile, sources: sources, optionsEnded: Yes)
    } else if (arg == "") {
      produce Err(ArgumentError(message: "empty source path"))
    } else if (optionsEnded == No && arg == "--filter") {
      produce match filter {
        Some(_) => Err(ArgumentError(message: "duplicate `--filter`")),
        None => match rest {
          [] => Err(ArgumentError(message: "missing value for `--filter`")),
          [value, ...after] => if (value == "") {
            produce Err(ArgumentError(message: "empty value for `--filter` is not allowed"))
          } else {
            produce parseTestArgs(args: after, filter: Some(value), profile: profile, sources: sources, optionsEnded: optionsEnded)
          },
        },
      }
    } else if (optionsEnded == No && arg == "--native-profile") {
      produce match profile {
        Some(_) => Err(ArgumentError(message: "duplicate `--native-profile`")),
        None => match rest {
          [] => Err(ArgumentError(message: "missing value for `--native-profile`")),
          [value, ...after] => match pipeline.parseNativeProfile(value: value) {
            None => Err(ArgumentError(message: "unknown native profile `" + value + "` (expected release or fast)")),
            Some(selected) => parseTestArgs(args: after, filter: filter, profile: Some(selected), sources: sources, optionsEnded: optionsEnded),
          },
        },
      }
    } else if (optionsEnded == No && util.startsWith(s: arg, prefix: "-") == Yes) {
      produce Err(ArgumentError(message: "unknown test option `" + arg + "` (use `--` before a source starting with `-`)"))
    } else {
      produce parseTestArgs(args: rest, filter: filter, profile: profile, sources: list.append(item: arg, onto: sources), optionsEnded: optionsEnded)
    },
  }
}

/// Argument errors exit 2 before any source or artifact is touched.
function rejectArguments(message: String, usage: String): Int {
  io.eprint(message: "error: " + message)
  io.eprint(message: "usage: " + usage)
  return 2
}

/// Run a POSIX binary with the caller's standard streams and return its exit
/// code. Long-running scripts must not enter the bounded-capture polling path:
/// it delays output and performs work for the entire child lifetime.
function execProgram(bin: String, args: List<String>): Int {
  return match process.command(program: bin, arguments: args) {
    Err(error) => { io.eprint(message: "error: invalid executable " + bin + ": " + error.message) produce 2 },
    Ok(command) => execCommand(command: command, bin: bin),
  }
}

function execCommand(command: Command, bin: String): Int {
  return match process.runInherited(command: command, environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory, family: ChildProcess) {
    Err(error) => { io.eprint(message: "error: exec " + bin + ": " + error.message) produce 2 },
    Ok(RunStatusFinished(Exited(code))) => code,
    Ok(RunStatusFinished(Signaled(signal))) => match 128 + signal {
      Ok(code) => code,
      Err(_) => 255,
    },
    Ok(RunStatusFinishedWithCleanupErrors(status, errors)) => {
      io.eprint(message: "error: exec " + bin + " cleanup: " + inspect(errors) + "; status=" + inspect(status))
      produce 2
    },
    Ok(RunStatusWaitFailed(=child, error)) => process.abortAfterCleanupFailure(process: child, errors: [error], operation: "uno.execProgram " + bin),
    Ok(RunStatusWaitFailedWithCleanupErrors(=child, error, errors)) => process.abortAfterCleanupFailure(process: child, errors: list.prepend(item: error, onto: errors), operation: "uno.execProgram " + bin),
  }
}


/// Basename without final extension (path/to/app.uno → app).
function cmdCheck(args: List<String>): Int {
  return match parseCheckArgs(args: args, sources: [], optionsEnded: No) {
    Err(error) => rejectArguments(message: error.message, usage: "uno check [--] <file.uno>..."),
    // Keep the common single-root path in-process. Each additional root gets a
    // fresh bounded process so one slow or crashing graph cannot suppress
    // diagnostics for the remaining roots.
    Ok(SourceList(path, [])) => checkOne(path: path),
    Ok(SourceList(first, rest)) => checkManyBounded(files: list.prepend(item: first, onto: rest), code: 0),
  }
}

function parseCheckArgs(args: List<String>, sources: List<String>, optionsEnded: Pred): Result<SourceList, ArgumentError> {
  return match args {
    [] => finishSources(sources: sources),
    [arg, ...rest] => if (optionsEnded == No && arg == "--") {
      produce parseCheckArgs(args: rest, sources: sources, optionsEnded: Yes)
    } else if (arg == "") {
      produce Err(ArgumentError(message: "empty source path"))
    } else if (optionsEnded == No && util.startsWith(s: arg, prefix: "-") == Yes) {
      produce Err(ArgumentError(message: "unknown check option `" + arg + "` (use `--` before a source starting with `-`)"))
    } else {
      produce parseCheckArgs(args: rest, sources: list.append(item: arg, onto: sources), optionsEnded: optionsEnded)
    },
  }
}

function finishSources(sources: List<String>): Result<SourceList, ArgumentError> {
  return match sources {
    [] => Err(ArgumentError(message: "missing source file")),
    [first, ...rest] => Ok(SourceList(first: first, rest: rest)),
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
  return match pipeline.checkPath(path: path) {
    Err(error) => {
      io.eprint(message: "error: cannot read " + path + ": " + error.message)
      produce 2
    },
    Ok(result) => if (string.length(of: result.report) > 0) {
      io.eprint(message: result.report)
      produce 1
    } else {
      io.print(message: path + ": ok")
      produce 0
    },
  }
}

function cmdFmt(args: List<String>): Int {
  return match parseFmtArgs(args: args, sources: [], checkOnly: No, optionsEnded: No) {
    Err(error) => rejectArguments(message: error.message, usage: "uno fmt [--check] [--] <file.uno>..."),
    Ok(request) => fmtMany(
      files: list.prepend(item: request.sources.first, onto: request.sources.rest),
      checkOnly: request.checkOnly,
      code: 0,
    ),
  }
}

function parseFmtArgs(args: List<String>, sources: List<String>, checkOnly: Pred, optionsEnded: Pred): Result<FmtRequest, ArgumentError> {
  return match args {
    [] => match finishSources(sources: sources) {
      Err(error) => Err(error),
      Ok(sourceList) => Ok(FmtRequest(sources: sourceList, checkOnly: checkOnly)),
    },
    [arg, ...rest] => if (optionsEnded == No && arg == "--") {
      produce parseFmtArgs(args: rest, sources: sources, checkOnly: checkOnly, optionsEnded: Yes)
    } else if (arg == "") {
      produce Err(ArgumentError(message: "empty source path"))
    } else if (optionsEnded == No && arg == "--check") {
      produce if (checkOnly == Yes) {
        produce Err(ArgumentError(message: "duplicate `--check`"))
      } else {
        produce parseFmtArgs(args: rest, sources: sources, checkOnly: Yes, optionsEnded: optionsEnded)
      }
    } else if (optionsEnded == No && util.startsWith(s: arg, prefix: "-") == Yes) {
      produce Err(ArgumentError(message: "unknown fmt option `" + arg + "` (use `--` before a source starting with `-`)"))
    } else {
      produce parseFmtArgs(args: rest, sources: list.append(item: arg, onto: sources), checkOnly: checkOnly, optionsEnded: optionsEnded)
    },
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
  return match hostFs.readReplaceableText(file: path, maximumBytes: 16777216) {
    Err(error) => {
      io.eprint(message: "error: cannot format " + path + ": " + error.message)
      produce 2
    },
    Ok(loaded) => match pipeline.formatSource(source: loaded.text) {
      Err(error) => {
        io.eprint(message: diag.renderAll(path: path, source: loaded.text, diags: error.diagnostics))
        produce 1
      },
      Ok(Formatted(text: formatted, tryWarnings: tryWarnings)) => {
        reportTryWarnings(path: path, source: loaded.text, spans: tryWarnings)
        produce if (formatted == loaded.text) {
          produce 0
        } else if (checkOnly == Yes) {
          io.eprint(message: path + ": needs formatting")
          produce 1
        } else {
          produce match hostFs.replaceText(loaded: loaded, contents: formatted) {
            Err(error) => {
              io.eprint(message: "error: cannot format " + path + ": " + error.message)
              produce 2
            },
            Ok(_) => {
              io.print(message: path + ": formatted")
              produce 0
            },
          }
        }
      },
    },
  }
}

/// Formatter idiom warnings go to stderr and never change the exit status.
function reportTryWarnings(path: String, source: String, spans: List<Span>): void {
  return match spans {
    [] => void,
    [span, ...rest] => {
      let position = diag.lineCol(source: source, offset: span.start)
      io.eprint(message: path + ":" + int.toString(of: position.line) + ":" + int.toString(of: position.col) + ": warning: `try` should terminate its binding")
      produce reportTryWarnings(path: path, source: source, spans: rest)
    },
  }
}

function cmdBuild(args: List<String>): Int {
  return match parseBuildArgs(args: args, target: None, profile: None, outDir: None, sources: [], optionsEnded: No) {
    Err(error) => rejectArguments(
      message: error.message,
      usage: "uno build [--out dir] [--target posix|web] [--native-profile release|fast] [--] <file.uno>",
    ),
    Ok(request) => match request.artifact {
      WebArtifact => pipeline.buildPath(path: request.source, outDir: request.outDir, artifact: WebArtifact),
      NativeArtifact(profile) => cachedNativeBuild(request: request, profile: profile),
    },
  }
}

/// Native builds share the exact same graph and link cache as `run`.
function cachedNativeBuild(request: BuildRequest, profile: NativeProfile): Int {
  return match runCacheRoot(configured: None) {
    Err(error) => { io.eprint(message: "error: " + error.message) produce 2 },
    Ok(root) => match runCache.open(root: root) {
      Err(error) => { io.eprint(message: "error: run cache: " + error.message) produce 2 },
      Ok(cache) => match runCache.createWorkDirectory(cache: cache) {
        Err(error) => { io.eprint(message: "error: run cache: " + error.message) produce 2 },
        Ok(work) => {
          let built = buildRunBinary(cache: cache, invocation: RunInvocation(source: request.source, programArguments: [], profile: profile, cacheRoot: Some(root)), workDir: work)
          let result = match built {
            Err(failure) => failure.exitCode,
            Ok(_) => match runCache.copyArtifacts(directory: work, outDir: request.outDir) {
              Err(error) => { io.eprint(message: "error: copy native artifacts: " + error.message) produce 2 },
              Ok(_) => {
                io.print(message: request.outDir + "/" + modules.pathStem(path: request.source) + ": POSIX binary (" + pipeline.nativeProfileName(profile: profile) + ")")
                io.print(message: "build: posix (llvm) → " + request.outDir)
                produce 0
              },
            },
          }
          produce match runCache.removeWorkDirectory(cache: cache, directory: work) {
            Err(error) => { io.eprint(message: "error: run cache cleanup: " + error.message) produce 2 },
            Ok(_) => result,
          }
        },
      },
    },
  }
}

/// Omitted options take their documented defaults only here, once all
/// arguments are known: `--target posix` (native) and `--out dist`.
function parseBuildArgs(
  args: List<String>,
  target: Option<BuildTarget>,
  profile: Option<NativeProfile>,
  outDir: Option<String>,
  sources: List<String>,
  optionsEnded: Pred,
): Result<BuildRequest, ArgumentError> {
  return match args {
    [] => match finishSources(sources: sources) {
      Err(error) => Err(error),
      Ok(SourceList(source, [])) => match buildArtifact(target: target, profile: profile) {
        Err(error) => Err(error),
        Ok(artifact) => Ok(BuildRequest(
          source: source,
          artifact: artifact,
          outDir: match outDir {
            Some(value) => value,
            None => "dist",
          },
        )),
      },
      Ok(SourceList(first, rest)) => Err(ArgumentError(message: "build takes exactly one source, got " + inspect(list.prepend(item: first, onto: rest)) + "; run `uno build` once per entry with a separate `--out` directory")),
    },
    [arg, ...rest] => if (optionsEnded == No && arg == "--") {
      produce parseBuildArgs(args: rest, target: target, profile: profile, outDir: outDir, sources: sources, optionsEnded: Yes)
    } else if (arg == "") {
      produce Err(ArgumentError(message: "empty source path"))
    } else if (optionsEnded == No && arg == "--out") {
      produce match outDir {
        Some(_) => Err(ArgumentError(message: "duplicate `--out`")),
        None => match rest {
          [] => Err(ArgumentError(message: "missing value for `--out`")),
          [value, ...after] => if (value == "") {
            produce Err(ArgumentError(message: "empty value for `--out` is not allowed"))
          } else if (util.startsWith(s: value, prefix: "-") == Yes) {
            produce Err(ArgumentError(message: "missing value for `--out` (got option `" + value + "`; write `./" + value + "` for a directory starting with `-`)"))
          } else {
            produce parseBuildArgs(args: after, target: target, profile: profile, outDir: Some(value), sources: sources, optionsEnded: optionsEnded)
          },
        },
      }
    } else if (optionsEnded == No && arg == "--target") {
      produce match target {
        Some(_) => Err(ArgumentError(message: "duplicate `--target`")),
        None => match rest {
          [] => Err(ArgumentError(message: "missing value for `--target`")),
          [value, ...after] => if (value == "posix") {
            produce parseBuildArgs(args: after, target: Some(Posix), profile: profile, outDir: outDir, sources: sources, optionsEnded: optionsEnded)
          } else if (value == "web") {
            produce parseBuildArgs(args: after, target: Some(Web), profile: profile, outDir: outDir, sources: sources, optionsEnded: optionsEnded)
          } else {
            produce Err(ArgumentError(message: "unknown build target `" + value + "` (expected posix or web)"))
          },
        },
      }
    } else if (optionsEnded == No && arg == "--native-profile") {
      produce match profile {
        Some(_) => Err(ArgumentError(message: "duplicate `--native-profile`")),
        None => match rest {
          [] => Err(ArgumentError(message: "missing value for `--native-profile`")),
          [value, ...after] => match pipeline.parseNativeProfile(value: value) {
            None => Err(ArgumentError(message: "unknown native profile `" + value + "` (expected release or fast)")),
            Some(selected) => parseBuildArgs(args: after, target: target, profile: Some(selected), outDir: outDir, sources: sources, optionsEnded: optionsEnded),
          },
        },
      }
    } else if (optionsEnded == No && util.startsWith(s: arg, prefix: "-") == Yes) {
      produce Err(ArgumentError(message: "unknown build option `" + arg + "` (use `--` before a source starting with `-`)"))
    } else {
      produce parseBuildArgs(args: rest, target: target, profile: profile, outDir: outDir, sources: list.append(item: arg, onto: sources), optionsEnded: optionsEnded)
    },
  }
}

/// `--target posix` and the `release` profile are the documented defaults.
/// A native profile names LLVM code generation and is rejected for web.
function buildArtifact(target: Option<BuildTarget>, profile: Option<NativeProfile>): Result<BuildArtifact, ArgumentError> {
  return match target {
    Some(Web) => match profile {
      None => Ok(WebArtifact),
      Some(_) => Err(ArgumentError(message: "`--native-profile` applies only to `--target posix`")),
    },
    Some(Posix) | None => Ok(NativeArtifact(profile: match profile { Some(value) => value, None => NativeRelease })),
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
