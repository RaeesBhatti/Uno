// Self-hosted name resolution and bidirectional structural type checking.

import "uno:list"
import "uno:string"
import "uno:bytes"
import { type Bytes } from "uno:bytes"
import { Less, Equal, Greater, Keep, Drop } from "uno:core"
import "file:./util.uno" as util
import { type Pred, Yes, No } from "file:./util.uno"
import "file:./diag.uno" as diag
import { type Span, type Diagnostic, Diagnostic } from "file:./diag.uno"
import "file:./ast.uno" as ast
import "file:./names.uno" as nameRoles
import "file:./lexer.uno" as lexer
import { Token, TkLower, TkUpper, TkEof } from "file:./token.uno"
import { CallCallee, CallSubject, CallArgument, SchemaInput, SchemaDepth, SchemaMembers, SchemaEntries, SchemaField } from "file:./names.uno"
import {
  type Linearity,
  type Visibility,
  type BoolLiteral,
  type NamedValue,
  NamedValue,
  type LabeledValue,
  LabeledValue,
  type MatchArm,
  MatchArm,
  type TemplateInterpolation,
  TemplateInterpolation,
  type DictionaryEntry,
  DictionaryEntry,
  type Module,
  type Decl,
  type Expr,
  type TypeExpr,
  type Param,
  Param,
  type Import,
  type ImportItem,
  ImportItem,
  type Ctor,
  type CtorField,
  type Pattern,
  type ConstructorPatternField,
  ConstructorPatternField,
  type ResolvedConstructorPattern,
  PResolvedCtor,
  type ProofStep,
  type ProofArm,
  type ProofCalcStep,
  type ExternFn,
  ExternFn,
  type ExternImpl,
  type ExternType,
  type ExternStorageSelector,
  type ExternStorageOperation,
  type ExternFunctionOperation,
  type ExternFunctionType,
  type ExternCallback,
  type ExternLayoutField,
  type ExternConstant,
  type ExternCCallKind,
  type ExternCFunction,
  type ExternCParameter,
  type ExternCParameterPassing,
  type ExternCFailure,
  type ExternCPodField,
  type ExternCPodOutput,
  type ExternTarget,
  type BinOp,
  type PipeOp,
  type UnaOp,
  Module,
  DFunction,
  DLet,
  DTypeEquation,
  DTypeSubset,
  DType,
  DExtern,
  DExternTarget,
  ExternWeb,
  ExternPosix,
  ExternImplementations,
  ExternDeclarations,
  ExternType,
  ExternStorageValue,
  ExternStorageField,
  ExternStorageSlot,
  ExternStorageIndex,
  ExternStorageIndexedField,
  ExternStorageZeroed,
  ExternStorageNull,
  ExternStorageGet,
  ExternStorageSet,
  ExternStorageTake,
  ExternStorageAddress,
  ExternViewOffset,
  ExternViewInterpret,
  ExternStorageEnd,
  ExternFunctionSymbol,
  ExternFunctionCall,
  ExternFunctionEnd,
  ExternFunctionType,
  ExternCallback,
  ExternCFixedFunction,
  ExternCVariadicFunction,
  ExternCMacroFunction,
  ExternCFunction,
  ExternCParameter,
  ExternCScalar,
  ExternCBorrowedCString,
  ExternCBorrowedBytes,
  ExternCBorrowedOpaque,
  ExternCNoFailure,
  ExternCNegativeErrno,
  ExternCMinusOneErrno,
  ExternCNonzeroErrno,
  ExternCNullErrno,
  ExternCPodField,
  ExternCPodOutput,
  DTest,
  DLaw,
  DProof,
  ProofDefinition,
  ProofUse,
  ProofCongruence,
  ProofMatch,
  ProofCalc,
  ImpPlain,
  ImpAlias,
  ImpNamed,
  EInt,
  EFloat,
  EBool,
  EStr,
  ETemplate,
  EVar,
  ECall,
  EBinary,
  EUnary,
  EIf,
  ETernary,
  EMatch,
  EBlock,
  ELet,
  ELetPattern,
  ELambda,
  EList,
  ERecord,
  EDict,
  EField,
  EOptionalField,
  EIndex,
  EPipe,
  ETry,
  EAwait,
  EReturn,
  EProduce,
  EPanic,
  EInspect,
  TENamed,
  TERecord,
  TEVoid,
  TEFun,
  TEHole,
  PAlias,
  PWild,
  PBind,
  PLitInt,
  PLitStr,
  PLitBool,
  PLitVoid,
  PCtor,
  PList,
  CtorNullary,
  CtorPayload,
  CtorShape,
  OpAdd,
  OpSub,
  OpMul,
  OpDiv,
  OpRem,
  OpEq,
  OpNe,
  OpLt,
  OpLe,
  OpGt,
  OpGe,
  OpAnd,
  OpOr,
  OpCoalesce,
  PipeNormal,
  PipeOptional,
  UNeg,
  UNot,
  UBorrow,
  EExternBorrowAtBytes,
  Linear,
  Unrestricted,
  Exported,
  Internal,
  LitTrue,
  LitFalse,
} from "file:./ast.uno"

export type CheckResult = CheckResult(diagnostics: List<Diagnostic>)

/// Declaration placement is a source-boundary rule, shared by single-buffer
/// checks and graph loading (including build/prove and unsaved LSP overlays).
export function proofFileDiagnostics(path: String, module: Module): List<Diagnostic> {
  return proofFileDeclDiagnostics(
    decls: module.decls,
    allowsLaws: util.endsWith(s: path, suffix: ".laws.uno"),
    allowsProofs: util.endsWith(s: path, suffix: ".proofs.uno"),
    acc: [],
  )
}

function proofFileDeclDiagnostics(
  decls: List<Decl>,
  allowsLaws: Pred,
  allowsProofs: Pred,
  acc: List<Diagnostic>,
): List<Diagnostic> {
  return match decls {
    [] => acc,
    [decl, ...rest] => {
      let next = match decl {
        DLaw(name: _, params: _, claim: _, exported: _, span: span) => if (allowsLaws == No) {
          produce list.append(item: diag.error(
            code: "E0952",
            span: span,
            message: "law declarations require a *.laws.uno source file",
          ), onto: acc)
        } else {
          produce acc
        },
        DProof(target: _, params: _, body: _, span: span) => if (allowsProofs == No) {
          produce list.append(item: diag.error(
            code: "E0953",
            span: span,
            message: "proof declarations require a *.proofs.uno source file",
          ), onto: acc)
        } else {
          produce acc
        },
        _ => acc,
      }
      produce proofFileDeclDiagnostics(
        decls: rest,
        allowsLaws: allowsLaws,
        allowsProofs: allowsProofs,
        acc: next,
      )
    },
  }
}

/// Exported function protocol supplied by the module graph. The checker keeps
/// its internal `Ty` private and converts the canonical AST type expressions at
/// this boundary.
export type ImportedFunction = ImportedFunction(
  moduleAlias: String,
  /// Private protocol namespace derived once from the raw import specifier.
  protocolModuleAlias: String,
  /// Canonical resolved module path. Unlike a source alias this is stable when
  /// one file is imported both qualified and through named imports.
  moduleIdentity: String,
  name: String,
  generics: List<String>,
  params: List<LabeledValue<TypeExpr>>,
  ret: TypeExpr,
  isConstructor: Pred,
  isShape: Pred,
  isValue: Pred,
  privateFields: List<String>,
  invokedParams: Option<List<String>>,
)

/// Exported ADT subset metadata needed for cross-module coercion and linear
/// constructor payload checking.
export type ImportedSubset = ImportedSubset(
  moduleIdentity: String,
  name: String,
  constructors: List<String>,
  parent: String,
)

/// An explicitly imported raw POSIX type. The defining module remains the
/// nominal owner while `foreign` is the exact C spelling used by direct extern
/// adapters in the importing module.
export type ImportedExternType = ImportedExternType(
  moduleIdentity: String,
  name: String,
  foreign: String,
  linear: Linearity,
  carrier: Option<String>,
  span: Span,
)


/// Environment of bound names (functions, lets, params, ctors, modules).
type TypeArity = UnknownArity | NominalArity(Int) | TypeParameter
type Env = Env(names: List<String>, typeArities: List<NamedValue<TypeArity>>)

/// Lightweight types for selfhost check (host remains full oracle).
type Ty =
  | TInt
  | TBool
  | TStr
  | TFloat
  | TUnit
  | THole
  | TModule(path: String)
  /// Imported nominals are `owner::Name`; the checked module's own are unqualified.
  | TNamed(String)
  /// A declared generic parameter. Unlike THole this preserves equality
  /// between repeated occurrences such as `(T, T) => T`. An unmarked `T` is
  /// rigid; a scheme-marked `'T` (see `schemeVarName`) is instantiated per use.
  | TVar(String)
  /// Distinct from every nominal, so no user declaration can act as bottom.
  | TNever
  /// User-defined nominal applications retain their arguments. Erasing
  /// `Step<Workspace>` to `Step` made unrelated constructor patterns appear
  /// compatible and deferred a type error to a runtime match panic.
  | TApplied(name: String, args: List<Ty>)
  | TOption(item: Ty)
  | TResult(ok: Ty, err: Ty)
  | TAsyncResult(ok: Ty, err: Ty)
  | TList(item: Ty)
  | TRecord(fields: List<NamedValue<Ty>>)
  | TFun(params: List<LabeledValue<Ty>>, ret: Ty)

type Known =
  | KUnknown
  | KBool(value: BoolLiteral)
  | KInt(value: Int)
  | KFloatZero
  | KNotInts(values: List<Int>)
  | KStr(value: String)
  | KTag(name: String)
  | KRecord(fields: List<NamedValue<Known>>)

/// A narrowed value keeps its original representation and the checked unary
/// constructor projections. Its visible type is derived from that state.
type BindingState =
  | DirectBinding(ty: Ty)
  | PayloadBinding(source: BindingState, constructor: NamedValue<LabeledValue<Ty>>)

type TypeBind = TypeBind(
  name: String,
  state: BindingState,
  known: Known,
  undeterminedParam: Pred,
  identity: Int,
)

/// Type lookup dominates checker time in declaration-heavy modules. Keep each
/// binding in exactly one name-derived bucket so lookup does not scan every
/// declaration in the module. Bucketing, insertion, and lookup are private and
/// share `typeBindBucket`, so a binding cannot be inserted into one partition
/// and queried from another.
type TypeBindQuad = TypeBindQuad(
  b0: List<TypeBind>,
  b1: List<TypeBind>,
  b2: List<TypeBind>,
  b3: List<TypeBind>,
)

type TypeEnv = TypeEnv(
  q0: TypeBindQuad,
  q1: TypeBindQuad,
  q2: TypeBindQuad,
  q3: TypeBindQuad,
  moduleBinds: List<TypeBind>,
  shadowsInt: Pred,
  hasOperators: Pred,
  nextIdentity: Int,
)

/// One declaration-lowering job owns its declaration and borrows the immutable
/// module environment. The native finite-batch runtime joins every worker
/// before either value can leave scope.
type CodegenLowerJob = CodegenLowerJob(decl: Decl, tenv: TypeEnv)

extern "rt:compiler/module_check" {
  function availableProcessors as codegenAvailableProcessors(unused: Int): Result<Int, Int>
  function run as runCodegenLowerBatch(
    jobs: List<CodegenLowerJob>,
    operation: (job: CodegenLowerJob) => Decl,
    lanes: Int,
  ): Result<List<Decl>, Int>
}

/// Compiler-private lookup over the immutable prepend lists owned by TypeEnv.
/// The native implementation borrows both arguments and returns a retained
/// field value, matching an ordinary Uno projection without recursive ARC
/// traffic for every skipped binding.
extern "rt:compiler/type_env_v2" {
  function lookupState as lookupBindingStateNative(
    binds: List<TypeBind>,
    name: String,
    fallback: BindingState,
  ): BindingState
  function lookupIdentity as lookupBindingIdentityNative(
    binds: List<TypeBind>,
    name: String,
  ): Option<Int>
  function lookupKnown as lookupKnownBindNative(
    binds: List<TypeBind>,
    name: String,
    fallback: Known,
  ): Known
  function lookupUndetermined as lookupUndeterminedBindNative(
    binds: List<TypeBind>,
    name: String,
    fallback: Pred,
  ): Pred
  function has as hasTyBindingNative(
    binds: List<TypeBind>,
    name: String,
  ): Bool
}

export function checkModule(module: Module): CheckResult {
  return checkModuleWithImports(
    module: module,
    importDiags: [],
    functions: [],
    linearTypeNames: [],
    subsets: [],
    externTypes: [],
  )
}

/// `linearTypeNames` are exported linear type names resolved from the module
/// graph (R-LINEAR cross-module). Empty for single-file check.
export type PreparedModuleCheck = PreparedModuleCheck(
  private decls: List<Decl>,
  private env: Env,
  private tenv: TypeEnv,
  private lin: LinearNames,
  private headerDiags: List<Diagnostic>,
  private relevantDiags: List<Diagnostic>,
  private linearImportDiags: List<Diagnostic>,
)

export type DeclCheckJob = DeclCheckJob(
  private decl: Decl,
  private env: Env,
  private tenv: TypeEnv,
  private lin: LinearNames,
)

export type DeclCheckResult = DeclCheckResult(
  private typeDiags: List<Diagnostic>,
  private linearDiags: List<Diagnostic>,
)

export function prepareModuleCheckWithImports(
  module: Module,
  importDiags: List<Diagnostic>,
  functions: List<ImportedFunction>,
  linearTypeNames: List<String>,
  subsets: List<ImportedSubset>,
  externTypes: List<ImportedExternType>,
): PreparedModuleCheck {
  return prepareModuleCheckIn(moduleIdentity: "", module: module, importDiags: importDiags, functions: functions, linearTypeNames: linearTypeNames, subsets: subsets, externTypes: externTypes)
}

/// Only the standard library's structural-equality implementations may
/// compare values of an unconstrained type parameter (§10.1).
export function prepareModuleCheckIn(
  moduleIdentity: String,
  module: Module,
  importDiags: List<Diagnostic>,
  functions: List<ImportedFunction>,
  linearTypeNames: List<String>,
  subsets: List<ImportedSubset>,
  externTypes: List<ImportedExternType>,
): PreparedModuleCheck {
  let checkedModule = moduleWithImportedExternTypes(
    module: module,
    types: prependImportedExternTypes(
      values: moduleExternTypes(decls: module.decls, acc: []),
      onto: externTypes,
    ),
  )
  let env0 = preludeEnv(env: Env(names: [], typeArities: []))
  let schemeDiags = checkImportSchemes(imports: checkedModule.imports, diags: importDiags)
  let aliasDiags = checkImportNamespaceAliases(imports: checkedModule.imports, diags: schemeDiags)
  let impDiags = checkNamedImports(imports: checkedModule.imports, decls: checkedModule.decls, diags: checkDuplicateDeclarations(decls: module.decls, diags: aliasDiags))
  let env1 = bindImportedTypeArities(imports: checkedModule.imports, functions: functions, env: bindImports(imports: checkedModule.imports, env: env0))
  let env2 = bindDecls(decls: checkedModule.decls, env: env1)
  let lin = moduleLinearNames(module: checkedModule, functions: functions, linearTypeNames: linearTypeNames)
  let tenv1 = bindModuleIdentity(identity: moduleIdentity, tenv: bindLinearSchemeContext(names: lin, tenv: moduleTypeEnv(
    module: checkedModule,
    functions: functions,
    subsets: subsets,
    externTypes: externTypes,
  )))
  let externDiags = checkExternImplementations(
    decls: checkedModule.decls,
    allDecls: checkedModule.decls,
    seen: [],
    diags: impDiags,
  )
  let callbackDiags = checkExternCallbackImplementations(
    decls: checkedModule.decls,
    allDecls: checkedModule.decls,
    diags: externDiags,
  )
  let relDiags = checkRelevant(
    module: checkedModule,
    linearTypeNames: linearTypeNames,
    diags: [],
  )
  let linImpDiags = checkLinearImportSpelling(imports: checkedModule.imports, lin: lin, diags: [])
  return PreparedModuleCheck(
    decls: checkedModule.decls,
    env: env2,
    tenv: tenv1,
    lin: lin,
    headerDiags: checkBoolBoundaries(decls: module.decls, tenv: tenv1, diags: checkModuleLetOrder(decls: checkedModule.decls, tenv: tenv1, diags: callbackDiags)),
    relevantDiags: relDiags,
    linearImportDiags: linImpDiags,
  )
}

export function preparedModuleDeclCount(prepared: PreparedModuleCheck): Int {
  return match list.length(of: prepared.decls) {
    Ok(v) => v,
    Err(_) => panic("prepared module declaration count overflow"),
  }
}

export function appendPreparedDeclJobs(
  prepared: PreparedModuleCheck,
  acc: List<DeclCheckJob>,
): List<DeclCheckJob> {
  return appendDeclCheckJobsGo(
    decls: prepared.decls,
    env: prepared.env,
    tenv: prepared.tenv,
    lin: prepared.lin,
    acc: acc,
  )
}

function appendDeclCheckJobsGo(
  decls: List<Decl>,
  env: Env,
  tenv: TypeEnv,
  lin: LinearNames,
  acc: List<DeclCheckJob>,
): List<DeclCheckJob> {
  return match decls {
    [] => acc,
    [d, ...rest] => appendDeclCheckJobsGo(
      decls: rest,
      env: env,
      tenv: tenv,
      lin: lin,
      acc: list.prepend(item: DeclCheckJob(decl: d, env: env, tenv: tenv, lin: lin), onto: acc),
    ),
  }
}

export function runDeclCheckJob(job: DeclCheckJob): DeclCheckResult {
  return DeclCheckResult(
    typeDiags: checkDecl(d: job.decl, env: job.env, tenv: job.tenv, diags: []),
    linearDiags: checkLinearDecl(d: job.decl, lin: job.lin, tenv: job.tenv, diags: []),
  )
}

function appendDiagList(xs: List<Diagnostic>, onto: List<Diagnostic>): List<Diagnostic> {
  return match xs {
    [] => onto,
    [d, ...rest] => appendDiagList(xs: rest, onto: list.append(item: d, onto: onto)),
  }
}

function collectTypeDiags(results: List<DeclCheckResult>, acc: List<Diagnostic>): List<Diagnostic> {
  return match results {
    [] => acc,
    [r, ...rest] => collectTypeDiags(results: rest, acc: appendDiagList(xs: r.typeDiags, onto: acc)),
  }
}

function collectLinearDiags(results: List<DeclCheckResult>, acc: List<Diagnostic>): List<Diagnostic> {
  return match results {
    [] => acc,
    [r, ...rest] => collectLinearDiags(results: rest, acc: appendDiagList(xs: r.linearDiags, onto: acc)),
  }
}

export function finishPreparedModuleCheck(
  prepared: PreparedModuleCheck,
  results: List<DeclCheckResult>,
): CheckResult {
  let d0 = collectTypeDiags(results: results, acc: prepared.headerDiags)
  let d1 = appendDiagList(xs: prepared.relevantDiags, onto: d0)
  let d2 = appendDiagList(xs: prepared.linearImportDiags, onto: d1)
  let d3 = collectLinearDiags(results: results, acc: d2)
  return CheckResult(diagnostics: d3)
}

export function checkModuleWithImports(
  module: Module,
  importDiags: List<Diagnostic>,
  functions: List<ImportedFunction>,
  linearTypeNames: List<String>,
  subsets: List<ImportedSubset>,
  externTypes: List<ImportedExternType>,
): CheckResult {
  return checkModuleIn(moduleIdentity: "", module: module, importDiags: importDiags, functions: functions, linearTypeNames: linearTypeNames, subsets: subsets, externTypes: externTypes)
}

export function checkModuleIn(
  moduleIdentity: String,
  module: Module,
  importDiags: List<Diagnostic>,
  functions: List<ImportedFunction>,
  linearTypeNames: List<String>,
  subsets: List<ImportedSubset>,
  externTypes: List<ImportedExternType>,
): CheckResult {
  let checkedModule = moduleWithImportedExternTypes(
    module: module,
    types: prependImportedExternTypes(
      values: moduleExternTypes(decls: module.decls, acc: []),
      onto: externTypes,
    ),
  )
  let env0 = preludeEnv(env: Env(names: [], typeArities: []))
  // E0502: import paths must use a supported scheme.
  let schemeDiags = checkImportSchemes(imports: checkedModule.imports, diags: importDiags)
  // Host E0023 parity: named import items must be types/ctors (uppercase).
  let aliasDiags = checkImportNamespaceAliases(imports: checkedModule.imports, diags: schemeDiags)
  let impDiags = checkNamedImports(imports: checkedModule.imports, decls: checkedModule.decls, diags: checkDuplicateDeclarations(decls: module.decls, diags: aliasDiags))
  let env1 = bindImportedTypeArities(imports: checkedModule.imports, functions: functions, env: bindImports(imports: checkedModule.imports, env: env0))
  let env2 = bindDecls(decls: checkedModule.decls, env: env1)
  let lin = moduleLinearNames(module: checkedModule, functions: functions, linearTypeNames: linearTypeNames)
  let tenv1 = bindModuleIdentity(identity: moduleIdentity, tenv: bindLinearSchemeContext(names: lin, tenv: moduleTypeEnv(
    module: checkedModule,
    functions: functions,
    subsets: subsets,
    externTypes: externTypes,
  )))
  let externDiags = checkExternImplementations(
    decls: checkedModule.decls,
    allDecls: checkedModule.decls,
    seen: [],
    diags: impDiags,
  )
  let callbackDiags = checkExternCallbackImplementations(
    decls: checkedModule.decls,
    allDecls: checkedModule.decls,
    diags: externDiags,
  )
  let diags0 = checkDecls(
    decls: checkedModule.decls,
    env: env2,
    tenv: tenv1,
    diags: checkBoolBoundaries(decls: module.decls, tenv: tenv1, diags: checkModuleLetOrder(decls: checkedModule.decls, tenv: tenv1, diags: callbackDiags)),
  )
  // R-RELEVANT (E0414): every named value binding must be used ≥1.
  // Linear bindings suppress E0414 (E0419 is the precise unused diagnostic).
  let diags1 = checkRelevant(
    module: checkedModule,
    linearTypeNames: linearTypeNames,
    diags: diags0,
  )
  // R-LINEAR (E0418–E0421): type-directed exactly-once checking.
  let diags = checkLinear(
    module: checkedModule,
    lin: lin,
    tenv: tenv1,
    diags: diags1,
  )
  return CheckResult(diagnostics: diags)
}

/// Direct extern validation needs the imported type's exact C spelling, but
/// that metadata is not a source declaration in the importing module. Inject
/// it only into the checker view of each POSIX declaration block.
function moduleWithImportedExternTypes(
  module: Module,
  types: List<ImportedExternType>,
): Module {
  return match types {
    [] => module,
    _ => Module(
      imports: module.imports,
      decls: declsWithImportedExternTypes(decls: module.decls, types: types),
    ),
  }
}

function declsWithImportedExternTypes(
  decls: List<Decl>,
  types: List<ImportedExternType>,
): List<Decl> {
  return match decls {
    [] => [],
    [decl, ...rest] => list.prepend(
      item: match decl {
        DExternTarget(
          path: path,
          target: target,
          body: ExternDeclarations(
            types: local,
            functionTypes: functionTypes,
            constants: constants,
            callbacks: callbacks,
            functions: functions,
          ),
          span: span,
        ) => DExternTarget(
          path: path,
          target: target,
          body: ExternDeclarations(
            types: appendImportedExternTypes(
              imported: types,
              declared: local,
              onto: local,
            ),
            functionTypes: functionTypes,
            constants: constants,
            callbacks: callbacks,
            functions: functions,
          ),
          span: span,
        ),
        _ => decl,
      },
      onto: declsWithImportedExternTypes(decls: rest, types: types),
    ),
  }
}

function appendImportedExternTypes(
  imported: List<ImportedExternType>,
  declared: List<ExternType>,
  onto: List<ExternType>,
): List<ExternType> {
  return match imported {
    [] => onto,
    [foreignType, ...rest] => {
      let remaining = appendImportedExternTypes(
        imported: rest,
        declared: declared,
        onto: onto,
      )
      produce if (externTypeListHasName(types: declared, name: foreignType.name) == Yes) {
        produce remaining
      } else {
        produce list.prepend(
          item: ExternType(
            foreign: foreignType.foreign,
            local: foreignType.name,
            linear: foreignType.linear,
            exported: Internal,
            carrier: foreignType.carrier,
            storage: No,
            view: No,
            mutableView: No,
            dynamic: No,
            layout: None,
            operations: [],
            span: foreignType.span,
          ),
          onto: remaining,
        )
      }
    },
  }
}

/// Direct C declarations are module scoped even when different host headers
/// require separate extern blocks. Inject the exact spelling as a raw checker
/// view into sibling blocks; the declaring block retains the storage/view
/// operations and remains the sole owner of its lifetime surface.
function moduleExternTypes(
  decls: List<Decl>,
  acc: List<ImportedExternType>,
): List<ImportedExternType> {
  return match decls {
    [] => acc,
    [decl, ...rest] => moduleExternTypes(
      decls: rest,
      acc: match decl {
        DExternTarget(
          path: _,
          target: ExternPosix,
          body: ExternDeclarations(
            types: types,
            functionTypes: _,
            constants: _,
            callbacks: _,
            functions: _,
          ),
          span: _,
        ) => moduleExternTypesFromBlock(types: types, acc: acc),
        _ => acc,
      },
    ),
  }
}

function moduleExternTypesFromBlock(
  types: List<ExternType>,
  acc: List<ImportedExternType>,
): List<ImportedExternType> {
  return match types {
    [] => acc,
    [foreignType, ...rest] => moduleExternTypesFromBlock(
      types: rest,
      acc: list.prepend(
        item: ImportedExternType(
          moduleIdentity: "",
          name: foreignType.local,
          foreign: foreignType.foreign,
          linear: foreignType.linear,
          carrier: foreignType.carrier,
          span: foreignType.span,
        ),
        onto: acc,
      ),
    ),
  }
}

function prependImportedExternTypes(
  values: List<ImportedExternType>,
  onto: List<ImportedExternType>,
): List<ImportedExternType> {
  return match values {
    [] => onto,
    [value, ...rest] => list.prepend(
      item: value,
      onto: prependImportedExternTypes(values: rest, onto: onto),
    ),
  }
}

function externTypeListHasName(types: List<ExternType>, name: String): Pred {
  return match types {
    [] => No,
    [foreignType, ...rest] => if (foreignType.local == name) {
      produce Yes
    } else {
      produce externTypeListHasName(types: rest, name: name)
    },
  }
}

/// Resolve typed operator protocols into ordinary calls before codegen. This
/// keeps JS and LLVM emission mechanical and makes checker resolution the one
/// source of truth.
export function lowerModuleForCodegen(module: Module): Module {
  return lowerModuleForCodegenWithImports(module: module, functions: [])
}

export type CodegenLowerEnv = CodegenLowerEnv(private tenv: TypeEnv)

export function buildCodegenEnv(
  module: Module,
  functions: List<ImportedFunction>,
  subsets: List<ImportedSubset>,
): CodegenLowerEnv {
  return CodegenLowerEnv(
    tenv: moduleTypeEnv(module: module, functions: functions, subsets: subsets, externTypes: []),
  )
}

export function lowerCodegenDeclWithEnv(decl: Decl, env: CodegenLowerEnv): Decl {
  return lowerCodegenDecl(decl: decl, tenv: env.tenv)
}

export function lowerModuleForCodegenSequential(
  module: Module,
  functions: List<ImportedFunction>,
  subsets: List<ImportedSubset>,
): Module {
  let tenv = moduleTypeEnv(module: module, functions: functions, subsets: subsets, externTypes: [])
  return Module(
    imports: module.imports,
    decls: lowerCodegenDecls(decls: module.decls, tenv: tenv),
  )
}

export function lowerModuleForCodegenWithImports(
  module: Module,
  functions: List<ImportedFunction>,
): Module {
  let tenv = moduleTypeEnv(module: module, functions: functions, subsets: [], externTypes: [])
  let count = match list.length(of: module.decls) {
    Ok(value) => value,
    Err(_) => panic("codegen lowering declaration count overflow"),
  }
  // Thread setup is larger than the work in tiny modules. Large modules use
  // one immutable environment across independent declaration jobs and receive
  // their results in source order from the synchronous finite-batch runtime.
  let loweredDecls = if (count < 8) {
    produce lowerCodegenDecls(decls: module.decls, tenv: tenv)
  } else {
    produce match codegenAvailableProcessors(unused: 0) {
      // The native boundary logs capacity failures. Lowering remains correct
      // when the caller completes the same independent jobs sequentially.
      Err(_) => lowerCodegenDecls(decls: module.decls, tenv: tenv),
      Ok(processors) => {
        let lanes = if (processors < count) { produce processors } else { produce count }
        produce if (lanes < 2) {
          produce lowerCodegenDecls(decls: module.decls, tenv: tenv)
        } else {
          produce match runCodegenLowerBatch(
            jobs: codegenLowerJobs(decls: module.decls, tenv: tenv),
            operation: lowerCodegenJob,
            lanes: lanes,
          ) {
            Ok(decls) => decls,
            Err(_) => lowerCodegenDecls(decls: module.decls, tenv: tenv),
          }
        }
      },
    }
  }
  return Module(
    imports: module.imports,
    decls: loweredDecls,
  )
}

/// Whether emitted declarations refer to an imported runtime binding. Laws
/// and proofs are deliberately excluded because both backends erase them.
/// The web emitter uses this to erase proof-only bindings without dropping
/// the imported module's initialization edge.
type WebCodegenError = WebCodegenError(message: String)
type WebReachPass = WebReachPass(pending: List<NamedValue<Decl>>, reached: List<NamedValue<Decl>>)

/// Select web-owned declarations using the same lexical capture analysis as
/// lowering and import emission. Only reached function bodies are lowered;
/// the complete source module still supplies their checked type environment.
///
/// Exported functions seed the selection only when `exportsDemanded`: the
/// entry module, or a module whose namespace reached code in an importer uses.
/// A module reached only from bodies replaced by web `implements` blocks
/// therefore keeps no POSIX-only declarations.
export function lowerModuleForWebCodegenWithImports(
  module: Module,
  functions: List<ImportedFunction>,
  subsets: List<ImportedSubset>,
  exportsDemanded: Pred,
): Result<Module, WebCodegenError> {
  let tenv = moduleTypeEnv(module: module, functions: functions, subsets: subsets, externTypes: [])
  let overrides = webCodegenOverrides(decls: module.decls, acc: [])
  let catalog = webCodegenCatalog(decls: module.decls, at: 0)
  let seeds = webCodegenSeeds(catalog: catalog, tenv: tenv, overrides: overrides, exportsDemanded: exportsDemanded)
  let reached = webCodegenReach(pending: seeds.pending, reached: seeds.reached, tenv: tenv, overrides: overrides)
  let decls = webCodegenSourceOrder(catalog: catalog, reached: reached)
  try webCodegenRejectPosix(decls: module.decls, reached: decls)
  return Ok(Module(imports: module.imports, decls: decls))
}

function webCodegenOverrides(decls: List<Decl>, acc: List<String>): List<String> {
  return match decls {
    [] => acc,
    [decl, ...rest] => webCodegenOverrides(decls: rest, acc: match decl {
      DExternTarget(path: _, target: ExternWeb, body: ExternImplementations(implementations), span: _) =>
        webCodegenImplementationNames(implementations: implementations, acc: acc),
      _ => acc,
    }),
  }
}

function webCodegenImplementationNames(implementations: List<ExternImpl>, acc: List<String>): List<String> {
  return match implementations {
    [] => acc,
    [implementation, ...rest] => webCodegenImplementationNames(implementations: rest,
      acc: list.prepend(item: implementation.local, onto: acc)),
  }
}

function webCodegenCatalog(decls: List<Decl>, at: Int): List<NamedValue<Decl>> {
  return match decls {
    [] => [],
    [decl, ...rest] => list.prepend(item: NamedValue(name: util.intToString(n: at), value: decl),
      onto: webCodegenCatalog(decls: rest, at: match at + 1 { Ok(value) => value, Err(_) => panic("web declaration identity overflow") })),
  }
}

function webCodegenSeeds(catalog: List<NamedValue<Decl>>, tenv: TypeEnv, overrides: List<String>, exportsDemanded: Pred): WebReachPass {
  return match catalog {
    [] => WebReachPass(pending: [], reached: []),
    [entry, ...rest] => {
      let later = webCodegenSeeds(catalog: rest, tenv: tenv, overrides: overrides, exportsDemanded: exportsDemanded)
      produce match entry.value {
        DFunction(name: name, generics: _, params: _, ret: _, body: _, exported: exported, isAsync: _, span: _) =>
          if ((exported == Exported && exportsDemanded == Yes) || util.startsWith(s: name, prefix: "compilerShape") == Yes) {
            produce WebReachPass(pending: later.pending, reached: list.prepend(
              item: NamedValue(name: entry.name, value: webCodegenLower(decl: entry.value, tenv: tenv, overrides: overrides)), onto: later.reached))
          } else {
            produce WebReachPass(pending: list.prepend(item: entry, onto: later.pending), reached: later.reached)
          },
        DTest(name: _, body: _, span: _) | DLaw(name: _, params: _, claim: _, exported: _, span: _) | DProof(target: _, params: _, body: _, span: _) => later,
        DExternTarget(path: _, target: ExternPosix, body: _, span: _) => later,
        _ => WebReachPass(pending: later.pending, reached: list.prepend(
          item: NamedValue(name: entry.name, value: lowerCodegenDecl(decl: entry.value, tenv: tenv)), onto: later.reached)),
      }
    },
  }
}

function webCodegenLower(decl: Decl, tenv: TypeEnv, overrides: List<String>): Decl {
  return lowerCodegenDecl(decl: match decl {
    DFunction(name: name, generics: generics, params: params, ret: ret, body: body, exported: exported, isAsync: isAsync, span: span) =>
      DFunction(name: name, generics: generics, params: params, ret: ret,
        body: if (nameInEnv(name: name, names: overrides) == Yes) { produce [] } else { produce body },
        exported: exported, isAsync: isAsync, span: span),
    _ => decl,
  }, tenv: tenv)
}

function webCodegenReach(pending: List<NamedValue<Decl>>, reached: List<NamedValue<Decl>>, tenv: TypeEnv, overrides: List<String>): List<NamedValue<Decl>> {
  let pass = webCodegenReachPass(pending: pending, reached: reached, tenv: tenv, overrides: overrides)
  return if (pass.pending == pending) { produce pass.reached } else {
    produce webCodegenReach(pending: pass.pending, reached: pass.reached, tenv: tenv, overrides: overrides)
  }
}

function webCodegenReachPass(pending: List<NamedValue<Decl>>, reached: List<NamedValue<Decl>>, tenv: TypeEnv, overrides: List<String>): WebReachPass {
  return match pending {
    [] => WebReachPass(pending: [], reached: reached),
    [entry, ...rest] => {
      let target = match entry.value {
        DFunction(name: name, generics: _, params: params, ret: _, body: _, exported: _, isAsync: _, span: _) =>
          match operatorDeclTarget(name: name, params: params, tenv: tenv) { None => name, Some(target) => target },
        _ => panic("web reachability pending declaration is not a function"),
      }
      let used = runtimeUsesName(decls: list.map(over: reached, transform: (entry: NamedValue<Decl>) => entry.value), name: target)
      let later = webCodegenReachPass(pending: rest, reached: if (used == Yes) {
        produce list.prepend(item: NamedValue(name: entry.name,
          value: webCodegenLower(decl: entry.value, tenv: tenv, overrides: overrides)), onto: reached)
      } else { produce reached }, tenv: tenv, overrides: overrides)
      produce WebReachPass(pending: if (used == Yes) { produce later.pending } else {
        produce list.prepend(item: entry, onto: later.pending)
      }, reached: later.reached)
    },
  }
}

function webCodegenSourceOrder(catalog: List<NamedValue<Decl>>, reached: List<NamedValue<Decl>>): List<Decl> {
  return match catalog {
    [] => [],
    [entry, ...rest] => {
      let later = webCodegenSourceOrder(catalog: rest, reached: reached)
      produce match findNamedDecl(entries: reached, name: entry.name) {
        None => later,
        Some(decl) => list.prepend(item: decl, onto: later),
      }
    },
  }
}

function findNamedDecl(entries: List<NamedValue<Decl>>, name: String): Option<Decl> {
  return match entries {
    [] => None,
    [entry, ...rest] => if (entry.name == name) { produce Some(entry.value) } else { produce findNamedDecl(entries: rest, name: name) },
  }
}

function webCodegenRejectPosix(decls: List<Decl>, reached: List<Decl>): Result<void, WebCodegenError> {
  return match decls {
    [] => Ok(void),
    [decl, ...rest] => {
      match decl {
        DExternTarget(path: path, target: ExternPosix,
          body: ExternDeclarations(types: types, functionTypes: functionTypes, constants: constants, callbacks: callbacks, functions: functions), span: _) => {
          let names = externCallbackLocalNames(callbacks: callbacks,
            acc: appendExternConstantLocalNames(constants: constants,
              acc: externFunctionOperationLocalNames(functionTypes: functionTypes,
                acc: externFunctionTypeLocalNames(functionTypes: functionTypes,
                  acc: externDirectLocalNames(functions: functions,
                    acc: externStorageOperationLocalNames(types: types, acc: externTypeLocalNames(types: types, acc: [])))))))
          try webCodegenRejectNames(names: names, reached: reached, path: path)
        },
        _ => void,
      }
      produce webCodegenRejectPosix(decls: rest, reached: reached)
    },
  }
}

function webCodegenRejectNames(names: List<String>, reached: List<Decl>, path: String): Result<void, WebCodegenError> {
  return match names {
    [] => Ok(void),
    [name, ...rest] => if (runtimeUsesName(decls: reached, name: name) == Yes) {
      produce Err(WebCodegenError(message: "reachable POSIX binding `" + name + "` from `" + path + "` has no web implementation"))
    } else { produce webCodegenRejectNames(names: rest, reached: reached, path: path) },
  }
}

export function runtimeUsesName(decls: List<Decl>, name: String): Pred {
  return runtimeDeclsCaptureName(decls: decls, name: name)
}

function runtimeDeclsCaptureName(decls: List<Decl>, name: String): Pred {
  return match decls {
    [] => No,
    [decl, ...rest] => {
      let used = match decl {
        DFunction(
          name: _, generics: _, params: params, ret: _, body: body,
          exported: _, isAsync: _, span: _,
        ) => blockCapturesName(
          items: body,
          name: name,
          bound: captureBoundParams(params: params, bound: []),
        ),
        DLet(name: _, linear: _, ty: _, value: value, exported: _, span: _) =>
          exprCapturesName(e: value, name: name, bound: []),
        DTest(name: _, body: body, span: _) => blockCapturesName(
          items: body,
          name: name,
          bound: [],
        ),
        _ => No,
      }
      if (used == Yes) {
        produce Yes
      } else {
        produce runtimeDeclsCaptureName(decls: rest, name: name)
      }
    },
  }
}

function codegenLowerJobs(
  decls: List<Decl>,
  tenv: TypeEnv,
): List<CodegenLowerJob> {
  return match decls {
    [] => [],
    [decl, ...rest] => list.prepend(
      item: CodegenLowerJob(decl: decl, tenv: tenv),
      onto: codegenLowerJobs(decls: rest, tenv: tenv),
    ),
  }
}

function lowerCodegenJob(job: CodegenLowerJob): Decl {
  let CodegenLowerJob(decl, tenv) = job
  return lowerCodegenDecl(decl: decl, tenv: tenv)
}

/// Return the checker-inferred type of the visible local binding at `offset`.
/// This is the semantic query boundary used by editor tooling: checker types
/// remain private and callers receive only their canonical display form.
export function inferredBindingTypeAt(
  module: Module,
  functions: List<ImportedFunction>,
  functionName: String,
  bindingName: String,
  offset: Int,
): Option<String> {
  return match inferredBindingTyAt(
    module: module,
    functions: functions,
    functionName: functionName,
    bindingName: bindingName,
    offset: offset,
  ) {
    Some(found) => Some(typeDisplay(t: found)),
    None => None,
  }
}

/// Return the nominal type that owns member fields for a visible binding.
/// Optional access retains the wrapped nominal owner.
export function inferredBindingNominalTypeAt(
  module: Module,
  functions: List<ImportedFunction>,
  functionName: String,
  bindingName: String,
  offset: Int,
): Option<String> {
  return match inferredBindingTyAt(
    module: module,
    functions: functions,
    functionName: functionName,
    bindingName: bindingName,
    offset: offset,
  ) {
    Some(TNamed(name)) => Some(name),
    Some(TApplied(name: name, args: _)) => Some(name),
    Some(TOption(item: TNamed(name))) => Some(name),
    Some(TOption(item: TApplied(name: name, args: _))) => Some(name),
    _ => None,
  }
}

/// Infer an unannotated module `let` without exposing checker-internal types.
export function inferredModuleLetType(
  module: Module,
  functions: List<ImportedFunction>,
  bindingName: String,
): Option<String> {
  return if (moduleLetNamed(decls: module.decls, bindingName: bindingName) == No) {
    produce None
  } else {
    let tenv = moduleTypeEnv(module: module, functions: functions, subsets: [], externTypes: [])
    produce match lookupTy(tenv: tenv, name: bindingName) {
      THole => None,
      found => Some(typeDisplay(t: found)),
    }
  }
}

function inferredBindingTyAt(
  module: Module,
  functions: List<ImportedFunction>,
  functionName: String,
  bindingName: String,
  offset: Int,
): Option<Ty> {
  let tenv = moduleTypeEnv(module: module, functions: functions, subsets: [], externTypes: [])
  return inferredBindingTyInDecls(
    decls: module.decls,
    functionName: functionName,
    bindingName: bindingName,
    offset: offset,
    tenv: tenv,
  )
}

function moduleTypeEnv(
  module: Module,
  functions: List<ImportedFunction>,
  subsets: List<ImportedSubset>,
  externTypes: List<ImportedExternType>,
): TypeEnv {
  let prelude = preludeTypeEnv(tenv: TypeEnv(
    q0: TypeBindQuad(b0: [], b1: [], b2: [], b3: []),
    q1: TypeBindQuad(b0: [], b1: [], b2: [], b3: []),
    q2: TypeBindQuad(b0: [], b1: [], b2: [], b3: []),
    q3: TypeBindQuad(b0: [], b1: [], b2: [], b3: []),
    moduleBinds: [],
    shadowsInt: No,
    hasOperators: No,
    nextIdentity: 0,
  ))
  let modules = bindImportTypes(imports: module.imports, tenv: prelude)
  let imported = bindImportedSubsets(subsets: subsets, tenv: bindImportedFunctions(functions: functions, tenv: modules))
  // Extern blocks may hold injected copies of imported types; a named
  // import supplies their owner.
  let foreign = bindForeignTypeNames(decls: module.decls, tenv: imported)
  let named = bindNamedTypeImports(imports: module.imports, functions: functions, subsets: subsets, externTypes: externTypes, tenv: foreign)
  let declared = bindKeyedModule(module: module, functions: functions, tenv: bindNominalFields(module: module, functions: functions, tenv: bindDeclTypes(
    decls: module.decls,
    tenv: bindLocalTypeNames(decls: module.decls, tenv: named),
  )))
  // Later bindings are local and shadow module-level overloads of the same name.
  return bindTyKnown(tenv: declared, name: localScopeIdentityKey(), ty: TInt, known: KInt(value: declared.nextIdentity))
}

function localScopeIdentityKey(): String {
  return "__uno_local_scope_identity"
}

function isLocalBinding(name: String, tenv: TypeEnv): Pred {
  return match lookupKnown(tenv: tenv, name: localScopeIdentityKey()) {
    KInt(value: start) => match newestBindingIdentity(binds: typeBindsForName(tenv: tenv, name: name), name: name) {
      Some(identity) => identity >= start ? Yes : No,
      None => No,
    },
    _ => No,
  }
}

function newestBindingIdentity(binds: List<TypeBind>, name: String): Option<Int> {
  return match binds {
    [] => None,
    [binding, ...rest] => binding.name == name ? Some(binding.identity) : newestBindingIdentity(binds: rest, name: name),
  }
}

/// Local declarations shadow prelude names such as `Ordering`.
function bindLocalTypeNames(decls: List<Decl>, tenv: TypeEnv): TypeEnv {
  return match decls {
    [] => tenv,
    [decl, ...rest] => bindLocalTypeNames(decls: rest, tenv: match decl {
      DType(name: name, linear: _, generics: generics, ctors: _, exported: _, span: _) => bindTy(tenv: tenv, name: typeNameKey(name: name), ty: nominalTy(name: name, generics: generics)),
      DTypeSubset(name: name, linear: _, generics: generics, constructors: _, parent: _, exported: _, span: _) => bindTy(tenv: tenv, name: typeNameKey(name: name), ty: nominalTy(name: name, generics: generics)),
      DTypeEquation(name: name, linear: _, generics: generics, rhs: _, exported: _, span: _) => bindTy(tenv: tenv, name: typeNameKey(name: name), ty: nominalTy(name: name, generics: generics)),
      _ => tenv,
    }),
  }
}

function bindForeignTypeNames(decls: List<Decl>, tenv: TypeEnv): TypeEnv {
  return match decls {
    [] => tenv,
    [decl, ...rest] => bindForeignTypeNames(decls: rest, tenv: match decl {
      DExternTarget(path: _, target: _, body: ExternDeclarations(types: types, functionTypes: functionTypes, constants: _, callbacks: _, functions: _), span: _) => list.fold(
        over: functionTypes,
        from: list.fold(over: types, from: tenv, with: (environment: TypeEnv, foreignType: ExternType) => bindTy(tenv: environment, name: typeNameKey(name: foreignType.local), ty: TNamed(foreignType.local))),
        with: (environment: TypeEnv, functionType: ExternFunctionType) => bindTy(tenv: environment, name: typeNameKey(name: functionType.local), ty: TNamed(functionType.local)),
      ),
      _ => tenv,
    }),
  }
}

function bindNamedTypeImports(
  imports: List<Import>,
  functions: List<ImportedFunction>,
  subsets: List<ImportedSubset>,
  externTypes: List<ImportedExternType>,
  tenv: TypeEnv,
): TypeEnv {
  return match imports {
    [] => tenv,
    [imp, ...rest] => bindNamedTypeImports(
      imports: rest,
      functions: functions,
      subsets: subsets,
      externTypes: externTypes,
      tenv: match imp {
        ImpNamed(path: path, items: items, span: _) => {
          let alias = nameRoles.protocolModuleAlias(importPath: path)
          produce list.fold(over: items, from: tenv, with: (environment: TypeEnv, item: ImportItem) => if (isBuiltinTypeName(name: item.name) == Yes) {
            produce environment
          } else if (item.isType == Yes) {
            produce match importedTypeIdentity(name: item.name, alias: alias, functions: functions, subsets: subsets, externTypes: externTypes) {
              THole => environment,
              found => bindTy(tenv: environment, name: typeNameKey(name: item.name), ty: found),
            }
          } else {
            produce match importedConstructorTypeNamed(functions: functions, alias: alias, name: item.name) {
              Some(found) => bindTy(tenv: environment, name: typeNameKey(name: item.name), ty: found),
              None => environment,
            }
          })
        },
        _ => tenv,
      },
    ),
  }
}

function importedTypeIdentity(
  name: String,
  alias: String,
  functions: List<ImportedFunction>,
  subsets: List<ImportedSubset>,
  externTypes: List<ImportedExternType>,
): Ty {
  return match importedExternTypeNamed(types: externTypes, name: name) {
    Some(foreignType) => TNamed(importedNominalName(moduleAlias: foreignType.moduleIdentity, name: foreignType.name)),
    None => match importedConstructorTypeNamed(functions: functions, alias: alias, name: name) {
      Some(found) => found,
      None => match importedSubsetNamed(subsets: subsets, identity: importedAliasIdentity(functions: functions, alias: alias), name: name) {
        Some(subset) => TNamed(importedNominalName(moduleAlias: subset.moduleIdentity, name: subset.name)),
        None => match importedSignatureTypeNamed(functions: functions, alias: alias, name: name) {
          Some(found) => found,
          // Not a nominal of the imported module (e.g. a re-exported `U32`): keep the built-in meaning.
          None => THole,
        },
      },
    },
  }
}

function importedExternTypeNamed(types: List<ImportedExternType>, name: String): Option<ImportedExternType> {
  return match types {
    [] => None,
    [foreignType, ...rest] => if (foreignType.name == name && foreignType.moduleIdentity != "") { produce Some(foreignType) } else { produce importedExternTypeNamed(types: rest, name: name) },
  }
}

function importedAliasIdentity(functions: List<ImportedFunction>, alias: String): String {
  return match functions {
    [] => "",
    [fn, ...rest] => if (fn.protocolModuleAlias == alias) { produce fn.moduleIdentity } else { produce importedAliasIdentity(functions: rest, alias: alias) },
  }
}

function importedSubsetNamed(subsets: List<ImportedSubset>, identity: String, name: String): Option<ImportedSubset> {
  if (identity == "") {
    return None
  }
  return match subsets {
    [] => None,
    [subset, ...rest] => if (subset.moduleIdentity == identity && nominalSourceName(name: subset.name) == name) { produce Some(subset) } else { produce importedSubsetNamed(subsets: rest, identity: identity, name: name) },
  }
}

function importedConstructorTypeNamed(functions: List<ImportedFunction>, alias: String, name: String): Option<Ty> {
  return match functions {
    [] => None,
    [fn, ...rest] => if (fn.isConstructor == Yes && fn.protocolModuleAlias == alias) {
      produce match fn.ret {
        TENamed(name: canonical, args: args, linear: _) => if (nominalSourceName(name: canonical) == name) {
          produce Some(nominalTyArity(name: canonical, args: args))
        } else {
          produce importedConstructorTypeNamed(functions: rest, alias: alias, name: name)
        },
        _ => importedConstructorTypeNamed(functions: rest, alias: alias, name: name),
      }
    } else {
      produce importedConstructorTypeNamed(functions: rest, alias: alias, name: name)
    },
  }
}

function importedSignatureTypeNamed(functions: List<ImportedFunction>, alias: String, name: String): Option<Ty> {
  return match functions {
    [] => None,
    [fn, ...rest] => if (fn.protocolModuleAlias == alias) {
      produce match typeExprNamedIn(types: list.prepend(item: fn.ret, onto: ast.functionTypeParameterTypes(params: fn.params)), name: name) {
        Some(found) => Some(found),
        None => importedSignatureTypeNamed(functions: rest, alias: alias, name: name),
      }
    } else {
      produce importedSignatureTypeNamed(functions: rest, alias: alias, name: name)
    },
  }
}

function typeExprNamedIn(types: List<TypeExpr>, name: String): Option<Ty> {
  return match types {
    [] => None,
    [te, ...rest] => {
      let nested = match te {
        TENamed(name: canonical, args: args, linear: _) => if (nominalIsQualified(name: canonical) == Yes && nominalSourceName(name: canonical) == name) {
          produce Some(nominalTyArity(name: canonical, args: args))
        } else {
          produce typeExprNamedIn(types: args, name: name)
        },
        TERecord(fields: fields) => typeExprNamedIn(types: list.map(over: fields, transform: (field: NamedValue<TypeExpr>) => field.value), name: name),
        TEFun(params: params, ret: ret) => typeExprNamedIn(types: list.prepend(item: ret, onto: ast.functionTypeParameterTypes(params: params)), name: name),
        _ => None,
      }
      produce match nested {
        Some(found) => Some(found),
        None => typeExprNamedIn(types: rest, name: name),
      }
    },
  }
}

function nominalTyArity(name: String, args: List<TypeExpr>): Ty {
  return match args {
    [] => TNamed(name),
    _ => TApplied(name: name, args: holesFor(args: args)),
  }
}

function holesFor(args: List<TypeExpr>): List<Ty> {
  return match args {
    [] => [],
    [_, ...rest] => list.prepend(item: THole, onto: holesFor(args: rest)),
  }
}

function bindImportedSubsets(subsets: List<ImportedSubset>, tenv: TypeEnv): TypeEnv {
  return match subsets {
    [] => tenv,
    [subset, ...rest] => {
      let parent = importedNominalName(moduleAlias: subset.moduleIdentity, name: subset.parent)
      let metadata = TRecord(fields: repeatNamedFields(names: subset.constructors, typeName: parent))
      let qualified = importedNominalName(moduleAlias: subset.moduleIdentity, name: subset.name)
      let bound = bindTy(tenv: tenv, name: typeSubsetName(typeName: qualified), ty: metadata)
      let residual = bindResidualSubset(tenv: bound, parent: parent, constructors: subset.constructors, subset: qualified)
      produce bindImportedSubsets(subsets: rest, tenv: residual)
    },
  }
}


function inferredBindingTyInDecls(
  decls: List<Decl>,
  functionName: String,
  bindingName: String,
  offset: Int,
  tenv: TypeEnv,
): Option<Ty> {
  return match decls {
    [] => None,
    [decl, ...rest] => match decl {
      DFunction(
        name: name,
        generics: generics,
        params: params,
        ret: ret,
        body: body,
        exported: _,
        isAsync: _,
        span: _,
      ) => if (name == functionName) {
        let genericTenv = bindGenericParams(generics: generics, tenv: tenv)
        let functionTenv = bindTy(
          tenv: bindParamTys(params: params, tenv: genericTenv),
          name: "__uno_enclosing_return_type",
          ty: teToTyInEnv(te: ret, tenv: genericTenv),
        )
        let paramType = inferredParamType(
          params: params,
          bindingName: bindingName,
          tenv: genericTenv,
        )
        produce inferredBindingTypeInExprs(
          items: body,
          bindingName: bindingName,
          offset: offset,
          tenv: functionTenv,
          found: paramType,
        )
      } else {
        produce inferredBindingTyInDecls(
          decls: rest,
          functionName: functionName,
          bindingName: bindingName,
          offset: offset,
          tenv: tenv,
        )
      },
      _ => inferredBindingTyInDecls(
        decls: rest,
        functionName: functionName,
        bindingName: bindingName,
        offset: offset,
        tenv: tenv,
      ),
    },
  }
}

function moduleLetNamed(decls: List<Decl>, bindingName: String): Pred {
  return match decls {
    [] => No,
    [decl, ...rest] => match decl {
      DLet(name: name, linear: _, ty: _, value: _, exported: _, span: _) => if (
        name == bindingName
      ) {
        produce Yes
      } else {
        produce moduleLetNamed(decls: rest, bindingName: bindingName)
      },
      _ => moduleLetNamed(decls: rest, bindingName: bindingName),
    },
  }
}

function inferredParamType(
  params: List<Param>,
  bindingName: String,
  tenv: TypeEnv,
): Option<Ty> {
  return match params {
    [] => None,
    [param, ...rest] => if (param.name == bindingName) {
      produce Some(teToTyInEnv(te: param.ty, tenv: tenv))
    } else {
      produce inferredParamType(
        params: rest,
        bindingName: bindingName,
        tenv: tenv,
      )
    },
  }
}

function inferredBindingTypeInExprs(
  items: List<Expr>,
  bindingName: String,
  offset: Int,
  tenv: TypeEnv,
  found: Option<Ty>,
): Option<Ty> {
  return match items {
    [] => found,
    [item, ...rest] => match item {
      ELet(name: name, linear: _, ty: annotation, value: value, span: span) => {
        if (exprContainsOffset(e: value, offset: offset) == Yes) {
          produce inferredBindingTypeInExprs(
            items: [value],
            bindingName: bindingName,
            offset: offset,
            tenv: tenv,
            found: found,
          )
        } else {
          let inferred = match annotation {
            Some(ty) => teToTyInEnv(te: ty, tenv: tenv),
            None => synthExpr(e: value, tenv: tenv),
          }
          let nextFound = if (name == bindingName && span.start <= offset) {
            produce Some(inferred)
          } else {
            produce found
          }
          let nextTenv = if (name == "_") {
            produce tenv
          } else {
            produce bindTyKnown(
              tenv: tenv,
              name: name,
              ty: inferred,
              known: knownExpr(e: value, tenv: tenv),
            )
          }
          produce inferredBindingTypeInExprs(
            items: rest,
            bindingName: bindingName,
            offset: offset,
            tenv: nextTenv,
            found: nextFound,
          )
        }
      },
      ELetPattern(pat: pat, value: value, span: _) => {
        let valueTy = synthExpr(e: value, tenv: tenv)
        let nextTenv = bindPatternTy(
          pat: pat,
          ty: valueTy,
          tenv: tenv,
        )
        produce inferredBindingTypeInExprs(
          items: rest,
          bindingName: bindingName,
          offset: offset,
          tenv: nextTenv,
          found: if (patternBindsName(pat: pat, bindingName: bindingName) == Yes) {
            produce Some(lookupTy(tenv: nextTenv, name: bindingName))
          } else {
            produce found
          },
        )
      },
      EBlock(items: nested, span: _) => if (exprsContainOffset(
        items: nested,
        offset: offset,
      ) == Yes) {
        produce inferredBindingTypeInExprs(
          items: nested,
          bindingName: bindingName,
          offset: offset,
          tenv: tenv,
          found: found,
        )
      } else {
        produce inferredBindingTypeInExprs(
          items: rest,
          bindingName: bindingName,
          offset: offset,
          tenv: tenv,
          found: found,
        )
      },
      EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) =>
        if (exprsContainOffset(items: thenItems, offset: offset) == Yes
          || exprsContainOffset(items: elseItems, offset: offset) == Yes) {
          produce if (exprsContainOffset(items: thenItems, offset: offset) == Yes) {
            produce inferredBindingTypeInExprs(
              items: thenItems,
              bindingName: bindingName,
              offset: offset,
              tenv: refineCondition(e: cond, truthy: Yes, tenv: tenv),
              found: found,
            )
          } else {
            produce inferredBindingTypeInExprs(
              items: elseItems,
              bindingName: bindingName,
              offset: offset,
              tenv: refineCondition(e: cond, truthy: No, tenv: tenv),
              found: found,
            )
          }
        } else {
          produce inferredBindingTypeInExprs(
            items: rest,
            bindingName: bindingName,
            offset: offset,
            tenv: tenv,
            found: found,
          )
        },
      EMatch(scrut: scrut, arms: pats, span: _) => if (
        exprsContainOffset(items: armBodies(arms: pats), offset: offset) == Yes
      ) {
        produce inferredBindingTypeInMatch(bindingName: bindingName, offset: offset, scrutTy: synthExpr(e: scrut, tenv: tenv), tenv: tenv, found: found, arms: pats)
      } else {
        produce inferredBindingTypeInExprs(
          items: rest,
          bindingName: bindingName,
          offset: offset,
          tenv: tenv,
          found: found,
        )
      },
      EReturn(inner: inner, span: _) => if (exprContainsOffset(e: inner, offset: offset) == Yes) {
        produce inferredBindingTypeInExprs(
          items: [inner],
          bindingName: bindingName,
          offset: offset,
          tenv: tenv,
          found: found,
        )
      } else {
        produce inferredBindingTypeInExprs(
          items: rest,
          bindingName: bindingName,
          offset: offset,
          tenv: tenv,
          found: found,
        )
      },
      EProduce(inner: inner, span: _) => if (exprContainsOffset(e: inner, offset: offset) == Yes) {
        produce inferredBindingTypeInExprs(
          items: [inner],
          bindingName: bindingName,
          offset: offset,
          tenv: tenv,
          found: found,
        )
      } else {
        produce inferredBindingTypeInExprs(
          items: rest,
          bindingName: bindingName,
          offset: offset,
          tenv: tenv,
          found: found,
        )
      },
      ELambda(params: params, body: body, span: _) => if (
        exprContainsOffset(e: body, offset: offset) == Yes
      ) {
        produce match inferredParamType(
          params: params,
          bindingName: bindingName,
          tenv: tenv,
        ) {
          Some(paramTy) => Some(paramTy),
          None => inferredBindingTypeInExprs(
            items: [body],
            bindingName: bindingName,
            offset: offset,
            tenv: bindParamTys(params: params, tenv: tenv),
            found: found,
          ),
        }
      } else {
        produce inferredBindingTypeInExprs(
          items: rest,
          bindingName: bindingName,
          offset: offset,
          tenv: tenv,
          found: found,
        )
      },
      _ => inferredBindingTypeInExprs(
        items: rest,
        bindingName: bindingName,
        offset: offset,
        tenv: tenv,
        found: found,
      ),
    },
  }
}

function inferredBindingTypeInMatch(
  arms: List<MatchArm>,
  bindingName: String,
  offset: Int,
  scrutTy: Ty,
  tenv: TypeEnv,
  found: Option<Ty>,
): Option<Ty> {
  return match arms {
    [] => found,
    [MatchArm(pattern: pat, guard: _, body: body), ...restArms] => {
        produce if (exprContainsOffset(e: body, offset: offset) == Yes) {
          let armTenv = bindPatternTy(pat: pat, ty: scrutTy, tenv: tenv)
          produce inferredBindingTypeInExprs(
            items: [body],
            bindingName: bindingName,
            offset: offset,
            tenv: armTenv,
            found: if (patternBindsName(pat: pat, bindingName: bindingName) == Yes) {
              produce Some(lookupTy(tenv: armTenv, name: bindingName))
            } else {
              produce found
            },
          )
        } else {
          produce inferredBindingTypeInMatch(bindingName: bindingName, offset: offset, scrutTy: scrutTy, tenv: tenv, found: found, arms: restArms)
        }
      },
  }
}

function patternBindsName(pat: Pattern, bindingName: String): Pred {
  return match pat {
    PResolvedCtor(resolved) => patternBindsName(pat: resolvedPatternSource(resolved: resolved), bindingName: bindingName),
    PAlias(pattern: pattern, name: name) => name == bindingName ? Yes : patternBindsName(pat: pattern, bindingName: bindingName),
    PBind(name: name, linear: _) => if (name == bindingName) { produce Yes } else { produce No },
    PCtor(name: _, args: args) => patternsBindName(pats: patternArgumentValues(arguments: args), bindingName: bindingName),
    PList(items: items, rest: rest) => if (
      patternsBindName(pats: items, bindingName: bindingName) == Yes
    ) {
      produce Yes
    } else {
      produce match rest {
        Some(name) => if (name == bindingName) { produce Yes } else { produce No },
        None => No,
      }
    },
    _ => No,
  }
}

function patternsBindName(pats: List<Pattern>, bindingName: String): Pred {
  return match pats {
    [] => No,
    [pat, ...rest] => if (patternBindsName(pat: pat, bindingName: bindingName) == Yes) {
      produce Yes
    } else {
      produce patternsBindName(pats: rest, bindingName: bindingName)
    },
  }
}

function exprsContainOffset(items: List<Expr>, offset: Int): Pred {
  return match items {
    [] => No,
    [item, ...rest] => if (exprContainsOffset(e: item, offset: offset) == Yes) {
      produce Yes
    } else {
      produce exprsContainOffset(items: rest, offset: offset)
    },
  }
}

function exprContainsOffset(e: Expr, offset: Int): Pred {
  let span = exprSpan(e: e)
  if (span.start <= offset && offset <= span.end) {
    return Yes
  } else {
    return match e {
      ECall(callee: callee, args: args, span: _) => if (
        exprContainsOffset(e: callee, offset: offset) == Yes
      ) {
        produce Yes
      } else {
        produce exprsContainOffset(items: argumentValues(args: args), offset: offset)
      },
      EBinary(op: _, left: left, right: right, span: _) => if (
        exprContainsOffset(e: left, offset: offset) == Yes
      ) {
        produce Yes
      } else {
        produce exprContainsOffset(e: right, offset: offset)
      },
      EUnary(op: _, operand: operand, span: _) => exprContainsOffset(
        e: operand,
        offset: offset,
      ),
      EExternBorrowAtBytes(storage: storage, offset: byteOffset, span: _) => if (
        exprContainsOffset(e: storage, offset: offset) == Yes
      ) {
        produce Yes
      } else {
        produce exprContainsOffset(e: byteOffset, offset: offset)
      },
      EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => if (
        exprContainsOffset(e: cond, offset: offset) == Yes
        || exprsContainOffset(items: thenItems, offset: offset) == Yes
      ) {
        produce Yes
      } else {
        produce exprsContainOffset(items: elseItems, offset: offset)
      },
      ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) => if (
        exprContainsOffset(e: cond, offset: offset) == Yes
          || exprContainsOffset(e: thenExpr, offset: offset) == Yes
      ) {
        produce Yes
      } else {
        produce exprContainsOffset(e: elseExpr, offset: offset)
      },
      EMatch(scrut: scrut, arms: bodies, span: _) => if (
        exprContainsOffset(e: scrut, offset: offset) == Yes
          || optionExprsContainOffset(items: armGuards(arms: bodies), offset: offset) == Yes
      ) {
        produce Yes
      } else {
        produce exprsContainOffset(items: armBodies(arms: bodies), offset: offset)
      },
      EBlock(items: items, span: _) => exprsContainOffset(items: items, offset: offset),
      ELet(name: _, linear: _, ty: _, value: value, span: _) => exprContainsOffset(
        e: value,
        offset: offset,
      ),
      ELetPattern(pat: _, value: value, span: _) => exprContainsOffset(
        e: value,
        offset: offset,
      ),
      ELambda(params: _, body: body, span: _) => exprContainsOffset(e: body, offset: offset),
      EReturn(inner: inner, span: _) => exprContainsOffset(e: inner, offset: offset),
      EProduce(inner: inner, span: _) => exprContainsOffset(e: inner, offset: offset),
      ETry(inner: inner, span: _) => exprContainsOffset(e: inner, offset: offset),
      EAwait(inner: inner, span: _) => exprContainsOffset(e: inner, offset: offset),
      _ => No,
    }
  }
}

function optionExprsContainOffset(items: List<Option<Expr>>, offset: Int): Pred {
  return match items {
    [] => No,
    [item, ...rest] => match item {
      Some(e) => if (exprContainsOffset(e: e, offset: offset) == Yes) {
        produce Yes
      } else {
        produce optionExprsContainOffset(items: rest, offset: offset)
      },
      None => optionExprsContainOffset(items: rest, offset: offset),
    },
  }
}

function typeDisplay(t: Ty): String {
  return match t {
    TInt => "Int",
    TBool => "Bool",
    TStr => "String",
    TFloat => "Float",
    TUnit => "void",
    THole => "_",
    TModule(path: path) => "module " + path,
    TNamed(name) => nominalSourceName(name: name),
    TVar(name) => genericSourceName(name: name),
    TNever => "Never",
    TApplied(name: name, args: args) => nominalSourceName(name: name) + "<" + typeDisplayArgs(
      types: args,
      acc: "",
    ) + ">",
    TOption(item: item) => "Option<" + typeDisplay(t: item) + ">",
    TResult(ok: ok, err: err) => "Result<" + typeDisplay(t: ok)
      + ", " + typeDisplay(t: err) + ">",
    TAsyncResult(ok: ok, err: err) => "AsyncResult<" + typeDisplay(t: ok)
      + ", " + typeDisplay(t: err) + ">",
    TList(item: item) => "List<" + typeDisplay(t: item) + ">",
    TRecord(fields: fields) => "{ " + typeDisplayFields(
      fields: fields,
      acc: "",
    ) + " }",
    TFun(params: params, ret: ret) => "(" + typeDisplayParams(
      params: params,
      acc: "",
    ) + ") => " + typeDisplay(t: ret),
  }
}

function nominalIdentityNote(expected: Ty, got: Ty): String {
  return if (typeDisplay(t: expected) == typeDisplay(t: got)) {
    produce " (`" + nominalIdentityDisplay(t: expected) + "` is not `" + nominalIdentityDisplay(t: got) + "`)"
  } else {
    produce ""
  }
}

function nominalIdentityDisplay(t: Ty): String {
  return match t {
    TNamed(name) | TApplied(name: name, args: _) => if (nominalIsQualified(name: name) == Yes || isBuiltinTypeName(name: name) == Yes) { produce name } else { produce name + " declared in this module" },
    TVar(name) => if (isSchemeVar(name: name) == Yes) { produce genericSourceName(name: name) } else { produce "generic parameter " + name },
    TOption(item: item) | TList(item: item) => nominalIdentityDisplay(t: item),
    TResult(ok: ok, err: err) | TAsyncResult(ok: ok, err: err) => nominalIdentityDisplay(t: ok) + ", " + nominalIdentityDisplay(t: err),
    TFun(params: params, ret: ret) => "(" + util.join(parts: list.map(over: params, transform: (param: LabeledValue<Ty>) => nominalIdentityDisplay(t: param.value)), sep: ", ") + ") => " + nominalIdentityDisplay(t: ret),
    _ => typeDisplay(t: t),
  }
}

function typeDisplayArgs(types: List<Ty>, acc: String): String {
  return match types {
    [] => acc,
    [item, ...rest] => typeDisplayArgs(
      types: rest,
      acc: if (acc == "") {
        produce typeDisplay(t: item)
      } else {
        produce acc + ", " + typeDisplay(t: item)
      },
    ),
  }
}

function typeDisplayFields(fields: List<NamedValue<Ty>>, acc: String): String {
  return match fields {
    [] => acc,
    [field, ...rest] => typeDisplayFields(fields: rest, acc: acc + (acc == "" ? "" : ", ") + field.name + ": " + typeDisplay(t: field.value)),
  }
}


function typeDisplayParams(params: List<LabeledValue<Ty>>, acc: String): String {
  return match params {
    [] => acc,
    [param, ...rest] => typeDisplayParams(params: rest, acc: acc + (acc == "" ? "" : ", ") + match param.label { None => typeDisplay(t: param.value), Some(label) => label + ": " + typeDisplay(t: param.value) }),
  }
}


function lowerCodegenDecls(decls: List<Decl>, tenv: TypeEnv): List<Decl> {
  return match decls {
    [] => [],
    [decl, ...rest] => list.prepend(
      item: lowerCodegenDecl(decl: decl, tenv: tenv),
      onto: lowerCodegenDecls(decls: rest, tenv: tenv),
    ),
  }
}

function lowerCodegenDecl(decl: Decl, tenv: TypeEnv): Decl {
  return match decl {
    DFunction(
      name: name,
      generics: generics,
      params: params,
      ret: ret,
      body: body,
      exported: exported,
      isAsync: isAsync,
      span: span,
    ) => DFunction(
      name: match operatorDeclTarget(name: name, params: params, tenv: tenv) {
        None => name,
        Some(target) => target,
      },
      generics: generics,
      params: params,
      ret: ret,
      body: lowerCodegenExprs(
        items: body,
        tenv: bindParamTys(params: params, tenv: bindGenericParams(generics: generics, tenv: tenv)),
      ),
      exported: exported,
      isAsync: isAsync,
      span: span,
    ),
    DLet(name: name, linear: lin, ty: ty, value: value, exported: exported, span: span) => DLet(
      name: name,
      linear: lin,
      ty: ty,
      value: match ty {
        Some(annotation) => lowerSchemaShapeForType(
          e: value,
          annotation: annotation,
          tenv: tenv,
        ),
        None => lowerCodegenExpr(e: value, tenv: tenv),
      },
      exported: exported,
      span: span,
    ),
    DTest(name: name, body: body, span: span) => DTest(
      name: name,
      body: lowerCodegenExprs(items: body, tenv: tenv),
      span: span,
    ),
    _ => decl,
  }
}

function operatorDeclTarget(name: String, params: List<Param>, tenv: TypeEnv): Option<String> {
  return match paramTypesInEnv(params: params, tenv: tenv) {
    [subject] => if (isUnaryProtocolName(name: name) == Yes
      && unaryProtocolSubject(name: name, subject: subject, tenv: tenv) == Yes) {
      produce Some(unaryProtocolSymbol(method: name, subject: subject))
    } else {
      produce None
    },
    [left, right] => if (isOperatorMethodName(name: name) == Yes) {
      produce if (eitherNominalOperatorType(left: left, right: right, tenv: tenv) == Yes) {
        produce Some(operatorSymbol(method: name, left: left, right: right))
      } else {
        produce None
      }
    } else {
      produce None
    },
    _ => None,
  }
}

function lowerCodegenExprs(items: List<Expr>, tenv: TypeEnv): List<Expr> {
  return match items {
    [] => [],
    [item, ...rest] => {
      let next = blockBindingTypeEnv(e: item, tenv: tenv)
      produce list.prepend(
        item: lowerCodegenExpr(e: item, tenv: tenv),
        onto: lowerCodegenExprs(items: rest, tenv: next),
      )
    },
  }
}

function lowerCodegenExpr(e: Expr, tenv: TypeEnv): Expr {
  return match e {
    EVar(name: name, span: span) => lowerBindingView(state: lookupBindingState(tenv: tenv, name: name), source: e, span: span),
    ETemplate(tag: tag, head: parts, interpolations: holes, span: span) => match tag {
      None => ETemplate(tag: None, head: parts, interpolations: lowerTemplateHoles(holes: holes, tenv: tenv), span: span),
      Some(callee) => lowerCodegenExpr(e: ECall(callee: callee, args: templateCallArguments(callee: callee, head: parts, interpolations: holes, span: span, tenv: tenv), span: span), tenv: tenv),
    },
    ECall(callee: callee, args: vals, span: span) => {
      let parameters = match synthCallCallee(callee: callee, vals: vals, tenv: tenv) { TFun(params: params, ret: _) => params, _ => [] }
      produce lowerCodegenCall(callee: lowerCodegenCallCallee(callee: callee, vals: vals, span: span, tenv: tenv), arguments: lowerCodegenCallArguments(values: vals, allValues: vals, params: parameters, index: 0, tenv: tenv), sourceArguments: vals, params: parameters, span: span, tenv: tenv)
    },
    EBinary(op: op, left: left, right: right, span: span) => lowerCodegenBinary(
      op: op,
      left: left,
      right: right,
      span: span,
      tenv: tenv,
    ),
    EUnary(op: op, operand: operand, span: span) => lowerCodegenUnary(
      op: op, operand: operand, span: span, tenv: tenv,
    ),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: span) =>
      EExternBorrowAtBytes(
        storage: lowerCodegenExpr(e: storage, tenv: tenv),
        offset: lowerCodegenExpr(e: offset, tenv: tenv),
        span: span,
      ),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: span) => EIf(
      cond: lowerTruthiness(e: cond, tenv: tenv),
      thenItems: lowerCodegenExprs(items: thenItems, tenv: refineCondition(e: cond, truthy: Yes, tenv: tenv)),
      elseItems: lowerCodegenExprs(items: elseItems, tenv: refineCondition(e: cond, truthy: No, tenv: tenv)),
      span: span,
    ),
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: span) => ETernary(
      cond: lowerTruthiness(e: cond, tenv: tenv),
      thenExpr: lowerCodegenExpr(e: thenExpr, tenv: refineCondition(e: cond, truthy: Yes, tenv: tenv)),
      elseExpr: lowerCodegenExpr(e: elseExpr, tenv: refineCondition(e: cond, truthy: No, tenv: tenv)),
      span: span,
    ),
    EMatch(scrut: scrut, arms: pats, span: span) => {
      let scrutTy = synthExpr(e: scrut, tenv: tenv)
      produce EMatch(scrut: lowerCodegenExpr(e: scrut, tenv: tenv), arms: lowerCodegenMatchArms(arms: pats, scrut: scrut, scrutTy: scrutTy, tenv: tenv), span: span)
    },
    EBlock(items: items, span: span) => EBlock(
      items: lowerCodegenExprs(items: items, tenv: tenv), span: span,
    ),
    ELet(name: name, linear: lin, ty: ty, value: value, span: span) => ELet(
      name: name,
      linear: lin,
      ty: ty,
      value: match ty {
        Some(annotation) => lowerSchemaShapeForType(
          e: value,
          annotation: annotation,
          tenv: tenv,
        ),
        None => lowerCodegenExpr(e: value, tenv: tenv),
      },
      span: span,
    ),
    ELetPattern(pat: pat, value: value, span: span) => ELetPattern(
      pat: lowerCodegenPattern(pat: pat, ty: synthExpr(e: value, tenv: tenv), tenv: tenv),
      value: lowerCodegenExpr(e: value, tenv: tenv),
      span: span,
    ),
    ELambda(params: params, body: body, span: span) => ELambda(
      params: params,
      body: lowerCodegenExpr(e: body, tenv: bindParamTys(params: params, tenv: tenv)),
      span: span,
    ),
    EList(items: items, span: span) => EList(
      items: lowerCodegenExprs(items: items, tenv: tenv), span: span,
    ),
    ERecord(fields: vals, span: span) => ERecord(fields: list.map(over: vals, transform: (field: NamedValue<Expr>) => NamedValue(name: field.name, value: lowerCodegenExpr(e: field.value, tenv: tenv))), span: span),
    EDict(entries: keys, span: span) => EDict(entries: list.map(over: keys, transform: (entry: DictionaryEntry) => DictionaryEntry(key: lowerCodegenExpr(e: entry.key, tenv: tenv), value: lowerCodegenExpr(e: entry.value, tenv: tenv))), span: span),
    EField(base: base, name: name, span: span) => {
      let raw = match synthExpr(e: base, tenv: tenv) {
      TNamed(typeName) => if (match lookupTy(
        tenv: tenv,
        name: externCarrierKey(typeName: typeName, field: name),
      ) { TBool => true, _ => false }) {
        produce lowerCodegenExpr(e: base, tenv: tenv)
      } else {
        produce EField(
          base: lowerCodegenExpr(e: base, tenv: tenv), name: name, span: span,
        )
      },
      _ => EField(
        base: lowerCodegenExpr(e: base, tenv: tenv), name: name, span: span,
      ),
      }
      produce match knownExpressionKey(e: e, tenv: tenv) {
        None => raw,
        Some(key) => lowerBindingView(state: lookupBindingState(tenv: tenv, name: key), source: raw, span: span),
      }
    },
    EOptionalField(base: base, name: name, span: span) => EOptionalField(
      base: lowerCodegenExpr(e: base, tenv: tenv), name: name, span: span,
    ),
    EIndex(base: base, index: index, span: span) => EIndex(
      base: lowerCodegenExpr(e: base, tenv: tenv),
      index: lowerCodegenExpr(e: index, tenv: tenv),
      span: span,
    ),
    EPipe(op: op, subject: subject, stage: stage, span: span) => lowerCodegenPipe(op: op, subject: subject, stage: stage, span: span, tenv: tenv),
    ETry(inner: inner, span: span) => ETry(
      inner: lowerCodegenExpr(e: inner, tenv: tenv), span: span,
    ),
    EAwait(inner: inner, span: span) => EAwait(
      inner: lowerCodegenExpr(e: inner, tenv: tenv), span: span,
    ),
    EReturn(inner: inner, span: span) => EReturn(
      inner: lowerCodegenExpr(e: inner, tenv: tenv), span: span,
    ),
    EProduce(inner: inner, span: span) => EProduce(
      inner: lowerCodegenExpr(e: inner, tenv: tenv), span: span,
    ),
    EPanic(inner: inner, span: span) => EPanic(
      inner: lowerCodegenExpr(e: inner, tenv: tenv), span: span,
    ),
    EInspect(inner: inner, span: span) => EInspect(
      inner: lowerCodegenExpr(e: inner, tenv: tenv), span: span,
    ),
    _ => e,
  }
}

/// Lower a checked projection through the canonical constructor-pattern
/// layout. Both backends consume this ordinary match and own no flow rules.
function lowerBindingView(state: BindingState, source: Expr, span: Span): Expr {
  return match state {
    DirectBinding(ty: _) => source,
    PayloadBinding(source: previous, constructor: constructor) => {
      let name = nameRoles.payloadName(at: span.start)
      let pattern = match ast.resolveConstructorPattern(
        constructor: NamedValue(name: constructor.name, value: [constructor.value]),
        fields: [ConstructorPatternField(index: 0, pattern: PBind(name: name, linear: Unrestricted))],
      ) {
        Ok(pattern) => pattern,
        Err(error) => panic("checked payload projection layout: " + error.message),
      }
      produce EMatch(scrut: lowerBindingView(state: previous, source: source, span: span), arms: [MatchArm(
        pattern: pattern,
        guard: None,
        body: EVar(name: name, span: span),
      )], span: span)
    },
  }
}

/// After contextual checking succeeds, specialize the heterogeneous shape into
/// typed decoder/encoder/writer closures. This is the only compiler bridge required
/// by schemas: all traversal and composition in those closures is ordinary Uno.
type SchemaFieldBinding = SchemaFieldBinding(name: String, binding: NamedValue<Expr>)

/// A callable's values are evaluated in written order, then passed in its
/// checked declaration order. Existing blocks keep this contract common to
/// native and web emitters without a second calling convention.
function nullaryConstructorCall(callee: Expr, tenv: TypeEnv): Pred {
  let marker = match callee {
    // A lowercase local bound to `None` is not a constructor call.
    EVar(name: name, span: _) => if (util.isUpperIdent(name: name) == No) {
      produce None
    } else if (hasTyBinding(tenv: tenv, name: bareConstructorAccessKey(name: name)) == Yes) {
      produce Some(bareConstructorAccessKey(name: name))
    } else {
      produce match knownExpr(e: callee, tenv: tenv) { KTag(name) => Some(bareConstructorAccessKey(name: name)), _ => None }
    },
    EField(base: base, name: member, span: _) => match synthExpr(e: base, tenv: tenv) {
      TModule(path) => match moduleMemberOwner(path: path, member: member, tenv: tenv) { Some(owner) => Some(constructorAccessKey(moduleAlias: owner, name: member)), None => None },
      _ => None,
    },
    _ => None,
  }
  return match marker {
    None => No,
    Some(key) => if (hasTyBinding(tenv: tenv, name: key) == No) { produce No } else {
      produce match lookupTy(tenv: tenv, name: key) {
        TFun(params: _, ret: _) => No,
        constructor => match synthExpr(e: callee, tenv: tenv) {
          TFun(params: _, ret: _) => No,
          actual => tyEq(a: constructor, b: actual),
        },
      }
    },
  }
}

function lowerCodegenCall(callee: Expr, arguments: List<LabeledValue<Expr>>, sourceArguments: List<LabeledValue<Expr>>, params: List<LabeledValue<Ty>>, span: Span, tenv: TypeEnv): Expr {
  if (arguments == [] && nullaryConstructorCall(callee: callee, tenv: tenv) == Yes) { return callee }
  let directCallee = match callee {
    EVar(name: _, span: _) => Yes,
    EField(base: base, name: _, span: _) => match synthExpr(e: base, tenv: tenv) { TModule(path: _) => Yes, _ => No },
    _ => No,
  }
  // POSIX borrowed arguments retain their call-scope owner and must remain
  // direct arguments; the borrowed-call emitter owns their evaluation.
  if (callArgumentsBorrow(values: arguments) == Yes || params == []) {
    return ECall(callee: callee, args: arguments, span: span)
  }
  let reorder = callArgumentsReordered(params: params, values: sourceArguments, used: [], index: 0)
  if (directCallee == Yes && reorder == No) {
    return ECall(callee: callee, args: arguments, span: span)
  }
  let target = if (directCallee == Yes) { produce callee } else {
    produce EVar(name: nameRoles.callName(role: CallCallee, at: span.start), span: span)
  }
  let invocation = ECall(callee: target, args: canonicalCallArguments(params: params, values: sourceArguments, used: [], span: span), span: span)
  let body = callArgumentTemporaries(values: arguments, index: 0, span: span, onto: [invocation])
  return EBlock(items: if (directCallee == Yes) { produce body } else {
    produce list.prepend(item: ELet(name: nameRoles.callName(role: CallCallee, at: span.start), linear: Unrestricted, ty: None, value: callee, span: span), onto: body)
  }, span: span)
}

function callArgumentsBorrow(values: List<LabeledValue<Expr>>): Pred {
  return match values {
    [] => No,
    [argument, ...rest] => match argument.value {
      EUnary(op: UBorrow, operand: _, span: _) | EExternBorrowAtBytes(storage: _, offset: _, span: _) => Yes,
      _ => callArgumentsBorrow(values: rest),
    },
  }
}

function callArgumentsReordered(params: List<LabeledValue<Ty>>, values: List<LabeledValue<Expr>>, used: List<Int>, index: Int): Pred {
  return match params {
    [] => No,
    [parameter, ...rest] => match findCallArg(expected: parameter.label, vals: values, used: used, index: 0) {
      None => panic("checked call parameter has no argument during lowering"),
      Some(found) => found.index != index ? Yes : callArgumentsReordered(params: rest, values: values, used: list.prepend(item: found.index, onto: used), index: advanceCallIndex(index: index)),
    },
  }
}

function canonicalCallArguments(params: List<LabeledValue<Ty>>, values: List<LabeledValue<Expr>>, used: List<Int>, span: Span): List<LabeledValue<Expr>> {
  return match params {
    [] => [],
    [parameter, ...rest] => match findCallArg(expected: parameter.label, vals: values, used: used, index: 0) {
      None => panic("checked call parameter has no argument during lowering"),
      Some(found) => list.prepend(item: LabeledValue(label: parameter.label, value: EVar(name: nameRoles.callName(role: CallArgument(index: found.index), at: span.start), span: span)), onto: canonicalCallArguments(params: rest, values: values, used: list.prepend(item: found.index, onto: used), span: span)),
    },
  }
}

function callArgumentTemporaries(values: List<LabeledValue<Expr>>, index: Int, span: Span, onto: List<Expr>): List<Expr> {
  return match values {
    [] => onto,
    [argument, ...rest] => list.prepend(item: ELet(name: nameRoles.callName(role: CallArgument(index: index), at: span.start), linear: Unrestricted, ty: None, value: argument.value, span: span), onto: callArgumentTemporaries(values: rest, index: advanceCallIndex(index: index), span: span, onto: onto)),
  }
}

function lowerCodegenPipe(op: PipeOp, subject: Expr, stage: Expr, span: Span, tenv: TypeEnv): Expr {
  let subjectType = synthExpr(e: subject, tenv: tenv)
  let subjectName = nameRoles.callName(role: CallSubject, at: span.start)
  let inputType = match op {
    PipeNormal => subjectType,
    PipeOptional => match subjectType { TOption(item) => item, _ => panic("checked optional pipe must have an Option subject") },
  }
  let environment = bindTy(tenv: tenv, name: subjectName, ty: inputType)
  let callee = match stage { ECall(callee: value, args: _, span: _) => value, _ => stage }
  let written = match stage { ECall(callee: _, args: values, span: _) => values, _ => [] }
  let signature = synthPipeCallee(callee: callee, subjectTy: inputType, vals: written, tenv: tenv)
  let label = match signature {
    TFun(params: [first, ..._], ret: _) => first.label,
    _ => panic("checked pipe stage must have a callable input protocol"),
  }
  let arguments = list.prepend(item: LabeledValue(label: label, value: EVar(name: subjectName, span: span)), onto: written)
  let invocation = lowerCodegenExpr(e: ECall(callee: callee, args: arguments, span: span), tenv: environment)
  return match op {
    PipeNormal => EBlock(items: [ELet(name: subjectName, linear: Unrestricted, ty: None, value: lowerCodegenExpr(e: subject, tenv: tenv), span: span), invocation], span: span),
    PipeOptional => {
      let result = match signature {
        TFun(params: _, ret: TOption(_)) => invocation,
        TFun(params: _, ret: THole) => panic("checked optional pipe must have a resolved return type"),
        TFun(params: _, ret: _) => ECall(callee: EVar(name: "Some", span: span), args: [LabeledValue(label: None, value: invocation)], span: span),
        _ => panic("checked optional pipe stage lost its callable protocol"),
      }
      let pattern = PCtor(name: "Some", args: [LabeledValue(label: None, value: PBind(name: subjectName, linear: Unrestricted))])
      produce EMatch(scrut: lowerCodegenExpr(e: subject, tenv: tenv), arms: [
        MatchArm(pattern: lowerCodegenPattern(pat: PCtor(name: "None", args: []), ty: subjectType, tenv: tenv), guard: None, body: EVar(name: "None", span: span)),
        MatchArm(pattern: lowerCodegenPattern(pat: pattern, ty: subjectType, tenv: tenv), guard: None, body: result),
      ], span: span)
    },
  }
}

function lowerCodegenCallArguments(values: List<LabeledValue<Expr>>, allValues: List<LabeledValue<Expr>>, params: List<LabeledValue<Ty>>, index: Int, tenv: TypeEnv): List<LabeledValue<Expr>> {
  return match values {
    [] => [],
    [argument, ...rest] => {
      let value = match argument.value {
        ELambda(params: lambdaParams, body: body, span: span) => ELambda(params: lambdaParams, body: lowerCodegenExpr(e: body, tenv: bindParamTysExpected(params: lambdaParams, expected: callArgumentType(params: params, values: allValues, used: [], index: index), tenv: tenv)), span: span),
        value => lowerCodegenExpr(e: value, tenv: tenv),
      }
      produce list.prepend(item: LabeledValue(label: argument.label, value: value), onto: lowerCodegenCallArguments(values: rest, allValues: allValues, params: params, index: advanceCallIndex(index: index), tenv: tenv))
    },
  }
}

function lowerSchemaShapeForType(e: Expr, annotation: TypeExpr, tenv: TypeEnv): Expr {
  let target = schemaItemType(schema: teToTyInEnv(te: annotation, tenv: tenv))
  let constructor = schemaShapeConstructor(ty: target, tenv: tenv)
  // `fields |> schema.shape` is the written call `schema.shape(fields)` (§5.1).
  let written = match e {
    EPipe(op: PipeNormal, subject: subject, stage: EField(base: base, name: "shape", span: fieldSpan), span: span) => ECall(callee: EField(base: base, name: "shape", span: fieldSpan), args: [LabeledValue(label: None, value: subject)], span: span),
    _ => e,
  }
  return match written {
    ECall(callee: EField(base: base, name: "shape", span: fieldSpan), args: arguments, span: span) => if (isModuleMember(callee: EField(base: base, name: "shape", span: fieldSpan), modulePath: "uno:schema", member: "shape", tenv: tenv) == Yes) {
      produce match match constructor { Some(_) => nominalShapeSchema(ty: target, tenv: tenv), None => THole } {
        TRecord(fields: wanted) => match firstValue(values: arguments) {
          Some(ERecord(fields: actual, span: _)) => {
            let fields = lowerSchemaFieldsInOrder(wanted: wanted, actual: actual, tenv: tenv, span: span, index: 0)
            let constructorName = match constructor { Some(name) => name, None => panic("checked schema target has no local constructor") }
            produce EBlock(items: schemaFieldLets(fields: fields, span: span, onto: [schemaModuleCall(base: base, name: "compilerShapeTextSchema", values: [LabeledValue(label: Some("decoder"), value: schemaShapeDecoder(base: base, constructorName: constructorName, fields: fields, span: span)), LabeledValue(label: Some("encoder"), value: schemaShapeEncoder(base: base, targetType: schemaItemTypeExpr(schema: annotation), fields: fields, span: span)), LabeledValue(label: Some("writer"), value: schemaShapeWriter(targetType: schemaItemTypeExpr(schema: annotation), fields: fields, span: span))], span: fieldSpan)]), span: span)
          },
          _ => lowerCodegenExpr(e: e, tenv: tenv),
        },
        _ => lowerCodegenExpr(e: e, tenv: tenv),
      }
    } else { produce lowerCodegenExpr(e: e, tenv: tenv) },
    _ => lowerCodegenExpr(e: e, tenv: tenv),
  }
}
function schemaItemTypeExpr(schema: TypeExpr): TypeExpr {
  return match schema { TENamed(name: _, args: [item], linear: _) => item, _ => TEHole }
}
function lowerSchemaFieldsInOrder(wanted: List<NamedValue<Ty>>, actual: List<NamedValue<Expr>>, tenv: TypeEnv, span: Span, index: Int): List<SchemaFieldBinding> {
  return match wanted {
    [] => [],
    [field, ...rest] => {
      let value = match findRecordValue(wanted: field.name, fields: actual) { Some(found) => found, None => panic("checked schema field is missing during lowering: " + field.name) }
      let name = nameRoles.schemaName(role: SchemaField(index: index), at: span.start)
      produce list.prepend(item: SchemaFieldBinding(name: field.name, binding: NamedValue(name: name, value: lowerCodegenExpr(e: value, tenv: tenv))), onto: lowerSchemaFieldsInOrder(wanted: rest, actual: actual, tenv: tenv, span: span, index: advanceCallIndex(index: index)))
    },
  }
}
function schemaFieldLets(fields: List<SchemaFieldBinding>, span: Span, onto: List<Expr>): List<Expr> {
  return match fields {
    [] => onto,
    [field, ...rest] => list.prepend(item: ELet(name: field.binding.name, linear: Unrestricted, ty: None, value: field.binding.value, span: span), onto: schemaFieldLets(fields: rest, span: span, onto: onto)),
  }
}
function schemaModuleCall(base: Expr, name: String, values: List<LabeledValue<Expr>>, span: Span): Expr {
  return ECall(callee: EField(base: base, name: name, span: span), args: values, span: span)
}
function schemaShapeDecoder(base: Expr, constructorName: String, fields: List<SchemaFieldBinding>, span: Span): Expr {
  let inputName = nameRoles.schemaName(role: SchemaInput, at: span.start)
  let depthName = nameRoles.schemaName(role: SchemaDepth, at: span.start)
  let membersName = nameRoles.schemaName(role: SchemaMembers, at: span.start)
  let members = ELet(name: membersName, linear: Unrestricted, ty: None, value: ETry(inner: schemaModuleCall(base: base, name: "compilerShapeMembers", values: [LabeledValue(label: Some("value"), value: EVar(name: inputName, span: span)), LabeledValue(label: Some("allowed"), value: EList(items: list.map(over: fields, transform: (field: SchemaFieldBinding) => EStr(value: field.name, span: span)), span: span))], span: span), span: span), span: span)
  let finish = ECall(callee: EVar(name: "Ok", span: span), args: [LabeledValue(label: None, value: ECall(callee: EVar(name: constructorName, span: span), args: list.map(over: fields, transform: (field: SchemaFieldBinding) => LabeledValue(label: Some(field.name), value: EVar(name: field.binding.name + "Decoded", span: span))), span: span))], span: span)
  return ELambda(params: [Param(name: inputName, ty: TEHole, span: span), Param(name: depthName, ty: TENamed(name: "Int", args: [], linear: Unrestricted), span: span)], body: EBlock(items: list.prepend(item: members, onto: schemaDecodeFieldLets(base: base, membersName: membersName, fields: fields, depthName: depthName, span: span, onto: [finish])), span: span), span: span)
}
function schemaDecodeFieldLets(base: Expr, membersName: String, fields: List<SchemaFieldBinding>, depthName: String, span: Span, onto: List<Expr>): List<Expr> {
  return match fields {
    [] => onto,
    [field, ...rest] => list.prepend(item: ELet(name: field.binding.name + "Decoded", linear: Unrestricted, ty: None, value: ETry(inner: schemaModuleCall(base: base, name: "compilerShapeDecodeField", values: [LabeledValue(label: Some("members"), value: EVar(name: membersName, span: span)), LabeledValue(label: Some("key"), value: EStr(value: field.name, span: span)), LabeledValue(label: Some("using"), value: EVar(name: field.binding.name, span: span)), LabeledValue(label: Some("depth"), value: EVar(name: depthName, span: span))], span: span), span: span), span: span), onto: schemaDecodeFieldLets(base: base, membersName: membersName, fields: rest, depthName: depthName, span: span, onto: onto)),
  }
}
function schemaShapeEncoder(base: Expr, targetType: TypeExpr, fields: List<SchemaFieldBinding>, span: Span): Expr {
  let valueName = "unoSchemaValue" + util.intToString(n: span.start)
  let depthName = nameRoles.schemaName(role: SchemaDepth, at: span.start)
  let first = nameRoles.schemaName(role: SchemaEntries, at: span.start)
  return ELambda(params: [Param(name: valueName, ty: targetType, span: span), Param(name: depthName, ty: TENamed(name: "Int", args: [], linear: Unrestricted), span: span)], body: EBlock(items: list.prepend(item: ELet(name: first, linear: Unrestricted, ty: None, value: EList(items: [], span: span), span: span), onto: schemaEncodeFieldLets(base: base, valueName: valueName, fields: fields, previousName: first, depthName: depthName, span: span)), span: span), span: span)
}
function schemaEncodeFieldLets(base: Expr, valueName: String, fields: List<SchemaFieldBinding>, previousName: String, depthName: String, span: Span): List<Expr> {
  return match fields {
    [] => [schemaModuleCall(base: base, name: "compilerShapeObject", values: [LabeledValue(label: Some("reversedEntries"), value: EVar(name: previousName, span: span))], span: span)],
    [field, ...rest] => {
      let nextName = field.binding.name + "Encoded"
      produce list.prepend(item: ELet(name: nextName, linear: Unrestricted, ty: None, value: ETry(inner: schemaModuleCall(base: base, name: "compilerShapeEncodeField", values: [LabeledValue(label: Some("entries"), value: EVar(name: previousName, span: span)), LabeledValue(label: Some("key"), value: EStr(value: field.name, span: span)), LabeledValue(label: Some("value"), value: EField(base: EVar(name: valueName, span: span), name: field.name, span: span)), LabeledValue(label: Some("using"), value: EVar(name: field.binding.name, span: span)), LabeledValue(label: Some("depth"), value: EVar(name: depthName, span: span))], span: span), span: span), span: span), onto: schemaEncodeFieldLets(base: base, valueName: valueName, fields: rest, previousName: nextName, depthName: depthName, span: span))
    },
  }
}
/// The encoder's twin that writes JSON text: thread an open object through each
/// field's writer, then close it. Field names are identifiers, so their key
/// literals need no escaping and are fixed here.
function schemaShapeWriter(targetType: TypeExpr, fields: List<SchemaFieldBinding>, span: Span): Expr {
  let valueName = "unoSchemaValue" + util.intToString(n: span.start)
  let depthName = nameRoles.schemaName(role: SchemaDepth, at: span.start)
  let roomName = "unoSchemaRoom" + util.intToString(n: span.start)
  return ELambda(params: [Param(name: valueName, ty: targetType, span: span), Param(name: depthName, ty: TENamed(name: "Int", args: [], linear: Unrestricted), span: span), Param(name: roomName, ty: TENamed(name: "Int", args: [], linear: Unrestricted), span: span)], body: EBlock(items: schemaWriteFieldLets(valueName: valueName, fields: fields, text: EStr(value: "{", span: span), depthName: depthName, roomName: roomName, span: span), span: span), span: span)
}
function schemaWriteFieldLets(valueName: String, fields: List<SchemaFieldBinding>, text: Expr, depthName: String, roomName: String, span: Span): List<Expr> {
  return match fields {
    [] => [ECall(callee: EVar(name: "Ok", span: span), args: [LabeledValue(label: None, value: EBinary(op: OpAdd, left: text, right: EStr(value: "}", span: span), span: span))], span: span)],
    [field, ...rest] => {
      let nextName = field.binding.name + "Text"
      let keyLiteral = "\"" + field.name + "\":"
      produce list.prepend(item: ELet(name: nextName, linear: Unrestricted, ty: None, value: ETry(inner: ECall(callee: EField(base: EVar(name: field.binding.name, span: span), name: "writer", span: span), args: [LabeledValue(label: Some("text"), value: text), LabeledValue(label: Some("key"), value: EStr(value: field.name, span: span)), LabeledValue(label: Some("opening"), value: EStr(value: keyLiteral, span: span)), LabeledValue(label: Some("following"), value: EStr(value: "," + keyLiteral, span: span)), LabeledValue(label: Some("value"), value: EField(base: EVar(name: valueName, span: span), name: field.name, span: span)), LabeledValue(label: Some("depth"), value: EVar(name: depthName, span: span)), LabeledValue(label: Some("room"), value: EVar(name: roomName, span: span))], span: span), span: span), span: span), onto: schemaWriteFieldLets(valueName: valueName, fields: rest, text: EVar(name: nextName, span: span), depthName: depthName, roomName: roomName, span: span))
    },
  }
}
function lowerTemplateHoles(holes: List<TemplateInterpolation>, tenv: TypeEnv): List<TemplateInterpolation> {
  return match holes {
    [] => [],
    [TemplateInterpolation(hole, following), ...rest] => {
      let holeTy = synthExpr(e: hole, tenv: tenv)
      let lowered = lowerCodegenExpr(e: hole, tenv: tenv)
      let converted = if (unaryProtocolSubject(name: "toString", subject: holeTy, tenv: tenv) == Yes) {
        produce match lookupUnaryProtocol(method: "toString", subject: holeTy, tenv: tenv) {
          TFun(params: _, ret: TStr) => ECall(callee: unaryProtocolCallee(
              method: "toString",
              subject: holeTy,
              span: exprSpan(e: hole),
              tenv: tenv,
            ), args: [LabeledValue(label: Some("of"), value: lowered)], span: exprSpan(e: hole)),
          _ => lowered,
        }
      } else {
        produce lowered
      }
      produce list.prepend(
        item: TemplateInterpolation(value: converted, followingText: following),
        onto: lowerTemplateHoles(holes: rest, tenv: tenv),
      )
    },
  }
}

/// Direct calls to a protocol declaration use the same type-directed target
/// as operator/template/truthiness sugar. Protocol declarations are emitted
/// under signature-stable private names, so leaving `add(...)` or
/// `module.add(...)` untouched would call a surface name that does not exist.
function lowerCodegenCallCallee(callee: Expr, vals: List<LabeledValue<Expr>>, span: Span, tenv: TypeEnv): Expr {
  let selected = synthRawCallCallee(callee: callee, vals: vals, tenv: tenv)
  let sourceName = match callee {
    EVar(name: name, span: _) => name,
    EField(base: EVar(name: _, span: _), name: name, span: _) => name,
    _ => "",
  }
  return match directProtocolTarget(name: sourceName, selected: selected, tenv: tenv) {
    Some(target) => protocolCallee(key: target.key, symbol: target.symbol, span: span, tenv: tenv),
    None => lowerCodegenExpr(e: callee, tenv: tenv),
  }
}

type ProtocolTarget = ProtocolTarget(key: String, symbol: String)

function directProtocolTarget(
  name: String,
  selected: Ty,
  tenv: TypeEnv,
): Option<ProtocolTarget> {
  return match selected {
    TFun(params: [LabeledValue(_, subject)], ret: _) => if (isUnaryProtocolName(name: name) == Yes
      && unaryProtocolSubject(name: name, subject: subject, tenv: tenv) == Yes) {
      produce Some(ProtocolTarget(key: unaryProtocolKey(method: name, subject: subject), symbol: unaryProtocolSymbol(method: name, subject: subject)))
    } else {
      produce None
    },
    TFun(params: [LabeledValue(_, left), LabeledValue(_, right)], ret: _) => if (isOperatorMethodName(name: name) == Yes
      && eitherNominalOperatorType(left: left, right: right, tenv: tenv) == Yes) {
      produce Some(ProtocolTarget(key: operatorTypeKey(method: name, left: left, right: right), symbol: operatorSymbol(method: name, left: left, right: right)))
    } else {
      produce None
    },
    _ => None,
  }
}

/// Protocol declarations use signature-stable private names whenever their
/// call sites are type-directed. Option is a built-in presence type rather
/// than a nominal declaration, but its `toBool` implementation is still an
/// ordinary Uno function and therefore follows the same naming contract.
function unaryProtocolSubject(name: String, subject: Ty, tenv: TypeEnv): Pred {
  if (nominalOperatorType(t: subject, tenv: tenv) == Yes) {
    return Yes
  } else if (name == "toBool" && match subject { TOption(item: _) => true, _ => false }) {
    return Yes
  } else {
    return No
  }
}

function lowerTruthiness(e: Expr, tenv: TypeEnv): Expr {
  let found = synthExpr(e: e, tenv: tenv)
  let lowered = lowerCodegenExpr(e: e, tenv: tenv)
  return if (unaryProtocolSubject(name: "toBool", subject: found, tenv: tenv) == Yes) {
    produce match lookupUnaryProtocol(method: "toBool", subject: found, tenv: tenv) {
      TFun(params: _, ret: TBool) => ECall(callee: unaryProtocolCallee(
          method: "toBool",
          subject: found,
          span: exprSpan(e: e),
          tenv: tenv,
        ), args: [LabeledValue(label: Some("of"), value: lowered)], span: exprSpan(e: e)),
      _ => lowered,
    }
  } else {
    produce lowered
  }
}

function lowerCodegenUnary(op: UnaOp, operand: Expr, span: Span, tenv: TypeEnv): Expr {
  let found = synthExpr(e: operand, tenv: tenv)
  if (op == UBorrow) {
    // The borrow is part of the explicit host-call ABI. Eligibility checking
    // proves it is a direct matching extern argument; codegen must still see
    // the node so it can derive the ephemeral raw address from the owner.
    return EUnary(
      op: op,
      operand: lowerCodegenExpr(e: operand, tenv: tenv),
      span: span,
    )
  } else if (op == UNot) {
    return EUnary(op: op, operand: lowerTruthiness(e: operand, tenv: tenv), span: span)
  } else if (match operand {
    EInt(value: _, span: _) => true,
    EFloat(value: _, span: _) => true,
    _ => false,
  }) {
    // A leading sign is part of a numeric literal's value. It is contextual
    // (for example `let value: I32 = -7`) and must not become a call to Int's
    // checked runtime `neg` protocol merely because the unsigned token first
    // synthesizes as Int.
    return EUnary(
      op: op,
      operand: lowerCodegenExpr(e: operand, tenv: tenv),
      span: span,
    )
  } else {
    return match lookupUnaryProtocol(method: "neg", subject: found, tenv: tenv) {
      TFun(params: _, ret: _) => ECall(callee: unaryProtocolCallee(
          method: "neg",
          subject: found,
          span: span,
          tenv: tenv,
        ), args: [LabeledValue(label: Some("of"), value: lowerCodegenExpr(e: operand, tenv: tenv))], span: span),
      _ => EUnary(
        op: op,
        operand: lowerCodegenExpr(e: operand, tenv: tenv),
        span: span,
      ),
    }
  }
}

function lowerCodegenBinary(
  op: BinOp,
  left: Expr,
  right: Expr,
  span: Span,
  tenv: TypeEnv,
): Expr {
  let rightTenv = shortCircuitRightTypeEnv(op: op, left: left, tenv: tenv)
  let loweredLeft = if (op == OpAnd || op == OpOr) {
    produce lowerTruthiness(e: left, tenv: tenv)
  } else {
    produce lowerCodegenExpr(e: left, tenv: tenv)
  }
  let loweredRight = if (op == OpAnd || op == OpOr) {
    produce lowerTruthiness(e: right, tenv: rightTenv)
  } else {
    produce lowerCodegenExpr(e: right, tenv: rightTenv)
  }
  let leftTy = synthExpr(e: left, tenv: tenv)
  let rightTy = synthExpr(e: right, tenv: rightTenv)
  return match lookupOperatorType(op: op, left: leftTy, right: rightTy, tenv: tenv) {
    TFun(params: _, ret: _) => match binaryMethodName(op: op) {
      None => EBinary(op: op, left: loweredLeft, right: loweredRight, span: span),
      Some(method) => {
        let call = ECall(callee: protocolCallee(
            key: operatorTypeKey(method: method, left: leftTy, right: rightTy),
            symbol: operatorSymbol(method: method, left: leftTy, right: rightTy),
            span: span,
            tenv: tenv,
          ), args: [LabeledValue(label: Some("left"), value: loweredLeft), LabeledValue(label: Some("right"), value: loweredRight)], span: span)
        produce if (op == OpNe) {
          produce EUnary(op: UNot, operand: call, span: span)
        } else {
          produce call
        }
      },
    },
    _ => EBinary(op: op, left: loweredLeft, right: loweredRight, span: span),
  }
}

function unaryProtocolCallee(method: String, subject: Ty, span: Span, tenv: TypeEnv): Expr {
  return protocolCallee(key: unaryProtocolKey(method: method, subject: subject), symbol: unaryProtocolSymbol(method: method, subject: subject), span: span, tenv: tenv)
}

function protocolCallee(key: String, symbol: String, span: Span, tenv: TypeEnv): Expr {
  return match lookupKnown(tenv: tenv, name: key) {
    KStr(value: moduleAlias) => if (string.length(of: moduleAlias) > 0) {
      produce EField(
        base: EVar(name: moduleAlias, span: span),
        name: symbol,
        span: span,
      )
    } else {
      produce EVar(name: symbol, span: span)
    },
    _ => EVar(name: symbol, span: span),
  }
}







function importedFunctionKey(moduleAlias: String, name: String): String {
  return "__uno_imported_function_" + moduleAlias + "_" + name
}

function importedInvokedKey(moduleAlias: String, name: String): String {
  return importedFunctionKey(moduleAlias: moduleAlias, name: name) + "#invoked"
}

function constructorAccessKey(moduleAlias: String, name: String): String {
  return "__uno_constructor_access_" + moduleAlias + "_" + name
}

function bareConstructorAccessKey(name: String): String {
  return "__uno_bare_constructor_access_" + name
}

function privatePatternConstructorKey(typeName: String, name: String): String {
  return "__uno_private_pattern_constructor_" + typeName + "#" + name
}

function namedConstructorImportKey(moduleAlias: String, name: String): String {
  return "__uno_named_constructor_import_" + moduleAlias + "#" + name
}

function explicitConstructorImportKey(name: String): String {
  return "__uno_explicit_constructor_import_" + name
}

function privateFieldAccessKey(typeName: String, fieldName: String): String {
  return "__uno_private_field_" + typeName + "_" + fieldName
}

/// Internal identity for a nominal type declared by an imported module. Source
/// syntax deliberately stays unqualified (`Config`); the owner is retained in
/// `Ty` so unrelated modules cannot share field privacy or constructor sets.
function importedNominalName(moduleAlias: String, name: String): String {
  return if (nominalIsQualified(name: name) == Yes) { produce name } else { produce moduleAlias + "::" + name }
}


/// Map an imported lowered protocol target back to its declared export using
/// the same signature keys as protocol binding. Runtime implementations expose
/// that source export; source implementations expose the lowered target.
export function importedProtocolSourceName(home: String, target: String, functions: List<ImportedFunction>): Option<String> {
  return match functions {
    [] => None,
    [fn, ...rest] => {
      let selected = if (fn.moduleAlias != "" && fn.protocolModuleAlias == home) {
        produce match importedParamTypes(params: fn.params, generics: fn.generics) {
          [subject] => isUnaryProtocolName(name: fn.name) == Yes && unaryProtocolSymbol(method: fn.name, subject: subject) == target,
          [left, right] => isOperatorMethodName(name: fn.name) == Yes && operatorSymbol(method: fn.name, left: left, right: right) == target,
          _ => false,
        }
      } else { produce false }
      produce selected ? Some(fn.name) : importedProtocolSourceName(home: home, target: target, functions: rest)
    },
  }
}



function bindImportedFunctions(
  functions: List<ImportedFunction>,
  tenv: TypeEnv,
): TypeEnv {
  return bindImportedFunctionsGo(
    functions: functions,
    tenv: tenv,
  )
}

function bindImportedFunctionsGo(
  functions: List<ImportedFunction>,
  tenv: TypeEnv,
): TypeEnv {
  return match functions {
    [] => tenv,
    [fn, ...rest] => {
      let fnTy = TFun(params: list.map(over: (fn.params), transform: (param: LabeledValue<TypeExpr>) => LabeledValue(label: param.label, value: importedTypeExprToTy(te: param.value, generics: (fn.generics)))), ret: importedTypeExprToTy(
          te: fn.ret,
          generics: fn.generics,
        ))
      let shapeEnv = if (fn.isShape == Yes) {
        let typeName = importedNominalName(moduleAlias: fn.moduleIdentity, name: importedReturnTypeName(ret: fn.ret))
        let key = typeSchemaName(typeName: typeName)
        let accessible = fn.moduleAlias != "" && fn.privateFields == [] && hasTyBinding(tenv: tenv, name: namedConstructorImportKey(moduleAlias: fn.protocolModuleAlias, name: fn.name)) == Yes
        produce match lookupKnown(tenv: tenv, name: key) {
          KStr(value: _) => tenv,
          _ => bindTyKnown(tenv: tenv, name: key, ty: fnTy, known: accessible ? KStr(value: fn.name) : KUnknown),
        }
      } else { produce tenv }
      produce if (fn.moduleAlias == "") {
        produce bindImportedFunctionsGo(
          functions: rest,
          tenv: bindImportedPrivateFields(names: fn.privateFields, typeName: importedReturnTypeName(ret: fn.ret), tenv: shapeEnv),
        )
      } else {
      let memberTy = if (fn.isValue == Yes || (fn.isConstructor == Yes && fn.params == [])) {
        produce importedTypeExprToTy(
          te: fn.ret,
          generics: fn.generics,
        )
      } else {
        produce fnTy
      }
      let withProtocolModule = if (
        moduleBindsHas(binds: shapeEnv.moduleBinds, name: fn.protocolModuleAlias, path: fn.moduleIdentity) == Yes
      ) {
        produce shapeEnv
      } else {
        produce bindTy(tenv: shapeEnv, name: fn.protocolModuleAlias, ty: TModule(path: fn.moduleIdentity))
      }
      let withMember = bindTy(
        tenv: withProtocolModule,
        name: importedFunctionKey(moduleAlias: fn.moduleAlias, name: fn.name),
        ty: memberTy,
      )
      let base = match fn.invokedParams {
        Some(names) => bindTy(tenv: withMember, name: importedInvokedKey(moduleAlias: fn.moduleAlias, name: fn.name), ty: TRecord(fields: list.map(over: names, transform: (name: String) => NamedValue(name: name, value: TUnit)))),
        None => withMember,
      }
      // A private constructor reached through another import must not displace an
      // accessible bare one, whatever the import order.
      let shadowsAccessibleBareConstructor = fn.isConstructor == Yes && fn.privateFields != [] && hasTyBinding(tenv: tenv, name: bareConstructorAccessKey(name: fn.name)) == Yes && match lookupKnown(tenv: tenv, name: bareConstructorAccessKey(name: fn.name)) { KBool(value: LitFalse) => true, _ => false }
      // Only an explicitly named constructor import owns the bare spelling.
      let explicitHere = fn.moduleAlias == fn.protocolModuleAlias && hasTyBinding(tenv: tenv, name: namedConstructorImportKey(moduleAlias: fn.protocolModuleAlias, name: fn.name)) == Yes
      let yieldsToExplicitImport = fn.isConstructor == Yes && explicitHere == false && hasTyBinding(tenv: tenv, name: explicitConstructorImportKey(name: fn.name)) == Yes
      let keepsBareConstructor = shadowsAccessibleBareConstructor || yieldsToExplicitImport
      let constructorAccess = if (fn.isConstructor == Yes) {
        let hidden = match fn.privateFields { [] => false, _ => true }
        let qualified = bindTyKnown(
          tenv: base,
          name: constructorAccessKey(moduleAlias: fn.moduleAlias, name: fn.name),
          ty: memberTy,
          known: KBool(value: hidden ? LitTrue : LitFalse),
        )
        let bare = if (keepsBareConstructor) { produce qualified } else {
          produce bindTyKnown(
            tenv: qualified,
            name: bareConstructorAccessKey(name: fn.name),
            ty: memberTy,
            known: KBool(value: hidden ? LitTrue : LitFalse),
          )
        }
        produce if (hidden) {
          let owner = importedNominalName(moduleAlias: fn.moduleIdentity, name: importedReturnTypeName(ret: fn.ret))
          produce bindTy(tenv: bare, name: privatePatternConstructorKey(typeName: owner, name: fn.name), ty: TBool)
        } else { produce bare }
      } else {
        produce base
      }
      let withPrivateFields = bindImportedPrivateFields(
        names: fn.privateFields,
        typeName: match importedReturnTypeName(ret: fn.ret) {
          "" => "",
          typeName => importedNominalName(
            moduleAlias: fn.moduleIdentity,
            name: typeName,
          ),
        },
        tenv: constructorAccess,
      )
      // Constructors are unqualified in Uno patterns. Preserve their imported
      // payload schema so linear fields do not degrade to THole at a module
      // boundary.
      let visible = if (util.isUpperIdent(name: fn.name) == Yes && keepsBareConstructor == false) {
        produce bindTy(
          tenv: withPrivateFields,
          name: fn.name,
          ty: match fn.params {
            [] => importedTypeExprToTy(
              te: fn.ret,
              generics: fn.generics,
            ),
            _ => fnTy,
          },
        )
      } else {
        produce withPrivateFields
      }
      let protocol = match importedParamTypes(
        params: fn.params,
        generics: fn.generics,
      ) {
        [subject] => if (isUnaryProtocolName(name: fn.name) == Yes) {
          produce bindTyKnown(
            tenv: visible,
            name: unaryProtocolKey(method: fn.name, subject: subject),
            ty: fnTy,
            known: KStr(value: fn.protocolModuleAlias),
          )
        } else {
          produce visible
        },
        [left, right] => if (isOperatorMethodName(name: fn.name) == Yes) {
          produce markHasOperators(tenv: bindTyKnown(
            tenv: visible,
            name: operatorTypeKey(method: fn.name, left: left, right: right),
            ty: fnTy,
            known: KStr(value: fn.protocolModuleAlias),
          ))
        } else {
          produce visible
        },
        _ => visible,
      }
      produce bindImportedFunctionsGo(
        functions: rest,
        tenv: bindImportedCtorSet(fn: fn, tenv: protocol),
      )
      }
    },
  }
}

function bindImportedCtorSet(fn: ImportedFunction, tenv: TypeEnv): TypeEnv {
  if (fn.isConstructor == No) {
    return tenv
  }
  return bindExhaustNamedConstructor(name: fn.name, typeName: importedNominalName(moduleAlias: fn.moduleIdentity, name: importedReturnTypeName(ret: fn.ret)), tenv: tenv)
}

function bindExhaustNamedConstructor(name: String, typeName: String, tenv: TypeEnv): TypeEnv {
  let key = importedCtorSetName(typeName: typeName)
  let known = match lookupTy(tenv: tenv, name: key) { TRecord(fields: fields) => fields, _ => [] }
  return match list.find(in: recordFieldNames(fields: known), item: name) {
    Some(_) => tenv,
    None => bindTy(tenv: tenv, name: key, ty: TRecord(fields: list.append(item: NamedValue(name: name, value: THole), onto: known))),
  }
}

function importedParamTypes(
  params: List<LabeledValue<TypeExpr>>,
  generics: List<String>,
): List<Ty> {
  return match params {
    [] => [],
    [param, ...rest] => list.prepend(
      item: importedTypeExprToTy(
        te: param.value,
        generics: generics,
      ),
      onto: importedParamTypes(
        params: rest,
        generics: generics,
      ),
    ),
  }
}

function importedReturnTypeName(ret: TypeExpr): String {
  return match ret {
    TENamed(name: name, args: _, linear: _) => name,
    _ => "",
  }
}

function bindImportedPrivateFields(
  names: List<String>,
  typeName: String,
  tenv: TypeEnv,
): TypeEnv {
  if (typeName == "") {
    return tenv
  } else {
    return match names {
      [] => tenv,
      [name, ...rest] => bindImportedPrivateFields(
        names: rest,
        typeName: typeName,
        tenv: bindTyKnown(
          tenv: tenv,
          name: privateFieldAccessKey(typeName: typeName, fieldName: name),
          ty: TBool,
          known: KBool(value: LitTrue),
        ),
      ),
    }
  }
}

/// Preserve the canonical import path in the type environment. Module member
/// signatures are keyed by path, so plain and explicitly aliased imports have
/// identical checking behavior.
function bindImportTypes(imports: List<Import>, tenv: TypeEnv): TypeEnv {
  return match imports {
    [] => tenv,
    [imp, ...rest] => bindImportTypes(
      imports: rest,
      tenv: match imp {
        ImpPlain(path: path, span: _) => bindTy(
          tenv: tenv,
          name: moduleAliasFromPath(path: path),
          ty: TModule(path: path),
        ),
        ImpAlias(path: path, name: name, span: _) => bindTy(
          tenv: tenv,
          name: name,
          ty: TModule(path: path),
        ),
        ImpNamed(path: path, items: items, span: _) => {
          let alias = nameRoles.protocolModuleAlias(importPath: path)
          produce list.fold(over: items, from: tenv, with: (environment: TypeEnv, item: ImportItem) => if (item.isType == Yes) {
            produce environment
          } else {
            produce bindTy(tenv: bindTy(tenv: environment, name: namedConstructorImportKey(moduleAlias: alias, name: item.name), ty: TBool), name: explicitConstructorImportKey(name: item.name), ty: TBool)
          })
        },
      },
    ),
  }
}

/// Host modules::parse_import_spec: every import path needs a known scheme.
function checkImportSchemes(imports: List<Import>, diags: List<Diagnostic>): List<Diagnostic> {
  return match imports {
    [] => diags,
    [imp, ...rest] => {
      let path = importPathOf(imp: imp)
      let span = importSpanOf(imp: imp)
      let next = if (importHasScheme(path: path) == Yes) {
        produce if (util.startsWith(s: path, prefix: "file:") == Yes
          && util.endsWith(s: path, suffix: ".uno") == No) {
          produce list.append(
            item: diag.errorHint(
              code: "E0502",
              span: span,
              message: "invalid import `" + path + "`: file: path must include the `.uno` extension (`file:./http.uno`)",
              hint: "examples: `uno:list`, `web:crypto`, `posix:io`, `pkg:formats/xml`, `file:./http.uno`",
            ),
            onto: diags,
          )
        } else if (util.startsWith(s: path, prefix: "file:") == No && importNameIsCanonical(path: path) == No) {
          produce list.append(
            item: diag.errorHint(
              code: "E0502",
              span: span,
              message: "invalid import `" + path + "`: a module name is lowercase segments separated by `/`, without `.` or `..` segments or a `.uno` suffix",
              hint: "examples: `uno:list`, `web:crypto`, `posix:io`, `pkg:formats/xml`, `file:./http.uno`",
            ),
            onto: diags,
          )
        } else {
          produce diags
        }
      } else {
        produce list.append(
          item: diag.errorHint(
            code: "E0502",
            span: span,
            message: "invalid import `" + path + "`: imports must use a supported scheme (`uno:…`, `web:…`, `posix:…`, `pkg:…`, or `file:…`)",
            hint: "examples: `uno:list`, `web:crypto`, `posix:io`, `pkg:formats/xml`, `file:./http.uno`",
          ),
          onto: diags,
        )
      }
      produce checkImportSchemes(imports: rest, diags: next)
    },
  }
}

function importPathOf(imp: Import): String {
  return match imp {
    ImpPlain(path: path, span: _) => path,
    ImpAlias(path: path, name: _, span: _) => path,
    ImpNamed(path: path, items: _, span: _) => path,
  }
}

function importSpanOf(imp: Import): Span {
  return match imp {
    ImpPlain(path: _, span: span) => span,
    ImpAlias(path: _, name: _, span: span) => span,
    ImpNamed(path: _, items: _, span: span) => span,
  }
}

function importNameIsCanonical(path: String): Pred {
  return list.fold(over: ["uno:", "web:", "posix:", "pkg:"], from: No, with: (found: Pred, scheme: String) =>
    found == Yes ? Yes : util.hasCanonicalModuleName(path: path, scheme: scheme))
}

function importHasScheme(path: String): Pred {
  if (util.startsWith(s: path, prefix: "uno:") == Yes) {
    return Yes
  } else if (util.startsWith(s: path, prefix: "web:") == Yes) {
    return Yes
  } else if (util.startsWith(s: path, prefix: "posix:") == Yes) {
    return Yes
  } else if (util.startsWith(s: path, prefix: "pkg:") == Yes) {
    return Yes
  } else if (util.startsWith(s: path, prefix: "file:") == Yes) {
    return Yes
  } else {
    return No
  }
}

/// Omitted-return functions see only earlier declarations (§3.6). An unannotated
/// module `let` also sees later declarations with a complete interface.
function bindDeclTypes(decls: List<Decl>, tenv: TypeEnv): TypeEnv {
  let inferred = list.fold(over: decls, from: [], with: (found: List<Decl>, d: Decl) => declTypeIsInferred(d: d) == Yes ? list.prepend(item: d, onto: found) : found)
  if (inferred == []) {
    return list.fold(over: decls, from: tenv, with: (env: TypeEnv, d: Decl) => bindDeclType(d: d, tenv: env))
  }
  let complete = bindCompleteInterfaces(decls: decls, tenv: tenv, cutoffs: [])
  let bound = bindDeclTypesInOrder(decls: decls, tenv: tenv, ahead: complete.env, cutoff: tenv.nextIdentity, cutoffs: list.reverse(of: complete.cutoffs), completeEnd: complete.env.nextIdentity)
  let holes = list.fold(over: inferred, from: No, with: (found: Pred, d: Decl) => found == Yes ? Yes : declTypeHasHole(d: d, tenv: bound))
  return holes == Yes ? reviseInferredLets(lets: inferred, tenv: bound, budget: match list.length(of: inferred) { Ok(n) => n, Err(_) => 0 }) : bound
}

function declTypeIsInferred(d: Decl): Pred {
  return match d {
    DLet(name: _, linear: _, ty: None, value: _, exported: _, span: _) => Yes,
    _ => No,
  }
}

function declHasCompleteInterface(d: Decl): Pred {
  return match d {
    DLet(name: _, linear: _, ty: None, value: _, exported: _, span: _) => No,
    DFunction(name: _, generics: _, params: _, ret: TEHole, body: _, exported: _, isAsync: _, span: _) => No,
    _ => Yes,
  }
}

function declTypeHasHole(d: Decl, tenv: TypeEnv): Pred {
  return match d {
    DLet(name: name, linear: _, ty: _, value: _, exported: _, span: _) => typeHasHole(ty: lookupTy(tenv: tenv, name: name)),
    _ => No,
  }
}

type CompleteInterfaces = CompleteInterfaces(env: TypeEnv, cutoffs: List<Int>)

function bindCompleteInterfaces(decls: List<Decl>, tenv: TypeEnv, cutoffs: List<Int>): CompleteInterfaces {
  return match decls {
    [] => CompleteInterfaces(env: tenv, cutoffs: cutoffs),
    [d, ...rest] => if (declHasCompleteInterface(d: d) == Yes) {
      let next = bindDeclType(d: d, tenv: tenv)
      produce bindCompleteInterfaces(decls: rest, tenv: next, cutoffs: list.prepend(item: next.nextIdentity, onto: cutoffs))
    } else {
      produce bindCompleteInterfaces(decls: rest, tenv: tenv, cutoffs: cutoffs)
    },
  }
}

/// Omitted-return functions still use the source-prefix environment, not `ahead`.
function bindDeclTypesInOrder(decls: List<Decl>, tenv: TypeEnv, ahead: TypeEnv, cutoff: Int, cutoffs: List<Int>, completeEnd: Int): TypeEnv {
  return match decls {
    [] => tenv,
    [DLet(name: name, linear: _, ty: None, value: value, exported: _, span: _), ...rest] => {
      let ty = synthExpr(e: value, tenv: ahead)
      produce bindDeclTypesInOrder(decls: rest, tenv: bindTy(tenv: tenv, name: name, ty: ty), ahead: bindTy(tenv: ahead, name: name, ty: ty), cutoff: cutoff, cutoffs: cutoffs, completeEnd: completeEnd)
    },
    [d, ...rest] => {
      let next = bindDeclType(d: d, tenv: tenv)
      produce if (declHasCompleteInterface(d: d) == No) {
        let updated = TypeEnv(
          q0: overlayInferredFunction(source: next.q0, target: ahead.q0, start: tenv.nextIdentity, cutoff: cutoff, completeEnd: completeEnd),
          q1: overlayInferredFunction(source: next.q1, target: ahead.q1, start: tenv.nextIdentity, cutoff: cutoff, completeEnd: completeEnd),
          q2: overlayInferredFunction(source: next.q2, target: ahead.q2, start: tenv.nextIdentity, cutoff: cutoff, completeEnd: completeEnd),
          q3: overlayInferredFunction(source: next.q3, target: ahead.q3, start: tenv.nextIdentity, cutoff: cutoff, completeEnd: completeEnd),
          moduleBinds: ahead.moduleBinds,
          shadowsInt: ahead.shadowsInt,
          hasOperators: ahead.hasOperators == Yes || next.hasOperators == Yes ? Yes : No,
          nextIdentity: ahead.nextIdentity,
        )
        produce bindDeclTypesInOrder(decls: rest, tenv: next, ahead: updated, cutoff: cutoff, cutoffs: cutoffs, completeEnd: completeEnd)
      } else {
        produce match cutoffs {
          [end, ...remaining] => bindDeclTypesInOrder(decls: rest, tenv: next, ahead: ahead, cutoff: end, cutoffs: remaining, completeEnd: completeEnd),
          [] => panic("missing complete interface cutoff"),
        }
      }
    },
  }
}

function overlayInferredFunction(source: TypeBindQuad, target: TypeBindQuad, start: Int, cutoff: Int, completeEnd: Int): TypeBindQuad {
  return TypeBindQuad(
    b0: overlayInferredBindings(source: source.b0, target: target.b0, start: start, cutoff: cutoff, completeEnd: completeEnd),
    b1: overlayInferredBindings(source: source.b1, target: target.b1, start: start, cutoff: cutoff, completeEnd: completeEnd),
    b2: overlayInferredBindings(source: source.b2, target: target.b2, start: start, cutoff: cutoff, completeEnd: completeEnd),
    b3: overlayInferredBindings(source: source.b3, target: target.b3, start: start, cutoff: cutoff, completeEnd: completeEnd),
  )
}

function overlayInferredBindings(source: List<TypeBind>, target: List<TypeBind>, start: Int, cutoff: Int, completeEnd: Int): List<TypeBind> {
  return match source {
    [b, ...rest] => if (b.identity >= start) {
      let older = overlayInferredBindings(source: rest, target: target, start: start, cutoff: cutoff, completeEnd: completeEnd)
      let binding = TypeBind(name: b.name, state: b.state, known: b.known, undeterminedParam: b.undeterminedParam, identity: completeEnd)
      // The rare shared key (e.g. an overload) must retain source order.
      produce match lookupBindingIdentityNative(binds: older, name: b.name) {
        Some(id) => id >= cutoff && id < completeEnd
          ? insertBehindCompleteInterfaces(binds: older, binding: binding, cutoff: cutoff, completeEnd: completeEnd)
          : list.prepend(item: binding, onto: older),
        None => list.prepend(item: binding, onto: older),
      }
    } else {
      produce target
    },
    [] => target,
  }
}

function insertBehindCompleteInterfaces(binds: List<TypeBind>, binding: TypeBind, cutoff: Int, completeEnd: Int): List<TypeBind> {
  return match binds {
    [b, ...rest] => b.identity >= cutoff && (b.identity < completeEnd || b.name != binding.name)
      ? list.prepend(item: b, onto: insertBehindCompleteInterfaces(binds: rest, binding: binding, cutoff: cutoff, completeEnd: completeEnd))
      : list.prepend(item: binding, onto: binds),
    [] => [binding],
  }
}

/// Run last to first so forward-reference chains resolve in one pass; the `let`
/// count bounds the passes.
function reviseInferredLets(lets: List<Decl>, tenv: TypeEnv, budget: Int): TypeEnv {
  if (budget <= 0) {
    return tenv
  }
  let next = list.fold(over: lets, from: tenv, with: (env: TypeEnv, d: Decl) => match d {
    DLet(name: name, linear: _, ty: None, value: value, exported: _, span: _) => {
      // An unresolved self-reference is not evidence for another layer of its own type.
      let prior = lookupTy(tenv: env, name: name)
      let scope = if (typeHasHole(ty: prior) == Yes && exprCapturesName(e: value, name: name, bound: []) == Yes) {
        produce bindTy(tenv: env, name: name, ty: THole)
      } else {
        produce env
      }
      produce bindTy(tenv: env, name: name, ty: synthExpr(e: value, tenv: scope))
    },
    _ => env,
  })
  let changed = list.fold(over: lets, from: No, with: (found: Pred, d: Decl) => found == Yes ? Yes : declTypeChanged(d: d, before: tenv, after: next))
  return changed == Yes ? reviseInferredLets(lets: lets, tenv: next, budget: match budget - 1 { Ok(n) => n, Err(_) => 0 }) : next
}

function declTypeChanged(d: Decl, before: TypeEnv, after: TypeEnv): Pred {
  return match d {
    DLet(name: name, linear: _, ty: _, value: _, exported: _, span: _) => typeDisplay(t: lookupTy(tenv: before, name: name)) == typeDisplay(t: lookupTy(tenv: after, name: name)) ? No : Yes,
    _ => No,
  }
}

function completeTypeExpr(ty: TypeExpr): Pred {
  return match ty {
    TEHole => No,
    TEVoid => Yes,
    TENamed(name: _, args: args, linear: _) => completeTypeExprs(types: args),
    TERecord(fields: fields) => completeTypeExprs(types: list.map(over: fields, transform: (field: NamedValue<TypeExpr>) => field.value)),
    TEFun(params: params, ret: ret) => completeTypeExprs(types: ast.functionTypeParameterTypes(params: params)) == Yes && completeTypeExpr(ty: ret) == Yes ? Yes : No,
  }
}

function completeTypeExprs(types: List<TypeExpr>): Pred {
  return match types {
    [] => Yes,
    [ty, ...rest] => completeTypeExpr(ty: ty) == Yes ? completeTypeExprs(types: rest) : No,
  }
}

/// Declared generic variables retain their existing semantics. This predicate
/// closes THole erasure only; it does not establish call-generic provenance.
function typeHasHole(ty: Ty): Pred {
  return match ty {
    THole => Yes,
    _ => {
      let parts = match ty {
        TApplied(name: _, args: args) => args,
        TOption(item: item) | TList(item: item) => [item],
        TResult(ok: ok, err: err) | TAsyncResult(ok: ok, err: err) => [ok, err],
        TRecord(fields: fields) => recordFieldTypes(fields: fields),
        TFun(params: params, ret: ret) => list.prepend(item: ret, onto: parameterTypes(params: params)),
        _ => [],
      }
      produce list.fold(over: parts, from: No, with: (found: Pred, part: Ty) => found == Yes ? Yes : typeHasHole(ty: part))
    },
  }
}

function functionReturnType(ret: TypeExpr, body: List<Expr>, params: List<Param>, generics: List<String>, tenv: TypeEnv): Ty {
  return match ret {
    TEHole => synthReturnLast(items: body, tenv: bindParamTys(params: params, tenv: bindGenericParams(generics: generics, tenv: tenv))),
    _ => teToTyInEnvWithGenerics(te: ret, generics: generics, tenv: tenv),
  }
}

function bindGenericParams(generics: List<String>, tenv: TypeEnv): TypeEnv {
  return match generics {
    [] => tenv,
    [name, ...rest] => bindGenericParams(generics: rest, tenv: bindTy(tenv: tenv, name: typeNameKey(name: name), ty: TVar(name))),
  }
}

function declaredFunctionScheme(name: String, generics: List<String>, params: List<Param>, tenv: TypeEnv): Ty {
  let paramTys = list.map(over: params, transform: (param: Param) => teToTyInEnvWithGenerics(te: param.ty, generics: generics, tenv: tenv))
  let own = match paramTys {
    [left, right] => isOperatorMethodName(name: name) == Yes ? lookupTy(tenv: tenv, name: operatorTypeKey(method: name, left: left, right: right)) : THole,
    [subject] => isUnaryProtocolName(name: name) == Yes ? lookupTy(tenv: tenv, name: unaryProtocolKey(method: name, subject: subject)) : THole,
    _ => THole,
  }
  return match own {
    TFun(params: _, ret: _) => own,
    _ => lookupTy(tenv: tenv, name: name),
  }
}

function isComparisonMethodName(name: String): Pred {
  return if (name == "eq" || name == "lt" || name == "le" || name == "gt" || name == "ge") { produce Yes } else { produce No }
}

function checkProtocolDeclaration(name: String, generics: List<String>, params: List<Param>, declaredReturn: Ty, body: List<Expr>, tenv: TypeEnv, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  let comparison = match params {
    [left, right] => isComparisonMethodName(name: name) == Yes && declaredReturn != THole && declaredReturn != TNever && tyEq(a: declaredReturn, b: TBool) == No
      && eitherNominalOperatorType(left: teToTyInEnvWithGenerics(te: left.ty, generics: generics, tenv: tenv), right: teToTyInEnvWithGenerics(te: right.ty, generics: generics, tenv: tenv), tenv: tenv) == Yes,
    _ => false,
  }
  let checked = if (comparison) {
    produce list.append(item: diag.errorHint(
      code: "E0401",
      span: span,
      message: "`" + name + "` overload must return `Bool`, found `" + tyName(t: declaredReturn) + "`",
      hint: "comparison protocol methods (`eq`, `lt`, `le`, `gt`, `ge`) return `Bool`",
    ), onto: diags)
  } else {
    produce diags
  }
  return match params {
    [param] => if (name == "toBool" && isOptionTy(ty: teToTyInEnvWithGenerics(te: param.ty, generics: generics, tenv: tenv)) == Yes && toBoolIsPresence(params: params, body: body) == No) {
      produce list.append(item: diag.errorHint(
        code: "E0401",
        span: span,
        message: "`toBool` on `Option` must be the built-in presence conversion",
        hint: "`Some(_)` is true and `None` is false; Option truthiness narrowing relies on it",
      ), onto: checked)
    } else {
      produce checked
    },
    _ => checked,
  }
}

function bindDeclType(d: Decl, tenv: TypeEnv): TypeEnv {
  return match d {
    DFunction(name: name, generics: generics, params: params, ret: ret, body: body, exported: _, isAsync: _, span: _) => {
      let paramTys = list.map(over: params, transform: (param: Param) => teToTyInEnvWithGenerics(te: param.ty, generics: generics, tenv: tenv))
      let declaredTy = TFun(params: list.map(over: params, transform: (param: Param) => LabeledValue(label: Some(param.name), value: teToTyInEnvWithGenerics(te: param.ty, generics: generics, tenv: tenv))), ret: functionReturnType(ret: ret, body: body, params: params, generics: generics, tenv: tenv))
      let fnTy = match generics { [] => declaredTy, _ => generalizeTy(ty: declaredTy) }
      let withName = bindTy(tenv: tenv, name: name, ty: fnTy)
      let withBinary = match paramTys {
        [left, right] => if (isOperatorMethodName(name: name) == Yes) {
          produce markHasOperators(tenv: bindTy(
            tenv: withName,
            name: operatorTypeKey(method: name, left: left, right: right),
            ty: fnTy,
          ))
        } else {
          produce withName
        },
        _ => withName,
      }
      let withUnary = match paramTys {
        [subject] => if (isUnaryProtocolName(name: name) == Yes) {
          produce bindTy(
            tenv: withBinary,
            name: unaryProtocolKey(method: name, subject: subject),
            ty: fnTy,
          )
        } else {
          produce withBinary
        },
        _ => withBinary,
      }
      // Truthiness narrowing is sound only for a `toBool` that is exactly presence.
      produce match paramTys {
        [TNamed(typeName)] => if (name == "toBool" && toBoolIsPresence(params: params, body: body) == Yes) {
          produce bindTyKnown(tenv: withUnary, name: presenceToBoolKey(typeName: typeName), ty: TBool, known: KStr(value: "presence"))
        } else {
          produce withUnary
        },
        _ => withUnary,
      }
    },
    DLet(name: name, linear: _, ty: ty, value: value, exported: _, span: _) => match ty {
      Some(t) => bindTyState(
        tenv: tenv,
        name: name,
        ty: teToTyInEnv(te: t, tenv: tenv),
        known: KUnknown,
        undeterminedParam: No,
      ),
      None => bindTy(tenv: tenv, name: name, ty: synthExpr(e: value, tenv: tenv)),
    },
    DTypeEquation(name: _, linear: _, generics: _, rhs: _, exported: _, span: _) => tenv,
    DTypeSubset(
      name: name,
      linear: _,
      generics: _,
      constructors: constructors,
      parent: parent,
      exported: _,
      span: _,
    ) => {
      let withMetadata = bindTy(
        tenv: tenv,
        name: typeSubsetName(typeName: name),
        ty: TRecord(fields: repeatNamedFields(names: constructors, typeName: parent)),
      )
      produce bindResidualSubset(
        tenv: withMetadata,
        parent: parent,
        constructors: constructors,
        subset: name,
      )
    },
    DExtern(path: _, fns: fns, span: _) => bindExternFnTypes(fns: fns, tenv: tenv),
    DExternTarget(path: _, target: _, body: body, span: _) => match body {
      ExternImplementations(_) => tenv,
      ExternDeclarations(
        types: types,
        functionTypes: functionTypes,
        constants: constants,
        callbacks: callbacks,
        functions: functions,
      ) =>
        bindExternStorageBorrowMetadata(
          types: types,
          tenv: bindExternFunctionOperationBorrowMetadata(
            functionTypes: functionTypes,
            allFunctionTypes: functionTypes,
            types: types,
            tenv: bindExternBorrowMetadata(
              functions: functions,
              types: types,
              functionTypes: functionTypes,
              tenv: bindExternCallbackTypes(
                callbacks: callbacks,
                tenv: bindExternConstantsTypes(
                  constants: constants,
                  tenv: bindExternFnTypes(
                    fns: externFunctionSignatures(
                      functionTypes: functionTypes,
                      acc: externStorageSignatures(
                        types: types,
                        acc: externCFunctionSignatures(functions: functions, acc: []),
                      ),
                    ),
                    tenv: bindExternFunctionTypeMetadata(
                      functionTypes: functionTypes,
                      tenv: bindExternTypeMetadata(types: types, tenv: tenv),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
    },
    DType(name: typeName, linear: _, generics: generics, ctors: ctors, exported: _, span: _) => {
      let nominalBase = if (typeName == "Int") {
        produce TypeEnv(
          q0: tenv.q0,
          q1: tenv.q1,
          q2: tenv.q2,
          q3: tenv.q3,
          moduleBinds: tenv.moduleBinds,
          shadowsInt: Yes,
          hasOperators: tenv.hasOperators,
          nextIdentity: tenv.nextIdentity,
        )
      } else {
        produce tenv
      }
      let constructors = bindCtorTypes(ctors: ctors, typeName: typeName, generics: generics, tenv: nominalBase)
      let withSchema = match ctors {
        [CtorShape(name: constructorName, fields: _)] => bindTyKnown(
          tenv: constructors,
          name: typeSchemaName(typeName: typeName),
          ty: lookupTy(tenv: constructors, name: constructorName),
          known: KStr(value: constructorName),
        ),
        _ => constructors,
      }
      let withCtors = bindTy(
        tenv: withSchema,
        name: typeCtorSetName(typeName: typeName),
        // Reuse the internal record carrier for a private list of constructor
        // names.  The key is inaccessible to source programs and the field
        // types are deliberately holes: only residual-match checking reads it.
        ty: TRecord(fields: list.map(over: (ctors), transform: (ctor: Ctor) => NamedValue(name: ctorName(c: ctor), value: THole))),
      )
      let withPresence = match presenceConstructorName(ctors: ctors) {
        None => withCtors,
        Some(constructorName) => bindTyKnown(
          tenv: withCtors,
          name: presenceTypeName(typeName: typeName),
          ty: lookupTy(tenv: withCtors, name: constructorName),
          known: KStr(value: constructorName),
        ),
      }
      produce withPresence
    },
    _ => tenv,
  }
}

function resolvedTypeName(name: String, tenv: TypeEnv): String {
  return match lookupTy(tenv: tenv, name: typeNameKey(name: name)) {
    TNamed(canonical) | TApplied(name: canonical, args: _) => canonical,
    _ => preludeNominalName(name: name),
  }
}

function externCarrierKey(typeName: String, field: String): String {
  return "__uno_extern_carrier_" + typeName + "_" + field
}

function externBorrowKey(functionName: String, parameter: String): String {
  return "__uno_extern_borrow_" + functionName + "_" + parameter
}

function externBorrowOffsetKey(functionName: String, parameter: String): String {
  return "__uno_extern_borrow_offset_" + functionName + "_" + parameter
}

function bindExternTypeMetadata(types: List<ExternType>, tenv: TypeEnv): TypeEnv {
  return match types {
    [] => tenv,
    [foreignType, ...rest] => {
      // An imported extern type is injected under its source name, but its identity
      // is the declaring module's.
      let nominal = resolvedTypeName(name: foreignType.local, tenv: tenv)
      // Whether a value of this host type can hold an object address (and so
      // carry a scoped borrow out of the call that produced it): TInt for an
      // Int carrier, TUnit for a known C arithmetic spelling, TBool for an
      // explicit object pointer/array/view, and TStr for a function pointer or
      // any other (unknown) typedef.
      let addressTy = match foreignType.carrier {
        Some(_) => TInt,
        // A C function-pointer spelling holds a code address, never an object
        // that `atBytes` could offset into.
        None => if (string.contains(of: foreignType.foreign, substring: "(*")) {
          produce TStr
        } else if (foreignType.view == Yes || string.contains(of: foreignType.foreign, substring: "*") || string.contains(of: foreignType.foreign, substring: "[")) {
          produce TBool
        } else if (cArithmeticSpelling(spelling: foreignType.foreign) == Yes) {
          produce TUnit
        } else {
          produce TStr
        },
      }
      let addressed = bindTy(
        tenv: bindTy(tenv: tenv, name: externAddressKey(typeName: foreignType.local), ty: addressTy),
        name: externAddressKey(typeName: nominal),
        ty: addressTy,
      )
      // Sibling extern blocks see a raw copy of this type; only the declaring
      // block records storage/view identity, so those keys are never unset.
      let withStorage = if (foreignType.storage == Yes) {
        produce bindTy(tenv: bindTy(tenv: addressed, name: externStorageKey(typeName: foreignType.local), ty: TBool), name: externStorageKey(typeName: nominal), ty: TBool)
      } else { produce addressed }
      let withAddress = if (foreignType.view == Yes) {
        produce bindTy(tenv: bindTy(tenv: withStorage, name: externViewKey(typeName: foreignType.local), ty: TBool), name: externViewKey(typeName: nominal), ty: TBool)
      } else { produce withStorage }
      let withCarrier = match foreignType.carrier {
        None => withAddress,
        Some(field) => bindTy(
          tenv: bindTy(
            tenv: bindTy(
              tenv: bindTy(
                tenv: bindTy(
                  tenv: bindExhaustNamedConstructor(name: foreignType.local, typeName: nominal, tenv: withAddress),
                  name: typeSchemaName(typeName: foreignType.local),
                  ty: TRecord(fields: [NamedValue(name: field, value: TInt)]),
                ),
                name: typeSchemaName(typeName: nominal),
                ty: TRecord(fields: [NamedValue(name: field, value: TInt)]),
              ),
              name: foreignType.local,
              ty: TFun(params: [LabeledValue(label: Some(field), value: TInt)], ret: TNamed(nominal)),
            ),
            name: externCarrierKey(typeName: foreignType.local, field: field),
            ty: TBool,
          ),
          name: externCarrierKey(typeName: nominal, field: field),
          ty: TBool,
        ),
      }
      produce bindExternTypeMetadata(types: rest, tenv: withCarrier)
    },
  }
}

function bindExternFunctionTypeMetadata(
  functionTypes: List<ExternFunctionType>,
  tenv: TypeEnv,
): TypeEnv {
  return match functionTypes {
    [] => tenv,
    [functionType, ...rest] => {
      // Marks a typed code-address capability for scoped-borrow provenance,
      // under both its source name and its nominal identity.
      let capability = TFun(params: [], ret: TUnit)
      let bound = bindTy(tenv: tenv, name: functionType.local, ty: TNamed(functionType.local))
      produce bindExternFunctionTypeMetadata(
        functionTypes: rest,
        tenv: bindTy(
          tenv: bindTy(tenv: bound, name: externAddressKey(typeName: functionType.local), ty: capability),
          name: externAddressKey(typeName: resolvedTypeName(name: functionType.local, tenv: tenv)),
          ty: capability,
        ),
      )
    },
  }
}

function bindExternCallbackTypes(
  callbacks: List<ExternCallback>,
  tenv: TypeEnv,
): TypeEnv {
  return match callbacks {
    [] => tenv,
    [callback, ...rest] => bindExternCallbackTypes(
      callbacks: rest,
      tenv: bindTy(
        tenv: tenv,
        name: callback.local,
        ty: TNamed(callback.functionType),
      ),
    ),
  }
}

function bindExternBorrowMetadata(
  functions: List<ExternCFunction>,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  tenv: TypeEnv,
): TypeEnv {
  return match functions {
    [] => tenv,
    [foreignFunction, ...rest] => {
      let fn = foreignFunction.signature
      let local = match fn.rename { Some(name) => name, None => fn.foreign }
      let withFunction = bindExternBorrowMappings(
        mappings: foreignFunction.parameters,
        params: fn.params,
        functionName: local,
        types: types,
        functionTypes: functionTypes,
        offsets: Yes,
        tenv: tenv,
      )
      produce bindExternBorrowMetadata(
        functions: rest,
        types: types,
        functionTypes: functionTypes,
        tenv: withFunction,
      )
    },
  }
}

function bindExternStorageBorrowMetadata(
  types: List<ExternType>,
  tenv: TypeEnv,
): TypeEnv {
  return match types {
    [] => tenv,
    [foreignType, ...rest] => bindExternStorageBorrowMetadata(
      types: rest,
      tenv: bindExternStorageOperationBorrowMetadata(
        operations: foreignType.operations,
        tenv: tenv,
      ),
    ),
  }
}

function bindExternFunctionOperationBorrowMetadata(
  functionTypes: List<ExternFunctionType>,
  allFunctionTypes: List<ExternFunctionType>,
  types: List<ExternType>,
  tenv: TypeEnv,
): TypeEnv {
  return match functionTypes {
    [] => tenv,
    [functionType, ...rest] => bindExternFunctionOperationBorrowMetadata(
      functionTypes: rest,
      allFunctionTypes: allFunctionTypes,
      types: types,
      tenv: bindExternFunctionOperationBorrowList(
        operations: functionType.operations,
        types: types,
        functionTypes: allFunctionTypes,
        tenv: tenv,
      ),
    ),
  }
}

function bindExternFunctionOperationBorrowList(
  operations: List<ExternFunctionOperation>,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  tenv: TypeEnv,
): TypeEnv {
  return match operations {
    [] => tenv,
    [operation, ...rest] => {
      let signature = externFunctionOperationSignature(operation: operation)
      let local = match signature.rename { Some(name) => name, None => signature.foreign }
      produce bindExternFunctionOperationBorrowList(
        operations: rest,
        types: types,
        functionTypes: functionTypes,
        tenv: bindExternBorrowMappings(
          mappings: externFunctionOperationParameters(operation: operation),
          params: signature.params,
          functionName: local,
          types: types,
          functionTypes: functionTypes,
          offsets: Yes,
          tenv: tenv,
        ),
      )
    },
  }
}

function bindExternStorageOperationBorrowMetadata(
  operations: List<ExternStorageOperation>,
  tenv: TypeEnv,
): TypeEnv {
  return match operations {
    [] => tenv,
    [operation, ...rest] => {
      let signature = externStorageOperationSignature(operation: operation)
      let parameters = externStorageOperationParameters(operation: operation)
      let local = match signature.rename { Some(name) => name, None => signature.foreign }
      // The key records the operation's own binding identity so a local that
      // later shadows the name is never mistaken for the read operation.
      let reads = match operation {
        ExternStorageNull(signature: _, parameters: _) | ExternStorageGet(selector: _, signature: _, parameters: _)
        | ExternStorageSet(selector: _, signature: _, parameters: _) | ExternStorageTake(selector: _, signature: _, parameters: _) =>
          match lookupBindingIdentityNative(binds: typeBindsForName(tenv: tenv, name: local), name: local) {
            Some(identity) => bindTyKnown(tenv: tenv, name: externStorageReadKey(name: local), ty: TBool, known: KInt(value: identity)),
            None => tenv,
          },
        _ => tenv,
      }
      produce bindExternStorageOperationBorrowMetadata(
        operations: rest,
        tenv: bindExternBorrowMappings(
          mappings: parameters,
          params: signature.params,
          functionName: local,
          types: [],
          functionTypes: [],
          offsets: No,
          tenv: reads,
        ),
      )
    },
  }
}

/// `atBytes` shifts the borrowed pointer itself, so it is granted only to
/// String, Bytes, and raw object-pointer parameters. Compiler-owned `storage`
/// (whose generated accessors and capacity header assume the payload base) and
/// typed function capabilities never accept a byte offset.
function bindExternBorrowMappings(
  mappings: List<ExternCParameter>,
  params: List<Param>,
  functionName: String,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  offsets: Pred,
  tenv: TypeEnv,
): TypeEnv {
  return match mappings {
    [] => tenv,
    [mapping, ...rest] => bindExternBorrowMappings(
      mappings: rest,
      params: params,
      functionName: functionName,
      types: types,
      functionTypes: functionTypes,
      offsets: offsets,
      tenv: match mapping.passing {
        ExternCBorrowedOpaque => {
          let borrowed = bindTy(
            tenv: tenv,
            name: externBorrowKey(functionName: functionName, parameter: mapping.name),
            ty: TBool,
          )
          produce match externParamType(params: params, name: mapping.name) {
            // String/Bytes always admit a byte offset; any other raw type is
            // recorded by name and admitted at the call only when the module
            // declares it with an explicit C object-pointer spelling.
            Some(TENamed(name: name, args: [], linear: _)) => if (offsets == Yes
              && externFunctionTypeIsNamed(functionTypes: functionTypes, name: name) == No
              && externStorageTypeNamed(types: types, name: name) == No
            ) {
              produce bindTy(
              tenv: borrowed,
              name: externBorrowOffsetKey(
                functionName: functionName,
                parameter: mapping.name,
              ),
              ty: if (name == "String" || name == "Bytes") { produce TBool } else { produce TNamed(name) },
              )
            } else {
              produce borrowed
            },
            _ => borrowed,
          }
        },
        _ => tenv,
      },
    ),
  }
}

/// Bind local extern names to their declared protocols. The ordinary name
/// environment already exposes them; the type environment must do the same so
/// type-directed passes (notably R-LINEAR) never degrade extern results to
/// THole at the host boundary.
function bindExternFnTypes(fns: List<ExternFn>, tenv: TypeEnv): TypeEnv {
  return match fns {
    [] => tenv,
    [f, ...rest] => {
      let localName = match f.rename {
        Some(name) => name,
        None => f.foreign,
      }
      let fnTy = generalizeTy(ty: TFun(params: list.map(over: f.params, transform: (param: Param) => LabeledValue(label: Some(param.name), value: teToTyInEnvWithGenerics(te: param.ty, generics: f.generics, tenv: tenv))), ret: teToTyInEnvWithGenerics(te: f.ret, generics: f.generics, tenv: tenv)))
      produce bindExternFnTypes(
        fns: rest,
        tenv: bindTy(tenv: tenv, name: localName, ty: fnTy),
      )
    },
  }
}

function bindExternConstantsTypes(
  constants: List<ExternConstant>,
  tenv: TypeEnv,
): TypeEnv {
  return match constants {
    [] => tenv,
    [constant, ...rest] => bindExternConstantsTypes(
      constants: rest,
      tenv: bindTy(
        tenv: tenv,
        name: constant.local,
        ty: teToTyInEnv(te: constant.ty, tenv: tenv),
      ),
    ),
  }
}

function externAddressKey(typeName: String): String {
  return "__uno_extern_address_" + typeName
}

function externStorageKey(typeName: String): String {
  return "__uno_extern_storage_" + typeName
}

function externViewKey(typeName: String): String {
  return "__uno_extern_view_" + typeName
}

/// Storage/view `get`, `set`, `take`, and `null` operations copy a stored
/// value; only `address`, `offset`, and `interpret` derive addresses.
function externStorageReadKey(name: String): String {
  return "__uno_extern_read_" + name
}

/// C arithmetic spellings that can never hold an object address.
function cArithmeticSpelling(spelling: String): Pred {
  return nameInList(names: [
    "char", "signed char", "unsigned char", "short", "unsigned short", "int", "unsigned", "unsigned int",
    "long", "unsigned long", "long long", "unsigned long long", "float", "double", "long double", "_Bool", "bool",
    "int8_t", "int16_t", "int32_t", "int64_t", "uint8_t", "uint16_t", "uint32_t", "uint64_t",
    "size_t", "ssize_t", "off_t", "time_t", "clockid_t", "pid_t", "uid_t", "gid_t", "mode_t", "dev_t", "ino_t",
    "nlink_t", "nfds_t", "socklen_t", "sa_family_t", "in_port_t", "in_addr_t",
  ], name: spelling)
}

function typeSchemaName(typeName: String): String {
  return "__uno_type_schema_" + typeName
}

function isOperatorMethodName(name: String): Pred {
  if (name == "add" || name == "sub" || name == "mul" || name == "div"
    || name == "rem" || name == "eq" || name == "lt" || name == "le"
    || name == "gt" || name == "ge") {
    return Yes
  } else {
    return No
  }
}

function isUnaryProtocolName(name: String): Pred {
  if (name == "toString" || name == "toBool" || name == "neg") {
    return Yes
  } else {
    return No
  }
}

function unaryProtocolKey(method: String, subject: Ty): String {
  return unaryProtocolSymbol(method: method, subject: subject) + "#" + protocolTypeOwnerKey(t: subject)
}

function unaryProtocolSymbol(method: String, subject: Ty): String {
  return "__uno_protocol_" + method + "_" + tyName(t: subject)
}

function protocolTypeOwnerKey(t: Ty): String {
  let name = match t {
    TNamed(name) | TApplied(name: name, args: _) => name,
    _ => tyName(t: t),
  }
  return util.intToString(n: string.length(of: name)) + ":" + name
}

function lookupUnaryProtocol(method: String, subject: Ty, tenv: TypeEnv): Ty {
  return instantiateProtocol(fnTy: lookupTy(tenv: tenv, name: unaryProtocolKey(method: method, subject: subject)), operands: [subject])
}

function binaryMethodName(op: BinOp): Option<String> {
  return match op {
    OpAdd => Some("add"),
    OpSub => Some("sub"),
    OpMul => Some("mul"),
    OpDiv => Some("div"),
    OpRem => Some("rem"),
    OpEq => Some("eq"),
    OpNe => Some("eq"),
    OpLt => Some("lt"),
    OpLe => Some("le"),
    OpGt => Some("gt"),
    OpGe => Some("ge"),
    _ => None,
  }
}

function operatorTypeKey(method: String, left: Ty, right: Ty): String {
  return operatorSymbol(method: method, left: left, right: right) + "#" + protocolTypeOwnerKey(t: left) + protocolTypeOwnerKey(t: right)
}

function operatorSymbol(method: String, left: Ty, right: Ty): String {
  return "__uno_operator_" + method + "_" + tyName(t: left) + "_" + tyName(t: right)
}

/// The full operand types must still satisfy one instantiation of the selected signature.
function instantiateProtocol(fnTy: Ty, operands: List<Ty>): Ty {
  let scope = "protocol:"
  let opened = freshenTy(ty: fnTy, scope: scope, holes: KeepHoles, path: "")
  return match opened {
    TFun(params: params, ret: _) => {
      let inferred = unifyLists(a: parameterTypes(params: params), b: operands, state: UnifyState(bindings: [], ok: Yes))
      produce if (inferred.ok == Yes) { produce closeScheme(ty: opened, bindings: inferred.bindings, scope: scope) } else { produce THole }
    },
    _ => THole,
  }
}

function lookupOperatorType(op: BinOp, left: Ty, right: Ty, tenv: TypeEnv): Ty {
  if (match op {
    OpAnd => true,
    OpOr => true,
    OpCoalesce => true,
    _ => false,
  }) {
    return THole
  } else if (tenv.hasOperators == No) {
    return THole
  } else if (eitherNominalOperatorType(left: left, right: right, tenv: tenv) == No) {
    return THole
  } else {
    return match binaryMethodName(op: op) {
      None => THole,
      Some(method) => instantiateProtocol(fnTy: lookupTy(
        tenv: tenv,
        name: operatorTypeKey(method: method, left: left, right: right),
      ), operands: [left, right]),
    }
  }
}

function typeCtorSetName(typeName: String): String {
  return "__uno_type_ctors_" + typeName
}

function presenceToBoolKey(typeName: String): String {
  return "__uno_presence_tobool_" + typeName
}

function toBoolIsPresence(params: List<Param>, body: List<Expr>): Pred {
  return match params {
    [param] => match body {
      [EReturn(inner: EMatch(scrut: EVar(name: scrutinee, span: _), arms: [first, second], span: _), span: _)] => if (scrutinee == param.name && toBoolArmsArePresence(first: first, second: second) == Yes) { produce Yes } else { produce No },
      _ => No,
    },
    _ => No,
  }
}

function toBoolArmsArePresence(first: MatchArm, second: MatchArm): Pred {
  let a = toBoolArmKind(arm: first)
  let b = toBoolArmKind(arm: second)
  return if ((a == 1 && b == 2) || (a == 2 && b == 1)) { produce Yes } else { produce No }
}

/// 1: nullary constructor => false; 2: one wildcard payload => true; 0: other.
function toBoolArmKind(arm: MatchArm): Int {
  return match arm.guard {
    Some(_) => 0,
    None => match arm.pattern {
      PCtor(name: _, args: []) => match arm.body { EBool(value: LitFalse, span: _) => 1, _ => 0 },
      PCtor(name: _, args: [LabeledValue(label: _, value: payload)]) => match payload {
        PWild => match arm.body { EBool(value: LitTrue, span: _) => 2, _ => 0 },
        PBind(name: "_", linear: Unrestricted) => match arm.body { EBool(value: LitTrue, span: _) => 2, _ => 0 },
        _ => 0,
      },
      _ => 0,
    },
  }
}

function presenceTypeName(typeName: String): String {
  return "__uno_presence_payload_" + typeName
}

/// Two-constructor presence ADT: exactly one nullary absence variant and one
/// single-payload presence variant. This is the same structural boundary used
/// by custom `toBool` flow refinement.
function presenceConstructorName(ctors: List<Ctor>): Option<String> {
  return match ctors {
    [CtorNullary(name: _), CtorPayload(name: name, ty: _)] => Some(name),
    [CtorPayload(name: name, ty: _), CtorNullary(name: _)] => Some(name),
    [CtorNullary(name: _), CtorShape(name: name, fields: [_])] => Some(name),
    [CtorShape(name: name, fields: [_]), CtorNullary(name: _)] => Some(name),
    _ => None,
  }
}

function importedCtorSetName(typeName: String): String {
  return "__uno_imported_type_ctors_" + typeName
}

function typeSubsetName(typeName: String): String {
  return "__uno_type_subset_" + typeName
}

function residualSubsetsKey(): String {
  return "#residual_subsets"
}

function bindResidualSubset(tenv: TypeEnv, parent: String, constructors: List<String>, subset: String): TypeEnv {
  let tracked = if (hasTyBinding(tenv: tenv, name: residualSubsetsKey()) == Yes) {
    produce tenv
  } else {
    produce bindTy(tenv: tenv, name: residualSubsetsKey(), ty: TBool)
  }
  return bindTy(tenv: tracked, name: residualSubsetKey(parent: parent, constructors: constructors), ty: TNamed(subset))
}

function residualSubsetKey(parent: String, constructors: List<String>): String {
  let sorted = list.sort(over: constructors, by: (left: String, right: String) => string.compare(left: left, right: right))
  return "__uno_residual_subset_" + parent + "_"
    + constructorKey(constructors: sorted, acc: "")
}

function constructorKey(constructors: List<String>, acc: String): String {
  return match constructors {
    [] => acc,
    [constructor, ...rest] => constructorKey(
      constructors: rest,
      acc: if (acc == "") { produce constructor } else { produce acc + "_" + constructor },
    ),
  }
}










function bindCtorTypes(
  ctors: List<Ctor>,
  typeName: String,
  generics: List<String>,
  tenv: TypeEnv,
): TypeEnv {
  return match ctors {
    [] => tenv,
    [ctor, ...rest] => {
      let withCtor = match ctor {
        CtorNullary(name: name) => bindTyKnown(
          tenv: tenv,
          name: name,
          ty: generalizeTy(ty: nominalTy(name: typeName, generics: generics)),
          known: KTag(name: name),
        ),
        CtorPayload(name: name, ty: payload) => bindTy(
          tenv: tenv,
          name: name,
          ty: generalizeTy(ty: TFun(params: [LabeledValue(label: None, value: teToTyInEnvWithGenerics(te: payload, generics: generics, tenv: tenv))], ret: nominalTy(name: typeName, generics: generics))),
        ),
        CtorShape(name: name, fields: fields) => bindTy(
          tenv: tenv,
          name: name,
          ty: generalizeTy(ty: TFun(params: list.map(over: fields, transform: (field: CtorField) => LabeledValue(label: Some(field.name), value: teToTyInEnvWithGenerics(te: field.ty, generics: generics, tenv: tenv))), ret: nominalTy(name: typeName, generics: generics))),
        ),
      }
      let accessible = bindTyKnown(
        tenv: withCtor,
        name: bareConstructorAccessKey(name: ctorName(c: ctor)),
        ty: lookupTy(tenv: withCtor, name: ctorName(c: ctor)),
        known: KBool(value: LitFalse),
      )
      let withFields = match ctor {
        CtorShape(name: _, fields: fields) => bindLocalFieldAccess(
          fields: fields,
          typeName: typeName,
          tenv: accessible,
        ),
        _ => accessible,
      }
      produce bindCtorTypes(
        ctors: rest,
        typeName: typeName,
        generics: generics,
        tenv: withFields,
      )
    },
  }
}

function bindLocalFieldAccess(
  fields: List<CtorField>,
  typeName: String,
  tenv: TypeEnv,
): TypeEnv {
  return match fields {
    [] => tenv,
    [field, ...rest] => bindLocalFieldAccess(
      fields: rest,
      typeName: typeName,
      tenv: bindTyKnown(
        tenv: tenv,
        name: privateFieldAccessKey(typeName: typeName, fieldName: field.name),
        ty: TBool,
        known: KBool(value: LitFalse),
      ),
    ),
  }
}










function nominalTy(name: String, generics: List<String>): Ty {
  return match generics {
    [] => TNamed(name),
    _ => TApplied(name: name, args: genericTys(names: generics)),
  }
}

function genericTys(names: List<String>): List<Ty> {
  return match names {
    [] => [],
    [name, ...rest] => list.prepend(
      item: TVar(name),
      onto: genericTys(names: rest),
    ),
  }
}

function teToTy(te: TypeExpr): Ty {
  return teToTyWithGenerics(te: te, generics: [])
}

function importedTypeExprToTy(
  te: TypeExpr,
  generics: List<String>,
): Ty {
  return match generics {
    [] => teToTyWithGenerics(te: te, generics: generics),
    _ => generalizeTy(ty: teToTyWithGenerics(te: te, generics: generics)),
  }
}



function teToTyWithGenerics(te: TypeExpr, generics: List<String>): Ty {
  return teToTyResolved(te: te, generics: generics, scope: None)
}

function teToTyInEnv(te: TypeExpr, tenv: TypeEnv): Ty {
  return teToTyResolved(te: te, generics: [], scope: Some(tenv))
}

function teToTyInEnvWithGenerics(te: TypeExpr, generics: List<String>, tenv: TypeEnv): Ty {
  return teToTyResolved(te: te, generics: generics, scope: Some(tenv))
}

/// `#` cannot occur in an identifier, so the key never collides with a value binding.
function typeNameKey(name: String): String {
  return name + "#type"
}

function preludeNominalName(name: String): String {
  if (name == "Ordering" || name == "Filter" || name == "ArithError") {
    return "uno:core::" + name
  } else if (name == "Utf8Error") {
    return "uno:string::" + name
  } else if (name == "Written") {
    return "posix:io::" + name
  } else {
    return name
  }
}

function preludeTypeNames(): List<String> {
  return ["Ordering", "Filter", "ArithError", "Written", "Utf8Error"]
}

/// Each has a dedicated checker representation, so a user declaration would be conflated with it.
function isReservedTypeName(name: String): Pred {
  if (name == "Int" || name == "UInt" || name == "Float" || name == "Bool"
    || name == "String" || name == "List" || name == "Option" || name == "Result"
    || name == "AsyncResult" || name == "Never" || name == "Void" || name == "Unit"
    || name == "Ok" || name == "Err" || name == "Some" || name == "None"
    || name == "U8" || name == "U16" || name == "U32" || name == "I8"
    || name == "I16" || name == "I32") {
    return Yes
  } else {
    return No
  }
}

function teToTyResolved(te: TypeExpr, generics: List<String>, scope: Option<TypeEnv>): Ty {
  return match te {
    TEHole => THole,
    TEVoid => TUnit,
    TERecord(fields: fields) => TRecord(fields: list.map(over: (fields), transform: (field: NamedValue<TypeExpr>) => NamedValue(name: field.name, value: teToTyResolved(te: field.value, generics: (generics), scope: (scope))))),
    TEFun(params: params, ret: ret) => TFun(params: list.map(over: (params), transform: (param: LabeledValue<TypeExpr>) => LabeledValue(label: param.label, value: teToTyResolved(te: param.value, generics: (generics), scope: (scope)))), ret: teToTyResolved(te: ret, generics: generics, scope: scope)),
    TENamed(name: name, args: args, linear: _) => if (name == "Int") {
      produce match scope {
        Some(tenv) => if (tenv.shadowsInt == Yes) { produce TNamed("Int") } else { produce TInt },
        None => TInt,
      }
    } else if (name == "Bool") {
      produce TBool
    } else if (name == "String") {
      produce TStr
    } else if (name == "Float") {
      produce TFloat
    } else if (name == "Void") {
      produce TUnit
    } else if (name == "Never") {
      produce TNever
    } else if (name == "List") {
      produce match args {
        [item] => TList(item: teToTyResolved(te: item, generics: generics, scope: scope)),
        _ => TList(item: THole),
      }
    } else if (name == "Option") {
      produce match args {
        [item] => TOption(item: teToTyResolved(te: item, generics: generics, scope: scope)),
        _ => TOption(item: THole),
      }
    } else if (name == "Result") {
      produce match args {
        [ok, err] => TResult(
          ok: teToTyResolved(te: ok, generics: generics, scope: scope),
          err: teToTyResolved(te: err, generics: generics, scope: scope),
        ),
        _ => TResult(ok: THole, err: THole),
      }
    } else if (name == "AsyncResult") {
      produce match args {
        [ok, err] => TAsyncResult(
          ok: teToTyResolved(te: ok, generics: generics, scope: scope),
          err: teToTyResolved(te: err, generics: generics, scope: scope),
        ),
        _ => TAsyncResult(ok: THole, err: THole),
      }
    } else if (nameInEnv(name: name, names: generics) == Yes) {
      produce TVar(name)
    } else {
      let resolved = match scope {
        None => TNamed(preludeNominalName(name: name)),
        Some(tenv) => match lookupTy(tenv: tenv, name: typeNameKey(name: name)) {
          THole => TNamed(preludeNominalName(name: name)),
          found => found,
        },
      }
      produce match resolved {
        TVar(variable) => TVar(variable),
        TNamed(canonical) | TApplied(name: canonical, args: _) => match args {
          [] => TNamed(canonical),
          _ => TApplied(
            name: canonical,
            args: list.map(over: args, transform: (arg: TypeExpr) => teToTyResolved(te: arg, generics: generics, scope: scope)),
          ),
        },
        _ => TNamed(name),
      }
    },
  }
}

/// Public standard-library protocols needed for contextual checking. The
/// compact checker keeps these at the module boundary instead of guessing from
/// the local alias. `first` is the first argument (or pipe subject), which
/// instantiates the protocol's element/error type without a global mutable
/// unifier.
function moduleMemberTy(path: String, name: String, first: Ty): Ty {
  if (path == "uno:list") {
    let item = match first { TList(item: t) => t, _ => THole }
    if (name == "map") {
      return TFun(params: [LabeledValue(label: Some("over"), value: TList(item: item)), LabeledValue(label: Some("transform"), value: TFun(params: [LabeledValue(label: None, value: item)], ret: THole))], ret: TList(item: THole))
    } else if (name == "filter") {
      return TFun(params: [LabeledValue(label: Some("over"), value: TList(item: item)), LabeledValue(label: Some("where"), value: TFun(params: [LabeledValue(label: None, value: item)], ret: TNamed("uno:core::Filter")))], ret: TList(item: item))
    } else if (name == "sort") {
      return TFun(params: [LabeledValue(label: Some("over"), value: TList(item: item)), LabeledValue(label: Some("by"), value: TFun(params: [LabeledValue(label: None, value: item), LabeledValue(label: None, value: item)], ret: TNamed("uno:core::Ordering")))], ret: TList(item: item))
    } else {
      return THole
    }
  } else if (path == "uno:result") {
    let ok = match first {
      TResult(ok: t, err: _) => t,
      _ => THole,
    }
    let err = match first {
      TResult(ok: _, err: t) => t,
      _ => THole,
    }
    if (name == "map") {
      return TFun(params: [LabeledValue(label: Some("of"), value: TResult(ok: ok, err: err)), LabeledValue(label: Some("transform"), value: TFun(params: [LabeledValue(label: None, value: ok)], ret: THole))], ret: TResult(ok: THole, err: err))
    } else if (name == "mapErr") {
      return TFun(params: [LabeledValue(label: Some("of"), value: TResult(ok: ok, err: err)), LabeledValue(label: Some("to"), value: TFun(params: [LabeledValue(label: None, value: err)], ret: THole))], ret: TResult(ok: ok, err: THole))
    } else {
      return THole
    }
  } else if (path == "uno:json") {
    if (name == "codec") {
      let item = schemaItemType(schema: first)
      return TFun(params: [LabeledValue(label: Some("using"), value: schemaTy(item: item))], ret: codecTy(wire: TStr, item: item))
    } else {
      return THole
    }
  } else if (path == "uno:codec") {
    let wire = codecWireType(codec: first)
    let item = codecItemType(codec: first)
    if (name == "decode") {
      return TFun(params: [LabeledValue(label: Some("input"), value: wire), LabeledValue(label: Some("using"), value: codecTy(wire: wire, item: item))], ret: TResult(ok: item, err: TNamed("uno:core::DecodeError")))
    } else if (name == "encode") {
      return TFun(params: [LabeledValue(label: Some("value"), value: item), LabeledValue(label: Some("using"), value: codecTy(wire: wire, item: item))], ret: TResult(ok: wire, err: TNamed("uno:core::EncodeError")))
    } else {
      return THole
    }
  } else if (path == "uno:json_value") {
    if (name == "parse") {
      return TFun(params: [LabeledValue(label: Some("source"), value: TStr)], ret: TResult(ok: TNamed("uno:json_value::Value"), err: TNamed("uno:core::DecodeError")))
    } else if (name == "stringify") {
      return TFun(params: [LabeledValue(label: Some("value"), value: TNamed("uno:json_value::Value"))], ret: TResult(ok: TStr, err: TNamed("uno:core::EncodeError")))
    } else {
      return THole
    }
  } else if (path == "uno:schema") {
    if (name == "int") {
      return schemaTy(item: TInt)
    } else if (name == "float") {
      return schemaTy(item: TFloat)
    } else if (name == "string") {
      return schemaTy(item: TStr)
    } else if (name == "bool") {
      return schemaTy(item: TBool)
    } else if (name == "decodeError") {
      return TFun(params: [LabeledValue(label: Some("path"), value: TStr), LabeledValue(label: Some("message"), value: TStr)], ret: TNamed("uno:core::DecodeError"))
    } else if (name == "required") {
      let item = schemaItemType(schema: first)
      return TFun(params: [LabeledValue(label: Some("values"), value: schemaTy(item: item))], ret: fieldTy(item: item))
    } else if (name == "optional") {
      let item = schemaItemType(schema: first)
      return TFun(params: [LabeledValue(label: Some("values"), value: schemaTy(item: item))], ret: fieldTy(item: TOption(item: item)))
    } else if (name == "nullable") {
      let item = schemaItemType(schema: first)
      return TFun(params: [LabeledValue(label: Some("values"), value: schemaTy(item: item))], ret: schemaTy(item: TOption(item: item)))
    } else if (name == "list") {
      let item = schemaItemType(schema: first)
      return TFun(params: [LabeledValue(label: Some("of"), value: schemaTy(item: item))], ret: schemaTy(item: TList(item: item)))
    } else if (name == "transform") {
      let wire = transformDecodeWireType(decode: first)
      let value = transformDecodeValueType(decode: first)
      return TFun(params: [LabeledValue(label: Some("from"), value: schemaTy(item: wire)), LabeledValue(label: Some("decode"), value: TFun(params: [LabeledValue(label: Some("input"), value: wire)], ret: TResult(ok: value, err: TNamed("uno:core::DecodeError")))), LabeledValue(label: Some("encode"), value: TFun(params: [LabeledValue(label: Some("value"), value: value)], ret: wire))], ret: schemaTy(item: value))
    } else if (name == "shape") {
      return TFun(params: [LabeledValue(label: None, value: THole)], ret: schemaTy(item: THole))
    } else {
      return THole
    }
  } else if (path == "uno:string") {
    if (name == "compare") {
      return TFun(params: [LabeledValue(label: Some("left"), value: TStr), LabeledValue(label: Some("right"), value: TStr)], ret: TNamed("uno:core::Ordering"))
    } else if (name == "slice") {
      return TFun(params: [LabeledValue(label: Some("of"), value: TStr), LabeledValue(label: Some("from"), value: TInt), LabeledValue(label: Some("to"), value: TInt)], ret: TStr)
    } else if (name == "utf8Prefix") {
      return TFun(params: [LabeledValue(label: Some("of"), value: TStr), LabeledValue(label: Some("byteCount"), value: TInt)], ret: TResult(ok: TStr, err: TNamed("uno:string::Utf8Error")))
    } else if (name == "length" || name == "utf8ByteLength" || name == "firstUtf8Byte") {
      return TFun(params: [LabeledValue(label: Some("of"), value: TStr)], ret: TInt)
    } else if (name == "concat" || name == "add") {
      return TFun(params: [LabeledValue(label: Some("left"), value: TStr), LabeledValue(label: Some("right"), value: TStr)], ret: TStr)
    } else {
      return THole
    }
  } else {
    return THole
  }
}

function moduleFirstLabel(path: String, name: String): String {
  if (path == "uno:list"
    && (name == "map" || name == "filter" || name == "sort")) {
    return "over"
  } else if (path == "uno:result" && (name == "map" || name == "mapErr")) {
    return "of"
  } else if (path == "uno:json" && name == "codec") {
    return "using"
  } else if (path == "uno:codec" && (name == "decode" || name == "encode")) {
    return "using"
  } else if (path == "uno:json_value" && name == "parse") {
    return "source"
  } else if (path == "uno:json_value" && name == "stringify") {
    return "value"
  } else if (path == "uno:schema" && name == "shape") {
    return ""
  } else if (path == "uno:schema" && name == "list") {
    return "of"
  } else if (path == "uno:schema"
    && (name == "required" || name == "optional" || name == "nullable")) {
    return "values"
  } else if (path == "uno:schema" && name == "transform") {
    return "decode"
  } else {
    return ""
  }
}

function schemaTy(item: Ty): Ty {
  return TApplied(name: "uno:schema::Schema", args: [item])
}

function fieldTy(item: Ty): Ty {
  return TApplied(name: "uno:schema::Field", args: [item])
}

function codecTy(wire: Ty, item: Ty): Ty {
  return TApplied(name: "uno:codec::Codec", args: [wire, item])
}

function codecWireType(codec: Ty): Ty {
  return match codec {
    TApplied(name: name, args: [wire, _]) => if (name == "uno:codec::Codec") {
      produce wire
    } else {
      produce THole
    },
    _ => THole,
  }
}

function codecItemType(codec: Ty): Ty {
  return match codec {
    TApplied(name: name, args: [_, item]) => if (name == "uno:codec::Codec") {
      produce item
    } else {
      produce THole
    },
    _ => THole,
  }
}

function transformDecodeWireType(decode: Ty): Ty {
  return match decode {
    TFun(params: [LabeledValue(_, wire)], ret: _) => wire,
    _ => THole,
  }
}

function transformDecodeValueType(decode: Ty): Ty {
  return match decode {
    TFun(params: [LabeledValue(_, _)], ret: TResult(ok: value, err: _)) => value,
    _ => THole,
  }
}

function schemaItemType(schema: Ty): Ty {
  return match schema {
    TApplied(name: name, args: [item]) => if (name == "uno:schema::Schema") {
      produce item
    } else {
      produce THole
    },
    _ => THole,
  }
}

function fieldItemType(field: Ty): Ty {
  return match field {
    TApplied(name: name, args: [item]) => if (name == "uno:schema::Field") {
      produce item
    } else {
      produce THole
    },
    _ => THole,
  }
}

function callArgTypeForLabel(wanted: String, vals: List<LabeledValue<Expr>>, tenv: TypeEnv): Ty {
  return match vals {
    [] => THole,
    [argument, ...rest] => callLabelMatches(expected: Some(wanted), argument: argument) == Yes ? synthExpr(e: argument.value, tenv: tenv) : callArgTypeForLabel(wanted: wanted, vals: rest, tenv: tenv),
  }
}


function synthCallCallee(callee: Expr, vals: List<LabeledValue<Expr>>, tenv: TypeEnv): Ty {
  return instantiateFunctionForCall(fnTy: synthRawCallCallee(callee: callee, vals: vals, tenv: tenv), vals: vals, span: exprSpan(e: callee), tenv: tenv)
}

function synthRawCallCallee(callee: Expr, vals: List<LabeledValue<Expr>>, tenv: TypeEnv): Ty {
  return match callee {
    EField(base: EVar(name: moduleName, span: _), name: member, span: _) =>
      match lookupTy(tenv: tenv, name: moduleName) {
        TModule(path: path) => if (path == "uno:schema" && member == "shape") {
          // `shape` is intentionally positional at its public call site. Its
          // heterogeneous record is checked contextually against Schema<T>, a
          // relationship an ordinary generic Uno signature cannot express.
          // Prefer that compiler contract over the implementation function's
          // internal `fields` parameter label.
          produce moduleMemberTy(
            path: path,
            name: member,
            first: callArgTypeForLabel(wanted: moduleFirstLabel(path: path, name: member), vals: vals, tenv: tenv),
          )
        } else if (path == "uno:record" && member == "get") {
          // One signature per call keeps nested `record.get` linear in its depth.
          produce match recordGetSignature(recordTy: callArgTypeForLabel(wanted: "record", vals: vals, tenv: tenv), keyTy: callArgTypeForLabel(wanted: "key", vals: vals, tenv: tenv), tenv: tenv) {
            THole => match moduleMemberType(path: path, member: member, tenv: tenv) {
              Some(imported) => imported,
              None => THole,
            },
            signature => signature,
          }
        } else {
          produce match moduleMemberType(path: path, member: member, tenv: tenv) {
            Some(imported) => imported,
            None => THole,
          }
        },
        _ => synthExpr(e: callee, tenv: tenv),
      },
    // Rust's ordinary call surface uses the first declaration in an overload
    // set; type-directed selection is reserved for operator protocols. Keep
    // that source behavior even though bindings are stored newest-first.
    // A local callable shadows the whole module-level overload set.
    EVar(name: name, span: _) => if ((isOperatorMethodName(name: name) == Yes
      || isUnaryProtocolName(name: name) == Yes) && isLocalBinding(name: name, tenv: tenv) == No) {
      produce match lookupTy(tenv: tenv, name: name) {
        TFun(params: _, ret: _) => lookupOldestFunctionTy(name: name, tenv: tenv),
        local => local,
      }
    } else {
      produce lookupTy(tenv: tenv, name: name)
    },
    _ => synthExpr(e: callee, tenv: tenv),
  }
}

/// Checked like `r[k]` (R-RECORD-INDEX); an ordinary generic signature cannot express it.
function recordGetSignature(recordTy: Ty, keyTy: Ty, tenv: TypeEnv): Ty {
  return match recordTy {
    TRecord(fields: fields) => {
      let value = joinedTypeOrHole(joined: joinTypeValues(types: recordFieldTypes(fields: fields), tenv: tenv, found: THole))
      let key = if (isIntegerTy(t: keyTy) == Yes) { produce keyTy } else { produce TStr }
      produce if (value == THole) {
        produce THole
      } else {
        produce TFun(params: [LabeledValue(label: Some("record"), value: recordTy), LabeledValue(label: Some("key"), value: key)], ret: TOption(item: value))
      }
    },
    _ => THole,
  }
}

function recordIntrinsicMember(callee: Expr, tenv: TypeEnv): Option<String> {
  return if (isModuleMember(callee: callee, modulePath: "uno:record", member: "get", tenv: tenv) == Yes) {
    produce Some("get")
  } else if (isModuleMember(callee: callee, modulePath: "uno:record", member: "has", tenv: tenv) == Yes) {
    produce Some("has")
  } else {
    produce None
  }
}

function checkRecordGetCall(callee: Expr, vals: List<LabeledValue<Expr>>, subjectTy: Option<Ty>, tenv: TypeEnv, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match recordIntrinsicMember(callee: callee, tenv: tenv) {
    None => diags,
    Some(member) => {
      let recordTy = match subjectTy {
        Some(found) => found,
        None => callArgTypeForLabel(wanted: "record", vals: vals, tenv: tenv),
      }
      let keyed = if (member == "has") {
        produce match callArgTypeForLabel(wanted: "key", vals: vals, tenv: tenv) {
          THole | TNever | TStr => diags,
          keyTy => if (isIntegerTy(t: keyTy) == Yes) { produce diags } else {
            produce list.append(item: diag.errorHint(
              code: "E0401",
              span: span,
              message: "`record.has` requires a `String` or integer key, found `" + tyName(t: keyTy) + "`",
              hint: "keys are stringified field names: pass a String, Int, UInt, U8, U16, U32, I8, I16, or I32",
            ), onto: diags)
          },
        }
      } else {
        produce diags
      }
      produce match recordTy {
        THole | TNever => keyed,
        TRecord(fields: fields) => if (member == "get") {
          produce checkTypesJoin(types: recordFieldTypes(fields: fields), found: THole, tenv: tenv, code: "E0401", message: "dynamic record get requires uniform field types", span: span, diags: keyed)
        } else {
          produce keyed
        },
        other => list.append(item: diag.errorHint(
          code: "E0401",
          span: span,
          message: "`record." + member + "` requires an anonymous record, found `" + tyName(t: other) + "`",
          hint: "use `r.field` for a nominal shape's public fields, or `dict.get` for a Dict",
        ), onto: keyed),
      }
    },
  }
}

function checkRecordGetPipe(stage: Expr, subjectTy: Ty, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  return match stage {
    ECall(callee: callee, args: vals, span: span) => checkRecordGetCall(callee: callee, vals: vals, subjectTy: Some(subjectTy), tenv: tenv, span: span, diags: diags),
    _ => checkRecordGetCall(callee: stage, vals: [], subjectTy: Some(subjectTy), tenv: tenv, span: exprSpan(e: stage), diags: diags),
  }
}

function lookupOldestFunctionTy(name: String, tenv: TypeEnv): Ty {
  return lookupOldestFunctionTyBinds(
    binds: typeBindsForName(tenv: tenv, name: name),
    name: name,
    found: THole,
  )
}

function lookupOldestFunctionTyBinds(
  binds: List<TypeBind>,
  name: String,
  found: Ty,
): Ty {
  return match binds {
    [] => found,
    [binding, ...rest] => lookupOldestFunctionTyBinds(
      binds: rest,
      name: name,
      found: if (binding.name == name) {
        produce match bindingStateType(state: binding.state) {
          TFun(params: params, ret: ret) => TFun(params: params, ret: ret),
          _ => found,
        }
      } else {
        produce found
      },
    ),
  }
}

function paramLabels(params: List<Param>): List<String> {
  return match params {
    [] => [],
    [p, ...rest] => list.prepend(item: p.name, onto: paramLabels(params: rest)),
  }
}

function positionalParamLabels(params: List<Param>): List<String> {
  return match params {
    [] => [],
    [_, ...rest] => list.prepend(item: "", onto: positionalParamLabels(params: rest)),
  }
}




function blankLabels(types: List<TypeExpr>): List<String> {
  return match types {
    [] => [],
    [_, ...rest] => list.prepend(item: "", onto: blankLabels(types: rest)),
  }
}




type EqOutcome = EqYes | EqNo | EqScheme

/// How two branch types join: `Widen` lets a branch without a value take the
/// other's type, `Exact` admits only equal types.
type JoinMode =
  | Exact
  | Widen

/// Whether renaming a scheme's variables also names its unresolved holes.
type HoleRenaming =
  | RenameHoles
  | KeepHoles

type UnifyState = UnifyState(bindings: List<GenericBinding>, ok: Pred)

function tyEq(a: Ty, b: Ty): Pred {
  return match tyEqFast(a: a, b: b) {
    EqYes => Yes,
    EqNo => No,
    EqScheme => if (unifyTy(
      a: freshenTy(ty: a, scope: "left:", holes: KeepHoles, path: ""),
      b: freshenTy(ty: b, scope: "right:", holes: KeepHoles, path: ""),
      state: UnifyState(bindings: [], ok: Yes),
    ).ok == Yes) { produce Yes } else { produce No },
  }
}

/// `Never` has no values, so an expression that terminates the process or
/// otherwise cannot return is valid in every expected value position.
function tyIsNever(ty: Ty): Pred {
  return match ty {
    TNever => Yes,
    _ => No,
  }
}

function joinTy(a: Ty, b: Ty, tenv: TypeEnv): Option<Ty> {
  return joinValueTypes(a: a, b: b, tenv: tenv, mode: Widen)
}

function joinValueTypes(a: Ty, b: Ty, tenv: TypeEnv, mode: JoinMode): Option<Ty> {
  return match a {
    THole => Some(b),
    TNever => if (mode == Widen || b == THole || b == TNever) { produce Some(b) } else { produce None },
    _ => match b {
      THole => Some(a),
      TNever => if (mode == Widen) { produce Some(a) } else { produce None },
      _ => match a {
        TOption(item: ai) => match b {
          TOption(item: bi) => match joinValueTypes(a: ai, b: bi, tenv: tenv, mode: mode) { Some(item) => Some(TOption(item: item)), None => None },
          _ => joinAtomicTy(a: a, b: b, tenv: tenv, mode: mode),
        },
        TList(item: ai) => match b {
          TList(item: bi) => match joinValueTypes(a: ai, b: bi, tenv: tenv, mode: mode) { Some(item) => Some(TList(item: item)), None => None },
          _ => joinAtomicTy(a: a, b: b, tenv: tenv, mode: mode),
        },
        // A pending task is never a completed Result (§8.2): the two join
        // only with their own kind.
        TResult(ok: ao, err: ae) => match b {
          TResult(ok: bo, err: be) =>
            match joinValueTypes(a: ao, b: bo, tenv: tenv, mode: mode) {
              None => None,
              Some(ok) => match joinValueTypes(a: ae, b: be, tenv: tenv, mode: mode) {
                None => None,
                Some(err) => Some(TResult(ok: ok, err: err)),
              },
            },
          _ => joinAtomicTy(a: a, b: b, tenv: tenv, mode: mode),
        },
        TAsyncResult(ok: ao, err: ae) => match b {
          TAsyncResult(ok: bo, err: be) =>
            match joinValueTypes(a: ao, b: bo, tenv: tenv, mode: mode) {
              None => None,
              Some(ok) => match joinValueTypes(a: ae, b: be, tenv: tenv, mode: mode) {
                None => None,
                Some(err) => Some(TAsyncResult(ok: ok, err: err)),
              },
            },
          _ => joinAtomicTy(a: a, b: b, tenv: tenv, mode: mode),
        },
        // User type arguments are invariant: a parameter may be used
        // contravariantly (`Sink<T> = Sink(run: (item: T) => Int)`).
        TApplied(name: an, args: aa) => match b {
          TApplied(name: bn, args: ba) => if (an == bn) {
            produce match joinTypeLists(a: aa, b: ba, tenv: tenv, mode: Exact) {
              Some(args) => Some(TApplied(name: an, args: args)),
              None => None,
            }
          } else { produce None },
          _ => joinAtomicTy(a: a, b: b, tenv: tenv, mode: mode),
        },
        TRecord(fields: af) => match b {
          TRecord(fields: bf) => match joinRecordFields(a: af, b: bf, tenv: tenv, mode: mode) {
            Some(fields) => Some(TRecord(fields: fields)),
            None => None,
          },
          _ => joinAtomicTy(a: a, b: b, tenv: tenv, mode: mode),
        },
        TFun(params: _, ret: _) => match b {
          TFun(params: _, ret: _) => joinFunctionTypes(a: a, b: b, tenv: tenv, mode: mode),
          _ => joinAtomicTy(a: a, b: b, tenv: tenv, mode: mode),
        },
        _ => joinAtomicTy(a: a, b: b, tenv: tenv, mode: mode),
      },
    },
  }
}

function joinAtomicTy(a: Ty, b: Ty, tenv: TypeEnv, mode: JoinMode): Option<Ty> {
  if (a == b) {
    return Some(a)
  }
  return match a {
    TVar(name) => if (isSchemeVar(name: name) == Yes) { produce Some(b) } else {
      produce match b {
        TVar(other) => isSchemeVar(name: other) == Yes ? Some(a) : None,
        _ => None,
      }
    },
    TNamed(_) => match b {
      TNamed(_) => if (mode == Widen) {
        let parentA = subsetParentOrSelf(ty: a, tenv: tenv)
        let parentB = subsetParentOrSelf(ty: b, tenv: tenv)
        produce parentA == parentB ? Some(parentA) : None
      } else { produce None },
      TVar(name) => isSchemeVar(name: name) == Yes ? Some(a) : None,
      _ => None,
    },
    _ => match b {
      TVar(name) => isSchemeVar(name: name) == Yes ? Some(a) : None,
      _ => None,
    },
  }
}

function subsetParentOrSelf(ty: Ty, tenv: TypeEnv): Ty {
  return match ty {
    TNamed(name) => match lookupTy(tenv: tenv, name: typeSubsetName(typeName: name)) {
      TRecord(fields: [NamedValue(_, parent), ..._]) => parent,
      _ => ty,
    },
    _ => ty,
  }
}

function joinTypeLists(a: List<Ty>, b: List<Ty>, tenv: TypeEnv, mode: JoinMode): Option<List<Ty>> {
  return match a {
    [] => match b { [] => Some([]), _ => None },
    [ah, ...at] => match b {
      [bh, ...bt] => match joinValueTypes(a: ah, b: bh, tenv: tenv, mode: mode) {
        None => None,
        Some(head) => match joinTypeLists(a: at, b: bt, tenv: tenv, mode: mode) {
          None => None,
          Some(tail) => Some(list.prepend(item: head, onto: tail)),
        },
      },
      _ => None,
    },
  }
}

function joinRecordFields(a: List<NamedValue<Ty>>, b: List<NamedValue<Ty>>, tenv: TypeEnv, mode: JoinMode): Option<List<NamedValue<Ty>>> {
  return if (sameFieldCount(a: a, b: b) == Yes) {
    produce joinRecordFieldsByName(a: a, b: b, tenv: tenv, mode: mode)
  } else { produce None }
}

function sameFieldCount(a: List<NamedValue<Ty>>, b: List<NamedValue<Ty>>): Pred {
  return match a {
    [] => match b { [] => Yes, _ => No },
    [_, ...at] => match b {
      [] => No,
      [_, ...bt] => sameFieldCount(a: at, b: bt),
    },
  }
}

function joinRecordFieldsByName(a: List<NamedValue<Ty>>, b: List<NamedValue<Ty>>, tenv: TypeEnv, mode: JoinMode): Option<List<NamedValue<Ty>>> {
  return match a {
    [] => Some([]),
    [ah, ...at] => match findFieldType(fields: b, name: ah.name) {
      None => None,
      Some(other) => match joinValueTypes(a: ah.value, b: other, tenv: tenv, mode: mode) {
        None => None,
        Some(head) => match joinRecordFieldsByName(a: at, b: b, tenv: tenv, mode: mode) {
          None => None,
          Some(tail) => Some(list.prepend(item: NamedValue(name: ah.name, value: head), onto: tail)),
        },
      },
    },
  }
}

function joinFunctionTypes(a: Ty, b: Ty, tenv: TypeEnv, mode: JoinMode): Option<Ty> {
  if (a == b) {
    return Some(a)
  }
  if (tyHasSchemeVar(ty: a) == Yes || tyHasSchemeVar(ty: b) == Yes) {
    // Unlike call scopes, these variables are still quantified in the
    // joined function and must be freshenable at each later call site.
    let left = freshenTy(ty: a, scope: "join-left/", holes: KeepHoles, path: "")
    let right = freshenTy(ty: b, scope: "join-right/", holes: KeepHoles, path: "")
    let unified = unifyTy(a: left, b: right, state: UnifyState(bindings: [], ok: Yes))
    return if (unified.ok == Yes) {
      produce mergeFunctionTypes(a: substituteType(ty: left, bindings: unified.bindings), b: substituteType(ty: right, bindings: unified.bindings), tenv: tenv, mode: mode)
    } else { produce None }
  }
  return mergeFunctionTypes(a: a, b: b, tenv: tenv, mode: mode)
}

function mergeFunctionTypes(a: Ty, b: Ty, tenv: TypeEnv, mode: JoinMode): Option<Ty> {
  return match a {
    TFun(params: ap, ret: ar) => match b {
      TFun(params: bp, ret: br) => match joinFunctionParams(a: ap, b: bp, tenv: tenv) {
        None => None,
        Some(params) => match joinValueTypes(a: ar, b: br, tenv: tenv, mode: mode) {
          None => None,
          Some(ret) => Some(TFun(params: params, ret: ret)),
        },
      },
      _ => None,
    },
    _ => None,
  }
}

function joinFunctionParams(a: List<LabeledValue<Ty>>, b: List<LabeledValue<Ty>>, tenv: TypeEnv): Option<List<LabeledValue<Ty>>> {
  return match a {
    [] => match b { [] => Some([]), _ => None },
    [ah, ...at] => match b {
      [bh, ...bt] => match joinValueTypes(a: ah.value, b: bh.value, tenv: tenv, mode: Exact) {
        None => None,
        Some(head) => match joinFunctionParams(a: at, b: bt, tenv: tenv) {
          None => None,
          Some(tail) => Some(list.prepend(item: LabeledValue(label: ah.label == bh.label ? ah.label : None, value: head), onto: tail)),
        },
      },
      _ => None,
    },
  }
}

/// The marker cannot be spelled in source, so scheme variables never collide with rigid parameters.
function schemeVarName(name: String): String {
  return "'" + name
}

function isSchemeVar(name: String): Pred {
  return util.startsWith(s: name, prefix: "'")
}

/// Scoped variables already in a synthesized callback keep their identity.
function freshenTy(ty: Ty, scope: String, holes: HoleRenaming, path: String): Ty {
  return match ty {
    TVar(name) => if (isSchemeVar(name: name) == Yes && util.contains(s: name, needle: ":") == No) {
      produce TVar(schemeVarName(name: scope + name))
    } else {
      produce ty
    },
    THole => if (holes == RenameHoles) { produce TVar(schemeVarName(name: scope + "hole:" + path)) } else { produce ty },
    TApplied(name: name, args: args) => TApplied(name: name, args: freshenTypes(types: args, scope: scope, holes: holes, path: path)),
    TOption(item: item) => TOption(item: freshenTy(ty: item, scope: scope, holes: holes, path: path + "i")),
    TList(item: item) => TList(item: freshenTy(ty: item, scope: scope, holes: holes, path: path + "i")),
    TResult(ok: ok, err: err) => TResult(ok: freshenTy(ty: ok, scope: scope, holes: holes, path: path + "o"), err: freshenTy(ty: err, scope: scope, holes: holes, path: path + "e")),
    TAsyncResult(ok: ok, err: err) => TAsyncResult(ok: freshenTy(ty: ok, scope: scope, holes: holes, path: path + "o"), err: freshenTy(ty: err, scope: scope, holes: holes, path: path + "e")),
    TRecord(fields: fields) => TRecord(fields: list.map(over: fields, transform: (field: NamedValue<Ty>) => NamedValue(name: field.name, value: freshenTy(ty: field.value, scope: scope, holes: holes, path: path + "." + field.name + ".")))),
    TFun(params: params, ret: ret) => TFun(params: freshenParams(params: params, scope: scope, holes: holes, path: path + "p"), ret: freshenTy(ty: ret, scope: scope, holes: holes, path: path + "r")),
    _ => ty,
  }
}

function freshenTypes(types: List<Ty>, scope: String, holes: HoleRenaming, path: String): List<Ty> {
  return match types {
    [] => [],
    [ty, ...rest] => list.prepend(item: freshenTy(ty: ty, scope: scope, holes: holes, path: path + "h"), onto: freshenTypes(types: rest, scope: scope, holes: holes, path: path + "t")),
  }
}

function freshenParams(params: List<LabeledValue<Ty>>, scope: String, holes: HoleRenaming, path: String): List<LabeledValue<Ty>> {
  return match params {
    [] => [],
    [param, ...rest] => list.prepend(
      item: LabeledValue(label: param.label, value: freshenTy(ty: param.value, scope: scope, holes: holes, path: path + "h")),
      onto: freshenParams(params: rest, scope: scope, holes: holes, path: path + "t"),
    ),
  }
}

function genericSourceName(name: String): String {
  return if (isSchemeVar(name: name) == Yes) {
    produce string.slice(of: name, from: 1, to: string.length(of: name))
  } else {
    produce name
  }
}

function eqOf(p: Pred): EqOutcome {
  return if (p == Yes) { produce EqYes } else { produce EqNo }
}

function tyEqFast(a: Ty, b: Ty): EqOutcome {
  return match b {
    THole => EqYes,
    TVar(bn) => if (isSchemeVar(name: bn) == Yes) {
      produce match a { THole => EqYes, _ => EqScheme }
    } else {
      produce match a {
        THole => EqYes,
        TVar(an) => if (isSchemeVar(name: an) == Yes) { produce EqScheme } else { produce eqOf(p: if (an == bn) { produce Yes } else { produce No }) },
        _ => EqNo,
      }
    },
    _ => match a {
      THole => EqYes,
      TVar(an) => if (isSchemeVar(name: an) == Yes) { produce EqScheme } else { produce EqNo },
      TInt => match b { TInt => EqYes, _ => EqNo },
      TBool => match b { TBool => EqYes, _ => EqNo },
      TStr => match b { TStr => EqYes, _ => EqNo },
      TFloat => match b { TFloat => EqYes, _ => EqNo },
      TUnit => match b { TUnit => EqYes, _ => EqNo },
      TNever => match b { TNever => EqYes, _ => EqNo },
      TModule(path: ap) => match b {
        TModule(path: bp) => eqOf(p: if (ap == bp) { produce Yes } else { produce No }),
        _ => EqNo,
      },
      // No unqualified fallback; a generic type never equals its unapplied spelling.
      TNamed(n) => match b {
        TNamed(m) => eqOf(p: if (n == m) { produce Yes } else { produce No }),
        _ => EqNo,
      },
      TApplied(name: an, args: aa) => match b {
        TApplied(name: bn, args: ba) => if (an == bn) {
          produce tyListsEqFast(a: aa, b: ba)
        } else {
          produce EqNo
        },
        _ => EqNo,
      },
      TOption(item: ai) => match b {
        TOption(item: bi) => tyEqFast(a: ai, b: bi),
        _ => EqNo,
      },
      TResult(ok: ao, err: ae) => match b {
        TResult(ok: bo, err: be) => match tyEqFast(a: ao, b: bo) { EqYes => tyEqFast(a: ae, b: be), other => other },
        _ => EqNo,
      },
      TAsyncResult(ok: ao, err: ae) => match b {
        TAsyncResult(ok: bo, err: be) => match tyEqFast(a: ao, b: bo) { EqYes => tyEqFast(a: ae, b: be), other => other },
        _ => EqNo,
      },
      TList(item: ai) => match b {
        TList(item: bi) => tyEqFast(a: ai, b: bi),
        _ => EqNo,
      },
      TRecord(fields: af) => match b {
        TRecord(fields: bf) => recordTyEqFast(aFields: af, bFields: bf),
        _ => EqNo,
      },
      // Call labels belong to the declaration protocol, not the first-class
      // function value type. `(T, T) => U` therefore accepts a named function
      // such as `string.compare(left:, right:)`.
      TFun(params: ap, ret: ar) => match b {
        TFun(params: bp, ret: br) => match parameterTypesEqFast(a: ap, b: bp) { EqYes => tyEqFast(a: ar, b: br), other => other },
        _ => EqNo,
      },
    },
  }
}

function tyListsEqFast(a: List<Ty>, b: List<Ty>): EqOutcome {
  return match a {
    [] => match b { [] => EqYes, _ => EqNo },
    [ah, ...at] => match b {
      [bh, ...bt] => match tyEqFast(a: ah, b: bh) {
        EqYes => tyListsEqFast(a: at, b: bt),
        other => other,
      },
      _ => EqNo,
    },
  }
}

function parameterTypesEqFast(a: List<LabeledValue<Ty>>, b: List<LabeledValue<Ty>>): EqOutcome {
  return match a {
    [] => match b { [] => EqYes, _ => EqNo },
    [ah, ...at] => match b {
      [bh, ...bt] => match tyEqFast(a: ah.value, b: bh.value) {
        EqYes => parameterTypesEqFast(a: at, b: bt),
        other => other,
      },
      _ => EqNo,
    },
  }
}

function recordTyEqFast(aFields: List<NamedValue<Ty>>, bFields: List<NamedValue<Ty>>): EqOutcome {
  return match aFields {
    [] => match bFields { [] => EqYes, _ => EqNo },
    [a, ...arest] => match bFields {
      [b, ...brest] => if (a.name == b.name) {
        produce match tyEqFast(a: a.value, b: b.value) {
          EqYes => recordTyEqFast(aFields: arest, bFields: brest),
          other => other,
        }
      } else {
        produce EqNo
      },
      _ => EqNo,
    },
  }
}

function unifyResolve(ty: Ty, bindings: List<GenericBinding>): Ty {
  return match ty {
    TVar(name) => if (isSchemeVar(name: name) == Yes) {
      produce match lookupGenericBinding(name: name, bindings: bindings) {
        Some(found) => unifyResolve(ty: found, bindings: bindings),
        None => ty,
      }
    } else {
      produce ty
    },
    _ => ty,
  }
}

function unifyOccurs(name: String, ty: Ty, bindings: List<GenericBinding>): Pred {
  return match unifyResolve(ty: ty, bindings: bindings) {
    TVar(other) => if (other == name) { produce Yes } else { produce No },
    TApplied(name: _, args: args) => unifyOccursAny(name: name, types: args, bindings: bindings),
    TOption(item: item) | TList(item: item) => unifyOccurs(name: name, ty: item, bindings: bindings),
    TResult(ok: ok, err: err) | TAsyncResult(ok: ok, err: err) => unifyOccursAny(name: name, types: [ok, err], bindings: bindings),
    TRecord(fields: fields) => unifyOccursAny(name: name, types: recordFieldTypes(fields: fields), bindings: bindings),
    TFun(params: params, ret: ret) => unifyOccursAny(name: name, types: list.prepend(item: ret, onto: parameterTypes(params: params)), bindings: bindings),
    _ => No,
  }
}

function unifyOccursAny(name: String, types: List<Ty>, bindings: List<GenericBinding>): Pred {
  return match types {
    [] => No,
    [ty, ...rest] => if (unifyOccurs(name: name, ty: ty, bindings: bindings) == Yes) { produce Yes } else { produce unifyOccursAny(name: name, types: rest, bindings: bindings) },
  }
}

function unifyBind(name: String, ty: Ty, state: UnifyState): UnifyState {
  return match ty {
    TVar(other) => if (other == name) { produce state } else if (unifyOccurs(name: name, ty: ty, bindings: state.bindings) == Yes) {
      produce UnifyState(bindings: state.bindings, ok: No)
    } else {
      produce UnifyState(bindings: list.prepend(item: GenericBinding(name: name, ty: ty), onto: state.bindings), ok: Yes)
    },
    THole => state,
    _ => if (unifyOccurs(name: name, ty: ty, bindings: state.bindings) == Yes) {
      produce UnifyState(bindings: state.bindings, ok: No)
    } else {
      produce UnifyState(bindings: list.prepend(item: GenericBinding(name: name, ty: ty), onto: state.bindings), ok: Yes)
    },
  }
}

function unifyTy(a: Ty, b: Ty, state: UnifyState): UnifyState {
  if (state.ok == No) {
    return state
  }
  let left = unifyResolve(ty: a, bindings: state.bindings)
  let right = unifyResolve(ty: b, bindings: state.bindings)
  return match left {
    TVar(ln) => if (isSchemeVar(name: ln) == Yes) {
      produce unifyBind(name: ln, ty: right, state: state)
    } else {
      produce match right {
        TVar(rn) => if (isSchemeVar(name: rn) == Yes) { produce unifyBind(name: rn, ty: left, state: state) } else { produce unifyFail(ok: ln == rn ? Yes : No, state: state) },
        THole => state,
        _ => UnifyState(bindings: state.bindings, ok: No),
      }
    },
    THole => state,
    _ => match right {
      TVar(rn) => if (isSchemeVar(name: rn) == Yes) { produce unifyBind(name: rn, ty: left, state: state) } else { produce UnifyState(bindings: state.bindings, ok: No) },
      THole => state,
      _ => match left {
        TApplied(name: an, args: aa) => match right {
          TApplied(name: bn, args: ba) => if (an == bn) { produce unifyLists(a: aa, b: ba, state: state) } else { produce unifyFail(ok: No, state: state) },
          _ => unifyFail(ok: No, state: state),
        },
        TOption(item: ai) => match right {
          TOption(item: bi) => unifyTy(a: ai, b: bi, state: state),
          _ => unifyFail(ok: No, state: state),
        },
        TResult(ok: ao, err: ae) => match right {
          TResult(ok: bo, err: be) => unifyTy(a: ae, b: be, state: unifyTy(a: ao, b: bo, state: state)),
          _ => unifyFail(ok: No, state: state),
        },
        TAsyncResult(ok: ao, err: ae) => match right {
          TAsyncResult(ok: bo, err: be) => unifyTy(a: ae, b: be, state: unifyTy(a: ao, b: bo, state: state)),
          _ => unifyFail(ok: No, state: state),
        },
        TList(item: ai) => match right {
          TList(item: bi) => unifyTy(a: ai, b: bi, state: state),
          _ => unifyFail(ok: No, state: state),
        },
        TRecord(fields: af) => match right {
          TRecord(fields: bf) => if (stringListsEq(a: recordFieldNames(fields: af), b: recordFieldNames(fields: bf)) == Yes) {
            produce unifyLists(a: recordFieldTypes(fields: af), b: recordFieldTypes(fields: bf), state: state)
          } else {
            produce unifyFail(ok: No, state: state)
          },
          _ => unifyFail(ok: No, state: state),
        },
        TFun(params: ap, ret: ar) => match right {
          TFun(params: bp, ret: br) => unifyTy(a: ar, b: br, state: unifyLists(a: parameterTypes(params: ap), b: parameterTypes(params: bp), state: state)),
          _ => unifyFail(ok: No, state: state),
        },
        _ => unifyFail(ok: tyEqFast(a: left, b: right) == EqYes ? Yes : No, state: state),
      },
    },
  }
}

function unifyFail(ok: Pred, state: UnifyState): UnifyState {
  return if (ok == Yes) { produce state } else { produce UnifyState(bindings: state.bindings, ok: No) }
}

function unifyLists(a: List<Ty>, b: List<Ty>, state: UnifyState): UnifyState {
  return match a {
    [] => match b { [] => state, _ => unifyFail(ok: No, state: state) },
    [ah, ...at] => match b {
      [bh, ...bt] => unifyLists(a: at, b: bt, state: unifyTy(a: ah, b: bh, state: state)),
      [] => unifyFail(ok: No, state: state),
    },
  }
}

function nominalIsQualified(name: String): Pred {
  return util.contains(s: name, needle: "::")
}

let nominalSeparator: Bytes = bytes.fromUtf8(of: "::")

function nominalSourceName(name: String): String {
  let encoded = bytes.fromUtf8(of: name)
  return match bytes.indexOf(in: encoded, needle: nominalSeparator, from: 0) {
    None => name,
    Some(at) => nominalSuffix(encoded: encoded, at: at),
  }
}

function nominalSuffix(encoded: Bytes, at: Int): String {
  let after = match at + 2 {
    Ok(offset) => offset,
    Err(_) => panic("nominal separator offset overflow"),
  }
  return match bytes.indexOf(in: encoded, needle: nominalSeparator, from: after) {
    Some(next) => nominalSuffix(encoded: encoded, at: next),
    None => match bytes.toUtf8(of: bytes.slice(of: encoded, from: after, to: bytes.length(of: encoded))) {
      Some(suffix) => suffix,
      None => panic("nominal suffix is not valid UTF-8"),
    },
  }
}

function stringListsEq(a: List<String>, b: List<String>): Pred {
  return match a {
    [] => match b { [] => Yes, _ => No },
    [ah, ...at] => match b {
      [bh, ...bt] => if (ah == bh) {
        produce stringListsEq(a: at, b: bt)
      } else {
        produce No
      },
      _ => No,
    },
  }
}


function tyName(t: Ty): String {
  return match t {
    TInt => "Int",
    TBool => "Bool",
    TStr => "String",
    TFloat => "Float",
    TUnit => "Void",
    THole => "?",
    TModule(path: path) => path,
    TNamed(n) => nominalSourceName(name: n),
    TVar(name) => genericSourceName(name: name),
    TNever => "Never",
    TApplied(name: name, args: _) => nominalSourceName(name: name),
    TOption(item: _) => "Option",
    TResult(ok: _, err: _) => "Result",
    TAsyncResult(ok: _, err: _) => "AsyncResult",
    TList(item: _) => "List",
    TRecord(fields: _) => "Record",
    TFun(params: _, ret: _) => "function",
  }
}

function lookupTy(tenv: TypeEnv, name: String): Ty {
  return lookupTyBinds(binds: typeBindsForName(tenv: tenv, name: name), name: name)
}

function lookupTyBinds(binds: List<TypeBind>, name: String): Ty {
  return bindingStateType(state: lookupBindingStateNative(binds: binds, name: name, fallback: DirectBinding(ty: THole)))
}

function lookupKnown(tenv: TypeEnv, name: String): Known {
  return lookupKnownBinds(binds: typeBindsForName(tenv: tenv, name: name), name: name)
}

function lookupKnownBinds(binds: List<TypeBind>, name: String): Known {
  return lookupKnownBindNative(binds: binds, name: name, fallback: KUnknown)
}

function hasTyBinding(tenv: TypeEnv, name: String): Pred {
  return hasTyBindingIn(binds: typeBindsForName(tenv: tenv, name: name), name: name)
}

function hasTyBindingIn(binds: List<TypeBind>, name: String): Pred {
  return if (hasTyBindingNative(binds: binds, name: name)) { produce Yes } else { produce No }
}

function isUndeterminedParam(tenv: TypeEnv, name: String): Pred {
  return isUndeterminedParamIn(
    binds: typeBindsForName(tenv: tenv, name: name),
    name: name,
  )
}

function typeBindHash16(name: String): Int {
  let len = string.utf8ByteLength(of: name)
  let first = string.firstUtf8Byte(of: name)
  let s1 = match first * 31 { Ok(v) => v, Err(_) => first }
  let s2 = match len * 17 { Ok(v) => v, Err(_) => len }
  let raw = match s1 + s2 { Ok(v) => v, Err(_) => len }
  return match raw % 16 {
    Ok(r) => if (r < 0) { produce 0 } else { produce r },
    Err(_) => 0,
  }
}

function quadGet(q: TypeBindQuad, slot: Int): List<TypeBind> {
  if (slot == 0) {
    return q.b0
  } else if (slot == 1) {
    return q.b1
  } else if (slot == 2) {
    return q.b2
  } else {
    return q.b3
  }
}

function quadPrepend(q: TypeBindQuad, slot: Int, binding: TypeBind): TypeBindQuad {
  if (slot == 0) {
    return TypeBindQuad(b0: list.prepend(item: binding, onto: q.b0), b1: q.b1, b2: q.b2, b3: q.b3)
  } else if (slot == 1) {
    return TypeBindQuad(b0: q.b0, b1: list.prepend(item: binding, onto: q.b1), b2: q.b2, b3: q.b3)
  } else if (slot == 2) {
    return TypeBindQuad(b0: q.b0, b1: q.b1, b2: list.prepend(item: binding, onto: q.b2), b3: q.b3)
  } else {
    return TypeBindQuad(b0: q.b0, b1: q.b1, b2: q.b2, b3: list.prepend(item: binding, onto: q.b3))
  }
}

function typeBindsForName(tenv: TypeEnv, name: String): List<TypeBind> {
  let h = typeBindHash16(name: name)
  let hi = match h / 4 { Ok(v) => v, Err(_) => 0 }
  let lo = match h % 4 { Ok(v) => v, Err(_) => 0 }
  if (hi == 0) {
    return quadGet(q: tenv.q0, slot: lo)
  } else if (hi == 1) {
    return quadGet(q: tenv.q1, slot: lo)
  } else if (hi == 2) {
    return quadGet(q: tenv.q2, slot: lo)
  } else {
    return quadGet(q: tenv.q3, slot: lo)
  }
}

function isUndeterminedParamIn(binds: List<TypeBind>, name: String): Pred {
  return lookupUndeterminedBindNative(
    binds: binds,
    name: name,
    fallback: No,
  )
}

function bindTy(tenv: TypeEnv, name: String, ty: Ty): TypeEnv {
  return bindTyKnown(tenv: tenv, name: name, ty: ty, known: KUnknown)
}

function markHasOperators(tenv: TypeEnv): TypeEnv {
  return TypeEnv(
    q0: tenv.q0,
    q1: tenv.q1,
    q2: tenv.q2,
    q3: tenv.q3,
    moduleBinds: tenv.moduleBinds,
    shadowsInt: tenv.shadowsInt,
    hasOperators: Yes,
    nextIdentity: tenv.nextIdentity,
  )
}

function bindTyKnown(tenv: TypeEnv, name: String, ty: Ty, known: Known): TypeEnv {
  return bindTyState(
    tenv: tenv,
    name: name,
    ty: ty,
    known: known,
    undeterminedParam: No,
  )
}

function bindTyState(
  tenv: TypeEnv,
  name: String,
  ty: Ty,
  known: Known,
  undeterminedParam: Pred,
): TypeEnv {
  return bindTypeBinding(tenv: tenv, binding: TypeBind(
    name: name,
    state: DirectBinding(ty: ty),
    known: known,
    undeterminedParam: undeterminedParam,
    identity: tenv.nextIdentity,
  ), nextIdentity: advanceCallIndex(index: tenv.nextIdentity))
}

function bindingStateType(state: BindingState): Ty {
  return match state {
    DirectBinding(ty) => ty,
    PayloadBinding(source: _, constructor: constructor) => constructor.value.value,
  }
}

function lookupBindingState(tenv: TypeEnv, name: String): BindingState {
  return lookupBindingStateNative(binds: typeBindsForName(tenv: tenv, name: name), name: name, fallback: DirectBinding(ty: THole))
}

function bindKnownFact(tenv: TypeEnv, name: String, expression: Expr, known: Known): TypeEnv {
  let identity = lookupBindingIdentityNative(binds: typeBindsForName(tenv: tenv, name: name), name: name)
  return bindTypeBinding(tenv: tenv, binding: TypeBind(
    name: name,
    state: match identity { Some(_) => lookupBindingState(tenv: tenv, name: name), None => DirectBinding(ty: synthExpr(e: expression, tenv: tenv)) },
    known: known,
    undeterminedParam: isUndeterminedParam(tenv: tenv, name: name),
    identity: match identity { Some(found) => found, None => tenv.nextIdentity },
  ), nextIdentity: match identity { Some(_) => tenv.nextIdentity, None => advanceCallIndex(index: tenv.nextIdentity) })
}

function moduleBindsHas(binds: List<TypeBind>, name: String, path: String): Pred {
  return match binds {
    [] => No,
    [binding, ...rest] => if (binding.name == name) {
      produce match bindingStateType(state: binding.state) {
        TModule(path: origin) => if (origin == path) {
          produce Yes
        } else {
          produce moduleBindsHas(binds: rest, name: name, path: path)
        },
        _ => moduleBindsHas(binds: rest, name: name, path: path),
      }
    } else {
      produce moduleBindsHas(binds: rest, name: name, path: path)
    },
  }
}

function bindTypeBinding(tenv: TypeEnv, binding: TypeBind, nextIdentity: Int): TypeEnv {
  let h = typeBindHash16(name: binding.name)
  let hi = match h / 4 { Ok(v) => v, Err(_) => 0 }
  let lo = match h % 4 { Ok(v) => v, Err(_) => 0 }
  let nextModules = match bindingStateType(state: binding.state) {
    TModule(path: origin) => if (
      moduleBindsHas(binds: tenv.moduleBinds, name: binding.name, path: origin) == Yes
    ) {
      produce tenv.moduleBinds
    } else {
      produce list.prepend(item: binding, onto: tenv.moduleBinds)
    },
    _ => tenv.moduleBinds,
  }
  if (hi == 0) {
    return TypeEnv(
      q0: quadPrepend(q: tenv.q0, slot: lo, binding: binding),
      q1: tenv.q1,
      q2: tenv.q2,
      q3: tenv.q3,
      moduleBinds: nextModules,
      shadowsInt: tenv.shadowsInt,
      hasOperators: tenv.hasOperators,
      nextIdentity: nextIdentity,
    )
  } else if (hi == 1) {
    return TypeEnv(
      q0: tenv.q0,
      q1: quadPrepend(q: tenv.q1, slot: lo, binding: binding),
      q2: tenv.q2,
      q3: tenv.q3,
      moduleBinds: nextModules,
      shadowsInt: tenv.shadowsInt,
      hasOperators: tenv.hasOperators,
      nextIdentity: nextIdentity,
    )
  } else if (hi == 2) {
    return TypeEnv(
      q0: tenv.q0,
      q1: tenv.q1,
      q2: quadPrepend(q: tenv.q2, slot: lo, binding: binding),
      q3: tenv.q3,
      moduleBinds: nextModules,
      shadowsInt: tenv.shadowsInt,
      hasOperators: tenv.hasOperators,
      nextIdentity: nextIdentity,
    )
  } else {
    return TypeEnv(
      q0: tenv.q0,
      q1: tenv.q1,
      q2: tenv.q2,
      q3: quadPrepend(q: tenv.q3, slot: lo, binding: binding),
      moduleBinds: nextModules,
      shadowsInt: tenv.shadowsInt,
      hasOperators: tenv.hasOperators,
      nextIdentity: nextIdentity,
    )
  }
}

function bindParamTys(params: List<Param>, tenv: TypeEnv): TypeEnv {
  return match params {
    [] => tenv,
    [p, ...rest] => bindParamTys(
      params: rest,
      tenv: bindParamTy(tenv: tenv, param: p),
    ),
  }
}

function bindParamTysExpected(
  params: List<Param>,
  expected: Ty,
  tenv: TypeEnv,
): TypeEnv {
  return match expected {
    TFun(params: expectedParams, ret: _) => bindParamTysAgainst(
      params: params,
      expectedParams: expectedParams,
      tenv: tenv,
    ),
    _ => bindParamTys(params: params, tenv: tenv),
  }
}

function bindParamTysAgainst(
  params: List<Param>,
  expectedParams: List<LabeledValue<Ty>>,
  tenv: TypeEnv,
): TypeEnv {
  return match params {
    [] => tenv,
    [param, ...paramRest] => match expectedParams {
      [] => bindParamTys(params: params, tenv: tenv),
      [LabeledValue(_, expectedTy), ...expectedRest] => {
        let contextualTy = match param.ty {
          TEHole => expectedTy,
          _ => teToTyInEnv(te: param.ty, tenv: tenv),
        }
        let next = bindTyState(
          tenv: tenv,
          name: param.name,
          ty: contextualTy,
          known: KUnknown,
          undeterminedParam: match contextualTy { THole => Yes, _ => No },
        )
        produce bindParamTysAgainst(
          params: paramRest,
          expectedParams: expectedRest,
          tenv: next,
        )
      },
    },
  }
}

function bindParamTy(tenv: TypeEnv, param: Param): TypeEnv {
  return bindTyState(
    tenv: tenv,
    name: param.name,
    ty: teToTyInEnv(te: param.ty, tenv: tenv),
    known: KUnknown,
    undeterminedParam: match param.ty { TEHole => Yes, _ => No },
  )
}

function paramTypesInEnv(params: List<Param>, tenv: TypeEnv): List<Ty> {
  return match params {
    [] => [],
    [param, ...rest] => list.prepend(
      item: teToTyInEnv(te: param.ty, tenv: tenv),
      onto: paramTypesInEnv(params: rest, tenv: tenv),
    ),
  }
}

/// Built-in spellings may be shadowed by a local nominal declaration. Resolve
/// that boundary while binding annotations, rather than making every later
/// arithmetic synthesis scan the entire environment.

/// Reject lowercase named-import items (functions must be called qualified).
function checkNamedImports(imports: List<Import>, decls: List<Decl>, diags: List<Diagnostic>): List<Diagnostic> {
  return checkImportedConstructorCollisions(imports: imports, decls: decls, diags: checkNamedImportsEach(imports: imports, decls: decls, diags: diags))
}

/// Sorting keeps this O(N log N); local pairs are reported by `checkDuplicateDeclarations`.
function checkImportedConstructorCollisions(imports: List<Import>, decls: List<Decl>, diags: List<Diagnostic>): List<Diagnostic> {
  let imported = list.fold(over: imports, from: [], with: (acc: List<DeclarationName>, imp: Import) => match imp {
    ImpNamed(path: path, items: items, span: span) => list.fold(over: items, from: acc, with: (found: List<DeclarationName>, item: ImportItem) =>
      if (util.isUpperIdent(name: item.name) == No || ambientNamedImport(path: path, item: item) == Yes) {
        produce found
      } else if (item.isType == Yes) {
        produce list.prepend(item: DeclarationName(key: "type " + item.name, name: item.name, kind: "imported type", overload: "", span: span), onto: found)
      } else {
        produce list.prepend(item: DeclarationName(key: "constructor " + item.name, name: item.name, kind: "imported constructor", overload: "", span: span), onto: found)
      }),
    _ => acc,
  })
  return match imported {
    [] => diags,
    _ => {
      // Local type collisions with a named type import are reported by `checkNamedItems`.
      let all = list.fold(over: decls, from: imported, with: (acc: List<DeclarationName>, decl: Decl) => declaredConstructorNames(decl: decl, names: acc))
      let sorted = list.sort(over: all, by: (left: DeclarationName, right: DeclarationName) => string.compare(left: left.key, right: right.key))
      produce checkImportedAdjacent(names: sorted, diags: diags)
    },
  }
}

/// Prelude constructors are ambient: `Ok`, listed by both `uno:result` and
/// `uno:asyncresult`, still has one owner.
function ambientNamedImport(path: String, item: ImportItem): Pred {
  if (util.startsWith(s: path, prefix: "uno:") == No && util.startsWith(s: path, prefix: "posix:") == No) {
    return No
  }
  if (item.isType == Yes) {
    let prelude = isReservedTypeName(name: item.name) == Yes || match list.find(in: preludeTypeNames(), item: item.name) { Some(_) => true, None => false }
    return prelude ? Yes : No
  }
  return match list.find(in: recordFieldNames(fields: builtinConstructorTypes), item: item.name) { Some(_) => Yes, None => No }
}

function checkImportedAdjacent(names: List<DeclarationName>, diags: List<Diagnostic>): List<Diagnostic> {
  return match names {
    [first, second, ...rest] => {
      let checked = if (first.key == second.key && (isImportedDeclarationName(name: first) == Yes || isImportedDeclarationName(name: second) == Yes)) {
        let reported = if (isImportedDeclarationName(name: second) == Yes) { produce second } else { produce first }
        let what = if (reported.kind == "imported type") { produce "type" } else { produce "constructor" }
        produce list.append(item: diag.error(code: "E0301", span: reported.span, message: "duplicate " + what + " `" + reported.name + "`: it is also declared or imported elsewhere in this module"), onto: diags)
      } else { produce diags }
      produce checkImportedAdjacent(names: list.prepend(item: second, onto: rest), diags: checked)
    },
    _ => diags,
  }
}

function isImportedDeclarationName(name: DeclarationName): Pred {
  return name.kind == "imported constructor" || name.kind == "imported type" ? Yes : No
}

function checkNamedImportsEach(imports: List<Import>, decls: List<Decl>, diags: List<Diagnostic>): List<Diagnostic> {
  return match imports {
    [] => diags,
    [imp, ...rest] => match imp {
      ImpNamed(path: _, items: items, span: span) => checkNamedImportsEach(
        imports: rest,
        decls: decls,
        diags: checkNamedItems(items: items, decls: decls, span: span, diags: diags),
      ),
      _ => checkNamedImportsEach(imports: rest, decls: decls, diags: diags),
    },
  }
}

function checkNamedItems(
  items: List<ImportItem>,
  decls: List<Decl>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match items {
    [] => diags,
    [item, ...rest] => {
      let next = if (util.isUpperIdent(name: item.name) == No) {
        produce list.append(
          item: diag.errorHint(
            code: "E0023",
            span: span,
            message: "named import items must be types or constructors (uppercase names)",
            hint: "functions are called qualified, e.g. `mod.fn(...)`; they cannot be imported by name",
          ),
          onto: diags,
        )
      } else if (item.isType == Yes && declaresTypeNamed(decls: decls, name: item.name) == Yes) {
        produce list.append(
          item: diag.error(code: "E0301", span: span, message: "duplicate type declaration `" + item.name + "`: this module also declares that type"),
          onto: diags,
        )
      } else {
        produce diags
      }
      produce checkNamedItems(items: rest, decls: decls, span: span, diags: next)
    },
  }
}

function declaresTypeNamed(decls: List<Decl>, name: String): Pred {
  return match decls {
    [] => No,
    [decl, ...rest] => match decl {
      DType(name: local, linear: _, generics: _, ctors: _, exported: _, span: _)
      | DTypeSubset(name: local, linear: _, generics: _, constructors: _, parent: _, exported: _, span: _)
      | DTypeEquation(name: local, linear: _, generics: _, rhs: _, exported: _, span: _) => if (local == name) { produce Yes } else { produce declaresTypeNamed(decls: rest, name: name) },
      _ => declaresTypeNamed(decls: rest, name: name),
    },
  }
}

type DeclarationName = DeclarationName(key: String, name: String, kind: String, overload: String, span: Span)

function checkDuplicateDeclarations(decls: List<Decl>, diags: List<Diagnostic>): List<Diagnostic> {
  let names = list.fold(over: decls, from: [], with: (names: List<DeclarationName>, decl: Decl) => match decl {
    DType(name: name, linear: _, generics: _, ctors: _, exported: _, span: span)
    | DTypeSubset(name: name, linear: _, generics: _, constructors: _, parent: _, exported: _, span: span)
    | DTypeEquation(name: name, linear: _, generics: _, rhs: _, exported: _, span: span) =>
      list.prepend(item: DeclarationName(key: "type " + name, name: name, kind: "type declaration", overload: "", span: span), onto: declaredConstructorNames(decl: decl, names: names)),
    DExtern(path: _, fns: fns, span: _) =>
      list.fold(over: fns, from: names, with: (acc: List<DeclarationName>, fn: ExternFn) => list.prepend(item: externFnDeclarationName(fn: fn, tag: "extern"), onto: acc)),
    DExternTarget(path: _, target: target, body: ExternDeclarations(types: types, functionTypes: functionTypes, constants: constants, callbacks: callbacks, functions: functions), span: _) => {
      let tag = match target { ExternWeb => "web", ExternPosix => "posix" }
      let withForeignTypes = list.fold(over: types, from: names, with: (acc: List<DeclarationName>, ty: ExternType) => list.prepend(item: DeclarationName(key: "type " + ty.local, name: ty.local, kind: "type declaration", overload: tag, span: ty.span), onto: acc))
      let withTypes = list.fold(over: functionTypes, from: withForeignTypes, with: (acc: List<DeclarationName>, ty: ExternFunctionType) => list.prepend(item: DeclarationName(key: "type " + ty.local, name: ty.local, kind: "type declaration", overload: tag, span: ty.span), onto: acc))
      let withConstants = list.fold(over: constants, from: withTypes, with: (acc: List<DeclarationName>, constant: ExternConstant) => list.prepend(item: DeclarationName(key: constant.local, name: constant.local, kind: "value declaration", overload: tag, span: constant.span), onto: acc))
      let withCallbacks = list.fold(over: callbacks, from: withConstants, with: (acc: List<DeclarationName>, callback: ExternCallback) => list.prepend(item: DeclarationName(key: callback.local, name: callback.local, kind: "value declaration", overload: tag, span: callback.span), onto: acc))
      produce list.fold(over: functions, from: withCallbacks, with: (acc: List<DeclarationName>, foreignFunction: ExternCFunction) => list.prepend(item: externFnDeclarationName(fn: foreignFunction.signature, tag: tag), onto: acc))
    },
    DFunction(name: name, generics: generics, params: params, ret: _, body: _, exported: _, isAsync: _, span: span) =>
      list.prepend(item: DeclarationName(key: name, name: name, kind: "function declaration", overload: declarationOverloadKey(name: name, params: params, generics: generics), span: span), onto: names),
    DLet(name: name, linear: _, ty: _, value: _, exported: _, span: span) =>
      list.prepend(item: DeclarationName(key: name, name: name, kind: "value declaration", overload: "", span: span), onto: names),
    _ => names,
  })
  let top = checkDeclarationNames(names: list.reverse(of: names), diags: diags)
  return list.fold(over: decls, from: top, with: (checked: List<Diagnostic>, decl: Decl) => match decl {
    DFunction(name: _, generics: generics, params: params, ret: _, body: _, exported: _, isAsync: _, span: span) =>
      checkParameterNames(params: params, diags: checkGenericNames(generics: generics, span: span, diags: checked)),
    DLaw(name: _, params: params, claim: _, exported: _, span: _) => checkParameterNames(params: params, diags: checked),
    DProof(target: _, params: params, body: _, span: _) => checkParameterNames(params: params, diags: checked),
    DTypeEquation(name: _, linear: _, generics: generics, rhs: _, exported: _, span: span) =>
      checkGenericNames(generics: generics, span: span, diags: checked),
    DExtern(path: _, fns: fns, span: _) => list.fold(over: fns, from: checked, with: (acc: List<Diagnostic>, fn: ExternFn) => checkExternFnParameterNames(fn: fn, diags: acc)),
    DExternTarget(path: _, target: _, body: ExternDeclarations(types: _, functionTypes: _, constants: _, callbacks: _, functions: functions), span: _) =>
      list.fold(over: functions, from: checked, with: (acc: List<Diagnostic>, foreignFunction: ExternCFunction) => checkExternFnParameterNames(fn: foreignFunction.signature, diags: acc)),
    DType(name: _, linear: _, generics: generics, ctors: ctors, exported: _, span: span) =>
      list.fold(over: ctors, from: checkGenericNames(generics: generics, span: span, diags: checked), with: (fieldDiags: List<Diagnostic>, ctor: Ctor) => match ctor {
        CtorShape(name: _, fields: fields) =>
          checkDeclarationNames(names: list.map(over: fields, transform: (field: CtorField) => DeclarationName(key: field.name, name: field.name, kind: "constructor field", overload: "", span: span)), diags: fieldDiags),
        _ => fieldDiags,
      }),
    DTypeSubset(name: _, linear: _, generics: generics, constructors: constructors, parent: _, exported: _, span: span) =>
      checkDeclarationNames(names: list.map(over: constructors, transform: (name: String) => DeclarationName(key: name, name: name, kind: "subset constructor", overload: "", span: span)), diags: checkGenericNames(generics: generics, span: span, diags: checked)),
    _ => checked,
  })
}

function ctorDeclaredName(ctor: Ctor): String {
  return match ctor {
    CtorNullary(name: name) => name,
    CtorPayload(name: name, ty: _) => name,
    CtorShape(name: name, fields: _) => name,
  }
}

function declaredConstructorNames(decl: Decl, names: List<DeclarationName>): List<DeclarationName> {
  return match decl {
    DType(name: _, linear: _, generics: _, ctors: ctors, exported: _, span: span) =>
      list.fold(over: ctors, from: names, with: (acc: List<DeclarationName>, ctor: Ctor) => list.prepend(item: DeclarationName(key: "constructor " + ctorDeclaredName(ctor: ctor), name: ctorDeclaredName(ctor: ctor), kind: "constructor", overload: "", span: span), onto: acc)),
    _ => names,
  }
}

function externFnDeclarationName(fn: ExternFn, tag: String): DeclarationName {
  let local = match fn.rename { Some(name) => name, None => fn.foreign }
  return DeclarationName(key: local, name: local, kind: "function declaration", overload: tag, span: fn.span)
}

function checkParameterNames(params: List<Param>, diags: List<Diagnostic>): List<Diagnostic> {
  return checkDeclarationNames(names: list.map(over: params, transform: (param: Param) => DeclarationName(key: param.name, name: param.name, kind: "parameter", overload: "", span: param.span)), diags: diags)
}

function checkExternFnParameterNames(fn: ExternFn, diags: List<Diagnostic>): List<Diagnostic> {
  return checkParameterNames(params: fn.params, diags: checkGenericNames(generics: fn.generics, span: fn.span, diags: diags))
}

function checkGenericNames(generics: List<String>, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return checkDeclarationNames(names: list.map(over: generics, transform: (name: String) => DeclarationName(key: name, name: name, kind: "generic parameter", overload: "", span: span)), diags: diags)
}

function declarationOverloadKey(name: String, params: List<Param>, generics: List<String>): String {
  return match params {
    [left, right] => if (isOperatorMethodName(name: name) == Yes) {
      produce operatorTypeKey(method: name, left: teToTyWithGenerics(te: left.ty, generics: generics), right: teToTyWithGenerics(te: right.ty, generics: generics))
    } else { produce "" },
    [subject] => if (isUnaryProtocolName(name: name) == Yes) {
      produce unaryProtocolKey(method: name, subject: teToTyWithGenerics(te: subject.ty, generics: generics))
    } else { produce "" },
    _ => "",
  }
}

function checkDeclarationNames(names: List<DeclarationName>, diags: List<Diagnostic>): List<Diagnostic> {
  let sorted = list.sort(over: names, by: (left: DeclarationName, right: DeclarationName) => match string.compare(left: left.key, right: right.key) {
    Equal => string.compare(left: left.overload, right: right.overload),
    order => order,
  })
  return checkAdjacentDeclarationNames(names: sorted, diags: diags)
}

function checkAdjacentDeclarationNames(names: List<DeclarationName>, diags: List<Diagnostic>): List<Diagnostic> {
  return match names {
    [first, second, ...rest] => {
      let checked = if (first.key == second.key && (first.overload == "" || first.overload == second.overload)) {
        produce list.append(item: diag.error(code: "E0301", span: second.span, message: "duplicate " + second.kind + " `" + second.name + "`"), onto: diags)
      } else { produce diags }
      produce checkAdjacentDeclarationNames(names: list.prepend(item: second, onto: rest), diags: checked)
    },
    _ => diags,
  }
}

function preludeEnv(env: Env): Env {
  return bindMany(names: recordFieldNames(fields: builtinConstructorTypes), env: bindMany(names: ["true", "false", "void", "Never"], env: env))
}



function preludeTypeEnv(tenv: TypeEnv): TypeEnv {
  let named = list.fold(over: preludeTypeNames(), from: bindTy(tenv: tenv, name: "void", ty: TUnit), with: (environment: TypeEnv, name: String) => bindTy(tenv: environment, name: typeNameKey(name: name), ty: TNamed(preludeNominalName(name: name))))
  return list.fold(over: builtinConstructorTypes, from: named, with: (environment: TypeEnv, constructor: NamedValue<Ty>) => bindTyKnown(tenv: bindTyKnown(tenv: environment, name: bareConstructorAccessKey(name: constructor.name), ty: constructor.value, known: KBool(value: LitFalse)), name: constructor.name, ty: constructor.value, known: match constructor.value { TFun(params: _, ret: _) => KUnknown, _ => KTag(name: constructor.name) }))
}


function bindMany(names: List<String>, env: Env): Env {
  return match names {
    [] => env,
    [n, ...rest] => bindMany(names: rest, env: bind(name: n, env: env)),
  }
}

function bind(name: String, env: Env): Env {
  return Env(
    names: list.prepend(item: name, onto: env.names),
    typeArities: env.typeArities,
  )
}

function bindTypeName(name: String, env: Env): Env {
  return bindTypeArity(name: name, arity: UnknownArity, env: env)
}

function bindTypeArity(name: String, arity: TypeArity, env: Env): Env {
  return Env(
    names: env.names,
    typeArities: list.prepend(item: NamedValue(name: name, value: arity), onto: env.typeArities),
  )
}

function bindGenericNames(generics: List<String>, env: Env): Env {
  return match generics {
    [] => env,
    [name, ...rest] => bindGenericNames(generics: rest, env: bindTypeArity(name: name, arity: TypeParameter, env: env)),
  }
}

function isBound(name: String, env: Env): Pred {
  return match list.find(in: env.names, item: name) {
    Some(_) => Yes,
    None => No,
  }
}

function bindImports(imports: List<Import>, env: Env): Env {
  return match imports {
    [] => env,
    [imp, ...rest] => bindImports(imports: rest, env: bindImport(imp: imp, env: env)),
  }
}

function bindImport(imp: Import, env: Env): Env {
  return match imp {
    ImpPlain(path: path, span: _) => bind(name: moduleAliasFromPath(path: path), env: env),
    ImpAlias(path: _, name: name, span: _) => bind(name: name, env: env),
    // Only uppercase names bind (types/ctors). Lowercase items are rejected above.
    ImpNamed(path: _, items: items, span: _) => bindNamedItems(items: items, env: env),
  }
}

function bindNamedItems(items: List<ImportItem>, env: Env): Env {
  return match items {
    [] => env,
    [item, ...rest] => if (item.isType == Yes) {
      // `type X` makes X available only in type expressions. Constructors and
      // other runtime values require an explicit bare `X` import.
      produce bindNamedItems(
        items: rest,
        env: bindTypeName(name: item.name, env: env),
      )
    } else if (util.isUpperIdent(name: item.name) == Yes) {
      produce bindNamedItems(items: rest, env: bind(name: item.name, env: env))
    } else {
      produce bindNamedItems(items: rest, env: env)
    },
  }
}

function moduleAliasFromPath(path: String): String {
  // "uno:list" → list, "posix:io" → io, "file:./util.uno" → util
  let n = string.length(of: path)
  // find last / or :
  let cut = lastSep(path: path, i: 0, last: 0)
  let base = string.slice(of: path, from: cut, to: n)
  if (util.endsWith(s: base, suffix: ".uno") == Yes) {
    let m = string.length(of: base)
    return string.slice(of: base, from: 0, to: match m - 4 {
      Ok(v) => v,
      Err(_) => m,
    })
  } else {
    return base
  }
}

function lastSep(path: String, i: Int, last: Int): Int {
  let n = string.length(of: path)
  if (!(i < n)) {
    return last
  } else {
    let ch = util.charAt(s: path, i: i)
    let i2 = match i + 1 {
      Ok(v) => v,
      Err(_) => i,
    }
    if (ch == "/" || ch == ":") {
      return lastSep(path: path, i: i2, last: i2)
    } else {
      return lastSep(path: path, i: i2, last: last)
    }
  }
}

/// §4.1: an initializer must not read its own binding or a later one, directly or
/// through any function it runs. A lambda that is only stored does not run.
function checkModuleLetOrder(decls: List<Decl>, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  let lets = moduleLetInitializers(decls: decls, position: 0)
  if (lets == []) {
    return diags
  }
  let letIndex = list.fold(over: lets, from: emptyIndex(), with: (index: TypeEnv, entry: ModuleLetInit) =>
    if (entry.name == "_") { produce index } else { produce indexPutInt(index: index, key: entry.name, value: entry.position) })
  let functions = list.fold(over: decls, from: [], with: (found: List<InitFunction>, decl: Decl) => match decl {
    DFunction(name: name, generics: _, params: params, ret: _, body: body, exported: _, isAsync: _, span: _) =>
      list.prepend(item: InitFunction(name: name, params: params, body: body), onto: found),
    _ => found,
  })
  let functionNames = list.fold(over: functions, from: emptyIndex(), with: (index: TypeEnv, fn: InitFunction) => indexMark(index: index, key: fn.name))
  let conservative = InitGraph(functions: functionNames, lets: letIndex, invoked: emptyIndex(), allInvoked: Yes, tenv: tenv)
  let letSummaries = summarizeModuleLets(lets: lets, graph: conservative, summaries: emptyIndex())
  let reachesFunctions = list.fold(over: lets, from: No, with: (found: Pred, entry: ModuleLetInit) =>
    found == Yes || initSummaryReachesFunction(edges: initSummary(node: "init:" + entry.key, summaries: letSummaries).edges) == Yes
      || (entry.name != "_" && initSummaryReachesFunction(edges: initSummary(node: "call:" + entry.name, summaries: letSummaries).edges) == Yes) ? Yes : No)
  let summaries = if (reachesFunctions == Yes) {
    // A parameter that is only stored, or forwarded to a function that never calls it,
    // is not called.
    let invoked = solveInvokedParams(functions: functions, functionNames: functionNames, lets: letIndex, tenv: tenv, table: emptyIndex(), known: 0)
    let graph = InitGraph(functions: functionNames, lets: letIndex, invoked: invoked, allInvoked: No, tenv: tenv)
    let withLets = summarizeModuleLets(lets: lets, graph: graph, summaries: emptyIndex())
    produce list.fold(over: functions, from: withLets, with: (acc: TypeEnv, fn: InitFunction) => {
      let scope = InitScope(bound: initParamNames(params: fn.params), aliases: [])
      let body = initExecBlock(items: fn.body, scope: scope, graph: graph, acc: emptyInitEffects())
      let result = initLatentBlock(items: fn.body, scope: scope, graph: graph, acc: emptyInitEffects())
      produce mergeInitSummary(node: "result:" + fn.name, effects: result, summaries: mergeInitSummary(node: "body:" + fn.name, effects: body, summaries: acc))
    })
  } else {
    produce letSummaries
  }
  let order = list.fold(over: lets, from: InitOrder(visited: emptyIndex(), order: []), with: (state: InitOrder, entry: ModuleLetInit) =>
    initOrderVisit(node: "init:" + entry.key, summaries: summaries, state: state))
  let latest = relaxInitReads(order: list.reverse(of: order.order), summaries: summaries, lets: letIndex, values: emptyIndex())
  return list.fold(over: lets, from: diags, with: (acc: List<Diagnostic>, entry: ModuleLetInit) =>
    reportInitOrder(entry: entry, all: lets, summaries: summaries, lets: letIndex, latest: latest, diags: acc))
}

export function moduleInvokedParameters(module: Module): List<NamedValue<List<String>>> {
  let candidates = list.fold(over: module.decls, from: No, with: (found: Pred, decl: Decl) => if (found == Yes) { produce Yes } else { produce match decl {
    DFunction(name: _, generics: generics, params: params, ret: _, body: _, exported: Exported, isAsync: _, span: _) => paramsMayCarryFunction(params: params, generics: generics),
    _ => No,
  } })
  if (candidates == No) {
    return []
  }
  let functions = list.fold(over: module.decls, from: [], with: (found: List<InitFunction>, decl: Decl) => match decl {
    DFunction(name: name, generics: _, params: params, ret: _, body: body, exported: _, isAsync: _, span: _) =>
      list.prepend(item: InitFunction(name: name, params: params, body: body), onto: found),
    _ => found,
  })
  // This module's imports are not loaded here, and an extern is opaque; either may
  // run functions carried by its arguments.
  let externs = moduleExternFunctions(decls: module.decls)
  let functionNames = list.fold(over: externs, from: list.fold(over: functions, from: emptyIndex(), with: (index: TypeEnv, fn: InitFunction) => indexMark(index: index, key: fn.name)), with: (index: TypeEnv, fn: InitFunction) => indexMark(index: index, key: "extern:" + fn.name))
  let table = solveInvokedParams(functions: functions, functionNames: functionNames, lets: emptyIndex(), tenv: bindTy(tenv: bindImportTypes(imports: module.imports, tenv: emptyIndex()), name: conservativeImportsKey(), ty: TBool), table: emptyIndex(), known: 0)
  return list.fold(over: module.decls, from: [], with: (found: List<NamedValue<List<String>>>, decl: Decl) => match decl {
    DFunction(name: name, generics: generics, params: params, ret: _, body: _, exported: Exported, isAsync: _, span: _) =>
      paramsMayCarryFunction(params: params, generics: generics) == Yes ?
        list.append(item: NamedValue(name: name, value: initInvokedLabels(name: name, table: table)), onto: found) : found,
    _ => found,
  })
}

function conservativeImportsKey(): String {
  return "__uno_conservative_imports"
}

function moduleExternFunctions(decls: List<Decl>): List<InitFunction> {
  return list.fold(over: decls, from: [], with: (found: List<InitFunction>, decl: Decl) => match decl {
    DExtern(path: _, fns: fns, span: _) => list.fold(over: fns, from: found, with: (acc: List<InitFunction>, fn: ExternFn) =>
      list.prepend(item: InitFunction(name: match fn.rename { Some(local) => local, None => fn.foreign }, params: fn.params, body: []), onto: acc)),
    DExternTarget(path: _, target: _, body: ExternDeclarations(types: _, functionTypes: _, constants: _, callbacks: _, functions: functions), span: _) =>
      list.fold(over: externCFunctionSignatures(functions: functions, acc: []), from: found, with: (acc: List<InitFunction>, fn: ExternFn) =>
        list.prepend(item: InitFunction(name: match fn.rename { Some(local) => local, None => fn.foreign }, params: fn.params, body: []), onto: acc)),
    _ => found,
  })
}

export function moduleLetsMention(module: Module, name: String): Pred {
  return list.fold(over: module.decls, from: No, with: (found: Pred, decl: Decl) => found == Yes ? Yes : match decl {
    DLet(name: _, linear: _, ty: _, value: value, exported: _, span: _) => exprCapturesName(e: value, name: name, bound: []),
    _ => No,
  })
}

export function moduleLetsCallLocalFunction(module: Module): Pred {
  let values = list.fold(over: module.decls, from: [], with: (found: List<Expr>, decl: Decl) => match decl {
    DLet(name: _, linear: _, ty: _, value: value, exported: _, span: _) => list.prepend(item: value, onto: found),
    _ => found,
  })
  if (values == []) {
    return No
  }
  let named = list.fold(over: module.decls, from: No, with: (found: Pred, decl: Decl) => found == Yes ? Yes : match decl {
    DFunction(name: name, generics: _, params: _, ret: _, body: _, exported: _, isAsync: _, span: _) =>
      exprsCapture(items: values, query: CaptureName(name), bound: []),
    _ => No,
  })
  if (named == Yes) {
    return Yes
  }
  let protocols = list.fold(over: module.decls, from: No, with: (found: Pred, decl: Decl) => found == Yes ? Yes : match decl {
    DFunction(name: name, generics: _, params: _, ret: _, body: _, exported: _, isAsync: _, span: _) =>
      isOperatorMethodName(name: name) == Yes || isUnaryProtocolName(name: name) == Yes ? Yes : No,
    _ => No,
  })
  return protocols == Yes ? exprsCapture(items: values, query: CaptureProtocol, bound: []) : No
}

function paramsMayCarryFunction(params: List<Param>, generics: List<String>): Pred {
  return list.fold(over: params, from: No, with: (carries: Pred, param: Param) =>
    if (carries == Yes) { produce Yes } else { produce typeExprMayCarryFunction(te: param.ty, generics: generics) })
}

function typeExprMayCarryFunction(te: TypeExpr, generics: List<String>): Pred {
  return match te {
    TEFun(params: _, ret: _) => Yes,
    TENamed(name: name, args: args, linear: _) => if (nameInList(names: generics, name: name) == Yes) {
      produce Yes
    } else if (isScalarTypeName(name: name) == Yes || name == "ArithError" || name == "Utf8Error") {
      produce No
    } else if (name == "List" || name == "Option" || name == "Result" || name == "AsyncResult") {
      produce list.fold(over: args, from: No, with: (carries: Pred, arg: TypeExpr) => if (carries == Yes) { produce Yes } else { produce typeExprMayCarryFunction(te: arg, generics: generics) })
    } else {
      produce Yes
    },
    TERecord(fields: fields) => list.fold(over: fields, from: No, with: (carries: Pred, field: NamedValue<TypeExpr>) => if (carries == Yes) { produce Yes } else { produce typeExprMayCarryFunction(te: field.value, generics: generics) }),
    _ => No,
  }
}

function solveInvokedParams(functions: List<InitFunction>, functionNames: TypeEnv, lets: TypeEnv, tenv: TypeEnv, table: TypeEnv, known: Int): TypeEnv {
  let graph = InitGraph(functions: functionNames, lets: lets, invoked: table, allInvoked: No, tenv: tenv)
  let next = list.fold(over: functions, from: table, with: (acc: TypeEnv, fn: InitFunction) => {
    let scope = InitScope(bound: initParamNames(params: fn.params), aliases: [])
    let effects = initExecBlock(items: fn.body, scope: scope, graph: graph, acc: emptyInitEffects())
    let labels = list.fold(over: fn.params, from: initInvokedLabels(name: fn.name, table: acc), with: (names: List<String>, param: Param) =>
      if (nameInList(names: effects.invokes, name: param.name) == Yes && nameInList(names: names, name: param.name) == No) { produce list.prepend(item: param.name, onto: names) } else { produce names })
    produce indexPutNames(index: acc, key: fn.name, names: labels)
  })
  let total = list.fold(over: functions, from: 0, with: (count: Int, fn: InitFunction) =>
    match count + match list.length(of: initInvokedLabels(name: fn.name, table: next)) { Ok(n) => n, Err(_) => 0 } { Ok(sum) => sum, Err(_) => count })
  return if (total > known) { produce solveInvokedParams(functions: functions, functionNames: functionNames, lets: lets, tenv: tenv, table: next, known: total) } else { produce next }
}

/// The `TypeEnv` bucket hash reads only a key's first byte and length, so keys that
/// share a prefix (`init:v0` … `init:v399`) would land in one bucket; leading with the
/// last character spreads them.
function emptyIndex(): TypeEnv {
  return TypeEnv(
    q0: TypeBindQuad(b0: [], b1: [], b2: [], b3: []),
    q1: TypeBindQuad(b0: [], b1: [], b2: [], b3: []),
    q2: TypeBindQuad(b0: [], b1: [], b2: [], b3: []),
    q3: TypeBindQuad(b0: [], b1: [], b2: [], b3: []),
    moduleBinds: [],
    shadowsInt: No,
    hasOperators: No,
    nextIdentity: 0,
  )
}

function spreadKey(key: String): String {
  let length = string.length(of: key)
  return match length - 1 {
    Ok(last) => if (last >= 0) { produce string.slice(of: key, from: last, to: length) + key } else { produce key },
    Err(_) => key,
  }
}

function indexHas(index: TypeEnv, key: String): Pred {
  return hasTyBinding(tenv: index, name: spreadKey(key: key))
}

function indexMark(index: TypeEnv, key: String): TypeEnv {
  return bindTy(tenv: index, name: spreadKey(key: key), ty: TUnit)
}

function indexPutInt(index: TypeEnv, key: String, value: Int): TypeEnv {
  return bindTyKnown(tenv: index, name: spreadKey(key: key), ty: TInt, known: KInt(value: value))
}

function indexInt(index: TypeEnv, key: String): Option<Int> {
  return match lookupKnown(tenv: index, name: spreadKey(key: key)) {
    KInt(value: value) => Some(value),
    _ => None,
  }
}

function indexPutNames(index: TypeEnv, key: String, names: List<String>): TypeEnv {
  return bindTy(tenv: index, name: spreadKey(key: key), ty: TRecord(fields: list.map(over: names, transform: (name: String) => NamedValue(name: name, value: TUnit))))
}

function indexNames(index: TypeEnv, key: String): List<String> {
  return match lookupTy(tenv: index, name: spreadKey(key: key)) {
    TRecord(fields: fields) => recordFieldNames(fields: fields),
    _ => [],
  }
}

type ModuleLetInit = ModuleLetInit(name: String, key: String, value: Expr, position: Int, span: Span)

type InitFunction = InitFunction(name: String, params: List<Param>, body: List<Expr>)

type InitEffects = InitEffects(reads: List<String>, edges: List<String>, invokes: List<String>)

type InitScope = InitScope(bound: List<String>, aliases: List<NamedValue<Expr>>)

type InitGraph = InitGraph(functions: TypeEnv, lets: TypeEnv, invoked: TypeEnv, allInvoked: Pred, tenv: TypeEnv)

type InitOrder = InitOrder(visited: TypeEnv, order: List<String>)

function emptyInitEffects(): InitEffects {
  return InitEffects(reads: [], edges: [], invokes: [])
}

function moduleLetInitializers(decls: List<Decl>, position: Int): List<ModuleLetInit> {
  return match decls {
    [] => [],
    [DLet(name: name, linear: _, ty: _, value: value, exported: _, span: span), ...rest] => {
      let next = match position + 1 { Ok(n) => n, Err(_) => panic("module let position overflow") }
      // `let _ = …` runs at load too, but no other value can read it.
      let key = if (name == "_") { produce "_#" + util.intToString(n: position) } else { produce name }
      produce list.prepend(item: ModuleLetInit(name: name, key: key, value: value, position: position, span: span), onto: moduleLetInitializers(decls: rest, position: next))
    },
    [_, ...rest] => moduleLetInitializers(decls: rest, position: position),
  }
}

function initParamNames(params: List<Param>): List<String> {
  return list.map(over: params, transform: (param: Param) => param.name)
}

function initInvokedLabels(name: String, table: TypeEnv): List<String> {
  return indexNames(index: table, key: name)
}

function summarizeModuleLets(lets: List<ModuleLetInit>, graph: InitGraph, summaries: TypeEnv): TypeEnv {
  return list.fold(over: lets, from: summaries, with: (acc: TypeEnv, entry: ModuleLetInit) => {
    let scope = InitScope(bound: [], aliases: [])
    let init = mergeInitSummary(node: "init:" + entry.key, effects: initExec(e: entry.value, scope: scope, graph: graph, acc: emptyInitEffects()), summaries: acc)
    produce if (entry.name == "_") { produce init } else {
      let called = mergeInitSummary(node: "call:" + entry.name, effects: initLatent(e: entry.value, scope: scope, graph: graph, acc: emptyInitEffects()), summaries: init)
      let returned = match entry.value {
        ELambda(params: params, body: body, span: _) => initLatent(e: body, scope: initBind(names: initParamNames(params: params), scope: scope), graph: graph, acc: emptyInitEffects()),
        _ => initLatent(e: entry.value, scope: scope, graph: graph, acc: emptyInitEffects()),
      }
      produce mergeInitSummary(node: "result:" + entry.name, effects: returned, summaries: called)
    }
  })
}

function mergeInitSummary(node: String, effects: InitEffects, summaries: TypeEnv): TypeEnv {
  let key = spreadKey(key: node)
  let known = match lookupTy(tenv: summaries, name: key) { TRecord(fields: fields) => fields, _ => [] }
  let withReads = list.fold(over: effects.reads, from: known, with: (fields: List<NamedValue<Ty>>, name: String) => list.prepend(item: NamedValue(name: name, value: TUnit), onto: fields))
  let withEdges = list.fold(over: effects.edges, from: withReads, with: (fields: List<NamedValue<Ty>>, name: String) => list.prepend(item: NamedValue(name: name, value: TBool), onto: fields))
  return bindTy(tenv: summaries, name: key, ty: TRecord(fields: withEdges))
}

function initSummary(node: String, summaries: TypeEnv): InitEffects {
  return match lookupTy(tenv: summaries, name: spreadKey(key: node)) {
    TRecord(fields: fields) => list.fold(over: fields, from: emptyInitEffects(), with: (acc: InitEffects, field: NamedValue<Ty>) => match field.value {
      TBool => InitEffects(reads: acc.reads, edges: list.prepend(item: field.name, onto: acc.edges), invokes: acc.invokes),
      _ => InitEffects(reads: list.prepend(item: field.name, onto: acc.reads), edges: acc.edges, invokes: acc.invokes),
    }),
    _ => emptyInitEffects(),
  }
}

function initSummaryReachesFunction(edges: List<String>): Pred {
  return match edges {
    [] => No,
    [edge, ...rest] => if (util.startsWith(s: edge, prefix: "body:") == Yes || util.startsWith(s: edge, prefix: "result:") == Yes) { produce Yes } else { produce initSummaryReachesFunction(edges: rest) },
  }
}

function initRead(name: String, scope: InitScope, graph: InitGraph, acc: InitEffects): InitEffects {
  return if (nameInList(names: scope.bound, name: name) == No && indexHas(index: graph.lets, key: name) == Yes) {
    produce InitEffects(reads: list.prepend(item: name, onto: acc.reads), edges: acc.edges, invokes: acc.invokes)
  } else {
    produce acc
  }
}

function initEdge(node: String, acc: InitEffects): InitEffects {
  return InitEffects(reads: acc.reads, edges: list.prepend(item: node, onto: acc.edges), invokes: acc.invokes)
}

function isInitFunction(name: String, graph: InitGraph): Pred {
  return indexHas(index: graph.functions, key: name)
}

function isInitLet(name: String, graph: InitGraph): Pred {
  return indexHas(index: graph.lets, key: name)
}

function initProtocol(method: String, graph: InitGraph, acc: InitEffects): InitEffects {
  return if (isInitFunction(name: method, graph: graph) == Yes) { produce initEdge(node: "body:" + method, acc: acc) } else { produce acc }
}

function initAlias(name: String, aliases: List<NamedValue<Expr>>): Option<Expr> {
  return match aliases {
    [] => None,
    [alias, ...rest] => if (alias.name == name) { produce Some(alias.value) } else { produce initAlias(name: name, aliases: rest) },
  }
}

function initBind(names: List<String>, scope: InitScope): InitScope {
  return InitScope(
    bound: list.fold(over: names, from: scope.bound, with: (bound: List<String>, name: String) => list.prepend(item: name, onto: bound)),
    aliases: list.fold(over: names, from: scope.aliases, with: (aliases: List<NamedValue<Expr>>, name: String) => initDropAllAliases(name: name, aliases: aliases)),
  )
}

function initBindPattern(names: List<String>, source: Expr, scope: InitScope): InitScope {
  let bound = initBind(names: names, scope: scope)
  return InitScope(bound: bound.bound, aliases: list.fold(over: names, from: bound.aliases, with: (aliases: List<NamedValue<Expr>>, name: String) =>
    list.prepend(item: NamedValue(name: name, value: source), onto: aliases)))
}

function isEagerModule(path: String): Pred {
  return if (path == "uno:list" || path == "uno:option" || path == "uno:result" || path == "uno:dict" || path == "uno:set" || path == "uno:string") { produce Yes } else { produce No }
}

function initExec(e: Expr, scope: InitScope, graph: InitGraph, acc: InitEffects): InitEffects {
  return match e {
    EInt(value: _, span: _) | EFloat(value: _, span: _) | EBool(value: _, span: _) | EStr(value: _, span: _) => acc,
    ETemplate(tag: tag, head: _, interpolations: holes, span: _) => {
      let values = templateValues(interpolations: holes)
      produce match tag {
        None => initExecAll(items: values, scope: scope, graph: graph, acc: match values { [] => acc, _ => initProtocol(method: "toString", graph: graph, acc: acc) }),
        Some(callee) => initCall(callee: callee, args: list.map(over: values, transform: (value: Expr) => LabeledValue(label: None, value: value)), extra: [], scope: scope, graph: graph, acc: acc),
      }
    },
    EVar(name: name, span: _) => initRead(name: name, scope: scope, graph: graph, acc: acc),
    ECall(callee: callee, args: args, span: _) => initCall(callee: callee, args: args, extra: [], scope: scope, graph: graph, acc: acc),
    EPipe(op: _, subject: subject, stage: stage, span: _) => match stage {
      ECall(callee: callee, args: args, span: _) => initCall(callee: callee, args: args, extra: [subject], scope: scope, graph: graph, acc: acc),
      _ => initCall(callee: stage, args: [], extra: [subject], scope: scope, graph: graph, acc: acc),
    },
    EBinary(op: op, left: left, right: right, span: _) => {
      let operands = initExecAll(items: [left, right], scope: scope, graph: graph, acc: acc)
      produce match op {
        OpAnd | OpOr => initProtocol(method: "toBool", graph: graph, acc: operands),
        _ => match binaryMethodName(op: op) {
          Some(method) => initProtocol(method: method, graph: graph, acc: operands),
          None => operands,
        },
      }
    },
    EUnary(op: op, operand: operand, span: _) => {
      let evaluated = initExec(e: operand, scope: scope, graph: graph, acc: acc)
      produce match op {
        UNeg => initProtocol(method: "neg", graph: graph, acc: evaluated),
        UNot => initProtocol(method: "toBool", graph: graph, acc: evaluated),
        UBorrow => evaluated,
      }
    },
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => initExecAll(items: [storage, offset], scope: scope, graph: graph, acc: acc),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => {
      let tested = initProtocol(method: "toBool", graph: graph, acc: initExec(e: cond, scope: scope, graph: graph, acc: acc))
      produce initExecBlock(items: elseItems, scope: scope, graph: graph, acc: initExecBlock(items: thenItems, scope: scope, graph: graph, acc: tested))
    },
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) =>
      initExecAll(items: [thenExpr, elseExpr], scope: scope, graph: graph, acc: initProtocol(method: "toBool", graph: graph, acc: initExec(e: cond, scope: scope, graph: graph, acc: acc))),
    EMatch(scrut: scrut, arms: arms, span: _) => list.fold(over: arms, from: initExec(e: scrut, scope: scope, graph: graph, acc: acc), with: (effects: InitEffects, arm: MatchArm) => {
      let armScope = initBindPattern(names: captureBoundPattern(pat: arm.pattern, bound: []), source: scrut, scope: scope)
      let guarded = match arm.guard {
        None => effects,
        Some(condition) => initExec(e: condition, scope: armScope, graph: graph, acc: effects),
      }
      produce initExec(e: arm.body, scope: armScope, graph: graph, acc: guarded)
    }),
    EBlock(items: items, span: _) => initExecBlock(items: items, scope: scope, graph: graph, acc: acc),
    ELet(name: _, linear: _, ty: _, value: value, span: _) | ELetPattern(pat: _, value: value, span: _) => initExec(e: value, scope: scope, graph: graph, acc: acc),
    ELambda(params: _, body: _, span: _) => acc,
    EList(items: items, span: _) => initExecAll(items: items, scope: scope, graph: graph, acc: acc),
    ERecord(fields: fields, span: _) => initExecAll(items: recordValues(fields: fields), scope: scope, graph: graph, acc: acc),
    EDict(entries: entries, span: _) => initExecAll(items: dictionaryValues(entries: entries), scope: scope, graph: graph, acc: initExecAll(items: dictionaryKeys(entries: entries), scope: scope, graph: graph, acc: acc)),
    EField(base: base, name: _, span: _) | EOptionalField(base: base, name: _, span: _) => initExec(e: base, scope: scope, graph: graph, acc: acc),
    EIndex(base: base, index: index, span: _) => initExecAll(items: [base, index], scope: scope, graph: graph, acc: acc),
    ETry(inner: inner, span: _) | EAwait(inner: inner, span: _) | EReturn(inner: inner, span: _)
    | EProduce(inner: inner, span: _) | EPanic(inner: inner, span: _) | EInspect(inner: inner, span: _) =>
      initExec(e: inner, scope: scope, graph: graph, acc: acc),
  }
}

function initExecAll(items: List<Expr>, scope: InitScope, graph: InitGraph, acc: InitEffects): InitEffects {
  return list.fold(over: items, from: acc, with: (effects: InitEffects, item: Expr) => initExec(e: item, scope: scope, graph: graph, acc: effects))
}

function initExecBlock(items: List<Expr>, scope: InitScope, graph: InitGraph, acc: InitEffects): InitEffects {
  return match items {
    [] => acc,
    [ELet(name: local, linear: _, ty: _, value: value, span: _), ...rest] =>
      initExecBlock(items: rest, scope: initBindLocal(name: local, value: value, scope: scope), graph: graph, acc: initExec(e: value, scope: scope, graph: graph, acc: acc)),
    [ELetPattern(pat: pat, value: value, span: _), ...rest] =>
      initExecBlock(items: rest, scope: initBindPattern(names: captureBoundPattern(pat: pat, bound: []), source: value, scope: scope), graph: graph, acc: initExec(e: value, scope: scope, graph: graph, acc: acc)),
    [item, ...rest] => initExecBlock(items: rest, scope: scope, graph: graph, acc: initExec(e: item, scope: scope, graph: graph, acc: acc)),
  }
}

/// An older alias of the same name stays underneath (`let thunk = thunk` resolves
/// to the outer `thunk`).
function initBindLocal(name: String, value: Expr, scope: InitScope): InitScope {
  let aliases = match value {
    ELambda(params: _, body: _, span: _) | EVar(name: _, span: _) | EField(base: EVar(name: _, span: _), name: _, span: _) => list.prepend(item: NamedValue(name: name, value: value), onto: scope.aliases),
    _ => initDropAllAliases(name: name, aliases: scope.aliases),
  }
  return InitScope(bound: list.prepend(item: name, onto: scope.bound), aliases: aliases)
}

function initUnbindLatest(name: String, scope: InitScope): InitScope {
  return InitScope(bound: initRemoveFirstName(names: scope.bound, name: name), aliases: initDropAlias(name: name, aliases: scope.aliases))
}

function initRemoveFirstName(names: List<String>, name: String): List<String> {
  return match names {
    [] => [],
    [first, ...rest] => first == name ? rest : list.prepend(item: first, onto: initRemoveFirstName(names: rest, name: name)),
  }
}

function initDropAllAliases(name: String, aliases: List<NamedValue<Expr>>): List<NamedValue<Expr>> {
  return match aliases {
    [] => [],
    [alias, ...rest] => alias.name == name ? initDropAllAliases(name: name, aliases: rest) : list.prepend(item: alias, onto: initDropAllAliases(name: name, aliases: rest)),
  }
}

function initCall(callee: Expr, args: List<LabeledValue<Expr>>, extra: List<Expr>, scope: InitScope, graph: InitGraph, acc: InitEffects): InitEffects {
  let evaluated = initExecAll(items: extra, scope: scope, graph: graph, acc: initExecAll(items: argumentValues(args: args), scope: scope, graph: graph, acc: acc))
  return match callee {
    EVar(name: name, span: _) => if (nameInList(names: scope.bound, name: name) == Yes) {
      // The alias resolves in the scope without this binding; every step shrinks the
      // scope, so a chain cannot cycle.
      produce match initAlias(name: name, aliases: scope.aliases) {
        Some(value) => initCall(callee: value, args: args, extra: extra, scope: initUnbindLatest(name: name, scope: scope), graph: graph, acc: evaluated),
        None => InitEffects(reads: evaluated.reads, edges: evaluated.edges, invokes: list.prepend(item: name, onto: evaluated.invokes)),
      }
    } else if (hasTyBinding(tenv: graph.tenv, name: conservativeImportsKey()) == Yes && indexHas(index: graph.functions, key: "extern:" + name) == Yes) {
      produce initOpaqueArguments(items: argumentValues(args: args), extra: extra, scope: scope, graph: graph, acc: evaluated)
    } else if (isInitFunction(name: name, graph: graph) == Yes) {
      let called = initEdge(node: "body:" + name, acc: evaluated)
      let withArgs = list.fold(over: args, from: called, with: (effects: InitEffects, arg: LabeledValue<Expr>) =>
        if (initArgumentInvoked(callee: name, arg: arg, graph: graph) == Yes) { produce initInvoke(e: arg.value, scope: scope, graph: graph, acc: effects) } else { produce effects })
      produce if (graph.allInvoked == Yes || initInvokedLabels(name: name, table: graph.invoked) != []) {
        produce initInvokeAll(items: extra, scope: scope, graph: graph, acc: withArgs)
      } else {
        produce withArgs
      }
    } else if (isInitLet(name: name, graph: graph) == Yes) {
      produce initEdge(node: "call:" + name, acc: initRead(name: name, scope: scope, graph: graph, acc: evaluated))
    } else {
      produce evaluated
    },
    EField(base: EVar(name: moduleName, span: _), name: member, span: _) => if (nameInList(names: scope.bound, name: moduleName) == No && match lookupTy(tenv: graph.tenv, name: moduleName) { TModule(path: path) => isEagerModule(path: path) == Yes, _ => false }) {
      produce initInvokeAll(items: initCallbackArguments(args: args), scope: scope, graph: graph, acc: evaluated)
    } else {
      let held = initInvokeHeld(callee: callee, scope: scope, graph: graph, acc: initLatent(e: callee, scope: scope, graph: graph, acc: initExec(e: callee, scope: scope, graph: graph, acc: evaluated)))
      // An imported function may call any function-typed argument unless it is a known
      // deferred builder.
      produce if (nameInList(names: scope.bound, name: moduleName) == No) {
        produce match lookupTy(tenv: graph.tenv, name: moduleName) {
          TModule(path: path) => initImportedCallbackEffects(path: path, moduleName: moduleName, member: member, args: args, extra: extra, scope: scope, graph: graph, acc: held),
          _ => held,
        }
      } else {
        produce held
      }
    },
    ELambda(params: params, body: body, span: _) => {
      let names = initParamNames(params: params)
      let inner = initExec(e: body, scope: initBind(names: names, scope: scope), graph: graph, acc: emptyInitEffects())
      let merged = InitEffects(
        reads: list.fold(over: inner.reads, from: evaluated.reads, with: (found: List<String>, name: String) => list.prepend(item: name, onto: found)),
        edges: list.fold(over: inner.edges, from: evaluated.edges, with: (found: List<String>, name: String) => list.prepend(item: name, onto: found)),
        invokes: list.fold(over: inner.invokes, from: evaluated.invokes, with: (found: List<String>, name: String) =>
          if (nameInList(names: names, name: name) == Yes) { produce found } else { produce list.prepend(item: name, onto: found) }),
      )
      produce initInvokeLambdaArguments(names: names, called: inner.invokes, args: args, index: 0, scope: scope, graph: graph, acc: merged)
    },
    _ => initInvokeHeld(callee: callee, scope: scope, graph: graph, acc: initLatent(e: callee, scope: scope, graph: graph, acc: initExec(e: callee, scope: scope, graph: graph, acc: evaluated))),
  }
}

function initInvokeHeld(callee: Expr, scope: InitScope, graph: InitGraph, acc: InitEffects): InitEffects {
  return match initCalleeRoot(e: callee) {
    Some(root) => match root {
      EVar(name: name, span: _) => nameInList(names: scope.bound, name: name) == Yes ? initInvoke(e: root, scope: scope, graph: graph, acc: acc) : acc,
      _ => acc,
    },
    None => acc,
  }
}

function initCalleeRoot(e: Expr): Option<Expr> {
  return match e {
    EVar(name: _, span: _) => Some(e),
    EField(base: base, name: _, span: _) | EOptionalField(base: base, name: _, span: _) | EIndex(base: base, index: _, span: _) => initCalleeRoot(e: base),
    _ => None,
  }
}

function initNth(items: List<String>, index: Int): Option<String> {
  return match items {
    [] => None,
    [item, ...rest] => if (index == 0) { produce Some(item) } else {
      produce match index - 1 { Ok(previous) => initNth(items: rest, index: previous), Err(_) => None }
    },
  }
}

function initInvokeLambdaArguments(names: List<String>, called: List<String>, args: List<LabeledValue<Expr>>, index: Int, scope: InitScope, graph: InitGraph, acc: InitEffects): InitEffects {
  return match args {
    [] => acc,
    [arg, ...rest] => {
      let filled = match arg.label {
        Some(label) => Some(label),
        None => match arg.value {
          EVar(name: punned, span: _) => nameInList(names: names, name: punned) == Yes ? Some(punned) : initNth(items: names, index: index),
          _ => initNth(items: names, index: index),
        },
      }
      let next = match index + 1 { Ok(n) => n, Err(_) => index }
      let invoked = match filled {
        Some(name) => nameInList(names: called, name: name) == Yes ? initInvoke(e: arg.value, scope: scope, graph: graph, acc: acc) : acc,
        None => acc,
      }
      produce initInvokeLambdaArguments(names: names, called: called, args: rest, index: next, scope: scope, graph: graph, acc: invoked)
    },
  }
}

function initCallbackArguments(args: List<LabeledValue<Expr>>): List<Expr> {
  return list.fold(over: args, from: [], with: (found: List<Expr>, arg: LabeledValue<Expr>) => {
    let callback = match arg.value {
      ELambda(params: _, body: _, span: _) => true,
      _ => match arg.label {
        Some(label) => isCallbackLabel(label: label) == Yes,
        // `list.map(over: xs, transform)` puns the label from the name.
        None => match arg.value { EVar(name: punned, span: _) => isCallbackLabel(label: punned) == Yes, _ => false },
      },
    }
    produce callback ? list.prepend(item: arg.value, onto: found) : found
  })
}

function isCallbackLabel(label: String): Pred {
  return if (label == "transform" || label == "where" || label == "with" || label == "by" || label == "to") { produce Yes } else { produce No }
}

function isDeferredBuilder(path: String, member: String): Pred {
  if (path == "uno:schema") {
    return nameInList(names: ["transform", "shape", "required", "optional", "nullable", "list", "dict"], name: member)
  }
  return (path == "uno:json" && member == "codec") || (path == "uno:codec" && member == "make")
    || util.startsWith(s: path, prefix: "web:") == Yes || util.startsWith(s: path, prefix: "browser:") == Yes ? Yes : No
}

function initParamCalled(label: String, invoked: Option<List<String>>, params: List<LabeledValue<Ty>>): Pred {
  return match invoked {
    Some(names) => nameInList(names: names, name: label),
    None => list.fold(over: params, from: No, with: (hit: Pred, param: LabeledValue<Ty>) =>
      if (hit == Yes || param.label != Some(label)) { produce hit } else { produce match param.value { TFun(params: _, ret: _) => Yes, _ => No } }),
  }
}

function initImportedCallbackEffects(path: String, moduleName: String, member: String, args: List<LabeledValue<Expr>>, extra: List<Expr>, scope: InitScope, graph: InitGraph, acc: InitEffects): InitEffects {
  if (isDeferredBuilder(path: path, member: member) == Yes) {
    return acc
  }
  // The schema argument is not function-typed, but these functions invoke callbacks
  // its descriptor holds.
  if (path == "uno:schema" && (member == "decodeValue" || member == "encodeValue" || member == "encodeJson")) {
    let used = if (extra == []) {
      produce match findCallArg(expected: Some("value"), vals: args, used: [], index: 0) {
        Some(found) => [found.index],
        None => [],
      }
    } else {
      produce []
    }
    return match findCallArg(expected: Some("using"), vals: args, used: used, index: 0) {
      Some(found) => initInvoke(e: found.value, scope: scope, graph: graph, acc: acc),
      None => acc,
    }
  }
  return match moduleMemberType(path: path, member: member, tenv: graph.tenv) {
    Some(TFun(params: params, ret: _)) => {
      let invoked = match lookupTy(tenv: graph.tenv, name: importedInvokedKey(moduleAlias: moduleName, name: member)) {
        TRecord(fields: fields) => Some(recordFieldNames(fields: fields)),
        _ => None,
      }
      let written = list.fold(over: args, from: [], with: (found: List<Expr>, arg: LabeledValue<Expr>) => {
        let label = match arg.label {
          Some(named) => Some(named),
          None => match arg.value { EVar(name: punned, span: _) => Some(punned), _ => None },
        }
        produce match label {
          Some(wanted) => initParamCalled(label: wanted, invoked: invoked, params: params) == Yes ? list.prepend(item: arg.value, onto: found) : found,
          None => found,
        }
      })
      let callbacks = match params {
        [first, ..._] => match first.label {
          Some(firstLabel) => initParamCalled(label: firstLabel, invoked: invoked, params: params) == Yes ? list.fold(over: extra, from: written, with: (found: List<Expr>, subject: Expr) => list.prepend(item: subject, onto: found)) : written,
          None => written,
        },
        [] => written,
      }
      produce initInvokeAll(items: callbacks, scope: scope, graph: graph, acc: acc)
    },
    _ => hasTyBinding(tenv: graph.tenv, name: conservativeImportsKey()) == Yes
      ? initOpaqueArguments(items: argumentValues(args: args), extra: extra, scope: scope, graph: graph, acc: acc)
      : acc,
  }
}

/// An unloaded import or an extern may call a parameter even when the caller
/// wraps it in another value.
function initOpaqueArguments(items: List<Expr>, extra: List<Expr>, scope: InitScope, graph: InitGraph, acc: InitEffects): InitEffects {
  let args = list.fold(over: items, from: extra, with: (values: List<Expr>, e: Expr) => list.prepend(item: e, onto: values))
  if (args == []) {
    return acc
  }
  return list.fold(over: scope.bound, from: acc, with: (effects: InitEffects, name: String) =>
    if (exprsCapture(items: args, query: CaptureName(name), bound: []) == Yes) {
      produce match args {
        [first, ..._] => initInvoke(e: EVar(name: name, span: exprSpan(e: first)), scope: scope, graph: graph, acc: effects),
        [] => effects,
      }
    } else {
      produce effects
    })
}

function initArgumentInvoked(callee: String, arg: LabeledValue<Expr>, graph: InitGraph): Pred {
  if (graph.allInvoked == Yes) {
    return Yes
  }
  let label = match arg.label {
    Some(written) => Some(written),
    None => match arg.value { EVar(name: punned, span: _) => Some(punned), _ => None },
  }
  return match label {
    None => initInvokedLabels(name: callee, table: graph.invoked) == [] ? No : Yes,
    Some(name) => nameInList(names: initInvokedLabels(name: callee, table: graph.invoked), name: name),
  }
}

function initInvokeAll(items: List<Expr>, scope: InitScope, graph: InitGraph, acc: InitEffects): InitEffects {
  return list.fold(over: items, from: acc, with: (effects: InitEffects, item: Expr) => initInvoke(e: item, scope: scope, graph: graph, acc: effects))
}

function initInvoke(e: Expr, scope: InitScope, graph: InitGraph, acc: InitEffects): InitEffects {
  return match e {
    EVar(name: name, span: _) => if (nameInList(names: scope.bound, name: name) == Yes) {
      produce match initAlias(name: name, aliases: scope.aliases) {
        Some(value) => initInvoke(e: value, scope: initUnbindLatest(name: name, scope: scope), graph: graph, acc: acc),
        None => InitEffects(reads: acc.reads, edges: acc.edges, invokes: list.prepend(item: name, onto: acc.invokes)),
      }
    } else {
      produce initLatent(e: e, scope: scope, graph: graph, acc: acc)
    },
    _ => initLatent(e: e, scope: scope, graph: graph, acc: acc),
  }
}

function initLatent(e: Expr, scope: InitScope, graph: InitGraph, acc: InitEffects): InitEffects {
  return match e {
    ELambda(params: params, body: body, span: _) => initExec(e: body, scope: initBind(names: initParamNames(params: params), scope: scope), graph: graph, acc: acc),
    EVar(name: name, span: _) => if (nameInList(names: scope.bound, name: name) == Yes) {
      produce match initAlias(name: name, aliases: scope.aliases) {
        Some(value) => initLatent(e: value, scope: initUnbindLatest(name: name, scope: scope), graph: graph, acc: acc),
        None => acc,
      }
    } else if (isInitFunction(name: name, graph: graph) == Yes) {
      produce initEdge(node: "body:" + name, acc: acc)
    } else if (isInitLet(name: name, graph: graph) == Yes) {
      produce initEdge(node: "call:" + name, acc: acc)
    } else {
      produce acc
    },
    ECall(callee: callee, args: args, span: _) => initLatentAll(items: argumentValues(args: args), scope: scope, graph: graph, acc: initCallResult(callee: callee, scope: scope, graph: graph, acc: acc)),
    EPipe(op: _, subject: subject, stage: stage, span: _) => initLatent(e: subject, scope: scope, graph: graph, acc: match stage {
      ECall(callee: callee, args: args, span: _) => initLatentAll(items: argumentValues(args: args), scope: scope, graph: graph, acc: initCallResult(callee: callee, scope: scope, graph: graph, acc: acc)),
      _ => initCallResult(callee: stage, scope: scope, graph: graph, acc: acc),
    }),
    ETemplate(tag: _, head: _, interpolations: _, span: _) | EInt(value: _, span: _) | EFloat(value: _, span: _) | EBool(value: _, span: _) | EStr(value: _, span: _) => acc,
    EBinary(op: _, left: left, right: right, span: _) => initLatentAll(items: [left, right], scope: scope, graph: graph, acc: acc),
    EUnary(op: _, operand: operand, span: _) => initLatent(e: operand, scope: scope, graph: graph, acc: acc),
    EExternBorrowAtBytes(storage: _, offset: _, span: _) => acc,
    EIf(cond: _, thenItems: thenItems, elseItems: elseItems, span: _) => initLatentBlock(items: elseItems, scope: scope, graph: graph, acc: initLatentBlock(items: thenItems, scope: scope, graph: graph, acc: acc)),
    ETernary(cond: _, thenExpr: thenExpr, elseExpr: elseExpr, span: _) => initLatentAll(items: [thenExpr, elseExpr], scope: scope, graph: graph, acc: acc),
    EMatch(scrut: scrut, arms: arms, span: _) => list.fold(over: arms, from: initLatent(e: scrut, scope: scope, graph: graph, acc: acc), with: (effects: InitEffects, arm: MatchArm) =>
      initLatent(e: arm.body, scope: initBindPattern(names: captureBoundPattern(pat: arm.pattern, bound: []), source: scrut, scope: scope), graph: graph, acc: effects)),
    EBlock(items: items, span: _) => initLatentBlock(items: items, scope: scope, graph: graph, acc: acc),
    ELet(name: _, linear: _, ty: _, value: value, span: _) | ELetPattern(pat: _, value: value, span: _) => initLatent(e: value, scope: scope, graph: graph, acc: acc),
    EList(items: items, span: _) => initLatentAll(items: items, scope: scope, graph: graph, acc: acc),
    ERecord(fields: fields, span: _) => initLatentAll(items: recordValues(fields: fields), scope: scope, graph: graph, acc: acc),
    EDict(entries: entries, span: _) => initLatentAll(items: dictionaryValues(entries: entries), scope: scope, graph: graph, acc: acc),
    EField(base: base, name: _, span: _) | EOptionalField(base: base, name: _, span: _) => initLatent(e: base, scope: scope, graph: graph, acc: acc),
    EIndex(base: base, index: _, span: _) => initLatent(e: base, scope: scope, graph: graph, acc: acc),
    ETry(inner: inner, span: _) | EAwait(inner: inner, span: _) | EReturn(inner: inner, span: _)
    | EProduce(inner: inner, span: _) | EPanic(inner: inner, span: _) | EInspect(inner: inner, span: _) =>
      initLatent(e: inner, scope: scope, graph: graph, acc: acc),
  }
}

function initDropAlias(name: String, aliases: List<NamedValue<Expr>>): List<NamedValue<Expr>> {
  return match aliases {
    [] => [],
    [alias, ...rest] => if (alias.name == name) { produce rest } else { produce list.prepend(item: alias, onto: initDropAlias(name: name, aliases: rest)) },
  }
}

function initCallResult(callee: Expr, scope: InitScope, graph: InitGraph, acc: InitEffects): InitEffects {
  return match callee {
    EVar(name: name, span: _) => if (nameInList(names: scope.bound, name: name) == No && (isInitFunction(name: name, graph: graph) == Yes || isInitLet(name: name, graph: graph) == Yes)) {
      produce initEdge(node: "result:" + name, acc: acc)
    } else {
      produce initLatent(e: callee, scope: scope, graph: graph, acc: acc)
    },
    ELambda(params: params, body: body, span: _) => initLatent(e: body, scope: initBind(names: initParamNames(params: params), scope: scope), graph: graph, acc: acc),
    _ => initLatent(e: callee, scope: scope, graph: graph, acc: acc),
  }
}

function initLatentAll(items: List<Expr>, scope: InitScope, graph: InitGraph, acc: InitEffects): InitEffects {
  return list.fold(over: items, from: acc, with: (effects: InitEffects, item: Expr) => initLatent(e: item, scope: scope, graph: graph, acc: effects))
}

function initLatentBlock(items: List<Expr>, scope: InitScope, graph: InitGraph, acc: InitEffects): InitEffects {
  return match items {
    [] => acc,
    [ELet(name: local, linear: _, ty: _, value: value, span: _), ...rest] =>
      initLatentBlock(items: rest, scope: initBindLocal(name: local, value: value, scope: scope), graph: graph, acc: initLatent(e: value, scope: scope, graph: graph, acc: acc)),
    [ELetPattern(pat: pat, value: value, span: _), ...rest] =>
      initLatentBlock(items: rest, scope: initBindPattern(names: captureBoundPattern(pat: pat, bound: []), source: value, scope: scope), graph: graph, acc: initLatent(e: value, scope: scope, graph: graph, acc: acc)),
    [item, ...rest] => initLatentBlock(items: rest, scope: scope, graph: graph, acc: initLatent(e: item, scope: scope, graph: graph, acc: acc)),
  }
}

function initOrderVisit(node: String, summaries: TypeEnv, state: InitOrder): InitOrder {
  if (indexHas(index: state.visited, key: node) == Yes) {
    return state
  }
  let marked = InitOrder(visited: indexMark(index: state.visited, key: node), order: state.order)
  let after = list.fold(over: initSummary(node: node, summaries: summaries).edges, from: marked, with: (acc: InitOrder, edge: String) =>
    initOrderVisit(node: edge, summaries: summaries, state: acc))
  return InitOrder(visited: after.visited, order: list.prepend(item: node, onto: after.order))
}

/// Positions are one-based so zero means "reads nothing"; each node is assigned at
/// most once, so the solve is linear.
function relaxInitReads(order: List<String>, summaries: TypeEnv, lets: TypeEnv, values: TypeEnv): TypeEnv {
  let scan = list.fold(over: order, from: InitScan(callers: emptyIndex(), sources: []), with: (state: InitScan, node: String) => {
    let effects = initSummary(node: node, summaries: summaries)
    let direct = list.fold(over: effects.reads, from: 0, with: (latest: Int, name: String) => match indexInt(index: lets, key: name) {
      Some(position) => {
        let ordinal = match position + 1 { Ok(next) => next, Err(_) => position }
        produce ordinal > latest ? ordinal : latest
      },
      None => latest,
    })
    let callers = list.fold(over: effects.edges, from: state.callers, with: (index: TypeEnv, edge: String) =>
      indexPutNames(index: index, key: edge, names: list.prepend(item: node, onto: indexNames(index: index, key: edge))))
    produce InitScan(callers: callers, sources: direct > 0 ? list.prepend(item: InitSource(node: node, ordinal: direct), onto: state.sources) : state.sources)
  })
  let latestFirst = list.sort(over: scan.sources, by: (left: InitSource, right: InitSource) =>
    left.ordinal > right.ordinal ? Less : left.ordinal < right.ordinal ? Greater : Equal)
  return list.fold(over: latestFirst, from: values, with: (claimed: TypeEnv, source: InitSource) =>
    initClaimCallers(pending: [source.node], ordinal: source.ordinal, callers: scan.callers, values: claimed))
}

type InitScan = InitScan(callers: TypeEnv, sources: List<InitSource>)

type InitSource = InitSource(node: String, ordinal: Int)

function initClaimCallers(pending: List<String>, ordinal: Int, callers: TypeEnv, values: TypeEnv): TypeEnv {
  return match pending {
    [] => values,
    [node, ...rest] => match indexInt(index: values, key: node) {
      Some(_) => initClaimCallers(pending: rest, ordinal: ordinal, callers: callers, values: values),
      None => initClaimCallers(
        pending: list.fold(over: indexNames(index: callers, key: node), from: rest, with: (stack: List<String>, caller: String) => list.prepend(item: caller, onto: stack)),
        ordinal: ordinal,
        callers: callers,
        values: indexPutInt(index: values, key: node, value: ordinal),
      ),
    },
  }
}

function initLatestRead(node: String, values: TypeEnv): Int {
  return match indexInt(index: values, key: node) {
    Some(ordinal) => ordinal,
    None => 0,
  }
}

function initNodeName(node: String): String {
  let prefix = list.fold(over: ["init:", "call:", "body:", "result:"], from: "", with: (found: String, candidate: String) =>
    if (found == "" && util.startsWith(s: node, prefix: candidate) == Yes) { produce candidate } else { produce found })
  return string.slice(of: node, from: string.length(of: prefix), to: string.length(of: node))
}

function reportInitOrder(entry: ModuleLetInit, all: List<ModuleLetInit>, summaries: TypeEnv, lets: TypeEnv, latest: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  let node = "init:" + entry.key
  if (initLatestRead(node: node, values: latest) <= entry.position) {
    return diags
  }
  let effects = initSummary(node: node, summaries: summaries)
  let direct = firstLateRead(reads: effects.reads, lets: lets, position: entry.position)
  let culprit = match direct {
    Some(name) => LetOrderHit(name: name, via: ""),
    None => list.fold(over: effects.edges, from: LetOrderHit(name: "", via: ""), with: (found: LetOrderHit, edge: String) => if (found.name != "") { produce found } else {
      let reached = initLatestRead(node: edge, values: latest)
      produce if (reached > entry.position) {
        let position = match reached - 1 { Ok(previous) => previous, Err(_) => reached }
        produce LetOrderHit(name: list.fold(over: all, from: "?", with: (name: String, other: ModuleLetInit) => other.position == position ? other.name : name), via: initNodeName(node: edge))
      } else { produce found }
    }),
  }
  return list.append(item: diag.errorHint(
    code: "E0300",
    span: entry.span,
    message: if (culprit.via != "") {
      produce "module value `" + entry.name + "` calls `" + culprit.via + "`, which reads module value `" + culprit.name + "` before it is initialized"
    } else if (culprit.name == entry.name) {
      produce "module value `" + entry.name + "` is read in its own initializer"
    } else {
      produce "module value `" + culprit.name + "` is read before it is initialized"
    },
    hint: "module-level `let`s initialize top to bottom (no recursion between them); move `" + culprit.name + "` above `" + entry.name + "` or compute it inside a function",
  ), onto: diags)
}

type LetOrderHit = LetOrderHit(name: String, via: String)

function firstLateRead(reads: List<String>, lets: TypeEnv, position: Int): Option<String> {
  return match reads {
    [] => None,
    [name, ...rest] => match indexInt(index: lets, key: name) {
      Some(declared) => declared >= position ? Some(name) : firstLateRead(reads: rest, lets: lets, position: position),
      None => firstLateRead(reads: rest, lets: lets, position: position),
    },
  }
}

function bindDecls(decls: List<Decl>, env: Env): Env {
  return match decls {
    [] => env,
    [d, ...rest] => bindDecls(decls: rest, env: bindDecl(d: d, env: env)),
  }
}

function bindDecl(d: Decl, env: Env): Env {
  return match d {
    DLaw(name: _, params: _, claim: _, exported: _, span: _) => env,
    DProof(target: _, params: _, body: _, span: _) => env,
    DFunction(name: name, generics: _, params: _, ret: _, body: _, exported: _, isAsync: _, span: _) => bind(name: name, env: env),
    DLet(name: name, linear: _, ty: _, value: _, exported: _, span: _) => if (name == "_") {
      produce env
    } else {
      produce bind(name: name, env: env)
    },
    DTypeEquation(name: name, linear: _, generics: _, rhs: _, exported: _, span: _) => bind(
      name: name,
      env: env,
    ),
    DTypeSubset(name: name, linear: _, generics: generics, constructors: _, parent: _, exported: _, span: _) =>
      bindTypeArity(name: name, arity: NominalArity(match list.length(of: generics) { Ok(n) => n, Err(_) => 0 }), env: bind(name: name, env: env)),
    DType(name: name, linear: _, generics: generics, ctors: ctors, exported: _, span: _) => bindCtors(
      ctors: ctors,
      env: bindTypeArity(name: name, arity: NominalArity(match list.length(of: generics) { Ok(n) => n, Err(_) => 0 }), env: bind(name: name, env: env)),
    ),
    DExtern(path: _, fns: fns, span: _) => bindExternFns(fns: fns, env: env),
    DExternTarget(path: _, target: _, body: body, span: _) => match body {
      ExternImplementations(_) => env,
      ExternDeclarations(
        types: types,
        functionTypes: functionTypes,
        constants: constants,
        callbacks: callbacks,
        functions: functions,
      ) =>
        bindExternDeclarationNames(
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
          env: env,
        ),
    },
    DTest(name: _, body: _, span: _) => env,
  }
}

function bindCtors(ctors: List<Ctor>, env: Env): Env {
  return match ctors {
    [] => env,
    [c, ...rest] => bindCtors(ctors: rest, env: bind(name: ctorName(c: c), env: env)),
  }
}

function ctorName(c: Ctor): String {
  return match c {
    CtorNullary(name: n) => n,
    CtorPayload(name: n, ty: _) => n,
    CtorShape(name: n, fields: _) => n,
  }
}

function bindExternFns(fns: List<ExternFn>, env: Env): Env {
  return match fns {
    [] => env,
    [f, ...rest] => {
      let name = match f.rename {
        Some(rn) => rn,
        None => f.foreign,
      }
      produce bindExternFns(fns: rest, env: bind(name: name, env: env))
    },
  }
}

function externCFunctionSignatures(
  functions: List<ExternCFunction>,
  acc: List<ExternFn>,
): List<ExternFn> {
  return match functions {
    [] => acc,
    [foreignFunction, ...rest] => {
      let ExternCFunction(signature: signature, callKind: _, parameters: _, returnType: _, failure: _, output: _) = foreignFunction
      produce externCFunctionSignatures(
        functions: rest,
        acc: list.append(item: signature, onto: acc),
      )
    },
  }
}

function externFunctionSignatures(
  functionTypes: List<ExternFunctionType>,
  acc: List<ExternFn>,
): List<ExternFn> {
  return match functionTypes {
    [] => acc,
    [functionType, ...rest] => externFunctionSignatures(
      functionTypes: rest,
      acc: externFunctionOperationSignatures(
        operations: functionType.operations,
        acc: acc,
      ),
    ),
  }
}

function externFunctionOperationSignatures(
  operations: List<ExternFunctionOperation>,
  acc: List<ExternFn>,
): List<ExternFn> {
  return match operations {
    [] => acc,
    [operation, ...rest] => externFunctionOperationSignatures(
      operations: rest,
      acc: list.append(
        item: externFunctionOperationSignature(operation: operation),
        onto: acc,
      ),
    ),
  }
}

function externFunctionOperationSignature(
  operation: ExternFunctionOperation,
): ExternFn {
  return match operation {
    ExternFunctionSymbol(signature: signature, parameters: _) => signature,
    ExternFunctionCall(signature: signature, parameters: _) => signature,
    ExternFunctionEnd(signature: signature) => signature,
  }
}

function externFunctionOperationParameters(
  operation: ExternFunctionOperation,
): List<ExternCParameter> {
  return match operation {
    ExternFunctionSymbol(signature: _, parameters: parameters) => parameters,
    ExternFunctionCall(signature: _, parameters: parameters) => parameters,
    ExternFunctionEnd(signature: _) => [],
  }
}

function externStorageSignatures(
  types: List<ExternType>,
  acc: List<ExternFn>,
): List<ExternFn> {
  return match types {
    [] => acc,
    [foreignType, ...rest] => externStorageSignatures(
      types: rest,
      acc: externStorageOperationSignatures(operations: foreignType.operations, acc: acc),
    ),
  }
}

function externStorageOperationSignatures(
  operations: List<ExternStorageOperation>,
  acc: List<ExternFn>,
): List<ExternFn> {
  return match operations {
    [] => acc,
    [operation, ...rest] => externStorageOperationSignatures(
      operations: rest,
      acc: list.append(item: externStorageOperationSignature(operation: operation), onto: acc),
    ),
  }
}

function externStorageOperationSignature(operation: ExternStorageOperation): ExternFn {
  return match operation {
    ExternStorageZeroed(signature: signature) => signature,
    ExternStorageNull(signature: signature, parameters: _) => signature,
    ExternStorageGet(selector: _, signature: signature, parameters: _) => signature,
    ExternStorageSet(selector: _, signature: signature, parameters: _) => signature,
    ExternStorageTake(selector: _, signature: signature, parameters: _) => signature,
    ExternStorageAddress(signature: signature, parameters: _) => signature,
    ExternViewOffset(signature: signature) => signature,
    ExternViewInterpret(signature: signature) => signature,
    ExternStorageEnd(signature: signature) => signature,
  }
}

function externStorageOperationParameters(
  operation: ExternStorageOperation,
): List<ExternCParameter> {
  return match operation {
    ExternStorageZeroed(signature: _) => [],
    ExternStorageNull(signature: _, parameters: parameters) => parameters,
    ExternStorageGet(selector: _, signature: _, parameters: parameters) => parameters,
    ExternStorageSet(selector: _, signature: _, parameters: parameters) => parameters,
    ExternStorageTake(selector: _, signature: _, parameters: parameters) => parameters,
    ExternStorageAddress(signature: _, parameters: parameters) => parameters,
    ExternViewOffset(signature: _) => [],
    ExternViewInterpret(signature: _) => [],
    ExternStorageEnd(signature: _) => [],
  }
}

function bindExternDeclarationNames(
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  constants: List<ExternConstant>,
  callbacks: List<ExternCallback>,
  functions: List<ExternCFunction>,
  env: Env,
): Env {
  let withTypes = bindExternTypeNames(types: types, env: env)
  let withFunctionTypes = bindExternFunctionTypeNames(
    functionTypes: functionTypes,
    env: withTypes,
  )
  let withConstants = bindExternConstantNames(constants: constants, env: withFunctionTypes)
  let withCallbacks = bindExternCallbackNames(callbacks: callbacks, env: withConstants)
  return bindExternFns(
    fns: externFunctionSignatures(
      functionTypes: functionTypes,
      acc: externStorageSignatures(
        types: types,
        acc: externCFunctionSignatures(functions: functions, acc: []),
      ),
    ),
    env: withCallbacks,
  )
}

function bindExternFunctionTypeNames(
  functionTypes: List<ExternFunctionType>,
  env: Env,
): Env {
  return match functionTypes {
    [] => env,
    [functionType, ...rest] => bindExternFunctionTypeNames(
      functionTypes: rest,
      env: bindTypeName(name: functionType.local, env: env),
    ),
  }
}

function bindExternCallbackNames(callbacks: List<ExternCallback>, env: Env): Env {
  return match callbacks {
    [] => env,
    [callback, ...rest] => bindExternCallbackNames(
      callbacks: rest,
      env: bind(name: callback.local, env: env),
    ),
  }
}

function bindExternTypeNames(types: List<ExternType>, env: Env): Env {
  return match types {
    [] => env,
    [foreignType, ...rest] => {
      let typed = bindTypeName(name: foreignType.local, env: env)
      produce bindExternTypeNames(
        types: rest,
        env: match foreignType.carrier {
          None => typed,
          Some(_) => bind(name: foreignType.local, env: typed),
        },
      )
    },
  }
}

function bindExternConstantNames(constants: List<ExternConstant>, env: Env): Env {
  return match constants {
    [] => env,
    [constant, ...rest] => bindExternConstantNames(
      constants: rest,
      env: bind(name: constant.local, env: env),
    ),
  }
}

type ExternImplementationCheck = ExternImplementationCheck(
  seen: List<String>,
  diags: List<Diagnostic>,
)

function checkExternCallbackImplementations(
  decls: List<Decl>,
  allDecls: List<Decl>,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match decls {
    [] => diags,
    [decl, ...rest] => {
      let checked = match decl {
        DExternTarget(
          path: _,
          target: _,
          body: ExternDeclarations(
            types: _,
            functionTypes: _,
            constants: _,
            callbacks: callbacks,
            functions: _,
          ),
          span: _,
        ) => checkExternCallbackImplementationList(
          callbacks: callbacks,
          decls: allDecls,
          diags: diags,
        ),
        _ => diags,
      }
      produce checkExternCallbackImplementations(
        decls: rest,
        allDecls: allDecls,
        diags: checked,
      )
    },
  }
}

function checkExternCallbackImplementationList(
  callbacks: List<ExternCallback>,
  decls: List<Decl>,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match callbacks {
    [] => diags,
    [callback, ...rest] => {
      let checked = match moduleFunctionDeclNamed(
        decls: decls,
        name: callback.implementation,
      ) {
        None => list.append(
          item: diag.error(
            code: "E0503",
            span: callback.span,
            message: "callback implementation `" + callback.implementation
              + "` must name an ordinary top-level Uno function",
          ),
          onto: diags,
        ),
        Some(functionDecl) => match functionDecl {
          DFunction(
            name: _,
            generics: [],
            params: _,
            ret: _,
            body: _,
            exported: Internal,
            isAsync: No,
            span: _,
          ) => if (callback.threaded == Yes && threadHostFunctionSafe(
            name: callback.implementation,
            decls: decls,
            visiting: [],
          ) == No) {
            produce list.append(
              item: diag.error(
                code: "E0504",
                span: callback.span,
                message: "foreign-thread callback `" + callback.implementation
                  + "` must use only immediate host scalars/views and direct extern operations; managed values, allocation, panic, checked arithmetic, async, and unwinding are forbidden throughout its call graph",
              ),
              onto: diags,
            )
          } else {
            produce diags
          },
          _ => list.append(
            item: diag.error(
              code: "E0503",
              span: callback.span,
              message: "callback implementation must be private, synchronous, and non-generic",
            ),
            onto: diags,
          ),
        },
      }
      produce checkExternCallbackImplementationList(
        callbacks: rest,
        decls: decls,
        diags: checked,
      )
    },
  }
}

/// `thread callback` is a deliberately smaller language inside an extern
/// declaration, but its implementation remains ordinary Uno source. Every
/// reachable helper is proved to transport only immediate values and to call
/// only raw extern adapters that cannot construct managed Uno data. This is
/// the condition under which the normal immediate-value ABI may enter on a
/// foreign pthread without registering a Uno allocator/panic/unwind context.
function threadHostFunctionSafe(
  name: String,
  decls: List<Decl>,
  visiting: List<String>,
): Pred {
  return threadHostFunctionsSafe(
    pending: [name],
    completed: visiting,
    decls: decls,
  )
}

/// Validate a reachable helper graph as an explicit work list. A completed
/// helper is never expanded again, including across cycles, so a diamond-shaped
/// callback graph costs O(functions + call sites) rather than rechecking every
/// shared suffix once per path.
function threadHostFunctionsSafe(
  pending: List<String>,
  completed: List<String>,
  decls: List<Decl>,
): Pred {
  return match pending {
    [] => Yes,
    [name, ...rest] => if (stringInList(value: name, values: completed) == Yes) {
      produce threadHostFunctionsSafe(
        pending: rest,
        completed: completed,
        decls: decls,
      )
    } else {
      produce match moduleFunctionDeclNamed(decls: decls, name: name) {
        Some(DFunction(
          name: _,
          generics: [],
          params: params,
          ret: ret,
          body: body,
          exported: Internal,
          isAsync: No,
          span: _,
        )) => if (threadHostParamsSafe(params: params, decls: decls) == Yes
          && threadHostTypeSafe(ty: ret, decls: decls) == Yes
          && threadHostExprsSafe(expressions: body, decls: decls, visiting: [], locals: list.map(over: params, transform: (param: Param) => param.name)) == Yes) {
          produce threadHostFunctionsSafe(
            pending: threadHostExprsDependencies(
              expressions: body,
              decls: decls,
              acc: rest,
            ),
            completed: list.prepend(item: name, onto: completed),
            decls: decls,
          )
        } else {
          produce No
        },
        _ => No,
      }
    },
  }
}

function threadHostParamsSafe(params: List<Param>, decls: List<Decl>): Pred {
  return match params {
    [] => Yes,
    [param, ...rest] => if (threadHostTypeSafe(ty: param.ty, decls: decls) == Yes) {
      produce threadHostParamsSafe(params: rest, decls: decls)
    } else {
      produce No
    },
  }
}

function threadHostTypeSafe(ty: TypeExpr, decls: List<Decl>): Pred {
  return match ty {
    TEVoid => Yes,
    TENamed(name: "Int", args: [], linear: Unrestricted) => Yes,
    TENamed(name: "Bool", args: [], linear: Unrestricted) => Yes,
    TENamed(name: "Float", args: [], linear: Unrestricted) => Yes,
    TENamed(name: "Never", args: [], linear: Unrestricted) => Yes,
    TENamed(name: name, args: [], linear: Unrestricted) =>
      threadExternTypeNamed(name: name, decls: decls),
    _ => No,
  }
}

/// A typed host function capability is still an immediate word, but may only
/// exist as a local value whose symbol/call/end lifecycle is checked by the
/// ordinary linear checker. It is never a threaded callback/helper boundary
/// type and cannot be stored in the callback's host context.
function threadHostLocalTypeSafe(ty: TypeExpr, decls: List<Decl>): Pred {
  return if (threadHostTypeSafe(ty: ty, decls: decls) == Yes) {
    produce Yes
  } else {
    produce match ty {
      TENamed(name: name, args: [], linear: _) =>
        threadExternFunctionTypeNamed(name: name, decls: decls),
      _ => No,
    }
  }
}

function threadExternTypeNamed(name: String, decls: List<Decl>): Pred {
  return match decls {
    [] => No,
    [decl, ...rest] => match decl {
      DExternTarget(
        path: _,
        target: ExternPosix,
        body: ExternDeclarations(types: types, functionTypes: _, constants: _, callbacks: _, functions: _),
        span: _,
      ) => if (threadExternTypeNameInList(name: name, types: types) == Yes) {
        produce Yes
      } else {
        produce threadExternTypeNamed(name: name, decls: rest)
      },
      _ => threadExternTypeNamed(name: name, decls: rest),
    },
  }
}

function threadExternTypeNameInList(name: String, types: List<ExternType>): Pred {
  return match types {
    [] => No,
    [foreignType, ...rest] => if (foreignType.local == name
      && foreignType.linear == Unrestricted && foreignType.storage == No) {
      produce Yes
    } else {
      produce threadExternTypeNameInList(name: name, types: rest)
    },
  }
}

function threadExternFunctionTypeNamed(name: String, decls: List<Decl>): Pred {
  return match decls {
    [] => No,
    [decl, ...rest] => match decl {
      DExternTarget(
        path: _,
        target: ExternPosix,
        body: ExternDeclarations(types: _, functionTypes: functionTypes, constants: _, callbacks: _, functions: _),
        span: _,
      ) => if (externFunctionTypeNameInList(name: name, types: functionTypes) == Yes) {
        produce Yes
      } else {
        produce threadExternFunctionTypeNamed(name: name, decls: rest)
      },
      _ => threadExternFunctionTypeNamed(name: name, decls: rest),
    },
  }
}

function externFunctionTypeNameInList(
  name: String,
  types: List<ExternFunctionType>,
): Pred {
  return match types {
    [] => No,
    [functionType, ...rest] => if (functionType.local == name) {
      produce Yes
    } else {
      produce externFunctionTypeNameInList(name: name, types: rest)
    },
  }
}

function stringInList(value: String, values: List<String>): Pred {
  return match values {
    [] => No,
    [item, ...rest] => if (item == value) {
      produce Yes
    } else {
      produce stringInList(value: value, values: rest)
    },
  }
}

function threadHostExprsSafe(
  expressions: List<Expr>,
  decls: List<Decl>,
  visiting: List<String>,
  locals: List<String>,
): Pred {
  return match expressions {
    [] => Yes,
    [expression, ...rest] => if (threadHostExprSafe(
      expression: expression,
      decls: decls,
      visiting: visiting,
      locals: locals,
    ) == Yes) {
      produce threadHostExprsSafe(
        expressions: rest,
        decls: decls,
        visiting: visiting,
        locals: match expression {
          ELet(name, _, _, _, _) => list.prepend(item: name, onto: locals),
          _ => locals,
        },
      )
    } else {
      produce No
    },
  }
}

/// `locals` are the parameters and `let` bindings in scope. A local value was
/// itself proved host-only where it was bound; a local name is never resolved
/// as a module function, so calling a local function value is rejected rather
/// than mistaken for a same-named top-level helper.
function threadHostExprSafe(
  expression: Expr,
  decls: List<Decl>,
  visiting: List<String>,
  locals: List<String>,
): Pred {
  return match expression {
    EInt(_, _) | EBool(_, _) => Yes,
    EVar(name, _) => if (stringInList(value: name, values: locals) == Yes) {
      produce Yes
    } else {
      produce threadHostValueNameSafe(name: name, decls: decls)
    },
    ECall(callee, arguments, _) => match callee {
      EVar(name, _) => if (stringInList(value: name, values: locals) == No && threadHostCallSafe(
        name: name,
        decls: decls,
        visiting: visiting,
      ) == Yes) {
        produce threadHostExprsSafe(
          expressions: argumentValues(args: arguments),
          decls: decls,
          visiting: visiting,
          locals: locals,
        )
      } else {
        produce No
      },
      _ => No,
    },
    EBinary(op, left, right, _) => match op {
      OpEq | OpNe | OpLt | OpLe | OpGt | OpGe | OpAnd | OpOr =>
        if (threadHostExprSafe(expression: left, decls: decls, visiting: visiting, locals: locals) == Yes) {
          produce threadHostExprSafe(expression: right, decls: decls, visiting: visiting, locals: locals)
        } else {
          produce No
        },
      _ => No,
    },
    // A syntactic negative integer literal is still an immediate host scalar;
    // unlike general negation it cannot dispatch to checked Uno arithmetic.
    EUnary(UNeg, EInt(_, _), _) => Yes,
    EUnary(op, operand, _) => match op {
      UNot | UBorrow => threadHostExprSafe(
        expression: operand,
        decls: decls,
        visiting: visiting,
        locals: locals,
      ),
      _ => No,
    },
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => if (
      threadHostExprSafe(expression: storage, decls: decls, visiting: visiting, locals: locals) == Yes
    ) {
      produce threadHostExprSafe(expression: offset, decls: decls, visiting: visiting, locals: locals)
    } else {
      produce No
    },
    EIf(condition, thenItems, elseItems, _) => if (
      threadHostExprSafe(expression: condition, decls: decls, visiting: visiting, locals: locals) == Yes
      && threadHostExprsSafe(expressions: thenItems, decls: decls, visiting: visiting, locals: locals) == Yes
    ) {
      produce threadHostExprsSafe(expressions: elseItems, decls: decls, visiting: visiting, locals: locals)
    } else {
      produce No
    },
    ETernary(condition, thenExpression, elseExpression, _) => if (
      threadHostExprSafe(expression: condition, decls: decls, visiting: visiting, locals: locals) == Yes
      && threadHostExprSafe(expression: thenExpression, decls: decls, visiting: visiting, locals: locals) == Yes
    ) {
      produce threadHostExprSafe(
        expression: elseExpression,
        decls: decls,
        visiting: visiting,
        locals: locals,
      )
    } else {
      produce No
    },
    EBlock(items, _) => threadHostExprsSafe(
      expressions: items,
      decls: decls,
      visiting: visiting,
      locals: locals,
    ),
    ELet(_, _, annotation, value, _) => if (threadHostOptionalLocalTypeSafe(
      ty: annotation,
      decls: decls,
    ) == Yes) {
      produce threadHostExprSafe(expression: value, decls: decls, visiting: visiting, locals: locals)
    } else {
      produce No
    },
    EField(base, "value", _) => threadHostExprSafe(
      expression: base,
      decls: decls,
      visiting: visiting,
      locals: locals,
    ),
    EReturn(inner, _) | EProduce(inner, _) => threadHostExprSafe(
      expression: inner,
      decls: decls,
      visiting: visiting,
      locals: locals,
    ),
    _ => No,
  }
}

function threadHostExprsDependencies(
  expressions: List<Expr>,
  decls: List<Decl>,
  acc: List<String>,
): List<String> {
  return match expressions {
    [] => acc,
    [expression, ...rest] => threadHostExprsDependencies(
      expressions: rest,
      decls: decls,
      acc: threadHostExprDependencies(
        expression: expression,
        decls: decls,
        acc: acc,
      ),
    ),
  }
}

function threadHostExprDependencies(
  expression: Expr,
  decls: List<Decl>,
  acc: List<String>,
): List<String> {
  return match expression {
    ECall(callee: EVar(name: name, span: _), args: arguments, span: _) => {
      let withArguments = threadHostExprsDependencies(expressions: argumentValues(args: arguments), decls: decls, acc: acc)
      produce if (threadExternCallSafe(name: name, decls: decls) == Yes
        || threadExternCarrierConstructor(name: name, decls: decls) == Yes) {
        produce withArguments
      } else {
        produce list.prepend(item: name, onto: withArguments)
      }
    },
    EBinary(op: _, left: left, right: right, span: _) =>
      threadHostExprDependencies(
        expression: right,
        decls: decls,
        acc: threadHostExprDependencies(
          expression: left,
          decls: decls,
          acc: acc,
        ),
      ),
    EUnary(op: _, operand: operand, span: _) => threadHostExprDependencies(
      expression: operand,
      decls: decls,
      acc: acc,
    ),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) =>
      threadHostExprDependencies(
        expression: offset,
        decls: decls,
        acc: threadHostExprDependencies(
          expression: storage,
          decls: decls,
          acc: acc,
        ),
      ),
    EIf(cond: condition, thenItems: thenItems, elseItems: elseItems, span: _) =>
      threadHostExprsDependencies(
        expressions: elseItems,
        decls: decls,
        acc: threadHostExprsDependencies(
          expressions: thenItems,
          decls: decls,
          acc: threadHostExprDependencies(
            expression: condition,
            decls: decls,
            acc: acc,
          ),
        ),
      ),
    ETernary(cond: condition, thenExpr: thenExpression, elseExpr: elseExpression, span: _) =>
      threadHostExprDependencies(
        expression: elseExpression,
        decls: decls,
        acc: threadHostExprDependencies(
          expression: thenExpression,
          decls: decls,
          acc: threadHostExprDependencies(
            expression: condition,
            decls: decls,
            acc: acc,
          ),
        ),
      ),
    EBlock(items: items, span: _) => threadHostExprsDependencies(
      expressions: items,
      decls: decls,
      acc: acc,
    ),
    ELet(name: _, linear: _, ty: _, value: value, span: _) =>
      threadHostExprDependencies(expression: value, decls: decls, acc: acc),
    EField(base: base, name: "value", span: _) => threadHostExprDependencies(
      expression: base,
      decls: decls,
      acc: acc,
    ),
    EReturn(inner: inner, span: _) | EProduce(inner: inner, span: _) =>
      threadHostExprDependencies(expression: inner, decls: decls, acc: acc),
    _ => acc,
  }
}

function threadHostOptionalLocalTypeSafe(
  ty: Option<TypeExpr>,
  decls: List<Decl>,
): Pred {
  return match ty {
    None => Yes,
    Some(value) => threadHostLocalTypeSafe(ty: value, decls: decls),
  }
}

/// Values a `thread callback` graph may name (besides its own locals) form an
/// allowlist: `void`, `thread callback` addresses, whose implementations are proved
/// separately, and POSIX extern constants/variables of host-safe type. Module
/// functions used as values are Uno closures, non-thread callbacks enter
/// unproved implementations, and constructors or module lets are managed.
function threadHostValueNameSafe(name: String, decls: List<Decl>): Pred {
  // `void` is the unit value, an immediate with no representation.
  if (name == "void") {
    return Yes
  }
  return threadHostValueNameIn(name: name, decls: decls, allDecls: decls)
}

function threadHostValueNameIn(name: String, decls: List<Decl>, allDecls: List<Decl>): Pred {
  return match decls {
    [] => No,
    [decl, ...rest] => match decl {
      DExternTarget(
        path: _,
        target: ExternPosix,
        body: ExternDeclarations(types: _, functionTypes: _, constants: constants, callbacks: callbacks, functions: _),
        span: _,
      ) => if (externThreadedCallbackNamed(callbacks: callbacks, name: name) == Yes
        || threadHostConstantNamed(constants: constants, name: name, decls: allDecls) == Yes) {
        produce Yes
      } else { produce threadHostValueNameIn(name: name, decls: rest, allDecls: allDecls) },
      _ => threadHostValueNameIn(name: name, decls: rest, allDecls: allDecls),
    },
  }
}

function externThreadedCallbackNamed(callbacks: List<ExternCallback>, name: String): Pred {
  return match callbacks {
    [] => No,
    [callback, ...rest] => if (callback.local == name && callback.threaded == Yes) {
      produce Yes
    } else {
      produce externThreadedCallbackNamed(callbacks: rest, name: name)
    },
  }
}

function threadHostConstantNamed(constants: List<ExternConstant>, name: String, decls: List<Decl>): Pred {
  return match constants {
    [] => No,
    [constant, ...rest] => if (constant.local == name) {
      produce threadHostTypeSafe(ty: constant.ty, decls: decls)
    } else {
      produce threadHostConstantNamed(constants: rest, name: name, decls: decls)
    },
  }
}

function threadHostCallSafe(
  name: String,
  decls: List<Decl>,
  visiting: List<String>,
): Pred {
  return if (threadExternCallSafe(name: name, decls: decls) == Yes
    || threadExternCarrierConstructor(name: name, decls: decls) == Yes) {
    produce Yes
  } else if (stringInList(value: name, values: visiting) == Yes) {
    produce Yes
  } else {
    produce threadHostFunctionBoundarySafe(name: name, decls: decls)
  }
}

function threadHostFunctionBoundarySafe(name: String, decls: List<Decl>): Pred {
  return match moduleFunctionDeclNamed(decls: decls, name: name) {
    Some(DFunction(
      name: _,
      generics: [],
      params: params,
      ret: ret,
      body: _,
      exported: Internal,
      isAsync: No,
      span: _,
    )) => if (threadHostParamsSafe(params: params, decls: decls) == Yes) {
      produce threadHostTypeSafe(ty: ret, decls: decls)
    } else {
      produce No
    },
    _ => No,
  }
}

function threadExternCarrierConstructor(name: String, decls: List<Decl>): Pred {
  return match decls {
    [] => No,
    [decl, ...rest] => match decl {
      DExternTarget(
        path: _, target: ExternPosix,
        body: ExternDeclarations(types: types, functionTypes: _, constants: _, callbacks: _, functions: _),
        span: _,
      ) => if (externCarrierNamed(name: name, types: types) == Yes) {
        produce Yes
      } else {
        produce threadExternCarrierConstructor(name: name, decls: rest)
      },
      _ => threadExternCarrierConstructor(name: name, decls: rest),
    },
  }
}

function externCarrierNamed(name: String, types: List<ExternType>): Pred {
  return match types {
    [] => No,
    [foreignType, ...rest] => if (foreignType.local == name && match foreignType.carrier {
      Some(_) => true,
      None => false,
    }) {
      produce Yes
    } else {
      produce externCarrierNamed(name: name, types: rest)
    },
  }
}

function threadExternCallSafe(name: String, decls: List<Decl>): Pred {
  return match decls {
    [] => No,
    [decl, ...rest] => match decl {
      DExternTarget(
        path: _, target: ExternPosix,
        body: ExternDeclarations(
          types: types,
          functionTypes: functionTypes,
          constants: _, callbacks: _, functions: functions,
        ),
        span: _,
      ) => if (threadDirectExternNamed(name: name, functions: functions, decls: decls) == Yes
        || threadStorageOperationNamed(name: name, types: types, decls: decls) == Yes
        || threadFunctionOperationNamed(name: name, types: functionTypes, decls: decls) == Yes) {
        produce Yes
      } else {
        produce threadExternCallSafe(name: name, decls: rest)
      },
      _ => threadExternCallSafe(name: name, decls: rest),
    },
  }
}

function threadDirectExternNamed(
  name: String,
  functions: List<ExternCFunction>,
  decls: List<Decl>,
): Pred {
  return match functions {
    [] => No,
    [foreignFunction, ...rest] => {
      let signature = foreignFunction.signature
      let local = threadExternLocalName(signature: signature)
      produce if (local == name
        && match foreignFunction.failure { ExternCNoFailure => true, _ => false }
        && match foreignFunction.output { None => true, Some(_) => false }
        && threadHostParamsSafe(params: signature.params, decls: decls) == Yes
        && threadHostTypeSafe(ty: signature.ret, decls: decls) == Yes
        && threadExternMappingsSafe(mappings: foreignFunction.parameters) == Yes) {
        produce Yes
      } else {
        produce threadDirectExternNamed(name: name, functions: rest, decls: decls)
      }
    },
  }
}

function threadExternMappingsSafe(mappings: List<ExternCParameter>): Pred {
  return match mappings {
    [] => Yes,
    [mapping, ...rest] => match mapping.passing {
      ExternCScalar | ExternCBorrowedOpaque => threadExternMappingsSafe(
        mappings: rest,
      ),
      _ => No,
    },
  }
}

function threadStorageOperationNamed(
  name: String,
  types: List<ExternType>,
  decls: List<Decl>,
): Pred {
  return match types {
    [] => No,
    [foreignType, ...rest] => if (threadStorageOperationListNamed(
      name: name,
      operations: foreignType.operations,
      decls: decls,
    ) == Yes) {
      produce Yes
    } else {
      produce threadStorageOperationNamed(name: name, types: rest, decls: decls)
    },
  }
}

function threadStorageOperationListNamed(
  name: String,
  operations: List<ExternStorageOperation>,
  decls: List<Decl>,
): Pred {
  return match operations {
    [] => No,
    [operation, ...rest] => {
      let signature = match operation {
        ExternStorageNull(signature, _) => Some(signature),
        ExternStorageGet(_, signature, _) => Some(signature),
        ExternStorageSet(_, signature, _) => Some(signature),
        ExternStorageAddress(signature, _) => Some(signature),
        ExternViewOffset(signature) => Some(signature),
        ExternViewInterpret(signature) => Some(signature),
        _ => None,
      }
      produce match signature {
        Some(fn) => if (threadExternLocalName(signature: fn) == name
          && threadHostParamsSafe(params: fn.params, decls: decls) == Yes
          && threadHostTypeSafe(ty: fn.ret, decls: decls) == Yes) {
          produce Yes
        } else {
          produce threadStorageOperationListNamed(name: name, operations: rest, decls: decls)
        },
        None => threadStorageOperationListNamed(name: name, operations: rest, decls: decls),
      }
    },
  }
}

function threadFunctionOperationNamed(
  name: String,
  types: List<ExternFunctionType>,
  decls: List<Decl>,
): Pred {
  return match types {
    [] => No,
    [functionType, ...rest] => if (threadFunctionOperationListNamed(
      name: name,
      operations: functionType.operations,
      decls: decls,
    ) == Yes) {
      produce Yes
    } else {
      produce threadFunctionOperationNamed(name: name, types: rest, decls: decls)
    },
  }
}

function threadFunctionOperationListNamed(
  name: String,
  operations: List<ExternFunctionOperation>,
  decls: List<Decl>,
): Pred {
  return match operations {
    [] => No,
    [operation, ...rest] => {
      let signature = externFunctionOperationSignature(operation: operation)
      produce if (threadExternLocalName(signature: signature) == name
        && threadHostLocalParamsSafe(params: signature.params, decls: decls) == Yes
        && threadHostLocalTypeSafe(ty: signature.ret, decls: decls) == Yes) {
        produce Yes
      } else {
        produce threadFunctionOperationListNamed(name: name, operations: rest, decls: decls)
      }
    },
  }
}

function threadHostLocalParamsSafe(
  params: List<Param>,
  decls: List<Decl>,
): Pred {
  return match params {
    [] => Yes,
    [param, ...rest] => if (threadHostLocalTypeSafe(ty: param.ty, decls: decls) == Yes) {
      produce threadHostLocalParamsSafe(params: rest, decls: decls)
    } else {
      produce No
    },
  }
}

function threadExternLocalName(signature: ExternFn): String {
  return match signature.rename {
    Some(name) => name,
    None => signature.foreign,
  }
}

function moduleFunctionDeclNamed(
  decls: List<Decl>,
  name: String,
): Option<Decl> {
  return match decls {
    [] => None,
    [decl, ...rest] => match decl {
      DFunction(name: found, generics: _, params: _, ret: _, body: _, exported: _, isAsync: _, span: _) =>
        if (found == name) {
          produce Some(decl)
        } else {
          produce moduleFunctionDeclNamed(decls: rest, name: name)
        },
      _ => moduleFunctionDeclNamed(decls: rest, name: name),
    },
  }
}

/// A target implementation replaces a real Uno function body; it never
/// introduces a second declaration or a signature of its own.  Keeping the
/// fallback as the canonical declaration gives checking, documentation, LSP,
/// and non-web targets one source of truth.
function checkExternImplementations(
  decls: List<Decl>,
  allDecls: List<Decl>,
  seen: List<String>,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match decls {
    [] => diags,
    [decl, ...rest] => match decl {
      DExternTarget(
        path: _,
        target: target,
        body: ExternImplementations(implementations),
        span: span,
      ) => {
        let blockDiags = match implementations {
          [] => list.append(
            item: diag.errorHint(
              code: "E0503",
              span: span,
              message: "a " + externTargetName(target: target)
                + " extern implementation block must name at least one fallback function",
              hint: "add `foreignExport as unoFallback` inside the block",
            ),
            onto: diags,
          ),
          _ => diags,
        }
        let checked = checkExternImplementationItems(
          implementations: implementations,
          allDecls: allDecls,
          target: target,
          seen: seen,
          diags: blockDiags,
        )
        produce checkExternImplementations(
          decls: rest,
          allDecls: allDecls,
          seen: checked.seen,
          diags: checked.diags,
        )
      },
      _ => checkExternImplementations(
        decls: rest,
        allDecls: allDecls,
        seen: seen,
        diags: diags,
      ),
    },
  }
}

function checkExternImplementationItems(
  implementations: List<ExternImpl>,
  allDecls: List<Decl>,
  target: ExternTarget,
  seen: List<String>,
  diags: List<Diagnostic>,
): ExternImplementationCheck {
  return match implementations {
    [] => ExternImplementationCheck(seen: seen, diags: diags),
    [implementation, ...rest] => {
      let seenKey = externTargetName(target: target) + ":" + implementation.local
      let missingChecked = if (moduleFunctionNamed(
        decls: allDecls,
        name: implementation.local,
      ) == Yes) {
        produce diags
      } else {
        produce list.append(
          item: diag.errorHint(
            code: "E0503",
            span: implementation.span,
            message: externTargetName(target: target) + " extern implementation `"
              + implementation.foreign
              + "` has no Uno fallback function `" + implementation.local + "`",
            hint: "declare `function " + implementation.local
              + "(...)` in this module; its signature is the target implementation's contract",
          ),
          onto: diags,
        )
      }
      let duplicateChecked = if (nameInEnv(
        name: seenKey,
        names: seen,
      ) == Yes) {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: implementation.span,
            message: "duplicate " + externTargetName(target: target)
              + " extern implementation for `" + implementation.local + "`",
          ),
          onto: missingChecked,
        )
      } else {
        produce missingChecked
      }
      produce checkExternImplementationItems(
        implementations: rest,
        allDecls: allDecls,
        target: target,
        seen: list.prepend(item: seenKey, onto: seen),
        diags: duplicateChecked,
      )
    },
  }
}

function externTargetName(target: ExternTarget): String {
  return match target {
    ExternWeb => "web",
    ExternPosix => "posix",
  }
}

function moduleFunctionNamed(decls: List<Decl>, name: String): Pred {
  return match decls {
    [] => No,
    [decl, ...rest] => match decl {
      DFunction(name: found, generics: _, params: _, ret: _, body: _, exported: _, isAsync: _, span: _) =>
        if (found == name) {
          produce Yes
        } else {
          produce moduleFunctionNamed(decls: rest, name: name)
        },
      _ => moduleFunctionNamed(decls: rest, name: name),
    },
  }
}

function checkDecls(
  decls: List<Decl>,
  env: Env,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match decls {
    [] => diags,
    [d, ...rest] => checkDecls(
      decls: rest,
      env: env,
      tenv: tenv,
      diags: checkDecl(d: d, env: env, tenv: tenv, diags: diags),
    ),
  }
}

function reservedTypeNameDiagnostic(name: String, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return if (isReservedTypeName(name: name) == Yes) {
    produce list.append(item: diag.errorHint(
      code: "E0300",
      span: span,
      message: "type name `" + name + "` is reserved by the language prelude",
      hint: "choose a different name; `" + name + "` always denotes the built-in type",
    ), onto: diags)
  } else {
    produce diags
  }
}

function checkDecl(
  d: Decl,
  env: Env,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match d {
    DLaw(name: _, params: params, claim: claim, exported: _, span: _) => {
      let lawEnv = bindParams(params: params, env: env)
      let lawTenv = bindParamTys(params: params, tenv: tenv)
      let checkedParams = list.fold(over: params, from: checkParamsTypes(params: params, env: lawEnv, diags: diags), with: (checked: List<Diagnostic>, param: Param) =>
        checkKeyTypes(ty: teToTyInEnv(te: param.ty, tenv: tenv), span: param.span, tenv: tenv, diags: checked))
      produce checkExpr(
        e: claim,
        env: lawEnv,
        tenv: lawTenv,
        expected: TBool,
        diags: checkControlPosition(e: claim, position: OperandPosition, diags: checkedParams),
      )
    },
    DProof(target: _, params: params, body: body, span: _) => {
      let proofEnv = bindParams(params: params, env: env)
      let proofTenv = bindParamTys(params: params, tenv: tenv)
      produce checkProofStep(
        step: body,
        env: proofEnv,
        tenv: proofTenv,
        diags: checkParamsTypes(params: params, env: proofEnv, diags: diags),
      )
    },
    DFunction(name: name, generics: generics, params: params, ret: ret, body: body, exported: exported, isAsync: isAsync, span: span) => match declaredFunctionScheme(name: name, generics: generics, params: params, tenv: tenv) {
      TFun(params: _, ret: schemeReturn) => {
        let declaredReturn = match generics { [] => schemeReturn, _ => rigidTy(ty: schemeReturn) }
        let env1 = bindParams(params: params, env: bindGenericNames(generics: generics, env: env))
        // Async functions expose AsyncResult<T,E>, but their body returns the
        // immediate Result<T,E> that the scheduler will wrap.
        let expected = if (isAsync == Yes) {
          produce match declaredReturn {
            TAsyncResult(ok: ok, err: err) => TResult(ok: ok, err: err),
            _ => TResult(ok: declaredReturn, err: THole),
          }
        } else {
          produce declaredReturn
        }
        let signatureTys = match generics {
          [] => [],
          _ => list.prepend(item: declaredReturn, onto: list.map(over: params, transform: (param: Param) => teToTyInEnvWithGenerics(te: param.ty, generics: generics, tenv: tenv))),
        }
        let tenv1 = bindSignatureKeyContext(functionName: name, signature: signatureTys, tenv: bindBodyContext(tenv: bindTy(
          tenv: bindParamTys(params: params, tenv: bindGenericParams(generics: generics, tenv: tenv)),
          name: "__uno_enclosing_return_type",
          ty: expected,
        ), context: isAsync == Yes ? asyncBodyContext() : functionBodyContext()))
        let d0 = checkFunctionShape(
          name: name,
          params: params,
          ret: ret,
          body: body,
          exported: exported,
          span: span,
          diags: if (exported == Exported && match ret { TEHole => true, _ => false }) {
            produce list.append(item: diag.errorHint(code: "E0311", span: span, message: "exported function `" + name + "` requires an explicit complete signature", hint: "declare the complete callable interface at the module boundary"), onto: diags)
          } else if (match ret { TEHole => typeHasHole(ty: declaredReturn) == Yes, _ => false }) {
            produce list.append(item: diag.errorHint(code: "E0311", span: span, message: "function `" + name + "` cannot infer a complete return type", hint: "declare the return type explicitly; the inferred interface contains an unresolved type"), onto: diags)
          } else { produce diags },
        )
        let dAsync = checkAsyncReturn(
          isAsync: isAsync,
          declared: declaredReturn,
          span: span,
          diags: d0,
        )
        let dInferredProp = match ret {
          TEHole => match synthReturnLast(items: body, tenv: tenv1) {
            TBool => boolReturnDiagnostic(name: name, span: span, diags: dAsync),
            _ => dAsync,
          },
          _ => dAsync,
        }
        let dProtocol = checkProtocolDeclaration(name: name, generics: generics, params: params, declaredReturn: declaredReturn, body: body, tenv: tenv, span: span, diags: dInferredProp)
        let dParams = checkParamsTypes(params: params, env: env1, diags: paramsShadowModule(params: params, tenv: tenv, diags: dProtocol))
        let dReturn = match ret {
          TEHole => dParams,
          _ => checkReturnTypeExpr(ty: ret, span: span, env: env1, diags: dParams),
        }
        let d1 = if (keysPossible(tenv: tenv) == Yes) {
          produce list.fold(over: params, from: match ret { TEHole => dReturn, _ => checkKeyTypes(ty: declaredReturn, span: span, tenv: tenv1, diags: dReturn) }, with: (checked: List<Diagnostic>, param: Param) => match param.ty {
            TEHole => checked,
            written => checkKeyTypes(ty: teToTyInEnvWithGenerics(te: written, generics: generics, tenv: tenv), span: param.span, tenv: tenv1, diags: checked),
          })
        } else {
          produce dReturn
        }
        produce checkExprs(
          items: body,
          env: env1,
          tenv: tenv1,
          expected: expected,
          diags: d1,
        )
      },
      _ => list.append(item: diag.errorHint(code: "E0311", span: span, message: "function `" + name + "` has no callable declaration signature", hint: "remove conflicting declarations so the function has one complete interface"), onto: diags),
    },
    DLet(name: name, linear: _, ty: ty, value: value, exported: exported, span: span) => {
      let complete = if (exported == Exported && match ty { None => true, Some(_) => false }) {
        produce list.append(item: diag.errorHint(code: "E0311", span: span, message: "exported value `" + name + "` requires an explicit complete type", hint: "declare the complete value interface at the module boundary"), onto: diags)
      } else { produce diags }
      let d1 = match ty {
        None => complete,
        Some(t) => checkKeyTypes(ty: teToTyInEnv(te: t, tenv: tenv), span: span, tenv: tenv, diags: checkTypeExpr(ty: t, span: span, env: env, diags: complete)),
      }
      let expected = match ty {
        None => THole,
        Some(t) => teToTyInEnv(te: t, tenv: tenv),
      }
      let d3a = checkExpr(e: value, env: env, tenv: tenv, expected: expected, diags: checkControlPosition(e: value, position: OperandPosition, diags: d1))
      let inferred = synthExpr(e: value, tenv: tenv)
      let dUsed = if (name == "_") { produce checkDiscardedLet(value: value, annotation: ty, tenv: tenv, before: d1, diags: d3a) } else { produce d3a }
      // An unannotated module value whose type stays unresolved (and no earlier
      // error explains it) has no complete interface (§3.6).
      let d3 = match ty {
        None => if (diagnosticCount(items: d3a) == diagnosticCount(items: diags) && typeHasHole(ty: lookupTy(tenv: tenv, name: name)) == Yes) {
          produce list.append(item: diag.errorHint(code: "E0311", span: span, message: "value `" + name + "` cannot infer a complete type", hint: "annotate the declaration; the inferred type contains an unresolved type"), onto: dUsed)
        } else {
          produce dUsed
        },
        Some(_) => dUsed,
      }
      produce if (exported == Exported && containsAnonymousRecord(t: inferred) == Yes) {
        produce recordRestError(span: span, diags: d3)
      } else if (storageHoldsAnonymousRecord(t: inferred) == Yes) {
        produce recordRestError(span: span, diags: d3)
      } else {
        produce d3
      }
    },
    DTypeEquation(name: name, linear: _, generics: generics, rhs: rhs, exported: _, span: span) => {
      let typed = checkTypeExpr(
        ty: rhs,
        span: span,
        env: bindGenericNames(generics: generics, env: env),
        diags: reservedTypeNameDiagnostic(name: name, span: span, diags: diags),
      )
      produce list.append(
        item: diag.errorHint(
          code: "E0633",
          span: span,
          message: "type `" + name + "` cannot be defined as an equation to another type",
          hint: "use an ADT holder, variants, or a self-brand",
        ),
        onto: typed,
      )
    },
    DTypeSubset(
      name: name,
      linear: _,
      generics: _,
      constructors: constructors,
      parent: parent,
      exported: _,
      span: span,
    ) => checkTypeSubsetDecl(
      name: name,
      constructors: constructors,
      parent: parent,
      span: span,
      tenv: tenv,
      diags: reservedTypeNameDiagnostic(name: name, span: span, diags: diags),
    ),
    DType(name: name, linear: _, generics: generics, ctors: ctors, exported: _, span: span) => {
      let checked = checkCtors(
        ctors: ctors,
        span: span,
        env: bindGenericNames(generics: generics, env: env),
        diags: checkTypeDeclShape(ctors: ctors, span: span, diags: reservedTypeNameDiagnostic(name: name, span: span, diags: diags)),
      )
      // A generic declaration may key by its own parameters: every instantiation is
      // checked where it is written or inferred.
      let keyed = bindGenericKeyContext(names: generics, exempt: Yes, tenv: tenv)
      produce list.fold(over: localNominalFields(ctors: ctors, generics: generics, tenv: tenv), from: checked, with: (acc: List<Diagnostic>, field: LabeledValue<Ty>) =>
        checkKeyTypes(ty: field.value, span: span, tenv: keyed, diags: acc))
    },
    DExtern(path: _, fns: fns, span: _) => list.fold(over: fns, from: checkExternFns(fns: fns, env: env, diags: diags), with: (acc: List<Diagnostic>, f: ExternFn) => {
      let signature = list.prepend(item: teToTyInEnvWithGenerics(te: f.ret, generics: f.generics, tenv: tenv), onto: list.map(over: f.params, transform: (param: Param) => teToTyInEnvWithGenerics(te: param.ty, generics: f.generics, tenv: tenv)))
      let keyed = bindSignatureKeyContext(functionName: f.foreign, signature: signature, tenv: tenv)
      produce list.fold(over: signature, from: acc, with: (checked: List<Diagnostic>, ty: Ty) => checkKeyTypes(ty: ty, span: f.span, tenv: keyed, diags: checked))
    }),
    DExternTarget(path: _, target: target, body: body, span: span) => match body {
      ExternImplementations(_) => diags,
      ExternDeclarations(
        types: types,
        functionTypes: functionTypes,
        constants: constants,
        callbacks: callbacks,
        functions: functions,
      ) =>
        checkExternDeclarations(
          target: target,
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
          span: span,
          env: env,
          tenv: tenv,
          diags: diags,
        ),
    },
    DTest(name: _, body: body, span: _) => checkExprs(
      items: body,
      env: env,
      tenv: tenv,
      expected: THole,
      diags: checkControlStatements(items: body, diags: diags),
    ),
  }
}

/// Proof syntax uses the ordinary expression checker for every term. The
/// dedicated proof kernel later checks that these terms actually establish the
/// law; type-checking alone never turns a step into evidence.
function checkProofStep(
  step: ProofStep,
  env: Env,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match step {
    ProofDefinition(span: _) => diags,
    ProofUse(call: call, span: _) => checkProofLawCallArgs(
      call: call,
      env: env,
      tenv: tenv,
      diags: diags,
    ),
    ProofCongruence(using: using, span: _) => checkProofLawCallArgs(
      call: using,
      env: env,
      tenv: tenv,
      diags: diags,
    ),
    ProofMatch(scrut: scrut, arms: arms, span: span) => {
      let checkedMatch = checkExpr(
        e: EMatch(scrut: scrut, arms: list.map(over: arms, transform: (arm: ProofArm) => MatchArm(pattern: arm.pattern, guard: None, body: EBool(value: LitTrue, span: span))), span: span),
        env: env,
        tenv: tenv,
        expected: TBool,
        diags: diags,
      )
      produce checkProofArms(
        arms: arms,
        scrutTy: synthExpr(e: scrut, tenv: tenv),
        env: env,
        tenv: tenv,
        diags: checkedMatch,
      )
    },
    ProofCalc(start: start, steps: steps, span: _) => checkProofCalcSteps(
      steps: steps,
      env: env,
      tenv: tenv,
      diags: checkExpr(e: start, env: env, tenv: tenv, expected: THole, diags: diags),
    ),
  }
}

/// Law calls have a proof-only namespace. Ordinary Uno expressions cannot
/// call an erased law. Here we type-check argument expressions; the verifier
/// resolves the target law and checks its complete labeled signature.
function checkProofLawCallArgs(
  call: Expr,
  env: Env,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match call {
    ECall(callee: callee, args: argVals, span: span) => match callee {
      EVar(name: _, span: _) | EField(base: EVar(name: _, span: _), name: _, span: _) =>
        checkProofArgumentExprs(values: argumentValues(args: argVals), env: env, tenv: tenv, diags: diags),
      _ => list.append(
        item: diag.error(
          code: "E0951",
          span: span,
          message: "proof step must cite a named law",
        ),
        onto: diags,
      ),
    },
    _ => list.append(
      item: diag.error(
        code: "E0951",
        span: exprSpan(e: call),
        message: "proof step must call a named law",
      ),
      onto: diags,
    ),
  }
}

function checkProofArgumentExprs(
  values: List<Expr>,
  env: Env,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match values {
    [] => diags,
    [value, ...rest] => checkProofArgumentExprs(
      values: rest,
      env: env,
      tenv: tenv,
      diags: checkExpr(
        e: value,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: diags,
      ),
    ),
  }
}










function checkProofArms(
  arms: List<ProofArm>,
  scrutTy: Ty,
  env: Env,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match arms {
    [] => diags,
    [arm, ...rest] => checkProofArms(
      arms: rest,
      scrutTy: scrutTy,
      env: env,
      tenv: tenv,
      diags: checkProofStep(
        step: arm.body,
        env: bindPattern(pat: arm.pattern, env: env),
        tenv: bindPatternTy(pat: arm.pattern, ty: scrutTy, tenv: tenv),
        diags: diags,
      ),
    ),
  }
}

function checkProofCalcSteps(
  steps: List<ProofCalcStep>,
  env: Env,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match steps {
    [] => diags,
    [step, ...rest] => checkProofCalcSteps(
      steps: rest,
      env: env,
      tenv: tenv,
      diags: checkProofStep(
        step: step.reason,
        env: env,
        tenv: tenv,
        diags: checkExpr(
          e: step.value,
          env: env,
          tenv: tenv,
          expected: THole,
          diags: diags,
        ),
      ),
    ),
  }
}

function checkAsyncReturn(
  isAsync: Pred,
  declared: Ty,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  if (isAsync == No) {
    return diags
  } else {
    return match declared {
      TAsyncResult(ok: _, err: _) => diags,
      _ => list.append(
        item: diag.errorHint(
          code: "E0401",
          span: span,
          message: "async function must return `AsyncResult<_, _>`, found `"
            + tyName(t: declared) + "`",
          hint: "declare `AsyncResult<T, E>` and return `Result<T, E>` from the body",
        ),
        onto: diags,
      ),
    }
  }
}

function checkTypeSubsetDecl(
  name: String,
  constructors: List<String>,
  parent: String,
  span: Span,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match lookupTy(
    tenv: tenv,
    name: typeCtorSetName(typeName: parent),
  ) {
    TRecord(fields: parentConstructors) => checkSubsetConstructors(
      subset: name,
      constructors: constructors,
      parent: parent,
      parentConstructors: recordFieldNames(fields: parentConstructors),
      span: span,
      diags: diags,
    ),
    _ => list.append(
      item: diag.error(
        code: "E0401",
        span: span,
        message: "subset `" + name + "` has unknown ADT parent `" + parent + "`",
      ),
      onto: diags,
    ),
  }
}

function checkSubsetConstructors(
  subset: String,
  constructors: List<String>,
  parent: String,
  parentConstructors: List<String>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match constructors {
    [] => diags,
    [constructor, ...rest] => {
      let next = if (nameInEnv(name: constructor, names: parentConstructors) == Yes) {
        produce diags
      } else {
        produce list.append(
          item: diag.error(
            code: "E0401",
            span: span,
            message: "constructor `" + constructor + "` is not in parent `"
              + parent + "` for subset `" + subset + "`",
          ),
          onto: diags,
        )
      }
      produce checkSubsetConstructors(
        subset: subset,
        constructors: rest,
        parent: parent,
        parentConstructors: parentConstructors,
        span: span,
        diags: next,
      )
    },
  }
}

/// R-NO-PROP: `Bool` answers a condition where it is asked. Once it crosses a
/// function or data boundary, `true` no longer says which outcome it stands for.
function boolBoundaryDiagnostic(span: Span, message: String, hint: String, diags: List<Diagnostic>): List<Diagnostic> {
  return list.append(item: diag.errorHint(code: "E0410", span: span, message: message, hint: hint), onto: diags)
}

/// Conditions and operators call these protocol methods for their `Bool`.
function boolReturnDiagnostic(name: String, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return if (isComparisonMethodName(name: name) == Yes || name == "toBool" || name == "has" || name == "contains") {
    produce diags
  } else {
    produce boolBoundaryDiagnostic(span: span, message: "function must not return a pure proposition", hint: "return domain data instead of Bool", diags: diags)
  }
}

/// How a diagnostic describes `ty` when it is or contains `Bool`.
function boolTypeProblem(ty: Ty): Option<String> {
  return match ty {
    TBool => Some("must not have type `Bool`"),
    _ => tyMentionsBool(ty: ty) == Yes ? Some("must not have a type containing `Bool`") : None,
  }
}

function tyMentionsBool(ty: Ty): Pred {
  return match ty {
    TBool => Yes,
    TOption(item: item) | TList(item: item) => tyMentionsBool(ty: item),
    TResult(ok: ok, err: err) | TAsyncResult(ok: ok, err: err) => tyMentionsBool(ty: ok) == Yes ? Yes : tyMentionsBool(ty: err),
    TApplied(name: _, args: args) => anyTyMentionsBool(types: args),
    TRecord(fields: fields) => anyTyMentionsBool(types: list.map(over: fields, transform: (field: NamedValue<Ty>) => field.value)),
    TFun(params: params, ret: ret) => tyMentionsBool(ty: ret) == Yes ? Yes : anyTyMentionsBool(types: list.map(over: params, transform: (param: LabeledValue<Ty>) => param.value)),
    TInt | TStr | TFloat | TUnit | THole | TNever | TModule(path: _) | TNamed(_) | TVar(_) => No,
  }
}

function anyTyMentionsBool(types: List<Ty>): Pred {
  return match types {
    [] => No,
    [ty, ...rest] => tyMentionsBool(ty: ty) == Yes ? Yes : anyTyMentionsBool(types: rest),
  }
}

function boolParameterDiagnostic(kind: String, param: Param, ty: Ty, diags: List<Diagnostic>): List<Diagnostic> {
  return match boolTypeProblem(ty: ty) {
    None => diags,
    Some(problem) => boolBoundaryDiagnostic(span: param.span, message: kind + " parameter `" + param.name + "` " + problem, hint: "use a domain ADT instead of a Bool flag", diags: diags),
  }
}

function boolFieldDiagnostic(kind: String, name: String, ty: Ty, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match boolTypeProblem(ty: ty) {
    None => diags,
    Some(problem) => boolBoundaryDiagnostic(span: span, message: kind + " `" + name + "` " + problem, hint: "use a domain ADT (e.g. `Enabled | Disabled`) instead of Bool", diags: diags),
  }
}

/// The fields of one record literal. A nested literal reports its own fields.
function checkBoolRecordFields(fields: List<NamedValue<Expr>>, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  return list.fold(over: fields, from: diags, with: (checked: List<Diagnostic>, field: NamedValue<Expr>) => match field.value {
    ERecord(fields: _, span: _) => checked,
    value => boolFieldDiagnostic(kind: "record field", name: field.name, ty: synthExpr(e: value, tenv: tenv), span: exprSpan(e: value), diags: checked),
  })
}

/// The parameters, stored fields and exported values of one module.
function checkBoolBoundaries(decls: List<Decl>, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  let moduleIdentity = moduleIdentityOf(tenv: tenv)
  // Collected once: a scan of every declaration for each one is quadratic.
  let externs = list.filter(over: decls, where: (decl: Decl) => match decl {
    DExternTarget(path: _, target: _, body: _, span: _) => Keep,
    _ => Drop,
  })
  let found = list.fold(over: decls, from: diags, with: (checked: List<Diagnostic>, decl: Decl) => match decl {
    DFunction(name: name, generics: _, params: params, ret: _, body: _, exported: _, isAsync: _, span: _) =>
      if (ownsBoolParameters(name: name, moduleIdentity: moduleIdentity) == Yes || externCallbackImplementedBy(externs: externs, name: name) == Yes) {
        produce checked
      } else {
        produce list.fold(over: params, from: checked, with: (acc: List<Diagnostic>, param: Param) =>
          boolParameterDiagnostic(kind: "function", param: param, ty: teToTy(te: param.ty), diags: acc))
      },
    DType(name: name, linear: _, generics: _, ctors: ctors, exported: exported, span: span) =>
      if (exported == Internal && externPodOutputNamed(externs: externs, name: name) == Yes) {
        produce checked
      } else {
        produce list.fold(over: ctors, from: checked, with: (acc: List<Diagnostic>, ctor: Ctor) => match ctor {
          CtorNullary(name: _) => acc,
          CtorPayload(name: ctorName, ty: ty) => if (moduleIdentity == "uno:json_value" && ctorName == "JsonBool") { produce acc } else {
            produce boolFieldDiagnostic(kind: "type field", name: ctorName, ty: teToTy(te: ty), span: span, diags: acc)
          },
          CtorShape(name: _, fields: fields) => list.fold(over: fields, from: acc, with: (found: List<Diagnostic>, field: CtorField) =>
            boolFieldDiagnostic(kind: "type field", name: field.name, ty: teToTy(te: field.ty), span: span, diags: found)),
        })
      },
    DLet(name: name, linear: _, ty: ty, value: _, exported: Exported, span: span) =>
      if (moduleIdentity == "uno:schema" && name == "bool") { produce checked } else {
        produce boolFieldDiagnostic(kind: "exported value", name: name, ty: match ty {
          Some(written) => teToTy(te: written),
          None => lookupTy(tenv: tenv, name: name),
        }, span: span, diags: checked)
      },
    _ => checked,
  })
  return match boolShapeNames(decls: decls, externs: externs) {
    [] => found,
    shapes => checkBoolShapesStayPrivate(decls: decls, shapes: boolShapeHolders(decls: decls, known: shapes), diags: found),
  }
}

/// The private shapes whose `Bool` fields C chose.
function boolShapeNames(decls: List<Decl>, externs: List<Decl>): List<String> {
  return match externs {
    [] => [],
    _ => list.fold(over: decls, from: [], with: (names: List<String>, decl: Decl) => match decl {
      DType(name: name, linear: _, generics: _, ctors: ctors, exported: Internal, span: _) =>
        if (externPodOutputNamed(externs: externs, name: name) == Yes && anyTyMentionsBool(types: constructorFieldTypes(ctors: ctors)) == Yes) {
          produce list.prepend(item: name, onto: names)
        } else {
          produce names
        },
      _ => names,
    }),
  }
}

/// `known` and every private type that stores one of them, however deeply.
function boolShapeHolders(decls: List<Decl>, known: List<String>): List<String> {
  let grown = list.fold(over: decls, from: known, with: (names: List<String>, decl: Decl) => match decl {
    DType(name: name, linear: _, generics: _, ctors: ctors, exported: Internal, span: _) =>
      if (nameInList(names: names, name: name) == No && firstTypeNamed(types: constructorFieldTypes(ctors: ctors), names: names) != None) {
        produce list.prepend(item: name, onto: names)
      } else {
        produce names
      },
    DTypeSubset(name: name, linear: _, generics: _, constructors: _, parent: parent, exported: Internal, span: _) =>
      if (nameInList(names: names, name: name) == No && nameInList(names: names, name: parent) == Yes) {
        produce list.prepend(item: name, onto: names)
      } else {
        produce names
      },
    _ => names,
  })
  return grown == known ? known : boolShapeHolders(decls: decls, known: grown)
}

/// An exported declaration that names one of `shapes` would let other modules
/// read the `Bool` fields that only C interop may have.
function checkBoolShapesStayPrivate(decls: List<Decl>, shapes: List<String>, diags: List<Diagnostic>): List<Diagnostic> {
  return list.fold(over: decls, from: diags, with: (checked: List<Diagnostic>, decl: Decl) => match decl {
    DType(name: name, linear: _, generics: _, ctors: ctors, exported: Exported, span: span) =>
      boolShapeExposure(kind: "type", name: name, exposed: firstTypeNamed(types: constructorFieldTypes(ctors: ctors), names: shapes), span: span, diags: checked),
    DTypeSubset(name: name, linear: _, generics: _, constructors: _, parent: parent, exported: Exported, span: span) =>
      boolShapeExposure(kind: "type", name: name, exposed: nameInList(names: shapes, name: parent) == Yes ? Some(parent) : None, span: span, diags: checked),
    DFunction(name: name, generics: _, params: params, ret: ret, body: _, exported: Exported, isAsync: _, span: span) =>
      boolShapeExposure(kind: "function", name: name, exposed: firstTypeNamed(types: list.prepend(item: teToTy(te: ret), onto: list.map(over: params, transform: (param: Param) => teToTy(te: param.ty))), names: shapes), span: span, diags: checked),
    DLet(name: name, linear: _, ty: Some(ty), value: _, exported: Exported, span: span) =>
      boolShapeExposure(kind: "value", name: name, exposed: firstTypeNamed(types: [teToTy(te: ty)], names: shapes), span: span, diags: checked),
    _ => checked,
  })
}

function boolShapeExposure(kind: String, name: String, exposed: Option<String>, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match exposed {
    None => diags,
    Some(shape) => boolBoundaryDiagnostic(
      span: span,
      message: "exported " + kind + " `" + name + "` exposes `" + shape + "`, which stores a `Bool` that C chose",
      hint: "convert it to a domain type before it leaves the module",
      diags: diags,
    ),
  }
}

function constructorFieldTypes(ctors: List<Ctor>): List<Ty> {
  return list.fold(over: ctors, from: [], with: (types: List<Ty>, ctor: Ctor) => match ctor {
    CtorNullary(name: _) => types,
    CtorPayload(name: _, ty: ty) => list.prepend(item: teToTy(te: ty), onto: types),
    CtorShape(name: _, fields: fields) => list.fold(over: fields, from: types, with: (found: List<Ty>, field: CtorField) => list.prepend(item: teToTy(te: field.ty), onto: found)),
  })
}

/// The first of `names` that `types` mention at any depth.
function firstTypeNamed(types: List<Ty>, names: List<String>): Option<String> {
  return match types {
    [] => None,
    [ty, ...rest] => match typeNamedIn(ty: ty, names: names) {
      Some(name) => Some(name),
      None => firstTypeNamed(types: rest, names: names),
    },
  }
}

function typeNamedIn(ty: Ty, names: List<String>): Option<String> {
  return match ty {
    TNamed(name) => nameInList(names: names, name: name) == Yes ? Some(name) : None,
    TApplied(name: name, args: args) => nameInList(names: names, name: name) == Yes ? Some(name) : firstTypeNamed(types: args, names: names),
    TOption(item: item) | TList(item: item) => typeNamedIn(ty: item, names: names),
    TResult(ok: ok, err: err) | TAsyncResult(ok: ok, err: err) => firstTypeNamed(types: [ok, err], names: names),
    TRecord(fields: fields) => firstTypeNamed(types: list.map(over: fields, transform: (field: NamedValue<Ty>) => field.value), names: names),
    TFun(params: params, ret: ret) => firstTypeNamed(types: list.prepend(item: ret, onto: parameterTypes(params: params)), names: names),
    TBool | TInt | TStr | TFloat | TUnit | THole | TNever | TModule(path: _) | TVar(_) => None,
  }
}

/// The language's own `Bool` protocol, and the two callbacks that carry a JSON
/// `true`/`false` between `schema.bool` and `JsonBool`.
function ownsBoolParameters(name: String, moduleIdentity: String): Pred {
  return if ((moduleIdentity == "uno:bool" && (name == "toString" || name == "toBool" || name == "eq"))
    || (moduleIdentity == "uno:schema" && (name == "encodeBool" || name == "writeBool"))) { produce Yes } else { produce No }
}

/// C chooses the parameter types of a function it calls back.
function externCallbackImplementedBy(externs: List<Decl>, name: String): Pred {
  return list.fold(over: externs, from: No, with: (found: Pred, decl: Decl) => match decl {
    DExternTarget(path: _, target: _, body: ExternDeclarations(types: _, functionTypes: _, constants: _, callbacks: callbacks, functions: _), span: _) =>
      list.fold(over: callbacks, from: found, with: (named: Pred, callback: ExternCallback) => callback.implementation == name ? Yes : named),
    _ => found,
  })
}

/// C chooses the field types of a private shape that receives a `pod` output.
function externPodOutputNamed(externs: List<Decl>, name: String): Pred {
  return list.fold(over: externs, from: No, with: (found: Pred, decl: Decl) => match decl {
    DExternTarget(path: _, target: _, body: ExternDeclarations(types: _, functionTypes: _, constants: _, callbacks: _, functions: functions), span: _) =>
      list.fold(over: functions, from: found, with: (named: Pred, fn: ExternCFunction) => match fn.output {
        None => named,
        Some(_) => match fn.signature.ret {
          TENamed(name: "Result", args: [TENamed(name: output, args: _, linear: _), ..._], linear: _) => output == name ? Yes : named,
          _ => named,
        },
      }),
    _ => found,
  })
}

function checkFunctionShape(
  name: String,
  params: List<Param>,
  ret: TypeExpr,
  body: List<Expr>,
  exported: Visibility,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  let d0 = checkResultErrorType(
    ret: ret,
    span: span,
    diags: checkStatementProduces(items: body, diags: checkControlStatements(items: body, diags: diags)),
  )
  let d1 = match ret {
    TENamed(name: "Bool", args: _, linear: _) => boolReturnDiagnostic(name: name, span: span, diags: d0),
    _ => d0,
  }
  // A nullary function is observably different from a module value: each
  // invocation may explicitly allocate a fresh capability (uno:identity),
  // read a clock, or perform another declared operation. The call syntax
  // already represents that distinction honestly, so rejecting it forced
  // effectful APIs into non-callable exported closure values.
  let d2 = d1
  let d3 = if (exported == Exported && name == "main") {
    produce match params {
      [] => d2,
      _ => list.append(
        item: diag.errorHint(
          code: "E0830",
          span: span,
          message: "exported `main` must have no parameters",
          hint: "entry points are nullary",
        ),
        onto: d2,
      ),
    }
  } else {
    produce d2
  }
  if (blockAlwaysReturns(items: body) == Yes) {
    return d3
  } else {
    return list.append(
      item: diag.errorHint(
        code: "E0841",
        span: span,
        message: "function body must `return` (or `panic`) on every path",
        hint: "add an explicit return for every control-flow path",
      ),
      onto: d3,
    )
  }
}

function checkControlStatements(items: List<Expr>, diags: List<Diagnostic>): List<Diagnostic> {
  return list.fold(over: items, from: diags, with: (found: List<Diagnostic>, item: Expr) => checkControlPosition(e: item, position: StatementPosition, diags: found))
}

function checkControlOperands(items: List<Expr>, diags: List<Diagnostic>): List<Diagnostic> {
  return list.fold(over: items, from: diags, with: (found: List<Diagnostic>, item: Expr) => checkControlPosition(e: item, position: OperandPosition, diags: found))
}

/// A statement may end its block with `return` or `produce`; an operand may not.
type ControlPosition =
  | StatementPosition
  | OperandPosition

function checkControlPosition(e: Expr, position: ControlPosition, diags: List<Diagnostic>): List<Diagnostic> {
  return match e {
    EInt(value: _, span: _) | EFloat(value: _, span: _) | EBool(value: _, span: _) | EStr(value: _, span: _) | EVar(name: _, span: _) => diags,
    EReturn(inner: inner, span: span) => checkControlPosition(e: inner, position: OperandPosition, diags: position == StatementPosition ? diags : list.append(item: diag.errorHint(
      code: "E0841",
      span: span,
      message: "`return` is only legal in statement position",
      hint: "return from a statement of the function body; an operand, argument, ternary branch, or `let` initializer cannot return",
    ), onto: diags)),
    EProduce(inner: inner, span: span) => checkControlPosition(e: inner, position: OperandPosition, diags: position == StatementPosition ? diags : list.append(item: diag.errorHint(
      code: "E0412",
      span: span,
      message: "`produce` is only legal as a statement of a value block or a `match` arm result, not inside an expression",
      hint: "move `produce` to its own statement in the value block",
    ), onto: diags)),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) =>
      checkControlStatements(items: elseItems, diags: checkControlStatements(items: thenItems, diags: checkControlPosition(e: cond, position: OperandPosition, diags: diags))),
    EBlock(items: items, span: _) => checkControlStatements(items: items, diags: diags),
    EMatch(scrut: scrut, arms: arms, span: _) => list.fold(over: arms, from: checkControlPosition(e: scrut, position: OperandPosition, diags: diags), with: (found: List<Diagnostic>, arm: MatchArm) =>
      checkControlPosition(e: arm.body, position: StatementPosition, diags: match arm.guard {
        None => found,
        Some(guard) => checkControlPosition(e: guard, position: OperandPosition, diags: found),
      })),
    ETemplate(tag: tag, head: _, interpolations: holes, span: _) => checkControlOperands(items: templateValues(interpolations: holes), diags: match tag {
      None => diags,
      Some(callee) => checkControlPosition(e: callee, position: OperandPosition, diags: diags),
    }),
    ECall(callee: callee, args: args, span: _) => checkControlOperands(items: argumentValues(args: args), diags: checkControlPosition(e: callee, position: OperandPosition, diags: diags)),
    EBinary(op: _, left: left, right: right, span: _) => checkControlOperands(items: [left, right], diags: diags),
    EUnary(op: _, operand: operand, span: _) => checkControlPosition(e: operand, position: OperandPosition, diags: diags),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => checkControlOperands(items: [storage, offset], diags: diags),
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) => checkControlOperands(items: [cond, thenExpr, elseExpr], diags: diags),
    ELet(name: _, linear: _, ty: _, value: value, span: _) | ELetPattern(pat: _, value: value, span: _) => checkControlPosition(e: value, position: OperandPosition, diags: diags),
    ELambda(params: _, body: body, span: _) => checkControlPosition(e: body, position: OperandPosition, diags: diags),
    EList(items: items, span: _) => checkControlOperands(items: items, diags: diags),
    ERecord(fields: fields, span: _) => checkControlOperands(items: recordValues(fields: fields), diags: diags),
    EDict(entries: entries, span: _) => checkControlOperands(items: dictionaryValues(entries: entries), diags: checkControlOperands(items: dictionaryKeys(entries: entries), diags: diags)),
    EField(base: base, name: _, span: _) | EOptionalField(base: base, name: _, span: _) => checkControlPosition(e: base, position: OperandPosition, diags: diags),
    EIndex(base: base, index: index, span: _) => checkControlOperands(items: [base, index], diags: diags),
    EPipe(op: _, subject: subject, stage: stage, span: _) => checkControlOperands(items: [subject, stage], diags: diags),
    ETry(inner: inner, span: _) | EAwait(inner: inner, span: _) | EPanic(inner: inner, span: _) | EInspect(inner: inner, span: _) => checkControlPosition(e: inner, position: OperandPosition, diags: diags),
  }
}

function checkStatementProduces(
  items: List<Expr>,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match items {
    [] => diags,
    [item, ...rest] => {
      let next = match item {
        EProduce(inner: _, span: span) => list.append(
          item: diag.errorHint(
            code: "E0412",
            span: span,
            message: "`produce` is only legal inside a value-producing block",
            hint: "use `return` in a function body",
          ),
          onto: diags,
        ),
        EIf(cond: _, thenItems: thenItems, elseItems: elseItems, span: _) =>
          checkStatementProduces(
            items: elseItems,
            diags: checkStatementProduces(items: thenItems, diags: diags),
          ),
        EBlock(items: nested, span: _) => checkStatementProduces(items: nested, diags: diags),
        _ => diags,
      }
      produce checkStatementProduces(items: rest, diags: next)
    },
  }
}

function checkResultErrorType(
  ret: TypeExpr,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match ret {
    TENamed(name: name, args: [_, err], linear: _) => if ((name == "Result" || name == "AsyncResult")
      && isScalarTypeExpr(ty: err) == Yes) {
      produce list.append(
        item: diag.errorHint(
          code: "E0416",
          span: span,
          message: "`" + name + "` error type must not be a language scalar",
          hint: "use a domain error ADT",
        ),
        onto: diags,
      )
    } else {
      produce diags
    },
    _ => diags,
  }
}

function isScalarTypeExpr(ty: TypeExpr): Pred {
  return match ty {
    TENamed(name: name, args: _, linear: _) => if (name == "String" || name == "Int"
      || name == "Float" || name == "Bool" || name == "Bytes") {
      produce Yes
    } else {
      produce No
    },
    _ => No,
  }
}

function blockAlwaysReturns(items: List<Expr>): Pred {
  return match items {
    [] => No,
    [e, ...rest] => if (exprAlwaysReturns(e: e) == Yes) {
      produce Yes
    } else {
      produce blockAlwaysReturns(items: rest)
    },
  }
}

function exprAlwaysReturns(e: Expr): Pred {
  return match e {
    EReturn(inner: _, span: _) => Yes,
    EPanic(inner: _, span: _) => Yes,
    EIf(cond: _, thenItems: thenItems, elseItems: elseItems, span: _) => if (
      blockAlwaysReturns(items: thenItems) == Yes
        && blockAlwaysReturns(items: elseItems) == Yes
    ) {
      produce Yes
    } else {
      produce No
    },
    EMatch(scrut: _, arms: bodies, span: _) => allExprsReturn(items: armBodies(arms: bodies)),
    EBlock(items: items, span: _) => blockAlwaysReturns(items: items),
    _ => No,
  }
}

function allExprsReturn(items: List<Expr>): Pred {
  return match items {
    [] => No,
    [e, ...rest] => if (exprAlwaysReturns(e: e) == No) {
      produce No
    } else {
      produce match rest { [] => Yes, _ => allExprsReturn(items: rest) }
    },
  }
}

function checkTypeDeclShape(
  ctors: List<Ctor>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match ctors {
    [only] => match only {
      CtorPayload(name: _, ty: _) => list.append(
        item: diag.errorHint(
          code: "E0631",
          span: span,
          message: "a single-constructor type with an unnamed payload needs a field name",
          hint: "name the constructor payload field",
        ),
        onto: diags,
      ),
      // The parser now distinguishes `type A = B` (DTypeEquation) from the
      // explicit one-variant ADT `type A = | B`; every DType nullary here is
      // therefore a real constructor, including a self-brand.
      CtorNullary(name: _) => diags,
      _ => diags,
    },
    _ => diags,
  }
}

function bindParams(params: List<Param>, env: Env): Env {
  return match params {
    [] => env,
    [p, ...rest] => bindParams(params: rest, env: bind(name: p.name, env: env)),
  }
}

function checkCtors(
  ctors: List<Ctor>,
  span: Span,
  env: Env,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match ctors {
    [] => diags,
    [c, ...rest] => checkCtors(
      ctors: rest,
      span: span,
      env: env,
      diags: checkCtor(c: c, span: span, env: env, diags: diags),
    ),
  }
}

function checkCtor(
  c: Ctor,
  span: Span,
  env: Env,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match c {
    CtorNullary(name: _) => diags,
    CtorPayload(name: _, ty: ty) => checkTypeExpr(
      ty: ty,
      span: span,
      env: env,
      diags: diags,
    ),
    CtorShape(name: _, fields: fields) => checkFields(
      fields: fields,
      span: span,
      env: env,
      diags: diags,
    ),
  }
}

function checkFields(
  fields: List<CtorField>,
  span: Span,
  env: Env,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match fields {
    [] => diags,
    [f, ...rest] => checkFields(
      fields: rest,
      span: span,
      env: env,
      diags: checkTypeExpr(ty: f.ty, span: span, env: env, diags: diags),
    ),
  }
}

function checkExternFns(fns: List<ExternFn>, env: Env, diags: List<Diagnostic>): List<Diagnostic> {
  return match fns {
    [] => diags,
    [f, ...rest] => {
      let genericEnv = bindGenericNames(generics: f.generics, env: env)
      let d1 = checkReturnTypeExpr(ty: f.ret, span: f.span, env: genericEnv, diags: diags)
      let d2 = checkParamsTypes(params: f.params, env: genericEnv, diags: d1)
      produce checkExternFns(fns: rest, env: env, diags: d2)
    },
  }
}

function checkExternDeclarations(
  target: ExternTarget,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  constants: List<ExternConstant>,
  callbacks: List<ExternCallback>,
  functions: List<ExternCFunction>,
  span: Span,
  env: Env,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  let targetChecked = match target {
    ExternPosix => diags,
    ExternWeb => list.append(
      item: diag.error(
        code: "E0503",
        span: span,
        message: "direct host declarations are not valid for the web target; use an ordinary JavaScript extern block",
      ),
      onto: diags,
    ),
  }
  // An empty direct POSIX block is an explicit header import. The emitter
  // hoists and de-duplicates these literal headers before any module-owned C
  // layout or adapter, so no handwritten umbrella header is necessary.
  let nonEmpty = targetChecked
  let futureNames = externCallbackLocalNames(
    callbacks: callbacks,
    acc: externFunctionOperationLocalNames(
      functionTypes: functionTypes,
      acc: externFunctionTypeLocalNames(
        functionTypes: functionTypes,
        acc: externDirectLocalNames(
          functions: functions,
          acc: appendExternConstantLocalNames(constants: constants, acc: []),
        ),
      ),
    ),
  )
  let typeChecked = checkExternTypeDeclarations(
    types: types,
    allTypes: types,
    seen: futureNames,
    env: env,
    diags: nonEmpty,
  )
  let functionTypeChecked = checkExternFunctionTypeDeclarations(
    functionTypes: functionTypes,
    allFunctionTypes: functionTypes,
    types: types,
    seen: externStorageOperationLocalNames(
      types: types,
      acc: externTypeLocalNames(types: types, acc: []),
    ),
    env: env,
    tenv: tenv,
    diags: typeChecked,
  )
  let constantChecked = checkExternConstantDeclarations(
    constants: constants,
    types: types,
    seen: externFunctionOperationLocalNames(
      functionTypes: functionTypes,
      acc: externFunctionTypeLocalNames(
        functionTypes: functionTypes,
        acc: externStorageOperationLocalNames(
          types: types,
          acc: externTypeLocalNames(types: types, acc: []),
        ),
      ),
    ),
    env: env,
    diags: functionTypeChecked,
  )
  let callbackChecked = checkExternCallbackDeclarations(
    callbacks: callbacks,
    functionTypes: functionTypes,
    seen: appendExternConstantLocalNames(
      constants: constants,
      acc: externFunctionOperationLocalNames(
        functionTypes: functionTypes,
        acc: externFunctionTypeLocalNames(
          functionTypes: functionTypes,
          acc: externStorageOperationLocalNames(
            types: types,
            acc: externTypeLocalNames(types: types, acc: []),
          ),
        ),
      ),
    ),
    env: env,
    tenv: tenv,
    diags: constantChecked,
  )
  let names = externCallbackLocalNames(
    callbacks: callbacks,
    acc: appendExternConstantLocalNames(
      constants: constants,
      acc: externFunctionOperationLocalNames(
        functionTypes: functionTypes,
        acc: externFunctionTypeLocalNames(
          functionTypes: functionTypes,
          acc: externStorageOperationLocalNames(
            types: types,
            acc: externTypeLocalNames(types: types, acc: []),
          ),
        ),
      ),
    ),
  )
  return checkExternFunctionDeclarations(
    functions: functions,
    types: types,
    functionTypes: functionTypes,
    seen: names,
    env: env,
    tenv: tenv,
    diags: callbackChecked,
  )
}

function checkExternFunctionTypeDeclarations(
  functionTypes: List<ExternFunctionType>,
  allFunctionTypes: List<ExternFunctionType>,
  types: List<ExternType>,
  seen: List<String>,
  env: Env,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match functionTypes {
    [] => diags,
    [functionType, ...rest] => {
      let duplicateType = if (nameInEnv(name: functionType.local, names: seen) == Yes) {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: functionType.span,
            message: "duplicate POSIX extern name `" + functionType.local + "`",
          ),
          onto: diags,
        )
      } else {
        produce diags
      }
      let checked = checkExternFunctionOperations(
        functionType: functionType,
        functionTypes: allFunctionTypes,
        types: types,
        operations: functionType.operations,
        seen: list.prepend(item: functionType.local, onto: seen),
        symbolCount: 0,
        callCount: 0,
        endCount: 0,
        env: env,
        tenv: tenv,
        diags: duplicateType,
      )
      produce checkExternFunctionTypeDeclarations(
        functionTypes: rest,
        allFunctionTypes: allFunctionTypes,
        types: types,
        seen: externFunctionOperationNames(
          operations: functionType.operations,
          acc: list.prepend(item: functionType.local, onto: seen),
        ),
        env: env,
        tenv: tenv,
        diags: checked,
      )
    },
  }
}

function checkExternFunctionOperations(
  functionType: ExternFunctionType,
  functionTypes: List<ExternFunctionType>,
  types: List<ExternType>,
  operations: List<ExternFunctionOperation>,
  seen: List<String>,
  symbolCount: Int,
  callCount: Int,
  endCount: Int,
  env: Env,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match operations {
    [] => {
      let lifecycle = if (functionType.linear == Linear) {
        produce if (symbolCount == 1 && callCount > 0 && endCount == 1) {
          produce diags
        } else {
          produce list.append(
            item: diag.error(
              code: "E0503",
              span: functionType.span,
              message: "linear function-pointer type must declare exactly one `symbol`, at least one `call`, and exactly one `end`",
            ),
            onto: diags,
          )
        }
      } else if (symbolCount == 0 && callCount == 1 && endCount == 0) {
        produce diags
      } else {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: functionType.span,
            message: "static callback function-pointer type must declare exactly one `call` and no `symbol` or `end`",
          ),
          onto: diags,
        )
      }
      produce lifecycle
    },
    [operation, ...rest] => {
      let signature = externFunctionOperationSignature(operation: operation)
      let parameters = externFunctionOperationParameters(operation: operation)
      let local = match signature.rename { Some(name) => name, None => signature.foreign }
      let explicit = match signature.rename {
        Some(_) => diags,
        None => list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "external function-pointer operations require an explicit local name after `as`",
          ),
          onto: diags,
        ),
      }
      let unique = if (nameInEnv(name: local, names: seen) == Yes) {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "duplicate external function-pointer operation name `" + local + "`",
          ),
          onto: explicit,
        )
      } else {
        produce explicit
      }
      let typed = checkExternFns(fns: [signature], env: env, diags: unique)
      let mappings = checkExternCParameterMappings(
        mappings: parameters,
        params: signature.params,
        seen: [],
        diags: typed,
      )
      let abiParameters = checkExternCAbiParams(
        params: signature.params,
        mappings: parameters,
        types: types,
        functionTypes: functionTypes,
        diags: mappings,
      )
      let generic = match signature.generics {
        [] => abiParameters,
        _ => list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "external function-pointer operations cannot be generic",
          ),
          onto: abiParameters,
        ),
      }
      let valid = match operation {
        ExternFunctionSymbol(signature: fn, parameters: mappings) =>
          externFunctionSymbolShape(
            functionType: functionType,
            signature: fn,
            mappings: mappings,
            types: types,
          ),
        ExternFunctionCall(signature: fn, parameters: mappings) =>
          externFunctionCallShape(
            functionType: functionType,
            functionTypes: functionTypes,
            signature: fn,
            mappings: mappings,
            types: types,
          ),
        ExternFunctionEnd(signature: fn) => externFunctionEndShape(
          functionType: functionType,
          signature: fn,
        ),
      }
      let shape = if (valid == Yes) {
        produce generic
      } else {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "external function-pointer operation has an invalid signature for `" + functionType.local + "`",
          ),
          onto: generic,
        )
      }
      let nextSymbol = match operation {
        ExternFunctionSymbol(signature: _, parameters: _) => match symbolCount + 1 | Ok(value) => value | Err(_) => symbolCount,
        _ => symbolCount,
      }
      let nextCall = match operation {
        ExternFunctionCall(signature: _, parameters: _) => match callCount + 1 | Ok(value) => value | Err(_) => callCount,
        _ => callCount,
      }
      let nextEnd = match operation {
        ExternFunctionEnd(signature: _) => match endCount + 1 | Ok(value) => value | Err(_) => endCount,
        _ => endCount,
      }
      produce checkExternFunctionOperations(
        functionType: functionType,
        functionTypes: functionTypes,
        types: types,
        operations: rest,
        seen: list.prepend(item: local, onto: seen),
        symbolCount: nextSymbol,
        callCount: nextCall,
        endCount: nextEnd,
        env: env,
        tenv: tenv,
        diags: match operation {
          ExternFunctionCall(signature: _, parameters: _) => rejectBorrowedTextView(params: signature.params, mappings: parameters, ret: signature.ret, types: types, tenv: tenv, span: signature.span, diags: shape),
          _ => shape,
        },
      )
    },
  }
}

function externFunctionSymbolShape(
  functionType: ExternFunctionType,
  signature: ExternFn,
  mappings: List<ExternCParameter>,
  types: List<ExternType>,
): Pred {
  return match signature.params {
    [Param(name: _, ty: TENamed(name: raw, args: [], linear: Unrestricted), span: _)] =>
      if (functionType.linear == Linear
        && externVoidPointerTypeNamed(types: types, name: raw) == Yes
        && match mappings { [] => true, _ => false }
        && match signature.ret {
          TENamed(name: found, args: [], linear: Linear) => found == functionType.local,
          _ => false,
        }) { produce Yes } else { produce No },
    _ => No,
  }
}

function externFunctionCallShape(
  functionType: ExternFunctionType,
  functionTypes: List<ExternFunctionType>,
  signature: ExternFn,
  mappings: List<ExternCParameter>,
  types: List<ExternType>,
): Pred {
  return match signature.params {
    [Param(name: firstName, ty: TENamed(name: found, args: [], linear: declaredLinear), span: _), ...rest] => {
      let owner = found == functionType.local && declaredLinear == functionType.linear
      let borrow = if (functionType.linear == Linear) {
        produce externBorrowMappingNamed(
          mappings: mappings,
          name: firstName,
        )
      } else {
        produce if (externBorrowMappingNamed(mappings: mappings, name: firstName) == Yes) {
          produce No
        } else {
          produce Yes
        }
      }
      produce if (owner && borrow == Yes
        && externFunctionParamsSupported(
          params: rest,
          mappings: mappings,
          types: types,
          functionTypes: functionTypes,
        ) == Yes
        && externAbiTypeSupported(
          ty: signature.ret,
          types: types,
          allowVoid: Yes,
        ) == Yes) { produce Yes } else { produce No }
    },
    _ => No,
  }
}

function externFunctionEndShape(
  functionType: ExternFunctionType,
  signature: ExternFn,
): Pred {
  return match signature.params {
    [Param(name: _, ty: TENamed(name: found, args: [], linear: Linear), span: _)] =>
      if (functionType.linear == Linear && found == functionType.local
        && externStorageReturnsVoid(ty: signature.ret) == Yes) { produce Yes } else { produce No },
    _ => No,
  }
}

function externBorrowMappingNamed(
  mappings: List<ExternCParameter>,
  name: String,
): Pred {
  return match mappings {
    [] => No,
    [ExternCParameter(name: found, passing: passing, span: _), ...rest] => if (
      found == name && match passing { ExternCBorrowedOpaque => true, _ => false }
    ) {
      produce Yes
    } else {
      produce externBorrowMappingNamed(mappings: rest, name: name)
    },
  }
}

function externFunctionParamsSupported(
  params: List<Param>,
  mappings: List<ExternCParameter>,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
): Pred {
  return match params {
    [] => Yes,
    [param, ...rest] => if (externFunctionParamSupported(
      param: param,
      mappings: mappings,
      types: types,
      functionTypes: functionTypes,
    ) == Yes) {
      produce externFunctionParamsSupported(
        params: rest,
        mappings: mappings,
        types: types,
        functionTypes: functionTypes,
      )
    } else {
      produce No
    },
  }
}

function externFunctionParamSupported(
  param: Param,
  mappings: List<ExternCParameter>,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
): Pred {
  return match externCParamPassing(mappings: mappings, name: param.name) {
    ExternCScalar => externAnyAbiTypeSupported(
      ty: param.ty,
      types: types,
      functionTypes: functionTypes,
      allowVoid: No,
    ),
    ExternCBorrowedOpaque => match param.ty {
      TENamed(name: name, args: [], linear: _) => if (
        name == "String" || name == "Bytes"
        || externRawTypeNamed(types: types, name: name) == Yes
        || externFunctionTypeIsNamed(functionTypes: functionTypes, name: name) == Yes
      ) { produce Yes } else { produce No },
      _ => No,
    },
    _ => No,
  }
}

function checkExternTypeDeclarations(
  types: List<ExternType>,
  allTypes: List<ExternType>,
  seen: List<String>,
  env: Env,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match types {
    [] => diags,
    [foreignType, ...rest] => {
      let storageChecked = if (foreignType.storage == Yes && (foreignType.linear == Unrestricted
        || foreignType.exported == Exported || match foreignType.carrier { Some(_) => true, None => false })) {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: foreignType.span,
            message: "external storage must be private, linear, and must not have an Int carrier",
          ),
          onto: diags,
        )
      } else if (foreignType.view == Yes && (foreignType.linear == Linear || foreignType.exported == Exported
        || foreignType.storage == Yes || foreignType.dynamic == No
        || match foreignType.carrier { Some(_) => true, None => false })) {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: foreignType.span,
            message: "external views must be private, non-linear, dynamic, and must not have an Int carrier",
          ),
          onto: diags,
        )
      } else if (foreignType.storage == No && foreignType.view == No
        && match foreignType.operations { [] => false, _ => true }) {
        produce if (foreignType.linear == Linear) {
          produce diags
        } else {
          produce list.append(
            item: diag.error(
              code: "E0503",
              span: foreignType.span,
              message: "only a linear opaque external type may observe `null`",
            ),
            onto: diags,
          )
        }
      } else {
        produce diags
      }
      let carrierChecked = if (foreignType.linear == Linear && match foreignType.carrier {
        Some(_) => true,
        None => false,
      }) {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: foreignType.span,
            message: "transparent external scalars cannot be linear",
          ),
          onto: storageChecked,
        )
      } else {
        produce storageChecked
      }
      let invalid = if (foreignType.local == "Int" || foreignType.local == "Bool"
        || foreignType.local == "Float" || foreignType.local == "String"
        || foreignType.local == "Void" || foreignType.local == "Unit"
        || foreignType.local == "List" || foreignType.local == "Option"
        || foreignType.local == "Result" || foreignType.local == "AsyncResult") {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: foreignType.span,
            message: "opaque C type cannot replace built-in Uno type `" + foreignType.local + "`",
          ),
          onto: carrierChecked,
        )
      } else if (nameInEnv(name: foreignType.local, names: seen) == Yes) {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: foreignType.span,
            message: "duplicate POSIX extern name `" + foreignType.local + "`",
          ),
          onto: carrierChecked,
        )
      } else {
        produce carrierChecked
      }
      let layoutChecked = checkExternLayoutDeclaration(
        foreignType: foreignType,
        types: allTypes,
        env: env,
        diags: invalid,
      )
      let operationsChecked = if (foreignType.storage == Yes) {
        produce checkExternStorageOperations(
          storage: foreignType,
          types: allTypes,
          operations: foreignType.operations,
          seen: list.prepend(item: foreignType.local, onto: seen),
          ownedElement: externStorageOwnedElement(operations: foreignType.operations),
          zeroedCount: 0,
          addressCount: 0,
          endCount: 0,
          env: env,
          diags: layoutChecked,
        )
      } else if (foreignType.view == Yes) {
        produce checkExternViewOperations(
          view: foreignType,
          types: allTypes,
          operations: foreignType.operations,
          seen: list.prepend(item: foreignType.local, onto: seen),
          env: env,
          diags: layoutChecked,
        )
      } else if (match foreignType.operations { [] => false, _ => true }) {
        produce checkExternOpaqueOperations(
          opaque: foreignType,
          operations: foreignType.operations,
          seen: list.prepend(item: foreignType.local, onto: seen),
          env: env,
          diags: layoutChecked,
        )
      } else {
        produce layoutChecked
      }
      produce checkExternTypeDeclarations(
        types: rest,
        allTypes: allTypes,
        seen: externStorageOperationNames(
          operations: foreignType.operations,
          acc: list.prepend(item: foreignType.local, onto: seen),
        ),
        env: env,
        diags: operationsChecked,
      )
    },
  }
}

function checkExternLayoutDeclaration(
  foreignType: ExternType,
  types: List<ExternType>,
  env: Env,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match foreignType.layout {
    None => diags,
    Some(fields) => {
      let ownerChecked = if (foreignType.storage == No || foreignType.dynamic == Yes
        || externLayoutStructTag(name: foreignType.foreign) == No) {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: foreignType.span,
            message: "an external layout requires fixed linear storage named `struct <C identifier>`",
          ),
          onto: diags,
        )
      } else {
        produce diags
      }
      produce checkExternLayoutFields(
        fields: fields,
        types: types,
        seen: [],
        env: env,
        diags: ownerChecked,
      )
    },
  }
}

function checkExternLayoutFields(
  fields: List<ExternLayoutField>,
  types: List<ExternType>,
  seen: List<String>,
  env: Env,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match fields {
    [] => diags,
    [field, ...rest] => {
      let named = if (isCIdentifier(name: field.foreign) == Yes
        && nameInEnv(name: field.foreign, names: seen) == No) {
        produce diags
      } else {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: field.span,
            message: "external layout fields must be unique C identifiers",
          ),
          onto: diags,
        )
      }
      let checkedType = checkTypeExpr(
        ty: field.ty,
        span: field.span,
        env: env,
        diags: named,
      )
      let raw = match field.ty {
        TENamed(name: name, args: [], linear: Unrestricted) => if (
          externRawTypeNamed(types: types, name: name) == Yes
        ) {
          produce checkedType
        } else {
          produce list.append(
            item: diag.error(
              code: "E0503",
              span: field.span,
              message: "external layout fields require an exact non-linear imported host type",
            ),
            onto: checkedType,
          )
        },
        _ => list.append(
          item: diag.error(
            code: "E0503",
            span: field.span,
            message: "external layout fields require an exact non-linear imported host type",
          ),
          onto: checkedType,
        ),
      }
      produce checkExternLayoutFields(
        fields: rest,
        types: types,
        seen: list.prepend(item: field.foreign, onto: seen),
        env: env,
        diags: raw,
      )
    },
  }
}

function externLayoutStructTag(name: String): Pred {
  let prefix = "struct "
  if (util.startsWith(s: name, prefix: prefix) == No
    || string.length(of: name) <= string.length(of: prefix)) {
    return No
  }
  return isCIdentifier(
    name: string.slice(
      of: name,
      from: string.length(of: prefix),
      to: string.length(of: name),
    ),
  )
}

function checkExternOpaqueOperations(
  opaque: ExternType,
  operations: List<ExternStorageOperation>,
  seen: List<String>,
  env: Env,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match operations {
    [ExternStorageNull(signature: signature, parameters: parameters)] => {
      let local = match signature.rename {
        Some(name) => name,
        None => signature.foreign,
      }
      let checked = checkExternFns(fns: [signature], env: env, diags: diags)
      let mappings = checkExternCParameterMappings(
        mappings: parameters,
        params: signature.params,
        seen: [],
        diags: checked,
      )
      let unique = if (nameInEnv(name: local, names: seen) == No) {
        produce mappings
      } else {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "duplicate POSIX extern name `" + local + "`",
          ),
          onto: mappings,
        )
      }
      produce if (match signature.params {
        [Param(name: ownerName, ty: ownerType, span: _)] =>
          externStorageBorrowMatches(
            ownerName: ownerName,
            ownerType: ownerType,
            mappings: parameters,
            storage: opaque,
          ) == Yes,
        _ => false,
      } && match signature.ret {
        TENamed(name: "Bool", args: [], linear: Unrestricted) => true,
        _ => false,
      } && match signature.generics { [] => true, _ => false }) {
        produce unique
      } else {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "`null` must borrow this linear opaque type once and return Bool",
          ),
          onto: unique,
        )
      }
    },
    _ => list.append(
      item: diag.error(
        code: "E0503",
        span: opaque.span,
        message: "a linear opaque external type may declare exactly one `null` observation",
      ),
      onto: diags,
    ),
  }
}

function checkExternStorageOperations(
  storage: ExternType,
  types: List<ExternType>,
  operations: List<ExternStorageOperation>,
  seen: List<String>,
  ownedElement: Option<String>,
  zeroedCount: Int,
  addressCount: Int,
  endCount: Int,
  env: Env,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match operations {
    [] => {
      let withZeroed = if (zeroedCount == 1) {
        produce diags
      } else {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: storage.span,
            message: "external storage must declare exactly one `zeroed` constructor",
          ),
          onto: diags,
        )
      }
      let withAddress = if (addressCount <= 1) {
        produce withZeroed
      } else {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: storage.span,
            message: "external storage may declare at most one `address` operation",
          ),
          onto: withZeroed,
        )
      }
      produce if (endCount == 1) {
        produce withAddress
      } else {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: storage.span,
            message: "external storage must declare exactly one consuming `end` operation",
          ),
          onto: withAddress,
        )
      }
    },
    [operation, ...rest] => {
      let signature = externStorageOperationSignature(operation: operation)
      let parameters = externStorageOperationParameters(operation: operation)
      let local = match signature.rename { Some(name) => name, None => signature.foreign }
      let explicit = match signature.rename {
        Some(_) => diags,
        None => list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "external storage operations require an explicit local name after `as`",
          ),
          onto: diags,
        ),
      }
      let unique = if (nameInEnv(name: local, names: seen) == No) {
        produce explicit
      } else {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "duplicate external storage operation name `" + local + "`",
          ),
          onto: explicit,
        )
      }
      let typed = checkExternFns(fns: [signature], env: env, diags: unique)
      let mappings = checkExternCParameterMappings(
        mappings: parameters,
        params: signature.params,
        seen: [],
        diags: typed,
      )
      let shape = if (externStorageOperationShapeIsValid(
        operation: operation,
        storage: storage,
        types: types,
      ) == Yes) {
        produce mappings
      } else {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "external storage operation has an invalid signature for `=" + storage.local + "`",
          ),
          onto: mappings,
        )
      }
      let generic = match signature.generics {
        [] => shape,
        _ => list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "external storage operations cannot be generic",
          ),
          onto: shape,
        ),
      }
      let ownership = match ownedElement {
        None => generic,
        Some(name) => if (externStorageOperationUsesOwnedElement(
          operation: operation,
          name: name,
        ) == Yes) {
          produce generic
        } else {
          produce list.append(
            item: diag.error(
              code: "E0503",
              span: signature.span,
              message: "ownership-tracking external storage operations must use one linear raw element type",
            ),
            onto: generic,
          )
        },
      }
      let selector = if (externStorageSelectorMatches(
        operation: operation,
        dynamic: storage.dynamic,
      ) == Yes) {
        produce ownership
      } else {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "external storage selector does not match fixed or dynamic storage",
          ),
            onto: ownership,
        )
      }
      let layoutSelector = if (externStorageLayoutOperationMatches(
        storage: storage,
        operation: operation,
        types: types,
      ) == Yes) {
        produce selector
      } else {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "external storage field access must name a declared layout field with the same exact host type",
          ),
          onto: selector,
        )
      }
      let nextZeroed = match operation {
        ExternStorageZeroed(signature: _) => match zeroedCount + 1 {
          Ok(value) => value,
          Err(_) => zeroedCount,
        },
        _ => zeroedCount,
      }
      let nextEnd = match operation {
        ExternStorageEnd(signature: _) => match endCount + 1 {
          Ok(value) => value,
          Err(_) => endCount,
        },
        _ => endCount,
      }
      let nextAddress = match operation {
        ExternStorageAddress(signature: _, parameters: _) => match addressCount + 1 {
          Ok(value) => value,
          Err(_) => addressCount,
        },
        _ => addressCount,
      }
      produce checkExternStorageOperations(
        storage: storage,
        types: types,
        operations: rest,
        seen: list.prepend(item: local, onto: seen),
        ownedElement: ownedElement,
        zeroedCount: nextZeroed,
        addressCount: nextAddress,
        endCount: nextEnd,
        env: env,
        diags: layoutSelector,
      )
    },
  }
}

function checkExternViewOperations(
  view: ExternType,
  types: List<ExternType>,
  operations: List<ExternStorageOperation>,
  seen: List<String>,
  env: Env,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match operations {
    [] => if (match seen { [] => true, _ => false }) {
      produce list.append(
        item: diag.error(
          code: "E0503",
          span: view.span,
          message: "external view must declare at least one explicit `get` or `set` operation",
        ),
        onto: diags,
      )
    } else {
      produce diags
    },
    [operation, ...rest] => {
      let signature = externStorageOperationSignature(operation: operation)
      let local = match signature.rename { Some(name) => name, None => signature.foreign }
      let explicit = match signature.rename {
        Some(_) => diags,
        None => list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "external view operations require an explicit local name after `as`",
          ),
          onto: diags,
        ),
      }
      let typed = checkExternFns(fns: [signature], env: env, diags: explicit)
      let valid = externViewOperationShapeIsValid(
        operation: operation,
        view: view,
        types: types,
      )
      let checked = if (valid == Yes) {
        produce typed
      } else {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "external view operation must name a scalar value/member/index and use only non-owning raw values",
          ),
          onto: typed,
        )
      }
      let unique = if (nameInEnv(name: local, names: seen) == No) {
        produce checked
      } else {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "duplicate external view operation name `" + local + "`",
          ),
          onto: checked,
        )
      }
      let layoutChecked = if (externViewLayoutOperationMatches(
        view: view,
        operation: operation,
        types: types,
      ) == Yes) {
        produce unique
      } else {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: signature.span,
            message: "external view field access must name a declared layout field with the same exact host type",
          ),
          onto: unique,
        )
      }
      produce checkExternViewOperations(
        view: view,
        types: types,
        operations: rest,
        seen: list.prepend(item: local, onto: seen),
        env: env,
        diags: layoutChecked,
      )
    },
  }
}

function externStorageLayoutOperationMatches(
  storage: ExternType,
  operation: ExternStorageOperation,
  types: List<ExternType>,
): Pred {
  return match storage.layout {
    None => Yes,
    Some(fields) => externLayoutOperationMatches(
      fields: fields,
      operation: operation,
      types: types,
    ),
  }
}

function externViewLayoutOperationMatches(
  view: ExternType,
  operation: ExternStorageOperation,
  types: List<ExternType>,
): Pred {
  return match externLayoutForView(
    viewForeign: view.foreign,
    types: types,
  ) {
    None => Yes,
    Some(fields) => externLayoutOperationMatches(
      fields: fields,
      operation: operation,
      types: types,
    ),
  }
}

function externLayoutForView(
  viewForeign: String,
  types: List<ExternType>,
): Option<List<ExternLayoutField>> {
  return match types {
    [] => None,
    [foreignType, ...rest] => match foreignType.layout {
      Some(fields) => if (viewForeign == foreignType.foreign + " *") {
        produce Some(fields)
      } else {
        produce externLayoutForView(viewForeign: viewForeign, types: rest)
      },
      None => externLayoutForView(viewForeign: viewForeign, types: rest),
    },
  }
}

function externLayoutOperationMatches(
  fields: List<ExternLayoutField>,
  operation: ExternStorageOperation,
  types: List<ExternType>,
): Pred {
  return match operation {
    ExternStorageGet(
      selector: ExternStorageField(name),
      signature: signature,
      parameters: _,
    ) => externLayoutFieldMatches(
      fields: fields,
      name: name,
      actual: signature.ret,
      types: types,
    ),
    ExternStorageGet(
      selector: ExternStorageIndexedField(name),
      signature: signature,
      parameters: _,
    ) => externLayoutFieldMatches(
      fields: fields,
      name: name,
      actual: signature.ret,
      types: types,
    ),
    ExternStorageSet(
      selector: ExternStorageField(name),
      signature: signature,
      parameters: _,
    ) => match signature.params {
      [Param(name: _, ty: _, span: _), Param(name: _, ty: value, span: _)] =>
        externLayoutFieldMatches(
          fields: fields,
          name: name,
          actual: value,
          types: types,
        ),
      _ => No,
    },
    ExternStorageSet(
      selector: ExternStorageIndexedField(name),
      signature: signature,
      parameters: _,
    ) => match signature.params {
      [_, _, Param(name: _, ty: value, span: _)] => externLayoutFieldMatches(
        fields: fields,
        name: name,
        actual: value,
        types: types,
      ),
      _ => No,
    },
    ExternStorageTake(
      selector: ExternStorageIndexedField(_),
      signature: _,
      parameters: _,
    ) => No,
    ExternStorageTake(selector: ExternStorageField(_), signature: _, parameters: _) => No,
    ExternStorageGet(selector: ExternStorageSlot(_), signature: _, parameters: _)
      | ExternStorageSet(selector: ExternStorageSlot(_), signature: _, parameters: _)
      | ExternStorageTake(selector: ExternStorageSlot(_), signature: _, parameters: _) => No,
    _ => Yes,
  }
}

function externLayoutFieldMatches(
  fields: List<ExternLayoutField>,
  name: String,
  actual: TypeExpr,
  types: List<ExternType>,
): Pred {
  return match fields {
    [] => No,
    [field, ...rest] => if (field.foreign == name) {
      produce externRawTypesHaveSameForeign(
        left: field.ty,
        right: actual,
        types: types,
      )
    } else {
      produce externLayoutFieldMatches(
        fields: rest,
        name: name,
        actual: actual,
        types: types,
      )
    },
  }
}

function externRawTypesHaveSameForeign(
  left: TypeExpr,
  right: TypeExpr,
  types: List<ExternType>,
): Pred {
  return match left {
    TENamed(name: leftName, args: [], linear: Unrestricted) => match right {
      TENamed(name: rightName, args: [], linear: Unrestricted) => match externRawForeignName(
        types: types,
        name: leftName,
      ) {
        None => No,
        Some(leftForeign) => match externRawForeignName(types: types, name: rightName) {
          Some(rightForeign) => if (leftForeign == rightForeign) { produce Yes } else { produce No },
          None => No,
        },
      },
      _ => No,
    },
    _ => No,
  }
}

function externRawForeignName(
  types: List<ExternType>,
  name: String,
): Option<String> {
  return match types {
    [] => None,
    [foreignType, ...rest] => if (foreignType.local == name) {
      produce Some(foreignType.foreign)
    } else {
      produce externRawForeignName(types: rest, name: name)
    },
  }
}

function externViewOwnerType(ty: TypeExpr, view: ExternType): Pred {
  return match ty {
    TENamed(name: owner, args: [], linear: Unrestricted) => if (owner == view.local) {
      produce Yes
    } else {
      produce No
    },
    _ => No,
  }
}

function externViewReadableType(ty: TypeExpr, types: List<ExternType>): Pred {
  return if (externAbiTypeSupported(ty: ty, types: types, allowVoid: No) == Yes
    && externTypeExprIsLinearRaw(ty: ty, types: types) == No) {
    produce Yes
  } else {
    produce No
  }
}

function externViewOperationShapeIsValid(
  operation: ExternStorageOperation,
  view: ExternType,
  types: List<ExternType>,
): Pred {
  return match operation {
    ExternStorageGet(selector: selector, signature: fn, parameters: []) => match selector {
      ExternStorageValue | ExternStorageField(_) => match fn.params {
        [Param(name: _, ty: owner, span: _)] => if (
          externViewOwnerType(ty: owner, view: view) == Yes
        ) {
          produce externViewReadableType(ty: fn.ret, types: types)
        } else {
          produce No
        },
        _ => No,
      },
      ExternStorageIndex => match fn.params {
        [
          Param(name: _, ty: owner, span: _),
          Param(name: _, ty: TENamed(name: "Int", args: [], linear: Unrestricted), span: _),
        ] => if (externViewOwnerType(ty: owner, view: view) == Yes) {
          produce externViewReadableType(ty: fn.ret, types: types)
        } else {
          produce No
        },
        _ => No,
      },
      _ => No,
    },
    ExternStorageSet(selector: selector, signature: fn, parameters: []) => if (
      view.mutableView == Yes && externStorageReturnsVoid(ty: fn.ret) == Yes
    ) {
      produce match selector {
        ExternStorageValue | ExternStorageField(_) => match fn.params {
          [Param(name: _, ty: owner, span: _), Param(name: _, ty: value, span: _)] => if (
            externViewOwnerType(ty: owner, view: view) == Yes
          ) {
            produce externViewReadableType(ty: value, types: types)
          } else {
            produce No
          },
          _ => No,
        },
        ExternStorageIndex => match fn.params {
          [
            Param(name: _, ty: owner, span: _),
            Param(name: _, ty: TENamed(name: "Int", args: [], linear: Unrestricted), span: _),
            Param(name: _, ty: value, span: _),
          ] => if (externViewOwnerType(ty: owner, view: view) == Yes) {
            produce externViewReadableType(ty: value, types: types)
          } else {
            produce No
          },
          _ => No,
        },
        _ => No,
      }
    } else {
      produce No
    },
    ExternViewOffset(signature: fn) => match fn.params {
      [
        Param(name: _, ty: owner, span: _),
        Param(name: _, ty: offset, span: _),
      ] => if (externViewOwnerType(ty: owner, view: view) == Yes
        && externTransparentCarrierType(ty: offset, types: types) == Yes
        && externViewOwnerType(ty: fn.ret, view: view) == Yes) {
        produce Yes
      } else {
        produce No
      },
      _ => No,
    },
    ExternViewInterpret(signature: fn) => match fn.params {
      [Param(
        name: _,
        ty: TENamed(name: source, args: [], linear: Unrestricted),
        span: _,
      )] => if (externVoidPointerTypeNamed(types: types, name: source) == Yes
        && externViewOwnerType(ty: fn.ret, view: view) == Yes) {
        produce Yes
      } else {
        produce No
      },
      _ => No,
    },
    _ => No,
  }
}

function externTransparentCarrierType(ty: TypeExpr, types: List<ExternType>): Pred {
  return match ty {
    TENamed(name: name, args: [], linear: Unrestricted) => externCarrierNamed(
      name: name,
      types: types,
    ),
    _ => No,
  }
}

function externStorageOperationShapeIsValid(
  operation: ExternStorageOperation,
  storage: ExternType,
  types: List<ExternType>,
): Pred {
  return match operation {
    ExternStorageNull(signature: _, parameters: _) => No,
    ExternStorageZeroed(signature: signature) => if (storage.dynamic == Yes) {
      produce match signature.params {
        [Param(name: _, ty: TENamed(name: "Int", args: [], linear: Unrestricted), span: _)] =>
          externStorageOwnerType(ty: signature.ret, storage: storage),
        _ => No,
      }
    } else {
      produce match signature.params {
        [] => externStorageOwnerType(ty: signature.ret, storage: storage),
        _ => No,
      }
    },
    ExternStorageGet(selector: selector, signature: signature, parameters: parameters) =>
      if (externStorageAccessParametersMatch(
        params: signature.params,
        mappings: parameters,
        storage: storage,
        selector: selector,
        takesValue: No,
      ) == Yes && externAbiTypeSupported(ty: signature.ret, types: types, allowVoid: No) == Yes
        && externTypeExprIsLinearRaw(ty: signature.ret, types: types) == No) {
        produce Yes
      } else {
        produce No
      },
    ExternStorageSet(selector: selector, signature: signature, parameters: parameters) =>
      if (externStorageAccessParametersMatch(
        params: signature.params,
        mappings: parameters,
        storage: storage,
        selector: selector,
        takesValue: Yes,
      ) == Yes && externStorageSetValueSupported(
        params: signature.params,
        types: types,
      ) == Yes && externStorageIndexedFieldSetSupported(
        selector: selector,
        params: signature.params,
        types: types,
      ) == Yes && externStorageReturnsVoid(ty: signature.ret) == Yes) {
        produce Yes
      } else {
        produce No
      },
    ExternStorageTake(selector: selector, signature: signature, parameters: parameters) =>
      if (externStorageAccessParametersMatch(
        params: signature.params,
        mappings: parameters,
        storage: storage,
        selector: selector,
        takesValue: No,
      ) == Yes && externTypeExprIsLinearRaw(ty: signature.ret, types: types) == Yes) {
        produce Yes
      } else {
        produce No
      },
    ExternStorageAddress(signature: signature, parameters: parameters) => match signature.params {
      [Param(name: ownerName, ty: ownerType, span: _)] => if (
        externStorageBorrowMatches(
          ownerName: ownerName,
          ownerType: ownerType,
          mappings: parameters,
          storage: storage,
        ) == Yes
        && match signature.ret {
          TENamed(name: name, args: [], linear: Unrestricted) =>
            externNonStorageOpaqueTypeNamed(types: types, name: name) == Yes,
          _ => false,
        }
      ) { produce Yes } else { produce No },
      _ => No,
    },
    ExternViewOffset(signature: _) => No,
    ExternViewInterpret(signature: _) => No,
    ExternStorageEnd(signature: signature) => match signature.params {
      [Param(name: _, ty: ty, span: _)] => if (externStorageOwnerType(
        ty: ty,
        storage: storage,
      ) == Yes && externStorageReturnsVoid(ty: signature.ret) == Yes) {
        produce Yes
      } else {
        produce No
      },
      _ => No,
    },
  }
}

/// One member of a struct-array element is scalar storage, not a separately
/// tracked owner slot. Only `set index` paired with `take index` may transfer
/// a linear raw owner into compiler-owned storage.
function externStorageIndexedFieldSetSupported(
  selector: ExternStorageSelector,
  params: List<Param>,
  types: List<ExternType>,
): Pred {
  return match selector {
    ExternStorageIndexedField(_) => match params {
      [_, _, Param(name: _, ty: value, span: _)] => if (
        externTypeExprIsLinearRaw(ty: value, types: types) == Yes
      ) { produce No } else { produce Yes },
      _ => No,
    },
    _ => Yes,
  }
}

function externStorageOwnedElement(
  operations: List<ExternStorageOperation>,
): Option<String> {
  return match operations {
    [] => None,
    [operation, ...rest] => match operation {
      ExternStorageTake(
        selector: _,
        signature: ExternFn(
          foreign: _,
          rename: _,
          generics: _,
          params: _,
          ret: TENamed(name: name, args: [], linear: Linear),
          span: _,
        ),
        parameters: _,
      ) => Some(name),
      _ => externStorageOwnedElement(operations: rest),
    },
  }
}

function externStorageOperationUsesOwnedElement(
  operation: ExternStorageOperation,
  name: String,
): Pred {
  return match operation {
    ExternStorageSet(selector: _, signature: signature, parameters: _) =>
      externStorageSetOwnedElement(params: signature.params, name: name),
    ExternStorageTake(selector: _, signature: signature, parameters: _) => match signature.ret {
      TENamed(name: found, args: [], linear: Linear) => if (found == name) { produce Yes } else { produce No },
      _ => No,
    },
    _ => Yes,
  }
}

function externStorageSetOwnedElement(params: List<Param>, name: String): Pred {
  return match params {
    [_, Param(name: _, ty: TENamed(name: found, args: [], linear: Linear), span: _)] =>
      if (found == name) { produce Yes } else { produce No },
    [_, _, Param(name: _, ty: TENamed(name: found, args: [], linear: Linear), span: _)] =>
      if (found == name) { produce Yes } else { produce No },
    _ => No,
  }
}

function externStorageSetValueSupported(
  params: List<Param>,
  types: List<ExternType>,
): Pred {
  return match params {
    [Param(name: _, ty: _, span: _), Param(name: _, ty: value, span: _)] =>
      externAbiTypeSupported(ty: value, types: types, allowVoid: No),
    [
      Param(name: _, ty: _, span: _),
      Param(name: _, ty: TENamed(name: "Int", args: [], linear: Unrestricted), span: _),
      Param(name: _, ty: value, span: _),
    ] => externAbiTypeSupported(ty: value, types: types, allowVoid: No),
    _ => No,
  }
}

function externStorageAccessParametersMatch(
  params: List<Param>,
  mappings: List<ExternCParameter>,
  storage: ExternType,
  selector: ExternStorageSelector,
  takesValue: Pred,
): Pred {
  let indexed = match selector {
    ExternStorageIndex | ExternStorageIndexedField(_) => Yes,
    _ => No,
  }
  return match params {
    [Param(name: ownerName, ty: ownerType, span: _)] => if (indexed == No && takesValue == No) {
      produce externStorageBorrowMatches(
        ownerName: ownerName,
        ownerType: ownerType,
        mappings: mappings,
        storage: storage,
      )
    } else {
      produce No
    },
    [
      Param(name: ownerName, ty: ownerType, span: _),
      Param(name: _, ty: secondType, span: _),
    ] => if (indexed == Yes && takesValue == No
      && externStorageIndexType(ty: secondType) == Yes) {
      produce externStorageBorrowMatches(
        ownerName: ownerName,
        ownerType: ownerType,
        mappings: mappings,
        storage: storage,
      )
    } else if (indexed == No && takesValue == Yes) {
      produce externStorageBorrowMatches(
        ownerName: ownerName,
        ownerType: ownerType,
        mappings: mappings,
        storage: storage,
      )
    } else {
      produce No
    },
    [
      Param(name: ownerName, ty: ownerType, span: _),
      Param(name: _, ty: TENamed(name: "Int", args: [], linear: Unrestricted), span: _),
      Param(name: _, ty: _, span: _),
    ] => if (indexed == Yes && takesValue == Yes) {
      produce externStorageBorrowMatches(
        ownerName: ownerName,
        ownerType: ownerType,
        mappings: mappings,
        storage: storage,
      )
    } else {
      produce No
    },
    _ => No,
  }
}

function externStorageIndexType(ty: TypeExpr): Pred {
  return match ty {
    TENamed(name: "Int", args: [], linear: Unrestricted) => Yes,
    _ => No,
  }
}

function externStorageBorrowMatches(
  ownerName: String,
  ownerType: TypeExpr,
  mappings: List<ExternCParameter>,
  storage: ExternType,
): Pred {
  if (externStorageBorrowType(ty: ownerType, storage: storage) == No) {
    return No
  }
  return match mappings {
    [ExternCParameter(name: name, passing: ExternCBorrowedOpaque, span: _)] =>
      if (name == ownerName) { produce Yes } else { produce No },
    _ => No,
  }
}

function externStorageBorrowType(ty: TypeExpr, storage: ExternType): Pred {
  return match ty {
    TENamed(name: name, args: [], linear: Unrestricted) => if (name == storage.local) {
      produce Yes
    } else {
      produce No
    },
    _ => No,
  }
}

function externStorageOwnerType(ty: TypeExpr, storage: ExternType): Pred {
  return match ty {
    TENamed(name: name, args: [], linear: Linear) => if (name == storage.local) {
      produce Yes
    } else {
      produce No
    },
    _ => No,
  }
}

function externStorageReturnsVoid(ty: TypeExpr): Pred {
  return match ty { TEVoid => Yes, _ => No }
}

function externTypeExprIsLinearRaw(ty: TypeExpr, types: List<ExternType>): Pred {
  return match ty {
    TENamed(name: name, args: [], linear: Linear) => externLinearOpaqueTypeNamed(
      types: types,
      name: name,
    ),
    _ => No,
  }
}

function externLinearOpaqueTypeNamed(types: List<ExternType>, name: String): Pred {
  return match types {
    [] => No,
    [foreignType, ...rest] => if (foreignType.local == name
      && foreignType.linear == Linear && foreignType.storage == No) {
      produce Yes
    } else {
      produce externLinearOpaqueTypeNamed(types: rest, name: name)
    },
  }
}

function externNonStorageOpaqueTypeNamed(
  types: List<ExternType>,
  name: String,
): Pred {
  return match types {
    [] => No,
    [foreignType, ...rest] => if (foreignType.local == name
      && foreignType.linear == Unrestricted && foreignType.storage == No
      && match foreignType.carrier { None => true, Some(_) => false }
      && util.endsWith(s: foreignType.foreign, suffix: "*") == Yes) {
      produce Yes
    } else {
      produce externNonStorageOpaqueTypeNamed(types: rest, name: name)
    },
  }
}

/// Both `dlsym` and host-retained callback contexts use the POSIX `void *`
/// value explicitly declared by the surrounding extern block. A scalar,
/// storage owner, or arbitrary typed pointer is not an interchangeable address.
function externVoidPointerTypeNamed(types: List<ExternType>, name: String): Pred {
  return match types {
    [] => No,
    [foreignType, ...rest] => if (foreignType.local == name
      && foreignType.foreign == "void *"
      && foreignType.linear == Unrestricted
      && foreignType.storage == No
      && match foreignType.carrier { None => true, Some(_) => false }) {
      produce Yes
    } else {
      produce externVoidPointerTypeNamed(types: rest, name: name)
    },
  }
}

function externStorageSelectorMatches(
  operation: ExternStorageOperation,
  dynamic: Pred,
): Pred {
  return match operation {
    ExternStorageNull(signature: _, parameters: _) => Yes,
    ExternStorageZeroed(signature: _) => Yes,
    ExternStorageEnd(signature: _) => Yes,
    ExternStorageAddress(signature: _, parameters: _) => Yes,
    ExternViewOffset(signature: _) => Yes,
    ExternViewInterpret(signature: _) => Yes,
    ExternStorageGet(selector: selector, signature: _, parameters: _) =>
      externStorageSelectorKindMatches(selector: selector, dynamic: dynamic),
    ExternStorageSet(selector: selector, signature: _, parameters: _) =>
      externStorageSelectorKindMatches(selector: selector, dynamic: dynamic),
    ExternStorageTake(selector: selector, signature: _, parameters: _) => if (dynamic == Yes) {
      produce match selector { ExternStorageIndex => Yes, _ => No }
    } else {
      produce No
    },
  }
}

function externStorageSelectorKindMatches(
  selector: ExternStorageSelector,
  dynamic: Pred,
): Pred {
  return if (dynamic == Yes) {
    produce match selector {
      ExternStorageIndex => Yes,
      ExternStorageIndexedField(name) => isCIdentifier(name: name),
      _ => No,
    }
  } else {
    produce match selector {
      ExternStorageValue => Yes,
      ExternStorageField(name) => isCIdentifier(name: name),
      ExternStorageSlot(index) => if (index >= 0) { produce Yes } else { produce No },
      ExternStorageIndex => No,
      ExternStorageIndexedField(_) => No,
    }
  }
}

function externTypeLocalNames(types: List<ExternType>, acc: List<String>): List<String> {
  return match types {
    [] => acc,
    [foreignType, ...rest] => externTypeLocalNames(
      types: rest,
      acc: list.prepend(item: foreignType.local, onto: acc),
    ),
  }
}

function externFunctionTypeLocalNames(
  functionTypes: List<ExternFunctionType>,
  acc: List<String>,
): List<String> {
  return match functionTypes {
    [] => acc,
    [functionType, ...rest] => externFunctionTypeLocalNames(
      functionTypes: rest,
      acc: list.prepend(item: functionType.local, onto: acc),
    ),
  }
}

function externFunctionOperationNames(
  operations: List<ExternFunctionOperation>,
  acc: List<String>,
): List<String> {
  return match operations {
    [] => acc,
    [operation, ...rest] => {
      let signature = externFunctionOperationSignature(operation: operation)
      let local = match signature.rename { Some(name) => name, None => signature.foreign }
      produce externFunctionOperationNames(
        operations: rest,
        acc: list.prepend(item: local, onto: acc),
      )
    },
  }
}

function externFunctionOperationLocalNames(
  functionTypes: List<ExternFunctionType>,
  acc: List<String>,
): List<String> {
  return match functionTypes {
    [] => acc,
    [functionType, ...rest] => externFunctionOperationLocalNames(
      functionTypes: rest,
      acc: externFunctionOperationNames(
        operations: functionType.operations,
        acc: acc,
      ),
    ),
  }
}

function externCallbackLocalNames(
  callbacks: List<ExternCallback>,
  acc: List<String>,
): List<String> {
  return match callbacks {
    [] => acc,
    [callback, ...rest] => externCallbackLocalNames(
      callbacks: rest,
      acc: list.prepend(item: callback.local, onto: acc),
    ),
  }
}

function externStorageOperationNames(
  operations: List<ExternStorageOperation>,
  acc: List<String>,
): List<String> {
  return match operations {
    [] => acc,
    [operation, ...rest] => {
      let signature = externStorageOperationSignature(operation: operation)
      let local = match signature.rename { Some(name) => name, None => signature.foreign }
      produce externStorageOperationNames(
        operations: rest,
        acc: list.prepend(item: local, onto: acc),
      )
    },
  }
}

function externStorageOperationLocalNames(
  types: List<ExternType>,
  acc: List<String>,
): List<String> {
  return match types {
    [] => acc,
    [foreignType, ...rest] => externStorageOperationLocalNames(
      types: rest,
      acc: externStorageOperationNames(operations: foreignType.operations, acc: acc),
    ),
  }
}

function externDirectLocalNames(
  functions: List<ExternCFunction>,
  acc: List<String>,
): List<String> {
  return match functions {
    [] => acc,
    [foreignFunction, ...rest] => {
      let ExternCFunction(signature: signature, callKind: _, parameters: _, returnType: _, failure: _, output: _) = foreignFunction
      let local = match signature.rename { Some(name) => name, None => signature.foreign }
      produce externDirectLocalNames(
        functions: rest,
        acc: list.prepend(item: local, onto: acc),
      )
    },
  }
}

function checkExternCallbackDeclarations(
  callbacks: List<ExternCallback>,
  functionTypes: List<ExternFunctionType>,
  seen: List<String>,
  env: Env,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match callbacks {
    [] => diags,
    [callback, ...rest] => {
      let duplicate = if (nameInEnv(name: callback.local, names: seen) == Yes) {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: callback.span,
            message: "duplicate POSIX extern name `" + callback.local + "`",
          ),
          onto: diags,
        )
      } else {
        produce diags
      }
      let checked = match externFunctionTypeNamed(
        functionTypes: functionTypes,
        name: callback.functionType,
      ) {
        None => list.append(
          item: diag.error(
            code: "E0503",
            span: callback.span,
            message: "unknown callback function-pointer type `" + callback.functionType + "`",
          ),
          onto: duplicate,
        ),
        Some(functionType) => if (functionType.linear == Linear) {
          produce list.append(
            item: diag.error(
              code: "E0503",
              span: callback.span,
              message: "callback function-pointer type must be non-linear and program-lifetime",
            ),
            onto: duplicate,
          )
        } else {
          produce match externFunctionSingleCall(operations: functionType.operations) {
            None => list.append(
              item: diag.error(
                code: "E0503",
                span: callback.span,
                message: "callback function-pointer type must declare exactly one call shape",
              ),
              onto: duplicate,
            ),
            Some(call) => {
              let expected = externCallbackImplementationType(signature: call)
              let actual = lookupTy(tenv: tenv, name: callback.implementation)
              let explicitHostViews = externCallbackMappingsSafe(
                operations: functionType.operations,
              )
              produce if (explicitHostViews == Yes
                && isBound(name: callback.implementation, env: env) == Yes
                && tyEq(a: expected, b: actual) == Yes) {
                produce duplicate
              } else {
                produce list.append(
                  item: diag.error(
                    code: "E0503",
                    span: callback.span,
                    message: "callback implementation `" + callback.implementation
                      + "` must be a named Uno function with the callback call signature; callback inputs must be explicit imported host views, not `*String` or `*Bytes` borrows",
                  ),
                  onto: duplicate,
                )
              }
            },
          }
        },
      }
      produce checkExternCallbackDeclarations(
        callbacks: rest,
        functionTypes: functionTypes,
        seen: list.prepend(item: callback.local, onto: seen),
        env: env,
        tenv: tenv,
        diags: checked,
      )
    },
  }
}

/// Host callbacks cannot manufacture an owned Uno String or Bytes from a raw
/// pointer. Their call shape must therefore use explicit imported view/pointer
/// types plus explicit lengths. `*String` and `*Bytes` remain valid only when
/// Uno is the caller and owns the borrowed value for the duration of the call.
function externCallbackMappingsSafe(
  operations: List<ExternFunctionOperation>,
): Pred {
  return match operations {
    [] => Yes,
    [operation, ...rest] => match operation {
      ExternFunctionCall(signature: _, parameters: parameters) => match parameters {
        [] => externCallbackMappingsSafe(operations: rest),
        _ => No,
      },
      _ => externCallbackMappingsSafe(operations: rest),
    },
  }
}

function externFunctionTypeNamed(
  functionTypes: List<ExternFunctionType>,
  name: String,
): Option<ExternFunctionType> {
  return match functionTypes {
    [] => None,
    [functionType, ...rest] => if (functionType.local == name) {
      produce Some(functionType)
    } else {
      produce externFunctionTypeNamed(functionTypes: rest, name: name)
    },
  }
}

function externFunctionSingleCall(
  operations: List<ExternFunctionOperation>,
): Option<ExternFn> {
  return externFunctionSingleCallGo(operations: operations, found: None)
}

function externFunctionSingleCallGo(
  operations: List<ExternFunctionOperation>,
  found: Option<ExternFn>,
): Option<ExternFn> {
  return match operations {
    [] => found,
    [operation, ...rest] => match operation {
      ExternFunctionCall(signature: signature, parameters: _) => match found {
        None => externFunctionSingleCallGo(operations: rest, found: Some(signature)),
        Some(_) => None,
      },
      _ => externFunctionSingleCallGo(operations: rest, found: found),
    },
  }
}

function externCallbackImplementationType(signature: ExternFn): Ty {
  return match signature.params {
    [] => THole,
    [_, ...rest] => TFun(
      params: list.map(over: rest, transform: (param: Param) => LabeledValue(label: Some(param.name), value: teToTy(te: param.ty))),
      ret: teToTy(te: signature.ret),
    ),
  }
}

function checkExternConstantDeclarations(
  constants: List<ExternConstant>,
  types: List<ExternType>,
  seen: List<String>,
  env: Env,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match constants {
    [] => diags,
    [constant, ...rest] => {
      let typed = checkTypeExpr(ty: constant.ty, span: constant.span, env: env, diags: diags)
      let abiChecked = if (externAbiTypeSupported(
        ty: constant.ty,
        types: types,
        allowVoid: No,
      ) == Yes) {
        produce typed
      } else {
        produce list.append(
          item: diag.errorHint(
            code: "E0503",
            span: constant.span,
            message: "unsupported POSIX C extern constant ABI type",
            hint: "use Int, Bool, Float, or an opaque type declared in this extern block",
          ),
          onto: typed,
        )
      }
      let duplicate = if (nameInEnv(name: constant.local, names: seen) == Yes) {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: constant.span,
            message: "duplicate POSIX extern name `" + constant.local + "`",
          ),
          onto: abiChecked,
        )
      } else {
        produce abiChecked
      }
      produce checkExternConstantDeclarations(
        constants: rest,
        types: types,
        seen: list.prepend(item: constant.local, onto: seen),
        env: env,
        diags: duplicate,
      )
    },
  }
}

function appendExternConstantLocalNames(
  constants: List<ExternConstant>,
  acc: List<String>,
): List<String> {
  return match constants {
    [] => acc,
    [constant, ...rest] => appendExternConstantLocalNames(
      constants: rest,
      acc: list.prepend(item: constant.local, onto: acc),
    ),
  }
}

function checkExternFunctionDeclarations(
  functions: List<ExternCFunction>,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  seen: List<String>,
  env: Env,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match functions {
    [] => diags,
    [foreignFunction, ...rest] => {
      let ExternCFunction(
        signature: fn,
        callKind: callKind,
        parameters: parameterMappings,
        returnType: returnType,
        failure: failure,
        output: output,
      ) = foreignFunction
      let local = match fn.rename { Some(name) => name, None => fn.foreign }
      let typed = checkExternFns(fns: [fn], env: env, diags: diags)
      let mappingsChecked = checkExternCParameterMappings(
        mappings: parameterMappings,
        params: fn.params,
        seen: [],
        diags: typed,
      )
      let paramsChecked = checkExternCAbiParams(
        params: fn.params,
        mappings: parameterMappings,
        types: types,
        functionTypes: functionTypes,
        diags: mappingsChecked,
      )
      let invocationChecked = checkExternMacroDeclaration(
        callKind: callKind,
        fn: fn,
        mappings: parameterMappings,
        returnType: returnType,
        failure: failure,
        output: output,
        types: types,
        diags: paramsChecked,
      )
      let hasResultContract = if (externCFailureIsPresent(failure: failure) == Yes
        || match output { Some(_) => true, None => false }) {
        produce Yes
      } else {
        produce No
      }
      let usesResult = if (hasResultContract == Yes || (
        externCHasCString(parameters: parameterMappings) == Yes
          && externCResultErrorIsInt(ty: fn.ret) == Yes
      )) {
        produce Yes
      } else {
        produce No
      }
      let resultChecked = if (hasResultContract == Yes
        && externCResultErrorIsInt(ty: fn.ret) == No) {
        produce list.append(
          item: diag.errorHint(
            code: "E0503",
            span: fn.span,
            message: "POSIX extern failure and POD output mappings require `Result<T, Int>`",
            hint: "return the successful Uno value in Ok and the captured errno in Err",
          ),
          onto: invocationChecked,
        )
      } else {
        produce invocationChecked
      }
      let successType = if (usesResult == Yes) {
        produce externCResultOkType(ty: fn.ret)
      } else {
        produce fn.ret
      }
      let failureChecked = match output {
        Some(pod) => checkExternPodOutput(
          output: pod,
          success: successType,
          returnType: returnType,
          failure: failure,
          params: fn.params,
          tenv: tenv,
          span: fn.span,
          diags: resultChecked,
        ),
        None => if (externCFailureMatchesSuccess(
          failure: failure,
          success: successType,
          types: types,
        ) == Yes) {
          produce resultChecked
        } else {
          produce list.append(
            item: diag.errorHint(
              code: "E0503",
              span: fn.span,
              message: "POSIX extern failure predicate does not match its successful return type",
              hint: "negative and minusOne require Int or an opaque C type; nonzero requires Int; null requires an opaque C type",
            ),
            onto: resultChecked,
          )
        },
      }
      let abiChecked = match output {
        Some(_) => failureChecked,
        None => if (externAbiTypeSupported(
          ty: successType,
          types: types,
          allowVoid: if (usesResult == Yes) { produce No } else { produce Yes },
        ) == Yes) {
          produce failureChecked
        } else {
          produce list.append(
            item: diag.errorHint(
              code: "E0503",
              span: fn.span,
              message: "unsupported POSIX C extern return ABI type",
              hint: "use Int, Bool, Float, void, or an opaque type declared in this extern block",
            ),
            onto: failureChecked,
          )
        },
      }
      let viewChecked = rejectBorrowedTextView(params: fn.params, mappings: parameterMappings, ret: successType, types: types, tenv: tenv, span: fn.span, diags: abiChecked)
      let returnChecked = match returnType {
        None => viewChecked,
        Some(cType) => if (string.length(of: cType) == 0) {
          produce list.append(
            item: diag.error(
              code: "E0503",
              span: fn.span,
              message: "POSIX extern C return type must not be empty",
            ),
            onto: viewChecked,
          )
        } else {
          produce viewChecked
        },
      }
      let genericChecked = match fn.generics {
        [] => returnChecked,
        _ => list.append(
          item: diag.error(
            code: "E0503",
            span: fn.span,
            message: "POSIX C extern functions cannot be generic",
          ),
          onto: returnChecked,
        ),
      }
      let duplicate = if (nameInEnv(name: local, names: seen) == Yes) {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: fn.span,
            message: "duplicate POSIX extern name `" + local + "`",
          ),
          onto: genericChecked,
        )
      } else {
        produce genericChecked
      }
      produce checkExternFunctionDeclarations(
        functions: rest,
        types: types,
        functionTypes: functionTypes,
        seen: list.prepend(item: local, onto: seen),
        env: env,
        tenv: tenv,
        diags: duplicate,
      )
    },
  }
}

function checkExternMacroDeclaration(
  callKind: ExternCCallKind,
  fn: ExternFn,
  mappings: List<ExternCParameter>,
  returnType: Option<String>,
  failure: ExternCFailure,
  output: Option<ExternCPodOutput>,
  types: List<ExternType>,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match callKind {
    ExternCFixedFunction => diags,
    ExternCVariadicFunction => diags,
    ExternCMacroFunction => {
      let mappingsValid = externMacroMappingsAreScalar(mappings: mappings)
      let paramsValid = externMacroParametersSupported(params: fn.params, types: types)
      let resultValid = externMacroTypeSupported(ty: fn.ret, types: types)
      let returnPlain = match returnType { None => true, Some(_) => false }
      let failurePlain = match failure { ExternCNoFailure => true, _ => false }
      let outputPlain = match output { None => true, Some(_) => false }
      produce if (mappingsValid == Yes && paramsValid == Yes
        && resultValid == Yes && returnPlain && failurePlain && outputPlain) {
        produce diags
      } else {
        produce list.append(
          item: diag.errorHint(
            code: "E0503",
            span: fn.span,
            message: "POSIX macro externs require one plain scalar expression contract",
            hint: "use only non-linear scalar parameters/results; borrow, storage/view, function/callback, return override, failure, and POD output mappings are not permitted",
          ),
          onto: diags,
        )
      }
    },
  }
}

function externMacroMappingsAreScalar(
  mappings: List<ExternCParameter>,
): Pred {
  return match mappings {
    [] => Yes,
    [mapping, ...rest] => match mapping.passing {
      ExternCScalar => externMacroMappingsAreScalar(mappings: rest),
      _ => No,
    },
  }
}

function externMacroParametersSupported(
  params: List<Param>,
  types: List<ExternType>,
): Pred {
  return match params {
    [] => Yes,
    [param, ...rest] => if (externMacroTypeSupported(ty: param.ty, types: types) == Yes) {
      produce externMacroParametersSupported(params: rest, types: types)
    } else {
      produce No
    },
  }
}

function externMacroTypeSupported(
  ty: TypeExpr,
  types: List<ExternType>,
): Pred {
  return match ty {
    TENamed(name: name, args: [], linear: Unrestricted) => if (
      name == "Int" || name == "Bool" || name == "Float"
    ) {
      produce Yes
    } else {
      produce externMacroOpaqueScalarNamed(types: types, name: name)
    },
    _ => No,
  }
}

function externMacroOpaqueScalarNamed(
  types: List<ExternType>,
  name: String,
): Pred {
  return match types {
    [] => No,
    [foreignType, ...rest] => if (foreignType.local == name) {
      produce if (foreignType.linear == Unrestricted && foreignType.storage == No && foreignType.view == No) {
        produce Yes
      } else {
        produce No
      }
    } else {
      produce externMacroOpaqueScalarNamed(types: rest, name: name)
    },
  }
}

function checkExternPodOutput(
  output: ExternCPodOutput,
  success: TypeExpr,
  returnType: Option<String>,
  failure: ExternCFailure,
  params: List<Param>,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  let ExternCPodOutput(
    cType: cType,
    maximumBytes: maximumBytes,
    fields: mappings,
    span: outputSpan,
  ) = output
  let bounded = if (maximumBytes > 0 && maximumBytes <= 65536) {
    produce diags
  } else {
    produce list.append(
      item: diag.error(
        code: "E0503",
        span: outputSpan,
        message: "POSIX extern POD maximumBytes must be between 1 and 65536",
      ),
      onto: diags,
    )
  }
  let typedReturn = match returnType {
    Some("int") => bounded,
    _ => list.append(
      item: diag.error(
        code: "E0503",
        span: outputSpan,
        message: "POSIX extern POD output requires explicit `return: \"int\"`",
      ),
      onto: bounded,
    ),
  }
  let failed = match failure {
    ExternCNonzeroErrno => typedReturn,
    _ => list.append(
      item: diag.error(
        code: "E0503",
        span: outputSpan,
        message: "POSIX extern POD output requires `failure: nonzero(errno)`",
      ),
      onto: typedReturn,
    ),
  }
  let named = if (externParamNamed(params: params, name: "output") == No) {
    produce failed
  } else {
    produce list.append(
      item: diag.error(
        code: "E0503",
        span: span,
        message: "POSIX extern POD output reserves parameter name `output`",
      ),
      onto: failed,
    )
  }
  let nonEmpty = if (string.length(of: cType) > 0 && match mappings { [] => false, _ => true }) {
    produce named
  } else {
    produce list.append(
      item: diag.error(
        code: "E0503",
        span: outputSpan,
        message: "POSIX extern POD output requires a C type and at least one field",
      ),
      onto: named,
    )
  }
  return match success {
    TENamed(name: name, args: [], linear: Unrestricted) => {
      let resolved = teToTyInEnv(te: success, tenv: tenv)
      produce match resolved {
        TNamed(resolvedName) => if (nominalIsQualified(name: resolvedName) == Yes) {
          produce externPodProductError(span: outputSpan, diags: nonEmpty)
        } else {
          let constructors = lookupTy(
            tenv: tenv,
            name: typeCtorSetName(typeName: name),
          )
          let shape = nominalShapeSchema(ty: resolved, tenv: tenv)
          produce match constructors {
            TRecord(fields: [_]) => match shape {
              TRecord(fields: wantedTypes) => checkExternPodFields(wantedTypes: wantedTypes, mappings: mappings, seen: [], span: outputSpan, diags: nonEmpty),
              _ => externPodProductError(span: outputSpan, diags: nonEmpty),
            },
            _ => externPodProductError(span: outputSpan, diags: nonEmpty),
          }
        },
        _ => externPodProductError(span: outputSpan, diags: nonEmpty),
      }
    },
    _ => externPodProductError(span: outputSpan, diags: nonEmpty),
  }
}

function externPodProductError(span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return list.append(
    item: diag.error(
      code: "E0503",
      span: span,
      message: "POSIX extern POD output requires a local non-linear single-constructor product",
    ),
    onto: diags,
  )
}

function checkExternPodFields(wantedTypes: List<NamedValue<Ty>>, mappings: List<ExternCPodField>, seen: List<String>, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match mappings {
    [] => checkExternPodMissingFields(
      wantedNames: recordFieldNames(fields: wantedTypes),
      mappings: [],
      allMappings: [],
      span: span,
      diags: diags,
    ),
    _ => {
      let checked = checkExternPodMappings(mappings: mappings, wantedTypes: wantedTypes, seen: seen, span: span, diags: diags)
      produce checkExternPodMissingFields(
        wantedNames: recordFieldNames(fields: wantedTypes),
        mappings: mappings,
        allMappings: mappings,
        span: span,
        diags: checked,
      )
    },
  }
}

function checkExternPodMappings(mappings: List<ExternCPodField>, wantedTypes: List<NamedValue<Ty>>, seen: List<String>, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match mappings {
    [] => diags,
    [mapping, ...rest] => {
      let ExternCPodField(local: local, foreign: foreign, macro: macro, span: fieldSpan) = mapping
      let known = if (nameInEnv(name: local, names: recordFieldNames(fields: wantedTypes)) == Yes) {
        produce diags
      } else {
        produce list.append(
          item: diag.error(code: "E0503", span: fieldSpan, message: "unknown POSIX extern POD result field `" + local + "`"),
          onto: diags,
        )
      }
      let unique = if (nameInEnv(name: local, names: seen) == No) {
        produce known
      } else {
        produce list.append(
          item: diag.error(code: "E0503", span: fieldSpan, message: "duplicate POSIX extern POD result field `" + local + "`"),
          onto: known,
        )
      }
      let identifiers = if (isCIdentifier(name: foreign) == Yes && match macro {
        None => true,
        Some(name) => isCIdentifier(name: name) == Yes,
      }) {
        produce unique
      } else {
        produce list.append(
          item: diag.error(code: "E0503", span: fieldSpan, message: "POSIX extern POD members and macros must be C identifiers"),
          onto: unique,
        )
      }
      let fieldType = podWantedType(wanted: local, fields: wantedTypes)
      let scalar = match fieldType {
        TInt => match macro {
          None => identifiers,
          Some(_) => list.append(
            item: diag.error(code: "E0503", span: fieldSpan, message: "POSIX extern POD `using` macro requires a Bool result field"),
            onto: identifiers,
          ),
        },
        TBool => identifiers,
        _ => list.append(
          item: diag.error(code: "E0503", span: fieldSpan, message: "POSIX extern POD result fields must be Int or Bool"),
          onto: identifiers,
        ),
      }
      produce checkExternPodMappings(mappings: rest, wantedTypes: wantedTypes, seen: list.prepend(item: local, onto: seen), span: span, diags: scalar)
    },
  }
}

function checkExternPodMissingFields(
  wantedNames: List<String>,
  mappings: List<ExternCPodField>,
  allMappings: List<ExternCPodField>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match wantedNames {
    [] => diags,
    [wanted, ...rest] => checkExternPodMissingFields(
      wantedNames: rest,
      mappings: mappings,
      allMappings: allMappings,
      span: span,
      diags: if (podMappingNamed(mappings: allMappings, name: wanted) == Yes) {
        produce diags
      } else {
        produce list.append(
          item: diag.error(code: "E0503", span: span, message: "missing POSIX extern POD result field `" + wanted + "`"),
          onto: diags,
        )
      },
    ),
  }
}

function podMappingNamed(mappings: List<ExternCPodField>, name: String): Pred {
  return match mappings {
    [] => No,
    [field, ...rest] => if (field.local == name) {
      produce Yes
    } else {
      produce podMappingNamed(mappings: rest, name: name)
    },
  }
}

function podWantedType(wanted: String, fields: List<NamedValue<Ty>>): Ty {
  return lookupRecordField(fields: fields, name: wanted)
}


function isCIdentifier(name: String): Pred {
  if (string.length(of: name) == 0 || util.isIdentStart(ch: util.charAt(s: name, i: 0)) == No) {
    return No
  } else {
    return isCIdentifierRest(name: name, i: 1)
  }
}

function isCIdentifierRest(name: String, i: Int): Pred {
  if (i >= string.length(of: name)) {
    return Yes
  } else if (util.isIdentContinue(ch: util.charAt(s: name, i: i)) == No) {
    return No
  } else {
    return isCIdentifierRest(
      name: name,
      i: match i + 1 { Ok(next) => next, Err(_) => string.length(of: name) },
    )
  }
}

function checkExternCParameterMappings(
  mappings: List<ExternCParameter>,
  params: List<Param>,
  seen: List<String>,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match mappings {
    [] => diags,
    [mapping, ...rest] => {
      let ExternCParameter(name: name, passing: passing, span: span) = mapping
        let known = if (externParamNamed(params: params, name: name) == Yes) {
          produce diags
        } else {
          produce list.append(
            item: diag.error(
              code: "E0503",
              span: span,
              message: "POSIX extern mapping names unknown parameter `" + name + "`",
            ),
            onto: diags,
          )
        }
        let duplicate = if (nameInEnv(name: name, names: seen) == Yes) {
          produce list.append(
            item: diag.error(
              code: "E0503",
              span: span,
              message: "duplicate POSIX extern mapping for parameter `" + name + "`",
            ),
            onto: known,
          )
        } else {
          produce known
        }
        let typed = match externParamType(params: params, name: name) {
          None => duplicate,
          Some(ty) => if (externCPassingMatches(passing: passing, ty: ty) == Yes) {
            produce duplicate
          } else {
            produce list.append(
              item: diag.errorHint(
                code: "E0503",
                span: span,
                message: "POSIX extern borrowed mapping does not match parameter `" + name + "`",
                hint: "borrowedCString requires String; borrowedBytes requires Bytes; `*` requires String, Bytes, or an imported raw C type",
              ),
              onto: duplicate,
            )
          },
        }
        produce checkExternCParameterMappings(
          mappings: rest,
          params: params,
          seen: list.prepend(item: name, onto: seen),
          diags: typed,
        )
    },
  }
}

function externParamNamed(params: List<Param>, name: String): Pred {
  return match params {
    [] => No,
    [param, ...rest] => if (param.name == name) {
      produce Yes
    } else {
      produce externParamNamed(params: rest, name: name)
    },
  }
}

function externParamType(params: List<Param>, name: String): Option<TypeExpr> {
  return match params {
    [] => None,
    [param, ...rest] => if (param.name == name) {
      produce Some(param.ty)
    } else {
      produce externParamType(params: rest, name: name)
    },
  }
}

function externCPassingMatches(passing: ExternCParameterPassing, ty: TypeExpr): Pred {
  return match passing {
    ExternCScalar => Yes,
    ExternCBorrowedCString => match ty {
      TENamed(name: "String", args: [], linear: _) => Yes,
      _ => No,
    },
    ExternCBorrowedBytes => match ty {
      TENamed(name: "Bytes", args: [], linear: _) => Yes,
      _ => No,
    },
    ExternCBorrowedOpaque => match ty {
      TENamed(name: _, args: [], linear: _) => Yes,
      _ => No,
    },
  }
}

function externCFailureIsPresent(failure: ExternCFailure): Pred {
  return match failure {
    ExternCNoFailure => No,
    ExternCNegativeErrno => Yes,
    ExternCMinusOneErrno => Yes,
    ExternCNonzeroErrno => Yes,
    ExternCNullErrno => Yes,
  }
}

function externCFailureMatchesSuccess(
  failure: ExternCFailure,
  success: TypeExpr,
  types: List<ExternType>,
): Pred {
  return match failure {
    ExternCNoFailure => Yes,
    ExternCNegativeErrno => externCIntegerOrOpaqueSuccess(
      success: success,
      types: types,
    ),
    ExternCMinusOneErrno => externCIntegerOrOpaqueSuccess(
      success: success,
      types: types,
    ),
    ExternCNonzeroErrno => externCIntegerSuccess(success: success),
    ExternCNullErrno => match success {
      TENamed(name: name, args: [], linear: _) => externOpaqueTypeNamed(
        types: types,
        name: name,
      ),
      _ => No,
    },
  }
}

function externCIntegerOrOpaqueSuccess(
  success: TypeExpr,
  types: List<ExternType>,
): Pred {
  return match success {
    TENamed(name: "Int", args: [], linear: _) => Yes,
    TENamed(name: name, args: [], linear: _) => externOpaqueTypeNamed(
      types: types,
      name: name,
    ),
    _ => No,
  }
}

function externCIntegerSuccess(success: TypeExpr): Pred {
  return match success {
    TENamed(name: "Int", args: [], linear: _) => Yes,
    _ => No,
  }
}

function externCBorrowsManagedText(params: List<Param>, mappings: List<ExternCParameter>): Pred {
  return match params {
    [] => No,
    [param, ...rest] => if (match externCParamPassing(mappings: mappings, name: param.name) {
      ExternCBorrowedCString | ExternCBorrowedBytes => true,
      ExternCBorrowedOpaque => match param.ty {
        TENamed(name: name, args: [], linear: _) => name == "String" || name == "Bytes",
        _ => false,
      },
      ExternCScalar => false,
    }) { produce Yes } else { produce externCBorrowsManagedText(params: rest, mappings: mappings) },
  }
}

function externScalarParamOfType(params: List<Param>, mappings: List<ExternCParameter>, ty: TypeExpr): Pred {
  return match params {
    [] => No,
    [param, ...rest] => if (match param.ty {
      TENamed(name: found, args: [], linear: _) => match ty { TENamed(name: wanted, args: [], linear: _) => found == wanted, _ => false },
      _ => false,
    } && match externCParamPassing(mappings: mappings, name: param.name) {
      ExternCScalar => true,
      _ => false,
    }) { produce Yes } else { produce externScalarParamOfType(params: rest, mappings: mappings, ty: ty) },
  }
}

/// A view into borrowed String/Bytes memory would outlive the call's borrow
/// and could write through an immutable managed value. A view result is
/// accepted only when it is attributable to a by-value view parameter of the
/// same type (`memcpy` returning its destination).
function rejectBorrowedTextView(params: List<Param>, mappings: List<ExternCParameter>, ret: TypeExpr, types: List<ExternType>, tenv: TypeEnv, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return if (externCBorrowsManagedText(params: params, mappings: mappings) == Yes
    && externViewTypeExpr(ty: ret, types: types, tenv: tenv) == Yes
    && externScalarParamOfType(params: params, mappings: mappings, ty: ret) == No) {
    produce list.append(
      item: diag.errorHint(
        code: "E0503",
        span: span,
        message: "POSIX extern function that borrows String or Bytes cannot return a view",
        hint: "return an offset or length as Int and read the borrowed value through a scoped call instead",
      ),
      onto: diags,
    )
  } else {
    produce diags
  }
}

/// Views declared in a sibling extern block of this module are visible only
/// through the module type environment.
function externViewTypeExpr(ty: TypeExpr, types: List<ExternType>, tenv: TypeEnv): Pred {
  return match ty {
    TENamed(name: name, args: [], linear: _) => if (externViewTypeNamed(types: types, name: name) == Yes) {
      produce Yes
    } else {
      produce match lookupTy(tenv: tenv, name: externViewKey(typeName: name)) { TBool => Yes, _ => No }
    },
    _ => No,
  }
}

function externViewTypeNamed(types: List<ExternType>, name: String): Pred {
  return match types {
    [] => No,
    [foreignType, ...rest] => if (foreignType.local == name && foreignType.view == Yes) {
      produce Yes
    } else {
      produce externViewTypeNamed(types: rest, name: name)
    },
  }
}

function externCHasCString(parameters: List<ExternCParameter>): Pred {
  return match parameters {
    [] => No,
    [parameter, ...rest] => match parameter {
      ExternCParameter(name: _, passing: ExternCBorrowedCString, span: _) => Yes,
      _ => externCHasCString(parameters: rest),
    },
  }
}

function externCResultErrorIsInt(ty: TypeExpr): Pred {
  return match ty {
    TENamed(
      name: "Result",
      args: [_, TENamed(name: "Int", args: [], linear: _)],
      linear: _,
    ) => Yes,
    _ => No,
  }
}

function externCResultOkType(ty: TypeExpr): TypeExpr {
  return match ty {
    TENamed(name: "Result", args: [ok, _], linear: _) => ok,
    _ => TEHole,
  }
}

function externCParamPassing(
  mappings: List<ExternCParameter>,
  name: String,
): ExternCParameterPassing {
  return match mappings {
    [] => ExternCScalar,
    [mapping, ...rest] => {
      let ExternCParameter(name: found, passing: passing, span: _) = mapping
      produce if (found == name) {
        produce passing
      } else {
        produce externCParamPassing(mappings: rest, name: name)
      }
    },
  }
}

function checkExternCAbiParams(
  params: List<Param>,
  mappings: List<ExternCParameter>,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match params {
    [] => diags,
    [param, ...rest] => {
      let passing = externCParamPassing(mappings: mappings, name: param.name)
      let checked = match passing {
        ExternCScalar => if (externAnyAbiTypeSupported(
          ty: param.ty,
          types: types,
          functionTypes: functionTypes,
          allowVoid: No,
        ) == Yes) {
          produce diags
        } else {
          produce list.append(
            item: diag.errorHint(
              code: "E0503",
              span: param.span,
              message: "unsupported POSIX C extern parameter ABI type",
              hint: "use a scalar/opaque ABI type or declare an extern-only borrowed mapping",
            ),
            onto: diags,
          )
        },
        ExternCBorrowedOpaque => match param.ty {
          TENamed(name: name, args: [], linear: _) => if ((name == "String" || name == "Bytes")
            || externRawTypeNamed(types: types, name: name) == Yes
            || externFunctionTypeIsNamed(functionTypes: functionTypes, name: name) == Yes) {
            produce diags
          } else {
            produce list.append(
              item: diag.error(
                code: "E0503",
                span: param.span,
                message: "POSIX extern `*` parameter requires String, Bytes, or an imported raw C type",
              ),
              onto: diags,
            )
          },
          _ => list.append(
            item: diag.error(
              code: "E0503",
              span: param.span,
              message: "POSIX extern `*` parameter requires String, Bytes, or an imported raw C type",
            ),
            onto: diags,
          ),
        },
        _ => diags,
      }
      produce checkExternCAbiParams(
        params: rest,
        mappings: mappings,
        types: types,
        functionTypes: functionTypes,
        diags: checked,
      )
    },
  }
}

function externAnyAbiTypeSupported(
  ty: TypeExpr,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  allowVoid: Pred,
): Pred {
  if (externAbiTypeSupported(ty: ty, types: types, allowVoid: allowVoid) == Yes) {
    return Yes
  } else {
    return match ty {
      TENamed(name: name, args: [], linear: _) => externFunctionTypeIsNamed(
        functionTypes: functionTypes,
        name: name,
      ),
      _ => No,
    }
  }
}

function externFunctionTypeIsNamed(
  functionTypes: List<ExternFunctionType>,
  name: String,
): Pred {
  return match functionTypes {
    [] => No,
    [functionType, ...rest] => if (functionType.local == name) {
      produce Yes
    } else {
      produce externFunctionTypeIsNamed(functionTypes: rest, name: name)
    },
  }
}

function externAbiTypeSupported(
  ty: TypeExpr,
  types: List<ExternType>,
  allowVoid: Pred,
): Pred {
  return match ty {
    TENamed(name: name, args: [], linear: _) => if (
      name == "Int" || name == "Bool" || name == "Float"
    ) {
      produce Yes
    } else if (name == "Never") {
      produce allowVoid
    } else {
      produce externOpaqueTypeNamed(types: types, name: name)
    },
    TEVoid => allowVoid,
    _ => No,
  }
}

function externOpaqueTypeNamed(types: List<ExternType>, name: String): Pred {
  return match types {
    [] => No,
    [foreignType, ...rest] => if (foreignType.local == name && foreignType.storage == No) {
      produce Yes
    } else {
      produce externOpaqueTypeNamed(types: rest, name: name)
    },
  }
}

function externStorageTypeNamed(types: List<ExternType>, name: String): Pred {
  return match types {
    [] => No,
    [foreignType, ...rest] => if (foreignType.local == name && foreignType.storage == Yes) {
      produce Yes
    } else {
      produce externStorageTypeNamed(types: rest, name: name)
    },
  }
}

function externRawTypeNamed(types: List<ExternType>, name: String): Pred {
  return match types {
    [] => No,
    [foreignType, ...rest] => if (foreignType.local == name) {
      produce Yes
    } else {
      produce externRawTypeNamed(types: rest, name: name)
    },
  }
}

function checkParamsTypes(params: List<Param>, env: Env, diags: List<Diagnostic>): List<Diagnostic> {
  return match params {
    [] => diags,
    [p, ...rest] => {
      let d1 = checkTypeExpr(ty: p.ty, span: p.span, env: env, diags: diags)
      produce checkParamsTypes(params: rest, env: env, diags: d1)
    },
  }
}

function isLegalKeyTypeName(name: String): Pred {
  return if (name == "Int" || name == "UInt" || name == "String" || name == "Bool"
    || name == "U8" || name == "U16" || name == "U32" || name == "I8" || name == "I16" || name == "I32") { produce Yes } else { produce No }
}

function isKeyedContainer(name: String): Pred {
  return if (name == "uno:dict::Dict" || name == "uno:set::Set") { produce Yes } else { produce No }
}

function keyedModuleKey(): String {
  return "__uno_keyed_module"
}

function bindKeyedModule(module: Module, functions: List<ImportedFunction>, tenv: TypeEnv): TypeEnv {
  let imported = list.fold(over: module.imports, from: No, with: (found: Pred, imp: Import) => match imp {
    ImpPlain(path: path, span: _) | ImpAlias(path: path, name: _, span: _) | ImpNamed(path: path, items: _, span: _) => path == "uno:dict" || path == "uno:set" ? Yes : found,
  })
  let keyed = imported == Yes || list.fold(over: functions, from: No, with: (found: Pred, fn: ImportedFunction) =>
    typeExprMentionsKeyed(te: fn.ret) == Yes ? Yes : list.fold(over: fn.params, from: found, with: (any: Pred, param: LabeledValue<TypeExpr>) => typeExprMentionsKeyed(te: param.value) == Yes ? Yes : any)) == Yes
  return if (keyed) { produce bindTyKnown(tenv: tenv, name: keyedModuleKey(), ty: TBool, known: KBool(value: LitTrue)) } else { produce tenv }
}

function typeExprMentionsKeyed(te: TypeExpr): Pred {
  return match te {
    TENamed(name: name, args: args, linear: _) => if (isKeyedContainer(name: name) == Yes) { produce Yes } else {
      produce list.fold(over: args, from: No, with: (found: Pred, arg: TypeExpr) => found == Yes ? Yes : typeExprMentionsKeyed(te: arg))
    },
    TERecord(fields: fields) => list.fold(over: fields, from: No, with: (found: Pred, field: NamedValue<TypeExpr>) => found == Yes ? Yes : typeExprMentionsKeyed(te: field.value)),
    TEFun(params: params, ret: ret) => list.fold(over: ast.functionTypeParameterTypes(params: params), from: typeExprMentionsKeyed(te: ret), with: (found: Pred, param: TypeExpr) => found == Yes ? Yes : typeExprMentionsKeyed(te: param)),
    _ => No,
  }
}

function keysPossible(tenv: TypeEnv): Pred {
  return match lookupKnown(tenv: tenv, name: keyedModuleKey()) {
    KBool(value: LitTrue) => Yes,
    _ => No,
  }
}

function moduleIdentityKey(): String {
  return "__uno_module_identity"
}

function bindModuleIdentity(identity: String, tenv: TypeEnv): TypeEnv {
  return bindTyKnown(tenv: tenv, name: moduleIdentityKey(), ty: TStr, known: KStr(value: identity))
}

function moduleIdentityOf(tenv: TypeEnv): String {
  return match lookupKnown(tenv: tenv, name: moduleIdentityKey()) {
    KStr(value: identity) => identity,
    _ => "",
  }
}

/// `exempt` admits every parameter: a generic type declaration (checked at each
/// instantiation) and the standard library's own structural-equality implementations.
function genericKeyContextKey(): String {
  return "__uno_generic_key_params"
}

function bindGenericKeyContext(names: List<String>, exempt: Pred, tenv: TypeEnv): TypeEnv {
  return bindTyKnown(
    tenv: tenv,
    name: genericKeyContextKey(),
    ty: TRecord(fields: list.map(over: names, transform: (name: String) => NamedValue(name: name, value: TUnit))),
    known: KBool(value: exempt == Yes ? LitTrue : LitFalse),
  )
}

function genericParamIsKeyed(name: String, tenv: TypeEnv): Pred {
  return match lookupKnown(tenv: tenv, name: genericKeyContextKey()) {
    KBool(value: LitTrue) => Yes,
    _ => match lookupTy(tenv: tenv, name: genericKeyContextKey()) {
      TRecord(fields: fields) => nameInList(names: recordFieldNames(fields: fields), name: name),
      _ => No,
    },
  }
}

/// Their `==` on a type parameter is checked at each use site instead.
function genericEqualityExempt(functionName: String, tenv: TypeEnv): Pred {
  let identity = moduleIdentityOf(tenv: tenv)
  return if (identity == "uno:dict" || identity == "uno:set" || (identity == "uno:list" && functionName == "find") || (identity == "uno:schema" && functionName == "flag")) { produce Yes } else { produce No }
}

function bindSignatureKeyContext(functionName: String, signature: List<Ty>, tenv: TypeEnv): TypeEnv {
  let proven = if (keysPossible(tenv: tenv) == Yes) {
    produce list.fold(over: signature, from: [], with: (names: List<String>, ty: Ty) => provenKeyParams(t: ty, tenv: tenv, acc: names))
  } else {
    produce []
  }
  return bindGenericKeyContext(names: proven, exempt: genericEqualityExempt(functionName: functionName, tenv: tenv), tenv: tenv)
}

function provenKeyParams(t: Ty, tenv: TypeEnv, acc: List<String>): List<String> {
  return match t {
    TApplied(name: name, args: args) => {
      let direct = if (isKeyedContainer(name: name) == Yes) {
        produce match args { [TVar(key), ..._] => list.prepend(item: key, onto: acc), _ => acc }
      } else {
        produce provenWrappedKeyParams(name: name, args: args, index: 0, tenv: tenv, acc: acc)
      }
      produce list.fold(over: args, from: direct, with: (names: List<String>, arg: Ty) => provenKeyParams(t: arg, tenv: tenv, acc: names))
    },
    TOption(item: item) | TList(item: item) => provenKeyParams(t: item, tenv: tenv, acc: acc),
    TResult(ok: ok, err: err) | TAsyncResult(ok: ok, err: err) => provenKeyParams(t: err, tenv: tenv, acc: provenKeyParams(t: ok, tenv: tenv, acc: acc)),
    TRecord(fields: fields) => list.fold(over: fields, from: acc, with: (names: List<String>, field: NamedValue<Ty>) => provenKeyParams(t: field.value, tenv: tenv, acc: names)),
    TFun(params: params, ret: ret) => list.fold(over: params, from: provenKeyParams(t: ret, tenv: tenv, acc: acc), with: (names: List<String>, param: LabeledValue<Ty>) => provenKeyParams(t: param.value, tenv: tenv, acc: names)),
    _ => acc,
  }
}

function provenWrappedKeyParams(name: String, args: List<Ty>, index: Int, tenv: TypeEnv, acc: List<String>): List<String> {
  return match args {
    [] => acc,
    [arg, ...rest] => provenWrappedKeyParams(name: name, args: rest, index: match index + 1 { Ok(next) => next, Err(_) => index }, tenv: tenv, acc: match arg {
      TVar(variable) => if (nominalParamReachesKey(name: name, index: index, tenv: tenv) == Yes) { produce list.prepend(item: variable, onto: acc) } else { produce acc },
      _ => acc,
    }),
  }
}

function keyTyLegal(key: Ty, tenv: TypeEnv): Pred {
  return match key {
    TInt | TBool | TStr | THole | TNever => Yes,
    TVar(name) => if (isSchemeVar(name: name) == Yes) { produce Yes } else { produce genericParamIsKeyed(name: name, tenv: tenv) },
    TNamed(name) => isLegalKeyTypeName(name: name),
    _ => No,
  }
}

function illegalKeyIn(t: Ty, tenv: TypeEnv): Option<Ty> {
  return match t {
    TApplied(name: name, args: args) => match if (isKeyedContainer(name: name) == Yes) {
      produce match args {
        [key, ..._] => if (keyTyLegal(key: key, tenv: tenv) == Yes) { produce None } else { produce Some(key) },
        [] => None,
      }
    } else {
      produce illegalWrappedKey(name: name, args: args, index: 0, tenv: tenv)
    } {
      Some(key) => Some(key),
      None => illegalKeyInTypes(types: args, tenv: tenv),
    },
    TOption(item: item) | TList(item: item) => illegalKeyIn(t: item, tenv: tenv),
    TResult(ok: ok, err: err) | TAsyncResult(ok: ok, err: err) => illegalKeyInTypes(types: [ok, err], tenv: tenv),
    TRecord(fields: fields) => illegalKeyInTypes(types: recordFieldTypes(fields: fields), tenv: tenv),
    TFun(params: params, ret: ret) => illegalKeyInTypes(types: list.prepend(item: ret, onto: parameterTypes(params: params)), tenv: tenv),
    _ => None,
  }
}

function illegalKeyInTypes(types: List<Ty>, tenv: TypeEnv): Option<Ty> {
  return match types {
    [] => None,
    [item, ...rest] => match illegalKeyIn(t: item, tenv: tenv) {
      Some(key) => Some(key),
      None => illegalKeyInTypes(types: rest, tenv: tenv),
    },
  }
}

function illegalWrappedKey(name: String, args: List<Ty>, index: Int, tenv: TypeEnv): Option<Ty> {
  return match args {
    [] => None,
    [arg, ...rest] => if (keyTyLegal(key: arg, tenv: tenv) == No && nominalParamReachesKey(name: name, index: index, tenv: tenv) == Yes) {
      produce Some(arg)
    } else {
      produce illegalWrappedKey(name: name, args: rest, index: match index + 1 { Ok(next) => next, Err(_) => index }, tenv: tenv)
    },
  }
}

type KeyReach = KeyReach(hit: Pred, seen: TypeEnv)

function nominalParamReachesKey(name: String, index: Int, tenv: TypeEnv): Pred {
  return if (nominalParamReach(name: name, index: index, tenv: tenv, seen: emptyIndex()).hit == Yes) { produce Yes } else { produce No }
}

function nominalParamReach(name: String, index: Int, tenv: TypeEnv, seen: TypeEnv): KeyReach {
  let key = "key:" + name + "#" + util.intToString(n: index)
  if (indexHas(index: seen, key: key) == Yes) {
    return KeyReach(hit: No, seen: seen)
  }
  let marked = indexMark(index: seen, key: key)
  return match nominalDeclaration(name: name, tenv: tenv) {
    None => KeyReach(hit: No, seen: marked),
    Some(declared) => match nthType(types: declared.vars, index: index) {
      Some(TVar(variable)) => keyFlowTypes(types: parameterTypes(params: declared.fields), variable: variable, tenv: tenv, seen: marked),
      _ => KeyReach(hit: No, seen: marked),
    },
  }
}

function nthType(types: List<Ty>, index: Int): Option<Ty> {
  return match types {
    [] => None,
    [first, ...rest] => if (index <= 0) { produce Some(first) } else { produce nthType(types: rest, index: match index - 1 { Ok(next) => next, Err(_) => 0 }) },
  }
}

function keyFlowTypes(types: List<Ty>, variable: String, tenv: TypeEnv, seen: TypeEnv): KeyReach {
  return match types {
    [] => KeyReach(hit: No, seen: seen),
    [item, ...rest] => {
      let reached = keyFlow(t: item, variable: variable, tenv: tenv, seen: seen)
      produce if (reached.hit == Yes) { produce reached } else { produce keyFlowTypes(types: rest, variable: variable, tenv: tenv, seen: reached.seen) }
    },
  }
}

function keyFlow(t: Ty, variable: String, tenv: TypeEnv, seen: TypeEnv): KeyReach {
  return match t {
    TApplied(name: name, args: args) => if (isKeyedContainer(name: name) == Yes && match args { [key, ..._] => tyMentionsVar(t: key, variable: variable) == Yes, [] => false }) {
      produce KeyReach(hit: Yes, seen: seen)
    } else {
      let wrapped = if (isKeyedContainer(name: name) == Yes) { produce KeyReach(hit: No, seen: seen) } else { produce keyFlowArguments(name: name, args: args, index: 0, variable: variable, tenv: tenv, seen: seen) }
      produce if (wrapped.hit == Yes) { produce wrapped } else { produce keyFlowTypes(types: args, variable: variable, tenv: tenv, seen: wrapped.seen) }
    },
    TOption(item: item) | TList(item: item) => keyFlow(t: item, variable: variable, tenv: tenv, seen: seen),
    TResult(ok: ok, err: err) | TAsyncResult(ok: ok, err: err) => keyFlowTypes(types: [ok, err], variable: variable, tenv: tenv, seen: seen),
    TRecord(fields: fields) => keyFlowTypes(types: recordFieldTypes(fields: fields), variable: variable, tenv: tenv, seen: seen),
    TFun(params: params, ret: ret) => keyFlowTypes(types: list.prepend(item: ret, onto: parameterTypes(params: params)), variable: variable, tenv: tenv, seen: seen),
    _ => KeyReach(hit: No, seen: seen),
  }
}

function keyFlowArguments(name: String, args: List<Ty>, index: Int, variable: String, tenv: TypeEnv, seen: TypeEnv): KeyReach {
  return match args {
    [] => KeyReach(hit: No, seen: seen),
    [arg, ...rest] => {
      let reached = if (tyMentionsVar(t: arg, variable: variable) == Yes) { produce nominalParamReach(name: name, index: index, tenv: tenv, seen: seen) } else { produce KeyReach(hit: No, seen: seen) }
      produce if (reached.hit == Yes) { produce reached } else { produce keyFlowArguments(name: name, args: rest, index: match index + 1 { Ok(next) => next, Err(_) => index }, variable: variable, tenv: tenv, seen: reached.seen) }
    },
  }
}

function tyMentionsVar(t: Ty, variable: String): Pred {
  return match t {
    TVar(name) => name == variable ? Yes : No,
    TApplied(name: _, args: args) => typesMentionVar(types: args, variable: variable),
    TOption(item: item) | TList(item: item) => tyMentionsVar(t: item, variable: variable),
    TResult(ok: ok, err: err) | TAsyncResult(ok: ok, err: err) => typesMentionVar(types: [ok, err], variable: variable),
    TRecord(fields: fields) => typesMentionVar(types: recordFieldTypes(fields: fields), variable: variable),
    TFun(params: params, ret: ret) => typesMentionVar(types: list.prepend(item: ret, onto: parameterTypes(params: params)), variable: variable),
    _ => No,
  }
}

function typesMentionVar(types: List<Ty>, variable: String): Pred {
  return match types {
    [] => No,
    [item, ...rest] => tyMentionsVar(t: item, variable: variable) == Yes ? Yes : typesMentionVar(types: rest, variable: variable),
  }
}

function illegalKeyDiagnostic(shown: String, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return list.append(
    item: diag.errorHint(
      code: "E0811",
      span: span,
      message: "Dict/Set key type must be Int, UInt, String, Bool, or a fixed-width integer, found `" + shown + "`",
      hint: if (shown == "Float") {
        produce "Float keys are rejected because NaN would poison lookup; key by a scalar identity instead"
      } else {
        produce "Dict and Set keys must be Int, UInt, String, Bool, or fixed-width integers; key by a scalar identity instead (a generic key must already be a Dict/Set key in the function's signature)"
      },
    ),
    onto: diags,
  )
}

function checkKeyTypes(ty: Ty, span: Span, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  if (keysPossible(tenv: tenv) == No) {
    return diags
  }
  return match illegalKeyIn(t: ty, tenv: tenv) {
    None => diags,
    Some(key) => illegalKeyDiagnostic(shown: typeDisplay(t: key), span: span, diags: diags),
  }
}

/// An illegal key an argument already carries was reported where that argument was produced.
function checkInstantiatedKeys(raw: Ty, instantiated: Ty, vals: List<LabeledValue<Expr>>, tenv: TypeEnv, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  if (keysPossible(tenv: tenv) == No || tyHasSchemeVar(ty: raw) == No) {
    return diags
  }
  return match illegalKeyIn(t: instantiated, tenv: tenv) {
    None => diags,
    Some(key) => if (list.fold(over: vals, from: No, with: (carried: Pred, value: LabeledValue<Expr>) => match illegalKeyIn(t: synthExpr(e: value.value, tenv: tenv), tenv: tenv) { Some(_) => Yes, None => carried }) == Yes) {
      produce diags
    } else {
      produce illegalKeyDiagnostic(shown: typeDisplay(t: key), span: span, diags: diags)
    },
  }
}

function checkTypeExpr(
  ty: TypeExpr,
  span: Span,
  env: Env,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match ty {
    TEHole => list.append(item: diag.errorHint(code: "E0311", span: span, message: "declaration requires an explicit complete type", hint: "annotate the declaration; unresolved types cannot replace its interface"), onto: diags),
    TEVoid => diags,
    TERecord(fields: fields) => checkTypeArgs(
      args: list.map(over: fields, transform: (field: NamedValue<TypeExpr>) => field.value),
      span: span,
      env: env,
      diags: list.append(
        item: diag.errorHint(
          code: "E0632",
          span: span,
          message: "a record here needs a name",
          hint: "anonymous records are values only; declare a named shape type",
        ),
        onto: diags,
      ),
    ),
    TENamed(name: name, args: args, linear: _) => {
      let arity = findTypeArity(name: name, entries: env.typeArities)
      let closed = if (arity == Some(TypeParameter)) {
        produce match args {
          [] => diags,
          _ => list.append(item: diag.error(code: "E0311", span: span, message: "type parameter `" + name + "` does not take type arguments"), onto: diags),
        }
      } else if (name == "Never") {
        // §3.1: `Never` is written only as a diverging function's return type (`checkReturnTypeExpr`).
        produce list.append(item: diag.errorHint(code: "E0311", span: span, message: "`Never` cannot be named in this type annotation", hint: "`Never` is only valid as the return type of a function that does not return"), onto: diags)
      } else if (arity == None && (isScalarTypeName(name: name) == Yes || name == "ArithError" || name == "Utf8Error") && listLength(items: args) > 0) {
        produce list.append(item: diag.errorHint(code: "E0311", span: span, message: "built-in type `" + name + "` does not take type arguments", hint: "write `" + name + "` without `<...>`"), onto: diags)
      } else if (completeTypeExprs(types: args) == Yes && typeHasHole(ty: teToTy(te: ty)) == Yes) {
        produce list.append(item: diag.errorHint(code: "E0311", span: span, message: "type `" + name + "` requires complete type arguments", hint: "declare every aggregate type argument; the annotation must not produce an unresolved type"), onto: diags)
      } else {
        produce match arity {
          Some(NominalArity(count)) => if (count == listLength(items: args)) {
            produce diags
          } else {
            produce list.append(item: diag.errorHint(code: "E0311", span: span, message: "type `" + name + "` expects " + util.intToString(n: count) + " type argument(s), found " + util.intToString(n: listLength(items: args)), hint: "write exactly the type parameters declared by `" + name + "`"), onto: diags)
          },
          _ => diags,
        }
      }
      // Built-in type names always ok; user types should be bound.
      let d1 = if (arity != None || isBuiltinType(name: name) == Yes) {
        produce closed
      } else if (isBound(name: name, env: env) == Yes) {
        produce closed
      } else {
        produce list.append(
          item: diag.error(
            code: "E0300",
            span: span,
            message: "unbound type `" + name + "`",
          ),
          onto: closed,
        )
      }
      produce checkTypeArgs(args: args, span: span, env: env, diags: d1)
    },
    TEFun(params: params, ret: ret) => {
      let d1 = checkTypeArgs(args: ast.functionTypeParameterTypes(params: params), span: span, env: env, diags: diags)
      produce checkTypeExpr(ty: ret, span: span, env: env, diags: d1)
    },
  }
}

function checkReturnTypeExpr(
  ty: TypeExpr,
  span: Span,
  env: Env,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match ty {
    TENamed(name: "Never", args: [], linear: Unrestricted) => diags,
    _ => checkTypeExpr(ty: ty, span: span, env: env, diags: diags),
  }
}

function isScalarTypeName(name: String): Pred {
  return match name {
    "Int" | "UInt" | "Float" | "Bool" | "String" | "U8" | "U16" | "U32" | "I8" | "I16" | "I32" | "Void" => Yes,
    _ => No,
  }
}

function diagnosticCount(items: List<Diagnostic>): Int {
  return match items {
    [] => 0,
    [_, ...rest] => match diagnosticCount(items: rest) + 1 { Ok(n) => n, Err(_) => 0 },
  }
}

function listLength(items: List<TypeExpr>): Int {
  return match list.length(of: items) { Ok(n) => n, Err(_) => 0 }
}

function findTypeArity(name: String, entries: List<NamedValue<TypeArity>>): Option<TypeArity> {
  return match entries {
    [] => None,
    [entry, ...rest] => if (entry.name == name) {
      produce Some(entry.value)
    } else {
      produce findTypeArity(name: name, entries: rest)
    },
  }
}

function bindImportedTypeArities(imports: List<Import>, functions: List<ImportedFunction>, env: Env): Env {
  return match imports {
    [] => env,
    [imp, ...rest] => bindImportedTypeArities(imports: rest, functions: functions, env: match imp {
      ImpNamed(path: path, items: items, span: _) => {
        let alias = nameRoles.protocolModuleAlias(importPath: path)
        produce list.fold(over: items, from: env, with: (environment: Env, item: ImportItem) => match importedConstructorTypeNamed(functions: functions, alias: alias, name: item.name) {
          Some(TApplied(name: _, args: args)) => bindTypeArity(name: item.name, arity: NominalArity(match list.length(of: args) { Ok(n) => n, Err(_) => 0 }), env: environment),
          Some(TNamed(_)) => bindTypeArity(name: item.name, arity: NominalArity(0), env: environment),
          _ => environment,
        })
      },
      _ => env,
    }),
  }
}

function checkTypeArgs(
  args: List<TypeExpr>,
  span: Span,
  env: Env,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match args {
    [] => diags,
    [a, ...rest] => checkTypeArgs(
      args: rest,
      span: span,
      env: env,
      diags: checkTypeExpr(ty: a, span: span, env: env, diags: diags),
    ),
  }
}

function recordRestError(span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return list.append(
    item: diag.errorHint(
      code: "E0632",
      span: span,
      message: "a record here needs a name",
      hint: "anonymous records are values only; declare a named shape type",
    ),
    onto: diags,
  )
}

function containsAnonymousRecord(t: Ty): Pred {
  return match t {
    TRecord(fields: _) => Yes,
    TOption(item: item) => containsAnonymousRecord(t: item),
    TResult(ok: ok, err: err) => if (containsAnonymousRecord(t: ok) == Yes) {
      produce Yes
    } else {
      produce containsAnonymousRecord(t: err)
    },
    TAsyncResult(ok: ok, err: err) => if (containsAnonymousRecord(t: ok) == Yes) {
      produce Yes
    } else {
      produce containsAnonymousRecord(t: err)
    },
    TList(item: item) => containsAnonymousRecord(t: item),
    TFun(params: params, ret: ret) => if (
      typeListContainsAnonymousRecord(types: parameterTypes(params: params)) == Yes
    ) {
      produce Yes
    } else {
      produce containsAnonymousRecord(t: ret)
    },
    _ => No,
  }
}

function typeListContainsAnonymousRecord(types: List<Ty>): Pred {
  return match types {
    [] => No,
    [t, ...rest] => if (containsAnonymousRecord(t: t) == Yes) {
      produce Yes
    } else {
      produce typeListContainsAnonymousRecord(types: rest)
    },
  }
}

function literalStorageRecords(types: List<Ty>, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return if (typeListContainsAnonymousRecord(types: types) == Yes) {
    produce recordRestError(span: span, diags: diags)
  } else { produce diags }
}

function storageHoldsAnonymousRecord(t: Ty): Pred {
  return match t {
    TList(item: item) => containsAnonymousRecord(t: item),
    TOption(item: item) => storageHoldsAnonymousRecord(t: item),
    TResult(ok: ok, err: err) => if (storageHoldsAnonymousRecord(t: ok) == Yes) {
      produce Yes
    } else {
      produce storageHoldsAnonymousRecord(t: err)
    },
    TAsyncResult(ok: ok, err: err) => if (storageHoldsAnonymousRecord(t: ok) == Yes) {
      produce Yes
    } else {
      produce storageHoldsAnonymousRecord(t: err)
    },
    _ => No,
  }
}

export function isBuiltinTypeName(name: String): Pred {
  return if (name == "Int" || name == "UInt" || name == "Float" || name == "Bool"
    || name == "String" || name == "Never"
    || name == "U8" || name == "U16" || name == "U32" || name == "I8"
    || name == "I16" || name == "I32" || name == "List" || name == "Option"
    || name == "Result" || name == "AsyncResult"
    || name == "Void") { produce Yes } else { produce No }
}

function isBuiltinType(name: String): Pred {
  if (isBuiltinTypeName(name: name) == Yes || name == "ArithError" || name == "Utf8Error") {
    return Yes
  } else {
    return No
  }
}

/// Argument labels are attached to their values; named labels must be unique.
function checkCallLabels(vals: List<LabeledValue<Expr>>, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return checkDupLabels(arguments: vals, seen: [], span: span, diags: diags)
}


/// Dict syntax admits only String and Int literal keys (enforced by the
/// parser), so duplicate identity is decidable at check time. Rejecting here
/// preserves `dict.from`'s no-duplicates invariant without a literal-specific
/// native constructor.
function checkDictLiteralKeys(
  keys: List<Expr>,
  seen: List<Expr>,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match keys {
    [] => diags,
    [key, ...rest] => {
      let duplicate = dictLiteralKeySeen(key: key, seen: seen)
      let next = if (duplicate == Yes) {
        produce list.append(
          item: diag.error(
            code: "E0401",
            span: exprSpan(e: key),
            message: "duplicate dictionary key literal `" + dictLiteralKeyDisplay(key: key) + "`",
          ),
          onto: diags,
        )
      } else {
        produce diags
      }
      produce checkDictLiteralKeys(
        keys: rest,
        seen: list.prepend(item: key, onto: seen),
        diags: next,
      )
    },
  }
}

function dictLiteralKeySeen(key: Expr, seen: List<Expr>): Pred {
  return match seen {
    [] => No,
    [prior, ...rest] => if (dictLiteralKeysEqual(left: key, right: prior) == Yes) {
      produce Yes
    } else {
      produce dictLiteralKeySeen(key: key, seen: rest)
    },
  }
}

function dictLiteralKeysEqual(left: Expr, right: Expr): Pred {
  return match left {
    EStr(value: leftValue, span: _) => match right {
      EStr(value: rightValue, span: _) => if (leftValue == rightValue) {
        produce Yes
      } else {
        produce No
      },
      _ => No,
    },
    EInt(value: leftValue, span: _) => match right {
      EInt(value: rightValue, span: _) => if (leftValue == rightValue) {
        produce Yes
      } else {
        produce No
      },
      _ => No,
    },
    _ => No,
  }
}

function dictLiteralKeyDisplay(key: Expr): String {
  return match key {
    EStr(value: value, span: _) => value,
    EInt(value: value, span: _) => util.intToString(n: value),
    _ => "?",
  }
}

function checkDupLabels(arguments: List<LabeledValue<Expr>>, seen: List<String>, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match arguments {
    [] => diags,
    [argument, ...rest] => match argument.label {
      None => checkDupLabels(arguments: rest, seen: seen, span: span, diags: diags),
      Some(label) => if (nameInEnv(name: label, names: seen) == Yes) {
        produce checkDupLabels(arguments: rest, seen: seen, span: span, diags: list.append(item: diag.error(code: "E0714", span: span, message: "duplicate argument label `" + label + "`"), onto: diags))
      } else { produce checkDupLabels(arguments: rest, seen: list.prepend(item: label, onto: seen), span: span, diags: diags) },
    },
  }
}


function checkDupRecordFields(fields: List<NamedValue<Expr>>, seen: List<String>, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match fields {
    [] => diags,
    [field, ...rest] => if (nameInEnv(name: field.name, names: seen) == Yes) {
      produce checkDupRecordFields(fields: rest, seen: seen, span: span, diags: list.append(item: diag.error(code: "E0301", span: span, message: "duplicate record field `" + field.name + "`"), onto: diags))
    } else {
      produce checkDupRecordFields(fields: rest, seen: list.prepend(item: field.name, onto: seen), span: span, diags: diags)
    },
  }
}

function nameInEnv(name: String, names: List<String>): Pred {
  return match names {
    [] => No,
    [n, ...rest] => if (n == name) {
      produce Yes
    } else {
      produce nameInEnv(name: name, names: rest)
    },
  }
}

function checkCallType(callee: Expr, vals: List<LabeledValue<Expr>>, env: Env, tenv: TypeEnv, expected: Ty, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  let raw = synthRawCallCallee(callee: callee, vals: vals, tenv: tenv)
  let instance = instantiateCallWithLeaves(fnTy: raw, vals: vals, expected: expected, wantLeaves: Yes, span: exprSpan(e: callee), tenv: tenv)
  return match instance.ty {
    TFun(params: expectedParams, ret: expectedRet) => {
      // R-CALL-LABELS: every written call of a function value is labeled.
      // A value whose function type declares no labels cannot be called
      // until its type names them. Payload constructors and the
      // `schema.shape` intrinsic (§17) stay positional.
      let hasArguments = match vals { [] => false, _ => true }
      let labeled = if (hasArguments && parameterHasPositional(params: expectedParams) == Yes && calleePositionalByDesign(callee: callee, tenv: tenv) == No) {
        produce list.append(item: diag.errorHint(
          code: "E0711",
          span: exprSpan(e: callee),
          message: "function value of type `" + typeDisplay(t: TFun(params: expectedParams, ret: expectedRet)) + "` has no parameter labels to call it with",
          hint: "name the parameters in its type, for example `(item: T) => U`; every call of a function value is labeled",
        ), onto: diags)
      } else {
        produce diags
      }
      let extraChecked = checkExtraCallLabels(expectedParams: expectedParams, vals: vals, span: span, diags: labeled)
      let missingChecked = checkMissingCallLabels(expectedParams: expectedParams, vals: vals, span: span, diags: extraChecked)
      let argsChecked = checkCallArgsAgainst(expectedParams: expectedParams, vals: vals, env: env, tenv: tenv, span: span, diags: missingChecked)
      let keysChecked = checkInstantiatedKeys(raw: raw, instantiated: TFun(params: expectedParams, ret: expectedRet), vals: vals, tenv: tenv, span: span, diags: argsChecked)
      let genericChecked = instance.leaves == Yes ? leavesFunctionHoleDiagnostic(span: exprSpan(e: callee), diags: keysChecked) : keysChecked
      produce checkTrustedEquality(callee: callee, params: expectedParams, tenv: tenv, span: span, diags: genericChecked)
    },
    calleeTy => if (vals == [] && nullaryConstructorCall(callee: callee, tenv: tenv) == Yes) {
      produce diags
    } else {
      produce checkCollectionValues(items: argumentValues(args: vals), env: env, tenv: tenv, expected: THole, diags: notCallable(callee: callee, ty: calleeTy, diags: diags))
    },
  }
}

/// Unknown is harmless in a plain position (`None`, `[]`), but inside a function type
/// it is a real parameter or result: `let f = makeId(flag: true); let n: Int = f(x: "s")`
/// would pass any value through (§3.6).
function checkCallLeavesFunctionHole(fnTy: Ty, subject: Option<Ty>, vals: List<LabeledValue<Expr>>, expected: Ty, span: Span, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  return callLeavesUnconstrainedFunction(fnTy: fnTy, subject: subject, vals: vals, expected: expected, span: span, tenv: tenv) == Yes ? leavesFunctionHoleDiagnostic(span: span, diags: diags) : diags
}

function leavesFunctionHoleDiagnostic(span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return list.append(item: diag.errorHint(
    code: "E0311",
    span: span,
    message: "this call leaves a type parameter unconstrained in a function or linear type",
    hint: "annotate the result with a concrete type, for example `let =pair: =ChannelPair<String> = ...` or `let f: (x: Int) => Int = ...`, or pass arguments that fix the type parameter",
  ), onto: diags)
}

function callLeavesUnconstrainedFunction(fnTy: Ty, subject: Option<Ty>, vals: List<LabeledValue<Expr>>, expected: Ty, span: Span, tenv: TypeEnv): Pred {
  if (tyHasSchemeVar(ty: fnTy) == No) {
    return No
  }
  let scope = callTypeScope(span: span, tenv: tenv)
  return match freshenTy(ty: fnTy, scope: scope, holes: KeepHoles, path: "") {
    TFun(params: params, ret: ret) => if (tyHasSchemeVar(ty: ret) == No) {
      produce No
    } else {
      let inferred = solveCallBindings(params: params, subject: subject, vals: vals, tenv: tenv, scope: scope)
      let contextual = unifyTy(a: ret, b: freshenTy(ty: expected, scope: scope + "expected:", holes: KeepHoles, path: ""), state: UnifyState(bindings: inferred, ok: Yes))
      produce unconstrainedInFunction(ty: ret, bindings: contextual.ok == Yes ? contextual.bindings : inferred, owner: schemeVarName(name: scope), inFunction: No, tenv: tenv, visited: [])
    },
    _ => No,
  }
}

function solveCallBindings(params: List<LabeledValue<Ty>>, subject: Option<Ty>, vals: List<LabeledValue<Expr>>, tenv: TypeEnv, scope: String): List<GenericBinding> {
  return match subject {
    None => inferCallTypes(params: params, vals: vals, used: [], tenv: tenv, bindings: [], scope: scope),
    Some(subjectTy) => match params {
      [] => [],
      [first, ...remaining] => inferCallTypes(params: remaining, vals: vals, used: [], tenv: tenv, bindings: inferTypeVariables(pattern: first.value, actual: subjectTy, bindings: [], scope: scope + "subject:"), scope: scope),
    },
  }
}

function linearNamesInEnv(tenv: TypeEnv): LinearNames {
  return match lookupTy(tenv: tenv, name: "__uno_linear_scheme_context") {
    TRecord(fields: fields) => LinearNames(names: recordFieldNames(fields: fields)),
    _ => LinearNames(names: []),
  }
}

function typeIsLinearInEnv(name: String, tenv: TypeEnv): Pred {
  let linearNames = linearNamesInEnv(tenv: tenv)
  return linearNamesHas(names: linearNames, name: name) == Yes
    || linearNamesHas(names: linearNames, name: nominalSourceName(name: name)) == Yes
    ? Yes : No
}

function tysMentionVar(types: List<Ty>, wanted: String): Pred {
  return list.fold(over: types, from: No, with: (found: Pred, ty: Ty) =>
    found == Yes ? Yes : tyMentionsVar(t: ty, variable: wanted))
}

function phantomArgsHoldUnconstrained(
  formals: List<Ty>,
  args: List<Ty>,
  fields: List<Ty>,
  bindings: List<GenericBinding>,
  owner: String,
  tenv: TypeEnv,
  visited: List<String>,
): Pred {
  return match formals {
    [] => No,
    [formal, ...restFormals] => match args {
      [] => No,
      [arg, ...restArgs] => {
        let isPhantom = match formal {
          TVar(name) => tysMentionVar(types: fields, wanted: name) == No,
          _ => false,
        }
        produce if (isPhantom && unconstrainedInFunction(ty: arg, bindings: bindings, owner: owner, inFunction: Yes, tenv: tenv, visited: visited) == Yes) {
          produce Yes
        } else {
          produce phantomArgsHoldUnconstrained(formals: restFormals, args: restArgs, fields: fields, bindings: bindings, owner: owner, tenv: tenv, visited: visited)
        }
      },
    },
  }
}

function unconstrainedInFunction(ty: Ty, bindings: List<GenericBinding>, owner: String, inFunction: Pred, tenv: TypeEnv, visited: List<String>): Pred {
  return match ty {
    THole => if (inFunction == Yes) { produce Yes } else { produce No },
    TVar(name) => if (isSchemeVar(name: name) == Yes) {
      produce match lookupGenericBinding(name: name, bindings: bindings) {
        Some(found) => unconstrainedInFunction(ty: found, bindings: bindings, owner: owner, inFunction: inFunction, tenv: tenv, visited: visited),
        None => if (inFunction == Yes && util.startsWith(s: name, prefix: owner) == Yes) { produce Yes } else { produce No },
      }
    } else {
      produce No
    },
    TApplied(name: name, args: args) => if (anyUnconstrainedInFunction(types: args, bindings: bindings, owner: owner, inFunction: inFunction, tenv: tenv, visited: visited) == Yes) {
      produce Yes
    } else if (inFunction == Yes || nameInList(names: visited, name: name) == Yes || anyUnconstrainedInFunction(types: args, bindings: bindings, owner: owner, inFunction: Yes, tenv: tenv, visited: visited) == No) {
      produce No
    } else {
      produce appliedFieldsHoldUnconstrained(name: name, args: args, bindings: bindings, owner: owner, tenv: tenv, visited: list.prepend(item: name, onto: visited))
    },
    TOption(item: item) | TList(item: item) => unconstrainedInFunction(ty: item, bindings: bindings, owner: owner, inFunction: inFunction, tenv: tenv, visited: visited),
    TResult(ok: ok, err: err) | TAsyncResult(ok: ok, err: err) => anyUnconstrainedInFunction(types: [ok, err], bindings: bindings, owner: owner, inFunction: inFunction, tenv: tenv, visited: visited),
    TRecord(fields: fields) => anyUnconstrainedInFunction(types: recordFieldTypes(fields: fields), bindings: bindings, owner: owner, inFunction: inFunction, tenv: tenv, visited: visited),
    TFun(params: params, ret: ret) => if (anyUnconstrainedInFunction(types: parameterTypes(params: params), bindings: bindings, owner: owner, inFunction: Yes, tenv: tenv, visited: visited) == Yes) {
      produce Yes
    } else {
      produce unconstrainedInFunction(ty: ret, bindings: bindings, owner: owner, inFunction: inFunction, tenv: tenv, visited: visited)
    },
    _ => No,
  }
}

function anyUnconstrainedInFunction(types: List<Ty>, bindings: List<GenericBinding>, owner: String, inFunction: Pred, tenv: TypeEnv, visited: List<String>): Pred {
  return list.fold(over: types, from: No, with: (found: Pred, ty: Ty) =>
    if (found == Yes) { produce Yes } else { produce unconstrainedInFunction(ty: ty, bindings: bindings, owner: owner, inFunction: inFunction, tenv: tenv, visited: visited) })
}

function appliedFieldsHoldUnconstrained(name: String, args: List<Ty>, bindings: List<GenericBinding>, owner: String, tenv: TypeEnv, visited: List<String>): Pred {
  return match lookupTy(tenv: tenv, name: nominalFieldsKey(typeName: name)) {
    TFun(params: params, ret: TApplied(name: _, args: formals)) => {
      let fieldTys = parameterTypes(params: params)
      let scope = "nom:" + name + ":"
      let schemeFormals = list.map(over: formals, transform: (ty: Ty) => freshenTy(ty: generalizeTy(ty: ty), scope: scope, holes: KeepHoles, path: ""))
      let schemeFields = list.map(over: fieldTys, transform: (ty: Ty) => freshenTy(ty: generalizeTy(ty: ty), scope: scope, holes: KeepHoles, path: ""))
      produce if (phantomArgsHoldUnconstrained(formals: formals, args: args, fields: fieldTys, bindings: bindings, owner: owner, tenv: tenv, visited: visited) == Yes) {
        produce Yes
      } else {
        produce anyUnconstrainedInFunction(types: schemeFields, bindings: bindNominalArguments(formals: schemeFormals, args: args, onto: bindings), owner: owner, inFunction: No, tenv: tenv, visited: visited)
      }
    },
    _ => match lookupTy(tenv: tenv, name: typeCtorSetName(typeName: name)) {
      TRecord(fields: constructors) => list.fold(over: constructors, from: No, with: (found: Pred, constructor: NamedValue<Ty>) =>
        if (found == Yes) { produce Yes } else { produce constructorHoldsUnconstrained(ctorTy: lookupTy(tenv: tenv, name: constructor.name), args: args, bindings: bindings, owner: owner, tenv: tenv, visited: visited) }),
      _ => typeIsLinearInEnv(name: name, tenv: tenv) == Yes
        ? anyUnconstrainedInFunction(types: args, bindings: bindings, owner: owner, inFunction: Yes, tenv: tenv, visited: visited)
        : No,
    },
  }
}

function constructorHoldsUnconstrained(ctorTy: Ty, args: List<Ty>, bindings: List<GenericBinding>, owner: String, tenv: TypeEnv, visited: List<String>): Pred {
  return match ctorTy {
    TFun(params: params, ret: TApplied(name: _, args: formals)) => anyUnconstrainedInFunction(types: parameterTypes(params: params), bindings: bindNominalArguments(formals: formals, args: args, onto: bindings), owner: owner, inFunction: No, tenv: tenv, visited: visited),
    _ => No,
  }
}

function bindNominalArguments(formals: List<Ty>, args: List<Ty>, onto: List<GenericBinding>): List<GenericBinding> {
  return match formals {
    [] => onto,
    [formal, ...restFormals] => match args {
      [] => onto,
      [arg, ...restArgs] => match formal {
        TVar(name) if tyMentionsVar(t: arg, variable: name) == No => bindNominalArguments(formals: restFormals, args: restArgs, onto: list.prepend(item: GenericBinding(name: name, ty: arg), onto: onto)),
        _ => bindNominalArguments(formals: restFormals, args: restArgs, onto: onto),
      },
    },
  }
}

function notCallable(callee: Expr, ty: Ty, diags: List<Diagnostic>): List<Diagnostic> {
  return match ty {
    // A missing binding or bad receiver has already been diagnosed.
    THole | TNever => diags,
    _ => list.append(item: diag.errorHint(
      code: "E0401",
      span: exprSpan(e: callee),
      message: "cannot call a value of type `" + tyName(t: ty) + "`",
      hint: "a local binding shadows any same-file function of the same name; rename the binding or the function",
    ), onto: diags),
  }
}


function isSchemaCompilerHookCall(callee: Expr, tenv: TypeEnv): Pred {
  return match callee {
    EField(base: EVar(name: moduleName, span: _), name: member, span: _) => match lookupTy(
      tenv: tenv,
      name: moduleName,
    ) {
      TModule(path: "uno:schema") => util.startsWith(
        s: member,
        prefix: "compilerShape",
      ),
      _ => No,
    },
    _ => No,
  }
}

function checkSchemaShapePipe(stage: Expr, subject: Expr, expected: Ty, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  return match stage {
    ECall(callee: callee, args: vals, span: span) => checkSchemaShapeCall(callee: callee, vals: list.prepend(item: LabeledValue(label: None, value: subject), onto: vals), expected: expected, tenv: tenv, span: span, diags: diags),
    _ => checkSchemaShapeCall(callee: stage, vals: [LabeledValue(label: None, value: subject)], expected: expected, tenv: tenv, span: exprSpan(e: stage), diags: diags),
  }
}

/// `schema.shape` is the narrow contextual bridge between a heterogeneous
/// record of schemas and an existing nominal Uno shape. Ordinary generics
/// cannot express that field-wise relationship, so prove it here while all
/// source labels and the annotated `Schema<T>` are still available.
function checkSchemaShapeCall(
  callee: Expr,
  vals: List<LabeledValue<Expr>>,
  expected: Ty,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  if (isModuleMember(
    callee: callee,
    modulePath: "uno:schema",
    member: "shape",
    tenv: tenv,
  ) == No) {
    return diags
  } else {
    let target = schemaItemType(schema: expected)
    if (target == THole) {
      return list.append(
        item: diag.errorHint(
          code: "E0860",
          span: span,
          message: "schema.shape needs an explicit Schema<T> binding annotation",
          hint: "write `let value: Schema<YourType> = schema.shape({...})`",
        ),
        onto: diags,
      )
    } else {
      let shape = match schemaShapeConstructor(ty: target, tenv: tenv) {
        Some(_) => nominalShapeSchema(ty: target, tenv: tenv),
        None => THole,
      }
      return match shape {
        TRecord(fields: wantedFields) => match firstValue(values: vals) {
          Some(fieldsValue) => match fieldsValue {
            ERecord(fields: actualValues, span: _) => {
              let checked = checkSchemaShapeFields(wantedFields: wantedFields, actualFields: actualValues, tenv: tenv, span: span, diags: diags)
              produce checkSchemaShapeUnknownFields(
                actualFields: actualValues,
                wantedFields: wantedFields,
                span: span,
                diags: checked,
              )
            },
            _ => list.append(
              item: diag.error(
                code: "E0861",
                span: span,
                message: "schema.shape fields must be a record literal",
              ),
              onto: diags,
            ),
          },
          None => diags,
        },
        _ => list.append(
          item: diag.errorHint(
            code: "E0861",
            span: span,
            message: "schema.shape target must be a single-constructor shape whose constructor is accessible",
            hint: "import an all-public shape's constructor by name, or define and export the schema in the type's module",
          ),
          onto: diags,
        ),
      }
    }
  }
}

function isModuleMember(
  callee: Expr,
  modulePath: String,
  member: String,
  tenv: TypeEnv,
): Pred {
  return match callee {
    EField(base: EVar(name: moduleName, span: _), name: found, span: _) => if (found == member) {
      produce match lookupTy(tenv: tenv, name: moduleName) {
        TModule(path: path) => if (path == modulePath) { produce Yes } else { produce No },
        _ => No,
      }
    } else {
      produce No
    },
    _ => No,
  }
}

function nominalShapeSchema(ty: Ty, tenv: TypeEnv): Ty {
  let schema = match ty {
    TNamed(name) | TApplied(name: name, args: _) => lookupTy(tenv: tenv, name: typeSchemaName(typeName: name)),
    _ => THole,
  }
  return match schema {
    TFun(params: parameters, ret: nominal) => TRecord(fields: list.map(over: specializeConstructorParameters(parameters: parameters, nominal: nominal, actual: ty), transform: (parameter: LabeledValue<Ty>) => NamedValue(name: match parameter.label { Some(name) => name, None => panic("nominal shape constructor field must have a name") }, value: parameter.value))),
    _ => schema,
  }
}

function schemaShapeConstructor(ty: Ty, tenv: TypeEnv): Option<String> {
  return match ty {
    TNamed(name) | TApplied(name: name, args: _) => match lookupKnown(tenv: tenv, name: typeSchemaName(typeName: name)) {
      KStr(value: constructor) => Some(constructor),
      _ => None,
    },
    _ => None,
  }
}

function specializeConstructorParameters(parameters: List<LabeledValue<Ty>>, nominal: Ty, actual: Ty): List<LabeledValue<Ty>> {
  let scope = "shape:"
  let inferred = inferTypeVariables(pattern: freshenTy(ty: nominal, scope: scope, holes: KeepHoles, path: ""), actual: actual, bindings: [], scope: scope + "actual:")
  return list.map(over: parameters, transform: (parameter: LabeledValue<Ty>) => LabeledValue(label: parameter.label, value: closeScheme(ty: freshenTy(ty: parameter.value, scope: scope, holes: KeepHoles, path: ""), bindings: inferred, scope: scope)))
}

function checkSchemaShapeFields(wantedFields: List<NamedValue<Ty>>, actualFields: List<NamedValue<Expr>>, tenv: TypeEnv, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match wantedFields {
    [] => diags,
    [field, ...rest] => {
      let checked = match findRecordValue(wanted: field.name, fields: actualFields) {
        None => list.append(item: diag.error(code: "E0862", span: span, message: "schema.shape is missing field `" + field.name + "`"), onto: diags),
        Some(value) => {
          let actualType = fieldItemType(field: synthExpr(e: value, tenv: tenv))
          produce if (actualType == THole) {
            produce list.append(item: diag.error(code: "E0863", span: exprSpan(e: value), message: "field `" + field.name + "` does not have a known Field<T> type"), onto: diags)
          } else if (tyEq(a: field.value, b: actualType) == Yes) { produce diags } else {
            produce list.append(item: diag.error(code: "E0863", span: exprSpan(e: value), message: "descriptor for field `" + field.name + "` produces `" + tyName(t: actualType) + "`, expected `" + tyName(t: field.value) + "`"), onto: diags)
          }
        },
      }
      produce checkSchemaShapeFields(wantedFields: rest, actualFields: actualFields, tenv: tenv, span: span, diags: checked)
    },
  }
}


function checkSchemaShapeUnknownFields(actualFields: List<NamedValue<Expr>>, wantedFields: List<NamedValue<Ty>>, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match actualFields {
    [] => diags,
    [field, ...rest] => checkSchemaShapeUnknownFields(actualFields: rest, wantedFields: wantedFields, span: span, diags: nameInList(names: recordFieldNames(fields: wantedFields), name: field.name) == Yes ? diags : list.append(item: diag.error(code: "E0864", span: span, message: "schema.shape has unknown field `" + field.name + "`"), onto: diags)),
  }
}


function findRecordValue(wanted: String, fields: List<NamedValue<Expr>>): Option<Expr> {
  return match fields { [] => None, [field, ...rest] => field.name == wanted ? Some(field.value) : findRecordValue(wanted: wanted, fields: rest) }
}


function firstValue(values: List<LabeledValue<Expr>>): Option<Expr> {
  return match values { [] => None, [argument, ..._] => Some(argument.value) }
}


function checkExtraCallLabels(expectedParams: List<LabeledValue<Ty>>, vals: List<LabeledValue<Expr>>, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  let expectedCount = match list.length(of: expectedParams) { Ok(count) => count, Err(_) => panic("call protocol arity overflow") }
  let actualCount = match list.length(of: vals) { Ok(count) => count, Err(_) => panic("call arguments count overflow") }
  let arityChecked = actualCount > expectedCount ? list.append(item: diag.error(code: "E0713", span: span, message: "too many arguments in call"), onto: diags) : diags
  return checkWrittenCallLabels(expectedParams: expectedParams, vals: vals, positional: parameterHasPositional(params: expectedParams), span: span, diags: arityChecked)
}

/// An unlabeled function annotation (`(Int) => Int`) takes its call labels
/// from the lambda or declared function it binds; labeled annotations keep
/// their own labels (a lambda may name its parameters differently).
function functionLabelsFromValue(annotated: Ty, value: Ty): Ty {
  return match annotated {
    TFun(params: params, ret: ret) => if (parameterHasPositional(params: params) == No) { produce annotated } else {
      produce match value {
        TFun(params: valueParams, ret: _) => match zipValueLabels(annotated: params, value: valueParams, acc: []) {
          Some(labeled) => TFun(params: labeled, ret: ret),
          None => annotated,
        },
        _ => annotated,
      }
    },
    _ => annotated,
  }
}

function zipValueLabels(annotated: List<LabeledValue<Ty>>, value: List<LabeledValue<Ty>>, acc: List<LabeledValue<Ty>>): Option<List<LabeledValue<Ty>>> {
  return match annotated {
    [] => match value { [] => Some(list.reverse(of: acc)), _ => None },
    [param, ...rest] => match value {
      [] => None,
      [source, ...sources] => zipValueLabels(annotated: rest, value: sources, acc: list.prepend(item: LabeledValue(label: match param.label {
        Some(label) => Some(label),
        None => source.label,
      }, value: param.value), onto: acc)),
    },
  }
}

/// One pattern binds each name once (E0301); or-alternatives are separate arms.
function namesBindOnce(names: List<String>, span: Span, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  return namesShadowModule(names: names, span: span, tenv: tenv, diags: duplicateBinderDiags(names: names, seen: [], span: span, diags: diags))
}

function duplicateBinderDiags(names: List<String>, seen: List<String>, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match names {
    [] => diags,
    [name, ...rest] => if (name != "_" && nameInEnv(name: name, names: seen) == Yes) {
      produce duplicateBinderDiags(names: rest, seen: seen, span: span, diags: list.append(item: diag.error(code: "E0301", span: span, message: "duplicate pattern binding `" + name + "`"), onto: diags))
    } else {
      produce duplicateBinderDiags(names: rest, seen: list.prepend(item: name, onto: seen), span: span, diags: diags)
    },
  }
}

/// Spec §4.1: no binder may bind a name currently bound to an imported
/// module, so a dotted head is classifiable by scope alone (E0422).
function namesShadowModule(names: List<String>, span: Span, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  return match names {
    [] => diags,
    [name, ...rest] => namesShadowModule(names: rest, span: span, tenv: tenv, diags: match lookupTy(tenv: tenv, name: name) {
      TModule(path: path) => list.append(item: diag.errorHint(
        code: "E0422",
        span: span,
        message: "binding `" + name + "` shadows the imported module `" + path + "`",
        hint: "rename the binding; a module alias keeps one meaning throughout its file (§4.1)",
      ), onto: diags),
      _ => diags,
    }),
  }
}

function paramsShadowModule(params: List<Param>, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  return match params {
    [] => diags,
    [param, ...rest] => paramsShadowModule(params: rest, tenv: tenv, diags: namesShadowModule(names: [param.name], span: param.span, tenv: tenv, diags: diags)),
  }
}

function calleePositionalByDesign(callee: Expr, tenv: TypeEnv): Pred {
  if (isModuleMember(callee: callee, modulePath: "uno:schema", member: "shape", tenv: tenv) == Yes) {
    return Yes
  }
  return match callee {
    EVar(name: name, span: _) => util.isUpperIdent(name: name),
    EField(base: _, name: name, span: _) => util.isUpperIdent(name: name),
    _ => No,
  }
}

function parameterHasPositional(params: List<LabeledValue<Ty>>): Pred {
  return match params {
    [] => No,
    [parameter, ...rest] => parameter.label == None ? Yes : parameterHasPositional(params: rest),
  }
}

function checkWrittenCallLabels(expectedParams: List<LabeledValue<Ty>>, vals: List<LabeledValue<Expr>>, positional: Pred, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match vals {
    [] => diags,
    [argument, ...rest] => {
      let next = match argument.label {
        Some(label) => parameterHasLabel(params: expectedParams, label: label) == Yes ? diags : list.append(item: diag.error(code: "E0713", span: span, message: "unknown label `" + label + "` in call to function"), onto: diags),
        None => if (positional == Yes) { produce diags } else {
          produce match argument.value {
            EVar(name, _) => parameterHasLabel(params: expectedParams, label: name) == Yes ? diags : list.append(item: diag.error(code: "E0713", span: span, message: "unknown punned label `" + name + "` in call to function"), onto: diags),
            _ => list.append(item: diag.error(code: "E0711", span: exprSpan(e: argument.value), message: "unlabeled argument in call to a named function protocol"), onto: diags),
          }
        },
      }
      produce checkWrittenCallLabels(expectedParams: expectedParams, vals: rest, positional: positional, span: span, diags: next)
    },
  }
}

function checkMissingCallLabels(expectedParams: List<LabeledValue<Ty>>, vals: List<LabeledValue<Expr>>, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return checkMissingCallArguments(params: expectedParams, values: vals, used: [], span: span, diags: diags)
}

function checkMissingCallArguments(params: List<LabeledValue<Ty>>, values: List<LabeledValue<Expr>>, used: List<Int>, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match params {
    [] => diags,
    [parameter, ...rest] => match findCallArg(expected: parameter.label, vals: values, used: used, index: 0) {
      None => checkMissingCallArguments(params: rest, values: values, used: used, span: span, diags: list.append(item: diag.error(code: "E0712", span: span, message: match parameter.label { Some(label) => "missing label `" + label + "` in call", None => "missing positional argument in call" }), onto: diags)),
      Some(found) => checkMissingCallArguments(params: rest, values: values, used: list.prepend(item: found.index, onto: used), span: span, diags: diags),
    },
  }
}

function callContainsLabel(expected: Option<String>, vals: List<LabeledValue<Expr>>): Pred {
  return match vals {
    [] => No,
    [argument, ...rest] => callLabelMatches(expected: expected, argument: argument) == Yes ? Yes : callContainsLabel(expected: expected, vals: rest),
  }
}


function checkCallArgsAgainst(expectedParams: List<LabeledValue<Ty>>, vals: List<LabeledValue<Expr>>, env: Env, tenv: TypeEnv, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return checkCallArgsAgainstGo(expectedParams: expectedParams, vals: vals, used: [], env: env, tenv: tenv, span: span, diags: diags)
}

type FoundCallArg = FoundCallArg(value: Expr, index: Int)

type GenericBinding = GenericBinding(name: String, ty: Ty)

function callTypeScope(span: Span, tenv: TypeEnv): String {
  return "call" + util.intToString(n: span.start) + "_" + util.intToString(n: span.end) + "_" + util.intToString(n: tenv.nextIdentity) + ":"
}

function instantiateFunctionForCall(fnTy: Ty, vals: List<LabeledValue<Expr>>, span: Span, tenv: TypeEnv): Ty {
  return instantiateCallWithLeaves(fnTy: fnTy, vals: vals, expected: THole, wantLeaves: No, span: span, tenv: tenv).ty
}

type CallInstance = CallInstance(ty: Ty, leaves: Pred)

/// The contextual type fixes the callee's result first, so each argument is
/// checked against the parameter type it implies.
function instantiateCallWithLeaves(fnTy: Ty, vals: List<LabeledValue<Expr>>, expected: Ty, wantLeaves: Pred, span: Span, tenv: TypeEnv): CallInstance {
  if (tyHasSchemeVar(ty: fnTy) == No) {
    return CallInstance(ty: fnTy, leaves: No)
  }
  let scope = callTypeScope(span: span, tenv: tenv)
  let opened = freshenTy(ty: fnTy, scope: scope, holes: KeepHoles, path: "")
  return match opened {
    TFun(params: params, ret: ret) => {
      let contextual = if (expected == THole) {
        produce UnifyState(bindings: [], ok: No)
      } else {
        produce unifyTy(a: ret, b: freshenTy(ty: expected, scope: scope + "expected:", holes: KeepHoles, path: ""), state: UnifyState(bindings: [], ok: Yes))
      }
      let inferred = inferCallTypes(params: params, vals: vals, used: [], tenv: tenv, bindings: contextual.ok == Yes ? contextual.bindings : [], scope: scope)
      let leaves = if (wantLeaves == No || tyHasSchemeVar(ty: ret) == No) {
        produce No
      } else if (expected == THole) {
        produce unconstrainedInFunction(ty: ret, bindings: inferred, owner: schemeVarName(name: scope), inFunction: No, tenv: tenv, visited: [])
      } else if (contextual.ok == Yes) {
        produce unconstrainedInFunction(ty: ret, bindings: inferred, owner: schemeVarName(name: scope), inFunction: No, tenv: tenv, visited: [])
      } else {
        let fromArguments = inferCallTypes(params: params, vals: vals, used: [], tenv: tenv, bindings: [], scope: scope)
        let both = unifyTy(a: ret, b: freshenTy(ty: expected, scope: scope + "expected:", holes: KeepHoles, path: ""), state: UnifyState(bindings: fromArguments, ok: Yes))
        produce unconstrainedInFunction(ty: ret, bindings: both.ok == Yes ? both.bindings : fromArguments, owner: schemeVarName(name: scope), inFunction: No, tenv: tenv, visited: [])
      }
      produce CallInstance(ty: closeScheme(ty: opened, bindings: inferred, scope: scope), leaves: leaves)
    },
    _ => CallInstance(ty: fnTy, leaves: No),
  }
}


/// Instantiate a pipeline stage with the implicit first argument before
/// checking its written arguments. Source-backed standard-library metadata
/// retains real generic variables, so the pipe subject must participate in
/// the same inference as an explicitly written first argument.
function instantiateFunctionForPipe(fnTy: Ty, subjectTy: Ty, vals: List<LabeledValue<Expr>>, span: Span, tenv: TypeEnv): Ty {
  if (tyHasSchemeVar(ty: fnTy) == No) {
    return fnTy
  }
  let scope = callTypeScope(span: span, tenv: tenv)
  let opened = freshenTy(ty: fnTy, scope: scope, holes: KeepHoles, path: "")
  return match opened {
    TFun(params: params, ret: _) => match params {
      [] => fnTy,
      [subject, ...remaining] => {
        let seeded = inferTypeVariables(pattern: subject.value, actual: subjectTy, bindings: [], scope: scope + "subject:")
        let inferred = inferCallTypes(params: remaining, vals: vals, used: [], tenv: tenv, bindings: seeded, scope: scope)
        produce closeScheme(ty: opened, bindings: inferred, scope: scope)
      },
    },
    _ => fnTy,
  }
}


function inferCallTypes(params: List<LabeledValue<Ty>>, vals: List<LabeledValue<Expr>>, used: List<Int>, tenv: TypeEnv, bindings: List<GenericBinding>, scope: String): List<GenericBinding> {
  return match params {
    [] => bindings,
    [parameter, ...rest] => match findCallArg(expected: parameter.label, vals: vals, used: used, index: 0) {
      None => inferCallTypes(params: rest, vals: vals, used: used, tenv: tenv, bindings: bindings, scope: scope),
      Some(found) => {
        let contextual = substituteType(ty: parameter.value, bindings: bindings)
        let actual = synthCallArgument(value: found.value, expected: contextual, tenv: tenv)
        let inferred = inferTypeVariables(pattern: parameter.value, actual: actual, bindings: bindings, scope: scope + "arg:" + util.intToString(n: found.index) + ":")
        produce inferCallTypes(params: rest, vals: vals, used: list.prepend(item: found.index, onto: used), tenv: tenv, bindings: inferred, scope: scope)
      },
    },
  }
}


/// Synthesize a callback after earlier call arguments have instantiated its
/// input type. This is the inference counterpart to `checkCallArgStruct`'s
/// bidirectional lambda checking and prevents an unannotated callback from
/// leaking `THole`/`TVar` through a generic result.
function synthCallArgument(value: Expr, expected: Ty, tenv: TypeEnv): Ty {
  return match value {
    ELambda(params: params, body: body, span: _) => match expected {
      TFun(params: expectedParams, ret: _) => TFun(params: expectedParams, ret: synthExpr(
          e: body,
          tenv: bindParamTysExpected(params: params, expected: expected, tenv: tenv),
        )),
      _ => synthExpr(e: value, tenv: tenv),
    },
    _ => synthExpr(e: value, tenv: tenv),
  }
}

function inferTypeVariables(
  pattern: Ty,
  actual: Ty,
  bindings: List<GenericBinding>,
  scope: String,
): List<GenericBinding> {
  return match actual {
    THole | TNever => bindings,
    _ => if (tyHasSchemeVar(ty: pattern) == No) {
      produce bindings
    } else {
      // Preserve constraints learned so far; the ordinary argument check diagnoses mismatches.
      produce unifyTy(
        a: pattern,
        b: freshenTy(ty: actual, scope: scope, holes: RenameHoles, path: ""),
        state: UnifyState(bindings: bindings, ok: Yes),
      ).bindings
    },
  }
}

function lookupGenericBinding(
  name: String,
  bindings: List<GenericBinding>,
): Option<Ty> {
  return match bindings {
    [] => None,
    [binding, ...rest] => if (binding.name == name) {
      produce Some(binding.ty)
    } else {
      produce lookupGenericBinding(name: name, bindings: rest)
    },
  }
}

/// Variables from an enclosing inference scope remain available to that scope.
function closeScheme(ty: Ty, bindings: List<GenericBinding>, scope: String): Ty {
  return if (tyHasSchemeVar(ty: ty) == Yes) { produce closeSchemeGo(ty: ty, bindings: bindings, owner: schemeVarName(name: scope)) } else { produce ty }
}

function closeSchemeGo(ty: Ty, bindings: List<GenericBinding>, owner: String): Ty {
  return match ty {
    TVar(name) => if (isSchemeVar(name: name) == Yes) {
      produce match lookupGenericBinding(name: name, bindings: bindings) {
        Some(found) => closeSchemeGo(ty: found, bindings: bindings, owner: owner),
        None => if (util.startsWith(s: name, prefix: owner) == Yes) { produce THole } else { produce ty },
      }
    } else {
      produce ty
    },
    TApplied(name: name, args: args) => TApplied(name: name, args: list.map(over: args, transform: (arg: Ty) => closeSchemeGo(ty: arg, bindings: bindings, owner: owner))),
    TOption(item: item) => TOption(item: closeSchemeGo(ty: item, bindings: bindings, owner: owner)),
    TResult(ok: ok, err: err) => TResult(ok: closeSchemeGo(ty: ok, bindings: bindings, owner: owner), err: closeSchemeGo(ty: err, bindings: bindings, owner: owner)),
    TAsyncResult(ok: ok, err: err) => TAsyncResult(ok: closeSchemeGo(ty: ok, bindings: bindings, owner: owner), err: closeSchemeGo(ty: err, bindings: bindings, owner: owner)),
    TList(item: item) => TList(item: closeSchemeGo(ty: item, bindings: bindings, owner: owner)),
    TRecord(fields: fields) => TRecord(fields: list.map(over: fields, transform: (field: NamedValue<Ty>) => NamedValue(name: field.name, value: closeSchemeGo(ty: field.value, bindings: bindings, owner: owner)))),
    TFun(params: params, ret: ret) => TFun(params: list.map(over: params, transform: (param: LabeledValue<Ty>) => LabeledValue(label: param.label, value: closeSchemeGo(ty: param.value, bindings: bindings, owner: owner))), ret: closeSchemeGo(ty: ret, bindings: bindings, owner: owner)),
    _ => ty,
  }
}

function tyHasSchemeVar(ty: Ty): Pred {
  return match ty {
    TVar(name) => isSchemeVar(name: name),
    TApplied(name: _, args: args) => tysHaveSchemeVar(types: args),
    TOption(item: item) | TList(item: item) => tyHasSchemeVar(ty: item),
    TResult(ok: ok, err: err) | TAsyncResult(ok: ok, err: err) => if (tyHasSchemeVar(ty: ok) == Yes) { produce Yes } else { produce tyHasSchemeVar(ty: err) },
    TRecord(fields: fields) => recordHasSchemeVar(fields: fields),
    TFun(params: params, ret: ret) => if (tyHasSchemeVar(ty: ret) == Yes) { produce Yes } else { produce paramsHaveSchemeVar(params: params) },
    _ => No,
  }
}

function tysHaveSchemeVar(types: List<Ty>): Pred {
  return match types {
    [] => No,
    [ty, ...rest] => if (tyHasSchemeVar(ty: ty) == Yes) { produce Yes } else { produce tysHaveSchemeVar(types: rest) },
  }
}

function recordHasSchemeVar(fields: List<NamedValue<Ty>>): Pred {
  return match fields {
    [] => No,
    [field, ...rest] => if (tyHasSchemeVar(ty: field.value) == Yes) { produce Yes } else { produce recordHasSchemeVar(fields: rest) },
  }
}

function paramsHaveSchemeVar(params: List<LabeledValue<Ty>>): Pred {
  return match params {
    [] => No,
    [param, ...rest] => if (tyHasSchemeVar(ty: param.value) == Yes) { produce Yes } else { produce paramsHaveSchemeVar(params: rest) },
  }
}

function generalizeTy(ty: Ty): Ty {
  return match ty {
    TVar(name) => if (isSchemeVar(name: name) == Yes) { produce ty } else { produce TVar(schemeVarName(name: name)) },
    TApplied(name: name, args: args) => TApplied(name: name, args: list.map(over: args, transform: (arg: Ty) => generalizeTy(ty: arg))),
    TOption(item: item) => TOption(item: generalizeTy(ty: item)),
    TResult(ok: ok, err: err) => TResult(ok: generalizeTy(ty: ok), err: generalizeTy(ty: err)),
    TAsyncResult(ok: ok, err: err) => TAsyncResult(ok: generalizeTy(ty: ok), err: generalizeTy(ty: err)),
    TList(item: item) => TList(item: generalizeTy(ty: item)),
    TRecord(fields: fields) => TRecord(fields: list.map(over: fields, transform: (field: NamedValue<Ty>) => NamedValue(name: field.name, value: generalizeTy(ty: field.value)))),
    TFun(params: params, ret: ret) => TFun(params: list.map(over: params, transform: (param: LabeledValue<Ty>) => LabeledValue(label: param.label, value: generalizeTy(ty: param.value))), ret: generalizeTy(ty: ret)),
    _ => ty,
  }
}

function rigidTy(ty: Ty): Ty {
  return match ty {
    TVar(name) => TVar(genericSourceName(name: name)),
    TApplied(name: name, args: args) => TApplied(name: name, args: list.map(over: args, transform: (arg: Ty) => rigidTy(ty: arg))),
    TOption(item: item) => TOption(item: rigidTy(ty: item)),
    TResult(ok: ok, err: err) => TResult(ok: rigidTy(ty: ok), err: rigidTy(ty: err)),
    TAsyncResult(ok: ok, err: err) => TAsyncResult(ok: rigidTy(ty: ok), err: rigidTy(ty: err)),
    TList(item: item) => TList(item: rigidTy(ty: item)),
    TRecord(fields: fields) => TRecord(fields: list.map(over: fields, transform: (field: NamedValue<Ty>) => NamedValue(name: field.name, value: rigidTy(ty: field.value)))),
    TFun(params: params, ret: ret) => TFun(params: list.map(over: params, transform: (param: LabeledValue<Ty>) => LabeledValue(label: param.label, value: rigidTy(ty: param.value))), ret: rigidTy(ty: ret)),
    _ => ty,
  }
}

function substituteType(ty: Ty, bindings: List<GenericBinding>): Ty {
  return match ty {
    TVar(name) => match lookupGenericBinding(name: name, bindings: bindings) {
      Some(found) => substituteType(ty: found, bindings: bindings),
      None => ty,
    },
    TApplied(name: name, args: args) => TApplied(
      name: name,
      args: substituteTypes(types: args, bindings: bindings),
    ),
    TOption(item: item) => TOption(item: substituteType(ty: item, bindings: bindings)),
    TResult(ok: ok, err: err) => TResult(
      ok: substituteType(ty: ok, bindings: bindings),
      err: substituteType(ty: err, bindings: bindings),
    ),
    TAsyncResult(ok: ok, err: err) => TAsyncResult(
      ok: substituteType(ty: ok, bindings: bindings),
      err: substituteType(ty: err, bindings: bindings),
    ),
    TList(item: item) => TList(item: substituteType(ty: item, bindings: bindings)),
    TRecord(fields: fields) => TRecord(fields: list.map(over: (fields), transform: (field: NamedValue<Ty>) => NamedValue(name: field.name, value: substituteType(ty: field.value, bindings: (bindings))))),
    TFun(params: params, ret: ret) => TFun(params: substituteParams(params: params, bindings: bindings), ret: substituteType(ty: ret, bindings: bindings)),
    _ => ty,
  }
}

function substituteTypes(types: List<Ty>, bindings: List<GenericBinding>): List<Ty> {
  return match types {
    [] => [],
    [ty, ...rest] => list.prepend(
      item: substituteType(ty: ty, bindings: bindings),
      onto: substituteTypes(types: rest, bindings: bindings),
    ),
  }
}

function callArgIndexUsed(used: List<Int>, index: Int): Pred {
  return match used {
    [] => No,
    [item, ...rest] => if (item == index) {
      produce Yes
    } else {
      produce callArgIndexUsed(used: rest, index: index)
    },
  }
}

function findCallArg(expected: Option<String>, vals: List<LabeledValue<Expr>>, used: List<Int>, index: Int): Option<FoundCallArg> {
  return match findExactCallArg(expected: expected, vals: vals, used: used, index: index) {
    Some(found) => Some(found),
    None => findPositionalCallArg(vals: vals, used: used, index: 0),
  }
}


function findExactCallArg(expected: Option<String>, vals: List<LabeledValue<Expr>>, used: List<Int>, index: Int): Option<FoundCallArg> {
  return match vals {
    [] => None,
    [argument, ...rest] => if (callArgIndexUsed(used: used, index: index) == No && callLabelMatches(expected: expected, argument: argument) == Yes) {
      produce Some(FoundCallArg(value: argument.value, index: index))
    } else { produce findExactCallArg(expected: expected, vals: rest, used: used, index: advanceCallIndex(index: index)) },
  }
}


/// After trying exact labels and puns, an unlabeled expression may fill the
/// next protocol slot positionally.
function findPositionalCallArg(vals: List<LabeledValue<Expr>>, used: List<Int>, index: Int): Option<FoundCallArg> {
  return match vals {
    [] => None,
    [argument, ...rest] => if (argument.label == None && callArgIndexUsed(used: used, index: index) == No) {
      produce Some(FoundCallArg(value: argument.value, index: index))
    } else { produce findPositionalCallArg(vals: rest, used: used, index: advanceCallIndex(index: index)) },
  }
}


function checkCallArgsAgainstGo(expectedParams: List<LabeledValue<Ty>>, vals: List<LabeledValue<Expr>>, used: List<Int>, env: Env, tenv: TypeEnv, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match expectedParams {
    [] => diags,
    [parameter, ...rest] => {
      let expectedTy = parameter.value
      produce match findCallArg(expected: parameter.label, vals: vals, used: used, index: 0) {
        None => checkCallArgsAgainstGo(expectedParams: rest, vals: vals, used: used, env: env, tenv: tenv, span: span, diags: diags),
        Some(found) => {
            let value = found.value
            let actualTy = synthExpr(e: value, tenv: tenv)
            let d2 = if (checksContextualType(e: value, expected: expectedTy) == Yes
              || tyEq(a: expectedTy, b: actualTy) == Yes
              || tyIsNever(ty: actualTy) == Yes
              || literalFitsExpected(e: value, expected: expectedTy) == Yes
              || subsetAccepts(
                expected: expectedTy,
                got: actualTy,
                e: value,
                tenv: tenv,
              ) == Yes) {
              produce diags
            } else {
              produce list.append(
                item: diag.error(
                  code: "E0401",
                  span: exprSpan(e: value),
                  message: "type mismatch: expected `" + typeDisplay(t: expectedTy)
                    + "`, found `" + typeDisplay(t: actualTy) + "`" + nominalIdentityNote(expected: expectedTy, got: actualTy),
                ),
                onto: diags,
              )
            }
            let dScheme = checkLinearSchemeCoercion(value: value, got: actualTy, expected: expectedTy, tenv: tenv, diags: d2)
            let listContext = match value {
              EList(items: _, span: _) => match expectedTy {
                TList(item: _) => tyEq(a: expectedTy, b: actualTy) == No,
                _ => false,
              },
              _ => false,
            }
            let d3 = if (listContext) {
              let checked = checkCallArgStruct(e: value, env: env, tenv: tenv, expected: expectedTy, diags: [])
              produce list.fold(over: checked, from: dScheme, with: (acc: List<Diagnostic>, issue: Diagnostic) =>
                list.append(item: if (issue.code == "E0401") {
                  produce Diagnostic(code: issue.code, span: issue.span, hint: issue.hint,
                    message: issue.message + " (while checking argument: expected `" + typeDisplay(t: expectedTy)
                      + "`, inferred `" + typeDisplay(t: actualTy) + "`)")
                } else { produce issue }, onto: acc))
            } else {
              produce checkCallArgStruct(e: value, env: env, tenv: tenv, expected: expectedTy, diags: dScheme)
            }
            produce checkCallArgsAgainstGo(expectedParams: rest, vals: vals, used: list.prepend(item: found.index, onto: used), env: env, tenv: tenv, span: span, diags: d3)
          },
      }
    },
  }
}

/// Call arguments retain their borrow handling and use the same expected-type
/// lambda checker as annotated value bindings.
function checkCallArgStruct(
  e: Expr,
  env: Env,
  tenv: TypeEnv,
  expected: Ty,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match e {
    EUnary(op: UBorrow, operand: operand, span: _) => checkExprStruct(
      e: operand,
      env: env,
      tenv: tenv,
      expected: expected,
      diags: diags,
    ),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => {
      let checkedOffset = checkExprStruct(
        e: offset,
        env: env,
        tenv: tenv,
        expected: TInt,
        diags: diags,
      )
      produce checkExprStruct(
        e: storage,
        env: env,
        tenv: tenv,
        expected: expected,
        diags: checkedOffset,
      )
    },
    ELambda(params: params, body: body, span: _) => checkLambda(params: params, body: body, env: env, tenv: tenv, expected: expected, diags: diags),
    _ => checkExprStruct(
      e: e,
      env: env,
      tenv: tenv,
      expected: expected,
      diags: diags,
    ),
  }
}

/// Only existing expected-type inference can supply an omitted lambda input.
/// The expected return may remain open while generic call inference checks the body.
function checkLambda(
  params: List<Param>,
  body: Expr,
  env: Env,
  tenv: TypeEnv,
  expected: Ty,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  let diagsShadow = paramsShadowModule(params: params, tenv: tenv, diags: checkParameterNames(params: params, diags: diags))
  let env1 = bindParams(params: params, env: env)
  let bodyExpected = match expected {
    TFun(params: _, ret: ret) => ret,
    _ => THole,
  }
  let parameterTenv = bindParamTysExpected(params: params, expected: expected, tenv: tenv)
  let returnContext = match bodyExpected {
    THole => {
      let inferred = synthExpr(e: body, tenv: parameterTenv)
      produce typeHasHole(ty: inferred) == No ? inferred : THole
    },
    _ => bodyExpected,
  }
  // A lambda is never a propagation or suspension boundary (§7.2, §8.2).
  let tenv1 = bindBodyContext(tenv: bindTy(
    tenv: parameterTenv,
    name: "__uno_enclosing_return_type",
    ty: returnContext,
  ), context: lambdaBodyContext())
  let declared = list.fold(over: params, from: diagsShadow, with: (checked: List<Diagnostic>, parameter: Param) => {
    let typed = match parameter.ty {
      TEHole => checked,
      _ => checkKeyTypes(ty: teToTyInEnv(te: parameter.ty, tenv: tenv1), span: parameter.span, tenv: tenv1, diags: checkTypeExpr(ty: parameter.ty, span: parameter.span, env: env1, diags: checked)),
    }
    produce if (match parameter.ty { TEHole => typeHasHole(ty: lookupTy(tenv: tenv1, name: parameter.name)) == Yes, _ => false }) {
      produce list.append(item: diag.errorHint(code: "E0311", span: parameter.span, message: "lambda parameter `" + parameter.name + "` requires a complete type", hint: "annotate the parameter or supply a complete expected parameter type"), onto: typed)
    } else {
      produce boolParameterDiagnostic(kind: "lambda", param: parameter, ty: lookupTy(tenv: tenv1, name: parameter.name), diags: typed)
    }
  })
  return checkExpr(e: body, env: env1, tenv: tenv1, expected: bodyExpected, diags: declared)
}

function checkExternBorrowArguments(callee: Expr, values: List<LabeledValue<Expr>>, tenv: TypeEnv, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match callee {
    EVar(name: functionName, span: _) => checkExternBorrowArgumentList(functionName: functionName, values: values, tenv: tenv, span: span, diags: diags),
    _ => rejectBorrowArguments(values: argumentValues(args: values), span: span, diags: diags),
  }
}

/// A raw type admits `atBytes` only when spelled as a C object pointer and not
/// compiler-owned storage (whose generated accessors assume the payload base).
function externObjectPointerType(name: String, tenv: TypeEnv): Pred {
  return match lookupTy(tenv: tenv, name: externStorageKey(typeName: name)) {
    TBool => No,
    _ => match lookupTy(tenv: tenv, name: externAddressKey(typeName: name)) {
      TBool => Yes,
      _ => No,
    },
  }
}

function checkExternBorrowArgumentList(functionName: String, values: List<LabeledValue<Expr>>, tenv: TypeEnv, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match values {
    [] => diags,
    [argument, ...valueRest] => {
      let value = argument.value
      let effective = match argument.label {
        Some(label) => label,
        None => match value {
          EVar(name: name, span: _) => name,
          EUnary(op: UBorrow, operand: EVar(name: name, span: _), span: _) => name,
          EExternBorrowAtBytes(storage: EVar(name: name, span: _), offset: _, span: _) => name,
          _ => "",
        },
      }
        let expectedBorrow = match lookupTy(
          tenv: tenv,
          name: externBorrowKey(functionName: functionName, parameter: effective),
        ) { TBool => Yes, _ => No }
        let actualBorrow = match value {
          EUnary(op: UBorrow, operand: _, span: _) => Yes,
          EExternBorrowAtBytes(storage: _, offset: _, span: _) => Yes,
          _ => No,
        }
        let matched = if (expectedBorrow == actualBorrow) {
          produce diags
        } else if (expectedBorrow == Yes) {
          produce list.append(
            item: diag.error(
              code: "E0503",
              span: exprSpan(e: value),
              message: "POSIX extern parameter `" + effective + "` requires a scoped `*` argument",
            ),
            onto: diags,
          )
        } else {
          produce list.append(
            item: diag.error(
              code: "E0503",
              span: exprSpan(e: value),
              message: "`*` argument does not match a borrowed POSIX extern parameter",
            ),
            onto: diags,
          )
        }
        let simple = match value {
          EUnary(op: UBorrow, operand: EVar(name: _, span: _), span: _) => matched,
          EExternBorrowAtBytes(
            storage: EVar(name: _, span: _),
            offset: _,
            span: _,
          ) => if (match lookupTy(tenv: tenv, name: externBorrowOffsetKey(functionName: functionName, parameter: effective)) {
            TBool => true,
            TNamed(rawType) => externObjectPointerType(name: rawType, tenv: tenv) == Yes,
            _ => false,
          }) {
            produce matched
          } else {
            produce list.append(
              item: diag.error(
                code: "E0503",
                span: exprSpan(e: value),
                message: "byte-offset borrow requires String, Bytes, or an imported raw object-pointer parameter",
              ),
              onto: matched,
            )
          },
          EUnary(op: UBorrow, operand: _, span: borrowSpan) => list.append(
            item: diag.error(
              code: "E0503",
              span: borrowSpan,
              message: "scoped `*` can borrow only a named local value",
            ),
            onto: matched,
          ),
          EExternBorrowAtBytes(storage: _, offset: _, span: borrowSpan) => list.append(
            item: diag.error(
              code: "E0503",
              span: borrowSpan,
              message: "scoped byte-offset `*` can borrow only a named local value",
            ),
            onto: matched,
          ),
          _ => matched,
        }
        produce checkExternBorrowArgumentList(functionName: functionName, values: valueRest, tenv: tenv, span: span, diags: simple)
    },
  }
}

function rejectBorrowArguments(
  values: List<Expr>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match values {
    [] => diags,
    [value, ...rest] => rejectBorrowArguments(
      values: rest,
      span: span,
      diags: match value {
        EUnary(op: UBorrow, operand: _, span: borrowSpan) => list.append(
          item: diag.error(
            code: "E0503",
            span: borrowSpan,
            message: "`*` requires a directly named POSIX extern function",
          ),
          onto: diags,
        ),
        EExternBorrowAtBytes(storage: _, offset: _, span: borrowSpan) => list.append(
          item: diag.error(
            code: "E0503",
            span: borrowSpan,
            message: "byte-offset `*` requires a directly named POSIX extern function",
          ),
          onto: diags,
        ),
        _ => diags,
      },
    ),
  }
}

function callLabelMatches(expected: Option<String>, argument: LabeledValue<Expr>): Pred {
  if (expected == argument.label) { return Yes }
  return match argument.label {
    Some(_) => No,
    None => match expected {
      None => Yes,
      Some(expectedName) => match argument.value { EVar(name: name, span: _) => name == expectedName ? Yes : No, _ => No },
    },
  }
}


function privateConstructorDiagnostic(
  name: String,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return list.append(item: privateConstructorError(name: name, span: span), onto: diags)
}

export function privateConstructorError(name: String, span: Span): Diagnostic {
  return diag.errorHint(
    code: "E0634",
    span: span,
    message: "constructor `" + name + "` has private fields and is private to its defining module",
    hint: "use the module's exported constructor or lifecycle function",
  )
}

function bareConstructorIsPrivate(name: String, tenv: TypeEnv): Pred {
  return match lookupKnown(tenv: tenv, name: bareConstructorAccessKey(name: name)) {
    KBool(value: LitTrue) => Yes,
    KBool(value: LitFalse) => No,
    _ => if (name == "Set" || name == "Dict") { produce Yes } else { produce No },
  }
}

function qualifiedConstructorIsPrivate(
  moduleName: String,
  member: String,
  tenv: TypeEnv,
): Pred {
  return match lookupKnown(
    tenv: tenv,
    name: constructorAccessKey(moduleAlias: moduleName, name: member),
  ) {
    KBool(value: LitTrue) => Yes,
    KBool(value: LitFalse) => No,
    _ => match lookupTy(tenv: tenv, name: moduleName) {
      TModule(path: path) => if ((path == "uno:set" && member == "Set")
        || (path == "uno:dict" && member == "Dict")) {
        produce Yes
      } else {
        produce No
      },
      _ => No,
    },
  }
}

function privatePatternDiagnostics(
  pat: Pattern,
  ty: Ty,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
  span: Span,
): List<Diagnostic> {
  return match pat {
    PResolvedCtor(resolved) => privatePatternDiagnostics(pat: resolvedPatternSource(resolved: resolved), ty: ty, tenv: tenv, diags: diags, span: span),
    PAlias(pattern: pattern, name: _) => privatePatternDiagnostics(pat: pattern, ty: ty, tenv: tenv, diags: diags, span: span),
    PCtor(name: name, args: args) => {
      let hidden = match constructorFamilyType(name: name, ty: ty, tenv: tenv) {
        Some(parent) => match parent {
          TNamed(typeName) | TApplied(name: typeName, args: _) =>
            hasTyBinding(tenv: tenv, name: privatePatternConstructorKey(typeName: typeName, name: name)),
          THole | TVar(_) => bareConstructorIsPrivate(name: name, tenv: tenv),
          _ => No,
        },
        None => No,
      }
      let own = if (hidden == Yes) {
        produce privateConstructorDiagnostic(name: name, span: span, diags: diags)
      } else {
        produce diags
      }
      produce match args {
        [] => own,
        _ => match constructorPatternSignature(name: name, ty: ty, tenv: tenv) {
          Ok(constructor) => match resolveConstructorPatternArguments(constructor: constructor, arguments: args) {
            Ok(PResolvedCtor(resolved)) => list.fold(over: ast.resolvedConstructorFields(resolved: resolved), from: own, with: (checked: List<Diagnostic>, field: ConstructorPatternField) =>
              privatePatternDiagnostics(pat: field.pattern, ty: constructorPatternParameter(parameters: constructor.value, index: field.index), tenv: tenv, diags: checked, span: span)),
            _ => privatePatternListDiagnostics(pats: patternArgumentValues(arguments: args), ty: THole, tenv: tenv, diags: own, span: span),
          },
          Err(_) => privatePatternListDiagnostics(pats: patternArgumentValues(arguments: args), ty: THole, tenv: tenv, diags: own, span: span),
        },
      }
    },
    PList(items: items, rest: _) => privatePatternListDiagnostics(
      pats: items,
      ty: match ty { TList(item: item) => item, _ => THole },
      tenv: tenv,
      diags: diags,
      span: span,
    ),
    _ => diags,
  }
}

function privatePatternListDiagnostics(
  pats: List<Pattern>,
  ty: Ty,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
  span: Span,
): List<Diagnostic> {
  return match pats {
    [] => diags,
    [pat, ...rest] => privatePatternListDiagnostics(
      pats: rest,
      ty: ty,
      tenv: tenv,
      diags: privatePatternDiagnostics(
        pat: pat,
        ty: ty,
        tenv: tenv,
        diags: diags,
        span: span,
      ),
      span: span,
    ),
  }
}

/// The compiler intrinsics that need their written arguments are legal only as a
/// direct call or pipe stage.
function checkCallee(callee: Expr, env: Env, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  return match callee {
    EField(base: base, name: _, span: _) => if (intrinsicMemberName(callee: callee, tenv: tenv) != "") {
      produce checkExprStruct(e: base, env: env, tenv: tenv, expected: THole, diags: diags)
    } else {
      produce checkExprStruct(e: callee, env: env, tenv: tenv, expected: THole, diags: diags)
    },
    _ => checkExprStruct(e: callee, env: env, tenv: tenv, expected: THole, diags: diags),
  }
}

function intrinsicMemberName(callee: Expr, tenv: TypeEnv): String {
  let candidate = match callee {
    EField(base: _, name: member, span: _) => member == "get" || member == "has" || member == "shape" || member == "find" || member == "flag",
    _ => false,
  }
  if (!candidate) {
    return ""
  }
  return if (isModuleMember(callee: callee, modulePath: "uno:record", member: "get", tenv: tenv) == Yes) {
    produce "record.get"
  } else if (isModuleMember(callee: callee, modulePath: "uno:record", member: "has", tenv: tenv) == Yes) {
    produce "record.has"
  } else if (isModuleMember(callee: callee, modulePath: "uno:schema", member: "shape", tenv: tenv) == Yes) {
    produce "schema.shape"
  } else {
    produce trustedEqualityMember(callee: callee, tenv: tenv)
  }
}

function checkIntrinsicValue(e: Expr, expected: Ty, tenv: TypeEnv, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  let name = intrinsicMemberName(callee: e, tenv: tenv)
  if (name == "") {
    return diags
  }
  if (trustedEqualityMember(callee: e, tenv: tenv) != "") {
    // Contextually typed, it still compares with `==`.
    return match expected {
      TFun(params: params, ret: _) => if (trustedOperandUnknown(item: trustedOperand(params: params)) == Yes) {
        produce list.append(item: diag.errorHint(code: "E0311", span: span, message: "`" + name + "` as a value needs a concrete compared type", hint: "annotate the function type it must have with that type"), onto: diags)
      } else {
        produce checkTrustedEquality(callee: e, params: params, tenv: tenv, span: span, diags: diags)
      },
      _ => list.append(item: diag.errorHint(code: "E0311", span: span, message: "`" + name + "` cannot be used as a value without a function type", hint: "call `" + name + "` directly, or annotate the function type it must have"), onto: diags),
    }
  }
  return list.append(item: diag.errorHint(
    code: name == "schema.shape" ? "E0860" : "E0311",
    span: span,
    message: "`" + name + "` cannot be used as a value",
    hint: "call `" + name + "` directly or as a pipe stage",
  ), onto: diags)
}

/// Check a pipeline as a call whose first protocol slot is supplied by the
/// subject. This is deliberately separate from ordinary call checking: the
/// stage's written arguments must be matched against the remaining labels.
function checkPipeStage(
  subjectTy: Ty,
  stage: Expr,
  env: Env,
  tenv: TypeEnv,
  expected: Ty,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match stage {
    ECall(callee: callee, args: vals, span: span) => {
      let d0 = checkCallee(callee: callee, env: env, tenv: tenv, diags: diags)
      let d1 = checkCallLabels(vals: vals, span: span, diags: d0)
      let raw = synthRawPipeCallee(callee: callee, subjectTy: subjectTy, vals: vals, tenv: tenv)
      produce match instantiateFunctionForPipe(fnTy: raw, subjectTy: subjectTy, vals: vals, span: exprSpan(e: callee), tenv: tenv) {
        TFun(params: expectedParams, ret: expectedRet) =>
          match expectedParams {
            [] => list.append(item: diag.error(code: "E0711", span: span, message: "pipe stage function has no parameters"), onto: d1),
            [subject, ...remainingParams] => {
              let subjectExpected = subject.value
                let d2 = if (tyEq(a: subjectExpected, b: subjectTy) == Yes) {
                  produce d1
                } else {
                  produce cannotUnify(
                    left: subjectExpected,
                    right: subjectTy,
                    span: span,
                    diags: d1,
                  )
                }
                let d3 = match subject.label {
                  Some(label) => if (callContainsLabel(expected: Some(label), vals: vals) == Yes) {
                    produce list.append(
                      item: diag.error(code: "E0713", span: span, message: "label `" + label + "` is filled by the pipe"),
                      onto: d2,
                    )
                  } else {
                    produce d2
                  },
                  None => d2,
                }
                let positionalChecked = if (vals != [] && parameterHasPositional(params: remainingParams) == Yes && calleePositionalByDesign(callee: callee, tenv: tenv) == No) {
                  produce list.append(item: diag.errorHint(
                    code: "E0711",
                    span: exprSpan(e: callee),
                    message: "function value of type `" + typeDisplay(t: TFun(params: expectedParams, ret: expectedRet)) + "` has no parameter labels to call it with",
                    hint: "name the parameters in its type, for example `(item: T) => U`; every call of a function value is labeled",
                  ), onto: d3)
                } else {
                  produce d3
                }
                let writtenChecked = checkExtraCallLabels(expectedParams: remainingParams, vals: vals, span: span, diags: positionalChecked)
                let d4 = checkMissingCallLabels(vals: vals, span: span, diags: writtenChecked, expectedParams: remainingParams)
                let d5 = checkCallArgsAgainst(expectedParams: remainingParams, vals: vals, env: env, tenv: tenv, span: span, diags: d4)
                let d6 = checkInstantiatedKeys(raw: raw, instantiated: TFun(params: expectedParams, ret: expectedRet), vals: vals, tenv: tenv, span: span, diags: d5)
                let d7 = checkTrustedEquality(callee: callee, params: expectedParams, tenv: tenv, span: span, diags: d6)
                produce checkCallLeavesFunctionHole(fnTy: raw, subject: Some(subjectTy), vals: vals, expected: expected, span: exprSpan(e: callee), tenv: tenv, diags: d7)
            },
          },
        other => checkCollectionValues(items: argumentValues(args: vals), env: env, tenv: tenv, expected: THole, diags: notCallable(callee: callee, ty: other, diags: d1)),
      }
    },
    _ => {
      let d1 = checkCallee(callee: stage, env: env, tenv: tenv, diags: diags)
      let raw = synthRawPipeCallee(callee: stage, subjectTy: subjectTy, vals: [], tenv: tenv)
      let instantiated = instantiateFunctionForPipe(fnTy: raw, subjectTy: subjectTy, vals: [], span: exprSpan(e: stage), tenv: tenv)
      let keysChecked = checkCallLeavesFunctionHole(fnTy: raw, subject: Some(subjectTy), vals: [], expected: expected, span: exprSpan(e: stage), tenv: tenv, diags: checkInstantiatedKeys(raw: raw, instantiated: instantiated, vals: [], tenv: tenv, span: exprSpan(e: stage), diags: d1))
      produce match instantiated {
        TFun(params: [], ret: _) => list.append(
          item: diag.error(
            code: "E0711",
            span: exprSpan(e: stage),
            message: "pipe stage function has no parameters",
          ),
          onto: keysChecked,
        ),
        TFun(params: [LabeledValue(_, first), ...remaining], ret: _) =>
          if (tyEq(a: first, b: subjectTy) == Yes) {
            produce match remaining {
              [] => keysChecked,
              _ => list.append(item: diag.error(code: "E0712", span: exprSpan(e: stage), message: "pipe stage requires its remaining arguments"), onto: keysChecked),
            }
          } else {
            produce cannotUnify(
              left: first,
              right: subjectTy,
              span: exprSpan(e: stage),
              diags: keysChecked,
            )
          },
        other => notCallable(callee: stage, ty: other, diags: keysChecked),
      }
    },
  }
}

function checkBinaryTypes(
  op: BinOp,
  left: Expr,
  right: Expr,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  let leftTy = synthExpr(e: left, tenv: tenv)
  let rightTy = synthExpr(e: right, tenv: shortCircuitRightTypeEnv(op: op, left: left, tenv: tenv))
  let overload = lookupOperatorType(op: op, left: leftTy, right: rightTy, tenv: tenv)
  if (match overload { TFun(params: _, ret: _) => true, _ => false }) {
    return comparisonOverloadDiags(op: op, overload: overload, span: span, diags: diags)
  } else if (operatorNeedsOverload(op: op, left: leftTy, right: rightTy, tenv: tenv) == Yes) {
    let method = match binaryMethodName(op: op) { Some(name) => name, None => "operator" }
    return list.append(
      item: diag.errorHint(
        code: "E0401",
        span: span,
        message: "no `" + method + "` overload for `" + operatorText(op: op)
          + "` on `" + tyName(t: leftTy) + "` and `" + tyName(t: rightTy) + "`",
        hint: "export the operator method from the home module of either operand type",
      ),
      onto: diags,
    )
  }
  let comparable = if (tyEq(a: leftTy, b: rightTy) == Yes
    || tyEq(a: rightTy, b: leftTy) == Yes
    || (isIntegerTy(t: leftTy) == Yes && isIntegerTy(t: rightTy) == Yes)
    || numericLiteralFitsPeer(e: left, peer: rightTy) == Yes
    || numericLiteralFitsPeer(e: right, peer: leftTy) == Yes) {
    produce Yes
  } else {
    produce No
  }
  let d1 = match op {
    OpEq => if (comparable == Yes) {
      produce checkComparableOperands(left: leftTy, right: rightTy, span: span, tenv: tenv, diags: diags)
    } else {
      produce cannotUnify(left: leftTy, right: rightTy, span: span, diags: diags)
    },
    OpNe => if (comparable == Yes) {
      produce checkComparableOperands(left: leftTy, right: rightTy, span: span, tenv: tenv, diags: diags)
    } else {
      produce cannotUnify(left: leftTy, right: rightTy, span: span, diags: diags)
    },
    OpAnd => requireBoolPair(
      left: leftTy,
      right: rightTy,
      tenv: tenv,
      span: span,
      diags: diags,
    ),
    OpOr => requireBoolPair(
      left: leftTy,
      right: rightTy,
      tenv: tenv,
      span: span,
      diags: diags,
    ),
    OpCoalesce => match leftTy {
      TOption(item: item) => if (tyEq(a: item, b: rightTy) == Yes) {
        produce diags
      } else {
        produce cannotUnify(left: item, right: rightTy, span: span, diags: diags)
      },
      THole => diags,
      _ => list.append(
        item: diag.error(
          code: "E0401",
          span: exprSpan(e: left),
          message: "`??` requires `Option<_>`, found `" + tyName(t: leftTy) + "`",
        ),
        onto: diags,
      ),
    },
    OpLt => checkOrderedOperands(
      leftTy: leftTy,
      rightTy: rightTy,
      span: span,
      diags: diags,
    ),
    OpLe => checkOrderedOperands(
      leftTy: leftTy,
      rightTy: rightTy,
      span: span,
      diags: diags,
    ),
    OpGt => checkOrderedOperands(
      leftTy: leftTy,
      rightTy: rightTy,
      span: span,
      diags: diags,
    ),
    OpGe => checkOrderedOperands(
      leftTy: leftTy,
      rightTy: rightTy,
      span: span,
      diags: diags,
    ),
    OpAdd => if (leftTy == THole || rightTy == THole) {
      produce diags
    } else if (leftTy == TStr || rightTy == TStr) {
      produce if (leftTy == TStr && rightTy == TStr) {
        produce diags
      } else {
        produce cannotUnify(left: leftTy, right: rightTy, span: span, diags: diags)
      }
    } else {
      produce checkArithmeticOperands(
        left: left,
        right: right,
        leftTy: leftTy,
        rightTy: rightTy,
        span: span,
        diags: diags,
      )
    },
    OpSub => checkArithmeticOperands(
      left: left,
      right: right,
      leftTy: leftTy,
      rightTy: rightTy,
      span: span,
      diags: diags,
    ),
    OpMul => checkArithmeticOperands(
      left: left,
      right: right,
      leftTy: leftTy,
      rightTy: rightTy,
      span: span,
      diags: diags,
    ),
    OpDiv => checkArithmeticOperands(
      left: left,
      right: right,
      leftTy: leftTy,
      rightTy: rightTy,
      span: span,
      diags: diags,
    ),
    OpRem => checkArithmeticOperands(
      left: left,
      right: right,
      leftTy: leftTy,
      rightTy: rightTy,
      span: span,
      diags: diags,
    ),
  }
  return match op {
    OpDiv => checkProvenZero(e: right, tenv: tenv, span: span, diags: d1),
    OpRem => checkProvenZero(e: right, tenv: tenv, span: span, diags: d1),
    _ => d1,
  }
}

function comparisonOverloadDiags(op: BinOp, overload: Ty, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  let comparison = match op {
    OpEq | OpNe | OpLt | OpLe | OpGt | OpGe => true,
    _ => false,
  }
  return match overload {
    TFun(params: _, ret: ret) => if (comparison && ret != THole && ret != TNever && tyEq(a: ret, b: TBool) == No) {
      produce list.append(item: diag.errorHint(
        code: "E0401",
        span: span,
        message: "`" + operatorText(op: op) + "` overload must return `Bool`, found `" + tyName(t: ret) + "`",
        hint: "comparison protocol methods (`eq`, `lt`, `le`, `gt`, `ge`) return `Bool`",
      ), onto: diags)
    } else {
      produce diags
    },
    _ => diags,
  }
}

function operatorNeedsOverload(op: BinOp, left: Ty, right: Ty, tenv: TypeEnv): Pred {
  return match op {
    OpAdd => eitherNominalOperatorType(left: left, right: right, tenv: tenv),
    OpSub => eitherNominalOperatorType(left: left, right: right, tenv: tenv),
    OpMul => eitherNominalOperatorType(left: left, right: right, tenv: tenv),
    OpDiv => eitherNominalOperatorType(left: left, right: right, tenv: tenv),
    OpRem => eitherNominalOperatorType(left: left, right: right, tenv: tenv),
    OpLt => eitherNominalOperatorType(left: left, right: right, tenv: tenv),
    OpLe => eitherNominalOperatorType(left: left, right: right, tenv: tenv),
    OpGt => eitherNominalOperatorType(left: left, right: right, tenv: tenv),
    OpGe => eitherNominalOperatorType(left: left, right: right, tenv: tenv),
    _ => No,
  }
}

function eitherNominalOperatorType(left: Ty, right: Ty, tenv: TypeEnv): Pred {
  if (nominalOperatorType(t: left, tenv: tenv) == Yes) {
    return Yes
  } else {
    return nominalOperatorType(t: right, tenv: tenv)
  }
}

function nominalOperatorType(t: Ty, tenv: TypeEnv): Pred {
  return match t {
    TInt => if (tenv.shadowsInt == Yes) { produce Yes } else { produce No },
    // Fixed-width integers are built-in representations with ordinary Uno
    // protocol homes. They must participate in overload lookup so codegen
    // reaches the range-checked source implementation instead of the generic
    // Int runtime operator.
    TNamed(name) => if (name == "UInt" || name == "U8" || name == "U16"
      || name == "U32" || name == "I32") {
      produce Yes
    } else if (isIntegerTy(t: t) == Yes) {
      produce No
    } else {
      produce Yes
    },
    TApplied(name: _, args: _) => Yes,
    _ => No,
  }
}

function operatorText(op: BinOp): String {
  return match op {
    OpAdd => "+",
    OpSub => "-",
    OpMul => "*",
    OpDiv => "/",
    OpRem => "%",
    OpEq => "==",
    OpNe => "!=",
    OpLt => "<",
    OpLe => "<=",
    OpGt => ">",
    OpGe => ">=",
    OpAnd => "&&",
    OpOr => "||",
    OpCoalesce => "??",
  }
}

function checkOrderedOperands(
  leftTy: Ty,
  rightTy: Ty,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  if (leftTy == THole || rightTy == THole) {
    return diags
  } else if ((leftTy == TStr && rightTy == TStr)
    || (isNumericTy(t: leftTy) == Yes && isNumericTy(t: rightTy) == Yes
      && ((isIntegerTy(t: leftTy) == Yes && isIntegerTy(t: rightTy) == Yes)
        || tyEq(a: leftTy, b: rightTy) == Yes))) {
    return diags
  } else {
    return cannotUnify(left: leftTy, right: rightTy, span: span, diags: diags)
  }
}

function checkArithmeticOperands(
  left: Expr,
  right: Expr,
  leftTy: Ty,
  rightTy: Ty,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  if (leftTy == THole || rightTy == THole) {
    return diags
  } else if (isNumericTy(t: leftTy) == No || isNumericTy(t: rightTy) == No) {
    return cannotUnify(left: leftTy, right: rightTy, span: span, diags: diags)
  } else if (tyEq(a: leftTy, b: rightTy) == Yes
    || (isIntegerTy(t: leftTy) == Yes && isIntegerTy(t: rightTy) == Yes)
    || numericLiteralFitsPeer(e: left, peer: rightTy) == Yes
    || numericLiteralFitsPeer(e: right, peer: leftTy) == Yes) {
    return diags
  } else {
    return cannotUnify(left: leftTy, right: rightTy, span: span, diags: diags)
  }
}

function numericLiteralFitsPeer(e: Expr, peer: Ty): Pred {
  return match e {
    EInt(value: _, span: _) => isIntegerTy(t: peer),
    EFloat(value: _, span: _) => match peer { TFloat => Yes, _ => No },
    _ => No,
  }
}

function isNumericTy(t: Ty): Pred {
  return match t {
    TFloat => Yes,
    _ => isIntegerTy(t: t),
  }
}

function isIntegerTy(t: Ty): Pred {
  return match t {
    TInt => Yes,
    TNamed(name) => if (name == "UInt" || name == "U8" || name == "U16" || name == "U32"
      || name == "I8" || name == "I16" || name == "I32") {
      produce Yes
    } else {
      produce No
    },
    TVar(_) => No,
    TApplied(name: _, args: _) => No,
    _ => No,
  }
}

type IncomparableAt = IncomparableAt(path: String, what: String)

type ComparableWalk = ComparableWalk(found: Option<IncomparableAt>, seen: TypeEnv)

function joinComparablePath(head: String, tail: String): String {
  return if (head == "") { produce tail } else if (tail == "") { produce head } else { produce head + "." + tail }
}

function incomparableAt(t: Ty, tenv: TypeEnv): Option<IncomparableAt> {
  return incomparableWalk(t: t, tenv: tenv, seen: emptyIndex(), depth: 0).found
}

function incomparableWalk(t: Ty, tenv: TypeEnv, seen: TypeEnv, depth: Int): ComparableWalk {
  return match t {
    TFun(params: _, ret: _) => ComparableWalk(found: Some(IncomparableAt(path: "", what: "a function")), seen: seen),
    TAsyncResult(ok: _, err: _) => ComparableWalk(found: Some(IncomparableAt(path: "", what: "an AsyncResult")), seen: seen),
    TOption(item: item) | TList(item: item) => incomparableWalk(t: item, tenv: tenv, seen: seen, depth: depth),
    TResult(ok: ok, err: err) => incomparableTypesWalk(types: [ok, err], tenv: tenv, seen: seen, depth: depth),
    TRecord(fields: fields) => incomparableFieldsWalk(fields: list.map(over: fields, transform: (field: NamedValue<Ty>) => LabeledValue(label: Some(field.name), value: field.value)), tenv: tenv, seen: seen, depth: depth),
    // An unconstrained type parameter may be instantiated with a function or a task.
    TVar(name) => if (isSchemeVar(name: name) == Yes || genericParamIsKeyed(name: name, tenv: tenv) == Yes) {
      produce ComparableWalk(found: None, seen: seen)
    } else {
      produce ComparableWalk(found: Some(IncomparableAt(path: "", what: "an unconstrained type parameter `" + name + "`")), seen: seen)
    },
    TNamed(name) => incomparableNominalWalk(name: name, args: [], tenv: tenv, seen: seen, depth: depth),
    TApplied(name: name, args: args) => incomparableNominalWalk(name: name, args: args, tenv: tenv, seen: seen, depth: depth),
    _ => ComparableWalk(found: None, seen: seen),
  }
}

function incomparableTypesWalk(types: List<Ty>, tenv: TypeEnv, seen: TypeEnv, depth: Int): ComparableWalk {
  return match types {
    [] => ComparableWalk(found: None, seen: seen),
    [item, ...rest] => {
      let walked = incomparableWalk(t: item, tenv: tenv, seen: seen, depth: depth)
      produce match walked.found {
        Some(_) => walked,
        None => incomparableTypesWalk(types: rest, tenv: tenv, seen: walked.seen, depth: depth),
      }
    },
  }
}

function incomparableFieldsWalk(fields: List<LabeledValue<Ty>>, tenv: TypeEnv, seen: TypeEnv, depth: Int): ComparableWalk {
  return match fields {
    [] => ComparableWalk(found: None, seen: seen),
    [field, ...rest] => {
      let walked = incomparableWalk(t: field.value, tenv: tenv, seen: seen, depth: depth)
      produce match walked.found {
        Some(at) => ComparableWalk(found: Some(IncomparableAt(path: joinComparablePath(head: match field.label { Some(label) => label, None => "" }, tail: at.path), what: at.what)), seen: walked.seen),
        None => incomparableFieldsWalk(fields: rest, tenv: tenv, seen: walked.seen, depth: depth),
      }
    },
  }
}

function incomparableNominalWalk(name: String, args: List<Ty>, tenv: TypeEnv, seen: TypeEnv, depth: Int): ComparableWalk {
  let key = match args { [] => "cmp:" + name, _ => "cmp:" + typeDisplay(t: TApplied(name: name, args: args)) }
  if (indexHas(index: seen, key: key) == Yes) {
    return ComparableWalk(found: None, seen: seen)
  }
  let marked = indexMark(index: seen, key: key)
  let generic = match args { [] => false, _ => true }
  // Polymorphic recursion can grow instantiations without bound; past depth 64,
  // judge the arguments themselves.
  if (generic && depth >= 64) {
    return match nominalFieldsAt(name: name, args: [], tenv: tenv) {
      Some(fields) => {
        let erased = incomparableFieldsWalk(fields: fields, tenv: tenv, seen: marked, depth: depth)
        produce match erased.found {
          Some(_) => erased,
          None => incomparableTypesWalk(types: args, tenv: tenv, seen: erased.seen, depth: depth),
        }
      },
      None => incomparableTypesWalk(types: args, tenv: tenv, seen: marked, depth: depth),
    }
  }
  return match nominalFieldsAt(name: name, args: args, tenv: tenv) {
    Some(fields) => incomparableFieldsWalk(fields: fields, tenv: tenv, seen: marked, depth: generic ? match depth + 1 { Ok(next) => next, Err(_) => depth } : depth),
    None => incomparableTypesWalk(types: args, tenv: tenv, seen: marked, depth: depth),
  }
}

function checkComparableOperands(left: Ty, right: Ty, span: Span, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  let found = match incomparableAt(t: left, tenv: tenv) {
    Some(at) => Some(NamedValue(name: typeDisplay(t: left), value: at)),
    None => match incomparableAt(t: right, tenv: tenv) {
      Some(at) => Some(NamedValue(name: typeDisplay(t: right), value: at)),
      None => None,
    },
  }
  return match found {
    None => diags,
    Some(NamedValue(shown, at)) => incomparableDiagnostic(shown: shown, at: at, context: "`==` / `!=`", span: span, diags: diags),
  }
}

function incomparableDiagnostic(shown: String, at: IncomparableAt, context: String, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return list.append(
    item: diag.errorHint(
      code: "E0810",
      span: span,
      message: if (at.path == "") {
        produce "value of type `" + shown + "` is " + at.what + " and is not comparable with " + context
      } else {
        produce "value of type `" + shown + "` is not comparable with " + context + ": `" + at.path + "` holds " + at.what
      },
      hint: "functions, AsyncResult, and unconstrained type parameters are never comparable; pass an explicit comparison function",
    ),
    onto: diags,
  )
}

/// The generic functions whose bodies the checker trusts to compare a type
/// parameter with `==`; every instantiation must be comparable.
function trustedEqualityMember(callee: Expr, tenv: TypeEnv): String {
  return if (isModuleMember(callee: callee, modulePath: "uno:list", member: "find", tenv: tenv) == Yes) {
    produce "list.find"
  } else if (isModuleMember(callee: callee, modulePath: "uno:schema", member: "flag", tenv: tenv) == Yes) {
    produce "schema.flag"
  } else {
    produce ""
  }
}

/// The compared type: the item of `find(in, item)` or a value of `flag(whenTrue, whenFalse)`.
function trustedOperand(params: List<LabeledValue<Ty>>): Ty {
  return match params {
    [first, second, ..._] => match first.value {
      TList(item: element) => element,
      _ => second.value,
    },
    _ => THole,
  }
}

function trustedOperandUnknown(item: Ty): Pred {
  return match item {
    THole => Yes,
    TVar(name) => isSchemeVar(name: name),
    _ => No,
  }
}

function checkTrustedEquality(callee: Expr, params: List<LabeledValue<Ty>>, tenv: TypeEnv, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  let name = trustedEqualityMember(callee: callee, tenv: tenv)
  if (name == "") {
    return diags
  }
  let item = trustedOperand(params: params)
  return match incomparableAt(t: item, tenv: tenv) {
    None => diags,
    Some(at) => incomparableDiagnostic(shown: typeDisplay(t: item), at: at, context: "`==` / `!=` (`" + name + "` compares with `==`)", span: span, diags: diags),
  }
}

type NominalFields = NominalFields(vars: List<Ty>, fields: List<LabeledValue<Ty>>)

/// Leads with the type name's last character (`spreadKey`) so these
/// bindings do not crowd the bucket every `__uno_` metadata key shares.
function nominalFieldsKey(typeName: String): String {
  return spreadKey(key: "#fields:" + typeName)
}

function nominalDeclaration(name: String, tenv: TypeEnv): Option<NominalFields> {
  return match lookupTy(tenv: tenv, name: nominalFieldsKey(typeName: name)) {
    TFun(params: fields, ret: shape) => Some(NominalFields(vars: match shape { TApplied(name: _, args: vars) => vars, _ => [] }, fields: fields)),
    _ => match lookupTy(tenv: tenv, name: typeSubsetName(typeName: name)) {
      TRecord(fields: members) => match members {
        [NamedValue(_, TNamed(parent)), ..._] => match nominalDeclaration(name: parent, tenv: tenv) {
          None => None,
          Some(declared) => {
            let constructors = recordFieldNames(fields: members)
            produce Some(NominalFields(vars: declared.vars, fields: list.reverse(of: list.fold(over: declared.fields, from: [], with: (kept: List<LabeledValue<Ty>>, field: LabeledValue<Ty>) =>
              if (subsetOwnsField(label: match field.label { Some(written) => written, None => "" }, constructors: constructors) == Yes) { produce list.prepend(item: field, onto: kept) } else { produce kept }))))
          },
        },
        _ => None,
      },
      _ => None,
    },
  }
}

function subsetOwnsField(label: String, constructors: List<String>): Pred {
  return match constructors {
    [] => No,
    [constructor, ...rest] => if (label == constructor || util.startsWith(s: label, prefix: constructor + ".") == Yes) {
      produce Yes
    } else {
      produce subsetOwnsField(label: label, constructors: rest)
    },
  }
}

function nominalFieldsAt(name: String, args: List<Ty>, tenv: TypeEnv): Option<List<LabeledValue<Ty>>> {
  return match nominalDeclaration(name: name, tenv: tenv) {
    None => None,
    Some(declared) => {
      let bindings = nominalArgumentBindings(vars: declared.vars, args: args, acc: [])
      produce Some(list.map(over: declared.fields, transform: (field: LabeledValue<Ty>) => LabeledValue(label: field.label, value: substituteOnce(ty: field.value, bindings: bindings))))
    },
  }
}

function nominalArgumentBindings(vars: List<Ty>, args: List<Ty>, acc: List<GenericBinding>): List<GenericBinding> {
  return match vars {
    [] => acc,
    [variable, ...restVars] => {
      let argument = match args { [first, ..._] => first, [] => THole }
      let restArgs = match args { [_, ...more] => more, [] => [] }
      produce nominalArgumentBindings(vars: restVars, args: restArgs, acc: match variable {
        TVar(name) => list.prepend(item: GenericBinding(name: name, ty: argument), onto: acc),
        _ => acc,
      })
    },
  }
}

/// A substituted argument is never rewritten again, so `T := T` cannot loop.
function substituteOnce(ty: Ty, bindings: List<GenericBinding>): Ty {
  return match ty {
    TVar(name) => match lookupGenericBinding(name: name, bindings: bindings) {
      Some(found) => found,
      None => ty,
    },
    TApplied(name: name, args: args) => TApplied(name: name, args: list.map(over: args, transform: (arg: Ty) => substituteOnce(ty: arg, bindings: bindings))),
    TOption(item: item) => TOption(item: substituteOnce(ty: item, bindings: bindings)),
    TResult(ok: ok, err: err) => TResult(ok: substituteOnce(ty: ok, bindings: bindings), err: substituteOnce(ty: err, bindings: bindings)),
    TAsyncResult(ok: ok, err: err) => TAsyncResult(ok: substituteOnce(ty: ok, bindings: bindings), err: substituteOnce(ty: err, bindings: bindings)),
    TList(item: item) => TList(item: substituteOnce(ty: item, bindings: bindings)),
    TRecord(fields: fields) => TRecord(fields: list.map(over: fields, transform: (field: NamedValue<Ty>) => NamedValue(name: field.name, value: substituteOnce(ty: field.value, bindings: bindings)))),
    TFun(params: params, ret: ret) => TFun(params: list.map(over: params, transform: (param: LabeledValue<Ty>) => LabeledValue(label: param.label, value: substituteOnce(ty: param.value, bindings: bindings))), ret: substituteOnce(ty: ret, bindings: bindings)),
    _ => ty,
  }
}

function bindNominalFields(module: Module, functions: List<ImportedFunction>, tenv: TypeEnv): TypeEnv {
  let grouped = list.fold(over: functions, from: NominalGroups(index: emptyIndex(), names: []), with: (groups: NominalGroups, fn: ImportedFunction) =>
    if (fn.isConstructor == Yes || fn.isShape == Yes || (fn.moduleAlias == "" && fn.isValue == No)) {
      produce match importedReturnTypeName(ret: fn.ret) {
        "" => groups,
        typeName => {
          let nominal = importedNominalName(moduleAlias: fn.moduleIdentity, name: typeName)
          let fields = list.map(over: fn.params, transform: (param: LabeledValue<TypeExpr>) => LabeledValue(
            label: Some(match param.label { Some(label) => fn.name + "." + label, None => fn.name }),
            value: importedTypeExprToTy(te: param.value, generics: fn.generics),
          ))
          produce match lookupTy(tenv: groups.index, name: spreadKey(key: nominal)) {
            TFun(params: known, ret: shape) => NominalGroups(
              index: bindTy(tenv: groups.index, name: spreadKey(key: nominal), ty: TFun(params: list.fold(over: fields, from: known, with: (acc: List<LabeledValue<Ty>>, field: LabeledValue<Ty>) => list.prepend(item: field, onto: acc)), ret: shape)),
              names: groups.names,
            ),
            _ => NominalGroups(
              index: bindTy(tenv: groups.index, name: spreadKey(key: nominal), ty: TFun(params: fields, ret: importedTypeExprToTy(te: fn.ret, generics: fn.generics))),
              names: list.prepend(item: nominal, onto: groups.names),
            ),
          }
        },
      }
    } else { produce groups })
  let imported = list.fold(over: grouped.names, from: tenv, with: (acc: TypeEnv, nominal: String) =>
    bindTy(tenv: acc, name: nominalFieldsKey(typeName: nominal), ty: lookupTy(tenv: grouped.index, name: spreadKey(key: nominal))))
  return list.fold(over: module.decls, from: imported, with: (acc: TypeEnv, decl: Decl) => match decl {
    DType(name: name, linear: _, generics: generics, ctors: ctors, exported: _, span: _) => bindTy(
      tenv: acc,
      name: nominalFieldsKey(typeName: name),
      ty: TFun(params: localNominalFields(ctors: ctors, generics: generics, tenv: acc), ret: match generics {
        [] => TNamed(name),
        _ => TApplied(name: name, args: list.map(over: generics, transform: (generic: String) => TVar(generic))),
      }),
    ),
    _ => acc,
  })
}

type NominalGroups = NominalGroups(index: TypeEnv, names: List<String>)

function localNominalFields(ctors: List<Ctor>, generics: List<String>, tenv: TypeEnv): List<LabeledValue<Ty>> {
  return list.reverse(of: list.fold(over: ctors, from: [], with: (fields: List<LabeledValue<Ty>>, ctor: Ctor) => match ctor {
    CtorNullary(name: _) => fields,
    CtorPayload(name: name, ty: payload) => list.prepend(item: LabeledValue(label: Some(name), value: teToTyInEnvWithGenerics(te: payload, generics: generics, tenv: tenv)), onto: fields),
    CtorShape(name: name, fields: shapeFields) => list.fold(over: shapeFields, from: fields, with: (acc: List<LabeledValue<Ty>>, field: CtorField) =>
      list.prepend(item: LabeledValue(label: Some(name + "." + field.name), value: teToTyInEnvWithGenerics(te: field.ty, generics: generics, tenv: tenv)), onto: acc)),
  }))
}

function cannotUnify(
  left: Ty,
  right: Ty,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return list.append(
    item: diag.error(
      code: "E0402",
      span: span,
      message: "cannot unify `" + tyName(t: left) + "` with `" + tyName(t: right) + "`",
    ),
    onto: diags,
  )
}

function requireBoolPair(
  left: Ty,
  right: Ty,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  if (tyHasToBoolInEnv(t: left, tenv: tenv) == Yes
    && tyHasToBoolInEnv(t: right, tenv: tenv) == Yes) {
    return diags
  } else {
    return cannotUnify(left: left, right: right, span: span, diags: diags)
  }
}

/// Compact selfhost resolution for the ambient R-TOBOOL surfaces. Bool is
/// identity and Option delegates to uno:option.toBool.
function tyHasToBool(t: Ty): Pred {
  return match t {
    TBool => Yes,
    TOption(item: _) => Yes,
    THole => Yes,
    _ => No,
  }
}

function tyHasToBoolInEnv(t: Ty, tenv: TypeEnv): Pred {
  if (tyHasToBool(t: t) == Yes) {
    return Yes
  } else {
    return match lookupUnaryProtocol(method: "toBool", subject: t, tenv: tenv) {
      TFun(params: _, ret: TBool) => Yes,
      _ => match lookupTy(tenv: tenv, name: "toBool") {
        TFun(params: [LabeledValue(_, subject), ..._], ret: TBool) => tyEq(a: subject, b: t),
        _ => No,
      },
    }
  }
}

function checkToBoolExpr(
  e: Expr,
  env: Env,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  let checked = checkExprStruct(
    e: e,
    env: env,
    tenv: tenv,
    expected: THole,
    diags: diags,
  )
  let found = synthExpr(e: e, tenv: tenv)
  if (tyHasToBoolInEnv(t: found, tenv: tenv) == Yes) {
    return checked
  } else {
    return list.append(
      item: diag.error(
        code: "E0401",
        span: exprSpan(e: e),
        message: "boolean context requires a type with `toBool`, found `"
          + tyName(t: found) + "`",
      ),
      onto: checked,
    )
  }
}

/// Branch-local flow facts for Option truthiness and explicit None tests.
/// Rebinding shadows the outer Option only in the proven-present branch.
function refineCondition(e: Expr, truthy: Pred, tenv: TypeEnv): TypeEnv {
  return match e {
    EVar(name: _, span: _) => if (truthy == Yes) {
      produce refinePresenceExpression(e: e, tenv: tenv)
    } else {
      produce tenv
    },
    EField(base: _, name: _, span: _) => if (truthy == Yes) {
      produce match knownExpressionKey(e: e, tenv: tenv) {
        Some(_) => refinePresenceExpression(e: e, tenv: tenv),
        None => tenv,
      }
    } else {
      produce tenv
    },
    EUnary(op: UNot, operand: operand, span: _) => refineCondition(
      e: operand,
      truthy: match truthy { Yes => No, No => Yes },
      tenv: tenv,
    ),
    EBinary(op: OpEq, left: left, right: right, span: _) => match optionNoneExpression(
      left: left,
      right: right,
    ) {
      Some(subject) => if (truthy == No && isOptionTy(ty: synthExpr(e: subject, tenv: tenv)) == Yes) {
        produce refinePresenceExpression(e: subject, tenv: tenv)
      } else {
        produce tenv
      },
      None => refineKnownComparison(
        equalOperator: Yes,
        left: left,
        right: right,
        truthy: truthy,
        tenv: tenv,
      ),
    },
    EBinary(op: OpNe, left: left, right: right, span: _) => match optionNoneExpression(
      left: left,
      right: right,
    ) {
      Some(subject) => if (truthy == Yes && isOptionTy(ty: synthExpr(e: subject, tenv: tenv)) == Yes) {
        produce refinePresenceExpression(e: subject, tenv: tenv)
      } else {
        produce tenv
      },
      None => refineKnownComparison(
        equalOperator: No,
        left: left,
        right: right,
        truthy: truthy,
        tenv: tenv,
      ),
    },
    EBinary(op: OpAnd, left: left, right: right, span: _) => if (truthy == Yes) {
      produce refineCondition(
        e: right,
        truthy: Yes,
        tenv: refineCondition(e: left, truthy: Yes, tenv: tenv),
      )
    } else {
      produce tenv
    },
    EBinary(op: OpOr, left: left, right: right, span: _) => if (truthy == No) {
      produce refineCondition(
        e: right,
        truthy: No,
        tenv: refineCondition(e: left, truthy: No, tenv: tenv),
      )
    } else {
      produce tenv
    },
    _ => tenv,
  }
}

function refineKnownComparison(
  equalOperator: Pred,
  left: Expr,
  right: Expr,
  truthy: Pred,
  tenv: TypeEnv,
): TypeEnv {
  return match variableAndInt(left: left, right: right, tenv: tenv) {
    None => tenv,
    Some(pair) => {
      let provesEqual = if (equalOperator == truthy) { produce Yes } else { produce No }
      let previous = lookupKnown(tenv: tenv, name: pair.name)
      let known = if (provesEqual == Yes) {
        produce KInt(value: pair.value)
      } else {
        produce match previous {
          KNotInts(values: values) => KNotInts(
            values: list.prepend(item: pair.value, onto: values),
          ),
          _ => KNotInts(values: [pair.value]),
        }
      }
      produce bindKnownFact(tenv: tenv, name: pair.name, expression: pair.expression, known: known)
    },
  }
}

type NameInt = NameInt(name: String, expression: Expr, value: Int)

function variableAndInt(left: Expr, right: Expr, tenv: TypeEnv): Option<NameInt> {
  return match knownExpressionKey(e: left, tenv: tenv) {
    Some(name) => match integerLiteralValue(e: right) {
      Some(value) => Some(NameInt(name: name, expression: left, value: value)),
      None => None,
    },
    None => match knownExpressionKey(e: right, tenv: tenv) {
      Some(name) => match integerLiteralValue(e: left) {
        Some(value) => Some(NameInt(name: name, expression: right, value: value)),
        None => None,
      },
      None => None,
    },
  }
}

function knownExpressionKey(e: Expr, tenv: TypeEnv): Option<String> {
  return match e {
    EVar(name: name, span: _) => Some(name),
    EField(base: base, name: field, span: _) => match base {
      EVar(name: root, span: _) => match lookupBindingIdentityNative(binds: typeBindsForName(tenv: tenv, name: root), name: root) {
        None => None,
        Some(identity) => Some("__uno_known_field_$" + util.intToString(n: identity) + "$" + root + "$" + field),
      },
      _ => match knownExpressionKey(e: base, tenv: tenv) {
        Some(prefix) => Some(prefix + "$" + field),
        None => None,
      },
    },
    _ => None,
  }
}


function isOptionTy(ty: Ty): Pred {
  return match ty {
    TOption(item: _) => Yes,
    _ => No,
  }
}

function refinePresenceExpression(e: Expr, tenv: TypeEnv): TypeEnv {
  let subject = synthExpr(e: e, tenv: tenv)
  let constructor = match subject {
    TOption(item: _) => Some("Some"),
    TNamed(typeName) => match lookupKnown(tenv: tenv, name: presenceToBoolKey(typeName: typeName)) {
      KStr(_) => match lookupKnown(tenv: tenv, name: presenceTypeName(typeName: typeName)) {
        KStr(name) => Some(name),
        _ => None,
      },
      _ => None,
    },
    _ => None,
  }
  return match constructor {
    None => tenv,
    Some(name) => refinePayloadExpression(e: e, constructorName: name, subject: subject, tenv: tenv),
  }
}

function refinePayloadExpression(e: Expr, constructorName: String, subject: Ty, tenv: TypeEnv): TypeEnv {
  return match knownExpressionKey(e: e, tenv: tenv) {
    None => tenv,
    Some(key) => match constructorPatternSignature(name: constructorName, ty: subject, tenv: tenv) {
      Ok(NamedValue(name, [parameter])) => {
        let previous = if (hasTyBinding(tenv: tenv, name: key) == Yes) {
          produce lookupBindingState(tenv: tenv, name: key)
        } else { produce DirectBinding(ty: subject) }
        let previousIdentity = lookupBindingIdentityNative(binds: typeBindsForName(tenv: tenv, name: key), name: key)
        produce bindTypeBinding(tenv: tenv, binding: TypeBind(
          name: key,
          state: PayloadBinding(source: previous, constructor: NamedValue(name: name, value: parameter)),
          known: KUnknown,
          undeterminedParam: No,
          identity: match previousIdentity { None => tenv.nextIdentity, Some(identity) => identity },
        ), nextIdentity: match previousIdentity { None => advanceCallIndex(index: tenv.nextIdentity), Some(_) => tenv.nextIdentity })
      },
      _ => tenv,
    },
  }
}

function optionNoneExpression(left: Expr, right: Expr): Option<Expr> {
  return match left {
    EVar(name: "None", span: _) => Some(right),
    _ => match right { EVar(name: "None", span: _) => Some(left), _ => None },
  }
}

function checkProvenZero(
  e: Expr,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match e {
    EInt(value: 0, span: _) => list.append(
      item: diag.errorHint(
        code: "E0413",
        span: span,
        message: "division or remainder by a proven-zero divisor",
        hint: "use a nonzero divisor or handle zero before dividing",
      ),
      onto: diags,
    ),
    EFloat(value: value, span: _) => if (value == "0.0" || value == "-0.0") {
      produce list.append(
        item: diag.errorHint(
          code: "E0413",
          span: span,
          message: "division or remainder by a proven-zero divisor",
          hint: "use a nonzero divisor or handle zero before dividing",
        ),
        onto: diags,
      )
    } else {
      produce diags
    },
    EVar(name: name, span: _) => match lookupKnown(tenv: tenv, name: name) {
      KInt(value: 0) => list.append(
        item: diag.errorHint(
          code: "E0413",
          span: span,
          message: "division or remainder by a proven-zero divisor",
          hint: "use a nonzero divisor or handle zero before dividing",
        ),
        onto: diags,
      ),
      _ => diags,
    },
    _ => diags,
  }
}

function checkExprs(
  items: List<Expr>,
  env: Env,
  tenv: TypeEnv,
  expected: Ty,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return checkExprsInRegion(items: items, env: env, tenv: tenv, expected: expected, produced: THole, valueTail: No, diags: diags)
}

/// `let _: T = e` states the type it drops. The annotation stands in for a type
/// that `e` leaves open, unless `e` already has an error of its own.
function checkDiscardedLet(value: Expr, annotation: Option<TypeExpr>, tenv: TypeEnv, before: List<Diagnostic>, diags: List<Diagnostic>): List<Diagnostic> {
  return match annotation {
    Some(ty) => if (synthExpr(e: value, tenv: tenv) == THole && diagnosticCount(items: before) == diagnosticCount(items: diags)) {
      produce checkDiscardedType(discarded: teToTyInEnv(te: ty, tenv: tenv), span: exprSpan(e: value), tenv: tenv, diags: diags)
    } else {
      produce checkDiscardedValue(e: value, tenv: tenv, diags: diags)
    },
    None => checkDiscardedValue(e: value, tenv: tenv, diags: diags),
  }
}

/// R-NO-DISCARD (E0423): evaluating an expression only for its effects may drop
/// nothing but `void`, or `Never`, which has no value. An unresolved type already
/// has its own diagnostic, and a dropped linear value is R-LINEAR's E0419.
function checkDiscardedValue(e: Expr, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  return checkDiscardedType(discarded: synthExpr(e: e, tenv: tenv), span: exprSpan(e: e), tenv: tenv, diags: diags)
}

function checkDiscardedType(discarded: Ty, span: Span, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  return match discarded {
    TUnit | TNever | THole => diags,
    _ => if (tyIsLinear(ty: discarded, names: linearNamesInEnv(tenv: tenv)) == Yes) {
      produce diags
    } else {
      produce list.append(
        item: diag.errorHint(
          code: "E0423",
          span: span,
          message: "value of type `" + typeDisplay(t: discarded) + "` is discarded",
          hint: match discarded {
            TResult(ok: _, err: _) => "handle both outcomes with `match`, or propagate the error with `try`",
            TAsyncResult(ok: _, err: _) => "`await` the task and handle its `Result`",
            _ => "only `void` and `Never` may be discarded (R-NO-DISCARD); use the value or handle it with `match` (`let _ = …` does not make a discard legal)",
          },
        ),
        onto: diags,
      )
    },
  }
}

function checkExprsInRegion(
  items: List<Expr>,
  env: Env,
  tenv: TypeEnv,
  expected: Ty,
  produced: Ty,
  valueTail: Pred,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match items {
    [] => diags,
    [e, ...rest] => match e {
      ELet(name: name, linear: _, ty: ty, value: value, span: span) => {
        let d1 = match ty {
          None => diags,
          Some(t) => checkKeyTypes(ty: teToTyInEnv(te: t, tenv: tenv), span: span, tenv: tenv, diags: checkTypeExpr(ty: t, span: span, env: env, diags: diags)),
        }
        let want = match ty {
          None => THole,
          Some(t) => teToTyInEnv(te: t, tenv: tenv),
        }
        let dValue = namesShadowModule(names: [name], span: span, tenv: tenv, diags: d1)
        let dTyped = checkExpr(e: value, env: env, tenv: tenv, expected: want, diags: dValue)
        let got = synthExpr(e: value, tenv: tenv)
        let dStored = if (storageHoldsAnonymousRecord(t: got) == Yes && match value {
          EList(items: _, span: _) | EDict(entries: _, span: _) => false,
          _ => true,
        }) {
          produce recordRestError(span: span, diags: dTyped)
        } else {
          produce dTyped
        }
        let tyB = match ty {
          Some(t) => functionLabelsFromValue(annotated: teToTyInEnv(te: t, tenv: tenv), value: got),
          None => got,
        }
        let envB = if (name == "_") {
          produce env
        } else {
          produce bind(name: name, env: env)
        }
        let tenvB = if (name == "_") {
          produce tenv
        } else {
          produce bindTyKnown(
            tenv: tenv,
            name: name,
            ty: tyB,
            known: knownExpr(e: value, tenv: tenv),
          )
        }
        produce checkExprsInRegion(
          items: rest,
          env: envB,
          tenv: tenvB,
          expected: expected,
          produced: produced,
          valueTail: valueTail,
          diags: if (name == "_") { produce checkDiscardedLet(value: value, annotation: ty, tenv: tenv, before: dValue, diags: dStored) } else { produce dStored },
        )
      },
      ELetPattern(pat: pat, value: value, span: span) => {
        let valueTy = synthExpr(e: value, tenv: tenv)
        let checked = checkExpr(
          e: value,
          env: env,
          tenv: tenv,
          expected: THole,
          diags: namesBindOnce(names: captureBoundPattern(pat: pat, bound: []), span: span, tenv: tenv, diags: checkLetPattern(
            pat: pat,
            value: value,
            ty: valueTy,
            tenv: tenv,
            diags: diags,
            span: span,
          ),
        ))
        produce checkExprsInRegion(
          items: rest,
          env: bindPattern(pat: pat, env: env),
          tenv: bindPatternTy(pat: pat, ty: valueTy, tenv: tenv),
          expected: expected,
          produced: produced,
          valueTail: valueTail,
          diags: checked,
        )
      },
      _ => {
        // A function result is introduced only by `return`; a bare final
        // expression does not implicitly become the function result.
        let want = match e {
          EReturn(inner: _, span: _) => match expected {
            THole => lookupTy(tenv: tenv, name: "__uno_enclosing_return_type"),
            _ => expected,
          },
          EProduce(inner: _, span: _) => produced,
          EMatch(scrut: _, arms: _, span: _) => valueTail == Yes && rest == [] ? produced : THole,
          _ => THole,
        }
        let tail = valueTail == Yes && rest == [] ? Yes : No
        let d1 = match e {
          EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) =>
            checkIfBranches(cond: cond, thenItems: thenItems, elseItems: elseItems, env: env, tenv: tenv, produced: produced, valueTail: tail, diags: diags),
          EBlock(items: items, span: _) =>
            checkExprsInRegion(items: items, env: env, tenv: tenv, expected: expected, produced: produced, valueTail: tail, diags: diags),
          EMatch(scrut: scrut, arms: arms, span: span) => if (want == THole) {
            produce checkMatchExpr(scrut: scrut, pats: arms, span: span, env: env, tenv: tenv, expected: THole, valueUsed: tail, diags: diags)
          } else {
            produce checkExpr(e: e, env: env, tenv: tenv, expected: want, diags: diags)
          },
          EReturn(inner: _, span: _) | EProduce(inner: _, span: _) =>
            checkExpr(e: e, env: env, tenv: tenv, expected: want, diags: diags),
          _ => {
            let checked = checkExpr(e: e, env: env, tenv: tenv, expected: want, diags: diags)
            produce if (tail == Yes) { produce checked } else { produce checkDiscardedValue(e: e, tenv: tenv, diags: checked) }
          },
        }
        // `produce` leaves its value region; only a bare `produce` is unconditional here.
        let dReachable = match e {
          EProduce(inner: _, span: _) => match rest {
            [] => d1,
            [next, ..._] => list.append(item: diag.errorHint(
              code: "E0412",
              span: exprSpan(e: next),
              message: "unreachable code after `produce`",
              hint: "`produce` leaves the value region; remove the following statements or move them before it",
            ), onto: d1),
          },
          _ => d1,
        }
        let nextTenv = fallthroughTypeEnv(e: e, tenv: tenv)
        produce checkExprsInRegion(
          items: rest,
          env: env,
          tenv: nextTenv,
          expected: expected,
          produced: produced,
          valueTail: valueTail,
          diags: dReachable,
        )
      },
    },
  }
}

function checkExpr(
  e: Expr,
  env: Env,
  tenv: TypeEnv,
  expected: Ty,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  if (expected == THole) {
    return checkExprStruct(e: e, env: env, tenv: tenv, expected: expected, diags: diags)
  }
  let got = match e {
    EReturn(inner: inner, span: _) => synthExpr(e: inner, tenv: tenv),
    _ => synthExpr(e: e, tenv: tenv),
  }
  let d0 = checkExprStruct(e: e, env: env, tenv: tenv, expected: expected, diags: checkLinearSchemeCoercion(value: e, got: got, expected: expected, tenv: tenv, diags: diags))
  return match expected {
    THole => d0,
    _ => if (checksContextualType(e: e, expected: expected) == Yes) {
      produce d0
    } else { produce match got {
      THole => d0,
      _ => if (tyEq(a: expected, b: got) == Yes
        || tyIsNever(ty: got) == Yes
        || literalFitsExpected(e: e, expected: expected) == Yes
        // `toBool` truthiness belongs only to condition positions; a stored or passed
        // `Bool` is never converted implicitly.
        || subsetAccepts(expected: expected, got: got, e: e, tenv: tenv) == Yes
        || asyncReturnAcceptsTask(e: e, expected: expected, got: got, tenv: tenv) == Yes) {
        produce d0
      } else {
        let mismatchCode = match e {
          EReturn(inner: inner, span: _) => match inner {
            EIf(cond: _, thenItems: _, elseItems: _, span: _) => "E0401",
            EMatch(scrut: _, arms: _, span: _) => "E0401",
            EBlock(items: _, span: _) => "E0401",
            _ => "E0841",
          },
          EProduce(inner: _, span: _) => "E0412",
          _ => "E0401",
        }
        let mismatchKind = match e {
          EReturn(inner: _, span: _) => "return type mismatch",
          EProduce(inner: _, span: _) => "produce type mismatch",
          _ => "type mismatch",
        }
        let mismatchMessage = match integerLiteralValue(e: e) {
          Some(value) => match expected {
            TNamed(name) => if (isIntegerTy(t: expected) == Yes) {
              produce "integer literal " + util.intToString(n: value)
                + " is out of range for `" + name + "`"
            } else {
              produce mismatchKind + ": expected `" + tyName(t: expected)
                + "`, found `" + tyName(t: got) + "`"
            },
            _ => mismatchKind + ": expected `" + tyName(t: expected)
              + "`, found `" + tyName(t: got) + "`",
          },
          None => mismatchKind + ": expected `" + tyName(t: expected)
            + "`, found `" + tyName(t: got) + "`",
        } + nominalIdentityNote(expected: expected, got: got)
        produce list.append(
          item: diag.error(
            code: mismatchCode,
            span: exprSpan(e: e),
            message: mismatchMessage,
          ),
          onto: d0,
        )
      },
    } },
  }
}

function checksContextualType(e: Expr, expected: Ty): Pred {
  return match valueExprOf(e: e) {
    EIf(cond: _, thenItems: _, elseItems: _, span: _)
    | ETernary(cond: _, thenExpr: _, elseExpr: _, span: _)
    | EMatch(scrut: _, arms: _, span: _)
    | EBlock(items: _, span: _) => Yes,
    EList(items: _, span: _) => match expected { TList(item: _) => Yes, _ => No },
    EDict(entries: _, span: _) => match expected {
      TApplied(name: "uno:dict::Dict", args: [_, _]) => Yes,
      _ => No,
    },
    _ => No,
  }
}

/// Both backends flatten it (JS `return promise`, POSIX tasks are direct values).
function asyncReturnAcceptsTask(e: Expr, expected: Ty, got: Ty, tenv: TypeEnv): Pred {
  return match e {
    EReturn(inner: _, span: _) => match expected {
      TResult(ok: ok, err: err) => match got {
        TAsyncResult(ok: _, err: _) => if (bodyContext(tenv: tenv) == asyncBodyContext()) {
          produce tyEq(a: TAsyncResult(ok: ok, err: err), b: got)
        } else { produce No },
        _ => No,
      },
      _ => No,
    },
    _ => No,
  }
}

function literalFitsExpected(e: Expr, expected: Ty): Pred {
  return match integerLiteralValue(e: e) {
    None => No,
    Some(value) => match expected {
      TNamed(name) => integerInNamedRange(value: value, name: name),
      _ => No,
    },
  }
}

function integerLiteralValue(e: Expr): Option<Int> {
  return match valueExprOf(e: e) {
    EInt(value: value, span: _) => Some(value),
    EUnary(op: UNeg, operand: EInt(value: value, span: _), span: _) => match 0 - value {
      Ok(negative) => Some(negative),
      Err(_) => None,
    },
    _ => None,
  }
}

function integerInNamedRange(value: Int, name: String): Pred {
  if (name == "UInt") {
    return if (value >= 0 && value <= 9007199254740991) { produce Yes } else { produce No }
  } else if (name == "U8") {
    return if (value >= 0 && value <= 255) { produce Yes } else { produce No }
  } else if (name == "U16") {
    return if (value >= 0 && value <= 65535) { produce Yes } else { produce No }
  } else if (name == "U32") {
    return if (value >= 0 && value <= 4294967295) { produce Yes } else { produce No }
  } else if (name == "I8") {
    return if (value >= -128 && value <= 127) { produce Yes } else { produce No }
  } else if (name == "I16") {
    return if (value >= -32768 && value <= 32767) { produce Yes } else { produce No }
  } else if (name == "I32") {
    return if (value >= -2147483648 && value <= 2147483647) { produce Yes } else { produce No }
  } else {
    return No
  }
}

function subsetAccepts(expected: Ty, got: Ty, e: Expr, tenv: TypeEnv): Pred {
  if (parentAcceptsSubset(expected: expected, got: got, tenv: tenv) == Yes) {
    return Yes
  } else {
    return match expected {
    TNamed(subsetName) => match lookupTy(
      tenv: tenv,
      name: typeSubsetName(typeName: subsetName),
    ) {
      TRecord(fields: parents) => match parents {
        [] => No,
        [NamedValue(_, parent), ..._] => if (tyEq(a: parent, b: got) == Yes) {
          produce match constructorNameOfExpr(e: e) {
            None => No,
            Some(constructor) => nameInEnv(name: constructor, names: recordFieldNames(fields: parents)),
          }
        } else {
          produce No
        },
      },
      _ => No,
    },
      _ => No,
    }
  }
}

function parentAcceptsSubset(expected: Ty, got: Ty, tenv: TypeEnv): Pred {
  return match got {
    TNamed(subsetName) => match lookupTy(
      tenv: tenv,
      name: typeSubsetName(typeName: subsetName),
    ) {
      TRecord(fields: [NamedValue(_, parent), ..._]) => tyEq(a: expected, b: parent),
      _ => No,
    },
    _ => No,
  }
}

function constructorNameOfExpr(e: Expr): Option<String> {
  return match e {
    EVar(name: name, span: _) => if (util.isUpperIdent(name: name) == Yes) {
      produce Some(name)
    } else {
      produce None
    },
    ECall(callee: EVar(name: name, span: _), args: _, span: _) =>
      if (util.isUpperIdent(name: name) == Yes) { produce Some(name) } else { produce None },
    EReturn(inner: inner, span: _) => constructorNameOfExpr(e: inner),
    EProduce(inner: inner, span: _) => constructorNameOfExpr(e: inner),
    _ => None,
  }
}

function checkIfValueCoverage(cond: Expr, thenItems: List<Expr>, elseItems: List<Expr>, span: Span, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  let checked = checkValueBlock(items: thenItems, span: span, tenv: refineCondition(e: cond, truthy: Yes, tenv: tenv), diags: diags)
  return match elseItems {
    [] => list.append(item: diag.errorHint(
      code: "E0401",
      span: span,
      message: "value-producing `if` requires an `else` branch",
      hint: "add `else { produce <expr> }` so every value path produces",
    ), onto: checked),
    _ => checkValueBlock(items: elseItems, span: span, tenv: refineCondition(e: cond, truthy: No, tenv: tenv), diags: checked),
  }
}

function checkValueBlock(
  items: List<Expr>,
  span: Span,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  let dReturns = checkReturnsInValue(items: items, diags: diags)
  if (blockAlwaysProduces(items: items, tenv: tenv) == Yes) {
    return dReturns
  }
  return list.append(
    item: diag.errorHint(
      code: "E0412",
      span: span,
      message: "expression block `{ … }` must `produce` on every path",
      hint: "write `produce <expr>` on every value path",
    ),
    onto: dReturns,
  )
}

function blockAlwaysProduces(items: List<Expr>, tenv: TypeEnv): Pred {
  return blockProduces(items: items, tenv: tenv, tail: Yes)
}

function blockProduces(items: List<Expr>, tenv: TypeEnv, tail: Pred): Pred {
  return match items {
    [] => No,
    [last] => itemProduces(e: last, tenv: tenv, tail: tail),
    [item, ...rest] => if (itemProduces(e: item, tenv: tenv, tail: No) == Yes) {
      produce Yes
    } else {
      produce blockProduces(items: rest, tenv: blockBindingTypeEnv(e: item, tenv: tenv), tail: tail)
    },
  }
}

function itemProduces(e: Expr, tenv: TypeEnv, tail: Pred): Pred {
  return match e {
    EProduce(inner: _, span: _) | EReturn(inner: _, span: _) | EPanic(inner: _, span: _) => Yes,
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) =>
      if (blockProduces(items: thenItems, tenv: refineCondition(e: cond, truthy: Yes, tenv: tenv), tail: tail) == Yes
        && blockProduces(items: elseItems, tenv: refineCondition(e: cond, truthy: No, tenv: tenv), tail: tail) == Yes) {
        produce Yes
      } else {
        produce No
      },
    EMatch(scrut: _, arms: _, span: _) => if (tail == Yes) {
      produce valueExprCovers(e: e, tenv: tenv)
    } else {
      produce tyIsNever(ty: synthExpr(e: e, tenv: tenv))
    },
    EBlock(items: items, span: _) => blockProduces(items: items, tenv: tenv, tail: tail),
    ECall(callee: _, args: _, span: _) => tyIsNever(ty: synthExpr(e: e, tenv: tenv)),
    _ => No,
  }
}

function valueExprCovers(e: Expr, tenv: TypeEnv): Pred {
  return match e {
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) =>
      if (blockAlwaysProduces(items: thenItems, tenv: refineCondition(e: cond, truthy: Yes, tenv: tenv)) == Yes
        && blockAlwaysProduces(items: elseItems, tenv: refineCondition(e: cond, truthy: No, tenv: tenv)) == Yes) {
        produce Yes
      } else {
        produce No
      },
    EMatch(scrut: scrut, arms: arms, span: _) => match arms {
      [] => No,
      _ => allArmValuesCover(scrut: scrut, arms: arms, scrutTy: synthExpr(e: scrut, tenv: tenv), tenv: tenv),
    },
    EBlock(items: items, span: _) => blockAlwaysProduces(items: items, tenv: tenv),
    _ => Yes,
  }
}

function allArmValuesCover(scrut: Expr, arms: List<MatchArm>, scrutTy: Ty, tenv: TypeEnv): Pred {
  return match arms {
    [] => Yes,
    [MatchArm(pattern: pat, guard: guard, body: body), ...rest] => if (
      valueExprCovers(e: body, tenv: guardedMatchArmEnv(scrut: scrut, pat: pat, guard: guard, scrutTy: scrutTy, tenv: tenv)) == Yes
    ) {
      produce allArmValuesCover(scrut: scrut, arms: rest, scrutTy: scrutTy, tenv: tenv)
    } else { produce No },
  }
}

/// Block readers must introduce each binding before reading the remaining
/// statements. Otherwise an outer declaration can supply the type of a local
/// value during result synthesis, generic inference, or produce validation.
function fallthroughTypeEnv(e: Expr, tenv: TypeEnv): TypeEnv {
  return match e {
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => if (
      blockAlwaysReturns(items: thenItems) == Yes && blockAlwaysReturns(items: elseItems) == No
    ) {
      produce refineCondition(e: cond, truthy: No, tenv: tenv)
    } else if (blockAlwaysReturns(items: thenItems) == No && blockAlwaysReturns(items: elseItems) == Yes) {
      produce refineCondition(e: cond, truthy: Yes, tenv: tenv)
    } else { produce tenv },
    _ => tenv,
  }
}

function shortCircuitRightTypeEnv(op: BinOp, left: Expr, tenv: TypeEnv): TypeEnv {
  return match op {
    OpAnd => refineCondition(e: left, truthy: Yes, tenv: tenv),
    OpOr => refineCondition(e: left, truthy: No, tenv: tenv),
    _ => tenv,
  }
}

function blockBindingTypeEnv(e: Expr, tenv: TypeEnv): TypeEnv {
  return match e {
    ELet(name: name, linear: _, ty: annotation, value: value, span: _) =>
      if (name == "_") {
        produce tenv
      } else {
        produce bindTyKnown(
          tenv: tenv,
          name: name,
          ty: match annotation {
            Some(ty) => teToTyInEnv(te: ty, tenv: tenv),
            None => synthExpr(e: value, tenv: tenv),
          },
          known: knownExpr(e: value, tenv: tenv),
        )
      },
    ELetPattern(pat: pat, value: value, span: _) => bindPatternTy(
      pat: pat,
      ty: synthExpr(e: value, tenv: tenv),
      tenv: tenv,
    ),
    _ => fallthroughTypeEnv(e: e, tenv: tenv),
  }
}

function matchArmTypeEnv(scrut: Expr, pat: Pattern, scrutTy: Ty, tenv: TypeEnv): TypeEnv {
  return bindPatternTy(
    pat: pat,
    ty: scrutTy,
    tenv: refineScrutineePattern(scrut: scrut, pat: pat, scrutTy: scrutTy, tenv: tenv),
  )
}

function producedTypes(items: List<Expr>, tenv: TypeEnv, tail: Pred, acc: List<Ty>): List<Ty> {
  return match items {
    [] => acc,
    [item] => producedExprTypes(e: item, tenv: tenv, tail: tail, acc: acc),
    [item, ...rest] => producedTypes(
      items: rest,
      tenv: blockBindingTypeEnv(e: item, tenv: tenv),
      tail: tail,
      acc: producedExprTypes(e: item, tenv: tenv, tail: No, acc: acc),
    ),
  }
}

function producedExprTypes(e: Expr, tenv: TypeEnv, tail: Pred, acc: List<Ty>): List<Ty> {
  return match e {
    EProduce(inner: inner, span: _) => list.prepend(item: synthExpr(e: inner, tenv: tenv), onto: acc),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => producedTypes(
      items: elseItems,
      tenv: refineCondition(e: cond, truthy: No, tenv: tenv),
      tail: tail,
      acc: producedTypes(items: thenItems, tenv: refineCondition(e: cond, truthy: Yes, tenv: tenv), tail: tail, acc: acc),
    ),
    EMatch(scrut: scrut, arms: arms, span: _) => if (tail == Yes) {
      produce matchBodyTypes(scrut: scrut, arms: arms, scrutTy: synthExpr(e: scrut, tenv: tenv), tenv: tenv, acc: acc)
    } else { produce acc },
    EBlock(items: items, span: _) => producedTypes(items: items, tenv: tenv, tail: tail, acc: acc),
    _ => acc,
  }
}

function joinProducedTypes(items: List<Expr>, tenv: TypeEnv, found: Ty): Option<Ty> {
  return joinTypeValues(types: list.reverse(of: producedTypes(items: items, tenv: tenv, tail: Yes, acc: [])), tenv: tenv, found: found)
}

/// The operand of a `produce`, with the bindings in scope there.
type ProducedValue = ProducedValue(value: Expr, tenv: TypeEnv)

/// Every value a statement-position `match` arm produces, last first. A nested
/// `match` is a statement of the arm, and its arms are regions of their own.
function armProducedValues(items: List<Expr>, tenv: TypeEnv, acc: List<ProducedValue>): List<ProducedValue> {
  return match items {
    [] => acc,
    [item, ...rest] => armProducedValues(
      items: rest,
      tenv: blockBindingTypeEnv(e: item, tenv: tenv),
      acc: match item {
        EProduce(inner: inner, span: _) => list.prepend(item: ProducedValue(value: inner, tenv: tenv), onto: acc),
        EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => armProducedValues(
          items: elseItems,
          tenv: refineCondition(e: cond, truthy: No, tenv: tenv),
          acc: armProducedValues(items: thenItems, tenv: refineCondition(e: cond, truthy: Yes, tenv: tenv), acc: acc),
        ),
        EBlock(items: nested, span: _) => armProducedValues(items: nested, tenv: tenv, acc: acc),
        _ => acc,
      },
    ),
  }
}

/// `produce` in a statement-position `match` arm gives the arm a value that
/// nothing reads, so R-NO-DISCARD applies to it too.
function checkArmProduces(body: Expr, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  return list.fold(
    over: list.reverse(of: armProducedValues(items: [body], tenv: tenv, acc: [])),
    from: diags,
    with: (found: List<Diagnostic>, produced: ProducedValue) => checkDiscardedValue(e: produced.value, tenv: produced.tenv, diags: found),
  )
}

function joinProducedExpr(e: Expr, tenv: TypeEnv, found: Ty): Option<Ty> {
  return joinTypeValues(types: list.reverse(of: producedExprTypes(e: e, tenv: tenv, tail: Yes, acc: [])), tenv: tenv, found: found)
}

function guardedMatchArmEnv(scrut: Expr, pat: Pattern, guard: Option<Expr>, scrutTy: Ty, tenv: TypeEnv): TypeEnv {
  let armEnv = matchArmTypeEnv(scrut: scrut, pat: pat, scrutTy: scrutTy, tenv: tenv)
  return match guard {
    Some(condition) => refineCondition(e: condition, truthy: Yes, tenv: armEnv),
    None => armEnv,
  }
}

function checkReturnsInValue(
  items: List<Expr>,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match items {
    [] => diags,
    [item, ...rest] => checkReturnsInValue(
      items: rest,
      diags: checkReturnInValueExpr(e: item, diags: diags),
    ),
  }
}

function checkReturnInValueExpr(e: Expr, diags: List<Diagnostic>): List<Diagnostic> {
  return match e {
    EReturn(inner: _, span: span) => list.append(
      item: diag.errorHint(
        code: "E0841",
        span: span,
        message: "`return` is not legal inside an expression block (value region)",
        hint: "use `produce <expr>` to yield the block's value",
      ),
      onto: diags,
    ),
    EIf(cond: _, thenItems: thenItems, elseItems: elseItems, span: _) => {
      let d1 = checkReturnsInValue(items: thenItems, diags: diags)
      produce checkReturnsInValue(items: elseItems, diags: d1)
    },
    EMatch(scrut: _, arms: bodies, span: _) =>
      checkReturnsInBodies(bodies: armBodies(arms: bodies), diags: diags),
    EBlock(items: items, span: _) => checkReturnsInValue(items: items, diags: diags),
    _ => diags,
  }
}

function checkReturnsInBodies(
  bodies: List<Expr>,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match bodies {
    [] => diags,
    [body, ...rest] => checkReturnsInBodies(
      bodies: rest,
      diags: checkReturnInValueExpr(e: body, diags: diags),
    ),
  }
}

function exprSpan(e: Expr): Span {
  return match e {
    EInt(value: _, span: s) => s,
    EFloat(value: _, span: s) => s,
    EBool(value: _, span: s) => s,
    EStr(value: _, span: s) => s,
    ETemplate(tag: _, head: _, interpolations: _, span: s) => s,
    EVar(name: _, span: s) => s,
    ECall(callee: _, args: _, span: s) => s,
    EBinary(op: _, left: _, right: _, span: s) => s,
    EUnary(op: _, operand: _, span: s) => s,
    EExternBorrowAtBytes(storage: _, offset: _, span: s) => s,
    EIf(cond: _, thenItems: _, elseItems: _, span: s) => s,
    ETernary(cond: _, thenExpr: _, elseExpr: _, span: s) => s,
    EMatch(scrut: _, arms: _, span: s) => s,
    EBlock(items: _, span: s) => s,
    ELet(name: _, linear: _, ty: _, value: _, span: s) => s,
    ELetPattern(pat: _, value: _, span: s) => s,
    ELambda(params: _, body: _, span: s) => s,
    EList(items: _, span: s) => s,
    ERecord(fields: _, span: s) => s,
    EDict(entries: _, span: s) => s,
    EField(base: _, name: _, span: s) => s,
    EOptionalField(base: _, name: _, span: s) => s,
    EIndex(base: _, index: _, span: s) => s,
    EPipe(op: _, subject: _, stage: _, span: s) => s,
    ETry(inner: _, span: s) => s,
    EAwait(inner: _, span: s) => s,
    EReturn(inner: _, span: s) => s,
    EProduce(inner: _, span: s) => s,
    EPanic(inner: _, span: s) => s,
    EInspect(inner: _, span: s) => s,
  }
}

function synthExpr(e: Expr, tenv: TypeEnv): Ty {
  return match e {
    EInt(value: _, span: _) => TInt,
    EFloat(value: _, span: _) => TFloat,
    EBool(value: _, span: _) => TBool,
    EStr(value: _, span: _) => TStr,
    ETemplate(tag: tag, head: head, interpolations: holes, span: span) => match tag {
      None => TStr,
      Some(callee) => synthExpr(e: ECall(callee: callee, args: templateCallArguments(callee: callee, head: head, interpolations: holes, span: span, tenv: tenv), span: span), tenv: tenv),
    },
    EVar(name: name, span: _) => if (name == "true" || name == "false") {
      produce TBool
    } else if (name == "None") {
      produce TOption(item: THole)
    } else {
      produce lookupTy(tenv: tenv, name: name)
    },
    ECall(callee: callee, args: vals, span: _) =>
      match synthCallCallee(callee: callee, vals: vals, tenv: tenv) {
        TFun(params: _, ret: ret) => ret,
        _ => if (vals == [] && nullaryConstructorCall(callee: callee, tenv: tenv) == Yes) {
          produce synthExpr(e: callee, tenv: tenv)
        } else { produce match callee {
          EVar(name: name, span: _) => if (name == "Some") {
            produce TOption(item: firstExprType(items: argumentValues(args: vals), tenv: tenv))
          } else if (name == "Ok") {
            produce TResult(ok: firstExprType(items: argumentValues(args: vals), tenv: tenv), err: THole)
          } else if (name == "Err") {
            produce TResult(ok: THole, err: firstExprType(items: argumentValues(args: vals), tenv: tenv))
          } else {
            produce THole
          },
          EField(base: EVar(name: moduleName, span: _), name: functionName, span: _) =>
            if (moduleName == "set" && functionName == "from") {
              produce TApplied(name: "uno:set::Set", args: [THole])
            } else if (moduleName == "dict"
              && (functionName == "from"
                || functionName == "empty"
                || functionName == "insert")) {
              produce TApplied(name: "uno:dict::Dict", args: [THole, THole])
            } else {
              produce THole
            },
          _ => THole,
        } },
      },
    EBinary(op: op, left: left, right: right, span: _) => match op {
      OpEq => TBool,
      OpNe => TBool,
      OpLt => TBool,
      OpLe => TBool,
      OpGt => TBool,
      OpGe => TBool,
      OpAnd => TBool,
      OpOr => TBool,
      OpCoalesce => synthCoalesceType(left: left, right: right, tenv: tenv),
      _ => synthArithmeticType(op: op, left: left, right: right, tenv: tenv),
    },
    EUnary(op: op, operand: operand, span: _) => match op {
      UNot => TBool,
      UNeg => synthNegType(operand: operand, tenv: tenv),
      UBorrow => synthExpr(e: operand, tenv: tenv),
    },
    EExternBorrowAtBytes(storage: storage, offset: _, span: _) =>
      synthExpr(e: storage, tenv: tenv),
    EReturn(inner: _, span: _) => TNever,
    EProduce(inner: inner, span: _) => synthExpr(e: inner, tenv: tenv),
    EIf(cond: _, thenItems: _, elseItems: _, span: _) => match joinProducedExpr(e: e, tenv: tenv, found: TNever) {
      // No produced rvalue is not by itself evidence that execution stops.
      Some(TNever) => itemProduces(e: e, tenv: tenv, tail: No) == Yes ? TNever : TUnit,
      joined => joinedTypeOrHole(joined: joined),
    },
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) => joinedTypeOrHole(joined: joinTernaryTypes(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, tenv: tenv)),
    EMatch(scrut: scrut, arms: pats, span: _) =>
      joinedTypeOrHole(joined: joinMatchBodies(scrut: scrut, scrutTy: synthExpr(e: scrut, tenv: tenv), tenv: tenv, arms: pats, found: TNever)),
    EBlock(items: items, span: _) => match joinProducedTypes(items: items, tenv: tenv, found: TNever) {
      Some(TNever) => synthLast(items: items, tenv: tenv),
      joined => joinedTypeOrHole(joined: joined),
    },
    ELambda(params: params, body: body, span: _) => TFun(params: list.map(over: (params), transform: (param: Param) => LabeledValue(label: Some(param.name), value: teToTyInEnv(te: param.ty, tenv: (tenv)))), ret: synthExpr(e: body, tenv: bindParamTys(params: params, tenv: tenv))),
    EList(items: items, span: _) => TList(item: joinedTypeOrHole(joined: joinExprTypes(items: items, tenv: tenv, found: THole))),
    ERecord(fields: vals, span: _) => TRecord(fields: list.map(over: vals, transform: (field: NamedValue<Expr>) => NamedValue(name: field.name, value: synthExpr(e: field.value, tenv: tenv)))),
    EDict(entries: entries, span: _) => TApplied(name: "uno:dict::Dict", args: [
      joinedTypeOrHole(joined: joinExprTypes(items: dictionaryKeys(entries: entries), tenv: tenv, found: THole)),
      joinedTypeOrHole(joined: joinExprTypes(items: dictionaryValues(entries: entries), tenv: tenv, found: THole)),
    ]),
    EField(base: base, name: name, span: span) => match knownExpressionKey(
      e: EField(base: base, name: name, span: span),
      tenv: tenv,
    ) {
      Some(key) => match lookupTy(tenv: tenv, name: key) {
        THole => synthUnrefinedField(base: base, name: name, tenv: tenv),
        refined => refined,
      },
      None => synthUnrefinedField(base: base, name: name, tenv: tenv),
    },
    EOptionalField(base: base, name: name, span: _) => match synthExpr(e: base, tenv: tenv) {
      TOption(item: item) => match lookupFieldType(ty: item, name: name, tenv: tenv) {
        TOption(item: fieldItem) => TOption(item: fieldItem),
        fieldTy => TOption(item: fieldTy),
      },
      _ => THole,
    },
    EIndex(base: base, index: _, span: _) => match synthExpr(e: base, tenv: tenv) {
      TRecord(fields: fields) => TOption(item: joinedTypeOrHole(joined: joinTypeValues(types: recordFieldTypes(fields: fields), tenv: tenv, found: THole))),
      TApplied(name: "uno:dict::Dict", args: [_, value]) => TOption(item: value),
      _ => THole,
    },
    EPipe(op: op, subject: subject, stage: stage, span: _) => match op {
      PipeNormal => synthPipeStage(
        subjectTy: synthExpr(e: subject, tenv: tenv),
        stage: stage,
        tenv: tenv,
      ),
      PipeOptional => match synthExpr(e: subject, tenv: tenv) {
        TOption(item: item) => match synthPipeStage(subjectTy: item, stage: stage, tenv: tenv) {
          TOption(item: out) => TOption(item: out),
          out => TOption(item: out),
        },
        _ => THole,
      },
    },
    ETry(inner: inner, span: _) => match synthExpr(e: inner, tenv: tenv) {
      TResult(ok: ok, err: _) => ok,
      _ => THole,
    },
    EAwait(inner: inner, span: _) => match synthExpr(e: inner, tenv: tenv) {
      TAsyncResult(ok: ok, err: err) => TResult(ok: ok, err: err),
      _ => THole,
    },
    EPanic(inner: _, span: _) => TNever,
    EInspect(inner: _, span: _) => TStr,
    ELet(name: _, linear: _, ty: _, value: value, span: _) => synthExpr(e: value, tenv: tenv),
    ELetPattern(pat: _, value: value, span: _) => synthExpr(e: value, tenv: tenv),
  }
}

function synthUnrefinedField(base: Expr, name: String, tenv: TypeEnv): Ty {
  let ty = synthExpr(e: base, tenv: tenv)
  return match ty {
    TModule(path: path) => match moduleMemberType(path: path, member: name, tenv: tenv) { Some(value) => value, None => THole },
    _ => lookupFieldType(ty: ty, name: name, tenv: tenv),
  }
}

function lookupFieldType(ty: Ty, name: String, tenv: TypeEnv): Ty {
  return joinedTypeOrHole(joined: valueFieldType(ty: ty, name: name, tenv: tenv))
}

function checkValueField(ty: Ty, name: String, tenv: TypeEnv, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  if (fieldReceiverHasNoFields(ty: ty) == Yes) {
    return list.append(item: diag.error(
      code: "E0311",
      span: span,
      message: "field access requires a record value, found `" + tyName(t: ty) + "`",
    ), onto: diags)
  }
  return match ty {
    THole | TNever => diags,
    _ => {
      // An imported subset carries its own privacy keys, so check the receiver and its parent.
      let selfName = nominalTyName(ty: ty)
      let ownerName = match ty {
        TApplied(name: _, args: _) => match singleSubsetConstructor(ty: ty, tenv: tenv) {
          Some(NamedValue(_, parent)) => nominalTyName(ty: parent),
          None => selfName,
        },
        _ => nominalTyName(ty: subsetParentOrSelf(ty: ty, tenv: tenv)),
      }
      let privateField = privateFieldBlocked(typeName: selfName, fieldName: name, tenv: tenv) == Yes
        || (ownerName != selfName && privateFieldBlocked(typeName: ownerName, fieldName: name, tenv: tenv) == Yes)
      produce if (privateField) {
        produce list.append(item: diag.errorHint(
          code: "E0634",
          span: span,
          message: "field `" + name + "` of `" + tyName(t: ty) + "` is private to its defining module",
          hint: "use the package API; private fields are not part of the public surface",
        ), onto: diags)
      } else {
        produce match valueFieldType(ty: ty, name: name, tenv: tenv) {
          Some(_) => diags,
          None => list.append(item: diag.error(
            code: "E0601",
            span: span,
            message: "`" + tyName(t: ty) + "` has no field `" + name + "`",
          ), onto: diags),
        }
      }
    },
  }
}

function nominalTyName(ty: Ty): String {
  return match ty { TNamed(found) | TApplied(name: found, args: _) => found, _ => "" }
}

function privateFieldBlocked(typeName: String, fieldName: String, tenv: TypeEnv): Pred {
  return if (typeName == "") {
    produce No
  } else {
    produce match lookupKnown(tenv: tenv, name: privateFieldAccessKey(typeName: typeName, fieldName: fieldName)) {
      // Private fields are available inside the home module. A local ADT
      // constructor-set binding is the compact checker's home witness.
      KBool(value: LitTrue) => hasTyBinding(tenv: tenv, name: typeCtorSetName(typeName: typeName)) == Yes ? No : Yes,
      _ => No,
    }
  }
}

function fieldReceiverHasNoFields(ty: Ty): Pred {
  return match ty {
    THole | TNever | TModule(path: _) | TRecord(fields: _) | TApplied(name: _, args: _) => No,
    TNamed(_) => isIntegerTy(t: ty),
    _ => Yes,
  }
}

function valueFieldType(ty: Ty, name: String, tenv: TypeEnv): Option<Ty> {
  return match ty {
    TRecord(fields: fields) => findFieldType(fields: fields, name: name),
    TNamed(typeName) | TApplied(name: typeName, args: _) => match lookupTy(tenv: tenv, name: typeSchemaName(typeName: typeName)) {
      TRecord(fields: fields) => findFieldType(fields: fields, name: name),
      TFun(params: params, ret: nominal) => match ty {
        TApplied(name: _, args: _) => findParameterField(params: specializeConstructorParameters(parameters: params, nominal: nominal, actual: ty), name: name),
        _ => findParameterField(params: params, name: name),
      },
      // A generic local subset applies its arguments to the parent (`NonEmpty<Int>`
      // reads `Data`'s fields of `Packet<Int>`).
      _ => match singleSubsetConstructor(ty: ty, tenv: tenv) {
        Some(NamedValue(ctor, parent)) => match lookupConstructorForType(name: ctor, ty: parent, binds: typeBindsForName(tenv: tenv, name: ctor)) {
          TFun(params: parameters, ret: nominal) => findParameterField(params: specializeConstructorParameters(parameters: parameters, nominal: nominal, actual: parent), name: name),
          _ => None,
        },
        None => None,
      },
    },
    _ => None,
  }
}

function singleSubsetConstructor(ty: Ty, tenv: TypeEnv): Option<NamedValue<Ty>> {
  return match ty {
    TNamed(subset) => match lookupTy(tenv: tenv, name: typeSubsetName(typeName: subset)) {
      TRecord(fields: [NamedValue(ctor, parent)]) => Some(NamedValue(name: ctor, value: parent)),
      _ => None,
    },
    TApplied(name: subset, args: arguments) => match lookupTy(tenv: tenv, name: typeSubsetName(typeName: subset)) {
      TRecord(fields: [NamedValue(ctor, TNamed(parent))]) => Some(NamedValue(name: ctor, value: TApplied(name: parent, args: arguments))),
      TRecord(fields: [NamedValue(ctor, parent)]) => Some(NamedValue(name: ctor, value: parent)),
      _ => None,
    },
    _ => None,
  }
}

function findParameterField(params: List<LabeledValue<Ty>>, name: String): Option<Ty> {
  return match params {
    [] => None,
    [param, ...rest] => param.label == Some(name) ? Some(param.value) : findParameterField(params: rest, name: name),
  }
}

function findFieldType(fields: List<NamedValue<Ty>>, name: String): Option<Ty> {
  return match fields {
    [] => None,
    [field, ...rest] => field.name == name ? Some(field.value) : findFieldType(fields: rest, name: name),
  }
}

function synthPipeStage(subjectTy: Ty, stage: Expr, tenv: TypeEnv): Ty {
  return match stage {
    ECall(callee: callee, args: vals, span: _) =>
      match synthPipeCallee(callee: callee, subjectTy: subjectTy, vals: vals, tenv: tenv) {
        TFun(params: _, ret: ret) => ret,
        _ => THole,
      },
    _ => match synthPipeCallee(callee: stage, subjectTy: subjectTy, vals: [], tenv: tenv) {
      TFun(params: _, ret: ret) => ret,
      _ => THole,
    },
  }
}

function synthPipeCallee(callee: Expr, subjectTy: Ty, vals: List<LabeledValue<Expr>>, tenv: TypeEnv): Ty {
  return instantiateFunctionForPipe(fnTy: synthRawPipeCallee(callee: callee, subjectTy: subjectTy, vals: vals, tenv: tenv), subjectTy: subjectTy, vals: vals, span: exprSpan(e: callee), tenv: tenv)
}

function synthRawPipeCallee(callee: Expr, subjectTy: Ty, vals: List<LabeledValue<Expr>>, tenv: TypeEnv): Ty {
  return match callee {
    EField(base: EVar(name: moduleName, span: _), name: member, span: _) =>
      match lookupTy(tenv: tenv, name: moduleName) {
        TModule(path: path) => if (path == "uno:record" && member == "get") {
          produce match recordGetSignature(recordTy: subjectTy, keyTy: callArgTypeForLabel(wanted: "key", vals: vals, tenv: tenv), tenv: tenv) {
            THole => match lookupTy(
              tenv: tenv,
              name: importedFunctionKey(moduleAlias: moduleName, name: member),
            ) {
              THole => moduleMemberTy(path: path, name: member, first: subjectTy),
              imported => imported,
            },
            signature => signature,
          }
        } else {
          produce match lookupTy(
            tenv: tenv,
            name: importedFunctionKey(moduleAlias: moduleName, name: member),
          ) {
            THole => moduleMemberTy(path: path, name: member, first: subjectTy),
            imported => imported,
          }
        },
        _ => synthExpr(e: callee, tenv: tenv),
      },
    _ => synthRawCallCallee(callee: callee, vals: [], tenv: tenv),
  }
}

function firstExprType(items: List<Expr>, tenv: TypeEnv): Ty {
  return match items {
    [] => THole,
    [item, ..._] => synthExpr(e: item, tenv: tenv),
  }
}

function synthCoalesceType(left: Expr, right: Expr, tenv: TypeEnv): Ty {
  let fallback = synthExpr(e: right, tenv: tenv)
  return match synthExpr(e: left, tenv: tenv) {
    TOption(item: item) => match joinTy(a: item, b: fallback, tenv: tenv) {
      Some(joined) => joined,
      None => THole,
    },
    _ => fallback,
  }
}

function synthArithmeticType(op: BinOp, left: Expr, right: Expr, tenv: TypeEnv): Ty {
  let leftTy = synthExpr(e: left, tenv: tenv)
  let rightTy = synthExpr(e: right, tenv: tenv)
  return match lookupOperatorType(op: op, left: leftTy, right: rightTy, tenv: tenv) {
    TFun(params: _, ret: ret) => ret,
    _ => if (op == OpAdd && (leftTy == TStr || rightTy == TStr)) {
      produce TStr
    } else {
      produce TResult(
        ok: arithmeticValueType(leftTy: leftTy, rightTy: rightTy),
        err: TNamed("uno:core::ArithError"),
      )
    },
  }
}

function arithmeticValueType(leftTy: Ty, rightTy: Ty): Ty {
  if (tyEq(a: leftTy, b: rightTy) == Yes) {
    return leftTy
  } else if (isIntegerTy(t: leftTy) == Yes && isIntegerTy(t: rightTy) == Yes) {
    return TInt
  } else if (leftTy == THole) {
    return rightTy
  } else {
    return leftTy
  }
}

function synthNegType(operand: Expr, tenv: TypeEnv): Ty {
  return match operand {
    EInt(value: _, span: _) => TInt,
    EFloat(value: _, span: _) => TFloat,
    _ => {
      let subject = synthExpr(e: operand, tenv: tenv)
      produce match lookupUnaryProtocol(method: "neg", subject: subject, tenv: tenv) {
        TFun(params: _, ret: ret) => ret,
        _ => TResult(
          ok: if (isNumericTy(t: subject) == Yes) { produce subject } else { produce TInt },
          err: TNamed("uno:core::ArithError"),
        ),
      }
    },
  }
}

function checkNegType(
  operand: Expr,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match operand {
    EInt(value: _, span: _) => diags,
    EFloat(value: _, span: _) => diags,
    _ => {
      let subject = synthExpr(e: operand, tenv: tenv)
      produce match lookupUnaryProtocol(method: "neg", subject: subject, tenv: tenv) {
        TFun(params: _, ret: _) => diags,
        _ => if (isNumericTy(t: subject) == Yes || subject == THole) {
          produce diags
        } else {
          produce list.append(
            item: diag.errorHint(
              code: "E0401",
              span: span,
              message: "no `neg` overload for `" + tyName(t: subject) + "`",
              hint: "export `function neg(of: T): …` from the defining module",
            ),
            onto: diags,
          )
        },
      }
    },
  }
}




function lookupRecordField(fields: List<NamedValue<Ty>>, name: String): Ty {
  return match fields {
    [] => THole,
    [field, ...rest] => field.name == name ? field.value : lookupRecordField(fields: rest, name: name),
  }
}


function synthLast(items: List<Expr>, tenv: TypeEnv): Ty {
  return match items {
    [] => TUnit,
    [e] => synthExpr(e: e, tenv: tenv),
    [item, ...rest] => synthLast(items: rest, tenv: blockBindingTypeEnv(e: item, tenv: tenv)),
  }
}

function synthReturnLast(items: List<Expr>, tenv: TypeEnv): Ty {
  return match items {
    [] => TUnit,
    [e] => match e {
      EReturn(inner: inner, span: _) => synthExpr(e: inner, tenv: tenv),
      EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => joinedTypeOrHole(joined: joinTy(
        a: synthReturnLast(items: thenItems, tenv: refineCondition(e: cond, truthy: Yes, tenv: tenv)),
        b: synthReturnLast(items: elseItems, tenv: refineCondition(e: cond, truthy: No, tenv: tenv)),
        tenv: tenv,
      )),
      EBlock(items: nested, span: _) => synthReturnLast(items: nested, tenv: tenv),
      _ => synthExpr(e: e, tenv: tenv),
    },
    // A diverging tail contributes nothing; the result is the join of earlier
    // explicit `return`s.
    [item, ...rest] => match synthReturnLast(items: rest, tenv: blockBindingTypeEnv(e: item, tenv: tenv)) {
      TNever => match statementReturnType(e: item, tenv: tenv) { Some(ty) => ty, None => TNever },
      tail => tail,
    },
  }
}

function statementReturnType(e: Expr, tenv: TypeEnv): Option<Ty> {
  return match e {
    EReturn(inner: inner, span: _) => Some(synthExpr(e: inner, tenv: tenv)),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => joinReturnTypes(
      a: statementsReturnType(items: thenItems, tenv: refineCondition(e: cond, truthy: Yes, tenv: tenv)),
      b: statementsReturnType(items: elseItems, tenv: refineCondition(e: cond, truthy: No, tenv: tenv)),
      tenv: tenv,
    ),
    EBlock(items: nested, span: _) => statementsReturnType(items: nested, tenv: tenv),
    _ => None,
  }
}

function statementsReturnType(items: List<Expr>, tenv: TypeEnv): Option<Ty> {
  return match items {
    [] => None,
    [item, ...rest] => joinReturnTypes(
      a: statementReturnType(e: item, tenv: tenv),
      b: statementsReturnType(items: rest, tenv: blockBindingTypeEnv(e: item, tenv: tenv)),
      tenv: tenv,
    ),
  }
}

function joinReturnTypes(a: Option<Ty>, b: Option<Ty>, tenv: TypeEnv): Option<Ty> {
  return match a {
    None => b,
    Some(left) => match b {
      None => Some(left),
      Some(right) => Some(joinedTypeOrHole(joined: joinTy(a: left, b: right, tenv: tenv))),
    },
  }
}




function joinedTypeOrHole(joined: Option<Ty>): Ty {
  return match joined { None => THole, Some(ty) => ty }
}

function tyContainsHole(ty: Ty): Pred {
  return match ty {
    THole => Yes,
    TList(item: item) => tyContainsHole(ty: item),
    TOption(item: item) => tyContainsHole(ty: item),
    TResult(ok: ok, err: err) => tysContainHole(types: [ok, err]),
    TAsyncResult(ok: ok, err: err) => tysContainHole(types: [ok, err]),
    TApplied(name: _, args: args) => tysContainHole(types: args),
    TRecord(fields: fields) => tysContainHole(types: list.map(over: fields, transform: (field: NamedValue<Ty>) => field.value)),
    TFun(params: params, ret: ret) => tysContainHole(
      types: list.prepend(item: ret, onto: list.map(over: params, transform: (param: LabeledValue<Ty>) => param.value)),
    ),
    _ => No,
  }
}

function tysContainHole(types: List<Ty>): Pred {
  return match types {
    [] => No,
    [ty, ...rest] => if (tyContainsHole(ty: ty) == Yes) { produce Yes } else { produce tysContainHole(types: rest) },
  }
}

function checkTypesJoin(types: List<Ty>, found: Ty, tenv: TypeEnv, code: String, message: String, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match types {
    [] => diags,
    [ty, ...rest] => match joinTy(a: found, b: ty, tenv: tenv) {
      Some(next) => checkTypesJoin(types: rest, found: next, tenv: tenv, code: code, message: message, span: span, diags: diags),
      None => list.append(item: diag.error(
        code: code,
        span: span,
        message: if (code == "E0412") {
          produce message + ": expected `" + typeDisplay(t: found) + "`, found `" + typeDisplay(t: ty) + "`"
        } else {
          produce message + ": `" + typeDisplay(t: found) + "` and `" + typeDisplay(t: ty) + "`"
        },
      ), onto: diags),
    },
  }
}

function checkCollectionItems(items: List<Expr>, env: Env, tenv: TypeEnv, expected: Ty, message: String, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  let checked = checkCollectionValues(items: items, env: env, tenv: tenv, expected: expected, diags: diags)
  return if (tyContainsHole(ty: expected) == Yes) {
    produce checkTypesJoin(types: exprTypes(items: items, tenv: tenv), found: THole, tenv: tenv, code: "E0401", message: message, span: span, diags: checked)
  } else { produce checked }
}

function exprTypes(items: List<Expr>, tenv: TypeEnv): List<Ty> {
  return list.map(over: items, transform: (item: Expr) => synthExpr(e: item, tenv: tenv))
}

function checkCollectionValues(items: List<Expr>, env: Env, tenv: TypeEnv, expected: Ty, diags: List<Diagnostic>): List<Diagnostic> {
  return match items {
    [] => diags,
    [item, ...rest] => checkCollectionValues(items: rest, env: env, tenv: tenv, expected: expected, diags: checkExpr(e: item, env: env, tenv: tenv, expected: expected, diags: diags)),
  }
}

function joinTypeValues(types: List<Ty>, tenv: TypeEnv, found: Ty): Option<Ty> {
  return match types {
    [] => Some(found),
    [ty, ...rest] => match joinTy(a: found, b: ty, tenv: tenv) {
      None => None,
      Some(next) => joinTypeValues(types: rest, tenv: tenv, found: next),
    },
  }
}

function joinExprTypes(items: List<Expr>, tenv: TypeEnv, found: Ty): Option<Ty> {
  return joinTypeValues(types: exprTypes(items: items, tenv: tenv), tenv: tenv, found: found)
}

function ternaryTypes(cond: Expr, thenExpr: Expr, elseExpr: Expr, tenv: TypeEnv): List<Ty> {
  return [
    synthExpr(e: thenExpr, tenv: refineCondition(e: cond, truthy: Yes, tenv: tenv)),
    synthExpr(e: elseExpr, tenv: refineCondition(e: cond, truthy: No, tenv: tenv)),
  ]
}

function joinTernaryTypes(cond: Expr, thenExpr: Expr, elseExpr: Expr, tenv: TypeEnv): Option<Ty> {
  return joinTypeValues(types: ternaryTypes(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, tenv: tenv), tenv: tenv, found: THole)
}

function matchBodyTypes(scrut: Expr, arms: List<MatchArm>, scrutTy: Ty, tenv: TypeEnv, acc: List<Ty>): List<Ty> {
  return match arms {
    [] => acc,
    [MatchArm(pattern: pat, guard: guard, body: body), ...restArms] => matchBodyTypes(
      scrut: scrut,
      arms: restArms,
      scrutTy: scrutTy,
      tenv: tenv,
      acc: list.prepend(
        item: synthExpr(e: body, tenv: guardedMatchArmEnv(scrut: scrut, pat: pat, guard: guard, scrutTy: scrutTy, tenv: tenv)),
        onto: acc,
      ),
    ),
  }
}

function joinMatchBodies(
  scrut: Expr,
  arms: List<MatchArm>,
  scrutTy: Ty,
  tenv: TypeEnv,
  found: Ty,
): Option<Ty> {
  return joinTypeValues(types: list.reverse(of: matchBodyTypes(scrut: scrut, arms: arms, scrutTy: scrutTy, tenv: tenv, acc: [])), tenv: tenv, found: found)
}

function checkIfBranches(cond: Expr, thenItems: List<Expr>, elseItems: List<Expr>, env: Env, tenv: TypeEnv, produced: Ty, valueTail: Pred, diags: List<Diagnostic>): List<Diagnostic> {
  let d1 = checkToBoolExpr(e: cond, env: env, tenv: tenv, diags: checkConstIf(cond: cond, tenv: tenv, diags: diags))
  let d2 = checkExprsInRegion(items: thenItems, env: env, tenv: refineCondition(e: cond, truthy: Yes, tenv: tenv), expected: THole, produced: produced, valueTail: valueTail, diags: d1)
  return checkExprsInRegion(items: elseItems, env: env, tenv: refineCondition(e: cond, truthy: No, tenv: tenv), expected: THole, produced: produced, valueTail: valueTail, diags: d2)
}

function checkMatchExpr(scrut: Expr, pats: List<MatchArm>, span: Span, env: Env, tenv: TypeEnv, expected: Ty, valueUsed: Pred, diags: List<Diagnostic>): List<Diagnostic> {
  let d1 = checkExprStruct(
        e: scrut,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: diags,
      )
  let scrutTy = synthExpr(e: scrut, tenv: tenv)
  let remaining = matchScrutineeCtorNames(scrut: scrut, scrutTy: scrutTy, tenv: tenv)
  let armRemaining = match remaining {
    Some(names) => matchHasCatchAll(arms: pats) == Yes ? Some(names) : None,
    None => None,
  }
  return match resolveMatchPatterns(arms: pats, ty: scrutTy, tenv: tenv) {
        Err(error) => checkMatchArms(scrut: scrut, remaining: armRemaining, env: env, tenv: tenv, scrutTy: scrutTy, expected: expected, valueUsed: valueUsed, diags: list.append(item: diag.error(code: "E0401", span: span, message: error.message), onto: d1), arms: pats),
        Ok(resolvedArms) => {
      let dNoReturn = checkReturnsInBodies(bodies: armBodies(arms: resolvedArms), diags: d1)
      let dIdentity = if (anyMatchGuard(guards: armGuards(arms: resolvedArms)) == No
        && allMatchArmsRebuild(arms: resolvedArms) == Yes) {
        produce list.append(
          item: diag.errorHint(
            code: "E0803",
            span: span,
            message: "identity match — every arm rebuilds the scrutinee unchanged",
            hint: "use the scrutinee expression directly",
          ),
          onto: dNoReturn,
        )
      } else {
        produce dNoReturn
      }
      // Guarded arms can fail after their pattern matches, so they contribute
      // no coverage to exhaustiveness or residual-set narrowing.
      let coveringPats = unguardedPatterns(acc: [], arms: resolvedArms)
      let d2 = checkMatchExhaust(
        pats: coveringPats,
        armCount: match list.length(of: pats) { Ok(value) => value, Err(_) => 0 },
        scrutTy: scrutTy,
        remaining: remaining,
        tenv: tenv,
        span: span,
        diags: dIdentity,
      )
      let dResidual = checkSingletonResidualCatchAll(
        pats: coveringPats,
        remaining: armRemaining,
        scrutTy: scrutTy,
        tenv: tenv,
        span: span,
        diags: d2,
      )
      let d3 = checkImpossiblePatterns(
        known: knownExpr(e: scrut, tenv: tenv),
        pats: coveringPats,
        span: span,
        diags: dResidual,
      )
      let checked = checkMatchArms(scrut: scrut, remaining: armRemaining, env: env, tenv: tenv, scrutTy: scrutTy, expected: expected, valueUsed: valueUsed, diags: d3, arms: pats)
      produce if (valueUsed == Yes && tyContainsHole(ty: expected) == Yes) {
        produce checkTypesJoin(types: list.reverse(of: matchBodyTypes(scrut: scrut, arms: pats, scrutTy: scrutTy, tenv: tenv, acc: [])), found: TNever, tenv: tenv, code: "E0401", message: "match arms have different types", span: span, diags: checked)
      } else { produce checked }
            },
      }
}

function checkExprStruct(
  e: Expr,
  env: Env,
  tenv: TypeEnv,
  expected: Ty,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match e {
    EInt(value: _, span: _) => diags,
    EFloat(value: _, span: _) => diags,
    EBool(value: _, span: _) => diags,
    EStr(value: _, span: _) => diags,
    ETemplate(tag: tag, head: parts, interpolations: holes, span: span) => match tag {
      None => checkTemplateHoles(
        holes: holes,
        env: env,
        tenv: tenv,
        span: span,
        diags: diags,
      ),
      Some(callee) => checkExprStruct(
        e: ECall(callee: callee, args: templateCallArguments(callee: callee, head: parts, interpolations: holes, span: span, tenv: tenv), span: span),
        env: env,
        tenv: tenv,
        expected: expected,
        diags: diags,
      ),
    },
    EVar(name: name, span: span) => if (isBound(name: name, env: env) == Yes) {
      produce if (bareConstructorIsPrivate(name: name, tenv: tenv) == Yes) {
        produce privateConstructorDiagnostic(name: name, span: span, diags: diags)
      } else {
        produce diags
      }
    } else {
      produce list.append(
        item: diag.error(
          code: "E0300",
          span: span,
          message: "unbound value `" + name + "`",
        ),
        onto: diags,
      )
    },
    ECall(callee: callee, args: vals, span: span) => {
      let d1 = checkCallee(callee: callee, env: env, tenv: tenv, diags: diags)
      let d2 = checkCallLabels(vals: vals, span: span, diags: d1)
      let dBorrow = checkExternBorrowArguments(callee: callee, values: vals, tenv: tenv, span: span, diags: d2)
      let d3 = checkCallType(callee: callee, vals: vals, env: env, tenv: tenv, expected: expected, span: span, diags: dBorrow)
      let d4 = checkSchemaShapeCall(callee: callee, vals: vals, expected: expected, tenv: tenv, span: span, diags: d3)
      produce checkRecordGetCall(callee: callee, vals: vals, subjectTy: None, tenv: tenv, span: span, diags: d4)
    },
    EBinary(op: op, left: left, right: right, span: span) => {
      let rightTenv = shortCircuitRightTypeEnv(op: op, left: left, tenv: tenv)
      let d1 = checkExprStruct(
        e: left,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: diags,
      )
      let d2 = checkExprStruct(
        e: right,
        env: env,
        tenv: rightTenv,
        expected: THole,
        diags: d1,
      )
      produce checkBinaryTypes(
        op: op,
        left: left,
        right: right,
        tenv: tenv,
        span: span,
        diags: d2,
      )
    },
    EUnary(op: op, operand: operand, span: span) => {
      let checked = checkExprStruct(
        e: operand,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: diags,
      )
      produce match op {
        UNot => if (tyHasToBoolInEnv(
          t: synthExpr(e: operand, tenv: tenv),
          tenv: tenv,
        ) == Yes) {
          produce checked
        } else {
          produce list.append(
            item: diag.errorHint(
              code: "E0401",
              span: span,
              message: "no `toBool` conversion for `"
                + tyName(t: synthExpr(e: operand, tenv: tenv)) + "`",
              hint: "export `toBool(of: T): Bool` from the type's home module",
            ),
            onto: checked,
          )
        },
        UNeg => checkNegType(
          operand: operand,
          tenv: tenv,
          span: span,
          diags: checked,
        ),
        UBorrow => list.append(
          item: diag.errorHint(
            code: "E0503",
            span: span,
            message: "`*` is only valid on a direct argument to a matching POSIX extern `*` parameter",
            hint: "write `parameter: *value` only when the extern declaration spells `parameter: *Type`",
          ),
          onto: diags,
        ),
      }
    },
    EExternBorrowAtBytes(storage: storage, offset: offset, span: span) => {
      let checkedStorage = checkExprStruct(
        e: storage,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: diags,
      )
      let checkedOffset = checkExpr(
        e: offset,
        env: env,
        tenv: tenv,
        expected: TInt,
        diags: checkedStorage,
      )
      produce list.append(
        item: diag.errorHint(
          code: "E0503",
          span: span,
          message: "`*value atBytes offset` is only valid on a direct argument to a matching POSIX extern `*` parameter",
          hint: "the derived address is an ephemeral borrow and cannot be bound, returned, or stored",
        ),
        onto: checkedOffset,
      )
    },
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: span) => {
      let covered = checkIfValueCoverage(cond: cond, thenItems: thenItems, elseItems: elseItems, span: span, tenv: tenv, diags: diags)
      let checked = checkIfBranches(cond: cond, thenItems: thenItems, elseItems: elseItems, env: env, tenv: tenv, produced: expected, valueTail: Yes, diags: covered)
      produce if (tyContainsHole(ty: expected) == Yes) {
        produce checkTypesJoin(types: list.reverse(of: producedExprTypes(e: e, tenv: tenv, tail: Yes, acc: [])), found: TNever, tenv: tenv, code: "E0401", message: "branches of this value have different types", span: span, diags: checked)
      } else { produce checked }
    },
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: span) => {
      let d1 = checkToBoolExpr(
        e: cond,
        env: env,
        tenv: tenv,
        diags: diags,
      )
      let d2 = checkExpr(
        e: thenExpr,
        env: env,
        tenv: refineCondition(e: cond, truthy: Yes, tenv: tenv),
        expected: expected,
        diags: d1,
      )
      let d3 = checkExpr(
        e: elseExpr,
        env: env,
        tenv: refineCondition(e: cond, truthy: No, tenv: tenv),
        expected: expected,
        diags: d2,
      )
      produce if (tyContainsHole(ty: expected) == Yes) {
        produce checkTypesJoin(types: ternaryTypes(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, tenv: tenv), found: THole, tenv: tenv, code: "E0401", message: "branches of this value have different types", span: span, diags: d3)
      } else { produce d3 }
    },
    EMatch(scrut: scrut, arms: arms, span: span) =>
      checkMatchExpr(scrut: scrut, pats: arms, span: span, env: env, tenv: tenv, expected: expected, valueUsed: Yes, diags: diags),
    EBlock(items: items, span: span) => {
      let covered = checkValueBlock(items: items, span: span, tenv: tenv, diags: diags)
      let checked = checkExprsInRegion(items: items, env: env, tenv: tenv, expected: THole, produced: expected, valueTail: Yes, diags: covered)
      produce if (tyContainsHole(ty: expected) == Yes) {
        produce checkTypesJoin(types: list.reverse(of: producedTypes(items: items, tenv: tenv, tail: Yes, acc: [])), found: TNever, tenv: tenv, code: "E0412", message: "produced values have different types", span: span, diags: checked)
      } else { produce checked }
    },
    ELet(name: _, linear: _, ty: ty, value: value, span: span) => {
      let d1 = match ty {
        None => diags,
        Some(t) => checkKeyTypes(ty: teToTyInEnv(te: t, tenv: tenv), span: span, tenv: tenv, diags: checkTypeExpr(ty: t, span: span, env: env, diags: diags)),
      }
      let want = match ty {
        None => THole,
        Some(t) => teToTyInEnv(te: t, tenv: tenv),
      }
      produce checkExpr(e: value, env: env, tenv: tenv, expected: want, diags: d1)
    },
    ELetPattern(pat: pat, value: value, span: span) => checkExpr(
      e: value,
      env: env,
      tenv: tenv,
      expected: THole,
      diags: checkLetPattern(
        pat: pat,
        value: value,
        ty: synthExpr(e: value, tenv: tenv),
        tenv: tenv,
        diags: diags,
        span: span,
      ),
    ),
    ELambda(params: params, body: body, span: _) => checkLambda(params: params, body: body, env: env, tenv: tenv, expected: expected, diags: diags),
    EList(items: items, span: span) => literalStorageRecords(
      types: exprTypes(items: items, tenv: tenv),
      span: span,
      diags: checkCollectionItems(
        items: items,
        env: env,
        tenv: tenv,
        expected: match expected { TList(item: item) => item, _ => THole },
        message: "list elements have different types",
        span: span,
        diags: diags,
      ),
    ),
    ERecord(fields: vals, span: span) => checkCollectionValues(items: recordValues(fields: vals), env: env, tenv: tenv, expected: THole, diags: checkBoolRecordFields(fields: vals, tenv: tenv, diags: checkDupRecordFields(fields: vals, seen: [], span: span, diags: diags))),
    EDict(entries: entries, span: span) => {
      let keys = dictionaryKeys(entries: entries)
      let values = dictionaryValues(entries: entries)
      let unique = checkDictLiteralKeys(keys: keys, seen: [], diags: diags)
      let keyTy = match expected { TApplied(name: "uno:dict::Dict", args: [key, _]) => key, _ => THole }
      let valueTy = match expected { TApplied(name: "uno:dict::Dict", args: [_, value]) => value, _ => THole }
      let checkedKeys = checkCollectionItems(items: keys, env: env, tenv: tenv, expected: keyTy, message: "dictionary keys have different types", span: span, diags: unique)
      let checkedValues = checkCollectionItems(items: values, env: env, tenv: tenv, expected: valueTy, message: "dictionary values have different types", span: span, diags: checkedKeys)
      produce literalStorageRecords(
        types: [TList(item: joinedTypeOrHole(joined: joinExprTypes(items: keys, tenv: tenv, found: THole))), TList(item: joinedTypeOrHole(joined: joinExprTypes(items: values, tenv: tenv, found: THole)))],
        span: span,
        diags: checkedValues,
      )
    },
    EField(base: base, name: name, span: span) => {
      let d1 = checkExprStruct(
        e: base,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: diags,
      )
      let d2 = if (intrinsicMemberName(callee: EField(base: base, name: name, span: span), tenv: tenv) != "") {
        produce checkIntrinsicValue(e: EField(base: base, name: name, span: span), expected: expected, tenv: tenv, span: span, diags: d1)
      } else if (isSchemaCompilerHookCall(
        callee: EField(base: base, name: name, span: span),
        tenv: tenv,
      ) == Yes) {
        produce list.append(
          item: diag.error(
            code: "E0300",
            span: span,
            message: "schema compiler hooks are private",
          ),
          onto: d1,
        )
      } else { produce match base {
        EVar(name: moduleName, span: _) => if (qualifiedConstructorIsPrivate(
          moduleName: moduleName,
          member: name,
          tenv: tenv,
        ) == Yes) {
          produce privateConstructorDiagnostic(name: name, span: span, diags: d1)
        } else {
          produce d1
        },
        _ => d1,
      } }
      let baseTy = synthExpr(e: base, tenv: tenv)
      produce match baseTy {
        TModule(path: path) => match moduleMemberType(path: path, member: name, tenv: tenv) {
          Some(_) => d2,
          None => list.append(item: diag.error(code: "E0300", span: span, message: "module `" + path + "` has no exported member `" + name + "`"), onto: d2),
        },
        THole => match base {
          EVar(name: baseName, span: _) => if (isUndeterminedParam(tenv: tenv, name: baseName) == Yes) {
            produce list.append(
              item: diag.errorHint(
                code: "E0311",
                span: span,
                message: "field access on undetermined receiver — annotate the parameter",
                hint: "declare a named record type and annotate the receiver",
              ),
              onto: d2,
            )
          } else {
            produce d2
          },
          _ => d2,
        },
        _ => checkValueField(ty: baseTy, name: name, tenv: tenv, span: span, diags: d2),
      }
    },
    EOptionalField(base: base, name: name, span: span) => {
      let d1 = checkExprStruct(
        e: base,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: diags,
      )
      produce match synthExpr(e: base, tenv: tenv) {
        TOption(item: item) => checkValueField(ty: item, name: name, tenv: tenv, span: span, diags: d1),
        THole | TNever => d1,
        other => list.append(
          item: diag.error(
            code: "E0401",
            span: span,
            message: "`?.` requires `Option<_>`, found `" + tyName(t: other)
              + "` — did you mean `.`?",
          ),
          onto: d1,
        ),
      }
    },
    EIndex(base: base, index: index, span: span) => {
      let d1 = checkExprStruct(e: base, env: env, tenv: tenv, expected: THole, diags: diags)
      let baseTy = synthExpr(e: base, tenv: tenv)
      produce match baseTy {
        TApplied(name: "uno:dict::Dict", args: [key, _]) =>
          checkExpr(e: index, env: env, tenv: tenv, expected: key, diags: d1),
        TRecord(fields: fields) => {
          let d2 = checkExprStruct(e: index, env: env, tenv: tenv, expected: THole, diags: d1)
          let keyTy = synthExpr(e: index, tenv: tenv)
          let d3 = if (tyEq(a: keyTy, b: TStr) == Yes || tyIsNever(ty: keyTy) == Yes) {
            produce d2
          } else {
            produce list.append(item: diag.errorHint(
              code: "E0401",
              span: exprSpan(e: index),
              message: "record index key must be String, found `" + tyName(t: keyTy) + "`",
              hint: "record field names are strings",
            ), onto: d2)
          }
          produce checkTypesJoin(types: recordFieldTypes(fields: fields), found: THole, tenv: tenv, code: "E0401", message: "dynamic record get requires uniform field types", span: span, diags: d3)
        },
        THole | TNever => checkExprStruct(e: index, env: env, tenv: tenv, expected: THole, diags: d1),
        _ => list.append(item: diag.errorHint(
          code: "E0401",
          span: span,
          message: "index `[]` requires a record or `Dict`, found `" + tyName(t: baseTy) + "`",
          hint: "use `r.field` for static fields, `dict.get` / `record.get`, or a Dict literal",
        ), onto: checkExprStruct(e: index, env: env, tenv: tenv, expected: THole, diags: d1)),
      }
    },
    EPipe(op: op, subject: subject, stage: stage, span: _) => {
      let d1 = checkExprStruct(
        e: subject,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: diags,
      )
      let subjectTy = synthExpr(e: subject, tenv: tenv)
      produce match op {
        // `fields |> schema.shape` is checked exactly like `schema.shape(fields)`.
        PipeNormal => checkRecordGetPipe(stage: stage, subjectTy: subjectTy, tenv: tenv, diags: checkSchemaShapePipe(stage: stage, subject: subject, expected: expected, tenv: tenv, diags: checkPipeStage(
          subjectTy: subjectTy,
          stage: stage,
          env: env,
          tenv: tenv,
          expected: expected,
          diags: d1,
        ))),
        PipeOptional => match subjectTy {
          TOption(item: item) => checkRecordGetPipe(stage: stage, subjectTy: item, tenv: tenv, diags: checkSchemaShapePipe(stage: stage, subject: subject, expected: match expected { TOption(item: wanted) => wanted, _ => THole }, tenv: tenv, diags: checkPipeStage(
            subjectTy: item,
            stage: stage,
            env: env,
            tenv: tenv,
            expected: match expected { TOption(item: wanted) => wanted, _ => THole },
            diags: d1,
          ))),
          THole => d1,
          _ => list.append(
            item: diag.error(
              code: "E0401",
              span: exprSpan(e: subject),
              message: "`|?>` requires `Option<_>`, found `" + tyName(t: subjectTy) + "`",
            ),
            onto: d1,
          ),
        },
      }
    },
    ETry(inner: inner, span: span) => checkExprStruct(
      e: inner,
      env: env,
      tenv: tenv,
      expected: expected == THole ? THole : TResult(ok: expected, err: THole),
      diags: checkTryContext(inner: inner, span: span, tenv: tenv, diags: diags),
    ),
    EAwait(inner: inner, span: span) => checkExprStruct(
      e: inner,
      env: env,
      tenv: tenv,
      expected: match expected {
        TResult(ok: ok, err: err) => TAsyncResult(ok: ok, err: err),
        _ => THole,
      },
      diags: checkAwaitContext(inner: inner, span: span, tenv: tenv, diags: diags),
    ),
    EReturn(inner: inner, span: _) => checkExprStruct(
      e: inner,
      env: env,
      tenv: tenv,
      expected: expected,
      diags: diags,
    ),
    EProduce(inner: inner, span: _) => checkExprStruct(
      e: inner,
      env: env,
      tenv: tenv,
      expected: expected,
      diags: diags,
    ),
    EPanic(inner: inner, span: _) => checkExpr(
      e: inner,
      env: env,
      tenv: tenv,
      expected: TStr,
      diags: diags,
    ),
    EInspect(inner: inner, span: _) => checkExprStruct(
      e: inner,
      env: env,
      tenv: tenv,
      expected: THole,
      diags: diags,
    ),
  }
}

/// `try` and `await` are legal exactly where `return` is (§7.2, §8.2).
function bodyContextKey(): String {
  return "__uno_body_context"
}

function functionBodyContext(): String {
  return "function"
}

function asyncBodyContext(): String {
  return "async"
}

function lambdaBodyContext(): String {
  return "lambda"
}

function bindBodyContext(tenv: TypeEnv, context: String): TypeEnv {
  return bindTyKnown(tenv: tenv, name: bodyContextKey(), ty: TStr, known: KStr(value: context))
}

function bodyContext(tenv: TypeEnv): String {
  return match lookupKnown(tenv: tenv, name: bodyContextKey()) {
    KStr(value: context) => context,
    _ => "",
  }
}

function checkTryContext(inner: Expr, span: Span, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  let context = bodyContext(tenv: tenv)
  if (context == lambdaBodyContext()) {
    return list.append(item: diag.errorHint(
      code: "E0840",
      span: span,
      message: "`try` is not allowed inside a lambda",
      hint: "keep the Result inside the lambda and handle it afterwards with `match` or `result.map`, or return the Result from a named function instead",
    ), onto: diags)
  }
  let enclosingError = if (context == functionBodyContext() || context == asyncBodyContext()) {
    produce match lookupTy(tenv: tenv, name: "__uno_enclosing_return_type") {
      // An async body's return type is already its immediate Result.
      TResult(ok: _, err: err) => Some(err),
      THole => Some(THole),
      _ => None,
    }
  } else {
    produce None
  }
  return match enclosingError {
    None => list.append(item: diag.error(
      code: "E0840",
      span: span,
      message: "`try` requires an enclosing Result-returning function",
    ), onto: diags),
    Some(expectedError) => match synthExpr(e: inner, tenv: tenv) {
      TResult(ok: _, err: operandError) => if (tyEq(a: expectedError, b: operandError) == Yes
        || parentAcceptsSubset(expected: expectedError, got: operandError, tenv: tenv) == Yes) {
        produce diags
      } else {
        produce list.append(item: diag.errorHint(
          code: "E0840",
          span: span,
          message: "`try` error type mismatch: the enclosing function fails with `" + typeDisplay(t: expectedError)
            + "`, but the operand fails with `" + typeDisplay(t: operandError) + "`",
          hint: "convert the error first with `result.mapErr(to: ...)`; `try` never converts error types",
        ), onto: diags)
      },
      THole | TNever => diags,
      TAsyncResult(ok: _, err: _) => list.append(item: diag.errorHint(
        code: "E0840",
        span: span,
        message: "`try` requires `Result<_, _>`, found `" + typeDisplay(t: synthExpr(e: inner, tenv: tenv)) + "`",
        hint: "await the task first: `try await task`",
      ), onto: diags),
      operand => list.append(item: diag.error(
        code: "E0840",
        span: span,
        message: "`try` requires `Result<_, _>`, found `" + typeDisplay(t: operand) + "`",
      ), onto: diags),
    },
  }
}

function checkAwaitContext(inner: Expr, span: Span, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  let context = bodyContext(tenv: tenv)
  let placed = if (context == asyncBodyContext()) {
    produce diags
  } else if (context == lambdaBodyContext()) {
    produce list.append(item: diag.errorHint(
      code: "E0840",
      span: span,
      message: "`await` is not allowed inside a lambda",
      hint: "lambdas are never async; await the task in the enclosing `async` function body",
    ), onto: diags)
  } else {
    produce list.append(item: diag.errorHint(
      code: "E0840",
      span: span,
      message: "`await` is only legal inside an `async` function",
      hint: "declare the enclosing function `async function ...: AsyncResult<T, E>`",
    ), onto: diags)
  }
  return match synthExpr(e: inner, tenv: tenv) {
    TAsyncResult(ok: _, err: _) | THole | TNever => placed,
    operand => list.append(item: diag.error(
      code: "E0401",
      span: span,
      message: "`await` requires `AsyncResult<_, _>`, found `" + typeDisplay(t: operand) + "`",
    ), onto: placed),
  }
}

function checkTemplateHoles(
  holes: List<TemplateInterpolation>,
  env: Env,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match holes {
    [] => diags,
    [TemplateInterpolation(hole, _), ...rest] => {
      let d1 = checkExprStruct(
        e: hole,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: diags,
      )
      let holeTy = synthExpr(e: hole, tenv: tenv)
      let d2 = if (templateTypeAllowedInEnv(t: holeTy, tenv: tenv) == Yes) {
        produce d1
      } else {
        produce list.append(
          item: diag.errorHint(
            code: "E0820",
            span: exprSpan(e: hole),
            message: "template hole has type `" + tyName(t: holeTy)
              + "`, which has no `toString` in its home module",
            hint: "export `toString(of: T): String` from the defining module, or convert explicitly",
          ),
          onto: d1,
        )
      }
      produce checkTemplateHoles(
        holes: rest,
        env: env,
        tenv: tenv,
        span: span,
        diags: d2,
      )
    },
  }
}

function templateCallArguments(callee: Expr, head: String, interpolations: List<TemplateInterpolation>, span: Span, tenv: TypeEnv): List<LabeledValue<Expr>> {
  let firstLabel = match synthExpr(e: callee, tenv: tenv) { TFun(params: [first, ..._], ret: _) => first.label, _ => None }
  return [LabeledValue(label: firstLabel, value: templatePartsExpr(head: head, interpolations: interpolations, span: span)), LabeledValue(label: Some("holes"), value: EList(items: templateValues(interpolations: interpolations), span: span))]
}


function templatePartsExpr(head: String, interpolations: List<TemplateInterpolation>, span: Span): Expr {
  return EList(items: list.prepend(item: EStr(value: head, span: span), onto: list.map(over: interpolations, transform: (interpolation: TemplateInterpolation) => EStr(value: interpolation.followingText, span: span))), span: span)
}





function templateTypeAllowed(t: Ty): Pred {
  return match t {
    TInt => Yes,
    TFloat => Yes,
    TStr => Yes,
    TBool => Yes,
    THole => Yes,
    _ => No,
  }
}

function templateTypeAllowedInEnv(t: Ty, tenv: TypeEnv): Pred {
  if (templateTypeAllowed(t: t) == Yes) {
    return Yes
  } else {
    return match lookupUnaryProtocol(method: "toString", subject: t, tenv: tenv) {
      TFun(params: _, ret: TStr) => Yes,
      _ => match lookupTy(tenv: tenv, name: "toString") {
        TFun(params: [LabeledValue(_, subject), ..._], ret: TStr) => tyEq(a: subject, b: t),
        _ => No,
      },
    }
  }
}

function checkConstIf(
  cond: Expr,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match knownExpr(e: cond, tenv: tenv) {
    KBool(value: v) => list.append(
      item: diag.error(
        code: "E0805",
        span: exprSpan(e: cond),
        message: if (v == LitTrue) {
          produce "condition is always true on this path"
        } else {
          produce "condition is always false on this path"
        },
      ),
      onto: diags,
    ),
    KTag(name: name) => if (name == "Some" || name == "None") {
      produce list.append(
        item: diag.error(
          code: "E0805",
          span: exprSpan(e: cond),
          message: if (name == "Some") {
            produce "condition is always true on this path"
          } else {
            produce "condition is always false on this path"
          },
        ),
        onto: diags,
      )
    } else {
      produce diags
    },
    _ => diags,
  }
}

function knownExpr(e: Expr, tenv: TypeEnv): Known {
  return match e {
    EBool(value: v, span: _) => KBool(value: v),
    EInt(value: v, span: _) => KInt(value: v),
    EFloat(value: text, span: _) => if (text == "0.0" || text == "0.") {
      produce KFloatZero
    } else {
      produce KUnknown
    },
    EStr(value: v, span: _) => KStr(value: v),
    EVar(name: name, span: _) => if (name == "None") {
      produce KTag(name: "None")
    } else {
      produce lookupKnown(tenv: tenv, name: name)
    },
    ERecord(fields: vals, span: _) => KRecord(fields: list.map(over: vals, transform: (field: NamedValue<Expr>) => NamedValue(name: field.name, value: knownExpr(e: field.value, tenv: tenv)))),
    EDict(entries: _, span: _) => KUnknown,
    EField(base: base, name: field, span: _) => match knownExpressionKey(
      e: EField(base: base, name: field, span: exprSpan(e: base)),
      tenv: tenv,
    ) {
      Some(key) => match lookupKnown(tenv: tenv, name: key) {
        KUnknown => match knownExpr(e: base, tenv: tenv) {
          KRecord(fields: values) => lookupKnownRecordField(fields: values, field: field),
          _ => KUnknown,
        },
        known => known,
      },
      None => KUnknown,
    },
    ECall(callee: EVar(name: name, span: _), args: vals, span: _) =>
      if (util.isUpperIdent(name: name) == Yes
        && allExprsKnown(items: argumentValues(args: vals), tenv: tenv) == Yes) {
        produce KTag(name: name)
      } else {
        produce KUnknown
      },
    EUnary(op: UNot, operand: operand, span: _) => match knownExpr(e: operand, tenv: tenv) {
      KBool(value: v) => KBool(value: v == LitFalse ? LitTrue : LitFalse),
      _ => KUnknown,
    },
    EUnary(op: UNeg, operand: operand, span: _) => match knownExpr(e: operand, tenv: tenv) {
      KFloatZero => KFloatZero,
      _ => KUnknown,
    },
    EBinary(op: op, left: left, right: right, span: _) => knownBinary(
      op: op,
      left: knownExpr(e: left, tenv: tenv),
      right: knownExpr(e: right, tenv: tenv),
    ),
    _ => KUnknown,
  }
}




function lookupKnownRecordField(fields: List<NamedValue<Known>>, field: String): Known {
  return match fields {
    [] => KUnknown,
    [entry, ...rest] => entry.name == field ? entry.value : lookupKnownRecordField(fields: rest, field: field),
  }
}


function allExprsKnown(items: List<Expr>, tenv: TypeEnv): Pred {
  return match items {
    [] => Yes,
    [item, ...rest] => match knownExpr(e: item, tenv: tenv) {
      KUnknown => No,
      _ => allExprsKnown(items: rest, tenv: tenv),
    },
  }
}

function knownBinary(op: BinOp, left: Known, right: Known): Known {
  return match op {
    OpEq => knownEquality(left: left, right: right, negate: No),
    OpNe => knownEquality(left: left, right: right, negate: Yes),
    OpAnd => match left {
      KBool(value: lv) => match right {
        KBool(value: rv) => KBool(value: lv == LitTrue && rv == LitTrue ? LitTrue : LitFalse),
        _ => KUnknown,
      },
      _ => KUnknown,
    },
    OpOr => match left {
      KBool(value: lv) => match right {
        KBool(value: rv) => KBool(value: lv == LitTrue || rv == LitTrue ? LitTrue : LitFalse),
        _ => KUnknown,
      },
      _ => KUnknown,
    },
    OpLt => knownOrdering(op: op, left: left, right: right),
    OpLe => knownOrdering(op: op, left: left, right: right),
    OpGt => knownOrdering(op: op, left: left, right: right),
    OpGe => knownOrdering(op: op, left: left, right: right),
    _ => KUnknown,
  }
}

function knownOrdering(op: BinOp, left: Known, right: Known): Known {
  return match left {
    KInt(value: leftValue) => match right {
      KInt(value: rightValue) => KBool(value: match op {
        OpLt => leftValue < rightValue ? LitTrue : LitFalse,
        OpLe => leftValue <= rightValue ? LitTrue : LitFalse,
        OpGt => leftValue > rightValue ? LitTrue : LitFalse,
        OpGe => leftValue >= rightValue ? LitTrue : LitFalse,
        _ => LitFalse,
      }),
      _ => KUnknown,
    },
    KStr(value: leftValue) => match right {
      KStr(value: rightValue) => KBool(value: match string.compare(
        left: leftValue,
        right: rightValue,
      ) {
        Less => match op { OpLt => LitTrue, OpLe => LitTrue, _ => LitFalse },
        Equal => match op { OpLe => LitTrue, OpGe => LitTrue, _ => LitFalse },
        Greater => match op { OpGt => LitTrue, OpGe => LitTrue, _ => LitFalse },
      }),
      _ => KUnknown,
    },
    _ => KUnknown,
  }
}

function knownEquality(left: Known, right: Known, negate: Pred): Known {
  let equal = match left {
    KBool(value: lv) => match right {
      KBool(value: rv) => Some(if (lv == rv) { produce Yes } else { produce No }),
      KUnknown => None,
      _ => Some(No),
    },
    KInt(value: lv) => match right {
      KInt(value: rv) => Some(if (lv == rv) { produce Yes } else { produce No }),
      KNotInts(values: values) => if (intInList(value: lv, values: values) == Yes) {
        produce Some(No)
      } else {
        produce None
      },
      KUnknown => None,
      _ => Some(No),
    },
    KFloatZero => match right {
      KFloatZero => Some(Yes),
      KUnknown => None,
      _ => Some(No),
    },
    KNotInts(values: values) => match right {
      KInt(value: rv) => if (intInList(value: rv, values: values) == Yes) {
        produce Some(No)
      } else {
        produce None
      },
      _ => None,
    },
    KStr(value: lv) => match right {
      KStr(value: rv) => Some(if (lv == rv) { produce Yes } else { produce No }),
      KUnknown => None,
      _ => Some(No),
    },
    KTag(name: lv) => match right {
      KTag(name: rv) => Some(if (lv == rv) { produce Yes } else { produce No }),
      KUnknown => None,
      _ => Some(No),
    },
    KRecord(fields: _) => None,
    KUnknown => None,
  }
  return match equal {
    None => KUnknown,
    Some(value) => if (negate == Yes) {
      produce if (value == Yes) { produce KBool(value: LitFalse) } else { produce KBool(value: LitTrue) }
    } else {
      produce if (value == Yes) { produce KBool(value: LitTrue) } else { produce KBool(value: LitFalse) }
    },
  }
}

function intInList(value: Int, values: List<Int>): Pred {
  return match values {
    [] => No,
    [item, ...rest] => if (item == value) {
      produce Yes
    } else {
      produce intInList(value: value, values: rest)
    },
  }
}

type Matchability =
  | MatchUnknown
  | MatchCan
  | MatchCannot

function checkImpossiblePatterns(
  known: Known,
  pats: List<Pattern>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match pats {
    [] => diags,
    [p, ...rest] => {
      let next = match patternMatchability(known: known, pat: p) {
        MatchCannot => list.append(
          item: diag.errorHint(
            code: "E0806",
            span: span,
            message: "match arm can never match the known scrutinee on this path",
            hint: "remove this arm or use a non-constant scrutinee",
          ),
          onto: diags,
        ),
        _ => diags,
      }
      produce checkImpossiblePatterns(
        known: known,
        pats: rest,
        span: span,
        diags: next,
      )
    },
  }
}

function patternMatchability(known: Known, pat: Pattern): Matchability {
  if (isCatchAll(pat: pat) == Yes) {
    return MatchCan
  } else {
    return match known {
      KUnknown => MatchUnknown,
      KBool(value: knownValue) => match patternForMatching(pat: pat) {
        PLitBool(value: patternValue) => if (knownValue == patternValue) {
          produce MatchCan
        } else {
          produce MatchCannot
        },
        _ => MatchUnknown,
      },
      KInt(value: knownValue) => match patternForMatching(pat: pat) {
        PLitInt(value: patternValue) => if (knownValue == patternValue) {
          produce MatchCan
        } else {
          produce MatchCannot
        },
        _ => MatchUnknown,
      },
      KFloatZero => MatchUnknown,
      KNotInts(values: values) => match patternForMatching(pat: pat) {
        PLitInt(value: patternValue) => if (intInList(
          value: patternValue,
          values: values,
        ) == Yes) {
          produce MatchCannot
        } else {
          produce MatchUnknown
        },
        _ => MatchUnknown,
      },
      KStr(value: knownValue) => match patternForMatching(pat: pat) {
        PLitStr(value: patternValue) => if (knownValue == patternValue) {
          produce MatchCan
        } else {
          produce MatchCannot
        },
        _ => MatchUnknown,
      },
      KTag(name: knownName) => match patternForMatching(pat: pat) {
        PCtor(name: patternName, args: _) => if (knownName == patternName) {
          produce MatchCan
        } else {
          produce MatchCannot
        },
        _ => MatchUnknown,
      },
      KRecord(fields: _) => MatchUnknown,
    }
  }
}

function allMatchArmsRebuild(arms: List<MatchArm>): Pred {
  return match arms {
    [] => No,
    [arm, ...rest] => if (patternRebuiltBy(pat: arm.pattern, body: arm.body) == No) { produce No } else { produce match rest { [] => Yes, _ => allMatchArmsRebuild(arms: rest) } },
  }
}


function anyMatchGuard(guards: List<Option<Expr>>): Pred {
  return match guards {
    [] => No,
    [guard, ...rest] => match guard {
      Some(_) => Yes,
      None => anyMatchGuard(guards: rest),
    },
  }
}

function patternRebuiltBy(pat: Pattern, body: Expr): Pred {
  return match pat {
    PResolvedCtor(resolved) => resolvedConstructorRebuiltBy(resolved: resolved, body: body),
    PAlias(pattern: pattern, name: name) => match body { EVar(name: used, span: _) => used == name ? Yes : patternRebuiltBy(pat: pattern, body: body), _ => patternRebuiltBy(pat: pattern, body: body) },
    PBind(name: name, linear: _) => match body {
      EVar(name: bodyName, span: _) => if (name == bodyName) { produce Yes } else { produce No },
      _ => No,
    },
    PCtor(name: name, args: args) => match body {
      EVar(name: bodyName, span: _) => match args {
        [] => if (name == bodyName) { produce Yes } else { produce No },
        _ => No,
      },
      ECall(callee: callee, args: values, span: _) => match callee {
        EVar(name: bodyName, span: _) => if (name == bodyName) {
          produce sourceConstructorArgumentsRebuiltBy(patterns: args, arguments: values)
        } else {
          produce No
        },
        _ => No,
      },
      _ => No,
    },
    PList(items: items, rest: None) => match body {
      EList(items: values, span: _) => patternsRebuiltBy(pats: items, bodies: values),
      _ => No,
    },
    _ => No,
  }
}

function patternsRebuiltBy(pats: List<Pattern>, bodies: List<Expr>): Pred {
  return match pats {
    [] => match bodies { [] => Yes, _ => No },
    [pat, ...patRest] => match bodies {
      [] => No,
      [body, ...bodyRest] => if (patternRebuiltBy(pat: pat, body: body) == Yes) {
        produce patternsRebuiltBy(pats: patRest, bodies: bodyRest)
      } else {
        produce No
      },
    },
  }
}

/// Finite constructors for residual match checking.  Built-in ADTs are known
/// directly; user ADTs are registered under a private type-environment key by
/// `bindDeclType`.
function matchCtorNames(scrutTy: Ty, tenv: TypeEnv): Option<List<String>> {
  return match scrutTy {
    TOption(item: _) => Some(["None", "Some"]),
    TResult(ok: _, err: _) => Some(["Ok", "Err"]),
    TNamed(typeName) | TApplied(name: typeName, args: _) => nominalMatchCtorNames(name: typeName, tenv: tenv),
    _ => None,
  }
}

function nominalMatchCtorNames(name: String, tenv: TypeEnv): Option<List<String>> {
  return match lookupTy(tenv: tenv, name: typeSubsetName(typeName: name)) {
    TRecord(fields: fields) => Some(recordFieldNames(fields: fields)),
    _ => match lookupTy(tenv: tenv, name: typeCtorSetName(typeName: name)) {
      TRecord(fields: fields) => Some(recordFieldNames(fields: fields)),
      _ => match lookupTy(tenv: tenv, name: importedCtorSetName(typeName: name)) {
        TRecord(fields: fields) => Some(recordFieldNames(fields: fields)),
        _ => None,
      },
    },
  }
}

function residualBindingKey(name: String, tenv: TypeEnv): Option<String> {
  return match lookupBindingIdentityNative(binds: typeBindsForName(tenv: tenv, name: name), name: name) {
    None => None,
    Some(identity) => Some("__uno_residual_binding_$" + util.intToString(n: identity) + "$" + name),
  }
}

function matchScrutineeCtorNames(scrut: Expr, scrutTy: Ty, tenv: TypeEnv): Option<List<String>> {
  let domain = matchCtorNames(scrutTy: scrutTy, tenv: tenv)
  return match scrut {
    EVar(name: name, span: _) => match domain {
      None => None,
      Some(names) => match residualBindingKey(name: name, tenv: tenv) {
        None => Some(names),
        Some(key) => match lookupTy(tenv: tenv, name: key) {
          TRecord(fields: fields) => Some(recordFieldNames(fields: fields)),
          _ => Some(names),
        },
      },
    },
    _ => domain,
  }
}

function bindResidualPattern(pat: Pattern, constructors: List<NamedValue<Ty>>, tenv: TypeEnv): TypeEnv {
  return match pat {
    PBind(name: name, linear: _) => bindResidualName(name: name, constructors: constructors, tenv: tenv),
    PAlias(pattern: inner, name: name) => bindResidualPattern(pat: inner, constructors: constructors, tenv: bindResidualName(name: name, constructors: constructors, tenv: tenv)),
    _ => tenv,
  }
}

function bindResidualName(name: String, constructors: List<NamedValue<Ty>>, tenv: TypeEnv): TypeEnv {
  return match residualBindingKey(name: name, tenv: tenv) {
    None => tenv,
    Some(key) => bindTy(tenv: tenv, name: key, ty: TRecord(fields: constructors)),
  }
}

/// E0807 is a source-style rule for local ADTs and prelude sum types, regardless
/// of imported metadata.
function singletonResidualNeedsConstructor(names: List<String>, scrutTy: Ty, tenv: TypeEnv): Pred {
  return match names {
    [_] => match scrutTy {
      TOption(item: _) | TResult(ok: _, err: _) | TAsyncResult(ok: _, err: _) => Yes,
      TNamed(name) | TApplied(name: name, args: _) => hasTyBinding(tenv: tenv, name: typeCtorSetName(typeName: name)),
      _ => No,
    },
    _ => No,
  }
}

/// R-MATCH-RESIDUAL / E0807: once all but one constructor have been covered,
/// spelling the final arm as `_` or a bare binding loses useful type
/// information and obscures the variant. Require the remaining constructor.
function checkSingletonResidualCatchAll(
  pats: List<Pattern>,
  remaining: Option<List<String>>,
  scrutTy: Ty,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match remaining {
    None => diags,
    Some(names) => match pats {
      [] => diags,
      [pat, ...rest] => if (isCatchAll(pat: pat) == Yes) {
        produce match names {
          [only] => singletonResidualNeedsConstructor(names: names, scrutTy: scrutTy, tenv: tenv) == Yes ? list.append(
            item: diag.errorHint(
              code: "E0807",
              span: span,
              message: "catch-all is not allowed when only `" + only
                + "` remains — name the constructor",
              hint: "write an explicit `" + only + "` / `" + only
                + "(…)` arm instead of `_` or a bare binding",
            ),
            onto: diags,
          ) : diags,
          _ => diags,
        }
      } else {
        produce checkSingletonResidualCatchAll(
          pats: rest,
          remaining: Some(removeCoveredCtor(names: names, pat: pat)),
          scrutTy: scrutTy,
          tenv: tenv,
          span: span,
          diags: diags,
        )
      },
    },
  }
}

/// A constructor only leaves the residual when its payload is fully covered;
/// `Some(0)` must not eliminate the whole `Some` variant.
function removeCoveredCtor(names: List<String>, pat: Pattern): List<String> {
  return match names {
    [] => [],
    _ => match patternForMatching(pat: pat) {
      PCtor(name: name, args: args) => allPatternsCatchAll(pats: patternArgumentValues(arguments: args)) == Yes
        ? removeCtorName(names: names, ctor: name)
        : names,
      _ => names,
    },
  }
}

function removeCtorName(names: List<String>, ctor: String): List<String> {
  return match names {
    [] => [],
    [name, ...rest] => name == ctor ? rest : list.prepend(item: name, onto: removeCtorName(names: rest, ctor: ctor)),
  }
}

function allPatternsCatchAll(pats: List<Pattern>): Pred {
  return match pats {
    [] => Yes,
    [pat, ...rest] => if (isCatchAll(pat: pat) == Yes) {
      produce allPatternsCatchAll(pats: rest)
    } else {
      produce No
    },
  }
}

function checkLetPattern(pat: Pattern, value: Expr, ty: Ty, tenv: TypeEnv, diags: List<Diagnostic>, span: Span): List<Diagnostic> {
  let checked = privatePatternDiagnostics(pat: pat, ty: ty, tenv: tenv, diags: diags, span: span)
  if (ty == THole || ty == TNever || exhaustHead(pat: pat, ty: ty) == ExHeadWild) {
    return checked
  }
  return match resolvePattern(pat: pat, ty: ty, tenv: tenv) {
    Err(_) => checked,
    Ok(pattern) => {
      let domain = exhaustSignature(ty: ty, tenv: tenv)
      // A direct constructor expression fixes the outer tag, not its payload.
      let ctors = match domain {
        None => None,
        Some(names) => match constructorNameOfExpr(e: value) {
          Some(name) => nameInEnv(name: name, names: names) == Yes ? Some([name]) : Some(names),
          None => Some(names),
        },
      }
      produce match exhaustMissingFirst(rows: [[pattern]], ty: ty, restTys: [], ctors: ctors, tenv: tenv) {
        None => checked,
        Some(witnesses) => list.append(
          item: diag.errorHint(
            code: "E0801",
            span: span,
            message: "refutable `let` pattern: missing pattern(s) " + exhaustRenderWitnesses(witnesses: witnesses),
            hint: "use `match` to handle the other cases",
          ),
          onto: checked,
        ),
      }
    },
  }
}

function checkMatchExhaust(
  pats: List<Pattern>,
  armCount: Int,
  scrutTy: Ty,
  remaining: Option<List<String>>,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  let d0 = checkRedundantPatterns(
    pats: pats,
    seen: [],
    covered: No,
    span: span,
    diags: diags,
  )
  let checked = if (armCount < 2) {
    produce list.append(
      item: diag.error(
        code: "E0804",
        span: span,
        message: "match must have at least two arms",
      ),
      onto: d0,
    )
  } else { produce d0 }
  if (exhaustAnyIrrefutable(pats: pats, ty: scrutTy) == Yes) {
    return checked
  }
  let uncovered = match remaining {
    None => None,
    Some(names) => Some(list.fold(over: pats, from: names, with: (left: List<String>, pat: Pattern) => removeCoveredCtor(names: left, pat: pat))),
  }
  return match uncovered {
    Some([]) => checked,
    _ => {
      let ctors = match uncovered { Some(names) => Some(names), None => exhaustSignature(ty: scrutTy, tenv: tenv) }
      produce match exhaustMissingFirst(rows: list.map(over: pats, transform: (pat: Pattern) => [pat]), ty: scrutTy, restTys: [], ctors: ctors, tenv: tenv) {
        None => checked,
        Some(witnesses) => {
          let singleton = match uncovered {
            None => No,
            Some(names) => singletonResidualNeedsConstructor(names: names, scrutTy: scrutTy, tenv: tenv),
          }
          produce list.append(
            item: diag.errorHint(
              code: "E0801",
              span: span,
              message: "non-exhaustive match: missing pattern(s) " + exhaustRenderWitnesses(witnesses: witnesses),
              hint: singleton == Yes ? "add an arm for the missing case" : "add an arm for the missing case, or a final `_` arm",
            ),
            onto: checked,
          )
        },
      }
    },
  }
}

function exhaustAnyIrrefutable(pats: List<Pattern>, ty: Ty): Pred {
  return match pats {
    [] => No,
    [pat, ...rest] => exhaustHead(pat: pat, ty: ty) == ExHeadWild ? Yes : exhaustAnyIrrefutable(pats: rest, ty: ty),
  }
}

type ExhaustWitness =
  | ExWild
  | ExCtor(name: String, args: List<ExhaustWitness>)

type ExhaustHead =
  | ExHeadWild
  | ExHeadCtor(name: String)
  | ExHeadLiteral

function exhaustHead(pat: Pattern, ty: Ty): ExhaustHead {
  return match pat {
    PWild => ExHeadWild,
    PBind(name: _, linear: _) => ExHeadWild,
    PLitVoid => ty == TUnit ? ExHeadWild : ExHeadLiteral,
    PLitInt(value: _) => ExHeadLiteral,
    PLitStr(value: _) => ExHeadLiteral,
    PLitBool(value: value) => ExHeadCtor(name: value == LitTrue ? "true" : "false"),
    PAlias(pattern: inner, name: _) => exhaustHead(pat: inner, ty: ty),
    PResolvedCtor(resolved) => ExHeadCtor(name: ast.resolvedConstructorLayout(resolved: resolved).name),
    PCtor(name: name, args: _) => ExHeadCtor(name: name),
    PList(items: [], rest: Some(_)) => match ty { TList(item: _) => ExHeadWild, _ => ExHeadLiteral },
    PList(items: [], rest: None) => ExHeadCtor(name: "[]"),
    PList(items: _, rest: _) => ExHeadCtor(name: "[..]"),
  }
}

function exhaustWilds(count: Int): List<Pattern> {
  return count <= 0 ? [] : list.prepend(item: PWild, onto: exhaustWilds(count: match count - 1 { Ok(next) => next, Err(_) => 0 }))
}

function exhaustWitnessWilds(tys: List<Ty>): List<ExhaustWitness> {
  return match tys {
    [] => [],
    [_, ...rest] => list.prepend(item: ExWild, onto: exhaustWitnessWilds(tys: rest)),
  }
}

function exhaustHoles(count: Int): List<Ty> {
  return count <= 0 ? [] : list.prepend(item: THole, onto: exhaustHoles(count: match count - 1 { Ok(next) => next, Err(_) => 0 }))
}

function exhaustConcat<T>(left: List<T>, right: List<T>): List<T> {
  return match left {
    [] => right,
    [item, ...rest] => list.prepend(item: item, onto: exhaustConcat(left: rest, right: right)),
  }
}

function exhaustColumnHasTest(rows: List<List<Pattern>>, ty: Ty): Pred {
  return match rows {
    [] => No,
    [[pat, ..._], ...rest] => exhaustHead(pat: pat, ty: ty) != ExHeadWild ? Yes : exhaustColumnHasTest(rows: rest, ty: ty),
    [[], ...rest] => exhaustColumnHasTest(rows: rest, ty: ty),
  }
}

function exhaustDefaultRows(rows: List<List<Pattern>>, ty: Ty): List<List<Pattern>> {
  return match rows {
    [] => [],
    [row, ...rest] => match row {
      [pat, ...tail] => match exhaustHead(pat: pat, ty: ty) {
        ExHeadWild => list.prepend(item: tail, onto: exhaustDefaultRows(rows: rest, ty: ty)),
        _ => exhaustDefaultRows(rows: rest, ty: ty),
      },
      [] => exhaustDefaultRows(rows: rest, ty: ty),
    },
  }
}

function exhaustArgs(pat: Pattern, arity: Int): List<Pattern> {
  return match pat {
    PAlias(pattern: inner, name: _) => exhaustArgs(pat: inner, arity: arity),
    PResolvedCtor(resolved) => exhaustResolvedArgs(fields: ast.resolvedConstructorFields(resolved: resolved), index: 0, arity: arity),
    PCtor(name: _, args: args) => exhaustPadArgs(items: patternArgumentValues(arguments: args), arity: arity),
    PList(items: [first, ...more], rest: rest) => [first, PList(items: more, rest: rest)],
    _ => exhaustWilds(count: arity),
  }
}

function exhaustResolvedArgs(fields: List<ConstructorPatternField>, index: Int, arity: Int): List<Pattern> {
  return match fields {
    [] => exhaustWilds(count: match arity - index { Ok(left) => left, Err(_) => 0 }),
    _ => if (index >= arity) {
      produce []
    } else {
      produce list.prepend(
        item: match findResolvedPatternField(fields: fields, index: index) { Some(pattern) => pattern, None => PWild },
        onto: exhaustResolvedArgs(fields: fields, index: match index + 1 { Ok(next) => next, Err(_) => arity }, arity: arity),
      )
    },
  }
}

function exhaustPadArgs(items: List<Pattern>, arity: Int): List<Pattern> {
  return match items {
    [] => exhaustWilds(count: arity),
    [item, ...rest] => arity <= 0 ? [] : list.prepend(item: item, onto: exhaustPadArgs(items: rest, arity: match arity - 1 { Ok(next) => next, Err(_) => 0 })),
  }
}

function exhaustSpecialize(rows: List<List<Pattern>>, ctor: String, arity: Int, ty: Ty): List<List<Pattern>> {
  return match rows {
    [] => [],
    [row, ...rest] => match row {
      [pat, ...tail] => match exhaustHead(pat: pat, ty: ty) {
        ExHeadWild => list.prepend(item: exhaustConcat(left: exhaustWilds(count: arity), right: tail), onto: exhaustSpecialize(rows: rest, ctor: ctor, arity: arity, ty: ty)),
        ExHeadCtor(name: name) => if (name == ctor) {
          produce list.prepend(item: exhaustConcat(left: exhaustArgs(pat: pat, arity: arity), right: tail), onto: exhaustSpecialize(rows: rest, ctor: ctor, arity: arity, ty: ty))
        } else {
          produce exhaustSpecialize(rows: rest, ctor: ctor, arity: arity, ty: ty)
        },
        ExHeadLiteral => exhaustSpecialize(rows: rest, ctor: ctor, arity: arity, ty: ty),
      },
      [] => exhaustSpecialize(rows: rest, ctor: ctor, arity: arity, ty: ty),
    },
  }
}

function exhaustPatternArity(pat: Pattern): Option<Int> {
  return match pat {
    PAlias(pattern: inner, name: _) => exhaustPatternArity(pat: inner),
    PResolvedCtor(resolved) => match list.length(of: ast.resolvedConstructorLayout(resolved: resolved).value) { Ok(count) => Some(count), Err(_) => None },
    PCtor(name: _, args: args) => match list.length(of: args) { Ok(count) => Some(count), Err(_) => None },
    _ => None,
  }
}

function exhaustArity(ctor: String, rows: List<List<Pattern>>, ty: Ty, tenv: TypeEnv): Int {
  if (ctor == "[]" || ctor == "true" || ctor == "false") {
    return 0
  } else if (ctor == "[..]") {
    return 2
  } else {
    return match exhaustRowArity(ctor: ctor, rows: rows) {
      Some(count) => count,
      None => match constructorPatternSignature(name: ctor, ty: ty, tenv: tenv) {
        Ok(signature) => match list.length(of: signature.value) { Ok(count) => count, Err(_) => 0 },
        Err(_) => 0,
      },
    }
  }
}

function exhaustRowArity(ctor: String, rows: List<List<Pattern>>): Option<Int> {
  return match rows {
    [] => None,
    [row, ...rest] => match row {
      [pat, ..._] => match exhaustHead(pat: pat, ty: THole) {
        ExHeadCtor(name: name) => name == ctor ? exhaustPatternArity(pat: pat) : exhaustRowArity(ctor: ctor, rows: rest),
        _ => exhaustRowArity(ctor: ctor, rows: rest),
      },
      [] => exhaustRowArity(ctor: ctor, rows: rest),
    },
  }
}

function exhaustHasCtor(rows: List<List<Pattern>>, ctor: String): Pred {
  return match rows {
    [] => No,
    [row, ...rest] => match row {
      [pat, ..._] => match exhaustHead(pat: pat, ty: THole) {
        ExHeadCtor(name: name) => name == ctor ? Yes : exhaustHasCtor(rows: rest, ctor: ctor),
        _ => exhaustHasCtor(rows: rest, ctor: ctor),
      },
      [] => exhaustHasCtor(rows: rest, ctor: ctor),
    },
  }
}

function exhaustFirstUnused(names: List<String>, rows: List<List<Pattern>>): Option<String> {
  return match names {
    [] => None,
    [name, ...rest] => exhaustHasCtor(rows: rows, ctor: name) == Yes ? exhaustFirstUnused(names: rest, rows: rows) : Some(name),
  }
}

function exhaustSignature(ty: Ty, tenv: TypeEnv): Option<List<String>> {
  return match ty {
    TBool => Some(["true", "false"]),
    TOption(item: _) => Some(["None", "Some"]),
    TResult(ok: _, err: _) => Some(["Ok", "Err"]),
    TList(item: _) => Some(["[]", "[..]"]),
    TNamed(name) => exhaustNamedSignature(name: name, tenv: tenv),
    TApplied(name: name, args: _) => exhaustNamedSignature(name: name, tenv: tenv),
    _ => None,
  }
}

function exhaustNamedSignature(name: String, tenv: TypeEnv): Option<List<String>> {
  return match nominalMatchCtorNames(name: name, tenv: tenv) {
    Some(names) => Some(names),
    None => match builtinNominalConstructors(name: name, constructors: builtinConstructorTypes, acc: []) {
      [] => None,
      names => Some(names),
    },
  }
}

function builtinNominalConstructors(name: String, constructors: List<NamedValue<Ty>>, acc: List<String>): List<String> {
  return match constructors {
    [] => list.reverse(of: acc),
    [constructor, ...rest] => builtinNominalConstructors(
      name: name,
      constructors: rest,
      acc: match constructor.value { TNamed(owner) => owner == name ? list.prepend(item: constructor.name, onto: acc) : acc, _ => acc },
    ),
  }
}

function exhaustPrefixHasPattern(row: List<Pattern>, count: Int): Pred {
  return count <= 0 ? No : match row {
    [] => No,
    [pat, ...rest] => match exhaustHead(pat: pat, ty: THole) {
      ExHeadWild => exhaustPrefixHasPattern(row: rest, count: match count - 1 { Ok(next) => next, Err(_) => 0 }),
      _ => Yes,
    },
  }
}

function exhaustAnyPrefixPattern(rows: List<List<Pattern>>, count: Int): Pred {
  return match rows {
    [] => No,
    [row, ...rest] => exhaustPrefixHasPattern(row: row, count: count) == Yes ? Yes : exhaustAnyPrefixPattern(rows: rest, count: count),
  }
}

/// Fields that no row inspects are never typed, so wide enums do not pay for a
/// signature lookup per constructor.
function exhaustFieldTypes(ty: Ty, ctor: String, arity: Int, rows: List<List<Pattern>>, tenv: TypeEnv): List<Ty> {
  if (arity == 0 || exhaustAnyPrefixPattern(rows: rows, count: arity) == No) {
    return exhaustHoles(count: arity)
  } else if (ctor == "[..]") {
    return match ty { TList(item: item) => [item, ty], _ => [THole, ty] }
  } else {
    return match constructorPatternSignature(name: ctor, ty: ty, tenv: tenv) {
      Ok(signature) => list.map(over: signature.value, transform: (parameter: LabeledValue<Ty>) => parameter.value),
      Err(_) => exhaustHoles(count: arity),
    }
  }
}

function exhaustPrepend(witness: ExhaustWitness, rest: Option<List<ExhaustWitness>>): Option<List<ExhaustWitness>> {
  return match rest {
    None => None,
    Some(witnesses) => Some(list.prepend(item: witness, onto: witnesses)),
  }
}

function exhaustRebuild(ctor: String, arity: Int, witnesses: List<ExhaustWitness>): List<ExhaustWitness> {
  let split = exhaustSplit(count: arity, items: witnesses, taken: [])
  return list.prepend(item: ExCtor(name: ctor, args: split.first), onto: split.second)
}

type ExhaustSplit = ExhaustSplit(first: List<ExhaustWitness>, second: List<ExhaustWitness>)

function exhaustSplit(count: Int, items: List<ExhaustWitness>, taken: List<ExhaustWitness>): ExhaustSplit {
  return if (count <= 0) {
    produce ExhaustSplit(first: list.reverse(of: taken), second: items)
  } else {
    produce match items {
      [] => ExhaustSplit(first: list.reverse(of: taken), second: []),
      [item, ...rest] => exhaustSplit(count: match count - 1 { Ok(next) => next, Err(_) => 0 }, items: rest, taken: list.prepend(item: item, onto: taken)),
    }
  }
}

function exhaustRowAllWild(row: List<Pattern>, tys: List<Ty>): Pred {
  return match row {
    [] => Yes,
    [pat, ...rest] => match tys {
      [] => No,
      [ty, ...tail] => exhaustHead(pat: pat, ty: ty) == ExHeadWild ? exhaustRowAllWild(row: rest, tys: tail) : No,
    },
  }
}

function exhaustHasWildcardRow(rows: List<List<Pattern>>, tys: List<Ty>): Pred {
  return match rows {
    [] => No,
    [row, ...rest] => exhaustRowAllWild(row: row, tys: tys) == Yes ? Yes : exhaustHasWildcardRow(rows: rest, tys: tys),
  }
}

function exhaustZeroCounts(tys: List<Ty>): List<Int> {
  return match tys {
    [] => [],
    [_, ...rest] => list.prepend(item: 0, onto: exhaustZeroCounts(tys: rest)),
  }
}

function exhaustCountTests(row: List<Pattern>, tys: List<Ty>, counts: List<Int>): List<Int> {
  return match counts {
    [] => [],
    [count, ...more] => match row {
      [] => counts,
      [pat, ...rest] => match tys {
        [] => counts,
        [ty, ...tail] => list.prepend(
          item: exhaustHead(pat: pat, ty: ty) == ExHeadWild ? count : advanceCallIndex(index: count),
          onto: exhaustCountTests(row: rest, tys: tail, counts: more),
        ),
      },
    },
  }
}

function exhaustBestColumn(counts: List<Int>, index: Int, best: Int, bestCount: Int): Int {
  return match counts {
    [] => best,
    [count, ...rest] => count > bestCount
      ? exhaustBestColumn(counts: rest, index: advanceCallIndex(index: index), best: index, bestCount: count)
      : exhaustBestColumn(counts: rest, index: advanceCallIndex(index: index), best: best, bestCount: bestCount),
  }
}

type ExhaustSwap<T> = ExhaustSwap(selected: T, tail: List<T>)

function exhaustSwapColumn<T>(items: List<T>, index: Int): List<T> {
  if (index == 0) { return items }
  return match items {
    [] => panic("cannot swap a column in an empty row"),
    [first, ...tail] => {
      let swapped = exhaustSwapTail(items: tail, index: index, first: first)
      produce list.prepend(item: swapped.selected, onto: swapped.tail)
    },
  }
}

function exhaustSwapTail<T>(items: List<T>, index: Int, first: T): ExhaustSwap<T> {
  return match items {
    [] => panic("column index outside pattern matrix"),
    [item, ...rest] => if (index == 1) {
      produce ExhaustSwap(selected: item, tail: list.prepend(item: first, onto: rest))
    } else {
      let swapped = exhaustSwapTail(items: rest, index: match index - 1 { Ok(next) => next, Err(_) => panic("column index underflow") }, first: first)
      produce ExhaustSwap(selected: swapped.selected, tail: list.prepend(item: item, onto: swapped.tail))
    },
  }
}

function exhaustMissing(rows: List<List<Pattern>>, tys: List<Ty>, tenv: TypeEnv): Option<List<ExhaustWitness>> {
  return match tys {
    [] => match rows { [] => Some([]), _ => None },
    [_, ..._] => match rows {
      [] => Some(exhaustWitnessWilds(tys: tys)),
      _ => if (exhaustHasWildcardRow(rows: rows, tys: tys) == Yes) {
        produce None
      } else {
        let index = match tys {
          [_] => 0,
          _ => exhaustBestColumn(counts: list.fold(over: rows, from: exhaustZeroCounts(tys: tys), with: (counts: List<Int>, row: List<Pattern>) => exhaustCountTests(row: row, tys: tys, counts: counts)), index: 0, best: 0, bestCount: 0),
        }
        let selectedRows = index == 0 ? rows : list.map(over: rows, transform: (row: List<Pattern>) => exhaustSwapColumn(items: row, index: index))
        produce match exhaustSwapColumn(items: tys, index: index) {
          [] => panic("cannot split an empty pattern matrix"),
          [ty, ...restTys] => match exhaustMissingFirst(rows: selectedRows, ty: ty, restTys: restTys, ctors: exhaustSignature(ty: ty, tenv: tenv), tenv: tenv) {
            None => None,
            Some(witnesses) => Some(exhaustSwapColumn(items: witnesses, index: index)),
          },
        }
      },
    },
  }
}

function exhaustMissingFirst(rows: List<List<Pattern>>, ty: Ty, restTys: List<Ty>, ctors: Option<List<String>>, tenv: TypeEnv): Option<List<ExhaustWitness>> {
  if (exhaustColumnHasTest(rows: rows, ty: ty) == No) {
    return exhaustPrepend(witness: ExWild, rest: exhaustMissing(rows: exhaustDefaultRows(rows: rows, ty: ty), tys: restTys, tenv: tenv))
  }
  return match ctors {
    None => exhaustPrepend(witness: ExWild, rest: exhaustMissing(rows: exhaustDefaultRows(rows: rows, ty: ty), tys: restTys, tenv: tenv)),
    Some(names) => match exhaustFirstUnused(names: names, rows: rows) {
      None => exhaustMissingCtor(names: names, rows: rows, ty: ty, restTys: restTys, tenv: tenv),
      Some(unused) => exhaustPrepend(
        witness: ExCtor(name: unused, args: exhaustWitnessWilds(tys: exhaustHoles(count: exhaustArity(ctor: unused, rows: rows, ty: ty, tenv: tenv)))),
        rest: exhaustMissing(rows: exhaustDefaultRows(rows: rows, ty: ty), tys: restTys, tenv: tenv),
      ),
    },
  }
}

function exhaustMissingCtor(names: List<String>, rows: List<List<Pattern>>, ty: Ty, restTys: List<Ty>, tenv: TypeEnv): Option<List<ExhaustWitness>> {
  return match names {
    [] => None,
    [ctor, ...more] => {
      let arity = exhaustArity(ctor: ctor, rows: rows, ty: ty, tenv: tenv)
      let specialized = exhaustSpecialize(rows: rows, ctor: ctor, arity: arity, ty: ty)
      let fieldTys = exhaustFieldTypes(ty: ty, ctor: ctor, arity: arity, rows: specialized, tenv: tenv)
      produce match exhaustMissing(rows: specialized, tys: exhaustConcat(left: fieldTys, right: restTys), tenv: tenv) {
        Some(witnesses) => Some(exhaustRebuild(ctor: ctor, arity: arity, witnesses: witnesses)),
        None => exhaustMissingCtor(names: more, rows: rows, ty: ty, restTys: restTys, tenv: tenv),
      }
    },
  }
}

function exhaustRenderWitnesses(witnesses: List<ExhaustWitness>): String {
  return match witnesses {
    [] => "_",
    [first, ..._] => exhaustRenderWitness(witness: first),
  }
}

function exhaustRenderWitness(witness: ExhaustWitness): String {
  return match witness {
    ExWild => "_",
    ExCtor(name: "[]", args: _) => "[]",
    ExCtor(name: "[..]", args: [head, tail]) => "[" + exhaustRenderItems(head: head, tail: tail) + "]",
    ExCtor(name: name, args: []) => name,
    ExCtor(name: name, args: args) => name + "(" + exhaustRenderArgs(args: args) + ")",
  }
}

function exhaustRenderItems(head: ExhaustWitness, tail: ExhaustWitness): String {
  let first = exhaustRenderWitness(witness: head)
  return match tail {
    ExCtor(name: "[]", args: _) => first,
    ExCtor(name: "[..]", args: [nextHead, nextTail]) => first + ", " + exhaustRenderItems(head: nextHead, tail: nextTail),
    _ => first + ", ..._",
  }
}

function exhaustRenderArgs(args: List<ExhaustWitness>): String {
  return match args {
    [] => "",
    [only] => exhaustRenderWitness(witness: only),
    [first, ...rest] => exhaustRenderWitness(witness: first) + ", " + exhaustRenderArgs(args: rest),
  }
}

function checkRedundantPatterns(
  pats: List<Pattern>,
  seen: List<Pattern>,
  covered: Pred,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match pats {
    [] => diags,
    [p, ...rest] => {
      let duplicate = if (covered == Yes) {
        produce Yes
      } else if (anyPatternCovers(patterns: seen, candidate: p) == Yes) {
        produce Yes
      } else {
        produce No
      }
      let nextDiags = if (duplicate == Yes) {
        produce list.append(
          item: diag.errorHint(
            code: "E0802",
            span: span,
            message: "redundant match arm — this pattern is already covered",
            hint: "remove the arm or reorder patterns",
          ),
          onto: diags,
        )
      } else {
        produce diags
      }
      let nextSeen = list.prepend(item: p, onto: seen)
      produce checkRedundantPatterns(
        pats: rest,
        seen: nextSeen,
        covered: if (covered == Yes || isCatchAll(pat: p) == Yes) {
          produce Yes
        } else {
          produce No
        },
        span: span,
        diags: nextDiags,
      )
    },
  }
}

function anyPatternCovers(patterns: List<Pattern>, candidate: Pattern): Pred {
  return match patterns {
    [] => No,
    [pattern, ...rest] => if (patternCovers(earlier: pattern, later: candidate) == Yes) {
      produce Yes
    } else {
      produce anyPatternCovers(patterns: rest, candidate: candidate)
    },
  }
}

/// Whether every value selected by `later` was already selected by `earlier`.
/// Constructor identity alone is insufficient: Some(0) does not cover Some(n).
function patternCovers(earlier: Pattern, later: Pattern): Pred {

  return match earlier {
    PResolvedCtor(earlierResolved) => match later {
      PResolvedCtor(laterResolved) => {
        let earlierLayout = ast.resolvedConstructorLayout(resolved: earlierResolved)
        let laterLayout = ast.resolvedConstructorLayout(resolved: laterResolved)
        produce earlierLayout == laterLayout ? resolvedConstructorFieldsCover(earlier: ast.resolvedConstructorFields(resolved: earlierResolved), later: ast.resolvedConstructorFields(resolved: laterResolved)) : No
      },
      PAlias(pattern: pattern, name: _) => patternCovers(earlier: earlier, later: pattern),
      _ => No,
    },
    PAlias(pattern: pattern, name: _) => patternCovers(earlier: pattern, later: later),
    _ => match later {
      PAlias(pattern: pattern, name: _) => patternCovers(earlier: earlier, later: pattern),
      _ => match earlier {
    PWild => Yes,
    PBind(name: _, linear: _) => Yes,
    PLitInt(value: a) => match later {
      PLitInt(value: b) => if (a == b) { produce Yes } else { produce No },
      _ => No,
    },
    PLitStr(value: a) => match later {
      PLitStr(value: b) => if (a == b) { produce Yes } else { produce No },
      _ => No,
    },
    PLitBool(value: a) => match later {
      PLitBool(value: b) => if (a == LitTrue) {
        produce if (b == LitTrue) { produce Yes } else { produce No }
      } else {
        produce if (b == LitTrue) { produce No } else { produce Yes }
      },
      _ => No,
    },
    PLitVoid => match later { PLitVoid => Yes, _ => No },
    PCtor(name: a, args: aArgs) => match later {
      PCtor(name: b, args: bArgs) => if (a == b) {
        produce sourceConstructorArgumentsCover(earlier: aArgs, later: bArgs)
      } else {
        produce No
      },
      _ => No,
    },
    PResolvedCtor(_) => No,
    PAlias(pattern: pattern, name: _) => patternCovers(earlier: pattern, later: later),
    PList(items: aItems, rest: aRest) => match later {
      PList(items: bItems, rest: bRest) => {
        let prefix = patternListsPrefixCover(earlier: aItems, later: bItems)
        let aLen = match list.length(of: aItems) { Ok(v) => v, Err(_) => 0 }
        let bLen = match list.length(of: bItems) { Ok(v) => v, Err(_) => 0 }
        produce if (prefix == No) {
          produce No
        } else {
          produce match aRest {
            Some(_) => if (aLen <= bLen) { produce Yes } else { produce No },
            None => match bRest {
              None => if (aLen == bLen) { produce Yes } else { produce No },
              Some(_) => No,
            },
          }
        }
      },
      _ => No,
    },
  },
    },
  }
}

function patternListsCover(earlier: List<Pattern>, later: List<Pattern>): Pred {
  return match earlier {
    [] => match later { [] => Yes, _ => No },
    [a, ...aRest] => match later {
      [] => No,
      [b, ...bRest] => if (patternCovers(earlier: a, later: b) == Yes) {
        produce patternListsCover(earlier: aRest, later: bRest)
      } else {
        produce No
      },
    },
  }
}

function patternListsPrefixCover(earlier: List<Pattern>, later: List<Pattern>): Pred {
  return match earlier {
    [] => Yes,
    [a, ...aRest] => match later {
      [] => No,
      [b, ...bRest] => if (patternCovers(earlier: a, later: b) == Yes) {
        produce patternListsPrefixCover(earlier: aRest, later: bRest)
      } else {
        produce No
      },
    },
  }
}

function isCatchAll(pat: Pattern): Pred {
  return match pat {
    PResolvedCtor(resolved) => isCatchAll(pat: resolvedPatternSource(resolved: resolved)),
    PAlias(pattern: pattern, name: _) => isCatchAll(pat: pattern),
    PWild => Yes,
    PBind(name: _, linear: _) => Yes,
    _ => No,
  }
}

function matchHasCatchAll(arms: List<MatchArm>): Pred {
  return match arms {
    [] => No,
    [arm, ...rest] => isCatchAll(pat: arm.pattern) == Yes ? Yes : matchHasCatchAll(arms: rest),
  }
}

function checkMatchArms(
  scrut: Expr,
  arms: List<MatchArm>,
  remaining: Option<List<String>>,
  env: Env,
  tenv: TypeEnv,
  scrutTy: Ty,
  expected: Ty,
  valueUsed: Pred,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match arms {
    [] => diags,
    [MatchArm(pattern: pat, guard: guard, body: body), ...restArms] => {
          let dPattern = checkPatternAgainstType(
            pat: pat,
            ty: scrutTy,
            tenv: tenv,
            span: exprSpan(e: body),
            diags: diags,
          )
          let dPrivate = namesBindOnce(names: captureBoundPattern(pat: pat, bound: []), span: exprSpan(e: body), tenv: tenv, diags: privatePatternDiagnostics(
            pat: pat,
            ty: scrutTy,
            tenv: tenv,
            diags: dPattern,
            span: exprSpan(e: body),
          ))
          let env1 = bindPattern(pat: pat, env: env)
          let armTy = residualArmType(
            pat: pat,
            remaining: remaining,
            scrutTy: scrutTy,
            tenv: tenv,
          )
          let tenvRefined = refineScrutineePattern(
            scrut: scrut,
            pat: pat,
            scrutTy: armTy,
            tenv: tenv,
          )
          let bound = bindPatternKnown(
            pat: pat,
            known: knownExpr(e: scrut, tenv: tenv),
            tenv: bindPatternTy(pat: pat, ty: armTy, tenv: tenvRefined),
          )
          let tenv1 = if (isCatchAll(pat: pat) == Yes) {
            produce match remaining {
              Some(constructors) => if (Some(constructors) == matchCtorNames(scrutTy: armTy, tenv: tenv)) {
                produce bound
              } else {
                produce bindResidualPattern(pat: pat, constructors: list.map(over: constructors, transform: (name: String) => NamedValue(name: name, value: THole)), tenv: bound)
              },
              None => bound,
            }
          } else { produce bound }
          let dGuard = match guard {
            None => dPrivate,
            Some(condition) => checkToBoolExpr(
              e: condition,
              env: env1,
              tenv: tenv1,
              diags: checkConstIf(cond: condition, tenv: tenv1, diags: dPrivate),
            ),
          }
          let bodyEnv = match guard { None => tenv1, Some(condition) => refineCondition(e: condition, truthy: Yes, tenv: tenv1) }
          let d1 = if (valueUsed == Yes) {
            produce checkExpr(e: body, env: env1, tenv: bodyEnv, expected: expected, diags: dGuard)
          } else {
            // A braced arm owns its own value region even when discarded.
            produce match body {
              EProduce(inner: _, span: _) => checkStatementProduces(items: [body], diags: dGuard),
              EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) =>
                checkArmProduces(body: body, tenv: bodyEnv, diags: checkIfBranches(cond: cond, thenItems: thenItems, elseItems: elseItems, env: env1, tenv: bodyEnv, produced: THole, valueTail: No, diags: dGuard)),
              EBlock(items: items, span: _) =>
                checkArmProduces(body: body, tenv: bodyEnv, diags: checkExprs(items: items, env: env1, tenv: bodyEnv, expected: THole, diags: dGuard)),
              EMatch(scrut: inner, arms: innerArms, span: innerSpan) =>
                checkMatchExpr(scrut: inner, pats: innerArms, span: innerSpan, env: env1, tenv: bodyEnv, expected: THole, valueUsed: No, diags: dGuard),
              EReturn(inner: _, span: _) =>
                checkExpr(e: body, env: env1, tenv: bodyEnv, expected: THole, diags: dGuard),
              _ => checkDiscardedValue(e: body, tenv: bodyEnv, diags: checkExpr(e: body, env: env1, tenv: bodyEnv, expected: THole, diags: dGuard)),
            }
          }
          produce checkMatchArms(scrut: scrut, remaining: match guard {
              Some(_) => remaining,
              None => match remaining {
                None => None,
                Some(names) => Some(removeCoveredCtor(names: names, pat: pat)),
              },
            }, env: env, tenv: tenv, scrutTy: scrutTy, expected: expected, valueUsed: valueUsed, diags: d1, arms: restArms)
        },
  }
}

/// A constructor pattern must belong to the scrutinee's nominal ADT. Earlier
/// checking only used constructor names to bind payloads, which allowed
/// `Result` to be matched with `Some`/`None` and deferred the failure to a
/// non-exhaustive runtime panic.
function checkPatternAgainstType(
  pat: Pattern,
  ty: Ty,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match pat {
    PResolvedCtor(resolved) => checkPatternAgainstType(pat: resolvedPatternSource(resolved: resolved), ty: ty, tenv: tenv, span: span, diags: diags),
    PAlias(pattern: pattern, name: _) => checkPatternAgainstType(pat: pattern, ty: ty, tenv: tenv, span: span, diags: diags),
    PCtor(name: name, args: args) => if (name == "Some" || name == "None") {
      produce match ty {
        TOption(item: _) => checkConstructorPatternArguments(name: name, arguments: args, ty: ty, tenv: tenv, span: span, diags: diags),
        THole | TVar(_) => diags,
        _ => incompatibleBuiltinPattern(
          name: name,
          expected: "Option",
          actual: ty,
          span: span,
          diags: diags,
        ),
      }
    } else if (name == "Ok" || name == "Err") {
      produce match ty {
        TResult(ok: _, err: _) => checkConstructorPatternArguments(name: name, arguments: args, ty: ty, tenv: tenv, span: span, diags: diags),
        // A pending task has no constructors; only its awaited Result does.
        TAsyncResult(ok: _, err: _) => list.append(item: diag.errorHint(
          code: "E0401",
          span: span,
          message: "constructor `" + name + "` does not belong to `" + typeDisplay(t: ty) + "`",
          hint: "`await` the task first; `" + name + "` matches the awaited `Result`",
        ), onto: diags),
        THole | TVar(_) => diags,
        _ => incompatibleBuiltinPattern(
          name: name,
          expected: "Result",
          actual: ty,
          span: span,
          diags: diags,
        ),
      }
    } else if (constructorMatchesType(name: name, ty: ty, tenv: tenv) == Yes) {
      produce checkConstructorPatternArguments(name: name, arguments: args, ty: ty, tenv: tenv, span: span, diags: diags)
    } else if (constructorTypeKnown(name: name, tenv: tenv) == Yes) {
      produce incompatibleNominalPattern(
        name: name,
        actual: ty,
        span: span,
        diags: diags,
      )
    } else {
      // Some built-in protocol constructors (Ordering, Filter) are supplied
      // directly by the runtime and have no file-module constructor metadata.
      // Name resolution diagnoses genuinely unknown constructors separately.
      produce diags
    },
    PList(items: items, rest: _) => match ty {
      TList(item: itemTy) => checkPatternItemsAgainstType(
        pats: items,
        ty: itemTy,
        tenv: tenv,
        span: span,
        diags: diags,
      ),
      THole => diags,
      _ => list.append(
        item: diag.error(
          code: "E0401",
          span: span,
          message: "list pattern cannot match `" + tyName(t: ty) + "`",
        ),
        onto: diags,
      ),
    },
    PLitInt(value: _) => patternLiteralType(
      expected: TInt,
      actual: ty,
      label: "integer",
      span: span,
      diags: diags,
    ),
    PLitStr(value: _) => patternLiteralType(
      expected: TStr,
      actual: ty,
      label: "string",
      span: span,
      diags: diags,
    ),
    PLitBool(value: _) => patternLiteralType(
      expected: TBool,
      actual: ty,
      label: "boolean",
      span: span,
      diags: diags,
    ),
    PLitVoid => patternLiteralType(
      expected: TUnit,
      actual: ty,
      label: "void",
      span: span,
      diags: diags,
    ),
    _ => diags,
  }
}

function incompatibleBuiltinPattern(
  name: String,
  expected: String,
  actual: Ty,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return list.append(
    item: diag.errorHint(
      code: "E0401",
      span: span,
      message: "constructor `" + name + "` does not belong to `" + tyName(t: actual) + "`",
      hint: "`" + name + "` is a constructor of `" + expected + "`",
    ),
    onto: diags,
  )
}

function incompatibleNominalPattern(
  name: String,
  actual: Ty,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match actual {
    THole | TVar(_) => diags,
    _ => list.append(
      item: diag.error(
        code: "E0401",
        span: span,
        message: "constructor `" + name + "` does not belong to `" + tyName(t: actual) + "`",
      ),
      onto: diags,
    ),
  }
}

function constructorMatchesType(name: String, ty: Ty, tenv: TypeEnv): Pred {
  return match match constructorFamilyType(name: name, ty: ty, tenv: tenv) { None => THole, Some(parent) => lookupConstructorForType(name: name, ty: parent, binds: typeBindsForName(tenv: tenv, name: name)) } {
    THole => No,
    _ => Yes,
  }
}

function lookupConstructorForType(
  name: String,
  ty: Ty,
  binds: List<TypeBind>,
): Ty {
  return match binds {
    [] => THole,
    [binding, ...rest] => if (binding.name == name
      && constructorTyMatches(actual: ty, constructorTy: bindingStateType(state: binding.state)) == Yes) {
      produce bindingStateType(state: binding.state)
    } else {
      produce lookupConstructorForType(name: name, ty: ty, binds: rest)
    },
  }
}

function constructorTyMatches(actual: Ty, constructorTy: Ty): Pred {
  return match constructorTy {
    TFun(params: _, ret: ret) => tyEq(a: ret, b: actual),
    THole => No,
    result => tyEq(a: result, b: actual),
  }
}

function constructorTypeKnown(name: String, tenv: TypeEnv): Pred {
  return match lookupTy(tenv: tenv, name: name) {
    THole => No,
    _ => Yes,
  }
}







function checkPatternItemsAgainstType(
  pats: List<Pattern>,
  ty: Ty,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match pats {
    [] => diags,
    [pat, ...rest] => checkPatternItemsAgainstType(
      pats: rest,
      ty: ty,
      tenv: tenv,
      span: span,
      diags: checkPatternAgainstType(
        pat: pat,
        ty: ty,
        tenv: tenv,
        span: span,
        diags: diags,
      ),
    ),
  }
}

function patternLiteralType(
  expected: Ty,
  actual: Ty,
  label: String,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  if (tyEq(a: expected, b: actual) == Yes) {
    return diags
  }
  return list.append(
    item: diag.error(
      code: "E0401",
      span: span,
      message: label + " pattern cannot match `" + tyName(t: actual) + "`",
    ),
    onto: diags,
  )
}

function bindPatternKnown(pat: Pattern, known: Known, tenv: TypeEnv): TypeEnv {
  return match pat {
    PResolvedCtor(resolved) => bindPatternKnown(pat: resolvedPatternSource(resolved: resolved), known: known, tenv: tenv),
    PAlias(pattern: pattern, name: name) => bindPatternKnown(pat: pattern, known: known, tenv: bindKnownFact(tenv: tenv, name: name, expression: EVar(name: name, span: diag.span(start: 0, end: 0)), known: known)),
    PBind(name: name, linear: _) => bindKnownFact(
      tenv: tenv,
      name: name,
      expression: EVar(name: name, span: diag.span(start: 0, end: 0)),
      known: known,
    ),
    _ => tenv,
  }
}

function residualArmType(
  pat: Pattern,
  remaining: Option<List<String>>,
  scrutTy: Ty,
  tenv: TypeEnv,
): Ty {
  if (isCatchAll(pat: pat) == No) {
    return scrutTy
  } else {
    return match remaining {
      None => scrutTy,
      Some(constructors) => if (hasTyBinding(tenv: tenv, name: residualSubsetsKey()) == No || Some(constructors) == matchCtorNames(scrutTy: scrutTy, tenv: tenv)) {
        produce scrutTy
      } else { produce match scrutTy {
        TNamed(parent) => match lookupTy(
          tenv: tenv,
          name: residualSubsetKey(parent: parent, constructors: constructors),
        ) {
          THole => scrutTy,
          subset => subset,
        },
        TApplied(name: parent, args: args) => match lookupTy(
          tenv: tenv,
          name: residualSubsetKey(parent: parent, constructors: constructors),
        ) {
          TNamed(subset) => TApplied(name: subset, args: args),
          _ => scrutTy,
        },
        _ => scrutTy,
      } },
    }
  }
}

function refineScrutineePattern(scrut: Expr, pat: Pattern, scrutTy: Ty, tenv: TypeEnv): TypeEnv {
  return match scrut {
    EVar(name: _, span: _) => match patternForMatching(pat: pat) {
      PCtor(name: "Some", args: _) => match scrutTy {
        TOption(item: _) => refinePayloadExpression(e: scrut, constructorName: "Some", subject: scrutTy, tenv: tenv),
        _ => tenv,
      },
      PCtor(name: "Ok", args: _) => match scrutTy {
        TResult(ok: _, err: _) => refinePayloadExpression(e: scrut, constructorName: "Ok", subject: scrutTy, tenv: tenv),
        _ => tenv,
      },
      PCtor(name: "Err", args: _) => match scrutTy {
        TResult(ok: _, err: _) => refinePayloadExpression(e: scrut, constructorName: "Err", subject: scrutTy, tenv: tenv),
        _ => tenv,
      },
      _ => tenv,
    },
    _ => tenv,
  }
}

function unguardedPatterns(
  arms: List<MatchArm>,
  acc: List<Pattern>,
): List<Pattern> {
  return match arms {
    [] => acc,
    [MatchArm(pattern: pat, guard: guard, body: _), ...restArms] => unguardedPatterns(acc: match guard {
          None => list.append(item: pat, onto: acc),
          Some(_) => acc,
        }, arms: restArms),
  }
}

function bindPatternTy(pat: Pattern, ty: Ty, tenv: TypeEnv): TypeEnv {
  return match pat {
    PResolvedCtor(resolved) => bindPatternTy(pat: resolvedPatternSource(resolved: resolved), ty: ty, tenv: tenv),
    PAlias(pattern: pattern, name: name) => bindPatternTy(pat: pattern, ty: ty, tenv: bindTy(tenv: tenv, name: name, ty: ty)),
    PBind(name: name, linear: _) => bindTy(tenv: tenv, name: name, ty: ty),
    PCtor(name: name, args: args) => match constructorPatternSignature(name: name, ty: ty, tenv: tenv) {
      Err(_) => bindPatternArgsUnknown(pats: patternArgumentValues(arguments: args), tenv: tenv),
      Ok(constructor) => match resolveConstructorPatternArguments(constructor: constructor, arguments: args) {
        Err(_) => bindPatternArgsUnknown(pats: patternArgumentValues(arguments: args), tenv: tenv),
        Ok(PResolvedCtor(resolved)) => bindConstructorPatternFields(fields: ast.resolvedConstructorFields(resolved: resolved), parameters: constructor.value, tenv: tenv),
        Ok(_) => panic("constructor-pattern resolver must return a resolved constructor pattern"),
      },
    },
    PList(items: items, rest: rest) => match ty {
      TList(item: itemTy) => {
        let tenv1 = bindPatternItems(pats: items, itemTy: itemTy, tenv: tenv)
        produce match rest {
          None => tenv1,
          Some(name) => bindTy(
            tenv: tenv1,
            name: name,
            ty: TList(item: itemTy),
          ),
        }
      },
      _ => bindPatternArgsUnknown(pats: items, tenv: tenv),
    },
    _ => tenv,
  }
}

function bindPatternArgsUnknown(pats: List<Pattern>, tenv: TypeEnv): TypeEnv {
  return match pats {
    [] => tenv,
    [pat, ...rest] => bindPatternArgsUnknown(
      pats: rest,
      tenv: bindPatternTy(pat: pat, ty: THole, tenv: tenv),
    ),
  }
}




function bindPatternItems(pats: List<Pattern>, itemTy: Ty, tenv: TypeEnv): TypeEnv {
  return match pats {
    [] => tenv,
    [pat, ...rest] => bindPatternItems(
      pats: rest,
      itemTy: itemTy,
      tenv: bindPatternTy(pat: pat, ty: itemTy, tenv: tenv),
    ),
  }
}

function bindPattern(pat: Pattern, env: Env): Env {
  return match pat {
    PResolvedCtor(resolved) => bindPattern(pat: resolvedPatternSource(resolved: resolved), env: env),
    PAlias(pattern: pattern, name: name) => bindPattern(pat: pattern, env: bind(name: name, env: env)),
    PWild => env,
    PBind(name: name, linear: _) => bind(name: name, env: env),
    PLitInt(value: _) => env,
    PLitStr(value: _) => env,
    PLitBool(value: _) => env,
    PLitVoid => env,
    PCtor(name: _, args: args) => bindPatterns(pats: patternArgumentValues(arguments: args), env: env),
    PList(items: items, rest: rest) => {
      let env1 = bindPatterns(pats: items, env: env)
      produce match rest {
        None => env1,
        Some(name) => bind(name: name, env: env1),
      }
    },
  }
}

function bindPatterns(pats: List<Pattern>, env: Env): Env {
  return match pats {
    [] => env,
    [p, ...rest] => bindPatterns(pats: rest, env: bindPattern(pat: p, env: env)),
  }
}

// ─── R-RELEVANT (E0414) ────────────────────────────────────────────────
// Named value bindings must be used ≥1 in their scope. Pattern `_` and
// `let _ = e` bind nothing. Export module lets and function names are used.
// `let _ = e` does not count free vars in `e` as uses (no discard workaround).

/// `linear` marks a binding whose type is linear: unused ones get E0419 from
/// R-LINEAR, not the free-type E0414 (whose `_` advice is wrong for linears).
type Bind = Bind(name: String, span: Span, used: Pred, linear: Linearity)
type Frame = Frame(binds: List<Bind>)
type Stack = Stack(frames: List<Frame>)

function emptyStack(seed: Int): Stack {
  if (seed != 0) {
    return Stack(frames: [])
  }
  return Stack(frames: [Frame(binds: [])])
}

function stackPush(st: Stack): Stack {
  return Stack(frames: list.prepend(item: Frame(binds: []), onto: st.frames))
}

function stackBind(
  st: Stack,
  name: String,
  span: Span,
  alreadyUsed: Pred,
  linear: Linearity,
): Stack {
  if (name == "_") {
    return st
  } else {
    return match st.frames {
      [] => Stack(
        frames: [Frame(binds: [Bind(name: name, span: span, used: alreadyUsed, linear: linear)])],
      ),
      [fr, ...rest] => Stack(
        frames: list.prepend(
          item: Frame(
            binds: list.prepend(
              item: Bind(name: name, span: span, used: alreadyUsed, linear: linear),
              onto: fr.binds,
            ),
          ),
          onto: rest,
        ),
      ),
    }
  }
}

function stackCurrentHas(st: Stack, name: String): Pred {
  return match st.frames {
    [] => No,
    [fr, ..._] => currentBindsHave(binds: fr.binds, name: name),
  }
}

function currentBindsHave(binds: List<Bind>, name: String): Pred {
  return match binds {
    [] => No,
    [binding, ...rest] => if (binding.name == name) {
      produce Yes
    } else {
      produce currentBindsHave(binds: rest, name: name)
    },
  }
}

function stackMark(st: Stack, name: String): Stack {
  if (name == "_") {
    return st
  } else {
    return Stack(frames: markInFrames(frames: st.frames, name: name))
  }
}

type MarkBindResult =
  | MarkNotFound
  | MarkAlreadyUsed
  | MarkUpdated(binds: List<Bind>)

function markInFrames(frames: List<Frame>, name: String): List<Frame> {
  return match frames {
    [] => [],
    [fr, ...rest] => match markInBinds(binds: fr.binds, name: name) {
      MarkAlreadyUsed => frames,
      MarkUpdated(binds2) => list.prepend(item: Frame(binds: binds2), onto: rest),
      MarkNotFound => list.prepend(
        item: fr,
        onto: markInFrames(frames: rest, name: name),
      ),
    },
  }
}

function markInBinds(binds: List<Bind>, name: String): MarkBindResult {
  return match binds {
    [] => MarkNotFound,
    [b, ...rest] => if (b.name == name) {
      produce if (b.used == Yes) {
        produce MarkAlreadyUsed
      } else {
        produce MarkUpdated(
          binds: list.prepend(
            item: Bind(name: b.name, span: b.span, used: Yes, linear: b.linear),
            onto: rest,
          ),
        )
      }
    } else {
      produce match markInBinds(binds: rest, name: name) {
        MarkNotFound => MarkNotFound,
        MarkAlreadyUsed => MarkAlreadyUsed,
        MarkUpdated(rest2) => MarkUpdated(binds: list.prepend(item: b, onto: rest2)),
      }
    },
  }
}

function stackPopFlush(st: Stack, diags: List<Diagnostic>): RelR {
  return match st.frames {
    [] => RelR(st: st, diags: diags),
    [fr, ...rest] => RelR(
      st: Stack(frames: rest),
      diags: flushUnused(binds: fr.binds, diags: diags),
    ),
  }
}

type RelR = RelR(st: Stack, diags: List<Diagnostic>)

function flushUnused(binds: List<Bind>, diags: List<Diagnostic>): List<Diagnostic> {
  return match binds {
    [] => diags,
    [b, ...rest] => if (b.used == Yes || b.linear == Linear) {
      // Linear unused is reported by R-LINEAR as E0419 (precise; `_` is wrong
      // advice for a linear binding). Free unused remains E0414.
      produce flushUnused(binds: rest, diags: diags)
    } else {
      produce flushUnused(
        binds: rest,
        diags: list.append(
          item: diag.errorHint(
            code: "E0414",
            span: b.span,
            message: "unused binding `" + b.name + "`",
            hint: "every named value must be used at least once (R-RELEVANT); use the value, or ignore a match/let payload with `_` in a pattern (not `let _ = "
              + b.name
              + "` — that does not count as a use; parameters cannot be named `_`)",
          ),
          onto: diags,
        ),
      )
    },
  }
}

function checkRelevant(
  module: Module,
  linearTypeNames: List<String>,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  // Linear-name set for type-directed E0414 suppression (params / annotated
  // types). Binder-surface `=` also marks linear (covers unannotated lets).
  let lin0 = collectLinearNames(decls: module.decls, acc: emptyLinearNames(seed: 0))
  let lin = addLinearNameList(names: linearTypeNames, acc: lin0)
  let st0 = emptyStack(seed: 0)
  let st1 = bindModuleTops(decls: module.decls, st: st0, lin: lin)
  let r1 = checkRelevantDecls(decls: module.decls, st: st1, diags: diags, lin: lin)
  let r2 = stackPopFlush(st: r1.st, diags: r1.diags)
  return r2.diags
}

function bindModuleTops(decls: List<Decl>, st: Stack, lin: LinearNames): Stack {
  return match decls {
    [] => st,
    [d, ...rest] => match d {
      DLet(name: name, linear: binderLin, ty: ty, value: _, exported: exported, span: span) => {
        if (exported == Exported || binderLin == Linear) {
          produce bindModuleTops(decls: rest, st: st, lin: lin)
        } else {
          let tyLin = match ty {
            None => No,
            Some(t) => teIsStructurallyLinear(ty: t, names: lin),
          }
          produce if (tyLin == Yes) {
            produce bindModuleTops(decls: rest, st: st, lin: lin)
          } else {
            produce bindModuleTops(
              decls: rest,
              st: stackBind(
                st: st,
                name: name,
                span: span,
                alreadyUsed: No,
                linear: Unrestricted,
              ),
              lin: lin,
            )
          }
        }
      },
      _ => bindModuleTops(decls: rest, st: st, lin: lin),
    },
  }
}

function checkRelevantDecls(
  decls: List<Decl>,
  st: Stack,
  diags: List<Diagnostic>,
  lin: LinearNames,
): RelR {
  return match decls {
    [] => RelR(st: st, diags: diags),
    [d, ...rest] => {
      let r1 = checkRelevantDecl(d: d, st: st, diags: diags, lin: lin)
      produce checkRelevantDecls(decls: rest, st: r1.st, diags: r1.diags, lin: lin)
    },
  }
}

function checkRelevantDecl(
  d: Decl,
  st: Stack,
  diags: List<Diagnostic>,
  lin: LinearNames,
): RelR {
  return match d {
    DLaw(name: _, params: params, claim: claim, exported: _, span: _) => {
      let st1 = stackPush(st: st)
      let st2 = bindRelevantParams(params: params, st: st1, lin: lin)
      let r1 = checkRelevantBlock(items: [claim], st: st2, diags: diags, lin: lin)
      produce stackPopFlush(st: r1.st, diags: r1.diags)
    },
    DProof(target: _, params: _, body: _, span: _) => RelR(st: st, diags: diags),
    DFunction(name: _, generics: _, params: params, ret: _, body: body, exported: _, isAsync: _, span: _) => {
      let st1 = stackPush(st: st)
      let st2 = bindRelevantParams(params: params, st: st1, lin: lin)
      let r1 = checkRelevantBlock(items: body, st: st2, diags: diags, lin: lin)
      produce stackPopFlush(st: r1.st, diags: r1.diags)
    },
    DLet(name: _, linear: _, ty: _, value: value, exported: _, span: _) => {
      // Module-level let value uses outer stack (no nested flush for the value
      // alone); nested scopes inside the value still flush.
      let st1 = useExpr(e: value, st: st)
      produce checkExprNested(e: value, st: st1, diags: diags, lin: lin)
    },
    DTest(name: _, body: body, span: _) => {
      let st1 = stackPush(st: st)
      let r1 = checkRelevantBlock(items: body, st: st1, diags: diags, lin: lin)
      produce stackPopFlush(st: r1.st, diags: r1.diags)
    },
    _ => RelR(st: st, diags: diags),
  }
}

function bindRelevantParams(params: List<Param>, st: Stack, lin: LinearNames): Stack {
  return match params {
    [] => st,
    [p, ...rest] => bindRelevantParams(
      params: rest,
      st: stackBind(
        st: st,
        name: p.name,
        span: p.span,
        alreadyUsed: No,
        linear: teIsStructurallyLinear(ty: p.ty, names: lin) == Yes ? Linear : Unrestricted,
      ),
      lin: lin,
    ),
  }
}

function checkRelevantBlock(
  items: List<Expr>,
  st: Stack,
  diags: List<Diagnostic>,
  lin: LinearNames,
): RelR {
  return match items {
    [] => RelR(st: st, diags: diags),
    [e, ...rest] => match e {
      ELet(name: name, linear: binderLin, ty: ty, value: value, span: span) => {
        // `let _ = e` must not count free vars in `e` as uses.
        let st1 = if (name == "_") {
          produce st
        } else {
          produce useExpr(e: value, st: st)
        }
        let r1 = checkExprNested(e: value, st: st1, diags: diags, lin: lin)
        let duplicate = if (name == "_") {
          produce No
        } else {
          produce stackCurrentHas(st: r1.st, name: name)
        }
        let nextDiags = if (duplicate == Yes) {
          produce list.append(
            item: diag.errorHint(
              code: "E0417",
              span: span,
              message: "duplicate binding `" + name + "`",
              hint: "a name may be bound only once in the same scope (R-NO-REBIND)",
            ),
            onto: r1.diags,
          )
        } else {
          produce r1.diags
        }
        // Surface `=` binder or annotated linear type → suppress E0414.
        let tyLin = match ty {
          None => No,
          Some(t) => teIsStructurallyLinear(ty: t, names: lin),
        }
        let st2 = if (name == "_" || duplicate == Yes) {
          produce r1.st
        } else {
          produce stackBind(
            st: r1.st,
            name: name,
            span: span,
            alreadyUsed: No,
            linear: binderLin == Linear || tyLin == Yes ? Linear : Unrestricted,
          )
        }
        produce checkRelevantBlock(items: rest, st: st2, diags: nextDiags, lin: lin)
      },
      ELetPattern(pat: pat, value: value, span: _) => {
        let used = useExpr(e: value, st: st)
        let nested = checkExprNested(e: value, st: used, diags: diags, lin: lin)
        produce checkRelevantBlock(
          items: rest,
          st: bindRelevantPat(pat: pat, st: nested.st),
          diags: nested.diags,
          lin: lin,
        )
      },
      _ => {
        let st1 = useExpr(e: e, st: st)
        let r1 = checkExprNested(e: e, st: st1, diags: diags, lin: lin)
        produce checkRelevantBlock(items: rest, st: r1.st, diags: r1.diags, lin: lin)
      },
    },
  }
}

function useExpr(e: Expr, st: Stack): Stack {
  return match e {
    EVar(name: name, span: _) => stackMark(st: st, name: name),
    ECall(callee: callee, args: vals, span: _) =>
      useExprs(items: argumentValues(args: vals), st: useExpr(e: callee, st: st)),
    EBinary(op: _, left: left, right: right, span: _) =>
      useExpr(e: right, st: useExpr(e: left, st: st)),
    EUnary(op: _, operand: operand, span: _) => useExpr(e: operand, st: st),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) =>
      useExpr(e: offset, st: useExpr(e: storage, st: st)),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) =>
      useBlockShallow(
        items: elseItems,
        st: useBlockShallow(
          items: thenItems,
          st: useExpr(e: cond, st: st),
        ),
      ),
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) =>
      useExpr(e: elseExpr, st: useExpr(e: thenExpr, st: useExpr(e: cond, st: st))),
    EMatch(scrut: scrut, arms: bodies, span: _) =>
      useExprs(items: armBodies(arms: bodies), st: useOptionalExprs(items: armGuards(arms: bodies), st: useExpr(e: scrut, st: st))),
    EBlock(items: items, span: _) => useBlockShallow(items: items, st: st),
    ELet(name: name, linear: _, ty: _, value: value, span: _) => if (name == "_") {
      produce st
    } else {
      produce useExpr(e: value, st: st)
    },
    ELetPattern(pat: _, value: value, span: _) => useExpr(e: value, st: st),
    ELambda(params: _, body: body, span: _) => useExpr(e: body, st: st),
    EList(items: items, span: _) => useExprs(items: items, st: st),
    ERecord(fields: vals, span: _) => useExprs(items: recordValues(fields: vals), st: st),
    EDict(entries: keys, span: _) => useExprs(
      items: dictionaryValues(entries: keys),
      st: useExprs(items: dictionaryKeys(entries: keys), st: st),
    ),
    EField(base: base, name: _, span: _) => useExpr(e: base, st: st),
    EOptionalField(base: base, name: _, span: _) => useExpr(e: base, st: st),
    EIndex(base: base, index: index, span: _) => useExpr(
      e: index,
      st: useExpr(e: base, st: st),
    ),
    EPipe(op: _, subject: subject, stage: stage, span: _) =>
      useExpr(e: stage, st: useExpr(e: subject, st: st)),
    ETry(inner: inner, span: _) => useExpr(e: inner, st: st),
    EAwait(inner: inner, span: _) => useExpr(e: inner, st: st),
    EReturn(inner: inner, span: _) => useExpr(e: inner, st: st),
    EProduce(inner: inner, span: _) => useExpr(e: inner, st: st),
    EPanic(inner: inner, span: _) => useExpr(e: inner, st: st),
    EInspect(inner: inner, span: _) => useExpr(e: inner, st: st),
    EInt(value: _, span: _) => st,
    EFloat(value: _, span: _) => st,
    EBool(value: _, span: _) => st,
    EStr(value: _, span: _) => st,
    ETemplate(tag: tag, head: _, interpolations: holes, span: _) => {
      let withTag = match tag {
        None => st,
        Some(callee) => useExpr(e: callee, st: st),
      }
      produce useExprs(items: templateValues(interpolations: holes), st: withTag)
    },
  }
}

function useExprs(items: List<Expr>, st: Stack): Stack {
  return match items {
    [] => st,
    [e, ...rest] => useExprs(items: rest, st: useExpr(e: e, st: st)),
  }
}

function useOptionalExprs(items: List<Option<Expr>>, st: Stack): Stack {
  return match items {
    [] => st,
    [item, ...rest] => useOptionalExprs(
      items: rest,
      st: match item { None => st, Some(e) => useExpr(e: e, st: st) },
    ),
  }
}

function useBlockShallow(items: List<Expr>, st: Stack): Stack {
  return match items {
    [] => st,
    [e, ...rest] => match e {
      ELet(name: name, linear: _, ty: _, value: value, span: _) => if (name == "_") {
        produce useBlockShallow(items: rest, st: st)
      } else {
        produce useBlockShallow(items: rest, st: useExpr(e: value, st: st))
      },
      ELetPattern(pat: _, value: value, span: _) => useBlockShallow(
        items: rest,
        st: useExpr(e: value, st: st),
      ),
      _ => useBlockShallow(items: rest, st: useExpr(e: e, st: st)),
    },
  }
}

function checkExprNested(
  e: Expr,
  st: Stack,
  diags: List<Diagnostic>,
  lin: LinearNames,
): RelR {
  return match e {
    EBlock(items: items, span: _) => {
      let st1 = stackPush(st: st)
      let r1 = checkRelevantBlock(items: items, st: st1, diags: diags, lin: lin)
      produce stackPopFlush(st: r1.st, diags: r1.diags)
    },
    ELambda(params: params, body: body, span: _) => {
      let st1 = stackPush(st: st)
      let st2 = bindRelevantParams(params: params, st: st1, lin: lin)
      let r1 = match body {
        EBlock(items: items, span: _) => checkRelevantBlock(
          items: items,
          st: st2,
          diags: diags,
          lin: lin,
        ),
        _ => {
          let st3 = useExpr(e: body, st: st2)
          produce checkExprNested(e: body, st: st3, diags: diags, lin: lin)
        },
      }
      produce stackPopFlush(st: r1.st, diags: r1.diags)
    },
    EMatch(scrut: scrut, arms: pats, span: _) => {
      let r0 = checkExprNested(e: scrut, st: st, diags: diags, lin: lin)
      produce checkRelevantMatchArms(st: r0.st, diags: r0.diags, lin: lin, arms: pats)
    },
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => {
      let r0 = checkExprNested(e: cond, st: st, diags: diags, lin: lin)
      let st1 = stackPush(st: r0.st)
      let r1 = checkRelevantBlock(items: thenItems, st: st1, diags: r0.diags, lin: lin)
      let r2 = stackPopFlush(st: r1.st, diags: r1.diags)
      let st3 = stackPush(st: r2.st)
      let r3 = checkRelevantBlock(items: elseItems, st: st3, diags: r2.diags, lin: lin)
      produce stackPopFlush(st: r3.st, diags: r3.diags)
    },
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) => {
      let r0 = checkExprNested(e: cond, st: st, diags: diags, lin: lin)
      let r1 = checkExprNested(e: thenExpr, st: r0.st, diags: r0.diags, lin: lin)
      produce checkExprNested(e: elseExpr, st: r1.st, diags: r1.diags, lin: lin)
    },
    ECall(callee: callee, args: vals, span: _) => {
      let r0 = checkExprNested(e: callee, st: st, diags: diags, lin: lin)
      produce checkExprsNested(items: argumentValues(args: vals), st: r0.st, diags: r0.diags, lin: lin)
    },
    EBinary(op: _, left: left, right: right, span: _) => {
      let r0 = checkExprNested(e: left, st: st, diags: diags, lin: lin)
      produce checkExprNested(e: right, st: r0.st, diags: r0.diags, lin: lin)
    },
    EUnary(op: _, operand: operand, span: _) =>
      checkExprNested(e: operand, st: st, diags: diags, lin: lin),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => {
      let owner = checkExprNested(e: storage, st: st, diags: diags, lin: lin)
      produce checkExprNested(
        e: offset,
        st: owner.st,
        diags: owner.diags,
        lin: lin,
      )
    },
    EList(items: items, span: _) =>
      checkExprsNested(items: items, st: st, diags: diags, lin: lin),
    ETemplate(tag: tag, head: _, interpolations: holes, span: _) => {
      let r0 = match tag {
        None => RelR(st: st, diags: diags),
        Some(callee) => checkExprNested(e: callee, st: st, diags: diags, lin: lin),
      }
      produce checkExprsNested(items: templateValues(interpolations: holes), st: r0.st, diags: r0.diags, lin: lin)
    },
    ERecord(fields: vals, span: _) =>
      checkExprsNested(items: recordValues(fields: vals), st: st, diags: diags, lin: lin),
    EDict(entries: keys, span: _) => {
      let keyed = checkExprsNested(items: dictionaryKeys(entries: keys), st: st, diags: diags, lin: lin)
      produce checkExprsNested(items: dictionaryValues(entries: keys), st: keyed.st, diags: keyed.diags, lin: lin)
    },
    EField(base: base, name: _, span: _) =>
      checkExprNested(e: base, st: st, diags: diags, lin: lin),
    EOptionalField(base: base, name: _, span: _) =>
      checkExprNested(e: base, st: st, diags: diags, lin: lin),
    EIndex(base: base, index: index, span: _) => {
      let r0 = checkExprNested(e: base, st: st, diags: diags, lin: lin)
      produce checkExprNested(e: index, st: r0.st, diags: r0.diags, lin: lin)
    },
    EPipe(op: _, subject: subject, stage: stage, span: _) => {
      let r0 = checkExprNested(e: subject, st: st, diags: diags, lin: lin)
      produce checkExprNested(e: stage, st: r0.st, diags: r0.diags, lin: lin)
    },
    ETry(inner: inner, span: _) =>
      checkExprNested(e: inner, st: st, diags: diags, lin: lin),
    EAwait(inner: inner, span: _) =>
      checkExprNested(e: inner, st: st, diags: diags, lin: lin),
    EReturn(inner: inner, span: _) =>
      checkExprNested(e: inner, st: st, diags: diags, lin: lin),
    EProduce(inner: inner, span: _) =>
      checkExprNested(e: inner, st: st, diags: diags, lin: lin),
    EPanic(inner: inner, span: _) =>
      checkExprNested(e: inner, st: st, diags: diags, lin: lin),
    EInspect(inner: inner, span: _) =>
      checkExprNested(e: inner, st: st, diags: diags, lin: lin),
    ELet(name: _, linear: _, ty: _, value: value, span: _) =>
      checkExprNested(e: value, st: st, diags: diags, lin: lin),
    ELetPattern(pat: _, value: value, span: _) =>
      checkExprNested(e: value, st: st, diags: diags, lin: lin),
    EInt(value: _, span: _) => RelR(st: st, diags: diags),
    EFloat(value: _, span: _) => RelR(st: st, diags: diags),
    EBool(value: _, span: _) => RelR(st: st, diags: diags),
    EStr(value: _, span: _) => RelR(st: st, diags: diags),
    EVar(name: _, span: _) => RelR(st: st, diags: diags),
  }
}

function checkExprsNested(
  items: List<Expr>,
  st: Stack,
  diags: List<Diagnostic>,
  lin: LinearNames,
): RelR {
  return match items {
    [] => RelR(st: st, diags: diags),
    [e, ...rest] => {
      let r1 = checkExprNested(e: e, st: st, diags: diags, lin: lin)
      produce checkExprsNested(items: rest, st: r1.st, diags: r1.diags, lin: lin)
    },
  }
}

function checkRelevantMatchArms(
  arms: List<MatchArm>,
  st: Stack,
  diags: List<Diagnostic>,
  lin: LinearNames,
): RelR {
  return match arms {
    [] => RelR(st: st, diags: diags),
    [MatchArm(pattern: pat, guard: guard, body: body), ...restArms] => {
          let st1 = stackPush(st: st)
          let st2 = bindRelevantPat(pat: pat, st: st1)
          let rg = match guard {
            None => RelR(st: st2, diags: diags),
            Some(condition) => {
              let used = useExpr(e: condition, st: st2)
              produce checkExprNested(e: condition, st: used, diags: diags, lin: lin)
            },
          }
          let r1 = match body {
            EBlock(items: items, span: _) => checkRelevantBlock(
              items: items,
              st: rg.st,
              diags: rg.diags,
              lin: lin,
            ),
            _ => {
              let st3 = useExpr(e: body, st: rg.st)
              produce checkExprNested(e: body, st: st3, diags: rg.diags, lin: lin)
            },
          }
          let r2 = stackPopFlush(st: r1.st, diags: r1.diags)
          produce checkRelevantMatchArms(st: r2.st, diags: r2.diags, lin: lin, arms: restArms)
        },
  }
}

function bindRelevantPat(pat: Pattern, st: Stack): Stack {
  return match pat {
    PResolvedCtor(resolved) => bindRelevantPat(pat: resolvedPatternSource(resolved: resolved), st: st),
    PAlias(pattern: pattern, name: name) => bindRelevantPat(pat: pattern, st: stackBind(st: st, name: name, span: diag.span(start: 0, end: 0), alreadyUsed: No, linear: Unrestricted)),
    PWild => st,
    PBind(name: name, linear: binderLin) =>
      // Pattern binds lack a dedicated span; use empty span (host uses pat.span).
      // Surface `=` on the binder marks linear (payload typing is checkLinear).
      stackBind(
        st: st,
        name: name,
        span: diag.span(start: 0, end: 0),
        alreadyUsed: No,
        linear: binderLin,
      ),
    PLitInt(value: _) => st,
    PLitStr(value: _) => st,
    PLitBool(value: _) => st,
    PLitVoid => st,
    PCtor(name: _, args: args) => bindRelevantPats(pats: patternArgumentValues(arguments: args), st: st),
    PList(items: items, rest: rest) => {
      let st1 = bindRelevantPats(pats: items, st: st)
      produce match rest {
        None => st1,
        Some(name) => stackBind(
          st: st1,
          name: name,
          span: diag.span(start: 0, end: 0),
          alreadyUsed: No,
          linear: Unrestricted,
        ),
      }
    },
  }
}

function bindRelevantPats(pats: List<Pattern>, st: Stack): Stack {
  return match pats {
    [] => st,
    [p, ...rest] => bindRelevantPats(pats: rest, st: bindRelevantPat(pat: p, st: st)),
  }
}

// ─── R-LINEAR (E0418–E0421) ────────────────────────────────────────────
// Type-directed exactly-once checking. Purely static; no runtime change.
// Separate from pre-type checkRelevant (R-RELEVANT).

type LinearNames = LinearNames(names: List<String>)

/// Live linear binding or already-consumed name for E0420.
type LBind = LBind(name: String, span: Span, live: Pred)

/// Ownership state for the current continuation. `reachable: No` means the
/// Ownership state for the current continuation. `reachable: No` means the
/// path ended in return/panic/Never; its live set must not participate in a
/// subsequent branch join. `exits` holds the state at each early `produce` of the
/// innermost open value region.
type LEnv = LEnv(binds: List<LBind>, reachable: Pred, exits: List<List<LBind>>)

/// A non-owning value (view, raw pointer, or a closure capturing one) whose
/// provenance includes a scoped `*owner` borrow. It is usable only while every
/// owner is live and never escapes through `return`.
type LBorrow = LBorrow(name: String, owners: List<LOwner>)

/// One linear owner binding. The binding span distinguishes a consumed owner
/// from a later binding that reuses its name.
type LOwner = LOwner(name: String, span: Span)

type LCtx = LCtx(
  linearNames: LinearNames,
  tenv: TypeEnv,
  env: LEnv,
  borrows: List<LBorrow>,
)

type LR = LR(ctx: LCtx, diags: List<Diagnostic>)

function emptyLinearNames(seed: Int): LinearNames {
  if (seed != 0) {
    return LinearNames(names: [])
  }
  return LinearNames(names: [])
}

function linearNamesHas(names: LinearNames, name: String): Pred {
  return nameInList(names: names.names, name: name)
}

function nameInList(names: List<String>, name: String): Pred {
  return match names {
    [] => No,
    [n, ...rest] => if (n == name) {
      produce Yes
    } else {
      produce nameInList(names: rest, name: name)
    },
  }
}

function linearNamesAdd(names: LinearNames, name: String): LinearNames {
  if (linearNamesHas(names: names, name: name) == Yes) {
    return names
  } else {
    return LinearNames(names: list.prepend(item: name, onto: names.names))
  }
}

function collectLinearNames(decls: List<Decl>, acc: LinearNames): LinearNames {
  return match decls {
    [] => acc,
    [d, ...rest] => collectLinearNames(
      decls: rest,
      acc: collectLinearNameDecl(d: d, acc: acc),
    ),
  }
}

function collectLinearNameDecl(d: Decl, acc: LinearNames): LinearNames {
  return match d {
    DType(name: name, linear: Linear, generics: _, ctors: _, exported: _, span: _) =>
      linearNamesAdd(names: acc, name: name),
    DTypeEquation(name: name, linear: Linear, generics: _, rhs: _, exported: _, span: _) =>
      linearNamesAdd(names: acc, name: name),
    DTypeSubset(name: name, linear: Linear, generics: _, constructors: _, parent: _, exported: _, span: _) =>
      linearNamesAdd(names: acc, name: name),
    DExternTarget(
      path: _,
      target: _,
      body: ExternDeclarations(types: types, functionTypes: functionTypes, constants: _, callbacks: _, functions: _),
      span: _,
    ) => collectLinearExternFunctionTypeNames(
      functionTypes: functionTypes,
      acc: collectLinearExternTypeNames(types: types, acc: acc),
    ),
    _ => acc,
  }
}

function collectLinearExternTypeNames(
  types: List<ExternType>,
  acc: LinearNames,
): LinearNames {
  return match types {
    [] => acc,
    [foreignType, ...rest] => collectLinearExternTypeNames(
      types: rest,
      acc: if (foreignType.linear == Linear) {
        produce linearNamesAdd(names: acc, name: foreignType.local)
      } else {
        produce acc
      },
    ),
  }
}

function collectLinearExternFunctionTypeNames(
  functionTypes: List<ExternFunctionType>,
  acc: LinearNames,
): LinearNames {
  return match functionTypes {
    [] => acc,
    [functionType, ...rest] => collectLinearExternFunctionTypeNames(
      functionTypes: rest,
      acc: if (functionType.linear == Linear) {
        produce linearNamesAdd(names: acc, name: functionType.local)
      } else {
        produce acc
      },
    ),
  }
}

/// A subset carries values of its parent ADT, so it inherits the parent's
/// linearity. Iterate to a fixed point because subset declarations may be
/// ordered before their parent or form a chain.
function inheritLinearSubsetNames(decls: List<Decl>, names: LinearNames): LinearNames {
  let next = inheritLinearSubsetNamesOnce(decls: decls, names: names)
  if (namesEqualSet(a: names.names, b: next.names) == Yes) {
    return next
  } else {
    return inheritLinearSubsetNames(decls: decls, names: next)
  }
}

function inheritLinearSubsetNamesOnce(decls: List<Decl>, names: LinearNames): LinearNames {
  return match decls {
    [] => names,
    [d, ...rest] => match d {
      DTypeSubset(
        name: name,
        linear: _,
        generics: _,
        constructors: _,
        parent: parent,
        exported: _,
        span: _,
      ) => inheritLinearSubsetNamesOnce(
        decls: rest,
        names: if (linearNamesHas(names: names, name: parent) == Yes) {
          produce linearNamesAdd(names: names, name: name)
        } else {
          produce names
        },
      ),
      _ => inheritLinearSubsetNamesOnce(decls: rest, names: names),
    },
  }
}

function tyIsLinear(ty: Ty, names: LinearNames): Pred {
  return match ty {
    TNamed(name) => linearNamesHas(names: names, name: name),
    TApplied(name: name, args: args) => if (linearNamesHas(
      names: names,
      name: name,
    ) == Yes) {
      produce Yes
    } else {
      produce tysAnyLinear(tys: args, names: names)
    },
    // Result/AsyncResult/Option/List are linear iff a type argument is
    // (containment). Function *values* are unrestricted (R-LINEAR v1:
    // declared functions may take linear params; the function itself is not
    // linear). Lambdas with linear params are rejected separately (E0421).
    TResult(ok: ok, err: err) => if (tyIsLinear(ty: ok, names: names) == Yes) {
      produce Yes
    } else {
      produce tyIsLinear(ty: err, names: names)
    },
    TAsyncResult(ok: ok, err: err) => if (tyIsLinear(ty: ok, names: names) == Yes) {
      produce Yes
    } else {
      produce tyIsLinear(ty: err, names: names)
    },
    TOption(item: item) => tyIsLinear(ty: item, names: names),
    TList(item: item) => tyIsLinear(ty: item, names: names),
    TRecord(fields: fields) => tysAnyLinear(tys: recordFieldTypes(fields: fields), names: names),
    TFun(params: _, ret: _) => No,
    _ => No,
  }
}

function tysAnyLinear(tys: List<Ty>, names: LinearNames): Pred {
  return match tys {
    [] => No,
    [t, ...rest] => if (tyIsLinear(ty: t, names: names) == Yes) {
      produce Yes
    } else {
      produce tysAnyLinear(tys: rest, names: names)
    },
  }
}

function exprsAnyLinear(items: List<Expr>, ctx: LCtx): Pred {
  return match items {
    [] => No,
    [e, ...rest] => if (tyIsLinear(
      ty: synthExpr(e: e, tenv: ctx.tenv),
      names: ctx.linearNames,
    ) == Yes) {
      produce Yes
    } else {
      produce exprsAnyLinear(items: rest, ctx: ctx)
    },
  }
}

function teIsStructurallyLinear(ty: TypeExpr, names: LinearNames): Pred {
  return match ty {
    TENamed(name: name, args: args, linear: _) => if (linearNamesHas(names: names, name: name) == Yes) {
      produce Yes
    } else {
      produce teArgsAnyLinear(args: args, names: names)
    },
    TERecord(fields: fields) => teArgsAnyLinear(args: list.map(over: fields, transform: (field: NamedValue<TypeExpr>) => field.value), names: names),
    // Function values are reusable even when their protocol consumes or
    // produces a linear value. This must agree with tyIsLinear(TFun) above.
    TEFun(params: _, ret: _) => No,
    _ => No,
  }
}

function teArgsAnyLinear(args: List<TypeExpr>, names: LinearNames): Pred {
  return match args {
    [] => No,
    [a, ...rest] => if (teIsStructurallyLinear(ty: a, names: names) == Yes) {
      produce Yes
    } else {
      produce teArgsAnyLinear(args: rest, names: names)
    },
  }
}

function emptyLEnv(seed: Int): LEnv {
  if (seed != 0) {
    return LEnv(binds: [], reachable: Yes, exits: [])
  }
  return LEnv(binds: [], reachable: Yes, exits: [])
}

function lenvLookup(env: LEnv, name: String): Option<LBind> {
  return match env.binds {
    [] => None,
    [b, ...rest] => if (b.name == name) {
      produce Some(b)
    } else {
      produce lenvLookup(env: LEnv(binds: rest, reachable: env.reachable, exits: env.exits), name: name)
    },
  }
}

function lenvBind(env: LEnv, name: String, span: Span): LEnv {
  return LEnv(
    binds: list.prepend(
      item: LBind(name: name, span: span, live: Yes),
      onto: dropLEnvName(binds: env.binds, name: name, acc: []),
    ),
    reachable: env.reachable,
    exits: env.exits,
  )
}

/// Shadowing a still-live linear binding would drop its obligation from the
/// env (lenvBind replaces by name). Report E0419 before the replace so the
/// outer value cannot silently leak.
function rejectShadowLiveLinear(
  env: LEnv,
  name: String,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match lenvLookup(env: env, name: name) {
    Some(LBind(name: _, span: _, live: Yes)) => list.append(
      item: diag.error(
        code: "E0419",
        span: span,
        message: "linear value `" + name + "` is not consumed (shadowed by a nested binding)",
      ),
      onto: diags,
    ),
    _ => diags,
  }
}

/// A discarded linear rvalue is never bound or tracked in LEnv (E0419). An `if`,
/// a block or a `match` reports each branch that drops one.
function rejectDiscardedLinearResult(
  e: Expr,
  ctx: LCtx,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match e {
    EReturn(inner: _, span: _) | EProduce(inner: _, span: _) | EPanic(inner: _, span: _)
    | EIf(cond: _, thenItems: _, elseItems: _, span: _) | EBlock(items: _, span: _)
    | EMatch(scrut: _, arms: _, span: _) => diags,
    _ => rejectDroppedLinear(e: e, tenv: ctx.tenv, names: ctx.linearNames, diags: diags),
  }
}

/// The linear counterpart of `checkArmProduces`.
function rejectArmLinearProduces(body: Expr, ctx: LCtx, diags: List<Diagnostic>): List<Diagnostic> {
  return list.fold(
    over: list.reverse(of: armProducedValues(items: [body], tenv: ctx.tenv, acc: [])),
    from: diags,
    with: (found: List<Diagnostic>, produced: ProducedValue) => rejectDroppedLinear(e: produced.value, tenv: produced.tenv, names: ctx.linearNames, diags: found),
  )
}

function rejectDroppedLinear(e: Expr, tenv: TypeEnv, names: LinearNames, diags: List<Diagnostic>): List<Diagnostic> {
  return if (tyIsLinear(ty: synthExpr(e: e, tenv: tenv), names: names) == Yes) {
    produce list.append(
      item: diag.error(
        code: "E0419",
        span: exprSpan(e: e),
        message: "linear value is discarded without being consumed",
      ),
      onto: diags,
    )
  } else {
    produce diags
  }
}

function dropLEnvName(binds: List<LBind>, name: String, acc: List<LBind>): List<LBind> {
  return match binds {
    [] => acc,
    [b, ...rest] => if (b.name == name) {
      produce dropLEnvName(binds: rest, name: name, acc: acc)
    } else {
      produce dropLEnvName(
        binds: rest,
        name: name,
        acc: list.append(item: b, onto: acc),
      )
    },
  }
}

/// A non-linear binding that shadows a consumed linear name makes that name
/// an ordinary value again. Views of the consumed owner stay invalid: their
/// owner identity no longer resolves to a live binding.
function lenvForgetConsumed(env: LEnv, name: String): LEnv {
  return match lenvLookup(env: env, name: name) {
    Some(LBind(name: _, span: _, live: No)) => LEnv(binds: dropLEnvName(binds: env.binds, name: name, acc: []), reachable: env.reachable, exits: env.exits),
    _ => env,
  }
}

/// A region may forget a consumed name it shadowed; once the region ends the
/// name again refers to the consumed outer binding.
function restoreConsumed(entry: LEnv, env: LEnv): LEnv {
  let forgotten = list.fold(over: entry.binds, from: [], with: (acc: List<LBind>, b: LBind) => match lenvLookup(env: env, name: b.name) {
    None => if (b.live == Yes) { produce acc } else { produce list.append(item: b, onto: acc) },
    Some(_) => acc,
  })
  return match forgotten {
    [] => env,
    _ => LEnv(binds: listConcat(left: env.binds, right: forgotten), reachable: env.reachable, exits: env.exits),
  }
}

function lenvConsume(env: LEnv, name: String): LEnv {
  return LEnv(
    binds: lenvConsumeGo(binds: env.binds, name: name, acc: []),
    reachable: env.reachable,
    exits: env.exits,
  )
}

function lenvConsumeGo(binds: List<LBind>, name: String, acc: List<LBind>): List<LBind> {
  return match binds {
    [] => acc,
    [b, ...rest] => if (b.name == name) {
      produce list.append(
        item: LBind(name: b.name, span: b.span, live: No),
        onto: listConcat(left: acc, right: rest),
      )
    } else {
      produce lenvConsumeGo(
        binds: rest,
        name: name,
        acc: list.append(item: b, onto: acc),
      )
    },
  }
}

function listConcat(left: List<LBind>, right: List<LBind>): List<LBind> {
  return match left {
    [] => right,
    [x, ...xs] => list.prepend(item: x, onto: listConcat(left: xs, right: right)),
  }
}

function lenvLiveNames(env: LEnv): List<String> {
  return lenvLiveNamesGo(binds: env.binds, acc: [])
}

function lenvLiveNamesGo(binds: List<LBind>, acc: List<String>): List<String> {
  return match binds {
    [] => acc,
    [b, ...rest] => if (b.live == Yes) {
      produce lenvLiveNamesGo(
        binds: rest,
        acc: list.append(item: b.name, onto: acc),
      )
    } else {
      produce lenvLiveNamesGo(binds: rest, acc: acc)
    },
  }
}

function namesEqualSet(a: List<String>, b: List<String>): Pred {
  return if (allNamesIn(needles: a, haystack: b) == Yes) {
    produce allNamesIn(needles: b, haystack: a)
  } else {
    produce No
  }
}

function allNamesIn(needles: List<String>, haystack: List<String>): Pred {
  return match needles {
    [] => Yes,
    [n, ...rest] => if (nameInList(names: haystack, name: n) == Yes) {
      produce allNamesIn(needles: rest, haystack: haystack)
    } else {
      produce No
    },
  }
}

function moduleLinearNames(
  module: Module,
  functions: List<ImportedFunction>,
  linearTypeNames: List<String>,
): LinearNames {
  // Local decls + exported linear types from imports + linear names appearing
  // in imported function protocols (so =File in a callee sig is recognized).
  let declared = collectLinearNames(decls: module.decls, acc: emptyLinearNames(seed: 0))
  let lin0 = inheritLinearSubsetNames(decls: module.decls, names: declared)
  let lin1 = addLinearNameList(names: linearTypeNames, acc: lin0)
  return harvestLinearFromImportedFns(functions: functions, acc: lin1)
}

function checkLinear(module: Module, lin: LinearNames, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  // Named type-import spelling: `type =File` iff the resolved type is linear.
  let d0 = checkLinearImportSpelling(imports: module.imports, lin: lin, diags: diags)
  let d1 = checkLinearDecls(
    decls: module.decls,
    lin: lin,
    tenv: tenv,
    diags: d0,
  )
  return d1
}

/// Both-directions E0418 on named type imports (`import { type =Name }` /
/// bare `type Name`). Value/ctor import items never carry a surface `=`.
function checkLinearImportSpelling(
  imports: List<Import>,
  lin: LinearNames,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match imports {
    [] => diags,
    [imp, ...rest] => match imp {
      ImpNamed(path: _, items: items, span: span) => checkLinearImportSpelling(
        imports: rest,
        lin: lin,
        diags: checkLinearImportItems(items: items, span: span, lin: lin, diags: diags),
      ),
      _ => checkLinearImportSpelling(imports: rest, lin: lin, diags: diags),
    },
  }
}

function checkLinearImportItems(
  items: List<ImportItem>,
  span: Span,
  lin: LinearNames,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match items {
    [] => diags,
    [item, ...rest] => {
      let next = if (item.isType == Yes) {
        let isLin = linearNamesHas(names: lin, name: item.name) == Yes
        produce if (isLin && item.linear == Unrestricted) {
          produce list.append(
            item: diag.error(
              code: "E0418",
              span: span,
              message: "linear type `" + item.name + "` must be written `=" + item.name + "`",
            ),
            onto: diags,
          )
        } else if (!isLin && item.linear == Linear) {
          produce list.append(
            item: diag.error(
              code: "E0418",
              span: span,
              message: "`=` is only valid on linear types; `" + item.name + "` is not linear",
            ),
            onto: diags,
          )
        } else {
          produce diags
        }
      } else {
        produce diags
      }
      produce checkLinearImportItems(items: rest, span: span, lin: lin, diags: next)
    },
  }
}

function addLinearNameList(names: List<String>, acc: LinearNames): LinearNames {
  return match names {
    [] => acc,
    [n, ...rest] => addLinearNameList(
      names: rest,
      acc: linearNamesAdd(names: acc, name: n),
    ),
  }
}

/// TENamed with surface `=` in imported protocols names a linear type even
/// when the type decl itself is only in the dependency module.
function harvestLinearFromImportedFns(
  functions: List<ImportedFunction>,
  acc: LinearNames,
): LinearNames {
  return match functions {
    [] => acc,
    [fn, ...rest] => harvestLinearFromImportedFns(
      functions: rest,
      acc: if (fn.moduleAlias == "") {
        produce acc
      } else { produce harvestLinearFromTypeArgs(
        args: list.map(over: fn.params, transform: (parameter: LabeledValue<TypeExpr>) => parameter.value),
        acc: harvestLinearFromTypeExpr(ty: fn.ret, acc: acc),
      ) },
    ),
  }
}

function harvestLinearFromParams(params: List<Param>, acc: LinearNames): LinearNames {
  return match params {
    [] => acc,
    [p, ...rest] => harvestLinearFromParams(
      params: rest,
      acc: harvestLinearFromTypeExpr(ty: p.ty, acc: acc),
    ),
  }
}

function harvestLinearFromTypeExpr(ty: TypeExpr, acc: LinearNames): LinearNames {
  return match ty {
    TENamed(name: name, args: args, linear: surface) => {
      // Imported protocols carry canonical names; source annotations in the
      // importer spell the unqualified name.
      let acc1 = if (surface == Linear) {
        produce linearNamesAdd(names: linearNamesAdd(names: acc, name: name), name: nominalSourceName(name: name))
      } else {
        produce acc
      }
      produce harvestLinearFromTypeArgs(args: args, acc: acc1)
    },
    TERecord(fields: fields) => harvestLinearFromTypeArgs(args: list.map(over: fields, transform: (field: NamedValue<TypeExpr>) => field.value), acc: acc),
    TEFun(params: params, ret: ret) => harvestLinearFromTypeExpr(
      ty: ret,
      acc: harvestLinearFromTypeArgs(args: ast.functionTypeParameterTypes(params: params), acc: acc),
    ),
    TEVoid => acc,
    TEHole => acc,
  }
}

function harvestLinearFromTypeArgs(args: List<TypeExpr>, acc: LinearNames): LinearNames {
  return match args {
    [] => acc,
    [a, ...rest] => harvestLinearFromTypeArgs(
      args: rest,
      acc: harvestLinearFromTypeExpr(ty: a, acc: acc),
    ),
  }
}

function checkLinearDecls(
  decls: List<Decl>,
  lin: LinearNames,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match decls {
    [] => diags,
    [d, ...rest] => checkLinearDecls(
      decls: rest,
      lin: lin,
      tenv: tenv,
      diags: checkLinearDecl(d: d, lin: lin, tenv: tenv, diags: diags),
    ),
  }
}

function checkLinearDecl(
  d: Decl,
  lin: LinearNames,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match d {
    DType(name: name, linear: declLin, generics: _, ctors: ctors, exported: _, span: span) => {
      let d1 = checkLinearCtorsSpelling(ctors: ctors, span: span, lin: lin, diags: diags)
      let fieldLin = ctorsHaveLinearField(ctors: ctors, lin: lin)
      produce if (fieldLin == Yes && declLin == Unrestricted) {
        produce list.append(
          item: diag.error(
            code: "E0418",
            span: span,
            message: "type `" + name + "` has a linear field and must be declared `type =" + name + "`",
          ),
          onto: d1,
        )
      } else {
        produce d1
      }
    },
    DTypeEquation(name: _, linear: _, generics: _, rhs: rhs, exported: _, span: span) =>
      checkLinearTypeExpr(ty: rhs, span: span, lin: lin, inGenericHead: "", diags: diags),
    DTypeSubset(
      name: name,
      linear: declLin,
      generics: _,
      constructors: _,
      parent: parent,
      exported: _,
      span: span,
    ) => if (linearNamesHas(names: lin, name: parent) == Yes && declLin == Unrestricted) {
      produce list.append(
        item: diag.error(
          code: "E0418",
          span: span,
          message: "subset `" + name + "` of linear type `=" + parent
            + "` must be declared `type =" + name + "`",
        ),
        onto: diags,
      )
    } else {
      produce diags
    },
    DLet(name: name, linear: binderLin, ty: ty, value: value, exported: _, span: span) => {
      let d1 = match ty {
        None => diags,
        Some(t) => checkLinearTypeExpr(ty: t, span: span, lin: lin, inGenericHead: "", diags: diags),
      }
      let valTy = match ty {
        Some(t) => teToTyInEnv(te: t, tenv: tenv),
        None => synthExpr(e: value, tenv: tenv),
      }
      let valLin = tyIsLinear(ty: valTy, names: lin)
      let d2 = if (valLin == Yes || binderLin == Linear) {
        produce list.append(
          item: diag.error(
            code: "E0421",
            span: span,
            message: "module-level let `" + name + "` of linear type is not supported (v1)",
          ),
          onto: d1,
        )
      } else {
        produce d1
      }
      let r = checkLinearExpr(
        e: value,
        ctx: LCtx(linearNames: lin, tenv: tenv, env: emptyLEnv(seed: 0), borrows: []),
        diags: d2,
      )
      produce drainLiveLinears(env: r.ctx.env, diags: r.diags, why: "end of module let initializer")
    },
    DFunction(name: _, generics: generics, params: params, ret: ret, body: body, exported: _, isAsync: _, span: span) => {
      let d1 = checkLinearParams(params: params, lin: lin, diags: diags)
      let d2 = checkLinearTypeExpr(ty: ret, span: span, lin: lin, inGenericHead: "", diags: d1)
      let genericTenv = bindGenericParams(generics: generics, tenv: tenv)
      let tenv1 = bindTy(
        tenv: bindParamTys(params: params, tenv: genericTenv),
        name: "__uno_enclosing_return_type",
        ty: teToTyInEnv(te: ret, tenv: genericTenv),
      )
      let env1 = bindLinearParams(params: params, lin: lin, env: emptyLEnv(seed: 0))
      let r = checkLinearBlock(
        items: body,
        ctx: LCtx(linearNames: lin, tenv: tenv1, env: env1, borrows: []),
        discardTail: Yes,
        diags: d2,
      )
      produce drainLiveLinears(
        env: r.ctx.env,
        diags: r.diags,
        why: "end of function",
      )
    },
    DExtern(path: _, fns: fns, span: _) => checkLinearExternFns(fns: fns, lin: lin, diags: diags),
    DExternTarget(path: _, target: _, body: body, span: _) => match body {
      ExternImplementations(_) => diags,
      ExternDeclarations(types: types, functionTypes: functionTypes, constants: constants, callbacks: _, functions: functions) =>
        checkLinearDirectExternFunctions(
          functions: functions,
          types: types,
          lin: lin,
          diags: checkLinearFunctionTypeOperations(
            functionTypes: functionTypes,
            types: types,
            lin: lin,
            diags: checkLinearStorageOperations(
              types: types,
              allTypes: types,
              lin: lin,
              diags: checkLinearExternConstants(constants: constants, lin: lin, diags: diags),
            ),
          ),
        ),
    },
    DTest(name: _, body: body, span: _) => {
      let r = checkLinearBlock(
        items: body,
        ctx: LCtx(linearNames: lin, tenv: tenv, env: emptyLEnv(seed: 0), borrows: []),
        discardTail: Yes,
        diags: diags,
      )
      produce drainLiveLinears(env: r.ctx.env, diags: r.diags, why: "end of test")
    },
    DLaw(name: _, params: _, claim: _, exported: _, span: _) => diags,
    DProof(target: _, params: _, body: _, span: _) => diags,
  }
}

function checkLinearDirectExternFunctions(
  functions: List<ExternCFunction>,
  types: List<ExternType>,
  lin: LinearNames,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match functions {
    [] => diags,
    [foreignFunction, ...rest] => checkLinearDirectExternFunctions(
      functions: rest,
      types: types,
      lin: lin,
      diags: checkLinearExternSignature(
        signature: foreignFunction.signature,
        mappings: foreignFunction.parameters,
        types: types,
        lin: lin,
        diags: diags,
      ),
    ),
  }
}

function checkLinearFunctionTypeOperations(
  functionTypes: List<ExternFunctionType>,
  types: List<ExternType>,
  lin: LinearNames,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match functionTypes {
    [] => diags,
    [functionType, ...rest] => checkLinearFunctionTypeOperations(
      functionTypes: rest,
      types: types,
      lin: lin,
      diags: checkLinearFunctionOperationList(
        operations: functionType.operations,
        types: types,
        lin: lin,
        diags: diags,
      ),
    ),
  }
}

function checkLinearFunctionOperationList(
  operations: List<ExternFunctionOperation>,
  types: List<ExternType>,
  lin: LinearNames,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match operations {
    [] => diags,
    [operation, ...rest] => checkLinearFunctionOperationList(
      operations: rest,
      types: types,
      lin: lin,
      diags: checkLinearExternSignature(
        signature: externFunctionOperationSignature(operation: operation),
        mappings: externFunctionOperationParameters(operation: operation),
        types: types,
        lin: lin,
        diags: diags,
      ),
    ),
  }
}

function checkLinearStorageOperations(
  types: List<ExternType>,
  allTypes: List<ExternType>,
  lin: LinearNames,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match types {
    [] => diags,
    [foreignType, ...rest] => checkLinearStorageOperations(
      types: rest,
      allTypes: allTypes,
      lin: lin,
      diags: checkLinearStorageOperationList(
        operations: foreignType.operations,
        types: allTypes,
        lin: lin,
        diags: diags,
      ),
    ),
  }
}

function checkLinearStorageOperationList(
  operations: List<ExternStorageOperation>,
  types: List<ExternType>,
  lin: LinearNames,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match operations {
    [] => diags,
    [operation, ...rest] => checkLinearStorageOperationList(
      operations: rest,
      types: types,
      lin: lin,
      diags: checkLinearExternSignature(
        signature: externStorageOperationSignature(operation: operation),
        mappings: externStorageOperationParameters(operation: operation),
        types: types,
        lin: lin,
        diags: diags,
      ),
    ),
  }
}

function checkLinearExternSignature(
  signature: ExternFn,
  mappings: List<ExternCParameter>,
  types: List<ExternType>,
  lin: LinearNames,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  let parameters = checkLinearExternBorrowedParams(
    params: signature.params,
    mappings: mappings,
    types: types,
    lin: lin,
    diags: diags,
  )
  return checkLinearTypeExpr(
    ty: signature.ret,
    span: signature.span,
    lin: lin,
    inGenericHead: "",
    diags: parameters,
  )
}

function checkLinearExternBorrowedParams(
  params: List<Param>,
  mappings: List<ExternCParameter>,
  types: List<ExternType>,
  lin: LinearNames,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match params {
    [] => diags,
    [param, ...rest] => {
      let borrowedStorage = match externCParamPassing(
        mappings: mappings,
        name: param.name,
      ) {
        ExternCBorrowedOpaque => match param.ty {
          TENamed(name: name, args: [], linear: Unrestricted) => externRawTypeNamed(
            types: types,
            name: name,
          ),
          _ => No,
        },
        _ => No,
      }
      let checked = if (borrowedStorage == Yes) {
        produce diags
      } else {
        produce checkLinearTypeExpr(
          ty: param.ty,
          span: param.span,
          lin: lin,
          inGenericHead: "",
          diags: diags,
        )
      }
      produce checkLinearExternBorrowedParams(
        params: rest,
        mappings: mappings,
        types: types,
        lin: lin,
        diags: checked,
      )
    },
  }
}

function checkLinearExternFns(
  fns: List<ExternFn>,
  lin: LinearNames,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match fns {
    [] => diags,
    [f, ...rest] => {
      let d1 = checkLinearParams(params: f.params, lin: lin, diags: diags)
      let d2 = checkLinearTypeExpr(
        ty: f.ret,
        span: f.span,
        lin: lin,
        inGenericHead: "",
        diags: d1,
      )
      produce checkLinearExternFns(fns: rest, lin: lin, diags: d2)
    },
  }
}

function checkLinearExternConstants(
  constants: List<ExternConstant>,
  lin: LinearNames,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match constants {
    [] => diags,
    [constant, ...rest] => {
      let checked = checkLinearTypeExpr(
        ty: constant.ty,
        span: constant.span,
        lin: lin,
        inGenericHead: "",
        diags: diags,
      )
      let next = if (teIsStructurallyLinear(ty: constant.ty, names: lin) == Yes) {
        produce list.append(
          item: diag.error(
            code: "E0421",
            span: constant.span,
            message: "POSIX extern constant `" + constant.local
              + "` cannot have a linear type because each access would duplicate ownership",
          ),
          onto: checked,
        )
      } else {
        produce checked
      }
      produce checkLinearExternConstants(constants: rest, lin: lin, diags: next)
    },
  }
}

function checkLinearParams(
  params: List<Param>,
  lin: LinearNames,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match params {
    [] => diags,
    [p, ...rest] => checkLinearParams(
      params: rest,
      lin: lin,
      diags: checkLinearTypeExpr(
        ty: p.ty,
        span: p.span,
        lin: lin,
        inGenericHead: "",
        diags: diags,
      ),
    ),
  }
}

function bindLinearParams(params: List<Param>, lin: LinearNames, env: LEnv): LEnv {
  return match params {
    [] => env,
    [p, ...rest] => if (tyIsLinear(ty: teToTy(te: p.ty), names: lin) == Yes) {
      produce bindLinearParams(
        params: rest,
        lin: lin,
        env: lenvBind(env: env, name: p.name, span: p.span),
      )
    } else {
      produce bindLinearParams(params: rest, lin: lin, env: env)
    },
  }
}

function checkLinearCtorsSpelling(
  ctors: List<Ctor>,
  span: Span,
  lin: LinearNames,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match ctors {
    [] => diags,
    [c, ...rest] => checkLinearCtorsSpelling(
      ctors: rest,
      span: span,
      lin: lin,
      diags: checkLinearCtorSpelling(c: c, span: span, lin: lin, diags: diags),
    ),
  }
}

function checkLinearCtorSpelling(
  c: Ctor,
  span: Span,
  lin: LinearNames,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match c {
    CtorNullary(name: _) => diags,
    CtorPayload(name: _, ty: ty) => checkLinearTypeExpr(
      ty: ty,
      span: span,
      lin: lin,
      inGenericHead: "",
      diags: diags,
    ),
    CtorShape(name: _, fields: fields) => checkLinearFields(
      fields: fields,
      span: span,
      lin: lin,
      diags: diags,
    ),
  }
}

function checkLinearFields(
  fields: List<CtorField>,
  span: Span,
  lin: LinearNames,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match fields {
    [] => diags,
    [f, ...rest] => checkLinearFields(
      fields: rest,
      span: span,
      lin: lin,
      diags: checkLinearTypeExpr(
        ty: f.ty,
        span: span,
        lin: lin,
        inGenericHead: "",
        diags: diags,
      ),
    ),
  }
}

function ctorsHaveLinearField(ctors: List<Ctor>, lin: LinearNames): Pred {
  return match ctors {
    [] => No,
    [c, ...rest] => if (ctorHasLinearField(c: c, lin: lin) == Yes) {
      produce Yes
    } else {
      produce ctorsHaveLinearField(ctors: rest, lin: lin)
    },
  }
}

function ctorHasLinearField(c: Ctor, lin: LinearNames): Pred {
  return match c {
    CtorNullary(name: _) => No,
    CtorPayload(name: _, ty: ty) => teIsStructurallyLinear(ty: ty, names: lin),
    CtorShape(name: _, fields: fields) => fieldsHaveLinear(fields: fields, lin: lin),
  }
}

function fieldsHaveLinear(fields: List<CtorField>, lin: LinearNames): Pred {
  return match fields {
    [] => No,
    [f, ...rest] => if (teIsStructurallyLinear(ty: f.ty, names: lin) == Yes) {
      produce Yes
    } else {
      produce fieldsHaveLinear(fields: rest, lin: lin)
    },
  }
}

/// Spelling + v1 placement of linear type expressions (E0418 / E0421).
function checkLinearTypeExpr(
  ty: TypeExpr,
  span: Span,
  lin: LinearNames,
  inGenericHead: String,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match ty {
    TEHole => diags,
    TEVoid => diags,
    TERecord(fields: fields) => checkLinearTypeArgs(
      args: list.map(over: fields, transform: (field: NamedValue<TypeExpr>) => field.value),
      span: span,
      lin: lin,
      inGenericHead: "",
      diags: diags,
    ),
    TEFun(params: params, ret: ret) => {
      let d1 = checkLinearTypeArgs(
        args: ast.functionTypeParameterTypes(params: params),
        span: span,
        lin: lin,
        inGenericHead: "",
        diags: diags,
      )
      produce checkLinearTypeExpr(
        ty: ret,
        span: span,
        lin: lin,
        inGenericHead: "",
        diags: d1,
      )
    },
    TENamed(name: name, args: args, linear: surface) => {
      let declared = linearNamesHas(names: lin, name: name)
      let dSpell = if (declared == Yes && surface == Unrestricted) {
        produce list.append(
          item: diag.error(
            code: "E0418",
            span: span,
            message: "linear type `" + name + "` must be written `=" + name + "`",
          ),
          onto: diags,
        )
      } else if (declared == No && surface == Linear) {
        produce list.append(
          item: diag.error(
            code: "E0418",
            span: span,
            message: "`=` is only valid on linear types; `" + name + "` is not linear",
          ),
          onto: diags,
        )
      } else {
        produce diags
      }
      // v1: linear type arguments only under Result / AsyncResult.
      let dPlace = if (inGenericHead != ""
        && inGenericHead != "Result"
        && inGenericHead != "AsyncResult"
        && (declared == Yes || teArgsAnyLinear(args: args, names: lin) == Yes || surface == Linear)) {
        produce list.append(
          item: diag.error(
            code: "E0421",
            span: span,
            message: "linear type argument not allowed in `" + inGenericHead
              + "<…>` (v1 allows only Result/AsyncResult)",
          ),
          onto: dSpell,
        )
      } else {
        produce dSpell
      }
      produce checkLinearTypeArgs(
        args: args,
        span: span,
        lin: lin,
        inGenericHead: name,
        diags: dPlace,
      )
    },
  }
}

function checkLinearTypeArgs(
  args: List<TypeExpr>,
  span: Span,
  lin: LinearNames,
  inGenericHead: String,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match args {
    [] => diags,
    [a, ...rest] => checkLinearTypeArgs(
      args: rest,
      span: span,
      lin: lin,
      inGenericHead: inGenericHead,
      diags: checkLinearTypeExpr(
        ty: a,
        span: span,
        lin: lin,
        inGenericHead: inGenericHead,
        diags: diags,
      ),
    ),
  }
}

function drainLiveLinears(
  env: LEnv,
  diags: List<Diagnostic>,
  why: String,
): List<Diagnostic> {
  return drainLiveGo(binds: env.binds, diags: diags, why: why)
}

function drainLiveGo(
  binds: List<LBind>,
  diags: List<Diagnostic>,
  why: String,
): List<Diagnostic> {
  return match binds {
    [] => diags,
    [b, ...rest] => if (b.live == Yes) {
      produce drainLiveGo(
        binds: rest,
        diags: list.append(
          item: diag.error(
            code: "E0419",
            span: b.span,
            message: "linear value `" + b.name + "` is not consumed (" + why + ")",
          ),
          onto: diags,
        ),
        why: why,
      )
    } else {
      produce drainLiveGo(binds: rest, diags: diags, why: why)
    },
  }
}

function checkLinearBlock(items: List<Expr>, ctx: LCtx, discardTail: Pred, diags: List<Diagnostic>): LR {
  return match items {
    [] => LR(ctx: ctx, diags: diags),
    [e, ...rest] => if (ctx.env.reachable == No) {
      // Ownership obligations do not continue past a diverging expression.
      // The ordinary checker has already validated the unreachable syntax and
      // types, so do not manufacture use-after-move errors here.
      produce LR(ctx: ctx, diags: diags)
    } else {
      produce match e {
      ELet(name: name, linear: binderLin, ty: ty, value: value, span: span) => {
        let owners = borrowOwnersOf(e: value, ctx: ctx)
        let r0 = checkLinearExpr(e: value, ctx: ctx, diags: diags)
        let valTy = match ty {
          Some(t) => teToTyInEnv(te: t, tenv: r0.ctx.tenv),
          None => synthExpr(e: value, tenv: r0.ctx.tenv),
        }
        let valLin = tyIsLinear(ty: valTy, names: r0.ctx.linearNames) == Yes
        let d1 = match ty {
          None => r0.diags,
          Some(t) => checkLinearTypeExpr(
            ty: t,
            span: span,
            lin: r0.ctx.linearNames,
            inGenericHead: "",
            diags: r0.diags,
          ),
        }
        // Binder-spelling E0418 is for named binders. `_` cannot discharge a
        // linear value at all (E0419); advising `let =_` would be wrong.
        let d2 = if (name == "_") {
          produce d1
        } else if (valLin && binderLin == Unrestricted) {
          produce list.append(
            item: diag.error(
              code: "E0418",
              span: span,
              message: "linear value must be bound with `let =" + name + "`",
            ),
            onto: d1,
          )
        } else if (!valLin && binderLin == Linear) {
          produce list.append(
            item: diag.error(
              code: "E0418",
              span: span,
              message: "`let =" + name + "` requires a linear right-hand side",
            ),
            onto: d1,
          )
        } else {
          produce d1
        }
        // `_` cannot discharge a linear value (E0419).
        let d3 = if (name == "_" && valLin) {
          produce list.append(
            item: diag.error(
              code: "E0419",
              span: span,
              message: "linear value cannot be discarded with `let _` / `_`",
            ),
            onto: d2,
          )
        } else {
          produce d2
        }
        // Shadowing a live linear must not drop its obligation (see lenvBind).
        let d4 = if (name == "_") {
          produce d3
        } else {
          produce rejectShadowLiveLinear(
            env: r0.ctx.env,
            name: name,
            span: span,
            diags: d3,
          )
        }
        let tenvB = if (name == "_") {
          produce r0.ctx.tenv
        } else {
          produce bindTy(tenv: r0.ctx.tenv, name: name, ty: valTy)
        }
        let envB = if (name == "_") {
          produce r0.ctx.env
        } else if (!valLin) {
          produce lenvForgetConsumed(env: r0.ctx.env, name: name)
        } else {
          produce lenvBind(env: r0.ctx.env, name: name, span: span)
        }
        produce checkLinearBlock(
          items: rest,
          discardTail: discardTail,
          ctx: LCtx(
            linearNames: r0.ctx.linearNames,
            tenv: tenvB,
            env: envB,
            borrows: if (name == "_") { produce r0.ctx.borrows } else {
              produce rebindBorrows(
                borrows: r0.ctx.borrows,
                names: [name],
                owners: owners,
                // Rebinding (`let =b = a`) or packaging moves an owner without
                // ending it; its borrows follow the new binding.
                moved: valLin ? consumedOwners(owners: liveOwners(names: match value {
                  EVar(name: source, span: _) => [source],
                  _ => packagedLinearNames(e: value, tenv: ctx.tenv),
                }, env: ctx.env), before: ctx.env, after: r0.ctx.env) : [],
                targets: [LOwner(name: name, span: span)],
              )
            },
          ),
          diags: d4,
        )
      },
      ELetPattern(pat: pat, value: value, span: span) => {
        let owners = borrowOwnersOf(e: value, ctx: ctx)
        let r0 = checkLinearExpr(e: value, ctx: ctx, diags: diags)
        let valTy = synthExpr(e: value, tenv: r0.ctx.tenv)
        // Destructuring a linear value consumes it via the scrutinee expression.
        let r1 = bindLinearPattern(
          pat: pat,
          ty: valTy,
          span: span,
          ctx: r0.ctx,
          diags: r0.diags,
        )
        let bound = bindPatternBorrows(pat: pat, owners: owners, source: value, before: ctx.env, scrutinee: r0.ctx.env, result: r1)
        produce checkLinearBlock(items: rest, ctx: bound.ctx, discardTail: discardTail, diags: bound.diags)
      },
      _ => {
        let discard = discardTail == Yes || rest != []
        let r0 = checkLinearExprOpen(e: e, ctx: ctx, discardTail: discard ? Yes : No, diags: diags)
        let d1 = discard ? rejectDiscardedLinearResult(e: e, ctx: r0.ctx, diags: r0.diags) : r0.diags
        produce checkLinearBlock(items: rest, ctx: r0.ctx, discardTail: discardTail, diags: d1)
      },
      }
    },
  }
}

function checkLinearExpr(e: Expr, ctx: LCtx, diags: List<Diagnostic>): LR {
  return match e {
    EIf(cond: _, thenItems: _, elseItems: _, span: span) | EBlock(items: _, span: span) =>
      closeLinearRegion(entry: ctx.env, result: checkLinearExprOpen(e: e, ctx: ctx, discardTail: No, diags: diags), span: span),
    _ => checkLinearExprOpen(e: e, ctx: ctx, discardTail: No, diags: diags),
  }
}

function checkLinearExprOpen(e: Expr, ctx: LCtx, discardTail: Pred, diags: List<Diagnostic>): LR {
  return match e {
    EInt(value: _, span: _) => LR(ctx: ctx, diags: diags),
    EFloat(value: _, span: _) => LR(ctx: ctx, diags: diags),
    EBool(value: _, span: _) => LR(ctx: ctx, diags: diags),
    EStr(value: _, span: _) => LR(ctx: ctx, diags: diags),
    ETemplate(tag: tag, head: _, interpolations: holes, span: _) => {
      let r0 = match tag {
        None => LR(ctx: ctx, diags: diags),
        Some(t) => checkLinearExpr(e: t, ctx: ctx, diags: diags),
      }
      let pinned = match tag { None => [], Some(t) => borrowOwnersOf(e: t, ctx: ctx) }
      produce checkLinearPinnedExprs(items: templateValues(interpolations: holes), pinned: pinned, moved: [], ctx: r0.ctx, diags: r0.diags)
    },
    EVar(name: name, span: span) => consumeLinearVar(
      name: name,
      span: span,
      ctx: ctx,
      diags: rejectBorrowOwnersConsumed(name: name, span: span, ctx: ctx, diags: diags),
    ),
    ECall(callee: callee, args: vals, span: _) => {
      let r0 = checkLinearExpr(e: callee, ctx: ctx, diags: diags)
      let raw = synthRawCallCallee(callee: callee, vals: vals, tenv: r0.ctx.tenv)
      let calleeTy = instantiateFunctionForCall(fnTy: raw, vals: vals, span: exprSpan(e: callee), tenv: r0.ctx.tenv)
      let checked = checkLinearCallGenerics(callee: callee, raw: raw, vals: vals, ctx: r0.ctx, diags: r0.diags)
      // A linear constructor moves its owner arguments into the new value
      // rather than releasing them, so views of those owners stay valid while
      // the constructor's own arguments are evaluated.
      let moved = liveOwners(names: packagedLinearNames(e: e, tenv: ctx.tenv), env: r0.ctx.env)
      let selfChecked = rejectSelfBorrowingValue(items: argumentValues(args: vals), moved: moved, ctx: r0.ctx, diags: checked)
      let argCtx = match moved {
        [] => r0.ctx,
        _ => LCtx(linearNames: r0.ctx.linearNames, tenv: r0.ctx.tenv, env: r0.ctx.env, borrows: borrowsWithoutOwners(borrows: r0.ctx.borrows, owners: moved)),
      }
      // Moving an owner into the value does not end borrows taken by sibling
      // arguments, so its move is checked after every other argument.
      let ordered = match moved {
        [] => vals,
        _ => movesLast(vals: vals),
      }
      let r1 = withLinearBorrows(
        result: checkLinearCallArgs(vals: ordered, calleeTy: calleeTy, pinned: ownersWithout(owners: borrowOwnersOf(e: callee, ctx: ctx), excluded: moved), moved: moved, ctx: argCtx, diags: selfChecked),
        borrows: r0.ctx.borrows,
      )
      produce match calleeTy {
        TFun(params: _, ret: TNever) => LR(
          ctx: LCtx(
            linearNames: r1.ctx.linearNames,
            tenv: r1.ctx.tenv,
            env: killAllLive(env: r1.ctx.env),
            borrows: r1.ctx.borrows,
          ),
          diags: r1.diags,
        ),
        _ => r1,
      }
    },
    EBinary(op: op, left: left, right: right, span: span) => {
      let checked = match op {
        OpEq | OpNe | OpLt | OpLe | OpGt | OpGe | OpAnd | OpOr =>
          rejectLinearObservation(value: right, ctx: ctx, diags: rejectLinearObservation(value: left, ctx: ctx, diags: diags)),
        _ => diags,
      }
      let r0 = checkLinearComparedExpr(op: op, e: left, ctx: ctx, diags: checked)
      // The operator receives the left operand only after the right one has
      // been evaluated, so its borrows stay pinned meanwhile.
      let leftPins = if (identityComparedAddress(op: op, e: left, ctx: ctx) == Yes) { produce [] } else { produce borrowOwnersOf(e: left, ctx: ctx) }
      produce if (op == OpAnd || op == OpOr || op == OpCoalesce) {
        let rightR = checkLinearExpr(e: right, ctx: r0.ctx, diags: r0.diags)
        produce mergeLinearBranches(
          left: r0.ctx.env,
          right: rightR.ctx.env,
          span: span,
          base: r0.ctx,
          diags: rejectPinnedConsumed(pinned: leftPins, before: r0.ctx.env, after: rightR.ctx.env, span: exprSpan(e: right), diags: rightR.diags),
        )
      } else {
        let rightR = checkLinearComparedExpr(op: op, e: right, ctx: r0.ctx, diags: r0.diags)
        produce LR(ctx: rightR.ctx, diags: rejectPinnedConsumed(pinned: leftPins, before: r0.ctx.env, after: rightR.ctx.env, span: exprSpan(e: right), diags: rightR.diags))
      }
    },
    EUnary(op: op, operand: operand, span: _) => match op {
      UBorrow => LR(ctx: ctx, diags: rejectBorrowOfConsumed(operand: operand, ctx: ctx, diags: diags)),
      UNot => checkLinearCondition(e: operand, ctx: ctx, diags: diags),
      _ => checkLinearExpr(e: operand, ctx: ctx, diags: diags),
    },
    // The offset is evaluated before the call receives the derived pointer,
    // so the owner must still be live after the offset expression.
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => {
      let r0 = checkLinearExpr(e: offset, ctx: ctx, diags: diags)
      produce LR(ctx: r0.ctx, diags: rejectBorrowOfConsumed(operand: storage, ctx: r0.ctx, diags: r0.diags))
    },
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: span) => {
      let r0 = checkLinearCondition(e: cond, ctx: ctx, diags: diags)
      let thenR = checkLinearBlock(items: thenItems, ctx: r0.ctx, discardTail: discardTail, diags: r0.diags)
      let elseR = checkLinearBlock(items: elseItems, ctx: r0.ctx, discardTail: discardTail, diags: thenR.diags)
      produce mergeLinearBranches(
        left: thenR.ctx.env,
        right: elseR.ctx.env,
        span: span,
        base: r0.ctx,
        diags: elseR.diags,
      )
    },
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: span) => {
      let r0 = checkLinearCondition(e: cond, ctx: ctx, diags: diags)
      let thenR = checkLinearExpr(e: thenExpr, ctx: r0.ctx, diags: r0.diags)
      let elseR = checkLinearExpr(e: elseExpr, ctx: r0.ctx, diags: thenR.diags)
      produce mergeLinearBranches(
        left: thenR.ctx.env,
        right: elseR.ctx.env,
        span: span,
        base: r0.ctx,
        diags: elseR.diags,
      )
    },
    EMatch(scrut: scrut, arms: pats, span: span) => {
      let owners = borrowOwnersOf(e: scrut, ctx: ctx)
      let r0 = checkLinearExpr(e: scrut, ctx: ctx, diags: diags)
      let scrutTy = synthExpr(e: scrut, tenv: r0.ctx.tenv)
      produce checkLinearMatchArms(scrutTy: scrutTy, span: span, entry: r0.ctx, scrutinee: MatchBorrowSource(value: scrut, owners: owners, before: ctx.env), diags: r0.diags, armEnvs: [], arms: pats, discarded: discardTail)
    },
    EBlock(items: items, span: _) => {
      let inner = checkLinearBlock(items: items, ctx: ctx, discardTail: discardTail, diags: diags)
      produce LR(
        ctx: LCtx(linearNames: inner.ctx.linearNames, tenv: inner.ctx.tenv, env: restoreConsumed(entry: ctx.env, env: inner.ctx.env), borrows: ctx.borrows),
        diags: inner.diags,
      )
    },
    ELet(name: _, linear: _, ty: _, value: _, span: _) => {
      // Standalone let expression (rare); treat like block of one.
      produce checkLinearBlock(
        items: [e],
        ctx: ctx,
        discardTail: discardTail,
        diags: diags,
      )
    },
    ELetPattern(pat: _, value: _, span: _) => checkLinearBlock(
      items: [e],
      ctx: ctx,
      discardTail: discardTail,
      diags: diags,
    ),
    ELambda(params: params, body: body, span: span) => checkLinearLambda(params: params, body: body, span: span, expected: THole, ctx: ctx, diags: diags),
    EList(items: items, span: span) => {
      let d1 = if (exprsAnyLinear(items: items, ctx: ctx) == Yes) {
        produce list.append(
          item: diag.error(
            code: "E0421",
            span: span,
            message: "linear values in `List` are not supported (v1)",
          ),
          onto: diags,
        )
      } else {
        produce diags
      }
      produce checkLinearPinnedExprs(items: items, pinned: [], moved: [], ctx: ctx, diags: d1)
    },
    ERecord(fields: vals, span: _) => {
      let values = recordValues(fields: vals)
      let moved = liveOwners(names: packagedLinearNames(e: e, tenv: ctx.tenv), env: ctx.env)
      let ordered = match moved {
        [] => values,
        _ => list.map(over: movesLast(vals: list.map(over: values, transform: (value: Expr) => LabeledValue(label: None, value: value))), transform: (value: LabeledValue<Expr>) => value.value),
      }
      produce withLinearBorrows(
        result: checkLinearPinnedExprs(
          items: ordered,
          pinned: [],
          moved: moved,
          ctx: LCtx(linearNames: ctx.linearNames, tenv: ctx.tenv, env: ctx.env, borrows: borrowsWithoutOwners(borrows: ctx.borrows, owners: moved)),
          diags: rejectSelfBorrowingValue(items: values, moved: moved, ctx: ctx, diags: diags),
        ),
        borrows: ctx.borrows,
      )
    },
    EDict(entries: keys, span: span) => {
      let d1 = if (exprsAnyLinear(items: dictionaryKeys(entries: keys), ctx: ctx) == Yes
        || exprsAnyLinear(items: dictionaryValues(entries: keys), ctx: ctx) == Yes) {
        produce list.append(
          item: diag.error(
            code: "E0421",
            span: span,
            message: "linear values in `Dict` are not supported (v1)",
          ),
          onto: diags,
        )
      } else {
        produce diags
      }
      produce checkLinearPinnedExprs(items: listConcatExprs(left: dictionaryKeys(entries: keys), right: dictionaryValues(entries: keys)), pinned: [], moved: [], ctx: ctx, diags: d1)
    },
    EField(base: base, name: _, span: span) => {
      let baseTy = synthExpr(e: base, tenv: ctx.tenv)
      let r0 = checkLinearExpr(e: base, ctx: ctx, diags: diags)
      produce if (tyIsLinear(ty: baseTy, names: ctx.linearNames) == Yes) {
        produce LR(
          ctx: r0.ctx,
          diags: list.append(
            item: diag.error(
              code: "E0421",
              span: span,
              message: "cannot project a field from a linear value (v1); destructure all fields",
            ),
            onto: r0.diags,
          ),
        )
      } else {
        produce r0
      }
    },
    EOptionalField(base: base, name: _, span: span) => {
      let baseTy = synthExpr(e: base, tenv: ctx.tenv)
      let r0 = checkLinearExpr(e: base, ctx: ctx, diags: diags)
      produce if (tyIsLinear(ty: baseTy, names: ctx.linearNames) == Yes) {
        produce LR(
          ctx: r0.ctx,
          diags: list.append(
            item: diag.error(
              code: "E0421",
              span: span,
              message: "cannot project a field from a linear value (v1); destructure all fields",
            ),
            onto: r0.diags,
          ),
        )
      } else {
        produce r0
      }
    },
    EIndex(base: base, index: index, span: span) => {
      let baseTy = synthExpr(e: base, tenv: ctx.tenv)
      let r0 = checkLinearExpr(e: base, ctx: ctx, diags: diags)
      let r1i = checkLinearExpr(e: index, ctx: r0.ctx, diags: r0.diags)
      let r1 = LR(ctx: r1i.ctx, diags: rejectPinnedConsumed(pinned: borrowOwnersOf(e: base, ctx: ctx), before: r0.ctx.env, after: r1i.ctx.env, span: exprSpan(e: index), diags: r1i.diags))
      produce if (tyIsLinear(ty: baseTy, names: ctx.linearNames) == Yes) {
        produce LR(
          ctx: r1.ctx,
          diags: list.append(
            item: diag.error(
              code: "E0421",
              span: span,
              message: "cannot index a linear value (v1); destructure all elements",
            ),
            onto: r1.diags,
          ),
        )
      } else {
        produce r1
      }
    },
    EPipe(op: op, subject: subject, stage: stage, span: span) => {
      let r0 = checkLinearExpr(e: subject, ctx: ctx, diags: diags)
      let input = match op { PipeNormal => synthExpr(e: subject, tenv: ctx.tenv), PipeOptional => match synthExpr(e: subject, tenv: ctx.tenv) { TOption(item) => item, _ => THole } }
      let stageR = match stage {
        ECall(callee: callee, args: values, span: _) => checkLinearPipeStage(callee: callee, values: values, input: input, subject: subject, subjectSpan: exprSpan(e: subject), ctx: r0.ctx, diags: r0.diags),
        _ => checkLinearPipeStage(callee: stage, values: [], input: input, subject: subject, subjectSpan: exprSpan(e: subject), ctx: r0.ctx, diags: r0.diags),
      }
      produce if (op == PipeOptional) {
        produce mergeLinearBranches(
          left: r0.ctx.env,
          right: stageR.ctx.env,
          span: span,
          base: r0.ctx,
          diags: stageR.diags,
        )
      } else {
        produce stageR
      }
    },
    ETry(inner: inner, span: span) => {
      // Other live linears would leak on the Err path.
      let d0 = rejectLiveAtTry(binds: ctx.env.binds, span: span, diags: diags)
      // The try expression itself may consume linears (e.g. close(file: file)).
      // Snapshot live set before; after inner, newly remaining lives that were
      // already live are fine if consumed; the check above rejects ANY live
      // binding at the try site *before* evaluating the inner call's args.
      // Interpretation: at `try`, every *other* live linear must already be
      // consumed. Linears consumed *by* the try's inner expression are OK —
      // they are not live *at* the try, they are consumed during it.
      // So we only error on linears still live that are NOT consumed by inner.
      // Spec: "at a try, every *other* live linear binding must already be
      // consumed". The resource being operated on can be consumed by the call.
      // Practical rule: evaluate inner first for consumption, then ensure no
      // live linears remain that existed before and weren't the ones consumed
      // by inner… Simplest conforming rule used here: before evaluating inner,
      // no live linears are allowed unless the inner expression's free linear
      // uses will consume them. We evaluate inner, which consumes what it uses;
      // then any still-live binding that was live at entry is E0419.
      let r1 = checkLinearExpr(e: inner, ctx: ctx, diags: d0)
      // Re-check: any binding that is still live after inner and was live at
      // entry is a leak on Err (inner didn't consume it).
      let d1 = rejectStillLiveFrom(
        before: ctx.env,
        after: r1.ctx.env,
        span: span,
        diags: r1.diags,
      )
      produce LR(ctx: r1.ctx, diags: d1)
    },
    EAwait(inner: inner, span: _) => checkLinearExpr(e: inner, ctx: ctx, diags: diags),
    EReturn(inner: inner, span: _) => {
      let escaped = borrowOwnersOf(e: inner, ctx: ctx)
      let r0 = checkLinearExpr(e: inner, ctx: ctx, diags: diags)
      // Return exits the function: remaining live linears (not returned) leak.
      // The returned expression already consumed what it used.
      let d1 = drainLiveLinears(env: r0.ctx.env, diags: rejectBorrowEscape(owners: escaped, span: exprSpan(e: inner), diags: r0.diags), why: "return path")
      // After return, treat all as consumed so join with other paths works.
      produce LR(
        ctx: LCtx(
          linearNames: r0.ctx.linearNames,
          tenv: r0.ctx.tenv,
          env: killAllLive(env: r0.ctx.env),
          borrows: r0.ctx.borrows,
        ),
        diags: d1,
      )
    },
    EProduce(inner: inner, span: _) => {
      let r0 = checkLinearExpr(e: inner, ctx: ctx, diags: diags)
      let env = r0.ctx.env
      let exits = if (env.reachable == Yes) { produce list.prepend(item: env.binds, onto: env.exits) } else { produce env.exits }
      produce LR(
        ctx: LCtx(linearNames: r0.ctx.linearNames, tenv: r0.ctx.tenv, env: withExits(env: killAllLive(env: env), exits: exits), borrows: r0.ctx.borrows),
        diags: r0.diags,
      )
    },
    EPanic(inner: inner, span: _) => {
      // panic diverges (§7.4): the operand is evaluated (so a linear operand
      // is consumed), then the process aborts — no path continues with a
      // live obligation. Leave as consuming + killAllLive (sound).
      let r0 = checkLinearExpr(e: inner, ctx: ctx, diags: diags)
      produce LR(
        ctx: LCtx(
          linearNames: r0.ctx.linearNames,
          tenv: r0.ctx.tenv,
          env: killAllLive(env: r0.ctx.env),
          borrows: r0.ctx.borrows,
        ),
        diags: r0.diags,
      )
    },
    // inspect is a universal debug printer, not a consumer. With no borrows
    // in v1, a linear value cannot be observed without consuming it — reject
    // (E0421). Do not treat inspect as discharging the obligation.
    EInspect(inner: inner, span: span) => {
      let innerTy = synthExpr(e: inner, tenv: ctx.tenv)
      produce if (tyIsLinear(ty: innerTy, names: ctx.linearNames) == Yes) {
        produce LR(
          ctx: ctx,
          diags: list.append(
            item: diag.error(
              code: "E0421",
              span: span,
              message: "cannot `inspect` a linear value — consume it with a function that takes `="
                + tyLinearNameHint(ty: innerTy) + "`",
            ),
            onto: diags,
          ),
        )
      } else {
        produce checkLinearExpr(e: inner, ctx: ctx, diags: diags)
      }
    },
  }
}

/// `==`/`!=` on a borrowed address (typically against a NULL sentinel)
/// compares identity without dereferencing, so it stays valid after an owner
/// that might have contributed the address is released.
function checkLinearComparedExpr(op: BinOp, e: Expr, ctx: LCtx, diags: List<Diagnostic>): LR {
  return match e {
    EVar(name: name, span: span) => if (identityComparedAddress(op: op, e: e, ctx: ctx) == Yes) {
      produce consumeLinearVar(name: name, span: span, ctx: ctx, diags: diags)
    } else {
      produce checkLinearExpr(e: e, ctx: ctx, diags: diags)
    },
    _ => checkLinearExpr(e: e, ctx: ctx, diags: diags),
  }
}

/// Only a raw extern address (pointer or view) compares by identity; a Uno
/// type's `eq` protocol may dereference what it holds.
function identityComparedAddress(op: BinOp, e: Expr, ctx: LCtx): Pred {
  return match e {
    EVar(name: name, span: _) => if (op == OpEq || op == OpNe) {
      produce match lookupTy(tenv: ctx.tenv, name: name) {
        TNamed(typeName) => match lookupTy(tenv: ctx.tenv, name: externAddressKey(typeName: typeName)) {
          TBool | TStr => Yes,
          _ => No,
        },
        _ => No,
      }
    } else { produce No },
    _ => No,
  }
}

function checkLinearCondition(e: Expr, ctx: LCtx, diags: List<Diagnostic>): LR {
  return checkLinearExpr(e: e, ctx: ctx, diags: rejectLinearObservation(value: e, ctx: ctx, diags: diags))
}

function rejectLinearObservation(value: Expr, ctx: LCtx, diags: List<Diagnostic>): List<Diagnostic> {
  return if (tyIsLinear(ty: synthExpr(e: value, tenv: ctx.tenv), names: ctx.linearNames) == Yes) {
    produce list.append(item: diag.error(code: "E0421", span: exprSpan(e: value), message: "cannot compare or test the truthiness of a linear value; destructure it or pass it to a consuming function"), onto: diags)
  } else { produce diags }
}

function checkLinearPipeStage(callee: Expr, values: List<LabeledValue<Expr>>, input: Ty, subject: Expr, subjectSpan: Span, ctx: LCtx, diags: List<Diagnostic>): LR {
  let subjectPins = borrowOwnersOf(e: subject, ctx: ctx)
  let calleeChecked = checkLinearExpr(e: callee, ctx: ctx, diags: diags)
  let checked = LR(ctx: calleeChecked.ctx, diags: rejectPinnedConsumed(pinned: subjectPins, before: ctx.env, after: calleeChecked.ctx.env, span: exprSpan(e: callee), diags: calleeChecked.diags))
  let raw = synthRawPipeCallee(callee: callee, subjectTy: input, vals: values, tenv: checked.ctx.tenv)
  let signature = instantiateFunctionForPipe(fnTy: raw, subjectTy: input, vals: values, span: exprSpan(e: callee), tenv: checked.ctx.tenv)
  let remaining = match signature { TFun(params: [_, ...rest], ret: ret) => TFun(params: rest, ret: ret), _ => signature }
  let genericDiags = match raw {
    TFun(params: [first, ...rest], ret: _) => if (isLinearTransferConstructor(callee: callee, tenv: checked.ctx.tenv) == No) {
      produce checkLinearGenericValues(params: rest, vals: values, used: [], ctx: checked.ctx, diags: checkLinearGenericParameter(formal: first.value, actual: input, span: subjectSpan, names: checked.ctx.linearNames, diags: checkLinearRecordIntrinsic(callee: callee, recordTy: input, ctx: checked.ctx, diags: checked.diags)))
    } else { produce checked.diags },
    _ => checked.diags,
  }
  // `Ok |> f` is `f(Ok)`: the piped subject gets the same linear-transfer
  // constructor exemption as a direct call.
  let contextual = match signature {
    TFun(params: [LabeledValue(_, expected), ..._], ret: _) => if (isLinearTransferConstructor(callee: subject, tenv: ctx.tenv) == Yes) { produce genericDiags } else {
      produce checkLinearSchemeSpecialization(formal: input, actual: expected, span: subjectSpan, names: ctx.linearNames, diags: genericDiags)
    },
    _ => genericDiags,
  }
  let pinned = appendOwners(acc: subjectPins, owners: borrowOwnersOf(e: callee, ctx: ctx))
  // `owner |> Ctor(...)` packages exactly like `Ctor(owner, ...)`; the
  // subject has already moved, so owners are resolved by binding identity.
  let moved = if (isLinearTransferConstructor(callee: callee, tenv: ctx.tenv) == Yes) {
    produce boundOwners(names: packagedLinearNamesAll(items: list.prepend(item: subject, onto: argumentValues(args: values)), tenv: ctx.tenv, acc: []), env: ctx.env)
  } else { produce [] }
  return match moved {
    [] => checkLinearCallArgs(vals: values, calleeTy: remaining, pinned: pinned, moved: [], ctx: checked.ctx, diags: contextual),
    _ => withLinearBorrows(
      result: checkLinearCallArgs(
        vals: movesLast(vals: values),
        calleeTy: remaining,
        pinned: ownersWithout(owners: pinned, excluded: moved),
        moved: moved,
        ctx: LCtx(linearNames: checked.ctx.linearNames, tenv: checked.ctx.tenv, env: checked.ctx.env, borrows: borrowsWithoutOwners(borrows: checked.ctx.borrows, owners: moved)),
        diags: rejectSelfBorrowingValue(items: list.prepend(item: subject, onto: argumentValues(args: values)), moved: moved, ctx: ctx, diags: contextual),
      ),
      borrows: checked.ctx.borrows,
    ),
  }
}

/// Owner identities of the current bindings of `names`, consumed or not.
function boundOwners(names: List<String>, env: LEnv): List<LOwner> {
  return match names {
    [] => [],
    [name, ...rest] => match lenvLookup(env: env, name: name) {
      Some(LBind(name: _, span: span, live: _)) => list.prepend(item: LOwner(name: name, span: span), onto: boundOwners(names: rest, env: env)),
      None => boundOwners(names: rest, env: env),
    },
  }
}

/// Best-effort name for E0421 inspect messages (`=File`, not `=TResult…`).
function tyLinearNameHint(ty: Ty): String {
  return match ty {
    TNamed(name) => nominalSourceName(name: name),
    TVar(name) => genericSourceName(name: name),
    TNever => "Never",
    TApplied(name: name, args: args) => nominalSourceName(name: name) + "<" + typeDisplayArgs(
      types: args,
      acc: "",
    ) + ">",
    TResult(ok: ok, err: _) => tyLinearNameHint(ty: ok),
    TAsyncResult(ok: ok, err: _) => tyLinearNameHint(ty: ok),
    TOption(item: item) => tyLinearNameHint(ty: item),
    TList(item: item) => tyLinearNameHint(ty: item),
    _ => "T",
  }
}

function killAllLive(env: LEnv): LEnv {
  return LEnv(
    binds: killAllLiveGo(binds: env.binds, acc: []),
    reachable: No,
    exits: env.exits,
  )
}

function killAllLiveGo(binds: List<LBind>, acc: List<LBind>): List<LBind> {
  return match binds {
    [] => acc,
    [b, ...rest] => killAllLiveGo(
      binds: rest,
      acc: list.append(
        item: LBind(name: b.name, span: b.span, live: No),
        onto: acc,
      ),
    ),
  }
}

function rejectLiveAtTry(binds: List<LBind>, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  // Pre-try hook retained for call-site symmetry; leak detection is
  // rejectStillLiveFrom after the inner expression runs.
  return match binds {
    [] => if (span.start < 0) { produce diags } else { produce diags },
    _ => if (span.start < 0) { produce diags } else { produce diags },
  }
}

function rejectStillLiveFrom(
  before: LEnv,
  after: LEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  // Try-site span kept for call-site API; messages use each binding's span.
  if (span.start < 0) {
    return rejectStillLiveGo(binds: before.binds, after: after, diags: diags)
  } else {
    return rejectStillLiveGo(binds: before.binds, after: after, diags: diags)
  }
}

function rejectStillLiveGo(
  binds: List<LBind>,
  after: LEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match binds {
    [] => diags,
    [b, ...rest] => if (b.live == Yes) {
      produce match lenvLookup(env: after, name: b.name) {
        Some(LBind(name: _, span: _, live: Yes)) => rejectStillLiveGo(
          binds: rest,
          after: after,
          diags: list.append(
            item: diag.error(
              code: "E0419",
              span: b.span,
              message: "`" + b.name + "` would leak on the `Err` path of this `try`",
            ),
            onto: diags,
          ),
        ),
        _ => rejectStillLiveGo(binds: rest, after: after, diags: diags),
      }
    } else {
      produce rejectStillLiveGo(binds: rest, after: after, diags: diags)
    },
  }
}

function checkLinearLambda(params: List<Param>, body: Expr, span: Span, expected: Ty, ctx: LCtx, diags: List<Diagnostic>): LR {
  let tenv1 = bindParamTysExpected(params: params, expected: expected, tenv: ctx.tenv)
  let d1 = checkLinearLambdaParams(params: params, lin: ctx.linearNames, tenv: tenv1, diags: diags)
  let d2 = rejectDanglingCaptures(borrows: ctx.borrows, params: params, body: body, span: span, env: ctx.env, diags: rejectLinearCapture(
    env: ctx.env,
    params: params,
    body: body,
    span: span,
    diags: d1,
  ))
  // Lambda body is checked in isolation (cannot capture linears).
  let env0 = emptyLEnv(seed: 0)
  let r = checkLinearExpr(
    e: body,
    ctx: LCtx(linearNames: ctx.linearNames, tenv: tenv1, env: env0, borrows: []),
    diags: d2,
  )
  // Outer linear env is unchanged by lambda definition.
  return LR(
    ctx: LCtx(linearNames: ctx.linearNames, tenv: ctx.tenv, env: ctx.env, borrows: ctx.borrows),
    diags: r.diags,
  )
}


function checkLinearLambdaParams(
  params: List<Param>,
  lin: LinearNames,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match params {
    [] => diags,
    [p, ...rest] => {
      let d0 = checkLinearTypeExpr(
        ty: p.ty,
        span: p.span,
        lin: lin,
        inGenericHead: "",
        diags: diags,
      )
      let d1 = if (tyIsLinear(ty: lookupTy(tenv: tenv, name: p.name), names: lin) == Yes) {
        produce list.append(
          item: diag.error(
            code: "E0421",
            span: p.span,
            message: "lambdas cannot take linear parameters (v1)",
          ),
          onto: d0,
        )
      } else {
        produce d0
      }
      produce checkLinearLambdaParams(params: rest, lin: lin, tenv: tenv, diags: d1)
    },
  }
}

function captureBoundParams(params: List<Param>, bound: List<String>): List<String> {
  return match params {
    [] => bound,
    [p, ...rest] => captureBoundParams(
      params: rest,
      bound: list.append(item: p.name, onto: bound),
    ),
  }
}

function captureBoundPattern(pat: Pattern, bound: List<String>): List<String> {
  return match pat {
    PResolvedCtor(resolved) => captureBoundPattern(pat: resolvedPatternSource(resolved: resolved), bound: bound),
    PAlias(pattern: pattern, name: name) => captureBoundPattern(pat: pattern, bound: list.append(item: name, onto: bound)),
    PBind(name: name, linear: _) => list.append(item: name, onto: bound),
    PCtor(name: _, args: args) => captureBoundPatterns(pats: patternArgumentValues(arguments: args), bound: bound),
    PList(items: items, rest: rest) => {
      let withItems = captureBoundPatterns(pats: items, bound: bound)
      produce match rest {
        None => withItems,
        Some(name) => list.append(item: name, onto: withItems),
      }
    },
    _ => bound,
  }
}

function captureBoundPatterns(pats: List<Pattern>, bound: List<String>): List<String> {
  return match pats {
    [] => bound,
    [pat, ...rest] => captureBoundPatterns(
      pats: rest,
      bound: captureBoundPattern(pat: pat, bound: bound),
    ),
  }
}

type CaptureQuery = CaptureName(String) | CaptureProtocol

function exprCapturesName(e: Expr, name: String, bound: List<String>): Pred {
  return exprCaptures(e: e, query: CaptureName(name), bound: bound)
}

function exprCaptures(e: Expr, query: CaptureQuery, bound: List<String>): Pred {
  let protocol = match query { CaptureProtocol => true, CaptureName(_) => false }
  return match e {
    EInt(value: _, span: _) | EFloat(value: _, span: _) | EBool(value: _, span: _) | EStr(value: _, span: _) => No,
    ETemplate(tag: tag, head: _, interpolations: holes, span: _) => {
      let tagCaptures = match tag { None => No, Some(callee) => exprCaptures(e: callee, query: query, bound: bound) }
      produce protocol || tagCaptures == Yes ? Yes : exprsCapture(items: templateValues(interpolations: holes), query: query, bound: bound)
    },
    EVar(name: used, span: _) => match query {
      CaptureName(name) => used == name && nameInList(names: bound, name: name) == No ? Yes : No,
      CaptureProtocol => No,
    },
    ECall(callee: callee, args: vals, span: _) =>
      exprCaptures(e: callee, query: query, bound: bound) == Yes ? Yes : exprsCapture(items: argumentValues(args: vals), query: query, bound: bound),
    EBinary(op: _, left: left, right: right, span: _) =>
      protocol || exprCaptures(e: left, query: query, bound: bound) == Yes ? Yes : exprCaptures(e: right, query: query, bound: bound),
    EUnary(op: _, operand: operand, span: _) => protocol ? Yes : exprCaptures(e: operand, query: query, bound: bound),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) =>
      exprCaptures(e: storage, query: query, bound: bound) == Yes ? Yes : exprCaptures(e: offset, query: query, bound: bound),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) =>
      protocol || exprCaptures(e: cond, query: query, bound: bound) == Yes || blockCaptures(items: thenItems, query: query, bound: bound) == Yes
        ? Yes : blockCaptures(items: elseItems, query: query, bound: bound),
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) =>
      protocol || exprCaptures(e: cond, query: query, bound: bound) == Yes || exprCaptures(e: thenExpr, query: query, bound: bound) == Yes
        ? Yes : exprCaptures(e: elseExpr, query: query, bound: bound),
    EMatch(scrut: scrut, arms: pats, span: _) =>
      exprCaptures(e: scrut, query: query, bound: bound) == Yes ? Yes : matchCaptures(arms: pats, query: query, bound: bound),
    EBlock(items: items, span: _) => blockCaptures(items: items, query: query, bound: bound),
    ELet(name: _, linear: _, ty: _, value: value, span: _) | ELetPattern(pat: _, value: value, span: _) =>
      exprCaptures(e: value, query: query, bound: bound),
    ELambda(params: params, body: body, span: _) =>
      exprCaptures(e: body, query: query, bound: captureBoundParams(params: params, bound: bound)),
    EList(items: items, span: _) => exprsCapture(items: items, query: query, bound: bound),
    ERecord(fields: vals, span: _) => exprsCapture(items: recordValues(fields: vals), query: query, bound: bound),
    EDict(entries: keys, span: _) =>
      exprsCapture(items: dictionaryKeys(entries: keys), query: query, bound: bound) == Yes ? Yes : exprsCapture(items: dictionaryValues(entries: keys), query: query, bound: bound),
    EField(base: base, name: _, span: _) | EOptionalField(base: base, name: _, span: _) => exprCaptures(e: base, query: query, bound: bound),
    EIndex(base: base, index: index, span: _) =>
      exprCaptures(e: base, query: query, bound: bound) == Yes ? Yes : exprCaptures(e: index, query: query, bound: bound),
    EPipe(op: _, subject: subject, stage: stage, span: _) =>
      exprCaptures(e: subject, query: query, bound: bound) == Yes ? Yes : exprCaptures(e: stage, query: query, bound: bound),
    ETry(inner: inner, span: _) | EAwait(inner: inner, span: _) | EReturn(inner: inner, span: _)
    | EProduce(inner: inner, span: _) | EPanic(inner: inner, span: _) | EInspect(inner: inner, span: _) =>
      exprCaptures(e: inner, query: query, bound: bound),
  }
}

function exprsCapture(items: List<Expr>, query: CaptureQuery, bound: List<String>): Pred {
  return match items {
    [] => No,
    [item, ...rest] => exprCaptures(e: item, query: query, bound: bound) == Yes ? Yes : exprsCapture(items: rest, query: query, bound: bound),
  }
}

function blockCapturesName(items: List<Expr>, name: String, bound: List<String>): Pred {
  return blockCaptures(items: items, query: CaptureName(name), bound: bound)
}

function blockCaptures(items: List<Expr>, query: CaptureQuery, bound: List<String>): Pred {
  return match items {
    [] => No,
    [item, ...rest] => if (exprCaptures(e: item, query: query, bound: bound) == Yes) {
      produce Yes
    } else {
      let next = match item {
        ELet(name: local, linear: _, ty: _, value: _, span: _) => list.append(item: local, onto: bound),
        ELetPattern(pat: pat, value: _, span: _) => captureBoundPattern(pat: pat, bound: bound),
        _ => bound,
      }
      produce blockCaptures(items: rest, query: query, bound: next)
    },
  }
}

function matchCaptures(arms: List<MatchArm>, query: CaptureQuery, bound: List<String>): Pred {
  return match arms {
    [] => No,
    [MatchArm(pattern: pat, guard: guard, body: body), ...restArms] => {
      let inner = captureBoundPattern(pat: pat, bound: bound)
      let guardCaptures = match guard { None => No, Some(cond) => exprCaptures(e: cond, query: query, bound: inner) }
      produce guardCaptures == Yes || exprCaptures(e: body, query: query, bound: inner) == Yes ? Yes : matchCaptures(arms: restArms, query: query, bound: bound)
    },
  }
}

function rejectLinearCapture(
  env: LEnv,
  params: List<Param>,
  body: Expr,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return rejectLinearCaptureGo(
    binds: env.binds,
    body: body,
    bound: captureBoundParams(params: params, bound: []),
    span: span,
    diags: diags,
  )
}

function rejectLinearCaptureGo(
  binds: List<LBind>,
  body: Expr,
  bound: List<String>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match binds {
    [] => diags,
    // A consumed binding is captured as a use after move.
    [b, ...rest] => if (
      exprCapturesName(e: body, name: b.name, bound: bound) == Yes
    ) {
      produce rejectLinearCaptureGo(
        binds: rest,
        body: body,
        bound: bound,
        span: span,
        diags: list.append(
          item: diag.error(
            code: "E0421",
            span: span,
            message: "lambda cannot capture linear binding `" + b.name + "` (v1)",
          ),
          onto: diags,
        ),
      )
    } else {
      produce rejectLinearCaptureGo(
        binds: rest,
        body: body,
        bound: bound,
        span: span,
        diags: diags,
      )
    },
  }
}

// ─── Scoped-borrow provenance ──────────────────────────────────────────
// A `*owner` argument lends a linear owner's address to one synchronous host
// call. When that call (or anything computed from its result) yields a value
// that can still hold the address, the value records the owner binding. Such
// a value is usable only while every owner binding is live, and it never
// leaves the function.

/// Which pattern binders receive a match scrutinee's provenance.
type MatchBorrowSource = MatchBorrowSource(value: Expr, owners: List<LOwner>, before: LEnv)

function withLinearBorrows(result: LR, borrows: List<LBorrow>): LR {
  return LR(
    ctx: LCtx(linearNames: result.ctx.linearNames, tenv: result.ctx.tenv, env: result.ctx.env, borrows: borrows),
    diags: result.diags,
  )
}

function ownerSame(left: LOwner, right: LOwner): Pred {
  return left.name == right.name && left.span.start == right.span.start && left.span.end == right.span.end ? Yes : No
}

function ownerIn(owners: List<LOwner>, owner: LOwner): Pred {
  return match owners {
    [] => No,
    [first, ...rest] => ownerSame(left: first, right: owner) == Yes ? Yes : ownerIn(owners: rest, owner: owner),
  }
}

function appendOwners(acc: List<LOwner>, owners: List<LOwner>): List<LOwner> {
  return match owners {
    [] => acc,
    [owner, ...rest] => appendOwners(
      acc: ownerIn(owners: acc, owner: owner) == Yes ? acc : list.append(item: owner, onto: acc),
      owners: rest,
    ),
  }
}

function ownersWithout(owners: List<LOwner>, excluded: List<LOwner>): List<LOwner> {
  return match owners {
    [] => [],
    [owner, ...rest] => ownerIn(owners: excluded, owner: owner) == Yes
      ? ownersWithout(owners: rest, excluded: excluded)
      : list.prepend(item: owner, onto: ownersWithout(owners: rest, excluded: excluded)),
  }
}

function ownersShared(owners: List<LOwner>, with: List<LOwner>): List<LOwner> {
  return match owners {
    [] => [],
    [owner, ...rest] => ownerIn(owners: with, owner: owner) == Yes
      ? list.prepend(item: owner, onto: ownersShared(owners: rest, with: with))
      : ownersShared(owners: rest, with: with),
  }
}

/// The owner binding is live only while the same binding (not a later one
/// reusing its name) is still unconsumed.
function ownerLive(env: LEnv, owner: LOwner): Pred {
  return match lenvLookup(env: env, name: owner.name) {
    Some(LBind(name: _, span: span, live: Yes)) =>
      span.start == owner.span.start && span.end == owner.span.end ? Yes : No,
    _ => No,
  }
}

/// Current live linear bindings among `names`, as owner identities.
function liveOwners(names: List<String>, env: LEnv): List<LOwner> {
  return match names {
    [] => [],
    [name, ...rest] => match lenvLookup(env: env, name: name) {
      Some(LBind(name: _, span: span, live: Yes)) => list.prepend(item: LOwner(name: name, span: span), onto: liveOwners(names: rest, env: env)),
      _ => liveOwners(names: rest, env: env),
    },
  }
}

/// Owners live in `before` whose bindings `after` has consumed.
function consumedOwners(owners: List<LOwner>, before: LEnv, after: LEnv): List<LOwner> {
  return match owners {
    [] => [],
    [owner, ...rest] => ownerLive(env: before, owner: owner) == Yes && ownerLive(env: after, owner: owner) == No
      ? list.prepend(item: owner, onto: consumedOwners(owners: rest, before: before, after: after))
      : consumedOwners(owners: rest, before: before, after: after),
  }
}

function borrowOwnersNamed(borrows: List<LBorrow>, name: String): List<LOwner> {
  return match borrows {
    [] => [],
    [b, ...rest] => b.name == name ? b.owners : borrowOwnersNamed(borrows: rest, name: name),
  }
}

function lenvConsumed(env: LEnv, name: String): Pred {
  return match lenvLookup(env: env, name: name) {
    Some(LBind(name: _, span: _, live: No)) => Yes,
    _ => No,
  }
}

/// Owners of the value `e` evaluates to, computed before `e` runs.
function borrowOwnersOf(e: Expr, ctx: LCtx): List<LOwner> {
  return match ctx.borrows {
    [] => match ctx.env.binds {
      [] => [],
      _ => borrowOwnersGo(e: e, ctx: ctx),
    },
    _ => borrowOwnersGo(e: e, ctx: ctx),
  }
}

function borrowOwnersGo(e: Expr, ctx: LCtx): List<LOwner> {
  return match e {
    EVar(name: name, span: _) => borrowOwnersNamed(borrows: ctx.borrows, name: name),
    EUnary(op: UBorrow, operand: EVar(name: name, span: _), span: _)
    | EExternBorrowAtBytes(storage: EVar(name: name, span: _), offset: _, span: _) => {
      // Calling through a borrowed function capability lends a code address,
      // never storage that a result could point into.
      let direct = if (externFunctionCapabilityTy(ty: lookupTy(tenv: ctx.tenv, name: name), tenv: ctx.tenv) == Yes) {
        produce []
      } else {
        produce liveOwners(names: [name], env: ctx.env)
      }
      produce appendOwners(acc: direct, owners: borrowOwnersNamed(borrows: ctx.borrows, name: name))
    },
    // A storage or view read copies a stored value out; it never yields an
    // address into the borrowed object.
    ECall(callee: callee, args: vals, span: _) => if (externStorageReadCall(callee: callee, tenv: ctx.tenv) == Yes) {
      produce []
    } else {
      produce carriedBorrowOwners(e: e, owners: borrowOwnersAll(items: list.prepend(item: callee, onto: argumentValues(args: vals)), ctx: ctx, acc: []), ctx: ctx)
    },
    EPipe(op: _, subject: subject, stage: stage, span: _) => {
      let callee = match stage { ECall(callee: callee, args: _, span: _) => callee, _ => stage }
      let parts = match stage {
        ECall(callee: callee, args: vals, span: _) => list.prepend(item: subject, onto: list.prepend(item: callee, onto: argumentValues(args: vals))),
        _ => [subject, stage],
      }
      produce if (externStorageReadCall(callee: callee, tenv: ctx.tenv) == Yes) {
        produce []
      } else {
        produce carriedBorrowOwners(e: e, owners: borrowOwnersAll(items: parts, ctx: ctx, acc: []), ctx: ctx)
      }
    },
    // A unary protocol (`neg`, `toBool`) on a user type can return the value
    // that carries the borrow.
    EUnary(op: _, operand: operand, span: _) => carriedBorrowOwners(e: e, owners: borrowOwnersGo(e: operand, ctx: ctx), ctx: ctx),
    ETemplate(tag: tag, head: _, interpolations: holes, span: _) => {
      let parts = match tag { None => templateValues(interpolations: holes), Some(t) => list.prepend(item: t, onto: templateValues(interpolations: holes)) }
      produce carriedBorrowOwners(e: e, owners: borrowOwnersAll(items: parts, ctx: ctx, acc: []), ctx: ctx)
    },
    EBinary(op: _, left: left, right: right, span: _) =>
      carriedBorrowOwners(e: e, owners: borrowOwnersAll(items: [left, right], ctx: ctx, acc: []), ctx: ctx),
    EIf(cond: _, thenItems: thenItems, elseItems: elseItems, span: _) =>
      carriedBorrowOwners(e: e, owners: appendOwners(acc: blockBorrowOwners(items: thenItems, ctx: ctx, tail: Yes, acc: []), owners: blockBorrowOwners(items: elseItems, ctx: ctx, tail: Yes, acc: [])), ctx: ctx),
    ETernary(cond: _, thenExpr: thenExpr, elseExpr: elseExpr, span: _) =>
      carriedBorrowOwners(e: e, owners: borrowOwnersAll(items: [thenExpr, elseExpr], ctx: ctx, acc: []), ctx: ctx),
    EMatch(scrut: scrut, arms: arms, span: _) =>
      carriedBorrowOwners(e: e, owners: matchBorrowOwners(arms: arms, scrut: scrut, owners: borrowOwnersGo(e: scrut, ctx: ctx), ctx: ctx, tail: Yes, acc: []), ctx: ctx),
    EBlock(items: items, span: _) => carriedBorrowOwners(e: e, owners: blockBorrowOwners(items: items, ctx: ctx, tail: Yes, acc: []), ctx: ctx),
    ELambda(params: params, body: body, span: _) =>
      capturedBorrowOwners(borrows: ctx.borrows, body: body, bound: captureBoundParams(params: params, bound: []), acc: []),
    EList(items: items, span: _) => carriedBorrowOwners(e: e, owners: borrowOwnersAll(items: items, ctx: ctx, acc: []), ctx: ctx),
    ERecord(fields: fields, span: _) => carriedBorrowOwners(e: e, owners: borrowOwnersAll(items: recordValues(fields: fields), ctx: ctx, acc: []), ctx: ctx),
    EDict(entries: entries, span: _) => carriedBorrowOwners(e: e, owners: borrowOwnersAll(items: dictionaryValues(entries: entries), ctx: ctx, acc: borrowOwnersAll(items: dictionaryKeys(entries: entries), ctx: ctx, acc: [])), ctx: ctx),
    EField(base: base, name: _, span: _) | EOptionalField(base: base, name: _, span: _) | EIndex(base: base, index: _, span: _)
    | ETry(inner: base, span: _) | EAwait(inner: base, span: _) =>
      carriedBorrowOwners(e: e, owners: borrowOwnersGo(e: base, ctx: ctx), ctx: ctx),
    EProduce(inner: inner, span: _) => borrowOwnersGo(e: inner, ctx: ctx),
    _ => [],
  }
}

/// A storage or view read copies a stored value out; it never yields an
/// address into the borrowed object.
function externStorageReadCall(callee: Expr, tenv: TypeEnv): Pred {
  return match callee {
    EVar(name: name, span: _) => match lookupKnown(tenv: tenv, name: externStorageReadKey(name: name)) {
      KInt(value: operation) => match lookupBindingIdentityNative(binds: typeBindsForName(tenv: tenv, name: name), name: name) {
        Some(current) => current == operation ? Yes : No,
        None => No,
      },
      _ => No,
    },
    _ => No,
  }
}

/// The owner a `*x` argument lends to the call itself, including a function
/// capability (which never becomes provenance of the call's result).
function directBorrowOwners(e: Expr, ctx: LCtx): List<LOwner> {
  return match e {
    EUnary(op: UBorrow, operand: EVar(name: name, span: _), span: _)
    | EExternBorrowAtBytes(storage: EVar(name: name, span: _), offset: _, span: _) => liveOwners(names: [name], env: ctx.env),
    _ => [],
  }
}

function borrowOwnersAll(items: List<Expr>, ctx: LCtx, acc: List<LOwner>): List<LOwner> {
  return match items {
    [] => acc,
    [item, ...rest] => borrowOwnersAll(items: rest, ctx: ctx, acc: appendOwners(acc: acc, owners: borrowOwnersGo(e: item, ctx: ctx))),
  }
}

/// A block's value comes from its tail (when `tail`) or any `produce`;
/// block-local bindings carry the provenance of their initializers.
function blockBorrowOwners(items: List<Expr>, ctx: LCtx, tail: Pred, acc: List<LOwner>): List<LOwner> {
  return match items {
    [] => acc,
    [item, ...rest] => match item {
      ELet(name: name, linear: _, ty: _, value: value, span: _) => blockBorrowOwners(
        items: rest,
        ctx: LCtx(
          linearNames: ctx.linearNames,
          tenv: bindTy(tenv: ctx.tenv, name: name, ty: synthExpr(e: value, tenv: ctx.tenv)),
          env: ctx.env,
          borrows: rebindBorrows(borrows: ctx.borrows, names: [name], owners: borrowOwnersGo(e: value, ctx: ctx), moved: [], targets: []),
        ),
        tail: tail,
        acc: acc,
      ),
      ELetPattern(pat: pat, value: value, span: _) => blockBorrowOwners(
        items: rest,
        ctx: patternBorrowCtx(pat: pat, ty: synthExpr(e: value, tenv: ctx.tenv), owners: borrowOwnersGo(e: value, ctx: ctx), span: exprSpan(e: value), ctx: ctx),
        tail: tail,
        acc: acc,
      ),
      _ => blockBorrowOwners(items: rest, ctx: ctx, tail: tail, acc: appendOwners(acc: acc, owners: match rest {
        [] => tail == Yes ? borrowOwnersGo(e: item, ctx: ctx) : producedBorrowOwners(e: item, ctx: ctx),
        _ => producedBorrowOwners(e: item, ctx: ctx),
      })),
    },
  }
}

/// A statement contributes to its block's value only through `produce`.
function producedBorrowOwners(e: Expr, ctx: LCtx): List<LOwner> {
  return match e {
    EProduce(inner: inner, span: _) => borrowOwnersGo(e: inner, ctx: ctx),
    EIf(cond: _, thenItems: thenItems, elseItems: elseItems, span: _) =>
      appendOwners(acc: blockBorrowOwners(items: thenItems, ctx: ctx, tail: No, acc: []), owners: blockBorrowOwners(items: elseItems, ctx: ctx, tail: No, acc: [])),
    EBlock(items: items, span: _) => blockBorrowOwners(items: items, ctx: ctx, tail: No, acc: []),
    EMatch(scrut: scrut, arms: arms, span: _) => matchBorrowOwners(arms: arms, scrut: scrut, owners: borrowOwnersGo(e: scrut, ctx: ctx), ctx: ctx, tail: No, acc: []),
    _ => [],
  }
}

function matchBorrowOwners(arms: List<MatchArm>, scrut: Expr, owners: List<LOwner>, ctx: LCtx, tail: Pred, acc: List<LOwner>): List<LOwner> {
  return match arms {
    [] => acc,
    [MatchArm(pattern: pat, guard: _, body: body), ...rest] => {
      let armCtx = patternBorrowCtx(pat: pat, ty: synthExpr(e: scrut, tenv: ctx.tenv), owners: owners, span: exprSpan(e: scrut), ctx: ctx)
      let armOwners = tail == Yes ? borrowOwnersGo(e: body, ctx: armCtx) : producedBorrowOwners(e: body, ctx: armCtx)
      produce matchBorrowOwners(arms: rest, scrut: scrut, owners: owners, ctx: ctx, tail: tail, acc: appendOwners(acc: acc, owners: armOwners))
    },
  }
}

/// Bind a pattern's names with their real types (they may shadow outer
/// names) and give the scrutinee's provenance only to binders whose type can
/// hold an address.
function patternBorrowCtx(pat: Pattern, ty: Ty, owners: List<LOwner>, span: Span, ctx: LCtx): LCtx {
  let typed = bindLinearPattern(pat: pat, ty: ty, span: span, ctx: ctx, diags: [])
  let binders = captureBoundPattern(pat: pat, bound: [])
  return LCtx(
    linearNames: ctx.linearNames,
    tenv: typed.ctx.tenv,
    env: ctx.env,
    borrows: rebindBorrows(borrows: borrowsWithout(borrows: ctx.borrows, excluded: binders), names: borrowCarriers(names: binders, tenv: typed.ctx.tenv), owners: owners, moved: [], targets: []),
  )
}

/// Binders whose type can hold a host address; the rest never carry a borrow.
function borrowCarriers(names: List<String>, tenv: TypeEnv): List<String> {
  return match names {
    [] => [],
    [name, ...rest] => borrowFreeTy(ty: lookupTy(tenv: tenv, name: name), tenv: tenv, depth: 0, varsFree: No) == Yes
      ? borrowCarriers(names: rest, tenv: tenv)
      : list.prepend(item: name, onto: borrowCarriers(names: rest, tenv: tenv)),
  }
}

function capturedBorrowOwners(borrows: List<LBorrow>, body: Expr, bound: List<String>, acc: List<LOwner>): List<LOwner> {
  return match borrows {
    [] => acc,
    [b, ...rest] => capturedBorrowOwners(
      borrows: rest,
      body: body,
      bound: bound,
      acc: exprCapturesName(e: body, name: b.name, bound: bound) == Yes ? appendOwners(acc: acc, owners: b.owners) : acc,
    ),
  }
}

/// A lambda may capture a borrowed value only while every owner is live; the
/// closure itself then carries those owners.
function rejectDanglingCaptures(borrows: List<LBorrow>, params: List<Param>, body: Expr, span: Span, env: LEnv, diags: List<Diagnostic>): List<Diagnostic> {
  let bound = captureBoundParams(params: params, bound: [])
  return list.fold(over: borrows, from: diags, with: (acc: List<Diagnostic>, b: LBorrow) =>
    if (exprCapturesName(e: body, name: b.name, bound: bound) == Yes) {
      produce list.fold(over: b.owners, from: acc, with: (inner: List<Diagnostic>, owner: LOwner) =>
        if (ownerLive(env: env, owner: owner) == No) {
          produce list.append(
            item: diag.error(
              code: "E0420",
              span: span,
              message: "lambda captures `" + b.name + "`, which borrows linear value `" + owner.name + "` that was already consumed",
            ),
            onto: inner,
          )
        } else { produce inner })
    } else { produce acc })
}

/// Only a value whose type can hold a host address keeps provenance; reading
/// a scalar through a view ends the borrow.
function carriedBorrowOwners(e: Expr, owners: List<LOwner>, ctx: LCtx): List<LOwner> {
  return match owners {
    [] => [],
    _ => borrowFreeTy(ty: synthExpr(e: e, tenv: ctx.tenv), tenv: ctx.tenv, depth: 0, varsFree: No) == Yes ? [] : owners,
  }
}

/// `varsFree` holds inside a generic nominal whose arguments were already
/// proved borrow-free, so its type parameters cannot hold an address.
function borrowFreeTy(ty: Ty, tenv: TypeEnv, depth: Int, varsFree: Pred): Pred {
  return match ty {
    TInt | TBool | TStr | TFloat | TUnit | TNever => Yes,
    TVar(_) => varsFree,
    TOption(item: item) | TList(item: item) => borrowFreeTy(ty: item, tenv: tenv, depth: depth, varsFree: varsFree),
    TResult(ok: ok, err: err) | TAsyncResult(ok: ok, err: err) => borrowFreeTys(tys: [ok, err], tenv: tenv, depth: depth, varsFree: varsFree),
    TRecord(fields: fields) => borrowFreeTys(tys: recordFieldTypes(fields: fields), tenv: tenv, depth: depth, varsFree: varsFree),
    TNamed(name) => borrowFreeNamed(name: name, tenv: tenv, depth: depth, varsFree: No),
    TApplied(name: name, args: args) => if (borrowFreeTys(tys: args, tenv: tenv, depth: depth, varsFree: varsFree) == Yes) {
      produce borrowFreeNamed(name: name, tenv: tenv, depth: depth, varsFree: Yes)
    } else { produce No },
    _ => No,
  }
}

function borrowFreeNamed(name: String, tenv: TypeEnv, depth: Int, varsFree: Pred): Pred {
  if (depth > 3) {
    return No
  }
  return match lookupTy(tenv: tenv, name: externStorageKey(typeName: name)) {
    // Compiler-owned storage is itself an owner, never a derived address.
    TBool => Yes,
    _ => match lookupTy(tenv: tenv, name: externAddressKey(typeName: name)) {
      TInt | TUnit | TFun(params: _, ret: _) => Yes,
      TBool | TStr => No,
      _ => match lookupTy(tenv: tenv, name: typeSchemaName(typeName: name)) {
        TFun(params: params, ret: _) => borrowFreeTys(tys: list.map(over: params, transform: (param: LabeledValue<Ty>) => param.value), tenv: tenv, depth: match depth + 1 { Ok(next) => next, Err(_) => depth }, varsFree: varsFree),
        _ => No,
      },
    },
  }
}

function borrowFreeTys(tys: List<Ty>, tenv: TypeEnv, depth: Int, varsFree: Pred): Pred {
  return match tys {
    [] => Yes,
    [ty, ...rest] => borrowFreeTy(ty: ty, tenv: tenv, depth: depth, varsFree: varsFree) == Yes ? borrowFreeTys(tys: rest, tenv: tenv, depth: depth, varsFree: varsFree) : No,
  }
}

function externFunctionCapabilityTy(ty: Ty, tenv: TypeEnv): Pred {
  return match ty {
    TNamed(name) => match lookupTy(tenv: tenv, name: externAddressKey(typeName: name)) {
      TFun(params: _, ret: _) => Yes,
      _ => No,
    },
    _ => No,
  }
}

/// Owners moved by a linear constructor or record literal stay alive inside
/// the new value, so borrows of them now depend on the binding that receives it.
function packagedLinearNames(e: Expr, tenv: TypeEnv): List<String> {
  return match e {
    ECall(callee: callee, args: vals, span: _) => if (isLinearTransferConstructor(callee: callee, tenv: tenv) == Yes) {
      produce packagedLinearNamesAll(items: argumentValues(args: vals), tenv: tenv, acc: [])
    } else { produce [] },
    ERecord(fields: fields, span: _) => packagedLinearNamesAll(items: recordValues(fields: fields), tenv: tenv, acc: []),
    EPipe(op: PipeNormal, subject: subject, stage: stage, span: _) => match stage {
      ECall(callee: callee, args: vals, span: _) => if (isLinearTransferConstructor(callee: callee, tenv: tenv) == Yes) {
        produce packagedLinearNamesAll(items: list.prepend(item: subject, onto: argumentValues(args: vals)), tenv: tenv, acc: [])
      } else { produce [] },
      _ => if (isLinearTransferConstructor(callee: stage, tenv: tenv) == Yes) {
        produce packagedLinearNamesAll(items: [subject], tenv: tenv, acc: [])
      } else { produce [] },
    },
    _ => [],
  }
}

function packagedLinearNamesAll(items: List<Expr>, tenv: TypeEnv, acc: List<String>): List<String> {
  return match items {
    [] => acc,
    [item, ...rest] => packagedLinearNamesAll(
      items: rest,
      tenv: tenv,
      acc: match item {
        EVar(name: name, span: _) => list.append(item: name, onto: acc),
        _ => listConcatNames(left: acc, right: packagedLinearNames(e: item, tenv: tenv)),
      },
    ),
  }
}

function listConcatExprs(left: List<Expr>, right: List<Expr>): List<Expr> {
  return list.fold(over: right, from: left, with: (acc: List<Expr>, item: Expr) => list.append(item: item, onto: acc))
}

function listConcatNames(left: List<String>, right: List<String>): List<String> {
  return list.fold(over: right, from: left, with: (acc: List<String>, name: String) => list.append(item: name, onto: acc))
}

/// A direct owner move into a constructor is ordered after the other
/// arguments: moving does not end borrows that a sibling argument takes.
function movesLast(vals: List<LabeledValue<Expr>>): List<LabeledValue<Expr>> {
  let moves = list.fold(over: vals, from: [], with: (acc: List<LabeledValue<Expr>>, value: LabeledValue<Expr>) => match value.value {
    EVar(name: _, span: _) => list.append(item: value, onto: acc),
    _ => acc,
  })
  let others = list.fold(over: vals, from: [], with: (acc: List<LabeledValue<Expr>>, value: LabeledValue<Expr>) => match value.value {
    EVar(name: _, span: _) => acc,
    _ => list.append(item: value, onto: acc),
  })
  return list.fold(over: moves, from: others, with: (acc: List<LabeledValue<Expr>>, value: LabeledValue<Expr>) => list.append(item: value, onto: acc))
}

function borrowsWithoutOwners(borrows: List<LBorrow>, owners: List<LOwner>): List<LBorrow> {
  return match borrows {
    [] => [],
    [b, ...rest] => match ownersWithout(owners: b.owners, excluded: owners) {
      [] => borrowsWithoutOwners(borrows: rest, owners: owners),
      remaining => list.prepend(item: LBorrow(name: b.name, owners: remaining), onto: borrowsWithoutOwners(borrows: rest, owners: owners)),
    },
  }
}

function borrowsWithout(borrows: List<LBorrow>, excluded: List<String>): List<LBorrow> {
  return match borrows {
    [] => [],
    [b, ...rest] => nameInList(names: excluded, name: b.name) == Yes
      ? borrowsWithout(borrows: rest, excluded: excluded)
      : list.prepend(item: b, onto: borrowsWithout(borrows: rest, excluded: excluded)),
  }
}

/// Re-point borrows of `moved` owners at `targets`, then give each of `names`
/// the provenance `owners` (a binding never depends on itself).
function rebindBorrows(
  borrows: List<LBorrow>,
  names: List<String>,
  owners: List<LOwner>,
  moved: List<LOwner>,
  targets: List<LOwner>,
): List<LBorrow> {
  let repointed = match moved {
    [] => borrows,
    _ => list.map(over: borrows, transform: (b: LBorrow) => LBorrow(name: b.name, owners: repointOwners(owners: b.owners, moved: moved, targets: targets))),
  }
  let own = ownersWithout(owners: repointOwners(owners: owners, moved: moved, targets: targets), excluded: targets)
  let kept = borrowsWithout(borrows: repointed, excluded: names)
  return match own {
    [] => kept,
    _ => list.fold(over: names, from: kept, with: (acc: List<LBorrow>, name: String) => list.prepend(item: LBorrow(name: name, owners: own), onto: acc)),
  }
}

function repointOwners(owners: List<LOwner>, moved: List<LOwner>, targets: List<LOwner>): List<LOwner> {
  return match moved {
    [] => owners,
    _ => list.fold(over: owners, from: [], with: (acc: List<LOwner>, owner: LOwner) =>
      ownerIn(owners: moved, owner: owner) == Yes ? appendOwners(acc: acc, owners: targets) : appendOwners(acc: acc, owners: [owner])),
  }
}

/// Pattern binders inherit the scrutinee's provenance. Destructuring a linear
/// owner moves it into the new linear binders, which then own its borrows.
function bindPatternBorrows(pat: Pattern, owners: List<LOwner>, source: Expr, before: LEnv, scrutinee: LEnv, result: LR): LR {
  let binders = captureBoundPattern(pat: pat, bound: [])
  let carriers = borrowCarriers(names: binders, tenv: result.ctx.tenv)
  let moved = match source {
    EVar(name: name, span: _) => consumedOwners(owners: liveOwners(names: [name], env: before), before: before, after: scrutinee),
    _ => [],
  }
  return match owners {
    [] => match moved {
      [] => result,
      _ => withLinearBorrows(result: result, borrows: rebindBorrows(borrows: result.ctx.borrows, names: binders, owners: [], moved: moved, targets: liveOwners(names: binders, env: result.ctx.env))),
    },
    _ => withLinearBorrows(result: result, borrows: rebindBorrows(borrows: borrowsWithout(borrows: result.ctx.borrows, excluded: binders), names: carriers, owners: owners, moved: moved, targets: liveOwners(names: binders, env: result.ctx.env))),
  }
}

function rejectBorrowOwnersConsumed(name: String, span: Span, ctx: LCtx, diags: List<Diagnostic>): List<Diagnostic> {
  return match ctx.borrows {
    [] => diags,
    _ => list.fold(
      over: borrowOwnersNamed(borrows: ctx.borrows, name: name),
      from: diags,
      with: (acc: List<Diagnostic>, owner: LOwner) => if (ownerLive(env: ctx.env, owner: owner) == No) {
        produce list.append(
          item: diag.error(
            code: "E0420",
            span: span,
            message: "`" + name + "` borrows linear value `" + owner.name + "`, which was already consumed",
          ),
          onto: acc,
        )
      } else { produce acc },
    ),
  }
}

function rejectBorrowOfConsumed(operand: Expr, ctx: LCtx, diags: List<Diagnostic>): List<Diagnostic> {
  return match operand {
    EVar(name: name, span: span) => {
      let owned = if (lenvConsumed(env: ctx.env, name: name) == Yes) {
        produce list.append(
          item: diag.error(
            code: "E0420",
            span: span,
            message: "linear value `" + name + "` is borrowed after it was consumed",
          ),
          onto: diags,
        )
      } else { produce diags }
      produce rejectBorrowOwnersConsumed(name: name, span: span, ctx: ctx, diags: owned)
    },
    _ => diags,
  }
}

function rejectPinnedConsumed(pinned: List<LOwner>, before: LEnv, after: LEnv, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return list.fold(over: consumedOwners(owners: pinned, before: before, after: after), from: diags, with: (acc: List<Diagnostic>, owner: LOwner) =>
    list.append(
      item: diag.error(
        code: "E0420",
        span: span,
        message: "linear value `" + owner.name + "` is consumed while an earlier operand of this expression still borrows it",
      ),
      onto: acc,
    ))
}

/// A constructor that takes ownership of `x` cannot also hold a borrow of
/// `x`: the value would own and borrow the same binding at once.
function rejectSelfBorrowingValue(items: List<Expr>, moved: List<LOwner>, ctx: LCtx, diags: List<Diagnostic>): List<Diagnostic> {
  return match moved {
    [] => diags,
    _ => list.fold(over: items, from: diags, with: (acc: List<Diagnostic>, item: Expr) =>
      list.fold(over: ownersShared(owners: borrowOwnersOf(e: item, ctx: ctx), with: moved), from: acc, with: (inner: List<Diagnostic>, owner: LOwner) =>
        list.append(
          item: diag.error(
            code: "E0421",
            span: exprSpan(e: item),
            message: "a value cannot both own linear value `" + owner.name + "` and hold a borrow of it",
          ),
          onto: inner,
        ))),
  }
}

/// Operands evaluated left to right: an owner borrowed by an earlier operand
/// stays pinned until the whole expression has been evaluated.
function checkLinearPinnedExprs(items: List<Expr>, pinned: List<LOwner>, moved: List<LOwner>, ctx: LCtx, diags: List<Diagnostic>): LR {
  return match items {
    [] => LR(ctx: ctx, diags: diags),
    [item, ...rest] => {
      let checked = checkLinearExpr(e: item, ctx: ctx, diags: diags)
      produce checkLinearPinnedExprs(
        items: rest,
        pinned: appendOwners(acc: pinned, owners: ownersWithout(owners: borrowOwnersOf(e: item, ctx: ctx), excluded: moved)),
        moved: moved,
        ctx: checked.ctx,
        diags: rejectPinnedConsumed(pinned: pinned, before: ctx.env, after: checked.ctx.env, span: exprSpan(e: item), diags: checked.diags),
      )
    },
  }
}

function rejectBorrowEscape(owners: List<LOwner>, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return list.fold(over: owners, from: diags, with: (acc: List<Diagnostic>, owner: LOwner) => list.append(
    item: diag.error(
      code: "E0421",
      span: span,
      message: "cannot return a value that borrows linear value `" + owner.name + "`; it is valid only while `" + owner.name + "` is live in this function",
    ),
    onto: acc,
  ))
}

function consumeLinearVar(
  name: String,
  span: Span,
  ctx: LCtx,
  diags: List<Diagnostic>,
): LR {
  return match lenvLookup(env: ctx.env, name: name) {
    None => LR(ctx: ctx, diags: diags),
    Some(b) => if (b.live == Yes) {
      produce LR(
        ctx: LCtx(
          linearNames: ctx.linearNames,
          tenv: ctx.tenv,
          env: lenvConsume(env: ctx.env, name: name),
          borrows: ctx.borrows,
        ),
        diags: diags,
      )
    } else {
      produce LR(
        ctx: ctx,
        diags: list.append(
          item: diag.error(
            code: "E0420",
            span: span,
            message: "linear value `" + name + "` used more than once",
          ),
          onto: diags,
        ),
      )
    },
  }
}

function checkLinearCallArgs(vals: List<LabeledValue<Expr>>, calleeTy: Ty, pinned: List<LOwner>, moved: List<LOwner>, ctx: LCtx, diags: List<Diagnostic>): LR {
  return match calleeTy {
    TFun(params: params, ret: _) => {
      let checked = checkLinearCallCompatibility(params: params, vals: vals, used: [], ctx: ctx, diags: diags)
      // Runtime arguments are evaluated in source order before label-based
      // reordering. Track moves in that same order after compatibility uses the
      // ordinary checker's label mapping.
      produce checkLinearCallValues(values: vals, allValues: vals, params: params, index: 0, pinned: pinned, moved: moved, ctx: ctx, diags: checked)
    },
    _ => checkLinearCallValues(values: vals, allValues: vals, params: [], index: 0, pinned: pinned, moved: moved, ctx: ctx, diags: diags),
  }
}

function isLinearTransferConstructor(callee: Expr, tenv: TypeEnv): Pred {
  return match valueExprOf(e: callee) {
    EVar(name: name, span: _) => hasTyBinding(tenv: tenv, name: bareConstructorAccessKey(name: name)),
    EField(base: EVar(name: alias, span: _), name: name, span: _) => match lookupTy(tenv: tenv, name: alias) {
      TModule(path) => match moduleMemberOwner(path: path, member: name, tenv: tenv) {
        Some(owner) => hasTyBinding(tenv: tenv, name: constructorAccessKey(moduleAlias: owner, name: name)),
        None => No,
      },
      _ => No,
    },
    _ => No,
  }
}

function checkLinearCallGenerics(callee: Expr, raw: Ty, vals: List<LabeledValue<Expr>>, ctx: LCtx, diags: List<Diagnostic>): List<Diagnostic> {
  let inspected = checkLinearRecordIntrinsic(callee: callee, recordTy: callArgTypeForLabel(wanted: "record", vals: vals, tenv: ctx.tenv), ctx: ctx, diags: diags)
  return match raw {
    TFun(params: params, ret: _) => if (paramsHaveSchemeVar(params: params) == Yes && isLinearTransferConstructor(callee: callee, tenv: ctx.tenv) == No) {
      produce checkLinearGenericValues(params: params, vals: vals, used: [], ctx: ctx, diags: inspected)
    } else { produce inspected },
    _ => inspected,
  }
}

/// Looking a key up in a record drops every other field, so a record holding a
/// linear value cannot be inspected.
function checkLinearRecordIntrinsic(callee: Expr, recordTy: Ty, ctx: LCtx, diags: List<Diagnostic>): List<Diagnostic> {
  return match recordIntrinsicMember(callee: callee, tenv: ctx.tenv) {
    Some(member) => if (tyContainsLinear(ty: recordTy, names: ctx.linearNames) == Yes) {
      produce list.append(item: diag.error(code: "E0421", span: exprSpan(e: callee), message: "linear value cannot be inspected by `record." + member + "` (its other fields would be dropped)"), onto: diags)
    } else { produce diags },
    None => diags,
  }
}

function checkLinearGenericValues(params: List<LabeledValue<Ty>>, vals: List<LabeledValue<Expr>>, used: List<Int>, ctx: LCtx, diags: List<Diagnostic>): List<Diagnostic> {
  return match params {
    [] => diags,
    [parameter, ...rest] => match findCallArg(expected: parameter.label, vals: vals, used: used, index: 0) {
      None => checkLinearGenericValues(params: rest, vals: vals, used: used, ctx: ctx, diags: diags),
      Some(found) => {
        let checked = if (tyHasSchemeVar(ty: parameter.value) == Yes) {
          produce checkLinearGenericParameter(formal: parameter.value, actual: synthExpr(e: found.value, tenv: ctx.tenv), span: exprSpan(e: found.value), names: ctx.linearNames, diags: diags)
        } else { produce diags }
        produce checkLinearGenericValues(params: rest, vals: vals, used: list.prepend(item: found.index, onto: used), ctx: ctx, diags: checked)
      },
    },
  }
}

/// Check what flowed into the quantified variable: a function or an
/// `Option<(x) => =T>` argument is unrestricted yet still instantiates it to
/// (or through) a linear type.
function checkLinearGenericParameter(formal: Ty, actual: Ty, span: Span, names: LinearNames, diags: List<Diagnostic>): List<Diagnostic> {
  return checkLinearSchemeSpecialization(formal: formal, actual: actual, span: span, names: names, diags: diags)
}

function checkLinearSchemeSpecialization(formal: Ty, actual: Ty, span: Span, names: LinearNames, diags: List<Diagnostic>): List<Diagnostic> {
  if (tyHasSchemeVar(ty: formal) == No || actual == THole) {
    return diags
  }
  let inferred = inferTypeVariables(pattern: formal, actual: actual, bindings: [], scope: "linear-argument:")
  return if (list.fold(over: inferred, from: No, with: (found: Pred, binding: GenericBinding) => found == Yes ? Yes : tyContainsLinear(ty: binding.ty, names: names)) == Yes) {
    produce list.append(item: diag.error(code: "E0421", span: span, message: "linear value cannot instantiate an unrestricted generic parameter"), onto: diags)
  } else { produce diags }
}

/// Binding a generic variable to `=Token` through `(seed: Int) => =Token`
/// would drop or duplicate the token.
function tyContainsLinear(ty: Ty, names: LinearNames): Pred {
  return match ty {
    TNamed(name) => linearNamesHas(names: names, name: name),
    TApplied(name: name, args: args) => if (linearNamesHas(names: names, name: name) == Yes) { produce Yes } else { produce tysContainLinear(tys: args, names: names) },
    TOption(item: item) | TList(item: item) => tyContainsLinear(ty: item, names: names),
    TResult(ok: ok, err: err) | TAsyncResult(ok: ok, err: err) => tysContainLinear(tys: [ok, err], names: names),
    TRecord(fields: fields) => tysContainLinear(tys: recordFieldTypes(fields: fields), names: names),
    TFun(params: params, ret: ret) => tysContainLinear(tys: list.prepend(item: ret, onto: list.map(over: params, transform: (param: LabeledValue<Ty>) => param.value)), names: names),
    _ => No,
  }
}

function tysContainLinear(tys: List<Ty>, names: LinearNames): Pred {
  return match tys {
    [] => No,
    [t, ...rest] => if (tyContainsLinear(ty: t, names: names) == Yes) { produce Yes } else { produce tysContainLinear(tys: rest, names: names) },
  }
}

/// A hole in a plain result position (`Err(Failed)`) is a phantom payload;
/// inside a function type it is a real parameter or result.
function holeMeetsLinear(got: Ty, expected: Ty, transfer: Pred, names: LinearNames): Pred {
  return match got {
    THole => if (transfer == Yes) { produce No } else { produce tyContainsLinear(ty: expected, names: names) },
    TFun(params: gp, ret: gr) => match expected {
      TFun(params: ep, ret: er) => if (holesMeetLinear(gots: list.prepend(item: gr, onto: list.map(over: gp, transform: (param: LabeledValue<Ty>) => param.value)), expecteds: list.prepend(item: er, onto: list.map(over: ep, transform: (param: LabeledValue<Ty>) => param.value)), transfer: No, names: names) == Yes) { produce Yes } else { produce No },
      _ => No,
    },
    TOption(item: gi) => match expected { TOption(item: ei) => holeMeetsLinear(got: gi, expected: ei, transfer: transfer, names: names), _ => No },
    TList(item: gi) => match expected { TList(item: ei) => holeMeetsLinear(got: gi, expected: ei, transfer: transfer, names: names), _ => No },
    TResult(ok: gok, err: gerr) => match expected { TResult(ok: eok, err: eerr) => holesMeetLinear(gots: [gok, gerr], expecteds: [eok, eerr], transfer: transfer, names: names), _ => No },
    TAsyncResult(ok: gok, err: gerr) => match expected { TAsyncResult(ok: eok, err: eerr) => holesMeetLinear(gots: [gok, gerr], expecteds: [eok, eerr], transfer: transfer, names: names), _ => No },
    TApplied(name: gname, args: gargs) => match expected { TApplied(name: ename, args: eargs) => if (gname == ename) { produce holesMeetLinear(gots: gargs, expecteds: eargs, transfer: transfer, names: names) } else { produce No }, _ => No },
    _ => No,
  }
}

function holesMeetLinear(gots: List<Ty>, expecteds: List<Ty>, transfer: Pred, names: LinearNames): Pred {
  return match gots {
    [] => No,
    [got, ...gotRest] => match expecteds {
      [] => No,
      [expected, ...expectedRest] => if (holeMeetsLinear(got: got, expected: expected, transfer: transfer, names: names) == Yes) { produce Yes } else { produce holesMeetLinear(gots: gotRest, expecteds: expectedRest, transfer: transfer, names: names) },
    },
  }
}

function bindLinearSchemeContext(names: LinearNames, tenv: TypeEnv): TypeEnv {
  return match names.names {
    [] => tenv,
    _ => bindTy(tenv: tenv, name: "__uno_linear_scheme_context", ty: TRecord(fields: list.map(over: names.names, transform: (name: String) => NamedValue(name: name, value: THole)))),
  }
}

function valueExprOf(e: Expr): Expr {
  return match e {
    EReturn(inner: inner, span: _) | EProduce(inner: inner, span: _) => valueExprOf(e: inner),
    _ => e,
  }
}

function checkLinearSchemeCoercion(value: Expr, got: Ty, expected: Ty, tenv: TypeEnv, diags: List<Diagnostic>): List<Diagnostic> {
  if (expected == THole) {
    return diags
  }
  return match lookupTy(tenv: tenv, name: "__uno_linear_scheme_context") {
    TRecord(fields: fields) => if (tyHasSchemeVar(ty: got) == Yes) {
      produce if (isLinearTransferConstructor(callee: value, tenv: tenv) == Yes) {
        produce diags
      } else {
        produce checkLinearSchemeSpecialization(formal: got, actual: expected, span: exprSpan(e: value), names: LinearNames(names: recordFieldNames(fields: fields)), diags: diags)
      }
    } else {
      // A generic call closes its unconstrained quantified variables to
      // holes; such a hole must not be coerced into a linear type.
      produce match valueExprOf(e: value) {
        ECall(callee: _, args: _, span: _) => if (holeMeetsLinear(got: got, expected: expected, transfer: Yes, names: LinearNames(names: recordFieldNames(fields: fields))) == Yes) {
          produce list.append(item: diag.error(code: "E0421", span: exprSpan(e: value), message: "an unconstrained generic result cannot be specialized to a linear type"), onto: diags)
        } else { produce diags },
        _ => diags,
      }
    },
    _ => diags,
  }
}

/// Resolve a source argument's contextual type with the same label matcher
/// used by inference, structural checking, and codegen lowering.
function callArgumentType(params: List<LabeledValue<Ty>>, values: List<LabeledValue<Expr>>, used: List<Int>, index: Int): Ty {
  return match params {
    [] => THole,
    [parameter, ...rest] => match findCallArg(expected: parameter.label, vals: values, used: used, index: 0) {
      None => callArgumentType(params: rest, values: values, used: used, index: index),
      Some(found) => found.index == index ? parameter.value : callArgumentType(params: rest, values: values, used: list.prepend(item: found.index, onto: used), index: index),
    },
  }
}

function checkLinearCallValues(values: List<LabeledValue<Expr>>, allValues: List<LabeledValue<Expr>>, params: List<LabeledValue<Ty>>, index: Int, pinned: List<LOwner>, moved: List<LOwner>, ctx: LCtx, diags: List<Diagnostic>): LR {
  return match values {
    [] => LR(ctx: ctx, diags: diags),
    [argument, ...rest] => {
      let checked = match argument.value {
        ELambda(params: lambdaParams, body: body, span: span) => checkLinearLambda(params: lambdaParams, body: body, span: span, expected: callArgumentType(params: params, values: allValues, used: [], index: index), ctx: ctx, diags: diags),
        value => checkLinearExpr(e: value, ctx: ctx, diags: diags),
      }
      let released = rejectPinnedConsumed(pinned: pinned, before: ctx.env, after: checked.ctx.env, span: exprSpan(e: argument.value), diags: checked.diags)
      produce checkLinearCallValues(
        values: rest,
        allValues: allValues,
        params: params,
        index: advanceCallIndex(index: index),
        pinned: appendOwners(acc: pinned, owners: ownersWithout(owners: appendOwners(acc: borrowOwnersOf(e: argument.value, ctx: ctx), owners: directBorrowOwners(e: argument.value, ctx: ctx)), excluded: moved)),
        moved: moved,
        ctx: checked.ctx,
        diags: released,
      )
    },
  }
}

function checkLinearCallCompatibility(params: List<LabeledValue<Ty>>, vals: List<LabeledValue<Expr>>, used: List<Int>, ctx: LCtx, diags: List<Diagnostic>): List<Diagnostic> {
  return match params {
    [] => diags,
    [parameter, ...paramRest] => {
      let pty = parameter.value
      produce match findCallArg(expected: parameter.label, vals: vals, used: used, index: 0) {
        None => checkLinearCallCompatibility(params: paramRest, vals: vals, used: used, ctx: ctx, diags: diags),
        Some(found) => {
          let value = found.value
          let argLin = match value {
            EVar(name: name, span: _) => match lenvLookup(env: ctx.env, name: name) {
              Some(LBind(name: _, span: _, live: _)) => Yes,
              None => tyIsLinear(
                ty: synthExpr(e: value, tenv: ctx.tenv),
                names: ctx.linearNames,
              ),
            },
            _ => tyIsLinear(
              ty: synthExpr(e: value, tenv: ctx.tenv),
              names: ctx.linearNames,
            ),
          }
          let paramLin = tyIsLinear(ty: pty, names: ctx.linearNames)
          let nextDiags = if (argLin == Yes && paramLin == No) {
            produce list.append(
              item: diag.error(
                code: "E0418",
                span: exprSpan(e: value),
                message: "linear value passed to a non-linear parameter",
              ),
              onto: diags,
            )
          } else {
            produce diags
          }
          produce checkLinearCallCompatibility(params: paramRest, vals: vals, used: list.append(item: found.index, onto: used), ctx: ctx, diags: nextDiags)
        },
      }
    },
  }
}

/// Both branches start from `base`, so each one's own early `produce` exits
/// are the prefix of its `exits` beyond the base's.
function mergeLinearBranches(
  left: LEnv,
  right: LEnv,
  span: Span,
  base: LCtx,
  diags: List<Diagnostic>,
): LR {
  let exits = listConcatExits(
    left: newRegionExits(exits: right.exits, keep: exitCount(env: base.env)),
    right: left.exits,
  )
  let merged = mergeLinearBranchStates(left: left, right: right, span: span, base: base, diags: diags)
  return LR(ctx: LCtx(linearNames: merged.ctx.linearNames, tenv: merged.ctx.tenv, env: withExits(env: restoreConsumed(entry: base.env, env: merged.ctx.env), exits: exits), borrows: merged.ctx.borrows), diags: merged.diags)
}

function exitCount(env: LEnv): Int {
  return match list.length(of: env.exits) { Ok(value) => value, Err(_) => 0 }
}

function withExits(env: LEnv, exits: List<List<LBind>>): LEnv {
  return LEnv(binds: env.binds, reachable: env.reachable, exits: exits)
}

function newRegionExits(exits: List<List<LBind>>, keep: Int): List<List<LBind>> {
  let total = match list.length(of: exits) { Ok(value) => value, Err(_) => 0 }
  return if (total <= keep) {
    produce []
  } else {
    produce match exits {
      [] => [],
      [first, ...rest] => list.prepend(item: first, onto: newRegionExits(exits: rest, keep: keep)),
    }
  }
}

function listConcatExits(left: List<List<LBind>>, right: List<List<LBind>>): List<List<LBind>> {
  return match left {
    [] => right,
    [x, ...xs] => list.prepend(item: x, onto: listConcatExits(left: xs, right: right)),
  }
}

function closeLinearRegion(entry: LEnv, result: LR, span: Span): LR {
  let env = result.ctx.env
  let regionExits = newRegionExits(exits: env.exits, keep: exitCount(env: entry))
  return match regionExits {
    [] => LR(ctx: LCtx(linearNames: result.ctx.linearNames, tenv: result.ctx.tenv, env: withExits(env: env, exits: entry.exits), borrows: result.ctx.borrows), diags: result.diags),
    _ => {
      let outcomes = list.map(over: regionExits, transform: (binds: List<LBind>) => LEnv(binds: binds, reachable: Yes, exits: []))
      let all = if (env.reachable == Yes) {
        produce list.prepend(item: withExits(env: env, exits: []), onto: outcomes)
      } else {
        produce outcomes
      }
      let base = LCtx(linearNames: result.ctx.linearNames, tenv: result.ctx.tenv, env: withExits(env: env, exits: []), borrows: result.ctx.borrows)
      let joined = match all {
        [] => LR(ctx: base, diags: result.diags),
        [first, ...rest] => foldArmEnvs(envs: rest, acc: first, span: span, base: base, diags: result.diags),
      }
      produce LR(ctx: LCtx(linearNames: joined.ctx.linearNames, tenv: joined.ctx.tenv, env: withExits(env: joined.ctx.env, exits: entry.exits), borrows: joined.ctx.borrows), diags: joined.diags)
    },
  }
}

function mergeLinearBranchStates(
  left: LEnv,
  right: LEnv,
  span: Span,
  base: LCtx,
  diags: List<Diagnostic>,
): LR {
  if (left.reachable == No && right.reachable == Yes) {
    return LR(
      ctx: LCtx(linearNames: base.linearNames, tenv: base.tenv, env: right, borrows: base.borrows),
      diags: diags,
    )
  } else if (left.reachable == Yes && right.reachable == No) {
    return LR(
      ctx: LCtx(linearNames: base.linearNames, tenv: base.tenv, env: left, borrows: base.borrows),
      diags: diags,
    )
  } else if (left.reachable == No && right.reachable == No) {
    return LR(
      ctx: LCtx(linearNames: base.linearNames, tenv: base.tenv, env: left, borrows: base.borrows),
      diags: diags,
    )
  }
  // Live bindings are compared by identity: a branch that consumes `x` and
  // binds a fresh `x` does not leave the original `x` live.
  if (liveBindsIn(binds: left.binds, other: right) == Yes && liveBindsIn(binds: right.binds, other: left) == Yes) {
    // Both arms agree; use left env (same live set).
    return LR(
      ctx: LCtx(linearNames: base.linearNames, tenv: base.tenv, env: left, borrows: base.borrows),
      diags: diags,
    )
  } else {
    let d1 = reportBranchMismatch(
      left: left,
      right: right,
      span: span,
      diags: diags,
    )
    // Prefer intersection of live sets so subsequent analysis is conservative.
    return LR(
      ctx: LCtx(
        linearNames: base.linearNames,
        tenv: base.tenv,
        env: intersectLive(left: left, right: right),
        borrows: base.borrows,
      ),
      diags: d1,
    )
  }
}

function reportBranchMismatch(
  left: LEnv,
  right: LEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  // Branch join span is available for future multi-binding summaries.
  let d0 = if (span.start < 0) {
    produce diags
  } else {
    produce diags
  }
  let d1 = reportLiveOnlyIn(binds: left.binds, other: right, diags: d0)
  return reportLiveOnlyIn(binds: right.binds, other: left, diags: d1)
}

function reportLiveOnlyIn(
  binds: List<LBind>,
  other: LEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match binds {
    [] => diags,
    [b, ...rest] => if (b.live == Yes) {
      produce match lenvLiveSame(env: other, bind: b) {
        Yes => reportLiveOnlyIn(
          binds: rest,
          other: other,
          diags: diags,
        ),
        No => reportLiveOnlyIn(
          binds: rest,
          other: other,
          diags: list.append(
            item: diag.error(
              code: "E0419",
              span: b.span,
              message: "linear value `" + b.name
                + "` is not consumed on all control-flow paths",
            ),
            onto: diags,
          ),
        ),
      }
    } else {
      produce reportLiveOnlyIn(binds: rest, other: other, diags: diags)
    },
  }
}

/// Whether `bind` (the same binding, not merely the same name) is live in `env`.
function lenvLiveSame(env: LEnv, bind: LBind): Pred {
  return match lenvLookup(env: env, name: bind.name) {
    Some(LBind(name: _, span: span, live: Yes)) =>
      span.start == bind.span.start && span.end == bind.span.end ? Yes : No,
    _ => No,
  }
}

function liveBindsIn(binds: List<LBind>, other: LEnv): Pred {
  return match binds {
    [] => Yes,
    [b, ...rest] => if (b.live == Yes && lenvLiveSame(env: other, bind: b) == No) {
      produce No
    } else {
      produce liveBindsIn(binds: rest, other: other)
    },
  }
}

function intersectLive(left: LEnv, right: LEnv): LEnv {
  return LEnv(
    binds: intersectLiveGo(binds: left.binds, right: right, acc: []),
    reachable: Yes,
    exits: left.exits,
  )
}

function intersectLiveGo(binds: List<LBind>, right: LEnv, acc: List<LBind>): List<LBind> {
  return match binds {
    [] => acc,
    [b, ...rest] => match lenvLiveSame(env: right, bind: b) {
      Yes => if (b.live == Yes) {
        produce intersectLiveGo(
          binds: rest,
          right: right,
          acc: list.append(item: b, onto: acc),
        )
      } else {
        produce intersectLiveGo(binds: rest, right: right, acc: acc)
      },
      _ => intersectLiveGo(binds: rest, right: right, acc: acc),
    },
  }
}

function checkLinearMatchArms(
  arms: List<MatchArm>,
  scrutTy: Ty,
  span: Span,
  entry: LCtx,
  scrutinee: MatchBorrowSource,
  diags: List<Diagnostic>,
  armEnvs: List<LEnv>,
  discarded: Pred,
): LR {
  return match arms {
    [] => match armEnvs {
      [] => LR(ctx: entry, diags: diags),
      [first, ...rest] => foldArmEnvs(
        envs: rest,
        acc: first,
        span: span,
        base: entry,
        diags: diags,
      ),
    },
    [MatchArm(pattern: pat, guard: guard, body: body), ...prest] => {
          let rPat = bindPatternBorrows(
            pat: pat,
            owners: scrutinee.owners,
            source: scrutinee.value,
            before: scrutinee.before,
            scrutinee: entry.env,
            result: bindLinearPattern(
              pat: pat,
              ty: scrutTy,
              span: span,
              ctx: entry,
              diags: diags,
            ),
          )
          let rGuard = match guard {
            None => rPat,
            Some(g) => {
              let checked = checkLinearCondition(e: g, ctx: rPat.ctx, diags: rPat.diags)
              let sameLive = namesEqualSet(
                a: lenvLiveNames(env: rPat.ctx.env),
                b: lenvLiveNames(env: checked.ctx.env),
              )
              produce if (sameLive == Yes
                && rPat.ctx.env.reachable == checked.ctx.env.reachable) {
                produce checked
              } else {
                // A false guard falls through to later arms with the original
                // scrutinee. Consuming a linear in the guard would therefore
                // make that later arm a second use. Until guarded ownership
                // refinements exist, guards must leave ownership unchanged.
                produce LR(
                  ctx: rPat.ctx,
                  diags: list.append(
                    item: diag.error(
                      code: "E0421",
                      span: exprSpan(e: g),
                      message: "match guards cannot consume linear values (v1)",
                    ),
                    onto: checked.diags,
                  ),
                )
              }
            },
          }
          let rBody = match body {
            EBlock(items: items, span: armSpan) => closeLinearRegion(
              entry: rGuard.ctx.env,
              result: checkLinearBlock(
                items: items,
                ctx: rGuard.ctx,
                discardTail: discarded,
                diags: rGuard.diags,
              ),
              span: armSpan,
            ),
            EIf(cond: _, thenItems: _, elseItems: _, span: armSpan) => closeLinearRegion(
              entry: rGuard.ctx.env,
              result: checkLinearExprOpen(e: body, ctx: rGuard.ctx, discardTail: discarded, diags: rGuard.diags),
              span: armSpan,
            ),
            _ => checkLinearExprOpen(e: body, ctx: rGuard.ctx, discardTail: discarded, diags: rGuard.diags),
          }
          let dBody = if (discarded == Yes) {
            produce rejectArmLinearProduces(body: body, ctx: rGuard.ctx, diags: rejectDiscardedLinearResult(e: body, ctx: rGuard.ctx, diags: rBody.diags))
          } else { produce rBody.diags }
          // Pattern-bound linears must be consumed in the arm.
          let dArm = drainNewLive(
            entry: entry.env,
            exit: rBody.ctx.env,
            diags: dBody,
          )
          produce checkLinearMatchArms(scrutTy: scrutTy, span: span, entry: entry, scrutinee: scrutinee, diags: dArm, armEnvs: list.append(item: rBody.ctx.env, onto: armEnvs), arms: prest, discarded: discarded)
        },
  }
}

function foldArmEnvs(
  envs: List<LEnv>,
  acc: LEnv,
  span: Span,
  base: LCtx,
  diags: List<Diagnostic>,
): LR {
  return match envs {
    [] => LR(
      ctx: LCtx(linearNames: base.linearNames, tenv: base.tenv, env: restoreConsumed(entry: base.env, env: acc), borrows: base.borrows),
      diags: diags,
    ),
    [e, ...rest] => {
      let merged = mergeLinearBranches(
        left: acc,
        right: e,
        span: span,
        base: base,
        diags: diags,
      )
      produce foldArmEnvs(
        envs: rest,
        acc: merged.ctx.env,
        span: span,
        base: base,
        diags: merged.diags,
      )
    },
  }
}

/// Bind linear pattern variables; reject `_` discharge of linear payloads.
function bindLinearPattern(
  pat: Pattern,
  ty: Ty,
  span: Span,
  ctx: LCtx,
  diags: List<Diagnostic>,
): LR {
  return match pat {
    PResolvedCtor(resolved) => bindLinearPattern(pat: resolvedPatternSource(resolved: resolved), ty: ty, span: span, ctx: ctx, diags: diags),
    PAlias(pattern: pattern, name: name) => if (tyIsLinear(ty: ty, names: ctx.linearNames) == Yes) {
      produce LR(ctx: ctx, diags: list.append(item: diag.error(code: "E0418", span: span, message: "whole-value alias `" + name + "` of a linear value is unsupported; bind the owner once"), onto: diags))
    } else {
      let bound = bindLinearPattern(pat: PBind(name: name, linear: Unrestricted), ty: ty, span: span, ctx: ctx, diags: diags)
      produce bindLinearPattern(pat: pattern, ty: ty, span: span, ctx: bound.ctx, diags: bound.diags)
    },
    PWild => if (tyIsLinear(ty: ty, names: ctx.linearNames) == Yes) {
      produce LR(
        ctx: ctx,
        diags: list.append(
          item: diag.error(
            code: "E0419",
            span: span,
            message: "linear value cannot be discarded with `_`",
          ),
          onto: diags,
        ),
      )
    } else {
      produce LR(ctx: ctx, diags: diags)
    },
    PBind(name: name, linear: binderLin) => {
      let valLin = tyIsLinear(ty: ty, names: ctx.linearNames) == Yes
      let d1 = if (valLin && binderLin == Unrestricted) {
        produce list.append(
          item: diag.error(
            code: "E0418",
            span: span,
            message: "linear value must be bound with `=" + name + "`",
          ),
          onto: diags,
        )
      } else if (!valLin && binderLin == Linear) {
        produce list.append(
          item: diag.error(
            code: "E0418",
            span: span,
            message: "`=" + name + "` requires a linear type",
          ),
          onto: diags,
        )
      } else {
        produce diags
      }
      let d2 = rejectShadowLiveLinear(
        env: ctx.env,
        name: name,
        span: span,
        diags: d1,
      )
      let tenv1 = bindTy(tenv: ctx.tenv, name: name, ty: ty)
      let env1 = if (valLin) {
        produce lenvBind(env: ctx.env, name: name, span: span)
      } else {
        produce lenvForgetConsumed(env: ctx.env, name: name)
      }
      produce LR(
        ctx: LCtx(linearNames: ctx.linearNames, tenv: tenv1, env: env1, borrows: ctx.borrows),
        diags: d2,
      )
    },
    PLitInt(value: _) => LR(ctx: ctx, diags: diags),
    PLitStr(value: _) => LR(ctx: ctx, diags: diags),
    PLitBool(value: _) => LR(ctx: ctx, diags: diags),
    PLitVoid => LR(ctx: ctx, diags: diags),
    PCtor(name: cname, args: args) => bindLinearCtorArgs(
      cname: cname,
      args: args,
      ty: ty,
      span: span,
      ctx: ctx,
      diags: diags,
    ),
    PList(items: items, rest: rest) => if (tyIsLinear(
      ty: ty,
      names: ctx.linearNames,
    ) == Yes) {
      produce LR(
        ctx: ctx,
        diags: list.append(
          item: diag.error(
            code: "E0421",
            span: span,
            message: "linear values in `List` patterns are not supported (v1)",
          ),
          onto: diags,
        ),
      )
    } else {
      let itemTy = match ty {
        TList(item: t) => t,
        _ => THole,
      }
      let r0 = bindLinearPatList(pats: items, ty: itemTy, span: span, ctx: ctx, diags: diags)
      produce match rest {
        None => r0,
        Some(name) => {
          let tenv1 = bindTy(tenv: r0.ctx.tenv, name: name, ty: ty)
          produce LR(
            ctx: LCtx(linearNames: r0.ctx.linearNames, tenv: tenv1, env: r0.ctx.env, borrows: r0.ctx.borrows),
            diags: r0.diags,
          )
        },
      }
    },
  }
}

function bindLinearPatList(
  pats: List<Pattern>,
  ty: Ty,
  span: Span,
  ctx: LCtx,
  diags: List<Diagnostic>,
): LR {
  return match pats {
    [] => LR(ctx: ctx, diags: diags),
    [p, ...rest] => {
      let r0 = bindLinearPattern(pat: p, ty: ty, span: span, ctx: ctx, diags: diags)
      produce bindLinearPatList(
        pats: rest,
        ty: ty,
        span: span,
        ctx: r0.ctx,
        diags: r0.diags,
      )
    },
  }
}

function bindLinearCtorArgs(cname: String, args: List<LabeledValue<Pattern>>, ty: Ty, span: Span, ctx: LCtx, diags: List<Diagnostic>): LR {
  return match constructorPatternSignature(name: cname, ty: ty, tenv: ctx.tenv) {
    Err(error) => LR(ctx: ctx, diags: list.append(item: diag.error(code: "E0401", span: span, message: error.message), onto: diags)),
    Ok(constructor) => match resolveConstructorPatternArguments(constructor: constructor, arguments: args) {
      Err(error) => LR(ctx: ctx, diags: list.append(item: diag.error(code: "E0401", span: span, message: error.message), onto: diags)),
      Ok(PResolvedCtor(resolved)) => {
        let fields = ast.resolvedConstructorFields(resolved: resolved)
        let checked = checkOmittedLinearPatternFields(parameters: constructor.value, fields: fields, index: 0, span: span, ctx: ctx, diags: diags)
        produce bindLinearConstructorPatternFields(fields: fields, parameters: constructor.value, span: span, ctx: ctx, diags: checked)
      },
      Ok(_) => panic("constructor-pattern resolver must return a resolved constructor pattern"),
    },
  }
}








/// Drain linear bindings introduced in an arm (present live at exit, not at entry).
function drainNewLive(entry: LEnv, exit: LEnv, diags: List<Diagnostic>): List<Diagnostic> {
  return drainNewLiveGo(binds: exit.binds, entry: entry, diags: diags)
}

function drainNewLiveGo(
  binds: List<LBind>,
  entry: LEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match binds {
    [] => diags,
    [b, ...rest] => if (b.live == Yes) {
      produce match lenvLookup(env: entry, name: b.name) {
        Some(LBind(name: _, span: _, live: Yes)) => drainNewLiveGo(
          binds: rest,
          entry: entry,
          diags: diags,
        ),
        _ => drainNewLiveGo(
          binds: rest,
          entry: entry,
          diags: list.append(
            item: diag.error(
              code: "E0419",
              span: b.span,
              message: "linear value `" + b.name + "` is not consumed",
            ),
            onto: diags,
          ),
        ),
      }
    } else {
      produce drainNewLiveGo(binds: rest, entry: entry, diags: diags)
    },
  }
}


function recordFieldNames(fields: List<NamedValue<Ty>>): List<String> {
  return list.map(over: fields, transform: (field: NamedValue<Ty>) => field.name)
}
function recordFieldTypes(fields: List<NamedValue<Ty>>): List<Ty> {
  return list.map(over: fields, transform: (field: NamedValue<Ty>) => field.value)
}
function parameterTypes(params: List<LabeledValue<Ty>>): List<Ty> {
  return list.map(over: params, transform: (param: LabeledValue<Ty>) => param.value)
}
function repeatNamedFields(names: List<String>, typeName: String): List<NamedValue<Ty>> {
  return list.map(over: names, transform: (name: String) => NamedValue(name: name, value: TNamed(typeName)))
}




















function substituteParams(params: List<LabeledValue<Ty>>, bindings: List<GenericBinding>): List<LabeledValue<Ty>> {
  return list.map(over: params, transform: (param: LabeledValue<Ty>) => LabeledValue(label: param.label, value: substituteType(ty: param.value, bindings: bindings)))
}





function argumentValues(args: List<LabeledValue<Expr>>): List<Expr> {
  return list.map(over: args, transform: (argument: LabeledValue<Expr>) => argument.value)
}
function parameterHasLabel(params: List<LabeledValue<Ty>>, label: String): Pred {
  return match params { [] => No, [parameter, ...rest] => parameter.label == Some(label) ? Yes : parameterHasLabel(params: rest, label: label) }
}
function advanceCallIndex(index: Int): Int {
  return match index + 1 { Ok(next) => next, Err(_) => panic("call argument index overflow") }
}

function lowerCodegenMatchArms(arms: List<MatchArm>, scrut: Expr, scrutTy: Ty, tenv: TypeEnv): List<MatchArm> {
  return match arms {
    [] => [],
    [arm, ...rest] => {
      let armTenv = matchArmTypeEnv(scrut: scrut, pat: arm.pattern, scrutTy: scrutTy, tenv: tenv)
      produce list.prepend(item: MatchArm(pattern: lowerCodegenPattern(pat: arm.pattern, ty: scrutTy, tenv: tenv), guard: match arm.guard { None => None, Some(value) => Some(lowerCodegenExpr(e: value, tenv: armTenv)) }, body: lowerCodegenExpr(e: arm.body, tenv: match arm.guard { None => armTenv, Some(condition) => refineCondition(e: condition, truthy: Yes, tenv: armTenv) })), onto: lowerCodegenMatchArms(arms: rest, scrut: scrut, scrutTy: scrutTy, tenv: tenv))
    },
  }
}
function armBodies(arms: List<MatchArm>): List<Expr> {
  return list.map(over: arms, transform: (arm: MatchArm) => arm.body)
}
function armGuards(arms: List<MatchArm>): List<Option<Expr>> {
  return list.map(over: arms, transform: (arm: MatchArm) => arm.guard)
}
function armPatterns(arms: List<MatchArm>): List<Pattern> {
  return list.map(over: arms, transform: (arm: MatchArm) => arm.pattern)
}

function recordValues(fields: List<NamedValue<Expr>>): List<Expr> {
  return list.map(over: fields, transform: (field: NamedValue<Expr>) => field.value)
}
function dictionaryKeys(entries: List<DictionaryEntry>): List<Expr> {
  return list.map(over: entries, transform: (entry: DictionaryEntry) => entry.key)
}
function dictionaryValues(entries: List<DictionaryEntry>): List<Expr> {
  return list.map(over: entries, transform: (entry: DictionaryEntry) => entry.value)
}
function templateValues(interpolations: List<TemplateInterpolation>): List<Expr> {
  return list.map(over: interpolations, transform: (interpolation: TemplateInterpolation) => interpolation.value)
}

function patternArgumentValues(arguments: List<LabeledValue<Pattern>>): List<Pattern> {
  return list.map(over: arguments, transform: (argument: LabeledValue<Pattern>) => argument.value)
}

type PatternArgumentsError = PatternArgumentsError(message: String)

/// Resolve source labels through one canonical declaration signature. Pure
/// omitted fields remain absent indexed entries; positional payloads are required.
export function resolveConstructorPatternArguments<T>(constructor: NamedValue<List<LabeledValue<T>>>, arguments: List<LabeledValue<Pattern>>): Result<Pattern, PatternArgumentsError> {
  let reserved = try reserveExplicitPatternFields(constructor: constructor, arguments: arguments, reserved: [])
  let fields = try assignConstructorPatternFields(constructor: constructor, arguments: arguments, occupied: reserved, fields: [])
  try requirePositionalPatternFields(parameters: constructor.value, fields: fields, index: 0, constructorName: constructor.name)
  let ordered = list.sort(over: fields, by: (left: ConstructorPatternField, right: ConstructorPatternField) => left.index < right.index ? Less : (left.index == right.index ? Equal : Greater))
  return match ast.resolveConstructorPattern(constructor: constructor, fields: ordered) {
    Err(error) => Err(PatternArgumentsError(message: error.message)),
    Ok(pattern) => Ok(pattern),
  }
}
function declaredPatternLabel<T>(parameters: List<LabeledValue<T>>, label: String, index: Int): Option<Int> {
  return match parameters {
    [] => None,
    [parameter, ...rest] => parameter.label == Some(label) ? Some(index) : declaredPatternLabel(parameters: rest, label: label, index: advanceCallIndex(index: index)),
  }
}
function reserveExplicitPatternFields<T>(constructor: NamedValue<List<LabeledValue<T>>>, arguments: List<LabeledValue<Pattern>>, reserved: List<Int>): Result<List<Int>, PatternArgumentsError> {
  return match arguments {
    [] => Ok(reserved),
    [argument, ...rest] => match argument.label {
      None => reserveExplicitPatternFields(constructor: constructor, arguments: rest, reserved: reserved),
      Some(label) => match declaredPatternLabel(parameters: constructor.value, label: label, index: 0) {
        None => Err(PatternArgumentsError(message: "constructor `" + constructor.name + "` has no pattern field `" + label + "`")),
        Some(index) => if (callArgIndexUsed(used: reserved, index: index) == Yes) {
          produce Err(PatternArgumentsError(message: "duplicate constructor pattern field `" + label + "`"))
        } else { produce reserveExplicitPatternFields(constructor: constructor, arguments: rest, reserved: list.prepend(item: index, onto: reserved)) },
      },
    },
  }
}
function availablePatternField<T>(parameters: List<LabeledValue<T>>, occupied: List<Int>, index: Int): Option<Int> {
  return match parameters {
    [] => None,
    [_, ...rest] => callArgIndexUsed(used: occupied, index: index) == No ? Some(index) : availablePatternField(parameters: rest, occupied: occupied, index: advanceCallIndex(index: index)),
  }
}
function assignConstructorPatternFields<T>(constructor: NamedValue<List<LabeledValue<T>>>, arguments: List<LabeledValue<Pattern>>, occupied: List<Int>, fields: List<ConstructorPatternField>): Result<List<ConstructorPatternField>, PatternArgumentsError> {
  return match arguments {
    [] => Ok(fields),
    [argument, ...rest] => {
      let selected = match argument.label {
        Some(label) => declaredPatternLabel(parameters: constructor.value, label: label, index: 0),
        None => availablePatternField(parameters: constructor.value, occupied: occupied, index: 0),
      }
      produce match selected {
        None => Err(PatternArgumentsError(message: "too many arguments in constructor pattern `" + constructor.name + "`")),
        Some(index) => assignConstructorPatternFields(constructor: constructor, arguments: rest, occupied: list.prepend(item: index, onto: occupied), fields: list.prepend(item: ConstructorPatternField(index: index, pattern: argument.value), onto: fields)),
      }
    },
  }
}
function patternFieldPresent(fields: List<ConstructorPatternField>, index: Int): Pred {
  return match fields { [] => No, [field, ...rest] => field.index == index ? Yes : patternFieldPresent(fields: rest, index: index) }
}
function requirePositionalPatternFields<T>(parameters: List<LabeledValue<T>>, fields: List<ConstructorPatternField>, index: Int, constructorName: String): Result<void, PatternArgumentsError> {
  return match parameters {
    [] => Ok(void),
    [parameter, ...rest] => if (parameter.label == None && patternFieldPresent(fields: fields, index: index) == No) {
      produce Err(PatternArgumentsError(message: "constructor pattern `" + constructorName + "` is missing its positional payload"))
    } else { produce requirePositionalPatternFields(parameters: rest, fields: fields, index: advanceCallIndex(index: index), constructorName: constructorName) },
  }
}
function constructorPatternSignature(name: String, ty: Ty, tenv: TypeEnv): Result<NamedValue<List<LabeledValue<Ty>>>, PatternArgumentsError> {
  let parameters = if (name == "Some") {
    produce match ty { TOption(item: item) => Ok([LabeledValue(label: None, value: item)]), _ => Err(PatternArgumentsError(message: "Some requires an Option scrutinee")) }
  } else if (name == "None") {
    produce match ty { TOption(item: _) => Ok([]), _ => Err(PatternArgumentsError(message: "None requires an Option scrutinee")) }
  } else if (name == "Ok") {
    produce match ty { TResult(ok: ok, err: _) => Ok([LabeledValue(label: None, value: ok)]), _ => Err(PatternArgumentsError(message: "Ok requires a Result scrutinee")) }
  } else if (name == "Err") {
    produce match ty { TResult(ok: _, err: err) => Ok([LabeledValue(label: None, value: err)]), _ => Err(PatternArgumentsError(message: "Err requires a Result scrutinee")) }
  } else {
    produce match constructorFamilyType(name: name, ty: ty, tenv: tenv) {
      None => Err(PatternArgumentsError(message: "cannot resolve constructor pattern `" + name + "` for `" + typeDisplay(t: ty) + "`")),
      Some(parent) => match lookupConstructorForType(name: name, ty: parent, binds: typeBindsForName(tenv: tenv, name: name)) {
        TFun(params: params, ret: ret) => Ok(specializeConstructorParameters(parameters: params, nominal: ret, actual: parent)),
        THole => Err(PatternArgumentsError(message: "cannot resolve constructor pattern `" + name + "` for `" + typeDisplay(t: ty) + "`")),
        _ => Ok([]),
      },
    }
  }
  return match parameters { Err(error) => Err(error), Ok(values) => Ok(NamedValue(name: name, value: values)) }
}
function constructorPatternParameter(parameters: List<LabeledValue<Ty>>, index: Int): Ty {
  return match parameters {
    [] => panic("validated constructor pattern index is absent from canonical declaration"),
    [parameter, ...rest] => index == 0 ? parameter.value : constructorPatternParameter(parameters: rest, index: match index - 1 { Ok(next) => next, Err(_) => panic("constructor pattern index underflow") }),
  }
}
function constructorPatternLabel(parameters: List<Option<String>>, index: Int): Option<String> {
  return match parameters {
    [] => panic("validated constructor pattern index is absent from stored layout"),
    [label, ...rest] => index == 0 ? label : constructorPatternLabel(parameters: rest, index: match index - 1 { Ok(next) => next, Err(_) => panic("constructor pattern index underflow") }),
  }
}
function resolvedPatternSource(resolved: ResolvedConstructorPattern): Pattern {
  let layout = ast.resolvedConstructorLayout(resolved: resolved)
  return PCtor(name: layout.name, args: list.map(over: ast.resolvedConstructorFields(resolved: resolved), transform: (field: ConstructorPatternField) => LabeledValue(label: constructorPatternLabel(parameters: layout.value, index: field.index), value: field.pattern)))
}

let builtinConstructorTypes: List<NamedValue<Ty>> = [
  NamedValue(name: "None", value: TOption(item: THole)),
  NamedValue(name: "Some", value: TFun(params: [LabeledValue(label: None, value: TVar("'Value"))], ret: TOption(item: TVar("'Value")))),
  NamedValue(name: "Ok", value: TFun(params: [LabeledValue(label: None, value: TVar("'Value"))], ret: TResult(ok: TVar("'Value"), err: THole))),
  NamedValue(name: "Err", value: TFun(params: [LabeledValue(label: None, value: TVar("'Error"))], ret: TResult(ok: THole, err: TVar("'Error")))),
  NamedValue(name: "Less", value: TNamed("uno:core::Ordering")), NamedValue(name: "Equal", value: TNamed("uno:core::Ordering")), NamedValue(name: "Greater", value: TNamed("uno:core::Ordering")),
  NamedValue(name: "Keep", value: TNamed("uno:core::Filter")), NamedValue(name: "Drop", value: TNamed("uno:core::Filter")),
  NamedValue(name: "Written", value: TNamed("posix:io::Written")),
  NamedValue(name: "Overflow", value: TNamed("uno:core::ArithError")), NamedValue(name: "DivisionByZero", value: TNamed("uno:core::ArithError")),
]

function checkConstructorPatternArguments(name: String, arguments: List<LabeledValue<Pattern>>, ty: Ty, tenv: TypeEnv, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match constructorPatternSignature(name: name, ty: ty, tenv: tenv) {
    Err(error) => list.append(item: diag.error(code: "E0401", span: span, message: error.message), onto: diags),
    Ok(constructor) => match resolveConstructorPatternArguments(constructor: constructor, arguments: arguments) {
      Err(error) => list.append(item: diag.error(code: "E0401", span: span, message: error.message), onto: diags),
      Ok(PResolvedCtor(resolved)) => checkConstructorPatternFields(fields: ast.resolvedConstructorFields(resolved: resolved), parameters: constructor.value, tenv: tenv, span: span, diags: diags),
      Ok(_) => panic("constructor-pattern resolver must return a resolved constructor pattern"),
    },
  }
}
function checkConstructorPatternFields(fields: List<ConstructorPatternField>, parameters: List<LabeledValue<Ty>>, tenv: TypeEnv, span: Span, diags: List<Diagnostic>): List<Diagnostic> {
  return match fields {
    [] => diags,
    [field, ...rest] => checkConstructorPatternFields(fields: rest, parameters: parameters, tenv: tenv, span: span, diags: checkPatternAgainstType(pat: field.pattern, ty: constructorPatternParameter(parameters: parameters, index: field.index), tenv: tenv, span: span, diags: diags)),
  }
}
function bindConstructorPatternFields(fields: List<ConstructorPatternField>, parameters: List<LabeledValue<Ty>>, tenv: TypeEnv): TypeEnv {
  return list.fold(over: fields, from: tenv, with: (environment: TypeEnv, field: ConstructorPatternField) => bindPatternTy(pat: field.pattern, ty: constructorPatternParameter(parameters: parameters, index: field.index), tenv: environment))
}
function checkOmittedLinearPatternFields(parameters: List<LabeledValue<Ty>>, fields: List<ConstructorPatternField>, index: Int, span: Span, ctx: LCtx, diags: List<Diagnostic>): List<Diagnostic> {
  return match parameters {
    [] => diags,
    [parameter, ...rest] => {
      let checked = if (tyIsLinear(ty: parameter.value, names: ctx.linearNames) == Yes && patternFieldPresent(fields: fields, index: index) == No) {
        produce list.append(item: diag.error(code: "E0419", span: span, message: "linear constructor field at index " + util.intToString(n: index) + " cannot be omitted"), onto: diags)
      } else { produce diags }
      produce checkOmittedLinearPatternFields(parameters: rest, fields: fields, index: advanceCallIndex(index: index), span: span, ctx: ctx, diags: checked)
    },
  }
}
function bindLinearConstructorPatternFields(fields: List<ConstructorPatternField>, parameters: List<LabeledValue<Ty>>, span: Span, ctx: LCtx, diags: List<Diagnostic>): LR {
  return match fields {
    [] => LR(ctx: ctx, diags: diags),
    [field, ...rest] => {
      let bound = bindLinearPattern(pat: field.pattern, ty: constructorPatternParameter(parameters: parameters, index: field.index), span: span, ctx: ctx, diags: diags)
      produce bindLinearConstructorPatternFields(fields: rest, parameters: parameters, span: span, ctx: bound.ctx, diags: bound.diags)
    },
  }
}
function lowerCodegenPattern(pat: Pattern, ty: Ty, tenv: TypeEnv): Pattern {
  return match resolvePattern(pat: pat, ty: ty, tenv: tenv) { Err(error) => panic("checked pattern could not be lowered: " + error.message), Ok(pattern) => pattern }
}


function resolvePattern(pat: Pattern, ty: Ty, tenv: TypeEnv): Result<Pattern, PatternArgumentsError> {
  return match pat {
    PCtor(name: name, args: args) => {
      let constructor = try constructorPatternSignature(name: name, ty: ty, tenv: tenv)
      let resolved = try resolveConstructorPatternArguments(constructor: constructor, arguments: args)
      produce match resolved {
        PResolvedCtor(owner) => resolveConstructorPatternChildren(constructor: constructor, resolved: owner, tenv: tenv),
        _ => panic("constructor-pattern resolver returned an unresolved pattern"),
      }
    },
    PResolvedCtor(resolved) => {
      let layout = ast.resolvedConstructorLayout(resolved: resolved)
      let constructor = try constructorPatternSignature(name: layout.name, ty: ty, tenv: tenv)
      let labels = list.map(over: constructor.value, transform: (parameter: LabeledValue<Ty>) => parameter.label)
      if (labels != layout.value) { produce Err(PatternArgumentsError(message: "resolved constructor pattern layout differs from canonical declaration `" + layout.name + "`")) } else { produce resolveConstructorPatternChildren(constructor: constructor, resolved: resolved, tenv: tenv) }
    },
    PAlias(pattern: pattern, name: name) => match resolvePattern(pat: pattern, ty: ty, tenv: tenv) { Err(error) => Err(error), Ok(inner) => Ok(PAlias(pattern: inner, name: name)) },
    PList(items: items, rest: rest) => {
      let itemTy = match ty { TList(item: item) => item, _ => THole }
      produce match resolvePatternItems(items: items, ty: itemTy, tenv: tenv) { Err(error) => Err(error), Ok(values) => Ok(PList(items: values, rest: rest)) }
    },
    _ => Ok(pat),
  }
}
function resolveConstructorPatternChildren(constructor: NamedValue<List<LabeledValue<Ty>>>, resolved: ResolvedConstructorPattern, tenv: TypeEnv): Result<Pattern, PatternArgumentsError> {
  let fields = try resolveConstructorPatternChildrenFields(fields: ast.resolvedConstructorFields(resolved: resolved), parameters: constructor.value, tenv: tenv)
  return match ast.resolveConstructorPattern(constructor: constructor, fields: fields) { Err(error) => Err(PatternArgumentsError(message: error.message)), Ok(pattern) => Ok(pattern) }
}
function resolveConstructorPatternChildrenFields(fields: List<ConstructorPatternField>, parameters: List<LabeledValue<Ty>>, tenv: TypeEnv): Result<List<ConstructorPatternField>, PatternArgumentsError> {
  return match fields {
    [] => Ok([]),
    [field, ...rest] => {
      let pattern = try resolvePattern(pat: field.pattern, ty: constructorPatternParameter(parameters: parameters, index: field.index), tenv: tenv)
      let remaining = try resolveConstructorPatternChildrenFields(fields: rest, parameters: parameters, tenv: tenv)
      produce Ok(list.prepend(item: ConstructorPatternField(index: field.index, pattern: pattern), onto: remaining))
    },
  }
}
function resolvePatternItems(items: List<Pattern>, ty: Ty, tenv: TypeEnv): Result<List<Pattern>, PatternArgumentsError> {
  return match items {
    [] => Ok([]),
    [item, ...rest] => {
      let pattern = try resolvePattern(pat: item, ty: ty, tenv: tenv)
      let remaining = try resolvePatternItems(items: rest, ty: ty, tenv: tenv)
      produce Ok(list.prepend(item: pattern, onto: remaining))
    },
  }
}
function resolveMatchPatterns(arms: List<MatchArm>, ty: Ty, tenv: TypeEnv): Result<List<MatchArm>, PatternArgumentsError> {
  return match arms {
    [] => Ok([]),
    [arm, ...rest] => {
      let pattern = try resolvePattern(pat: arm.pattern, ty: ty, tenv: tenv)
      let remaining = try resolveMatchPatterns(arms: rest, ty: ty, tenv: tenv)
      produce Ok(list.prepend(item: MatchArm(pattern: pattern, guard: arm.guard, body: arm.body), onto: remaining))
    },
  }
}
function resolvedConstructorFieldsCover(earlier: List<ConstructorPatternField>, later: List<ConstructorPatternField>): Pred {
  return match earlier {
    [] => Yes,
    [field, ...rest] => {
      let covered = match findResolvedPatternField(fields: later, index: field.index) {
        None => isCatchAll(pat: field.pattern),
        Some(pattern) => patternCovers(earlier: field.pattern, later: pattern),
      }
      produce covered == Yes ? resolvedConstructorFieldsCover(earlier: rest, later: later) : No
    },
  }
}
function findResolvedPatternField(fields: List<ConstructorPatternField>, index: Int): Option<Pattern> {
  return match fields { [] => None, [field, ...rest] => field.index == index ? Some(field.pattern) : findResolvedPatternField(fields: rest, index: index) }
}
function sourceConstructorArgumentsCover(earlier: List<LabeledValue<Pattern>>, later: List<LabeledValue<Pattern>>): Pred {
  return match earlier {
    [] => match later { [] => Yes, _ => No },
    [a, ...arest] => match later {
      [b, ...brest] => a.label == b.label && patternCovers(earlier: a.value, later: b.value) == Yes ? sourceConstructorArgumentsCover(earlier: arest, later: brest) : No,
      _ => No,
    },
  }
}
function sourceConstructorArgumentsRebuiltBy(patterns: List<LabeledValue<Pattern>>, arguments: List<LabeledValue<Expr>>): Pred {
  return match patterns {
    [] => match arguments { [] => Yes, _ => No },
    [pattern, ...rest] => match arguments {
      [argument, ...remaining] => pattern.label == argument.label && patternRebuiltBy(pat: pattern.value, body: argument.value) == Yes ? sourceConstructorArgumentsRebuiltBy(patterns: rest, arguments: remaining) : No,
      _ => No,
    },
  }
}
function resolvedConstructorRebuiltBy(resolved: ResolvedConstructorPattern, body: Expr): Pred {
  let layout = ast.resolvedConstructorLayout(resolved: resolved)
  let fields = ast.resolvedConstructorFields(resolved: resolved)
  let arity = match list.length(of: layout.value) { Ok(value) => value, Err(_) => panic("constructor layout length overflow") }
  let selected = match list.length(of: fields) { Ok(value) => value, Err(_) => panic("constructor pattern field count overflow") }
  if (selected != arity) { return No }
  return match body {
    EVar(name: name, span: _) => arity == 0 && name == layout.name ? Yes : No,
    ECall(callee: EVar(name: name, span: _), args: args, span: _) => if (name == layout.name) {
      let count = match list.length(of: args) { Ok(value) => value, Err(_) => panic("constructor reconstruction argument count overflow") }
      produce count == arity ? resolvedConstructorFieldsRebuiltBy(fields: fields, labels: layout.value, arguments: args, used: []) : No
    } else { produce No },
    _ => No,
  }
}
function resolvedConstructorFieldsRebuiltBy(fields: List<ConstructorPatternField>, labels: List<Option<String>>, arguments: List<LabeledValue<Expr>>, used: List<Int>): Pred {
  return match fields {
    [] => Yes,
    [field, ...rest] => match findCallArg(expected: constructorPatternLabel(parameters: labels, index: field.index), vals: arguments, used: used, index: 0) {
      None => No,
      Some(found) => patternRebuiltBy(pat: field.pattern, body: found.value) == Yes ? resolvedConstructorFieldsRebuiltBy(fields: rest, labels: labels, arguments: arguments, used: list.prepend(item: found.index, onto: used)) : No,
    },
  }
}

function patternForMatching(pat: Pattern): Pattern {
  return match pat {
    PAlias(pattern: pattern, name: _) => patternForMatching(pat: pattern),
    PResolvedCtor(resolved) => resolvedPatternSource(resolved: resolved),
    _ => pat,
  }
}

function namespaceIdentifier(value: String): Pred {
  let lexed = lexer.lex(source: value)
  return match lexed.diagnostics {
    [] => match lexed.tokens {
      [Token(kind: TkLower(name), span: _), Token(kind: TkEof, span: _)]
      | [Token(kind: TkUpper(name), span: _), Token(kind: TkEof, span: _)] => name == value && value != "_" ? Yes : No,
      _ => No,
    },
    _ => No,
  }
}
function checkImportNamespaceAliases(imports: List<Import>, diags: List<Diagnostic>): List<Diagnostic> {
  return match imports {
    [] => diags,
    [item, ...rest] => {
      let checked = match item {
        ImpPlain(path: path, span: span) => {
          let alias = moduleAliasFromPath(path: path)
          produce namespaceIdentifier(value: alias) == Yes ? diags : list.append(item: diag.errorHint(code: "E0502", span: span, message: "implicit namespace `" + alias + "` is not a source identifier", hint: "give this import an explicit valid `as alias`"), onto: diags)
        },
        ImpAlias(path: _, name: name, span: span) => namespaceIdentifier(value: name) == Yes ? diags : list.append(item: diag.error(code: "E0502", span: span, message: "import alias `" + name + "` is not a source identifier"), onto: diags),
        ImpNamed(path: _, items: _, span: _) => diags,
      }
      produce checkImportNamespaceAliases(imports: rest, diags: checked)
    },
  }
}

function constructorFamilyType(name: String, ty: Ty, tenv: TypeEnv): Option<Ty> {
  return match ty {
    TNamed(typeName) => match lookupTy(tenv: tenv, name: typeSubsetName(typeName: typeName)) {
      TRecord(fields: fields) => subsetConstructorParent(name: name, fields: fields),
      _ => Some(ty),
    },
    TApplied(name: typeName, args: arguments) => match lookupTy(tenv: tenv, name: typeSubsetName(typeName: typeName)) {
      TRecord(fields: fields) => match subsetConstructorParent(name: name, fields: fields) { Some(TNamed(parent)) => Some(TApplied(name: parent, args: arguments)), Some(parent) => Some(parent), None => None },
      _ => Some(ty),
    },
    _ => Some(ty),
  }
}
function subsetConstructorParent(name: String, fields: List<NamedValue<Ty>>): Option<Ty> {
  return match fields { [] => None, [field, ...rest] => field.name == name ? Some(field.value) : subsetConstructorParent(name: name, fields: rest) }
}

function moduleMemberType(path: String, member: String, tenv: TypeEnv): Option<Ty> {
  return moduleMemberTypeInBinds(path: path, member: member, binds: tenv.moduleBinds, tenv: tenv)
}

function moduleMemberTypeInBinds(path: String, member: String, binds: List<TypeBind>, tenv: TypeEnv): Option<Ty> {
  return match binds {
    [] => None,
    [binding, ...rest] => match bindingStateType(state: binding.state) {
      TModule(path: origin) => if (origin == path) {
        let key = importedFunctionKey(moduleAlias: binding.name, name: member)
        let bucket = typeBindsForName(tenv: tenv, name: key)
        produce match findMemberTyInBucket(binds: bucket, name: key) {
          None => moduleMemberTypeInBinds(path: path, member: member, binds: rest, tenv: tenv),
          Some(found) => Some(found),
        }
      } else {
        produce moduleMemberTypeInBinds(path: path, member: member, binds: rest, tenv: tenv)
      },
      _ => moduleMemberTypeInBinds(path: path, member: member, binds: rest, tenv: tenv),
    },
  }
}

function findMemberTyInBucket(binds: List<TypeBind>, name: String): Option<Ty> {
  return match binds {
    [] => None,
    [binding, ...rest] => if (binding.name == name) {
      produce match bindingStateType(state: binding.state) {
        TFun(params: params, ret: ret) => Some(lookupOldestFunctionTyBinds(
          binds: rest,
          name: name,
          found: TFun(params: params, ret: ret),
        )),
        value => Some(value),
      }
    } else {
      produce findMemberTyInBucket(binds: rest, name: name)
    },
  }
}

function moduleMemberOwner(path: String, member: String, tenv: TypeEnv): Option<String> {
  return moduleMemberOwnerInBinds(path: path, member: member, binds: tenv.moduleBinds, tenv: tenv)
}
function moduleMemberOwnerInBinds(path: String, member: String, binds: List<TypeBind>, tenv: TypeEnv): Option<String> {
  return match binds {
    [] => None,
    [binding, ...rest] => match bindingStateType(state: binding.state) {
      TModule(path: origin) => if (origin == path) {
        let key = importedFunctionKey(moduleAlias: binding.name, name: member)
        produce if (hasTyBinding(tenv: tenv, name: key) == Yes) {
          produce Some(binding.name)
        } else { produce moduleMemberOwnerInBinds(path: path, member: member, binds: rest, tenv: tenv) }
      } else { produce moduleMemberOwnerInBinds(path: path, member: member, binds: rest, tenv: tenv) },
      _ => moduleMemberOwnerInBinds(path: path, member: member, binds: rest, tenv: tenv),
    },
  }
}
