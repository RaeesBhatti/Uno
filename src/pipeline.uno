// Pipeline: multi-module load → check → fmt / emit (self-hosted compiler).

import "uno:list"
import { Keep, Drop } from "uno:core"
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
import "posix:clock" as hostClock
import "posix:process"
import {
  type Argument,
  type ExitStatus, type Environment, type WorkingDirectory, type RunInput, type Capture,
  BoundedCleanupFailed,
  Capture,
  Command,
  Completed,
  CompletedWithCleanupErrors,
  Exited,
  InheritEnvironment,
  InheritWorkingDirectory,
  LimitExceeded,
  LimitExceededWithCleanupErrors,
  RunClosedInput,
  RunRequest,
  Signaled,
} from "posix:process"
import { Present, Missing } from "posix:fs"
import { type SystemError } from "posix:system"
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
import "file:./fmt_trivia.uno" as fmtTrivia
import "file:./defect.uno" as defect
import "file:./emit_js.uno" as emitJs
import "file:./web_manifest.uno" as webManifest
import { type Prepared, type ExternFile } from "file:./web_manifest.uno"
import "file:./emit_llvm.uno" as emitLlvm
import {
  type ModularUnitBuild,
  type ModularBuildPlan,
  type SigTable,
  ModularBuildPlan,
} from "file:./emit_llvm.uno"
import "file:./target.uno" as nativeTarget
import { type Target } from "file:./target.uno"
import "file:./modules.uno" as modules
import {
  type LoadedModule,
  type ModuleMerkleKey,
  LoadedModule,
  SourceImplementation,
  CanonicalRuntime,
  OptimizedWebRuntime,
  type SourceOverlay,
  SourceOverlay,
  type ImportEdge,
} from "file:./modules.uno"
import "file:./ast.uno" as ast
import {
  type Module,
  type Decl,
  type Expr,
  type MatchArm,
  MatchArm,
  type TypeExpr,
  type Param,
  type Import,
  type ImportItem,
  type Ctor,
  type CtorField,
  type ExternType,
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
  ExternDeclarations,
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
  type TemplateInterpolation,
  type NamedValue,
  type DictionaryEntry,
  type LabeledValue,
  LabeledValue,
  ETry,
  ELetPattern,
  EReturn,
  EProduce,
  ETernary,
  ECall,
  EVar,
  ETemplate,
  EBinary,
  EUnary,
  EExternBorrowAtBytes,
  ERecord,
  EDict,
  EField,
  EOptionalField,
  EIndex,
  EPipe,
  EAwait,
  EInspect,
  Exported,
  Linear,
  Internal,
} from "file:./ast.uno"

type LlvmUnit = LlvmUnit(directory: String, index: Int)

type LlvmCompileJob = LlvmCompileJob(clang: String, unit: LlvmUnit, target: Target, profile: NativeProfile)

type LlvmCompileOutcome =
  | LlvmCompiled
  | LlvmCompileRejected(unitFile: String, report: String)

type LlvmBackendCapacityError = LlvmBackendCapacityError(code: Int)

type LlvmCompileCommandError = LlvmCompileCommandError(message: String)

/// One clang run that turns `input` into the object file `object`, which may
/// already exist and be in use by another build.
type ObjectCompileJob = ObjectCompileJob(
  clang: String,
  flags: List<String>,
  input: String,
  object: String,
  /// The LLVM verifier to run on IR input first. An object is only published
  /// after its IR passed.
  verifier: Option<String>,
  /// A module object's metadata. It is published after the object, and an
  /// object without it is a miss.
  metadata: Option<ObjectMetadata>,
)

type ObjectMetadata = ObjectMetadata(path: String, text: String)

/// Compiler-private finite batch. This is the same bounded synchronous runtime
/// used by module checking; only the job and outcome types differ.
type ModuleEmitJob = ModuleEmitJob(
  irFile: String,
  unit: ModularUnitBuild,
  preamble: String,
  otherDeclares: String,
  globalSigs: SigTable,
  entryPath: String,
  useParallelDecls: Pred,
)

extern "rt:compiler/module_check" {
  function availableProcessors as compilerAvailableProcessors(unused: Int): Result<Int, Int>
  function run as runCompilerBatch(
    jobs: List<LlvmCompileJob>,
    operation: (job: LlvmCompileJob) => LlvmCompileOutcome,
    lanes: Int,
  ): Result<List<LlvmCompileOutcome>, Int>
  function run as runModuleEmitBatch(
    jobs: List<ModuleEmitJob>,
    operation: (job: ModuleEmitJob) => LlvmCompileOutcome,
    lanes: Int,
  ): Result<List<LlvmCompileOutcome>, Int>
  function run as runObjectCompileBatch(
    jobs: List<ObjectCompileJob>,
    operation: (job: ObjectCompileJob) => LlvmCompileOutcome,
    lanes: Int,
  ): Result<List<LlvmCompileOutcome>, Int>
  function fastHash as pipelineFastHash(text: String): String
  function fileStamp as pipelineFileStamp(path: String): String
  function ensureDir as pipelineEnsureDir(path: String): Int
  function writeFileAtomic as pipelineWriteFileAtomic(path: String, contents: String): Int
  function removePath as pipelineRemovePath(path: String): Int
}

extern "<stdio.h>" for posix {
  type "int" as HostStatus(value: Int)
  function "rename" as hostRename(from: *String, to: *String): HostStatus
}

extern "<unistd.h>" for posix {
  type "pid_t" as HostProcessId(value: Int)
  function "getpid" as hostProcessId(): HostProcessId
}

extern "<errno.h>" for posix {
  variable "errno" as hostErrno: HostStatus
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
  /// Standard-library modules this analysis parsed. The language server
  /// reuses them for later edits in the session; CLI checks leave it empty.
  library: List<LoadedModule>,
)

/// Closed build-target set. Target strings are decoded once at the CLI edge.
export type BuildTarget = Posix | Web

/// Native code-generation profile, chosen explicitly at the CLI. `release` is
/// the optimized output used by fixed points, releases, benchmarks and
/// stack-sensitive tests; `fast` skips LLVM optimization for iteration and
/// tooling. Every native build records its profile in `uno-native.json`.
export type NativeProfile = | NativeRelease | NativeFast

/// What `uno build` produces. A web build has no native profile.
export type BuildArtifact = | WebArtifact | NativeArtifact(profile: NativeProfile)

export function nativeProfileName(profile: NativeProfile): String {
  return match profile { NativeRelease => "release", NativeFast => "fast" }
}

/// Decode a CLI profile spelling. Unknown spellings are rejected, never defaulted.
export function parseNativeProfile(value: String): Option<NativeProfile> {
  return if (value == "release") {
    produce Some(NativeRelease)
  } else if (value == "fast") {
    produce Some(NativeFast)
  } else {
    produce None
  }
}

function nativeOptimizationFlag(profile: NativeProfile): String {
  return match profile { NativeRelease => "-O2", NativeFast => "-O0" }
}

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
      library: [],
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
        library: [],
      )
    } else {
      let placement = check.proofFileDiagnostics(path: path, module: parsed.module)
      if (match placement { [] => false, _ => true }) {
        return CheckReport(
          report: diag.renderAll(path: path, source: source, diags: placement),
          tokenCount: n,
          module: Some(parsed.module),
          diagnostics: placement,
          library: [],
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
          library: [],
        )
      } else {
        return CheckReport(
          report: "",
          tokenCount: n,
          module: Some(parsed.module),
          diagnostics: [],
          library: [],
        )
      }
    }
  }
}

/// Check entry path and all `file:` dependencies.
export function checkPath(path: String): Result<CheckReport, SystemError> {
  let root = try loadedRoot(path: path)
  let graph = modules.loadGraphWithOverlays(entryPath: root.path, overlays: [root])
  return match graph.diagnostics {
    [_, ..._] => Ok(CheckReport(report: util.join(parts: graph.diagnostics, sep: "\n"), tokenCount: 0, module: None, diagnostics: [], library: [])),
    [] => Ok(CheckReport(report: "", tokenCount: 0, module: match lastModule(mods: graph.modules) { None => None, Some(entry) => Some(entry.module) }, diagnostics: [], library: [])),
  }
}

/// Root I/O is a typed error; its exact source snapshot owns the subsequent graph.
function loadedRoot(path: String): Result<SourceOverlay, SystemError> {
  let normalized = try modules.canonicalRootPath(path: path)
  let source = try hostFs.readText(file: normalized, maximumBytes: 16777216)
  return Ok(SourceOverlay(path: normalized, source: source))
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

export type FormatError = FormatError(diagnostics: List<Diagnostic>)

/// Formatted text plus the idiom warnings found in the same syntax tree.
export type Formatted = Formatted(text: String, tryWarnings: List<Span>)

/// Formatting requires a complete syntax tree. Rejected source is never rewritten.
export function formatSource(source: String): Result<Formatted, FormatError> {
  let lexed = lexer.lex(source: source)
  return match lexed.diagnostics {
    [_, ..._] => Err(FormatError(diagnostics: lexed.diagnostics)),
    [] => {
      let parsed = parser.parse(tokens: lexed.tokens)
      produce match parsed.diagnostics {
        [_, ..._] => Err(FormatError(diagnostics: parsed.diagnostics)),
        [] => {
          let input = splitFormatShebang(source: source)
          // Multi-line named imports and anonymous record types are not yet
          // represented in the formatter AST: keep that source text. Otherwise
          // the AST layout receives the source's comments and literal
          // spellings; a comment that cannot keep its anchor keeps the source.
          let body = if (util.contains(s: input.body, needle: "import {\n") == Yes
            || util.contains(s: input.body, needle: " = {\n") == Yes) {
            produce fmtTrivia.canonicalEnd(source: input.body, text: input.body)
          } else {
            produce match fmtTrivia.restore(source: input.body, formatted: fmt.formatModule(module: parsed.module)) {
              Some(text) => text,
              None => fmtTrivia.canonicalEnd(source: input.body, text: input.body),
            }
          }
          produce Ok(Formatted(text: input.shebang + body, tryWarnings: tryBindingWarnings(decls: parsed.module.decls, acc: [])))
        },
      }
    },
  }
}

/// Spec §7.2: `try` terminates a binding. A `try` nested inside another
/// expression (for example `Ok(try step())`) is a formatter warning; a `try`
/// that is a `let` value, a block statement, or a `return`/`produce` operand
/// is the idiom.
function tryBindingWarnings(decls: List<Decl>, acc: List<Span>): List<Span> {
  return match decls {
    [] => acc,
    [decl, ...rest] => tryBindingWarnings(decls: rest, acc: match decl {
      DFunction(name: _, generics: _, params: _, ret: _, body: body, exported: _, isAsync: _, span: _) => tryItemsWarnings(items: body, acc: acc),
      DLet(name: _, linear: _, ty: _, value: value, exported: _, span: _) => tryExprWarnings(e: value, terminal: Yes, acc: acc),
      DTest(name: _, body: body, span: _) => tryItemsWarnings(items: body, acc: acc),
      _ => acc,
    }),
  }
}

function tryItemsWarnings(items: List<Expr>, acc: List<Span>): List<Span> {
  return match items {
    [] => acc,
    [item, ...rest] => tryItemsWarnings(items: rest, acc: tryExprWarnings(e: item, terminal: Yes, acc: acc)),
  }
}

function tryExprsWarnings(items: List<Expr>, acc: List<Span>): List<Span> {
  return match items {
    [] => acc,
    [item, ...rest] => tryExprsWarnings(items: rest, acc: tryExprWarnings(e: item, terminal: No, acc: acc)),
  }
}

function tryArmsWarnings(arms: List<MatchArm>, acc: List<Span>): List<Span> {
  return match arms {
    [] => acc,
    [arm, ...rest] => tryArmsWarnings(arms: rest, acc: tryExprWarnings(
      e: arm.body,
      terminal: No,
      acc: match arm.guard { None => acc, Some(guard) => tryExprWarnings(e: guard, terminal: No, acc: acc) },
    )),
  }
}

function tryExprWarnings(e: Expr, terminal: Pred, acc: List<Span>): List<Span> {
  return match e {
    ETry(inner: inner, span: span) => tryExprWarnings(e: inner, terminal: No, acc: if (terminal == Yes) {
      produce acc
    } else {
      produce list.append(item: span, onto: acc)
    }),
    ELet(name: _, linear: _, ty: _, value: value, span: _) => tryExprWarnings(e: value, terminal: Yes, acc: acc),
    ELetPattern(pat: _, value: value, span: _) => tryExprWarnings(e: value, terminal: Yes, acc: acc),
    EReturn(inner: inner, span: _) => tryExprWarnings(e: inner, terminal: Yes, acc: acc),
    EProduce(inner: inner, span: _) => tryExprWarnings(e: inner, terminal: Yes, acc: acc),
    EBlock(items: items, span: _) => tryItemsWarnings(items: items, acc: acc),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => tryItemsWarnings(
      items: elseItems,
      acc: tryItemsWarnings(items: thenItems, acc: tryExprWarnings(e: cond, terminal: No, acc: acc)),
    ),
    EMatch(scrut: scrut, arms: arms, span: _) => tryArmsWarnings(arms: arms, acc: tryExprWarnings(e: scrut, terminal: No, acc: acc)),
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) => tryExprsWarnings(items: [cond, thenExpr, elseExpr], acc: acc),
    ECall(callee: callee, args: args, span: _) => tryExprsWarnings(
      items: list.map(over: args, transform: (argument: LabeledValue<Expr>) => argument.value),
      acc: tryExprWarnings(e: callee, terminal: No, acc: acc),
    ),
    ETemplate(tag: tag, head: _, interpolations: interpolations, span: _) => tryExprsWarnings(
      items: list.map(over: interpolations, transform: (interpolation: TemplateInterpolation) => interpolation.value),
      acc: match tag { None => acc, Some(callee) => tryExprWarnings(e: callee, terminal: No, acc: acc) },
    ),
    EBinary(op: _, left: left, right: right, span: _) => tryExprsWarnings(items: [left, right], acc: acc),
    EUnary(op: _, operand: operand, span: _) => tryExprWarnings(e: operand, terminal: No, acc: acc),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => tryExprsWarnings(items: [storage, offset], acc: acc),
    ELambda(params: _, body: body, span: _) => tryExprWarnings(e: body, terminal: No, acc: acc),
    EList(items: items, span: _) => tryExprsWarnings(items: items, acc: acc),
    ERecord(fields: fields, span: _) => tryExprsWarnings(items: list.map(over: fields, transform: (field: NamedValue<Expr>) => field.value), acc: acc),
    EDict(entries: entries, span: _) => tryDictWarnings(entries: entries, acc: acc),
    EField(base: base, name: _, span: _) => tryExprWarnings(e: base, terminal: No, acc: acc),
    EOptionalField(base: base, name: _, span: _) => tryExprWarnings(e: base, terminal: No, acc: acc),
    EIndex(base: base, index: index, span: _) => tryExprsWarnings(items: [base, index], acc: acc),
    EPipe(op: _, subject: subject, stage: stage, span: _) => tryExprsWarnings(items: [subject, stage], acc: acc),
    EAwait(inner: inner, span: _) => tryExprWarnings(e: inner, terminal: No, acc: acc),
    EInspect(inner: inner, span: _) => tryExprWarnings(e: inner, terminal: No, acc: acc),
    _ => acc,
  }
}

function tryDictWarnings(entries: List<DictionaryEntry>, acc: List<Span>): List<Span> {
  return match entries {
    [] => acc,
    [entry, ...rest] => tryDictWarnings(entries: rest, acc: tryExprsWarnings(items: [entry.key, entry.value], acc: acc)),
  }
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

/// A build that stopped after reporting its diagnostics; `exitCode` is the
/// CLI status (1 for rejected source, 2 for tool or I/O failures).
export type BuildFailure = BuildFailure(exitCode: Int)

/// Build entry + file: deps → web ESM or POSIX executable (LLVM IR + clang).
/// Build is check-before-emit: invalid programs must never produce artifacts.
export function buildPath(path: String, outDir: String, artifact: BuildArtifact): Int {
  return match artifact {
    WebArtifact => match loadBuildGraph(path: path, target: Web) {
      Err(failure) => failure.exitCode,
      Ok(graph) => emitWebGraph(mods: graph.modules, outDir: outDir, entryPath: graph.entryPath),
    },
    NativeArtifact(profile) => match prepareNativeForProfile(path: path, outDir: outDir, profile: profile) {
      Err(failure) => failure.exitCode,
      Ok(prepared) => {
        let linked = linkNative(prepared: prepared, profile: profile)
        produce if (linked != 0) { produce linked } else {
          produce match hostFs.writeText(file: prepared.outDir + "/uno-native.json", contents: nativeManifest(prepared: prepared, profile: profile)) {
            Err(error) => {
              io.eprint(message: "error: write native build manifest: " + error.message)
              produce 2
            },
            Ok(_) => {
              io.print(message: prepared.binFile + ": POSIX binary (" + nativeProfileName(profile: profile) + ")")
              io.print(message: "build: posix (llvm) → " + prepared.outDir)
              produce 0
            },
          }
        }
      },
    },
  }
}

/// The manifest names the profile that produced the binary so a fast build
/// can never be mistaken for a release artifact.
function nativeManifest(prepared: PreparedNative, profile: NativeProfile): String {
  return "{\"format\":\"uno-native-v1\",\"binary\":" + jsonStringLiteral(s: prepared.stem)
    + ",\"profile\":\"" + nativeProfileName(profile: profile)
    + "\",\"optimization\":\"" + nativeOptimizationFlag(profile: profile)
    + "\",\"target\":" + jsonStringLiteral(s: nativeTarget.triple(of: prepared.target))
    + ",\"units\":" + int.toString(of: prepared.unitCount) + "}\n"
}

type BuildGraph = BuildGraph(entryPath: String, modules: List<LoadedModule>)

function entryDeclaresMain(mods: List<LoadedModule>, entryPath: String): Pred {
  return match mods {
    [] => No,
    [loaded, ...rest] => if (loaded.path == entryPath) {
      produce declaresMain(decls: loaded.module.decls)
    } else {
      produce entryDeclaresMain(mods: rest, entryPath: entryPath)
    },
  }
}

function declaresMain(decls: List<Decl>): Pred {
  return match decls {
    [] => No,
    [DFunction(name: "main", generics: _, params: _, ret: _, body: _, exported: _, isAsync: _, span: _), ..._] => Yes,
    [_, ...rest] => declaresMain(decls: rest),
  }
}

function loadBuildGraph(path: String, target: BuildTarget): Result<BuildGraph, BuildFailure> {
  let root = try match loadedRoot(path: path) {
    Err(error) => {
      io.eprint(message: "uno build: cannot read source root `" + path + "`: " + error.message)
      produce Err(BuildFailure(exitCode: 2))
    },
    Ok(value) => Ok(value),
  }
  return loadOverlayBuildGraph(entryPath: root.path, overlays: [root], target: target)
}

/// Every module named by `overlays` is read from its overlay, never from disk.
function loadOverlayBuildGraph(entryPath: String, overlays: List<SourceOverlay>, target: BuildTarget): Result<BuildGraph, BuildFailure> {
  let graph = match target {
    Posix => modules.loadGraphForPosixEmitCheckedWithOverlays(entryPath: entryPath, overlays: overlays),
    Web => modules.loadGraphForEmitCheckedWithOverlays(entryPath: entryPath, overlays: overlays),
  }
  return match graph.diagnostics {
    [_, ..._] => { io.eprint(message: util.join(parts: graph.diagnostics, sep: "\n"))
      produce Err(BuildFailure(exitCode: 1))
    },
    [] => match graph.modules {
      [] => { io.eprint(message: "error: checked graph contains no source modules for " + entryPath)
        produce Err(BuildFailure(exitCode: 2))
      },
      [_, ..._] => if (targetGraphHasForbiddenImport(mods: graph.modules, target: target) == Yes) {
        produce match target {
          Posix => { io.eprint(message: "error: posix target cannot import web: modules")
            produce Err(BuildFailure(exitCode: 1))
          },
          Web => { io.eprint(message: "error: web target cannot import posix: modules")
            produce Err(BuildFailure(exitCode: 1))
          },
        }
      } else {
        produce Ok(BuildGraph(entryPath: entryPath, modules: graph.modules))
      },
    },
  }
}

/// A checked, emitted and verified native program whose IR and adapter C are
/// on disk in `outDir`, ready for a profile-specific clang link.
export type PreparedNative = PreparedNative(
  private toolchain: LlvmToolchain,
  private target: Target,
  private stem: String,
  private outDir: String,
  private llFile: String,
  private externCFile: String,
  private binFile: String,
  private unitCount: Int,
  private sourceSnapshots: List<SourceOverlay>,
  /// Present when every module is already compiled to its own object.
  private modular: Option<ModularObjects>,
)

/// `temporary` objects belong to this build alone and are removed once linked.
/// `linkCacheDir` holds ThinLTO's optimized native code across links, when this
/// user can write there.
type ModularObjects = ModularObjects(files: List<String>, temporary: List<String>, linkCacheDir: Option<String>)

/// Everything other than file contents that determines a native link: the
/// exact tools, target, partitioning, and clang arguments. `sources` are the
/// emitted files whose bytes also determine the binary; `dependencyArguments`
/// make clang list the headers the adapter C includes.
export type NativeBuildInputs = NativeBuildInputs(
  clang: String,
  opt: String,
  triple: String,
  units: Int,
  directory: String,
  binary: String,
  sources: List<String>,
  linkArguments: List<String>,
  dependencyArguments: List<String>,
)

export function nativeBuildInputs(prepared: PreparedNative, profile: NativeProfile): NativeBuildInputs {
  let link = match prepared.modular {
    // Object paths carry their cache keys, so they identify every module.
    Some(objects) => clangModularLinkArgs(clang: prepared.toolchain.clang, selectedTarget: prepared.target, objects: objects, binFile: prepared.binFile, profile: profile),
    None => if (prepared.unitCount < 2) {
      produce clangLinkArgs(clang: prepared.toolchain.clang, llFile: prepared.llFile, externCFile: prepared.externCFile, binFile: prepared.binFile, selectedTarget: prepared.target, profile: profile)
    } else {
      produce prependStrings(
        values: clangCompileUnitArgs(clang: prepared.toolchain.clang, unit: LlvmUnit(directory: prepared.binFile + ".objects", index: 0), selectedTarget: prepared.target, profile: profile),
        onto: clangObjectLinkArgs(clang: prepared.toolchain.clang, selectedTarget: prepared.target, units: llvmUnitIdentities(directory: prepared.binFile + ".objects", count: prepared.unitCount, index: 0, reversed: []), externCFile: prepared.externCFile, binFile: prepared.binFile, profile: profile),
      )
    },
  }
  return NativeBuildInputs(
    clang: prepared.toolchain.clang,
    opt: prepared.toolchain.opt,
    triple: nativeTarget.triple(of: prepared.target),
    units: prepared.unitCount,
    directory: prepared.outDir,
    binary: prepared.binFile,
    sources: [prepared.llFile, prepared.externCFile],
    linkArguments: link,
    dependencyArguments: [
      "-M", "-MT", "uno-native-dependencies",
      "-DUNO_OFFSET_LIST_VIEWS=1",
      "-target", nativeTarget.triple(of: prepared.target),
      "-I", ".",
      prepared.externCFile,
    ],
  )
}

/// Load, check, emit and verify a native program into `outDir`.
function timingNowMs(): Int {
  return match env.get(name: "UNO_TIMING") {
    Ok(Some("1")) => match hostClock.monotonicMilliseconds(unused: 0) {
      Ok(ms) => ms,
      Err(_) => 0,
    },
    _ => 0,
  }
}

function timingReport(label: String, startedMs: Int): void {
  return match env.get(name: "UNO_TIMING") {
    Ok(Some("1")) => {
      let ended = match hostClock.monotonicMilliseconds(unused: 0) {
        Ok(ms) => ms,
        Err(_) => startedMs,
      }
      let elapsed = match ended - startedMs { Ok(v) => v, Err(_) => 0 }
      io.eprint(message: "[uno:timing] " + label + "=" + util.intToString(n: elapsed) + "ms")
      produce void
    },
    _ => void,
  }
}

function shouldVerifyNativeIr(profile: NativeProfile): Pred {
  return match env.get(name: "UNO_VERIFY_IR") {
    Ok(Some("1")) => Yes,
    _ => match profile {
      NativeRelease => Yes,
      NativeFast => No,
    },
  }
}

export function prepareNative(path: String, outDir: String): Result<PreparedNative, BuildFailure> {
  return prepareNativeWithProfile(path: path, outDir: outDir, verifyIr: Yes, profile: NativeRelease)
}

export function prepareNativeForProfile(path: String, outDir: String, profile: NativeProfile): Result<PreparedNative, BuildFailure> {
  return prepareNativeWithProfile(path: path, outDir: outDir, verifyIr: shouldVerifyNativeIr(profile: profile), profile: profile)
}

/// Whether this build compiles one cached object per module. A release build
/// needs ThinLTO for that: without it the linker cannot inline across modules,
/// and the program would run slower than one compiled whole.
function shouldUseModularBuild(clang: String, selectedTarget: Target, profile: NativeProfile, verifyIr: Pred): Pred {
  let supported = match profile {
    NativeRelease => match releaseLtoArgs(clang: clang, selectedTarget: selectedTarget, profile: profile) {
      [] => No,
      _ => Yes,
    },
    // Cached fast objects were compiled from IR that nothing verified.
    NativeFast => if (verifyIr == Yes) { produce No } else { produce Yes },
  }
  return if (supported == No) { produce No } else {
    produce match env.get(name: "UNO_NO_MOD_CACHE") {
      Ok(Some("1")) => No,
      _ => Yes,
    }
  }
}

/// Inherited variables that can change which clang runs, or what it generates
/// from unchanged input. Include paths are absent: they only select headers,
/// whose text is part of the adapter object's key.
export let codegenVariables: List<String> = [
  "HOME", "XDG_CONFIG_HOME", "CLANG_CONFIG_FILE_USER_DIR", "CLANG_CONFIG_FILE_SYSTEM_DIR",
  "CLANG_NO_DEFAULT_CONFIG", "CCC_ADD_ARGS", "CCC_OVERRIDE_OPTIONS",
  "SDKROOT", "MACOSX_DEPLOYMENT_TARGET", "IPHONEOS_DEPLOYMENT_TARGET",
  "DEVELOPER_DIR", "COMPILER_PATH", "GCC_EXEC_PREFIX", "LD_PRELOAD", "DYLD_INSERT_LIBRARIES",
  "LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH", "DYLD_FALLBACK_LIBRARY_PATH",
]

export function compilationEnvironment(names: List<String>): Result<String, SystemError> {
  return match names {
    [] => Ok(""),
    [name, ...rest] => {
      let value = try env.get(name: name)
      produce Ok(name + "=" + inspect(value) + "\n" + try compilationEnvironment(names: rest))
    },
  }
}

/// Whether a cached object exists and has content. A crash can leave a renamed
/// but never written file behind.
function cachedObjectUsable(path: String): Pred {
  // A stamp is device:inode:size:seconds:nanoseconds, or empty without a file.
  return match string.split(of: pipelineFileStamp(path: path), separator: ":") {
    [_, _, size, ..._] => if (size == "0") { produce No } else { produce Yes },
    _ => No,
  }
}

/// Metadata as stored: the text followed by its hash, so that truncated or
/// altered metadata is a miss.
function sealedMetadata(text: String): String {
  return text + "; " + pipelineFastHash(text: text) + "\n"
}

function openMetadata(contents: String): Option<String> {
  // "; ", 32 hash characters and a newline.
  let sealBytes = 35
  let end = match string.length(of: contents) - sealBytes { Ok(v) => v, Err(_) => -1 }
  if (end < 0) {
    return None
  }
  let text = string.slice(of: contents, from: 0, to: end)
  return if (sealedMetadata(text: text) == contents) { produce Some(text) } else { produce None }
}

type ModDeclEntry = ModDeclEntry(path: String, declares: String)

type ModCacheScan = ModCacheScan(
  objPaths: List<String>,
  cachedSigs: List<String>,
  cachedDecls: List<ModDeclEntry>,
  missedMods: List<LoadedModule>,
  manifestLines: String,
)

function scanModuleObjectCache(
  mods: List<LoadedModule>,
  merkleKeys: List<ModuleMerkleKey>,
  objDir: String,
  objPaths: List<String>,
  cachedSigs: List<String>,
  cachedDecls: List<ModDeclEntry>,
  missedMods: List<LoadedModule>,
  manifestLines: String,
): ModCacheScan {
  return match mods {
    [] => ModCacheScan(
      objPaths: list.reverse(of: objPaths),
      cachedSigs: list.reverse(of: cachedSigs),
      cachedDecls: list.reverse(of: cachedDecls),
      missedMods: list.reverse(of: missedMods),
      manifestLines: manifestLines,
    ),
    [m, ...rest] => if (emitLlvm.nativeOwnsModule(module: m) == No) {
      produce scanModuleObjectCache(
        mods: rest, merkleKeys: merkleKeys, objDir: objDir,
        objPaths: objPaths, cachedSigs: cachedSigs, cachedDecls: cachedDecls,
        missedMods: missedMods, manifestLines: manifestLines,
      )
    } else {
      let mKey = modules.lookupMerkleKey(keys: merkleKeys, path: m.path)
      let stem = moduleObjectStem(directory: objDir, merkleKeys: merkleKeys, path: m.path)
      let objPath = stem + ".o"
      let metaPath = stem + ".meta"
      let nextManifest = manifestLines + "; mod " + mKey + " " + m.path + "\n"
      let loadedMeta = if (cachedObjectUsable(path: objPath) == Yes) {
        produce match hostFs.readText(file: metaPath, maximumBytes: 16777216) {
          Ok(txt) => openMetadata(contents: txt),
          Err(_) => None,
        }
      } else { produce None }
      produce match loadedMeta {
        Some(metaText) => scanModuleObjectCache(
          mods: rest, merkleKeys: merkleKeys, objDir: objDir,
          objPaths: list.prepend(item: objPath, onto: objPaths),
          cachedSigs: list.prepend(item: emitLlvm.extractSigsFromMeta(meta: metaText), onto: cachedSigs),
          cachedDecls: list.prepend(
            item: ModDeclEntry(path: m.path, declares: emitLlvm.extractDeclaresFromMeta(meta: metaText)),
            onto: cachedDecls,
          ),
          missedMods: missedMods,
          manifestLines: nextManifest,
        ),
        None => scanModuleObjectCache(
          mods: rest, merkleKeys: merkleKeys, objDir: objDir,
          objPaths: list.prepend(item: objPath, onto: objPaths),
          cachedSigs: cachedSigs,
          cachedDecls: cachedDecls,
          missedMods: list.prepend(item: m, onto: missedMods),
          manifestLines: nextManifest,
        ),
      }
    },
  }
}

function appendMissedDecls(units: List<ModularUnitBuild>, acc: List<ModDeclEntry>): List<ModDeclEntry> {
  return match units {
    [] => acc,
    [u, ...rest] => appendMissedDecls(
      units: rest,
      acc: list.prepend(
        item: ModDeclEntry(path: emitLlvm.modularUnitPath(unit: u), declares: emitLlvm.modularUnitDeclares(unit: u)),
        onto: acc,
      ),
    ),
  }
}

function joinOtherModuleDeclares(allDecls: List<ModDeclEntry>, skipPath: String, acc: String): String {
  return match allDecls {
    [] => acc,
    [entry, ...rest] => joinOtherModuleDeclares(
      allDecls: rest,
      skipPath: skipPath,
      acc: if (entry.path == skipPath || entry.declares == "") {
        produce acc
      } else {
        produce acc + entry.declares
      },
    ),
  }
}

function runObjectCompileJob(job: ObjectCompileJob): LlvmCompileOutcome {
  let verified = match job.verifier {
    None => 0,
    Some(opt) => verifyLlvmFile(llFile: job.input, opt: opt),
  }
  if (verified != 0) {
    return LlvmCompileRejected(unitFile: job.input, report: "LLVM verification failed with code " + int.toString(of: verified))
  }
  // clang removes its output when it fails, so it never writes to the shared
  // name: another build may be linking a valid object there.
  let staged = job.object + ".tmp." + int.toString(of: hostProcessId().value) + "." + pipelineFastHash(text: job.input) + ".o"
  let compiled = compileStagedObject(job: job, staged: staged)
  match compiled {
    LlvmCompiled => void,
    LlvmCompileRejected(unitFile: _, report: _) => match pipelineRemovePath(path: staged) { 0 => void, _ => void },
  }
  return compiled
}

function compileStagedObject(job: ObjectCompileJob, staged: String): LlvmCompileOutcome {
  return match runCompilerCommand(
    cmd: job.clang,
    args: prependStrings(values: job.flags, onto: ["-c", "-o", staged, job.input]),
    timeoutMilliseconds: 300000,
    stdoutBytes: 4194304,
    stderrBytes: 4194304,
    environment: InheritEnvironment,
    workingDirectory: InheritWorkingDirectory,
    input: RunClosedInput,
  ) {
    Err(error) => LlvmCompileRejected(unitFile: job.input, report: "clang spawn failed: " + error.message),
    Ok(Capture(status, stdout, stderr)) => {
      let exitCode = compilerProcessExitCode(status: status)
      produce if (exitCode == 0) {
        let object = job.object
        let renamed = hostRename(from: *staged, to: *object).value
        let code = hostErrno.value
        produce if (renamed == 0) {
          produce publishObjectMetadata(job: job)
        } else {
          produce LlvmCompileRejected(unitFile: job.input, report: "publish object failed with code " + int.toString(of: code))
        }
      } else {
        produce LlvmCompileRejected(
          unitFile: job.input,
          report: "clang exit " + int.toString(of: exitCode) + llvmCompileOutput(stdout: stdout, stderr: stderr),
        )
      }
    },
  }
}

function publishObjectMetadata(job: ObjectCompileJob): LlvmCompileOutcome {
  return match job.metadata {
    None => LlvmCompiled,
    Some(metadata) => {
      let published = pipelineWriteFileAtomic(path: metadata.path, contents: sealedMetadata(text: metadata.text))
      produce if (published == 0) {
        produce LlvmCompiled
      } else {
        produce LlvmCompileRejected(unitFile: job.input, report: "publish meta failed with code " + int.toString(of: published))
      }
    },
  }
}

/// Add the module-level facts that the emitter leaves out because one
/// whole-program file does not need them. `text` is a unit's IR or just its
/// preamble: large modules are not copied again.
///
/// ThinLTO identifies a private symbol by its name and its module's source
/// name, which defaults to the IR file path. That path is different in every
/// build and can repeat for different modules, so name the module instead.
/// `PIE Level` says the code ends up in an executable. Without it LLVM
/// assumes a shared library and computes the address of every thread-local.
function separateUnitText(text: String, name: String): String {
  return "source_filename = \"uno-" + pipelineFastHash(text: name) + "\"\n" + text
    + "\n!llvm.module.flags = !{!0}\n!0 = !{i32 7, !\"PIE Level\", i32 2}\n"
}

function runModuleEmitJob(job: ModuleEmitJob): LlvmCompileOutcome {
  let ir = emitLlvm.emitPreparedModularUnitIr(
    unit: job.unit,
    preamble: separateUnitText(text: job.preamble, name: emitLlvm.modularUnitPath(unit: job.unit)),
    otherDeclares: job.otherDeclares,
    globalSigs: job.globalSigs,
    entryPath: job.entryPath,
    useParallelDecls: job.useParallelDecls,
  )
  return match defect.reasonIn(output: ir) {
    Some(reason) => LlvmCompileRejected(unitFile: job.irFile, report: "internal compiler error: " + reason),
    None => {
      let wrote = pipelineWriteFileAtomic(path: job.irFile, contents: ir)
      produce if (wrote == 0) {
        produce LlvmCompiled
      } else {
        produce LlvmCompileRejected(unitFile: job.irFile, report: "write IR failed with code " + int.toString(of: wrote))
      }
    },
  }
}

function runModuleEmitJobsSequential(jobs: List<ModuleEmitJob>, acc: List<LlvmCompileOutcome>): List<LlvmCompileOutcome> {
  return match jobs {
    [] => list.reverse(of: acc),
    [j, ...rest] => runModuleEmitJobsSequential(
      jobs: rest,
      acc: list.prepend(item: runModuleEmitJob(job: j), onto: acc),
    ),
  }
}

/// What every missed module of one build shares.
type ModuleEmitContext = ModuleEmitContext(
  graph: BuildGraph,
  merkleKeys: List<ModuleMerkleKey>,
  objDir: String,
  workDir: String,
  clang: String,
  target: Target,
  profile: NativeProfile,
  verifier: Option<String>,
  preamble: String,
  processors: Int,
)

/// Signatures and declarations of every module known so far, and the pending
/// compile of each emitted one, later modules first.
type EmittedModules = EmittedModules(
  sigs: List<String>,
  decls: List<ModDeclEntry>,
  compiles: List<ObjectCompileJob>,
  failed: Pred,
)

/// Source bytes lowered and emitted at once. Lowered modules and their IR are
/// many times larger than the source, and a graph the size of this compiler
/// would exceed the default heap limit in one group. Most programs fit in one.
let moduleGroupBytes: Int = 1048576

type ModuleGroup = ModuleGroup(members: List<LoadedModule>, rest: List<LoadedModule>)

function takeModuleGroup(pending: List<LoadedModule>, size: Int, taken: List<LoadedModule>): ModuleGroup {
  return match pending {
    [] => ModuleGroup(members: list.reverse(of: taken), rest: []),
    [next, ...rest] => {
      let total = match size + string.utf8ByteLength(of: next.source) { Ok(v) => v, Err(_) => moduleGroupBytes }
      let full = match taken { [] => No, _ => if (total > moduleGroupBytes) { produce Yes } else { produce No } }
      produce if (full == Yes) {
        produce ModuleGroup(members: list.reverse(of: taken), rest: pending)
      } else {
        produce takeModuleGroup(pending: rest, size: total, taken: list.prepend(item: next, onto: taken))
      }
    },
  }
}

/// Emit missed modules group by group. The graph lists dependencies first, so
/// a group only needs the signatures of cached modules and earlier groups.
function emitMissedModules(pending: List<LoadedModule>, context: ModuleEmitContext, done: EmittedModules): EmittedModules {
  let finished = match pending { [] => Yes, _ => done.failed }
  if (finished == Yes) {
    return done
  }
  let ModuleGroup(members, rest) = takeModuleGroup(pending: pending, size: 0, taken: [])
  return emitMissedModules(pending: rest, context: context, done: emitModuleGroup(members: members, context: context, done: done))
}

function emitModuleGroup(members: List<LoadedModule>, context: ModuleEmitContext, done: EmittedModules): EmittedModules {
  return match emitLlvm.prepareModularMissedModules(
    missedMods: members,
    allMods: context.graph.modules,
    cachedSigsTexts: done.sigs,
  ) {
    Err(error) => {
      io.eprint(message: "error: internal compiler error: " + error.message)
      produce EmittedModules(sigs: done.sigs, decls: done.decls, compiles: done.compiles, failed: Yes)
    },
    Ok(plan) => emitPlannedModules(plan: plan, members: members, context: context, done: done),
  }
}

function emitPlannedModules(plan: ModularBuildPlan, members: List<LoadedModule>, context: ModuleEmitContext, done: EmittedModules): EmittedModules {
  let count = match list.length(of: members) { Ok(v) => v, Err(_) => 0 }
  let ModularBuildPlan(units, globalSigs) = plan
  let decls = appendMissedDecls(units: units, acc: done.decls)
  let jobs = moduleEmitJobsReversed(
    units: units, decls: decls, globalSigs: globalSigs, context: context,
    // A lone module may use every lane for its own declarations.
    useParallelDecls: if (count == 1) { produce Yes } else { produce No },
    acc: [],
  )
  let lanes = if (context.processors < count) { produce context.processors } else { produce count }
  let outcomes = if (lanes < 2) {
    produce runModuleEmitJobsSequential(jobs: jobs, acc: [])
  } else {
    produce match runModuleEmitBatch(jobs: jobs, operation: runModuleEmitJob, lanes: lanes) {
      Ok(xs) => xs,
      Err(_) => runModuleEmitJobsSequential(jobs: jobs, acc: []),
    }
  }
  return EmittedModules(
    sigs: prependUnitSigs(units: units, onto: done.sigs),
    decls: decls,
    compiles: prependModuleCompiles(units: units, context: context, onto: done.compiles),
    failed: reportLlvmCompileOutcomes(outcomes: outcomes, failed: No),
  )
}

function prependUnitSigs(units: List<ModularUnitBuild>, onto: List<String>): List<String> {
  return match units {
    [] => onto,
    [u, ...rest] => prependUnitSigs(
      units: rest,
      onto: list.prepend(item: emitLlvm.extractSigsFromMeta(meta: emitLlvm.modularUnitMeta(unit: u)), onto: onto),
    ),
  }
}

/// A cached module file without its extension.
function moduleObjectStem(directory: String, merkleKeys: List<ModuleMerkleKey>, path: String): String {
  return directory + "/m-" + modules.lookupMerkleKey(keys: merkleKeys, path: path)
}

function prependModuleCompiles(units: List<ModularUnitBuild>, context: ModuleEmitContext, onto: List<ObjectCompileJob>): List<ObjectCompileJob> {
  return match units {
    [] => onto,
    [u, ...rest] => {
      let path = emitLlvm.modularUnitPath(unit: u)
      let cached = moduleObjectStem(directory: context.objDir, merkleKeys: context.merkleKeys, path: path)
      let irFile = moduleObjectStem(directory: context.workDir, merkleKeys: context.merkleKeys, path: path) + ".ll"
      produce prependModuleCompiles(units: rest, context: context, onto: list.prepend(
        item: ObjectCompileJob(
          clang: context.clang,
          flags: clangIrFlags(clang: context.clang, selectedTarget: context.target, profile: context.profile),
          input: irFile,
          object: cached + ".o",
          verifier: context.verifier,
          metadata: Some(ObjectMetadata(path: cached + ".meta", text: emitLlvm.modularUnitMeta(unit: u))),
        ),
        onto: onto,
      ))
    },
  }
}

function moduleEmitJobsReversed(
  units: List<ModularUnitBuild>,
  decls: List<ModDeclEntry>,
  globalSigs: SigTable,
  context: ModuleEmitContext,
  useParallelDecls: Pred,
  acc: List<ModuleEmitJob>,
): List<ModuleEmitJob> {
  return match units {
    [] => acc,
    [u, ...rest] => {
      let path = emitLlvm.modularUnitPath(unit: u)
      let job = ModuleEmitJob(
        irFile: moduleObjectStem(directory: context.workDir, merkleKeys: context.merkleKeys, path: path) + ".ll",
        unit: u,
        preamble: context.preamble,
        otherDeclares: joinOtherModuleDeclares(allDecls: decls, skipPath: path, acc: ""),
        globalSigs: globalSigs,
        entryPath: context.graph.entryPath,
        useParallelDecls: useParallelDecls,
      )
      produce moduleEmitJobsReversed(
        units: rest, decls: decls, globalSigs: globalSigs, context: context,
        useParallelDecls: useParallelDecls, acc: list.prepend(item: job, onto: acc),
      )
    },
  }
}

function runObjectCompileJobsSequential(jobs: List<ObjectCompileJob>, acc: List<LlvmCompileOutcome>): List<LlvmCompileOutcome> {
  return match jobs {
    [] => list.reverse(of: acc),
    [j, ...rest] => runObjectCompileJobsSequential(
      jobs: rest,
      acc: list.prepend(item: runObjectCompileJob(job: j), onto: acc),
    ),
  }
}

function removePathsList(paths: List<String>): void {
  return match paths {
    [] => void,
    [p, ...rest] => {
      match pipelineRemovePath(path: p) { 0 => void, _ => void }
      produce removePathsList(paths: rest)
    },
  }
}

type AdapterObject = AdapterObject(file: String, jobs: List<ObjectCompileJob>, temporary: List<String>)

/// Locate or schedule the object of the generated adapter C. Its key is the
/// preprocessed text, so an edit that leaves the adapters alone reuses the
/// object, while a changed or newly shadowing header does not. The text keeps
/// its line markers, because `__builtin_LINE` and `__FILE__` depend on them.
function adapterObject(
  clang: String,
  target: Target,
  profile: NativeProfile,
  toolIdentity: String,
  externCFile: String,
  outDir: String,
  objDir: String,
  uncachedFile: String,
): AdapterObject {
  let flags = clangAdapterFlags(clang: clang, selectedTarget: target, profile: profile)
  // The build directory has a different name every time. Keep it out of the
  // object here, and out of the key below.
  let compileFlags = list.prepend(item: "-ffile-prefix-map=" + outDir + "=.", onto: flags)
  let expanded = match runCompilerCommand(
    cmd: clang,
    args: prependStrings(values: compileFlags, onto: ["-E", externCFile]),
    timeoutMilliseconds: 300000,
    stdoutBytes: 16777216,
    stderrBytes: 4194304,
    environment: InheritEnvironment,
    workingDirectory: InheritWorkingDirectory,
    input: RunClosedInput,
  ) {
    Ok(Capture(Exited(0), stdout, _)) => match bytes.toUtf8(of: stdout) {
      Some(text) => Some(text),
      None => {
        io.eprint(message: "warning: adapter object will not be cached: its preprocessed text is not UTF-8")
        produce None
      },
    },
    // Compiling the same input below reports what is wrong with it.
    Ok(_) => None,
    Err(error) => {
      io.eprint(message: "warning: adapter object will not be cached: " + error.message)
      produce None
    },
  }
  let compileTo = (file: String) => ObjectCompileJob(
    clang: clang,
    flags: compileFlags,
    input: externCFile,
    object: file,
    verifier: None,
    metadata: None,
  )
  return match expanded {
    // Without a key the object cannot be shared.
    None => AdapterObject(file: uncachedFile, jobs: [compileTo(file: uncachedFile)], temporary: [uncachedFile]),
    Some(text) => {
      let key = pipelineFastHash(text: "uno-extern-v1\n" + toolIdentity + "\n" + util.join(parts: flags, sep: "\u{1F}") + "\n"
        + string.replaceAll(of: text, target: outDir + "/", with: "./"))
      let file = objDir + "/extern-" + key + ".o"
      produce AdapterObject(
        file: file,
        jobs: if (cachedObjectUsable(path: file) == Yes) { produce [] } else { produce [compileTo(file: file)] },
        temporary: [],
      )
    },
  }
}

/// Write the `.ll` artifact beside the binary. A release build documents the
/// whole program; a fast build only names the module objects it linked.
function writeModularProgram(graph: BuildGraph, selectedTarget: Target, profile: NativeProfile, manifestLines: String, llFile: String): Result<void, BuildFailure> {
  let started = timingNowMs()
  let text = match profile {
    NativeFast => manifestLines,
    NativeRelease => emitLlvm.emitProgram(mods: graph.modules, entryPath: graph.entryPath, selectedTarget: selectedTarget),
  }
  timingReport(label: "emit_llvm", startedMs: started)
  if (util.startsWith(s: text, prefix: "; ERROR:") == Yes) {
    io.eprint(message: text)
    return Err(BuildFailure(exitCode: 2))
  }
  return match hostFs.writeText(file: llFile, contents: text) {
    Err(error) => { io.eprint(message: "error: " + error.message) produce Err(BuildFailure(exitCode: 2)) },
    Ok(_) => Ok(void),
  }
}

/// Compile only the modules whose sources, dependencies or toolchain changed.
function prepareNativeModular(
  graph: BuildGraph,
  outDir: String,
  selectedTarget: Target,
  toolchain: LlvmToolchain,
  objDir: String,
  compilerStamp: String,
  clangStamp: String,
  profile: NativeProfile,
): Result<PreparedNative, BuildFailure> {
  let stem = modules.pathStem(path: graph.entryPath)
  let llFile = outDir + "/" + stem + ".ll"
  let externCFile = outDir + "/" + stem + ".extern.c"
  let clang = toolchain.clang
  let environment = try match compilationEnvironment(names: codegenVariables) {
    Ok(settings) => Ok(settings),
    Err(error) => { io.eprint(message: "error: " + error.message) produce Err(BuildFailure(exitCode: 2)) },
  }
  let toolIdentity = clang + "\n" + clangStamp + "\n" + nativeTarget.triple(of: selectedTarget) + "\n"
    + environment
  // The clang flags separate the profiles, and ThinLTO bitcode from ordinary
  // objects.
  let irFlags = clangIrFlags(clang: clang, selectedTarget: selectedTarget, profile: profile)
  let salt = compilerStamp + "\n" + toolIdentity
    + util.join(parts: irFlags, sep: "\u{1F}")
  let tEmit = timingNowMs()
  let merkleKeys = modules.computeModuleMerkleKeys(mods: graph.modules, salt: salt)
  let rtKey = pipelineFastHash(text: "uno-rt-v2\n" + salt)
  let rtObjPath = objDir + "/rt-" + rtKey + ".o"
  let needRt = if (cachedObjectUsable(path: rtObjPath) == Yes) { produce No } else { produce Yes }
  let scan = scanModuleObjectCache(
    mods: graph.modules,
    merkleKeys: merkleKeys,
    objDir: objDir,
    objPaths: [],
    cachedSigs: [],
    cachedDecls: [],
    missedMods: [],
    manifestLines: "; uno-" + nativeProfileName(profile: profile) + "-modular-v1\n; rt " + rtKey + "\n",
  )
  // The release profile verifies every unit it compiles, like the whole-program
  // path; both profiles verify the boot unit.
  let verifier = match profile { NativeRelease => Some(toolchain.opt), NativeFast => None }
  try writeModularProgram(graph: graph, selectedTarget: selectedTarget, profile: profile, manifestLines: scan.manifestLines, llFile: llFile)
  let tExt = timingNowMs()
  let externC = emitLlvm.emitPosixExternAdapters(mods: graph.modules, selectedTarget: selectedTarget)
  timingReport(label: "emit_extern_c", startedMs: tExt)
  try match hostFs.writeText(file: externCFile, contents: externC) {
    Err(error) => { io.eprint(message: "error: " + error.message) produce Err(BuildFailure(exitCode: 2)) },
    Ok(_) => Ok(void),
  }
  let modWorkDir = outDir + "/." + stem + ".modwork"
  match pipelineEnsureDir(path: modWorkDir) { 0 => void, _ => void }
  let bootLlFile = modWorkDir + "/boot.ll"
  let bootObjFile = outDir + "/." + stem + ".boot.o"
  let bootIr = emitLlvm.emitBootUnitIr(mods: graph.modules, entryPath: graph.entryPath, selectedTarget: selectedTarget)
  if (pipelineWriteFileAtomic(path: bootLlFile, contents: separateUnitText(text: bootIr, name: "boot\n" + graph.entryPath)) != 0) {
    io.eprint(message: "error: failed to write modular boot IR")
    return Err(BuildFailure(exitCode: 2))
  }
  let adapter = adapterObject(
    clang: clang, target: selectedTarget, profile: profile, toolIdentity: toolIdentity, externCFile: externCFile,
    outDir: outDir, objDir: objDir, uncachedFile: outDir + "/." + stem + ".extern.o",
  )
  let bootJob = ObjectCompileJob(
    clang: clang,
    flags: irFlags,
    input: bootLlFile,
    object: bootObjFile,
    verifier: Some(toolchain.opt),
    metadata: None,
  )
  let processors = match compilerAvailableProcessors(unused: 0) { Err(_) => 1, Ok(p) => p }
  let known = EmittedModules(sigs: scan.cachedSigs, decls: scan.cachedDecls, compiles: list.prepend(item: bootJob, onto: adapter.jobs), failed: No)
  let emitted = match scan.missedMods {
    [] => known,
    missed => emitMissedModules(
      pending: missed,
      context: ModuleEmitContext(
        graph: graph, merkleKeys: merkleKeys, objDir: objDir, workDir: modWorkDir, clang: clang,
        target: selectedTarget, profile: profile, verifier: verifier,
        preamble: emitLlvm.emitModuleRuntimePreamble(selectedTarget: selectedTarget), processors: processors,
      ),
      done: known,
    ),
  }
  if (emitted.failed == Yes) {
    return Err(BuildFailure(exitCode: 2))
  }
  let rtLlFile = modWorkDir + "/rt.ll"
  let rtWritten = if (needRt == Yes) {
    produce pipelineWriteFileAtomic(path: rtLlFile, contents: separateUnitText(text: emitLlvm.emitRuntimeUnitIr(selectedTarget: selectedTarget), name: "rt"))
  } else { produce 0 }
  if (rtWritten != 0) {
    io.eprint(message: "error: failed to write modular runtime IR")
    return Err(BuildFailure(exitCode: 2))
  }
  let jobs = if (needRt == Yes) {
    produce list.prepend(
      item: ObjectCompileJob(
        clang: clang,
        flags: irFlags,
        input: rtLlFile,
        object: rtObjPath,
        verifier: verifier,
        metadata: None,
      ),
      onto: emitted.compiles,
    )
  } else { produce emitted.compiles }
  let jobCount = match list.length(of: jobs) { Ok(v) => v, Err(_) => 1 }
  let jobLanes = if (processors < jobCount) { produce processors } else { produce jobCount }
  let outcomes = if (jobLanes < 2) {
    produce runObjectCompileJobsSequential(jobs: jobs, acc: [])
  } else {
    produce match runObjectCompileBatch(jobs: jobs, operation: runObjectCompileJob, lanes: jobLanes) {
      Ok(xs) => xs,
      Err(_) => runObjectCompileJobsSequential(jobs: jobs, acc: []),
    }
  }
  if (reportLlvmCompileOutcomes(outcomes: outcomes, failed: No) == Yes) {
    return Err(BuildFailure(exitCode: 2))
  }
  match runCompilerCommand(
    cmd: "rm",
    args: ["-rf", "--", modWorkDir],
    timeoutMilliseconds: 300000,
    stdoutBytes: 65536,
    stderrBytes: 65536,
    environment: InheritEnvironment,
    workingDirectory: InheritWorkingDirectory,
    input: RunClosedInput,
  ) {
    Ok(_) => void,
    Err(_) => void,
  }
  timingReport(label: "emit_and_compile_modules", startedMs: tEmit)
  let allObjects = list.prepend(item: rtObjPath, onto: list.prepend(item: bootObjFile, onto: list.append(item: adapter.file, onto: scan.objPaths)))
  let objCount = match list.length(of: allObjects) { Ok(v) => v, Err(_) => 1 }
  return Ok(PreparedNative(
    toolchain: toolchain,
    target: selectedTarget,
    stem: stem,
    outDir: outDir,
    llFile: llFile,
    externCFile: externCFile,
    binFile: outDir + "/" + stem,
    unitCount: objCount,
    sourceSnapshots: list.map(over: graph.modules, transform: (loaded: LoadedModule) => SourceOverlay(path: loaded.path, source: loaded.source)),
    modular: Some(ModularObjects(
      files: allObjects,
      temporary: list.prepend(item: bootObjFile, onto: adapter.temporary),
      linkCacheDir: writableDirectory(directory: objDir + "/thinlto"),
    )),
  ))
}

function prepareNativeWithProfile(path: String, outDir: String, verifyIr: Pred, profile: NativeProfile): Result<PreparedNative, BuildFailure> {
  let graph = try loadBuildGraph(path: path, target: Posix)
  return prepareNativeGraph(graph: graph, outDir: outDir, verifyIr: verifyIr, profile: profile)
}

function prepareNativeGraph(graph: BuildGraph, outDir: String, verifyIr: Pred, profile: NativeProfile): Result<PreparedNative, BuildFailure> {
  // A posix build links an executable; without an entry `main` the emitter
  // would reference an undefined symbol and only the IR verifier would object.
  if (entryDeclaresMain(mods: graph.modules, entryPath: graph.entryPath) == No) {
    io.eprint(message: "error: native entry `" + graph.entryPath + "` declares no `main` function; a posix build links an executable, and an executable module exports `main` (spec §8.5)")
    return Err(BuildFailure(exitCode: 1))
  }
  let made = ensureDir(dir: outDir)
  if (made != 0) {
    return Err(BuildFailure(exitCode: made))
  }
  let selectedTarget = try match nativeTarget.resolve() {
    Err(error) => {
      io.eprint(message: "error: " + error.message)
      produce Err(BuildFailure(exitCode: 2))
    },
    Ok(value) => Ok(value),
  }
  let toolchain = try match resolveLlvmToolchain() {
    LlvmToolchainUnavailable(message) => {
      io.eprint(message: "error: " + message)
      produce Err(BuildFailure(exitCode: 2))
    },
    LlvmToolchainResolved(toolchain) => Ok(toolchain),
  }
  if (shouldUseModularBuild(clang: toolchain.clang, selectedTarget: selectedTarget, profile: profile, verifyIr: verifyIr) == Yes) {
    let stamp = modules.compilerBinaryStamp()
    let clangStamp = clangIdentity(clang: toolchain.clang)
    // Objects cannot be keyed by a tool that cannot be identified.
    let objDir = if (stamp == "" || clangStamp == "") { produce None } else { produce writableObjectCache() }
    return match objDir {
      Some(directory) => prepareNativeModular(
        graph: graph, outDir: outDir, selectedTarget: selectedTarget, toolchain: toolchain,
        objDir: directory, compilerStamp: stamp, clangStamp: clangStamp, profile: profile,
      ),
      None => prepareNativeMonolithic(
        graph: graph, outDir: outDir, selectedTarget: selectedTarget, toolchain: toolchain, verifyIr: verifyIr,
      ),
    }
  }
  return prepareNativeMonolithic(
    graph: graph, outDir: outDir, selectedTarget: selectedTarget, toolchain: toolchain, verifyIr: verifyIr,
  )
}

/// The object cache directory, or None when this user cannot write there and
/// the build must compile the program whole.
function writableObjectCache(): Option<String> {
  return match modules.compilerCacheBaseDir() {
    None => None,
    Some(base) => writableDirectory(directory: base + "/obj-v1"),
  }
}

/// Create `directory` if needed, and return it only if files can be created in it.
function writableDirectory(directory: String): Option<String> {
  return if (pipelineEnsureDir(path: directory) == 0 && pipelineWriteFileAtomic(path: directory + "/writable", contents: "") == 0) {
    produce Some(directory)
  } else {
    produce None
  }
}

/// Identify the clang executable, or return "" when it cannot be identified. A
/// name without a slash is looked up in PATH when it runs, so a file of that
/// name in the working directory says nothing about it.
function clangIdentity(clang: String): String {
  return if (util.contains(s: clang, needle: "/") == Yes) { produce pipelineFileStamp(path: clang) } else { produce "" }
}

function prepareNativeMonolithic(
  graph: BuildGraph,
  outDir: String,
  selectedTarget: Target,
  toolchain: LlvmToolchain,
  verifyIr: Pred,
): Result<PreparedNative, BuildFailure> {
  let stem = modules.pathStem(path: graph.entryPath)
  let llFile = outDir + "/" + stem + ".ll"
  let externCFile = outDir + "/" + stem + ".extern.c"
  let tEmit = timingNowMs()
  let body = emitLlvm.emitProgram(mods: graph.modules, entryPath: graph.entryPath, selectedTarget: selectedTarget)
  timingReport(label: "emit_llvm", startedMs: tEmit)
  let tExt = timingNowMs()
  let externC = emitLlvm.emitPosixExternAdapters(mods: graph.modules, selectedTarget: selectedTarget)
  timingReport(label: "emit_extern_c", startedMs: tExt)
  if (util.startsWith(s: body, prefix: "; ERROR:") == Yes) {
    io.eprint(message: body)
    return Err(BuildFailure(exitCode: 2))
  }
  try match hostFs.writeText(file: llFile, contents: body) {
    Err(error) => {
      io.eprint(message: "error: " + error.message)
      produce Err(BuildFailure(exitCode: 2))
    },
    Ok(_) => Ok(void),
  }
  let tOpt = timingNowMs()
  let verified = match verifyIr {
    Yes => verifyLlvmFile(llFile: llFile, opt: toolchain.opt),
    No => 0,
  }
  timingReport(label: "opt_verify", startedMs: tOpt)
  if (verified != 0) {
    return Err(BuildFailure(exitCode: verified))
  }
  try match hostFs.writeText(file: externCFile, contents: externC) {
    Err(error) => {
      io.eprint(message: "error: " + error.message)
      produce Err(BuildFailure(exitCode: 2))
    },
    Ok(_) => Ok(void),
  }
  let unitCount = try match llvmBackendUnitCount(body: body) {
    Err(error) => {
      io.eprint(message: "error: LLVM backend capacity failed with code " + int.toString(of: error.code))
      produce Err(BuildFailure(exitCode: 2))
    },
    Ok(value) => Ok(value),
  }
  return Ok(PreparedNative(
    toolchain: toolchain,
    target: selectedTarget,
    stem: stem,
    outDir: outDir,
    llFile: llFile,
    externCFile: externCFile,
    binFile: outDir + "/" + stem,
    unitCount: unitCount,
    sourceSnapshots: list.map(over: graph.modules, transform: (loaded: LoadedModule) => SourceOverlay(path: loaded.path, source: loaded.source)),
    modular: None,
  ))
}

function clangModularLinkArgs(
  clang: String,
  selectedTarget: Target,
  objects: ModularObjects,
  binFile: String,
  profile: NativeProfile,
): List<String> {
  let ltoArgs = match releaseLtoLinkArgs(clang: clang, selectedTarget: selectedTarget, profile: profile) {
    [] => [],
    args => match objects.linkCacheDir {
      // The linker fails when it cannot write its cache, so link without one.
      None => args,
      // `-Xlinker` keeps a comma in the path from splitting the argument.
      Some(directory) => prependStrings(values: args, onto: [
        "-Xlinker", "--thinlto-cache-dir=" + directory,
        "-Xlinker", "--thinlto-cache-policy=prune_after=336h:cache_size_bytes=512m",
      ]),
    },
  }
  return prependStrings(
    values: prependStrings(values: ltoArgs, onto: linuxFastLinkerArgs(selectedTarget: selectedTarget)),
    onto: prependStrings(
      values: [
        nativeOptimizationFlag(profile: profile),
        "-ffunction-sections",
        "-fdata-sections",
        "-target",
        nativeTarget.triple(of: selectedTarget),
        nativeTarget.deadCodeLinkFlag(of: selectedTarget),
        "-o",
        binFile,
      ],
      onto: prependStrings(values: objects.files, onto: ["-lpthread", "-lutil", "-lm"]),
    ),
  )
}

/// Link a prepared program with the selected profile into its output directory.
export function linkNative(prepared: PreparedNative, profile: NativeProfile): Int {
  let tLink = timingNowMs()
  let code = match prepared.modular {
    None => if (prepared.unitCount < 2) {
      produce runClangLink(
        clang: prepared.toolchain.clang,
        args: clangLinkArgs(
          clang: prepared.toolchain.clang,
          selectedTarget: prepared.target, llFile: prepared.llFile,
          externCFile: prepared.externCFile, binFile: prepared.binFile, profile: profile,
        ),
        operation: "pipeline.linkNative.clang",
      )
    } else {
      produce compilePartitionedLlvm(
        selectedTarget: prepared.target, clang: prepared.toolchain.clang,
        llFile: prepared.llFile, externCFile: prepared.externCFile, binFile: prepared.binFile,
        unitCount: prepared.unitCount, profile: profile,
      )
    },
    Some(objects) => {
      let linked = runClangLink(
        clang: prepared.toolchain.clang,
        args: clangModularLinkArgs(
          clang: prepared.toolchain.clang,
          selectedTarget: prepared.target,
          objects: objects,
          binFile: prepared.binFile,
          profile: profile,
        ),
        operation: "pipeline.linkNative.modular",
      )
      removePathsList(paths: objects.temporary)
      produce linked
    },
  }
  timingReport(label: "clang_compile_and_link", startedMs: tLink)
  return code
}

/// Native cache inputs resolved before any source graph is loaded.
export type NativeCacheTools = NativeCacheTools(opt: String, clang: String, triple: String, processors: Int)

export function nativeCacheTools(): Result<NativeCacheTools, BuildFailure> {
  let selected = try match nativeTarget.resolve() {
    Err(error) => { io.eprint(message: "error: " + error.message) produce Err(BuildFailure(exitCode: 2)) },
    Ok(value) => Ok(value),
  }
  let processors = try match compilerAvailableProcessors(unused: 0) {
    Err(code) => { io.eprint(message: "error: native cache processor capacity failed: " + int.toString(of: code)) produce Err(BuildFailure(exitCode: 2)) },
    Ok(value) => Ok(value),
  }
  return match resolveLlvmToolchain() {
    LlvmToolchainUnavailable(message) => { io.eprint(message: "error: " + message) produce Err(BuildFailure(exitCode: 2)) },
    LlvmToolchainResolved(tools) => Ok(NativeCacheTools(opt: tools.opt, clang: tools.clang, triple: nativeTarget.triple(of: selected), processors: processors)),
  }
}

export function nativeSourceSnapshots(prepared: PreparedNative): List<SourceOverlay> {
  return prepared.sourceSnapshots
}

export function writeNativeManifest(prepared: PreparedNative, profile: NativeProfile): Result<void, BuildFailure> {
  return match hostFs.writeText(file: prepared.outDir + "/uno-native.json", contents: nativeManifest(prepared: prepared, profile: profile)) {
    Err(error) => { io.eprint(message: "error: write native build manifest: " + error.message) produce Err(BuildFailure(exitCode: 2)) },
    Ok(_) => Ok(void),
  }
}

/// Linked binary path of a prepared program.
export function nativeBinary(prepared: PreparedNative): String {
  return prepared.binFile
}

/// Check in a bounded child process for multi-root CLI checking. Preserve its
/// exit classification, including source I/O failures.
export function checkPathBounded(sourcePath: String): Int {
  return match posixPath.executablePath() {
    Err(error) => {
      io.eprint(message: "error: cannot resolve current uno executable for bounded check: " + error.message)
      produce 2
    },
    Ok(executable) => match runCompilerCommand(
      cmd: posixPath.display(path: executable),
      args: ["check", "--", sourcePath], timeoutMilliseconds: 120000, stdoutBytes: 4194304, stderrBytes: 4194304,
      environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory, input: RunClosedInput,
    ) {
      Err(error) => {
        io.eprint(message: "error: failed to run bounded check: " + error.message)
        produce 2
      },
      Ok(Capture(status, outputBytes, errorBytes)) => {
        let stdout = compilerProcessOutputText(contents: outputBytes, operation: "bounded check stdout")
        let stderr = compilerProcessOutputText(contents: errorBytes, operation: "bounded check stderr")
        if (string.length(of: stdout) > 0) { io.print(message: stdout) }
        if (string.length(of: stderr) > 0) { io.eprint(message: stderr) }
        produce compilerProcessExitCode(status: status)
      },
    },
  }
}

/// One `uno test` command-line input. A directory stands for the `*.uno`
/// files below it that declare a `test` block or do not parse, in path order.
export type TestInput =
  | TestFile(path: String)
  | TestDirectory(path: String, files: List<String>)

/// What one test source produced. A rejected source was already reported on
/// stderr; `exitCode` is 1 when the checker rejects it and 2 for tool or I/O
/// failures, as for `uno build`.
export type TestFileResult =
  | TestFileRan(passed: Int, failed: Int)
  | TestFileWithoutTests
  | TestFileRejected(exitCode: Int)

/// A `test` block selected to run; `index` is its harness argument.
type TestCase = TestCase(index: Int, name: String, body: List<Expr>)

type TestCaseOutcome = TestCasePassed | TestCaseFailed(reason: String)

type ParsedTestSource = ParsedTestSource(cases: List<TestCase>, rejected: Pred)

/// Generated names that occur nowhere in the tested source.
type TestHarnessNames = TestHarnessNames(path: String, prefix: String)

/// The harness exits with this status after printing an `Err` outcome, so
/// the payload's text can never turn a failure into a pass.
let testErrExitCode: Int = 86
let testCaseTimeoutMilliseconds: Int = 300000

/// Hidden entries and `node_modules` are never searched for tests.
export function testInput(path: String): Result<TestInput, BuildFailure> {
  // A relative root is spelled `./…` so `find` never reads it as an option.
  let root = if (util.startsWith(s: path, prefix: "/") == Yes) { produce path } else { produce "./" + path }
  let probe = try match runCompilerCommand(
    cmd: "find", args: ["-H", root, "-maxdepth", "0", "-type", "d"], timeoutMilliseconds: 120000, stdoutBytes: 4194304, stderrBytes: 4194304,
    environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory, input: RunClosedInput,
  ) {
    Err(error) => {
      io.eprint(message: "error: cannot inspect test input `" + testDisplay(text: path) + "`: " + error.message)
      produce Err(BuildFailure(exitCode: 2))
    },
    Ok(capture) => Ok(capture),
  }
  // A missing or unreadable path is a file input; reading it reports the error.
  if (compilerProcessExitCode(status: probe.status) != 0 || bytes.length(of: probe.stdout) == 0) {
    return Ok(TestFile(path: path))
  }
  let listing = try match runCompilerCommand(
    cmd: "find",
    args: ["-H", root, "-mindepth", "1", "(", "-name", ".*", "-o", "-name", "node_modules", ")", "-prune", "-o", "-type", "f", "-name", "*.uno", "-print0"],
    timeoutMilliseconds: 120000, stdoutBytes: 16777216, stderrBytes: 4194304,
    environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory, input: RunClosedInput,
  ) {
    Err(error) => {
      io.eprint(message: "error: cannot list test directory `" + testDisplay(text: path) + "`: " + error.message)
      produce Err(BuildFailure(exitCode: 2))
    },
    Ok(capture) => Ok(capture),
  }
  if (compilerProcessExitCode(status: listing.status) != 0) {
    io.eprint(message: "error: cannot list test directory `" + testDisplay(text: path) + "`: " + testOutputText(contents: listing.stderr))
    return Err(BuildFailure(exitCode: 2))
  }
  let files = list.sort(
    over: list.map(
      over: testSplit(contents: listing.stdout, separator: bytes.u8(of: 0), at: 0, acc: []),
      transform: (found: String) => if (root == path) { produce found } else { produce string.slice(of: found, from: 2, to: string.length(of: found)) },
    ),
    by: (left: String, right: String) => string.compare(left: left, right: right),
  )
  return Ok(TestDirectory(path: path, files: list.filter(over: files, where: (file: String) => match hostFs.readText(file: file, maximumBytes: 16777216) {
    // Unreadable or unparsable sources are kept so running them reports why;
    // a syntax error must not hide the tests it swallowed.
    Err(_) => Keep,
    Ok(source) => {
      let parsed = parsedTestSource(source: source)
      produce match parsed.rejected {
        Yes => Keep,
        No => match parsed.cases { [] => Drop, _ => Keep },
      }
    },
  })))
}

/// Non-empty pieces of `contents` between separators, decoded as text.
function testSplit(contents: Bytes, separator: Bytes, at: Int, acc: List<String>): List<String> {
  let total = bytes.length(of: contents)
  let end = match bytes.indexOf(in: contents, needle: separator, from: at) {
    Some(found) => found,
    None => total,
  }
  let next = if (end == at) { produce acc } else { produce list.prepend(item: testOutputText(contents: bytes.slice(of: contents, from: at, to: end)), onto: acc) }
  return if (end < total) {
    produce testSplit(contents: contents, separator: separator, at: match end + bytes.length(of: separator) { Ok(after) => after, Err(_) => end }, acc: next)
  } else {
    produce list.reverse(of: next)
  }
}

/// Test names and paths are printed on one line each, so a line break inside
/// one cannot forge another report line.
export function testDisplay(text: String): String {
  let encoded = bytes.fromUtf8(of: text)
  let lines = util.join(parts: testPieces(contents: encoded, separator: bytes.fromUtf8(of: "\n"), at: 0, acc: []), sep: "\\n")
  return util.join(parts: testPieces(contents: bytes.fromUtf8(of: lines), separator: bytes.fromUtf8(of: "\u{D}"), at: 0, acc: []), sep: "\\r")
}

/// Every piece between separators, including empty ones.
function testPieces(contents: Bytes, separator: Bytes, at: Int, acc: List<String>): List<String> {
  let total = bytes.length(of: contents)
  return match bytes.indexOf(in: contents, needle: separator, from: at) {
    None => list.reverse(of: list.prepend(item: testOutputText(contents: bytes.slice(of: contents, from: at, to: total)), onto: acc)),
    Some(found) => testPieces(
      contents: contents,
      separator: separator,
      at: match found + bytes.length(of: separator) { Ok(after) => after, Err(_) => found },
      acc: list.prepend(item: testOutputText(contents: bytes.slice(of: contents, from: at, to: found)), onto: acc),
    ),
  }
}

function parsedTestSource(source: String): ParsedTestSource {
  let lexed = lexer.lex(source: source)
  let parsed = parser.parse(tokens: lexed.tokens)
  return ParsedTestSource(
    cases: testCases(decls: parsed.module.decls, index: 0, acc: []),
    rejected: match lexed.diagnostics {
      [_, ..._] => Yes,
      [] => match parsed.diagnostics { [_, ..._] => Yes, [] => No },
    },
  )
}

function testCases(decls: List<Decl>, index: Int, acc: List<TestCase>): List<TestCase> {
  return match decls {
    [] => list.reverse(of: acc),
    [DTest(name: name, body: body, span: _), ...rest] => testCases(
      decls: rest,
      index: match index + 1 { Ok(next) => next, Err(_) => index },
      acc: list.prepend(item: TestCase(index: index, name: name, body: body), onto: acc),
    ),
    [_, ...rest] => testCases(decls: rest, index: index, acc: acc),
  }
}

/// Every source is checked as `uno check` does, whatever `--filter` selects;
/// then one POSIX harness runs a single selected test per process, so a test that
/// stops its process fails only itself.
export function runTestFile(path: String, filter: Option<String>, profile: NativeProfile, workDir: String): TestFileResult {
  return match loadedRoot(path: path) {
    Err(error) => {
      io.eprint(message: "error: cannot read test source `" + testDisplay(text: path) + "`: " + error.message)
      produce TestFileRejected(exitCode: 2)
    },
    Ok(root) => match loadOverlayBuildGraph(entryPath: root.path, overlays: [root], target: Posix) {
      Err(failure) => TestFileRejected(exitCode: failure.exitCode),
      Ok(_) => {
        let cases = parsedTestSource(source: root.source).cases
        let selected = match filter {
          None => cases,
          Some(text) => list.filter(over: cases, where: (selectedCase: TestCase) => if (util.contains(s: selectedCase.name, needle: text) == Yes) { produce Keep } else { produce Drop }),
        }
        produce match cases {
          [] => TestFileWithoutTests,
          _ => match selected {
            [] => TestFileRan(passed: 0, failed: 0),
            _ => runTestCases(path: path, root: root, selected: selected, profile: profile, workDir: workDir),
          },
        }
      },
    },
  }
}

function runTestCases(path: String, root: SourceOverlay, selected: List<TestCase>, profile: NativeProfile, workDir: String): TestFileResult {
  let directory = modules.dirOf(path: root.path)
  let fileName = string.slice(
    of: root.path,
    from: match string.length(of: directory) + 1 { Ok(start) => start, Err(_) => string.length(of: directory) },
    to: string.length(of: root.path),
  )
  return match testHarnessNames(directory: directory, source: root.source, prefix: "unoTestHarness", attempt: 0) {
    Err(failure) => TestFileRejected(exitCode: failure.exitCode),
    Ok(names) => {
      // The run's fresh work directory name (`run.XXXXXX` from mktemp) makes the
      // marker unknown to test code, so it cannot print a forged report.
      let marker = "@@uno-test-" + string.slice(
        of: workDir,
        from: match string.length(of: modules.dirOf(path: workDir)) + 1 { Ok(start) => start, Err(_) => string.length(of: workDir) },
        to: string.length(of: workDir),
      ) + "@@"
      let harness = SourceOverlay(path: names.path, source: testHarnessSource(fileName: fileName, prefix: names.prefix, marker: marker, selected: selected))
      let cases = SourceOverlay(
        path: root.path,
        source: root.source + "\nfunction " + names.prefix + "Outcome<T>(value: T): String {\n  return inspect(value)\n}\n"
          + list.fold(over: selected, from: "", with: (acc: String, selectedCase: TestCase) => acc + testCaseFunction(prefix: names.prefix, selectedCase: selectedCase)),
      )
      produce match loadOverlayBuildGraph(entryPath: harness.path, overlays: [harness, cases], target: Posix) {
        // The source itself checked, so the cause is a test shape the harness
        // cannot run; the diagnostics above point into the generated code.
        Err(_) => {
          io.eprint(message: "error: " + testDisplay(text: path) + ": the tests check, but cannot be compiled into a test harness (the diagnostics above refer to generated code); a test that returns a linear value is not supported, so return a non-linear result instead")
          produce TestFileRejected(exitCode: 1)
        },
        Ok(graph) => match prepareNativeGraph(graph: graph, outDir: workDir, verifyIr: shouldVerifyNativeIr(profile: profile), profile: profile) {
          Err(failure) => TestFileRejected(exitCode: failure.exitCode),
          Ok(prepared) => {
            let linked = linkNative(prepared: prepared, profile: profile)
            produce if (linked != 0) {
              produce TestFileRejected(exitCode: linked)
            } else {
              produce runTestCasesIn(binary: prepared.binFile, path: path, marker: marker, cases: selected, passed: 0, failed: 0)
            }
          },
        },
      }
    },
  }
}

/// The harness module path must not exist (an overlay would shadow it) and
/// the generated identifiers must not occur in the tested source.
function testHarnessNames(directory: String, source: String, prefix: String, attempt: Int): Result<TestHarnessNames, BuildFailure> {
  let next = match attempt + 1 { Ok(value) => value, Err(_) => attempt }
  if (util.contains(s: source, needle: prefix) == Yes) {
    return testHarnessNames(directory: directory, source: source, prefix: prefix + "X", attempt: next)
  }
  let path = directory + "/uno-test-harness-" + util.intToString(n: attempt) + ".uno"
  return match hostFs.presence(file: path) {
    Err(error) => {
      io.eprint(message: "error: cannot inspect `" + testDisplay(text: path) + "`: " + error.message)
      produce Err(BuildFailure(exitCode: 2))
    },
    Ok(Present) => testHarnessNames(directory: directory, source: source, prefix: prefix, attempt: next),
    Ok(Missing) => Ok(TestHarnessNames(path: path, prefix: prefix)),
  }
}

function runTestCasesIn(binary: String, path: String, marker: String, cases: List<TestCase>, passed: Int, failed: Int): TestFileResult {
  return match cases {
    [] => TestFileRan(passed: passed, failed: failed),
    [selectedCase, ...rest] => match runTestCase(binary: binary, marker: marker, selectedCase: selectedCase) {
      TestCasePassed => {
        io.print(message: "PASS " + testDisplay(text: path) + ": " + testDisplay(text: selectedCase.name))
        produce runTestCasesIn(binary: binary, path: path, marker: marker, cases: rest, passed: match passed + 1 { Ok(next) => next, Err(_) => passed }, failed: failed)
      },
      TestCaseFailed(reason) => {
        io.print(message: "FAIL " + testDisplay(text: path) + ": " + testDisplay(text: selectedCase.name) + "\n" + util.join(parts: list.map(over: testSplit(contents: bytes.fromUtf8(of: reason), separator: bytes.fromUtf8(of: "\n"), at: 0, acc: []), transform: (line: String) => "    " + line), sep: "\n"))
        produce runTestCasesIn(binary: binary, path: path, marker: marker, cases: rest, passed: passed, failed: match failed + 1 { Ok(next) => next, Err(_) => failed })
      },
    },
  }
}

/// `return` is statement-only (E0841), so only statement positions can hold
/// one. Each operand becomes its `inspect` rendering through one generic
/// helper: every case then has the harness signature `() => String`, whatever
/// its success payload. A body that completes without `return` passes.
function testCaseFunction(prefix: String, selectedCase: TestCase): String {
  let outcome = prefix + "Outcome"
  let body = testReturnsInspected(outcome: outcome, items: selectedCase.body)
  let completed = if (testItemsExit(items: body) == Yes) {
    produce body
  } else {
    produce list.append(item: EReturn(
      inner: ECall(callee: EVar(name: outcome, span: diag.span(start: 0, end: 0)), args: [LabeledValue(label: Some("value"), value: EStr(value: "completed", span: diag.span(start: 0, end: 0)))], span: diag.span(start: 0, end: 0)),
      span: diag.span(start: 0, end: 0),
    ), onto: body)
  }
  return "\nexport function " + prefix + "Case" + util.intToString(n: selectedCase.index) + "(): String "
    + fmt.formatExpr(e: EBlock(items: completed, span: diag.span(start: 0, end: 0))) + "\n"
}

function testReturnsInspected(outcome: String, items: List<Expr>): List<Expr> {
  return list.map(over: items, transform: (item: Expr) => testReturnInspected(outcome: outcome, e: item))
}

function testReturnInspected(outcome: String, e: Expr): Expr {
  return match e {
    EReturn(inner: inner, span: span) => EReturn(
      inner: ECall(callee: EVar(name: outcome, span: span), args: [LabeledValue(label: Some("value"), value: inner)], span: span),
      span: span,
    ),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: span) => EIf(
      cond: cond,
      thenItems: testReturnsInspected(outcome: outcome, items: thenItems),
      elseItems: testReturnsInspected(outcome: outcome, items: elseItems),
      span: span,
    ),
    EMatch(scrut: scrut, arms: arms, span: span) => EMatch(
      scrut: scrut,
      arms: list.map(over: arms, transform: (arm: MatchArm) => MatchArm(pattern: arm.pattern, guard: arm.guard, body: testReturnInspected(outcome: outcome, e: arm.body))),
      span: span,
    ),
    EBlock(items: items, span: span) => EBlock(items: testReturnsInspected(outcome: outcome, items: items), span: span),
    _ => e,
  }
}

/// Whether the last statement of `items` leaves the body on every path.
function testItemsExit(items: List<Expr>): Pred {
  return match list.last(of: items) {
    None => No,
    Some(last) => testExprExits(e: last),
  }
}

function testExprExits(e: Expr): Pred {
  return match e {
    EReturn(inner: _, span: _) => Yes,
    EIf(cond: _, thenItems: thenItems, elseItems: elseItems, span: _) => if (testItemsExit(items: thenItems) == Yes && testItemsExit(items: elseItems) == Yes) { produce Yes } else { produce No },
    EMatch(scrut: _, arms: arms, span: _) => match arms {
      [] => No,
      _ => list.fold(over: arms, from: Yes, with: (all: Pred, arm: MatchArm) => if (all == Yes) { produce testExprExits(e: arm.body) } else { produce No }),
    },
    EBlock(items: items, span: _) => testItemsExit(items: items),
    _ => No,
  }
}

function testHarnessSource(fileName: String, prefix: String, marker: String, selected: List<TestCase>): String {
  let arms = list.fold(over: selected, from: "", with: (acc: String, selectedCase: TestCase) => acc
    + "    [_, \"" + util.intToString(n: selectedCase.index) + "\"] => Some(subject." + prefix + "Case" + util.intToString(n: selectedCase.index) + "()),\n")
  return "import \"posix:env\"\n"
    + "import \"posix:io\"\n"
    + "import \"uno:int\"\n"
    + "import \"uno:string\"\n"
    + "import \"file:./" + util.escapeLiteral(s: fileName) + "\" as subject\n"
    + "\n"
    + "function selectedOutcome(arguments: List<String>): Option<String> {\n"
    + "  return match arguments {\n"
    + arms
    + "    _ => None,\n"
    + "  }\n"
    + "}\n"
    + "\n"
    + "export function main(): Int {\n"
    + "  return match selectedOutcome(arguments: match env.args(unused: 0) { Ok(found) => found, Err(_) => [] }) {\n"
    + "    None => {\n"
    + "      io.eprint(message: \"uno test harness: expected one selected test index\")\n"
    + "      produce 2\n"
    + "    },\n"
    + "    Some(outcome) => {\n"
    + "      io.print(message: \"\\n" + util.escapeLiteral(s: marker) + "\" + int.toString(of: string.utf8ByteLength(of: outcome)) + \":\" + outcome)\n"
    + "      produce if (string.length(of: outcome) >= 4 && string.slice(of: outcome, from: 0, to: 4) == \"Err(\") {\n"
    + "        produce " + util.intToString(n: testErrExitCode) + "\n"
    + "      } else {\n"
    + "        produce 0\n"
    + "      }\n"
    + "    },\n"
    + "  }\n"
    + "}\n"
}

/// A test fails when its process ends before it returns or it returns an `Err`
/// (spec §13.1). The harness classifies the outcome and reports it through
/// its exit status; printed text is only shown, never trusted.
function runTestCase(binary: String, marker: String, selectedCase: TestCase): TestCaseOutcome {
  return match runCompilerCommand(
    cmd: binary, args: [util.intToString(n: selectedCase.index)], timeoutMilliseconds: testCaseTimeoutMilliseconds,
    stdoutBytes: 16777216, stderrBytes: 16777216,
    environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory, input: RunClosedInput,
  ) {
    Err(error) => TestCaseFailed(reason: "did not complete: " + error.message),
    Ok(Capture(status, outputBytes, errorBytes)) => {
      let code = compilerProcessExitCode(status: status)
      let stderr = testOutputText(contents: errorBytes)
      produce match testReportedOutcome(contents: outputBytes, marker: bytes.fromUtf8(of: "\n" + marker), at: 0) {
        Some(report) => if (code == 0) {
          produce TestCasePassed
        } else if (code == testErrExitCode) {
          let returned = testOutputText(contents: bytes.slice(of: outputBytes, from: report.start, to: report.end))
          produce TestCaseFailed(reason: "returned " + returned + testCapturedOutput(stdout: testOutputText(contents: bytes.slice(of: outputBytes, from: 0, to: report.marker)), stderr: stderr))
        } else {
          produce TestCaseFailed(reason: "exited with status " + util.intToString(n: code) + testCapturedOutput(stdout: testOutputText(contents: outputBytes), stderr: stderr))
        },
        None => TestCaseFailed(reason: match util.startsWith(s: stderr, prefix: "uno panic: ") {
          Yes => "stopped by the runtime",
          No => "exited with status " + util.intToString(n: code) + " before returning",
        } + testCapturedOutput(stdout: testOutputText(contents: outputBytes), stderr: stderr)),
      }
    },
  }
}

/// Where the harness's final `<marker><byte length>:<outcome>\n` begins and
/// where its outcome lies. Only the occurrence whose length accounts for the
/// rest of stdout exactly is the harness's own report.
type TestReport = TestReport(marker: Int, start: Int, end: Int)

function testReportedOutcome(contents: Bytes, marker: Bytes, at: Int): Option<TestReport> {
  let total = bytes.length(of: contents)
  return match bytes.indexOf(in: contents, needle: marker, from: at) {
    None => None,
    Some(found) => {
      let digits = match found + bytes.length(of: marker) { Ok(value) => value, Err(_) => found }
      let next = match found + 1 { Ok(value) => value, Err(_) => found }
      produce match bytes.indexOf(in: contents, needle: bytes.fromUtf8(of: ":"), from: digits) {
        None => None,
        Some(colon) => match util.parseIntDecimal(s: testOutputText(contents: bytes.slice(of: contents, from: digits, to: colon))) {
          Err(_) => testReportedOutcome(contents: contents, marker: marker, at: next),
          Ok(length) => {
            let start = match colon + 1 { Ok(value) => value, Err(_) => colon }
            let end = match start + length { Ok(value) => value, Err(_) => start }
            produce if (length >= 0 && match end + 1 { Ok(value) => value == total, Err(_) => false }) {
              produce Some(TestReport(marker: found, start: start, end: end))
            } else {
              produce testReportedOutcome(contents: contents, marker: marker, at: next)
            }
          },
        },
      }
    },
  }
}

function testOutputText(contents: Bytes): String {
  return match bytes.toUtf8(of: contents) {
    Some(text) => text,
    None => "<" + util.intToString(n: bytes.length(of: contents)) + " bytes of non-UTF-8 output>",
  }
}

function testCapturedOutput(stdout: String, stderr: String): String {
  let out = if (string.length(of: stdout) == 0) { produce "" } else { produce "\nstdout:\n" + stdout }
  return if (string.length(of: stderr) == 0) { produce out } else { produce out + "\nstderr:\n" + stderr }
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

function ensureDir(dir: String): Int {
  let run = runCompilerCommand(cmd: "mkdir", args: ["-p", dir], timeoutMilliseconds: 300000, stdoutBytes: 4194304, stderrBytes: 4194304,
      environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory, input: RunClosedInput,
    )
  return match run {
    Err(e) => {
      io.eprint(message: "error: mkdir: " + e.message)
      produce 2
    },
    Ok(Capture(status, _, errorBytes)) => {
      let exitCode = compilerProcessExitCode(status: status)
      let stderr = compilerProcessOutputText(contents: errorBytes, operation: "process stderr")
      produce if (exitCode == 0) {
      produce 0
    } else {
      io.eprint(message: stderr)
      produce 2
    }
    },
  }
}

function emitWebGraph(mods: List<LoadedModule>, outDir: String, entryPath: String): Int {
  return match prepareWebDeclarations(remaining: list.reverse(of: mods), allMods: mods, entryPath: entryPath, demanded: [], acc: []) {
    Err(error) => { io.eprint(message: "error: web declaration preparation: " + error.message)
      produce 2
    },
    Ok(prepared) => emitPreparedWebGraph(mods: prepared, allMods: mods, outDir: outDir, entryPath: entryPath),
  }
}

type WebDeclarationError = WebDeclarationError(message: String)

/// Modules arrive dependencies-first; walking them in reverse visits every
/// importer before the modules it imports, so each module knows whether any
/// reached importer code uses its namespace before its own exports are seeded.
function prepareWebDeclarations(
  remaining: List<LoadedModule>,
  allMods: List<LoadedModule>,
  entryPath: String,
  demanded: List<String>,
  acc: List<LoadedModule>,
): Result<List<LoadedModule>, WebDeclarationError> {
  return match remaining {
    [] => Ok(acc),
    [loaded, ...rest] => match loaded.webImplementation {
      SourceImplementation => {
        let exportsDemanded = if (loaded.path == entryPath || nameListed(names: demanded, name: loaded.path) == Yes) { produce Yes } else { produce No }
        let module = try match check.lowerModuleForWebCodegenWithImports(
          module: loaded.module,
          functions: modules.importedFunctionsFor(imports: loaded.module.imports, fromPath: loaded.path, loaded: allMods),
          subsets: modules.importedSubsetsFor(imports: loaded.module.imports, fromPath: loaded.path, loaded: allMods),
          exportsDemanded: exportsDemanded,
        ) {
          Err(error) => Err(WebDeclarationError(message: loaded.path + ": " + error.message)),
          Ok(module) => Ok(module),
        }
        produce prepareWebDeclarations(
          remaining: rest,
          allMods: allMods,
          entryPath: entryPath,
          demanded: demandedEdges(edges: modules.importEdges(imports: loaded.module.imports, fromPath: loaded.path), decls: module.decls, acc: demanded),
          acc: list.prepend(item: LoadedModule(path: loaded.path, source: loaded.source, module: module, webImplementation: loaded.webImplementation), onto: acc),
        )
      },
      // A runtime-implemented module conservatively demands everything it imports.
      _ => prepareWebDeclarations(
        remaining: rest,
        allMods: allMods,
        entryPath: entryPath,
        demanded: allEdgePaths(edges: modules.importEdges(imports: loaded.module.imports, fromPath: loaded.path), acc: demanded),
        acc: list.prepend(item: loaded, onto: acc),
      ),
    },
  }
}

function demandedEdges(edges: List<ImportEdge>, decls: List<Decl>, acc: List<String>): List<String> {
  return match edges {
    [] => acc,
    [edge, ...rest] => demandedEdges(edges: rest, decls: decls, acc: if (edgeUsed(names: edge.names, decls: decls) == Yes) {
      produce list.prepend(item: edge.path, onto: acc)
    } else {
      produce acc
    }),
  }
}

function edgeUsed(names: List<String>, decls: List<Decl>): Pred {
  return match names {
    [] => No,
    [name, ...rest] => if (check.runtimeUsesName(decls: decls, name: name) == Yes) { produce Yes } else { produce edgeUsed(names: rest, decls: decls) },
  }
}

function allEdgePaths(edges: List<ImportEdge>, acc: List<String>): List<String> {
  return match edges {
    [] => acc,
    [edge, ...rest] => allEdgePaths(edges: rest, acc: list.prepend(item: edge.path, onto: acc)),
  }
}

function nameListed(names: List<String>, name: String): Pred {
  return match list.find(in: names, item: name) { Some(_) => Yes, None => No }
}

function emitPreparedWebGraph(mods: List<LoadedModule>, allMods: List<LoadedModule>, outDir: String, entryPath: String): Int {
  return match modules.webSourceRoot(entryPath: entryPath, loaded: mods) {
    Err(error) => { io.eprint(message: "error: web module layout: " + error.message)
      produce 2
    },
    Ok(sourceRoot) => match webManifest.prepare(entryPath: entryPath, sourceRoot: sourceRoot, loaded: mods) {
      Err(error) => { io.eprint(message: "error: web artifact manifest: " + error.message)
        produce 2
      },
      Ok(prepared) => match webManifest.encode(prepared: prepared) {
        Err(error) => { io.eprint(message: "error: web artifact manifest: " + error.message)
          produce 2
        },
        Ok(manifest) => {
          // Preparation and serialization finish before any artifact directory.
          let runtimeDir = outDir + "/runtime"
          let made = ensureDir(dir: runtimeDir)
          produce if (made != 0) { produce made } else {
            let copied = copyWebRuntime(runtimeDir: runtimeDir)
            produce if (copied != 0) { produce copied } else {
              let externs = copyPreparedExterns(files: webManifest.externFiles(prepared: prepared), outDir: outDir)
              produce if (externs != 0) { produce externs } else {
                let emitted = emitWebGraphGo(sourceRoot: sourceRoot, mods: mods, allMods: allMods, outDir: outDir, entryPath: entryPath, code: 0, prepared: prepared)
                produce if (emitted != 0) { produce emitted } else {
                  produce match hostFs.writeText(file: outDir + "/uno-web.json", contents: manifest) {
                    Err(error) => { io.eprint(message: "error: web artifact manifest write: " + error.message)
                      produce 2
                    },
                    Ok(_) => 0,
                  }
                }
              }
            }
          }
        },
      },
    },
  }
}

function copyPreparedExterns(files: List<ExternFile>, outDir: String): Int {
  return match files {
    [] => 0,
    [file, ...rest] => {
      let output = outDir + "/" + file.output
      let made = ensureDir(dir: parentDir(path: output))
      produce if (made != 0) { produce made } else {
        produce match hostFs.writeBytes(file: output, contents: webManifest.externContents(file: file)) {
          Err(error) => { io.eprint(message: "error: write prepared web extern `" + file.source + "` to `" + output + "`: " + error.message)
            produce 2
          },
          Ok(_) => copyPreparedExterns(files: rest, outDir: outDir),
        }
      }
    },
  }
}

function makeUserWritable(directory: String): Int {
  return match runCompilerCommand(
    cmd: "chmod", args: ["-R", "u+w", "--", directory], timeoutMilliseconds: 60000, stdoutBytes: 65536, stderrBytes: 65536,
    environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory, input: RunClosedInput,
  ) {
    Err(e) => {
      io.eprint(message: "error: make web runtime writable: " + e.message)
      produce 2
    },
    Ok(Capture(status, _, errorBytes)) => if (compilerProcessExitCode(status: status) == 0) { produce 0 } else {
      io.eprint(message: "error: make web runtime writable: " + compilerProcessOutputText(contents: errorBytes, operation: "process stderr"))
      produce 2
    },
  }
}

function copyWebRuntime(runtimeDir: String): Int {
  let shared = runCompilerCommand(
    cmd: "cp",
    args: [
      modules.libraryPath(relative: "runtime/uno_runtime.mjs"),
      runtimeDir + "/uno_runtime.mjs",
    ], timeoutMilliseconds: 300000, stdoutBytes: 4194304, stderrBytes: 4194304,
      environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory, input: RunClosedInput,
    )
  return match shared {
    Err(e) => {
      io.eprint(message: "error: copy web runtime: " + e.message)
      produce 2
    },
    Ok(Capture(status, _, errorBytes)) => {
      let exitCode = compilerProcessExitCode(status: status)
      let stderr = compilerProcessOutputText(contents: errorBytes, operation: "process stderr")
      produce if (exitCode != 0) {
      io.eprint(message: "error: copy web runtime: " + stderr)
      produce 2
    } else {
      let made = ensureDir(dir: runtimeDir + "/std")
      if (made != 0) {
        produce made
      } else {
        let std = runCompilerCommand(
          cmd: "cp",
          args: [
            "-R",
            modules.libraryPath(relative: "runtime/std/."),
            runtimeDir + "/std",
          ], timeoutMilliseconds: 300000, stdoutBytes: 4194304, stderrBytes: 4194304,
      environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory, input: RunClosedInput,
    )
        produce match std {
          Err(e) => {
            io.eprint(message: "error: copy portable web runtime: " + e.message)
            produce 2
          },
          Ok(Capture(status, _, errorBytes)) => {
      let exitCode = compilerProcessExitCode(status: status)
      let stderr = compilerProcessOutputText(contents: errorBytes, operation: "process stderr")
      produce if (exitCode == 0) {
            // Emitted artifacts belong to the user even when the installed
            // distribution is read-only; `cp -R` copies its permission bits.
            produce makeUserWritable(directory: runtimeDir)
          } else {
            io.eprint(message: "error: copy portable web runtime: " + stderr)
            produce 2
          }
    },
        }
      }
    }
    },
  }
}

function emitWebGraphGo(
  sourceRoot: String,
  mods: List<LoadedModule>,
  allMods: List<LoadedModule>,
  outDir: String,
  entryPath: String,
  code: Int,
  prepared: Prepared,
): Int {
  return match mods {
    [] => {
      io.print(message: "build: web → " + outDir)
      produce code
    },
    [m, ...rest] => if (match m.webImplementation { SourceImplementation => false, CanonicalRuntime(path: _) | OptimizedWebRuntime(path: _) => true }) {
      produce emitWebGraphGo(
        sourceRoot: sourceRoot, mods: rest, allMods: allMods,
        outDir: outDir, entryPath: entryPath, code: code, prepared: prepared,
      )
    } else {
      produce match jsLayout(path: m.path, outDir: outDir, entryPath: entryPath, sourceRoot: sourceRoot) {
        Err(error) => {
          io.eprint(message: "error: web output for " + m.path + ": " + error.message)
          produce 2
        },
        Ok(layout) => {
          let made = ensureDir(dir: layout.dir)
          if (made != 0) {
            produce made
          } else {
              produce match emitJs.emitModuleWithImports(
                module: m.module, sourcePath: m.path,
                loaded: allMods, externs: prepared,
                entryPath: entryPath, sourceRoot: sourceRoot,
                runtimePrefix: layout.runtimePrefix,
                functions: modules.importedFunctionsFor(
                  imports: m.module.imports, fromPath: m.path, loaded: allMods,
                ),
              ) {
                Err(error) => {
                  io.eprint(message: "error: web emission for " + m.path + ": " + error.message)
                  produce 2
                },
                Ok(body) => match hostFs.writeText(file: layout.file, contents: body) {
                  Err(error) => {
                    io.eprint(message: "error: " + error.message)
                    produce 2
                  },
                  Ok(_) => {
                    io.print(message: layout.file + ": emitted")
                    produce emitWebGraphGo(
                      sourceRoot: sourceRoot, mods: rest, allMods: allMods,
                      outDir: outDir, entryPath: entryPath, code: code, prepared: prepared,
                    )
                  },
                },
              }
          }
        },
      }
    },
  }
}

type JsLayout = JsLayout(
  file: String,
  dir: String,
  runtimePrefix: String,
)

function jsLayout(
  path: String,
  outDir: String,
  entryPath: String,
  sourceRoot: String,
): Result<JsLayout, SystemError> {
  let relative = try modules.webModulePath(
    path: path,
    entryPath: entryPath,
    sourceRoot: sourceRoot,
  )
  let depth = slashCount(s: relative, i: 0, count: 0)
  let rootPrefix = if (depth == 0) {
    produce "./"
  } else {
    produce runtimeUp(depth: depth, acc: "")
  }
  let file = outDir + "/" + relative
  return Ok(JsLayout(
    file: file,
    dir: parentDir(path: file),
    runtimePrefix: rootPrefix + "runtime",
  ))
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

// Every command consumes the same target snapshot as LLVM emission.
function linuxFastLinkerArgs(selectedTarget: Target): List<String> {
  return if (util.contains(s: nativeTarget.triple(of: selectedTarget), needle: "linux") == Yes) {
    produce match hostFs.presence(file: "/usr/bin/ld.lld") {
      Ok(Present) => ["-fuse-ld=lld"],
      _ => [],
    }
  } else {
    produce []
  }
}

/// Release links use ThinLTO so the linker can inline small runtime and
/// standard-library helpers across LLVM units and the adapter C. Bitcode must
/// be read by the lld of the same LLVM installation, so ThinLTO is enabled only
/// on Linux when the selected clang has a sibling `ld.lld` (which `-fuse-ld=lld`
/// resolves before PATH); otherwise units stay
/// ordinary objects. `fast` never uses it. The flag is part of every cached
/// object's key and of every recorded link argument list.
function releaseLtoArgs(clang: String, selectedTarget: Target, profile: NativeProfile): List<String> {
  return match profile {
    NativeFast => [],
    NativeRelease => match linuxFastLinkerArgs(selectedTarget: selectedTarget) {
      [] => [],
      _ => match hostFs.presence(file: parentDir(path: clang) + "/ld.lld") {
        Ok(Present) => ["-flto=thin"],
        _ => [],
      },
    },
  }
}

/// Link-side ThinLTO arguments. Uno lowers guaranteed tail calls to
/// `musttail`; once LTO internalizes a callee, interprocedural signature
/// rewriting can give it a return type that no longer matches its musttail
/// caller (LLVM 19: "cannot guarantee tail call due to mismatched return
/// types"). Symbols therefore stay external, which keeps cross-unit importing
/// and inlining but leaves every tail-call signature intact.
function releaseLtoLinkArgs(clang: String, selectedTarget: Target, profile: NativeProfile): List<String> {
  return match releaseLtoArgs(clang: clang, selectedTarget: selectedTarget, profile: profile) {
    [] => [],
    compileArgs => prependStrings(values: compileArgs, onto: ["-Wl,-mllvm,-enable-lto-internalization=false"]),
  }
}

function clangLinkArgs(clang: String, llFile: String, externCFile: String, binFile: String, selectedTarget: Target, profile: NativeProfile): List<String> {
  return prependStrings(
    values: prependStrings(
      values: releaseLtoLinkArgs(clang: clang, selectedTarget: selectedTarget, profile: profile),
      onto: linuxFastLinkerArgs(selectedTarget: selectedTarget),
    ),
    onto: [
      nativeOptimizationFlag(profile: profile),
      "-DUNO_OFFSET_LIST_VIEWS=1",
      "-ffunction-sections",
      "-fdata-sections",
      "-target",
      nativeTarget.triple(of: selectedTarget),
      "-Wno-override-module",
      nativeTarget.deadCodeLinkFlag(of: selectedTarget),
      "-o",
      binFile,
      llFile,
      externCFile,
      "-I",
      ".",
      "-lpthread",
      "-lutil",
      "-lm",
    ],
  )
}

function clangCompileUnitArgs(clang: String, unit: LlvmUnit, selectedTarget: Target, profile: NativeProfile): List<String> {
  return prependStrings(
    values: clangIrFlags(clang: clang, selectedTarget: selectedTarget, profile: profile),
    onto: ["-c", "-o", llvmUnitObjectFile(unit: unit), llvmUnitIrFile(unit: unit)],
  )
}

/// Flags that compile one unit of IR, whichever file it is in.
function clangIrFlags(clang: String, selectedTarget: Target, profile: NativeProfile): List<String> {
  return prependStrings(values: releaseLtoArgs(clang: clang, selectedTarget: selectedTarget, profile: profile), onto: [
    nativeOptimizationFlag(profile: profile),
    "-ffunction-sections",
    "-fdata-sections",
    "-target",
    nativeTarget.triple(of: selectedTarget),
    "-Wno-override-module",
  ])
}

/// Arguments that preprocess or compile the generated adapter C exactly as the
/// whole-program link does.
function clangAdapterFlags(clang: String, selectedTarget: Target, profile: NativeProfile): List<String> {
  return prependStrings(values: releaseLtoArgs(clang: clang, selectedTarget: selectedTarget, profile: profile), onto: [
    nativeOptimizationFlag(profile: profile),
    "-DUNO_OFFSET_LIST_VIEWS=1",
    "-ffunction-sections",
    "-fdata-sections",
    "-target",
    nativeTarget.triple(of: selectedTarget),
    "-I",
    ".",
  ])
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
  clang: String,
  selectedTarget: Target,
  units: List<LlvmUnit>,
  externCFile: String,
  binFile: String,
  profile: NativeProfile,
): List<String> {
  return prependStrings(
    values: prependStrings(
      values: prependStrings(
        values: releaseLtoLinkArgs(clang: clang, selectedTarget: selectedTarget, profile: profile),
        onto: linuxFastLinkerArgs(selectedTarget: selectedTarget),
      ),
      onto: [
        // This link step also compiles the generated POSIX adapter/runtime C
        // with the same profile as the single-unit clang path.
        nativeOptimizationFlag(profile: profile),
        "-DUNO_OFFSET_LIST_VIEWS=1",
        "-ffunction-sections",
        "-fdata-sections",
        "-target",
        nativeTarget.triple(of: selectedTarget),
        nativeTarget.deadCodeLinkFlag(of: selectedTarget),
        "-o",
        binFile,
      ],
    ),
    onto: prependObjectFiles(units: units, onto: [
      externCFile,
      "-I",
      ".",
      "-lpthread",
      "-lutil",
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
function resolveLlvmOpt(): LlvmOptResolution {
  return match env.get(name: "UNO_OPT_BIN") {
    Err(error) => LlvmOptUnavailable(message: error.message),
    Ok(Some(configured)) => if (string.length(of: configured) == 0) {
      produce LlvmOptUnavailable(message: "UNO_OPT_BIN is set but empty")
    } else {
      produce requireConfiguredLlvmOpt(path: configured)
    },
    Ok(None) => findDefaultLlvmOpt(candidates: [
      "/home/linuxbrew/.linuxbrew/opt/llvm/bin/opt",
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

type LlvmToolchain = LlvmToolchain(opt: String, clang: String)
type LlvmToolchainResolution =
  | LlvmToolchainResolved(toolchain: LlvmToolchain)
  | LlvmToolchainUnavailable(message: String)

function resolveLlvmToolchain(): LlvmToolchainResolution {
  return match resolveLlvmOpt() {
    LlvmOptUnavailable(message) => LlvmToolchainUnavailable(message: message),
    LlvmOptResolved(opt) => match env.get(name: "UNO_CLANG_BIN") {
      Err(error) => LlvmToolchainUnavailable(message: error.message),
      Ok(Some("")) => LlvmToolchainUnavailable(message: "UNO_CLANG_BIN is set but empty"),
      Ok(Some(clang)) => toolchainWith(opt: opt, clang: clang),
      Ok(None) => toolchainWith(opt: opt, clang: parentDir(path: opt) + "/clang"),
    },
  }
}

function toolchainWith(opt: String, clang: String): LlvmToolchainResolution {
  return match llvmCompileCommand(clang: clang, values: []) {
    Err(LlvmCompileCommandError(message)) => LlvmToolchainUnavailable(message: message),
    Ok(_) => LlvmToolchainResolved(toolchain: LlvmToolchain(opt: opt, clang: clang)),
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
function verifyLlvmFile(llFile: String, opt: String): Int {
  return match posixPath.fromString(value: opt) {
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
  selectedTarget: Target,
  units: List<LlvmUnit>,
  clang: String,
  profile: NativeProfile,
  reversed: List<LlvmCompileJob>,
): List<LlvmCompileJob> {
  return match units {
    [] => list.reverse(of: reversed),
    [unit, ...rest] => llvmCompileJobs(
      selectedTarget: selectedTarget,
      units: rest,
      clang: clang,
      profile: profile,
      reversed: list.prepend(item: LlvmCompileJob(clang: clang, unit: unit, target: selectedTarget, profile: profile), onto: reversed),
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
      Err(_) => index,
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
    values: clangCompileUnitArgs(clang: job.clang, unit: job.unit, selectedTarget: job.target, profile: job.profile),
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

function llvmCompileCommand(clang: String, values: List<String>): Result<Command, LlvmCompileCommandError> {
  return match process.command(program: clang, arguments: values) {
    Err(error) => Err(LlvmCompileCommandError(message: "invalid clang command: " + error.message)),
    Ok(command) => Ok(command),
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

function runClangLink(
  clang: String,
  args: List<String>,
  operation: String,
): Int {
  let run = runCompilerCommand(cmd: clang, args: args, timeoutMilliseconds: 300000, stdoutBytes: 4194304, stderrBytes: 4194304,
      environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory, input: RunClosedInput,
    )
  return match run {
    Err(error) => {
      io.eprint(message: "error: " + operation + " clang spawn: " + error.message)
      produce 2
    },
    Ok(Capture(status, _, errorBytes)) => {
      let exitCode = compilerProcessExitCode(status: status)
      let stderr = compilerProcessOutputText(contents: errorBytes, operation: "process stderr")
      produce if (exitCode == 0) {
        produce 0
      } else {
        io.eprint(message: stderr)
        produce 2
      }
    },
  }
}

function compilePartitionedLlvm(
  selectedTarget: Target,
  clang: String,
  llFile: String,
  externCFile: String,
  binFile: String,
  unitCount: Int,
  profile: NativeProfile,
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
      let jobs = llvmCompileJobs(units: units, clang: clang, profile: profile, reversed: [], selectedTarget: selectedTarget)
      produce match runCompilerBatch(
        jobs: jobs,
        operation: compileLlvmUnit,
        lanes: unitCount,
      ) {
        Err(code) => {
          io.eprint(message: "error: LLVM compile batch failed with code " + int.toString(of: code))
          produce 2
        },
        Ok(outcomes) => if (reportLlvmCompileOutcomes(
          outcomes: outcomes,
          failed: No,
        ) == Yes) {
          produce 2
        } else {
          let linked = runClangLink(
            clang: clang,
            args: clangObjectLinkArgs(
              clang: clang,
              selectedTarget: selectedTarget,
              units: units,
              externCFile: externCFile,
              binFile: binFile,
              profile: profile,
            ),
            operation: "pipeline.compilePartitionedLlvm.link",
          )
          // Remove temporary per-unit IR and object files once linked so
          // cache publication and artifact copy do not duplicate them.
          match runCompilerCommand(
            cmd: "rm",
            args: ["-rf", "--", objectDirectory],
            timeoutMilliseconds: 300000,
            stdoutBytes: 65536,
            stderrBytes: 65536,
            environment: InheritEnvironment,
            workingDirectory: InheritWorkingDirectory,
            input: RunClosedInput,
          ) {
            Ok(_) => void,
            Err(_) => void,
          }
          produce linked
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
    let next = lspRefreshAnalyses(state: removed, workspace: removed, library: match removed {
      LspEmpty => [],
      LspDocument(uri: openUri, text: openText, version: _, analysis: _, rest: _) => lspLibraryModules(
        path: uriToPath(uri: openUri), source: openText, workspace: removed,
      ),
    })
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
  let library = lspLibraryModules(
    path: if (path == "") { produce "buffer.uno" } else { produce path },
    source: text,
    workspace: without,
  )
  let analysis = lspAnalyzeSource(
    path: if (path == "") { produce "buffer.uno" } else { produce path },
    source: text,
    workspace: without,
    library: library,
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
      rest: lspRefreshAnalyses(state: without, workspace: inserted, library: library),
    ),
  }
}

function lspRefreshAnalyses(state: LspState, workspace: LspState, library: List<LoadedModule>): LspState {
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
          library: library,
        ),
        rest: lspRefreshAnalyses(state: rest, workspace: workspace, library: library),
      )
    },
  }
}

/// Standard-library modules for one editor step: every library module an
/// open document's analysis already parsed this session, plus any the edited
/// document's graph adds. Library files are an installed distribution and are
/// parsed once per language-server session.
function lspLibraryModules(path: String, source: String, workspace: LspState): List<LoadedModule> {
  return libraryOnly(loaded: modules.loadImportGraphWithOverlays(
    entryPath: path,
    overlays: list.prepend(item: SourceOverlay(path: path, source: source), onto: lspOverlays(state: workspace, skipPath: path, acc: [])),
    preloaded: lspCachedLibrary(state: workspace, acc: []),
  ).modules)
}

function lspCachedLibrary(state: LspState, acc: List<LoadedModule>): List<LoadedModule> {
  return match state {
    LspEmpty => acc,
    LspDocument(uri: _, text: _, version: _, analysis: analysis, rest: rest) => lspCachedLibrary(
      state: rest,
      acc: mergeLibrary(items: analysis.library, acc: acc),
    ),
  }
}

function mergeLibrary(items: List<LoadedModule>, acc: List<LoadedModule>): List<LoadedModule> {
  return match items {
    [] => acc,
    [module, ...rest] => mergeLibrary(items: rest, acc: if (libraryListed(items: acc, path: module.path) == Yes) {
      produce acc
    } else {
      produce list.append(item: module, onto: acc)
    }),
  }
}

function libraryListed(items: List<LoadedModule>, path: String): Pred {
  return match items {
    [] => No,
    [module, ...rest] => if (module.path == path) { produce Yes } else { produce libraryListed(items: rest, path: path) },
  }
}

function libraryOnly(loaded: List<LoadedModule>): List<LoadedModule> {
  let prefix = modules.libraryPath(relative: "std/")
  return list.filter(
    over: loaded,
    where: (module: LoadedModule) => if (util.startsWith(s: module.path, prefix: prefix) == Yes) { produce Keep } else { produce Drop },
  )
}

function lspAnalyzeSource(
  path: String,
  source: String,
  workspace: LspState,
  library: List<LoadedModule>,
): CheckReport {
  let lexed = lexer.lex(source: source)
  let tokenCount = match list.length(of: lexed.tokens) { Ok(v) => v, Err(_) => 0 }
  return match lexed.diagnostics {
    [_, ..._] => CheckReport(
      report: diag.renderAll(path: path, source: source, diags: lexed.diagnostics),
      tokenCount: tokenCount,
      module: None,
      diagnostics: lexed.diagnostics,
      library: [],
    ),
    [] => {
      let parsed = parser.parse(tokens: lexed.tokens)
      produce match parsed.diagnostics {
        [_, ..._] => CheckReport(
          report: diag.renderAll(path: path, source: source, diags: parsed.diagnostics),
          tokenCount: tokenCount,
          module: Some(parsed.module),
          diagnostics: parsed.diagnostics,
          library: [],
        ),
        [] => {
          // Imported interfaces come from the document's real import graph,
          // with every open buffer overriding disk, as `uno check` loads it.
          // Load failures (a missing module, a dependency that does not parse)
          // are reported on the importing line and, as in `uno check`, stop
          // checking so they do not cascade into unbound-name errors.
          let graph = modules.loadImportGraphWithOverlays(
            entryPath: path,
            overlays: list.prepend(
              item: SourceOverlay(path: path, source: source),
              onto: lspOverlays(state: workspace, skipPath: path, acc: []),
            ),
            preloaded: library,
          )
          let lspLoaded = graph.modules
          let diagnostics = match graph.diagnostics {
            [] => check.checkModuleIn(
              moduleIdentity: modules.nominalOwner(path: path),
              module: parsed.module,
              importDiags: modules.importDiagnostics(imports: parsed.module.imports, fromPath: path, loaded: lspLoaded),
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
            ).diagnostics,
            loadErrors => modules.importLoadDiagnostics(imports: parsed.module.imports, fromPath: path, messages: loadErrors),
          }
          let report = match diagnostics {
            [] => "",
            _ => diag.renderAll(path: path, source: source, diags: diagnostics),
          }
          produce CheckReport(
            report: report,
            tokenCount: tokenCount,
            module: Some(parsed.module),
            diagnostics: diagnostics,
            library: libraryOnly(loaded: lspLoaded),
          )
        },
      }
    },
  }
}

function lspOverlays(
  state: LspState,
  skipPath: String,
  acc: List<SourceOverlay>,
): List<SourceOverlay> {
  return match state {
    LspEmpty => acc,
    LspDocument(uri: uri, text: source, version: _, analysis: _, rest: rest) => {
      let path = uriToPath(uri: uri)
      produce lspOverlays(
        state: rest,
        skipPath: skipPath,
        acc: if (path == skipPath) { produce acc } else { produce list.append(item: SourceOverlay(path: path, source: source), onto: acc) },
      )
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
            item: LoadedModule(path: path, source: source, module: module, webImplementation: SourceImplementation),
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
      linear: _,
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
              produce Some(previous)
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
  return match modules.importedSourcePath(importPath: importPath, fromPath: fromPath) {
    Some(path) => path,
    None => "",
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
          None => Some(now),
          Some(old) => if (now.start >= old.start && now.end <= old.end) {
            produce Some(now)
          } else {
            produce Some(old)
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
            None => Some(now),
            Some(old) => if (now.keyword.start >= old.keyword.start && now.end <= old.end) {
              produce Some(now)
            } else {
              produce Some(old)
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
            produce Some(old)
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
    || name == "test" || name == "inspect" || name == "true"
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
      "test", "inspect", "true", "false", "void", "private",
    ],
    acc: "",
  )
  let member = lspMemberContext(source: source, offset: offset)
  let items = match member {
    Some(context) => lspMemberCompletions(state: state, uri: uri, context: context, source: source, offset: offset),
    None => match lspAnalysisFor(state: state, uri: uri, source: source) {
    None => keywords,
    Some(checked) => match checked.module {
      None => keywords,
      Some(module) => {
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

/// `optional` is set for `?.`, which reads through an `Option`.
type LspMemberContext = LspMemberContext(base: String, partial: String, optional: Pred)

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
      // `?.` is one token: a `?` separated from the dot is not optional access.
      let optional = dot > 0 && util.charAt(
        s: source,
        i: match dot - 1 { Ok(v) => v, Err(_) => 0 },
      ) == "?"
      let baseEnd = if (optional) {
        produce lspSkipSpaceBack(
          source: source,
          i: match dot - 1 { Ok(v) => v, Err(_) => 0 },
        )
      } else {
        produce lspSkipSpaceBack(source: source, i: dot)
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
            optional: if (optional) { produce Yes } else { produce No },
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

/// Completion runs on an unfinished edit: a bare `r.` gets a placeholder
/// member so the buffer still parses, and imported interfaces load from each
/// import's own graph, so a syntax error elsewhere in this buffer cannot hide
/// them.
function lspMemberCompletions(
  state: LspState,
  uri: String,
  context: LspMemberContext,
  source: String,
  offset: Int,
): String {
  let path = uriToPath(uri: uri)
  let repaired = if (context.partial == "") {
    produce string.slice(of: source, from: 0, to: offset) + "unoCompletionMember" + string.slice(of: source, from: offset, to: string.length(of: source))
  } else {
    produce source
  }
  let module = parser.parse(tokens: lexer.lex(source: repaired).tokens).module
  return match lspImportedModulePath(base: context.base, imports: module.imports) {
    Some(importPath) => lspModuleExportCompletions(
      state: state,
      fromPath: path,
      path: importPath,
    ),
    None => {
      let loaded = list.fold(over: module.imports, from: [], with: (acc: List<LoadedModule>, imp: Import) => {
        let sourcePath = lspImportSourcePath(fromPath: path, importPath: match imp {
          ImpPlain(path: importPath, span: _) | ImpAlias(path: importPath, name: _, span: _) | ImpNamed(path: importPath, items: _, span: _) => importPath,
        })
        produce if (sourcePath == "" || libraryListed(items: acc, path: sourcePath) == Yes) {
          produce acc
        } else {
          produce mergeLibrary(items: modules.loadImportGraphWithOverlays(
            entryPath: sourcePath,
            overlays: lspOverlays(state: state, skipPath: path, acc: []),
            preloaded: mergeLibrary(items: lspCachedLibrary(state: state, acc: []), acc: acc),
          ).modules, acc: acc)
        }
      })
      let functions = modules.importedFunctionsFor(imports: module.imports, fromPath: path, loaded: loaded)
      let functionName = lspFunctionNameAt(source: repaired, offset: offset)
      // Plain `.` on an `Option` is E0311 and `?.` on anything else is E0401.
      let throughOption = match check.inferredBindingTypeAt(module: module, functions: functions, functionName: functionName, bindingName: context.base, offset: offset) {
        Some(shown) => util.startsWith(s: shown, prefix: "Option<") == Yes,
        None => false,
      }
      produce if (throughOption != (context.optional == Yes)) {
        produce ""
      } else {
        produce match check.inferredBindingNominalTypeAt(module: module, functions: functions, functionName: functionName, bindingName: context.base, offset: offset) {
          Some(typeName) => lspFieldCompletions(module: module, fromPath: path, loaded: loaded, typeName: typeName),
          None => match lspBindingTypeName(name: context.base, decls: module.decls, source: repaired, offset: offset) {
            Some(typeName) => lspFieldCompletions(module: module, fromPath: path, loaded: loaded, typeName: typeName),
            None => "",
          },
        }
      }
    },
  }
}

/// Offer exactly the fields `uno check` lets this module read (E0601, E0634).
/// A checker nominal `owner::Name` names its defining module; an unqualified
/// name is a local type or a named type import.
function lspFieldCompletions(module: Module, fromPath: String, loaded: List<LoadedModule>, typeName: String): String {
  return match lspNominalSeparator(name: typeName, at: 0, found: None) {
    Some(at) => lspImportedTypeFields(
      owner: Some(string.slice(of: typeName, from: 0, to: at)),
      path: "",
      loaded: loaded,
      typeName: string.slice(of: typeName, from: match at + 2 { Ok(start) => start, Err(_) => at }, to: string.length(of: typeName)),
    ),
    None => match lspTypeFields(decls: module.decls, allDecls: module.decls, typeName: typeName, sameModule: Yes) {
      Some(items) => items,
      None => match lspNamedTypeImportPath(imports: module.imports, typeName: typeName) {
        None => "",
        Some(importPath) => lspImportedTypeFields(
          owner: None,
          path: lspImportSourcePath(fromPath: fromPath, importPath: importPath),
          loaded: loaded,
          typeName: typeName,
        ),
      },
    },
  }
}

/// Another module's type: its private fields are never offered.
function lspImportedTypeFields(owner: Option<String>, path: String, loaded: List<LoadedModule>, typeName: String): String {
  return match list.fold(over: loaded, from: None, with: (found: Option<LoadedModule>, candidate: LoadedModule) => match found {
    Some(value) => Some(value),
    // A checker identity is a library specifier or a source path.
    None => if (match owner {
      Some(identity) => modules.nominalOwner(path: candidate.path) == identity || candidate.path == identity,
      None => candidate.path == path,
    }) {
      produce Some(candidate)
    } else {
      produce None
    },
  }) {
    None => "",
    Some(defining) => match lspTypeFields(decls: defining.module.decls, allDecls: defining.module.decls, typeName: typeName, sameModule: No) {
      Some(items) => items,
      None => "",
    },
  }
}

/// `None` when `decls` does not declare `typeName`. Only a single-constructor
/// shape, a subset of exactly one shape constructor, or an extern carrier has
/// fields; a multi-constructor ADT has none.
function lspTypeFields(decls: List<Decl>, allDecls: List<Decl>, typeName: String, sameModule: Pred): Option<String> {
  return match decls {
    [] => None,
    [decl, ...rest] => match decl {
      DType(name: name, linear: _, generics: _, ctors: ctors, exported: _, span: _) => if (name == typeName) {
        produce Some(match ctors {
          [CtorShape(name: _, fields: fields)] => lspFieldItems(fields: fields, sameModule: sameModule, acc: ""),
          _ => "",
        })
      } else {
        produce lspTypeFields(decls: rest, allDecls: allDecls, typeName: typeName, sameModule: sameModule)
      },
      DTypeSubset(name: name, linear: _, generics: _, constructors: constructors, parent: parent, exported: _, span: _) => if (name == typeName) {
        produce Some(match constructors {
          [constructor] => lspSubsetShapeFields(decls: allDecls, parent: parent, constructor: constructor, sameModule: sameModule),
          _ => "",
        })
      } else {
        produce lspTypeFields(decls: rest, allDecls: allDecls, typeName: typeName, sameModule: sameModule)
      },
      DExternTarget(path: _, target: _, body: ExternDeclarations(types: types, functionTypes: _, constants: _, callbacks: _, functions: _), span: _) => match list.fold(over: types, from: None, with: (found: Option<String>, foreignType: ExternType) => match found {
        Some(value) => Some(value),
        None => if (foreignType.local == typeName) {
          produce Some(match foreignType.carrier {
            Some(field) => lspAppendCompletion(acc: "", name: field, kind: 5, detail: "Int"),
            None => "",
          })
        } else {
          produce None
        },
      }) {
        Some(items) => Some(items),
        None => lspTypeFields(decls: rest, allDecls: allDecls, typeName: typeName, sameModule: sameModule),
      },
      _ => lspTypeFields(decls: rest, allDecls: allDecls, typeName: typeName, sameModule: sameModule),
    },
  }
}

function lspSubsetShapeFields(decls: List<Decl>, parent: String, constructor: String, sameModule: Pred): String {
  return list.fold(over: decls, from: "", with: (acc: String, decl: Decl) => match decl {
    DType(name: name, linear: _, generics: _, ctors: ctors, exported: _, span: _) => if (name == parent) {
      produce list.fold(over: ctors, from: acc, with: (items: String, ctor: Ctor) => match ctor {
        CtorShape(name: ctorName, fields: fields) => if (ctorName == constructor) {
          produce lspFieldItems(fields: fields, sameModule: sameModule, acc: items)
        } else {
          produce items
        },
        _ => items,
      })
    } else {
      produce acc
    },
    _ => acc,
  })
}

function lspFieldItems(fields: List<CtorField>, sameModule: Pred, acc: String): String {
  return list.fold(over: fields, from: acc, with: (items: String, field: CtorField) => if (field.isPrivate == Yes && sameModule == No) {
    produce items
  } else {
    produce lspAppendCompletion(acc: items, name: field.name, kind: 5, detail: fmt.formatType(ty: field.ty))
  })
}

/// Offset of the last `::` in a checker nominal type name.
function lspNominalSeparator(name: String, at: Int, found: Option<Int>): Option<Int> {
  let next = match at + 1 { Ok(value) => value, Err(_) => at }
  return if (!(next < string.length(of: name))) {
    produce found
  } else if (util.charAt(s: name, i: at) == ":" && util.charAt(s: name, i: next) == ":") {
    produce lspNominalSeparator(name: name, at: next, found: Some(at))
  } else {
    produce lspNominalSeparator(name: name, at: next, found: found)
  }
}

function lspNamedTypeImportPath(imports: List<Import>, typeName: String): Option<String> {
  return list.fold(over: imports, from: None, with: (found: Option<String>, imp: Import) => match found {
    Some(value) => Some(value),
    None => match imp {
      ImpNamed(path: path, items: items, span: _) => if (list.fold(over: items, from: No, with: (named: Pred, item: ImportItem) => named == Yes || (item.isType == Yes && item.name == typeName) ? Yes : No) == Yes) {
        produce Some(path)
      } else {
        produce None
      },
      _ => None,
    },
  })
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
        kind: if (item.isType == Yes) { produce 7 } else { produce 20 },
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
          exported: Exported, isAsync: _, span: _,
        ) => "{\"label\":" + jsonStringLiteral(s: name)
          + ",\"kind\":3,\"detail\":" + jsonStringLiteral(
            s: "(" + lspParams(params: params, acc: "", first: Yes)
              + "): " + fmt.formatType(ty: ret),
          ) + "}",
        DLet(name: name, linear: _, ty: ty, value: _, exported: Exported, span: _) =>
          "{\"label\":" + jsonStringLiteral(s: name) + ",\"kind\":6,\"detail\":"
            + jsonStringLiteral(s: match ty {
              None => "value",
              Some(annotation) => fmt.formatType(ty: annotation),
            }) + "}",
        DType(name: name, linear: _, generics: _, ctors: _, exported: Exported, span: _) =>
          "{\"label\":" + jsonStringLiteral(s: name) + ",\"kind\":7}",
        DTypeSubset(
          name: name, linear: _, generics: _, constructors: _, parent: _, exported: Exported, span: _,
        ) => "{\"label\":" + jsonStringLiteral(s: name) + ",\"kind\":7}",
        DTypeEquation(name: name, linear: _, generics: _, rhs: _, exported: Exported, span: _) =>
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
        EMatch(scrut: _, arms: arms, span: span) =>
          if (span.start <= offset && offset <= span.end) {
            produce lspFindLocalExprs(
              items: list.map(over: arms, transform: (arm: MatchArm) => arm.body),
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
            detail: (if (exported == Exported) { produce "export " } else { produce "" })
              + (if (isAsync == Yes) { produce "async function " } else { produce "function " })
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
          linear: linear,
          generics: _,
          constructors: constructors,
          parent: parent,
          exported: _,
          span: span,
        ) => if (declName == name) {
          produce Some(LspDecl(
            name: declName,
            detail: (linear == Linear ? "type =" : "type ") + declName + " = { "
              + util.join(parts: constructors, sep: ", ") + " } of " + parent,
            span: span,
          ))
        } else {
          produce None
        },
        DType(
          name: declName,
          linear: linear,
          generics: generics,
          ctors: ctors,
          exported: exported,
          span: span,
        ) =>
          if (declName == name) {
            produce Some(LspDecl(
              name: declName,
              detail: (if (exported == Exported) { produce "export " } else { produce "" })
                + (linear == Linear ? "type =" : "type ") + declName + lspGenerics(generics: generics)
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
              detail: (if (exported == Exported) { produce "export " } else { produce "" })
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
        DExtern(path: _, fns: _, span: _) => Exported,
        DExternTarget(path: _, target: _, body: _, span: _) => Internal,
        DTest(name: _, body: _, span: _) => Internal,
        DLaw(name: _, params: _, claim: _, exported: exported, span: _) => exported,
        DProof(target: _, params: _, body: _, span: _) => Internal,
      }
      let found = if (exportedDecl == Exported) {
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
      let visibility = if (field.isPrivate == Yes) { produce "private " } else { produce "" }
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
    return match formatSource(source: source) {
      Err(error) => {
        let message = diag.renderAll(path: "<lsp-format>", source: source, diags: error.diagnostics)
        io.eprint(message: message)
        produce "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"error\":{\"code\":-32602,\"message\":" + jsonStringLiteral(s: message) + "}}"
      },
      Ok(Formatted(text: formatted, tryWarnings: _)) => if (formatted == source) {
        produce "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"result\":[]}"
      } else {
        produce "{\"jsonrpc\":\"2.0\",\"id\":" + id
        + ",\"result\":[{\"range\":{\"start\":{\"line\":0,\"character\":0},"
        + "\"end\":{\"line\":999999,\"character\":0}},\"newText\":"
        + jsonStringLiteral(s: formatted) + "}]}"
      },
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

function compilerProcessExitCode(status: ExitStatus): Int {
  return match status {
    Exited(code) => code,
    Signaled(signal) => match 128 + signal {
      Ok(code) => code,
      Err(_) => 255,
    },
  }
}

/// Process output as text for a report. Output that is not text is described.
function compilerProcessOutputText(contents: Bytes, operation: String): String {
  return match bytes.toUtf8(of: contents) {
    Some(text) => text,
    None => operation + ": process output is not valid UTF-8; bytes=" + inspect(contents),
  }
}

function runCompilerCommand(
  cmd: String, args: List<String>, timeoutMilliseconds: Int, stdoutBytes: Int, stderrBytes: Int,
  environment: Environment, workingDirectory: WorkingDirectory, input: RunInput,
): Result<Capture, SystemError> {
  return match process.command(program: cmd, arguments: args) {
    Err(error) => Err(error),
    Ok(command) => match process.runTimeout(milliseconds: timeoutMilliseconds) {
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
            Ok(=outcome) => process.completedCapture(outcome: outcome, operation: "compiler command " + cmd),
          },
        },
      },
    },
  }
}
