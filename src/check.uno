// Self-hosted name resolution and bidirectional structural type checking.

import "uno:list"
import "uno:string"
import { Less, Equal, Greater } from "uno:core"
import "file:./util.uno" as util
import { type Pred, Yes, No } from "file:./util.uno"
import "file:./diag.uno" as diag
import { type Span, type Diagnostic } from "file:./diag.uno"
import "file:./ast.uno" as ast
import {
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
  /// Canonical resolved module path. Unlike a source alias this is stable when
  /// one file is imported both qualified and through named imports.
  moduleIdentity: String,
  name: String,
  generics: List<String>,
  params: List<Param>,
  ret: TypeExpr,
  isConstructor: Bool,
  isValue: Bool,
  privateFields: List<String>,
)

/// Exported ADT subset metadata needed for cross-module coercion and linear
/// constructor payload checking.
export type ImportedSubset = ImportedSubset(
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
  linear: Bool,
  carrier: Option<String>,
  span: Span,
)

/// Nominal ownership is derived once from constructor exports. Keeping this
/// compact index separate from the complete function protocol avoids scanning
/// every imported function for every nested type expression.
type ImportedOwnedType = ImportedOwnedType(moduleIdentity: String, name: String)

/// Environment of bound names (functions, lets, params, ctors, modules).
type Env = Env(names: List<String>, typeNames: List<String>)

/// Lightweight types for selfhost check (host remains full oracle).
type Ty =
  | TInt
  | TBool
  | TStr
  | TFloat
  | TUnit
  | THole
  | TModule(path: String)
  | TNamed(String)
  /// A declared generic parameter. Unlike THole this preserves equality
  /// between repeated occurrences such as `(T, T) => T`.
  | TVar(String)
  /// User-defined nominal applications retain their arguments. Erasing
  /// `Step<Workspace>` to `Step` made unrelated constructor patterns appear
  /// compatible and deferred a type error to a runtime match panic.
  | TApplied(name: String, args: List<Ty>)
  | TOption(item: Ty)
  | TResult(ok: Ty, err: Ty)
  | TAsyncResult(ok: Ty, err: Ty)
  | TList(item: Ty)
  | TRecord(names: List<String>, fields: List<Ty>)
  | TFun(labels: List<String>, params: List<Ty>, ret: Ty)

type Known =
  | KUnknown
  | KBool(value: Bool)
  | KInt(value: Int)
  | KFloatZero
  | KNotInts(values: List<Int>)
  | KStr(value: String)
  | KTag(name: String)
  | KRecord(names: List<String>, values: List<Known>)

type TypeBind = TypeBind(
  name: String,
  ty: Ty,
  known: Known,
  undeterminedParam: Bool,
)

/// Type lookup dominates checker time in declaration-heavy modules. Keep each
/// binding in exactly one name-derived bucket so lookup does not scan every
/// declaration in the module. Bucketing, insertion, and lookup are private and
/// share `typeBindBucket`, so a binding cannot be inserted into one partition
/// and queried from another.
type TypeBindBucket =
  | SymbolTypeBinds
  | AToITypeBinds
  | JToRTypeBinds
  | SToZTypeBinds

type TypeEnv = TypeEnv(
  symbolBinds: List<TypeBind>,
  aToIBinds: List<TypeBind>,
  jToRBinds: List<TypeBind>,
  sToZBinds: List<TypeBind>,
  shadowsInt: Bool,
  hasOperators: Bool,
)

/// One declaration-lowering job owns its declaration and borrows the immutable
/// module environment. The native finite-batch runtime joins every worker
/// before either value can leave scope.
type CodegenLowerJob = CodegenLowerJob(decl: Decl, tenv: TypeEnv)

extern "rt:compiler/module_check" {
  function availableProcessors as codegenAvailableProcessors(unused: Int): Result<Int, Int>
  function run as runCodegenLowerBatch(
    jobs: List<CodegenLowerJob>,
    operation: (CodegenLowerJob) => Decl,
    lanes: Int,
  ): Result<List<Decl>, Int>
}

/// Compiler-private lookup over the immutable prepend lists owned by TypeEnv.
/// The native implementation borrows both arguments and returns a retained
/// field value, matching an ordinary Uno projection without recursive ARC
/// traffic for every skipped binding.
extern "rt:compiler/type_env" {
  function lookupTy as lookupTyBindNative(
    binds: List<TypeBind>,
    name: String,
    fallback: Ty,
  ): Ty
  function lookupKnown as lookupKnownBindNative(
    binds: List<TypeBind>,
    name: String,
    fallback: Known,
  ): Known
  function lookupUndetermined as lookupUndeterminedBindNative(
    binds: List<TypeBind>,
    name: String,
    fallback: Bool,
  ): Bool
  function has as hasTyBindingNative(
    binds: List<TypeBind>,
    name: String,
  ): Bool
}

export function checkModule(module: Module): CheckResult {
  return checkModuleWithImports(
    module: module,
    functions: [],
    linearTypeNames: [],
    subsets: [],
    externTypes: [],
  )
}

/// `linearTypeNames` are exported linear type names resolved from the module
/// graph (R-LINEAR cross-module). Empty for single-file check.
export function checkModuleWithImports(
  module: Module,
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
  let env0 = preludeEnv(env: Env(names: [], typeNames: []))
  // E0502: import paths must use a supported scheme.
  let schemeDiags = checkImportSchemes(imports: checkedModule.imports, diags: [])
  // Host E0023 parity: named import items must be types/ctors (uppercase).
  let impDiags = checkNamedImports(imports: checkedModule.imports, diags: schemeDiags)
  let privateImportDiags = checkPrivateConstructorImports(
    imports: checkedModule.imports,
    functions: functions,
    diags: impDiags,
  )
  let env1 = bindImports(imports: checkedModule.imports, env: env0)
  let env2 = bindDecls(decls: checkedModule.decls, env: env1)
  let tenv1 = moduleTypeEnv(
    module: checkedModule,
    functions: functions,
    subsets: subsets,
    externTypes: externTypes,
  )
  let externDiags = checkExternImplementations(
    decls: checkedModule.decls,
    allDecls: checkedModule.decls,
    seen: [],
    diags: privateImportDiags,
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
    diags: callbackDiags,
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
    functions: functions,
    linearTypeNames: linearTypeNames,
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
            exported: false,
            carrier: foreignType.carrier,
            storage: false,
            view: false,
            mutableView: false,
            dynamic: false,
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
  return bindDeclTypes(
    decls: module.decls,
    tenv: bindImportedSubsets(
      subsets: subsets,
      tenv: bindImportedFunctions(
        functions: functions,
        externTypes: externTypes,
        tenv: bindImportTypes(
        imports: module.imports,
        tenv: preludeTypeEnv(
          tenv: TypeEnv(
            symbolBinds: [],
            aToIBinds: [],
            jToRBinds: [],
            sToZBinds: [],
            shadowsInt: false,
            hasOperators: false,
          ),
        ),
      ),
      ),
    ),
  )
}

function bindImportedSubsets(
  subsets: List<ImportedSubset>,
  tenv: TypeEnv,
): TypeEnv {
  return match subsets {
    [] => tenv,
    [subset, ...rest] => {
      let withMetadata = bindTy(
        tenv: tenv,
        name: typeSubsetName(typeName: subset.name),
        ty: TRecord(
          names: subset.constructors,
          fields: repeatNamedType(names: subset.constructors, typeName: subset.parent),
        ),
      )
      let withResidual = bindTy(
        tenv: withMetadata,
        name: residualSubsetKey(parent: subset.parent, constructors: subset.constructors),
        ty: TNamed(subset.name),
      )
      produce bindImportedSubsets(subsets: rest, tenv: withResidual)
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
        generics: _,
        params: params,
        ret: ret,
        body: body,
        exported: _,
        isAsync: _,
        span: _,
      ) => if (name == functionName) {
        let functionTenv = bindTy(
          tenv: bindParamTys(params: params, tenv: tenv),
          name: "__uno_enclosing_return_type",
          ty: teToTy(te: ret),
        )
        let paramType = inferredParamType(
          params: params,
          bindingName: bindingName,
          tenv: tenv,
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
      EMatch(scrut: scrut, pats: pats, guards: _, bodies: bodies, span: _) => if (
        exprsContainOffset(items: bodies, offset: offset) == Yes
      ) {
        produce inferredBindingTypeInMatch(
          pats: pats,
          bodies: bodies,
          bindingName: bindingName,
          offset: offset,
          scrutTy: synthExpr(e: scrut, tenv: tenv),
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
  pats: List<Pattern>,
  bodies: List<Expr>,
  bindingName: String,
  offset: Int,
  scrutTy: Ty,
  tenv: TypeEnv,
  found: Option<Ty>,
): Option<Ty> {
  return match pats {
    [] => found,
    [pat, ...patRest] => match bodies {
      [] => found,
      [body, ...bodyRest] => {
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
          produce inferredBindingTypeInMatch(
            pats: patRest,
            bodies: bodyRest,
            bindingName: bindingName,
            offset: offset,
            scrutTy: scrutTy,
            tenv: tenv,
            found: found,
          )
        }
      },
    },
  }
}

function patternBindsName(pat: Pattern, bindingName: String): Pred {
  return match pat {
    PBind(name: name, linear: _) => if (name == bindingName) { produce Yes } else { produce No },
    PCtor(name: _, args: args) => patternsBindName(
      pats: args,
      bindingName: bindingName,
    ),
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
      ECall(callee: callee, argLabels: _, argVals: args, span: _) => if (
        exprContainsOffset(e: callee, offset: offset) == Yes
      ) {
        produce Yes
      } else {
        produce exprsContainOffset(items: args, offset: offset)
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
      EMatch(scrut: scrut, pats: _, guards: guards, bodies: bodies, span: _) => if (
        exprContainsOffset(e: scrut, offset: offset) == Yes
          || optionExprsContainOffset(items: guards, offset: offset) == Yes
      ) {
        produce Yes
      } else {
        produce exprsContainOffset(items: bodies, offset: offset)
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
    TVar(name) => name,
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
    TRecord(names: names, fields: fields) => "{ " + typeDisplayFields(
      names: names,
      fields: fields,
      acc: "",
    ) + " }",
    TFun(labels: labels, params: params, ret: ret) => "(" + typeDisplayParams(
      labels: labels,
      params: params,
      acc: "",
    ) + ") => " + typeDisplay(t: ret),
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

function typeDisplayFields(
  names: List<String>,
  fields: List<Ty>,
  acc: String,
): String {
  return match names {
    [] => acc,
    [name, ...nameRest] => match fields {
      [] => acc,
      [field, ...fieldRest] => typeDisplayFields(
        names: nameRest,
        fields: fieldRest,
        acc: acc + if (acc == "") { produce "" } else { produce ", " }
          + name + ": " + typeDisplay(t: field),
      ),
    },
  }
}

function typeDisplayParams(
  labels: List<String>,
  params: List<Ty>,
  acc: String,
): String {
  return match params {
    [] => acc,
    [param, ...paramRest] => match labels {
      [] => typeDisplayParams(
        labels: [],
        params: paramRest,
        acc: acc + if (acc == "") { produce "" } else { produce ", " }
          + typeDisplay(t: param),
      ),
      [label, ...labelRest] => typeDisplayParams(
        labels: labelRest,
        params: paramRest,
        acc: acc + if (acc == "") { produce "" } else { produce ", " }
          + if (label == "") {
            produce typeDisplay(t: param)
          } else {
            produce label + ": " + typeDisplay(t: param)
          },
      ),
    },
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
        tenv: bindParamTys(params: params, tenv: tenv),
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
      produce Some(unaryProtocolKey(method: name, subject: subject))
    } else {
      produce None
    },
    [left, right] => if (isOperatorMethodName(name: name) == Yes) {
      produce if (eitherNominalOperatorType(left: left, right: right, tenv: tenv) == Yes) {
        produce Some(operatorTypeKey(method: name, left: left, right: right))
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
      let next = match item {
        ELet(name: name, linear: _, ty: ty, value: value, span: _) => match ty {
          Some(annotation) => bindTy(
            tenv: tenv,
            name: name,
            ty: teToTyInEnv(te: annotation, tenv: tenv),
          ),
          None => bindTy(tenv: tenv, name: name, ty: synthExpr(e: value, tenv: tenv)),
        },
        ELetPattern(pat: pat, value: value, span: _) => bindPatternTy(
          pat: pat,
          ty: synthExpr(e: value, tenv: tenv),
          tenv: tenv,
        ),
        _ => tenv,
      }
      produce list.prepend(
        item: lowerCodegenExpr(e: item, tenv: tenv),
        onto: lowerCodegenExprs(items: rest, tenv: next),
      )
    },
  }
}

function lowerCodegenExpr(e: Expr, tenv: TypeEnv): Expr {
  return match e {
    ETemplate(tag: tag, parts: parts, holes: holes, span: span) => ETemplate(
      tag: match tag {
        None => None,
        Some(value) => Some(lowerCodegenExpr(e: value, tenv: tenv)),
      },
      parts: parts,
      holes: match tag {
        None => lowerTemplateHoles(holes: holes, tenv: tenv),
        Some(_) => lowerCodegenExprs(items: holes, tenv: tenv),
      },
      span: span,
    ),
    ECall(callee: callee, argLabels: labels, argVals: vals, span: span) => ECall(
      callee: lowerCodegenCallCallee(
        callee: callee,
        labels: labels,
        vals: vals,
        span: span,
        tenv: tenv,
      ),
      argLabels: labels,
      argVals: lowerCodegenExprs(items: vals, tenv: tenv),
      span: span,
    ),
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
      thenItems: lowerCodegenExprs(items: thenItems, tenv: tenv),
      elseItems: lowerCodegenExprs(items: elseItems, tenv: tenv),
      span: span,
    ),
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: span) => ETernary(
      cond: lowerTruthiness(e: cond, tenv: tenv),
      thenExpr: lowerCodegenExpr(e: thenExpr, tenv: tenv),
      elseExpr: lowerCodegenExpr(e: elseExpr, tenv: tenv),
      span: span,
    ),
    EMatch(scrut: scrut, pats: pats, guards: guards, bodies: bodies, span: span) => {
      let scrutTy = synthExpr(e: scrut, tenv: tenv)
      produce EMatch(
        scrut: lowerCodegenExpr(e: scrut, tenv: tenv),
        pats: pats,
        // A match arm's pattern bindings are in scope in both its guard and
        // body. Lowering with the outer environment loses nominal operator
        // information and would emit raw arithmetic for bound ADT payloads.
        guards: lowerCodegenMatchGuards(
          pats: pats,
          guards: guards,
          scrutTy: scrutTy,
          tenv: tenv,
        ),
        bodies: lowerCodegenMatchBodies(
          pats: pats,
          bodies: bodies,
          scrutTy: scrutTy,
          tenv: tenv,
        ),
        span: span,
      )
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
      pat: pat,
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
    ERecord(names: names, vals: vals, span: span) => ERecord(
      names: names,
      vals: lowerCodegenExprs(items: vals, tenv: tenv),
      span: span,
    ),
    EDict(keys: keys, vals: vals, span: span) => EDict(
      keys: lowerCodegenExprs(items: keys, tenv: tenv),
      vals: lowerCodegenExprs(items: vals, tenv: tenv),
      span: span,
    ),
    EField(base: base, name: name, span: span) => match synthExpr(e: base, tenv: tenv) {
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
    },
    EOptionalField(base: base, name: name, span: span) => EOptionalField(
      base: lowerCodegenExpr(e: base, tenv: tenv), name: name, span: span,
    ),
    EIndex(base: base, index: index, span: span) => EIndex(
      base: lowerCodegenExpr(e: base, tenv: tenv),
      index: lowerCodegenExpr(e: index, tenv: tenv),
      span: span,
    ),
    EPipe(op: op, subject: subject, stage: stage, span: span) => EPipe(
      op: op,
      subject: lowerCodegenExpr(e: subject, tenv: tenv),
      stage: lowerCodegenExpr(e: stage, tenv: tenv),
      span: span,
    ),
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

/// After contextual checking succeeds, specialize the heterogeneous shape into
/// typed decoder/encoder closures. This is the only compiler bridge required
/// by schemas: all traversal and composition in those closures is ordinary Uno.
function lowerSchemaShapeForType(
  e: Expr,
  annotation: TypeExpr,
  tenv: TypeEnv,
): Expr {
  let target = schemaItemType(schema: teToTyInEnv(te: annotation, tenv: tenv))
  let shape = nominalShapeSchema(ty: target, tenv: tenv)
  return match e {
    ECall(
      callee: EField(base: base, name: "shape", span: fieldSpan),
      argLabels: _,
      argVals: vals,
      span: span,
    ) => if (isModuleMember(
      callee: EField(base: base, name: "shape", span: fieldSpan),
      modulePath: "uno:schema",
      member: "shape",
      tenv: tenv,
    ) == Yes) {
      produce match shape {
        TRecord(names: wantedNames, fields: _) => match firstValue(values: vals) {
          Some(fieldsValue) => match fieldsValue {
            ERecord(names: actualNames, vals: actualValues, span: _) => {
              let orderedFields = lowerSchemaFieldsInOrder(
                wantedNames: wantedNames,
                actualNames: actualNames,
                actualValues: actualValues,
                tenv: tenv,
              )
              let fieldBindings = schemaCompilerNames(
                names: wantedNames,
                prefix: "unoSchemaField" + util.intToString(n: span.start) + "At",
                index: 0,
              )
              produce EBlock(
                items: schemaFieldLets(
                  names: fieldBindings,
                  values: orderedFields,
                  span: span,
                  onto: [ECall(
                    callee: EField(base: base, name: "Schema", span: fieldSpan),
                    argLabels: ["decoder", "encoder"],
                    argVals: [
                      schemaShapeDecoder(
                        base: base,
                        target: target,
                        fieldNames: wantedNames,
                        fieldBindings: fieldBindings,
                        span: span,
                      ),
                      schemaShapeEncoder(
                        base: base,
                        targetType: schemaItemTypeExpr(schema: annotation),
                        fieldNames: wantedNames,
                        fieldBindings: fieldBindings,
                        span: span,
                      ),
                    ],
                    span: span,
                  )],
                ),
                span: span,
              )
            },
            _ => lowerCodegenExpr(e: e, tenv: tenv),
          },
          None => lowerCodegenExpr(e: e, tenv: tenv),
        },
        _ => lowerCodegenExpr(e: e, tenv: tenv),
      }
    } else {
      produce lowerCodegenExpr(e: e, tenv: tenv)
    },
    _ => lowerCodegenExpr(e: e, tenv: tenv),
  }
}

function schemaItemTypeExpr(schema: TypeExpr): TypeExpr {
  return match schema {
    TENamed(name: _, args: [item], linear: _) => item,
    _ => TEHole,
  }
}

function schemaCompilerNames(
  names: List<String>,
  prefix: String,
  index: Int,
): List<String> {
  return match names {
    [] => [],
    [_, ...rest] => list.prepend(
      item: prefix + util.intToString(n: index),
      onto: schemaCompilerNames(
        names: rest,
        prefix: prefix,
        index: match index + 1 {
          Ok(next) => next,
          Err(_) => panic("schema lowering field index overflow"),
        },
      ),
    ),
  }
}

function schemaFieldLets(
  names: List<String>,
  values: List<Expr>,
  span: Span,
  onto: List<Expr>,
): List<Expr> {
  return match names {
    [] => onto,
    [name, ...nameRest] => match values {
      [] => onto,
      [value, ...valueRest] => list.prepend(
        item: ELet(name: name, linear: false, ty: None, value: value, span: span),
        onto: schemaFieldLets(
          names: nameRest,
          values: valueRest,
          span: span,
          onto: onto,
        ),
      ),
    },
  }
}

function schemaModuleCall(
  base: Expr,
  name: String,
  labels: List<String>,
  values: List<Expr>,
  span: Span,
): Expr {
  return ECall(
    callee: EField(base: base, name: name, span: span),
    argLabels: labels,
    argVals: values,
    span: span,
  )
}

function schemaShapeDecoder(
  base: Expr,
  target: Ty,
  fieldNames: List<String>,
  fieldBindings: List<String>,
  span: Span,
): Expr {
  let inputName = "unoSchemaInput" + util.intToString(n: span.start)
  let depthName = "unoSchemaDepth" + util.intToString(n: span.start)
  let membersName = "unoSchemaMembers" + util.intToString(n: span.start)
  let decodedNames = schemaCompilerNames(
    names: fieldNames,
    prefix: "unoSchemaDecoded" + util.intToString(n: span.start) + "At",
    index: 0,
  )
  let members = ELet(
    name: membersName,
    linear: false,
    ty: None,
    value: ETry(
      inner: schemaModuleCall(
        base: base,
        name: "compilerShapeMembers",
        labels: ["value", "allowed"],
        values: [
          EVar(name: inputName, span: span),
          schemaStringList(values: fieldNames, span: span),
        ],
        span: span,
      ),
      span: span,
    ),
    span: span,
  )
  let finish = ECall(
    callee: EVar(name: "Ok", span: span),
    argLabels: [""],
    argVals: [ECall(
      callee: EVar(name: nominalTySourceName(ty: target), span: span),
      argLabels: fieldNames,
      argVals: schemaVars(names: decodedNames, span: span),
      span: span,
    )],
    span: span,
  )
  return ELambda(
    params: [
      Param(name: inputName, ty: TEHole, span: span),
      Param(name: depthName, ty: TENamed(name: "Int", args: [], linear: false), span: span),
    ],
    body: EBlock(
      items: list.prepend(
        item: members,
        onto: schemaDecodeFieldLets(
          base: base,
          membersName: membersName,
          fieldNames: fieldNames,
          fieldBindings: fieldBindings,
          decodedNames: decodedNames,
          depthName: depthName,
          span: span,
          onto: [finish],
        ),
      ),
      span: span,
    ),
    span: span,
  )
}

function schemaDecodeFieldLets(
  base: Expr,
  membersName: String,
  fieldNames: List<String>,
  fieldBindings: List<String>,
  decodedNames: List<String>,
  depthName: String,
  span: Span,
  onto: List<Expr>,
): List<Expr> {
  return match fieldNames {
    [] => onto,
    [fieldName, ...fieldRest] => match fieldBindings {
      [] => onto,
      [fieldBinding, ...bindingRest] => match decodedNames {
        [] => onto,
        [decodedName, ...decodedRest] => list.prepend(
          item: ELet(
            name: decodedName,
            linear: false,
            ty: None,
            value: ETry(
              inner: schemaModuleCall(
                base: base,
                name: "compilerShapeDecodeField",
                labels: ["members", "key", "using", "depth"],
                values: [
                  EVar(name: membersName, span: span),
                  EStr(value: fieldName, span: span),
                  EVar(name: fieldBinding, span: span),
                  EVar(name: depthName, span: span),
                ],
                span: span,
              ),
              span: span,
            ),
            span: span,
          ),
          onto: schemaDecodeFieldLets(
            base: base,
            membersName: membersName,
            fieldNames: fieldRest,
            fieldBindings: bindingRest,
            decodedNames: decodedRest,
            depthName: depthName,
            span: span,
            onto: onto,
          ),
        ),
      },
    },
  }
}

function schemaShapeEncoder(
  base: Expr,
  targetType: TypeExpr,
  fieldNames: List<String>,
  fieldBindings: List<String>,
  span: Span,
): Expr {
  let valueName = "unoSchemaValue" + util.intToString(n: span.start)
  let depthName = "unoSchemaDepth" + util.intToString(n: span.start)
  let entryNames = schemaCompilerNames(
    names: list.prepend(item: "", onto: fieldNames),
    prefix: "unoSchemaEntries" + util.intToString(n: span.start) + "At",
    index: 0,
  )
  return ELambda(
    params: [
      Param(name: valueName, ty: targetType, span: span),
      Param(name: depthName, ty: TENamed(name: "Int", args: [], linear: false), span: span),
    ],
    body: EBlock(
      items: schemaEncoderItems(
        base: base,
        valueName: valueName,
        fieldNames: fieldNames,
        fieldBindings: fieldBindings,
        entryNames: entryNames,
        depthName: depthName,
        span: span,
      ),
      span: span,
    ),
    span: span,
  )
}

function schemaEncoderItems(
  base: Expr,
  valueName: String,
  fieldNames: List<String>,
  fieldBindings: List<String>,
  entryNames: List<String>,
  depthName: String,
  span: Span,
): List<Expr> {
  return match entryNames {
    [] => [],
    [first, ...restEntries] => list.prepend(
      item: ELet(
        name: first,
        linear: false,
        ty: None,
        value: EList(items: [], span: span),
        span: span,
      ),
      onto: schemaEncodeFieldLets(
        base: base,
        valueName: valueName,
        fieldNames: fieldNames,
        fieldBindings: fieldBindings,
        previousName: first,
        remainingEntryNames: restEntries,
        depthName: depthName,
        span: span,
      ),
    ),
  }
}

function schemaEncodeFieldLets(
  base: Expr,
  valueName: String,
  fieldNames: List<String>,
  fieldBindings: List<String>,
  previousName: String,
  remainingEntryNames: List<String>,
  depthName: String,
  span: Span,
): List<Expr> {
  return match fieldNames {
    [] => [schemaModuleCall(
      base: base,
      name: "compilerShapeObject",
      labels: ["reversedEntries"],
      values: [EVar(name: previousName, span: span)],
      span: span,
    )],
    [fieldName, ...fieldRest] => match fieldBindings {
      [] => [],
      [fieldBinding, ...bindingRest] => match remainingEntryNames {
        [] => [],
        [nextName, ...entryRest] => list.prepend(
          item: ELet(
            name: nextName,
            linear: false,
            ty: None,
            value: ETry(
              inner: schemaModuleCall(
                base: base,
                name: "compilerShapeEncodeField",
                labels: ["entries", "key", "value", "using", "depth"],
                values: [
                  EVar(name: previousName, span: span),
                  EStr(value: fieldName, span: span),
                  EField(
                    base: EVar(name: valueName, span: span),
                    name: fieldName,
                    span: span,
                  ),
                  EVar(name: fieldBinding, span: span),
                  EVar(name: depthName, span: span),
                ],
                span: span,
              ),
              span: span,
            ),
            span: span,
          ),
          onto: schemaEncodeFieldLets(
            base: base,
            valueName: valueName,
            fieldNames: fieldRest,
            fieldBindings: bindingRest,
            previousName: nextName,
            remainingEntryNames: entryRest,
            depthName: depthName,
            span: span,
          ),
        ),
      },
    },
  }
}

function schemaStringList(values: List<String>, span: Span): Expr {
  return EList(items: schemaStrings(values: values, span: span), span: span)
}

function schemaStrings(values: List<String>, span: Span): List<Expr> {
  return match values {
    [] => [],
    [value, ...rest] => list.prepend(
      item: EStr(value: value, span: span),
      onto: schemaStrings(values: rest, span: span),
    ),
  }
}

function schemaVars(names: List<String>, span: Span): List<Expr> {
  return match names {
    [] => [],
    [name, ...rest] => list.prepend(
      item: EVar(name: name, span: span),
      onto: schemaVars(names: rest, span: span),
    ),
  }
}

function nominalTySourceName(ty: Ty): String {
  return match ty {
    TNamed(name) => nominalSourceName(name: name),
    TApplied(name: name, args: _) => nominalSourceName(name: name),
    _ => "",
  }
}

function lowerSchemaFieldsInOrder(
  wantedNames: List<String>,
  actualNames: List<String>,
  actualValues: List<Expr>,
  tenv: TypeEnv,
): List<Expr> {
  return match wantedNames {
    [] => [],
    [name, ...rest] => match findRecordValue(
      wanted: name,
      names: actualNames,
      values: actualValues,
    ) {
      Some(value) => list.prepend(
        item: lowerCodegenExpr(e: value, tenv: tenv),
        onto: lowerSchemaFieldsInOrder(
          wantedNames: rest,
          actualNames: actualNames,
          actualValues: actualValues,
          tenv: tenv,
        ),
      ),
      None => lowerSchemaFieldsInOrder(
        wantedNames: rest,
        actualNames: actualNames,
        actualValues: actualValues,
        tenv: tenv,
      ),
    },
  }
}

function lowerTemplateHoles(holes: List<Expr>, tenv: TypeEnv): List<Expr> {
  return match holes {
    [] => [],
    [hole, ...rest] => {
      let holeTy = synthExpr(e: hole, tenv: tenv)
      let lowered = lowerCodegenExpr(e: hole, tenv: tenv)
      let converted = match lookupTy(
        tenv: tenv,
        name: unaryProtocolKey(method: "toString", subject: holeTy),
      ) {
        TFun(labels: _, params: _, ret: TStr) => ECall(
          callee: protocolCallee(
            name: unaryProtocolKey(method: "toString", subject: holeTy),
            span: exprSpan(e: hole),
            tenv: tenv,
          ),
          argLabels: ["of"],
          argVals: [lowered],
          span: exprSpan(e: hole),
        ),
        _ => lowered,
      }
      produce list.prepend(
        item: converted,
        onto: lowerTemplateHoles(holes: rest, tenv: tenv),
      )
    },
  }
}

/// Direct calls to a protocol declaration use the same type-directed target
/// as operator/template/truthiness sugar. Protocol declarations are emitted
/// under signature-stable private names, so leaving `add(...)` or
/// `module.add(...)` untouched would call a surface name that does not exist.
function lowerCodegenCallCallee(
  callee: Expr,
  labels: List<String>,
  vals: List<Expr>,
  span: Span,
  tenv: TypeEnv,
): Expr {
  let selected = synthCallCallee(
    callee: callee,
    labels: labels,
    vals: vals,
    tenv: tenv,
  )
  let sourceName = match callee {
    EVar(name: name, span: _) => name,
    EField(base: EVar(name: _, span: _), name: name, span: _) => name,
    _ => "",
  }
  return match directProtocolTarget(name: sourceName, selected: selected, tenv: tenv) {
    Some(target) => protocolCallee(name: target, span: span, tenv: tenv),
    None => lowerCodegenExpr(e: callee, tenv: tenv),
  }
}

function directProtocolTarget(
  name: String,
  selected: Ty,
  tenv: TypeEnv,
): Option<String> {
  return match selected {
    TFun(labels: _, params: [subject], ret: _) => if (isUnaryProtocolName(name: name) == Yes
      && unaryProtocolSubject(name: name, subject: subject, tenv: tenv) == Yes) {
      produce Some(unaryProtocolKey(method: name, subject: subject))
    } else {
      produce None
    },
    TFun(labels: _, params: [left, right], ret: _) => if (isOperatorMethodName(name: name) == Yes
      && eitherNominalOperatorType(left: left, right: right, tenv: tenv) == Yes) {
      produce Some(operatorTypeKey(method: name, left: left, right: right))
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
  return match lookupTy(
    tenv: tenv,
    name: unaryProtocolKey(method: "toBool", subject: found),
  ) {
    TFun(labels: _, params: _, ret: TBool) => ECall(
      callee: protocolCallee(
        name: unaryProtocolKey(method: "toBool", subject: found),
        span: exprSpan(e: e),
        tenv: tenv,
      ),
      argLabels: ["of"],
      argVals: [lowered],
      span: exprSpan(e: e),
    ),
    _ => lowered,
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
    return match lookupTy(
      tenv: tenv,
      name: unaryProtocolKey(method: "neg", subject: found),
    ) {
      TFun(labels: _, params: _, ret: _) => ECall(
        callee: protocolCallee(
          name: unaryProtocolKey(method: "neg", subject: found),
          span: span,
          tenv: tenv,
        ),
        argLabels: ["of"],
        argVals: [lowerCodegenExpr(e: operand, tenv: tenv)],
        span: span,
      ),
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
  let loweredLeft = if (op == OpAnd || op == OpOr) {
    produce lowerTruthiness(e: left, tenv: tenv)
  } else {
    produce lowerCodegenExpr(e: left, tenv: tenv)
  }
  let loweredRight = if (op == OpAnd || op == OpOr) {
    produce lowerTruthiness(e: right, tenv: tenv)
  } else {
    produce lowerCodegenExpr(e: right, tenv: tenv)
  }
  let leftTy = synthExpr(e: left, tenv: tenv)
  let rightTy = synthExpr(e: right, tenv: tenv)
  return match lookupOperatorType(op: op, left: leftTy, right: rightTy, tenv: tenv) {
    TFun(labels: _, params: _, ret: _) => match binaryMethodName(op: op) {
      None => EBinary(op: op, left: loweredLeft, right: loweredRight, span: span),
      Some(method) => {
        let call = ECall(
          callee: protocolCallee(
            name: operatorTypeKey(method: method, left: leftTy, right: rightTy),
            span: span,
            tenv: tenv,
          ),
          argLabels: ["left", "right"],
          argVals: [loweredLeft, loweredRight],
          span: span,
        )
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

function protocolCallee(name: String, span: Span, tenv: TypeEnv): Expr {
  return match lookupKnown(tenv: tenv, name: name) {
    KStr(value: moduleAlias) => if (string.length(of: moduleAlias) > 0) {
      produce EField(
        base: EVar(name: moduleAlias, span: span),
        name: name,
        span: span,
      )
    } else {
      produce EVar(name: name, span: span)
    },
    _ => EVar(name: name, span: span),
  }
}

function lowerCodegenMatchGuards(
  pats: List<Pattern>,
  guards: List<Option<Expr>>,
  scrutTy: Ty,
  tenv: TypeEnv,
): List<Option<Expr>> {
  return match pats {
    [] => [],
    [pat, ...patRest] => match guards {
      [] => [],
      [guard, ...guardRest] => {
        let armTenv = bindPatternTy(pat: pat, ty: scrutTy, tenv: tenv)
        produce list.prepend(
          item: match guard {
            None => None,
            Some(condition) => Some(lowerTruthiness(e: condition, tenv: armTenv)),
          },
          onto: lowerCodegenMatchGuards(
            pats: patRest,
            guards: guardRest,
            scrutTy: scrutTy,
            tenv: tenv,
          ),
        )
      },
    },
  }
}

function lowerCodegenMatchBodies(
  pats: List<Pattern>,
  bodies: List<Expr>,
  scrutTy: Ty,
  tenv: TypeEnv,
): List<Expr> {
  return match pats {
    [] => [],
    [pat, ...patRest] => match bodies {
      [] => [],
      [body, ...bodyRest] => list.prepend(
        item: lowerCodegenExpr(
          e: body,
          tenv: bindPatternTy(pat: pat, ty: scrutTy, tenv: tenv),
        ),
        onto: lowerCodegenMatchBodies(
          pats: patRest,
          bodies: bodyRest,
          scrutTy: scrutTy,
          tenv: tenv,
        ),
      ),
    },
  }
}

function importedFunctionKey(moduleAlias: String, name: String): String {
  return "__uno_imported_function_" + moduleAlias + "_" + name
}

function constructorAccessKey(moduleAlias: String, name: String): String {
  return "__uno_constructor_access_" + moduleAlias + "_" + name
}

function bareConstructorAccessKey(name: String): String {
  return "__uno_bare_constructor_access_" + name
}

function privateFieldAccessKey(typeName: String, fieldName: String): String {
  return "__uno_private_field_" + typeName + "_" + fieldName
}

/// Internal identity for a nominal type declared by an imported module. Source
/// syntax deliberately stays unqualified (`Config`); the owner is retained in
/// `Ty` so unrelated modules cannot share field privacy or constructor sets.
function importedNominalName(moduleAlias: String, name: String): String {
  return moduleAlias + "::" + name
}

function importedModuleOwnsType(
  ownedTypes: List<ImportedOwnedType>,
  moduleIdentity: String,
  name: String,
): Pred {
  return match ownedTypes {
    [] => No,
    [owned, ...rest] => if (owned.moduleIdentity == moduleIdentity
      && owned.name == name) {
      produce Yes
    } else {
      produce importedModuleOwnsType(
        ownedTypes: rest,
        moduleIdentity: moduleIdentity,
        name: name,
      )
    },
  }
}

function importedOwnedTypes(functions: List<ImportedFunction>): List<ImportedOwnedType> {
  return match functions {
    [] => [],
    [fn, ...rest] => {
      let remaining = importedOwnedTypes(functions: rest)
      let name = importedReturnTypeName(ret: fn.ret)
      produce if (fn.isConstructor && name != "") {
        produce list.prepend(
          item: ImportedOwnedType(moduleIdentity: fn.moduleIdentity, name: name),
          onto: remaining,
        )
      } else {
        produce remaining
      }
    },
  }
}

function importedExternOwnedTypes(
  types: List<ImportedExternType>,
  acc: List<ImportedOwnedType>,
): List<ImportedOwnedType> {
  return match types {
    [] => acc,
    [foreignType, ...rest] => importedExternOwnedTypes(
      types: rest,
      acc: list.prepend(
        item: ImportedOwnedType(
          moduleIdentity: foreignType.moduleIdentity,
          name: foreignType.name,
        ),
        onto: acc,
      ),
    ),
  }
}

function bindImportedFunctions(
  functions: List<ImportedFunction>,
  externTypes: List<ImportedExternType>,
  tenv: TypeEnv,
): TypeEnv {
  return bindImportedFunctionsGo(
    functions: functions,
    ownedTypes: importedExternOwnedTypes(
      types: externTypes,
      acc: importedOwnedTypes(functions: functions),
    ),
    tenv: tenv,
  )
}

function bindImportedFunctionsGo(
  functions: List<ImportedFunction>,
  ownedTypes: List<ImportedOwnedType>,
  tenv: TypeEnv,
): TypeEnv {
  return match functions {
    [] => tenv,
    [fn, ...rest] => {
      let fnTy = TFun(
        labels: paramLabels(params: fn.params),
        params: importedParamTypes(
          params: fn.params,
          generics: fn.generics,
          ownedTypes: ownedTypes,
          moduleIdentity: fn.moduleIdentity,
        ),
        ret: importedTypeExprToTy(
          te: fn.ret,
          generics: fn.generics,
          ownedTypes: ownedTypes,
          moduleIdentity: fn.moduleIdentity,
        ),
      )
      let memberTy = if (fn.isValue) {
        produce importedTypeExprToTy(
          te: fn.ret,
          generics: fn.generics,
          ownedTypes: ownedTypes,
          moduleIdentity: fn.moduleIdentity,
        )
      } else {
        produce fnTy
      }
      let base = bindTy(
        tenv: tenv,
        name: importedFunctionKey(moduleAlias: fn.moduleAlias, name: fn.name),
        ty: memberTy,
      )
      let constructorAccess = if (fn.isConstructor) {
        let hidden = match fn.privateFields { [] => false, _ => true }
        let qualified = bindTyKnown(
          tenv: base,
          name: constructorAccessKey(moduleAlias: fn.moduleAlias, name: fn.name),
          ty: TBool,
          known: KBool(value: hidden),
        )
        let namedImport = util.startsWith(
          s: fn.moduleAlias,
          prefix: "__uno_protocol_home_",
        )
        produce bindTyKnown(
          tenv: qualified,
          name: bareConstructorAccessKey(name: fn.name),
          ty: TBool,
          // A named import is rejected at the import boundary, so do not emit
          // the same E0634 again at every subsequent use. Plain-import pattern
          // uses have no import item to diagnose and remain restricted here.
          known: KBool(value: if (namedImport == Yes) { produce false } else { produce hidden }),
        )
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
      let visible = if (util.isUpperIdent(name: fn.name) == Yes) {
        produce bindTy(
          tenv: withPrivateFields,
          name: fn.name,
          ty: match fn.params {
            [] => importedTypeExprToTy(
              te: fn.ret,
              generics: fn.generics,
              ownedTypes: ownedTypes,
              moduleIdentity: fn.moduleIdentity,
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
        ownedTypes: ownedTypes,
        moduleIdentity: fn.moduleIdentity,
      ) {
        [subject] => if (isUnaryProtocolName(name: fn.name) == Yes) {
          produce bindTyKnown(
            tenv: visible,
            name: unaryProtocolKey(method: fn.name, subject: subject),
            ty: fnTy,
            known: KStr(value: fn.moduleAlias),
          )
        } else {
          produce visible
        },
        [left, right] => if (isOperatorMethodName(name: fn.name) == Yes) {
          produce markHasOperators(tenv: bindTyKnown(
            tenv: visible,
            name: operatorTypeKey(method: fn.name, left: left, right: right),
            ty: fnTy,
            known: KStr(value: fn.moduleAlias),
          ))
        } else {
          produce visible
        },
        _ => visible,
      }
      produce bindImportedFunctionsGo(
        functions: rest,
        ownedTypes: ownedTypes,
        tenv: protocol,
      )
    },
  }
}

function importedParamTypes(
  params: List<Param>,
  generics: List<String>,
  ownedTypes: List<ImportedOwnedType>,
  moduleIdentity: String,
): List<Ty> {
  return match params {
    [] => [],
    [param, ...rest] => list.prepend(
      item: importedTypeExprToTy(
        te: param.ty,
        generics: generics,
        ownedTypes: ownedTypes,
        moduleIdentity: moduleIdentity,
      ),
      onto: importedParamTypes(
        params: rest,
        generics: generics,
        ownedTypes: ownedTypes,
        moduleIdentity: moduleIdentity,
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
          known: KBool(value: true),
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
        ImpNamed(path: _, items: _, span: _) => tenv,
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
              hint: "examples: `uno:list`, `web:crypto`, `posix:io`, `file:./http.uno`",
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
            message: "invalid import `" + path + "`: imports must use a supported scheme (`uno:…`, `web:…`, `posix:…`, or `file:…`)",
            hint: "examples: `uno:list`, `web:crypto`, `posix:io`, `file:./http.uno`",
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

function importHasScheme(path: String): Pred {
  if (util.startsWith(s: path, prefix: "uno:") == Yes) {
    return Yes
  } else if (util.startsWith(s: path, prefix: "web:") == Yes) {
    return Yes
  } else if (util.startsWith(s: path, prefix: "posix:") == Yes) {
    return Yes
  } else if (util.startsWith(s: path, prefix: "file:") == Yes) {
    return Yes
  } else {
    return No
  }
}

function bindDeclTypes(decls: List<Decl>, tenv: TypeEnv): TypeEnv {
  return match decls {
    [] => tenv,
    [d, ...rest] => bindDeclTypes(decls: rest, tenv: bindDeclType(d: d, tenv: tenv)),
  }
}

function bindDeclType(d: Decl, tenv: TypeEnv): TypeEnv {
  return match d {
    DFunction(name: name, generics: generics, params: params, ret: ret, body: _, exported: _, isAsync: _, span: _) => {
      let fnTy = TFun(
        labels: paramLabels(params: params),
        params: paramTypesWithGenerics(params: params, generics: generics),
        ret: teToTyWithGenerics(te: ret, generics: generics),
      )
      let withName = bindTy(tenv: tenv, name: name, ty: fnTy)
      let withBinary = match paramTypesWithGenerics(params: params, generics: generics) {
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
      produce match paramTypesWithGenerics(params: params, generics: generics) {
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
    },
    DLet(name: name, linear: _, ty: ty, value: value, exported: _, span: _) => match ty {
      Some(t) => bindTyState(
        tenv: tenv,
        name: name,
        ty: teToTy(te: t),
        known: KUnknown,
        undeterminedParam: false,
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
        ty: TRecord(
          names: constructors,
          fields: repeatNamedType(names: constructors, typeName: parent),
        ),
      )
      produce bindTy(
        tenv: withMetadata,
        name: residualSubsetKey(parent: parent, constructors: constructors),
        ty: TNamed(name),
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
            tenv: bindExternBorrowMetadata(
              functions: functions,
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
          symbolBinds: tenv.symbolBinds,
          aToIBinds: tenv.aToIBinds,
          jToRBinds: tenv.jToRBinds,
          sToZBinds: tenv.sToZBinds,
          shadowsInt: true,
          hasOperators: tenv.hasOperators,
        )
      } else {
        produce tenv
      }
      let schemaTy = ctorRecordTy(ctors: ctors)
      let withSchema = match schemaTy {
        THole => nominalBase,
        _ => bindTy(
          tenv: nominalBase,
          name: typeSchemaName(typeName: typeName),
          ty: schemaTy,
        ),
      }
      let withCtors = bindTy(
        tenv: withSchema,
        name: typeCtorSetName(typeName: typeName),
        // Reuse the internal record carrier for a private list of constructor
        // names.  The key is inaccessible to source programs and the field
        // types are deliberately holes: only residual-match checking reads it.
        ty: TRecord(
          names: ctorNames(ctors: ctors),
          fields: ctorHoles(ctors: ctors),
        ),
      )
      let withPresence = match presencePayloadTy(ctors: ctors) {
        None => withCtors,
        Some(payload) => bindTy(
          tenv: withCtors,
          name: presenceTypeName(typeName: typeName),
          ty: payload,
        ),
      }
      produce bindCtorTypes(
        ctors: ctors,
        typeName: typeName,
        generics: generics,
        tenv: withPresence,
      )
    },
    _ => tenv,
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
      let withCarrier = match foreignType.carrier {
        None => tenv,
        Some(field) => bindTy(
          tenv: bindTy(
            tenv: bindTy(
              tenv: tenv,
              name: typeSchemaName(typeName: foreignType.local),
              ty: TRecord(names: [field], fields: [TInt]),
            ),
            name: foreignType.local,
            ty: TFun(labels: [field], params: [TInt], ret: TNamed(foreignType.local)),
          ),
          name: externCarrierKey(typeName: foreignType.local, field: field),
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
    [functionType, ...rest] => bindExternFunctionTypeMetadata(
      functionTypes: rest,
      tenv: bindTy(
        tenv: tenv,
        name: functionType.local,
        ty: TNamed(functionType.local),
      ),
    ),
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
        functionTypes: functionTypes,
        tenv: tenv,
      )
      produce bindExternBorrowMetadata(
        functions: rest,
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
  tenv: TypeEnv,
): TypeEnv {
  return match functionTypes {
    [] => tenv,
    [functionType, ...rest] => bindExternFunctionOperationBorrowMetadata(
      functionTypes: rest,
      tenv: bindExternFunctionOperationBorrowList(
        operations: functionType.operations,
        tenv: tenv,
      ),
    ),
  }
}

function bindExternFunctionOperationBorrowList(
  operations: List<ExternFunctionOperation>,
  tenv: TypeEnv,
): TypeEnv {
  return match operations {
    [] => tenv,
    [operation, ...rest] => {
      let signature = externFunctionOperationSignature(operation: operation)
      let local = match signature.rename { Some(name) => name, None => signature.foreign }
      produce bindExternFunctionOperationBorrowList(
        operations: rest,
        tenv: bindExternBorrowMappings(
          mappings: externFunctionOperationParameters(operation: operation),
          params: signature.params,
          functionName: local,
          functionTypes: [],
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
      produce bindExternStorageOperationBorrowMetadata(
        operations: rest,
        tenv: bindExternBorrowMappings(
          mappings: parameters,
          params: signature.params,
          functionName: local,
          functionTypes: [],
          tenv: tenv,
        ),
      )
    },
  }
}

function bindExternBorrowMappings(
  mappings: List<ExternCParameter>,
  params: List<Param>,
  functionName: String,
  functionTypes: List<ExternFunctionType>,
  tenv: TypeEnv,
): TypeEnv {
  return match mappings {
    [] => tenv,
    [mapping, ...rest] => bindExternBorrowMappings(
      mappings: rest,
      params: params,
      functionName: functionName,
      functionTypes: functionTypes,
      tenv: match mapping.passing {
        ExternCBorrowedOpaque => {
          let borrowed = bindTy(
            tenv: tenv,
            name: externBorrowKey(functionName: functionName, parameter: mapping.name),
            ty: TBool,
          )
          produce match externParamType(params: params, name: mapping.name) {
            Some(TENamed(name: name, args: [], linear: _)) => if (
              externFunctionTypeIsNamed(functionTypes: functionTypes, name: name) == No
            ) {
              produce bindTy(
              tenv: borrowed,
              name: externBorrowOffsetKey(
                functionName: functionName,
                parameter: mapping.name,
              ),
              ty: TBool,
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
      let fnTy = TFun(
        labels: paramLabels(params: f.params),
        params: paramTypesInEnv(params: f.params, tenv: tenv),
        ret: teToTy(te: f.ret),
      )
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
        ty: teToTy(te: constant.ty),
      ),
    ),
  }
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
  return "__uno_protocol_" + method + "_" + tyName(t: subject)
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
  return "__uno_operator_" + method + "_" + tyName(t: left) + "_" + tyName(t: right)
}

function lookupOperatorType(op: BinOp, left: Ty, right: Ty, tenv: TypeEnv): Ty {
  if (match op {
    OpAnd => true,
    OpOr => true,
    OpCoalesce => true,
    _ => false,
  }) {
    return THole
  } else if (!(tenv.hasOperators)) {
    return THole
  } else if (eitherNominalOperatorType(left: left, right: right, tenv: tenv) == No) {
    return THole
  } else {
    return match binaryMethodName(op: op) {
      None => THole,
      Some(method) => lookupTy(
        tenv: tenv,
        name: operatorTypeKey(method: method, left: left, right: right),
      ),
    }
  }
}

function typeCtorSetName(typeName: String): String {
  return "__uno_type_ctors_" + typeName
}

function presenceTypeName(typeName: String): String {
  return "__uno_presence_payload_" + typeName
}

/// Two-constructor presence ADT: exactly one nullary absence variant and one
/// single-payload presence variant. This is the same structural boundary used
/// by custom `toBool` flow refinement.
function presencePayloadTy(ctors: List<Ctor>): Option<Ty> {
  return match ctors {
    [CtorNullary(name: _), CtorPayload(name: _, ty: payload)] =>
      Some(teToTy(te: payload)),
    [CtorPayload(name: _, ty: payload), CtorNullary(name: _)] =>
      Some(teToTy(te: payload)),
    [CtorNullary(name: _), CtorShape(name: _, fields: [field])] =>
      Some(teToTy(te: field.ty)),
    [CtorShape(name: _, fields: [field]), CtorNullary(name: _)] =>
      Some(teToTy(te: field.ty)),
    _ => None,
  }
}

function typeSubsetName(typeName: String): String {
  return "__uno_type_subset_" + typeName
}

function residualSubsetKey(parent: String, constructors: List<String>): String {
  return "__uno_residual_subset_" + parent + "_"
    + constructorKey(constructors: constructors, acc: "")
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

function repeatNamedType(names: List<String>, typeName: String): List<Ty> {
  return match names {
    [] => [],
    [_, ...rest] => list.prepend(
      item: TNamed(typeName),
      onto: repeatNamedType(names: rest, typeName: typeName),
    ),
  }
}

function ctorNames(ctors: List<Ctor>): List<String> {
  return match ctors {
    [] => [],
    [ctor, ...rest] => list.prepend(
      item: ctorName(c: ctor),
      onto: ctorNames(ctors: rest),
    ),
  }
}

function ctorHoles(ctors: List<Ctor>): List<Ty> {
  return match ctors {
    [] => [],
    [_, ...rest] => list.prepend(item: THole, onto: ctorHoles(ctors: rest)),
  }
}

/// A single shape constructor is a nominal record whose field schema is safe
/// for direct selection. Multi-constructor ADTs remain nominal because a field
/// may not exist on every variant.
function ctorRecordTy(ctors: List<Ctor>): Ty {
  return match ctors {
    [CtorShape(name: _, fields: fields)] => TRecord(
      names: ctorFieldNames(fields: fields),
      fields: ctorFieldTypes(fields: fields),
    ),
    _ => THole,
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
        CtorNullary(name: name) => bindTy(
          tenv: tenv,
          name: name,
          ty: nominalTy(name: typeName, generics: generics),
        ),
        CtorPayload(name: name, ty: payload) => bindTy(
          tenv: tenv,
          name: name,
          ty: TFun(
            labels: [""],
            params: [teToTyWithGenerics(te: payload, generics: generics)],
            ret: nominalTy(name: typeName, generics: generics),
          ),
        ),
        CtorShape(name: name, fields: fields) => bindTy(
          tenv: tenv,
          name: name,
          ty: TFun(
            labels: ctorFieldNames(fields: fields),
            params: ctorFieldTypesWithGenerics(fields: fields, generics: generics),
            ret: nominalTy(name: typeName, generics: generics),
          ),
        ),
      }
      let accessible = bindTyKnown(
        tenv: withCtor,
        name: bareConstructorAccessKey(name: ctorName(c: ctor)),
        ty: TBool,
        known: KBool(value: false),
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
        known: KBool(value: false),
      ),
    ),
  }
}

function ctorFieldNames(fields: List<CtorField>): List<String> {
  return match fields {
    [] => [],
    [field, ...rest] => list.prepend(
      item: field.name,
      onto: ctorFieldNames(fields: rest),
    ),
  }
}

function ctorFieldTypes(fields: List<CtorField>): List<Ty> {
  return match fields {
    [] => [],
    [field, ...rest] => list.prepend(
      item: teToTy(te: field.ty),
      onto: ctorFieldTypes(fields: rest),
    ),
  }
}

function ctorFieldTypesWithGenerics(
  fields: List<CtorField>,
  generics: List<String>,
): List<Ty> {
  return match fields {
    [] => [],
    [field, ...rest] => list.prepend(
      item: teToTyWithGenerics(te: field.ty, generics: generics),
      onto: ctorFieldTypesWithGenerics(fields: rest, generics: generics),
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
  ownedTypes: List<ImportedOwnedType>,
  moduleIdentity: String,
): Ty {
  return qualifyImportedTy(
    ty: teToTyWithGenerics(te: te, generics: generics),
    ownedTypes: ownedTypes,
    moduleIdentity: moduleIdentity,
  )
}

function qualifyImportedTy(
  ty: Ty,
  ownedTypes: List<ImportedOwnedType>,
  moduleIdentity: String,
): Ty {
  return match ty {
    TNamed(name) => if (importedModuleOwnsType(
      ownedTypes: ownedTypes,
      moduleIdentity: moduleIdentity,
      name: name,
    ) == Yes) {
      produce TNamed(importedNominalName(moduleAlias: moduleIdentity, name: name))
    } else {
      produce ty
    },
    TApplied(name: name, args: args) => TApplied(
      name: if (importedModuleOwnsType(
        ownedTypes: ownedTypes,
        moduleIdentity: moduleIdentity,
        name: name,
      ) == Yes) {
        produce importedNominalName(moduleAlias: moduleIdentity, name: name)
      } else {
        produce name
      },
      args: qualifyImportedTys(
        types: args,
        ownedTypes: ownedTypes,
        moduleIdentity: moduleIdentity,
      ),
    ),
    TOption(item: item) => TOption(item: qualifyImportedTy(
      ty: item,
      ownedTypes: ownedTypes,
      moduleIdentity: moduleIdentity,
    )),
    TResult(ok: ok, err: err) => TResult(
      ok: qualifyImportedTy(ty: ok, ownedTypes: ownedTypes, moduleIdentity: moduleIdentity),
      err: qualifyImportedTy(ty: err, ownedTypes: ownedTypes, moduleIdentity: moduleIdentity),
    ),
    TAsyncResult(ok: ok, err: err) => TAsyncResult(
      ok: qualifyImportedTy(ty: ok, ownedTypes: ownedTypes, moduleIdentity: moduleIdentity),
      err: qualifyImportedTy(ty: err, ownedTypes: ownedTypes, moduleIdentity: moduleIdentity),
    ),
    TList(item: item) => TList(item: qualifyImportedTy(
      ty: item,
      ownedTypes: ownedTypes,
      moduleIdentity: moduleIdentity,
    )),
    TRecord(names: names, fields: fields) => TRecord(
      names: names,
      fields: qualifyImportedTys(
        types: fields,
        ownedTypes: ownedTypes,
        moduleIdentity: moduleIdentity,
      ),
    ),
    TFun(labels: labels, params: params, ret: ret) => TFun(
      labels: labels,
      params: qualifyImportedTys(
        types: params,
        ownedTypes: ownedTypes,
        moduleIdentity: moduleIdentity,
      ),
      ret: qualifyImportedTy(
        ty: ret,
        ownedTypes: ownedTypes,
        moduleIdentity: moduleIdentity,
      ),
    ),
    _ => ty,
  }
}

function qualifyImportedTys(
  types: List<Ty>,
  ownedTypes: List<ImportedOwnedType>,
  moduleIdentity: String,
): List<Ty> {
  return match types {
    [] => [],
    [ty, ...rest] => list.prepend(
      item: qualifyImportedTy(
        ty: ty,
        ownedTypes: ownedTypes,
        moduleIdentity: moduleIdentity,
      ),
      onto: qualifyImportedTys(
        types: rest,
        ownedTypes: ownedTypes,
        moduleIdentity: moduleIdentity,
      ),
    ),
  }
}

function teToTyWithGenerics(te: TypeExpr, generics: List<String>): Ty {
  return match te {
    TEHole => THole,
    TEVoid => TUnit,
    TERecord(names: names, fields: fields) => TRecord(
      names: names,
      fields: typeExprsToTysWithGenerics(types: fields, generics: generics),
    ),
    TEFun(params: params, ret: ret) => TFun(
      labels: blankLabels(types: params),
      params: typeExprsToTysWithGenerics(types: params, generics: generics),
      ret: teToTyWithGenerics(te: ret, generics: generics),
    ),
    TENamed(name: name, args: _, linear: _) => if (name == "Int") {
      produce TInt
    } else if (name == "Bool") {
      produce TBool
    } else if (name == "String") {
      produce TStr
    } else if (name == "Float") {
      produce TFloat
    } else if (name == "Void" || name == "Unit") {
      produce TUnit
    } else if (name == "List") {
      produce match te {
        TENamed(name: _, args: [item], linear: _) => TList(
          item: teToTyWithGenerics(te: item, generics: generics),
        ),
        _ => TList(item: THole),
      }
    } else if (name == "Option") {
      produce match te {
        TENamed(name: _, args: [item], linear: _) => TOption(
          item: teToTyWithGenerics(te: item, generics: generics),
        ),
        _ => TOption(item: THole),
      }
    } else if (name == "Result") {
      produce match te {
        TENamed(name: _, args: [ok, err], linear: _) => TResult(
          ok: teToTyWithGenerics(te: ok, generics: generics),
          err: teToTyWithGenerics(te: err, generics: generics),
        ),
        _ => TResult(ok: THole, err: THole),
      }
    } else if (name == "AsyncResult") {
      produce match te {
        TENamed(name: _, args: [ok, err], linear: _) => TAsyncResult(
          ok: teToTyWithGenerics(te: ok, generics: generics),
          err: teToTyWithGenerics(te: err, generics: generics),
        ),
        _ => TAsyncResult(ok: THole, err: THole),
      }
    } else {
      produce if (nameInEnv(name: name, names: generics) == Yes) {
        produce TVar(name)
      } else {
        produce match te {
          TENamed(name: _, args: [], linear: _) => TNamed(name),
          TENamed(name: _, args: args, linear: _) => TApplied(
            name: name,
            args: typeExprsToTysWithGenerics(types: args, generics: generics),
          ),
          _ => TNamed(name),
        }
      }
    },
  }
}

function paramTypesWithGenerics(
  params: List<Param>,
  generics: List<String>,
): List<Ty> {
  return match params {
    [] => [],
    [p, ...rest] => list.prepend(
      item: teToTyWithGenerics(te: p.ty, generics: generics),
      onto: paramTypesWithGenerics(params: rest, generics: generics),
    ),
  }
}

function typeExprsToTysWithGenerics(
  types: List<TypeExpr>,
  generics: List<String>,
): List<Ty> {
  return match types {
    [] => [],
    [t, ...rest] => list.prepend(
      item: teToTyWithGenerics(te: t, generics: generics),
      onto: typeExprsToTysWithGenerics(types: rest, generics: generics),
    ),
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
      return TFun(
        labels: ["over", "transform"],
        params: [TList(item: item), TFun(labels: [""], params: [item], ret: THole)],
        ret: TList(item: THole),
      )
    } else if (name == "filter") {
      return TFun(
        labels: ["over", "where"],
        params: [
          TList(item: item),
          TFun(labels: [""], params: [item], ret: TNamed("Filter")),
        ],
        ret: TList(item: item),
      )
    } else if (name == "sort") {
      return TFun(
        labels: ["over", "by"],
        params: [
          TList(item: item),
          TFun(labels: ["", ""], params: [item, item], ret: TNamed("Ordering")),
        ],
        ret: TList(item: item),
      )
    } else {
      return THole
    }
  } else if (path == "uno:result") {
    let ok = match first {
      TResult(ok: t, err: _) => t,
      TAsyncResult(ok: t, err: _) => t,
      _ => THole,
    }
    let err = match first {
      TResult(ok: _, err: t) => t,
      TAsyncResult(ok: _, err: t) => t,
      _ => THole,
    }
    if (name == "map") {
      return TFun(
        labels: ["of", "transform"],
        params: [
          TResult(ok: ok, err: err),
          TFun(labels: [""], params: [ok], ret: THole),
        ],
        ret: TResult(ok: THole, err: err),
      )
    } else if (name == "mapErr") {
      return TFun(
        labels: ["of", "to"],
        params: [
          TResult(ok: ok, err: err),
          TFun(labels: [""], params: [err], ret: THole),
        ],
        ret: TResult(ok: ok, err: THole),
      )
    } else {
      return THole
    }
  } else if (path == "uno:json") {
    if (name == "codec") {
      let item = schemaItemType(schema: first)
      return TFun(
        labels: ["using"],
        params: [schemaTy(item: item)],
        ret: codecTy(wire: TStr, item: item),
      )
    } else {
      return THole
    }
  } else if (path == "uno:codec") {
    let wire = codecWireType(codec: first)
    let item = codecItemType(codec: first)
    if (name == "decode") {
      return TFun(
        labels: ["input", "using"],
        params: [wire, codecTy(wire: wire, item: item)],
        ret: TResult(ok: item, err: TNamed("DecodeError")),
      )
    } else if (name == "encode") {
      return TFun(
        labels: ["value", "using"],
        params: [item, codecTy(wire: wire, item: item)],
        ret: TResult(ok: wire, err: TNamed("EncodeError")),
      )
    } else {
      return THole
    }
  } else if (path == "uno:json_value") {
    if (name == "parse") {
      return TFun(
        labels: ["source"],
        params: [TStr],
        ret: TResult(ok: TNamed("Value"), err: TNamed("DecodeError")),
      )
    } else if (name == "stringify") {
      return TFun(
        labels: ["value"],
        params: [TNamed("Value")],
        ret: TResult(ok: TStr, err: TNamed("EncodeError")),
      )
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
      return TFun(
        labels: ["path", "message"],
        params: [TStr, TStr],
        ret: TNamed("DecodeError"),
      )
    } else if (name == "required") {
      let item = schemaItemType(schema: first)
      return TFun(
        labels: ["values"],
        params: [schemaTy(item: item)],
        ret: fieldTy(item: item),
      )
    } else if (name == "optional") {
      let item = schemaItemType(schema: first)
      return TFun(
        labels: ["values"],
        params: [schemaTy(item: item)],
        ret: fieldTy(item: TOption(item: item)),
      )
    } else if (name == "nullable") {
      let item = schemaItemType(schema: first)
      return TFun(
        labels: ["values"],
        params: [schemaTy(item: item)],
        ret: schemaTy(item: TOption(item: item)),
      )
    } else if (name == "list") {
      let item = schemaItemType(schema: first)
      return TFun(
        labels: ["of"],
        params: [schemaTy(item: item)],
        ret: schemaTy(item: TList(item: item)),
      )
    } else if (name == "transform") {
      let wire = transformDecodeWireType(decode: first)
      let value = transformDecodeValueType(decode: first)
      return TFun(
        labels: ["from", "decode", "encode"],
        params: [
          schemaTy(item: wire),
          TFun(
            labels: [""],
            params: [wire],
            ret: TResult(ok: value, err: TNamed("DecodeError")),
          ),
          TFun(labels: [""], params: [value], ret: wire),
        ],
        ret: schemaTy(item: value),
      )
    } else if (name == "shape") {
      return TFun(
        labels: [""],
        params: [THole],
        ret: schemaTy(item: THole),
      )
    } else {
      return THole
    }
  } else if (path == "uno:string") {
    if (name == "compare") {
      return TFun(
        labels: ["left", "right"],
        params: [TStr, TStr],
        ret: TNamed("Ordering"),
      )
    } else if (name == "slice") {
      return TFun(
        labels: ["of", "from", "to"],
        params: [TStr, TInt, TInt],
        ret: TStr,
      )
    } else if (name == "utf8Prefix") {
      return TFun(
        labels: ["of", "byteCount"],
        params: [TStr, TInt],
        ret: TResult(ok: TStr, err: TNamed("Utf8Error")),
      )
    } else if (name == "length" || name == "utf8ByteLength" || name == "firstUtf8Byte") {
      return TFun(labels: ["of"], params: [TStr], ret: TInt)
    } else if (name == "concat" || name == "add") {
      return TFun(
        labels: ["left", "right"],
        params: [TStr, TStr],
        ret: TStr,
      )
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
  return TApplied(name: "Schema", args: [item])
}

function fieldTy(item: Ty): Ty {
  return TApplied(name: "Field", args: [item])
}

function codecTy(wire: Ty, item: Ty): Ty {
  return TApplied(name: "Codec", args: [wire, item])
}

function codecWireType(codec: Ty): Ty {
  return match codec {
    TApplied(name: name, args: [wire, _]) => if (nominalSourceName(name: name) == "Codec") {
      produce wire
    } else {
      produce THole
    },
    _ => THole,
  }
}

function codecItemType(codec: Ty): Ty {
  return match codec {
    TApplied(name: name, args: [_, item]) => if (nominalSourceName(name: name) == "Codec") {
      produce item
    } else {
      produce THole
    },
    _ => THole,
  }
}

function transformDecodeWireType(decode: Ty): Ty {
  return match decode {
    TFun(labels: _, params: [wire], ret: _) => wire,
    _ => THole,
  }
}

function transformDecodeValueType(decode: Ty): Ty {
  return match decode {
    TFun(labels: _, params: [_], ret: TResult(ok: value, err: _)) => value,
    _ => THole,
  }
}

function schemaItemType(schema: Ty): Ty {
  return match schema {
    TApplied(name: name, args: [item]) => if (nominalSourceName(name: name) == "Schema") {
      produce item
    } else {
      produce THole
    },
    _ => THole,
  }
}

function fieldItemType(field: Ty): Ty {
  return match field {
    TApplied(name: name, args: [item]) => if (nominalSourceName(name: name) == "Field") {
      produce item
    } else {
      produce THole
    },
    _ => THole,
  }
}

function callArgTypeForLabel(
  wanted: String,
  labels: List<String>,
  vals: List<Expr>,
  tenv: TypeEnv,
): Ty {
  return match labels {
    [] => THole,
    [label, ...labelRest] => match vals {
      [] => THole,
      [value, ...valueRest] => if (callLabelMatches(
        expected: wanted,
        actual: label,
        value: value,
      ) == Yes) {
        produce synthExpr(e: value, tenv: tenv)
      } else {
        produce callArgTypeForLabel(
          wanted: wanted,
          labels: labelRest,
          vals: valueRest,
          tenv: tenv,
        )
      },
    },
  }
}

function synthCallCallee(
  callee: Expr,
  labels: List<String>,
  vals: List<Expr>,
  tenv: TypeEnv,
): Ty {
  return instantiateFunctionForCall(
    fnTy: synthRawCallCallee(
      callee: callee,
      labels: labels,
      vals: vals,
      tenv: tenv,
    ),
    labels: labels,
    vals: vals,
    tenv: tenv,
  )
}

function synthRawCallCallee(
  callee: Expr,
  labels: List<String>,
  vals: List<Expr>,
  tenv: TypeEnv,
): Ty {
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
            first: callArgTypeForLabel(
              wanted: moduleFirstLabel(path: path, name: member),
              labels: labels,
              vals: vals,
              tenv: tenv,
            ),
          )
        } else {
          produce match lookupOldestFunctionTy(
            name: importedFunctionKey(moduleAlias: moduleName, name: member),
            tenv: tenv,
          ) {
            THole => moduleMemberTy(
              path: path,
              name: member,
              first: callArgTypeForLabel(
                wanted: moduleFirstLabel(path: path, name: member),
                labels: labels,
                vals: vals,
                tenv: tenv,
              ),
            ),
            imported => imported,
          }
        },
        _ => synthExpr(e: callee, tenv: tenv),
      },
    // Rust's ordinary call surface uses the first declaration in an overload
    // set; type-directed selection is reserved for operator protocols. Keep
    // that source behavior even though bindings are stored newest-first.
    EVar(name: name, span: _) => if (isOperatorMethodName(name: name) == Yes
      || isUnaryProtocolName(name: name) == Yes) {
      produce lookupOldestFunctionTy(name: name, tenv: tenv)
    } else {
      produce lookupTy(tenv: tenv, name: name)
    },
    _ => synthExpr(e: callee, tenv: tenv),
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
        produce match binding.ty {
          TFun(labels: _, params: _, ret: _) => binding.ty,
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

function paramTypes(params: List<Param>): List<Ty> {
  return match params {
    [] => [],
    [p, ...rest] => list.prepend(item: teToTy(te: p.ty), onto: paramTypes(params: rest)),
  }
}

function blankLabels(types: List<TypeExpr>): List<String> {
  return match types {
    [] => [],
    [_, ...rest] => list.prepend(item: "", onto: blankLabels(types: rest)),
  }
}

function typeExprsToTys(types: List<TypeExpr>): List<Ty> {
  return match types {
    [] => [],
    [t, ...rest] => list.prepend(item: teToTy(te: t), onto: typeExprsToTys(types: rest)),
  }
}

function tyEq(a: Ty, b: Ty): Pred {
  if (isErasedGeneric(t: a) == Yes || isErasedGeneric(t: b) == Yes) {
    return Yes
  } else {
    return tyEqConcrete(a: a, b: b)
  }
}

/// `Never` has no values, so an expression that terminates the process or
/// otherwise cannot return is valid in every expected value position.
function tyIsNever(ty: Ty): Pred {
  return match ty {
    TNamed("Never") => Yes,
    _ => No,
  }
}

/// Generic parameter names are syntax-validated by the parser but intentionally
/// erased from the compact AST today. Preserve sound contextual behavior for
/// the conventional single-letter parameters (`T`, `U`, `A`, …) instead of
/// incorrectly treating each as an unrelated nominal type.
function isErasedGeneric(t: Ty): Pred {
  return match t {
    TVar(_) => Yes,
    TNamed(name) => if (string.length(of: name) == 1
      && util.isUpperIdent(name: name) == Yes) {
      produce Yes
    } else {
      produce No
    },
    _ => No,
  }
}

function tyEqConcrete(a: Ty, b: Ty): Pred {
  return match a {
    THole => Yes,
    TInt => match b { TInt => Yes, THole => Yes, _ => No },
    TBool => match b { TBool => Yes, THole => Yes, _ => No },
    TStr => match b { TStr => Yes, THole => Yes, _ => No },
    TFloat => match b { TFloat => Yes, THole => Yes, _ => No },
    TUnit => match b { TUnit => Yes, THole => Yes, _ => No },
    TModule(path: ap) => match b {
      TModule(path: bp) => if (ap == bp) { produce Yes } else { produce No },
      THole => Yes,
      _ => No,
    },
    TNamed(n) => match b {
      TNamed(m) => namedTyCompatible(expected: n, actual: m),
      TApplied(name: m, args: _) => namedTyCompatible(expected: n, actual: m),
      THole => Yes,
      _ => No,
    },
    TVar(_) => Yes,
    TApplied(name: an, args: aa) => match b {
      TApplied(name: bn, args: ba) => if (namedTyCompatible(
        expected: an,
        actual: bn,
      ) == Yes) {
        produce tyListsEq(a: aa, b: ba)
      } else {
        produce No
      },
      TNamed(bn) => namedTyCompatible(expected: an, actual: bn),
      THole => Yes,
      _ => No,
    },
    TOption(item: ai) => match b {
      TOption(item: bi) => tyEq(a: ai, b: bi),
      THole => Yes,
      _ => No,
    },
    TResult(ok: ao, err: ae) => match b {
      TResult(ok: bo, err: be) => if (tyEq(a: ao, b: bo) == Yes) {
        produce tyEq(a: ae, b: be)
      } else {
        produce No
      },
      TAsyncResult(ok: bo, err: be) => if (tyEq(a: ao, b: bo) == Yes) {
        produce tyEq(a: ae, b: be)
      } else {
        produce No
      },
      THole => Yes,
      _ => No,
    },
    TAsyncResult(ok: ao, err: ae) => match b {
      TAsyncResult(ok: bo, err: be) => if (tyEq(a: ao, b: bo) == Yes) {
        produce tyEq(a: ae, b: be)
      } else {
        produce No
      },
      TResult(ok: bo, err: be) => if (tyEq(a: ao, b: bo) == Yes) {
        produce tyEq(a: ae, b: be)
      } else {
        produce No
      },
      THole => Yes,
      _ => No,
    },
    TList(item: ai) => match b {
      TList(item: bi) => tyEq(a: ai, b: bi),
      THole => Yes,
      _ => No,
    },
    TRecord(names: an, fields: af) => match b {
      TRecord(names: bn, fields: bf) => recordTyEq(
        aNames: an,
        aFields: af,
        bNames: bn,
        bFields: bf,
      ),
      THole => Yes,
      _ => No,
    },
    TFun(labels: _, params: ap, ret: ar) => match b {
      // Call labels belong to the declaration protocol, not the first-class
      // function value type. `(T, T) => U` therefore accepts a named function
      // such as `string.compare(left:, right:)`.
      TFun(labels: _, params: bp, ret: br) => if (tyListsEq(a: ap, b: bp) == Yes) {
        produce tyEq(a: ar, b: br)
      } else {
        produce No
      },
      THole => Yes,
      _ => No,
    },
  }
}

function namedTyCompatible(expected: String, actual: String): Pred {
  if (expected == actual) {
    return Yes
  } else if (nominalIsQualified(name: expected) == Yes
    && nominalIsQualified(name: actual) == Yes) {
    // Two fully resolved imported names are equal only when their defining
    // module and source name agree. This is the nominal boundary that the old
    // short-name representation lost.
    return No
  } else if (nominalSourceName(name: expected) == nominalSourceName(name: actual)) {
    // Source annotations and local named imports remain spelled `Config` and
    // are resolved contextually against an imported `module::Config` value.
    return Yes
  } else if ((expected == "Result" || expected == "AsyncResult")
    && (actual == "Ok" || actual == "Err")) {
    return Yes
  } else if ((actual == "Result" || actual == "AsyncResult")
    && (expected == "Ok" || expected == "Err")) {
    return Yes
  } else if (expected == "Option" && (actual == "Some" || actual == "None")) {
    return Yes
  } else if (actual == "Option" && (expected == "Some" || expected == "None")) {
    return Yes
  } else {
    return No
  }
}

function nominalIsQualified(name: String): Pred {
  return util.contains(s: name, needle: "::")
}

function nominalSourceName(name: String): String {
  return nominalSourceNameGo(name: name, i: 0, start: 0)
}

function nominalSourceNameGo(name: String, i: Int, start: Int): String {
  let n = string.length(of: name)
  if (!(i < n)) {
    return string.slice(of: name, from: start, to: n)
  } else {
    let next = match i + 1 { Ok(value) => value, Err(_) => n }
    if (next < n && util.charAt(s: name, i: i) == ":"
      && util.charAt(s: name, i: next) == ":") {
      let after = match next + 1 { Ok(value) => value, Err(_) => n }
      return nominalSourceNameGo(name: name, i: after, start: after)
    } else {
      return nominalSourceNameGo(name: name, i: next, start: start)
    }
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

function tyListsEq(a: List<Ty>, b: List<Ty>): Pred {
  return match a {
    [] => match b { [] => Yes, _ => No },
    [ah, ...at] => match b {
      [bh, ...bt] => if (tyEq(a: ah, b: bh) == Yes) {
        produce tyListsEq(a: at, b: bt)
      } else {
        produce No
      },
      _ => No,
    },
  }
}

function recordTyEq(
  aNames: List<String>,
  aFields: List<Ty>,
  bNames: List<String>,
  bFields: List<Ty>,
): Pred {
  if (stringListsEq(a: aNames, b: bNames) == Yes) {
    return tyListsEq(a: aFields, b: bFields)
  } else {
    return No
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
    TVar(name) => name,
    TApplied(name: name, args: _) => nominalSourceName(name: name),
    TOption(item: _) => "Option",
    TResult(ok: _, err: _) => "Result",
    TAsyncResult(ok: _, err: _) => "AsyncResult",
    TList(item: _) => "List",
    TRecord(names: _, fields: _) => "Record",
    TFun(labels: _, params: _, ret: _) => "function",
  }
}

function lookupTy(tenv: TypeEnv, name: String): Ty {
  return lookupTyBinds(binds: typeBindsForName(tenv: tenv, name: name), name: name)
}

function lookupTyBinds(binds: List<TypeBind>, name: String): Ty {
  return lookupTyBindNative(binds: binds, name: name, fallback: THole)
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

function typeBindBucket(name: String): TypeBindBucket {
  // These boundaries are one-byte ASCII letters, so lexicographic partitioning
  // is determined entirely by the first UTF-8 byte. Reading it directly avoids
  // running the portable collection-based string comparator on every lookup.
  let first = string.firstUtf8Byte(of: name)
  if (first < 97) {
    return SymbolTypeBinds
  } else if (first < 106) {
    return AToITypeBinds
  } else if (first < 115) {
    return JToRTypeBinds
  } else {
    return SToZTypeBinds
  }
}

function typeBindsForName(tenv: TypeEnv, name: String): List<TypeBind> {
  return match typeBindBucket(name: name) {
    SymbolTypeBinds => tenv.symbolBinds,
    AToITypeBinds => tenv.aToIBinds,
    JToRTypeBinds => tenv.jToRBinds,
    SToZTypeBinds => tenv.sToZBinds,
  }
}

function isUndeterminedParamIn(binds: List<TypeBind>, name: String): Pred {
  return if (lookupUndeterminedBindNative(
    binds: binds,
    name: name,
    fallback: false,
  )) {
    produce Yes
  } else {
    produce No
  }
}

function bindTy(tenv: TypeEnv, name: String, ty: Ty): TypeEnv {
  return bindTyKnown(tenv: tenv, name: name, ty: ty, known: KUnknown)
}

function markHasOperators(tenv: TypeEnv): TypeEnv {
  return TypeEnv(
    symbolBinds: tenv.symbolBinds,
    aToIBinds: tenv.aToIBinds,
    jToRBinds: tenv.jToRBinds,
    sToZBinds: tenv.sToZBinds,
    shadowsInt: tenv.shadowsInt,
    hasOperators: true,
  )
}

function bindTyKnown(tenv: TypeEnv, name: String, ty: Ty, known: Known): TypeEnv {
  return bindTyState(
    tenv: tenv,
    name: name,
    ty: ty,
    known: known,
    undeterminedParam: false,
  )
}

function bindTyState(
  tenv: TypeEnv,
  name: String,
  ty: Ty,
  known: Known,
  undeterminedParam: Bool,
): TypeEnv {
  let binding = TypeBind(
    name: name,
    ty: ty,
    known: known,
    undeterminedParam: undeterminedParam,
  )
  return match typeBindBucket(name: name) {
    SymbolTypeBinds => TypeEnv(
      symbolBinds: list.prepend(item: binding, onto: tenv.symbolBinds),
      aToIBinds: tenv.aToIBinds,
      jToRBinds: tenv.jToRBinds,
      sToZBinds: tenv.sToZBinds,
      shadowsInt: tenv.shadowsInt,
      hasOperators: tenv.hasOperators,
    ),
    AToITypeBinds => TypeEnv(
      symbolBinds: tenv.symbolBinds,
      aToIBinds: list.prepend(item: binding, onto: tenv.aToIBinds),
      jToRBinds: tenv.jToRBinds,
      sToZBinds: tenv.sToZBinds,
      shadowsInt: tenv.shadowsInt,
      hasOperators: tenv.hasOperators,
    ),
    JToRTypeBinds => TypeEnv(
      symbolBinds: tenv.symbolBinds,
      aToIBinds: tenv.aToIBinds,
      jToRBinds: list.prepend(item: binding, onto: tenv.jToRBinds),
      sToZBinds: tenv.sToZBinds,
      shadowsInt: tenv.shadowsInt,
      hasOperators: tenv.hasOperators,
    ),
    SToZTypeBinds => TypeEnv(
      symbolBinds: tenv.symbolBinds,
      aToIBinds: tenv.aToIBinds,
      jToRBinds: tenv.jToRBinds,
      sToZBinds: list.prepend(item: binding, onto: tenv.sToZBinds),
      shadowsInt: tenv.shadowsInt,
      hasOperators: tenv.hasOperators,
    ),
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
    TFun(labels: _, params: expectedParams, ret: _) => bindParamTysAgainst(
      params: params,
      expectedParams: expectedParams,
      tenv: tenv,
    ),
    _ => bindParamTys(params: params, tenv: tenv),
  }
}

function bindParamTysAgainst(
  params: List<Param>,
  expectedParams: List<Ty>,
  tenv: TypeEnv,
): TypeEnv {
  return match params {
    [] => tenv,
    [param, ...paramRest] => match expectedParams {
      [] => bindParamTys(params: params, tenv: tenv),
      [expectedTy, ...expectedRest] => {
        let contextualTy = match param.ty {
          TEHole => expectedTy,
          _ => teToTy(te: param.ty),
        }
        let next = bindTyState(
          tenv: tenv,
          name: param.name,
          ty: contextualTy,
          known: KUnknown,
          undeterminedParam: match contextualTy { THole => true, _ => false },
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
    undeterminedParam: match param.ty { TEHole => true, _ => false },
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
function teToTyInEnv(te: TypeExpr, tenv: TypeEnv): Ty {
  return match te {
    TENamed(name: "Int", args: _, linear: _) => if (tenv.shadowsInt) {
      produce TNamed("Int")
    } else {
      produce TInt
    },
    _ => teToTy(te: te),
  }
}

/// Reject lowercase named-import items (functions must be called qualified).
function checkNamedImports(imports: List<Import>, diags: List<Diagnostic>): List<Diagnostic> {
  return match imports {
    [] => diags,
    [imp, ...rest] => match imp {
      ImpNamed(path: _, items: items, span: span) => checkNamedImports(
        imports: rest,
        diags: checkNamedItems(items: items, span: span, diags: diags),
      ),
      _ => checkNamedImports(imports: rest, diags: diags),
    },
  }
}

function checkPrivateConstructorImports(
  imports: List<Import>,
  functions: List<ImportedFunction>,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match imports {
    [] => diags,
    [imp, ...rest] => match imp {
      ImpNamed(path: path, items: items, span: span) => checkPrivateConstructorImports(
        imports: rest,
        functions: functions,
        diags: checkPrivateConstructorImportItems(
          items: items,
          moduleAlias: "__uno_protocol_home_" + moduleAliasFromPath(path: path),
          importPath: path,
          functions: functions,
          span: span,
          diags: diags,
        ),
      ),
      _ => checkPrivateConstructorImports(
        imports: rest,
        functions: functions,
        diags: diags,
      ),
    },
  }
}

function checkPrivateConstructorImportItems(
  items: List<ImportItem>,
  moduleAlias: String,
  importPath: String,
  functions: List<ImportedFunction>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match items {
    [] => diags,
    [item, ...rest] => {
      let hidden = if (item.isType) {
        produce No
      } else if ((importPath == "uno:set" && item.name == "Set")
        || (importPath == "uno:dict" && item.name == "Dict")) {
        produce Yes
      } else {
        produce importedConstructorIsPrivate(
          functions: functions,
          moduleAlias: moduleAlias,
          name: item.name,
        )
      }
      let next = if (hidden == Yes) {
        produce privateConstructorDiagnostic(
          name: item.name,
          span: span,
          diags: diags,
        )
      } else {
        produce diags
      }
      produce checkPrivateConstructorImportItems(
        items: rest,
        moduleAlias: moduleAlias,
        importPath: importPath,
        functions: functions,
        span: span,
        diags: next,
      )
    },
  }
}

function importedConstructorIsPrivate(
  functions: List<ImportedFunction>,
  moduleAlias: String,
  name: String,
): Pred {
  return match functions {
    [] => No,
    [fn, ...rest] => if (fn.moduleAlias == moduleAlias && fn.name == name
      && fn.isConstructor && match fn.privateFields { [] => false, _ => true }) {
      produce Yes
    } else {
      produce importedConstructorIsPrivate(
        functions: rest,
        moduleAlias: moduleAlias,
        name: name,
      )
    },
  }
}

function checkNamedItems(
  items: List<ImportItem>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match items {
    [] => diags,
    [item, ...rest] => {
      let next = if (util.isUpperIdent(name: item.name) == Yes) {
        produce diags
      } else {
        produce list.append(
          item: diag.errorHint(
            code: "E0023",
            span: span,
            message: "named import items must be types or constructors (uppercase names)",
            hint: "functions are called qualified, e.g. `mod.fn(...)`; they cannot be imported by name",
          ),
          onto: diags,
        )
      }
      produce checkNamedItems(items: rest, span: span, diags: next)
    },
  }
}

function preludeEnv(env: Env): Env {
  // Common constructors / builtins visible without import.
  return bindMany(
    names: [
      "true", "false", "void", "None", "Some", "Ok", "Err",
      "Less", "Equal", "Greater", "Equal", "Keep", "Drop",
      "Never", "Printed", "Written", "Overflow", "DivisionByZero",
    ],
    env: env,
  )
}

function preludeTypeEnv(tenv: TypeEnv): TypeEnv {
  return bindTy(
    tenv: bindTy(
      tenv: tenv,
      name: "Overflow",
      ty: TNamed("ArithError"),
    ),
    name: "DivisionByZero",
    ty: TNamed("ArithError"),
  )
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
    typeNames: env.typeNames,
  )
}

function bindTypeName(name: String, env: Env): Env {
  return Env(
    names: env.names,
    typeNames: list.prepend(item: name, onto: env.typeNames),
  )
}

function isBound(name: String, env: Env): Pred {
  return match list.find(in: env.names, item: name) {
    Some(_) => Yes,
    None => No,
  }
}

function isTypeBound(name: String, env: Env): Pred {
  return match list.find(in: env.typeNames, item: name) {
    Some(_) => Yes,
    None => isBound(name: name, env: env),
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
    [item, ...rest] => if (item.isType) {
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
    DTypeSubset(name: name, linear: _, generics: _, constructors: _, parent: _, exported: _, span: _) =>
      bind(name: name, env: env),
    DType(name: name, linear: _, generics: _, ctors: ctors, exported: _, span: _) => bindCtors(
      ctors: ctors,
      env: bind(name: name, env: env),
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
            exported: false,
            isAsync: false,
            span: _,
          ) => if (callback.threaded && threadHostFunctionSafe(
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
          exported: false,
          isAsync: false,
          span: _,
        )) => if (threadHostParamsSafe(params: params, decls: decls) == Yes
          && threadHostTypeSafe(ty: ret, decls: decls) == Yes
          && threadHostExprsSafe(expressions: body, decls: decls, visiting: []) == Yes) {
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
    TENamed(name: "Int", args: [], linear: false) => Yes,
    TENamed(name: "Bool", args: [], linear: false) => Yes,
    TENamed(name: "Float", args: [], linear: false) => Yes,
    TENamed(name: "Never", args: [], linear: false) => Yes,
    TENamed(name: name, args: [], linear: false) =>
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
      && !foreignType.linear && !foreignType.storage) {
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
): Pred {
  return match expressions {
    [] => Yes,
    [expression, ...rest] => if (threadHostExprSafe(
      expression: expression,
      decls: decls,
      visiting: visiting,
    ) == Yes) {
      produce threadHostExprsSafe(
        expressions: rest,
        decls: decls,
        visiting: visiting,
      )
    } else {
      produce No
    },
  }
}

function threadHostExprSafe(
  expression: Expr,
  decls: List<Decl>,
  visiting: List<String>,
): Pred {
  return match expression {
    EInt(_, _) | EBool(_, _) => Yes,
    EVar(name, _) => threadHostValueNameSafe(name: name, decls: decls),
    ECall(callee, _, arguments, _) => match callee {
      EVar(name, _) => if (threadHostCallSafe(
        name: name,
        decls: decls,
        visiting: visiting,
      ) == Yes) {
        produce threadHostExprsSafe(
          expressions: arguments,
          decls: decls,
          visiting: visiting,
        )
      } else {
        produce No
      },
      _ => No,
    },
    EBinary(op, left, right, _) => match op {
      OpEq | OpNe | OpLt | OpLe | OpGt | OpGe | OpAnd | OpOr =>
        if (threadHostExprSafe(expression: left, decls: decls, visiting: visiting) == Yes) {
          produce threadHostExprSafe(expression: right, decls: decls, visiting: visiting)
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
      ),
      _ => No,
    },
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => if (
      threadHostExprSafe(expression: storage, decls: decls, visiting: visiting) == Yes
    ) {
      produce threadHostExprSafe(expression: offset, decls: decls, visiting: visiting)
    } else {
      produce No
    },
    EIf(condition, thenItems, elseItems, _) => if (
      threadHostExprSafe(expression: condition, decls: decls, visiting: visiting) == Yes
      && threadHostExprsSafe(expressions: thenItems, decls: decls, visiting: visiting) == Yes
    ) {
      produce threadHostExprsSafe(expressions: elseItems, decls: decls, visiting: visiting)
    } else {
      produce No
    },
    ETernary(condition, thenExpression, elseExpression, _) => if (
      threadHostExprSafe(expression: condition, decls: decls, visiting: visiting) == Yes
      && threadHostExprSafe(expression: thenExpression, decls: decls, visiting: visiting) == Yes
    ) {
      produce threadHostExprSafe(
        expression: elseExpression,
        decls: decls,
        visiting: visiting,
      )
    } else {
      produce No
    },
    EBlock(items, _) => threadHostExprsSafe(
      expressions: items,
      decls: decls,
      visiting: visiting,
    ),
    ELet(_, _, annotation, value, _) => if (threadHostOptionalLocalTypeSafe(
      ty: annotation,
      decls: decls,
    ) == Yes) {
      produce threadHostExprSafe(expression: value, decls: decls, visiting: visiting)
    } else {
      produce No
    },
    EField(base, "value", _) => threadHostExprSafe(
      expression: base,
      decls: decls,
      visiting: visiting,
    ),
    EReturn(inner, _) | EProduce(inner, _) => threadHostExprSafe(
      expression: inner,
      decls: decls,
      visiting: visiting,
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
    ECall(callee: EVar(name: name, span: _), argLabels: _, argVals: arguments, span: _) => {
      let withArguments = threadHostExprsDependencies(
        expressions: arguments,
        decls: decls,
        acc: acc,
      )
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

function threadHostValueNameSafe(name: String, decls: List<Decl>): Pred {
  return match decls {
    [] => Yes,
    [decl, ...rest] => match decl {
      DLet(name: found, linear: _, ty: _, value: _, exported: _, span: _) => if (
        found == name
      ) { produce No } else { produce threadHostValueNameSafe(name: name, decls: rest) },
      DType(name: _, linear: _, generics: _, ctors: ctors, exported: _, span: _) => if (
        ctorListHasName(name: name, ctors: ctors) == Yes
      ) { produce No } else { produce threadHostValueNameSafe(name: name, decls: rest) },
      _ => threadHostValueNameSafe(name: name, decls: rest),
    },
  }
}

function ctorListHasName(name: String, ctors: List<Ctor>): Pred {
  return match ctors {
    [] => No,
    [ctor, ...rest] => {
      let found = match ctor {
        CtorNullary(value) => value,
        CtorPayload(value, _) => value,
        CtorShape(value, _) => value,
      }
      produce if (found == name) {
        produce Yes
      } else {
        produce ctorListHasName(name: name, ctors: rest)
      }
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
      exported: false,
      isAsync: false,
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
      let checkedParams = checkParamsTypes(params: params, env: lawEnv, diags: diags)
      produce checkExpr(
        e: claim,
        env: lawEnv,
        tenv: lawTenv,
        expected: TBool,
        diags: checkedParams,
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
    DFunction(name: name, generics: generics, params: params, ret: ret, body: body, exported: exported, isAsync: isAsync, span: span) => {
      let env1 = bindParams(params: params, env: bindMany(names: generics, env: env))
      let declaredReturn = teToTy(te: ret)
      let tenv1 = bindTy(
        tenv: bindParamTys(params: params, tenv: tenv),
        name: "__uno_enclosing_return_type",
        ty: declaredReturn,
      )
      let d0 = checkFunctionShape(
        name: name,
        params: params,
        ret: ret,
        body: body,
        exported: exported,
        span: span,
        diags: diags,
      )
      let dAsync = checkAsyncReturn(
        isAsync: isAsync,
        declared: declaredReturn,
        span: span,
        diags: d0,
      )
      let dInferredProp = match ret {
        TEHole => match synthLast(items: body, tenv: tenv1) {
          TBool => if (name == "toBool" || name == "eq" || name == "lt"
            || name == "le" || name == "gt" || name == "ge" || name == "has"
            || name == "contains") {
            produce dAsync
          } else {
            produce list.append(
              item: diag.errorHint(
                code: "E0410",
                span: span,
                message: "function must not return a pure proposition",
                hint: "return domain data instead of Bool",
              ),
              onto: dAsync,
            )
          },
          _ => dAsync,
        },
        _ => dAsync,
      }
      let dParams = checkParamsTypes(params: params, env: env1, diags: dInferredProp)
      let d1 = checkTypeExpr(ty: ret, span: span, env: env1, diags: dParams)
      // Async functions expose AsyncResult<T,E>, but their body returns the
      // immediate Result<T,E> that the scheduler will wrap.
      let expected = if (isAsync) {
        produce match declaredReturn {
          TAsyncResult(ok: ok, err: err) => TResult(ok: ok, err: err),
          _ => TResult(ok: declaredReturn, err: THole),
        }
      } else {
        produce declaredReturn
      }
      produce checkExprs(
        items: body,
        env: env1,
        tenv: tenv1,
        expected: expected,
        diags: d1,
      )
    },
    DLet(name: _, linear: _, ty: ty, value: value, exported: exported, span: span) => {
      let d1 = match ty {
        None => diags,
        Some(t) => checkTypeExpr(ty: t, span: span, env: env, diags: diags),
      }
      let expected = match ty {
        None => THole,
        Some(t) => teToTy(te: t),
      }
      let d2 = checkValueExprShape(
        e: value,
        tenv: tenv,
        diags: requireValueExpr(e: value, diags: d1),
      )
      let d3 = checkExpr(
        e: value,
        env: env,
        tenv: tenv,
        expected: expected,
        diags: d2,
      )
      let inferred = synthExpr(e: value, tenv: tenv)
      produce if (exported && containsAnonymousRecord(t: inferred) == Yes) {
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
        env: bindMany(names: generics, env: env),
        diags: diags,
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
      diags: diags,
    ),
    DType(name: _, linear: _, generics: generics, ctors: ctors, exported: _, span: span) => checkCtors(
      ctors: ctors,
      span: span,
      env: bindMany(names: generics, env: env),
      diags: checkTypeDeclShape(ctors: ctors, span: span, diags: diags),
    ),
    DExtern(path: _, fns: fns, span: _) => checkExternFns(fns: fns, env: env, diags: diags),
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
      diags: diags,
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
        e: EMatch(
          scrut: scrut,
          pats: proofPatterns(arms: arms),
          guards: proofGuards(arms: arms),
          bodies: proofBodies(arms: arms, span: span),
          span: span,
        ),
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
    ECall(callee: callee, argLabels: _, argVals: argVals, span: span) => match callee {
      EVar(name: _, span: _) | EField(base: EVar(name: _, span: _), name: _, span: _) =>
        checkProofArgumentExprs(values: argVals, env: env, tenv: tenv, diags: diags),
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

function proofPatterns(arms: List<ProofArm>): List<Pattern> {
  return match arms {
    [] => [],
    [arm, ...rest] => list.prepend(
      item: arm.pattern,
      onto: proofPatterns(arms: rest),
    ),
  }
}

function proofGuards(arms: List<ProofArm>): List<Option<Expr>> {
  return match arms {
    [] => [],
    [_, ...rest] => list.prepend(item: None, onto: proofGuards(arms: rest)),
  }
}

function proofBodies(arms: List<ProofArm>, span: Span): List<Expr> {
  return match arms {
    [] => [],
    [_, ...rest] => list.prepend(
      item: EBool(value: true, span: span),
      onto: proofBodies(arms: rest, span: span),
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
  isAsync: Bool,
  declared: Ty,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  if (!isAsync) {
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
    TRecord(names: parentConstructors, fields: _) => checkSubsetConstructors(
      subset: name,
      constructors: constructors,
      parent: parent,
      parentConstructors: parentConstructors,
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

function checkFunctionShape(
  name: String,
  params: List<Param>,
  ret: TypeExpr,
  body: List<Expr>,
  exported: Bool,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  let d0 = checkResultErrorType(
    ret: ret,
    span: span,
    diags: checkStatementProduces(items: body, diags: diags),
  )
  let d1 = match ret {
    TENamed(name: "Bool", args: _, linear: _) => if (name == "toBool" || name == "eq"
      || name == "lt" || name == "le" || name == "gt" || name == "ge"
      || name == "has" || name == "contains") {
      produce d0
    } else {
      produce list.append(
        item: diag.errorHint(
          code: "E0410",
          span: span,
          message: "function must not return a pure proposition",
          hint: "return domain data instead of Bool",
        ),
        onto: d0,
      )
    },
    _ => d0,
  }
  // A nullary function is observably different from a module value: each
  // invocation may explicitly allocate a fresh capability (uno:identity),
  // read a clock, or perform another declared operation. The call syntax
  // already represents that distinction honestly, so rejecting it forced
  // effectful APIs into non-callable exported closure values.
  let d2 = d1
  let d3 = if (exported && name == "main") {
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
    EMatch(scrut: _, pats: _, guards: _, bodies: bodies, span: _) => allExprsReturn(items: bodies),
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

function requireValueExpr(e: Expr, diags: List<Diagnostic>): List<Diagnostic> {
  return match e {
    EIf(cond: _, thenItems: _, elseItems: [], span: span) => list.append(
      item: diag.errorHint(
        code: "E0401",
        span: span,
        message: "`if` used as a value must have an `else` branch",
        hint: "add an else branch with the same type",
      ),
      onto: diags,
    ),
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
      let genericEnv = bindMany(names: f.generics, env: env)
      let d1 = checkTypeExpr(ty: f.ret, span: f.span, env: genericEnv, diags: diags)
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
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match operations {
    [] => {
      let lifecycle = if (functionType.linear) {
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
        diags: shape,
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
    [Param(name: _, ty: TENamed(name: raw, args: [], linear: false), span: _)] =>
      if (functionType.linear
        && externVoidPointerTypeNamed(types: types, name: raw) == Yes
        && match mappings { [] => true, _ => false }
        && match signature.ret {
          TENamed(name: found, args: [], linear: true) => found == functionType.local,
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
      let borrow = if (functionType.linear) {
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
    [Param(name: _, ty: TENamed(name: found, args: [], linear: true), span: _)] =>
      if (functionType.linear && found == functionType.local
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
      let storageChecked = if (foreignType.storage && (!foreignType.linear
        || foreignType.exported || match foreignType.carrier { Some(_) => true, None => false })) {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: foreignType.span,
            message: "external storage must be private, linear, and must not have an Int carrier",
          ),
          onto: diags,
        )
      } else if (foreignType.view && (foreignType.linear || foreignType.exported
        || foreignType.storage || !foreignType.dynamic
        || match foreignType.carrier { Some(_) => true, None => false })) {
        produce list.append(
          item: diag.error(
            code: "E0503",
            span: foreignType.span,
            message: "external views must be private, non-linear, dynamic, and must not have an Int carrier",
          ),
          onto: diags,
        )
      } else if (!foreignType.storage && !foreignType.view
        && match foreignType.operations { [] => false, _ => true }) {
        produce if (foreignType.linear) {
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
      let carrierChecked = if (foreignType.linear && match foreignType.carrier {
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
      let operationsChecked = if (foreignType.storage) {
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
      } else if (foreignType.view) {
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
      let ownerChecked = if (!foreignType.storage || foreignType.dynamic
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
        TENamed(name: name, args: [], linear: false) => if (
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
        TENamed(name: "Bool", args: [], linear: false) => true,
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
    TENamed(name: leftName, args: [], linear: false) => match right {
      TENamed(name: rightName, args: [], linear: false) => match externRawForeignName(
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
    TENamed(name: owner, args: [], linear: false) => if (owner == view.local) {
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
          Param(name: _, ty: TENamed(name: "Int", args: [], linear: false), span: _),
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
      view.mutableView && externStorageReturnsVoid(ty: fn.ret) == Yes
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
            Param(name: _, ty: TENamed(name: "Int", args: [], linear: false), span: _),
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
        ty: TENamed(name: source, args: [], linear: false),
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
    TENamed(name: name, args: [], linear: false) => externCarrierNamed(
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
    ExternStorageZeroed(signature: signature) => if (storage.dynamic) {
      produce match signature.params {
        [Param(name: _, ty: TENamed(name: "Int", args: [], linear: false), span: _)] =>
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
          TENamed(name: name, args: [], linear: false) =>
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
          ret: TENamed(name: name, args: [], linear: true),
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
      TENamed(name: found, args: [], linear: true) => if (found == name) { produce Yes } else { produce No },
      _ => No,
    },
    _ => Yes,
  }
}

function externStorageSetOwnedElement(params: List<Param>, name: String): Pred {
  return match params {
    [_, Param(name: _, ty: TENamed(name: found, args: [], linear: true), span: _)] =>
      if (found == name) { produce Yes } else { produce No },
    [_, _, Param(name: _, ty: TENamed(name: found, args: [], linear: true), span: _)] =>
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
      Param(name: _, ty: TENamed(name: "Int", args: [], linear: false), span: _),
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
      Param(name: _, ty: TENamed(name: "Int", args: [], linear: false), span: _),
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
    TENamed(name: "Int", args: [], linear: false) => Yes,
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
    TENamed(name: name, args: [], linear: false) => if (name == storage.local) {
      produce Yes
    } else {
      produce No
    },
    _ => No,
  }
}

function externStorageOwnerType(ty: TypeExpr, storage: ExternType): Pred {
  return match ty {
    TENamed(name: name, args: [], linear: true) => if (name == storage.local) {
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
    TENamed(name: name, args: [], linear: true) => externLinearOpaqueTypeNamed(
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
      && foreignType.linear && !foreignType.storage) {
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
      && !foreignType.linear && !foreignType.storage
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
      && !foreignType.linear
      && !foreignType.storage
      && match foreignType.carrier { None => true, Some(_) => false }) {
      produce Yes
    } else {
      produce externVoidPointerTypeNamed(types: rest, name: name)
    },
  }
}

function externStorageSelectorMatches(
  operation: ExternStorageOperation,
  dynamic: Bool,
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
    ExternStorageTake(selector: selector, signature: _, parameters: _) => if (dynamic) {
      produce match selector { ExternStorageIndex => Yes, _ => No }
    } else {
      produce No
    },
  }
}

function externStorageSelectorKindMatches(
  selector: ExternStorageSelector,
  dynamic: Bool,
): Pred {
  return if (dynamic) {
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
        Some(functionType) => if (functionType.linear) {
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
      labels: paramLabels(params: rest),
      params: paramTypes(params: rest),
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
      let returnChecked = match returnType {
        None => abiChecked,
        Some(cType) => if (string.length(of: cType) == 0) {
          produce list.append(
            item: diag.error(
              code: "E0503",
              span: fn.span,
              message: "POSIX extern C return type must not be empty",
            ),
            onto: abiChecked,
          )
        } else {
          produce abiChecked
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
    TENamed(name: name, args: [], linear: false) => if (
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
      produce if (!foreignType.linear && !foreignType.storage && !foreignType.view) {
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
    TENamed(name: name, args: [], linear: false) => {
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
            TRecord(names: [_], fields: _) => match shape {
              TRecord(names: wantedNames, fields: wantedTypes) => checkExternPodFields(
                wantedNames: wantedNames,
                wantedTypes: wantedTypes,
                mappings: mappings,
                seen: [],
                span: outputSpan,
                diags: nonEmpty,
              ),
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

function checkExternPodFields(
  wantedNames: List<String>,
  wantedTypes: List<Ty>,
  mappings: List<ExternCPodField>,
  seen: List<String>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match mappings {
    [] => checkExternPodMissingFields(
      wantedNames: wantedNames,
      mappings: [],
      allMappings: [],
      span: span,
      diags: diags,
    ),
    _ => {
      let checked = checkExternPodMappings(
        mappings: mappings,
        wantedNames: wantedNames,
        wantedTypes: wantedTypes,
        seen: seen,
        span: span,
        diags: diags,
      )
      produce checkExternPodMissingFields(
        wantedNames: wantedNames,
        mappings: mappings,
        allMappings: mappings,
        span: span,
        diags: checked,
      )
    },
  }
}

function checkExternPodMappings(
  mappings: List<ExternCPodField>,
  wantedNames: List<String>,
  wantedTypes: List<Ty>,
  seen: List<String>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match mappings {
    [] => diags,
    [mapping, ...rest] => {
      let ExternCPodField(local: local, foreign: foreign, macro: macro, span: fieldSpan) = mapping
      let known = if (nameInEnv(name: local, names: wantedNames) == Yes) {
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
      let fieldType = podWantedType(
        wanted: local,
        names: wantedNames,
        types: wantedTypes,
      )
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
      produce checkExternPodMappings(
        mappings: rest,
        wantedNames: wantedNames,
        wantedTypes: wantedTypes,
        seen: list.prepend(item: local, onto: seen),
        span: span,
        diags: scalar,
      )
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

function podWantedType(wanted: String, names: List<String>, types: List<Ty>): Ty {
  return match names {
    [] => THole,
    [name, ...rest] => match types {
      [] => THole,
      [ty, ...typeRest] => if (name == wanted) {
        produce ty
      } else {
        produce podWantedType(wanted: wanted, names: rest, types: typeRest)
      },
    },
  }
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
    [foreignType, ...rest] => if (foreignType.local == name && !foreignType.storage) {
      produce Yes
    } else {
      produce externOpaqueTypeNamed(types: rest, name: name)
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
      let d2 = checkKeyTypeLegality(ty: p.ty, span: p.span, diags: d1)
      produce checkParamsTypes(params: rest, env: env, diags: d2)
    },
  }
}

function checkKeyTypeLegality(
  ty: TypeExpr,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match ty {
    TENamed(name: name, args: [key, ..._], linear: _) => if (name == "Dict" || name == "Set") {
      produce match key {
        TENamed(name: "Float", args: _, linear: _) => list.append(
          item: diag.errorHint(
            code: "E0811",
            span: span,
            message: "Dict/Set key type must be Int, UInt, String, or Bool, found `Float`",
            hint: "Float keys are rejected because NaN would poison lookup",
          ),
          onto: diags,
        ),
        _ => diags,
      }
    } else {
      produce diags
    },
    _ => diags,
  }
}

function checkTypeExpr(
  ty: TypeExpr,
  span: Span,
  env: Env,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match ty {
    TEHole => diags,
    TEVoid => diags,
    TERecord(names: _, fields: fields) => checkTypeArgs(
      args: fields,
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
      // Built-in type names always ok; user types should be bound.
      let d1 = if (isBuiltinType(name: name) == Yes) {
        produce diags
      } else if (isTypeBound(name: name, env: env) == Yes) {
        produce diags
      } else {
        produce list.append(
          item: diag.error(
            code: "E0300",
            span: span,
            message: "unbound type `" + name + "`",
          ),
          onto: diags,
        )
      }
      produce checkTypeArgs(args: args, span: span, env: env, diags: d1)
    },
    TEFun(params: params, ret: ret) => {
      let d1 = checkTypeArgs(args: params, span: span, env: env, diags: diags)
      produce checkTypeExpr(ty: ret, span: span, env: env, diags: d1)
    },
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
    TRecord(names: _, fields: _) => Yes,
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
    TFun(labels: _, params: params, ret: ret) => if (
      typeListContainsAnonymousRecord(types: params) == Yes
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

function isBuiltinType(name: String): Pred {
  if (name == "Int" || name == "Float" || name == "String" || name == "Bool"
    || name == "List" || name == "Option" || name == "Result" || name == "Never"
    || name == "AsyncResult" || name == "UInt" || name == "U8" || name == "U16"
    || name == "U32" || name == "I32" || name == "Void" || name == "ArithError"
    || name == "ParseError" || name == "Utf8Error" || name == "IoError") {
    return Yes
  } else {
    return No
  }
}

/// Labels and values must be the same length; non-empty labels must be unique.
function checkCallLabels(
  labels: List<String>,
  vals: List<Expr>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  let nl = match list.length(of: labels) {
    Ok(v) => v,
    Err(_) => 0,
  }
  let nv = match list.length(of: vals) {
    Ok(v) => v,
    Err(_) => 0,
  }
  let d1 = if (nl == nv) {
    produce diags
  } else {
    produce list.append(
      item: diag.error(
        code: "E0710",
        span: span,
        message: "call argument labels/values length mismatch",
      ),
      onto: diags,
    )
  }
  return checkDupLabels(labels: labels, seen: [], span: span, diags: d1)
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

function checkDupLabels(
  labels: List<String>,
  seen: List<String>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match labels {
    [] => diags,
    [lab, ...rest] => if (lab == "") {
      produce checkDupLabels(labels: rest, seen: seen, span: span, diags: diags)
    } else if (nameInEnv(name: lab, names: seen) == Yes) {
      produce checkDupLabels(
        labels: rest,
        seen: seen,
        span: span,
        diags: list.append(
          item: diag.error(
            code: "E0714",
            span: span,
            message: "duplicate argument label `" + lab + "`",
          ),
          onto: diags,
        ),
      )
    } else {
      produce checkDupLabels(
        labels: rest,
        seen: list.prepend(item: lab, onto: seen),
        span: span,
        diags: diags,
      )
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

function checkCallType(
  callee: Expr,
  labels: List<String>,
  vals: List<Expr>,
  env: Env,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match synthCallCallee(callee: callee, labels: labels, vals: vals, tenv: tenv) {
    TFun(labels: expectedLabels, params: expectedParams, ret: _) => {
      let extraChecked = checkExtraCallLabels(
        expectedLabels: expectedLabels,
        labels: labels,
        span: span,
        diags: diags,
      )
      let missingChecked = checkMissingCallLabels(
        expectedLabels: expectedLabels,
        labels: labels,
        vals: vals,
        span: span,
        diags: extraChecked,
      )
      produce checkCallArgsAgainst(
        expectedLabels: expectedLabels,
        expectedParams: expectedParams,
        labels: labels,
        vals: vals,
        env: env,
        tenv: tenv,
        span: span,
        diags: missingChecked,
      )
    },
    _ => checkExprs(
      items: vals,
      env: env,
      tenv: tenv,
      expected: THole,
      diags: diags,
    ),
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

/// `schema.shape` is the narrow contextual bridge between a heterogeneous
/// record of schemas and an existing nominal Uno shape. Ordinary generics
/// cannot express that field-wise relationship, so prove it here while all
/// source labels and the annotated `Schema<T>` are still available.
function checkSchemaShapeCall(
  callee: Expr,
  vals: List<Expr>,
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
      let shape = nominalShapeSchema(ty: target, tenv: tenv)
      return match shape {
        TRecord(names: wantedNames, fields: wantedFields) => match firstValue(values: vals) {
          Some(fieldsValue) => match fieldsValue {
            ERecord(names: actualNames, vals: actualValues, span: _) => {
              let checked = checkSchemaShapeFields(
                wantedNames: wantedNames,
                wantedFields: wantedFields,
                actualNames: actualNames,
                actualValues: actualValues,
                tenv: tenv,
                span: span,
                diags: diags,
              )
              produce checkSchemaShapeUnknownFields(
                actualNames: actualNames,
                wantedNames: wantedNames,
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
            message: "schema.shape target must be a local single-constructor shape type",
            hint: "define and export the schema in the same module as its type",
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
  return match ty {
    TNamed(name) => lookupTy(tenv: tenv, name: typeSchemaName(typeName: name)),
    TApplied(name: name, args: _) => lookupTy(
      tenv: tenv,
      name: typeSchemaName(typeName: name),
    ),
    _ => THole,
  }
}

function checkSchemaShapeFields(
  wantedNames: List<String>,
  wantedFields: List<Ty>,
  actualNames: List<String>,
  actualValues: List<Expr>,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match wantedNames {
    [] => diags,
    [wantedName, ...wantedNameRest] => match wantedFields {
      [] => diags,
      [wantedType, ...wantedTypeRest] => match findRecordValue(
        wanted: wantedName,
        names: actualNames,
        values: actualValues,
      ) {
        None => checkSchemaShapeFields(
          wantedNames: wantedNameRest,
          wantedFields: wantedTypeRest,
          actualNames: actualNames,
          actualValues: actualValues,
          tenv: tenv,
          span: span,
          diags: list.append(
            item: diag.error(
              code: "E0862",
              span: span,
              message: "schema.shape is missing field `" + wantedName + "`",
            ),
            onto: diags,
          ),
        ),
        Some(value) => {
          let actualType = fieldItemType(field: synthExpr(e: value, tenv: tenv))
          let checked = if (actualType == THole) {
            produce list.append(
              item: diag.error(
                code: "E0863",
                span: exprSpan(e: value),
                message: "field `" + wantedName + "` does not have a known Field<T> type",
              ),
              onto: diags,
            )
          } else if (tyEq(a: wantedType, b: actualType) == Yes) {
            produce diags
          } else {
            produce list.append(
              item: diag.error(
                code: "E0863",
                span: exprSpan(e: value),
                message: "descriptor for field `" + wantedName + "` produces `"
                  + tyName(t: actualType) + "`, expected `" + tyName(t: wantedType) + "`",
              ),
              onto: diags,
            )
          }
          produce checkSchemaShapeFields(
            wantedNames: wantedNameRest,
            wantedFields: wantedTypeRest,
            actualNames: actualNames,
            actualValues: actualValues,
            tenv: tenv,
            span: span,
            diags: checked,
          )
        },
      },
    },
  }
}

function checkSchemaShapeUnknownFields(
  actualNames: List<String>,
  wantedNames: List<String>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match actualNames {
    [] => diags,
    [name, ...rest] => checkSchemaShapeUnknownFields(
      actualNames: rest,
      wantedNames: wantedNames,
      span: span,
      diags: if (nameInList(names: wantedNames, name: name) == Yes) {
        produce diags
      } else {
        produce list.append(
          item: diag.error(
            code: "E0864",
            span: span,
            message: "schema.shape has unknown field `" + name + "`",
          ),
          onto: diags,
        )
      },
    ),
  }
}

function findRecordValue(
  wanted: String,
  names: List<String>,
  values: List<Expr>,
): Option<Expr> {
  return match names {
    [] => None,
    [name, ...nameRest] => match values {
      [] => None,
      [value, ...valueRest] => if (name == wanted) {
        produce Some(value)
      } else {
        produce findRecordValue(wanted: wanted, names: nameRest, values: valueRest)
      },
    },
  }
}

function firstValue(values: List<Expr>): Option<Expr> {
  return match values {
    [] => None,
    [value, ..._] => Some(value),
  }
}

function checkExtraCallLabels(
  expectedLabels: List<String>,
  labels: List<String>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match labels {
    [] => diags,
    [label, ...rest] => {
      let next = if (label == "" || nameInEnv(name: label, names: expectedLabels) == Yes) {
        produce diags
      } else {
        produce list.append(
          item: diag.error(
            code: "E0713",
            span: span,
            message: "unknown label `" + label + "` in call to function",
          ),
          onto: diags,
        )
      }
      produce checkExtraCallLabels(
        expectedLabels: expectedLabels,
        labels: rest,
        span: span,
        diags: next,
      )
    },
  }
}

function checkMissingCallLabels(
  expectedLabels: List<String>,
  labels: List<String>,
  vals: List<Expr>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match expectedLabels {
    [] => diags,
    [expected, ...rest] => {
      let next = if (expected == ""
        || callContainsLabel(expected: expected, labels: labels, vals: vals) == Yes) {
        produce diags
      } else {
        produce list.append(
          item: diag.error(
            code: "E0712",
            span: span,
            message: "missing label `" + expected + "` in call",
          ),
          onto: diags,
        )
      }
      produce checkMissingCallLabels(
        expectedLabels: rest,
        labels: labels,
        vals: vals,
        span: span,
        diags: next,
      )
    },
  }
}

function callContainsLabel(expected: String, labels: List<String>, vals: List<Expr>): Pred {
  return match labels {
    [] => No,
    [label, ...labelRest] => match vals {
      [] => No,
      [value, ...valueRest] => if (callLabelMatches(
        expected: expected,
        actual: label,
        value: value,
      ) == Yes) {
        produce Yes
      } else {
        produce callContainsLabel(
          expected: expected,
          labels: labelRest,
          vals: valueRest,
        )
      },
    },
  }
}

function checkCallArgsAgainst(
  expectedLabels: List<String>,
  expectedParams: List<Ty>,
  labels: List<String>,
  vals: List<Expr>,
  env: Env,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return checkCallArgsAgainstGo(
    expectedLabels: expectedLabels,
    expectedParams: expectedParams,
    labels: labels,
    vals: vals,
    used: [],
    env: env,
    tenv: tenv,
    span: span,
    diags: diags,
  )
}

type FoundCallArg = FoundCallArg(value: Expr, index: Int)

type GenericBinding = GenericBinding(name: String, ty: Ty)
type GenericInference = GenericInference(
  bindings: List<GenericBinding>,
  consistent: Bool,
)

function instantiateFunctionForCall(
  fnTy: Ty,
  labels: List<String>,
  vals: List<Expr>,
  tenv: TypeEnv,
): Ty {
  return match fnTy {
    TFun(labels: expectedLabels, params: params, ret: ret) => {
      let inferred = inferCallTypes(
        expectedLabels: expectedLabels,
        params: params,
        labels: labels,
        vals: vals,
        used: [],
        tenv: tenv,
        inference: GenericInference(bindings: [], consistent: true),
      )
      produce TFun(
        labels: expectedLabels,
        params: substituteTypes(types: params, bindings: inferred.bindings),
        ret: substituteType(ty: ret, bindings: inferred.bindings),
      )
    },
    _ => fnTy,
  }
}

/// Instantiate a pipeline stage with the implicit first argument before
/// checking its written arguments. Source-backed standard-library metadata
/// retains real generic variables, so the pipe subject must participate in
/// the same inference as an explicitly written first argument.
function instantiateFunctionForPipe(
  fnTy: Ty,
  subjectTy: Ty,
  labels: List<String>,
  vals: List<Expr>,
  tenv: TypeEnv,
): Ty {
  return match fnTy {
    TFun(labels: expectedLabels, params: params, ret: ret) => match expectedLabels {
      [] => fnTy,
      [_, ...remainingLabels] => match params {
        [] => fnTy,
        [subjectPattern, ...remainingParams] => {
          let seeded = inferTypeVariables(
            pattern: subjectPattern,
            actual: subjectTy,
            inference: GenericInference(bindings: [], consistent: true),
          )
          let inferred = inferCallTypes(
            expectedLabels: remainingLabels,
            params: remainingParams,
            labels: labels,
            vals: vals,
            used: [],
            tenv: tenv,
            inference: seeded,
          )
          produce TFun(
            labels: expectedLabels,
            params: substituteTypes(types: params, bindings: inferred.bindings),
            ret: substituteType(ty: ret, bindings: inferred.bindings),
          )
        },
      },
    },
    _ => fnTy,
  }
}

function inferCallTypes(
  expectedLabels: List<String>,
  params: List<Ty>,
  labels: List<String>,
  vals: List<Expr>,
  used: List<Int>,
  tenv: TypeEnv,
  inference: GenericInference,
): GenericInference {
  return match expectedLabels {
    [] => inference,
    [expectedLabel, ...labelRest] => match params {
      [] => inference,
      [param, ...paramRest] => match findCallArg(
        expected: expectedLabel,
        labels: labels,
        vals: vals,
        used: used,
        index: 0,
      ) {
        None => inferCallTypes(
          expectedLabels: labelRest,
          params: paramRest,
          labels: labels,
          vals: vals,
          used: used,
          tenv: tenv,
          inference: inference,
        ),
        Some(found) => {
          let contextualParam = substituteType(ty: param, bindings: inference.bindings)
          let actual = synthCallArgument(
            value: found.value,
            expected: contextualParam,
            tenv: tenv,
          )
          produce inferCallTypes(
            expectedLabels: labelRest,
            params: paramRest,
            labels: labels,
            vals: vals,
            used: list.prepend(item: found.index, onto: used),
            tenv: tenv,
            inference: inferTypeVariables(
              pattern: param,
              actual: actual,
              inference: inference,
            ),
          )
        },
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
      TFun(labels: labels, params: expectedParams, ret: _) => TFun(
        labels: labels,
        params: expectedParams,
        ret: synthExpr(
          e: body,
          tenv: bindParamTysExpected(params: params, expected: expected, tenv: tenv),
        ),
      ),
      _ => synthExpr(e: value, tenv: tenv),
    },
    _ => synthExpr(e: value, tenv: tenv),
  }
}

function inferTypeVariables(
  pattern: Ty,
  actual: Ty,
  inference: GenericInference,
): GenericInference {
  if (!inference.consistent || actual == THole) {
    return inference
  } else {
    return match pattern {
      TVar(name) => bindGenericInference(name: name, ty: actual, inference: inference),
      TApplied(name: expectedName, args: expectedArgs) => match actual {
        TApplied(name: actualName, args: actualArgs) => if (namedTyCompatible(
          expected: expectedName,
          actual: actualName,
        ) == Yes) {
          produce inferTypeVariableLists(
            patterns: expectedArgs,
            actuals: actualArgs,
            inference: inference,
          )
        } else {
          produce GenericInference(bindings: inference.bindings, consistent: false)
        },
        _ => inference,
      },
      TOption(item: expected) => match actual {
        TOption(item: found) => inferTypeVariables(
          pattern: expected,
          actual: found,
          inference: inference,
        ),
        _ => inference,
      },
      TResult(ok: expectedOk, err: expectedErr) => match actual {
        TResult(ok: actualOk, err: actualErr) | TAsyncResult(ok: actualOk, err: actualErr) =>
          inferTypeVariables(
            pattern: expectedErr,
            actual: actualErr,
            inference: inferTypeVariables(
              pattern: expectedOk,
              actual: actualOk,
              inference: inference,
            ),
          ),
        _ => inference,
      },
      TAsyncResult(ok: expectedOk, err: expectedErr) => match actual {
        TResult(ok: actualOk, err: actualErr) | TAsyncResult(ok: actualOk, err: actualErr) =>
          inferTypeVariables(
            pattern: expectedErr,
            actual: actualErr,
            inference: inferTypeVariables(
              pattern: expectedOk,
              actual: actualOk,
              inference: inference,
            ),
          ),
        _ => inference,
      },
      TList(item: expected) => match actual {
        TList(item: found) => inferTypeVariables(
          pattern: expected,
          actual: found,
          inference: inference,
        ),
        _ => inference,
      },
      TRecord(names: expectedNames, fields: expectedFields) => match actual {
        TRecord(names: actualNames, fields: actualFields) => if (
          stringListsEq(a: expectedNames, b: actualNames) == Yes
        ) {
          produce inferTypeVariableLists(
            patterns: expectedFields,
            actuals: actualFields,
            inference: inference,
          )
        } else {
          produce inference
        },
        _ => inference,
      },
      TFun(labels: _, params: expectedParams, ret: expectedRet) => match actual {
        TFun(labels: _, params: actualParams, ret: actualRet) => inferTypeVariables(
          pattern: expectedRet,
          actual: actualRet,
          inference: inferTypeVariableLists(
            patterns: expectedParams,
            actuals: actualParams,
            inference: inference,
          ),
        ),
        _ => inference,
      },
      _ => inference,
    }
  }
}

function inferTypeVariableLists(
  patterns: List<Ty>,
  actuals: List<Ty>,
  inference: GenericInference,
): GenericInference {
  return match patterns {
    [] => inference,
    [pattern, ...patternRest] => match actuals {
      [] => inference,
      [actual, ...actualRest] => inferTypeVariableLists(
        patterns: patternRest,
        actuals: actualRest,
        inference: inferTypeVariables(
          pattern: pattern,
          actual: actual,
          inference: inference,
        ),
      ),
    },
  }
}

function bindGenericInference(
  name: String,
  ty: Ty,
  inference: GenericInference,
): GenericInference {
  return match lookupGenericBinding(name: name, bindings: inference.bindings) {
    None => GenericInference(
      bindings: list.prepend(
        item: GenericBinding(name: name, ty: ty),
        onto: inference.bindings,
      ),
      consistent: inference.consistent,
    ),
    Some(previous) => GenericInference(
      bindings: inference.bindings,
      consistent: tyEq(a: previous, b: ty) == Yes,
    ),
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

function substituteType(ty: Ty, bindings: List<GenericBinding>): Ty {
  return match ty {
    TVar(name) => match lookupGenericBinding(name: name, bindings: bindings) {
      Some(found) => found,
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
    TRecord(names: names, fields: fields) => TRecord(
      names: names,
      fields: substituteTypes(types: fields, bindings: bindings),
    ),
    TFun(labels: labels, params: params, ret: ret) => TFun(
      labels: labels,
      params: substituteTypes(types: params, bindings: bindings),
      ret: substituteType(ty: ret, bindings: bindings),
    ),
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

function findCallArg(
  expected: String,
  labels: List<String>,
  vals: List<Expr>,
  used: List<Int>,
  index: Int,
): Option<FoundCallArg> {
  return match findExactCallArg(
    expected: expected,
    labels: labels,
    vals: vals,
    used: used,
    index: index,
  ) {
    Some(found) => Some(found),
    None => findPositionalCallArg(labels: labels, vals: vals, used: used, index: 0),
  }
}

function findExactCallArg(
  expected: String,
  labels: List<String>,
  vals: List<Expr>,
  used: List<Int>,
  index: Int,
): Option<FoundCallArg> {
  return match labels {
    [] => None,
    [label, ...labelRest] => match vals {
      [] => None,
      [value, ...valueRest] => if (callArgIndexUsed(used: used, index: index) == No
        && callLabelMatches(expected: expected, actual: label, value: value) == Yes) {
        produce Some(FoundCallArg(value: value, index: index))
      } else {
        produce findExactCallArg(
          expected: expected,
          labels: labelRest,
          vals: valueRest,
          used: used,
          index: match index + 1 { Ok(v) => v, Err(_) => index },
        )
      },
    },
  }
}

/// After trying exact labels and puns, an unlabeled expression may fill the
/// next protocol slot positionally.
function findPositionalCallArg(
  labels: List<String>,
  vals: List<Expr>,
  used: List<Int>,
  index: Int,
): Option<FoundCallArg> {
  return match labels {
    [] => None,
    [label, ...labelRest] => match vals {
      [] => None,
      [value, ...valueRest] => if (label == ""
        && callArgIndexUsed(used: used, index: index) == No) {
        produce Some(FoundCallArg(value: value, index: index))
      } else {
        produce findPositionalCallArg(
          labels: labelRest,
          vals: valueRest,
          used: used,
          index: match index + 1 { Ok(v) => v, Err(_) => index },
        )
      },
    },
  }
}

function checkCallArgsAgainstGo(
  expectedLabels: List<String>,
  expectedParams: List<Ty>,
  labels: List<String>,
  vals: List<Expr>,
  used: List<Int>,
  env: Env,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match expectedLabels {
    [] => diags,
    [expectedLabel, ...expectedLabelRest] => match expectedParams {
      [] => diags,
      [expectedTy, ...expectedTyRest] => match findCallArg(
        expected: expectedLabel,
        labels: labels,
        vals: vals,
        used: used,
        index: 0,
      ) {
        None => checkCallArgsAgainstGo(
          expectedLabels: expectedLabelRest,
          expectedParams: expectedTyRest,
          labels: labels,
          vals: vals,
          used: used,
          env: env,
          tenv: tenv,
          span: span,
          diags: diags,
        ),
        Some(found) => {
            let value = found.value
            let actualTy = synthExpr(e: value, tenv: tenv)
            let d2 = if (tyEq(a: expectedTy, b: actualTy) == Yes
              || literalFitsExpected(e: value, expected: expectedTy) == Yes
              || dictLiteralFitsExpected(e: value, expected: expectedTy) == Yes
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
                    + "`, found `" + typeDisplay(t: actualTy) + "`",
                ),
                onto: diags,
              )
            }
            let d3 = checkCallArgStruct(
              e: value,
              env: env,
              tenv: tenv,
              expected: expectedTy,
              diags: d2,
            )
            produce checkCallArgsAgainstGo(
              expectedLabels: expectedLabelRest,
              expectedParams: expectedTyRest,
              labels: labels,
              vals: vals,
              used: list.prepend(item: found.index, onto: used),
              env: env,
              tenv: tenv,
              span: span,
              diags: d3,
            )
          },
      },
    },
  }
}

/// Bidirectional lambda inference is a call-site behavior in Uno: a declared
/// callback parameter supplies the missing lambda parameter types. Other
/// contexts retain E0311 and require an explicit annotation.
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
    ELambda(params: params, body: body, span: _) => {
      let env1 = bindParams(params: params, env: env)
      let tenv1 = bindTy(
        tenv: bindParamTysExpected(params: params, expected: expected, tenv: tenv),
        name: "__uno_enclosing_return_type",
        ty: THole,
      )
      let bodyExpected = match expected {
        TFun(labels: _, params: _, ret: ret) => ret,
        _ => THole,
      }
      let shaped = checkValueExprShape(e: body, tenv: tenv1, diags: diags)
      produce checkExpr(
        e: body,
        env: env1,
        tenv: tenv1,
        expected: bodyExpected,
        diags: shaped,
      )
    },
    _ => checkExprStruct(
      e: e,
      env: env,
      tenv: tenv,
      expected: expected,
      diags: diags,
    ),
  }
}

function checkExternBorrowArguments(
  callee: Expr,
  labels: List<String>,
  values: List<Expr>,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match callee {
    EVar(name: functionName, span: _) => checkExternBorrowArgumentList(
      functionName: functionName,
      labels: labels,
      values: values,
      tenv: tenv,
      span: span,
      diags: diags,
    ),
    _ => rejectBorrowArguments(values: values, span: span, diags: diags),
  }
}

function checkExternBorrowArgumentList(
  functionName: String,
  labels: List<String>,
  values: List<Expr>,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match labels {
    [] => diags,
    [label, ...labelRest] => match values {
      [] => diags,
      [value, ...valueRest] => {
        let effective = if (label == "") {
          produce match value {
            EVar(name: name, span: _) => name,
            EUnary(op: UBorrow, operand: EVar(name: name, span: _), span: _) => name,
            EExternBorrowAtBytes(storage: EVar(name: name, span: _), offset: _, span: _) => name,
            _ => "",
          }
        } else {
          produce label
        }
        let expectedBorrow = match lookupTy(
          tenv: tenv,
          name: externBorrowKey(functionName: functionName, parameter: effective),
        ) { TBool => Yes, _ => No }
        let expectedOffsetBorrow = match lookupTy(
          tenv: tenv,
          name: externBorrowOffsetKey(
            functionName: functionName,
            parameter: effective,
          ),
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
          ) => if (expectedOffsetBorrow == Yes) {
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
        produce checkExternBorrowArgumentList(
          functionName: functionName,
          labels: labelRest,
          values: valueRest,
          tenv: tenv,
          span: span,
          diags: simple,
        )
      },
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

function callLabelMatches(expected: String, actual: String, value: Expr): Pred {
  if (expected == actual) {
    return Yes
  } else if (actual == "") {
    return match value {
      EVar(name: name, span: _) => if (name == expected) { produce Yes } else { produce No },
      _ => No,
    }
  } else {
    return No
  }
}

function privateConstructorDiagnostic(
  name: String,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return list.append(
    item: diag.errorHint(
      code: "E0634",
      span: span,
      message: "constructor `" + name + "` has private fields and is private to its defining module",
      hint: "use the module's exported constructor or lifecycle function",
    ),
    onto: diags,
  )
}

function bareConstructorIsPrivate(name: String, tenv: TypeEnv): Pred {
  return match lookupKnown(tenv: tenv, name: bareConstructorAccessKey(name: name)) {
    KBool(value: true) => Yes,
    KBool(value: false) => No,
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
    KBool(value: true) => Yes,
    KBool(value: false) => No,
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
  tenv: TypeEnv,
  diags: List<Diagnostic>,
  span: Span,
): List<Diagnostic> {
  return match pat {
    PCtor(name: name, args: args) => {
      let own = if (bareConstructorIsPrivate(name: name, tenv: tenv) == Yes) {
        produce privateConstructorDiagnostic(name: name, span: span, diags: diags)
      } else {
        produce diags
      }
      produce privatePatternListDiagnostics(
        pats: args,
        tenv: tenv,
        diags: own,
        span: span,
      )
    },
    PList(items: items, rest: _) => privatePatternListDiagnostics(
      pats: items,
      tenv: tenv,
      diags: diags,
      span: span,
    ),
    _ => diags,
  }
}

function privatePatternListDiagnostics(
  pats: List<Pattern>,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
  span: Span,
): List<Diagnostic> {
  return match pats {
    [] => diags,
    [pat, ...rest] => privatePatternListDiagnostics(
      pats: rest,
      tenv: tenv,
      diags: privatePatternDiagnostics(
        pat: pat,
        tenv: tenv,
        diags: diags,
        span: span,
      ),
      span: span,
    ),
  }
}

/// Check a pipeline as a call whose first protocol slot is supplied by the
/// subject. This is deliberately separate from ordinary call checking: the
/// stage's written arguments must be matched against the remaining labels.
function checkPipeStage(
  subjectTy: Ty,
  stage: Expr,
  env: Env,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match stage {
    ECall(callee: callee, argLabels: labels, argVals: vals, span: span) => {
      let d0 = checkExprStruct(
        e: callee,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: diags,
      )
      let d1 = checkCallLabels(labels: labels, vals: vals, span: span, diags: d0)
      produce match synthPipeCallee(
        callee: callee,
        subjectTy: subjectTy,
        labels: labels,
        vals: vals,
        tenv: tenv,
      ) {
        TFun(labels: expectedLabels, params: expectedParams, ret: _) =>
          match expectedLabels {
            [] => list.append(
              item: diag.error(
                code: "E0711",
                span: span,
                message: "pipe stage function has no parameters",
              ),
              onto: d1,
            ),
            [filledLabel, ...remainingLabels] => match expectedParams {
              [] => list.append(
                item: diag.error(
                  code: "E0711",
                  span: span,
                  message: "pipe stage function has no parameters",
                ),
                onto: d1,
              ),
              [subjectExpected, ...remainingParams] => {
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
                let d3 = if (callContainsLabel(
                  expected: filledLabel,
                  labels: labels,
                  vals: vals,
                ) == Yes) {
                  produce list.append(
                    item: diag.error(
                      code: "E0713",
                      span: span,
                      message: "label `" + filledLabel + "` is filled by the pipe",
                    ),
                    onto: d2,
                  )
                } else {
                  produce d2
                }
                let d4 = checkMissingCallLabels(
                  expectedLabels: remainingLabels,
                  labels: labels,
                  vals: vals,
                  span: span,
                  diags: d3,
                )
                produce checkCallArgsAgainst(
                  expectedLabels: remainingLabels,
                  expectedParams: remainingParams,
                  labels: labels,
                  vals: vals,
                  env: env,
                  tenv: tenv,
                  span: span,
                  diags: d4,
                )
              },
            },
          },
        _ => checkExprs(
          items: vals,
          env: env,
          tenv: tenv,
          expected: THole,
          diags: d1,
        ),
      }
    },
    _ => {
      let d1 = checkExprStruct(
        e: stage,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: diags,
      )
      produce match synthPipeCallee(
        callee: stage,
        subjectTy: subjectTy,
        labels: [],
        vals: [],
        tenv: tenv,
      ) {
        TFun(labels: _, params: [], ret: _) => list.append(
          item: diag.error(
            code: "E0711",
            span: exprSpan(e: stage),
            message: "pipe stage function has no parameters",
          ),
          onto: d1,
        ),
        TFun(labels: _, params: [first, ..._], ret: _) =>
          if (tyEq(a: first, b: subjectTy) == Yes) {
            produce d1
          } else {
            produce cannotUnify(
              left: first,
              right: subjectTy,
              span: exprSpan(e: stage),
              diags: d1,
            )
          },
        _ => d1,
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
  let rightTy = synthExpr(e: right, tenv: tenv)
  let overload = lookupOperatorType(op: op, left: leftTy, right: rightTy, tenv: tenv)
  if (match overload { TFun(labels: _, params: _, ret: _) => true, _ => false }) {
    return diags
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
      produce if (tyComparable(t: leftTy) == Yes) {
        produce diags
      } else {
        produce list.append(
          item: diag.errorHint(
            code: "E0810",
            span: span,
            message: "value contains a function and is not comparable with `==` / `!=`",
            hint: "functions and AsyncResult are never comparable; pass an explicit comparison function",
          ),
          onto: diags,
        )
      }
    } else {
      produce cannotUnify(left: leftTy, right: rightTy, span: span, diags: diags)
    },
    OpNe => if (comparable == Yes) {
      produce if (tyComparable(t: leftTy) == Yes) {
        produce diags
      } else {
        produce list.append(
          item: diag.error(
            code: "E0810",
            span: span,
            message: "value contains a function and is not comparable with `==` / `!=`",
          ),
          onto: diags,
        )
      }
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
    TInt => if (tenv.shadowsInt) { produce Yes } else { produce No },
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

function tyComparable(t: Ty): Pred {
  return match t {
    TFun(labels: _, params: _, ret: _) => No,
    TAsyncResult(ok: _, err: _) => No,
    TVar(_) => Yes,
    TApplied(name: _, args: args) => tysComparable(types: args),
    TList(item: item) => tyComparable(t: item),
    TRecord(names: _, fields: fields) => tysComparable(types: fields),
    _ => Yes,
  }
}

function tysComparable(types: List<Ty>): Pred {
  return match types {
    [] => Yes,
    [item, ...rest] => if (tyComparable(t: item) == Yes) {
      produce tysComparable(types: rest)
    } else {
      produce No
    },
  }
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
    return match lookupTy(
      tenv: tenv,
      name: unaryProtocolKey(method: "toBool", subject: t),
    ) {
      TFun(labels: _, params: _, ret: TBool) => Yes,
      _ => match lookupTy(tenv: tenv, name: "toBool") {
        TFun(labels: _, params: [subject, ..._], ret: TBool) => tyEq(a: subject, b: t),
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
    EVar(name: name, span: _) => if (truthy == Yes) {
      produce refineOptionName(name: name, tenv: tenv)
    } else {
      produce tenv
    },
    EField(base: _, name: _, span: _) => if (truthy == Yes) {
      produce match knownExpressionKey(e: e) {
        Some(name) => match synthExpr(e: e, tenv: tenv) {
          TOption(item: item) => bindTy(tenv: tenv, name: name, ty: item),
          _ => tenv,
        },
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
    EBinary(op: OpEq, left: left, right: right, span: _) => match optionNoneName(
      left: left,
      right: right,
    ) {
      Some(name) => if (truthy == No) {
        produce refineOptionName(name: name, tenv: tenv)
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
    EBinary(op: OpNe, left: left, right: right, span: _) => match optionNoneName(
      left: left,
      right: right,
    ) {
      Some(name) => if (truthy == Yes) {
        produce refineOptionName(name: name, tenv: tenv)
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
  return match variableAndInt(left: left, right: right) {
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
      produce bindTyKnown(
        tenv: tenv,
        name: pair.name,
        ty: lookupTy(tenv: tenv, name: pair.name),
        known: known,
      )
    },
  }
}

type NameInt = NameInt(name: String, value: Int)

function variableAndInt(left: Expr, right: Expr): Option<NameInt> {
  return match knownExpressionKey(e: left) {
    Some(name) => match integerLiteralValue(e: right) {
      Some(value) => Some(NameInt(name: name, value: value)),
      None => None,
    },
    None => match knownExpressionKey(e: right) {
      Some(name) => match integerLiteralValue(e: left) {
        Some(value) => Some(NameInt(name: name, value: value)),
        None => None,
      },
      None => None,
    },
  }
}

function knownExpressionKey(e: Expr): Option<String> {
  return match e {
    EVar(name: name, span: _) => Some(name),
    EField(base: base, name: field, span: _) => match knownExpressionKey(e: base) {
      Some(prefix) => Some("__uno_known_field_" + prefix + "_" + field),
      None => None,
    },
    _ => None,
  }
}

function refineOptionName(name: String, tenv: TypeEnv): TypeEnv {
  return match lookupTy(tenv: tenv, name: name) {
    TOption(item: item) => bindTy(tenv: tenv, name: name, ty: item),
    TNamed(typeName) => match lookupTy(
      tenv: tenv,
      name: presenceTypeName(typeName: typeName),
    ) {
      THole => tenv,
      payload => bindTy(tenv: tenv, name: name, ty: payload),
    },
    _ => tenv,
  }
}

function optionNoneName(left: Expr, right: Expr): Option<String> {
  return match left {
    EVar(name: "None", span: _) => match right {
      EVar(name: name, span: _) => Some(name),
      _ => None,
    },
    EVar(name: name, span: _) => match right {
      EVar(name: "None", span: _) => Some(name),
      _ => None,
    },
    _ => None,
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
  return match items {
    [] => diags,
    [e, ...rest] => match e {
      ELet(name: name, linear: _, ty: ty, value: value, span: span) => {
        let d1 = match ty {
          None => diags,
          Some(t) => checkTypeExpr(ty: t, span: span, env: env, diags: diags),
        }
        let want = match ty {
          None => THole,
          Some(t) => teToTy(te: t),
        }
        let dValue = checkValueExprShape(
          e: value,
          tenv: tenv,
          diags: requireValueExpr(e: value, diags: d1),
        )
        let d2 = checkExpr(e: value, env: env, tenv: tenv, expected: want, diags: dValue)
        let got = synthExpr(e: value, tenv: tenv)
        let dStored = if (storageHoldsAnonymousRecord(t: got) == Yes
          && dictLiteralFitsExpected(e: value, expected: want) == No) {
          produce recordRestError(span: span, diags: d2)
        } else {
          produce d2
        }
        let tyB = match ty {
          Some(t) => teToTy(te: t),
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
        produce checkExprs(
          items: rest,
          env: envB,
          tenv: tenvB,
          expected: expected,
          diags: dStored,
        )
      },
      ELetPattern(pat: pat, value: value, span: span) => {
        let checked = checkExpr(
          e: value,
          env: env,
          tenv: tenv,
          expected: THole,
          diags: privatePatternDiagnostics(
            pat: pat,
            tenv: tenv,
            diags: diags,
            span: span,
          ),
        )
        let valueTy = synthExpr(e: value, tenv: tenv)
        produce checkExprs(
          items: rest,
          env: bindPattern(pat: pat, env: env),
          tenv: bindPatternTy(pat: pat, ty: valueTy, tenv: tenv),
          expected: expected,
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
          _ => THole,
        }
        let d1 = checkExpr(e: e, env: env, tenv: tenv, expected: want, diags: diags)
        let nextTenv = match e {
          EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => if (
            blockAlwaysReturns(items: thenItems) == Yes
              && blockAlwaysReturns(items: elseItems) == No
          ) {
            produce refineCondition(e: cond, truthy: No, tenv: tenv)
          } else if (blockAlwaysReturns(items: thenItems) == No
            && blockAlwaysReturns(items: elseItems) == Yes) {
            produce refineCondition(e: cond, truthy: Yes, tenv: tenv)
          } else {
            produce tenv
          },
          _ => tenv,
        }
        produce checkExprs(
          items: rest,
          env: env,
          tenv: nextTenv,
          expected: expected,
          diags: d1,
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
  let dValue = match expected {
    THole => diags,
    _ => checkValueExprShape(
      e: e,
      tenv: tenv,
      diags: requireValueExpr(e: e, diags: diags),
    ),
  }
  let d0 = checkExprStruct(e: e, env: env, tenv: tenv, expected: expected, diags: dValue)
  let got = synthExpr(e: e, tenv: tenv)
  return match expected {
    THole => d0,
    _ => match got {
      THole => d0,
      _ => if (tyEq(a: expected, b: got) == Yes
        || tyIsNever(ty: got) == Yes
        || literalFitsExpected(e: e, expected: expected) == Yes
        || dictLiteralFitsExpected(e: e, expected: expected) == Yes
        || subsetAccepts(expected: expected, got: got, e: e, tenv: tenv) == Yes
        || matchExpressionFitsExpected(
          e: e,
          expected: expected,
          tenv: tenv,
        ) == Yes
        || match expected {
          TBool => tyHasToBoolInEnv(t: got, tenv: tenv) == Yes,
          _ => false,
        }) {
        produce d0
      } else {
        let mismatchCode = match e {
          EReturn(inner: inner, span: _) => match inner {
            EIf(cond: _, thenItems: _, elseItems: _, span: _) => "E0401",
            EMatch(scrut: _, pats: _, guards: _, bodies: _, span: _) => "E0401",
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
        }
        produce list.append(
          item: diag.error(
            code: mismatchCode,
            span: exprSpan(e: e),
            message: mismatchMessage,
          ),
          onto: d0,
        )
      },
    },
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

function dictLiteralFitsExpected(e: Expr, expected: Ty): Pred {
  return match expected {
    TNamed("Dict") => match e { EDict(keys: _, vals: _, span: _) => Yes, _ => No },
    _ => No,
  }
}

function integerLiteralValue(e: Expr): Option<Int> {
  return match e {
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
      TRecord(names: constructors, fields: parents) => match parents {
        [] => No,
        [parent, ..._] => if (tyEq(a: parent, b: got) == Yes) {
          produce match constructorNameOfExpr(e: e) {
            None => No,
            Some(constructor) => nameInEnv(name: constructor, names: constructors),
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

function matchExpressionFitsExpected(e: Expr, expected: Ty, tenv: TypeEnv): Pred {
  return match e {
    EReturn(inner: inner, span: _) => matchExpressionFitsExpected(
      e: inner,
      expected: expected,
      tenv: tenv,
    ),
    EProduce(inner: inner, span: _) => matchExpressionFitsExpected(
      e: inner,
      expected: expected,
      tenv: tenv,
    ),
    EMatch(scrut: scrut, pats: pats, guards: guards, bodies: bodies, span: _) => {
      let scrutTy = synthExpr(e: scrut, tenv: tenv)
      produce matchArmsFitExpected(
        scrut: scrut,
        pats: pats,
        guards: guards,
        bodies: bodies,
        remaining: matchCtorNames(scrutTy: scrutTy, tenv: tenv),
        scrutTy: scrutTy,
        expected: expected,
        tenv: tenv,
      )
    },
    _ => No,
  }
}

function matchArmsFitExpected(
  scrut: Expr,
  pats: List<Pattern>,
  guards: List<Option<Expr>>,
  bodies: List<Expr>,
  remaining: Option<List<String>>,
  scrutTy: Ty,
  expected: Ty,
  tenv: TypeEnv,
): Pred {
  return match pats {
    [] => Yes,
    [pat, ...prest] => match guards {
      [] => No,
      [guard, ...grest] => match bodies {
        [] => No,
        [body, ...brest] => {
          let armTy = residualArmType(
            pat: pat,
            remaining: remaining,
            scrutTy: scrutTy,
            tenv: tenv,
          )
          let refined = refineScrutineePattern(
            scrut: scrut,
            pat: pat,
            scrutTy: armTy,
            tenv: tenv,
          )
          let armTenv = bindPatternTy(pat: pat, ty: armTy, tenv: refined)
          let got = synthExpr(e: body, tenv: armTenv)
          if (tyEq(a: expected, b: got) == No
            && subsetAccepts(expected: expected, got: got, e: body, tenv: armTenv) == No
            && matchExpressionFitsExpected(e: body, expected: expected, tenv: armTenv) == No) {
            produce No
          } else {
            produce matchArmsFitExpected(
              scrut: scrut,
              pats: prest,
              guards: grest,
              bodies: brest,
              remaining: match guard {
                Some(_) => remaining,
                None => match remaining {
                  None => None,
                  Some(names) => Some(removeCoveredCtor(names: names, pat: pat)),
                },
              },
              scrutTy: scrutTy,
              expected: expected,
              tenv: tenv,
            )
          }
        },
      },
    },
  }
}

function parentAcceptsSubset(expected: Ty, got: Ty, tenv: TypeEnv): Pred {
  return match got {
    TNamed(subsetName) => match lookupTy(
      tenv: tenv,
      name: typeSubsetName(typeName: subsetName),
    ) {
      TRecord(names: _, fields: [parent, ..._]) => tyEq(a: expected, b: parent),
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
    ECall(callee: EVar(name: name, span: _), argLabels: _, argVals: _, span: _) =>
      if (util.isUpperIdent(name: name) == Yes) { produce Some(name) } else { produce None },
    EReturn(inner: inner, span: _) => constructorNameOfExpr(e: inner),
    EProduce(inner: inner, span: _) => constructorNameOfExpr(e: inner),
    _ => None,
  }
}

/// Enforce the explicit `produce` protocol only for expression blocks that
/// are actually used as values. Statement blocks and function bodies use
/// their own `return` coverage rule.
function checkValueExprShape(
  e: Expr,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match e {
    EReturn(inner: inner, span: _) => checkValueExprShape(
      e: inner,
      tenv: tenv,
      diags: diags,
    ),
    EProduce(inner: inner, span: _) => checkValueExprShape(
      e: inner,
      tenv: tenv,
      diags: diags,
    ),
    EIf(cond: _, thenItems: thenItems, elseItems: elseItems, span: span) => {
      let d1 = checkValueBlock(items: thenItems, span: span, tenv: tenv, diags: diags)
      produce match elseItems {
        [] => list.append(
          item: diag.errorHint(
            code: "E0412",
            span: span,
            message: "value-producing `if` requires an `else` branch",
            hint: "add `else { produce <expr> }` so every value path produces",
          ),
          onto: d1,
        ),
        _ => checkValueBlock(items: elseItems, span: span, tenv: tenv, diags: d1),
      }
    },
    EMatch(scrut: _, pats: _, guards: _, bodies: bodies, span: _) =>
      checkValueMatchBodies(bodies: bodies, tenv: tenv, diags: diags),
    EBlock(items: items, span: span) =>
      checkValueBlock(items: items, span: span, tenv: tenv, diags: diags),
    _ => diags,
  }
}

function checkValueMatchBodies(
  bodies: List<Expr>,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match bodies {
    [] => diags,
    [body, ...rest] => {
      let next = match body {
        EBlock(items: items, span: span) =>
          checkValueBlock(items: items, span: span, tenv: tenv, diags: diags),
        _ => diags,
      }
      produce checkValueMatchBodies(bodies: rest, tenv: tenv, diags: next)
    },
  }
}

function checkValueBlock(
  items: List<Expr>,
  span: Span,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  let dReturns = checkReturnsInValue(items: items, diags: diags)
  let dTypes = match firstProducedType(items: items, tenv: tenv) {
    None => dReturns,
    Some(regionType) => checkProducedTypes(
      items: items,
      regionType: regionType,
      tenv: tenv,
      diags: dReturns,
    ),
  }
  if (blockAlwaysProduces(items: items) == Yes) {
    return dTypes
  } else {
    return list.append(
      item: diag.errorHint(
        code: "E0412",
        span: span,
        message: "expression block `{ … }` must `produce` on every path",
        hint: "write `produce <expr>` on every value path",
      ),
      onto: dTypes,
    )
  }
}

function blockAlwaysProduces(items: List<Expr>): Pred {
  return match items {
    [] => No,
    [item, ...rest] => if (exprAlwaysProduces(e: item) == Yes) {
      produce Yes
    } else {
      produce blockAlwaysProduces(items: rest)
    },
  }
}

function exprAlwaysProduces(e: Expr): Pred {
  return match e {
    EProduce(inner: _, span: _) => Yes,
    // It terminates the path for coverage even though value-region validation
    // separately rejects it with E0841.
    EReturn(inner: _, span: _) => Yes,
    EPanic(inner: _, span: _) => Yes,
    EIf(cond: _, thenItems: thenItems, elseItems: elseItems, span: _) =>
      if (blockAlwaysProduces(items: thenItems) == Yes
        && blockAlwaysProduces(items: elseItems) == Yes) {
        produce Yes
      } else {
        produce No
      },
    EMatch(scrut: _, pats: _, guards: _, bodies: bodies, span: _) =>
      allBodiesProduce(bodies: bodies),
    EBlock(items: items, span: _) => blockAlwaysProduces(items: items),
    _ => No,
  }
}

function allBodiesProduce(bodies: List<Expr>): Pred {
  return match bodies {
    [] => No,
    [body, ...rest] => if (bodyProduces(e: body) == No) {
      produce No
    } else {
      produce match rest { [] => Yes, _ => allBodiesProduce(bodies: rest) }
    },
  }
}

function bodyProduces(e: Expr): Pred {
  return match e {
    EBlock(items: items, span: _) => blockAlwaysProduces(items: items),
    EProduce(inner: _, span: _) => Yes,
    EPanic(inner: _, span: _) => Yes,
    _ => No,
  }
}

function firstProducedType(items: List<Expr>, tenv: TypeEnv): Option<Ty> {
  return match items {
    [] => None,
    [item, ...rest] => match firstProducedInExpr(e: item, tenv: tenv) {
      Some(t) => Some(t),
      None => firstProducedType(items: rest, tenv: tenv),
    },
  }
}

function firstProducedInExpr(e: Expr, tenv: TypeEnv): Option<Ty> {
  return match e {
    EProduce(inner: inner, span: _) => Some(synthExpr(e: inner, tenv: tenv)),
    EIf(cond: _, thenItems: thenItems, elseItems: elseItems, span: _) =>
      match firstProducedType(items: thenItems, tenv: tenv) {
        Some(t) => Some(t),
        None => firstProducedType(items: elseItems, tenv: tenv),
      },
    EMatch(scrut: _, pats: _, guards: _, bodies: bodies, span: _) =>
      firstProducedInBodies(bodies: bodies, tenv: tenv),
    EBlock(items: items, span: _) => firstProducedType(items: items, tenv: tenv),
    _ => None,
  }
}

function firstProducedInBodies(bodies: List<Expr>, tenv: TypeEnv): Option<Ty> {
  return match bodies {
    [] => None,
    [body, ...rest] => match firstProducedInExpr(e: body, tenv: tenv) {
      Some(t) => Some(t),
      None => firstProducedInBodies(bodies: rest, tenv: tenv),
    },
  }
}

function checkProducedTypes(
  items: List<Expr>,
  regionType: Ty,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match items {
    [] => diags,
    [item, ...rest] => checkProducedTypes(
      items: rest,
      regionType: regionType,
      tenv: tenv,
      diags: checkProducedTypesExpr(
        e: item,
        regionType: regionType,
        tenv: tenv,
        diags: diags,
      ),
    ),
  }
}

function checkProducedTypesExpr(
  e: Expr,
  regionType: Ty,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match e {
    EProduce(inner: inner, span: span) => {
      let actual = synthExpr(e: inner, tenv: tenv)
      produce if (tyEq(a: regionType, b: actual) == Yes) {
        produce diags
      } else {
        produce list.append(
          item: diag.error(
            code: "E0412",
            span: span,
            message: "produce type mismatch: expected `" + tyName(t: regionType)
              + "`, found `" + tyName(t: actual) + "`",
          ),
          onto: diags,
        )
      }
    },
    EIf(cond: _, thenItems: thenItems, elseItems: elseItems, span: _) => {
      let d1 = checkProducedTypes(
        items: thenItems,
        regionType: regionType,
        tenv: tenv,
        diags: diags,
      )
      produce checkProducedTypes(
        items: elseItems,
        regionType: regionType,
        tenv: tenv,
        diags: d1,
      )
    },
    EMatch(scrut: _, pats: _, guards: _, bodies: bodies, span: _) =>
      checkProducedTypesBodies(
        bodies: bodies,
        regionType: regionType,
        tenv: tenv,
        diags: diags,
      ),
    EBlock(items: items, span: _) => checkProducedTypes(
      items: items,
      regionType: regionType,
      tenv: tenv,
      diags: diags,
    ),
    _ => diags,
  }
}

function checkProducedTypesBodies(
  bodies: List<Expr>,
  regionType: Ty,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match bodies {
    [] => diags,
    [body, ...rest] => checkProducedTypesBodies(
      bodies: rest,
      regionType: regionType,
      tenv: tenv,
      diags: checkProducedTypesExpr(
        e: body,
        regionType: regionType,
        tenv: tenv,
        diags: diags,
      ),
    ),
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
    EMatch(scrut: _, pats: _, guards: _, bodies: bodies, span: _) =>
      checkReturnsInBodies(bodies: bodies, diags: diags),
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
    ETemplate(tag: _, parts: _, holes: _, span: s) => s,
    EVar(name: _, span: s) => s,
    ECall(callee: _, argLabels: _, argVals: _, span: s) => s,
    EBinary(op: _, left: _, right: _, span: s) => s,
    EUnary(op: _, operand: _, span: s) => s,
    EExternBorrowAtBytes(storage: _, offset: _, span: s) => s,
    EIf(cond: _, thenItems: _, elseItems: _, span: s) => s,
    ETernary(cond: _, thenExpr: _, elseExpr: _, span: s) => s,
    EMatch(scrut: _, pats: _, guards: _, bodies: _, span: s) => s,
    EBlock(items: _, span: s) => s,
    ELet(name: _, linear: _, ty: _, value: _, span: s) => s,
    ELetPattern(pat: _, value: _, span: s) => s,
    ELambda(params: _, body: _, span: s) => s,
    EList(items: _, span: s) => s,
    ERecord(names: _, vals: _, span: s) => s,
    EDict(keys: _, vals: _, span: s) => s,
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
    ETemplate(tag: tag, parts: _, holes: _, span: _) => match tag {
      None => TStr,
      Some(callee) => match synthExpr(e: callee, tenv: tenv) {
        TFun(labels: _, params: _, ret: ret) => ret,
        _ => THole,
      },
    },
    EVar(name: name, span: _) => if (name == "true" || name == "false") {
      produce TBool
    } else if (name == "None") {
      produce TOption(item: THole)
    } else {
      produce lookupTy(tenv: tenv, name: name)
    },
    ECall(callee: callee, argLabels: labels, argVals: vals, span: _) =>
      match synthCallCallee(callee: callee, labels: labels, vals: vals, tenv: tenv) {
        TFun(labels: _, params: _, ret: ret) => ret,
        _ => match callee {
          EVar(name: name, span: _) => if (name == "Some") {
            produce TOption(item: firstExprType(items: vals, tenv: tenv))
          } else if (name == "Ok") {
            produce TResult(ok: firstExprType(items: vals, tenv: tenv), err: THole)
          } else if (name == "Err") {
            produce TResult(ok: THole, err: firstExprType(items: vals, tenv: tenv))
          } else {
            produce THole
          },
          EField(base: EVar(name: moduleName, span: _), name: functionName, span: _) =>
            if (moduleName == "set" && functionName == "from") {
              produce TNamed("Set")
            } else if (moduleName == "dict"
              && (functionName == "from"
                || functionName == "empty"
                || functionName == "insert")) {
              produce TNamed("Dict")
            } else {
              produce THole
            },
          _ => THole,
        },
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
    EReturn(inner: inner, span: _) => synthExpr(e: inner, tenv: tenv),
    EProduce(inner: inner, span: _) => synthExpr(e: inner, tenv: tenv),
    EIf(cond: _, thenItems: thenItems, elseItems: elseItems, span: _) => {
      let t1 = synthLast(items: thenItems, tenv: tenv)
      let t2 = synthLast(items: elseItems, tenv: tenv)
      produce if (tyEq(a: t1, b: t2) == Yes) {
        produce t1
      } else {
        produce THole
      }
    },
    ETernary(cond: _, thenExpr: thenExpr, elseExpr: elseExpr, span: _) => {
      let t1 = synthExpr(e: thenExpr, tenv: tenv)
      let t2 = synthExpr(e: elseExpr, tenv: tenv)
      produce if (tyEq(a: t1, b: t2) == Yes) { produce t1 } else { produce THole }
    },
    EMatch(scrut: scrut, pats: pats, guards: _, bodies: bodies, span: _) =>
      synthMatchBodiesWithPatterns(
        scrut: scrut,
        pats: pats,
        bodies: bodies,
        scrutTy: synthExpr(e: scrut, tenv: tenv),
        tenv: tenv,
      ),
    EBlock(items: items, span: _) => match firstProducedType(items: items, tenv: tenv) {
      Some(t) => t,
      None => synthLast(items: items, tenv: tenv),
    },
    ELambda(params: params, body: body, span: _) => TFun(
      labels: positionalParamLabels(params: params),
      params: paramTypes(params: params),
      ret: synthExpr(e: body, tenv: bindParamTys(params: params, tenv: tenv)),
    ),
    EList(items: items, span: _) => match items {
      [] => TList(item: THole),
      [first, ..._] => TList(item: synthExpr(e: first, tenv: tenv)),
    },
    ERecord(names: names, vals: vals, span: _) => TRecord(
      names: names,
      fields: synthExprTypes(items: vals, tenv: tenv),
    ),
    EDict(keys: _, vals: _, span: _) => TNamed("Dict"),
    EField(base: base, name: name, span: span) => match knownExpressionKey(
      e: EField(base: base, name: name, span: span),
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
      TRecord(names: _, fields: fields) => TOption(item: uniformFieldType(fields: fields)),
      TNamed("Dict") => TOption(item: THole),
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
      TAsyncResult(ok: ok, err: _) => ok,
      _ => THole,
    },
    EAwait(inner: inner, span: _) => synthExpr(e: inner, tenv: tenv),
    EPanic(inner: _, span: _) => THole,
    EInspect(inner: _, span: _) => TStr,
    ELet(name: _, linear: _, ty: _, value: value, span: _) => synthExpr(e: value, tenv: tenv),
    ELetPattern(pat: _, value: value, span: _) => synthExpr(e: value, tenv: tenv),
  }
}

function synthUnrefinedField(base: Expr, name: String, tenv: TypeEnv): Ty {
  return match synthExpr(e: base, tenv: tenv) {
      TModule(path: path) => match base {
        EVar(name: moduleName, span: _) => match lookupTy(
          tenv: tenv,
          name: importedFunctionKey(moduleAlias: moduleName, name: name),
        ) {
          THole => moduleMemberTy(path: path, name: name, first: THole),
          imported => imported,
        },
        _ => moduleMemberTy(path: path, name: name, first: THole),
      },
      TRecord(names: names, fields: fields) => lookupRecordField(
        names: names,
        fields: fields,
        name: name,
      ),
      TNamed(typeName) => match lookupTy(
        tenv: tenv,
        name: typeSchemaName(typeName: typeName),
      ) {
        TRecord(names: names, fields: fields) => lookupRecordField(
          names: names,
          fields: fields,
          name: name,
        ),
        _ => THole,
      },
      TApplied(name: typeName, args: _) => match lookupTy(
        tenv: tenv,
        name: typeSchemaName(typeName: typeName),
      ) {
        TRecord(names: names, fields: fields) => lookupRecordField(
          names: names,
          fields: fields,
          name: name,
        ),
        _ => THole,
      },
      _ => THole,
  }
}

function lookupFieldType(ty: Ty, name: String, tenv: TypeEnv): Ty {
  return match ty {
    TRecord(names: names, fields: fields) => lookupRecordField(
      names: names,
      fields: fields,
      name: name,
    ),
    TNamed(typeName) => match lookupTy(
      tenv: tenv,
      name: typeSchemaName(typeName: typeName),
    ) {
      TRecord(names: names, fields: fields) => lookupRecordField(
        names: names,
        fields: fields,
        name: name,
      ),
      _ => THole,
    },
    TApplied(name: typeName, args: _) => match lookupTy(
      tenv: tenv,
      name: typeSchemaName(typeName: typeName),
    ) {
      TRecord(names: names, fields: fields) => lookupRecordField(
        names: names,
        fields: fields,
        name: name,
      ),
      _ => THole,
    },
    _ => THole,
  }
}

function uniformFieldType(fields: List<Ty>): Ty {
  return match fields {
    [] => THole,
    [first, ...rest] => if (allTypesEqualTo(types: rest, expected: first) == Yes) {
      produce first
    } else {
      produce THole
    },
  }
}

function allTypesEqualTo(types: List<Ty>, expected: Ty): Pred {
  return match types {
    [] => Yes,
    [item, ...rest] => if (tyEq(a: item, b: expected) == Yes) {
      produce allTypesEqualTo(types: rest, expected: expected)
    } else {
      produce No
    },
  }
}

function synthPipeStage(subjectTy: Ty, stage: Expr, tenv: TypeEnv): Ty {
  return match stage {
    ECall(callee: callee, argLabels: labels, argVals: vals, span: _) =>
      match synthPipeCallee(
        callee: callee,
        subjectTy: subjectTy,
        labels: labels,
        vals: vals,
        tenv: tenv,
      ) {
        TFun(labels: _, params: _, ret: ret) => ret,
        _ => THole,
      },
    _ => match synthPipeCallee(
      callee: stage,
      subjectTy: subjectTy,
      labels: [],
      vals: [],
      tenv: tenv,
    ) {
      TFun(labels: _, params: _, ret: ret) => ret,
      _ => THole,
    },
  }
}

function synthPipeCallee(
  callee: Expr,
  subjectTy: Ty,
  labels: List<String>,
  vals: List<Expr>,
  tenv: TypeEnv,
): Ty {
  let raw = match callee {
    EField(base: EVar(name: moduleName, span: _), name: member, span: _) =>
      match lookupTy(tenv: tenv, name: moduleName) {
        TModule(path: path) => match lookupTy(
          tenv: tenv,
          name: importedFunctionKey(moduleAlias: moduleName, name: member),
        ) {
          THole => moduleMemberTy(path: path, name: member, first: subjectTy),
          imported => imported,
        },
        _ => synthExpr(e: callee, tenv: tenv),
      },
    _ => synthExpr(e: callee, tenv: tenv),
  }
  return instantiateFunctionForPipe(
    fnTy: raw,
    subjectTy: subjectTy,
    labels: labels,
    vals: vals,
    tenv: tenv,
  )
}

function firstExprType(items: List<Expr>, tenv: TypeEnv): Ty {
  return match items {
    [] => THole,
    [item, ..._] => synthExpr(e: item, tenv: tenv),
  }
}

function synthCoalesceType(left: Expr, right: Expr, tenv: TypeEnv): Ty {
  return match synthExpr(e: left, tenv: tenv) {
    TOption(item: item) => item,
    _ => synthExpr(e: right, tenv: tenv),
  }
}

function synthArithmeticType(op: BinOp, left: Expr, right: Expr, tenv: TypeEnv): Ty {
  let leftTy = synthExpr(e: left, tenv: tenv)
  let rightTy = synthExpr(e: right, tenv: tenv)
  return match lookupOperatorType(op: op, left: leftTy, right: rightTy, tenv: tenv) {
    TFun(labels: _, params: _, ret: ret) => ret,
    _ => if (op == OpAdd && (leftTy == TStr || rightTy == TStr)) {
      produce TStr
    } else {
      produce TResult(
        ok: arithmeticValueType(leftTy: leftTy, rightTy: rightTy),
        err: TNamed("ArithError"),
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
      produce match lookupTy(
        tenv: tenv,
        name: unaryProtocolKey(method: "neg", subject: subject),
      ) {
        TFun(labels: _, params: _, ret: ret) => ret,
        _ => TResult(
          ok: if (isNumericTy(t: subject) == Yes) { produce subject } else { produce TInt },
          err: TNamed("ArithError"),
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
      produce match lookupTy(
        tenv: tenv,
        name: unaryProtocolKey(method: "neg", subject: subject),
      ) {
        TFun(labels: _, params: _, ret: _) => diags,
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

function synthExprTypes(items: List<Expr>, tenv: TypeEnv): List<Ty> {
  return match items {
    [] => [],
    [e, ...rest] => list.prepend(
      item: synthExpr(e: e, tenv: tenv),
      onto: synthExprTypes(items: rest, tenv: tenv),
    ),
  }
}

function lookupRecordField(names: List<String>, fields: List<Ty>, name: String): Ty {
  return match names {
    [] => THole,
    [n, ...nrest] => match fields {
      [] => THole,
      [field, ...frest] => if (n == name) {
        produce field
      } else {
        produce lookupRecordField(names: nrest, fields: frest, name: name)
      },
    },
  }
}

function synthLast(items: List<Expr>, tenv: TypeEnv): Ty {
  return match items {
    [] => TUnit,
    [e] => synthExpr(e: e, tenv: tenv),
    [_, ...rest] => synthLast(items: rest, tenv: tenv),
  }
}

function synthMatchBodies(bodies: List<Expr>, tenv: TypeEnv): Ty {
  return match bodies {
    [] => THole,
    [b, ..._] => synthExpr(e: b, tenv: tenv),
  }
}

function synthMatchBodiesWithPatterns(
  scrut: Expr,
  pats: List<Pattern>,
  bodies: List<Expr>,
  scrutTy: Ty,
  tenv: TypeEnv,
): Ty {
  return synthMatchBodiesWithPatternsGo(
    scrut: scrut,
    pats: pats,
    bodies: bodies,
    scrutTy: scrutTy,
    tenv: tenv,
    found: None,
  )
}

/// Synthesize the common concrete type of every reachable match body. `panic`
/// and other bottom/unknown bodies synthesize as `THole`; they cannot force a
/// useful later arm to lose its type. The previous first-arm-only rule made
/// the ubiquitous `Err(error) => panic(error.message), Ok(value) => value`
/// shape erase `value` to `_`, allowing nominally incompatible calls through.
function synthMatchBodiesWithPatternsGo(
  scrut: Expr,
  pats: List<Pattern>,
  bodies: List<Expr>,
  scrutTy: Ty,
  tenv: TypeEnv,
  found: Option<Ty>,
): Ty {
  return match pats {
    [] => match found | None => THole | Some(ty) => ty,
    [pat, ...patRest] => match bodies {
      [] => match found | None => THole | Some(ty) => ty,
      [body, ...bodyRest] => {
        let refined = refineScrutineePattern(
          scrut: scrut,
          pat: pat,
          scrutTy: scrutTy,
          tenv: tenv,
        )
        let bodyTy = synthExpr(
          e: body,
          tenv: bindPatternTy(pat: pat, ty: scrutTy, tenv: refined),
        )
        produce if (bodyTy == THole) {
          produce synthMatchBodiesWithPatternsGo(
            scrut: scrut,
            pats: patRest,
            bodies: bodyRest,
            scrutTy: scrutTy,
            tenv: tenv,
            found: found,
          )
        } else {
          produce match found {
            None => synthMatchBodiesWithPatternsGo(
              scrut: scrut,
              pats: patRest,
              bodies: bodyRest,
              scrutTy: scrutTy,
              tenv: tenv,
              found: Some(bodyTy),
            ),
            Some(prior) => if (tyEq(a: prior, b: bodyTy) == Yes) {
              produce synthMatchBodiesWithPatternsGo(
                scrut: scrut,
                pats: patRest,
                bodies: bodyRest,
                scrutTy: scrutTy,
                tenv: tenv,
                found: Some(prior),
              )
            } else {
              produce THole
            },
          }
        }
      },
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
    ETemplate(tag: tag, parts: parts, holes: holes, span: span) => match tag {
      None => checkTemplateHoles(
        holes: holes,
        env: env,
        tenv: tenv,
        span: span,
        diags: diags,
      ),
      Some(callee) => checkExprStruct(
        e: ECall(
          callee: callee,
          argLabels: templateCallLabels(callee: callee, tenv: tenv),
          argVals: [
            templatePartsExpr(parts: parts, span: span),
            EList(items: holes, span: span),
          ],
          span: span,
        ),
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
    ECall(callee: callee, argLabels: labels, argVals: vals, span: span) => {
      let d1 = checkExprStruct(
        e: callee,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: diags,
      )
      let d2 = checkCallLabels(labels: labels, vals: vals, span: span, diags: d1)
      let dBorrow = checkExternBorrowArguments(
        callee: callee,
        labels: labels,
        values: vals,
        tenv: tenv,
        span: span,
        diags: d2,
      )
      let d3 = checkCallType(
        callee: callee,
        labels: labels,
        vals: vals,
        env: env,
        tenv: tenv,
        span: span,
        diags: dBorrow,
      )
      let d4 = checkSchemaShapeCall(
        callee: callee,
        vals: vals,
        expected: expected,
        tenv: tenv,
        span: span,
        diags: d3,
      )
      produce rejectPositionalUiChildren(
        callee: callee,
        values: vals,
        tenv: tenv,
        span: span,
        diags: d4,
      )
    },
    EBinary(op: op, left: left, right: right, span: span) => {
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
        tenv: tenv,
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
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => {
      let d1 = checkConstIf(cond: cond, tenv: tenv, diags: diags)
      let d2 = checkToBoolExpr(
        e: cond,
        env: env,
        tenv: tenv,
        diags: d1,
      )
      let d3 = checkExprs(
        items: thenItems,
        env: env,
        tenv: refineCondition(e: cond, truthy: Yes, tenv: tenv),
        expected: expected,
        diags: d2,
      )
      produce checkExprs(
        items: elseItems,
        env: env,
        tenv: refineCondition(e: cond, truthy: No, tenv: tenv),
        expected: expected,
        diags: d3,
      )
    },
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) => {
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
      produce checkExpr(
        e: elseExpr,
        env: env,
        tenv: refineCondition(e: cond, truthy: No, tenv: tenv),
        expected: expected,
        diags: d2,
      )
    },
    EMatch(scrut: scrut, pats: pats, guards: guards, bodies: bodies, span: span) => {
      let d1 = checkExprStruct(
        e: scrut,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: diags,
      )
      let dNoReturn = checkReturnsInBodies(bodies: bodies, diags: d1)
      let dIdentity = if (anyMatchGuard(guards: guards) == No
        && allMatchArmsRebuild(pats: pats, bodies: bodies) == Yes) {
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
      let coveringPats = unguardedPatterns(pats: pats, guards: guards, acc: [])
      let d2 = checkMatchExhaust(
        pats: coveringPats,
        armCount: match list.length(of: pats) { Ok(value) => value, Err(_) => 0 },
        span: span,
        diags: dIdentity,
      )
      let scrutTy = synthExpr(e: scrut, tenv: tenv)
      let dResidual = checkSingletonResidualCatchAll(
        pats: coveringPats,
        remaining: matchCtorNames(scrutTy: scrutTy, tenv: tenv),
        span: span,
        diags: d2,
      )
      let d3 = checkImpossiblePatterns(
        known: knownExpr(e: scrut, tenv: tenv),
        pats: coveringPats,
        span: span,
        diags: dResidual,
      )
      produce checkMatchArms(
        scrut: scrut,
        pats: pats,
        guards: guards,
        bodies: bodies,
        remaining: matchCtorNames(scrutTy: scrutTy, tenv: tenv),
        env: env,
        tenv: tenv,
        scrutTy: scrutTy,
        expected: expected,
        diags: d3,
      )
    },
    EBlock(items: items, span: _) => checkExprs(
      items: items,
      env: env,
      tenv: tenv,
      expected: expected,
      diags: diags,
    ),
    ELet(name: _, linear: _, ty: ty, value: value, span: span) => {
      let d1 = match ty {
        None => diags,
        Some(t) => checkTypeExpr(ty: t, span: span, env: env, diags: diags),
      }
      let want = match ty {
        None => THole,
        Some(t) => teToTy(te: t),
      }
      produce checkExpr(e: value, env: env, tenv: tenv, expected: want, diags: d1)
    },
    ELetPattern(pat: pat, value: value, span: span) => checkExpr(
      e: value,
      env: env,
      tenv: tenv,
      expected: THole,
      diags: privatePatternDiagnostics(
        pat: pat,
        tenv: tenv,
        diags: diags,
        span: span,
      ),
    ),
    ELambda(params: params, body: body, span: _) => {
      let env1 = bindParams(params: params, env: env)
      let tenv1 = bindTy(
        tenv: bindParamTys(params: params, tenv: tenv),
        name: "__uno_enclosing_return_type",
        ty: THole,
      )
      let shaped = checkValueExprShape(e: body, tenv: tenv1, diags: diags)
      produce checkExpr(e: body, env: env1, tenv: tenv1, expected: THole, diags: shaped)
    },
    EList(items: items, span: _) => checkExprs(
      items: items,
      env: env,
      tenv: tenv,
      expected: THole,
      diags: diags,
    ),
    ERecord(names: _, vals: vals, span: _) => checkExprs(
      items: vals,
      env: env,
      tenv: tenv,
      expected: THole,
      diags: diags,
    ),
    EDict(keys: keys, vals: vals, span: _) => {
      let unique = checkDictLiteralKeys(keys: keys, seen: [], diags: diags)
      let checkedKeys = checkExprs(
        items: keys,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: unique,
      )
      produce checkExprs(
        items: vals,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: checkedKeys,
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
      let d2 = if (isSchemaCompilerHookCall(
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
        TModule(path: _) => d2,
        TRecord(names: names, fields: _) => if (nameInEnv(name: name, names: names) == Yes) {
          produce d2
        } else {
          produce list.append(
            item: diag.error(
              code: "E0601",
              span: span,
              message: "record has no field `" + name + "`",
            ),
            onto: d2,
          )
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
        TNamed(typeName) => if ((match lookupKnown(
            tenv: tenv,
            name: privateFieldAccessKey(typeName: typeName, fieldName: name),
          ) {
            KBool(value: true) => true,
            _ => false,
          }) || ((typeName == "Set" || typeName == "Dict") && name == "items")
          // Private fields are available inside the home module. A local ADT
          // constructor-set binding is the compact checker's home witness.
          && hasTyBinding(
            tenv: tenv,
            name: typeCtorSetName(typeName: typeName),
          ) == No) {
          produce list.append(
            item: diag.errorHint(
              code: "E0634",
              span: span,
              message: "field `" + name + "` of `" + typeName + "` is private to its defining module",
              hint: "use the package API; private fields are not part of the public surface",
            ),
            onto: d2,
          )
        } else {
          produce d2
        },
        TApplied(name: typeName, args: _) => if ((match lookupKnown(
            tenv: tenv,
            name: privateFieldAccessKey(typeName: typeName, fieldName: name),
          ) {
            KBool(value: true) => true,
            _ => false,
          }) && hasTyBinding(
            tenv: tenv,
            name: typeCtorSetName(typeName: typeName),
          ) == No) {
          produce list.append(
            item: diag.errorHint(
              code: "E0634",
              span: span,
              message: "field `" + name + "` of `" + typeName + "` is private to its defining module",
              hint: "use the package API; private fields are not part of the public surface",
            ),
            onto: d2,
          )
        } else {
          produce d2
        },
        TFun(labels: _, params: _, ret: _) => d2,
        _ => list.append(
          item: diag.error(
            code: "E0311",
            span: span,
            message: "field access requires a record value",
          ),
          onto: d2,
        ),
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
      let d2 = match synthExpr(e: base, tenv: tenv) {
        TOption(item: TNamed(typeName)) => match lookupKnown(
          tenv: tenv,
          name: privateFieldAccessKey(typeName: typeName, fieldName: name),
        ) {
          KBool(value: true) => list.append(
            item: diag.errorHint(
              code: "E0634",
              span: span,
              message: "field `" + name + "` of `" + typeName + "` is private to its defining module",
              hint: "use the package API; private fields are not part of the public surface",
            ),
            onto: d1,
          ),
          _ => d1,
        },
        TOption(item: TApplied(name: typeName, args: _)) => match lookupKnown(
          tenv: tenv,
          name: privateFieldAccessKey(typeName: typeName, fieldName: name),
        ) {
          KBool(value: true) => list.append(
            item: diag.errorHint(
              code: "E0634",
              span: span,
              message: "field `" + name + "` of `" + typeName + "` is private to its defining module",
              hint: "use the package API; private fields are not part of the public surface",
            ),
            onto: d1,
          ),
          _ => d1,
        },
        _ => d1,
      }
      produce match synthExpr(e: base, tenv: tenv) {
        TOption(item: item) => match lookupFieldType(ty: item, name: name, tenv: tenv) {
          THole => list.append(
            item: diag.error(
              code: "E0601",
              span: span,
              message: "record has no field `" + name + "`",
            ),
            onto: d2,
          ),
          _ => d2,
        },
        THole => d2,
        other => list.append(
          item: diag.error(
            code: "E0401",
            span: span,
            message: "`?.` requires `Option<_>`, found `" + tyName(t: other)
              + "` — did you mean `.`?",
          ),
          onto: d2,
        ),
      }
    },
    EIndex(base: base, index: index, span: span) => {
      let d1 = checkExprStruct(
        e: base,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: diags,
      )
      let d2 = checkExprStruct(
        e: index,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: d1,
      )
      let keyTy = synthExpr(e: index, tenv: tenv)
      let d3 = if (tyEq(a: keyTy, b: TStr) == Yes || tyEq(a: keyTy, b: TInt) == Yes) {
        produce d2
      } else {
        produce list.append(
          item: diag.errorHint(
            code: "E0401",
            span: exprSpan(e: index),
            message: "record index key must be String or an integer type, found `"
              + tyName(t: keyTy) + "`",
            hint: "field names are strings at runtime; integer keys are stringified for lookup",
          ),
          onto: d2,
        )
      }
      let baseTy = synthExpr(e: base, tenv: tenv)
      produce match baseTy {
        TRecord(names: _, fields: fields) => match fields {
          [] => d3,
          [first, ...rest] => if (allTypesEqualTo(types: rest, expected: first) == Yes) {
            produce d3
          } else {
            produce list.append(
              item: diag.errorHint(
                code: "E0401",
                span: span,
                message: "dynamic record get requires uniform field types",
                hint: "use static field access (`.name`), or store the data in `Dict<K, V>`",
              ),
              onto: d3,
            )
          },
        },
        TNamed("Dict") => d3,
        THole => d3,
        _ => list.append(
          item: diag.errorHint(
            code: "E0401",
            span: span,
            message: "index `[]` requires a record or `Dict`, found `" + tyName(t: baseTy) + "`",
            hint: "use `r.field` for static fields, `dict.get` / `record.get`, or a Dict literal",
          ),
          onto: d3,
        ),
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
        PipeNormal => checkPipeStage(
          subjectTy: subjectTy,
          stage: stage,
          env: env,
          tenv: tenv,
          diags: d1,
        ),
        PipeOptional => match subjectTy {
          TOption(item: item) => checkPipeStage(
            subjectTy: item,
            stage: stage,
            env: env,
            tenv: tenv,
            diags: d1,
          ),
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
    ETry(inner: inner, span: span) => {
      let enclosingReturn = lookupTy(tenv: tenv, name: "__uno_enclosing_return_type")
      let d1 = if (isResultLike(t: expected) == Yes
        || isResultLike(t: enclosingReturn) == Yes) {
        produce diags
      } else {
        produce list.append(
          item: diag.error(
            code: "E0840",
            span: span,
            message: "`try` requires an enclosing Result-returning function",
          ),
          onto: diags,
        )
      }
      produce checkExprStruct(
        e: inner,
        env: env,
        tenv: tenv,
        expected: THole,
        diags: d1,
      )
    },
    EAwait(inner: inner, span: _) => checkExprStruct(
      e: inner,
      env: env,
      tenv: tenv,
      expected: expected,
      diags: diags,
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
      expected: THole,
      diags: diags,
    ),
    EPanic(inner: inner, span: _) => checkExprStruct(
      e: inner,
      env: env,
      tenv: tenv,
      expected: THole,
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

/// JSX holes lower to `ui.node(of: value)`. A List has only positional
/// identity, so allowing List<VNode> here would make insertion/removal silently
/// invalidate following DOM rows. Repeated UI must flow through `ui.each` over
/// an ordered Dict whose key is part of the collection value.
function rejectPositionalUiChildren(
  callee: Expr,
  values: List<Expr>,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match callee {
    EField(base: EVar(name: "ui", span: _), name: "node", span: _) => match values {
      [value] => match synthExpr(e: value, tenv: tenv) {
        TList(item: _) => list.append(
          item: diag.errorHint(
            code: "E0850",
            span: span,
            message: "List values cannot be used as dynamic UI children",
            hint: "store repeated values in Dict<K, V> and render them with `ui.each`",
          ),
          onto: diags,
        ),
        _ => diags,
      },
      _ => diags,
    },
    _ => diags,
  }
}

function isResultLike(t: Ty): Pred {
  return match t {
    TResult(ok: _, err: _) => Yes,
    TAsyncResult(ok: _, err: _) => Yes,
    _ => No,
  }
}

function checkTemplateHoles(
  holes: List<Expr>,
  env: Env,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match holes {
    [] => diags,
    [hole, ...rest] => {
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

function templateCallLabels(callee: Expr, tenv: TypeEnv): List<String> {
  return match synthExpr(e: callee, tenv: tenv) {
    TFun(labels: labels, params: _, ret: _) => match labels {
      [] => ["", "holes"],
      [first, ..._] => [first, "holes"],
    },
    _ => ["", "holes"],
  }
}

function templatePartsExpr(parts: List<String>, span: Span): Expr {
  return EList(items: templatePartStrings(parts: parts, span: span), span: span)
}

function templatePartStrings(parts: List<String>, span: Span): List<Expr> {
  return match parts {
    [] => [],
    [part, ...rest] => list.prepend(
      item: EStr(value: part, span: span),
      onto: templatePartStrings(parts: rest, span: span),
    ),
  }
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
    return match lookupTy(
      tenv: tenv,
      name: unaryProtocolKey(method: "toString", subject: t),
    ) {
      TFun(labels: _, params: _, ret: TStr) => Yes,
      _ => match lookupTy(tenv: tenv, name: "toString") {
        TFun(labels: _, params: [subject, ..._], ret: TStr) => tyEq(a: subject, b: t),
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
        message: if (v) {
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
    ERecord(names: names, vals: vals, span: _) => KRecord(
      names: names,
      values: knownExprList(items: vals, tenv: tenv),
    ),
    EDict(keys: _, vals: _, span: _) => KUnknown,
    EField(base: base, name: field, span: _) => match knownExpressionKey(
      e: EField(base: base, name: field, span: exprSpan(e: base)),
    ) {
      Some(key) => match lookupKnown(tenv: tenv, name: key) {
        KUnknown => match knownExpr(e: base, tenv: tenv) {
          KRecord(names: names, values: values) => lookupKnownRecordField(
            names: names,
            values: values,
            field: field,
          ),
          _ => KUnknown,
        },
        known => known,
      },
      None => KUnknown,
    },
    ECall(callee: EVar(name: name, span: _), argLabels: _, argVals: vals, span: _) =>
      if (util.isUpperIdent(name: name) == Yes
        && allExprsKnown(items: vals, tenv: tenv) == Yes) {
        produce KTag(name: name)
      } else {
        produce KUnknown
      },
    EUnary(op: UNot, operand: operand, span: _) => match knownExpr(e: operand, tenv: tenv) {
      KBool(value: v) => KBool(value: !v),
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

function knownExprList(items: List<Expr>, tenv: TypeEnv): List<Known> {
  return match items {
    [] => [],
    [item, ...rest] => list.prepend(
      item: knownExpr(e: item, tenv: tenv),
      onto: knownExprList(items: rest, tenv: tenv),
    ),
  }
}

function lookupKnownRecordField(
  names: List<String>,
  values: List<Known>,
  field: String,
): Known {
  return match names {
    [] => KUnknown,
    [name, ...nameRest] => match values {
      [] => KUnknown,
      [value, ...valueRest] => if (name == field) {
        produce value
      } else {
        produce lookupKnownRecordField(
          names: nameRest,
          values: valueRest,
          field: field,
        )
      },
    },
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
        KBool(value: rv) => KBool(value: lv && rv),
        _ => KUnknown,
      },
      _ => KUnknown,
    },
    OpOr => match left {
      KBool(value: lv) => match right {
        KBool(value: rv) => KBool(value: lv || rv),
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
        OpLt => leftValue < rightValue,
        OpLe => leftValue <= rightValue,
        OpGt => leftValue > rightValue,
        OpGe => leftValue >= rightValue,
        _ => false,
      }),
      _ => KUnknown,
    },
    KStr(value: leftValue) => match right {
      KStr(value: rightValue) => KBool(value: match string.compare(
        left: leftValue,
        right: rightValue,
      ) {
        Less => match op { OpLt => true, OpLe => true, _ => false },
        Equal => match op { OpLe => true, OpGe => true, _ => false },
        Greater => match op { OpGt => true, OpGe => true, _ => false },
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
    KRecord(names: _, values: _) => None,
    KUnknown => None,
  }
  return match equal {
    None => KUnknown,
    Some(value) => if (negate == Yes) {
      produce if (value == Yes) { produce KBool(value: false) } else { produce KBool(value: true) }
    } else {
      produce if (value == Yes) { produce KBool(value: true) } else { produce KBool(value: false) }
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
      KBool(value: knownValue) => match pat {
        PLitBool(value: patternValue) => if (knownValue == patternValue) {
          produce MatchCan
        } else {
          produce MatchCannot
        },
        _ => MatchUnknown,
      },
      KInt(value: knownValue) => match pat {
        PLitInt(value: patternValue) => if (knownValue == patternValue) {
          produce MatchCan
        } else {
          produce MatchCannot
        },
        _ => MatchUnknown,
      },
      KFloatZero => MatchUnknown,
      KNotInts(values: values) => match pat {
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
      KStr(value: knownValue) => match pat {
        PLitStr(value: patternValue) => if (knownValue == patternValue) {
          produce MatchCan
        } else {
          produce MatchCannot
        },
        _ => MatchUnknown,
      },
      KTag(name: knownName) => match pat {
        PCtor(name: patternName, args: _) => if (knownName == patternName) {
          produce MatchCan
        } else {
          produce MatchCannot
        },
        _ => MatchUnknown,
      },
      KRecord(names: _, values: _) => MatchUnknown,
    }
  }
}

function allMatchArmsRebuild(pats: List<Pattern>, bodies: List<Expr>): Pred {
  return match pats {
    [] => No,
    [pat, ...patRest] => match bodies {
      [] => No,
      [body, ...bodyRest] => if (patternRebuiltBy(pat: pat, body: body) == No) {
        produce No
      } else {
        produce match patRest {
          [] => match bodyRest { [] => Yes, _ => No },
          _ => allMatchArmsRebuild(pats: patRest, bodies: bodyRest),
        }
      },
    },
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
    PBind(name: name, linear: _) => match body {
      EVar(name: bodyName, span: _) => if (name == bodyName) { produce Yes } else { produce No },
      _ => No,
    },
    PCtor(name: name, args: args) => match body {
      EVar(name: bodyName, span: _) => match args {
        [] => if (name == bodyName) { produce Yes } else { produce No },
        _ => No,
      },
      ECall(callee: callee, argLabels: _, argVals: values, span: _) => match callee {
        EVar(name: bodyName, span: _) => if (name == bodyName) {
          produce patternsRebuiltBy(pats: args, bodies: values)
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
    TAsyncResult(ok: _, err: _) => Some(["Ok", "Err"]),
    TNamed(typeName) => match lookupTy(
      tenv: tenv,
      name: typeCtorSetName(typeName: typeName),
    ) {
      TRecord(names: names, fields: _) => Some(names),
      _ => None,
    },
    TApplied(name: typeName, args: _) => match lookupTy(
      tenv: tenv,
      name: typeCtorSetName(typeName: typeName),
    ) {
      TRecord(names: names, fields: _) => Some(names),
      _ => None,
    },
    _ => None,
  }
}

/// R-MATCH-RESIDUAL / E0807: once all but one constructor have been covered,
/// spelling the final arm as `_` or a bare binding loses useful type
/// information and obscures the variant. Require the remaining constructor.
function checkSingletonResidualCatchAll(
  pats: List<Pattern>,
  remaining: Option<List<String>>,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match remaining {
    None => diags,
    Some(names) => match pats {
      [] => diags,
      [pat, ...rest] => if (isCatchAll(pat: pat) == Yes) {
        produce match names {
          [only] => list.append(
            item: diag.errorHint(
              code: "E0807",
              span: span,
              message: "catch-all is not allowed when only `" + only
                + "` remains — name the constructor",
              hint: "write an explicit `" + only + "` / `" + only
                + "(…)` arm instead of `_` or a bare binding",
            ),
            onto: diags,
          ),
          _ => diags,
        }
      } else {
        produce checkSingletonResidualCatchAll(
          pats: rest,
          remaining: Some(removeCoveredCtor(names: names, pat: pat)),
          span: span,
          diags: diags,
        )
      },
    },
  }
}

function removeCoveredCtor(names: List<String>, pat: Pattern): List<String> {
  return match names {
    [] => [],
    [name, ...rest] => if (patternCoversCtor(pat: pat, ctor: name) == Yes) {
      produce rest
    } else {
      produce list.prepend(
        item: name,
        onto: removeCoveredCtor(names: rest, pat: pat),
      )
    },
  }
}

/// A constructor only leaves the residual when its payload is fully covered;
/// `Some(0)` must not eliminate the whole `Some` variant.
function patternCoversCtor(pat: Pattern, ctor: String): Pred {
  return match pat {
    PCtor(name: name, args: args) => if (name == ctor) {
      produce allPatternsCatchAll(pats: args)
    } else {
      produce No
    },
    _ => No,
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

/// Bool match must cover true+false or use a wild/bind catch-all.
function checkMatchExhaust(
  pats: List<Pattern>,
  armCount: Int,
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
  if (armCount < 2) {
    return list.append(
      item: diag.error(
        code: "E0804",
        span: span,
        message: "match must have at least two arms",
      ),
      onto: d0,
    )
  } else {
    let hasWild = anyCatchAll(pats: pats)
    let hasT = anyLitBool(pats: pats, want: true)
    let hasF = anyLitBool(pats: pats, want: false)
    if (hasWild == Yes) {
      return d0
    } else if (hasT == Yes && hasF == Yes) {
      return d0
    } else if (hasT == Yes || hasF == Yes) {
      // Looks like a bool match missing a case.
      return list.append(
        item: diag.error(
          code: "E0801",
          span: span,
          message: "non-exhaustive match: missing pattern(s) "
            + if (hasT == Yes) {
              produce "false"
            } else {
              produce "true"
            },
        ),
          onto: d0,
        )
    } else if (anyListPattern(pats: pats) == Yes
      && listPatternsExhaustive(pats: pats) == No) {
      return list.append(
        item: diag.error(
          code: "E0801",
          span: span,
          message: "non-exhaustive match: missing pattern(s) [...rest]",
        ),
        onto: d0,
      )
    } else if (anyScalarLiteral(pats: pats) == Yes) {
      return list.append(
        item: diag.error(
          code: "E0801",
          span: span,
          message: "non-exhaustive match: missing pattern(s) _",
        ),
        onto: d0,
      )
    } else {
      return d0
    }
  }
}

function anyListPattern(pats: List<Pattern>): Pred {
  return match pats {
    [] => No,
    [pat, ...rest] => match pat {
      PList(items: _, rest: _) => Yes,
      _ => anyListPattern(pats: rest),
    },
  }
}

/// A list match is exhaustive when a catch-all prefix/rest arm covers every
/// length from some N onward and exact catch-all arms cover 0..N-1.
function listPatternsExhaustive(pats: List<Pattern>): Pred {
  return match pats {
    [] => No,
    [pat, ...rest] => match pat {
      // Element-domain exhaustiveness is type-directed (a constructor pattern
      // may cover the element's sole variant). Presence of a rest arm is the
      // sound syntactic boundary available here; fixed-length-only matches are
      // always non-exhaustive because list length is unbounded.
      PList(items: _, rest: Some(_)) => Yes,
      _ => listPatternsExhaustive(pats: rest),
    },
  }
}

function shortestListRestPrefix(
  pats: List<Pattern>,
  best: Option<Int>,
): Option<Int> {
  return match pats {
    [] => best,
    [pat, ...rest] => {
      let next = match pat {
        PList(items: items, rest: Some(_)) => if (allPatternsCatchAll(pats: items) == Yes) {
          let n = match list.length(of: items) { Ok(value) => value, Err(_) => 0 }
          produce match best {
            None => Some(n),
            Some(old) => if (n < old) { produce Some(n) } else { produce best },
          }
        } else {
          produce best
        },
        _ => best,
      }
      produce shortestListRestPrefix(pats: rest, best: next)
    },
  }
}

function exactListLengthsCovered(pats: List<Pattern>, at: Int, limit: Int): Pred {
  if (at >= limit) {
    return Yes
  } else if (hasExactCatchAllList(pats: pats, length: at) == No) {
    return No
  } else {
    return match at + 1 {
      Ok(next) => exactListLengthsCovered(pats: pats, at: next, limit: limit),
      Err(_) => No,
    }
  }
}

function hasExactCatchAllList(pats: List<Pattern>, length: Int): Pred {
  return match pats {
    [] => No,
    [pat, ...rest] => match pat {
      PList(items: items, rest: None) => if (allPatternsCatchAll(pats: items) == Yes
        && match list.length(of: items) { Ok(value) => value == length, Err(_) => false }) {
        produce Yes
      } else {
        produce hasExactCatchAllList(pats: rest, length: length)
      },
      _ => hasExactCatchAllList(pats: rest, length: length),
    },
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
      PLitBool(value: b) => if (a) {
        produce if (b) { produce Yes } else { produce No }
      } else {
        produce if (b) { produce No } else { produce Yes }
      },
      _ => No,
    },
    PLitVoid => match later { PLitVoid => Yes, _ => No },
    PCtor(name: a, args: aArgs) => match later {
      PCtor(name: b, args: bArgs) => if (a == b) {
        produce patternListsCover(earlier: aArgs, later: bArgs)
      } else {
        produce No
      },
      _ => No,
    },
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

function anyScalarLiteral(pats: List<Pattern>): Pred {
  return match pats {
    [] => No,
    [p, ...rest] => match p {
      PLitInt(value: _) => Yes,
      PLitStr(value: _) => Yes,
      _ => anyScalarLiteral(pats: rest),
    },
  }
}

function isCatchAll(pat: Pattern): Pred {
  return match pat {
    PWild => Yes,
    PBind(name: _, linear: _) => Yes,
    _ => No,
  }
}

function anyCatchAll(pats: List<Pattern>): Pred {
  return match pats {
    [] => No,
    [p, ...rest] => if (isCatchAll(pat: p) == Yes) {
      produce Yes
    } else {
      produce anyCatchAll(pats: rest)
    },
  }
}

function anyLitBool(pats: List<Pattern>, want: Bool): Pred {
  return match pats {
    [] => No,
    [p, ...rest] => match p {
      PLitBool(value: v) => {
        // Avoid `v == want` (host rust seed lacks bool eq shim).
        let hit = if (want) {
          produce if (v) {
            produce Yes
          } else {
            produce No
          }
        } else {
          produce if (v) {
            produce No
          } else {
            produce Yes
          }
        }
        produce if (hit == Yes) {
          produce Yes
        } else {
          produce anyLitBool(pats: rest, want: want)
        }
      },
      _ => anyLitBool(pats: rest, want: want),
    },
  }
}

function checkMatchArms(
  scrut: Expr,
  pats: List<Pattern>,
  guards: List<Option<Expr>>,
  bodies: List<Expr>,
  remaining: Option<List<String>>,
  env: Env,
  tenv: TypeEnv,
  scrutTy: Ty,
  expected: Ty,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match pats {
    [] => diags,
    [pat, ...prest] => match guards {
      [] => diags,
      [guard, ...grest] => match bodies {
        [] => diags,
        [body, ...brest] => {
          let dPattern = checkPatternAgainstType(
            pat: pat,
            ty: scrutTy,
            tenv: tenv,
            span: exprSpan(e: body),
            diags: diags,
          )
          let dPrivate = privatePatternDiagnostics(
            pat: pat,
            tenv: tenv,
            diags: dPattern,
            span: exprSpan(e: body),
          )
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
          let tenv1 = bindPatternKnown(
            pat: pat,
            known: knownExpr(e: scrut, tenv: tenv),
            tenv: bindPatternTy(pat: pat, ty: armTy, tenv: tenvRefined),
          )
          let dGuard = match guard {
            None => dPrivate,
            Some(condition) => checkToBoolExpr(
              e: condition,
              env: env1,
              tenv: tenv1,
              diags: checkConstIf(cond: condition, tenv: tenv1, diags: dPrivate),
            ),
          }
          let d1 = checkExpr(
            e: body,
            env: env1,
            tenv: tenv1,
            expected: expected,
            diags: dGuard,
          )
          produce checkMatchArms(
            scrut: scrut,
            pats: prest,
            guards: grest,
            bodies: brest,
            remaining: match guard {
              Some(_) => remaining,
              None => match remaining {
                None => None,
                Some(names) => Some(removeCoveredCtor(names: names, pat: pat)),
              },
            },
            env: env,
            tenv: tenv,
            scrutTy: scrutTy,
            expected: expected,
            diags: d1,
          )
        },
      },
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
    PCtor(name: name, args: args) => if (name == "Some" || name == "None") {
      produce match ty {
        TOption(item: _) => checkPatternPayloads(
          pats: args,
          tys: constructorPayloadTypes(name: name, ty: ty, tenv: tenv),
          tenv: tenv,
          span: span,
          diags: diags,
        ),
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
        TResult(ok: _, err: _) | TAsyncResult(ok: _, err: _) => checkPatternPayloads(
          pats: args,
          tys: constructorPayloadTypes(name: name, ty: ty, tenv: tenv),
          tenv: tenv,
          span: span,
          diags: diags,
        ),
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
      produce checkPatternPayloads(
        pats: args,
        tys: constructorPayloadTypes(name: name, ty: ty, tenv: tenv),
        tenv: tenv,
        span: span,
        diags: diags,
      )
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
  return match lookupConstructorForType(
    name: name,
    ty: ty,
    binds: typeBindsForName(tenv: tenv, name: name),
  ) {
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
      && constructorTyMatches(actual: ty, constructorTy: binding.ty) == Yes) {
      produce binding.ty
    } else {
      produce lookupConstructorForType(name: name, ty: ty, binds: rest)
    },
  }
}

function constructorTyMatches(actual: Ty, constructorTy: Ty): Pred {
  return match constructorTy {
    TFun(labels: _, params: _, ret: ret) => tyEq(a: ret, b: actual),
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

function constructorPayloadTypes(name: String, ty: Ty, tenv: TypeEnv): List<Ty> {
  if (name == "Some") {
    return match ty | TOption(item: item) => [item] | _ => []
  } else if (name == "Ok") {
    return match ty {
      TResult(ok: ok, err: _) | TAsyncResult(ok: ok, err: _) => [ok],
      _ => [],
    }
  } else if (name == "Err") {
    return match ty {
      TResult(ok: _, err: err) | TAsyncResult(ok: _, err: err) => [err],
      _ => [],
    }
  } else {
    return match lookupConstructorForType(
      name: name,
      ty: ty,
      binds: typeBindsForName(tenv: tenv, name: name),
    ) {
      TFun(labels: _, params: params, ret: ret) => {
        let inferred = inferTypeVariables(
          pattern: ret,
          actual: ty,
          inference: GenericInference(bindings: [], consistent: true),
        )
        produce substituteTypes(types: params, bindings: inferred.bindings)
      },
      _ => [],
    }
  }
}

function checkPatternPayloads(
  pats: List<Pattern>,
  tys: List<Ty>,
  tenv: TypeEnv,
  span: Span,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match pats {
    [] => diags,
    [pat, ...rest] => match tys {
      [] => diags,
      [ty, ...typeRest] => checkPatternPayloads(
        pats: rest,
        tys: typeRest,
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
    },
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
    PBind(name: name, linear: _) => bindTyKnown(
      tenv: tenv,
      name: name,
      ty: lookupTy(tenv: tenv, name: name),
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
      Some(constructors) => match scrutTy {
        TNamed(parent) => match lookupTy(
          tenv: tenv,
          name: residualSubsetKey(parent: parent, constructors: constructors),
        ) {
          THole => scrutTy,
          subset => subset,
        },
        TApplied(name: parent, args: _) => match lookupTy(
          tenv: tenv,
          name: residualSubsetKey(parent: parent, constructors: constructors),
        ) {
          THole => scrutTy,
          subset => subset,
        },
        _ => scrutTy,
      },
    }
  }
}

function refineScrutineePattern(
  scrut: Expr,
  pat: Pattern,
  scrutTy: Ty,
  tenv: TypeEnv,
): TypeEnv {
  return match scrut {
    EVar(name: variable, span: _) => match pat {
      PCtor(name: "Some", args: _) => match scrutTy {
        TOption(item: item) => bindTy(tenv: tenv, name: variable, ty: item),
        _ => tenv,
      },
      PCtor(name: "Ok", args: _) => match scrutTy {
        TResult(ok: ok, err: _) => bindTy(tenv: tenv, name: variable, ty: ok),
        _ => tenv,
      },
      PCtor(name: "Err", args: _) => match scrutTy {
        TResult(ok: _, err: err) => bindTy(tenv: tenv, name: variable, ty: err),
        _ => tenv,
      },
      _ => tenv,
    },
    _ => tenv,
  }
}

function unguardedPatterns(
  pats: List<Pattern>,
  guards: List<Option<Expr>>,
  acc: List<Pattern>,
): List<Pattern> {
  return match pats {
    [] => acc,
    [pat, ...prest] => match guards {
      [] => acc,
      [guard, ...grest] => unguardedPatterns(
        pats: prest,
        guards: grest,
        acc: match guard {
          None => list.append(item: pat, onto: acc),
          Some(_) => acc,
        },
      ),
    },
  }
}

function bindPatternTy(pat: Pattern, ty: Ty, tenv: TypeEnv): TypeEnv {
  return match pat {
    PBind(name: name, linear: _) => bindTy(tenv: tenv, name: name, ty: ty),
    PCtor(name: name, args: args) => if (name == "Some") {
      produce match ty {
        TOption(item: itemTy) => bindPatternItems(
          pats: args,
          itemTy: itemTy,
          tenv: tenv,
        ),
        _ => bindPatternArgsUnknown(pats: args, tenv: tenv),
      }
    } else if (name == "Ok") {
      produce match ty {
        TResult(ok: okTy, err: _) => bindPatternItems(
          pats: args,
          itemTy: okTy,
          tenv: tenv,
        ),
        TAsyncResult(ok: okTy, err: _) => bindPatternItems(
          pats: args,
          itemTy: okTy,
          tenv: tenv,
        ),
        _ => bindPatternArgsUnknown(pats: args, tenv: tenv),
      }
    } else if (name == "Err") {
      produce match ty {
        TResult(ok: _, err: errTy) => bindPatternItems(
          pats: args,
          itemTy: errTy,
          tenv: tenv,
        ),
        TAsyncResult(ok: _, err: errTy) => bindPatternItems(
          pats: args,
          itemTy: errTy,
          tenv: tenv,
        ),
        _ => bindPatternArgsUnknown(pats: args, tenv: tenv),
      }
    } else {
      produce bindPatternTypes(
        pats: args,
        tys: constructorPayloadTypes(name: name, ty: ty, tenv: tenv),
        tenv: tenv,
      )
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

function bindPatternTypes(
  pats: List<Pattern>,
  tys: List<Ty>,
  tenv: TypeEnv,
): TypeEnv {
  return match pats {
    [] => tenv,
    [pat, ...patRest] => match tys {
      [] => bindPatternArgsUnknown(pats: pats, tenv: tenv),
      [ty, ...tyRest] => bindPatternTypes(
        pats: patRest,
        tys: tyRest,
        tenv: bindPatternTy(pat: pat, ty: ty, tenv: tenv),
      ),
    },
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
    PWild => env,
    PBind(name: name, linear: _) => bind(name: name, env: env),
    PLitInt(value: _) => env,
    PLitStr(value: _) => env,
    PLitBool(value: _) => env,
    PLitVoid => env,
    PCtor(name: _, args: args) => bindPatterns(pats: args, env: env),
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
type Bind = Bind(name: String, span: Span, used: Bool, linear: Bool)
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
  alreadyUsed: Bool,
  linear: Bool,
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

function markInFrames(frames: List<Frame>, name: String): List<Frame> {
  return match frames {
    [] => [],
    [fr, ...rest] => match markInBinds(binds: fr.binds, name: name) {
      Some(binds2) => list.prepend(item: Frame(binds: binds2), onto: rest),
      None => list.prepend(
        item: fr,
        onto: markInFrames(frames: rest, name: name),
      ),
    },
  }
}

function markInBinds(binds: List<Bind>, name: String): Option<List<Bind>> {
  return match binds {
    [] => None,
    [b, ...rest] => if (b.name == name) {
      produce Some(
        list.prepend(
          item: Bind(name: b.name, span: b.span, used: true, linear: b.linear),
          onto: rest,
        ),
      )
    } else {
      produce match markInBinds(binds: rest, name: name) {
        None => None,
        Some(rest2) => Some(list.prepend(item: b, onto: rest2)),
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
    [b, ...rest] => if (b.used || b.linear) {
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
      DFunction(name: name, generics: _, params: _, ret: _, body: _, exported: _, isAsync: _, span: span) =>
        bindModuleTops(
          decls: rest,
          st: stackBind(st: st, name: name, span: span, alreadyUsed: true, linear: false),
          lin: lin,
        ),
      DLet(name: name, linear: binderLin, ty: ty, value: _, exported: exported, span: span) => {
        let tyLin = match ty {
          None => No,
          Some(t) => teIsStructurallyLinear(ty: t, names: lin),
        }
        produce bindModuleTops(
          decls: rest,
          st: stackBind(
            st: st,
            name: name,
            span: span,
            alreadyUsed: exported,
            linear: binderLin || tyLin == Yes,
          ),
          lin: lin,
        )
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
        alreadyUsed: false,
        linear: teIsStructurallyLinear(ty: p.ty, names: lin) == Yes,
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
            alreadyUsed: false,
            linear: binderLin || tyLin == Yes,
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
    ECall(callee: callee, argLabels: _, argVals: vals, span: _) =>
      useExprs(items: vals, st: useExpr(e: callee, st: st)),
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
    EMatch(scrut: scrut, pats: _, guards: guards, bodies: bodies, span: _) =>
      useExprs(
        items: bodies,
        st: useOptionalExprs(items: guards, st: useExpr(e: scrut, st: st)),
      ),
    EBlock(items: items, span: _) => useBlockShallow(items: items, st: st),
    ELet(name: name, linear: _, ty: _, value: value, span: _) => if (name == "_") {
      produce st
    } else {
      produce useExpr(e: value, st: st)
    },
    ELetPattern(pat: _, value: value, span: _) => useExpr(e: value, st: st),
    ELambda(params: _, body: body, span: _) => useExpr(e: body, st: st),
    EList(items: items, span: _) => useExprs(items: items, st: st),
    ERecord(names: _, vals: vals, span: _) => useExprs(items: vals, st: st),
    EDict(keys: keys, vals: vals, span: _) => useExprs(
      items: vals,
      st: useExprs(items: keys, st: st),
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
    ETemplate(tag: tag, parts: _, holes: holes, span: _) => {
      let withTag = match tag {
        None => st,
        Some(callee) => useExpr(e: callee, st: st),
      }
      produce useExprs(items: holes, st: withTag)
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
    EMatch(scrut: scrut, pats: pats, guards: guards, bodies: bodies, span: _) => {
      let r0 = checkExprNested(e: scrut, st: st, diags: diags, lin: lin)
      produce checkRelevantMatchArms(
        pats: pats,
        guards: guards,
        bodies: bodies,
        st: r0.st,
        diags: r0.diags,
        lin: lin,
      )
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
    ECall(callee: callee, argLabels: _, argVals: vals, span: _) => {
      let r0 = checkExprNested(e: callee, st: st, diags: diags, lin: lin)
      produce checkExprsNested(items: vals, st: r0.st, diags: r0.diags, lin: lin)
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
    ETemplate(tag: tag, parts: _, holes: holes, span: _) => {
      let r0 = match tag {
        None => RelR(st: st, diags: diags),
        Some(callee) => checkExprNested(e: callee, st: st, diags: diags, lin: lin),
      }
      produce checkExprsNested(items: holes, st: r0.st, diags: r0.diags, lin: lin)
    },
    ERecord(names: _, vals: vals, span: _) =>
      checkExprsNested(items: vals, st: st, diags: diags, lin: lin),
    EDict(keys: keys, vals: vals, span: _) => {
      let keyed = checkExprsNested(items: keys, st: st, diags: diags, lin: lin)
      produce checkExprsNested(items: vals, st: keyed.st, diags: keyed.diags, lin: lin)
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
  pats: List<Pattern>,
  guards: List<Option<Expr>>,
  bodies: List<Expr>,
  st: Stack,
  diags: List<Diagnostic>,
  lin: LinearNames,
): RelR {
  return match pats {
    [] => RelR(st: st, diags: diags),
    [pat, ...prest] => match guards {
      [] => RelR(st: st, diags: diags),
      [guard, ...grest] => match bodies {
        [] => RelR(st: st, diags: diags),
        [body, ...brest] => {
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
          produce checkRelevantMatchArms(
            pats: prest,
            guards: grest,
            bodies: brest,
            st: r2.st,
            diags: r2.diags,
            lin: lin,
          )
        },
      },
    },
  }
}

function bindRelevantPat(pat: Pattern, st: Stack): Stack {
  return match pat {
    PWild => st,
    PBind(name: name, linear: binderLin) =>
      // Pattern binds lack a dedicated span; use empty span (host uses pat.span).
      // Surface `=` on the binder marks linear (payload typing is checkLinear).
      stackBind(
        st: st,
        name: name,
        span: diag.span(start: 0, end: 0),
        alreadyUsed: false,
        linear: binderLin,
      ),
    PLitInt(value: _) => st,
    PLitStr(value: _) => st,
    PLitBool(value: _) => st,
    PLitVoid => st,
    PCtor(name: _, args: args) => bindRelevantPats(pats: args, st: st),
    PList(items: items, rest: rest) => {
      let st1 = bindRelevantPats(pats: items, st: st)
      produce match rest {
        None => st1,
        Some(name) => stackBind(
          st: st1,
          name: name,
          span: diag.span(start: 0, end: 0),
          alreadyUsed: false,
          linear: false,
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
type LBind = LBind(name: String, span: Span, live: Bool)

/// Ownership state for the current continuation. `reachable: false` means the
/// path ended in return/panic/Never; its live set must not participate in a
/// subsequent branch join.
type LEnv = LEnv(binds: List<LBind>, reachable: Bool)

type LCtx = LCtx(
  linearNames: LinearNames,
  tenv: TypeEnv,
  env: LEnv,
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
    DType(name: name, linear: true, generics: _, ctors: _, exported: _, span: _) =>
      linearNamesAdd(names: acc, name: name),
    DTypeEquation(name: name, linear: true, generics: _, rhs: _, exported: _, span: _) =>
      linearNamesAdd(names: acc, name: name),
    DTypeSubset(name: name, linear: true, generics: _, constructors: _, parent: _, exported: _, span: _) =>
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
      acc: if (foreignType.linear) {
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
      acc: if (functionType.linear) {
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
    TRecord(names: _, fields: fields) => tysAnyLinear(tys: fields, names: names),
    TFun(labels: _, params: _, ret: _) => No,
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
    TERecord(names: _, fields: fields) => teArgsAnyLinear(args: fields, names: names),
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
    return LEnv(binds: [], reachable: true)
  }
  return LEnv(binds: [], reachable: true)
}

function lenvLookup(env: LEnv, name: String): Option<LBind> {
  return match env.binds {
    [] => None,
    [b, ...rest] => if (b.name == name) {
      produce Some(b)
    } else {
      produce lenvLookup(env: LEnv(binds: rest, reachable: env.reachable), name: name)
    },
  }
}

function lenvBind(env: LEnv, name: String, span: Span): LEnv {
  return LEnv(
    binds: list.prepend(
      item: LBind(name: name, span: span, live: true),
      onto: dropLEnvName(binds: env.binds, name: name, acc: []),
    ),
    reachable: env.reachable,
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
    Some(LBind(name: _, span: _, live: true)) => list.append(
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

/// Intermediate block statements discard their value. A linear result in that
/// position is never bound and never tracked in LEnv — reject it (E0419).
/// The last statement's value flows to the parent (let/return/call), so it is
/// exempt here; parents enforce binder/`=` rules.
function rejectDiscardedLinearResult(
  e: Expr,
  rest: List<Expr>,
  ctx: LCtx,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match rest {
    [] => diags,
    _ => match e {
      EReturn(inner: _, span: _) => diags,
      EPanic(inner: _, span: _) => diags,
      _ => {
        let ty = synthExpr(e: e, tenv: ctx.tenv)
        produce if (tyIsLinear(ty: ty, names: ctx.linearNames) == Yes) {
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
      },
    },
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

function lenvConsume(env: LEnv, name: String): LEnv {
  return LEnv(
    binds: lenvConsumeGo(binds: env.binds, name: name, acc: []),
    reachable: env.reachable,
  )
}

function lenvConsumeGo(binds: List<LBind>, name: String, acc: List<LBind>): List<LBind> {
  return match binds {
    [] => acc,
    [b, ...rest] => if (b.name == name) {
      produce list.append(
        item: LBind(name: b.name, span: b.span, live: false),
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
    [b, ...rest] => if (b.live) {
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

function checkLinear(
  module: Module,
  functions: List<ImportedFunction>,
  linearTypeNames: List<String>,
  tenv: TypeEnv,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  // Local decls + exported linear types from imports + linear names appearing
  // in imported function protocols (so =File in a callee sig is recognized).
  let declared = collectLinearNames(decls: module.decls, acc: emptyLinearNames(seed: 0))
  let lin0 = inheritLinearSubsetNames(decls: module.decls, names: declared)
  let lin1 = addLinearNameList(names: linearTypeNames, acc: lin0)
  let lin = harvestLinearFromImportedFns(functions: functions, acc: lin1)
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
      let next = if (item.isType) {
        let isLin = linearNamesHas(names: lin, name: item.name) == Yes
        produce if (isLin && !item.linear) {
          produce list.append(
            item: diag.error(
              code: "E0418",
              span: span,
              message: "linear type `" + item.name + "` must be written `=" + item.name + "`",
            ),
            onto: diags,
          )
        } else if (!isLin && item.linear) {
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
      acc: harvestLinearFromParams(
        params: fn.params,
        acc: harvestLinearFromTypeExpr(ty: fn.ret, acc: acc),
      ),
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
      let acc1 = if (surface) {
        produce linearNamesAdd(names: acc, name: name)
      } else {
        produce acc
      }
      produce harvestLinearFromTypeArgs(args: args, acc: acc1)
    },
    TERecord(names: _, fields: fields) => harvestLinearFromTypeArgs(args: fields, acc: acc),
    TEFun(params: params, ret: ret) => harvestLinearFromTypeExpr(
      ty: ret,
      acc: harvestLinearFromTypeArgs(args: params, acc: acc),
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
      produce if (fieldLin == Yes && !declLin) {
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
    ) => if (linearNamesHas(names: lin, name: parent) == Yes && !declLin) {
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
        Some(t) => teToTy(te: t),
        None => synthExpr(e: value, tenv: tenv),
      }
      let valLin = tyIsLinear(ty: valTy, names: lin)
      let d2 = if (valLin == Yes || binderLin) {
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
      produce checkLinearExpr(
        e: value,
        ctx: LCtx(linearNames: lin, tenv: tenv, env: emptyLEnv(seed: 0)),
        diags: d2,
      ).diags
    },
    DFunction(name: _, generics: _, params: params, ret: ret, body: body, exported: _, isAsync: _, span: span) => {
      let d1 = checkLinearParams(params: params, lin: lin, diags: diags)
      let d2 = checkLinearTypeExpr(ty: ret, span: span, lin: lin, inGenericHead: "", diags: d1)
      let tenv1 = bindTy(
        tenv: bindParamTys(params: params, tenv: tenv),
        name: "__uno_enclosing_return_type",
        ty: teToTy(te: ret),
      )
      let env1 = bindLinearParams(params: params, lin: lin, env: emptyLEnv(seed: 0))
      let r = checkLinearBlock(
        items: body,
        ctx: LCtx(linearNames: lin, tenv: tenv1, env: env1),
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
        ctx: LCtx(linearNames: lin, tenv: tenv, env: emptyLEnv(seed: 0)),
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
          TENamed(name: name, args: [], linear: false) => externRawTypeNamed(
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
    TERecord(names: _, fields: fields) => checkLinearTypeArgs(
      args: fields,
      span: span,
      lin: lin,
      inGenericHead: "",
      diags: diags,
    ),
    TEFun(params: params, ret: ret) => {
      let d1 = checkLinearTypeArgs(
        args: params,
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
      let dSpell = if (declared == Yes && !surface) {
        produce list.append(
          item: diag.error(
            code: "E0418",
            span: span,
            message: "linear type `" + name + "` must be written `=" + name + "`",
          ),
          onto: diags,
        )
      } else if (declared == No && surface) {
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
        && (declared == Yes || teArgsAnyLinear(args: args, names: lin) == Yes || surface)) {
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
    [b, ...rest] => if (b.live) {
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

function checkLinearBlock(items: List<Expr>, ctx: LCtx, diags: List<Diagnostic>): LR {
  return match items {
    [] => LR(ctx: ctx, diags: diags),
    [e, ...rest] => if (!(ctx.env.reachable)) {
      // Ownership obligations do not continue past a diverging expression.
      // The ordinary checker has already validated the unreachable syntax and
      // types, so do not manufacture use-after-move errors here.
      produce LR(ctx: ctx, diags: diags)
    } else {
      produce match e {
      ELet(name: name, linear: binderLin, ty: ty, value: value, span: span) => {
        let r0 = checkLinearExpr(e: value, ctx: ctx, diags: diags)
        let valTy = match ty {
          Some(t) => teToTy(te: t),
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
        } else if (valLin && !binderLin) {
          produce list.append(
            item: diag.error(
              code: "E0418",
              span: span,
              message: "linear value must be bound with `let =" + name + "`",
            ),
            onto: d1,
          )
        } else if (!valLin && binderLin) {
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
        let envB = if (name == "_" || !valLin) {
          produce r0.ctx.env
        } else {
          produce lenvBind(env: r0.ctx.env, name: name, span: span)
        }
        produce checkLinearBlock(
          items: rest,
          ctx: LCtx(
            linearNames: r0.ctx.linearNames,
            tenv: tenvB,
            env: envB,
          ),
          diags: d4,
        )
      },
      ELetPattern(pat: pat, value: value, span: span) => {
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
        produce checkLinearBlock(items: rest, ctx: r1.ctx, diags: r1.diags)
      },
      _ => {
        let r0 = checkLinearExpr(e: e, ctx: ctx, diags: diags)
        let d1 = rejectDiscardedLinearResult(
          e: e,
          rest: rest,
          ctx: r0.ctx,
          diags: r0.diags,
        )
        produce checkLinearBlock(items: rest, ctx: r0.ctx, diags: d1)
      },
      }
    },
  }
}

function checkLinearExpr(e: Expr, ctx: LCtx, diags: List<Diagnostic>): LR {
  return match e {
    EInt(value: _, span: _) => LR(ctx: ctx, diags: diags),
    EFloat(value: _, span: _) => LR(ctx: ctx, diags: diags),
    EBool(value: _, span: _) => LR(ctx: ctx, diags: diags),
    EStr(value: _, span: _) => LR(ctx: ctx, diags: diags),
    ETemplate(tag: tag, parts: _, holes: holes, span: _) => {
      let r0 = match tag {
        None => LR(ctx: ctx, diags: diags),
        Some(t) => checkLinearExpr(e: t, ctx: ctx, diags: diags),
      }
      produce checkLinearExprList(items: holes, ctx: r0.ctx, diags: r0.diags)
    },
    EVar(name: name, span: span) => consumeLinearVar(
      name: name,
      span: span,
      ctx: ctx,
      diags: diags,
    ),
    ECall(callee: callee, argLabels: labels, argVals: vals, span: _) => {
      let r0 = checkLinearExpr(e: callee, ctx: ctx, diags: diags)
      let calleeTy = synthExpr(e: callee, tenv: r0.ctx.tenv)
      let r1 = checkLinearCallArgs(
        labels: labels,
        vals: vals,
        calleeTy: calleeTy,
        ctx: r0.ctx,
        diags: r0.diags,
      )
      produce match calleeTy {
        TFun(labels: _, params: _, ret: TNamed("Never")) => LR(
          ctx: LCtx(
            linearNames: r1.ctx.linearNames,
            tenv: r1.ctx.tenv,
            env: killAllLive(env: r1.ctx.env),
          ),
          diags: r1.diags,
        ),
        _ => r1,
      }
    },
    EBinary(op: op, left: left, right: right, span: span) => {
      let r0 = checkLinearExpr(e: left, ctx: ctx, diags: diags)
      produce if (op == OpAnd || op == OpOr || op == OpCoalesce) {
        let rightR = checkLinearExpr(e: right, ctx: r0.ctx, diags: r0.diags)
        produce mergeLinearBranches(
          left: r0.ctx.env,
          right: rightR.ctx.env,
          span: span,
          base: r0.ctx,
          diags: rightR.diags,
        )
      } else {
        produce checkLinearExpr(e: right, ctx: r0.ctx, diags: r0.diags)
      }
    },
    EUnary(op: op, operand: operand, span: _) => match op {
      UBorrow => LR(ctx: ctx, diags: diags),
      _ => checkLinearExpr(e: operand, ctx: ctx, diags: diags),
    },
    EExternBorrowAtBytes(storage: _, offset: offset, span: _) =>
      checkLinearExpr(e: offset, ctx: ctx, diags: diags),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: span) => {
      let r0 = checkLinearExpr(e: cond, ctx: ctx, diags: diags)
      let thenR = checkLinearBlock(items: thenItems, ctx: r0.ctx, diags: r0.diags)
      let elseR = checkLinearBlock(items: elseItems, ctx: r0.ctx, diags: thenR.diags)
      produce mergeLinearBranches(
        left: thenR.ctx.env,
        right: elseR.ctx.env,
        span: span,
        base: r0.ctx,
        diags: elseR.diags,
      )
    },
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: span) => {
      let r0 = checkLinearExpr(e: cond, ctx: ctx, diags: diags)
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
    EMatch(scrut: scrut, pats: pats, guards: guards, bodies: bodies, span: span) => {
      let r0 = checkLinearExpr(e: scrut, ctx: ctx, diags: diags)
      let scrutTy = synthExpr(e: scrut, tenv: r0.ctx.tenv)
      produce checkLinearMatchArms(
        pats: pats,
        guards: guards,
        bodies: bodies,
        scrutTy: scrutTy,
        span: span,
        entry: r0.ctx,
        diags: r0.diags,
        armEnvs: [],
      )
    },
    EBlock(items: items, span: _) => checkLinearBlock(items: items, ctx: ctx, diags: diags),
    ELet(name: _, linear: _, ty: _, value: _, span: _) => {
      // Standalone let expression (rare); treat like block of one.
      produce checkLinearBlock(
        items: [e],
        ctx: ctx,
        diags: diags,
      )
    },
    ELetPattern(pat: _, value: _, span: _) => checkLinearBlock(
      items: [e],
      ctx: ctx,
      diags: diags,
    ),
    ELambda(params: params, body: body, span: span) => {
      let d1 = checkLinearLambdaParams(params: params, lin: ctx.linearNames, diags: diags)
      let d2 = rejectLinearCapture(
        env: ctx.env,
        params: params,
        body: body,
        span: span,
        diags: d1,
      )
      // Lambda body is checked in isolation (cannot capture linears).
      let env0 = emptyLEnv(seed: 0)
      let tenv1 = bindParamTys(params: params, tenv: ctx.tenv)
      let r = checkLinearExpr(
        e: body,
        ctx: LCtx(linearNames: ctx.linearNames, tenv: tenv1, env: env0),
        diags: d2,
      )
      // Outer linear env is unchanged by lambda definition.
      produce LR(
        ctx: LCtx(linearNames: ctx.linearNames, tenv: ctx.tenv, env: ctx.env),
        diags: r.diags,
      )
    },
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
      produce checkLinearExprList(items: items, ctx: ctx, diags: d1)
    },
    ERecord(names: _, vals: vals, span: _) =>
      checkLinearExprList(items: vals, ctx: ctx, diags: diags),
    EDict(keys: keys, vals: vals, span: span) => {
      let d1 = if (exprsAnyLinear(items: keys, ctx: ctx) == Yes
        || exprsAnyLinear(items: vals, ctx: ctx) == Yes) {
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
      let r0 = checkLinearExprList(items: keys, ctx: ctx, diags: d1)
      produce checkLinearExprList(items: vals, ctx: r0.ctx, diags: r0.diags)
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
      let r1 = checkLinearExpr(e: index, ctx: r0.ctx, diags: r0.diags)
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
      let stageR = checkLinearExpr(e: stage, ctx: r0.ctx, diags: r0.diags)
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
      let r0 = checkLinearExpr(e: inner, ctx: ctx, diags: diags)
      // Return exits the function: remaining live linears (not returned) leak.
      // The returned expression already consumed what it used.
      let d1 = drainLiveLinears(env: r0.ctx.env, diags: r0.diags, why: "return path")
      // After return, treat all as consumed so join with other paths works.
      produce LR(
        ctx: LCtx(
          linearNames: r0.ctx.linearNames,
          tenv: r0.ctx.tenv,
          env: killAllLive(env: r0.ctx.env),
        ),
        diags: d1,
      )
    },
    EProduce(inner: inner, span: _) => checkLinearExpr(e: inner, ctx: ctx, diags: diags),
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

/// Best-effort name for E0421 inspect messages (`=File`, not `=TResult…`).
function tyLinearNameHint(ty: Ty): String {
  return match ty {
    TNamed(name) => nominalSourceName(name: name),
    TVar(name) => name,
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
    reachable: false,
  )
}

function killAllLiveGo(binds: List<LBind>, acc: List<LBind>): List<LBind> {
  return match binds {
    [] => acc,
    [b, ...rest] => killAllLiveGo(
      binds: rest,
      acc: list.append(
        item: LBind(name: b.name, span: b.span, live: false),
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
    [b, ...rest] => if (b.live) {
      produce match lenvLookup(env: after, name: b.name) {
        Some(LBind(name: _, span: _, live: true)) => rejectStillLiveGo(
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

function checkLinearLambdaParams(
  params: List<Param>,
  lin: LinearNames,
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
      let d1 = if (tyIsLinear(ty: teToTy(te: p.ty), names: lin) == Yes) {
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
      produce checkLinearLambdaParams(params: rest, lin: lin, diags: d1)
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
    PBind(name: name, linear: _) => list.append(item: name, onto: bound),
    PCtor(name: _, args: args) => captureBoundPatterns(pats: args, bound: bound),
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

function exprCapturesName(e: Expr, name: String, bound: List<String>): Pred {
  return match e {
    EInt(value: _, span: _) => No,
    EFloat(value: _, span: _) => No,
    EBool(value: _, span: _) => No,
    EStr(value: _, span: _) => No,
    ETemplate(tag: tag, parts: _, holes: holes, span: _) => {
      let tagCaptures = match tag {
        None => No,
        Some(callee) => exprCapturesName(e: callee, name: name, bound: bound),
      }
      if (tagCaptures == Yes) {
        produce Yes
      } else {
        produce exprsCaptureName(items: holes, name: name, bound: bound)
      }
    },
    EVar(name: used, span: _) => if (
      used == name && nameInList(names: bound, name: name) == No
    ) { produce Yes } else { produce No },
    ECall(callee: callee, argLabels: _, argVals: vals, span: _) => if (
      exprCapturesName(e: callee, name: name, bound: bound) == Yes
    ) { produce Yes } else {
      produce exprsCaptureName(items: vals, name: name, bound: bound)
    },
    EBinary(op: _, left: left, right: right, span: _) => if (
      exprCapturesName(e: left, name: name, bound: bound) == Yes
    ) { produce Yes } else {
      produce exprCapturesName(e: right, name: name, bound: bound)
    },
    EUnary(op: _, operand: operand, span: _) => exprCapturesName(
      e: operand,
      name: name,
      bound: bound,
    ),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => if (
      exprCapturesName(e: storage, name: name, bound: bound) == Yes
    ) {
      produce Yes
    } else {
      produce exprCapturesName(e: offset, name: name, bound: bound)
    },
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => if (
      exprCapturesName(e: cond, name: name, bound: bound) == Yes
    ) { produce Yes } else if (
      blockCapturesName(items: thenItems, name: name, bound: bound) == Yes
    ) { produce Yes } else {
      produce blockCapturesName(items: elseItems, name: name, bound: bound)
    },
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) => if (
      exprCapturesName(e: cond, name: name, bound: bound) == Yes
    ) { produce Yes } else if (
      exprCapturesName(e: thenExpr, name: name, bound: bound) == Yes
    ) { produce Yes } else {
      produce exprCapturesName(e: elseExpr, name: name, bound: bound)
    },
    EMatch(scrut: scrut, pats: pats, guards: guards, bodies: bodies, span: _) => if (
      exprCapturesName(e: scrut, name: name, bound: bound) == Yes
    ) { produce Yes } else {
      produce matchCapturesName(
        pats: pats,
        guards: guards,
        bodies: bodies,
        name: name,
        bound: bound,
      )
    },
    EBlock(items: items, span: _) => blockCapturesName(
      items: items,
      name: name,
      bound: bound,
    ),
    ELet(name: _, linear: _, ty: _, value: value, span: _) => exprCapturesName(
      e: value,
      name: name,
      bound: bound,
    ),
    ELetPattern(pat: _, value: value, span: _) => exprCapturesName(
      e: value,
      name: name,
      bound: bound,
    ),
    ELambda(params: params, body: body, span: _) => exprCapturesName(
      e: body,
      name: name,
      bound: captureBoundParams(params: params, bound: bound),
    ),
    EList(items: items, span: _) => exprsCaptureName(
      items: items,
      name: name,
      bound: bound,
    ),
    ERecord(names: _, vals: vals, span: _) => exprsCaptureName(
      items: vals,
      name: name,
      bound: bound,
    ),
    EDict(keys: keys, vals: vals, span: _) => if (
      exprsCaptureName(items: keys, name: name, bound: bound) == Yes
    ) { produce Yes } else {
      produce exprsCaptureName(items: vals, name: name, bound: bound)
    },
    EField(base: base, name: _, span: _) => exprCapturesName(
      e: base,
      name: name,
      bound: bound,
    ),
    EOptionalField(base: base, name: _, span: _) => exprCapturesName(
      e: base,
      name: name,
      bound: bound,
    ),
    EIndex(base: base, index: index, span: _) => if (
      exprCapturesName(e: base, name: name, bound: bound) == Yes
    ) { produce Yes } else {
      produce exprCapturesName(e: index, name: name, bound: bound)
    },
    EPipe(op: _, subject: subject, stage: stage, span: _) => if (
      exprCapturesName(e: subject, name: name, bound: bound) == Yes
    ) { produce Yes } else {
      produce exprCapturesName(e: stage, name: name, bound: bound)
    },
    ETry(inner: inner, span: _) => exprCapturesName(e: inner, name: name, bound: bound),
    EAwait(inner: inner, span: _) => exprCapturesName(e: inner, name: name, bound: bound),
    EReturn(inner: inner, span: _) => exprCapturesName(e: inner, name: name, bound: bound),
    EProduce(inner: inner, span: _) => exprCapturesName(e: inner, name: name, bound: bound),
    EPanic(inner: inner, span: _) => exprCapturesName(e: inner, name: name, bound: bound),
    EInspect(inner: inner, span: _) => exprCapturesName(e: inner, name: name, bound: bound),
  }
}

function exprsCaptureName(items: List<Expr>, name: String, bound: List<String>): Pred {
  return match items {
    [] => No,
    [item, ...rest] => if (exprCapturesName(e: item, name: name, bound: bound) == Yes) {
      produce Yes
    } else {
      produce exprsCaptureName(items: rest, name: name, bound: bound)
    },
  }
}

function blockCapturesName(items: List<Expr>, name: String, bound: List<String>): Pred {
  return match items {
    [] => No,
    [ELet(name: local, linear: _, ty: _, value: value, span: _), ...rest] => if (
      exprCapturesName(e: value, name: name, bound: bound) == Yes
    ) { produce Yes } else {
      produce blockCapturesName(
        items: rest,
        name: name,
        bound: list.append(item: local, onto: bound),
      )
    },
    [ELetPattern(pat: pat, value: value, span: _), ...rest] => if (
      exprCapturesName(e: value, name: name, bound: bound) == Yes
    ) { produce Yes } else {
      produce blockCapturesName(
        items: rest,
        name: name,
        bound: captureBoundPattern(pat: pat, bound: bound),
      )
    },
    [item, ...rest] => if (exprCapturesName(e: item, name: name, bound: bound) == Yes) {
      produce Yes
    } else {
      produce blockCapturesName(items: rest, name: name, bound: bound)
    },
  }
}

function matchCapturesName(
  pats: List<Pattern>,
  guards: List<Option<Expr>>,
  bodies: List<Expr>,
  name: String,
  bound: List<String>,
): Pred {
  return match pats {
    [] => No,
    [pat, ...patRest] => match guards {
      [] => No,
      [guard, ...guardRest] => match bodies {
        [] => No,
        [body, ...bodyRest] => {
          let armBound = captureBoundPattern(pat: pat, bound: bound)
          let guardCaptures = match guard {
            None => No,
            Some(condition) => exprCapturesName(e: condition, name: name, bound: armBound),
          }
          if (guardCaptures == Yes) {
            produce Yes
          } else if (exprCapturesName(e: body, name: name, bound: armBound) == Yes) {
            produce Yes
          } else {
            produce matchCapturesName(
              pats: patRest,
              guards: guardRest,
              bodies: bodyRest,
              name: name,
              bound: bound,
            )
          }
        },
      },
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
    [b, ...rest] => if (
      b.live && exprCapturesName(e: body, name: b.name, bound: bound) == Yes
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

function consumeLinearVar(
  name: String,
  span: Span,
  ctx: LCtx,
  diags: List<Diagnostic>,
): LR {
  return match lenvLookup(env: ctx.env, name: name) {
    None => LR(ctx: ctx, diags: diags),
    Some(b) => if (b.live) {
      produce LR(
        ctx: LCtx(
          linearNames: ctx.linearNames,
          tenv: ctx.tenv,
          env: lenvConsume(env: ctx.env, name: name),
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

function checkLinearExprList(items: List<Expr>, ctx: LCtx, diags: List<Diagnostic>): LR {
  return match items {
    [] => LR(ctx: ctx, diags: diags),
    [e, ...rest] => {
      let r0 = checkLinearExpr(e: e, ctx: ctx, diags: diags)
      produce checkLinearExprList(items: rest, ctx: r0.ctx, diags: r0.diags)
    },
  }
}

function checkLinearCallArgs(
  labels: List<String>,
  vals: List<Expr>,
  calleeTy: Ty,
  ctx: LCtx,
  diags: List<Diagnostic>,
): LR {
  return match calleeTy {
    TFun(labels: expectedLabels, params: params, ret: _) => {
      let checked = checkLinearCallCompatibility(
        expectedLabels: expectedLabels,
        params: params,
        labels: labels,
        vals: vals,
        used: [],
        ctx: ctx,
        diags: diags,
      )
      // Runtime arguments are evaluated in source order before label-based
      // reordering. Track moves in that same order after compatibility uses the
      // ordinary checker's label mapping.
      produce checkLinearExprList(items: vals, ctx: ctx, diags: checked)
    },
    _ => checkLinearExprList(items: vals, ctx: ctx, diags: diags),
  }
}

function checkLinearCallCompatibility(
  expectedLabels: List<String>,
  params: List<Ty>,
  labels: List<String>,
  vals: List<Expr>,
  used: List<Int>,
  ctx: LCtx,
  diags: List<Diagnostic>,
): List<Diagnostic> {
  return match expectedLabels {
    [] => diags,
    [expected, ...expectedRest] => match params {
      [] => diags,
      [pty, ...paramRest] => match findCallArg(
        expected: expected,
        labels: labels,
        vals: vals,
        used: used,
        index: 0,
      ) {
        None => checkLinearCallCompatibility(
          expectedLabels: expectedRest,
          params: paramRest,
          labels: labels,
          vals: vals,
          used: used,
          ctx: ctx,
          diags: diags,
        ),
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
          produce checkLinearCallCompatibility(
            expectedLabels: expectedRest,
            params: paramRest,
            labels: labels,
            vals: vals,
            used: list.append(item: found.index, onto: used),
            ctx: ctx,
            diags: nextDiags,
          )
        },
      },
    },
  }
}

function mergeLinearBranches(
  left: LEnv,
  right: LEnv,
  span: Span,
  base: LCtx,
  diags: List<Diagnostic>,
): LR {
  if (!(left.reachable) && right.reachable) {
    return LR(
      ctx: LCtx(linearNames: base.linearNames, tenv: base.tenv, env: right),
      diags: diags,
    )
  } else if (left.reachable && !(right.reachable)) {
    return LR(
      ctx: LCtx(linearNames: base.linearNames, tenv: base.tenv, env: left),
      diags: diags,
    )
  } else if (!(left.reachable) && !(right.reachable)) {
    return LR(
      ctx: LCtx(linearNames: base.linearNames, tenv: base.tenv, env: left),
      diags: diags,
    )
  }
  let ln = lenvLiveNames(env: left)
  let rn = lenvLiveNames(env: right)
  if (namesEqualSet(a: ln, b: rn) == Yes) {
    // Both arms agree; use left env (same live set).
    return LR(
      ctx: LCtx(linearNames: base.linearNames, tenv: base.tenv, env: left),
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
    [b, ...rest] => if (b.live) {
      produce match lenvLookup(env: other, name: b.name) {
        Some(LBind(name: _, span: _, live: true)) => reportLiveOnlyIn(
          binds: rest,
          other: other,
          diags: diags,
        ),
        _ => reportLiveOnlyIn(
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

function intersectLive(left: LEnv, right: LEnv): LEnv {
  return LEnv(
    binds: intersectLiveGo(binds: left.binds, right: right, acc: []),
    reachable: true,
  )
}

function intersectLiveGo(binds: List<LBind>, right: LEnv, acc: List<LBind>): List<LBind> {
  return match binds {
    [] => acc,
    [b, ...rest] => match lenvLookup(env: right, name: b.name) {
      Some(LBind(name: _, span: _, live: true)) => if (b.live) {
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
  pats: List<Pattern>,
  guards: List<Option<Expr>>,
  bodies: List<Expr>,
  scrutTy: Ty,
  span: Span,
  entry: LCtx,
  diags: List<Diagnostic>,
  armEnvs: List<LEnv>,
): LR {
  return match pats {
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
    [pat, ...prest] => match bodies {
      [] => LR(ctx: entry, diags: diags),
      [body, ...brest] => match guards {
        [] => LR(ctx: entry, diags: diags),
        [guard, ...grest] => {
          let rPat = bindLinearPattern(
            pat: pat,
            ty: scrutTy,
            span: span,
            ctx: entry,
            diags: diags,
          )
          let rGuard = match guard {
            None => rPat,
            Some(g) => {
              let checked = checkLinearExpr(e: g, ctx: rPat.ctx, diags: rPat.diags)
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
            EBlock(items: items, span: _) => checkLinearBlock(
              items: items,
              ctx: rGuard.ctx,
              diags: rGuard.diags,
            ),
            _ => checkLinearExpr(e: body, ctx: rGuard.ctx, diags: rGuard.diags),
          }
          // Pattern-bound linears must be consumed in the arm.
          let dArm = drainNewLive(
            entry: entry.env,
            exit: rBody.ctx.env,
            diags: rBody.diags,
          )
          produce checkLinearMatchArms(
            pats: prest,
            guards: grest,
            bodies: brest,
            scrutTy: scrutTy,
            span: span,
            entry: entry,
            diags: dArm,
            armEnvs: list.append(item: rBody.ctx.env, onto: armEnvs),
          )
        },
      },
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
      ctx: LCtx(linearNames: base.linearNames, tenv: base.tenv, env: acc),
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
      let d1 = if (valLin && !binderLin) {
        produce list.append(
          item: diag.error(
            code: "E0418",
            span: span,
            message: "linear value must be bound with `=" + name + "`",
          ),
          onto: diags,
        )
      } else if (!valLin && binderLin) {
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
        produce ctx.env
      }
      produce LR(
        ctx: LCtx(linearNames: ctx.linearNames, tenv: tenv1, env: env1),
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
            ctx: LCtx(linearNames: r0.ctx.linearNames, tenv: tenv1, env: r0.ctx.env),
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

function bindLinearCtorArgs(
  cname: String,
  args: List<Pattern>,
  ty: Ty,
  span: Span,
  ctx: LCtx,
  diags: List<Diagnostic>,
): LR {
  // Result / Option payloads.
  if (cname == "Ok" || cname == "Some") {
    let payload = match ty {
      TResult(ok: ok, err: _) => ok,
      TAsyncResult(ok: ok, err: _) => ok,
      TOption(item: item) => item,
      _ => THole,
    }
    return match args {
      [] => LR(ctx: ctx, diags: diags),
      [p, ..._] => bindLinearPattern(pat: p, ty: payload, span: span, ctx: ctx, diags: diags),
    }
  } else if (cname == "Err" || cname == "None") {
    let payload = match ty {
      TResult(ok: _, err: err) => err,
      TAsyncResult(ok: _, err: err) => err,
      _ => THole,
    }
    return match args {
      [] => LR(ctx: ctx, diags: diags),
      [p, ..._] => bindLinearPattern(pat: p, ty: payload, span: span, ctx: ctx, diags: diags),
    }
  } else {
    // Shape ctor: field types from constructor binding if available.
    return bindLinearCtorShapeArgs(
      args: args,
      fieldTys: ctorFieldTysFromEnv(cname: cname, tenv: ctx.tenv),
      span: span,
      ctx: ctx,
      diags: diags,
    )
  }
}

function ctorFieldTysFromEnv(cname: String, tenv: TypeEnv): List<Ty> {
  // Compact checker stores ctor as TFun returning the ADT.
  return match lookupTy(tenv: tenv, name: cname) {
    TFun(labels: _, params: params, ret: _) => params,
    _ => [],
  }
}

function bindLinearCtorShapeArgs(
  args: List<Pattern>,
  fieldTys: List<Ty>,
  span: Span,
  ctx: LCtx,
  diags: List<Diagnostic>,
): LR {
  return match args {
    [] => LR(ctx: ctx, diags: diags),
    [p, ...prest] => match fieldTys {
      [] => {
        let r0 = bindLinearPattern(pat: p, ty: THole, span: span, ctx: ctx, diags: diags)
        produce bindLinearCtorShapeArgs(
          args: prest,
          fieldTys: [],
          span: span,
          ctx: r0.ctx,
          diags: r0.diags,
        )
      },
      [fty, ...frest] => {
        let r0 = bindLinearPattern(pat: p, ty: fty, span: span, ctx: ctx, diags: diags)
        produce bindLinearCtorShapeArgs(
          args: prest,
          fieldTys: frest,
          span: span,
          ctx: r0.ctx,
          diags: r0.diags,
        )
      },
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
    [b, ...rest] => if (b.live) {
      produce match lenvLookup(env: entry, name: b.name) {
        Some(LBind(name: _, span: _, live: true)) => drainNewLiveGo(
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
