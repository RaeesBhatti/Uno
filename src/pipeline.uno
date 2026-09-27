// Pipeline: multi-module load → check → fmt / emit (self-hosted compiler).

import "uno:list"
import "uno:string"
import "uno:int"
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:json_value" as jsonWire
import "uno:url/percent" as urlPercent
import "uno:dict" as dict
import {
  type Value,
  JsonArray,
  JsonBool,
  JsonInt,
  JsonNull,
  JsonObject,
  JsonString,
} from "uno:json_value"
import "posix:io"
import "posix:process"
import {
  type Argument,
  BoundedCleanupFailed,
  Capture,
  Command,
  Completed,
  CompletedWithCleanupErrors,
  Exited,
  InheritEnvironment,
  InheritWorkingDirectory,
  LegacyCleanupFailed,
  LimitExceeded,
  LimitExceededWithCleanupErrors,
  RunClosedInput,
  RunRequest,
  RunResult,
  Signaled,
} from "posix:process"
import { Present, Missing } from "posix:fs"
import "posix:path" as posixPath
import "posix:env"
import "file:./host_fs.uno" as hostFs
import "file:./util.uno" as util
import { type Pred, Yes, No } from "file:./util.uno"
import "file:./diag.uno" as diag
import { type Span, type Diagnostic } from "file:./diag.uno"
import "file:./lexer.uno" as lexer
import "file:./parser.uno" as parser
import "file:./check.uno" as check
import { type ImportedFunction } from "file:./check.uno"
import "file:./prove.uno" as prove
import {
  ProofPosix,
  ProofWeb,
  type ProofReport,
  type ProofFeedback,
  type ProofBindingFeedback,
  type ProofDiagnostic,
  type ProofEqualityFeedback,
  ProofReport,
  ProofGoal,
  ProofFailure,
  ProofDiagnostic,
} from "file:./prove.uno"
import "file:./fmt.uno" as fmt
import "file:./emit_js.uno" as emitJs
import "file:./emit_llvm.uno" as emitLlvm
import "file:./modules.uno" as modules
import {
  type LoadedModule,
  LoadedModule,
  type SourceOverlay,
  SourceOverlay,
} from "file:./modules.uno"
import "file:./ast.uno" as ast
import {
  type Module,
  type Decl,
  type Expr,
  type TypeExpr,
  type Param,
  type Import,
  type ImportItem,
  type Ctor,
  type CtorField,
  type ExternFn,
  ImpPlain,
  ImpAlias,
  ImpNamed,
  DFunction,
  DLet,
  DTypeEquation,
  DTypeSubset,
  DType,
  DExtern,
  DExternTarget,
  ExternWeb,
  ExternPosix,
  DTest,
  DLaw,
  DProof,
  EInt,
  EFloat,
  EBool,
  EStr,
  EList,
  ELet,
  EBlock,
  EIf,
  EMatch,
  ELambda,
  TENamed,
  CtorNullary,
  CtorPayload,
  CtorShape,
} from "file:./ast.uno"

type LlvmUnit = LlvmUnit(directory: String, index: Int)

type LlvmCompileJob = LlvmCompileJob(clang: String, unit: LlvmUnit)

type LlvmCompileOutcome =
  | LlvmCompiled
  | LlvmCompileRejected(unitFile: String, report: String)

type LlvmBackendCapacityError = LlvmBackendCapacityError(code: Int)

type LlvmCompileCommandError = LlvmCompileCommandError(message: String)

/// Compiler-private finite batch. This is the same bounded synchronous runtime
/// used by module checking; only the job and outcome types differ.
extern "rt:compiler/module_check" {
  function availableProcessors as compilerAvailableProcessors(unused: Int): Result<Int, Int>
  function run as runCompilerBatch(
    jobs: List<LlvmCompileJob>,
    operation: (LlvmCompileJob) => LlvmCompileOutcome,
    lanes: Int,
  ): Result<List<LlvmCompileOutcome>, Int>
}

extern "rt:compiler/llvm_units" {
  function split as splitLlvmUnits(
    inputFile: String,
    outputDirectory: String,
    unitCount: Int,
  ): Result<Int, Int>
}

export type CheckReport = CheckReport(
  report: String,
  tokenCount: Int,
  module: Option<Module>,
  diagnostics: List<Diagnostic>,
)

/// Closed build-target set. Target strings are decoded once at the CLI edge.
export type BuildTarget = Posix | Web

/// Full front-end for a single source buffer (no import graph).
export function checkSource(path: String, source: String): CheckReport {
  let lexed = lexer.lex(source: source)
  let n = match list.length(of: lexed.tokens) {
    Ok(v) => v,
    Err(_) => 0,
  }
  if (match list.length(of: lexed.diagnostics) {
    Ok(v) => v > 0,
    Err(_) => false,
  }) {
    let report = diag.renderAll(path: path, source: source, diags: lexed.diagnostics)
    return CheckReport(
      report: report,
      tokenCount: n,
      module: None,
      diagnostics: lexed.diagnostics,
    )
  } else {
    let parsed = parser.parse(tokens: lexed.tokens)
    if (match list.length(of: parsed.diagnostics) {
      Ok(v) => v > 0,
      Err(_) => false,
    }) {
      let report = diag.renderAll(path: path, source: source, diags: parsed.diagnostics)
      return CheckReport(
        report: report,
        tokenCount: n,
        module: Some(parsed.module),
        diagnostics: parsed.diagnostics,
      )
    } else {
      let placement = check.proofFileDiagnostics(path: path, module: parsed.module)
      if (match placement { [] => false, _ => true }) {
        return CheckReport(
          report: diag.renderAll(path: path, source: source, diags: placement),
          tokenCount: n,
          module: Some(parsed.module),
          diagnostics: placement,
        )
      }
      let checked = check.checkModule(module: parsed.module)
      if (match list.length(of: checked.diagnostics) {
        Ok(v) => v > 0,
        Err(_) => false,
      }) {
        let report = diag.renderAll(
          path: path,
          source: source,
          diags: checked.diagnostics,
        )
        return CheckReport(
          report: report,
          tokenCount: n,
          module: Some(parsed.module),
          diagnostics: checked.diagnostics,
        )
      } else {
        return CheckReport(
          report: "",
          tokenCount: n,
          module: Some(parsed.module),
          diagnostics: [],
        )
      }
    }
  }
}

/// Check entry path and all `file:` dependencies.
export function checkPath(path: String): CheckReport {
  let graph = modules.loadGraph(entryPath: path)
  if (match list.length(of: graph.diagnostics) {
    Ok(v) => v > 0,
    Err(_) => false,
  }) {
    return CheckReport(
      report: util.join(parts: graph.diagnostics, sep: "\n"),
      tokenCount: 0,
      module: None,
      diagnostics: [],
    )
  } else {
    let entry = lastModule(mods: graph.modules)
    return CheckReport(
      report: "",
      tokenCount: 0,
      module: match entry {
        None => None,
        Some(m) => Some(m.module),
      },
      diagnostics: [],
    )
  }
}

/// Verify laws against the exact source graph selected by a build target.
/// The law root remains authoritative even when the proof root omits imports.
export function provePath(
  entryPath: String,
  target: BuildTarget,
  lawsPath: String,
  proofsPath: String,
): Int {
  let canonicalEntry = modules.canonicalRootPath(path: entryPath)
  let canonicalLaws = modules.canonicalRootPath(path: lawsPath)
  let canonicalProofs = modules.canonicalRootPath(path: proofsPath)
  return match canonicalEntry {
    Err(error) => {
      io.eprint(message: "uno prove: cannot resolve entry root `" + entryPath + "`: " + error.message)
      produce 2
    },
    Ok(entryRoot) => match canonicalLaws {
      Err(error) => {
        io.eprint(message: "uno prove: cannot resolve law root `" + lawsPath + "`: " + error.message)
        produce 2
      },
      Ok(lawRoot) => match canonicalProofs {
        Err(error) => {
          io.eprint(message: "uno prove: cannot resolve proof root `" + proofsPath + "`: " + error.message)
          produce 2
        },
        Ok(proofRoot) => proveCanonicalRoots(
          entryRoot: entryRoot,
          target: target,
          lawRoot: lawRoot,
          proofRoot: proofRoot,
        ),
      },
    },
  }
}

function proveCanonicalRoots(
  entryRoot: String,
  target: BuildTarget,
  lawRoot: String,
  proofRoot: String,
): Int {
  let entryGraph = match target {
    Posix => modules.loadGraphForPosixEmitChecked(entryPath: entryRoot),
    Web => modules.loadGraphForEmitChecked(entryPath: entryRoot),
  }
  let lawGraph = modules.loadGraph(entryPath: lawRoot)
  let proofGraph = modules.loadGraph(entryPath: proofRoot)
  let entryLoadCode = reportProveGraph(label: "entry", diagnostics: entryGraph.diagnostics)
  let lawLoadCode = reportProveGraph(label: "law", diagnostics: lawGraph.diagnostics)
  let proofLoadCode = reportProveGraph(label: "proof", diagnostics: proofGraph.diagnostics)
  let loadCode = if (entryLoadCode == 2 || lawLoadCode == 2 || proofLoadCode == 2) {
    produce 2
  } else if (entryLoadCode == 1 || lawLoadCode == 1 || proofLoadCode == 1) {
    produce 1
  } else {
    produce 0
  }
  if (loadCode != 0) {
    return loadCode
  } else if (targetGraphHasForbiddenImport(mods: entryGraph.modules, target: target) == Yes) {
    return match target {
      Posix => {
        io.eprint(message: "error: posix target cannot import web: modules")
        produce 1
      },
      Web => {
        io.eprint(message: "error: web target cannot import posix: modules")
        produce 1
      },
    }
  } else {
    let result = prove.prove(
      backend: match target {
        Posix => ProofPosix,
        Web => ProofWeb,
      },
      entryRoot: entryRoot,
      entryModules: entryGraph.modules,
      lawModules: lawGraph.modules,
      proofModules: proofGraph.modules,
      lawRoot: lawRoot,
      proofRoot: proofRoot,
    )
    return if (result.report != "") {
      io.eprint(message: result.report)
      produce 1
    } else {
      io.print(message: "Uno source function laws proved: "
        + util.intToString(n: result.proved)
        + " (conditional on successful module initialization; trusted assumptions: 0)")
      produce 0
    }
  }
}

function reportProveGraph(label: String, diagnostics: List<String>): Int {
  return match diagnostics {
    [] => 0,
    [_, ..._] => {
      io.eprint(message: "uno prove: " + label + " graph could not be loaded/checked")
      io.eprint(message: util.join(parts: diagnostics, sep: "\n"))
      produce if (graphHasIoFailure(diagnostics: diagnostics) == Yes) {
        produce 2
      } else {
        produce 1
      }
    },
  }
}

function graphHasIoFailure(diagnostics: List<String>): Pred {
  return match diagnostics {
    [] => No,
    [message, ...rest] => if (
      util.contains(s: message, needle: "error[E0502]: module not found: `file:") == Yes
      || util.contains(s: message, needle: "error: cannot inspect ") == Yes
    ) {
      produce Yes
    } else {
      produce graphHasIoFailure(diagnostics: rest)
    },
  }
}

function lastModule(mods: List<LoadedModule>): Option<LoadedModule> {
  return list.last(of: mods)
}

/// Format: preserve an optional script shebang, then parse + pretty-print.
/// On parse failure, ensure a trailing newline without altering source text.
export function formatSource(source: String): String {
  let input = splitFormatShebang(source: source)
  return input.shebang + formatSourceBody(source: input.body)
}

type FormatInput = FormatInput(shebang: String, body: String)

function splitFormatShebang(source: String): FormatInput {
  let n = string.length(of: source)
  if (n > 1
    && util.charAt(s: source, i: 0) == "#"
    && util.charAt(s: source, i: 1) == "!") {
    let lineEnd = formatShebangLineEnd(source: source, i: 2)
    if (lineEnd < n) {
      let bodyStart = match lineEnd + 1 { Ok(v) => v, Err(_) => n }
      return FormatInput(
        shebang: string.slice(of: source, from: 0, to: bodyStart),
        body: string.slice(of: source, from: bodyStart, to: n),
      )
    } else {
      return FormatInput(shebang: ensureNl(source: source), body: "")
    }
  } else {
    return FormatInput(shebang: "", body: source)
  }
}

function formatShebangLineEnd(source: String, i: Int): Int {
  if (i >= string.length(of: source) || util.charAt(s: source, i: i) == "\n") {
    return i
  } else {
    return formatShebangLineEnd(
      source: source,
      i: match i + 1 { Ok(v) => v, Err(_) => string.length(of: source) },
    )
  }
}

function formatSourceBody(source: String): String {
  if (string.length(of: source) == 0) {
    return ""
  }
  // The compact AST does not yet carry trivia or anonymous record-type
  // fields. Preserve those carriers byte-for-byte instead of silently
  // deleting comments or schema fields; syntax-only formatting handles the
  // fully represented surfaces below.
  if (util.contains(s: source, needle: "//") == Yes
    || util.contains(s: source, needle: "import {\n") == Yes
    || util.contains(s: source, needle: " = {\n") == Yes) {
    return ensureNl(source: source)
  }
  let lexed = lexer.lex(source: source)
  if (match list.length(of: lexed.diagnostics) {
    Ok(v) => v > 0,
    Err(_) => false,
  }) {
    return ensureNl(source: source)
  } else {
    let parsed = parser.parse(tokens: lexed.tokens)
    if (match list.length(of: parsed.diagnostics) {
      Ok(v) => v > 0,
      Err(_) => false,
    }) {
      return ensureNl(source: source)
    } else {
      return fmt.formatModule(module: parsed.module)
    }
  }
}

function ensureNl(source: String): String {
  let n = string.length(of: source)
  if (n == 0) {
    return "\n"
  } else {
    let last = string.slice(of: source, from: match n - 1 {
      Ok(v) => v,
      Err(_) => 0,
    }, to: n)
    if (last == "\n") {
      return source
    } else {
      return source + "\n"
    }
  }
}

/// Build entry + file: deps → web ESM or POSIX executable (LLVM IR + clang).
/// Build is check-before-emit: invalid programs must never produce artifacts.
export function buildPath(path: String, outDir: String, target: BuildTarget): Int {
  return buildPathOpts(path: path, outDir: outDir, target: target, quiet: No)
}

/// Like `buildPath` but suppress success chatter (for `uno run` / shebang scripts).
export function buildPathQuiet(path: String, outDir: String, target: BuildTarget): Int {
  return buildPathOpts(path: path, outDir: outDir, target: target, quiet: Yes)
}

function buildPathOpts(
  path: String,
  outDir: String,
  target: BuildTarget,
  quiet: Pred,
): Int {
  let checked = checkPathBounded(sourcePath: path)
  if (checked != 0) {
    return checked
  }
  let graph = match target {
    Posix => modules.loadGraphForPosixEmit(entryPath: path),
    Web => modules.loadGraphForEmit(entryPath: path),
  }
  if (match list.length(of: graph.diagnostics) {
      Ok(v) => v > 0,
      Err(_) => false,
    }) {
      io.eprint(message: util.join(parts: graph.diagnostics, sep: "\n"))
      return 1
    } else {
      let nMods = match list.length(of: graph.modules) {
        Ok(v) => v,
        Err(_) => 0,
      }
      let lastOk = match list.last(of: graph.modules) {
        None => No,
        Some(_) => Yes,
      }
      if (nMods == 0) {
        io.eprint(message: "error: loadGraph returned 0 modules for " + path)
        return 2
      } else if (lastOk == No) {
        io.eprint(
          message: "error: loadGraph modules length="
            + util.intToString(n: nMods)
            + " but list.last is None for "
            + path,
        )
        return 2
      } else {
        let forbidden = targetGraphHasForbiddenImport(mods: graph.modules, target: target)
        if (forbidden == Yes) {
          return match target {
            Posix => {
              io.eprint(message: "error: posix target cannot import web: modules")
              produce 1
            },
            Web => {
              io.eprint(message: "error: web target cannot import posix: modules")
              produce 1
            },
          }
        } else {
          let mk = ensureDir(dir: outDir)
          if (mk != 0) {
            return mk
          } else {
            return match target {
              Web => emitWebGraph(mods: graph.modules, outDir: outDir, entryPath: path),
              Posix => emitLlvmGraph(
                mods: graph.modules,
                outDir: outDir,
                entryPath: path,
                quiet: quiet,
              ),
            }
          }
        }
      }
  }
}

/// Check in a bounded child process. Runtime values currently have process
/// lifetime, so this also gives check and emit separate arenas.
export function checkPathBounded(sourcePath: String): Int {
  let timeoutBin = match env.get(name: "UNO_TIMEOUT_BIN") {
    Some(path) => path,
    None => "/opt/homebrew/bin/timeout",
  }
  let self = match list.head(of: env.args(unused: 0)) {
    Some(executablePath) => executablePath,
    None => "",
  }
  if (string.length(of: self) == 0) {
    io.eprint(message: "error: cannot resolve current uno executable for build precheck")
    return 2
  } else {
    return match process.runLegacy(
      cmd: timeoutBin,
      args: ["--kill-after=2s", "120s", self, "check", sourcePath],
    ) {
      Err(e) => {
        io.eprint(message: "error: failed to run bounded build precheck: " + e.message)
        produce 2
      },
      Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
        process: child,
        errors: errors,
        operation: "pipeline.checkPathBounded",
      ),
      Ok(RunResult(exitCode, stdout, stderr)) => {
        if (string.length(of: stdout) > 0) {
          io.print(message: stdout)
        }
        if (string.length(of: stderr) > 0) {
          io.eprint(message: stderr)
        }
        if (exitCode == 0) {
          produce 0
        } else if (exitCode == 124 || exitCode == 137) {
          io.eprint(message: "error: build precheck exceeded its 120s bound")
          produce 2
        } else {
          produce 1
        }
      },
    }
  }
}

function graphImportsScheme(mods: List<LoadedModule>, scheme: String): Pred {
  return match mods {
    [] => No,
    [m, ...rest] => if (importsScheme(imports: m.module.imports, scheme: scheme) == Yes) {
      produce Yes
    } else {
      produce graphImportsScheme(mods: rest, scheme: scheme)
    },
  }
}

function targetGraphHasForbiddenImport(mods: List<LoadedModule>, target: BuildTarget): Pred {
  return match target {
    Posix => graphImportsScheme(mods: mods, scheme: "web:"),
    Web => graphImportsScheme(mods: mods, scheme: "posix:"),
  }
}

function importsScheme(imports: List<Import>, scheme: String): Pred {
  return match imports {
    [] => No,
    [imp, ...rest] => {
      let path = match imp {
        ImpPlain(path: p, span: _) => p,
        ImpAlias(path: p, name: _, span: _) => p,
        ImpNamed(path: p, items: _, span: _) => p,
      }
      if (util.startsWith(s: path, prefix: scheme) == Yes) {
        produce Yes
      } else {
        produce importsScheme(imports: rest, scheme: scheme)
      }
    },
  }
}

export function buildSource(
  path: String,
  source: String,
  outDir: String,
  target: BuildTarget,
): Int {
  // Prefer graph load (reads disk) so file: deps resolve.
  // `source` kept for API compatibility with single-buffer callers.
  if (string.length(of: source) < 0) {
    return 2
  } else {
    return buildPath(path: path, outDir: outDir, target: target)
  }
}

function ensureDir(dir: String): Int {
  let =run = process.runLegacy(cmd: "mkdir", args: ["-p", dir])
  return match run {
    Err(e) => {
      io.eprint(message: "error: mkdir: " + e.message)
      produce 2
    },
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: "pipeline.ensureDir",
    ),
    Ok(RunResult(exitCode, _, stderr)) => if (exitCode == 0) {
      produce 0
    } else {
      io.eprint(message: stderr)
      produce 2
    },
  }
}

function emitWebGraph(
  mods: List<LoadedModule>,
  outDir: String,
  entryPath: String,
): Int {
  let runtimeDir = outDir + "/runtime"
  let made = ensureDir(dir: runtimeDir)
  if (made != 0) {
    return made
  } else {
    let copied = copyWebRuntime(runtimeDir: runtimeDir)
    return if (copied == 0) {
        produce emitWebGraphGo(
          mods: mods,
          allMods: mods,
          outDir: outDir,
          entryPath: entryPath,
          code: 0,
        )
      } else {
        produce copied
    }
  }
}

function copyWebRuntime(runtimeDir: String): Int {
  let =shared = process.runLegacy(
    cmd: "cp",
    args: [
      modules.libraryPath(relative: "runtime/uno_runtime.mjs"),
      runtimeDir + "/uno_runtime.mjs",
    ],
  )
  return match shared {
    Err(e) => {
      io.eprint(message: "error: copy web runtime: " + e.message)
      produce 2
    },
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: "pipeline.copyWebRuntime.shared",
    ),
    Ok(RunResult(exitCode, _, stderr)) => if (exitCode != 0) {
      io.eprint(message: "error: copy web runtime: " + stderr)
      produce 2
    } else {
      let made = ensureDir(dir: runtimeDir + "/std")
      if (made != 0) {
        produce made
      } else {
        let =std = process.runLegacy(
          cmd: "cp",
          args: [
            "-R",
            modules.libraryPath(relative: "runtime/std/."),
            runtimeDir + "/std",
          ],
        )
        produce match std {
          Err(e) => {
            io.eprint(message: "error: copy portable web runtime: " + e.message)
            produce 2
          },
          Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
            process: child,
            errors: errors,
            operation: "pipeline.copyWebRuntime.std",
          ),
          Ok(RunResult(exitCode, _, stderr)) => if (exitCode == 0) {
            produce 0
          } else {
            io.eprint(message: "error: copy portable web runtime: " + stderr)
            produce 2
          },
        }
      }
    },
  }
}

function emitWebGraphGo(
  mods: List<LoadedModule>,
  allMods: List<LoadedModule>,
  outDir: String,
  entryPath: String,
  code: Int,
): Int {
  return match mods {
    [] => {
      io.print(message: "build: web → " + outDir)
      produce code
    },
    [m, ...rest] => {
      if (m.emitSource == No) {
        produce emitWebGraphGo(
          mods: rest,
          allMods: allMods,
          outDir: outDir,
          entryPath: entryPath,
          code: code,
        )
      } else {
        let layout = jsLayout(path: m.path, outDir: outDir)
        let made = ensureDir(dir: layout.dir)
        if (made != 0) {
          produce made
        } else {
          let copiedShims = copyExternShims(
            decls: m.module.decls,
            sourcePath: m.path,
            outputDir: layout.dir,
          )
          if (copiedShims != 0) {
            produce copiedShims
          } else {
            let body = emitJs.emitModuleWithImports(
              module: m.module,
              sourcePath: m.path,
              runtimePrefix: layout.runtimePrefix,
              stdPrefix: layout.stdPrefix,
              functions: modules.importedFunctionsFor(
                imports: m.module.imports,
                fromPath: m.path,
                loaded: allMods,
              ),
            )
            let w = hostFs.writeText(file: layout.file, contents: body)
            produce match w {
              Err(e) => {
                io.eprint(message: "error: " + e.message)
                produce 2
              },
              Ok(_) => {
                io.print(message: layout.file + ": emitted")
                produce emitWebGraphGo(
                  mods: rest,
                  allMods: allMods,
                  outDir: outDir,
                  entryPath: entryPath,
                  code: code,
                )
              },
            }
          }
        }
      }
    },
  }
}

type JsLayout = JsLayout(
  file: String,
  dir: String,
  runtimePrefix: String,
  stdPrefix: String,
)

function jsLayout(path: String, outDir: String): JsLayout {
  let marker = "lib/std/"
  let at = indexOfText(s: path, needle: marker, i: 0)
  if (at < 0) {
    return JsLayout(
      file: outDir + "/" + modules.pathStem(path: path) + ".mjs",
      dir: outDir,
      runtimePrefix: "./runtime",
      stdPrefix: "./std",
    )
  } else {
    let from = match at + string.length(of: marker) { Ok(v) => v, Err(_) => at }
    let suffix = string.slice(of: path, from: from, to: string.length(of: path))
    let stem = stripUnoExtension(path: suffix)
    let depth = slashCount(s: stem, i: 0, count: 0)
    let relative = "std/" + stem + ".mjs"
    let file = outDir + "/" + relative
    return JsLayout(
      file: file,
      dir: parentDir(path: file),
      runtimePrefix: runtimeUp(depth: depth, acc: "../") + "runtime",
      stdPrefix: stdUp(depth: depth, acc: "."),
    )
  }
}

function copyExternShims(
  decls: List<Decl>,
  sourcePath: String,
  outputDir: String,
): Int {
  return match decls {
    [] => 0,
    [decl, ...rest] => match decl {
      DExtern(path: path, fns: _, span: _) => copyExternShim(
        path: path,
        rest: rest,
        sourcePath: sourcePath,
        outputDir: outputDir,
      ),
      DExternTarget(path: path, target: target, body: _, span: _) => match target {
        ExternWeb => copyExternShim(
          path: path,
          rest: rest,
          sourcePath: sourcePath,
          outputDir: outputDir,
        ),
        ExternPosix => copyExternShims(
          decls: rest,
          sourcePath: sourcePath,
          outputDir: outputDir,
        ),
      },
      _ => copyExternShims(decls: rest, sourcePath: sourcePath, outputDir: outputDir),
    },
  }
}

function copyExternShim(
  path: String,
  rest: List<Decl>,
  sourcePath: String,
  outputDir: String,
): Int {
  if (util.startsWith(s: path, prefix: "./") == Yes
    || util.startsWith(s: path, prefix: "rt:uno/") == Yes) {
    let relative = if (util.startsWith(s: path, prefix: "rt:uno/") == Yes) {
      let name = string.slice(of: path, from: 7, to: string.length(of: path))
      produce name + "_shim.mjs"
    } else {
      produce string.slice(of: path, from: 2, to: string.length(of: path))
    }
    let source = modules.dirOf(path: sourcePath) + "/" + relative
    let target = outputDir + "/" + relative
    let made = ensureDir(dir: parentDir(path: target))
    if (made != 0) {
      return made
    } else {
      return match process.runLegacy(cmd: "cp", args: [source, target]) {
        Err(e) => {
          io.eprint(message: "error: copy extern shim " + source + ": " + e.message)
          produce 2
        },
        Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
          process: child,
          errors: errors,
          operation: "pipeline.copyExternShim",
        ),
        Ok(RunResult(exitCode, _, stderr)) => if (exitCode == 0) {
          produce copyExternShims(
            decls: rest,
            sourcePath: sourcePath,
            outputDir: outputDir,
          )
        } else {
          io.eprint(message: "error: copy extern shim " + source + ": " + stderr)
          produce 2
        },
      }
    }
  } else {
    return copyExternShims(decls: rest, sourcePath: sourcePath, outputDir: outputDir)
  }
}

function indexOfText(s: String, needle: String, i: Int): Int {
  let n = string.length(of: s)
  let m = string.length(of: needle)
  if (i > match n - m { Ok(v) => v, Err(_) => 0 }) {
    return -1
  } else if (string.slice(of: s, from: i, to: match i + m { Ok(v) => v, Err(_) => n }) == needle) {
    return i
  } else {
    return indexOfText(
      s: s,
      needle: needle,
      i: match i + 1 { Ok(v) => v, Err(_) => i },
    )
  }
}

function stripUnoExtension(path: String): String {
  let n = string.length(of: path)
  if (util.endsWith(s: path, suffix: ".uno") == Yes) {
    return string.slice(of: path, from: 0, to: match n - 4 { Ok(v) => v, Err(_) => n })
  } else {
    return path
  }
}

function slashCount(s: String, i: Int, count: Int): Int {
  if (i >= string.length(of: s)) {
    return count
  } else {
    let next = match i + 1 { Ok(v) => v, Err(_) => i }
    let count2 = if (util.charAt(s: s, i: i) == "/") {
      produce match count + 1 { Ok(v) => v, Err(_) => count }
    } else {
      produce count
    }
    return slashCount(s: s, i: next, count: count2)
  }
}

function runtimeUp(depth: Int, acc: String): String {
  if (depth <= 0) {
    return acc
  } else {
    return runtimeUp(
      depth: match depth - 1 { Ok(v) => v, Err(_) => 0 },
      acc: "../" + acc,
    )
  }
}

function stdUp(depth: Int, acc: String): String {
  if (depth <= 0) {
    return acc
  } else {
    return stdUp(
      depth: match depth - 1 { Ok(v) => v, Err(_) => 0 },
      acc: "../" + acc,
    )
  }
}

function parentDir(path: String): String {
  return parentDirGo(path: path, i: string.length(of: path))
}

function parentDirGo(path: String, i: Int): String {
  if (i <= 0) {
    return "."
  } else {
    let before = match i - 1 { Ok(v) => v, Err(_) => 0 }
    if (util.charAt(s: path, i: before) == "/") {
      return string.slice(of: path, from: 0, to: before)
    } else {
      return parentDirGo(path: path, i: before)
    }
  }
}

function emitLlvmGraph(
  mods: List<LoadedModule>,
  outDir: String,
  entryPath: String,
  quiet: Pred,
): Int {
  let stem = modules.pathStem(path: entryPath)
  let llFile = outDir + "/" + stem + ".ll"
  let externCFile = outDir + "/" + stem + ".extern.c"
  let binFile = outDir + "/" + stem
  let body = emitLlvm.emitProgram(mods: mods, entryPath: entryPath)
  let externC = emitLlvm.emitPosixExternAdapters(mods: mods)
  if (util.startsWith(s: body, prefix: "; ERROR:") == Yes) {
    io.eprint(message: body)
    return 2
  } else {
    return emitLlvmGraphWrite(
      llFile: llFile,
      externCFile: externCFile,
      binFile: binFile,
      body: body,
      externC: externC,
      outDir: outDir,
      quiet: quiet,
    )
  }
}

function clangTargetTriple(unused: Int): String {
  if (unused < 0) {
    return "arm64-apple-macosx14.0.0"
  }
  return match env.get(name: "UNO_TARGET_TRIPLE") {
    None => "arm64-apple-macosx14.0.0",
    Some(t) => if (string.length(of: t) > 0) {
      produce t
    } else {
      produce "arm64-apple-macosx14.0.0"
    },
  }
}

/// Clang argv including `-target` from `UNO_TARGET_TRIPLE` (default arm64 Darwin).
/// Must match `emit_llvm.hostTargetTriple` so IR triple and object arch agree.
function clangLinkArgs(llFile: String, externCFile: String, binFile: String): List<String> {
  return [
    "-O2",
    "-DUNO_OFFSET_LIST_VIEWS=1",
    "-ffunction-sections",
    "-fdata-sections",
    "-target",
    clangTargetTriple(unused: 0),
    "-Wno-override-module",
    "-Wl,-dead_strip",
    "-o",
    binFile,
    llFile,
    externCFile,
    "-I",
    ".",
    "-lpthread",
    "-lm",
  ]
}

function clangCompileUnitArgs(unit: LlvmUnit): List<String> {
  return [
    "-O2",
    "-ffunction-sections",
    "-fdata-sections",
    "-target",
    clangTargetTriple(unused: 0),
    "-Wno-override-module",
    "-c",
    "-o",
    llvmUnitObjectFile(unit: unit),
    llvmUnitIrFile(unit: unit),
  ]
}

function llvmUnitIrFile(unit: LlvmUnit): String {
  return unit.directory + "/unit-" + int.toString(of: unit.index) + ".ll"
}

function llvmUnitObjectFile(unit: LlvmUnit): String {
  return unit.directory + "/unit-" + int.toString(of: unit.index) + ".o"
}

function prependObjectFiles(
  units: List<LlvmUnit>,
  onto: List<String>,
): List<String> {
  return match units {
    [] => onto,
    [unit, ...rest] => list.prepend(
      item: llvmUnitObjectFile(unit: unit),
      onto: prependObjectFiles(units: rest, onto: onto),
    ),
  }
}

function prependStrings(values: List<String>, onto: List<String>): List<String> {
  return match values {
    [] => onto,
    [value, ...rest] => list.prepend(
      item: value,
      onto: prependStrings(values: rest, onto: onto),
    ),
  }
}

function clangObjectLinkArgs(
  units: List<LlvmUnit>,
  externCFile: String,
  binFile: String,
): List<String> {
  return prependStrings(
    values: [
      // This link step also compiles the generated POSIX adapter/runtime C.
      // Keep it optimized just like the single-unit clang path.
      "-O2",
      "-DUNO_OFFSET_LIST_VIEWS=1",
      "-ffunction-sections",
      "-fdata-sections",
      "-target",
      clangTargetTriple(unused: 0),
      "-Wl,-dead_strip",
      "-o",
      binFile,
    ],
    onto: prependObjectFiles(units: units, onto: [
      externCFile,
      "-I",
      ".",
      "-lpthread",
      "-lm",
    ]),
  )
}

type LlvmOptResolution =
  | LlvmOptResolved(path: String)
  | LlvmOptUnavailable(message: String)

/// Resolve the LLVM verifier to one exact executable path. PATH lookup is not
/// used here: verifying the emitted module is a required compiler phase, so
/// the selected LLVM installation must be reproducible and visible in build
/// diagnostics. Nonstandard toolchains select their verifier explicitly with
/// `UNO_OPT_BIN`.
function resolveLlvmOpt(unused: Int): LlvmOptResolution {
  if (unused != 0) {
    return LlvmOptUnavailable(message: "LLVM verifier resolution invariant")
  }
  return match env.get(name: "UNO_OPT_BIN") {
    Some(configured) => if (string.length(of: configured) == 0) {
      produce LlvmOptUnavailable(message: "UNO_OPT_BIN is set but empty")
    } else {
      produce requireConfiguredLlvmOpt(path: configured)
    },
    None => findDefaultLlvmOpt(candidates: [
      "/opt/homebrew/opt/llvm/bin/opt",
      "/usr/local/opt/llvm/bin/opt",
      "/usr/bin/opt",
      "/usr/local/bin/opt",
    ]),
  }
}

function requireConfiguredLlvmOpt(path: String): LlvmOptResolution {
  return match hostFs.presence(file: path) {
    Err(error) => LlvmOptUnavailable(
      message: "cannot inspect LLVM verifier `" + path + "`: " + error.message,
    ),
    Ok(Missing) => LlvmOptUnavailable(message: "UNO_OPT_BIN does not exist: " + path),
    Ok(Present) => LlvmOptResolved(path: path),
  }
}

function findDefaultLlvmOpt(candidates: List<String>): LlvmOptResolution {
  return match candidates {
    [] => LlvmOptUnavailable(
      message: "LLVM opt was not found in a configured default location; set UNO_OPT_BIN to its exact path",
    ),
    [candidate, ...rest] => match hostFs.presence(file: candidate) {
      Err(error) => LlvmOptUnavailable(
        message: "cannot inspect LLVM verifier `" + candidate + "`: " + error.message,
      ),
      Ok(Present) => LlvmOptResolved(path: candidate),
      Ok(Missing) => findDefaultLlvmOpt(candidates: rest),
    },
  }
}

type VerifierArgumentsError = VerifierArgumentsError(message: String)

function llvmVerifierArguments(
  values: List<String>,
  acc: List<Argument>,
): Result<List<Argument>, VerifierArgumentsError> {
  return match values {
    [] => Ok(list.reverse(of: acc)),
    [value, ...rest] => match process.argument(value: value) {
      Err(error) => Err(VerifierArgumentsError(
        message: "invalid LLVM verifier argument `" + value + "`: " + error.message,
      )),
      Ok(argument) => llvmVerifierArguments(
        values: rest,
        acc: list.prepend(item: argument, onto: acc),
      ),
    },
  }
}

function verifierOutput(contents: Bytes): String {
  return match bytes.toUtf8(of: contents) {
    Some(text) => text,
    None => "<LLVM verifier emitted non-UTF-8 diagnostics ("
      + int.toString(of: bytes.length(of: contents)) + " bytes)>",
  }
}

/// Run LLVM's verifier with explicit time and output bounds. A nonzero result
/// is returned directly to `emitLlvmGraphWrite`; the Clang branch is therefore
/// unreachable for malformed IR, verifier crashes, missing tools, and resource
/// limit failures alike.
function verifyLlvmFile(llFile: String): Int {
  return match resolveLlvmOpt(unused: 0) {
    LlvmOptUnavailable(message) => {
      io.eprint(message: "error: " + message)
      produce 2
    },
    LlvmOptResolved(opt) => match posixPath.fromString(value: opt) {
      Err(error) => {
        io.eprint(message: "error: invalid LLVM verifier path `" + opt + "`: " + error.message)
        produce 2
      },
      Ok(optPath) => match llvmVerifierArguments(
        values: ["-passes=verify", "-disable-output", llFile],
        acc: [],
      ) {
        Err(VerifierArgumentsError(message)) => {
          io.eprint(message: "error: " + message)
          produce 2
        },
        Ok(arguments) => match process.runTimeout(milliseconds: 30000) {
          Err(error) => {
            io.eprint(message: "error: invalid LLVM verifier timeout: " + error.message)
            produce 2
          },
          Ok(timeout) => match process.outputLimit(bytes: 1048576) {
            Err(error) => {
              io.eprint(message: "error: invalid LLVM verifier output limit: " + error.message)
              produce 2
            },
            Ok(limit) => match process.run(request: RunRequest(
              command: Command(
                program: process.executable(path: optPath),
                arguments: arguments,
              ),
              environment: InheritEnvironment,
              workingDirectory: InheritWorkingDirectory,
              input: RunClosedInput,
              timeout: timeout,
              stdoutLimit: limit,
              stderrLimit: limit,
            )) {
              Err(error) => {
                io.eprint(message: "error: LLVM verifier spawn: " + error.message)
                produce 2
              },
              Ok(BoundedCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
                process: child,
                errors: errors,
                operation: "pipeline.verifyLlvmFile",
              ),
              Ok(CompletedWithCleanupErrors(Capture(status, stdout, stderr), errors)) => {
                io.eprint(
                  message: "error: LLVM verifier cleanup failed: " + inspect(errors)
                    + "; status=" + inspect(status)
                    + "; stdout=" + verifierOutput(contents: stdout)
                    + "; stderr=" + verifierOutput(contents: stderr),
                )
                produce 2
              },
              Ok(LimitExceededWithCleanupErrors(limitKind, stdout, stderr, errors)) => {
                io.eprint(
                  message: "error: LLVM verifier exceeded " + inspect(limitKind)
                    + " and cleanup failed: " + inspect(errors)
                    + "; stdout=" + verifierOutput(contents: stdout)
                    + "; stderr=" + verifierOutput(contents: stderr),
                )
                produce 2
              },
              Ok(LimitExceeded(limitKind, stdout, stderr)) => {
                io.eprint(
                  message: "error: LLVM verifier exceeded " + inspect(limitKind)
                    + "; stdout=" + verifierOutput(contents: stdout)
                    + "; stderr=" + verifierOutput(contents: stderr),
                )
                produce 2
              },
              Ok(Completed(Capture(Exited(0), _, _))) => 0,
              Ok(Completed(Capture(Exited(code), stdout, stderr))) => {
                io.eprint(
                  message: "error: LLVM verifier rejected `" + llFile + "` (exit "
                    + int.toString(of: code) + ")"
                    + "; stdout=" + verifierOutput(contents: stdout)
                    + "; stderr=" + verifierOutput(contents: stderr),
                )
                produce 2
              },
              Ok(Completed(Capture(Signaled(signal), stdout, stderr))) => {
                io.eprint(
                  message: "error: LLVM verifier was terminated by signal "
                    + int.toString(of: signal)
                    + "; stdout=" + verifierOutput(contents: stdout)
                    + "; stderr=" + verifierOutput(contents: stderr),
                )
                produce 2
              },
            },
          },
        },
      },
    },
  }
}

function llvmBackendUnitCount(body: String): Result<Int, LlvmBackendCapacityError> {
  return match compilerAvailableProcessors(unused: 0) {
    Err(code) => Err(LlvmBackendCapacityError(code: code)),
    Ok(processors) => {
      let bodyBytes = string.utf8ByteLength(of: body)
      let rounded = match bodyBytes + 2097151 {
        Ok(value) => value,
        Err(_) => bodyBytes,
      }
      let bySize = match rounded / 2097152 {
        Ok(value) => value,
        Err(_) => 1,
      }
      let wanted = if (bySize < 1) { produce 1 } else { produce bySize }
      produce Ok(if (wanted < processors) { produce wanted } else { produce processors })
    },
  }
}

function llvmCompileJobs(
  units: List<LlvmUnit>,
  clang: String,
  reversed: List<LlvmCompileJob>,
): List<LlvmCompileJob> {
  return match units {
    [] => list.reverse(of: reversed),
    [unit, ...rest] => llvmCompileJobs(
      units: rest,
      clang: clang,
      reversed: list.prepend(item: LlvmCompileJob(clang: clang, unit: unit), onto: reversed),
    ),
  }
}

function llvmUnitIdentities(
  directory: String,
  count: Int,
  index: Int,
  reversed: List<LlvmUnit>,
): List<LlvmUnit> {
  if (index >= count) {
    return list.reverse(of: reversed)
  }
  return llvmUnitIdentities(
    directory: directory,
    count: count,
    index: match index + 1 {
      Ok(value) => value,
      Err(_) => panic("LLVM unit index overflow"),
    },
    reversed: list.prepend(
      item: LlvmUnit(directory: directory, index: index),
      onto: reversed,
    ),
  )
}

function compileLlvmUnit(job: LlvmCompileJob): LlvmCompileOutcome {
  let irFile = llvmUnitIrFile(unit: job.unit)
  return match llvmCompileCommand(
    clang: job.clang,
    values: clangCompileUnitArgs(unit: job.unit),
  ) {
    Err(LlvmCompileCommandError(message)) => LlvmCompileRejected(
      unitFile: irFile,
      report: message,
    ),
    Ok(command) => match process.runTimeout(milliseconds: 300000) {
      Err(error) => LlvmCompileRejected(unitFile: irFile, report: error.message),
      Ok(timeout) => match process.outputLimit(bytes: 4194304) {
        Err(error) => LlvmCompileRejected(unitFile: irFile, report: error.message),
        Ok(limit) => match process.run(request: RunRequest(
          command: command,
          environment: InheritEnvironment,
          workingDirectory: InheritWorkingDirectory,
          input: RunClosedInput,
          timeout: timeout,
          stdoutLimit: limit,
          stderrLimit: limit,
        )) {
          Err(error) => LlvmCompileRejected(
            unitFile: irFile,
            report: "clang spawn: " + error.message,
          ),
          Ok(BoundedCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
            process: child,
            errors: errors,
            operation: "pipeline.compileLlvmUnit",
          ),
          Ok(Completed(Capture(Exited(0), _, _))) => LlvmCompiled,
          Ok(Completed(Capture(Exited(code), stdout, stderr))) => LlvmCompileRejected(
            unitFile: irFile,
            report: "clang exit " + int.toString(of: code)
              + llvmCompileOutput(stdout: stdout, stderr: stderr),
          ),
          Ok(Completed(Capture(Signaled(signal), stdout, stderr))) => LlvmCompileRejected(
            unitFile: irFile,
            report: "clang signal " + int.toString(of: signal)
              + llvmCompileOutput(stdout: stdout, stderr: stderr),
          ),
          Ok(CompletedWithCleanupErrors(capture, errors)) => LlvmCompileRejected(
            unitFile: irFile,
            report: "clang cleanup failed: " + inspect(errors)
              + "; capture=" + inspect(capture),
          ),
          Ok(LimitExceeded(kind, stdout, stderr)) => LlvmCompileRejected(
            unitFile: irFile,
            report: "clang exceeded " + inspect(kind)
              + llvmCompileOutput(stdout: stdout, stderr: stderr),
          ),
          Ok(LimitExceededWithCleanupErrors(kind, stdout, stderr, errors)) => LlvmCompileRejected(
            unitFile: irFile,
            report: "clang exceeded " + inspect(kind) + " and cleanup failed: "
              + inspect(errors) + llvmCompileOutput(stdout: stdout, stderr: stderr),
          ),
        },
      },
    },
  }
}

function llvmCompileCommand(
  clang: String,
  values: List<String>,
): Result<Command, LlvmCompileCommandError> {
  let program = if (string.contains(of: clang, substring: "/")) {
    produce match posixPath.fromString(value: clang) {
      Err(error) => Err(LlvmCompileCommandError(
        message: "invalid clang path `" + clang + "`: " + error.message,
      )),
      Ok(path) => Ok(process.executable(path: path)),
    }
  } else {
    produce match process.searchPath(name: clang) {
      Err(error) => Err(LlvmCompileCommandError(
        message: "invalid clang executable `" + clang + "`: " + error.message,
      )),
      Ok(found) => Ok(found),
    }
  }
  return match program {
    Err(error) => Err(error),
    Ok(resolved) => match llvmCompileArguments(values: values, acc: []) {
      Err(error) => Err(error),
      Ok(arguments) => Ok(Command(program: resolved, arguments: arguments)),
    },
  }
}

function llvmCompileArguments(
  values: List<String>,
  acc: List<Argument>,
): Result<List<Argument>, LlvmCompileCommandError> {
  return match values {
    [] => Ok(list.reverse(of: acc)),
    [value, ...rest] => match process.argument(value: value) {
      Err(error) => Err(LlvmCompileCommandError(
        message: "invalid clang argument `" + value + "`: " + error.message,
      )),
      Ok(argument) => llvmCompileArguments(
        values: rest,
        acc: list.prepend(item: argument, onto: acc),
      ),
    },
  }
}

function llvmCompileOutput(stdout: Bytes, stderr: Bytes): String {
  return "; stdout=" + verifierOutput(contents: stdout)
    + "; stderr=" + verifierOutput(contents: stderr)
}

function reportLlvmCompileOutcomes(
  outcomes: List<LlvmCompileOutcome>,
  failed: Pred,
): Pred {
  return match outcomes {
    [] => failed,
    [outcome, ...rest] => match outcome {
      LlvmCompiled => reportLlvmCompileOutcomes(outcomes: rest, failed: failed),
      LlvmCompileRejected(unitFile, report) => {
        io.eprint(message: "error: LLVM unit `" + unitFile + "`: " + report)
        produce reportLlvmCompileOutcomes(outcomes: rest, failed: Yes)
      },
    },
  }
}

function compileLlvmJobsSequential(
  jobs: List<LlvmCompileJob>,
  reversed: List<LlvmCompileOutcome>,
): List<LlvmCompileOutcome> {
  return match jobs {
    [] => list.reverse(of: reversed),
    [job, ...rest] => compileLlvmJobsSequential(
      jobs: rest,
      reversed: list.prepend(item: compileLlvmUnit(job: job), onto: reversed),
    ),
  }
}

function runClangLink(
  clang: String,
  args: List<String>,
  binFile: String,
  outDir: String,
  quiet: Pred,
  operation: String,
): Int {
  let =run = process.runLegacy(cmd: clang, args: args)
  return match run {
    Err(error) => {
      io.eprint(message: "error: clang spawn: " + error.message)
      produce 2
    },
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: operation,
    ),
    Ok(RunResult(exitCode, _, stderr)) => if (exitCode == 0) {
      if (quiet == No) {
        io.print(message: binFile + ": POSIX binary")
        io.print(message: "build: posix (llvm) → " + outDir)
        produce 0
      } else {
        produce 0
      }
    } else {
      io.eprint(message: stderr)
      produce 2
    },
  }
}

function compilePartitionedLlvm(
  clang: String,
  llFile: String,
  externCFile: String,
  binFile: String,
  outDir: String,
  quiet: Pred,
  unitCount: Int,
): Int {
  let objectDirectory = binFile + ".objects"
  let made = ensureDir(dir: objectDirectory)
  if (made != 0) {
    return made
  }
  return match splitLlvmUnits(
    inputFile: llFile,
    outputDirectory: objectDirectory,
    unitCount: unitCount,
  ) {
    Err(code) => {
      io.eprint(
        message: "error: LLVM partition runtime failed with POSIX code "
          + int.toString(of: code),
      )
      produce 2
    },
    Ok(written) => if (written != unitCount) {
      io.eprint(
        message: "error: LLVM partition runtime wrote " + int.toString(of: written)
          + " units; expected " + int.toString(of: unitCount),
      )
      produce 2
    } else {
      let units = llvmUnitIdentities(
        directory: objectDirectory,
        count: unitCount,
        index: 0,
        reversed: [],
      )
      let jobs = llvmCompileJobs(units: units, clang: clang, reversed: [])
      produce match runCompilerBatch(
        jobs: jobs,
        operation: compileLlvmUnit,
        lanes: unitCount,
      ) {
        Err(_) => if (reportLlvmCompileOutcomes(
          outcomes: compileLlvmJobsSequential(jobs: jobs, reversed: []),
          failed: No,
        ) == Yes) {
          produce 2
        } else {
          produce runClangLink(
            clang: clang,
            args: clangObjectLinkArgs(
              units: units,
              externCFile: externCFile,
              binFile: binFile,
            ),
            binFile: binFile,
            outDir: outDir,
            quiet: quiet,
            operation: "pipeline.compilePartitionedLlvm.link",
          )
        },
        Ok(outcomes) => if (reportLlvmCompileOutcomes(
          outcomes: outcomes,
          failed: No,
        ) == Yes) {
          produce 2
        } else {
          produce runClangLink(
            clang: clang,
            args: clangObjectLinkArgs(
              units: units,
              externCFile: externCFile,
              binFile: binFile,
            ),
            binFile: binFile,
            outDir: outDir,
            quiet: quiet,
            operation: "pipeline.compilePartitionedLlvm.link",
          )
        },
      }
    },
  }
}

function emitLlvmGraphWrite(
  llFile: String,
  externCFile: String,
  binFile: String,
  body: String,
  externC: String,
  outDir: String,
  quiet: Pred,
): Int {
  let w = hostFs.writeText(file: llFile, contents: body)
  return match w {
    Err(e) => {
      io.eprint(message: "error: " + e.message)
      produce 2
    },
    Ok(_) => if (verifyLlvmFile(llFile: llFile) != 0) {
      produce 2
    } else {
      produce match hostFs.writeText(file: externCFile, contents: externC) {
      Err(e) => {
        io.eprint(message: "error: " + e.message)
        produce 2
      },
      Ok(_) => {
      // The compiler emits the whole runtime in LLVM IR. Clang links only that
      // IR, its generated exact POSIX adapters, and explicitly named system
      // libraries; there is no handwritten runtime object.
      // -O2: recursive frontend frames under -O0 smash stack locals (gen2 lex
      // corrupts source). Optimize so selfhost can rebuild itself.
      // Always pass -target matching IR triple (UNO_TARGET_TRIPLE) so a non-default
      // triple produces a real cross binary, not host-arch Mach-O with a fake triple.
      let clang = match env.get(name: "UNO_CLANG_BIN") {
        Some(configured) => configured,
        None => "clang",
      }
      if (string.length(of: clang) == 0) {
        io.eprint(message: "error: UNO_CLANG_BIN is set but empty")
        produce 2
      } else {
        produce match llvmBackendUnitCount(body: body) {
          Err(LlvmBackendCapacityError(_)) => runClangLink(
            clang: clang,
            args: clangLinkArgs(
              llFile: llFile,
              externCFile: externCFile,
              binFile: binFile,
            ),
            binFile: binFile,
            outDir: outDir,
            quiet: quiet,
            operation: "pipeline.emitLlvmGraphWrite.clangSequentialFallback",
          ),
          Ok(unitCount) => if (unitCount < 2) {
            produce runClangLink(
              clang: clang,
              args: clangLinkArgs(
                llFile: llFile,
                externCFile: externCFile,
                binFile: binFile,
              ),
              binFile: binFile,
              outDir: outDir,
              quiet: quiet,
              operation: "pipeline.emitLlvmGraphWrite.clang",
            )
          } else {
            produce compilePartitionedLlvm(
              clang: clang,
              llFile: llFile,
              externCFile: externCFile,
              binFile: binFile,
              outDir: outDir,
              quiet: quiet,
              unitCount: unitCount,
            )
          },
        }
      }
      },
      }
    },
  }
}

/// LSP: handle one JSON-RPC body (or a full framed message).
/// Returns framed response text (may be empty for notifications / exit).
/// Second field of result: Yes when the server should stop.
export type LspStep = LspStep(reply: String, done: Pred)

/// Open editor buffers. Source, version, and analysis are one snapshot, so an
/// LSP reply can never accidentally combine diagnostics from one document
/// version with text from another. Updates analyze exactly once before the
/// immutable snapshot is installed.
export type LspState =
  | LspEmpty
  | LspDocument(
      uri: String,
      text: String,
      version: Int,
      analysis: CheckReport,
      rest: LspState,
    )

export type LspStateStep = LspStateStep(reply: String, done: Pred, state: LspState)

type LspProofConfig = LspProofConfig(
  entryRoot: String,
  target: BuildTarget,
  lawRoot: String,
  proofRoot: String,
)

type LspProofGraphDiagnostic = LspProofGraphDiagnostic(path: String, message: String)

type LspProofAnalysis =
  | ProofUnavailable(diagnostics: List<LspProofGraphDiagnostic>)
  | ProofChecked(report: ProofReport)

type LspProofSettings =
  | LspProofSettingsAbsent
  | LspProofSettingsInvalid(message: String)
  | LspProofSettingsConfigured(config: LspProofConfig)

/// One immutable LSP session owns the selected proof graph configuration,
/// open-document snapshot, and analysis computed for that exact snapshot.
export type LspSession =
  | LspProofDisabled(state: LspState)
  | LspProofConfigured(
      config: LspProofConfig,
      state: LspState,
      analysis: LspProofAnalysis,
    )

export type LspSessionStep = LspSessionStep(
  reply: String,
  done: Pred,
  session: LspSession,
)

export function lspSessionInitialState(seed: Int): LspSession {
  return LspProofDisabled(state: lspInitialState(seed: seed))
}

export function lspSessionStep(body: String, seed: Int, session: LspSession): LspSessionStep {
  let jsonText = if (util.startsWith(s: body, prefix: "Content-Length:") == Yes) {
    produce afterHeaders(s: body)
  } else {
    produce body
  }
  return match jsonWire.parse(source: jsonText) {
    Err(_) => lspSessionOrdinaryStep(body: body, seed: seed, session: session),
    Ok(root) => lspSessionDispatch(
      root: root,
      jsonText: jsonText,
      body: body,
      seed: seed,
      session: session,
    ),
  }
}

function lspSessionOrdinaryStep(body: String, seed: Int, session: LspSession): LspSessionStep {
  return match session {
    LspProofDisabled(state) => {
      let step = lspStateStep(body: body, seed: seed, state: state)
      produce LspSessionStep(
        reply: step.reply,
        done: step.done,
        session: LspProofDisabled(state: step.state),
      )
    },
    LspProofConfigured(config, state, analysis) => {
      let step = lspStateStep(body: body, seed: seed, state: state)
      produce LspSessionStep(
        reply: step.reply,
        done: step.done,
        session: LspProofConfigured(
          config: config,
          state: step.state,
          analysis: analysis,
        ),
      )
    },
  }
}

function lspSessionDispatch(
  root: Value,
  jsonText: String,
  body: String,
  seed: Int,
  session: LspSession,
): LspSessionStep {
  let method = jsonStringAt(root: root, path: ["method"])
  return if (method == "initialize") {
    produce lspSessionInitialize(root: root, body: body, seed: seed, session: session)
  } else {
    produce match session {
      LspProofDisabled(state) => {
        let step = lspStateStep(body: body, seed: seed, state: state)
        produce LspSessionStep(
          reply: step.reply,
          done: step.done,
          session: LspProofDisabled(state: step.state),
        )
      },
      LspProofConfigured(config, state, analysis) => if (method == "textDocument/didOpen"
        || method == "textDocument/didChange"
        || method == "textDocument/didClose") {
        produce lspSessionDocumentMutation(
          root: root,
          method: method,
          body: body,
          seed: seed,
          config: config,
          state: state,
        )
      } else if (method == "textDocument/hover") {
        let step = lspStateStep(body: body, seed: seed, state: state)
        produce LspSessionStep(
          reply: match lspProofGoalHover(
            json: jsonText,
            state: state,
            analysis: analysis,
          ) {
            None => step.reply,
            Some(reply) => reply,
          },
          done: step.done,
          session: LspProofConfigured(
            config: config,
            state: step.state,
            analysis: analysis,
          ),
        )
      } else {
        let step = lspStateStep(body: body, seed: seed, state: state)
        produce LspSessionStep(
          reply: step.reply,
          done: step.done,
          session: LspProofConfigured(
            config: config,
            state: step.state,
            analysis: analysis,
          ),
        )
      },
    }
  }
}

function lspSessionInitialize(
  root: Value,
  body: String,
  seed: Int,
  session: LspSession,
): LspSessionStep {
  return match lspProofSettings(root: root) {
    LspProofSettingsAbsent => {
      let step = lspStateStep(body: body, seed: seed, state: lspSessionDocuments(session: session))
      produce LspSessionStep(
        reply: step.reply,
        done: step.done,
        session: LspProofDisabled(state: step.state),
      )
    },
    LspProofSettingsInvalid(message) => LspSessionStep(
      reply: frame(body: lspInvalidParamsBody(id: jsonId(root: root), message: message)),
      done: No,
      session: LspProofDisabled(state: lspSessionDocuments(session: session)),
    ),
    LspProofSettingsConfigured(config) => {
      let step = lspStateStep(
        body: body,
        seed: seed,
        state: lspSessionDocuments(session: session),
      )
      let analysis = lspProofAnalysis(config: config, state: step.state)
      produce LspSessionStep(
        reply: step.reply,
        done: step.done,
        session: LspProofConfigured(
          config: config,
          state: step.state,
          analysis: analysis,
        ),
      )
    },
  }
}

function lspSessionDocuments(session: LspSession): LspState {
  return match session {
    LspProofDisabled(state) => state,
    LspProofConfigured(config: _, state: state, analysis: _) => state,
  }
}

function lspInvalidParamsBody(id: String, message: String): String {
  return "{\"jsonrpc\":\"2.0\",\"id\":" + id
    + ",\"error\":{\"code\":-32602,\"message\":"
    + jsonStringLiteral(s: message) + "}}"
}

function lspProofSettings(root: Value): LspProofSettings {
  return match jsonAt(root: root, path: ["params", "initializationOptions"]) {
    None => LspProofSettingsAbsent,
    Some(JsonNull) => LspProofSettingsAbsent,
    Some(JsonObject(options)) => match dict.get(dict: options, key: "unoProof") {
      None => LspProofSettingsAbsent,
      Some(JsonObject(_)) => match lspProofStringFields(root: root) {
        None => LspProofSettingsInvalid(
          message: "initializationOptions.unoProof requires non-empty string fields entry, target, laws, and proofs",
        ),
        Some(fields) => lspCanonicalProofConfig(
          entryPath: fields.entry,
          targetName: fields.target,
          lawPath: fields.laws,
          proofPath: fields.proofs,
        ),
      },
      Some(_) => LspProofSettingsInvalid(
        message: "initializationOptions.unoProof must be an object with entry, target, laws, and proofs",
      ),
    },
    Some(_) => LspProofSettingsInvalid(
      message: "initialize.params.initializationOptions must be an object",
    ),
  }
}

type LspProofStringFields = LspProofStringFields(
  entry: String,
  target: String,
  laws: String,
  proofs: String,
)

function lspProofStringFields(root: Value): Option<LspProofStringFields> {
  return match jsonAt(root: root, path: ["params", "initializationOptions", "unoProof", "entry"]) {
    Some(JsonString(entry)) => match jsonAt(root: root, path: ["params", "initializationOptions", "unoProof", "target"]) {
      Some(JsonString(target)) => match jsonAt(root: root, path: ["params", "initializationOptions", "unoProof", "laws"]) {
        Some(JsonString(laws)) => match jsonAt(root: root, path: ["params", "initializationOptions", "unoProof", "proofs"]) {
          Some(JsonString(proofs)) => if (entry != "" && target != "" && laws != "" && proofs != "") {
            produce Some(LspProofStringFields(entry: entry, target: target, laws: laws, proofs: proofs))
          } else {
            produce None
          },
          _ => None,
        },
        _ => None,
      },
      _ => None,
    },
    _ => None,
  }
}

function lspCanonicalProofConfig(
  entryPath: String,
  targetName: String,
  lawPath: String,
  proofPath: String,
): LspProofSettings {
  let target = match targetName {
    "posix" => Some(Posix),
    "web" => Some(Web),
    _ => None,
  }
  return match target {
    None => LspProofSettingsInvalid(message: "initializationOptions.unoProof.target must be `posix` or `web`"),
    Some(selectedTarget) => match modules.canonicalRootPath(path: entryPath) {
      Err(error) => LspProofSettingsInvalid(message: "invalid unoProof entry path: " + error.message),
      Ok(entryRoot) => match modules.canonicalRootPath(path: lawPath) {
        Err(error) => LspProofSettingsInvalid(message: "invalid unoProof law path: " + error.message),
        Ok(lawRoot) => match modules.canonicalRootPath(path: proofPath) {
          Err(error) => LspProofSettingsInvalid(message: "invalid unoProof proof path: " + error.message),
          Ok(proofRoot) => LspProofSettingsConfigured(config: LspProofConfig(
            entryRoot: entryRoot,
            target: selectedTarget,
            lawRoot: lawRoot,
            proofRoot: proofRoot,
          )),
        },
      },
    },
  }
}

function lspSessionDocumentMutation(
  root: Value,
  method: String,
  body: String,
  seed: Int,
  config: LspProofConfig,
  state: LspState,
): LspSessionStep {
  let step = lspStateStep(body: body, seed: seed, state: state)
  let analysis = lspProofAnalysis(config: config, state: step.state)
  let uri = jsonStringAt(root: root, path: ["params", "textDocument", "uri"])
  let reply = if (method == "textDocument/didClose") {
    produce frame(body: lspClearedDiagnostics(uri: uri))
      + lspPublishWorkspaceWithProof(
        state: step.state,
        workspace: step.state,
        skipUri: uri,
        config: config,
        analysis: analysis,
        acc: "",
      )
  } else {
    produce frame(body: lspPublishWithProof(
      uri: uri,
      state: step.state,
      config: config,
      analysis: analysis,
    ))
      + lspPublishWorkspaceWithProof(
        state: step.state,
        workspace: step.state,
        skipUri: uri,
        config: config,
        analysis: analysis,
        acc: "",
      )
  }
  return LspSessionStep(
    reply: reply,
    done: step.done,
    session: LspProofConfigured(config: config, state: step.state, analysis: analysis),
  )
}

function lspProofAnalysis(config: LspProofConfig, state: LspState): LspProofAnalysis {
  let overlays = lspSourceOverlays(state: state, acc: [])
  let entryGraph = match config.target {
    Posix => modules.loadGraphForPosixEmitCheckedWithOverlays(
      entryPath: config.entryRoot,
      overlays: overlays,
    ),
    Web => modules.loadGraphForEmitCheckedWithOverlays(
      entryPath: config.entryRoot,
      overlays: overlays,
    ),
  }
  return match entryGraph.diagnostics {
    [_, ..._] => ProofUnavailable(diagnostics: lspGraphFailure(
      path: config.entryRoot,
      label: "entry",
      diagnostics: entryGraph.diagnostics,
    )),
    [] => if (targetGraphHasForbiddenImport(mods: entryGraph.modules, target: config.target) == Yes) {
      produce ProofUnavailable(diagnostics: [LspProofGraphDiagnostic(
        path: config.entryRoot,
        message: match config.target {
          Posix => "error: posix target cannot import web: modules",
          Web => "error: web target cannot import posix: modules",
        },
      )])
    } else {
      produce lspProofLawGraph(
        config: config,
        overlays: overlays,
        entryModules: entryGraph.modules,
      )
    },
  }
}

function lspProofLawGraph(
  config: LspProofConfig,
  overlays: List<SourceOverlay>,
  entryModules: List<LoadedModule>,
): LspProofAnalysis {
  let lawGraph = modules.loadGraphWithOverlays(
    entryPath: config.lawRoot,
    overlays: overlays,
  )
  return match lawGraph.diagnostics {
    [_, ..._] => ProofUnavailable(diagnostics: lspGraphFailure(
      path: config.lawRoot,
      label: "law",
      diagnostics: lawGraph.diagnostics,
    )),
    [] => produce lspProofProofGraph(
      config: config,
      overlays: overlays,
      entryModules: entryModules,
      lawModules: lawGraph.modules,
    ),
  }
}

function lspProofProofGraph(
  config: LspProofConfig,
  overlays: List<SourceOverlay>,
  entryModules: List<LoadedModule>,
  lawModules: List<LoadedModule>,
): LspProofAnalysis {
  let proofGraph = modules.loadGraphWithOverlays(
    entryPath: config.proofRoot,
    overlays: overlays,
  )
  return match proofGraph.diagnostics {
    [_, ..._] => ProofUnavailable(diagnostics: lspGraphFailure(
      path: config.proofRoot,
      label: "proof",
      diagnostics: proofGraph.diagnostics,
    )),
    [] => ProofChecked(report: prove.prove(
      backend: match config.target {
        Posix => ProofPosix,
        Web => ProofWeb,
      },
      entryModules: entryModules,
      lawModules: lawModules,
      proofModules: proofGraph.modules,
      lawRoot: config.lawRoot,
      proofRoot: config.proofRoot,
      entryRoot: config.entryRoot,
    )),
  }
}

function lspSourceOverlays(state: LspState, acc: List<SourceOverlay>): List<SourceOverlay> {
  return match state {
    LspEmpty => acc,
    LspDocument(uri: uri, text: text, version: _, analysis: _, rest: rest) => {
      let path = uriToPath(uri: uri)
      produce lspSourceOverlays(
        state: rest,
        acc: if (path == "") {
          produce acc
        } else {
          produce list.prepend(item: SourceOverlay(path: path, source: text), onto: acc)
        },
      )
    },
  }
}

function lspGraphFailure(
  path: String,
  label: String,
  diagnostics: List<String>,
): List<LspProofGraphDiagnostic> {
  return [LspProofGraphDiagnostic(
    path: path,
    message: "uno prove: " + label + " graph could not be loaded/checked\n"
      + util.join(parts: diagnostics, sep: "\n"),
  )]
}

export function lspInitialState(seed: Int): LspState {
  if (seed < 0) { return LspEmpty } else { return LspEmpty }
}

export function lspHandleMessage(body: String, seed: Int): String {
  let step = lspStep(body: body, seed: seed)
  return step.reply
}

export function lspStep(body: String, seed: Int): LspStep {
  let step = lspStateStep(body: body, seed: seed, state: LspEmpty)
  return LspStep(reply: step.reply, done: step.done)
}

export function lspStateStep(body: String, seed: Int, state: LspState): LspStateStep {
  let jsonText = if (util.startsWith(s: body, prefix: "Content-Length:") == Yes) {
    produce afterHeaders(s: body)
  } else {
    produce body
  }
  return match jsonWire.parse(source: jsonText) {
    Err(e) => LspStateStep(
      reply: frame(body: "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":"
        + jsonStringLiteral(s: "parse error: " + e.message) + "}}"),
      done: No,
      state: state,
    ),
    Ok(root) => lspDispatchJson(
      root: root,
      jsonText: jsonText,
      seed: seed,
      state: state,
    ),
  }
}

function afterHeaders(s: String): String {
  // LSP headers end with CRLF CRLF. Retain LF LF support for direct callers
  // that pass legacy test frames; the POSIX stdio boundary is strict.
  return afterHeadersGo(s: s, i: 0)
}

function afterHeadersGo(s: String, i: Int): String {
  let n = string.length(of: s)
  if (!(i < n)) {
    return s
  } else {
    let ch = util.charAt(s: s, i: i)
    let i1 = match i + 1 {
      Ok(v) => v,
      Err(_) => i,
    }
    let i2 = match i + 2 {
      Ok(v) => v,
      Err(_) => i,
    }
    let i3 = match i + 3 {
      Ok(v) => v,
      Err(_) => i,
    }
    let i4 = match i + 4 {
      Ok(v) => v,
      Err(_) => i,
    }
    if (ch == "\u{D}" && util.charAt(s: s, i: i1) == "\n"
      && util.charAt(s: s, i: i2) == "\u{D}"
      && util.charAt(s: s, i: i3) == "\n") {
      return string.slice(of: s, from: i4, to: n)
    } else if (ch == "\n" && util.charAt(s: s, i: i1) == "\n") {
      return string.slice(of: s, from: i2, to: n)
    } else {
      return afterHeadersGo(s: s, i: i1)
    }
  }
}

function lspDispatchJson(
  root: Value,
  jsonText: String,
  seed: Int,
  state: LspState,
): LspStateStep {
  let method = jsonStringAt(root: root, path: ["method"])
  if (seed < 0) {
    return LspStateStep(reply: "", done: Yes, state: state)
  } else if (method == "initialize") {
    let id = jsonId(root: root)
    return LspStateStep(reply: frame(body: lspInitializeBody(id: id)), done: No, state: state)
  } else if (method == "initialized") {
    return LspStateStep(reply: "", done: No, state: state)
  } else if (method == "shutdown") {
    let id = jsonId(root: root)
    return LspStateStep(
      reply: frame(body: "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":null}"),
      done: No,
      state: state,
    )
  } else if (method == "exit") {
    return LspStateStep(reply: "", done: Yes, state: state)
  } else if (method == "textDocument/didOpen") {
    let uri = jsonStringAt(root: root, path: ["params", "textDocument", "uri"])
    let text = jsonStringAt(root: root, path: ["params", "textDocument", "text"])
    let next = lspStatePut(
      state: state,
      uri: uri,
      text: text,
      version: jsonIntAt(root: root, path: ["params", "textDocument", "version"]),
    )
    return LspStateStep(
      reply: frame(body: lspPublish(uri: uri, state: next))
        + lspPublishWorkspace(state: next, skipUri: uri, acc: ""),
      done: No,
      state: next,
    )
  } else if (method == "textDocument/didChange") {
    if (jsonLastChangeHasRange(root: root) == Yes) {
      return LspStateStep(
        reply: frame(body: lspLogMessage(
          severity: 2,
          message: "uno lsp uses full document sync; ignoring ranged didChange",
        )),
        done: No,
        state: state,
      )
    } else {
      let uri = jsonStringAt(root: root, path: ["params", "textDocument", "uri"])
      let next = lspStatePut(
        state: state,
        uri: uri,
        text: jsonLastChangeText(root: root),
        version: jsonIntAt(root: root, path: ["params", "textDocument", "version"]),
      )
      return LspStateStep(
        reply: frame(body: lspPublish(uri: uri, state: next))
          + lspPublishWorkspace(state: next, skipUri: uri, acc: ""),
        done: No,
        state: next,
      )
    }
  } else if (method == "textDocument/didClose") {
    let uri = jsonStringAt(root: root, path: ["params", "textDocument", "uri"])
    let removed = lspStateRemove(
      state: state,
      uri: uri,
    )
    let next = lspRefreshAnalyses(state: removed, workspace: removed)
    return LspStateStep(
      reply: frame(body: lspClearedDiagnostics(uri: uri))
        + lspPublishWorkspace(state: next, skipUri: uri, acc: ""),
      done: No,
      state: next,
    )
  } else if (method == "textDocument/didSave") {
    return LspStateStep(reply: "", done: No, state: state)
  } else if (method == "textDocument/formatting") {
    return LspStateStep(reply: frame(body: lspFormatReply(json: jsonText, state: state)), done: No, state: state)
  } else if (method == "textDocument/documentSymbol") {
    return LspStateStep(reply: frame(body: lspDocumentSymbolReply(json: jsonText, state: state)), done: No, state: state)
  } else if (method == "textDocument/hover") {
    return LspStateStep(reply: frame(body: lspHoverReply(json: jsonText, state: state)), done: No, state: state)
  } else if (method == "textDocument/definition") {
    return LspStateStep(reply: frame(body: lspDefinitionReply(json: jsonText, state: state)), done: No, state: state)
  } else if (method == "textDocument/documentHighlight") {
    return LspStateStep(reply: frame(body: lspDocumentHighlightReply(json: jsonText, state: state)), done: No, state: state)
  } else if (method == "textDocument/completion") {
    return LspStateStep(reply: frame(body: lspCompletionReply(json: jsonText, state: state)), done: No, state: state)
  } else if (method == "textDocument/signatureHelp") {
    return LspStateStep(reply: frame(body: lspSignatureHelpReply(json: jsonText, state: state)), done: No, state: state)
  } else if (method == "textDocument/references") {
    return LspStateStep(reply: frame(body: lspReferencesReply(json: jsonText, state: state)), done: No, state: state)
  } else if (method == "textDocument/prepareRename") {
    return LspStateStep(reply: frame(body: lspPrepareRenameReply(json: jsonText, state: state)), done: No, state: state)
  } else if (method == "textDocument/rename") {
    return LspStateStep(reply: frame(body: lspRenameReply(json: jsonText, state: state)), done: No, state: state)
  } else if (method == "textDocument/codeAction") {
    return LspStateStep(reply: frame(body: lspCodeActionReply(json: jsonText, state: state)), done: No, state: state)
  } else if (method == "textDocument/semanticTokens/full") {
    return LspStateStep(reply: frame(body: lspSemanticTokensReply(json: jsonText, state: state)), done: No, state: state)
  } else {
    let id = jsonId(root: root)
    return if (id == "") {
      produce LspStateStep(reply: "", done: No, state: state)
    } else {
      produce LspStateStep(
        reply: frame(body: "{\"jsonrpc\":\"2.0\",\"id\":" + id
          + ",\"error\":{\"code\":-32601,\"message\":"
          + jsonStringLiteral(s: "method not found: " + method) + "}}"),
        done: No,
        state: state,
      )
    }
  }
}

function lspStateRemove(state: LspState, uri: String): LspState {
  return match state {
    LspEmpty => LspEmpty,
    LspDocument(
      uri: current,
      text: text,
      version: version,
      analysis: analysis,
      rest: rest,
    ) => if (current == uri) {
      produce lspStateRemove(state: rest, uri: uri)
    } else {
      produce LspDocument(
        uri: current,
        text: text,
        version: version,
        analysis: analysis,
        rest: lspStateRemove(state: rest, uri: uri),
      )
    },
  }
}

function lspStatePut(
  state: LspState,
  uri: String,
  text: String,
  version: Int,
): LspState {
  let path = uriToPath(uri: uri)
  let without = lspStateRemove(state: state, uri: uri)
  let analysis = lspAnalyzeSource(
    path: if (path == "") { produce "buffer.uno" } else { produce path },
    source: text,
    workspace: without,
  )
  let inserted = LspDocument(
    uri: uri,
    text: text,
    version: version,
    analysis: analysis,
    rest: without,
  )
  return match without {
    LspEmpty => inserted,
    // The changed document was analyzed above. Refresh only the other open
    // documents against that new snapshot; re-running the head doubled edit
    // latency and briefly retained two complete AST/check reports per change.
    LspDocument(uri: _, text: _, version: _, analysis: _, rest: _) => LspDocument(
      uri: uri,
      text: text,
      version: version,
      analysis: analysis,
      rest: lspRefreshAnalyses(state: without, workspace: inserted),
    ),
  }
}

function lspRefreshAnalyses(state: LspState, workspace: LspState): LspState {
  return match state {
    LspEmpty => LspEmpty,
    LspDocument(
      uri: uri,
      text: text,
      version: version,
      analysis: _,
      rest: rest,
    ) => {
      let path = uriToPath(uri: uri)
      produce LspDocument(
        uri: uri,
        text: text,
        version: version,
        analysis: lspAnalyzeSource(
          path: if (path == "") { produce "buffer.uno" } else { produce path },
          source: text,
          workspace: workspace,
        ),
        rest: lspRefreshAnalyses(state: rest, workspace: workspace),
      )
    },
  }
}

function lspAnalyzeSource(
  path: String,
  source: String,
  workspace: LspState,
): CheckReport {
  let lexed = lexer.lex(source: source)
  let tokenCount = match list.length(of: lexed.tokens) { Ok(v) => v, Err(_) => 0 }
  return match lexed.diagnostics {
    [_, ..._] => CheckReport(
      report: diag.renderAll(path: path, source: source, diags: lexed.diagnostics),
      tokenCount: tokenCount,
      module: None,
      diagnostics: lexed.diagnostics,
    ),
    [] => {
      let parsed = parser.parse(tokens: lexed.tokens)
      produce match parsed.diagnostics {
        [_, ..._] => CheckReport(
          report: diag.renderAll(path: path, source: source, diags: parsed.diagnostics),
          tokenCount: tokenCount,
          module: Some(parsed.module),
          diagnostics: parsed.diagnostics,
        ),
        [] => {
          let lspLoaded = lspLoadedModules(state: workspace, skipPath: path, acc: [])
          let checked = check.checkModuleWithImports(
            module: parsed.module,
            functions: modules.importedFunctionsFor(
              imports: parsed.module.imports,
              fromPath: path,
              loaded: lspLoaded,
            ),
            linearTypeNames: modules.importedLinearNamesFor(
              imports: parsed.module.imports,
              fromPath: path,
              loaded: lspLoaded,
            ),
            subsets: modules.importedSubsetsFor(
              imports: parsed.module.imports,
              fromPath: path,
              loaded: lspLoaded,
            ),
            externTypes: modules.importedExternTypesFor(
              imports: parsed.module.imports,
              fromPath: path,
              loaded: lspLoaded,
            ),
          )
          let report = match checked.diagnostics {
            [] => "",
            _ => diag.renderAll(path: path, source: source, diags: checked.diagnostics),
          }
          produce CheckReport(
            report: report,
            tokenCount: tokenCount,
            module: Some(parsed.module),
            diagnostics: checked.diagnostics,
          )
        },
      }
    },
  }
}

function lspLoadedModules(
  state: LspState,
  skipPath: String,
  acc: List<LoadedModule>,
): List<LoadedModule> {
  return match state {
    LspEmpty => acc,
    LspDocument(
      uri: uri,
      text: source,
      version: _,
      analysis: analysis,
      rest: rest,
    ) => {
      let path = uriToPath(uri: uri)
      let next = if (path == skipPath) {
        produce acc
      } else {
        produce match analysis.module {
          None => acc,
          Some(module) => list.append(
            item: LoadedModule(path: path, source: source, module: module, emitSource: Yes),
            onto: acc,
          ),
        }
      }
      produce lspLoadedModules(
        state: rest,
        skipPath: skipPath,
        acc: next,
      )
    },
  }
}

function lspStateGet(state: LspState, uri: String): Option<String> {
  return match state {
    LspEmpty => None,
    LspDocument(
      uri: current,
      text: text,
      version: _,
      analysis: _,
      rest: rest,
    ) => if (current == uri) {
      produce Some(text)
    } else {
      produce lspStateGet(state: rest, uri: uri)
    },
  }
}

function lspStateAnalysis(state: LspState, uri: String): Option<CheckReport> {
  return match state {
    LspEmpty => None,
    LspDocument(
      uri: current,
      text: _,
      version: _,
      analysis: analysis,
      rest: rest,
    ) => if (current == uri) {
      produce Some(analysis)
    } else {
      produce lspStateAnalysis(state: rest, uri: uri)
    },
  }
}

function lspStateVersion(state: LspState, uri: String): Option<Int> {
  return match state {
    LspEmpty => None,
    LspDocument(
      uri: current,
      text: _,
      version: version,
      analysis: _,
      rest: rest,
    ) => if (current == uri) {
      produce Some(version)
    } else {
      produce lspStateVersion(state: rest, uri: uri)
    },
  }
}

function lspDocumentSymbolReply(json: String, state: LspState): String {
  let id = extractJsonId(json: json)
  let uri = extractJsonString(json: json, key: "uri")
  let source = lspSourceForJson(json: json, state: state)
  let symbols = match lspAnalysisFor(
    state: state,
    uri: uri,
    source: source,
  ) {
    None => "[]",
    Some(parsed) => match parsed.module {
      None => "[]",
      Some(module) => lspDeclSymbols(decls: module.decls, source: source, acc: ""),
    },
  }
  return "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":" + symbols + "}"
}

function lspDeclSymbols(decls: List<Decl>, source: String, acc: String): String {
  return match decls {
    [] => "[" + acc + "]",
    [decl, ...rest] => {
      let piece = match decl {
        DFunction(
          name: name,
          generics: _,
          params: _,
          ret: _,
          body: _,
          exported: _,
          isAsync: _,
          span: span,
        ) => lspSymbolJson(name: name, kind: 12, span: span, source: source),
        DLet(name: name, linear: _, ty: _, value: _, exported: _, span: span) =>
          lspSymbolJson(name: name, kind: 13, span: span, source: source),
        DTypeEquation(name: name, linear: _, generics: _, rhs: _, exported: _, span: span) =>
          lspSymbolJson(name: name, kind: 23, span: span, source: source),
        DTypeSubset(
          name: name,
      linear: false,
          generics: _,
          constructors: constructors,
          parent: _,
          exported: _,
          span: span,
        ) => lspSymbolWithChildrenJson(
          name: name,
          kind: 10,
          span: span,
          source: source,
          children: lspNamedChildSymbols(
            names: constructors,
            within: span,
            source: source,
            acc: "",
          ),
        ),
        DType(name: name, linear: _, generics: _, ctors: ctors, exported: _, span: span) =>
          lspSymbolWithChildrenJson(
            name: name,
            kind: 10,
            span: span,
            source: source,
            children: lspCtorChildSymbols(
              ctors: ctors,
              within: span,
              source: source,
              acc: "",
            ),
          ),
        DTest(name: name, body: _, span: span) =>
          lspSymbolJson(name: "test \"" + name + "\"", kind: 6, span: span, source: source),
        DLaw(name: name, params: _, claim: _, exported: _, span: span) =>
          lspSymbolJson(name: "law " + name, kind: 12, span: span, source: source),
        DProof(target: target, params: _, body: _, span: span) => lspSymbolJson(
          name: "proof " + match target.module {
            None => target.name,
            Some(module) => module + "." + target.name,
          },
          kind: 12,
          span: span,
          source: source,
        ),
        DExtern(path: _, fns: _, span: _) => "",
        DExternTarget(path: _, target: _, body: _, span: _) => "",
      }
      let next = if (piece == "") {
        produce acc
      } else if (acc == "") {
        produce piece
      } else {
        produce acc + "," + piece
      }
      produce lspDeclSymbols(decls: rest, source: source, acc: next)
    },
  }
}

function lspSymbolJson(name: String, kind: Int, span: Span, source: String): String {
  let range = lspRangeJson(source: source, start: span.start, end: span.end)
  let selection = lspNameSpan(source: source, name: name, within: span)
  return "{\"name\":" + jsonStringLiteral(s: name)
    + ",\"kind\":" + util.intToString(n: kind)
    + ",\"range\":" + range + ",\"selectionRange\":" + lspRangeJson(
      source: source,
      start: selection.start,
      end: selection.end,
    ) + "}"
}

function lspSymbolWithChildrenJson(
  name: String,
  kind: Int,
  span: Span,
  source: String,
  children: String,
): String {
  let range = lspRangeJson(source: source, start: span.start, end: span.end)
  let selection = lspNameSpan(source: source, name: name, within: span)
  return "{\"name\":" + jsonStringLiteral(s: name)
    + ",\"kind\":" + util.intToString(n: kind)
    + ",\"range\":" + range + ",\"selectionRange\":" + lspRangeJson(
      source: source,
      start: selection.start,
      end: selection.end,
    ) + ",\"children\":[" + children + "]}"
}

function lspCtorChildSymbols(
  ctors: List<Ctor>,
  within: Span,
  source: String,
  acc: String,
): String {
  return match ctors {
    [] => acc,
    [ctor, ...rest] => {
      let name = match ctor {
        CtorNullary(name: name) => name,
        CtorPayload(name: name, ty: _) => name,
        CtorShape(name: name, fields: _) => name,
      }
      let piece = lspSymbolJson(
        name: name,
        kind: 22,
        span: lspNameSpan(source: source, name: name, within: within),
        source: source,
      )
      produce lspCtorChildSymbols(
        ctors: rest,
        within: within,
        source: source,
        acc: if (acc == "") { produce piece } else { produce acc + "," + piece },
      )
    },
  }
}

function lspNamedChildSymbols(
  names: List<String>,
  within: Span,
  source: String,
  acc: String,
): String {
  return match names {
    [] => acc,
    [name, ...rest] => {
      let piece = lspSymbolJson(
        name: name,
        kind: 22,
        span: lspNameSpan(source: source, name: name, within: within),
        source: source,
      )
      produce lspNamedChildSymbols(
        names: rest,
        within: within,
        source: source,
        acc: if (acc == "") { produce piece } else { produce acc + "," + piece },
      )
    },
  }
}

function lspRangeJson(source: String, start: Int, end: Int): String {
  let a = diag.lineCol(source: source, offset: start)
  let b = diag.lineCol(source: source, offset: end)
  return "{\"start\":{\"line\":" + util.intToString(n: lspZeroBased(n: a.line))
    + ",\"character\":" + util.intToString(
      n: string.utf16ColumnAtCodePointOffset(text: source, codePointOffset: start),
    )
    + "},\"end\":{\"line\":" + util.intToString(n: lspZeroBased(n: b.line))
    + ",\"character\":" + util.intToString(
      n: string.utf16ColumnAtCodePointOffset(text: source, codePointOffset: end),
    ) + "}}"
}

type LspDecl = LspDecl(name: String, detail: String, span: Span)

type LspProofGoalDisplay = LspProofGoalDisplay(
  span: Span,
  lawLabel: String,
  hypotheses: List<ProofBindingFeedback>,
  expected: ProofEqualityFeedback,
)

function lspProofGoalHover(
  json: String,
  state: LspState,
  analysis: LspProofAnalysis,
): Option<String> {
  let uri = extractJsonString(json: json, key: "uri")
  let source = lspSourceForJson(json: json, state: state)
  let offset = lspSourceOffset(
    source: source,
    wantedLine: extractJsonInt(json: json, key: "line"),
    wantedCharacter: extractJsonInt(json: json, key: "character"),
  )
  return match lspCanonicalDocumentPath(uri: uri) {
    None => None,
    Some(path) => match analysis {
      ProofUnavailable(_) => None,
      ProofChecked(report) => match lspFindProofFeedbackAt(
        feedback: report.feedback,
        path: path,
        offset: offset,
        best: None,
      ) {
        None => None,
        Some(feedback) => match lspProofGoalDisplay(feedback: feedback) {
          None => None,
          Some(goal) => Some(frame(body: lspProofGoalHoverBody(
            id: extractJsonId(json: json),
            source: source,
            goal: goal,
          ))),
        },
      },
    },
  }
}

function lspFindProofFeedbackAt(
  feedback: List<ProofFeedback>,
  path: String,
  offset: Int,
  best: Option<ProofFeedback>,
): Option<ProofFeedback> {
  return match feedback {
    [] => best,
    [item, ...rest] => {
      let nextBest = match lspProofGoalDisplay(feedback: item) {
        None => best,
        Some(goal) => if (goal.span.start <= offset && offset <= goal.span.end
          && lspFeedbackPath(feedback: item) == path) {
          produce match best {
            None => Some(item),
            Some(previous) => if (lspSpanSize(span: goal.span)
              < lspSpanSize(span: lspFeedbackSpan(feedback: previous))) {
              produce Some(item)
            } else {
              produce best
            },
          }
        } else {
          produce best
        },
      }
      produce lspFindProofFeedbackAt(
        feedback: rest,
        path: path,
        offset: offset,
        best: nextBest,
      )
    },
  }
}

function lspProofGoalDisplay(feedback: ProofFeedback): Option<LspProofGoalDisplay> {
  return match feedback {
    ProofGoal(
      sourcePath: _,
      span: span,
      lawPath: lawPath,
      lawName: lawName,
      hypotheses: hypotheses,
      expected: expected,
    ) => Some(LspProofGoalDisplay(
      span: span,
      lawLabel: lawPath + "#" + lawName,
      hypotheses: hypotheses,
      expected: expected,
    )),
    ProofFailure(
      sourcePath: _,
      span: span,
      lawPath: lawPath,
      lawName: lawName,
      hypotheses: hypotheses,
      diagnostic: _,
      expected: expected,
      established: _,
    ) => match expected {
      None => None,
      Some(equality) => Some(LspProofGoalDisplay(
        span: span,
        lawLabel: if (lawName == "") { produce lawPath } else { produce lawPath + "#" + lawName },
        hypotheses: hypotheses,
        expected: equality,
      )),
    },
  }
}

function lspFeedbackPath(feedback: ProofFeedback): String {
  return match feedback {
    ProofGoal(sourcePath: path, span: _, lawPath: _, lawName: _, hypotheses: _, expected: _) => path,
    ProofFailure(sourcePath: path, span: _, lawPath: _, lawName: _, hypotheses: _, diagnostic: _, expected: _, established: _) => path,
  }
}

function lspFeedbackSpan(feedback: ProofFeedback): Span {
  return match feedback {
    ProofGoal(sourcePath: _, span: span, lawPath: _, lawName: _, hypotheses: _, expected: _) => span,
    ProofFailure(sourcePath: _, span: span, lawPath: _, lawName: _, hypotheses: _, diagnostic: _, expected: _, established: _) => span,
  }
}

function lspSpanSize(span: Span): Int {
  return match span.end - span.start {
    Ok(size) => size,
    Err(_) => 2147483647,
  }
}

function lspProofGoalHoverBody(id: String, source: String, goal: LspProofGoalDisplay): String {
  let hypotheses = lspProofHypothesesText(hypotheses: goal.hypotheses, acc: "")
  let hypothesesMarkdown = if (hypotheses == "") {
    produce "**Hypotheses:** none"
  } else {
    produce "**Hypotheses:**\n\n" + hypotheses
  }
  return "{\"jsonrpc\":\"2.0\",\"id\":" + id
    + ",\"result\":{\"contents\":{\"kind\":\"markdown\",\"value\":"
    + jsonStringLiteral(s: "**Law:** `" + goal.lawLabel + "`\n\n"
      + hypothesesMarkdown + "\n\n**Expected goal:**\n\n"
      + goal.expected.left + " == " + goal.expected.right)
    + "},\"range\":" + lspRangeJson(
      source: source,
      start: goal.span.start,
      end: goal.span.end,
    ) + "}}"
}

function lspHoverReply(json: String, state: LspState): String {
  let id = extractJsonId(json: json)
  return match lspDefinitionTarget(json: json, state: state) {
    None => match lspSemanticBindingHover(json: json, state: state) {
      Some(markdown) => "{\"jsonrpc\":\"2.0\",\"id\":" + id
        + ",\"result\":{\"contents\":{\"kind\":\"markdown\",\"value\":"
        + jsonStringLiteral(s: markdown) + "}" + lspHoverRangeJson(
          json: json,
          state: state,
        ) + "}}",
      None => match lspHoverFallback(json: json, state: state) {
      None => "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":null}",
      Some(markdown) => "{\"jsonrpc\":\"2.0\",\"id\":" + id
        + ",\"result\":{\"contents\":{\"kind\":\"markdown\",\"value\":"
        + jsonStringLiteral(s: markdown) + "}" + lspHoverRangeJson(
          json: json,
          state: state,
        ) + "}}",
      },
    },
    Some(target) => "{\"jsonrpc\":\"2.0\",\"id\":" + id
      + ",\"result\":{\"contents\":{\"kind\":\"markdown\",\"value\":"
      + jsonStringLiteral(s: lspHoverMarkdown(
        source: target.source,
        info: target.info,
      )) + "}" + lspHoverRangeJson(json: json, state: state) + "}}",
  }
}

function lspSemanticBindingHover(json: String, state: LspState): Option<String> {
  return match lspWordForRequest(json: json, state: state) {
    None => None,
    Some(word) => {
      let uri = extractJsonString(json: json, key: "uri")
      let source = lspSourceForJson(json: json, state: state)
      let offset = lspSourceOffset(
        source: source,
        wantedLine: extractJsonInt(json: json, key: "line"),
        wantedCharacter: extractJsonInt(json: json, key: "character"),
      )
      if (lspPreviousNonspace(source: source, i: word.start) == ".") {
        produce None
      } else {
        produce match lspAnalysisFor(state: state, uri: uri, source: source) {
          None => None,
          Some(analysis) => match analysis.module {
            None => None,
            Some(module) => {
              let path = uriToPath(uri: uri)
              produce match check.inferredBindingTypeAt(
                module: module,
                functions: modules.importedFunctionsFor(
                  imports: module.imports,
                  fromPath: path,
                  loaded: lspLoadedModules(
                    state: state,
                    skipPath: path,
                    acc: [],
                  ),
                ),
                functionName: lspFunctionNameAt(source: source, offset: offset),
                bindingName: word.text,
                offset: offset,
              ) {
                Some(ty) => Some("```uno\n" + word.text + ": " + ty + "\n```"),
                None => None,
              }
            },
          },
        }
      }
    },
  }
}

function lspHoverMarkdown(source: String, info: LspDecl): String {
  let doc = lspLeadingDoc(source: source, offset: info.span.start)
  let signature = "```uno\n" + info.detail + "\n```"
  return if (doc == "") { produce signature } else { produce signature + "\n\n" + doc }
}

function lspHoverRangeJson(json: String, state: LspState): String {
  let source = lspSourceForJson(json: json, state: state)
  return match lspWordForRequest(json: json, state: state) {
    None => "",
    Some(word) => ",\"range\":" + lspRangeJson(
      source: source,
      start: word.start,
      end: word.end,
    ),
  }
}

function lspLeadingDoc(source: String, offset: Int): String {
  return lspLeadingDocGo(
    source: source,
    lineStart: lspLineStart(source: source, i: offset),
    acc: "",
  )
}

function lspLeadingDocGo(source: String, lineStart: Int, acc: String): String {
  if (lineStart <= 0) {
    return acc
  } else {
    let previousEnd = match lineStart - 1 { Ok(v) => v, Err(_) => 0 }
    let previousStart = lspLineStart(source: source, i: previousEnd)
    let line = string.slice(of: source, from: previousStart, to: previousEnd)
    if (util.startsWith(s: line, prefix: "///") == No) {
      return acc
    } else {
      let raw = string.slice(of: line, from: 3, to: string.length(of: line))
      let text = if (util.startsWith(s: raw, prefix: " ") == Yes) {
        produce string.slice(of: raw, from: 1, to: string.length(of: raw))
      } else {
        produce raw
      }
      return lspLeadingDocGo(
        source: source,
        lineStart: previousStart,
        acc: if (acc == "") { produce text } else { produce text + "\n" + acc },
      )
    }
  }
}

function lspLineStart(source: String, i: Int): Int {
  if (i <= 0) {
    return 0
  } else {
    let previous = match i - 1 { Ok(v) => v, Err(_) => 0 }
    return if (util.charAt(s: source, i: previous) == "\n") {
      produce i
    } else {
      produce lspLineStart(source: source, i: previous)
    }
  }
}

function lspHoverFallback(json: String, state: LspState): Option<String> {
  return match lspWordForRequest(json: json, state: state) {
    None => None,
    Some(word) => match lspKeywordDoc(name: word.text) {
      Some(doc) => Some("**" + word.text + "** — " + doc),
      None => {
        let uri = extractJsonString(json: json, key: "uri")
        let source = lspSourceForJson(json: json, state: state)
        produce match lspAnalysisFor(state: state, uri: uri, source: source) {
          Some(analysis) => match analysis.module {
            Some(module) => match lspImportedModulePath(
              base: word.text,
              imports: module.imports,
            ) {
              Some(path) => Some("```uno\nimport \"" + path + "\"\n```\n\nmodule `"
                + word.text + "`"),
              None => Some("`" + word.text + "`"),
            },
            None => Some("`" + word.text + "`"),
          },
          None => Some("`" + word.text + "`"),
        }
      },
    },
  }
}

function lspKeywordDoc(name: String): Option<String> {
  if (name == "let") { return Some("binds an immutable value in the current scope")
  } else if (name == "function") { return Some("declares a named function")
  } else if (name == "type") { return Some("declares an algebraic data type")
  } else if (name == "match") { return Some("exhaustively selects a branch by pattern")
  } else if (name == "produce") { return Some("yields the value of a block or branch")
  } else if (name == "return") { return Some("returns from the enclosing function")
  } else if (name == "import") { return Some("loads a module through an explicit scheme")
  } else if (name == "export") { return Some("makes a declaration part of the module API")
  } else if (name == "async") { return Some("declares asynchronous computation")
  } else if (name == "await") { return Some("waits for an asynchronous result")
  } else if (name == "try") { return Some("propagates an error result")
  } else if (name == "void") { return Some("the unit type and its sole value")
  } else { return None }
}

function lspDefinitionReply(json: String, state: LspState): String {
  let id = extractJsonId(json: json)
  let target = match lspDefinitionTarget(json: json, state: state) {
    Some(found) => Some(found),
    None => lspDefinitionOfModuleBinder(json: json, state: state),
  }
  return match target {
    None => "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":null}",
    Some(target) => "{\"jsonrpc\":\"2.0\",\"id\":" + id
      + ",\"result\":{\"uri\":" + jsonStringLiteral(s: target.uri)
      + ",\"range\":" + lspRangeJson(
        source: target.source,
        start: target.info.span.start,
        end: target.info.span.end,
      ) + "}}",
  }
}

function lspDefinitionOfModuleBinder(
  json: String,
  state: LspState,
): Option<LspDefinitionTarget> {
  let uri = extractJsonString(json: json, key: "uri")
  let source = lspSourceForJson(json: json, state: state)
  return match lspWordForRequest(json: json, state: state) {
    None => None,
    Some(word) => match lspAnalysisFor(state: state, uri: uri, source: source) {
      None => None,
      Some(analysis) => match analysis.module {
        None => None,
        Some(module) => match lspImportedModulePath(
          base: word.text,
          imports: module.imports,
        ) {
          None => None,
          Some(importPath) => lspModuleFileTarget(
            state: state,
            path: lspImportSourcePath(
              fromPath: uriToPath(uri: uri),
              importPath: importPath,
            ),
            binder: word.text,
          ),
        },
      },
    },
  }
}

function lspModuleFileTarget(
  state: LspState,
  path: String,
  binder: String,
): Option<LspDefinitionTarget> {
  if (path == "") {
    return None
  } else {
    return match lspModuleFileTargetOpen(state: state, path: path, binder: binder) {
      Some(target) => Some(target),
      None => match hostFs.readText(file: path, maximumBytes: 16777216) {
        Err(error) => {
          io.eprint(message: "error: LSP cannot read " + path + ": " + error.message)
          produce None
        },
        Ok(source) => Some(LspDefinitionTarget(
          uri: "file://" + path,
          source: source,
          info: LspDecl(
            name: binder,
            detail: "module " + binder,
            span: diag.span(start: 0, end: 0),
          ),
        )),
      },
    }
  }
}

function lspModuleFileTargetOpen(
  state: LspState,
  path: String,
  binder: String,
): Option<LspDefinitionTarget> {
  return match state {
    LspEmpty => None,
    LspDocument(
      uri: uri,
      text: source,
      version: _,
      analysis: _,
      rest: rest,
    ) => if (uriToPath(uri: uri) == path) {
      produce Some(LspDefinitionTarget(
        uri: uri,
        source: source,
        info: LspDecl(
          name: binder,
          detail: "module " + binder,
          span: diag.span(start: 0, end: 0),
        ),
      ))
    } else {
      produce lspModuleFileTargetOpen(state: rest, path: path, binder: binder)
    },
  }
}

type LspDefinitionTarget = LspDefinitionTarget(
  uri: String,
  source: String,
  info: LspDecl,
)

function lspDefinitionTarget(json: String, state: LspState): Option<LspDefinitionTarget> {
  let uri = extractJsonString(json: json, key: "uri")
  let source = lspSourceForJson(json: json, state: state)
  return match lspDeclAtRequest(json: json, state: state) {
    Some(info) => Some(LspDefinitionTarget(uri: uri, source: source, info: info)),
    None => match lspWordForRequest(json: json, state: state) {
      None => None,
      Some(word) => {
        let base = lspMemberBaseForWord(source: source, start: word.start)
        let field = lspDefinitionOfShapeField(
          state: state,
          uri: uri,
          source: source,
          word: word,
        )
        let imported = match field {
          Some(target) => Some(target),
          None => lspDefinitionOfImportedMember(
          state: state,
          uri: uri,
          source: source,
          base: base,
          name: word.text,
          ),
        }
        produce match imported {
          Some(target) => Some(target),
          // A qualified expression has already selected its namespace or
          // value. Failure to find that member is terminal: treating it as a
          // bare name can jump to an unrelated export in another open file.
          None => if (base != "") {
            produce None
          } else {
            produce match lspDefinitionOfNamedImport(
              state: state,
              uri: uri,
              source: source,
              name: word.text,
            ) {
              Some(target) => Some(target),
              None => lspDefinitionOtherOpen(
                state: state,
                name: word.text,
                skipUri: uri,
              ),
            }
          },
        }
      },
    },
  }
}

function lspDefinitionOfShapeField(
  state: LspState,
  uri: String,
  source: String,
  word: LspWordInfo,
): Option<LspDefinitionTarget> {
  let base = lspMemberBaseForWord(source: source, start: word.start)
  if (base == "") {
    return None
  } else {
    let offset = word.start
    return match lspAnalysisFor(state: state, uri: uri, source: source) {
      None => None,
      Some(analysis) => match analysis.module {
        None => None,
        Some(module) => match lspBindingTypeName(
          name: base,
          decls: module.decls,
          source: source,
          offset: offset,
        ) {
          None => None,
          Some(typeName) => match lspFindShapeFieldDecl(
            typeName: typeName,
            fieldName: word.text,
            decls: module.decls,
            source: source,
          ) {
            None => None,
            Some(info) => Some(LspDefinitionTarget(
              uri: uri,
              source: source,
              info: info,
            )),
          },
        },
      },
    }
  }
}

function lspFindShapeFieldDecl(
  typeName: String,
  fieldName: String,
  decls: List<Decl>,
  source: String,
): Option<LspDecl> {
  return match decls {
    [] => None,
    [decl, ...rest] => match decl {
      DType(name: name, linear: _, generics: _, ctors: ctors, exported: _, span: span) =>
        if (name == typeName) {
          produce match lspFindCtorFieldType(fieldName: fieldName, ctors: ctors) {
            None => None,
            Some(ty) => Some(LspDecl(
              name: fieldName,
              detail: fieldName + ": " + fmt.formatType(ty: ty),
              span: lspNameSpan(source: source, name: fieldName, within: span),
            )),
          }
        } else {
          produce lspFindShapeFieldDecl(
            typeName: typeName,
            fieldName: fieldName,
            decls: rest,
            source: source,
          )
        },
      _ => lspFindShapeFieldDecl(
        typeName: typeName,
        fieldName: fieldName,
        decls: rest,
        source: source,
      ),
    },
  }
}

function lspFindCtorFieldType(
  fieldName: String,
  ctors: List<Ctor>,
): Option<TypeExpr> {
  return match ctors {
    [] => None,
    [ctor, ...rest] => match ctor {
      CtorShape(name: _, fields: fields) => match lspFindFieldType(
        fieldName: fieldName,
        fields: fields,
      ) {
        Some(ty) => Some(ty),
        None => lspFindCtorFieldType(fieldName: fieldName, ctors: rest),
      },
      _ => lspFindCtorFieldType(fieldName: fieldName, ctors: rest),
    },
  }
}

function lspFindFieldType(
  fieldName: String,
  fields: List<CtorField>,
): Option<TypeExpr> {
  return match fields {
    [] => None,
    [field, ...rest] => if (field.name == fieldName) {
      produce Some(field.ty)
    } else {
      produce lspFindFieldType(fieldName: fieldName, fields: rest)
    },
  }
}

function lspDefinitionOfNamedImport(
  state: LspState,
  uri: String,
  source: String,
  name: String,
): Option<LspDefinitionTarget> {
  return match lspAnalysisFor(state: state, uri: uri, source: source) {
    None => None,
    Some(analysis) => match analysis.module {
      None => None,
      Some(module) => match lspNamedImportPath(name: name, imports: module.imports) {
        None => None,
        Some(importPath) => lspDefinitionInModulePath(
          state: state,
          fromPath: uriToPath(uri: uri),
          importPath: importPath,
          name: name,
        ),
      },
    },
  }
}

function lspNamedImportPath(name: String, imports: List<Import>): Option<String> {
  return match imports {
    [] => None,
    [imp, ...rest] => match imp {
      ImpNamed(path: path, items: items, span: _) => if (lspImportItemNamed(
        name: name,
        items: items,
      ) == Yes) {
        produce Some(path)
      } else {
        produce lspNamedImportPath(name: name, imports: rest)
      },
      _ => lspNamedImportPath(name: name, imports: rest),
    },
  }
}

function lspImportItemNamed(name: String, items: List<ImportItem>): Pred {
  return match items {
    [] => No,
    [item, ...rest] => if (item.name == name) {
      produce Yes
    } else {
      produce lspImportItemNamed(name: name, items: rest)
    },
  }
}

function lspMemberBaseForWord(source: String, start: Int): String {
  let beforeDot = lspSkipSpaceBack(source: source, i: start)
  if (beforeDot <= 0) {
    return ""
  } else {
    let dot = match beforeDot - 1 { Ok(v) => v, Err(_) => 0 }
    if (util.charAt(s: source, i: dot) != ".") {
      return ""
    } else {
      let beforeOptional = lspSkipSpaceBack(source: source, i: dot)
      let beforeBase = if (beforeOptional > 0 && util.charAt(
        s: source,
        i: match beforeOptional - 1 { Ok(v) => v, Err(_) => 0 },
      ) == "?") {
        produce lspSkipSpaceBack(
          source: source,
          i: match beforeOptional - 1 { Ok(v) => v, Err(_) => 0 },
        )
      } else {
        produce beforeOptional
      }
      return if (beforeBase <= 0) {
        produce ""
      } else {
        let anchor = match beforeBase - 1 { Ok(v) => v, Err(_) => 0 }
        produce match lspWordInfoAt(source: source, offset: anchor) {
          None => "",
          Some(word) => word.text,
        }
      }
    }
  }
}

function lspDefinitionOfImportedMember(
  state: LspState,
  uri: String,
  source: String,
  base: String,
  name: String,
): Option<LspDefinitionTarget> {
  if (base == "") {
    return None
  } else {
    return match lspAnalysisFor(state: state, uri: uri, source: source) {
      None => None,
      Some(analysis) => match analysis.module {
        None => None,
        Some(module) => match lspImportedModulePath(base: base, imports: module.imports) {
          None => None,
          Some(importPath) => lspDefinitionInModulePath(
            state: state,
            fromPath: uriToPath(uri: uri),
            importPath: importPath,
            name: name,
          ),
        },
      },
    }
  }
}

function lspDefinitionInModulePath(
  state: LspState,
  fromPath: String,
  importPath: String,
  name: String,
): Option<LspDefinitionTarget> {
  let path = lspImportSourcePath(fromPath: fromPath, importPath: importPath)
  if (path == "") {
    return None
  } else {
    return match lspDefinitionOpenPath(state: state, path: path, name: name) {
      Some(target) => Some(target),
      None => match hostFs.readText(file: path, maximumBytes: 16777216) {
        Err(error) => {
          io.eprint(message: "error: LSP cannot read " + path + ": " + error.message)
          produce None
        },
        Ok(source) => {
          let analysis = checkSource(path: path, source: source)
          produce match analysis.module {
            None => None,
            Some(module) => match lspFindExportDecl(
              name: name,
              decls: module.decls,
              source: source,
            ) {
              None => None,
              Some(info) => Some(LspDefinitionTarget(
                uri: "file://" + path,
                source: source,
                info: info,
              )),
            },
          }
        },
      },
    }
  }
}

function lspImportSourcePath(fromPath: String, importPath: String): String {
  if (util.startsWith(s: importPath, prefix: "uno:") == Yes) {
    return modules.libraryPath(relative: "std/uno/"
      + string.slice(of: importPath, from: 4, to: string.length(of: importPath)) + ".uno")
  } else if (util.startsWith(s: importPath, prefix: "web:") == Yes) {
    return modules.libraryPath(relative: "std/web/"
      + string.slice(of: importPath, from: 4, to: string.length(of: importPath)) + ".uno")
  } else if (util.startsWith(s: importPath, prefix: "posix:") == Yes) {
    return modules.libraryPath(relative: "std/posix/"
      + string.slice(of: importPath, from: 6, to: string.length(of: importPath)) + ".uno")
  } else if (util.startsWith(s: importPath, prefix: "file:") == Yes) {
    return modules.resolveFileImport(fromPath: fromPath, importPath: importPath)
  } else {
    return ""
  }
}

function lspDefinitionOtherOpen(
  state: LspState,
  name: String,
  skipUri: String,
): Option<LspDefinitionTarget> {
  return match state {
    LspEmpty => None,
    LspDocument(
      uri: uri,
      text: source,
      version: _,
      analysis: analysis,
      rest: rest,
    ) => if (uri == skipUri) {
      produce lspDefinitionOtherOpen(state: rest, name: name, skipUri: skipUri)
    } else {
      produce match analysis.module {
        None => lspDefinitionOtherOpen(state: rest, name: name, skipUri: skipUri),
        Some(module) => match lspFindExportDecl(
          name: name,
          decls: module.decls,
          source: source,
        ) {
          None => lspDefinitionOtherOpen(state: rest, name: name, skipUri: skipUri),
          Some(info) => Some(LspDefinitionTarget(uri: uri, source: source, info: info)),
        },
      }
    },
  }
}

function lspDefinitionOpenPath(
  state: LspState,
  path: String,
  name: String,
): Option<LspDefinitionTarget> {
  return match state {
    LspEmpty => None,
    LspDocument(
      uri: uri,
      text: source,
      version: _,
      analysis: analysis,
      rest: rest,
    ) => if (uriToPath(uri: uri) == path) {
      produce match analysis.module {
        None => None,
        Some(module) => match lspFindExportDecl(
          name: name,
          decls: module.decls,
          source: source,
        ) {
          None => None,
          Some(info) => Some(LspDefinitionTarget(uri: uri, source: source, info: info)),
        },
      }
    } else {
      produce lspDefinitionOpenPath(state: rest, path: path, name: name)
    },
  }
}

type LspWordInfo = LspWordInfo(text: String, start: Int, end: Int)

function lspWordInfoAt(source: String, offset: Int): Option<LspWordInfo> {
  let n = string.length(of: source)
  let anchor = if (offset < n
    && util.isIdentContinue(ch: util.charAt(s: source, i: offset)) == Yes) {
    produce offset
  } else if (offset > 0) {
    let previous = match offset - 1 { Ok(v) => v, Err(_) => 0 }
    produce if (util.isIdentContinue(ch: util.charAt(s: source, i: previous)) == Yes) {
      produce previous
    } else {
      produce offset
    }
  } else {
    produce offset
  }
  if (!(anchor < n)
    || util.isIdentContinue(ch: util.charAt(s: source, i: anchor)) == No) {
    return None
  } else {
    let start = lspWordStart(source: source, i: anchor)
    let end = lspWordEnd(source: source, i: anchor)
    return Some(LspWordInfo(
      text: string.slice(of: source, from: start, to: end),
      start: start,
      end: end,
    ))
  }
}

function lspWordForRequest(json: String, state: LspState): Option<LspWordInfo> {
  let source = lspSourceForJson(json: json, state: state)
  let offset = lspSourceOffset(
    source: source,
    wantedLine: extractJsonInt(json: json, key: "line"),
    wantedCharacter: extractJsonInt(json: json, key: "character"),
  )
  return lspWordInfoAt(source: source, offset: offset)
}

function collectWordSpans(
  source: String,
  name: String,
  i: Int,
  acc: List<Span>,
): List<Span> {
  let n = string.length(of: source)
  if (!(i < n)) {
    return acc
  } else {
    let ch = util.charAt(s: source, i: i)
    let next = match i + 1 { Ok(v) => v, Err(_) => n }
    if (ch == "/" && next < n && util.charAt(s: source, i: next) == "/") {
      return collectWordSpans(
        source: source,
        name: name,
        i: lspSemanticLineEnd(source: source, i: next),
        acc: acc,
      )
    } else if (ch == "\"") {
      return collectWordSpans(
        source: source,
        name: name,
        i: lspSemanticQuotedEnd(source: source, i: next, quote: "\""),
        acc: acc,
      )
    } else if (ch == "`") {
      return collectWordSpans(
        source: source,
        name: name,
        i: lspSemanticQuotedEnd(source: source, i: next, quote: "`"),
        acc: acc,
      )
    } else if (util.isIdentContinue(ch: ch) == Yes
    && (i == 0 || util.isIdentContinue(
      ch: util.charAt(s: source, i: match i - 1 { Ok(v) => v, Err(_) => 0 }),
    ) == No)) {
      let end = lspWordEnd(source: source, i: i)
      let found = string.slice(of: source, from: i, to: end)
      return collectWordSpans(
        source: source,
        name: name,
        i: end,
        acc: if (found == name) {
          produce list.append(item: diag.span(start: i, end: end), onto: acc)
        } else {
          produce acc
        },
      )
    } else {
      return collectWordSpans(
        source: source,
        name: name,
        i: next,
        acc: acc,
      )
    }
  }
}

type LspBounds = LspBounds(start: Int, end: Int)
type LspMatchScope = LspMatchScope(keyword: Span, start: Int, end: Int, isBar: Pred)
type LspIfChain = LspIfChain(spans: List<Span>, end: Int)

function lspNextIndex(i: Int, limit: Int): Int {
  return match i + 1 { Ok(v) => if (v > i) { produce v } else { produce limit }, Err(_) => limit }
}

function lspDepth(depth: Int, delta: Int): Int {
  return if (delta > 0) {
    produce match depth + 1 { Ok(v) => v, Err(_) => depth }
  } else {
    produce match depth - 1 { Ok(v) => v, Err(_) => depth }
  }
}

/// Advance one syntax unit, treating comments and quoted text as opaque. This
/// keeps structural highlighting independent of braces or arrows in trivia.
function lspSyntaxStep(source: String, i: Int, end: Int): Int {
  let next = lspNextIndex(i: i, limit: end)
  let ch = util.charAt(s: source, i: i)
  if (ch == "/" && next < end && util.charAt(s: source, i: next) == "/") {
    return lspSemanticLineEnd(source: source, i: next)
  } else if (ch == "\"") {
    return lspSemanticQuotedEnd(source: source, i: next, quote: "\"")
  } else if (ch == "`") {
    return lspSemanticQuotedEnd(source: source, i: next, quote: "`")
  } else {
    return next
  }
}

function lspFindSyntaxChar(source: String, i: Int, end: Int, wanted: String): Int {
  if (!(i < end)) {
    return -1
  } else if (util.charAt(s: source, i: i) == wanted) {
    return i
  } else {
    return lspFindSyntaxChar(
      source: source,
      i: lspSyntaxStep(source: source, i: i, end: end),
      end: end,
      wanted: wanted,
    )
  }
}

function lspBraceClose(source: String, i: Int, end: Int, depth: Int): Int {
  if (!(i < end)) {
    return -1
  } else {
    let ch = util.charAt(s: source, i: i)
    let next = lspSyntaxStep(source: source, i: i, end: end)
    if (next != lspNextIndex(i: i, limit: end)) {
      return lspBraceClose(source: source, i: next, end: end, depth: depth)
    } else if (ch == "{") {
      return lspBraceClose(
        source: source,
        i: next,
        end: end,
        depth: lspDepth(depth: depth, delta: 1),
      )
    } else if (ch == "}" && depth == 1) {
      return i
    } else if (ch == "}") {
      return lspBraceClose(
        source: source,
        i: next,
        end: end,
        depth: lspDepth(depth: depth, delta: -1),
      )
    } else {
      return lspBraceClose(source: source, i: next, end: end, depth: depth)
    }
  }
}

function lspSpansWithin(
  spans: List<Span>,
  start: Int,
  end: Int,
  acc: List<Span>,
): List<Span> {
  return match spans {
    [] => acc,
    [span, ...rest] => lspSpansWithin(
      spans: rest,
      start: start,
      end: end,
      acc: if (span.start >= start && span.end <= end) {
        produce list.append(item: span, onto: acc)
      } else {
        produce acc
      },
    ),
  }
}

function lspFunctionScope(
  source: String,
  offset: Int,
  functions: List<Span>,
  best: Option<LspBounds>,
): Option<LspBounds> {
  return match functions {
    [] => best,
    [keyword, ...rest] => {
      let open = lspFindSyntaxChar(
        source: source,
        i: keyword.end,
        end: string.length(of: source),
        wanted: "{",
      )
      let close = if (open < 0) {
        produce -1
      } else {
        produce lspBraceClose(
          source: source,
          i: open,
          end: string.length(of: source),
          depth: 0,
        )
      }
      let candidate = if (open >= 0 && keyword.start <= offset && offset <= close) {
        produce Some(LspBounds(start: open, end: lspNextIndex(i: close, limit: string.length(of: source))))
      } else {
        produce None
      }
      let nextBest = match candidate {
        None => best,
        Some(now) => match best {
          None => candidate,
          Some(old) => if (now.start >= old.start && now.end <= old.end) {
            produce candidate
          } else {
            produce best
          },
        },
      }
      produce lspFunctionScope(source: source, offset: offset, functions: rest, best: nextBest)
    },
  }
}

function lspMatchDelimiter(source: String, i: Int, end: Int, parens: Int): Int {
  if (!(i < end)) {
    return -1
  } else {
    let ch = util.charAt(s: source, i: i)
    let next = lspSyntaxStep(source: source, i: i, end: end)
    if (next != lspNextIndex(i: i, limit: end)) {
      return lspMatchDelimiter(source: source, i: next, end: end, parens: parens)
    } else if (ch == "(") {
      return lspMatchDelimiter(source: source, i: next, end: end, parens: lspDepth(depth: parens, delta: 1))
    } else if (ch == ")") {
      return lspMatchDelimiter(source: source, i: next, end: end, parens: lspDepth(depth: parens, delta: -1))
    } else if (parens == 0 && (ch == "{" || ch == "|")) {
      return i
    } else if (parens == 0 && ch == "\n") {
      return -1
    } else {
      return lspMatchDelimiter(source: source, i: next, end: end, parens: parens)
    }
  }
}

function lspMatchScope(
  source: String,
  offset: Int,
  matches: List<Span>,
  best: Option<LspMatchScope>,
): Option<LspMatchScope> {
  return match matches {
    [] => best,
    [keyword, ...rest] => {
      let delimiter = lspMatchDelimiter(
        source: source,
        i: keyword.end,
        end: string.length(of: source),
        parens: 0,
      )
      let candidate = if (delimiter < 0) {
        produce None
      } else if (util.charAt(s: source, i: delimiter) == "|") {
        let end = lspSemanticLineEnd(source: source, i: delimiter)
        produce Some(LspMatchScope(keyword: keyword, start: delimiter, end: end, isBar: Yes))
      } else {
        let close = lspBraceClose(
          source: source,
          i: delimiter,
          end: string.length(of: source),
          depth: 0,
        )
        produce if (close < 0) {
          produce None
        } else {
          produce Some(LspMatchScope(
            keyword: keyword,
            start: lspNextIndex(i: delimiter, limit: close),
            end: close,
            isBar: No,
          ))
        }
      }
      let nextBest = match candidate {
        None => best,
        Some(now) => if (now.keyword.start <= offset && offset <= now.end) {
          produce match best {
            None => candidate,
            Some(old) => if (now.keyword.start >= old.keyword.start && now.end <= old.end) {
              produce candidate
            } else {
              produce best
            },
          }
        } else {
          produce best
        },
      }
      produce lspMatchScope(source: source, offset: offset, matches: rest, best: nextBest)
    },
  }
}

function lspMatchOperators(
  source: String,
  i: Int,
  end: Int,
  depth: Int,
  bars: Pred,
  acc: List<Span>,
): List<Span> {
  if (!(i < end)) {
    return acc
  } else {
    let ch = util.charAt(s: source, i: i)
    let next = lspSyntaxStep(source: source, i: i, end: end)
    let adjacent = lspNextIndex(i: i, limit: end)
    if (next != adjacent) {
      return lspMatchOperators(source: source, i: next, end: end, depth: depth, bars: bars, acc: acc)
    } else {
      let second = if (adjacent < end) {
        produce util.charAt(s: source, i: adjacent)
      } else {
        produce ""
      }
      let acc2 = if (depth == 0 && ch == "=" && second == ">") {
        produce list.append(
          item: diag.span(start: i, end: lspNextIndex(i: adjacent, limit: end)),
          onto: acc,
        )
      } else if (depth == 0 && bars == Yes && ch == "|") {
        produce list.append(item: diag.span(start: i, end: adjacent), onto: acc)
      } else {
        produce acc
      }
      return lspMatchOperators(
        source: source,
        i: if (depth == 0 && ch == "=" && second == ">") {
          produce lspNextIndex(i: adjacent, limit: end)
        } else {
          produce adjacent
        },
        end: end,
        depth: if (ch == "{") {
          produce lspDepth(depth: depth, delta: 1)
        } else if (ch == "}") {
          produce lspDepth(depth: depth, delta: -1)
        } else {
          produce depth
        },
        bars: bars,
        acc: acc2,
      )
    }
  }
}

function lspMatchArm(
  source: String,
  offset: Int,
  i: Int,
  end: Int,
  depth: Int,
  arrow: Int,
): Option<LspBounds> {
  if (!(i < end)) {
    if (arrow >= 0 && arrow <= offset) {
      return Some(LspBounds(start: arrow, end: end))
    } else {
      return None
    }
  } else {
    let ch = util.charAt(s: source, i: i)
    let adjacent = lspNextIndex(i: i, limit: end)
    let next = lspSyntaxStep(source: source, i: i, end: end)
    let second = if (adjacent < end) { produce util.charAt(s: source, i: adjacent) } else { produce "" }
    if (next != adjacent) {
      return lspMatchArm(source: source, offset: offset, i: next, end: end, depth: depth, arrow: arrow)
    } else if (depth == 0 && ch == "=" && second == ">") {
      return lspMatchArm(
        source: source,
        offset: offset,
        i: lspNextIndex(i: adjacent, limit: end),
        end: end,
        depth: depth,
        arrow: i,
      )
    } else if (depth == 0 && ch == ",") {
      if (arrow >= 0 && arrow <= offset && offset < i) {
        return Some(LspBounds(start: arrow, end: i))
      } else {
        return lspMatchArm(source: source, offset: offset, i: next, end: end, depth: depth, arrow: -1)
      }
    } else {
      return lspMatchArm(
        source: source,
        offset: offset,
        i: next,
        end: end,
        depth: if (ch == "{") {
          produce lspDepth(depth: depth, delta: 1)
        } else if (ch == "}") {
          produce lspDepth(depth: depth, delta: -1)
        } else {
          produce depth
        },
        arrow: arrow,
      )
    }
  }
}

function lspSkipWhitespace(source: String, i: Int, end: Int): Int {
  if (!(i < end)) {
    return end
  } else {
    let ch = util.charAt(s: source, i: i)
    if (ch == " " || ch == "\t" || ch == "\n") {
      return lspSkipWhitespace(source: source, i: lspNextIndex(i: i, limit: end), end: end)
    } else {
      return i
    }
  }
}

function lspIfChain(source: String, keyword: Span, acc: List<Span>): LspIfChain {
  let n = string.length(of: source)
  let open = lspFindSyntaxChar(source: source, i: keyword.end, end: n, wanted: "{")
  let close = if (open < 0) {
    produce -1
  } else {
    produce lspBraceClose(source: source, i: open, end: n, depth: 0)
  }
  let acc2 = list.append(item: keyword, onto: acc)
  if (close < 0) {
    return LspIfChain(spans: acc2, end: keyword.end)
  } else {
    let at = lspSkipWhitespace(source: source, i: lspNextIndex(i: close, limit: n), end: n)
    let wordEnd = if (at < n) { produce lspWordEnd(source: source, i: at) } else { produce at }
    if (string.slice(of: source, from: at, to: wordEnd) != "else") {
      return LspIfChain(spans: acc2, end: lspNextIndex(i: close, limit: n))
    } else {
      let elseSpan = diag.span(start: at, end: wordEnd)
      let after = lspSkipWhitespace(source: source, i: wordEnd, end: n)
      let afterEnd = if (after < n) { produce lspWordEnd(source: source, i: after) } else { produce after }
      if (string.slice(of: source, from: after, to: afterEnd) == "if") {
        return lspIfChain(
          source: source,
          keyword: diag.span(start: after, end: afterEnd),
          acc: list.append(item: elseSpan, onto: acc2),
        )
      } else {
        let elseOpen = lspFindSyntaxChar(source: source, i: after, end: n, wanted: "{")
        let elseClose = if (elseOpen < 0) {
          produce wordEnd
        } else {
          produce lspBraceClose(source: source, i: elseOpen, end: n, depth: 0)
        }
        return LspIfChain(
          spans: list.append(item: elseSpan, onto: acc2),
          end: if (elseClose < 0) { produce n } else { produce lspNextIndex(i: elseClose, limit: n) },
        )
      }
    }
  }
}

function lspSkipWhitespaceBack(source: String, i: Int): Int {
  if (i <= 0) {
    return -1
  } else {
    let previous = match i - 1 { Ok(v) => v, Err(_) => 0 }
    let ch = util.charAt(s: source, i: previous)
    if (ch == " " || ch == "\t" || ch == "\n") {
      return lspSkipWhitespaceBack(source: source, i: previous)
    } else {
      return previous
    }
  }
}

function lspWordStartBack(source: String, i: Int): Int {
  if (i <= 0) {
    return 0
  } else {
    let previous = match i - 1 { Ok(v) => v, Err(_) => 0 }
    if (util.isIdentContinue(ch: util.charAt(s: source, i: previous)) == Yes) {
      return lspWordStartBack(source: source, i: previous)
    } else {
      return i
    }
  }
}

function lspIsElseIf(source: String, keyword: Span): Pred {
  let previousEnd = lspSkipWhitespaceBack(source: source, i: keyword.start)
  if (previousEnd < 0
    || util.isIdentContinue(ch: util.charAt(s: source, i: previousEnd)) == No) {
    return No
  } else {
    let previousStart = lspWordStartBack(source: source, i: previousEnd)
    let exclusiveEnd = lspNextIndex(i: previousEnd, limit: keyword.start)
    if (string.slice(of: source, from: previousStart, to: exclusiveEnd) == "else") {
      return Yes
    } else {
      return No
    }
  }
}

function lspIfChainStart(chain: LspIfChain): Int {
  return match chain.spans { [first, ..._] => first.start, [] => 0 }
}

function lspContainingIfChain(
  source: String,
  offset: Int,
  ifs: List<Span>,
  best: Option<LspIfChain>,
): Option<LspIfChain> {
  return match ifs {
    [] => best,
    [keyword, ...rest] => {
      let chain = lspIfChain(source: source, keyword: keyword, acc: [])
      let applies = lspIsElseIf(source: source, keyword: keyword) == No
        && keyword.start <= offset && offset < chain.end
      let nextBest = if (applies) {
        produce match best {
          None => Some(chain),
          Some(old) => if (keyword.start >= lspIfChainStart(chain: old)
            && chain.end <= old.end) {
            produce Some(chain)
          } else {
            produce best
          },
        }
      } else {
        produce best
      }
      produce lspContainingIfChain(
        source: source,
        offset: offset,
        ifs: rest,
        best: nextBest,
      )
    },
  }
}

function lspControlFlowHighlightSpans(source: String, word: LspWordInfo): List<Span> {
  if (word.text == "match") {
    return match lspMatchScope(
      source: source,
      offset: word.start,
      matches: collectWordSpans(source: source, name: "match", i: 0, acc: []),
      best: None,
    ) {
      None => [diag.span(start: word.start, end: word.end)],
      Some(scope) => lspMatchOperators(
        source: source,
        i: scope.start,
        end: scope.end,
        depth: 0,
        bars: scope.isBar,
        acc: [scope.keyword],
      ),
    }
  } else if (word.text == "if" || word.text == "else") {
    return match lspContainingIfChain(
      source: source,
      offset: word.start,
      ifs: collectWordSpans(source: source, name: "if", i: 0, acc: []),
      best: None,
    ) {
      Some(chain) => chain.spans,
      None => [diag.span(start: word.start, end: word.end)],
    }
  } else if (word.text == "produce") {
    let scope = lspMatchScope(
      source: source,
      offset: word.start,
      matches: collectWordSpans(source: source, name: "match", i: 0, acc: []),
      best: None,
    )
    return match scope {
      Some(m) => match lspMatchArm(
        source: source,
        offset: word.start,
        i: m.start,
        end: m.end,
        depth: 0,
        arrow: -1,
      ) {
        Some(arm) => lspSpansWithin(
          spans: collectWordSpans(source: source, name: word.text, i: 0, acc: []),
          start: arm.start,
          end: arm.end,
          acc: [],
        ),
        None => [diag.span(start: word.start, end: word.end)],
      },
      None => [diag.span(start: word.start, end: word.end)],
    }
  } else if (word.text == "return" || word.text == "await") {
    return match lspFunctionScope(
      source: source,
      offset: word.start,
      functions: collectWordSpans(source: source, name: "function", i: 0, acc: []),
      best: None,
    ) {
      None => [diag.span(start: word.start, end: word.end)],
      Some(scope) => lspSpansWithin(
        spans: collectWordSpans(source: source, name: word.text, i: 0, acc: []),
        start: scope.start,
        end: scope.end,
        acc: [],
      ),
    }
  } else {
    return collectWordSpans(source: source, name: word.text, i: 0, acc: [])
  }
}

function lspDocumentHighlightReply(json: String, state: LspState): String {
  let id = extractJsonId(json: json)
  let source = lspSourceForJson(json: json, state: state)
  return match lspWordForRequest(json: json, state: state) {
    None => "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":[]}",
    Some(word) => {
      let spans = lspControlFlowHighlightSpans(source: source, word: word)
      let scoped = match lspLocalScopeForRequest(json: json, state: state, name: word.text) {
        None => spans,
        Some(bounds) => lspSpansWithin(
          spans: spans,
          start: bounds.start,
          end: bounds.end,
          acc: [],
        ),
      }
      produce "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":"
        + lspHighlightSpans(spans: scoped, source: source, acc: "") + "}"
    },
  }
}

function lspHighlightSpans(spans: List<Span>, source: String, acc: String): String {
  return match spans {
    [] => "[" + acc + "]",
    [span, ...rest] => {
      let piece = "{\"range\":" + lspRangeJson(
        source: source,
        start: span.start,
        end: span.end,
      ) + ",\"kind\":1}"
      produce lspHighlightSpans(
        spans: rest,
        source: source,
        acc: if (acc == "") { produce piece } else { produce acc + "," + piece },
      )
    },
  }
}

function lspReferencesReply(json: String, state: LspState): String {
  let id = extractJsonId(json: json)
  let uri = extractJsonString(json: json, key: "uri")
  let source = lspSourceForJson(json: json, state: state)
  let includeDeclaration = jsonPredPath(
    json: json,
    path: ["params", "context", "includeDeclaration"],
  )
  return match lspWordForRequest(json: json, state: state) {
    None => "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":[]}",
    Some(word) => {
      let scope = lspLocalScopeForRequest(json: json, state: state, name: word.text)
      let scopedSpans = match scope {
        None => collectWordSpans(source: source, name: word.text, i: 0, acc: []),
        Some(bounds) => lspSpansWithin(
          spans: collectWordSpans(source: source, name: word.text, i: 0, acc: []),
          start: bounds.start,
          end: bounds.end,
          acc: [],
        ),
      }
      let currentSpans = if (includeDeclaration == Yes) {
        produce scopedSpans
      } else {
        produce match lspDeclAtRequest(json: json, state: state) {
          None => scopedSpans,
          Some(decl) => lspSpansWithout(
            spans: scopedSpans,
            omitted: decl.span,
            acc: [],
          ),
        }
      }
      let current = lspLocationSpans(
        spans: currentSpans,
        uri: uri,
        source: source,
        acc: "",
      )
      let all = match scope {
        Some(_) => current,
        None => lspReferenceState(
          state: state,
          name: word.text,
          skipUri: uri,
          acc: current,
        ),
      }
      produce "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":[" + all + "]}"
    },
  }
}

function lspLocationSpans(
  spans: List<Span>,
  uri: String,
  source: String,
  acc: String,
): String {
  return match spans {
    [] => acc,
    [span, ...rest] => {
      let piece = "{\"uri\":" + jsonStringLiteral(s: uri) + ",\"range\":"
        + lspRangeJson(source: source, start: span.start, end: span.end) + "}"
      produce lspLocationSpans(
        spans: rest,
        uri: uri,
        source: source,
        acc: if (acc == "") { produce piece } else { produce acc + "," + piece },
      )
    },
  }
}

function lspReferenceState(
  state: LspState,
  name: String,
  skipUri: String,
  acc: String,
): String {
  return match state {
    LspEmpty => acc,
    LspDocument(
      uri: uri,
      text: source,
      version: _,
      analysis: _,
      rest: rest,
    ) => {
      let next = if (uri == skipUri) {
        produce acc
      } else {
        produce lspLocationSpans(
          spans: collectWordSpans(source: source, name: name, i: 0, acc: []),
          uri: uri,
          source: source,
          acc: acc,
        )
      }
      produce lspReferenceState(
        state: rest,
        name: name,
        skipUri: skipUri,
        acc: next,
      )
    },
  }
}

function lspSpansWithout(
  spans: List<Span>,
  omitted: Span,
  acc: List<Span>,
): List<Span> {
  return match spans {
    [] => acc,
    [span, ...rest] => lspSpansWithout(
      spans: rest,
      omitted: omitted,
      acc: if (span.start == omitted.start && span.end == omitted.end) {
        produce acc
      } else {
        produce list.append(item: span, onto: acc)
      },
    ),
  }
}

function lspLocalScopeForRequest(
  json: String,
  state: LspState,
  name: String,
): Option<Span> {
  let uri = extractJsonString(json: json, key: "uri")
  let source = lspSourceForJson(json: json, state: state)
  let offset = lspSourceOffset(
    source: source,
    wantedLine: extractJsonInt(json: json, key: "line"),
    wantedCharacter: extractJsonInt(json: json, key: "character"),
  )
  return match lspAnalysisFor(state: state, uri: uri, source: source) {
    None => None,
    Some(analysis) => match analysis.module {
      None => None,
      Some(module) => match lspFindLocalDecl(
        decls: module.decls,
        name: name,
        offset: offset,
        source: source,
      ) {
        None => None,
        Some(_) => lspEnclosingFunctionSpan(source: source, offset: offset),
      },
    },
  }
}

function lspEnclosingFunctionSpan(source: String, offset: Int): Option<Span> {
  return match lspFunctionScope(
    source: source,
    offset: offset,
    functions: collectWordSpans(source: source, name: "function", i: 0, acc: []),
    best: None,
  ) {
    None => None,
    Some(bounds) => Some(diag.span(start: bounds.start, end: bounds.end)),
  }
}

function lspPrepareRenameReply(json: String, state: LspState): String {
  let id = extractJsonId(json: json)
  let source = lspSourceForJson(json: json, state: state)
  return match lspWordForRequest(json: json, state: state) {
    None => "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":null}",
    Some(word) => if (isLspKeyword(name: word.text) == Yes
      || match lspDefinitionTarget(json: json, state: state) {
        None => true,
        Some(_) => false,
      }) {
      produce "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":null}"
    } else {
      produce "{\"jsonrpc\":\"2.0\",\"id\":" + id
        + ",\"result\":{\"range\":" + lspRangeJson(
          source: source,
          start: word.start,
          end: word.end,
        ) + ",\"placeholder\":" + jsonStringLiteral(s: word.text) + "}}"
    },
  }
}

function isLspKeyword(name: String): Pred {
  if (name == "let" || name == "function" || name == "type" || name == "export"
    || name == "import" || name == "as" || name == "from" || name == "if"
    || name == "else" || name == "match" || name == "return" || name == "produce"
    || name == "async" || name == "await" || name == "try" || name == "extern"
    || name == "test" || name == "panic" || name == "inspect" || name == "true"
    || name == "false" || name == "void" || name == "private") {
    return Yes
  } else {
    return No
  }
}

function lspValidIdentifier(name: String): Pred {
  let n = string.length(of: name)
  if (n == 0 || isLspKeyword(name: name) == Yes) {
    return No
  } else if (util.isAlpha(ch: util.charAt(s: name, i: 0)) == No) {
    return No
  } else {
    return lspIdentifierRest(name: name, i: 1)
  }
}

function lspIdentifierRest(name: String, i: Int): Pred {
  if (i >= string.length(of: name)) {
    return Yes
  } else if (util.isIdentContinue(ch: util.charAt(s: name, i: i)) == Yes) {
    return lspIdentifierRest(
      name: name,
      i: match i + 1 { Ok(v) => v, Err(_) => string.length(of: name) },
    )
  } else {
    return No
  }
}

function lspRenameReply(json: String, state: LspState): String {
  let id = extractJsonId(json: json)
  let uri = extractJsonString(json: json, key: "uri")
  let source = lspSourceForJson(json: json, state: state)
  let newName = extractJsonString(json: json, key: "newName")
  if (lspValidIdentifier(name: newName) == No) {
    return "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":null}"
  } else {
    return match lspWordForRequest(json: json, state: state) {
      None => "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":null}",
      Some(word) => {
        let scope = lspLocalScopeForRequest(json: json, state: state, name: word.text)
        let current = lspRenameDocumentScoped(
          uri: uri,
          source: source,
          name: word.text,
          newName: newName,
          scope: scope,
        )
        let changes = match scope {
          Some(_) => current,
          None => lspRenameState(
            state: state,
            name: word.text,
            newName: newName,
            skipUri: uri,
            acc: current,
          ),
        }
        produce "{\"jsonrpc\":\"2.0\",\"id\":" + id
          + ",\"result\":{\"changes\":{" + changes + "}}}"
      },
    }
  }
}

function lspRenameDocumentScoped(
  uri: String,
  source: String,
  name: String,
  newName: String,
  scope: Option<Span>,
): String {
  let all = collectWordSpans(source: source, name: name, i: 0, acc: [])
  let spans = match scope {
    None => all,
    Some(bounds) => lspSpansWithin(
      spans: all,
      start: bounds.start,
      end: bounds.end,
      acc: [],
    ),
  }
  let edits = lspRenameSpans(
    spans: spans,
    source: source,
    newName: newName,
    acc: "",
  )
  return jsonStringLiteral(s: uri) + ":[" + edits + "]"
}

function lspRenameDocument(
  uri: String,
  source: String,
  name: String,
  newName: String,
): String {
  let edits = lspRenameSpans(
    spans: collectWordSpans(source: source, name: name, i: 0, acc: []),
    source: source,
    newName: newName,
    acc: "",
  )
  return jsonStringLiteral(s: uri) + ":[" + edits + "]"
}

function lspRenameSpans(
  spans: List<Span>,
  source: String,
  newName: String,
  acc: String,
): String {
  return match spans {
    [] => acc,
    [span, ...rest] => {
      let piece = "{\"range\":" + lspRangeJson(
        source: source,
        start: span.start,
        end: span.end,
      ) + ",\"newText\":" + jsonStringLiteral(s: newName) + "}"
      produce lspRenameSpans(
        spans: rest,
        source: source,
        newName: newName,
        acc: if (acc == "") { produce piece } else { produce acc + "," + piece },
      )
    },
  }
}

function lspRenameState(
  state: LspState,
  name: String,
  newName: String,
  skipUri: String,
  acc: String,
): String {
  return match state {
    LspEmpty => acc,
    LspDocument(
      uri: uri,
      text: source,
      version: _,
      analysis: _,
      rest: rest,
    ) => {
      let next = if (uri == skipUri) {
        produce acc
      } else {
        let document = lspRenameDocument(
          uri: uri,
          source: source,
          name: name,
          newName: newName,
        )
        produce if (acc == "") { produce document } else { produce acc + "," + document }
      }
      produce lspRenameState(
        state: rest,
        name: name,
        newName: newName,
        skipUri: skipUri,
        acc: next,
      )
    },
  }
}

function lspCompletionReply(json: String, state: LspState): String {
  let id = extractJsonId(json: json)
  let uri = extractJsonString(json: json, key: "uri")
  let source = lspSourceForJson(json: json, state: state)
  let offset = lspSourceOffset(
    source: source,
    wantedLine: extractJsonInt(json: json, key: "line"),
    wantedCharacter: extractJsonInt(json: json, key: "character"),
  )
  let keywords = lspCompletionKeywords(
    names: [
      "let", "function", "type", "export", "import", "as", "if", "else",
      "match", "return", "produce", "async", "await", "try", "extern",
      "test", "panic", "inspect", "true", "false", "void", "private",
    ],
    acc: "",
  )
  let member = lspMemberContext(source: source, offset: offset)
  let items = match lspAnalysisFor(state: state, uri: uri, source: source) {
    None => if (match member { Some(_) => true, None => false }) {
      produce ""
    } else {
      produce keywords
    },
    Some(checked) => match checked.module {
      None => if (match member { Some(_) => true, None => false }) {
        produce ""
      } else {
        produce keywords
      },
      Some(module) => match member {
        Some(context) => lspMemberCompletions(
          state: state,
          uri: uri,
          base: context.base,
          module: module,
          source: source,
          offset: offset,
        ),
        None => {
          let imported = lspCompletionImports(imports: module.imports, acc: keywords)
          let top = lspCompletionDecls(decls: module.decls, acc: imported)
          produce lspLocalCompletions(
            module: module,
            functions: modules.importedFunctionsFor(
              imports: module.imports,
              fromPath: uriToPath(uri: uri),
              loaded: lspLoadedModules(
                state: state,
                skipPath: uriToPath(uri: uri),
                acc: [],
              ),
            ),
            decls: module.decls,
            source: source,
            offset: offset,
            acc: top,
          )
        },
      },
    },
  }
  return "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":[" + items + "]}"
}

type LspMemberContext = LspMemberContext(base: String, partial: String)

function lspMemberContext(source: String, offset: Int): Option<LspMemberContext> {
  let partialStart = lspWordStart(source: source, i: offset)
  let beforeDot = lspSkipSpaceBack(source: source, i: partialStart)
  if (beforeDot <= 0) {
    return None
  } else {
    let dot = match beforeDot - 1 { Ok(v) => v, Err(_) => 0 }
    if (util.charAt(s: source, i: dot) != ".") {
      return None
    } else {
      let beforeOptional = lspSkipSpaceBack(source: source, i: dot)
      let baseEnd = if (beforeOptional > 0 && util.charAt(
        s: source,
        i: match beforeOptional - 1 { Ok(v) => v, Err(_) => 0 },
      ) == "?") {
        produce lspSkipSpaceBack(
          source: source,
          i: match beforeOptional - 1 { Ok(v) => v, Err(_) => 0 },
        )
      } else {
        produce beforeOptional
      }
      return if (baseEnd <= 0) {
        produce None
      } else {
        let anchor = match baseEnd - 1 { Ok(v) => v, Err(_) => 0 }
        produce match lspWordInfoAt(source: source, offset: anchor) {
          None => None,
          Some(word) => Some(LspMemberContext(
            base: word.text,
            partial: string.slice(of: source, from: partialStart, to: offset),
          )),
        }
      }
    }
  }
}

function lspAfterDot(source: String, offset: Int): Pred {
  if (offset <= 0) {
    return No
  } else {
    let at = match offset - 1 { Ok(v) => v, Err(_) => 0 }
    return if (util.charAt(s: source, i: at) == ".") { produce Yes } else { produce No }
  }
}

function lspDotBase(source: String, offset: Int): String {
  if (offset <= 1) {
    return ""
  } else {
    let dot = match offset - 1 { Ok(v) => v, Err(_) => 0 }
    let before = match dot - 1 { Ok(v) => v, Err(_) => 0 }
    return match lspWordInfoAt(source: source, offset: before) {
      Some(word) => word.text,
      None => "",
    }
  }
}

function lspMemberCompletions(
  state: LspState,
  uri: String,
  base: String,
  module: Module,
  source: String,
  offset: Int,
): String {
  return match lspImportedModulePath(base: base, imports: module.imports) {
    Some(path) => lspModuleExportCompletions(
      state: state,
      fromPath: uriToPath(uri: uri),
      path: path,
    ),
    None => match check.inferredBindingNominalTypeAt(
      module: module,
      functions: modules.importedFunctionsFor(
        imports: module.imports,
        fromPath: uriToPath(uri: uri),
        loaded: lspLoadedModules(
          state: state,
          skipPath: uriToPath(uri: uri),
          acc: [],
        ),
      ),
      functionName: lspFunctionNameAt(source: source, offset: offset),
      bindingName: base,
      offset: offset,
    ) {
      Some(typeName) => lspShapeCompletionsForType(
        decls: module.decls,
        typeName: typeName,
        acc: "",
      ),
      None => match lspBindingTypeName(
        name: base,
        decls: module.decls,
        source: source,
        offset: offset,
      ) {
        Some(typeName) => lspShapeCompletionsForType(
          decls: module.decls,
          typeName: typeName,
          acc: "",
        ),
        None => "",
      },
    },
  }
}

function lspCompletionImports(imports: List<Import>, acc: String): String {
  return match imports {
    [] => acc,
    [imp, ...rest] => {
      let next = match imp {
        ImpPlain(path: path, span: _) => lspAppendCompletion(
          acc: acc,
          name: lspImportAlias(path: path),
          kind: 9,
          detail: "module " + path,
        ),
        ImpAlias(path: path, name: name, span: _) => lspAppendCompletion(
          acc: acc,
          name: name,
          kind: 9,
          detail: "module " + path,
        ),
        ImpNamed(path: _, items: items, span: _) => lspCompletionImportItems(
          items: items,
          acc: acc,
        ),
      }
      produce lspCompletionImports(imports: rest, acc: next)
    },
  }
}

function lspCompletionImportItems(items: List<ImportItem>, acc: String): String {
  return match items {
    [] => acc,
    [item, ...rest] => lspCompletionImportItems(
      items: rest,
      acc: lspAppendCompletion(
        acc: acc,
        name: item.name,
        kind: if (item.isType) { produce 7 } else { produce 20 },
        detail: "imported name",
      ),
    ),
  }
}

function lspBindingTypeName(
  name: String,
  decls: List<Decl>,
  source: String,
  offset: Int,
): Option<String> {
  return match decls {
    [] => None,
    [decl, ...rest] => {
      let found = match decl {
        DFunction(
          name: declaredFunction, generics: _, params: params, ret: _, body: body,
          exported: _, isAsync: _, span: _,
        ) => if (declaredFunction == lspFunctionNameAt(source: source, offset: offset)) {
          produce match lspParamTypeName(name: name, params: params) {
            Some(typeName) => Some(typeName),
            None => lspLocalTypeName(name: name, items: body, offset: offset, found: None),
          }
        } else {
          produce None
        },
        DLet(name: bound, linear: _, ty: Some(ty), value: _, exported: _, span: _) =>
          if (bound == name) { produce lspNamedType(ty: ty) } else { produce None },
        _ => None,
      }
      produce match found {
        Some(typeName) => Some(typeName),
        None => lspBindingTypeName(
          name: name,
          decls: rest,
          source: source,
          offset: offset,
        ),
      }
    },
  }
}

function lspParamTypeName(name: String, params: List<Param>): Option<String> {
  return match params {
    [] => None,
    [param, ...rest] => if (param.name == name) {
      produce lspNamedType(ty: param.ty)
    } else {
      produce lspParamTypeName(name: name, params: rest)
    },
  }
}

function lspLocalTypeName(
  name: String,
  items: List<Expr>,
  offset: Int,
  found: Option<String>,
): Option<String> {
  return match items {
    [] => found,
    [item, ...rest] => {
      let next = match item {
        ELet(name: bound, linear: _, ty: Some(ty), value: _, span: span) => if (bound == name
          && span.start <= offset) { produce lspNamedType(ty: ty) } else { produce found },
        _ => found,
      }
      produce lspLocalTypeName(name: name, items: rest, offset: offset, found: next)
    },
  }
}

function lspNamedType(ty: TypeExpr): Option<String> {
  return match ty {
    TENamed(name: name, args: _, linear: _) => Some(name),
    _ => None,
  }
}

function lspImportedModulePath(base: String, imports: List<Import>): Option<String> {
  return match imports {
    [] => None,
    [imp, ...rest] => {
      let found = match imp {
        ImpPlain(path: path, span: _) => if (lspImportAlias(path: path) == base) {
          produce Some(path)
        } else {
          produce None
        },
        ImpAlias(path: path, name: name, span: _) => if (name == base) {
          produce Some(path)
        } else {
          produce None
        },
        ImpNamed(path: _, items: _, span: _) => None,
      }
      produce match found {
        Some(path) => Some(path),
        None => lspImportedModulePath(base: base, imports: rest),
      }
    },
  }
}

function lspImportAlias(path: String): String {
  let n = string.length(of: path)
  return lspImportAliasGo(path: path, i: 0, start: 0, n: n)
}

function lspImportAliasGo(path: String, i: Int, start: Int, n: Int): String {
  if (!(i < n)) {
    let raw = string.slice(of: path, from: start, to: n)
    return if (util.endsWith(s: raw, suffix: ".uno") == Yes) {
      produce string.slice(
        of: raw,
        from: 0,
        to: match string.length(of: raw) - 4 {
          Ok(v) => v,
          Err(_) => string.length(of: raw),
        },
      )
    } else {
      produce raw
    }
  } else {
    let ch = util.charAt(s: path, i: i)
    return lspImportAliasGo(
      path: path,
      i: match i + 1 { Ok(v) => v, Err(_) => n },
      start: if (ch == ":" || ch == "/") {
        produce match i + 1 { Ok(v) => v, Err(_) => start }
      } else {
        produce start
      },
      n: n,
    )
  }
}

function lspModuleExportCompletions(
  state: LspState,
  fromPath: String,
  path: String,
): String {
  let sourcePath = lspImportSourcePath(fromPath: fromPath, importPath: path)
  if (sourcePath == "") {
    return ""
  } else {
    return match lspCompletionOpenPath(state: state, path: sourcePath) {
      Some(items) => items,
      None => match hostFs.readText(file: sourcePath, maximumBytes: 16777216) {
        Err(error) => {
          io.eprint(message: "error: LSP cannot read " + sourcePath + ": " + error.message)
          produce ""
        },
        Ok(source) => match checkSource(path: sourcePath, source: source).module {
          None => "",
          Some(module) => lspCompletionExportDecls(decls: module.decls, acc: ""),
        },
      },
    }
  }
}

function lspCompletionOpenPath(state: LspState, path: String): Option<String> {
  return match state {
    LspEmpty => None,
    LspDocument(
      uri: uri,
      text: _,
      version: _,
      analysis: analysis,
      rest: rest,
    ) => if (uriToPath(uri: uri) == path) {
      produce match analysis.module {
        None => Some(""),
        Some(module) => Some(lspCompletionExportDecls(decls: module.decls, acc: "")),
      }
    } else {
      produce lspCompletionOpenPath(state: rest, path: path)
    },
  }
}

function lspCompletionExportDecls(decls: List<Decl>, acc: String): String {
  return match decls {
    [] => acc,
    [decl, ...rest] => {
      let piece = match decl {
        DFunction(
          name: name, generics: _, params: params, ret: ret, body: _,
          exported: true, isAsync: _, span: _,
        ) => "{\"label\":" + jsonStringLiteral(s: name)
          + ",\"kind\":3,\"detail\":" + jsonStringLiteral(
            s: "(" + lspParams(params: params, acc: "", first: Yes)
              + "): " + fmt.formatType(ty: ret),
          ) + "}",
        DLet(name: name, linear: _, ty: ty, value: _, exported: true, span: _) =>
          "{\"label\":" + jsonStringLiteral(s: name) + ",\"kind\":6,\"detail\":"
            + jsonStringLiteral(s: match ty {
              None => "value",
              Some(annotation) => fmt.formatType(ty: annotation),
            }) + "}",
        DType(name: name, linear: _, generics: _, ctors: _, exported: true, span: _) =>
          "{\"label\":" + jsonStringLiteral(s: name) + ",\"kind\":7}",
        DTypeSubset(
          name: name, linear: _, generics: _, constructors: _, parent: _, exported: true, span: _,
        ) => "{\"label\":" + jsonStringLiteral(s: name) + ",\"kind\":7}",
        DTypeEquation(name: name, linear: _, generics: _, rhs: _, exported: true, span: _) =>
          "{\"label\":" + jsonStringLiteral(s: name) + ",\"kind\":7}",
        _ => "",
      }
      let next = if (piece == "") {
        produce acc
      } else if (acc == "") {
        produce piece
      } else {
        produce acc + "," + piece
      }
      produce lspCompletionExportDecls(decls: rest, acc: next)
    },
  }
}

function lspCompletionNames(names: List<String>, acc: String): String {
  return match names {
    [] => acc,
    [name, ...rest] => {
      let piece = "{\"label\":" + jsonStringLiteral(s: name) + ",\"kind\":3}"
      produce lspCompletionNames(
        names: rest,
        acc: if (acc == "") { produce piece } else { produce acc + "," + piece },
      )
    },
  }
}

/// When an incomplete field expression prevents precise checking, constructor
/// shape fields are still safe completion candidates. Crucially, this returns
/// only fields (never the unrelated keyword fallback).
function lspShapeCompletions(decls: List<Decl>, acc: String): String {
  return match decls {
    [] => acc,
    [decl, ...rest] => lspShapeCompletions(
      decls: rest,
      acc: match decl {
        DType(name: _, linear: _, generics: _, ctors: ctors, exported: _, span: _) =>
          lspCtorShapeCompletions(ctors: ctors, acc: acc),
        _ => acc,
      },
    ),
  }
}

function lspShapeCompletionsForType(
  decls: List<Decl>,
  typeName: String,
  acc: String,
): String {
  return match decls {
    [] => acc,
    [decl, ...rest] => match decl {
      DType(name: name, linear: _, generics: _, ctors: ctors, exported: _, span: _) =>
        if (name == typeName) {
          produce lspCtorShapeCompletions(ctors: ctors, acc: acc)
        } else {
          produce lspShapeCompletionsForType(
            decls: rest,
            typeName: typeName,
            acc: acc,
          )
        },
      _ => lspShapeCompletionsForType(decls: rest, typeName: typeName, acc: acc),
    },
  }
}

function lspLocalCompletions(
  module: Module,
  functions: List<ImportedFunction>,
  decls: List<Decl>,
  source: String,
  offset: Int,
  acc: String,
): String {
  return match decls {
    [] => acc,
    [decl, ...rest] => match decl {
      DFunction(
        name: declaredFunction, generics: _, params: params, ret: _, body: body,
        exported: _, isAsync: _, span: _,
      ) => if (declaredFunction == lspFunctionNameAt(source: source, offset: offset)) {
        let withParams = lspParamCompletionItems(params: params, acc: acc)
        produce lspLetCompletionItems(
          module: module,
          functions: functions,
          functionName: declaredFunction,
          items: body,
          offset: offset,
          acc: withParams,
        )
      } else {
        produce lspLocalCompletions(
          module: module,
          functions: functions,
          decls: rest,
          source: source,
          offset: offset,
          acc: acc,
        )
      },
      _ => lspLocalCompletions(
        module: module,
        functions: functions,
        decls: rest,
        source: source,
        offset: offset,
        acc: acc,
      ),
    },
  }
}

function lspParamCompletionItems(params: List<Param>, acc: String): String {
  return match params {
    [] => acc,
    [param, ...rest] => lspParamCompletionItems(
      params: rest,
      acc: lspAppendCompletion(
        acc: acc,
        name: param.name,
        kind: 6,
        detail: fmt.formatType(ty: param.ty),
      ),
    ),
  }
}

function lspLetCompletionItems(
  module: Module,
  functions: List<ImportedFunction>,
  functionName: String,
  items: List<Expr>,
  offset: Int,
  acc: String,
): String {
  return match items {
    [] => acc,
    [item, ...rest] => {
      let next = match item {
        ELet(name: name, linear: _, ty: ty, value: value, span: span) => if (span.start <= offset) {
          produce lspAppendCompletion(
            acc: acc,
            name: name,
            kind: 6,
            detail: match ty {
              Some(annotation) => fmt.formatType(ty: annotation),
              None => match check.inferredBindingTypeAt(
                module: module,
                functions: functions,
                functionName: functionName,
                bindingName: name,
                offset: offset,
              ) {
                Some(inferred) => inferred,
                None => lspInferredExprType(expr: value),
              },
            },
          )
        } else {
          produce acc
        },
        EBlock(items: nested, span: span) => if (span.start <= offset && offset <= span.end) {
          produce lspLetCompletionItems(
            module: module,
            functions: functions,
            functionName: functionName,
            items: nested,
            offset: offset,
            acc: acc,
          )
        } else {
          produce acc
        },
        _ => acc,
      }
      produce lspLetCompletionItems(
        module: module,
        functions: functions,
        functionName: functionName,
        items: rest,
        offset: offset,
        acc: next,
      )
    },
  }
}

function lspAppendCompletion(
  acc: String,
  name: String,
  kind: Int,
  detail: String,
): String {
  let piece = "{\"label\":" + jsonStringLiteral(s: name)
    + ",\"kind\":" + util.intToString(n: kind)
    + ",\"detail\":" + jsonStringLiteral(s: detail) + "}"
  return if (acc == "") { produce piece } else { produce acc + "," + piece }
}

function lspCtorShapeCompletions(ctors: List<Ctor>, acc: String): String {
  return match ctors {
    [] => acc,
    [ctor, ...rest] => lspCtorShapeCompletions(
      ctors: rest,
      acc: match ctor {
        CtorShape(name: _, fields: fields) => lspCompletionNames(
          names: lspCtorFieldNames(fields: fields, acc: []),
          acc: acc,
        ),
        _ => acc,
      },
    ),
  }
}

function lspCtorFieldNames(fields: List<CtorField>, acc: List<String>): List<String> {
  return match fields {
    [] => acc,
    [field, ...rest] => lspCtorFieldNames(
      fields: rest,
      acc: list.append(item: field.name, onto: acc),
    ),
  }
}

function lspCompletionKeywords(names: List<String>, acc: String): String {
  return match names {
    [] => acc,
    [name, ...rest] => {
      let piece = "{\"label\":" + jsonStringLiteral(s: name) + ",\"kind\":14}"
      produce lspCompletionKeywords(
        names: rest,
        acc: if (acc == "") { produce piece } else { produce acc + "," + piece },
      )
    },
  }
}

function lspCompletionDecls(decls: List<Decl>, acc: String): String {
  return match decls {
    [] => acc,
    [decl, ...rest] => {
      let piece = match decl {
        DFunction(
          name: name,
          generics: _,
          params: params,
          ret: ret,
          body: _,
          exported: _,
          isAsync: _,
          span: _,
        ) => "{\"label\":" + jsonStringLiteral(s: name)
          + ",\"kind\":3,\"detail\":" + jsonStringLiteral(
            s: "(" + lspParams(params: params, acc: "", first: Yes)
              + "): " + fmt.formatType(ty: ret),
          ) + "}",
        DLet(name: name, linear: _, ty: ty, value: _, exported: _, span: _) =>
          "{\"label\":" + jsonStringLiteral(s: name) + ",\"kind\":6,\"detail\":"
            + jsonStringLiteral(s: match ty {
              None => "value",
              Some(t) => fmt.formatType(ty: t),
            }) + "}",
        DTypeEquation(name: name, linear: _, generics: _, rhs: _, exported: _, span: _) =>
          "{\"label\":" + jsonStringLiteral(s: name) + ",\"kind\":7}",
        DTypeSubset(name: name, linear: _, generics: _, constructors: _, parent: _, exported: _, span: _) =>
          "{\"label\":" + jsonStringLiteral(s: name) + ",\"kind\":7}",
        DType(name: name, linear: _, generics: _, ctors: _, exported: _, span: _) =>
          "{\"label\":" + jsonStringLiteral(s: name) + ",\"kind\":7}",
        DExtern(path: _, fns: _, span: _) => "",
        DExternTarget(path: _, target: _, body: _, span: _) => "",
        DTest(name: _, body: _, span: _) => "",
        // Laws are proof-only declarations, not callable runtime completions.
        DLaw(name: _, params: _, claim: _, exported: _, span: _) => "",
        DProof(target: _, params: _, body: _, span: _) => "",
      }
      let next = if (piece == "") {
        produce acc
      } else if (acc == "") {
        produce piece
      } else {
        produce acc + "," + piece
      }
      produce lspCompletionDecls(decls: rest, acc: next)
    },
  }
}

function lspSignatureHelpReply(json: String, state: LspState): String {
  let id = extractJsonId(json: json)
  let uri = extractJsonString(json: json, key: "uri")
  let source = lspSourceForJson(json: json, state: state)
  let offset = lspSourceOffset(
    source: source,
    wantedLine: extractJsonInt(json: json, key: "line"),
    wantedCharacter: extractJsonInt(json: json, key: "character"),
  )
  let call = lspCallContextBefore(
    source: source,
    i: offset,
    cursor: offset,
    depth: 0,
  )
  return match call {
    None => "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":null}",
    Some(context) => {
      produce match lspAnalysisFor(state: state, uri: uri, source: source) {
        None => "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":null}",
        Some(checked) => match checked.module {
          None => "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":null}",
          Some(module) => match lspSignatureForCall(
            state: state,
            uri: uri,
            module: module,
            context: context,
          ) {
            None => "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":null}",
            Some(signature) => "{\"jsonrpc\":\"2.0\",\"id\":" + id
              + ",\"result\":{\"signatures\":[{\"label\":"
              + jsonStringLiteral(s: signature.label) + ",\"parameters\":["
              + lspSignatureParametersJson(
                params: signature.params,
                acc: "",
                first: Yes,
              ) + "]}],\"activeSignature\":0,\"activeParameter\":"
              + util.intToString(n: lspSignatureActiveParameter(
                requested: context.activeParameter,
                params: signature.params,
              )) + "}}",
          },
        },
      }
    },
  }
}

type LspCallContext = LspCallContext(
  base: String,
  name: String,
  activeParameter: Int,
)
type LspSignature = LspSignature(label: String, params: List<Param>)

function lspSignatureForCall(
  state: LspState,
  uri: String,
  module: Module,
  context: LspCallContext,
): Option<LspSignature> {
  if (context.base == "") {
    return lspFindSignature(name: context.name, decls: module.decls)
  } else {
    return match lspImportedModulePath(base: context.base, imports: module.imports) {
      None => None,
      Some(importPath) => lspSignatureInModulePath(
        state: state,
        path: lspImportSourcePath(
          fromPath: uriToPath(uri: uri),
          importPath: importPath,
        ),
        name: context.name,
      ),
    }
  }
}

function lspSignatureInModulePath(
  state: LspState,
  path: String,
  name: String,
): Option<LspSignature> {
  if (path == "") {
    return None
  } else {
    return match lspSignatureOpenPath(state: state, path: path, name: name) {
      Some(signature) => Some(signature),
      None => match hostFs.readText(file: path, maximumBytes: 16777216) {
        Err(error) => {
          io.eprint(message: "error: LSP cannot read " + path + ": " + error.message)
          produce None
        },
        Ok(source) => match checkSource(path: path, source: source).module {
          None => None,
          Some(module) => lspFindSignature(name: name, decls: module.decls),
        },
      },
    }
  }
}

function lspSignatureOpenPath(
  state: LspState,
  path: String,
  name: String,
): Option<LspSignature> {
  return match state {
    LspEmpty => None,
    LspDocument(
      uri: uri,
      text: _,
      version: _,
      analysis: analysis,
      rest: rest,
    ) => if (uriToPath(uri: uri) == path) {
      produce match analysis.module {
        None => None,
        Some(module) => lspFindSignature(name: name, decls: module.decls),
      }
    } else {
      produce lspSignatureOpenPath(state: rest, path: path, name: name)
    },
  }
}

function lspCallContextBefore(
  source: String,
  i: Int,
  cursor: Int,
  depth: Int,
): Option<LspCallContext> {
  if (i <= 0) {
    return None
  } else {
    let at = match i - 1 { Ok(v) => v, Err(_) => 0 }
    let ch = util.charAt(s: source, i: at)
    if (ch == ")" || ch == "]" || ch == "}") {
      return lspCallContextBefore(
        source: source,
        i: at,
        cursor: cursor,
        depth: match depth + 1 { Ok(v) => v, Err(_) => depth },
      )
    } else if ((ch == "(" || ch == "[" || ch == "{") && depth > 0) {
      return lspCallContextBefore(
        source: source,
        i: at,
        cursor: cursor,
        depth: match depth - 1 { Ok(v) => v, Err(_) => 0 },
      )
    } else if (ch == "(" && depth == 0) {
      let before = lspSkipSpaceBack(source: source, i: at)
      return if (before <= 0) {
        produce None
      } else {
        let anchor = match before - 1 { Ok(v) => v, Err(_) => 0 }
        produce match lspWordInfoAt(source: source, offset: anchor) {
          None => None,
          Some(word) => Some(LspCallContext(
            base: lspMemberBaseForWord(source: source, start: word.start),
            name: word.text,
            activeParameter: lspActiveParameter(
              source: source,
              i: match at + 1 { Ok(v) => v, Err(_) => cursor },
              end: cursor,
              depth: 0,
              quoted: No,
              escaped: No,
              count: 0,
            ),
          )),
        }
      }
    } else if ((ch == "[" || ch == "{") && depth == 0) {
      return None
    } else {
      return lspCallContextBefore(
        source: source,
        i: at,
        cursor: cursor,
        depth: depth,
      )
    }
  }
}

function lspActiveParameter(
  source: String,
  i: Int,
  end: Int,
  depth: Int,
  quoted: Pred,
  escaped: Pred,
  count: Int,
): Int {
  if (i >= end) {
    return count
  } else {
    let ch = util.charAt(s: source, i: i)
    let next = match i + 1 { Ok(v) => v, Err(_) => end }
    if (quoted == Yes) {
      if (escaped == Yes) {
        return lspActiveParameter(
          source: source, i: next, end: end, depth: depth,
          quoted: Yes, escaped: No, count: count,
        )
      } else if (ch == "\\") {
        return lspActiveParameter(
          source: source, i: next, end: end, depth: depth,
          quoted: Yes, escaped: Yes, count: count,
        )
      } else {
        return lspActiveParameter(
          source: source, i: next, end: end, depth: depth,
          quoted: if (ch == "\"") { produce No } else { produce Yes },
          escaped: No, count: count,
        )
      }
    } else if (ch == "\"") {
      return lspActiveParameter(
        source: source, i: next, end: end, depth: depth,
        quoted: Yes, escaped: No, count: count,
      )
    } else if (ch == "(" || ch == "[" || ch == "{") {
      return lspActiveParameter(
        source: source, i: next, end: end,
        depth: match depth + 1 { Ok(v) => v, Err(_) => depth },
        quoted: No, escaped: No, count: count,
      )
    } else if (ch == ")" || ch == "]" || ch == "}") {
      return lspActiveParameter(
        source: source, i: next, end: end,
        depth: if (depth > 0) {
          produce match depth - 1 { Ok(v) => v, Err(_) => 0 }
        } else {
          produce 0
        },
        quoted: No, escaped: No, count: count,
      )
    } else {
      return lspActiveParameter(
        source: source, i: next, end: end, depth: depth,
        quoted: No, escaped: No,
        count: if (ch == "," && depth == 0) {
          produce match count + 1 { Ok(v) => v, Err(_) => count }
        } else {
          produce count
        },
      )
    }
  }
}

function lspSignatureActiveParameter(
  requested: Int,
  params: List<Param>,
): Int {
  return match list.length(of: params) {
    Err(_) => 0,
    Ok(0) => 0,
    Ok(count) => if (requested < count) {
      produce requested
    } else {
      produce match count - 1 { Ok(v) => v, Err(_) => 0 }
    },
  }
}

function lspFindSignature(name: String, decls: List<Decl>): Option<LspSignature> {
  return match decls {
    [] => None,
    [decl, ...rest] => match decl {
      DFunction(
        name: found,
        generics: _,
        params: params,
        ret: ret,
        body: _,
        exported: _,
        isAsync: _,
        span: _,
      ) => if (found == name) {
        produce Some(LspSignature(
          label: found + "(" + lspParams(params: params, acc: "", first: Yes)
            + "): " + fmt.formatType(ty: ret),
          params: params,
        ))
      } else {
        produce lspFindSignature(name: name, decls: rest)
      },
      _ => lspFindSignature(name: name, decls: rest),
    },
  }
}

function lspSignatureParametersJson(
  params: List<Param>,
  acc: String,
  first: Pred,
): String {
  return match params {
    [] => acc,
    [param, ...rest] => {
      let piece = "{\"label\":" + jsonStringLiteral(
        s: param.name + ": " + fmt.formatType(ty: param.ty),
      ) + "}"
      produce lspSignatureParametersJson(
        params: rest,
        acc: if (first == Yes) { produce piece } else { produce acc + "," + piece },
        first: No,
      )
    },
  }
}

function lspSkipSpaceBack(source: String, i: Int): Int {
  if (i <= 0) {
    return i
  } else {
    let at = match i - 1 { Ok(v) => v, Err(_) => 0 }
    let ch = util.charAt(s: source, i: at)
    if (ch == " " || ch == "\t" || ch == "\n") {
      return lspSkipSpaceBack(source: source, i: at)
    } else {
      return i
    }
  }
}

function lspCodeActionReply(json: String, state: LspState): String {
  let id = extractJsonId(json: json)
  let uri = extractJsonString(json: json, key: "uri")
  let source = lspSourceForJson(json: json, state: state)
  let start = lspSourceOffset(
    source: source,
    wantedLine: jsonIntPath(json: json, path: ["params", "range", "start", "line"]),
    wantedCharacter: jsonIntPath(
      json: json,
      path: ["params", "range", "start", "character"],
    ),
  )
  let end = lspSourceOffset(
    source: source,
    wantedLine: jsonIntPath(json: json, path: ["params", "range", "end", "line"]),
    wantedCharacter: jsonIntPath(
      json: json,
      path: ["params", "range", "end", "character"],
    ),
  )
  let actions = match lspAnalysisFor(state: state, uri: uri, source: source) {
    None => "",
    Some(analysis) => lspCodeActions(
      diags: analysis.diagnostics,
      uri: uri,
      source: source,
      requestStart: start,
      requestEnd: end,
      acc: "",
    ),
  }
  return "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":[" + actions + "]}"
}

function lspCodeActions(
  diags: List<Diagnostic>,
  uri: String,
  source: String,
  requestStart: Int,
  requestEnd: Int,
  acc: String,
): String {
  return match diags {
    [] => acc,
    [d, ...rest] => {
      let action = if (d.span.start <= requestEnd && requestStart <= d.span.end) {
        produce match d.hint {
          None => "",
          Some(hint) => match lspReplacementFromHint(hint: hint) {
            None => "",
            Some(replacement) => {
              let old = string.slice(of: source, from: d.span.start, to: d.span.end)
              produce if (old == "" || old == replacement
                || lspHasWhitespace(text: old, i: 0) == Yes) {
                produce ""
              } else {
                let range = lspRangeJson(
                  source: source,
                  start: d.span.start,
                  end: d.span.end,
                )
                let diagnostic = lspDiagnosticObjectJson(source: source, d: d)
                produce "{\"title\":" + jsonStringLiteral(
                  s: "Replace with `" + replacement + "` (" + d.code + ")",
                ) + ",\"kind\":\"quickfix\",\"diagnostics\":[" + diagnostic + "],"
                  + "\"isPreferred\":true,\"edit\":{\"changes\":{" + jsonStringLiteral(s: uri)
                  + ":[{\"range\":" + range + ",\"newText\":"
                  + jsonStringLiteral(s: replacement) + "}]}}}"
              }
            },
          },
        }
      } else {
        produce ""
      }
      let next = if (action == "") {
        produce acc
      } else if (acc == "") {
        produce action
      } else {
        produce acc + "," + action
      }
      produce lspCodeActions(
        diags: rest,
        uri: uri,
        source: source,
        requestStart: requestStart,
        requestEnd: requestEnd,
        acc: next,
      )
    },
  }
}

function lspReplacementFromHint(hint: String): Option<String> {
  let first = findStringOffset(s: hint, needle: "`", i: 0)
  if (first < 0) {
    return if (lspSimpleToken(text: hint) == Yes) { produce Some(hint) } else { produce None }
  } else {
    let from = match first + 1 { Ok(v) => v, Err(_) => string.length(of: hint) }
    let second = findStringOffset(s: hint, needle: "`", i: from)
    if (second < 0) {
      return None
    } else {
      let candidate = string.slice(of: hint, from: from, to: second)
      return if (lspSimpleToken(text: candidate) == Yes) {
        produce Some(candidate)
      } else {
        produce None
      }
    }
  }
}

function lspSimpleToken(text: String): Pred {
  let n = string.length(of: text)
  if (n == 0 || n > 64) { return No } else { return lspSimpleTokenGo(text: text, i: 0) }
}

function lspSimpleTokenGo(text: String, i: Int): Pred {
  if (i >= string.length(of: text)) {
    return Yes
  } else {
    let ch = util.charAt(s: text, i: i)
    let allowed = if (util.isIdentContinue(ch: ch) == Yes || ch == "." || ch == "("
      || ch == ")" || ch == ":" || ch == "<" || ch == ">" || ch == ","
      || ch == "|" || ch == "?" || ch == "!") { produce Yes } else { produce No }
    return if (allowed == No) {
      produce No
    } else {
      produce lspSimpleTokenGo(
        text: text,
        i: match i + 1 { Ok(v) => v, Err(_) => string.length(of: text) },
      )
    }
  }
}

function lspHasWhitespace(text: String, i: Int): Pred {
  if (i >= string.length(of: text)) {
    return No
  } else {
    let ch = util.charAt(s: text, i: i)
    return if (ch == " " || ch == "\t" || ch == "\n" || ch == "\u{D}") {
      produce Yes
    } else {
      produce lspHasWhitespace(
        text: text,
        i: match i + 1 { Ok(v) => v, Err(_) => string.length(of: text) },
      )
    }
  }
}

type SemanticState = SemanticState(
  data: String,
  previousLine: Int,
  previousStart: Int,
  first: Pred,
)

function lspSemanticTokensReply(json: String, state: LspState): String {
  let id = extractJsonId(json: json)
  let uri = extractJsonString(json: json, key: "uri")
  let source = lspSourceForJson(json: json, state: state)
  let module = match lspAnalysisFor(state: state, uri: uri, source: source) {
    None => None,
    Some(analysis) => analysis.module,
  }
  let scanned = lspSemanticScan(
    source: source,
    i: 0,
    module: module,
    st: SemanticState(data: "", previousLine: 0, previousStart: 0, first: Yes),
  )
  return "{\"jsonrpc\":\"2.0\",\"id\":" + id
    + ",\"result\":{\"data\":[" + scanned.data + "]}}"
}

function lspSemanticScan(
  source: String,
  i: Int,
  module: Option<Module>,
  st: SemanticState,
): SemanticState {
  let n = string.length(of: source)
  if (!(i < n)) {
    return st
  } else {
    let ch = util.charAt(s: source, i: i)
    let next = match i + 1 { Ok(v) => v, Err(_) => n }
    if (i == 0 && ch == "#" && next < n
      && util.charAt(s: source, i: next) == "!") {
      let end = lspSemanticLineEnd(source: source, i: next)
      return lspSemanticScan(
        source: source,
        i: end,
        module: module,
        st: lspSemanticAdd(source: source, start: i, end: end, kind: 8, st: st),
      )
    } else if (ch == "/" && next < n && util.charAt(s: source, i: next) == "/") {
      let end = lspSemanticLineEnd(source: source, i: next)
      return lspSemanticScan(
        source: source,
        i: end,
        module: module,
        st: lspSemanticAdd(source: source, start: i, end: end, kind: 8, st: st),
      )
    } else if (ch == "\"") {
      let end = lspSemanticQuotedEnd(source: source, i: next, quote: "\"")
      return lspSemanticScan(
        source: source,
        i: end,
        module: module,
        st: lspSemanticAdd(source: source, start: i, end: end, kind: 6, st: st),
      )
    } else if (ch == "`") {
      let end = lspSemanticQuotedEnd(source: source, i: next, quote: "`")
      return lspSemanticScan(
        source: source,
        i: end,
        module: module,
        st: lspSemanticAdd(source: source, start: i, end: end, kind: 6, st: st),
      )
    } else if (util.isDigit(ch: ch) == Yes) {
      let end = lspSemanticNumberEnd(source: source, i: next)
      return lspSemanticScan(
        source: source,
        i: end,
        module: module,
        st: lspSemanticAdd(source: source, start: i, end: end, kind: 7, st: st),
      )
    } else if (util.isIdentContinue(ch: ch) == Yes) {
      let end = lspWordEnd(source: source, i: i)
      let word = string.slice(of: source, from: i, to: end)
      let kind = lspSemanticWordKind(
        source: source,
        word: word,
        start: i,
        end: end,
        module: module,
      )
      return lspSemanticScan(
        source: source,
        i: end,
        module: module,
        st: lspSemanticAdd(source: source, start: i, end: end, kind: kind, st: st),
      )
    } else {
      return lspSemanticScan(source: source, i: next, module: module, st: st)
    }
  }
}

function lspSemanticLineEnd(source: String, i: Int): Int {
  if (i >= string.length(of: source) || util.charAt(s: source, i: i) == "\n") {
    return i
  } else {
    return lspSemanticLineEnd(
      source: source,
      i: match i + 1 { Ok(v) => v, Err(_) => string.length(of: source) },
    )
  }
}

function lspSemanticQuotedEnd(source: String, i: Int, quote: String): Int {
  let n = string.length(of: source)
  if (!(i < n)) {
    return i
  } else {
    let ch = util.charAt(s: source, i: i)
    let next = match i + 1 { Ok(v) => v, Err(_) => n }
    if (ch == quote) {
      return next
    } else if (ch == "\\" && next < n) {
      return lspSemanticQuotedEnd(
        source: source,
        i: match next + 1 { Ok(v) => v, Err(_) => n },
        quote: quote,
      )
    } else if (ch == "\n" && quote == "\"") {
      return i
    } else {
      return lspSemanticQuotedEnd(source: source, i: next, quote: quote)
    }
  }
}

function lspSemanticNumberEnd(source: String, i: Int): Int {
  let n = string.length(of: source)
  if (!(i < n)) {
    return i
  } else {
    let ch = util.charAt(s: source, i: i)
    if (util.isDigit(ch: ch) == Yes || util.isAlpha(ch: ch) == Yes
      || ch == "_" || ch == "." || ch == "+" || ch == "-") {
      return lspSemanticNumberEnd(
        source: source,
        i: match i + 1 { Ok(v) => v, Err(_) => n },
      )
    } else {
      return i
    }
  }
}

function lspSemanticWordKind(
  source: String,
  word: String,
  start: Int,
  end: Int,
  module: Option<Module>,
): Int {
  if (isLspKeyword(name: word) == Yes) {
    return 3
  } else {
    let before = lspPreviousNonspace(source: source, i: start)
    let after = lspNextNonspace(source: source, i: end)
    if (before == ".") {
      return 5
    } else if (after == ".") {
      return 10
    } else if (after == "(" && lspSemanticCtorNamed(name: word, module: module) == Yes) {
      return 9
    } else {
      return match lspSemanticKnownKind(name: word, module: module) {
        Some(kind) => kind,
        None => if (lspBuiltinCtor(name: word) == Yes) {
          produce 9
        } else if (util.isUpperIdent(name: word) == Yes) {
          produce 1
        } else if (after == "(") {
          produce 0
        } else {
          produce 2
        },
      }
    }
  }
}

function lspSemanticCtorNamed(name: String, module: Option<Module>): Pred {
  if (lspBuiltinCtor(name: name) == Yes) {
    return Yes
  } else {
    return match module {
      None => No,
      Some(parsed) => lspSemanticCtorInDecls(name: name, decls: parsed.decls),
    }
  }
}

function lspSemanticCtorInDecls(name: String, decls: List<Decl>): Pred {
  return match decls {
    [] => No,
    [decl, ...rest] => {
      let found = match decl {
        DType(name: _, linear: _, generics: _, ctors: ctors, exported: _, span: _) =>
          match lspCtorSemanticKind(name: name, ctors: ctors) {
            Some(9) => Yes,
            _ => No,
          },
        DTypeSubset(
          name: _, linear: _, generics: _, constructors: constructors, parent: _,
          exported: _, span: _,
        ) => lspStringMember(name: name, names: constructors),
        _ => No,
      }
      produce if (found == Yes) {
        produce Yes
      } else {
        produce lspSemanticCtorInDecls(name: name, decls: rest)
      }
    },
  }
}

function lspSemanticKnownKind(name: String, module: Option<Module>): Option<Int> {
  return match module {
    None => None,
    Some(parsed) => match lspImportedModulePath(base: name, imports: parsed.imports) {
      Some(_) => Some(10),
      None => lspSemanticDeclKind(name: name, decls: parsed.decls),
    },
  }
}

function lspSemanticDeclKind(name: String, decls: List<Decl>): Option<Int> {
  return match decls {
    [] => None,
    [decl, ...rest] => {
      let found = match decl {
        DFunction(
          name: functionName, generics: _, params: params, ret: _, body: _,
          exported: _, isAsync: _, span: _,
        ) => if (functionName == name) {
          produce Some(0)
        } else if (lspParamNamed(name: name, params: params) == Yes) {
          produce Some(4)
        } else {
          produce None
        },
        DLet(name: letName, linear: _, ty: _, value: _, exported: _, span: _) =>
          if (letName == name) { produce Some(2) } else { produce None },
        DTypeEquation(name: typeName, linear: _, generics: _, rhs: _, exported: _, span: _) =>
          if (typeName == name) { produce Some(1) } else { produce None },
        DTypeSubset(
          name: typeName, linear: _, generics: _, constructors: constructors, parent: _,
          exported: _, span: _,
        ) => if (typeName == name) {
          produce Some(1)
        } else if (lspStringMember(name: name, names: constructors) == Yes) {
          produce Some(9)
        } else {
          produce None
        },
        DType(name: typeName, linear: _, generics: _, ctors: ctors, exported: _, span: _) =>
          if (typeName == name) {
            produce Some(1)
          } else {
            produce lspCtorSemanticKind(name: name, ctors: ctors)
          },
        DExtern(path: _, fns: _, span: _) => None,
        DExternTarget(path: _, target: _, body: _, span: _) => None,
        DTest(name: _, body: _, span: _) => None,
        DLaw(name: lawName, params: params, claim: _, exported: _, span: _) => if (
          lawName == name
        ) {
          produce Some(0)
        } else if (lspParamNamed(name: name, params: params) == Yes) {
          produce Some(4)
        } else {
          produce None
        },
        DProof(target: _, params: params, body: _, span: _) => if (
          lspParamNamed(name: name, params: params) == Yes
        ) {
          produce Some(4)
        } else {
          produce None
        },
      }
      produce match found {
        Some(kind) => Some(kind),
        None => lspSemanticDeclKind(name: name, decls: rest),
      }
    },
  }
}

function lspParamNamed(name: String, params: List<Param>): Pred {
  return match params {
    [] => No,
    [param, ...rest] => if (param.name == name) {
      produce Yes
    } else {
      produce lspParamNamed(name: name, params: rest)
    },
  }
}

function lspStringMember(name: String, names: List<String>): Pred {
  return match names {
    [] => No,
    [item, ...rest] => if (item == name) {
      produce Yes
    } else {
      produce lspStringMember(name: name, names: rest)
    },
  }
}

function lspCtorSemanticKind(name: String, ctors: List<Ctor>): Option<Int> {
  return match ctors {
    [] => None,
    [ctor, ...rest] => {
      let found = match ctor {
        CtorNullary(name: ctorName) => if (ctorName == name) {
          produce Some(9)
        } else {
          produce None
        },
        CtorPayload(name: ctorName, ty: _) => if (ctorName == name) {
          produce Some(9)
        } else {
          produce None
        },
        CtorShape(name: ctorName, fields: fields) => if (ctorName == name) {
          produce Some(9)
        } else if (lspCtorFieldNamed(name: name, fields: fields) == Yes) {
          produce Some(5)
        } else {
          produce None
        },
      }
      produce match found {
        Some(kind) => Some(kind),
        None => lspCtorSemanticKind(name: name, ctors: rest),
      }
    },
  }
}

function lspCtorFieldNamed(name: String, fields: List<CtorField>): Pred {
  return match fields {
    [] => No,
    [field, ...rest] => if (field.name == name) {
      produce Yes
    } else {
      produce lspCtorFieldNamed(name: name, fields: rest)
    },
  }
}

function lspBuiltinCtor(name: String): Pred {
  if (name == "None" || name == "Some" || name == "Ok" || name == "Err"
    || name == "Yes" || name == "No" || name == "Less" || name == "Equal"
    || name == "Greater") { return Yes } else { return No }
}

function lspPreviousNonspace(source: String, i: Int): String {
  if (i <= 0) {
    return ""
  } else {
    let at = match i - 1 { Ok(v) => v, Err(_) => 0 }
    let ch = util.charAt(s: source, i: at)
    if (ch == " " || ch == "\t" || ch == "\n") {
      return lspPreviousNonspace(source: source, i: at)
    } else {
      return ch
    }
  }
}

function lspNextNonspace(source: String, i: Int): String {
  if (i >= string.length(of: source)) {
    return ""
  } else {
    let ch = util.charAt(s: source, i: i)
    if (ch == " " || ch == "\t" || ch == "\n") {
      return lspNextNonspace(
        source: source,
        i: match i + 1 { Ok(v) => v, Err(_) => string.length(of: source) },
      )
    } else {
      return ch
    }
  }
}

function lspSemanticAdd(
  source: String,
  start: Int,
  end: Int,
  kind: Int,
  st: SemanticState,
): SemanticState {
  let startPos = diag.lineCol(source: source, offset: start)
  let endPos = diag.lineCol(source: source, offset: end)
  let line = lspZeroBased(n: startPos.line)
  let startCharacter = string.utf16ColumnAtCodePointOffset(
    text: source,
    codePointOffset: start,
  )
  let endCharacter = string.utf16ColumnAtCodePointOffset(
    text: source,
    codePointOffset: end,
  )
  let length = if (startPos.line == endPos.line) {
    produce match endCharacter - startCharacter { Ok(v) => v, Err(_) => 0 }
  } else {
    produce 0
  }
  if (length <= 0) {
    return st
  } else {
    let deltaLine = match line - st.previousLine { Ok(v) => v, Err(_) => line }
    let deltaStart = if (st.first == Yes || deltaLine > 0) {
      produce startCharacter
    } else {
      produce match startCharacter - st.previousStart {
        Ok(v) => v,
        Err(_) => startCharacter,
      }
    }
    let piece = util.intToString(n: deltaLine) + ","
      + util.intToString(n: deltaStart) + "," + util.intToString(n: length)
      + "," + util.intToString(n: kind) + ",0"
    return SemanticState(
      data: if (st.data == "") { produce piece } else { produce st.data + "," + piece },
      previousLine: line,
      previousStart: startCharacter,
      first: No,
    )
  }
}

function lspDeclAtRequest(json: String, state: LspState): Option<LspDecl> {
  let uri = extractJsonString(json: json, key: "uri")
  let source = lspSourceForJson(json: json, state: state)
  let line = extractJsonInt(json: json, key: "line")
  let character = extractJsonInt(json: json, key: "character")
  let offset = lspSourceOffset(
    source: source,
    wantedLine: line,
    wantedCharacter: character,
  )
  let name = lspWordAt(source: source, offset: offset)
  if (name == "") {
    return None
  } else {
    return match lspAnalysisFor(state: state, uri: uri, source: source) {
      None => None,
      Some(checked) => match checked.module {
        None => None,
        Some(module) => match lspFindLocalDecl(
          decls: module.decls,
          name: name,
          offset: offset,
          source: source,
        ) {
          Some(local) => {
            let path = uriToPath(uri: uri)
            let inferred = check.inferredBindingTypeAt(
              module: module,
              functions: modules.importedFunctionsFor(
                imports: module.imports,
                fromPath: path,
                loaded: lspLoadedModules(
                  state: state,
                  skipPath: path,
                  acc: [],
                ),
              ),
              functionName: lspFunctionNameAt(source: source, offset: offset),
              bindingName: name,
              offset: offset,
            )
            produce Some(match inferred {
              Some(ty) => LspDecl(
                name: local.name,
                detail: local.name + ": " + ty,
                span: local.span,
              ),
              None => local,
            })
          },
          None => match lspFindDecl(name: name, decls: module.decls) {
            None => lspFindCtorDecl(
              name: name,
              decls: module.decls,
              source: source,
            ),
            Some(info) => {
              let path = uriToPath(uri: uri)
              let inferred = check.inferredModuleLetType(
                module: module,
                functions: modules.importedFunctionsFor(
                  imports: module.imports,
                  fromPath: path,
                  loaded: lspLoadedModules(
                    state: state,
                    skipPath: path,
                    acc: [],
                  ),
                ),
                bindingName: name,
              )
              produce Some(match inferred {
                Some(ty) => LspDecl(
                  name: info.name,
                  detail: info.name + ": " + ty,
                  span: lspTightenDecl(info: info, source: source).span,
                ),
                None => lspTightenDecl(info: info, source: source),
              })
            },
          },
        },
      },
    }
  }
}

function lspFindLocalDecl(
  decls: List<Decl>,
  name: String,
  offset: Int,
  source: String,
): Option<LspDecl> {
  let functionName = lspFunctionNameAt(source: source, offset: offset)
  return lspFindLocalDeclGo(
    decls: decls,
    name: name,
    offset: offset,
    source: source,
    functionName: functionName,
  )
}

function lspFindLocalDeclGo(
  decls: List<Decl>,
  name: String,
  offset: Int,
  source: String,
  functionName: String,
): Option<LspDecl> {
  return match decls {
    [] => None,
    [decl, ...rest] => {
      let found = match decl {
        DFunction(
          name: declaredFunction,
          generics: _,
          params: params,
          ret: _,
          body: body,
          exported: _,
          isAsync: _,
          span: _,
        ) => if (declaredFunction == functionName) {
          produce match lspFindParam(name: name, params: params, source: source) {
            Some(param) => Some(param),
            None => lspFindLocalExprs(
              items: body,
              name: name,
              offset: offset,
              source: source,
              found: None,
            ),
          }
        } else {
          produce None
        },
        DTest(name: _, body: body, span: span) => if (span.start <= offset
          && offset <= span.end) {
          produce lspFindLocalExprs(
            items: body,
            name: name,
            offset: offset,
            source: source,
            found: None,
          )
        } else {
          produce None
        },
        _ => None,
      }
      produce match found {
        Some(info) => Some(info),
        None => lspFindLocalDecl(
          decls: rest,
          name: name,
          offset: offset,
          source: source,
        ),
      }
    },
  }
}

function lspFunctionNameAt(source: String, offset: Int): String {
  let functions = collectWordSpans(source: source, name: "function", i: 0, acc: [])
  return match lspFunctionScope(
    source: source,
    offset: offset,
    functions: functions,
    best: None,
  ) {
    None => "",
    Some(scope) => lspFunctionNameForOpen(
      source: source,
      functions: functions,
      open: scope.start,
    ),
  }
}

function lspFunctionNameForOpen(
  source: String,
  functions: List<Span>,
  open: Int,
): String {
  return match functions {
    [] => "",
    [keyword, ...rest] => {
      let foundOpen = lspFindSyntaxChar(
        source: source,
        i: keyword.end,
        end: string.length(of: source),
        wanted: "{",
      )
      if (foundOpen == open) {
        let nameStart = lspSkipWhitespace(
          source: source,
          i: keyword.end,
          end: open,
        )
        let nameEnd = lspWordEnd(source: source, i: nameStart)
        produce string.slice(of: source, from: nameStart, to: nameEnd)
      } else {
        produce lspFunctionNameForOpen(source: source, functions: rest, open: open)
      }
    },
  }
}

function lspFindParam(
  name: String,
  params: List<Param>,
  source: String,
): Option<LspDecl> {
  return match params {
    [] => None,
    [param, ...rest] => if (param.name == name) {
      produce Some(LspDecl(
        name: name,
        detail: name + ": " + fmt.formatType(ty: param.ty),
        span: lspNameSpan(
          source: source,
          name: name,
          within: param.span,
        ),
      ))
    } else {
      produce lspFindParam(name: name, params: rest, source: source)
    },
  }
}

function lspFindLocalExprs(
  items: List<Expr>,
  name: String,
  offset: Int,
  source: String,
  found: Option<LspDecl>,
): Option<LspDecl> {
  return match items {
    [] => found,
    [item, ...rest] => {
      let next = match item {
        ELet(name: bound, linear: _, ty: ty, value: value, span: span) => if (bound == name
          && span.start <= offset) {
          produce Some(LspDecl(
            name: name,
            detail: name + ": " + match ty {
              Some(annotation) => fmt.formatType(ty: annotation),
              None => lspInferredExprType(expr: value),
            },
            span: lspNameSpan(source: source, name: name, within: span),
          ))
        } else {
          produce found
        },
        EBlock(items: nested, span: span) => if (span.start <= offset && offset <= span.end) {
          produce lspFindLocalExprs(
            items: nested,
            name: name,
            offset: offset,
            source: source,
            found: found,
          )
        } else {
          produce found
        },
        EIf(cond: _, thenItems: thenItems, elseItems: elseItems, span: span) =>
          if (span.start <= offset && offset <= span.end) {
            let inThen = lspFindLocalExprs(
              items: thenItems,
              name: name,
              offset: offset,
              source: source,
              found: found,
            )
            produce lspFindLocalExprs(
              items: elseItems,
              name: name,
              offset: offset,
              source: source,
              found: inThen,
            )
          } else {
            produce found
          },
        EMatch(scrut: _, pats: _, guards: _, bodies: bodies, span: span) =>
          if (span.start <= offset && offset <= span.end) {
            produce lspFindLocalExprs(
              items: bodies,
              name: name,
              offset: offset,
              source: source,
              found: found,
            )
          } else {
            produce found
          },
        ELambda(params: params, body: body, span: span) => if (span.start <= offset
          && offset <= span.end) {
          produce match lspFindParam(name: name, params: params, source: source) {
            Some(param) => Some(param),
            None => lspFindLocalExprs(
              items: [body],
              name: name,
              offset: offset,
              source: source,
              found: found,
            ),
          }
        } else {
          produce found
        },
        _ => found,
      }
      produce lspFindLocalExprs(
        items: rest,
        name: name,
        offset: offset,
        source: source,
        found: next,
      )
    },
  }
}

function lspInferredExprType(expr: Expr): String {
  return match expr {
    EInt(value: _, span: _) => "Int",
    EFloat(value: _, span: _) => "Float",
    EBool(value: _, span: _) => "Bool",
    EStr(value: _, span: _) => "String",
    EList(items: _, span: _) => "List<_>",
    _ => "_",
  }
}

function lspTightenDecl(info: LspDecl, source: String): LspDecl {
  return LspDecl(
    name: info.name,
    detail: info.detail,
    span: lspNameSpan(source: source, name: info.name, within: info.span),
  )
}

function lspNameSpan(source: String, name: String, within: Span): Span {
  let exact = lspFindNameWithin(
    source: source,
    name: name,
    i: within.start,
    end: within.end,
  )
  // Composite nodes retain the introducer token span in the compact
  // self-hosted AST. The binding/name is on that same declaration line.
  let found = if (exact >= 0) {
    produce exact
  } else {
    produce lspFindNameWithin(
      source: source,
      name: name,
      i: within.end,
      end: lspSemanticLineEnd(source: source, i: within.end),
    )
  }
  return if (found < 0) {
    produce within
  } else {
    produce diag.span(
      start: found,
      end: match found + string.length(of: name) { Ok(v) => v, Err(_) => within.end },
    )
  }
}

function lspFindNameWithin(source: String, name: String, i: Int, end: Int): Int {
  let width = string.length(of: name)
  let after = match i + width { Ok(v) => v, Err(_) => end }
  if (after > end || after > string.length(of: source)) {
    return -1
  } else if (string.slice(of: source, from: i, to: after) == name
    && (i == 0 || util.isIdentContinue(
      ch: util.charAt(s: source, i: match i - 1 { Ok(v) => v, Err(_) => 0 }),
    ) == No)
    && (after >= string.length(of: source)
      || util.isIdentContinue(ch: util.charAt(s: source, i: after)) == No)) {
    return i
  } else {
    return lspFindNameWithin(
      source: source,
      name: name,
      i: match i + 1 { Ok(v) => v, Err(_) => end },
      end: end,
    )
  }
}

function lspAnalysisFor(
  state: LspState,
  uri: String,
  source: String,
): Option<CheckReport> {
  return match lspStateAnalysis(state: state, uri: uri) {
    Some(analysis) => Some(analysis),
    None => if (source == "") {
      produce None
    } else {
      let path = uriToPath(uri: uri)
      produce Some(checkSource(
        path: if (path == "") { produce "buffer.uno" } else { produce path },
        source: source,
      ))
    },
  }
}

function lspSourceForJson(json: String, state: LspState): String {
  let text = extractJsonString(json: json, key: "text")
  if (string.length(of: text) > 0) {
    return text
  } else {
    let uri = extractJsonString(json: json, key: "uri")
    return match lspStateGet(state: state, uri: uri) {
      Some(openText) => openText,
      None => {
        let path = uriToPath(uri: uri)
        produce if (path == "") {
          produce ""
        } else {
          produce match hostFs.readText(file: path, maximumBytes: 16777216) {
            Ok(s) => s,
            Err(error) => {
              io.eprint(message: "error: LSP cannot read " + path + ": " + error.message)
              produce ""
            },
          }
        }
      },
    }
  }
}

function lspFindDecl(name: String, decls: List<Decl>): Option<LspDecl> {
  return match decls {
    [] => None,
    [decl, ...rest] => {
      let found = match decl {
        DFunction(
          name: declName,
          generics: generics,
          params: params,
          ret: ret,
          body: _,
          exported: exported,
          isAsync: isAsync,
          span: span,
        ) => if (declName == name) {
          produce Some(LspDecl(
            name: declName,
            detail: (if (exported) { produce "export " } else { produce "" })
              + (if (isAsync) { produce "async function " } else { produce "function " })
              + declName + lspGenerics(generics: generics)
              + "(" + lspParams(params: params, acc: "", first: Yes)
              + "): " + fmt.formatType(ty: ret),
            span: span,
          ))
        } else {
          produce None
        },
        DLet(name: declName, linear: _, ty: ty, value: _, exported: _, span: span) =>
          if (declName == name) {
            produce Some(LspDecl(
              name: declName,
              detail: "let " + declName + match ty {
                None => "",
                Some(t) => ": " + fmt.formatType(ty: t),
              },
              span: span,
            ))
          } else {
            produce None
          },
        DTypeEquation(name: declName, linear: _, generics: _, rhs: rhs, exported: _, span: span) =>
          if (declName == name) {
            produce Some(LspDecl(
              name: declName,
              detail: "type " + declName + " = " + fmt.formatType(ty: rhs),
              span: span,
            ))
          } else {
            produce None
          },
        DTypeSubset(
          name: declName,
      linear: false,
          generics: _,
          constructors: constructors,
          parent: parent,
          exported: _,
          span: span,
        ) => if (declName == name) {
          produce Some(LspDecl(
            name: declName,
            detail: "type " + declName + " = { "
              + util.join(parts: constructors, sep: ", ") + " } of " + parent,
            span: span,
          ))
        } else {
          produce None
        },
        DType(
          name: declName,
      linear: false,
          generics: generics,
          ctors: ctors,
          exported: exported,
          span: span,
        ) =>
          if (declName == name) {
            produce Some(LspDecl(
              name: declName,
              detail: (if (exported) { produce "export " } else { produce "" })
                + "type " + declName + lspGenerics(generics: generics)
                + " = " + lspCtorOverview(ctors: ctors, acc: "", first: Yes),
              span: span,
            ))
          } else {
            produce None
          },
        DTest(name: declName, body: _, span: span) => if (declName == name) {
          produce Some(LspDecl(name: declName, detail: "test \"" + declName + "\"", span: span))
        } else {
          produce None
        },
        DLaw(name: declName, params: params, claim: _, exported: exported, span: span) =>
          if (declName == name) {
            produce Some(LspDecl(
              name: declName,
              detail: (if (exported) { produce "export " } else { produce "" })
                + "law " + declName + "(" + lspParams(params: params, acc: "", first: Yes)
                + "): Bool",
              span: span,
            ))
          } else {
            produce None
          },
        DProof(target: _, params: _, body: _, span: _) => None,
        DExtern(path: _, fns: fns, span: _) => lspFindExternFn(
          name: name,
          fns: fns,
        ),
        DExternTarget(path: _, target: _, body: _, span: _) => None,
      }
      produce match found {
        Some(info) => Some(info),
        None => lspFindDecl(name: name, decls: rest),
      }
    },
  }
}

function lspFindExternFn(name: String, fns: List<ExternFn>): Option<LspDecl> {
  return match fns {
    [] => None,
    [fn, ...rest] => {
      let unoName = match fn.rename { Some(local) => local, None => fn.foreign }
      produce if (unoName == name) {
        produce Some(LspDecl(
          name: unoName,
          detail: "extern fn " + unoName + "(...): " + fmt.formatType(ty: fn.ret),
          span: fn.span,
        ))
      } else {
        produce lspFindExternFn(name: name, fns: rest)
      }
    },
  }
}

function lspFindCtorDecl(
  name: String,
  decls: List<Decl>,
  source: String,
): Option<LspDecl> {
  return match decls {
    [] => None,
    [decl, ...rest] => match decl {
      DType(name: typeName, linear: _, generics: _, ctors: ctors, exported: _, span: span) =>
        match lspFindCtor(
          name: name,
          typeName: typeName,
          ctors: ctors,
          source: source,
          typeSpan: span,
        ) {
          Some(info) => Some(info),
          None => lspFindCtorDecl(name: name, decls: rest, source: source),
        },
      _ => lspFindCtorDecl(name: name, decls: rest, source: source),
    },
  }
}

function lspFindExportDecl(
  name: String,
  decls: List<Decl>,
  source: String,
): Option<LspDecl> {
  return match decls {
    [] => None,
    [decl, ...rest] => {
      let exportedDecl = match decl {
        DFunction(
          name: _, generics: _, params: _, ret: _, body: _, exported: exported,
          isAsync: _, span: _,
        ) => exported,
        DLet(name: _, linear: _, ty: _, value: _, exported: exported, span: _) => exported,
        DTypeEquation(name: _, linear: _, generics: _, rhs: _, exported: exported, span: _) => exported,
        DTypeSubset(
          name: _, linear: _, generics: _, constructors: _, parent: _, exported: exported,
          span: _,
        ) => exported,
        DType(name: _, linear: _, generics: _, ctors: _, exported: exported, span: _) => exported,
        DExtern(path: _, fns: _, span: _) => true,
        DExternTarget(path: _, target: _, body: _, span: _) => false,
        DTest(name: _, body: _, span: _) => false,
        DLaw(name: _, params: _, claim: _, exported: exported, span: _) => exported,
        DProof(target: _, params: _, body: _, span: _) => false,
      }
      let found = if (exportedDecl) {
        produce match lspFindDecl(name: name, decls: [decl]) {
          Some(info) => Some(lspTightenDecl(info: info, source: source)),
          None => lspFindCtorDecl(name: name, decls: [decl], source: source),
        }
      } else {
        produce None
      }
      produce match found {
        Some(info) => Some(info),
        None => lspFindExportDecl(name: name, decls: rest, source: source),
      }
    },
  }
}

function lspFindCtor(
  name: String,
  typeName: String,
  ctors: List<Ctor>,
  source: String,
  typeSpan: Span,
): Option<LspDecl> {
  return match ctors {
    [] => None,
    [ctor, ...rest] => {
      let detail = match ctor {
        CtorNullary(name: found) => if (found == name) {
          produce Some(found)
        } else {
          produce None
        },
        CtorPayload(name: found, ty: ty) => if (found == name) {
          produce Some(found + "(" + fmt.formatType(ty: ty) + ")")
        } else {
          produce None
        },
        CtorShape(name: found, fields: fields) => if (found == name) {
          produce Some(found + "(" + lspCtorFields(fields: fields, acc: "", first: Yes) + ")")
        } else {
          produce None
        },
      }
      produce match detail {
        Some(shown) => Some(LspDecl(
          name: name,
          detail: "// constructor of " + typeName + "\n" + shown,
          span: lspNameSpan(source: source, name: name, within: typeSpan),
        )),
        None => lspFindCtor(
          name: name,
          typeName: typeName,
          ctors: rest,
          source: source,
          typeSpan: typeSpan,
        ),
      }
    },
  }
}

function lspCtorFields(fields: List<CtorField>, acc: String, first: Pred): String {
  return match fields {
    [] => acc,
    [field, ...rest] => {
      let visibility = if (field.isPrivate) { produce "private " } else { produce "" }
      let piece = visibility + field.name + ": " + fmt.formatType(ty: field.ty)
      produce lspCtorFields(
        fields: rest,
        acc: if (first == Yes) { produce piece } else { produce acc + ", " + piece },
        first: No,
      )
    },
  }
}

function lspGenerics(generics: List<String>): String {
  return match generics {
    [] => "",
    _ => "<" + util.join(parts: generics, sep: ", ") + ">",
  }
}

function lspCtorOverview(ctors: List<Ctor>, acc: String, first: Pred): String {
  return match ctors {
    [] => acc,
    [ctor, ...rest] => {
      let piece = match ctor {
        CtorNullary(name: name) => name,
        CtorPayload(name: name, ty: ty) => name + "(" + fmt.formatType(ty: ty) + ")",
        CtorShape(name: name, fields: fields) => name + "("
          + lspCtorFields(fields: fields, acc: "", first: Yes) + ")",
      }
      produce lspCtorOverview(
        ctors: rest,
        acc: if (first == Yes) { produce piece } else { produce acc + " | " + piece },
        first: No,
      )
    },
  }
}

function lspParams(params: List<Param>, acc: String, first: Pred): String {
  return match params {
    [] => acc,
    [param, ...rest] => {
      let piece = param.name + ": " + fmt.formatType(ty: param.ty)
      let next = match first { Yes => piece, No => acc + ", " + piece }
      produce lspParams(params: rest, acc: next, first: No)
    },
  }
}

function extractJsonInt(json: String, key: String): Int {
  return match jsonWire.parse(source: json) {
    Err(_) => 0,
    Ok(root) => match key {
      "line" => jsonIntAt(root: root, path: ["params", "position", "line"]),
      "character" => jsonIntAt(root: root, path: ["params", "position", "character"]),
      "version" => jsonIntAt(root: root, path: ["params", "textDocument", "version"]),
      _ => jsonIntAt(root: root, path: [key]),
    },
  }
}

function jsonIntPath(json: String, path: List<String>): Int {
  return match jsonWire.parse(source: json) {
    Err(_) => 0,
    Ok(root) => jsonIntAt(root: root, path: path),
  }
}

function jsonPredPath(json: String, path: List<String>): Pred {
  return match jsonWire.parse(source: json) {
    Err(_) => No,
    Ok(root) => match jsonAt(root: root, path: path) {
      None => No,
      Some(JsonBool(true)) => Yes,
      Some(_) => No,
    },
  }
}

function findStringOffset(s: String, needle: String, i: Int): Int {
  let n = string.length(of: s)
  let m = string.length(of: needle)
  let end = match i + m { Ok(v) => v, Err(_) => n }
  if (end > n) {
    return -1
  } else if (string.slice(of: s, from: i, to: end) == needle) {
    return i
  } else {
    return findStringOffset(
      s: s,
      needle: needle,
      i: match i + 1 { Ok(v) => v, Err(_) => n },
    )
  }
}

function parseDecimalAt(s: String, i: Int, value: Int, seen: Pred): Int {
  let ch = util.charAt(s: s, i: i)
  if (util.isDigit(ch: ch) == No) {
    return match seen { Yes => value, No => 0 }
  } else {
    let digit = if (ch == "0") { produce 0 } else if (ch == "1") {
      produce 1
    } else if (ch == "2") {
      produce 2
    } else if (ch == "3") {
      produce 3
    } else if (ch == "4") {
      produce 4
    } else if (ch == "5") {
      produce 5
    } else if (ch == "6") {
      produce 6
    } else if (ch == "7") {
      produce 7
    } else if (ch == "8") {
      produce 8
    } else {
      produce 9
    }
    let timesTen = match value * 10 { Ok(v) => v, Err(_) => value }
    let next = match timesTen + digit { Ok(v) => v, Err(_) => value }
    return parseDecimalAt(
      s: s,
      i: match i + 1 { Ok(v) => v, Err(_) => i },
      value: next,
      seen: Yes,
    )
  }
}

function lspSourceOffset(
  source: String,
  wantedLine: Int,
  wantedCharacter: Int,
): Int {
  return string.utf8OffsetAtUtf16Position(
    text: source,
    line: wantedLine,
    character: wantedCharacter,
  )
}

function lspWordAt(source: String, offset: Int): String {
  let n = string.length(of: source)
  let anchor = if (offset < n
    && util.isIdentContinue(ch: util.charAt(s: source, i: offset)) == Yes) {
    produce offset
  } else if (offset > 0) {
    let previous = match offset - 1 { Ok(v) => v, Err(_) => 0 }
    produce if (util.isIdentContinue(ch: util.charAt(s: source, i: previous)) == Yes) {
      produce previous
    } else {
      produce offset
    }
  } else {
    produce offset
  }
  if (!(anchor < n)
    || util.isIdentContinue(ch: util.charAt(s: source, i: anchor)) == No) {
    return ""
  } else {
    let start = lspWordStart(source: source, i: anchor)
    let end = lspWordEnd(source: source, i: anchor)
    return string.slice(of: source, from: start, to: end)
  }
}

function lspWordStart(source: String, i: Int): Int {
  if (!(i > 0)) {
    return 0
  } else {
    let previous = match i - 1 { Ok(v) => v, Err(_) => 0 }
    if (util.isIdentContinue(ch: util.charAt(s: source, i: previous)) == Yes) {
      return lspWordStart(source: source, i: previous)
    } else {
      return i
    }
  }
}

function lspWordEnd(source: String, i: Int): Int {
  let n = string.length(of: source)
  if (!(i < n)
    || util.isIdentContinue(ch: util.charAt(s: source, i: i)) == No) {
    return i
  } else {
    return lspWordEnd(
      source: source,
      i: match i + 1 { Ok(v) => v, Err(_) => n },
    )
  }
}

function isMethod(json: String, method: String): Pred {
  if (contains(s: json, sub: "\"method\":\"" + method + "\"") == Yes) {
    return Yes
  } else if (contains(s: json, sub: "\"method\": \"" + method + "\"") == Yes) {
    return Yes
  } else {
    return No
  }
}

/// Publish the analysis stored with this exact document version. didOpen and
/// didChange are the only writers, so all subsequent requests reuse the same
/// parsed module and diagnostic list until the next version arrives.
function lspPublish(uri: String, state: LspState): String {
  let text = match lspStateGet(state: state, uri: uri) { None => "", Some(s) => s }
  let diagsJson = match lspStateAnalysis(state: state, uri: uri) {
    None => "[]",
    Some(rep) => if (match rep.diagnostics { [] => false, _ => true }) {
      produce lspDiagnosticsJson(source: text, diags: rep.diagnostics, acc: "")
    } else if (rep.report == "") {
      produce "[]"
    } else {
      produce "[{\"range\":{\"start\":{\"line\":0,\"character\":0},"
        + "\"end\":{\"line\":0,\"character\":1}},"
        + "\"severity\":1,\"source\":\"uno\","
        + "\"message\":" + jsonStringLiteral(s: rep.report) + "}]"
    },
  }
  let useUri = if (uri == "") {
    produce "file://"
  } else {
    produce uri
  }
  let version = match lspStateVersion(state: state, uri: uri) {
    None => "",
    Some(n) => ",\"version\":" + util.intToString(n: n),
  }
  return "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\","
    + "\"params\":{\"uri\":" + jsonStringLiteral(s: useUri)
    + version + ",\"diagnostics\":" + diagsJson + "}}"
}

function lspPublishWithProof(
  uri: String,
  state: LspState,
  config: LspProofConfig,
  analysis: LspProofAnalysis,
): String {
  let text = match lspStateGet(state: state, uri: uri) { None => "", Some(s) => s }
  let report = lspStateAnalysis(state: state, uri: uri)
  let ordinaryDiagnostics = match report {
    None => [],
    Some(value) => value.diagnostics,
  }
  let path = lspCanonicalDocumentPath(uri: uri)
  let diagnostics = appendProofDiagnostics(
    feedback: analysis,
    path: path,
    config: config,
    state: state,
    onto: ordinaryDiagnostics,
  )
  let diagsJson = match diagnostics {
    [_, ..._] => lspDiagnosticsJson(source: text, diags: diagnostics, acc: ""),
    [] => match report {
      None => "[]",
      Some(value) => if (value.report == "") {
        produce "[]"
      } else {
        produce "[{\"range\":{\"start\":{\"line\":0,\"character\":0},"
          + "\"end\":{\"line\":0,\"character\":1}},"
          + "\"severity\":1,\"source\":\"uno\","
          + "\"message\":" + jsonStringLiteral(s: value.report) + "}]"
      },
    },
  }
  let useUri = if (uri == "") { produce "file://" } else { produce uri }
  let version = match lspStateVersion(state: state, uri: uri) {
    None => "",
    Some(n) => ",\"version\":" + util.intToString(n: n),
  }
  return "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\","
    + "\"params\":{\"uri\":" + jsonStringLiteral(s: useUri)
    + version + ",\"diagnostics\":" + diagsJson + "}}"
}

function appendProofDiagnostics(
  feedback: LspProofAnalysis,
  path: Option<String>,
  config: LspProofConfig,
  state: LspState,
  onto: List<Diagnostic>,
): List<Diagnostic> {
  return match feedback {
    ProofUnavailable(diagnostics) => match path {
      None => onto,
      Some(documentPath) => appendUnavailableProofDiagnostics(
        diagnostics: diagnostics,
        path: documentPath,
        workspaceAnchor: lspProofUnavailableAnchor(config: config, state: state),
        onto: onto,
      ),
    },
    ProofChecked(report) => match path {
      None => onto,
      Some(documentPath) => appendCheckedProofDiagnostics(
        feedback: report.feedback,
        path: documentPath,
        onto: onto,
      ),
    },
  }
}

function lspProofUnavailableAnchor(config: LspProofConfig, state: LspState): Option<String> {
  if (lspPathIsOpen(state: state, path: config.proofRoot) == Yes) {
    return Some(config.proofRoot)
  } else if (lspPathIsOpen(state: state, path: config.lawRoot) == Yes) {
    return Some(config.lawRoot)
  } else if (lspPathIsOpen(state: state, path: config.entryRoot) == Yes) {
    return Some(config.entryRoot)
  } else {
    return lspFirstOpenDocumentPath(state: state)
  }
}

function lspFirstOpenDocumentPath(state: LspState): Option<String> {
  return match state {
    LspEmpty => None,
    LspDocument(uri: uri, text: _, version: _, analysis: _, rest: rest) =>
      match lspCanonicalDocumentPath(uri: uri) {
        Some(path) => Some(path),
        None => lspFirstOpenDocumentPath(state: rest),
      },
  }
}

function lspPathIsOpen(state: LspState, path: String): Pred {
  return match state {
    LspEmpty => No,
    LspDocument(uri: uri, text: _, version: _, analysis: _, rest: rest) => if (
      lspCanonicalDocumentPath(uri: uri) == Some(path)
    ) {
      produce Yes
    } else {
      produce lspPathIsOpen(state: rest, path: path)
    },
  }
}

function appendUnavailableProofDiagnostics(
  diagnostics: List<LspProofGraphDiagnostic>,
  path: String,
  workspaceAnchor: Option<String>,
  onto: List<Diagnostic>,
): List<Diagnostic> {
  return match diagnostics {
    [] => onto,
    [item, ...rest] => appendUnavailableProofDiagnostics(
      diagnostics: rest,
      path: path,
      workspaceAnchor: workspaceAnchor,
      onto: if (item.path == path) {
        produce list.prepend(
          item: diag.error(code: "E_PROVE_GRAPH", span: diag.span(start: 0, end: 1), message: item.message),
          onto: onto,
        )
      } else if (workspaceAnchor == Some(path)) {
        produce list.prepend(
          item: diag.error(
            code: "E_PROVE_GRAPH",
            span: diag.span(start: 0, end: 1),
            message: "workspace proof graph unavailable (failure in `" + item.path + "`): "
              + item.message,
          ),
          onto: onto,
        )
      } else {
        produce onto
      },
    ),
  }
}

function appendCheckedProofDiagnostics(
  feedback: List<ProofFeedback>,
  path: String,
  onto: List<Diagnostic>,
): List<Diagnostic> {
  return match feedback {
    [] => onto,
    [item, ...rest] => appendCheckedProofDiagnostics(
      feedback: rest,
      path: path,
      onto: match item {
        ProofGoal(sourcePath: _, span: _, lawPath: _, lawName: _, hypotheses: _, expected: _) => onto,
        ProofFailure(
          sourcePath: sourcePath,
          span: span,
          lawPath: lawPath,
          lawName: lawName,
          hypotheses: hypotheses,
          diagnostic: diagnostic,
          expected: expected,
          established: established,
        ) => if (sourcePath == path) {
          produce list.prepend(
            item: diag.error(
              code: diagnostic.code,
              span: span,
              message: lspProofFailureMessage(
                lawPath: lawPath,
                lawName: lawName,
                hypotheses: hypotheses,
                diagnostic: diagnostic,
                expected: expected,
                established: established,
              ),
            ),
            onto: onto,
          )
        } else {
          produce onto
        },
      },
    ),
  }
}

function lspProofFailureMessage(
  lawPath: String,
  lawName: String,
  hypotheses: List<ProofBindingFeedback>,
  diagnostic: ProofDiagnostic,
  expected: Option<ProofEqualityFeedback>,
  established: Option<ProofEqualityFeedback>,
): String {
  let lawLabel = if (lawName == "") { produce lawPath } else { produce lawPath + "#" + lawName }
  let hypothesesText = lspProofHypothesesText(hypotheses: hypotheses, acc: "")
  let expectedText = match expected {
    None => "",
    Some(equality) => "\nexpected: " + equality.left + " == " + equality.right,
  }
  let establishedText = match established {
    None => "",
    Some(equality) => "\nestablished: " + equality.left + " == " + equality.right,
  }
  return "proof of `" + lawLabel + "`: " + diagnostic.message
    + (if (hypothesesText == "") { produce "" } else { produce "\nhypotheses: " + hypothesesText })
    + expectedText + establishedText
}

function lspProofHypothesesText(
  hypotheses: List<ProofBindingFeedback>,
  acc: String,
): String {
  return match hypotheses {
    [] => acc,
    [hypothesis, ...rest] => lspProofHypothesesText(
      hypotheses: rest,
      acc: if (acc == "") {
        produce hypothesis.name + ": " + hypothesis.typeText + " = " + hypothesis.termText
      } else {
        produce acc + ", " + hypothesis.name + ": " + hypothesis.typeText + " = " + hypothesis.termText
      },
    ),
  }
}

function lspCanonicalDocumentPath(uri: String): Option<String> {
  let path = uriToPath(uri: uri)
  let sourcePath = if (path == "") {
    produce "buffer.uno"
  } else {
    produce path
  }
  return match modules.canonicalRootPath(path: sourcePath) {
    Ok(normalized) => Some(normalized),
    Err(error) => {
      io.eprint(message: "uno lsp: cannot normalize document path `" + sourcePath + "`: " + error.message)
      produce None
    },
  }
}

function lspPublishWorkspaceWithProof(
  state: LspState,
  workspace: LspState,
  skipUri: String,
  config: LspProofConfig,
  analysis: LspProofAnalysis,
  acc: String,
): String {
  return match state {
    LspEmpty => acc,
    LspDocument(uri: uri, text: _, version: _, analysis: _, rest: rest) =>
      lspPublishWorkspaceWithProof(
        state: rest,
        workspace: workspace,
        skipUri: skipUri,
        config: config,
        analysis: analysis,
        acc: if (uri == skipUri) {
          produce acc
        } else {
          produce acc + frame(body: lspPublishWithProof(
            uri: uri,
            state: workspace,
            config: config,
            analysis: analysis,
          ))
        },
      ),
  }
}

function lspPublishWorkspace(state: LspState, skipUri: String, acc: String): String {
  return match state {
    LspEmpty => acc,
    LspDocument(
      uri: uri,
      text: _,
      version: _,
      analysis: _,
      rest: rest,
    ) => lspPublishWorkspace(
      state: rest,
      skipUri: skipUri,
      acc: if (uri == skipUri) {
        produce acc
      } else {
        produce acc + frame(body: lspPublish(uri: uri, state: state))
      },
    ),
  }
}

function lspClearedDiagnostics(uri: String): String {
  let useUri = if (uri == "") { produce "file://" } else { produce uri }
  return "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\","
    + "\"params\":{\"uri\":" + jsonStringLiteral(s: useUri)
    + ",\"diagnostics\":[]}}"
}

function lspDiagnosticsJson(
  source: String,
  diags: List<Diagnostic>,
  acc: String,
): String {
  return match diags {
    [] => "[" + acc + "]",
    [d, ...rest] => {
      let piece = lspDiagnosticObjectJson(source: source, d: d)
      let next = if (acc == "") { produce piece } else { produce acc + "," + piece }
      produce lspDiagnosticsJson(source: source, diags: rest, acc: next)
    },
  }
}

function lspDiagnosticObjectJson(source: String, d: Diagnostic): String {
  let message = match d.hint {
    None => d.message,
    Some(h) => d.message + "\nhelp: " + h,
  }
  return "{\"range\":" + lspRangeJson(
    source: source,
    start: d.span.start,
    end: d.span.end,
  ) + ",\"severity\":1,\"code\":" + jsonStringLiteral(s: d.code)
    + ",\"source\":\"uno\",\"message\":" + jsonStringLiteral(s: message)
    + ",\"data\":{\"hint\":" + match d.hint {
      None => "null",
      Some(h) => jsonStringLiteral(s: h),
    } + "}}"
}

function lspZeroBased(n: Int): Int {
  return match n - 1 {
    Ok(v) => if (v < 0) { produce 0 } else { produce v },
    Err(_) => 0,
  }
}

function lspFormatReply(json: String, state: LspState): String {
  let id = extractJsonId(json: json)
  let source = lspSourceForJson(json: json, state: state)
  if (string.length(of: source) == 0) {
    return "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":[]}"
  } else {
    let formatted = formatSource(source: source)
    if (formatted == source) {
      return "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":[]}"
    } else {
      return "{\"jsonrpc\":\"2.0\",\"id\":" + id
        + ",\"result\":[{\"range\":{\"start\":{\"line\":0,\"character\":0},"
        + "\"end\":{\"line\":999999,\"character\":0}},\"newText\":"
        + jsonStringLiteral(s: formatted) + "}]}"
    }
  }
}

function jsonStringLiteral(s: String): String {
  return "\"" + escapeJson(s: s, acc: "") + "\""
}

function escapeJson(s: String, acc: String): String {
  let n = string.length(of: s)
  if (n == 0) {
    return acc
  } else {
    let ch = util.charAt(s: s, i: 0)
    let more = string.slice(of: s, from: 1, to: n)
    let piece = if (ch == "\\") {
      produce "\\\\"
    } else if (ch == "\"") {
      produce "\\\""
    } else if (ch == "\n") {
      produce "\\n"
    } else if (ch == "\t") {
      produce "\\t"
    } else {
      produce ch
    }
    return escapeJson(s: more, acc: acc + piece)
  }
}

/// Extract the LSP fields used by the server from one structurally parsed
/// message. The Uno JSON parser scans UTF-8 bytes and decodes strings through
/// the bounded text builder in linear time.
function extractJsonString(json: String, key: String): String {
  return match jsonWire.parse(source: json) {
    Err(_) => "",
    Ok(root) => if (key == "method") {
      produce jsonStringAt(root: root, path: ["method"])
    } else if (key == "uri") {
      produce jsonStringAt(root: root, path: ["params", "textDocument", "uri"])
    } else if (key == "newName") {
      produce jsonStringAt(root: root, path: ["params", "newName"])
    } else if (key == "text") {
      let opened = jsonStringAt(root: root, path: ["params", "textDocument", "text"])
      produce if (opened != "") {
        produce opened
      } else {
        produce jsonLastChangeText(root: root)
      }
    } else {
      produce jsonStringAt(root: root, path: [key])
    },
  }
}

function jsonAt(root: Value, path: List<String>): Option<Value> {
  return match path {
    [] => Some(root),
    [key, ...rest] => match root {
      JsonObject(fields) => match dict.get(dict: fields, key: key) {
        None => None,
        Some(value) => jsonAt(root: value, path: rest),
      },
      _ => None,
    },
  }
}

function jsonStringAt(root: Value, path: List<String>): String {
  return match jsonAt(root: root, path: path) {
    None => "",
    Some(JsonString(text)) => text,
    Some(_) => "",
  }
}

function jsonIntAt(root: Value, path: List<String>): Int {
  return match jsonAt(root: root, path: path) {
    None => 0,
    Some(JsonInt(number)) => number,
    Some(_) => 0,
  }
}

function jsonLastChangeText(root: Value): String {
  return match jsonAt(root: root, path: ["params", "contentChanges"]) {
    None => "",
    Some(JsonArray(changes)) => match list.last(of: changes) {
        None => "",
        Some(change) => jsonStringAt(root: change, path: ["text"]),
    },
    Some(_) => "",
  }
}

function jsonLastChangeHasRange(root: Value): Pred {
  return match jsonAt(root: root, path: ["params", "contentChanges"]) {
    None => No,
    Some(JsonArray(changes)) => match list.last(of: changes) {
        None => No,
        Some(change) => match jsonAt(root: change, path: ["range"]) {
          None => No,
          Some(_) => Yes,
        },
    },
    Some(_) => No,
  }
}

function lspLogMessage(severity: Int, message: String): String {
  return "{\"jsonrpc\":\"2.0\",\"method\":\"window/logMessage\",\"params\":{"
    + "\"type\":" + util.intToString(n: severity)
    + ",\"message\":" + jsonStringLiteral(s: message) + "}}"
}

/// Preserve numeric or string JSON-RPC ids exactly. Empty means notification.
function extractJsonId(json: String): String {
  return match jsonWire.parse(source: json) {
    Err(_) => "",
    Ok(root) => jsonId(root: root),
  }
}

function jsonId(root: Value): String {
  return match jsonAt(root: root, path: ["id"]) {
    None => "",
    Some(id) => match jsonWire.stringify(value: id) {
      Ok(text) => text,
      Err(_) => "",
    },
  }
}

function uriToPath(uri: String): String {
  let encoded = if (util.startsWith(s: uri, prefix: "file://") == Yes) {
    produce string.slice(of: uri, from: 7, to: string.length(of: uri))
  } else {
    produce uri
  }
  return match urlPercent.percentDecode(input: encoded) {
    Ok(decoded) => decoded,
    Err(_) => encoded,
  }
}

function lspInitializeBody(id: String): String {
  return "{\"jsonrpc\":\"2.0\",\"id\":" + id
    + ",\"result\":{\"capabilities\":{"
    + "\"positionEncoding\":\"utf-16\","
    + "\"textDocumentSync\":{\"openClose\":true,\"change\":1},"
    + "\"documentFormattingProvider\":true,"
    + "\"hoverProvider\":true,"
    + "\"definitionProvider\":true,"
    + "\"documentSymbolProvider\":true,"
    + "\"documentHighlightProvider\":true,"
    + "\"completionProvider\":{\"triggerCharacters\":[\".\"],\"resolveProvider\":false},"
    + "\"signatureHelpProvider\":{\"triggerCharacters\":[\"(\",\",\"],\"retriggerCharacters\":[\",\"]},"
    + "\"referencesProvider\":true,"
    + "\"renameProvider\":{\"prepareProvider\":true},"
    + "\"codeActionProvider\":{\"codeActionKinds\":[\"quickfix\"]},"
    + "\"semanticTokensProvider\":{\"legend\":{\"tokenTypes\":["
    + "\"function\",\"type\",\"variable\",\"keyword\",\"parameter\","
    + "\"property\",\"string\",\"number\",\"comment\",\"constant\","
    + "\"variable.special\"],\"tokenModifiers\":[]},\"full\":true,\"range\":false}"
    + "},\"serverInfo\":{\"name\":\"uno\",\"version\":\"0.1.0\"}}}"
}

function frame(body: String): String {
  let n = string.utf8ByteLength(of: body)
  return "Content-Length: " + util.intToString(n: n) + "\u{D}\n\u{D}\n" + body
}

function contains(s: String, sub: String): Pred {
  return containsGo(s: s, sub: sub, i: 0)
}

function containsGo(s: String, sub: String, i: Int): Pred {
  let n = string.length(of: s)
  let m = string.length(of: sub)
  if (m > n) {
    return No
  } else {
    let max = match n - m {
      Ok(v) => v,
      Err(_) => 0,
    }
    if (i > max) {
      return No
    } else {
      let end = match i + m {
        Ok(v) => v,
        Err(_) => n,
      }
      if (string.slice(of: s, from: i, to: end) == sub) {
        return Yes
      } else {
        return containsGo(s: s, sub: sub, i: match i + 1 {
          Ok(v) => v,
          Err(_) => i,
        })
      }
    }
  }
}

export function lspInitializeReply(seed: Int): String {
  let id = if (seed == 0) { produce "1" } else { produce util.intToString(n: seed) }
  return frame(body: lspInitializeBody(id: id))
}
