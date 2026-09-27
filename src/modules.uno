// Multi-module graph: resolve file: imports, load + order dependencies.

import "uno:list"
import "uno:string"
import "posix:io"
import { Present, Missing } from "posix:fs"
import "posix:env"
import "posix:path" as hostPath
import { type SystemError } from "posix:system"
import "file:./host_fs.uno" as hostFs
import "file:./util.uno" as util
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
  ImportedFunction,
  ImportedSubset,
  ImportedExternType,
} from "file:./check.uno"
import "file:./ast.uno" as ast
import {
  type Module,
  type Import,
  type ImportItem,
  type Decl,
  type Ctor,
  type CtorField,
  type Param,
  type TypeExpr,
  type ExternType,
  Param,
  TENamed,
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
} from "file:./ast.uno"

export type LoadedModule = LoadedModule(
  path: String,
  source: String,
  module: Module,
  emitSource: Pred,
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
  functions: List<ImportedFunction>,
  linearTypeNames: List<String>,
  subsets: List<ImportedSubset>,
  externTypes: List<ImportedExternType>,
)

type ModuleCheckOutcome =
  | ModuleChecked
  | ModuleRejected(report: String)

/// Compiler-private finite batch. `run` is synchronous: jobs and operation
/// remain borrowed until every pthread has joined, and the returned list has
/// exactly one slot for every input job.
extern "rt:compiler/module_check" {
  function availableProcessors(unused: Int): Result<Int, Int>
  function run(
    jobs: List<ModuleCheckJob>,
    operation: (ModuleCheckJob) => ModuleCheckOutcome,
    lanes: Int,
  ): Result<List<ModuleCheckOutcome>, Int>
}

/// Root-relative standard-library path. External projects set UNO_LIB to the
/// compiler distribution's `lib` directory; repository builds use `lib`.
export function libraryPath(relative: String): String {
  return match env.get(name: "UNO_LIB") {
    Some(root) => if (string.length(of: root) > 0) {
      produce absoluteLibraryRoot(root: root) + "/" + relative
    } else {
      produce "lib/" + relative
    },
    None => "lib/" + relative,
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

/// File imports are resolved relative to their importing module. Preserve the
/// caller-facing convenience of a relative UNO_LIB without letting that path
/// be interpreted a second time relative to a standard-library source file.
function absoluteLibraryRoot(root: String): String {
  if (util.startsWith(s: root, prefix: "/") == Yes) {
    return root
  }
  return match hostPath.currentDirectory(unused: 0) {
    Err(_) => root,
    Ok(directory) => hostPath.display(path: directory) + "/" + root,
  }
}

/// Load graph with structural check on every module (for `check` CLI).
export function loadGraph(entryPath: String): LoadResult {
  return checkLoadedGraphIfClean(
    entryPath: entryPath,
    loaded: loadGo(
      path: entryPath,
      visiting: [],
      loaded: [],
      diags: [],
      overlays: [],
    ),
  )
}

function checkLoadedGraphIfClean(entryPath: String, loaded: LoadResult): LoadResult {
  let graphErrors = graphDiagnostics(diagnostics: loaded.diagnostics, acc: [])
  return match graphErrors {
    [] => checkLoadedGraph(entryPath: entryPath, loaded: loaded),
    _ => LoadResult(modules: loaded.modules, diagnostics: graphErrors),
  }
}

function checkLoadedGraph(entryPath: String, loaded: LoadResult): LoadResult {
  let jobs = moduleCheckJobs(
    entryPath: entryPath,
    pending: loaded.modules,
    allModules: loaded.modules,
    acc: [],
  )
  let count = match list.length(of: jobs) {
    Ok(value) => value,
    Err(_) => panic("module check job count overflow"),
  }
  if (count < 2) {
    return LoadResult(
      modules: loaded.modules,
      diagnostics: appendModuleCheckDiagnostics(
        outcomes: checkModuleJobsSequential(jobs: jobs, acc: []),
        diagnostics: loaded.diagnostics,
      ),
    )
  }
  return match availableProcessors(unused: 0) {
    // The native boundary has already logged the actionable POSIX failure.
    // Checking remains correct with one caller lane when optional capacity is
    // unavailable.
    Err(_) => LoadResult(
      modules: loaded.modules,
      diagnostics: appendModuleCheckDiagnostics(
        outcomes: checkModuleJobsSequential(jobs: jobs, acc: []),
        diagnostics: loaded.diagnostics,
      ),
    ),
    Ok(processors) => {
      let moduleLanes = if (processors < count) { produce processors } else { produce count }
      if (moduleLanes < 2) {
        produce LoadResult(
          modules: loaded.modules,
          diagnostics: appendModuleCheckDiagnostics(
            outcomes: checkModuleJobsSequential(jobs: jobs, acc: []),
            diagnostics: loaded.diagnostics,
          ),
        )
      } else {
        produce match run(
          jobs: jobs,
          operation: checkModuleJob,
          lanes: moduleLanes,
        ) {
          Err(_) => LoadResult(
            modules: loaded.modules,
            diagnostics: appendModuleCheckDiagnostics(
              outcomes: checkModuleJobsSequential(jobs: jobs, acc: []),
              diagnostics: loaded.diagnostics,
            ),
          ),
          Ok(outcomes) => LoadResult(
            modules: loaded.modules,
            diagnostics: appendModuleCheckDiagnostics(
              outcomes: outcomes,
              diagnostics: loaded.diagnostics,
            ),
          ),
        }
      }
    },
  }
}

function moduleCheckJobs(
  entryPath: String,
  pending: List<LoadedModule>,
  allModules: List<LoadedModule>,
  acc: List<ModuleCheckJob>,
): List<ModuleCheckJob> {
  return match pending {
    [] => acc,
    [loaded, ...rest] => {
      let shouldCheck = if (loaded.emitSource == Yes || loaded.path == entryPath) {
        produce depsAllExist(deps: fileDeps(
          imports: loaded.module.imports,
          fromPath: loaded.path,
        ))
      } else {
        produce No
      }
      let next = match shouldCheck {
        No => acc,
        Yes => list.append(
          item: ModuleCheckJob(
            loaded: loaded,
            functions: importedFunctionsFor(
              imports: loaded.module.imports,
              fromPath: loaded.path,
              loaded: allModules,
            ),
            linearTypeNames: importedLinearNamesFor(
              imports: loaded.module.imports,
              fromPath: loaded.path,
              loaded: allModules,
            ),
            subsets: importedSubsetsFor(
              imports: loaded.module.imports,
              fromPath: loaded.path,
              loaded: allModules,
            ),
            externTypes: importedExternTypesFor(
              imports: loaded.module.imports,
              fromPath: loaded.path,
              loaded: allModules,
            ),
          ),
          onto: acc,
        ),
      }
      produce moduleCheckJobs(
        entryPath: entryPath,
        pending: rest,
        allModules: allModules,
        acc: next,
      )
    },
  }
}

function checkModuleJob(job: ModuleCheckJob): ModuleCheckOutcome {
  let checked = check.checkModuleWithImports(
    module: job.loaded.module,
    functions: job.functions,
    linearTypeNames: job.linearTypeNames,
    subsets: job.subsets,
    externTypes: job.externTypes,
  )
  return if (match list.length(of: checked.diagnostics) {
    Ok(value) => value > 0,
    Err(_) => panic("module check diagnostic count overflow"),
  }) {
    produce ModuleRejected(report: diag.renderAll(
      path: job.loaded.path,
      source: job.loaded.source,
      diags: checked.diagnostics,
    ))
  } else {
    produce ModuleChecked
  }
}

function checkModuleJobsSequential(
  jobs: List<ModuleCheckJob>,
  acc: List<ModuleCheckOutcome>,
): List<ModuleCheckOutcome> {
  return match jobs {
    [] => acc,
    [job, ...rest] => checkModuleJobsSequential(
      jobs: rest,
      acc: list.append(item: checkModuleJob(job: job), onto: acc),
    ),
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

function loadCheckedGraphWithOverlays(
  entryPath: String,
  overlays: List<SourceOverlay>,
  target: OverlayGraphTarget,
): LoadResult {
  return match prepareOverlays(overlays: overlays, seen: [], acc: []) {
    OverlaysRejected(message) => LoadResult(modules: [], diagnostics: [message]),
    OverlaysPrepared(normalizedOverlays) => {
        let program = loadGo(
          path: entryPath,
          visiting: [],
          loaded: [],
          diags: [],
          overlays: normalizedOverlays,
        )
        let targetGraph = match target {
          OverlaySourceGraph => program,
          OverlayPosixGraph => loadGo(
            path: libraryPath(relative: "std/posix/startup.uno"),
            visiting: [],
            loaded: program.modules,
            diags: program.diagnostics,
            overlays: normalizedOverlays,
          ),
        }
        produce checkLoadedGraphIfClean(entryPath: entryPath, loaded: targetGraph)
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
    path: libraryPath(relative: "std/posix/startup.uno"),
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

function loadGo(
  path: String,
  visiting: List<String>,
  loaded: List<LoadedModule>,
  diags: List<String>,
  overlays: List<SourceOverlay>,
): LoadResult {
  return if (overlays == []) {
    produce loadGoAtPath(
      path: path,
      overlayPath: path,
      visiting: visiting,
      loaded: loaded,
      diags: diags,
      overlays: overlays,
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
      ),
    }
  }
}

function loadGoAtPath(
  path: String,
  overlayPath: String,
  visiting: List<String>,
  loaded: List<LoadedModule>,
  diags: List<String>,
  overlays: List<SourceOverlay>,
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
    // An exact normalized editor overlay owns this source boundary. Once
    // selected, lexical/parser errors are returned below and never fall back
    // to reading a stale disk version.
    let read = match sourceOverlayNamed(overlays: overlays, path: overlayPath) {
      None => hostFs.readText(file: path, maximumBytes: 16777216),
      Some(overlay) => Ok(overlay.source),
    }
    return match read {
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
            // Resolve dependencies before publishing the importer so the
            // finished graph remains deterministic post-order input to checks.
            let deps = fileDeps(
              imports: parsed.module.imports,
              fromPath: path,
            )
            // Load file: deps first (post-order).
            let afterDeps = loadDeps(
              deps: deps,
              visiting: list.prepend(item: path, onto: visiting),
              loaded: loaded,
              diags: diags,
              overlays: overlays,
            )
            let ownsSource = sourceOwnsTargetImplementation(path: path)
            let nDecls = match list.length(of: parsed.module.decls) {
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
            let placement = check.proofFileDiagnostics(path: path, module: parsed.module)
            let diags3 = match placement {
              [] => diags2,
              _ => list.append(
                item: diag.renderAll(path: path, source: source, diags: placement),
                onto: diags2,
              ),
            }
            let lm = LoadedModule(
              path: path,
              source: source,
              module: parsed.module,
              emitSource: ownsSource,
            )
            produce LoadResult(
              modules: list.append(item: lm, onto: afterDeps.modules),
              diagnostics: diags3,
            )
          }
        }
      },
    }
  }
}

function depsAllExist(deps: List<String>): Pred {
  return match deps {
    [] => Yes,
    [path, ...rest] => match hostFs.presence(file: path) {
      Ok(Present) => depsAllExist(deps: rest),
      Ok(Missing) => No,
      Err(error) => {
        io.eprint(message: "error: cannot inspect " + path + ": " + error.message)
        produce No
      },
    },
  }
}

function loadDeps(
  deps: List<String>,
  visiting: List<String>,
  loaded: List<LoadedModule>,
  diags: List<String>,
  overlays: List<SourceOverlay>,
): LoadResult {
  return match deps {
    [] => LoadResult(modules: loaded, diagnostics: diags),
    [d, ...rest] => {
      let r = loadGo(
        path: d,
        visiting: visiting,
        loaded: loaded,
        diags: diags,
        overlays: overlays,
      )
      produce loadDeps(
        deps: rest,
        visiting: visiting,
        loaded: r.modules,
        diags: r.diagnostics,
        overlays: overlays,
      )
    },
  }
}

export function importedFunctionsFor(
  imports: List<Import>,
  fromPath: String,
  loaded: List<LoadedModule>,
): List<ImportedFunction> {
  return importedFunctions(
    imports: imports,
    fromPath: fromPath,
    loaded: loaded,
    acc: [],
  )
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
      acc: if (foreignType.exported && importedTypeItemNamed(
        items: items,
        name: foreignType.local,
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

function importedTypeItemNamed(items: List<ImportItem>, name: String): Pred {
  return match items {
    [] => No,
    [item, ...rest] => if (item.isType && item.name == name) {
      produce Yes
    } else {
      produce importedTypeItemNamed(items: rest, name: name)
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
  acc: List<ImportedSubset>,
): List<ImportedSubset> {
  return match loaded {
    [] => acc,
    [module, ...rest] => if (module.path == path) {
      produce importedSubsetsFromDecls(decls: module.module.decls, acc: acc)
    } else {
      produce importedSubsetsFromPath(path: path, loaded: rest, acc: acc)
    },
  }
}

function importedSubsetsFromDecls(
  decls: List<Decl>,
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
          exported: true,
          span: _,
        ) => list.append(
          item: ImportedSubset(name: name, constructors: constructors, parent: parent),
          onto: acc,
        ),
        _ => acc,
      }
      produce importedSubsetsFromDecls(decls: rest, acc: next)
    },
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
          moduleAlias: resolved,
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
  acc: List<String>,
): List<String> {
  return match decls {
    [] => acc,
    [decl, ...rest] => {
      let next = match decl {
        DType(name: name, linear: true, generics: _, ctors: _, exported: true, span: _) =>
          list.prepend(item: moduleAlias + "::" + name, onto: acc),
        DTypeEquation(name: name, linear: true, generics: _, rhs: _, exported: true, span: _) =>
          list.prepend(item: moduleAlias + "::" + name, onto: acc),
        DTypeSubset(
          name: name,
          linear: true,
          generics: _,
          constructors: _,
          parent: _,
          exported: true,
          span: _,
        ) => list.prepend(item: moduleAlias + "::" + name, onto: acc),
        DExternTarget(
          path: _,
          target: _,
          body: ExternDeclarations(types: types, functionTypes: _, constants: _, callbacks: _, functions: _),
          span: _,
        ) => exportedLinearExternNames(
          types: types,
          moduleAlias: moduleAlias,
          acc: acc,
        ),
        _ => acc,
      }
      produce exportedLinearNamesFromDecls(
        decls: rest,
        moduleAlias: moduleAlias,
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
      acc: if (foreignType.exported && foreignType.linear) {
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

function importedFunctions(
  imports: List<Import>,
  fromPath: String,
  loaded: List<LoadedModule>,
  acc: List<ImportedFunction>,
): List<ImportedFunction> {
  return match imports {
    [] => acc,
    [imp, ...rest] => {
      let path = importPath(imp: imp)
      let alias = match imp {
        ImpPlain(path: _, span: _) => moduleAliasFromImportPath(path: path),
        ImpAlias(path: _, name: name, span: _) => name,
        ImpNamed(path: _, items: _, span: _) => protocolModuleAlias(importPath: path),
      }
      let next = match importedSourcePath(importPath: path, fromPath: fromPath) {
        None => acc,
        Some(resolved) => importedFunctionsFromPath(
          path: resolved,
          moduleAlias: alias,
          loaded: loaded,
          acc: acc,
        ),
      }
      produce importedFunctions(
        imports: rest,
        fromPath: fromPath,
        loaded: loaded,
        acc: next,
      )
    },
  }
}

function importedFunctionsFromPath(
  path: String,
  moduleAlias: String,
  loaded: List<LoadedModule>,
  acc: List<ImportedFunction>,
): List<ImportedFunction> {
  return match loaded {
    [] => acc,
    [module, ...rest] => if (module.path == path) {
      produce importedFunctionsFromDecls(
        decls: module.module.decls,
        moduleAlias: moduleAlias,
        moduleIdentity: path,
        acc: acc,
      )
    } else {
      produce importedFunctionsFromPath(
        path: path,
        moduleAlias: moduleAlias,
        loaded: rest,
        acc: acc,
      )
    },
  }
}

function importedFunctionsFromDecls(
  decls: List<Decl>,
  moduleAlias: String,
  moduleIdentity: String,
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
        ) => if (exported) {
          produce list.append(
            item: ImportedFunction(
              moduleAlias: moduleAlias,
              moduleIdentity: moduleIdentity,
              name: name,
              generics: generics,
              params: params,
              ret: ret,
              isConstructor: false,
              isValue: false,
              privateFields: [],
            ),
            onto: acc,
          )
        } else {
          produce acc
        },
        DLet(name: name, linear: _, ty: ty, value: _, exported: exported, span: _) => if (exported) {
          produce match ty {
            Some(valueType) => list.append(
              item: ImportedFunction(
                moduleAlias: moduleAlias,
                moduleIdentity: moduleIdentity,
                name: name,
                generics: [],
                params: [],
                ret: valueType,
                isConstructor: false,
                isValue: true,
                privateFields: [],
              ),
              onto: acc,
            ),
            None => acc,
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
          exported: true,
          span: span,
        ) => importedCtorFunctions(
          ctors: ctors,
          typeName: typeName,
          generics: generics,
          linear: linear,
          moduleAlias: moduleAlias,
          moduleIdentity: moduleIdentity,
          span: span,
          acc: acc,
        ),
        DType(name: _, linear: _, generics: _, ctors: _, exported: false, span: _) => acc,
        DExtern(path: _, fns: _, span: _) => acc,
        DExternTarget(path: _, target: _, body: _, span: _) => acc,
        DTest(name: _, body: _, span: _) => acc,
        DLaw(name: _, params: _, claim: _, exported: _, span: _) => acc,
        DProof(target: _, params: _, body: _, span: _) => acc,
      }
      produce importedFunctionsFromDecls(
        decls: rest,
        moduleAlias: moduleAlias,
        moduleIdentity: moduleIdentity,
        acc: next,
      )
    },
  }
}

function importedCtorFunctions(
  ctors: List<Ctor>,
  typeName: String,
  generics: List<String>,
  linear: Bool,
  moduleAlias: String,
  moduleIdentity: String,
  span: Span,
  acc: List<ImportedFunction>,
): List<ImportedFunction> {
  return match ctors {
    [] => acc,
    [ctor, ...rest] => {
      let imported = match ctor {
        CtorNullary(name: name) => ImportedFunction(
          moduleAlias: moduleAlias,
          moduleIdentity: moduleIdentity,
          name: name,
          generics: generics,
          params: [],
          ret: TENamed(
            name: typeName,
            args: genericTypeArguments(names: generics),
            linear: linear,
          ),
          isConstructor: true,
          isValue: false,
          privateFields: [],
        ),
        CtorPayload(name: name, ty: ty) => ImportedFunction(
          moduleAlias: moduleAlias,
          moduleIdentity: moduleIdentity,
          name: name,
          generics: generics,
          params: [Param(name: "", ty: ty, span: span)],
          ret: TENamed(
            name: typeName,
            args: genericTypeArguments(names: generics),
            linear: linear,
          ),
          isConstructor: true,
          isValue: false,
          privateFields: [],
        ),
        CtorShape(name: name, fields: fields) => ImportedFunction(
          moduleAlias: moduleAlias,
          moduleIdentity: moduleIdentity,
          name: name,
          generics: generics,
          params: ctorFieldsToParams(fields: fields, span: span),
          ret: TENamed(
            name: typeName,
            args: genericTypeArguments(names: generics),
            linear: linear,
          ),
          isConstructor: true,
          isValue: false,
          privateFields: privateCtorFieldNames(fields: fields),
        ),
      }
      produce importedCtorFunctions(
        ctors: rest,
        typeName: typeName,
        generics: generics,
        linear: linear,
        moduleAlias: moduleAlias,
        moduleIdentity: moduleIdentity,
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
      item: TENamed(name: name, args: [], linear: false),
      onto: genericTypeArguments(names: rest),
    ),
  }
}

function ctorFieldsToParams(fields: List<CtorField>, span: Span): List<Param> {
  return match fields {
    [] => [],
    [CtorField(name: name, ty: ty, isPrivate: _), ...rest] => list.prepend(
      item: Param(name: name, ty: ty, span: span),
      onto: ctorFieldsToParams(fields: rest, span: span),
    ),
  }
}

function privateCtorFieldNames(fields: List<CtorField>): List<String> {
  return match fields {
    [] => [],
    [field, ...rest] => if (field.isPrivate) {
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

export function protocolModuleAlias(importPath: String): String {
  return "__uno_protocol_home_" + moduleAliasFromImportPath(path: importPath)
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
        produce match standardSourcePath(importPath: path) {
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

/// Resolve a standard module's source for semantic metadata and, when it owns
/// the selected target, code generation. Runtime-backed modules still enter
/// the graph so their exported overloads and protocols remain the single
/// source of truth for checking and lowering.
function standardSourcePath(importPath: String): Option<String> {
  let package = if (util.startsWith(s: importPath, prefix: "uno:") == Yes) {
    produce "uno"
  } else if (util.startsWith(s: importPath, prefix: "web:") == Yes) {
    produce "web"
  } else if (util.startsWith(s: importPath, prefix: "posix:") == Yes) {
    produce "posix"
  } else {
    produce ""
  }
  if (package == "") {
    return None
  } else {
    let colon = string.length(of: package)
    let name = string.slice(
      of: importPath,
      from: match colon + 1 { Ok(v) => v, Err(_) => colon },
      to: string.length(of: importPath),
    )
    let sourcePath = libraryPath(relative: "std/" + package + "/" + name + ".uno")
    return match hostFs.presence(file: sourcePath) {
      Ok(Present) => Some(sourcePath),
      Ok(Missing) => None,
      Err(error) => {
        io.eprint(message: "error: cannot inspect " + sourcePath + ": " + error.message)
        produce None
      },
    }
  }
}

/// A canonical runtime artifact owns target code generation. Its Uno source
/// remains loaded as metadata, while source-only and `*.web.mjs` override
/// modules emit their portable POSIX implementation.
function sourceOwnsTargetImplementation(path: String): Pred {
  return match standardUnoSourceName(path: path) {
    None => Yes,
    Some(name) => {
      let runtimePath = libraryPath(relative: "runtime/std/uno/" + name + ".mjs")
      produce match hostFs.presence(file: runtimePath) {
        Ok(Present) => No,
        Ok(Missing) => Yes,
        Err(error) => {
          io.eprint(message: "error: cannot inspect " + runtimePath + ": " + error.message)
          produce No
        },
      }
    },
  }
}

/// A `uno:` web import selects this complete JavaScript module in preference
/// to its Uno fallback. The emitter and proof checker share this exact
/// artifact query; an inspection failure must not count as proof eligibility.
export function webRuntimeReplacesSource(path: String): Result<Pred, SystemError> {
  return match standardUnoSourceName(path: path) {
    None => Ok(No),
    Some(name) => match hostFs.presence(
      file: libraryPath(relative: "runtime/std/uno/" + name + ".web.mjs"),
    ) {
      Ok(Present) => Ok(Yes),
      Ok(Missing) => Ok(No),
      Err(error) => Err(error),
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

function importedSourcePath(importPath: String, fromPath: String): Option<String> {
  if (util.startsWith(s: importPath, prefix: "file:") == Yes) {
    return if (util.endsWith(s: importPath, suffix: ".uno") == Yes) {
      produce Some(resolveFileImport(fromPath: fromPath, importPath: importPath))
    } else {
      produce None
    }
  } else {
    return standardSourcePath(importPath: importPath)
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
