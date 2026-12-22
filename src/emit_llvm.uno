// POSIX LLVM IR codegen — multi-module amalgamation for selfhost.
// Emits the complete runtime plus exact host adapters; clang links generated
// artifacts and named system libraries only.

import "uno:list"
import "uno:string"
import "uno:vector" as vector
import { type Vector } from "uno:vector"
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:text_builder" as textBuilder
import {
  type =Builder,
  Appended,
  LimitExceeded,
  Measured,
} from "uno:text_builder"
import { type Ordering, Less, Equal, Greater } from "uno:core"
import "posix:io"
import { Present, Missing } from "posix:fs"
import "posix:env"
import "file:./target.uno" as nativeTarget
import { type Target } from "file:./target.uno"
import "file:./host_fs.uno" as hostFs
import "file:./util.uno" as util
import { type Pred, Yes, No } from "file:./util.uno"
import { type Span, Span } from "file:./diag.uno"
import "file:./ast.uno" as ast
import "file:./names.uno" as nameRoles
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
  type Pattern,
  type ExternFn,
  type ExternImpl,
  type ExternType,
  type ExternStorageOperation,
  type ExternStorageSelector,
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
  type BinOp,
  type PipeOp,
  type UnaOp,
  type NamedValue,
  NamedValue,
  type LabeledValue,
  LabeledValue,
  type MatchArm,
  type TemplateInterpolation,
  type DictionaryEntry,
  type ConstructorPatternField,
  type ResolvedConstructorPattern,
  Module,
  DFunction,
  DLet,
  DTypeEquation,
  DTypeSubset,
  DType,
  DExtern,
  DExternTarget,
  ExternImpl,
  ExternCallback,
  ExternWeb,
  ExternPosix,
  ExternImplementations,
  ExternDeclarations,
  ExternType,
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
  ExternStorageValue,
  ExternStorageField,
  ExternStorageSlot,
  ExternStorageIndex,
  ExternStorageIndexedField,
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
  ImpPlain,
  ImpAlias,
  ImpNamed,
  ImportItem,
  EInt,
  EFloat,
  EBool,
  EStr,
  ETemplate,
  EVar,
  ECall,
  EBinary,
  EUnary,
  EExternBorrowAtBytes,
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
  CtorNullary,
  CtorPayload,
  CtorShape,
  PWild,
  PBind,
  PAlias,
  PLitInt,
  PLitStr,
  PLitBool,
  PLitVoid,
  PCtor,
  PResolvedCtor,
  PList,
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
  TENamed,
  TEVoid,
  TEFun,
  TERecord,
  TEHole,
} from "file:./ast.uno"
import "file:./modules.uno" as modules
import "file:./check.uno" as check
import { type ImportedExternType, type CodegenLowerEnv } from "file:./check.uno"
import { type LoadedModule, type ModuleMerkleKey, LoadedModule, SourceImplementation, CanonicalRuntime, OptimizedWebRuntime } from "file:./modules.uno"

type Alias = Alias(name: String, prefix: String)
/// What a written type says, independent of any one signature table. A nominal
/// name may turn out to have no known layout; only `staticType` decides that.
type DeclaredType = DeclaredInt | DeclaredBool | DeclaredFloat | DeclaredNominal(key: String) | DeclaredOther
/// A parameter or constructor field in declaration order.
type TypedSlot = TypedSlot(name: String, ty: DeclaredType)
type ConstructorLayout = ConstructorLayout(name: String, fields: List<TypedSlot>)
/// How one value crosses a private source entry.
type NativeWord = TaggedWord | IntWord | BoolWord | FloatWord
/// Every signature has a borrowed C entry. Source functions also have an owning
/// tail entry, whose parameter words follow from their types. Its result word is
/// stored because tail calls can require a tagged result (see `resultWord`).
/// Constructors with fields have two owning entries: one that allocates and one
/// that may rebuild a dead block in place.
type NativeCallAbi = BorrowedCall | OwningSourceCall(result: NativeWord) | OwningConstructorCall
type FnSig =
  | FnSig(mangled: String, params: List<TypedSlot>, abi: NativeCallAbi, result: DeclaredType)
  | ModuleValue(mangled: String, ty: DeclaredType)
  /// Locates a declared type in `SigTable.nominals`.
  | NominalType(mangled: String, index: Int)

function fnSigMangled(signature: FnSig): String {
  return match signature {
    FnSig(mangled, _, _, _) | ModuleValue(mangled, _) | NominalType(mangled, _) => mangled,
  }
}

type ExprPosition = ValuePosition | ReturnPosition
type SourceEntry = SourceEntry(symbol: String, parameters: List<NativeWord>, result: NativeWord)
type NativeCallTransfer = BorrowedInvocation | OwnedInvocation(entry: SourceEntry) | ConstructorInvocation
/// What the types written in the program prove about a value's representation.
/// `StaticNominal` is a heap value built by one of the constructors at `index`
/// in `SigTable.nominals`. `UnknownValue` covers every other heap value and
/// everything unproven, including parameters whose type is a type variable. The
/// kind of an emitted value is part of its spelling (see `valueScalar`), so the
/// two cannot disagree.
type StaticType = StaticInt | StaticBool | StaticFloat | StaticUnit | StaticNominal(index: Int) | UnknownValue
type LocalSlot = LocalSlot(slot: String, scalar: StaticType)
/// One entry of the lexical stack at the current emission point, newest first.
/// Reads after the current expression sit above the bindings they can resolve
/// to, so a read is a binding's last use when no newer entry names it.
type Local =
  | NamedLocal(name: String, binding: LocalSlot, lifetime: LocalLifetime)
  /// Keeps one evaluated register alive until its consumer takes it. It
  /// participates in exit cleanup but cannot be named or captured.
  | TemporaryOwner(register: String, slot: String)
  /// Names that expressions evaluated after the current one may read.
  | PendingReads(names: NameSet)
  /// The current expression's value leaves the function, so the reads recorded
  /// below this entry never run after it.
  | FunctionExit
  /// A frame slot holding null or one dead constructor block with room for
  /// exactly `arity` fields. The slot owns the block, not its former fields.
  | ReusableBlock(slot: String, arity: Int)
  /// Names this function passes to the host with `*`, below every binding.
  | HostBorrows(names: List<String>)
  /// This function returns an untagged word. Below every binding.
  | ReturnsWord(word: NativeWord)
/// A host function may keep a borrowed address after its call returns, so a
/// local borrowed anywhere in the function keeps its value until its scope ends.
type LocalLifetime = UntilLastUse | WholeScope
type LocalRead = LocalRead(binding: LocalSlot, isLastUse: Bool)
type SlotScalar = SlotScalar(slot: String, scalar: StaticType)
type InternedStr =
  | InternedString(text: String, id: Int, limit: Int)
  /// Marks the first ID owned by one isolated emission job. New entries are
  /// prepended before this marker; the shared interner tail remains borrowed.
  | InternedStringRange(nextId: Int, limit: Int)

type SigQuad = SigQuad(
  b0: List<FnSig>,
  b1: List<FnSig>,
  b2: List<FnSig>,
  b3: List<FnSig>,
)

export type SigTable = SigTable(
  private q0: SigQuad,
  private q1: SigQuad,
  private q2: SigQuad,
  private q3: SigQuad,
  /// Constructors of each declared type, at the index its `NominalType` names.
  private nominals: Vector<NamedValue<List<ConstructorLayout>>>,
)

function emptySigTable(): SigTable {
  let empty = SigQuad(b0: [], b1: [], b2: [], b3: [])
  return SigTable(q0: empty, q1: empty, q2: empty, q3: empty, nominals: vector.empty())
}

function sigHash16(mangled: String): Int {
  let len = string.utf8ByteLength(of: mangled)
  let first = string.firstUtf8Byte(of: mangled)
  let s1 = match first * 31 { Ok(v) => v, Err(_) => first }
  let s2 = match len * 17 { Ok(v) => v, Err(_) => len }
  let raw = match s1 + s2 { Ok(v) => v, Err(_) => len }
  return match raw % 16 {
    Ok(r) => if (r < 0) { produce 0 } else { produce r },
    Err(_) => 0,
  }
}

function sigQuadGet(q: SigQuad, slot: Int): List<FnSig> {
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

function sigQuadPrepend(q: SigQuad, slot: Int, item: FnSig): SigQuad {
  if (slot == 0) {
    return SigQuad(b0: list.prepend(item: item, onto: q.b0), b1: q.b1, b2: q.b2, b3: q.b3)
  } else if (slot == 1) {
    return SigQuad(b0: q.b0, b1: list.prepend(item: item, onto: q.b1), b2: q.b2, b3: q.b3)
  } else if (slot == 2) {
    return SigQuad(b0: q.b0, b1: q.b1, b2: list.prepend(item: item, onto: q.b2), b3: q.b3)
  } else {
    return SigQuad(b0: q.b0, b1: q.b1, b2: q.b2, b3: list.prepend(item: item, onto: q.b3))
  }
}

function sigTableBucket(sigs: SigTable, mangled: String): List<FnSig> {
  let h = sigHash16(mangled: mangled)
  let hi = match h / 4 { Ok(v) => v, Err(_) => 0 }
  let lo = match h % 4 { Ok(v) => v, Err(_) => 0 }
  if (hi == 0) {
    return sigQuadGet(q: sigs.q0, slot: lo)
  } else if (hi == 1) {
    return sigQuadGet(q: sigs.q1, slot: lo)
  } else if (hi == 2) {
    return sigQuadGet(q: sigs.q2, slot: lo)
  } else {
    return sigQuadGet(q: sigs.q3, slot: lo)
  }
}

function sigTableInsertIfAbsent(sigs: SigTable, binding: FnSig): SigTable {
  let mangled = fnSigMangled(signature: binding)
  let bucket = sigTableBucket(sigs: sigs, mangled: mangled)
  return match lookupSignatureInBucket(sigs: bucket, mangled: mangled) {
    Some(_) => sigs,
    None => {
      let h = sigHash16(mangled: mangled)
      let hi = match h / 4 { Ok(v) => v, Err(_) => 0 }
      let lo = match h % 4 { Ok(v) => v, Err(_) => 0 }
      produce if (hi == 0) {
        produce SigTable(q0: sigQuadPrepend(q: sigs.q0, slot: lo, item: binding), q1: sigs.q1, q2: sigs.q2, q3: sigs.q3, nominals: sigs.nominals)
      } else if (hi == 1) {
        produce SigTable(q0: sigs.q0, q1: sigQuadPrepend(q: sigs.q1, slot: lo, item: binding), q2: sigs.q2, q3: sigs.q3, nominals: sigs.nominals)
      } else if (hi == 2) {
        produce SigTable(q0: sigs.q0, q1: sigs.q1, q2: sigQuadPrepend(q: sigs.q2, slot: lo, item: binding), q3: sigs.q3, nominals: sigs.nominals)
      } else {
        produce SigTable(q0: sigs.q0, q1: sigs.q1, q2: sigs.q2, q3: sigQuadPrepend(q: sigs.q3, slot: lo, item: binding), nominals: sigs.nominals)
      }
    },
  }
}

/// Record the constructors of one declared type, whose name is its `nominalKey`.
/// If two distinct modules collide on the same mangled key with different layouts,
/// clear the slot so field reads fall back to runtime name lookup.
function sigTableInsertNominal(sigs: SigTable, nominal: NamedValue<List<ConstructorLayout>>): SigTable {
  return match lookupSignature(sigs: sigs, mangled: nominal.name) {
    Some(NominalType(_, existingIndex)) => match vector.get(of: sigs.nominals, at: existingIndex) {
      Some(existing) if existing.value == nominal.value => sigs,
      Some(_) => match vector.set(in: sigs.nominals, at: existingIndex, value: NamedValue(name: nominal.name, value: [])) {
        Ok(updated) => SigTable(q0: sigs.q0, q1: sigs.q1, q2: sigs.q2, q3: sigs.q3, nominals: updated),
        Err(_) => sigs,
      },
      None => sigs,
    },
    Some(_) => sigs,
    None => {
      let index = vector.length(of: sigs.nominals)
      let named = sigTableInsertIfAbsent(sigs: sigs, binding: NominalType(mangled: nominal.name, index: index))
      produce SigTable(
        q0: named.q0, q1: named.q1, q2: named.q2, q3: named.q3, nominals: vector.push(onto: sigs.nominals, item: nominal),
      )
    },
  }
}

type DeclEmitJob = DeclEmitJob(
  decl: Decl,
  prefix: String,
  aliases: List<Alias>,
  entryPath: String,
  modPath: String,
  overridden: List<String>,
  sigs: SigTable,
  selectedMain: String,
  stringFrom: Int,
  stringTo: Int,
)

type StrQuad = StrQuad(
  b0: List<InternedStr>,
  b1: List<InternedStr>,
  b2: List<InternedStr>,
  b3: List<InternedStr>,
)

type StrTable = StrTable(
  q0: StrQuad,
  q1: StrQuad,
  q2: StrQuad,
  q3: StrQuad,
  nextId: Int,
  limit: Int,
  rangeBase: Int,
  maxId: Int,
  merged: List<List<InternedStr>>,
)

function emptyStrQuad(): StrQuad {
  return StrQuad(b0: [], b1: [], b2: [], b3: [])
}

function emptyStrTable(): StrTable {
  return StrTable(
    q0: emptyStrQuad(),
    q1: emptyStrQuad(),
    q2: emptyStrQuad(),
    q3: emptyStrQuad(),
    nextId: 0,
    limit: 9007199254740990,
    rangeBase: -1,
    maxId: -1,
    merged: [],
  )
}

function rangeStrTable(from: Int, limit: Int): StrTable {
  return StrTable(
    q0: emptyStrQuad(),
    q1: emptyStrQuad(),
    q2: emptyStrQuad(),
    q3: emptyStrQuad(),
    nextId: from,
    limit: limit,
    rangeBase: from,
    maxId: from,
    merged: [],
  )
}

type ModuleLowerJob = ModuleLowerJob(
  loaded: LoadedModule,
  filtered: Module,
  allMods: List<LoadedModule>,
  allowSplit: Pred,
)

type LoweredModuleItem = LoweredModuleItem(
  path: String,
  lowered: Module,
  externTypes: List<ImportedExternType>,
)

type ModuleLowerOutcome =
  | LoweredReady(item: LoweredModuleItem)
  | LoweredDeferred(
      path: String,
      imports: List<Import>,
      decls: List<Decl>,
      declCount: Int,
      env: CodegenLowerEnv,
      externTypes: List<ImportedExternType>,
    )

type LowerDeclJob = LowerDeclJob(decl: Decl, env: CodegenLowerEnv)

type PreparedModuleDecls = PreparedModuleDecls(
  decls: List<Decl>,
  prefix: String,
  aliases: List<Alias>,
  modPath: String,
  overridden: List<String>,
)

type DeclEmitOutcome = DeclEmitted(
  code: String,
  strings: List<InternedStr>,
  pendingFunctions: String,
)

type DeclEmitJobs = DeclEmitJobs(jobs: List<DeclEmitJob>, nextStringId: Int)

extern "rt:compiler/module_check" {
  function availableProcessors as emitAvailableProcessors(unused: Int): Result<Int, Int>
  function run as runDeclEmitBatch(
    jobs: List<DeclEmitJob>,
    operation: (job: DeclEmitJob) => DeclEmitOutcome,
    lanes: Int,
  ): Result<List<DeclEmitOutcome>, Int>
  function run as runLowerModuleBatch(
    jobs: List<ModuleLowerJob>,
    operation: (job: ModuleLowerJob) => ModuleLowerOutcome,
    lanes: Int,
  ): Result<List<ModuleLowerOutcome>, Int>
  function run as runLowerDeclBatch(
    jobs: List<LowerDeclJob>,
    operation: (job: LowerDeclJob) => Decl,
    lanes: Int,
  ): Result<List<Decl>, Int>
}
type EmitMeta = EmitMeta(
  tmp: Int,
  strs: StrTable,
  entryMain: String,
  hasMain: Pred,
  /// Lexical name → unique alloca slot, newest binding first.
  locals: List<Local>,
  /// Index in `code` right after current function's `entry:\n` (body starts here).
  /// Used to hoist allocas so they dominate every match/if arm. -1 = none.
  entryAt: Int,
  /// Pending entry-block allocas for the current function (flushed on finish).
  entryAllocas: String,
  /// Function already emitted `ret` (early `return`); do not emit a second ret.
  fnDone: Pred,
  /// Mangled function name → param names (for labeled-arg reorder).
  sigs: SigTable,
  /// Deferred lambda defines (appended at module end).
  pendingFns: String,
  /// Join of the static scalar knowledge of every value stored so far into
  /// each open result slot, newest slot first.
  slotScalars: List<SlotScalar>,
)

type =EmitSt = EmitSt(code: =Builder, meta: EmitMeta)

function packState(
  code: =Builder,
  tmp: Int,
  strs: StrTable,
  entryMain: String,
  hasMain: Pred,
  locals: List<Local>,
  entryAt: Int,
  entryAllocas: String,
  fnDone: Pred,
  sigs: SigTable,
  pendingFns: String,
  slotScalars: List<SlotScalar>,
): =EmitSt {
  return EmitSt(
    code: code,
    meta: EmitMeta(
      tmp: tmp,
      strs: strs,
      entryMain: entryMain,
      hasMain: hasMain,
      locals: locals,
      entryAt: entryAt,
      entryAllocas: entryAllocas,
      fnDone: fnDone,
      sigs: sigs,
      pendingFns: pendingFns,
      slotScalars: slotScalars,
    ),
  )
}

function markFnDone(st: =EmitSt): =EmitSt {
  let EmitSt(=code, meta) = st
let EmitMeta(tmp, strs, entryMain, hasMain, locals, entryAt, entryAllocas, _, sigs, pendingFns, slotScalars) = meta
  return packState(
    code: code,
    tmp: tmp,
    strs: strs,
    entryMain: entryMain,
    hasMain: hasMain,
    locals: locals,
    entryAt: entryAt,
    entryAllocas: entryAllocas,
    fnDone: Yes,
    sigs: sigs,
    pendingFns: pendingFns,
    slotScalars: slotScalars,
  )
}

function clearFnDone(st: =EmitSt): =EmitSt {
  let EmitSt(=code, meta) = st
let EmitMeta(tmp, strs, entryMain, hasMain, locals, entryAt, entryAllocas, _, sigs, pendingFns, slotScalars) = meta
  return packState(
    code: code,
    tmp: tmp,
    strs: strs,
    entryMain: entryMain,
    hasMain: hasMain,
    locals: locals,
    entryAt: entryAt,
    entryAllocas: entryAllocas,
    fnDone: No,
    sigs: sigs,
    pendingFns: pendingFns,
    slotScalars: slotScalars,
  )
}

function manglePath(path: String): String {
  return modules.manglePath(path: path)
}

function resolveFileImport(fromPath: String, importPath: String): String {
  return modules.resolveFileImport(fromPath: fromPath, importPath: importPath)
}

function llvmCoreTypeDefs(): String {
  return "%UnoVal = type { i64, i64 }\n"
    + "%UnoObjectHeader = type { i64, i64, i64 }\n"
    + "%UnoArcChildren = type { %UnoObjectHeader, i64 }\n"
    + "%UnoArcString = type { %UnoObjectHeader, i64, i64, i64, i64, %UnoVal, ptr, ptr, i64, i64, ptr }\n"
    + "%UnoArcStringCache = type { i64, i64, i64 }\n"
    + "%UnoArcReservation = type { %UnoObjectHeader, i64 }\n"
    + "%UnoArcWrapper = type { %UnoObjectHeader, i64, %UnoVal }\n"
    + "%UnoArcField = type { ptr, i64 }\n"
    + "%UnoArcSchema = type { ptr, i64, i64, ptr }\n"
    + "%UnoArcNamed = type { %UnoObjectHeader, ptr, i64 }\n"
    + "%UnoArcClosure = type { %UnoObjectHeader, ptr, i64, %UnoVal, ptr }\n%UnoClosureEntry = type { ptr, ptr, %UnoVal }\n"
    + "%UnoArcList = type { %UnoObjectHeader, i64, i64, %UnoVal, %UnoVal, ptr }\n"
    + "%UnoArcListCache = type { i64, i64 }\n"
}

function llvmRuntimeGlobals(): String {
  return "@uno_arc_live_objects = private global i64 0, align 64\n"
    + "@.str.arc.alloc = private unnamed_addr constant [33 x i8] c\"ARC allocation failed or invalid\\00\"\n\n"
    + "@.str.type_env.layout = private unnamed_addr constant [32 x i8] c\"invalid compiler TypeEnv layout\\00\"\n\n"
    + "@.str.operator.invalid = private unnamed_addr constant [31 x i8] c\"invalid operator operand types\\00\"\n"
    + "@.str.arc.named = private unnamed_addr constant [9 x i8] c\"ArcProbe\\00\"\n"
    + "@.str.arc.other = private unnamed_addr constant [11 x i8] c\"OtherProbe\\00\"\n"
    + "@.str.arc.null = private unnamed_addr constant [8 x i8] c\"ArcNull\\00\"\n"
    + "@.str.arc.value = private unnamed_addr constant [6 x i8] c\"value\\00\"\n"
    + "@.str.arc.none = private unnamed_addr constant [5 x i8] c\"None\\00\"\n"
    + "@.str.arc.some = private unnamed_addr constant [5 x i8] c\"Some\\00\"\n"
    + "@.str.arc.ok = private unnamed_addr constant [3 x i8] c\"Ok\\00\"\n"
    + "@.str.arc.err = private unnamed_addr constant [4 x i8] c\"Err\\00\"\n"
    + "@.str.arc.dict = private unnamed_addr constant [5 x i8] c\"Dict\\00\"\n"
    + "@.str.arc.entries = private unnamed_addr constant [8 x i8] c\"entries\\00\"\n"
    + "@.str.arc.key = private unnamed_addr constant [4 x i8] c\"key\\00\"\n"
    + "@.str.inspect.void = private unnamed_addr constant [5 x i8] c\"void\\00\"\n"
    + "@.str.inspect.true = private unnamed_addr constant [5 x i8] c\"true\\00\"\n"
    + "@.str.inspect.false = private unnamed_addr constant [6 x i8] c\"false\\00\"\n"
    + "@.str.inspect.function = private unnamed_addr constant [11 x i8] c\"<function>\\00\"\n"
    + "@.str.inspect.invalid = private unnamed_addr constant [16 x i8] c\"<invalid-value>\\00\"\n"
    + "@.str.inspect.open_list = private unnamed_addr constant [2 x i8] c\"[\\00\"\n"
    + "@.str.inspect.close_list = private unnamed_addr constant [2 x i8] c\"]\\00\"\n"
    + "@.str.inspect.separator = private unnamed_addr constant [3 x i8] c\", \\00\"\n"
    + "@.str.inspect.quote = private unnamed_addr constant [2 x i8] c\"\\22\\00\"\n"
    + "@.str.inspect.open = private unnamed_addr constant [2 x i8] c\"(\\00\"\n"
    + "@.str.inspect.close = private unnamed_addr constant [2 x i8] c\")\\00\"\n"
    + "@.str.inspect.open_record = private unnamed_addr constant [3 x i8] c\"{ \\00\"\n"
    + "@.str.inspect.close_record = private unnamed_addr constant [3 x i8] c\" }\\00\"\n"
    + "@.str.inspect.close_brace = private unnamed_addr constant [2 x i8] c\"}\\00\"\n"
    + "@.str.inspect.colon = private unnamed_addr constant [3 x i8] c\": \\00\"\n"
    + "@.str.inspect.int_format = private unnamed_addr constant [5 x i8] c\"%lld\\00\"\n"
    + "@.str.inspect.float_format = private unnamed_addr constant [6 x i8] c\"%.17g\\00\"\n"
    + "@.str.panic.prefix = private unnamed_addr constant [12 x i8] c\"uno panic: \\00\"\n"
    + "@.str.panic.match = private unnamed_addr constant [23 x i8] c\"non-exhaustive match: \\00\"\n"
    + "@.uno.arc.probe.fields = private constant [1 x %UnoArcField] [%UnoArcField { ptr @.str.arc.value, i64 5 }]\n"
    + "@.uno.arc.probe.schema = private constant %UnoArcSchema { ptr @.str.arc.named, i64 9, i64 1, ptr @.uno.arc.probe.fields }\n"
    + "@.uno.arc.probe.other.schema = private constant %UnoArcSchema { ptr @.str.arc.other, i64 9, i64 1, ptr @.uno.arc.probe.fields }\n"
    + "@.uno.arc.probe.record.schema = private constant %UnoArcSchema { ptr @.str.arc.named, i64 10, i64 1, ptr @.uno.arc.probe.fields }\n"
    + "@.uno.arc.null.fields = private constant [0 x %UnoArcField] zeroinitializer\n"
    + "@.uno.arc.null.schema = private constant %UnoArcSchema { ptr @.str.arc.null, i64 9, i64 0, ptr @.uno.arc.null.fields }\n"
    + "@.uno.arc.probe.nullary = private constant %UnoArcNamed { %UnoObjectHeader { i64 -1, i64 4, i64 0 }, ptr @.uno.arc.null.schema, i64 0 }\n\n"
    + "@.uno.arc.empty.list = private constant %UnoArcList { %UnoObjectHeader { i64 -1, i64 6, i64 0 }, i64 0, i64 0, %UnoVal zeroinitializer, %UnoVal zeroinitializer, ptr null }\n\n"
    + "@.uno.arc.empty.bytes = private unnamed_addr constant [1 x i8] zeroinitializer\n"
    + "@.uno.arc.empty.string = private constant %UnoArcString { %UnoObjectHeader { i64 -1, i64 2, i64 0 }, i64 0, i64 5, i64 3, i64 0, %UnoVal zeroinitializer, ptr @.uno.arc.empty.bytes, ptr null, i64 32, i64 0, ptr null }\n\n"
}

export function emitRuntimeUnitIr(selectedTarget: Target): String {
  let =st0 = packState(
    code: textBuilder.create(maximumBytes: 9007199254740990, firstAllocationBytes: 1024),
    tmp: 0,
    strs: emptyStrTable(),
    entryMain: "",
    hasMain: No,
    locals: [],
    entryAt: -1,
    entryAllocas: "",
    fnDone: No,
    sigs: emptySigTable(),
    pendingFns: "",
    slotScalars: [],
  )
  let =st1 = internCoreTags(st: st0)
  let EmitSt(=b, meta) = st1
  textBuilder.discard(builder: b)
  let coreStrs = emitStrConsts(strs: meta.strs)
  let coreAliases = emitCoreCtorAliases(strs: meta.strs)
  let =out0 = textBuilder.create(
    maximumBytes: 9007199254740990,
    firstAllocationBytes: 65536,
  )
  let =out1 = appendBuilder(builder: out0, text: "; uno standalone runtime unit\n"
    + "target triple = \"" + nativeTarget.triple(of: selectedTarget) + "\"\n\n"
    + llvmCoreTypeDefs()
    + llvmRuntimeGlobals()
    + runtimeDecls(seed: 0) + "\n"
    + runtimeModuleCheckDeclarations(seed: 0)
    + runtimeCoreDefinitions(seed: 0)
    + runtimeOwnedStorageDefinitions(seed: 0)
    + runtimeArcDefinitions(seed: 0)
    + runtimePublicArcDefinitions(seed: 0)
    + "@.str.nonex = private unnamed_addr constant [21 x i8] c\"non-exhaustive match\\00\"\n"
    + coreStrs + "\n"
    + coreAliases + "\n")
  return textBuilder.finish(builder: out1)
}

function extractNonInternalDeclares(ir: String): String {
  let irBytes = bytes.fromUtf8(of: ir)
  let total = bytes.length(of: irBytes)
  let defNeedle = bytes.fromUtf8(of: "\ndefine ")
  let braceNeedle = bytes.fromUtf8(of: "{\n")
  let internalPrefix = bytes.fromUtf8(of: "define internal ")
  let =b0 = textBuilder.create(
    maximumBytes: 9007199254740990,
    firstAllocationBytes: 16384,
  )
  let =b1 = extractNonInternalDeclaresGo(
    irBytes: irBytes,
    total: total,
    defNeedle: defNeedle,
    braceNeedle: braceNeedle,
    internalPrefix: internalPrefix,
    from: 0,
    builder: b0,
  )
  return textBuilder.finish(builder: b1)
}

function bytesHasPrefixAt(buf: Bytes, prefix: Bytes, at: Int): Pred {
  let pLen = bytes.length(of: prefix)
  let end = match at + pLen { Ok(v) => v, Err(_) => -1 }
  if (end < 0 || end > bytes.length(of: buf)) {
    return No
  }
  return if (bytes.slice(of: buf, from: at, to: end) == prefix) {
    produce Yes
  } else {
    produce No
  }
}

function extractNonInternalDeclaresGo(
  irBytes: Bytes,
  total: Int,
  defNeedle: Bytes,
  braceNeedle: Bytes,
  internalPrefix: Bytes,
  from: Int,
  builder: =Builder,
): =Builder {
  if (from >= total) {
    return builder
  }
  let defAt = if (from == 0 && bytesHasPrefixAt(buf: irBytes, prefix: bytes.fromUtf8(of: "define "), at: 0) == Yes) {
    produce Some(0)
  } else {
    produce match bytes.indexOf(in: irBytes, needle: defNeedle, from: from) {
      None => None,
      Some(idx) => Some(match idx + 1 { Ok(v) => v, Err(_) => idx }),
    }
  }
  return match defAt {
    None => builder,
    Some(start) => {
      let afterStart = match start + 7 { Ok(v) => v, Err(_) => total }
      produce match bytes.indexOf(in: irBytes, needle: braceNeedle, from: afterStart) {
        None => builder,
        Some(braceAt) => {
          let nextFrom = match braceAt + 2 { Ok(v) => v, Err(_) => total }
          let =nextBuilder = if (bytesHasPrefixAt(buf: irBytes, prefix: internalPrefix, at: start) == Yes) {
            produce builder
          } else {
            let sigBytes = bytes.slice(of: irBytes, from: afterStart, to: braceAt)
            produce match bytes.toUtf8(of: sigBytes) {
              None => builder,
              Some(sig) => appendBuilder(builder: builder, text: "declare " + sig + "\n"),
            }
          }
          produce extractNonInternalDeclaresGo(
            irBytes: irBytes,
            total: total,
            defNeedle: defNeedle,
            braceNeedle: braceNeedle,
            internalPrefix: internalPrefix,
            from: nextFrom,
            builder: nextBuilder,
          )
        },
      }
    },
  }
}

function coreCtorAliasDeclares(): String {
  return "declare %UnoVal @Less()\ndeclare %UnoVal @Less_get()\n"
    + "declare %UnoVal @Equal()\ndeclare %UnoVal @Equal_get()\n"
    + "declare %UnoVal @Greater()\ndeclare %UnoVal @Greater_get()\n"
    + "declare %UnoVal @Keep()\ndeclare %UnoVal @Keep_get()\n"
    + "declare %UnoVal @Drop()\ndeclare %UnoVal @Drop_get()\n"
    + "declare %UnoVal @Overflow()\ndeclare %UnoVal @Overflow_get()\n"
    + "declare %UnoVal @DivisionByZero()\ndeclare %UnoVal @DivisionByZero_get()\n"
    + "declare %UnoVal @OutOfRange()\ndeclare %UnoVal @OutOfRange_get()\n"
    + "declare %UnoVal @uno_core_arithmetic_err(%UnoVal)\n"
}

export function emitModuleRuntimePreamble(selectedTarget: Target): String {
  let rtDefs = runtimeCoreDefinitions(seed: 0)
    + runtimeOwnedStorageDefinitions(seed: 0)
    + runtimeArcDefinitions(seed: 0)
    + runtimePublicArcDefinitions(seed: 0)
  let rtDeclares = extractNonInternalDeclares(ir: rtDefs)
  let =out0 = textBuilder.create(
    maximumBytes: 9007199254740990,
    firstAllocationBytes: 32768,
  )
  let =out1 = appendBuilder(builder: out0, text: "; uno modular unit\n"
    + "target triple = \"" + nativeTarget.triple(of: selectedTarget) + "\"\n\n"
    + llvmCoreTypeDefs()
    + "@.str.nonex = private unnamed_addr constant [21 x i8] c\"non-exhaustive match\\00\"\n"
    + runtimeDecls(seed: 0) + "\n"
    + runtimeModuleCheckDeclarations(seed: 0)
    + "declare { i64, i1 } @llvm.sadd.with.overflow.i64(i64, i64)\n"
    + "declare { i64, i1 } @llvm.ssub.with.overflow.i64(i64, i64)\n"
    + "declare { i64, i1 } @llvm.smul.with.overflow.i64(i64, i64)\n"
    + "declare { i64, i1 } @llvm.uadd.with.overflow.i64(i64, i64)\n"
    + "declare { i64, i1 } @llvm.umul.with.overflow.i64(i64, i64)\n"
    + "declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1 immarg)\n"
    + "declare void @llvm.memset.p0.i64(ptr, i8, i64, i1 immarg)\n"
    + "declare i32 @llvm.fshl.i32(i32, i32, i32)\n"
    + "declare i32 @llvm.fshr.i32(i32, i32, i32)\n"
    + "declare %UnoVal @uno_compiler_host_target()\n"
    + "declare %UnoVal @uno_compiler_library_root_snapshot(%UnoVal)\n"
    + "declare %UnoVal @uno_startup_main_thread_callback(%UnoVal)\n"
    + "declare %UnoVal @uno_startup_program_exit_code(%UnoVal)\n\n"
    + rtDeclares + "\n"
    + coreCtorAliasDeclares() + "\n"
    + runtimeInternalFastWrappers(seed: 0))
  return textBuilder.finish(builder: out1)
}

function emitModuleInitializerDeclares(mods: List<LoadedModule>): String {
  return match mods {
    [] => "",
    [m, ...rest] => if (nativeOwnsSource(module: m) == Yes) {
      produce emitDeclInitializerDeclares(decls: m.module.decls, prefix: manglePath(path: m.path))
        + emitModuleInitializerDeclares(mods: rest)
    } else {
      produce emitModuleInitializerDeclares(mods: rest)
    },
  }
}

function emitDeclInitializerDeclares(decls: List<Decl>, prefix: String): String {
  return match decls {
    [] => "",
    [decl, ...rest] => match decl {
      DLet(name: name, linear: _, ty: _, value: _, exported: _, span: _) =>
        "declare void @" + prefix + "_init_" + rsIdent(name: name) + "()\n"
          + emitDeclInitializerDeclares(decls: rest, prefix: prefix),
      _ => emitDeclInitializerDeclares(decls: rest, prefix: prefix),
    },
  }
}

export function emitBootUnitIr(mods: List<LoadedModule>, entryPath: String, selectedTarget: Target): String {
  let mainFn = manglePath(path: entryPath) + "_uno_main"
  let startupPrefix = manglePath(
    path: modules.libraryPath(relative: "std/posix/startup.uno"),
  )
  let initDeclares = emitModuleInitializerDeclares(mods: mods)
  let boot = emitMainBoot(
    entryMangled: mainFn,
    startupPrefix: startupPrefix,
    initializers: emitModuleInitializers(mods: mods),
  )
  return "; uno modular boot unit\n"
    + "target triple = \"" + nativeTarget.triple(of: selectedTarget) + "\"\n\n"
    + llvmCoreTypeDefs()
    + "declare void @uno_set_argv(i32, ptr)\n"
    + "declare %UnoVal @uno_v_int(i64)\n"
    + "declare i64 @uno_as_int(%UnoVal)\n"
    + "declare i32 @uno_main_exit_code(%UnoVal)\n"
    + "declare void @uno_arc_confine_thread()\n"
    + "declare void @uno_arc_unconfine_thread()\n"
    + "declare %UnoVal @" + startupPrefix + "_managedProgramThread(%UnoVal)\n"
    + "declare %UnoVal @" + startupPrefix + "_run(%UnoVal)\n"
    + "declare %UnoVal @" + mainFn + "()\n"
    + initDeclares + "\n"
    + boot
}

export function nativeOwnsModule(module: LoadedModule): Pred {
  return nativeOwnsSource(module: module)
}

export type ModularUnitBuild = ModularUnitBuild(
  private path: String,
  private prefix: String,
  private lowered: Module,
  private aliases: List<Alias>,
  private overridden: List<String>,
  private externTypes: List<ImportedExternType>,
  private metaText: String,
  private declaresText: String,
)

export function modularUnitPath(unit: ModularUnitBuild): String {
  return unit.path
}

export function modularUnitMeta(unit: ModularUnitBuild): String {
  return unit.metaText
}

export function modularUnitDeclares(unit: ModularUnitBuild): String {
  return unit.declaresText
}

export type ModularBuildPlan = ModularBuildPlan(
  units: List<ModularUnitBuild>,
  globalSigs: SigTable,
)

function serializeSigList(xs: List<FnSig>, builder: =Builder): =Builder {
  return match xs {
    [] => builder,
    [sig, ...rest] => {
      let line = match sig {
        FnSig(mangled: mangled, params: params, abi: abi, result: result) =>
          abiCode(abi: abi) + "\t" + mangled + "\t" + serializeSlots(slots: params) + "\t" + typeCode(ty: result) + "\n",
        ModuleValue(mangled: mangled, ty: ty) =>
          "V\t" + mangled + "\t\t" + typeCode(ty: ty) + "\n",
        // Written from `SigTable.nominals`; the index is local to one table.
        NominalType(mangled: _, index: _) => "",
      }
      produce serializeSigList(xs: rest, builder: appendBuilder(builder: builder, text: line))
    },
  }
}

function serializeSigQuad(q: SigQuad, builder: =Builder): =Builder {
  let =b1 = serializeSigList(xs: q.b0, builder: builder)
  let =b2 = serializeSigList(xs: q.b1, builder: b1)
  let =b3 = serializeSigList(xs: q.b2, builder: b2)
  return serializeSigList(xs: q.b3, builder: b3)
}

function serializeSigTable(sigs: SigTable): String {
  let =b0 = textBuilder.create(maximumBytes: 9007199254740990, firstAllocationBytes: 2048)
  let =b1 = serializeSigQuad(q: sigs.q0, builder: b0)
  let =b2 = serializeSigQuad(q: sigs.q1, builder: b1)
  let =b3 = serializeSigQuad(q: sigs.q2, builder: b2)
  let =b4 = serializeSigQuad(q: sigs.q3, builder: b3)
  return textBuilder.finish(builder: serializeNominals(nominals: vector.toList(of: sigs.nominals), builder: b4))
}

function serializeNominals(nominals: List<NamedValue<List<ConstructorLayout>>>, builder: =Builder): =Builder {
  return match nominals {
    [] => builder,
    [nominal, ...rest] => serializeNominals(nominals: rest, builder: appendBuilder(
      builder: builder,
      text: "T\t" + nominal.name + "\t" + util.join(
        parts: list.map(over: nominal.value, transform: (item: ConstructorLayout) => item.name + "=" + serializeSlots(slots: item.fields)),
        sep: ";",
      ) + "\t\n",
    )),
  }
}

function serializeSlots(slots: List<TypedSlot>): String {
  return util.join(parts: list.map(over: slots, transform: (item: TypedSlot) => item.name + ":" + typeCode(ty: item.ty)), sep: ",")
}

function abiCode(abi: NativeCallAbi): String {
  return match abi {
    BorrowedCall => "B",
    OwningConstructorCall => "C",
    OwningSourceCall(TaggedWord) => "O",
    OwningSourceCall(IntWord) => "Oi",
    OwningSourceCall(BoolWord) => "Ob",
    OwningSourceCall(FloatWord) => "Of",
  }
}

function abiFromCode(code: String): NativeCallAbi {
  return match code {
    "B" => BorrowedCall,
    "C" => OwningConstructorCall,
    "O" => OwningSourceCall(result: TaggedWord),
    "Oi" => OwningSourceCall(result: IntWord),
    "Ob" => OwningSourceCall(result: BoolWord),
    "Of" => OwningSourceCall(result: FloatWord),
    _ => panic("invalid native signature kind: " + code),
  }
}

function typeCode(ty: DeclaredType): String {
  return match ty {
    DeclaredInt => "i",
    DeclaredBool => "b",
    DeclaredFloat => "f",
    DeclaredNominal(key) => key,
    DeclaredOther => "-",
  }
}

function typeFromCode(code: String): DeclaredType {
  return match code {
    "i" => DeclaredInt,
    "b" => DeclaredBool,
    "f" => DeclaredFloat,
    "-" => DeclaredOther,
    _ => if (util.startsWith(s: code, prefix: nominalKeyPrefix) == Yes) {
      produce DeclaredNominal(key: code)
    } else {
      produce panic("invalid native signature type: " + code)
    },
  }
}

function unoValParamTypes(n: Int, acc: String): String {
  if (n <= 0) {
    return acc
  }
  let next = if (acc == "") { produce "%UnoVal" } else { produce acc + ", %UnoVal" }
  return unoValParamTypes(n: match n - 1 { Ok(v) => v, Err(_) => 0 }, acc: next)
}

function declaresFromSigList(xs: List<FnSig>, prefixWithUnderscore: String, builder: =Builder): =Builder {
  return match xs {
    [] => builder,
    [sig, ...rest] => {
      let piece = match sig {
        FnSig(mangled: mangled, params: params, abi: OwningSourceCall(result: result), result: _) =>
          if (util.startsWith(s: mangled, prefix: prefixWithUnderscore) == Yes) {
            let n = match list.length(of: params) { Ok(v) => v, Err(_) => 0 }
            let entry = sourceEntry(mangled: mangled, params: params, result: result)
            produce "declare %UnoVal @" + mangled + "(" + unoValParamTypes(n: n, acc: "") + ")\n"
              + "declare hidden tailcc " + wordIr(word: entry.result) + " @" + entry.symbol + "("
              + util.join(parts: list.map(over: entry.parameters, transform: (item: NativeWord) => wordIr(word: item)), sep: ", ") + ")\n"
          } else { produce "" },
        FnSig(mangled: mangled, params: params, abi: BorrowedCall, result: _) =>
          if (util.startsWith(s: mangled, prefix: prefixWithUnderscore) == Yes) {
            let n = match list.length(of: params) { Ok(v) => v, Err(_) => 0 }
            let pts = unoValParamTypes(n: n, acc: "")
            produce "declare %UnoVal @" + mangled + "(" + pts + ")\n"
          } else { produce "" },
        FnSig(mangled: mangled, params: params, abi: OwningConstructorCall, result: _) =>
          if (util.startsWith(s: mangled, prefix: prefixWithUnderscore) == Yes) {
            let n = match list.length(of: params) { Ok(v) => v, Err(_) => 0 }
            let pts = unoValParamTypes(n: n, acc: "")
            produce "declare %UnoVal @" + mangled + "(" + pts + ")\n"
              + "declare hidden tailcc %UnoVal @" + owningFunctionName(mangled: mangled) + "(" + pts + ")\n"
              + "declare hidden tailcc %UnoVal @" + rebuildingConstructorName(mangled: mangled) + "(ptr, " + pts + ")\n"
          } else { produce "" },
        ModuleValue(mangled: mangled, ty: _) =>
          if (util.startsWith(s: mangled, prefix: prefixWithUnderscore) == Yes) {
            let pLen = string.length(of: prefixWithUnderscore)
            let localName = string.slice(of: mangled, from: pLen, to: string.length(of: mangled))
            produce "declare %UnoVal @" + prefixWithUnderscore + "get_" + localName + "()\n"
          } else { produce "" },
        NominalType(mangled: _, index: _) => "",
      }
      produce declaresFromSigList(
        xs: rest,
        prefixWithUnderscore: prefixWithUnderscore,
        builder: if (piece == "") { produce builder } else { produce appendBuilder(builder: builder, text: piece) },
      )
    },
  }
}

function declaresFromSigQuad(q: SigQuad, prefixWithUnderscore: String, builder: =Builder): =Builder {
  let =b1 = declaresFromSigList(xs: q.b0, prefixWithUnderscore: prefixWithUnderscore, builder: builder)
  let =b2 = declaresFromSigList(xs: q.b1, prefixWithUnderscore: prefixWithUnderscore, builder: b1)
  let =b3 = declaresFromSigList(xs: q.b2, prefixWithUnderscore: prefixWithUnderscore, builder: b2)
  return declaresFromSigList(xs: q.b3, prefixWithUnderscore: prefixWithUnderscore, builder: b3)
}

function declaresForTypeCtors(decls: List<Decl>, prefix: String, builder: =Builder): =Builder {
  return match decls {
    [] => builder,
    [d, ...rest] => match d {
      DType(name: _, linear: _, generics: _, ctors: ctors, exported: _, span: _) =>
        declaresForTypeCtors(
          decls: rest,
          prefix: prefix,
          builder: declaresForCtorList(ctors: ctors, prefix: prefix, builder: builder),
        ),
      _ => declaresForTypeCtors(decls: rest, prefix: prefix, builder: builder),
    },
  }
}

function declaresForCtorList(ctors: List<Ctor>, prefix: String, builder: =Builder): =Builder {
  return match ctors {
    [] => builder,
    [c, ...rest] => {
      let line = match c {
        CtorNullary(name: name) =>
          "declare %UnoVal @" + prefix + "_" + name + "_get()\n"
            + "declare %UnoVal @" + prefix + "_" + name + "()\n",
        // Constructors with fields are declared from their signatures.
        CtorPayload(name: _, ty: _) | CtorShape(name: _, fields: _) => "",
      }
      produce declaresForCtorList(
        ctors: rest,
        prefix: prefix,
        builder: if (line == "") { produce builder } else { produce appendBuilder(builder: builder, text: line) },
      )
    },
  }
}

function buildModuleDeclares(sigs: SigTable, decls: List<Decl>, prefix: String): String {
  let p = prefix + "_"
  let =b0 = textBuilder.create(maximumBytes: 9007199254740990, firstAllocationBytes: 2048)
  let =b1 = declaresFromSigQuad(q: sigs.q0, prefixWithUnderscore: p, builder: b0)
  let =b2 = declaresFromSigQuad(q: sigs.q1, prefixWithUnderscore: p, builder: b1)
  let =b3 = declaresFromSigQuad(q: sigs.q2, prefixWithUnderscore: p, builder: b2)
  let =b4 = declaresFromSigQuad(q: sigs.q3, prefixWithUnderscore: p, builder: b3)
  let =b5 = declaresForTypeCtors(decls: decls, prefix: prefix, builder: b4)
  return textBuilder.finish(builder: b5)
}

function mergeSigList(xs: List<FnSig>, target: SigTable): SigTable {
  return match xs {
    [] => target,
    // Indices belong to the source table; `mergeSigTable` assigns new ones.
    [NominalType(mangled: _, index: _), ...rest] => mergeSigList(xs: rest, target: target),
    [sig, ...rest] => mergeSigList(xs: rest, target: sigTableInsertIfAbsent(sigs: target, binding: sig)),
  }
}

function mergeSigQuad(q: SigQuad, target: SigTable): SigTable {
  let s1 = mergeSigList(xs: q.b0, target: target)
  let s2 = mergeSigList(xs: q.b1, target: s1)
  let s3 = mergeSigList(xs: q.b2, target: s2)
  return mergeSigList(xs: q.b3, target: s3)
}

function mergeSigTable(src: SigTable, dst: SigTable): SigTable {
  let s1 = mergeSigQuad(q: src.q0, target: dst)
  let s2 = mergeSigQuad(q: src.q1, target: s1)
  let s3 = mergeSigQuad(q: src.q2, target: s2)
  let s4 = mergeSigQuad(q: src.q3, target: s3)
  return vector.fold(over: src.nominals, from: s4, with: (accumulated: SigTable, item: NamedValue<List<ConstructorLayout>>) =>
    sigTableInsertNominal(sigs: accumulated, nominal: item))
}

function splitAsciiBytes(buf: Bytes, sepByte: Bytes, from: Int, total: Int, acc: List<String>): List<String> {
  if (from > total) {
    return list.reverse(of: acc)
  }
  return match bytes.indexOf(in: buf, needle: sepByte, from: from) {
    None => {
      let piece = match bytes.toUtf8(of: bytes.slice(of: buf, from: from, to: total)) {
        Some(s) => s,
        None => "",
      }
      produce list.reverse(of: list.prepend(item: piece, onto: acc))
    },
    Some(idx) => {
      let piece = match bytes.toUtf8(of: bytes.slice(of: buf, from: from, to: idx)) {
        Some(s) => s,
        None => "",
      }
      let next = match idx + bytes.length(of: sepByte) { Ok(v) => v, Err(_) => total }
      produce splitAsciiBytes(
        buf: buf,
        sepByte: sepByte,
        from: next,
        total: total,
        acc: list.prepend(item: piece, onto: acc),
      )
    },
  }
}

function splitAscii(text: String, separator: String): List<String> {
  if (text == "") {
    return []
  }
  let b = bytes.fromUtf8(of: text)
  return splitAsciiBytes(buf: b, sepByte: bytes.fromUtf8(of: separator), from: 0, total: bytes.length(of: b), acc: [])
}

function parseSlots(csv: String): List<TypedSlot> {
  return list.map(over: splitAscii(text: csv, separator: ","), transform: (item: String) => match splitAscii(text: item, separator: ":") {
    [name, code] => TypedSlot(name: name, ty: typeFromCode(code: code)),
    _ => panic("invalid cached native parameter: " + item),
  })
}

function parseLayouts(text: String): List<ConstructorLayout> {
  return list.map(over: splitAscii(text: text, separator: ";"), transform: (item: String) => match splitAscii(text: item, separator: "=") {
    [name, fields] => ConstructorLayout(name: name, fields: parseSlots(csv: fields)),
    _ => panic("invalid cached native constructor: " + item),
  })
}

function parseSigsLines(lines: List<String>, sigs: SigTable): SigTable {
  return match lines {
    [] => sigs,
    [line, ...rest] => if (line == "") {
      produce parseSigsLines(lines: rest, sigs: sigs)
    } else {
      let lb = bytes.fromUtf8(of: line)
      let parts = splitAsciiBytes(buf: lb, sepByte: bytes.fromUtf8(of: "\t"), from: 0, total: bytes.length(of: lb), acc: [])
      let next = match parts {
        ["V", mangled, _, ty] => sigTableInsertIfAbsent(sigs: sigs, binding: ModuleValue(mangled: mangled, ty: typeFromCode(code: ty))),
        ["T", key, constructors, _] => sigTableInsertNominal(sigs: sigs, nominal: NamedValue(name: key, value: parseLayouts(text: constructors))),
        [abi, mangled, pCsv, result] => sigTableInsertIfAbsent(sigs: sigs, binding: FnSig(
          mangled: mangled, params: parseSlots(csv: pCsv), abi: abiFromCode(code: abi), result: typeFromCode(code: result),
        )),
        _ => panic("invalid cached native signature: " + line),
      }
      produce parseSigsLines(lines: rest, sigs: next)
    },
  }
}

export function extractSigsFromMeta(meta: String): String {
  let b = bytes.fromUtf8(of: meta)
  let sep = bytes.fromUtf8(of: "===DECLS===\n")
  return match bytes.indexOf(in: b, needle: sep, from: 0) {
    None => meta,
    Some(idx) => match bytes.toUtf8(of: bytes.slice(of: b, from: 0, to: idx)) {
      Some(s) => s,
      None => "",
    },
  }
}

export function extractDeclaresFromMeta(meta: String): String {
  let b = bytes.fromUtf8(of: meta)
  let sep = bytes.fromUtf8(of: "===DECLS===\n")
  return match bytes.indexOf(in: b, needle: sep, from: 0) {
    None => "",
    Some(idx) => {
      let start = match idx + bytes.length(of: sep) { Ok(v) => v, Err(_) => bytes.length(of: b) }
      produce match bytes.toUtf8(of: bytes.slice(of: b, from: start, to: bytes.length(of: b))) {
        Some(s) => s,
        None => "",
      }
    },
  }
}

function parseCachedSigsAll(texts: List<String>, sigs: SigTable): SigTable {
  return match texts {
    [] => sigs,
    [text, ...rest] => {
      let b = bytes.fromUtf8(of: text)
      let lines = splitAsciiBytes(buf: b, sepByte: bytes.fromUtf8(of: "\n"), from: 0, total: bytes.length(of: b), acc: [])
      produce parseCachedSigsAll(texts: rest, sigs: parseSigsLines(lines: lines, sigs: sigs))
    },
  }
}

function buildUnfilteredLowerJobs(
  mods: List<LoadedModule>,
  allMods: List<LoadedModule>,
  acc: List<ModuleLowerJob>,
): List<ModuleLowerJob> {
  return match mods {
    [] => acc,
    [m, ...rest] => buildUnfilteredLowerJobs(
      mods: rest,
      allMods: allMods,
      acc: list.prepend(
        item: ModuleLowerJob(loaded: m, filtered: m.module, allMods: allMods, allowSplit: No),
        onto: acc,
      ),
    ),
  }
}

function prepareModularUnitsGo(
  items: List<LoweredModuleItem>,
  globalSigs: SigTable,
  acc: List<ModularUnitBuild>,
): ModularBuildPlan {
  return match items {
    [] => ModularBuildPlan(units: list.reverse(of: acc), globalSigs: globalSigs),
    [LoweredModuleItem(path: path, lowered: lowered, externTypes: externTypes), ...rest] => {
      let prefix = manglePath(path: path)
      let aliases = buildAliases(imports: lowered.imports, fromPath: path)
      let overridden = posixImplementationNames(decls: lowered.decls, acc: [])
      let =st0 = packState(
        code: textBuilder.create(maximumBytes: 9007199254740990, firstAllocationBytes: 1024),
        tmp: 0,
        strs: emptyStrTable(),
        entryMain: "",
        hasMain: No,
        locals: [],
        entryAt: -1,
        entryAllocas: "",
        fnDone: No,
        sigs: emptySigTable(),
        pendingFns: "",
        slotScalars: [],
      )
      let =st1 = emitImportedExternCarrierAdapters(types: externTypes, prefix: prefix, st: st0)
      let =st2 = emitTypeHelpers(decls: lowered.decls, prefix: prefix, aliases: aliases, st: st1)
      let =st3 = registerFnSigs(decls: lowered.decls, prefix: prefix, aliases: aliases, st: st2, overridden: overridden)
      let EmitSt(=discardBuf, localMeta) = st3
      textBuilder.discard(builder: discardBuf)
      let mySigsText = serializeSigTable(sigs: localMeta.sigs)
      let myDeclares = buildModuleDeclares(sigs: localMeta.sigs, decls: lowered.decls, prefix: prefix)
      let myMeta = mySigsText + "===DECLS===\n" + myDeclares
      let mergedSigs = mergeSigTable(src: localMeta.sigs, dst: globalSigs)
      produce prepareModularUnitsGo(
        items: rest,
        globalSigs: mergedSigs,
        acc: list.prepend(
          item: ModularUnitBuild(
            path: path,
            prefix: prefix,
            lowered: lowered,
            aliases: aliases,
            overridden: overridden,
            externTypes: externTypes,
            metaText: myMeta,
            declaresText: myDeclares,
          ),
          onto: acc,
        ),
      )
    },
  }
}

export function prepareModularMissedModules(
  missedMods: List<LoadedModule>,
  allMods: List<LoadedModule>,
  cachedSigsTexts: List<String>,
): ModularBuildPlan {
  let baseSigs = parseCachedSigsAll(texts: cachedSigsTexts, sigs: emptySigTable())
  let count = match list.length(of: missedMods) { Ok(v) => v, Err(_) => 0 }
  if (count == 0) {
    return ModularBuildPlan(units: [], globalSigs: baseSigs)
  }
  let processors = match emitAvailableProcessors(unused: 0) { Err(_) => 1, Ok(p) => p }
  let lowerJobsReversed = buildUnfilteredLowerJobs(mods: missedMods, allMods: allMods, acc: [])
  let lanes = if (processors < count) { produce processors } else { produce count }
  let outcomesReversed = if (lanes < 2) {
    produce lowerModuleJobsSequential(jobs: lowerJobsReversed, acc: [])
  } else {
    produce match runLowerModuleBatch(
      jobs: lowerJobsReversed,
      operation: lowerModuleJob,
      lanes: lanes,
    ) {
      Ok(xs) => xs,
      Err(_) => lowerModuleJobsSequential(jobs: lowerJobsReversed, acc: []),
    }
  }
  let loweredItems = resolveLoweredOutcomes(
    outcomes: list.reverse(of: outcomesReversed),
    loweredDecls: [],
    acc: [],
  )
  return prepareModularUnitsGo(items: loweredItems, globalSigs: baseSigs, acc: [])
}

export function emitPreparedModularUnitIr(
  unit: ModularUnitBuild,
  preamble: String,
  otherDeclares: String,
  globalSigs: SigTable,
  entryPath: String,
  useParallelDecls: Pred,
): String {
  let =st0 = packState(
    code: textBuilder.create(maximumBytes: 9007199254740990, firstAllocationBytes: 16384),
    tmp: 0,
    strs: emptyStrTable(),
    entryMain: manglePath(path: entryPath) + "_uno_main",
    hasMain: Yes,
    locals: [],
    entryAt: -1,
    entryAllocas: "",
    fnDone: No,
    sigs: globalSigs,
    pendingFns: "",
    slotScalars: [],
  )
  let =st1 = emitImportedExternCarrierAdapters(
    types: unit.externTypes,
    prefix: unit.prefix,
    st: st0,
  )
  let =st2 = emitTypeHelpers(decls: unit.lowered.decls, prefix: unit.prefix, aliases: unit.aliases, st: st1)
  let =st3 = if (useParallelDecls == Yes) {
    produce emitDeclsAdaptive(
      decls: unit.lowered.decls,
      prefix: unit.prefix,
      aliases: unit.aliases,
      entryPath: entryPath,
      modPath: unit.path,
      overridden: unit.overridden,
      st: st2,
    )
  } else {
    produce emitDecls(
      decls: unit.lowered.decls,
      prefix: unit.prefix,
      aliases: unit.aliases,
      entryPath: entryPath,
      modPath: unit.path,
      overridden: unit.overridden,
      st: st2,
    )
  }
  let EmitSt(=codeBuilder, finalMeta) = st3
  let strsText = emitStrConsts(strs: finalMeta.strs)
  let codeText = textBuilder.finish(builder: codeBuilder)
  let =out0 = textBuilder.create(maximumBytes: 9007199254740990, firstAllocationBytes: 32768)
  let =out1 = appendBuilder(builder: out0, text: preamble)
  let =out2 = appendBuilder(builder: out1, text: "\n")
  let =out3 = appendBuilder(builder: out2, text: otherDeclares)
  let =out4 = appendBuilder(builder: out3, text: "\n")
  let =out5 = appendBuilder(builder: out4, text: strsText)
  let =out6 = appendBuilder(builder: out5, text: "\n")
  let =out7 = appendBuilder(builder: out6, text: codeText)
  let =out8 = appendBuilder(builder: out7, text: "\n")
  let =out9 = appendBuilder(builder: out8, text: finalMeta.pendingFns)
  return textBuilder.finish(builder: out9)
}

function moduleSourceGraphDigest(mods: List<LoadedModule>): String {
  let keys = modules.computeModuleMerkleKeys(mods: mods, salt: "emit-program-v1")
  return moduleMerkleSummary(keys: keys, acc: "")
}

function moduleMerkleSummary(keys: List<ModuleMerkleKey>, acc: String): String {
  return match keys {
    [] => acc,
    [entry, ...rest] => moduleMerkleSummary(
      keys: rest,
      acc: if (acc == "") { produce entry.key } else { produce acc + "," + entry.key },
    ),
  }
}

/// Full program → LLVM IR text.
export function emitProgram(mods: List<LoadedModule>, entryPath: String, selectedTarget: Target): String {
  let nMods = match list.length(of: mods) {
    Ok(v) => v,
    Err(_) => 0,
  }
  let graphDigest = moduleSourceGraphDigest(mods: mods)
  // Emit modules BEFORE other allocations — gen2 O2 has been observed to lose
  // list contents if heavy EmitSt work happens first (stack/heap pressure).
  let =st0 = packState(
    code: textBuilder.create(
      maximumBytes: 9007199254740990,
      firstAllocationBytes: 65536,
    ),
    tmp: 0,
    strs: emptyStrTable(),
    entryMain: "",
    hasMain: No,
    locals: [],
    entryAt: -1,
    entryAllocas: "",
    fnDone: No,
    sigs: emptySigTable(),
    pendingFns: "",
    slotScalars: [],
  )
  let liveFns = computeLiveFunctionNames(mods: mods)
  let =stMods = emitAllMods(mods: mods, allMods: mods, entryPath: entryPath, liveFns: liveFns, st: st0)
  // Intern core tags after module bodies. Every entry carries its stable ID, so
  // insertion order cannot change references in the emitted program.
  let =st1 = internCoreTags(st: stMods)
  let EmitSt(=codeBuilder, finalMeta) = st1
let EmitMeta(_, internedStrings, selectedMain, _, _, _, _, _, _, deferredFunctions, _) = finalMeta
  let coreAliases = emitCoreCtorAliases(strs: internedStrings)
  let decls = runtimeDecls(seed: 0)
  let strs = emitStrConsts(strs: internedStrings)
  let mainFn = if (selectedMain == "") {
    produce manglePath(path: entryPath) + "_uno_main"
  } else {
    produce selectedMain
  }
  let startupPrefix = manglePath(
    path: modules.libraryPath(relative: "std/posix/startup.uno"),
  )
  let boot = emitMainBoot(
    entryMangled: mainFn,
    startupPrefix: startupPrefix,
    initializers: emitModuleInitializers(mods: mods),
  )
  let code = textBuilder.finish(builder: codeBuilder)
  let codeLen = string.utf8ByteLength(of: code)
  let =out0 = textBuilder.create(
    maximumBytes: 9007199254740990,
    firstAllocationBytes: 65536,
  )
  let =out1 = appendBuilder(builder: out0, text: "; generated by uno-self (llvm)\n"
    + "; entry: " + entryPath + "\n"
    + "; source_graph: " + graphDigest + "\n"
    + "; modules: " + util.intToString(n: nMods)
    + " code_len: " + util.intToString(n: codeLen)
    + " has_main: " + selectedMain + "\n"
    + "target triple = \"" + nativeTarget.triple(of: selectedTarget) + "\"\n\n"
    + "%UnoVal = type { i64, i64 }\n"
    + "%UnoObjectHeader = type { i64, i64, i64 }\n"
    + "%UnoArcChildren = type { %UnoObjectHeader, i64 }\n"
    + "%UnoArcString = type { %UnoObjectHeader, i64, i64, i64, i64, %UnoVal, ptr, ptr, i64, i64, ptr }\n"
    + "%UnoArcStringCache = type { i64, i64, i64 }\n"
    + "%UnoArcReservation = type { %UnoObjectHeader, i64 }\n"
    + "%UnoArcWrapper = type { %UnoObjectHeader, i64, %UnoVal }\n"
    + "%UnoArcField = type { ptr, i64 }\n"
    + "%UnoArcSchema = type { ptr, i64, i64, ptr }\n"
    + "%UnoArcNamed = type { %UnoObjectHeader, ptr, i64 }\n"
    + "%UnoArcClosure = type { %UnoObjectHeader, ptr, i64, %UnoVal, ptr }\n%UnoClosureEntry = type { ptr, ptr, %UnoVal }\n"
    + "%UnoArcList = type { %UnoObjectHeader, i64, i64, %UnoVal, %UnoVal, ptr }\n"
    + "%UnoArcListCache = type { i64, i64 }\n"
    + "@uno_arc_live_objects = private global i64 0, align 64\n"
    + "@.str.arc.alloc = private unnamed_addr constant [33 x i8] c\"ARC allocation failed or invalid\\00\"\n\n"
    + "@.str.type_env.layout = private unnamed_addr constant [32 x i8] c\"invalid compiler TypeEnv layout\\00\"\n\n"
    + "@.str.operator.invalid = private unnamed_addr constant [31 x i8] c\"invalid operator operand types\\00\"\n"
    + "@.str.arc.named = private unnamed_addr constant [9 x i8] c\"ArcProbe\\00\"\n"
    + "@.str.arc.other = private unnamed_addr constant [11 x i8] c\"OtherProbe\\00\"\n"
    + "@.str.arc.null = private unnamed_addr constant [8 x i8] c\"ArcNull\\00\"\n"
    + "@.str.arc.value = private unnamed_addr constant [6 x i8] c\"value\\00\"\n"
    + "@.str.arc.none = private unnamed_addr constant [5 x i8] c\"None\\00\"\n"
    + "@.str.arc.some = private unnamed_addr constant [5 x i8] c\"Some\\00\"\n"
    + "@.str.arc.ok = private unnamed_addr constant [3 x i8] c\"Ok\\00\"\n"
    + "@.str.arc.err = private unnamed_addr constant [4 x i8] c\"Err\\00\"\n"
    + "@.str.arc.dict = private unnamed_addr constant [5 x i8] c\"Dict\\00\"\n"
    + "@.str.arc.entries = private unnamed_addr constant [8 x i8] c\"entries\\00\"\n"
    + "@.str.arc.key = private unnamed_addr constant [4 x i8] c\"key\\00\"\n"
    + "@.str.inspect.void = private unnamed_addr constant [5 x i8] c\"void\\00\"\n"
    + "@.str.inspect.true = private unnamed_addr constant [5 x i8] c\"true\\00\"\n"
    + "@.str.inspect.false = private unnamed_addr constant [6 x i8] c\"false\\00\"\n"
    + "@.str.inspect.function = private unnamed_addr constant [11 x i8] c\"<function>\\00\"\n"
    + "@.str.inspect.invalid = private unnamed_addr constant [16 x i8] c\"<invalid-value>\\00\"\n"
    + "@.str.inspect.open_list = private unnamed_addr constant [2 x i8] c\"[\\00\"\n"
    + "@.str.inspect.close_list = private unnamed_addr constant [2 x i8] c\"]\\00\"\n"
    + "@.str.inspect.separator = private unnamed_addr constant [3 x i8] c\", \\00\"\n"
    + "@.str.inspect.quote = private unnamed_addr constant [2 x i8] c\"\\22\\00\"\n"
    + "@.str.inspect.open = private unnamed_addr constant [2 x i8] c\"(\\00\"\n"
    + "@.str.inspect.close = private unnamed_addr constant [2 x i8] c\")\\00\"\n"
    + "@.str.inspect.open_record = private unnamed_addr constant [3 x i8] c\"{ \\00\"\n"
    + "@.str.inspect.close_record = private unnamed_addr constant [3 x i8] c\" }\\00\"\n"
    + "@.str.inspect.close_brace = private unnamed_addr constant [2 x i8] c\"}\\00\"\n"
    + "@.str.inspect.colon = private unnamed_addr constant [3 x i8] c\": \\00\"\n"
    + "@.str.inspect.int_format = private unnamed_addr constant [5 x i8] c\"%lld\\00\"\n"
    + "@.str.inspect.float_format = private unnamed_addr constant [6 x i8] c\"%.17g\\00\"\n"
    + "@.str.panic.prefix = private unnamed_addr constant [12 x i8] c\"uno panic: \\00\"\n"
    + "@.str.panic.match = private unnamed_addr constant [23 x i8] c\"non-exhaustive match: \\00\"\n"
    + "@.uno.arc.probe.fields = private constant [1 x %UnoArcField] [%UnoArcField { ptr @.str.arc.value, i64 5 }]\n"
    + "@.uno.arc.probe.schema = private constant %UnoArcSchema { ptr @.str.arc.named, i64 9, i64 1, ptr @.uno.arc.probe.fields }\n"
    + "@.uno.arc.probe.other.schema = private constant %UnoArcSchema { ptr @.str.arc.other, i64 9, i64 1, ptr @.uno.arc.probe.fields }\n"
    + "@.uno.arc.probe.record.schema = private constant %UnoArcSchema { ptr @.str.arc.named, i64 10, i64 1, ptr @.uno.arc.probe.fields }\n"
    + "@.uno.arc.null.fields = private constant [0 x %UnoArcField] zeroinitializer\n"
    + "@.uno.arc.null.schema = private constant %UnoArcSchema { ptr @.str.arc.null, i64 9, i64 0, ptr @.uno.arc.null.fields }\n"
    + "@.uno.arc.probe.nullary = private constant %UnoArcNamed { %UnoObjectHeader { i64 -1, i64 4, i64 0 }, ptr @.uno.arc.null.schema, i64 0 }\n\n"
    + "@.uno.arc.empty.list = private constant %UnoArcList { %UnoObjectHeader { i64 -1, i64 6, i64 0 }, i64 0, i64 0, %UnoVal zeroinitializer, %UnoVal zeroinitializer, ptr null }\n\n"
    + "@.uno.arc.empty.bytes = private unnamed_addr constant [1 x i8] zeroinitializer\n"
    + "@.uno.arc.empty.string = private constant %UnoArcString { %UnoObjectHeader { i64 -1, i64 2, i64 0 }, i64 0, i64 5, i64 3, i64 0, %UnoVal zeroinitializer, ptr @.uno.arc.empty.bytes, ptr null, i64 32, i64 0, ptr null }\n\n"
    + decls + "\n"
    + runtimeModuleCheckDeclarations(seed: 0)
    + runtimeCoreDefinitions(seed: 0)
    + runtimeOwnedStorageDefinitions(seed: 0)
    + runtimeArcDefinitions(seed: 0)
    + runtimePublicArcDefinitions(seed: 0)
    + "@.str.nonex = private unnamed_addr constant [21 x i8] c\"non-exhaustive match\\00\"\n")
  let =out2 = appendBuilder(builder: out1, text: strs)
  let =out3 = appendBuilder(builder: out2, text: "\n")
  let =out4 = appendBuilder(builder: out3, text: code)
  let =out5 = appendBuilder(builder: out4, text: "\n")
  let =out6 = appendBuilder(builder: out5, text: deferredFunctions)
  let =out7 = appendBuilder(builder: out6, text: "\n")
  let =out8 = appendBuilder(builder: out7, text: coreAliases)
  let =out9 = appendBuilder(builder: out8, text: "\n")
  let =out10 = appendBuilder(builder: out9, text: boot)
  return textBuilder.finish(builder: out10)
}

/// Generate the focused C translation unit for `extern ... for posix`
/// implementations. Clang remains the authority for the selected header and
/// exact C prototype; only explicitly selected symbols enter the binary.
export function emitPosixExternAdapters(mods: List<LoadedModule>, selectedTarget: Target): String {
  return "#ifndef _GNU_SOURCE\n#define _GNU_SOURCE\n#endif\n"
    + "#include <stdbool.h>\n#include <stdint.h>\n"
    + "#include <stddef.h>\n#include <errno.h>\n#include <string.h>\n\n"
    + "typedef struct UnoVal { int64_t tag; int64_t payload; } UnoVal;\n"
    + "UnoVal uno_v_unit(void);\nUnoVal uno_v_int(int64_t);\n"
    + "UnoVal uno_v_bool(bool);\nUnoVal uno_v_float(double);\n"
    + "UnoVal uno_v_ok(UnoVal);\nUnoVal uno_v_err(UnoVal);\n"
    + "UnoVal uno_v_rec(const char *, const char **, UnoVal *, int64_t);\n"
    + "int64_t uno_as_int(UnoVal);\nbool uno_as_bool(UnoVal);\n"
    + "double uno_as_float(UnoVal);\nconst char *uno_as_cstr(UnoVal);\n"
    + "const unsigned char *uno_as_bytes(UnoVal);\n"
    + "int64_t uno_string_len(UnoVal);\nvoid uno_arc_release(UnoVal);\n"
    + "void uno_panic(const char *) __attribute__((noreturn));\n\n"
    + "void *uno_owned_storage_allocate(uint64_t, uint64_t, int64_t, bool);\n"
    + "void uno_owned_storage_release(void *);\n"
    + "uint64_t uno_owned_storage_capacity(void *);\n"
    + "void uno_owned_storage_check_index(void *, int64_t);\n\n"
    + "void uno_owned_storage_claim_slot(void *, int64_t);\n"
    + "void uno_owned_storage_take_slot(void *, int64_t);\n"
    + "void uno_owned_storage_require_empty(void *);\n\n"
    + nativeTarget.hostAdapters(target: selectedTarget)
    + nativeTarget.compilerHostAdapter()
    + "#include <pthread.h>\n"
    + "#include <stdio.h>\n"
    + "UnoVal uno_apply0(UnoVal);\n"
    + "void uno_arc_retain(UnoVal);\n"
    + "void uno_arc_mark_mt(UnoVal);\n"
    + "#if defined(__has_feature)\n"
    + "#if __has_feature(address_sanitizer) || __has_feature(memory_sanitizer) || __has_feature(thread_sanitizer) || __has_feature(hwaddress_sanitizer)\n"
    + "#define UNO_SANITIZED_HEAP 1\n"
    + "#endif\n#endif\n"
    + "#if defined(__SANITIZE_ADDRESS__) || defined(__SANITIZE_THREAD__) || defined(UNO_SANITIZED_HEAP)\n"
    + "/* A sanitizer must see every free, so ARC blocks are never retained. */\n"
    + "void uno_arc_disable_block_reuse(void);\n"
    + "__attribute__((constructor)) static void uno_sanitized_heap_startup(void) { uno_arc_disable_block_reuse(); }\n"
    + "#endif\n"
    + "static pthread_mutex_t uno_library_root_lock = PTHREAD_MUTEX_INITIALIZER;\n"
    + "static bool uno_library_root_ready = false;\n"
    + "static UnoVal uno_library_root;\n"
    + "UnoVal uno_compiler_library_root_snapshot(UnoVal initialize) {\n"
    + "  int code = pthread_mutex_lock(&uno_library_root_lock);\n"
    + "  if (code != 0) { fprintf(stderr, \"Uno library root: pthread_mutex_lock failed with code %d\\n\", code); abort(); }\n"
    + "  if (!uno_library_root_ready) {\n"
    + "    uno_library_root = uno_apply0(initialize);\n"
    + "    uno_arc_mark_mt(uno_library_root);\n"
    + "    uno_library_root_ready = true;\n"
    + "  }\n"
    + "  UnoVal result = uno_library_root;\n"
    + "  uno_arc_retain(result);\n"
    + "  code = pthread_mutex_unlock(&uno_library_root_lock);\n"
    + "  if (code != 0) { fprintf(stderr, \"Uno library root: pthread_mutex_unlock failed with code %d\\n\", code); abort(); }\n"
    + "  return result;\n"
    + "}\n"
    + "\n"
    + emitModuleCheckRuntime(seed: 0)
    + emitLlvmUnitRuntime(seed: 0)
    + emitNativeKernelRuntime(seed: 0)
    + emitPosixExternModules(mods: mods, allMods: mods, acc: "")
}

/// Native POSIX kernels behind `extern "rt:uno/bigint|u64|i64|vector" for posix
/// implements` (see posixExternSymbol). Compiled once per link with the adapter C.
/// The `dict` and `json_value` kernels call constructors of their modules, so
/// emitPosixExternDecls adds those only where the module itself is compiled.
function emitNativeKernelRuntime(seed: Int): String {
  if (seed < 0) {
    return ""
  }
  return ""
    + "/* Native POSIX kernels selected by `extern \"rt:uno/...\" for posix implements`.\n"
    + " * Every kernel has a pure-Uno fallback with the same contract in the owning\n"
    + " * stdlib module; Web always runs that fallback. Arguments are borrowed and\n"
    + " * results are returned owned, like every POSIX implementation adapter. */\n"
    + "UnoVal uno_arc_list_array(const UnoVal *, int64_t);\n"
    + "const UnoVal *uno_arc_list_materialize(UnoVal);\n"
    + "int64_t uno_arc_list_length(UnoVal);\n"
    + "UnoVal uno_arc_named_allocate(const void *, const UnoVal *, int64_t);\n"
    + "UnoVal uno_v_some(UnoVal);\n"
    + "UnoVal uno_v_str(const char *, int64_t);\n"
    + "void uno_arc_retain(UnoVal);\n"
    + "\n"
    + "typedef struct UnoNamedLayout {\n"
    + "  int64_t refcount;\n"
    + "  int64_t kind;\n"
    + "  int64_t charge;\n"
    + "  const void *schema;\n"
    + "  int64_t count;\n"
    + "  UnoVal children[];\n"
    + "} UnoNamedLayout;\n"
    + "_Static_assert(sizeof(UnoNamedLayout) == 40, \"UnoArcNamed layout drift\");\n"
    + "\n"
    + "static void *uno_kernel_alloc(size_t bytes) {\n"
    + "  void *memory = malloc(bytes == 0 ? 1 : bytes);\n"
    + "  if (memory == NULL) uno_panic(\"native kernel scratch allocation failed\");\n"
    + "  return memory;\n"
    + "}\n"
    + "\n"
    + "#define UNO_LIMB_BASE ((int64_t)16777216)\n"
    + "#define UNO_LIMB_MASK ((int64_t)16777215)\n"
    + "#define UNO_LIMB_STACK 96\n"
    + "\n"
    + "typedef struct UnoLimbs {\n"
    + "  int64_t count;\n"
    + "  int64_t *limb;\n"
    + "  int64_t local[UNO_LIMB_STACK];\n"
    + "} UnoLimbs;\n"
    + "\n"
    + "static void uno_limbs_reserve(UnoLimbs *limbs, int64_t count) {\n"
    + "  if (count < 0 || (uint64_t)count > SIZE_MAX / sizeof(int64_t) - 1) uno_panic(\"bigint limb count overflow\");\n"
    + "  limbs->count = count;\n"
    + "  limbs->limb = count <= UNO_LIMB_STACK ? limbs->local : (int64_t *)uno_kernel_alloc((size_t)count * sizeof(int64_t));\n"
    + "}\n"
    + "\n"
    + "static void uno_limbs_release(UnoLimbs *limbs) {\n"
    + "  if (limbs->limb != limbs->local) free(limbs->limb);\n"
    + "}\n"
    + "\n"
    + "static void uno_limbs_read(UnoVal list, UnoLimbs *limbs) {\n"
    + "  int64_t count = uno_arc_list_length(list);\n"
    + "  uno_limbs_reserve(limbs, count);\n"
    + "  if (count == 0) return;\n"
    + "  const UnoVal *items = uno_arc_list_materialize(list);\n"
    + "  for (int64_t index = 0; index < count; index += 1) {\n"
    + "    if (items[index].tag != 1 || items[index].payload < 0 || items[index].payload > UNO_LIMB_MASK) {\n"
    + "      uno_panic(\"bigint limb invariant violated\");\n"
    + "    }\n"
    + "    limbs->limb[index] = items[index].payload;\n"
    + "  }\n"
    + "}\n"
    + "\n"
    + "static UnoVal uno_limbs_list(const int64_t *limb, int64_t count) {\n"
    + "  if (count == 0) return uno_arc_list_array(NULL, 0);\n"
    + "  if (count < 0 || (uint64_t)count > SIZE_MAX / sizeof(UnoVal)) uno_panic(\"bigint limb count overflow\");\n"
    + "  UnoVal local[UNO_LIMB_STACK];\n"
    + "  UnoVal *items = count <= UNO_LIMB_STACK ? local : (UnoVal *)uno_kernel_alloc((size_t)count * sizeof(UnoVal));\n"
    + "  for (int64_t index = 0; index < count; index += 1) {\n"
    + "    items[index].tag = 1;\n"
    + "    items[index].payload = limb[index];\n"
    + "  }\n"
    + "  UnoVal result = uno_arc_list_array(items, count);\n"
    + "  if (items != local) free(items);\n"
    + "  return result;\n"
    + "}\n"
    + "\n"
    + "static int64_t uno_limbs_trimmed(const int64_t *limb, int64_t count) {\n"
    + "  while (count > 0 && limb[count - 1] == 0) count -= 1;\n"
    + "  return count;\n"
    + "}\n"
    + "\n"
    + "/* bigint.addMagnitudes: exactly `addMag(left, right, carry: 0)`. */\n"
    + "UnoVal uno_bigint_add_magnitudes(UnoVal left_value, UnoVal right_value) {\n"
    + "  UnoLimbs left, right, out;\n"
    + "  uno_limbs_read(left_value, &left);\n"
    + "  uno_limbs_read(right_value, &right);\n"
    + "  int64_t longest = left.count > right.count ? left.count : right.count;\n"
    + "  uno_limbs_reserve(&out, longest + 1);\n"
    + "  int64_t carry = 0, index = 0, written = 0;\n"
    + "  for (; index < left.count && index < right.count; index += 1) {\n"
    + "    int64_t sum = left.limb[index] + right.limb[index] + carry;\n"
    + "    carry = sum >= UNO_LIMB_BASE ? 1 : 0;\n"
    + "    out.limb[written++] = carry ? sum - UNO_LIMB_BASE : sum;\n"
    + "  }\n"
    + "  const UnoLimbs *rest = index < left.count ? &left : &right;\n"
    + "  for (; index < rest->count; index += 1) {\n"
    + "    if (carry == 0) {\n"
    + "      for (; index < rest->count; index += 1) out.limb[written++] = rest->limb[index];\n"
    + "      break;\n"
    + "    }\n"
    + "    int64_t sum = rest->limb[index] + carry;\n"
    + "    carry = sum >= UNO_LIMB_BASE ? 1 : 0;\n"
    + "    out.limb[written++] = carry ? sum - UNO_LIMB_BASE : sum;\n"
    + "  }\n"
    + "  if (carry != 0) out.limb[written++] = carry;\n"
    + "  UnoVal result = uno_limbs_list(out.limb, written);\n"
    + "  uno_limbs_release(&out);\n"
    + "  uno_limbs_release(&right);\n"
    + "  uno_limbs_release(&left);\n"
    + "  return result;\n"
    + "}\n"
    + "\n"
    + "/* bigint.subMagnitudes: exactly `subMag(left, right, borrow: 0)`. */\n"
    + "UnoVal uno_bigint_sub_magnitudes(UnoVal left_value, UnoVal right_value) {\n"
    + "  UnoLimbs left, right, out;\n"
    + "  uno_limbs_read(left_value, &left);\n"
    + "  uno_limbs_read(right_value, &right);\n"
    + "  uno_limbs_reserve(&out, left.count);\n"
    + "  int64_t borrow = 0;\n"
    + "  for (int64_t index = 0; index < left.count; index += 1) {\n"
    + "    if (index >= right.count && borrow == 0) {\n"
    + "      for (; index < left.count; index += 1) out.limb[index] = left.limb[index];\n"
    + "      break;\n"
    + "    }\n"
    + "    int64_t diff = left.limb[index] - (index < right.count ? right.limb[index] : 0) - borrow;\n"
    + "    borrow = diff < 0 ? 1 : 0;\n"
    + "    out.limb[index] = borrow ? diff + UNO_LIMB_BASE : diff;\n"
    + "  }\n"
    + "  UnoVal result = uno_limbs_list(out.limb, left.count);\n"
    + "  uno_limbs_release(&out);\n"
    + "  uno_limbs_release(&right);\n"
    + "  uno_limbs_release(&left);\n"
    + "  return result;\n"
    + "}\n"
    + "\n"
    + "static int uno_limbs_compare(const int64_t *left, int64_t left_count, const int64_t *right, int64_t right_count) {\n"
    + "  if (left_count != right_count) return left_count < right_count ? -1 : 1;\n"
    + "  for (int64_t index = left_count; index > 0; index -= 1) {\n"
    + "    if (left[index - 1] != right[index - 1]) return left[index - 1] < right[index - 1] ? -1 : 1;\n"
    + "  }\n"
    + "  return 0;\n"
    + "}\n"
    + "\n"
    + "/* bigint.compareMagnitudes: `compareMag` as -1 / 0 / 1. */\n"
    + "UnoVal uno_bigint_compare_magnitudes(UnoVal left_value, UnoVal right_value) {\n"
    + "  UnoLimbs left, right;\n"
    + "  uno_limbs_read(left_value, &left);\n"
    + "  uno_limbs_read(right_value, &right);\n"
    + "  int order = uno_limbs_compare(left.limb, left.count, right.limb, right.count);\n"
    + "  uno_limbs_release(&right);\n"
    + "  uno_limbs_release(&left);\n"
    + "  return uno_v_int(order);\n"
    + "}\n"
    + "\n"
    + "/* bigint.trimMagnitude: drop most-significant zero limbs; an already trimmed\n"
    + " * list is returned as the same value. */\n"
    + "UnoVal uno_bigint_trim_magnitude(UnoVal limbs_value) {\n"
    + "  int64_t count = uno_arc_list_length(limbs_value);\n"
    + "  if (count == 0) {\n"
    + "    uno_arc_retain(limbs_value);\n"
    + "    return limbs_value;\n"
    + "  }\n"
    + "  const UnoVal *items = uno_arc_list_materialize(limbs_value);\n"
    + "  int64_t kept = count;\n"
    + "  while (kept > 0 && items[kept - 1].tag == 1 && items[kept - 1].payload == 0) kept -= 1;\n"
    + "  if (kept == count) {\n"
    + "    uno_arc_retain(limbs_value);\n"
    + "    return limbs_value;\n"
    + "  }\n"
    + "  return uno_arc_list_array(items, kept);\n"
    + "}\n"
    + "\n"
    + "/* bigint.mulMagnitudes: product of two canonical magnitudes, canonical. */\n"
    + "UnoVal uno_bigint_mul_magnitudes(UnoVal left_value, UnoVal right_value) {\n"
    + "  UnoLimbs left, right, out;\n"
    + "  uno_limbs_read(left_value, &left);\n"
    + "  uno_limbs_read(right_value, &right);\n"
    + "  int64_t left_count = uno_limbs_trimmed(left.limb, left.count);\n"
    + "  int64_t right_count = uno_limbs_trimmed(right.limb, right.count);\n"
    + "  if (left_count == 0 || right_count == 0) {\n"
    + "    uno_limbs_release(&right);\n"
    + "    uno_limbs_release(&left);\n"
    + "    return uno_arc_list_array(NULL, 0);\n"
    + "  }\n"
    + "  uno_limbs_reserve(&out, left_count + right_count);\n"
    + "  for (int64_t index = 0; index < out.count; index += 1) out.limb[index] = 0;\n"
    + "  for (int64_t i = 0; i < left_count; i += 1) {\n"
    + "    uint64_t carry = 0;\n"
    + "    uint64_t factor = (uint64_t)left.limb[i];\n"
    + "    for (int64_t j = 0; j < right_count; j += 1) {\n"
    + "      uint64_t t = (uint64_t)out.limb[i + j] + factor * (uint64_t)right.limb[j] + carry;\n"
    + "      out.limb[i + j] = (int64_t)(t & (uint64_t)UNO_LIMB_MASK);\n"
    + "      carry = t >> 24;\n"
    + "    }\n"
    + "    int64_t at = i + right_count;\n"
    + "    while (carry != 0) {\n"
    + "      uint64_t t = (uint64_t)out.limb[at] + carry;\n"
    + "      out.limb[at] = (int64_t)(t & (uint64_t)UNO_LIMB_MASK);\n"
    + "      carry = t >> 24;\n"
    + "      at += 1;\n"
    + "    }\n"
    + "  }\n"
    + "  UnoVal result = uno_limbs_list(out.limb, uno_limbs_trimmed(out.limb, out.count));\n"
    + "  uno_limbs_release(&out);\n"
    + "  uno_limbs_release(&right);\n"
    + "  uno_limbs_release(&left);\n"
    + "  return result;\n"
    + "}\n"
    + "\n"
    + "/* bigint.divRemMagnitudes: [quotient, remainder] of canonical magnitudes\n"
    + " * (divisor non-zero), both canonical. Knuth algorithm D in base 2^24. */\n"
    + "UnoVal uno_bigint_div_rem_magnitudes(UnoVal dividend_value, UnoVal divisor_value) {\n"
    + "  UnoLimbs u, v, q, r;\n"
    + "  uno_limbs_read(dividend_value, &u);\n"
    + "  uno_limbs_read(divisor_value, &v);\n"
    + "  int64_t m = uno_limbs_trimmed(u.limb, u.count);\n"
    + "  int64_t n = uno_limbs_trimmed(v.limb, v.count);\n"
    + "  if (n == 0) uno_panic(\"bigint division by zero magnitude\");\n"
    + "  int64_t q_count = 0, r_count = 0;\n"
    + "  if (uno_limbs_compare(u.limb, m, v.limb, n) < 0) {\n"
    + "    uno_limbs_reserve(&q, 0);\n"
    + "    uno_limbs_reserve(&r, m);\n"
    + "    for (int64_t index = 0; index < m; index += 1) r.limb[index] = u.limb[index];\n"
    + "    r_count = m;\n"
    + "  } else if (n == 1) {\n"
    + "    uno_limbs_reserve(&q, m);\n"
    + "    uno_limbs_reserve(&r, 1);\n"
    + "    uint64_t divisor = (uint64_t)v.limb[0];\n"
    + "    uint64_t rem = 0;\n"
    + "    for (int64_t index = m; index > 0; index -= 1) {\n"
    + "      uint64_t cur = (rem << 24) | (uint64_t)u.limb[index - 1];\n"
    + "      q.limb[index - 1] = (int64_t)(cur / divisor);\n"
    + "      rem = cur % divisor;\n"
    + "    }\n"
    + "    q_count = uno_limbs_trimmed(q.limb, m);\n"
    + "    r.limb[0] = (int64_t)rem;\n"
    + "    r_count = rem == 0 ? 0 : 1;\n"
    + "  } else {\n"
    + "    int shift = 0;\n"
    + "    while (((v.limb[n - 1] << shift) & (int64_t)8388608) == 0) shift += 1;\n"
    + "    UnoLimbs vn, un;\n"
    + "    uno_limbs_reserve(&vn, n);\n"
    + "    uno_limbs_reserve(&un, m + 1);\n"
    + "    for (int64_t index = n - 1; index > 0; index -= 1) {\n"
    + "      vn.limb[index] = ((v.limb[index] << shift) | (v.limb[index - 1] >> (24 - shift))) & UNO_LIMB_MASK;\n"
    + "    }\n"
    + "    vn.limb[0] = (v.limb[0] << shift) & UNO_LIMB_MASK;\n"
    + "    un.limb[m] = shift == 0 ? 0 : (u.limb[m - 1] >> (24 - shift));\n"
    + "    for (int64_t index = m - 1; index > 0; index -= 1) {\n"
    + "      un.limb[index] = ((u.limb[index] << shift) | (u.limb[index - 1] >> (24 - shift))) & UNO_LIMB_MASK;\n"
    + "    }\n"
    + "    un.limb[0] = (u.limb[0] << shift) & UNO_LIMB_MASK;\n"
    + "    uno_limbs_reserve(&q, m - n + 1);\n"
    + "    int64_t top = vn.limb[n - 1];\n"
    + "    int64_t next = vn.limb[n - 2];\n"
    + "    for (int64_t j = m - n; j >= 0; j -= 1) {\n"
    + "      int64_t numerator = un.limb[j + n] * UNO_LIMB_BASE + un.limb[j + n - 1];\n"
    + "      int64_t qhat = numerator / top;\n"
    + "      int64_t rhat = numerator % top;\n"
    + "      while (qhat >= UNO_LIMB_BASE || qhat * next > rhat * UNO_LIMB_BASE + un.limb[j + n - 2]) {\n"
    + "        qhat -= 1;\n"
    + "        rhat += top;\n"
    + "        if (rhat >= UNO_LIMB_BASE) break;\n"
    + "      }\n"
    + "      int64_t borrow = 0;\n"
    + "      int64_t carry = 0;\n"
    + "      for (int64_t i = 0; i < n; i += 1) {\n"
    + "        int64_t product = qhat * vn.limb[i] + carry;\n"
    + "        carry = product >> 24;\n"
    + "        int64_t t = un.limb[i + j] - (product & UNO_LIMB_MASK) - borrow;\n"
    + "        borrow = t < 0 ? 1 : 0;\n"
    + "        un.limb[i + j] = t & UNO_LIMB_MASK;\n"
    + "      }\n"
    + "      int64_t t = un.limb[j + n] - carry - borrow;\n"
    + "      un.limb[j + n] = t & UNO_LIMB_MASK;\n"
    + "      if (t < 0) {\n"
    + "        qhat -= 1;\n"
    + "        int64_t add_carry = 0;\n"
    + "        for (int64_t i = 0; i < n; i += 1) {\n"
    + "          int64_t sum = un.limb[i + j] + vn.limb[i] + add_carry;\n"
    + "          add_carry = sum >> 24;\n"
    + "          un.limb[i + j] = sum & UNO_LIMB_MASK;\n"
    + "        }\n"
    + "        un.limb[j + n] = (un.limb[j + n] + add_carry) & UNO_LIMB_MASK;\n"
    + "      }\n"
    + "      q.limb[j] = qhat;\n"
    + "    }\n"
    + "    q_count = uno_limbs_trimmed(q.limb, m - n + 1);\n"
    + "    uno_limbs_reserve(&r, n);\n"
    + "    for (int64_t index = 0; index < n - 1; index += 1) {\n"
    + "      r.limb[index] = ((un.limb[index] >> shift) | (un.limb[index + 1] << (24 - shift))) & UNO_LIMB_MASK;\n"
    + "    }\n"
    + "    r.limb[n - 1] = un.limb[n - 1] >> shift;\n"
    + "    r_count = uno_limbs_trimmed(r.limb, n);\n"
    + "    uno_limbs_release(&un);\n"
    + "    uno_limbs_release(&vn);\n"
    + "  }\n"
    + "  UnoVal pair[2];\n"
    + "  pair[0] = uno_limbs_list(q.limb, q_count);\n"
    + "  pair[1] = uno_limbs_list(r.limb, r_count);\n"
    + "  UnoVal result = uno_arc_list_array(pair, 2);\n"
    + "  uno_arc_release(pair[0]);\n"
    + "  uno_arc_release(pair[1]);\n"
    + "  uno_limbs_release(&r);\n"
    + "  uno_limbs_release(&q);\n"
    + "  uno_limbs_release(&v);\n"
    + "  uno_limbs_release(&u);\n"
    + "  return result;\n"
    + "}\n"
    + "\n"
    + "/* uno:u64 / uno:i64 values are `(hi: U32, lo: U32)` records. A result reuses\n"
    + " * the constructor schema of an argument of the same type, so it is identical\n"
    + " * to a value built by the Uno constructor. */\n"
    + "static const UnoNamedLayout *uno_word_layout(UnoVal value) {\n"
    + "  if (value.tag != 13) uno_panic(\"64-bit word layout invariant violated\");\n"
    + "  const UnoNamedLayout *layout = (const UnoNamedLayout *)(uintptr_t)value.payload;\n"
    + "  if (layout->kind != 4 || layout->count != 2\n"
    + "      || layout->children[0].tag != 1 || layout->children[1].tag != 1\n"
    + "      || (uint64_t)layout->children[0].payload > 4294967295u\n"
    + "      || (uint64_t)layout->children[1].payload > 4294967295u) {\n"
    + "    uno_panic(\"64-bit word layout invariant violated\");\n"
    + "  }\n"
    + "  return layout;\n"
    + "}\n"
    + "\n"
    + "static uint64_t uno_word_bits(UnoVal value) {\n"
    + "  const UnoNamedLayout *layout = uno_word_layout(value);\n"
    + "  return ((uint64_t)layout->children[0].payload << 32) | (uint64_t)layout->children[1].payload;\n"
    + "}\n"
    + "\n"
    + "static UnoVal uno_word_make(UnoVal like, uint64_t bits) {\n"
    + "  UnoVal children[2] = { { 1, (int64_t)(bits >> 32) }, { 1, (int64_t)(bits & 4294967295u) } };\n"
    + "  return uno_arc_named_allocate(uno_word_layout(like)->schema, children, 2);\n"
    + "}\n"
    + "\n"
    + "static UnoVal uno_word_some(UnoVal like, uint64_t bits) {\n"
    + "  UnoVal made = uno_word_make(like, bits);\n"
    + "  UnoVal some = uno_v_some(made);\n"
    + "  uno_arc_release(made);\n"
    + "  return some;\n"
    + "}\n"
    + "\n"
    + "static const UnoVal uno_word_none = { 4, 0 };\n"
    + "\n"
    + "UnoVal uno_u64_wrapping_add(UnoVal left, UnoVal right) { return uno_word_make(left, uno_word_bits(left) + uno_word_bits(right)); }\n"
    + "UnoVal uno_u64_wrapping_sub(UnoVal left, UnoVal right) { return uno_word_make(left, uno_word_bits(left) - uno_word_bits(right)); }\n"
    + "UnoVal uno_u64_wrapping_mul(UnoVal left, UnoVal right) { return uno_word_make(left, uno_word_bits(left) * uno_word_bits(right)); }\n"
    + "\n"
    + "UnoVal uno_u64_checked_add(UnoVal left, UnoVal right) {\n"
    + "  uint64_t out;\n"
    + "  return __builtin_add_overflow(uno_word_bits(left), uno_word_bits(right), &out) ? uno_word_none : uno_word_some(left, out);\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_u64_checked_sub(UnoVal left, UnoVal right) {\n"
    + "  uint64_t out;\n"
    + "  return __builtin_sub_overflow(uno_word_bits(left), uno_word_bits(right), &out) ? uno_word_none : uno_word_some(left, out);\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_u64_checked_mul(UnoVal left, UnoVal right) {\n"
    + "  uint64_t out;\n"
    + "  return __builtin_mul_overflow(uno_word_bits(left), uno_word_bits(right), &out) ? uno_word_none : uno_word_some(left, out);\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_u64_checked_div(UnoVal left, UnoVal right) {\n"
    + "  uint64_t divisor = uno_word_bits(right);\n"
    + "  return divisor == 0 ? uno_word_none : uno_word_some(left, uno_word_bits(left) / divisor);\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_u64_checked_rem(UnoVal left, UnoVal right) {\n"
    + "  uint64_t divisor = uno_word_bits(right);\n"
    + "  return divisor == 0 ? uno_word_none : uno_word_some(left, uno_word_bits(left) % divisor);\n"
    + "}\n"
    + "\n"
    + "static UnoVal uno_word_to_bytes_be(UnoVal value) {\n"
    + "  uint64_t bits = uno_word_bits(value);\n"
    + "  char out[8];\n"
    + "  for (int index = 0; index < 8; index += 1) out[index] = (char)(unsigned char)(bits >> (56 - 8 * index));\n"
    + "  return uno_v_str(out, 8);\n"
    + "}\n"
    + "\n"
    + "static UnoVal uno_word_to_bytes_le(UnoVal value) {\n"
    + "  uint64_t bits = uno_word_bits(value);\n"
    + "  char out[8];\n"
    + "  for (int index = 0; index < 8; index += 1) out[index] = (char)(unsigned char)(bits >> (8 * index));\n"
    + "  return uno_v_str(out, 8);\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_u64_to_bytes_be(UnoVal value) { return uno_word_to_bytes_be(value); }\n"
    + "UnoVal uno_u64_to_bytes_le(UnoVal value) { return uno_word_to_bytes_le(value); }\n"
    + "UnoVal uno_i64_to_bytes_be(UnoVal value) { return uno_word_to_bytes_be(value); }\n"
    + "UnoVal uno_i64_to_bytes_le(UnoVal value) { return uno_word_to_bytes_le(value); }\n"
    + "\n"
    + emitVectorKernelRuntime(seed: 0)
}

/// Kernels for the private 16-way trie of `uno:vector`.
function emitVectorKernelRuntime(seed: Int): String {
  if (seed < 0) {
    return ""
  }
  return ""
    + "/* uno:vector `Slots<A>` is a 16-field record of `Option<A>` slots. Updates\n"
    + " * copy the record with its own constructor schema, so the result is identical\n"
    + " * to the Uno constructor call in the fallback. */\n"
    + "static const UnoNamedLayout *uno_slots_layout(UnoVal slots) {\n"
    + "  if (slots.tag != 13) uno_panic(\"vector slots layout invariant violated\");\n"
    + "  const UnoNamedLayout *layout = (const UnoNamedLayout *)(uintptr_t)slots.payload;\n"
    + "  if (layout->kind != 4 || layout->count != 16) uno_panic(\"vector slots layout invariant violated\");\n"
    + "  return layout;\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_vector_slots_get(UnoVal slots, UnoVal at) {\n"
    + "  const UnoNamedLayout *layout = uno_slots_layout(slots);\n"
    + "  if (at.tag != 1) uno_panic(\"vector slot index is not an Int\");\n"
    + "  if (at.payload < 0 || at.payload >= 16) return uno_word_none;\n"
    + "  UnoVal child = layout->children[at.payload];\n"
    + "  uno_arc_retain(child);\n"
    + "  return child;\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_vector_slots_set(UnoVal slots, UnoVal at, UnoVal value) {\n"
    + "  const UnoNamedLayout *layout = uno_slots_layout(slots);\n"
    + "  if (at.tag != 1) uno_panic(\"vector slot index is not an Int\");\n"
    + "  if (at.payload < 0 || at.payload >= 16) uno_panic(\"vector slot index out of range\");\n"
    + "  UnoVal children[16];\n"
    + "  for (int index = 0; index < 16; index += 1) children[index] = layout->children[index];\n"
    + "  children[at.payload] = value;\n"
    + "  return uno_arc_named_allocate(layout->schema, children, 16);\n"
    + "}\n"
    + "/* Whole-vector kernels walk the same trie the Uno fallback walks: a node is\n"
    + " * Leaf(slots) or Branch(slots), `stride` is the element count below one root\n"
    + " * slot (a power of 16), and each path copy reuses the schemas it read. */\n"
    + "UnoVal uno_v_ok(UnoVal);\n"
    + "UnoVal uno_v_err(UnoVal);\n"
    + "UnoVal uno_apply2(UnoVal, UnoVal, UnoVal);\n"
    + "UnoVal OutOfRange_get(void);\n"
    + "\n"
    + "typedef struct UnoWrapperLayout {\n"
    + "  int64_t refcount;\n"
    + "  int64_t kind;\n"
    + "  int64_t charge;\n"
    + "  int64_t semantic_tag;\n"
    + "  UnoVal child;\n"
    + "} UnoWrapperLayout;\n"
    + "_Static_assert(sizeof(UnoWrapperLayout) == 48, \"UnoArcWrapper layout drift\");\n"
    + "\n"
    + "/* 16 levels of 4 index bits cover every non-negative Int. */\n"
    + "#define UNO_VECTOR_LEVELS 16\n"
    + "\n"
    + "typedef struct UnoVectorView {\n"
    + "  const UnoNamedLayout *layout;\n"
    + "  int64_t length;\n"
    + "  int shift;\n"
    + "  UnoVal root;\n"
    + "} UnoVectorView;\n"
    + "\n"
    + "static const UnoNamedLayout *uno_vector_layout(UnoVal value, int64_t count) {\n"
    + "  if (value.tag != 13) uno_panic(\"vector node layout invariant violated\");\n"
    + "  const UnoNamedLayout *layout = (const UnoNamedLayout *)(uintptr_t)value.payload;\n"
    + "  if (layout->kind != 4 || layout->count != count) uno_panic(\"vector node layout invariant violated\");\n"
    + "  return layout;\n"
    + "}\n"
    + "\n"
    + "static UnoVal uno_vector_present(UnoVal option) {\n"
    + "  if (option.tag != 13) uno_panic(\"vector child invariant violated\");\n"
    + "  const UnoWrapperLayout *wrapper = (const UnoWrapperLayout *)(uintptr_t)option.payload;\n"
    + "  if (wrapper->kind != 3 || wrapper->semantic_tag != 5) uno_panic(\"vector child invariant violated\");\n"
    + "  return wrapper->child;\n"
    + "}\n"
    + "\n"
    + "static UnoVectorView uno_vector_view(UnoVal vector) {\n"
    + "  const UnoNamedLayout *layout = uno_vector_layout(vector, 3);\n"
    + "  UnoVal length = layout->children[0];\n"
    + "  UnoVal stride = layout->children[1];\n"
    + "  if (length.tag != 1 || length.payload < 0 || stride.tag != 1 || stride.payload < 1) uno_panic(\"vector header invariant violated\");\n"
    + "  int shift = __builtin_ctzll((unsigned long long)stride.payload);\n"
    + "  if ((stride.payload & (stride.payload - 1)) != 0 || shift % 4 != 0) uno_panic(\"vector stride is not a power of 16\");\n"
    + "  UnoVectorView view = { .layout = layout, .length = length.payload, .shift = shift, .root = layout->children[2] };\n"
    + "  if ((view.root.tag == 4) != (view.length == 0)) uno_panic(\"vector root invariant violated\");\n"
    + "  if (view.length > 0 && shift + 4 < 63 && ((view.length - 1) >> (shift + 4)) != 0) uno_panic(\"vector length exceeds its stride\");\n"
    + "  return view;\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_vector_get(UnoVal vector, UnoVal at) {\n"
    + "  UnoVectorView view = uno_vector_view(vector);\n"
    + "  if (at.tag != 1) uno_panic(\"vector index is not an Int\");\n"
    + "  if (at.payload < 0 || at.payload >= view.length) return uno_word_none;\n"
    + "  UnoVal slot = view.root;\n"
    + "  for (int shift = view.shift; shift >= 0; shift -= 4) {\n"
    + "    const UnoNamedLayout *slots = uno_slots_layout(uno_vector_layout(uno_vector_present(slot), 1)->children[0]);\n"
    + "    slot = slots->children[(at.payload >> shift) & 15];\n"
    + "  }\n"
    + "  (void)uno_vector_present(slot);\n"
    + "  uno_arc_retain(slot);\n"
    + "  return slot;\n"
    + "}\n"
    + "\n"
    + "typedef struct UnoVectorStep {\n"
    + "  const void *node_schema;\n"
    + "  const void *slots_schema;\n"
    + "  const UnoVal *source;\n"
    + "  int index;\n"
    + "} UnoVectorStep;\n"
    + "\n"
    + "/* Copy the path to `at` with `value` in its leaf slot. `at == length` appends,\n"
    + " * which may open a new path below the last occupied slot; the full sibling to\n"
    + " * its left has the same depth and supplies the schema of every new node. */\n"
    + "static UnoVal uno_vector_store(UnoVectorView view, int64_t at, UnoVal value, int64_t length) {\n"
    + "  UnoVectorStep steps[UNO_VECTOR_LEVELS];\n"
    + "  int depth = 0;\n"
    + "  bool opened = false;\n"
    + "  UnoVal slot = view.root;\n"
    + "  for (int shift = view.shift; shift >= 0; shift -= 4) {\n"
    + "    const UnoNamedLayout *node = uno_vector_layout(uno_vector_present(slot), 1);\n"
    + "    const UnoNamedLayout *slots = uno_slots_layout(node->children[0]);\n"
    + "    int index = opened ? 0 : (int)((at >> shift) & 15);\n"
    + "    steps[depth] = (UnoVectorStep){ .node_schema = node->schema, .slots_schema = slots->schema, .source = opened ? NULL : slots->children, .index = index };\n"
    + "    depth += 1;\n"
    + "    if (shift == 0) break;\n"
    + "    slot = slots->children[index];\n"
    + "    if (slot.tag == 4) {\n"
    + "      if (at != view.length || index == 0) uno_panic(\"vector child invariant violated\");\n"
    + "      opened = true;\n"
    + "      slot = slots->children[index - 1];\n"
    + "    }\n"
    + "  }\n"
    + "  UnoVal updated = uno_v_some(value);\n"
    + "  while (depth > 0) {\n"
    + "    depth -= 1;\n"
    + "    const UnoVectorStep *step = &steps[depth];\n"
    + "    UnoVal children[16];\n"
    + "    for (int index = 0; index < 16; index += 1) children[index] = step->source == NULL ? uno_word_none : step->source[index];\n"
    + "    children[step->index] = updated;\n"
    + "    UnoVal slots = uno_arc_named_allocate(step->slots_schema, children, 16);\n"
    + "    uno_arc_release(updated);\n"
    + "    UnoVal node = uno_arc_named_allocate(step->node_schema, &slots, 1);\n"
    + "    uno_arc_release(slots);\n"
    + "    updated = uno_v_some(node);\n"
    + "    uno_arc_release(node);\n"
    + "  }\n"
    + "  UnoVal fields[3] = { uno_v_int(length), view.layout->children[1], updated };\n"
    + "  UnoVal result = uno_arc_named_allocate(view.layout->schema, fields, 3);\n"
    + "  uno_arc_release(updated);\n"
    + "  return result;\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_vector_set(UnoVal vector, UnoVal at, UnoVal value) {\n"
    + "  UnoVectorView view = uno_vector_view(vector);\n"
    + "  if (at.tag != 1) uno_panic(\"vector index is not an Int\");\n"
    + "  if (at.payload < 0 || at.payload >= view.length) return uno_v_err(OutOfRange_get());\n"
    + "  UnoVal updated = uno_vector_store(view, at.payload, value, view.length);\n"
    + "  UnoVal result = uno_v_ok(updated);\n"
    + "  uno_arc_release(updated);\n"
    + "  return result;\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_vector_push_within(UnoVal vector, UnoVal item) {\n"
    + "  UnoVectorView view = uno_vector_view(vector);\n"
    + "  if (view.length == 0 || (view.length >> view.shift) >= 16) uno_panic(\"vector push needs a root with a free slot\");\n"
    + "  return uno_vector_store(view, view.length, item, view.length + 1);\n"
    + "}\n"
    + "\n"
    + "/* `accumulated` is owned on entry and on return; the closure borrows both of\n"
    + " * its arguments and returns an owned result. */\n"
    + "static UnoVal uno_vector_fold_slot(UnoVal slot, int shift, UnoVal accumulated, UnoVal step) {\n"
    + "  const UnoNamedLayout *slots = uno_slots_layout(uno_vector_layout(uno_vector_present(slot), 1)->children[0]);\n"
    + "  for (int index = 0; index < 16; index += 1) {\n"
    + "    UnoVal child = slots->children[index];\n"
    + "    if (child.tag == 4) continue;\n"
    + "    if (shift > 0) {\n"
    + "      accumulated = uno_vector_fold_slot(child, shift - 4, accumulated, step);\n"
    + "    } else {\n"
    + "      UnoVal next = uno_apply2(step, accumulated, uno_vector_present(child));\n"
    + "      uno_arc_release(accumulated);\n"
    + "      accumulated = next;\n"
    + "    }\n"
    + "  }\n"
    + "  return accumulated;\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_vector_fold(UnoVal vector, UnoVal from, UnoVal step) {\n"
    + "  UnoVectorView view = uno_vector_view(vector);\n"
    + "  uno_arc_retain(from);\n"
    + "  return view.length == 0 ? from : uno_vector_fold_slot(view.root, view.shift, from, step);\n"
    + "}\n"
}

/// Kernels for `uno:dict`, compiled only into programs that contain the module
/// whose symbols start with `prefix`.
function emitDictKernelRuntime(prefix: String): String {
  return "UnoVal " + prefix + "_Dict(UnoVal);\n"
    + "UnoVal " + prefix + "_Entry(UnoVal, UnoVal);\n"
    + "#define uno_dict_construct " + prefix + "_Dict\n"
    + "#define uno_dict_construct_entry " + prefix + "_Entry\n"
    + "/* uno:dict is `Dict(entries: List<Entry<K, V>>)`. A lookup walks the list as it\n"
    + " * is stored, so a chain of appended entries is never flattened just to search it.\n"
    + " * New values go through the module's own constructors. */\n"
    + "typedef struct UnoListLayout {\n"
    + "  int64_t refcount;\n"
    + "  int64_t kind;\n"
    + "  int64_t charge;\n"
    + "  int64_t node_kind;\n"
    + "  int64_t length;\n"
    + "  UnoVal base;\n"
    + "  UnoVal item;\n"
    + "  const void *cache;\n"
    + "  UnoVal items[];\n"
    + "} UnoListLayout;\n"
    + "_Static_assert(sizeof(UnoListLayout) == 80, \"UnoArcList layout drift\");\n"
    + "\n"
    + "/* A flattened copy of a chain: its charge and count, then the items. */\n"
    + "typedef struct UnoListCacheLayout {\n"
    + "  int64_t charge;\n"
    + "  int64_t count;\n"
    + "  UnoVal items[];\n"
    + "} UnoListCacheLayout;\n"
    + "_Static_assert(sizeof(UnoListCacheLayout) == 16, \"UnoArcListCache layout drift\");\n"
    + "\n"
    + "typedef struct UnoStringLayout {\n"
    + "  int64_t refcount;\n"
    + "  int64_t kind;\n"
    + "  int64_t charge;\n"
    + "  int64_t length;\n"
    + "  int64_t geometry;\n"
    + "  int64_t flags;\n"
    + "  int64_t byte_start;\n"
    + "  UnoVal backing;\n"
    + "  const unsigned char *data;\n"
    + "} UnoStringLayout;\n"
    + "_Static_assert(offsetof(UnoStringLayout, data) == 72, \"UnoArcString layout drift\");\n"
    + "\n"
    + "typedef struct UnoSchemaLayout {\n"
    + "  const char *name;\n"
    + "  int64_t semantic_tag;\n"
    + "  int64_t count;\n"
    + "  const void *fields;\n"
    + "} UnoSchemaLayout;\n"
    + "\n"
    + "UnoVal uno_arc_list_append(UnoVal, UnoVal);\n"
    + "UnoVal uno_arc_list_drop(UnoVal, int64_t);\n"
    + "void uno_panic_val(UnoVal) __attribute__((noreturn));\n"
    + "\n"
    + "/* Fail exactly as `panic(message)` in the module's source does. */\n"
    + "static __attribute__((noreturn)) void uno_kernel_panic(const char *message) {\n"
    + "  uno_panic_val(uno_v_str(message, (int64_t)strlen(message)));\n"
    + "}\n"
    + "\n"
    + "static const UnoNamedLayout *uno_dict_layout(UnoVal value, int64_t count) {\n"
    + "  if (value.tag != 13) uno_panic(\"dict layout invariant violated\");\n"
    + "  const UnoNamedLayout *layout = (const UnoNamedLayout *)(uintptr_t)value.payload;\n"
    + "  if (layout->kind != 4 || layout->count != count) uno_panic(\"dict layout invariant violated\");\n"
    + "  return layout;\n"
    + "}\n"
    + "\n"
    + "static UnoVal uno_dict_entries(UnoVal dict) { return uno_dict_layout(dict, 1)->children[0]; }\n"
    + "\n"
    + "static UnoVal uno_dict_entry_key(UnoVal entry) { return uno_dict_layout(entry, 2)->children[0]; }\n"
    + "\n"
    + "/* A dict literal builds record values (semantic tag 10), which `==` tells apart\n"
    + " * from the constructor values (semantic tag 9) that this module returns. */\n"
    + "static bool uno_dict_is_constructed(UnoVal value, int64_t count) {\n"
    + "  return ((const UnoSchemaLayout *)uno_dict_layout(value, count)->schema)->semantic_tag == 9;\n"
    + "}\n"
    + "\n"
    + "static const UnoStringLayout *uno_dict_string(UnoVal value) {\n"
    + "  if (value.tag != 13) return NULL;\n"
    + "  const UnoStringLayout *layout = (const UnoStringLayout *)(uintptr_t)value.payload;\n"
    + "  return layout->kind == 2 ? layout : NULL;\n"
    + "}\n"
    + "\n"
    + "/* Exactly `left == right` for two keys of one Dict. */\n"
    + "static inline bool uno_dict_key_equal(UnoVal left, UnoVal right) {\n"
    + "  if (left.tag != right.tag) uno_panic(\"dict key type invariant violated\");\n"
    + "  if (left.payload == right.payload) return true;\n"
    + "  const UnoStringLayout *left_text = uno_dict_string(left);\n"
    + "  const UnoStringLayout *right_text = uno_dict_string(right);\n"
    + "  return left_text != NULL && right_text != NULL && left_text->length == right_text->length\n"
    + "    && memcmp(left_text->data, right_text->data, (size_t)left_text->length) == 0;\n"
    + "}\n"
    + "\n"
    + "/* Index of the entry for `key`, or -1. `entry` receives the borrowed entry. */\n"
    + "static int64_t uno_dict_position(UnoVal entries, UnoVal key, UnoVal *entry) {\n"
    + "  UnoVal list = entries;\n"
    + "  int64_t low = entries.tag >> 8;\n"
    + "  int64_t origin = -low;\n"
    + "  (void)uno_arc_list_length(entries);\n"
    + "  /* A node's item `at` is item `origin + at` of `entries`; those below `low`\n"
    + "   * precede the view. */\n"
    + "  for (;;) {\n"
    + "    const UnoListLayout *node = (const UnoListLayout *)(uintptr_t)list.payload;\n"
    + "    if (low >= node->length) return -1;\n"
    + "    const UnoListCacheLayout *cache = (const UnoListCacheLayout *)__atomic_load_n(&node->cache, __ATOMIC_ACQUIRE);\n"
    + "    if (node->node_kind == 0 || cache != NULL) {\n"
    + "      const UnoVal *items = node->node_kind == 0 ? node->items : cache->items;\n"
    + "      for (int64_t at = low; at < node->length; at += 1) {\n"
    + "        if (uno_dict_key_equal(uno_dict_entry_key(items[at]), key)) {\n"
    + "          *entry = items[at];\n"
    + "          return origin + at;\n"
    + "        }\n"
    + "      }\n"
    + "      return -1;\n"
    + "    }\n"
    + "    bool prepended = node->node_kind == 1;\n"
    + "    int64_t at = prepended ? 0 : node->length - 1;\n"
    + "    if (at >= low && uno_dict_key_equal(uno_dict_entry_key(node->item), key)) {\n"
    + "      *entry = node->item;\n"
    + "      return origin + at;\n"
    + "    }\n"
    + "    int64_t offset = node->base.tag >> 8;\n"
    + "    if (prepended) {\n"
    + "      origin += 1;\n"
    + "      if (low > 0) low -= 1;\n"
    + "    }\n"
    + "    origin -= offset;\n"
    + "    low += offset;\n"
    + "    list = node->base;\n"
    + "  }\n"
    + "}\n"
    + "\n"
    + "static UnoVal uno_dict_owning(UnoVal entries) {\n"
    + "  UnoVal dict = uno_dict_construct(entries);\n"
    + "  uno_arc_release(entries);\n"
    + "  return dict;\n"
    + "}\n"
    + "\n"
    + "/* Copy `entries` with `entry`, unless NULL, in place of `removed` entries at `at`.\n"
    + " * The copy holds nothing but its own entries, whatever `entries` kept alive. */\n"
    + "static UnoVal uno_dict_spliced(UnoVal entries, int64_t at, int64_t removed, const UnoVal *entry) {\n"
    + "  int64_t length = uno_arc_list_length(entries);\n"
    + "  const UnoVal *items = uno_arc_list_materialize(entries);\n"
    + "  UnoVal local[32];\n"
    + "  UnoVal *next = length < 32 ? local : (UnoVal *)uno_kernel_alloc(((size_t)length + 1) * sizeof(UnoVal));\n"
    + "  int64_t kept = at;\n"
    + "  if (at > 0) memcpy(next, items, (size_t)at * sizeof(UnoVal));\n"
    + "  if (entry != NULL) next[kept++] = *entry;\n"
    + "  int64_t after = length - at - removed;\n"
    + "  if (after > 0) memcpy(next + kept, items + at + removed, (size_t)after * sizeof(UnoVal));\n"
    + "  UnoVal result = uno_arc_list_array(next, kept + after);\n"
    + "  if (next != local) free(next);\n"
    + "  return uno_dict_owning(result);\n"
    + "}\n"
    + "\n"
    + "/* Keys already admitted while a dict is built. Few keys are compared directly;\n"
    + " * past that an open-addressing table maps each hash to its entry's position. */\n"
    + "#define UNO_DICT_DIRECT_KEYS 8\n"
    + "\n"
    + "typedef struct UnoDictSlot {\n"
    + "  uint64_t hash;\n"
    + "  int64_t position; /* one past the entry's index; 0 is a free slot */\n"
    + "} UnoDictSlot;\n"
    + "\n"
    + "typedef struct UnoDictIndex {\n"
    + "  UnoDictSlot *slots;\n"
    + "  uint64_t mask;\n"
    + "} UnoDictIndex;\n"
    + "\n"
    + "static inline uint64_t uno_dict_mix(uint64_t left, uint64_t right) {\n"
    + "  unsigned __int128 product = (unsigned __int128)left * right;\n"
    + "  return (uint64_t)product ^ (uint64_t)(product >> 64);\n"
    + "}\n"
    + "\n"
    + "static uint64_t uno_dict_hash_bytes(uint64_t hash, const void *data, size_t length) {\n"
    + "  const unsigned char *bytes = (const unsigned char *)data;\n"
    + "  hash = uno_dict_mix(hash ^ length, UINT64_C(0x9e3779b97f4a7c15));\n"
    + "  while (length > 0) {\n"
    + "    uint64_t word = 0;\n"
    + "    size_t width = length < 8 ? length : 8;\n"
    + "    memcpy(&word, bytes, width);\n"
    + "    hash = uno_dict_mix(hash ^ word, UINT64_C(0xd6e8feb86659fd93));\n"
    + "    bytes += width;\n"
    + "    length -= width;\n"
    + "  }\n"
    + "  return hash;\n"
    + "}\n"
    + "\n"
    + "/* The checker admits only String and scalar keys. */\n"
    + "static uint64_t uno_dict_hash(uint64_t hash, UnoVal key) {\n"
    + "  const UnoStringLayout *text = uno_dict_string(key);\n"
    + "  if (text != NULL) return uno_dict_hash_bytes(hash, text->data, (size_t)text->length);\n"
    + "  return uno_dict_mix(hash ^ (uint64_t)key.payload, UINT64_C(0xd6e8feb86659fd93));\n"
    + "}\n"
    + "\n"
    + "static void uno_dict_index_place(UnoDictIndex *index, UnoDictSlot added) {\n"
    + "  uint64_t at = added.hash & index->mask;\n"
    + "  while (index->slots[at].position != 0) at = (at + 1) & index->mask;\n"
    + "  index->slots[at] = added;\n"
    + "}\n"
    + "\n"
    + "static void uno_dict_index_grow(UnoDictIndex *index) {\n"
    + "  UnoDictIndex next = { .slots = NULL, .mask = index->slots == NULL ? 31 : index->mask * 2 + 1 };\n"
    + "  next.slots = (UnoDictSlot *)calloc((size_t)next.mask + 1, sizeof(UnoDictSlot));\n"
    + "  if (next.slots == NULL) uno_panic(\"native kernel scratch allocation failed\");\n"
    + "  for (uint64_t at = 0; index->slots != NULL && at <= index->mask; at += 1) {\n"
    + "    if (index->slots[at].position != 0) uno_dict_index_place(&next, index->slots[at]);\n"
    + "  }\n"
    + "  free(index->slots);\n"
    + "  *index = next;\n"
    + "}\n"
    + "\n"
    + "/* Whether `key` differs from the keys of all `count` entries admitted so far.\n"
    + " * The caller then stores its entry at `entries[count]` before the next call and\n"
    + " * finally frees `index->slots`. */\n"
    + "static bool uno_dict_admit(UnoDictIndex *index, const UnoVal *entries, int64_t count, UnoVal key) {\n"
    + "  if (count < UNO_DICT_DIRECT_KEYS) {\n"
    + "    for (int64_t at = 0; at < count; at += 1) {\n"
    + "      if (uno_dict_key_equal(uno_dict_entry_key(entries[at]), key)) return false;\n"
    + "    }\n"
    + "    return true;\n"
    + "  }\n"
    + "  /* Address randomization varies the seed, so no fixed input collides every run. */\n"
    + "  static const char seed_anchor = 0;\n"
    + "  uint64_t seed = uno_dict_mix((uint64_t)(uintptr_t)&seed_anchor, UINT64_C(0xa0761d6478bd642f));\n"
    + "  if (index->slots == NULL) {\n"
    + "    uno_dict_index_grow(index);\n"
    + "    for (int64_t at = 0; at < count; at += 1) {\n"
    + "      uno_dict_index_place(index, (UnoDictSlot){ .hash = uno_dict_hash(seed, uno_dict_entry_key(entries[at])), .position = at + 1 });\n"
    + "    }\n"
    + "  }\n"
    + "  uint64_t hash = uno_dict_hash(seed, key);\n"
    + "  for (uint64_t at = hash & index->mask; index->slots[at].position != 0; at = (at + 1) & index->mask) {\n"
    + "    if (index->slots[at].hash == hash\n"
    + "      && uno_dict_key_equal(uno_dict_entry_key(entries[index->slots[at].position - 1]), key)) return false;\n"
    + "  }\n"
    + "  if (((uint64_t)count + 1) * 2 > index->mask) uno_dict_index_grow(index);\n"
    + "  uno_dict_index_place(index, (UnoDictSlot){ .hash = hash, .position = count + 1 });\n"
    + "  return true;\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_dict_from(UnoVal entries) {\n"
    + "  int64_t length = uno_arc_list_length(entries);\n"
    + "  const UnoVal *items = uno_arc_list_materialize(entries);\n"
    + "  UnoDictIndex index = { .slots = NULL, .mask = 0 };\n"
    + "  bool constructed = true;\n"
    + "  for (int64_t at = 0; at < length; at += 1) {\n"
    + "    if (!uno_dict_admit(&index, items, at, uno_dict_entry_key(items[at]))) uno_kernel_panic(\"dict.from: duplicate key\");\n"
    + "    constructed = constructed && uno_dict_is_constructed(items[at], 2);\n"
    + "  }\n"
    + "  free(index.slots);\n"
    + "  if (constructed) {\n"
    + "    const UnoListLayout *node = (const UnoListLayout *)(uintptr_t)entries.payload;\n"
    + "    /* Share a plain array; copy a chain or a view so that it can be freed. */\n"
    + "    if (node->node_kind == 0 && node->length == length) return uno_dict_construct(entries);\n"
    + "    return uno_dict_owning(uno_arc_list_array(items, length));\n"
    + "  }\n"
    + "  UnoVal *next = (UnoVal *)uno_kernel_alloc((size_t)length * sizeof(UnoVal));\n"
    + "  for (int64_t at = 0; at < length; at += 1) {\n"
    + "    const UnoNamedLayout *entry = uno_dict_layout(items[at], 2);\n"
    + "    next[at] = uno_dict_construct_entry(entry->children[0], entry->children[1]);\n"
    + "  }\n"
    + "  UnoVal list = uno_arc_list_array(next, length);\n"
    + "  for (int64_t at = 0; at < length; at += 1) uno_arc_release(next[at]);\n"
    + "  free(next);\n"
    + "  return uno_dict_owning(list);\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_dict_lookup(UnoVal dict, UnoVal key) {\n"
    + "  UnoVal entry;\n"
    + "  if (uno_dict_position(uno_dict_entries(dict), key, &entry) < 0) return uno_word_none;\n"
    + "  return uno_v_some(uno_dict_layout(entry, 2)->children[1]);\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_dict_has(UnoVal dict, UnoVal key) {\n"
    + "  UnoVal entry;\n"
    + "  return uno_v_bool(uno_dict_position(uno_dict_entries(dict), key, &entry) >= 0);\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_dict_insert(UnoVal dict, UnoVal key, UnoVal value) {\n"
    + "  UnoVal entries = uno_dict_entries(dict);\n"
    + "  UnoVal replaced;\n"
    + "  int64_t at = uno_dict_position(entries, key, &replaced);\n"
    + "  UnoVal entry = uno_dict_construct_entry(key, value);\n"
    + "  UnoVal result;\n"
    + "  if (at >= 0) {\n"
    + "    result = uno_dict_spliced(entries, at, 1, &entry);\n"
    + "  } else if (entries.tag >> 8 != 0) {\n"
    + "    /* Appending to a view would keep its dropped entries alive, and a dict that\n"
    + "     * keeps losing its first entry and gaining a last one would never shrink. */\n"
    + "    result = uno_dict_spliced(entries, uno_arc_list_length(entries), 0, &entry);\n"
    + "  } else {\n"
    + "    result = uno_dict_owning(uno_arc_list_append(entry, entries));\n"
    + "  }\n"
    + "  uno_arc_release(entry);\n"
    + "  return result;\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_dict_remove(UnoVal dict, UnoVal key) {\n"
    + "  UnoVal entries = uno_dict_entries(dict);\n"
    + "  UnoVal removed;\n"
    + "  int64_t at = uno_dict_position(entries, key, &removed);\n"
    + "  if (at == 0) return uno_dict_owning(uno_arc_list_drop(entries, 1));\n"
    + "  if (at > 0) return uno_dict_spliced(entries, at, 1, NULL);\n"
    + "  if (!uno_dict_is_constructed(dict, 1)) return uno_dict_construct(entries);\n"
    + "  uno_arc_retain(dict);\n"
    + "  return dict;\n"
    + "}\n"
}

/// Kernels for `uno:json_value`. They follow the `uno:dict` kernels, which every
/// importing module comes after.
function emitJsonValueKernelRuntime(prefix: String): String {
  let core = manglePath(path: modules.libraryPath(relative: "std/uno/core.uno"))
  return "UnoVal " + core + "_DecodeError(UnoVal, UnoVal);\n"
    + "UnoVal " + core + "_EncodeError(UnoVal, UnoVal);\n"
    + "UnoVal " + prefix + "_JsonNull_get(void);\n"
    + "UnoVal " + prefix + "_JsonBool(UnoVal);\n"
    + "UnoVal " + prefix + "_JsonInt(UnoVal);\n"
    + "UnoVal " + prefix + "_JsonFloat(UnoVal);\n"
    + "UnoVal " + prefix + "_JsonString(UnoVal);\n"
    + "UnoVal " + prefix + "_JsonArray(UnoVal);\n"
    + "UnoVal " + prefix + "_JsonObject(UnoVal);\n"
    + "#define uno_json_construct_decode_error " + core + "_DecodeError\n"
    + "#define uno_json_construct_encode_error " + core + "_EncodeError\n"
    + "#define uno_json_construct_null " + prefix + "_JsonNull_get\n"
    + "#define uno_json_construct_bool " + prefix + "_JsonBool\n"
    + "#define uno_json_construct_int " + prefix + "_JsonInt\n"
    + "#define uno_json_construct_float " + prefix + "_JsonFloat\n"
    + "#define uno_json_construct_string " + prefix + "_JsonString\n"
    + "#define uno_json_construct_array " + prefix + "_JsonArray\n"
    + "#define uno_json_construct_object " + prefix + "_JsonObject\n"
    + jsonKernelText + jsonKernelReader + jsonKernelWriter
}

let jsonKernelText: String = ""
    + "/* uno:json_value: exactly `rawParse`, `rawStringify` and `quoted` of the module,\n"
    + " * in one pass over the text. Values under construction live on one stack, and\n"
    + " * error paths are built only when a failure is reported. */\n"
    + "#include <locale.h>\n"
    + "#include <stdlib.h>\n"
    + "#if defined(__APPLE__)\n"
    + "#include <xlocale.h>\n"
    + "#endif\n"
    + "\n"
    + "#define UNO_JSON_BYTES ((int64_t)67108864)\n"
    + "#define UNO_JSON_DEPTH 256\n"
    + "#define UNO_JSON_SAFE_INTEGER ((int64_t)9007199254740991)\n"
    + "\n"
    + "/* Text under construction. Short text never leaves `local`. */\n"
    + "typedef struct UnoJsonText {\n"
    + "  char *data;\n"
    + "  int64_t length;\n"
    + "  int64_t capacity;\n"
    + "  char local[256];\n"
    + "} UnoJsonText;\n"
    + "\n"
    + "static void uno_json_text_open(UnoJsonText *text) {\n"
    + "  text->data = text->local;\n"
    + "  text->length = 0;\n"
    + "  text->capacity = sizeof(text->local);\n"
    + "}\n"
    + "\n"
    + "static void uno_json_text_close(UnoJsonText *text) {\n"
    + "  if (text->data != text->local) free(text->data);\n"
    + "}\n"
    + "\n"
    + "static void uno_json_append(UnoJsonText *text, const void *bytes, int64_t count) {\n"
    + "  if (count > text->capacity - text->length) {\n"
    + "    int64_t capacity = text->capacity;\n"
    + "    while (count > capacity - text->length) {\n"
    + "      if (capacity > INT64_MAX / 2) uno_panic(\"JSON text size overflow\");\n"
    + "      capacity *= 2;\n"
    + "    }\n"
    + "    char *data = (char *)uno_kernel_alloc((size_t)capacity);\n"
    + "    memcpy(data, text->data, (size_t)text->length);\n"
    + "    uno_json_text_close(text);\n"
    + "    text->data = data;\n"
    + "    text->capacity = capacity;\n"
    + "  }\n"
    + "  memcpy(text->data + text->length, bytes, (size_t)count);\n"
    + "  text->length += count;\n"
    + "}\n"
    + "\n"
    + "/* The place of a value: a member or element of the container at `outer`. */\n"
    + "typedef struct UnoJsonPlace {\n"
    + "  const struct UnoJsonPlace *outer;\n"
    + "  UnoVal member; /* a borrowed String, or unit for an array element */\n"
    + "  int64_t element;\n"
    + "} UnoJsonPlace;\n"
    + "\n"
    + "static int64_t uno_json_integer_text(int64_t number, char out[24]) {\n"
    + "  char reversed[24];\n"
    + "  uint64_t magnitude = number < 0 ? 0 - (uint64_t)number : (uint64_t)number;\n"
    + "  int64_t digits = 0, written = 0;\n"
    + "  do {\n"
    + "    reversed[digits++] = (char)('0' + magnitude % 10);\n"
    + "    magnitude /= 10;\n"
    + "  } while (magnitude != 0);\n"
    + "  if (number < 0) out[written++] = '-';\n"
    + "  while (digits > 0) out[written++] = reversed[--digits];\n"
    + "  return written;\n"
    + "}\n"
    + "\n"
    + "/* Err(construct(path, message)) for a failure at `place`; NULL is the root. */\n"
    + "static UnoVal uno_json_failure(UnoVal (*construct)(UnoVal, UnoVal), const UnoJsonPlace *place, const char *message) {\n"
    + "  const UnoJsonPlace *segments[UNO_JSON_DEPTH];\n"
    + "  int count = 0;\n"
    + "  for (; place != NULL; place = place->outer) {\n"
    + "    if (count == UNO_JSON_DEPTH) uno_panic(\"JSON nesting invariant violated\");\n"
    + "    segments[count++] = place;\n"
    + "  }\n"
    + "  UnoJsonText path;\n"
    + "  uno_json_text_open(&path);\n"
    + "  while (count > 0) {\n"
    + "    const UnoJsonPlace *segment = segments[--count];\n"
    + "    if (segment->member.tag == 0) {\n"
    + "      char index[24];\n"
    + "      int64_t width = uno_json_integer_text(segment->element, index);\n"
    + "      uno_json_append(&path, \"[\", 1);\n"
    + "      uno_json_append(&path, index, width);\n"
    + "      uno_json_append(&path, \"]\", 1);\n"
    + "    } else {\n"
    + "      if (path.length != 0) uno_json_append(&path, \".\", 1);\n"
    + "      uno_json_append(&path, uno_as_bytes(segment->member), uno_string_len(segment->member));\n"
    + "    }\n"
    + "  }\n"
    + "  UnoVal path_text = uno_v_str(path.data, path.length);\n"
    + "  uno_json_text_close(&path);\n"
    + "  UnoVal message_text = uno_v_str(message, (int64_t)strlen(message));\n"
    + "  UnoVal error = construct(path_text, message_text);\n"
    + "  uno_arc_release(path_text);\n"
    + "  uno_arc_release(message_text);\n"
    + "  UnoVal result = uno_v_err(error);\n"
    + "  uno_arc_release(error);\n"
    + "  return result;\n"
    + "}\n"
    + "\n"
    + "/* First offset at or after `at` holding a quote, backslash, control byte, or\n"
    + " * the end of the text. */\n"
    + "static int64_t uno_json_run_end(const unsigned char *bytes, int64_t at, int64_t length) {\n"
    + "  const uint64_t ones = UINT64_C(0x0101010101010101);\n"
    + "  const uint64_t highs = UINT64_C(0x8080808080808080);\n"
    + "  for (; length - at >= 8; at += 8) {\n"
    + "    uint64_t word;\n"
    + "    memcpy(&word, bytes + at, sizeof(word));\n"
    + "    uint64_t quote = word ^ (ones * '\"');\n"
    + "    uint64_t backslash = word ^ (ones * '\\\\');\n"
    + "    /* Only bytes below 128 can stop a run. */\n"
    + "    if ((((word - ones * 32) | (quote - ones) | (backslash - ones)) & ~word & highs) != 0) break;\n"
    + "  }\n"
    + "  while (at < length && bytes[at] >= 32 && bytes[at] != '\"' && bytes[at] != '\\\\') at += 1;\n"
    + "  return at;\n"
    + "}\n"
    + "\n"
    + "/* A String from a host may hold bytes that are not UTF-8. Never copy those. */\n"
    + "static void uno_json_check_run(const unsigned char *bytes, int64_t length) {\n"
    + "  int64_t at = 0;\n"
    + "  while (at < length) {\n"
    + "    uint64_t word;\n"
    + "    if (length - at >= 8 && (memcpy(&word, bytes + at, sizeof(word)), (word & UINT64_C(0x8080808080808080)) == 0)) {\n"
    + "      at += 8;\n"
    + "      continue;\n"
    + "    }\n"
    + "    unsigned char first = bytes[at];\n"
    + "    at += 1;\n"
    + "    if (first < 0x80) continue;\n"
    + "    int continuations = first >= 0xc2 && first <= 0xdf ? 1 : (first & 0xf0) == 0xe0 ? 2 : first >= 0xf0 && first <= 0xf4 ? 3 : 0;\n"
    + "    /* The second byte alone excludes overlong forms, surrogates and values past U+10FFFF. */\n"
    + "    unsigned char low = first == 0xe0 ? 0xa0 : first == 0xf0 ? 0x90 : 0x80;\n"
    + "    unsigned char high = first == 0xed ? 0x9f : first == 0xf4 ? 0x8f : 0xbf;\n"
    + "    bool valid = continuations != 0 && length - at >= continuations && bytes[at] >= low && bytes[at] <= high;\n"
    + "    for (int index = 1; valid && index < continuations; index += 1) valid = (bytes[at + index] & 0xc0) == 0x80;\n"
    + "    if (!valid) uno_kernel_panic(\"JSON string run divided a UTF-8 sequence\");\n"
    + "    at += continuations;\n"
    + "  }\n"
    + "}\n"
    + "\n"
    + "/* JSON always writes a decimal point, whatever locale the process selected. */\n"
    + "static locale_t uno_json_locale;\n"
    + "static pthread_once_t uno_json_locale_once = PTHREAD_ONCE_INIT;\n"
    + "static void uno_json_locale_start(void) {\n"
    + "  uno_json_locale = newlocale(LC_NUMERIC_MASK, \"C\", (locale_t)0);\n"
    + "  if (uno_json_locale == (locale_t)0) uno_panic(\"C numeric locale initialization failed\");\n"
    + "}\n"

let jsonKernelReader: String = ""
    + "typedef struct UnoJsonReader {\n"
    + "  const unsigned char *bytes;\n"
    + "  int64_t length;\n"
    + "  int64_t at;\n"
    + "  UnoVal *values; /* owned finished values of every open container */\n"
    + "  int64_t count;\n"
    + "  int64_t capacity;\n"
    + "  UnoJsonText scratch;\n"
    + "  UnoVal failure; /* the owned result once a read returns false */\n"
    + "} UnoJsonReader;\n"
    + "\n"
    + "static bool uno_json_reject(UnoJsonReader *reader, const UnoJsonPlace *place, const char *message) {\n"
    + "  reader->failure = uno_json_failure(uno_json_construct_decode_error, place, message);\n"
    + "  return false;\n"
    + "}\n"
    + "\n"
    + "static int uno_json_byte(const UnoJsonReader *reader, int64_t at) {\n"
    + "  return at < reader->length ? reader->bytes[at] : -1;\n"
    + "}\n"
    + "\n"
    + "static bool uno_json_is_digit(int byte) { return byte >= '0' && byte <= '9'; }\n"
    + "\n"
    + "/* The next byte after whitespace, or -1 at the end of the text. */\n"
    + "static int uno_json_next(UnoJsonReader *reader) {\n"
    + "  for (;; reader->at += 1) {\n"
    + "    int byte = uno_json_byte(reader, reader->at);\n"
    + "    if (byte != ' ' && byte != '\\n' && byte != '\\r' && byte != '\\t') return byte;\n"
    + "  }\n"
    + "}\n"
    + "\n"
    + "static void uno_json_push(UnoJsonReader *reader, UnoVal value) {\n"
    + "  if (reader->count == reader->capacity) {\n"
    + "    reader->capacity *= 2;\n"
    + "    reader->values = (UnoVal *)realloc(reader->values, (size_t)reader->capacity * sizeof(UnoVal));\n"
    + "    if (reader->values == NULL) uno_panic(\"native kernel scratch allocation failed\");\n"
    + "  }\n"
    + "  reader->values[reader->count++] = value;\n"
    + "}\n"
    + "\n"
    + "/* The list of every value pushed since `base`. */\n"
    + "static UnoVal uno_json_pop(UnoJsonReader *reader, int64_t base) {\n"
    + "  UnoVal list = uno_arc_list_array(reader->values + base, reader->count - base);\n"
    + "  while (reader->count > base) uno_arc_release(reader->values[--reader->count]);\n"
    + "  return list;\n"
    + "}\n"
    + "\n"
    + "static UnoVal uno_json_owning(UnoVal (*construct)(UnoVal), UnoVal child) {\n"
    + "  UnoVal value = construct(child);\n"
    + "  uno_arc_release(child);\n"
    + "  return value;\n"
    + "}\n"
    + "\n"
    + "/* Four hex digits at `at`, or -1. */\n"
    + "static int uno_json_hex4(const UnoJsonReader *reader, int64_t at) {\n"
    + "  int value = 0;\n"
    + "  for (int index = 0; index < 4; index += 1) {\n"
    + "    int byte = uno_json_byte(reader, at + index);\n"
    + "    int digit = uno_json_is_digit(byte) ? byte - '0'\n"
    + "      : byte >= 'a' && byte <= 'f' ? byte - 'a' + 10\n"
    + "      : byte >= 'A' && byte <= 'F' ? byte - 'A' + 10 : -1;\n"
    + "    if (digit < 0) return -1;\n"
    + "    value = value * 16 + digit;\n"
    + "  }\n"
    + "  return value;\n"
    + "}\n"
    + "\n"
    + "/* Decode the escape whose letter is at `*at` into the scratch text. */\n"
    + "static bool uno_json_read_escape(UnoJsonReader *reader, const UnoJsonPlace *place, int64_t *at) {\n"
    + "  int escaped = uno_json_byte(reader, *at);\n"
    + "  if (escaped != 'u') {\n"
    + "    char decoded;\n"
    + "    switch (escaped) {\n"
    + "      case '\"': case '\\\\': case '/': decoded = (char)escaped; break;\n"
    + "      case 'b': decoded = '\\b'; break;\n"
    + "      case 'f': decoded = '\\f'; break;\n"
    + "      case 'n': decoded = '\\n'; break;\n"
    + "      case 'r': decoded = '\\r'; break;\n"
    + "      case 't': decoded = '\\t'; break;\n"
    + "      default: return uno_json_reject(reader, place, \"invalid string escape\");\n"
    + "    }\n"
    + "    uno_json_append(&reader->scratch, &decoded, 1);\n"
    + "    *at += 1;\n"
    + "    return true;\n"
    + "  }\n"
    + "  int code = uno_json_hex4(reader, *at + 1);\n"
    + "  if (code < 0) return uno_json_reject(reader, place, \"invalid unicode escape\");\n"
    + "  *at += 5;\n"
    + "  if (code >= 0xdc00 && code <= 0xdfff) return uno_json_reject(reader, place, \"unexpected low surrogate in unicode escape\");\n"
    + "  if (code >= 0xd800 && code <= 0xdbff) {\n"
    + "    if (uno_json_byte(reader, *at) != '\\\\' || uno_json_byte(reader, *at + 1) != 'u') {\n"
    + "      return uno_json_reject(reader, place, \"missing low surrogate after unicode escape\");\n"
    + "    }\n"
    + "    int low = uno_json_hex4(reader, *at + 2);\n"
    + "    if (low < 0xdc00 || low > 0xdfff) return uno_json_reject(reader, place, \"invalid low surrogate in unicode escape\");\n"
    + "    code = 0x10000 + (code - 0xd800) * 1024 + (low - 0xdc00);\n"
    + "    *at += 6;\n"
    + "  }\n"
    + "  unsigned char encoded[4];\n"
    + "  int width;\n"
    + "  if (code < 0x80) {\n"
    + "    width = 1;\n"
    + "    encoded[0] = (unsigned char)code;\n"
    + "  } else if (code < 0x800) {\n"
    + "    width = 2;\n"
    + "    encoded[0] = (unsigned char)(0xc0 | code >> 6);\n"
    + "  } else if (code < 0x10000) {\n"
    + "    width = 3;\n"
    + "    encoded[0] = (unsigned char)(0xe0 | code >> 12);\n"
    + "  } else {\n"
    + "    width = 4;\n"
    + "    encoded[0] = (unsigned char)(0xf0 | code >> 18);\n"
    + "  }\n"
    + "  for (int index = 1; index < width; index += 1) {\n"
    + "    encoded[index] = (unsigned char)(0x80 | (code >> 6 * (width - 1 - index) & 0x3f));\n"
    + "  }\n"
    + "  uno_json_append(&reader->scratch, encoded, width);\n"
    + "  return true;\n"
    + "}\n"
    + "\n"
    + "/* Read the string at the current byte. */\n"
    + "static bool uno_json_read_string(UnoJsonReader *reader, const UnoJsonPlace *place, UnoVal *out) {\n"
    + "  if (uno_json_byte(reader, reader->at) != '\"') return uno_json_reject(reader, place, \"expected string\");\n"
    + "  int64_t at = reader->at + 1;\n"
    + "  bool decoded = false;\n"
    + "  reader->scratch.length = 0;\n"
    + "  for (;;) {\n"
    + "    int64_t end = uno_json_run_end(reader->bytes, at, reader->length);\n"
    + "    if (end >= reader->length) return uno_json_reject(reader, place, \"unterminated string\");\n"
    + "    if (reader->bytes[end] < 32) return uno_json_reject(reader, place, \"unescaped control character in string\");\n"
    + "    uno_json_check_run(reader->bytes + at, end - at);\n"
    + "    if (reader->bytes[end] == '\"') {\n"
    + "      reader->at = end + 1;\n"
    + "      if (decoded) {\n"
    + "        uno_json_append(&reader->scratch, reader->bytes + at, end - at);\n"
    + "        *out = uno_v_str(reader->scratch.data, reader->scratch.length);\n"
    + "      } else {\n"
    + "        *out = uno_v_str((const char *)reader->bytes + at, end - at);\n"
    + "      }\n"
    + "      return true;\n"
    + "    }\n"
    + "    if (decoded && end + 1 >= reader->length) return uno_json_reject(reader, place, \"unterminated string escape\");\n"
    + "    uno_json_append(&reader->scratch, reader->bytes + at, end - at);\n"
    + "    decoded = true;\n"
    + "    at = end + 1;\n"
    + "    if (!uno_json_read_escape(reader, place, &at)) return false;\n"
    + "  }\n"
    + "}\n"
    + "\n"
    + "/* A decimal whose digits form an integer of at most 53 bits, scaled by at most\n"
    + " * 10^22, is one correctly rounded operation on two exact doubles. */\n"
    + "static bool uno_json_exact_decimal(const unsigned char *token, int64_t length, double *out) {\n"
    + "  static const double powers[23] = {\n"
    + "    1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,\n"
    + "    1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,\n"
    + "  };\n"
    + "  bool negative = token[0] == '-', fraction = false;\n"
    + "  int64_t at = negative ? 1 : 0, mantissa = 0, scale = 0;\n"
    + "  for (; at < length && token[at] != 'e' && token[at] != 'E'; at += 1) {\n"
    + "    if (token[at] == '.') {\n"
    + "      fraction = true;\n"
    + "      continue;\n"
    + "    }\n"
    + "    int64_t digit = token[at] - '0';\n"
    + "    if (mantissa > (UNO_JSON_SAFE_INTEGER - digit) / 10) return false;\n"
    + "    mantissa = mantissa * 10 + digit;\n"
    + "    if (fraction) scale -= 1;\n"
    + "  }\n"
    + "  if (at < length) {\n"
    + "    at += 1;\n"
    + "    bool shrinks = token[at] == '-';\n"
    + "    if (token[at] == '-' || token[at] == '+') at += 1;\n"
    + "    if (length - at > 4) return false;\n"
    + "    int64_t exponent = 0;\n"
    + "    for (; at < length; at += 1) exponent = exponent * 10 + (token[at] - '0');\n"
    + "    scale += shrinks ? -exponent : exponent;\n"
    + "  }\n"
    + "  if (scale < -22 || scale > 22) return false;\n"
    + "  double magnitude = scale < 0 ? (double)mantissa / powers[-scale] : (double)mantissa * powers[scale];\n"
    + "  *out = negative ? -magnitude : magnitude;\n"
    + "  return true;\n"
    + "}\n"
    + "\n"
    + "static bool uno_json_read_number(UnoJsonReader *reader, const UnoJsonPlace *place, UnoVal *out) {\n"
    + "  int64_t start = reader->at;\n"
    + "  bool negative = reader->bytes[start] == '-';\n"
    + "  int64_t at = start + (negative ? 1 : 0);\n"
    + "  if (!uno_json_is_digit(uno_json_byte(reader, at))) return uno_json_reject(reader, place, \"invalid json number\");\n"
    + "  int64_t magnitude = 0;\n"
    + "  bool safe = true;\n"
    + "  if (reader->bytes[at] == '0') {\n"
    + "    at += 1;\n"
    + "    if (uno_json_is_digit(uno_json_byte(reader, at))) return uno_json_reject(reader, place, \"invalid json number\");\n"
    + "  } else {\n"
    + "    for (; uno_json_is_digit(uno_json_byte(reader, at)); at += 1) {\n"
    + "      int64_t digit = reader->bytes[at] - '0';\n"
    + "      safe = safe && magnitude <= (UNO_JSON_SAFE_INTEGER - digit) / 10;\n"
    + "      if (safe) magnitude = magnitude * 10 + digit;\n"
    + "    }\n"
    + "  }\n"
    + "  bool integer = safe;\n"
    + "  if (uno_json_byte(reader, at) == '.') {\n"
    + "    integer = false;\n"
    + "    int64_t digits = ++at;\n"
    + "    while (uno_json_is_digit(uno_json_byte(reader, at))) at += 1;\n"
    + "    if (at == digits) return uno_json_reject(reader, place, \"invalid json number\");\n"
    + "  }\n"
    + "  int marker = uno_json_byte(reader, at);\n"
    + "  if (marker == 'e' || marker == 'E') {\n"
    + "    integer = false;\n"
    + "    int sign = uno_json_byte(reader, ++at);\n"
    + "    if (sign == '+' || sign == '-') at += 1;\n"
    + "    int64_t digits = at;\n"
    + "    while (uno_json_is_digit(uno_json_byte(reader, at))) at += 1;\n"
    + "    if (at == digits) return uno_json_reject(reader, place, \"invalid json number\");\n"
    + "  }\n"
    + "  reader->at = at;\n"
    + "  if (integer) {\n"
    + "    *out = uno_json_construct_int(uno_v_int(negative ? -magnitude : magnitude));\n"
    + "    return true;\n"
    + "  }\n"
    + "  double number;\n"
    + "  if (!uno_json_exact_decimal(reader->bytes + start, at - start, &number)) {\n"
    + "    int code = pthread_once(&uno_json_locale_once, uno_json_locale_start);\n"
    + "    if (code != 0) uno_panic(\"C numeric locale initialization failed\");\n"
    + "    UnoJsonText *token = &reader->scratch;\n"
    + "    token->length = 0;\n"
    + "    uno_json_append(token, reader->bytes + start, at - start);\n"
    + "    uno_json_append(token, \"\", 1);\n"
    + "    char *end = NULL;\n"
    + "    number = strtod_l(token->data, &end, uno_json_locale);\n"
    + "    if (end != token->data + (at - start) || !__builtin_isfinite(number)) {\n"
    + "      return uno_json_reject(reader, place, \"invalid json number\");\n"
    + "    }\n"
    + "  }\n"
    + "  *out = uno_json_construct_float(uno_v_float(number));\n"
    + "  return true;\n"
    + "}\n"
    + "\n"
    + "static bool uno_json_read_value(UnoJsonReader *reader, const UnoJsonPlace *place, int depth, UnoVal *out);\n"
    + "\n"
    + "static bool uno_json_read_array(UnoJsonReader *reader, const UnoJsonPlace *place, int depth, UnoVal *out) {\n"
    + "  int64_t base = reader->count;\n"
    + "  UnoJsonPlace here = { .outer = place, .member = { 0, 0 }, .element = 0 };\n"
    + "  reader->at += 1;\n"
    + "  if (uno_json_next(reader) == ']') {\n"
    + "    reader->at += 1;\n"
    + "    *out = uno_json_owning(uno_json_construct_array, uno_json_pop(reader, base));\n"
    + "    return true;\n"
    + "  }\n"
    + "  for (;; here.element += 1) {\n"
    + "    if (uno_json_next(reader) == ']') return uno_json_reject(reader, &here, \"expected json value\");\n"
    + "    UnoVal item;\n"
    + "    if (!uno_json_read_value(reader, &here, depth, &item)) return false;\n"
    + "    uno_json_push(reader, item);\n"
    + "    int delimiter = uno_json_next(reader);\n"
    + "    if (delimiter != ',' && delimiter != ']') return uno_json_reject(reader, place, \"expected ',' or ']'\");\n"
    + "    reader->at += 1;\n"
    + "    if (delimiter == ']') {\n"
    + "      *out = uno_json_owning(uno_json_construct_array, uno_json_pop(reader, base));\n"
    + "      return true;\n"
    + "    }\n"
    + "  }\n"
    + "}\n"
    + "\n"
    + "/* Read one member and push its entry. The place borrows the key, so the key is\n"
    + " * released only after everything inside the member is read. */\n"
    + "static bool uno_json_read_member(UnoJsonReader *reader, const UnoJsonPlace *place, int depth, int64_t base, UnoDictIndex *index) {\n"
    + "  UnoVal key;\n"
    + "  if (!uno_json_read_string(reader, place, &key)) return false;\n"
    + "  UnoJsonPlace here = { .outer = place, .member = key, .element = 0 };\n"
    + "  UnoVal value;\n"
    + "  bool read;\n"
    + "  if (!uno_dict_admit(index, reader->values + base, reader->count - base, key)) {\n"
    + "    read = uno_json_reject(reader, &here, \"duplicate field\");\n"
    + "  } else if (uno_json_next(reader) != ':') {\n"
    + "    read = uno_json_reject(reader, &here, \"expected ':'\");\n"
    + "  } else {\n"
    + "    reader->at += 1;\n"
    + "    read = uno_json_read_value(reader, &here, depth, &value);\n"
    + "  }\n"
    + "  if (read) {\n"
    + "    uno_json_push(reader, uno_dict_construct_entry(key, value));\n"
    + "    uno_arc_release(value);\n"
    + "  }\n"
    + "  uno_arc_release(key);\n"
    + "  return read;\n"
    + "}\n"
    + "\n"
    + "static bool uno_json_read_object(UnoJsonReader *reader, const UnoJsonPlace *place, int depth, UnoVal *out) {\n"
    + "  int64_t base = reader->count;\n"
    + "  UnoDictIndex index = { .slots = NULL, .mask = 0 };\n"
    + "  reader->at += 1;\n"
    + "  bool open = uno_json_next(reader) != '}';\n"
    + "  if (!open) reader->at += 1;\n"
    + "  while (open) {\n"
    + "    (void)uno_json_next(reader);\n"
    + "    if (!uno_json_read_member(reader, place, depth, base, &index)) {\n"
    + "      free(index.slots);\n"
    + "      return false;\n"
    + "    }\n"
    + "    int delimiter = uno_json_next(reader);\n"
    + "    if (delimiter != ',' && delimiter != '}') {\n"
    + "      free(index.slots);\n"
    + "      return uno_json_reject(reader, place, \"expected ',' or '}'\");\n"
    + "    }\n"
    + "    reader->at += 1;\n"
    + "    open = delimiter == ',';\n"
    + "  }\n"
    + "  free(index.slots);\n"
    + "  *out = uno_json_owning(uno_json_construct_object, uno_dict_owning(uno_json_pop(reader, base)));\n"
    + "  return true;\n"
    + "}\n"
    + "\n"
    + "static bool uno_json_matches(const UnoJsonReader *reader, const char *literal, int64_t length) {\n"
    + "  return reader->length - reader->at >= length && memcmp(reader->bytes + reader->at, literal, (size_t)length) == 0;\n"
    + "}\n"
    + "\n"
    + "/* Read one value inside `depth` open containers. `*out` is owned on success. */\n"
    + "static bool uno_json_read_value(UnoJsonReader *reader, const UnoJsonPlace *place, int depth, UnoVal *out) {\n"
    + "  int first = uno_json_next(reader);\n"
    + "  if (first < 0) return uno_json_reject(reader, place, \"expected json value\");\n"
    + "  if (first == '\"') {\n"
    + "    UnoVal text;\n"
    + "    if (!uno_json_read_string(reader, place, &text)) return false;\n"
    + "    *out = uno_json_owning(uno_json_construct_string, text);\n"
    + "    return true;\n"
    + "  }\n"
    + "  if (first == '[' || first == '{') {\n"
    + "    if (depth >= UNO_JSON_DEPTH) return uno_json_reject(reader, place, \"JSON nesting limit exceeded\");\n"
    + "    return first == '[' ? uno_json_read_array(reader, place, depth + 1, out) : uno_json_read_object(reader, place, depth + 1, out);\n"
    + "  }\n"
    + "  if (first == '-' || uno_json_is_digit(first)) return uno_json_read_number(reader, place, out);\n"
    + "  if (uno_json_matches(reader, \"true\", 4)) {\n"
    + "    reader->at += 4;\n"
    + "    *out = uno_json_construct_bool(uno_v_bool(true));\n"
    + "  } else if (uno_json_matches(reader, \"false\", 5)) {\n"
    + "    reader->at += 5;\n"
    + "    *out = uno_json_construct_bool(uno_v_bool(false));\n"
    + "  } else if (uno_json_matches(reader, \"null\", 4)) {\n"
    + "    reader->at += 4;\n"
    + "    *out = uno_json_construct_null();\n"
    + "  } else {\n"
    + "    return uno_json_reject(reader, place, \"invalid json value\");\n"
    + "  }\n"
    + "  return true;\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_json_value_parse(UnoVal source) {\n"
    + "  UnoJsonReader reader = { .bytes = uno_as_bytes(source), .length = uno_string_len(source) };\n"
    + "  if (reader.length > UNO_JSON_BYTES) return uno_json_failure(uno_json_construct_decode_error, NULL, \"json input limit exceeded\");\n"
    + "  reader.capacity = 32;\n"
    + "  reader.values = (UnoVal *)uno_kernel_alloc((size_t)reader.capacity * sizeof(UnoVal));\n"
    + "  uno_json_text_open(&reader.scratch);\n"
    + "  UnoVal value;\n"
    + "  UnoVal result;\n"
    + "  if (!uno_json_read_value(&reader, NULL, 0, &value)) {\n"
    + "    result = reader.failure;\n"
    + "  } else if (uno_json_next(&reader) >= 0) {\n"
    + "    uno_arc_release(value);\n"
    + "    result = uno_json_failure(uno_json_construct_decode_error, NULL, \"trailing characters after json value\");\n"
    + "  } else {\n"
    + "    result = uno_v_ok(value);\n"
    + "    uno_arc_release(value);\n"
    + "  }\n"
    + "  while (reader.count > 0) uno_arc_release(reader.values[--reader.count]);\n"
    + "  free(reader.values);\n"
    + "  uno_json_text_close(&reader.scratch);\n"
    + "  return result;\n"
    + "}\n"

let jsonKernelWriter: String = ""
    + "/* Append unless that would make the text longer than `limit`. */\n"
    + "static bool uno_json_put(UnoJsonText *text, int64_t limit, const void *bytes, int64_t count) {\n"
    + "  if (count > limit - text->length) return false;\n"
    + "  uno_json_append(text, bytes, count);\n"
    + "  return true;\n"
    + "}\n"
    + "\n"
    + "static bool uno_json_put_string(UnoJsonText *text, int64_t limit, UnoVal string) {\n"
    + "  const unsigned char *bytes = uno_as_bytes(string);\n"
    + "  int64_t length = uno_string_len(string);\n"
    + "  /* The room left once every remaining byte of the string is written. */\n"
    + "  int64_t spare = limit - text->length - length - 2;\n"
    + "  if (spare < 0) return false;\n"
    + "  uno_json_append(text, \"\\\"\", 1);\n"
    + "  for (int64_t at = 0;; at += 1) {\n"
    + "    int64_t end = uno_json_run_end(bytes, at, length);\n"
    + "    if (at != 0 || end != length) uno_json_check_run(bytes + at, end - at);\n"
    + "    uno_json_append(text, bytes + at, end - at);\n"
    + "    if (end == length) break;\n"
    + "    unsigned char byte = bytes[end];\n"
    + "    char escape[6] = { '\\\\', 'u', '0', '0', (char)('0' + (byte >> 4)), \"0123456789abcdef\"[byte & 15] };\n"
    + "    int64_t width = 2;\n"
    + "    switch (byte) {\n"
    + "      case '\"': case '\\\\': escape[1] = (char)byte; break;\n"
    + "      case '\\b': escape[1] = 'b'; break;\n"
    + "      case '\\f': escape[1] = 'f'; break;\n"
    + "      case '\\n': escape[1] = 'n'; break;\n"
    + "      case '\\r': escape[1] = 'r'; break;\n"
    + "      case '\\t': escape[1] = 't'; break;\n"
    + "      default: width = 6;\n"
    + "    }\n"
    + "    spare -= width - 1;\n"
    + "    if (spare < 0) return false;\n"
    + "    uno_json_append(text, escape, width);\n"
    + "    at = end;\n"
    + "  }\n"
    + "  uno_json_append(text, \"\\\"\", 1);\n"
    + "  return true;\n"
    + "}\n"
    + "\n"
    + "/* Exactly `float.toString`: `number` rounded to the fewest digits that read back\n"
    + " * as `number`, with an exponent below 1e-6 and from 1e21. Returns the width. */\n"
    + "static int64_t uno_json_float_text(double number, char out[40]) {\n"
    + "  if (number == 0) {\n"
    + "    out[0] = '0';\n"
    + "    return 1;\n"
    + "  }\n"
    + "  double magnitude = number < 0 ? -number : number;\n"
    + "  if (magnitude < 1e15 && magnitude == (double)(int64_t)magnitude) return uno_json_integer_text((int64_t)number, out);\n"
    + "  if (!__builtin_isfinite(number)) uno_panic(\"snprintf scientific layout invariant\");\n"
    + "  int code = pthread_once(&uno_json_locale_once, uno_json_locale_start);\n"
    + "  if (code != 0) uno_panic(\"C numeric locale initialization failed\");\n"
    + "  locale_t prior = uselocale(uno_json_locale);\n"
    + "  if (prior == (locale_t)0) uno_panic(\"selecting C numeric locale failed\");\n"
    + "  char text[40];\n"
    + "  /* A normal double keeps any decimal of up to 15 digits, so when 15 digits read\n"
    + "   * back exactly, the shortest form is those digits without trailing zeros. */\n"
    + "  int significant = magnitude < 2.2250738585072014e-308 ? 1 : 15;\n"
    + "  for (;; significant += 1) {\n"
    + "    if (significant > 17) uno_panic(\"finite Float did not round-trip within 17 digits\");\n"
    + "    int width = snprintf(text, sizeof(text), \"%.*e\", significant - 1, magnitude);\n"
    + "    if (width <= 0 || width >= (int)sizeof(text)) uno_panic(\"scientific formatting exceeded its bounded storage\");\n"
    + "    if (strtod(text, NULL) == magnitude) break;\n"
    + "  }\n"
    + "  if (uselocale(prior) == (locale_t)0) uno_panic(\"restoring numeric locale failed\");\n"
    + "  char digits[17];\n"
    + "  int count = 0;\n"
    + "  const char *at = text;\n"
    + "  for (; *at != 'e'; at += 1) {\n"
    + "    if (*at != '.') digits[count++] = *at;\n"
    + "  }\n"
    + "  while (count > 1 && digits[count - 1] == '0') count -= 1;\n"
    + "  int exponent = atoi(at + 1);\n"
    + "  int point = exponent + 1;\n"
    + "  int64_t written = 0;\n"
    + "  if (number < 0) out[written++] = '-';\n"
    + "  if (point > 21 || point <= -6) {\n"
    + "    out[written++] = digits[0];\n"
    + "    if (count > 1) out[written++] = '.';\n"
    + "    for (int index = 1; index < count; index += 1) out[written++] = digits[index];\n"
    + "    out[written++] = 'e';\n"
    + "    if (exponent > 0) out[written++] = '+';\n"
    + "    return written + uno_json_integer_text(exponent, out + written);\n"
    + "  }\n"
    + "  if (point <= 0) {\n"
    + "    out[written++] = '0';\n"
    + "    out[written++] = '.';\n"
    + "    for (int index = point; index < 0; index += 1) out[written++] = '0';\n"
    + "  }\n"
    + "  for (int index = 0; index < count; index += 1) {\n"
    + "    if (index == point && index > 0) out[written++] = '.';\n"
    + "    out[written++] = digits[index];\n"
    + "  }\n"
    + "  for (int index = count; index < point; index += 1) out[written++] = '0';\n"
    + "  return written;\n"
    + "}\n"
    + "\n"
    + "typedef struct UnoJsonWriter {\n"
    + "  UnoJsonText text;\n"
    + "  UnoVal failure; /* the owned result once a write returns false */\n"
    + "} UnoJsonWriter;\n"
    + "\n"
    + "static bool uno_json_refuse(UnoJsonWriter *writer, const UnoJsonPlace *place, const char *message) {\n"
    + "  writer->failure = uno_json_failure(uno_json_construct_encode_error, place, message);\n"
    + "  return false;\n"
    + "}\n"
    + "\n"
    + "static bool uno_json_write(UnoJsonWriter *writer, const UnoJsonPlace *place, const char *token, int64_t length) {\n"
    + "  return uno_json_put(&writer->text, UNO_JSON_BYTES, token, length)\n"
    + "    || uno_json_refuse(writer, place, \"JSON output limit exceeded\");\n"
    + "}\n"
    + "\n"
    + "static bool uno_json_write_string(UnoJsonWriter *writer, const UnoJsonPlace *place, UnoVal string) {\n"
    + "  return uno_json_put_string(&writer->text, UNO_JSON_BYTES, string)\n"
    + "    || uno_json_refuse(writer, place, \"JSON output limit exceeded\");\n"
    + "}\n"
    + "\n"
    + "/* Write one value inside `depth` open containers. */\n"
    + "static bool uno_json_write_value(UnoJsonWriter *writer, const UnoJsonPlace *place, int depth, UnoVal value) {\n"
    + "  if (value.tag != 13) uno_panic(\"JSON value layout invariant violated\");\n"
    + "  const UnoNamedLayout *layout = (const UnoNamedLayout *)(uintptr_t)value.payload;\n"
    + "  if (layout->kind != 4 || layout->count > 1) uno_panic(\"JSON value layout invariant violated\");\n"
    + "  const char *constructor = ((const UnoSchemaLayout *)layout->schema)->name;\n"
    + "  if (layout->count == 0) return uno_json_write(writer, place, \"null\", 4);\n"
    + "  UnoVal child = layout->children[0];\n"
    + "  if (strcmp(constructor, \"JsonString\") == 0) return uno_json_write_string(writer, place, child);\n"
    + "  char number[40];\n"
    + "  if (strcmp(constructor, \"JsonInt\") == 0) {\n"
    + "    int64_t integer = uno_as_int(child);\n"
    + "    if (integer < -UNO_JSON_SAFE_INTEGER || integer > UNO_JSON_SAFE_INTEGER) return uno_json_refuse(writer, place, \"invalid JsonInt\");\n"
    + "    return uno_json_write(writer, place, number, uno_json_integer_text(integer, number));\n"
    + "  }\n"
    + "  if (strcmp(constructor, \"JsonFloat\") == 0) {\n"
    + "    return uno_json_write(writer, place, number, uno_json_float_text(uno_as_float(child), number));\n"
    + "  }\n"
    + "  if (strcmp(constructor, \"JsonBool\") == 0) {\n"
    + "    return child.payload != 0 ? uno_json_write(writer, place, \"true\", 4) : uno_json_write(writer, place, \"false\", 5);\n"
    + "  }\n"
    + "  bool array = strcmp(constructor, \"JsonArray\") == 0;\n"
    + "  if (!array && strcmp(constructor, \"JsonObject\") != 0) uno_panic(\"JSON value layout invariant violated\");\n"
    + "  if (depth >= UNO_JSON_DEPTH) return uno_json_refuse(writer, place, \"JSON nesting limit exceeded\");\n"
    + "  UnoVal list = array ? child : uno_dict_entries(child);\n"
    + "  int64_t length = uno_arc_list_length(list);\n"
    + "  const UnoVal *items = uno_arc_list_materialize(list);\n"
    + "  UnoJsonPlace here = { .outer = place, .member = { 0, 0 }, .element = 0 };\n"
    + "  if (!uno_json_write(writer, place, array ? \"[\" : \"{\", 1)) return false;\n"
    + "  for (; here.element < length; here.element += 1) {\n"
    + "    UnoVal item = items[here.element];\n"
    + "    if (here.element > 0 && !uno_json_write(writer, place, \",\", 1)) return false;\n"
    + "    if (!array) {\n"
    + "      const UnoNamedLayout *entry = uno_dict_layout(item, 2);\n"
    + "      here.member = entry->children[0];\n"
    + "      item = entry->children[1];\n"
    + "      if (!uno_json_write_string(writer, &here, here.member) || !uno_json_write(writer, place, \":\", 1)) return false;\n"
    + "    }\n"
    + "    if (!uno_json_write_value(writer, &here, depth + 1, item)) return false;\n"
    + "  }\n"
    + "  return uno_json_write(writer, place, array ? \"]\" : \"}\", 1);\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_json_value_stringify(UnoVal value) {\n"
    + "  UnoJsonWriter writer;\n"
    + "  uno_json_text_open(&writer.text);\n"
    + "  UnoVal result;\n"
    + "  if (uno_json_write_value(&writer, NULL, 0, value)) {\n"
    + "    UnoVal text = uno_v_str(writer.text.data, writer.text.length);\n"
    + "    result = uno_v_ok(text);\n"
    + "    uno_arc_release(text);\n"
    + "  } else {\n"
    + "    result = writer.failure;\n"
    + "  }\n"
    + "  uno_json_text_close(&writer.text);\n"
    + "  return result;\n"
    + "}\n"
    + "\n"
    + "UnoVal uno_json_value_quoted(UnoVal string, UnoVal room) {\n"
    + "  int64_t limit = uno_as_int(room);\n"
    + "  int64_t spare;\n"
    + "  if (__builtin_sub_overflow(limit, uno_string_len(string), &spare) || __builtin_sub_overflow(spare, 2, &spare)) {\n"
    + "    uno_kernel_panic(\"JSON integer overflow\");\n"
    + "  }\n"
    + "  if (spare < 0) return uno_word_none;\n"
    + "  UnoJsonText text;\n"
    + "  uno_json_text_open(&text);\n"
    + "  UnoVal result = uno_word_none;\n"
    + "  if (uno_json_put_string(&text, limit, string)) {\n"
    + "    UnoVal literal = uno_v_str(text.data, text.length);\n"
    + "    result = uno_v_some(literal);\n"
    + "    uno_arc_release(literal);\n"
    + "  }\n"
    + "  uno_json_text_close(&text);\n"
    + "  return result;\n"
    + "}\n"

/// Native fork-join worker runtime shared by compiler batches and `posix:parallel`.
/// The caller's thread participates; N lanes therefore require only N-1 pthreads.
/// Jobs and the unary operation stay owned by the synchronous caller until every
/// worker has joined.
function emitModuleCheckRuntime(seed: Int): String {
  if (seed < 0) {
    return ""
  }
  return "#include <pthread.h>\n#include <stdatomic.h>\n#include <stdio.h>\n#include <stdlib.h>\n"
    + "#include <unistd.h>\n#include <limits.h>\n#include <sys/stat.h>\n#include <fcntl.h>\n"
    + "#if defined(__linux__)\n#include <sched.h>\n#endif\n\n"
    + "void uno_arc_retain(UnoVal);\n"
    + "UnoVal uno_list_get(UnoVal, int64_t);\n"
    + "int64_t uno_list_len(UnoVal);\n"
    + "UnoVal uno_apply1(UnoVal, UnoVal);\n"
    + "UnoVal uno_v_list(UnoVal *, int64_t);\n"
    + "UnoVal uno_v_str(const char *, int64_t);\n\n"
    + "typedef struct UnoModuleCheckBatch {\n"
    + "  UnoVal jobs;\n  UnoVal operation;\n  int64_t count;\n"
    + "  _Atomic int64_t next;\n"
    + "  UnoVal *outcomes;\n} UnoModuleCheckBatch;\n\n"
    + "static void uno_module_check_report(const char *operation, int code) {\n"
    + "  dprintf(STDERR_FILENO, \"uno parallel: %s failed with code %d\\n\", operation, code);\n"
    + "}\n\n"
    + "static UnoVal uno_module_check_error(const char *operation, int code) {\n"
    + "  (void)operation;\n"
    + "  return uno_v_err(uno_v_int((int64_t)code));\n"
    + "}\n\n"
    + "static void uno_module_check_join_fatal(int code) {\n"
    + "  uno_module_check_report(\"pthread_join\", code);\n"
    + "  _Exit(70);\n}\n\n"
    + "extern void uno_tls_batch_begin(void);\n"
    + "extern void uno_tls_batch_end(void);\n"
    + "extern void uno_tls_flush(void);\n"
    + "extern void uno_arc_mark_mt(UnoVal);\n\n"
    + "static void *uno_module_check_worker(void *opaque) {\n"
    + "  UnoModuleCheckBatch *batch = (UnoModuleCheckBatch *)opaque;\n"
    + "  uno_tls_batch_begin();\n"
    + "  for (;;) {\n"
    + "    int64_t index = atomic_fetch_add_explicit(&batch->next, 1, memory_order_relaxed);\n"
    + "    if (index >= batch->count) { uno_tls_batch_end(); return NULL; }\n"
    + "    UnoVal job = uno_list_get(batch->jobs, index);\n"
    + "    UnoVal outcome = uno_apply1(batch->operation, job);\n"
    + "    uno_arc_mark_mt(outcome);\n"
    + "    uno_arc_release(job);\n"
    + "    batch->outcomes[index] = outcome;\n"
    + "  }\n}\n\n"
    + "static int uno_module_check_stack_size(size_t *bytes) {\n"
    + "  const char *configured = getenv(\"UNO_STACK_SIZE\");\n"
    + "  if (configured == NULL || configured[0] == '\\0') {\n"
    + "    *bytes = (size_t)67108864;\n    return 0;\n  }\n"
    + "  errno = 0;\n  char *end = NULL;\n"
    + "  unsigned long long parsed = strtoull(configured, &end, 10);\n"
    + "  if (errno != 0) return errno;\n"
    + "  if (end == configured || *end != '\\0' || parsed == 0 || parsed > (unsigned long long)SIZE_MAX) return EINVAL;\n"
    + "  *bytes = (size_t)parsed;\n  return 0;\n}\n\n"
    + "UnoVal uno_module_check_available_processors(UnoVal unused) {\n"
    + "  (void)unused;\n  errno = 0;\n"
    + "#if defined(__linux__)\n"
    + "  size_t capacity = CPU_SETSIZE;\n"
    + "  for (;;) {\n"
    + "    size_t bytes = CPU_ALLOC_SIZE(capacity);\n"
    + "    cpu_set_t *available = CPU_ALLOC(capacity);\n"
    + "    if (available == NULL) return uno_module_check_error(\"CPU affinity allocation\", ENOMEM);\n"
    + "    CPU_ZERO_S(bytes, available);\n"
    + "    int status = sched_getaffinity(0, bytes, available);\n"
    + "    int code = errno;\n"
    + "    int count = status == 0 ? CPU_COUNT_S(bytes, available) : 0;\n"
    + "    CPU_FREE(available);\n"
    + "    if (status == 0) {\n"
    + "      if (count < 1) return uno_module_check_error(\"empty CPU affinity\", EINVAL);\n"
    + "      return uno_v_ok(uno_v_int((int64_t)count));\n"
    + "    }\n"
    + "    if (code != EINVAL) return uno_module_check_error(\"sched_getaffinity\", code);\n"
    + "    if (capacity > (size_t)INT_MAX / 2) return uno_module_check_error(\"CPU affinity size\", EOVERFLOW);\n"
    + "    capacity *= 2;\n"
    + "  }\n"
    + "#else\n"
    + "  long count = sysconf(_SC_NPROCESSORS_ONLN);\n"
    + "  if (count < 1) return uno_module_check_error(\"sysconf(_SC_NPROCESSORS_ONLN)\", errno == 0 ? EINVAL : errno);\n"
    + "  return uno_v_ok(uno_v_int((int64_t)count));\n"
    + "#endif\n}\n\n"
    + "UnoVal uno_module_check_run(UnoVal jobs, UnoVal operation, UnoVal requested_lanes) {\n"
    + "  int64_t count = uno_list_len(jobs);\n"
    + "  int64_t lanes = uno_as_int(requested_lanes);\n"
    + "  if (lanes < 1) return uno_module_check_error(\"invalid lane count\", EINVAL);\n"
    + "  if (count == 0) {\n"
    + "    UnoVal empty = uno_v_list(NULL, 0);\n"
    + "    UnoVal result = uno_v_ok(empty);\n"
    + "    uno_arc_release(empty);\n    return result;\n  }\n"
    + "  if (lanes > count) lanes = count;\n"
    + "  if ((uint64_t)count > SIZE_MAX / sizeof(UnoVal)) return uno_module_check_error(\"outcome allocation size\", EOVERFLOW);\n"
    + "  UnoVal *outcomes = (UnoVal *)calloc((size_t)count, sizeof(UnoVal));\n"
    + "  if (outcomes == NULL) return uno_module_check_error(\"outcome allocation\", ENOMEM);\n"
    + "  int64_t worker_count = lanes - 1;\n"
    + "  pthread_t *threads = NULL;\n"
    + "  if (worker_count > 0) {\n"
    + "    if ((uint64_t)worker_count > SIZE_MAX / sizeof(pthread_t)) { free(outcomes); return uno_module_check_error(\"thread allocation size\", EOVERFLOW); }\n"
    + "    threads = (pthread_t *)calloc((size_t)worker_count, sizeof(pthread_t));\n"
    + "    if (threads == NULL) { free(outcomes); return uno_module_check_error(\"thread allocation\", ENOMEM); }\n"
    + "  }\n"
  + "  if (count > 1 && worker_count > 0) {\n"
    + "    UnoVal warm_item = uno_list_get(jobs, 1);\n"
    + "    uno_arc_release(warm_item);\n  }\n"
    + "  uno_arc_mark_mt(jobs);\n"
    + "  uno_arc_mark_mt(operation);\n"
    + "  UnoModuleCheckBatch batch = { .jobs = jobs, .operation = operation, .count = count, .next = 0, .outcomes = outcomes };\n"
    + "  pthread_attr_t attributes;\n"
    + "  int status = pthread_attr_init(&attributes);\n"
    + "  if (status != 0) { free(threads); free(outcomes); return uno_module_check_error(\"pthread_attr_init\", status); }\n"
    + "  size_t stack_size = 0;\n"
    + "  status = uno_module_check_stack_size(&stack_size);\n"
    + "  if (status == 0) status = pthread_attr_setstacksize(&attributes, stack_size);\n"
    + "  if (status != 0) {\n"
    + "    int destroyed = pthread_attr_destroy(&attributes);\n"
    + "    if (destroyed != 0) uno_module_check_report(\"pthread_attr_destroy\", destroyed);\n"
    + "    free(threads); free(outcomes); return uno_module_check_error(\"worker stack configuration\", status);\n  }\n"
    + "  /* Workers can only reclaim their own cached budget, so publish the caller's. */\n"
    + "  uno_tls_flush();\n"
    + "  int64_t created = 0;\n"
    + "  for (; created < worker_count; created += 1) {\n"
    + "    status = pthread_create(&threads[created], &attributes, uno_module_check_worker, &batch);\n"
    + "    if (status != 0) break;\n  }\n"
    + "  if (status != 0) {\n"
    + "    uno_module_check_report(\"pthread_create reduced parallelism\", status);\n"
    + "    status = 0;\n  }\n"
    + "  (void)uno_module_check_worker(&batch);\n"
    + "  for (int64_t index = 0; index < created; index += 1) {\n"
    + "    int joined = pthread_join(threads[index], NULL);\n"
    + "    if (joined != 0) uno_module_check_join_fatal(joined);\n  }\n"
    + "  int destroyed = pthread_attr_destroy(&attributes);\n"
    + "  free(threads);\n"
    + "  if (destroyed != 0) {\n"
    + "    for (int64_t index = 0; index < count; index += 1) uno_arc_release(outcomes[index]);\n"
    + "    free(outcomes);\n"
    + "    return uno_module_check_error(\"pthread_attr_destroy\", destroyed);\n  }\n"
    + "  UnoVal values = uno_v_list(outcomes, count);\n"
    + "  for (int64_t index = 0; index < count; index += 1) uno_arc_release(outcomes[index]);\n"
    + "  free(outcomes);\n"
    + "  UnoVal result = uno_v_ok(values);\n"
    + "  uno_arc_release(values);\n  return result;\n}\n\n"
    + "UnoVal uno_compiler_fast_hash(UnoVal text) {\n"
    + "  const unsigned char *data = uno_as_bytes(text);\n"
    + "  int64_t len = uno_string_len(text);\n"
    + "  uint64_t h1 = 0xcbf29ce484222325ULL;\n"
    + "  uint64_t h2 = 0x9e3779b97f4a7c15ULL ^ (uint64_t)len;\n"
    + "  for (int64_t i = 0; i < len; i += 1) {\n"
    + "    uint64_t b = (uint64_t)data[i];\n"
    + "    h1 = (h1 ^ b) * 0x100000001b3ULL;\n"
    + "    h2 = ((h2 << 7) | (h2 >> 57)) ^ (b * 0xbf58476d1ce4e5b9ULL);\n"
    + "    h2 *= 0x94d049bb133111ebULL;\n"
    + "  }\n"
    + "  h1 ^= h1 >> 30; h1 *= 0xbf58476d1ce4e5b9ULL; h1 ^= h1 >> 27; h1 *= 0x94d049bb133111ebULL; h1 ^= h1 >> 31;\n"
    + "  h2 ^= h2 >> 30; h2 *= 0xbf58476d1ce4e5b9ULL; h2 ^= h2 >> 27; h2 *= 0x94d049bb133111ebULL; h2 ^= h2 >> 31;\n"
    + "  char hex[33];\n"
    + "  snprintf(hex, sizeof(hex), \"%016llx%016llx\", (unsigned long long)h1, (unsigned long long)h2);\n"
    + "  return uno_v_str(hex, 32);\n}\n\n"
    + "UnoVal uno_compiler_file_stamp(UnoVal path_val) {\n"
    + "  const char *path = uno_as_cstr(path_val);\n"
    + "  struct stat st;\n"
    + "  if (stat(path, &st) != 0) return uno_v_str(\"\", 0);\n"
    + "  char buf[128];\n"
    + "#if defined(__APPLE__)\n"
    + "  int n = snprintf(buf, sizeof(buf), \"%llx:%llx:%llx:%llx:%llx\", (unsigned long long)st.st_dev, (unsigned long long)st.st_ino, (unsigned long long)st.st_size, (unsigned long long)st.st_mtimespec.tv_sec, (unsigned long long)st.st_mtimespec.tv_nsec);\n"
    + "#else\n"
    + "  int n = snprintf(buf, sizeof(buf), \"%llx:%llx:%llx:%llx:%llx\", (unsigned long long)st.st_dev, (unsigned long long)st.st_ino, (unsigned long long)st.st_size, (unsigned long long)st.st_mtim.tv_sec, (unsigned long long)st.st_mtim.tv_nsec);\n"
    + "#endif\n"
    + "  return uno_v_str(buf, n > 0 ? (int64_t)n : 0);\n}\n\n"
    + "UnoVal uno_compiler_ensure_dir(UnoVal path_val) {\n"
    + "  const char *path = uno_as_cstr(path_val);\n"
    + "  size_t len = strlen(path);\n"
    + "  if (len == 0 || len >= 4096) return uno_v_int(1);\n"
    + "  char tmp[4096];\n"
    + "  memcpy(tmp, path, len + 1);\n"
    + "  for (size_t i = 1; i <= len; i += 1) {\n"
    + "    if (tmp[i] == '/' || tmp[i] == '\\0') {\n"
    + "      char saved = tmp[i]; tmp[i] = '\\0';\n"
    + "      if (mkdir(tmp, 0755) != 0 && errno != EEXIST) { tmp[i] = saved; return uno_v_int(errno); }\n"
    + "      tmp[i] = saved;\n"
    + "    }\n"
    + "  }\n"
    + "  return uno_v_int(0);\n}\n\n"
    + "UnoVal uno_compiler_write_file_atomic(UnoVal path_val, UnoVal content_val) {\n"
    + "  const char *path = uno_as_cstr(path_val);\n"
    + "  const unsigned char *data = uno_as_bytes(content_val);\n"
    + "  int64_t len = uno_string_len(content_val);\n"
    + "  size_t plen = strlen(path);\n"
    + "  if (plen == 0 || plen >= 4000) return uno_v_int(EINVAL);\n"
    + "  static _Atomic uint64_t seq = 0;\n"
    + "  uint64_t id = atomic_fetch_add_explicit(&seq, 1, memory_order_relaxed);\n"
    + "  char tmp[4096];\n"
    + "  snprintf(tmp, sizeof(tmp), \"%s.tmp.%ld.%llu\", path, (long)getpid(), (unsigned long long)id);\n"
    + "  int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0644);\n"
    + "  if (fd < 0) return uno_v_int(errno);\n"
    + "  int64_t written = 0;\n"
    + "  while (written < len) {\n"
    + "    ssize_t n = write(fd, data + written, (size_t)(len - written));\n"
    + "    if (n < 0) { if (errno == EINTR) continue; int err = errno; close(fd); unlink(tmp); return uno_v_int(err); }\n"
    + "    written += (int64_t)n;\n"
    + "  }\n"
    + "  if (close(fd) != 0) { int err = errno; unlink(tmp); return uno_v_int(err); }\n"
    + "  if (rename(tmp, path) != 0) { int err = errno; unlink(tmp); return uno_v_int(err); }\n"
    + "  return uno_v_int(0);\n}\n\n"
    + "UnoVal uno_compiler_copy_file_fast(UnoVal src_val, UnoVal dst_val) {\n"
    + "  const char *src = uno_as_cstr(src_val);\n"
    + "  const char *dst = uno_as_cstr(dst_val);\n"
    + "  unlink(dst);\n"
    + "  if (link(src, dst) == 0) return uno_v_int(0);\n"
    + "  int in_fd = open(src, O_RDONLY);\n"
    + "  if (in_fd < 0) return uno_v_int(errno);\n"
    + "  int out_fd = open(dst, O_WRONLY | O_CREAT | O_TRUNC, 0755);\n"
    + "  if (out_fd < 0) { int err = errno; close(in_fd); return uno_v_int(err); }\n"
    + "  unsigned char buf[65536];\n"
    + "  for (;;) {\n"
    + "    ssize_t n = read(in_fd, buf, sizeof(buf));\n"
    + "    if (n == 0) break;\n"
    + "    if (n < 0) { if (errno == EINTR) continue; int err = errno; close(in_fd); close(out_fd); unlink(dst); return uno_v_int(err); }\n"
    + "    ssize_t off = 0;\n"
    + "    while (off < n) {\n"
    + "      ssize_t w = write(out_fd, buf + off, (size_t)(n - off));\n"
    + "      if (w < 0) { if (errno == EINTR) continue; int err = errno; close(in_fd); close(out_fd); unlink(dst); return uno_v_int(err); }\n"
    + "      off += w;\n"
    + "    }\n"
    + "  }\n"
    + "  close(in_fd);\n"
    + "  if (close(out_fd) != 0) { int err = errno; unlink(dst); return uno_v_int(err); }\n"
    + "  return uno_v_int(0);\n}\n\n"
    + "UnoVal uno_compiler_remove_path(UnoVal path_val) {\n"
    + "  const char *path = uno_as_cstr(path_val);\n"
    + "  if (unlink(path) == 0 || errno == ENOENT) return uno_v_int(0);\n"
    + "  return uno_v_int(errno);\n}\n\n"
}

/// Stream the compiler's verified generated IR into independently optimizable
/// units. This parser intentionally recognizes only emitProgram's exact shape:
/// one-line `define` headers and top-level closing braces on their own lines.
function emitLlvmUnitRuntime(seed: Int): String {
  if (seed < 0) {
    return ""
  }
  return "typedef struct UnoLlvmFunctionSpan {\n"
    + "  size_t definition_from;\n  size_t signature_to;\n  size_t definition_to;\n"
    + "  int64_t unit;\n} UnoLlvmFunctionSpan;\n\n"
    + "static size_t uno_llvm_units_find(const unsigned char *source, size_t length, const char *needle, size_t needle_length, size_t from) {\n"
    + "  if (needle_length == 0) return from <= length ? from : SIZE_MAX;\n"
    + "  if (from > length || needle_length > length - from) return SIZE_MAX;\n"
    + "  size_t final = length - needle_length;\n"
    + "  for (size_t at = from; at <= final; at += 1) {\n"
    + "    if (source[at] == (unsigned char)needle[0] && memcmp(source + at, needle, needle_length) == 0) return at;\n"
    + "  }\n  return SIZE_MAX;\n}\n\n"
    + "static int uno_llvm_units_write(FILE *output, const void *bytes, size_t length) {\n"
    + "  return length == 0 || fwrite(bytes, 1, length, output) == length ? 0 : (errno == 0 ? EIO : errno);\n"
    + "}\n\n"
    + "static int uno_llvm_units_write_shared(FILE *output, const unsigned char *source, size_t from, size_t to) {\n"
    + "  static const char needle[] = \"= private \";\n"
    + "  static const char replacement[] = \"= linkonce_odr \";\n"
    + "  size_t cursor = from;\n"
    + "  while (cursor < to) {\n"
    + "    size_t newline = uno_llvm_units_find(source, to, \"\\n\", 1, cursor);\n"
    + "    size_t next = newline == SIZE_MAX ? to : newline + 1;\n"
    + "    size_t found = source[cursor] == '@' ? uno_llvm_units_find(source, next, needle, sizeof(needle) - 1, cursor) : SIZE_MAX;\n"
    + "    int code = 0;\n"
    + "    if (found == SIZE_MAX) {\n"
    + "      code = uno_llvm_units_write(output, source + cursor, next - cursor);\n"
    + "    } else {\n"
    + "      code = uno_llvm_units_write(output, source + cursor, found - cursor);\n"
    + "      if (code == 0) code = uno_llvm_units_write(output, replacement, sizeof(replacement) - 1);\n"
    + "      if (code == 0) code = uno_llvm_units_write(output, source + found + sizeof(needle) - 1, next - found - sizeof(needle) + 1);\n"
    + "    }\n"
    + "    if (code != 0) return code;\n  cursor = next;\n"
    + "  }\n  return 0;\n}\n\n"
    + "static UnoVal uno_llvm_units_error(const char *operation, const char *path, int code) {\n"
    + "  dprintf(STDERR_FILENO, \"uno LLVM partition: %s `%s` failed with code %d\\n\", operation, path, code);\n"
    + "  return uno_v_err(uno_v_int((int64_t)code));\n"
    + "}\n\n"
    + "UnoVal uno_llvm_units_split(UnoVal input_path_value, UnoVal output_directory_value, UnoVal unit_count_value) {\n"
    + "  const char *input_path = uno_as_cstr(input_path_value);\n"
    + "  const char *output_directory = uno_as_cstr(output_directory_value);\n"
    + "  int64_t unit_count = uno_as_int(unit_count_value);\n"
    + "  if (unit_count < 2 || (uint64_t)unit_count > SIZE_MAX / sizeof(size_t)) return uno_llvm_units_error(\"invalid unit count\", input_path, EINVAL);\n"
    + "  FILE *input = fopen(input_path, \"rb\");\n"
    + "  if (input == NULL) return uno_llvm_units_error(\"open input\", input_path, errno);\n"
    + "  if (fseek(input, 0, SEEK_END) != 0) { int code = errno == 0 ? EIO : errno; fclose(input); return uno_llvm_units_error(\"seek input\", input_path, code); }\n"
    + "  long measured = ftell(input);\n"
    + "  if (measured < 0) { int code = errno == 0 ? EIO : errno; fclose(input); return uno_llvm_units_error(\"measure input\", input_path, code); }\n"
    + "  if (fseek(input, 0, SEEK_SET) != 0) { int code = errno == 0 ? EIO : errno; fclose(input); return uno_llvm_units_error(\"rewind input\", input_path, code); }\n"
    + "  size_t source_length = (size_t)measured;\n"
    + "  if (source_length == SIZE_MAX) { fclose(input); return uno_llvm_units_error(\"input size\", input_path, EOVERFLOW); }\n"
    + "  unsigned char *source = (unsigned char *)malloc(source_length + 1);\n"
    + "  if (source == NULL) { fclose(input); return uno_llvm_units_error(\"allocate input\", input_path, ENOMEM); }\n"
    + "  if (fread(source, 1, source_length, input) != source_length) { int code = errno == 0 ? EIO : errno; free(source); fclose(input); return uno_llvm_units_error(\"read input\", input_path, code); }\n"
    + "  if (fclose(input) != 0) { int code = errno == 0 ? EIO : errno; free(source); return uno_llvm_units_error(\"close input\", input_path, code); }\n"
    + "  source[source_length] = 0;\n"
    + "  size_t capacity = 1024;\n  size_t function_count = 0;\n"
    + "  UnoLlvmFunctionSpan *functions = (UnoLlvmFunctionSpan *)malloc(capacity * sizeof(UnoLlvmFunctionSpan));\n"
    + "  if (functions == NULL) { free(source); return uno_llvm_units_error(\"allocate function spans\", input_path, ENOMEM); }\n"
    + "  size_t cursor = 0;\n"
    + "  for (;;) {\n"
    + "    size_t marker = uno_llvm_units_find(source, source_length, \"\\ndefine \", 8, cursor);\n"
    + "    if (marker == SIZE_MAX) break;\n"
    + "    size_t definition_from = marker + 1;\n"
    + "    size_t signature_to = uno_llvm_units_find(source, source_length, \"{\\n\", 2, definition_from + 7);\n"
    + "    size_t close_at = signature_to == SIZE_MAX ? SIZE_MAX : uno_llvm_units_find(source, source_length, \"\\n}\\n\", 3, signature_to + 2);\n"
    + "    if (signature_to == SIZE_MAX || close_at == SIZE_MAX) { free(functions); free(source); return uno_llvm_units_error(\"parse generated function\", input_path, EINVAL); }\n"
    + "    if (function_count == capacity) {\n"
    + "      if (capacity > SIZE_MAX / 2 || capacity * 2 > SIZE_MAX / sizeof(UnoLlvmFunctionSpan)) { free(functions); free(source); return uno_llvm_units_error(\"grow function spans\", input_path, EOVERFLOW); }\n"
    + "      capacity *= 2;\n"
    + "      UnoLlvmFunctionSpan *grown = (UnoLlvmFunctionSpan *)realloc(functions, capacity * sizeof(UnoLlvmFunctionSpan));\n"
    + "      if (grown == NULL) { free(functions); free(source); return uno_llvm_units_error(\"grow function spans\", input_path, ENOMEM); }\n"
    + "      functions = grown;\n    }\n"
    + "    functions[function_count].definition_from = definition_from;\n"
    + "    functions[function_count].signature_to = signature_to;\n"
    + "    functions[function_count].definition_to = close_at + 3;\n"
    + "    functions[function_count].unit = 0;\n"
    + "    function_count += 1;\n  cursor = close_at + 3;\n  }\n"
    + "  if (function_count < (size_t)unit_count) { free(functions); free(source); return uno_llvm_units_error(\"function count below unit count\", input_path, EINVAL); }\n"
    + "  size_t *loads = (size_t *)calloc((size_t)unit_count, sizeof(size_t));\n"
    + "  if (loads == NULL) { free(functions); free(source); return uno_llvm_units_error(\"allocate unit loads\", input_path, ENOMEM); }\n"
    + "  for (size_t index = 0; index < function_count; index += 1) {\n"
    + "    size_t span_len = source_length - functions[index].definition_from;\n"
    + "    if (span_len >= 16 && memcmp(source + functions[index].definition_from, \"define internal \", 16) == 0) {\n"
    + "      functions[index].unit = -1;\n"
    + "      continue;\n    }\n"
    + "    int64_t selected = 0;\n"
    + "    for (int64_t unit = 1; unit < unit_count; unit += 1) if (loads[unit] < loads[selected]) selected = unit;\n"
    + "    functions[index].unit = selected;\n"
    + "    loads[selected] += functions[index].definition_to - functions[index].definition_from;\n  }\n"
    + "  free(loads);\n"
    + "  size_t directory_length = strlen(output_directory);\n"
    + "  if (directory_length > SIZE_MAX - 40) { free(functions); free(source); return uno_llvm_units_error(\"output path size\", output_directory, EOVERFLOW); }\n"
    + "  char *unit_path = (char *)malloc(directory_length + 40);\n"
    + "  if (unit_path == NULL) { free(functions); free(source); return uno_llvm_units_error(\"allocate output path\", output_directory, ENOMEM); }\n"
    + "  for (int64_t unit = 0; unit < unit_count; unit += 1) {\n"
    + "    int printed = snprintf(unit_path, directory_length + 40, \"%s/unit-%lld.ll\", output_directory, (long long)unit);\n"
    + "    if (printed < 0 || (size_t)printed >= directory_length + 40) { free(unit_path); free(functions); free(source); return uno_llvm_units_error(\"format output path\", output_directory, EOVERFLOW); }\n"
    + "    FILE *output = fopen(unit_path, \"wb\");\n"
    + "    if (output == NULL) { int code = errno; UnoVal error = uno_llvm_units_error(\"open output\", unit_path, code); free(unit_path); free(functions); free(source); return error; }\n"
    + "    int code = 0;\n  size_t common_from = 0;\n"
    + "    for (size_t index = 0; index < function_count && code == 0; index += 1) {\n"
    + "      code = uno_llvm_units_write_shared(output, source, common_from, functions[index].definition_from);\n"
    + "      common_from = functions[index].definition_to;\n    }\n"
    + "    if (code == 0) code = uno_llvm_units_write_shared(output, source, common_from, source_length);\n"
    + "    if (code == 0) code = uno_llvm_units_write(output, \"\\n\", 1);\n"
    + "    for (size_t index = 0; index < function_count && code == 0; index += 1) if (functions[index].unit >= 0 && functions[index].unit != unit) {\n"
    + "      code = uno_llvm_units_write(output, \"declare \", 8);\n"
    + "      if (code == 0) code = uno_llvm_units_write(output, source + functions[index].definition_from + 7, functions[index].signature_to - functions[index].definition_from - 7);\n"
    + "      if (code == 0) code = uno_llvm_units_write(output, \"\\n\", 1);\n    }\n"
    + "    if (code == 0) code = uno_llvm_units_write(output, \"\\n\", 1);\n"
    + "    for (size_t index = 0; index < function_count && code == 0; index += 1) if (functions[index].unit == unit || functions[index].unit == -1) {\n"
    + "      code = uno_llvm_units_write(output, source + functions[index].definition_from, functions[index].definition_to - functions[index].definition_from);\n    }\n"
    + "    if (fclose(output) != 0 && code == 0) code = errno == 0 ? EIO : errno;\n"
    + "    if (code != 0) { UnoVal error = uno_llvm_units_error(\"write output\", unit_path, code); free(unit_path); free(functions); free(source); return error; }\n"
    + "  }\n"
    + "  free(unit_path);\n  free(functions);\n  free(source);\n"
    + "  return uno_v_ok(uno_v_int(unit_count));\n}\n\n"
}

function nativeOwnsSource(module: LoadedModule): Pred {
  return match module.webImplementation {
    SourceImplementation => Yes,
    CanonicalRuntime(path: "std/uno/set.mjs") | CanonicalRuntime(path: "std/uno/record.mjs") => Yes,
    CanonicalRuntime(path: _) => No,
    OptimizedWebRuntime(path: _) => Yes,
  }
}

function emitPosixExternModules(
  mods: List<LoadedModule>,
  allMods: List<LoadedModule>,
  acc: String,
): String {
  return match mods {
    [] => acc,
    [loaded, ...rest] => emitPosixExternModules(
      mods: rest,
      allMods: allMods,
      acc: if (nativeOwnsSource(module: loaded) == Yes) {
        produce acc + emitPosixExternModule(
          modulePath: loaded.path,
          module: loaded.module,
          importedTypes: modules.importedExternTypesFor(
            imports: loaded.module.imports,
            fromPath: loaded.path,
            loaded: allMods,
          ),
        )
      } else {
        produce acc
      },
    ),
  }
}

function emitPosixExternModule(
  modulePath: String,
  module: Module,
  importedTypes: List<ImportedExternType>,
): String {
  let moduleTypes = modulePosixExternTypes(decls: module.decls, acc: [])
  return emitPosixExternHeaders(
    decls: module.decls,
    modulePath: modulePath,
    seen: [],
    acc: "",
  ) + emitImportedExternTypeAliases(
    types: importedTypes,
    prefix: manglePath(path: modulePath),
    acc: "",
  ) + emitPosixExternDecls(
    decls: module.decls,
    allDecls: module.decls,
    prefix: manglePath(path: modulePath),
    importedTypes: appendExternTypes(
      left: moduleTypes,
      right: importedExternTypesForAdapters(types: importedTypes),
    ),
    availableFunctionTypes: [],
    acc: "",
  )
}

/// Imported raw types keep one converter implementation in their defining
/// module. Importing modules use explicit generated aliases to that canonical
/// owner instead of re-emitting structurally identical static functions under
/// a new prefix. The module graph is dependency ordered, so the owned converter
/// definition is visible before each alias and its first use.
function emitImportedExternTypeAliases(
  types: List<ImportedExternType>,
  prefix: String,
  acc: String,
): String {
  return match types {
    [] => acc,
    [foreignType, ...rest] => {
      let owner = manglePath(path: foreignType.moduleIdentity)
      let piece = if (owner == prefix) {
        produce ""
      } else {
        produce "#define " + externOpaqueToUnoName(
          prefix: prefix,
          local: foreignType.name,
        ) + " " + externOpaqueToUnoName(
          prefix: owner,
          local: foreignType.name,
        ) + "\n#define " + externOpaqueFromUnoName(
          prefix: prefix,
          local: foreignType.name,
        ) + " " + externOpaqueFromUnoName(
          prefix: owner,
          local: foreignType.name,
        ) + "\n"
      }
      produce emitImportedExternTypeAliases(
        types: rest,
        prefix: prefix,
        acc: acc + piece,
      )
    },
  }
}

/// C declarations selected from sibling extern blocks share one module scope.
/// Emit every selected header before any generated declaration, then retain
/// the complete ExternType metadata (including storage operations) while
/// lowering each block. This mirrors the checker without duplicating a
/// storage declaration or weakening its exact C spelling.
function emitPosixExternHeaders(
  decls: List<Decl>,
  modulePath: String,
  seen: List<String>,
  acc: String,
): String {
  return match decls {
    [] => acc,
    [decl, ...rest] => {
      let path = match decl {
        DExternTarget(path: path, target: ExternPosix, body: _, span: _) =>
          if (isRuntimeImplementationPath(path: path) == Yes) { produce None } else { produce Some(path) },
        _ => None,
      }
      let addition = match path {
        None => "",
        Some(header) => if (nameInList(name: header, xs: seen) == Yes) {
          produce ""
        } else {
          produce externHeaderInclude(path: header, modulePath: modulePath)
        },
      }
      let nextSeen = match path {
        None => seen,
        Some(header) => list.prepend(item: header, onto: seen),
      }
      produce emitPosixExternHeaders(
        decls: rest,
        modulePath: modulePath,
        seen: nextSeen,
        acc: acc + addition,
      )
    },
  }
}

function modulePosixExternTypes(
  decls: List<Decl>,
  acc: List<ExternType>,
): List<ExternType> {
  return match decls {
    [] => acc,
    [decl, ...rest] => modulePosixExternTypes(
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
        ) => appendExternTypes(left: acc, right: types),
        _ => acc,
      },
    ),
  }
}

function importedExternTypesForAdapters(
  types: List<ImportedExternType>,
): List<ExternType> {
  return match types {
    [] => [],
    [foreignType, ...rest] => list.prepend(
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
      onto: importedExternTypesForAdapters(types: rest),
    ),
  }
}

function emitPosixExternDecls(
  decls: List<Decl>,
  allDecls: List<Decl>,
  prefix: String,
  importedTypes: List<ExternType>,
  availableFunctionTypes: List<ExternFunctionType>,
  acc: String,
): String {
  return match decls {
    [] => acc,
    [decl, ...rest] => {
      let availableTypes = match decl {
        DExternTarget(
          path: _,
          target: ExternPosix,
          body: ExternDeclarations(
            types: localTypes,
            functionTypes: _,
            constants: _,
            callbacks: _,
            functions: _,
          ),
          span: _,
        ) => appendExternTypes(left: importedTypes, right: localTypes),
        _ => importedTypes,
      }
      let functionTypes = match decl {
        DExternTarget(
          path: _,
          target: ExternPosix,
          body: ExternDeclarations(
            types: _,
            functionTypes: localFunctionTypes,
            constants: _,
            callbacks: _,
            functions: _,
          ),
          span: _,
        ) => appendExternFunctionTypes(
          left: availableFunctionTypes,
          right: localFunctionTypes,
        ),
        _ => availableFunctionTypes,
      }
      let addition = match decl {
        DExternTarget(
          path: path,
          target: target,
          body: body,
          span: _,
        ) => match target {
          ExternWeb => "",
          ExternPosix => match body {
            ExternImplementations(implementations) => if (path == "rt:uno/dict") {
              produce emitDictKernelRuntime(prefix: prefix)
            } else if (path == "rt:uno/json_value") {
              produce emitJsonValueKernelRuntime(prefix: prefix)
            } else if (isRuntimeImplementationPath(path: path) == Yes) {
              produce ""
            } else {
              produce emitPosixExternBlock(
                implementations: implementations,
                allDecls: allDecls,
                prefix: prefix,
              )
            },
            ExternDeclarations(
              types: localTypes,
              functionTypes: localFunctionTypes,
              constants: constants,
              callbacks: callbacks,
              functions: functions,
            ) =>
              emitPosixExternDeclarationBlock(
                types: localTypes,
                allTypes: availableTypes,
                functionTypes: localFunctionTypes,
                allFunctionTypes: functionTypes,
                constants: constants,
                callbacks: callbacks,
                functions: functions,
                allDecls: allDecls,
                prefix: prefix,
              ),
          },
        },
        _ => "",
      }
      produce emitPosixExternDecls(
        decls: rest,
        allDecls: allDecls,
        prefix: prefix,
        importedTypes: availableTypes,
        availableFunctionTypes: functionTypes,
        acc: acc + addition,
      )
    },
  }
}

function appendExternFunctionTypes(
  left: List<ExternFunctionType>,
  right: List<ExternFunctionType>,
): List<ExternFunctionType> {
  return match left {
    [] => right,
    [item, ...rest] => list.prepend(
      item: item,
      onto: appendExternFunctionTypes(left: rest, right: right),
    ),
  }
}

function appendExternTypes(
  left: List<ExternType>,
  right: List<ExternType>,
): List<ExternType> {
  return match left {
    [] => right,
    [item, ...rest] => list.prepend(
      item: item,
      onto: appendExternTypes(left: rest, right: right),
    ),
  }
}

function emitPosixExternDeclarationBlock(
  types: List<ExternType>,
  allTypes: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  allFunctionTypes: List<ExternFunctionType>,
  constants: List<ExternConstant>,
  callbacks: List<ExternCallback>,
  functions: List<ExternCFunction>,
  allDecls: List<Decl>,
  prefix: String,
): String {
  return emitPosixExternLayouts(layoutTypes: types, allTypes: allTypes, acc: "")
    + emitPosixExternTypes(types: types, allTypes: allTypes, prefix: prefix, acc: "")
    + emitPosixExternFunctionTypes(
      functionTypes: functionTypes,
      allFunctionTypes: allFunctionTypes,
      types: allTypes,
      prefix: prefix,
      acc: "",
    )
    + emitPosixExternConstants(constants: constants, types: allTypes, prefix: prefix, acc: "")
    + emitPosixExternCallbacks(
      callbacks: callbacks,
      functionTypes: allFunctionTypes,
      types: allTypes,
      prefix: prefix,
      acc: "",
    )
    + emitPosixDirectExternFunctions(
      functions: functions,
      types: allTypes,
      functionTypes: allFunctionTypes,
      allDecls: allDecls,
      prefix: prefix,
      acc: "",
    ) + "\n"
}

function emitPosixExternLayouts(
  layoutTypes: List<ExternType>,
  allTypes: List<ExternType>,
  acc: String,
): String {
  return match layoutTypes {
    [] => acc,
    [foreignType, ...rest] => {
      let piece = match foreignType.layout {
        None => "",
        Some(fields) => foreignType.foreign + " {\n"
          + emitPosixExternLayoutFields(fields: fields, allTypes: allTypes, acc: "")
          + "};\n",
      }
      produce emitPosixExternLayouts(
        layoutTypes: rest,
        allTypes: allTypes,
        acc: acc + piece,
      )
    },
  }
}

function emitPosixExternLayoutFields(
  fields: List<ExternLayoutField>,
  allTypes: List<ExternType>,
  acc: String,
): String {
  return match fields {
    [] => acc,
    [field, ...rest] => emitPosixExternLayoutFields(
      fields: rest,
      allTypes: allTypes,
      acc: acc + "  " + externCType(ty: field.ty, types: allTypes)
        + " " + field.foreign + ";\n",
    ),
  }
}

function emitPosixExternBlock(
  implementations: List<ExternImpl>,
  allDecls: List<Decl>,
  prefix: String,
): String {
  return emitPosixExternFunctions(
    implementations: implementations,
    allDecls: allDecls,
    prefix: prefix,
    acc: "",
  )
}

function externHeaderInclude(path: String, modulePath: String): String {
  if (path == "rt:posix/host") {
    return ""
  }
  if (util.startsWith(s: path, prefix: "<") == Yes) {
    return "#include " + path + "\n"
  }
  let resolved = if (util.startsWith(s: path, prefix: "./") == Yes) {
    produce modules.dirOf(path: modulePath) + "/"
      + string.slice(of: path, from: 2, to: string.length(of: path))
  } else {
    produce path
  }
  return "#include \"" + util.escapeLiteral(s: resolved) + "\"\n"
}

function externTypeForLocal(types: List<ExternType>, local: String): String {
  return match types {
    [] => "",
    [foreignType, ...rest] => if (foreignType.local == local) {
      produce foreignType.foreign
    } else {
      produce externTypeForLocal(types: rest, local: local)
    },
  }
}

function externStorageTypeNamed(types: List<ExternType>, local: String): Pred {
  return match types {
    [] => No,
    [foreignType, ...rest] => if (foreignType.local == local) {
      produce if (foreignType.storage) { produce Yes } else { produce No }
    } else {
      produce externStorageTypeNamed(types: rest, local: local)
    },
  }
}

function storageHasSlotSelector(operations: List<ExternStorageOperation>): Pred {
  return match operations {
    [] => No,
    [operation, ...rest] => match operation {
      ExternStorageGet(selector: ExternStorageSlot(_), signature: _, parameters: _) => Yes,
      ExternStorageSet(selector: ExternStorageSlot(_), signature: _, parameters: _) => Yes,
      ExternStorageTake(selector: ExternStorageSlot(_), signature: _, parameters: _) => Yes,
      ExternStorageAddress(signature: _, parameters: _) => storageHasSlotSelector(operations: rest),
      ExternViewOffset(signature: _) => storageHasSlotSelector(operations: rest),
      ExternViewInterpret(signature: _) => storageHasSlotSelector(operations: rest),
      _ => storageHasSlotSelector(operations: rest),
    },
  }
}

function storageHasTakeOperation(operations: List<ExternStorageOperation>): Pred {
  return match operations {
    [] => No,
    [operation, ...rest] => match operation {
      ExternStorageTake(selector: _, signature: _, parameters: _) => Yes,
      ExternStorageAddress(signature: _, parameters: _) => storageHasTakeOperation(operations: rest),
      ExternViewOffset(signature: _) => storageHasTakeOperation(operations: rest),
      ExternViewInterpret(signature: _) => storageHasTakeOperation(operations: rest),
      _ => storageHasTakeOperation(operations: rest),
    },
  }
}

function externStorageArrayTypeNamed(types: List<ExternType>, local: String): Pred {
  return match types {
    [] => No,
    [foreignType, ...rest] => if (foreignType.local == local && foreignType.storage) {
      // Only fixed C array objects undergo one array-to-pointer decay.
      // Dynamic `storage "T" array` owns a separately sized sequence of T
      // elements, so its borrowed ABI is T* and must pass the payload pointer
      // directly. Dereferencing that pointer would pass element zero (the
      // exact argv/EFAULT failure this distinction prevents).
      produce if (!foreignType.dynamic && (
        storageHasSlotSelector(operations: foreignType.operations) == Yes
        || string.contains(of: foreignType.foreign, substring: "[")
      )) {
        produce Yes
      } else {
        produce No
      }
    } else {
      produce externStorageArrayTypeNamed(types: rest, local: local)
    },
  }
}

function typeExprName(ty: TypeExpr): String {
  return match ty {
    TENamed(name: name, args: _, linear: _) => name,
    _ => "",
  }
}

function externOpaqueToUnoName(prefix: String, local: String): String {
  return prefix + "_host_type_" + rsIdent(name: local) + "_to_uno"
}

function externOpaqueFromUnoName(prefix: String, local: String): String {
  return prefix + "_host_type_" + rsIdent(name: local) + "_from_uno"
}

function emitPosixExternTypes(
  types: List<ExternType>,
  allTypes: List<ExternType>,
  prefix: String,
  acc: String,
): String {
  let scalars = emitPosixExternTypePass(
    types: types,
    allTypes: allTypes,
    prefix: prefix,
    storagePass: No,
    acc: acc,
  )
  return emitPosixExternTypePass(
    types: types,
    allTypes: allTypes,
    prefix: prefix,
    storagePass: Yes,
    acc: scalars,
  )
}

/// Raw scalar converters must precede every storage/view operation because a
/// sibling storage declaration may select those raw types in its fields and
/// slots. The second pass emits owned/non-owning storage only after every
/// exact converter is visible to C; header order remains independent above.
function emitPosixExternTypePass(
  types: List<ExternType>,
  allTypes: List<ExternType>,
  prefix: String,
  storagePass: Pred,
  acc: String,
): String {
  return match types {
    [] => acc,
    [foreignType, ...rest] => {
      let cType = foreignType.foreign
      let toUno = externOpaqueToUnoName(prefix: prefix, local: foreignType.local)
      let fromUno = externOpaqueFromUnoName(prefix: prefix, local: foreignType.local)
      let guard = "UNO_EXTERN_TYPE_" + rsIdent(name: prefix) + "_"
        + rsIdent(name: foreignType.local)
      let carrierAssertion = match foreignType.carrier {
        None => "",
        Some(_) => "_Static_assert(__builtin_classify_type((" + cType + ")0) == 1, "
          + "\"transparent external scalar `" + foreignType.local
          + "` must be an integral C type\");\n",
      }
      let opaqueClassification = match foreignType.carrier {
        None => "_Static_assert(__builtin_classify_type((" + cType + ")0) == 1 || "
          + "__builtin_classify_type((" + cType + ")0) == 5 || "
          + "__builtin_classify_type((" + cType + ")0) == 8, "
          + "\"opaque C type `" + foreignType.local
          + "` must be an integer, enum, pointer, or floating scalar\");\n",
        Some(_) => "_Static_assert(__builtin_classify_type((" + cType + ")0) == 1 || "
          + "__builtin_classify_type((" + cType + ")0) == 5, "
          + "\"opaque C type `" + foreignType.local
          + "` must be an integer, enum, or pointer typedef\");\n",
      }
      let toBody = match foreignType.carrier {
        Some(_) => "  return uno_v_int((int64_t)(uint64_t)(uintptr_t)value);\n",
        None => "  if (__builtin_classify_type((" + cType + ")0) == 8) {\n"
          + "    uint64_t uno_bits = 0;\n"
          + "    memcpy(&uno_bits, &value, sizeof value);\n"
          + "    return uno_v_int((int64_t)uno_bits);\n"
          + "  }\n"
          + "  return uno_v_int((int64_t)(uint64_t)(uintptr_t)value);\n",
      }
      let fromBody = match foreignType.carrier {
        Some(_) => "  return (" + cType + ")(uintptr_t)(uint64_t)uno_as_int(value);\n",
        None => "  if (__builtin_classify_type((" + cType + ")0) == 8) {\n"
          + "    uint64_t uno_bits = (uint64_t)uno_as_int(value);\n"
          + "    " + cType + " uno_result;\n"
          + "    memcpy(&uno_result, &uno_bits, sizeof uno_result);\n"
          + "    return uno_result;\n"
          + "  }\n"
          + "  return (" + cType + ")(uintptr_t)(uint64_t)uno_as_int(value);\n",
      }
      let ordinary = "#ifndef " + guard + "\n#define " + guard + " 1\n"
        + "_Static_assert(sizeof(" + cType + ") <= sizeof(uint64_t), "
        + "\"opaque C type `" + foreignType.local + "` exceeds Uno host-word storage\");\n"
        + opaqueClassification
        + carrierAssertion
        + "static __attribute__((unused)) UnoVal " + toUno + "(" + cType + " value) {\n"
        + toBody + "}\n"
        + "static __attribute__((unused)) " + cType + " " + fromUno + "(UnoVal value) {\n"
        + fromBody + "}\n"
        + emitPosixOpaqueOperations(
          operations: foreignType.operations,
          foreignType: foreignType,
          prefix: prefix,
          acc: "",
        )
        + "#endif\n"
      let isStorage = foreignType.storage || foreignType.view
      let emitted = if (storagePass == Yes) {
        produce if (foreignType.storage) {
          produce emitPosixStorageType(
            foreignType: foreignType,
            types: allTypes,
            prefix: prefix,
            guard: guard,
          )
        } else if (foreignType.view) {
          produce emitPosixViewType(
            foreignType: foreignType,
            types: allTypes,
            prefix: prefix,
            guard: guard,
          )
        } else {
          produce ""
        }
      } else {
        produce if (isStorage) { produce "" } else { produce ordinary }
      }
      produce emitPosixExternTypePass(
        types: rest,
        allTypes: allTypes,
        prefix: prefix,
        storagePass: storagePass,
        acc: acc + emitted,
      )
    },
  }
}

function emitPosixOpaqueOperations(
  operations: List<ExternStorageOperation>,
  foreignType: ExternType,
  prefix: String,
  acc: String,
): String {
  return match operations {
    [] => acc,
    [operation, ...rest] => {
      let emitted = match operation {
        ExternStorageNull(signature: signature, parameters: _) => {
          let local = externLocalName(signature: signature)
          let host = posixHostAdapterSymbol(prefix: prefix, local: local)
          let params = externWrapperParams(params: signature.params, i: 0, acc: "")
          let fromUno = externOpaqueFromUnoName(
            prefix: prefix,
            local: foreignType.local,
          )
          produce "_Static_assert(__builtin_classify_type((" + foreignType.foreign
            + ")0) == 5, \"`null` observation requires a C pointer type\");\n"
            + "UnoVal " + host + "(" + params + ") {\n"
            + "  return uno_v_bool(" + fromUno + "(arg0) == NULL);\n}\n"
        },
        _ => "#error \"invalid operation on linear opaque external type\"\n",
      }
      produce emitPosixOpaqueOperations(
        operations: rest,
        foreignType: foreignType,
        prefix: prefix,
        acc: acc + emitted,
      )
    },
  }
}

function functionPointerCName(prefix: String, local: String): String {
  return rsIdent(name: prefix + "_function_type_" + local)
}

function externFunctionTypeNamed(
  functionTypes: List<ExternFunctionType>,
  local: String,
): Option<ExternFunctionType> {
  return match functionTypes {
    [] => None,
    [functionType, ...rest] => if (functionType.local == local) {
      produce Some(functionType)
    } else {
      produce externFunctionTypeNamed(functionTypes: rest, local: local)
    },
  }
}

function externAnyCType(
  ty: TypeExpr,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  prefix: String,
): String {
  return match ty {
    TENamed(name: name, args: [], linear: _) => match externFunctionTypeNamed(
      functionTypes: functionTypes,
      local: name,
    ) {
      Some(_) => functionPointerCName(prefix: prefix, local: name),
      None => externCType(ty: ty, types: types),
    },
    _ => externCType(ty: ty, types: types),
  }
}

function emitPosixExternFunctionTypes(
  functionTypes: List<ExternFunctionType>,
  allFunctionTypes: List<ExternFunctionType>,
  types: List<ExternType>,
  prefix: String,
  acc: String,
): String {
  return match functionTypes {
    [] => acc,
    [functionType, ...rest] => {
      let alias = functionPointerCName(prefix: prefix, local: functionType.local)
      let guard = "UNO_EXTERN_FUNCTION_TYPE_" + rsIdent(name: prefix) + "_"
        + rsIdent(name: functionType.local)
      let converters = "#ifndef " + guard + "\n#define " + guard + " 1\n"
        + "typedef __typeof__((" + functionType.foreign + ")0) " + alias + ";\n"
        + "_Static_assert(__builtin_classify_type((" + alias + ")0) == 5, "
        + "\"external function type must be a C pointer\");\n"
        + "_Static_assert(sizeof(" + alias + ") == sizeof(uintptr_t), "
        + "\"external function pointer does not exactly fit Uno host-word storage\");\n"
        + "static __attribute__((unused)) UnoVal " + alias + "_to_uno(" + alias
        + " value) { uintptr_t bits = 0; memcpy(&bits, &value, sizeof value); "
        + "return uno_v_int((int64_t)(uint64_t)bits); }\n"
        + "static __attribute__((unused)) " + alias + " " + alias
        + "_from_uno(UnoVal value) { uintptr_t bits = (uintptr_t)(uint64_t)"
        + "uno_as_int(value); " + alias + " result; memcpy(&result, &bits, "
        + "sizeof result); return result; }\n"
        + emitPosixExternFunctionOperations(
          operations: functionType.operations,
          functionTypes: allFunctionTypes,
          types: types,
          prefix: prefix,
          alias: alias,
          acc: "",
        ) + "#endif\n"
      produce emitPosixExternFunctionTypes(
        functionTypes: rest,
        allFunctionTypes: allFunctionTypes,
        types: types,
        prefix: prefix,
        acc: acc + converters,
      )
    },
  }
}

function externFunctionOperationSignatureForEmit(
  operation: ExternFunctionOperation,
): ExternFn {
  return match operation {
    ExternFunctionSymbol(signature: signature, parameters: _) => signature,
    ExternFunctionCall(signature: signature, parameters: _) => signature,
    ExternFunctionEnd(signature: signature) => signature,
  }
}

function externFunctionOperationMappingsForEmit(
  operation: ExternFunctionOperation,
): List<ExternCParameter> {
  return match operation {
    ExternFunctionSymbol(signature: _, parameters: parameters) => parameters,
    ExternFunctionCall(signature: _, parameters: parameters) => parameters,
    ExternFunctionEnd(signature: _) => [],
  }
}

function dropFirstParam(params: List<Param>): List<Param> {
  return match params { [] => [], [_, ...rest] => rest }
}

function emitPosixExternFunctionOperations(
  operations: List<ExternFunctionOperation>,
  functionTypes: List<ExternFunctionType>,
  types: List<ExternType>,
  prefix: String,
  alias: String,
  acc: String,
): String {
  return match operations {
    [] => acc,
    [operation, ...rest] => emitPosixExternFunctionOperations(
      operations: rest,
      functionTypes: functionTypes,
      types: types,
      prefix: prefix,
      alias: alias,
      acc: acc + emitPosixExternFunctionOperation(
        operation: operation,
        functionTypes: functionTypes,
        types: types,
        prefix: prefix,
        alias: alias,
      ),
    ),
  }
}

function emitPosixExternFunctionOperation(
  operation: ExternFunctionOperation,
  functionTypes: List<ExternFunctionType>,
  types: List<ExternType>,
  prefix: String,
  alias: String,
): String {
  let signature = externFunctionOperationSignatureForEmit(operation: operation)
  let mappings = externFunctionOperationMappingsForEmit(operation: operation)
  let local = externLocalName(signature: signature)
  let host = posixHostAdapterSymbol(prefix: prefix, local: local)
  let wrapper = externWrapperParams(params: signature.params, i: 0, acc: "")
  let header = "UnoVal " + host + "(" + wrapper + ") {\n"
  return match operation {
    ExternFunctionSymbol(signature: _, parameters: _) => match signature.params {
      [] => "#error \"function symbol operation requires a raw value\"\n",
      [raw, ..._] => {
        let rawName = typeExprName(ty: raw.ty)
        produce "_Static_assert(sizeof(" + alias + ") == sizeof(void *), "
          + "\"dlsym result and function pointer sizes differ\");\n"
          + header + "  void *raw = (void *)"
          + externOpaqueFromUnoName(prefix: prefix, local: rawName) + "(arg0);\n"
          + "  " + alias + " typed; memcpy(&typed, &raw, sizeof typed);\n"
          + "  return " + alias + "_to_uno(typed);\n}\n"
      },
    },
    ExternFunctionEnd(signature: _) => header + "  (void)arg0;\n"
      + "  return uno_v_unit();\n}\n",
    ExternFunctionCall(signature: _, parameters: _) => {
      let actualParams = dropFirstParam(params: signature.params)
      let cReturn = externAnyCType(
        ty: signature.ret,
        types: types,
        functionTypes: functionTypes,
        prefix: prefix,
      )
      let callArgs = externFunctionCallArgs(
        params: actualParams,
        mappings: mappings,
        types: types,
        functionTypes: functionTypes,
        prefix: prefix,
        index: 1,
        acc: "",
      )
      let call = "typed(" + callArgs + ")"
      // The imported alias itself is the exact header-selected function type.
      // Invoke that alias directly so Clang checks fixed parameters and applies
      // the declared variadic ABI where present. Assert the resulting host type
      // without manufacturing a non-variadic prototype for calls such as
      // curl_easy_setopt.
      let assertion = "  _Static_assert(__builtin_types_compatible_p(__typeof__("
        + call + "), " + cReturn + "), "
        + "\"function-pointer call return does not match Uno extern type\");\n"
      let body = if (cReturn == "void") {
        produce "  " + call + ";\n  return uno_v_unit();\n"
      } else {
        produce "  " + cReturn + " result = " + call + ";\n  return "
          + externCResultToUno(
            expression: "result",
            ty: signature.ret,
            types: types,
            prefix: prefix,
          ) + ";\n"
      }
      produce header + "  " + alias + " typed = " + alias + "_from_uno(arg0);\n"
        + assertion + body + "}\n"
    },
  }
}

function externFunctionCallArgs(
  params: List<Param>,
  mappings: List<ExternCParameter>,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  prefix: String,
  index: Int,
  acc: String,
): String {
  return match params {
    [] => acc,
    [param, ...rest] => {
      let position = util.intToString(n: index)
      let scalar = match param.ty {
        TENamed(name: name, args: [], linear: _) => match externFunctionTypeNamed(
          functionTypes: functionTypes,
          local: name,
        ) {
          Some(_) => functionPointerCName(prefix: prefix, local: name)
            + "_from_uno(arg" + position + ")",
          None => if (name == "Int") {
            produce "uno_as_int(arg" + position + ")"
          } else if (name == "Bool") {
            produce "uno_as_bool(arg" + position + ")"
          } else if (name == "Float") {
            produce "uno_as_float(arg" + position + ")"
          } else {
            produce externOpaqueFromUnoName(prefix: prefix, local: name)
              + "(arg" + position + ")"
          },
        },
        _ => "",
      }
      let value = match externCParamPassing(mappings: mappings, name: param.name) {
        ExternCBorrowedCString => "uno_as_cstr(arg" + position + ")",
        ExternCBorrowedBytes => "(const void *)uno_as_bytes(arg" + position
          + "), (size_t)uno_string_len(arg" + position + ")",
        ExternCBorrowedOpaque => match param.ty {
          TENamed(name: "String", args: [], linear: _) => "(const char *)" + storagePointerExpression(
            argument: "arg" + position,
          ),
          TENamed(name: "Bytes", args: [], linear: _) => "(const void *)" + storagePointerExpression(
            argument: "arg" + position,
          ),
          TENamed(name: name, args: [], linear: _) => if (
            externStorageTypeNamed(types: types, local: name) == Yes
          ) {
            let storageAlias = storageCName(prefix: prefix, local: name)
            let pointer = storagePointerExpression(argument: "arg" + position)
            produce if (externStorageArrayTypeNamed(types: types, local: name) == Yes) {
              produce "*(" + storageAlias + " *)" + pointer
            } else {
              produce "(" + storageAlias + " *)" + pointer
            }
          } else {
            produce scalar
          },
          _ => scalar,
        },
        _ => scalar,
      }
      produce externFunctionCallArgs(
        params: rest,
        mappings: mappings,
        types: types,
        functionTypes: functionTypes,
        prefix: prefix,
        index: match index + 1 { Ok(value) => value, Err(_) => index },
        acc: acc + (if (acc == "") { produce "" } else { produce ", " }) + value,
      )
    },
  }
}

function externFunctionParamTypes(
  params: List<Param>,
  mappings: List<ExternCParameter>,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  prefix: String,
  acc: String,
): String {
  return match params {
    [] => if (acc == "") { produce "void" } else { produce acc },
    [param, ...rest] => {
      let cType = match externCParamPassing(mappings: mappings, name: param.name) {
        ExternCBorrowedCString => "const char *",
        ExternCBorrowedBytes => "const void *, size_t",
        ExternCBorrowedOpaque => match param.ty {
          TENamed(name: "String", args: [], linear: _) => "const char *",
          TENamed(name: "Bytes", args: [], linear: _) => "const void *",
          TENamed(name: name, args: [], linear: _) => if (
            externStorageTypeNamed(types: types, local: name) == Yes
          ) {
            produce storageCName(prefix: prefix, local: name) + if (
              externStorageArrayTypeNamed(types: types, local: name) == Yes
            ) { produce "" } else { produce " *" }
          } else {
            produce externAnyCType(
              ty: param.ty,
              types: types,
              functionTypes: functionTypes,
              prefix: prefix,
            )
          },
          _ => "",
        },
        _ => externAnyCType(
          ty: param.ty,
          types: types,
          functionTypes: functionTypes,
          prefix: prefix,
        ),
      }
      if (cType == "" || cType == "void") {
        produce ""
      } else {
        produce externFunctionParamTypes(
          params: rest,
          mappings: mappings,
          types: types,
          functionTypes: functionTypes,
          prefix: prefix,
          acc: acc + (if (acc == "") { produce "" } else { produce ", " }) + cType,
        )
      }
    },
  }
}

function externFunctionSingleCallForEmit(
  operations: List<ExternFunctionOperation>,
): Option<ExternFn> {
  return match operations {
    [] => None,
    [operation, ...rest] => match operation {
      ExternFunctionCall(signature: signature, parameters: _) => Some(signature),
      _ => externFunctionSingleCallForEmit(operations: rest),
    },
  }
}

function emitPosixExternCallbacks(
  callbacks: List<ExternCallback>,
  functionTypes: List<ExternFunctionType>,
  types: List<ExternType>,
  prefix: String,
  acc: String,
): String {
  return match callbacks {
    [] => acc,
    [callback, ...rest] => {
      let emitted = match externFunctionTypeNamed(
        functionTypes: functionTypes,
        local: callback.functionType,
      ) {
        None => "#error \"unknown checked callback function type\"\n",
        Some(functionType) => match externFunctionSingleCallForEmit(
          operations: functionType.operations,
        ) {
          None => "#error \"checked callback type has no call operation\"\n",
          Some(call) => emitPosixExternCallback(
            callback: callback,
            call: call,
            functionTypes: functionTypes,
            types: types,
            prefix: prefix,
          ),
        },
      }
      produce emitPosixExternCallbacks(
        callbacks: rest,
        functionTypes: functionTypes,
        types: types,
        prefix: prefix,
        acc: acc + emitted,
      )
    },
  }
}

function emitPosixExternCallback(
  callback: ExternCallback,
  call: ExternFn,
  functionTypes: List<ExternFunctionType>,
  types: List<ExternType>,
  prefix: String,
): String {
  let params = dropFirstParam(params: call.params)
  let alias = functionPointerCName(prefix: prefix, local: callback.functionType)
  let trampoline = rsIdent(name: prefix + "_callback_" + callback.local)
  let handler = prefix + "_" + rsIdent(name: callback.implementation)
  let cReturn = externAnyCType(
    ty: call.ret,
    types: types,
    functionTypes: functionTypes,
    prefix: prefix,
  )
  let cParams = externCallbackCParams(
    params: params,
    types: types,
    functionTypes: functionTypes,
    prefix: prefix,
    index: 0,
    acc: "",
  )
  let unoParams = externWrapperParams(params: params, i: 0, acc: "")
  let unoArgs = externCallbackUnoArgs(
    params: params,
    types: types,
    functionTypes: functionTypes,
    prefix: prefix,
    index: 0,
    acc: "",
  )
  let invoked = handler + "(" + unoArgs + ")"
  let body = if (cReturn == "void") {
    produce "  (void)" + invoked + ";\n  return;\n"
  } else {
    produce "  UnoVal uno_result = " + invoked + ";\n  return "
      + externUnoValueToHost(
        ty: call.ret,
        expression: "uno_result",
        functionTypes: functionTypes,
        prefix: prefix,
      ) + ";\n"
  }
  let getter = prefix + "_host_get_" + rsIdent(name: callback.local)
  return "extern UnoVal " + handler + "(" + unoParams + ");\n"
    + "static " + cReturn + " " + trampoline + "(" + cParams + ") {\n"
    + body + "}\n"
    + "_Static_assert(__builtin_types_compatible_p(" + alias
    + ", __typeof__(&" + trampoline + ")), "
    + "\"callback implementation does not match imported C function type\");\n"
    + "UnoVal " + getter + "(void) { return " + alias + "_to_uno(&"
    + trampoline + "); }\n"
}

function externCallbackCParams(
  params: List<Param>,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  prefix: String,
  index: Int,
  acc: String,
): String {
  return match params {
    [] => if (acc == "") { produce "void" } else { produce acc },
    [param, ...rest] => externCallbackCParams(
      params: rest,
      types: types,
      functionTypes: functionTypes,
      prefix: prefix,
      index: match index + 1 { Ok(value) => value, Err(_) => index },
      acc: acc + (if (acc == "") { produce "" } else { produce ", " })
        + externAnyCType(
          ty: param.ty,
          types: types,
          functionTypes: functionTypes,
          prefix: prefix,
        ) + " host_arg" + util.intToString(n: index),
    ),
  }
}

function externCallbackUnoArgs(
  params: List<Param>,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  prefix: String,
  index: Int,
  acc: String,
): String {
  return match params {
    [] => acc,
    [param, ...rest] => {
      let converted = externHostValueToUno(
        ty: param.ty,
        expression: "host_arg" + util.intToString(n: index),
        types: types,
        functionTypes: functionTypes,
        prefix: prefix,
      )
      produce externCallbackUnoArgs(
        params: rest,
        types: types,
        functionTypes: functionTypes,
        prefix: prefix,
        index: match index + 1 { Ok(value) => value, Err(_) => index },
        acc: acc + (if (acc == "") { produce "" } else { produce ", " }) + converted,
      )
    },
  }
}

function externHostValueToUno(
  ty: TypeExpr,
  expression: String,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  prefix: String,
): String {
  return match ty {
    TENamed(name: name, args: [], linear: _) => match externFunctionTypeNamed(
      functionTypes: functionTypes,
      local: name,
    ) {
      Some(_) => functionPointerCName(prefix: prefix, local: name)
        + "_to_uno(" + expression + ")",
      None => externCResultToUno(
        expression: expression,
        ty: ty,
        types: types,
        prefix: prefix,
      ),
    },
    _ => externCResultToUno(expression: expression, ty: ty, types: types, prefix: prefix),
  }
}

function externUnoValueToHost(
  ty: TypeExpr,
  expression: String,
  functionTypes: List<ExternFunctionType>,
  prefix: String,
): String {
  return match ty {
    TENamed(name: name, args: [], linear: _) => match externFunctionTypeNamed(
      functionTypes: functionTypes,
      local: name,
    ) {
      Some(_) => functionPointerCName(prefix: prefix, local: name)
        + "_from_uno(" + expression + ")",
      None => if (name == "Int") {
        produce "uno_as_int(" + expression + ")"
      } else if (name == "Bool") {
        produce "uno_as_bool(" + expression + ")"
      } else if (name == "Float") {
        produce "uno_as_float(" + expression + ")"
      } else {
        produce externOpaqueFromUnoName(prefix: prefix, local: name)
          + "(" + expression + ")"
      },
    },
    _ => "0",
  }
}

function emitPosixViewType(
  foreignType: ExternType,
  types: List<ExternType>,
  prefix: String,
  guard: String,
): String {
  let cType = foreignType.foreign
  let toUno = externOpaqueToUnoName(prefix: prefix, local: foreignType.local)
  let fromUno = externOpaqueFromUnoName(prefix: prefix, local: foreignType.local)
  return "#ifndef " + guard + "\n#define " + guard + " 1\n"
    + "_Static_assert(sizeof(" + cType + ") <= sizeof(uint64_t), "
    + "\"external view exceeds Uno host-word storage\");\n"
    + "static __attribute__((unused)) UnoVal " + toUno + "(" + cType + " value) {\n"
    + "  return uno_v_int((int64_t)(uint64_t)(uintptr_t)value);\n}\n"
    + "static __attribute__((unused)) " + cType + " " + fromUno + "(UnoVal value) {\n"
    + "  return (" + cType + ")(uintptr_t)(uint64_t)uno_as_int(value);\n}\n"
    + emitPosixViewOperations(
      operations: foreignType.operations,
      foreignType: foreignType,
      types: types,
      prefix: prefix,
      acc: "",
    ) + "#endif\n"
}

function emitPosixViewOperations(
  operations: List<ExternStorageOperation>,
  foreignType: ExternType,
  types: List<ExternType>,
  prefix: String,
  acc: String,
): String {
  return match operations {
    [] => acc,
    [operation, ...rest] => {
      let emitted = match operation {
        ExternStorageGet(selector: selector, signature: signature, parameters: _) => {
          let local = externLocalName(signature: signature)
          let host = posixHostAdapterSymbol(prefix: prefix, local: local)
          let params = externWrapperParams(params: signature.params, i: 0, acc: "")
          let view = externOpaqueFromUnoName(prefix: prefix, local: foreignType.local)
            + "(arg0)"
          let expected = externCType(ty: signature.ret, types: types)
          let selected = viewSelectedExpression(
            selector: selector,
            view: "uno_view",
            index: "uno_index",
          )
          let index = match selector {
            ExternStorageIndex | ExternStorageIndexedField(_) =>
              "  int64_t uno_index = uno_as_int(arg1);\n"
              + "  if (uno_view == NULL || uno_index < 0 || "
              + "(uint64_t)uno_index > (UINTPTR_MAX - (uintptr_t)uno_view) / sizeof(*uno_view)) "
              + "uno_panic(\"external view index overflow\");\n",
            _ => "",
          }
          produce viewSelectionAssertion(
            selector: selector,
            foreign: foreignType.foreign,
            expected: expected,
          )
            + "UnoVal " + host + "(" + params + ") {\n"
            + "  " + foreignType.foreign + " uno_view = " + view + ";\n"
            + index
            + "  return " + externCResultToUno(
              expression: selected,
              ty: signature.ret,
              types: types,
              prefix: prefix,
            ) + ";\n}\n"
        },
        ExternStorageSet(selector: selector, signature: signature, parameters: _) => {
          let local = externLocalName(signature: signature)
          let host = posixHostAdapterSymbol(prefix: prefix, local: local)
          let params = externWrapperParams(params: signature.params, i: 0, acc: "")
          let view = externOpaqueFromUnoName(prefix: prefix, local: foreignType.local)
            + "(arg0)"
          let dynamic = match selector {
            ExternStorageIndex | ExternStorageIndexedField(_) => true,
            _ => false,
          }
          let valueIndex = if (dynamic) { produce 2 } else { produce 1 }
          let valueType = storageParameterTypeAt(
            params: signature.params,
            index: valueIndex,
          )
          let expected = externCType(ty: valueType, types: types)
          let selected = viewSelectedExpression(
            selector: selector,
            view: "uno_view",
            index: "uno_index",
          )
          let index = if (dynamic) {
            produce "  int64_t uno_index = uno_as_int(arg1);\n"
              + "  if (uno_view == NULL || uno_index < 0 || "
              + "(uint64_t)uno_index > (UINTPTR_MAX - (uintptr_t)uno_view) / sizeof(*uno_view)) "
              + "uno_panic(\"external view index overflow\");\n"
          } else {
            produce ""
          }
          produce viewSelectionAssertion(
            selector: selector,
            foreign: foreignType.foreign,
            expected: expected,
          )
            + "UnoVal " + host + "(" + params + ") {\n"
            + "  " + foreignType.foreign + " uno_view = " + view + ";\n"
            + index + "  " + selected + " = " + storageScalarFromUno(
              ty: valueType,
              argument: "arg" + util.intToString(n: valueIndex),
              types: types,
              prefix: prefix,
            ) + ";\n  return uno_v_unit();\n}\n"
        },
        ExternViewOffset(signature: signature) => {
          let local = externLocalName(signature: signature)
          let host = posixHostAdapterSymbol(prefix: prefix, local: local)
          let params = externWrapperParams(params: signature.params, i: 0, acc: "")
          let view = externOpaqueFromUnoName(prefix: prefix, local: foreignType.local)
            + "(arg0)"
          let offsetType = storageParameterTypeAt(params: signature.params, index: 1)
          let offsetName = typeExprName(ty: offsetType)
          produce "UnoVal " + host + "(" + params + ") {\n"
            + "  " + foreignType.foreign + " uno_view = " + view + ";\n"
            + "  " + externTypeForLocal(types: types, local: offsetName)
            + " uno_offset = " + externOpaqueFromUnoName(
              prefix: prefix,
              local: offsetName,
            ) + "(arg1);\n"
            + "  return " + externOpaqueToUnoName(
              prefix: prefix,
              local: foreignType.local,
            ) + "(uno_view + uno_offset);\n}\n"
        },
        ExternViewInterpret(signature: signature) => {
          let local = externLocalName(signature: signature)
          let host = posixHostAdapterSymbol(prefix: prefix, local: local)
          let params = externWrapperParams(params: signature.params, i: 0, acc: "")
          let sourceType = storageParameterTypeAt(params: signature.params, index: 0)
          let sourceName = typeExprName(ty: sourceType)
          produce "UnoVal " + host + "(" + params + ") {\n"
            + "  void *uno_raw = (void *)" + externOpaqueFromUnoName(
              prefix: prefix,
              local: sourceName,
            ) + "(arg0);\n"
            + "  return " + externOpaqueToUnoName(
              prefix: prefix,
              local: foreignType.local,
            ) + "((" + foreignType.foreign + ")uno_raw);\n}\n"
        },
        _ => "#error \"invalid checked external view operation\"\n",
      }
      produce emitPosixViewOperations(
        operations: rest,
        foreignType: foreignType,
        types: types,
        prefix: prefix,
        acc: acc + emitted,
      )
    },
  }
}

function viewSelectedExpression(
  selector: ExternStorageSelector,
  view: String,
  index: String,
): String {
  return match selector {
    ExternStorageValue => "(*" + view + ")",
    ExternStorageField(name) => view + "->" + name,
    ExternStorageIndex => view + "[" + index + "]",
    ExternStorageIndexedField(name) => view + "[" + index + "]." + name,
    ExternStorageSlot(_) => "(*" + view + ")",
  }
}

function viewSelectionAssertion(
  selector: ExternStorageSelector,
  foreign: String,
  expected: String,
): String {
  let selected = viewSelectedExpression(
    selector: selector,
    view: "((" + foreign + ")0)",
    index: "0",
  )
  return "_Static_assert(__builtin_types_compatible_p(__typeof__(" + selected
    + "), " + expected
    + "), \"external view selected C type does not match its Uno signature\");\n"
}

function externLocalName(signature: ExternFn): String {
  return match signature.rename {
    Some(name) => name,
    None => signature.foreign,
  }
}

function storageCName(prefix: String, local: String): String {
  return rsIdent(name: prefix + "_storage_" + local)
}

function storagePointerExpression(argument: String): String {
  return "(void *)(uintptr_t)(uint64_t)uno_as_int(" + argument + ")"
}

function storageScalarFromUno(
  ty: TypeExpr,
  argument: String,
  types: List<ExternType>,
  prefix: String,
): String {
  return match ty {
    TENamed(name: "Int", args: [], linear: _) => "uno_as_int(" + argument + ")",
    TENamed(name: "Bool", args: [], linear: _) => "uno_as_bool(" + argument + ")",
    TENamed(name: "Float", args: [], linear: _) => "uno_as_float(" + argument + ")",
    TENamed(name: name, args: [], linear: _) => if (
      externTypeForLocal(types: types, local: name) == ""
    ) {
      produce "0"
    } else {
      produce externOpaqueFromUnoName(prefix: prefix, local: name) + "(" + argument + ")"
    },
    _ => "0",
  }
}

function storageSelectedExpression(
  selector: ExternStorageSelector,
  storage: String,
  index: String,
): String {
  return match selector {
    ExternStorageValue => "(*" + storage + ")",
    ExternStorageField(name) => storage + "->" + name,
    ExternStorageSlot(slot) => "(*" + storage + ")[" + util.intToString(n: slot) + "]",
    ExternStorageIndex => storage + "[" + index + "]",
    ExternStorageIndexedField(name) => storage + "[" + index + "]." + name,
  }
}

function storageSelectedTypeExpression(
  selector: ExternStorageSelector,
  alias: String,
): String {
  return match selector {
    ExternStorageValue => "__typeof__(*(" + alias + " *)0)",
    ExternStorageField(name) => "__typeof__(( (" + alias + " *)0)->" + name + ")",
    ExternStorageSlot(slot) => "__typeof__((*(" + alias + " *)0)["
      + util.intToString(n: slot) + "])",
    ExternStorageIndex => "__typeof__(( (" + alias + " *)0)[0])",
    ExternStorageIndexedField(name) => "__typeof__(( (" + alias + " *)0)[0]."
      + name + ")",
  }
}

function storageSelectionAssertions(
  selector: ExternStorageSelector,
  alias: String,
  expected: String,
): String {
  let bounds = match selector {
    ExternStorageSlot(slot) => "_Static_assert((" + util.intToString(n: slot)
      + ") < (sizeof(" + alias + ") / sizeof((*(" + alias + " *)0)[0])), "
      + "\"external storage slot is out of bounds\");\n",
    _ => "",
  }
  return bounds + "_Static_assert(__builtin_types_compatible_p("
    + storageSelectedTypeExpression(selector: selector, alias: alias) + ", " + expected
    + "), \"external storage selected C type does not match its Uno signature\");\n"
}

function storageParameterTypeAt(params: List<Param>, index: Int): TypeExpr {
  return match params {
    [] => TEVoid,
    [param, ...rest] => if (index == 0) {
      produce param.ty
    } else {
      produce storageParameterTypeAt(
        params: rest,
        index: match index - 1 { Ok(value) => value, Err(_) => 0 },
      )
    },
  }
}

function emitPosixStorageType(
  foreignType: ExternType,
  types: List<ExternType>,
  prefix: String,
  guard: String,
): String {
  let alias = storageCName(prefix: prefix, local: foreignType.local)
  let start = "#ifndef " + guard + "\n#define " + guard + " 1\n"
    + "typedef __typeof__((" + foreignType.foreign + "){0}) " + alias + ";\n"
    + "_Static_assert(_Alignof(" + alias + ") <= _Alignof(max_align_t), "
    + "\"external storage alignment exceeds compiler-owned allocation alignment\");\n"
  return start + emitPosixStorageOperations(
    operations: foreignType.operations,
    foreignType: foreignType,
    types: types,
    prefix: prefix,
    alias: alias,
    acc: "",
  ) + "#endif\n"
}

function emitPosixStorageOperations(
  operations: List<ExternStorageOperation>,
  foreignType: ExternType,
  types: List<ExternType>,
  prefix: String,
  alias: String,
  acc: String,
): String {
  return match operations {
    [] => acc,
    [operation, ...rest] => emitPosixStorageOperations(
      operations: rest,
      foreignType: foreignType,
      types: types,
      prefix: prefix,
      alias: alias,
      acc: acc + emitPosixStorageOperation(
        operation: operation,
        foreignType: foreignType,
        types: types,
        prefix: prefix,
        alias: alias,
      ),
    ),
  }
}

function emitPosixStorageOperation(
  operation: ExternStorageOperation,
  foreignType: ExternType,
  types: List<ExternType>,
  prefix: String,
  alias: String,
): String {
  let signature = match operation {
    ExternStorageNull(signature, _) => signature,
    ExternStorageZeroed(signature) => signature,
    ExternStorageGet(selector: _, signature: signature, parameters: _) => signature,
    ExternStorageSet(selector: _, signature: signature, parameters: _) => signature,
    ExternStorageTake(selector: _, signature: signature, parameters: _) => signature,
    ExternStorageAddress(signature: signature, parameters: _) => signature,
    ExternViewOffset(signature: signature) => signature,
    ExternViewInterpret(signature: signature) => signature,
    ExternStorageEnd(signature) => signature,
  }
  let local = externLocalName(signature: signature)
  let host = posixHostAdapterSymbol(prefix: prefix, local: local)
  let params = externWrapperParams(params: signature.params, i: 0, acc: "")
  let pointer = storagePointerExpression(argument: "arg0")
  let storage = "uno_storage"
  let ownsSlots = storageHasTakeOperation(operations: foreignType.operations)
  let header = "UnoVal " + host + "(" + params + ") {\n"
  return match operation {
    ExternStorageNull(_, _) => "#error \"null observation is invalid on compiler-owned storage\"\n",
    ExternStorageZeroed(_) => if (foreignType.dynamic) {
      produce header
        + "  int64_t uno_capacity = uno_as_int(arg0);\n"
        + "  void *uno_storage = uno_owned_storage_allocate(sizeof(" + alias + "), _Alignof("
        + alias + "), uno_capacity, " + if (ownsSlots == Yes) {
          produce "true"
        } else {
          produce "false"
        } + ");\n"
        + "  return uno_v_int((int64_t)(uint64_t)(uintptr_t)uno_storage);\n}\n"
    } else {
      produce header
        + "  void *uno_storage = uno_owned_storage_allocate(sizeof(" + alias + "), _Alignof("
        + alias + "), 1, false);\n"
        + "  return uno_v_int((int64_t)(uint64_t)(uintptr_t)uno_storage);\n}\n"
    },
    ExternStorageEnd(_) => if (foreignType.dynamic && ownsSlots == Yes) {
      produce header + "  " + alias + " *uno_storage = (" + alias + " *)" + pointer + ";\n"
        + "  uno_owned_storage_require_empty(uno_storage);\n"
        + "  uno_owned_storage_release(uno_storage);\n  return uno_v_unit();\n}\n"
    } else {
      produce header + "  uno_owned_storage_release(" + pointer
        + ");\n  return uno_v_unit();\n}\n"
    },
    ExternStorageGet(selector: selector, signature: _, parameters: _) => {
      let index = if (foreignType.dynamic) { produce "uno_as_int(arg1)" } else { produce "0" }
      let typed = if (foreignType.dynamic) {
        produce alias + " *uno_storage = (" + alias + " *)" + pointer + ";\n"
          + "  uno_owned_storage_check_index(uno_storage, " + index + ");\n"
      } else {
        produce alias + " *uno_storage = (" + alias + " *)" + pointer + ";\n"
      }
      let selected = storageSelectedExpression(selector: selector, storage: storage, index: index)
      let expected = externCType(ty: signature.ret, types: types)
      produce storageSelectionAssertions(selector: selector, alias: alias, expected: expected)
        + header + "  " + typed + "  return " + externCResultToUno(
        expression: selected,
        ty: signature.ret,
        types: types,
        prefix: prefix,
      ) + ";\n}\n"
    },
    ExternStorageSet(selector: selector, signature: _, parameters: _) => {
      let dynamic = foreignType.dynamic
      let index = if (dynamic) { produce "uno_as_int(arg1)" } else { produce "0" }
      let valueIndex = if (dynamic) { produce 2 } else { produce 1 }
      let valueType = storageParameterTypeAt(params: signature.params, index: valueIndex)
      let typed = alias + " *uno_storage = (" + alias + " *)" + pointer + ";\n"
        + if (dynamic) {
          produce "  uno_owned_storage_check_index(uno_storage, " + index + ");\n"
        } else {
          produce ""
        }
      let selected = storageSelectedExpression(selector: selector, storage: storage, index: index)
      let expected = externCType(ty: valueType, types: types)
      let occupancy = if (dynamic && ownsSlots == Yes) {
        produce "  uno_owned_storage_claim_slot(uno_storage, " + index + ");\n"
      } else {
        produce ""
      }
      produce storageSelectionAssertions(selector: selector, alias: alias, expected: expected)
        + header + "  " + typed + occupancy + "  " + selected
        + " = " + storageScalarFromUno(
          ty: valueType,
          argument: "arg" + util.intToString(n: valueIndex),
          types: types,
          prefix: prefix,
        ) + ";\n  return uno_v_unit();\n}\n"
    },
    ExternStorageTake(selector: selector, signature: _, parameters: _) => {
      let index = "uno_as_int(arg1)"
      let selected = storageSelectedExpression(selector: selector, storage: storage, index: index)
      let expected = externCType(ty: signature.ret, types: types)
      produce storageSelectionAssertions(selector: selector, alias: alias, expected: expected)
        + header + "  " + alias + " *uno_storage = (" + alias + " *)" + pointer + ";\n"
        + "  uno_owned_storage_check_index(uno_storage, " + index + ");\n"
        + "  uno_owned_storage_take_slot(uno_storage, " + index + ");\n"
        + "  " + alias + " uno_taken = " + selected + ";\n"
        + "  memset(&" + selected + ", 0, sizeof(" + selected + "));\n"
        + "  return " + externCResultToUno(
          expression: "uno_taken",
          ty: signature.ret,
          types: types,
          prefix: prefix,
        ) + ";\n}\n"
    },
    ExternStorageAddress(signature: _, parameters: _) => {
      let returned = typeExprName(ty: signature.ret)
      produce header + "  " + alias + " *uno_storage = (" + alias + " *)"
        + pointer + ";\n  return "
        + externOpaqueToUnoName(prefix: prefix, local: returned)
        + "((void *)uno_storage);\n}\n"
    },
    ExternViewOffset(signature: _) => "#error \"view offset is invalid on owned storage\"\n",
    ExternViewInterpret(signature: _) => "#error \"view interpretation is invalid on owned storage\"\n",
  }
}

function emitPosixExternConstants(
  constants: List<ExternConstant>,
  types: List<ExternType>,
  prefix: String,
  acc: String,
): String {
  return match constants {
    [] => acc,
    [constant, ...rest] => emitPosixExternConstants(
      constants: rest,
      types: types,
      prefix: prefix,
      acc: acc + emitPosixExternConstant(
        constant: constant,
        types: types,
        prefix: prefix,
      ),
    ),
  }
}

function emitPosixExternConstant(
  constant: ExternConstant,
  types: List<ExternType>,
  prefix: String,
): String {
  let localType = typeExprName(ty: constant.ty)
  let opaque = externTypeForLocal(types: types, local: localType)
  let host = prefix + "_host_get_" + rsIdent(name: constant.local)
  let foreign = constant.foreign
  if (localType == "Int") {
    return "_Static_assert(__builtin_classify_type(" + foreign + ") == 1, "
      + "\"C constant `" + foreign + "` is not integral\");\n"
      + "_Static_assert(sizeof(" + foreign + ") <= sizeof(int64_t), "
      + "\"C constant `" + foreign + "` exceeds Uno Int storage\");\n"
      + "UnoVal " + host + "(void) { return uno_v_int((int64_t)(" + foreign + ")); }\n"
  } else if (localType == "Bool") {
    return "_Static_assert(__builtin_classify_type(" + foreign + ") == 1 || "
      + "__builtin_types_compatible_p(__typeof__(" + foreign + "), _Bool), "
      + "\"C constant `" + foreign + "` is not Boolean/integral\");\n"
      + "_Static_assert((" + foreign + ") == 0 || (" + foreign + ") == 1, "
      + "\"C Bool constant `" + foreign + "` must be zero or one\");\n"
      + "UnoVal " + host + "(void) { return uno_v_bool((" + foreign + ") != 0); }\n"
  } else if (localType == "Float") {
    return "_Static_assert(__builtin_classify_type(" + foreign + ") == 8, "
      + "\"C constant `" + foreign + "` is not floating point\");\n"
      + "_Static_assert(sizeof(" + foreign + ") <= sizeof(double), "
      + "\"C constant `" + foreign + "` exceeds Uno Float storage\");\n"
      + "UnoVal " + host + "(void) { return uno_v_float((double)(" + foreign + ")); }\n"
  } else if (opaque != "") {
    let assertion = if (foreign == "NULL" && externCObjectPointerType(cType: opaque) == Yes) {
      produce ""
    } else {
      produce "_Static_assert(__builtin_types_compatible_p(__typeof__(" + foreign + "), "
        + opaque + "), \"C constant `" + foreign + "` does not have opaque type `"
        + localType + "`\");\n"
    }
    return assertion
      + "UnoVal " + host + "(void) { return "
      + externOpaqueToUnoName(prefix: prefix, local: localType)
      + "(" + foreign + "); }\n"
  } else {
    return "#error \"unsupported POSIX extern constant type for " + foreign + "\"\n"
  }
}

function emitPosixDirectExternFunctions(
  functions: List<ExternCFunction>,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  allDecls: List<Decl>,
  prefix: String,
  acc: String,
): String {
  return match functions {
    [] => acc,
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
      let emitted = match fn.generics {
        [] => emitPosixExternFunction(
          foreign: fn.foreign,
          local: local,
          params: fn.params,
          ret: fn.ret,
          callKind: callKind,
          types: types,
          functionTypes: functionTypes,
          prefix: prefix,
          parameterMappings: parameterMappings,
          returnTypeOverride: returnType,
          failure: failure,
          output: output,
          allDecls: allDecls,
        ),
        _ => "#error \"POSIX extern functions cannot be generic\"\n",
      }
      produce emitPosixDirectExternFunctions(
        functions: rest,
        types: types,
        functionTypes: functionTypes,
        allDecls: allDecls,
        prefix: prefix,
        acc: acc + emitted,
      )
    },
  }
}

function emitPosixExternFunctions(
  implementations: List<ExternImpl>,
  allDecls: List<Decl>,
  prefix: String,
  acc: String,
): String {
  return match implementations {
    [] => acc + "\n",
    [implementation, ...rest] => {
      let emitted = match functionDeclNamed(
        decls: allDecls,
        name: implementation.local,
      ) {
        None => "#error \"missing Uno fallback for POSIX extern\"\n",
        Some(decl) => match decl {
          DFunction(
            name: _,
            generics: generics,
            params: params,
            ret: ret,
            body: _,
            exported: _,
            isAsync: isAsync,
            span: _,
          ) => if (match generics { [] => false, _ => true } || isAsync) {
            produce "#error \"POSIX extern implementations must be synchronous and non-generic\"\n"
          } else {
            produce emitPosixExternFunction(
              foreign: implementation.foreign,
              local: implementation.local,
              params: params,
              ret: ret,
              callKind: ExternCFixedFunction,
              types: [],
              functionTypes: [],
              prefix: prefix,
              parameterMappings: [],
              returnTypeOverride: None,
              failure: ExternCNoFailure,
              output: None,
              allDecls: allDecls,
            )
          },
          _ => "#error \"POSIX extern fallback must be a function\"\n",
        },
      }
      produce emitPosixExternFunctions(
        implementations: rest,
        allDecls: allDecls,
        prefix: prefix,
        acc: acc + emitted,
      )
    },
  }
}

function functionDeclNamed(decls: List<Decl>, name: String): Option<Decl> {
  return match decls {
    [] => None,
    [decl, ...rest] => match decl {
      DFunction(name: found, generics: _, params: _, ret: _, body: _, exported: _, isAsync: _, span: _) =>
        if (found == name) {
          produce Some(decl)
        } else {
          produce functionDeclNamed(decls: rest, name: name)
        },
      _ => functionDeclNamed(decls: rest, name: name),
    },
  }
}

function emitPosixExternFunction(
  foreign: String,
  local: String,
  params: List<Param>,
  ret: TypeExpr,
  callKind: ExternCCallKind,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  prefix: String,
  parameterMappings: List<ExternCParameter>,
  returnTypeOverride: Option<String>,
  failure: ExternCFailure,
  output: Option<ExternCPodOutput>,
  allDecls: List<Decl>,
): String {
  let usesResult = if (externCFailureIsPresent(failure: failure) == Yes
    || match output { Some(_) => true, None => false }
    || (externCHasBorrowedCString(mappings: parameterMappings) == Yes
      && externCResultErrorIsInt(ty: ret) == Yes)) {
    produce Yes
  } else {
    produce No
  }
  let successType = if (usesResult == Yes) {
    produce externCResultOkType(ty: ret)
  } else {
    produce ret
  }
  let inferredReturnType = externCType(ty: successType, types: types)
  let returnType = match returnTypeOverride {
    None => inferredReturnType,
    Some(overridden) => overridden,
  }
  let paramTypes = externFunctionParamTypes(
    params: params,
    mappings: parameterMappings,
    types: types,
    functionTypes: functionTypes,
    prefix: prefix,
    acc: "",
  )
  let wrapperParams = externWrapperParams(params: params, i: 0, acc: "")
  let callArgs = externFunctionCallArgs(
    params: params,
    mappings: parameterMappings,
    types: types,
    functionTypes: functionTypes,
    prefix: prefix,
    index: 0,
    acc: "",
  )
  let host = posixHostAdapterSymbol(prefix: prefix, local: local)
  if (returnType == "" || paramTypes == "" && match params { [] => false, _ => true }) {
    return "#error \"unsupported POSIX extern ABI type for " + foreign + "\"\n"
  }
  let podPointerType = match output {
    None => "",
    Some(pod) => pod.cType + " *",
  }
  let prototypeParams = match output {
    None => paramTypes,
    Some(_) => if (paramTypes == "void") {
      produce podPointerType
    } else {
      produce paramTypes + ", " + podPointerType
    },
  }
  let prototype = returnType + " (*)" + "(" + prototypeParams + ")"
  let assertion = match callKind {
    ExternCMacroFunction => externMacroExpressionAssertion(
      foreign: foreign,
      local: local,
      params: params,
      returnType: returnType,
      types: types,
      functionTypes: functionTypes,
      prefix: prefix,
    ),
    ExternCVariadicFunction => {
      // A variadic C declaration fixes only its named prefix. Uno deliberately
      // lists every argument it passes, including the variadic arguments, so
      // there is no honest whole-function prototype to compare against. Clang
      // still checks the selected header declaration and the generated call.
      produce ""
    },
    ExternCFixedFunction => if (externHasVoidPointerBorrow(
      params: params,
      mappings: parameterMappings,
      types: types,
    ) == Yes || externHasObjectPointerScalar(
      params: params,
      mappings: parameterMappings,
      types: types,
    ) == Yes) {
      // C deliberately permits `void *` to convert to any object pointer. The
      // generated call remains Clang-checked; only the whole-function exact-type
      // assertion is inapplicable because its pointer parameter is intentionally
      // more specific in the selected header.
      produce ""
    } else {
      produce "_Static_assert(__builtin_types_compatible_p(__typeof__(&"
        + foreign + "), " + prototype + "), \"C prototype does not match Uno extern `"
        + local + "`\");\n"
    },
  }
  let returnAssertion = match output {
    None => externReturnAssertion(
      cType: returnType,
      unoType: successType,
      types: types,
      foreign: foreign,
    ),
    Some(pod) => externPodAssertions(
      pod: pod,
      successType: successType,
      allDecls: allDecls,
      foreign: foreign,
    ),
  }
  let failureAssertion = match output {
    None => externFailureReturnAssertion(
      cType: returnType,
      unoType: successType,
      types: types,
      failure: failure,
      foreign: foreign,
    ),
    Some(_) => "",
  }
  let preflight = externBorrowedPreflight(
    params: params,
    mappings: parameterMappings,
    returnsResult: usesResult,
    i: 0,
    acc: "",
  )
  let macroLocals = match callKind {
    ExternCMacroFunction => externMacroArgumentLocals(
      params: params,
      types: types,
      functionTypes: functionTypes,
      prefix: prefix,
      index: 0,
      acc: "",
    ),
    _ => "",
  }
  let selectedCallArgs = match callKind {
    ExternCMacroFunction => externMacroArgumentNames(
      params: params,
      index: 0,
      acc: "",
    ),
    _ => callArgs,
  }
  let call = match output {
    None => foreign + "(" + selectedCallArgs + ")",
    Some(_) => foreign + "(" + callArgs
      + (if (callArgs == "") { produce "" } else { produce ", " })
      + "&uno_output)",
  }
  let converted = externCResultToUno(
    expression: "uno_result",
    ty: successType,
    types: types,
    prefix: prefix,
  )
  let body = match output {
    Some(pod) => emitExternPodBody(
      pod: pod,
      successType: successType,
      allDecls: allDecls,
      preflight: preflight,
      returnType: returnType,
      callKind: callKind,
      call: call,
      failure: failure,
    ),
    None => if (returnType == "void") {
    let callStmt = emitExternStrictCall(callKind: callKind, statement: "  " + call + ";\n")
    produce if (match successType {
      TENamed(name: "Never", args: [], linear: _) => true,
      _ => false,
    }) {
      produce callStmt + "  __builtin_unreachable();\n"
    } else {
      produce callStmt + "  return uno_v_unit();\n"
    }
  } else if (usesResult == Yes) {
    let snapshot = if (externCFailureIsPresent(failure: failure) == Yes) {
      produce "  int uno_saved_errno = errno;\n"
    } else {
      produce ""
    }
    let failed = if (externCFailureIsPresent(failure: failure) == Yes) {
      produce "  if (" + externCFailurePredicate(failure: failure, result: "uno_result")
        + ") return uno_v_err(uno_v_int((int64_t)uno_saved_errno));\n"
    } else {
      produce ""
    }
    produce preflight + emitExternStrictCall(
        callKind: callKind,
        statement: "  " + returnType + " uno_result = " + call + ";\n",
      )
      + snapshot + failed + "  return uno_v_ok(" + converted + ");\n"
  } else {
    produce preflight + emitExternStrictCall(
        callKind: callKind,
        statement: "  " + returnType + " uno_result = " + call + ";\n",
      )
      + "  return " + converted + ";\n"
    },
  }
  return assertion + returnAssertion + failureAssertion + "UnoVal " + host + "(" + wrapperParams
    + ") {\n" + macroLocals + body + "}\n"
}

function emitExternStrictCall(callKind: ExternCCallKind, statement: String): String {
  return match callKind {
    ExternCMacroFunction => statement,
    ExternCFixedFunction | ExternCVariadicFunction =>
      "#pragma clang diagnostic push\n"
      + "#pragma clang diagnostic error \"-Wconversion\"\n"
      + statement
      + "#pragma clang diagnostic pop\n",
  }
}

function externMacroExpressionAssertion(
  foreign: String,
  local: String,
  params: List<Param>,
  returnType: String,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  prefix: String,
): String {
  let arguments = externMacroTypedLvalues(
    params: params,
    types: types,
    functionTypes: functionTypes,
    prefix: prefix,
    acc: "",
  )
  return "_Static_assert(__builtin_types_compatible_p(__typeof__("
    + foreign + "(" + arguments + ")), " + returnType
    + "), \"C macro expression does not match Uno extern `" + local + "`\");\n"
}

function externMacroTypedLvalues(
  params: List<Param>,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  prefix: String,
  acc: String,
): String {
  return match params {
    [] => acc,
    [param, ...rest] => {
      let cType = externAnyCType(
        ty: param.ty,
        types: types,
        functionTypes: functionTypes,
        prefix: prefix,
      )
      let value = "*(" + cType + "[1]){0}"
      produce externMacroTypedLvalues(
        params: rest,
        types: types,
        functionTypes: functionTypes,
        prefix: prefix,
        acc: acc + (if (acc == "") { produce "" } else { produce ", " }) + value,
      )
    },
  }
}

function externMacroArgumentLocals(
  params: List<Param>,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  prefix: String,
  index: Int,
  acc: String,
): String {
  return match params {
    [] => acc,
    [param, ...rest] => {
      let position = util.intToString(n: index)
      let cType = externAnyCType(
        ty: param.ty,
        types: types,
        functionTypes: functionTypes,
        prefix: prefix,
      )
      let converted = externFunctionCallArgs(
        params: [param],
        mappings: [],
        types: types,
        functionTypes: functionTypes,
        prefix: prefix,
        index: index,
        acc: "",
      )
      produce externMacroArgumentLocals(
        params: rest,
        types: types,
        functionTypes: functionTypes,
        prefix: prefix,
        index: match index + 1 { Ok(value) => value, Err(_) => index },
        acc: acc + "  " + cType + " uno_macro_arg_" + position
          + " = " + converted + ";\n",
      )
    },
  }
}

function externMacroArgumentNames(
  params: List<Param>,
  index: Int,
  acc: String,
): String {
  return match params {
    [] => acc,
    [_, ...rest] => externMacroArgumentNames(
      params: rest,
      index: match index + 1 { Ok(value) => value, Err(_) => index },
      acc: acc + (if (acc == "") { produce "" } else { produce ", " })
        + "uno_macro_arg_" + util.intToString(n: index),
    ),
  }
}

function externHasObjectPointerScalar(
  params: List<Param>,
  mappings: List<ExternCParameter>,
  types: List<ExternType>,
): Pred {
  return match params {
    [] => No,
    [param, ...rest] => if (match externCParamPassing(mappings: mappings, name: param.name) {
      ExternCScalar => match param.ty {
        TENamed(name: name, args: [], linear: _) => externCObjectPointerType(
          cType: externTypeForLocal(types: types, local: name),
        ),
        _ => No,
      },
      _ => No,
    } == Yes) {
      produce Yes
    } else {
      produce externHasObjectPointerScalar(params: rest, mappings: mappings, types: types)
    },
  }
}

function externHasVoidPointerBorrow(
  params: List<Param>,
  mappings: List<ExternCParameter>,
  types: List<ExternType>,
): Pred {
  return match params {
    [] => No,
    [param, ...rest] => if (match externCParamPassing(
      mappings: mappings,
      name: param.name,
    ) {
      ExternCBorrowedOpaque => match param.ty {
        TENamed(name: "Bytes", args: [], linear: _) => true,
        // Borrowed text is passed as its byte payload, so `const void *`
        // APIs such as write(2) accept it exactly as they accept `*Bytes`.
        TENamed(name: "String", args: [], linear: _) => true,
        TENamed(name: name, args: [], linear: _) => {
          let cType = externTypeForLocal(types: types, local: name)
          produce externStorageTypeNamed(types: types, local: name) == Yes
            || externCObjectPointerType(cType: cType) == Yes
        },
        _ => false,
      },
      _ => false,
    }) {
      produce Yes
    } else {
      produce externHasVoidPointerBorrow(
        params: rest,
        mappings: mappings,
        types: types,
      )
    },
  }
}

/// C permits qualification changes and `void *` conversions between object
/// pointers at a call boundary. The generated call remains Clang-checked; only
/// the whole-function identity assertion is inapplicable. Function pointers
/// are deliberately excluded and will get a first-class extern type instead.
function externCObjectPointerType(cType: String): Pred {
  return if (util.endsWith(s: cType, suffix: "*") == No) {
    produce No
  } else if (string.contains(of: cType, substring: "(*")) {
    produce No
  } else {
    produce Yes
  }
}

/// The checker has already proved that a POD result is a local,
/// single-constructor product. Recover that declaration here so the C adapter
/// constructs the record in declaration order, independent of mapping order.
type ExternPodShape = ExternPodShape(constructor: String, fields: List<CtorField>)

function externPodShape(successType: TypeExpr, decls: List<Decl>): Option<ExternPodShape> {
  return match successType {
    TENamed(name: name, args: [], linear: false) => externPodShapeNamed(
      name: name,
      decls: decls,
    ),
    _ => None,
  }
}

function externPodShapeNamed(name: String, decls: List<Decl>): Option<ExternPodShape> {
  return match decls {
    [] => None,
    [decl, ...rest] => match decl {
      DType(
        name: found,
        linear: false,
        generics: [],
        ctors: [CtorShape(name: constructor, fields: fields)],
        exported: _,
        span: _,
      ) => if (found == name) {
        produce Some(ExternPodShape(constructor: constructor, fields: fields))
      } else {
        produce externPodShapeNamed(name: name, decls: rest)
      },
      _ => externPodShapeNamed(name: name, decls: rest),
    },
  }
}

function externPodMapping(
  name: String,
  mappings: List<ExternCPodField>,
): Option<ExternCPodField> {
  return match mappings {
    [] => None,
    [mapping, ...rest] => if (mapping.local == name) {
      produce Some(mapping)
    } else {
      produce externPodMapping(name: name, mappings: rest)
    },
  }
}

function externPodAssertions(
  pod: ExternCPodOutput,
  successType: TypeExpr,
  allDecls: List<Decl>,
  foreign: String,
): String {
  let size = "_Static_assert(sizeof(" + pod.cType + ") <= "
    + util.intToString(n: pod.maximumBytes) + ", \"C POD output of `" + foreign
    + "` exceeds its declared maximumBytes\");\n"
  return match externPodShape(successType: successType, decls: allDecls) {
    None => size + "#error \"missing checked Uno POD result shape\"\n",
    Some(shape) => size + externPodFieldAssertions(
      cType: pod.cType,
      fields: shape.fields,
      mappings: pod.fields,
      foreign: foreign,
      acc: "",
    ),
  }
}

function externPodFieldAssertions(
  cType: String,
  fields: List<CtorField>,
  mappings: List<ExternCPodField>,
  foreign: String,
  acc: String,
): String {
  return match fields {
    [] => acc,
    [field, ...rest] => {
      let CtorField(name: local, ty: ty, isPrivate: _) = field
      let addition = match externPodMapping(name: local, mappings: mappings) {
        None => "#error \"missing checked C POD member mapping\"\n",
        Some(mapping) => {
          let member = "((" + cType + " *)0)->" + mapping.foreign
          let integral = "_Static_assert(__builtin_classify_type(" + member
            + ") == 1, \"C POD member `" + mapping.foreign + "` of `" + foreign
            + "` must be integral\");\n"
          let bounded = "_Static_assert(sizeof(" + member + ") <= sizeof(int64_t), "
            + "\"C POD member `" + mapping.foreign + "` of `" + foreign
            + "` exceeds Uno scalar storage\");\n"
          let signed = "_Static_assert(((__typeof__(" + member + "))-1) < "
            + "((__typeof__(" + member + "))0), \"C POD member `" + mapping.foreign
            + "` of `" + foreign + "` must be signed to map to Uno Int\");\n"
          let macro = match mapping.macro {
            None => "",
            Some(name) => "_Static_assert(__builtin_classify_type(" + name + "(" + member
              + ")) == 1 || __builtin_types_compatible_p(__typeof__(" + name + "(" + member
              + ")), _Bool), \"C POD macro `" + name
              + "` must produce a Boolean or integral value\");\n",
          }
          produce match ty {
            TENamed(name: "Int", args: [], linear: false) => integral + bounded + signed,
            TENamed(name: "Bool", args: [], linear: false) =>
              "_Static_assert(__builtin_classify_type(" + member + ") == 1 || "
                + "__builtin_types_compatible_p(__typeof__(" + member + "), _Bool), "
                + "\"C POD member `" + mapping.foreign + "` of `" + foreign
                + "` must be Boolean or integral\");\n" + bounded + macro,
            _ => "#error \"unsupported checked Uno POD field type\"\n",
          }
        },
      }
      produce externPodFieldAssertions(
        cType: cType,
        fields: rest,
        mappings: mappings,
        foreign: foreign,
        acc: acc + addition,
      )
    },
  }
}

function emitExternPodBody(
  pod: ExternCPodOutput,
  successType: TypeExpr,
  allDecls: List<Decl>,
  preflight: String,
  returnType: String,
  callKind: ExternCCallKind,
  call: String,
  failure: ExternCFailure,
): String {
  return match externPodShape(successType: successType, decls: allDecls) {
    None => "#error \"missing checked Uno POD result shape\"\n",
    Some(shape) => {
      let count = match list.length(of: shape.fields) { Ok(value) => value, Err(_) => 0 }
      let amount = util.intToString(n: count)
      let failed = "  if (" + externCFailurePredicate(failure: failure, result: "uno_result")
        + ") return uno_v_err(uno_v_int((int64_t)uno_saved_errno));\n"
      produce preflight
        + "  " + pod.cType + " uno_output;\n"
        + "  memset(&uno_output, 0, sizeof(uno_output));\n"
        + emitExternStrictCall(
          callKind: callKind,
          statement: "  " + returnType + " uno_result = " + call + ";\n",
        )
        // errno belongs to the host call. It must be captured before even a
        // successful output member is inspected or converted.
        + "  int uno_saved_errno = errno;\n"
        + failed
        + "  const char *uno_keys[" + amount + "] = {"
        + externPodKeys(fields: shape.fields, acc: "") + "};\n"
        + "  UnoVal uno_values[" + amount + "];\n"
        + externPodValueStores(
          fields: shape.fields,
          mappings: pod.fields,
          index: 0,
          acc: "",
        )
        + "  UnoVal uno_record = uno_v_rec(\"" + escapeCString(value: shape.constructor)
        + "\", uno_keys, uno_values, " + amount + ");\n"
        + "  UnoVal uno_success = uno_v_ok(uno_record);\n"
        + "  uno_arc_release(uno_record);\n"
        + "  return uno_success;\n"
    },
  }
}

function externPodKeys(fields: List<CtorField>, acc: String): String {
  return match fields {
    [] => acc,
    [field, ...rest] => externPodKeys(
      fields: rest,
      acc: acc + (if (acc == "") { produce "" } else { produce ", " })
        + "\"" + escapeCString(value: field.name) + "\"",
    ),
  }
}

// C adapters and Uno source have different literal escape grammars. Keep the
// C encoding private to the backend; Uno's cooked CR escape is not legal C.
function escapeCString(value: String): String {
  return escapeCStringRest(value: value, at: 0, end: string.length(of: value), output: "")
}

function escapeCStringRest(value: String, at: Int, end: Int, output: String): String {
  if (at == end) {
    return output
  }
  let next = match at + 1 { Ok(found) => found, Err(_) => panic("C literal offset overflow") }
  let character = string.slice(of: value, from: at, to: next)
  let escaped = match character {
    "\\" => "\\\\",
    "\"" => "\\\"",
    "\n" => "\\n",
    "\u{D}" => "\\r",
    "\t" => "\\t",
    "\u{0}" => "\\000",
    _ => character,
  }
  return escapeCStringRest(value: value, at: next, end: end, output: output + escaped)
}

function externPodValueStores(
  fields: List<CtorField>,
  mappings: List<ExternCPodField>,
  index: Int,
  acc: String,
): String {
  return match fields {
    [] => acc,
    [field, ...rest] => {
      let CtorField(name: local, ty: ty, isPrivate: _) = field
      let conversion = match externPodMapping(name: local, mappings: mappings) {
        None => "uno_v_unit()",
        Some(mapping) => {
          let member = "uno_output." + mapping.foreign
          produce match ty {
            TENamed(name: "Int", args: [], linear: false) => "uno_v_int((int64_t)(" + member + "))",
            TENamed(name: "Bool", args: [], linear: false) => match mapping.macro {
              None => "uno_v_bool((" + member + ") != 0)",
              Some(name) => "uno_v_bool((" + name + "(" + member + ")) != 0)",
            },
            _ => "uno_v_unit()",
          }
        },
      }
      produce externPodValueStores(
        fields: rest,
        mappings: mappings,
        index: match index + 1 { Ok(value) => value, Err(_) => index },
        acc: acc + "  uno_values[" + util.intToString(n: index) + "] = " + conversion + ";\n",
      )
    },
  }
}

function externCType(ty: TypeExpr, types: List<ExternType>): String {
  return match ty {
    TENamed(name: name, args: _, linear: _) => if (name == "Int") {
      produce "int64_t"
    } else if (name == "Bool") {
      produce "bool"
    } else if (name == "Float") {
      produce "double"
    } else if (name == "Never") {
      produce "void"
    } else {
      produce externTypeForLocal(types: types, local: name)
    },
    TEVoid => "void",
    TEFun(params: _, ret: _) => "",
    TERecord(fields: _) => "",
    TEHole => "",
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

function externCHasBorrowedCString(mappings: List<ExternCParameter>): Pred {
  return match mappings {
    [] => No,
    [mapping, ...rest] => {
      let ExternCParameter(name: _, passing: passing, span: _) = mapping
      produce match passing {
        ExternCBorrowedCString => Yes,
        _ => externCHasBorrowedCString(mappings: rest),
      }
    },
  }
}

function externCResultOkType(ty: TypeExpr): TypeExpr {
  return match ty {
    TENamed(name: "Result", args: [ok, _], linear: _) => ok,
    _ => TEHole,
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

function externReturnAssertion(
  cType: String,
  unoType: TypeExpr,
  types: List<ExternType>,
  foreign: String,
): String {
  return match unoType {
    TENamed(name: name, args: _, linear: _) => if (name == "Int") {
      produce "_Static_assert(__builtin_classify_type((" + cType + ")0) == 1, "
        + "\"C return of `" + foreign + "` is not integral\");\n"
        + "_Static_assert(sizeof(" + cType + ") <= sizeof(int64_t), "
        + "\"C return of `" + foreign + "` exceeds Uno Int storage\");\n"
    } else if (name == "Bool") {
      produce "_Static_assert(__builtin_classify_type((" + cType + ")0) == 1 || "
        + "__builtin_types_compatible_p(" + cType + ", _Bool), "
        + "\"C return of `" + foreign + "` is not Boolean/integral\");\n"
    } else if (name == "Float") {
      produce "_Static_assert(__builtin_classify_type((" + cType + ")0) == 8, "
        + "\"C return of `" + foreign + "` is not floating point\");\n"
        + "_Static_assert(sizeof(" + cType + ") <= sizeof(double), "
        + "\"C return of `" + foreign + "` exceeds Uno Float storage\");\n"
    } else if (name == "Never") {
      produce ""
    } else {
      let opaque = externTypeForLocal(types: types, local: name)
      produce if (opaque == "") {
        produce "#error \"unsupported POSIX extern return type\"\n"
      } else {
        produce "_Static_assert(__builtin_types_compatible_p(" + cType + ", " + opaque
          + "), \"C return of `" + foreign + "` does not match opaque Uno type `"
          + name + "`\");\n"
      }
    },
    TEVoid => "",
    _ => "#error \"unsupported POSIX extern return type\"\n",
  }
}

/// `negative` and `minusOne` are meaningful for opaque Uno values only when
/// their C representation is integral. The checker can establish the opaque
/// identity but cannot see through a header typedef, so preserve that boundary
/// as an exact compile-time C contract. This also rejects pointer typedefs
/// before a host value can enter Uno's integral opaque representation.
function externFailureReturnAssertion(
  cType: String,
  unoType: TypeExpr,
  types: List<ExternType>,
  failure: ExternCFailure,
  foreign: String,
): String {
  let requiresIntegral = match failure {
    ExternCNegativeErrno => Yes,
    ExternCMinusOneErrno => Yes,
    _ => No,
  }
  if (requiresIntegral == Yes && match unoType {
    TENamed(name: name, args: [], linear: _) => externTypeForLocal(
      types: types,
      local: name,
    ) != "",
    _ => false,
  }) {
    return "_Static_assert(__builtin_classify_type((" + cType + ")0) == 1, "
      + "\"C return of `" + foreign
      + "` must be integral for its errno failure predicate\");\n"
  } else {
    return ""
  }
}

function externCResultToUno(
  expression: String,
  ty: TypeExpr,
  types: List<ExternType>,
  prefix: String,
): String {
  return match ty {
    TENamed(name: name, args: _, linear: _) => if (name == "Int") {
      produce "uno_v_int((int64_t)(" + expression + "))"
    } else if (name == "Bool") {
      produce "uno_v_bool((" + expression + ") != 0)"
    } else if (name == "Float") {
      produce "uno_v_float((double)(" + expression + "))"
    } else if (externTypeForLocal(types: types, local: name) != "") {
      produce externOpaqueToUnoName(prefix: prefix, local: name) + "(" + expression + ")"
    } else {
      produce "uno_v_unit()"
    },
    TEVoid => "uno_v_unit()",
    _ => "uno_v_unit()",
  }
}

function externCFailurePredicate(failure: ExternCFailure, result: String): String {
  return match failure {
    ExternCNoFailure => "0",
    ExternCNegativeErrno => result + " < 0",
    ExternCMinusOneErrno => result + " == -1",
    ExternCNonzeroErrno => result + " != 0",
    ExternCNullErrno => result + " == NULL",
  }
}

function externBorrowedPreflight(
  params: List<Param>,
  mappings: List<ExternCParameter>,
  returnsResult: Pred,
  i: Int,
  acc: String,
): String {
  return match params {
    [] => acc,
    [param, ...rest] => {
      let index = util.intToString(n: i)
      let passing = externCParamPassing(mappings: mappings, name: param.name)
      let addition = match passing {
        ExternCBorrowedCString => "  const char *uno_borrowed_" + index
          + " = uno_as_cstr(arg" + index + ");\n"
          + "  size_t uno_borrowed_" + index + "_length = (size_t)uno_string_len(arg"
          + index + ");\n"
          + "  if (memchr(uno_borrowed_" + index + ", 0, uno_borrowed_" + index
          + "_length) != NULL) " + if (returnsResult == Yes) {
            produce "return uno_v_err(uno_v_int((int64_t)EINVAL));\n"
          } else {
            produce "uno_panic(\"POSIX extern borrowedCString contains embedded NUL\");\n"
          },
        _ => "",
      }
      produce externBorrowedPreflight(
        params: rest,
        mappings: mappings,
        returnsResult: returnsResult,
        i: match i + 1 { Ok(value) => value, Err(_) => i },
        acc: acc + addition,
      )
    },
  }
}

function externCParamTypes(
  params: List<Param>,
  mappings: List<ExternCParameter>,
  types: List<ExternType>,
  prefix: String,
  acc: String,
): String {
  return match params {
    [] => if (acc == "") { produce "void" } else { produce acc },
    [param, ...rest] => {
      let cType = match externCParamPassing(mappings: mappings, name: param.name) {
        ExternCScalar => externCType(ty: param.ty, types: types),
        ExternCBorrowedCString => "const char *",
        ExternCBorrowedBytes => "const void *, size_t",
        ExternCBorrowedOpaque => match param.ty {
          TENamed(name: "String", args: [], linear: _) => "const char *",
          TENamed(name: "Bytes", args: [], linear: _) => "const void *",
          TENamed(name: name, args: [], linear: _) => if (
            externStorageTypeNamed(types: types, local: name) == Yes
          ) {
            produce storageCName(prefix: prefix, local: name) + if (
              externStorageArrayTypeNamed(types: types, local: name) == Yes
            ) { produce "" } else { produce " *" }
          } else { produce externCType(ty: param.ty, types: types) },
          _ => externCType(ty: param.ty, types: types),
        },
      }
      if (cType == "" || cType == "void") {
        produce ""
      } else {
        produce externCParamTypes(
          params: rest,
          mappings: mappings,
          types: types,
          prefix: prefix,
          acc: acc + (if (acc == "") { produce "" } else { produce ", " }) + cType,
        )
      }
    },
  }
}

function externWrapperParams(params: List<Param>, i: Int, acc: String): String {
  return match params {
    [] => if (acc == "") { produce "void" } else { produce acc },
    [_, ...rest] => externWrapperParams(
      params: rest,
      i: match i + 1 { Ok(value) => value, Err(_) => i },
      acc: acc + (if (acc == "") { produce "" } else { produce ", " })
        + "UnoVal arg" + util.intToString(n: i),
    ),
  }
}

function externCallArgs(
  params: List<Param>,
  mappings: List<ExternCParameter>,
  types: List<ExternType>,
  prefix: String,
  i: Int,
  acc: String,
): String {
  return match params {
    [] => acc,
    [param, ...rest] => {
      let scalarConversion = match param.ty {
        TENamed(name: name, args: _, linear: _) => if (name == "Int") {
          produce "uno_as_int(arg" + util.intToString(n: i) + ")"
        } else if (name == "Bool") {
          produce "uno_as_bool(arg" + util.intToString(n: i) + ")"
        } else if (name == "Float") {
          produce "uno_as_float(arg" + util.intToString(n: i) + ")"
        } else {
          produce if (externTypeForLocal(types: types, local: name) == "") {
            produce ""
          } else {
            produce externOpaqueFromUnoName(prefix: prefix, local: name)
              + "(arg" + util.intToString(n: i) + ")"
          }
        },
        _ => "",
      }
      let index = util.intToString(n: i)
      let conversion = match externCParamPassing(mappings: mappings, name: param.name) {
        ExternCScalar => scalarConversion,
        ExternCBorrowedCString => "uno_borrowed_" + index,
        ExternCBorrowedBytes => "(const void *)uno_as_bytes(arg" + index
          + "), (size_t)uno_string_len(arg" + index + ")",
        ExternCBorrowedOpaque => match param.ty {
          TENamed(name: "String", args: [], linear: _) => "(const char *)" + storagePointerExpression(
            argument: "arg" + index,
          ),
          TENamed(name: "Bytes", args: [], linear: _) => "(const void *)" + storagePointerExpression(
            argument: "arg" + index,
          ),
          TENamed(name: name, args: [], linear: _) => if (
            externStorageTypeNamed(types: types, local: name) == Yes
          ) {
            let alias = storageCName(prefix: prefix, local: name)
            let pointer = storagePointerExpression(argument: "arg" + index)
            produce if (externStorageArrayTypeNamed(types: types, local: name) == Yes) {
              produce "*(" + alias + " *)" + pointer
            } else {
              produce "(" + alias + " *)" + pointer
            }
          } else {
            produce scalarConversion
          },
          _ => scalarConversion,
        },
      }
      produce externCallArgs(
        params: rest,
        mappings: mappings,
        types: types,
        prefix: prefix,
        i: match i + 1 { Ok(value) => value, Err(_) => i },
        acc: acc + (if (acc == "") { produce "" } else { produce ", " }) + conversion,
      )
    },
  }
}

function internCoreTags(st: =EmitSt): =EmitSt {
  return internStr(
    st: internStr(
      st: internStr(
      st: internStr(
        st: internStr(
          st: internStr(
            st: internStr(
              st: internStr(st: st, s: "Less"),
              s: "Equal",
            ),
            s: "Greater",
          ),
          s: "Keep",
        ),
        s: "Drop",
      ),
      s: "Overflow",
    ),
      s: "DivisionByZero",
    ),
    s: "OutOfRange",
  )
}

/// Nullary ADTs from uno:core (not loaded as file: modules).
/// Prefer fixed indices from internCoreTags; fall back to strId if interning moved.
function emitCoreCtorAliases(strs: StrTable): String {
  return coreGet(strs: strs, name: "Less", fallback: 0)
    + coreGet(strs: strs, name: "Equal", fallback: 1)
    + coreGet(strs: strs, name: "Greater", fallback: 2)
    + coreGet(strs: strs, name: "Keep", fallback: 3)
    + coreGet(strs: strs, name: "Drop", fallback: 4)
    + coreGet(strs: strs, name: "Overflow", fallback: 5)
    + coreGet(strs: strs, name: "DivisionByZero", fallback: 6)
    + coreGet(strs: strs, name: "OutOfRange", fallback: 7)
    + "@.uno.core.err.Overflow = private constant %UnoArcWrapper { %UnoObjectHeader { i64 -1, i64 3, i64 0 }, i64 7, "
    + "%UnoVal { i64 13, i64 ptrtoint (ptr @.uno.core.adt.Overflow to i64) } }\n"
    + "@.uno.core.err.DivisionByZero = private constant %UnoArcWrapper { %UnoObjectHeader { i64 -1, i64 3, i64 0 }, i64 7, "
    + "%UnoVal { i64 13, i64 ptrtoint (ptr @.uno.core.adt.DivisionByZero to i64) } }\n"
    + "define %UnoVal @uno_core_arithmetic_err(%UnoVal %child) {\nentry:\n"
    + "  %tag = extractvalue %UnoVal %child, 0\n"
    + "  %managed = icmp eq i64 %tag, 13\n"
    + "  %payload = extractvalue %UnoVal %child, 1\n"
    + "  %division = icmp eq i64 %payload, ptrtoint (ptr @.uno.core.adt.DivisionByZero to i64)\n"
    + "  %overflow = icmp eq i64 %payload, ptrtoint (ptr @.uno.core.adt.Overflow to i64)\n"
    + "  %canonical = or i1 %division, %overflow\n"
    + "  %static = and i1 %managed, %canonical\n"
    + "  br i1 %static, label %immortal, label %boxed\n"
    + "immortal:\n"
    + "  %wrapper = select i1 %division, ptr @.uno.core.err.DivisionByZero, ptr @.uno.core.err.Overflow\n"
    + "  %address = ptrtoint ptr %wrapper to i64\n"
    + "  %result = insertvalue %UnoVal { i64 13, i64 0 }, i64 %address, 1\n"
    + "  ret %UnoVal %result\n"
    + "boxed:\n"
    + "  %original = call %UnoVal @uno_v_err(%UnoVal %child)\n"
    + "  ret %UnoVal %original\n}\n\n"
}

function coreGet(strs: StrTable, name: String, fallback: Int): String {
  let found = findStr(strs: strs, s: name)
  let id = if (found < 0) {
    produce fallback
  } else {
    produce found
  }
  return coreGetFixed(name: name, id: id)
}

function coreGetFixed(name: String, id: Int): String {
  let schema = "@.uno.core.schema." + name
  let immortal = "@.uno.core.adt." + name
  return schema + " = private constant %UnoArcSchema { ptr @.str." + util.intToString(n: id) + ", i64 9, i64 0, ptr null }\n"
    + immortal + " = private constant %UnoArcNamed { %UnoObjectHeader { i64 -1, i64 4, i64 0 }, ptr " + schema + ", i64 0 }\n"
    + "define %UnoVal @" + name + "_get() {\nentry:\n"
    + "  ret %UnoVal { i64 13, i64 ptrtoint (ptr " + immortal + " to i64) }\n}\n\n"
    + "define %UnoVal @" + name + "() {\nentry:\n"
    + "  %r = call %UnoVal @" + name + "_get()\n"
    + "  ret %UnoVal %r\n}\n\n"
}

function runtimeDecls(seed: Int): String {
  if (seed < 0) {
    return ""
  } else {
    return ""
  }
}

/// Implemented by the focused POSIX companion translation unit so pthread_t
/// and pthread_attr_t remain host-header-defined rather than guessed in LLVM.
function runtimeModuleCheckDeclarations(seed: Int): String {
  if (seed < 0) {
    return ""
  }
  return "declare %UnoVal @uno_module_check_available_processors(%UnoVal)\n"
    + "declare %UnoVal @uno_module_check_run(%UnoVal, %UnoVal, %UnoVal)\n"
    + "declare %UnoVal @uno_compiler_fast_hash(%UnoVal)\n"
    + "declare %UnoVal @uno_compiler_file_stamp(%UnoVal)\n"
    + "declare %UnoVal @uno_compiler_ensure_dir(%UnoVal)\n"
    + "declare %UnoVal @uno_compiler_write_file_atomic(%UnoVal, %UnoVal)\n"
    + "declare %UnoVal @uno_compiler_copy_file_fast(%UnoVal, %UnoVal)\n"
    + "declare %UnoVal @uno_compiler_remove_path(%UnoVal)\n"
    + "declare %UnoVal @uno_llvm_units_split(%UnoVal, %UnoVal, %UnoVal)\n\n"
}

/// Scalar values are a backend ABI, so their implementation belongs in the
/// generated LLVM module rather than in the handwritten host runtime.
function runtimeCoreDefinitions(seed: Int): String {
  if (seed < 0) {
    return ""
  } else {
    return "declare %UnoVal @uno_compiler_host_target()\n"
      + "declare %UnoVal @uno_compiler_library_root_snapshot(%UnoVal)\n\n"
      + "@uno_program_argc = private global i64 0\n"
      + "@uno_program_argv = private global ptr null\n"
      + "@uno_ascii_string_cache = private global [128 x ptr] zeroinitializer\n"
      + "@.str.main.err = private unnamed_addr constant [24 x i8] c\"uno main returned Err: \\00\"\n"
      + "@.str.main.newline = private unnamed_addr constant [1 x i8] c\"\\0A\"\n"
      + "@.str.u32.shift = private unnamed_addr constant [28 x i8] c\"U32 shift must be in 0...31\\00\"\n"
      + "@.str.extern.atbytes = private unnamed_addr constant [42 x i8] c\"POSIX extern atBytes offset out of bounds\\00\"\n"
      + "declare i64 @write(i32, ptr, i64)\n"
      + "declare i32 @llvm.fshl.i32(i32, i32, i32)\n"
      + "declare i32 @llvm.fshr.i32(i32, i32, i32)\n\n"
      + "define void @uno_set_argv(i32 %argc, ptr %argv) {\nentry:\n  %wide = sext i32 %argc to i64\n  store i64 %wide, ptr @uno_program_argc, align 8\n  store ptr %argv, ptr @uno_program_argv, align 8\n  ret void\n}\n\n"
      + "define %UnoVal @uno_env_argument_count() {\nentry:\n  %count = load i64, ptr @uno_program_argc, align 8\n  %result = call %UnoVal @uno_v_int(i64 %count)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_env_argument_at(%UnoVal %index_value) {\nentry:\n  %index = call i64 @uno_as_int(%UnoVal %index_value)\n  %count = load i64, ptr @uno_program_argc, align 8\n  %argv = load ptr, ptr @uno_program_argv, align 8\n  %nonnegative = icmp sge i64 %index, 0\n  %in_bounds = icmp slt i64 %index, %count\n  %has_argv = icmp ne ptr %argv, null\n  %valid_index = and i1 %nonnegative, %in_bounds\n  %valid = and i1 %valid_index, %has_argv\n  br i1 %valid, label %read, label %missing\nread:\n  %slot = getelementptr ptr, ptr %argv, i64 %index\n  %argument = load ptr, ptr %slot, align 8\n  %address = ptrtoint ptr %argument to i64\n  %present = call %UnoVal @uno_v_int(i64 %address)\n  ret %UnoVal %present\nmissing:\n  %absent = call %UnoVal @uno_v_int(i64 0)\n  ret %UnoVal %absent\n}\n\n"
      + "define %UnoVal @uno_v_unit() {\nentry:\n  ret %UnoVal zeroinitializer\n}\n\n"
      + "define %UnoVal @uno_v_int(i64 %value) {\nentry:\n  %tagged = insertvalue %UnoVal zeroinitializer, i64 1, 0\n  %result = insertvalue %UnoVal %tagged, i64 %value, 1\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_v_bool(i1 %value) {\nentry:\n  %payload = zext i1 %value to i64\n  %tagged = insertvalue %UnoVal zeroinitializer, i64 2, 0\n  %result = insertvalue %UnoVal %tagged, i64 %payload, 1\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_v_none() {\nentry:\n  %result = insertvalue %UnoVal zeroinitializer, i64 4, 0\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_v_float(double %value) {\nentry:\n  %payload = bitcast double %value to i64\n  %tagged = insertvalue %UnoVal zeroinitializer, i64 12, 0\n  %result = insertvalue %UnoVal %tagged, i64 %payload, 1\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_v_float_bits(i64 %payload) {\nentry:\n  %tagged = insertvalue %UnoVal zeroinitializer, i64 12, 0\n  %result = insertvalue %UnoVal %tagged, i64 %payload, 1\n  ret %UnoVal %result\n}\n\n"
      + "define i64 @uno_as_int(%UnoVal %value) {\nentry:\n  %tag = extractvalue %UnoVal %value, 0\n  %payload = extractvalue %UnoVal %value, 1\n  %integer = icmp eq i64 %tag, 1\n  %boolean = icmp eq i64 %tag, 2\n  %scalar = or i1 %integer, %boolean\n  %result = select i1 %scalar, i64 %payload, i64 0\n  ret i64 %result\n}\n\n"
      + "define i64 @uno_extern_borrow_address(%UnoVal %owner) {\nentry:\n  %tag = extractvalue %UnoVal %owner, 0\n  %raw = icmp eq i64 %tag, 1\n  br i1 %raw, label %opaque, label %bytes\nopaque:\n  %opaque_address = extractvalue %UnoVal %owner, 1\n  br label %done\nbytes:\n  %byte_pointer = call ptr @uno_as_bytes(%UnoVal %owner)\n  %byte_address = ptrtoint ptr %byte_pointer to i64\n  br label %done\ndone:\n  %address = phi i64 [ %opaque_address, %opaque ], [ %byte_address, %bytes ]\n  ret i64 %address\n}\n\n"
      + "define i64 @uno_extern_borrow_address_at(%UnoVal %owner, i64 %offset) {\nentry:\n  %negative = icmp slt i64 %offset, 0\n  br i1 %negative, label %failed, label %check_kind\ncheck_kind:\n  %tag = extractvalue %UnoVal %owner, 0\n  %raw = icmp eq i64 %tag, 1\n  br i1 %raw, label %opaque, label %bytes\nopaque:\n  %opaque_address = extractvalue %UnoVal %owner, 1\n  %opaque_advanced = add i64 %opaque_address, %offset\n  ret i64 %opaque_advanced\nbytes:\n  %length = call i64 @uno_string_len(%UnoVal %owner)\n  %beyond = icmp ugt i64 %offset, %length\n  br i1 %beyond, label %failed, label %bytes_ok\nbytes_ok:\n  %byte_pointer = call ptr @uno_as_bytes(%UnoVal %owner)\n  %byte_address = ptrtoint ptr %byte_pointer to i64\n  %byte_advanced = add i64 %byte_address, %offset\n  ret i64 %byte_advanced\nfailed:\n  call void @uno_panic(ptr @.str.extern.atbytes)\n  unreachable\n}\n\n"
      + "define i1 @uno_as_bool(%UnoVal %value) {\nentry:\n  %tag = extractvalue %UnoVal %value, 0\n  %payload = extractvalue %UnoVal %value, 1\n  %integer = icmp eq i64 %tag, 1\n  %boolean = icmp eq i64 %tag, 2\n  %scalar = or i1 %integer, %boolean\n  %nonzero = icmp ne i64 %payload, 0\n  %unit = icmp eq i64 %tag, 0\n  %none = icmp eq i64 %tag, 4\n  %falseish = or i1 %unit, %none\n  %object = xor i1 %falseish, true\n  %result = select i1 %scalar, i1 %nonzero, i1 %object\n  ret i1 %result\n}\n\n"
      + "define double @uno_as_float(%UnoVal %value) {\nentry:\n  %tag = extractvalue %UnoVal %value, 0\n  %payload = extractvalue %UnoVal %value, 1\n  switch i64 %tag, label %zero [\n    i64 12, label %floating\n    i64 1, label %integer\n  ]\nfloating:\n  %float_value = bitcast i64 %payload to double\n  br label %done\ninteger:\n  %int_value = sitofp i64 %payload to double\n  br label %done\nzero:\n  br label %done\ndone:\n  %result = phi double [ %float_value, %floating ], [ %int_value, %integer ], [ 0.000000e+00, %zero ]\n  ret double %result\n}\n\n"
      + "define i1 @uno_main_write_all(ptr %bytes, i64 %length) {\nentry:\n  br label %loop\nloop:\n  %offset = phi i64 [ 0, %entry ], [ %next, %written ]\n  %done = icmp eq i64 %offset, %length\n  br i1 %done, label %complete, label %write\nwrite:\n  %address = getelementptr i8, ptr %bytes, i64 %offset\n  %remaining = sub nuw i64 %length, %offset\n  %count = call i64 @write(i32 2, ptr %address, i64 %remaining)\n  %positive = icmp sgt i64 %count, 0\n  br i1 %positive, label %written, label %failed\nwritten:\n  %next = add nuw i64 %offset, %count\n  br label %loop\ncomplete:\n  ret i1 true\nfailed:\n  ret i1 false\n}\n\n"
      + "define i64 @uno_main_wrapper_tag(%UnoVal %value) {\nentry:\n  %tag = extractvalue %UnoVal %value, 0\n  %managed = icmp eq i64 %tag, 13\n  br i1 %managed, label %classify, label %other\nclassify:\n  %payload = extractvalue %UnoVal %value, 1\n  %header = inttoptr i64 %payload to ptr\n  %kind_ptr = getelementptr %UnoObjectHeader, ptr %header, i64 0, i32 1\n  %kind = load i64, ptr %kind_ptr, align 8\n  %wrapper = icmp eq i64 %kind, 3\n  br i1 %wrapper, label %valid, label %other\nvalid:\n  %semantic_tag = call i64 @uno_arc_wrapper_semantic_tag(%UnoVal %value)\n  ret i64 %semantic_tag\nother:\n  ret i64 13\n}\n\n"
      + "define %UnoVal @uno_main_wrapper_child(%UnoVal %value) {\nentry:\n  %child = call %UnoVal @uno_arc_wrapper_project(%UnoVal %value)\n  ret %UnoVal %child\n}\n\n"
      + "define i32 @uno_main_exit_code(%UnoVal %value) {\nentry:\n  %direct_tag = extractvalue %UnoVal %value, 0\n  %direct_int = icmp eq i64 %direct_tag, 1\n  br i1 %direct_int, label %integer, label %wrapper\ninteger:\n  %direct_payload = extractvalue %UnoVal %value, 1\n  %direct_code = trunc i64 %direct_payload to i32\n  call void @uno_arc_release(%UnoVal %value)\n  ret i32 %direct_code\nwrapper:\n  %semantic_tag = call i64 @uno_main_wrapper_tag(%UnoVal %value)\n  switch i64 %semantic_tag, label %other [ i64 6, label %ok i64 7, label %err ]\nok:\n  %ok_child = call %UnoVal @uno_main_wrapper_child(%UnoVal %value)\n  %ok_tag = extractvalue %UnoVal %ok_child, 0\n  %ok_int = icmp eq i64 %ok_tag, 1\n  %ok_payload = extractvalue %UnoVal %ok_child, 1\n  %ok_narrow = trunc i64 %ok_payload to i32\n  %ok_code = select i1 %ok_int, i32 %ok_narrow, i32 0\n  call void @uno_arc_release(%UnoVal %ok_child)\n  call void @uno_arc_release(%UnoVal %value)\n  ret i32 %ok_code\nerr:\n  %err_child = call %UnoVal @uno_main_wrapper_child(%UnoVal %value)\n  %detail = call %UnoVal @uno_inspect(%UnoVal %err_child)\n  %detail_bytes = call ptr @uno_as_bytes(%UnoVal %detail)\n  %detail_length = call i64 @uno_string_len(%UnoVal %detail)\n  %prefix_ok = call i1 @uno_main_write_all(ptr @.str.main.err, i64 23)\n  %detail_ok = call i1 @uno_main_write_all(ptr %detail_bytes, i64 %detail_length)\n  %newline_ok = call i1 @uno_main_write_all(ptr @.str.main.newline, i64 1)\n  %message_ok = and i1 %prefix_ok, %detail_ok\n  %reported = and i1 %message_ok, %newline_ok\n  %err_code = select i1 %reported, i32 1, i32 70\n  call void @uno_arc_release(%UnoVal %detail)\n  call void @uno_arc_release(%UnoVal %err_child)\n  call void @uno_arc_release(%UnoVal %value)\n  ret i32 %err_code\nother:\n  call void @uno_arc_release(%UnoVal %value)\n  ret i32 0\n}\n\n"
      + "define %UnoVal @uno_int_to_float(%UnoVal %value) {\nentry:\n  %integer = call i64 @uno_as_int(%UnoVal %value)\n  %floating = sitofp i64 %integer to double\n  %result = call %UnoVal @uno_v_float(double %floating)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_u32_from_i32(i32 %value) {\nentry:\n  %wide = zext i32 %value to i64\n  %result = call %UnoVal @uno_v_int(i64 %wide)\n  ret %UnoVal %result\n}\n\n"
      + "define i32 @uno_u32_shift_amount(%UnoVal %value) {\nentry:\n  %amount = call i64 @uno_as_int(%UnoVal %value)\n  %nonnegative = icmp sge i64 %amount, 0\n  %below = icmp ule i64 %amount, 31\n  %valid = and i1 %nonnegative, %below\n  br i1 %valid, label %done, label %failed\ndone:\n  %narrow = trunc i64 %amount to i32\n  ret i32 %narrow\nfailed:\n  call void @uno_panic(ptr @.str.u32.shift)\n  unreachable\n}\n\n"
      + "define %UnoVal @uno_u32_wrapping_add(%UnoVal %left, %UnoVal %right) {\nentry:\n  %l64 = call i64 @uno_as_int(%UnoVal %left)\n  %r64 = call i64 @uno_as_int(%UnoVal %right)\n  %l = trunc i64 %l64 to i32\n  %r = trunc i64 %r64 to i32\n  %sum = add i32 %l, %r\n  %result = call %UnoVal @uno_u32_from_i32(i32 %sum)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_u32_bit_and(%UnoVal %left, %UnoVal %right) {\nentry:\n  %l64 = call i64 @uno_as_int(%UnoVal %left)\n  %r64 = call i64 @uno_as_int(%UnoVal %right)\n  %l = trunc i64 %l64 to i32\n  %r = trunc i64 %r64 to i32\n  %value = and i32 %l, %r\n  %result = call %UnoVal @uno_u32_from_i32(i32 %value)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_u32_bit_xor(%UnoVal %left, %UnoVal %right) {\nentry:\n  %l64 = call i64 @uno_as_int(%UnoVal %left)\n  %r64 = call i64 @uno_as_int(%UnoVal %right)\n  %l = trunc i64 %l64 to i32\n  %r = trunc i64 %r64 to i32\n  %value = xor i32 %l, %r\n  %result = call %UnoVal @uno_u32_from_i32(i32 %value)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_u32_bit_not(%UnoVal %input) {\nentry:\n  %wide = call i64 @uno_as_int(%UnoVal %input)\n  %value = trunc i64 %wide to i32\n  %inverted = xor i32 %value, -1\n  %result = call %UnoVal @uno_u32_from_i32(i32 %inverted)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_u32_logical_shift_right(%UnoVal %input, %UnoVal %by) {\nentry:\n  %wide = call i64 @uno_as_int(%UnoVal %input)\n  %value = trunc i64 %wide to i32\n  %amount = call i32 @uno_u32_shift_amount(%UnoVal %by)\n  %shifted = lshr i32 %value, %amount\n  %result = call %UnoVal @uno_u32_from_i32(i32 %shifted)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_u32_rotate_left(%UnoVal %input, %UnoVal %by) {\nentry:\n  %wide = call i64 @uno_as_int(%UnoVal %input)\n  %value = trunc i64 %wide to i32\n  %amount = call i32 @uno_u32_shift_amount(%UnoVal %by)\n  %rotated = call i32 @llvm.fshl.i32(i32 %value, i32 %value, i32 %amount)\n  %result = call %UnoVal @uno_u32_from_i32(i32 %rotated)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_u32_rotate_right(%UnoVal %input, %UnoVal %by) {\nentry:\n  %wide = call i64 @uno_as_int(%UnoVal %input)\n  %value = trunc i64 %wide to i32\n  %amount = call i32 @uno_u32_shift_amount(%UnoVal %by)\n  %rotated = call i32 @llvm.fshr.i32(i32 %value, i32 %value, i32 %amount)\n  %result = call %UnoVal @uno_u32_from_i32(i32 %rotated)\n  ret %UnoVal %result\n}\n\n"
      // Transparent external scalars have exactly the representation of their
      // Int carrier. Ordinary records may also have a field named `value`, so
      // the projection remains structural for every non-scalar value.
      + "define %UnoVal @uno_project_transparent_value(%UnoVal %value, ptr %field) {\nentry:\n  %tag = extractvalue %UnoVal %value, 0\n  %transparent = icmp eq i64 %tag, 1\n  br i1 %transparent, label %carrier, label %record\ncarrier:\n  ret %UnoVal %value\nrecord:\n  %projected = call %UnoVal @uno_field(%UnoVal %value, ptr %field)\n  ret %UnoVal %projected\n}\n\n"
      + "define %UnoVal @uno_string_codepoint_length(%UnoVal %value) {\nentry:\n  %header = call ptr @uno_arc_string_header(%UnoVal %value)\n  %length_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 1\n  %byte_length = load i64, ptr %length_ptr, align 8\n  %empty = icmp eq i64 %byte_length, 0\n  br i1 %empty, label %return_byte_length, label %check_ascii\ncheck_ascii:\n  %flags_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 3\n  %flags = load i64, ptr %flags_ptr, align 8\n  %ascii_bit = and i64 %flags, 1\n  %is_ascii = icmp ne i64 %ascii_bit, 0\n  br i1 %is_ascii, label %return_byte_length, label %check_geom\ncheck_geom:\n  %geom_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 2\n  %geom = load atomic i64, ptr %geom_ptr acquire, align 8\n  %has_geom = icmp ne i64 %geom, 0\n  br i1 %has_geom, label %return_geom, label %cached\nreturn_geom:\n  %shifted = lshr i64 %geom, 2\n  %geom_count = sub i64 %shifted, 1\n  %geom_result = call %UnoVal @uno_v_int(i64 %geom_count)\n  ret %UnoVal %geom_result\nreturn_byte_length:\n  %fast_result = call %UnoVal @uno_v_int(i64 %byte_length)\n  ret %UnoVal %fast_result\ncached:\n  %cache = call ptr @uno_arc_string_index_cache(%UnoVal %value)\n  %count_ptr = getelementptr %UnoArcStringCache, ptr %cache, i64 0, i32 1\n  %count = load i64, ptr %count_ptr, align 8\n  %result = call %UnoVal @uno_v_int(i64 %count)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_string_utf8_byte_length(%UnoVal %value) {\nentry:\n  %length = call i64 @uno_string_len(%UnoVal %value)\n  %result = call %UnoVal @uno_v_int(i64 %length)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_string_first_utf8_byte(%UnoVal %value) {\nentry:\n  %length = call i64 @uno_string_len(%UnoVal %value)\n  %empty = icmp eq i64 %length, 0\n  br i1 %empty, label %none, label %some\nsome:\n  %bytes = call ptr @uno_as_bytes(%UnoVal %value)\n  %byte = load i8, ptr %bytes, align 1\n  %unsigned = zext i8 %byte to i64\n  %present = call %UnoVal @uno_v_int(i64 %unsigned)\n  ret %UnoVal %present\nnone:\n  %missing = call %UnoVal @uno_v_int(i64 -1)\n  ret %UnoVal %missing\n}\n\n"
      + "define i64 @uno_string_byte_offset_for_codepoint(%UnoVal %value, i64 %requested) {\nentry:\n  %negative = icmp slt i64 %requested, 0\n  %wanted_nonnegative = select i1 %negative, i64 0, i64 %requested\n  %header = call ptr @uno_arc_string_header(%UnoVal %value)\n  %length_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 1\n  %byte_length = load i64, ptr %length_ptr, align 8\n  %empty = icmp eq i64 %byte_length, 0\n  br i1 %empty, label %return_empty, label %check_ascii\nreturn_empty:\n  ret i64 0\ncheck_ascii:\n  %flags_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 3\n  %flags = load i64, ptr %flags_ptr, align 8\n  %ascii_bit = and i64 %flags, 1\n  %is_ascii = icmp ne i64 %ascii_bit, 0\n  br i1 %is_ascii, label %fast_ascii, label %cached\nfast_ascii:\n  %past_bytes = icmp ugt i64 %wanted_nonnegative, %byte_length\n  %clamped = select i1 %past_bytes, i64 %byte_length, i64 %wanted_nonnegative\n  ret i64 %clamped\ncached:\n  %cache = call ptr @uno_arc_string_index_cache(%UnoVal %value)\n  %count_ptr = getelementptr %UnoArcStringCache, ptr %cache, i64 0, i32 1\n  %count = load i64, ptr %count_ptr, align 8\n  %all_ascii = icmp eq i64 %count, %byte_length\n  br i1 %all_ascii, label %fast_ascii, label %use_checkpoints\nuse_checkpoints:\n  %past_count = icmp ugt i64 %wanted_nonnegative, %count\n  %wanted = select i1 %past_count, i64 %count, i64 %wanted_nonnegative\n  %checkpoint_index = lshr i64 %wanted, 5\n  %base_index = shl nuw i64 %checkpoint_index, 5\n  %checkpoints = getelementptr %UnoArcStringCache, ptr %cache, i64 1\n  %checkpoint_ptr = getelementptr i64, ptr %checkpoints, i64 %checkpoint_index\n  %base_offset = load i64, ptr %checkpoint_ptr, align 8\n  %cp_count_ptr = getelementptr %UnoArcStringCache, ptr %cache, i64 0, i32 2\n  %cp_count = load i64, ptr %cp_count_ptr, align 8\n  %next_cp = add nuw i64 %checkpoint_index, 1\n  %has_next_cp = icmp ult i64 %next_cp, %cp_count\n  br i1 %has_next_cp, label %check_ascii_block, label %scan_setup\ncheck_ascii_block:\n  %next_cp_ptr = getelementptr i64, ptr %checkpoints, i64 %next_cp\n  %next_cp_offset = load i64, ptr %next_cp_ptr, align 8\n  %block_span = sub i64 %next_cp_offset, %base_offset\n  %block_ascii = icmp eq i64 %block_span, 32\n  br i1 %block_ascii, label %fast_block_ascii, label %scan_setup\nfast_block_ascii:\n  %delta = sub nuw i64 %wanted, %base_index\n  %fast_off = add nuw i64 %base_offset, %delta\n  ret i64 %fast_off\nscan_setup:\n  %data_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 6\n  %bytes = load ptr, ptr %data_ptr, align 8\n  br label %loop\nloop:\n  %at = phi i64 [ %base_offset, %scan_setup ], [ %next_at, %advance ]\n  %index = phi i64 [ %base_index, %scan_setup ], [ %next_index, %advance ]\n  %reached_index = icmp eq i64 %index, %wanted\n  %reached_end = icmp eq i64 %at, %byte_length\n  %done = or i1 %reached_index, %reached_end\n  br i1 %done, label %finish, label %read\nread:\n  %address = getelementptr i8, ptr %bytes, i64 %at\n  %byte = load i8, ptr %address, align 1\n  %ascii = icmp ult i8 %byte, -128\n  %two = icmp ult i8 %byte, -32\n  %three = icmp ult i8 %byte, -16\n  %wide = select i1 %three, i64 3, i64 4\n  %multibyte = select i1 %two, i64 2, i64 %wide\n  %width = select i1 %ascii, i64 1, i64 %multibyte\n  %advanced = add nuw i64 %at, %width\n  %past_end = icmp ugt i64 %advanced, %byte_length\n  %next_at = select i1 %past_end, i64 %byte_length, i64 %advanced\n  %next_index = add nuw i64 %index, 1\n  br label %advance\nadvance:\n  br label %loop\nfinish:\n  ret i64 %at\n}\n\n"
      + "define %UnoVal @uno_string_codepoint_slice(%UnoVal %value, %UnoVal %from_value, %UnoVal %to_value) {\nentry:\n  %raw_from = call i64 @uno_as_int(%UnoVal %from_value)\n  %raw_to = call i64 @uno_as_int(%UnoVal %to_value)\n  %from_negative = icmp slt i64 %raw_from, 0\n  %from = select i1 %from_negative, i64 0, i64 %raw_from\n  %to_before = icmp slt i64 %raw_to, %from\n  %to = select i1 %to_before, i64 %from, i64 %raw_to\n  %start = call i64 @uno_string_byte_offset_for_codepoint(%UnoVal %value, i64 %from)\n  %cp_span = sub nuw i64 %to, %from\n  %one_cp = icmp eq i64 %cp_span, 1\n  br i1 %one_cp, label %fast_one_cp, label %general_slice\nfast_one_cp:\n  %s_header = call ptr @uno_arc_string_header(%UnoVal %value)\n  %s_len_ptr = getelementptr %UnoArcString, ptr %s_header, i64 0, i32 1\n  %s_blen = load i64, ptr %s_len_ptr, align 8\n  %at_end = icmp uge i64 %start, %s_blen\n  br i1 %at_end, label %return_empty_slice, label %one_cp_read\nreturn_empty_slice:\n  %empty_payload = ptrtoint ptr @.uno.arc.empty.string to i64\n  %empty_tagged = insertvalue %UnoVal zeroinitializer, i64 13, 0\n  %empty_value = insertvalue %UnoVal %empty_tagged, i64 %empty_payload, 1\n  ret %UnoVal %empty_value\none_cp_read:\n  %s_data_ptr = getelementptr %UnoArcString, ptr %s_header, i64 0, i32 6\n  %s_bytes = load ptr, ptr %s_data_ptr, align 8\n  %one_begin = getelementptr i8, ptr %s_bytes, i64 %start\n  %one_byte = load i8, ptr %one_begin, align 1\n  %one_ascii = icmp ult i8 %one_byte, -128\n  br i1 %one_ascii, label %ascii_lookup_one, label %one_multibyte\nascii_lookup_one:\n  %one_idx = zext i8 %one_byte to i64\n  %one_slot = getelementptr [128 x ptr], ptr @uno_ascii_string_cache, i64 0, i64 %one_idx\n  %one_cached = load atomic ptr, ptr %one_slot acquire, align 8\n  %one_missing = icmp eq ptr %one_cached, null\n  br i1 %one_missing, label %one_create, label %one_existing\none_existing:\n  %one_ex_payload = ptrtoint ptr %one_cached to i64\n  %one_ex_tagged = insertvalue %UnoVal zeroinitializer, i64 13, 0\n  %one_ex_value = insertvalue %UnoVal %one_ex_tagged, i64 %one_ex_payload, 1\n  ret %UnoVal %one_ex_value\none_create:\n  %one_cand = call %UnoVal @uno_v_str(ptr %one_begin, i64 1)\n  %one_cand_payload = extractvalue %UnoVal %one_cand, 1\n  %one_cand_header = inttoptr i64 %one_cand_payload to ptr\n  %one_cand_rc = getelementptr %UnoObjectHeader, ptr %one_cand_header, i64 0, i32 0\n  store atomic i64 -1, ptr %one_cand_rc release, align 8\n  %one_pub_pair = cmpxchg ptr %one_slot, ptr null, ptr %one_cand_header acq_rel acquire\n  %one_prior = extractvalue { ptr, i1 } %one_pub_pair, 0\n  %one_pub = extractvalue { ptr, i1 } %one_pub_pair, 1\n  br i1 %one_pub, label %one_published, label %one_lost\none_published:\n  ret %UnoVal %one_cand\none_lost:\n  store atomic i64 1, ptr %one_cand_rc release, align 8\n  call void @uno_arc_release(%UnoVal %one_cand)\n  %one_pr_payload = ptrtoint ptr %one_prior to i64\n  %one_pr_tagged = insertvalue %UnoVal zeroinitializer, i64 13, 0\n  %one_pr_value = insertvalue %UnoVal %one_pr_tagged, i64 %one_pr_payload, 1\n  ret %UnoVal %one_pr_value\none_multibyte:\n  %one_two = icmp ult i8 %one_byte, -32\n  %one_three = icmp ult i8 %one_byte, -16\n  %one_wide = select i1 %one_three, i64 3, i64 4\n  %one_w = select i1 %one_two, i64 2, i64 %one_wide\n  %one_rem = sub nuw i64 %s_blen, %start\n  %one_clamp = icmp ugt i64 %one_w, %one_rem\n  %one_len = select i1 %one_clamp, i64 %one_rem, i64 %one_w\n  %one_res = call %UnoVal @uno_v_str(ptr %one_begin, i64 %one_len)\n  ret %UnoVal %one_res\ngeneral_slice:\n  %end = call i64 @uno_string_byte_offset_for_codepoint(%UnoVal %value, i64 %to)\n  %length = sub nuw i64 %end, %start\n  %bytes = call ptr @uno_as_bytes(%UnoVal %value)\n  %begin = getelementptr i8, ptr %bytes, i64 %start\n  %result = call %UnoVal @uno_v_str(ptr %begin, i64 %length)\n  ret %UnoVal %result\n}\n\n"
      // TypeEnv binding buckets are compiler-private prepend lists. Traverse
      // their immutable nodes without managed pattern projection: callers keep
      // `binds` alive for the complete synchronous lookup.
      + "define %UnoVal @uno_type_env_v2_find(%UnoVal %binds, %UnoVal %name) {\nentry:\n"
      + "  %count = call i64 @uno_arc_list_length(%UnoVal %binds)\n"
      + "  %wanted_name_length = call i64 @uno_string_len(%UnoVal %name)\n"
      + "  %wanted_name_bytes = call ptr @uno_as_bytes(%UnoVal %name)\n"
      + "  br label %loop\nloop:\n"
      + "  %current = phi %UnoVal [ %binds, %entry ], [ %base, %advance ]\n"
      + "  %remaining = phi i64 [ %count, %entry ], [ %next_remaining, %advance ]\n"
      + "  %done = icmp eq i64 %remaining, 0\n"
      + "  br i1 %done, label %absent, label %node\nnode:\n"
      + "  %tag = extractvalue %UnoVal %current, 0\n"
      + "  %low_tag = and i64 %tag, 255\n"
      + "  %tag_valid = icmp eq i64 %low_tag, 14\n"
      + "  br i1 %tag_valid, label %list, label %failed\nlist:\n"
      + "  %payload = extractvalue %UnoVal %current, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %prepend = icmp eq i64 %kind, 1\n"
      + "  br i1 %prepend, label %compare, label %failed\ncompare:\n"
      + "  %item_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 4\n"
      + "  %binding = load %UnoVal, ptr %item_ptr, align 8\n"
      + "  %binding_tag = extractvalue %UnoVal %binding, 0\n"
      + "  %binding_low_tag = and i64 %binding_tag, 255\n"
      + "  %binding_managed = icmp eq i64 %binding_low_tag, 13\n"
      + "  br i1 %binding_managed, label %binding_object, label %failed\nbinding_object:\n"
      + "  %binding_payload = extractvalue %UnoVal %binding, 1\n"
      + "  %binding_header = inttoptr i64 %binding_payload to ptr\n"
      + "  %binding_kind_ptr = getelementptr %UnoObjectHeader, ptr %binding_header, i64 0, i32 1\n"
      + "  %binding_kind = load i64, ptr %binding_kind_ptr, align 8\n"
      + "  %binding_named = icmp eq i64 %binding_kind, 4\n"
      + "  br i1 %binding_named, label %binding_shape, label %failed\nbinding_shape:\n"
      + "  %binding_count_ptr = getelementptr %UnoArcNamed, ptr %binding_header, i64 0, i32 2\n"
      + "  %binding_count = load i64, ptr %binding_count_ptr, align 8\n"
      + "  %binding_shape_valid = icmp eq i64 %binding_count, 5\n"
      + "  br i1 %binding_shape_valid, label %binding_fields, label %failed\nbinding_fields:\n"
      + "  %binding_children = getelementptr %UnoArcNamed, ptr %binding_header, i64 1\n"
      + "  %binding_name = load %UnoVal, ptr %binding_children, align 8\n"
      + "  %binding_name_length = call i64 @uno_string_len(%UnoVal %binding_name)\n"
      + "  %same_length = icmp eq i64 %binding_name_length, %wanted_name_length\n"
      + "  br i1 %same_length, label %compare_bytes, label %advance\ncompare_bytes:\n"
      + "  %binding_name_bytes = call ptr @uno_as_bytes(%UnoVal %binding_name)\n"
      + "  %order = call i32 @memcmp(ptr %binding_name_bytes, ptr %wanted_name_bytes, i64 %binding_name_length)\n"
      + "  %equal = icmp eq i32 %order, 0\n"
      + "  br i1 %equal, label %found, label %advance\nadvance:\n"
      + "  %base_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 3\n"
      + "  %base = load %UnoVal, ptr %base_ptr, align 8\n"
      + "  %next_remaining = sub nuw i64 %remaining, 1\n"
      + "  br label %loop\nfound:\n  ret %UnoVal %binding\n"
      + "absent:\n  ret %UnoVal zeroinitializer\n"
      + "failed:\n  call void @uno_panic(ptr @.str.type_env.layout)\n  unreachable\n}\n\n"
      + "define %UnoVal @uno_type_env_v2_lookup_field(%UnoVal %binds, %UnoVal %name, i64 %index, %UnoVal %fallback) {\nentry:\n"
      + "  %binding = call %UnoVal @uno_type_env_v2_find(%UnoVal %binds, %UnoVal %name)\n"
      + "  %tag = extractvalue %UnoVal %binding, 0\n"
      + "  %found = icmp ne i64 %tag, 0\n"
      + "  br i1 %found, label %project, label %missing\nproject:\n"
      + "  %value = call %UnoVal @uno_arc_named_project(%UnoVal %binding, i64 %index)\n"
      + "  ret %UnoVal %value\nmissing:\n"
      + "  call void @uno_arc_retain(%UnoVal %fallback)\n"
      + "  ret %UnoVal %fallback\n}\n\n"
      + "define %UnoVal @uno_type_env_v2_lookup_state(%UnoVal %binds, %UnoVal %name, %UnoVal %fallback) {\nentry:\n  %value = call %UnoVal @uno_type_env_v2_lookup_field(%UnoVal %binds, %UnoVal %name, i64 1, %UnoVal %fallback)\n  ret %UnoVal %value\n}\n\n"
      + "define %UnoVal @uno_type_env_v2_lookup_identity(%UnoVal %binds, %UnoVal %name) {\nentry:\n"
      + "  %binding = call %UnoVal @uno_type_env_v2_find(%UnoVal %binds, %UnoVal %name)\n"
      + "  %tag = extractvalue %UnoVal %binding, 0\n"
      + "  %found = icmp ne i64 %tag, 0\n"
      + "  br i1 %found, label %project, label %missing\nproject:\n"
      + "  %identity = call %UnoVal @uno_arc_named_project(%UnoVal %binding, i64 4)\n"
      + "  %result = call %UnoVal @uno_v_some(%UnoVal %identity)\n"
      + "  call void @uno_arc_release(%UnoVal %identity)\n"
      + "  ret %UnoVal %result\nmissing:\n"
      + "  ret %UnoVal { i64 4, i64 0 }\n}\n\n"
      + "define %UnoVal @uno_type_env_v2_lookup_known(%UnoVal %binds, %UnoVal %name, %UnoVal %fallback) {\nentry:\n  %value = call %UnoVal @uno_type_env_v2_lookup_field(%UnoVal %binds, %UnoVal %name, i64 2, %UnoVal %fallback)\n  ret %UnoVal %value\n}\n\n"
      + "define %UnoVal @uno_type_env_v2_lookup_undetermined(%UnoVal %binds, %UnoVal %name, %UnoVal %fallback) {\nentry:\n  %value = call %UnoVal @uno_type_env_v2_lookup_field(%UnoVal %binds, %UnoVal %name, i64 3, %UnoVal %fallback)\n  ret %UnoVal %value\n}\n\n"
      + "define %UnoVal @uno_type_env_v2_has(%UnoVal %binds, %UnoVal %name) {\nentry:\n  %binding = call %UnoVal @uno_type_env_v2_find(%UnoVal %binds, %UnoVal %name)\n  %tag = extractvalue %UnoVal %binding, 0\n  %found = icmp ne i64 %tag, 0\n  %result = call %UnoVal @uno_v_bool(i1 %found)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_list_length(%UnoVal %value) {\nentry:\n  %length = call i64 @uno_list_len(%UnoVal %value)\n  %tagged = insertvalue %UnoVal zeroinitializer, i64 1, 0\n  %result = insertvalue %UnoVal %tagged, i64 %length, 1\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_bytes_empty() {\nentry:\n  %result = call %UnoVal @uno_v_str(ptr null, i64 0)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_bytes_from_utf8(%UnoVal %value) {\nentry:\n  %header = call ptr @uno_arc_string_header(%UnoVal %value)\n  call void @uno_arc_retain(%UnoVal %value)\n  ret %UnoVal %value\n}\n\n"
      + "define %UnoVal @uno_bytes_length(%UnoVal %value) {\nentry:\n  %length = call i64 @uno_string_len(%UnoVal %value)\n  %tagged = insertvalue %UnoVal zeroinitializer, i64 1, 0\n  %result = insertvalue %UnoVal %tagged, i64 %length, 1\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_bytes_constant_time_equal(%UnoVal %left, %UnoVal %right) {\n"
      + "entry:\n"
      + "  %left_length = call i64 @uno_string_len(%UnoVal %left)\n"
      + "  %right_length = call i64 @uno_string_len(%UnoVal %right)\n"
      + "  %same_length = icmp eq i64 %left_length, %right_length\n"
      + "  br i1 %same_length, label %prepare, label %different\n"
      + "prepare:\n"
      + "  %left_bytes = call ptr @uno_as_bytes(%UnoVal %left)\n"
      + "  %right_bytes = call ptr @uno_as_bytes(%UnoVal %right)\n"
      + "  br label %loop\n"
      + "loop:\n"
      + "  %index = phi i64 [ 0, %prepare ], [ %next_index, %read ]\n"
      + "  %difference = phi i8 [ 0, %prepare ], [ %next_difference, %read ]\n"
      + "  %finished = icmp eq i64 %index, %left_length\n"
      + "  br i1 %finished, label %complete, label %read\n"
      + "read:\n"
      + "  %left_at = getelementptr i8, ptr %left_bytes, i64 %index\n"
      + "  %right_at = getelementptr i8, ptr %right_bytes, i64 %index\n"
      + "  %left_byte = load volatile i8, ptr %left_at, align 1\n"
      + "  %right_byte = load volatile i8, ptr %right_at, align 1\n"
      + "  %changed = xor i8 %left_byte, %right_byte\n"
      + "  %next_difference = or i8 %difference, %changed\n"
      + "  %next_index = add nuw i64 %index, 1\n"
      + "  br label %loop\n"
      + "complete:\n"
      + "  %equal = icmp eq i8 %difference, 0\n"
      + "  %result = call %UnoVal @uno_v_bool(i1 %equal)\n"
      + "  ret %UnoVal %result\n"
      + "different:\n"
      + "  %unequal = call %UnoVal @uno_v_bool(i1 false)\n"
      + "  ret %UnoVal %unequal\n"
      + "}\n\n"
      + "define %UnoVal @uno_bytes_concat(%UnoVal %left, %UnoVal %right) {\nentry:\n  %result = call %UnoVal @uno_string_concat(%UnoVal %left, %UnoVal %right)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_bytes_slice(%UnoVal %value, %UnoVal %from_value, %UnoVal %to_value) {\nentry:\n"
      + "  %header = call ptr @uno_arc_string_header(%UnoVal %value)\n"
      + "  %length = call i64 @uno_string_len(%UnoVal %value)\n"
      + "  %raw_from = call i64 @uno_as_int(%UnoVal %from_value)\n"
      + "  %raw_to = call i64 @uno_as_int(%UnoVal %to_value)\n"
      + "  %from_negative = icmp slt i64 %raw_from, 0\n"
      + "  %from_zero = select i1 %from_negative, i64 0, i64 %raw_from\n"
      + "  %from_high = icmp sgt i64 %from_zero, %length\n"
      + "  %from = select i1 %from_high, i64 %length, i64 %from_zero\n"
      + "  %to_negative = icmp slt i64 %raw_to, 0\n"
      + "  %to_zero = select i1 %to_negative, i64 0, i64 %raw_to\n"
      + "  %to_high = icmp sgt i64 %to_zero, %length\n"
      + "  %to_bounded = select i1 %to_high, i64 %length, i64 %to_zero\n"
      + "  %to_before = icmp slt i64 %to_bounded, %from\n"
      + "  %to = select i1 %to_before, i64 %from, i64 %to_bounded\n"
      + "  %full_start = icmp eq i64 %from, 0\n"
      + "  %full_end = icmp eq i64 %to, %length\n"
      + "  %full = and i1 %full_start, %full_end\n"
      + "  br i1 %full, label %alias, label %copy\n"
      + "alias:\n"
      + "  call void @uno_arc_retain(%UnoVal %value)\n"
      + "  ret %UnoVal %value\n"
      + "copy:\n"
      + "  %slice_length = sub nuw i64 %to, %from\n"
      + "  %data = call ptr @uno_as_bytes(%UnoVal %value)\n"
      + "  %start = getelementptr i8, ptr %data, i64 %from\n"
      + "  %result = call %UnoVal @uno_v_str(ptr %start, i64 %slice_length)\n"
      + "  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_bytes_index_of(%UnoVal %input, %UnoVal %needle, %UnoVal %from_value) {\nentry:\n  %length = call i64 @uno_string_len(%UnoVal %input)\n  %width = call i64 @uno_string_len(%UnoVal %needle)\n  %raw_from = call i64 @uno_as_int(%UnoVal %from_value)\n  %negative = icmp slt i64 %raw_from, 0\n  %start = select i1 %negative, i64 0, i64 %raw_from\n  %beyond = icmp sgt i64 %start, %length\n  br i1 %beyond, label %absent, label %check_empty\ncheck_empty:\n  %empty = icmp eq i64 %width, 0\n  br i1 %empty, label %found_empty, label %check_width\ncheck_width:\n  %available = sub nuw i64 %length, %start\n  %too_wide = icmp ugt i64 %width, %available\n  br i1 %too_wide, label %absent, label %prepare\nprepare:\n  %data = call ptr @uno_as_bytes(%UnoVal %input)\n  %pattern = call ptr @uno_as_bytes(%UnoVal %needle)\n  %first = load i8, ptr %pattern, align 1\n  %wanted = zext i8 %first to i32\n  %final = sub nuw i64 %length, %width\n  %after_final = add nuw i64 %final, 1\n  br label %search\nsearch:\n  %at = phi i64 [ %start, %prepare ], [ %next, %advance ]\n  %positions = sub nuw i64 %after_final, %at\n  %address = getelementptr i8, ptr %data, i64 %at\n  %candidate = call ptr @memchr(ptr %address, i32 %wanted, i64 %positions)\n  %missing = icmp eq ptr %candidate, null\n  br i1 %missing, label %absent, label %compare\ncompare:\n  %candidate_integer = ptrtoint ptr %candidate to i64\n  %data_integer = ptrtoint ptr %data to i64\n  %offset = sub i64 %candidate_integer, %data_integer\n  %order = call i32 @memcmp(ptr %candidate, ptr %pattern, i64 %width)\n  %equal = icmp eq i32 %order, 0\n  br i1 %equal, label %found_match, label %advance\nadvance:\n  %next = add nuw i64 %offset, 1\n  br label %search\nfound_empty:\n  br label %found\nfound_match:\n  br label %found\nfound:\n  %index = phi i64 [ %start, %found_empty ], [ %offset, %found_match ]\n  %scalar = insertvalue %UnoVal { i64 1, i64 0 }, i64 %index, 1\n  %result = call %UnoVal @uno_arc_v_some(%UnoVal %scalar)\n  ret %UnoVal %result\nabsent:\n  ret %UnoVal { i64 4, i64 0 }\n}\n\n"
      + "define %UnoVal @uno_bytes_get(%UnoVal %value, %UnoVal %at_value) {\nentry:\n"
      + "  %index = call i64 @uno_as_int(%UnoVal %at_value)\n"
      + "  %length = call i64 @uno_string_len(%UnoVal %value)\n"
      + "  %nonnegative = icmp sge i64 %index, 0\n"
      + "  %below = icmp slt i64 %index, %length\n"
      + "  %valid = and i1 %nonnegative, %below\n"
      + "  br i1 %valid, label %read, label %absent\n"
      + "read:\n"
      + "  %data = call ptr @uno_as_bytes(%UnoVal %value)\n"
      + "  %address = getelementptr i8, ptr %data, i64 %index\n"
      + "  %byte = load i8, ptr %address, align 1\n"
      + "  %unsigned = zext i8 %byte to i64\n"
      + "  %scalar = insertvalue %UnoVal { i64 1, i64 0 }, i64 %unsigned, 1\n"
      + "  %present = call %UnoVal @uno_arc_v_some(%UnoVal %scalar)\n"
      + "  ret %UnoVal %present\n"
      + "absent:\n"
      + "  ret %UnoVal { i64 4, i64 0 }\n}\n\n"
      + "define %UnoVal @uno_bytes_read_u8(%UnoVal %value, %UnoVal %at_value) {\nentry:\n"
      + "  %index = call i64 @uno_as_int(%UnoVal %at_value)\n"
      + "  %length = call i64 @uno_string_len(%UnoVal %value)\n"
      + "  %nonnegative = icmp sge i64 %index, 0\n"
      + "  %below = icmp slt i64 %index, %length\n"
      + "  %valid = and i1 %nonnegative, %below\n"
      + "  br i1 %valid, label %read, label %failed\n"
      + "read:\n"
      + "  %data = call ptr @uno_as_bytes(%UnoVal %value)\n"
      + "  %address = getelementptr i8, ptr %data, i64 %index\n"
      + "  %byte = load i8, ptr %address, align 1\n"
      + "  %unsigned = zext i8 %byte to i64\n"
      + "  %scalar = insertvalue %UnoVal { i64 1, i64 0 }, i64 %unsigned, 1\n"
      + "  %success = call %UnoVal @uno_arc_v_ok(%UnoVal %scalar)\n"
      + "  ret %UnoVal %success\n"
      + "failed:\n"
      + "  %out_of_range = call %UnoVal @OutOfRange_get()\n"
      + "  %error = call %UnoVal @uno_arc_v_err(%UnoVal %out_of_range)\n"
      + "  call void @uno_arc_release(%UnoVal %out_of_range)\n"
      + "  ret %UnoVal %error\n}\n\n"
      + "define %UnoVal @uno_bytes_adopt_malloc_storage(%UnoVal %storage, %UnoVal %initialized, %UnoVal %reservation) {\nentry:\n"
      + "  %result = call %UnoVal @uno_arc_bytes_adopt_malloc_storage(%UnoVal %storage, %UnoVal %initialized, %UnoVal %reservation)\n"
      + "  ret %UnoVal %result\n}\n\n"
      + "define i1 @uno_bytes_valid_utf8(%UnoVal %value) {\nentry:\n"
      + "  %length = call i64 @uno_string_len(%UnoVal %value)\n"
      + "  %bytes = call ptr @uno_as_bytes(%UnoVal %value)\n"
      + "  br label %loop\n"
      + "loop:\n"
      + "  %index = phi i64 [ 0, %entry ], [ %next_index, %sequence_valid ]\n"
      + "  %done = icmp eq i64 %index, %length\n"
      + "  br i1 %done, label %valid, label %read_first\n"
      + "read_first:\n"
      + "  %first_address = getelementptr i8, ptr %bytes, i64 %index\n"
      + "  %first_byte = load i8, ptr %first_address, align 1\n"
      + "  %first = zext i8 %first_byte to i64\n"
      + "  %after_first = add nuw i64 %index, 1\n"
      + "  %ascii = icmp ule i64 %first, 127\n"
      + "  br i1 %ascii, label %ascii_valid, label %classify\n"
      + "ascii_valid:\n"
      + "  %ascii_next = add nuw i64 %index, 1\n"
      + "  br label %sequence_valid\n"
      + "classify:\n"
      + "  %two_low = icmp uge i64 %first, 194\n"
      + "  %two_high = icmp ule i64 %first, 223\n"
      + "  %two = and i1 %two_low, %two_high\n"
      + "  %three_low = icmp uge i64 %first, 224\n"
      + "  %three_high = icmp ule i64 %first, 239\n"
      + "  %three = and i1 %three_low, %three_high\n"
      + "  %four_low = icmp uge i64 %first, 240\n"
      + "  %four_high = icmp ule i64 %first, 244\n"
      + "  %four = and i1 %four_low, %four_high\n"
      + "  %recognized0 = or i1 %two, %three\n"
      + "  %recognized = or i1 %recognized0, %four\n"
      + "  br i1 %recognized, label %prepare, label %invalid\n"
      + "prepare:\n"
      + "  %three_or_four = select i1 %three, i64 2, i64 3\n"
      + "  %continuations = select i1 %two, i64 1, i64 %three_or_four\n"
      + "  %two_seed = and i64 %first, 31\n"
      + "  %three_seed = and i64 %first, 15\n"
      + "  %four_seed = and i64 %first, 7\n"
      + "  %wide_seed = select i1 %three, i64 %three_seed, i64 %four_seed\n"
      + "  %seed = select i1 %two, i64 %two_seed, i64 %wide_seed\n"
      + "  %remaining = sub nuw i64 %length, %after_first\n"
      + "  %enough = icmp ule i64 %continuations, %remaining\n"
      + "  br i1 %enough, label %continuation_loop, label %invalid\n"
      + "continuation_loop:\n"
      + "  %continuation_index = phi i64 [ 0, %prepare ], [ %continuation_next, %continuation_body ]\n"
      + "  %codepoint = phi i64 [ %seed, %prepare ], [ %codepoint_next, %continuation_body ]\n"
      + "  %continuation_done = icmp eq i64 %continuation_index, %continuations\n"
      + "  br i1 %continuation_done, label %validate_codepoint, label %continuation_read\n"
      + "continuation_read:\n"
      + "  %continuation_at = add nuw i64 %after_first, %continuation_index\n"
      + "  %continuation_address = getelementptr i8, ptr %bytes, i64 %continuation_at\n"
      + "  %continuation_byte = load i8, ptr %continuation_address, align 1\n"
      + "  %continuation_prefix = and i8 %continuation_byte, -64\n"
      + "  %continuation_valid = icmp eq i8 %continuation_prefix, -128\n"
      + "  br i1 %continuation_valid, label %continuation_body, label %invalid\n"
      + "continuation_body:\n"
      + "  %continuation_wide = zext i8 %continuation_byte to i64\n"
      + "  %continuation_payload = and i64 %continuation_wide, 63\n"
      + "  %codepoint_shifted = shl i64 %codepoint, 6\n"
      + "  %codepoint_next = or i64 %codepoint_shifted, %continuation_payload\n"
      + "  %continuation_next = add nuw i64 %continuation_index, 1\n"
      + "  br label %continuation_loop\n"
      + "validate_codepoint:\n"
      + "  %three_overlong = icmp ult i64 %codepoint, 2048\n"
      + "  %four_overlong = icmp ult i64 %codepoint, 65536\n"
      + "  %overlong_three = and i1 %three, %three_overlong\n"
      + "  %overlong_four = and i1 %four, %four_overlong\n"
      + "  %overlong = or i1 %overlong_three, %overlong_four\n"
      + "  %too_large = icmp ugt i64 %codepoint, 1114111\n"
      + "  %surrogate_low = icmp uge i64 %codepoint, 55296\n"
      + "  %surrogate_high = icmp ule i64 %codepoint, 57343\n"
      + "  %surrogate = and i1 %surrogate_low, %surrogate_high\n"
      + "  %invalid_codepoint0 = or i1 %overlong, %too_large\n"
      + "  %invalid_codepoint = or i1 %invalid_codepoint0, %surrogate\n"
      + "  br i1 %invalid_codepoint, label %invalid, label %multibyte_valid\n"
      + "multibyte_valid:\n"
      + "  %multibyte_next = add nuw i64 %after_first, %continuations\n"
      + "  br label %sequence_valid\n"
      + "sequence_valid:\n"
      + "  %next_index = phi i64 [ %ascii_next, %ascii_valid ], [ %multibyte_next, %multibyte_valid ]\n"
      + "  br label %loop\n"
      + "valid:\n  ret i1 true\n"
      + "invalid:\n  ret i1 false\n}\n\n"
      + "define %UnoVal @uno_bytes_to_utf8(%UnoVal %value) {\nentry:\n"
      + "  %valid = call i1 @uno_bytes_valid_utf8(%UnoVal %value)\n"
      + "  br i1 %valid, label %present, label %absent\n"
      + "present:\n"
      + "  %result = call %UnoVal @uno_arc_v_some(%UnoVal %value)\n"
      + "  ret %UnoVal %result\n"
      + "absent:\n"
      + "  ret %UnoVal { i64 4, i64 0 }\n}\n\n"
      + "define %UnoVal @uno_rt_ne(%UnoVal %left, %UnoVal %right) {\nentry:\n  %equal = call %UnoVal @uno_rt_eq(%UnoVal %left, %UnoVal %right)\n  %truth = call i1 @uno_as_bool(%UnoVal %equal)\n  %different = xor i1 %truth, true\n  %result = call %UnoVal @uno_v_bool(i1 %different)\n  ret %UnoVal %result\n}\n\n"
      + llvmComparisonDefinition(
        name: "uno_rt_lt",
        integerPredicate: "slt",
        floatPredicate: "olt",
      )
      + llvmComparisonDefinition(
        name: "uno_rt_le",
        integerPredicate: "sle",
        floatPredicate: "ole",
      )
      + llvmComparisonDefinition(
        name: "uno_rt_gt",
        integerPredicate: "sgt",
        floatPredicate: "ogt",
      )
      + llvmComparisonDefinition(
        name: "uno_rt_ge",
        integerPredicate: "sge",
        floatPredicate: "oge",
      )
      + "define %UnoVal @uno_rt_and(%UnoVal %left, %UnoVal %right) {\nentry:\n  %left_truth = call i1 @uno_as_bool(%UnoVal %left)\n  %right_truth = call i1 @uno_as_bool(%UnoVal %right)\n  %truth = and i1 %left_truth, %right_truth\n  %result = call %UnoVal @uno_v_bool(i1 %truth)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_rt_or(%UnoVal %left, %UnoVal %right) {\nentry:\n  %left_truth = call i1 @uno_as_bool(%UnoVal %left)\n  %right_truth = call i1 @uno_as_bool(%UnoVal %right)\n  %truth = or i1 %left_truth, %right_truth\n  %result = call %UnoVal @uno_v_bool(i1 %truth)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_rt_not(%UnoVal %value) {\nentry:\n  %truth = call i1 @uno_as_bool(%UnoVal %value)\n  %inverted = xor i1 %truth, true\n  %result = call %UnoVal @uno_v_bool(i1 %inverted)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_rt_neg(%UnoVal %value) {\nentry:\n  %zero = insertvalue %UnoVal zeroinitializer, i64 1, 0\n  %result = call %UnoVal @uno_rt_sub(%UnoVal %zero, %UnoVal %value)\n  ret %UnoVal %result\n}\n\n"
  }
}

/// Accounted backing for explicit linear C storage. A five-word metadata
/// prefix records charge, capacity, allocation base, payload size, and whether
/// an ownership bitmap follows the aligned payload. Generated C sees only the
/// payload pointer. Every indexed access is checked before C dereferences it.
function runtimeOwnedStorageDefinitions(seed: Int): String {
  if (seed < 0) {
    return ""
  } else {
    return "@uno_managed_bytes = private global i64 0, align 64\n"
      + "@uno_managed_heap_limit_value = private global i64 0, align 64\n"
      + "@uno_tls_worker_depth = private thread_local global i64 0, align 8\n"
      + "@uno_tls_managed_credit = private thread_local global i64 0, align 8\n"
      + "@uno_tls_live_delta = private thread_local global i64 0, align 8\n"
      + "; Freed ARC blocks of exactly 8 * index bytes, linked through their second word.\n"
      + "; They keep their managed charge, so reuse needs no accounting.\n"
      + "@uno_tls_arc_blocks = private thread_local global [41 x ptr] zeroinitializer, align 8\n"
      + "@uno_tls_arc_block_counts = private thread_local global [41 x i64] zeroinitializer, align 8\n"
      + "; Blocks retained per size and thread.\n"
      + "@uno_arc_block_limit = private global i64 256, align 8\n"
      + "@.str.storage.failure = private unnamed_addr constant [34 x i8] c\"owned storage invariant violation\\00\"\n"
      + "@.str.storage.limit_env = private unnamed_addr constant [19 x i8] c\"UNO_MAX_HEAP_BYTES\\00\"\n"
      + "declare ptr @getenv(ptr)\n"
      + "declare void @llvm.memset.p0.i64(ptr, i8, i64, i1 immarg)\n"
      + "declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1 immarg)\n"
      + "declare { i64, i1 } @llvm.umul.with.overflow.i64(i64, i64)\n\n"
      + "declare { i64, i1 } @llvm.uadd.with.overflow.i64(i64, i64)\n\n"
      + "declare { i64, i1 } @llvm.sadd.with.overflow.i64(i64, i64)\n"
      + "declare { i64, i1 } @llvm.ssub.with.overflow.i64(i64, i64)\n"
      + "declare { i64, i1 } @llvm.smul.with.overflow.i64(i64, i64)\n\n"
      + "define i64 @uno_managed_heap_limit() {\nentry:\n"
      + "  %cached = load atomic i64, ptr @uno_managed_heap_limit_value acquire, align 8\n"
      + "  %initialized = icmp ne i64 %cached, 0\n"
      + "  br i1 %initialized, label %cached_value, label %read_environment\n"
      + "cached_value:\n  ret i64 %cached\n"
      + "read_environment:\n"
      + "  %text = call ptr @getenv(ptr @.str.storage.limit_env)\n"
      + "  %unset = icmp eq ptr %text, null\n"
      + "  br i1 %unset, label %default, label %parse\n"
      + "default:\n  br label %publish\n"
      + "parse:\n  br label %digit_loop\n"
      + "digit_loop:\n"
      + "  %at = phi i64 [ 0, %parse ], [ %next_at, %next_digit ]\n"
      + "  %value = phi i64 [ 0, %parse ], [ %next_value, %next_digit ]\n"
      + "  %address = getelementptr i8, ptr %text, i64 %at\n"
      + "  %byte = load i8, ptr %address, align 1\n"
      + "  %ended = icmp eq i8 %byte, 0\n"
      + "  br i1 %ended, label %parsed, label %validate_digit\n"
      + "validate_digit:\n"
      + "  %at_least_zero = icmp uge i8 %byte, 48\n"
      + "  %at_most_nine = icmp ule i8 %byte, 57\n"
      + "  %is_digit = and i1 %at_least_zero, %at_most_nine\n"
      + "  br i1 %is_digit, label %digit, label %failed\n"
      + "digit:\n"
      + "  %times_ten = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %value, i64 10)\n"
      + "  %multiplied = extractvalue { i64, i1 } %times_ten, 0\n"
      + "  %mul_overflow = extractvalue { i64, i1 } %times_ten, 1\n"
      + "  %wide_byte = zext i8 %byte to i64\n"
      + "  %number = sub nuw i64 %wide_byte, 48\n"
      + "  %sum = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %multiplied, i64 %number)\n"
      + "  %next_value = extractvalue { i64, i1 } %sum, 0\n"
      + "  %add_overflow = extractvalue { i64, i1 } %sum, 1\n"
      + "  %overflow = or i1 %mul_overflow, %add_overflow\n"
      + "  br i1 %overflow, label %failed, label %next_digit\n"
      + "next_digit:\n"
      + "  %next_at = add nuw i64 %at, 1\n"
      + "  br label %digit_loop\n"
      + "parsed:\n"
      + "  %empty = icmp eq i64 %at, 0\n"
      + "  %too_small = icmp ult i64 %value, 16\n"
      + "  %invalid = or i1 %empty, %too_small\n"
      + "  br i1 %invalid, label %failed, label %publish\n"
      + "publish:\n"
      + "  %candidate = phi i64 [ 402653184, %default ], [ %value, %parsed ]\n"
      + "  %pair = cmpxchg ptr @uno_managed_heap_limit_value, i64 0, i64 %candidate acq_rel acquire\n"
      + "  %prior_limit = extractvalue { i64, i1 } %pair, 0\n"
      + "  %won = extractvalue { i64, i1 } %pair, 1\n"
      + "  %limit = select i1 %won, i64 %candidate, i64 %prior_limit\n"
      + "  ret i64 %limit\n"
      + "failed:\n  call void @uno_panic(ptr @.str.storage.failure)\n  unreachable\n}\n\n"
      + "define void @uno_tls_batch_begin() {\nentry:\n"
      + "  %d = load i64, ptr @uno_tls_worker_depth, align 8\n"
      + "  %n = add i64 %d, 1\n"
      + "  store i64 %n, ptr @uno_tls_worker_depth, align 8\n"
      + "  ret void\n}\n\n"
      + "; Flush even when an outer batch continues: the program thread runs one lane\n"
      + "; and then waits for the others, which must not be denied its unused budget.\n"
      + "define void @uno_tls_batch_end() {\n"
      + "entry:\n"
      + "  %d = load i64, ptr @uno_tls_worker_depth, align 8\n"
      + "  %n = sub i64 %d, 1\n"
      + "  %unbalanced = icmp slt i64 %n, 0\n"
      + "  %depth = select i1 %unbalanced, i64 0, i64 %n\n"
      + "  store i64 %depth, ptr @uno_tls_worker_depth, align 8\n"
      + "  call void @uno_tls_flush()\n"
      + "  ret void\n"
      + "}\n\n"
      + "; Return everything this thread caches: free retained blocks, then publish its\n"
      + "; unused byte credit and live-object delta to the process totals.\n"
      + "define void @uno_tls_flush() noinline {\n"
      + "entry:\n"
      + "  br label %class_loop\n"
      + "class_loop:\n"
      + "  %class = phi i64 [ 0, %entry ], [ %next_class, %class_done ]\n"
      + "  %freed = phi i64 [ 0, %entry ], [ %class_freed, %class_done ]\n"
      + "  %finished = icmp eq i64 %class, 41\n"
      + "  br i1 %finished, label %publish, label %class_begin\n"
      + "class_begin:\n"
      + "  %head_ptr = getelementptr [41 x ptr], ptr @uno_tls_arc_blocks, i64 0, i64 %class\n"
      + "  %count_ptr = getelementptr [41 x i64], ptr @uno_tls_arc_block_counts, i64 0, i64 %class\n"
      + "  %head = load ptr, ptr %head_ptr, align 8\n"
      + "  store ptr null, ptr %head_ptr, align 8\n"
      + "  store i64 0, ptr %count_ptr, align 8\n"
      + "  %block_bytes = shl i64 %class, 3\n"
      + "  br label %block_loop\n"
      + "block_loop:\n"
      + "  %block = phi ptr [ %head, %class_begin ], [ %next_block, %block_free ]\n"
      + "  %class_freed = phi i64 [ %freed, %class_begin ], [ %block_freed, %block_free ]\n"
      + "  %last = icmp eq ptr %block, null\n"
      + "  br i1 %last, label %class_done, label %block_free\n"
      + "block_free:\n"
      + "  %link_ptr = getelementptr i64, ptr %block, i64 1\n"
      + "  %next_block = load ptr, ptr %link_ptr, align 8\n"
      + "  call void @free(ptr %block)\n"
      + "  %block_freed = add i64 %class_freed, %block_bytes\n"
      + "  br label %block_loop\n"
      + "class_done:\n"
      + "  %next_class = add nuw i64 %class, 1\n"
      + "  br label %class_loop\n"
      + "publish:\n"
      + "  %credit = load i64, ptr @uno_tls_managed_credit, align 8\n"
      + "  store i64 0, ptr @uno_tls_managed_credit, align 8\n"
      + "  %returned = add i64 %credit, %freed\n"
      + "  %prior = atomicrmw sub ptr @uno_managed_bytes, i64 %returned monotonic\n"
      + "  %underflow = icmp ult i64 %prior, %returned\n"
      + "  br i1 %underflow, label %failed, label %publish_live\n"
      + "publish_live:\n"
      + "  %delta = load i64, ptr @uno_tls_live_delta, align 8\n"
      + "  store i64 0, ptr @uno_tls_live_delta, align 8\n"
      + "  %ignored = atomicrmw add ptr @uno_arc_live_objects, i64 %delta monotonic\n"
      + "  ret void\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.storage.failure)\n"
      + "  unreachable\n"
      + "}\n\n"
      + "; Observers of the process totals first publish what this thread holds back.\n"
      + "define i64 @uno_arc_live_objects_now() {\n"
      + "entry:\n"
      + "  call void @uno_tls_flush()\n"
      + "  %live = load atomic i64, ptr @uno_arc_live_objects monotonic, align 8\n"
      + "  ret i64 %live\n"
      + "}\n\n"
      + "define i64 @uno_managed_bytes_now() {\n"
      + "entry:\n"
      + "  call void @uno_tls_flush()\n"
      + "  %bytes = load atomic i64, ptr @uno_managed_bytes monotonic, align 8\n"
      + "  ret i64 %bytes\n"
      + "}\n\n"
      + "; Obtain a charged, uninitialized block for one ARC object. Threads outside a\n"
      + "; batch never retain blocks, so their lists are empty and they always allocate.\n"
      + "define ptr @uno_arc_block_allocate(i64 %bytes) {\n"
      + "entry:\n"
      + "  %small = icmp ule i64 %bytes, 320\n"
      + "  br i1 %small, label %lookup, label %fresh\n"
      + "lookup:\n"
      + "  %class = lshr i64 %bytes, 3\n"
      + "  %head_ptr = getelementptr [41 x ptr], ptr @uno_tls_arc_blocks, i64 0, i64 %class\n"
      + "  %head = load ptr, ptr %head_ptr, align 8\n"
      + "  %empty = icmp eq ptr %head, null\n"
      + "  br i1 %empty, label %fresh, label %reuse\n"
      + "reuse:\n"
      + "  %link_ptr = getelementptr i64, ptr %head, i64 1\n"
      + "  %next = load ptr, ptr %link_ptr, align 8\n"
      + "  store ptr %next, ptr %head_ptr, align 8\n"
      + "  %count_ptr = getelementptr [41 x i64], ptr @uno_tls_arc_block_counts, i64 0, i64 %class\n"
      + "  %count = load i64, ptr %count_ptr, align 8\n"
      + "  %remaining = sub nuw i64 %count, 1\n"
      + "  store i64 %remaining, ptr %count_ptr, align 8\n"
      + "  ret ptr %head\n"
      + "fresh:\n"
      + "  call void @uno_managed_reserve(i64 %bytes)\n"
      + "  %block = call ptr @malloc(i64 %bytes)\n"
      + "  %missing = icmp eq ptr %block, null\n"
      + "  br i1 %missing, label %rollback, label %allocated\n"
      + "allocated:\n"
      + "  ret ptr %block\n"
      + "rollback:\n"
      + "  call void @uno_managed_release(i64 %bytes)\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n"
      + "}\n\n"
      + "; Give back a dead block whose charge equals its allocation size. A retained\n"
      + "; block keeps a zero reference count, so a stale retain still fails loudly.\n"
      + "define void @uno_arc_block_release(ptr %block, i64 %bytes) {\n"
      + "entry:\n"
      + "  %depth = load i64, ptr @uno_tls_worker_depth, align 8\n"
      + "  %batched = icmp ne i64 %depth, 0\n"
      + "  %small = icmp ule i64 %bytes, 320\n"
      + "  %eligible = and i1 %batched, %small\n"
      + "  br i1 %eligible, label %check_room, label %discard\n"
      + "check_room:\n"
      + "  %class = lshr i64 %bytes, 3\n"
      + "  %count_ptr = getelementptr [41 x i64], ptr @uno_tls_arc_block_counts, i64 0, i64 %class\n"
      + "  %count = load i64, ptr %count_ptr, align 8\n"
      + "  %limit = load i64, ptr @uno_arc_block_limit, align 8\n"
      + "  %room = icmp ult i64 %count, %limit\n"
      + "  br i1 %room, label %keep, label %discard\n"
      + "keep:\n"
      + "  %grown = add nuw i64 %count, 1\n"
      + "  store i64 %grown, ptr %count_ptr, align 8\n"
      + "  %head_ptr = getelementptr [41 x ptr], ptr @uno_tls_arc_blocks, i64 0, i64 %class\n"
      + "  %head = load ptr, ptr %head_ptr, align 8\n"
      + "  store i64 0, ptr %block, align 8\n"
      + "  %link_ptr = getelementptr i64, ptr %block, i64 1\n"
      + "  store ptr %head, ptr %link_ptr, align 8\n"
      + "  store ptr %block, ptr %head_ptr, align 8\n"
      + "  ret void\n"
      + "discard:\n"
      + "  call void @free(ptr %block)\n"
      + "  call void @uno_managed_release(i64 %bytes)\n"
      + "  ret void\n"
      + "}\n\n"
      + "; Objects allocated inside a batch start thread-confined (rc >= 1 << 62). Every\n"
      + "; runtime path that hands a managed value to another thread first converts it\n"
      + "; with uno_arc_mark_mt. The managed program thread stays in one batch from here\n"
      + "; until uno_arc_unconfine_thread.\n"
      + "define void @uno_arc_confine_thread() {\n"
      + "entry:\n"
      + "  call void @uno_tls_batch_begin()\n"
      + "  ret void\n"
      + "}\n\n"
      + "define void @uno_arc_unconfine_thread() {\n"
      + "entry:\n"
      + "  call void @uno_tls_batch_end()\n"
      + "  ret void\n"
      + "}\n\n"
      + "; The companion C calls this before main when a sanitizer is active, because\n"
      + "; the sanitizer must observe every free.\n"
      + "define void @uno_arc_disable_block_reuse() {\n"
      + "entry:\n"
      + "  store i64 0, ptr @uno_arc_block_limit, align 8\n"
      + "  ret void\n"
      + "}\n\n"
      + "define i64 @uno_arc_initial_refcount() {\n"
      + "entry:\n"
      + "  %depth = load i64, ptr @uno_tls_worker_depth, align 8\n"
      + "  %batched = icmp ne i64 %depth, 0\n"
      + "  %rc = select i1 %batched, i64 4611686018427387905, i64 1\n"
      + "  ret i64 %rc\n"
      + "}\n\n"
      + "define void @uno_arc_live_inc() {\nentry:\n"
      + "  %d = load i64, ptr @uno_tls_worker_depth, align 8\n"
      + "  %batched = icmp ne i64 %d, 0\n"
      + "  br i1 %batched, label %local, label %global\n"
      + "local:\n"
      + "  %v = load i64, ptr @uno_tls_live_delta, align 8\n"
      + "  %nv = add i64 %v, 1\n"
      + "  store i64 %nv, ptr @uno_tls_live_delta, align 8\n"
      + "  ret void\n"
      + "global:\n"
      + "  %ignored = atomicrmw add ptr @uno_arc_live_objects, i64 1 monotonic\n"
      + "  ret void\n}\n\n"
      + "define void @uno_arc_live_dec() {\nentry:\n"
      + "  %d = load i64, ptr @uno_tls_worker_depth, align 8\n"
      + "  %batched = icmp ne i64 %d, 0\n"
      + "  br i1 %batched, label %local, label %global\n"
      + "local:\n"
      + "  %v = load i64, ptr @uno_tls_live_delta, align 8\n"
      + "  %nv = sub i64 %v, 1\n"
      + "  store i64 %nv, ptr @uno_tls_live_delta, align 8\n"
      + "  ret void\n"
      + "global:\n"
      + "  %ignored = atomicrmw sub ptr @uno_arc_live_objects, i64 1 monotonic\n"
      + "  ret void\n}\n\n"
      + "; Admit bytes only when the total stays within the limit. The total never\n"
      + "; includes a rejected request, so concurrent requests cannot fail each other.\n"
      + "define i1 @uno_managed_try_reserve(i64 %bytes) {\n"
      + "entry:\n"
      + "  %limit = call i64 @uno_managed_heap_limit()\n"
      + "  %initial = load atomic i64, ptr @uno_managed_bytes monotonic, align 8\n"
      + "  br label %attempt\n"
      + "attempt:\n"
      + "  %used = phi i64 [ %initial, %entry ], [ %observed, %exchange ]\n"
      + "  %total = add i64 %used, %bytes\n"
      + "  %wrapped = icmp ult i64 %total, %used\n"
      + "  %too_large = icmp ugt i64 %total, %limit\n"
      + "  %rejected = or i1 %wrapped, %too_large\n"
      + "  br i1 %rejected, label %denied, label %exchange\n"
      + "exchange:\n"
      + "  %pair = cmpxchg weak ptr @uno_managed_bytes, i64 %used, i64 %total monotonic monotonic\n"
      + "  %observed = extractvalue { i64, i1 } %pair, 0\n"
      + "  %stored = extractvalue { i64, i1 } %pair, 1\n"
      + "  br i1 %stored, label %admitted, label %attempt\n"
      + "admitted:\n"
      + "  ret i1 true\n"
      + "denied:\n"
      + "  ret i1 false\n"
      + "}\n\n"
      + "define void @uno_managed_reserve(i64 %bytes) {\n"
      + "entry:\n"
      + "  %depth = load i64, ptr @uno_tls_worker_depth, align 8\n"
      + "  %batched = icmp ne i64 %depth, 0\n"
      + "  br i1 %batched, label %tls_check, label %exact_reserve\n"
      + "tls_check:\n"
      + "  %credit = load i64, ptr @uno_tls_managed_credit, align 8\n"
      + "  %enough = icmp ule i64 %bytes, %credit\n"
      + "  br i1 %enough, label %tls_hit, label %tls_refill\n"
      + "tls_hit:\n"
      + "  %rem = sub nuw i64 %credit, %bytes\n"
      + "  store i64 %rem, ptr @uno_tls_managed_credit, align 8\n"
      + "  ret void\n"
      + "tls_refill:\n"
      + "  %want_chunk = icmp ult i64 %bytes, 65536\n"
      + "  %chunk = select i1 %want_chunk, i64 65536, i64 %bytes\n"
      + "  %refilled = call i1 @uno_managed_try_reserve(i64 %chunk)\n"
      + "  br i1 %refilled, label %tls_refill_ok, label %tls_refill_denied\n"
      + "tls_refill_ok:\n"
      + "  %extra = sub nuw i64 %chunk, %bytes\n"
      + "  %new_credit = add i64 %credit, %extra\n"
      + "  store i64 %new_credit, ptr @uno_tls_managed_credit, align 8\n"
      + "  ret void\n"
      + "tls_refill_denied:\n"
      + "  call void @uno_tls_flush()\n"
      + "  br label %exact_reserve\n"
      + "exact_reserve:\n"
      + "  %reserved = call i1 @uno_managed_try_reserve(i64 %bytes)\n"
      + "  br i1 %reserved, label %done, label %failed\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.storage.failure)\n"
      + "  unreachable\n"
      + "done:\n"
      + "  ret void\n"
      + "}\n\n"
      + "define void @uno_managed_release(i64 %bytes) {\nentry:\n"
      + "  %depth = load i64, ptr @uno_tls_worker_depth, align 8\n"
      + "  %batched = icmp ne i64 %depth, 0\n"
      + "  br i1 %batched, label %tls_rel, label %global_rel\n"
      + "tls_rel:\n"
      + "  %credit = load i64, ptr @uno_tls_managed_credit, align 8\n"
      + "  %next = add i64 %credit, %bytes\n"
      + "  %wrap = icmp ult i64 %next, %credit\n"
      + "  br i1 %wrap, label %global_rel, label %tls_check_cap\n"
      + "tls_check_cap:\n"
      + "  %keep = icmp ule i64 %next, 131072\n"
      + "  br i1 %keep, label %tls_store, label %tls_return\n"
      + "tls_store:\n"
      + "  store i64 %next, ptr @uno_tls_managed_credit, align 8\n"
      + "  ret void\n"
      + "tls_return:\n"
      + "  %excess = sub nuw i64 %next, 65536\n"
      + "  store i64 65536, ptr @uno_tls_managed_credit, align 8\n"
      + "  %eprior = atomicrmw sub ptr @uno_managed_bytes, i64 %excess monotonic\n"
      + "  %eunder = icmp ult i64 %eprior, %excess\n"
      + "  br i1 %eunder, label %failed, label %done\n"
      + "global_rel:\n"
      + "  %prior = atomicrmw sub ptr @uno_managed_bytes, i64 %bytes monotonic\n"
      + "  %underflow = icmp ult i64 %prior, %bytes\n"
      + "  br i1 %underflow, label %failed, label %done\n"
      + "done:\n  ret void\nfailed:\n  call void @uno_panic(ptr @.str.storage.failure)\n  unreachable\n}\n\n"
      + "define ptr @uno_owned_storage_allocate(i64 %element_size, i64 %alignment, i64 %capacity, i1 %tracked) {\nentry:\n"
      + "  %negative = icmp slt i64 %capacity, 0\n"
      + "  %zero_size = icmp eq i64 %element_size, 0\n"
      + "  %zero_align = icmp eq i64 %alignment, 0\n"
      + "  %align_minus_one = sub i64 %alignment, 1\n"
      + "  %align_bits = and i64 %alignment, %align_minus_one\n"
      + "  %not_power_two = icmp ne i64 %align_bits, 0\n"
      + "  %invalid0 = or i1 %negative, %zero_size\n"
      + "  %invalid1 = or i1 %invalid0, %zero_align\n"
      + "  %invalid = or i1 %invalid1, %not_power_two\n"
      + "  br i1 %invalid, label %failed, label %size\n"
      + "size:\n"
      + "  %product = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %element_size, i64 %capacity)\n"
      + "  %payload_bytes = extractvalue { i64, i1 } %product, 0\n"
      + "  %overflow = extractvalue { i64, i1 } %product, 1\n"
      + "  %bitmap_bytes = select i1 %tracked, i64 %capacity, i64 0\n"
      + "  %content_sum = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %payload_bytes, i64 %bitmap_bytes)\n"
      + "  %content_bytes = extractvalue { i64, i1 } %content_sum, 0\n"
      + "  %content_overflow = extractvalue { i64, i1 } %content_sum, 1\n"
      + "  %header_sum = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %content_bytes, i64 40)\n"
      + "  %with_header = extractvalue { i64, i1 } %header_sum, 0\n"
      + "  %header_overflow = extractvalue { i64, i1 } %header_sum, 1\n"
      + "  %total_sum = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %with_header, i64 %align_minus_one)\n"
      + "  %total = extractvalue { i64, i1 } %total_sum, 0\n"
      + "  %padding_overflow = extractvalue { i64, i1 } %total_sum, 1\n"
      + "  %total_overflow0 = or i1 %content_overflow, %header_overflow\n"
      + "  %total_overflow = or i1 %total_overflow0, %padding_overflow\n"
      + "  %bad_size = or i1 %overflow, %total_overflow\n"
      + "  br i1 %bad_size, label %failed, label %reserve\n"
      + "reserve:\n"
      + "  call void @uno_managed_reserve(i64 %total)\n"
      + "  br label %allocate\n"
      + "allocate:\n"
      + "  %header = call ptr @malloc(i64 %total)\n"
      + "  %missing = icmp eq ptr %header, null\n"
      + "  br i1 %missing, label %oom_rollback, label %initialize\n"
      + "oom_rollback:\n"
      + "  call void @uno_managed_release(i64 %total)\n"
      + "  br label %failed\n"
      + "initialize:\n"
      + "  %base_address = ptrtoint ptr %header to i64\n"
      + "  %after_header = add nuw i64 %base_address, 40\n"
      + "  %rounding = add nuw i64 %after_header, %align_minus_one\n"
      + "  %align_mask = xor i64 %align_minus_one, -1\n"
      + "  %payload_address = and i64 %rounding, %align_mask\n"
      + "  %payload = inttoptr i64 %payload_address to ptr\n"
      + "  %metadata = getelementptr i8, ptr %payload, i64 -40\n"
      + "  store i64 %total, ptr %metadata, align 8\n"
      + "  %capacity_ptr = getelementptr i64, ptr %metadata, i64 1\n"
      + "  store i64 %capacity, ptr %capacity_ptr, align 8\n"
      + "  %base_ptr = getelementptr i64, ptr %metadata, i64 2\n"
      + "  store i64 %base_address, ptr %base_ptr, align 8\n"
      + "  %payload_size_ptr = getelementptr i64, ptr %metadata, i64 3\n"
      + "  store i64 %payload_bytes, ptr %payload_size_ptr, align 8\n"
      + "  %tracked_ptr = getelementptr i64, ptr %metadata, i64 4\n"
      + "  %tracked_word = zext i1 %tracked to i64\n"
      + "  store i64 %tracked_word, ptr %tracked_ptr, align 8\n"
      + "  call void @llvm.memset.p0.i64(ptr %payload, i8 0, i64 %content_bytes, i1 false)\n"
      + "  ret ptr %payload\n"
      + "failed:\n  call void @uno_panic(ptr @.str.storage.failure)\n  unreachable\n}\n\n"
      + "define i64 @uno_owned_storage_capacity(ptr %payload) {\nentry:\n"
      + "  %missing = icmp eq ptr %payload, null\n  br i1 %missing, label %failed, label %read\n"
      + "read:\n  %header = getelementptr i8, ptr %payload, i64 -40\n"
      + "  %capacity_ptr = getelementptr i64, ptr %header, i64 1\n"
      + "  %capacity = load i64, ptr %capacity_ptr, align 8\n  ret i64 %capacity\n"
      + "failed:\n  call void @uno_panic(ptr @.str.storage.failure)\n  unreachable\n}\n\n"
      + "define void @uno_owned_storage_check_index(ptr %payload, i64 %index) {\nentry:\n"
      + "  %capacity = call i64 @uno_owned_storage_capacity(ptr %payload)\n"
      + "  %nonnegative = icmp sge i64 %index, 0\n  %below = icmp slt i64 %index, %capacity\n"
      + "  %valid = and i1 %nonnegative, %below\n  br i1 %valid, label %done, label %failed\n"
      + "done:\n  ret void\nfailed:\n  call void @uno_panic(ptr @.str.storage.failure)\n  unreachable\n}\n\n"
      + "define ptr @uno_owned_storage_bitmap(ptr %payload) {\nentry:\n"
      + "  %header = getelementptr i8, ptr %payload, i64 -40\n"
      + "  %tracked_ptr = getelementptr i64, ptr %header, i64 4\n"
      + "  %tracked = load i64, ptr %tracked_ptr, align 8\n"
      + "  %valid = icmp eq i64 %tracked, 1\n"
      + "  br i1 %valid, label %locate, label %failed\n"
      + "locate:\n"
      + "  %payload_size_ptr = getelementptr i64, ptr %header, i64 3\n"
      + "  %payload_bytes = load i64, ptr %payload_size_ptr, align 8\n"
      + "  %bitmap = getelementptr i8, ptr %payload, i64 %payload_bytes\n"
      + "  ret ptr %bitmap\n"
      + "failed:\n  call void @uno_panic(ptr @.str.storage.failure)\n  unreachable\n}\n\n"
      + "define void @uno_owned_storage_claim_slot(ptr %payload, i64 %index) {\nentry:\n"
      + "  call void @uno_owned_storage_check_index(ptr %payload, i64 %index)\n"
      + "  %bitmap = call ptr @uno_owned_storage_bitmap(ptr %payload)\n"
      + "  %slot = getelementptr i8, ptr %bitmap, i64 %index\n"
      + "  %old = atomicrmw xchg ptr %slot, i8 1 acq_rel\n"
      + "  %empty = icmp eq i8 %old, 0\n"
      + "  br i1 %empty, label %done, label %failed\n"
      + "done:\n  ret void\nfailed:\n  call void @uno_panic(ptr @.str.storage.failure)\n  unreachable\n}\n\n"
      + "define void @uno_owned_storage_take_slot(ptr %payload, i64 %index) {\nentry:\n"
      + "  call void @uno_owned_storage_check_index(ptr %payload, i64 %index)\n"
      + "  %bitmap = call ptr @uno_owned_storage_bitmap(ptr %payload)\n"
      + "  %slot = getelementptr i8, ptr %bitmap, i64 %index\n"
      + "  %old = atomicrmw xchg ptr %slot, i8 0 acq_rel\n"
      + "  %occupied = icmp eq i8 %old, 1\n"
      + "  br i1 %occupied, label %done, label %failed\n"
      + "done:\n  ret void\nfailed:\n  call void @uno_panic(ptr @.str.storage.failure)\n  unreachable\n}\n\n"
      + "define void @uno_owned_storage_require_empty(ptr %payload) {\nentry:\n"
      + "  %capacity = call i64 @uno_owned_storage_capacity(ptr %payload)\n"
      + "  %bitmap = call ptr @uno_owned_storage_bitmap(ptr %payload)\n"
      + "  br label %loop\nloop:\n"
      + "  %index = phi i64 [ 0, %entry ], [ %next, %body ]\n"
      + "  %done = icmp eq i64 %index, %capacity\n"
      + "  br i1 %done, label %finish, label %body\n"
      + "body:\n  %slot = getelementptr i8, ptr %bitmap, i64 %index\n"
      + "  %occupied = load atomic i8, ptr %slot acquire, align 1\n"
      + "  %empty = icmp eq i8 %occupied, 0\n"
      + "  %next = add nuw i64 %index, 1\n"
      + "  br i1 %empty, label %loop, label %failed\n"
      + "finish:\n  ret void\nfailed:\n  call void @uno_panic(ptr @.str.storage.failure)\n  unreachable\n}\n\n"
      + "define void @uno_owned_storage_release(ptr %payload) {\nentry:\n"
      + "  %missing = icmp eq ptr %payload, null\n  br i1 %missing, label %failed, label %release\n"
      + "release:\n  %header = getelementptr i8, ptr %payload, i64 -40\n"
      + "  %bytes = load i64, ptr %header, align 8\n"
      + "  %base_ptr = getelementptr i64, ptr %header, i64 2\n"
      + "  %base_address = load i64, ptr %base_ptr, align 8\n"
      + "  %base = inttoptr i64 %base_address to ptr\n"
      + "  call void @uno_managed_release(i64 %bytes)\n  br label %free_storage\n"
      + "free_storage:\n  call void @free(ptr %base)\n  ret void\n"
      + "failed:\n  call void @uno_panic(ptr @.str.storage.failure)\n  unreachable\n}\n\n"
  }
}

/// Sole public heap-value ABI. These entry points deliberately keep the
/// historical symbol spellings used by lowered Uno and generated POSIX
/// adapters, but every value they publish has the ARC layout below. There is
/// no legacy representation behind these names.
function runtimeInternalFastWrappers(seed: Int): String {
  if (seed < 0) {
    return ""
  }
  // Thread-confined objects carry counts at or above 1 << 62 and are owned by
  // the current thread, so their non-final transitions are a plain load and
  // store, exactly as in `uno_arc_retain_header`/`uno_arc_release_header`.
  // Immortal (-1), shared (0 < rc < 1 << 62) and final releases stay out of line.
  return "define internal void @uno_arc_retain_fast(%UnoVal %value) alwaysinline {\nentry:\n"
    + "  %tag = extractvalue %UnoVal %value, 0\n"
    + "  %private_managed = icmp eq i64 %tag, 13\n"
    + "  %low_tag = and i64 %tag, 255\n"
    + "  %list_managed = icmp eq i64 %low_tag, 14\n"
    + "  %managed = or i1 %private_managed, %list_managed\n"
    + "  br i1 %managed, label %object, label %done\n"
    + "object:\n"
    + "  %payload = extractvalue %UnoVal %value, 1\n"
    + "  %header = inttoptr i64 %payload to ptr\n"
    + "  %old = load atomic i64, ptr %header monotonic, align 8\n"
    + "  %is_st = icmp sge i64 %old, 4611686018427387904\n"
    + "  br i1 %is_st, label %st_inc, label %slow\n"
    + "st_inc:\n"
    + "  %st_next = add i64 %old, 1\n"
    + "  store i64 %st_next, ptr %header, align 8\n"
    + "  ret void\n"
    + "slow:\n"
    + "  tail call void @uno_arc_retain_header(ptr %header)\n"
    + "  ret void\n"
    + "done:\n"
    + "  ret void\n}\n\n"
    + "define internal void @uno_arc_release_fast(%UnoVal %value) alwaysinline {\nentry:\n"
    + "  %tag = extractvalue %UnoVal %value, 0\n"
    + "  %private_managed = icmp eq i64 %tag, 13\n"
    + "  %low_tag = and i64 %tag, 255\n"
    + "  %list_managed = icmp eq i64 %low_tag, 14\n"
    + "  %managed = or i1 %private_managed, %list_managed\n"
    + "  br i1 %managed, label %object, label %done\n"
    + "object:\n"
    + "  %payload = extractvalue %UnoVal %value, 1\n"
    + "  %header = inttoptr i64 %payload to ptr\n"
    + "  %old = load atomic i64, ptr %header acquire, align 8\n"
    + "  %st_shared = icmp sgt i64 %old, 4611686018427387905\n"
    + "  br i1 %st_shared, label %st_dec, label %slow\n"
    + "st_dec:\n"
    + "  %st_next = sub i64 %old, 1\n"
    + "  store i64 %st_next, ptr %header, align 8\n"
    + "  ret void\n"
    + "slow:\n"
    + "  tail call void @uno_arc_release_header(ptr %header)\n"
    + "  ret void\n"
    + "done:\n"
    + "  ret void\n}\n\n"
    + "define internal void @uno_arc_release_slot_fast(ptr %slot) inlinehint {\nentry:\n"
    + "  %value = load %UnoVal, ptr %slot, align 8\n"
    + "  call void @uno_arc_release_fast(%UnoVal %value)\n"
    + "  ret void\n}\n\n"
    + "; Borrow one field of a value whose static type fixes its constructor. The caller\n"
    + "; keeps %value alive and retains the field before it lets %value go.\n"
    + "define internal %UnoVal @uno_named_field_at(%UnoVal %value, i64 %index) alwaysinline {\nentry:\n"
    + "  %payload = extractvalue %UnoVal %value, 1\n"
    + "  %header = inttoptr i64 %payload to ptr\n"
    + "  %fields = getelementptr %UnoArcNamed, ptr %header, i64 1\n"
    + "  %slot = getelementptr %UnoVal, ptr %fields, i64 %index\n"
    + "  %field = load %UnoVal, ptr %slot, align 8\n"
    + "  ret %UnoVal %field\n}\n\n"
    + "; Claim a named object of exactly %child_count fields that only this owner\n"
    + "; can reach. The claimed block is dead: its count is zero, its fields belong to\n"
    + "; the caller, and it stays allocated and counted until it is rebuilt or dropped.\n"
    + "; Null leaves the value and its count unchanged, so a shared value can still be\n"
    + "; read before its owner is released. Shared, immortal (-1) and dead counts never\n"
    + "; equal either unique count.\n"
    + "define internal ptr @uno_arc_named_try_reuse(%UnoVal %value, i64 %child_count) alwaysinline {\nentry:\n"
    + "  %tag = extractvalue %UnoVal %value, 0\n"
    + "  %managed = icmp eq i64 %tag, 13\n"
    + "  br i1 %managed, label %object, label %shared\n"
    + "object:\n"
    + "  %payload = extractvalue %UnoVal %value, 1\n"
    + "  %header = inttoptr i64 %payload to ptr\n"
    + "  %count = load atomic i64, ptr %header acquire, align 8\n"
    + "  %unique_mt = icmp eq i64 %count, 1\n"
    + "  %unique_st = icmp eq i64 %count, 4611686018427387905\n"
    + "  %unique = or i1 %unique_mt, %unique_st\n"
    + "  br i1 %unique, label %layout, label %shared\n"
    + "layout:\n"
    + "  %kind_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 0, i32 1\n"
    + "  %kind = load i64, ptr %kind_ptr, align 8\n"
    + "  %named = icmp eq i64 %kind, 4\n"
    + "  br i1 %named, label %arity, label %shared\n"
    + "arity:\n"
    + "  %stored_count_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 2\n"
    + "  %stored_count = load i64, ptr %stored_count_ptr, align 8\n"
    + "  %same_count = icmp eq i64 %stored_count, %child_count\n"
    + "  br i1 %same_count, label %claim, label %shared\n"
    + "claim:\n"
    + "  store i64 0, ptr %header, align 8\n"
    + "  ret ptr %header\n"
    + "shared:\n"
    + "  ret ptr null\n}\n\n"
    + "define internal void @uno_arc_named_drop_reuse_slot(ptr %slot) alwaysinline {\nentry:\n"
    + "  %block = load ptr, ptr %slot, align 8\n"
    + "  %empty = icmp eq ptr %block, null\n"
    + "  br i1 %empty, label %done, label %drop\n"
    + "drop:\n"
    + "  call void @uno_arc_named_drop_reuse(ptr %block)\n"
    + "  ret void\n"
    + "done:\n"
    + "  ret void\n}\n\n"
    + "; Some, Ok and Err are always wrapper objects: their constructor names are\n"
    + "; reserved, so a semantic tag decides the pattern without comparing names.\n"
    + "define internal i1 @uno_is_wrapper_fast(%UnoVal %value, i64 %wanted) alwaysinline {\nentry:\n"
    + "  %tag = extractvalue %UnoVal %value, 0\n"
    + "  %managed = icmp eq i64 %tag, 13\n"
    + "  br i1 %managed, label %object, label %no\n"
    + "object:\n"
    + "  %payload = extractvalue %UnoVal %value, 1\n"
    + "  %header = inttoptr i64 %payload to ptr\n"
    + "  %kind_ptr = getelementptr %UnoArcWrapper, ptr %header, i64 0, i32 0, i32 1\n"
    + "  %kind = load i64, ptr %kind_ptr, align 8\n"
    + "  %wrapper = icmp eq i64 %kind, 3\n"
    + "  br i1 %wrapper, label %compare, label %no\n"
    + "compare:\n"
    + "  %semantic_ptr = getelementptr %UnoArcWrapper, ptr %header, i64 0, i32 1\n"
    + "  %semantic = load i64, ptr %semantic_ptr, align 8\n"
    + "  %matched = icmp eq i64 %semantic, %wanted\n"
    + "  ret i1 %matched\n"
    + "no:\n"
    + "  ret i1 false\n}\n\n"
    + "; The child of a value that uno_is_wrapper_fast already accepted.\n"
    + "define internal %UnoVal @uno_wrapper_child_fast(%UnoVal %value) alwaysinline {\nentry:\n"
    + "  %payload = extractvalue %UnoVal %value, 1\n"
    + "  %header = inttoptr i64 %payload to ptr\n"
    + "  %child_ptr = getelementptr %UnoArcWrapper, ptr %header, i64 0, i32 2\n"
    + "  %child = load %UnoVal, ptr %child_ptr, align 8\n"
    + "  call void @uno_arc_retain_fast(%UnoVal %child)\n"
    + "  ret %UnoVal %child\n}\n\n"
    + "define internal %UnoVal @uno_fast_eq(%UnoVal %left, %UnoVal %right) inlinehint {\nentry:\n"
    + "  %lt = extractvalue %UnoVal %left, 0\n"
    + "  %rt = extractvalue %UnoVal %right, 0\n"
    + "  %same_tag = icmp eq i64 %lt, %rt\n"
    + "  %is_scalar = icmp ule i64 %lt, 2\n"
    + "  %fast = and i1 %same_tag, %is_scalar\n"
    + "  br i1 %fast, label %scalar, label %slow\n"
    + "scalar:\n"
    + "  %lp = extractvalue %UnoVal %left, 1\n"
    + "  %rp = extractvalue %UnoVal %right, 1\n"
    + "  %eq = icmp eq i64 %lp, %rp\n"
    + "  %ext = zext i1 %eq to i64\n"
    + "  %res = insertvalue %UnoVal { i64 2, i64 0 }, i64 %ext, 1\n"
    + "  ret %UnoVal %res\n"
    + "slow:\n"
    + "  %sres = call %UnoVal @uno_rt_eq(%UnoVal %left, %UnoVal %right)\n"
    + "  ret %UnoVal %sres\n}\n\n"
    + "define internal %UnoVal @uno_fast_ne(%UnoVal %left, %UnoVal %right) inlinehint {\nentry:\n"
    + "  %lt = extractvalue %UnoVal %left, 0\n"
    + "  %rt = extractvalue %UnoVal %right, 0\n"
    + "  %same_tag = icmp eq i64 %lt, %rt\n"
    + "  %is_scalar = icmp ule i64 %lt, 2\n"
    + "  %fast = and i1 %same_tag, %is_scalar\n"
    + "  br i1 %fast, label %scalar, label %slow\n"
    + "scalar:\n"
    + "  %lp = extractvalue %UnoVal %left, 1\n"
    + "  %rp = extractvalue %UnoVal %right, 1\n"
    + "  %ne = icmp ne i64 %lp, %rp\n"
    + "  %ext = zext i1 %ne to i64\n"
    + "  %res = insertvalue %UnoVal { i64 2, i64 0 }, i64 %ext, 1\n"
    + "  ret %UnoVal %res\n"
    + "slow:\n"
    + "  %sres = call %UnoVal @uno_rt_ne(%UnoVal %left, %UnoVal %right)\n"
    + "  ret %UnoVal %sres\n}\n\n"
    + "define internal %UnoVal @uno_fast_lt(%UnoVal %left, %UnoVal %right) inlinehint {\nentry:\n"
    + "  %lt = extractvalue %UnoVal %left, 0\n"
    + "  %rt = extractvalue %UnoVal %right, 0\n"
    + "  %li = icmp eq i64 %lt, 1\n"
    + "  %ri = icmp eq i64 %rt, 1\n"
    + "  %fast = and i1 %li, %ri\n"
    + "  br i1 %fast, label %int_cmp, label %slow\n"
    + "int_cmp:\n"
    + "  %lp = extractvalue %UnoVal %left, 1\n"
    + "  %rp = extractvalue %UnoVal %right, 1\n"
    + "  %c = icmp slt i64 %lp, %rp\n"
    + "  %ext = zext i1 %c to i64\n"
    + "  %res = insertvalue %UnoVal { i64 2, i64 0 }, i64 %ext, 1\n"
    + "  ret %UnoVal %res\n"
    + "slow:\n"
    + "  %sres = call %UnoVal @uno_rt_lt(%UnoVal %left, %UnoVal %right)\n"
    + "  ret %UnoVal %sres\n}\n\n"
    + "define internal %UnoVal @uno_fast_le(%UnoVal %left, %UnoVal %right) inlinehint {\nentry:\n"
    + "  %lt = extractvalue %UnoVal %left, 0\n"
    + "  %rt = extractvalue %UnoVal %right, 0\n"
    + "  %li = icmp eq i64 %lt, 1\n"
    + "  %ri = icmp eq i64 %rt, 1\n"
    + "  %fast = and i1 %li, %ri\n"
    + "  br i1 %fast, label %int_cmp, label %slow\n"
    + "int_cmp:\n"
    + "  %lp = extractvalue %UnoVal %left, 1\n"
    + "  %rp = extractvalue %UnoVal %right, 1\n"
    + "  %c = icmp sle i64 %lp, %rp\n"
    + "  %ext = zext i1 %c to i64\n"
    + "  %res = insertvalue %UnoVal { i64 2, i64 0 }, i64 %ext, 1\n"
    + "  ret %UnoVal %res\n"
    + "slow:\n"
    + "  %sres = call %UnoVal @uno_rt_le(%UnoVal %left, %UnoVal %right)\n"
    + "  ret %UnoVal %sres\n}\n\n"
    + "define internal %UnoVal @uno_fast_gt(%UnoVal %left, %UnoVal %right) inlinehint {\nentry:\n"
    + "  %lt = extractvalue %UnoVal %left, 0\n"
    + "  %rt = extractvalue %UnoVal %right, 0\n"
    + "  %li = icmp eq i64 %lt, 1\n"
    + "  %ri = icmp eq i64 %rt, 1\n"
    + "  %fast = and i1 %li, %ri\n"
    + "  br i1 %fast, label %int_cmp, label %slow\n"
    + "int_cmp:\n"
    + "  %lp = extractvalue %UnoVal %left, 1\n"
    + "  %rp = extractvalue %UnoVal %right, 1\n"
    + "  %c = icmp sgt i64 %lp, %rp\n"
    + "  %ext = zext i1 %c to i64\n"
    + "  %res = insertvalue %UnoVal { i64 2, i64 0 }, i64 %ext, 1\n"
    + "  ret %UnoVal %res\n"
    + "slow:\n"
    + "  %sres = call %UnoVal @uno_rt_gt(%UnoVal %left, %UnoVal %right)\n"
    + "  ret %UnoVal %sres\n}\n\n"
    + "define internal %UnoVal @uno_fast_ge(%UnoVal %left, %UnoVal %right) inlinehint {\nentry:\n"
    + "  %lt = extractvalue %UnoVal %left, 0\n"
    + "  %rt = extractvalue %UnoVal %right, 0\n"
    + "  %li = icmp eq i64 %lt, 1\n"
    + "  %ri = icmp eq i64 %rt, 1\n"
    + "  %fast = and i1 %li, %ri\n"
    + "  br i1 %fast, label %int_cmp, label %slow\n"
    + "int_cmp:\n"
    + "  %lp = extractvalue %UnoVal %left, 1\n"
    + "  %rp = extractvalue %UnoVal %right, 1\n"
    + "  %c = icmp sge i64 %lp, %rp\n"
    + "  %ext = zext i1 %c to i64\n"
    + "  %res = insertvalue %UnoVal { i64 2, i64 0 }, i64 %ext, 1\n"
    + "  ret %UnoVal %res\n"
    + "slow:\n"
    + "  %sres = call %UnoVal @uno_rt_ge(%UnoVal %left, %UnoVal %right)\n"
    + "  ret %UnoVal %sres\n}\n\n"
}

function runtimePublicArcDefinitions(seed: Int): String {
  if (seed < 0) {
    return ""
  } else {
    let =builder0 = textBuilder.create(maximumBytes: 9007199254740990, firstAllocationBytes: 4096)
    let =builder1 = appendBuilder(builder: builder0, text: ""
      + "declare i32 @snprintf(ptr, i64, ptr, ...)\ndeclare i64 @strlen(ptr)\ndeclare void @abort()\n"
      + "define %UnoVal @uno_v_str(ptr %source, i64 %length) {\nentry:\n"
      + "  %negative = icmp slt i64 %length, 0\n"
      + "  br i1 %negative, label %failed, label %empty_check\n"
      + "empty_check:\n"
      + "  %empty = icmp eq i64 %length, 0\n"
      + "  br i1 %empty, label %return_empty, label %allocate\n"
      + "return_empty:\n"
      + "  %empty_payload = ptrtoint ptr @.uno.arc.empty.string to i64\n"
      + "  %empty_tagged = insertvalue %UnoVal zeroinitializer, i64 13, 0\n"
      + "  %empty_value = insertvalue %UnoVal %empty_tagged, i64 %empty_payload, 1\n"
      + "  ret %UnoVal %empty_value\n"
      + "allocate:\n"
      + "  %header = call ptr @uno_arc_string_allocate_root_storage(i64 %length, i64 -1, i64 0, i64 2, i64 0)\n"
      + "  %data_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 6\n"
      + "  %data = load ptr, ptr %data_ptr, align 8\n"
      + "  %has_bytes = icmp sgt i64 %length, 0\n"
      + "  %source_present = icmp ne ptr %source, null\n"
      + "  %copy = and i1 %has_bytes, %source_present\n"
      + "  br i1 %copy, label %copy_bytes, label %zero_check\n"
      + "copy_bytes:\n"
      + "  call void @llvm.memcpy.p0.p0.i64(ptr %data, ptr %source, i64 %length, i1 false)\n"
      + "  br label %publish\n"
      + "zero_check:\n"
      + "  br i1 %has_bytes, label %zero_bytes, label %publish\n"
      + "zero_bytes:\n"
      + "  call void @llvm.memset.p0.i64(ptr %data, i8 0, i64 %length, i1 false)\n"
      + "  br label %publish\n"
      + "publish:\n"
      + "  %value = call %UnoVal @uno_arc_string_publish_root(ptr %header)\n"
      + "  ret %UnoVal %value\n"
      + "failed:\n  call void @uno_panic(ptr @.str.arc.alloc)\n  unreachable\n}\n\n"
      + "define ptr @uno_arc_string_header(%UnoVal %value) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %value, 0\n"
      + "  %managed = icmp eq i64 %tag, 13\n"
      + "  br i1 %managed, label %object, label %failed\n"
      + "object:\n"
      + "  %payload = extractvalue %UnoVal %value, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoObjectHeader, ptr %header, i64 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %valid = icmp eq i64 %kind, 2\n"
      + "  br i1 %valid, label %done, label %failed\n"
      + "done:\n  ret ptr %header\n"
      + "failed:\n  call void @uno_panic(ptr @.str.arc.alloc)\n  unreachable\n}\n\n"
      + "define ptr @uno_as_bytes(%UnoVal %value) {\nentry:\n"
      + "  %header = call ptr @uno_arc_string_header(%UnoVal %value)\n"
      + "  %data_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 6\n"
      + "  %data = load ptr, ptr %data_ptr, align 8\n"
      + "  ret ptr %data\n}\n\n"
      + "define ptr @uno_as_cstr(%UnoVal %value) {\nentry:\n"
      + "  %data = call ptr @uno_as_bytes(%UnoVal %value)\n"
      + "  ret ptr %data\n}\n\n"
      + "define i64 @uno_string_len(%UnoVal %value) {\nentry:\n"
      + "  %header = call ptr @uno_arc_string_header(%UnoVal %value)\n"
      + "  %length_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 1\n"
      + "  %length = load i64, ptr %length_ptr, align 8\n"
      + "  ret i64 %length\n}\n\n"
      + "define %UnoVal @uno_string_concat(%UnoVal %left, %UnoVal %right) {\nentry:\n"
      + "  %left_header = call ptr @uno_arc_string_header(%UnoVal %left)\n"
      + "  %right_header = call ptr @uno_arc_string_header(%UnoVal %right)\n"
      + "  %left_len_ptr = getelementptr %UnoArcString, ptr %left_header, i64 0, i32 1\n"
      + "  %left_length = load i64, ptr %left_len_ptr, align 8\n"
      + "  %right_len_ptr = getelementptr %UnoArcString, ptr %right_header, i64 0, i32 1\n"
      + "  %right_length = load i64, ptr %right_len_ptr, align 8\n"
      + "  %left_empty = icmp eq i64 %left_length, 0\n"
      + "  br i1 %left_empty, label %return_right, label %right_empty_check\n"
      + "return_right:\n"
      + "  call void @uno_arc_retain(%UnoVal %right)\n"
      + "  ret %UnoVal %right\n"
      + "right_empty_check:\n"
      + "  %right_empty = icmp eq i64 %right_length, 0\n"
      + "  br i1 %right_empty, label %return_left, label %size\n"
      + "return_left:\n"
      + "  call void @uno_arc_retain(%UnoVal %left)\n"
      + "  ret %UnoVal %left\n"
      + "size:\n"
      + "  %sum = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %left_length, i64 %right_length)\n"
      + "  %length = extractvalue { i64, i1 } %sum, 0\n"
      + "  %overflow = extractvalue { i64, i1 } %sum, 1\n"
      + "  br i1 %overflow, label %failed, label %allocate\n"
      + "allocate:\n"
      + "  %left_flags_ptr = getelementptr %UnoArcString, ptr %left_header, i64 0, i32 3\n"
      + "  %left_flags = load i64, ptr %left_flags_ptr, align 8\n"
      + "  %right_flags_ptr = getelementptr %UnoArcString, ptr %right_header, i64 0, i32 3\n"
      + "  %right_flags = load i64, ptr %right_flags_ptr, align 8\n"
      + "  %both_flags = and i64 %left_flags, %right_flags\n"
      + "  %ascii_bit = and i64 %both_flags, 1\n"
      + "  %is_ascii = icmp ne i64 %ascii_bit, 0\n"
      + "  %cp_count = select i1 %is_ascii, i64 %length, i64 -1\n"
      + "  %utf8_state = select i1 %is_ascii, i64 1, i64 0\n"
      + "  %out_flags = select i1 %is_ascii, i64 3, i64 2\n"
      + "  %header = call ptr @uno_arc_string_allocate_root_storage(i64 %length, i64 %cp_count, i64 %utf8_state, i64 %out_flags, i64 0)\n"
      + "  %data_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 6\n"
      + "  %data = load ptr, ptr %data_ptr, align 8\n"
      + "  %left_data_ptr = getelementptr %UnoArcString, ptr %left_header, i64 0, i32 6\n"
      + "  %left_data = load ptr, ptr %left_data_ptr, align 8\n"
      + "  %right_data_ptr = getelementptr %UnoArcString, ptr %right_header, i64 0, i32 6\n"
      + "  %right_data = load ptr, ptr %right_data_ptr, align 8\n"
      + "  call void @llvm.memcpy.p0.p0.i64(ptr %data, ptr %left_data, i64 %left_length, i1 false)\n"
      + "  %right_target = getelementptr i8, ptr %data, i64 %left_length\n"
      + "  call void @llvm.memcpy.p0.p0.i64(ptr %right_target, ptr %right_data, i64 %right_length, i1 false)\n"
      + "  %value = call %UnoVal @uno_arc_string_publish_root(ptr %header)\n"
      + "  ret %UnoVal %value\n"
      + "failed:\n  call void @uno_panic(ptr @.str.arc.alloc)\n  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_named_allocate_dynamic(ptr %name, i64 %semantic_tag, ptr %fields, ptr %children, i64 %count, i1 %sized) {\nentry:\n"
      + "  %name_missing = icmp eq ptr %name, null\n"
      + "  %negative = icmp slt i64 %count, 0\n"
      + "  %has_items = icmp sgt i64 %count, 0\n"
      + "  %fields_missing = icmp eq ptr %fields, null\n"
      + "  %children_missing = icmp eq ptr %children, null\n"
      + "  %missing_fields = and i1 %has_items, %fields_missing\n"
      + "  %missing_children = and i1 %has_items, %children_missing\n"
      + "  %is_adt = icmp eq i64 %semantic_tag, 9\n"
      + "  %is_record = icmp eq i64 %semantic_tag, 10\n"
      + "  %semantic_valid = or i1 %is_adt, %is_record\n"
      + "  %invalid0 = or i1 %name_missing, %negative\n"
      + "  %invalid1 = or i1 %missing_fields, %missing_children\n"
      + "  %invalid2 = or i1 %invalid0, %invalid1\n"
      + "  %semantic_invalid = xor i1 %semantic_valid, true\n"
      + "  %invalid = or i1 %invalid2, %semantic_invalid\n"
      + "  br i1 %invalid, label %failed, label %size\n"
      + "size:\n"
      + "  %metadata = ptrtoint ptr getelementptr (%UnoArcNamed, ptr null, i64 1) to i64\n"
      + "  %schema_bytes = ptrtoint ptr getelementptr (%UnoArcSchema, ptr null, i64 1) to i64\n"
      + "  %child_size = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %count, i64 16)\n"
      + "  %child_bytes = extractvalue { i64, i1 } %child_size, 0\n"
      + "  %child_overflow = extractvalue { i64, i1 } %child_size, 1\n"
      + "  %field_width = ptrtoint ptr getelementptr (%UnoArcField, ptr null, i64 1) to i64\n"
      + "  %field_size = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %count, i64 %field_width)\n"
      + "  %field_bytes = extractvalue { i64, i1 } %field_size, 0\n"
      + "  %field_overflow = extractvalue { i64, i1 } %field_size, 1\n"
      + "  %base0 = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %metadata, i64 %child_bytes)\n"
      + "  %base = extractvalue { i64, i1 } %base0, 0\n"
      + "  %base_overflow = extractvalue { i64, i1 } %base0, 1\n"
      + "  %with_schema0 = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %base, i64 %schema_bytes)\n"
      + "  %with_schema = extractvalue { i64, i1 } %with_schema0, 0\n"
      + "  %schema_overflow = extractvalue { i64, i1 } %with_schema0, 1\n"
      + "  %total0 = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %with_schema, i64 %field_bytes)\n"
      + "  %total = extractvalue { i64, i1 } %total0, 0\n"
      + "  %total_overflow = extractvalue { i64, i1 } %total0, 1\n"
      + "  %overflow0 = or i1 %child_overflow, %field_overflow\n"
      + "  %overflow1 = or i1 %base_overflow, %schema_overflow\n"
      + "  %overflow2 = or i1 %overflow0, %overflow1\n"
      + "  %overflow = or i1 %overflow2, %total_overflow\n"
    )
    let =builder2 = appendBuilder(builder: builder1, text: ""
      + "  br i1 %overflow, label %failed, label %reserve\n"
      + "reserve:\n"
      + "  call void @uno_managed_reserve(i64 %total)\n"
      + "  %header = call ptr @malloc(i64 %total)\n"
      + "  %missing = icmp eq ptr %header, null\n"
      + "  br i1 %missing, label %rollback, label %initialize\n"
      + "initialize:\n"
      + "  %refcount_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 0, i32 0\n"
      + "  %init_rc = call i64 @uno_arc_initial_refcount()\n  store atomic i64 %init_rc, ptr %refcount_ptr monotonic, align 8\n"
      + "  %kind_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 0, i32 1\n"
      + "  store i64 4, ptr %kind_ptr, align 8\n"
      + "  %charge_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 0, i32 2\n"
      + "  store i64 %total, ptr %charge_ptr, align 8\n"
      + "  %stored_count_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 2\n"
      + "  store i64 %count, ptr %stored_count_ptr, align 8\n"
      + "  %stored_children = getelementptr %UnoArcNamed, ptr %header, i64 1\n"
      + "  %schema_address = getelementptr i8, ptr %stored_children, i64 %child_bytes\n"
      + "  %stored_fields = getelementptr %UnoArcSchema, ptr %schema_address, i64 1\n"
      + "  %schema_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 1\n"
      + "  store ptr %schema_address, ptr %schema_ptr, align 8\n"
      + "  %schema_name = getelementptr %UnoArcSchema, ptr %schema_address, i64 0, i32 0\n"
      + "  store ptr %name, ptr %schema_name, align 8\n"
      + "  %schema_tag = getelementptr %UnoArcSchema, ptr %schema_address, i64 0, i32 1\n"
      + "  store i64 %semantic_tag, ptr %schema_tag, align 8\n"
      + "  %schema_count = getelementptr %UnoArcSchema, ptr %schema_address, i64 0, i32 2\n"
      + "  store i64 %count, ptr %schema_count, align 8\n"
      + "  %schema_fields = getelementptr %UnoArcSchema, ptr %schema_address, i64 0, i32 3\n"
      + "  store ptr %stored_fields, ptr %schema_fields, align 8\n"
      + "  br label %copy_loop\n"
      + "copy_loop:\n"
      + "  %index = phi i64 [ 0, %initialize ], [ %next, %store_field ]\n"
      + "  %copied = icmp eq i64 %index, %count\n"
      + "  br i1 %copied, label %publish, label %copy_body\n"
      + "copy_body:\n"
      + "  %source_child_slot = getelementptr %UnoVal, ptr %children, i64 %index\n"
      + "  %child = load %UnoVal, ptr %source_child_slot, align 8\n"
      + "  call void @uno_arc_retain(%UnoVal %child)\n"
      + "  %target_child_slot = getelementptr %UnoVal, ptr %stored_children, i64 %index\n"
      + "  store %UnoVal %child, ptr %target_child_slot, align 8\n"
      + "  %c_field_slot = getelementptr ptr, ptr %fields, i64 %index\n"
      + "  %sized_field_slot = getelementptr %UnoArcField, ptr %fields, i64 %index\n"
      + "  %source_field_slot = select i1 %sized, ptr %sized_field_slot, ptr %c_field_slot\n"
      + "  %field = load ptr, ptr %source_field_slot, align 8\n"
      + "  %field_missing = icmp eq ptr %field, null\n"
      + "  br i1 %field_missing, label %failed_after_allocate, label %field_length\n"
      + "field_length:\n"
      + "  br i1 %sized, label %load_length, label %c_length\n"
      + "load_length:\n"
      + "  %length_slot = getelementptr %UnoArcField, ptr %sized_field_slot, i64 0, i32 1\n"
      + "  %sized_length = load i64, ptr %length_slot, align 8\n"
      + "  br label %store_field\n"
      + "c_length:\n"
      + "  %c_length_value = call i64 @strlen(ptr %field)\n"
      + "  br label %store_field\n"
      + "store_field:\n"
      + "  %length = phi i64 [ %sized_length, %load_length ], [ %c_length_value, %c_length ]\n"
      + "  %target_field_slot = getelementptr %UnoArcField, ptr %stored_fields, i64 %index\n"
      + "  %field_data = insertvalue %UnoArcField poison, ptr %field, 0\n"
      + "  %field_label = insertvalue %UnoArcField %field_data, i64 %length, 1\n"
      + "  store %UnoArcField %field_label, ptr %target_field_slot, align 8\n"
      + "  %next = add nuw i64 %index, 1\n"
      + "  br label %copy_loop\n"
      + "publish:\n"
      + "  call void @uno_arc_live_inc()\n"
      + "  %payload = ptrtoint ptr %header to i64\n"
      + "  %tagged = insertvalue %UnoVal zeroinitializer, i64 13, 0\n"
      + "  %value = insertvalue %UnoVal %tagged, i64 %payload, 1\n"
      + "  ret %UnoVal %value\n"
      + "failed_after_allocate:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n"
      + "rollback:\n"
      + "  call void @uno_managed_release(i64 %total)\n"
      + "  br label %failed\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_v_adt0(ptr %name) {\nentry:\n"
      + "  %r = call %UnoVal @uno_arc_named_allocate_dynamic(ptr %name, i64 9, ptr null, ptr null, i64 0, i1 false)\n"
      + "  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_v_adt1(ptr %name, %UnoVal %child) {\nentry:\n"
      + "  %fields = alloca [1 x ptr], align 8\n"
      + "  %children = alloca [1 x %UnoVal], align 8\n"
      + "  store ptr @.str.arc.value, ptr %fields, align 8\n"
      + "  store %UnoVal %child, ptr %children, align 8\n"
      + "  %r = call %UnoVal @uno_arc_named_allocate_dynamic(ptr %name, i64 9, ptr %fields, ptr %children, i64 1, i1 false)\n"
      + "  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_v_rec(ptr %name, ptr %fields, ptr %children, i64 %count) {\nentry:\n"
      + "  %r = call %UnoVal @uno_arc_named_allocate_dynamic(ptr %name, i64 10, ptr %fields, ptr %children, i64 %count, i1 false)\n"
      + "  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_v_rec_sized(ptr %name, ptr %fields, ptr %children, i64 %count) {\nentry:\n"
      + "  %r = call %UnoVal @uno_arc_named_allocate_dynamic(ptr %name, i64 10, ptr %fields, ptr %children, i64 %count, i1 true)\n"
      + "  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_v_some(%UnoVal %child) {\nentry:\n  %r = call %UnoVal @uno_arc_v_some(%UnoVal %child)\n  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_v_ok(%UnoVal %child) {\nentry:\n  %r = call %UnoVal @uno_arc_v_ok(%UnoVal %child)\n  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_v_err(%UnoVal %child) {\nentry:\n  %r = call %UnoVal @uno_arc_v_err(%UnoVal %child)\n  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_v_some_owned(%UnoVal %child) {\nentry:\n  %r = call %UnoVal @uno_arc_wrapper_allocate_owned(i64 5, %UnoVal %child)\n  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_v_ok_owned(%UnoVal %child) {\nentry:\n  %r = call %UnoVal @uno_arc_wrapper_allocate_owned(i64 6, %UnoVal %child)\n  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_v_err_owned(%UnoVal %child) {\nentry:\n  %r = call %UnoVal @uno_arc_wrapper_allocate_owned(i64 7, %UnoVal %child)\n  ret %UnoVal %r\n}\n\n"
      + "define i1 @uno_option_is_some(%UnoVal %value) {\nentry:\n  %r = call i1 @uno_arc_option_is_some(%UnoVal %value)\n  ret i1 %r\n}\n\n"
      + "define %UnoVal @uno_option_unwrap(%UnoVal %value) {\nentry:\n  %r = call %UnoVal @uno_arc_option_unwrap(%UnoVal %value)\n  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_option_flatten(%UnoVal %value) {\nentry:\n  %r = call %UnoVal @uno_arc_option_flatten(%UnoVal %value)\n  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_field(%UnoVal %base, ptr %name) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %base, 0\n"
      + "  %managed = icmp eq i64 %tag, 13\n"
      + "  %name_missing = icmp eq ptr %name, null\n"
      + "  %name_present = xor i1 %name_missing, true\n"
      + "  %valid = and i1 %managed, %name_present\n"
      + "  br i1 %valid, label %classify, label %absent\n"
      + "classify:\n"
      + "  %payload = extractvalue %UnoVal %base, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoObjectHeader, ptr %header, i64 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %wrapper = icmp eq i64 %kind, 3\n"
      + "  br i1 %wrapper, label %wrapper_field, label %named_check\n"
      + "wrapper_field:\n"
      + "  %wrapper_order = call i32 @strcmp(ptr %name, ptr @.str.arc.value)\n"
      + "  %wrapper_match = icmp eq i32 %wrapper_order, 0\n"
      + "  br i1 %wrapper_match, label %wrapper_value, label %absent\n"
      + "wrapper_value:\n"
      + "  %wrapper_result = call %UnoVal @uno_arc_wrapper_project(%UnoVal %base)\n"
      + "  ret %UnoVal %wrapper_result\n"
      + "named_check:\n"
      + "  %named = icmp eq i64 %kind, 4\n"
      + "  br i1 %named, label %named_field, label %absent\n"
      + "named_field:\n"
      + "  %index = call i64 @uno_arc_named_field_index(%UnoVal %base, ptr %name)\n"
      + "  %found = icmp sge i64 %index, 0\n"
      + "  br i1 %found, label %named_value, label %absent\n"
      + "named_value:\n"
      + "  %named_result = call %UnoVal @uno_arc_named_project(%UnoVal %base, i64 %index)\n"
      + "  ret %UnoVal %named_result\n"
      + "absent:\n"
      + "  ret %UnoVal { i64 4, i64 0 }\n}\n\n"
      + "; Field projection with a per-unit, per-label slot hint. The hint is only a\n"
      + "; guess: it is used after the schema label at that slot is proven equal to\n"
      + "; the wanted label, so a stale, racing or foreign-type hint falls back to the\n"
      + "; full label scan and can never select a different field.\n"
      + "define %UnoVal @uno_field_cached(%UnoVal %base, ptr %name, i64 %name_length, ptr %cache) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %base, 0\n"
      + "  %managed = icmp eq i64 %tag, 13\n"
      + "  br i1 %managed, label %classify, label %generic\n"
      + "classify:\n"
      + "  %payload = extractvalue %UnoVal %base, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoObjectHeader, ptr %header, i64 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %named = icmp eq i64 %kind, 4\n"
      + "  br i1 %named, label %hinted, label %generic\n"
      + "hinted:\n"
      + "  %schema_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 1\n"
      + "  %schema = load ptr, ptr %schema_ptr, align 8\n"
      + "  %schema_count_ptr = getelementptr %UnoArcSchema, ptr %schema, i64 0, i32 2\n"
      + "  %schema_count = load i64, ptr %schema_count_ptr, align 8\n"
      + "  %child_count_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 2\n"
      + "  %child_count = load i64, ptr %child_count_ptr, align 8\n"
      + "  %hint = load atomic i64, ptr %cache monotonic, align 8\n"
      + "  %hint_in_schema = icmp ult i64 %hint, %schema_count\n"
      + "  %hint_in_children = icmp ult i64 %hint, %child_count\n"
      + "  %hint_valid = and i1 %hint_in_schema, %hint_in_children\n"
      + "  br i1 %hint_valid, label %check_hint, label %scan\n"
      + "check_hint:\n"
      + "  %fields_ptr = getelementptr %UnoArcSchema, ptr %schema, i64 0, i32 3\n"
      + "  %fields = load ptr, ptr %fields_ptr, align 8\n"
      + "  %field_slot = getelementptr %UnoArcField, ptr %fields, i64 %hint\n"
      + "  %label = load %UnoArcField, ptr %field_slot, align 8\n"
      + "  %label_ptr = extractvalue %UnoArcField %label, 0\n"
      + "  %label_length = extractvalue %UnoArcField %label, 1\n"
      + "  %same_ptr = icmp eq ptr %label_ptr, %name\n"
      + "  %same_length = icmp eq i64 %label_length, %name_length\n"
      + "  %fast_hit = and i1 %same_ptr, %same_length\n"
      + "  br i1 %fast_hit, label %hit, label %compare_hint\n"
      + "compare_hint:\n"
      + "  %equal = call i1 @uno_arc_field_equal(ptr %label_ptr, i64 %label_length, ptr %name, i64 %name_length)\n"
      + "  br i1 %equal, label %hit, label %scan\n"
      + "hit:\n"
      + "  %children = getelementptr %UnoArcNamed, ptr %header, i64 1\n"
      + "  %slot = getelementptr %UnoVal, ptr %children, i64 %hint\n"
      + "  %child = load %UnoVal, ptr %slot, align 8\n"
      + "  call void @uno_arc_retain_fast(%UnoVal %child)\n"
      + "  ret %UnoVal %child\n"
      + "scan:\n"
      + "  %index = call i64 @uno_arc_named_field_index_sized(%UnoVal %base, ptr %name, i64 %name_length)\n"
      + "  %found = icmp sge i64 %index, 0\n"
      + "  br i1 %found, label %remember, label %absent\n"
      + "remember:\n"
      + "  store atomic i64 %index, ptr %cache monotonic, align 8\n"
      + "  %projected = call %UnoVal @uno_arc_named_project(%UnoVal %base, i64 %index)\n"
      + "  ret %UnoVal %projected\n"
      + "generic:\n"
      + "  %general = call %UnoVal @uno_field(%UnoVal %base, ptr %name)\n"
      + "  ret %UnoVal %general\n"
      + "absent:\n"
      + "  ret %UnoVal { i64 4, i64 0 }\n}\n\n"
      + "define %UnoVal @uno_optional_field(%UnoVal %option, ptr %name) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %option, 0\n"
      + "  %none = icmp eq i64 %tag, 4\n"
      + "  br i1 %none, label %absent, label %unwrap\n"
      + "unwrap:\n"
      + "  %payload = call %UnoVal @uno_arc_option_unwrap(%UnoVal %option)\n"
      + "  %field = call %UnoVal @uno_field(%UnoVal %payload, ptr %name)\n"
      + "  call void @uno_arc_release(%UnoVal %payload)\n"
      + "  %result = call %UnoVal @uno_arc_option_flatten(%UnoVal %field)\n"
      + "  call void @uno_arc_release(%UnoVal %field)\n"
      + "  ret %UnoVal %result\n"
      + "absent:\n"
      + "  ret %UnoVal { i64 4, i64 0 }\n}\n\n"
    )
    let =builder3 = appendBuilder(builder: builder2, text: ""
      + "define i1 @uno_is_tag(%UnoVal %value, ptr %name) {\nentry:\n"
      + "  %missing = icmp eq ptr %name, null\n"
      + "  br i1 %missing, label %no, label %classify_tag\n"
      + "classify_tag:\n"
      + "  %tag = extractvalue %UnoVal %value, 0\n"
      + "  %is_none = icmp eq i64 %tag, 4\n"
      + "  br i1 %is_none, label %none_name, label %managed_check\n"
      + "none_name:\n"
      + "  %none_order = call i32 @strcmp(ptr %name, ptr @.str.arc.none)\n"
      + "  %asks_none = icmp eq i32 %none_order, 0\n"
      + "  ret i1 %asks_none\n"
      + "managed_check:\n"
      + "  %managed = icmp eq i64 %tag, 13\n"
      + "  br i1 %managed, label %classify, label %no\n"
      + "classify:\n"
      + "  %payload = extractvalue %UnoVal %value, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoObjectHeader, ptr %header, i64 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %wrapper = icmp eq i64 %kind, 3\n"
      + "  br i1 %wrapper, label %wrapper_tag, label %named_check\n"
      + "wrapper_tag:\n"
      + "  %semantic_ptr = getelementptr %UnoArcWrapper, ptr %header, i64 0, i32 1\n"
      + "  %semantic = load i64, ptr %semantic_ptr, align 8\n"
      + "  %some = icmp eq i64 %semantic, 5\n"
      + "  %ok = icmp eq i64 %semantic, 6\n"
      + "  %some_name = select i1 %some, ptr @.str.arc.some, ptr @.str.arc.err\n"
      + "  %wrapper_name = select i1 %ok, ptr @.str.arc.ok, ptr %some_name\n"
      + "  %wrapper_order = call i32 @strcmp(ptr %name, ptr %wrapper_name)\n"
      + "  %wrapper_match = icmp eq i32 %wrapper_order, 0\n"
      + "  ret i1 %wrapper_match\n"
      + "named_check:\n"
      + "  %named = icmp eq i64 %kind, 4\n"
      + "  br i1 %named, label %named_tag, label %no\n"
      + "named_tag:\n"
      + "  %schema_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 1\n"
      + "  %schema = load ptr, ptr %schema_ptr, align 8\n"
      + "  %constructor_ptr = getelementptr %UnoArcSchema, ptr %schema, i64 0, i32 0\n"
      + "  %constructor = load ptr, ptr %constructor_ptr, align 8\n"
      + "  %same_constructor = icmp eq ptr %name, %constructor\n"
      + "  br i1 %same_constructor, label %yes, label %named_compare\n"
      + "named_compare:\n"
      + "  %named_order = call i32 @strcmp(ptr %name, ptr %constructor)\n"
      + "  %named_match = icmp eq i32 %named_order, 0\n"
      + "  ret i1 %named_match\n"
      + "yes:\n  ret i1 true\n"
      + "no:\n  ret i1 false\n}\n\n"
      + "define i1 @uno_tag_has_arity(%UnoVal %value, i64 %expected) {\nentry:\n"
      + "  %nonnegative = icmp sge i64 %expected, 0\n"
      + "  %tag = extractvalue %UnoVal %value, 0\n"
      + "  %none = icmp eq i64 %tag, 4\n"
      + "  br i1 %none, label %none_value, label %managed_check\n"
      + "none_value:\n"
      + "  %none_arity = icmp eq i64 %expected, 0\n"
      + "  %none_valid = and i1 %nonnegative, %none_arity\n"
      + "  ret i1 %none_valid\n"
      + "managed_check:\n"
      + "  %managed = icmp eq i64 %tag, 13\n"
      + "  br i1 %managed, label %classify, label %no\n"
      + "classify:\n"
      + "  %payload = extractvalue %UnoVal %value, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoObjectHeader, ptr %header, i64 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %wrapper = icmp eq i64 %kind, 3\n"
      + "  br i1 %wrapper, label %wrapper_value, label %named_check\n"
      + "wrapper_value:\n"
      + "  %wrapper_arity = icmp eq i64 %expected, 1\n"
      + "  %wrapper_valid = and i1 %nonnegative, %wrapper_arity\n"
      + "  ret i1 %wrapper_valid\n"
      + "named_check:\n"
      + "  %named = icmp eq i64 %kind, 4\n"
      + "  br i1 %named, label %named_value, label %no\n"
      + "named_value:\n"
      + "  %count_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 2\n"
      + "  %count = load i64, ptr %count_ptr, align 8\n"
      + "  %named_arity = icmp eq i64 %count, %expected\n"
      + "  %named_valid = and i1 %nonnegative, %named_arity\n"
      + "  ret i1 %named_valid\n"
      + "no:\n  ret i1 false\n}\n\n"
      + "define %UnoVal @uno_tag_arg(%UnoVal %value, i64 %index) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %value, 0\n"
      + "  %managed = icmp eq i64 %tag, 13\n"
      + "  br i1 %managed, label %classify, label %list_check\n"
      + "classify:\n"
      + "  %payload = extractvalue %UnoVal %value, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoObjectHeader, ptr %header, i64 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %wrapper = icmp eq i64 %kind, 3\n"
      + "  %zero = icmp eq i64 %index, 0\n"
      + "  %wrapper_valid = and i1 %wrapper, %zero\n"
      + "  br i1 %wrapper_valid, label %wrapper_value, label %named_check\n"
      + "wrapper_value:\n"
      + "  %wrapper_result = call %UnoVal @uno_arc_wrapper_project(%UnoVal %value)\n"
      + "  ret %UnoVal %wrapper_result\n"
      + "named_check:\n"
      + "  %named = icmp eq i64 %kind, 4\n"
      + "  br i1 %named, label %named_bounds, label %list_check\n"
      + "named_bounds:\n"
      + "  %count_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 2\n"
      + "  %count = load i64, ptr %count_ptr, align 8\n"
      + "  %nonnegative = icmp sge i64 %index, 0\n"
      + "  %below = icmp slt i64 %index, %count\n"
      + "  %in_bounds = and i1 %nonnegative, %below\n"
      + "  br i1 %in_bounds, label %named_value, label %absent\n"
      + "named_value:\n"
      + "  %named_result = call %UnoVal @uno_arc_named_project(%UnoVal %value, i64 %index)\n"
      + "  ret %UnoVal %named_result\n"
      + "list_check:\n"
      + "  %low_tag = and i64 %tag, 255\n"
      + "  %list = icmp eq i64 %low_tag, 14\n"
      + "  br i1 %list, label %list_bounds, label %absent\n"
      + "list_bounds:\n"
      + "  %length = call i64 @uno_arc_list_length(%UnoVal %value)\n"
      + "  %list_nonnegative = icmp sge i64 %index, 0\n"
      + "  %list_below = icmp slt i64 %index, %length\n"
      + "  %list_in_bounds = and i1 %list_nonnegative, %list_below\n"
      + "  br i1 %list_in_bounds, label %list_value, label %absent\n"
      + "list_value:\n"
      + "  %list_result = call %UnoVal @uno_arc_list_project(%UnoVal %value, i64 %index)\n"
      + "  ret %UnoVal %list_result\n"
      + "absent:\n"
      + "  ret %UnoVal { i64 4, i64 0 }\n}\n\n"
      + "define %UnoVal @uno_dict_get(%UnoVal %dictionary, %UnoVal %wanted) {\nentry:\n"
      + "  %entries_index = call i64 @uno_arc_named_field_index(%UnoVal %dictionary, ptr @.str.arc.entries)\n"
      + "  %has_entries = icmp sge i64 %entries_index, 0\n"
      + "  br i1 %has_entries, label %load_entries, label %absent\n"
      + "load_entries:\n"
      + "  %entries = call %UnoVal @uno_arc_named_project(%UnoVal %dictionary, i64 %entries_index)\n"
      + "  %length = call i64 @uno_arc_list_length(%UnoVal %entries)\n"
      + "  br label %loop\n"
    )
    let =builder4 = appendBuilder(builder: builder3, text: ""
      + "loop:\n"
      + "  %index = phi i64 [ 0, %load_entries ], [ %next, %miss ]\n"
      + "  %done = icmp eq i64 %index, %length\n"
      + "  br i1 %done, label %release_absent, label %body\n"
      + "body:\n"
      + "  %entry_value = call %UnoVal @uno_arc_list_project(%UnoVal %entries, i64 %index)\n"
      + "  %key_index = call i64 @uno_arc_named_field_index(%UnoVal %entry_value, ptr @.str.arc.key)\n"
      + "  %key_found = icmp sge i64 %key_index, 0\n"
      + "  br i1 %key_found, label %compare, label %bad_entry\n"
      + "compare:\n"
      + "  %entry_key = call %UnoVal @uno_arc_named_project(%UnoVal %entry_value, i64 %key_index)\n"
      + "  %equal = call i1 @uno_arc_value_equal(%UnoVal %entry_key, %UnoVal %wanted)\n"
      + "  call void @uno_arc_release(%UnoVal %entry_key)\n"
      + "  br i1 %equal, label %found, label %miss\n"
      + "miss:\n"
      + "  call void @uno_arc_release(%UnoVal %entry_value)\n"
      + "  %next = add nuw i64 %index, 1\n"
      + "  br label %loop\n"
      + "found:\n"
      + "  %value_index = call i64 @uno_arc_named_field_index(%UnoVal %entry_value, ptr @.str.arc.value)\n"
      + "  %value_found = icmp sge i64 %value_index, 0\n"
      + "  br i1 %value_found, label %wrap, label %bad_entry\n"
      + "wrap:\n"
      + "  %value = call %UnoVal @uno_arc_named_project(%UnoVal %entry_value, i64 %value_index)\n"
      + "  %result = call %UnoVal @uno_arc_v_some(%UnoVal %value)\n"
      + "  call void @uno_arc_release(%UnoVal %value)\n"
      + "  call void @uno_arc_release(%UnoVal %entry_value)\n"
      + "  call void @uno_arc_release(%UnoVal %entries)\n"
      + "  ret %UnoVal %result\n"
      + "release_absent:\n"
      + "  call void @uno_arc_release(%UnoVal %entries)\n"
      + "  br label %absent\n"
      + "absent:\n"
      + "  ret %UnoVal { i64 4, i64 0 }\n"
      + "bad_entry:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define internal i64 @uno_record_key_index(%UnoVal %base, %UnoVal %key) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %key, 0\n"
      + "  switch i64 %tag, label %absent [ i64 1, label %integer i64 13, label %string ]\n"
      + "integer:\n"
      + "  %buffer = alloca [21 x i8], align 1\n"
      + "  %number = extractvalue %UnoVal %key, 1\n"
      + "  %printed = call i32 (ptr, i64, ptr, ...) @snprintf(ptr %buffer, i64 21, ptr @.str.inspect.int_format, i64 %number)\n"
      + "  %integer_length = sext i32 %printed to i64\n"
      + "  br label %lookup\n"
      + "string:\n"
      + "  %text = call ptr @uno_as_bytes(%UnoVal %key)\n"
      + "  %length = call i64 @uno_string_len(%UnoVal %key)\n"
      + "  br label %lookup\n"
      + "lookup:\n"
      + "  %wanted = phi ptr [ %buffer, %integer ], [ %text, %string ]\n"
      + "  %wanted_length = phi i64 [ %integer_length, %integer ], [ %length, %string ]\n"
      + "  %index = call i64 @uno_arc_named_field_index_sized(%UnoVal %base, ptr %wanted, i64 %wanted_length)\n"
      + "  ret i64 %index\n"
      + "absent:\n"
      + "  ret i64 -1\n}\n\n"
      + "define %UnoVal @uno_record_has(%UnoVal %base, %UnoVal %key) {\nentry:\n"
      + "  %index = call i64 @uno_record_key_index(%UnoVal %base, %UnoVal %key)\n"
      + "  %found = icmp sge i64 %index, 0\n"
      + "  %result = call %UnoVal @uno_v_bool(i1 %found)\n"
      + "  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_record_get(%UnoVal %base, %UnoVal %key) {\nentry:\n"
      + "  %index = call i64 @uno_record_key_index(%UnoVal %base, %UnoVal %key)\n"
      + "  %found = icmp sge i64 %index, 0\n"
      + "  br i1 %found, label %present, label %absent\n"
      + "present:\n"
      + "  %child = call %UnoVal @uno_arc_named_project(%UnoVal %base, i64 %index)\n"
      + "  %result = call %UnoVal @uno_arc_v_some(%UnoVal %child)\n"
      + "  call void @uno_arc_release(%UnoVal %child)\n"
      + "  ret %UnoVal %result\n"
      + "absent:\n"
      + "  ret %UnoVal { i64 4, i64 0 }\n}\n\n"
      + "define %UnoVal @uno_index_get(%UnoVal %base, %UnoVal %key) {\nentry:\n"
      + "  %base_tag = extractvalue %UnoVal %base, 0\n"
      + "  %low_tag = and i64 %base_tag, 255\n"
      + "  %list = icmp eq i64 %low_tag, 14\n"
      + "  br i1 %list, label %list_index, label %managed_check\n"
      + "list_index:\n"
      + "  %list_key_tag = extractvalue %UnoVal %key, 0\n"
      + "  %list_key_valid = icmp eq i64 %list_key_tag, 1\n"
      + "  br i1 %list_key_valid, label %list_bounds, label %failed\n"
      + "list_bounds:\n"
      + "  %list_at = extractvalue %UnoVal %key, 1\n"
      + "  %list_length = call i64 @uno_arc_list_length(%UnoVal %base)\n"
      + "  %list_nonnegative = icmp sge i64 %list_at, 0\n"
      + "  %list_below = icmp slt i64 %list_at, %list_length\n"
      + "  %list_in_bounds = and i1 %list_nonnegative, %list_below\n"
      + "  br i1 %list_in_bounds, label %list_value, label %absent\n"
      + "list_value:\n"
      + "  %list_child = call %UnoVal @uno_arc_list_project(%UnoVal %base, i64 %list_at)\n"
      + "  %list_result = call %UnoVal @uno_arc_v_some(%UnoVal %list_child)\n"
      + "  call void @uno_arc_release(%UnoVal %list_child)\n"
      + "  ret %UnoVal %list_result\n"
      + "managed_check:\n"
      + "  %managed = icmp eq i64 %base_tag, 13\n"
      + "  br i1 %managed, label %classify, label %failed\n"
      + "classify:\n"
      + "  %payload = extractvalue %UnoVal %base, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoObjectHeader, ptr %header, i64 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %string = icmp eq i64 %kind, 2\n"
      + "  br i1 %string, label %string_index, label %record_check\n"
      + "string_index:\n"
      + "  %string_key_tag = extractvalue %UnoVal %key, 0\n"
      + "  %string_key_valid = icmp eq i64 %string_key_tag, 1\n"
      + "  br i1 %string_key_valid, label %string_bounds, label %failed\n"
      + "string_bounds:\n"
      + "  %string_at = extractvalue %UnoVal %key, 1\n"
      + "  %string_length_value = call %UnoVal @uno_string_codepoint_length(%UnoVal %base)\n"
      + "  %string_length = extractvalue %UnoVal %string_length_value, 1\n"
      + "  %string_nonnegative = icmp sge i64 %string_at, 0\n"
      + "  %string_below = icmp slt i64 %string_at, %string_length\n"
      + "  %string_in_bounds = and i1 %string_nonnegative, %string_below\n"
      + "  br i1 %string_in_bounds, label %string_value, label %absent\n"
      + "string_value:\n"
      + "  %string_next = add nuw i64 %string_at, 1\n"
      + "  %from = insertvalue %UnoVal { i64 1, i64 0 }, i64 %string_at, 1\n"
      + "  %to = insertvalue %UnoVal { i64 1, i64 0 }, i64 %string_next, 1\n"
      + "  %string_child = call %UnoVal @uno_string_codepoint_slice(%UnoVal %base, %UnoVal %from, %UnoVal %to)\n"
      + "  %string_result = call %UnoVal @uno_arc_v_some(%UnoVal %string_child)\n"
      + "  call void @uno_arc_release(%UnoVal %string_child)\n"
      + "  ret %UnoVal %string_result\n"
      + "record_check:\n"
      + "  %record = icmp eq i64 %kind, 4\n"
      + "  br i1 %record, label %record_key, label %failed\n"
      + "record_key:\n"
      + "  %schema_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 1\n"
      + "  %schema = load ptr, ptr %schema_ptr, align 8\n"
      + "  %name_ptr = getelementptr %UnoArcSchema, ptr %schema, i64 0, i32 0\n"
      + "  %name = load ptr, ptr %name_ptr, align 8\n"
      + "  %dict_order = call i32 @strcmp(ptr %name, ptr @.str.arc.dict)\n"
      + "  %dict = icmp eq i32 %dict_order, 0\n"
      + "  br i1 %dict, label %dict_value, label %ordinary_record\n"
      + "dict_value:\n"
      + "  %dict_result = call %UnoVal @uno_dict_get(%UnoVal %base, %UnoVal %key)\n"
      + "  ret %UnoVal %dict_result\n"
      + "ordinary_record:\n"
      + "  %record_result = call %UnoVal @uno_record_get(%UnoVal %base, %UnoVal %key)\n"
      + "  ret %UnoVal %record_result\n"
      + "absent:\n"
      + "  ret %UnoVal { i64 4, i64 0 }\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_rt_eq(%UnoVal %left, %UnoVal %right) {\nentry:\n"
      + "  %equal = call i1 @uno_arc_value_equal(%UnoVal %left, %UnoVal %right)\n"
      + "  %result = call %UnoVal @uno_v_bool(i1 %equal)\n"
      + "  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_arith_error(i1 %division) {\nentry:\n"
      + "  br i1 %division, label %division_error, label %overflow_error\n"
      + "division_error:\n"
    )
    let =builder5 = appendBuilder(builder: builder4, text: ""
      + "  %division_value = call %UnoVal @DivisionByZero_get()\n"
      + "  br label %wrap\n"
      + "overflow_error:\n"
      + "  %overflow_value = call %UnoVal @Overflow_get()\n"
      + "  br label %wrap\n"
      + "wrap:\n"
      + "  %error = phi %UnoVal [ %division_value, %division_error ], [ %overflow_value, %overflow_error ]\n"
      + "  %result = call %UnoVal @uno_arc_v_err(%UnoVal %error)\n"
      + "  call void @uno_arc_release(%UnoVal %error)\n"
      + "  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_arith_ok_int(i64 %value) {\nentry:\n"
      + "  %scalar = insertvalue %UnoVal { i64 1, i64 0 }, i64 %value, 1\n"
      + "  %result = call %UnoVal @uno_arc_v_ok(%UnoVal %scalar)\n"
      + "  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_arith_ok_float(double %value) {\nentry:\n"
      + "  %bits = bitcast double %value to i64\n"
      + "  %scalar = insertvalue %UnoVal { i64 12, i64 0 }, i64 %bits, 1\n"
      + "  %result = call %UnoVal @uno_arc_v_ok(%UnoVal %scalar)\n"
      + "  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_rt_add(%UnoVal %left, %UnoVal %right) {\nentry:\n"
      + "  %left_tag = extractvalue %UnoVal %left, 0\n"
      + "  %right_tag = extractvalue %UnoVal %right, 0\n"
      + "  %left_string = icmp eq i64 %left_tag, 13\n"
      + "  %right_string = icmp eq i64 %right_tag, 13\n"
      + "  %some_string = or i1 %left_string, %right_string\n"
      + "  br i1 %some_string, label %string_types, label %numeric_types\n"
      + "string_types:\n"
      + "  %both_strings = and i1 %left_string, %right_string\n"
      + "  br i1 %both_strings, label %string, label %invalid_type\n"
      + "string:\n"
      + "  %string_result = call %UnoVal @uno_string_concat(%UnoVal %left, %UnoVal %right)\n"
      + "  ret %UnoVal %string_result\n"
      + "numeric_types:\n"
      + "  %left_integer_type = icmp eq i64 %left_tag, 1\n"
      + "  %right_integer_type = icmp eq i64 %right_tag, 1\n"
      + "  %left_float = icmp eq i64 %left_tag, 12\n"
      + "  %right_float = icmp eq i64 %right_tag, 12\n"
      + "  %left_numeric = or i1 %left_integer_type, %left_float\n"
      + "  %right_numeric = or i1 %right_integer_type, %right_float\n"
      + "  %both_numeric = and i1 %left_numeric, %right_numeric\n"
      + "  %floating = or i1 %left_float, %right_float\n"
      + "  br i1 %both_numeric, label %numeric, label %invalid_type\n"
      + "numeric:\n"
      + "  br i1 %floating, label %float, label %integer\n"
      + "float:\n"
      + "  %left_number = call double @uno_as_float(%UnoVal %left)\n"
      + "  %right_number = call double @uno_as_float(%UnoVal %right)\n"
      + "  %float_sum = fadd double %left_number, %right_number\n"
      + "  %float_result = call %UnoVal @uno_arith_ok_float(double %float_sum)\n"
      + "  ret %UnoVal %float_result\n"
      + "integer:\n"
      + "  %left_integer = extractvalue %UnoVal %left, 1\n"
      + "  %right_integer = extractvalue %UnoVal %right, 1\n"
      + "  %pair = call { i64, i1 } @llvm.sadd.with.overflow.i64(i64 %left_integer, i64 %right_integer)\n"
      + "  %sum = extractvalue { i64, i1 } %pair, 0\n"
      + "  %overflow = extractvalue { i64, i1 } %pair, 1\n"
      + "  br i1 %overflow, label %failed, label %integer_ok\n"
      + "integer_ok:\n"
      + "  %integer_result = call %UnoVal @uno_arith_ok_int(i64 %sum)\n"
      + "  ret %UnoVal %integer_result\n"
      + "failed:\n"
      + "  %error = call %UnoVal @uno_arith_error(i1 false)\n"
      + "  ret %UnoVal %error\n"
      + "invalid_type:\n"
      + "  call void @uno_panic(ptr @.str.operator.invalid)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_rt_sub(%UnoVal %left, %UnoVal %right) {\nentry:\n"
      + "  %left_tag = extractvalue %UnoVal %left, 0\n"
      + "  %right_tag = extractvalue %UnoVal %right, 0\n"
      + "  %left_float = icmp eq i64 %left_tag, 12\n"
      + "  %right_float = icmp eq i64 %right_tag, 12\n"
      + "  %floating = or i1 %left_float, %right_float\n"
      + "  br i1 %floating, label %float, label %integer\n"
      + "float:\n"
      + "  %left_number = call double @uno_as_float(%UnoVal %left)\n"
      + "  %right_number = call double @uno_as_float(%UnoVal %right)\n"
      + "  %float_difference = fsub double %left_number, %right_number\n"
      + "  %float_result = call %UnoVal @uno_arith_ok_float(double %float_difference)\n"
      + "  ret %UnoVal %float_result\n"
      + "integer:\n"
      + "  %left_integer = extractvalue %UnoVal %left, 1\n"
      + "  %right_integer = extractvalue %UnoVal %right, 1\n"
      + "  %pair = call { i64, i1 } @llvm.ssub.with.overflow.i64(i64 %left_integer, i64 %right_integer)\n"
      + "  %difference = extractvalue { i64, i1 } %pair, 0\n"
      + "  %overflow = extractvalue { i64, i1 } %pair, 1\n"
      + "  br i1 %overflow, label %failed, label %integer_ok\n"
      + "integer_ok:\n"
      + "  %integer_result = call %UnoVal @uno_arith_ok_int(i64 %difference)\n"
      + "  ret %UnoVal %integer_result\n"
      + "failed:\n"
      + "  %error = call %UnoVal @uno_arith_error(i1 false)\n"
      + "  ret %UnoVal %error\n}\n\n"
      + "define %UnoVal @uno_rt_mul(%UnoVal %left, %UnoVal %right) {\nentry:\n"
      + "  %left_tag = extractvalue %UnoVal %left, 0\n"
      + "  %right_tag = extractvalue %UnoVal %right, 0\n"
      + "  %left_float = icmp eq i64 %left_tag, 12\n"
      + "  %right_float = icmp eq i64 %right_tag, 12\n"
      + "  %floating = or i1 %left_float, %right_float\n"
      + "  br i1 %floating, label %float, label %integer\n"
      + "float:\n"
      + "  %left_number = call double @uno_as_float(%UnoVal %left)\n"
      + "  %right_number = call double @uno_as_float(%UnoVal %right)\n"
      + "  %float_product = fmul double %left_number, %right_number\n"
      + "  %float_result = call %UnoVal @uno_arith_ok_float(double %float_product)\n"
      + "  ret %UnoVal %float_result\n"
      + "integer:\n"
      + "  %left_integer = extractvalue %UnoVal %left, 1\n"
      + "  %right_integer = extractvalue %UnoVal %right, 1\n"
      + "  %pair = call { i64, i1 } @llvm.smul.with.overflow.i64(i64 %left_integer, i64 %right_integer)\n"
      + "  %product = extractvalue { i64, i1 } %pair, 0\n"
      + "  %overflow = extractvalue { i64, i1 } %pair, 1\n"
      + "  br i1 %overflow, label %failed, label %integer_ok\n"
      + "integer_ok:\n"
      + "  %integer_result = call %UnoVal @uno_arith_ok_int(i64 %product)\n"
      + "  ret %UnoVal %integer_result\n"
      + "failed:\n"
      + "  %error = call %UnoVal @uno_arith_error(i1 false)\n"
      + "  ret %UnoVal %error\n}\n\n"
      + "define %UnoVal @uno_rt_div(%UnoVal %left, %UnoVal %right) {\nentry:\n"
      + "  %left_tag = extractvalue %UnoVal %left, 0\n"
      + "  %right_tag = extractvalue %UnoVal %right, 0\n"
      + "  %left_float = icmp eq i64 %left_tag, 12\n"
      + "  %right_float = icmp eq i64 %right_tag, 12\n"
      + "  %floating = or i1 %left_float, %right_float\n"
      + "  br i1 %floating, label %float, label %integer\n"
      + "float:\n"
      + "  %left_number = call double @uno_as_float(%UnoVal %left)\n"
      + "  %right_number = call double @uno_as_float(%UnoVal %right)\n"
    )
    let =builder6 = appendBuilder(builder: builder5, text: ""
      + "  %float_zero = fcmp oeq double %right_number, 0.000000e+00\n"
      + "  br i1 %float_zero, label %division_failed, label %float_ok\n"
      + "float_ok:\n"
      + "  %quotient = fdiv double %left_number, %right_number\n"
      + "  %float_result = call %UnoVal @uno_arith_ok_float(double %quotient)\n"
      + "  ret %UnoVal %float_result\n"
      + "integer:\n"
      + "  %left_integer = extractvalue %UnoVal %left, 1\n"
      + "  %right_integer = extractvalue %UnoVal %right, 1\n"
      + "  %zero = icmp eq i64 %right_integer, 0\n"
      + "  %minimum = icmp eq i64 %left_integer, -9223372036854775808\n"
      + "  %negative_one = icmp eq i64 %right_integer, -1\n"
      + "  %overflow = and i1 %minimum, %negative_one\n"
      + "  br i1 %zero, label %division_failed, label %overflow_check\n"
      + "overflow_check:\n"
      + "  br i1 %overflow, label %overflow_failed, label %integer_ok\n"
      + "integer_ok:\n"
      + "  %integer_quotient = sdiv i64 %left_integer, %right_integer\n"
      + "  %integer_result = call %UnoVal @uno_arith_ok_int(i64 %integer_quotient)\n"
      + "  ret %UnoVal %integer_result\n"
      + "division_failed:\n"
      + "  %division_error = call %UnoVal @uno_arith_error(i1 true)\n"
      + "  ret %UnoVal %division_error\n"
      + "overflow_failed:\n"
      + "  %overflow_error = call %UnoVal @uno_arith_error(i1 false)\n"
      + "  ret %UnoVal %overflow_error\n}\n\n"
      + "define %UnoVal @uno_rt_rem(%UnoVal %left, %UnoVal %right) {\nentry:\n"
      + "  %left_tag = extractvalue %UnoVal %left, 0\n"
      + "  %right_tag = extractvalue %UnoVal %right, 0\n"
      + "  %left_float = icmp eq i64 %left_tag, 12\n"
      + "  %right_float = icmp eq i64 %right_tag, 12\n"
      + "  %floating = or i1 %left_float, %right_float\n"
      + "  br i1 %floating, label %float, label %integer\n"
      + "float:\n"
      + "  %left_number = call double @uno_as_float(%UnoVal %left)\n"
      + "  %right_number = call double @uno_as_float(%UnoVal %right)\n"
      + "  %float_zero = fcmp oeq double %right_number, 0.000000e+00\n"
      + "  br i1 %float_zero, label %division_failed, label %float_ok\n"
      + "float_ok:\n"
      + "  %remainder = frem double %left_number, %right_number\n"
      + "  %float_result = call %UnoVal @uno_arith_ok_float(double %remainder)\n"
      + "  ret %UnoVal %float_result\n"
      + "integer:\n"
      + "  %left_integer = extractvalue %UnoVal %left, 1\n"
      + "  %right_integer = extractvalue %UnoVal %right, 1\n"
      + "  %zero = icmp eq i64 %right_integer, 0\n"
      + "  %minimum = icmp eq i64 %left_integer, -9223372036854775808\n"
      + "  %negative_one = icmp eq i64 %right_integer, -1\n"
      + "  %overflow = and i1 %minimum, %negative_one\n"
      + "  br i1 %zero, label %division_failed, label %overflow_check\n"
      + "overflow_check:\n"
      + "  br i1 %overflow, label %overflow_failed, label %integer_ok\n"
      + "integer_ok:\n"
      + "  %integer_remainder = srem i64 %left_integer, %right_integer\n"
      + "  %integer_result = call %UnoVal @uno_arith_ok_int(i64 %integer_remainder)\n"
      + "  ret %UnoVal %integer_result\n"
      + "division_failed:\n"
      + "  %division_error = call %UnoVal @uno_arith_error(i1 true)\n"
      + "  ret %UnoVal %division_error\n"
      + "overflow_failed:\n"
      + "  %overflow_error = call %UnoVal @uno_arith_error(i1 false)\n"
      + "  ret %UnoVal %overflow_error\n}\n\n"
      + "define %UnoVal @uno_v_list(ptr %items, i64 %length) {\nentry:\n"
      + "  %empty = icmp eq i64 %length, 0\n"
      + "  br i1 %empty, label %empty_list, label %array\n"
      + "empty_list:\n  %e = call %UnoVal @uno_arc_list_empty()\n  ret %UnoVal %e\n"
      + "array:\n  %r = call %UnoVal @uno_arc_list_array(ptr %items, i64 %length)\n  ret %UnoVal %r\n}\n\n"
      + "define i64 @uno_list_len(%UnoVal %list) {\nentry:\n  %r = call i64 @uno_arc_list_length(%UnoVal %list)\n  ret i64 %r\n}\n\n"
      + "define %UnoVal @uno_list_get(%UnoVal %list, i64 %index) {\nentry:\n  %r = call %UnoVal @uno_arc_list_project(%UnoVal %list, i64 %index)\n  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_list_prepend(%UnoVal %item, %UnoVal %list) {\nentry:\n  %r = call %UnoVal @uno_arc_list_prepend(%UnoVal %item, %UnoVal %list)\n  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_list_append(%UnoVal %item, %UnoVal %list) {\nentry:\n  %r = call %UnoVal @uno_arc_list_append(%UnoVal %item, %UnoVal %list)\n  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_list_drop(%UnoVal %list, i64 %amount) {\nentry:\n  %r = call %UnoVal @uno_arc_list_drop(%UnoVal %list, i64 %amount)\n  ret %UnoVal %r\n}\n\n"
      + "define %UnoClosureEntry @uno_closure_borrow_entry(%UnoVal %closure, i64 %expected_arity) {\nentry:\n  %tag = extractvalue %UnoVal %closure, 0\n  %managed = icmp eq i64 %tag, 13\n  br i1 %managed, label %validate, label %failed\nvalidate:\n  %payload = extractvalue %UnoVal %closure, 1\n  %header = inttoptr i64 %payload to ptr\n  %kind_ptr = getelementptr %UnoArcClosure, ptr %header, i64 0, i32 0, i32 1\n  %kind = load i64, ptr %kind_ptr, align 8\n  %kind_valid = icmp eq i64 %kind, 5\n  %arity_ptr = getelementptr %UnoArcClosure, ptr %header, i64 0, i32 2\n  %arity = load i64, ptr %arity_ptr, align 8\n  %arity_valid = icmp eq i64 %arity, %expected_arity\n  %valid = and i1 %kind_valid, %arity_valid\n  br i1 %valid, label %project, label %failed\nproject:\n  %code_ptr = getelementptr %UnoArcClosure, ptr %header, i64 0, i32 1\n  %code = load ptr, ptr %code_ptr, align 8\n  %owning_ptr = getelementptr %UnoArcClosure, ptr %header, i64 0, i32 4\n  %owning = load ptr, ptr %owning_ptr, align 8\n  %environment_ptr = getelementptr %UnoArcClosure, ptr %header, i64 0, i32 3\n  %environment = load %UnoVal, ptr %environment_ptr, align 8\n  %borrowed_entry = insertvalue %UnoClosureEntry zeroinitializer, ptr %code, 0\n  %owning_entry = insertvalue %UnoClosureEntry %borrowed_entry, ptr %owning, 1\n  %result = insertvalue %UnoClosureEntry %owning_entry, %UnoVal %environment, 2\n  ret %UnoClosureEntry %result\nfailed:\n  call void @uno_panic(ptr @.str.arc.alloc)\n  unreachable\n}\n\ndefine %UnoClosureEntry @uno_closure_take_entry(%UnoVal %closure, i64 %expected_arity) {\nentry:\n  %descriptor = call %UnoClosureEntry @uno_closure_borrow_entry(%UnoVal %closure, i64 %expected_arity)\n  %environment = extractvalue %UnoClosureEntry %descriptor, 2\n  call void @uno_arc_retain(%UnoVal %environment)\n  call void @uno_arc_release(%UnoVal %closure)\n  ret %UnoClosureEntry %descriptor\n}\n\ndefine %UnoVal @uno_v_fn_env_tail(ptr %code, ptr %owning_code, i64 %arity, %UnoVal %environment) {\nentry:\n  %missing = icmp eq ptr %owning_code, null\n  br i1 %missing, label %failed, label %allocate\nallocate:\n  %result = call %UnoVal @uno_arc_closure_allocate(ptr %code, ptr %owning_code, i64 %arity, %UnoVal %environment)\n  ret %UnoVal %result\nfailed:\n  call void @uno_panic(ptr @.str.arc.alloc)\n  unreachable\n}\n\ndefine %UnoVal @uno_v_fn_tail(ptr %code, ptr %owning_code, i64 %arity) {\nentry:\n  %environment = call %UnoVal @uno_arc_list_empty()\n  %result = call %UnoVal @uno_v_fn_env_tail(ptr %code, ptr %owning_code, i64 %arity, %UnoVal %environment)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_v_fn_env(ptr %code, i64 %arity, %UnoVal %environment) {\nentry:\n  %r = call %UnoVal @uno_arc_closure_allocate(ptr %code, ptr null, i64 %arity, %UnoVal %environment)\n  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_v_fn(ptr %code, i64 %arity) {\nentry:\n  %environment = call %UnoVal @uno_arc_list_empty()\n  %r = call %UnoVal @uno_arc_closure_allocate(ptr %code, ptr null, i64 %arity, %UnoVal %environment)\n  ret %UnoVal %r\n}\n\n"
      + "define %UnoVal @uno_apply1(%UnoVal %closure, %UnoVal %a0) {\nentry:\n  %descriptor = call %UnoClosureEntry @uno_closure_borrow_entry(%UnoVal %closure, i64 1)\n  %code = extractvalue %UnoClosureEntry %descriptor, 0\n  %environment = extractvalue %UnoClosureEntry %descriptor, 2\n  %result = call %UnoVal %code(%UnoVal %environment, %UnoVal %a0)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_apply0(%UnoVal %closure) {\nentry:\n  %descriptor = call %UnoClosureEntry @uno_closure_borrow_entry(%UnoVal %closure, i64 0)\n  %code = extractvalue %UnoClosureEntry %descriptor, 0\n  %environment = extractvalue %UnoClosureEntry %descriptor, 2\n  %result = call %UnoVal %code(%UnoVal %environment)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_apply2(%UnoVal %closure, %UnoVal %a0, %UnoVal %a1) {\nentry:\n  %descriptor = call %UnoClosureEntry @uno_closure_borrow_entry(%UnoVal %closure, i64 2)\n  %code = extractvalue %UnoClosureEntry %descriptor, 0\n  %environment = extractvalue %UnoClosureEntry %descriptor, 2\n  %result = call %UnoVal %code(%UnoVal %environment, %UnoVal %a0, %UnoVal %a1)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_apply3(%UnoVal %closure, %UnoVal %a0, %UnoVal %a1, %UnoVal %a2) {\nentry:\n  %descriptor = call %UnoClosureEntry @uno_closure_borrow_entry(%UnoVal %closure, i64 3)\n  %code = extractvalue %UnoClosureEntry %descriptor, 0\n  %environment = extractvalue %UnoClosureEntry %descriptor, 2\n  %result = call %UnoVal %code(%UnoVal %environment, %UnoVal %a0, %UnoVal %a1, %UnoVal %a2)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_inspect_concat_owned(%UnoVal %left, %UnoVal %right) {\nentry:\n"
      + "  %result = call %UnoVal @uno_string_concat(%UnoVal %left, %UnoVal %right)\n"
      + "  call void @uno_arc_release(%UnoVal %left)\n"
      + "  call void @uno_arc_release(%UnoVal %right)\n"
      + "  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_inspect_depth(%UnoVal %value, i64 %depth) {\nentry:\n"
      + "  %too_deep = icmp uge i64 %depth, 64\n"
      + "  br i1 %too_deep, label %invalid, label %classify\n"
      + "classify:\n"
      + "  %tag = extractvalue %UnoVal %value, 0\n"
      + "  switch i64 %tag, label %other [ i64 0, label %unit i64 1, label %integer i64 2, label %boolean i64 4, label %none i64 12, label %floating i64 13, label %managed ]\n"
      + "unit:\n"
      + "  %unit_text = call %UnoVal @uno_v_str(ptr @.str.inspect.void, i64 4)\n"
      + "  ret %UnoVal %unit_text\n"
      + "integer:\n"
      + "  %integer_buffer = alloca [64 x i8], align 1\n"
      + "  %integer_payload = extractvalue %UnoVal %value, 1\n"
      + "  %integer_length32 = call i32 (ptr, i64, ptr, ...) @snprintf(ptr %integer_buffer, i64 64, ptr @.str.inspect.int_format, i64 %integer_payload)\n"
      + "  %integer_length = sext i32 %integer_length32 to i64\n"
      + "  %integer_text = call %UnoVal @uno_v_str(ptr %integer_buffer, i64 %integer_length)\n"
      + "  ret %UnoVal %integer_text\n"
      + "boolean:\n"
      + "  %boolean_payload = extractvalue %UnoVal %value, 1\n"
      + "  %truth = icmp ne i64 %boolean_payload, 0\n"
      + "  br i1 %truth, label %true_value, label %false_value\n"
      + "true_value:\n"
      + "  %true_text = call %UnoVal @uno_v_str(ptr @.str.inspect.true, i64 4)\n"
      + "  ret %UnoVal %true_text\n"
      + "false_value:\n"
      + "  %false_text = call %UnoVal @uno_v_str(ptr @.str.inspect.false, i64 5)\n"
      + "  ret %UnoVal %false_text\n"
      + "none:\n"
      + "  %none_text = call %UnoVal @uno_v_str(ptr @.str.arc.none, i64 4)\n"
      + "  ret %UnoVal %none_text\n"
      + "floating:\n"
      + "  %float_buffer = alloca [64 x i8], align 1\n"
      + "  %float_payload = extractvalue %UnoVal %value, 1\n"
      + "  %float_value = bitcast i64 %float_payload to double\n"
      + "  %float_length32 = call i32 (ptr, i64, ptr, ...) @snprintf(ptr %float_buffer, i64 64, ptr @.str.inspect.float_format, double %float_value)\n"
      + "  %float_length = sext i32 %float_length32 to i64\n"
      + "  %float_text = call %UnoVal @uno_v_str(ptr %float_buffer, i64 %float_length)\n"
      + "  ret %UnoVal %float_text\n"
      + "other:\n"
      + "  %low_tag = and i64 %tag, 255\n"
      + "  %list = icmp eq i64 %low_tag, 14\n"
      + "  br i1 %list, label %list_start, label %invalid\n"
      + "managed:\n"
      + "  %payload = extractvalue %UnoVal %value, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
    )
    let =builder7 = appendBuilder(builder: builder6, text: ""
      + "  %kind_ptr = getelementptr %UnoObjectHeader, ptr %header, i64 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  switch i64 %kind, label %invalid [ i64 2, label %string i64 3, label %wrapper i64 4, label %named i64 5, label %function ]\n"
      + "string:\n"
      + "  %open_quote = call %UnoVal @uno_v_str(ptr @.str.inspect.quote, i64 1)\n"
      + "  %string_length = call i64 @uno_string_len(%UnoVal %value)\n"
      + "  %string_bytes = call ptr @uno_as_bytes(%UnoVal %value)\n"
      + "  %string_copy = call %UnoVal @uno_v_str(ptr %string_bytes, i64 %string_length)\n"
      + "  %quoted_left = call %UnoVal @uno_inspect_concat_owned(%UnoVal %open_quote, %UnoVal %string_copy)\n"
      + "  %close_quote = call %UnoVal @uno_v_str(ptr @.str.inspect.quote, i64 1)\n"
      + "  %quoted = call %UnoVal @uno_inspect_concat_owned(%UnoVal %quoted_left, %UnoVal %close_quote)\n"
      + "  ret %UnoVal %quoted\n"
      + "function:\n"
      + "  %function_text = call %UnoVal @uno_v_str(ptr @.str.inspect.function, i64 10)\n"
      + "  ret %UnoVal %function_text\n"
      + "wrapper:\n"
      + "  %semantic_ptr = getelementptr %UnoArcWrapper, ptr %header, i64 0, i32 1\n"
      + "  %semantic = load i64, ptr %semantic_ptr, align 8\n"
      + "  %some = icmp eq i64 %semantic, 5\n"
      + "  %ok = icmp eq i64 %semantic, 6\n"
      + "  %some_or_err_name = select i1 %some, ptr @.str.arc.some, ptr @.str.arc.err\n"
      + "  %wrapper_name = select i1 %ok, ptr @.str.arc.ok, ptr %some_or_err_name\n"
      + "  %wrapper_name_length = select i1 %some, i64 4, i64 3\n"
      + "  %wrapper_name_length2 = select i1 %ok, i64 2, i64 %wrapper_name_length\n"
      + "  %wrapper_prefix = call %UnoVal @uno_v_str(ptr %wrapper_name, i64 %wrapper_name_length2)\n"
      + "  %wrapper_open = call %UnoVal @uno_v_str(ptr @.str.inspect.open, i64 1)\n"
      + "  %wrapper_started = call %UnoVal @uno_inspect_concat_owned(%UnoVal %wrapper_prefix, %UnoVal %wrapper_open)\n"
      + "  %wrapper_child = call %UnoVal @uno_arc_wrapper_project(%UnoVal %value)\n"
      + "  %next_depth = add nuw i64 %depth, 1\n"
      + "  %wrapper_child_text = call %UnoVal @uno_inspect_depth(%UnoVal %wrapper_child, i64 %next_depth)\n"
      + "  call void @uno_arc_release(%UnoVal %wrapper_child)\n"
      + "  %wrapper_body = call %UnoVal @uno_inspect_concat_owned(%UnoVal %wrapper_started, %UnoVal %wrapper_child_text)\n"
      + "  %wrapper_close = call %UnoVal @uno_v_str(ptr @.str.inspect.close, i64 1)\n"
      + "  %wrapper_text = call %UnoVal @uno_inspect_concat_owned(%UnoVal %wrapper_body, %UnoVal %wrapper_close)\n"
      + "  ret %UnoVal %wrapper_text\n"
      + "list_start:\n"
      + "  %list_length = call i64 @uno_arc_list_length(%UnoVal %value)\n"
      + "  %list_open = call %UnoVal @uno_v_str(ptr @.str.inspect.open_list, i64 1)\n"
      + "  br label %list_loop\n"
      + "list_loop:\n"
      + "  %list_index = phi i64 [ 0, %list_start ], [ %list_next, %list_body ]\n"
      + "  %list_acc = phi %UnoVal [ %list_open, %list_start ], [ %list_next_acc, %list_body ]\n"
      + "  %list_done = icmp eq i64 %list_index, %list_length\n"
      + "  br i1 %list_done, label %list_finish, label %list_item\n"
      + "list_item:\n"
      + "  %list_first = icmp eq i64 %list_index, 0\n"
      + "  br i1 %list_first, label %list_item_text, label %list_separator\n"
      + "list_separator:\n"
      + "  %list_separator_text = call %UnoVal @uno_v_str(ptr @.str.inspect.separator, i64 2)\n"
      + "  %list_separated = call %UnoVal @uno_inspect_concat_owned(%UnoVal %list_acc, %UnoVal %list_separator_text)\n"
      + "  br label %list_item_text\n"
      + "list_item_text:\n"
      + "  %list_prefix = phi %UnoVal [ %list_acc, %list_item ], [ %list_separated, %list_separator ]\n"
      + "  %list_child = call %UnoVal @uno_arc_list_project(%UnoVal %value, i64 %list_index)\n"
      + "  %list_depth = add nuw i64 %depth, 1\n"
      + "  %list_child_text = call %UnoVal @uno_inspect_depth(%UnoVal %list_child, i64 %list_depth)\n"
      + "  call void @uno_arc_release(%UnoVal %list_child)\n"
      + "  %list_next_acc = call %UnoVal @uno_inspect_concat_owned(%UnoVal %list_prefix, %UnoVal %list_child_text)\n"
      + "  br label %list_body\n"
      + "list_body:\n"
      + "  %list_next = add nuw i64 %list_index, 1\n"
      + "  br label %list_loop\n"
      + "list_finish:\n"
      + "  %list_close = call %UnoVal @uno_v_str(ptr @.str.inspect.close_list, i64 1)\n"
      + "  %list_text = call %UnoVal @uno_inspect_concat_owned(%UnoVal %list_acc, %UnoVal %list_close)\n"
      + "  ret %UnoVal %list_text\n"
      + "named:\n"
      + "  %schema_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 1\n"
      + "  %schema = load ptr, ptr %schema_ptr, align 8\n"
      + "  %name_ptr = getelementptr %UnoArcSchema, ptr %schema, i64 0, i32 0\n"
      + "  %name = load ptr, ptr %name_ptr, align 8\n"
      + "  %semantic_tag_ptr = getelementptr %UnoArcSchema, ptr %schema, i64 0, i32 1\n"
      + "  %semantic_tag = load i64, ptr %semantic_tag_ptr, align 8\n"
      + "  %record = icmp eq i64 %semantic_tag, 10\n"
      + "  %named_count_ptr = getelementptr %UnoArcSchema, ptr %schema, i64 0, i32 2\n"
      + "  %named_count = load i64, ptr %named_count_ptr, align 8\n"
      + "  %name_length = call i64 @strlen(ptr %name)\n"
      + "  %name_text = call %UnoVal @uno_v_str(ptr %name, i64 %name_length)\n"
      + "  call void @uno_arc_retain(%UnoVal %name_text)\n"
      + "  %record_open = call %UnoVal @uno_v_str(ptr @.str.inspect.open_record, i64 2)\n"
      + "  %adt_open = call %UnoVal @uno_v_str(ptr @.str.inspect.open, i64 1)\n"
      + "  %adt_started = call %UnoVal @uno_inspect_concat_owned(%UnoVal %name_text, %UnoVal %adt_open)\n"
      + "  br i1 %record, label %named_record_start, label %named_adt_empty_check\n"
      + "named_record_start:\n"
      + "  call void @uno_arc_release(%UnoVal %adt_started)\n"
      + "  call void @uno_arc_release(%UnoVal %name_text)\n"
      + "  br label %named_loop\n"
      + "named_adt_empty_check:\n"
      + "  call void @uno_arc_release(%UnoVal %record_open)\n"
      + "  %adt_empty = icmp eq i64 %named_count, 0\n"
      + "  br i1 %adt_empty, label %named_adt_empty, label %named_adt_start\n"
      + "named_adt_empty:\n"
      + "  call void @uno_arc_release(%UnoVal %adt_started)\n"
      + "  ret %UnoVal %name_text\n"
      + "named_adt_start:\n"
      + "  call void @uno_arc_release(%UnoVal %name_text)\n"
      + "  br label %named_loop\n"
      + "named_loop:\n"
      + "  %named_index = phi i64 [ 0, %named_record_start ], [ 0, %named_adt_start ], [ %named_next, %named_body ]\n"
      + "  %named_acc = phi %UnoVal [ %record_open, %named_record_start ], [ %adt_started, %named_adt_start ], [ %named_next_acc, %named_body ]\n"
      + "  %named_done = icmp eq i64 %named_index, %named_count\n"
      + "  br i1 %named_done, label %named_finish, label %named_item\n"
      + "named_item:\n"
      + "  %named_first = icmp eq i64 %named_index, 0\n"
      + "  br i1 %named_first, label %named_field, label %named_separator\n"
      + "named_separator:\n"
      + "  %named_separator_text = call %UnoVal @uno_v_str(ptr @.str.inspect.separator, i64 2)\n"
      + "  %named_separated = call %UnoVal @uno_inspect_concat_owned(%UnoVal %named_acc, %UnoVal %named_separator_text)\n"
      + "  br label %named_field\n"
      + "named_field:\n"
      + "  %named_prefix0 = phi %UnoVal [ %named_acc, %named_item ], [ %named_separated, %named_separator ]\n"
      + "  %fields_ptr = getelementptr %UnoArcSchema, ptr %schema, i64 0, i32 3\n"
      + "  %fields = load ptr, ptr %fields_ptr, align 8\n"
      + "  %field_slot = getelementptr %UnoArcField, ptr %fields, i64 %named_index\n"
      + "  %field_label_pair = load %UnoArcField, ptr %field_slot, align 8\n"
      + "  %field = extractvalue %UnoArcField %field_label_pair, 0\n"
      + "  %field_length = extractvalue %UnoArcField %field_label_pair, 1\n"
      + "  %field_text = call %UnoVal @uno_v_str(ptr %field, i64 %field_length)\n"
      + "  %colon_text = call %UnoVal @uno_v_str(ptr @.str.inspect.colon, i64 2)\n"
      + "  %field_label = call %UnoVal @uno_inspect_concat_owned(%UnoVal %field_text, %UnoVal %colon_text)\n"
      + "  %named_prefix = call %UnoVal @uno_inspect_concat_owned(%UnoVal %named_prefix0, %UnoVal %field_label)\n"
      + "  %named_child = call %UnoVal @uno_arc_named_project(%UnoVal %value, i64 %named_index)\n"
      + "  %named_depth = add nuw i64 %depth, 1\n"
      + "  %named_child_text = call %UnoVal @uno_inspect_depth(%UnoVal %named_child, i64 %named_depth)\n"
      + "  call void @uno_arc_release(%UnoVal %named_child)\n"
      + "  %named_next_acc = call %UnoVal @uno_inspect_concat_owned(%UnoVal %named_prefix, %UnoVal %named_child_text)\n"
      + "  br label %named_body\n"
      + "named_body:\n"
      + "  %named_next = add nuw i64 %named_index, 1\n"
    )
    let =builder8 = appendBuilder(builder: builder7, text: ""
      + "  br label %named_loop\n"
      + "named_finish:\n"
      + "  %record_empty = icmp eq i64 %named_count, 0\n"
      + "  %record_close_ptr = select i1 %record_empty, ptr @.str.inspect.close_brace, ptr @.str.inspect.close_record\n"
      + "  %record_close_length = select i1 %record_empty, i64 1, i64 2\n"
      + "  %named_close_ptr = select i1 %record, ptr %record_close_ptr, ptr @.str.inspect.close\n"
      + "  %named_close_length = select i1 %record, i64 %record_close_length, i64 1\n"
      + "  %named_close = call %UnoVal @uno_v_str(ptr %named_close_ptr, i64 %named_close_length)\n"
      + "  %named_text = call %UnoVal @uno_inspect_concat_owned(%UnoVal %named_acc, %UnoVal %named_close)\n"
      + "  ret %UnoVal %named_text\n"
      + "invalid:\n"
      + "  %invalid_text = call %UnoVal @uno_v_str(ptr @.str.inspect.invalid, i64 15)\n"
      + "  ret %UnoVal %invalid_text\n}\n\n"
      + "define %UnoVal @uno_inspect(%UnoVal %value) {\nentry:\n"
      + "  %result = call %UnoVal @uno_inspect_depth(%UnoVal %value, i64 0)\n"
      + "  ret %UnoVal %result\n}\n\n"
      + "define void @uno_panic(ptr %message) noinline cold noreturn {\nentry:\n"
      + "  %message_length = call i64 @strlen(ptr %message)\n"
      + "  %prefix_ok = call i1 @uno_main_write_all(ptr @.str.panic.prefix, i64 11)\n"
      + "  %message_ok = call i1 @uno_main_write_all(ptr %message, i64 %message_length)\n"
      + "  %newline_ok = call i1 @uno_main_write_all(ptr @.str.main.newline, i64 1)\n"
      + "  call void @abort()\n"
      + "  unreachable\n}\n\n"
      + "define void @uno_panic_val(%UnoVal %value) noinline cold noreturn {\nentry:\n"
      + "  %message = call %UnoVal @uno_inspect(%UnoVal %value)\n"
      + "  %message_bytes = call ptr @uno_as_bytes(%UnoVal %message)\n"
      + "  %message_length = call i64 @uno_string_len(%UnoVal %message)\n"
      + "  %prefix_ok = call i1 @uno_main_write_all(ptr @.str.panic.prefix, i64 11)\n"
      + "  %message_ok = call i1 @uno_main_write_all(ptr %message_bytes, i64 %message_length)\n"
      + "  %newline_ok = call i1 @uno_main_write_all(ptr @.str.main.newline, i64 1)\n"
      + "  call void @uno_arc_release(%UnoVal %message)\n"
      + "  call void @abort()\n"
      + "  unreachable\n}\n\n"
      + "define void @uno_panic_match(%UnoVal %value) noinline cold noreturn {\nentry:\n"
      + "  %message = call %UnoVal @uno_inspect(%UnoVal %value)\n"
      + "  %message_bytes = call ptr @uno_as_bytes(%UnoVal %message)\n"
      + "  %message_length = call i64 @uno_string_len(%UnoVal %message)\n"
      + "  %prefix_ok = call i1 @uno_main_write_all(ptr @.str.panic.prefix, i64 11)\n"
      + "  %match_ok = call i1 @uno_main_write_all(ptr @.str.panic.match, i64 22)\n"
      + "  %message_ok = call i1 @uno_main_write_all(ptr %message_bytes, i64 %message_length)\n"
      + "  %newline_ok = call i1 @uno_main_write_all(ptr @.str.main.newline, i64 1)\n"
      + "  call void @uno_arc_release(%UnoVal %message)\n"
      + "  call void @abort()\n"
      + "  unreachable\n}\n\n"
    )
    return textBuilder.finish(builder: builder8)
  }
}

/// Compiler-owned aggregate lifetime ABI. Generated values use atomic
/// retain/release, explicit child destruction, and final free. Every managed
/// node kind participates in this one representation; no external runtime or
/// collector owns a hidden child graph.
function runtimeArcDefinitions(seed: Int): String {
  if (seed < 0) {
    return ""
  } else {
    let =builder0 = textBuilder.create(maximumBytes: 9007199254740990, firstAllocationBytes: 4096)
    let =builder1 = appendBuilder(builder: builder0, text: ""
      + "declare ptr @malloc(i64)\ndeclare ptr @realloc(ptr, i64)\ndeclare void @free(ptr)\ndeclare i32 @memcmp(ptr, ptr, i64)\ndeclare ptr @memchr(ptr, i32, i64)\ndeclare i32 @strcmp(ptr, ptr)\n\n"
      + "define ptr @uno_arc_byte_cache_allocate(i64 %content_bytes) {\nentry:\n"
      + "  %negative = icmp slt i64 %content_bytes, 0\n"
      + "  %total_result = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %content_bytes, i64 8)\n"
      + "  %total = extractvalue { i64, i1 } %total_result, 0\n"
      + "  %overflow = extractvalue { i64, i1 } %total_result, 1\n"
      + "  %invalid = or i1 %negative, %overflow\n"
      + "  br i1 %invalid, label %failed, label %reserve\n"
      + "reserve:\n"
      + "  call void @uno_managed_reserve(i64 %total)\n"
      + "  %cache = call ptr @malloc(i64 %total)\n"
      + "  %missing = icmp eq ptr %cache, null\n"
      + "  br i1 %missing, label %rollback, label %initialize\n"
      + "initialize:\n"
      + "  store i64 %total, ptr %cache, align 8\n"
      + "  %data = getelementptr i8, ptr %cache, i64 8\n"
      + "  call void @llvm.memset.p0.i64(ptr %data, i8 0, i64 %content_bytes, i1 false)\n"
      + "  ret ptr %cache\n"
      + "rollback:\n"
      + "  call void @uno_managed_release(i64 %total)\n"
      + "  br label %failed\n"
      + "  br label %failed\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_named_probe(%UnoVal %depth_value) {\nentry:\n"
      + "  %baseline_live = call i64 @uno_arc_live_objects_now()\n"
      + "  %baseline_managed_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %depth = call i64 @uno_as_int(%UnoVal %depth_value)\n"
      + "  %positive = icmp sgt i64 %depth, 0\n"
      + "  br i1 %positive, label %prepare, label %failed\n"
      + "prepare:\n"
      + "  %children = alloca [1 x %UnoVal], align 8\n"
      + "  %slot = getelementptr [1 x %UnoVal], ptr %children, i64 0, i64 0\n"
      + "  store %UnoVal { i64 1, i64 42 }, ptr %slot, align 8\n"
      + "  %equal_left = call %UnoVal @uno_arc_named_allocate(ptr @.uno.arc.probe.schema, ptr %children, i64 1)\n"
      + "  %equal_right = call %UnoVal @uno_arc_named_allocate(ptr @.uno.arc.probe.schema, ptr %children, i64 1)\n"
      + "  %other = call %UnoVal @uno_arc_named_allocate(ptr @.uno.arc.probe.other.schema, ptr %children, i64 1)\n"
      + "  %structurally_equal = call i1 @uno_arc_value_equal(%UnoVal %equal_left, %UnoVal %equal_right)\n"
      + "  %other_equal = call i1 @uno_arc_value_equal(%UnoVal %equal_left, %UnoVal %other)\n"
      + "  %other_distinct = xor i1 %other_equal, true\n"
      + "  %field_index = call i64 @uno_arc_named_field_index(%UnoVal %equal_left, ptr @.str.arc.value)\n"
      + "  %field_found = icmp eq i64 %field_index, 0\n"
      + "  %projected = call %UnoVal @uno_arc_named_project(%UnoVal %equal_left, i64 0)\n"
      + "  %projected_tag = extractvalue %UnoVal %projected, 0\n"
      + "  %projected_payload = extractvalue %UnoVal %projected, 1\n"
      + "  %projected_int = icmp eq i64 %projected_tag, 1\n"
      + "  %projected_value = icmp eq i64 %projected_payload, 42\n"
      + "  %projection_valid = and i1 %projected_int, %projected_value\n"
      + "  call void @uno_arc_release(%UnoVal %projected)\n"
      + "  call void @uno_arc_release(%UnoVal %equal_left)\n"
      + "  call void @uno_arc_release(%UnoVal %equal_right)\n"
      + "  call void @uno_arc_release(%UnoVal %other)\n"
      + "  %null_payload = ptrtoint ptr @.uno.arc.probe.nullary to i64\n"
      + "  %null_tagged = insertvalue %UnoVal zeroinitializer, i64 13, 0\n"
      + "  %nullary = insertvalue %UnoVal %null_tagged, i64 %null_payload, 1\n"
      + "  br label %immortal_loop\n"
      + "immortal_loop:\n"
      + "  %immortal_index = phi i64 [ 0, %prepare ], [ %immortal_next, %immortal_body ]\n"
      + "  %immortal_done = icmp eq i64 %immortal_index, 100000\n"
      + "  br i1 %immortal_done, label %build, label %immortal_body\n"
      + "immortal_body:\n"
      + "  call void @uno_arc_retain(%UnoVal %nullary)\n"
      + "  call void @uno_arc_release(%UnoVal %nullary)\n"
      + "  %immortal_next = add nuw i64 %immortal_index, 1\n"
      + "  br label %immortal_loop\n"
      + "build:\n"
      + "  br label %build_loop\n"
      + "build_loop:\n"
      + "  %index = phi i64 [ 0, %build ], [ %next_index, %build_body ]\n"
      + "  %current = phi %UnoVal [ { i64 1, i64 42 }, %build ], [ %parent, %build_body ]\n"
      + "  %built = icmp eq i64 %index, %depth\n"
      + "  br i1 %built, label %release, label %build_body\n"
      + "build_body:\n"
      + "  store %UnoVal %current, ptr %slot, align 8\n"
      + "  %parent = call %UnoVal @uno_arc_named_allocate(ptr @.uno.arc.probe.schema, ptr %children, i64 1)\n"
      + "  call void @uno_arc_release(%UnoVal %current)\n"
      + "  %next_index = add nuw i64 %index, 1\n"
      + "  br label %build_loop\n"
      + "release:\n"
      + "  call void @uno_arc_release(%UnoVal %current)\n"
      + "  %live = call i64 @uno_arc_live_objects_now()\n"
      + "  %all_freed = icmp eq i64 %live, %baseline_live\n"
      + "  %managed_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %budget_returned = icmp eq i64 %managed_bytes, %baseline_managed_bytes\n"
      + "  %semantics0 = and i1 %structurally_equal, %other_distinct\n"
      + "  %semantics1 = and i1 %field_found, %projection_valid\n"
      + "  %semantics = and i1 %semantics0, %semantics1\n"
      + "  %lifetime = and i1 %all_freed, %budget_returned\n"
      + "  %passed = and i1 %semantics, %lifetime\n"
      + "  br i1 %passed, label %done, label %failed\n"
      + "done:\n"
      + "  ret %UnoVal { i64 1, i64 42 }\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_named_invalid_probe(%UnoVal %mode_value) {\nentry:\n"
      + "  %mode = call i64 @uno_as_int(%UnoVal %mode_value)\n"
      + "  %null_schema = icmp eq i64 %mode, 0\n"
      + "  br i1 %null_schema, label %missing, label %count\n"
      + "missing:\n"
      + "  %missing_result = call %UnoVal @uno_arc_named_allocate(ptr null, ptr null, i64 0)\n"
      + "  ret %UnoVal %missing_result\n"
      + "count:\n"
      + "  %count_result = call %UnoVal @uno_arc_named_allocate(ptr @.uno.arc.probe.schema, ptr null, i64 0)\n"
      + "  ret %UnoVal %count_result\n}\n\n"
      + "define i1 @uno_arc_field_equal(ptr %left, i64 %left_length, ptr %right, i64 %right_length) {\nentry:\n"
      + "  %same_length = icmp eq i64 %left_length, %right_length\n"
      + "  br i1 %same_length, label %same_label, label %different\n"
      + "same_label:\n"
      + "  %same_ptr = icmp eq ptr %left, %right\n"
      + "  br i1 %same_ptr, label %identical, label %compare\n"
      + "identical:\n  ret i1 true\n"
      + "compare:\n"
      + "  %order = call i32 @memcmp(ptr %left, ptr %right, i64 %left_length)\n"
      + "  %equal = icmp eq i32 %order, 0\n"
      + "  ret i1 %equal\n"
      + "different:\n  ret i1 false\n}\n\n"
      + "define i64 @uno_arc_named_field_index(%UnoVal %value, ptr %wanted) {\nentry:\n"
      + "  %missing = icmp eq ptr %wanted, null\n"
      + "  br i1 %missing, label %failed, label %lookup\n"
      + "lookup:\n"
      + "  %length = call i64 @strlen(ptr %wanted)\n"
      + "  %index = call i64 @uno_arc_named_field_index_sized(%UnoVal %value, ptr %wanted, i64 %length)\n"
      + "  ret i64 %index\n"
      + "failed:\n  call void @uno_panic(ptr @.str.arc.alloc)\n  unreachable\n}\n\n"
      + "define i64 @uno_arc_named_field_index_sized(%UnoVal %value, ptr %wanted, i64 %wanted_length) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %value, 0\n"
      + "  %managed = icmp eq i64 %tag, 13\n"
      + "  %wanted_missing = icmp eq ptr %wanted, null\n"
      + "  %wanted_present = xor i1 %wanted_missing, true\n"
      + "  %valid_input = and i1 %managed, %wanted_present\n"
      + "  br i1 %valid_input, label %validate, label %failed\n"
      + "validate:\n"
      + "  %payload = extractvalue %UnoVal %value, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %kind_valid = icmp eq i64 %kind, 4\n"
      + "  br i1 %kind_valid, label %schema, label %failed\n"
      + "schema:\n"
      + "  %schema_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 1\n"
      + "  %schema_value = load ptr, ptr %schema_ptr, align 8\n"
      + "  %count_ptr = getelementptr %UnoArcSchema, ptr %schema_value, i64 0, i32 2\n"
      + "  %count = load i64, ptr %count_ptr, align 8\n"
      + "  %fields_ptr = getelementptr %UnoArcSchema, ptr %schema_value, i64 0, i32 3\n"
      + "  %fields = load ptr, ptr %fields_ptr, align 8\n"
      + "  br label %loop\n"
    )
    let =builder2 = appendBuilder(builder: builder1, text: ""
      + "loop:\n"
      + "  %index = phi i64 [ 0, %schema ], [ %next, %miss ]\n"
      + "  %done = icmp eq i64 %index, %count\n"
      + "  br i1 %done, label %absent, label %body\n"
      + "body:\n"
      + "  %field_slot = getelementptr %UnoArcField, ptr %fields, i64 %index\n"
      + "  %label = load %UnoArcField, ptr %field_slot, align 8\n"
      + "  %field = extractvalue %UnoArcField %label, 0\n"
      + "  %field_length = extractvalue %UnoArcField %label, 1\n"
      + "  %found = call i1 @uno_arc_field_equal(ptr %field, i64 %field_length, ptr %wanted, i64 %wanted_length)\n"
      + "  br i1 %found, label %present, label %miss\n"
      + "miss:\n"
      + "  %next = add nuw i64 %index, 1\n"
      + "  br label %loop\n"
      + "present:\n"
      + "  ret i64 %index\n"
      + "absent:\n"
      + "  ret i64 -1\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define void @uno_arc_byte_cache_discard(ptr %cache) {\nentry:\n"
      + "  %charge = load i64, ptr %cache, align 8\n"
      + "  call void @free(ptr %cache)\n"
      + "  call void @uno_managed_release(i64 %charge)\n"
      + "  ret void\n}\n\n"
      + "; Immutable String code-point index. Cache layout is one charged header,\n"
      + "; the exact code-point count, the checkpoint count, then one byte offset\n"
      + "; for every 32 code points. Geometry remains the canonical count; the\n"
      + "; cache is a bounded derivative used only to avoid repeated UTF-8 scans.\n"
      + "define ptr @uno_arc_string_index_cache(%UnoVal %value) {\nentry:\n"
      + "  %header = call ptr @uno_arc_string_header(%UnoVal %value)\n"
      + "  %cache_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 7\n"
      + "  %existing = load atomic ptr, ptr %cache_ptr acquire, align 8\n"
      + "  %missing = icmp eq ptr %existing, null\n"
      + "  br i1 %missing, label %scan_start, label %return_existing\n"
      + "scan_start:\n"
      + "  %byte_length_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 1\n"
      + "  %byte_length = load i64, ptr %byte_length_ptr, align 8\n"
      + "  %data_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 6\n"
      + "  %bytes = load ptr, ptr %data_ptr, align 8\n"
      + "  br label %count_loop\n"
      + "count_loop:\n"
      + "  %count_at = phi i64 [ 0, %scan_start ], [ %count_next_at, %count_body ]\n"
      + "  %count = phi i64 [ 0, %scan_start ], [ %count_next, %count_body ]\n"
      + "  %count_done = icmp eq i64 %count_at, %byte_length\n"
      + "  br i1 %count_done, label %size, label %count_read\n"
      + "count_read:\n"
      + "  %count_address = getelementptr i8, ptr %bytes, i64 %count_at\n"
      + "  %count_byte = load i8, ptr %count_address, align 1\n"
      + "  %count_ascii = icmp ult i8 %count_byte, -128\n"
      + "  %count_two = icmp ult i8 %count_byte, -32\n"
      + "  %count_three = icmp ult i8 %count_byte, -16\n"
      + "  %count_wide = select i1 %count_three, i64 3, i64 4\n"
      + "  %count_multibyte = select i1 %count_two, i64 2, i64 %count_wide\n"
      + "  %count_width = select i1 %count_ascii, i64 1, i64 %count_multibyte\n"
      + "  %count_advanced = add nuw i64 %count_at, %count_width\n"
      + "  %count_past_end = icmp ugt i64 %count_advanced, %byte_length\n"
      + "  %count_next_at = select i1 %count_past_end, i64 %byte_length, i64 %count_advanced\n"
      + "  %count_next = add nuw i64 %count, 1\n"
      + "  br label %count_body\n"
      + "count_body:\n"
      + "  br label %count_loop\n"
      + "size:\n"
      + "  %checkpoint_base = udiv i64 %count, 32\n"
      + "  %checkpoint_count = add nuw i64 %checkpoint_base, 1\n"
      + "  %checkpoint_size = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %checkpoint_count, i64 8)\n"
      + "  %checkpoint_bytes = extractvalue { i64, i1 } %checkpoint_size, 0\n"
      + "  %checkpoint_overflow = extractvalue { i64, i1 } %checkpoint_size, 1\n"
      + "  %content_size = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %checkpoint_bytes, i64 16)\n"
      + "  %content_bytes = extractvalue { i64, i1 } %content_size, 0\n"
      + "  %content_overflow = extractvalue { i64, i1 } %content_size, 1\n"
      + "  %size_invalid = or i1 %checkpoint_overflow, %content_overflow\n"
      + "  br i1 %size_invalid, label %failed, label %allocate\n"
      + "allocate:\n"
      + "  %candidate = call ptr @uno_arc_byte_cache_allocate(i64 %content_bytes)\n"
      + "  %candidate_count_ptr = getelementptr %UnoArcStringCache, ptr %candidate, i64 0, i32 1\n"
      + "  store i64 %count, ptr %candidate_count_ptr, align 8\n"
      + "  %candidate_checkpoint_count_ptr = getelementptr %UnoArcStringCache, ptr %candidate, i64 0, i32 2\n"
      + "  store i64 %checkpoint_count, ptr %candidate_checkpoint_count_ptr, align 8\n"
      + "  %count_plus_one = add nuw i64 %count, 1\n"
      + "  %encoded_count = shl i64 %count_plus_one, 2\n"
      + "  %new_geometry = or i64 %encoded_count, 1\n"
      + "  %geometry_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 2\n"
      + "  %geometry = load atomic i64, ptr %geometry_ptr acquire, align 8\n"
      + "  %geometry_unknown = icmp eq i64 %geometry, 0\n"
      + "  %geometry_matches = icmp eq i64 %geometry, %new_geometry\n"
      + "  %geometry_valid = or i1 %geometry_unknown, %geometry_matches\n"
      + "  br i1 %geometry_valid, label %publish_geometry, label %failed_candidate\n"
      + "publish_geometry:\n"
      + "  %geometry_published = cmpxchg ptr %geometry_ptr, i64 0, i64 %new_geometry acq_rel acquire\n"
      + "  br label %fill_loop\n"
      + "fill_loop:\n"
      + "  %fill_at = phi i64 [ 0, %publish_geometry ], [ %fill_next_at, %fill_read ]\n"
      + "  %fill_index = phi i64 [ 0, %publish_geometry ], [ %fill_next_index, %fill_read ]\n"
      + "  %checkpoint_remainder = urem i64 %fill_index, 32\n"
      + "  %at_checkpoint = icmp eq i64 %checkpoint_remainder, 0\n"
      + "  br i1 %at_checkpoint, label %store_checkpoint, label %after_checkpoint\n"
      + "store_checkpoint:\n"
      + "  %checkpoint_index = udiv i64 %fill_index, 32\n"
      + "  %candidate_checkpoints = getelementptr %UnoArcStringCache, ptr %candidate, i64 1\n"
      + "  %checkpoint_slot = getelementptr i64, ptr %candidate_checkpoints, i64 %checkpoint_index\n"
      + "  store i64 %fill_at, ptr %checkpoint_slot, align 8\n"
      + "  br label %after_checkpoint\n"
      + "after_checkpoint:\n"
      + "  %fill_done = icmp eq i64 %fill_at, %byte_length\n"
      + "  br i1 %fill_done, label %publish_cache, label %fill_read\n"
      + "fill_read:\n"
      + "  %fill_address = getelementptr i8, ptr %bytes, i64 %fill_at\n"
      + "  %fill_byte = load i8, ptr %fill_address, align 1\n"
      + "  %fill_ascii = icmp ult i8 %fill_byte, -128\n"
      + "  %fill_two = icmp ult i8 %fill_byte, -32\n"
      + "  %fill_three = icmp ult i8 %fill_byte, -16\n"
      + "  %fill_wide = select i1 %fill_three, i64 3, i64 4\n"
      + "  %fill_multibyte = select i1 %fill_two, i64 2, i64 %fill_wide\n"
      + "  %fill_width = select i1 %fill_ascii, i64 1, i64 %fill_multibyte\n"
      + "  %fill_advanced = add nuw i64 %fill_at, %fill_width\n"
      + "  %fill_past_end = icmp ugt i64 %fill_advanced, %byte_length\n"
      + "  %fill_next_at = select i1 %fill_past_end, i64 %byte_length, i64 %fill_advanced\n"
      + "  %fill_next_index = add nuw i64 %fill_index, 1\n"
      + "  br label %fill_loop\n"
      + "publish_cache:\n"
      + "  %published_pair = cmpxchg ptr %cache_ptr, ptr null, ptr %candidate acq_rel acquire\n"
      + "  %published_prior = extractvalue { ptr, i1 } %published_pair, 0\n"
      + "  %published = extractvalue { ptr, i1 } %published_pair, 1\n"
      + "  br i1 %published, label %return_candidate, label %lost\n"
      + "lost:\n"
      + "  call void @uno_arc_byte_cache_discard(ptr %candidate)\n"
      + "  ret ptr %published_prior\n"
    )
    let =builder3 = appendBuilder(builder: builder2, text: ""
      + "return_existing:\n"
      + "  ret ptr %existing\n"
      + "return_candidate:\n"
      + "  ret ptr %candidate\n"
      + "failed_candidate:\n"
      + "  call void @uno_arc_byte_cache_discard(ptr %candidate)\n"
      + "  br label %failed\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "; UTF-8 state: Unknown=0, Valid=1, Invalid=2. String flags: ASCII=1; root=2.\n"
      + "define ptr @uno_arc_string_allocate_root_storage(i64 %byte_count, i64 %codepoint_count, i64 %utf8_state, i64 %flags, i64 %sparse_count) {\nentry:\n"
      + "  %negative_bytes = icmp slt i64 %byte_count, 0\n"
      + "  %codepoints_too_small = icmp slt i64 %codepoint_count, -1\n"
      + "  %codepoints_too_large = icmp sgt i64 %codepoint_count, 2305843009213693950\n"
      + "  %bad_codepoint_range = or i1 %codepoints_too_small, %codepoints_too_large\n"
      + "  %state_in_range = icmp ult i64 %utf8_state, 3\n"
      + "  %state_is_valid = icmp eq i64 %utf8_state, 1\n"
      + "  %count_present = icmp sge i64 %codepoint_count, 0\n"
      + "  %state_count_agree = icmp eq i1 %state_is_valid, %count_present\n"
      + "  %state_out_of_range = xor i1 %state_in_range, true\n"
      + "  %state_count_disagree = xor i1 %state_count_agree, true\n"
      + "  %negative_sparse = icmp slt i64 %sparse_count, 0\n"
      + "  %invalid0 = or i1 %negative_bytes, %bad_codepoint_range\n"
      + "  %invalid1 = or i1 %negative_sparse, %state_out_of_range\n"
      + "  %invalid2 = or i1 %invalid0, %invalid1\n"
      + "  %invalid = or i1 %invalid2, %state_count_disagree\n"
      + "  br i1 %invalid, label %failed_invalid, label %size\n"
      + "size:\n"
      + "  %metadata = ptrtoint ptr getelementptr (%UnoArcString, ptr null, i64 1) to i64\n"
      + "  %sparse_size = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %sparse_count, i64 8)\n"
      + "  %sparse_bytes = extractvalue { i64, i1 } %sparse_size, 0\n"
      + "  %sparse_overflow = extractvalue { i64, i1 } %sparse_size, 1\n"
      + "  %with_sparse_result = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %metadata, i64 %sparse_bytes)\n"
      + "  %with_sparse = extractvalue { i64, i1 } %with_sparse_result, 0\n"
      + "  %metadata_overflow = extractvalue { i64, i1 } %with_sparse_result, 1\n"
      + "  %with_bytes_result = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %with_sparse, i64 %byte_count)\n"
      + "  %with_bytes = extractvalue { i64, i1 } %with_bytes_result, 0\n"
      + "  %bytes_overflow = extractvalue { i64, i1 } %with_bytes_result, 1\n"
      + "  %total_result = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %with_bytes, i64 1)\n"
      + "  %total = extractvalue { i64, i1 } %total_result, 0\n"
      + "  %nul_overflow = extractvalue { i64, i1 } %total_result, 1\n"
      + "  %overflow0 = or i1 %sparse_overflow, %metadata_overflow\n"
      + "  %overflow1 = or i1 %bytes_overflow, %nul_overflow\n"
      + "  %overflow = or i1 %overflow0, %overflow1\n"
      + "  br i1 %overflow, label %failed_invalid, label %reserve\n"
      + "reserve:\n"
      + "  call void @uno_managed_reserve(i64 %total)\n"
      + "  %header = call ptr @malloc(i64 %total)\n"
      + "  %missing = icmp eq ptr %header, null\n"
      + "  br i1 %missing, label %failed_reserved, label %initialize\n"
      + "initialize:\n"
      + "  %count_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 0, i32 0\n"
      + "  %init_rc = call i64 @uno_arc_initial_refcount()\n  store atomic i64 %init_rc, ptr %count_ptr monotonic, align 8\n"
      + "  %kind_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 0, i32 1\n"
      + "  store i64 2, ptr %kind_ptr, align 8\n"
      + "  %charge_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 0, i32 2\n"
      + "  store i64 %total, ptr %charge_ptr, align 8\n"
      + "  %byte_count_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 1\n"
      + "  store i64 %byte_count, ptr %byte_count_ptr, align 8\n"
      + "  %codepoint_count_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 2\n"
      + "  %count_plus_one = add i64 %codepoint_count, 1\n"
      + "  %encoded_count = shl i64 %count_plus_one, 2\n"
      + "  %geometry = or i64 %encoded_count, %utf8_state\n"
      + "  store atomic i64 %geometry, ptr %codepoint_count_ptr release, align 8\n"
      + "  %flags_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 3\n"
      + "  store i64 %flags, ptr %flags_ptr, align 8\n"
      + "  %byte_start_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 4\n"
      + "  store i64 0, ptr %byte_start_ptr, align 8\n"
      + "  %backing_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 5\n"
      + "  store %UnoVal zeroinitializer, ptr %backing_ptr, align 8\n"
      + "  %sparse = getelementptr %UnoArcString, ptr %header, i64 1\n"
      + "  %data = getelementptr i64, ptr %sparse, i64 %sparse_count\n"
      + "  %data_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 6\n"
      + "  store ptr %data, ptr %data_ptr, align 8\n"
      + "  %cache_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 7\n"
      + "  store atomic ptr null, ptr %cache_ptr monotonic, align 8\n"
      + "  %stride_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 8\n"
      + "  store i64 32, ptr %stride_ptr, align 8\n"
      + "  %sparse_count_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 9\n"
      + "  store i64 %sparse_count, ptr %sparse_count_ptr, align 8\n"
      + "  %external_storage_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 10\n"
      + "  store ptr null, ptr %external_storage_ptr, align 8\n"
      + "  %nul = getelementptr i8, ptr %data, i64 %byte_count\n"
      + "  %tail_bytes = sub nuw i64 %total, %metadata\n"
      + "  call void @llvm.memset.p0.i64(ptr %sparse, i8 0, i64 %tail_bytes, i1 false)\n"
      + "  ret ptr %header\n"
      + "failed_reserved:\n"
      + "  call void @uno_managed_release(i64 %total)\n"
      + "  br label %failed_invalid\n"
      + "failed_invalid:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_string_publish_root(ptr %header) {\nentry:\n"
      + "  %missing = icmp eq ptr %header, null\n"
      + "  br i1 %missing, label %failed, label %validate\n"
      + "validate:\n"
      + "  %kind_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %kind_valid = icmp eq i64 %kind, 2\n"
      + "  %flags_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 3\n"
      + "  %flags = load i64, ptr %flags_ptr, align 8\n"
      + "  %unknown_flag_bits = and i64 %flags, -4\n"
      + "  %flags_valid = icmp eq i64 %unknown_flag_bits, 0\n"
      + "  %geometry_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 2\n"
      + "  %geometry = load atomic i64, ptr %geometry_ptr acquire, align 8\n"
      + "  %utf8_state = and i64 %geometry, 3\n"
      + "  %count_plus_one = lshr i64 %geometry, 2\n"
      + "  %state_valid = icmp ult i64 %utf8_state, 3\n"
      + "  %state_is_valid = icmp eq i64 %utf8_state, 1\n"
      + "  %count_present = icmp ne i64 %count_plus_one, 0\n"
      + "  %state_count_agree = icmp eq i1 %state_is_valid, %count_present\n"
      + "  %root_bits = and i64 %flags, 2\n"
      + "  %root_valid = icmp eq i64 %root_bits, 2\n"
      + "  %ascii_bits = and i64 %flags, 1\n"
      + "  %ascii = icmp ne i64 %ascii_bits, 0\n"
      + "  %not_ascii = xor i1 %ascii, true\n"
      + "  %ascii_state_valid = or i1 %state_is_valid, %not_ascii\n"
      + "  %byte_count_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 1\n"
      + "  %byte_count = load i64, ptr %byte_count_ptr, align 8\n"
      + "  %codepoint_count = sub i64 %count_plus_one, 1\n"
      + "  %ascii_lengths_equal = icmp eq i64 %byte_count, %codepoint_count\n"
      + "  %ascii_length_valid = or i1 %ascii_lengths_equal, %not_ascii\n"
      + "  %sparse_count_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 9\n"
      + "  %sparse_count = load i64, ptr %sparse_count_ptr, align 8\n"
      + "  %checkpoint_count = udiv i64 %codepoint_count, 32\n"
      + "  %checkpoint_count_with_origin = add i64 %checkpoint_count, 1\n"
      + "  %needs_sparse0 = and i1 %state_is_valid, %not_ascii\n"
    )
    let =builder4 = appendBuilder(builder: builder3, text: ""
      + "  %expected_sparse = select i1 %needs_sparse0, i64 %checkpoint_count_with_origin, i64 0\n"
      + "  %sparse_valid = icmp eq i64 %sparse_count, %expected_sparse\n"
      + "  %valid0 = and i1 %kind_valid, %state_valid\n"
      + "  %valid1 = and i1 %root_valid, %ascii_state_valid\n"
      + "  %valid2 = and i1 %state_count_agree, %ascii_length_valid\n"
      + "  %valid01 = and i1 %valid0, %valid1\n"
      + "  %valid23 = and i1 %valid2, %flags_valid\n"
      + "  %valid0123 = and i1 %valid01, %valid23\n"
      + "  %valid = and i1 %valid0123, %sparse_valid\n"
      + "  br i1 %valid, label %publish, label %failed\n"
      + "publish:\n"
      + "  call void @uno_arc_live_inc()\n"
      + "  %payload = ptrtoint ptr %header to i64\n"
      + "  %tagged = insertvalue %UnoVal zeroinitializer, i64 13, 0\n"
      + "  %value = insertvalue %UnoVal %tagged, i64 %payload, 1\n"
      + "  ret %UnoVal %value\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "; A reservation is a linear, unforgeable ownership token for an exact\n"
      + "; number of externally allocated bytes. Its charge exists before the\n"
      + "; host allocation and is transferred, never duplicated, by adoption.\n"
      + "define %UnoVal @uno_arc_reservation_create(%UnoVal %bytes_value) {\nentry:\n"
      + "  %bytes = call i64 @uno_as_int(%UnoVal %bytes_value)\n"
      + "  %negative = icmp slt i64 %bytes, 0\n"
      + "  %header_bytes = ptrtoint ptr getelementptr (%UnoArcReservation, ptr null, i64 1) to i64\n"
      + "  %total_result = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %header_bytes, i64 %bytes)\n"
      + "  %total = extractvalue { i64, i1 } %total_result, 0\n"
      + "  %overflow = extractvalue { i64, i1 } %total_result, 1\n"
      + "  %invalid = or i1 %negative, %overflow\n"
      + "  br i1 %invalid, label %failed, label %reserve\n"
      + "reserve:\n"
      + "  call void @uno_managed_reserve(i64 %total)\n"
      + "  %header = call ptr @malloc(i64 %header_bytes)\n"
      + "  %missing = icmp eq ptr %header, null\n"
      + "  br i1 %missing, label %rollback, label %initialize\n"
      + "initialize:\n"
      + "  %count_ptr = getelementptr %UnoArcReservation, ptr %header, i64 0, i32 0, i32 0\n"
      + "  store atomic i64 1, ptr %count_ptr monotonic, align 8\n"
      + "  %kind_ptr = getelementptr %UnoArcReservation, ptr %header, i64 0, i32 0, i32 1\n"
      + "  store i64 8, ptr %kind_ptr, align 8\n"
      + "  %charge_ptr = getelementptr %UnoArcReservation, ptr %header, i64 0, i32 0, i32 2\n"
      + "  store i64 %total, ptr %charge_ptr, align 8\n"
      + "  %reserved_ptr = getelementptr %UnoArcReservation, ptr %header, i64 0, i32 1\n"
      + "  store i64 %bytes, ptr %reserved_ptr, align 8\n"
      + "  call void @uno_arc_live_inc()\n"
      + "  %payload = ptrtoint ptr %header to i64\n"
      + "  %tagged = insertvalue %UnoVal zeroinitializer, i64 15, 0\n"
      + "  %result = insertvalue %UnoVal %tagged, i64 %payload, 1\n"
      + "  ret %UnoVal %result\n"
      + "rollback:\n"
      + "  call void @uno_managed_release(i64 %total)\n"
      + "  br label %failed\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_reservation_release(%UnoVal %reservation) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %reservation, 0\n"
      + "  %authority = icmp eq i64 %tag, 15\n"
      + "  br i1 %authority, label %address, label %failed\n"
      + "address:\n"
      + "  %payload = extractvalue %UnoVal %reservation, 1\n"
      + "  %present = icmp ne i64 %payload, 0\n"
      + "  br i1 %present, label %validate, label %failed\n"
      + "validate:\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoArcReservation, ptr %header, i64 0, i32 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %kind_valid = icmp eq i64 %kind, 8\n"
      + "  br i1 %kind_valid, label %consume, label %failed\n"
      + "consume:\n"
      + "  %active_ptr = getelementptr %UnoArcReservation, ptr %header, i64 0, i32 0, i32 0\n"
      + "  %consumed = cmpxchg ptr %active_ptr, i64 1, i64 0 acq_rel acquire\n"
      + "  %consumed_ok = extractvalue { i64, i1 } %consumed, 1\n"
      + "  br i1 %consumed_ok, label %destroy, label %failed\n"
      + "destroy:\n"
      + "  %charge_ptr = getelementptr %UnoArcReservation, ptr %header, i64 0, i32 0, i32 2\n"
      + "  %charge = load i64, ptr %charge_ptr, align 8\n"
      + "  call void @uno_arc_live_dec()\n"
      + "  call void @free(ptr %header)\n"
      + "  call void @uno_managed_release(i64 %charge)\n"
      + "  ret %UnoVal zeroinitializer\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_bytes_adopt_malloc_storage(%UnoVal %storage_value, %UnoVal %initialized_value, %UnoVal %reservation) {\nentry:\n"
      + "  %storage_bits = call i64 @uno_as_int(%UnoVal %storage_value)\n"
      + "  %storage = inttoptr i64 %storage_bits to ptr\n"
      + "  %initialized = call i64 @uno_as_int(%UnoVal %initialized_value)\n"
      + "  %reservation_tag = extractvalue %UnoVal %reservation, 0\n"
      + "  %reservation_authority = icmp eq i64 %reservation_tag, 15\n"
      + "  br i1 %reservation_authority, label %reservation_header, label %failed\n"
      + "reservation_header:\n"
      + "  %reservation_payload = extractvalue %UnoVal %reservation, 1\n"
      + "  %reservation_ptr = inttoptr i64 %reservation_payload to ptr\n"
      + "  %reservation_present = icmp ne ptr %reservation_ptr, null\n"
      + "  br i1 %reservation_present, label %reservation_validate, label %failed\n"
      + "reservation_validate:\n"
      + "  %reservation_kind_ptr = getelementptr %UnoArcReservation, ptr %reservation_ptr, i64 0, i32 0, i32 1\n"
      + "  %reservation_kind = load i64, ptr %reservation_kind_ptr, align 8\n"
      + "  %kind_valid = icmp eq i64 %reservation_kind, 8\n"
      + "  br i1 %kind_valid, label %reservation_owner, label %failed\n"
      + "reservation_owner:\n"
      + "  %reservation_count_ptr = getelementptr %UnoArcReservation, ptr %reservation_ptr, i64 0, i32 0, i32 0\n"
      + "  %reservation_count = load atomic i64, ptr %reservation_count_ptr acquire, align 8\n"
      + "  %unique = icmp eq i64 %reservation_count, 1\n"
      + "  %reserved_ptr = getelementptr %UnoArcReservation, ptr %reservation_ptr, i64 0, i32 1\n"
      + "  %reserved = load i64, ptr %reserved_ptr, align 8\n"
      + "  %initialized_nonnegative = icmp sge i64 %initialized, 0\n"
      + "  %initialized_in_range = icmp ult i64 %initialized, %reserved\n"
      + "  %storage_present = icmp ne ptr %storage, null\n"
      + "  %valid0 = and i1 %unique, %initialized_nonnegative\n"
      + "  %valid1 = and i1 %initialized_in_range, %storage_present\n"
      + "  %valid = and i1 %valid0, %valid1\n"
      + "  br i1 %valid, label %terminator, label %failed\n"
      + "terminator:\n"
      + "  %terminator_ptr = getelementptr i8, ptr %storage, i64 %initialized\n"
      + "  %terminator_byte = load i8, ptr %terminator_ptr, align 1\n"
      + "  %terminated = icmp eq i8 %terminator_byte, 0\n"
      + "  br i1 %terminated, label %size, label %failed\n"
      + "size:\n"
      + "  %header_bytes = ptrtoint ptr getelementptr (%UnoArcString, ptr null, i64 1) to i64\n"
      + "  %total_result = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %header_bytes, i64 %reserved)\n"
      + "  %total = extractvalue { i64, i1 } %total_result, 0\n"
      + "  %overflow = extractvalue { i64, i1 } %total_result, 1\n"
      + "  br i1 %overflow, label %failed, label %reserve_header\n"
      + "reserve_header:\n"
      + "  call void @uno_managed_reserve(i64 %header_bytes)\n"
    )
    let =builder5 = appendBuilder(builder: builder4, text: ""
      + "  %header = call ptr @malloc(i64 %header_bytes)\n"
      + "  %missing = icmp eq ptr %header, null\n"
      + "  br i1 %missing, label %rollback_header, label %initialize\n"
      + "initialize:\n"
      + "  %count_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 0, i32 0\n"
      + "  %init_rc = call i64 @uno_arc_initial_refcount()\n  store atomic i64 %init_rc, ptr %count_ptr monotonic, align 8\n"
      + "  %kind_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 0, i32 1\n"
      + "  store i64 2, ptr %kind_ptr, align 8\n"
      + "  %charge_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 0, i32 2\n"
      + "  store i64 %total, ptr %charge_ptr, align 8\n"
      + "  %byte_count_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 1\n"
      + "  store i64 %initialized, ptr %byte_count_ptr, align 8\n"
      + "  %geometry_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 2\n"
      + "  store atomic i64 0, ptr %geometry_ptr release, align 8\n"
      + "  %flags_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 3\n"
      + "  store i64 2, ptr %flags_ptr, align 8\n"
      + "  %byte_start_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 4\n"
      + "  store i64 0, ptr %byte_start_ptr, align 8\n"
      + "  %backing_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 5\n"
      + "  store %UnoVal zeroinitializer, ptr %backing_ptr, align 8\n"
      + "  %data_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 6\n"
      + "  store ptr %storage, ptr %data_ptr, align 8\n"
      + "  %cache_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 7\n"
      + "  store atomic ptr null, ptr %cache_ptr monotonic, align 8\n"
      + "  %stride_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 8\n"
      + "  store i64 32, ptr %stride_ptr, align 8\n"
      + "  %sparse_count_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 9\n"
      + "  store i64 0, ptr %sparse_count_ptr, align 8\n"
      + "  %external_storage_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 10\n"
      + "  store ptr %storage, ptr %external_storage_ptr, align 8\n"
      + "  %consumed = cmpxchg ptr %reservation_count_ptr, i64 1, i64 0 acq_rel acquire\n"
      + "  %consumed_ok = extractvalue { i64, i1 } %consumed, 1\n"
      + "  br i1 %consumed_ok, label %transfer, label %failed_header\n"
      + "transfer:\n"
      + "  %reservation_header_bytes = ptrtoint ptr getelementptr (%UnoArcReservation, ptr null, i64 1) to i64\n"
      + "  call void @uno_arc_live_dec()\n"
      + "  call void @free(ptr %reservation_ptr)\n"
      + "  call void @uno_managed_release(i64 %reservation_header_bytes)\n"
      + "  %result = call %UnoVal @uno_arc_string_publish_root(ptr %header)\n"
      + "  ret %UnoVal %result\n"
      + "failed_header:\n"
      + "  call void @free(ptr %header)\n"
      + "  br label %rollback_header\n"
      + "rollback_header:\n"
      + "  call void @uno_managed_release(i64 %header_bytes)\n"
      + "  br label %failed\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "; Every `_owned` constructor takes over the caller's owner of what it stores.\n"
      + "; Its borrowing counterpart leaves those owners with the caller.\n"
      + "define %UnoVal @uno_arc_wrapper_allocate(i64 %semantic_tag, %UnoVal %child) {\nentry:\n"
      + "  call void @uno_arc_retain(%UnoVal %child)\n"
      + "  %value = call %UnoVal @uno_arc_wrapper_allocate_owned(i64 %semantic_tag, %UnoVal %child)\n"
      + "  ret %UnoVal %value\n}\n\n"
      + "define %UnoVal @uno_arc_wrapper_allocate_owned(i64 %semantic_tag, %UnoVal %child) {\nentry:\n"
      + "  %is_some = icmp eq i64 %semantic_tag, 5\n"
      + "  %is_ok = icmp eq i64 %semantic_tag, 6\n"
      + "  %is_err = icmp eq i64 %semantic_tag, 7\n"
      + "  %wrapper0 = or i1 %is_some, %is_ok\n"
      + "  %wrapper_valid = or i1 %wrapper0, %is_err\n"
      + "  br i1 %wrapper_valid, label %allocate, label %failed\n"
      + "allocate:\n"
      + "  %bytes = ptrtoint ptr getelementptr (%UnoArcWrapper, ptr null, i64 1) to i64\n"
      + "  %header = call ptr @uno_arc_block_allocate(i64 %bytes)\n"
      + "  br label %initialize\n"
      + "initialize:\n"
      + "  %count_ptr = getelementptr %UnoArcWrapper, ptr %header, i64 0, i32 0, i32 0\n"
      + "  %init_rc = call i64 @uno_arc_initial_refcount()\n  store atomic i64 %init_rc, ptr %count_ptr monotonic, align 8\n"
      + "  %kind_ptr = getelementptr %UnoArcWrapper, ptr %header, i64 0, i32 0, i32 1\n"
      + "  store i64 3, ptr %kind_ptr, align 8\n"
      + "  %charge_ptr = getelementptr %UnoArcWrapper, ptr %header, i64 0, i32 0, i32 2\n"
      + "  store i64 %bytes, ptr %charge_ptr, align 8\n"
      + "  %semantic_tag_ptr = getelementptr %UnoArcWrapper, ptr %header, i64 0, i32 1\n"
      + "  store i64 %semantic_tag, ptr %semantic_tag_ptr, align 8\n"
      + "  %child_ptr = getelementptr %UnoArcWrapper, ptr %header, i64 0, i32 2\n"
      + "  store %UnoVal %child, ptr %child_ptr, align 8\n"
      + "  call void @uno_arc_live_inc()\n"
      + "  %payload = ptrtoint ptr %header to i64\n"
      + "  %tagged = insertvalue %UnoVal zeroinitializer, i64 13, 0\n"
      + "  %value = insertvalue %UnoVal %tagged, i64 %payload, 1\n"
      + "  ret %UnoVal %value\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_wrapper_project(%UnoVal %wrapper) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %wrapper, 0\n"
      + "  %managed = icmp eq i64 %tag, 13\n"
      + "  br i1 %managed, label %validate, label %failed\n"
      + "validate:\n"
      + "  %payload = extractvalue %UnoVal %wrapper, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoArcWrapper, ptr %header, i64 0, i32 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %valid = icmp eq i64 %kind, 3\n"
      + "  br i1 %valid, label %project, label %failed\n"
      + "project:\n"
      + "  %child_ptr = getelementptr %UnoArcWrapper, ptr %header, i64 0, i32 2\n"
      + "  %child = load %UnoVal, ptr %child_ptr, align 8\n"
      + "  call void @uno_arc_retain(%UnoVal %child)\n"
      + "  ret %UnoVal %child\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define i64 @uno_arc_wrapper_semantic_tag(%UnoVal %wrapper) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %wrapper, 0\n"
      + "  %managed = icmp eq i64 %tag, 13\n"
      + "  br i1 %managed, label %validate, label %failed\n"
      + "validate:\n"
      + "  %payload = extractvalue %UnoVal %wrapper, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoArcWrapper, ptr %header, i64 0, i32 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %kind_valid = icmp eq i64 %kind, 3\n"
      + "  br i1 %kind_valid, label %done, label %failed\n"
      + "done:\n"
      + "  %semantic_tag_ptr = getelementptr %UnoArcWrapper, ptr %header, i64 0, i32 1\n"
      + "  %semantic_tag = load i64, ptr %semantic_tag_ptr, align 8\n"
      + "  ret i64 %semantic_tag\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_v_some(%UnoVal %child) {\nentry:\n"
      + "  %result = call %UnoVal @uno_arc_wrapper_allocate(i64 5, %UnoVal %child)\n"
      + "  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_arc_v_ok(%UnoVal %child) {\nentry:\n"
      + "  %result = call %UnoVal @uno_arc_wrapper_allocate(i64 6, %UnoVal %child)\n"
      + "  ret %UnoVal %result\n}\n\n"
    )
    let =builder6 = appendBuilder(builder: builder5, text: ""
      + "define %UnoVal @uno_arc_v_err(%UnoVal %child) {\nentry:\n"
      + "  %result = call %UnoVal @uno_arc_wrapper_allocate(i64 7, %UnoVal %child)\n"
      + "  ret %UnoVal %result\n}\n\n"
      + "define i1 @uno_arc_option_is_some(%UnoVal %value) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %value, 0\n"
      + "  %managed = icmp eq i64 %tag, 13\n"
      + "  br i1 %managed, label %kind, label %not_some\n"
      + "kind:\n"
      + "  %payload = extractvalue %UnoVal %value, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoObjectHeader, ptr %header, i64 0, i32 1\n"
      + "  %kind_value = load i64, ptr %kind_ptr, align 8\n"
      + "  %wrapper = icmp eq i64 %kind_value, 3\n"
      + "  br i1 %wrapper, label %classify, label %not_some\n"
      + "classify:\n"
      + "  %semantic_tag = call i64 @uno_arc_wrapper_semantic_tag(%UnoVal %value)\n"
      + "  %some = icmp eq i64 %semantic_tag, 5\n"
      + "  ret i1 %some\n"
      + "not_some:\n"
      + "  ret i1 false\n}\n\n"
      + "define %UnoVal @uno_arc_option_unwrap(%UnoVal %value) {\nentry:\n"
      + "  %some = call i1 @uno_arc_option_is_some(%UnoVal %value)\n"
      + "  br i1 %some, label %unwrap, label %failed\n"
      + "unwrap:\n"
      + "  %child = call %UnoVal @uno_arc_wrapper_project(%UnoVal %value)\n"
      + "  ret %UnoVal %child\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_option_flatten(%UnoVal %value) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %value, 0\n"
      + "  %none = icmp eq i64 %tag, 4\n"
      + "  br i1 %none, label %return_value, label %some_check\n"
      + "some_check:\n"
      + "  %some = call i1 @uno_arc_option_is_some(%UnoVal %value)\n"
      + "  br i1 %some, label %return_value, label %wrap\n"
      + "return_value:\n"
      + "  call void @uno_arc_retain(%UnoVal %value)\n"
      + "  ret %UnoVal %value\n"
      + "wrap:\n"
      + "  %wrapped = call %UnoVal @uno_arc_v_some(%UnoVal %value)\n"
      + "  ret %UnoVal %wrapped\n}\n\n"
      + "; Template interpolation owns a String for every checker-approved hole.\n"
      + "; Protocol-lowered/custom values already arrive as Strings; primitive\n"
      + "; values use the same generated scalar rendering as inspect.\n"
      + "define %UnoVal @uno_template_string(%UnoVal %value) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %value, 0\n"
      + "  %managed = icmp eq i64 %tag, 13\n"
      + "  br i1 %managed, label %managed_kind, label %scalar\n"
      + "managed_kind:\n"
      + "  %payload = extractvalue %UnoVal %value, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoObjectHeader, ptr %header, i64 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %string = icmp eq i64 %kind, 2\n"
      + "  br i1 %string, label %return_string, label %failed\n"
      + "return_string:\n"
      + "  call void @uno_arc_retain(%UnoVal %value)\n"
      + "  ret %UnoVal %value\n"
      + "scalar:\n"
      + "  %unit = icmp eq i64 %tag, 0\n"
      + "  %integer = icmp eq i64 %tag, 1\n"
      + "  %boolean = icmp eq i64 %tag, 2\n"
      + "  %floating = icmp eq i64 %tag, 12\n"
      + "  %scalar0 = or i1 %unit, %integer\n"
      + "  %scalar1 = or i1 %boolean, %floating\n"
      + "  %valid = or i1 %scalar0, %scalar1\n"
      + "  br i1 %valid, label %render, label %failed\n"
      + "render:\n"
      + "  %rendered = call %UnoVal @uno_inspect(%UnoVal %value)\n"
      + "  ret %UnoVal %rendered\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.operator.invalid)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_named_allocate(ptr %schema, ptr %children, i64 %child_count) {\nentry:\n"
      + "  %schema_missing = icmp eq ptr %schema, null\n"
      + "  %children_missing = icmp eq ptr %children, null\n"
      + "  %has_children = icmp sgt i64 %child_count, 0\n"
      + "  %missing_children = and i1 %children_missing, %has_children\n"
      + "  %negative = icmp slt i64 %child_count, 0\n"
      + "  %invalid0 = or i1 %schema_missing, %missing_children\n"
      + "  %preinvalid = or i1 %invalid0, %negative\n"
      + "  br i1 %preinvalid, label %failed, label %schema_validate\n"
      + "schema_validate:\n"
      + "  %semantic_tag_ptr = getelementptr %UnoArcSchema, ptr %schema, i64 0, i32 1\n"
      + "  %semantic_tag = load i64, ptr %semantic_tag_ptr, align 8\n"
      + "  %is_adt = icmp eq i64 %semantic_tag, 9\n"
      + "  %is_record = icmp eq i64 %semantic_tag, 10\n"
      + "  %semantic_valid = or i1 %is_adt, %is_record\n"
      + "  %schema_count_ptr = getelementptr %UnoArcSchema, ptr %schema, i64 0, i32 2\n"
      + "  %schema_count = load i64, ptr %schema_count_ptr, align 8\n"
      + "  %count_mismatch = icmp ne i64 %schema_count, %child_count\n"
      + "  %schema_invalid = xor i1 %semantic_valid, true\n"
      + "  %schema_mismatch = or i1 %count_mismatch, %schema_invalid\n"
      + "  br i1 %schema_mismatch, label %failed, label %size\n"
      + "size:\n"
      + "  %metadata = ptrtoint ptr getelementptr (%UnoArcNamed, ptr null, i64 1) to i64\n"
      + "  %child_size = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %child_count, i64 16)\n"
      + "  %child_bytes = extractvalue { i64, i1 } %child_size, 0\n"
      + "  %child_overflow = extractvalue { i64, i1 } %child_size, 1\n"
      + "  %total_result = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %metadata, i64 %child_bytes)\n"
      + "  %total = extractvalue { i64, i1 } %total_result, 0\n"
      + "  %total_overflow = extractvalue { i64, i1 } %total_result, 1\n"
      + "  %overflow = or i1 %child_overflow, %total_overflow\n"
      + "  br i1 %overflow, label %failed, label %reserve\n"
      + "reserve:\n"
      + "  %header = call ptr @uno_arc_block_allocate(i64 %total)\n"
      + "  br label %initialize\n"
      + "initialize:\n"
      + "  %count_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 0, i32 0\n"
      + "  %init_rc = call i64 @uno_arc_initial_refcount()\n  store atomic i64 %init_rc, ptr %count_ptr monotonic, align 8\n"
      + "  %kind_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 0, i32 1\n"
      + "  store i64 4, ptr %kind_ptr, align 8\n"
      + "  %charge_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 0, i32 2\n"
      + "  store i64 %total, ptr %charge_ptr, align 8\n"
      + "  %schema_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 1\n"
      + "  store ptr %schema, ptr %schema_ptr, align 8\n"
      + "  %stored_count_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 2\n"
      + "  store i64 %child_count, ptr %stored_count_ptr, align 8\n"
      + "  %stored_children = getelementptr %UnoArcNamed, ptr %header, i64 1\n"
      + "  br label %copy_loop\n"
      + "copy_loop:\n"
      + "  %index = phi i64 [ 0, %initialize ], [ %next_index, %copy_body ]\n"
      + "  %copied = icmp eq i64 %index, %child_count\n"
      + "  br i1 %copied, label %publish, label %copy_body\n"
      + "copy_body:\n"
    )
    let =builder7 = appendBuilder(builder: builder6, text: ""
      + "  %source_slot = getelementptr %UnoVal, ptr %children, i64 %index\n"
      + "  %child = load %UnoVal, ptr %source_slot, align 8\n"
      + "  call void @uno_arc_retain(%UnoVal %child)\n"
      + "  %target_slot = getelementptr %UnoVal, ptr %stored_children, i64 %index\n"
      + "  store %UnoVal %child, ptr %target_slot, align 8\n"
      + "  %next_index = add nuw i64 %index, 1\n"
      + "  br label %copy_loop\n"
      + "publish:\n"
      + "  call void @uno_arc_live_inc()\n"
      + "  %payload = ptrtoint ptr %header to i64\n"
      + "  %tagged = insertvalue %UnoVal zeroinitializer, i64 13, 0\n"
      + "  %value = insertvalue %UnoVal %tagged, i64 %payload, 1\n"
      + "  ret %UnoVal %value\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "; Build a named object that takes over the caller's owner of every child.\n"
      + "define %UnoVal @uno_arc_named_allocate_owned(ptr %schema, ptr %children, i64 %child_count) {\nentry:\n"
      + "  %schema_count_ptr = getelementptr %UnoArcSchema, ptr %schema, i64 0, i32 2\n"
      + "  %schema_count = load i64, ptr %schema_count_ptr, align 8\n"
      + "  %same_count = icmp eq i64 %schema_count, %child_count\n"
      + "  %in_range = icmp ult i64 %child_count, 288230376151711744\n"
      + "  %valid = and i1 %same_count, %in_range\n"
      + "  br i1 %valid, label %allocate, label %failed\n"
      + "allocate:\n"
      + "  %metadata = ptrtoint ptr getelementptr (%UnoArcNamed, ptr null, i64 1) to i64\n"
      + "  %child_bytes = mul nuw i64 %child_count, 16\n"
      + "  %total = add nuw i64 %metadata, %child_bytes\n"
      + "  %header = call ptr @uno_arc_block_allocate(i64 %total)\n"
      + "  %init_rc = call i64 @uno_arc_initial_refcount()\n  store atomic i64 %init_rc, ptr %header monotonic, align 8\n"
      + "  %kind_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 0, i32 1\n"
      + "  store i64 4, ptr %kind_ptr, align 8\n"
      + "  %charge_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 0, i32 2\n"
      + "  store i64 %total, ptr %charge_ptr, align 8\n"
      + "  %schema_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 1\n"
      + "  store ptr %schema, ptr %schema_ptr, align 8\n"
      + "  %stored_count_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 2\n"
      + "  store i64 %child_count, ptr %stored_count_ptr, align 8\n"
      + "  %stored_children = getelementptr %UnoArcNamed, ptr %header, i64 1\n"
      + "  call void @llvm.memcpy.p0.p0.i64(ptr align 8 %stored_children, ptr align 8 %children, i64 %child_bytes, i1 false)\n"
      + "  call void @uno_arc_live_inc()\n"
      + "  %payload = ptrtoint ptr %header to i64\n"
      + "  %value = insertvalue %UnoVal { i64 13, i64 0 }, i64 %payload, 1\n"
      + "  ret %UnoVal %value\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "; The same, in the block %reuse claimed by uno_arc_named_try_reuse for\n"
      + "; %child_count fields, or in a new block when it is null. Records built from\n"
      + "; runtime field names carry their schema behind the fields; such a block is\n"
      + "; larger than this object, so it is freed instead of rebuilt.\n"
      + "define %UnoVal @uno_arc_named_allocate_owned_reuse(ptr %reuse, ptr %schema, ptr %children, i64 %child_count) {\nentry:\n"
      + "  %absent = icmp eq ptr %reuse, null\n"
      + "  br i1 %absent, label %fresh, label %measure\n"
      + "measure:\n"
      + "  %metadata = ptrtoint ptr getelementptr (%UnoArcNamed, ptr null, i64 1) to i64\n"
      + "  %child_bytes = mul nuw i64 %child_count, 16\n"
      + "  %total = add nuw i64 %metadata, %child_bytes\n"
      + "  %charge_ptr = getelementptr %UnoArcNamed, ptr %reuse, i64 0, i32 0, i32 2\n"
      + "  %charge = load i64, ptr %charge_ptr, align 8\n"
      + "  %exact = icmp eq i64 %charge, %total\n"
      + "  br i1 %exact, label %rebuild, label %mismatched\n"
      + "rebuild:\n"
      + "  %init_rc = call i64 @uno_arc_initial_refcount()\n  store atomic i64 %init_rc, ptr %reuse monotonic, align 8\n"
      + "  %schema_ptr = getelementptr %UnoArcNamed, ptr %reuse, i64 0, i32 1\n"
      + "  store ptr %schema, ptr %schema_ptr, align 8\n"
      + "  %stored_children = getelementptr %UnoArcNamed, ptr %reuse, i64 1\n"
      + "  call void @llvm.memcpy.p0.p0.i64(ptr align 8 %stored_children, ptr align 8 %children, i64 %child_bytes, i1 false)\n"
      + "  %payload = ptrtoint ptr %reuse to i64\n"
      + "  %value = insertvalue %UnoVal { i64 13, i64 0 }, i64 %payload, 1\n"
      + "  ret %UnoVal %value\n"
      + "mismatched:\n"
      + "  call void @uno_arc_named_drop_reuse(ptr %reuse)\n"
      + "  br label %fresh\n"
      + "fresh:\n"
      + "  %allocated = call %UnoVal @uno_arc_named_allocate_owned(ptr %schema, ptr %children, i64 %child_count)\n"
      + "  ret %UnoVal %allocated\n}\n\n"
      + "; Free a claimed block whose fields already have other owners.\n"
      + "define void @uno_arc_named_drop_reuse(ptr %reuse) {\nentry:\n"
      + "  %absent = icmp eq ptr %reuse, null\n"
      + "  br i1 %absent, label %done, label %drop\n"
      + "drop:\n"
      + "  %charge_ptr = getelementptr %UnoArcNamed, ptr %reuse, i64 0, i32 0, i32 2\n"
      + "  %charge = load i64, ptr %charge_ptr, align 8\n"
      + "  call void @uno_arc_live_dec()\n"
      + "  call void @uno_arc_block_release(ptr %reuse, i64 %charge)\n"
      + "  ret void\n"
      + "done:\n"
      + "  ret void\n}\n\n"
      + "define %UnoVal @uno_arc_named_project(%UnoVal %value, i64 %index) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %value, 0\n"
      + "  %managed = icmp eq i64 %tag, 13\n"
      + "  br i1 %managed, label %validate, label %failed\n"
      + "validate:\n"
      + "  %payload = extractvalue %UnoVal %value, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %kind_valid = icmp eq i64 %kind, 4\n"
      + "  %count_ptr = getelementptr %UnoArcNamed, ptr %header, i64 0, i32 2\n"
      + "  %count = load i64, ptr %count_ptr, align 8\n"
      + "  %nonnegative = icmp sge i64 %index, 0\n"
      + "  %below = icmp slt i64 %index, %count\n"
      + "  %bounds_valid = and i1 %nonnegative, %below\n"
      + "  %valid = and i1 %kind_valid, %bounds_valid\n"
      + "  br i1 %valid, label %project, label %failed\n"
      + "project:\n"
      + "  %children = getelementptr %UnoArcNamed, ptr %header, i64 1\n"
      + "  %slot = getelementptr %UnoVal, ptr %children, i64 %index\n"
      + "  %child = load %UnoVal, ptr %slot, align 8\n"
      + "  call void @uno_arc_retain(%UnoVal %child)\n"
      + "  ret %UnoVal %child\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_list_empty() {\nentry:\n"
      + "  %payload = ptrtoint ptr @.uno.arc.empty.list to i64\n"
      + "  %tagged = insertvalue %UnoVal zeroinitializer, i64 14, 0\n"
      + "  %value = insertvalue %UnoVal %tagged, i64 %payload, 1\n"
      + "  ret %UnoVal %value\n}\n\n"
      + "define %UnoVal @uno_arc_list_value(ptr %header, i64 %offset) {\nentry:\n"
      + "  %missing = icmp eq ptr %header, null\n"
      + "  %nonnegative = icmp sge i64 %offset, 0\n"
      + "  %bounded = icmp ule i64 %offset, 36028797018963967\n"
      + "  %offset_range = and i1 %nonnegative, %bounded\n"
      + "  %prevalid = and i1 %offset_range, %bounded\n"
      + "  br i1 %missing, label %failed, label %object\n"
      + "object:\n"
      + "  %kind_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %kind_valid = icmp eq i64 %kind, 6\n"
      + "  %length_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 2\n"
      + "  %length = load i64, ptr %length_ptr, align 8\n"
      + "  %within = icmp ule i64 %offset, %length\n"
      + "  %valid0 = and i1 %prevalid, %kind_valid\n"
      + "  %valid = and i1 %valid0, %within\n"
      + "  br i1 %valid, label %publish, label %failed\n"
      + "publish:\n"
      + "  %is_empty = icmp eq i64 %offset, %length\n"
      + "  br i1 %is_empty, label %empty, label %value\n"
      + "empty:\n"
      + "  %empty_value = call %UnoVal @uno_arc_list_empty()\n"
      + "  ret %UnoVal %empty_value\n"
      + "value:\n"
      + "  %offset_bits = shl nuw i64 %offset, 8\n"
      + "  %tag = or i64 %offset_bits, 14\n"
      + "  %payload = ptrtoint ptr %header to i64\n"
      + "  %tagged = insertvalue %UnoVal zeroinitializer, i64 %tag, 0\n"
      + "  %result = insertvalue %UnoVal %tagged, i64 %payload, 1\n"
      + "  ret %UnoVal %result\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define i64 @uno_arc_list_length(%UnoVal %list) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %list, 0\n"
      + "  %low_tag = and i64 %tag, 255\n"
      + "  %list_tag = icmp eq i64 %low_tag, 14\n"
      + "  %tag_nonnegative = icmp sge i64 %tag, 0\n"
      + "  %tag_valid = and i1 %list_tag, %tag_nonnegative\n"
      + "  br i1 %tag_valid, label %object, label %failed\n"
      + "object:\n"
      + "  %payload = extractvalue %UnoVal %list, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %kind_valid = icmp eq i64 %kind, 6\n"
      + "  %length_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 2\n"
      + "  %length = load i64, ptr %length_ptr, align 8\n"
      + "  %offset = ashr i64 %tag, 8\n"
      + "  %within = icmp ule i64 %offset, %length\n"
      + "  %valid = and i1 %kind_valid, %within\n"
      + "  br i1 %valid, label %done, label %failed\n"
      + "done:\n"
      + "  %logical_length = sub nuw i64 %length, %offset\n"
      + "  ret i64 %logical_length\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_list_array(ptr %items, i64 %length) {\nentry:\n"
      + "  %value = call %UnoVal @uno_arc_list_array_owned(ptr %items, i64 %length)\n"
      + "  br label %loop\n"
      + "loop:\n"
      + "  %index = phi i64 [ 0, %entry ], [ %next, %retain ]\n"
      + "  %done = icmp eq i64 %index, %length\n"
      + "  br i1 %done, label %finish, label %retain\n"
      + "retain:\n"
      + "  %slot = getelementptr %UnoVal, ptr %items, i64 %index\n"
      + "  %item = load %UnoVal, ptr %slot, align 8\n"
      + "  call void @uno_arc_retain(%UnoVal %item)\n"
      + "  %next = add nuw i64 %index, 1\n"
      + "  br label %loop\n"
      + "finish:\n"
      + "  ret %UnoVal %value\n}\n\n"
      + "define %UnoVal @uno_arc_list_array_owned(ptr %items, i64 %length) {\nentry:\n"
      + "  %negative = icmp slt i64 %length, 0\n"
      + "  %too_long = icmp ugt i64 %length, 36028797018963967\n"
      + "  %has_items = icmp sgt i64 %length, 0\n"
      + "  %items_missing = icmp eq ptr %items, null\n"
      + "  %missing_items = and i1 %has_items, %items_missing\n"
      + "  %invalid0 = or i1 %negative, %too_long\n"
      + "  %invalid = or i1 %invalid0, %missing_items\n"
      + "  br i1 %invalid, label %failed, label %empty_check\n"
      + "empty_check:\n"
      + "  %empty = icmp eq i64 %length, 0\n"
      + "  br i1 %empty, label %return_empty, label %size\n"
      + "return_empty:\n"
      + "  %empty_value = call %UnoVal @uno_arc_list_empty()\n"
      + "  ret %UnoVal %empty_value\n"
      + "size:\n"
      + "  %metadata = ptrtoint ptr getelementptr (%UnoArcList, ptr null, i64 1) to i64\n"
      + "  %item_size = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %length, i64 16)\n"
      + "  %item_bytes = extractvalue { i64, i1 } %item_size, 0\n"
      + "  %item_overflow = extractvalue { i64, i1 } %item_size, 1\n"
    )
    let =builder8 = appendBuilder(builder: builder7, text: ""
      + "  %total_result = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %metadata, i64 %item_bytes)\n"
      + "  %total = extractvalue { i64, i1 } %total_result, 0\n"
      + "  %total_overflow = extractvalue { i64, i1 } %total_result, 1\n"
      + "  %overflow = or i1 %item_overflow, %total_overflow\n"
      + "  br i1 %overflow, label %failed, label %reserve\n"
      + "reserve:\n"
      + "  %header = call ptr @uno_arc_block_allocate(i64 %total)\n"
      + "  br label %initialize\n"
      + "initialize:\n"
      + "  %count_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 0, i32 0\n"
      + "  %init_rc = call i64 @uno_arc_initial_refcount()\n  store atomic i64 %init_rc, ptr %count_ptr monotonic, align 8\n"
      + "  %kind_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 0, i32 1\n"
      + "  store i64 6, ptr %kind_ptr, align 8\n"
      + "  %charge_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 0, i32 2\n"
      + "  store i64 %total, ptr %charge_ptr, align 8\n"
      + "  %node_kind_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 1\n"
      + "  store i64 0, ptr %node_kind_ptr, align 8\n"
      + "  %length_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 2\n"
      + "  store i64 %length, ptr %length_ptr, align 8\n"
      + "  %base_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 3\n"
      + "  store %UnoVal zeroinitializer, ptr %base_ptr, align 8\n"
      + "  %item_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 4\n"
      + "  store %UnoVal zeroinitializer, ptr %item_ptr, align 8\n"
      + "  %cache_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 5\n"
      + "  store atomic ptr null, ptr %cache_ptr monotonic, align 8\n"
      + "  %stored_items = getelementptr %UnoArcList, ptr %header, i64 1\n"
      + "  call void @llvm.memcpy.p0.p0.i64(ptr align 8 %stored_items, ptr align 8 %items, i64 %item_bytes, i1 false)\n"
      + "  call void @uno_arc_live_inc()\n"
      + "  %value = call %UnoVal @uno_arc_list_value(ptr %header, i64 0)\n"
      + "  ret %UnoVal %value\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_list_node(i64 %node_kind, %UnoVal %item, %UnoVal %base) {\nentry:\n"
      + "  call void @uno_arc_retain(%UnoVal %item)\n"
      + "  call void @uno_arc_retain(%UnoVal %base)\n"
      + "  %value = call %UnoVal @uno_arc_list_node_owned(i64 %node_kind, %UnoVal %item, %UnoVal %base)\n"
      + "  ret %UnoVal %value\n}\n\n"
      + "define %UnoVal @uno_arc_list_node_owned(i64 %node_kind, %UnoVal %item, %UnoVal %base) {\nentry:\n"
      + "  %prepend = icmp eq i64 %node_kind, 1\n"
      + "  %append = icmp eq i64 %node_kind, 2\n"
      + "  %node_valid = or i1 %prepend, %append\n"
      + "  br i1 %node_valid, label %length, label %failed\n"
      + "length:\n"
      + "  %base_length = call i64 @uno_arc_list_length(%UnoVal %base)\n"
      + "  %full = icmp eq i64 %base_length, 36028797018963967\n"
      + "  br i1 %full, label %failed, label %reserve\n"
      + "reserve:\n"
      + "  %length_value = add nuw i64 %base_length, 1\n"
      + "  %bytes = ptrtoint ptr getelementptr (%UnoArcList, ptr null, i64 1) to i64\n"
      + "  %header = call ptr @uno_arc_block_allocate(i64 %bytes)\n"
      + "  br label %base_select\n"
      + "; A cached predecessor is a complete snapshot. Own its logical array instead\n"
      + "; of keeping the predecessor chain and every earlier traversal cache alive.\n"
      + "base_select:\n"
      + "  %base_payload = extractvalue %UnoVal %base, 1\n"
      + "  %base_header = inttoptr i64 %base_payload to ptr\n"
      + "  %base_cache_ptr = getelementptr %UnoArcList, ptr %base_header, i64 0, i32 5\n"
      + "  %base_cache = load atomic ptr, ptr %base_cache_ptr acquire, align 8\n"
      + "  %base_cached = icmp ne ptr %base_cache, null\n"
      + "  br i1 %base_cached, label %base_array, label %initialize\n"
      + "base_array:\n"
      + "  %base_items = call ptr @uno_arc_list_materialize(%UnoVal %base)\n"
      + "  %flat_base = call %UnoVal @uno_arc_list_array(ptr %base_items, i64 %base_length)\n"
      + "  call void @uno_arc_release(%UnoVal %base)\n"
      + "  br label %initialize\n"
      + "initialize:\n"
      + "  %owned_base = phi %UnoVal [ %flat_base, %base_array ], [ %base, %base_select ]\n"
      + "  %count_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 0, i32 0\n"
      + "  %init_rc = call i64 @uno_arc_initial_refcount()\n  store atomic i64 %init_rc, ptr %count_ptr monotonic, align 8\n"
      + "  %kind_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 0, i32 1\n"
      + "  store i64 6, ptr %kind_ptr, align 8\n"
      + "  %charge_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 0, i32 2\n"
      + "  store i64 %bytes, ptr %charge_ptr, align 8\n"
      + "  %node_kind_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 1\n"
      + "  store i64 %node_kind, ptr %node_kind_ptr, align 8\n"
      + "  %length_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 2\n"
      + "  store i64 %length_value, ptr %length_ptr, align 8\n"
      + "  %base_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 3\n"
      + "  store %UnoVal %owned_base, ptr %base_ptr, align 8\n"
      + "  %item_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 4\n"
      + "  store %UnoVal %item, ptr %item_ptr, align 8\n"
      + "  %cache_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 5\n"
      + "  store atomic ptr null, ptr %cache_ptr monotonic, align 8\n"
      + "  call void @uno_arc_live_inc()\n"
      + "  %value = call %UnoVal @uno_arc_list_value(ptr %header, i64 0)\n"
      + "  ret %UnoVal %value\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_list_prepend(%UnoVal %item, %UnoVal %base) {\nentry:\n"
      + "  %value = call %UnoVal @uno_arc_list_node(i64 1, %UnoVal %item, %UnoVal %base)\n"
      + "  ret %UnoVal %value\n}\n\n"
      + "define %UnoVal @uno_arc_list_append(%UnoVal %item, %UnoVal %base) {\nentry:\n"
      + "  %value = call %UnoVal @uno_arc_list_node(i64 2, %UnoVal %item, %UnoVal %base)\n"
      + "  ret %UnoVal %value\n}\n\n"
      + "define %UnoVal @uno_arc_list_prepend_owned(%UnoVal %item, %UnoVal %base) {\nentry:\n"
      + "  %value = call %UnoVal @uno_arc_list_node_owned(i64 1, %UnoVal %item, %UnoVal %base)\n"
      + "  ret %UnoVal %value\n}\n\n"
      + "define %UnoVal @uno_arc_list_append_owned(%UnoVal %item, %UnoVal %base) {\nentry:\n"
      + "  %value = call %UnoVal @uno_arc_list_node_owned(i64 2, %UnoVal %item, %UnoVal %base)\n"
      + "  ret %UnoVal %value\n}\n\n"
      + "define %UnoVal @uno_arc_list_project(%UnoVal %list, i64 %requested) {\nentry:\n"
      + "  %length = call i64 @uno_arc_list_length(%UnoVal %list)\n"
      + "  %nonnegative = icmp sge i64 %requested, 0\n"
      + "  %below = icmp slt i64 %requested, %length\n"
      + "  %valid = and i1 %nonnegative, %below\n"
      + "  br i1 %valid, label %node, label %failed\n"
      + "node:\n"
      + "  %tag = extractvalue %UnoVal %list, 0\n"
      + "  %payload = extractvalue %UnoVal %list, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %offset = ashr i64 %tag, 8\n"
    )
    let =builder9 = appendBuilder(builder: builder8, text: ""
      + "  %physical_index = add nuw i64 %offset, %requested\n"
      + "  %cache_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 5\n"
      + "  %cache = load atomic ptr, ptr %cache_ptr acquire, align 8\n"
      + "  %cache_missing = icmp eq ptr %cache, null\n"
      + "  br i1 %cache_missing, label %node_dispatch, label %cached\n"
      + "cached:\n"
      + "  %cache_items = getelementptr %UnoArcListCache, ptr %cache, i64 1\n"
      + "  %cache_slot = getelementptr %UnoVal, ptr %cache_items, i64 %physical_index\n"
      + "  %cached_item = load %UnoVal, ptr %cache_slot, align 8\n"
      + "  br label %found\n"
      + "node_dispatch:\n"
      + "  %node_kind_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 1\n"
      + "  %node_kind = load i64, ptr %node_kind_ptr, align 8\n"
      + "  switch i64 %node_kind, label %failed [ i64 0, label %array i64 1, label %prepend i64 2, label %append ]\n"
      + "array:\n"
      + "  %items = getelementptr %UnoArcList, ptr %header, i64 1\n"
      + "  %array_slot = getelementptr %UnoVal, ptr %items, i64 %physical_index\n"
      + "  %array_item = load %UnoVal, ptr %array_slot, align 8\n"
      + "  br label %found\n"
      + "prepend:\n"
      + "  %is_head = icmp eq i64 %physical_index, 0\n"
      + "  br i1 %is_head, label %node_item, label %prepend_base\n"
      + "prepend_base:\n"
      + "  br label %materialized\n"
      + "append:\n"
      + "  %node_length_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 2\n"
      + "  %node_length = load i64, ptr %node_length_ptr, align 8\n"
      + "  %last_index = sub nuw i64 %node_length, 1\n"
      + "  %is_last = icmp eq i64 %physical_index, %last_index\n"
      + "  br i1 %is_last, label %node_item, label %append_base\n"
      + "append_base:\n"
      + "  br label %materialized\n"
      + "node_item:\n"
      + "  %item_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 4\n"
      + "  %node_item_value = load %UnoVal, ptr %item_ptr, align 8\n"
      + "  br label %found\n"
      + "; Flatten once for non-head/non-tail access; suffix views share this cache.\n"
      + "materialized:\n"
      + "  %flat_items = call ptr @uno_arc_list_materialize(%UnoVal %list)\n"
      + "  %flat_slot = getelementptr %UnoVal, ptr %flat_items, i64 %requested\n"
      + "  %flat_item = load %UnoVal, ptr %flat_slot, align 8\n"
      + "  br label %found\n"
      + "found:\n"
      + "  %item = phi %UnoVal [ %array_item, %array ], [ %node_item_value, %node_item ], [ %cached_item, %cached ], [ %flat_item, %materialized ]\n"
      + "  call void @uno_arc_retain(%UnoVal %item)\n"
      + "  ret %UnoVal %item\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_list_drop(%UnoVal %list, i64 %amount) {\nentry:\n"
      + "  %length = call i64 @uno_arc_list_length(%UnoVal %list)\n"
      + "  %positive = icmp sgt i64 %amount, 0\n"
      + "  br i1 %positive, label %upper, label %same\n"
      + "same:\n"
      + "  call void @uno_arc_retain(%UnoVal %list)\n"
      + "  ret %UnoVal %list\n"
      + "upper:\n"
      + "  %exhausted = icmp sge i64 %amount, %length\n"
      + "  br i1 %exhausted, label %empty, label %drop\n"
      + "empty:\n"
      + "  %empty_value = call %UnoVal @uno_arc_list_empty()\n"
      + "  ret %UnoVal %empty_value\n"
      + "drop:\n"
      + "  %tag = extractvalue %UnoVal %list, 0\n"
      + "  %offset = ashr i64 %tag, 8\n"
      + "  %payload = extractvalue %UnoVal %list, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %node_kind_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 1\n"
      + "  %node_kind = load i64, ptr %node_kind_ptr, align 8\n"
      + "  %prepend = icmp eq i64 %node_kind, 1\n"
      + "  %zero_offset = icmp eq i64 %offset, 0\n"
      + "  %one = icmp eq i64 %amount, 1\n"
      + "  %direct0 = and i1 %prepend, %zero_offset\n"
      + "  %direct = and i1 %direct0, %one\n"
      + "  br i1 %direct, label %direct_base, label %view\n"
      + "direct_base:\n"
      + "  %base_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 3\n"
      + "  %base = load %UnoVal, ptr %base_ptr, align 8\n"
      + "  call void @uno_arc_retain(%UnoVal %base)\n"
      + "  ret %UnoVal %base\n"
      + "view:\n"
      + "  %next_offset = add nuw i64 %offset, %amount\n"
      + "  %result = call %UnoVal @uno_arc_list_value(ptr %header, i64 %next_offset)\n"
      + "  call void @uno_arc_retain(%UnoVal %result)\n"
      + "  ret %UnoVal %result\n}\n\n"
      + "define void @uno_arc_list_fill(ptr %root, ptr %destination) {\nentry:\n"
      + "  %root_value = call %UnoVal @uno_arc_list_value(ptr %root, i64 0)\n"
      + "  %root_length = call i64 @uno_arc_list_length(%UnoVal %root_value)\n"
      + "  br label %walk\n"
      + "walk:\n"
      + "  %current = phi %UnoVal [ %root_value, %entry ], [ %prepend_base, %prepend_continue ], [ %append_base, %append_continue ]\n"
      + "  %start = phi i64 [ 0, %entry ], [ %prepend_next_start, %prepend_continue ], [ %physical_start, %append_continue ]\n"
      + "  %remaining = phi i64 [ %root_length, %entry ], [ %prepend_next_remaining, %prepend_continue ], [ %append_base_count, %append_continue ]\n"
      + "  %destination_index = phi i64 [ 0, %entry ], [ %prepend_next_destination, %prepend_continue ], [ %append_destination_carry, %append_continue ]\n"
      + "  %finished = icmp eq i64 %remaining, 0\n"
      + "  br i1 %finished, label %done, label %node\n"
      + "node:\n"
      + "  %tag = extractvalue %UnoVal %current, 0\n"
      + "  %low_tag = and i64 %tag, 255\n"
      + "  %tag_valid = icmp eq i64 %low_tag, 14\n"
      + "  br i1 %tag_valid, label %node_valid, label %failed\n"
      + "node_valid:\n"
      + "  %payload = extractvalue %UnoVal %current, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %offset = ashr i64 %tag, 8\n"
      + "  %physical_start = add nuw i64 %offset, %start\n"
      + "  %node_kind_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 1\n"
      + "  %node_kind = load i64, ptr %node_kind_ptr, align 8\n"
      + "  switch i64 %node_kind, label %failed [ i64 0, label %array_start i64 1, label %prepend i64 2, label %append ]\n"
      + "array_start:\n"
      + "  %array_items = getelementptr %UnoArcList, ptr %header, i64 1\n"
      + "  br label %array_loop\n"
      + "array_loop:\n"
      + "  %array_index = phi i64 [ 0, %array_start ], [ %array_next, %array_body ]\n"
      + "  %array_done = icmp eq i64 %array_index, %remaining\n"
      + "  br i1 %array_done, label %done, label %array_body\n"
      + "array_body:\n"
      + "  %array_source_index = add nuw i64 %physical_start, %array_index\n"
      + "  %array_source_slot = getelementptr %UnoVal, ptr %array_items, i64 %array_source_index\n"
      + "  %array_item = load %UnoVal, ptr %array_source_slot, align 8\n"
      + "  %array_destination_index = add nuw i64 %destination_index, %array_index\n"
      + "  %array_destination_slot = getelementptr %UnoVal, ptr %destination, i64 %array_destination_index\n"
      + "  store %UnoVal %array_item, ptr %array_destination_slot, align 8\n"
      + "  %array_next = add nuw i64 %array_index, 1\n"
      + "  br label %array_loop\n"
      + "prepend:\n"
      + "  %prepend_base_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 3\n"
      + "  %prepend_base = load %UnoVal, ptr %prepend_base_ptr, align 8\n"
    )
    let =builder10 = appendBuilder(builder: builder9, text: ""
      + "  %prepend_at_head = icmp eq i64 %physical_start, 0\n"
      + "  br i1 %prepend_at_head, label %prepend_store, label %prepend_skip\n"
      + "prepend_store:\n"
      + "  %prepend_item_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 4\n"
      + "  %prepend_item = load %UnoVal, ptr %prepend_item_ptr, align 8\n"
      + "  %prepend_destination_slot = getelementptr %UnoVal, ptr %destination, i64 %destination_index\n"
      + "  store %UnoVal %prepend_item, ptr %prepend_destination_slot, align 8\n"
      + "  %prepend_stored_remaining = sub nuw i64 %remaining, 1\n"
      + "  %prepend_stored_destination = add nuw i64 %destination_index, 1\n"
      + "  br label %prepend_continue\n"
      + "prepend_skip:\n"
      + "  %prepend_skipped_start = sub nuw i64 %physical_start, 1\n"
      + "  br label %prepend_continue\n"
      + "prepend_continue:\n"
      + "  %prepend_next_start = phi i64 [ 0, %prepend_store ], [ %prepend_skipped_start, %prepend_skip ]\n"
      + "  %prepend_next_remaining = phi i64 [ %prepend_stored_remaining, %prepend_store ], [ %remaining, %prepend_skip ]\n"
      + "  %prepend_next_destination = phi i64 [ %prepend_stored_destination, %prepend_store ], [ %destination_index, %prepend_skip ]\n"
      + "  br label %walk\n"
      + "append:\n"
      + "  %append_length_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 2\n"
      + "  %append_length = load i64, ptr %append_length_ptr, align 8\n"
      + "  %append_base_length = sub nuw i64 %append_length, 1\n"
      + "  %range_end = add nuw i64 %physical_start, %remaining\n"
      + "  %includes_append = icmp ugt i64 %range_end, %append_base_length\n"
      + "  br i1 %includes_append, label %append_store, label %append_skip\n"
      + "append_store:\n"
      + "  %append_relative_index = sub nuw i64 %append_base_length, %physical_start\n"
      + "  %append_destination_index = add nuw i64 %destination_index, %append_relative_index\n"
      + "  %append_destination_slot = getelementptr %UnoVal, ptr %destination, i64 %append_destination_index\n"
      + "  %append_item_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 4\n"
      + "  %append_item = load %UnoVal, ptr %append_item_ptr, align 8\n"
      + "  store %UnoVal %append_item, ptr %append_destination_slot, align 8\n"
      + "  br label %append_continue\n"
      + "append_skip:\n"
      + "  br label %append_continue\n"
      + "append_continue:\n"
      + "  %append_base_count = phi i64 [ %append_relative_index, %append_store ], [ %remaining, %append_skip ]\n"
      + "  %append_base_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 3\n"
      + "  %append_base = load %UnoVal, ptr %append_base_ptr, align 8\n"
      + "  %append_destination_carry = add i64 %destination_index, 0\n"
      + "  br label %walk\n"
      + "done:\n"
      + "  ret void\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define ptr @uno_arc_list_materialize(%UnoVal %list) {\nentry:\n"
      + "  %logical_length = call i64 @uno_arc_list_length(%UnoVal %list)\n"
      + "  %empty = icmp eq i64 %logical_length, 0\n"
      + "  br i1 %empty, label %return_empty, label %object\n"
      + "return_empty:\n"
      + "  ret ptr null\n"
      + "object:\n"
      + "  %tag = extractvalue %UnoVal %list, 0\n"
      + "  %offset = ashr i64 %tag, 8\n"
      + "  %payload = extractvalue %UnoVal %list, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %node_kind_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 1\n"
      + "  %node_kind = load i64, ptr %node_kind_ptr, align 8\n"
      + "  %array = icmp eq i64 %node_kind, 0\n"
      + "  br i1 %array, label %return_array, label %cache\n"
      + "return_array:\n"
      + "  %array_items = getelementptr %UnoArcList, ptr %header, i64 1\n"
      + "  %array_view = getelementptr %UnoVal, ptr %array_items, i64 %offset\n"
      + "  ret ptr %array_view\n"
      + "cache:\n"
      + "  %cache_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 5\n"
      + "  %existing = load atomic ptr, ptr %cache_ptr acquire, align 8\n"
      + "  %missing = icmp eq ptr %existing, null\n"
      + "  br i1 %missing, label %size, label %return_existing\n"
      + "size:\n"
      + "  %node_length_ptr = getelementptr %UnoArcList, ptr %header, i64 0, i32 2\n"
      + "  %node_length = load i64, ptr %node_length_ptr, align 8\n"
      + "  %item_size = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %node_length, i64 16)\n"
      + "  %item_bytes = extractvalue { i64, i1 } %item_size, 0\n"
      + "  %item_overflow = extractvalue { i64, i1 } %item_size, 1\n"
      + "  %metadata = ptrtoint ptr getelementptr (%UnoArcListCache, ptr null, i64 1) to i64\n"
      + "  %total_result = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %metadata, i64 %item_bytes)\n"
      + "  %total = extractvalue { i64, i1 } %total_result, 0\n"
      + "  %total_overflow = extractvalue { i64, i1 } %total_result, 1\n"
      + "  %overflow = or i1 %item_overflow, %total_overflow\n"
      + "  br i1 %overflow, label %failed, label %reserve\n"
      + "reserve:\n"
      + "  call void @uno_managed_reserve(i64 %total)\n"
      + "  %candidate = call ptr @malloc(i64 %total)\n"
      + "  %allocation_missing = icmp eq ptr %candidate, null\n"
      + "  br i1 %allocation_missing, label %rollback, label %fill\n"
      + "fill:\n"
      + "  %candidate_charge_ptr = getelementptr %UnoArcListCache, ptr %candidate, i64 0, i32 0\n"
      + "  store i64 %total, ptr %candidate_charge_ptr, align 8\n"
      + "  %candidate_count_ptr = getelementptr %UnoArcListCache, ptr %candidate, i64 0, i32 1\n"
      + "  store i64 %node_length, ptr %candidate_count_ptr, align 8\n"
      + "  %candidate_items = getelementptr %UnoArcListCache, ptr %candidate, i64 1\n"
      + "  call void @uno_arc_list_fill(ptr %header, ptr %candidate_items)\n"
      + "  %published_pair = cmpxchg ptr %cache_ptr, ptr null, ptr %candidate acq_rel acquire\n"
      + "  %published_prior = extractvalue { ptr, i1 } %published_pair, 0\n"
      + "  %published = extractvalue { ptr, i1 } %published_pair, 1\n"
      + "  br i1 %published, label %return_candidate, label %lost\n"
      + "lost:\n"
      + "  call void @free(ptr %candidate)\n"
      + "  call void @uno_managed_release(i64 %total)\n"
      + "  br label %return_prior\n"
      + "return_existing:\n"
      + "  br label %return_prior\n"
      + "return_prior:\n"
      + "  %prior = phi ptr [ %existing, %return_existing ], [ %published_prior, %lost ]\n"
      + "  %prior_items = getelementptr %UnoArcListCache, ptr %prior, i64 1\n"
      + "  %prior_view = getelementptr %UnoVal, ptr %prior_items, i64 %offset\n"
      + "  ret ptr %prior_view\n"
      + "return_candidate:\n"
      + "  %candidate_view = getelementptr %UnoVal, ptr %candidate_items, i64 %offset\n"
      + "  ret ptr %candidate_view\n"
      + "rollback:\n"
      + "  call void @uno_managed_release(i64 %total)\n"
      + "  br label %failed\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_list_probe(%UnoVal %depth_value) {\nentry:\n"
      + "  %baseline_live = call i64 @uno_arc_live_objects_now()\n"
      + "  %baseline_managed_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %depth = call i64 @uno_as_int(%UnoVal %depth_value)\n"
      + "  %depth_valid = icmp sgt i64 %depth, 0\n"
      + "  br i1 %depth_valid, label %small, label %failed\n"
      + "small:\n"
      + "  %source_items = alloca [3 x %UnoVal], align 8\n"
      + "  %source0 = getelementptr [3 x %UnoVal], ptr %source_items, i64 0, i64 0\n"
      + "  %source1 = getelementptr [3 x %UnoVal], ptr %source_items, i64 0, i64 1\n"
    )
    let =builder11 = appendBuilder(builder: builder10, text: ""
      + "  %source2 = getelementptr [3 x %UnoVal], ptr %source_items, i64 0, i64 2\n"
      + "  store %UnoVal { i64 1, i64 1 }, ptr %source0, align 8\n"
      + "  store %UnoVal { i64 1, i64 2 }, ptr %source1, align 8\n"
      + "  store %UnoVal { i64 1, i64 3 }, ptr %source2, align 8\n"
      + "  %source = call %UnoVal @uno_arc_list_array(ptr %source_items, i64 3)\n"
      + "  %suffix = call %UnoVal @uno_arc_list_drop(%UnoVal %source, i64 1)\n"
      + "  call void @uno_arc_release(%UnoVal %source)\n"
      + "  %prepended = call %UnoVal @uno_arc_list_prepend(%UnoVal { i64 1, i64 0 }, %UnoVal %suffix)\n"
      + "  call void @uno_arc_release(%UnoVal %suffix)\n"
      + "  %appended = call %UnoVal @uno_arc_list_append(%UnoVal { i64 1, i64 4 }, %UnoVal %prepended)\n"
      + "  call void @uno_arc_release(%UnoVal %prepended)\n"
      + "  %expected_items = alloca [4 x %UnoVal], align 8\n"
      + "  %expected0 = getelementptr [4 x %UnoVal], ptr %expected_items, i64 0, i64 0\n"
      + "  %expected1 = getelementptr [4 x %UnoVal], ptr %expected_items, i64 0, i64 1\n"
      + "  %expected2 = getelementptr [4 x %UnoVal], ptr %expected_items, i64 0, i64 2\n"
      + "  %expected3 = getelementptr [4 x %UnoVal], ptr %expected_items, i64 0, i64 3\n"
      + "  store %UnoVal { i64 1, i64 0 }, ptr %expected0, align 8\n"
      + "  store %UnoVal { i64 1, i64 2 }, ptr %expected1, align 8\n"
      + "  store %UnoVal { i64 1, i64 3 }, ptr %expected2, align 8\n"
      + "  store %UnoVal { i64 1, i64 4 }, ptr %expected3, align 8\n"
      + "  %expected = call %UnoVal @uno_arc_list_array(ptr %expected_items, i64 4)\n"
      + "  %equal = call i1 @uno_arc_value_equal(%UnoVal %appended, %UnoVal %expected)\n"
      + "  %materialized = call ptr @uno_arc_list_materialize(%UnoVal %appended)\n"
      + "  %flat0 = load %UnoVal, ptr %materialized, align 8\n"
      + "  %flat3_slot = getelementptr %UnoVal, ptr %materialized, i64 3\n"
      + "  %flat3 = load %UnoVal, ptr %flat3_slot, align 8\n"
      + "  %flat0_payload = extractvalue %UnoVal %flat0, 1\n"
      + "  %flat3_payload = extractvalue %UnoVal %flat3, 1\n"
      + "  %flat0_valid = icmp eq i64 %flat0_payload, 0\n"
      + "  %flat3_valid = icmp eq i64 %flat3_payload, 4\n"
      + "  %flat_valid = and i1 %flat0_valid, %flat3_valid\n"
      + "  call void @uno_arc_release(%UnoVal %expected)\n"
      + "  call void @uno_arc_release(%UnoVal %appended)\n"
      + "  %empty = call %UnoVal @uno_arc_list_empty()\n"
      + "  br label %build_loop\n"
      + "build_loop:\n"
      + "  %build_index = phi i64 [ 0, %small ], [ %build_next, %build_body ]\n"
      + "  %deep = phi %UnoVal [ %empty, %small ], [ %next_deep, %build_body ]\n"
      + "  %build_done = icmp eq i64 %build_index, %depth\n"
      + "  br i1 %build_done, label %traverse_start, label %build_body\n"
      + "build_body:\n"
      + "  %build_item = insertvalue %UnoVal { i64 1, i64 0 }, i64 %build_index, 1\n"
      + "  %next_deep = call %UnoVal @uno_arc_list_prepend(%UnoVal %build_item, %UnoVal %deep)\n"
      + "  call void @uno_arc_release(%UnoVal %deep)\n"
      + "  %build_next = add nuw i64 %build_index, 1\n"
      + "  br label %build_loop\n"
      + "traverse_start:\n"
      + "  call void @uno_arc_retain(%UnoVal %deep)\n"
      + "  br label %traverse_loop\n"
      + "traverse_loop:\n"
      + "  %traverse_index = phi i64 [ 0, %traverse_start ], [ %traverse_next, %traverse_body ]\n"
      + "  %current = phi %UnoVal [ %deep, %traverse_start ], [ %tail, %traverse_body ]\n"
      + "  %walk_done = icmp eq i64 %traverse_index, %depth\n"
      + "  br i1 %walk_done, label %traverse_done, label %traverse_body\n"
      + "traverse_body:\n"
      + "  %head = call %UnoVal @uno_arc_list_project(%UnoVal %current, i64 0)\n"
      + "  %tail = call %UnoVal @uno_arc_list_drop(%UnoVal %current, i64 1)\n"
      + "  call void @uno_arc_release(%UnoVal %head)\n"
      + "  call void @uno_arc_release(%UnoVal %current)\n"
      + "  %traverse_next = add nuw i64 %traverse_index, 1\n"
      + "  br label %traverse_loop\n"
      + "traverse_done:\n"
      + "  %tail_length = call i64 @uno_arc_list_length(%UnoVal %current)\n"
      + "  %tail_empty = icmp eq i64 %tail_length, 0\n"
      + "  call void @uno_arc_release(%UnoVal %current)\n"
      + "  call void @uno_arc_release(%UnoVal %deep)\n"
      + "  %live = call i64 @uno_arc_live_objects_now()\n"
      + "  %all_freed = icmp eq i64 %live, %baseline_live\n"
      + "  %managed_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %budget_returned = icmp eq i64 %managed_bytes, %baseline_managed_bytes\n"
      + "  %semantics0 = and i1 %equal, %flat_valid\n"
      + "  %semantics = and i1 %semantics0, %tail_empty\n"
      + "  %lifetime = and i1 %all_freed, %budget_returned\n"
      + "  %passed = and i1 %semantics, %lifetime\n"
      + "  br i1 %passed, label %done, label %failed\n"
      + "done:\n"
      + "  ret %UnoVal { i64 1, i64 42 }\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_list_invalid_probe(%UnoVal %mode_value) {\nentry:\n"
      + "  %mode = call i64 @uno_as_int(%UnoVal %mode_value)\n"
      + "  %negative = icmp eq i64 %mode, 0\n"
      + "  br i1 %negative, label %invalid_length, label %out_of_bounds\n"
      + "invalid_length:\n"
      + "  %invalid = call %UnoVal @uno_arc_list_array(ptr null, i64 -1)\n"
      + "  ret %UnoVal %invalid\n"
      + "out_of_bounds:\n"
      + "  %empty = call %UnoVal @uno_arc_list_empty()\n"
      + "  %invalid_item = call %UnoVal @uno_arc_list_project(%UnoVal %empty, i64 0)\n"
      + "  ret %UnoVal %invalid_item\n}\n\n"
      + "define i1 @uno_arc_schema_equal(ptr %left, ptr %right) {\nentry:\n"
      + "  %same = icmp eq ptr %left, %right\n"
      + "  br i1 %same, label %equal, label %compare_header\n"
      + "compare_header:\n"
      + "  %left_name_ptr = getelementptr %UnoArcSchema, ptr %left, i64 0, i32 0\n"
      + "  %right_name_ptr = getelementptr %UnoArcSchema, ptr %right, i64 0, i32 0\n"
      + "  %left_name = load ptr, ptr %left_name_ptr, align 8\n"
      + "  %right_name = load ptr, ptr %right_name_ptr, align 8\n"
      + "  %name_order = call i32 @strcmp(ptr %left_name, ptr %right_name)\n"
      + "  %same_name = icmp eq i32 %name_order, 0\n"
      + "  %left_tag_ptr = getelementptr %UnoArcSchema, ptr %left, i64 0, i32 1\n"
      + "  %right_tag_ptr = getelementptr %UnoArcSchema, ptr %right, i64 0, i32 1\n"
      + "  %left_tag = load i64, ptr %left_tag_ptr, align 8\n"
      + "  %right_tag = load i64, ptr %right_tag_ptr, align 8\n"
      + "  %same_tag = icmp eq i64 %left_tag, %right_tag\n"
      + "  %left_count_ptr = getelementptr %UnoArcSchema, ptr %left, i64 0, i32 2\n"
      + "  %right_count_ptr = getelementptr %UnoArcSchema, ptr %right, i64 0, i32 2\n"
      + "  %left_count = load i64, ptr %left_count_ptr, align 8\n"
      + "  %right_count = load i64, ptr %right_count_ptr, align 8\n"
      + "  %same_count = icmp eq i64 %left_count, %right_count\n"
      + "  %same_header0 = and i1 %same_name, %same_tag\n"
      + "  %same_header = and i1 %same_header0, %same_count\n"
      + "  br i1 %same_header, label %fields, label %not_equal\n"
      + "fields:\n"
      + "  %left_fields_ptr = getelementptr %UnoArcSchema, ptr %left, i64 0, i32 3\n"
      + "  %right_fields_ptr = getelementptr %UnoArcSchema, ptr %right, i64 0, i32 3\n"
      + "  %left_fields = load ptr, ptr %left_fields_ptr, align 8\n"
      + "  %right_fields = load ptr, ptr %right_fields_ptr, align 8\n"
      + "  br label %loop\n"
      + "loop:\n"
      + "  %index = phi i64 [ 0, %fields ], [ %next, %matched ]\n"
      + "  %done = icmp eq i64 %index, %left_count\n"
      + "  br i1 %done, label %equal, label %body\n"
      + "body:\n"
      + "  %left_slot = getelementptr %UnoArcField, ptr %left_fields, i64 %index\n"
      + "  %right_slot = getelementptr %UnoArcField, ptr %right_fields, i64 %index\n"
      + "  %left_label = load %UnoArcField, ptr %left_slot, align 8\n"
    )
    let =builder12 = appendBuilder(builder: builder11, text: ""
      + "  %right_label = load %UnoArcField, ptr %right_slot, align 8\n"
      + "  %left_field = extractvalue %UnoArcField %left_label, 0\n"
      + "  %right_field = extractvalue %UnoArcField %right_label, 0\n"
      + "  %left_length = extractvalue %UnoArcField %left_label, 1\n"
      + "  %right_length = extractvalue %UnoArcField %right_label, 1\n"
      + "  %field_equal = call i1 @uno_arc_field_equal(ptr %left_field, i64 %left_length, ptr %right_field, i64 %right_length)\n"
      + "  br i1 %field_equal, label %matched, label %not_equal\n"
      + "matched:\n"
      + "  %next = add nuw i64 %index, 1\n"
      + "  br label %loop\n"
      + "equal:\n  ret i1 true\n"
      + "not_equal:\n  ret i1 false\n}\n\n"
      + "define i1 @uno_arc_value_equal(%UnoVal %left, %UnoVal %right) {\nentry:\n"
      + "  %left_tag = extractvalue %UnoVal %left, 0\n"
      + "  %right_tag = extractvalue %UnoVal %right, 0\n"
      + "  %left_payload = extractvalue %UnoVal %left, 1\n"
      + "  %right_payload = extractvalue %UnoVal %right, 1\n"
      + "  %same_tag = icmp eq i64 %left_tag, %right_tag\n"
      + "  %same_payload = icmp eq i64 %left_payload, %right_payload\n"
      + "  %identical = and i1 %same_tag, %same_payload\n"
      + "  br i1 %identical, label %equal, label %scalar_check\n"
      + "; Unit, Int and Bool with one tag are equal exactly when their payloads are.\n"
      + "scalar_check:\n"
      + "  %exact_scalar = icmp ult i64 %left_tag, 3\n"
      + "  %same_exact_scalar = and i1 %same_tag, %exact_scalar\n"
      + "  br i1 %same_exact_scalar, label %not_equal, label %classify\n"
      + "classify:\n"
      + "  %left_low_tag = and i64 %left_tag, 255\n"
      + "  %right_low_tag = and i64 %right_tag, 255\n"
      + "  %left_list = icmp eq i64 %left_low_tag, 14\n"
      + "  %right_list = icmp eq i64 %right_low_tag, 14\n"
      + "  %both_lists = and i1 %left_list, %right_list\n"
      + "  %any_list = or i1 %left_list, %right_list\n"
      + "  br i1 %both_lists, label %list_lengths, label %list_mismatch_check\n"
      + "list_mismatch_check:\n"
      + "  br i1 %any_list, label %not_equal, label %managed_classify\n"
      + "managed_classify:\n"
      + "  %left_managed = icmp eq i64 %left_tag, 13\n"
      + "  %right_managed = icmp eq i64 %right_tag, 13\n"
      + "  %both_managed = and i1 %left_managed, %right_managed\n"
      + "  br i1 %both_managed, label %managed, label %fallback\n"
      + "list_lengths:\n"
      + "  %left_list_length = call i64 @uno_arc_list_length(%UnoVal %left)\n"
      + "  %right_list_length = call i64 @uno_arc_list_length(%UnoVal %right)\n"
      + "  %same_list_length = icmp eq i64 %left_list_length, %right_list_length\n"
      + "  br i1 %same_list_length, label %list_loop, label %not_equal\n"
      + "list_loop:\n"
      + "  %list_index = phi i64 [ 0, %list_lengths ], [ %list_next, %list_match ]\n"
      + "  %lists_done = icmp eq i64 %list_index, %left_list_length\n"
      + "  br i1 %lists_done, label %equal, label %list_body\n"
      + "list_body:\n"
      + "  %left_list_item = call %UnoVal @uno_arc_list_project(%UnoVal %left, i64 %list_index)\n"
      + "  %right_list_item = call %UnoVal @uno_arc_list_project(%UnoVal %right, i64 %list_index)\n"
      + "  %list_item_equal = call i1 @uno_arc_value_equal(%UnoVal %left_list_item, %UnoVal %right_list_item)\n"
      + "  call void @uno_arc_release(%UnoVal %left_list_item)\n"
      + "  call void @uno_arc_release(%UnoVal %right_list_item)\n"
      + "  br i1 %list_item_equal, label %list_match, label %not_equal\n"
      + "list_match:\n"
      + "  %list_next = add nuw i64 %list_index, 1\n"
      + "  br label %list_loop\n"
      + "managed:\n"
      + "  %left_header = inttoptr i64 %left_payload to ptr\n"
      + "  %right_header = inttoptr i64 %right_payload to ptr\n"
      + "  %left_kind_ptr = getelementptr %UnoObjectHeader, ptr %left_header, i64 0, i32 1\n"
      + "  %right_kind_ptr = getelementptr %UnoObjectHeader, ptr %right_header, i64 0, i32 1\n"
      + "  %left_kind = load i64, ptr %left_kind_ptr, align 8\n"
      + "  %right_kind = load i64, ptr %right_kind_ptr, align 8\n"
      + "  %same_kind = icmp eq i64 %left_kind, %right_kind\n"
      + "  br i1 %same_kind, label %dispatch, label %not_equal\n"
      + "dispatch:\n"
      + "  switch i64 %left_kind, label %not_equal [ i64 1, label %children i64 2, label %strings i64 3, label %wrappers i64 4, label %named ]\n"
      + "strings:\n"
      + "  %left_byte_count_ptr = getelementptr %UnoArcString, ptr %left_header, i64 0, i32 1\n"
      + "  %right_byte_count_ptr = getelementptr %UnoArcString, ptr %right_header, i64 0, i32 1\n"
      + "  %left_byte_count = load i64, ptr %left_byte_count_ptr, align 8\n"
      + "  %right_byte_count = load i64, ptr %right_byte_count_ptr, align 8\n"
      + "  %same_byte_count = icmp eq i64 %left_byte_count, %right_byte_count\n"
      + "  br i1 %same_byte_count, label %compare_bytes, label %not_equal\n"
      + "compare_bytes:\n"
      + "  %left_data_ptr = getelementptr %UnoArcString, ptr %left_header, i64 0, i32 6\n"
      + "  %right_data_ptr = getelementptr %UnoArcString, ptr %right_header, i64 0, i32 6\n"
      + "  %left_data = load ptr, ptr %left_data_ptr, align 8\n"
      + "  %right_data = load ptr, ptr %right_data_ptr, align 8\n"
      + "  %byte_order = call i32 @memcmp(ptr %left_data, ptr %right_data, i64 %left_byte_count)\n"
      + "  %bytes_equal = icmp eq i32 %byte_order, 0\n"
      + "  br i1 %bytes_equal, label %equal, label %not_equal\n"
      + "wrappers:\n"
      + "  %left_wrapper_tag_ptr = getelementptr %UnoArcWrapper, ptr %left_header, i64 0, i32 1\n"
      + "  %right_wrapper_tag_ptr = getelementptr %UnoArcWrapper, ptr %right_header, i64 0, i32 1\n"
      + "  %left_wrapper_tag = load i64, ptr %left_wrapper_tag_ptr, align 8\n"
      + "  %right_wrapper_tag = load i64, ptr %right_wrapper_tag_ptr, align 8\n"
      + "  %same_wrapper_tag = icmp eq i64 %left_wrapper_tag, %right_wrapper_tag\n"
      + "  br i1 %same_wrapper_tag, label %wrapper_children, label %not_equal\n"
      + "wrapper_children:\n"
      + "  %left_wrapper_child_ptr = getelementptr %UnoArcWrapper, ptr %left_header, i64 0, i32 2\n"
      + "  %right_wrapper_child_ptr = getelementptr %UnoArcWrapper, ptr %right_header, i64 0, i32 2\n"
      + "  %left_wrapper_child = load %UnoVal, ptr %left_wrapper_child_ptr, align 8\n"
      + "  %right_wrapper_child = load %UnoVal, ptr %right_wrapper_child_ptr, align 8\n"
      + "  %wrapper_equal = call i1 @uno_arc_value_equal(%UnoVal %left_wrapper_child, %UnoVal %right_wrapper_child)\n"
      + "  br i1 %wrapper_equal, label %equal, label %not_equal\n"
      + "named:\n"
      + "  %left_schema_ptr = getelementptr %UnoArcNamed, ptr %left_header, i64 0, i32 1\n"
      + "  %right_schema_ptr = getelementptr %UnoArcNamed, ptr %right_header, i64 0, i32 1\n"
      + "  %left_schema = load ptr, ptr %left_schema_ptr, align 8\n"
      + "  %right_schema = load ptr, ptr %right_schema_ptr, align 8\n"
      + "  %same_schema = call i1 @uno_arc_schema_equal(ptr %left_schema, ptr %right_schema)\n"
      + "  br i1 %same_schema, label %named_children, label %not_equal\n"
      + "named_children:\n"
      + "  %left_named_count_ptr = getelementptr %UnoArcNamed, ptr %left_header, i64 0, i32 2\n"
      + "  %named_count = load i64, ptr %left_named_count_ptr, align 8\n"
      + "  %left_named_children = getelementptr %UnoArcNamed, ptr %left_header, i64 1\n"
      + "  %right_named_children = getelementptr %UnoArcNamed, ptr %right_header, i64 1\n"
      + "  br label %named_loop\n"
      + "named_loop:\n"
      + "  %named_index = phi i64 [ 0, %named_children ], [ %named_next, %named_match ]\n"
      + "  %named_done = icmp eq i64 %named_index, %named_count\n"
      + "  br i1 %named_done, label %equal, label %named_body\n"
      + "named_body:\n"
      + "  %left_named_slot = getelementptr %UnoVal, ptr %left_named_children, i64 %named_index\n"
      + "  %right_named_slot = getelementptr %UnoVal, ptr %right_named_children, i64 %named_index\n"
      + "  %left_named_child = load %UnoVal, ptr %left_named_slot, align 8\n"
      + "  %right_named_child = load %UnoVal, ptr %right_named_slot, align 8\n"
      + "  %named_child_equal = call i1 @uno_arc_value_equal(%UnoVal %left_named_child, %UnoVal %right_named_child)\n"
      + "  br i1 %named_child_equal, label %named_match, label %not_equal\n"
      + "named_match:\n"
      + "  %named_next = add nuw i64 %named_index, 1\n"
      + "  br label %named_loop\n"
      + "children:\n"
      + "  %left_count_ptr = getelementptr %UnoArcChildren, ptr %left_header, i64 0, i32 1\n"
      + "  %right_count_ptr = getelementptr %UnoArcChildren, ptr %right_header, i64 0, i32 1\n"
      + "  %left_count = load i64, ptr %left_count_ptr, align 8\n"
      + "  %right_count = load i64, ptr %right_count_ptr, align 8\n"
      + "  %same_count = icmp eq i64 %left_count, %right_count\n"
      + "  br i1 %same_count, label %children_loop_start, label %not_equal\n"
      + "children_loop_start:\n"
      + "  %left_children = getelementptr %UnoArcChildren, ptr %left_header, i64 1\n"
    )
    let =builder13 = appendBuilder(builder: builder12, text: ""
      + "  %right_children = getelementptr %UnoArcChildren, ptr %right_header, i64 1\n"
      + "  br label %children_loop\n"
      + "children_loop:\n"
      + "  %child_index = phi i64 [ 0, %children_loop_start ], [ %child_next, %child_match ]\n"
      + "  %children_done = icmp eq i64 %child_index, %left_count\n"
      + "  br i1 %children_done, label %equal, label %children_body\n"
      + "children_body:\n"
      + "  %left_slot = getelementptr %UnoVal, ptr %left_children, i64 %child_index\n"
      + "  %right_slot = getelementptr %UnoVal, ptr %right_children, i64 %child_index\n"
      + "  %left_child = load %UnoVal, ptr %left_slot, align 8\n"
      + "  %right_child = load %UnoVal, ptr %right_slot, align 8\n"
      + "  %child_equal = call i1 @uno_arc_value_equal(%UnoVal %left_child, %UnoVal %right_child)\n"
      + "  br i1 %child_equal, label %child_match, label %not_equal\n"
      + "child_match:\n"
      + "  %child_next = add nuw i64 %child_index, 1\n"
      + "  br label %children_loop\n"
      + "fallback:\n"
      + "  %left_int = icmp eq i64 %left_tag, 1\n"
      + "  %right_int = icmp eq i64 %right_tag, 1\n"
      + "  %left_float = icmp eq i64 %left_tag, 12\n"
      + "  %right_float = icmp eq i64 %right_tag, 12\n"
      + "  %left_numeric = or i1 %left_int, %left_float\n"
      + "  %right_numeric = or i1 %right_int, %right_float\n"
      + "  %both_numeric = and i1 %left_numeric, %right_numeric\n"
      + "  br i1 %both_numeric, label %numeric, label %not_equal\n"
      + "numeric:\n"
      + "  %left_integer_float = sitofp i64 %left_payload to double\n"
      + "  %left_raw_float = bitcast i64 %left_payload to double\n"
      + "  %left_number = select i1 %left_int, double %left_integer_float, double %left_raw_float\n"
      + "  %right_integer_float = sitofp i64 %right_payload to double\n"
      + "  %right_raw_float = bitcast i64 %right_payload to double\n"
      + "  %right_number = select i1 %right_int, double %right_integer_float, double %right_raw_float\n"
      + "  %numeric_equal = fcmp oeq double %left_number, %right_number\n"
      + "  ret i1 %numeric_equal\n"
      + "equal:\n"
      + "  ret i1 true\n"
      + "not_equal:\n"
      + "  ret i1 false\n}\n\n"
      + "define %UnoVal @uno_arc_closure_allocate(ptr %code, ptr %owning_code, i64 %arity, %UnoVal %environment) {\nentry:\n"
      + "  %code_missing = icmp eq ptr %code, null\n"
      + "  %arity_nonnegative = icmp sge i64 %arity, 0\n"
      + "  %invalid_arity = xor i1 %arity_nonnegative, true\n"
      + "  %invalid = or i1 %code_missing, %invalid_arity\n"
      + "  br i1 %invalid, label %failed, label %allocate\n"
      + "allocate:\n"
      + "  %bytes = ptrtoint ptr getelementptr (%UnoArcClosure, ptr null, i64 1) to i64\n"
      + "  %header = call ptr @uno_arc_block_allocate(i64 %bytes)\n"
      + "  br label %initialize\n"
      + "initialize:\n"
      + "  %count_ptr = getelementptr %UnoArcClosure, ptr %header, i64 0, i32 0, i32 0\n"
      + "  %init_rc = call i64 @uno_arc_initial_refcount()\n  store atomic i64 %init_rc, ptr %count_ptr monotonic, align 8\n"
      + "  %kind_ptr = getelementptr %UnoArcClosure, ptr %header, i64 0, i32 0, i32 1\n"
      + "  store i64 5, ptr %kind_ptr, align 8\n"
      + "  %charge_ptr = getelementptr %UnoArcClosure, ptr %header, i64 0, i32 0, i32 2\n"
      + "  store i64 %bytes, ptr %charge_ptr, align 8\n"
      + "  %code_ptr = getelementptr %UnoArcClosure, ptr %header, i64 0, i32 1\n"
      + "  store ptr %code, ptr %code_ptr, align 8\n  %owning_code_ptr = getelementptr %UnoArcClosure, ptr %header, i64 0, i32 4\n  store ptr %owning_code, ptr %owning_code_ptr, align 8\n"
      + "  %arity_ptr = getelementptr %UnoArcClosure, ptr %header, i64 0, i32 2\n"
      + "  store i64 %arity, ptr %arity_ptr, align 8\n"
      + "  %environment_ptr = getelementptr %UnoArcClosure, ptr %header, i64 0, i32 3\n"
      + "  call void @uno_arc_retain(%UnoVal %environment)\n"
      + "  store %UnoVal %environment, ptr %environment_ptr, align 8\n"
      + "  call void @uno_arc_live_inc()\n"
      + "  %payload = ptrtoint ptr %header to i64\n"
      + "  %tagged = insertvalue %UnoVal zeroinitializer, i64 13, 0\n"
      + "  %value = insertvalue %UnoVal %tagged, i64 %payload, 1\n"
      + "  ret %UnoVal %value\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_closure_apply1(%UnoVal %closure, %UnoVal %a0) {\nentry:\n  %descriptor = call %UnoClosureEntry @uno_closure_borrow_entry(%UnoVal %closure, i64 1)\n  %code = extractvalue %UnoClosureEntry %descriptor, 0\n  %environment = extractvalue %UnoClosureEntry %descriptor, 2\n  %result = call %UnoVal %code(%UnoVal %environment, %UnoVal %a0)\n  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_arc_closure_probe_code(%UnoVal %environment, %UnoVal %argument) {\nentry:\n"
      + "  %captured = call %UnoVal @uno_arc_wrapper_project(%UnoVal %environment)\n"
      + "  %captured_int = call i64 @uno_as_int(%UnoVal %captured)\n"
      + "  %argument_int = call i64 @uno_as_int(%UnoVal %argument)\n"
      + "  %sum = add nsw i64 %captured_int, %argument_int\n"
      + "  call void @uno_arc_release(%UnoVal %captured)\n"
      + "  %result = insertvalue %UnoVal { i64 1, i64 0 }, i64 %sum, 1\n"
      + "  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_arc_closure_chain_code(%UnoVal %environment) {\nentry:\n"
      + "  call void @uno_arc_retain(%UnoVal %environment)\n"
      + "  ret %UnoVal %environment\n}\n\n"
      + "define %UnoVal @uno_arc_closure_probe(%UnoVal %unused) {\nentry:\n"
      + "  %baseline_live = call i64 @uno_arc_live_objects_now()\n"
      + "  %baseline_managed_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %environment = call %UnoVal @uno_arc_wrapper_allocate(i64 5, %UnoVal { i64 1, i64 10 })\n"
      + "  %closure = call %UnoVal @uno_arc_closure_allocate(ptr @uno_arc_closure_probe_code, ptr null, i64 1, %UnoVal %environment)\n"
      + "  call void @uno_arc_release(%UnoVal %environment)\n"
      + "  call void @uno_arc_retain(%UnoVal %closure)\n"
      + "  call void @uno_arc_release(%UnoVal %closure)\n"
      + "  %result = call %UnoVal @uno_arc_closure_apply1(%UnoVal %closure, %UnoVal { i64 1, i64 32 })\n"
      + "  %result_tag = extractvalue %UnoVal %result, 0\n"
      + "  %result_payload = extractvalue %UnoVal %result, 1\n"
      + "  %tag_valid = icmp eq i64 %result_tag, 1\n"
      + "  %value_valid = icmp eq i64 %result_payload, 42\n"
      + "  %result_valid = and i1 %tag_valid, %value_valid\n"
      + "  call void @uno_arc_release(%UnoVal %result)\n"
      + "  call void @uno_arc_release(%UnoVal %closure)\n"
      + "  %depth = call i64 @uno_as_int(%UnoVal %unused)\n"
      + "  %depth_valid = icmp sge i64 %depth, 0\n"
      + "  br i1 %depth_valid, label %chain_loop, label %failed\n"
      + "chain_loop:\n"
      + "  %chain_index = phi i64 [ 0, %entry ], [ %chain_next, %chain_body ]\n"
      + "  %chain = phi %UnoVal [ zeroinitializer, %entry ], [ %next_chain, %chain_body ]\n"
      + "  %chain_done = icmp eq i64 %chain_index, %depth\n"
      + "  br i1 %chain_done, label %chain_release, label %chain_body\n"
      + "chain_body:\n"
      + "  %next_chain = call %UnoVal @uno_arc_closure_allocate(ptr @uno_arc_closure_chain_code, ptr null, i64 0, %UnoVal %chain)\n"
      + "  call void @uno_arc_release(%UnoVal %chain)\n"
      + "  %chain_next = add nuw i64 %chain_index, 1\n"
      + "  br label %chain_loop\n"
      + "chain_release:\n"
      + "  call void @uno_arc_release(%UnoVal %chain)\n"
      + "  %live = call i64 @uno_arc_live_objects_now()\n"
      + "  %all_freed = icmp eq i64 %live, %baseline_live\n"
      + "  %managed_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %budget_returned = icmp eq i64 %managed_bytes, %baseline_managed_bytes\n"
      + "  %lifetime_valid = and i1 %all_freed, %budget_returned\n"
      + "  %passed = and i1 %result_valid, %lifetime_valid\n"
      + "  br i1 %passed, label %done, label %failed\n"
      + "done:\n"
      + "  ret %UnoVal { i64 1, i64 42 }\n"
      + "failed:\n"
    )
    let =builder14 = appendBuilder(builder: builder13, text: ""
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_closure_invalid_probe(%UnoVal %mode_value) {\nentry:\n"
      + "  %mode = call i64 @uno_as_int(%UnoVal %mode_value)\n"
      + "  %missing_code = icmp eq i64 %mode, 0\n"
      + "  br i1 %missing_code, label %allocate, label %arity\n"
      + "allocate:\n"
      + "  %invalid_closure = call %UnoVal @uno_arc_closure_allocate(ptr null, ptr null, i64 1, %UnoVal zeroinitializer)\n"
      + "  ret %UnoVal %invalid_closure\n"
      + "arity:\n"
      + "  %closure = call %UnoVal @uno_arc_closure_allocate(ptr @uno_arc_closure_probe_code, ptr null, i64 2, %UnoVal zeroinitializer)\n"
      + "  %invalid_result = call %UnoVal @uno_arc_closure_apply1(%UnoVal %closure, %UnoVal zeroinitializer)\n"
      + "  ret %UnoVal %invalid_result\n}\n\n"
      + "define %UnoVal @uno_arc_allocate(i64 %child_count) {\nentry:\n"
      + "  %negative = icmp slt i64 %child_count, 0\n"
      + "  %too_many = icmp ugt i64 %child_count, 576460752303423486\n"
      + "  %invalid = or i1 %negative, %too_many\n"
      + "  br i1 %invalid, label %failed_invalid, label %size\n"
      + "size:\n"
      + "  %child_bytes = mul i64 %child_count, 16\n"
      + "  %bytes = add i64 %child_bytes, 32\n"
      + "  call void @uno_managed_reserve(i64 %bytes)\n"
      + "  %header = call ptr @malloc(i64 %bytes)\n"
      + "  %missing = icmp eq ptr %header, null\n"
      + "  br i1 %missing, label %failed_reserved, label %initialize\n"
      + "initialize:\n"
      + "  %count_ptr = getelementptr %UnoArcChildren, ptr %header, i64 0, i32 0, i32 0\n"
      + "  %init_rc = call i64 @uno_arc_initial_refcount()\n  store atomic i64 %init_rc, ptr %count_ptr monotonic, align 8\n"
      + "  %kind_ptr = getelementptr %UnoArcChildren, ptr %header, i64 0, i32 0, i32 1\n"
      + "  store i64 1, ptr %kind_ptr, align 8\n"
      + "  %bytes_ptr = getelementptr %UnoArcChildren, ptr %header, i64 0, i32 0, i32 2\n"
      + "  store i64 %bytes, ptr %bytes_ptr, align 8\n"
      + "  %length_ptr = getelementptr %UnoArcChildren, ptr %header, i64 0, i32 1\n"
      + "  store i64 %child_count, ptr %length_ptr, align 8\n"
      + "  %children = getelementptr %UnoArcChildren, ptr %header, i64 1\n"
      + "  br label %clear_loop\n"
      + "clear_loop:\n"
      + "  %index = phi i64 [ 0, %initialize ], [ %next, %clear_body ]\n"
      + "  %done = icmp eq i64 %index, %child_count\n"
      + "  br i1 %done, label %publish, label %clear_body\n"
      + "clear_body:\n"
      + "  %slot = getelementptr %UnoVal, ptr %children, i64 %index\n"
      + "  store %UnoVal zeroinitializer, ptr %slot, align 8\n"
      + "  %next = add nuw i64 %index, 1\n"
      + "  br label %clear_loop\n"
      + "publish:\n"
      + "  call void @uno_arc_live_inc()\n"
      + "  %payload = ptrtoint ptr %header to i64\n"
      + "  %tagged = insertvalue %UnoVal zeroinitializer, i64 13, 0\n"
      + "  %result = insertvalue %UnoVal %tagged, i64 %payload, 1\n"
      + "  ret %UnoVal %result\n"
      + "failed_reserved:\n"
      + "  call void @uno_managed_release(i64 %bytes)\n"
      + "  br label %failed_invalid\n"
      + "failed_invalid:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define void @uno_arc_initialize_child(%UnoVal %parent, i64 %index, %UnoVal %child) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %parent, 0\n"
      + "  %managed = icmp eq i64 %tag, 13\n"
      + "  br i1 %managed, label %bounds, label %failed\n"
      + "bounds:\n"
      + "  %payload = extractvalue %UnoVal %parent, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %kind_ptr = getelementptr %UnoObjectHeader, ptr %header, i64 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %children_kind = icmp eq i64 %kind, 1\n"
      + "  br i1 %children_kind, label %children_bounds, label %failed\n"
      + "children_bounds:\n"
      + "  %length_ptr = getelementptr %UnoArcChildren, ptr %header, i64 0, i32 1\n"
      + "  %length = load i64, ptr %length_ptr, align 8\n"
      + "  %nonnegative = icmp sge i64 %index, 0\n"
      + "  %below = icmp slt i64 %index, %length\n"
      + "  %valid = and i1 %nonnegative, %below\n"
      + "  br i1 %valid, label %initialize, label %failed\n"
      + "initialize:\n"
      + "  %children = getelementptr %UnoArcChildren, ptr %header, i64 1\n"
      + "  %slot = getelementptr %UnoVal, ptr %children, i64 %index\n"
      + "  %old = load %UnoVal, ptr %slot, align 8\n"
      + "  %old_tag = extractvalue %UnoVal %old, 0\n"
      + "  %old_payload = extractvalue %UnoVal %old, 1\n"
      + "  %old_tag_empty = icmp eq i64 %old_tag, 0\n"
      + "  %old_payload_empty = icmp eq i64 %old_payload, 0\n"
      + "  %empty = and i1 %old_tag_empty, %old_payload_empty\n"
      + "  br i1 %empty, label %store, label %failed\n"
      + "store:\n"
      + "  call void @uno_arc_retain(%UnoVal %child)\n"
      + "  store %UnoVal %child, ptr %slot, align 8\n"
      + "  ret void\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_string_probe(%UnoVal %unused) {\nentry:\n"
      + "  %baseline_live = call i64 @uno_arc_live_objects_now()\n"
      + "  %baseline_managed_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %header = call ptr @uno_arc_string_allocate_root_storage(i64 3, i64 3, i64 1, i64 3, i64 0)\n"
      + "  %data_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 6\n"
      + "  %data = load ptr, ptr %data_ptr, align 8\n"
      + "  store i8 79, ptr %data, align 1\n"
      + "  %data1 = getelementptr i8, ptr %data, i64 1\n"
      + "  store i8 110, ptr %data1, align 1\n"
      + "  %data2 = getelementptr i8, ptr %data, i64 2\n"
      + "  store i8 111, ptr %data2, align 1\n"
      + "  %value = call %UnoVal @uno_arc_string_publish_root(ptr %header)\n"
      + "  %cache0 = call ptr @uno_arc_string_index_cache(%UnoVal %value)\n"
      + "  %cache1 = call ptr @uno_arc_string_index_cache(%UnoVal %value)\n"
      + "  %cache_stable = icmp eq ptr %cache0, %cache1\n"
      + "  %byte_count_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 1\n"
      + "  %byte_count = load i64, ptr %byte_count_ptr, align 8\n"
      + "  %codepoint_count_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 2\n"
      + "  %geometry = load atomic i64, ptr %codepoint_count_ptr acquire, align 8\n"
      + "  %flags_ptr = getelementptr %UnoArcString, ptr %header, i64 0, i32 3\n"
      + "  %flags = load i64, ptr %flags_ptr, align 8\n"
      + "  %nul_ptr = getelementptr i8, ptr %data, i64 3\n"
      + "  %nul = load i8, ptr %nul_ptr, align 1\n"
      + "  %bytes_valid = icmp eq i64 %byte_count, 3\n"
      + "  %codepoints_valid = icmp eq i64 %geometry, 17\n"
      + "  %flags_valid = icmp eq i64 %flags, 3\n"
      + "  %nul_valid = icmp eq i8 %nul, 0\n"
      + "  %valid0 = and i1 %bytes_valid, %codepoints_valid\n"
      + "  %valid1 = and i1 %flags_valid, %nul_valid\n"
      + "  %valid01 = and i1 %valid0, %valid1\n"
      + "  %valid = and i1 %valid01, %cache_stable\n"
      + "  call void @uno_arc_retain(%UnoVal %value)\n"
      + "  call void @uno_arc_release(%UnoVal %value)\n"
      + "  call void @uno_arc_release(%UnoVal %value)\n"
      + "  %live = call i64 @uno_arc_live_objects_now()\n"
      + "  %all_freed = icmp eq i64 %live, %baseline_live\n"
    )
    let =builder15 = appendBuilder(builder: builder14, text: ""
      + "  %managed_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %budget_returned = icmp eq i64 %managed_bytes, %baseline_managed_bytes\n"
      + "  %released = and i1 %all_freed, %budget_returned\n"
      + "  %passed = and i1 %valid, %released\n"
      + "  %code = select i1 %passed, i64 42, i64 1\n"
      + "  %result = insertvalue %UnoVal { i64 1, i64 0 }, i64 %code, 1\n"
      + "  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_arc_wrapper_probe(%UnoVal %depth_value) {\nentry:\n"
      + "  %baseline_live = call i64 @uno_arc_live_objects_now()\n"
      + "  %baseline_managed_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %some = call %UnoVal @uno_arc_v_some(%UnoVal { i64 1, i64 42 })\n"
      + "  %some_valid = call i1 @uno_arc_option_is_some(%UnoVal %some)\n"
      + "  %projected_api = call %UnoVal @uno_arc_option_unwrap(%UnoVal %some)\n"
      + "  %projected_api_tag = extractvalue %UnoVal %projected_api, 0\n"
      + "  %projected_api_payload = extractvalue %UnoVal %projected_api, 1\n"
      + "  %projected_api_tag_valid = icmp eq i64 %projected_api_tag, 1\n"
      + "  %projected_api_value_valid = icmp eq i64 %projected_api_payload, 42\n"
      + "  %projected_api_valid = and i1 %projected_api_tag_valid, %projected_api_value_valid\n"
      + "  %flattened_some = call %UnoVal @uno_arc_option_flatten(%UnoVal %some)\n"
      + "  %some_payload = extractvalue %UnoVal %some, 1\n"
      + "  %flattened_some_payload = extractvalue %UnoVal %flattened_some, 1\n"
      + "  %flattened_same = icmp eq i64 %some_payload, %flattened_some_payload\n"
      + "  %flattened_value = call %UnoVal @uno_arc_option_flatten(%UnoVal { i64 1, i64 7 })\n"
      + "  %flattened_value_some = call i1 @uno_arc_option_is_some(%UnoVal %flattened_value)\n"
      + "  %flattened_projected = call %UnoVal @uno_arc_option_unwrap(%UnoVal %flattened_value)\n"
      + "  %flattened_projected_payload = extractvalue %UnoVal %flattened_projected, 1\n"
      + "  %flattened_value_valid = icmp eq i64 %flattened_projected_payload, 7\n"
      + "  %flattened_none = call %UnoVal @uno_arc_option_flatten(%UnoVal { i64 4, i64 0 })\n"
      + "  %flattened_none_tag = extractvalue %UnoVal %flattened_none, 0\n"
      + "  %flattened_none_valid = icmp eq i64 %flattened_none_tag, 4\n"
      + "  %ok = call %UnoVal @uno_arc_v_ok(%UnoVal zeroinitializer)\n"
      + "  %err = call %UnoVal @uno_arc_v_err(%UnoVal zeroinitializer)\n"
      + "  %ok_tag = call i64 @uno_arc_wrapper_semantic_tag(%UnoVal %ok)\n"
      + "  %err_tag = call i64 @uno_arc_wrapper_semantic_tag(%UnoVal %err)\n"
      + "  %ok_valid = icmp eq i64 %ok_tag, 6\n"
      + "  %err_valid = icmp eq i64 %err_tag, 7\n"
      + "  %api0 = and i1 %some_valid, %projected_api_valid\n"
      + "  %api1 = and i1 %flattened_same, %flattened_value_some\n"
      + "  %api2 = and i1 %flattened_value_valid, %flattened_none_valid\n"
      + "  %api3 = and i1 %ok_valid, %err_valid\n"
      + "  %api4 = and i1 %api0, %api1\n"
      + "  %api5 = and i1 %api2, %api3\n"
      + "  %api_valid = and i1 %api4, %api5\n"
      + "  call void @uno_arc_release(%UnoVal %projected_api)\n"
      + "  call void @uno_arc_release(%UnoVal %flattened_some)\n"
      + "  call void @uno_arc_release(%UnoVal %flattened_projected)\n"
      + "  call void @uno_arc_release(%UnoVal %flattened_value)\n"
      + "  call void @uno_arc_release(%UnoVal %flattened_none)\n"
      + "  call void @uno_arc_release(%UnoVal %ok)\n"
      + "  call void @uno_arc_release(%UnoVal %err)\n"
      + "  call void @uno_arc_release(%UnoVal %some)\n"
      + "  %depth = call i64 @uno_as_int(%UnoVal %depth_value)\n"
      + "  %positive = icmp sgt i64 %depth, 0\n"
      + "  %start_valid = and i1 %api_valid, %positive\n"
      + "  br i1 %start_valid, label %build, label %failed\n"
      + "build:\n"
      + "  br label %build_loop\n"
      + "build_loop:\n"
      + "  %index = phi i64 [ 0, %build ], [ %next_index, %build_body ]\n"
      + "  %current = phi %UnoVal [ { i64 1, i64 42 }, %build ], [ %wrapper, %build_body ]\n"
      + "  %built = icmp eq i64 %index, %depth\n"
      + "  br i1 %built, label %project, label %build_body\n"
      + "build_body:\n"
      + "  %wrapper = call %UnoVal @uno_arc_wrapper_allocate(i64 5, %UnoVal %current)\n"
      + "  call void @uno_arc_release(%UnoVal %current)\n"
      + "  %next_index = add nuw i64 %index, 1\n"
      + "  br label %build_loop\n"
      + "project:\n"
      + "  %projected = call %UnoVal @uno_arc_wrapper_project(%UnoVal %current)\n"
      + "  call void @uno_arc_release(%UnoVal %projected)\n"
      + "  call void @uno_arc_release(%UnoVal %current)\n"
      + "  %live = call i64 @uno_arc_live_objects_now()\n"
      + "  %all_freed = icmp eq i64 %live, %baseline_live\n"
      + "  %managed_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %budget_returned = icmp eq i64 %managed_bytes, %baseline_managed_bytes\n"
      + "  %passed = and i1 %all_freed, %budget_returned\n"
      + "  br i1 %passed, label %done, label %failed\n"
      + "done:\n"
      + "  ret %UnoVal { i64 1, i64 42 }\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_project_child(%UnoVal %parent, i64 %index) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %parent, 0\n"
      + "  %managed = icmp eq i64 %tag, 13\n"
      + "  br i1 %managed, label %bounds, label %failed\n"
      + "bounds:\n"
      + "  %payload = extractvalue %UnoVal %parent, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %length_ptr = getelementptr %UnoArcChildren, ptr %header, i64 0, i32 1\n"
      + "  %length = load i64, ptr %length_ptr, align 8\n"
      + "  %nonnegative = icmp sge i64 %index, 0\n"
      + "  %below = icmp slt i64 %index, %length\n"
      + "  %valid = and i1 %nonnegative, %below\n"
      + "  br i1 %valid, label %project, label %failed\n"
      + "project:\n"
      + "  %children = getelementptr %UnoArcChildren, ptr %header, i64 1\n"
      + "  %slot = getelementptr %UnoVal, ptr %children, i64 %index\n"
      + "  %child = load %UnoVal, ptr %slot, align 8\n"
      + "  call void @uno_arc_retain(%UnoVal %child)\n"
      + "  ret %UnoVal %child\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_identity_raw_fresh(%UnoVal %unused) {\nentry:\n"
      + "  %bytes = ptrtoint ptr getelementptr (%UnoObjectHeader, ptr null, i64 1) to i64\n"
      + "  call void @uno_managed_reserve(i64 %bytes)\n"
      + "  %header = call ptr @malloc(i64 %bytes)\n"
      + "  %missing = icmp eq ptr %header, null\n"
      + "  br i1 %missing, label %rollback, label %initialize\n"
      + "initialize:\n"
      + "  %count_ptr = getelementptr %UnoObjectHeader, ptr %header, i64 0, i32 0\n"
      + "  %init_rc = call i64 @uno_arc_initial_refcount()\n  store atomic i64 %init_rc, ptr %count_ptr monotonic, align 8\n"
      + "  %kind_ptr = getelementptr %UnoObjectHeader, ptr %header, i64 0, i32 1\n"
      + "  store i64 7, ptr %kind_ptr, align 8\n"
      + "  %charge_ptr = getelementptr %UnoObjectHeader, ptr %header, i64 0, i32 2\n"
      + "  store i64 %bytes, ptr %charge_ptr, align 8\n"
      + "  call void @uno_arc_live_inc()\n"
      + "  %payload = ptrtoint ptr %header to i64\n"
      + "  %tagged = insertvalue %UnoVal zeroinitializer, i64 13, 0\n"
      + "  %result = insertvalue %UnoVal %tagged, i64 %payload, 1\n"
      + "  ret %UnoVal %result\n"
      + "rollback:\n"
      + "  call void @uno_managed_release(i64 %bytes)\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_identity_raw_same(%UnoVal %left, %UnoVal %right) {\nentry:\n"
      + "  %left_tag = extractvalue %UnoVal %left, 0\n"
    )
    let =builder16 = appendBuilder(builder: builder15, text: ""
      + "  %right_tag = extractvalue %UnoVal %right, 0\n"
      + "  %left_managed = icmp eq i64 %left_tag, 13\n"
      + "  %right_managed = icmp eq i64 %right_tag, 13\n"
      + "  %both_managed = and i1 %left_managed, %right_managed\n"
      + "  br i1 %both_managed, label %validate, label %failed\n"
      + "validate:\n"
      + "  %left_payload = extractvalue %UnoVal %left, 1\n"
      + "  %right_payload = extractvalue %UnoVal %right, 1\n"
      + "  %left_header = inttoptr i64 %left_payload to ptr\n"
      + "  %right_header = inttoptr i64 %right_payload to ptr\n"
      + "  %left_kind_ptr = getelementptr %UnoObjectHeader, ptr %left_header, i64 0, i32 1\n"
      + "  %right_kind_ptr = getelementptr %UnoObjectHeader, ptr %right_header, i64 0, i32 1\n"
      + "  %left_kind = load i64, ptr %left_kind_ptr, align 8\n"
      + "  %right_kind = load i64, ptr %right_kind_ptr, align 8\n"
      + "  %left_identity = icmp eq i64 %left_kind, 7\n"
      + "  %right_identity = icmp eq i64 %right_kind, 7\n"
      + "  %valid = and i1 %left_identity, %right_identity\n"
      + "  br i1 %valid, label %compare, label %failed\n"
      + "compare:\n"
      + "  %same = icmp eq i64 %left_payload, %right_payload\n"
      + "  %result = call %UnoVal @uno_v_bool(i1 %same)\n"
      + "  ret %UnoVal %result\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_identity_probe(%UnoVal %iterations_value) {\nentry:\n"
      + "  %iterations = call i64 @uno_as_int(%UnoVal %iterations_value)\n"
      + "  %positive = icmp sgt i64 %iterations, 0\n"
      + "  br i1 %positive, label %baseline, label %failed\n"
      + "baseline:\n"
      + "  %baseline_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %baseline_live = call i64 @uno_arc_live_objects_now()\n"
      + "  %identity_bytes = ptrtoint ptr getelementptr (%UnoObjectHeader, ptr null, i64 1) to i64\n"
      + "  %expected_after_identity = add nuw i64 %baseline_bytes, %identity_bytes\n"
      + "  %held = call %UnoVal @uno_identity_raw_fresh(%UnoVal zeroinitializer)\n"
      + "  %after_identity = call i64 @uno_managed_bytes_now()\n"
      + "  %charged_exactly = icmp eq i64 %after_identity, %expected_after_identity\n"
      + "  %children = alloca [1 x %UnoVal], align 8\n"
      + "  %child_slot = getelementptr [1 x %UnoVal], ptr %children, i64 0, i64 0\n"
      + "  store %UnoVal %held, ptr %child_slot, align 8\n"
      + "  %event = call %UnoVal @uno_arc_named_allocate(ptr @.uno.arc.probe.schema, ptr %children, i64 1)\n"
      + "  call void @uno_arc_release(%UnoVal %held)\n"
      + "  %from_event = call %UnoVal @uno_arc_named_project(%UnoVal %event, i64 0)\n"
      + "  %same_value = call %UnoVal @uno_identity_raw_same(%UnoVal %held, %UnoVal %from_event)\n"
      + "  %retained_by_event = call i1 @uno_as_bool(%UnoVal %same_value)\n"
      + "  %different = call %UnoVal @uno_identity_raw_fresh(%UnoVal zeroinitializer)\n"
      + "  %different_value = call %UnoVal @uno_identity_raw_same(%UnoVal %held, %UnoVal %different)\n"
      + "  %same_as_different = call i1 @uno_as_bool(%UnoVal %different_value)\n"
      + "  %different_is_distinct = xor i1 %same_as_different, true\n"
      + "  br label %reuse_loop\n"
      + "reuse_loop:\n"
      + "  %reuse_index = phi i64 [ 0, %baseline ], [ %reuse_next, %reuse_body ]\n"
      + "  %address_stayed_live = phi i1 [ true, %baseline ], [ %address_still_distinct, %reuse_body ]\n"
      + "  %reuse_done = icmp eq i64 %reuse_index, %iterations\n"
      + "  br i1 %reuse_done, label %release, label %reuse_body\n"
      + "reuse_body:\n"
      + "  %candidate = call %UnoVal @uno_identity_raw_fresh(%UnoVal zeroinitializer)\n"
      + "  %candidate_same_value = call %UnoVal @uno_identity_raw_same(%UnoVal %held, %UnoVal %candidate)\n"
      + "  %candidate_same = call i1 @uno_as_bool(%UnoVal %candidate_same_value)\n"
      + "  %candidate_distinct = xor i1 %candidate_same, true\n"
      + "  %address_still_distinct = and i1 %address_stayed_live, %candidate_distinct\n"
      + "  call void @uno_arc_release(%UnoVal %candidate)\n"
      + "  %reuse_next = add nuw i64 %reuse_index, 1\n"
      + "  br label %reuse_loop\n"
      + "release:\n"
      + "  call void @uno_arc_release(%UnoVal %different)\n"
      + "  call void @uno_arc_release(%UnoVal %from_event)\n"
      + "  call void @uno_arc_release(%UnoVal %event)\n"
      + "  %final_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %final_live = call i64 @uno_arc_live_objects_now()\n"
      + "  %bytes_returned = icmp eq i64 %final_bytes, %baseline_bytes\n"
      + "  %objects_returned = icmp eq i64 %final_live, %baseline_live\n"
      + "  %identity_semantics0 = and i1 %retained_by_event, %different_is_distinct\n"
      + "  %identity_semantics1 = and i1 %identity_semantics0, %address_stayed_live\n"
      + "  %accounting0 = and i1 %charged_exactly, %bytes_returned\n"
      + "  %accounting = and i1 %accounting0, %objects_returned\n"
      + "  %passed = and i1 %identity_semantics1, %accounting\n"
      + "  br i1 %passed, label %done, label %failed\n"
      + "done:\n"
      + "  ret %UnoVal { i64 1, i64 42 }\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "; Prove one adopted kind-2 byte owner stays alive through every public\n"
      + "; aggregate shape before those shapes replace the legacy C-GC ABI.\n"
      + "define %UnoVal @uno_arc_aggregate_retention_probe(%UnoVal %unused) {\nentry:\n"
      + "  %baseline_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %baseline_live = call i64 @uno_arc_live_objects_now()\n"
      + "  %reservation = call %UnoVal @uno_arc_reservation_create(%UnoVal { i64 1, i64 4 })\n"
      + "  %storage = call ptr @malloc(i64 4)\n"
      + "  %missing = icmp eq ptr %storage, null\n"
      + "  br i1 %missing, label %failed_reserved, label %fill\n"
      + "fill:\n"
      + "  store i8 65, ptr %storage, align 1\n"
      + "  %storage1 = getelementptr i8, ptr %storage, i64 1\n"
      + "  store i8 66, ptr %storage1, align 1\n"
      + "  %storage2 = getelementptr i8, ptr %storage, i64 2\n"
      + "  store i8 67, ptr %storage2, align 1\n"
      + "  %storage3 = getelementptr i8, ptr %storage, i64 3\n"
      + "  store i8 0, ptr %storage3, align 1\n"
      + "  %storage_bits = ptrtoint ptr %storage to i64\n"
      + "  %storage_value = insertvalue %UnoVal { i64 1, i64 0 }, i64 %storage_bits, 1\n"
      + "  %bytes = call %UnoVal @uno_arc_bytes_adopt_malloc_storage(%UnoVal %storage_value, %UnoVal { i64 1, i64 3 }, %UnoVal %reservation)\n"
      + "  %values = alloca [1 x %UnoVal], align 8\n"
      + "  %slot = getelementptr [1 x %UnoVal], ptr %values, i64 0, i64 0\n"
      + "  store %UnoVal %bytes, ptr %slot, align 8\n"
      + "  %list = call %UnoVal @uno_arc_list_array(ptr %slot, i64 1)\n"
      + "  call void @uno_arc_release(%UnoVal %bytes)\n"
      + "  %wrapper = call %UnoVal @uno_arc_v_ok(%UnoVal %list)\n"
      + "  call void @uno_arc_release(%UnoVal %list)\n"
      + "  store %UnoVal %wrapper, ptr %slot, align 8\n"
      + "  %adt = call %UnoVal @uno_arc_named_allocate(ptr @.uno.arc.probe.schema, ptr %slot, i64 1)\n"
      + "  call void @uno_arc_release(%UnoVal %wrapper)\n"
      + "  store %UnoVal %adt, ptr %slot, align 8\n"
      + "  %record = call %UnoVal @uno_arc_named_allocate(ptr @.uno.arc.probe.record.schema, ptr %slot, i64 1)\n"
      + "  call void @uno_arc_release(%UnoVal %adt)\n"
      + "  %closure = call %UnoVal @uno_arc_closure_allocate(ptr @uno_arc_closure_chain_code, ptr null, i64 0, %UnoVal %record)\n"
      + "  call void @uno_arc_release(%UnoVal %record)\n"
      + "  %after_build_live = call i64 @uno_arc_live_objects_now()\n"
      + "  %expected_live = add nuw i64 %baseline_live, 6\n"
      + "  %six_owners = icmp eq i64 %after_build_live, %expected_live\n"
      + "  %closure_payload = extractvalue %UnoVal %closure, 1\n"
      + "  %closure_header = inttoptr i64 %closure_payload to ptr\n"
      + "  %environment_ptr = getelementptr %UnoArcClosure, ptr %closure_header, i64 0, i32 3\n"
      + "  %environment = load %UnoVal, ptr %environment_ptr, align 8\n"
      + "  call void @uno_arc_retain(%UnoVal %environment)\n"
      + "  %adt_view = call %UnoVal @uno_arc_named_project(%UnoVal %environment, i64 0)\n"
      + "  %wrapper_view = call %UnoVal @uno_arc_named_project(%UnoVal %adt_view, i64 0)\n"
    )
    let =builder17 = appendBuilder(builder: builder16, text: ""
      + "  %list_view = call %UnoVal @uno_arc_wrapper_project(%UnoVal %wrapper_view)\n"
      + "  %bytes_view = call %UnoVal @uno_arc_list_project(%UnoVal %list_view, i64 0)\n"
      + "  %bytes_payload = extractvalue %UnoVal %bytes_view, 1\n"
      + "  %bytes_header = inttoptr i64 %bytes_payload to ptr\n"
      + "  %bytes_kind_ptr = getelementptr %UnoArcString, ptr %bytes_header, i64 0, i32 0, i32 1\n"
      + "  %bytes_kind = load i64, ptr %bytes_kind_ptr, align 8\n"
      + "  %kind_valid = icmp eq i64 %bytes_kind, 2\n"
      + "  %length_ptr = getelementptr %UnoArcString, ptr %bytes_header, i64 0, i32 1\n"
      + "  %length = load i64, ptr %length_ptr, align 8\n"
      + "  %length_valid = icmp eq i64 %length, 3\n"
      + "  %data_ptr = getelementptr %UnoArcString, ptr %bytes_header, i64 0, i32 6\n"
      + "  %data = load ptr, ptr %data_ptr, align 8\n"
      + "  %first = load i8, ptr %data, align 1\n"
      + "  %last_ptr = getelementptr i8, ptr %data, i64 2\n"
      + "  %last = load i8, ptr %last_ptr, align 1\n"
      + "  %first_valid = icmp eq i8 %first, 65\n"
      + "  %last_valid = icmp eq i8 %last, 67\n"
      + "  %content0 = and i1 %kind_valid, %length_valid\n"
      + "  %content1 = and i1 %first_valid, %last_valid\n"
      + "  %content_valid = and i1 %content0, %content1\n"
      + "  call void @uno_arc_release(%UnoVal %bytes_view)\n"
      + "  call void @uno_arc_release(%UnoVal %list_view)\n"
      + "  call void @uno_arc_release(%UnoVal %wrapper_view)\n"
      + "  call void @uno_arc_release(%UnoVal %adt_view)\n"
      + "  call void @uno_arc_release(%UnoVal %environment)\n"
      + "  call void @uno_arc_release(%UnoVal %closure)\n"
      + "  %final_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %final_live = call i64 @uno_arc_live_objects_now()\n"
      + "  %bytes_returned = icmp eq i64 %final_bytes, %baseline_bytes\n"
      + "  %objects_returned = icmp eq i64 %final_live, %baseline_live\n"
      + "  %retention_valid = and i1 %six_owners, %content_valid\n"
      + "  %accounting_valid = and i1 %bytes_returned, %objects_returned\n"
      + "  %passed = and i1 %retention_valid, %accounting_valid\n"
      + "  br i1 %passed, label %done, label %failed\n"
      + "failed_reserved:\n"
      + "  %released_reservation = call %UnoVal @uno_arc_reservation_release(%UnoVal %reservation)\n"
      + "  br label %failed\n"
      + "done:\n"
      + "  ret %UnoVal { i64 1, i64 42 }\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_bytes_adopt_probe(%UnoVal %unused) {\nentry:\n"
      + "  %baseline_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %baseline_live = call i64 @uno_arc_live_objects_now()\n"
      + "  %reservation_header_bytes = ptrtoint ptr getelementptr (%UnoArcReservation, ptr null, i64 1) to i64\n"
      + "  %string_header_bytes = ptrtoint ptr getelementptr (%UnoArcString, ptr null, i64 1) to i64\n"
      + "  %reservation = call %UnoVal @uno_arc_reservation_create(%UnoVal { i64 1, i64 4096 })\n"
      + "  %reserved_bytes0 = add nuw i64 %baseline_bytes, 4096\n"
      + "  %reserved_bytes = add nuw i64 %reserved_bytes0, %reservation_header_bytes\n"
      + "  %after_reserve = call i64 @uno_managed_bytes_now()\n"
      + "  %reserve_charged = icmp eq i64 %after_reserve, %reserved_bytes\n"
      + "  %storage = call ptr @malloc(i64 4096)\n"
      + "  %missing = icmp eq ptr %storage, null\n"
      + "  br i1 %missing, label %failed_reserved, label %fill\n"
      + "fill:\n"
      + "  store i8 79, ptr %storage, align 1\n"
      + "  %storage1 = getelementptr i8, ptr %storage, i64 1\n"
      + "  store i8 110, ptr %storage1, align 1\n"
      + "  %storage2 = getelementptr i8, ptr %storage, i64 2\n"
      + "  store i8 111, ptr %storage2, align 1\n"
      + "  %storage3 = getelementptr i8, ptr %storage, i64 3\n"
      + "  store i8 0, ptr %storage3, align 1\n"
      + "  %storage_bits = ptrtoint ptr %storage to i64\n"
      + "  %storage_value = insertvalue %UnoVal { i64 1, i64 0 }, i64 %storage_bits, 1\n"
      + "  %value = call %UnoVal @uno_arc_bytes_adopt_malloc_storage(%UnoVal %storage_value, %UnoVal { i64 1, i64 3 }, %UnoVal %reservation)\n"
      + "  %adopted_payload = extractvalue %UnoVal %value, 1\n"
      + "  %adopted_header = inttoptr i64 %adopted_payload to ptr\n"
      + "  %adopted_data_ptr = getelementptr %UnoArcString, ptr %adopted_header, i64 0, i32 6\n"
      + "  %adopted_data = load ptr, ptr %adopted_data_ptr, align 8\n"
      + "  %same_storage = icmp eq ptr %adopted_data, %storage\n"
      + "  %adopted_length_ptr = getelementptr %UnoArcString, ptr %adopted_header, i64 0, i32 1\n"
      + "  %adopted_length = load i64, ptr %adopted_length_ptr, align 8\n"
      + "  %length_valid = icmp eq i64 %adopted_length, 3\n"
      + "  %first = load i8, ptr %adopted_data, align 1\n"
      + "  %content_valid = icmp eq i8 %first, 79\n"
      + "  %adopted_bytes0 = add nuw i64 %baseline_bytes, 4096\n"
      + "  %adopted_bytes = add nuw i64 %adopted_bytes0, %string_header_bytes\n"
      + "  %after_adopt = call i64 @uno_managed_bytes_now()\n"
      + "  %adoption_charged = icmp eq i64 %after_adopt, %adopted_bytes\n"
      + "  %after_live = call i64 @uno_arc_live_objects_now()\n"
      + "  %expected_live = add nuw i64 %baseline_live, 1\n"
      + "  %one_owner = icmp eq i64 %after_live, %expected_live\n"
      + "  %valid0 = and i1 %reserve_charged, %same_storage\n"
      + "  %valid1 = and i1 %length_valid, %content_valid\n"
      + "  %valid2 = and i1 %adoption_charged, %one_owner\n"
      + "  %valid01 = and i1 %valid0, %valid1\n"
      + "  %valid = and i1 %valid01, %valid2\n"
      + "  call void @uno_arc_release(%UnoVal %value)\n"
      + "  %final_bytes = call i64 @uno_managed_bytes_now()\n"
      + "  %final_live = call i64 @uno_arc_live_objects_now()\n"
      + "  %bytes_returned = icmp eq i64 %final_bytes, %baseline_bytes\n"
      + "  %objects_returned = icmp eq i64 %final_live, %baseline_live\n"
      + "  %returned = and i1 %bytes_returned, %objects_returned\n"
      + "  %passed = and i1 %valid, %returned\n"
      + "  br i1 %passed, label %done, label %failed\n"
      + "failed_reserved:\n"
      + "  %released_reservation = call %UnoVal @uno_arc_reservation_release(%UnoVal %reservation)\n"
      + "  br label %failed\n"
      + "done:\n"
      + "  ret %UnoVal { i64 1, i64 42 }\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define %UnoVal @uno_arc_bytes_adopt_invalid_probe(%UnoVal %mode_value) {\nentry:\n"
      + "  %mode = call i64 @uno_as_int(%UnoVal %mode_value)\n"
      + "  %reservation = call %UnoVal @uno_arc_reservation_create(%UnoVal { i64 1, i64 1 })\n"
      + "  %storage = call ptr @malloc(i64 1)\n"
      + "  %missing = icmp eq ptr %storage, null\n"
      + "  br i1 %missing, label %failed_reserved, label %dispatch\n"
      + "dispatch:\n"
      + "  store i8 0, ptr %storage, align 1\n"
      + "  %storage_bits = ptrtoint ptr %storage to i64\n"
      + "  %storage_value = insertvalue %UnoVal { i64 1, i64 0 }, i64 %storage_bits, 1\n"
      + "  %bounds_mode = icmp eq i64 %mode, 0\n"
      + "  br i1 %bounds_mode, label %bad_bounds, label %classify_alias\n"
      + "bad_bounds:\n"
      + "  %bounds_result = call %UnoVal @uno_arc_bytes_adopt_malloc_storage(%UnoVal %storage_value, %UnoVal { i64 1, i64 2 }, %UnoVal %reservation)\n"
      + "  ret %UnoVal %bounds_result\n"
      + "classify_alias:\n"
      + "  %alias_mode = icmp eq i64 %mode, 1\n"
      + "  br i1 %alias_mode, label %bad_alias, label %bad_terminator\n"
      + "bad_alias:\n"
      + "  %alias_payload = extractvalue %UnoVal %reservation, 1\n"
      + "  %alias_header = inttoptr i64 %alias_payload to ptr\n"
      + "  %alias_active_ptr = getelementptr %UnoArcReservation, ptr %alias_header, i64 0, i32 0, i32 0\n"
      + "  store atomic i64 2, ptr %alias_active_ptr release, align 8\n"
      + "  %alias_result = call %UnoVal @uno_arc_bytes_adopt_malloc_storage(%UnoVal %storage_value, %UnoVal { i64 1, i64 0 }, %UnoVal %reservation)\n"
    )
    let =builder18 = appendBuilder(builder: builder17, text: ""
      + "  ret %UnoVal %alias_result\n"
      + "bad_terminator:\n"
      + "  store i8 1, ptr %storage, align 1\n"
      + "  %terminator_result = call %UnoVal @uno_arc_bytes_adopt_malloc_storage(%UnoVal %storage_value, %UnoVal { i64 1, i64 0 }, %UnoVal %reservation)\n"
      + "  ret %UnoVal %terminator_result\n"
      + "failed_reserved:\n"
      + "  %released_reservation = call %UnoVal @uno_arc_reservation_release(%UnoVal %reservation)\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define void @uno_arc_mark_mt(%UnoVal %root) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %root, 0\n"
      + "  %p1 = icmp eq i64 %tag, 13\n"
      + "  %lo = and i64 %tag, 255\n"
      + "  %p2 = icmp eq i64 %lo, 14\n"
      + "  %managed = or i1 %p1, %p2\n"
      + "  br i1 %managed, label %check_root, label %done\n"
      + "check_root:\n"
      + "  %rpay = extractvalue %UnoVal %root, 1\n"
      + "  %rhdr = inttoptr i64 %rpay to ptr\n"
      + "  %rrc = load atomic i64, ptr %rhdr monotonic, align 8\n"
      + "  %rst = icmp sge i64 %rrc, 4611686018427387904\n"
      + "  br i1 %rst, label %start_walk, label %done\n"
      + "start_walk:\n"
      + "  %rmt = sub i64 %rrc, 4611686018427387904\n"
      + "  store atomic i64 %rmt, ptr %rhdr release, align 8\n"
      + "  %stack_var = alloca ptr, align 8\n"
      + "  %cap_var = alloca i64, align 8\n"
      + "  %len_var = alloca i64, align 8\n"
      + "  %init_buf = call ptr @malloc(i64 4096)\n"
      + "  %init_null = icmp eq ptr %init_buf, null\n"
      + "  br i1 %init_null, label %failed, label %init_push\n"
      + "init_push:\n"
      + "  store ptr %init_buf, ptr %stack_var, align 8\n"
      + "  store i64 512, ptr %cap_var, align 8\n"
      + "  store ptr %rhdr, ptr %init_buf, align 8\n"
      + "  store i64 1, ptr %len_var, align 8\n"
      + "  br label %pop_loop\n"
      + "pop_loop:\n"
      + "  %cur_len = load i64, ptr %len_var, align 8\n"
      + "  %empty = icmp eq i64 %cur_len, 0\n"
      + "  br i1 %empty, label %finish, label %pop_one\n"
      + "pop_one:\n"
      + "  %next_len = sub nuw i64 %cur_len, 1\n"
      + "  store i64 %next_len, ptr %len_var, align 8\n"
      + "  %buf = load ptr, ptr %stack_var, align 8\n"
      + "  %slot = getelementptr ptr, ptr %buf, i64 %next_len\n"
      + "  %cur = load ptr, ptr %slot, align 8\n"
      + "  %kind_ptr = getelementptr %UnoObjectHeader, ptr %cur, i64 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  switch i64 %kind, label %pop_loop [ i64 1, label %k_children i64 2, label %k_string i64 3, label %k_wrapper i64 4, label %k_named i64 5, label %k_closure i64 6, label %k_list ]\n"
      + "k_children:\n"
      + "  %ch_cnt_ptr = getelementptr %UnoArcChildren, ptr %cur, i64 0, i32 1\n"
      + "  %ch_cnt = load i64, ptr %ch_cnt_ptr, align 8\n"
      + "  %ch_base = getelementptr %UnoArcChildren, ptr %cur, i64 1\n"
      + "  br label %iter_children\n"
      + "k_named:\n"
      + "  %nm_cnt_ptr = getelementptr %UnoArcNamed, ptr %cur, i64 0, i32 2\n"
      + "  %nm_cnt = load i64, ptr %nm_cnt_ptr, align 8\n"
      + "  %nm_base = getelementptr %UnoArcNamed, ptr %cur, i64 1\n"
      + "  br label %iter_children\n"
      + "k_string:\n"
      + "  %str_base = getelementptr %UnoArcString, ptr %cur, i64 0, i32 5\n"
      + "  br label %iter_children\n"
      + "k_wrapper:\n"
      + "  %wr_base = getelementptr %UnoArcWrapper, ptr %cur, i64 0, i32 2\n"
      + "  br label %iter_children\n"
      + "k_closure:\n"
      + "  %cl_base = getelementptr %UnoArcClosure, ptr %cur, i64 0, i32 3\n"
      + "  br label %iter_children\n"
      + "k_list:\n"
      + "  %lk_ptr = getelementptr %UnoArcList, ptr %cur, i64 0, i32 1\n"
      + "  %lk = load i64, ptr %lk_ptr, align 8\n"
      + "  %l_arr = icmp eq i64 %lk, 0\n"
      + "  br i1 %l_arr, label %k_list_arr, label %k_list_link\n"
      + "k_list_arr:\n"
      + "  %la_cnt_ptr = getelementptr %UnoArcList, ptr %cur, i64 0, i32 2\n"
      + "  %la_cnt = load i64, ptr %la_cnt_ptr, align 8\n"
      + "  %la_base = getelementptr %UnoArcList, ptr %cur, i64 1\n"
      + "  br label %iter_children\n"
      + "k_list_link:\n"
      + "  %ll_base = getelementptr %UnoArcList, ptr %cur, i64 0, i32 3\n"
      + "  br label %iter_children\n"
      + "iter_children:\n"
      + "  %cnt = phi i64 [ %ch_cnt, %k_children ], [ %nm_cnt, %k_named ], [ 1, %k_string ], [ 1, %k_wrapper ], [ 1, %k_closure ], [ %la_cnt, %k_list_arr ], [ 2, %k_list_link ]\n"
      + "  %base = phi ptr [ %ch_base, %k_children ], [ %nm_base, %k_named ], [ %str_base, %k_string ], [ %wr_base, %k_wrapper ], [ %cl_base, %k_closure ], [ %la_base, %k_list_arr ], [ %ll_base, %k_list_link ]\n"
      + "  br label %child_loop\n"
      + "child_loop:\n"
      + "  %idx = phi i64 [ 0, %iter_children ], [ %idx_next, %child_next ]\n"
      + "  %cdone = icmp eq i64 %idx, %cnt\n"
      + "  br i1 %cdone, label %pop_loop, label %child_body\n"
      + "child_body:\n"
      + "  %cslot = getelementptr %UnoVal, ptr %base, i64 %idx\n"
      + "  %cval = load %UnoVal, ptr %cslot, align 8\n"
      + "  %ctag = extractvalue %UnoVal %cval, 0\n"
      + "  %cp1 = icmp eq i64 %ctag, 13\n"
      + "  %clo = and i64 %ctag, 255\n"
      + "  %cp2 = icmp eq i64 %clo, 14\n"
      + "  %cmgd = or i1 %cp1, %cp2\n"
      + "  br i1 %cmgd, label %child_check, label %child_next\n"
      + "child_check:\n"
      + "  %cpay = extractvalue %UnoVal %cval, 1\n"
      + "  %chdr = inttoptr i64 %cpay to ptr\n"
      + "  %crc = load atomic i64, ptr %chdr monotonic, align 8\n"
      + "  %cst = icmp sge i64 %crc, 4611686018427387904\n"
      + "  br i1 %cst, label %child_mark, label %child_next\n"
      + "child_mark:\n"
      + "  %cmt = sub i64 %crc, 4611686018427387904\n"
      + "  store atomic i64 %cmt, ptr %chdr release, align 8\n"
      + "  %slen = load i64, ptr %len_var, align 8\n"
      + "  %scap = load i64, ptr %cap_var, align 8\n"
      + "  %full = icmp eq i64 %slen, %scap\n"
      + "  br i1 %full, label %grow, label %push_child\n"
      + "grow:\n"
      + "  %ncap = shl i64 %scap, 1\n"
      + "  %nbytes = shl i64 %ncap, 3\n"
      + "  %obuf = load ptr, ptr %stack_var, align 8\n"
      + "  %nbuf = call ptr @realloc(ptr %obuf, i64 %nbytes)\n"
      + "  %gnull = icmp eq ptr %nbuf, null\n"
      + "  br i1 %gnull, label %failed, label %grown\n"
      + "grown:\n"
      + "  store ptr %nbuf, ptr %stack_var, align 8\n"
      + "  store i64 %ncap, ptr %cap_var, align 8\n"
      + "  br label %push_child\n"
      + "push_child:\n"
      + "  %pbuf = load ptr, ptr %stack_var, align 8\n"
      + "  %pslot = getelementptr ptr, ptr %pbuf, i64 %slen\n"
      + "  store ptr %chdr, ptr %pslot, align 8\n"
      + "  %nslen = add nuw i64 %slen, 1\n"
      + "  store i64 %nslen, ptr %len_var, align 8\n"
      + "  br label %child_next\n"
      + "child_next:\n"
      + "  %idx_next = add nuw i64 %idx, 1\n"
      + "  br label %child_loop\n"
      + "finish:\n"
      + "  %fbuf = load ptr, ptr %stack_var, align 8\n"
      + "  call void @free(ptr %fbuf)\n"
      + "  br label %done\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n"
      + "done:\n"
      + "  ret void\n}\n\n"
      + "define void @uno_arc_retain(%UnoVal %value) inlinehint {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %value, 0\n"
      + "  %private_managed = icmp eq i64 %tag, 13\n"
      + "  %low_tag = and i64 %tag, 255\n"
      + "  %list_managed = icmp eq i64 %low_tag, 14\n"
      + "  %managed = or i1 %private_managed, %list_managed\n"
      + "  br i1 %managed, label %object, label %done\n"
      + "object:\n"
      + "  %payload = extractvalue %UnoVal %value, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %count_ptr = getelementptr %UnoArcChildren, ptr %header, i64 0, i32 0, i32 0\n"
      + "  %old = load atomic i64, ptr %count_ptr monotonic, align 8\n"
      + "  %is_st = icmp sge i64 %old, 4611686018427387904\n"
      + "  br i1 %is_st, label %st_inc, label %check_immortal\n"
      + "st_inc:\n"
      + "  %st_next = add i64 %old, 1\n"
      + "  store i64 %st_next, ptr %count_ptr, align 8\n"
      + "  ret void\n"
      + "check_immortal:\n"
      + "  %immortal = icmp eq i64 %old, -1\n"
      + "  br i1 %immortal, label %done, label %validate\n"
      + "validate:\n"
      + "  %dead = icmp sle i64 %old, 0\n"
      + "  %full = icmp eq i64 %old, 4611686018427387903\n"
      + "  %invalid = or i1 %dead, %full\n"
      + "  br i1 %invalid, label %failed, label %attempt\n"
      + "attempt:\n"
      + "  %prior = atomicrmw add ptr %count_ptr, i64 1 monotonic, align 8\n"
      + "  %bad_prior = icmp sle i64 %prior, 0\n"
      + "  br i1 %bad_prior, label %failed, label %done\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n"
      + "done:\n"
      + "  ret void\n}\n\n"
      + "define ptr @uno_arc_take_last(%UnoVal %value) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %value, 0\n"
      + "  %private_managed = icmp eq i64 %tag, 13\n"
      + "  %low_tag = and i64 %tag, 255\n"
      + "  %list_managed = icmp eq i64 %low_tag, 14\n"
      + "  %managed = or i1 %private_managed, %list_managed\n"
      + "  br i1 %managed, label %object, label %not_last\n"
      + "object:\n"
      + "  %payload = extractvalue %UnoVal %value, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %count_ptr = getelementptr %UnoArcChildren, ptr %header, i64 0, i32 0, i32 0\n"
      + "  %old = load atomic i64, ptr %count_ptr acquire, align 8\n"
      + "  %is_st = icmp sge i64 %old, 4611686018427387904\n"
      + "  br i1 %is_st, label %st_dec, label %check_unique\n"
      + "st_dec:\n"
      + "  %st_last = icmp eq i64 %old, 4611686018427387905\n"
      + "  br i1 %st_last, label %is_last_unique, label %st_store\n"
      + "st_store:\n"
      + "  %st_next = sub i64 %old, 1\n"
      + "  store i64 %st_next, ptr %count_ptr, align 8\n"
      + "  ret ptr null\n"
      + "check_unique:\n"
      + "  %unique = icmp eq i64 %old, 1\n"
      + "  br i1 %unique, label %is_last_unique, label %check_immortal\n"
      + "is_last_unique:\n"
      + "  store i64 0, ptr %count_ptr, align 8\n"
      + "  ret ptr %header\n"
      + "check_immortal:\n"
      + "  %immortal = icmp eq i64 %old, -1\n"
      + "  br i1 %immortal, label %not_last, label %validate\n"
      + "validate:\n"
      + "  %invalid = icmp sle i64 %old, 0\n"
      + "  br i1 %invalid, label %failed, label %attempt\n"
      + "attempt:\n"
      + "  %prior = atomicrmw sub ptr %count_ptr, i64 1 acq_rel, align 8\n"
      + "  %last = icmp eq i64 %prior, 1\n"
      + "  br i1 %last, label %is_last, label %check_underflow\n"
      + "check_underflow:\n"
      + "  %under = icmp sle i64 %prior, 0\n"
      + "  br i1 %under, label %failed, label %not_last\n"
      + "is_last:\n"
      + "  ret ptr %header\n"
      + "not_last:\n"
      + "  ret ptr null\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
      + "define void @uno_arc_release(%UnoVal %value) {\nentry:\n"
      + "  %tag = extractvalue %UnoVal %value, 0\n"
      + "  %private_managed = icmp eq i64 %tag, 13\n"
      + "  %low_tag = and i64 %tag, 255\n"
      + "  %list_managed = icmp eq i64 %low_tag, 14\n"
      + "  %managed = or i1 %private_managed, %list_managed\n"
      + "  br i1 %managed, label %object, label %done\n"
      + "object:\n"
      + "  %payload = extractvalue %UnoVal %value, 1\n"
      + "  %header = inttoptr i64 %payload to ptr\n"
      + "  %count_ptr = getelementptr %UnoArcChildren, ptr %header, i64 0, i32 0, i32 0\n"
      + "  %old = load atomic i64, ptr %count_ptr acquire, align 8\n"
      + "  %is_st = icmp sge i64 %old, 4611686018427387904\n"
      + "  br i1 %is_st, label %st_dec, label %check_unique\n"
      + "st_dec:\n"
      + "  %st_last = icmp eq i64 %old, 4611686018427387905\n"
      + "  br i1 %st_last, label %destroy_unique, label %st_store\n"
      + "st_store:\n"
      + "  %st_next = sub i64 %old, 1\n"
      + "  store i64 %st_next, ptr %count_ptr, align 8\n"
      + "  ret void\n"
      + "check_unique:\n"
      + "  %unique = icmp eq i64 %old, 1\n"
      + "  br i1 %unique, label %destroy_unique, label %check_immortal\n"
      + "destroy_unique:\n"
      + "  store i64 0, ptr %count_ptr, align 8\n"
      + "  call void @uno_arc_destroy_header(ptr %header)\n"
      + "  ret void\n"
      + "check_immortal:\n"
      + "  %immortal = icmp eq i64 %old, -1\n"
      + "  br i1 %immortal, label %done, label %validate\n"
      + "validate:\n"
      + "  %invalid = icmp sle i64 %old, 0\n"
      + "  br i1 %invalid, label %failed, label %dec\n"
      + "dec:\n"
      + "  %prior = atomicrmw sub ptr %count_ptr, i64 1 acq_rel, align 8\n"
      + "  %last = icmp eq i64 %prior, 1\n"
      + "  br i1 %last, label %destroy, label %check_underflow\n"
      + "check_underflow:\n"
      + "  %under = icmp sle i64 %prior, 0\n"
      + "  br i1 %under, label %failed, label %done\n"
      + "destroy:\n"
      + "  call void @uno_arc_destroy_header(ptr %header)\n"
      + "  br label %done\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n"
      + "done:\n"
      + "  ret void\n}\n\n"
      + "define void @uno_arc_retain_header(ptr %header) {\nentry:\n"
      + "  %count_ptr = getelementptr %UnoArcChildren, ptr %header, i64 0, i32 0, i32 0\n"
      + "  %old = load atomic i64, ptr %count_ptr monotonic, align 8\n"
      + "  %is_st = icmp sge i64 %old, 4611686018427387904\n"
      + "  br i1 %is_st, label %st_inc, label %check_immortal\n"
      + "st_inc:\n"
      + "  %st_next = add i64 %old, 1\n"
      + "  store i64 %st_next, ptr %count_ptr, align 8\n"
      + "  ret void\n"
      + "check_immortal:\n"
      + "  %immortal = icmp eq i64 %old, -1\n"
      + "  br i1 %immortal, label %done, label %inc\n"
      + "inc:\n"
      + "  %prior = atomicrmw add ptr %count_ptr, i64 1 monotonic, align 8\n"
      + "  %bad = icmp sle i64 %prior, 0\n"
      + "  br i1 %bad, label %failed, label %done\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n"
      + "done:\n"
      + "  ret void\n}\n\n"
      + "define void @uno_arc_release_header(ptr %header) {\nentry:\n"
      + "  %count_ptr = getelementptr %UnoArcChildren, ptr %header, i64 0, i32 0, i32 0\n"
      + "  %old = load atomic i64, ptr %count_ptr acquire, align 8\n"
      + "  %is_st = icmp sge i64 %old, 4611686018427387904\n"
      + "  br i1 %is_st, label %st_dec, label %check_unique\n"
      + "st_dec:\n"
      + "  %st_last = icmp eq i64 %old, 4611686018427387905\n"
      + "  br i1 %st_last, label %destroy_unique, label %st_store\n"
      + "st_store:\n"
      + "  %st_next = sub i64 %old, 1\n"
      + "  store i64 %st_next, ptr %count_ptr, align 8\n"
      + "  ret void\n"
      + "check_unique:\n"
      + "  %unique = icmp eq i64 %old, 1\n"
      + "  br i1 %unique, label %destroy_unique, label %not_unique\n"
      + "destroy_unique:\n"
      + "  store i64 0, ptr %count_ptr, align 8\n"
      + "  call void @uno_arc_destroy_header(ptr %header)\n"
      + "  ret void\n"
      + "not_unique:\n"
      + "  %immortal = icmp eq i64 %old, -1\n"
      + "  br i1 %immortal, label %done, label %dec\n"
      + "dec:\n"
      + "  %prior = atomicrmw sub ptr %count_ptr, i64 1 acq_rel, align 8\n"
      + "  %last = icmp eq i64 %prior, 1\n"
      + "  br i1 %last, label %destroy, label %done\n"
      + "destroy:\n"
      + "  call void @uno_arc_destroy_header(ptr %header)\n"
      + "  br label %done\n"
      + "done:\n"
      + "  ret void\n}\n\n"
      + runtimeInternalFastWrappers(seed: 0)
      + "define void @uno_arc_destroy_header(ptr %root) {\nentry:\n"
      + "  %head = alloca ptr, align 8\n"
      + "  store ptr %root, ptr %head, align 8\n"
      + "  br label %object_loop\n"
      + "object_loop:\n"
      + "  %current = load ptr, ptr %head, align 8\n"
      + "  %empty = icmp eq ptr %current, null\n"
      + "  br i1 %empty, label %done, label %object\n"
    )
    let =builder19 = appendBuilder(builder: builder18, text: ""
      + "object:\n"
      + "  %kind_ptr = getelementptr %UnoObjectHeader, ptr %current, i64 0, i32 1\n"
      + "  %kind = load i64, ptr %kind_ptr, align 8\n"
      + "  %children_kind = icmp eq i64 %kind, 1\n"
      + "  %string_kind = icmp eq i64 %kind, 2\n"
      + "  %wrapper_kind = icmp eq i64 %kind, 3\n"
      + "  %named_kind = icmp eq i64 %kind, 4\n"
      + "  %closure_kind = icmp eq i64 %kind, 5\n"
      + "  %list_kind = icmp eq i64 %kind, 6\n"
      + "  %identity_kind = icmp eq i64 %kind, 7\n"
      + "  %known_kind0 = or i1 %children_kind, %string_kind\n"
      + "  %known_kind1 = or i1 %known_kind0, %wrapper_kind\n"
      + "  %known_kind2 = or i1 %known_kind1, %named_kind\n"
      + "  %known_kind3 = or i1 %known_kind2, %closure_kind\n"
      + "  %known_kind4 = or i1 %known_kind3, %list_kind\n"
      + "  %known_kind5 = or i1 %known_kind4, %identity_kind\n"
      + "  br i1 %known_kind5, label %pop_object, label %failed\n"
      + "pop_object:\n"
      + "  %next_bits_ptr = getelementptr %UnoObjectHeader, ptr %current, i64 0, i32 0\n"
      + "  %next_bits = load i64, ptr %next_bits_ptr, align 8\n"
      + "  %next_header = inttoptr i64 %next_bits to ptr\n"
      + "  store ptr %next_header, ptr %head, align 8\n"
      + "  switch i64 %kind, label %failed [ i64 1, label %children_object i64 2, label %string_object i64 3, label %wrapper_object i64 4, label %named_object i64 5, label %closure_object i64 6, label %list_object i64 7, label %identity_object ]\n"
      + "identity_object:\n"
      + "  br label %destroy\n"
      + "children_object:\n"
      + "  %length_ptr = getelementptr %UnoArcChildren, ptr %current, i64 0, i32 1\n"
      + "  %child_count = load i64, ptr %length_ptr, align 8\n"
      + "  %children = getelementptr %UnoArcChildren, ptr %current, i64 1\n"
      + "  br label %aggregate_children\n"
      + "named_object:\n"
      + "  %named_count_ptr = getelementptr %UnoArcNamed, ptr %current, i64 0, i32 2\n"
      + "  %named_child_count = load i64, ptr %named_count_ptr, align 8\n"
      + "  %named_children = getelementptr %UnoArcNamed, ptr %current, i64 1\n"
      + "  br label %aggregate_children\n"
      + "list_object:\n"
      + "  %list_cache_ptr = getelementptr %UnoArcList, ptr %current, i64 0, i32 5\n"
      + "  %list_cache = load atomic ptr, ptr %list_cache_ptr acquire, align 8\n"
      + "  %list_cache_empty = icmp eq ptr %list_cache, null\n"
      + "  br i1 %list_cache_empty, label %list_children_select, label %free_list_cache\n"
      + "free_list_cache:\n"
      + "  %list_cache_charge = load i64, ptr %list_cache, align 8\n"
      + "  call void @free(ptr %list_cache)\n"
      + "  call void @uno_managed_release(i64 %list_cache_charge)\n"
      + "  br label %list_children_select\n"
      + "list_children_select:\n"
      + "  %list_node_kind_ptr = getelementptr %UnoArcList, ptr %current, i64 0, i32 1\n"
      + "  %list_node_kind = load i64, ptr %list_node_kind_ptr, align 8\n"
      + "  %list_is_array = icmp eq i64 %list_node_kind, 0\n"
      + "  br i1 %list_is_array, label %list_array_children, label %list_link_children\n"
      + "list_array_children:\n"
      + "  %list_length_ptr = getelementptr %UnoArcList, ptr %current, i64 0, i32 2\n"
      + "  %list_child_count = load i64, ptr %list_length_ptr, align 8\n"
      + "  %list_array_items = getelementptr %UnoArcList, ptr %current, i64 1\n"
      + "  br label %aggregate_children\n"
      + "list_link_children:\n"
      + "  %list_is_prepend = icmp eq i64 %list_node_kind, 1\n"
      + "  %list_is_append = icmp eq i64 %list_node_kind, 2\n"
      + "  %list_link_valid = or i1 %list_is_prepend, %list_is_append\n"
      + "  br i1 %list_link_valid, label %list_link_validated, label %failed\n"
      + "list_link_validated:\n"
      + "  %list_link_items = getelementptr %UnoArcList, ptr %current, i64 0, i32 3\n"
      + "  br label %aggregate_children\n"
      + "aggregate_children:\n"
      + "  %owned_child_count = phi i64 [ %child_count, %children_object ], [ %named_child_count, %named_object ], [ %list_child_count, %list_array_children ], [ 2, %list_link_validated ]\n"
      + "  %owned_children = phi ptr [ %children, %children_object ], [ %named_children, %named_object ], [ %list_array_items, %list_array_children ], [ %list_link_items, %list_link_validated ]\n"
      + "  br label %child_loop\n"
      + "child_loop:\n"
      + "  %index = phi i64 [ 0, %aggregate_children ], [ %child_next, %child_continue ]\n"
      + "  %children_done = icmp eq i64 %index, %owned_child_count\n"
      + "  br i1 %children_done, label %destroy, label %child_body\n"
      + "child_body:\n"
      + "  %slot = getelementptr %UnoVal, ptr %owned_children, i64 %index\n"
      + "  %child = load %UnoVal, ptr %slot, align 8\n"
      + "  %child_tag = extractvalue %UnoVal %child, 0\n"
      + "  %child_scalar = icmp ult i64 %child_tag, 13\n"
      + "  br i1 %child_scalar, label %child_continue, label %managed_child\n"
      + "managed_child:\n"
      + "  %dead_child = call ptr @uno_arc_take_last(%UnoVal %child)\n"
      + "  %child_survives = icmp eq ptr %dead_child, null\n"
      + "  br i1 %child_survives, label %child_continue, label %push_child\n"
      + "push_child:\n"
      + "  %prior_head = load ptr, ptr %head, align 8\n"
      + "  %prior_head_bits = ptrtoint ptr %prior_head to i64\n"
      + "  %dead_count_ptr = getelementptr %UnoObjectHeader, ptr %dead_child, i64 0, i32 0\n"
      + "  store i64 %prior_head_bits, ptr %dead_count_ptr, align 8\n"
      + "  store ptr %dead_child, ptr %head, align 8\n"
      + "  br label %child_continue\n"
      + "child_continue:\n"
      + "  %child_next = add nuw i64 %index, 1\n"
      + "  br label %child_loop\n"
      + "string_object:\n"
      + "  %backing_ptr = getelementptr %UnoArcString, ptr %current, i64 0, i32 5\n"
      + "  %backing = load %UnoVal, ptr %backing_ptr, align 8\n"
      + "  %dead_backing = call ptr @uno_arc_take_last(%UnoVal %backing)\n"
      + "  %backing_survives = icmp eq ptr %dead_backing, null\n"
      + "  br i1 %backing_survives, label %string_cache, label %push_backing\n"
      + "push_backing:\n"
      + "  %backing_head = load ptr, ptr %head, align 8\n"
      + "  %backing_head_bits = ptrtoint ptr %backing_head to i64\n"
      + "  %backing_count_ptr = getelementptr %UnoObjectHeader, ptr %dead_backing, i64 0, i32 0\n"
      + "  store i64 %backing_head_bits, ptr %backing_count_ptr, align 8\n"
      + "  store ptr %dead_backing, ptr %head, align 8\n"
      + "  br label %string_cache\n"
      + "string_cache:\n"
      + "  %cache_ptr = getelementptr %UnoArcString, ptr %current, i64 0, i32 7\n"
      + "  %cache = load atomic ptr, ptr %cache_ptr acquire, align 8\n"
      + "  %cache_empty = icmp eq ptr %cache, null\n"
      + "  br i1 %cache_empty, label %string_external_storage, label %free_cache\n"
      + "free_cache:\n"
      + "  %cache_charge = load i64, ptr %cache, align 8\n"
      + "  call void @free(ptr %cache)\n"
      + "  call void @uno_managed_release(i64 %cache_charge)\n"
      + "  br label %string_external_storage\n"
      + "string_external_storage:\n"
      + "  %external_storage_ptr = getelementptr %UnoArcString, ptr %current, i64 0, i32 10\n"
      + "  %external_storage = load ptr, ptr %external_storage_ptr, align 8\n"
      + "  %external_storage_empty = icmp eq ptr %external_storage, null\n"
      + "  br i1 %external_storage_empty, label %destroy, label %free_external_storage\n"
      + "free_external_storage:\n"
      + "  call void @free(ptr %external_storage)\n"
      + "  br label %destroy\n"
      + "wrapper_object:\n"
      + "  %wrapper_child_ptr = getelementptr %UnoArcWrapper, ptr %current, i64 0, i32 2\n"
      + "  %wrapper_child = load %UnoVal, ptr %wrapper_child_ptr, align 8\n"
      + "  %wrapper_child_tag = extractvalue %UnoVal %wrapper_child, 0\n"
      + "  %wrapper_child_scalar = icmp ult i64 %wrapper_child_tag, 13\n"
      + "  br i1 %wrapper_child_scalar, label %destroy, label %managed_wrapper_child\n"
      + "managed_wrapper_child:\n"
      + "  %dead_wrapper_child = call ptr @uno_arc_take_last(%UnoVal %wrapper_child)\n"
      + "  %wrapper_child_survives = icmp eq ptr %dead_wrapper_child, null\n"
      + "  br i1 %wrapper_child_survives, label %destroy, label %push_wrapper_child\n"
      + "push_wrapper_child:\n"
      + "  %wrapper_head = load ptr, ptr %head, align 8\n"
      + "  %wrapper_head_bits = ptrtoint ptr %wrapper_head to i64\n"
      + "  %wrapper_count_ptr = getelementptr %UnoObjectHeader, ptr %dead_wrapper_child, i64 0, i32 0\n"
    )
    let =builder20 = appendBuilder(builder: builder19, text: ""
      + "  store i64 %wrapper_head_bits, ptr %wrapper_count_ptr, align 8\n"
      + "  store ptr %dead_wrapper_child, ptr %head, align 8\n"
      + "  br label %destroy\n"
      + "closure_object:\n"
      + "  %closure_environment_ptr = getelementptr %UnoArcClosure, ptr %current, i64 0, i32 3\n"
      + "  %closure_environment = load %UnoVal, ptr %closure_environment_ptr, align 8\n"
      + "  %dead_closure_environment = call ptr @uno_arc_take_last(%UnoVal %closure_environment)\n"
      + "  %closure_environment_survives = icmp eq ptr %dead_closure_environment, null\n"
      + "  br i1 %closure_environment_survives, label %destroy, label %push_closure_environment\n"
      + "push_closure_environment:\n"
      + "  %closure_head = load ptr, ptr %head, align 8\n"
      + "  %closure_head_bits = ptrtoint ptr %closure_head to i64\n"
      + "  %closure_count_ptr = getelementptr %UnoObjectHeader, ptr %dead_closure_environment, i64 0, i32 0\n"
      + "  store i64 %closure_head_bits, ptr %closure_count_ptr, align 8\n"
      + "  store ptr %dead_closure_environment, ptr %head, align 8\n"
      + "  br label %destroy\n"
      + "destroy:\n"
      + "  %bytes_ptr = getelementptr %UnoObjectHeader, ptr %current, i64 0, i32 2\n"
      + "  %bytes = load i64, ptr %bytes_ptr, align 8\n"
      + "  call void @uno_arc_live_dec()\n"
      + "; Kinds 3 to 6 are one allocation whose size is their charge. Strings can\n"
      + "; also be charged for adopted storage, so they are never retained.\n"
      + "  %block_kind_index = sub i64 %kind, 3\n"
      + "  %block_kind = icmp ult i64 %block_kind_index, 4\n"
      + "  br i1 %block_kind, label %release_block, label %release_storage\n"
      + "release_block:\n"
      + "  call void @uno_arc_block_release(ptr %current, i64 %bytes)\n"
      + "  br label %object_loop\n"
      + "release_storage:\n"
      + "  call void @free(ptr %current)\n"
      + "  call void @uno_managed_release(i64 %bytes)\n"
      + "  br label %object_loop\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n"
      + "done:\n"
      + "  ret void\n}\n\n"
      + "define void @uno_arc_release_slot(ptr %slot) {\nentry:\n"
      + "  %value = load %UnoVal, ptr %slot, align 8\n"
      + "  call void @uno_arc_release(%UnoVal %value)\n"
      + "  ret void\n}\n\n"
      + "define void @uno_arc_release_array(ptr %values, i64 %count) {\nentry:\n"
      + "  br label %loop\nloop:\n"
      + "  %index = phi i64 [ 0, %entry ], [ %next, %body ]\n"
      + "  %done = icmp eq i64 %index, %count\n"
      + "  br i1 %done, label %finish, label %body\n"
      + "body:\n  %slot = getelementptr %UnoVal, ptr %values, i64 %index\n"
      + "  call void @uno_arc_release_slot(ptr %slot)\n"
      + "  %next = add nuw i64 %index, 1\n  br label %loop\n"
      + "finish:\n  ret void\n}\n\n"
      + "define %UnoVal @uno_arc_probe(%UnoVal %unused) {\nentry:\n"
      + "  %baseline_live = call i64 @uno_arc_live_objects_now()\n"
      + "  %child = call %UnoVal @uno_arc_allocate(i64 0)\n"
      + "  %parent = call %UnoVal @uno_arc_allocate(i64 1)\n"
      + "  call void @uno_arc_initialize_child(%UnoVal %parent, i64 0, %UnoVal %child)\n"
      + "  call void @uno_arc_release(%UnoVal %child)\n"
      + "  call void @uno_arc_retain(%UnoVal %parent)\n"
      + "  call void @uno_arc_release(%UnoVal %parent)\n"
      + "  %projected = call %UnoVal @uno_arc_project_child(%UnoVal %parent, i64 0)\n"
      + "  call void @uno_arc_release(%UnoVal %projected)\n"
      + "  %child_payload = extractvalue %UnoVal %child, 1\n"
      + "  %child_header = inttoptr i64 %child_payload to ptr\n"
      + "  %child_count_ptr = getelementptr %UnoArcChildren, ptr %child_header, i64 0, i32 0, i32 0\n"
      + "  %child_count = load atomic i64, ptr %child_count_ptr monotonic, align 8\n"
      + "  %expected_count = call i64 @uno_arc_initial_refcount()\n"
      + "  %child_live = icmp eq i64 %child_count, %expected_count\n"
      + "  call void @uno_arc_release(%UnoVal %parent)\n"
      + "  %live = call i64 @uno_arc_live_objects_now()\n"
      + "  %all_freed = icmp eq i64 %live, %baseline_live\n"
      + "  %valid = and i1 %child_live, %all_freed\n"
      + "  %code = select i1 %valid, i64 42, i64 1\n"
      + "  %result = insertvalue %UnoVal { i64 1, i64 0 }, i64 %code, 1\n"
      + "  ret %UnoVal %result\n}\n\n"
      + "define %UnoVal @uno_arc_deep_probe(%UnoVal %depth_value) {\nentry:\n"
      + "  %baseline_live = call i64 @uno_arc_live_objects_now()\n"
      + "  %depth = call i64 @uno_as_int(%UnoVal %depth_value)\n"
      + "  %nonnegative = icmp sge i64 %depth, 0\n"
      + "  br i1 %nonnegative, label %build, label %failed\n"
      + "build:\n"
      + "  br label %build_loop\n"
      + "build_loop:\n"
      + "  %index = phi i64 [ 0, %build ], [ %next_index, %build_body ]\n"
      + "  %current = phi %UnoVal [ zeroinitializer, %build ], [ %parent, %build_body ]\n"
      + "  %built = icmp eq i64 %index, %depth\n"
      + "  br i1 %built, label %release, label %build_body\n"
      + "build_body:\n"
      + "  %parent = call %UnoVal @uno_arc_allocate(i64 1)\n"
      + "  call void @uno_arc_initialize_child(%UnoVal %parent, i64 0, %UnoVal %current)\n"
      + "  call void @uno_arc_release(%UnoVal %current)\n"
      + "  %next_index = add nuw i64 %index, 1\n"
      + "  br label %build_loop\n"
      + "release:\n"
      + "  call void @uno_arc_release(%UnoVal %current)\n"
      + "  %live = call i64 @uno_arc_live_objects_now()\n"
      + "  %all_freed = icmp eq i64 %live, %baseline_live\n"
      + "  br i1 %all_freed, label %done, label %failed\n"
      + "done:\n"
      + "  ret %UnoVal { i64 1, i64 42 }\n"
      + "failed:\n"
      + "  call void @uno_panic(ptr @.str.arc.alloc)\n"
      + "  unreachable\n}\n\n"
    )
    return textBuilder.finish(builder: builder20)
  }
}

function llvmComparisonDefinition(
  name: String,
  integerPredicate: String,
  floatPredicate: String,
): String {
  return "define %UnoVal @" + name + "(%UnoVal %left, %UnoVal %right) {\nentry:\n"
    + "  %left_tag = extractvalue %UnoVal %left, 0\n"
    + "  %right_tag = extractvalue %UnoVal %right, 0\n"
    + "  %left_float = icmp eq i64 %left_tag, 12\n"
    + "  %right_float = icmp eq i64 %right_tag, 12\n"
    + "  %left_managed = icmp eq i64 %left_tag, 13\n"
    + "  %right_managed = icmp eq i64 %right_tag, 13\n"
    + "  %some_string = or i1 %left_managed, %right_managed\n"
    + "  %both_strings = and i1 %left_managed, %right_managed\n"
    + "  %left_integer = icmp eq i64 %left_tag, 1\n"
    + "  %right_integer = icmp eq i64 %right_tag, 1\n"
    + "  %left_numeric = or i1 %left_integer, %left_float\n"
    + "  %right_numeric = or i1 %right_integer, %right_float\n"
    + "  %both_numeric = and i1 %left_numeric, %right_numeric\n"
    + "  %floating = or i1 %left_float, %right_float\n"
    + "  br i1 %some_string, label %string_types, label %numeric_types\n"
    + "string_types:\n"
    + "  br i1 %both_strings, label %string_compare, label %invalid_type\n"
    + "string_compare:\n"
    + "  %left_length = call i64 @uno_string_len(%UnoVal %left)\n"
    + "  %right_length = call i64 @uno_string_len(%UnoVal %right)\n"
    + "  %left_shorter = icmp ult i64 %left_length, %right_length\n"
    + "  %shared_length = select i1 %left_shorter, i64 %left_length, i64 %right_length\n"
    + "  %left_bytes = call ptr @uno_as_bytes(%UnoVal %left)\n"
    + "  %right_bytes = call ptr @uno_as_bytes(%UnoVal %right)\n"
    + "  %order = call i32 @memcmp(ptr %left_bytes, ptr %right_bytes, i64 %shared_length)\n"
    + "  %prefix_equal = icmp eq i32 %order, 0\n"
    + "  br i1 %prefix_equal, label %string_lengths, label %string_order\n"
    + "string_order:\n"
    + "  %ordered_result = icmp " + integerPredicate + " i32 %order, 0\n"
    + "  br label %done\n"
    + "string_lengths:\n"
    + "  %length_result = icmp " + integerPredicate + " i64 %left_length, %right_length\n"
    + "  br label %done\n"
    + "numeric_types:\n"
    + "  br i1 %both_numeric, label %numeric_values, label %invalid_type\n"
    + "numeric_values:\n"
    + "  br i1 %floating, label %float_values, label %int_values\n"
    + "float_values:\n"
    + "  %left_as_float = call double @uno_as_float(%UnoVal %left)\n"
    + "  %right_as_float = call double @uno_as_float(%UnoVal %right)\n"
    + "  %float_result = fcmp " + floatPredicate
    + " double %left_as_float, %right_as_float\n"
    + "  br label %done\n"
    + "int_values:\n"
    + "  %left_as_int = call i64 @uno_as_int(%UnoVal %left)\n"
    + "  %right_as_int = call i64 @uno_as_int(%UnoVal %right)\n"
    + "  %int_result = icmp " + integerPredicate
    + " i64 %left_as_int, %right_as_int\n"
    + "  br label %done\n"
    + "done:\n"
    + "  %truth = phi i1 [ %ordered_result, %string_order ], [ %length_result, %string_lengths ], [ %float_result, %float_values ], [ %int_result, %int_values ]\n"
    + "  %result = call %UnoVal @uno_v_bool(i1 %truth)\n"
    + "  ret %UnoVal %result\n"
    + "invalid_type:\n"
    + "  call void @uno_panic(ptr @.str.operator.invalid)\n"
    + "  unreachable\n}\n\n"
}

/// Unprefixed ctor wrappers so cross-module uses resolve (same role as emit_native aliases).
/// Walk modules last→first so the entry module wins name collisions (deps load first).
/// Duplicate names after the first are recorded in `collisions` (fail-loud at emitProgram).
type CtorAliasOut = CtorAliasOut(text: String, collisions: List<String>)
type AliasAcc = AliasAcc(acc: String, seen: List<String>, collisions: List<String>)

function emitGlobalCtorAliases(
  mods: List<LoadedModule>,
  acc: String,
  seen: List<String>,
  collisions: List<String>,
): CtorAliasOut {
  let r = emitGlobalCtorAliasesRev(
    mods: list.reverse(of: mods),
    acc: acc,
    seen: seen,
    collisions: collisions,
  )
  return CtorAliasOut(text: r.acc, collisions: r.collisions)
}

function emitGlobalCtorAliasesRev(
  mods: List<LoadedModule>,
  acc: String,
  seen: List<String>,
  collisions: List<String>,
): AliasAcc {
  return match mods {
    [] => AliasAcc(acc: acc, seen: seen, collisions: collisions),
    [m, ...rest] => {
      let prefix = manglePath(path: m.path)
      let r = emitModCtorAliases(
        decls: m.module.decls,
        prefix: prefix,
        acc: acc,
        seen: seen,
        collisions: collisions,
      )
      produce emitGlobalCtorAliasesRev(
        mods: rest,
        acc: r.acc,
        seen: r.seen,
        collisions: r.collisions,
      )
    },
  }
}

function emitModCtorAliases(
  decls: List<Decl>,
  prefix: String,
  acc: String,
  seen: List<String>,
  collisions: List<String>,
): AliasAcc {
  return match decls {
    [] => AliasAcc(acc: acc, seen: seen, collisions: collisions),
    [d, ...rest] => match d {
      DTypeEquation(name: _, linear: _, generics: _, rhs: _, exported: _, span: _) => emitModCtorAliases(
        decls: rest,
        prefix: prefix,
        acc: acc,
        seen: seen,
        collisions: collisions,
      ),
      DTypeSubset(name: _, linear: _, generics: _, constructors: _, parent: _, exported: _, span: _) =>
        emitModCtorAliases(
          decls: rest,
          prefix: prefix,
          acc: acc,
          seen: seen,
          collisions: collisions,
        ),
      DType(name: _, linear: _, generics: _, ctors: ctors, exported: _, span: _) => {
        let r = emitCtorAliasList(
          ctors: ctors,
          prefix: prefix,
          acc: acc,
          seen: seen,
          collisions: collisions,
        )
        produce emitModCtorAliases(
          decls: rest,
          prefix: prefix,
          acc: r.acc,
          seen: r.seen,
          collisions: r.collisions,
        )
      },
      _ => emitModCtorAliases(
        decls: rest,
        prefix: prefix,
        acc: acc,
        seen: seen,
        collisions: collisions,
      ),
    },
  }
}

function nameInList(name: String, xs: List<String>): Pred {
  return match xs {
    [] => No,
    [x, ...rest] => if (x == name) {
      produce Yes
    } else {
      produce nameInList(name: name, xs: rest)
    },
  }
}

function emitCtorAliasList(
  ctors: List<Ctor>,
  prefix: String,
  acc: String,
  seen: List<String>,
  collisions: List<String>,
): AliasAcc {
  return match ctors {
    [] => AliasAcc(acc: acc, seen: seen, collisions: collisions),
    [c, ...rest] => {
      let name = match c {
        CtorNullary(name: n) => n,
        CtorPayload(name: n, ty: _) => n,
        CtorShape(name: n, fields: _) => n,
      }
      if (nameInList(name: name, xs: seen) == Yes) {
        // Fail-loud record — do not silently drop (historical ExprR footgun).
        produce emitCtorAliasList(
          ctors: rest,
          prefix: prefix,
          acc: acc,
          seen: seen,
          collisions: list.append(item: name, onto: collisions),
        )
      } else {
        let piece = match c {
          CtorNullary(name: n) =>
            "define %UnoVal @" + n + "_get() {\nentry:\n"
              + "  %r = call %UnoVal @" + prefix + "_" + n + "_get()\n"
              + "  ret %UnoVal %r\n}\n\n"
              + "define %UnoVal @" + n + "() {\nentry:\n"
              + "  %r = call %UnoVal @" + prefix + "_" + n + "_get()\n"
              + "  ret %UnoVal %r\n}\n\n",
          CtorPayload(name: n, ty: _) =>
            "define %UnoVal @" + n + "(%UnoVal %a0) {\nentry:\n"
              + "  %r = call %UnoVal @" + prefix + "_" + n + "(%UnoVal %a0)\n"
              + "  ret %UnoVal %r\n}\n\n",
          CtorShape(name: n, fields: fields) => {
            let names = list.map(over: fields, transform: (item: CtorField) => item.name)
            let ar = match list.length(of: names) {
              Ok(v) => v,
              Err(_) => 0,
            }
            let params = shapeParams(n: ar, i: 0, acc: "")
            let args = shapeArgs(n: ar, i: 0, acc: "")
            produce "define %UnoVal @" + n + "(" + params + ") {\nentry:\n"
              + "  %r = call %UnoVal @" + prefix + "_" + n + "(" + args + ")\n"
              + "  ret %UnoVal %r\n}\n\n"
          },
        }
        produce emitCtorAliasList(
          ctors: rest,
          prefix: prefix,
          acc: acc + piece,
          seen: list.append(item: name, onto: seen),
          collisions: collisions,
        )
      }
    },
  }
}

function shapeArgs(n: Int, i: Int, acc: String): String {
  if (!(i < n)) {
    return acc
  } else {
    let piece = "%UnoVal %a" + util.intToString(n: i)
    let next = if (acc == "") {
      produce piece
    } else {
      produce acc + ", " + piece
    }
    return shapeArgs(
      n: n,
      i: match i + 1 {
        Ok(v) => v,
        Err(_) => i,
      },
      acc: next,
    )
  }
}


function emitMainBoot(entryMangled: String, startupPrefix: String, initializers: String): String {
  return "\ndefine ptr @uno_program_main_thread(ptr %context) {\nentry:\n"
    + "  %address = ptrtoint ptr %context to i64\n"
    + "  %argument = call %UnoVal @uno_v_int(i64 %address)\n"
    + "  %ignored = call %UnoVal @" + startupPrefix
    + "_managedProgramThread(%UnoVal %argument)\n"
    + "  %return_bits = call i64 @uno_as_int(%UnoVal %ignored)\n"
    + "  %return_pointer = inttoptr i64 %return_bits to ptr\n"
    + "  ret ptr %return_pointer\n"
    + "}\n\n"
    + "define %UnoVal @uno_startup_main_thread_callback(%UnoVal %unused) {\nentry:\n"
    + "  %address = ptrtoint ptr @uno_program_main_thread to i64\n"
    + "  %result = call %UnoVal @uno_v_int(i64 %address)\n"
    + "  ret %UnoVal %result\n"
    + "}\n\n"
    + "define %UnoVal @uno_startup_program_exit_code(%UnoVal %unused) {\nentry:\n"
    + initializers
    + "  call void @uno_arc_confine_thread()\n"
    + "  %main_value = call %UnoVal @" + entryMangled + "()\n"
    + "  %code = call i32 @uno_main_exit_code(%UnoVal %main_value)\n"
    + "  call void @uno_arc_unconfine_thread()\n"
    + "  %wide = sext i32 %code to i64\n"
    + "  %result = call %UnoVal @uno_v_int(i64 %wide)\n"
    + "  ret %UnoVal %result\n"
    + "}\n\n"
    + "define i32 @main(i32 %argc, ptr %argv) {\n"
    + "  call void @uno_set_argv(i32 %argc, ptr %argv)\n"
    + "  %unused = call %UnoVal @uno_v_int(i64 0)\n"
    + "  %result = call %UnoVal @" + startupPrefix + "_run(%UnoVal %unused)\n"
    + "  %wide = call i64 @uno_as_int(%UnoVal %result)\n"
    + "  %code = trunc i64 %wide to i32\n"
    + "  ret i32 %code\n"
    + "}\n"
}

/// The loader owns dependency postorder; declarations retain source order.
/// The sole managed startup thread initializes roots before program main can
/// create jobs. Roots live until process termination: foreign threads may still
/// borrow them when main completes, so joining main cannot authorize release.
function emitModuleInitializers(mods: List<LoadedModule>): String {
  return match mods {
    [] => "",
    [module, ...rest] => if (nativeOwnsSource(module: module) == Yes) {
      produce emitDeclInitializers(decls: module.module.decls, prefix: manglePath(path: module.path))
        + emitModuleInitializers(mods: rest)
    } else {
      produce emitModuleInitializers(mods: rest)
    },
  }
}

function emitDeclInitializers(decls: List<Decl>, prefix: String): String {
  return match decls {
    [] => "",
    [decl, ...rest] => match decl {
      DLet(name: name, linear: _, ty: _, value: _, exported: _, span: _) =>
        "  call void @" + prefix + "_init_" + rsIdent(name: name) + "()\n"
          + emitDeclInitializers(decls: rest, prefix: prefix),
      _ => emitDeclInitializers(decls: rest, prefix: prefix),
    },
  }
}

function emitStrConsts(strs: StrTable): String {
  let =b0 = textBuilder.create(
    maximumBytes: 9007199254740990,
    firstAllocationBytes: 65536,
  )
  let =b1 = emitStrQuad(q: strs.q0, builder: b0)
  let =b2 = emitStrQuad(q: strs.q1, builder: b1)
  let =b3 = emitStrQuad(q: strs.q2, builder: b2)
  let =b4 = emitStrQuad(q: strs.q3, builder: b3)
  let =b5 = emitStrMerged(chunks: strs.merged, builder: b4)
  return textBuilder.finish(builder: b5)
}

function emitStrQuad(q: StrQuad, builder: =Builder): =Builder {
  let =b1 = emitStrConstsGo(strs: q.b0, builder: builder)
  let =b2 = emitStrConstsGo(strs: q.b1, builder: b1)
  let =b3 = emitStrConstsGo(strs: q.b2, builder: b2)
  return emitStrConstsGo(strs: q.b3, builder: b3)
}

function emitStrMerged(chunks: List<List<InternedStr>>, builder: =Builder): =Builder {
  return match chunks {
    [] => builder,
    [chunk, ...rest] => emitStrMerged(
      chunks: rest,
      builder: emitStrConstsGo(strs: chunk, builder: builder),
    ),
  }
}

function emitStrConstsGo(strs: List<InternedStr>, builder: =Builder): =Builder {
  return match list.head(of: strs) {
    None => builder,
    Some(InternedStringRange(nextId: _, limit: _)) => {
      let rest = match list.tail(of: strs) {
        None => [],
        Some(xs) => xs,
      }
      produce emitStrConstsGo(strs: rest, builder: builder)
    },
    Some(InternedString(text: s, id: id, limit: _)) => {
      let rest = match list.tail(of: strs) {
        None => [],
        Some(xs) => xs,
      }
      // LLVM array size is UTF-8 bytes + NUL (must match host emit.rs).
      let blen = string.utf8ByteLength(of: s)
      let cplen = string.length(of: s)
      let n = match blen + 1 {
        Ok(v) => v,
        Err(_) => 1,
      }
      let idText = util.intToString(n: id)
      let esc = escapeLlvmStr(s: s)
      let rawLine = "@.str." + idText + " = private unnamed_addr constant ["
        + util.intToString(n: n) + " x i8] c\"" + esc + "\\00\"\n"
      let line = if (blen == cplen) {
        let geom = match match blen + 1 { Ok(v) => v, Err(_) => 1 } * 4 {
          Ok(shifted) => match shifted + 1 { Ok(v) => v, Err(_) => 5 },
          Err(_) => 5,
        }
        let fieldCache = if (fieldCacheEligible(name: s) == Yes) {
          produce "@.fic." + idText + " = private global i64 -1, align 8\n"
        } else {
          produce ""
        }
        produce rawLine + fieldCache + "@.str.obj." + idText
          + " = private global %UnoArcString { %UnoObjectHeader { i64 -1, i64 2, i64 0 }, i64 "
          + util.intToString(n: blen) + ", i64 " + util.intToString(n: geom)
          + ", i64 3, i64 0, %UnoVal zeroinitializer, ptr @.str." + idText
          + ", ptr null, i64 32, i64 0, ptr null }\n"
      } else {
        produce rawLine
      }
      produce emitStrConstsGo(
        strs: rest,
        builder: appendBuilder(builder: builder, text: line),
      )
    },
  }
}

function escapeLlvmStr(s: String): String {
  return escapeLlvmGo(rest: s, acc: "")
}

/// LLVM IR string constants: printable ASCII as-is; `\`, `"`, and controls as `\XX` hex.
/// Must match host `src/llvm/emit.rs` — `\"` / `\\` are not valid LLVM escapes here.
function escapeLlvmGo(rest: String, acc: String): String {
  let n = string.length(of: rest)
  if (n == 0) {
    return acc
  } else {
    let ch = util.charAt(s: rest, i: 0)
    let more = string.slice(of: rest, from: 1, to: n)
    let byte = string.firstUtf8Byte(of: ch)
    let piece = if (ch == "\\") {
      produce "\\5C"
    } else if (ch == "\"") {
      produce "\\22"
    } else if (byte >= 0 && byte < 32) {
      produce llvmC0Escape(byte: byte)
    } else {
      produce ch
    }
    return escapeLlvmGo(rest: more, acc: acc + piece)
  }
}

function llvmC0Escape(byte: Int): String {
  if (byte < 16) {
    return "\\0" + llvmHexDigit(n: byte)
  } else {
    return "\\1" + llvmHexDigit(n: match byte - 16 { Ok(value) => value, Err(_) => 0 })
  }
}

function llvmHexDigit(n: Int): String {
  return match n {
    0 => "0", 1 => "1", 2 => "2", 3 => "3",
    4 => "4", 5 => "5", 6 => "6", 7 => "7",
    8 => "8", 9 => "9", 10 => "A", 11 => "B",
    12 => "C", 13 => "D", 14 => "E", 15 => "F",
    _ => "0",
  }
}

function strHash16(s: String): Int {
  let b0 = string.firstUtf8Byte(of: s)
  let n = string.utf8ByteLength(of: s)
  let raw = match b0 + match n * 7 { Ok(v) => v, Err(_) => n } { Ok(v) => v, Err(_) => n }
  let nonNeg = if (raw < 0) { produce 0 } else { produce raw }
  return match nonNeg % 16 { Ok(v) => v, Err(_) => 0 }
}

function strQuadBucket(q: StrQuad, slot: Int): List<InternedStr> {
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

function strQuadPrepend(q: StrQuad, slot: Int, item: InternedStr): StrQuad {
  if (slot == 0) {
    return StrQuad(b0: list.prepend(item: item, onto: q.b0), b1: q.b1, b2: q.b2, b3: q.b3)
  } else if (slot == 1) {
    return StrQuad(b0: q.b0, b1: list.prepend(item: item, onto: q.b1), b2: q.b2, b3: q.b3)
  } else if (slot == 2) {
    return StrQuad(b0: q.b0, b1: q.b1, b2: list.prepend(item: item, onto: q.b2), b3: q.b3)
  } else {
    return StrQuad(b0: q.b0, b1: q.b1, b2: q.b2, b3: list.prepend(item: item, onto: q.b3))
  }
}

function strBucketFor(strs: StrTable, s: String): List<InternedStr> {
  let h = strHash16(s: s)
  let hi = match h / 4 { Ok(v) => v, Err(_) => 0 }
  let lo = match h % 4 { Ok(v) => v, Err(_) => 0 }
  if (hi == 0) {
    return strQuadBucket(q: strs.q0, slot: lo)
  } else if (hi == 1) {
    return strQuadBucket(q: strs.q1, slot: lo)
  } else if (hi == 2) {
    return strQuadBucket(q: strs.q2, slot: lo)
  } else {
    return strQuadBucket(q: strs.q3, slot: lo)
  }
}

function internStr(st: =EmitSt, s: String): =EmitSt {
  let EmitSt(=code, meta) = st
  let EmitMeta(tmp, strs, entryMain, hasMain, locals, entryAt, entryAllocas, fnDone, sigs, pendingFns, slotScalars) = meta
  let h = strHash16(s: s)
  let hi = match h / 4 { Ok(v) => v, Err(_) => 0 }
  let lo = match h % 4 { Ok(v) => v, Err(_) => 0 }
  let bucket = if (hi == 0) {
    produce strQuadBucket(q: strs.q0, slot: lo)
  } else if (hi == 1) {
    produce strQuadBucket(q: strs.q1, slot: lo)
  } else if (hi == 2) {
    produce strQuadBucket(q: strs.q2, slot: lo)
  } else {
    produce strQuadBucket(q: strs.q3, slot: lo)
  }
  let idx = findStrInBucket(strs: bucket, s: s)
  if (idx >= 0) {
    return EmitSt(code: code, meta: meta)
  } else {
    let nextId = strs.nextId
    let limit = strs.limit
    if (!(nextId < limit)) {
      return panic("LLVM declaration string range exhausted")
    }
    let afterId = match nextId + 1 {
      Ok(value) => value,
      Err(_) => panic("LLVM string identifier overflow"),
    }
    let newMax = if (nextId > strs.maxId) { produce nextId } else { produce strs.maxId }
    let entry = InternedString(text: s, id: nextId, limit: limit)
    let nextStrs = if (hi == 0) {
      produce StrTable(
        q0: strQuadPrepend(q: strs.q0, slot: lo, item: entry),
        q1: strs.q1, q2: strs.q2, q3: strs.q3,
        nextId: afterId, limit: limit, rangeBase: strs.rangeBase, maxId: newMax, merged: strs.merged,
      )
    } else if (hi == 1) {
      produce StrTable(
        q0: strs.q0,
        q1: strQuadPrepend(q: strs.q1, slot: lo, item: entry),
        q2: strs.q2, q3: strs.q3,
        nextId: afterId, limit: limit, rangeBase: strs.rangeBase, maxId: newMax, merged: strs.merged,
      )
    } else if (hi == 2) {
      produce StrTable(
        q0: strs.q0, q1: strs.q1,
        q2: strQuadPrepend(q: strs.q2, slot: lo, item: entry),
        q3: strs.q3,
        nextId: afterId, limit: limit, rangeBase: strs.rangeBase, maxId: newMax, merged: strs.merged,
      )
    } else {
      produce StrTable(
        q0: strs.q0, q1: strs.q1, q2: strs.q2,
        q3: strQuadPrepend(q: strs.q3, slot: lo, item: entry),
        nextId: afterId, limit: limit, rangeBase: strs.rangeBase, maxId: newMax, merged: strs.merged,
      )
    }
    return packState(
      code: code,
      tmp: tmp,
      strs: nextStrs,
      entryMain: entryMain,
      hasMain: hasMain,
      locals: locals,
      entryAt: entryAt,
      entryAllocas: entryAllocas,
      fnDone: fnDone,
      sigs: sigs,
      pendingFns: pendingFns,
      slotScalars: slotScalars,
    )
  }
}

function findStrInBucket(strs: List<InternedStr>, s: String): Int {
  return match strs {
    [] => -1,
    [entry, ...rest] => match entry {
      InternedStringRange(nextId: _, limit: _) => findStrInBucket(strs: rest, s: s),
      InternedString(text: text, id: id, limit: _) => if (text == s) {
        produce id
      } else {
        produce findStrInBucket(strs: rest, s: s)
      },
    },
  }
}

function findStr(strs: StrTable, s: String): Int {
  return findStrInBucket(strs: strBucketFor(strs: strs, s: s), s: s)
}

function strId(strs: StrTable, s: String): Int {
  return findStr(strs: strs, s: s)
}

function fresh(st: =EmitSt): =EmitSt {
  let EmitSt(=code, meta) = st
  let EmitMeta(tmp, strs, entryMain, hasMain, locals, entryAt, entryAllocas, fnDone, sigs, pendingFns, slotScalars) = meta
  return packState(
    code: code,
    tmp: match tmp + 1 {
      Ok(v) => v,
      Err(_) => tmp,
    },
    strs: strs,
    entryMain: entryMain,
    hasMain: hasMain,
    locals: locals,
    entryAt: entryAt,
    entryAllocas: entryAllocas,
    fnDone: fnDone,
    sigs: sigs,
    pendingFns: pendingFns,
    slotScalars: slotScalars,
  )
}

/// Allocate a unique entry-block slot for every lexical binding. Reusing a
/// name-derived slot made `Some(path)` overwrite an outer `path`, and bindings
/// from one match arm leaked into later arms. The newest mapping is resolved
/// first and scope exits restore the prior mapping list.
function bindLocal(st: =EmitSt, name: String, val: String): =EmitSt {
  return bindOwnedLocal(st: st, name: Some(name), val: val)
}

function bindOwnedLocal(st: =EmitSt, name: Option<String>, val: String): =EmitSt {
  let scalar = valueScalar(value: val)
  if (name == None && needsArc(value: val) == No) {
    return st
  }
  let EmitSt(=code, meta) = st
  let EmitMeta(tmp, strs, entryMain, hasMain, locals, entryAt, entryAllocas, fnDone, sigs, pendingFns, slotScalars) = meta
  let id = match name { Some(value) => rsIdent(name: value), None => "temporary" }
  let slot = "%" + id + ".addr." + util.intToString(n: tmp)
  let =st2 = packState(
    code: code,
    tmp: match tmp + 1 { Ok(v) => v, Err(_) => tmp },
    strs: strs,
    entryMain: entryMain,
    hasMain: hasMain,
    locals: list.prepend(item: match name {
      None => TemporaryOwner(register: val, slot: slot),
      Some(_) => NamedLocal(name: id, binding: LocalSlot(slot: slot, scalar: scalar), lifetime: localLifetime(locals: locals, name: id)),
    }, onto: locals),
    entryAt: entryAt,
    entryAllocas: entryAllocas + "  " + slot + " = alloca %UnoVal\n",
    fnDone: fnDone,
    sigs: sigs,
    pendingFns: pendingFns,
    slotScalars: slotScalars,
  )
  return appendCode(st: st2, line: "  store %UnoVal " + val + ", ptr " + slot + "\n")
}

function restoreLocals(st: =EmitSt, locals: List<Local>): =EmitSt {
  let EmitSt(=code, meta) = st
let EmitMeta(tmp, strs, entryMain, hasMain, currentLocals, entryAt, entryAllocas, fnDone, sigs, pendingFns, slotScalars) = meta
  let =rebuilt = packState(
    code: code, tmp: tmp, strs: strs, entryMain: entryMain, hasMain: hasMain,
    locals: currentLocals, entryAt: entryAt,
    entryAllocas: entryAllocas, fnDone: fnDone, sigs: sigs, pendingFns: pendingFns, slotScalars: slotScalars,
  )
  let =released = if (fnDone == Yes) {
    produce rebuilt
  } else {
    produce releaseLocalsTo(
      current: currentLocals,
      keepCount: match list.length(of: locals) { Ok(value) => value, Err(_) => 0 },
      st: rebuilt,
    )
  }
  let EmitSt(=releasedCode, releasedMeta) = released
let EmitMeta(
    releasedTmp, releasedStrs, releasedEntryMain, releasedHasMain,
    _, releasedEntryAt, releasedEntryAllocas, releasedFnDone,
    releasedSigs, releasedPendingFns, releasedSlotScalars,
  ) = releasedMeta
  return packState(
    code: releasedCode,
    tmp: releasedTmp,
    strs: releasedStrs,
    entryMain: releasedEntryMain,
    hasMain: releasedHasMain,
    locals: locals,
    entryAt: releasedEntryAt,
    entryAllocas: releasedEntryAllocas,
    fnDone: releasedFnDone,
    sigs: releasedSigs,
    pendingFns: releasedPendingFns,
    slotScalars: releasedSlotScalars,
  )
}

function setLocalsWithoutRelease(st: =EmitSt, locals: List<Local>): =EmitSt {
  let EmitSt(=code, meta) = st
let EmitMeta(tmp, strs, entryMain, hasMain, _, entryAt, entryAllocas, fnDone, sigs, pendingFns, slotScalars) = meta
  return packState(
    code: code,
    tmp: tmp,
    strs: strs,
    entryMain: entryMain,
    hasMain: hasMain,
    locals: locals,
    entryAt: entryAt,
    entryAllocas: entryAllocas,
    fnDone: fnDone,
    sigs: sigs,
    pendingFns: pendingFns,
    slotScalars: slotScalars,
  )
}

/// Release lexical owners introduced after a saved scope. Locals form a
/// prepend-only stack, so keeping the oldest `keepCount` entries is exact.
function releaseLocalsTo(
  current: List<Local>,
  keepCount: Int,
  st: =EmitSt,
): =EmitSt {
  let count = match list.length(of: current) { Ok(value) => value, Err(_) => keepCount }
  if (count <= keepCount) {
    return st
  } else {
    return match current {
      [] => st,
      [local, ...rest] => releaseLocalsTo(current: rest, keepCount: keepCount, st: match local {
        ReusableBlock(slot: slot, arity: _) => appendCode(st: st, line: dropReusableBlockIr(slot: slot)),
        _ => match releasableSlot(local: local) {
          None => st,
          Some(slot) => {
            let EmitSt(=code, meta) = st
            let value = reservedTemp(meta: meta, offset: 0)
            produce appendCode(
              st: reserveTemps(code: code, meta: meta, count: 1),
              line: "  " + value + " = load %UnoVal, ptr " + slot + "\n"
                + "  call void @uno_arc_release_fast(%UnoVal " + value + ")\n",
            )
          },
        },
      }),
    }
  }
}

function releaseValues(values: List<String>, st: =EmitSt): =EmitSt {
  let line = releaseValuesIr(values: values)
  return if (line == "") { produce st } else { produce appendCode(st: st, line: line) }
}

/// The slot that owns a heap reference, if this local can own one.
function releasableSlot(local: Local): Option<String> {
  return match local {
    TemporaryOwner(register: _, slot: slot) => Some(slot),
    NamedLocal(name: _, binding: LocalSlot(slot: slot, scalar: scalar), lifetime: _) => ownsHeap(scalar: scalar) == Yes ? Some(slot) : None,
    PendingReads(names: _) | FunctionExit | ReusableBlock(slot: _, arity: _) | HostBorrows(names: _) | ReturnsWord(word: _) => None,
  }
}

function dropReusableBlockIr(slot: String): String {
  return "  call void @uno_arc_named_drop_reuse_slot(ptr " + slot + ")\n"
}

function releaseLocalValuesIr(locals: List<Local>): String {
  return match locals {
    [] => "",
    [ReusableBlock(slot: slot, arity: _), ...rest] => dropReusableBlockIr(slot: slot) + releaseLocalValuesIr(locals: rest),
    [local, ...rest] => match releasableSlot(local: local) {
      None => releaseLocalValuesIr(locals: rest),
      Some(slot) => "  call void @uno_arc_release_slot_fast(ptr " + slot + ")\n"
        + releaseLocalValuesIr(locals: rest),
    },
  }
}

function lookupLocalSlot(locals: List<Local>, name: String): Option<LocalSlot> {
  return match locals {
    [] => None,
    [NamedLocal(name: bound, binding: binding, lifetime: _), ...rest] => if (bound == name) {
      produce Some(binding)
    } else {
      produce lookupLocalSlot(locals: rest, name: name)
    },
    [_, ...rest] => lookupLocalSlot(locals: rest, name: name),
  }
}

/// Resolve one read together with whether the binding is dead after it.
function lookupLocalRead(locals: List<Local>, name: String): Option<LocalRead> {
  return lookupLocalReadGo(locals: locals, name: name, isPending: false, leavesFunction: false)
}

function lookupLocalReadGo(locals: List<Local>, name: String, isPending: Bool, leavesFunction: Bool): Option<LocalRead> {
  return match locals {
    [] => None,
    [NamedLocal(name: bound, binding: binding, lifetime: lifetime), ...rest] => if (bound == name) {
      produce Some(LocalRead(binding: binding, isLastUse: !isPending && lifetime == UntilLastUse))
    } else {
      produce lookupLocalReadGo(locals: rest, name: name, isPending: isPending, leavesFunction: leavesFunction)
    },
    [PendingReads(names: names), ...rest] => lookupLocalReadGo(
      locals: rest,
      name: name,
      isPending: isPending || (!leavesFunction && nameSetHas(set: names, name: name) == Yes),
      leavesFunction: leavesFunction,
    ),
    [FunctionExit, ...rest] => lookupLocalReadGo(locals: rest, name: name, isPending: isPending, leavesFunction: true),
    [_, ...rest] => lookupLocalReadGo(locals: rest, name: name, isPending: isPending, leavesFunction: leavesFunction),
  }
}

/// Load one owned value from a local. The last use takes the slot's owner and
/// leaves unit behind, so every scope-exit release of the slot stays valid.
function readLocalIr(register: String, read: LocalRead): String {
  let load = "  " + register + " = load %UnoVal, ptr " + read.binding.slot + "\n"
  return if (ownsHeap(scalar: read.binding.scalar) == Yes && read.isLastUse) {
    produce load + "  store %UnoVal zeroinitializer, ptr " + read.binding.slot + "\n"
  } else {
    produce load + retainValuesIr(values: [register])
  }
}


function localLifetime(locals: List<Local>, name: String): LocalLifetime {
  return match locals {
    [] => UntilLastUse,
    [HostBorrows(names: names), ..._] => if (nameInList(name: name, xs: names) == Yes) { produce WholeScope } else { produce UntilLastUse },
    [_, ...rest] => localLifetime(locals: rest, name: name),
  }
}

/// The stack a function body starts from.
function functionLocals(body: List<Expr>, result: NativeWord): List<Local> {
  let returned = match result { TaggedWord => [], word => [ReturnsWord(word: word)] }
  return match usesOf(items: body).hostBorrows {
    [] => returned,
    names => list.prepend(item: HostBorrows(names: names), onto: returned),
  }
}

/// The word the function being emitted returns.
function returnedWord(locals: List<Local>): NativeWord {
  return match locals {
    [] => TaggedWord,
    [ReturnsWord(word: word), ..._] => word,
    [_, ...rest] => returnedWord(locals: rest),
  }
}


/// A field's address is valid while the local that holds the field is.
function borrowedLocalName(owner: Expr): Option<String> {
  return match owner {
    EVar(name: name, span: _) => Some(rsIdent(name: name)),
    EField(base: base, name: _, span: _) => borrowedLocalName(owner: base),
    _ => None,
  }
}

/// What code that runs after some point may still do in the same function.
type Uses = Uses(
  /// Free names it reads, including those its lambdas capture.
  reads: NameSet,
  /// Field counts of the constructor blocks it builds in this frame.
  arities: List<Int>,
  /// Names it passes to the host with `*`.
  hostBorrows: List<String>,
)
/// One step of an evaluation sequence with everything the later steps use.
type Sequenced<T> = Sequenced(item: T, later: Uses)

function noUses(): Uses {
  return Uses(reads: emptyNameSet(), arities: [], hostBorrows: [])
}

function usesOf(items: List<Expr>): Uses {
  return usesBeforeBlock(items: items, after: noUses())
}

/// Pair every statement with the uses of the statements after it. One walk from
/// the end builds each set from the next, so the whole block costs one visit.
function sequencedBlock(items: List<Expr>): List<Sequenced<Expr>> {
  return sequencedBlockGo(reversed: list.reverse(of: items), after: noUses(), acc: [])
}

function sequencedBlockGo(reversed: List<Expr>, after: Uses, acc: List<Sequenced<Expr>>): List<Sequenced<Expr>> {
  return match reversed {
    [] => acc,
    [item, ...earlier] => sequencedBlockGo(
      reversed: earlier,
      after: usesBeforeStatement(item: item, outer: emptyNameSet(), after: after),
      acc: list.prepend(item: Sequenced(item: item, later: after), onto: acc),
    ),
  }
}

/// The same for operands, which bind no names: `values` lists the expressions
/// one item evaluates, and `last` is what runs after the final item.
function sequencedValues<T>(items: List<T>, values: (item: T) => List<Expr>, last: Uses): List<Sequenced<T>> {
  return sequencedValuesGo(reversed: list.reverse(of: items), values: values, after: last, acc: [])
}

function sequencedValuesGo<T>(reversed: List<T>, values: (item: T) => List<Expr>, after: Uses, acc: List<Sequenced<T>>): List<Sequenced<T>> {
  return match reversed {
    [] => acc,
    [item, ...earlier] => sequencedValuesGo(
      reversed: earlier,
      values: values,
      after: usesBeforeBlock(items: values(item: item), after: after),
      acc: list.prepend(item: Sequenced(item: item, later: after), onto: acc),
    ),
  }
}

/// Arms run after a scrutinee, and the later ones after a failed guard.
function sequencedArms(arms: List<MatchArm>): List<Sequenced<MatchArm>> {
  return sequencedArmsGo(reversed: list.reverse(of: arms), after: noUses(), acc: [])
}

function sequencedArmsGo(reversed: List<MatchArm>, after: Uses, acc: List<Sequenced<MatchArm>>): List<Sequenced<MatchArm>> {
  return match reversed {
    [] => acc,
    [arm, ...earlier] => sequencedArmsGo(
      reversed: earlier,
      after: usesBeforeArm(arm: arm, after: after),
      acc: list.prepend(item: Sequenced(item: arm, later: after), onto: acc),
    ),
  }
}

function usesBeforeArms(arms: List<MatchArm>, after: Uses): Uses {
  return list.fold(over: arms, from: after, with: (accumulated: Uses, item: MatchArm) => usesBeforeArm(arm: item, after: accumulated))
}

function usesBeforeArm(arm: MatchArm, after: Uses): Uses {
  let body = usesBefore(e: arm.body, after: after)
  return withoutBindings(names: patternBinds(p: arm.pattern, acc: []), outer: after.reads, uses: match arm.guard {
    None => body,
    Some(condition) => usesBefore(e: condition, after: body),
  })
}

function usesBeforeBlock(items: List<Expr>, after: Uses): Uses {
  return list.fold(
    over: list.reverse(of: items),
    from: after,
    with: (accumulated: Uses, item: Expr) => usesBeforeStatement(item: item, outer: after.reads, after: accumulated),
  )
}

/// `outer` holds the reads that follow the enclosing block.
function usesBeforeStatement(item: Expr, outer: NameSet, after: Uses): Uses {
  return match item {
    ELet(name: name, linear: _, ty: _, value: value, span: _) =>
      usesBefore(e: value, after: withoutBindings(names: [rsIdent(name: name)], outer: outer, uses: after)),
    ELetPattern(pat: pat, value: value, span: _) =>
      usesBefore(e: value, after: withoutBindings(names: patternBinds(p: pat, acc: []), outer: outer, uses: after)),
    _ => usesBefore(e: item, after: after),
  }
}

/// Leave the scope of `names`. A name that is also read after that scope means
/// an outer binding there, so it stays.
function withoutBindings(names: List<String>, outer: NameSet, uses: Uses): Uses {
  return Uses(
    reads: list.fold(over: names, from: uses.reads, with: (accumulated: NameSet, item: String) => match nameSetHas(set: outer, name: item) {
      Yes => accumulated,
      No => nameSetRemove(set: accumulated, name: item),
    }),
    arities: uses.arities,
    hostBorrows: uses.hostBorrows,
  )
}

function usesBeforeEach<T>(items: List<T>, value: (item: T) => Expr, after: Uses): Uses {
  return list.fold(over: items, from: after, with: (accumulated: Uses, item: T) => usesBefore(e: value(item: item), after: accumulated))
}

/// Add everything `e` uses to `after`, the uses of the code that follows it.
function usesBefore(e: Expr, after: Uses): Uses {
  return match e {
    EInt(value: _, span: _) | EFloat(value: _, span: _) | EBool(value: _, span: _) | EStr(value: _, span: _) => after,
    EVar(name: name, span: _) => Uses(
      reads: nameSetAdd(set: after.reads, name: rsIdent(name: name)), arities: after.arities, hostBorrows: after.hostBorrows,
    ),
    ETemplate(tag: tag, head: _, interpolations: interpolations, span: _) => {
      let holes = usesBeforeEach(items: interpolations, value: (item: TemplateInterpolation) => item.value, after: after)
      produce match tag { None => holes, Some(callee) => usesBefore(e: callee, after: holes) }
    },
    ECall(callee: callee, args: args, span: _) => {
      let called = usesBefore(e: callee, after: usesBeforeEach(items: args, value: (item: LabeledValue<Expr>) => item.value, after: after))
      produce match callee {
        EVar(name: name, span: _) | EField(base: _, name: name, span: _)
          if util.isUpperIdent(name: name) == Yes && wrapperSemanticTag(name: name) == None => Uses(
            reads: called.reads,
            arities: match list.length(of: args) {
              Ok(arity) => if (idxUsed(used: called.arities, i: arity) == Yes) {
                produce called.arities
              } else {
                produce list.prepend(item: arity, onto: called.arities)
              },
              Err(_) => panic("native constructor arity overflow"),
            },
            hostBorrows: called.hostBorrows,
          ),
        _ => called,
      }
    },
    EUnary(op: UBorrow, operand: owner, span: _) => withHostBorrow(owner: owner, uses: usesBefore(e: owner, after: after)),
    EExternBorrowAtBytes(storage: owner, offset: offset, span: _) =>
      withHostBorrow(owner: owner, uses: usesBefore(e: owner, after: usesBefore(e: offset, after: after))),
    EBinary(op: _, left: first, right: second, span: _)
    | EIndex(base: first, index: second, span: _)
    | EPipe(op: _, subject: first, stage: second, span: _) => usesBefore(e: first, after: usesBefore(e: second, after: after)),
    EUnary(op: _, operand: inner, span: _)
    | ELet(name: _, linear: _, ty: _, value: inner, span: _)
    | ELetPattern(pat: _, value: inner, span: _)
    | EField(base: inner, name: _, span: _)
    | EOptionalField(base: inner, name: _, span: _)
    | ETry(inner: inner, span: _) | EAwait(inner: inner, span: _) | EReturn(inner: inner, span: _)
    | EProduce(inner: inner, span: _) | EPanic(inner: inner, span: _) | EInspect(inner: inner, span: _) => usesBefore(e: inner, after: after),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) =>
      usesBefore(e: cond, after: usesBeforeBlock(items: thenItems, after: usesBeforeBlock(items: elseItems, after: after))),
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) =>
      usesBefore(e: cond, after: usesBefore(e: thenExpr, after: usesBefore(e: elseExpr, after: after))),
    EMatch(scrut: scrut, arms: arms, span: _) => usesBefore(e: scrut, after: usesBeforeArms(arms: arms, after: after)),
    EBlock(items: items, span: _) => usesBeforeBlock(items: items, after: after),
    ELambda(params: params, body: body, span: _) => {
      // The body runs in its own frame, which cannot reach this one's blocks.
      let inner = withoutBindings(names: paramNameList(params: params, acc: []), outer: after.reads, uses: usesBefore(e: body, after: after))
      produce Uses(reads: inner.reads, arities: after.arities, hostBorrows: inner.hostBorrows)
    },
    EList(items: items, span: _) => usesBeforeEach(items: items, value: (item: Expr) => item, after: after),
    ERecord(fields: fields, span: _) => usesBeforeEach(items: fields, value: (item: NamedValue<Expr>) => item.value, after: after),
    EDict(entries: entries, span: _) => usesBeforeEach(
      items: entries,
      value: (item: DictionaryEntry) => item.key,
      after: usesBeforeEach(items: entries, value: (item: DictionaryEntry) => item.value, after: after),
    ),
  }
}

function withHostBorrow(owner: Expr, uses: Uses): Uses {
  return match borrowedLocalName(owner: owner) {
    None => uses,
    Some(name) => Uses(reads: uses.reads, arities: uses.arities, hostBorrows: addUnique(name: name, acc: uses.hostBorrows)),
  }
}

/// Record what runs after the expression emitted next. Every caller pairs this
/// with `endPendingReads` before it emits that later code.
function beginPendingReads(later: Uses, st: =EmitSt): =EmitSt {
  let EmitSt(=code, meta) = st
  let locals = list.prepend(item: PendingReads(names: later.reads), onto: meta.locals)
  return setLocalsWithoutRelease(st: EmitSt(code: code, meta: meta), locals: locals)
}

/// `before` is the stack `beginPendingReads` started from. Entries the emitted
/// expression left above it, such as borrowed operands, stay in place.
function endPendingReads(before: List<Local>, st: =EmitSt): =EmitSt {
  let EmitSt(=code, meta) = st
  let locals = if (meta.fnDone == Yes) { produce before } else { produce withoutNewestPendingReads(locals: meta.locals) }
  return setLocalsWithoutRelease(st: EmitSt(code: code, meta: meta), locals: locals)
}

function withoutNewestPendingReads(locals: List<Local>): List<Local> {
  return match locals {
    [] => panic("native emission lost its pending reads"),
    [PendingReads(names: _), ...rest] => rest,
    [local, ...rest] => list.prepend(item: local, onto: withoutNewestPendingReads(locals: rest)),
  }
}

/// Emit a value that is evaluated before `later`.
function emitExprBefore(e: Expr, later: Uses, prefix: String, aliases: List<Alias>, st: =EmitSt): =LlvmER {
  let EmitSt(=code, meta) = st
  let =pending = beginPendingReads(later: later, st: EmitSt(code: code, meta: meta))
  let LlvmER(=evaluated, value) = emitExpr(e: e, prefix: prefix, aliases: aliases, st: pending, position: ValuePosition)
  return LlvmER(st: endPendingReads(before: meta.locals, st: evaluated), val: value)
}


/// Read the static type back from an emitted value's spelling. `%int.` and
/// `%bool.` registers always hold tags 1 and 2; `%float.` registers hold a
/// non-heap value; `%type.N.` registers hold the nominal type with index N.
/// Constants carry their tag. Everything else is unproven.
function valueScalar(value: String): StaticType {
  return if (util.startsWith(s: value, prefix: "%t") == Yes) {
    produce if (util.startsWith(s: value, prefix: "%type.") == Yes) { produce StaticNominal(index: spelledTypeIndex(value: value, at: 6, index: 0)) } else { produce UnknownValue }
  } else if (util.startsWith(s: value, prefix: "%int.") == Yes || util.startsWith(s: value, prefix: "{ i64 1, ") == Yes) {
    produce StaticInt
  } else if (util.startsWith(s: value, prefix: "%bool.") == Yes || util.startsWith(s: value, prefix: "{ i64 2, ") == Yes) {
    produce StaticBool
  } else if (util.startsWith(s: value, prefix: "%float.") == Yes || util.startsWith(s: value, prefix: "{ i64 12, ") == Yes) {
    produce StaticFloat
  } else if (value == "%zero_val" || value == "zeroinitializer" || value == llvmUnitValue(seed: 0)) {
    produce StaticUnit
  } else {
    produce UnknownValue
  }
}

/// Scalars and immortal constants never need a reference-count operation.
function needsArc(value: String): Pred {
  return if (ownsHeap(scalar: valueScalar(value: value)) == No || util.startsWith(s: value, prefix: "{") == Yes) {
    produce No
  } else {
    produce Yes
  }
}

function ownsHeap(scalar: StaticType): Pred {
  return match scalar {
    StaticNominal(index: _) | UnknownValue => Yes,
    StaticInt | StaticBool | StaticFloat | StaticUnit => No,
  }
}

/// Spell the register of a load whose type is known. Int and Bool stay raw until
/// `emitScalarView` rebuilds them.
function viewRegister(scalar: StaticType, register: String): String {
  return match scalar {
    StaticInt | StaticBool => register,
    _ => scalarRegister(scalar: scalar, register: register),
  }
}

/// The decimal index spelled from `at` up to the next dot.
function spelledTypeIndex(value: String, at: Int, index: Int): Int {
  let digit = util.charAt(s: value, i: at)
  if (util.isDigit(ch: digit) == No) {
    return index
  }
  return match at + 1 {
    Err(_) => panic("native register name overflow"),
    Ok(next) => match index * 10 {
      Err(_) => panic("native type index overflow"),
      Ok(shifted) => match shifted + string.firstUtf8Byte(of: digit) {
        Err(_) => panic("native type index overflow"),
        Ok(encoded) => match encoded - 48 {
          Err(_) => panic("native type index overflow"),
          Ok(value2) => spelledTypeIndex(value: value, at: next, index: value2),
        },
      },
    },
  }
}

/// Spell a reserved `%tN` register so `valueScalar` recovers its type.
function scalarRegister(scalar: StaticType, register: String): String {
  let suffix = string.slice(of: register, from: 1, to: string.length(of: register))
  return match scalar {
    StaticInt => "%int." + suffix,
    StaticBool => "%bool." + suffix,
    StaticFloat => "%float." + suffix,
    StaticNominal(index: index) => "%type." + util.intToString(n: index) + "." + suffix,
    StaticUnit | UnknownValue => register,
  }
}

let nominalKeyPrefix: String = "type."

/// The table key of the type `name` declared in the module `prefix`.
function nominalKey(prefix: String, name: String): String {
  return nominalKeyPrefix + prefix + "_" + name
}

/// Type names share the alias list with values, spelled as their import is.
function typeAliasName(name: String): String {
  return "type " + name
}

/// A type parameter hides every declared or imported type of the same name.
function withTypeParameters(generics: List<String>, aliases: List<Alias>): List<Alias> {
  return list.fold(over: generics, from: aliases, with: (accumulated: List<Alias>, item: String) =>
    list.prepend(item: Alias(name: typeAliasName(name: item), prefix: ""), onto: accumulated))
}

/// The language prelude reserves these names, so neither a declaration nor a
/// type parameter can give them another meaning.
function declaredType(ty: TypeExpr, prefix: String, aliases: List<Alias>): DeclaredType {
  return match ty {
    TENamed(name: "Int", args: [], linear: _) => DeclaredInt,
    TENamed(name: "Bool", args: [], linear: _) => DeclaredBool,
    TENamed(name: "Float", args: [], linear: _) => DeclaredFloat,
    TENamed(name: name, args: _, linear: _) => if (name == "String" || name == "List" || name == "Option" || name == "Result") {
      produce DeclaredOther
    } else {
      produce match lookupAlias(aliases: aliases, name: typeAliasName(name: name)) {
        Some("") => DeclaredOther,
        Some(owner) => DeclaredNominal(key: nominalKey(prefix: owner, name: name)),
        None => DeclaredNominal(key: nominalKey(prefix: prefix, name: name)),
      }
    },
    _ => DeclaredOther,
  }
}

function annotatedType(ty: Option<TypeExpr>, prefix: String, aliases: List<Alias>): DeclaredType {
  return match ty {
    None => DeclaredOther,
    Some(annotation) => declaredType(ty: annotation, prefix: prefix, aliases: aliases),
  }
}

function staticType(declared: DeclaredType, sigs: SigTable): StaticType {
  return match declared {
    DeclaredInt => StaticInt,
    DeclaredBool => StaticBool,
    DeclaredFloat => StaticFloat,
    DeclaredOther => UnknownValue,
    // Host types, subsets and types of modules this backend skips have no entry.
    DeclaredNominal(key: key) => match lookupSignature(sigs: sigs, mangled: key) {
      Some(NominalType(_, index)) => StaticNominal(index: index),
      _ => UnknownValue,
    },
  }
}

/// The declared result type of a registered function or module value.
function signatureScalar(sigs: SigTable, mangled: String): StaticType {
  return match lookupSignature(sigs: sigs, mangled: mangled) {
    None | Some(NominalType(_, _)) => UnknownValue,
    Some(FnSig(_, _, _, result)) => staticType(declared: result, sigs: sigs),
    Some(ModuleValue(_, ty)) => staticType(declared: ty, sigs: sigs),
  }
}

/// The fields of `constructor` when `value` is proven to have a type that
/// declares it. Constructor names alone do not identify a type.
function constructorFields(value: String, constructor: String, sigs: SigTable): Option<List<TypedSlot>> {
  return match nominalConstructors(value: value, sigs: sigs) {
    None => None,
    Some(constructors) => constructorFieldsIn(constructors: constructors, name: constructor),
  }
}

function constructorFieldsIn(constructors: List<ConstructorLayout>, name: String): Option<List<TypedSlot>> {
  return match constructors {
    [] => None,
    [constructor, ...rest] => if (constructor.name == name) {
      produce Some(constructor.fields)
    } else {
      produce constructorFieldsIn(constructors: rest, name: name)
    },
  }
}

function nominalConstructors(value: String, sigs: SigTable): Option<List<ConstructorLayout>> {
  return match valueScalar(value: value) {
    StaticNominal(index: index) => match vector.get(of: sigs.nominals, at: index) {
      Some(nominal) => Some(nominal.value),
      None => panic("native value has an unregistered type: " + value),
    },
    _ => None,
  }
}

function itemAt<T>(items: List<T>, index: Int): Option<T> {
  return match items {
    [] => None,
    [item, ...rest] => if (index == 0) {
      produce Some(item)
    } else {
      produce match index - 1 { Ok(next) => itemAt(items: rest, index: next), Err(_) => None }
    },
  }
}

type StaticField = StaticField(index: Int, scalar: StaticType)

/// Where `value.name` lives when the static type of `value` has exactly one
/// constructor. `value` stays dynamic: it also projects transparent carriers.
function staticField(value: String, name: String, sigs: SigTable): Option<StaticField> {
  return match nominalConstructors(value: value, sigs: sigs) {
    Some([constructor]) => if (name == "value") { produce None } else {
      produce staticFieldIn(fields: constructor.fields, name: name, index: 0, sigs: sigs)
    },
    _ => None,
  }
}

function staticFieldIn(fields: List<TypedSlot>, name: String, index: Int, sigs: SigTable): Option<StaticField> {
  return match fields {
    [] => None,
    [field, ...rest] => if (field.name == name) {
      produce Some(StaticField(index: index, scalar: staticType(declared: field.ty, sigs: sigs)))
    } else {
      produce staticFieldIn(
        fields: rest, name: name,
        index: match index + 1 { Ok(next) => next, Err(_) => panic("native constructor field index overflow") },
        sigs: sigs,
      )
    },
  }
}

/// The static type of the field at `index`, if the constructor is known.
function slotScalarAt(fields: Option<List<TypedSlot>>, index: Int, sigs: SigTable): StaticType {
  return match fields {
    None => UnknownValue,
    Some(slots) => match itemAt(items: slots, index: index) {
      Some(slot) => staticType(declared: slot.ty, sigs: sigs),
      None => panic("resolved constructor field is outside its declared layout"),
    },
  }
}

/// Give a value the static spelling of its declared type.
function emitDeclaredView(value: String, declared: DeclaredType, st: =EmitSt): =LlvmER {
  let EmitSt(=code, meta) = st
  return emitScalarView(value: value, scalar: staticType(declared: declared, sigs: meta.sigs), st: EmitSt(code: code, meta: meta))
}

/// Rebuilding Int and Bool around their constant tag also lets LLVM fold tag
/// tests.
function emitScalarView(value: String, scalar: StaticType, st: =EmitSt): =LlvmER {
  if (needsArc(value: value) == No || valueScalar(value: value) == scalar) {
    return LlvmER(st: st, val: value)
  }
  return match scalar {
    UnknownValue | StaticUnit => LlvmER(st: st, val: value),
    StaticFloat | StaticNominal(index: _) => {
      let EmitSt(=code, meta) = st
      let result = scalarRegister(scalar: scalar, register: reservedTemp(meta: meta, offset: 0))
      produce LlvmER(st: appendCode(
        st: reserveTemps(code: code, meta: meta, count: 1),
        line: "  " + result + " = select i1 true, %UnoVal " + value + ", %UnoVal zeroinitializer\n",
      ), val: result)
    },
    StaticInt | StaticBool => {
      let EmitSt(=code, meta) = st
      let payload = reservedTemp(meta: meta, offset: 0)
      let result = scalarRegister(scalar: scalar, register: reservedTemp(meta: meta, offset: 1))
      produce LlvmER(st: appendCode(
        st: reserveTemps(code: code, meta: meta, count: 2),
        line: "  " + payload + " = extractvalue %UnoVal " + value + ", 1\n"
          + "  " + result + " = insertvalue %UnoVal { i64 " + (scalar == StaticInt ? "1" : "2")
          + ", i64 0 }, i64 " + payload + ", 1\n",
      ), val: result)
    },
  }
}

/// Turn an i1 register into a static Bool value.
function emitBoolBit(bit: String, st: =EmitSt): =LlvmER {
  let EmitSt(=code, meta) = st
  let word = reservedTemp(meta: meta, offset: 0)
  let result = scalarRegister(scalar: StaticBool, register: reservedTemp(meta: meta, offset: 1))
  return LlvmER(st: appendCode(
    st: reserveTemps(code: code, meta: meta, count: 2),
    line: "  " + word + " = zext i1 " + bit + " to i64\n"
      + "  " + result + " = insertvalue %UnoVal { i64 2, i64 0 }, i64 " + word + ", 1\n",
  ), val: result)
}

/// Consume one condition value into the i1 register `bit`.
function truthIr(bit: String, value: String): String {
  return if (valueScalar(value: value) == StaticBool) {
    produce "  " + bit + ".word = extractvalue %UnoVal " + value + ", 1\n"
      + "  " + bit + " = icmp ne i64 " + bit + ".word, 0\n"
  } else {
    produce "  " + bit + " = call i1 @uno_as_bool(%UnoVal " + value + ")\n"
      + releaseValuesIr(values: [value])
  }
}

/// Reserve frame storage in the entry block. LLVM promotes, inlines and turns
/// self tail calls into loops only for functions without dynamic allocas.
function allocateFrameSlot(slot: String, storage: String, st: =EmitSt): =EmitSt {
  let EmitSt(=code, meta) = st
  let EmitMeta(tmp, strs, entryMain, hasMain, locals, entryAt, entryAllocas, fnDone, sigs, pendingFns, slotScalars) = meta
  return packState(
    code: code,
    tmp: tmp,
    strs: strs,
    entryMain: entryMain,
    hasMain: hasMain,
    locals: locals,
    entryAt: entryAt,
    entryAllocas: entryAllocas + "  " + slot + " = alloca " + storage + "\n",
    fnDone: fnDone,
    sigs: sigs,
    pendingFns: pendingFns,
    slotScalars: slotScalars,
  )
}

function setSlotScalars(slotScalars: List<SlotScalar>, st: =EmitSt): =EmitSt {
  let EmitSt(=code, meta) = st
  let EmitMeta(tmp, strs, entryMain, hasMain, locals, entryAt, entryAllocas, fnDone, sigs, pendingFns, _) = meta
  return packState(
    code: code,
    tmp: tmp,
    strs: strs,
    entryMain: entryMain,
    hasMain: hasMain,
    locals: locals,
    entryAt: entryAt,
    entryAllocas: entryAllocas,
    fnDone: fnDone,
    sigs: sigs,
    pendingFns: pendingFns,
    slotScalars: slotScalars,
  )
}

/// Every value that reaches a region's result slot goes through here, so the
/// joined kind at `loadResult` holds for all predecessors.
function storeResult(value: String, slot: String, st: =EmitSt): =EmitSt {
  let EmitSt(=code, meta) = st
  let joined = joinSlotScalar(entries: meta.slotScalars, slot: slot, scalar: valueScalar(value: value))
  return appendCode(
    st: setSlotScalars(slotScalars: joined, st: EmitSt(code: code, meta: meta)),
    line: "  store %UnoVal " + value + ", ptr " + slot + "\n",
  )
}

function joinSlotScalar(entries: List<SlotScalar>, slot: String, scalar: StaticType): List<SlotScalar> {
  return match entries {
    [] => [SlotScalar(slot: slot, scalar: scalar)],
    [entry, ...rest] => if (entry.slot == slot) {
      produce list.prepend(
        item: SlotScalar(slot: slot, scalar: entry.scalar == scalar ? scalar : UnknownValue),
        onto: rest,
      )
    } else {
      produce list.prepend(item: entry, onto: joinSlotScalar(entries: rest, slot: slot, scalar: scalar))
    },
  }
}

function slotScalar(entries: List<SlotScalar>, slot: String): StaticType {
  return match entries {
    [] => UnknownValue,
    [entry, ...rest] => if (entry.slot == slot) {
      produce entry.scalar
    } else {
      produce slotScalar(entries: rest, slot: slot)
    },
  }
}

function withoutSlotScalar(entries: List<SlotScalar>, slot: String): List<SlotScalar> {
  return match entries {
    [] => [],
    [entry, ...rest] => if (entry.slot == slot) {
      produce rest
    } else {
      produce list.prepend(item: entry, onto: withoutSlotScalar(entries: rest, slot: slot))
    },
  }
}

/// Close a result slot after its join label.
function loadResult(slot: String, st: =EmitSt): =LlvmER {
  let EmitSt(=code, meta) = st
  let scalar = slotScalar(entries: meta.slotScalars, slot: slot)
  let remaining = withoutSlotScalar(entries: meta.slotScalars, slot: slot)
  let out = scalarRegister(scalar: scalar, register: reservedTemp(meta: meta, offset: 0))
  return LlvmER(
    st: appendCode(
      st: setSlotScalars(slotScalars: remaining, st: reserveTemps(code: code, meta: meta, count: 1)),
      line: "  " + out + " = load %UnoVal, ptr " + slot + "\n",
    ),
    val: scalar == StaticUnit ? llvmUnitValue(seed: 0) : out,
  )
}

/// Splice pending entry allocas after `entryAt` and clear the buffer.
function flushEntryAllocas(st: =EmitSt): =EmitSt {
  let EmitSt(=code, meta) = st
  let EmitMeta(tmp, strs, entryMain, hasMain, locals, entryAt, entryAllocas, fnDone, sigs, pendingFns, slotScalars) = meta
  if (entryAllocas == "" || entryAt < 0) {
    return packState(
      code: code,
      tmp: tmp,
      strs: strs,
      entryMain: entryMain,
      hasMain: hasMain,
      locals: locals,
      entryAt: -1,
      entryAllocas: "",
      fnDone: fnDone,
      sigs: sigs,
      pendingFns: pendingFns,
      slotScalars: slotScalars,
    )
  } else {
    let =inserted = insertBuilder(builder: code, at: entryAt, text: entryAllocas)
    return packState(
      code: inserted,
      tmp: tmp,
      strs: strs,
      entryMain: entryMain,
      hasMain: hasMain,
      locals: locals,
      entryAt: -1,
      entryAllocas: "",
      fnDone: fnDone,
      sigs: sigs,
      pendingFns: pendingFns,
      slotScalars: slotScalars,
    )
  }
}

function tmpName(tmp: Int): String {
  return "%t" + util.intToString(n: tmp)
}

function reservedTempIndex(meta: EmitMeta, offset: Int): Int {
  return match meta.tmp + offset {
    Ok(value) => value,
    Err(_) => meta.tmp,
  }
}

function reservedTemp(meta: EmitMeta, offset: Int): String {
  return tmpName(tmp: reservedTempIndex(meta: meta, offset: offset))
}

function reserveTemps(code: =Builder, meta: EmitMeta, count: Int): =EmitSt {
  let EmitMeta(tmp, strs, entryMain, hasMain, locals, entryAt, entryAllocas, fnDone, sigs, pendingFns, slotScalars) = meta
  return packState(
    code: code,
    tmp: match tmp + count { Ok(value) => value, Err(_) => tmp },
    strs: strs,
    entryMain: entryMain,
    hasMain: hasMain,
    locals: locals,
    entryAt: entryAt,
    entryAllocas: entryAllocas,
    fnDone: fnDone,
    sigs: sigs,
    pendingFns: pendingFns,
    slotScalars: slotScalars,
  )
}

function appendCode(st: =EmitSt, line: String): =EmitSt {
  let EmitSt(=code, meta) = st
  return EmitSt(
    code: appendBuilder(builder: code, text: line),
    meta: meta,
  )
}

function appendBuilder(builder: =Builder, text: String): =Builder {
  return match textBuilder.appendSlice(
    builder: builder,
    source: text,
    from: 0,
    to: string.utf8ByteLength(of: text),
  ) {
    Appended(=next) => next,
    LimitExceeded(=full) => {
      textBuilder.discard(builder: full)
      produce panic("compiler text builder overflow")
    },
  }
}

function insertBuilder(builder: =Builder, at: Int, text: String): =Builder {
  return match textBuilder.insert(builder: builder, at: at, text: text) {
    Appended(=next) => next,
    LimitExceeded(=full) => {
      textBuilder.discard(builder: full)
      produce panic("compiler text builder overflow")
    },
  }
}

type =MeasuredCode = MeasuredCode(st: =EmitSt, length: Int)

function codeLength(st: =EmitSt): =MeasuredCode {
  let EmitSt(=code, meta) = st
  let Measured(=measured, length) = textBuilder.measure(builder: code)
  return MeasuredCode(
    st: EmitSt(code: measured, meta: meta),
    length: length,
  )
}

function selectEntryMain(st: =EmitSt, mangled: String): =EmitSt {
  let EmitSt(=code, meta) = st
let EmitMeta(tmp, strs, _, _, locals, entryAt, entryAllocas, fnDone, sigs, pendingFns, slotScalars) = meta
  return packState(
    code: code,
    tmp: tmp,
    strs: strs,
    entryMain: mangled,
    hasMain: Yes,
    locals: locals,
    entryAt: entryAt,
    entryAllocas: entryAllocas,
    fnDone: fnDone,
    sigs: sigs,
    pendingFns: pendingFns,
    slotScalars: slotScalars,
  )
}

function beginFunction(st: =EmitSt, header: String): =EmitSt {
  let EmitSt(=code, meta) = st
let EmitMeta(tmp, strs, entryMain, hasMain, locals, entryAt, entryAllocas, fnDone, sigs, pendingFns, slotScalars) = meta
  let MeasuredCode(=measuredState, length) = codeLength(st: packState(
    code: appendBuilder(builder: code, text: header),
    tmp: tmp,
    strs: strs,
    entryMain: entryMain,
    hasMain: hasMain,
    locals: locals,
    entryAt: entryAt,
    entryAllocas: entryAllocas,
    fnDone: fnDone,
    sigs: sigs,
    pendingFns: pendingFns,
    slotScalars: slotScalars,
  ))
  let EmitSt(=measured, measuredMeta) = measuredState
let EmitMeta(_, measuredStrs, measuredEntryMain, measuredHasMain, _, _, _, _, measuredSigs, measuredPendingFns, _) = measuredMeta
  return packState(
    code: measured,
    tmp: 0,
    strs: measuredStrs,
    entryMain: measuredEntryMain,
    hasMain: measuredHasMain,
    locals: [],
    entryAt: length,
    entryAllocas: "",
    fnDone: No,
    sigs: measuredSigs,
    pendingFns: measuredPendingFns,
    slotScalars: [],
  )
}

// Construct this immutable table once. `rsIdent` is on virtually every LLVM
// emission path; rebuilding the list per identifier used to allocate dozens
// of list nodes per call and drove the collector during self-hosted builds.
function rsIdent(name: String): String {
  return match name {
    "as" | "async" | "await" | "break" | "const" | "continue" | "crate" | "dyn"
    | "else" | "enum" | "extern" | "false" | "fn" | "for" | "if" | "impl" | "in"
    | "let" | "loop" | "match" | "mod" | "move" | "mut" | "pub" | "ref" | "return"
    | "self" | "Self" | "static" | "struct" | "super" | "trait" | "true" | "type"
    | "unsafe" | "use" | "where" | "while" | "main" | "box" | "try" | "yield"
    | "field" | "call" | "args" => "uno_" + name,
    _ => name,
  }
}

type NameQuad = NameQuad(
  b0: List<String>,
  b1: List<String>,
  b2: List<String>,
  b3: List<String>,
)

type NameGroup = NameGroup(
  q0: NameQuad,
  q1: NameQuad,
  q2: NameQuad,
  q3: NameQuad,
)

type NameSet = NameSet(
  g0: NameGroup,
  g1: NameGroup,
  g2: NameGroup,
  g3: NameGroup,
)

function emptyNameQuad(): NameQuad {
  return NameQuad(b0: [], b1: [], b2: [], b3: [])
}

function emptyNameGroup(): NameGroup {
  return NameGroup(
    q0: emptyNameQuad(),
    q1: emptyNameQuad(),
    q2: emptyNameQuad(),
    q3: emptyNameQuad(),
  )
}

function emptyNameSet(): NameSet {
  return NameSet(
    g0: emptyNameGroup(),
    g1: emptyNameGroup(),
    g2: emptyNameGroup(),
    g3: emptyNameGroup(),
  )
}

function nameHash64(s: String): Int {
  let b0 = string.firstUtf8Byte(of: s)
  let n = string.utf8ByteLength(of: s)
  let a = match b0 * 7 { Ok(v) => v, Err(_) => b0 }
  let b = match n * 13 { Ok(v) => v, Err(_) => n }
  let raw = match a + b { Ok(v) => v, Err(_) => n }
  let nonNeg = if (raw < 0) { produce 0 } else { produce raw }
  return match nonNeg % 64 { Ok(v) => v, Err(_) => 0 }
}

function nameListHas(xs: List<String>, name: String): Pred {
  return match xs {
    [] => No,
    [x, ...rest] => if (x == name) { produce Yes } else { produce nameListHas(xs: rest, name: name) },
  }
}

function nameQuadBucket(q: NameQuad, slot: Int): List<String> {
  if (slot == 0) { return q.b0 } else if (slot == 1) { return q.b1 } else if (slot == 2) { return q.b2 } else { return q.b3 }
}

function nameQuadWith(q: NameQuad, slot: Int, bucket: List<String>): NameQuad {
  if (slot == 0) {
    return NameQuad(b0: bucket, b1: q.b1, b2: q.b2, b3: q.b3)
  } else if (slot == 1) {
    return NameQuad(b0: q.b0, b1: bucket, b2: q.b2, b3: q.b3)
  } else if (slot == 2) {
    return NameQuad(b0: q.b0, b1: q.b1, b2: bucket, b3: q.b3)
  } else {
    return NameQuad(b0: q.b0, b1: q.b1, b2: q.b2, b3: bucket)
  }
}

function nameGroupBucket(g: NameGroup, mid: Int, lo: Int): List<String> {
  if (mid == 0) {
    return nameQuadBucket(q: g.q0, slot: lo)
  } else if (mid == 1) {
    return nameQuadBucket(q: g.q1, slot: lo)
  } else if (mid == 2) {
    return nameQuadBucket(q: g.q2, slot: lo)
  } else {
    return nameQuadBucket(q: g.q3, slot: lo)
  }
}

function nameGroupWith(g: NameGroup, mid: Int, lo: Int, bucket: List<String>): NameGroup {
  if (mid == 0) {
    return NameGroup(q0: nameQuadWith(q: g.q0, slot: lo, bucket: bucket), q1: g.q1, q2: g.q2, q3: g.q3)
  } else if (mid == 1) {
    return NameGroup(q0: g.q0, q1: nameQuadWith(q: g.q1, slot: lo, bucket: bucket), q2: g.q2, q3: g.q3)
  } else if (mid == 2) {
    return NameGroup(q0: g.q0, q1: g.q1, q2: nameQuadWith(q: g.q2, slot: lo, bucket: bucket), q3: g.q3)
  } else {
    return NameGroup(q0: g.q0, q1: g.q1, q2: g.q2, q3: nameQuadWith(q: g.q3, slot: lo, bucket: bucket))
  }
}

function nameSetBucketFor(set: NameSet, h: Int): List<String> {
  let hi = match h / 16 { Ok(v) => v, Err(_) => 0 }
  let rem = match h % 16 { Ok(v) => v, Err(_) => 0 }
  let mid = match rem / 4 { Ok(v) => v, Err(_) => 0 }
  let lo = match rem % 4 { Ok(v) => v, Err(_) => 0 }
  if (hi == 0) {
    return nameGroupBucket(g: set.g0, mid: mid, lo: lo)
  } else if (hi == 1) {
    return nameGroupBucket(g: set.g1, mid: mid, lo: lo)
  } else if (hi == 2) {
    return nameGroupBucket(g: set.g2, mid: mid, lo: lo)
  } else {
    return nameGroupBucket(g: set.g3, mid: mid, lo: lo)
  }
}

function nameSetHas(set: NameSet, name: String): Pred {
  return nameListHas(xs: nameSetBucketFor(set: set, h: nameHash64(s: name)), name: name)
}

function nameSetWith(set: NameSet, h: Int, bucket: List<String>): NameSet {
  let hi = match h / 16 { Ok(v) => v, Err(_) => 0 }
  let rem = match h % 16 { Ok(v) => v, Err(_) => 0 }
  let mid = match rem / 4 { Ok(v) => v, Err(_) => 0 }
  let lo = match rem % 4 { Ok(v) => v, Err(_) => 0 }
  if (hi == 0) {
    return NameSet(g0: nameGroupWith(g: set.g0, mid: mid, lo: lo, bucket: bucket), g1: set.g1, g2: set.g2, g3: set.g3)
  } else if (hi == 1) {
    return NameSet(g0: set.g0, g1: nameGroupWith(g: set.g1, mid: mid, lo: lo, bucket: bucket), g2: set.g2, g3: set.g3)
  } else if (hi == 2) {
    return NameSet(g0: set.g0, g1: set.g1, g2: nameGroupWith(g: set.g2, mid: mid, lo: lo, bucket: bucket), g3: set.g3)
  } else {
    return NameSet(g0: set.g0, g1: set.g1, g2: set.g2, g3: nameGroupWith(g: set.g3, mid: mid, lo: lo, bucket: bucket))
  }
}

function nameSetAdd(set: NameSet, name: String): NameSet {
  let h = nameHash64(s: name)
  let bucket = nameSetBucketFor(set: set, h: h)
  if (nameListHas(xs: bucket, name: name) == Yes) {
    return set
  }
  return nameSetWith(set: set, h: h, bucket: list.prepend(item: name, onto: bucket))
}

function nameSetRemove(set: NameSet, name: String): NameSet {
  let h = nameHash64(s: name)
  let bucket = nameSetBucketFor(set: set, h: h)
  if (nameListHas(xs: bucket, name: name) == No) {
    return set
  }
  return nameSetWith(set: set, h: h, bucket: nameListWithout(xs: bucket, name: name))
}

function nameListWithout(xs: List<String>, name: String): List<String> {
  return match xs {
    [] => [],
    [x, ...rest] => if (x == name) { produce rest } else { produce list.prepend(item: x, onto: nameListWithout(xs: rest, name: name)) },
  }
}

function nameSetAddKnown(set: NameSet, known: NameSet, name: String): NameSet {
  if (nameSetHas(set: known, name: name) == No) {
    return set
  }
  return nameSetAdd(set: set, name: name)
}

function nameSetAddAll(set: NameSet, names: List<String>): NameSet {
  return match names {
    [] => set,
    [n, ...rest] => nameSetAddAll(set: nameSetAdd(set: set, name: n), names: rest),
  }
}

function collectExprNames(e: Expr, known: NameSet, set: NameSet): NameSet {
  return match e {
    EInt(value: _, span: _) => set,
    EFloat(value: _, span: _) => set,
    EBool(value: _, span: _) => set,
    EStr(value: _, span: _) => set,
    EVar(name: name, span: _) => nameSetAddKnown(set: set, known: known, name: name),
    EField(base: base, name: name, span: _) => collectExprNames(e: base, known: known, set: nameSetAddKnown(set: set, known: known, name: name)),
    EOptionalField(base: base, name: name, span: _) => collectExprNames(e: base, known: known, set: nameSetAddKnown(set: set, known: known, name: name)),
    ECall(callee: callee, args: args, span: _) => collectLabeledExprNames(args: args, known: known, set: collectExprNames(e: callee, known: known, set: set)),
    EBinary(op: _, left: left, right: right, span: _) => collectExprNames(e: right, known: known, set: collectExprNames(e: left, known: known, set: set)),
    EUnary(op: _, operand: operand, span: _) => collectExprNames(e: operand, known: known, set: set),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => collectExprNames(e: offset, known: known, set: collectExprNames(e: storage, known: known, set: set)),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => collectExprListNames(
      es: elseItems,
      known: known,
      set: collectExprListNames(es: thenItems, known: known, set: collectExprNames(e: cond, known: known, set: set)),
    ),
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) => collectExprNames(
      e: elseExpr,
      known: known,
      set: collectExprNames(e: thenExpr, known: known, set: collectExprNames(e: cond, known: known, set: set)),
    ),
    EMatch(scrut: scrut, arms: arms, span: _) => collectMatchArmNames(arms: arms, known: known, set: collectExprNames(e: scrut, known: known, set: set)),
    EBlock(items: items, span: _) => collectExprListNames(es: items, known: known, set: set),
    ELet(name: _, linear: _, ty: _, value: value, span: _) => collectExprNames(e: value, known: known, set: set),
    ELetPattern(pat: _, value: value, span: _) => collectExprNames(e: value, known: known, set: set),
    ELambda(params: _, body: body, span: _) => collectExprNames(e: body, known: known, set: set),
    EList(items: items, span: _) => collectExprListNames(es: items, known: known, set: set),
    ERecord(fields: fields, span: _) => collectNamedExprNames(fields: fields, known: known, set: set),
    EDict(entries: entries, span: _) => collectDictEntryNames(entries: entries, known: known, set: set),
    EIndex(base: base, index: index, span: _) => collectExprNames(e: index, known: known, set: collectExprNames(e: base, known: known, set: set)),
    EPipe(op: _, subject: subject, stage: stage, span: _) => collectExprNames(e: stage, known: known, set: collectExprNames(e: subject, known: known, set: set)),
    ETry(inner: inner, span: _) => collectExprNames(e: inner, known: known, set: set),
    EAwait(inner: inner, span: _) => collectExprNames(e: inner, known: known, set: set),
    EReturn(inner: inner, span: _) => collectExprNames(e: inner, known: known, set: set),
    EProduce(inner: inner, span: _) => collectExprNames(e: inner, known: known, set: set),
    EPanic(inner: inner, span: _) => collectExprNames(e: inner, known: known, set: set),
    EInspect(inner: inner, span: _) => collectExprNames(e: inner, known: known, set: set),
    ETemplate(tag: tag, head: _, interpolations: interpolations, span: _) => {
      let s1 = match tag {
        None => set,
        Some(t) => collectExprNames(e: t, known: known, set: set),
      }
      produce collectTemplateNames(items: interpolations, known: known, set: s1)
    },
  }
}

function collectExprListNames(es: List<Expr>, known: NameSet, set: NameSet): NameSet {
  return match es {
    [] => set,
    [e, ...rest] => collectExprListNames(es: rest, known: known, set: collectExprNames(e: e, known: known, set: set)),
  }
}

function collectLabeledExprNames(args: List<LabeledValue<Expr>>, known: NameSet, set: NameSet): NameSet {
  return match args {
    [] => set,
    [arg, ...rest] => collectLabeledExprNames(args: rest, known: known, set: collectExprNames(e: arg.value, known: known, set: set)),
  }
}

function collectNamedExprNames(fields: List<NamedValue<Expr>>, known: NameSet, set: NameSet): NameSet {
  return match fields {
    [] => set,
    [f, ...rest] => collectNamedExprNames(fields: rest, known: known, set: collectExprNames(e: f.value, known: known, set: set)),
  }
}

function collectDictEntryNames(entries: List<DictionaryEntry>, known: NameSet, set: NameSet): NameSet {
  return match entries {
    [] => set,
    [entry, ...rest] => collectDictEntryNames(
      entries: rest,
      known: known,
      set: collectExprNames(e: entry.value, known: known, set: collectExprNames(e: entry.key, known: known, set: set)),
    ),
  }
}

function collectTemplateNames(items: List<TemplateInterpolation>, known: NameSet, set: NameSet): NameSet {
  return match items {
    [] => set,
    [item, ...rest] => collectTemplateNames(items: rest, known: known, set: collectExprNames(e: item.value, known: known, set: set)),
  }
}

function collectMatchArmNames(arms: List<MatchArm>, known: NameSet, set: NameSet): NameSet {
  return match arms {
    [] => set,
    [arm, ...rest] => {
      let s1 = match arm.guard {
        None => set,
        Some(g) => collectExprNames(e: g, known: known, set: set),
      }
      produce collectMatchArmNames(arms: rest, known: known, set: collectExprNames(e: arm.body, known: known, set: s1))
    },
  }
}

type PendingFn = PendingFn(name: String, body: List<Expr>)
type ReachSeed = ReachSeed(live: NameSet, pending: List<PendingFn>)

function collectDeclaredFnNamesDecls(decls: List<Decl>, acc: NameSet): NameSet {
  return match decls {
    [] => acc,
    [d, ...rest] => match d {
      DFunction(name: name, generics: _, params: _, ret: _, body: _, exported: _, isAsync: _, span: _) =>
        collectDeclaredFnNamesDecls(decls: rest, acc: nameSetAdd(set: acc, name: name)),
      _ => collectDeclaredFnNamesDecls(decls: rest, acc: acc),
    },
  }
}

function collectDeclaredFnNamesMods(mods: List<LoadedModule>, acc: NameSet): NameSet {
  return match mods {
    [] => acc,
    [m, ...rest] => if (nativeOwnsSource(module: m) == No) {
      produce collectDeclaredFnNamesMods(mods: rest, acc: acc)
    } else {
      produce collectDeclaredFnNamesMods(mods: rest, acc: collectDeclaredFnNamesDecls(decls: m.module.decls, acc: acc))
    },
  }
}

function seedExternCallbacks(callbacks: List<ExternCallback>, set: NameSet): NameSet {
  return match callbacks {
    [] => set,
    [cb, ...rest] => seedExternCallbacks(
      callbacks: rest,
      set: nameSetAdd(set: nameSetAdd(set: set, name: cb.implementation), name: cb.local),
    ),
  }
}

function seedExternImpls(impls: List<ExternImpl>, set: NameSet): NameSet {
  return match impls {
    [] => set,
    [imp, ...rest] => seedExternImpls(impls: rest, set: nameSetAdd(set: set, name: imp.local)),
  }
}

function seedDeclsReach(decls: List<Decl>, known: NameSet, live: NameSet, pending: List<PendingFn>): ReachSeed {
  return match decls {
    [] => ReachSeed(live: live, pending: pending),
    [d, ...rest] => match d {
      DFunction(name: name, generics: _, params: _, ret: _, body: body, exported: _, isAsync: _, span: _) =>
        seedDeclsReach(decls: rest, known: known, live: live, pending: list.prepend(item: PendingFn(name: name, body: body), onto: pending)),
      DLet(name: _, linear: _, ty: _, value: value, exported: _, span: _) =>
        seedDeclsReach(decls: rest, known: known, live: collectExprNames(e: value, known: known, set: live), pending: pending),
      DExternTarget(path: _, target: ExternPosix, body: ExternDeclarations(types: _, functionTypes: _, constants: _, callbacks: callbacks, functions: _), span: _) =>
        seedDeclsReach(decls: rest, known: known, live: seedExternCallbacks(callbacks: callbacks, set: live), pending: pending),
      DExternTarget(path: _, target: ExternPosix, body: ExternImplementations(impls), span: _) =>
        seedDeclsReach(decls: rest, known: known, live: seedExternImpls(impls: impls, set: live), pending: pending),
      _ => seedDeclsReach(decls: rest, known: known, live: live, pending: pending),
    },
  }
}

function seedModsReach(mods: List<LoadedModule>, known: NameSet, live: NameSet, pending: List<PendingFn>): ReachSeed {
  return match mods {
    [] => ReachSeed(live: live, pending: pending),
    [m, ...rest] => if (nativeOwnsSource(module: m) == No) {
      produce seedModsReach(mods: rest, known: known, live: live, pending: pending)
    } else {
      let ReachSeed(live1, pending1) = seedDeclsReach(decls: m.module.decls, known: known, live: live, pending: pending)
      produce seedModsReach(mods: rest, known: known, live: live1, pending: pending1)
    },
  }
}

type ReachStep = ReachStep(live: NameSet, remaining: List<PendingFn>, changed: Pred)

function runReachPass(pending: List<PendingFn>, known: NameSet, live: NameSet, remaining: List<PendingFn>, changed: Pred): ReachStep {
  return match pending {
    [] => ReachStep(live: live, remaining: remaining, changed: changed),
    [pf, ...rest] => if (nameSetHas(set: live, name: pf.name) == Yes) {
      produce runReachPass(
        pending: rest,
        known: known,
        live: collectExprListNames(es: pf.body, known: known, set: live),
        remaining: remaining,
        changed: Yes,
      )
    } else {
      produce runReachPass(
        pending: rest,
        known: known,
        live: live,
        remaining: list.prepend(item: pf, onto: remaining),
        changed: changed,
      )
    },
  }
}

function fixpointReach(pending: List<PendingFn>, known: NameSet, live: NameSet): NameSet {
  let ReachStep(nextLive, remaining, changed) = runReachPass(
    pending: pending,
    known: known,
    live: live,
    remaining: [],
    changed: No,
  )
  return match changed {
    No => nextLive,
    Yes => fixpointReach(pending: remaining, known: known, live: nextLive),
  }
}

function computeLiveFunctionNames(mods: List<LoadedModule>): NameSet {
  let known = collectDeclaredFnNamesMods(mods: mods, acc: emptyNameSet())
  let base = nameSetAddAll(set: emptyNameSet(), names: [
    "main", "run", "managedProgramThread",
    "add", "sub", "mul", "div", "rem",
    "eq", "lt", "le", "gt", "ge",
    "toString", "toBool", "neg",
    "compilerShapeSchema", "compilerShapeMembers",
    "compilerShapeDecodeField", "compilerShapeObject",
    "compilerShapeEncodeField",
  ])
  let ReachSeed(seeded, pending) = seedModsReach(mods: mods, known: known, live: base, pending: [])
  return fixpointReach(pending: pending, known: known, live: seeded)
}

function filterLiveDecls(decls: List<Decl>, liveFns: NameSet, acc: List<Decl>): List<Decl> {
  return match decls {
    [] => list.reverse(of: acc),
    [d, ...rest] => match d {
      DFunction(name: name, generics: _, params: _, ret: _, body: _, exported: _, isAsync: _, span: _) =>
        if (nameSetHas(set: liveFns, name: name) == Yes) {
          produce filterLiveDecls(decls: rest, liveFns: liveFns, acc: list.prepend(item: d, onto: acc))
        } else {
          produce filterLiveDecls(decls: rest, liveFns: liveFns, acc: acc)
        },
      _ => filterLiveDecls(decls: rest, liveFns: liveFns, acc: list.prepend(item: d, onto: acc)),
    },
  }
}

function buildModuleLowerJobs(
  mods: List<LoadedModule>,
  allMods: List<LoadedModule>,
  liveFns: NameSet,
  allowSplit: Pred,
  acc: List<ModuleLowerJob>,
): List<ModuleLowerJob> {
  // Returns jobs in reversed (entry-first / biggest-first) order so
  // work-stealing workers start heavy modules immediately.
  return match mods {
    [] => acc,
    [m, ...rest] => if (nativeOwnsSource(module: m) == No) {
      produce buildModuleLowerJobs(mods: rest, allMods: allMods, liveFns: liveFns, allowSplit: allowSplit, acc: acc)
    } else {
      let filtered = Module(
        imports: m.module.imports,
        decls: filterLiveDecls(decls: m.module.decls, liveFns: liveFns, acc: []),
      )
      produce buildModuleLowerJobs(
        mods: rest,
        allMods: allMods,
        liveFns: liveFns,
        allowSplit: allowSplit,
        acc: list.prepend(
          item: ModuleLowerJob(loaded: m, filtered: filtered, allMods: allMods, allowSplit: allowSplit),
          onto: acc,
        ),
      )
    },
  }
}

function lowerModuleJob(job: ModuleLowerJob): ModuleLowerOutcome {
  let ModuleLowerJob(loaded, filtered, allMods, allowSplit) = job
  let functions = modules.importedFunctionsFor(
    imports: loaded.module.imports,
    fromPath: loaded.path,
    loaded: allMods,
  )
  let subsets = modules.importedSubsetsFor(
    imports: loaded.module.imports,
    fromPath: loaded.path,
    loaded: allMods,
  )
  let externTypes = modules.importedExternTypesFor(
    imports: loaded.module.imports,
    fromPath: loaded.path,
    loaded: allMods,
  )
  let declCount = match list.length(of: filtered.decls) {
    Ok(v) => v,
    Err(_) => 0,
  }
  if (allowSplit == Yes && declCount >= 24) {
    let lowerEnv = check.buildCodegenEnv(module: filtered, functions: functions, subsets: subsets)
    return LoweredDeferred(
      path: loaded.path,
      imports: filtered.imports,
      decls: filtered.decls,
      declCount: declCount,
      env: lowerEnv,
      externTypes: externTypes,
    )
  }
  let lowered = check.lowerModuleForCodegenSequential(
    module: filtered,
    functions: functions,
    subsets: subsets,
  )
  return LoweredReady(item: LoweredModuleItem(
    path: loaded.path,
    lowered: lowered,
    externTypes: externTypes,
  ))
}

function lowerDeclJobItem(job: LowerDeclJob): Decl {
  return check.lowerCodegenDeclWithEnv(decl: job.decl, env: job.env)
}

function lowerModuleJobsSequential(
  jobs: List<ModuleLowerJob>,
  acc: List<ModuleLowerOutcome>,
): List<ModuleLowerOutcome> {
  return match jobs {
    [] => list.reverse(of: acc),
    [job, ...rest] => lowerModuleJobsSequential(
      jobs: rest,
      acc: list.prepend(item: lowerModuleJob(job: job), onto: acc),
    ),
  }
}

function appendDeferredLowerDeclJobs(
  decls: List<Decl>,
  lowerEnv: CodegenLowerEnv,
  acc: List<LowerDeclJob>,
): List<LowerDeclJob> {
  return match decls {
    [] => acc,
    [d, ...rest] => appendDeferredLowerDeclJobs(
      decls: rest,
      lowerEnv: lowerEnv,
      acc: list.prepend(item: LowerDeclJob(decl: d, env: lowerEnv), onto: acc),
    ),
  }
}

function collectDeferredLowerDeclJobsReversed(
  outcomes: List<ModuleLowerOutcome>,
  acc: List<LowerDeclJob>,
): List<LowerDeclJob> {
  return match outcomes {
    [] => acc,
    [outcome, ...rest] => collectDeferredLowerDeclJobsReversed(
      outcomes: rest,
      acc: match outcome {
        LoweredReady(item: _) => acc,
        LoweredDeferred(path: _, imports: _, decls: decls, declCount: _, env: lowerEnv, externTypes: _) =>
          appendDeferredLowerDeclJobs(decls: decls, lowerEnv: lowerEnv, acc: acc),
      },
    ),
  }
}

function lowerDeclJobsSequential(jobs: List<LowerDeclJob>, acc: List<Decl>): List<Decl> {
  return match jobs {
    [] => list.reverse(of: acc),
    [job, ...rest] => lowerDeclJobsSequential(
      jobs: rest,
      acc: list.prepend(item: lowerDeclJobItem(job: job), onto: acc),
    ),
  }
}

type SplitLoweredDecls = SplitLoweredDecls(taken: List<Decl>, remaining: List<Decl>)

function takeLoweredDecls(xs: List<Decl>, n: Int, acc: List<Decl>): SplitLoweredDecls {
  if (n <= 0) {
    return SplitLoweredDecls(taken: list.reverse(of: acc), remaining: xs)
  }
  return match xs {
    [] => SplitLoweredDecls(taken: list.reverse(of: acc), remaining: []),
    [x, ...rest] => takeLoweredDecls(
      xs: rest,
      n: match n - 1 { Ok(v) => v, Err(_) => 0 },
      acc: list.prepend(item: x, onto: acc),
    ),
  }
}

function resolveLoweredOutcomes(
  outcomes: List<ModuleLowerOutcome>,
  loweredDecls: List<Decl>,
  acc: List<LoweredModuleItem>,
): List<LoweredModuleItem> {
  return match outcomes {
    [] => list.reverse(of: acc),
    [outcome, ...rest] => match outcome {
      LoweredReady(item: item) => resolveLoweredOutcomes(
        outcomes: rest,
        loweredDecls: loweredDecls,
        acc: list.prepend(item: item, onto: acc),
      ),
      LoweredDeferred(path: path, imports: imports, decls: _, declCount: count, env: _, externTypes: externTypes) => {
        let SplitLoweredDecls(mine, remaining) = takeLoweredDecls(xs: loweredDecls, n: count, acc: [])
        produce resolveLoweredOutcomes(
          outcomes: rest,
          loweredDecls: remaining,
          acc: list.prepend(
            item: LoweredModuleItem(
              path: path,
              lowered: Module(imports: imports, decls: mine),
              externTypes: externTypes,
            ),
            onto: acc,
          ),
        )
      },
    },
  }
}

type =PreparedAll = PreparedAll(st: =EmitSt, modules: List<PreparedModuleDecls>)

function prepareLoweredModules(
  items: List<LoweredModuleItem>,
  entryPath: String,
  st: =EmitSt,
  acc: List<PreparedModuleDecls>,
): =PreparedAll {
  return match items {
    [] => PreparedAll(st: st, modules: list.reverse(of: acc)),
    [LoweredModuleItem(path: path, lowered: lowered, externTypes: externTypes), ...rest] => {
      let prefix = manglePath(path: path)
      let aliases = buildAliases(imports: lowered.imports, fromPath: path)
      let overridden = posixImplementationNames(decls: lowered.decls, acc: [])
      let =stImported = emitImportedExternCarrierAdapters(
        types: externTypes,
        prefix: prefix,
        st: st,
      )
      let =st1 = emitTypeHelpers(decls: lowered.decls, prefix: prefix, aliases: aliases, st: stImported)
      let =st1b = registerFnSigs(decls: lowered.decls, prefix: prefix, aliases: aliases, st: st1, overridden: overridden)
      let =st1c = selectModuleMainBeforeEmission(
        decls: lowered.decls,
        prefix: prefix,
        entryPath: entryPath,
        modPath: path,
        st: st1b,
      )
      produce prepareLoweredModules(
        items: rest,
        entryPath: entryPath,
        st: st1c,
        acc: list.prepend(
          item: PreparedModuleDecls(
            decls: lowered.decls,
            prefix: prefix,
            aliases: aliases,
            modPath: path,
            overridden: overridden,
          ),
          onto: acc,
        ),
      )
    },
  }
}

function appendDeclJobsReversed(
  decls: List<Decl>,
  prefix: String,
  aliases: List<Alias>,
  entryPath: String,
  modPath: String,
  overridden: List<String>,
  sigs: SigTable,
  selectedMain: String,
  nextStringId: Int,
  acc: List<DeclEmitJob>,
): DeclEmitJobs {
  return match decls {
    [] => DeclEmitJobs(jobs: acc, nextStringId: nextStringId),
    [decl, ...rest] => {
      let stringTo = match nextStringId + 1000000 {
        Ok(value) => value,
        Err(_) => panic("LLVM declaration string range overflow"),
      }
      produce appendDeclJobsReversed(
        decls: rest,
        prefix: prefix,
        aliases: aliases,
        entryPath: entryPath,
        modPath: modPath,
        overridden: overridden,
        sigs: sigs,
        selectedMain: selectedMain,
        nextStringId: stringTo,
        acc: list.prepend(
          item: DeclEmitJob(
            decl: decl,
            prefix: prefix,
            aliases: aliases,
            entryPath: entryPath,
            modPath: modPath,
            overridden: overridden,
            sigs: sigs,
            selectedMain: selectedMain,
            stringFrom: nextStringId,
            stringTo: stringTo,
          ),
          onto: acc,
        ),
      )
    },
  }
}

function buildAllDeclEmitJobsReversed(
  prepared: List<PreparedModuleDecls>,
  entryPath: String,
  sigs: SigTable,
  selectedMain: String,
  nextStringId: Int,
  acc: List<DeclEmitJob>,
): DeclEmitJobs {
  return match prepared {
    [] => DeclEmitJobs(jobs: acc, nextStringId: nextStringId),
    [PreparedModuleDecls(decls: decls, prefix: prefix, aliases: aliases, modPath: modPath, overridden: overridden), ...rest] => {
      let DeclEmitJobs(acc1, nextId1) = appendDeclJobsReversed(
        decls: decls,
        prefix: prefix,
        aliases: aliases,
        entryPath: entryPath,
        modPath: modPath,
        overridden: overridden,
        sigs: sigs,
        selectedMain: selectedMain,
        nextStringId: nextStringId,
        acc: acc,
      )
      produce buildAllDeclEmitJobsReversed(
        prepared: rest,
        entryPath: entryPath,
        sigs: sigs,
        selectedMain: selectedMain,
        nextStringId: nextId1,
        acc: acc1,
      )
    },
  }
}

function emitPreparedModulesSequential(
  prepared: List<PreparedModuleDecls>,
  entryPath: String,
  st: =EmitSt,
): =EmitSt {
  return match prepared {
    [] => st,
    [PreparedModuleDecls(decls: decls, prefix: prefix, aliases: aliases, modPath: modPath, overridden: overridden), ...rest] => {
      let =next = emitDecls(
        decls: decls,
        prefix: prefix,
        aliases: aliases,
        entryPath: entryPath,
        modPath: modPath,
        overridden: overridden,
        st: st,
      )
      produce emitPreparedModulesSequential(prepared: rest, entryPath: entryPath, st: next)
    },
  }
}

function emitAllMods(
  mods: List<LoadedModule>,
  allMods: List<LoadedModule>,
  entryPath: String,
  liveFns: NameSet,
  st: =EmitSt,
): =EmitSt {
  let =st0 = appendCode(st: st, line: "; emitAllMods: empty\n")
  let processors = match emitAvailableProcessors(unused: 0) {
    Err(_) => 1,
    Ok(p) => p,
  }
  let lowerJobsReversed = buildModuleLowerJobs(
    mods: mods,
    allMods: allMods,
    liveFns: liveFns,
    allowSplit: No,
    acc: [],
  )
  let modCount = match list.length(of: lowerJobsReversed) {
    Ok(v) => v,
    Err(_) => 0,
  }
  if (modCount == 0) {
    return st0
  }
  let lowerLanes = if (processors < modCount) { produce processors } else { produce modCount }
  let phase1OutcomesReversed = if (lowerLanes < 2) {
    produce lowerModuleJobsSequential(jobs: lowerJobsReversed, acc: [])
  } else {
    produce match runLowerModuleBatch(
      jobs: lowerJobsReversed,
      operation: lowerModuleJob,
      lanes: lowerLanes,
    ) {
      Ok(items) => items,
      Err(_) => lowerModuleJobsSequential(jobs: lowerJobsReversed, acc: []),
    }
  }
  let phase1Outcomes = list.reverse(of: phase1OutcomesReversed)
  let deferredJobsReversed = collectDeferredLowerDeclJobsReversed(outcomes: phase1Outcomes, acc: [])
  let deferredCount = match list.length(of: deferredJobsReversed) {
    Ok(v) => v,
    Err(_) => 0,
  }
  let loweredDecls = if (deferredCount == 0) {
    produce []
  } else {
    let defLanes = if (processors < deferredCount) { produce processors } else { produce deferredCount }
    let loweredReversed = if (defLanes < 2) {
      produce lowerDeclJobsSequential(jobs: deferredJobsReversed, acc: [])
    } else {
      produce match runLowerDeclBatch(
        jobs: deferredJobsReversed,
        operation: lowerDeclJobItem,
        lanes: defLanes,
      ) {
        Ok(items) => items,
        Err(_) => lowerDeclJobsSequential(jobs: deferredJobsReversed, acc: []),
      }
    }
    produce list.reverse(of: loweredReversed)
  }
  let loweredItems = resolveLoweredOutcomes(
    outcomes: phase1Outcomes,
    loweredDecls: loweredDecls,
    acc: [],
  )
  let PreparedAll(=stPrepared, preparedMods) = prepareLoweredModules(
    items: loweredItems,
    entryPath: entryPath,
    st: st0,
    acc: [],
  )
  let EmitSt(=prepCode, prepMeta) = stPrepared
  let firstStringId = nextDeclStringRange(strs: prepMeta.strs)
  let DeclEmitJobs(jobsReversed, finalStringId) = buildAllDeclEmitJobsReversed(
    prepared: preparedMods,
    entryPath: entryPath,
    sigs: prepMeta.sigs,
    selectedMain: prepMeta.entryMain,
    nextStringId: firstStringId,
    acc: [],
  )
  let declCount = match list.length(of: jobsReversed) {
    Ok(v) => v,
    Err(_) => 0,
  }
  let declLanes = if (processors < declCount) { produce processors } else { produce declCount }
  if (declLanes < 2 || declCount < 8) {
    return emitPreparedModulesSequential(
      prepared: preparedMods,
      entryPath: entryPath,
      st: EmitSt(code: prepCode, meta: prepMeta),
    )
  }
  return match runDeclEmitBatch(
    jobs: jobsReversed,
    operation: emitDeclJob,
    lanes: declLanes,
  ) {
    Err(_) => emitPreparedModulesSequential(
      prepared: preparedMods,
      entryPath: entryPath,
      st: EmitSt(code: prepCode, meta: prepMeta),
    ),
    Ok(outcomesReversed) => {
      let outcomeCount = match list.length(of: outcomesReversed) {
        Ok(value) => value,
        Err(_) => panic("LLVM emission outcome count overflow"),
      }
      if (outcomeCount != declCount) {
        textBuilder.discard(builder: prepCode)
        produce panic("LLVM emission worker returned an incomplete batch")
      } else {
        let =selectedState = EmitSt(code: prepCode, meta: prepMeta)
        produce appendDeclEmitOutcomes(
          outcomes: list.reverse(of: outcomesReversed),
          st: advanceStrTablePast(st: selectedState, floorId: finalStringId),
        )
      }
    },
  }
}

function emitImportedExternCarrierAdapters(
  types: List<ImportedExternType>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match types {
    [] => st,
    [foreignType, ...rest] => {
      let =next = match foreignType.carrier {
        None => st,
        Some(field) => {
          let mangled = prefix + "_" + rsIdent(name: foreignType.name)
          let emitted = "define %UnoVal @" + mangled
            + "(%UnoVal %arg0) {\nentry:\n  ret %UnoVal %arg0\n}\n\n"
          produce registerSig(
            st: appendCode(st: st, line: emitted),
            mangled: mangled,
            params: [field], abi: BorrowedCall)
        },
      }
      produce emitImportedExternCarrierAdapters(types: rest, prefix: prefix, st: next)
    },
  }
}

function buildAliases(imports: List<Import>, fromPath: String): List<Alias> {
  return buildAliasesGo(imports: imports, fromPath: fromPath, acc: [])
}

function buildAliasesGo(
  imports: List<Import>,
  fromPath: String,
  acc: List<Alias>,
): List<Alias> {
  return match imports {
    [] => acc,
    [imp, ...rest] => {
      let path = match imp {
        ImpPlain(path: p, span: _) => p,
        ImpAlias(path: p, name: _, span: _) => p,
        ImpNamed(path: p, items: _, span: _) => p,
      }
      let alias = match imp {
        ImpPlain(path: p, span: _) => moduleAliasFromPath(path: p),
        ImpAlias(path: _, name: n, span: _) => n,
        ImpNamed(path: p, items: _, span: _) => nameRoles.protocolModuleAlias(importPath: p),
      }
      if (util.startsWith(s: path, prefix: "file:") == Yes) {
        let resolved = resolveFileImport(fromPath: fromPath, importPath: path)
        let pref = manglePath(path: resolved)
        let withModule = moduleNamespaces(imp: imp, sourceAlias: alias, prefix: pref, acc: acc)
        let withNamed = match imp {
          ImpNamed(path: _, items: items, span: _) => addNamedAliases(
            items: items,
            prefix: pref,
            acc: withModule,
          ),
          _ => withModule,
        }
        produce buildAliasesGo(
          imports: rest,
          fromPath: fromPath,
          acc: withNamed,
        )
      } else if (util.startsWith(s: path, prefix: "uno:") == Yes) {
        let name = string.slice(of: path, from: 4, to: string.length(of: path))
        let runtimeFile = modules.libraryPath(
          relative: "runtime/std/uno/" + name + ".mjs",
        )
        let pref = if (name == "set" || name == "record") {
          produce manglePath(path: modules.libraryPath(relative: "std/uno/" + name + ".uno"))
        } else {
          produce match hostFs.presence(file: runtimeFile) {
          Ok(Present) => "uno_" + name,
          Ok(Missing) => manglePath(path: modules.libraryPath(
            relative: "std/uno/" + name + ".uno",
          )),
          Err(error) => {
            io.eprint(message: "error: cannot inspect " + runtimeFile + ": " + error.message)
            produce manglePath(path: modules.libraryPath(
              relative: "std/uno/" + name + ".uno",
            ))
          },
          }
        }
        let withModule = moduleNamespaces(imp: imp, sourceAlias: alias, prefix: pref, acc: acc)
        let withNamed = match imp {
          ImpNamed(path: _, items: items, span: _) => addNamedAliases(
            items: items,
            prefix: pref,
            acc: withModule,
          ),
          _ => withModule,
        }
        produce buildAliasesGo(
          imports: rest,
          fromPath: fromPath,
          acc: withNamed,
        )
      } else if (util.startsWith(s: path, prefix: "posix:") == Yes) {
        let name = string.slice(of: path, from: 6, to: string.length(of: path))
        let pref = manglePath(path: modules.libraryPath(
          relative: "std/posix/" + name + ".uno",
        ))
        let withModule = moduleNamespaces(imp: imp, sourceAlias: alias, prefix: pref, acc: acc)
        let withNamed = match imp {
          ImpNamed(path: _, items: items, span: _) => addNamedAliases(
            items: items,
            prefix: pref,
            acc: withModule,
          ),
          _ => withModule,
        }
        produce buildAliasesGo(
          imports: rest,
          fromPath: fromPath,
          acc: withNamed,
        )
      } else {
        produce buildAliasesGo(imports: rest, fromPath: fromPath, acc: acc)
      }
    },
  }
}

/// Named imports resolve directly to their declaring module. A type and a
/// constructor of the same name are separate entries.
function addNamedAliases(
  items: List<ImportItem>,
  prefix: String,
  acc: List<Alias>,
): List<Alias> {
  return match items {
    [] => acc,
    [ImportItem(name: name, isType: isType, linear: _), ...rest] => addNamedAliases(
      items: rest,
      prefix: prefix,
      acc: list.append(item: Alias(name: isType ? typeAliasName(name: name) : name, prefix: prefix), onto: acc),
    ),
  }
}

function moduleAliasFromPath(path: String): String {
  let n = string.length(of: path)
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

function lookupAlias(aliases: List<Alias>, name: String): Option<String> {
  return match aliases {
    [] => None,
    [a, ...rest] => if (a.name == name) {
      produce Some(a.prefix)
    } else {
      produce lookupAlias(aliases: rest, name: name)
    },
  }
}

function emitTypeHelpers(decls: List<Decl>, prefix: String, aliases: List<Alias>, st: =EmitSt): =EmitSt {
  return match decls {
    [] => st,
    [d, ...rest] => emitTypeHelpers(
      decls: rest,
      prefix: prefix,
      aliases: aliases,
      st: emitTypeHelper(d: d, prefix: prefix, aliases: aliases, st: st),
    ),
  }
}

function emitTypeHelper(d: Decl, prefix: String, aliases: List<Alias>, st: =EmitSt): =EmitSt {
  return match d {
    DTypeEquation(name: _, linear: _, generics: _, rhs: _, exported: _, span: _) => st,
    DTypeSubset(name: _, linear: _, generics: _, constructors: _, parent: _, exported: _, span: _) => st,
    DType(name: name, linear: _, generics: generics, ctors: ctors, exported: _, span: _) => {
      let key = nominalKey(prefix: prefix, name: name)
      let scope = withTypeParameters(generics: generics, aliases: aliases)
      let layouts = list.map(over: ctors, transform: (item: Ctor) => constructorLayout(c: item, prefix: prefix, aliases: scope))
      let =registered = if (builtFromFieldNames(layouts: layouts) == Yes) { produce st } else { produce registerNominal(st: st, nominal: NamedValue(name: key, value: layouts)) }
      produce emitCtors(ctors: ctors, layouts: layouts, result: DeclaredNominal(key: key), prefix: prefix, st: registered)
    },
    _ => st,
  }
}

/// Dictionary literals build these from runtime field names, so their field
/// positions are not a property of the declaration.
function builtFromFieldNames(layouts: List<ConstructorLayout>): Pred {
  return match layouts {
    [layout] => if (layout.name == "Dict" || layout.name == "Entry") { produce Yes } else { produce No },
    _ => No,
  }
}

function constructorLayout(c: Ctor, prefix: String, aliases: List<Alias>): ConstructorLayout {
  return match c {
    CtorNullary(name: name) => ConstructorLayout(name: name, fields: []),
    CtorPayload(name: name, ty: ty) => ConstructorLayout(
      name: name, fields: [TypedSlot(name: "value", ty: declaredType(ty: ty, prefix: prefix, aliases: aliases))],
    ),
    CtorShape(name: name, fields: fields) => ConstructorLayout(name: name, fields: list.map(
      over: fields,
      transform: (item: CtorField) => TypedSlot(name: item.name, ty: declaredType(ty: item.ty, prefix: prefix, aliases: aliases)),
    )),
  }
}

function registerNominal(st: =EmitSt, nominal: NamedValue<List<ConstructorLayout>>): =EmitSt {
  let EmitSt(=code, meta) = st
  return setSigs(sigs: sigTableInsertNominal(sigs: meta.sigs, nominal: nominal), st: EmitSt(code: code, meta: meta))
}

/// `layouts` pairs with `ctors`.
function emitCtors(ctors: List<Ctor>, layouts: List<ConstructorLayout>, result: DeclaredType, prefix: String, st: =EmitSt): =EmitSt {
  return match ctors {
    [] => st,
    [c, ...rest] => match layouts {
      [] => panic("native constructor lost its layout"),
      [layout, ...later] => emitCtors(
        ctors: rest,
        layouts: later,
        result: result,
        prefix: prefix,
        st: emitCtor(c: c, fields: layout.fields, result: result, prefix: prefix, st: st),
      ),
    },
  }
}

function emitCtor(c: Ctor, fields: List<TypedSlot>, result: DeclaredType, prefix: String, st: =EmitSt): =EmitSt {
  return match c {
    CtorNullary(name: name) => {
      let =st1 = internStr(st: st, s: name)
      let EmitSt(=st1aCode, st1aMeta) = st1
      let =st1a = EmitSt(code: st1aCode, meta: st1aMeta)
      let strs = st1aMeta.strs
      let schema = emitArcSchemaGlobal(
        prefix: prefix,
        name: name,
        semanticTag: 9,
        fields: [],
        strs: strs,
      )
      let immortal = "@.uno.adt0." + prefix + "_" + name
        + " = private constant %UnoArcNamed { %UnoObjectHeader { i64 -1, i64 4, i64 0 }, ptr @.uno.schema."
        + prefix + "_" + name + ", i64 0 }\n"
      let get = "define %UnoVal @" + prefix + "_" + name + "_get() {\n"
        + "entry:\n"
        + "  %payload = ptrtoint ptr @.uno.adt0." + prefix + "_" + name + " to i64\n"
        + "  %tagged = insertvalue %UnoVal zeroinitializer, i64 13, 0\n"
        + "  %r = insertvalue %UnoVal %tagged, i64 %payload, 1\n"
        + "  ret %UnoVal %r\n}\n\n"
      let fn = "define %UnoVal @" + prefix + "_" + name + "() {\n"
        + "entry:\n"
        + "  %r = call %UnoVal @" + prefix + "_" + name + "_get()\n"
        + "  ret %UnoVal %r\n}\n\n"
      produce appendCode(st: st1a, line: schema + immortal + get + fn)
    },
    CtorPayload(name: name, ty: _) => {
      let =st1 = internStr(st: internStr(st: st, s: name), s: "value")
      let EmitSt(=st1aCode, st1aMeta) = st1
      let =st1a = registerBinding(
        st: EmitSt(code: st1aCode, meta: st1aMeta),
        binding: FnSig(mangled: prefix + "_" + name, params: fields, abi: OwningConstructorCall, result: result),
      )
      let schema = emitArcSchemaGlobal(
        prefix: prefix,
        name: name,
        semanticTag: 9,
        fields: ["value"],
        strs: st1aMeta.strs,
      )
      produce appendCode(st: st1a, line: schema + constructorDefinitions(mangled: prefix + "_" + name, arity: 1))
    },
    CtorShape(name: name, fields: _) => {
      let =st1 = internStr(st: st, s: name)
      let names = slotNames(slots: fields)
      let n = match list.length(of: names) {
        Ok(v) => v,
        Err(_) => 0,
      }
      let =st2 = internFieldNames(names: names, st: st1)
      // Register field labels under module-prefixed and bare names so labeled
      // ctor calls reorder even across modules (unprefixed global alias).
      let =st2a = registerBinding(
        st: st2, binding: FnSig(mangled: prefix + "_" + name, params: fields, abi: OwningConstructorCall, result: result),
      )
      let =st2b = registerSig(st: st2a, mangled: name, params: names, abi: BorrowedCall)
      let EmitSt(=st2cCode, st2cMeta) = st2b
      let =st2c = EmitSt(code: st2cCode, meta: st2cMeta)
      let strs = st2cMeta.strs
      let schema = emitArcSchemaGlobal(
        prefix: prefix,
        name: name,
        semanticTag: 9,
        fields: names,
        strs: strs,
      )
      produce appendCode(st: st2c, line: schema + constructorDefinitions(mangled: prefix + "_" + name, arity: n))
    },
  }
}

/// The three entries of a constructor with fields. C callers and function
/// references borrow; direct calls move their arguments into the new value, and
/// may hand over a dead block (or null) for it to occupy.
function constructorDefinitions(mangled: String, arity: Int): String {
  let count = util.intToString(n: arity)
  let params = shapeParams(n: arity, i: 0, acc: "")
  let owning = owningFunctionName(mangled: mangled)
  let entry = "entry:\n  %vals = alloca [" + count + " x %UnoVal], align 8\n" + shapeStores(n: arity, i: 0, acc: "")
  let allocation = "ptr @.uno.schema." + mangled + ", ptr %vals, i64 " + count + ")\n  ret %UnoVal %r\n}\n\n"
  return "define %UnoVal @" + mangled + "(" + params + ") {\n" + entry
    + "  %r = call %UnoVal @uno_arc_named_allocate(" + allocation
    + "define hidden tailcc %UnoVal @" + owning + "(" + params + ") {\n" + entry
    + "  %r = call %UnoVal @uno_arc_named_allocate_owned(" + allocation
    + "define hidden tailcc %UnoVal @" + rebuildingConstructorName(mangled: mangled) + "(ptr %reuse, " + params + ") {\n" + entry
    + "  %r = call %UnoVal @uno_arc_named_allocate_owned_reuse(ptr %reuse, " + allocation
}

function rebuildingConstructorName(mangled: String): String {
  return "own.reuse." + mangled
}

function emitArcSchemaGlobal(
  prefix: String,
  name: String,
  semanticTag: Int,
  fields: List<String>,
  strs: StrTable,
): String {
  let count = match list.length(of: fields) {
    Ok(value) => value,
    Err(_) => 0,
  }
  let symbol = "@.uno.schema." + prefix + "_" + name
  let fieldSymbol = symbol + ".fields"
  let nameId = strId(strs: strs, s: name)
  let fieldValues = emitArcSchemaFieldValues(fields: fields, strs: strs, acc: "")
  let fieldArray = fieldSymbol + " = private constant [" + util.intToString(n: count)
    + " x %UnoArcField] " + if (count == 0) {
      produce "zeroinitializer\n"
    } else {
      produce "[" + fieldValues + "]\n"
    }
  return fieldArray + symbol + " = private constant %UnoArcSchema { ptr @.str."
    + util.intToString(n: nameId) + ", i64 " + util.intToString(n: semanticTag)
    + ", i64 " + util.intToString(n: count)
    + ", ptr " + fieldSymbol + " }\n"
}

function emitArcSchemaFieldValues(
  fields: List<String>,
  strs: StrTable,
  acc: String,
): String {
  return match fields {
    [] => acc,
    [field, ...rest] => {
      let piece = llvmArcField(id: strId(strs: strs, s: field), name: field)
      produce emitArcSchemaFieldValues(
        fields: rest,
        strs: strs,
        acc: if (acc == "") { produce piece } else { produce acc + ", " + piece },
      )
    },
  }
}

function llvmArcField(id: Int, name: String): String {
  return "%UnoArcField { ptr @.str." + util.intToString(n: id)
    + ", i64 " + util.intToString(n: string.utf8ByteLength(of: name)) + " }"
}

function slotNames(slots: List<TypedSlot>): List<String> {
  return list.map(over: slots, transform: (item: TypedSlot) => item.name)
}

function internFieldNames(names: List<String>, st: =EmitSt): =EmitSt {
  return match names {
    [] => st,
    [n, ...rest] => internFieldNames(names: rest, st: internStr(st: st, s: n)),
  }
}

function shapeParams(n: Int, i: Int, acc: String): String {
  if (!(i < n)) {
    return acc
  } else {
    let piece = "%UnoVal %a" + util.intToString(n: i)
    let next = if (acc == "") {
      produce piece
    } else {
      produce acc + ", " + piece
    }
    return shapeParams(
      n: n,
      i: match i + 1 {
        Ok(v) => v,
        Err(_) => i,
      },
      acc: next,
    )
  }
}

function shapeStores(n: Int, i: Int, acc: String): String {
  if (!(i < n)) {
    return acc
  }
  let index = util.intToString(n: i)
  return shapeStores(
    n: n,
    i: match i + 1 { Ok(next) => next, Err(_) => panic("native constructor field index overflow") },
    acc: acc + "  %vp" + index + " = getelementptr [" + util.intToString(n: n) + " x %UnoVal], ptr %vals, i64 0, i64 " + index + "\n"
      + "  store %UnoVal %a" + index + ", ptr %vp" + index + ", align 8\n",
  )
}

function emitDecls(
  decls: List<Decl>,
  prefix: String,
  aliases: List<Alias>,
  entryPath: String,
  modPath: String,
  overridden: List<String>,
  st: =EmitSt,
): =EmitSt {
  return match list.last(of: decls) {
    None => st,
    Some(d) => {
      let rev = list.reverse(of: decls)
      let rest = match list.tail(of: rev) {
        None => [],
        Some(xs) => list.reverse(of: xs),
      }
      let =st0 = emitDecls(
        decls: rest,
        prefix: prefix,
        aliases: aliases,
        entryPath: entryPath,
        modPath: modPath,
        overridden: overridden,
        st: st,
      )
      produce emitDecl(
        d: d,
        prefix: prefix,
        aliases: aliases,
        entryPath: entryPath,
        modPath: modPath,
        overridden: overridden,
        st: st0,
      )
    },
  }
}

/// Each declaration receives a private builder, temporary namespace, lexical
/// state, lambda buffer, and string-ID range. The only shared inputs are
/// immutable AST/signature/alias lists. Ordered outcomes reconstruct exactly
/// one deterministic module stream after all pthreads have joined.
function emitDeclsAdaptive(
  decls: List<Decl>,
  prefix: String,
  aliases: List<Alias>,
  entryPath: String,
  modPath: String,
  overridden: List<String>,
  st: =EmitSt,
): =EmitSt {
  let count = match list.length(of: decls) {
    Ok(value) => value,
    Err(_) => panic("LLVM declaration emission count overflow"),
  }
  let =selected = selectModuleMainBeforeEmission(
    decls: decls,
    prefix: prefix,
    entryPath: entryPath,
    modPath: modPath,
    st: st,
  )
  if (count < 8) {
    return emitDecls(
      decls: decls,
      prefix: prefix,
      aliases: aliases,
      entryPath: entryPath,
      modPath: modPath,
      overridden: overridden,
      st: selected,
    )
  }
  return match emitAvailableProcessors(unused: 0) {
    Err(_) => emitDecls(
      decls: decls,
      prefix: prefix,
      aliases: aliases,
      entryPath: entryPath,
      modPath: modPath,
      overridden: overridden,
      st: selected,
    ),
    Ok(processors) => {
      let lanes = if (processors < count) { produce processors } else { produce count }
      if (lanes < 2) {
        produce emitDecls(
          decls: decls,
          prefix: prefix,
          aliases: aliases,
          entryPath: entryPath,
          modPath: modPath,
          overridden: overridden,
          st: selected,
        )
      } else {
        let EmitSt(=selectedCode, selectedMeta) = selected
        let firstStringId = nextDeclStringRange(strs: selectedMeta.strs)
        let DeclEmitJobs(jobs, finalStringId) = buildDeclEmitJobs(
          decls: decls,
          prefix: prefix,
          aliases: aliases,
          entryPath: entryPath,
          modPath: modPath,
          overridden: overridden,
          sigs: selectedMeta.sigs,
          selectedMain: selectedMeta.entryMain,
          nextStringId: firstStringId,
        )
        produce match runDeclEmitBatch(
          jobs: jobs,
          operation: emitDeclJob,
          lanes: lanes,
        ) {
          Err(_) => emitDecls(
            decls: decls,
            prefix: prefix,
            aliases: aliases,
            entryPath: entryPath,
            modPath: modPath,
            overridden: overridden,
            st: EmitSt(code: selectedCode, meta: selectedMeta),
          ),
          Ok(outcomes) => {
            let outcomeCount = match list.length(of: outcomes) {
              Ok(value) => value,
              Err(_) => panic("LLVM emission outcome count overflow"),
            }
            if (outcomeCount != count) {
              textBuilder.discard(builder: selectedCode)
              produce panic("LLVM emission worker returned an incomplete batch")
            } else {
              let =selectedState = EmitSt(code: selectedCode, meta: selectedMeta)
              produce appendDeclEmitOutcomes(
                outcomes: outcomes,
                st: advanceStrTablePast(st: selectedState, floorId: finalStringId),
              )
            }
          },
        }
      }
    },
  }
}

function selectModuleMainBeforeEmission(
  decls: List<Decl>,
  prefix: String,
  entryPath: String,
  modPath: String,
  st: =EmitSt,
): =EmitSt {
  if (moduleDeclaresMain(decls: decls) == No) {
    return st
  }
  let EmitSt(=code, meta) = st
  let current = meta.entryMain
  let =viewed = EmitSt(code: code, meta: meta)
  if (modPath == entryPath || current == "") {
    return selectEntryMain(st: viewed, mangled: prefix + "_uno_main")
  }
  return viewed
}

function moduleDeclaresMain(decls: List<Decl>): Pred {
  return match decls {
    [] => No,
    [decl, ...rest] => match decl {
      DFunction(name: "main", generics: _, params: _, ret: _, body: _, exported: _, isAsync: _, span: _) => Yes,
      _ => moduleDeclaresMain(decls: rest),
    },
  }
}

function nextDeclStringRange(strs: StrTable): Int {
  let base = if (strs.maxId > strs.nextId) { produce strs.maxId } else { produce strs.nextId }
  return match base + 1000000 {
    Ok(value) => value,
    Err(_) => panic("LLVM declaration string range overflow"),
  }
}

function advanceStrTablePast(st: =EmitSt, floorId: Int): =EmitSt {
  let EmitSt(=code, meta) = st
  let strs = meta.strs
  let nextId = if (floorId > strs.nextId) { produce floorId } else { produce strs.nextId }
  let maxId = if (floorId > strs.maxId) { produce floorId } else { produce strs.maxId }
  return packState(
    code: code,
    tmp: meta.tmp,
    strs: StrTable(
      q0: strs.q0, q1: strs.q1, q2: strs.q2, q3: strs.q3,
      nextId: nextId, limit: strs.limit, rangeBase: strs.rangeBase,
      maxId: maxId, merged: strs.merged,
    ),
    entryMain: meta.entryMain,
    hasMain: meta.hasMain,
    locals: meta.locals,
    entryAt: meta.entryAt,
    entryAllocas: meta.entryAllocas,
    fnDone: meta.fnDone,
    sigs: meta.sigs,
    pendingFns: meta.pendingFns,
    slotScalars: meta.slotScalars,
  )
}

function buildDeclEmitJobs(
  decls: List<Decl>,
  prefix: String,
  aliases: List<Alias>,
  entryPath: String,
  modPath: String,
  overridden: List<String>,
  sigs: SigTable,
  selectedMain: String,
  nextStringId: Int,
): DeclEmitJobs {
  return match decls {
    [] => DeclEmitJobs(jobs: [], nextStringId: nextStringId),
    [decl, ...rest] => {
      let stringTo = match nextStringId + 1000000 {
        Ok(value) => value,
        Err(_) => panic("LLVM declaration string range overflow"),
      }
      let DeclEmitJobs(restJobs, finalStringId) = buildDeclEmitJobs(
        decls: rest,
        prefix: prefix,
        aliases: aliases,
        entryPath: entryPath,
        modPath: modPath,
        overridden: overridden,
        sigs: sigs,
        selectedMain: selectedMain,
        nextStringId: stringTo,
      )
      produce DeclEmitJobs(
        jobs: list.prepend(
          item: DeclEmitJob(
            decl: decl,
            prefix: prefix,
            aliases: aliases,
            entryPath: entryPath,
            modPath: modPath,
            overridden: overridden,
            sigs: sigs,
            selectedMain: selectedMain,
            stringFrom: nextStringId,
            stringTo: stringTo,
          ),
          onto: restJobs,
        ),
        nextStringId: finalStringId,
      )
    },
  }
}

function emitDeclJob(job: DeclEmitJob): DeclEmitOutcome {
  let DeclEmitJob(
    decl, prefix, aliases, entryPath, modPath, overridden, sigs,
    selectedMain, stringFrom, stringTo,
  ) = job
  if (!(stringFrom < stringTo)) {
    return panic("invalid LLVM declaration string range")
  }
  let =initial = packState(
    code: textBuilder.create(
      maximumBytes: 9007199254740990,
      firstAllocationBytes: 4096,
    ),
    tmp: 0,
    strs: rangeStrTable(from: stringFrom, limit: stringTo),
    entryMain: selectedMain,
    hasMain: if (selectedMain == "") { produce No } else { produce Yes },
    locals: [],
    entryAt: -1,
    entryAllocas: "",
    fnDone: No,
    sigs: sigs,
    pendingFns: "",
    slotScalars: [],
  )
  let =emitted = emitDecl(
    d: decl,
    prefix: prefix,
    aliases: aliases,
    entryPath: entryPath,
    modPath: modPath,
    overridden: overridden,
    st: initial,
  )
  let EmitSt(=code, meta) = emitted
  return DeclEmitted(
    code: textBuilder.finish(builder: code),
    strings: declJobStrings(strs: meta.strs),
    pendingFunctions: meta.pendingFns,
  )
}

function collectQuadStrings(q: StrQuad, acc: List<InternedStr>): List<InternedStr> {
  let a1 = prependInternedStrings(values: q.b0, onto: acc)
  let a2 = prependInternedStrings(values: q.b1, onto: a1)
  let a3 = prependInternedStrings(values: q.b2, onto: a2)
  return prependInternedStrings(values: q.b3, onto: a3)
}

function declJobStrings(strs: StrTable): List<InternedStr> {
  let a1 = collectQuadStrings(q: strs.q0, acc: [])
  let a2 = collectQuadStrings(q: strs.q1, acc: a1)
  let a3 = collectQuadStrings(q: strs.q2, acc: a2)
  return collectQuadStrings(q: strs.q3, acc: a3)
}

function appendDeclEmitOutcomes(
  outcomes: List<DeclEmitOutcome>,
  st: =EmitSt,
): =EmitSt {
  let EmitSt(=code, meta) = st
  let =p0 = textBuilder.create(
    maximumBytes: 9007199254740990,
    firstAllocationBytes: 4096,
  )
  let =p1 = if (meta.pendingFns == "") {
    produce p0
  } else {
    produce appendBuilder(builder: p0, text: meta.pendingFns)
  }
  return appendDeclEmitOutcomesGo(
    outcomes: outcomes,
    code: code,
    pendingBuilder: p1,
    meta: meta,
    merged: meta.strs.merged,
  )
}

function appendDeclEmitOutcomesGo(
  outcomes: List<DeclEmitOutcome>,
  code: =Builder,
  pendingBuilder: =Builder,
  meta: EmitMeta,
  merged: List<List<InternedStr>>,
): =EmitSt {
  return match outcomes {
    [] => {
      let strs = meta.strs
      let nextStrs = StrTable(
        q0: strs.q0, q1: strs.q1, q2: strs.q2, q3: strs.q3,
        nextId: strs.nextId, limit: strs.limit, rangeBase: strs.rangeBase,
        maxId: strs.maxId, merged: merged,
      )
      produce packState(
        code: code,
        tmp: meta.tmp,
        strs: nextStrs,
        entryMain: meta.entryMain,
        hasMain: meta.hasMain,
        locals: meta.locals,
        entryAt: meta.entryAt,
        entryAllocas: meta.entryAllocas,
        fnDone: meta.fnDone,
        sigs: meta.sigs,
        pendingFns: textBuilder.finish(builder: pendingBuilder),
        slotScalars: meta.slotScalars,
      )
    },
    [DeclEmitted(code: emitted, strings: strings, pendingFunctions: pending), ...rest] => {
      let nextMerged = match strings {
        [] => merged,
        _ => list.prepend(item: strings, onto: merged),
      }
      let =nextCode = appendBuilder(builder: code, text: emitted)
      let =nextPending = if (pending == "") {
        produce pendingBuilder
      } else {
        produce appendBuilder(builder: pendingBuilder, text: pending)
      }
      produce appendDeclEmitOutcomesGo(
        outcomes: rest,
        code: nextCode,
        pendingBuilder: nextPending,
        meta: meta,
        merged: nextMerged,
      )
    },
  }
}

function prependInternedStrings(
  values: List<InternedStr>,
  onto: List<InternedStr>,
): List<InternedStr> {
  return match values {
    [] => onto,
    [value, ...rest] => list.prepend(
      item: value,
      onto: prependInternedStrings(values: rest, onto: onto),
    ),
  }
}

function emitDecl(
  d: Decl,
  prefix: String,
  aliases: List<Alias>,
  entryPath: String,
  modPath: String,
  overridden: List<String>,
  st: =EmitSt,
): =EmitSt {
  return match d {
    DFunction(name: name, generics: generics, params: params, ret: _, body: body, exported: _, isAsync: _, span: _) => if (
      nameInList(name: name, xs: overridden) == Yes
    ) {
      produce st
    } else {
      let mangled = if (name == "main") {
        produce prefix + "_uno_main"
      } else {
        produce prefix + "_" + rsIdent(name: name)
      }
      let EmitSt(=viewedCode, viewedMeta) = st
      let =viewed = EmitSt(code: viewedCode, meta: viewedMeta)
      let entryMain = viewedMeta.entryMain
      let =st1 = if (name == "main" && modPath == entryPath) {
        produce selectEntryMain(st: viewed, mangled: mangled)
      } else if (name == "main" && entryMain == "") {
        produce selectEntryMain(st: viewed, mangled: mangled)
      } else {
        produce viewed
      }
      // FnSig already registered in registerFnSigs (pre-pass).
      let scope = withTypeParameters(generics: generics, aliases: aliases)
      let entry = match nativeCallTransfer(signature: lookupSignature(sigs: viewedMeta.sigs, mangled: mangled)) {
        OwnedInvocation(entry) => entry,
        _ => panic("native function has no source signature: " + mangled),
      }
      let registers = parameterRegisters(params: params, index: 0, reversed: [])
      let wrapper = borrowedFunctionWrapper(
        mangled: mangled, entry: entry, parameters: emitParamList(params: params, i: 0, acc: ""), registers: registers,
      )
      let header = "define " + wrapper + "define hidden tailcc " + wordIr(word: entry.result) + " @" + entry.symbol
        + "(" + wordArguments(words: entry.parameters, operands: registers) + ") {\nentry:\n"
        + llvmUnitBinding(name: "%zero_val")
      // entryAt = position after header so pending allocas splice in before body.
      let =stEntry = beginFunction(st: st1, header: header)
      let =st2 = emitParamBindsSt(
        params: params, words: entry.parameters, prefix: prefix, aliases: scope, i: 0,
        st: setLocalsWithoutRelease(st: stEntry, locals: functionLocals(body: body, result: entry.result)),
      )
      let LlvmER(=bodySt, bodyVal) = emitBlock(items: body, prefix: prefix, aliases: scope, st: st2, position: ReturnPosition)
      let EmitSt(=bodySt1Code, bodySt1Meta) = bodySt
      let =bodySt1 = EmitSt(code: bodySt1Code, meta: bodySt1Meta)
      let bodyLocals = bodySt1Meta.locals
      let bodyDone = bodySt1Meta.fnDone
      let =closed = if (bodyDone == Yes) {
        // Early `return` already emitted `ret`.
        produce appendCode(st: bodySt1, line: "}\n\n")
      } else {
        let =released = releaseLocalsTo(current: bodyLocals, keepCount: 0, st: bodySt1)
        produce appendCode(st: emitReturn(value: bodyVal, st: released), line: "}\n\n")
      }
      produce flushEntryAllocas(st: closed)
    },
    DLet(name: name, linear: _, ty: _, value: value, exported: _, span: _) => {
      let id = rsIdent(name: name)
      let cell = prefix + "_value_" + id
      let ready = prefix + "_ready_" + id
      let context = "module value read before initialization: " + modPath + "::" + name
      let =interned = internStr(st: st, s: context)
      let EmitSt(=internedCode, internedMeta) = interned
      let contextId = strId(strs: internedMeta.strs, s: context)
      let =input = EmitSt(code: internedCode, meta: internedMeta)
      let header = "@" + cell + " = private global %UnoVal zeroinitializer, align 8\n"
        + "@" + ready + " = private global i8 0, align 1\n"
        + "define %UnoVal @" + prefix + "_get_" + id + "() {\nentry:\n"
        + "  %ready = load atomic i8, ptr @" + ready + " acquire, align 1\n"
        + "  %initialized = icmp eq i8 %ready, 1\n"
        + "  br i1 %initialized, label %value, label %unready\nvalue:\n"
        + "  %result = load %UnoVal, ptr @" + cell + ", align 8\n"
        + "  call void @uno_arc_retain_fast(%UnoVal %result)\n"
        + "  ret %UnoVal %result\nunready:\n"
        + "  call void @uno_panic(ptr @.str." + util.intToString(n: contextId) + ")\n"
        + "  unreachable\n}\n\n"
        + "define void @" + prefix + "_init_" + id + "() {\nentry:\n"
        + llvmUnitBinding(name: "%zero_val")
      let =st1 = setLocalsWithoutRelease(st: beginFunction(st: input, header: header), locals: functionLocals(body: [value], result: TaggedWord))
      let LlvmER(=valueSt, valueName) = emitExpr(e: value, prefix: prefix, aliases: aliases, st: st1, position: ValuePosition)
      let EmitSt(=valueCode, valueMeta) = valueSt
      let =evaluated = EmitSt(code: valueCode, meta: valueMeta)
      let =closed = if (valueMeta.fnDone == Yes) {
        produce appendCode(st: evaluated, line: "}\n\n")
      } else {
        let =released = releaseLocalsTo(current: valueMeta.locals, keepCount: 0, st: evaluated)
        produce appendCode(st: released, line: "  store %UnoVal " + valueName + ", ptr @" + cell + ", align 8\n"
          + "  store atomic i8 1, ptr @" + ready + " release, align 1\n"
          + "  ret void\n}\n\n")
      }
      produce flushEntryAllocas(st: closed)
    },
    DTypeEquation(name: _, linear: _, generics: _, rhs: _, exported: _, span: _) => st,
    DTypeSubset(name: _, linear: _, generics: _, constructors: _, parent: _, exported: _, span: _) => st,
    DType(name: _, linear: _, generics: _, ctors: _, exported: _, span: _) => st,
    DExtern(path: path, fns: fns, span: _) => emitExternAdapters(
      path: path,
      fns: fns,
      prefix: prefix,
      st: st,
    ),
    DExternTarget(path: path, target: target, body: body, span: _) => match target {
      ExternWeb => st,
      ExternPosix => match body {
        ExternImplementations(implementations) => emitPosixImplementationAdapters(
          path: path,
          implementations: implementations,
          prefix: prefix,
          st: st,
        ),
        ExternDeclarations(
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ) =>
          emitPosixDeclarationAdapters(
            types: types,
            functionTypes: functionTypes,
            constants: constants,
            callbacks: callbacks,
            functions: functions,
            prefix: prefix,
            st: st,
          ),
      },
    },
    DTest(name: _, body: _, span: _) => st,
    DLaw(name: _, params: _, claim: _, exported: _, span: _) => st,
    DProof(target: _, params: _, body: _, span: _) => st,
  }
}

function paramNames(params: List<Param>, acc: List<String>): List<String> {
  return match params {
    [] => acc,
    [p, ...rest] => paramNames(
      params: rest,
      acc: list.append(item: p.name, onto: acc),
    ),
  }
}

/// Emit module-local adapters for the trusted POSIX ABI. Calls inside the
/// source-backed POSIX module then resolve like ordinary local functions;
/// they are never selected merely because a user function happens to be named
/// `print`, `write`, or `run`.
function emitExternAdapters(
  path: String,
  fns: List<ExternFn>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match fns {
    [] => st,
    [f, ...rest] => {
      let symbol = posixExternSymbol(path: path, foreign: f.foreign)
      let =next = if (path == "rt:uno/fixed_int") {
        let local = match f.rename {
          Some(name) => name,
          None => f.foreign,
        }
        let mangled = prefix + "_" + rsIdent(name: local)
        let params = emitParamList(params: f.params, i: 0, acc: "")
        let body = if (f.foreign == "widen" || f.foreign == "narrow") {
          produce "define %UnoVal @" + mangled + "(" + params + ") {\n"
            + "entry:\n"
            + "  ret %UnoVal %arg0\n"
            + "}\n\n"
        } else {
          produce ""
        }
        produce if (body == "") { produce st } else { produce appendCode(st: st, line: body) }
      } else if (symbol == "") {
        // JavaScript/file externs belong to their platform emitter. POSIX
        // runtime externs must be registered explicitly in posixExternSymbol.
        produce st
      } else {
        let local = match f.rename {
          Some(name) => name,
          None => f.foreign,
        }
        let mangled = prefix + "_" + rsIdent(name: local)
        let params = emitParamList(params: f.params, i: 0, acc: "")
        let args = emitExternArgRefs(params: f.params, i: 0, acc: "")
        let body = "define %UnoVal @" + mangled + "(" + params + ") {\n"
          + "entry:\n"
          + "  %r = call %UnoVal @" + symbol + "(" + args + ")\n"
          + "  ret %UnoVal %r\n"
          + "}\n\n"
        let owning = match owningRuntimeSymbol(symbol: symbol) {
          None => "",
          Some(target) => "define hidden tailcc %UnoVal @" + owningFunctionName(mangled: mangled) + "(" + params + ") {\n"
            + "entry:\n"
            + "  %r = call %UnoVal @" + target + "(" + args + ")\n"
            + "  ret %UnoVal %r\n"
            + "}\n\n",
        }
        produce appendCode(st: st, line: body + owning)
      }
      produce emitExternAdapters(path: path, fns: rest, prefix: prefix, st: next)
    },
  }
}

/// The variant of a runtime function that takes over its arguments' owners.
function owningRuntimeSymbol(symbol: String): Option<String> {
  return match symbol {
    "uno_list_prepend" => Some("uno_arc_list_prepend_owned"),
    "uno_list_append" => Some("uno_arc_list_append_owned"),
    _ => None,
  }
}

function posixImplementationNames(decls: List<Decl>, acc: List<String>): List<String> {
  return match decls {
    [] => acc,
    [decl, ...rest] => posixImplementationNames(
      decls: rest,
      acc: match decl {
        DExternTarget(
          path: _,
          target: ExternPosix,
          body: ExternImplementations(implementations),
          span: _,
        ) => appendImplementationNames(implementations: implementations, acc: acc),
        _ => acc,
      },
    ),
  }
}

function appendImplementationNames(
  implementations: List<ExternImpl>,
  acc: List<String>,
): List<String> {
  return match implementations {
    [] => acc,
    [implementation, ...rest] => appendImplementationNames(
      implementations: rest,
      acc: list.append(item: implementation.local, onto: acc),
    ),
  }
}

/// `extern "rt:..." for posix implements` selects compiler runtime kernels
/// instead of a C header; see posixExternSymbol.
function isRuntimeImplementationPath(path: String): Pred {
  return util.startsWith(s: path, prefix: "rt:")
}

function posixHostAdapterSymbol(prefix: String, local: String): String {
  return prefix + "_host_" + rsIdent(name: local)
}

function emitPosixDeclarationAdapters(
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  constants: List<ExternConstant>,
  callbacks: List<ExternCallback>,
  functions: List<ExternCFunction>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return emitPosixStorageAdapters(
    types: types,
    prefix: prefix,
    st: emitPosixFunctionTypeAdapters(
      functionTypes: functionTypes,
      prefix: prefix,
      st: emitPosixDirectFunctionAdapters(
        functions: functions,
        prefix: prefix,
        st: emitPosixCallbackAdapters(
          callbacks: callbacks,
          prefix: prefix,
          st: emitPosixConstantAdapters(
            constants: constants,
            prefix: prefix,
            st: emitPosixCarrierAdapters(types: types, prefix: prefix, st: st),
          ),
        ),
      ),
    ),
  )
}

function emitPosixFunctionTypeAdapters(
  functionTypes: List<ExternFunctionType>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match functionTypes {
    [] => st,
    [functionType, ...rest] => emitPosixFunctionTypeAdapters(
      functionTypes: rest,
      prefix: prefix,
      st: emitPosixFunctionOperationAdapters(
        operations: functionType.operations,
        prefix: prefix,
        st: st,
      ),
    ),
  }
}

function emitPosixFunctionOperationAdapters(
  operations: List<ExternFunctionOperation>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match operations {
    [] => st,
    [operation, ...rest] => {
      let signature = externFunctionOperationSignatureForEmit(operation: operation)
      let local = externLocalName(signature: signature)
      let mangled = prefix + "_" + rsIdent(name: local)
      let host = posixHostAdapterSymbol(prefix: prefix, local: local)
      let names = paramNames(params: signature.params, acc: [])
      let params = emitUnoValParams(names: names, i: 0, acc: "")
      let args = emitUnoValArgs(names: names, i: 0, acc: "")
      let emitted = "declare %UnoVal @" + host + "(" + params + ")\n"
        + "define %UnoVal @" + mangled + "(" + params + ") {\nentry:\n"
        + "  %r = call %UnoVal @" + host + "(" + args + ")\n"
        + "  ret %UnoVal %r\n}\n\n"
      produce emitPosixFunctionOperationAdapters(
        operations: rest,
        prefix: prefix,
        st: appendCode(st: st, line: emitted),
      )
    },
  }
}

function emitPosixCallbackAdapters(
  callbacks: List<ExternCallback>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match callbacks {
    [] => st,
    [callback, ...rest] => {
      let host = prefix + "_host_get_" + rsIdent(name: callback.local)
      let getter = prefix + "_get_" + rsIdent(name: callback.local)
      let emitted = "declare %UnoVal @" + host + "()\n"
        + "define %UnoVal @" + getter + "() {\nentry:\n"
        + "  %r = call %UnoVal @" + host + "()\n"
        + "  ret %UnoVal %r\n}\n\n"
      produce emitPosixCallbackAdapters(
        callbacks: rest,
        prefix: prefix,
        st: appendCode(st: st, line: emitted),
      )
    },
  }
}

function emitPosixStorageAdapters(
  types: List<ExternType>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match types {
    [] => st,
    [foreignType, ...rest] => emitPosixStorageAdapters(
      types: rest,
      prefix: prefix,
      st: emitPosixStorageOperationAdapters(
        operations: foreignType.operations,
        prefix: prefix,
        st: st,
      ),
    ),
  }
}

function emitPosixStorageOperationAdapters(
  operations: List<ExternStorageOperation>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match operations {
    [] => st,
    [operation, ...rest] => {
      let signature = match operation {
        ExternStorageNull(signature, _) => signature,
        ExternStorageZeroed(signature) => signature,
        ExternStorageGet(selector: _, signature: signature, parameters: _) => signature,
        ExternStorageSet(selector: _, signature: signature, parameters: _) => signature,
        ExternStorageTake(selector: _, signature: signature, parameters: _) => signature,
        ExternStorageAddress(signature: signature, parameters: _) => signature,
        ExternViewOffset(signature: signature) => signature,
        ExternViewInterpret(signature: signature) => signature,
        ExternStorageEnd(signature) => signature,
      }
      let local = externLocalName(signature: signature)
      let mangled = prefix + "_" + rsIdent(name: local)
      let host = posixHostAdapterSymbol(prefix: prefix, local: local)
      let names = paramNames(params: signature.params, acc: [])
      let params = emitUnoValParams(names: names, i: 0, acc: "")
      let args = emitUnoValArgs(names: names, i: 0, acc: "")
      let emitted = "declare %UnoVal @" + host + "(" + params + ")\n"
        + "define %UnoVal @" + mangled + "(" + params + ") {\nentry:\n"
        + "  %r = call %UnoVal @" + host + "(" + args + ")\n"
        + "  ret %UnoVal %r\n}\n\n"
      produce emitPosixStorageOperationAdapters(
        operations: rest,
        prefix: prefix,
        st: appendCode(st: st, line: emitted),
      )
    },
  }
}

function emitPosixCarrierAdapters(
  types: List<ExternType>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match types {
    [] => st,
    [foreignType, ...rest] => {
      let =next = match foreignType.carrier {
        None => st,
        Some(_) => appendCode(
          st: st,
          line: "define %UnoVal @" + prefix + "_" + rsIdent(name: foreignType.local)
            + "(%UnoVal %arg0) {\nentry:\n  ret %UnoVal %arg0\n}\n\n",
        ),
      }
      produce emitPosixCarrierAdapters(types: rest, prefix: prefix, st: next)
    },
  }
}

function emitPosixConstantAdapters(
  constants: List<ExternConstant>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match constants {
    [] => st,
    [constant, ...rest] => {
      let host = prefix + "_host_get_" + rsIdent(name: constant.local)
      let getter = prefix + "_get_" + rsIdent(name: constant.local)
      let emitted = "declare %UnoVal @" + host + "()\n"
        + "define %UnoVal @" + getter + "() {\nentry:\n"
        + "  %r = call %UnoVal @" + host + "()\n"
        + "  ret %UnoVal %r\n}\n\n"
      produce emitPosixConstantAdapters(
        constants: rest,
        prefix: prefix,
        st: appendCode(st: st, line: emitted),
      )
    },
  }
}

function emitPosixDirectFunctionAdapters(
  functions: List<ExternCFunction>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match functions {
    [] => st,
    [foreignFunction, ...rest] => {
      let ExternCFunction(signature: fn, callKind: _, parameters: _, returnType: _, failure: _, output: _) = foreignFunction
      let local = match fn.rename { Some(name) => name, None => fn.foreign }
      let mangled = prefix + "_" + rsIdent(name: local)
      let host = posixHostAdapterSymbol(prefix: prefix, local: local)
      let params = paramNames(params: fn.params, acc: [])
      let paramList = emitUnoValParams(names: params, i: 0, acc: "")
      let args = emitUnoValArgs(names: params, i: 0, acc: "")
      let declaration = "declare %UnoVal @" + host + "(" + paramList + ")\n"
      let body = "define %UnoVal @" + mangled + "(" + paramList + ") {\n"
        + "entry:\n"
        + "  %r = call %UnoVal @" + host + "(" + args + ")\n"
        + "  ret %UnoVal %r\n}\n\n"
      produce emitPosixDirectFunctionAdapters(
        functions: rest,
        prefix: prefix,
        st: appendCode(st: st, line: declaration + body),
      )
    },
  }
}

function emitPosixImplementationAdapters(
  path: String,
  implementations: List<ExternImpl>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match implementations {
    [] => st,
    [implementation, ...rest] => {
      let mangled = prefix + "_" + rsIdent(name: implementation.local)
      // `rt:` implementations are compiler runtime symbols registered in
      // posixExternSymbol; an unregistered name references an undefined
      // `@uno_unregistered_runtime_*` symbol so the build fails loudly.
      let host = if (isRuntimeImplementationPath(path: path) == Yes) {
        let symbol = posixExternSymbol(path: path, foreign: implementation.foreign)
        produce if (symbol == "") {
          produce "uno_unregistered_runtime_" + rsIdent(name: implementation.foreign)
        } else {
          produce symbol
        }
      } else {
        produce posixHostAdapterSymbol(prefix: prefix, local: implementation.local)
      }
      let EmitSt(=viewedCode, viewedMeta) = st
      let =viewed = EmitSt(code: viewedCode, meta: viewedMeta)
      let sigs = viewedMeta.sigs
      let =next = match lookupSig(sigs: sigs, mangled: mangled) {
        None => appendCode(
          st: viewed,
          line: "; ERROR: missing POSIX extern fallback signature for " + mangled + "\n",
        ),
        Some(params) => {
          let paramList = emitUnoValParams(names: params, i: 0, acc: "")
          let args = emitUnoValArgs(names: params, i: 0, acc: "")
          let declaration = "declare %UnoVal @" + host + "(" + paramList + ")\n"
          let body = "define %UnoVal @" + mangled + "(" + paramList + ") {\n"
            + "entry:\n"
            + "  %r = call %UnoVal @" + host + "(" + args + ")\n"
            + "  ret %UnoVal %r\n"
            + "}\n\n"
          produce appendCode(st: viewed, line: declaration + body)
        },
      }
      produce emitPosixImplementationAdapters(
        path: path,
        implementations: rest,
        prefix: prefix,
        st: next,
      )
    },
  }
}

function emitUnoValParams(names: List<String>, i: Int, acc: String): String {
  return match names {
    [] => acc,
    [_, ...rest] => emitUnoValParams(
      names: rest,
      i: match i + 1 { Ok(value) => value, Err(_) => i },
      acc: acc + (if (acc == "") { produce "" } else { produce ", " })
        + "%UnoVal %arg" + util.intToString(n: i),
    ),
  }
}

function emitUnoValArgs(names: List<String>, i: Int, acc: String): String {
  return match names {
    [] => acc,
    [_, ...rest] => emitUnoValArgs(
      names: rest,
      i: match i + 1 { Ok(value) => value, Err(_) => i },
      acc: acc + (if (acc == "") { produce "" } else { produce ", " })
        + "%UnoVal %arg" + util.intToString(n: i),
    ),
  }
}

function emitExternArgRefs(params: List<Param>, i: Int, acc: String): String {
  return match params {
    [] => acc,
    [_, ...rest] => {
      let arg = "%UnoVal %arg" + util.intToString(n: i)
      produce emitExternArgRefs(
        params: rest,
        i: match i + 1 { Ok(v) => v, Err(_) => i },
        acc: if (acc == "") { produce arg } else { produce acc + ", " + arg },
      )
    },
  }
}

/// Single POSIX ABI registry, keyed by extern provenance rather than local
/// Uno identifiers.
function posixExternSymbol(path: String, foreign: String): String {
  if (path == "rt:compiler/arc") {
    return match foreign {
      "probe" => "uno_arc_probe",
      "deepProbe" => "uno_arc_deep_probe",
      "stringProbe" => "uno_arc_string_probe",
      "wrapperProbe" => "uno_arc_wrapper_probe",
      "namedProbe" => "uno_arc_named_probe",
      "namedInvalidProbe" => "uno_arc_named_invalid_probe",
      "closureProbe" => "uno_arc_closure_probe",
      "closureInvalidProbe" => "uno_arc_closure_invalid_probe",
      "listProbe" => "uno_arc_list_probe",
      "listInvalidProbe" => "uno_arc_list_invalid_probe",
      "identityProbe" => "uno_arc_identity_probe",
      "aggregateRetentionProbe" => "uno_arc_aggregate_retention_probe",
      "bytesAdoptProbe" => "uno_arc_bytes_adopt_probe",
      "bytesAdoptInvalidProbe" => "uno_arc_bytes_adopt_invalid_probe",
      _ => "",
    }
  } else if (path == "rt:compiler/memory") {
    return match foreign {
      "reserve" => "uno_arc_reservation_create",
      "release" => "uno_arc_reservation_release",
      _ => "",
    }
  } else if (path == "rt:compiler/bytes") {
    return match foreign {
      "adoptMallocStorage" => "uno_arc_bytes_adopt_malloc_storage",
      "constantTimeEqual" => "uno_bytes_constant_time_equal",
      _ => "",
    }
  } else if (path == "rt:compiler/startup") {
    return match foreign {
      "mainThreadCallback" => "uno_startup_main_thread_callback",
      "programExitCode" => "uno_startup_program_exit_code",
      _ => "",
    }
  } else if (path == "rt:compiler/module_check") {
    return match foreign {
      "availableProcessors" => "uno_module_check_available_processors",
      "run" => "uno_module_check_run",
      "fastHash" => "uno_compiler_fast_hash",
      "fileStamp" => "uno_compiler_file_stamp",
      "ensureDir" => "uno_compiler_ensure_dir",
      "writeFileAtomic" => "uno_compiler_write_file_atomic",
      "copyFileFast" => "uno_compiler_copy_file_fast",
      "removePath" => "uno_compiler_remove_path",
      _ => "",
    }
  } else if (path == "rt:compiler/type_env_v2") {
    return match foreign {
      "lookupState" => "uno_type_env_v2_lookup_state",
      "lookupIdentity" => "uno_type_env_v2_lookup_identity",
      "lookupKnown" => "uno_type_env_v2_lookup_known",
      "lookupUndetermined" => "uno_type_env_v2_lookup_undetermined",
      "has" => "uno_type_env_v2_has",
      _ => "",
    }
  } else if (path == "rt:compiler/llvm_units") {
    return match foreign {
      "split" => "uno_llvm_units_split",
      _ => "",
    }
  } else if (path == "rt:compiler/identity") {
    return match foreign {
      "rawFresh" => "uno_identity_raw_fresh",
      "rawSame" => "uno_identity_raw_same",
      _ => "",
    }
  } else if (path == "rt:compiler/library_root") {
    return match foreign {
      "snapshot" => "uno_compiler_library_root_snapshot",
      _ => "",
    }
  } else if (path == "rt:compiler/target") {
    return match foreign {
      "hostTriple" => "uno_compiler_host_target",
      _ => "",
    }
  } else if (path == "rt:compiler/env") {
    return match foreign {
      "argumentCount" => "uno_env_argument_count",
      "argumentAt" => "uno_env_argument_at",
      _ => "",
    }
  } else if (path == "rt:compiler/int") {
    return match foreign {
      "add" => "uno_rt_add",
      "sub" => "uno_rt_sub",
      "mul" => "uno_rt_mul",
      "div" => "uno_rt_div",
      "rem" => "uno_rt_rem",
      "neg" => "uno_rt_neg",
      "eq" => "uno_rt_eq",
      "lt" => "uno_rt_lt",
      "le" => "uno_rt_le",
      "gt" => "uno_rt_gt",
      "ge" => "uno_rt_ge",
      "mixAdd" => "uno_rt_add",
      "mixSub" => "uno_rt_sub",
      "mixMul" => "uno_rt_mul",
      "mixDiv" => "uno_rt_div",
      "mixRem" => "uno_rt_rem",
      "mixEq" => "uno_rt_eq",
      "mixLt" => "uno_rt_lt",
      "mixLe" => "uno_rt_le",
      "mixGt" => "uno_rt_gt",
      "mixGe" => "uno_rt_ge",
      "toFloat" => "uno_int_to_float",
      _ => "",
    }
  } else if (path == "rt:compiler/float") {
    return match foreign {
      "add" => "uno_rt_add",
      "sub" => "uno_rt_sub",
      "mul" => "uno_rt_mul",
      "div" => "uno_rt_div",
      "rem" => "uno_rt_rem",
      "neg" => "uno_rt_neg",
      "eq" => "uno_rt_eq",
      "lt" => "uno_rt_lt",
      "le" => "uno_rt_le",
      "gt" => "uno_rt_gt",
      "ge" => "uno_rt_ge",
      _ => "",
    }
  } else if (path == "rt:compiler/string") {
    return match foreign {
      "concat" => "uno_string_concat",
      "add" => "uno_string_concat",
      "eq" => "uno_rt_eq",
      "lt" => "uno_rt_lt",
      "le" => "uno_rt_le",
      "gt" => "uno_rt_gt",
      "ge" => "uno_rt_ge",
      "length" => "uno_string_codepoint_length",
      "utf8ByteLength" => "uno_string_utf8_byte_length",
      "firstUtf8Byte" => "uno_string_first_utf8_byte",
      "slice" => "uno_string_codepoint_slice",
      _ => "",
    }
  } else if (path == "rt:compiler/u32") {
    return match foreign {
      "wrappingAdd" => "uno_u32_wrapping_add",
      "bitAnd" => "uno_u32_bit_and",
      "bitXor" => "uno_u32_bit_xor",
      "bitNot" => "uno_u32_bit_not",
      "logicalShiftRight" => "uno_u32_logical_shift_right",
      "rotateLeft" => "uno_u32_rotate_left",
      "rotateRight" => "uno_u32_rotate_right",
      _ => "",
    }
  } else if (path == "rt:uno/list") {
    return if (foreign == "prepend") {
      produce "uno_list_prepend"
    } else if (foreign == "append") {
      produce "uno_list_append"
    } else if (foreign == "length") {
      produce "uno_list_length"
    } else {
      produce ""
    }
  } else if (path == "rt:uno/bytes") {
    return match foreign {
      "empty" => "uno_bytes_empty",
      "length" => "uno_bytes_length",
      "concat" => "uno_bytes_concat",
      "slice" => "uno_bytes_slice",
      "get" => "uno_bytes_get",
      "fromUtf8" => "uno_bytes_from_utf8",
      "toUtf8" => "uno_bytes_to_utf8",
      "readU8" => "uno_bytes_read_u8",
      "indexOf" => "uno_bytes_index_of",
      _ => "",
    }
  } else if (path == "rt:uno/bigint") {
    return match foreign {
      "addMagnitudes" => "uno_bigint_add_magnitudes",
      "subMagnitudes" => "uno_bigint_sub_magnitudes",
      "compareMagnitudes" => "uno_bigint_compare_magnitudes",
      "trimMagnitude" => "uno_bigint_trim_magnitude",
      "mulMagnitudes" => "uno_bigint_mul_magnitudes",
      "divRemMagnitudes" => "uno_bigint_div_rem_magnitudes",
      _ => "",
    }
  } else if (path == "rt:uno/u64") {
    return match foreign {
      "wrappingAdd" => "uno_u64_wrapping_add",
      "wrappingSub" => "uno_u64_wrapping_sub",
      "wrappingMul" => "uno_u64_wrapping_mul",
      "checkedAdd" => "uno_u64_checked_add",
      "checkedSub" => "uno_u64_checked_sub",
      "checkedMul" => "uno_u64_checked_mul",
      "checkedDiv" => "uno_u64_checked_div",
      "checkedRem" => "uno_u64_checked_rem",
      "toBytesBe" => "uno_u64_to_bytes_be",
      "toBytesLe" => "uno_u64_to_bytes_le",
      _ => "",
    }
  } else if (path == "rt:uno/vector") {
    return match foreign {
      "slotsGet" => "uno_vector_slots_get",
      "slotsSet" => "uno_vector_slots_set",
      "get" => "uno_vector_get",
      "set" => "uno_vector_set",
      "pushWithin" => "uno_vector_push_within",
      "fold" => "uno_vector_fold",
      _ => "",
    }
  } else if (path == "rt:uno/dict") {
    return match foreign {
      "from" => "uno_dict_from",
      // The runtime already defines `uno_dict_get` for `dict[key]`.
      "get" => "uno_dict_lookup",
      "has" => "uno_dict_has",
      "insert" => "uno_dict_insert",
      "remove" => "uno_dict_remove",
      _ => "",
    }
  } else if (path == "rt:uno/json_value") {
    return match foreign {
      "parse" => "uno_json_value_parse",
      "stringify" => "uno_json_value_stringify",
      "quoted" => "uno_json_value_quoted",
      _ => "",
    }
  } else if (path == "rt:uno/i64") {
    return match foreign {
      "toBytesBe" => "uno_i64_to_bytes_be",
      "toBytesLe" => "uno_i64_to_bytes_le",
      _ => "",
    }
  } else if (path == "rt:uno/record") {
    return match foreign {
      "get" => "uno_record_get",
      "has" => "uno_record_has",
      _ => "",
    }
  } else {
    return ""
  }
}

/// Register a foreign or constructor signature. Its result keeps whatever
/// representation the adapter returns.
function registerSig(st: =EmitSt, mangled: String, params: List<String>, abi: NativeCallAbi): =EmitSt {
  return registerBinding(st: st, binding: FnSig(
    mangled: mangled,
    params: list.map(over: params, transform: (item: String) => TypedSlot(name: item, ty: DeclaredOther)),
    abi: abi,
    result: DeclaredOther,
  ))
}

function registerBinding(st: =EmitSt, binding: FnSig): =EmitSt {
  let EmitSt(=code, meta) = st
  // First-registration-wins is enforced on insert into a 16-way hash bucket
  // so `lookupSignature` is tail-recursive and O(1) expected time.
  return setSigs(sigs: sigTableInsertIfAbsent(sigs: meta.sigs, binding: binding), st: EmitSt(code: code, meta: meta))
}

function setSigs(sigs: SigTable, st: =EmitSt): =EmitSt {
  let EmitSt(=code, meta) = st
  let EmitMeta(tmp, strs, entryMain, hasMain, locals, entryAt, entryAllocas, fnDone, _, pendingFns, slotScalars) = meta
  return packState(
    code: code,
    tmp: tmp,
    strs: strs,
    entryMain: entryMain,
    hasMain: hasMain,
    locals: locals,
    entryAt: entryAt,
    entryAllocas: entryAllocas,
    fnDone: fnDone,
    sigs: sigs,
    pendingFns: pendingFns,
    slotScalars: slotScalars,
  )
}

/// Collect DFunction param labels before body emit (forward labeled calls).
function registerFnSigs(decls: List<Decl>, prefix: String, aliases: List<Alias>, st: =EmitSt, overridden: List<String>): =EmitSt {
  return match decls {
    [] => st,
    [d, ...rest] => {
      let =st1 = match d {
        DFunction(name: name, generics: generics, params: params, ret: ret, body: body, exported: _, isAsync: _, span: _) => {
          // Must match emitDecl main mangling (`_uno_main`).
          let mangled = if (name == "main") {
            produce prefix + "_uno_main"
          } else {
            produce prefix + "_" + rsIdent(name: name)
          }
          let scope = withTypeParameters(generics: generics, aliases: aliases)
          let result = declaredType(ty: ret, prefix: prefix, aliases: scope)
          produce registerBinding(st: st, binding: FnSig(
            mangled: mangled,
            params: list.map(over: params, transform: (item: Param) => TypedSlot(
              name: item.name, ty: declaredType(ty: item.ty, prefix: prefix, aliases: scope),
            )),
            abi: if (nameInList(name: name, xs: overridden) == Yes) {
              produce BorrowedCall
            } else {
              produce OwningSourceCall(result: resultWord(name: name, params: params, declared: result, body: body))
            },
            result: result,
          ))
        },
        DLet(name: name, linear: _, ty: ty, value: _, exported: _, span: _) =>
          registerBinding(st: st, binding: ModuleValue(
            mangled: prefix + "_" + rsIdent(name: name),
            ty: annotatedType(ty: ty, prefix: prefix, aliases: aliases),
          )),
        DExtern(path: path, fns: fns, span: _) => registerExternSigs(
          path: path,
          fns: fns,
          prefix: prefix,
          st: st,
        ),
        DExternTarget(
          path: _,
          target: ExternPosix,
          body: ExternDeclarations(
            types: types,
            functionTypes: functionTypes,
            constants: _,
            callbacks: callbacks,
            functions: functions,
          ),
          span: _,
        ) => registerDirectExternSigs(
          fns: functions,
          prefix: prefix,
          st: registerExternCallbackSigs(
            callbacks: callbacks,
            prefix: prefix,
            st: registerExternFunctionTypeSigs(
              functionTypes: functionTypes,
              prefix: prefix,
              st: registerExternStorageSigs(
                types: types,
                prefix: prefix,
                st: registerExternCarrierSigs(types: types, prefix: prefix, st: st),
              ),
            ),
          ),
        ),
        _ => st,
      }
      produce registerFnSigs(decls: rest, prefix: prefix, aliases: aliases, st: st1, overridden: overridden)
    },
  }
}

function registerExternFunctionTypeSigs(
  functionTypes: List<ExternFunctionType>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match functionTypes {
    [] => st,
    [functionType, ...rest] => registerExternFunctionTypeSigs(
      functionTypes: rest,
      prefix: prefix,
      st: registerExternFunctionOperationSigs(
        operations: functionType.operations,
        prefix: prefix,
        st: st,
      ),
    ),
  }
}

function registerExternFunctionOperationSigs(
  operations: List<ExternFunctionOperation>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match operations {
    [] => st,
    [operation, ...rest] => {
      let signature = externFunctionOperationSignatureForEmit(operation: operation)
      produce registerExternFunctionOperationSigs(
        operations: rest,
        prefix: prefix,
        st: registerSig(
          st: st,
          mangled: prefix + "_" + rsIdent(name: externLocalName(signature: signature)),
          params: paramNames(params: signature.params, acc: []), abi: BorrowedCall),
      )
    },
  }
}

function registerExternCallbackSigs(
  callbacks: List<ExternCallback>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match callbacks {
    [] => st,
    [callback, ...rest] => registerExternCallbackSigs(
      callbacks: rest,
      prefix: prefix,
      st: registerSig(
        st: st,
        mangled: prefix + "_get_" + rsIdent(name: callback.local),
        params: [], abi: BorrowedCall),
    ),
  }
}

function registerExternStorageSigs(
  types: List<ExternType>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match types {
    [] => st,
    [foreignType, ...rest] => registerExternStorageSigs(
      types: rest,
      prefix: prefix,
      st: registerExternStorageOperationSigs(
        operations: foreignType.operations,
        prefix: prefix,
        st: st,
      ),
    ),
  }
}

function registerExternStorageOperationSigs(
  operations: List<ExternStorageOperation>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match operations {
    [] => st,
    [operation, ...rest] => {
      let signature = match operation {
        ExternStorageNull(signature, _) => signature,
        ExternStorageZeroed(signature) => signature,
        ExternStorageGet(selector: _, signature: signature, parameters: _) => signature,
        ExternStorageSet(selector: _, signature: signature, parameters: _) => signature,
        ExternStorageTake(selector: _, signature: signature, parameters: _) => signature,
        ExternStorageAddress(signature: signature, parameters: _) => signature,
        ExternViewOffset(signature: signature) => signature,
        ExternViewInterpret(signature: signature) => signature,
        ExternStorageEnd(signature) => signature,
      }
      produce registerExternStorageOperationSigs(
        operations: rest,
        prefix: prefix,
        st: registerSig(
          st: st,
          mangled: prefix + "_" + rsIdent(name: externLocalName(signature: signature)),
          params: paramNames(params: signature.params, acc: []), abi: BorrowedCall),
      )
    },
  }
}

function registerExternCarrierSigs(
  types: List<ExternType>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match types {
    [] => st,
    [foreignType, ...rest] => registerExternCarrierSigs(
      types: rest,
      prefix: prefix,
      st: match foreignType.carrier {
        None => st,
        Some(field) => registerSig(
          st: st,
          mangled: prefix + "_" + rsIdent(name: foreignType.local),
          params: [field], abi: BorrowedCall),
      },
    ),
  }
}

function registerDirectExternSigs(
  fns: List<ExternCFunction>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match fns {
    [] => st,
    [foreignFunction, ...rest] => {
      let ExternCFunction(signature: fn, callKind: _, parameters: _, returnType: _, failure: _, output: _) = foreignFunction
      let local = match fn.rename { Some(name) => name, None => fn.foreign }
      produce registerDirectExternSigs(
        fns: rest,
        prefix: prefix,
        st: registerSig(
          st: st,
          mangled: prefix + "_" + rsIdent(name: local),
          params: paramNames(params: fn.params, acc: []), abi: BorrowedCall),
      )
    },
  }
}

function registerExternSigs(
  path: String,
  fns: List<ExternFn>,
  prefix: String,
  st: =EmitSt,
): =EmitSt {
  return match fns {
    [] => st,
    [f, ...rest] => {
      let local = match f.rename {
        Some(name) => name,
        None => f.foreign,
      }
      let symbol = posixExternSymbol(path: path, foreign: f.foreign)
      let =next = if (symbol == "") {
        produce st
      } else {
        produce registerSig(
          st: st,
          mangled: prefix + "_" + rsIdent(name: local),
          params: paramNames(params: f.params, acc: []),
          abi: match owningRuntimeSymbol(symbol: symbol) { None => BorrowedCall, Some(_) => OwningSourceCall(result: TaggedWord) })
      }
      produce registerExternSigs(path: path, fns: rest, prefix: prefix, st: next)
    },
  }
}

function emitParamList(params: List<Param>, i: Int, acc: String): String {
  return match params {
    [] => acc,
    [_, ...rest] => {
      let piece = "%UnoVal %arg" + util.intToString(n: i)
      let next = if (acc == "") {
        produce piece
      } else {
        produce acc + ", " + piece
      }
      produce emitParamList(
        params: rest,
        i: match i + 1 {
          Ok(v) => v,
          Err(_) => i,
        },
        acc: next,
      )
    },
  }
}

function lookupSig(sigs: SigTable, mangled: String): Option<List<String>> {
  return match lookupSignature(sigs: sigs, mangled: mangled) {
    None | Some(ModuleValue(_, _)) | Some(NominalType(_, _)) => None,
    Some(FnSig(_, params, _, _)) => Some(slotNames(slots: params)),
  }
}

function lookupSignature(sigs: SigTable, mangled: String): Option<FnSig> {
  return lookupSignatureInBucket(sigs: sigTableBucket(sigs: sigs, mangled: mangled), mangled: mangled)
}

function lookupSignatureInBucket(sigs: List<FnSig>, mangled: String): Option<FnSig> {
  return match sigs {
    [] => None,
    [signature, ...rest] => if (fnSigMangled(signature: signature) == mangled) {
      produce Some(signature)
    } else {
      produce lookupSignatureInBucket(sigs: rest, mangled: mangled)
    },
  }
}

/// Reorder labeled args to declaration order.
/// Bare arguments fill the next missing protocol slot in order.
type FoundArg = FoundArg(val: String, idx: Int)

function orderLabeledGo(
  args: List<LabeledValue<String>>,
  proto: List<String>,
  acc: List<String>,
  used: List<Int>,
): Option<List<String>> {
  return match proto {
    [] => if (unusedCallArgument(args: args, used: used, i: 0) == Yes) {
      // Every evaluated argument must enter the ABI exactly once.
      produce None
    } else {
      produce Some(acc)
    },
    [pname, ...prest] => match findExactLabeled(
      args: args,
      want: pname,
      i: 0,
      used: used,
    ) {
      Some(f) => orderLabeledGo(
        args: args,
        proto: prest,
        acc: list.append(item: f.val, onto: acc),
        used: list.append(item: f.idx, onto: used),
      ),
      None => match findBareLabeled(args: args, i: 0, used: used) {
        None => None,
        Some(f) => orderLabeledGo(
          args: args,
          proto: prest,
          acc: list.append(item: f.val, onto: acc),
          used: list.append(item: f.idx, onto: used),
        ),
      },
    },
  }
}

function idxUsed(used: List<Int>, i: Int): Pred {
  return match used {
    [] => No,
    [u, ...rest] => if (u == i) {
      produce Yes
    } else {
      produce idxUsed(used: rest, i: i)
    },
  }
}

function findExactLabeled(
  args: List<LabeledValue<String>>,
  want: String,
  i: Int,
  used: List<Int>,
): Option<FoundArg> {
  return match args {
    [] => None,
    [arg, ...rest] => {
        let i2 = match i + 1 {
          Ok(n) => n,
          Err(_) => i,
        }
        produce if (arg.label == Some(want) && idxUsed(used: used, i: i) == No) {
          produce Some(FoundArg(val: arg.value, idx: i))
        } else {
          produce findExactLabeled(
            args: rest,
            want: want,
            i: i2,
            used: used,
          )
        }
    },
  }
}

function findBareLabeled(
  args: List<LabeledValue<String>>,
  i: Int,
  used: List<Int>,
): Option<FoundArg> {
  return match args {
    [] => None,
    [arg, ...rest] => {
        let i2 = match i + 1 {
          Ok(n) => n,
          Err(_) => i,
        }
        produce if (arg.label == None && idxUsed(used: used, i: i) == No) {
          produce Some(FoundArg(val: arg.value, idx: i))
        } else {
          produce findBareLabeled(args: rest, i: i2, used: used)
        }
    },
  }
}

function unusedCallArgument(args: List<LabeledValue<String>>, used: List<Int>, i: Int): Pred {
  return match args {
    [] => No,
    [_, ...rest] => {
      let i2 = match i + 1 {
        Ok(n) => n,
        Err(_) => i,
      }
      produce if (idxUsed(used: used, i: i) == No) {
        produce Yes
      } else {
        produce unusedCallArgument(args: rest, used: used, i: i2)
      }
    },
  }
}

function stdlibProto(pref: String, name: String): Option<List<String>> {
  return if (pref == "uno_string") {
    produce if (name == "slice" || name == "rawSlice") {
      produce Some(["of", "from", "to"])
    } else if (name == "compare" || name == "rawCompare") {
      produce Some(["left", "right"])
    } else if (name == "concat" || name == "rawConcat" || name == "add" || name == "rawAdd") {
      produce Some(["left", "right"])
    } else if (name == "length" || name == "rawLength" || name == "utf8ByteLength"
      || name == "rawUtf8ByteLength" || name == "firstUtf8Byte"
      || name == "rawFirstUtf8Byte") {
      produce Some(["of"])
    } else {
      produce None
    }
  } else if (pref == "uno_list") {
    produce if (name == "prepend" || name == "rawPrepend" || name == "append" || name == "rawAppend") {
      produce Some(["item", "onto"])
    } else if (name == "length" || name == "rawLength" || name == "head" || name == "tail"
      || name == "reverse" || name == "last") {
      produce Some(["of"])
    } else if (name == "find" || name == "rawFind") {
      produce Some(["in", "item"])
    } else if (name == "map") {
      produce Some(["over", "transform"])
    } else if (name == "filter") {
      produce Some(["over", "where"])
    } else if (name == "fold") {
      produce Some(["over", "from", "with"])
    } else if (name == "sort") {
      produce Some(["over", "by"])
    } else {
      produce None
    }
  } else if (pref == "uno_int") {
    // lib/std/uno/int.uno: toString/fromString take `of:` (not `value:`).
    produce if (name == "toString" || name == "fromString" || name == "rawToString" || name == "rawFromString") {
      produce Some(["of"])
    } else if (name == "add" || name == "sub" || name == "mul" || name == "div" || name == "rem"
      || name == "rawAdd" || name == "rawSub" || name == "rawMul" || name == "rawDiv" || name == "rawRem"
      || name == "mixAdd" || name == "mixSub" || name == "mixMul" || name == "mixDiv") {
      produce Some(["left", "right"])
    } else {
      produce None
    }
  } else if (pref == "uno_float") {
    produce if (name == "toString" || name == "rawToString") {
      produce Some(["of"])
    } else if (name == "literalIsFinite" || name == "rawLiteralIsFinite") {
      produce Some(["text"])
    } else if (name == "add" || name == "sub" || name == "mul"
      || name == "div" || name == "rem" || name == "rawAdd"
      || name == "rawSub" || name == "rawMul" || name == "rawDiv"
      || name == "rawRem" || name == "eq" || name == "lt" || name == "le"
      || name == "gt" || name == "ge" || name == "rawEq" || name == "rawLt"
      || name == "rawLe" || name == "rawGt" || name == "rawGe") {
      produce Some(["left", "right"])
    } else if (name == "neg" || name == "rawNeg") {
      produce Some(["of"])
    } else {
      produce None
    }
  } else if (pref == "uno_bytes") {
    produce if (name == "fromUtf8" || name == "rawFromUtf8" || name == "toUtf8"
      || name == "rawToUtf8" || name == "length" || name == "rawLength") {
      produce Some(["of"])
    } else if (name == "concat" || name == "rawConcat") {
      produce Some(["left", "right"])
    } else if (name == "concatAll" || name == "rawConcatAll") {
      produce Some(["chunks"])
    } else if (name == "indexOf" || name == "rawIndexOf") {
      produce Some(["in", "needle", "from"])
    } else {
      produce None
    }
  } else if (pref == "uno_dict") {
    produce if (name == "insert") {
      produce Some(["dict", "key", "value"])
    } else if (name == "get") {
      produce Some(["dict", "key"])
    } else if (name == "from") {
      produce Some(["entries"])
    } else {
      produce None
    }
  } else if (pref == "uno_json") {
    produce if (name == "codec" || name == "rawCodec") {
      produce Some(["using"])
    } else {
      produce None
    }
  } else if (pref == "uno_codec") {
    produce if (name == "decode" || name == "rawDecode") {
      produce Some(["input", "using"])
    } else if (name == "encode" || name == "rawEncode") {
      produce Some(["value", "using"])
    } else {
      produce None
    }
  } else if (pref == "uno_json_value") {
    produce if (name == "parse" || name == "rawParse") {
      produce Some(["source"])
    } else if (name == "stringify" || name == "rawStringify") {
      produce Some(["value"])
    } else {
      produce Some([""])
    }
  } else if (pref == "uno_schema") {
    produce if (name == "decodeError" || name == "rawDecodeError") {
      produce Some(["path", "message"])
    } else if (name == "required" || name == "rawRequired"
      || name == "optional" || name == "rawOptional"
      || name == "nullable" || name == "rawNullable") {
      produce Some(["values"])
    } else if (name == "list" || name == "rawList") {
      produce Some(["of"])
    } else if (name == "dict" || name == "rawDict") {
      produce Some(["values"])
    } else if (name == "transform" || name == "rawTransform") {
      produce Some(["from", "decode", "encode"])
    } else if (name == "shape" || name == "rawShape") {
      produce Some([""])
    } else if (name == "shapeNamed") {
      produce Some(["name", "fields"])
    } else {
      produce None
    }
  } else {
    produce None
  }
}

/// `words` states how each parameter arrives; a closure body passes none
/// because every closure parameter is tagged.
function emitParamBindsSt(params: List<Param>, words: List<NativeWord>, prefix: String, aliases: List<Alias>, i: Int, st: =EmitSt): =EmitSt {
  return match params {
    [] => st,
    [p, ...rest] => {
      let register = "%arg" + util.intToString(n: i)
      let LlvmER(=typedSt, typedVal) = match words {
        [IntWord, ..._] => emitTagged(word: IntWord, operand: register, st: st),
        [BoolWord, ..._] => emitTagged(word: BoolWord, operand: register, st: st),
        [FloatWord, ..._] => emitTagged(word: FloatWord, operand: register, st: st),
        _ => emitDeclaredView(value: register, declared: declaredType(ty: p.ty, prefix: prefix, aliases: aliases), st: st),
      }
      let =st1 = bindLocal(st: typedSt, name: p.name, val: typedVal)
      produce emitParamBindsSt(
        params: rest,
        words: match words { [_, ...later] => later, [] => [] },
        prefix: prefix,
        aliases: aliases,
        i: match i + 1 {
          Ok(v) => v,
          Err(_) => i,
        },
        st: st1,
      )
    },
  }
}

type =LlvmER = LlvmER(st: =EmitSt, val: String)

/// Fail-loud (Agents.md §4) — never invent unit success for missing ops.
function emitBad(st: =EmitSt): =LlvmER {
  let =st1 = appendCode(
    st: st,
    line: "  call void @uno_panic(ptr @.str.nonex)\n  unreachable\n",
  )
  return LlvmER(st: markFnDone(st: st1), val: "%zero_val")
}

function emitBlock(
  items: List<Expr>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt, position: ExprPosition): =LlvmER {
  return emitBlockGo(items: sequencedBlock(items: items), prefix: prefix, aliases: aliases, st: st, last: "%zero_val", position: position)
}

/// A `produce` inside an earlier statement exits this whole region
/// (statement-`if` braces are transparent).
function emitValueRegion(
  items: List<Expr>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt, position: ExprPosition): =LlvmER {
  if (regionHasEarlyProduce(items: items) == No) {
    return emitBlock(items: items, prefix: prefix, aliases: aliases, st: st, position: position)
  }
  let EmitSt(=startCode, startMeta) = st
  let regionLocals = startMeta.locals
  let slot = reservedTemp(meta: startMeta, offset: 0)
  let endL = "region.end." + util.intToString(n: startMeta.tmp)
  let =reserved = reserveTemps(code: startCode, meta: startMeta, count: 1)
  return match position {
    ReturnPosition => emitArmBlock(
      items: sequencedBlock(items: items),
      cleanupLocals: regionLocals,
      slot: slot,
      endL: endL,
      prefix: prefix,
      aliases: aliases,
      st: reserved,
      last: "%zero_val", position: ReturnPosition, exitPosition: ReturnPosition),
    ValuePosition => {
      let =allocated = allocateFrameSlot(slot: slot, storage: "%UnoVal", st: reserved)
      let LlvmER(=bodySt, bodyVal) = emitArmBlock(
        items: sequencedBlock(items: items),
        cleanupLocals: regionLocals,
        slot: slot,
        endL: endL,
        prefix: prefix,
        aliases: aliases,
        st: allocated,
        last: "%zero_val", position: ValuePosition, exitPosition: ValuePosition)
      let EmitSt(=bodyCode, bodyMeta) = bodySt
      let =body = EmitSt(code: bodyCode, meta: bodyMeta)
      let =exited = if (bodyMeta.fnDone == Yes) {
        produce clearFnDone(st: setLocalsWithoutRelease(st: body, locals: regionLocals))
      } else {
        let =cleaned = restoreLocals(st: body, locals: regionLocals)
        produce appendCode(
          st: storeResult(value: bodyVal, slot: slot, st: cleaned),
          line: "  br label %" + endL + "\n",
        )
      }
      produce loadResult(slot: slot, st: appendCode(st: exited, line: endL + ":\n"))
    },
  }
}

function regionHasEarlyProduce(items: List<Expr>): Pred {
  return match items {
    [] => No,
    [_] => No,
    [item, ...rest] => if (statementProducesForRegion(e: item) == Yes) {
      produce Yes
    } else {
      produce regionHasEarlyProduce(items: rest)
    },
  }
}

function statementProducesForRegion(e: Expr): Pred {
  return match e {
    EProduce(inner: _, span: _) => Yes,
    EIf(cond: _, thenItems: thenItems, elseItems: elseItems, span: _) =>
      if (itemsProduceForRegion(items: thenItems) == Yes) {
        produce Yes
      } else {
        produce itemsProduceForRegion(items: elseItems)
      },
    EBlock(items: items, span: _) => itemsProduceForRegion(items: items),
    _ => No,
  }
}

function itemsProduceForRegion(items: List<Expr>): Pred {
  return match items {
    [] => No,
    [item, ...rest] => if (statementProducesForRegion(e: item) == Yes) {
      produce Yes
    } else {
      produce itemsProduceForRegion(items: rest)
    },
  }
}

/// Only the last item of a block takes the block's own position.
function emitBlockItem(e: Expr, later: Uses, rest: List<Sequenced<Expr>>, prefix: String, aliases: List<Alias>, st: =EmitSt, position: ExprPosition): =LlvmER {
  return match rest {
    [] => emitExpr(e: e, prefix: prefix, aliases: aliases, st: st, position: position),
    _ => emitExprBefore(e: e, later: later, prefix: prefix, aliases: aliases, st: st),
  }
}

function emitBlockGo(
  items: List<Sequenced<Expr>>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
  last: String, position: ExprPosition): =LlvmER {
  let EmitSt(=viewedCode, viewedMeta) = st
  let =viewed = EmitSt(code: viewedCode, meta: viewedMeta)
  let fnDone = viewedMeta.fnDone
  if (fnDone == Yes) {
    return LlvmER(st: viewed, val: last)
  } else {
    return match items {
      [] => LlvmER(st: viewed, val: last),
      [Sequenced(e, later), ...rest] => match e {
        ELet(name: name, linear: _, ty: ty, value: value, span: _) => {
          let LlvmER(=valueSt, valueVal) = emitExprBefore(e: value, later: later, prefix: prefix, aliases: aliases, st: viewed)
          let LlvmER(=erSt, erVal) = emitDeclaredView(value: valueVal, declared: annotatedType(ty: ty, prefix: prefix, aliases: aliases), st: valueSt)
          let =st1 = bindLocal(st: erSt, name: name, val: erVal)
          produce match rest {
            [] => emitVar(name: name, prefix: prefix, aliases: aliases, st: st1),
            _ => emitBlockGo(
              items: rest,
              prefix: prefix,
              aliases: aliases,
              st: st1,
              last: erVal, position: position),
          }
        },
        ELetPattern(pat: pat, value: value, span: _) => {
          let LlvmER(=erSt, erVal) = emitExprBefore(e: value, later: later, prefix: prefix, aliases: aliases, st: viewed)
          let =bound = emitOwnedPatBinds(pat: pat, scr: erVal, later: later, st: erSt)
          produce match rest {
            [] => match directPatternBinding(pat: pat) {
              Some(name) => emitVar(name: name, prefix: prefix, aliases: aliases, st: bound),
              None => LlvmER(st: bound, val: llvmUnitValue(seed: 0)),
            },
            _ => emitBlockGo(
              items: rest,
              prefix: prefix,
              aliases: aliases,
              st: bound,
              last: llvmUnitValue(seed: 0), position: position),
          }
        },
        EReturn(inner: inner, span: _) => emitExpr(e: inner, prefix: prefix, aliases: aliases, st: viewed, position: ReturnPosition),
        EProduce(inner: inner, span: _) => {
          // Block result: use value as last; if no more items, block ends with it.
          let LlvmER(=erSt, erVal) = emitBlockItem(e: inner, later: later, rest: rest, prefix: prefix, aliases: aliases, st: viewed, position: position)
          produce match rest {
            [] => LlvmER(st: erSt, val: erVal),
            _ => emitBlockGo(
              items: rest,
              prefix: prefix,
              aliases: aliases,
              st: releaseValues(values: [erVal], st: erSt),
              last: erVal, position: position),
          }
        },
        _ => {
          let LlvmER(=erSt, erVal) = emitBlockItem(e: e, later: later, rest: rest, prefix: prefix, aliases: aliases, st: viewed, position: position)
          let EmitSt(=erSt1Code, erSt1Meta) = erSt
          let =erSt1 = EmitSt(code: erSt1Code, meta: erSt1Meta)
          let erDone = erSt1Meta.fnDone
          produce if (erDone == Yes) {
            produce LlvmER(st: erSt1, val: erVal)
          } else {
            // A block's final expression moves its one result owner to the
            // enclosing value region. Releasing it before returning `erVal`
            // leaves every result-slot join holding a dead ARC alias (most
            // visibly for nested `if` and `match` expressions). Only an
            // intermediate expression is discarded here.
            produce match rest {
              [] => LlvmER(st: erSt1, val: erVal),
              _ => emitBlockGo(
                items: rest,
                prefix: prefix,
                aliases: aliases,
                st: releaseValues(values: [erVal], st: erSt1),
                last: erVal, position: position),
            }
          }
        },
      },
    }
  }
}

/// Match-arm value region. `produce` exits the whole arm, including when it
/// appears inside a nested statement `if`; it is not an ordinary expression.
function emitArmBlock(
  items: List<Sequenced<Expr>>,
  cleanupLocals: List<Local>,
  slot: String,
  endL: String,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
  last: String, position: ExprPosition, exitPosition: ExprPosition): =LlvmER {
  let EmitSt(=viewedCode, viewedMeta) = st
  let =viewed = EmitSt(code: viewedCode, meta: viewedMeta)
  let fnDone = viewedMeta.fnDone
  if (fnDone == Yes) {
    return LlvmER(st: viewed, val: last)
  } else {
    return match items {
      [] => LlvmER(st: viewed, val: last),
      [Sequenced(e, later), ...rest] => match e {
        ELet(name: name, linear: _, ty: ty, value: value, span: _) => {
          let LlvmER(=valueSt, valueVal) = emitExprBefore(e: value, later: later, prefix: prefix, aliases: aliases, st: viewed)
          let LlvmER(=erSt, erVal) = emitDeclaredView(value: valueVal, declared: annotatedType(ty: ty, prefix: prefix, aliases: aliases), st: valueSt)
          let EmitSt(=erCode, erMeta) = erSt
          let =afterValue = EmitSt(code: erCode, meta: erMeta)
          produce if (erMeta.fnDone == Yes) {
            produce LlvmER(st: afterValue, val: erVal)
          } else {
            let =st1 = bindLocal(st: afterValue, name: name, val: erVal)
            produce match rest {
              [] => emitVar(name: name, prefix: prefix, aliases: aliases, st: st1),
              _ => emitArmBlock(
                items: rest,
                cleanupLocals: cleanupLocals,
                slot: slot,
                endL: endL,
                prefix: prefix,
                aliases: aliases,
                st: st1,
                last: erVal, position: position, exitPosition: exitPosition),
            }
          }
        },
        ELetPattern(pat: pat, value: value, span: _) => {
          let LlvmER(=erSt, erVal) = emitExprBefore(e: value, later: later, prefix: prefix, aliases: aliases, st: viewed)
          let EmitSt(=erCode, erMeta) = erSt
          let =afterValue = EmitSt(code: erCode, meta: erMeta)
          produce if (erMeta.fnDone == Yes) {
            produce LlvmER(st: afterValue, val: erVal)
          } else {
            let =bound = emitOwnedPatBinds(pat: pat, scr: erVal, later: later, st: afterValue)
            produce emitArmBlock(
              items: rest,
              cleanupLocals: cleanupLocals,
              slot: slot,
              endL: endL,
              prefix: prefix,
              aliases: aliases,
              st: bound,
              last: llvmUnitValue(seed: 0), position: position, exitPosition: exitPosition)
          }
        },
        EReturn(inner: inner, span: _) => emitExpr(e: inner, prefix: prefix, aliases: aliases, st: viewed, position: ReturnPosition),
        EProduce(inner: inner, span: _) => {
          let LlvmER(=erSt, erVal) = emitExpr(e: inner, prefix: prefix, aliases: aliases, st: viewed, position: exitPosition)
          produce match exitPosition {
            ReturnPosition => LlvmER(st: erSt, val: erVal),
            ValuePosition => {
              let =cleaned = restoreLocals(st: erSt, locals: cleanupLocals)
              let =exited = appendCode(
                st: storeResult(value: erVal, slot: slot, st: cleaned),
                line: "  br label %" + endL + "\n",
              )
              produce LlvmER(st: markFnDone(st: exited), val: erVal)
            },
          }
        },
        EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => {
          let =ir = emitArmIf(
            cond: cond,
            thenItems: thenItems,
            elseItems: elseItems,
            cleanupLocals: cleanupLocals,
            slot: slot,
            endL: endL,
            prefix: prefix,
            aliases: aliases,
            st: beginPendingReads(later: later, st: viewed), position: match rest { [] => position, _ => ValuePosition }, exitPosition: exitPosition)
          let LlvmER(=irSt, irVal) = ir
          let EmitSt(=irSt1Code, irSt1Meta) = endPendingReads(before: viewedMeta.locals, st: irSt)
          let =irSt1 = EmitSt(code: irSt1Code, meta: irSt1Meta)
          let irDone = irSt1Meta.fnDone
          produce if (irDone == Yes) {
            produce LlvmER(st: irSt1, val: irVal)
          } else {
            produce match rest {
              [] => LlvmER(st: irSt1, val: irVal),
              _ => emitArmBlock(
                items: rest,
                cleanupLocals: cleanupLocals,
                slot: slot,
                endL: endL,
                prefix: prefix,
                aliases: aliases,
                st: releaseValues(values: [irVal], st: irSt1),
                last: irVal, position: position, exitPosition: exitPosition),
            }
          }
        },
        EBlock(items: nested, span: _) => {
          // An inner `let s` must not shadow an outer `s` after the block.
          let blockLocals = viewedMeta.locals
          let =ir = emitArmBlock(
            items: sequencedBlock(items: nested),
            cleanupLocals: cleanupLocals,
            slot: slot,
            endL: endL,
            prefix: prefix,
            aliases: aliases,
            st: beginPendingReads(later: later, st: viewed),
            last: "%zero_val", position: match rest { [] => position, _ => ValuePosition }, exitPosition: exitPosition)
          let LlvmER(=irSt, irVal) = ir
          let =scoped = restoreLocals(st: irSt, locals: blockLocals)
          let EmitSt(=irSt1Code, irSt1Meta) = scoped
          let =irSt1 = EmitSt(code: irSt1Code, meta: irSt1Meta)
          let irDone = irSt1Meta.fnDone
          produce if (irDone == Yes) {
            produce LlvmER(st: irSt1, val: irVal)
          } else {
            produce match rest {
              [] => LlvmER(st: irSt1, val: irVal),
              _ => emitArmBlock(
                items: rest,
                cleanupLocals: cleanupLocals,
                slot: slot,
                endL: endL,
                prefix: prefix,
                aliases: aliases,
                st: releaseValues(values: [irVal], st: irSt1),
                last: irVal, position: position, exitPosition: exitPosition),
            }
          }
        },
        _ => {
          let LlvmER(=erSt, erVal) = emitBlockItem(e: e, later: later, rest: rest, prefix: prefix, aliases: aliases, st: viewed, position: position)
          let EmitSt(=erSt1Code, erSt1Meta) = erSt
          let =erSt1 = EmitSt(code: erSt1Code, meta: erSt1Meta)
          let erDone = erSt1Meta.fnDone
          produce if (erDone == Yes) {
            produce LlvmER(st: erSt1, val: erVal)
          } else {
            produce match rest {
              [] => LlvmER(st: erSt1, val: erVal),
              _ => emitArmBlock(
                items: rest,
                cleanupLocals: cleanupLocals,
                slot: slot,
                endL: endL,
                prefix: prefix,
                aliases: aliases,
                st: releaseValues(values: [erVal], st: erSt1),
                last: erVal, position: position, exitPosition: exitPosition),
            }
          }
        },
      },
    }
  }
}

function emitArmIf(
  cond: Expr,
  thenItems: List<Expr>,
  elseItems: List<Expr>,
  cleanupLocals: List<Local>,
  slot: String,
  endL: String,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt, position: ExprPosition, exitPosition: ExprPosition): =LlvmER {
  let LlvmER(=condSt, condVal) = emitExprBefore(e: cond, later: usesBeforeBlock(items: thenItems, after: usesOf(items: elseItems)), prefix: prefix, aliases: aliases, st: st)
  let EmitSt(=condSt1Code, condSt1Meta) = condSt
  let =condSt1 = EmitSt(code: condSt1Code, meta: condSt1Meta)
  if (condSt1Meta.fnDone == Yes) {
    return LlvmER(st: condSt1, val: condVal)
  }
  let condTmp = condSt1Meta.tmp
  let branchLocals = condSt1Meta.locals
  let =st1 = fresh(st: condSt1)
  let raw = tmpName(tmp: condTmp)
  let id = util.intToString(n: condTmp)
  let thenL = "arm.if.then." + id
  let elseL = "arm.if.else." + id
  let joinL = "arm.if.end." + id
  let EmitSt(=st1aCode, st1aMeta) = st1
  let =st1a = EmitSt(code: st1aCode, meta: st1aMeta)
  let resultTmp = st1aMeta.tmp
  let resultSlot = tmpName(tmp: resultTmp)
  let =st3 = appendCode(
    st: allocateFrameSlot(slot: resultSlot, storage: "%UnoVal", st: fresh(st: st1a)),
    line: truthIr(bit: raw, value: condVal)
      + "  br i1 " + raw + ", label %" + thenL + ", label %" + elseL + "\n"
      + thenL + ":\n",
  )
  let LlvmER(=thenSt, thenVal) = emitArmBlock(
    items: sequencedBlock(items: thenItems),
    cleanupLocals: cleanupLocals,
    slot: slot,
    endL: endL,
    prefix: prefix,
    aliases: aliases,
    st: st3,
    last: "%zero_val", position: position, exitPosition: exitPosition)
  let EmitSt(=thenSt1Code, thenSt1Meta) = thenSt
  let =thenSt1 = EmitSt(code: thenSt1Code, meta: thenSt1Meta)
  let thenDone = thenSt1Meta.fnDone
  let =afterThen = if (thenDone == Yes) {
    produce appendCode(
      st: clearFnDone(st: setLocalsWithoutRelease(st: thenSt1, locals: branchLocals)),
      line: elseL + ":\n",
    )
  } else {
    let =cleaned = restoreLocals(st: thenSt1, locals: branchLocals)
    produce appendCode(
      st: storeResult(value: thenVal, slot: resultSlot, st: cleaned),
      line: "  br label %" + joinL + "\n" + elseL + ":\n",
    )
  }
  let LlvmER(=elseSt, elseVal) = emitArmBlock(
    items: sequencedBlock(items: elseItems),
    cleanupLocals: cleanupLocals,
    slot: slot,
    endL: endL,
    prefix: prefix,
    aliases: aliases,
    st: afterThen,
    last: "%zero_val", position: position, exitPosition: exitPosition)
  let EmitSt(=elseSt1Code, elseSt1Meta) = elseSt
  let =elseSt1 = EmitSt(code: elseSt1Code, meta: elseSt1Meta)
  let elseDone = elseSt1Meta.fnDone
  if (thenDone == Yes && elseDone == Yes) {
    return LlvmER(
      st: markFnDone(
        st: setLocalsWithoutRelease(st: clearFnDone(st: elseSt1), locals: branchLocals),
      ),
      val: "%zero_val",
    )
  } else {
    let =afterElse = if (elseDone == Yes) {
      produce appendCode(
        st: setLocalsWithoutRelease(st: clearFnDone(st: elseSt1), locals: branchLocals),
        line: joinL + ":\n",
      )
    } else {
      let =cleaned = restoreLocals(st: elseSt1, locals: branchLocals)
      produce appendCode(
        st: storeResult(value: elseVal, slot: resultSlot, st: cleaned),
        line: "  br label %" + joinL + "\n" + joinL + ":\n",
      )
    }
    return loadResult(slot: resultSlot, st: afterElse)
  }
}

/// Scalar UnoVals are exactly two machine words. Generated code owns these
/// immutable values directly; C constructors remain for native ABI adapters.
function llvmUnitValue(seed: Int): String {
  if (seed < 0) {
    return "zeroinitializer"
  } else {
    return "{ i64 0, i64 0 }"
  }
}

function llvmUnitBinding(name: String): String {
  return "  " + name + " = insertvalue %UnoVal zeroinitializer, i64 0, 0\n"
}

function llvmIntValue(value: Int): String {
  return "{ i64 1, i64 " + util.intToString(n: value) + " }"
}

function llvmBoolValue(value: Bool): String {
  return llvmBoolBitsValue(bit: if (value) { produce "1" } else { produce "0" })
}

function llvmBoolBitsValue(bit: String): String {
  return "{ i64 2, i64 " + bit + " }"
}

function llvmFloatValue(text: String): String {
  return "{ i64 12, i64 bitcast (double " + llvmFloatLiteral(text: text) + " to i64) }"
}

/// LLVM requires a decimal point when an exponent's mantissa is an integer
/// (`1.0e-6`, not Uno's valid `1e-6`). The lexer already rejects non-finite
/// literals, so this only normalizes syntax before LLVM performs its usual
/// correctly-rounded decimal conversion.
function llvmFloatLiteral(text: String): String {
  let exponent = llvmFloatExponent(text: text, index: 0)
  if (exponent < 0 || llvmFloatHasDot(text: text, index: 0, end: exponent) == Yes) {
    return text
  } else {
    return string.slice(of: text, from: 0, to: exponent) + ".0"
      + string.slice(of: text, from: exponent, to: string.length(of: text))
  }
}

function llvmFloatExponent(text: String, index: Int): Int {
  if (index >= string.length(of: text)) {
    return -1
  } else if (util.charAt(s: text, i: index) == "e"
    || util.charAt(s: text, i: index) == "E") {
    return index
  } else {
    return llvmFloatExponent(
      text: text,
      index: match index + 1 {
        Ok(next) => next,
        Err(_) => string.length(of: text),
      },
    )
  }
}

function llvmFloatHasDot(text: String, index: Int, end: Int): Pred {
  if (index >= end) {
    return No
  } else if (util.charAt(s: text, i: index) == ".") {
    return Yes
  } else {
    return llvmFloatHasDot(
      text: text,
      index: match index + 1 { Ok(next) => next, Err(_) => end },
      end: end,
    )
  }
}

function emitExprNode(
  e: Expr,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt, position: ExprPosition): =LlvmER {
  return match e {
    EInt(value: value, span: _) => LlvmER(st: st, val: llvmIntValue(value: value)),
    EFloat(value: text, span: _) => LlvmER(st: st, val: llvmFloatValue(text: text)),
    EBool(value: value, span: _) => LlvmER(st: st, val: llvmBoolValue(value: value)),
    EStr(value: v, span: _) => emitStringLiteral(value: v, st: st),
    ETemplate(tag: tag, head: head, interpolations: interpolations, span: span) => match tag {
      None => emitTemplate(
        head: head,
        interpolations: interpolations,
        prefix: prefix,
        aliases: aliases,
        st: st,
      ),
      Some(callee) => emitExpr(
        e: EPipe(
          op: PipeNormal,
          subject: templatePartsExpr(head: head, interpolations: interpolations, span: span),
          stage: ECall(
            callee: callee,
            args: [LabeledValue(label: Some("holes"), value: EList(
              items: list.map(over: interpolations, transform: (item: TemplateInterpolation) => item.value),
              span: span,
            ))],
            span: span,
          ),
          span: span,
        ),
        prefix: prefix,
        aliases: aliases,
        st: st, position: position),
    },
    EVar(name: name, span: _) => emitVar(
      name: name,
      prefix: prefix,
      aliases: aliases,
      st: st,
    ),
    ECall(callee: callee, args: args, span: _) =>
      emitCall(
        callee: callee,
        args: args,
        prefix: prefix,
        aliases: aliases,
        st: st, position: position),
    EBinary(op: OpCoalesce, left: left, right: right, span: _) =>
      emitCoalesce(left: left, right: right, prefix: prefix, aliases: aliases, st: st, position: position),
    EBinary(op: OpAnd, left: left, right: right, span: _) => emitLogical(
      left: left,
      right: right,
      evaluateRightWhen: true,
      shortcut: false,
      prefix: prefix,
      aliases: aliases,
      st: st,
    ),
    EBinary(op: OpOr, left: left, right: right, span: _) => emitLogical(
      left: left,
      right: right,
      evaluateRightWhen: false,
      shortcut: true,
      prefix: prefix,
      aliases: aliases,
      st: st,
    ),
    EBinary(op: op, left: left, right: right, span: _) => {
      let LlvmER(=leftSt, leftVal) = emitExprBefore(e: left, later: usesOf(items: [right]), prefix: prefix, aliases: aliases, st: st)
      let LlvmER(=rightSt, rightVal) = emitExpr(e: right, prefix: prefix, aliases: aliases, st: leftSt, position: ValuePosition)
      produce match scalarPredicate(op: op, left: valueScalar(value: leftVal), right: valueScalar(value: rightVal)) {
        Some(predicate) => emitScalarComparison(predicate: predicate, left: leftVal, right: rightVal, st: rightSt),
        None => match binRt(op: op) {
          None => emitBad(st: rightSt),
          Some(rt) => {
            let EmitSt(=st1Code, st1Meta) = rightSt
            let t = scalarRegister(
              scalar: emitsCheckedArithmetic(op: op) == Yes ? UnknownValue : StaticBool,
              register: reservedTemp(meta: st1Meta, offset: 0),
            )
            let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
            let =st2 = appendCode(
              st: st1,
              line: "  " + t + " = call %UnoVal @" + rt + "(%UnoVal " + leftVal + ", %UnoVal "
                + rightVal + ")\n",
            )
            produce LlvmER(st: releaseValues(values: [leftVal, rightVal], st: st2), val: t)
          },
        },
      }
    },
    EUnary(op: op, operand: operand, span: _) => {
      produce match op {
        UNeg => match operand {
          EInt(value: value, span: span) => match 0 - value {
            Ok(negative) => emitExpr(
              e: EInt(value: negative, span: span),
              prefix: prefix,
              aliases: aliases,
              st: st, position: ValuePosition),
            Err(_) => emitBad(st: st),
          },
          EFloat(value: value, span: span) => emitExpr(
            e: EFloat(value: "-" + value, span: span),
            prefix: prefix,
            aliases: aliases,
            st: st, position: ValuePosition),
          _ => emitNegation(
            operand: operand,
            prefix: prefix,
            aliases: aliases,
            st: st,
          ),
        },
        UNot => {
          let LlvmER(=operandSt, operandVal) = emitExpr(e: operand, prefix: prefix, aliases: aliases, st: st, position: ValuePosition)
          let EmitSt(=notCode, notMeta) = operandSt
          let truth = reservedTemp(meta: notMeta, offset: 0)
          let inverted = reservedTemp(meta: notMeta, offset: 1)
          produce emitBoolBit(bit: inverted, st: appendCode(
            st: reserveTemps(code: notCode, meta: notMeta, count: 2),
            line: truthIr(bit: truth, value: operandVal)
              + "  " + inverted + " = xor i1 " + truth + ", true\n",
          ))
        },
        UBorrow => {
          let LlvmER(=ownerSt, ownerVal) = emitExpr(e: operand, prefix: prefix, aliases: aliases, st: st, position: ValuePosition)
          let EmitSt(=st2Code, st2Meta) = ownerSt
          let address = reservedTemp(meta: st2Meta, offset: 0)
          let value = reservedTemp(meta: st2Meta, offset: 1)
          let =st2 = reserveTemps(code: st2Code, meta: st2Meta, count: 2)
          let =emitted = appendCode(
            st: st2,
            line: "  " + address + " = call i64 @uno_extern_borrow_address(%UnoVal "
              + ownerVal + ")\n"
              + "  " + value + " = call %UnoVal @uno_v_int(i64 " + address + ")\n",
          )
          produce LlvmER(
            st: bindOwnedLocal(st: emitted, name: None, val: ownerVal),
            val: value,
          )
        },
      }
    },
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => {
      let LlvmER(=ownerSt, ownerVal) = emitExprBefore(e: storage, later: usesOf(items: [offset]), prefix: prefix, aliases: aliases, st: st)
      let LlvmER(=distanceSt, distanceVal) = emitExpr(e: offset, prefix: prefix, aliases: aliases, st: ownerSt, position: ValuePosition)
      let EmitSt(=st4Code, st4Meta) = distanceSt
      let byteOffset = reservedTemp(meta: st4Meta, offset: 0)
      let advanced = reservedTemp(meta: st4Meta, offset: 1)
      let value = reservedTemp(meta: st4Meta, offset: 2)
      let =st4 = reserveTemps(code: st4Code, meta: st4Meta, count: 3)
      let =emitted = appendCode(
        st: st4,
        line: "  " + byteOffset + " = call i64 @uno_as_int(%UnoVal " + distanceVal + ")\n"
          + "  " + advanced + " = call i64 @uno_extern_borrow_address_at(%UnoVal "
          + ownerVal + ", i64 " + byteOffset + ")\n"
          + "  " + value + " = call %UnoVal @uno_v_int(i64 " + advanced + ")\n",
      )
      produce LlvmER(
        st: bindOwnedLocal(st: releaseValues(values: [distanceVal], st: emitted), name: None, val: ownerVal),
        val: value,
      )
    },
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) =>
      emitIf(
        cond: cond,
        thenItems: thenItems,
        elseItems: elseItems,
        prefix: prefix,
        aliases: aliases,
        st: st, position: position),
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) =>
      emitIf(
        cond: cond,
        thenItems: [thenExpr],
        elseItems: [elseExpr],
        prefix: prefix,
        aliases: aliases,
        st: st, position: position),
    EMatch(scrut: scrut, arms: arms, span: _) =>
      emitMatch(
        scrut: scrut,
        arms: arms,
        prefix: prefix,
        aliases: aliases,
        st: st, position: position),
    EBlock(items: items, span: _) => {
      let EmitSt(=blockStCode, blockStMeta) = st
      let =blockSt = EmitSt(code: blockStCode, meta: blockStMeta)
      let localsBefore = blockStMeta.locals
      let LlvmER(=resultSt, resultVal) = emitValueRegion(items: items, prefix: prefix, aliases: aliases, st: blockSt, position: position)
      produce LlvmER(
        st: restoreLocals(st: resultSt, locals: localsBefore),
        val: resultVal,
      )
    },
    ELet(name: name, linear: _, ty: ty, value: value, span: _) => {
      let LlvmER(=evaluatedSt, evaluatedVal) = emitExpr(e: value, prefix: prefix, aliases: aliases, st: st, position: ValuePosition)
      let LlvmER(=valueSt, valueVal) = emitDeclaredView(value: evaluatedVal, declared: annotatedType(ty: ty, prefix: prefix, aliases: aliases), st: evaluatedSt)
      let =st1 = bindLocal(st: valueSt, name: name, val: valueVal)
      produce LlvmER(st: st1, val: llvmUnitValue(seed: 0))
    },
    ELetPattern(pat: pat, value: value, span: _) => {
      let LlvmER(=valueSt, valueVal) = emitExpr(e: value, prefix: prefix, aliases: aliases, st: st, position: ValuePosition)
      produce LlvmER(
        st: emitOwnedPatBinds(pat: pat, scr: valueVal, later: noUses(), st: valueSt),
        // Pattern `let` is a statement expression. Its result is unit rather
        // than a second owner aliased with the bound slots.
        val: llvmUnitValue(seed: 0),
      )
    },
    EList(items: items, span: _) => emitList(items: items, prefix: prefix, aliases: aliases, st: st),
    EField(base: base, name: name, span: _) => {
      produce match base {
        EVar(name: moduleName, span: _) => {
          let EmitSt(=fieldStCode, fieldStMeta) = st
          let =fieldSt = EmitSt(code: fieldStCode, meta: fieldStMeta)
          let fieldLocals = fieldStMeta.locals
          let fieldSigs = fieldStMeta.sigs
          produce if (isLocalBound(locals: fieldLocals, name: rsIdent(name: moduleName)) == Yes) {
            produce emitRecordField(base: base, name: name, prefix: prefix, aliases: aliases, st: fieldSt)
          } else {
            produce match lookupAlias(aliases: aliases, name: moduleName) {
            Some(modulePrefix) => {
              let mangled = modulePrefix + "_" + rsIdent(name: name)
              produce match lookupSig(sigs: fieldSigs, mangled: mangled) {
              Some(params) => emitDirectFunctionValue(
                mangled: mangled,
                arity: match list.length(of: params) { Ok(value) => value, Err(_) => 0 },
                st: fieldSt,
              ),
              None => {
                produce emitModuleValue(prefix: modulePrefix, name: rsIdent(name: name), st: fieldSt)
              },
            }
            },
            None => emitRecordField(base: base, name: name, prefix: prefix, aliases: aliases, st: fieldSt),
            }
          }
        },
        _ => emitRecordField(base: base, name: name, prefix: prefix, aliases: aliases, st: st),
      }
    },
    EOptionalField(base: base, name: name, span: _) => {
      let LlvmER(=baseSt, baseVal) = emitExpr(e: base, prefix: prefix, aliases: aliases, st: st, position: ValuePosition)
      let =st1 = internStr(st: baseSt, s: name)
      let EmitSt(=st1aCode, st1aMeta) = st1
      let =st1a = EmitSt(code: st1aCode, meta: st1aMeta)
      let strs = st1aMeta.strs
      let id = strId(strs: strs, s: name)
      let EmitSt(=st2Code, st2Meta) = st1a
      let t = reservedTemp(meta: st2Meta, offset: 0)
      let =st2 = reserveTemps(code: st2Code, meta: st2Meta, count: 1)
      let =st3 = appendCode(
        st: st2,
        line: "  " + t + " = call %UnoVal @uno_optional_field(%UnoVal " + baseVal
          + ", ptr @.str." + util.intToString(n: id) + ")\n"
          + releaseValuesIr(values: [baseVal]),
      )
      produce LlvmER(st: st3, val: t)
    },
    EIndex(base: base, index: index, span: _) => {
      let LlvmER(=baseSt, baseVal) = emitExprBefore(e: base, later: usesOf(items: [index]), prefix: prefix, aliases: aliases, st: st)
      let LlvmER(=indexSt, indexVal) = emitExpr(e: index, prefix: prefix, aliases: aliases, st: baseSt, position: ValuePosition)
      produce emitRuntime2(rt: "uno_index_get", args: [baseVal, indexVal], st: indexSt)
    },
    EPipe(op: op, subject: subject, stage: stage, span: _) => match op {
      PipeNormal => emitPipeStage(
        subject: subject,
        stage: stage,
        prefix: prefix,
        aliases: aliases,
        st: st, position: position),
      PipeOptional => emitOptionalPipe(
        subject: subject,
        stage: stage,
        prefix: prefix,
        aliases: aliases,
        st: st,
      ),
    },
    ETry(inner: inner, span: _) => match inner {
      EBinary(op: op, left: left, right: right, span: _) if emitsCheckedArithmetic(op: op) == Yes =>
        emitScalarTry(outcome: emitCheckedArithmetic(op: op, left: left, right: right, needError: true, prefix: prefix, aliases: aliases, st: st)),
      _ => emitWrappedTry(inner: inner, prefix: prefix, aliases: aliases, st: st),
    },
    // POSIX Uno tasks are direct values (the old Rust backend also
    // lowered await as identity); preserving the node still matters to JS,
    // formatting, checking, and editor analysis.
    EAwait(inner: inner, span: _) => emitExpr(
      e: inner,
      prefix: prefix,
      aliases: aliases,
      st: st, position: position),
    EReturn(inner: inner, span: _) => emitExpr(e: inner, prefix: prefix, aliases: aliases, st: st, position: ReturnPosition),
    EProduce(inner: inner, span: _) => {
      produce emitExpr(e: inner, prefix: prefix, aliases: aliases, st: st, position: position)
    },
    EPanic(inner: inner, span: _) => {
      let LlvmER(=messageSt, messageVal) = emitExpr(e: inner, prefix: prefix, aliases: aliases, st: st, position: ValuePosition)
      let =st1 = appendCode(
        st: messageSt,
        line: "  call void @uno_panic_val(%UnoVal " + messageVal + ")\n  unreachable\n",
      )
      produce LlvmER(st: markFnDone(st: st1), val: "%zero_val")
    },
    EInspect(inner: inner, span: _) => {
      let LlvmER(=valueSt, valueVal) = emitExpr(e: inner, prefix: prefix, aliases: aliases, st: st, position: ValuePosition)
      let EmitSt(=st1Code, st1Meta) = valueSt
      let out = reservedTemp(meta: st1Meta, offset: 0)
      let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
      let =st2 = appendCode(
        st: st1,
        line: "  " + out + " = call %UnoVal @uno_inspect(%UnoVal " + valueVal + ")\n"
          + releaseValuesIr(values: [valueVal]),
      )
      produce LlvmER(st: st2, val: out)
    },
    ELambda(params: params, body: body, span: span) => emitLambda(
      params: params,
      body: body,
      span: span,
      prefix: prefix,
      aliases: aliases,
      st: st,
    ),
    ERecord(fields: fields, span: _) =>
      emitNamedRecord(constructor: "", fields: fields, prefix: prefix, aliases: aliases, st: st),
    EDict(entries: entries, span: _) => emitDictLiteral(
      entries: entries,
      prefix: prefix,
      aliases: aliases,
      st: st,
    ),
  }
}

/// The integer comparison that decides `op` when both operands are proven
/// Int, or both proven Bool under equality.
function scalarPredicate(op: BinOp, left: StaticType, right: StaticType): Option<String> {
  if (left != right || (left != StaticInt && left != StaticBool)) {
    return None
  }
  return match op {
    OpEq => Some("eq"),
    OpNe => Some("ne"),
    OpLt => left == StaticInt ? Some("slt") : None,
    OpLe => left == StaticInt ? Some("sle") : None,
    OpGt => left == StaticInt ? Some("sgt") : None,
    OpGe => left == StaticInt ? Some("sge") : None,
    _ => None,
  }
}

function emitScalarComparison(predicate: String, left: String, right: String, st: =EmitSt): =LlvmER {
  let EmitSt(=code, meta) = st
  let leftWord = reservedTemp(meta: meta, offset: 0)
  let rightWord = reservedTemp(meta: meta, offset: 1)
  let bit = reservedTemp(meta: meta, offset: 2)
  return emitBoolBit(bit: bit, st: appendCode(
    st: reserveTemps(code: code, meta: meta, count: 3),
    line: "  " + leftWord + " = extractvalue %UnoVal " + left + ", 1\n"
      + "  " + rightWord + " = extractvalue %UnoVal " + right + ", 1\n"
      + "  " + bit + " = icmp " + predicate + " i64 " + leftWord + ", " + rightWord + "\n",
  ))
}

function emitWrappedTry(inner: Expr, prefix: String, aliases: List<Alias>, st: =EmitSt): =LlvmER {
  let LlvmER(=innerSt, innerVal) = emitExpr(e: inner, prefix: prefix, aliases: aliases, st: st, position: ValuePosition)
  let EmitSt(=code, meta) = innerSt
  if (meta.fnDone == Yes) {
    return LlvmER(st: EmitSt(code: code, meta: meta), val: innerVal)
  }
  let isOk = reservedTemp(meta: meta, offset: 0)
  let tag = reservedTemp(meta: meta, offset: 1)
  let payload = reservedTemp(meta: meta, offset: 2)
  let id = util.intToString(n: meta.tmp)
  let okL = "try.ok." + id
  let errL = "try.err." + id
  let =reserved = reserveTemps(code: code, meta: meta, count: 3)
  return LlvmER(
    st: appendCode(st: reserved, line: "  " + tag + " = call i64 @uno_arc_wrapper_semantic_tag(%UnoVal " + innerVal + ")\n"
      + "  " + isOk + " = icmp eq i64 " + tag + ", 6\n"
      + "  br i1 " + isOk + ", label %" + okL + ", label %" + errL + "\n"
      + errL + ":\n" + releaseLocalValuesIr(locals: meta.locals) + "  ret %UnoVal " + innerVal + "\n"
      + okL + ":\n"
      + "  " + payload + " = call %UnoVal @uno_arc_wrapper_project(%UnoVal " + innerVal + ")\n"
      + releaseValuesIr(values: [innerVal])),
    val: payload,
  )
}

function emitNegation(
  operand: Expr,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
): =LlvmER {
  let LlvmER(=emittedSt, emittedVal) = emitExpr(e: operand, prefix: prefix, aliases: aliases, st: st, position: ValuePosition)
  let EmitSt(=st1Code, st1Meta) = emittedSt
  let result = reservedTemp(meta: st1Meta, offset: 0)
  let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
  let =st2 = appendCode(
    st: st1,
    line: "  " + result + " = call %UnoVal @uno_rt_neg(%UnoVal "
      + emittedVal + ")\n",
  )
  return LlvmER(st: releaseValues(values: [emittedVal], st: st2), val: result)
}

function emitRecordField(
  base: Expr,
  name: String,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
): =LlvmER {
  let BorrowedRead(=fieldSt, value, owners) = emitBorrowedField(base: base, name: name, prefix: prefix, aliases: aliases, st: st)
  return if (owners == [value]) {
    produce LlvmER(st: fieldSt, val: value)
  } else {
    produce LlvmER(st: appendCode(st: fieldSt, line: retainValuesIr(values: [value]) + releaseValuesIr(values: owners)), val: value)
  }
}

/// A value that stays readable until its reader releases `owners`. A value kept
/// alive by a local slot has none.
type =BorrowedRead = BorrowedRead(st: =EmitSt, val: String, owners: List<String>)

/// Read `base.name` without touching the counts of the values along the path.
function emitBorrowedField(base: Expr, name: String, prefix: String, aliases: List<Alias>, st: =EmitSt): =BorrowedRead {
  let BorrowedRead(=baseSt, baseVal, owners) = emitBorrowedBase(e: base, prefix: prefix, aliases: aliases, st: st)
  let EmitSt(=code, meta) = baseSt
  let register = reservedTemp(meta: meta, offset: 0)
  return match staticField(value: baseVal, name: name, sigs: meta.sigs) {
    Some(StaticField(index, scalar)) => {
      let child = viewRegister(scalar: scalar, register: register)
      let LlvmER(=typedSt, typedVal) = emitScalarView(value: child, scalar: scalar, st: appendCode(
        st: reserveTemps(code: code, meta: meta, count: 1),
        line: namedFieldIr(result: child, value: baseVal, index: index),
      ))
      produce BorrowedRead(st: typedSt, val: typedVal, owners: owners)
    },
    None => {
      let =named = internStr(st: EmitSt(code: code, meta: meta), s: name)
      let EmitSt(=namedCode, namedMeta) = named
      let id = util.intToString(n: strId(strs: namedMeta.strs, s: name))
      let =projected = appendCode(
        st: reserveTemps(code: namedCode, meta: namedMeta, count: 1),
        line: "  " + register + " = call %UnoVal @" + if (name == "value") {
          produce "uno_project_transparent_value(%UnoVal " + baseVal + ", ptr @.str." + id + ")\n"
        } else if (fieldCacheEligible(name: name) == Yes) {
          produce "uno_field_cached(%UnoVal " + baseVal + ", ptr @.str." + id
            + ", i64 " + util.intToString(n: string.utf8ByteLength(of: name))
            + ", ptr @.fic." + id + ")\n"
        } else {
          produce "uno_field(%UnoVal " + baseVal + ", ptr @.str." + id + ")\n"
        }
          + releaseValuesIr(values: owners),
      )
      produce BorrowedRead(st: projected, val: register, owners: [register])
    },
  }
}

/// A local that is read again later keeps its value while a field is read.
function emitBorrowedBase(e: Expr, prefix: String, aliases: List<Alias>, st: =EmitSt): =BorrowedRead {
  let EmitSt(=code, meta) = st
  let =input = EmitSt(code: code, meta: meta)
  return match e {
    EVar(name: name, span: _) => match lookupLocalRead(locals: meta.locals, name: rsIdent(name: name)) {
      Some(LocalRead(LocalSlot(slot, scalar), false)) => {
        let EmitSt(=slotCode, slotMeta) = input
        let register = scalarRegister(scalar: scalar, register: reservedTemp(meta: slotMeta, offset: 0))
        produce BorrowedRead(st: appendCode(
          st: reserveTemps(code: slotCode, meta: slotMeta, count: 1),
          line: "  " + register + " = load %UnoVal, ptr " + slot + "\n",
        ), val: register, owners: [])
      },
      _ => emitOwnedBase(e: e, prefix: prefix, aliases: aliases, st: input),
    },
    EField(base: base, name: name, span: _) => match base {
      // A module's name is not a value, so `emitExpr` resolves the member.
      EVar(name: owner, span: _) => if (isLocalBound(locals: meta.locals, name: rsIdent(name: owner)) == Yes) {
        produce emitBorrowedField(base: base, name: name, prefix: prefix, aliases: aliases, st: input)
      } else {
        produce emitOwnedBase(e: e, prefix: prefix, aliases: aliases, st: input)
      },
      _ => emitBorrowedField(base: base, name: name, prefix: prefix, aliases: aliases, st: input),
    },
    _ => emitOwnedBase(e: e, prefix: prefix, aliases: aliases, st: input),
  }
}

function emitOwnedBase(e: Expr, prefix: String, aliases: List<Alias>, st: =EmitSt): =BorrowedRead {
  let LlvmER(=owned, value) = emitExpr(e: e, prefix: prefix, aliases: aliases, st: st, position: ValuePosition)
  return BorrowedRead(st: owned, val: value, owners: [value])
}

/// Load the field at a position the type of `value` proves, without retaining it.
function namedFieldIr(result: String, value: String, index: Int): String {
  return "  " + result + " = call %UnoVal @uno_named_field_at(%UnoVal " + value + ", i64 " + util.intToString(n: index) + ")\n"
}

/// Labels that get a companion `@.fic.N` slot-hint global next to their
/// `@.str.N` constant. Emission of the global and its use share this predicate.
function fieldCacheEligible(name: String): Pred {
  let blen = string.utf8ByteLength(of: name)
  return if (blen > 0 && blen <= 64 && blen == string.length(of: name)) { produce Yes } else { produce No }
}

/// Immortal object emitted next to every ASCII `@.str.N` constant.
function llvmStringObject(id: Int): String {
  return "{ i64 13, i64 ptrtoint (ptr @.str.obj." + util.intToString(n: id) + " to i64) }"
}

function emitStringLiteral(value: String, st: =EmitSt): =LlvmER {
  let =st1 = internStr(st: st, s: value)
  let EmitSt(=st1aCode, st1aMeta) = st1
  let =st1a = EmitSt(code: st1aCode, meta: st1aMeta)
  let strs = st1aMeta.strs
  let id = strId(strs: strs, s: value)
  let blen = string.utf8ByteLength(of: value)
  let cplen = string.length(of: value)
  if (blen == cplen) {
    return LlvmER(
      st: st1a,
      val: llvmStringObject(id: id),
    )
  }
  let EmitSt(=st2Code, st2Meta) = st1a
  let out = reservedTemp(meta: st2Meta, offset: 0)
  let =st2 = reserveTemps(code: st2Code, meta: st2Meta, count: 1)
  let =st3 = appendCode(
    st: st2,
    line: "  " + out + " = call %UnoVal @uno_v_str(ptr @.str." + util.intToString(n: id)
      + ", i64 " + util.intToString(n: blen) + ")\n",
  )
  return LlvmER(st: st3, val: out)
}

function templatePartsExpr(head: String, interpolations: List<TemplateInterpolation>, span: Span): Expr {
  return EList(items: list.prepend(
    item: EStr(value: head, span: span),
    onto: list.map(over: interpolations, transform: (item: TemplateInterpolation) => EStr(value: item.followingText, span: span)),
  ), span: span)
}

function emitTemplate(
  head: String,
  interpolations: List<TemplateInterpolation>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
): =LlvmER {
  let LlvmER(=firstSt, firstVal) = emitStringLiteral(value: head, st: st)
  return emitTemplateRest(
        interpolations: sequencedValues(items: interpolations, values: (item: TemplateInterpolation) => [item.value], last: noUses()),
        prefix: prefix,
        aliases: aliases,
        st: firstSt,
        acc: firstVal,
      )
}

function emitTemplateRest(
  interpolations: List<Sequenced<TemplateInterpolation>>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
  acc: String,
): =LlvmER {
  return match interpolations {
    [] => LlvmER(st: st, val: acc),
    [Sequenced(item, later), ...rest] => {
        let LlvmER(=holeSt, holeVal) = emitExprBefore(
          e: item.value,
          later: later,
          prefix: prefix,
          aliases: aliases,
          st: st)
        let EmitSt(=st1Code, st1Meta) = holeSt
        let renderedHole = reservedTemp(meta: st1Meta, offset: 0)
        let withHole = reservedTemp(meta: st1Meta, offset: 1)
        let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 2)
        let =st2 = appendCode(
          st: st1,
          line: "  " + renderedHole + " = call %UnoVal @uno_template_string(%UnoVal "
            + holeVal + ")\n"
            + releaseValuesIr(values: [holeVal])
            + "  " + withHole + " = call %UnoVal @uno_string_concat(%UnoVal " + acc
            + ", %UnoVal " + renderedHole + ")\n"
            + releaseValuesIr(values: [acc])
            + "  call void @uno_arc_release_fast(%UnoVal " + renderedHole + ")\n",
        )
        let LlvmER(=textSt, textVal) = emitStringLiteral(value: item.followingText, st: st2)
        let EmitSt(=st3Code, st3Meta) = textSt
        let withText = reservedTemp(meta: st3Meta, offset: 0)
        let =st3 = reserveTemps(code: st3Code, meta: st3Meta, count: 1)
        let =st4 = appendCode(
          st: st3,
          line: "  " + withText + " = call %UnoVal @uno_string_concat(%UnoVal " + withHole
            + ", %UnoVal " + textVal + ")\n"
            + "  call void @uno_arc_release_fast(%UnoVal " + withHole + ")\n"
            + releaseValuesIr(values: [textVal]),
        )
        produce emitTemplateRest(
          interpolations: rest,
          prefix: prefix,
          aliases: aliases,
          st: st4,
          acc: withText,
        )
    },
  }
}

/// Lambda → a borrowed C wrapper and an owning tail body at its checked arity.
/// Code always takes `%env` first (list of free outer locals), then user args.
/// Free names are those the body reads that resolve to locals still in scope,
/// excluding lambda parameters — true capturing closures.
function emitLambda(
  params: List<Param>,
  body: Expr,
  span: Span,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
): =LlvmER {
  let arity = match list.length(of: params) {
    Ok(v) => v,
    Err(_) => panic("native lambda arity overflow"),
  }

    let EmitSt(=parentCode, parentMeta) = st
    let EmitMeta(
      parentTmp, parentStrs, parentEntryMain, parentHasMain,
      parentLocals, parentEntryAt, parentEntryAllocas,
      parentFnDone, parentSigs, parentPendingFns, parentSlotScalars,
    ) = parentMeta
    let childTmp = match parentTmp + 1 { Ok(v) => v, Err(_) => parentTmp }
    let id = util.intToString(n: parentTmp)
    // The lexical source offset is stable and unique within a module. Function
    // header length is not: two same-shaped functions can have equal entryAt
    // values when modules are emitted independently, which redefined symbols.
    let lamName = "lam." + prefix + "." + util.intToString(n: span.start) + "." + id
    let frees = capturedLocals(locals: parentLocals, reads: usesOf(items: [ELambda(params: params, body: body, span: span)]).reads, acc: [])
    let paramList = emitLamParamList(params: params)
    let registers = list.prepend(item: "%env", onto: parameterRegisters(params: params, index: 0, reversed: []))
    let wrapper = borrowedFunctionWrapper(mangled: lamName, entry: closureEntry(mangled: lamName, registers: registers), parameters: paramList, registers: registers)
    let header = "define " + wrapper + "define hidden tailcc %UnoVal @" + owningFunctionName(mangled: lamName) + "(" + paramList + ") {\nentry:\n"
      + llvmUnitBinding(name: "%zero_val")
    let =lambdaCode = appendBuilder(
      builder: textBuilder.create(
        maximumBytes: 9007199254740990,
        firstAllocationBytes: 4096,
      ),
      text: header,
    )
    let Measured(=measuredLambdaCode, lambdaEntryAt) = textBuilder.measure(builder: lambdaCode)
    let =stEntry = packState(
      code: measuredLambdaCode,
      tmp: childTmp,
      strs: parentStrs,
      entryMain: parentEntryMain,
      hasMain: parentHasMain,
      locals: functionLocals(body: [body], result: TaggedWord),
      entryAt: lambdaEntryAt,
      entryAllocas: "",
      fnDone: No,
      sigs: parentSigs,
      // The body continues the parent's queue so that a function reference
      // sees every adapter already queued, instead of defining it again.
      pendingFns: parentPendingFns,
      slotScalars: [],
    )
    let =envOwned = bindOwnedLocal(st: stEntry, name: None, val: "%env")
    let =stCap = emitCaptureBinds(frees: frees, outer: parentLocals, st: envOwned, i: 0)
    let =stB = emitParamBindsSt(params: params, words: [], prefix: prefix, aliases: aliases, i: 0, st: stCap)
    let LlvmER(=bodySt, bodyVal) = match body {
      EBlock(items: items, span: _) =>
        emitValueRegion(items: items, prefix: prefix, aliases: aliases, st: stB, position: ReturnPosition),
      _ => emitExpr(e: body, prefix: prefix, aliases: aliases, st: stB, position: ReturnPosition),
    }
    let EmitSt(=bodySt1Code, bodySt1Meta) = bodySt
    let =bodySt1 = EmitSt(code: bodySt1Code, meta: bodySt1Meta)
    let bodyLocals = bodySt1Meta.locals
    let bodyDone = bodySt1Meta.fnDone
    let =closed = if (bodyDone == Yes) {
      produce appendCode(st: bodySt1, line: "}\n\n")
    } else {
      let =released = releaseLocalsTo(current: bodyLocals, keepCount: 0, st: bodySt1)
      produce appendCode(st: released, line: "  ret %UnoVal " + bodyVal + "\n}\n\n")
    }
    let =flushed = flushEntryAllocas(st: closed)
    let EmitSt(=finishedLambdaCode, finishedMeta) = flushed
    let EmitMeta(finishedTmp, finishedStrs, _, _, _, _, _, _, _, childPendingFns, _) = finishedMeta
    let lambdaText = textBuilder.finish(builder: finishedLambdaCode)
    // Parent keeps original code; lambda body goes to pendingFns.
    let =stP = packState(
      code: parentCode,
      tmp: finishedTmp,
      strs: finishedStrs,
      entryMain: parentEntryMain,
      hasMain: parentHasMain,
      locals: parentLocals,
      entryAt: parentEntryAt,
      entryAllocas: parentEntryAllocas,
      fnDone: parentFnDone,
      sigs: parentSigs,
      // A lambda body may itself create closures. Their definitions live in
      // the child state's pending queue, which extends the parent's, and must
      // be kept alongside the immediate lambda definition; dropping them left
      // valid function boxes pointing at undefined LLVM symbols.
      pendingFns: childPendingFns + lambdaText,
      slotScalars: parentSlotScalars,
    )
    let LlvmER(=envSt, envVal) = emitEnvList(names: frees, st: stP)
    let EmitSt(=envSt1Code, envSt1Meta) = envSt
    let =envSt1 = EmitSt(code: envSt1Code, meta: envSt1Meta)
    let envTmp = envSt1Meta.tmp
    let =st1 = fresh(st: envSt1)
    let t = tmpName(tmp: envTmp)
    let nFree = match list.length(of: frees) {
      Ok(v) => v,
      Err(_) => 0,
    }
    let boxLine = if (nFree == 0) {
      produce "  " + t + " = call %UnoVal @uno_v_fn_tail(ptr @" + lamName + ", ptr @" + owningFunctionName(mangled: lamName) + ", i64 "
        + util.intToString(n: arity) + ")\n"
    } else {
      produce "  " + t + " = call %UnoVal @uno_v_fn_env_tail(ptr @" + lamName + ", ptr @" + owningFunctionName(mangled: lamName) + ", i64 "
        + util.intToString(n: arity) + ", %UnoVal " + envVal + ")\n"
    }
    let =st2 = appendCode(
      st: st1,
      line: boxLine + "  call void @uno_arc_release_fast(%UnoVal " + envVal + ")\n",
    )
    return LlvmER(st: st2, val: t)
}

function emitLamParamList(params: List<Param>): String {
  let rest = emitParamList(params: params, i: 0, acc: "")
  if (rest == "") {
    return "%UnoVal %env"
  } else {
    return "%UnoVal %env, " + rest
  }
}

function paramNameList(params: List<Param>, acc: List<String>): List<String> {
  return match params {
    [] => acc,
    [p, ...rest] => paramNameList(
      params: rest,
      acc: list.append(item: rsIdent(name: p.name), onto: acc),
    ),
  }
}

function addUnique(name: String, acc: List<String>): List<String> {
  if (nameInList(name: name, xs: acc) == Yes) {
    return acc
  } else {
    return list.append(item: name, onto: acc)
  }
}

/// The locals in scope that `reads` names, each once.
function capturedLocals(locals: List<Local>, reads: NameSet, acc: List<String>): List<String> {
  return match locals {
    [] => acc,
    [NamedLocal(name: name, binding: _, lifetime: _), ...rest] => capturedLocals(
      locals: rest,
      reads: reads,
      acc: if (nameSetHas(set: reads, name: name) == Yes) { produce addUnique(name: name, acc: acc) } else { produce acc },
    ),
    [_, ...rest] => capturedLocals(locals: rest, reads: reads, acc: acc),
  }
}

function patternBinds(p: Pattern, acc: List<String>): List<String> {
  return match p {
    PWild => acc,
    PBind(name: name, linear: _) => list.append(item: rsIdent(name: name), onto: acc),
    PAlias(pattern: pattern, name: name) => patternBinds(p: pattern, acc: list.append(item: rsIdent(name: name), onto: acc)),
    PLitInt(value: _) => acc,
    PLitStr(value: _) => acc,
    PLitBool(value: _) => acc,
    PLitVoid => acc,
    PCtor(name: name, args: _) => panic("unresolved constructor pattern reached native capture analysis: " + name),
    PResolvedCtor(resolved: resolved) => resolvedPatternBinds(fields: ast.resolvedConstructorFields(resolved: resolved), acc: acc),
    PList(items: items, rest: rest) => {
      let acc1 = patternBindsList(ps: items, acc: acc)
      produce match rest {
        None => acc1,
        Some(n) => list.append(item: rsIdent(name: n), onto: acc1),
      }
    },
  }
}

function patternBindsList(ps: List<Pattern>, acc: List<String>): List<String> {
  return match ps {
    [] => acc,
    [p, ...rest] => patternBindsList(ps: rest, acc: patternBinds(p: p, acc: acc)),
  }
}

function resolvedPatternBinds(fields: List<ConstructorPatternField>, acc: List<String>): List<String> {
  return match fields {
    [] => acc,
    [field, ...rest] => resolvedPatternBinds(fields: rest, acc: patternBinds(p: field.pattern, acc: acc)),
  }
}

/// Unpack captured env list into local slots at lambda entry.
function emitCaptureBinds(frees: List<String>, outer: List<Local>, st: =EmitSt, i: Int): =EmitSt {
  return match frees {
    [] => st,
    [name, ...rest] => {
      let EmitSt(=st1Code, st1Meta) = st
      let t = reservedTemp(meta: st1Meta, offset: 0)
      let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
      let =st2 = appendCode(
        st: st1,
        line: "  " + t + " = call %UnoVal @uno_list_get(%UnoVal %env, i64 "
          + util.intToString(n: i) + ")\n",
      )
      let LlvmER(=typedSt, typedVal) = emitScalarView(value: t, scalar: match lookupLocalSlot(locals: outer, name: name) {
        None => UnknownValue,
        Some(captured) => captured.scalar,
      }, st: st2)
      let =st3 = bindLocal(st: typedSt, name: name, val: typedVal)
      produce emitCaptureBinds(
        frees: rest,
        outer: outer,
        st: st3,
        i: match i + 1 {
          Ok(v) => v,
          Err(_) => i,
        },
      )
    },
  }
}

/// Pack outer local values into an env list for `uno_v_fn_env`.
function emitEnvList(names: List<String>, st: =EmitSt): =LlvmER {
  let n = match list.length(of: names) {
    Ok(v) => v,
    Err(_) => 0,
  }
  if (n == 0) {
    let EmitSt(=st1Code, st1Meta) = st
    let t = reservedTemp(meta: st1Meta, offset: 0)
    let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
    let =st2 = appendCode(
      st: st1,
      line: "  " + t + " = call %UnoVal @uno_v_list(ptr null, i64 0)\n",
    )
    return LlvmER(st: st2, val: t)
  } else {
    let EmitSt(=st1Code, st1Meta) = st
    let arr = reservedTemp(meta: st1Meta, offset: 0)
    let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
    let =st2 = allocateFrameSlot(slot: arr, storage: "[" + util.intToString(n: n) + " x %UnoVal]", st: st1)
    let =st3 = emitEnvStores(names: names, st: st2, arr: arr, i: 0, n: n)
    let EmitSt(=st4Code, st4Meta) = st3
    let t = reservedTemp(meta: st4Meta, offset: 0)
    let =st4 = reserveTemps(code: st4Code, meta: st4Meta, count: 1)
    let =st5 = appendCode(
      st: st4,
      line: "  " + t + " = call %UnoVal @uno_arc_list_array_owned(ptr " + arr + ", i64 "
        + util.intToString(n: n) + ")\n",
    )
    return LlvmER(st: st5, val: t)
  }
}

function emitEnvStores(
  names: List<String>,
  st: =EmitSt,
  arr: String,
  i: Int,
  n: Int,
): =EmitSt {
  return match names {
    [] => st,
    [name, ...rest] => {
      let EmitSt(=viewedCode, viewedMeta) = st
      let =viewed = EmitSt(code: viewedCode, meta: viewedMeta)
      let locals = viewedMeta.locals
      produce match lookupLocalRead(locals: locals, name: name) {
        None => appendCode(
          st: viewed,
          line: "  call void @uno_panic(ptr @.str.nonex)\n  unreachable\n",
        ),
        Some(read) => {
          let EmitSt(=st2Code, st2Meta) = viewed
          let v = scalarRegister(scalar: read.binding.scalar, register: reservedTemp(meta: st2Meta, offset: 0))
          let p = reservedTemp(meta: st2Meta, offset: 1)
          let =st2 = reserveTemps(code: st2Code, meta: st2Meta, count: 2)
          let =st3 = appendCode(
            st: st2,
            line: readLocalIr(register: v, read: read)
              + "  " + p + " = getelementptr [" + util.intToString(n: n)
              + " x %UnoVal], ptr " + arr + ", i64 0, i64 "
              + util.intToString(n: i) + "\n"
              + "  store %UnoVal " + v + ", ptr " + p + "\n",
          )
          produce emitEnvStores(
            names: rest,
            st: st3,
            arr: arr,
            i: match i + 1 {
              Ok(v2) => v2,
              Err(_) => i,
            },
            n: n,
          )
        },
      }
    },
  }
}

function emitApply(fnVal: String, args: List<String>, st: =EmitSt, position: ExprPosition): =LlvmER {
  let EmitSt(=code, meta) = st
  let =rebuilt = EmitSt(code: code, meta: meta)
  if (meta.fnDone == Yes) { return LlvmER(st: rebuilt, val: "%zero_val") }
  let isTail = position == ReturnPosition && returnedWord(locals: meta.locals) == TaggedWord
  return if (isTail) {
    produce emitTailApply(fnVal: fnVal, args: args, st: rebuilt)
  } else {
      let arity = match list.length(of: args) { Ok(value) => value, Err(_) => panic("native closure arity overflow") }
      let EmitSt(=callCode, callMeta) = rebuilt
      let entry = reservedTemp(meta: callMeta, offset: 0)
      let codePointer = reservedTemp(meta: callMeta, offset: 1)
      let environment = reservedTemp(meta: callMeta, offset: 2)
      let result = reservedTemp(meta: callMeta, offset: 3)
      let =reserved = reserveTemps(code: callCode, meta: callMeta, count: 4)
      let arguments = list.prepend(item: environment, onto: args)
      let =called = appendCode(st: reserved, line: "  " + entry + " = call %UnoClosureEntry @uno_closure_borrow_entry(%UnoVal " + fnVal + ", i64 " + util.intToString(n: arity) + ")\n"
        + "  " + codePointer + " = extractvalue %UnoClosureEntry " + entry + ", 0\n"
        + "  " + environment + " = extractvalue %UnoClosureEntry " + entry + ", 2\n"
        + "  " + result + " = call %UnoVal " + codePointer + "(" + joinArgs(args: arguments, acc: "", first: Yes) + ")\n")
      produce LlvmER(st: releaseValues(values: list.prepend(item: fnVal, onto: args), st: called), val: result)
  }
}

function isLocalBound(locals: List<Local>, name: String): Pred {
  return match lookupLocalSlot(locals: locals, name: name) {
    Some(_) => Yes,
    None => No,
  }
}

function binRt(op: BinOp): Option<String> {
  return match op {
    OpAdd => Some("uno_rt_add"),
    OpSub => Some("uno_rt_sub"),
    OpMul => Some("uno_rt_mul"),
    OpDiv => Some("uno_rt_div"),
    OpRem => Some("uno_rt_rem"),
    OpEq => Some("uno_fast_eq"),
    OpNe => Some("uno_fast_ne"),
    OpLt => Some("uno_fast_lt"),
    OpLe => Some("uno_fast_le"),
    OpGt => Some("uno_fast_gt"),
    OpGe => Some("uno_fast_ge"),
    OpAnd => Some("uno_rt_and"),
    OpOr => Some("uno_rt_or"),
    OpCoalesce => None,
  }
}

function emitVar(
  name: String,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
): =LlvmER {
  let localGet = prefix + "_" + name + "_get"
  if (name == "true") {
    return LlvmER(st: st, val: llvmBoolValue(value: true))
  } else if (name == "false") {
    return LlvmER(st: st, val: llvmBoolValue(value: false))
  } else if (name == "None") {
    let EmitSt(=st1Code, st1Meta) = st
    let t = reservedTemp(meta: st1Meta, offset: 0)
    let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
    let =st2 = appendCode(st: st1, line: "  " + t + " = call %UnoVal @uno_v_none()\n")
    return LlvmER(st: st2, val: t)
  } else if (name == "void") {
    return LlvmER(st: st, val: llvmUnitValue(seed: 0))
  } else if (util.isUpperIdent(name: name) == Yes) {
    let EmitSt(=st1Code, st1Meta) = st
    let t = reservedTemp(meta: st1Meta, offset: 0)
    let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
    let use = if (name == "Overflow" || name == "DivisionByZero") {
      // Arithmetic errors are ambient language constructors, like Result's
      // Ok/Err. They resolve through the global core aliases in every module.
      produce name + "_get"
    } else {
      produce match lookupAlias(aliases: aliases, name: name) {
        Some("uno_core") => name + "_get",
        Some(importedPrefix) => importedPrefix + "_" + name + "_get",
        None => localGet,
      }
    }
    let =st2 = appendCode(
      st: st1,
      line: "  " + t + " = call %UnoVal @" + use + "()\n",
    )
    return LlvmER(st: st2, val: t)
  } else {
    let id = rsIdent(name: name)
    let EmitSt(=viewedCode, viewedMeta) = st
    let =viewed = EmitSt(code: viewedCode, meta: viewedMeta)
    let locals = viewedMeta.locals
    let sigs = viewedMeta.sigs
    return match lookupLocalRead(locals: locals, name: id) {
      Some(read) => {
      let EmitSt(=st1Code, st1Meta) = viewed
      let t = scalarRegister(scalar: read.binding.scalar, register: reservedTemp(meta: st1Meta, offset: 0))
      let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
      let =st2 = appendCode(
        st: st1,
        line: readLocalIr(register: t, read: read),
      )
        produce LlvmER(st: st2, val: t)
      },
      None => {
        let mangled = prefix + "_" + id
        produce match lookupSig(sigs: sigs, mangled: mangled) {
          Some(params) => emitDirectFunctionValue(
            mangled: mangled,
            arity: match list.length(of: params) { Ok(v) => v, Err(_) => 0 },
            st: viewed,
          ),
          None => {
            produce emitModuleValue(prefix: prefix, name: id, st: viewed)
          },
        }
      },
    }
  }
}

function emitModuleValue(prefix: String, name: String, st: =EmitSt): =LlvmER {
  let EmitSt(=code, meta) = st
  let result = reservedTemp(meta: meta, offset: 0)
  let scalar = signatureScalar(sigs: meta.sigs, mangled: prefix + "_" + name)
  let =reserved = reserveTemps(code: code, meta: meta, count: 1)
  return emitScalarView(value: result, scalar: scalar, st: appendCode(st: reserved,
    line: "  " + result + " = call %UnoVal @" + prefix + "_get_" + name + "()\n"))
}

function isModuleValue(sigs: SigTable, mangled: String): Pred {
  return match lookupSignature(sigs: sigs, mangled: mangled) {
    Some(ModuleValue(_, _)) => Yes,
    Some(FnSig(_, _, _, _)) | Some(NominalType(_, _)) | None => No,
  }
}

/// Box a declared function as a first-class runtime function. Runtime apply
/// passes an environment argument first, so a tiny deferred adapter discards
/// that argument before calling the ordinary direct-call ABI.
function emitDirectFunctionValue(mangled: String, arity: Int, st: =EmitSt): =LlvmER {
  if (arity < 0) {
    return emitBad(st: st)
  } else {
    let EmitSt(=viewedCode, viewedMeta) = st
    let =viewed = EmitSt(code: viewedCode, meta: viewedMeta)
    // Sequential emission de-duplicates this adapter in one pending buffer.
    // Parallel declarations have independent buffers, so their private range
    // marker also provides a deterministic symbol namespace. Separately compiled
    // modules can derive the same name, and only the closure box below refers to
    // the adapter, so both entries stay internal to their unit.
    let adapter = "fnref" + declStringRangeNamespace(strs: viewedMeta.strs)
      + "." + rsIdent(name: mangled)
    let arguments = functionReferenceArguments(arity: arity)
    let registers = list.prepend(item: "%env", onto: arguments)
    let parameters = joinArgs(args: registers, acc: "", first: Yes)
    let definition = "define internal " + borrowedFunctionWrapper(mangled: adapter, entry: closureEntry(mangled: adapter, registers: registers), parameters: parameters, registers: registers)
      + "define internal tailcc %UnoVal @" + owningFunctionName(mangled: adapter) + "(" + parameters + ") {\nentry:\n"
      + match nativeCallTransfer(signature: lookupSignature(sigs: viewedMeta.sigs, mangled: mangled)) {
        OwnedInvocation(entry) => "  call void @uno_arc_release_fast(%UnoVal %env)\n"
          + taggedCallIr(entry: entry, registers: arguments, prefix: match entry.result { TaggedWord => "musttail ", _ => "" }),
        BorrowedInvocation | ConstructorInvocation => "  %result = call %UnoVal @" + mangled
          + "(" + joinArgs(args: arguments, acc: "", first: Yes) + ")\n"
          + releaseValuesIr(values: registers) + "  ret %UnoVal %result\n}\n\n",
      }
    let =reserved = fresh(st: viewed)
    let EmitSt(=reservedCode, reservedMeta) = reserved
    let EmitMeta(
      reservedTmp, reservedStrs, reservedEntryMain, reservedHasMain,
      reservedLocals, reservedEntryAt, reservedEntryAllocas,
      reservedFnDone, reservedSigs, reservedPendingFns, reservedSlotScalars,
    ) = reservedMeta
    let =deferred = packState(
      code: reservedCode,
      tmp: reservedTmp,
      strs: reservedStrs,
      entryMain: reservedEntryMain,
      hasMain: reservedHasMain,
      locals: reservedLocals,
      entryAt: reservedEntryAt,
      entryAllocas: reservedEntryAllocas,
      fnDone: reservedFnDone,
      sigs: reservedSigs,
      pendingFns: if (util.contains(
        s: reservedPendingFns,
        needle: "define internal %UnoVal @" + adapter + "(",
      ) == Yes) {
        produce reservedPendingFns
      } else {
        produce reservedPendingFns + definition
      },
      slotScalars: reservedSlotScalars,
    )
    let EmitSt(=st1Code, st1Meta) = deferred
    let out = reservedTemp(meta: st1Meta, offset: 0)
    let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
    let =st2 = appendCode(
      st: st1,
      line: "  " + out + " = call %UnoVal @uno_v_fn_tail(ptr @" + adapter + ", ptr @" + owningFunctionName(mangled: adapter) + ", i64 "
        + util.intToString(n: arity) + ")\n",
    )
    return LlvmER(st: st2, val: out)
  }
}

function declStringRangeNamespace(strs: StrTable): String {
  return if (strs.rangeBase >= 0) {
    produce ".d" + util.intToString(n: strs.rangeBase)
  } else {
    produce ""
  }
}

function emitList(
  items: List<Expr>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
): =LlvmER {
  let n = match list.length(of: items) {
    Ok(v) => v,
    Err(_) => 0,
  }
  let EmitSt(=st1Code, st1Meta) = st
  let arr = reservedTemp(meta: st1Meta, offset: 0)
  let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
  let =st2 = allocateFrameSlot(slot: arr, storage: "[" + util.intToString(n: n) + " x %UnoVal]", st: st1)
  let =st3 = emitListStores(
    items: sequencedValues(items: items, values: (item: Expr) => [item], last: noUses()),
    prefix: prefix,
    aliases: aliases,
    st: st2,
    arr: arr,
    i: 0,
    n: n,
  )
  let EmitSt(=st4Code, st4Meta) = st3
  let t = reservedTemp(meta: st4Meta, offset: 0)
  let =st4 = reserveTemps(code: st4Code, meta: st4Meta, count: 1)
  let =st5 = appendCode(
    st: st4,
    line: "  " + t + " = call %UnoVal @uno_arc_list_array_owned(ptr " + arr + ", i64 "
      + util.intToString(n: n) + ")\n",
  )
  return LlvmER(st: st5, val: t)
}

function emitListStores(
  items: List<Sequenced<Expr>>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
  arr: String,
  i: Int,
  n: Int,
): =EmitSt {
  return match items {
    [] => st,
    [Sequenced(e, later), ...rest] => {
      let LlvmER(=itemSt, itemVal) = emitExprBefore(e: e, later: later, prefix: prefix, aliases: aliases, st: st)
      let EmitSt(=st1Code, st1Meta) = itemSt
      let p = reservedTemp(meta: st1Meta, offset: 0)
      let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
      let nn = util.intToString(n: n)
      let ii = util.intToString(n: i)
      let =st2 = appendCode(
        st: st1,
        line: "  " + p + " = getelementptr [" + nn + " x %UnoVal], ptr " + arr
          + ", i64 0, i64 " + ii + "\n"
          + "  store %UnoVal " + itemVal + ", ptr " + p + "\n",
      )
      produce emitListStores(
        items: rest,
        prefix: prefix,
        aliases: aliases,
        st: st2,
        arr: arr,
        i: match i + 1 {
          Ok(v) => v,
          Err(_) => i,
        },
        n: n,
      )
    },
  }
}

/// Emit the ordinary record representation used by a shape constructor.
/// Dict literals use this directly for their private `Entry` payloads; no
/// dictionary-specific native ABI is involved.
function emitNamedRecord(
  constructor: String,
  fields: List<NamedValue<Expr>>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
): =LlvmER {
  let n = match list.length(of: fields) {
    Ok(v) => v,
    Err(_) => 0,
  }
  let =st1 = internStr(st: st, s: constructor)
  let =st2 = internRecordFields(fields: fields, st: st1)
  let EmitSt(=st4Code, st4Meta) = st2
  let keys = reservedTemp(meta: st4Meta, offset: 0)
  let valsA = reservedTemp(meta: st4Meta, offset: 1)
  let =st4 = reserveTemps(code: st4Code, meta: st4Meta, count: 2)
  let nn = util.intToString(n: n)
  let =st5 = allocateFrameSlot(
    slot: valsA,
    storage: "[" + nn + " x %UnoVal]",
    st: allocateFrameSlot(slot: keys, storage: "[" + nn + " x %UnoArcField]", st: st4),
  )
  let =st6 = emitRecStores(
    fields: sequencedValues(items: fields, values: (item: NamedValue<Expr>) => [item.value], last: noUses()),
    prefix: prefix,
    aliases: aliases,
    st: st5,
    keys: keys,
    valsA: valsA,
    i: 0,
    n: n,
  )
  let EmitSt(=st7Code, st7Meta) = st6
  let t = reservedTemp(meta: st7Meta, offset: 0)
  let =st7 = reserveTemps(code: st7Code, meta: st7Meta, count: 1)
  let EmitSt(=st7aCode, st7aMeta) = st7
  let =st7a = EmitSt(code: st7aCode, meta: st7aMeta)
  let strs = st7aMeta.strs
  let constructorId = strId(strs: strs, s: constructor)
  let =st8 = appendCode(
    st: st7a,
    line: "  " + t + " = call %UnoVal @uno_v_rec_sized(ptr @.str." + util.intToString(n: constructorId)
      + ", ptr " + keys + ", ptr " + valsA + ", i64 " + nn + ")\n"
      + "  call void @uno_arc_release_array(ptr " + valsA + ", i64 " + nn + ")\n",
  )
  return LlvmER(st: st8, val: t)
}

function internRecordFields(fields: List<NamedValue<Expr>>, st: =EmitSt): =EmitSt {
  return match fields {
    [] => st,
    [field, ...rest] => internRecordFields(fields: rest, st: internStr(st: st, s: field.name)),
  }
}

/// A literal's keys are grammar-restricted to String/Int constants and the
/// checker rejects duplicates. Lower it to the same `Dict(entries: …)` value
/// that `uno:dict` constructs, with ordinary named `Entry` records.
function emitDictLiteral(
  entries: List<DictionaryEntry>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
): =LlvmER {
  let n = match list.length(of: entries) { Ok(value) => value, Err(_) => 0 }
  let EmitSt(=st1Code, st1Meta) = st
  let entriesArray = reservedTemp(meta: st1Meta, offset: 0)
  let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
  let =st2 = allocateFrameSlot(slot: entriesArray, storage: "[" + util.intToString(n: n) + " x %UnoVal]", st: st1)
  let =st3 = emitDictEntryStores(
    entries: sequencedValues(items: entries, values: (item: DictionaryEntry) => [item.key, item.value], last: noUses()),
    prefix: prefix,
    aliases: aliases,
    st: st2,
    entriesArray: entriesArray,
    index: 0,
    count: n,
  )
  let EmitSt(=st4Code, st4Meta) = st3
  let entriesValue = reservedTemp(meta: st4Meta, offset: 0)
  let =st4 = reserveTemps(code: st4Code, meta: st4Meta, count: 1)
  let =st5 = appendCode(
    st: st4,
    line: "  " + entriesValue + " = call %UnoVal @uno_arc_list_array_owned(ptr " + entriesArray + ", i64 "
      + util.intToString(n: n) + ")\n",
  )
  return emitDictWrapper(entries: entriesValue, st: st5)
}

function emitDictEntryStores(
  entries: List<Sequenced<DictionaryEntry>>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
  entriesArray: String,
  index: Int,
  count: Int,
): =EmitSt {
  return match entries {
    [] => st,
    [Sequenced(entry, later), ...rest] => {
        let EmitSt(=entryCode, entryMeta) = st
        let LlvmER(=recordSt, entryVal) = emitNamedRecord(
          constructor: "Entry",
          fields: [NamedValue(name: "key", value: entry.key), NamedValue(name: "value", value: entry.value)],
          prefix: prefix,
          aliases: aliases,
          st: beginPendingReads(later: later, st: EmitSt(code: entryCode, meta: entryMeta)),
        )
        let EmitSt(=st1Code, st1Meta) = endPendingReads(before: entryMeta.locals, st: recordSt)
        let pointer = reservedTemp(meta: st1Meta, offset: 0)
        let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
        let =st2 = appendCode(
          st: st1,
          line: "  " + pointer + " = getelementptr [" + util.intToString(n: count)
            + " x %UnoVal], ptr " + entriesArray + ", i64 0, i64 "
            + util.intToString(n: index) + "\n"
            + "  store %UnoVal " + entryVal + ", ptr " + pointer + "\n",
        )
        produce emitDictEntryStores(
          entries: rest,
          prefix: prefix,
          aliases: aliases,
          st: st2,
          entriesArray: entriesArray,
          index: match index + 1 { Ok(next) => next, Err(_) => index },
          count: count,
        )
    },
  }
}

function emitDictWrapper(entries: String, st: =EmitSt): =LlvmER {
  let =st1 = internStr(st: internStr(st: st, s: "Dict"), s: "entries")
  let EmitSt(=st1aCode, st1aMeta) = st1
  let =st1a = EmitSt(code: st1aCode, meta: st1aMeta)
  let strs = st1aMeta.strs
  let constructorId = strId(strs: strs, s: "Dict")
  let fieldId = strId(strs: strs, s: "entries")
  let EmitSt(=st3Code, st3Meta) = st1a
  let keys = reservedTemp(meta: st3Meta, offset: 0)
  let values = reservedTemp(meta: st3Meta, offset: 1)
  let =st3 = reserveTemps(code: st3Code, meta: st3Meta, count: 2)
  let =st4 = appendCode(
    st: allocateFrameSlot(
      slot: values,
      storage: "[1 x %UnoVal]",
      st: allocateFrameSlot(slot: keys, storage: "[1 x %UnoArcField]", st: st3),
    ),
    line: "  store " + llvmArcField(id: fieldId, name: "entries") + ", ptr " + keys + "\n"
      + "  store %UnoVal " + entries + ", ptr " + values + "\n",
  )
  let EmitSt(=st5Code, st5Meta) = st4
  let result = reservedTemp(meta: st5Meta, offset: 0)
  let =st5 = reserveTemps(code: st5Code, meta: st5Meta, count: 1)
  let =st6 = appendCode(
    st: st5,
    line: "  " + result + " = call %UnoVal @uno_v_rec_sized(ptr @.str."
      + util.intToString(n: constructorId) + ", ptr " + keys + ", ptr " + values
      + ", i64 1)\n"
      + "  call void @uno_arc_release_array(ptr " + values + ", i64 1)\n",
  )
  return LlvmER(st: st6, val: result)
}

function emitRecStores(
  fields: List<Sequenced<NamedValue<Expr>>>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
  keys: String,
  valsA: String,
  i: Int,
  n: Int,
): =EmitSt {
  return match fields {
    [] => st,
    [Sequenced(field, later), ...rest] => {
        let LlvmER(=valueSt, valueVal) = emitExprBefore(e: field.value, later: later, prefix: prefix, aliases: aliases, st: st)
        let EmitSt(=valueSt1Code, valueSt1Meta) = valueSt
        let =valueSt1 = EmitSt(code: valueSt1Code, meta: valueSt1Meta)
        let strs = valueSt1Meta.strs
        let id = strId(strs: strs, s: field.name)
        let EmitSt(=st2Code, st2Meta) = valueSt1
        let kp = reservedTemp(meta: st2Meta, offset: 0)
        let vp = reservedTemp(meta: st2Meta, offset: 1)
        let =st2 = reserveTemps(code: st2Code, meta: st2Meta, count: 2)
        let nn = util.intToString(n: n)
        let ii = util.intToString(n: i)
        let =st3 = appendCode(
          st: st2,
          line: "  " + kp + " = getelementptr [" + nn + " x %UnoArcField], ptr " + keys
            + ", i64 0, i64 " + ii + "\n"
            + "  store " + llvmArcField(id: id, name: field.name) + ", ptr " + kp + "\n"
            + "  " + vp + " = getelementptr [" + nn + " x %UnoVal], ptr " + valsA
            + ", i64 0, i64 " + ii + "\n"
            + "  store %UnoVal " + valueVal + ", ptr " + vp + "\n",
        )
        produce emitRecStores(
          fields: rest,
          prefix: prefix,
          aliases: aliases,
          st: st3,
          keys: keys,
          valsA: valsA,
          i: match i + 1 {
            Ok(v) => v,
            Err(_) => i,
          },
          n: n,
        )
    },
  }
}

function emitIf(
  cond: Expr,
  thenItems: List<Expr>,
  elseItems: List<Expr>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt, position: ExprPosition): =LlvmER {
  let LlvmER(=condSt, condVal) = emitExprBefore(e: cond, later: usesBeforeBlock(items: thenItems, after: usesOf(items: elseItems)), prefix: prefix, aliases: aliases, st: st)
  let EmitSt(=condSt1Code, condSt1Meta) = condSt
  let =condSt1 = EmitSt(code: condSt1Code, meta: condSt1Meta)
  if (condSt1Meta.fnDone == Yes) {
    return LlvmER(st: condSt1, val: condVal)
  }
  let condTmp = condSt1Meta.tmp
  let branchLocals = condSt1Meta.locals
  let EmitSt(=st1Code, st1Meta) = condSt1
  let cb = reservedTemp(meta: st1Meta, offset: 0)
  let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
  let id = util.intToString(n: condTmp)
  let thenL = "if.then." + id
  let elseL = "if.else." + id
  let endL = "if.end." + id
  let EmitSt(=st2Code, st2Meta) = st1
  let slot = reservedTemp(meta: st2Meta, offset: 0)
  let =st2 = reserveTemps(code: st2Code, meta: st2Meta, count: 1)
  let =st3 = appendCode(
    st: allocateFrameSlot(slot: slot, storage: "%UnoVal", st: st2),
    line: truthIr(bit: cb, value: condVal)
      + "  br i1 " + cb + ", label %" + thenL + ", label %" + elseL + "\n"
      + thenL + ":\n",
  )
  let LlvmER(=thenSt, thenVal) = emitValueRegion(items: thenItems, prefix: prefix, aliases: aliases, st: st3, position: position)
  let EmitSt(=thenSt1Code, thenSt1Meta) = thenSt
  let =thenSt1 = EmitSt(code: thenSt1Code, meta: thenSt1Meta)
  let thenDone = thenSt1Meta.fnDone
  // Reset fnDone so the else arm still emits; then-done is tracked separately.
  let =stThen = if (thenDone == Yes) {
    produce clearFnDone(st: setLocalsWithoutRelease(st: thenSt1, locals: branchLocals))
  } else {
    produce restoreLocals(st: thenSt1, locals: branchLocals)
  }
  let =st4 = if (thenDone == Yes) {
    produce appendCode(st: stThen, line: elseL + ":\n")
  } else {
    produce appendCode(
      st: storeResult(value: thenVal, slot: slot, st: stThen),
      line: "  br label %" + endL + "\n"
        + elseL + ":\n",
    )
  }
  let LlvmER(=elseSt, elseVal) = emitValueRegion(items: elseItems, prefix: prefix, aliases: aliases, st: st4, position: position)
  let EmitSt(=elseSt1Code, elseSt1Meta) = elseSt
  let =elseSt1 = EmitSt(code: elseSt1Code, meta: elseSt1Meta)
  let elseDone = elseSt1Meta.fnDone
  let =stElse = restoreLocals(st: elseSt1, locals: branchLocals)
  // When both arms exit the function, the join is unreachable.
  // When only one arm returns, the other must join at endL — and fnDone must
  // be cleared so the outer function still emits `ret` for the join value.
  return if (thenDone == Yes && elseDone == Yes) {
    produce LlvmER(st: markFnDone(st: stElse), val: "%zero_val")
  } else {
    let =stJoin = clearFnDone(st: stElse)
    let =st5 = if (elseDone == Yes) {
      // else returned; then already branched to endL (thenDone was No).
      produce appendCode(st: stJoin, line: endL + ":\n")
    } else {
      produce appendCode(
        st: storeResult(value: elseVal, slot: slot, st: stJoin),
        line: "  br label %" + endL + "\n"
          + endL + ":\n",
      )
    }
    produce loadResult(slot: slot, st: st5)
  }
}

function emitCoalesce(
  left: Expr,
  right: Expr,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt, position: ExprPosition): =LlvmER {
  let LlvmER(=leftSt, leftVal) = emitExprBefore(e: left, later: usesOf(items: [right]), prefix: prefix, aliases: aliases, st: st)
  let EmitSt(=st1Code, st1Meta) = leftSt
  let isSome = reservedTemp(meta: st1Meta, offset: 0)
  let leftIndex = st1Meta.tmp
  let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
  let id = util.intToString(n: leftIndex)
  let someL = "coalesce.some." + id
  let noneL = "coalesce.none." + id
  let endL = "coalesce.end." + id
  let EmitSt(=st2Code, st2Meta) = st1
  let slot = reservedTemp(meta: st2Meta, offset: 0)
  let =st2 = reserveTemps(code: st2Code, meta: st2Meta, count: 1)
  let =st3 = appendCode(
    st: allocateFrameSlot(slot: slot, storage: "%UnoVal", st: st2),
    line: "  " + isSome + " = call i1 @uno_option_is_some(%UnoVal " + leftVal + ")\n"
      + "  br i1 " + isSome + ", label %" + someL + ", label %" + noneL + "\n"
      + someL + ":\n",
  )
  let EmitSt(=st4Code, st4Meta) = st3
  let inner = reservedTemp(meta: st4Meta, offset: 0)
  let =st4 = reserveTemps(code: st4Code, meta: st4Meta, count: 1)
  let =unwrapped = appendCode(
    st: st4,
    line: "  " + inner + " = call %UnoVal @uno_option_unwrap(%UnoVal " + leftVal + ")\n"
      + releaseValuesIr(values: [leftVal]),
  )
  let =st5 = appendCode(
    st: storeResult(value: inner, slot: slot, st: unwrapped),
    line: "  br label %" + endL + "\n"
      + noneL + ":\n",
  )
  let =noneReleased = releaseValues(values: [leftVal], st: st5)
  let LlvmER(=rightSt, rightVal) = emitExpr(e: right, prefix: prefix, aliases: aliases, st: noneReleased, position: position)
  let EmitSt(=rightSt1Code, rightSt1Meta) = rightSt
  let =rightSt1 = EmitSt(code: rightSt1Code, meta: rightSt1Meta)
  let rightDone = rightSt1Meta.fnDone
  let =st6 = if (rightDone == Yes) {
    produce appendCode(st: clearFnDone(st: rightSt1), line: endL + ":\n")
  } else {
    produce appendCode(
      st: storeResult(value: rightVal, slot: slot, st: rightSt1),
      line: "  br label %" + endL + "\n"
        + endL + ":\n",
    )
  }
  return loadResult(slot: slot, st: st6)
}

function emitLogical(
  left: Expr,
  right: Expr,
  evaluateRightWhen: Bool,
  shortcut: Bool,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
): =LlvmER {
  let LlvmER(=leftSt, leftVal) = emitExprBefore(e: left, later: usesOf(items: [right]), prefix: prefix, aliases: aliases, st: st)
  let EmitSt(=st1Code, st1Meta) = leftSt
  let condition = reservedTemp(meta: st1Meta, offset: 0)
  let leftIndex = st1Meta.tmp
  let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
  let id = util.intToString(n: leftIndex)
  let rightL = "logical.right." + id
  let shortcutL = "logical.shortcut." + id
  let endL = "logical.end." + id
  let EmitSt(=st2Code, st2Meta) = st1
  let slot = reservedTemp(meta: st2Meta, offset: 0)
  let =st2 = reserveTemps(code: st2Code, meta: st2Meta, count: 1)
  let trueLabel = if (evaluateRightWhen) { produce rightL } else { produce shortcutL }
  let falseLabel = if (evaluateRightWhen) { produce shortcutL } else { produce rightL }
  let =st3 = appendCode(
    st: allocateFrameSlot(slot: slot, storage: "%UnoVal", st: st2),
    line: truthIr(bit: condition, value: leftVal)
      + "  br i1 " + condition + ", label %" + trueLabel + ", label %" + falseLabel + "\n"
      + shortcutL + ":\n",
  )
  let =st5 = appendCode(
    st: storeResult(value: llvmBoolValue(value: shortcut), slot: slot, st: st3),
    line: "  br label %" + endL + "\n"
      + rightL + ":\n",
  )
  let LlvmER(=rightSt, rightResult) = emitExpr(e: right, prefix: prefix, aliases: aliases, st: st5, position: ValuePosition)
  let EmitSt(=rightSt1Code, rightSt1Meta) = rightSt
  let =rightSt1 = EmitSt(code: rightSt1Code, meta: rightSt1Meta)
  let rightDone = rightSt1Meta.fnDone
  let =st6 = if (rightDone == Yes) {
    produce appendCode(st: clearFnDone(st: rightSt1), line: endL + ":\n")
  } else {
    let LlvmER(=boolSt, boolVal) = if (valueScalar(value: rightResult) == StaticBool) {
      produce LlvmER(st: rightSt1, val: rightResult)
    } else {
      let EmitSt(=stValueCode, stValueMeta) = rightSt1
      let rightBool = reservedTemp(meta: stValueMeta, offset: 0)
      produce emitBoolBit(bit: rightBool, st: appendCode(
        st: reserveTemps(code: stValueCode, meta: stValueMeta, count: 1),
        line: truthIr(bit: rightBool, value: rightResult),
      ))
    }
    produce appendCode(
      st: storeResult(value: boolVal, slot: slot, st: boolSt),
      line: "  br label %" + endL + "\n" + endL + ":\n",
    )
  }
  return loadResult(slot: slot, st: st6)
}

function emitPipeStage(
  subject: Expr,
  stage: Expr,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt, position: ExprPosition): =LlvmER {
  return match stage {
    ECall(callee: callee, args: args, span: _) => emitCall(
      callee: callee,
      args: list.prepend(item: LabeledValue(label: None, value: subject), onto: args),
      prefix: prefix,
      aliases: aliases,
      st: st, position: position),
    _ => emitCall(
      callee: stage,
      args: [LabeledValue(label: None, value: subject)],
      prefix: prefix,
      aliases: aliases,
      st: st, position: position),
  }
}

function emitOptionalPipe(
  subject: Expr,
  stage: Expr,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
): =LlvmER {
  let LlvmER(=subjectSt, subjectVal) = emitExprBefore(e: subject, later: usesOf(items: [stage]), prefix: prefix, aliases: aliases, st: st)
  let EmitSt(=subjectSt1Code, subjectSt1Meta) = subjectSt
  let =subjectSt1 = EmitSt(code: subjectSt1Code, meta: subjectSt1Meta)
  let subjectTmp = subjectSt1Meta.tmp
  let outerLocals = subjectSt1Meta.locals
  let EmitSt(=st1Code, st1Meta) = subjectSt1
  let isSome = reservedTemp(meta: st1Meta, offset: 0)
  let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
  let id = util.intToString(n: subjectTmp)
  let someL = "optpipe.some." + id
  let noneL = "optpipe.none." + id
  let endL = "optpipe.end." + id
  let EmitSt(=st2Code, st2Meta) = st1
  let slot = reservedTemp(meta: st2Meta, offset: 0)
  let =st2 = reserveTemps(code: st2Code, meta: st2Meta, count: 1)
  let =st3 = appendCode(
    st: allocateFrameSlot(slot: slot, storage: "%UnoVal", st: st2),
    line: "  " + isSome + " = call i1 @uno_option_is_some(%UnoVal " + subjectVal + ")\n"
      + "  br i1 " + isSome + ", label %" + someL + ", label %" + noneL + "\n"
      + someL + ":\n",
  )
  let EmitSt(=st4Code, st4Meta) = st3
  let inner = reservedTemp(meta: st4Meta, offset: 0)
  let =st4 = reserveTemps(code: st4Code, meta: st4Meta, count: 1)
  let hidden = "__uno_opt_pipe_" + id
  let =st5 = appendCode(
    st: st4,
    line: "  " + inner + " = call %UnoVal @uno_option_unwrap(%UnoVal " + subjectVal + ")\n"
      + releaseValuesIr(values: [subjectVal]),
  )
  let =st6 = bindLocal(st: st5, name: hidden, val: inner)
  let LlvmER(=stageSt, stageVal) = emitPipeStage(
    subject: EVar(name: hidden, span: Span(start: 0, end: 0)),
    stage: stage,
    prefix: prefix,
    aliases: aliases,
    st: st6, position: ValuePosition)
  let EmitSt(=st7Code, st7Meta) = stageSt
  let wrapped = reservedTemp(meta: st7Meta, offset: 0)
  let =st7 = reserveTemps(code: st7Code, meta: st7Meta, count: 1)
  let =flattened = appendCode(
    st: restoreLocals(st: st7, locals: outerLocals),
    line: "  " + wrapped + " = call %UnoVal @uno_option_flatten(%UnoVal "
      + stageVal + ")\n"
      + releaseValuesIr(values: [stageVal]),
  )
  let =st8 = appendCode(
    st: storeResult(value: wrapped, slot: slot, st: flattened),
    line: "  br label %" + endL + "\n"
      + noneL + ":\n",
  )
  let EmitSt(=st9Code, st9Meta) = st8
  let none = reservedTemp(meta: st9Meta, offset: 0)
  let =st9 = reserveTemps(code: st9Code, meta: st9Meta, count: 1)
  let =absent = appendCode(
    st: st9,
    line: releaseValuesIr(values: [subjectVal])
      + "  " + none + " = call %UnoVal @uno_v_none()\n",
  )
  let =st10 = appendCode(
    st: storeResult(value: none, slot: slot, st: absent),
    line: "  br label %" + endL + "\n"
      + endL + ":\n",
  )
  return loadResult(slot: slot, st: st10)
}

function emitCallNode(
  callee: Expr,
  args: List<LabeledValue<Expr>>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt, position: ExprPosition): =LlvmER {
  let EmitSt(=inputCode, inputMeta) = st
  let =input = EmitSt(code: inputCode, meta: inputMeta)
  let EmittedCallArguments(=argSt, evaluated) = emitCallArguments(args: args, later: usesOf(items: [callee]), prefix: prefix, aliases: aliases, st: input, acc: [])
  let argVals = callRegisters(args: evaluated)
  let EmitSt(=argSt1Code, argSt1Meta) = argSt
  let =argSt1 = EmitSt(code: argSt1Code, meta: argSt1Meta)
  let argLocals = argSt1Meta.locals
  let argSigs = argSt1Meta.sigs
  if (argSt1Meta.fnDone == Yes) { return LlvmER(st: argSt1, val: "%zero_val") }
  return match callee {
    EVar(name: name, span: _) => {
      if (name == "Some") {
        produce emitUnaryCtor(rt: "uno_v_some_owned", args: argVals, st: takeCallArguments(values: argVals, st: argSt1))
      } else if (name == "Ok") {
        produce emitUnaryCtor(rt: "uno_v_ok_owned", args: argVals, st: takeCallArguments(values: argVals, st: argSt1))
      } else if (name == "Err") {
        produce emitUnaryCtor(rt: "uno_v_err_owned", args: argVals, st: takeCallArguments(values: argVals, st: argSt1))
      } else if (name == "None") {
        let EmitSt(=st1Code, st1Meta) = argSt1
        let t = reservedTemp(meta: st1Meta, offset: 0)
        let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
        let =st2 = appendCode(st: st1, line: "  " + t + " = call %UnoVal @uno_v_none()\n")
        produce LlvmER(st: st2, val: t)
      } else if (isLocalBound(locals: argLocals, name: rsIdent(name: name)) == Yes) {
        // First-class function value in a local slot.
        let LlvmER(=calleeSt, calleeVal) = emitVar(name: name, prefix: prefix, aliases: aliases, st: argSt1)
        produce emitApply(fnVal: calleeVal, args: argVals, st: takeCallArguments(values: argVals, st: calleeSt), position: position)
      } else {
        let imported = lookupAlias(aliases: aliases, name: name)
        let mangled = match imported {
          Some("uno_core") => name,
          Some(importedPrefix) => importedPrefix + "_" + rsIdent(name: name),
          None => prefix + "_" + rsIdent(name: name),
        }
        if (isModuleValue(sigs: argSigs, mangled: mangled) == Yes) {
          let LlvmER(=calleeSt, calleeVal) = emitVar(name: name, prefix: prefix, aliases: aliases, st: argSt1)
          produce emitApply(fnVal: calleeVal, args: argVals, st: takeCallArguments(values: argVals, st: calleeSt), position: position)
        } else {
        let ordered = resolveCallArgs(
          args: evaluated,
          mangled: mangled,
          pref: "",
          name: name,
          sigs: argSigs,
        )
        produce match ordered {
          None => emitBad(st: argSt1),
          Some(args) => {
            let =owned = takeCallArguments(values: args, st: argSt1)
            produce match nativeCallTransfer(signature: lookupSignature(sigs: argSigs, mangled: mangled)) {
            OwnedInvocation(entry) => emitOwnedFunctionCall(mangled: mangled, entry: entry, args: args, st: owned, position: position),
            ConstructorInvocation => emitConstructorCall(mangled: mangled, args: args, st: owned),
            BorrowedInvocation => match imported {
            Some("uno_core") => emitCtorCall(
              name: name,
              args: args,
              prefix: "",
              st: owned,
            ),
            Some(importedPrefix) => emitPrefixedCall(
              pref: importedPrefix,
              name: name,
              args: args,
              prefix: prefix,
              st: owned,
            ),
            None => emitNamedCall(name: name, args: args, prefix: prefix, st: owned),
          },
          }
          },
        }
      }
      }
    },
    EField(base: base, name: name, span: _) => if (name == "get") {
      produce match evaluated {
        [EmittedCallArgument(argument: LabeledValue(label: Some("at"), value: _), register: key)] => {
            let LlvmER(=receiverSt, receiverVal) = emitExpr(e: base, prefix: prefix, aliases: aliases, st: argSt1, position: ValuePosition)
            produce emitRuntime2(
              rt: "uno_index_get",
              args: [receiverVal, key],
              st: takeCallArguments(values: [key], st: receiverSt),
            )
        },
        _ => emitFieldCall(
          base: base,
          name: name,
          args: evaluated,
          prefix: prefix,
          aliases: aliases,
          st: argSt1, position: position),
      }
    } else {
      produce emitFieldCall(
        base: base,
        name: name,
        args: evaluated,
        prefix: prefix,
        aliases: aliases,
        st: argSt1, position: position)
    },
    // First-class: ((n: Int) => ...)(41) or other expression callees
    _ => {
      let LlvmER(=calleeSt, calleeVal) = emitExpr(
        e: callee,
        prefix: prefix,
        aliases: aliases,
        st: argSt1, position: ValuePosition)
      produce emitApply(fnVal: calleeVal, args: argVals, st: takeCallArguments(values: argVals, st: calleeSt), position: position)
    },
  }
}

function emitFieldCall(
  base: Expr,
  name: String,
  args: List<EmittedCallArgument>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt, position: ExprPosition): =LlvmER {
  let EmitSt(=viewedCode, viewedMeta) = st
  let =viewed = EmitSt(code: viewedCode, meta: viewedMeta)
  let locals = viewedMeta.locals
  let sigs = viewedMeta.sigs
  return match base {
      EVar(name: modName, span: _) => if (
        isLocalBound(locals: locals, name: rsIdent(name: modName)) == Yes
          || isModuleValue(sigs: sigs, mangled: prefix + "_" + rsIdent(name: modName)) == Yes
      ) {
        let =field = emitRecordField(
          base: base,
          name: name,
          prefix: prefix,
          aliases: aliases,
          st: viewed,
        )
        let LlvmER(=fieldSt, fieldVal) = field
        produce emitApply(fnVal: fieldVal, args: callRegisters(args: args), st: takeCallArguments(values: callRegisters(args: args), st: fieldSt), position: position)
      } else {
        produce match lookupAlias(aliases: aliases, name: modName) {
        Some(pref) => {
          let mangled = pref + "_" + rsIdent(name: name)
          if (isModuleValue(sigs: sigs, mangled: mangled) == Yes) {
            let LlvmER(=calleeSt, calleeVal) = emitModuleValue(prefix: pref, name: rsIdent(name: name), st: viewed)
            produce emitApply(fnVal: calleeVal, args: callRegisters(args: args), st: takeCallArguments(values: callRegisters(args: args), st: calleeSt), position: position)
          } else {
          let ordered = resolveCallArgs(
            args: args,
            mangled: mangled,
            pref: pref,
            name: name,
            sigs: sigs,
          )
          produce match ordered {
            None => emitBad(st: viewed),
            Some(args) => {
              let =owned = takeCallArguments(values: args, st: viewed)
              produce match nativeCallTransfer(signature: lookupSignature(sigs: sigs, mangled: mangled)) {
              OwnedInvocation(entry) => emitOwnedFunctionCall(mangled: mangled, entry: entry, args: args, st: owned, position: position),
              ConstructorInvocation => emitConstructorCall(mangled: mangled, args: args, st: owned),
              BorrowedInvocation => emitPrefixedCall(pref: pref, name: name, args: args, prefix: prefix, st: owned),
            }
            },
          }
          }
        },
        None => {
          let ordered = resolveCallArgs(
            args: args,
            mangled: prefix + "_" + rsIdent(name: name),
            pref: "",
            name: name,
            sigs: sigs,
          )
          produce match ordered {
            None => emitBad(st: viewed),
            Some(args) => {
              let =owned = takeCallArguments(values: args, st: viewed)
              produce match nativeCallTransfer(signature: lookupSignature(sigs: sigs, mangled: prefix + "_" + rsIdent(name: name))) {
              OwnedInvocation(entry) => emitOwnedFunctionCall(mangled: prefix + "_" + rsIdent(name: name), entry: entry, args: args, st: owned, position: position),
              ConstructorInvocation => emitConstructorCall(mangled: prefix + "_" + rsIdent(name: name), args: args, st: owned),
              BorrowedInvocation => emitNamedCall(name: name, args: args, prefix: prefix, st: owned),
            }
            },
          }
        },
        }
      },
      _ => {
        let =field = emitRecordField(
          base: base,
          name: name,
          prefix: prefix,
          aliases: aliases,
          st: viewed,
        )
        let LlvmER(=fieldSt, fieldVal) = field
        produce emitApply(fnVal: fieldVal, args: callRegisters(args: args), st: takeCallArguments(values: callRegisters(args: args), st: fieldSt), position: position)
      },
  }
}

function resolveCallArgs(
  args: List<EmittedCallArgument>,
  mangled: String,
  pref: String,
  name: String,
  sigs: SigTable,
): Option<List<String>> {
  // The checked AST synthesizes a unary operand labeled `of`; protocol
  // implementations can name that parameter anything (for example `value`).
  if (util.startsWith(s: name, prefix: "__uno_protocol_") == Yes && match args {
    [EmittedCallArgument(argument: LabeledValue(label: Some("of"), value: _), register: _)] => true,
    _ => false,
  }) {
    return Some(callRegisters(args: args))
  }
  // Reorder when proto is known. Soft-fail (source order) only when the callee
  // is unknown. If a proto is known but labels cannot be ordered → None → emitBad.
  // Prefer: mangled sig → bare name (shape ctors) → stdlib/POSIX protocol.
  let proto = match lookupSig(sigs: sigs, mangled: mangled) {
    Some(ps) => Some(ps),
    None => match lookupSig(sigs: sigs, mangled: name) {
      Some(ps) => Some(ps),
      None => stdlibProto(pref: pref, name: name),
    },
  }
  return match proto {
    None => Some(callRegisters(args: args)),
    Some(ps) => orderLabeledGo(args: effectiveCallArguments(args: args, proto: ps), proto: ps, acc: [], used: []),
  }
}

/// A bare variable is the label-pun form (`f(value)` means
/// `f(value: value)`). Other bare expressions remain positional.
function effectiveCallArguments(
  args: List<EmittedCallArgument>,
  proto: List<String>,
): List<LabeledValue<String>> {
  return match args {
    [] => [],
    [arg, ...rest] => list.prepend(
        item: LabeledValue(label: match arg.argument.label {
          None => match arg.argument.value {
            EVar(name: name, span: _) => if (stringListContains(items: proto, name: name) == Yes) {
              produce Some(name)
            } else {
              produce None
            },
            _ => None,
          },
          Some(label) => Some(label),
        }, value: arg.register),
        onto: effectiveCallArguments(args: rest, proto: proto),
      ),
  }
}

type EmittedCallArgument = EmittedCallArgument(argument: LabeledValue<Expr>, register: String)
type =EmittedCallArguments = EmittedCallArguments(st: =EmitSt, args: List<EmittedCallArgument>)

function callRegisters(args: List<EmittedCallArgument>): List<String> {
  return list.map(over: args, transform: (arg: EmittedCallArgument) => arg.register)
}

/// Arguments run in source order, followed by `later`.
function emitCallArguments(args: List<LabeledValue<Expr>>, later: Uses, prefix: String, aliases: List<Alias>, st: =EmitSt, acc: List<EmittedCallArgument>): =EmittedCallArguments {
  return emitSequencedArguments(
    args: sequencedValues(items: args, values: (item: LabeledValue<Expr>) => [item.value], last: later), prefix: prefix, aliases: aliases, st: st, acc: acc,
  )
}

function emitSequencedArguments(args: List<Sequenced<LabeledValue<Expr>>>, prefix: String, aliases: List<Alias>, st: =EmitSt, acc: List<EmittedCallArgument>): =EmittedCallArguments {
  return match args {
    [] => EmittedCallArguments(st: st, args: list.reverse(of: acc)),
    [Sequenced(arg, later), ...rest] => {
      let LlvmER(=next, value) = emitExprBefore(e: arg.value, later: later, prefix: prefix, aliases: aliases, st: st)
      let EmitSt(=code, meta) = next
      let =rebuilt = EmitSt(code: code, meta: meta)
      produce if (meta.fnDone == Yes) {
        produce EmittedCallArguments(st: rebuilt, args: list.reverse(of: acc))
      } else {
        let =owned = bindOwnedLocal(st: rebuilt, name: None, val: value)
        produce emitSequencedArguments(args: rest, prefix: prefix, aliases: aliases, st: owned,
          acc: list.prepend(item: EmittedCallArgument(argument: arg, register: value), onto: acc))
      }
    },
  }
}

function stringListContains(items: List<String>, name: String): Pred {
  return match items {
    [] => No,
    [item, ...rest] => if (item == name) {
      produce Yes
    } else {
      produce stringListContains(items: rest, name: name)
    },
  }
}

/// Build a wrapper around a value that moves into it.
function emitUnaryCtor(rt: String, args: List<String>, st: =EmitSt): =LlvmER {
  return match args {
    [a, ..._] => {
      let EmitSt(=st1Code, st1Meta) = st
      let t = reservedTemp(meta: st1Meta, offset: 0)
      let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
      let =st2 = appendCode(
        st: st1,
        line: "  " + t + " = call %UnoVal @" + rt + "(%UnoVal " + a + ")\n",
      )
      produce LlvmER(st: st2, val: t)
    },
    [] => {
      let EmitSt(=st1Code, st1Meta) = st
      let t = reservedTemp(meta: st1Meta, offset: 0)
      let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
      let =st2 = appendCode(st: st1, line: "  " + t + " = call %UnoVal @uno_v_none()\n")
      produce LlvmER(st: st2, val: t)
    },
  }
}

function emitNamedCall(
  name: String,
  args: List<String>,
  prefix: String,
  st: =EmitSt,
): =LlvmER {
  if (name == "prepend") {
    let mangled = prefix + "_" + rsIdent(name: name)
    let EmitSt(=viewedCode, viewedMeta) = st
    let =viewed = EmitSt(code: viewedCode, meta: viewedMeta)
    let sigs = viewedMeta.sigs
    return match lookupSig(sigs: sigs, mangled: mangled) {
      Some(_) => emitFnCall(mangled: mangled, args: args, st: viewed),
      None => emitRuntime2(rt: "uno_list_prepend", args: args, st: viewed),
    }
  } else if (name == "append") {
    let mangled = prefix + "_" + rsIdent(name: name)
    let EmitSt(=viewedCode, viewedMeta) = st
    let =viewed = EmitSt(code: viewedCode, meta: viewedMeta)
    let sigs = viewedMeta.sigs
    return match lookupSig(sigs: sigs, mangled: mangled) {
      Some(_) => emitFnCall(mangled: mangled, args: args, st: viewed),
      None => emitBad(st: viewed),
    }
  } else if (name == "rawPrepend") {
    return emitRuntime2(rt: "uno_list_prepend", args: args, st: st)
  } else if (name == "rawNot") {
    return emitRuntime1(rt: "uno_rt_not", args: args, st: st)
  } else if (name == "Entry") {
    return emitFnCall(
      mangled: prefix + "_" + rsIdent(name: name),
      args: args,
      st: st,
    )
  } else if (util.isUpperIdent(name: name) == Yes) {
    return emitCtorCall(name: name, args: args, prefix: prefix, st: st)
  } else {
    let mangled = prefix + "_" + rsIdent(name: name)
    return emitFnCall(mangled: mangled, args: args, st: st)
  }
}

function emitPrefixedCall(
  pref: String,
  name: String,
  args: List<String>,
  prefix: String,
  st: =EmitSt,
): =LlvmER {
  let usePref = if (pref == "") { produce prefix } else { produce pref }
  if (usePref == "uno_float") {
    if (name == "add" || name == "rawAdd") {
      return emitRuntime2(rt: "uno_rt_add", args: args, st: st)
    } else if (name == "sub" || name == "rawSub") {
      return emitRuntime2(rt: "uno_rt_sub", args: args, st: st)
    } else if (name == "mul" || name == "rawMul") {
      return emitRuntime2(rt: "uno_rt_mul", args: args, st: st)
    } else if (name == "div" || name == "rawDiv") {
      return emitRuntime2(rt: "uno_rt_div", args: args, st: st)
    } else if (name == "rem" || name == "rawRem") {
      return emitRuntime2(rt: "uno_rt_rem", args: args, st: st)
    } else if (name == "neg" || name == "rawNeg") {
      return emitRuntime1(rt: "uno_rt_neg", args: args, st: st)
    } else if (name == "eq" || name == "rawEq") {
      return emitRuntime2(rt: "uno_rt_eq", args: args, st: st)
    } else if (name == "lt" || name == "rawLt") {
      return emitRuntime2(rt: "uno_rt_lt", args: args, st: st)
    } else if (name == "le" || name == "rawLe") {
      return emitRuntime2(rt: "uno_rt_le", args: args, st: st)
    } else if (name == "gt" || name == "rawGt") {
      return emitRuntime2(rt: "uno_rt_gt", args: args, st: st)
    } else if (name == "ge" || name == "rawGe") {
      return emitRuntime2(rt: "uno_rt_ge", args: args, st: st)
    } else {
      return emitBad(st: st)
    }
  } else if (usePref == "uno_bytes") {
    if (name == "empty" || name == "loadEmpty") {
      let EmitSt(=st1Code, st1Meta) = st
      let t = reservedTemp(meta: st1Meta, offset: 0)
      let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
      let =st2 = appendCode(st: st1, line: "  " + t + " = call %UnoVal @uno_bytes_empty()\n")
      return LlvmER(st: st2, val: t)
    } else if (name == "fromUtf8" || name == "rawFromUtf8") {
      return emitRuntime1(rt: "uno_bytes_from_utf8", args: args, st: st)
    } else if (name == "toUtf8" || name == "rawToUtf8") {
      return emitRuntime1(rt: "uno_bytes_to_utf8", args: args, st: st)
    } else if (name == "length" || name == "rawLength") {
      return emitRuntime1(rt: "uno_bytes_length", args: args, st: st)
    } else if (name == "concat" || name == "rawConcat") {
      return emitRuntime2(rt: "uno_bytes_concat", args: args, st: st)
    } else if (name == "slice" || name == "rawSlice") {
      return emitRuntime3(rt: "uno_bytes_slice", args: args, st: st)
    } else if (name == "indexOf" || name == "rawIndexOf") {
      return emitRuntime3(rt: "uno_bytes_index_of", args: args, st: st)
    } else if (name == "get" || name == "rawGet") {
      return emitRuntime2(rt: "uno_bytes_get", args: args, st: st)
    } else if (name == "readU8" || name == "rawReadU8") {
      return emitRuntime2(rt: "uno_bytes_read_u8", args: args, st: st)
    } else {
      return emitFnCall(
        mangled: "m_lib_std_uno_bytes_uno_" + rsIdent(name: name),
        args: args,
        st: st,
      )
    }
  } else {
    let mangled = usePref + "_" + rsIdent(name: name)
    return emitFnCall(mangled: mangled, args: args, st: st)
  }
}

function emitRuntime3(rt: String, args: List<String>, st: =EmitSt): =LlvmER {
  return match args {
    [a, b, c, ..._] => {
      let EmitSt(=st1Code, st1Meta) = st
      let t = reservedTemp(meta: st1Meta, offset: 0)
      let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
      let =st2 = appendCode(
        st: st1,
        line: "  " + t + " = call %UnoVal @" + rt
          + "(%UnoVal " + a + ", %UnoVal " + b + ", %UnoVal " + c + ")\n",
      )
      produce LlvmER(st: releaseValues(values: [a, b, c], st: st2), val: t)
    },
    [a, b] => emitRuntime2(rt: rt, args: [a, b], st: st),
    [a] => emitRuntime1(rt: rt, args: [a], st: st),
    [] => emitBad(st: st),
  }
}

function emitRuntime1(rt: String, args: List<String>, st: =EmitSt): =LlvmER {
  return match args {
    [a, ..._] => {
      let EmitSt(=st1Code, st1Meta) = st
      let t = reservedTemp(meta: st1Meta, offset: 0)
      let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
      let =st2 = appendCode(
        st: st1,
        line: "  " + t + " = call %UnoVal @" + rt + "(%UnoVal " + a + ")\n",
      )
      produce LlvmER(st: releaseValues(values: [a], st: st2), val: t)
    },
    [] => {
      let EmitSt(=st1Code, st1Meta) = st
      let t = reservedTemp(meta: st1Meta, offset: 0)
      let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
      let =st2 = appendCode(
        st: st1,
        line: "  " + t + " = call %UnoVal @" + rt + "(%UnoVal "
          + llvmUnitValue(seed: 0) + ")\n",
      )
      produce LlvmER(st: st2, val: t)
    },
  }
}

function emitRuntime2(rt: String, args: List<String>, st: =EmitSt): =LlvmER {
  return match args {
    [a, b, ..._] => {
      let EmitSt(=st1Code, st1Meta) = st
      let t = reservedTemp(meta: st1Meta, offset: 0)
      let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
      let =st2 = appendCode(
        st: st1,
        line: "  " + t + " = call %UnoVal @" + rt + "(%UnoVal " + a + ", %UnoVal " + b + ")\n",
      )
      produce LlvmER(st: releaseValues(values: [a, b], st: st2), val: t)
    },
    [a] => emitRuntime1(rt: rt, args: [a], st: st),
    [] => emitBad(st: st),
  }
}

function emitFnCall(mangled: String, args: List<String>, st: =EmitSt): =LlvmER {
  let EmitSt(=st1Code, st1Meta) = st
  let t = reservedTemp(meta: st1Meta, offset: 0)
  let scalar = signatureScalar(sigs: st1Meta.sigs, mangled: mangled)
  let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
  let argStr = joinArgs(args: args, acc: "", first: Yes)
  let =st2 = appendCode(
    st: st1,
    line: "  " + t + " = call %UnoVal @" + mangled + "(" + argStr + ")\n",
  )
  return emitScalarView(value: t, scalar: scalar, st: releaseValues(values: args, st: st2))
}

function joinArgs(args: List<String>, acc: String, first: Pred): String {
  return match args {
    [] => acc,
    [a, ...rest] => {
      let piece = "%UnoVal " + a
      let next = match first {
        Yes => piece,
        No => acc + ", " + piece,
      }
      produce joinArgs(args: rest, acc: next, first: No)
    },
  }
}

function emitCtorCall(
  name: String,
  args: List<String>,
  prefix: String,
  st: =EmitSt,
): =LlvmER {
  let n = match list.length(of: args) {
    Ok(v) => v,
    Err(_) => 0,
  }
  if (n == 0) {
    let EmitSt(=st1Code, st1Meta) = st
    let t = reservedTemp(meta: st1Meta, offset: 0)
    let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
    let =st2 = appendCode(
      st: st1,
      line: "  " + t + " = call %UnoVal @" + (if (prefix == "") {
        produce name
      } else {
        produce prefix + "_" + name
      }) + "_get()\n",
    )
    return LlvmER(st: st2, val: t)
  } else {
    let mangled = if (prefix == "") { produce name } else { produce prefix + "_" + name }
    return emitFnCall(mangled: mangled, args: args, st: st)
  }
}

type ScalarMatchArms = ScalarMatchArms(
  okBind: Option<String>,
  okBody: Expr,
  errBind: Option<String>,
  errBody: Expr,
)

function checkedArithIntrinsic(op: BinOp): Option<String> {
  return match op {
    OpAdd => Some("llvm.sadd.with.overflow.i64"),
    OpSub => Some("llvm.ssub.with.overflow.i64"),
    OpMul => Some("llvm.smul.with.overflow.i64"),
    _ => None,
  }
}

function matchPayloadBinding(pat: Pattern, name: String): Option<Option<String>> {
  return match pat {
    PResolvedCtor(resolved: resolved) => {
      let layout = ast.resolvedConstructorLayout(resolved: resolved)
      let fields = ast.resolvedConstructorFields(resolved: resolved)
      produce if (layout.name == name) {
        produce match fields {
          [ConstructorPatternField(index: 0, pattern: PBind(name: name, linear: _))] => Some(Some(name)),
          [ConstructorPatternField(index: 0, pattern: PWild)] => Some(None),
          _ => None,
        }
      } else {
        produce None
      }
    },
    _ => None,
  }
}

function matchFailureBinding(pat: Pattern, result: Bool): Option<Option<String>> {
  if (result) {
    return matchPayloadBinding(pat: pat, name: "Err")
  }
  return match pat {
    PResolvedCtor(resolved: resolved) =>
      ast.resolvedConstructorLayout(resolved: resolved).name == "None" ? Some(None) : None,
    _ => None,
  }
}

function matchScalarArms(arms: List<MatchArm>, result: Bool): Option<ScalarMatchArms> {
  let success = result ? "Ok" : "Some"
  return match arms {
    [MatchArm(pattern: p0, guard: None, body: b0), MatchArm(pattern: p1, guard: None, body: b1)] =>
      match matchPayloadBinding(pat: p0, name: success) {
        Some(okBind) => match p1 {
          PWild => Some(ScalarMatchArms(okBind: okBind, okBody: b0, errBind: None, errBody: b1)),
          _ => match matchFailureBinding(pat: p1, result: result) {
            Some(errBind) => Some(ScalarMatchArms(okBind: okBind, okBody: b0, errBind: errBind, errBody: b1)),
            None => None,
          },
        },
        None => match matchFailureBinding(pat: p0, result: result) {
          Some(errBind) => match matchPayloadBinding(pat: p1, name: success) {
            Some(okBind) => Some(ScalarMatchArms(okBind: okBind, okBody: b1, errBind: errBind, errBody: b0)),
            None => None,
          },
          None => None,
        },
      },
    _ => None,
  }
}

/// `failureIr` computes `failure` and runs only on the failing edge, so the
/// successful path stays straight-line.
type =ScalarOutcome = ScalarOutcome(st: =EmitSt, succeeded: String, payload: String, failureIr: String, failure: String)

function emitsCheckedArithmetic(op: BinOp): Pred {
  return match op {
    OpAdd | OpSub | OpMul | OpDiv | OpRem => Yes,
    _ => No,
  }
}

function emitCheckedArithmetic(
  op: BinOp,
  left: Expr,
  right: Expr,
  needError: Bool,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
): =ScalarOutcome {
  let rt = match binRt(op: op) {
    Some(name) => name,
    None => panic("checked arith missing runtime fallback"),
  }
  let EmitSt(=code, meta) = st
  let outerLocals = meta.locals
  let input = [LabeledValue(label: None, value: left), LabeledValue(label: None, value: right)]
  let EmittedCallArguments(=argSt, args) = emitCallArguments(
    args: input, later: noUses(), prefix: prefix, aliases: aliases, st: EmitSt(code: code, meta: meta), acc: [],
  )
  let EmitSt(=st0Code, st0Meta) = argSt
  if (st0Meta.fnDone == Yes) {
    return ScalarOutcome(st: setLocalsWithoutRelease(st: EmitSt(code: st0Code, meta: st0Meta), locals: outerLocals), succeeded: "false", payload: "%zero_val", failureIr: "", failure: "%zero_val")
  }
  let inputRegisters = callRegisters(args: args)
  let leftVal = match inputRegisters { [value, _] => value, _ => panic("native checked arithmetic arity") }
  let rightVal = match inputRegisters { [_, value] => value, _ => panic("native checked arithmetic arity") }
  if (valueScalar(value: leftVal) == StaticInt && valueScalar(value: rightVal) == StaticInt) {
    let ScalarOutcome(=arithmeticSt, succeeded, payload, failureIr, failure) = emitStaticIntArithmetic(
      op: op, left: leftVal, right: rightVal, needError: needError, st: EmitSt(code: st0Code, meta: st0Meta),
    )
    return ScalarOutcome(st: restoreLocals(st: arithmeticSt, locals: outerLocals), succeeded: succeeded, payload: payload, failureIr: failureIr, failure: failure)
  }
  let id = util.intToString(n: st0Meta.tmp)
  let ltag = reservedTemp(meta: st0Meta, offset: 0)
  let rtag = reservedTemp(meta: st0Meta, offset: 1)
  let lInt = reservedTemp(meta: st0Meta, offset: 2)
  let rInt = reservedTemp(meta: st0Meta, offset: 3)
  let bothInt = reservedTemp(meta: st0Meta, offset: 4)
  let lNum = reservedTemp(meta: st0Meta, offset: 5)
  let rNum = reservedTemp(meta: st0Meta, offset: 6)
  let pair = reservedTemp(meta: st0Meta, offset: 7)
  let resNum = reservedTemp(meta: st0Meta, offset: 8)
  let ovf = reservedTemp(meta: st0Meta, offset: 9)
  let boxed = reservedTemp(meta: st0Meta, offset: 10)
  let slowScr = reservedTemp(meta: st0Meta, offset: 11)
  let slowTag = reservedTemp(meta: st0Meta, offset: 12)
  let slowIsOk = reservedTemp(meta: st0Meta, offset: 13)
  let slowVal = reservedTemp(meta: st0Meta, offset: 14)
  let ovfVal = reservedTemp(meta: st0Meta, offset: 15)
  let zero = reservedTemp(meta: st0Meta, offset: 16)
  let min = reservedTemp(meta: st0Meta, offset: 17)
  let negOne = reservedTemp(meta: st0Meta, offset: 18)
  let invalid = reservedTemp(meta: st0Meta, offset: 19)
  let divZeroVal = reservedTemp(meta: st0Meta, offset: 20)
  let success = reservedTemp(meta: st0Meta, offset: 21)
  let payload = reservedTemp(meta: st0Meta, offset: 22)
  let =st1 = reserveTemps(code: st0Code, meta: st0Meta, count: 23)
  let intL = "arith.int." + id
  let slowL = "arith.slow." + id
  let ovfL = "arith.ovf." + id
  let divZeroL = "arith.zero." + id
  let intOkL = "arith.int.ok." + id
  let endL = "arith.end." + id
  let divLike = op == OpDiv || op == OpRem
  let intOp = match checkedArithIntrinsic(op: op) {
    Some(intrinsic) => "  " + pair + " = call { i64, i1 } @" + intrinsic + "(i64 " + lNum + ", i64 " + rNum + ")\n"
      + "  " + resNum + " = extractvalue { i64, i1 } " + pair + ", 0\n"
      + "  " + ovf + " = extractvalue { i64, i1 } " + pair + ", 1\n"
      + "  br i1 " + ovf + ", label %" + ovfL + ", label %" + intOkL + "\n"
      + intOkL + ":\n",
    None => {
      let operation = op == OpDiv ? "sdiv" : "srem"
      produce "  " + zero + " = icmp eq i64 " + rNum + ", 0\n"
        + "  " + min + " = icmp eq i64 " + lNum + ", -9223372036854775808\n"
        + "  " + negOne + " = icmp eq i64 " + rNum + ", -1\n"
        + "  " + ovf + " = and i1 " + min + ", " + negOne + "\n"
        + "  " + invalid + " = or i1 " + zero + ", " + ovf + "\n"
        + "  br i1 " + invalid + ", label %arith.div.failed." + id + ", label %" + intOkL + "\n"
        + "arith.div.failed." + id + ":\n"
        + "  br i1 " + zero + ", label %" + divZeroL + ", label %" + ovfL + "\n"
        + divZeroL + ":\n"
        + (needError ? "  " + divZeroVal + " = call %UnoVal @DivisionByZero_get()\n" : "")
        + "  br label %" + endL + "\n" + intOkL + ":\n"
        + "  " + resNum + " = " + operation + " i64 " + lNum + ", " + rNum + "\n"
    },
  }
  let =st2 = appendCode(
    st: st1,
    line: "  " + ltag + " = extractvalue %UnoVal " + leftVal + ", 0\n"
      + "  " + rtag + " = extractvalue %UnoVal " + rightVal + ", 0\n"
      + "  " + lInt + " = icmp eq i64 " + ltag + ", 1\n"
      + "  " + rInt + " = icmp eq i64 " + rtag + ", 1\n"
      + "  " + bothInt + " = and i1 " + lInt + ", " + rInt + "\n"
      + "  br i1 " + bothInt + ", label %" + intL + ", label %" + slowL + "\n"
      + intL + ":\n"
      + "  " + lNum + " = extractvalue %UnoVal " + leftVal + ", 1\n"
      + "  " + rNum + " = extractvalue %UnoVal " + rightVal + ", 1\n"
      + intOp
      + "  " + boxed + " = insertvalue %UnoVal { i64 1, i64 0 }, i64 " + resNum + ", 1\n"
      + "  br label %" + endL + "\n"
      + slowL + ":\n"
      + "  " + slowScr + " = call %UnoVal @" + rt + "(%UnoVal " + leftVal + ", %UnoVal " + rightVal + ")\n"
      + "  " + slowTag + " = call i64 @uno_arc_wrapper_semantic_tag(%UnoVal " + slowScr + ")\n"
      + "  " + slowIsOk + " = icmp eq i64 " + slowTag + ", 6\n"
      + "  " + slowVal + " = call %UnoVal @uno_arc_wrapper_project(%UnoVal " + slowScr + ")\n"
      + releaseValuesIr(values: [slowScr])
      + "  br label %" + endL + "\n"
      + ovfL + ":\n"
      + (needError ? "  " + ovfVal + " = call %UnoVal @Overflow_get()\n" : "")
      + "  br label %" + endL + "\n"
      + endL + ":\n"
      + "  " + success + " = phi i1 [ true, %" + intOkL + " ], [ " + slowIsOk + ", %" + slowL + " ], [ false, %" + ovfL + " ]"
      + (divLike ? ", [ false, %" + divZeroL + " ]" : "") + "\n"
      + "  " + payload + " = phi %UnoVal [ " + boxed + ", %" + intOkL + " ], [ " + slowVal + ", %" + slowL + " ], [ "
      + (needError ? ovfVal : "zeroinitializer") + ", %" + ovfL + " ]"
      + (divLike ? ", [ " + (needError ? divZeroVal : "zeroinitializer") + ", %" + divZeroL + " ]" : "") + "\n",
  )
  return ScalarOutcome(st: restoreLocals(st: st2, locals: outerLocals), succeeded: success, payload: payload, failureIr: "", failure: payload)
}

/// Checked arithmetic on operands already proven Int. Overflow and division
/// by zero keep their exact error values, built only on the failing edge.
function emitStaticIntArithmetic(op: BinOp, left: String, right: String, needError: Bool, st: =EmitSt): =ScalarOutcome {
  let EmitSt(=code, meta) = st
  let leftWord = reservedTemp(meta: meta, offset: 0)
  let rightWord = reservedTemp(meta: meta, offset: 1)
  let pair = reservedTemp(meta: meta, offset: 2)
  let word = reservedTemp(meta: meta, offset: 3)
  let failed = reservedTemp(meta: meta, offset: 4)
  let succeeded = reservedTemp(meta: meta, offset: 5)
  let payload = scalarRegister(scalar: StaticInt, register: reservedTemp(meta: meta, offset: 6))
  let zero = reservedTemp(meta: meta, offset: 7)
  let minimum = reservedTemp(meta: meta, offset: 8)
  let negativeOne = reservedTemp(meta: meta, offset: 9)
  let overflowed = reservedTemp(meta: meta, offset: 10)
  let divisor = reservedTemp(meta: meta, offset: 11)
  let overflowError = reservedTemp(meta: meta, offset: 12)
  let divisionError = reservedTemp(meta: meta, offset: 13)
  let error = reservedTemp(meta: meta, offset: 14)
  let intrinsic = checkedArithIntrinsic(op: op)
  let operation = match intrinsic {
    Some(name) => "  " + pair + " = call { i64, i1 } @" + name + "(i64 " + leftWord + ", i64 " + rightWord + ")\n"
      + "  " + word + " = extractvalue { i64, i1 } " + pair + ", 0\n"
      + "  " + failed + " = extractvalue { i64, i1 } " + pair + ", 1\n",
    // Substituting a divisor of 1 keeps the unconditional division defined.
    None => "  " + zero + " = icmp eq i64 " + rightWord + ", 0\n"
      + "  " + minimum + " = icmp eq i64 " + leftWord + ", -9223372036854775808\n"
      + "  " + negativeOne + " = icmp eq i64 " + rightWord + ", -1\n"
      + "  " + overflowed + " = and i1 " + minimum + ", " + negativeOne + "\n"
      + "  " + failed + " = or i1 " + zero + ", " + overflowed + "\n"
      + "  " + divisor + " = select i1 " + failed + ", i64 1, i64 " + rightWord + "\n"
      + "  " + word + " = " + (op == OpDiv ? "sdiv" : "srem") + " i64 " + leftWord + ", " + divisor + "\n",
  }
  let overflowIr = "  " + overflowError + " = call %UnoVal @Overflow_get()\n"
  let failureIr = match intrinsic {
    Some(_) => overflowIr,
    None => overflowIr
      + "  " + divisionError + " = call %UnoVal @DivisionByZero_get()\n"
      + "  " + error + " = select i1 " + zero + ", %UnoVal " + divisionError + ", %UnoVal " + overflowError + "\n",
  }
  let failure = match intrinsic { Some(_) => overflowError, None => error }
  return ScalarOutcome(
    st: appendCode(
      st: reserveTemps(code: code, meta: meta, count: 15),
      line: "  " + leftWord + " = extractvalue %UnoVal " + left + ", 1\n"
        + "  " + rightWord + " = extractvalue %UnoVal " + right + ", 1\n"
        + operation
        + "  " + succeeded + " = xor i1 " + failed + ", true\n"
        + "  " + payload + " = insertvalue %UnoVal { i64 1, i64 0 }, i64 " + word + ", 1\n",
    ),
    succeeded: succeeded,
    payload: payload,
    failureIr: needError ? failureIr : "",
    failure: needError ? failure : "zeroinitializer",
  )
}

function emitScalarMatch(outcome: =ScalarOutcome, matched: ScalarMatchArms, prefix: String, aliases: List<Alias>, position: ExprPosition): =LlvmER {
  let ScalarOutcome(=st, success, payload, failureIr, failure) = outcome
  let EmitSt(=code, meta) = st
  if (meta.fnDone == Yes) {
    return LlvmER(st: EmitSt(code: code, meta: meta), val: "%zero_val")
  }
  let outerLocals = meta.locals
  let id = util.intToString(n: meta.tmp)
  let slot = reservedTemp(meta: meta, offset: 0)
  let okL = "scalar.ok." + id
  let errL = "scalar.err." + id
  let endL = "scalar.end." + id
  let =reserved = reserveTemps(code: code, meta: meta, count: 1)
  let =allocated = match position {
    ValuePosition => allocateFrameSlot(slot: slot, storage: "%UnoVal", st: reserved),
    ReturnPosition => reserved,
  }
  let =st2 = appendCode(st: allocated, line: "  br i1 " + success + ", label %" + okL + ", label %" + errL + "\n" + okL + ":\n")
  let =okBound = match matched.okBind {
    Some(name) => bindOwnedLocal(st: st2, name: Some(rsIdent(name: name)), val: payload),
    None => releaseValues(values: [payload], st: st2),
  }
  let =okBody = match matched.okBody {
    EBlock(items: items, span: _) => emitArmBlock(
      items: sequencedBlock(items: items), cleanupLocals: outerLocals, slot: slot, endL: endL,
      prefix: prefix, aliases: aliases, st: okBound, last: "%zero_val", position: position, exitPosition: position,
    ),
    EReturn(inner: inner, span: _) => emitExpr(e: inner, prefix: prefix, aliases: aliases, st: okBound, position: ReturnPosition),
    _ => emitExpr(e: matched.okBody, prefix: prefix, aliases: aliases, st: okBound, position: position),
  }
  let LlvmER(=okBodySt, okBodyVal) = match position {
    ReturnPosition => finishFunctionReturn(result: okBody),
    ValuePosition => okBody,
  }
  let EmitSt(=okB1Code, okB1Meta) = okBodySt
  let =okB1 = EmitSt(code: okB1Code, meta: okB1Meta)
  let okDone = okB1Meta.fnDone
  let =afterOk = if (okDone == Yes) {
    produce clearFnDone(st: setLocalsWithoutRelease(st: okB1, locals: outerLocals))
  } else {
    let =cleaned = restoreLocals(st: okB1, locals: outerLocals)
    produce appendCode(
      st: storeResult(value: okBodyVal, slot: slot, st: cleaned),
      line: "  br label %" + endL + "\n",
    )
  }
  let =errStart = appendCode(st: afterOk, line: errL + ":\n" + failureIr)
  let =errBound = match matched.errBind {
    Some(name) => bindOwnedLocal(st: errStart, name: Some(rsIdent(name: name)), val: failure),
    None => releaseValues(values: [failure], st: errStart),
  }
  let =errBody = match matched.errBody {
    EBlock(items: items, span: _) => emitArmBlock(
      items: sequencedBlock(items: items), cleanupLocals: outerLocals, slot: slot, endL: endL,
      prefix: prefix, aliases: aliases, st: errBound, last: "%zero_val", position: position, exitPosition: position,
    ),
    EReturn(inner: inner, span: _) => emitExpr(e: inner, prefix: prefix, aliases: aliases, st: errBound, position: ReturnPosition),
    _ => emitExpr(e: matched.errBody, prefix: prefix, aliases: aliases, st: errBound, position: position),
  }
  let LlvmER(=errBodySt, errBodyVal) = match position {
    ReturnPosition => finishFunctionReturn(result: errBody),
    ValuePosition => errBody,
  }
  let EmitSt(=errB1Code, errB1Meta) = errBodySt
  let =errB1 = EmitSt(code: errB1Code, meta: errB1Meta)
  let errDone = errB1Meta.fnDone
  let =afterErr = if (errDone == Yes) {
    produce setLocalsWithoutRelease(st: errB1, locals: outerLocals)
  } else {
    let =cleaned = restoreLocals(st: errB1, locals: outerLocals)
    produce appendCode(
      st: storeResult(value: errBodyVal, slot: slot, st: cleaned),
      line: "  br label %" + endL + "\n",
    )
  }
  return match position {
    ReturnPosition => LlvmER(st: markFnDone(st: afterErr), val: "%zero_val"),
    ValuePosition => {
      let =joined = appendCode(st: clearFnDone(st: afterErr), line: endL + ":\n")
      let LlvmER(=j2, out) = loadResult(slot: slot, st: joined)
      produce LlvmER(st: setLocalsWithoutRelease(st: j2, locals: outerLocals), val: out)
    },
  }
}

function emitScalarTry(outcome: =ScalarOutcome): =LlvmER {
  let ScalarOutcome(=st, success, payload, failureIr, failure) = outcome
  let EmitSt(=code, meta) = st
  if (meta.fnDone == Yes) {
    return LlvmER(st: EmitSt(code: code, meta: meta), val: "%zero_val")
  }
  let id = util.intToString(n: meta.tmp)
  let boxed = reservedTemp(meta: meta, offset: 0)
  let okL = "try.ok." + id
  let errL = "try.err." + id
  let =reserved = reserveTemps(code: code, meta: meta, count: 1)
  // The failure escapes through the Result ABI. Both checked arithmetic
  // errors have immutable static wrappers in that ABI.
  return LlvmER(st: appendCode(st: reserved, line: "  br i1 " + success + ", label %" + okL + ", label %" + errL + "\n"
    + errL + ":\n" + failureIr
    + "  " + boxed + " = call %UnoVal @uno_core_arithmetic_err(%UnoVal " + failure + ")\n"
    + releaseValuesIr(values: [failure])
    + releaseLocalValuesIr(locals: meta.locals)
    + "  ret %UnoVal " + boxed + "\n" + okL + ":\n"), val: payload)
}

type ByteMatch = ByteResult | ByteOption

function byteMatchKind(callee: Expr, prefix: String, aliases: List<Alias>, meta: EmitMeta): Option<ByteMatch> {
  let member = match callee {
    EField(base: EVar(name: _, span: _), name: name, span: _) | EVar(name: name, span: _) => name,
    _ => "",
  }
  if (member != "readU8" && member != "get") {
    return None
  }
  let bytesPrefix = manglePath(path: modules.libraryPath(relative: "std/uno/bytes.uno"))
  let fromBytes = match callee {
    EField(base: EVar(name: moduleName, span: _), name: _, span: _) =>
      isLocalBound(locals: meta.locals, name: rsIdent(name: moduleName)) == No
        && isModuleValue(sigs: meta.sigs, mangled: prefix + "_" + rsIdent(name: moduleName)) == No
        && lookupAlias(aliases: aliases, name: moduleName) == Some(bytesPrefix),
    EVar(name: name, span: _) =>
      prefix == bytesPrefix && isLocalBound(locals: meta.locals, name: rsIdent(name: name)) == No,
    _ => false,
  }
  return if (fromBytes) {
    produce Some(member == "readU8" ? ByteResult : ByteOption)
  } else {
    produce None
  }
}

function emitByteRead(args: List<LabeledValue<Expr>>, needError: Bool, prefix: String, aliases: List<Alias>, st: =EmitSt): =ScalarOutcome {
  let EmitSt(=code, meta) = st
  let outerLocals = meta.locals
  let borrowedSlot = match args {
    [LabeledValue(label: Some("of"), value: EVar(name: name, span: _)), LabeledValue(label: Some("at"), value: _)] =>
      lookupLocalSlot(locals: outerLocals, name: rsIdent(name: name)),
    _ => None,
  }
  let =arguments = match borrowedSlot {
    Some(local) => match args {
      [dataArg, atArg] => {
        // A shared local stays alive while evaluating the index and loading
        // the byte. This path needs neither a new retain nor a temporary owner.
        let data = reservedTemp(meta: meta, offset: 0)
        let =reserved = reserveTemps(code: code, meta: meta, count: 1)
        let =loaded = appendCode(st: reserved, line: "  " + data + " = load %UnoVal, ptr " + local.slot + "\n")
        produce emitCallArguments(args: [atArg], later: usesOf(items: [dataArg.value]), prefix: prefix, aliases: aliases, st: loaded,
          acc: [EmittedCallArgument(argument: dataArg, register: data)])
      },
      _ => panic("native byte read arity"),
    },
    None => emitCallArguments(args: args, later: noUses(), prefix: prefix, aliases: aliases, st: EmitSt(code: code, meta: meta), acc: []),
  }
  let EmittedCallArguments(=argSt, evaluated) = arguments
  let EmitSt(=argCode, argMeta) = argSt
  if (argMeta.fnDone == Yes) {
    return ScalarOutcome(st: setLocalsWithoutRelease(st: EmitSt(code: argCode, meta: argMeta), locals: outerLocals), succeeded: "false", payload: "%zero_val", failureIr: "", failure: "%zero_val")
  }
  let labels = ["of", "at"]
  let ordered = orderLabeledGo(args: effectiveCallArguments(args: evaluated, proto: labels), proto: labels, acc: [], used: [])
  let data = match ordered { Some([value, _]) => value, _ => panic("native byte read missing input") }
  let index = match ordered { Some([_, value]) => value, _ => panic("native byte read missing index") }
  let id = util.intToString(n: argMeta.tmp)
  let readL = "byte.read." + id
  let failL = "byte.fail." + id
  let endL = "byte.end." + id
  let at = reservedTemp(meta: argMeta, offset: 0)
  let length = reservedTemp(meta: argMeta, offset: 1)
  let valid = reservedTemp(meta: argMeta, offset: 2)
  let bytesPtr = reservedTemp(meta: argMeta, offset: 3)
  let address = reservedTemp(meta: argMeta, offset: 4)
  let byte = reservedTemp(meta: argMeta, offset: 5)
  let number = reservedTemp(meta: argMeta, offset: 6)
  let scalar = reservedTemp(meta: argMeta, offset: 7)
  let error = reservedTemp(meta: argMeta, offset: 8)
  let payload = scalarRegister(scalar: StaticInt, register: reservedTemp(meta: argMeta, offset: 9))
  let header = reservedTemp(meta: argMeta, offset: 10)
  let lengthPtr = reservedTemp(meta: argMeta, offset: 11)
  let storagePtr = reservedTemp(meta: argMeta, offset: 12)
  let =reserved = reserveTemps(code: argCode, meta: argMeta, count: 13)
  let =emitted = appendCode(st: reserved, line: "  " + at + " = call i64 @uno_as_int(%UnoVal " + index + ")\n"
    + "  " + header + " = call ptr @uno_arc_string_header(%UnoVal " + data + ")\n"
    + "  " + lengthPtr + " = getelementptr %UnoArcString, ptr " + header + ", i64 0, i32 1\n"
    + "  " + length + " = load i64, ptr " + lengthPtr + ", align 8\n"
    + "  " + valid + " = icmp ult i64 " + at + ", " + length + "\n"
    + "  br i1 " + valid + ", label %" + readL + ", label %" + failL + "\n"
    + readL + ":\n"
    + "  " + storagePtr + " = getelementptr %UnoArcString, ptr " + header + ", i64 0, i32 6\n"
    + "  " + bytesPtr + " = load ptr, ptr " + storagePtr + ", align 8\n"
    + "  " + address + " = getelementptr i8, ptr " + bytesPtr + ", i64 " + at + "\n"
    + "  " + byte + " = load i8, ptr " + address + ", align 1\n"
    + "  " + number + " = zext i8 " + byte + " to i64\n"
    + "  " + scalar + " = insertvalue %UnoVal { i64 1, i64 0 }, i64 " + number + ", 1\n"
    + "  br label %" + endL + "\n" + failL + ":\n"
    + "  br label %" + endL + "\n" + endL + ":\n"
    + "  " + payload + " = phi %UnoVal [ " + scalar + ", %" + readL + " ], [ { i64 1, i64 0 }, %" + failL + " ]\n")
  return ScalarOutcome(
    st: restoreLocals(st: emitted, locals: outerLocals),
    succeeded: valid,
    payload: payload,
    failureIr: needError ? "  " + error + " = call %UnoVal @OutOfRange_get()\n" : "",
    failure: needError ? error : "zeroinitializer",
  )
}

function emitMatch(
  scrut: Expr,
  arms: List<MatchArm>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt, position: ExprPosition): =LlvmER {
  return match scrut {
    EBinary(op: op, left: left, right: right, span: _) if emitsCheckedArithmetic(op: op) == Yes => match matchScalarArms(arms: arms, result: true) {
      Some(matched) => {
        let EmitSt(=code, meta) = st
        let =pending = beginPendingReads(later: usesBeforeArms(arms: arms, after: noUses()), st: EmitSt(code: code, meta: meta))
        let =outcome = emitCheckedArithmetic(op: op, left: left, right: right, needError: match matched.errBind { Some(_) => true, None => false }, prefix: prefix, aliases: aliases, st: pending)
        produce emitScalarMatch(
          outcome: endOutcomeReads(before: meta.locals, outcome: outcome),
          matched: matched, prefix: prefix, aliases: aliases, position: position,
        )
      },
      None => emitMatchGeneral(scrut: scrut, arms: arms, prefix: prefix, aliases: aliases, st: st, position: position),
    },
    ECall(callee: callee, args: args, span: _) => {
      let EmitSt(=code, meta) = st
      let =viewed = EmitSt(code: code, meta: meta)
      produce match byteMatchKind(callee: callee, prefix: prefix, aliases: aliases, meta: meta) {
        Some(kind) => match matchScalarArms(arms: arms, result: kind == ByteResult) {
          Some(matched) => {
            let =pending = beginPendingReads(later: usesBeforeArms(arms: arms, after: noUses()), st: viewed)
            let =outcome = emitByteRead(args: args, needError: match matched.errBind { Some(_) => true, None => false }, prefix: prefix, aliases: aliases, st: pending)
            produce emitScalarMatch(
              outcome: endOutcomeReads(before: meta.locals, outcome: outcome),
              matched: matched, prefix: prefix, aliases: aliases, position: position,
            )
          },
          None => emitMatchGeneral(scrut: scrut, arms: arms, prefix: prefix, aliases: aliases, st: viewed, position: position),
        },
        None => emitMatchGeneral(scrut: scrut, arms: arms, prefix: prefix, aliases: aliases, st: viewed, position: position),
      }
    },
    _ => emitMatchGeneral(scrut: scrut, arms: arms, prefix: prefix, aliases: aliases, st: st, position: position),
  }
}

function endOutcomeReads(before: List<Local>, outcome: =ScalarOutcome): =ScalarOutcome {
  let ScalarOutcome(=st, succeeded, payload, failureIr, failure) = outcome
  return ScalarOutcome(st: endPendingReads(before: before, st: st), succeeded: succeeded, payload: payload, failureIr: failureIr, failure: failure)
}

function emitMatchGeneral(
  scrut: Expr,
  arms: List<MatchArm>,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt, position: ExprPosition): =LlvmER {
  let LlvmER(=scrutSt, scrutVal) = emitExprBefore(e: scrut, later: usesBeforeArms(arms: arms, after: noUses()), prefix: prefix, aliases: aliases, st: st)
  let EmitSt(=scrutSt1Code, scrutSt1Meta) = scrutSt
  let =scrutSt1 = EmitSt(code: scrutSt1Code, meta: scrutSt1Meta)
  let scrutTmp = scrutSt1Meta.tmp
  let outerLocals = scrutSt1Meta.locals
  let EmitSt(=st1Code, st1Meta) = scrutSt1
  let slot = reservedTemp(meta: st1Meta, offset: 0)
  let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
  let id = util.intToString(n: scrutTmp)
  let endL = "match.end." + id
  let =st2 = allocateFrameSlot(slot: slot, storage: "%UnoVal", st: st1)
  let =owned = bindOwnedLocal(st: st2, name: None, val: scrutVal)
  let =st3 = emitArms(
    arms: sequencedArms(arms: arms),
    scr: scrutVal,
    slot: slot,
    endL: endL,
    prefix: prefix,
    aliases: aliases,
    st: owned,
    i: 0, position: position)
  return match position {
    ReturnPosition => LlvmER(st: markFnDone(st: appendCode(st: st3,
      line: "  call void @uno_panic_match(%UnoVal " + scrutVal + ")\n  unreachable\n")), val: "%zero_val"),
    ValuePosition => {
  let =st4 = appendCode(
    st: st3,
    line: "  call void @uno_panic_match(%UnoVal " + scrutVal + ")\n  unreachable\n" + endL + ":\n",
  )
  let LlvmER(=st6, out) = loadResult(slot: slot, st: st4)
  produce LlvmER(st: restoreLocals(st: st6, locals: outerLocals), val: out)
    },
  }
}

function emitArms(
  arms: List<Sequenced<MatchArm>>,
  scr: String,
  slot: String,
  endL: String,
  prefix: String,
  aliases: List<Alias>,
  st: =EmitSt,
  i: Int, position: ExprPosition): =EmitSt {
  return match arms {
    [] => st,
    [Sequenced(arm, later), ...rest] => {
        let EmitSt(=armStCode, armStMeta) = st
        let =armSt = EmitSt(code: armStCode, meta: armStMeta)
        let armTmp = armStMeta.tmp
        let armLocals = armStMeta.locals
        let id = util.intToString(n: armTmp) + "." + util.intToString(n: i)
        let bodyL = "match.arm." + id
        let nextL = "match.next." + id
        let guardFailL = "match.guard.fail." + id
        let LlvmCR(=conditionSt, conditionVal) = emitPatCond(pat: arm.pattern, scr: scr, st: clearFnDone(st: armSt))
        let =st1 = appendCode(
          st: conditionSt,
          line: "  br i1 " + conditionVal + ", label %" + bodyL + ", label %" + nextL + "\n"
            + bodyL + ":\n",
        )
        // A selected arm consumes the scrutinee before its body runs, so fields
        // whose only other owner was the scrutinee become unique in the body.
        let giveUpScrutinee = match temporaryOwnerSlot(locals: armLocals, register: scr) {
          None => "",
          Some(owner) => "  store %UnoVal zeroinitializer, ptr " + owner + "\n",
        }
        let =stBody = match arm.guard {
          None => emitOwnedPatBinds(pat: arm.pattern, scr: scr, later: usesOf(items: [arm.body]), st: appendCode(st: st1, line: giveUpScrutinee)),
          Some(condition) => {
            // A failed guard leaves the scrutinee to the next arm, so the guard
            // sees borrowed bindings and the block is never rebuilt in place.
            let =st2 = emitPatBinds(pat: arm.pattern, scr: scr, st: appendCode(
              st: st1,
              line: if (patternTransfersScr(pat: arm.pattern) == Yes) { produce retainValuesIr(values: [scr]) } else { produce "" },
            ))
            let LlvmER(=guardSt, guardVal) = emitExprBefore(
              e: condition,
              later: usesBefore(e: arm.body, after: later),
              prefix: prefix,
              aliases: aliases,
              st: st2)
            let EmitSt(=guardSt1Code, guardSt1Meta) = guardSt
            let =guardSt1 = EmitSt(code: guardSt1Code, meta: guardSt1Meta)
            let guardLocals = guardSt1Meta.locals
            let EmitSt(=stG1Code, stG1Meta) = guardSt1
            let raw = reservedTemp(meta: stG1Meta, offset: 0)
            let =stG1 = reserveTemps(code: stG1Code, meta: stG1Meta, count: 1)
            let guardBodyL = "match.guard." + id
            let =branched = appendCode(
              st: stG1,
              line: truthIr(bit: raw, value: guardVal)
                + "  br i1 " + raw + ", label %" + guardBodyL + ", label %" + guardFailL + "\n"
                + guardFailL + ":\n",
            )
            let =failedClean = restoreLocals(st: branched, locals: armLocals)
            produce setLocalsWithoutRelease(
              st: appendCode(
                st: failedClean,
                line: "  br label %" + nextL + "\n" + guardBodyL + ":\n"
                  + giveUpScrutinee + releaseValuesIr(values: [scr]),
              ),
              locals: guardLocals,
            )
          },
        }
        // Prefer emitExpr for arm bodies. Use emitBlock only when the arm is an
        // explicit block (so early `return` inside `{ ... }` still works).
        let LlvmER(=bodySt, bodyVal) = match arm.body {
          EBlock(items: items, span: _) =>
            emitArmBlock(
              items: sequencedBlock(items: items),
              cleanupLocals: armLocals,
              slot: slot,
              endL: endL,
              prefix: prefix,
              aliases: aliases,
              st: stBody,
              last: "%zero_val", position: position, exitPosition: position),
          EReturn(inner: inner, span: _) => emitExpr(e: inner, prefix: prefix, aliases: aliases, st: stBody, position: ReturnPosition),
          _ => emitExpr(e: arm.body, prefix: prefix, aliases: aliases, st: stBody, position: position),
        }
        let EmitSt(=bodySt1Code, bodySt1Meta) = bodySt
        let =bodySt1 = EmitSt(code: bodySt1Code, meta: bodySt1Meta)
        let bodyDone = bodySt1Meta.fnDone
        let =st3 = if (bodyDone == Yes) {
          // `emitArmBlock` already emitted either a function return or an arm
          // produce edge. Both edges own their cleanup; continue codegen at
          // the pattern-failure label without appending after the terminator.
          produce appendCode(
            st: clearFnDone(st: setLocalsWithoutRelease(st: bodySt1, locals: armLocals)),
            line: nextL + ":\n",
          )
        } else {
          let =cleaned = restoreLocals(st: bodySt1, locals: armLocals)
          produce appendCode(
            st: storeResult(value: bodyVal, slot: slot, st: cleaned),
            line: "  br label %" + endL + "\n"
              + nextL + ":\n",
          )
        }
        produce emitArms(
          arms: rest,
          scr: scr,
          slot: slot,
          endL: endL,
          prefix: prefix,
          aliases: aliases,
          st: st3,
          i: match i + 1 {
            Ok(v) => v,
            Err(_) => i,
          }, position: position)
    },
  }
}

type =LlvmCR = LlvmCR(st: =EmitSt, val: String)

function emitPatCond(pat: Pattern, scr: String, st: =EmitSt): =LlvmCR {
  return match pat {
    PAlias(pattern: pattern, name: _) => emitPatCond(pat: pattern, scr: scr, st: st),
    PWild => {
      let EmitSt(=st1Code, st1Meta) = st
      let t = reservedTemp(meta: st1Meta, offset: 0)
      let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
      let =st2 = appendCode(st: st1, line: "  " + t + " = add i1 0, 1\n")
      produce LlvmCR(st: st2, val: t)
    },
    PBind(name: _, linear: _) => {
      let EmitSt(=st1Code, st1Meta) = st
      let t = reservedTemp(meta: st1Meta, offset: 0)
      let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
      let =st2 = appendCode(st: st1, line: "  " + t + " = add i1 0, 1\n")
      produce LlvmCR(st: st2, val: t)
    },
    PLitInt(value: v) => {
      let EmitSt(=st5Code, st5Meta) = st
      let tag = reservedTemp(meta: st5Meta, offset: 0)
      let pay = reservedTemp(meta: st5Meta, offset: 1)
      let c1 = reservedTemp(meta: st5Meta, offset: 2)
      let c2 = reservedTemp(meta: st5Meta, offset: 3)
      let c = reservedTemp(meta: st5Meta, offset: 4)
      let =st5 = reserveTemps(code: st5Code, meta: st5Meta, count: 5)
      let =st6 = appendCode(
        st: st5,
        line: "  " + tag + " = extractvalue %UnoVal " + scr + ", 0\n"
          + "  " + pay + " = extractvalue %UnoVal " + scr + ", 1\n"
          + "  " + c1 + " = icmp eq i64 " + tag + ", 1\n"
          + "  " + c2 + " = icmp eq i64 " + pay + ", " + util.intToString(n: v) + "\n"
          + "  " + c + " = and i1 " + c1 + ", " + c2 + "\n",
      )
      produce LlvmCR(st: st6, val: c)
    },
    PLitBool(value: v) => {
      let bv = if (v) {
        produce 1
      } else {
        produce 0
      }
      let EmitSt(=st5Code, st5Meta) = st
      let tag = reservedTemp(meta: st5Meta, offset: 0)
      let pay = reservedTemp(meta: st5Meta, offset: 1)
      let c1 = reservedTemp(meta: st5Meta, offset: 2)
      let c2 = reservedTemp(meta: st5Meta, offset: 3)
      let c = reservedTemp(meta: st5Meta, offset: 4)
      let =st5 = reserveTemps(code: st5Code, meta: st5Meta, count: 5)
      let =st6 = appendCode(
        st: st5,
        line: "  " + tag + " = extractvalue %UnoVal " + scr + ", 0\n"
          + "  " + pay + " = extractvalue %UnoVal " + scr + ", 1\n"
          + "  " + c1 + " = icmp eq i64 " + tag + ", 2\n"
          + "  " + c2 + " = icmp eq i64 " + pay + ", " + util.intToString(n: bv) + "\n"
          + "  " + c + " = and i1 " + c1 + ", " + c2 + "\n",
      )
      produce LlvmCR(st: st6, val: c)
    },
    PLitVoid => {
      let EmitSt(=st2Code, st2Meta) = st
      let tag = reservedTemp(meta: st2Meta, offset: 0)
      let c = reservedTemp(meta: st2Meta, offset: 1)
      let =st2 = reserveTemps(code: st2Code, meta: st2Meta, count: 2)
      let =st3 = appendCode(
        st: st2,
        line: "  " + tag + " = extractvalue %UnoVal " + scr + ", 0\n"
          + "  " + c + " = icmp eq i64 " + tag + ", 0\n",
      )
      produce LlvmCR(st: st3, val: c)
    },
    PLitStr(value: v) => {
      let =st1 = internStr(st: st, s: v)
      let EmitSt(=st1aCode, st1aMeta) = st1
      let =st1a = EmitSt(code: st1aCode, meta: st1aMeta)
      let strs = st1aMeta.strs
      let id = strId(strs: strs, s: v)
      let blen = string.utf8ByteLength(of: v)
      let isAscii = blen == string.length(of: v)
      let EmitSt(=st4Code, st4Meta) = st1a
      let lit = isAscii ? llvmStringObject(id: id) : reservedTemp(meta: st4Meta, offset: 0)
      let equal = reservedTemp(meta: st4Meta, offset: 1)
      let t = reservedTemp(meta: st4Meta, offset: 2)
      let =st4 = reserveTemps(code: st4Code, meta: st4Meta, count: 3)
      let =st5 = appendCode(
        st: st4,
        line: (isAscii ? "" : "  " + lit + " = call %UnoVal @uno_v_str(ptr @.str."
            + util.intToString(n: id) + ", i64 " + util.intToString(n: blen) + ")\n")
          + "  " + equal + " = call %UnoVal @uno_rt_eq(%UnoVal " + scr
          + ", %UnoVal " + lit + ")\n"
          + "  " + t + " = call i1 @uno_as_bool(%UnoVal " + equal + ")\n"
          + releaseValuesIr(values: [lit]),
      )
      produce LlvmCR(st: st5, val: t)
    },
    PCtor(name: name, args: _) => panic("unresolved constructor pattern reached native codegen: " + name),
    PResolvedCtor(resolved: resolved) => emitConstructorCond(resolved: resolved, scr: scr, st: st),
    PList(items: items, rest: rest) => {
      let n = match list.length(of: items) {
        Ok(v) => v,
        Err(_) => 0,
      }
      let EmitSt(=st6Code, st6Meta) = st
      let tag = reservedTemp(meta: st6Meta, offset: 0)
      let tagKind = reservedTemp(meta: st6Meta, offset: 1)
      let isL = reservedTemp(meta: st6Meta, offset: 2)
      let len = reservedTemp(meta: st6Meta, offset: 3)
      let cLen = reservedTemp(meta: st6Meta, offset: 4)
      let c = reservedTemp(meta: st6Meta, offset: 5)
      let conditionSlot = reservedTemp(meta: st6Meta, offset: 6)
      let branchId = util.intToString(n: st6Meta.tmp)
      let lengthLabel = "pat.list.length." + branchId
      let skipLabel = "pat.list.shape.skip." + branchId
      let joinLabel = "pat.list.shape.join." + branchId
      let =st6 = reserveTemps(code: st6Code, meta: st6Meta, count: 7)
      let cmp = match rest {
        None => "eq",
        Some(_) => "sge",
      }
      let =st7 = appendCode(
        st: allocateFrameSlot(slot: conditionSlot, storage: "i1", st: st6),
        line: "  " + tag + " = extractvalue %UnoVal " + scr + ", 0\n"
          + "  " + tagKind + " = and i64 " + tag + ", 255\n"
          + "  " + isL + " = icmp eq i64 " + tagKind + ", 14\n"
          + "  br i1 " + isL + ", label %" + lengthLabel + ", label %" + skipLabel + "\n"
          + skipLabel + ":\n"
          + "  store i1 false, ptr " + conditionSlot + "\n"
          + "  br label %" + joinLabel + "\n"
          + lengthLabel + ":\n"
          + "  " + len + " = call i64 @uno_list_len(%UnoVal " + scr + ")\n"
          + "  " + cLen + " = icmp " + cmp + " i64 " + len + ", "
          + util.intToString(n: n) + "\n"
          + "  store i1 " + cLen + ", ptr " + conditionSlot + "\n"
          + "  br label %" + joinLabel + "\n"
          + joinLabel + ":\n"
          + "  " + c + " = load i1, ptr " + conditionSlot + "\n",
      )
      produce emitListItemConds(items: items, scr: scr, st: st7, acc: c, i: 0)
    },
  }
}

function emitConstructorCond(resolved: ResolvedConstructorPattern, scr: String, st: =EmitSt): =LlvmCR {
  let layout = ast.resolvedConstructorLayout(resolved: resolved)
  let fields = ast.resolvedConstructorFields(resolved: resolved)
  let wrapper = wrapperSemanticTag(name: layout.name)
  if (wrapper != None || layout.name == "None") {
    let EmitSt(=coreCode, coreMeta) = st
    let matches = reservedTemp(meta: coreMeta, offset: 0)
    let tag = reservedTemp(meta: coreMeta, offset: 1)
    let =checked = appendCode(
      st: reserveTemps(code: coreCode, meta: coreMeta, count: 2),
      line: match wrapper {
        Some(semantic) => "  " + matches + " = call i1 @uno_is_wrapper_fast(%UnoVal " + scr + ", i64 " + semantic + ")\n",
        None => "  " + tag + " = extractvalue %UnoVal " + scr + ", 0\n"
          + "  " + matches + " = icmp eq i64 " + tag + ", 4\n",
      },
    )
    return emitCtorArgConds(fields: fields, constructor: layout.name, scr: scr, st: checked, acc: matches)
  }
  let =st1 = internStr(st: st, s: layout.name)
  let EmitSt(=st1aCode, st1aMeta) = st1
  let =st1a = EmitSt(code: st1aCode, meta: st1aMeta)
  let strs = st1aMeta.strs
  let id = strId(strs: strs, s: layout.name)
  let arity = match list.length(of: layout.value) {
    Ok(value) => value,
    Err(_) => panic("resolved native constructor arity overflow: " + layout.name),
  }
  let EmitSt(=st2Code, st2Meta) = st1a
  let t = reservedTemp(meta: st2Meta, offset: 0)
  let arityMatches = reservedTemp(meta: st2Meta, offset: 1)
  let outer = reservedTemp(meta: st2Meta, offset: 2)
  let =st2 = reserveTemps(code: st2Code, meta: st2Meta, count: 3)
  let =st3 = appendCode(
    st: st2,
    line: "  " + t + " = call i1 @uno_is_tag(%UnoVal " + scr + ", ptr @.str."
      + util.intToString(n: id) + ")\n"
      + "  " + arityMatches + " = call i1 @uno_tag_has_arity(%UnoVal " + scr
      + ", i64 " + util.intToString(n: arity) + ")\n"
      + "  " + outer + " = and i1 " + t + ", " + arityMatches + "\n",
  )
  // Nested pattern conditions (Some(Ok(x))) — optional AND of payload checks.
  return emitCtorArgConds(fields: fields, constructor: layout.name, scr: scr, st: st3, acc: outer)
}

/// AND nested list item conditions onto the list shape/length condition.
/// Projection is strict, so an item may only be read on the control-flow edge
/// where every enclosing shape and length condition already succeeded.
function emitListItemConds(
  items: List<Pattern>,
  scr: String,
  st: =EmitSt,
  acc: String,
  i: Int,
): =LlvmCR {
  return match items {
    [] => LlvmCR(st: st, val: acc),
    [item, ...rest] => match item {
      PWild => emitListItemConds(
        items: rest,
        scr: scr,
        st: st,
        acc: acc,
        i: match i + 1 { Ok(v) => v, Err(_) => i },
      ),
      PBind(name: _, linear: _) => emitListItemConds(
        items: rest,
        scr: scr,
        st: st,
        acc: acc,
        i: match i + 1 { Ok(v) => v, Err(_) => i },
      ),
      _ => {
        let EmitSt(=st1Code, st1Meta) = st
        let itemValue = reservedTemp(meta: st1Meta, offset: 0)
        let conditionSlot = reservedTemp(meta: st1Meta, offset: 1)
        let branchId = util.intToString(n: st1Meta.tmp)
        let checkLabel = "pat.list.check." + branchId
        let skipLabel = "pat.list.skip." + branchId
        let joinLabel = "pat.list.join." + branchId
        let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 2)
        let =st2 = appendCode(
          st: allocateFrameSlot(slot: conditionSlot, storage: "i1", st: st1),
          line: "  br i1 " + acc + ", label %" + checkLabel + ", label %" + skipLabel + "\n"
            + skipLabel + ":\n"
            + "  store i1 false, ptr " + conditionSlot + "\n"
            + "  br label %" + joinLabel + "\n"
            + checkLabel + ":\n"
            + "  " + itemValue + " = call %UnoVal @uno_list_get(%UnoVal " + scr
            + ", i64 " + util.intToString(n: i) + ")\n",
        )
        let LlvmCR(=conditionSt, conditionVal) = emitPatCond(pat: item, scr: itemValue, st: st2)
        let EmitSt(=st3Code, st3Meta) = conditionSt
        let both = reservedTemp(meta: st3Meta, offset: 0)
        let =st3 = reserveTemps(code: st3Code, meta: st3Meta, count: 1)
        let =st4 = appendCode(
          st: st3,
          line: "  call void @uno_arc_release_fast(%UnoVal " + itemValue + ")\n"
            + "  store i1 " + conditionVal + ", ptr " + conditionSlot + "\n"
            + "  br label %" + joinLabel + "\n"
            + joinLabel + ":\n"
            + "  " + both + " = load i1, ptr " + conditionSlot + "\n",
        )
        produce emitListItemConds(
          items: rest,
          scr: scr,
          st: st4,
          acc: both,
          i: match i + 1 { Ok(v) => v, Err(_) => i },
        )
      },
    },
  }
}

/// AND nested ctor/list/lit conditions onto payload fields of an ADT/REC.
function emitCtorArgConds(
  fields: List<ConstructorPatternField>,
  constructor: String,
  scr: String,
  st: =EmitSt,
  acc: String,
): =LlvmCR {
  return match fields {
    [] => LlvmCR(st: st, val: acc),
    [field, ...rest] => match field.pattern {
      PWild => emitCtorArgConds(fields: rest, constructor: constructor, scr: scr, st: st, acc: acc),
      PBind(name: _, linear: _) => emitCtorArgConds(fields: rest, constructor: constructor, scr: scr, st: st, acc: acc),
      _ => {
        let EmitSt(=st1Code, st1Meta) = st
        let conditionSlot = reservedTemp(meta: st1Meta, offset: 0)
        let branchId = util.intToString(n: st1Meta.tmp)
        let checkLabel = "pat.ctor.check." + branchId
        let skipLabel = "pat.ctor.skip." + branchId
        let joinLabel = "pat.ctor.join." + branchId
        let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
        let =st2 = appendCode(
          st: allocateFrameSlot(slot: conditionSlot, storage: "i1", st: st1),
          line: "  br i1 " + acc + ", label %" + checkLabel + ", label %" + skipLabel + "\n"
            + skipLabel + ":\n"
            + "  store i1 false, ptr " + conditionSlot + "\n"
            + "  br label %" + joinLabel + "\n"
            + checkLabel + ":\n",
        )
        let LlvmER(=fieldSt, av) = emitConstructorField(constructor: constructor, value: scr, index: field.index, st: st2)
        let LlvmCR(=conditionSt, conditionVal) = emitPatCond(pat: field.pattern, scr: av, st: fieldSt)
        let EmitSt(=st3Code, st3Meta) = conditionSt
        let both = reservedTemp(meta: st3Meta, offset: 0)
        let =st3 = reserveTemps(code: st3Code, meta: st3Meta, count: 1)
        let =st4 = appendCode(
          st: st3,
          line: releaseValuesIr(values: [av])
            + "  store i1 " + conditionVal + ", ptr " + conditionSlot + "\n"
            + "  br label %" + joinLabel + "\n"
            + joinLabel + ":\n"
            + "  " + both + " = load i1, ptr " + conditionSlot + "\n",
        )
        produce emitCtorArgConds(
          fields: rest,
          constructor: constructor,
          scr: scr,
          st: st4,
          acc: both,
        )
      },
    },
  }
}

function emitPatBinds(pat: Pattern, scr: String, st: =EmitSt): =EmitSt {
  return match pat {
    PWild => st,
    PAlias(pattern: pattern, name: name) => {
      let =aliasSt = bindLocal(st: st, name: name, val: scr)
      let =innerSt = if (patternTransfersScr(pat: pattern) == Yes) {
        produce appendCode(st: aliasSt, line: retainValuesIr(values: [scr]))
      } else { produce aliasSt }
      produce emitPatBinds(pat: pattern, scr: scr, st: innerSt)
    },
    PBind(name: name, linear: _) => if (name == "_") {
      produce st
    } else {
      produce bindLocal(st: st, name: name, val: scr)
    },
    PLitInt(value: _) => st,
    PLitStr(value: _) => st,
    PLitBool(value: _) => st,
    PLitVoid => st,
    PCtor(name: name, args: _) => panic("unresolved constructor pattern reached native bindings: " + name),
    PResolvedCtor(resolved: resolved) => emitCtorBinds(
      fields: ast.resolvedConstructorFields(resolved: resolved),
      constructor: ast.resolvedConstructorLayout(resolved: resolved).name,
      scr: scr,
      st: st,
    ),
    PList(items: items, rest: rest) => {
      let =st1 = emitListBinds(items: items, scr: scr, st: st, i: 0)
      produce match rest {
        None => st1,
        Some(name) => if (name == "_") {
          produce st1
        } else {
          let n = match list.length(of: items) {
            Ok(v) => v,
            Err(_) => 0,
          }
          let EmitSt(=st2Code, st2Meta) = st1
          let rv = reservedTemp(meta: st2Meta, offset: 0)
          let =st2 = reserveTemps(code: st2Code, meta: st2Meta, count: 1)
          let =st3 = appendCode(
            st: st2,
            line: "  " + rv + " = call %UnoVal @uno_list_drop(%UnoVal " + scr + ", i64 "
              + util.intToString(n: n) + ")\n",
          )
          produce bindLocal(st: st3, name: name, val: rv)
        },
      }
    },
  }
}

function patternHasBindings(pat: Pattern): Pred {
  return match pat {
    PWild | PLitInt(value: _) | PLitStr(value: _) | PLitBool(value: _) | PLitVoid => No,
    PBind(name: name, linear: _) => if (name == "_") { produce No } else { produce Yes },
    PAlias(pattern: _, name: _) => Yes,
    PCtor(name: _, args: _) => Yes,
    PResolvedCtor(resolved: resolved) => ctorFieldsHaveBindings(fields: ast.resolvedConstructorFields(resolved: resolved)),
    PList(items: items, rest: rest) => match rest {
      Some(name) => if (name == "_") {
        produce listPatsHaveBindings(items: items)
      } else {
        produce Yes
      },
      None => listPatsHaveBindings(items: items),
    },
  }
}

function ctorFieldsHaveBindings(fields: List<ConstructorPatternField>): Pred {
  return match fields {
    [] => No,
    [f, ...rest] => if (patternHasBindings(pat: f.pattern) == Yes) {
      produce Yes
    } else {
      produce ctorFieldsHaveBindings(fields: rest)
    },
  }
}

function listPatsHaveBindings(items: List<Pattern>): Pred {
  return match items {
    [] => No,
    [item, ...rest] => if (patternHasBindings(pat: item) == Yes) {
      produce Yes
    } else {
      produce listPatsHaveBindings(items: rest)
    },
  }
}

function patternTransfersScr(pat: Pattern): Pred {
  return match pat {
    PAlias(pattern: _, name: _) => Yes,
    PBind(name: name, linear: _) => if (name == "_") { produce No } else { produce Yes },
    _ => No,
  }
}

function directPatternBinding(pat: Pattern): Option<String> {
  return match pat {
    PBind(name: name, linear: _) => if (name == "_") { produce None } else { produce Some(name) },
    _ => None,
  }
}

/// Semantic tag of the built-in one-field wrappers, whose names are reserved.
function wrapperSemanticTag(name: String): Option<String> {
  return match name {
    "Some" => Some("5"),
    "Ok" => Some("6"),
    "Err" => Some("7"),
    _ => None,
  }
}

/// Read one owned field of a value whose constructor pattern already matched.
function emitConstructorField(constructor: String, value: String, index: Int, st: =EmitSt): =LlvmER {
  let EmitSt(=code, meta) = st
  let fields = constructorFields(value: value, constructor: constructor, sigs: meta.sigs)
  let scalar = slotScalarAt(fields: fields, index: index, sigs: meta.sigs)
  let result = viewRegister(scalar: scalar, register: reservedTemp(meta: meta, offset: 0))
  let line = if (wrapperSemanticTag(name: constructor) != None) {
    produce "  " + result + " = call %UnoVal @uno_wrapper_child_fast(%UnoVal " + value + ")\n"
  } else {
    produce match fields {
      Some(_) => namedFieldIr(result: result, value: value, index: index)
        + (ownsHeap(scalar: scalar) == Yes ? retainValuesIr(values: [result]) : ""),
      None => "  " + result + " = call %UnoVal @uno_tag_arg(%UnoVal " + value + ", i64 " + util.intToString(n: index) + ")\n",
    }
  }
  return emitScalarView(value: result, scalar: scalar, st: appendCode(st: reserveTemps(code: code, meta: meta, count: 1), line: line))
}

function emitCtorBinds(fields: List<ConstructorPatternField>, constructor: String, scr: String, st: =EmitSt): =EmitSt {
  return match fields {
    [] => st,
    [field, ...rest] => if (patternHasBindings(pat: field.pattern) == No) {
      produce emitCtorBinds(fields: rest, constructor: constructor, scr: scr, st: st)
    } else {
      let LlvmER(=fieldSt, av) = emitConstructorField(constructor: constructor, value: scr, index: field.index, st: st)
      let =st3 = emitPatBinds(pat: field.pattern, scr: av, st: fieldSt)
      let =st4 = if (patternTransfersScr(pat: field.pattern) == Yes) {
        produce st3
      } else {
        produce releaseValues(values: [av], st: st3)
      }
      produce emitCtorBinds(
        fields: rest,
        constructor: constructor,
        scr: scr,
        st: st4,
      )
    },
  }
}

function emitListBinds(items: List<Pattern>, scr: String, st: =EmitSt, i: Int): =EmitSt {
  return match items {
    [] => st,
    [a, ...rest] => if (patternHasBindings(pat: a) == No) {
      produce emitListBinds(
        items: rest,
        scr: scr,
        st: st,
        i: match i + 1 { Ok(v) => v, Err(_) => i },
      )
    } else {
      let EmitSt(=st1Code, st1Meta) = st
      let av = reservedTemp(meta: st1Meta, offset: 0)
      let =st1 = reserveTemps(code: st1Code, meta: st1Meta, count: 1)
      let =st2 = appendCode(
        st: st1,
        line: "  " + av + " = call %UnoVal @uno_list_get(%UnoVal " + scr + ", i64 "
          + util.intToString(n: i) + ")\n",
      )
      let =st3 = emitPatBinds(pat: a, scr: av, st: st2)
      let =st4 = if (patternTransfersScr(pat: a) == Yes) {
        produce st3
      } else {
        produce releaseValues(values: [av], st: st3)
      }
      produce emitListBinds(
        items: rest,
        scr: scr,
        st: st4,
        i: match i + 1 {
          Ok(v) => v,
          Err(_) => i,
        },
      )
    },
  }
}

/// Bind a pattern from a value whose one owner ends here. A constructor block
/// nobody else owns gives its fields away without touching their counts, and
/// its storage waits for a constructor of the same arity in `later`.
function emitOwnedPatBinds(pat: Pattern, scr: String, later: Uses, st: =EmitSt): =EmitSt {
  if (patternTransfersScr(pat: pat) == Yes) {
    return emitPatBinds(pat: pat, scr: scr, st: st)
  }
  return match pat {
    PResolvedCtor(resolved: resolved) => {
      let layout = ast.resolvedConstructorLayout(resolved: resolved)
      let arity = match list.length(of: layout.value) {
        Ok(value) => value,
        Err(_) => panic("resolved native constructor arity overflow: " + layout.name),
      }
      let isRebuilt = idxUsed(used: later.arities, i: arity) == Yes
      let hasNoFields = arity == 0 || wrapperSemanticTag(name: layout.name) != None
      if (hasNoFields || (!isRebuilt && patternHasBindings(pat: pat) == No)) {
        produce releaseValues(values: [scr], st: emitPatBinds(pat: pat, scr: scr, st: st))
      } else {
        produce emitOwnedCtorBinds(
          fields: ast.resolvedConstructorFields(resolved: resolved), constructor: layout.name, arity: arity, isRebuilt: isRebuilt, scr: scr, later: later, st: st,
        )
      }
    },
    _ => releaseValues(values: [scr], st: emitPatBinds(pat: pat, scr: scr, st: st)),
  }
}

type OwnedField = OwnedField(pattern: Pattern, register: String, scalar: StaticType)
type OwnedFields = OwnedFields(moved: String, copied: String, joined: String, bound: List<OwnedField>)

function emitOwnedCtorBinds(
  fields: List<ConstructorPatternField>,
  constructor: String,
  arity: Int,
  isRebuilt: Bool,
  scr: String,
  later: Uses,
  st: =EmitSt,
): =EmitSt {
  let EmitSt(=code, meta) = st
  let block = reservedTemp(meta: meta, offset: 0)
  let isUnique = reservedTemp(meta: meta, offset: 1)
  let children = reservedTemp(meta: meta, offset: 2)
  let id = util.intToString(n: meta.tmp)
  let movedL = "fields.moved." + id
  let copiedL = "fields.copied." + id
  let joinedL = "fields.bound." + id
  let slots = constructorFields(value: scr, constructor: constructor, sigs: meta.sigs)
  let owned = ownedFields(
    fields: fields, slots: slots, sigs: meta.sigs, index: 0, arity: arity, stem: block, children: children, scr: scr, movedLabel: movedL, copiedLabel: copiedL,
    acc: OwnedFields(moved: "", copied: "", joined: "", bound: []),
  )
  let =extracted = appendCode(
    st: reserveTemps(code: code, meta: meta, count: 3),
    line: "  " + block + " = call ptr @uno_arc_named_try_reuse(%UnoVal " + scr + ", i64 " + util.intToString(n: arity) + ")\n"
      + "  " + isUnique + " = icmp ne ptr " + block + ", null\n"
      + "  br i1 " + isUnique + ", label %" + movedL + ", label %" + copiedL + "\n"
      + movedL + ":\n"
      + "  " + children + " = getelementptr %UnoArcNamed, ptr " + block + ", i64 1\n"
      + owned.moved
      + (isRebuilt ? "" : "  call void @uno_arc_named_drop_reuse(ptr " + block + ")\n")
      + "  br label %" + joinedL + "\n"
      // Copies retain their fields first: once this owner is gone, another
      // thread may destroy the block.
      + copiedL + ":\n" + owned.copied + releaseValuesIr(values: [scr])
      + "  br label %" + joinedL + "\n"
      + joinedL + ":\n" + owned.joined,
  )
  let =reusable = if (isRebuilt) {
    produce bindReusableBlock(block: block, arity: arity, st: extracted)
  } else {
    produce extracted
  }
  return emitOwnedFieldBinds(fields: list.reverse(of: owned.bound), later: later, st: reusable)
}

/// Walk every field of the layout: named ones are bound, the rest are released
/// when the block gives its fields away.
function ownedFields(
  fields: List<ConstructorPatternField>,
  slots: Option<List<TypedSlot>>,
  sigs: SigTable,
  index: Int,
  arity: Int,
  stem: String,
  children: String,
  scr: String,
  movedLabel: String,
  copiedLabel: String,
  acc: OwnedFields,
): OwnedFields {
  if (index >= arity) {
    return acc
  }
  let suffix = "." + util.intToString(n: index)
  let slot = stem + ".slot" + suffix
  let moved = stem + ".moved" + suffix
  let copied = stem + ".copied" + suffix
  let scalar = slotScalarAt(fields: slots, index: index, sigs: sigs)
  let register = viewRegister(scalar: scalar, register: stem + ".field" + suffix)
  let address = "  " + slot + " = getelementptr %UnoVal, ptr " + children + ", i64 " + util.intToString(n: index) + "\n"
  let unbound = OwnedFields(
    moved: ownsHeap(scalar: scalar) == Yes ? acc.moved + address + "  call void @uno_arc_release_slot(ptr " + slot + ")\n" : acc.moved,
    copied: acc.copied,
    joined: acc.joined,
    bound: acc.bound,
  )
  let current = match fields {
    [field, ..._] => if (field.index == index && patternHasBindings(pat: field.pattern) == Yes) {
      produce OwnedFields(
        moved: acc.moved + address + "  " + moved + " = load %UnoVal, ptr " + slot + ", align 8\n",
        copied: acc.copied + match slots {
          Some(_) => namedFieldIr(result: copied, value: scr, index: index)
            + (ownsHeap(scalar: scalar) == Yes ? retainValuesIr(values: [copied]) : ""),
          None => "  " + copied + " = call %UnoVal @uno_tag_arg(%UnoVal " + scr + ", i64 " + util.intToString(n: index) + ")\n",
        },
        joined: acc.joined + "  " + register + " = phi %UnoVal [ " + moved + ", %" + movedLabel + " ], [ " + copied + ", %" + copiedLabel + " ]\n",
        bound: list.prepend(item: OwnedField(pattern: field.pattern, register: register, scalar: scalar), onto: acc.bound),
      )
    } else {
      produce unbound
    },
    [] => unbound,
  }
  let remaining = match fields {
    [field, ...rest] => if (field.index == index) { produce rest } else { produce fields },
    [] => [],
  }
  return ownedFields(
    fields: remaining,
    slots: slots,
    sigs: sigs,
    index: match index + 1 { Ok(next) => next, Err(_) => panic("native constructor field index overflow") },
    arity: arity, stem: stem, children: children, scr: scr, movedLabel: movedLabel, copiedLabel: copiedLabel, acc: current,
  )
}

function emitOwnedFieldBinds(fields: List<OwnedField>, later: Uses, st: =EmitSt): =EmitSt {
  return match fields {
    [] => st,
    [field, ...rest] => {
      let LlvmER(=typedSt, typedVal) = emitScalarView(value: field.register, scalar: field.scalar, st: st)
      produce emitOwnedFieldBinds(
        fields: rest,
        later: later,
        st: emitOwnedPatBinds(pat: field.pattern, scr: typedVal, later: later, st: typedSt),
      )
    },
  }
}

function bindReusableBlock(block: String, arity: Int, st: =EmitSt): =EmitSt {
  let EmitSt(=code, meta) = st
  let slot = reservedTemp(meta: meta, offset: 0)
  let locals = list.prepend(item: ReusableBlock(slot: slot, arity: arity), onto: meta.locals)
  let =allocated = allocateFrameSlot(slot: slot, storage: "ptr", st: reserveTemps(code: code, meta: meta, count: 1))
  return appendCode(
    st: setLocalsWithoutRelease(st: allocated, locals: locals),
    line: "  store ptr " + block + ", ptr " + slot + "\n",
  )
}

function temporaryOwnerSlot(locals: List<Local>, register: String): Option<String> {
  return match locals {
    [] => None,
    [TemporaryOwner(register: owned, slot: slot), ...rest] => if (owned == register) {
      produce Some(slot)
    } else {
      produce temporaryOwnerSlot(locals: rest, register: register)
    },
    [_, ...rest] => temporaryOwnerSlot(locals: rest, register: register),
  }
}


function emitExpr(e: Expr, prefix: String, aliases: List<Alias>, st: =EmitSt, position: ExprPosition): =LlvmER {
  return match position {
    ValuePosition => emitExprNode(e: e, prefix: prefix, aliases: aliases, st: st, position: position),
    ReturnPosition => {
      let EmitSt(=code, meta) = st
      let =leaving = setLocalsWithoutRelease(st: EmitSt(code: code, meta: meta), locals: list.prepend(item: FunctionExit, onto: meta.locals))
      let LlvmER(=returned, value) = finishFunctionReturn(
        result: emitExprNode(e: e, prefix: prefix, aliases: aliases, st: leaving, position: position),
      )
      produce LlvmER(st: setLocalsWithoutRelease(st: returned, locals: meta.locals), val: value)
    },
  }
}

function finishFunctionReturn(result: =LlvmER): =LlvmER {
  let LlvmER(=st, value) = result
  let EmitSt(=code, meta) = st
  let =rebuilt = EmitSt(code: code, meta: meta)
  return if (meta.fnDone == Yes) {
    produce LlvmER(st: rebuilt, val: value)
  } else {
    let =released = releaseLocalsTo(current: meta.locals, keepCount: 0, st: rebuilt)
    produce LlvmER(st: markFnDone(st: emitReturn(value: value, st: released)), val: value)
  }
}

function owningFunctionName(mangled: String): String {
  return "own." + mangled
}

function parameterRegisters(params: List<Param>, index: Int, reversed: List<String>): List<String> {
  return match params {
    [] => list.reverse(of: reversed),
    [_, ...rest] => parameterRegisters(params: rest, index: match index + 1 {
      Ok(value) => value, Err(_) => panic("native function parameter index overflow"),
    }, reversed: list.prepend(item: "%arg" + util.intToString(n: index), onto: reversed)),
  }
}

function retainValuesIr(values: List<String>): String {
  return match values {
    [] => "",
    [value, ...rest] => if (needsArc(value: value) == No) {
      produce retainValuesIr(values: rest)
    } else {
      produce "  call void @uno_arc_retain_fast(%UnoVal " + value + ")\n" + retainValuesIr(values: rest)
    },
  }
}

/// The private entry of a source function. One that takes or returns an untagged
/// word gets its own prefix, so the two calling conventions never share a name.
function sourceEntry(mangled: String, params: List<TypedSlot>, result: NativeWord): SourceEntry {
  let parameters = list.map(over: params, transform: (item: TypedSlot) => declaredWord(declared: item.ty))
  let isTagged = list.fold(over: parameters, from: result == TaggedWord, with: (accumulated: Bool, item: NativeWord) => accumulated && item == TaggedWord)
  return SourceEntry(symbol: isTagged ? owningFunctionName(mangled: mangled) : "unb." + mangled, parameters: parameters, result: result)
}

function closureEntry(mangled: String, registers: List<String>): SourceEntry {
  return sourceEntry(
    mangled: mangled, params: list.map(over: registers, transform: (item: String) => TypedSlot(name: item, ty: DeclaredOther)), result: TaggedWord,
  )
}

function declaredWord(declared: DeclaredType): NativeWord {
  return match declared {
    DeclaredInt => IntWord,
    DeclaredBool => BoolWord,
    DeclaredFloat => FloatWord,
    DeclaredNominal(_) | DeclaredOther => TaggedWord,
  }
}

function wordIr(word: NativeWord): String {
  return match word {
    TaggedWord => "%UnoVal",
    IntWord => "i64",
    BoolWord => "i1",
    FloatWord => "double",
  }
}

/// The word a function returns. `musttail` requires caller and callee to return
/// the same LLVM type, and a chain of tail calls must not grow the stack. Only a
/// function whose tail calls all reach itself can leave the tagged convention
/// without breaking such a chain.
function resultWord(name: String, params: List<Param>, declared: DeclaredType, body: List<Expr>): NativeWord {
  let shadowed = list.fold(
    over: params,
    from: No,
    with: (hit: Pred, param: Param) => hit == Yes || param.name == name ? Yes : No,
  )
  let selfName = shadowed == Yes ? "" : name
  return match declaredWord(declared: declared) {
    TaggedWord => TaggedWord,
    word => if (blockTailCallsOther(items: body, name: selfName, isTail: true, isRegionTail: true) == Yes) { produce TaggedWord } else { produce word },
  }
}

/// `isRegionTail` tells where a `produce` in this block goes: braces of a
/// statement `if` do not end the region it exits.
function blockTailCallsOther(items: List<Expr>, name: String, isTail: Bool, isRegionTail: Bool): Pred {
  return match items {
    [] => No,
    [last] => tailCallsOther(e: last, name: name, isTail: isTail, isRegionTail: isRegionTail),
    [item, ...rest] => if (tailCallsOther(e: item, name: name, isTail: false, isRegionTail: isRegionTail) == Yes) {
      produce Yes
    } else {
      let nextName = if (name == "") {
        produce ""
      } else {
        produce match item {
          ELet(name: bound, linear: _, ty: _, value: _, span: _) if bound == name => "",
          ELetPattern(pat: pat, value: _, span: _) if nameInList(name: name, xs: patternBinds(p: pat, acc: [])) == Yes => "",
          _ => name,
        }
      }
      produce blockTailCallsOther(items: rest, name: nextName, isTail: isTail, isRegionTail: isRegionTail)
    },
  }
}

function anyTailCallsOther(items: List<Expr>, name: String): Pred {
  return blockTailCallsOther(items: items, name: name, isTail: false, isRegionTail: false)
}

/// Whether `e` can leave the function `name` through a call to anything else.
function tailCallsOther(e: Expr, name: String, isTail: Bool, isRegionTail: Bool): Pred {
  return match e {
    EInt(value: _, span: _) | EFloat(value: _, span: _) | EBool(value: _, span: _) | EStr(value: _, span: _) | EVar(name: _, span: _)
    // A lambda returns from its own frame.
    | ELambda(params: _, body: _, span: _) => No,
    ECall(callee: callee, args: args, span: _) => {
      let isSelf = match callee { EVar(name: called, span: _) => name != "" && called == name, _ => false }
      produce if (isTail && !isSelf) {
        produce Yes
      } else {
        produce anyTailCallsOther(items: list.prepend(item: callee, onto: list.map(over: args, transform: (item: LabeledValue<Expr>) => item.value)), name: name)
      }
    },
    EPipe(op: _, subject: subject, stage: stage, span: _) => if (isTail) { produce Yes } else { produce anyTailCallsOther(items: [subject, stage], name: name) },
    ETemplate(tag: tag, head: _, interpolations: interpolations, span: _) => {
      let holes = list.map(over: interpolations, transform: (item: TemplateInterpolation) => item.value)
      produce match tag {
        None => anyTailCallsOther(items: holes, name: name),
        Some(callee) => if (isTail) { produce Yes } else { produce anyTailCallsOther(items: list.prepend(item: callee, onto: holes), name: name) },
      }
    },
    EReturn(inner: inner, span: _) => tailCallsOther(e: inner, name: name, isTail: true, isRegionTail: true),
    EProduce(inner: inner, span: _) => tailCallsOther(e: inner, name: name, isTail: isTail || isRegionTail, isRegionTail: isTail || isRegionTail),
    EAwait(inner: inner, span: _) => tailCallsOther(e: inner, name: name, isTail: isTail, isRegionTail: isTail),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => if (
      anyTailCallsOther(items: [cond], name: name) == Yes
        || blockTailCallsOther(items: thenItems, name: name, isTail: isTail, isRegionTail: isRegionTail) == Yes
    ) {
      produce Yes
    } else {
      produce blockTailCallsOther(items: elseItems, name: name, isTail: isTail, isRegionTail: isRegionTail)
    },
    EBlock(items: items, span: _) => blockTailCallsOther(items: items, name: name, isTail: isTail, isRegionTail: isRegionTail),
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) => if (
      anyTailCallsOther(items: [cond], name: name) == Yes || tailCallsOther(e: thenExpr, name: name, isTail: isTail, isRegionTail: isTail) == Yes
    ) {
      produce Yes
    } else {
      produce tailCallsOther(e: elseExpr, name: name, isTail: isTail, isRegionTail: isTail)
    },
    EMatch(scrut: scrut, arms: arms, span: _) => list.fold(
      over: arms,
      from: anyTailCallsOther(items: [scrut], name: name),
      with: (accumulated: Pred, item: MatchArm) => {
        let armName = name != "" && nameInList(name: name, xs: patternBinds(p: item.pattern, acc: [])) == Yes ? "" : name
        produce if (
          accumulated == Yes || match item.guard { None => false, Some(condition) => anyTailCallsOther(items: [condition], name: armName) == Yes }
        ) {
          produce Yes
        } else {
          produce tailCallsOther(e: item.body, name: armName, isTail: isTail, isRegionTail: isTail)
        }
      },
    ),
    EBinary(op: OpCoalesce, left: left, right: right, span: _) => if (anyTailCallsOther(items: [left], name: name) == Yes) {
      produce Yes
    } else {
      produce tailCallsOther(e: right, name: name, isTail: isTail, isRegionTail: isTail)
    },
    EBinary(op: _, left: first, right: second, span: _)
    | EIndex(base: first, index: second, span: _)
    | EExternBorrowAtBytes(storage: first, offset: second, span: _) => anyTailCallsOther(items: [first, second], name: name),
    EUnary(op: _, operand: inner, span: _)
    | ELet(name: _, linear: _, ty: _, value: inner, span: _)
    | ELetPattern(pat: _, value: inner, span: _)
    | EField(base: inner, name: _, span: _)
    | EOptionalField(base: inner, name: _, span: _)
    | ETry(inner: inner, span: _) | EPanic(inner: inner, span: _) | EInspect(inner: inner, span: _) => anyTailCallsOther(items: [inner], name: name),
    EList(items: items, span: _) => anyTailCallsOther(items: items, name: name),
    ERecord(fields: fields, span: _) => anyTailCallsOther(items: list.map(over: fields, transform: (item: NamedValue<Expr>) => item.value), name: name),
    EDict(entries: entries, span: _) => list.fold(over: entries, from: No, with: (accumulated: Pred, item: DictionaryEntry) =>
      accumulated == Yes ? Yes : anyTailCallsOther(items: [item.key, item.value], name: name)),
  }
}

/// An operand in the convention of its word, after the IR that computes it.
type WordOperand = WordOperand(ir: String, operand: String)

/// Take the payload of a tagged value whose type is proven. `register` is free.
function untaggedOperand(word: NativeWord, value: String, register: String): WordOperand {
  return match word {
    TaggedWord => WordOperand(ir: "", operand: value),
    IntWord => match constantPayload(value: value, prefix: "{ i64 1, i64 ", suffix: " }") {
      Some(payload) => WordOperand(ir: "", operand: payload),
      None => WordOperand(ir: "  " + register + " = extractvalue %UnoVal " + value + ", 1\n", operand: register),
    },
    BoolWord => match constantPayload(value: value, prefix: "{ i64 2, i64 ", suffix: " }") {
      Some(payload) => WordOperand(ir: "", operand: payload == "0" ? "false" : "true"),
      None => WordOperand(
        ir: "  " + register + ".word = extractvalue %UnoVal " + value + ", 1\n"
          + "  " + register + " = icmp ne i64 " + register + ".word, 0\n",
        operand: register,
      ),
    },
    FloatWord => match constantPayload(value: value, prefix: "{ i64 12, i64 bitcast (double ", suffix: " to i64) }") {
      Some(payload) => WordOperand(ir: "", operand: payload),
      None => WordOperand(ir: "  " + register + " = call double @uno_as_float(%UnoVal " + value + ")\n", operand: register),
    },
  }
}

function constantPayload(value: String, prefix: String, suffix: String): Option<String> {
  return if (util.startsWith(s: value, prefix: prefix) == Yes && util.endsWith(s: value, suffix: suffix) == Yes) {
    produce match string.length(of: value) - string.length(of: suffix) {
      Ok(end) => Some(string.slice(of: value, from: string.length(of: prefix), to: end)),
      Err(_) => None,
    }
  } else {
    produce None
  }
}

/// Untag every argument and join the operands of one call.
function untaggedArguments(words: List<NativeWord>, values: List<String>, stem: String): WordOperand {
  let operands = untaggedOperands(words: words, values: values, stem: stem, index: 0)
  return WordOperand(
    ir: util.join(parts: list.map(over: operands, transform: (item: WordOperand) => item.ir), sep: ""),
    operand: wordArguments(words: words, operands: list.map(over: operands, transform: (item: WordOperand) => item.operand)),
  )
}

function untaggedOperands(words: List<NativeWord>, values: List<String>, stem: String, index: Int): List<WordOperand> {
  return match words {
    [] => match values { [] => [], _ => panic("native call passes too many arguments") },
    [word, ...laterWords] => match values {
      [] => panic("native call passes too few arguments"),
      [value, ...laterValues] => list.prepend(
        item: untaggedOperand(word: word, value: value, register: stem + ".arg." + util.intToString(n: index)),
        onto: untaggedOperands(words: laterWords, values: laterValues, stem: stem, index: match index + 1 {
          Ok(next) => next, Err(_) => panic("native argument index overflow"),
        }),
      ),
    },
  }
}

function wordArguments(words: List<NativeWord>, operands: List<String>): String {
  return match words {
    [] => "",
    [word, ...laterWords] => match operands {
      [] => panic("native entry has more words than operands"),
      [operand, ...later] => {
        let rest = wordArguments(words: laterWords, operands: later)
        produce wordIr(word: word) + " " + operand + (rest == "" ? "" : ", " + rest)
      },
    },
  }
}

/// Rebuild a tagged value in `register` from an untagged operand.
function taggedIr(word: NativeWord, register: String, operand: String): String {
  return match word {
    TaggedWord => panic("a tagged word needs no tag"),
    IntWord => "  " + register + " = insertvalue %UnoVal { i64 1, i64 0 }, i64 " + operand + ", 1\n",
    BoolWord => "  " + register + ".word = zext i1 " + operand + " to i64\n"
      + "  " + register + " = insertvalue %UnoVal { i64 2, i64 0 }, i64 " + register + ".word, 1\n",
    FloatWord => "  " + register + ".word = bitcast double " + operand + " to i64\n"
      + "  " + register + " = insertvalue %UnoVal { i64 12, i64 0 }, i64 " + register + ".word, 1\n",
  }
}

function emitTagged(word: NativeWord, operand: String, st: =EmitSt): =LlvmER {
  let EmitSt(=code, meta) = st
  let result = scalarRegister(scalar: wordScalar(word: word), register: reservedTemp(meta: meta, offset: 0))
  return LlvmER(st: appendCode(
    st: reserveTemps(code: code, meta: meta, count: 1), line: taggedIr(word: word, register: result, operand: operand),
  ), val: result)
}

function wordScalar(word: NativeWord): StaticType {
  return match word {
    TaggedWord => UnknownValue,
    IntWord => StaticInt,
    BoolWord => StaticBool,
    FloatWord => StaticFloat,
  }
}

/// Return `value` in the convention of the function being emitted.
function emitReturn(value: String, st: =EmitSt): =EmitSt {
  let EmitSt(=code, meta) = st
  let word = returnedWord(locals: meta.locals)
  let returned = untaggedOperand(word: word, value: value, register: reservedTemp(meta: meta, offset: 0))
  return appendCode(
    st: reserveTemps(code: code, meta: meta, count: 1), line: returned.ir + "  ret " + wordIr(word: word) + " " + returned.operand + "\n",
  )
}

/// C callers borrow arguments; the private tail body consumes the extra owners.
/// The text starts after `define `, so that each caller states the linkage.
function borrowedFunctionWrapper(mangled: String, entry: SourceEntry, parameters: String, registers: List<String>): String {
  return "%UnoVal @" + mangled + "(" + parameters + ") {\nentry:\n"
    + retainTaggedIr(words: entry.parameters, values: registers)
    + taggedCallIr(entry: entry, registers: registers, prefix: "")
}

function retainTaggedIr(words: List<NativeWord>, values: List<String>): String {
  return match words {
    [TaggedWord, ...laterWords] => match values {
      [value, ...later] => retainValuesIr(values: [value]) + retainTaggedIr(words: laterWords, values: later),
      [] => "",
    },
    [_, ...laterWords] => match values {
      [_, ...later] => retainTaggedIr(words: laterWords, values: later),
      [] => "",
    },
    [] => "",
  }
}

/// The rest of a tagged function that forwards `registers` to `entry`.
function taggedCallIr(entry: SourceEntry, registers: List<String>, prefix: String): String {
  let arguments = untaggedArguments(words: entry.parameters, values: registers, stem: "%result")
  let call = prefix + "call tailcc " + wordIr(word: entry.result) + " @" + entry.symbol + "(" + arguments.operand + ")\n"
  return arguments.ir + match entry.result {
    TaggedWord => "  %result = " + call,
    word => "  %result.raw = " + call + taggedIr(word: word, register: "%result", operand: "%result.raw"),
  } + "  ret %UnoVal %result\n}\n\n"
}

/// Call a source function through its owning entry. Argument registers move
/// into the callee, so neither side repeats a retain/release pair and no
/// release may follow `musttail`.
function emitOwnedFunctionCall(mangled: String, entry: SourceEntry, args: List<String>, st: =EmitSt, position: ExprPosition): =LlvmER {
  let EmitSt(=code, meta) = st
  let reserved = reservedTemp(meta: meta, offset: 0)
  let arguments = untaggedArguments(words: entry.parameters, values: args, stem: reserved)
  let call = "call tailcc " + wordIr(word: entry.result) + " @" + entry.symbol + "(" + arguments.operand + ")\n"
  let scalar = match entry.result {
    TaggedWord => signatureScalar(sigs: meta.sigs, mangled: mangled),
    word => wordScalar(word: word),
  }
  let result = match entry.result {
    TaggedWord => viewRegister(scalar: scalar, register: reserved),
    _ => scalarRegister(scalar: scalar, register: reserved),
  }
  let callIr = match entry.result {
    TaggedWord => "  " + result + " = " + call,
    word => "  " + reserved + " = " + call + taggedIr(word: word, register: result, operand: reserved),
  }
  let word = returnedWord(locals: meta.locals)
  let locals = meta.locals
  let =prepared = appendCode(st: reserveTemps(code: code, meta: meta, count: 1), line: arguments.ir)
  return match position {
    ValuePosition => emitScalarView(value: result, scalar: scalar, st: appendCode(st: prepared, line: callIr)),
    ReturnPosition => {
      let =released = releaseLocalsTo(current: locals, keepCount: 0, st: prepared)
      let =transferred = if (word == entry.result) {
        produce appendCode(st: released, line: "  " + reserved + " = musttail " + call + "  ret " + wordIr(word: word) + " " + reserved + "\n")
      } else {
        produce emitReturn(value: result, st: appendCode(st: released, line: callIr))
      }
      produce LlvmER(st: markFnDone(st: transferred), val: result)
    },
  }
}

/// Build a constructor value from registers that move into it, in a dead block
/// of the same arity when this frame holds one.
function emitConstructorCall(mangled: String, args: List<String>, st: =EmitSt): =LlvmER {
  let EmitSt(=code, meta) = st
  let reserved = reservedTemp(meta: meta, offset: 0)
  let result = viewRegister(scalar: signatureScalar(sigs: meta.sigs, mangled: mangled), register: reserved)
  let arity = match list.length(of: args) { Ok(value) => value, Err(_) => panic("native constructor arity overflow") }
  let slots = reusableBlockSlots(locals: meta.locals, arity: arity, limit: 4)
  let =prepared = reserveTemps(code: code, meta: meta, count: 1)
  let fields = joinArgs(args: args, acc: "", first: Yes) + ")\n"
  let line = match slots {
    [] => "  " + result + " = call tailcc %UnoVal @" + owningFunctionName(mangled: mangled) + "(" + fields,
    _ => {
      let taken = takeReusableBlock(slots: slots, stem: reserved, index: 0, acc: TakenBlock(ir: "", block: "null"))
      produce taken.ir + "  " + result + " = call tailcc %UnoVal @" + rebuildingConstructorName(mangled: mangled) + "(ptr " + taken.block + ", " + fields
    },
  }
  return LlvmER(st: appendCode(st: prepared, line: line), val: result)
}

/// The newest `limit` slots; older blocks are released when their scope ends.
function reusableBlockSlots(locals: List<Local>, arity: Int, limit: Int): List<String> {
  if (limit == 0) {
    return []
  }
  return match locals {
    [] => [],
    [ReusableBlock(slot: slot, arity: capacity), ...rest] if capacity == arity => list.prepend(
      item: slot,
      onto: reusableBlockSlots(locals: rest, arity: arity, limit: match limit - 1 { Ok(value) => value, Err(_) => 0 }),
    ),
    [_, ...rest] => reusableBlockSlots(locals: rest, arity: arity, limit: limit),
  }
}

type TakenBlock = TakenBlock(ir: String, block: String)

/// Take the first block present in `slots`. A taken block leaves null in its
/// slot at once, so no path can build two values in it or release it again.
function takeReusableBlock(slots: List<String>, stem: String, index: Int, acc: TakenBlock): TakenBlock {
  return match slots {
    [] => acc,
    [slot, ...rest] => {
      let suffix = "." + util.intToString(n: index)
      let held = stem + ".held" + suffix
      let load = acc.ir + "  " + held + " = load ptr, ptr " + slot + "\n"
      let next = if (index == 0) {
        produce TakenBlock(ir: load + "  store ptr null, ptr " + slot + "\n", block: held)
      } else {
        let isTaken = stem + ".taken" + suffix
        let left = stem + ".left" + suffix
        let block = stem + ".block" + suffix
        produce TakenBlock(
          ir: load
            + "  " + isTaken + " = icmp ne ptr " + acc.block + ", null\n"
            + "  " + left + " = select i1 " + isTaken + ", ptr " + held + ", ptr null\n"
            + "  store ptr " + left + ", ptr " + slot + "\n"
            + "  " + block + " = select i1 " + isTaken + ", ptr " + acc.block + ", ptr " + held + "\n",
          block: block,
        )
      }
      produce takeReusableBlock(
        slots: rest, stem: stem,
        index: match index + 1 { Ok(value) => value, Err(_) => panic("native reusable block index overflow") },
        acc: next,
      )
    },
  }
}

function nativeCallTransfer(signature: Option<FnSig>): NativeCallTransfer {
  return match signature {
    Some(FnSig(mangled, params, OwningSourceCall(result), _)) => OwnedInvocation(entry: sourceEntry(mangled: mangled, params: params, result: result)),
    Some(FnSig(_, _, OwningConstructorCall, _)) => ConstructorInvocation,
    Some(FnSig(_, _, BorrowedCall, _)) | None => BorrowedInvocation,
    Some(ModuleValue(mangled, _)) | Some(NominalType(mangled, _)) => panic("module value or type reached direct native call: " + mangled),
  }
}

function functionReferenceArguments(arity: Int): List<String> {
  return functionArgumentRegisters(remaining: arity, index: 0, reversed: [])
}

function functionArgumentRegisters(remaining: Int, index: Int, reversed: List<String>): List<String> {
  return if (remaining == 0) { produce list.reverse(of: reversed) } else {
    produce functionArgumentRegisters(remaining: match remaining - 1 {
      Ok(value) => value, Err(_) => panic("native closure arity underflow"),
    }, index: match index + 1 {
      Ok(value) => value, Err(_) => panic("native closure argument index overflow"),
    }, reversed: list.prepend(item: "%arg" + util.intToString(n: index), onto: reversed))
  }
}

function releaseValuesIr(values: List<String>): String {
  return match values {
    [] => "",
    [value, ...rest] => if (needsArc(value: value) == No) {
      produce releaseValuesIr(values: rest)
    } else {
      produce "  call void @uno_arc_release_fast(%UnoVal " + value + ")\n" + releaseValuesIr(values: rest)
    },
  }
}

function emitTailApply(fnVal: String, args: List<String>, st: =EmitSt): =LlvmER {
  let arity = match list.length(of: args) { Ok(value) => value, Err(_) => panic("native closure arity overflow") }
  let EmitSt(=code, meta) = st
  let entry = reservedTemp(meta: meta, offset: 0)
  let owningCode = reservedTemp(meta: meta, offset: 1)
  let borrowedCode = reservedTemp(meta: meta, offset: 2)
  let environment = reservedTemp(meta: meta, offset: 3)
  let isSource = reservedTemp(meta: meta, offset: 4)
  let result = reservedTemp(meta: meta, offset: 5)
  let foreignResult = reservedTemp(meta: meta, offset: 6)
  let sourceLabel = "tail.source." + util.intToString(n: meta.tmp)
  let foreignLabel = "tail.foreign." + util.intToString(n: meta.tmp)
  let =reserved = reserveTemps(code: code, meta: meta, count: 7)
  let =released = releaseLocalsTo(current: meta.locals, keepCount: 0, st: reserved)
  let arguments = list.prepend(item: environment, onto: args)
  let =transferred = appendCode(st: released, line: "  " + entry + " = call %UnoClosureEntry @uno_closure_take_entry(%UnoVal " + fnVal + ", i64 " + util.intToString(n: arity) + ")\n"
    + "  " + borrowedCode + " = extractvalue %UnoClosureEntry " + entry + ", 0\n"
    + "  " + owningCode + " = extractvalue %UnoClosureEntry " + entry + ", 1\n"
    + "  " + environment + " = extractvalue %UnoClosureEntry " + entry + ", 2\n"
    + "  " + isSource + " = icmp ne ptr " + owningCode + ", null\n"
    + "  br i1 " + isSource + ", label %" + sourceLabel + ", label %" + foreignLabel + "\n"
    + sourceLabel + ":\n  " + result + " = musttail call tailcc %UnoVal " + owningCode
    + "(" + joinArgs(args: arguments, acc: "", first: Yes) + ")\n  ret %UnoVal " + result + "\n"
    + foreignLabel + ":\n  " + foreignResult + " = call %UnoVal " + borrowedCode
    + "(" + joinArgs(args: arguments, acc: "", first: Yes) + ")\n"
    + releaseValuesIr(values: arguments) + "  ret %UnoVal " + foreignResult + "\n")
  return LlvmER(st: markFnDone(st: transferred), val: result)
}

/// Move evaluated arguments out of the temporary slots that protected them
/// while later operands could still leave the function. The registers become
/// the only owners: an owning callee consumes them, a borrowed call releases
/// them after it returns.
function takeCallArguments(values: List<String>, st: =EmitSt): =EmitSt {
  let EmitSt(=code, meta) = st
  let remaining = withoutArgumentOwners(locals: meta.locals, values: values)
  return setLocalsWithoutRelease(st: EmitSt(code: code, meta: meta), locals: remaining)
}

function withoutArgumentOwners(locals: List<Local>, values: List<String>): List<Local> {
  return match locals {
    [TemporaryOwner(register: register, slot: slot), ...rest] => if (nameInList(name: register, xs: values) == Yes) {
      produce withoutArgumentOwners(locals: rest, values: values)
    } else {
      // A borrowed extern operand keeps its own owner until the call returns.
      produce list.prepend(
        item: TemporaryOwner(register: register, slot: slot),
        onto: withoutArgumentOwners(locals: rest, values: values),
      )
    },
    // Evaluated operands sit above every lexical binding of the caller.
    _ => locals,
  }
}

function emitCall(callee: Expr, args: List<LabeledValue<Expr>>, prefix: String, aliases: List<Alias>, st: =EmitSt, position: ExprPosition): =LlvmER {
  let EmitSt(=code, meta) = st
  let callerLocals = meta.locals
  let =input = EmitSt(code: code, meta: meta)
  let LlvmER(=called, value) = emitCallNode(callee: callee, args: args, prefix: prefix, aliases: aliases, st: input, position: position)
  return LlvmER(st: restoreLocals(st: called, locals: callerLocals), val: value)
}

function moduleNamespaces(imp: Import, sourceAlias: String, prefix: String, acc: List<Alias>): List<Alias> {
  let withSource = list.append(item: Alias(name: sourceAlias, prefix: prefix), onto: acc)
  return match imp {
    ImpNamed(path: _, items: _, span: _) => withSource,
    ImpPlain(path: path, span: _) | ImpAlias(path: path, name: _, span: _) => list.append(
      item: Alias(name: nameRoles.protocolModuleAlias(importPath: path), prefix: prefix), onto: withSource,
    ),
  }
}
