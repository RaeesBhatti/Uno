// AST — fully recursive through List/Option of the same type only.

import { type Span } from "file:./diag.uno"

export type BinOp =
  | OpAdd
  | OpSub
  | OpMul
  | OpDiv
  | OpRem
  | OpEq
  | OpNe
  | OpLt
  | OpLe
  | OpGt
  | OpGe
  | OpAnd
  | OpOr
  | OpCoalesce

export type PipeOp =
  | PipeNormal
  | PipeOptional

export type UnaOp =
  | UNeg
  | UNot
  /// A synchronous borrow written `*value`. It is valid only as the direct
  /// argument for a `*Type` parameter of a POSIX extern declaration and is
  /// erased before code generation.
  | UBorrow

export type TypeExpr =
  /// `linear` is the surface `=` sigil on this named type (`=File`). The
  /// checker verifies it against the type's declaration (R-LINEAR).
  | TENamed(name: String, args: List<TypeExpr>, linear: Bool)
  /// Anonymous record syntax is retained through parsing so checking can
  /// reject it with E0632 at the semantic boundary without losing fields.
  | TERecord(names: List<String>, fields: List<TypeExpr>)
  | TEVoid
  | TEFun(params: List<TypeExpr>, ret: TypeExpr)
  | TEHole

export type Param = Param(name: String, ty: TypeExpr, span: Span)

/// `private` is semantic module-boundary metadata, not formatting trivia.
export type CtorField = CtorField(name: String, ty: TypeExpr, isPrivate: Bool)

export type Ctor =
  | CtorNullary(name: String)
  | CtorPayload(name: String, ty: TypeExpr)
  | CtorShape(name: String, fields: List<CtorField>)

export type Pattern =
  | PWild
  /// `linear` is the binder sigil (`=x` in `Ok(=file)` / `let =x = …` patterns).
  | PBind(name: String, linear: Bool)
  | PLitInt(value: Int)
  | PLitStr(value: String)
  | PLitBool(value: Bool)
  | PLitVoid
  | PCtor(name: String, args: List<Pattern>)
  | PList(items: List<Pattern>, rest: Option<String>)

/// Expressions. Related lists use parallel lists (labels/pats alongside values).
export type Expr =
  | EInt(value: Int, span: Span)
  /// Float lexeme text (source digits). The LLVM backend emits its finite
  /// IEEE-754 payload directly after lexical validation.
  | EFloat(value: String, span: Span)
  | EBool(value: Bool, span: Span)
  | EStr(value: String, span: Span)
  /// Template text segments (holes + 1) and interpolated expressions.
  /// `tag` is None for an ordinary template and Some(expr) for an adjacent
  /// bare/qualified template tag. Keeping it on the node prevents parsing
  /// from silently erasing an executable tag.
  | ETemplate(tag: Option<Expr>, parts: List<String>, holes: List<Expr>, span: Span)
  | EVar(name: String, span: Span)
  /// argLabels: "" means bare/pun; otherwise label name.
  | ECall(callee: Expr, argLabels: List<String>, argVals: List<Expr>, span: Span)
  | EBinary(op: BinOp, left: Expr, right: Expr, span: Span)
  | EUnary(op: UnaOp, operand: Expr, span: Span)
  /// A synchronous byte-offset borrow written `*storage atBytes offset`.
  /// It is accepted only as one direct POSIX extern argument, so the derived
  /// address cannot be bound, returned, stored, or outlive the linear owner.
  /// Keeping this as an Expr node avoids a mutually recursive UnaOp/Expr type.
  | EExternBorrowAtBytes(storage: Expr, offset: Expr, span: Span)
  | EIf(cond: Expr, thenItems: List<Expr>, elseItems: List<Expr>, span: Span)
  | ETernary(cond: Expr, thenExpr: Expr, elseExpr: Expr, span: Span)
  /// Match arm metadata is stored in parallel lists. `None` is an unguarded
  /// arm; `Some(condition)` must pass after the pattern has bound its names.
  | EMatch(
      scrut: Expr,
      pats: List<Pattern>,
      guards: List<Option<Expr>>,
      bodies: List<Expr>,
      span: Span,
    )
  | EBlock(items: List<Expr>, span: Span)
  /// `linear` is the binder sigil on `let =x = …` (required iff the value is linear).
  | ELet(name: String, linear: Bool, ty: Option<TypeExpr>, value: Expr, span: Span)
  | ELetPattern(pat: Pattern, value: Expr, span: Span)
  | ELambda(params: List<Param>, body: Expr, span: Span)
  | EList(items: List<Expr>, span: Span)
  | ERecord(names: List<String>, vals: List<Expr>, span: Span)
  /// Dictionary literal keys are expressions, unlike record field labels.
  | EDict(keys: List<Expr>, vals: List<Expr>, span: Span)
  | EField(base: Expr, name: String, span: Span)
  | EOptionalField(base: Expr, name: String, span: Span)
  | EIndex(base: Expr, index: Expr, span: Span)
  | EPipe(op: PipeOp, subject: Expr, stage: Expr, span: Span)
  | ETry(inner: Expr, span: Span)
  | EAwait(inner: Expr, span: Span)
  | EReturn(inner: Expr, span: Span)
  | EProduce(inner: Expr, span: Span)
  | EPanic(inner: Expr, span: Span)
  | EInspect(inner: Expr, span: Span)

export type ExternFn = ExternFn(
  foreign: String,
  rename: Option<String>,
  generics: List<String>,
  params: List<Param>,
  ret: TypeExpr,
  span: Span,
)

/// A trusted target implementation for an existing Uno fallback function.
/// `foreign` is the host export; `local` is the canonical Uno binding.
export type ExternImpl = ExternImpl(foreign: String, local: String, span: Span)

/// A storage selector is deliberately closed: an extern may name the complete
/// scalar object, one literal C member, one fixed array slot, or one literal
/// member of a checked dynamic array element. Uno never receives a general
/// pointer, offset, or dereference operation.
export type ExternStorageSelector =
  | ExternStorageValue
  | ExternStorageField(String)
  | ExternStorageSlot(Int)
  | ExternStorageIndex
  | ExternStorageIndexedField(String)

/// Explicit operations on caller-owned C storage. The signature is ordinary
/// Uno source while `parameters` retains the direct-extern `*` markers erased
/// from TypeExpr by parsing.
export type ExternStorageOperation =
  | ExternStorageZeroed(signature: ExternFn)
  /// Observe whether a borrowed linear opaque host pointer is NULL without
  /// copying or consuming its sole owner.
  | ExternStorageNull(
      signature: ExternFn,
      parameters: List<ExternCParameter>,
    )
  | ExternStorageGet(
      selector: ExternStorageSelector,
      signature: ExternFn,
      parameters: List<ExternCParameter>,
    )
  | ExternStorageSet(
      selector: ExternStorageSelector,
      signature: ExternFn,
      parameters: List<ExternCParameter>,
    )
  /// `take index` reads one owned pointer element and clears its array slot in
  /// the same indivisible storage operation, transferring linear ownership to
  /// the returned Uno host value without duplication.
  | ExternStorageTake(
      selector: ExternStorageSelector,
      signature: ExternFn,
      parameters: List<ExternCParameter>,
    )
  /// Expose the stable address of this storage as one explicitly imported raw
  /// host observation. Ordinary Uno must keep the owning storage alive for as
  /// long as the private address can be retained by the host.
  | ExternStorageAddress(
      signature: ExternFn,
      parameters: List<ExternCParameter>,
    )
  /// Advance an explicit imported object pointer by a host-sized byte count.
  /// This operation performs pointer arithmetic only: it does not manufacture
  /// ownership, attach a bound, or validate the caller's lifetime proof.
  | ExternViewOffset(signature: ExternFn)
  /// Interpret one explicitly imported `void *` observation as this view's
  /// exact C pointer type. It performs no lookup, dereference, or ownership
  /// transition.
  | ExternViewInterpret(signature: ExternFn)
  | ExternStorageEnd(signature: ExternFn)

/// One operation exposed by an exact imported C function-pointer type.
/// `symbol` performs only the explicitly named POSIX dlsym-address
/// interpretation; `call` invokes the typed pointer; `end` consumes a linear
/// dynamic function capability without performing a host call.
export type ExternFunctionOperation =
  | ExternFunctionSymbol(
      signature: ExternFn,
      parameters: List<ExternCParameter>,
    )
  | ExternFunctionCall(
      signature: ExternFn,
      parameters: List<ExternCParameter>,
    )
  | ExternFunctionEnd(signature: ExternFn)

export type ExternFunctionType = ExternFunctionType(
  foreign: String,
  local: String,
  linear: Bool,
  operations: List<ExternFunctionOperation>,
  span: Span,
)

/// A program-lifetime C callback address implemented by one named ordinary
/// Uno function. Closures are deliberately not representable here.
export type ExternCallback = ExternCallback(
  functionType: String,
  local: String,
  implementation: String,
  /// A foreign-thread callback may run without a Uno thread entry. The
  /// checker therefore proves its complete reachable implementation uses
  /// only immediate host scalars/views and direct extern operations.
  threaded: Bool,
  span: Span,
)

/// One named member of caller-owned fixed C storage. Both names and types are
/// source declarations: the compiler emits the corresponding C struct member
/// and Clang remains the final ABI checker. No offset or untyped slot exists.
export type ExternLayoutField = ExternLayoutField(
  foreign: String,
  ty: TypeExpr,
  span: Span,
)

/// A C type selected by a POSIX extern declaration. Without a carrier the local
/// Uno type is opaque: source can pass values through matching extern functions,
/// but cannot construct, inspect, or coerce them. `linear` gives owned handles
/// the same exactly-once checking as an ordinary `type =Handle` declaration.
export type ExternType = ExternType(
  foreign: String,
  local: String,
  linear: Bool,
  /// Exported raw host types retain one nominal identity and one C spelling
  /// when explicitly imported by another POSIX module. They remain usable
  /// only in direct extern declarations; ordinary Uno code cannot construct
  /// or inspect an opaque value.
  exported: Bool,
  /// `type "size_t" as Size(value: Int)` exposes an integral C scalar as a
  /// transparent nominal Uno value. Construction and observation remain
  /// explicit in source while the generated adapter transports the raw word.
  carrier: Option<String>,
  /// `storage` is true only for addressable, caller-owned C storage. Its
  /// operations state every permitted construction, access, and lifetime end;
  /// an ordinary opaque/scalar host type has an empty operation list.
  storage: Bool,
  /// A view is a non-owning foreign pointer value with indexed read only. It
  /// has no construction, mutation, take, or lifetime operation.
  view: Bool,
  /// Mutation is opt-in at the extern declaration (`mutable view`). It still
  /// conveys no ownership and exposes only explicitly named set operations.
  mutableView: Bool,
  /// Dynamic array storage spells one C element type followed by `array` and
  /// receives its checked capacity explicitly in the zeroed constructor.
  dynamic: Bool,
  /// A fixed storage declaration may own the complete named C struct layout.
  /// `None` means the type is supplied by the included host header. `Some`
  /// is always checked non-empty, so declared and absent layouts cannot blur.
  layout: Option<List<ExternLayoutField>>,
  operations: List<ExternStorageOperation>,
  span: Span,
)

/// A C constant materialized as a private module value. Its explicit Uno type
/// is the complete conversion contract; C/Clang validates the selected
/// expression when the POSIX target is built.
export type ExternConstant = ExternConstant(
  foreign: String,
  local: String,
  ty: TypeExpr,
  /// Variables are read afresh on every use. Constants and variables share
  /// the same generated zero-argument getter ABI, but their source semantics
  /// and formatting remain distinct.
  variable: Bool,
  span: Span,
)

/// How one ordinary Uno parameter is projected into the C call. Scalar
/// parameters remain one ABI argument. Borrowed views are valid only for the
/// duration of the call and never escape into Uno values.
export type ExternCParameterPassing =
  | ExternCScalar
  | ExternCBorrowedCString
  | ExternCBorrowedBytes
  /// Exact raw host value borrowed for one synchronous call without consuming
  /// linear ownership. Unlike the String/Bytes projections above this performs
  /// no conversion, indirection, or expansion.
  | ExternCBorrowedOpaque

export type ExternCParameter = ExternCParameter(
  name: String,
  passing: ExternCParameterPassing,
  span: Span,
)

/// Result failures supported by the first POSIX ABI slice. Each predicate is
/// evaluated against the saved C result after errno has been snapshotted.
export type ExternCFailure =
  | ExternCNoFailure
  | ExternCNegativeErrno
  | ExternCMinusOneErrno
  | ExternCNonzeroErrno
  | ExternCNullErrno

/// One scalar projection from a fixed-size C POD output. `foreign` and the
/// optional unary `macro` are identifier-only; no general C expression or
/// pointer is representable in source.
export type ExternCPodField = ExternCPodField(
  local: String,
  foreign: String,
  macro: Option<String>,
  span: Span,
)

/// One trailing, stack-only C out pointer. `maximumBytes` is a source-level
/// constant enforced again with a generated C static assertion.
export type ExternCPodOutput = ExternCPodOutput(
  cType: String,
  maximumBytes: Int,
  fields: List<ExternCPodField>,
  span: Span,
)

/// A direct C function keeps an ordinary Uno signature while its extern-only
/// metadata describes host projection and failure conversion.
export type ExternCCallKind =
  | ExternCFixedFunction
  | ExternCVariadicFunction
  | ExternCMacroFunction

export type ExternCFunction = ExternCFunction(
  signature: ExternFn,
  /// Fixed functions have an exact addressable prototype. Variadic functions
  /// expose one explicit Uno argument list but have only a fixed C prefix.
  /// Function-like macros are direct expressions and are never addressable.
  callKind: ExternCCallKind,
  parameters: List<ExternCParameter>,
  returnType: Option<String>,
  failure: ExternCFailure,
  output: Option<ExternCPodOutput>,
)

export type ExternTargetBody =
  | ExternImplementations(List<ExternImpl>)
  | ExternDeclarations(
      types: List<ExternType>,
      functionTypes: List<ExternFunctionType>,
      constants: List<ExternConstant>,
      callbacks: List<ExternCallback>,
      functions: List<ExternCFunction>,
    )

export type ExternTarget =
  | ExternWeb
  | ExternPosix

/// A proof names one law; the claim itself lives only on DLaw.
export type ProofTarget = ProofTarget(module: Option<String>, name: String, span: Span)

export type ProofStep =
  | ProofDefinition(span: Span)
  | ProofUse(call: Expr, span: Span)
  | ProofCongruence(using: Expr, span: Span)
  | ProofMatch(scrut: Expr, arms: List<ProofArm>, span: Span)
  | ProofCalc(start: Expr, steps: List<ProofCalcStep>, span: Span)

export type ProofArm = ProofArm(pattern: Pattern, body: ProofStep, span: Span)

export type ProofCalcStep = ProofCalcStep(value: Expr, reason: ProofStep, span: Span)

export type Decl =
  | DFunction(
      name: String,
      generics: List<String>,
      params: List<Param>,
      ret: TypeExpr,
      body: List<Expr>,
      exported: Bool,
      isAsync: Bool,
      span: Span,
    )
  /// `exported` marks public API (export let) — exempt from R-RELEVANT unused checks.
  /// `linear` is the binder sigil on module-level `let =x` (always E0421 in v1).
  | DLet(
      name: String,
      linear: Bool,
      ty: Option<TypeExpr>,
      value: Expr,
      exported: Bool,
      span: Span,
    )
  /// A forbidden type equation is retained explicitly so the checker can
  /// diagnose E0632/E0633 without confusing it with a one-variant ADT.
  /// `linear` is the declaration sigil on `type =Name = …`.
  | DTypeEquation(
      name: String,
      linear: Bool,
      generics: List<String>,
      rhs: TypeExpr,
      exported: Bool,
      span: Span,
    )
  | DTypeSubset(
      name: String,
      linear: Bool,
      generics: List<String>,
      constructors: List<String>,
      parent: String,
      exported: Bool,
      span: Span,
    )
  | DType(
      name: String,
      linear: Bool,
      generics: List<String>,
      ctors: List<Ctor>,
      exported: Bool,
      span: Span,
    )
  | DExtern(path: String, fns: List<ExternFn>, span: Span)
  | DExternTarget(
      path: String,
      target: ExternTarget,
      body: ExternTargetBody,
      span: Span,
    )
  | DTest(name: String, body: List<Expr>, span: Span)
  | DLaw(name: String, params: List<Param>, claim: Expr, exported: Bool, span: Span)
  | DProof(target: ProofTarget, params: List<Param>, body: ProofStep, span: Span)

export type Import =
  | ImpPlain(path: String, span: Span)
  | ImpAlias(path: String, name: String, span: Span)
  | ImpNamed(path: String, items: List<ImportItem>, span: Span)

/// Named import specifier. `linear` is the surface `=` sigil on type imports
/// only (`import { type =File }`); value/ctor items are never linear-spelled.
export type ImportItem = ImportItem(name: String, isType: Bool, linear: Bool)

export type Module = Module(imports: List<Import>, decls: List<Decl>)
