// Multi-module graph: resolve file: imports, load + order dependencies.

import "uno:list"
import "uno:string"
import { Less, Equal, Greater } from "uno:core"
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "posix:io"
import "posix:clock" as hostClock
import { Present, Missing } from "posix:fs"
import "posix:env"
import "posix:path" as hostPath
import { type SystemError, SystemError, Other } from "posix:system"
import "file:./host_fs.uno" as hostFs
import "file:./util.uno" as util
import "file:./version.uno" as version
import "file:./names.uno" as nameRoles
import { type Pred, Yes, No } from "file:./util.uno"
import "file:./diag.uno" as diag
import { type Diagnostic, type Span } from "file:./diag.uno"
import "file:./lexer.uno" as lexer
import "file:./parser.uno" as parser
import "file:./check.uno" as check
import {
  type ImportedFunction,
  type ImportedSubset,
  type ImportedExternType,
  type PreparedModuleCheck,
  type DeclCheckJob,
  type DeclCheckResult,
  ImportedFunction,
  ImportedSubset,
  ImportedExternType,
} from "file:./check.uno"
import "file:./ast.uno" as ast
import {
  type Linearity,
  type LabeledValue,
  LabeledValue,
  type Module,
  type Import,
  type ImportItem,
  type Decl,
  type Ctor,
  type CtorField,
  type Param,
  type TypeExpr,
  type ExternType,
  type ExternFunctionType,
  type NamedValue,
  NamedValue,
  Param,
  TENamed,
  TEHole,
  TERecord,
  TEFun,
  TEVoid,
  CtorNullary,
  CtorPayload,
  CtorShape,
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
  DTest,
  DLaw,
  DProof,
  Linear,
  Unrestricted,
  Exported,
  Internal,
} from "file:./ast.uno"

export type WebImplementation =
  | SourceImplementation
  | CanonicalRuntime(path: String)
  | OptimizedWebRuntime(path: String)

export type LoadedModule = LoadedModule(
  path: String,
  source: String,
  module: Module,
  webImplementation: WebImplementation,
)

export type LoadResult = LoadResult(
  modules: List<LoadedModule>,
  diagnostics: List<String>,
)

/// An editor-owned source snapshot that takes precedence over disk when the
/// normalized module path is reached during graph loading.
export type SourceOverlay = SourceOverlay(path: String, source: String)

type OverlayPreparation =
  | OverlaysPrepared(values: List<SourceOverlay>)
  | OverlaysRejected(message: String)

type OverlayGraphTarget = OverlaySourceGraph | OverlayPosixGraph

/// A module check owns no mutable graph state. Every imported interface is
/// resolved before execution, so the same job is valid on the caller or on a
/// worker pthread without consulting a concurrently changing environment.
type ModuleCheckJob = ModuleCheckJob(
  loaded: LoadedModule,
  allModules: List<LoadedModule>,
  allowSplit: Pred,
  cacheFile: Option<String>,
)

export type ModuleMerkleKey = ModuleMerkleKey(
  path: String,
  key: String,
)

type ModuleGraphError = ModuleGraphError(message: String)

type ModuleCheckOutcome =
  | ModuleChecked
  | ModuleRejected(report: String)
  | ModulePrepared(loaded: LoadedModule, prepared: PreparedModuleCheck)

type ParseModuleJob = ParseModuleJob(path: String, overlays: List<SourceOverlay>)

type ParsedModuleEntry = ParsedModuleEntry(
  path: String,
  source: String,
  module: Module,
  deps: List<String>,
)

type ParseModuleOutcome =
  | ParseModuleReady(entry: ParsedModuleEntry)
  | ParseModuleFallback

/// Compiler-private finite batch. `run` is synchronous: jobs and operation
/// remain borrowed until every pthread has joined, and the returned list has
/// exactly one slot for every input job.
extern "rt:compiler/module_check" {
  function availableProcessors(unused: Int): Result<Int, Int>
  function run(
    jobs: List<ModuleCheckJob>,
    operation: (job: ModuleCheckJob) => ModuleCheckOutcome,
    lanes: Int,
  ): Result<List<ModuleCheckOutcome>, Int>
  function run as runDeclCheckBatch(
    jobs: List<DeclCheckJob>,
    operation: (job: DeclCheckJob) => DeclCheckResult,
    lanes: Int,
  ): Result<List<DeclCheckResult>, Int>
  function run as runParseBatch(
    jobs: List<ParseModuleJob>,
    operation: (job: ParseModuleJob) => ParseModuleOutcome,
    lanes: Int,
  ): Result<List<ParseModuleOutcome>, Int>
  function fastHash as compilerFastHash(text: String): String
  function fileStamp as compilerFileStamp(path: String): String
  function ensureDir as compilerEnsureDir(path: String): Int
  function writeFileAtomic as compilerWriteFileAtomic(path: String, contents: String): Int
}

// The compiler owns one validated library identity for its whole invocation,
// including LSP requests and worker threads. The private host adapter runs
// this Uno initializer once and returns the same immutable success/error each
// time. User configuration failures reach the CLI before graph workers start.
extern "rt:compiler/library_root" {
  function snapshot(initialize: () => Result<String, SystemError>): Result<String, SystemError>
}

export function libraryRoot(): Result<String, SystemError> {
  return snapshot(initialize: resolveLibraryRoot)
}

/// Distribution-relative standard-library and runtime path.
export function libraryPath(relative: String): String {
  return validatedLibraryRoot() + "/" + relative
}

/// First-party packages live in `packages/`, beside the library in both a
/// source checkout and an installed distribution.
export function packagePath(relative: String): String {
  return dirOf(path: validatedLibraryRoot()) + "/packages/" + relative
}

function validatedLibraryRoot(): String {
  return match libraryRoot() {
    Ok(root) => root,
    Err(error) => panic("compiler library access before successful invocation validation: " + error.message),
  }
}

function libraryRootError(message: String): SystemError {
  return SystemError(
    kind: Other,
    operation: "compiler.libraryRoot",
    subject: None,
    code: None,
    message: message,
  )
}

function resolveLibraryRoot(): Result<String, SystemError> {
  let executable = try match hostPath.executablePath() {
    Ok(path) => Ok(hostPath.display(path: path)),
    Err(error) => Err(libraryRootError(message: "cannot locate Uno executable: " + error.message)),
  }
  let bundledRoot = dirOf(path: dirOf(path: executable)) + "/lib"
  let selected = match env.get(name: "UNO_LIB") {
    Some(root) => root,
    None => bundledRoot,
  }
  let validated = try match hostPath.fromString(value: selected) {
    Ok(path) => Ok(path),
    Err(error) => Err(libraryRootError(message: "invalid Uno library root (UNO_LIB): " + error.message)),
  }
  let root = try match hostPath.canonicalize(path: validated) {
    Ok(path) => Ok(hostPath.display(path: path)),
    Err(error) => Err(libraryRootError(message: "cannot resolve Uno library root " + selected + ": " + error.message)),
  }
  try requireLibraryFiles(root: root, files: [
    "std/uno/list.uno",
    "std/posix/internal/startup.uno",
    "runtime/uno_runtime.mjs",
  ])
  let marker = root + "/.uno-distribution-version"
  try match hostFs.presence(file: marker) {
    Err(error) => Err(libraryRootError(message: "cannot inspect Uno distribution marker " + marker + ": " + error.message)),
    Ok(Present) => match hostFs.readText(file: marker, maximumBytes: 256) {
      Err(error) => Err(libraryRootError(message: "cannot read Uno distribution marker " + marker + ": " + error.message)),
      Ok(release) => if (release == version.release + "\n") {
        produce Ok(void)
      } else {
        produce Err(libraryRootError(message: "Uno library version mismatch at " + marker + "; compiler requires " + version.release))
      },
    },
    Ok(Missing) => {
      // Only an executable in a source checkout may use its unstamped lib.
      // An installed bundle without its marker is an invalid distribution.
      let expected = try match hostPath.fromString(value: bundledRoot) {
        Ok(path) => match hostPath.canonicalize(path: path) {
          Ok(path) => Ok(hostPath.display(path: path)),
          Err(error) => Err(libraryRootError(message: "missing Uno distribution marker " + marker + ": " + error.message)),
        },
        Err(error) => Err(libraryRootError(message: "invalid Uno bundle location: " + error.message)),
      }
      produce if (root != expected) {
        produce Err(libraryRootError(message: "missing Uno distribution marker " + marker + "; UNO_LIB must name a matching distribution"))
      } else {
        produce match hostFs.presence(file: root + "/../src/version.uno") {
          Ok(Present) => Ok(void),
          Ok(Missing) => Err(libraryRootError(message: "missing Uno distribution marker " + marker + "; source checkout metadata is absent")),
          Err(error) => Err(libraryRootError(message: "cannot inspect Uno source checkout metadata: " + error.message)),
        }
      }
    },
  }
  return Ok(root)
}

function requireLibraryFiles(root: String, files: List<String>): Result<void, SystemError> {
  return match files {
    [] => Ok(void),
    [file, ...rest] => match hostFs.readText(file: root + "/" + file, maximumBytes: 4194304) {
      Err(error) => Err(libraryRootError(message: "invalid Uno library tree " + root + "; required " + file + ": " + error.message)),
      Ok(_) => requireLibraryFiles(root: root, files: rest),
    },
  }
}

/// Make a CLI root an absolute, normalized lexical module identity before
/// loading it. Imports then resolve relative to the same spelling in every
/// graph participating in `uno prove`.
export function canonicalRootPath(path: String): Result<String, SystemError> {
  return match hostPath.fromString(value: path) {
    Err(error) => Err(error),
    Ok(_) => if (util.startsWith(s: path, prefix: "/") == Yes) {
      produce Ok(normalizePath(path: path))
    } else {
      produce match hostPath.currentDirectory(unused: 0) {
        Err(error) => Err(error),
        Ok(directory) => Ok(normalizePath(
          path: hostPath.display(path: directory) + "/" + path,
        )),
      }
    },
  }
}

/// Snapshot one source root for the complete web graph. Standard-library and
/// first-party package artifacts have their own URLs and do not widen the
/// user's root.
export function webSourceRoot(
  entryPath: String,
  loaded: List<LoadedModule>,
): Result<String, SystemError> {
  return match canonicalRootPath(path: entryPath) {
    Err(error) => Err(error),
    Ok(entry) => webSourceRootGo(loaded: loaded, root: dirOf(path: entry)),
  }
}

function webSourceRootGo(
  loaded: List<LoadedModule>,
  root: String,
): Result<String, SystemError> {
  return match loaded {
    [] => Ok(root),
    [module, ...rest] => match canonicalRootPath(path: module.path) {
      Err(error) => Err(error),
      Ok(path) => webSourceRootGo(
        loaded: rest,
        root: match distributionModuleName(path: path) {
          Some(_) => root,
          None => webCommonDirectory(root: root, path: path),
        },
      ),
    },
  }
}

function webCommonDirectory(root: String, path: String): String {
  if (root == "" || root == "/") {
    return "/"
  } else if (util.startsWith(s: path, prefix: root + "/") == Yes) {
    return root
  } else {
    return webCommonDirectory(root: dirOf(path: root), path: path)
  }
}

/// The only owner of generated web artifact names. Import URLs and output
/// files both consume this mapping. Every user module owns a directory so
/// equally named relative extern shims remain local to their source module.
export function webModulePath(
  path: String,
  entryPath: String,
  sourceRoot: String,
): Result<String, SystemError> {
  return match canonicalRootPath(path: path) {
    Err(error) => Err(error),
    Ok(canonicalPath) => match canonicalRootPath(path: entryPath) {
      Err(error) => Err(error),
      Ok(entry) => if (canonicalPath == entry) {
        produce Ok(pathStem(path: entry) + ".mjs")
      } else {
        produce match distributionModuleName(path: canonicalPath) {
          Some(name) => Ok(name + ".mjs"),
          None => {
            let prefix = if (sourceRoot == "/") { produce "/" } else { produce sourceRoot + "/" }
            let relative = string.slice(
              of: canonicalPath,
              from: string.length(of: prefix),
              to: string.length(of: canonicalPath),
            )
            produce Ok("modules/" + webPortablePath(
              encoded: bytes.fromUtf8(of: relative),
              at: 0,
              component: "p-",
              acc: "",
            ) + "/module.mjs")
          },
        }
      },
    },
  }
}

// Lowercase ASCII and byte escapes are injective on case-insensitive filesystems
// and URL-safe without percent decoding. p- starts a source component; c-
// continues it, bounding every emitted component even for long UTF-8 names.
function webPortablePath(encoded: Bytes, at: Int, component: String, acc: String): String {
  if (at == bytes.length(of: encoded)) {
    return acc + component
  }
  let byte = match bytes.readU8(of: encoded, at: at) {
    Ok(value) => value,
    Err(_) => panic("web module UTF-8 index invariant"),
  }
  let next = match at + 1 {
    Ok(value) => value,
    Err(_) => panic("web module path length overflow"),
  }
  if (byte == 47) {
    return webPortablePath(encoded: encoded, at: next, component: "p-", acc: acc + component + "/")
  }
  let piece = if ((byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57)
    || byte == 45 || byte == 95) {
    produce match bytes.toUtf8(of: bytes.slice(of: encoded, from: at, to: next)) {
      Some(value) => value,
      None => panic("web module ASCII encoding invariant"),
    }
  } else {
    let high = match byte / 16 { Ok(value) => value, Err(_) => panic("web module hex division invariant") }
    let low = match byte % 16 { Ok(value) => value, Err(_) => panic("web module hex remainder invariant") }
    let digits = "0123456789abcdef"
    produce "~" + util.charAt(s: digits, i: high) + util.charAt(s: digits, i: low)
  }
  return if (string.length(of: component) > 120) {
    produce webPortablePath(encoded: encoded, at: next, component: "c-" + piece, acc: acc + component + "/")
  } else {
    produce webPortablePath(encoded: encoded, at: next, component: component + piece, acc: acc)
  }
}

/// Load graph with structural check on every module (for `check` CLI).
export function loadGraph(entryPath: String): LoadResult {
  let tLoad = timingNowMs()
  let preloaded = preloadModulesParallel(roots: [entryPath], overlays: [])
  let loaded = loadGoCached(
    path: entryPath,
    visiting: [],
    loaded: [],
    diags: [],
    overlays: [],
    preloaded: preloaded,
  )
  timingReport(label: "load_lex_parse", startedMs: tLoad)
  let tCheck = timingNowMs()
  let checked = checkLoadedGraphIfClean(
    entryPath: entryPath,
    loaded: loaded,
  )
  timingReport(label: "check_modules", startedMs: tCheck)
  return checked
}

function checkLoadedGraphIfClean(entryPath: String, loaded: LoadResult): LoadResult {
  let graphErrors = graphDiagnostics(diagnostics: loaded.diagnostics, acc: [])
  return match graphErrors {
    [] => checkLoadedGraph(entryPath: entryPath, loaded: loaded),
    _ => LoadResult(modules: loaded.modules, diagnostics: graphErrors),
  }
}

function webImplementationKeyTag(impl: WebImplementation): String {
  return match impl {
    SourceImplementation => "src",
    CanonicalRuntime(path: p) => "canon:" + p,
    OptimizedWebRuntime(path: p) => "opt:" + p,
  }
}

export function lookupMerkleKey(keys: List<ModuleMerkleKey>, path: String): String {
  return match keys {
    [] => "",
    [entry, ...rest] => if (entry.path == path) {
      produce entry.key
    } else {
      produce lookupMerkleKey(keys: rest, path: path)
    },
  }
}

function importMerkleLines(
  imports: List<Import>,
  fromPath: String,
  keys: List<ModuleMerkleKey>,
  acc: String,
): String {
  return match imports {
    [] => acc,
    [imp, ...rest] => {
      let rawPath = importPath(imp: imp)
      let line = match importedSourcePath(importPath: rawPath, fromPath: fromPath) {
        None => rawPath + "=builtin\n",
        Some(resolved) => resolved + "=" + lookupMerkleKey(keys: keys, path: resolved) + "\n",
      }
      produce importMerkleLines(imports: rest, fromPath: fromPath, keys: keys, acc: acc + line)
    },
  }
}

export function computeModuleMerkleKeys(
  mods: List<LoadedModule>,
  salt: String,
): List<ModuleMerkleKey> {
  return computeModuleMerkleKeysGo(mods: mods, salt: salt, acc: [])
}

function computeModuleMerkleKeysGo(
  mods: List<LoadedModule>,
  salt: String,
  acc: List<ModuleMerkleKey>,
): List<ModuleMerkleKey> {
  return match mods {
    [] => acc,
    [m, ...rest] => {
      let deps = importMerkleLines(imports: m.module.imports, fromPath: m.path, keys: acc, acc: "")
      let material = "uno-merkle-v1\n" + salt + "\n" + m.path + "\n"
        + webImplementationKeyTag(impl: m.webImplementation) + "\n"
        + deps + "---\n" + m.source
      let key = compilerFastHash(text: material)
      produce computeModuleMerkleKeysGo(
        mods: rest,
        salt: salt,
        acc: list.prepend(item: ModuleMerkleKey(path: m.path, key: key), onto: acc),
      )
    },
  }
}

export function compilerBinaryStamp(): String {
  return match hostPath.executablePath() {
    Err(_) => "",
    Ok(exe) => compilerFileStamp(path: hostPath.display(path: exe)),
  }
}

export function compilerCacheBaseDir(): Option<String> {
  return match env.get(name: "XDG_CACHE_HOME") {
    Some(base) => if (util.startsWith(s: base, prefix: "/") == Yes) {
      produce Some(base + "/uno")
    } else {
      produce None
    },
    None => match env.get(name: "HOME") {
      Some(home) => if (util.startsWith(s: home, prefix: "/") == Yes) {
        produce Some(home + "/.cache/uno")
      } else {
        produce None
      },
      None => None,
    },
  }
}

function resolveCheckCacheDir(stamp: String): Option<String> {
  if (stamp == "") {
    return None
  }
  return match env.get(name: "UNO_NO_CHECK_CACHE") {
    Some("1") => None,
    _ => match compilerCacheBaseDir() {
      None => None,
      Some(base) => {
        let dir = base + "/check-v1"
        produce if (compilerEnsureDir(path: dir) == 0) {
          produce Some(dir)
        } else {
          produce None
        }
      },
    },
  }
}

function checkLoadedGraph(entryPath: String, loaded: LoadResult): LoadResult {
  let processors = match availableProcessors(unused: 0) {
    // The native boundary has already logged the actionable POSIX failure.
    // Checking remains correct with one caller lane when optional capacity is
    // unavailable.
    Err(_) => 1,
    Ok(p) => p,
  }
  let stamp = compilerBinaryStamp()
  let cacheDir = resolveCheckCacheDir(stamp: stamp)
  let merkleKeys = match cacheDir {
    None => [],
    Some(_) => computeModuleMerkleKeys(mods: loaded.modules, salt: stamp),
  }
  return match moduleCheckJobsReversed(
    entryPath: entryPath,
    pending: loaded.modules,
    allModules: loaded.modules,
    allowSplit: No,
    cacheDir: cacheDir,
    merkleKeys: merkleKeys,
    acc: [],
  ) {
    Err(error) => LoadResult(modules: loaded.modules, diagnostics: list.append(item: "error[E0502]: " + error.message, onto: loaded.diagnostics)),
    Ok(jobsReversed) => {
      let count = match list.length(of: jobsReversed) {
        Ok(value) => value,
        Err(_) => panic("module check job count overflow"),
      }
      if (count == 0) {
        produce loaded
      }
      let moduleLanes = if (processors < count) { produce processors } else { produce count }
      let phase1OutcomesReversed = if (moduleLanes < 2) {
        produce checkModuleJobsSequential(jobs: jobsReversed, acc: [])
      } else {
        produce match run(
          jobs: jobsReversed,
          operation: checkModuleJob,
          lanes: moduleLanes,
        ) {
          Err(_) => checkModuleJobsSequential(jobs: jobsReversed, acc: []),
          Ok(outcomes) => outcomes,
        }
      }
      let finalOutcomes = list.reverse(of: phase1OutcomesReversed)
      produce LoadResult(
        modules: loaded.modules,
        diagnostics: appendModuleCheckDiagnostics(
          outcomes: finalOutcomes,
          diagnostics: loaded.diagnostics,
        ),
      )
    },
  }
}

function moduleCheckJobsReversed(
  entryPath: String,
  pending: List<LoadedModule>,
  allModules: List<LoadedModule>,
  allowSplit: Pred,
  cacheDir: Option<String>,
  merkleKeys: List<ModuleMerkleKey>,
  acc: List<ModuleCheckJob>,
): Result<List<ModuleCheckJob>, ModuleGraphError> {
  return match pending {
    [] => Ok(acc),
    [loaded, ...rest] => {
      let shouldCheck = loaded.path == entryPath || match loaded.webImplementation { CanonicalRuntime(_) => false, SourceImplementation | OptimizedWebRuntime(_) => true }
      let next = if (shouldCheck) {
        try requireCapturedImports(imports: loaded.module.imports, fromPath: loaded.path, loaded: allModules)
        let cachePath = match cacheDir {
          None => None,
          Some(dir) => {
            let key = lookupMerkleKey(keys: merkleKeys, path: loaded.path)
            produce if (key == "") { produce None } else { produce Some(dir + "/" + key + ".ok") }
          },
        }
        let hit = match cachePath {
          None => No,
          Some(file) => match hostFs.presence(file: file) {
            Ok(Present) => Yes,
            Ok(Missing) | Err(_) => No,
          },
        }
        produce if (hit == Yes) {
          produce acc
        } else {
          produce list.prepend(item: ModuleCheckJob(
            loaded: loaded,
            allModules: allModules,
            allowSplit: allowSplit,
            cacheFile: cachePath,
          ), onto: acc)
        }
      } else { produce acc }
      produce moduleCheckJobsReversed(
        entryPath: entryPath,
        pending: rest,
        allModules: allModules,
        allowSplit: allowSplit,
        cacheDir: cacheDir,
        merkleKeys: merkleKeys,
        acc: next,
      )
    },
  }
}

function checkModuleJob(job: ModuleCheckJob): ModuleCheckOutcome {
  let loaded = job.loaded
  let importDiags = importDiagnostics(imports: loaded.module.imports, fromPath: loaded.path, loaded: job.allModules)
  let functions = importedFunctionsFor(imports: loaded.module.imports, fromPath: loaded.path, loaded: job.allModules)
  let linearTypeNames = importedLinearNamesFor(imports: loaded.module.imports, fromPath: loaded.path, loaded: job.allModules)
  let subsets = importedSubsetsFor(imports: loaded.module.imports, fromPath: loaded.path, loaded: job.allModules)
  let externTypes = importedExternTypesFor(imports: loaded.module.imports, fromPath: loaded.path, loaded: job.allModules)
  let declCount = match list.length(of: loaded.module.decls) {
    Ok(v) => v,
    Err(_) => 0,
  }
  if (job.allowSplit == Yes && declCount >= 24) {
    let prepared = check.prepareModuleCheckIn(
      moduleIdentity: nominalOwner(path: loaded.path),
      module: loaded.module,
      importDiags: importDiags,
      functions: functions,
      linearTypeNames: linearTypeNames,
      subsets: subsets,
      externTypes: externTypes,
    )
    return ModulePrepared(loaded: loaded, prepared: prepared)
  }
  let checked = check.checkModuleIn(
    moduleIdentity: nominalOwner(path: loaded.path),
    module: loaded.module,
    importDiags: importDiags,
    functions: functions,
    linearTypeNames: linearTypeNames,
    subsets: subsets,
    externTypes: externTypes,
  )
  return if (match list.length(of: checked.diagnostics) {
    Ok(value) => value > 0,
    Err(_) => panic("module check diagnostic count overflow"),
  }) {
    produce ModuleRejected(report: diag.renderAll(
      path: loaded.path,
      source: loaded.source,
      diags: checked.diagnostics,
    ))
  } else {
    match job.cacheFile {
      None => void,
      Some(file) => match compilerWriteFileAtomic(path: file, contents: "ok\n") {
        0 => void,
        _ => void,
      },
    }
    produce ModuleChecked
  }
}

/// Diagnostics that need the imported module's identity or exports, not only
/// the importing module's source.
export function importDiagnostics(imports: List<Import>, fromPath: String, loaded: List<LoadedModule>): List<Diagnostic> {
  return privateImportDiagnostics(
    imports: imports,
    fromPath: fromPath,
    onto: namedImportDiagnostics(imports: imports, fromPath: fromPath, loaded: loaded),
  )
}

/// Only modules of one standard-library tree may import its private modules.
function privateImportDiagnostics(imports: List<Import>, fromPath: String, onto: List<Diagnostic>): List<Diagnostic> {
  let standardRoot = libraryPath(relative: "std/")
  if (util.startsWith(s: fromPath, prefix: standardRoot) == Yes) {
    return onto
  }
  return list.fold(over: list.reverse(of: imports), from: onto, with: (diags: List<Diagnostic>, imp: Import) => {
    let path = importPath(imp: imp)
    let isPrivate = match importedSourcePath(importPath: path, fromPath: fromPath) {
      None => false,
      Some(target) => match privateModuleRoot(path: resolvedPath(path: target), standardRoot: standardRoot) {
        None => false,
        Some(root) => util.startsWith(s: resolvedPath(path: fromPath), prefix: root) == No,
      },
    }
    produce if (isPrivate) {
      produce list.prepend(item: diag.errorHint(
        code: "E0318",
        span: match imp {
          ImpPlain(path: _, span: span) | ImpAlias(path: _, name: _, span: span) | ImpNamed(path: _, items: _, span: span) => span,
        },
        message: "cannot import private standard-library module `" + path + "`",
        hint: "this module is an implementation detail; import the public module that uses it",
      ), onto: diags)
    } else { produce diags }
  })
}

/// The `std/` tree that keeps the module at `path` private. A `file:` import can
/// reach a tree other than this compiler's, such as a checkout checked by an
/// installed compiler; its private modules are equally private.
function privateModuleRoot(path: String, standardRoot: String): Option<String> {
  return match moduleNameUnder(path: path, root: standardRoot) {
    Some(name) => isPrivateModuleName(name: name) == Yes ? Some(standardRoot) : None,
    None => otherPrivateModuleRoot(path: path, from: 0),
  }
}

function otherPrivateModuleRoot(path: String, from: Int): Option<String> {
  let marker = "/lib/std/"
  return match textIndexOf(s: path, needle: marker, from: from) {
    None => None,
    Some(at) => {
      let end = match at + string.length(of: marker) { Ok(v) => v, Err(_) => panic("module path length overflow") }
      let root = string.slice(of: path, from: 0, to: end)
      let next = match at + 1 { Ok(v) => v, Err(_) => panic("module path length overflow") }
      produce match moduleNameUnder(path: path, root: root) {
        Some(name) => isPrivateModuleName(name: name) == Yes ? Some(root) : otherPrivateModuleRoot(path: path, from: next),
        None => None,
      }
    },
  }
}

/// `name` is relative to a `std/` directory, such as `uno/internal/list_impl`.
function isPrivateModuleName(name: String): Pred {
  let isInternal = util.contains(s: name, needle: "/internal/") == Yes
    && list.fold(over: ["uno/", "posix/", "web/"], from: No, with: (found: Pred, scheme: String) =>
      found == Yes ? Yes : util.startsWith(s: name, prefix: scheme)) == Yes
  // `posix/startup` exists only so that compilers built before the move to
  // `posix/internal/startup` can still bootstrap from this tree.
  return isInternal || name == "posix/startup" ? Yes : No
}

/// Follow symbolic links and `..`, so no spelling of a path hides the file it
/// names. A file that does not exist keeps its lexical path.
function resolvedPath(path: String): String {
  return match hostPath.fromString(value: path) {
    Err(_) => path,
    Ok(value) => match hostPath.canonicalize(path: value) {
      Ok(resolved) => hostPath.display(path: resolved),
      Err(_) => normalizePath(path: path),
    },
  }
}

/// Sort once per edge and merge, rather than scanning all exports per requested item.
function namedImportDiagnostics(imports: List<Import>, fromPath: String, loaded: List<LoadedModule>): List<Diagnostic> {
  return list.reverse(of: list.fold(over: imports, from: [], with: (diags: List<Diagnostic>, imp: Import) => match imp {
    ImpNamed(path: path, items: items, span: span) => {
      // An unresolved or failed-to-load target is reported by its own diagnostic;
      // per-item E0300 would only cascade.
      let target = match importedSourcePath(importPath: path, fromPath: fromPath) {
        Some(resolved) => findLoadedModule(path: resolved, loaded: loaded),
        None => None,
      }
      let declared = match target {
        Some(found) => namedImportExports(decls: found.module.decls),
        None => [],
      }
      let exported = list.sort(over: declared, by: (left: NamedValue<Pred>, right: NamedValue<Pred>) => string.compare(left: left.name, right: right.name))
      let requested = list.sort(over: items, by: (left: ImportItem, right: ImportItem) => string.compare(left: namedImportKey(name: left.name, isType: left.isType), right: namedImportKey(name: right.name, isType: right.isType)))
      produce match target {
        Some(_) => checkNamedImportExports(items: requested, exported: exported, path: path, span: span, diags: diags),
        None => diags,
      }
    },
    _ => diags,
  }))
}

function namedImportKey(name: String, isType: Pred): String {
  return isType == Yes ? "type " + name : name
}

function namedImportExports(decls: List<Decl>): List<NamedValue<Pred>> {
  return list.fold(over: decls, from: [], with: (exports: List<NamedValue<Pred>>, decl: Decl) => match decl {
    DType(name: name, linear: _, generics: _, ctors: ctors, exported: Exported, span: _) => list.fold(
      over: ctors,
      from: list.prepend(item: NamedValue(name: namedImportKey(name: name, isType: Yes), value: No), onto: exports),
      with: (names: List<NamedValue<Pred>>, ctor: Ctor) => {
        let entry = match ctor {
          CtorNullary(name: name) | CtorPayload(name: name, ty: _) => NamedValue(name: name, value: No),
          CtorShape(name: name, fields: fields) => NamedValue(name: name, value: list.fold(over: fields, from: No, with: (hidden: Pred, field: CtorField) => hidden == Yes || field.isPrivate == Yes ? Yes : No)),
        }
        produce list.prepend(item: entry, onto: names)
      },
    ),
    DTypeSubset(name: name, linear: _, generics: _, constructors: _, parent: _, exported: Exported, span: _)
    | DTypeEquation(name: name, linear: _, generics: _, rhs: _, exported: Exported, span: _) =>
      list.prepend(item: NamedValue(name: namedImportKey(name: name, isType: Yes), value: No), onto: exports),
    DExternTarget(path: _, target: _, body: ExternDeclarations(types: types, functionTypes: _, constants: _, callbacks: _, functions: _), span: _) =>
      list.fold(over: types, from: exports, with: (names: List<NamedValue<Pred>>, foreignType: ExternType) => if (foreignType.exported == Internal) { produce names } else {
        let withType = list.prepend(item: NamedValue(name: namedImportKey(name: foreignType.local, isType: Yes), value: No), onto: names)
        produce match foreignType.carrier {
          Some(_) => list.prepend(item: NamedValue(name: foreignType.local, value: No), onto: withType),
          None => withType,
        }
      }),
    _ => exports,
  })
}

export function importLoadDiagnostics(imports: List<Import>, fromPath: String, messages: List<String>): List<Diagnostic> {
  return list.map(over: messages, transform: (message: String) => {
    let marker = textIndexOf(s: message, needle: "error[", from: 0)
    let code = match marker {
      Some(at) => {
        let start = match at + 6 { Ok(v) => v, Err(_) => at }
        produce match textIndexOf(s: message, needle: "]", from: start) {
          Some(end) => string.slice(of: message, from: start, to: end),
          None => "E0502",
        }
      },
      None => "E0502",
    }
    let text = match marker {
      Some(at) => match textIndexOf(s: message, needle: "]: ", from: at) {
        Some(end) => string.slice(of: message, from: match end + 3 { Ok(v) => v, Err(_) => end }, to: string.length(of: message)),
        None => message,
      },
      None => message,
    }
    produce diag.error(code: code, span: importLoadSpan(imports: imports, fromPath: fromPath, message: message, fallback: None), message: text)
  })
}

function textIndexOf(s: String, needle: String, from: Int): Option<Int> {
  let width = string.length(of: needle)
  let end = match from + width { Ok(v) => v, Err(_) => string.length(of: s) }
  if (string.length(of: s) < end) {
    return None
  }
  if (string.slice(of: s, from: from, to: end) == needle) {
    return Some(from)
  }
  return textIndexOf(s: s, needle: needle, from: match from + 1 { Ok(v) => v, Err(_) => string.length(of: s) })
}

function importLoadSpan(imports: List<Import>, fromPath: String, message: String, fallback: Option<Span>): Span {
  return match imports {
    [] => match fallback { Some(span) => span, None => diag.span(start: 0, end: 0) },
    [imp, ...rest] => {
      let span = match imp {
        ImpPlain(path: _, span: span) | ImpAlias(path: _, name: _, span: span) | ImpNamed(path: _, items: _, span: span) => span,
      }
      let named = match importedSourcePath(importPath: importPath(imp: imp), fromPath: fromPath) {
        Some(resolved) => util.contains(s: message, needle: "`file:" + resolved + "`") == Yes || util.contains(s: message, needle: resolved + ":") == Yes,
        None => false,
      }
      produce if (named) { produce span } else {
        produce importLoadSpan(imports: rest, fromPath: fromPath, message: message, fallback: match fallback { Some(first) => Some(first), None => Some(span) })
      }
    },
  }
}

function builtinNamedImport(path: String, item: ImportItem): Pred {
  let name = item.name
  let belongs = if (item.isType == Yes) {
    produce match path {
      "uno:core" => name == "List" || name == "Void" || name == "Never",
      "uno:list" => name == "List",
      "uno:option" => name == "Option",
      "uno:result" => name == "Result",
      "uno:asyncresult" => name == "AsyncResult",
      "uno:int" => name == "Int" || name == "I8" || name == "I16",
      "uno:uint" => name == "UInt",
      "uno:float" => name == "Float",
      "uno:bool" => name == "Bool",
      "uno:string" => name == "String",
      "uno:i32" => name == "I32",
      "uno:u8" => name == "U8",
      "uno:u16" => name == "U16",
      "uno:u32" => name == "U32",
      _ => false,
    }
  } else {
    produce (path == "uno:option" && (name == "None" || name == "Some"))
      || ((path == "uno:result" || path == "uno:asyncresult") && (name == "Ok" || name == "Err"))
  }
  return belongs ? Yes : No
}

function checkNamedImportExports(items: List<ImportItem>, exported: List<NamedValue<Pred>>, path: String, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match items {
    [] => diags,
    [item, ...rest] => {
      let key = namedImportKey(name: item.name, isType: item.isType)
      let order = match exported {
        [] => Less,
        [head, ..._] => string.compare(left: key, right: head.name),
      }
      produce match order {
        Greater => match exported {
          [_, ...remaining] => checkNamedImportExports(items: items, exported: remaining, path: path, span: span, diags: diags),
          [] => panic("empty named import export list compared greater"),
        },
        _ => {
          let checked = if (util.isUpperIdent(name: item.name) == No) {
            produce diags
          } else if (order == Equal) {
            produce match exported {
              [head, ..._] => head.value == Yes ? list.prepend(item: check.privateConstructorError(name: item.name, span: span), onto: diags) : diags,
              [] => panic("empty named import export list compared equal"),
            }
          } else if (builtinNamedImport(path: path, item: item) == Yes) {
            produce diags
          } else {
            produce list.prepend(item: diag.error(code: "E0300", span: span, message: "`" + path + "` does not export " + (item.isType == Yes ? "type" : "constructor") + " `" + item.name + "`"), onto: diags)
          }
          produce checkNamedImportExports(items: rest, exported: exported, path: path, span: span, diags: checked)
        },
      }
    },
  }
}

function checkModuleJobsSequential(
  jobs: List<ModuleCheckJob>,
  acc: List<ModuleCheckOutcome>,
): List<ModuleCheckOutcome> {
  return match jobs {
    [] => list.reverse(of: acc),
    [job, ...rest] => checkModuleJobsSequential(
      jobs: rest,
      acc: list.prepend(item: checkModuleJob(job: job), onto: acc),
    ),
  }
}

function collectPreparedDeclJobsReversed(
  outcomes: List<ModuleCheckOutcome>,
  acc: List<DeclCheckJob>,
): List<DeclCheckJob> {
  return match outcomes {
    [] => acc,
    [outcome, ...rest] => collectPreparedDeclJobsReversed(
      outcomes: rest,
      acc: match outcome {
        ModulePrepared(loaded: _, prepared: prepared) => check.appendPreparedDeclJobs(prepared: prepared, acc: acc),
        ModuleChecked | ModuleRejected(report: _) => acc,
      },
    ),
  }
}

function runDeclCheckJobsSequential(
  jobs: List<DeclCheckJob>,
  acc: List<DeclCheckResult>,
): List<DeclCheckResult> {
  return match jobs {
    [] => list.reverse(of: acc),
    [job, ...rest] => runDeclCheckJobsSequential(
      jobs: rest,
      acc: list.prepend(item: check.runDeclCheckJob(job: job), onto: acc),
    ),
  }
}

type SplitDeclResults = SplitDeclResults(
  taken: List<DeclCheckResult>,
  remaining: List<DeclCheckResult>,
)

function takeDeclResults(
  xs: List<DeclCheckResult>,
  n: Int,
  acc: List<DeclCheckResult>,
): SplitDeclResults {
  if (n <= 0) {
    return SplitDeclResults(taken: list.reverse(of: acc), remaining: xs)
  }
  return match xs {
    [] => SplitDeclResults(taken: list.reverse(of: acc), remaining: []),
    [x, ...rest] => takeDeclResults(
      xs: rest,
      n: match n - 1 { Ok(v) => v, Err(_) => 0 },
      acc: list.prepend(item: x, onto: acc),
    ),
  }
}

function finishPreparedOutcomes(
  outcomes: List<ModuleCheckOutcome>,
  declResults: List<DeclCheckResult>,
  acc: List<ModuleCheckOutcome>,
): List<ModuleCheckOutcome> {
  return match outcomes {
    [] => list.reverse(of: acc),
    [outcome, ...rest] => match outcome {
      ModulePrepared(loaded: loaded, prepared: prepared) => {
        let count = check.preparedModuleDeclCount(prepared: prepared)
        let SplitDeclResults(mine, remaining) = takeDeclResults(xs: declResults, n: count, acc: [])
        let checked = check.finishPreparedModuleCheck(prepared: prepared, results: mine)
        let finished = if (match list.length(of: checked.diagnostics) {
          Ok(value) => value > 0,
          Err(_) => panic("module check diagnostic count overflow"),
        }) {
          produce ModuleRejected(report: diag.renderAll(
            path: loaded.path,
            source: loaded.source,
            diags: checked.diagnostics,
          ))
        } else {
          produce ModuleChecked
        }
        produce finishPreparedOutcomes(
          outcomes: rest,
          declResults: remaining,
          acc: list.prepend(item: finished, onto: acc),
        )
      },
      _ => finishPreparedOutcomes(
        outcomes: rest,
        declResults: declResults,
        acc: list.prepend(item: outcome, onto: acc),
      ),
    },
  }
}

function appendModuleCheckDiagnostics(
  outcomes: List<ModuleCheckOutcome>,
  diagnostics: List<String>,
): List<String> {
  return match outcomes {
    [] => diagnostics,
    [outcome, ...rest] => appendModuleCheckDiagnostics(
      outcomes: rest,
      diagnostics: match outcome {
        ModuleChecked => diagnostics,
        ModuleRejected(report) => list.append(item: report, onto: diagnostics),
        ModulePrepared(loaded: _, prepared: _) => panic("unresolved prepared module outcome"),
      },
    ),
  }
}

function graphDiagnostics(diagnostics: List<String>, acc: List<String>): List<String> {
  return match diagnostics {
    [] => acc,
    [message, ...rest] => if (
      util.contains(s: message, needle: "error[E0501]") == Yes
      || util.contains(s: message, needle: "error[E0502]") == Yes
    ) {
      produce graphDiagnostics(
        diagnostics: rest,
        acc: list.append(item: message, onto: acc),
      )
    } else {
      produce graphDiagnostics(diagnostics: rest, acc: acc)
    },
  }
}

/// Load graph parse-only (for `build` / emit). Structural check is ~100×+
/// slower under the selfhost `V` runtime; emit does not need it.
export function loadGraphForEmit(entryPath: String): LoadResult {
  return loadGo(
    path: entryPath,
    visiting: [],
    loaded: [],
    diags: [],
    overlays: [],
  )
}

/// Target graph loader used by source-law verification. Unlike the emit loader,
/// it also performs the module checks over the exact loaded graph.
export function loadGraphForEmitChecked(entryPath: String): LoadResult {
  return checkLoadedGraphIfClean(
    entryPath: entryPath,
    loaded: loadGraphForEmit(entryPath: entryPath),
  )
}

/// Load and check a web/source graph while resolving open editor buffers before
/// consulting disk. Duplicate normalized overlay paths are rejected even when
/// they are outside the selected graph.
export function loadGraphForEmitCheckedWithOverlays(
  entryPath: String,
  overlays: List<SourceOverlay>,
): LoadResult {
  return loadCheckedGraphWithOverlays(
    entryPath: entryPath,
    overlays: overlays,
    target: OverlaySourceGraph,
  )
}

/// Load and check a POSIX target graph, including its implicit startup module,
/// while resolving open editor buffers before consulting disk.
export function loadGraphForPosixEmitCheckedWithOverlays(
  entryPath: String,
  overlays: List<SourceOverlay>,
): LoadResult {
  return loadCheckedGraphWithOverlays(
    entryPath: entryPath,
    overlays: overlays,
    target: OverlayPosixGraph,
  )
}

/// Load and check an ordinary file-import graph with open-buffer source
/// overlays. This is the target-independent counterpart to the build loaders.
export function loadGraphWithOverlays(
  entryPath: String,
  overlays: List<SourceOverlay>,
): LoadResult {
  return loadCheckedGraphWithOverlays(
    entryPath: entryPath,
    overlays: overlays,
    target: OverlaySourceGraph,
  )
}

/// Parse, without checking, the import graph of `entryPath`, resolving open
/// editor buffers before consulting disk. The language server checks only the
/// edited document, against interfaces from exactly this graph.
///
/// `preloaded` modules (standard-library modules parsed earlier in the same
/// editor step) are reused instead of being read and parsed again.
export function loadImportGraphWithOverlays(
  entryPath: String,
  overlays: List<SourceOverlay>,
  preloaded: List<LoadedModule>,
): LoadResult {
  return match prepareOverlays(overlays: overlays, seen: [], acc: []) {
    OverlaysRejected(message) => LoadResult(modules: [], diagnostics: [message]),
    OverlaysPrepared(normalizedOverlays) => loadGo(
      path: entryPath,
      visiting: [],
      loaded: preloaded,
      diags: [],
      overlays: normalizedOverlays,
    ),
  }
}

function timingNowMs(): Int {
  return match env.get(name: "UNO_TIMING") {
    Some("1") => match hostClock.monotonicMilliseconds(unused: 0) {
      Ok(ms) => ms,
      Err(_) => 0,
    },
    _ => 0,
  }
}

function timingReport(label: String, startedMs: Int): void {
  return match env.get(name: "UNO_TIMING") {
    Some("1") => {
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

function loadCheckedGraphWithOverlays(
  entryPath: String,
  overlays: List<SourceOverlay>,
  target: OverlayGraphTarget,
): LoadResult {
  return match prepareOverlays(overlays: overlays, seen: [], acc: []) {
    OverlaysRejected(message) => LoadResult(modules: [], diagnostics: [message]),
    OverlaysPrepared(normalizedOverlays) => {
        let tLoad = timingNowMs()
        let preloadRoots = match target {
          OverlaySourceGraph => [entryPath],
          OverlayPosixGraph => [entryPath, libraryPath(relative: "std/posix/internal/startup.uno")],
        }
        let preloaded = preloadModulesParallel(roots: preloadRoots, overlays: normalizedOverlays)
        let program = loadGoCached(
          path: entryPath,
          visiting: [],
          loaded: [],
          diags: [],
          overlays: normalizedOverlays,
          preloaded: preloaded,
        )
        let targetGraph = match target {
          OverlaySourceGraph => program,
          OverlayPosixGraph => loadGoCached(
            path: libraryPath(relative: "std/posix/internal/startup.uno"),
            visiting: [],
            loaded: program.modules,
            diags: program.diagnostics,
            overlays: normalizedOverlays,
            preloaded: preloaded,
          ),
        }
        timingReport(label: "load_lex_parse", startedMs: tLoad)
        let tCheck = timingNowMs()
        let checked = checkLoadedGraphIfClean(entryPath: entryPath, loaded: targetGraph)
        timingReport(label: "check_modules", startedMs: tCheck)
        produce checked
    },
  }
}

function prepareOverlays(
  overlays: List<SourceOverlay>,
  seen: List<String>,
  acc: List<SourceOverlay>,
): OverlayPreparation {
  return match overlays {
    [] => OverlaysPrepared(values: acc),
    [overlay, ...rest] => match canonicalRootPath(path: overlay.path) {
      Err(error) => OverlaysRejected(
        message: "error: cannot normalize source overlay `" + overlay.path + "`: " + error.message,
      ),
      Ok(path) => if (match list.find(in: seen, item: path) {
        Some(_) => true,
        None => false,
      }) {
        produce OverlaysRejected(message: "error: duplicate source overlay for normalized path `" + path + "`")
      } else {
        produce prepareOverlays(
          overlays: rest,
          seen: list.prepend(item: path, onto: seen),
          acc: list.prepend(item: SourceOverlay(path: path, source: overlay.source), onto: acc),
        )
      },
    },
  }
}

function sourceOverlayNamed(
  overlays: List<SourceOverlay>,
  path: String,
): Option<SourceOverlay> {
  return match overlays {
    [] => None,
    [overlay, ...rest] => if (overlay.path == path) {
      produce Some(overlay)
    } else {
      produce sourceOverlayNamed(overlays: rest, path: path)
    },
  }
}

/// Native executables have one compiler-owned startup root. It is loaded as a
/// normal private module so its pthread storage and lifecycle policy remain
/// Uno source, while no implicit import enters the user's namespace.
export function loadGraphForPosixEmit(entryPath: String): LoadResult {
  let program = loadGraphForEmit(entryPath: entryPath)
  return loadGo(
    path: libraryPath(relative: "std/posix/internal/startup.uno"),
    visiting: [],
    loaded: program.modules,
    diags: program.diagnostics,
    overlays: [],
  )
}

/// POSIX target graph loader used by source-law verification. Includes the
/// compiler-owned startup module and checks the resulting graph.
export function loadGraphForPosixEmitChecked(entryPath: String): LoadResult {
  return checkLoadedGraphIfClean(
    entryPath: entryPath,
    loaded: loadGraphForPosixEmit(entryPath: entryPath),
  )
}

function parseModuleJob(job: ParseModuleJob): ParseModuleOutcome {
  let overlayPath = if (job.overlays == []) {
    produce job.path
  } else {
    produce match canonicalRootPath(path: job.path) {
      Ok(normalized) => normalized,
      Err(_) => job.path,
    }
  }
  let read = match sourceOverlayNamed(overlays: job.overlays, path: overlayPath) {
    None => hostFs.readText(file: job.path, maximumBytes: 16777216),
    Some(overlay) => Ok(overlay.source),
  }
  return match read {
    Err(_) => ParseModuleFallback,
    Ok(source) => {
      let lexed = lexer.lex(source: source)
      produce match lexed.diagnostics {
        [_, ..._] => ParseModuleFallback,
        [] => {
          let parsed = parser.parse(tokens: lexed.tokens)
          produce match parsed.diagnostics {
            [_, ..._] => ParseModuleFallback,
            [] => ParseModuleReady(entry: ParsedModuleEntry(
              path: job.path,
              source: source,
              module: parsed.module,
              deps: fileDeps(imports: parsed.module.imports, fromPath: job.path),
            )),
          }
        },
      }
    },
  }
}

function stringInSeen(path: String, seen: List<String>): Pred {
  return match seen {
    [] => No,
    [item, ...rest] => if (item == path) { produce Yes } else { produce stringInSeen(path: path, seen: rest) },
  }
}

type WaveNext = WaveNext(frontier: List<String>, seen: List<String>)

function collectUnseenPaths(paths: List<String>, seen: List<String>, frontier: List<String>): WaveNext {
  return match paths {
    [] => WaveNext(frontier: frontier, seen: seen),
    [path, ...rest] => if (stringInSeen(path: path, seen: seen) == Yes) {
      produce collectUnseenPaths(paths: rest, seen: seen, frontier: frontier)
    } else {
      produce collectUnseenPaths(
        paths: rest,
        seen: list.prepend(item: path, onto: seen),
        frontier: list.prepend(item: path, onto: frontier),
      )
    },
  }
}

type WaveFold = WaveFold(cache: List<ParsedModuleEntry>, frontier: List<String>, seen: List<String>)

function collectWaveOutcomes(
  outcomes: List<ParseModuleOutcome>,
  cache: List<ParsedModuleEntry>,
  frontier: List<String>,
  seen: List<String>,
): WaveFold {
  return match outcomes {
    [] => WaveFold(cache: cache, frontier: frontier, seen: seen),
    [outcome, ...rest] => match outcome {
      ParseModuleFallback => collectWaveOutcomes(outcomes: rest, cache: cache, frontier: frontier, seen: seen),
      ParseModuleReady(entry) => {
        let added = collectUnseenPaths(paths: entry.deps, seen: seen, frontier: frontier)
        produce collectWaveOutcomes(
          outcomes: rest,
          cache: list.prepend(item: entry, onto: cache),
          frontier: added.frontier,
          seen: added.seen,
        )
      },
    },
  }
}

function parseModuleJobsSequential(jobs: List<ParseModuleJob>, acc: List<ParseModuleOutcome>): List<ParseModuleOutcome> {
  return match jobs {
    [] => acc,
    [job, ...rest] => parseModuleJobsSequential(
      jobs: rest,
      acc: list.prepend(item: parseModuleJob(job: job), onto: acc),
    ),
  }
}

function preloadWaves(
  frontier: List<String>,
  seen: List<String>,
  cache: List<ParsedModuleEntry>,
  overlays: List<SourceOverlay>,
  processors: Int,
): List<ParsedModuleEntry> {
  return match frontier {
    [] => cache,
    _ => {
      let jobs = list.map(over: frontier, transform: (p: String) => ParseModuleJob(path: p, overlays: overlays))
      let count = match list.length(of: jobs) { Ok(v) => v, Err(_) => 0 }
      let lanes = if (processors < count) { produce processors } else { produce count }
      let outcomes = if (lanes < 2) {
        produce parseModuleJobsSequential(jobs: jobs, acc: [])
      } else {
        produce match runParseBatch(jobs: jobs, operation: parseModuleJob, lanes: lanes) {
          Ok(values) => values,
          Err(_) => parseModuleJobsSequential(jobs: jobs, acc: []),
        }
      }
      let next = collectWaveOutcomes(outcomes: outcomes, cache: cache, frontier: [], seen: seen)
      produce preloadWaves(
        frontier: next.frontier,
        seen: next.seen,
        cache: next.cache,
        overlays: overlays,
        processors: processors,
      )
    },
  }
}

function preloadModulesParallel(roots: List<String>, overlays: List<SourceOverlay>): List<ParsedModuleEntry> {
  let processors = match availableProcessors(unused: 0) {
    Ok(n) => n,
    Err(_) => 1,
  }
  if (processors < 2) {
    return []
  }
  let initial = collectUnseenPaths(paths: roots, seen: [], frontier: [])
  return preloadWaves(frontier: initial.frontier, seen: initial.seen, cache: [], overlays: overlays, processors: processors)
}

function lookupPreloadedModule(preloaded: List<ParsedModuleEntry>, path: String): Option<ParsedModuleEntry> {
  return match preloaded {
    [] => None,
    [entry, ...rest] => if (entry.path == path) {
      produce Some(entry)
    } else {
      produce lookupPreloadedModule(preloaded: rest, path: path)
    },
  }
}

function loadGo(
  path: String,
  visiting: List<String>,
  loaded: List<LoadedModule>,
  diags: List<String>,
  overlays: List<SourceOverlay>,
): LoadResult {
  return loadGoCached(path: path, visiting: visiting, loaded: loaded, diags: diags, overlays: overlays, preloaded: [])
}

function loadGoCached(
  path: String,
  visiting: List<String>,
  loaded: List<LoadedModule>,
  diags: List<String>,
  overlays: List<SourceOverlay>,
  preloaded: List<ParsedModuleEntry>,
): LoadResult {
  return if (overlays == []) {
    produce loadGoAtPath(
      path: path,
      overlayPath: path,
      visiting: visiting,
      loaded: loaded,
      diags: diags,
      overlays: overlays,
      preloaded: preloaded,
    )
  } else {
    produce match canonicalRootPath(path: path) {
      Err(error) => LoadResult(
        modules: loaded,
        diagnostics: list.append(
          item: "error: cannot normalize module path `" + path + "`: " + error.message,
          onto: diags,
        ),
      ),
      Ok(normalizedPath) => loadGoAtPath(
        path: path,
        overlayPath: normalizedPath,
        visiting: visiting,
        loaded: loaded,
        diags: diags,
        overlays: overlays,
        preloaded: preloaded,
      ),
    }
  }
}

function finishLoadedModule(
  path: String,
  source: String,
  module: Module,
  deps: List<String>,
  visiting: List<String>,
  loaded: List<LoadedModule>,
  diags: List<String>,
  overlays: List<SourceOverlay>,
  preloaded: List<ParsedModuleEntry>,
): LoadResult {
  let afterDeps = loadDeps(
    deps: deps,
    visiting: list.prepend(item: path, onto: visiting),
    loaded: loaded,
    diags: diags,
    overlays: overlays,
    preloaded: preloaded,
  )
  let nDecls = match list.length(of: module.decls) {
    Ok(v) => v,
    Err(_) => 0,
  }
  let nSrc = string.length(of: source)
  // Non-empty source with zero decls: usually a frontend/runtime bug
  // (e.g. gen2 lex corrupting the source buffer). Still load the module
  // so emit diagnostics can report path, but attach a loud error.
  let diags2 = if (nSrc > 20 && nDecls == 0) {
    produce list.append(
      item: path + ": error: parse produced 0 decls for non-empty source (len="
        + util.intToString(n: nSrc) + ")",
      onto: afterDeps.diagnostics,
    )
  } else {
    produce afterDeps.diagnostics
  }
  let placement = check.proofFileDiagnostics(path: path, module: module)
  let diags3 = match placement {
    [] => diags2,
    _ => list.append(
      item: diag.renderAll(path: path, source: source, diags: placement),
      onto: diags2,
    ),
  }
  return match selectWebImplementation(path: path) {
    Err(error) => LoadResult(modules: afterDeps.modules, diagnostics: list.append(item: "error: web implementation selection for `" + path + "`: " + error.message, onto: diags3)),
    Ok(implementation) => LoadResult(
      modules: list.append(
        item: LoadedModule(
          path: path,
          source: source,
          module: module,
          webImplementation: implementation,
        ),
        onto: afterDeps.modules,
      ),
      diagnostics: diags3,
    ),
  }
}

function loadGoAtPath(
  path: String,
  overlayPath: String,
  visiting: List<String>,
  loaded: List<LoadedModule>,
  diags: List<String>,
  overlays: List<SourceOverlay>,
  preloaded: List<ParsedModuleEntry>,
): LoadResult {
  if (alreadyLoaded(path: path, loaded: loaded) == Yes) {
    return LoadResult(modules: loaded, diagnostics: diags)
  } else if (isVisiting(path: path, visiting: visiting) == Yes) {
    return LoadResult(
      modules: loaded,
      diagnostics: list.append(
        item: path + ": error[E0501]: cyclic import",
        onto: diags,
      ),
    )
  } else {
    return match lookupPreloadedModule(preloaded: preloaded, path: path) {
      Some(entry) => finishLoadedModule(
        path: path,
        source: entry.source,
        module: entry.module,
        deps: entry.deps,
        visiting: visiting,
        loaded: loaded,
        diags: diags,
        overlays: overlays,
        preloaded: preloaded,
      ),
      None => {
    // An exact normalized editor overlay owns this source boundary. Once
    // selected, lexical/parser errors are returned below and never fall back
    // to reading a stale disk version.
    let read = match sourceOverlayNamed(overlays: overlays, path: overlayPath) {
      None => hostFs.readText(file: path, maximumBytes: 16777216),
      Some(overlay) => Ok(overlay.source),
    }
    produce match read {
      Err(e) => LoadResult(
        modules: loaded,
        diagnostics: list.append(
          item: "error[E0502]: module not found: `file:" + path + "`\n  "
            + path + ": " + e.message,
          onto: diags,
        ),
      ),
      Ok(source) => {
        let srcLenNow = string.length(of: source)
        let lexed = lexer.lex(source: source)
        let srcLenAfterLex = string.length(of: source)
        if (srcLenNow != srcLenAfterLex) {
          // Detect heap corruption of the source buffer during lex.
          produce LoadResult(
            modules: loaded,
            diagnostics: list.append(
              item: path + ": error: source length changed during lex: before="
                + util.intToString(n: srcLenNow) + " after="
                + util.intToString(n: srcLenAfterLex),
              onto: diags,
            ),
          )
        } else if (match list.length(of: lexed.diagnostics) {
          Ok(v) => v > 0,
          Err(_) => false,
        }) {
          let report = diag.renderAll(
            path: path,
            source: source,
            diags: lexed.diagnostics,
          )
          produce LoadResult(
            modules: loaded,
            diagnostics: list.append(item: report, onto: diags),
          )
        } else {
          let parsed = parser.parse(tokens: lexed.tokens)
          if (match list.length(of: parsed.diagnostics) {
            Ok(v) => v > 0,
            Err(_) => false,
          }) {
            let report = diag.renderAll(
              path: path,
              source: source,
              diags: parsed.diagnostics,
            )
            produce LoadResult(
              modules: loaded,
              diagnostics: list.append(item: report, onto: diags),
            )
          } else {
            let deps = fileDeps(
              imports: parsed.module.imports,
              fromPath: path,
            )
            produce finishLoadedModule(
              path: path,
              source: source,
              module: parsed.module,
              deps: deps,
              visiting: visiting,
              loaded: loaded,
              diags: diags,
              overlays: overlays,
              preloaded: preloaded,
            )
          }
        }
      },
    }
      },
    }
  }
}

function requireCapturedImports(imports: List<Import>, fromPath: String, loaded: List<LoadedModule>): Result<void, ModuleGraphError> {
  return match imports {
    [] => Ok(void),
    [item, ...rest] => match importedSourcePath(importPath: importPath(imp: item), fromPath: fromPath) {
      None => requireCapturedImports(imports: rest, fromPath: fromPath, loaded: loaded),
      Some(dependency) => if (alreadyLoaded(path: dependency, loaded: loaded) == Yes) {
        produce requireCapturedImports(imports: rest, fromPath: fromPath, loaded: loaded)
      } else { produce Err(ModuleGraphError(message: "captured module graph is missing `" + dependency + "` imported by `" + fromPath + "`")) },
    },
  }
}


function loadDeps(
  deps: List<String>,
  visiting: List<String>,
  loaded: List<LoadedModule>,
  diags: List<String>,
  overlays: List<SourceOverlay>,
  preloaded: List<ParsedModuleEntry>,
): LoadResult {
  return match deps {
    [] => LoadResult(modules: loaded, diagnostics: diags),
    [d, ...rest] => {
      let r = loadGoCached(
        path: d,
        visiting: visiting,
        loaded: loaded,
        diags: diags,
        overlays: overlays,
        preloaded: preloaded,
      )
      produce loadDeps(
        deps: rest,
        visiting: visiting,
        loaded: r.modules,
        diags: r.diagnostics,
        overlays: overlays,
        preloaded: preloaded,
      )
    },
  }
}

export function importedFunctionsFor(
  imports: List<Import>,
  fromPath: String,
  loaded: List<LoadedModule>,
): List<ImportedFunction> {
  let importer = importerLets(loaded: findLoadedModule(path: fromPath, loaded: loaded))
  let functions = importedFunctions(imports: imports, fromPath: fromPath, loaded: loaded, importer: importer, localCalls: match importer { Some(module) => check.moduleLetsCallLocalFunction(module: module), None => No }, acc: [])
  // A named type import projects its fields even when no imported signature
  // mentions it; `moduleAlias: ""` keeps them projection-only.
  let direct = namedTypeImportProjections(imports: imports, fromPath: fromPath, loaded: loaded, seen: [fromPath], acc: functions)
  let owners = projectionOwners(functions: direct.functions, acc: [])
  return attachProjectionMetadata(pending: owners, seen: direct.seen, loaded: loaded, acc: direct.functions)
}

type DirectProjections = DirectProjections(functions: List<ImportedFunction>, seen: List<String>)

function namedTypeImportProjections(imports: List<Import>, fromPath: String, loaded: List<LoadedModule>, seen: List<String>, acc: List<ImportedFunction>): DirectProjections {
  return match imports {
    [] => DirectProjections(functions: acc, seen: seen),
    [imp, ...rest] => match imp {
      ImpNamed(path: path, items: items, span: _) => if (importsNamedType(items: items) == Yes) {
        produce match importedSourcePath(importPath: path, fromPath: fromPath) {
          Some(resolved) => if (stringListed(items: seen, item: resolved) == Yes) {
            produce namedTypeImportProjections(imports: rest, fromPath: fromPath, loaded: loaded, seen: seen, acc: acc)
          } else {
            produce match findLoadedModule(path: resolved, loaded: loaded) {
              Some(module) => {
                let alias = nameRoles.protocolModuleAlias(importPath: path)
                let projections = collectProjections(decls: module.module.decls, all: module.module.decls, scope: nominalScopeFor(module: module, loaded: loaded), acc: [])
                produce namedTypeImportProjections(
                  imports: rest,
                  fromPath: fromPath,
                  loaded: loaded,
                  seen: list.prepend(item: resolved, onto: seen),
                  acc: list.fold(over: projections, from: acc, with: (entries: List<ImportedFunction>, projection: ImportedFunction) => list.prepend(item: ImportedFunction(
                    moduleAlias: projection.moduleAlias, protocolModuleAlias: alias, moduleIdentity: projection.moduleIdentity,
                    name: projection.name, generics: projection.generics, params: projection.params, ret: projection.ret,
                    isConstructor: projection.isConstructor, isShape: projection.isShape, isValue: projection.isValue,
                    privateFields: projection.privateFields, invokedParams: None,
                  ), onto: entries)),
                )
              },
              None => namedTypeImportProjections(imports: rest, fromPath: fromPath, loaded: loaded, seen: seen, acc: acc),
            }
          },
          None => namedTypeImportProjections(imports: rest, fromPath: fromPath, loaded: loaded, seen: seen, acc: acc),
        }
      } else {
        produce namedTypeImportProjections(imports: rest, fromPath: fromPath, loaded: loaded, seen: seen, acc: acc)
      },
      _ => namedTypeImportProjections(imports: rest, fromPath: fromPath, loaded: loaded, seen: seen, acc: acc),
    },
  }
}

function importsNamedType(items: List<ImportItem>): Pred {
  return match items {
    [] => No,
    [item, ...rest] => item.isType == Yes ? Yes : importsNamedType(items: rest),
  }
}

/// Exported linear type names (`type =File`) from `file:` dependencies, for
/// R-LINEAR cross-module recognition in the importer.
export function importedLinearNamesFor(
  imports: List<Import>,
  fromPath: String,
  loaded: List<LoadedModule>,
): List<String> {
  return importedLinearNames(
    imports: imports,
    fromPath: fromPath,
    loaded: loaded,
    acc: [],
  )
}

export function importedSubsetsFor(
  imports: List<Import>,
  fromPath: String,
  loaded: List<LoadedModule>,
): List<ImportedSubset> {
  return importedSubsets(
    imports: imports,
    fromPath: fromPath,
    loaded: loaded,
    acc: [],
  )
}

/// Raw POSIX types cross a module boundary only through an explicit named type
/// import. This carries both nominal ownership and the exact C spelling into
/// direct extern validation and adapter generation.
export function importedExternTypesFor(
  imports: List<Import>,
  fromPath: String,
  loaded: List<LoadedModule>,
): List<ImportedExternType> {
  return importedExternTypes(
    imports: imports,
    fromPath: fromPath,
    loaded: loaded,
    acc: [],
  )
}

function importedExternTypes(
  imports: List<Import>,
  fromPath: String,
  loaded: List<LoadedModule>,
  acc: List<ImportedExternType>,
): List<ImportedExternType> {
  return match imports {
    [] => acc,
    [imp, ...rest] => {
      let next = match imp {
        ImpNamed(path: path, items: items, span: _) => match importedSourcePath(
          importPath: path,
          fromPath: fromPath,
        ) {
          None => acc,
          Some(resolved) => importedExternTypesFromPath(
            path: resolved,
            items: items,
            loaded: loaded,
            acc: acc,
          ),
        },
        _ => acc,
      }
      produce importedExternTypes(
        imports: rest,
        fromPath: fromPath,
        loaded: loaded,
        acc: next,
      )
    },
  }
}

function importedExternTypesFromPath(
  path: String,
  items: List<ImportItem>,
  loaded: List<LoadedModule>,
  acc: List<ImportedExternType>,
): List<ImportedExternType> {
  return match loaded {
    [] => acc,
    [module, ...rest] => if (module.path == path) {
      produce importedExternTypesFromDecls(
        decls: module.module.decls,
        moduleIdentity: path,
        items: items,
        acc: acc,
      )
    } else {
      produce importedExternTypesFromPath(
        path: path,
        items: items,
        loaded: rest,
        acc: acc,
      )
    },
  }
}

function importedExternTypesFromDecls(
  decls: List<Decl>,
  moduleIdentity: String,
  items: List<ImportItem>,
  acc: List<ImportedExternType>,
): List<ImportedExternType> {
  return match decls {
    [] => acc,
    [decl, ...rest] => {
      let next = match decl {
        DExternTarget(
          path: _,
          target: _,
          body: ExternDeclarations(types: types, functionTypes: _, constants: _, callbacks: _, functions: _),
          span: _,
        ) => importedExternTypesFromTypes(
          types: types,
          moduleIdentity: moduleIdentity,
          items: items,
          acc: acc,
        ),
        _ => acc,
      }
      produce importedExternTypesFromDecls(
        decls: rest,
        moduleIdentity: moduleIdentity,
        items: items,
        acc: next,
      )
    },
  }
}

function importedExternTypesFromTypes(
  types: List<ExternType>,
  moduleIdentity: String,
  items: List<ImportItem>,
  acc: List<ImportedExternType>,
): List<ImportedExternType> {
  return match types {
    [] => acc,
    [foreignType, ...rest] => importedExternTypesFromTypes(
      types: rest,
      moduleIdentity: moduleIdentity,
      items: items,
      acc: if (foreignType.exported == Exported && importedTypeItemNamed(
        items: items,
        name: foreignType.local,
        allowConstructor: No,
      ) == Yes) {
        produce list.prepend(
          item: ImportedExternType(
            moduleIdentity: moduleIdentity,
            name: foreignType.local,
            foreign: foreignType.foreign,
            linear: foreignType.linear,
            carrier: foreignType.carrier,
            span: foreignType.span,
          ),
          onto: acc,
        )
      } else {
        produce acc
      },
    ),
  }
}

function importedTypeItemNamed(items: List<ImportItem>, name: String, allowConstructor: Pred): Pred {
  return match items {
    [] => No,
    [item, ...rest] => if (item.name == name && (item.isType == Yes || allowConstructor == Yes)) {
      produce Yes
    } else {
      produce importedTypeItemNamed(items: rest, name: name, allowConstructor: allowConstructor)
    },
  }
}

function importedSubsets(
  imports: List<Import>,
  fromPath: String,
  loaded: List<LoadedModule>,
  acc: List<ImportedSubset>,
): List<ImportedSubset> {
  return match imports {
    [] => acc,
    [imp, ...rest] => {
      let path = importPath(imp: imp)
      let next = match importedSourcePath(importPath: path, fromPath: fromPath) {
        None => acc,
        Some(resolved) => importedSubsetsFromPath(
          path: resolved,
          loaded: loaded,
          graph: loaded,
          acc: acc,
        ),
      }
      produce importedSubsets(
        imports: rest,
        fromPath: fromPath,
        loaded: loaded,
        acc: next,
      )
    },
  }
}

function importedSubsetsFromPath(
  path: String,
  loaded: List<LoadedModule>,
  graph: List<LoadedModule>,
  acc: List<ImportedSubset>,
): List<ImportedSubset> {
  return match loaded {
    [] => acc,
    [module, ...rest] => if (module.path == path) {
      produce importedSubsetsFromDecls(decls: module.module.decls, moduleIdentity: path, scope: nominalScopeFor(module: module, loaded: graph), acc: acc)
    } else {
      produce importedSubsetsFromPath(path: path, loaded: rest, graph: graph, acc: acc)
    },
  }
}

function importedSubsetsFromDecls(
  decls: List<Decl>,
  moduleIdentity: String,
  scope: NominalScope,
  acc: List<ImportedSubset>,
): List<ImportedSubset> {
  return match decls {
    [] => acc,
    [decl, ...rest] => {
      let next = match decl {
        DTypeSubset(
          name: name,
          linear: _,
          generics: _,
          constructors: constructors,
          parent: parent,
          exported: Exported,
          span: _,
        ) => list.append(
          item: ImportedSubset(
            moduleIdentity: moduleIdentity,
            name: canonicalTypeName(name: name, scope: scope),
            constructors: constructors,
            parent: canonicalTypeName(name: parent, scope: scope),
          ),
          onto: acc,
        ),
        _ => acc,
      }
      produce importedSubsetsFromDecls(decls: rest, moduleIdentity: moduleIdentity, scope: scope, acc: next)
    },
  }
}

/// Every user-declared nominal is identified by `owner::Name`, so a same-named
/// type from an importer or another module cannot satisfy an imported signature.
type NominalScope = NominalScope(
  owner: String,
  path: String,
  declared: List<String>,
  foreign: List<String>,
  imported: List<NamedValue<String>>,
)

/// Standard-library and package modules are owned by their import specifier,
/// not an installation path.
export function nominalOwner(path: String): String {
  return match moduleNameUnder(path: path, root: packagePath(relative: "")) {
    Some(name) => "pkg:" + name,
    None => match moduleNameUnder(path: path, root: libraryPath(relative: "std/")) {
      None => path,
      Some(name) => match stringIndexOf(s: name, needle: "/", from: 0) {
        None => path,
        Some(at) => string.slice(of: name, from: 0, to: at) + ":" + string.slice(
          of: name,
          from: match at + 1 { Ok(next) => next, Err(_) => at },
          to: string.length(of: name),
        ),
      },
    },
  }
}

/// `std/uno/list` for a standard-library module and `pkg/formats/xml` for a
/// first-party package module: the root of its web artifact name. Other modules
/// belong to the user.
function distributionModuleName(path: String): Option<String> {
  return match moduleNameUnder(path: path, root: libraryPath(relative: "std/")) {
    Some(name) => Some("std/" + name),
    None => match moduleNameUnder(path: path, root: packagePath(relative: "")) {
      Some(name) => Some("pkg/" + name),
      None => None,
    },
  }
}

function moduleNameUnder(path: String, root: String): Option<String> {
  if (util.startsWith(s: path, prefix: root) == No || util.endsWith(s: path, suffix: ".uno") == No) {
    return None
  }
  return Some(string.slice(
    of: path,
    from: string.length(of: root),
    to: match string.length(of: path) - 4 { Ok(end) => end, Err(_) => string.length(of: path) },
  ))
}

function stringIndexOf(s: String, needle: String, from: Int): Option<Int> {
  let n = string.length(of: s)
  if (!(from < n)) {
    return None
  } else if (string.slice(of: s, from: from, to: match from + 1 { Ok(v) => v, Err(_) => n }) == needle) {
    return Some(from)
  } else {
    return stringIndexOf(s: s, needle: needle, from: match from + 1 { Ok(v) => v, Err(_) => n })
  }
}

function findLoadedModule(path: String, loaded: List<LoadedModule>): Option<LoadedModule> {
  return match loaded {
    [] => None,
    [module, ...rest] => if (module.path == path) {
      produce Some(module)
    } else {
      produce findLoadedModule(path: path, loaded: rest)
    },
  }
}

function nominalScopeFor(module: LoadedModule, loaded: List<LoadedModule>): NominalScope {
  return NominalScope(
    owner: nominalOwner(path: module.path),
    path: module.path,
    declared: declaredNominalNames(decls: module.module.decls, acc: []),
    foreign: foreignNominalNames(decls: module.module.decls, acc: []),
    imported: namedTypeImportOrigins(
      imports: module.module.imports,
      fromPath: module.path,
      loaded: loaded,
      acc: [],
    ),
  )
}

function declaredNominalNames(decls: List<Decl>, acc: List<String>): List<String> {
  return match decls {
    [] => acc,
    [decl, ...rest] => declaredNominalNames(decls: rest, acc: match decl {
      DType(name: name, linear: _, generics: _, ctors: _, exported: _, span: _) => list.prepend(item: name, onto: acc),
      DTypeSubset(name: name, linear: _, generics: _, constructors: _, parent: _, exported: _, span: _) => list.prepend(item: name, onto: acc),
      DTypeEquation(name: name, linear: _, generics: _, rhs: _, exported: _, span: _) => list.prepend(item: name, onto: acc),
      _ => acc,
    }),
  }
}

function foreignNominalNames(decls: List<Decl>, acc: List<String>): List<String> {
  return match decls {
    [] => acc,
    [decl, ...rest] => foreignNominalNames(decls: rest, acc: match decl {
      DExternTarget(
        path: _,
        target: _,
        body: ExternDeclarations(types: types, functionTypes: functionTypes, constants: _, callbacks: _, functions: _),
        span: _,
      ) => list.fold(
        over: functionTypes,
        from: list.fold(over: types, from: acc, with: (names: List<String>, foreignType: ExternType) => list.prepend(item: foreignType.local, onto: names)),
        with: (names: List<String>, functionType: ExternFunctionType) => list.prepend(item: functionType.local, onto: names),
      ),
      _ => acc,
    }),
  }
}

function namedTypeImportOrigins(
  imports: List<Import>,
  fromPath: String,
  loaded: List<LoadedModule>,
  acc: List<NamedValue<String>>,
): List<NamedValue<String>> {
  return match imports {
    [] => acc,
    [imp, ...rest] => namedTypeImportOrigins(
      imports: rest,
      fromPath: fromPath,
      loaded: loaded,
      acc: match imp {
        ImpNamed(path: importPath, items: items, span: _) => match importedSourcePath(importPath: importPath, fromPath: fromPath) {
          None => acc,
          Some(resolved) => list.fold(over: items, from: acc, with: (origins: List<NamedValue<String>>, item: ImportItem) => match canonicalImportedType(path: resolved, name: item.name, explicit: item.isType, loaded: loaded, depth: 8) {
            Some(origin) => list.prepend(item: NamedValue(name: item.name, value: origin), onto: origins),
            None => origins,
          }),
        },
        _ => acc,
      },
    ),
  }
}

function canonicalImportedType(path: String, name: String, explicit: Pred, loaded: List<LoadedModule>, depth: Int): Option<String> {
  return match findLoadedModule(path: path, loaded: loaded) {
    None => None,
    Some(module) => if (explicit == No) {
      // Only a constructor import that also names its declaring type is an annotation binding.
      produce if (exportsConstructedType(decls: module.module.decls, name: name) == Yes) {
        produce Some(nominalOwner(path: path) + "::" + name)
      } else {
        produce None
      }
    } else if (stringListed(items: declaredNominalNames(decls: module.module.decls, acc: []), item: name) == Yes) {
      produce Some(nominalOwner(path: path) + "::" + name)
    } else if (stringListed(items: foreignNominalNames(decls: module.module.decls, acc: []), item: name) == Yes) {
      produce Some(path + "::" + name)
    } else if (depth > 0) {
      produce namedTypeImportSource(
        imports: module.module.imports,
        fromPath: path,
        name: name,
        loaded: loaded,
        depth: match depth - 1 { Ok(next) => next, Err(_) => 0 },
      )
    } else {
      produce None
    },
  }
}

function exportsConstructedType(decls: List<Decl>, name: String): Pred {
  return match decls {
    [] => No,
    [decl, ...rest] => match decl {
      DType(name: typeName, linear: _, generics: _, ctors: [_, ..._], exported: Exported, span: _) => if (typeName == name) {
        produce Yes
      } else {
        produce exportsConstructedType(decls: rest, name: name)
      },
      _ => exportsConstructedType(decls: rest, name: name),
    },
  }
}

function namedTypeImportSource(imports: List<Import>, fromPath: String, name: String, loaded: List<LoadedModule>, depth: Int): Option<String> {
  return match imports {
    [] => None,
    [imp, ...rest] => {
      let origin = match imp {
        ImpNamed(path: importPath, items: items, span: _) => if (importedTypeItemNamed(items: items, name: name, allowConstructor: Yes) == Yes) {
          produce match importedSourcePath(importPath: importPath, fromPath: fromPath) {
            Some(source) => canonicalImportedType(path: source, name: name, explicit: importedTypeItemNamed(items: items, name: name, allowConstructor: No), loaded: loaded, depth: depth),
            None => None,
          }
        } else { produce None },
        _ => None,
      }
      produce match origin {
        Some(canonical) => Some(canonical),
        None => namedTypeImportSource(imports: rest, fromPath: fromPath, name: name, loaded: loaded, depth: depth),
      }
    },
  }
}

function stringListed(items: List<String>, item: String): Pred {
  return match items {
    [] => No,
    [head, ...rest] => if (head == item) { produce Yes } else { produce stringListed(items: rest, item: item) },
  }
}

function namedOrigin(origins: List<NamedValue<String>>, name: String): Option<String> {
  return match origins {
    [] => None,
    [origin, ...rest] => if (origin.name == name) { produce Some(origin.value) } else { produce namedOrigin(origins: rest, name: name) },
  }
}

/// Built-in and prelude names stay unqualified; the checker owns them.
function canonicalTypeName(name: String, scope: NominalScope): String {
  if (isBuiltinTypeName(name: name) == Yes) {
    return name
  } else if (stringListed(items: scope.declared, item: name) == Yes) {
    return scope.owner + "::" + name
  } else if (stringListed(items: scope.foreign, item: name) == Yes) {
    return scope.path + "::" + name
  } else {
    return match namedOrigin(origins: scope.imported, name: name) {
      Some(canonical) => canonical,
      None => name,
    }
  }
}

function isBuiltinTypeName(name: String): Pred {
  return check.isBuiltinTypeName(name: name)
}

function canonicalTypeExpr(te: TypeExpr, generics: List<String>, scope: NominalScope): TypeExpr {
  return match te {
    TENamed(name: name, args: args, linear: linear) => TENamed(
      name: if (stringListed(items: generics, item: name) == Yes) {
        produce name
      } else {
        produce canonicalTypeName(name: name, scope: scope)
      },
      args: list.map(over: args, transform: (arg: TypeExpr) => canonicalTypeExpr(te: arg, generics: generics, scope: scope)),
      linear: linear,
    ),
    TERecord(fields: fields) => TERecord(fields: list.map(over: fields, transform: (field: NamedValue<TypeExpr>) => NamedValue(name: field.name, value: canonicalTypeExpr(te: field.value, generics: generics, scope: scope)))),
    TEFun(params: params, ret: ret) => TEFun(
      params: list.map(over: params, transform: (param: LabeledValue<TypeExpr>) => LabeledValue(label: param.label, value: canonicalTypeExpr(te: param.value, generics: generics, scope: scope))),
      ret: canonicalTypeExpr(te: ret, generics: generics, scope: scope),
    ),
    _ => te,
  }
}

function importedLinearNames(
  imports: List<Import>,
  fromPath: String,
  loaded: List<LoadedModule>,
  acc: List<String>,
): List<String> {
  return match imports {
    [] => acc,
    [imp, ...rest] => {
      let path = importPath(imp: imp)
      let next = match importedSourcePath(importPath: path, fromPath: fromPath) {
        None => acc,
        Some(resolved) => importedLinearNamesFromPath(
          path: resolved,
          moduleAlias: nominalOwner(path: resolved),
          loaded: loaded,
          acc: acc,
        ),
      }
      produce importedLinearNames(
        imports: rest,
        fromPath: fromPath,
        loaded: loaded,
        acc: next,
      )
    },
  }
}

function importedLinearNamesFromPath(
  path: String,
  moduleAlias: String,
  loaded: List<LoadedModule>,
  acc: List<String>,
): List<String> {
  return match loaded {
    [] => acc,
    [module, ...rest] => if (module.path == path) {
      produce exportedLinearNamesFromDecls(
        decls: module.module.decls,
        moduleAlias: moduleAlias,
        externAlias: path,
        acc: acc,
      )
    } else {
      produce importedLinearNamesFromPath(
        path: path,
        moduleAlias: moduleAlias,
        loaded: rest,
        acc: acc,
      )
    },
  }
}

function exportedLinearNamesFromDecls(
  decls: List<Decl>,
  moduleAlias: String,
  externAlias: String,
  acc: List<String>,
): List<String> {
  return match decls {
    [] => acc,
    [decl, ...rest] => {
      let next = match decl {
        DType(name: name, linear: Linear, generics: _, ctors: _, exported: Exported, span: _) =>
          list.prepend(item: moduleAlias + "::" + name, onto: acc),
        DTypeEquation(name: name, linear: Linear, generics: _, rhs: _, exported: Exported, span: _) =>
          list.prepend(item: moduleAlias + "::" + name, onto: acc),
        DTypeSubset(
          name: name,
          linear: Linear,
          generics: _,
          constructors: _,
          parent: _,
          exported: Exported,
          span: _,
        ) => list.prepend(item: moduleAlias + "::" + name, onto: acc),
        DExternTarget(
          path: _,
          target: _,
          body: ExternDeclarations(types: types, functionTypes: _, constants: _, callbacks: _, functions: _),
          span: _,
        ) => exportedLinearExternNames(
          types: types,
          moduleAlias: externAlias,
          acc: acc,
        ),
        _ => acc,
      }
      produce exportedLinearNamesFromDecls(
        decls: rest,
        moduleAlias: moduleAlias,
        externAlias: externAlias,
        acc: next,
      )
    },
  }
}

function exportedLinearExternNames(
  types: List<ExternType>,
  moduleAlias: String,
  acc: List<String>,
): List<String> {
  return match types {
    [] => acc,
    [foreignType, ...rest] => exportedLinearExternNames(
      types: rest,
      moduleAlias: moduleAlias,
      acc: if (foreignType.exported == Exported && foreignType.linear == Linear) {
        produce list.prepend(
          item: moduleAlias + "::" + foreignType.local,
          onto: acc,
        )
      } else {
        produce acc
      },
    ),
  }
}

/// One import edge: the resolved module path and the names through which code
/// in the importer reaches it (its namespace alias and its operator-protocol
/// alias). Web declaration selection follows only edges that reached code uses.
export type ImportEdge = ImportEdge(path: String, names: List<String>)

export function importEdges(imports: List<Import>, fromPath: String): List<ImportEdge> {
  return match imports {
    [] => [],
    [imp, ...rest] => {
      let path = importPath(imp: imp)
      let protocolAlias = nameRoles.protocolModuleAlias(importPath: path)
      let aliases = match imp {
        ImpPlain(path: _, span: _) => [moduleAliasFromImportPath(path: path), protocolAlias],
        ImpAlias(path: _, name: name, span: _) => [name, protocolAlias],
        ImpNamed(path: _, items: _, span: _) => [protocolAlias],
      }
      let later = importEdges(imports: rest, fromPath: fromPath)
      produce match importedSourcePath(importPath: path, fromPath: fromPath) {
        None => later,
        Some(resolved) => list.prepend(item: ImportEdge(path: resolved, names: aliases), onto: later),
      }
    },
  }
}

/// Analyze an import only when some `let` initializer can reach it.
function importerLets(loaded: Option<LoadedModule>): Option<Module> {
  return match loaded {
    None => None,
    Some(module) => list.fold(over: module.module.decls, from: No, with: (found: Pred, decl: Decl) => match decl { DLet(name: _, linear: _, ty: _, value: _, exported: _, span: _) => Yes, _ => found }) == Yes ? Some(module.module) : None,
  }
}

function importNeedsAnalysis(imp: Import, alias: String, importer: Option<Module>, localCalls: Pred): Pred {
  return match importer {
    None => No,
    Some(module) => if (importIsTypeOnly(imp: imp) == Yes) {
      produce No
    } else if (localCalls == Yes) {
      produce Yes
    } else {
      produce match imp {
        ImpNamed(path: _, items: _, span: _) => Yes,
        _ => check.moduleLetsMention(module: module, name: alias),
      }
    },
  }
}

function importIsTypeOnly(imp: Import): Pred {
  return match imp {
    ImpNamed(path: _, items: [first, ...rest], span: _) => list.fold(over: rest, from: first.isType, with: (only: Pred, item: ImportItem) => only == Yes ? item.isType : No),
    _ => No,
  }
}

/// The checker models these by name and never reads recorded parameters.
function isModeledStdModule(path: String): Pred {
  return (util.endsWith(s: path, suffix: "/std/uno/list.uno") == Yes || util.endsWith(s: path, suffix: "/std/uno/option.uno") == Yes
    || util.endsWith(s: path, suffix: "/std/uno/result.uno") == Yes || util.endsWith(s: path, suffix: "/std/uno/dict.uno") == Yes
    || util.endsWith(s: path, suffix: "/std/uno/set.uno") == Yes || util.endsWith(s: path, suffix: "/std/uno/string.uno") == Yes
    || util.endsWith(s: path, suffix: "/std/uno/schema.uno") == Yes) ? Yes : No
}

function importedFunctions(
  imports: List<Import>,
  fromPath: String,
  loaded: List<LoadedModule>,
  importer: Option<Module>,
  localCalls: Pred,
  acc: List<ImportedFunction>,
): List<ImportedFunction> {
  return match imports {
    [] => acc,
    [imp, ...rest] => {
      let path = importPath(imp: imp)
      let protocolAlias = nameRoles.protocolModuleAlias(importPath: path)
      let alias = match imp {
        ImpPlain(path: _, span: _) => moduleAliasFromImportPath(path: path),
        ImpAlias(path: _, name: name, span: _) => name,
        ImpNamed(path: _, items: _, span: _) => protocolAlias,
      }
      let next = match importedSourcePath(importPath: path, fromPath: fromPath) {
        None => acc,
        Some(resolved) => importedFunctionsFromPath(
          path: resolved,
          moduleAlias: alias,
          protocolModuleAlias: protocolAlias,
          loaded: loaded,
          graph: loaded,
          analyze: importNeedsAnalysis(imp: imp, alias: alias, importer: importer, localCalls: localCalls) == Yes && isModeledStdModule(path: resolved) == No ? Yes : No,
          acc: acc,
        ),
      }
      produce importedFunctions(
        imports: rest,
        fromPath: fromPath,
        loaded: loaded,
        importer: importer,
        localCalls: localCalls,
        acc: next,
      )
    },
  }
}

function projectionOwners(functions: List<ImportedFunction>, acc: List<String>): List<String> {
  return list.fold(over: functions, from: acc, with: (owners: List<String>, signature: ImportedFunction) =>
    list.fold(over: signature.params, from: projectionTypeOwners(ty: signature.ret, acc: owners), with: (paths: List<String>, param: LabeledValue<TypeExpr>) =>
      projectionTypeOwners(ty: param.value, acc: paths)))
}

function projectionTypeOwners(ty: TypeExpr, acc: List<String>): List<String> {
  return match ty {
    TENamed(name: name, args: args, linear: _) => {
      let next = if (util.contains(s: name, needle: "::") == Yes) {
        produce match projectionOwnerEnd(name: name, at: string.length(of: name)) {
          Some(at) => {
            let owner = string.slice(of: name, from: 0, to: at)
            produce stringListed(items: acc, item: owner) == Yes ? acc : list.prepend(item: owner, onto: acc)
          },
          None => acc,
        }
      } else { produce acc }
      produce list.fold(over: args, from: next, with: (owners: List<String>, arg: TypeExpr) => projectionTypeOwners(ty: arg, acc: owners))
    },
    TERecord(fields: fields) => list.fold(over: fields, from: acc, with: (owners: List<String>, field: NamedValue<TypeExpr>) => projectionTypeOwners(ty: field.value, acc: owners)),
    TEFun(params: params, ret: ret) => list.fold(over: params, from: projectionTypeOwners(ty: ret, acc: acc), with: (owners: List<String>, param: LabeledValue<TypeExpr>) => projectionTypeOwners(ty: param.value, acc: owners)),
    _ => acc,
  }
}

function projectionOwnerEnd(name: String, at: Int): Option<Int> {
  return match at - 2 {
    Ok(start) => if (start >= 0) {
      produce if (string.slice(of: name, from: start, to: at) == "::") {
        produce Some(start)
      } else {
        produce projectionOwnerEnd(name: name, at: match at - 1 { Ok(previous) => previous, Err(_) => 0 })
      }
    } else { produce None },
    Err(_) => None,
  }
}

function attachProjectionMetadata(pending: List<String>, seen: List<String>, loaded: List<LoadedModule>, acc: List<ImportedFunction>): List<ImportedFunction> {
  return match pending {
    [] => acc,
    [owner, ...rest] => {
      let path = if (util.startsWith(s: owner, prefix: "/") == Yes) {
        produce Some(owner)
      } else { produce importedSourcePath(importPath: owner, fromPath: "") }
      produce match path {
        Some(source) => if (stringListed(items: seen, item: source) == Yes) {
          produce attachProjectionMetadata(pending: rest, seen: seen, loaded: loaded, acc: acc)
        } else {
          let nextSeen = list.prepend(item: source, onto: seen)
          produce match findLoadedModule(path: source, loaded: loaded) {
            None => attachProjectionMetadata(pending: rest, seen: nextSeen, loaded: loaded, acc: acc),
            Some(module) => {
              let scope = nominalScopeFor(module: module, loaded: loaded)
              let projections = collectProjections(decls: module.module.decls, all: module.module.decls, scope: scope, acc: [])
              produce attachProjectionMetadata(
                pending: projectionOwners(functions: projections, acc: rest),
                seen: nextSeen,
                loaded: loaded,
                acc: list.fold(over: projections, from: acc, with: (entries: List<ImportedFunction>, projection: ImportedFunction) => list.prepend(item: projection, onto: entries)),
              )
            },
          }
        },
        None => attachProjectionMetadata(pending: rest, seen: seen, loaded: loaded, acc: acc),
      }
    },
  }
}

function collectProjections(decls: List<Decl>, all: List<Decl>, scope: NominalScope, acc: List<ImportedFunction>): List<ImportedFunction> {
  return match decls {
    [] => acc,
    [decl, ...rest] => {
      let next = match decl {
        DType(name: name, linear: linear, generics: generics, ctors: [CtorShape(name: _, fields: fields)], exported: _, span: _) =>
          list.prepend(item: shapeProjection(name: name, linear: linear, generics: generics, fields: fields, scope: scope), onto: acc),
        // Other ADTs project only constructor payload types, as metadata-only entries,
        // so importers can decide recursive comparability (§10.1).
        DType(name: name, linear: linear, generics: generics, ctors: ctors, exported: _, span: _) =>
          list.fold(over: ctors, from: acc, with: (entries: List<ImportedFunction>, ctor: Ctor) => match ctor {
            CtorNullary(name: _) => entries,
            CtorPayload(name: constructor, ty: payload) => list.prepend(item: variantProjection(typeName: name, linear: linear, generics: generics, constructor: constructor,
              params: [LabeledValue(label: None, value: canonicalTypeExpr(te: payload, generics: generics, scope: scope))], scope: scope), onto: entries),
            CtorShape(name: constructor, fields: fields) => list.prepend(item: variantProjection(typeName: name, linear: linear, generics: generics, constructor: constructor,
              params: list.map(over: fields, transform: (field: CtorField) => LabeledValue(label: Some(field.name), value: canonicalTypeExpr(te: field.ty, generics: generics, scope: scope))), scope: scope), onto: entries),
          }),
        DTypeSubset(name: name, linear: linear, generics: generics, constructors: [constructor], parent: parent, exported: _, span: _) =>
          match localConstructorFields(decls: all, typeName: parent, constructor: constructor) {
            Some(fields) => list.prepend(item: shapeProjection(name: name, linear: linear, generics: generics, fields: fields, scope: scope), onto: acc),
            None => acc,
          },
        DExternTarget(path: _, target: _, body: ExternDeclarations(types: types, functionTypes: _, constants: _, callbacks: _, functions: _), span: _) =>
          list.fold(over: types, from: acc, with: (entries: List<ImportedFunction>, carrier: ExternType) => match carrier.carrier {
            None => entries,
            Some(field) => list.prepend(item: ImportedFunction(
              moduleAlias: "", protocolModuleAlias: "", moduleIdentity: scope.path, name: carrier.local, generics: [],
              params: [LabeledValue(label: Some(field), value: TENamed(name: "Int", args: [], linear: Unrestricted))],
              ret: TENamed(name: scope.path + "::" + carrier.local, args: [], linear: carrier.linear),
              isConstructor: No, isShape: Yes, isValue: No, privateFields: [], invokedParams: None,
            ), onto: entries),
          }),
        _ => acc,
      }
      produce collectProjections(decls: rest, all: all, scope: scope, acc: next)
    },
  }
}

function shapeProjection(name: String, linear: Linearity, generics: List<String>, fields: List<CtorField>, scope: NominalScope): ImportedFunction {
  return ImportedFunction(
    moduleAlias: "", protocolModuleAlias: "", moduleIdentity: scope.path, name: name, generics: generics,
    params: list.map(over: fields, transform: (field: CtorField) => LabeledValue(label: Some(field.name), value: canonicalTypeExpr(te: field.ty, generics: generics, scope: scope))),
    ret: TENamed(name: scope.owner + "::" + name, args: genericTypeArguments(names: generics), linear: linear),
    isConstructor: No, isShape: Yes, isValue: No, privateFields: privateCtorFieldNames(fields: fields), invokedParams: None,
  )
}

function variantProjection(typeName: String, linear: Linearity, generics: List<String>, constructor: String, params: List<LabeledValue<TypeExpr>>, scope: NominalScope): ImportedFunction {
  return ImportedFunction(
    moduleAlias: "", protocolModuleAlias: "", moduleIdentity: scope.path, name: constructor, generics: generics,
    params: params,
    ret: TENamed(name: scope.owner + "::" + typeName, args: genericTypeArguments(names: generics), linear: linear),
    isConstructor: No, isShape: No, isValue: No, privateFields: [], invokedParams: None,
  )
}

function localConstructorFields(decls: List<Decl>, typeName: String, constructor: String): Option<List<CtorField>> {
  return match decls {
    [] => None,
    [decl, ...rest] => match decl {
      DType(name: name, linear: _, generics: _, ctors: ctors, exported: _, span: _) => if (name == typeName) {
        produce constructorShapeFields(ctors: ctors, constructor: constructor)
      } else {
        produce localConstructorFields(decls: rest, typeName: typeName, constructor: constructor)
      },
      _ => localConstructorFields(decls: rest, typeName: typeName, constructor: constructor),
    },
  }
}

function constructorShapeFields(ctors: List<Ctor>, constructor: String): Option<List<CtorField>> {
  return match ctors {
    [] => None,
    [CtorShape(name: name, fields: fields), ...rest] => if (name == constructor) {
      produce Some(fields)
    } else {
      produce constructorShapeFields(ctors: rest, constructor: constructor)
    },
    [_, ...rest] => constructorShapeFields(ctors: rest, constructor: constructor),
  }
}

function importedFunctionsFromPath(
  path: String,
  moduleAlias: String,
  protocolModuleAlias: String,
  loaded: List<LoadedModule>,
  graph: List<LoadedModule>,
  analyze: Pred,
  acc: List<ImportedFunction>,
): List<ImportedFunction> {
  return match loaded {
    [] => acc,
    [module, ...rest] => if (module.path == path) {
      produce importedFunctionsFromDecls(
        decls: module.module.decls,
        invoked: analyze == Yes ? check.moduleInvokedParameters(module: module.module) : [],
        moduleAlias: moduleAlias,
        protocolModuleAlias: protocolModuleAlias,
        moduleIdentity: path,
        scope: nominalScopeFor(module: module, loaded: graph),
        acc: acc,
      )
    } else {
      produce importedFunctionsFromPath(
        path: path,
        moduleAlias: moduleAlias,
        protocolModuleAlias: protocolModuleAlias,
        loaded: rest,
        graph: graph,
        analyze: analyze,
        acc: acc,
      )
    },
  }
}

function initInvokedParams(invoked: List<NamedValue<List<String>>>, name: String): Option<List<String>> {
  return match invoked {
    [] => None,
    [entry, ...rest] => entry.name == name ? Some(entry.value) : initInvokedParams(invoked: rest, name: name),
  }
}

function importedFunctionsFromDecls(
  decls: List<Decl>,
  invoked: List<NamedValue<List<String>>>,
  moduleAlias: String,
  protocolModuleAlias: String,
  moduleIdentity: String,
  scope: NominalScope,
  acc: List<ImportedFunction>,
): List<ImportedFunction> {
  return match decls {
    [] => acc,
    [decl, ...rest] => {
      let next = match decl {
        DFunction(
          name: name,
          generics: generics,
          params: params,
          ret: ret,
          body: _,
          exported: exported,
          isAsync: _,
          span: _,
        ) => if (exported == Exported) {
          produce list.append(
            item: ImportedFunction(
              moduleAlias: moduleAlias,
              protocolModuleAlias: protocolModuleAlias,
              moduleIdentity: moduleIdentity,
              name: name,
              generics: generics,
              params: list.map(over: params, transform: (parameter: Param) => LabeledValue(label: Some(parameter.name), value: canonicalTypeExpr(te: parameter.ty, generics: generics, scope: scope))),
              ret: canonicalTypeExpr(te: ret, generics: generics, scope: scope),
              isConstructor: No,
              isShape: No,
              isValue: No,
              privateFields: [],
              invokedParams: initInvokedParams(invoked: invoked, name: name),
            ),
            onto: acc,
          )
        } else {
          produce acc
        },
        DLet(name: name, linear: _, ty: ty, value: _, exported: exported, span: _) => if (exported == Exported) {
          produce match ty {
            Some(valueType) => list.append(
              item: ImportedFunction(
                moduleAlias: moduleAlias,
                protocolModuleAlias: protocolModuleAlias,
                moduleIdentity: moduleIdentity,
                name: name,
                generics: [],
                params: [],
                ret: canonicalTypeExpr(te: valueType, generics: [], scope: scope),
                isConstructor: No,
                isShape: No,
                isValue: Yes,
                privateFields: [],
                invokedParams: None,
              ),
              onto: acc,
            ),
            None => list.append(item: ImportedFunction(
              moduleAlias: moduleAlias,
              protocolModuleAlias: protocolModuleAlias,
              moduleIdentity: moduleIdentity,
              name: name,
              generics: [],
              params: [],
              ret: TEHole,
              isConstructor: No,
              isShape: No,
              isValue: Yes,
              privateFields: [],
              invokedParams: None,
            ), onto: acc),
          }
        } else {
          produce acc
        },
        DTypeEquation(name: _, linear: _, generics: _, rhs: _, exported: _, span: _) => acc,
        DTypeSubset(name: _, linear: _, generics: _, constructors: _, parent: _, exported: _, span: _) => acc,
        DType(
          name: typeName,
          linear: linear,
          generics: generics,
          ctors: ctors,
          exported: Exported,
          span: span,
        ) => importedCtorFunctions(
          ctors: ctors,
          shape: match ctors { [CtorShape(name: _, fields: _)] => Yes, _ => No },
          typeName: typeName,
          generics: generics,
          linear: linear,
          moduleAlias: moduleAlias,
          protocolModuleAlias: protocolModuleAlias,
          moduleIdentity: moduleIdentity,
          scope: scope,
          span: span,
          acc: acc,
        ),
        DType(name: _, linear: _, generics: _, ctors: _, exported: Internal, span: _) => acc,
        DExtern(path: _, fns: _, span: _) => acc,
        DExternTarget(path: _, target: _, body: ExternDeclarations(types: types, functionTypes: _, constants: _, callbacks: _, functions: _), span: _) =>
          importedCarrierConstructors(
            types: types,
            moduleAlias: moduleAlias,
            protocolModuleAlias: protocolModuleAlias,
            moduleIdentity: moduleIdentity,
            scope: scope,
            acc: acc,
          ),
        DExternTarget(path: _, target: _, body: _, span: _) => acc,
        DTest(name: _, body: _, span: _) => acc,
        DLaw(name: _, params: _, claim: _, exported: _, span: _) => acc,
        DProof(target: _, params: _, body: _, span: _) => acc,
      }
      produce importedFunctionsFromDecls(
        decls: rest,
        invoked: invoked,
        moduleAlias: moduleAlias,
        protocolModuleAlias: protocolModuleAlias,
        moduleIdentity: moduleIdentity,
        scope: scope,
        acc: next,
      )
    },
  }
}

function importedCarrierConstructors(
  types: List<ExternType>,
  moduleAlias: String,
  protocolModuleAlias: String,
  moduleIdentity: String,
  scope: NominalScope,
  acc: List<ImportedFunction>,
): List<ImportedFunction> {
  return list.fold(over: types, from: acc, with: (functions: List<ImportedFunction>, foreignType: ExternType) => match foreignType.carrier {
    Some(field) => if (foreignType.exported == Exported) {
      produce list.append(
        item: ImportedFunction(
          moduleAlias: moduleAlias,
          protocolModuleAlias: protocolModuleAlias,
          moduleIdentity: moduleIdentity,
          name: foreignType.local,
          generics: [],
          params: [LabeledValue(label: Some(field), value: TENamed(name: "Int", args: [], linear: Unrestricted))],
          ret: canonicalTypeExpr(te: TENamed(name: foreignType.local, args: [], linear: foreignType.linear), generics: [], scope: scope),
          isConstructor: Yes,
          isShape: Yes,
          isValue: No,
          privateFields: [],
          invokedParams: None,
        ),
        onto: functions,
      )
    } else { produce functions },
    None => functions,
  })
}

function importedCtorFunctions(
  ctors: List<Ctor>,
  shape: Pred,
  typeName: String,
  generics: List<String>,
  linear: Linearity,
  moduleAlias: String,
  protocolModuleAlias: String,
  moduleIdentity: String,
  scope: NominalScope,
  span: Span,
  acc: List<ImportedFunction>,
): List<ImportedFunction> {
  return match ctors {
    [] => acc,
    [ctor, ...rest] => {
      let owned = canonicalTypeExpr(
        te: TENamed(
          name: typeName,
          args: genericTypeArguments(names: generics),
          linear: linear,
        ),
        generics: generics,
        scope: scope,
      )
      let imported = match ctor {
        CtorNullary(name: name) => ImportedFunction(
          moduleAlias: moduleAlias,
          protocolModuleAlias: protocolModuleAlias,
          moduleIdentity: moduleIdentity,
          name: name,
          generics: generics,
          params: [],
          ret: owned,
          isConstructor: Yes,
          isShape: No,
          isValue: No,
          privateFields: [],
          invokedParams: None,
        ),
        CtorPayload(name: name, ty: ty) => ImportedFunction(
          moduleAlias: moduleAlias,
          protocolModuleAlias: protocolModuleAlias,
          moduleIdentity: moduleIdentity,
          name: name,
          generics: generics,
          params: [LabeledValue(label: None, value: canonicalTypeExpr(te: ty, generics: generics, scope: scope))],
          ret: owned,
          isConstructor: Yes,
          isShape: No,
          isValue: No,
          privateFields: [],
          invokedParams: None,
        ),
        CtorShape(name: name, fields: fields) => ImportedFunction(
          moduleAlias: moduleAlias,
          protocolModuleAlias: protocolModuleAlias,
          moduleIdentity: moduleIdentity,
          name: name,
          generics: generics,
          params: list.map(over: fields, transform: (field: CtorField) => LabeledValue(label: Some(field.name), value: canonicalTypeExpr(te: field.ty, generics: generics, scope: scope))),
          ret: owned,
          isConstructor: Yes,
          isShape: shape,
          isValue: No,
          privateFields: privateCtorFieldNames(fields: fields), invokedParams: None,
        ),
      }
      produce importedCtorFunctions(
        ctors: rest,
        shape: shape,
        typeName: typeName,
        generics: generics,
        linear: linear,
        moduleAlias: moduleAlias,
        protocolModuleAlias: protocolModuleAlias,
        moduleIdentity: moduleIdentity,
        scope: scope,
        span: span,
        acc: list.append(item: imported, onto: acc),
      )
    },
  }
}

function genericTypeArguments(names: List<String>): List<TypeExpr> {
  return match names {
    [] => [],
    [name, ...rest] => list.prepend(
      item: TENamed(name: name, args: [], linear: Unrestricted),
      onto: genericTypeArguments(names: rest),
    ),
  }
}




function privateCtorFieldNames(fields: List<CtorField>): List<String> {
  return match fields {
    [] => [],
    [field, ...rest] => if (field.isPrivate == Yes) {
      produce list.prepend(item: field.name, onto: privateCtorFieldNames(fields: rest))
    } else {
      produce privateCtorFieldNames(fields: rest)
    },
  }
}

function moduleAliasFromImportPath(path: String): String {
  let n = string.length(of: path)
  let cut = moduleAliasLastSep(path: path, i: 0, last: 0)
  let base = string.slice(of: path, from: cut, to: n)
  if (util.endsWith(s: base, suffix: ".uno") == Yes) {
    return string.slice(
      of: base,
      from: 0,
      to: match string.length(of: base) - 4 {
        Ok(v) => v,
        Err(_) => string.length(of: base),
      },
    )
  } else {
    return base
  }
}




function moduleAliasLastSep(path: String, i: Int, last: Int): Int {
  let n = string.length(of: path)
  if (!(i < n)) {
    return last
  } else {
    let ch = util.charAt(s: path, i: i)
    let next = match i + 1 { Ok(v) => v, Err(_) => n }
    return moduleAliasLastSep(
      path: path,
      i: next,
      last: if (ch == "/" || ch == ":") { produce next } else { produce last },
    )
  }
}

function alreadyLoaded(path: String, loaded: List<LoadedModule>): Pred {
  return match loaded {
    [] => No,
    [m, ...rest] => if (m.path == path) {
      produce Yes
    } else {
      produce alreadyLoaded(path: path, loaded: rest)
    },
  }
}

function isVisiting(path: String, visiting: List<String>): Pred {
  return match list.find(in: visiting, item: path) {
    Some(_) => Yes,
    None => No,
  }
}

function fileDeps(
  imports: List<Import>,
  fromPath: String,
): List<String> {
  return fileDepsGo(
    imports: imports,
    fromPath: fromPath,
    acc: [],
  )
}

function fileDepsGo(
  imports: List<Import>,
  fromPath: String,
  acc: List<String>,
): List<String> {
  return match imports {
    [] => acc,
    [imp, ...rest] => {
      let path = importPath(imp: imp)
      if (util.startsWith(s: path, prefix: "file:") == Yes) {
        if (util.endsWith(s: path, suffix: ".uno") == Yes) {
          let resolved = resolveFileImport(fromPath: fromPath, importPath: path)
          produce fileDepsGo(
            imports: rest,
            fromPath: fromPath,
            acc: list.append(item: resolved, onto: acc),
          )
        } else {
          produce fileDepsGo(
            imports: rest,
            fromPath: fromPath,
            acc: acc,
          )
        }
      } else {
        produce match distributionSourcePath(importPath: path) {
          None => fileDepsGo(
            imports: rest,
            fromPath: fromPath,
            acc: acc,
          ),
          Some(resolved) => fileDepsGo(
            imports: rest,
            fromPath: fromPath,
            acc: list.append(item: resolved, onto: acc),
          ),
        }
      }
    },
  }
}

/// The source file a `uno:`, `posix:`, `web:` or `pkg:` import names. Every
/// such module enters the graph, including runtime-backed ones, so exported
/// overloads and protocols remain the single source of truth for checking and
/// lowering. `None` for `file:`, unknown schemes and names that are not
/// canonical, which the checker reports as E0502.
export function distributionModulePath(importPath: String): Option<String> {
  return match stringIndexOf(s: importPath, needle: ":", from: 0) {
    None => None,
    Some(colon) => {
      let start = match colon + 1 { Ok(v) => v, Err(_) => colon }
      let scheme = string.slice(of: importPath, from: 0, to: start)
      let name = string.slice(of: importPath, from: start, to: string.length(of: importPath)) + ".uno"
      produce if (util.hasCanonicalModuleName(path: importPath, scheme: scheme) == No) {
        produce None
      } else {
        produce match scheme {
          "uno:" => Some(libraryPath(relative: "std/uno/" + name)),
          "posix:" => Some(libraryPath(relative: "std/posix/" + name)),
          "web:" => Some(libraryPath(relative: "std/web/" + name)),
          "pkg:" => Some(packagePath(relative: name)),
          _ => None,
        }
      }
    },
  }
}

function distributionSourcePath(importPath: String): Option<String> {
  return match distributionModulePath(importPath: importPath) {
    None => None,
    Some(sourcePath) => match hostFs.presence(file: sourcePath) {
      Ok(Present) => Some(sourcePath),
      Ok(Missing) => None,
      Err(error) => { io.eprint(message: "error: cannot inspect " + sourcePath + ": " + error.message) produce None },
    },
  }
}


/// Name the runtime artifact whose inspection failed, not only the module.
function runtimeInspectionError(relative: String, error: SystemError): SystemError {
  return SystemError(
    kind: error.kind,
    operation: error.operation,
    subject: Some(libraryPath(relative: relative)),
    code: error.code,
    message: "cannot inspect web runtime `" + libraryPath(relative: relative) + "`: " + error.message,
  )
}

/// Select the web implementation once while capturing this source module.
/// Native source ownership and source checking remain explicit in the variants.
function selectWebImplementation(path: String): Result<WebImplementation, SystemError> {
  return match standardUnoSourceName(path: path) {
    None => Ok(SourceImplementation),
    Some(name) => {
      let canonical = "std/uno/" + name + ".mjs"
      produce match hostFs.presence(file: libraryPath(relative: "runtime/" + canonical)) {
        Err(error) => Err(runtimeInspectionError(relative: "runtime/" + canonical, error: error)),
        Ok(Present) => Ok(CanonicalRuntime(path: canonical)),
        Ok(Missing) => {
          let optimized = "std/uno/" + name + ".web.mjs"
          produce match hostFs.presence(file: libraryPath(relative: "runtime/" + optimized)) {
            Err(error) => Err(runtimeInspectionError(relative: "runtime/" + optimized, error: error)),
            Ok(Present) => Ok(OptimizedWebRuntime(path: optimized)),
            Ok(Missing) => Ok(SourceImplementation),
          }
        },
      }
    },
  }
}




function standardUnoSourceName(path: String): Option<String> {
  let unoSourceRoot = libraryPath(relative: "std/uno/")
  if (util.startsWith(s: path, prefix: unoSourceRoot) == No
    || util.endsWith(s: path, suffix: ".uno") == No) {
    return None
  }

  let nameWithSuffix = string.slice(
    of: path,
    from: string.length(of: unoSourceRoot),
    to: string.length(of: path),
  )
  let name = string.slice(
    of: nameWithSuffix,
    from: 0,
    to: match string.length(of: nameWithSuffix) - 4 {
      Ok(value) => value,
      Err(_) => string.length(of: nameWithSuffix),
    },
  )
  return Some(name)
}

/// The source file an import names, whether or not it exists.
export function importedSourcePath(importPath: String, fromPath: String): Option<String> {
  if (util.startsWith(s: importPath, prefix: "file:") == Yes) {
    return if (util.endsWith(s: importPath, suffix: ".uno") == Yes) {
      produce Some(resolveFileImport(fromPath: fromPath, importPath: importPath))
    } else {
      produce None
    }
  } else {
    return distributionModulePath(importPath: importPath)
  }
}

function importPath(imp: Import): String {
  return match imp {
    ImpPlain(path: p, span: _) => p,
    ImpAlias(path: p, name: _, span: _) => p,
    ImpNamed(path: p, items: _, span: _) => p,
  }
}

/// Resolve `file:./x.uno` relative to the importing file's directory.
export function resolveFileImport(fromPath: String, importPath: String): String {
  let rest = string.slice(of: importPath, from: 5, to: string.length(of: importPath))
  if (util.startsWith(s: rest, prefix: "./") == Yes) {
    let rel = string.slice(of: rest, from: 2, to: string.length(of: rest))
    let dir = dirOf(path: fromPath)
    return normalizePath(path: joinPath(dir: dir, rel: rel))
  } else if (util.startsWith(s: rest, prefix: "../") == Yes) {
    let dir = dirOf(path: fromPath)
    return normalizePath(path: joinPath(dir: dir, rel: rest))
  } else {
    return normalizePath(path: rest)
  }
}

function normalizePath(path: String): String {
  let absolute = util.startsWith(s: path, prefix: "/")
  let parts = normalizePathGo(
    path: path,
    i: 0,
    start: 0,
    parts: [],
  )
  let joined = util.join(parts: parts, sep: "/")
  return match absolute {
    Yes => "/" + joined,
    No => joined,
  }
}

function normalizePathGo(
  path: String,
  i: Int,
  start: Int,
  parts: List<String>,
): List<String> {
  let n = string.length(of: path)
  if (i == n) {
    let segment = string.slice(of: path, from: start, to: i)
    return normalizeSegment(segment: segment, parts: parts)
  } else {
    let ch = util.charAt(s: path, i: i)
    let next = match i + 1 { Ok(v) => v, Err(_) => n }
    if (ch == "/") {
      let segment = string.slice(of: path, from: start, to: i)
      return normalizePathGo(
        path: path,
        i: next,
        start: next,
        parts: normalizeSegment(segment: segment, parts: parts),
      )
    } else {
      return normalizePathGo(path: path, i: next, start: start, parts: parts)
    }
  }
}

function normalizeSegment(segment: String, parts: List<String>): List<String> {
  if (segment == "" || segment == ".") {
    return parts
  } else if (segment == "..") {
    return dropLastPath(parts: parts)
  } else {
    return list.append(item: segment, onto: parts)
  }
}

function dropLastPath(parts: List<String>): List<String> {
  return match parts {
    [] => [],
    [_] => [],
    [head, ...rest] => list.prepend(item: head, onto: dropLastPath(parts: rest)),
  }
}

export function dirOf(path: String): String {
  let slash = lastSlash(path: path, i: 0, last: -1)
  if (slash < 0) {
    return "."
  } else {
    return string.slice(of: path, from: 0, to: slash)
  }
}

function lastSlash(path: String, i: Int, last: Int): Int {
  let n = string.length(of: path)
  if (!(i < n)) {
    return last
  } else {
    let ch = util.charAt(s: path, i: i)
    let i2 = match i + 1 {
      Ok(v) => v,
      Err(_) => i,
    }
    if (ch == "/") {
      return lastSlash(path: path, i: i2, last: i)
    } else {
      return lastSlash(path: path, i: i2, last: last)
    }
  }
}

function joinPath(dir: String, rel: String): String {
  if (dir == "." || dir == "") {
    return rel
  } else if (util.endsWith(s: dir, suffix: "/") == Yes) {
    return dir + rel
  } else {
    return dir + "/" + rel
  }
}

export function pathStem(path: String): String {
  let base = basename(path: path)
  if (util.endsWith(s: base, suffix: ".uno") == Yes) {
    let n = string.length(of: base)
    return string.slice(of: base, from: 0, to: match n - 4 {
      Ok(v) => v,
      Err(_) => n,
    })
  } else {
    return base
  }
}

function basename(path: String): String {
  let n = string.length(of: path)
  let slash = lastSlash(path: path, i: 0, last: -1)
  if (slash < 0) {
    return path
  } else {
    let from = match slash + 1 {
      Ok(v) => v,
      Err(_) => 0,
    }
    return string.slice(of: path, from: from, to: n)
  }
}

/// Mangle a filesystem path into a valid Rust identifier prefix.
export function manglePath(path: String): String {
  return "m_" + mangleGo(rest: path, acc: "")
}

function mangleGo(rest: String, acc: String): String {
  let n = string.length(of: rest)
  if (n == 0) {
    return acc
  } else {
    let ch = util.charAt(s: rest, i: 0)
    let more = string.slice(of: rest, from: 1, to: n)
    let piece = if (util.isIdentContinue(ch: ch) == Yes) {
      produce ch
    } else {
      produce "_"
    }
    return mangleGo(rest: more, acc: acc + piece)
  }
}

/// Emission reads the already selected implementation, never live filesystem state.
export function webImplementationFor(path: String, loaded: List<LoadedModule>): Result<WebImplementation, SystemError> {
  let canonical = try canonicalRootPath(path: path)
  return webImplementationAtPath(path: canonical, loaded: loaded)
}
function webImplementationAtPath(path: String, loaded: List<LoadedModule>): Result<WebImplementation, SystemError> {
  return match loaded {
    [] => Err(SystemError(kind: Other, operation: "modules.webImplementationFor", subject: Some(path), code: None, message: "checked module graph has no implementation snapshot for `" + path + "`")),
    [module, ...rest] => {
      let identity = try canonicalRootPath(path: module.path)
      produce identity == path ? Ok(module.webImplementation) : webImplementationAtPath(path: path, loaded: rest)
    },
  }
}
