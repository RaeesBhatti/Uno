// Syntax trees retain related values in one typed entry.

import { type Span } from "file:./diag.uno"
import { type Pred } from "file:./util.uno"
import "uno:list" as list

/// Whether a value or type must be consumed exactly once (R-LINEAR).
export type Linearity =
  | Linear
  | Unrestricted

/// Whether other modules may name a declaration.
export type Visibility =
  | Exported
  | Internal

/// The source literals `true` and `false`.
export type BoolLiteral =
  | LitTrue
  | LitFalse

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
  | TENamed(name: String, args: List<TypeExpr>, linear: Linearity)
  /// Anonymous record syntax is retained through parsing so checking can
  /// reject it with E0632 at the semantic boundary without losing fields.
  | TERecord(fields: List<NamedValue<TypeExpr>>)
  | TEVoid
  /// Function type. Parameters carry their call labels (`(item: T) => U`);
  /// a label is None only in the unlabeled spelling `(T) => U`.
  | TEFun(params: List<LabeledValue<TypeExpr>>, ret: TypeExpr)
  | TEHole

export type Param = Param(name: String, ty: TypeExpr, span: Span)

/// `private` is semantic module-boundary metadata, not formatting trivia.
export type CtorField = CtorField(name: String, ty: TypeExpr, isPrivate: Pred)

export type Ctor =
  | CtorNullary(name: String)
  | CtorPayload(name: String, ty: TypeExpr)
  | CtorShape(name: String, fields: List<CtorField>)

export type Pattern =
  | PWild
  /// `linear` is the binder sigil (`=x` in `Ok(=file)` / `let =x = …` patterns).
  | PBind(name: String, linear: Linearity)
  | PLitInt(value: Int)
  | PLitStr(value: String)
  | PLitBool(value: BoolLiteral)
  | PLitVoid
  | PCtor(name: String, args: List<LabeledValue<Pattern>>)
  /// Code generation consumes only layouts resolved from checked constructors.
  | PResolvedCtor(resolved: ResolvedConstructorPattern)
  | PList(items: List<Pattern>, rest: Option<String>)
  /// Bind the complete matched value while retaining its inner pattern.
  | PAlias(pattern: Pattern, name: String)

/// A field's name and value travel together through syntax and semantic trees.
export type NamedValue<T> = NamedValue(name: String, value: T)

/// None is an unlabeled expression or pun; Some carries its explicit label.
export type LabeledValue<T> = LabeledValue(label: Option<String>, value: T)

export type MatchArm = MatchArm(pattern: Pattern, guard: Option<Expr>, body: Expr)

/// A template owns its initial text and one following segment per interpolation.
export type TemplateInterpolation = TemplateInterpolation(value: Expr, followingText: String)

export type DictionaryEntry = DictionaryEntry(key: Expr, value: Expr)

export type ConstructorPatternField = ConstructorPatternField(index: Int, pattern: Pattern)

/// The layout is derived from one canonical named constructor signature. Its
/// length is the declared arity; fields retain sparse checked layout indices.
/// Private fields prevent other modules from constructing an unchecked value.
export type ResolvedConstructorPattern = ResolvedConstructorPattern(
  private layout: NamedValue<List<Option<String>>>,
  private fields: List<ConstructorPatternField>,
)

type ConstructorPatternError = ConstructorPatternError(message: String)
type ConstructorFieldsVerified = | ConstructorFieldsVerified

export function resolveConstructorPattern<T>(
  constructor: NamedValue<List<LabeledValue<T>>>,
  fields: List<ConstructorPatternField>,
): Result<ResolvedConstructorPattern, ConstructorPatternError> {
  return match list.length(of: constructor.value) {
    Err(_) => Err(ConstructorPatternError(message: "constructor layout exceeds the supported field count")),
    Ok(arity) => match validateConstructorFields(fields: fields, arity: arity, previous: None) {
      Err(error) => Err(error),
      Ok(_) => Ok(ResolvedConstructorPattern(
        layout: NamedValue(name: constructor.name, value: constructorLayoutLabels(parameters: constructor.value)),
        fields: fields,
      )),
    },
  }
}

function constructorLayoutLabels<T>(parameters: List<LabeledValue<T>>): List<Option<String>> {
  return match parameters {
    [] => [],
    [parameter, ...rest] => list.prepend(item: parameter.label, onto: constructorLayoutLabels(parameters: rest)),
  }
}

function validateConstructorFields(
  fields: List<ConstructorPatternField>,
  arity: Int,
  previous: Option<Int>,
): Result<ConstructorFieldsVerified, ConstructorPatternError> {
  return match fields {
    [] => Ok(ConstructorFieldsVerified),
    [field, ...rest] => if (field.index < 0 || field.index >= arity) {
      produce Err(ConstructorPatternError(message: "constructor pattern field index is outside its declared layout"))
    } else {
      produce match previous {
        Some(index) => if (field.index <= index) {
          produce Err(ConstructorPatternError(message: "constructor pattern fields must have unique ascending layout indices"))
        } else {
          produce validateConstructorFields(fields: rest, arity: arity, previous: Some(field.index))
        },
        None => validateConstructorFields(fields: rest, arity: arity, previous: Some(field.index)),
      }
    },
  }
}

export function resolvedConstructorLayout(
  resolved: ResolvedConstructorPattern,
): NamedValue<List<Option<String>>> {
  return resolved.layout
}

export function resolvedConstructorFields(
  resolved: ResolvedConstructorPattern,
): List<ConstructorPatternField> {
  return resolved.fields
}

/// The label of one declared field; positional fields have none.
export function constructorFieldLabel(labels: List<Option<String>>, index: Int): Option<String> {
  return match labels {
    [] => None,
    [label, ...rest] => index == 0 ? label : constructorFieldLabel(labels: rest, index: match index - 1 { Ok(next) => next, Err(_) => index }),
  }
}

/// The source spelling of a resolved pattern.
export function resolvedPatternSource(resolved: ResolvedConstructorPattern): Pattern {
  return PCtor(name: resolved.layout.name, args: list.map(
    over: resolved.fields,
    transform: (field: ConstructorPatternField) => LabeledValue(
      label: constructorFieldLabel(labels: resolved.layout.value, index: field.index), value: field.pattern,
    ),
  ))
}

/// Rewrite checked child patterns without changing their validated positions
/// or the constructor signature that owns those positions.
export function mapResolvedConstructorFields(
  resolved: ResolvedConstructorPattern,
  transform: (field: ConstructorPatternField) => Pattern,
): Pattern {
  return PResolvedCtor(resolved: ResolvedConstructorPattern(
    layout: resolved.layout,
    fields: list.map(
      over: resolved.fields,
      transform: (field: ConstructorPatternField) => ConstructorPatternField(
        index: field.index,
        pattern: transform(field: field),
      ),
    ),
  ))
}

/// Expressions.
export type Expr =
  | EInt(value: Int, span: Span)
  /// Float lexeme text (source digits). The LLVM backend emits its finite
  /// IEEE-754 payload directly after lexical validation.
  | EFloat(value: String, span: Span)
  | EBool(value: BoolLiteral, span: Span)
  | EStr(value: String, span: Span)
  /// `tag` is None for an ordinary template and Some(expr) for an adjacent
  /// bare/qualified template tag. Keeping it on the node prevents parsing
  /// from silently erasing an executable tag.
  | ETemplate(
      tag: Option<Expr>,
      head: String,
      interpolations: List<TemplateInterpolation>,
      span: Span,
    )
  | EVar(name: String, span: Span)
  | ECall(callee: Expr, args: List<LabeledValue<Expr>>, span: Span)
  | EBinary(op: BinOp, left: Expr, right: Expr, span: Span)
  | EUnary(op: UnaOp, operand: Expr, span: Span)
  /// A synchronous byte-offset borrow written `*storage atBytes offset`.
  /// It is accepted only as one direct POSIX extern argument, so the derived
  /// address cannot be bound, returned, stored, or outlive the linear owner.
  /// Keeping this as an Expr node avoids a mutually recursive UnaOp/Expr type.
  | EExternBorrowAtBytes(storage: Expr, offset: Expr, span: Span)
  | EIf(cond: Expr, thenItems: List<Expr>, elseItems: List<Expr>, span: Span)
  | ETernary(cond: Expr, thenExpr: Expr, elseExpr: Expr, span: Span)
  /// Each guard must pass after its pattern has bound the arm's names.
  | EMatch(scrut: Expr, arms: List<MatchArm>, span: Span)
  | EBlock(items: List<Expr>, span: Span)
  /// `linear` is the binder sigil on `let =x = …` (required iff the value is linear).
  | ELet(name: String, linear: Linearity, ty: Option<TypeExpr>, value: Expr, span: Span)
  | ELetPattern(pat: Pattern, value: Expr, span: Span)
  | ELambda(params: List<Param>, body: Expr, span: Span)
  | EList(items: List<Expr>, span: Span)
  | ERecord(fields: List<NamedValue<Expr>>, span: Span)
  /// Dictionary literal keys are expressions, unlike record field labels.
  | EDict(entries: List<DictionaryEntry>, span: Span)
  | EField(base: Expr, name: String, span: Span)
  | EOptionalField(base: Expr, name: String, span: Span)
  | EIndex(base: Expr, index: Expr, span: Span)
  | EPipe(op: PipeOp, subject: Expr, stage: Expr, span: Span)
  | ETry(inner: Expr, span: Span)
  | EAwait(inner: Expr, span: Span)
  | EReturn(inner: Expr, span: Span)
  | EProduce(inner: Expr, span: Span)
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
  linear: Linearity,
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
  threaded: Pred,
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
  linear: Linearity,
  /// Exported raw host types retain one nominal identity and one C spelling
  /// when explicitly imported by another POSIX module. They remain usable
  /// only in direct extern declarations; ordinary Uno code cannot construct
  /// or inspect an opaque value.
  exported: Visibility,
  /// `type "size_t" as Size(value: Int)` exposes an integral C scalar as a
  /// transparent nominal Uno value. Construction and observation remain
  /// explicit in source while the generated adapter transports the raw word.
  carrier: Option<String>,
  /// `storage` is true only for addressable, caller-owned C storage. Its
  /// operations state every permitted construction, access, and lifetime end;
  /// an ordinary opaque/scalar host type has an empty operation list.
  storage: Pred,
  /// A view is a non-owning foreign pointer value with indexed read only. It
  /// has no construction, mutation, take, or lifetime operation.
  view: Pred,
  /// Mutation is opt-in at the extern declaration (`mutable view`). It still
  /// conveys no ownership and exposes only explicitly named set operations.
  mutableView: Pred,
  /// Dynamic array storage spells one C element type followed by `array` and
  /// receives its checked capacity explicitly in the zeroed constructor.
  dynamic: Pred,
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
  variable: Pred,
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
      exported: Visibility,
      isAsync: Pred,
      span: Span,
    )
  /// `exported` marks public API (export let) — exempt from R-RELEVANT unused checks.
  /// `linear` is the binder sigil on module-level `let =x` (always E0421 in v1).
  | DLet(
      name: String,
      linear: Linearity,
      ty: Option<TypeExpr>,
      value: Expr,
      exported: Visibility,
      span: Span,
    )
  /// A forbidden type equation is retained explicitly so the checker can
  /// diagnose E0632/E0633 without confusing it with a one-variant ADT.
  /// `linear` is the declaration sigil on `type =Name = …`.
  | DTypeEquation(
      name: String,
      linear: Linearity,
      generics: List<String>,
      rhs: TypeExpr,
      exported: Visibility,
      span: Span,
    )
  | DTypeSubset(
      name: String,
      linear: Linearity,
      generics: List<String>,
      constructors: List<String>,
      parent: String,
      exported: Visibility,
      span: Span,
    )
  | DType(
      name: String,
      linear: Linearity,
      generics: List<String>,
      ctors: List<Ctor>,
      exported: Visibility,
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
  | DLaw(name: String, params: List<Param>, claim: Expr, exported: Visibility, span: Span)
  | DProof(target: ProofTarget, params: List<Param>, body: ProofStep, span: Span)

export type Import =
  | ImpPlain(path: String, span: Span)
  | ImpAlias(path: String, name: String, span: Span)
  | ImpNamed(path: String, items: List<ImportItem>, span: Span)

/// Named import specifier. `linear` is the surface `=` sigil on type imports
/// only (`import { type =File }`); value/ctor items are never linear-spelled.
export type ImportItem = ImportItem(name: String, isType: Pred, linear: Linearity)

export type Module = Module(imports: List<Import>, decls: List<Decl>)

/// The parameter types of a function type, without their labels.
export function functionTypeParameterTypes(params: List<LabeledValue<TypeExpr>>): List<TypeExpr> {
  return match params {
    [] => [],
    [param, ...rest] => list.prepend(item: param.value, onto: functionTypeParameterTypes(params: rest)),
  }
}
