// Conservative source-law verifier. This module deliberately recognizes a
// small, explicit fragment; every unrecognized shape is rejected.

import "uno:list"
import "uno:string"
import "file:./modules.uno" as moduleGraph
import "file:./check.uno" as check
import "file:./names.uno" as nameRoles
import { type LoadedModule, SourceImplementation, CanonicalRuntime, OptimizedWebRuntime } from "file:./modules.uno"
import { type Span, Span } from "file:./diag.uno"
import "file:./util.uno" as util
import { type Pred, Yes, No } from "file:./util.uno"
import "file:./ast.uno" as ast
import {
  type BoolLiteral,
  type Module,
  type Import,
  type Decl,
  type Expr,
  type NamedValue,
  NamedValue,
  type LabeledValue,
  LabeledValue,
  type MatchArm,
  type ConstructorPatternField,
  PAlias,
  type Pattern,
  type TypeExpr,
  type Param,
  type Ctor,
  type CtorField,
  type ExternFn,
  type ImportItem,
  type ProofTarget,
  type ProofStep,
  type ProofArm,
  type ProofCalcStep,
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
  ExternImpl,
  DLaw,
  DProof,
  ImpPlain,
  ImpAlias,
  ImpNamed,
  TENamed,
  TEVoid,
  TERecord,
  TEFun,
  TEHole,
  CtorNullary,
  CtorPayload,
  CtorShape,
  CtorField,
  EInt,
  EFloat,
  EBool,
  EStr,
  EVar,
  ECall,
  EBinary,
  EIf,
  ETernary,
  EMatch,
  EBlock,
  ELet,
  ELetPattern,
  EReturn,
  EProduce,
  EPanic,
  EAwait,
  EList,
  ERecord,
  EDict,
  EField,
  EOptionalField,
  EIndex,
  EPipe,
  ETry,
  EInspect,
  EUnary,
  ETemplate,
  EExternBorrowAtBytes,
  OpEq,
  Param,
  PBind,
  PWild,
  PCtor,
  PResolvedCtor,
  PList,
  Linear,
  Unrestricted,
  Exported,
  LitTrue,
} from "file:./ast.uno"

export type ProofReport = ProofReport(
  report: String,
  proved: Int,
  feedback: List<ProofFeedback>,
)

export type ProofBackend = ProofPosix | ProofWeb

export type ProofFeedback =
  | ProofGoal(
      sourcePath: String,
      span: Span,
      lawPath: String,
      lawName: String,
      hypotheses: List<ProofBindingFeedback>,
      expected: ProofEqualityFeedback,
    )
  | ProofFailure(
      sourcePath: String,
      span: Span,
      lawPath: String,
      lawName: String,
      hypotheses: List<ProofBindingFeedback>,
      diagnostic: ProofDiagnostic,
      expected: Option<ProofEqualityFeedback>,
      established: Option<ProofEqualityFeedback>,
    )

export type ProofBindingFeedback = ProofBindingFeedback(
  name: String,
  typeText: String,
  termText: String,
  descendantOf: Option<String>,
)

export type ProofEqualityFeedback = ProofEqualityFeedback(left: String, right: String)

export type ProofDiagnostic = ProofDiagnostic(code: String, message: String)

type VerifyError = VerifyError(message: String)

type Law = Law(path: String, loaded: LoadedModule, name: String, params: List<Param>, claim: Expr, span: Span)
type Proof = Proof(path: String, loaded: LoadedModule, target: ProofTarget, params: List<Param>, body: ProofStep, span: Span, backend: ProofBackend)
type FunctionRef = FunctionRef(path: String, loaded: LoadedModule, name: String, decl: Decl)
type TypeRef = TypeRef(path: String, loaded: LoadedModule, name: String, decl: Decl)
type ConstructorRef = ConstructorRef(path: String, typeName: String, name: String, decl: Ctor)
// A run fixes the source graph, backend and unique proof for each law. Keep
// completed results separate from the active paths used for cycle detection.
type ProofCache = ProofCache(verified: List<VerifiedLaw>, eligible: List<String>)
type VerifiedLaw = VerifiedLaw(id: String, feedback: List<ProofFeedback>)
type CheckedValue<T> = CheckedValue(value: T, cache: ProofCache)
type LawVerification =
  | LawVerified(feedback: List<ProofFeedback>, cache: ProofCache)
  | LawRejected(feedback: List<ProofFeedback>)
type ProofStepChecked = ProofStepChecked(fixed: Option<RecursiveChoice>, feedback: List<ProofFeedback>, cache: ProofCache)
type ProofStepFailure = ProofStepFailure(prior: List<ProofFeedback>, failure: ProofFeedback)

type Term =
  | TermVar(name: String)
  | TermInt(value: Int)
  | TermBool(value: BoolLiteral)
  | TermString(value: String)
  | TermListNil
  | TermListCons(head: Term, tail: Term)
  | TermListSnoc(item: Term, base: Term)
  | TermConstructor(path: String, typeName: String, name: String, fields: List<Term>)
  | TermField(base: Term, name: String)
  | TermCall(path: String, name: String, args: List<Term>)

type Equality = Equality(left: Term, right: Term)
type OperandTypes = OperandTypes(left: TypeExpr, right: TypeExpr)
type TypeSubstitution = TypeSubstitution(name: String, ty: TypeExpr)
type ListPrimitiveCall = ListPrimitiveCall(foreign: String, params: List<Param>)
type Binding = Binding(name: String, term: Term, ty: TypeExpr, descendantOf: Option<String>)
type ProofContext = ProofContext(bindings: List<Binding>)
type InstantiatedArgument = InstantiatedArgument(expression: Expr, value: Term)
type RecursiveChoice = RecursiveChoice(index: Int, name: String)

/// Check every law in `lawModules` against the target-selected source graph.
/// `entryRoot` is canonical so POSIX startup appended by the loader cannot be
/// mistaken for the user's entry module.
export function prove(
  backend: ProofBackend,
  entryModules: List<LoadedModule>,
  lawModules: List<LoadedModule>,
  proofModules: List<LoadedModule>,
  lawRoot: String,
  proofRoot: String,
  entryRoot: String,
): ProofReport {
  let inventory = collectInventory(lawModules: lawModules, proofModules: proofModules, backend: backend)
  return if (inventory.report != "") {
    produce ProofReport(
      report: proofFailureMessage(feedback: match inventory.failure {
        Some(failure) => failure,
        None => panic("proof inventory report is missing its structured diagnostic"),
      }),
      proved: 0,
      feedback: match inventory.failure {
        Some(failure) => [failure],
        None => panic("proof inventory report is missing its structured diagnostic"),
      },
    )
  } else if (findLoaded(path: entryRoot, modules: entryModules) == None) {
    produce preflightFailure(
      path: entryRoot,
      lawPath: lawRoot,
      message: "error: selected target graph does not contain entry `" + entryRoot + "`",
    )
  } else if (findLoaded(path: lawRoot, modules: lawModules) == None) {
    produce preflightFailure(
      path: lawRoot,
      lawPath: lawRoot,
      message: "error: law root is absent from its loaded graph: `" + lawRoot + "`",
    )
  } else if (findLoaded(path: proofRoot, modules: proofModules) == None) {
    produce preflightFailure(
      path: proofRoot,
      lawPath: lawRoot,
      message: "error: proof root is absent from its loaded graph: `" + proofRoot + "`",
    )
  } else if (proofRootImportsLawRoot(
    proofRoot: proofRoot,
    lawRoot: lawRoot,
    proofModules: proofModules,
  ) == No) {
    produce preflightFailure(
      path: proofRoot,
      lawPath: lawRoot,
      message: "error: proof root `" + proofRoot + "` must directly import law root `" + lawRoot + "`",
    )
  } else if (inventory.laws == []) {
    produce preflightFailure(
      path: lawRoot,
      lawPath: lawRoot,
      message: "error: law root import graph contains no laws",
    )
  } else {
    produce match checkCoverage(
      laws: inventory.laws,
      proofs: inventory.proofs,
      lawModules: lawModules,
      entryModules: entryModules,
      backend: backend,
    ) {
      Some(issue) => ProofReport(
        report: issue.report,
        proved: 0,
        feedback: [issue.feedback],
      ),
      None => verifyLaws(
        pending: inventory.laws,
        allLaws: inventory.laws,
        proofs: inventory.proofs,
        entryModules: entryModules,
        lawModules: lawModules,
        proofModules: proofModules,
        cache: ProofCache(verified: [], eligible: []),
        proved: 0,
        feedback: [],
      ),
    }
  }
}

function preflightFailure(path: String, lawPath: String, message: String): ProofReport {
  let failure = makeFailureFeedback(
    sourcePath: path,
    span: Span(start: 0, end: 0),
    lawPath: lawPath,
    lawName: "",
    message: message,
    hypotheses: [],
    expected: None,
    established: None,
  )
  return ProofReport(
    report: proofFailureMessage(feedback: failure),
    proved: 0,
    feedback: [failure],
  )
}

function makeFailureFeedback(
  sourcePath: String,
  span: Span,
  lawPath: String,
  lawName: String,
  message: String,
  hypotheses: List<ProofBindingFeedback>,
  expected: Option<ProofEqualityFeedback>,
  established: Option<ProofEqualityFeedback>,
): ProofFeedback {
  return ProofFailure(
    sourcePath: sourcePath,
    span: span,
    lawPath: lawPath,
    lawName: lawName,
    hypotheses: hypotheses,
    diagnostic: ProofDiagnostic(code: "E_PROVE", message: message),
    expected: expected,
    established: established,
  )
}

type Inventory = Inventory(
  laws: List<Law>,
  proofs: List<Proof>,
  report: String,
  failure: Option<ProofFeedback>,
)
type CoverageFailure = CoverageFailure(report: String, feedback: ProofFeedback)

function collectInventory(
  lawModules: List<LoadedModule>,
  proofModules: List<LoadedModule>,
  backend: ProofBackend,
): Inventory {
  let laws = collectLaws(modules: lawModules, acc: [])
  let proofs = collectProofs(modules: proofModules, backend: backend, acc: [])
  let duplicateLaw = duplicateLawDecl(laws: laws, seen: [])
  let duplicateProof = duplicateProofDecl(proofs: proofs, seen: [])
  return match duplicateLaw {
    Some(law) => {
      let message = "error: duplicate law declaration `" + law.path + "#" + law.name + "`"
      produce Inventory(
        laws: laws,
        proofs: proofs,
        report: message,
        failure: Some(makeFailureFeedback(
          sourcePath: law.path,
          span: law.span,
          lawPath: law.path,
          lawName: law.name,
          message: message,
          hypotheses: [],
          expected: None,
          established: None,
        )),
      )
    },
    None => match duplicateProof {
      Some(proof) => {
        let id = proofTargetId(proof: proof)
        let displayedId = if (id == "") { produce "invalid target in " + proof.path } else { produce id }
        let message = "error: duplicate proof for `" + displayedId + "`"
        let lawPath = match proof.target.module {
          None => proof.path,
          Some(alias) => match importAliasPath(alias: alias, loaded: proof.loaded) {
            Some(path) => path,
            None => proof.path,
          },
        }
        produce Inventory(
          laws: laws,
          proofs: proofs,
          report: message,
          failure: Some(makeFailureFeedback(
            sourcePath: proof.path,
            span: proof.span,
            lawPath: lawPath,
            lawName: proof.target.name,
            message: message,
            hypotheses: [],
            expected: None,
            established: None,
          )),
        )
      },
      None => Inventory(laws: laws, proofs: proofs, report: "", failure: None),
    },
  }
}

function collectLaws(modules: List<LoadedModule>, acc: List<Law>): List<Law> {
  return collectLawsGo(pending: modules, all: modules, acc: acc)
}

function collectLawsGo(pending: List<LoadedModule>, all: List<LoadedModule>, acc: List<Law>): List<Law> {
  return match pending {
    [] => acc,
    [loaded, ...rest] => collectLawsGo(
      pending: rest,
      all: all,
      acc: collectLawDecls(path: loaded.path, loaded: loaded, decls: loaded.module.decls, all: all, acc: acc),
    ),
  }
}

/// Parameter types are qualified in the declaring module's scope here, once,
/// so every later use of a law or proof signature keeps its provenance.
function collectLawDecls(
  path: String,
  loaded: LoadedModule,
  decls: List<Decl>,
  all: List<LoadedModule>,
  acc: List<Law>,
): List<Law> {
  return match decls {
    [] => acc,
    [decl, ...rest] => {
      let next = match decl {
        DLaw(name: name, params: params, claim: claim, exported: _, span: span) =>
          list.append(item: Law(
            path: path,
            loaded: loaded,
            name: name,
            params: qualifyParams(params: params, path: path, modules: all, generics: []),
            claim: claim,
            span: span,
          ), onto: acc),
        _ => acc,
      }
      produce collectLawDecls(path: path, loaded: loaded, decls: rest, all: all, acc: next)
    },
  }
}

function collectProofs(modules: List<LoadedModule>, backend: ProofBackend, acc: List<Proof>): List<Proof> {
  return collectProofsGo(pending: modules, all: modules, backend: backend, acc: acc)
}

function collectProofsGo(pending: List<LoadedModule>, all: List<LoadedModule>, backend: ProofBackend, acc: List<Proof>): List<Proof> {
  return match pending {
    [] => acc,
    [loaded, ...rest] => collectProofsGo(
      pending: rest,
      all: all,
      backend: backend,
      acc: collectProofDecls(path: loaded.path, loaded: loaded, decls: loaded.module.decls, all: all, backend: backend, acc: acc),
    ),
  }
}

function collectProofDecls(
  path: String,
  loaded: LoadedModule,
  decls: List<Decl>,
  all: List<LoadedModule>,
  backend: ProofBackend,
  acc: List<Proof>,
): List<Proof> {
  return match decls {
    [] => acc,
    [decl, ...rest] => {
      let next = match decl {
        DProof(target: target, params: params, body: body, span: span) =>
          list.append(item: Proof(
            path: path,
            loaded: loaded,
            target: target,
            params: qualifyParams(params: params, path: path, modules: all, generics: []),
            body: body,
            span: span,
            backend: backend,
          ), onto: acc),
        _ => acc,
      }
      produce collectProofDecls(path: path, loaded: loaded, decls: rest, all: all, backend: backend, acc: next)
    },
  }
}

function duplicateLawDecl(laws: List<Law>, seen: List<String>): Option<Law> {
  return match laws {
    [] => None,
    [law, ...rest] => {
      let key = law.path + "#" + law.name
      produce if (containsString(values: seen, expected: key) == Yes) {
        produce Some(law)
      } else {
        produce duplicateLawDecl(laws: rest, seen: list.prepend(item: key, onto: seen))
      }
    },
  }
}

function duplicateProofDecl(proofs: List<Proof>, seen: List<String>): Option<Proof> {
  return match proofs {
    [] => None,
    [proof, ...rest] => {
      let id = proofTargetId(proof: proof)
      produce if (id == "" || containsString(values: seen, expected: id) == Yes) {
        produce Some(proof)
      } else {
        produce duplicateProofDecl(proofs: rest, seen: list.prepend(item: id, onto: seen))
      }
    },
  }
}

function proofTargetId(proof: Proof): String {
  return match proof.target.module {
    None => proof.path + "#" + proof.target.name,
    Some(alias) => match importAliasPath(
      alias: alias,
      loaded: proof.loaded,
    ) {
      None => "",
      Some(path) => path + "#" + proof.target.name,
    },
  }
}

function proofRootImportsLawRoot(
  proofRoot: String,
  lawRoot: String,
  proofModules: List<LoadedModule>,
): Pred {
  return match findLoaded(path: proofRoot, modules: proofModules) {
    None => No,
    Some(loaded) => importsPath(imports: loaded.module.imports, fromPath: proofRoot, wanted: lawRoot),
  }
}

function importsPath(imports: List<Import>, fromPath: String, wanted: String): Pred {
  return match imports {
    [] => No,
    [imp, ...rest] => {
      let path = importSourcePath(imp: imp, fromPath: fromPath)
      produce if (path == wanted) {
        produce Yes
      } else {
        produce importsPath(imports: rest, fromPath: fromPath, wanted: wanted)
      }
    },
  }
}

function importSourcePath(imp: Import, fromPath: String): String {
  let path = match imp {
    ImpPlain(path: path, span: _) => path,
    ImpAlias(path: path, name: _, span: _) => path,
    ImpNamed(path: path, items: _, span: _) => path,
  }
  return importedSourcePath(path: path, fromPath: fromPath)
}

function importedSourcePath(path: String, fromPath: String): String {
  return match moduleGraph.importedSourcePath(importPath: path, fromPath: fromPath) {
    Some(source) => source,
    None => "",
  }
}

function importAliasPath(alias: String, loaded: LoadedModule): Option<String> {
  return importAliasPathGo(alias: alias, fromPath: loaded.path, imports: loaded.module.imports)
}

function importAlias(imp: Import): String {
  return match imp {
    ImpAlias(path: _, name: name, span: _) => name,
    ImpPlain(path: path, span: _) => plainAlias(path: path),
    ImpNamed(path: path, items: _, span: _) => nameRoles.protocolModuleAlias(importPath: path),
  }
}

function importAliasPathGo(alias: String, fromPath: String, imports: List<Import>): Option<String> {
  return match imports {
    [] => None,
    [imp, ...rest] => {
      produce if (importAlias(imp: imp) == alias) {
        let canonical = importSourcePath(imp: imp, fromPath: fromPath)
        produce if (canonical == "") { produce None } else { produce Some(canonical) }
      } else {
        produce importAliasPathGo(alias: alias, fromPath: fromPath, imports: rest)
      }
    },
  }
}

function plainAlias(path: String): String {
  let n = string.length(of: path)
  let base = plainAliasFrom(path: path, i: 0, last: 0)
  let slice = string.slice(of: path, from: base, to: n)
  return if (util.endsWith(s: slice, suffix: ".uno") == Yes) {
    produce string.slice(of: slice, from: 0, to: match string.length(of: slice) - 4 { Ok(v) => v, Err(_) => 0 })
  } else {
    produce slice
  }
}

function plainAliasFrom(path: String, i: Int, last: Int): Int {
  if (i >= string.length(of: path)) {
    return last
  } else {
    let next = match i + 1 { Ok(v) => v, Err(_) => i }
    let ch = util.charAt(s: path, i: i)
    return plainAliasFrom(path: path, i: next, last: if (ch == "/" || ch == ":") { produce next } else { produce last })
  }
}

function findLoaded(path: String, modules: List<LoadedModule>): Option<LoadedModule> {
  return match modules {
    [] => None,
    [loaded, ...rest] => if (loaded.path == path) {
      produce Some(loaded)
    } else {
      produce findLoaded(path: path, modules: rest)
    },
  }
}

function containsString(values: List<String>, expected: String): Pred {
  return match values {
    [] => No,
    [value, ...rest] => if (value == expected) { produce Yes } else { produce containsString(values: rest, expected: expected) },
  }
}

function appendStrings(left: List<String>, right: List<String>): List<String> {
  return match left {
    [] => right,
    [value, ...rest] => list.prepend(item: value, onto: appendStrings(left: rest, right: right)),
  }
}

function appendExprs(left: List<Expr>, right: List<Expr>): List<Expr> {
  return match left {
    [] => right,
    [value, ...rest] => list.prepend(item: value, onto: appendExprs(left: rest, right: right)),
  }
}

function checkCoverage(
  laws: List<Law>,
  proofs: List<Proof>,
  lawModules: List<LoadedModule>,
  entryModules: List<LoadedModule>,
  backend: ProofBackend,
): Option<CoverageFailure> {
  return match findMissingProofLaw(laws: laws, proofs: proofs) {
    Some(law) => {
      let message = "error: missing proof for law `" + law.path + "#" + law.name + "`"
      let context = contextForParams(params: law.params, descendantOf: None)
      produce match missingLawGoal(
        law: law,
        lawModules: lawModules,
        entryModules: entryModules,
        context: context,
        backend: backend,
      ) {
        Ok(goal) => Some(CoverageFailure(
          report: message,
          feedback: makeFailureFeedback(
            sourcePath: law.path,
            span: law.span,
            lawPath: law.path,
            lawName: law.name,
            message: message,
            hypotheses: feedbackBindings(context: context),
            expected: Some(feedbackEquality(left: goal.left, right: goal.right)),
            established: None,
          ),
        )),
        Err(goalError) => Some(CoverageFailure(
          report: message,
          feedback: ProofFailure(
            sourcePath: law.path,
            span: law.span,
            lawPath: law.path,
            lawName: law.name,
            hypotheses: feedbackBindings(context: context),
            diagnostic: ProofDiagnostic(
              code: "E_PROVE_GOAL_UNAVAILABLE",
              message: message + "; equality goal unavailable: " + goalError.message,
            ),
            expected: None,
            established: None,
          ),
        )),
      }
    },
    None => match findOrphanProofDecl(laws: laws, proofs: proofs) {
      None => None,
      Some(feedback) => Some(CoverageFailure(
        report: proofFailureMessage(feedback: feedback),
        feedback: feedback,
      )),
    },
  }
}

function missingLawGoal(
  law: Law,
  lawModules: List<LoadedModule>,
  entryModules: List<LoadedModule>,
  context: ProofContext,
  backend: ProofBackend,
): Result<Equality, VerifyError> {
  let claimIssue = lawEquality(law: law, typeModules: lawModules, entryModules: entryModules)
  if (claimIssue != "") {
    return Err(VerifyError(message: claimIssue))
  }
  let parameterIssue = safeParamTypes(params: law.params, generics: [], path: law.path, entryModules: lawModules)
  if (parameterIssue != "") {
    return Err(VerifyError(message: parameterIssue))
  }
  let targetTypeIssue = paramTypesInEntryGraph(
    params: law.params,
    path: law.path,
    typeModules: lawModules,
    entryModules: entryModules,
  )
  if (targetTypeIssue != "") {
    return Err(VerifyError(message: targetTypeIssue))
  }
  return match lawDependencyEligibility(law: law, entryModules: entryModules, backend: backend, cache: ProofCache(verified: [], eligible: [])) {
    Err(issue) => Err(issue),
    Ok(_) => lawGoal(law: law, context: context, entryModules: entryModules, fuel: 4096),
  }
}

function findOrphanProofDecl(laws: List<Law>, proofs: List<Proof>): Option<ProofFeedback> {
  return match proofs {
    [] => None,
    [proof, ...rest] => {
      let id = proofTargetId(proof: proof)
      produce if (findLawById(id: id, laws: laws) == None) {
        let message = "error: proof `" + id + "` does not name a law in the selected law root"
        let lawPath = match proof.target.module {
          None => proof.path,
          Some(alias) => match importAliasPath(alias: alias, loaded: proof.loaded) {
            Some(path) => path,
            None => proof.path,
          },
        }
        produce Some(makeFailureFeedback(
          sourcePath: proof.path,
          span: proof.span,
          lawPath: lawPath,
          lawName: proof.target.name,
          message: message,
          hypotheses: feedbackBindings(context: contextForParams(params: proof.params, descendantOf: None)),
          expected: None,
          established: None,
        ))
      } else {
        produce findOrphanProofDecl(laws: laws, proofs: rest)
      }
    },
  }
}

function findMissingProofLaw(laws: List<Law>, proofs: List<Proof>): Option<Law> {
  return match laws {
    [] => None,
    [law, ...rest] => if (findProofForLaw(law: law, proofs: proofs) == None) {
      produce Some(law)
    } else {
      produce findMissingProofLaw(laws: rest, proofs: proofs)
    },
  }
}

function findProofForLaw(law: Law, proofs: List<Proof>): Option<Proof> {
  let id = law.path + "#" + law.name
  return findProofById(id: id, proofs: proofs)
}

function findProofById(id: String, proofs: List<Proof>): Option<Proof> {
  return match proofs {
    [] => None,
    [proof, ...rest] => if (proofTargetId(proof: proof) == id) {
      produce Some(proof)
    } else {
      produce findProofById(id: id, proofs: rest)
    },
  }
}

function findLawById(id: String, laws: List<Law>): Option<Law> {
  return match laws {
    [] => None,
    [law, ...rest] => if (law.path + "#" + law.name == id) {
      produce Some(law)
    } else {
      produce findLawById(id: id, laws: rest)
    },
  }
}

function verifyLaws(
  pending: List<Law>,
  allLaws: List<Law>,
  proofs: List<Proof>,
  entryModules: List<LoadedModule>,
  lawModules: List<LoadedModule>,
  proofModules: List<LoadedModule>,
  cache: ProofCache,
  proved: Int,
  feedback: List<ProofFeedback>,
): ProofReport {
  return match pending {
    [] => ProofReport(report: "", proved: proved, feedback: feedback),
    [law, ...rest] => match findProofForLaw(law: law, proofs: proofs) {
      None => {
        let message = "error: missing proof for law `" + law.path + "#" + law.name + "`"
        produce ProofReport(
          report: message,
          proved: proved,
          feedback: list.append(
            item: ProofFailure(
              sourcePath: law.path,
              span: law.span,
              lawPath: law.path,
              lawName: law.name,
              hypotheses: [],
              diagnostic: ProofDiagnostic(code: "E_PROVE", message: message),
              expected: None,
              established: None,
            ),
            onto: feedback,
          ),
        )
      },
      Some(proof) => match verifyLaw(
        law: law,
        proof: proof,
        laws: allLaws,
        proofs: proofs,
        entryModules: entryModules,
        lawModules: lawModules,
        proofModules: proofModules,
        active: [],
        cache: cache,
      ) {
        LawRejected(lawFeedback) => ProofReport(
          report: proofFailureMessageAtEnd(feedback: lawFeedback),
          proved: proved,
          feedback: appendProofFeedback(left: feedback, right: lawFeedback),
        ),
        LawVerified(feedback: lawFeedback, cache: next) => verifyLaws(
          pending: rest,
          allLaws: allLaws,
          proofs: proofs,
          entryModules: entryModules,
          lawModules: lawModules,
          proofModules: proofModules,
          cache: next,
          proved: match proved + 1 { Ok(value) => value, Err(_) => proved },
          feedback: appendProofFeedback(left: feedback, right: lawFeedback),
        ),
      },
    },
  }
}

function proofFailureMessage(feedback: ProofFeedback): String {
  return match feedback {
    ProofFailure(sourcePath: _, span: _, lawPath: _, lawName: _, hypotheses: _, diagnostic: diagnostic, expected: _, established: _) => diagnostic.message,
    ProofGoal(sourcePath: _, span: _, lawPath: _, lawName: _, hypotheses: _, expected: _) => panic("proof rejection carried a discharged goal"),
  }
}

function proofFailureMessageAtEnd(feedback: List<ProofFeedback>): String {
  return match feedback {
    [] => panic("proof rejection is missing its failure record"),
    [item] => proofFailureMessage(feedback: item),
    [_, ...rest] => proofFailureMessageAtEnd(feedback: rest),
  }
}

function appendProofFeedback(left: List<ProofFeedback>, right: List<ProofFeedback>): List<ProofFeedback> {
  return match right {
    [] => left,
    [item, ...rest] => appendProofFeedback(
      left: list.append(item: item, onto: left),
      right: rest,
    ),
  }
}

function verifiedFeedback(id: String, verified: List<VerifiedLaw>): Option<List<ProofFeedback>> {
  return match verified {
    [] => None,
    [law, ...rest] => law.id == id ? Some(law.feedback) : verifiedFeedback(id: id, verified: rest),
  }
}

function verifyLaw(
  law: Law,
  proof: Proof,
  laws: List<Law>,
  proofs: List<Proof>,
  entryModules: List<LoadedModule>,
  lawModules: List<LoadedModule>,
  proofModules: List<LoadedModule>,
  active: List<String>,
  cache: ProofCache,
): LawVerification {
  let id = law.path + "#" + law.name
  if (containsString(values: active, expected: id) == Yes) {
    return rejectLaw(law: law, message: "error: cyclic named-lemma dependency reaches `" + id + "`")
  }
  return match verifiedFeedback(id: id, verified: cache.verified) {
    Some(feedback) => LawVerified(feedback: feedback, cache: cache),
    None => {
      produce match checkLawHeader(law: law, proof: proof, lawModules: lawModules, proofModules: proofModules, entryModules: entryModules, cache: cache) {
        Err(issue) => rejectLaw(law: law, message: "error: law `" + id + "`: " + issue.message),
        Ok(eligible) => {
          let context = contextForParams(params: law.params, descendantOf: None)
          let claimTerms = lawGoal(law: law, context: context, entryModules: entryModules, fuel: 4096)
          produce match claimTerms {
            Err(message) => rejectLaw(law: law, message: "error: law `" + id + "`: " + message.message),
            Ok(goal) => match checkProofStep(
              step: proof.body,
              law: law,
              proof: proof,
              goalLeft: goal.left,
              goalRight: goal.right,
              context: context,
              laws: laws,
              proofs: proofs,
              entryModules: entryModules,
              lawModules: lawModules,
              proofModules: proofModules,
              active: list.prepend(item: id, onto: active),
              cache: eligible,
              fixed: None,
            ) {
              Err(message) => LawRejected(feedback: appendProofFeedback(
                left: message.prior,
                right: [message.failure],
              )),
              Ok(result) => LawVerified(
                feedback: result.feedback,
                cache: ProofCache(
                  verified: list.prepend(item: VerifiedLaw(id: id, feedback: result.feedback), onto: result.cache.verified),
                  eligible: result.cache.eligible,
                ),
              ),
            },
          }
        },
      }
    },
  }
}

function checkLawHeader(
  law: Law,
  proof: Proof,
  lawModules: List<LoadedModule>,
  proofModules: List<LoadedModule>,
  entryModules: List<LoadedModule>,
  cache: ProofCache,
): Result<ProofCache, VerifyError> {
  let claim = lawEquality(law: law, typeModules: lawModules, entryModules: entryModules)
  if (claim != "") {
    return Err(VerifyError(message: claim))
  }
  let params = compareParams(
    lawParams: law.params,
    proofParams: proof.params,
    lawPath: law.path,
    proofPath: proof.path,
    lawModules: lawModules,
    proofModules: proofModules,
  )
  if (params != "") {
    return Err(VerifyError(message: params))
  }
  let paramTypes = safeParamTypes(params: law.params, generics: [], path: law.path, entryModules: lawModules)
  if (paramTypes != "") {
    return Err(VerifyError(message: paramTypes))
  }
  let typeGraphError = paramTypesInEntryGraph(params: law.params, path: law.path, typeModules: lawModules, entryModules: entryModules)
  if (typeGraphError != "") {
    return Err(VerifyError(message: typeGraphError))
  }
  return lawDependencyEligibility(law: law, entryModules: entryModules, backend: proof.backend, cache: cache)
}

function rejectLaw(law: Law, message: String): LawVerification {
  return LawRejected(feedback: [ProofFailure(
      sourcePath: law.path,
      span: law.span,
      lawPath: law.path,
      lawName: law.name,
      hypotheses: feedbackBindings(context: contextForParams(params: law.params, descendantOf: None)),
      diagnostic: ProofDiagnostic(code: "E_PROVE", message: message),
      expected: None,
      established: None,
    )])
}

function lawEquality(law: Law, typeModules: List<LoadedModule>, entryModules: List<LoadedModule>): String {
  return match law.claim {
    EBinary(op: OpEq, left: left, right: right, span: _) => {
      let operandTypes = inferEqualityOperandTypes(
        left: left,
        right: right,
        loaded: law.loaded,
        context: contextForParams(params: law.params, descendantOf: None),
        typeModules: typeModules,
      )
      produce match operandTypes {
        Err(message) => message.message,
        Ok(types) => match sameType(
          left: types.left,
          leftPath: law.path,
          right: types.right,
          rightPath: law.path,
          entryModules: typeModules,
        ) {
          Err(message) => message.message,
          Ok(No) => "equality operands do not have the same resolved type",
          Ok(Yes) => {
            let eligible = typeEligibility(ty: types.left, path: law.path, entryModules: typeModules, seen: [])
            produce if (eligible != "") { produce eligible } else { produce typeGraphError(ty: types.left, path: law.path, typeModules: typeModules, entryModules: entryModules, seen: []) }
          },
        },
      }
    },
    _ => "MVP laws must be a source `==` equality; other Bool propositions are unsupported",
  }
}

function inferEqualityOperandTypes(
  left: Expr,
  right: Expr,
  loaded: LoadedModule,
  context: ProofContext,
  typeModules: List<LoadedModule>,
): Result<OperandTypes, VerifyError> {
  let leftType = exprType(e: left, loaded: loaded, context: context, entryModules: typeModules)
  let rightType = exprType(e: right, loaded: loaded, context: context, entryModules: typeModules)
  return match leftType {
    Err(message) => Err(message),
    Ok(leftTy) => match rightType {
      Err(message) => Err(message),
      Ok(rightTy) => if (isBuiltinNone(e: left) == Yes) {
        produce match rightTy {
          TENamed(name: "Option", args: [inner], linear: Unrestricted) => Ok(OperandTypes(left: TENamed(name: "Option", args: [inner], linear: Unrestricted), right: rightTy)),
          _ => Err(VerifyError(message: "None requires an Option equality peer with a resolved payload type")),
        }
      } else if (isBuiltinNone(e: right) == Yes) {
        produce match leftTy {
          TENamed(name: "Option", args: [inner], linear: Unrestricted) => Ok(OperandTypes(left: leftTy, right: TENamed(name: "Option", args: [inner], linear: Unrestricted))),
          _ => Err(VerifyError(message: "None requires an Option equality peer with a resolved payload type")),
        }
      } else {
        produce Ok(OperandTypes(left: leftTy, right: rightTy))
      },
    },
  }
}

function isBuiltinNone(e: Expr): Pred {
  return match e {
    EVar(name: "None", span: _) => Yes,
    _ => No,
  }
}

function safeParamTypes(params: List<Param>, generics: List<String>, path: String, entryModules: List<LoadedModule>): String {
  return match params {
    [] => "",
    [param, ...rest] => {
      let safe = typeEligibilityWithGenerics(ty: param.ty, generics: generics, path: path, entryModules: entryModules)
      produce if (safe != "") { produce "parameter `" + param.name + "`: " + safe } else { produce safeParamTypes(params: rest, generics: generics, path: path, entryModules: entryModules) }
    },
  }
}

function typeEligibilityWithGenerics(
  ty: TypeExpr,
  generics: List<String>,
  path: String,
  entryModules: List<LoadedModule>,
): String {
  return match ty {
    TENamed(name: name, args: [], linear: Unrestricted) => if (containsString(values: generics, expected: name) == Yes) {
      produce ""
    } else {
      produce typeEligibility(ty: ty, path: path, entryModules: entryModules, seen: [])
    },
    TENamed(name: name, args: [item], linear: Unrestricted) => if (name == "List" || name == "Option") {
      produce typeEligibilityWithGenerics(ty: item, generics: generics, path: path, entryModules: entryModules)
    } else {
      produce typeEligibility(ty: ty, path: path, entryModules: entryModules, seen: [])
    },
    _ => typeEligibility(ty: ty, path: path, entryModules: entryModules, seen: []),
  }
}

function compareParams(
  lawParams: List<Param>,
  proofParams: List<Param>,
  lawPath: String,
  proofPath: String,
  lawModules: List<LoadedModule>,
  proofModules: List<LoadedModule>,
): String {
  return match lawParams {
    [] => match proofParams { [] => "", _ => "proof declares extra parameters" },
    [lawParam, ...lawRest] => match proofParams {
      [] => "proof is missing parameter `" + lawParam.name + "`",
      [proofParam, ...proofRest] => if (lawParam.name != proofParam.name) {
        produce "proof parameter names/order differ at `" + lawParam.name + "`"
      } else {
        produce match sameTypeAcross(
          left: lawParam.ty,
          leftPath: lawPath,
          leftModules: lawModules,
          right: proofParam.ty,
          rightPath: proofPath,
          rightModules: proofModules,
        ) {
          Err(message) => message.message,
          Ok(No) => "proof parameter `" + lawParam.name + "` has a different resolved type",
          Ok(Yes) => compareParams(
            lawParams: lawRest,
            proofParams: proofRest,
            lawPath: lawPath,
            proofPath: proofPath,
            lawModules: lawModules,
            proofModules: proofModules,
          ),
        }
      },
    },
  }
}

function typeKey(ty: TypeExpr, path: String, entryModules: List<LoadedModule>): Result<String, VerifyError> {
  return match ty {
    TENamed(name: "Float", args: _, linear: _) => Err(VerifyError(message: floatEqualityMessage())),
    TENamed(name: name, args: [], linear: Unrestricted) => if (
      name == "Int" || name == "Bool" || name == "String"
    ) {
      produce Ok("primitive:" + name)
    } else {
      produce match resolveTypeRef(name: name, path: path, entryModules: entryModules) {
        Err(message) => Err(message),
        Ok(reference) => match reference.decl {
          DType(name: _, linear: Unrestricted, generics: [], ctors: _, exported: _, span: _) =>
            Ok(reference.path + "#" + reference.name),
          DType(name: _, linear: Linear, generics: _, ctors: _, exported: _, span: _) =>
            Err(VerifyError(message: "linear type `" + name + "` is outside the proof fragment")),
          DType(name: _, linear: _, generics: _, ctors: _, exported: _, span: _) =>
            Err(VerifyError(message: "generic ADT `" + name + "` is outside the proof fragment")),
          DTypeEquation(name: _, linear: _, generics: _, rhs: _, exported: _, span: _) =>
            Err(VerifyError(message: "abstract representation of `" + name + "` is not inspectable")),
          DTypeSubset(name: _, linear: _, generics: _, constructors: _, parent: _, exported: _, span: _) =>
            Err(VerifyError(message: "ADT subset `" + name + "` is outside the proof fragment")),
          _ => Err(VerifyError(message: "type `" + name + "` has no inspectable source ADT")),
        },
      }
    },
    TENamed(name: "Option", args: [item], linear: Unrestricted) => match typeKey(ty: item, path: path, entryModules: entryModules) {
      Err(message) => Err(message),
      Ok(inner) => Ok("builtin:Option<" + inner + ">"),
    },
    TENamed(name: "List", args: [item], linear: Unrestricted) => match typeKey(ty: item, path: path, entryModules: entryModules) {
      Err(message) => Err(message),
      Ok(inner) => Ok("builtin:List<" + inner + ">"),
    },
    TENamed(name: name, args: _, linear: _) => Err(VerifyError(message: "type `" + name + "` has arguments or a linear marker and is outside the proof fragment")),
    TERecord(fields: _) => Err(VerifyError(message: "anonymous record equality is outside the proof fragment")),
    TEVoid => Err(VerifyError(message: "Void is outside the proof fragment")),
    TEFun(params: _, ret: _) => Err(VerifyError(message: "function types are outside the proof fragment")),
    TEHole => Err(VerifyError(message: "unresolved type hole in proof goal")),
  }
}

function sameType(
  left: TypeExpr,
  leftPath: String,
  right: TypeExpr,
  rightPath: String,
  entryModules: List<LoadedModule>,
): Result<Pred, VerifyError> {
  return match typeKey(ty: left, path: leftPath, entryModules: entryModules) {
    Err(message) => Err(message),
    Ok(leftKey) => match typeKey(ty: right, path: rightPath, entryModules: entryModules) {
      Err(message) => Err(message),
      Ok(rightKey) => Ok(if (leftKey == rightKey) { produce Yes } else { produce No }),
    },
  }
}

function sameTypeAcross(
  left: TypeExpr,
  leftPath: String,
  leftModules: List<LoadedModule>,
  right: TypeExpr,
  rightPath: String,
  rightModules: List<LoadedModule>,
): Result<Pred, VerifyError> {
  return match typeKey(ty: left, path: leftPath, entryModules: leftModules) {
    Err(message) => Err(message),
    Ok(leftKey) => match typeKey(ty: right, path: rightPath, entryModules: rightModules) {
      Err(message) => Err(message),
      Ok(rightKey) => Ok(if (leftKey == rightKey) { produce Yes } else { produce No }),
    },
  }
}

function paramTypesInEntryGraph(
  params: List<Param>,
  path: String,
  typeModules: List<LoadedModule>,
  entryModules: List<LoadedModule>,
): String {
  return match params {
    [] => "",
    [param, ...rest] => {
      let issue = typeGraphError(ty: param.ty, path: path, typeModules: typeModules, entryModules: entryModules, seen: [])
      produce if (issue != "") { produce "parameter `" + param.name + "`: " + issue } else { produce paramTypesInEntryGraph(params: rest, path: path, typeModules: typeModules, entryModules: entryModules) }
    },
  }
}

function typeGraphError(
  ty: TypeExpr,
  path: String,
  typeModules: List<LoadedModule>,
  entryModules: List<LoadedModule>,
  seen: List<String>,
): String {
  return match ty {
    TENamed(name: "Int", args: [], linear: Unrestricted) => "",
    TENamed(name: "Bool", args: [], linear: Unrestricted) => "",
    TENamed(name: "String", args: [], linear: Unrestricted) => "",
    TENamed(name: "Float", args: _, linear: _) => "Float equality is not proof-reflecting",
    TENamed(name: "Option", args: [item], linear: Unrestricted) => typeGraphError(ty: item, path: path, typeModules: typeModules, entryModules: entryModules, seen: seen),
    TENamed(name: "List", args: [item], linear: Unrestricted) => typeGraphError(ty: item, path: path, typeModules: typeModules, entryModules: entryModules, seen: seen),
    TENamed(name: name, args: [], linear: Unrestricted) => match resolveTypeRef(name: name, path: path, entryModules: typeModules) {
      Err(message) => message.message,
      Ok(reference) => {
        let key = reference.path + "#" + reference.name
        produce if (findLoaded(path: reference.path, modules: entryModules) == None) {
          produce "type `" + key + "` is not in the selected target graph"
        } else if (containsString(values: seen, expected: key) == Yes) {
          produce ""
        } else {
          produce match reference.decl {
            DType(name: _, linear: Unrestricted, generics: [], ctors: ctors, exported: _, span: _) =>
              typeCtorsInEntryGraph(ctors: ctors, path: reference.path, typeModules: typeModules, entryModules: entryModules, seen: list.prepend(item: key, onto: seen)),
            DType(name: _, linear: Linear, generics: _, ctors: _, exported: _, span: _) => "linear type `" + name + "` is outside the proof fragment",
            DType(name: _, linear: _, generics: _, ctors: _, exported: _, span: _) => "generic ADT `" + name + "` is outside the proof fragment",
            DTypeEquation(name: _, linear: _, generics: _, rhs: _, exported: _, span: _) => "abstract representation of `" + name + "` is not inspectable",
            DTypeSubset(name: _, linear: _, generics: _, constructors: _, parent: _, exported: _, span: _) => "ADT subset `" + name + "` is outside the proof fragment",
            _ => "type `" + name + "` has no inspectable source ADT",
          }
        }
      },
    },
    TENamed(name: name, args: _, linear: _) => "type `" + name + "` has arguments or a linear marker and is outside the proof fragment",
    TERecord(fields: _) => "anonymous record equality is outside the proof fragment",
    TEVoid => "Void is outside the proof fragment",
    TEFun(params: _, ret: _) => "function types are outside the proof fragment",
    TEHole => "unresolved type hole in proof goal",
  }
}

function typeCtorsInEntryGraph(
  ctors: List<Ctor>,
  path: String,
  typeModules: List<LoadedModule>,
  entryModules: List<LoadedModule>,
  seen: List<String>,
): String {
  return match ctors {
    [] => "",
    [ctor, ...rest] => {
      let current = match ctor {
        CtorNullary(name: _) => "",
        CtorPayload(name: _, ty: ty) => typeGraphError(ty: ty, path: path, typeModules: typeModules, entryModules: entryModules, seen: seen),
        CtorShape(name: _, fields: fields) => typeFieldsInEntryGraph(fields: fields, path: path, typeModules: typeModules, entryModules: entryModules, seen: seen),
      }
      produce if (current != "") { produce current } else { produce typeCtorsInEntryGraph(ctors: rest, path: path, typeModules: typeModules, entryModules: entryModules, seen: seen) }
    },
  }
}

function typeFieldsInEntryGraph(
  fields: List<CtorField>,
  path: String,
  typeModules: List<LoadedModule>,
  entryModules: List<LoadedModule>,
  seen: List<String>,
): String {
  return match fields {
    [] => "",
    [field, ...rest] => {
      let issue = typeGraphError(ty: field.ty, path: path, typeModules: typeModules, entryModules: entryModules, seen: seen)
      produce if (issue != "") { produce "field `" + field.name + "`: " + issue } else { produce typeFieldsInEntryGraph(fields: rest, path: path, typeModules: typeModules, entryModules: entryModules, seen: seen) }
    },
  }
}

function typeEligibility(
  ty: TypeExpr,
  path: String,
  entryModules: List<LoadedModule>,
  seen: List<String>,
): String {
  return match ty {
    TENamed(name: "Float", args: _, linear: _) => floatEqualityMessage(),
    TENamed(name: name, args: [], linear: Unrestricted) => if (
      name == "Int" || name == "Bool" || name == "String"
    ) {
      produce ""
    } else {
      produce match resolveTypeRef(name: name, path: path, entryModules: entryModules) {
        Err(message) => message.message,
        Ok(reference) => {
          let key = reference.path + "#" + reference.name
          produce if (containsString(values: seen, expected: key) == Yes) {
            produce ""
          } else {
            produce match reference.decl {
              DType(name: _, linear: Unrestricted, generics: [], ctors: ctors, exported: _, span: _) => match ambientConstructorIn(ctors: ctors) {
                Some(ambient) => ambientConstructorMessage(name: ambient, typeName: reference.name),
                None => typeCtorsEligibility(ctors: ctors, path: reference.path, entryModules: entryModules, seen: list.prepend(item: key, onto: seen)),
              },
              DType(name: _, linear: Linear, generics: _, ctors: _, exported: _, span: _) => "linear ADT `" + name + "` is outside the proof fragment",
              DType(name: _, linear: _, generics: _, ctors: _, exported: _, span: _) => "generic ADT `" + name + "` is outside the proof fragment",
              DTypeEquation(name: _, linear: _, generics: _, rhs: _, exported: _, span: _) => "abstract representation of `" + name + "` is not inspectable",
              DTypeSubset(name: _, linear: _, generics: _, constructors: _, parent: _, exported: _, span: _) => "ADT subset `" + name + "` is outside the proof fragment",
              _ => "type `" + name + "` has no inspectable source ADT",
            }
          }
        },
      }
    },
    TENamed(name: "Option", args: [item], linear: Unrestricted) => typeEligibility(ty: item, path: path, entryModules: entryModules, seen: seen),
    TENamed(name: "List", args: [item], linear: Unrestricted) => typeEligibility(ty: item, path: path, entryModules: entryModules, seen: seen),
    TENamed(name: name, args: _, linear: _) => "type `" + name + "` has arguments or a linear marker and is outside the proof fragment",
    TERecord(fields: _) => "anonymous record equality is outside the proof fragment",
    TEVoid => "Void is outside the proof fragment",
    TEFun(params: _, ret: _) => "function types are outside the proof fragment",
    TEHole => "unresolved type hole in proof goal",
  }
}

function ambientConstructorIn(ctors: List<Ctor>): Option<String> {
  return match ctors {
    [] => None,
    [ctor, ...rest] => if (isAmbientConstructorName(name: ctorName(ctor: ctor)) == Yes) {
      produce Some(ctorName(ctor: ctor))
    } else {
      produce ambientConstructorIn(ctors: rest)
    },
  }
}

function floatEqualityMessage(): String {
  return "type `Float` is not proof-reflecting: IEEE NaN equality is not reflexive"
}

function typeCtorsEligibility(
  ctors: List<Ctor>,
  path: String,
  entryModules: List<LoadedModule>,
  seen: List<String>,
): String {
  return match ctors {
    [] => "",
    [ctor, ...rest] => {
      let current = match ctor {
        CtorNullary(name: _) => "",
        CtorPayload(name: _, ty: ty) => typeEligibility(ty: ty, path: path, entryModules: entryModules, seen: seen),
        CtorShape(name: _, fields: fields) => typeFieldsEligibility(fields: fields, path: path, entryModules: entryModules, seen: seen),
      }
      produce if (current != "") {
        produce "constructor `" + ctorName(ctor: ctor) + "`: " + current
      } else {
        produce typeCtorsEligibility(ctors: rest, path: path, entryModules: entryModules, seen: seen)
      }
    },
  }
}

function typeFieldsEligibility(
  fields: List<CtorField>,
  path: String,
  entryModules: List<LoadedModule>,
  seen: List<String>,
): String {
  return match fields {
    [] => "",
    [field, ...rest] => {
      let current = typeEligibility(ty: field.ty, path: path, entryModules: entryModules, seen: seen)
      produce if (current != "") {
        produce "field `" + field.name + "`: " + current
      } else {
        produce typeFieldsEligibility(fields: rest, path: path, entryModules: entryModules, seen: seen)
      }
    },
  }
}

function ctorName(ctor: Ctor): String {
  return match ctor {
    CtorNullary(name: name) => name,
    CtorPayload(name: name, ty: _) => name,
    CtorShape(name: name, fields: _) => name,
  }
}

/// A module-qualified name resolves only in its declaring module; `path` is
/// consulted solely for bare names written in that module's own scope.
function resolveTypeRef(name: String, path: String, entryModules: List<LoadedModule>): Result<TypeRef, VerifyError> {
  return match qualifiedTypeParts(name: name) {
    Some(qualified) => match findLoaded(path: qualified.path, modules: entryModules) {
      None => Err(VerifyError(message: "type `" + name + "` is declared outside the selected graph")),
      Some(loaded) => match localTypeDecl(name: qualified.name, loaded: loaded) {
        Some(decl) => Ok(TypeRef(path: qualified.path, loaded: loaded, name: qualified.name, decl: decl)),
        None => Err(VerifyError(message: "type `" + qualified.name + "` is not an inspectable source ADT in `" + qualified.path + "`")),
      },
    },
    None => match findLoaded(path: path, modules: entryModules) {
      None => Err(VerifyError(message: "source module `" + path + "` is outside the selected target graph")),
      Some(loaded) => match localTypeDecl(name: name, loaded: loaded) {
        Some(decl) => Ok(TypeRef(path: path, loaded: loaded, name: name, decl: decl)),
        None => resolveImportedTypeRef(name: name, loaded: loaded, entryModules: entryModules),
      },
    },
  }
}

/// Named types carry their declaring module: as soon as a type is read from
/// a declaration it is rewritten to `<canonical module path>#<Name>`, so no
/// later comparison or lookup can reinterpret a bare name in another module's
/// scope. Reserved prelude types and the declaration's generics stay bare.
type QualifiedTypeName = QualifiedTypeName(path: String, name: String)

function qualifiedTypeName(path: String, name: String): String {
  return path + "#" + name
}

function qualifiedTypeParts(name: String): Option<QualifiedTypeName> {
  return if (util.contains(s: name, needle: "#") == No) {
    produce None
  } else {
    let hash = lastHashIndex(text: name, i: 0, found: -1)
    produce if (hash < 0) {
      produce None
    } else {
      produce Some(QualifiedTypeName(
        path: string.slice(of: name, from: 0, to: hash),
        name: string.slice(of: name, from: match hash + 1 { Ok(v) => v, Err(_) => hash }, to: string.length(of: name)),
      ))
    }
  }
}

function lastHashIndex(text: String, i: Int, found: Int): Int {
  return if (i >= string.length(of: text)) {
    produce found
  } else {
    produce lastHashIndex(
      text: text,
      i: match i + 1 { Ok(v) => v, Err(_) => i },
      found: if (util.charAt(s: text, i: i) == "#") { produce i } else { produce found },
    )
  }
}

function displayTypeName(name: String): String {
  return match qualifiedTypeParts(name: name) {
    Some(qualified) => qualified.name,
    None => name,
  }
}

/// Mirrors the checker's reserved prelude names: no source declaration can
/// introduce them, so they are global and never need module provenance.
function isReservedProofTypeName(name: String): Pred {
  return if (name == "Int" || name == "UInt" || name == "Float" || name == "Bool"
    || name == "String" || name == "List" || name == "Option" || name == "Result"
    || name == "AsyncResult" || name == "Never" || name == "Void" || name == "Unit"
    || name == "U8" || name == "U16" || name == "U32" || name == "I8"
    || name == "I16" || name == "I32") {
    produce Yes
  } else {
    produce No
  }
}

function qualifyType(ty: TypeExpr, path: String, modules: List<LoadedModule>, generics: List<String>): TypeExpr {
  return match ty {
    TENamed(name: name, args: args, linear: linear) => {
      let isGeneric = match args {
        [] => containsString(values: generics, expected: name) == Yes,
        _ => false,
      }
      produce if (isGeneric) {
        produce ty
      } else {
        let qualifiedArgs = qualifyTypes(types: args, path: path, modules: modules, generics: generics)
        produce if (qualifiedTypeParts(name: name) != None || isReservedProofTypeName(name: name) == Yes) {
          produce TENamed(name: name, args: qualifiedArgs, linear: linear)
        } else {
          produce match resolveTypeRef(name: name, path: path, entryModules: modules) {
            Ok(reference) => TENamed(name: qualifiedTypeName(path: reference.path, name: reference.name), args: qualifiedArgs, linear: linear),
            // Unresolvable in its own scope: pin it there so no other module's
            // same-named declaration can ever satisfy it.
            Err(_) => TENamed(name: qualifiedTypeName(path: path, name: name), args: qualifiedArgs, linear: linear),
          }
        }
      }
    },
    TERecord(fields: fields) => TERecord(fields: list.map(over: fields, transform: (field: NamedValue<TypeExpr>) => NamedValue(
      name: field.name,
      value: qualifyType(ty: field.value, path: path, modules: modules, generics: generics),
    ))),
    TEFun(params: params, ret: ret) => TEFun(
      params: list.map(over: params, transform: (param: LabeledValue<TypeExpr>) => LabeledValue(
        label: param.label,
        value: qualifyType(ty: param.value, path: path, modules: modules, generics: generics),
      )),
      ret: qualifyType(ty: ret, path: path, modules: modules, generics: generics),
    ),
    _ => ty,
  }
}

function qualifyTypes(types: List<TypeExpr>, path: String, modules: List<LoadedModule>, generics: List<String>): List<TypeExpr> {
  return match types {
    [] => [],
    [ty, ...rest] => list.prepend(
      item: qualifyType(ty: ty, path: path, modules: modules, generics: generics),
      onto: qualifyTypes(types: rest, path: path, modules: modules, generics: generics),
    ),
  }
}

function qualifyParams(params: List<Param>, path: String, modules: List<LoadedModule>, generics: List<String>): List<Param> {
  return match params {
    [] => [],
    [param, ...rest] => list.prepend(
      item: Param(name: param.name, ty: qualifyType(ty: param.ty, path: path, modules: modules, generics: generics), span: param.span),
      onto: qualifyParams(params: rest, path: path, modules: modules, generics: generics),
    ),
  }
}

function qualifyCtor(ctor: Ctor, path: String, modules: List<LoadedModule>): Ctor {
  return match ctor {
    CtorNullary(name: _) => ctor,
    CtorPayload(name: name, ty: ty) => CtorPayload(name: name, ty: qualifyType(ty: ty, path: path, modules: modules, generics: [])),
    CtorShape(name: name, fields: fields) => CtorShape(name: name, fields: list.map(over: fields, transform: (field: CtorField) => CtorField(
      name: field.name,
      ty: qualifyType(ty: field.ty, path: path, modules: modules, generics: []),
      isPrivate: field.isPrivate,
    ))),
  }
}

function qualifyConstructorRef(reference: ConstructorRef, modules: List<LoadedModule>): ConstructorRef {
  return if (reference.path == builtinPath()) {
    produce reference
  } else {
    produce ConstructorRef(
      path: reference.path,
      typeName: reference.typeName,
      name: reference.name,
      decl: qualifyCtor(ctor: reference.decl, path: reference.path, modules: modules),
    )
  }
}

function qualifyFunctionRef(reference: FunctionRef, modules: List<LoadedModule>): FunctionRef {
  return match reference.decl {
    DFunction(name: name, generics: generics, params: params, ret: ret, body: body, exported: exported, isAsync: isAsync, span: span) => FunctionRef(
      path: reference.path,
      loaded: reference.loaded,
      name: reference.name,
      decl: DFunction(
        name: name,
        generics: generics,
        params: qualifyParams(params: params, path: reference.path, modules: modules, generics: generics),
        ret: qualifyType(ty: ret, path: reference.path, modules: modules, generics: generics),
        body: body,
        exported: exported,
        isAsync: isAsync,
        span: span,
      ),
    ),
    _ => reference,
  }
}

function builtinPath(): String {
  return "__uno_builtin"
}

/// The proof type of a value built by `reference`'s constructor.
function constructedType(reference: ConstructorRef): TypeExpr {
  return if (reference.path == builtinPath()) {
    produce TENamed(name: reference.typeName, args: [TEHole], linear: Unrestricted)
  } else {
    produce TENamed(name: qualifiedTypeName(path: reference.path, name: reference.typeName), args: [], linear: Unrestricted)
  }
}

function localTypeDecl(name: String, loaded: LoadedModule): Option<Decl> {
  return match loaded.module.decls {
    [] => None,
    [decl, ...rest] => match decl {
      DType(name: found, linear: _, generics: _, ctors: _, exported: _, span: _) => if (found == name) { produce Some(decl) } else { produce localTypeDeclGo(name: name, rest: rest) },
      DTypeEquation(name: found, linear: _, generics: _, rhs: _, exported: _, span: _) => if (found == name) { produce Some(decl) } else { produce localTypeDeclGo(name: name, rest: rest) },
      DTypeSubset(name: found, linear: _, generics: _, constructors: _, parent: _, exported: _, span: _) => if (found == name) { produce Some(decl) } else { produce localTypeDeclGo(name: name, rest: rest) },
      _ => localTypeDeclGo(name: name, rest: rest),
    },
  }
}

function localTypeDeclGo(name: String, rest: List<Decl>): Option<Decl> {
  return match rest {
    [] => None,
    [decl, ...tail] => match decl {
      DType(name: found, linear: _, generics: _, ctors: _, exported: _, span: _) => if (found == name) { produce Some(decl) } else { produce localTypeDeclGo(name: name, rest: tail) },
      DTypeEquation(name: found, linear: _, generics: _, rhs: _, exported: _, span: _) => if (found == name) { produce Some(decl) } else { produce localTypeDeclGo(name: name, rest: tail) },
      DTypeSubset(name: found, linear: _, generics: _, constructors: _, parent: _, exported: _, span: _) => if (found == name) { produce Some(decl) } else { produce localTypeDeclGo(name: name, rest: tail) },
      _ => localTypeDeclGo(name: name, rest: tail),
    },
  }
}

function resolveImportedTypeRef(name: String, loaded: LoadedModule, entryModules: List<LoadedModule>): Result<TypeRef, VerifyError> {
  return resolveImportedTypeGo(name: name, path: loaded.path, imports: loaded.module.imports, entryModules: entryModules, found: None)
}

function resolveImportedTypeGo(
  name: String,
  path: String,
  imports: List<Import>,
  entryModules: List<LoadedModule>,
  found: Option<TypeRef>,
): Result<TypeRef, VerifyError> {
  return match imports {
    [] => match found {
      Some(reference) => Ok(reference),
      None => Err(VerifyError(message: "type `" + name + "` is not an inspectable source ADT")),
    },
    [imp, ...rest] => {
      let matches = match imp {
        ImpNamed(path: _, items: items, span: _) => namedTypeImported(name: name, items: items),
        _ => No,
      }
      produce if (matches == Yes) {
        let targetPath = importSourcePath(imp: imp, fromPath: path)
        match found {
          Some(_) => Err(VerifyError(message: "ambiguous named type import `" + name + "`")),
          None => match findLoaded(path: targetPath, modules: entryModules) {
            None => Err(VerifyError(message: "type `" + name + "` is declared outside the selected target graph")),
            Some(target) => match localTypeDecl(name: name, loaded: target) {
              None => Err(VerifyError(message: "imported type `" + name + "` has no source declaration")),
              Some(decl) => resolveImportedTypeGo(name: name, path: path, imports: rest, entryModules: entryModules, found: Some(TypeRef(path: targetPath, loaded: target, name: name, decl: decl))),
            },
          },
        }
      } else {
        produce resolveImportedTypeGo(name: name, path: path, imports: rest, entryModules: entryModules, found: found)
      }
    },
  }
}

function namedTypeImported(name: String, items: List<ImportItem>): Pred {
  return match items {
    [] => No,
    [item, ...rest] => if (item.isType == Yes && item.name == name) { produce Yes } else { produce namedTypeImported(name: name, items: rest) },
  }
}

function constructorsOfType(
  ty: TypeExpr,
  path: String,
  entryModules: List<LoadedModule>,
): Result<List<ConstructorRef>, VerifyError> {
  return match ty {
    TENamed(name: "Option", args: [item], linear: Unrestricted) => Ok([
      builtinOptionConstructor(name: "None", item: item),
      builtinOptionConstructor(name: "Some", item: item),
    ]),
    TENamed(name: "List", args: [item], linear: Unrestricted) => Ok([
      ConstructorRef(path: "__uno_builtin", typeName: "List", name: "Nil", decl: CtorNullary(name: "Nil")),
      ConstructorRef(
        path: "__uno_builtin",
        typeName: "List",
        name: "Cons",
        decl: CtorShape(name: "Cons", fields: [
          CtorField(name: "head", ty: item, isPrivate: No),
          CtorField(name: "tail", ty: TENamed(name: "List", args: [item], linear: Unrestricted), isPrivate: No),
        ]),
      ),
    ]),
    TENamed(name: name, args: [], linear: Unrestricted) => match resolveTypeRef(name: name, path: path, entryModules: entryModules) {
      Err(message) => Err(message),
      Ok(reference) => match reference.decl {
        DType(name: _, linear: Unrestricted, generics: [], ctors: ctors, exported: _, span: _) => match ambientConstructorIn(ctors: ctors) {
          Some(ambient) => Err(VerifyError(message: ambientConstructorMessage(name: ambient, typeName: reference.name))),
          None => Ok(list.map(
            over: constructorRefs(path: reference.path, typeName: reference.name, ctors: ctors),
            transform: (ctor: ConstructorRef) => qualifyConstructorRef(reference: ctor, modules: entryModules),
          )),
        },
        _ => Err(VerifyError(message: "type `" + name + "` is not a closed non-generic ADT")),
      },
    },
    _ => Err(VerifyError(message: "proof match scrutinee must have a closed non-generic ADT type")),
  }
}

function constructorRefs(path: String, typeName: String, ctors: List<Ctor>): List<ConstructorRef> {
  return match ctors {
    [] => [],
    [ctor, ...rest] => list.prepend(
      item: ConstructorRef(path: path, typeName: typeName, name: ctorName(ctor: ctor), decl: ctor),
      onto: constructorRefs(path: path, typeName: typeName, ctors: rest),
    ),
  }
}

function constructorSignature(ctor: Ctor): NamedValue<List<LabeledValue<TypeExpr>>> {
  return match ctor {
    CtorNullary(name: name) => NamedValue(name: name, value: []),
    CtorPayload(name: name, ty: ty) => NamedValue(name: name, value: [LabeledValue(label: None, value: ty)]),
    CtorShape(name: name, fields: fields) => NamedValue(name: name, value: list.map(over: fields, transform: (field: CtorField) => LabeledValue(label: Some(field.name), value: field.ty))),
  }
}

function constructorFields(ctor: Ctor): List<TypeExpr> {
  return list.map(over: constructorSignature(ctor: ctor).value, transform: (field: LabeledValue<TypeExpr>) => field.value)
}

/// Mirrors `src/check.uno`: a bare `None` is always the prelude `Option`
/// constructor, while a `Some(...)` call is a local or named-imported user
/// constructor when one is in scope and the prelude `Option.Some` otherwise.
/// Patterns use `resolvePatternConstructor`. Local constructors count only
/// when their module belongs to the graph being resolved against.
function resolveConstructor(name: String, loaded: LoadedModule, entryModules: List<LoadedModule>): Result<ConstructorRef, VerifyError> {
  return if (name == "None") {
    produce Ok(builtinOptionConstructor(name: "None", item: TEHole))
  } else {
    produce match localConstructor(name: name, loaded: loaded) {
      Some(reference) => if (findLoaded(path: loaded.path, modules: entryModules) == None) {
        produce Err(VerifyError(message: "constructor `" + name + "` is declared in `" + loaded.path + "`, outside the selected target graph"))
      } else {
        produce sourceConstructor(reference: reference, modules: entryModules)
      },
      None => if (name == "Some" && constructorNamedInImports(name: name, imports: loaded.module.imports) == No) {
        produce Ok(builtinOptionConstructor(name: "Some", item: TEHole))
      } else {
        produce match resolveImportedConstructor(name: name, loaded: loaded, entryModules: entryModules) {
          Err(message) => Err(message),
          Ok(reference) => sourceConstructor(reference: reference, modules: entryModules),
        }
      },
    }
  }
}

/// Both backends lower these names to the prelude `Option`/`Result`/
/// `ArithError` constructors whatever the source declares, so a user ADT
/// constructor with one of them has no faithful runtime meaning.
function isAmbientConstructorName(name: String): Pred {
  return if (name == "Some" || name == "None" || name == "Ok" || name == "Err"
    || name == "Overflow" || name == "DivisionByZero") {
    produce Yes
  } else {
    produce No
  }
}

function ambientConstructorMessage(name: String, typeName: String): String {
  return "constructor `" + name + "` of `" + displayTypeName(name: typeName)
    + "` shadows a prelude constructor; both backends compile it as the prelude `" + name
    + "`, so user constructors named Some, None, Ok, Err, Overflow, or DivisionByZero are outside the proof fragment"
}

function sourceConstructor(reference: ConstructorRef, modules: List<LoadedModule>): Result<ConstructorRef, VerifyError> {
  return if (isAmbientConstructorName(name: reference.name) == Yes) {
    produce Err(VerifyError(message: ambientConstructorMessage(name: reference.name, typeName: reference.typeName)))
  } else {
    produce Ok(qualifyConstructorRef(reference: reference, modules: modules))
  }
}

/// `src/check.uno` checks `None`/`Some` patterns only against `Option`
/// scrutinees, so in a pattern they always name the prelude constructors.
function resolvePatternConstructor(name: String, loaded: LoadedModule, entryModules: List<LoadedModule>): Result<ConstructorRef, VerifyError> {
  return if (name == "None" || name == "Some") {
    produce Ok(builtinOptionConstructor(name: name, item: TEHole))
  } else {
    produce resolveConstructor(name: name, loaded: loaded, entryModules: entryModules)
  }
}

function builtinOptionConstructor(name: String, item: TypeExpr): ConstructorRef {
  return if (name == "None") {
    produce ConstructorRef(path: builtinPath(), typeName: "Option", name: "None", decl: CtorNullary(name: "None"))
  } else {
    produce ConstructorRef(path: builtinPath(), typeName: "Option", name: "Some", decl: CtorPayload(name: "Some", ty: item))
  }
}

function constructorNamedInImports(name: String, imports: List<Import>): Pred {
  return match imports {
    [] => No,
    [imp, ...rest] => match imp {
      ImpNamed(path: _, items: items, span: _) => if (namedConstructorImported(name: name, items: items) == Yes) {
        produce Yes
      } else {
        produce constructorNamedInImports(name: name, imports: rest)
      },
      _ => constructorNamedInImports(name: name, imports: rest),
    },
  }
}

function isBuiltinOptionConstructor(reference: ConstructorRef, name: String): Pred {
  return if (reference.path == builtinPath() && reference.typeName == "Option" && reference.name == name) {
    produce Yes
  } else {
    produce No
  }
}

function localConstructor(name: String, loaded: LoadedModule): Option<ConstructorRef> {
  return localConstructorDecls(name: name, path: loaded.path, decls: loaded.module.decls)
}

function localConstructorDecls(name: String, path: String, decls: List<Decl>): Option<ConstructorRef> {
  return match decls {
    [] => None,
    [decl, ...rest] => match decl {
      DType(name: typeName, linear: _, generics: _, ctors: ctors, exported: _, span: _) => match findCtor(name: name, ctors: ctors) {
        Some(ctor) => Some(ConstructorRef(path: path, typeName: typeName, name: name, decl: ctor)),
        None => localConstructorDecls(name: name, path: path, decls: rest),
      },
      _ => localConstructorDecls(name: name, path: path, decls: rest),
    },
  }
}

function findCtor(name: String, ctors: List<Ctor>): Option<Ctor> {
  return match ctors {
    [] => None,
    [ctor, ...rest] => if (ctorName(ctor: ctor) == name) {
      produce Some(ctor)
    } else {
      produce findCtor(name: name, ctors: rest)
    },
  }
}

function resolveImportedConstructor(
  name: String,
  loaded: LoadedModule,
  entryModules: List<LoadedModule>,
): Result<ConstructorRef, VerifyError> {
  return resolveImportedConstructorGo(
    name: name,
    fromPath: loaded.path,
    imports: loaded.module.imports,
    entryModules: entryModules,
    found: None,
  )
}

function resolveImportedConstructorGo(
  name: String,
  fromPath: String,
  imports: List<Import>,
  entryModules: List<LoadedModule>,
  found: Option<ConstructorRef>,
): Result<ConstructorRef, VerifyError> {
  return match imports {
    [] => match found {
      Some(reference) => Ok(reference),
      None => Err(VerifyError(message: "constructor `" + name + "` is not imported from a source ADT")),
    },
    [imp, ...rest] => {
      let included = match imp {
        ImpNamed(path: _, items: items, span: _) => namedConstructorImported(name: name, items: items),
        _ => No,
      }
      produce if (included == Yes) {
        let targetPath = importSourcePath(imp: imp, fromPath: fromPath)
        match found {
          Some(_) => Err(VerifyError(message: "ambiguous imported constructor `" + name + "`")),
          None => match findLoaded(path: targetPath, modules: entryModules) {
            None => Err(VerifyError(message: "constructor `" + name + "` is outside the selected target graph")),
            Some(target) => match exportedConstructor(name: name, loaded: target) {
              None => Err(VerifyError(message: "imported constructor `" + name + "` has no exported source declaration")),
              Some(reference) => resolveImportedConstructorGo(
                name: name,
                fromPath: fromPath,
                imports: rest,
                entryModules: entryModules,
                found: Some(reference),
              ),
            },
          },
        }
      } else {
        produce resolveImportedConstructorGo(name: name, fromPath: fromPath, imports: rest, entryModules: entryModules, found: found)
      }
    },
  }
}

function namedConstructorImported(name: String, items: List<ImportItem>): Pred {
  return match items {
    [] => No,
    [item, ...rest] => if (item.isType == No && item.name == name) { produce Yes } else { produce namedConstructorImported(name: name, items: rest) },
  }
}

function exportedConstructor(name: String, loaded: LoadedModule): Option<ConstructorRef> {
  return exportedConstructorDecls(name: name, path: loaded.path, decls: loaded.module.decls)
}

function exportedConstructorDecls(name: String, path: String, decls: List<Decl>): Option<ConstructorRef> {
  return match decls {
    [] => None,
    [decl, ...rest] => match decl {
      DType(name: typeName, linear: _, generics: _, ctors: ctors, exported: Exported, span: _) => match findCtor(name: name, ctors: ctors) {
        Some(ctor) => Some(ConstructorRef(path: path, typeName: typeName, name: name, decl: ctor)),
        None => exportedConstructorDecls(name: name, path: path, decls: rest),
      },
      _ => exportedConstructorDecls(name: name, path: path, decls: rest),
    },
  }
}

function contextForParams(params: List<Param>, descendantOf: Option<String>): ProofContext {
  return ProofContext(bindings: contextParamBindings(params: params, descendantOf: descendantOf))
}

function contextParamBindings(params: List<Param>, descendantOf: Option<String>): List<Binding> {
  return match params {
    [] => [],
    [param, ...rest] => list.prepend(
      item: Binding(name: param.name, term: TermVar(name: param.name), ty: param.ty, descendantOf: descendantOf),
      onto: contextParamBindings(params: rest, descendantOf: descendantOf),
    ),
  }
}

function lookupBinding(name: String, context: ProofContext): Option<Binding> {
  return lookupBindingGo(name: name, bindings: context.bindings)
}

function lookupBindingGo(name: String, bindings: List<Binding>): Option<Binding> {
  return match bindings {
    [] => None,
    [binding, ...rest] => if (binding.name == name) { produce Some(binding) } else { produce lookupBindingGo(name: name, bindings: rest) },
  }
}

function bindValue(context: ProofContext, name: String, term: Term, ty: TypeExpr, descendantOf: Option<String>): ProofContext {
  return ProofContext(bindings: list.prepend(item: Binding(name: name, term: term, ty: ty, descendantOf: descendantOf), onto: context.bindings))
}

function feedbackBindings(context: ProofContext): List<ProofBindingFeedback> {
  return feedbackBindingsGo(bindings: context.bindings, acc: [])
}

function feedbackBindingsGo(
  bindings: List<Binding>,
  acc: List<ProofBindingFeedback>,
): List<ProofBindingFeedback> {
  return match bindings {
    [] => acc,
    [binding, ...rest] => feedbackBindingsGo(
      bindings: rest,
      acc: list.append(
        item: ProofBindingFeedback(
          name: binding.name,
          typeText: feedbackTypeText(ty: binding.ty),
          termText: feedbackTermText(term: binding.term),
          descendantOf: binding.descendantOf,
        ),
        onto: acc,
      ),
    ),
  }
}

function feedbackTypeText(ty: TypeExpr): String {
  return match ty {
    TENamed(name: name, args: args, linear: linear) => {
      let sigil = if (linear == Linear) { produce "=" } else { produce "" }
      let arguments = feedbackTypeList(args: args, acc: "", first: Yes)
      produce sigil + displayTypeName(name: name) + if (arguments == "") { produce "" } else { produce "<" + arguments + ">" }
    },
    TERecord(fields: fields) => "{ " + feedbackRecordTypes(fields: fields, acc: "") + " }",
    TEVoid => "Void",
    TEFun(params: params, ret: ret) => "(" + feedbackTypeList(args: ast.functionTypeParameterTypes(params: params), acc: "", first: Yes) + ") => " + feedbackTypeText(ty: ret),
    TEHole => "?",
  }
}

function feedbackTypeList(args: List<TypeExpr>, acc: String, first: Pred): String {
  return match args {
    [] => acc,
    [arg, ...rest] => feedbackTypeList(
      args: rest,
      acc: if (first == Yes) {
        produce feedbackTypeText(ty: arg)
      } else {
        produce acc + ", " + feedbackTypeText(ty: arg)
      },
      first: No,
    ),
  }
}

function feedbackRecordTypes(fields: List<NamedValue<TypeExpr>>, acc: String): String {
  return match fields {
    [] => acc,
    [field, ...rest] => {
      let piece = field.name + ": " + feedbackTypeText(ty: field.value)
      produce feedbackRecordTypes(fields: rest, acc: if (acc == "") { produce piece } else { produce acc + ", " + piece })
    },
  }
}

function feedbackTermText(term: Term): String {
  return match term {
    TermVar(name: name) => name,
    TermInt(value: value) => util.intToString(n: value),
    TermBool(value: value) => if (value == LitTrue) { produce "true" } else { produce "false" },
    TermString(value: value) => "\"" + util.escapeLiteral(s: value) + "\"",
    TermListNil => "[]",
    TermListCons(head: head, tail: tail) => "[" + feedbackTermText(term: head) + ", ..." + feedbackTermText(term: tail) + "]",
    TermListSnoc(item: item, base: base) => "append(" + feedbackTermText(term: item) + ", " + feedbackTermText(term: base) + ")",
    TermConstructor(path: path, typeName: typeName, name: name, fields: fields) => {
      let owner = if (path == "__uno_builtin") { produce "" } else { produce path + "#" + typeName + "." }
      let args = feedbackTermList(terms: fields, acc: "", first: Yes)
      produce owner + name + if (args == "") { produce "" } else { produce "(" + args + ")" }
    },
    TermField(base: base, name: name) => feedbackTermText(term: base) + "." + name,
    TermCall(path: path, name: name, args: args) =>
      path + "#" + name + "(" + feedbackTermList(terms: args, acc: "", first: Yes) + ")",
  }
}

function feedbackTermList(terms: List<Term>, acc: String, first: Pred): String {
  return match terms {
    [] => acc,
    [term, ...rest] => feedbackTermList(
      terms: rest,
      acc: if (first == Yes) {
        produce feedbackTermText(term: term)
      } else {
        produce acc + ", " + feedbackTermText(term: term)
      },
      first: No,
    ),
  }
}

function feedbackEquality(left: Term, right: Term): ProofEqualityFeedback {
  return ProofEqualityFeedback(
    left: feedbackTermText(term: left),
    right: feedbackTermText(term: right),
  )
}

function proofGoalFeedback(
  law: Law,
  proof: Proof,
  span: Span,
  context: ProofContext,
  expectedLeft: Term,
  expectedRight: Term,
): ProofFeedback {
  return ProofGoal(
    sourcePath: proof.path,
    span: span,
    lawPath: law.path,
    lawName: law.name,
    hypotheses: feedbackBindings(context: context),
    expected: feedbackEquality(left: expectedLeft, right: expectedRight),
  )
}

function proofStepFailure(
  law: Law,
  proof: Proof,
  span: Span,
  context: ProofContext,
  message: String,
  expected: Option<ProofEqualityFeedback>,
  established: Option<ProofEqualityFeedback>,
): ProofStepFailure {
  let rendered = stepError(proof: proof, spanStart: span.start, message: message)
  return structuredProofFailure(
    law: law,
    proof: proof,
    span: span,
    context: context,
    renderedMessage: rendered.message,
    expected: expected,
    established: established,
  )
}

function structuredProofFailure(
  law: Law,
  proof: Proof,
  span: Span,
  context: ProofContext,
  renderedMessage: String,
  expected: Option<ProofEqualityFeedback>,
  established: Option<ProofEqualityFeedback>,
): ProofStepFailure {
  return ProofStepFailure(prior: [], failure: ProofFailure(
      sourcePath: proof.path,
      span: span,
      lawPath: law.path,
      lawName: law.name,
      hypotheses: feedbackBindings(context: context),
      diagnostic: ProofDiagnostic(code: "E_PROOF", message: renderedMessage),
      expected: expected,
      established: established,
    ))
}

function prependStepFailureFeedback(
  prefix: List<ProofFeedback>,
  failure: ProofStepFailure,
): ProofStepFailure {
  return ProofStepFailure(
    prior: appendProofFeedback(left: prefix, right: failure.prior),
    failure: failure.failure,
  )
}

function termEqual(left: Term, right: Term): Pred {
  return match left {
    TermVar(name: leftName) => match right { TermVar(name: rightName) => if (leftName == rightName) { produce Yes } else { produce No }, _ => No },
    TermInt(value: leftValue) => match right { TermInt(value: rightValue) => if (leftValue == rightValue) { produce Yes } else { produce No }, _ => No },
    TermBool(value: leftValue) => match right { TermBool(value: rightValue) => if (leftValue == rightValue) { produce Yes } else { produce No }, _ => No },
    TermString(value: leftValue) => match right { TermString(value: rightValue) => if (leftValue == rightValue) { produce Yes } else { produce No }, _ => No },
    TermListNil => match right { TermListNil => Yes, _ => No },
    TermListCons(head: leftHead, tail: leftTail) => match right {
      TermListCons(head: rightHead, tail: rightTail) => if (
        termEqual(left: leftHead, right: rightHead) == Yes
          && termEqual(left: leftTail, right: rightTail) == Yes
      ) { produce Yes } else { produce No },
      _ => No,
    },
    TermListSnoc(item: leftItem, base: leftBase) => match right {
      TermListSnoc(item: rightItem, base: rightBase) => if (
        termEqual(left: leftItem, right: rightItem) == Yes
          && termEqual(left: leftBase, right: rightBase) == Yes
      ) { produce Yes } else { produce No },
      _ => No,
    },
    TermConstructor(path: leftPath, typeName: leftType, name: leftName, fields: leftFields) => match right {
      TermConstructor(path: rightPath, typeName: rightType, name: rightName, fields: rightFields) => if (
        leftPath == rightPath && leftType == rightType && leftName == rightName
      ) { produce termListsEqual(left: leftFields, right: rightFields) } else { produce No },
      _ => No,
    },
    TermField(base: leftBase, name: leftName) => match right {
      TermField(base: rightBase, name: rightName) => if (leftName == rightName) { produce termEqual(left: leftBase, right: rightBase) } else { produce No },
      _ => No,
    },
    TermCall(path: leftPath, name: leftName, args: leftArgs) => match right {
      TermCall(path: rightPath, name: rightName, args: rightArgs) => if (
        leftPath == rightPath && leftName == rightName
      ) { produce termListsEqual(left: leftArgs, right: rightArgs) } else { produce No },
      _ => No,
    },
  }
}

function termListsEqual(left: List<Term>, right: List<Term>): Pred {
  return match left {
    [] => match right { [] => Yes, _ => No },
    [first, ...rest] => match right {
      [other, ...tail] => if (termEqual(left: first, right: other) == Yes) { produce termListsEqual(left: rest, right: tail) } else { produce No },
      _ => No,
    },
  }
}

function equalitiesEqual(actual: DerivedEquality, left: Term, right: Term): Pred {
  return if (termEqual(left: actual.left, right: left) == Yes && termEqual(left: actual.right, right: right) == Yes) { produce Yes } else { produce No }
}

function exprType(e: Expr, loaded: LoadedModule, context: ProofContext, entryModules: List<LoadedModule>): Result<TypeExpr, VerifyError> {
  return match e {
    EInt(value: _, span: _) => Ok(TENamed(name: "Int", args: [], linear: Unrestricted)),
    EBool(value: _, span: _) => Ok(TENamed(name: "Bool", args: [], linear: Unrestricted)),
    EStr(value: _, span: _) => Ok(TENamed(name: "String", args: [], linear: Unrestricted)),
    EFloat(value: _, span: _) => Err(VerifyError(message: "Float operands are outside the proof fragment")),
    EVar(name: name, span: _) => match lookupBinding(name: name, context: context) {
      Some(binding) => Ok(binding.ty),
      None => match resolveConstructor(name: name, loaded: loaded, entryModules: entryModules) {
        Err(message) => Err(message),
        Ok(reference) => Ok(constructedType(reference: reference)),
      },
    },
    EList(items: items, span: _) => match exprTypeList(items: items, loaded: loaded, context: context, entryModules: entryModules) {
      Err(message) => Err(message),
      Ok(item) => Ok(TENamed(name: "List", args: [item], linear: Unrestricted)),
    },
    ECall(callee: callee, args: args, span: _) => match resolveFunction(callee: callee, loaded: loaded, entryModules: entryModules) {
      Ok(reference) => match reference.decl {
        DFunction(name: _, generics: generics, params: params, ret: ret, body: _, exported: _, isAsync: No, span: _) => match callArguments(params: params, args: args,) {
          Err(message) => Err(message),
          // Every argument is checked against its (module-qualified) source
          // parameter type, generic or not.
          Ok(arguments) => match inferCallSubstitution(
            generics: generics,
            params: params,
            arguments: arguments,
            loaded: loaded,
            context: context,
            entryModules: entryModules,
          ) {
            Err(message) => Err(message),
            Ok(substitution) => Ok(substituteType(ty: ret, substitution: substitution)),
          },
        },
        DFunction(name: name, generics: _, params: _, ret: _, body: _, exported: _, isAsync: Yes, span: _) => Err(VerifyError(message: "async function `" + name + "` is not proof eligible")),
        _ => Err(VerifyError(message: "resolved call is not an ordinary source function")),
      },
      Err(_) => match resolveConstructorCall(callee: callee, loaded: loaded, entryModules: entryModules) {
        Err(message) => Err(message),
        Ok(reference) => match constructorCallArguments(ctor: reference.decl, args: args,) {
          Err(message) => Err(message),
          Ok(arguments) => if (isBuiltinOptionConstructor(reference: reference, name: "Some") == Yes) {
            produce match arguments {
              [value] => match exprType(e: value, loaded: loaded, context: context, entryModules: entryModules) {
                Err(message) => Err(message),
                Ok(item) => Ok(TENamed(name: "Option", args: [item], linear: Unrestricted)),
              },
              _ => Err(VerifyError(message: "Some takes exactly one payload")),
            }
          } else {
            produce match checkArgumentTypes(
              expected: constructorFields(ctor: reference.decl),
              arguments: arguments,
              loaded: loaded,
              context: context,
              entryModules: entryModules,
            ) {
              Err(message) => Err(VerifyError(message: "constructor `" + reference.name + "`: " + message.message)),
              Ok(_) => Ok(constructedType(reference: reference)),
            }
          },
        },
      },
    },
    EReturn(inner: inner, span: _) => exprType(e: inner, loaded: loaded, context: context, entryModules: entryModules),
    EProduce(inner: inner, span: _) => exprType(e: inner, loaded: loaded, context: context, entryModules: entryModules),
    EField(base: base, name: field, span: _) => match exprType(e: base, loaded: loaded, context: context, entryModules: entryModules) {
      Err(message) => Err(message),
      Ok(baseType) => fieldType(baseType: baseType, field: field, path: loaded.path, typeModules: entryModules),
    },
    _ => Err(VerifyError(message: "unsupported expression in law operand")),
  }
}

function checkArgumentTypes(
  expected: List<TypeExpr>,
  arguments: List<Expr>,
  loaded: LoadedModule,
  context: ProofContext,
  entryModules: List<LoadedModule>,
): Result<Bool, VerifyError> {
  return match inferCallSubstitutionGo(
    generics: [],
    params: list.map(over: expected, transform: (ty: TypeExpr) => Param(name: "", ty: ty, span: Span(start: 0, end: 0))),
    arguments: arguments,
    loaded: loaded,
    context: context,
    entryModules: entryModules,
    substitution: [],
  ) {
    Err(message) => Err(message),
    Ok(_) => Ok(true),
  }
}

function exprTypeList(
  items: List<Expr>,
  loaded: LoadedModule,
  context: ProofContext,
  entryModules: List<LoadedModule>,
): Result<TypeExpr, VerifyError> {
  return match items {
    [] => Ok(TEHole),
    [first, ...rest] => match exprType(e: first, loaded: loaded, context: context, entryModules: entryModules) {
      Err(message) => Err(message),
      Ok(itemType) => match exprTypeList(items: rest, loaded: loaded, context: context, entryModules: entryModules) {
        Err(message) => Err(message),
        Ok(TEHole) => Ok(itemType),
        Ok(restType) => match sameType(left: itemType, leftPath: loaded.path, right: restType, rightPath: loaded.path, entryModules: entryModules) {
          Ok(Yes) => Ok(itemType),
          Ok(No) => Err(VerifyError(message: "list literal items have different proof types")),
          Err(message) => Err(message),
        },
      },
    },
  }
}

/// Evaluation of checked source bodies only needs generic instantiation;
/// argument typing for proof-authored expressions happens in `exprType`.
function inferGenericSubstitution(
  generics: List<String>,
  params: List<Param>,
  arguments: List<Expr>,
  loaded: LoadedModule,
  context: ProofContext,
  entryModules: List<LoadedModule>,
): Result<List<TypeSubstitution>, VerifyError> {
  return match generics {
    [] => Ok([]),
    _ => inferCallSubstitution(generics: generics, params: params, arguments: arguments, loaded: loaded, context: context, entryModules: entryModules),
  }
}

function inferCallSubstitution(
  generics: List<String>,
  params: List<Param>,
  arguments: List<Expr>,
  loaded: LoadedModule,
  context: ProofContext,
  entryModules: List<LoadedModule>,
): Result<List<TypeSubstitution>, VerifyError> {
  return match generics {
    [] => match inferCallSubstitutionGo(
      generics: generics,
      params: params,
      arguments: arguments,
      loaded: loaded,
      context: context,
      entryModules: entryModules,
      substitution: [],
    ) {
      Err(message) => Err(message),
      Ok(_) => Ok([]),
    },
    _ => match inferCallSubstitutionGo(
      generics: generics,
      params: params,
      arguments: arguments,
      loaded: loaded,
      context: context,
      entryModules: entryModules,
      substitution: [],
    ) {
      Err(message) => Err(message),
      Ok(substitution) => match missingGeneric(names: generics, substitution: substitution) {
        None => Ok(substitution),
        Some(name) => Err(VerifyError(message: "generic type parameter `" + name + "` cannot be inferred in proof evaluation")),
      },
    },
  }
}

function inferCallSubstitutionGo(
  generics: List<String>,
  params: List<Param>,
  arguments: List<Expr>,
  loaded: LoadedModule,
  context: ProofContext,
  entryModules: List<LoadedModule>,
  substitution: List<TypeSubstitution>,
): Result<List<TypeSubstitution>, VerifyError> {
  return match params {
    [] => match arguments { [] => Ok(substitution), _ => Err(VerifyError(message: "generic call argument arity mismatch")) },
    [param, ...restParams] => match arguments {
      [] => Err(VerifyError(message: "generic call parameter arity mismatch")),
      [argument, ...restArguments] => match exprType(e: argument, loaded: loaded, context: context, entryModules: entryModules) {
        Err(message) => Err(message),
        Ok(actualType) => match inferTypePattern(
          expected: param.ty,
          actual: actualType,
          generics: generics,
          substitution: substitution,
          expectedPath: loaded.path,
          actualPath: loaded.path,
          entryModules: entryModules,
        ) {
          Err(message) => Err(message),
          Ok(next) => inferCallSubstitutionGo(
            generics: generics,
            params: restParams,
            arguments: restArguments,
            loaded: loaded,
            context: context,
            entryModules: entryModules,
            substitution: next,
          ),
        },
      },
    },
  }
}

function inferTypePattern(
  expected: TypeExpr,
  actual: TypeExpr,
  generics: List<String>,
  substitution: List<TypeSubstitution>,
  expectedPath: String,
  actualPath: String,
  entryModules: List<LoadedModule>,
): Result<List<TypeSubstitution>, VerifyError> {
  return match expected {
    TENamed(name: name, args: [], linear: Unrestricted) => if (containsString(values: generics, expected: name) == Yes) {
      produce match actual {
        TEHole => Ok(substitution),
        _ => match findTypeSubstitution(name: name, substitution: substitution) {
          None => Ok(list.prepend(item: TypeSubstitution(name: name, ty: actual), onto: substitution)),
          Some(prior) => if (typeExprShapeEqual(left: prior.ty, right: actual) == Yes) {
            produce Ok(substitution)
          } else {
            produce match sameType(left: prior.ty, leftPath: expectedPath, right: actual, rightPath: actualPath, entryModules: entryModules) {
              Ok(Yes) => Ok(substitution),
              _ => Err(VerifyError(message: "generic call infers incompatible types for `" + name + "`")),
            }
          },
        },
      }
    } else {
      produce match actual {
        TEHole => Ok(substitution),
        _ => match sameType(left: expected, leftPath: expectedPath, right: actual, rightPath: actualPath, entryModules: entryModules) {
          Ok(Yes) => Ok(substitution),
          Ok(No) => Err(VerifyError(message: "generic call argument does not match its source parameter type")),
          Err(message) => Err(message),
        },
      }
    },
    TENamed(name: name, args: expectedArgs, linear: linear) => match actual {
      TENamed(name: actualName, args: actualArgs, linear: actualLinear) => if (
        name == actualName && linear == actualLinear && list.length(of: expectedArgs) == list.length(of: actualArgs)
      ) {
        produce inferTypePatternLists(
          expected: expectedArgs,
          actual: actualArgs,
          generics: generics,
          substitution: substitution,
          expectedPath: expectedPath,
          actualPath: actualPath,
          entryModules: entryModules,
        )
      } else {
        produce match sameType(left: expected, leftPath: expectedPath, right: actual, rightPath: actualPath, entryModules: entryModules) {
          Ok(Yes) => Ok(substitution),
          Ok(No) => Err(VerifyError(message: "generic call argument does not match its source parameter type")),
          Err(message) => Err(message),
        }
      },
      TEHole => Ok(substitution),
      _ => Err(VerifyError(message: "generic call argument has an unsupported inferred type")),
    },
    _ => match actual {
      TEHole => Ok(substitution),
      _ => match sameType(left: expected, leftPath: expectedPath, right: actual, rightPath: actualPath, entryModules: entryModules) {
        Ok(Yes) => Ok(substitution),
        Ok(No) => Err(VerifyError(message: "generic call argument does not match its source parameter type")),
        Err(message) => Err(message),
      },
    },
  }
}

function inferTypePatternLists(
  expected: List<TypeExpr>,
  actual: List<TypeExpr>,
  generics: List<String>,
  substitution: List<TypeSubstitution>,
  expectedPath: String,
  actualPath: String,
  entryModules: List<LoadedModule>,
): Result<List<TypeSubstitution>, VerifyError> {
  return match expected {
    [] => match actual { [] => Ok(substitution), _ => Err(VerifyError(message: "generic call type arity mismatch")) },
    [first, ...rest] => match actual {
      [] => Err(VerifyError(message: "generic call type arity mismatch")),
      [other, ...tail] => match inferTypePattern(
        expected: first,
        actual: other,
        generics: generics,
        substitution: substitution,
        expectedPath: expectedPath,
        actualPath: actualPath,
        entryModules: entryModules,
      ) {
        Err(message) => Err(message),
        Ok(next) => inferTypePatternLists(
          expected: rest,
          actual: tail,
          generics: generics,
          substitution: next,
          expectedPath: expectedPath,
          actualPath: actualPath,
          entryModules: entryModules,
        ),
      },
    },
  }
}

function missingGeneric(names: List<String>, substitution: List<TypeSubstitution>): Option<String> {
  return match names {
    [] => None,
    [name, ...rest] => if (findTypeSubstitution(name: name, substitution: substitution) == None) {
      produce Some(name)
    } else {
      produce missingGeneric(names: rest, substitution: substitution)
    },
  }
}

function findTypeSubstitution(name: String, substitution: List<TypeSubstitution>): Option<TypeSubstitution> {
  return match substitution {
    [] => None,
    [entry, ...rest] => if (entry.name == name) { produce Some(entry) } else { produce findTypeSubstitution(name: name, substitution: rest) },
  }
}

function typeExprShapeEqual(left: TypeExpr, right: TypeExpr): Pred {
  return match left {
    TENamed(name: leftName, args: leftArgs, linear: leftLinear) => match right {
      TENamed(name: rightName, args: rightArgs, linear: rightLinear) => if (
        leftName == rightName && leftLinear == rightLinear
      ) { produce typeExprListShapeEqual(left: leftArgs, right: rightArgs) } else { produce No },
      _ => No,
    },
    TEVoid => match right { TEVoid => Yes, _ => No },
    TEHole => match right { TEHole => Yes, _ => No },
    TERecord(fields: leftFields) => match right {
      TERecord(fields: rightFields) => namedTypeExprListShapeEqual(left: leftFields, right: rightFields),
      _ => No,
    },
    TEFun(params: leftParams, ret: leftRet) => match right {
      TEFun(params: rightParams, ret: rightRet) => if (
        typeExprShapeEqual(left: leftRet, right: rightRet) == Yes
      ) { produce typeExprListShapeEqual(left: ast.functionTypeParameterTypes(params: leftParams), right: ast.functionTypeParameterTypes(params: rightParams)) } else { produce No },
      _ => No,
    },
  }
}

function typeExprListShapeEqual(left: List<TypeExpr>, right: List<TypeExpr>): Pred {
  return match left {
    [] => match right { [] => Yes, _ => No },
    [first, ...rest] => match right {
      [other, ...tail] => if (typeExprShapeEqual(left: first, right: other) == Yes) { produce typeExprListShapeEqual(left: rest, right: tail) } else { produce No },
      _ => No,
    },
  }
}

function substituteType(ty: TypeExpr, substitution: List<TypeSubstitution>): TypeExpr {
  return match ty {
    TENamed(name: name, args: [], linear: Unrestricted) => match findTypeSubstitution(name: name, substitution: substitution) {
      Some(entry) => entry.ty,
      None => ty,
    },
    TENamed(name: name, args: args, linear: linear) => TENamed(
      name: name,
      args: substituteTypeList(types: args, substitution: substitution),
      linear: linear,
    ),
    TERecord(fields: fields) => TERecord(fields: list.map(over: fields, transform: (field: NamedValue<TypeExpr>) => NamedValue(name: field.name, value: substituteType(ty: field.value, substitution: substitution)))),
    TEFun(params: params, ret: ret) => TEFun(
      params: list.map(over: params, transform: (param: LabeledValue<TypeExpr>) => LabeledValue(label: param.label, value: substituteType(ty: param.value, substitution: substitution))),
      ret: substituteType(ty: ret, substitution: substitution),
    ),
    _ => ty,
  }
}

function substituteTypeList(types: List<TypeExpr>, substitution: List<TypeSubstitution>): List<TypeExpr> {
  return match types {
    [] => [],
    [ty, ...rest] => list.prepend(item: substituteType(ty: ty, substitution: substitution), onto: substituteTypeList(types: rest, substitution: substitution)),
  }
}

function substituteParams(params: List<Param>, substitution: List<TypeSubstitution>): List<Param> {
  return match params {
    [] => [],
    [param, ...rest] => list.prepend(
      item: Param(name: param.name, ty: substituteType(ty: param.ty, substitution: substitution), span: param.span),
      onto: substituteParams(params: rest, substitution: substitution),
    ),
  }
}

function fieldType(baseType: TypeExpr, field: String, path: String, typeModules: List<LoadedModule>): Result<TypeExpr, VerifyError> {
  return match baseType {
    TENamed(name: name, args: [], linear: Unrestricted) => match resolveTypeRef(name: name, path: path, entryModules: typeModules) {
      Err(message) => Err(message),
      Ok(reference) => match reference.decl {
        DType(name: _, linear: Unrestricted, generics: [], ctors: [CtorShape(name: _, fields: fields)], exported: _, span: _) => match fieldTypeInFields(name: field, fields: fields) {
          None => Err(VerifyError(message: "field `" + field + "` is not in the single-constructor type `" + name + "`")),
          Some(ty) => Ok(qualifyType(ty: ty, path: reference.path, modules: typeModules, generics: [])),
        },
        _ => Err(VerifyError(message: "field projection requires a closed single-constructor named record ADT")),
      },
    },
    _ => Err(VerifyError(message: "field projection requires a closed single-constructor named record ADT")),
  }
}

function fieldTypeInFields(name: String, fields: List<CtorField>): Option<TypeExpr> {
  return match fields {
    [] => None,
    [field, ...rest] => if (field.name == name) { produce Some(field.ty) } else { produce fieldTypeInFields(name: name, fields: rest) },
  }
}

function fieldIndex(path: String, typeName: String, constructorName: String, field: String, entryModules: List<LoadedModule>): Option<Int> {
  return match findLoaded(path: path, modules: entryModules) {
    None => None,
    Some(loaded) => match localTypeDecl(name: typeName, loaded: loaded) {
      None => None,
      Some(DType(name: _, linear: Unrestricted, generics: [], ctors: ctors, exported: _, span: _)) => fieldIndexInCtors(constructorName: constructorName, field: field, ctors: ctors),
      Some(_) => None,
    },
  }
}

function fieldIndexInCtors(constructorName: String, field: String, ctors: List<Ctor>): Option<Int> {
  return match ctors {
    [] => None,
    [ctor, ...rest] => match ctor {
      CtorShape(name: name, fields: fields) => if (name == constructorName) {
        produce fieldIndexInFields(name: field, fields: fields, index: 0)
      } else {
        produce fieldIndexInCtors(constructorName: constructorName, field: field, ctors: rest)
      },
      _ => fieldIndexInCtors(constructorName: constructorName, field: field, ctors: rest),
    },
  }
}

function fieldIndexInFields(name: String, fields: List<CtorField>, index: Int): Option<Int> {
  return match fields {
    [] => None,
    [field, ...rest] => if (field.name == name) {
      produce Some(index)
    } else {
      produce fieldIndexInFields(name: name, fields: rest, index: match index + 1 { Ok(v) => v, Err(_) => index })
    },
  }
}

function termAt(index: Int, terms: List<Term>): Option<Term> {
  return match terms {
    [] => None,
    [term, ...rest] => if (index == 0) { produce Some(term) } else { produce termAt(index: match index - 1 { Ok(v) => v, Err(_) => 0 }, terms: rest) },
  }
}

function resolveConstructorCall(callee: Expr, loaded: LoadedModule, entryModules: List<LoadedModule>): Result<ConstructorRef, VerifyError> {
  return match callee {
    EVar(name: name, span: _) => resolveConstructor(name: name, loaded: loaded, entryModules: entryModules),
    EField(base: EVar(name: alias, span: _), name: member, span: _) => match importAliasPath(alias: alias, loaded: loaded) {
      None => Err(VerifyError(message: "unknown constructor module alias `" + alias + "`")),
      Some(path) => match findLoaded(path: path, modules: entryModules) {
        None => Err(VerifyError(message: "constructor module `" + path + "` is outside the target graph")),
        Some(target) => match exportedConstructor(name: member, loaded: target) {
          Some(reference) => sourceConstructor(reference: reference, modules: entryModules),
          None => Err(VerifyError(message: "constructor `" + alias + "." + member + "` has no source definition")),
        },
      },
    },
    _ => Err(VerifyError(message: "constructor calls must have a direct source name")),
  }
}

function resolveFunction(callee: Expr, loaded: LoadedModule, entryModules: List<LoadedModule>): Result<FunctionRef, VerifyError> {
  return match callee {
    EVar(name: name, span: _) => match findLoaded(path: loaded.path, modules: entryModules) {
      None => Err(VerifyError(message: "local function `" + loaded.path + "#" + name
        + "` is outside the selected target graph")),
      Some(target) => if (match target.webImplementation { CanonicalRuntime(path: _) => true, SourceImplementation | OptimizedWebRuntime(path: _) => false }) {
        produce Err(VerifyError(message: "local function `" + loaded.path + "#" + name
          + "` has no source implementation in the selected target graph"))
      } else {
        produce match localFunction(name: name, loaded: target) {
          Some(reference) => Ok(qualifyFunctionRef(reference: reference, modules: entryModules)),
          None => Err(VerifyError(message: "unknown local source function `" + name + "`")),
        }
      },
    },
    EField(base: EVar(name: alias, span: _), name: member, span: _) => resolveImportedFunction(
      alias: alias, name: member, imports: loaded.module.imports, fromPath: loaded.path, entryModules: entryModules,
    ),
    _ => Err(VerifyError(message: "function calls must use a direct declared function name")),
  }
}

/// These exact `rt:uno/list` declarations are the proof fragment's specified
/// source List primitives. The verifier uses their sequence contracts; it
/// does not prove POSIX runtime or web-override correspondence to those
/// contracts, which remains a compiler/runtime assurance obligation.
///
/// Only the standard library's own declaration is trusted: any other module
/// can bind `rt:uno/list` to a look-alike (on web, a sibling
/// `list_shim.mjs`), so the declaring module must be the canonical
/// `uno:internal/list_impl` path under the compiler's library root.
function listPrimitiveForCall(callee: Expr, loaded: LoadedModule): Option<ListPrimitiveCall> {
  return if (isStdlibListModule(path: loaded.path) == No) {
    produce None
  } else {
    produce rawListPrimitiveForCall(callee: callee, loaded: loaded)
  }
}

function rawListPrimitiveForCall(callee: Expr, loaded: LoadedModule): Option<ListPrimitiveCall> {
  return match callee {
    EVar(name: name, span: _) => listPrimitiveInDecls(name: name, decls: loaded.module.decls),
    _ => None,
  }
}

function isStdlibListModule(path: String): Pred {
  return if (path == moduleGraph.libraryPath(relative: "std/uno/internal/list_impl.uno")) { produce Yes } else { produce No }
}

/// A call that would be a List primitive if its declaring module were trusted.
function untrustedListPrimitiveCall(callee: Expr, loaded: LoadedModule): Pred {
  return if (isStdlibListModule(path: loaded.path) == No && rawListPrimitiveForCall(callee: callee, loaded: loaded) != None) {
    produce Yes
  } else {
    produce No
  }
}

function listPrimitiveInDecls(name: String, decls: List<Decl>): Option<ListPrimitiveCall> {
  return match decls {
    [] => None,
    [decl, ...rest] => match decl {
      DExtern(path: "rt:uno/list", fns: fns, span: _) => match findListPrimitive(name: name, fns: fns) {
        Some(foreign) => Some(foreign),
        None => listPrimitiveInDecls(name: name, decls: rest),
      },
      _ => listPrimitiveInDecls(name: name, decls: rest),
    },
  }
}

function findListPrimitive(name: String, fns: List<ExternFn>): Option<ListPrimitiveCall> {
  return match fns {
    [] => None,
    [ExternFn(foreign: foreign, rename: rename, generics: generics, params: params, ret: ret, span: _), ...rest] => {
      let local = match rename { Some(alias) => alias, None => foreign }
      produce if (local == name && specifiedListPrimitive(
        foreign: foreign,
        generics: generics,
        params: params,
        ret: ret,
      ) == Yes) {
        produce Some(ListPrimitiveCall(foreign: foreign, params: params))
      } else {
        produce findListPrimitive(name: name, fns: rest)
      }
    },
  }
}

function specifiedListPrimitive(
  foreign: String,
  generics: List<String>,
  params: List<Param>,
  ret: TypeExpr,
): Pred {
  return match generics {
    [generic] => if (foreign == "prepend" || foreign == "append") {
      produce match params {
        [first, second] => if (
          first.name == "item" && second.name == "onto"
            && bareTypeVariable(ty: first.ty, expected: generic) == Yes
            && listOfTypeVariable(ty: second.ty, expected: generic) == Yes
            && listOfTypeVariable(ty: ret, expected: generic) == Yes
        ) { produce Yes } else { produce No },
        _ => No,
      }
    } else if (foreign == "length") {
      produce match params {
        [only] => if (
          only.name == "of" && listOfTypeVariable(ty: only.ty, expected: generic) == Yes
            && typeExprShapeEqual(left: ret, right: TENamed(name: "Int", args: [], linear: Unrestricted)) == Yes
        ) { produce Yes } else { produce No },
        _ => No,
      }
    } else {
      produce No
    },
    _ => No,
  }
}

function bareTypeVariable(ty: TypeExpr, expected: String): Pred {
  return match ty {
    TENamed(name: name, args: [], linear: Unrestricted) => if (name == expected) { produce Yes } else { produce No },
    _ => No,
  }
}

function listOfTypeVariable(ty: TypeExpr, expected: String): Pred {
  return match ty {
    TENamed(name: "List", args: [item], linear: Unrestricted) => bareTypeVariable(ty: item, expected: expected),
    _ => No,
  }
}

function localFunction(name: String, loaded: LoadedModule): Option<FunctionRef> {
  return localFunctionDecls(name: name, loaded: loaded, decls: loaded.module.decls, exportedOnly: No)
}

function localFunctionDecls(name: String, loaded: LoadedModule, decls: List<Decl>, exportedOnly: Pred): Option<FunctionRef> {
  return match decls {
    [] => None,
    [decl, ...rest] => match decl {
      DFunction(name: found, generics: _, params: _, ret: _, body: _, exported: exported, isAsync: _, span: _) => if (found == name && (exportedOnly == No || exported == Exported)) {
        produce Some(FunctionRef(path: loaded.path, loaded: loaded, name: name, decl: decl))
      } else { produce localFunctionDecls(name: name, loaded: loaded, decls: rest, exportedOnly: exportedOnly) },
      _ => localFunctionDecls(name: name, loaded: loaded, decls: rest, exportedOnly: exportedOnly),
    },
  }
}

// Only exported source functions can satisfy a qualified call. Resolve them
// in import order without building unrelated signatures and field projections.
function resolveImportedFunction(
  alias: String,
  name: String,
  imports: List<Import>,
  fromPath: String,
  entryModules: List<LoadedModule>,
): Result<FunctionRef, VerifyError> {
  return match imports {
    [] => Err(VerifyError(message: "unknown imported source function `" + alias + "." + name + "`")),
    [imp, ...rest] => if (importAlias(imp: imp) == alias) {
      let targetPath = importSourcePath(imp: imp, fromPath: fromPath)
      produce match findLoaded(path: targetPath, modules: entryModules) {
        None => Err(VerifyError(message: "imported module `" + targetPath + "` for alias `" + alias + "` is outside the verified entry graph")),
        Some(target) => match localFunctionDecls(name: name, loaded: target, decls: target.module.decls, exportedOnly: Yes) {
          Some(reference) => match reference.loaded.webImplementation {
            CanonicalRuntime(path: _) => Err(VerifyError(message: "function `" + reference.path + "#" + name + "` uses a non-source target implementation")),
            SourceImplementation | OptimizedWebRuntime(path: _) => Ok(qualifyFunctionRef(reference: reference, modules: entryModules)),
          },
          None => resolveImportedFunction(alias: alias, name: name, imports: rest, fromPath: fromPath, entryModules: entryModules),
        },
      }
    } else {
      produce resolveImportedFunction(alias: alias, name: name, imports: rest, fromPath: fromPath, entryModules: entryModules)
    },
  }
}

// Eligible calls assume successful module initialization. Eager initializers
// are a separate program-startup obligation, not part of the law.
function lawDependencyEligibility(law: Law, entryModules: List<LoadedModule>, backend: ProofBackend, cache: ProofCache): Result<ProofCache, VerifyError> {
  return match law.claim {
    EBinary(op: OpEq, left: left, right: right, span: _) => {
      let context = contextForParams(params: law.params, descendantOf: None)
      produce eligibleExprList(expressions: [left, right], loaded: law.loaded, context: context, entryModules: entryModules, current: None, active: [], backend: backend, cache: cache)
    },
    _ => Err(VerifyError(message: "unsupported law proposition")),
  }
}

function eligibleExpr(
  e: Expr,
  loaded: LoadedModule,
  context: ProofContext,
  entryModules: List<LoadedModule>,
  current: Option<FunctionRef>,
  active: List<String>,
  backend: ProofBackend,
  cache: ProofCache,
): Result<ProofCache, VerifyError> {
  return match e {
    EInt(value: _, span: _) | EBool(value: _, span: _) | EStr(value: _, span: _) => Ok(cache),
    EFloat(value: _, span: _) => Err(VerifyError(message: "Float literal is outside the proof fragment")),
    EVar(name: name, span: _) => if (lookupBinding(name: name, context: context) != None) {
      produce Ok(cache)
    } else {
      produce match resolveConstructor(name: name, loaded: loaded, entryModules: entryModules) {
        Ok(_) => Ok(cache),
        Err(message) => Err(VerifyError(message: "unresolved value `" + name + "` in proof-eligible source: " + message.message)),
      }
    },
    ECall(callee: callee, args: args, span: _) => {
      let target = match listPrimitiveForCall(callee: callee, loaded: loaded) {
        // docs/proofs.md: the JavaScript list shim is not proved equivalent
        // to the cons/snoc/length rules, so web proofs never admit them.
        Some(primitive) => match backend {
          ProofPosix => Ok(cache),
          ProofWeb => Err(VerifyError(message: "`rt:uno/list` primitive `" + primitive.foreign
            + "` is outside the web proof fragment; its JavaScript shim is not proved equivalent to the specified List rules")),
        },
        None => if (untrustedListPrimitiveCall(callee: callee, loaded: loaded) == Yes) {
          produce Err(VerifyError(message: "`extern \"rt:uno/list\"` in `" + loaded.path
            + "` is not the standard library List primitive; only `uno:internal/list_impl` declarations are specified proof primitives"))
        } else {
          produce match resolveFunction(callee: callee, loaded: loaded, entryModules: entryModules) {
            Ok(reference) => eligibleFunction(
              reference: reference,
              entryModules: entryModules,
              active: active,
              caller: current,
              backend: backend,
              cache: cache,
            ),
            Err(_) => match resolveConstructorCall(callee: callee, loaded: loaded, entryModules: entryModules) {
              Ok(_) => Ok(cache),
              Err(message) => Err(VerifyError(message: "unsupported or unknown call: " + message.message)),
            },
          }
        },
      }
      produce match target {
        Err(message) => Err(message),
        Ok(next) => eligibleExprList(expressions: argumentExpressions(args: args), loaded: loaded, context: context, entryModules: entryModules, current: current, active: active, backend: backend, cache: next),
      }
    },
    EList(items: items, span: _) => eligibleExprList(
      expressions: items,
      loaded: loaded,
      context: context,
      entryModules: entryModules,
      current: current,
      active: active,
      backend: backend,
      cache: cache,
    ),
    EField(base: base, name: _, span: _) => eligibleExpr(e: base, loaded: loaded, context: context, entryModules: entryModules, current: current, active: active, backend: backend, cache: cache),
    EMatch(scrut: scrut, arms: arms, span: _) => {
      produce if (allNoGuards(arms: arms) == No) {
        produce Err(VerifyError(message: "guarded matches are outside the proof fragment"))
      } else {
        match eligibleExpr(e: scrut, loaded: loaded, context: context, entryModules: entryModules, current: current, active: active, backend: backend, cache: cache) {
          Err(message) => Err(message),
          Ok(next) => eligibleMatchBodies(arms: arms, loaded: loaded, context: context, entryModules: entryModules, current: current, active: active, backend: backend, cache: next),
        }
      }
    },
    EReturn(inner: inner, span: _) | EProduce(inner: inner, span: _) => eligibleExpr(e: inner, loaded: loaded, context: context, entryModules: entryModules, current: current, active: active, backend: backend, cache: cache),
    _ => Err(VerifyError(message: "unsupported expression in proof-eligible function; effects, arithmetic, panic, async, collections, and higher-order values are rejected")),
  }
}

function eligibleExprList(
  expressions: List<Expr>,
  loaded: LoadedModule,
  context: ProofContext,
  entryModules: List<LoadedModule>,
  current: Option<FunctionRef>,
  active: List<String>,
  backend: ProofBackend,
  cache: ProofCache,
): Result<ProofCache, VerifyError> {
  return match expressions {
    [] => Ok(cache),
    [expression, ...rest] => match eligibleExpr(e: expression, loaded: loaded, context: context, entryModules: entryModules, current: current, active: active, backend: backend, cache: cache) {
      Err(message) => Err(message),
      Ok(next) => eligibleExprList(expressions: rest, loaded: loaded, context: context, entryModules: entryModules, current: current, active: active, backend: backend, cache: next),
    },
  }
}

function eligibleMatchBodies(arms: List<MatchArm>, loaded: LoadedModule, context: ProofContext, entryModules: List<LoadedModule>, current: Option<FunctionRef>, active: List<String>, backend: ProofBackend, cache: ProofCache): Result<ProofCache, VerifyError> {
  return match arms {
    [] => Ok(cache),
    [arm, ...rest] => match eligiblePattern(pat: arm.pattern, loaded: loaded, entryModules: entryModules) {
      Some(error) => Err(error),
      None => {
        let nextContext = addUnknownBindings(names: patternBinderNames(pat: arm.pattern), context: context)
        produce match eligibleExpr(e: arm.body, loaded: loaded, context: nextContext, entryModules: entryModules, current: current, active: active, backend: backend, cache: cache) {
          Err(error) => Err(error),
          Ok(next) => eligibleMatchBodies(arms: rest, loaded: loaded, context: context, entryModules: entryModules, current: current, active: active, backend: backend, cache: next),
        }
      },
    },
  }
}

function eligiblePattern(pat: Pattern, loaded: LoadedModule, entryModules: List<LoadedModule>): Option<VerifyError> {
  return match pat {
    PBind(name: _, linear: Unrestricted) => None,
    PAlias(pattern: _, name: _) => Some(VerifyError(message: "aliased patterns are outside the proof fragment")),
    PResolvedCtor(resolved: _) => Some(VerifyError(message: "source proof verification cannot consume resolved codegen constructor patterns")),
    PWild => None,
    PCtor(name: name, args: args) => match resolvePatternConstructor(name: name, loaded: loaded, entryModules: entryModules) {
      Err(error) => Some(error),
      Ok(reference) => match proofPatternArguments(args: args, ctor: reference.decl) {
        Err(error) => Some(error),
        Ok(patterns) => match patternArityError(patterns: patterns, fields: constructorFields(ctor: reference.decl)) {
          None => None,
          Some(message) => Some(VerifyError(message: message)),
        },
      },
    },
    PList(items: [], rest: None) => None,
    PList(items: [PBind(name: _, linear: Unrestricted)], rest: Some(_)) => None,
    PList(items: [PWild], rest: Some(_)) => None,
    _ => Some(VerifyError(message: "literal, list, and nested patterns are outside the proof fragment")),
  }
}

function patternArityError(patterns: List<Pattern>, fields: List<TypeExpr>): Option<String> {
  return match patterns {
    [] => match fields { [] => None, _ => Some("constructor pattern is missing fields") },
    [pat, ...rest] => match fields {
      [] => Some("constructor pattern has too many fields"),
      [_, ...restTypes] => match pat {
        PBind(name: _, linear: Unrestricted) => patternArityError(patterns: rest, fields: restTypes),
        PWild => patternArityError(patterns: rest, fields: restTypes),
        _ => Some("nested constructor patterns are outside the proof fragment"),
      },
    },
  }
}

function allNoGuards(arms: List<MatchArm>): Pred {
  return match arms { [] => Yes, [arm, ...rest] => match arm.guard { None => allNoGuards(arms: rest), Some(_) => No } }
}

function patternBinderNames(pat: Pattern): List<String> {
  return match pat {
    PBind(name: name, linear: _) => [name],
    PAlias(pattern: pattern, name: name) => list.prepend(item: name, onto: patternBinderNames(pat: pattern)),
    PCtor(name: _, args: args) => patternBinderNamesList(patterns: list.map(over: args, transform: (argument: LabeledValue<Pattern>) => argument.value)),
    PList(items: items, rest: rest) => appendStrings(
      left: patternBinderNamesList(patterns: items),
      right: match rest { None => [], Some(name) => [name] },
    ),
    _ => [],
  }
}

function patternBinderNamesList(patterns: List<Pattern>): List<String> {
  return match patterns {
    [] => [],
    [pat, ...rest] => appendStrings(left: patternBinderNames(pat: pat), right: patternBinderNamesList(patterns: rest)),
  }
}

function addUnknownBindings(names: List<String>, context: ProofContext): ProofContext {
  return match names {
    [] => context,
    [name, ...rest] => addUnknownBindings(
      names: rest,
      context: bindValue(context: context, name: name, term: TermVar(name: name), ty: TEHole, descendantOf: None),
    ),
  }
}

function eligibleFunction(
  reference: FunctionRef,
  entryModules: List<LoadedModule>,
  active: List<String>,
  caller: Option<FunctionRef>,
  backend: ProofBackend,
  cache: ProofCache,
): Result<ProofCache, VerifyError> {
  let key = reference.path + "#" + reference.name
  let sameAsCaller = match caller {
    None => No,
    Some(current) => if (current.path == reference.path && current.name == reference.name) { produce Yes } else { produce No },
  }
  if (sameAsCaller == Yes) {
    return Ok(cache)
  } else if (containsString(values: active, expected: key) == Yes) {
    return Err(VerifyError(message: "mutual recursion is outside the proof fragment at `" + key + "`"))
  } else if (active == [] && containsString(values: cache.eligible, expected: key) == Yes) {
    return Ok(cache)
  } else {
    let targetOverride = targetOverrideDiagnostic(reference: reference, backend: backend)
    if (targetOverride != "") {
      return Err(VerifyError(message: targetOverride))
    }
    return match reference.decl {
      DFunction(name: _, generics: generics, params: params, ret: ret, body: body, exported: _, isAsync: No, span: _) => {
        let signature = safeFunctionSignature(params: params, ret: ret, generics: generics, path: reference.path, entryModules: entryModules)
        produce if (signature != "") {
          produce Err(VerifyError(message: "function `" + key + "`: " + signature))
        } else {
          let recursion = validateStructuralRecursion(reference: reference, entryModules: entryModules)
          match recursion {
            Err(message) => Err(message),
            Ok(_) => {
              let context = contextForParams(params: params, descendantOf: None)
              produce match functionBodyExpression(body: body) {
                None => Err(VerifyError(message: "function `" + key + "` must have exactly one expression body")),
                Some(expression) => match eligibleExpr(
                  e: expression,
                  loaded: reference.loaded,
                  context: context,
                  entryModules: entryModules,
                  current: Some(reference),
                  active: list.prepend(item: key, onto: active),
                  backend: backend,
                  cache: cache,
                ) {
                  Err(issue) => Err(issue),
                  Ok(checked) => if (active == []) {
                    produce Ok(ProofCache(verified: checked.verified, eligible: list.prepend(item: key, onto: checked.eligible)))
                  } else {
                    produce Ok(checked)
                  },
                },
              }
            },
          }
        }
      },
      DFunction(name: _, generics: _, params: _, ret: _, body: _, exported: _, isAsync: Yes, span: _) =>
        Err(VerifyError(message: "async function `" + key + "` is not proof eligible")),
      _ => Err(VerifyError(message: "`" + key + "` is not an ordinary source function")),
    }
  }
}

function targetOverrideDiagnostic(reference: FunctionRef, backend: ProofBackend): String {
  return match backend {
    ProofWeb => match reference.loaded.webImplementation {
      CanonicalRuntime(path: _) | OptimizedWebRuntime(path: _) => "source function `" + reference.path + "#" + reference.name
        + "` is replaced by a web runtime module; that implementation is outside the source-law proof fragment",
      SourceImplementation => targetOverrideInDecls(
        functionName: reference.name,
        modulePath: reference.path,
        backend: backend,
        decls: reference.loaded.module.decls,
      ),
    },
    ProofPosix => targetOverrideInDecls(
      functionName: reference.name,
      modulePath: reference.path,
      backend: backend,
      decls: reference.loaded.module.decls,
    ),
  }
}

function targetOverrideInDecls(
  functionName: String,
  modulePath: String,
  backend: ProofBackend,
  decls: List<Decl>,
): String {
  return match decls {
    [] => "",
    [decl, ...rest] => match decl {
      DExternTarget(path: _, target: ExternWeb, body: ExternImplementations(implementations), span: _) => if (
        backend == ProofWeb && externImplementsLocal(name: functionName, implementations: implementations) == Yes
      ) {
        produce "source function `" + modulePath + "#" + functionName + "` is replaced by a web target implementation; that implementation is outside the source-law proof fragment"
      } else {
        produce targetOverrideInDecls(functionName: functionName, modulePath: modulePath, backend: backend, decls: rest)
      },
      DExternTarget(path: _, target: ExternPosix, body: ExternImplementations(implementations), span: _) => if (
        backend == ProofPosix && externImplementsLocal(name: functionName, implementations: implementations) == Yes
      ) {
        produce "source function `" + modulePath + "#" + functionName + "` is replaced by a POSIX target implementation; that implementation is outside the source-law proof fragment"
      } else {
        produce targetOverrideInDecls(functionName: functionName, modulePath: modulePath, backend: backend, decls: rest)
      },
      _ => targetOverrideInDecls(functionName: functionName, modulePath: modulePath, backend: backend, decls: rest),
    },
  }
}

function externImplementsLocal(name: String, implementations: List<ExternImpl>): Pred {
  return match implementations {
    [] => No,
    [ExternImpl(foreign: _, local: local, span: _), ...rest] => if (local == name) {
      produce Yes
    } else {
      produce externImplementsLocal(name: name, implementations: rest)
    },
  }
}

function safeFunctionSignature(params: List<Param>, ret: TypeExpr, generics: List<String>, path: String, entryModules: List<LoadedModule>): String {
  let paramError = safeParamTypes(params: params, generics: generics, path: path, entryModules: entryModules)
  return if (paramError != "") { produce paramError } else { produce typeEligibilityWithGenerics(ty: ret, generics: generics, path: path, entryModules: entryModules) }
}

function functionBodyExpression(body: List<Expr>): Option<Expr> {
  return match body {
    [expression] => Some(expression),
    _ => None,
  }
}

function validateStructuralRecursion(reference: FunctionRef, entryModules: List<LoadedModule>): Result<Bool, VerifyError> {
  return match reference.decl {
    DFunction(name: name, generics: _, params: params, ret: _, body: body, exported: _, isAsync: _, span: _) => {
      let containsSelf = functionBodyHasSelfCall(body: body, loaded: reference.loaded, name: name, entryModules: entryModules)
      produce if (containsSelf == No) {
        produce Ok(true)
      } else {
        produce match functionBodyExpression(body: body) {
          None => Err(VerifyError(message: "recursive function `" + reference.path + "#" + name + "` must have one expression body")),
          Some(expression) => match unwrapTail(expression: expression) {
            EMatch(scrut: EVar(name: scrutName, span: _), arms: arms, span: _) => {
              let parameterIndex = paramIndex(name: scrutName, params: params, index: 0)
              produce if (parameterIndex < 0) {
                produce Err(VerifyError(message: "recursive function `" + name + "` must match its fixed decreasing parameter directly"))
              } else if (allNoGuards(arms: arms) == No) {
                produce Err(VerifyError(message: "recursive function `" + name + "` uses guarded recursion cases"))
              } else {
                produce validateRecursiveBranches(
                  arms: arms,
                  loaded: reference.loaded,
                  name: name,
                  params: params,
                  decreasingIndex: parameterIndex,
                  entryModules: entryModules,
                )
              }
            },
            _ => Err(VerifyError(message: "recursive function `" + name + "` must tail-recurse from a direct exhaustive match on one parameter")),
          },
        }
      }
    },
    _ => Err(VerifyError(message: "not a source function")),
  }
}

function unwrapTail(expression: Expr): Expr {
  return match expression {
    EReturn(inner: inner, span: _) => unwrapTail(expression: inner),
    EProduce(inner: inner, span: _) => unwrapTail(expression: inner),
    _ => expression,
  }
}

function functionBodyHasSelfCall(body: List<Expr>, loaded: LoadedModule, name: String, entryModules: List<LoadedModule>): Pred {
  return match body {
    [] => No,
    [expression, ...rest] => if (exprHasSelfCall(e: expression, loaded: loaded, name: name, entryModules: entryModules) == Yes) {
      produce Yes
    } else {
      produce functionBodyHasSelfCall(body: rest, loaded: loaded, name: name, entryModules: entryModules)
    },
  }
}

// Traverse every compound shape admitted by eligibleExpr. A missed shape can
// hide a non-tail self-call and falsely classify a function as total.
function exprHasSelfCall(e: Expr, loaded: LoadedModule, name: String, entryModules: List<LoadedModule>): Pred {
  return match e {
    ECall(callee: EVar(name: called, span: _), args: args, span: _) =>
      if (called == name) { produce Yes } else { produce exprListHasSelfCall(args: argumentExpressions(args: args), loaded: loaded, name: name, entryModules: entryModules) },
    ECall(callee: _, args: args, span: _) => exprListHasSelfCall(args: argumentExpressions(args: args), loaded: loaded, name: name, entryModules: entryModules),
    EList(items: items, span: _) => exprListHasSelfCall(
      args: items,
      loaded: loaded,
      name: name,
      entryModules: entryModules,
    ),
    EField(base: base, name: _, span: _) => exprHasSelfCall(
      e: base,
      loaded: loaded,
      name: name,
      entryModules: entryModules,
    ),
    EMatch(scrut: scrut, arms: arms, span: _) => if (exprHasSelfCall(e: scrut, loaded: loaded, name: name, entryModules: entryModules) == Yes) {
      produce Yes
    } else {
      produce exprListHasSelfCall(args: list.map(over: arms, transform: (arm: MatchArm) => arm.body), loaded: loaded, name: name, entryModules: entryModules)
    },
    EReturn(inner: inner, span: _) => exprHasSelfCall(e: inner, loaded: loaded, name: name, entryModules: entryModules),
    EProduce(inner: inner, span: _) => exprHasSelfCall(e: inner, loaded: loaded, name: name, entryModules: entryModules),
    _ => No,
  }
}

function exprListHasSelfCall(args: List<Expr>, loaded: LoadedModule, name: String, entryModules: List<LoadedModule>): Pred {
  return match args {
    [] => No,
    [arg, ...rest] => if (exprHasSelfCall(e: arg, loaded: loaded, name: name, entryModules: entryModules) == Yes) {
      produce Yes
    } else {
      produce exprListHasSelfCall(args: rest, loaded: loaded, name: name, entryModules: entryModules)
    },
  }
}

function validateRecursiveBranches(arms: List<MatchArm>, loaded: LoadedModule, name: String, params: List<Param>, decreasingIndex: Int, entryModules: List<LoadedModule>): Result<Bool, VerifyError> {
  return match arms {
    [] => Ok(true),
    [arm, ...rest] => {
      let unwrapped = unwrapTail(expression: arm.body)
      produce if (exprHasSelfCall(e: unwrapped, loaded: loaded, name: name, entryModules: entryModules) == No) {
        produce validateRecursiveBranches(arms: rest, loaded: loaded, name: name, params: params, decreasingIndex: decreasingIndex, entryModules: entryModules)
      } else {
        produce match unwrapped {
          ECall(callee: EVar(name: called, span: _), args: args, span: _) => if (called != name) {
            produce Err(VerifyError(message: "recursive call in `" + name + "` is not a direct tail call"))
          } else if (exprListHasSelfCall(args: argumentExpressions(args: args), loaded: loaded, name: name, entryModules: entryModules) == Yes) {
            produce Err(VerifyError(message: "nested recursive call in argument of `" + name + "` is not a direct tail call"))
          } else {
            produce match recursiveArgument(index: decreasingIndex, params: params, args: args) {
              None => Err(VerifyError(message: "recursive call in `" + name + "` does not pass the fixed decreasing parameter")),
              Some(argument) => match branchChild(pat: arm.pattern, argument: argument, parameterTy: paramTypeAt(index: decreasingIndex, params: params), loaded: loaded, entryModules: entryModules) {
                Err(error) => Err(error),
                Ok(_) => validateRecursiveBranches(arms: rest, loaded: loaded, name: name, params: params, decreasingIndex: decreasingIndex, entryModules: entryModules),
              },
            }
          },
          _ => Err(VerifyError(message: "recursive call in `" + name + "` is not in tail position")),
        }
      }
    },
  }
}

function paramIndex(name: String, params: List<Param>, index: Int): Int {
  return match params {
    [] => -1,
    [param, ...rest] => if (param.name == name) { produce index } else { produce paramIndex(name: name, params: rest, index: match index + 1 { Ok(v) => v, Err(_) => index }) },
  }
}

function paramTypeAt(index: Int, params: List<Param>): TypeExpr {
  return match params {
    [param, ...rest] => if (index == 0) { produce param.ty } else { produce paramTypeAt(index: match index - 1 { Ok(v) => v, Err(_) => 0 }, params: rest) },
    [] => TEHole,
  }
}

function recursiveArgument(index: Int, params: List<Param>, args: List<LabeledValue<Expr>>): Option<Expr> {
  return match callArguments(params: params, args: args) { Err(_) => None, Ok(arguments) => exprAt(index: index, values: arguments) }
}

function callArguments(params: List<Param>, args: List<LabeledValue<Expr>>): Result<List<Expr>, VerifyError> {
  return match list.length(of: params) {
    Err(_) => Err(VerifyError(message: "function parameter count overflow")),
    Ok(count) => match list.length(of: args) {
      Err(_) => Err(VerifyError(message: "call argument count overflow")),
      Ok(actual) => if (count != actual) { produce Err(VerifyError(message: "call argument arity does not match the source declaration")) } else { produce callArgumentsGo(params: params, args: args, used: [], acc: []) },
    },
  }
}

function callArgumentsGo(params: List<Param>, args: List<LabeledValue<Expr>>, used: List<String>, acc: List<Expr>): Result<List<Expr>, VerifyError> {
  return match params {
    [] => match args { [] => Ok(list.reverse(of: acc)), _ => Err(VerifyError(message: "call has extra arguments")) },
    [param, ...rest] => match findArgument(param: param.name, args: args) {
      None => Err(VerifyError(message: "call is missing argument `" + param.name + "`")),
      Some(argument) => if (containsString(values: used, expected: param.name) == Yes) { produce Err(VerifyError(message: "call supplies parameter `" + param.name + "` more than once")) } else {
        produce match removeArgument(param: param.name, args: args) {
          None => Err(VerifyError(message: "call argument mapping failed for `" + param.name + "`")),
          Some(remaining) => callArgumentsGo(params: rest, args: remaining, used: list.prepend(item: param.name, onto: used), acc: list.prepend(item: argument, onto: acc)),
        }
      },
    },
  }
}

function findArgument(param: String, args: List<LabeledValue<Expr>>): Option<Expr> {
  return match args {
    [] => None,
    [argument, ...rest] => if (argument.label == Some(param) || (argument.label == None && match argument.value { EVar(name: name, span: _) => name == param, _ => false })) { produce Some(argument.value) } else { produce findArgument(param: param, args: rest) },
  }
}

function removeArgument(param: String, args: List<LabeledValue<Expr>>): Option<List<LabeledValue<Expr>>> {
  return match args {
    [] => None,
    [argument, ...rest] => if (argument.label == Some(param) || (argument.label == None && match argument.value { EVar(name: name, span: _) => name == param, _ => false })) {
      produce Some(rest)
    } else {
      produce match removeArgument(param: param, args: rest) { None => None, Some(remaining) => Some(list.prepend(item: argument, onto: remaining)) }
    },
  }
}


function exprAt(index: Int, values: List<Expr>): Option<Expr> {
  return match values {
    [] => None,
    [value, ...rest] => if (index == 0) { produce Some(value) } else { produce exprAt(index: match index - 1 { Ok(v) => v, Err(_) => 0 }, values: rest) },
  }
}

function branchChild(
  pat: Pattern,
  argument: Expr,
  parameterTy: TypeExpr,
  loaded: LoadedModule,
  entryModules: List<LoadedModule>,
): Result<Bool, VerifyError> {
  return match pat {
    PCtor(name: ctorName, args: args) => match argument {
      EVar(name: argumentName, span: _) => match resolvePatternConstructor(name: ctorName, loaded: loaded, entryModules: entryModules) {
        Err(message) => Err(message),
        Ok(reference) => match proofPatternArguments(args: args, ctor: reference.decl) {
          Err(error) => Err(error),
          Ok(patterns) => match childBinderTypes(patterns: patterns, types: constructorFields(ctor: reference.decl)) {
            Err(message) => Err(message),
            Ok(bindings) => match findChildType(name: argumentName, bindings: bindings, parameterTy: parameterTy, path: reference.path, entryModules: entryModules) {
              Yes => Ok(true),
              No => Err(VerifyError(message: "recursive argument `" + argumentName + "` is not a same-typed field of constructor `" + ctorName + "`")),
            },
          },
        },
      },
      _ => Err(VerifyError(message: "recursive argument must be a bound constructor field")),
    },
    PList(items: [_], rest: Some(restName)) => match argument {
      EVar(name: argumentName, span: _) => if (
        argumentName == restName
          && match parameterTy { TENamed(name: "List", args: [_], linear: Unrestricted) => true, _ => false }
      ) { produce Ok(true) } else { produce Err(VerifyError(message: "recursive argument is not the structural List tail")) },
      _ => Err(VerifyError(message: "recursive List argument must be its bound tail")),
    },
    _ => Err(VerifyError(message: "recursive argument must be a bound constructor field")),
  }
}

type ChildType = ChildType(name: String, ty: TypeExpr)

function childBinderTypes(patterns: List<Pattern>, types: List<TypeExpr>): Result<List<ChildType>, VerifyError> {
  return match patterns {
    [] => match types { [] => Ok([]), _ => Err(VerifyError(message: "constructor pattern has too few fields")) },
    [pat, ...restPats] => match types {
      [] => Err(VerifyError(message: "constructor pattern has too many fields")),
      [ty, ...restTypes] => match pat {
        PBind(name: name, linear: Unrestricted) => match childBinderTypes(patterns: restPats, types: restTypes) {
          Err(message) => Err(message),
          Ok(rest) => Ok(list.prepend(item: ChildType(name: name, ty: ty), onto: rest)),
        },
        PWild => childBinderTypes(patterns: restPats, types: restTypes),
        _ => Err(VerifyError(message: "nested constructor patterns are outside the proof fragment")),
      },
    },
  }
}

function findChildType(name: String, bindings: List<ChildType>, parameterTy: TypeExpr, path: String, entryModules: List<LoadedModule>): Pred {
  return match bindings {
    [] => No,
    [binding, ...rest] => match sameType(left: binding.ty, leftPath: path, right: parameterTy, rightPath: path, entryModules: entryModules) {
      Ok(Yes) => if (binding.name == name) { produce Yes } else { produce findChildType(name: name, bindings: rest, parameterTy: parameterTy, path: path, entryModules: entryModules) },
      _ => findChildType(name: name, bindings: rest, parameterTy: parameterTy, path: path, entryModules: entryModules),
    },
  }
}

function lawGoal(law: Law, context: ProofContext, entryModules: List<LoadedModule>, fuel: Int): Result<Equality, VerifyError> {
  return match law.claim {
    EBinary(op: OpEq, left: left, right: right, span: _) => match evalExpr(
      e: left,
      loaded: law.loaded,
      context: context,
      entryModules: entryModules,
      fuel: fuel,
    ) {
      Err(message) => Err(message),
      Ok(leftTerm) => match evalExpr(
        e: right,
        loaded: law.loaded,
        context: context,
        entryModules: entryModules,
        fuel: fuel,
      ) {
        Err(message) => Err(message),
        Ok(rightTerm) => Ok(Equality(left: leftTerm, right: rightTerm)),
      },
    },
    _ => Err(VerifyError(message: "law is not a supported `==` expression")),
  }
}

function lawGoalWithValues(
  law: Law,
  values: List<Term>,
  entryModules: List<LoadedModule>,
  fuel: Int,
): Result<Equality, VerifyError> {
  return match contextForValues(params: law.params, values: values) {
    None => Err(VerifyError(message: "law argument count does not match its parameters")),
    Some(context) => lawGoal(law: law, context: context, entryModules: entryModules, fuel: fuel),
  }
}

function contextForValues(params: List<Param>, values: List<Term>): Option<ProofContext> {
  return contextForValuesGo(params: params, values: values, acc: [])
}

function contextForValuesGo(params: List<Param>, values: List<Term>, acc: List<Binding>): Option<ProofContext> {
  return match params {
    [] => match values { [] => Some(ProofContext(bindings: acc)), _ => None },
    [param, ...restParams] => match values {
      [] => None,
      [value, ...restValues] => contextForValuesGo(
        params: restParams,
        values: restValues,
        acc: list.append(item: Binding(name: param.name, term: value, ty: param.ty, descendantOf: None), onto: acc),
      ),
    },
  }
}

function evalExpr(
  e: Expr,
  loaded: LoadedModule,
  context: ProofContext,
  entryModules: List<LoadedModule>,
  fuel: Int,
): Result<Term, VerifyError> {
  if (fuel <= 0) {
    return Err(VerifyError(message: "definition reduction resource limit reached; not proved"))
  }
  return match e {
    EInt(value: value, span: _) => Ok(TermInt(value: value)),
    EBool(value: value, span: _) => Ok(TermBool(value: value)),
    EStr(value: value, span: _) => Ok(TermString(value: value)),
    EFloat(value: _, span: _) => Err(VerifyError(message: "Float term is outside the proof fragment")),
    EList(items: items, span: _) => match evalExprList(
      expressions: items,
      loaded: loaded,
      context: context,
      entryModules: entryModules,
      fuel: fuel,
    ) {
      Err(message) => Err(message),
      Ok(terms) => Ok(termListFromItems(items: terms)),
    },
    EVar(name: name, span: _) => match lookupBinding(name: name, context: context) {
      Some(binding) => Ok(binding.term),
      None => match resolveConstructor(name: name, loaded: loaded, entryModules: entryModules) {
        Err(message) => Err(message),
        Ok(reference) => match constructorFields(ctor: reference.decl) {
          [] => Ok(TermConstructor(path: reference.path, typeName: reference.typeName, name: reference.name, fields: [])),
          _ => Err(VerifyError(message: "payload constructor `" + name + "` requires an explicit call")),
        },
      },
    },
    ECall(callee: callee, args: args, span: _) => match listPrimitiveForCall(callee: callee, loaded: loaded) {
      Some(primitive) => match callArguments(params: primitive.params, args: args,) {
        Err(message) => Err(message),
        Ok(arguments) => match evalExprList(expressions: arguments, loaded: loaded, context: context, entryModules: entryModules, fuel: match fuel - 1 { Ok(v) => v, Err(_) => 0 }) {
          Err(message) => Err(message),
          Ok(terms) => evalListPrimitive(
            foreign: primitive.foreign,
            arguments: terms,
            fuel: match fuel - 1 { Ok(v) => v, Err(_) => 0 },
          ),
        },
      },
      None => match resolveFunction(callee: callee, loaded: loaded, entryModules: entryModules) {
        Ok(reference) => match reference.decl {
          DFunction(name: _, generics: generics, params: params, ret: _, body: _, exported: _, isAsync: _, span: _) => match callArguments(params: params, args: args,) {
            Err(message) => Err(message),
            Ok(arguments) => match inferGenericSubstitution(
              generics: generics,
              params: params,
              arguments: arguments,
              loaded: loaded,
              context: context,
              entryModules: entryModules,
            ) {
              Err(message) => Err(message),
              Ok(substitution) => match evalExprList(expressions: arguments, loaded: loaded, context: context, entryModules: entryModules, fuel: match fuel - 1 { Ok(v) => v, Err(_) => 0 }) {
                Err(message) => Err(message),
                Ok(argumentsAsTerms) => evalFunctionCall(
                  reference: reference,
                  values: argumentsAsTerms,
                  substitution: substitution,
                  entryModules: entryModules,
                  fuel: match fuel - 1 { Ok(v) => v, Err(_) => 0 },
                ),
              },
            },
          },
          _ => Err(VerifyError(message: "resolved call is not an ordinary source function")),
        },
        Err(_) => match resolveConstructorCall(callee: callee, loaded: loaded, entryModules: entryModules) {
          Err(message) => Err(message),
          Ok(reference) => match constructorCallArguments(ctor: reference.decl, args: args,) {
            Err(message) => Err(message),
            Ok(arguments) => match evalExprList(expressions: arguments, loaded: loaded, context: context, entryModules: entryModules, fuel: match fuel - 1 { Ok(v) => v, Err(_) => 0 }) {
              Err(message) => Err(message),
              Ok(fields) => Ok(TermConstructor(path: reference.path, typeName: reference.typeName, name: reference.name, fields: fields)),
            },
          },
        },
      },
    },
    EField(base: base, name: field, span: _) => match evalExpr(e: base, loaded: loaded, context: context, entryModules: entryModules, fuel: match fuel - 1 { Ok(v) => v, Err(_) => 0 }) {
      Err(message) => Err(message),
      Ok(TermConstructor(path: path, typeName: typeName, name: ctorName, fields: fields)) => match fieldIndex(path: path, typeName: typeName, constructorName: ctorName, field: field, entryModules: entryModules) {
        None => Err(VerifyError(message: "field `" + field + "` is not present in constructor `" + ctorName + "`")),
        Some(index) => match termAt(index: index, terms: fields) {
          None => Err(VerifyError(message: "field layout for `" + typeName + "` did not match its constructor value")),
          Some(term) => Ok(term),
        },
      },
      Ok(base) => Ok(TermField(base: base, name: field)),
    },
    EReturn(inner: inner, span: _) => evalExpr(e: inner, loaded: loaded, context: context, entryModules: entryModules, fuel: fuel),
    EProduce(inner: inner, span: _) => evalExpr(e: inner, loaded: loaded, context: context, entryModules: entryModules, fuel: fuel),
    _ => Err(VerifyError(message: "expression is outside the proof evaluator")),
  }
}

function evalExprList(
  expressions: List<Expr>,
  loaded: LoadedModule,
  context: ProofContext,
  entryModules: List<LoadedModule>,
  fuel: Int,
): Result<List<Term>, VerifyError> {
  return match expressions {
    [] => Ok([]),
    [expression, ...rest] => match evalExpr(e: expression, loaded: loaded, context: context, entryModules: entryModules, fuel: fuel) {
      Err(message) => Err(message),
      Ok(term) => match evalExprList(expressions: rest, loaded: loaded, context: context, entryModules: entryModules, fuel: fuel) {
        Err(message) => Err(message),
        Ok(terms) => Ok(list.prepend(item: term, onto: terms)),
      },
    },
  }
}

function termListFromItems(items: List<Term>): Term {
  return match items {
    [] => TermListNil,
    [item, ...rest] => TermListCons(head: item, tail: termListFromItems(items: rest)),
  }
}

function evalListPrimitive(foreign: String, arguments: List<Term>, fuel: Int): Result<Term, VerifyError> {
  return match foreign {
    "prepend" => match arguments {
      [item, onto] => Ok(TermListCons(head: item, tail: onto)),
      _ => Err(VerifyError(message: "specified List prepend arity mismatch")),
    },
    "append" => match arguments {
      [item, onto] => listSnocTerm(item: item, base: onto, fuel: fuel),
      _ => Err(VerifyError(message: "specified List append arity mismatch")),
    },
    "length" => match arguments {
      [of] => match concreteTermListLength(term: of, length: 0) {
        Some(value) => Ok(TermInt(value: value)),
        None => Err(VerifyError(message: "List length of a symbolic term is outside the proof evaluator")),
      },
      _ => Err(VerifyError(message: "specified List length arity mismatch")),
    },
    _ => Err(VerifyError(message: "unknown specified List primitive")),
  }
}

function listSnocTerm(item: Term, base: Term, fuel: Int): Result<Term, VerifyError> {
  return if (fuel <= 0) {
    produce Err(VerifyError(message: "List append normalization resource limit reached; not proved"))
  } else {
    produce match base {
      TermListNil => Ok(TermListCons(head: item, tail: TermListNil)),
      TermListCons(head: head, tail: tail) => match listSnocTerm(
        item: item,
        base: tail,
        fuel: match fuel - 1 { Ok(v) => v, Err(_) => 0 },
      ) {
        Err(message) => Err(message),
        Ok(result) => Ok(TermListCons(head: head, tail: result)),
      },
      _ => Ok(TermListSnoc(item: item, base: base)),
    }
  }
}

function concreteTermListLength(term: Term, length: Int): Option<Int> {
  return match term {
    TermListNil => Some(length),
    TermListCons(head: _, tail: tail) => concreteTermListLength(term: tail, length: match length + 1 { Ok(next) => next, Err(_) => length }),
    TermListSnoc(item: _, base: base) => concreteTermListLength(term: base, length: match length + 1 { Ok(next) => next, Err(_) => length }),
    _ => None,
  }
}

function evalFunctionCall(
  reference: FunctionRef,
  values: List<Term>,
  substitution: List<TypeSubstitution>,
  entryModules: List<LoadedModule>,
  fuel: Int,
): Result<Term, VerifyError> {
  return if (fuel <= 0) {
    produce Err(VerifyError(message: "definition reduction resource limit reached; not proved"))
  } else {
      produce match reference.decl {
      DFunction(name: name, generics: _, params: params, ret: _, body: body, exported: _, isAsync: No, span: _) => match contextForValues(params: substituteParams(params: params, substitution: substitution), values: values) {
        None => Err(VerifyError(message: "call argument count does not match source definition `" + name + "`")),
        Some(context) => match functionBodyExpression(body: body) {
          None => Err(VerifyError(message: "function `" + reference.path + "#" + name + "` has unsupported body shape")),
          Some(expression) => evalFunctionBody(
            expression: unwrapTail(expression: expression),
            reference: reference,
            values: values,
            context: context,
            entryModules: entryModules,
            fuel: match fuel - 1 { Ok(v) => v, Err(_) => 0 },
          ),
        },
      },
      _ => Err(VerifyError(message: "function is not eligible for definition reduction")),
    }
  }
}

function evalFunctionBody(
  expression: Expr,
  reference: FunctionRef,
  values: List<Term>,
  context: ProofContext,
  entryModules: List<LoadedModule>,
  fuel: Int,
): Result<Term, VerifyError> {
  return match expression {
    EMatch(scrut: scrut, arms: arms, span: _) => match evalExpr(
      e: scrut,
      loaded: reference.loaded,
      context: context,
      entryModules: entryModules,
      fuel: fuel,
    ) {
      Err(message) => Err(message),
      Ok(scrutTerm) => if (isStructuralMatchTerm(term: scrutTerm) == Yes) {
        produce match exprType(e: scrut, loaded: reference.loaded, context: context, entryModules: entryModules) {
          Err(message) => Err(message),
          Ok(scrutineeType) => evalMatchArms(
            term: scrutTerm,
            scrutineeType: scrutineeType,
            arms: arms,
            loaded: reference.loaded,
            context: context,
            entryModules: entryModules,
            fuel: fuel,
          ),
        }
      } else {
        produce match reference.decl {
          DFunction(name: name, generics: _, params: _, ret: _, body: _, exported: _, isAsync: _, span: _) =>
            Ok(TermCall(path: reference.path, name: name, args: values)),
          _ => Err(VerifyError(message: "invalid function reference")),
        }
      },
    },
    _ => evalExpr(e: expression, loaded: reference.loaded, context: context, entryModules: entryModules, fuel: fuel),
  }
}

function isStructuralMatchTerm(term: Term): Pred {
  return match term {
    TermConstructor(path: _, typeName: _, name: _, fields: _) => Yes,
    TermListNil => Yes,
    TermListCons(head: _, tail: _) => Yes,
    TermListSnoc(item: _, base: base) => listSnocPrefixKnown(base: base),
    _ => No,
  }
}

function listSnocPrefixKnown(base: Term): Pred {
  return match base {
    TermListNil => Yes,
    TermListCons(head: _, tail: _) => Yes,
    TermListSnoc(item: _, base: nested) => listSnocPrefixKnown(base: nested),
    _ => No,
  }
}

function evalMatchArms(term: Term, scrutineeType: TypeExpr, arms: List<MatchArm>, loaded: LoadedModule, context: ProofContext, entryModules: List<LoadedModule>, fuel: Int): Result<Term, VerifyError> {
  return match arms {
    [] => Err(VerifyError(message: "exhaustive source match has no arm for the reduced constructor")),
    [arm, ...rest] => match arm.guard {
      Some(_) => Err(VerifyError(message: "guarded source match is outside the proof evaluator")),
      None => match matchTermPattern(pat: arm.pattern, term: term, scrutineeType: scrutineeType, loaded: loaded, entryModules: entryModules, context: context) {
        Err(error) => Err(error),
        Ok(None) => evalMatchArms(term: term, scrutineeType: scrutineeType, arms: rest, loaded: loaded, context: context, entryModules: entryModules, fuel: fuel),
        Ok(Some(branchContext)) => evalExpr(e: unwrapTail(expression: arm.body), loaded: loaded, context: branchContext, entryModules: entryModules, fuel: fuel),
      },
    },
  }
}

function matchTermPattern(
  pat: Pattern,
  term: Term,
  scrutineeType: TypeExpr,
  loaded: LoadedModule,
  entryModules: List<LoadedModule>,
  context: ProofContext,
): Result<Option<ProofContext>, VerifyError> {
  return match pat {
    PWild => Ok(Some(context)),
    PBind(name: name, linear: Unrestricted) => Ok(Some(bindValue(context: context, name: name, term: term, ty: TEHole, descendantOf: None))),
    PCtor(name: ctorName, args: args) => {
      let reference = try resolvePatternConstructor(name: ctorName, loaded: loaded, entryModules: entryModules)
      let patterns = try proofPatternArguments(args: args, ctor: reference.decl)
      // A prelude `Some` payload has the scrutinee's instantiated item type.
      let fieldTypes = match scrutineeType {
        TENamed(name: "Option", args: [item], linear: Unrestricted) => if (isBuiltinOptionConstructor(reference: reference, name: "Some") == Yes) {
          produce [item]
        } else {
          produce constructorFields(ctor: reference.decl)
        },
        _ => constructorFields(ctor: reference.decl),
      }
      produce match term {
          TermConstructor(path: path, typeName: typeName, name: name, fields: fields) => if (
            path == reference.path && typeName == reference.typeName && name == reference.name
          ) {
            produce match bindPatternFields(patterns: patterns, fields: fields, types: fieldTypes, context: context) {
              Err(message) => Err(message),
              Ok(next) => Ok(Some(next)),
            }
          } else {
            produce Ok(None)
          },
          _ => Ok(None),
      }
    },
    PList(items: [], rest: None) => match term {
      TermListNil => Ok(Some(context)),
      TermListSnoc(item: _, base: _) => Ok(None),
      _ => Ok(None),
    },
    PList(items: [headPattern], rest: restName) => match term {
      TermListCons(head: head, tail: tail) => match scrutineeType {
        TENamed(name: "List", args: [itemType], linear: Unrestricted) => match bindListPattern(
          headPattern: headPattern,
          head: head,
          restName: restName,
          tail: tail,
          itemType: itemType,
          listType: scrutineeType,
          context: context,
        ) {
          Err(message) => Err(message),
          Ok(next) => if (restName == None) {
            produce match tail { TermListNil => Ok(Some(next)), _ => Ok(None) }
          } else {
            produce Ok(Some(next))
          },
        },
        _ => Err(VerifyError(message: "List pattern scrutinee has a non-List proof type")),
      },
      TermListSnoc(item: item, base: base) => match scrutineeType {
        TENamed(name: "List", args: [itemType], linear: Unrestricted) => match base {
          TermListNil => match bindListPattern(
            headPattern: headPattern,
            head: item,
            restName: restName,
            tail: TermListNil,
            itemType: itemType,
            listType: scrutineeType,
            context: context,
          ) {
            Err(message) => Err(message),
            Ok(next) => Ok(Some(next)),
          },
          TermListCons(head: baseHead, tail: baseTail) => match bindListPattern(
            headPattern: headPattern,
            head: baseHead,
            restName: restName,
            tail: TermListSnoc(item: item, base: baseTail),
            itemType: itemType,
            listType: scrutineeType,
            context: context,
          ) {
            Err(message) => Err(message),
            Ok(next) => if (restName == None) { produce Ok(None) } else { produce Ok(Some(next)) },
          },
          _ => Err(VerifyError(message: "cannot destructure a List append over a symbolic base")),
        },
        _ => Err(VerifyError(message: "List pattern scrutinee has a non-List proof type")),
      },
      _ => Ok(None),
    },
    _ => Err(VerifyError(message: "pattern is outside the proof evaluator")),
  }
}

function bindListPattern(
  headPattern: Pattern,
  head: Term,
  restName: Option<String>,
  tail: Term,
  itemType: TypeExpr,
  listType: TypeExpr,
  context: ProofContext,
): Result<ProofContext, VerifyError> {
  let withHead = match headPattern {
    PWild => Ok(context),
    PBind(name: name, linear: Unrestricted) => if (name == "_") {
      produce Ok(context)
    } else if (lookupBinding(name: name, context: context) != None) {
      produce Err(VerifyError(message: "source list pattern binder shadows an existing value"))
    } else {
      produce Ok(bindValue(context: context, name: name, term: head, ty: itemType, descendantOf: None))
    },
    _ => Err(VerifyError(message: "nested List patterns are outside the proof evaluator")),
  }
  return match withHead {
    Err(message) => Err(message),
    Ok(next) => match restName {
      None => Ok(next),
      Some("_") => Ok(next),
      Some(name) => if (lookupBinding(name: name, context: next) != None) {
        produce Err(VerifyError(message: "source List tail binder shadows an existing value"))
      } else {
        produce Ok(bindValue(context: next, name: name, term: tail, ty: listType, descendantOf: None))
      },
    },
  }
}

function bindPatternFields(
  patterns: List<Pattern>,
  fields: List<Term>,
  types: List<TypeExpr>,
  context: ProofContext,
): Result<ProofContext, VerifyError> {
  return match patterns {
    [] => match fields { [] => match types { [] => Ok(context), _ => Err(VerifyError(message: "constructor field type arity mismatch")) }, _ => Err(VerifyError(message: "constructor field arity mismatch")) },
    [pat, ...restPatterns] => match fields {
      [] => Err(VerifyError(message: "constructor value field arity mismatch")),
      [field, ...restFields] => match types {
        [] => Err(VerifyError(message: "constructor field type arity mismatch")),
        [ty, ...restTypes] => match pat {
          PWild => bindPatternFields(patterns: restPatterns, fields: restFields, types: restTypes, context: context),
          PBind(name: name, linear: Unrestricted) => bindPatternFields(
            patterns: restPatterns,
            fields: restFields,
            types: restTypes,
            context: bindValue(context: context, name: name, term: field, ty: ty, descendantOf: None),
          ),
          _ => Err(VerifyError(message: "nested constructor pattern is outside the proof evaluator")),
        },
      },
    },
  }
}

function resolveLawCall(
  call: Expr,
  loaded: LoadedModule,
  laws: List<Law>,
  proofModules: List<LoadedModule>,
): Result<Law, VerifyError> {
  return match call {
    ECall(callee: callee, args: _, span: _) => match callee {
      EVar(name: name, span: _) => match findLawById(id: loaded.path + "#" + name, laws: laws) {
        None => Err(VerifyError(message: "unknown law `" + name + "` in `" + loaded.path + "`")),
        Some(law) => Ok(law),
      },
      EField(base: EVar(name: alias, span: _), name: name, span: _) => match importAliasPath(alias: alias, loaded: loaded) {
        None => Err(VerifyError(message: "unknown law module alias `" + alias + "`")),
        Some(path) => if (findLoaded(path: path, modules: proofModules) == None) {
          produce Err(VerifyError(message: "law module `" + path + "` is not imported by the proof graph"))
        } else {
          produce match findLawById(id: path + "#" + name, laws: laws) {
            None => Err(VerifyError(message: "unknown law `" + path + "#" + name + "`")),
            Some(law) => Ok(law),
          }
        },
      },
      _ => Err(VerifyError(message: "law use must call a directly named law")),
    },
    _ => Err(VerifyError(message: "proof evidence must call a named law")),
  }
}

function lawCallArguments(
  call: Expr,
  law: Law,
  caller: LoadedModule,
  context: ProofContext,
  entryModules: List<LoadedModule>,
  typeModules: List<LoadedModule>,
  backend: ProofBackend,
  cache: ProofCache,
): Result<CheckedValue<List<InstantiatedArgument>>, VerifyError> {
  return match call {
    ECall(callee: _, args: args, span: _) => match callArguments(
      params: law.params,
      args: args,
    ) {
      Err(message) => Err(message),
      Ok(arguments) => match checkLawActuals(
        params: law.params,
        expressions: arguments,
        caller: caller,
        lawPath: law.path,
        context: context,
        entryModules: entryModules,
        typeModules: typeModules,
        backend: backend,
        cache: cache,
      ) {
        Err(message) => Err(message),
        Ok(next) => match evalInstantiatedArguments(
          expressions: arguments,
          loaded: caller,
          context: context,
          entryModules: entryModules,
          fuel: 128,
        ) {
          Err(message) => Err(message),
          Ok(values) => Ok(CheckedValue(value: values, cache: next)),
        },
      },
    },
    _ => Err(VerifyError(message: "law evidence is not a call")),
  }
}

function checkLawActuals(
  params: List<Param>,
  expressions: List<Expr>,
  caller: LoadedModule,
  lawPath: String,
  context: ProofContext,
  entryModules: List<LoadedModule>,
  typeModules: List<LoadedModule>,
  backend: ProofBackend,
  cache: ProofCache,
): Result<ProofCache, VerifyError> {
  return match params {
    [] => match expressions { [] => Ok(cache), _ => Err(VerifyError(message: "law call has extra arguments")) },
    [param, ...restParams] => match expressions {
      [] => Err(VerifyError(message: "law call is missing argument `" + param.name + "`")),
      [expression, ...restExpressions] => {
        let actualType = exprTypeForExpected(
          e: expression,
          expected: param.ty,
          loaded: caller,
          context: context,
          entryModules: typeModules,
        )
        produce match actualType {
          Err(message) => Err(VerifyError(message: "argument `" + param.name + "`: " + message.message)),
          Ok(ty) => match sameType(left: ty, leftPath: caller.path, right: param.ty, rightPath: lawPath, entryModules: typeModules) {
            Err(message) => Err(message),
            Ok(No) => Err(VerifyError(message: "argument `" + param.name + "` has the wrong resolved type")),
            Ok(Yes) => match eligibleExpr(e: expression, loaded: caller, context: context, entryModules: entryModules, current: None, active: [], backend: backend, cache: cache) {
              Err(message) => Err(VerifyError(message: "argument `" + param.name + "`: " + message.message)),
              Ok(next) => checkLawActuals(params: restParams, expressions: restExpressions, caller: caller, lawPath: lawPath, context: context, entryModules: entryModules, typeModules: typeModules, backend: backend, cache: next),
            },
          },
        }
      },
    },
  }
}

function exprTypeForExpected(
  e: Expr,
  expected: TypeExpr,
  loaded: LoadedModule,
  context: ProofContext,
  entryModules: List<LoadedModule>,
): Result<TypeExpr, VerifyError> {
  return match e {
    EList(items: [], span: _) => match expected {
      TENamed(name: "List", args: [_], linear: Unrestricted) => Ok(expected),
      _ => Err(VerifyError(message: "empty List literal has no matching List parameter type")),
    },
    _ => exprType(e: e, loaded: loaded, context: context, entryModules: entryModules),
  }
}

function recursiveCallChoice(
  values: List<InstantiatedArgument>,
  law: Law,
  context: ProofContext,
  proof: Proof,
  fixed: Option<RecursiveChoice>,
  entryModules: List<LoadedModule>,
): Result<Option<RecursiveChoice>, VerifyError> {
  return match fixed {
    Some(choice) => if (descendantArgumentAt(
      index: choice.index,
      params: law.params,
      expressions: instantiationExpressions(value: values),
      context: context,
      expectedRoot: choice.name,
      entryModules: entryModules,
      path: proof.path,
    ) == Yes) {
      produce Ok(Some(choice))
    } else {
      produce Err(VerifyError(message: "recursive proof call does not decrease the fixed parameter `" + choice.name + "`"))
    },
    None => match findDescendantArgument(
      index: 0,
      params: law.params,
      expressions: instantiationExpressions(value: values),
      context: context,
      entryModules: entryModules,
      path: proof.path,
    ) {
      None => Err(VerifyError(message: "recursive proof call must pass a strict constructor subpart of one fixed law parameter")),
      Some(choice) => Ok(Some(choice)),
    },
  }
}

function findDescendantArgument(
  index: Int,
  params: List<Param>,
  expressions: List<Expr>,
  context: ProofContext,
  entryModules: List<LoadedModule>,
  path: String,
): Option<RecursiveChoice> {
  return match params {
    [] => None,
    [param, ...rest] => match exprAt(index: 0, values: expressions) {
      None => None,
      Some(expression) => {
        let isDescendant = match expression {
          EVar(name: name, span: _) => match lookupBinding(name: name, context: context) {
            Some(binding) => binding.descendantOf == Some(param.name)
              && sameType(left: binding.ty, leftPath: path, right: param.ty, rightPath: path, entryModules: entryModules) == Ok(Yes),
            None => false,
          },
          _ => false,
        }
        produce if (isDescendant) {
          produce Some(RecursiveChoice(index: index, name: param.name))
        } else {
          produce findDescendantArgument(index: match index + 1 { Ok(v) => v, Err(_) => index }, params: rest, expressions: tailExprs(values: expressions), context: context, entryModules: entryModules, path: path)
        }
      },
    },
  }
}

function tailExprs(values: List<Expr>): List<Expr> {
  return match values { [] => [], [_, ...rest] => rest }
}

function descendantArgumentAt(
  index: Int,
  params: List<Param>,
  expressions: List<Expr>,
  context: ProofContext,
  expectedRoot: String,
  entryModules: List<LoadedModule>,
  path: String,
): Pred {
  return match paramAt(index: index, params: params) {
    None => No,
    Some(param) => if (param.name != expectedRoot) {
      produce No
    } else {
      produce match exprAt(index: index, values: expressions) {
        None => No,
        Some(EVar(name: name, span: _)) => match lookupBinding(name: name, context: context) {
          Some(binding) => match binding.descendantOf {
            Some(root) => if (root == expectedRoot) {
              produce match sameType(left: binding.ty, leftPath: path, right: param.ty, rightPath: path, entryModules: entryModules) {
                Ok(Yes) => Yes,
                _ => No,
              }
            } else { produce No },
            None => No,
          },
          None => No,
        },
        Some(_) => No,
      }
    },
  }
}

function paramAt(index: Int, params: List<Param>): Option<Param> {
  return match params {
    [] => None,
    [param, ...rest] => if (index == 0) { produce Some(param) } else { produce paramAt(index: match index - 1 { Ok(v) => v, Err(_) => 0 }, params: rest) },
  }
}

function constructorCallArguments(ctor: Ctor, args: List<LabeledValue<Expr>>): Result<List<Expr>, VerifyError> {
  let names = match ctor { CtorNullary(name: _) => [], CtorPayload(name: _, ty: _) => [""], CtorShape(name: _, fields: fields) => ctorFieldNames(fields: fields) }
  return orderConstructorArguments(names: names, args: args)
}

function ctorFieldNames(fields: List<CtorField>): List<String> {
  return match fields {
    [] => [],
    [field, ...rest] => list.prepend(item: field.name, onto: ctorFieldNames(fields: rest)),
  }
}

function orderConstructorArguments(names: List<String>, args: List<LabeledValue<Expr>>): Result<List<Expr>, VerifyError> {
  return match names {
    [] => match args { [] => Ok([]), _ => Err(VerifyError(message: "constructor argument arity mismatch")) },
    [name, ...rest] => match findArgument(param: name, args: args) {
      None => if (name == "") { produce match args { [argument] => Ok([argument.value]), _ => Err(VerifyError(message: "invalid constructor arguments")) } } else { produce Err(VerifyError(message: "constructor is missing field `" + name + "`")) },
      Some(value) => match removeArgument(param: name, args: args) {
        None => Err(VerifyError(message: "constructor argument mapping failed")),
        Some(remaining) => match orderConstructorArguments(names: rest, args: remaining) { Err(error) => Err(error), Ok(ordered) => Ok(list.prepend(item: value, onto: ordered)) },
      },
    },
  }
}

function checkProofStep(
  step: ProofStep,
  law: Law,
  proof: Proof,
  goalLeft: Term,
  goalRight: Term,
  context: ProofContext,
  laws: List<Law>,
  proofs: List<Proof>,
  entryModules: List<LoadedModule>,
  lawModules: List<LoadedModule>,
  proofModules: List<LoadedModule>,
  active: List<String>,
  cache: ProofCache,
  fixed: Option<RecursiveChoice>,
): Result<ProofStepChecked, ProofStepFailure> {
  return match step {
    ProofDefinition(span: span) => if (termEqual(left: goalLeft, right: goalRight) == Yes) {
      produce Ok(ProofStepChecked(
        cache: cache,
        fixed: fixed,
        feedback: [proofGoalFeedback(
          law: law,
          proof: proof,
          span: span,
          context: context,
          expectedLeft: goalLeft,
          expectedRight: goalRight,
        )],
      ))
    } else {
      produce Err(proofStepFailure(
        law: law,
        proof: proof,
        span: span,
        context: context,
        message: "definition reduction does not establish the current equality",
        expected: Some(feedbackEquality(left: goalLeft, right: goalRight)),
        established: None,
      ))
    },
    ProofUse(call: call, span: span) => match deriveLawCall(
      call: call,
      currentLaw: law,
      proof: proof,
      context: context,
      laws: laws,
      proofs: proofs,
      entryModules: entryModules,
      lawModules: lawModules,
      proofModules: proofModules,
      active: active,
      cache: cache,
      fixed: fixed,
    ) {
      Err(message) => Err(proofStepFailure(
        law: law,
        proof: proof,
        span: span,
        context: context,
        message: message.message,
        expected: Some(feedbackEquality(left: goalLeft, right: goalRight)),
        established: None,
      )),
      Ok(derived) => produce if (equalitiesEqual(actual: derived, left: goalLeft, right: goalRight) == Yes) {
        produce Ok(ProofStepChecked(
          cache: derived.cache,
          fixed: derived.choice,
          feedback: [proofGoalFeedback(
            law: law,
            proof: proof,
            span: span,
            context: context,
            expectedLeft: goalLeft,
            expectedRight: goalRight,
          )],
        ))
      } else {
        produce Err(proofStepFailure(
          law: law,
          proof: proof,
          span: span,
          context: context,
          message: "named law establishes a different equality",
          expected: Some(feedbackEquality(left: goalLeft, right: goalRight)),
          established: Some(feedbackEquality(left: derived.left, right: derived.right)),
        ))
      },
    },
    ProofCongruence(using: using, span: span) => match deriveLawCall(
      call: using,
      currentLaw: law,
      proof: proof,
      context: context,
      laws: laws,
      proofs: proofs,
      entryModules: entryModules,
      lawModules: lawModules,
      proofModules: proofModules,
      active: active,
      cache: cache,
      fixed: fixed,
    ) {
      Err(message) => Err(proofStepFailure(
        law: law,
        proof: proof,
        span: span,
        context: context,
        message: message.message,
        expected: Some(feedbackEquality(left: goalLeft, right: goalRight)),
        established: None,
      )),
      Ok(derived) => produce if (congruentEquality(
        left: goalLeft,
        right: goalRight,
        evidenceLeft: derived.left,
        evidenceRight: derived.right,
      ) == Yes) {
        produce Ok(ProofStepChecked(
          cache: derived.cache,
          fixed: derived.choice,
          feedback: [proofGoalFeedback(
            law: law,
            proof: proof,
            span: span,
            context: context,
            expectedLeft: goalLeft,
            expectedRight: goalRight,
          )],
        ))
      } else {
        produce Err(proofStepFailure(
          law: law,
          proof: proof,
          span: span,
          context: context,
          message: "the supplied equality does not rewrite one argument of the same eligible call",
          expected: Some(feedbackEquality(left: goalLeft, right: goalRight)),
          established: Some(feedbackEquality(left: derived.left, right: derived.right)),
        ))
      },
    },
    ProofMatch(scrut: scrut, arms: arms, span: span) => {
      let scrutinee = match scrut {
        EVar(name: name, span: _) => Some(name),
        _ => None,
      }
      produce match scrutinee {
        None => Err(proofStepFailure(
          law: law,
          proof: proof,
          span: span,
          context: context,
          message: "proof match must split a named value",
          expected: Some(feedbackEquality(left: goalLeft, right: goalRight)),
          established: None,
        )),
        Some(name) => match lookupBinding(name: name, context: context) {
          None => Err(proofStepFailure(
            law: law,
            proof: proof,
            span: span,
            context: context,
            message: "proof match value is not a law parameter or constructor field",
            expected: Some(feedbackEquality(left: goalLeft, right: goalRight)),
            established: None,
          )),
          Some(binding) => if (isSymbolicVariable(term: binding.term) == No) {
            // Re-splitting a refined value would rebind it and reuse the
            // first split's field symbols for unrelated constructor fields.
            produce Err(proofStepFailure(
              law: law,
              proof: proof,
              span: span,
              context: context,
              message: "proof match value `" + name + "` was already split by an enclosing proof match; match each value at most once",
              expected: Some(feedbackEquality(left: goalLeft, right: goalRight)),
              established: None,
            ))
          } else {
            produce match constructorsOfType(ty: binding.ty, path: proof.path, entryModules: proofModules) {
              Err(message) => Err(proofStepFailure(
                law: law,
                proof: proof,
                span: span,
                context: context,
                message: message.message,
                expected: Some(feedbackEquality(left: goalLeft, right: goalRight)),
                established: None,
              )),
              Ok(constructors) => match validateProofArms(
                arms: arms,
                constructors: constructors,
                loaded: proof.loaded,
                entryModules: entryModules,
              ) {
                Err(message) => Err(proofStepFailure(
                  law: law,
                  proof: proof,
                  span: span,
                  context: context,
                  message: message.message,
                  expected: Some(feedbackEquality(left: goalLeft, right: goalRight)),
                  established: None,
                )),
                Ok(_) => match checkProofArms(
                  arms: arms,
                  constructors: constructors,
                  law: law,
                  proof: proof,
                  context: context,
                  laws: laws,
                  proofs: proofs,
                  entryModules: entryModules,
                  lawModules: lawModules,
                  proofModules: proofModules,
                  active: active,
                  cache: cache,
                  fixed: fixed,
                  scrutineeName: name,
                ) {
                  Err(message) => Err(message),
                  Ok(checkedArms) => Ok(ProofStepChecked(
                    cache: checkedArms.cache,
                    fixed: checkedArms.fixed,
                    feedback: appendProofFeedback(
                      left: [proofGoalFeedback(
                        law: law,
                        proof: proof,
                        span: span,
                        context: context,
                        expectedLeft: goalLeft,
                        expectedRight: goalRight,
                      )],
                      right: checkedArms.feedback,
                    ),
                  )),
                },
              },
            }
          },
        },
      }
    },
    ProofCalc(start: start, steps: steps, span: span) => match lawGoal(law: law, context: context, entryModules: entryModules, fuel: 4096) {
      Err(message) => Err(proofStepFailure(
        law: law,
        proof: proof,
        span: span,
        context: context,
        message: message.message,
        expected: Some(feedbackEquality(left: goalLeft, right: goalRight)),
        established: None,
      )),
      Ok(goal) => match checkCalc(
        start: start,
        steps: steps,
        span: span,
        expectedLeft: goal.left,
        expectedRight: goal.right,
        law: law,
        proof: proof,
        context: context,
        laws: laws,
        proofs: proofs,
        entryModules: entryModules,
        lawModules: lawModules,
        proofModules: proofModules,
        active: active,
        cache: cache,
        fixed: fixed,
      ) {
        Err(message) => Err(message),
        Ok(checkedCalc) => Ok(ProofStepChecked(
          cache: checkedCalc.cache,
          fixed: checkedCalc.fixed,
          feedback: appendProofFeedback(
            left: [proofGoalFeedback(
              law: law,
              proof: proof,
              span: span,
              context: context,
              expectedLeft: goal.left,
              expectedRight: goal.right,
            )],
            right: checkedCalc.feedback,
          ),
        )),
      },
    },
  }
}

function isSymbolicVariable(term: Term): Pred {
  return match term {
    TermVar(name: _) => Yes,
    _ => No,
  }
}

type DerivedEquality = DerivedEquality(left: Term, right: Term, choice: Option<RecursiveChoice>, cache: ProofCache)
type BuiltFields = BuiltFields(context: ProofContext, terms: List<Term>)
type ProofArmCase = ProofArmCase(name: String, fields: List<LabeledValue<Pattern>>)

function congruentEquality(left: Term, right: Term, evidenceLeft: Term, evidenceRight: Term): Pred {
  return match left {
    TermCall(path: leftPath, name: leftName, args: leftArgs) => match right {
      TermCall(path: rightPath, name: rightName, args: rightArgs) => if (
        leftPath == rightPath && leftName == rightName
      ) {
        produce congruentArguments(
          left: leftArgs,
          right: rightArgs,
          evidenceLeft: evidenceLeft,
          evidenceRight: evidenceRight,
          foundDifference: No,
        )
      } else {
        produce No
      },
      _ => No,
    },
    TermConstructor(path: leftPath, typeName: leftType, name: leftName, fields: leftFields) => match right {
      TermConstructor(path: rightPath, typeName: rightType, name: rightName, fields: rightFields) => if (
        leftPath == rightPath && leftType == rightType && leftName == rightName
      ) {
        produce congruentArguments(
          left: leftFields,
          right: rightFields,
          evidenceLeft: evidenceLeft,
          evidenceRight: evidenceRight,
          foundDifference: No,
        )
      } else {
        produce No
      },
      _ => No,
    },
    TermListCons(head: leftHead, tail: leftTail) => match right {
      TermListCons(head: rightHead, tail: rightTail) => congruentArguments(
        left: [leftHead, leftTail],
        right: [rightHead, rightTail],
        evidenceLeft: evidenceLeft,
        evidenceRight: evidenceRight,
        foundDifference: No,
      ),
      _ => No,
    },
    TermListSnoc(item: leftItem, base: leftBase) => match right {
      TermListSnoc(item: rightItem, base: rightBase) => congruentArguments(
        left: [leftItem, leftBase],
        right: [rightItem, rightBase],
        evidenceLeft: evidenceLeft,
        evidenceRight: evidenceRight,
        foundDifference: No,
      ),
      _ => No,
    },
    TermField(base: leftBase, name: leftName) => match right {
      TermField(base: rightBase, name: rightName) => if (leftName == rightName) {
        produce congruentArguments(
          left: [leftBase],
          right: [rightBase],
          evidenceLeft: evidenceLeft,
          evidenceRight: evidenceRight,
          foundDifference: No,
        )
      } else {
        produce No
      },
      _ => No,
    },
    _ => No,
  }
}

function congruentArguments(
  left: List<Term>,
  right: List<Term>,
  evidenceLeft: Term,
  evidenceRight: Term,
  foundDifference: Pred,
): Pred {
  return match left {
    [] => match right {
      [] => foundDifference,
      _ => No,
    },
    [first, ...rest] => match right {
      [] => No,
      [other, ...tail] => if (termEqual(left: first, right: other) == Yes) {
        produce congruentArguments(left: rest, right: tail, evidenceLeft: evidenceLeft, evidenceRight: evidenceRight, foundDifference: foundDifference)
      } else if (foundDifference == Yes
        || termEqual(left: first, right: evidenceLeft) == No
        || termEqual(left: other, right: evidenceRight) == No) {
        produce No
      } else {
        produce congruentArguments(left: rest, right: tail, evidenceLeft: evidenceLeft, evidenceRight: evidenceRight, foundDifference: Yes)
      },
    },
  }
}

function validateProofArms(
  arms: List<ProofArm>,
  constructors: List<ConstructorRef>,
  loaded: LoadedModule,
  entryModules: List<LoadedModule>,
): Result<Bool, VerifyError> {
  return validateProofArmsGo(arms: arms, constructors: constructors, loaded: loaded, entryModules: entryModules, seen: [])
}

function validateProofArmsGo(
  arms: List<ProofArm>,
  constructors: List<ConstructorRef>,
  loaded: LoadedModule,
  entryModules: List<LoadedModule>,
  seen: List<String>,
): Result<Bool, VerifyError> {
  return match arms {
    [] => if (allConstructorsSeen(constructors: constructors, seen: seen) == Yes) {
      produce Ok(true)
    } else {
      produce Err(VerifyError(message: "proof match is not exhaustive over every ADT constructor"))
    },
    [arm, ...rest] => match proofArmCase(pattern: arm.pattern) {
      None => Err(VerifyError(message: "proof matches must name every constructor explicitly; wildcard arms are not accepted")),
      Some(armCase) => match resolveProofArmConstructor(
        pattern: arm.pattern,
        armCase: armCase,
        constructors: constructors,
        loaded: loaded,
        entryModules: entryModules,
      ) {
        Err(message) => Err(message),
        Ok(reference) => {
          let key = reference.path + "#" + reference.typeName + "#" + reference.name
          let member = constructorRefPresent(reference: reference, constructors: constructors)
          let arity = match proofPatternArguments(args: armCase.fields, ctor: reference.decl) {
            Err(error) => Some(error.message),
            Ok(patterns) => patternArityError(patterns: patterns, fields: constructorFields(ctor: reference.decl)),
          }
          produce if (member == No) {
            produce Err(VerifyError(message: "proof arm constructor `" + armCase.name + "` does not belong to the scrutinee type"))
          } else if (containsString(values: seen, expected: key) == Yes) {
            produce Err(VerifyError(message: "duplicate proof arm for constructor `" + armCase.name + "`"))
          } else {
            produce match arity {
              Some(message) => Err(VerifyError(message: message)),
              None => validateProofArmsGo(
                arms: rest,
                constructors: constructors,
                loaded: loaded,
                entryModules: entryModules,
                seen: list.prepend(item: key, onto: seen),
              ),
            }
          }
        },
      },
    },
  }
}

function proofArmCase(pattern: Pattern): Option<ProofArmCase> {
  return match pattern {
    PCtor(name: name, args: args) => Some(ProofArmCase(name: name, fields: args)),
    PList(items: [], rest: None) => Some(ProofArmCase(name: "Nil", fields: [])),
    PList(items: [head], rest: Some(tailName)) => Some(ProofArmCase(
      name: "Cons",
      fields: [LabeledValue(label: None, value: head), LabeledValue(label: None, value: if (tailName == "_") { produce PWild } else { produce PBind(name: tailName, linear: Unrestricted) })],
    )),
    _ => None,
  }
}

function resolveProofArmConstructor(
  pattern: Pattern,
  armCase: ProofArmCase,
  constructors: List<ConstructorRef>,
  loaded: LoadedModule,
  entryModules: List<LoadedModule>,
): Result<ConstructorRef, VerifyError> {
  return match pattern {
    // Prelude `None`/`Some` arms take the scrutinee's instantiated
    // constructors, so `Some(v)` binds `v` at the real payload type.
    PCtor(name: name, args: _) => if (name == "None" || name == "Some") {
      produce match builtinConstructorRef(typeName: "Option", name: name, constructors: constructors) {
        None => Err(VerifyError(message: "`" + name + "` proof arm requires an Option scrutinee")),
        Some(reference) => Ok(reference),
      }
    } else {
      produce resolveConstructor(name: name, loaded: loaded, entryModules: entryModules)
    },
    PList(items: _, rest: _) => match listConstructorRef(name: armCase.name, constructors: constructors) {
      None => Err(VerifyError(message: "List proof arm does not match a List scrutinee")),
      Some(reference) => Ok(reference),
    },
    _ => Err(VerifyError(message: "proof arm is not a constructor or supported List case")),
  }
}

function builtinConstructorRef(typeName: String, name: String, constructors: List<ConstructorRef>): Option<ConstructorRef> {
  return match constructors {
    [] => None,
    [reference, ...rest] => if (
      reference.path == builtinPath() && reference.typeName == typeName && reference.name == name
    ) { produce Some(reference) } else { produce builtinConstructorRef(typeName: typeName, name: name, constructors: rest) },
  }
}

function listConstructorRef(name: String, constructors: List<ConstructorRef>): Option<ConstructorRef> {
  return match constructors {
    [] => None,
    [reference, ...rest] => if (
      reference.path == "__uno_builtin" && reference.typeName == "List" && reference.name == name
    ) { produce Some(reference) } else { produce listConstructorRef(name: name, constructors: rest) },
  }
}

function constructorRefPresent(reference: ConstructorRef, constructors: List<ConstructorRef>): Pred {
  return match constructors {
    [] => No,
    [ctor, ...rest] => if (
      ctor.path == reference.path && ctor.typeName == reference.typeName && ctor.name == reference.name
    ) { produce Yes } else { produce constructorRefPresent(reference: reference, constructors: rest) },
  }
}

function allConstructorsSeen(constructors: List<ConstructorRef>, seen: List<String>): Pred {
  return match constructors {
    [] => Yes,
    [ctor, ...rest] => if (containsString(values: seen, expected: ctor.path + "#" + ctor.typeName + "#" + ctor.name) == No) {
      produce No
    } else {
      produce allConstructorsSeen(constructors: rest, seen: seen)
    },
  }
}

function checkProofArms(
  arms: List<ProofArm>,
  constructors: List<ConstructorRef>,
  law: Law,
  proof: Proof,
  context: ProofContext,
  laws: List<Law>,
  proofs: List<Proof>,
  entryModules: List<LoadedModule>,
  lawModules: List<LoadedModule>,
  proofModules: List<LoadedModule>,
  active: List<String>,
  cache: ProofCache,
  fixed: Option<RecursiveChoice>,
  scrutineeName: String,
): Result<ProofStepChecked, ProofStepFailure> {
  return match arms {
    [] => Ok(ProofStepChecked(fixed: fixed, feedback: [], cache: cache)),
    [arm, ...rest] => match proofArmCase(pattern: arm.pattern) {
      None => Err(proofStepFailure(
        law: law,
        proof: proof,
        span: arm.span,
        context: context,
        message: "proof match arm is not a constructor or supported List case",
        expected: None,
        established: None,
      )),
      Some(armCase) => match resolveProofArmConstructor(
        pattern: arm.pattern,
        armCase: armCase,
        constructors: constructors,
        loaded: proof.loaded,
        entryModules: entryModules,
      ) {
        Err(message) => Err(proofStepFailure(
          law: law,
          proof: proof,
          span: arm.span,
          context: context,
          message: message.message,
          expected: None,
          established: None,
        )),
        Ok(reference) => match proofBranchContext(
          name: scrutineeName,
          reference: reference,
          args: armCase.fields,
          context: context,
          entryModules: proofModules,
        ) {
          Err(message) => Err(proofStepFailure(
            law: law,
            proof: proof,
            span: arm.span,
            context: context,
            message: message.message,
            expected: None,
            established: None,
          )),
          Ok(branchContext) => match lawGoal(law: law, context: branchContext, entryModules: entryModules, fuel: 128) {
            Err(message) => Err(proofStepFailure(
              law: law,
              proof: proof,
              span: arm.span,
              context: branchContext,
              message: message.message,
              expected: None,
              established: None,
            )),
            Ok(goal) => match checkProofStep(
              step: arm.body,
              law: law,
              proof: proof,
              goalLeft: goal.left,
              goalRight: goal.right,
              context: branchContext,
              laws: laws,
              proofs: proofs,
              entryModules: entryModules,
              lawModules: lawModules,
              proofModules: proofModules,
              active: active,
              cache: cache,
              fixed: fixed,
            ) {
              Err(message) => Err(message),
              Ok(branchResult) => match mergeFixed(current: fixed, next: branchResult.fixed) {
                Err(message) => Err(prependStepFailureFeedback(
                  prefix: branchResult.feedback,
                  failure: proofStepFailure(
                    law: law,
                    proof: proof,
                    span: arm.span,
                    context: branchContext,
                    message: message.message,
                    expected: Some(feedbackEquality(left: goal.left, right: goal.right)),
                    established: None,
                  ),
                )),
                Ok(nextFixed) => match checkProofArms(
                  arms: rest,
                  constructors: constructors,
                  law: law,
                  proof: proof,
                  context: context,
                  laws: laws,
                  proofs: proofs,
                  entryModules: entryModules,
                  lawModules: lawModules,
                  proofModules: proofModules,
                  active: active,
                  cache: branchResult.cache,
                  fixed: nextFixed,
                  scrutineeName: scrutineeName,
                ) {
                  Err(message) => Err(prependStepFailureFeedback(
                    prefix: branchResult.feedback,
                    failure: message,
                  )),
                  Ok(restResult) => Ok(ProofStepChecked(
                    cache: restResult.cache,
                    fixed: restResult.fixed,
                    feedback: appendProofFeedback(
                      left: branchResult.feedback,
                      right: restResult.feedback,
                    ),
                  )),
                },
              },
            },
          },
        },
      },
    },
  }
}

function mergeFixed(current: Option<RecursiveChoice>, next: Option<RecursiveChoice>): Result<Option<RecursiveChoice>, VerifyError> {
  return match current {
    None => Ok(next),
    Some(left) => match next {
      None => Ok(Some(left)),
      Some(right) => if (left.index == right.index && left.name == right.name) {
        produce Ok(Some(left))
      } else {
        produce Err(VerifyError(message: "recursive proof calls alternate decreasing parameters"))
      },
    },
  }
}

function proofBranchContext(
  name: String,
  reference: ConstructorRef,
  args: List<LabeledValue<Pattern>>,
  context: ProofContext,
  entryModules: List<LoadedModule>,
): Result<ProofContext, VerifyError> {
  let patterns = try proofPatternArguments(args: args, ctor: reference.decl)
  return match lookupBinding(name: name, context: context) {
    None => Err(VerifyError(message: "proof match scrutinee binding disappeared")),
    Some(binding) => if (isSymbolicVariable(term: binding.term) == No) {
      produce Err(VerifyError(message: "proof match value `" + name + "` was already split by an enclosing proof match"))
    } else {
      produce match buildProofFields(
        patterns: patterns,
        types: constructorFields(ctor: reference.decl),
        context: context,
        parentType: binding.ty,
        // The parent's own symbol plus the constructor make every field
        // symbol a unique path from a law parameter, independent of binder
        // spelling.
        parentName: match binding.term {
          TermVar(name: symbol) => symbol + "/" + reference.typeName + "." + reference.name,
          _ => name,
        },
        parentRoot: match binding.descendantOf { Some(root) => root, None => name },
        constructorPath: reference.path,
        entryModules: entryModules,
        index: 0,
      ) {
        Err(message) => Err(message),
        Ok(fields) => match proofBranchTerm(reference: reference, fields: fields.terms) {
          Err(message) => Err(message),
          // The split refines the symbol everywhere it occurs, including the
          // scrutinee's own binding, so a nested split of a constructor field
          // also refines its enclosing values.
          Ok(term) => Ok(refineContext(
            context: fields.context,
            symbol: match binding.term { TermVar(name: symbol) => symbol, _ => "" },
            value: term,
          )),
        },
      }
    },
  }
}

function refineContext(context: ProofContext, symbol: String, value: Term): ProofContext {
  return ProofContext(bindings: list.map(over: context.bindings, transform: (binding: Binding) => Binding(
    name: binding.name,
    term: refineTerm(term: binding.term, symbol: symbol, value: value),
    ty: binding.ty,
    descendantOf: binding.descendantOf,
  )))
}

function refineTerm(term: Term, symbol: String, value: Term): Term {
  return match term {
    TermVar(name: name) => if (name == symbol) { produce value } else { produce term },
    TermListCons(head: head, tail: tail) => TermListCons(
      head: refineTerm(term: head, symbol: symbol, value: value),
      tail: refineTerm(term: tail, symbol: symbol, value: value),
    ),
    TermListSnoc(item: item, base: base) => TermListSnoc(
      item: refineTerm(term: item, symbol: symbol, value: value),
      base: refineTerm(term: base, symbol: symbol, value: value),
    ),
    TermConstructor(path: path, typeName: typeName, name: name, fields: fields) => TermConstructor(
      path: path,
      typeName: typeName,
      name: name,
      fields: list.map(over: fields, transform: (field: Term) => refineTerm(term: field, symbol: symbol, value: value)),
    ),
    TermField(base: base, name: name) => TermField(base: refineTerm(term: base, symbol: symbol, value: value), name: name),
    TermCall(path: path, name: name, args: args) => TermCall(
      path: path,
      name: name,
      args: list.map(over: args, transform: (arg: Term) => refineTerm(term: arg, symbol: symbol, value: value)),
    ),
    _ => term,
  }
}

function proofBranchTerm(reference: ConstructorRef, fields: List<Term>): Result<Term, VerifyError> {
  return if (reference.typeName == "List" && reference.path == "__uno_builtin") {
    produce match reference.name {
      "Nil" => match fields { [] => Ok(TermListNil), _ => Err(VerifyError(message: "List Nil proof arm has fields")) },
      "Cons" => match fields {
        [head, tail] => Ok(TermListCons(head: head, tail: tail)),
        _ => Err(VerifyError(message: "List Cons proof arm field arity mismatch")),
      },
      _ => Err(VerifyError(message: "unknown List proof constructor")),
    }
  } else {
    produce Ok(TermConstructor(path: reference.path, typeName: reference.typeName, name: reference.name, fields: fields))
  }
}

function buildProofFields(
  patterns: List<Pattern>,
  types: List<TypeExpr>,
  context: ProofContext,
  parentType: TypeExpr,
  parentName: String,
  parentRoot: String,
  constructorPath: String,
  entryModules: List<LoadedModule>,
  index: Int,
): Result<BuiltFields, VerifyError> {
  return match patterns {
    [] => match types { [] => Ok(BuiltFields(context: context, terms: [])), _ => Err(VerifyError(message: "constructor pattern has too few fields")) },
    [pat, ...restPatterns] => match types {
      [] => Err(VerifyError(message: "constructor pattern has too many fields")),
      [ty, ...restTypes] => {
        let shadowed = match pat {
          PBind(name: name, linear: Unrestricted) => lookupBinding(name: name, context: context) != None,
          _ => false,
        }
        produce if (shadowed) {
          produce Err(VerifyError(message: "proof pattern binder shadows an existing value; use a distinct name"))
        } else {
          // Source binder names are presentation, not symbolic identities.
          // `parentName` is the parent's symbol and constructor, so two
          // distinct matched values cannot collapse to one theorem variable.
          let term = TermVar(name: "#field:" + parentName + ":" + util.intToString(n: index))
          let strict = match sameType(left: ty, leftPath: constructorPath, right: parentType, rightPath: constructorPath, entryModules: entryModules) {
            Ok(Yes) => Yes,
            _ => No,
          }
          let nextContext = match pat {
            PBind(name: name, linear: Unrestricted) => bindValue(context: context, name: name, term: term, ty: ty, descendantOf: if (strict == Yes) { produce Some(parentRoot) } else { produce None }),
            _ => context,
          }
          produce match buildProofFields(
            patterns: restPatterns,
            types: restTypes,
            context: nextContext,
            parentType: parentType,
            parentName: parentName,
            parentRoot: parentRoot,
            constructorPath: constructorPath,
            entryModules: entryModules,
            index: match index + 1 { Ok(v) => v, Err(_) => index },
          ) {
            Err(message) => Err(message),
            Ok(rest) => Ok(BuiltFields(context: rest.context, terms: list.prepend(item: term, onto: rest.terms))),
          }
        }
      },
    },
  }
}

function deriveLawCall(
  call: Expr,
  currentLaw: Law,
  proof: Proof,
  context: ProofContext,
  laws: List<Law>,
  proofs: List<Proof>,
  entryModules: List<LoadedModule>,
  lawModules: List<LoadedModule>,
  proofModules: List<LoadedModule>,
  active: List<String>,
  cache: ProofCache,
  fixed: Option<RecursiveChoice>,
): Result<DerivedEquality, VerifyError> {
  return match resolveLawCall(call: call, loaded: proof.loaded, laws: laws, proofModules: proofModules) {
    Err(message) => Err(message),
    Ok(targetLaw) => {
      let recursive = targetLaw.path == currentLaw.path && targetLaw.name == currentLaw.name
      let dependency = if (recursive) {
        produce Ok(cache)
      } else {
        produce match findProofForLaw(law: targetLaw, proofs: proofs) {
          None => Err(VerifyError(message: "referenced law `" + targetLaw.path + "#" + targetLaw.name + "` has no proof")),
          Some(targetProof) => match verifyLaw(
            law: targetLaw,
            proof: targetProof,
            laws: laws,
            proofs: proofs,
            entryModules: entryModules,
            lawModules: lawModules,
            proofModules: proofModules,
            active: active,
            cache: cache,
          ) {
            LawRejected(failures) => Err(VerifyError(message: proofFailureMessageAtEnd(feedback: failures))),
            LawVerified(feedback: _, cache: next) => Ok(next),
          },
        }
      }
      produce match dependency {
        Err(message) => Err(message),
        Ok(verified) => match lawCallArguments(
          call: call,
          law: targetLaw,
          caller: proof.loaded,
          context: context,
          entryModules: entryModules,
          typeModules: proofModules,
          backend: proof.backend,
          cache: verified,
        ) {
          Err(message) => Err(message),
          Ok(CheckedValue(value: values, cache: next)) => {
            let choice = if (recursive) {
              produce recursiveCallChoice(
                values: values,
                law: currentLaw,
                context: context,
                proof: proof,
                fixed: fixed,
                entryModules: proofModules,
              )
            } else {
              produce Ok(fixed)
            }
            produce match choice {
              Err(message) => Err(message),
              Ok(nextFixed) => match lawGoalWithValues(
                law: targetLaw,
                values: list.map(over: values, transform: (argument: InstantiatedArgument) => argument.value),
                entryModules: entryModules,
                fuel: 4096,
              ) {
                Err(message) => Err(message),
                Ok(goal) => Ok(DerivedEquality(left: goal.left, right: goal.right, choice: nextFixed, cache: next)),
              },
            }
          },
        },
      }
    },
  }
}

function checkCalc(
  start: Expr,
  steps: List<ProofCalcStep>,
  span: Span,
  expectedLeft: Term,
  expectedRight: Term,
  law: Law,
  proof: Proof,
  context: ProofContext,
  laws: List<Law>,
  proofs: List<Proof>,
  entryModules: List<LoadedModule>,
  lawModules: List<LoadedModule>,
  proofModules: List<LoadedModule>,
  active: List<String>,
  cache: ProofCache,
  fixed: Option<RecursiveChoice>,
): Result<ProofStepChecked, ProofStepFailure> {
  return match lawEqualityType(law: law, lawModules: lawModules) {
    Err(message) => Err(proofStepFailure(
      law: law,
      proof: proof,
      span: span,
      context: context,
      message: message.message,
      expected: Some(feedbackEquality(left: expectedLeft, right: expectedRight)),
      established: None,
    )),
    Ok(claimType) => match calcExpressionCheck(
      e: start,
      claimType: claimType,
      proof: proof,
      context: context,
      entryModules: entryModules,
      proofModules: proofModules,
      cache: cache,
    ) {
      Err(message) => Err(proofStepFailure(
        law: law,
        proof: proof,
        span: expressionSpan(expression: start),
        context: context,
        message: message.message,
        expected: Some(feedbackEquality(left: expectedLeft, right: expectedRight)),
        established: None,
      )),
      Ok(next) => checkCalcFromStart(
        start: start,
        steps: steps,
        span: span,
        expectedLeft: expectedLeft,
        expectedRight: expectedRight,
        claimType: claimType,
        law: law,
        proof: proof,
        context: context,
        laws: laws,
        proofs: proofs,
        entryModules: entryModules,
        lawModules: lawModules,
        proofModules: proofModules,
        active: active,
        cache: next,
        fixed: fixed,
      ),
    },
  }
}

function checkCalcFromStart(
  start: Expr,
  steps: List<ProofCalcStep>,
  span: Span,
  expectedLeft: Term,
  expectedRight: Term,
  claimType: TypeExpr,
  law: Law,
  proof: Proof,
  context: ProofContext,
  laws: List<Law>,
  proofs: List<Proof>,
  entryModules: List<LoadedModule>,
  lawModules: List<LoadedModule>,
  proofModules: List<LoadedModule>,
  active: List<String>,
  cache: ProofCache,
  fixed: Option<RecursiveChoice>,
): Result<ProofStepChecked, ProofStepFailure> {
  return match evalExpr(e: start, loaded: proof.loaded, context: context, entryModules: entryModules, fuel: 4096) {
    Err(message) => Err(proofStepFailure(
      law: law,
      proof: proof,
      span: expressionSpan(expression: start),
      context: context,
      message: message.message,
      expected: Some(feedbackEquality(left: expectedLeft, right: expectedRight)),
      established: None,
    )),
    Ok(first) => if (termEqual(left: first, right: expectedLeft) == No) {
      let rendered = "error: calc in proof `" + law.path + "#" + law.name + "` starts at a different expression than the law claim"
      produce Err(structuredProofFailure(
        law: law,
        proof: proof,
        span: expressionSpan(expression: start),
        context: context,
        renderedMessage: rendered,
        expected: Some(feedbackEquality(left: expectedLeft, right: expectedRight)),
        established: Some(feedbackEquality(left: first, right: expectedRight)),
      ))
    } else {
      produce checkCalcSteps(
        previous: first,
        steps: steps,
        span: span,
        expectedLeft: expectedLeft,
        expectedRight: expectedRight,
        claimType: claimType,
        law: law,
        proof: proof,
        context: context,
        laws: laws,
        proofs: proofs,
        entryModules: entryModules,
        lawModules: lawModules,
        proofModules: proofModules,
        active: active,
        cache: cache,
        fixed: fixed,
      )
    },
  }
}

function checkCalcSteps(
  previous: Term,
  steps: List<ProofCalcStep>,
  span: Span,
  expectedLeft: Term,
  expectedRight: Term,
  claimType: TypeExpr,
  law: Law,
  proof: Proof,
  context: ProofContext,
  laws: List<Law>,
  proofs: List<Proof>,
  entryModules: List<LoadedModule>,
  lawModules: List<LoadedModule>,
  proofModules: List<LoadedModule>,
  active: List<String>,
  cache: ProofCache,
  fixed: Option<RecursiveChoice>,
): Result<ProofStepChecked, ProofStepFailure> {
  return match steps {
    [] => if (termEqual(left: previous, right: expectedRight) == Yes) {
      produce Ok(ProofStepChecked(fixed: fixed, feedback: [], cache: cache))
    } else {
      let rendered = "error: final calc expression does not match the law claim's right side"
      produce Err(structuredProofFailure(
        law: law,
        proof: proof,
        span: span,
        context: context,
        renderedMessage: rendered,
        expected: Some(feedbackEquality(left: expectedLeft, right: expectedRight)),
        established: Some(feedbackEquality(left: expectedLeft, right: previous)),
      ))
    },
    [step, ...rest] => match calcStepValue(
      e: step.value,
      claimType: claimType,
      proof: proof,
      context: context,
      entryModules: entryModules,
      proofModules: proofModules,
      cache: cache,
    ) {
      Err(message) => Err(proofStepFailure(
        law: law,
        proof: proof,
        span: expressionSpan(expression: step.value),
        context: context,
        message: message.message,
        expected: None,
        established: None,
      )),
      Ok(CheckedValue(value: next, cache: eligible)) => match checkCalcReason(
        reason: step.reason,
        left: previous,
        right: next,
        law: law,
        proof: proof,
        context: context,
        laws: laws,
        proofs: proofs,
        entryModules: entryModules,
        lawModules: lawModules,
        proofModules: proofModules,
        active: active,
        cache: eligible,
        fixed: fixed,
        ) {
          Err(message) => Err(message),
          Ok(reasonResult) => match checkCalcSteps(
          previous: next,
          steps: rest,
          span: span,
          expectedLeft: expectedLeft,
          expectedRight: expectedRight,
          claimType: claimType,
          law: law,
          proof: proof,
          context: context,
          laws: laws,
          proofs: proofs,
          entryModules: entryModules,
          lawModules: lawModules,
          proofModules: proofModules,
          active: active,
          cache: reasonResult.cache,
          fixed: reasonResult.fixed,
        ) {
          Err(message) => Err(prependStepFailureFeedback(
            prefix: reasonResult.feedback,
            failure: message,
          )),
          Ok(restResult) => Ok(ProofStepChecked(
            cache: restResult.cache,
            fixed: restResult.fixed,
            feedback: appendProofFeedback(
              left: reasonResult.feedback,
              right: restResult.feedback,
            ),
          )),
        },
      },
    },
  }
}

/// Every displayed calc expression is proof-eligible source and has the law
/// equality's module-qualified type, so adjacent steps share one type.
function calcExpressionCheck(
  e: Expr,
  claimType: TypeExpr,
  proof: Proof,
  context: ProofContext,
  entryModules: List<LoadedModule>,
  proofModules: List<LoadedModule>,
  cache: ProofCache,
): Result<ProofCache, VerifyError> {
  let eligible = eligibleExpr(e: e, loaded: proof.loaded, context: context, entryModules: entryModules, current: None, active: [], backend: proof.backend, cache: cache)
  return match eligible {
    Err(message) => Err(VerifyError(message: "calc expression: " + message.message)),
    Ok(next) => match exprTypeForExpected(e: e, expected: claimType, loaded: proof.loaded, context: context, entryModules: proofModules) {
      Err(message) => Err(VerifyError(message: "calc expression: " + message.message)),
      Ok(actual) => if (typesAgree(actual: actual, expected: claimType) == Yes) {
        produce Ok(next)
      } else {
        produce Err(VerifyError(message: "calc expression has type `" + feedbackTypeText(ty: actual)
          + "`, but the law equality is over `" + feedbackTypeText(ty: claimType) + "`"))
      },
    },
  }
}

function calcStepValue(
  e: Expr,
  claimType: TypeExpr,
  proof: Proof,
  context: ProofContext,
  entryModules: List<LoadedModule>,
  proofModules: List<LoadedModule>,
  cache: ProofCache,
): Result<CheckedValue<Term>, VerifyError> {
  let next = try calcExpressionCheck(e: e, claimType: claimType, proof: proof, context: context, entryModules: entryModules, proofModules: proofModules, cache: cache)
  let value = try evalExpr(e: e, loaded: proof.loaded, context: context, entryModules: entryModules, fuel: 4096)
  return Ok(CheckedValue(value: value, cache: next))
}

function lawEqualityType(law: Law, lawModules: List<LoadedModule>): Result<TypeExpr, VerifyError> {
  return match law.claim {
    EBinary(op: OpEq, left: left, right: right, span: _) => match inferEqualityOperandTypes(
      left: left,
      right: right,
      loaded: law.loaded,
      context: contextForParams(params: law.params, descendantOf: None),
      typeModules: lawModules,
    ) {
      Err(message) => Err(message),
      Ok(types) => Ok(types.left),
    },
    _ => Err(VerifyError(message: "law is not a supported `==` expression")),
  }
}

/// Types here are module-qualified, so name equality is nominal identity; a
/// hole (`[]`, `None`) agrees with any instantiation.
function typesAgree(actual: TypeExpr, expected: TypeExpr): Pred {
  return match actual {
    TEHole => Yes,
    TENamed(name: actualName, args: actualArgs, linear: actualLinear) => match expected {
      TEHole => Yes,
      TENamed(name: expectedName, args: expectedArgs, linear: expectedLinear) => if (
        actualName == expectedName && actualLinear == expectedLinear
      ) {
        produce typeListsAgree(actual: actualArgs, expected: expectedArgs)
      } else {
        produce No
      },
      _ => No,
    },
    _ => typeExprShapeEqual(left: actual, right: expected),
  }
}

function typeListsAgree(actual: List<TypeExpr>, expected: List<TypeExpr>): Pred {
  return match actual {
    [] => match expected { [] => Yes, _ => No },
    [first, ...rest] => match expected {
      [other, ...tail] => if (typesAgree(actual: first, expected: other) == Yes) { produce typeListsAgree(actual: rest, expected: tail) } else { produce No },
      [] => No,
    },
  }
}

function checkCalcReason(
  reason: ProofStep,
  left: Term,
  right: Term,
  law: Law,
  proof: Proof,
  context: ProofContext,
  laws: List<Law>,
  proofs: List<Proof>,
  entryModules: List<LoadedModule>,
  lawModules: List<LoadedModule>,
  proofModules: List<LoadedModule>,
  active: List<String>,
  cache: ProofCache,
  fixed: Option<RecursiveChoice>,
): Result<ProofStepChecked, ProofStepFailure> {
  return match reason {
    ProofDefinition(span: span) => if (termEqual(left: left, right: right) == Yes) {
      produce Ok(ProofStepChecked(
        cache: cache,
        fixed: fixed,
        feedback: [proofGoalFeedback(
          law: law,
          proof: proof,
          span: span,
          context: context,
          expectedLeft: left,
          expectedRight: right,
        )],
      ))
    } else {
      produce Err(proofStepFailure(
        law: law,
        proof: proof,
        span: span,
        context: context,
        message: "calc definition step does not reduce to the displayed expression",
        expected: Some(feedbackEquality(left: left, right: right)),
        established: None,
      ))
    },
    ProofUse(call: call, span: span) => match deriveLawCall(
      call: call,
      currentLaw: law,
      proof: proof,
      context: context,
      laws: laws,
      proofs: proofs,
      entryModules: entryModules,
      lawModules: lawModules,
      proofModules: proofModules,
      active: active,
      cache: cache,
      fixed: fixed,
    ) {
      Err(message) => Err(proofStepFailure(
        law: law,
        proof: proof,
        span: span,
        context: context,
        message: message.message,
        expected: Some(feedbackEquality(left: left, right: right)),
        established: None,
      )),
      Ok(derived) => produce if (equalitiesEqual(actual: derived, left: left, right: right) == Yes) {
        produce Ok(ProofStepChecked(
          cache: derived.cache,
          fixed: derived.choice,
          feedback: [proofGoalFeedback(
            law: law,
            proof: proof,
            span: span,
            context: context,
            expectedLeft: left,
            expectedRight: right,
          )],
        ))
      } else {
        produce Err(proofStepFailure(
          law: law,
          proof: proof,
          span: span,
          context: context,
          message: "named lemma does not establish this calc step",
          expected: Some(feedbackEquality(left: left, right: right)),
          established: Some(feedbackEquality(left: derived.left, right: derived.right)),
        ))
      },
    },
    ProofCongruence(using: using, span: span) => match deriveLawCall(
      call: using,
      currentLaw: law,
      proof: proof,
      context: context,
      laws: laws,
      proofs: proofs,
      entryModules: entryModules,
      lawModules: lawModules,
      proofModules: proofModules,
      active: active,
      cache: cache,
      fixed: fixed,
    ) {
      Err(message) => Err(proofStepFailure(
        law: law,
        proof: proof,
        span: span,
        context: context,
        message: message.message,
        expected: Some(feedbackEquality(left: left, right: right)),
        established: None,
      )),
      Ok(derived) => produce if (congruentEquality(
        left: left,
        right: right,
        evidenceLeft: derived.left,
        evidenceRight: derived.right,
      ) == Yes) {
        produce Ok(ProofStepChecked(
          cache: derived.cache,
          fixed: derived.choice,
          feedback: [proofGoalFeedback(
            law: law,
            proof: proof,
            span: span,
            context: context,
            expectedLeft: left,
            expectedRight: right,
          )],
        ))
      } else {
        produce Err(proofStepFailure(
          law: law,
          proof: proof,
          span: span,
          context: context,
          message: "lemma is not a congruent argument rewrite for these calls",
          expected: Some(feedbackEquality(left: left, right: right)),
          established: Some(feedbackEquality(left: derived.left, right: derived.right)),
        ))
      },
    },
    _ => Err(proofStepFailure(
      law: law,
      proof: proof,
      span: proofStepSpan(step: reason),
      context: context,
      message: "calc reasons support only definition, named lemma, or congruence",
      expected: Some(feedbackEquality(left: left, right: right)),
      established: None,
    )),
  }
}

function proofStepSpan(step: ProofStep): Span {
  return match step {
    ProofDefinition(span: span) => span,
    ProofUse(call: _, span: span) => span,
    ProofCongruence(using: _, span: span) => span,
    ProofMatch(scrut: _, arms: _, span: span) => span,
    ProofCalc(start: _, steps: _, span: span) => span,
  }
}

function expressionSpan(expression: Expr): Span {
  return match expression {
    EInt(value: _, span: span) => span,
    EFloat(value: _, span: span) => span,
    EBool(value: _, span: span) => span,
    EStr(value: _, span: span) => span,
    ETemplate(tag: _, head: _, interpolations: _, span: span) => span,
    EVar(name: _, span: span) => span,
    ECall(callee: _, args: _, span: span) => span,
    EBinary(op: _, left: _, right: _, span: span) => span,
    EUnary(op: _, operand: _, span: span) => span,
    EExternBorrowAtBytes(storage: _, offset: _, span: span) => span,
    EIf(cond: _, thenItems: _, elseItems: _, span: span) => span,
    ETernary(cond: _, thenExpr: _, elseExpr: _, span: span) => span,
    EMatch(scrut: _, arms: _, span: span) => span,
    EBlock(items: _, span: span) => span,
    ELet(name: _, linear: _, ty: _, value: _, span: span) => span,
    ELetPattern(pat: _, value: _, span: span) => span,
    ELambda(params: _, body: _, span: span) => span,
    EList(items: _, span: span) => span,
    ERecord(fields: _, span: span) => span,
    EDict(entries: _, span: span) => span,
    EField(base: _, name: _, span: span) => span,
    EOptionalField(base: _, name: _, span: span) => span,
    EIndex(base: _, index: _, span: span) => span,
    EPipe(op: _, subject: _, stage: _, span: span) => span,
    ETry(inner: _, span: span) => span,
    EAwait(inner: _, span: span) => span,
    EReturn(inner: _, span: span) => span,
    EProduce(inner: _, span: span) => span,
    EPanic(inner: _, span: span) => span,
    EInspect(inner: _, span: span) => span,
  }
}

function stepError(proof: Proof, spanStart: Int, message: String): VerifyError {
  return VerifyError(message: "error: proof for `" + proofTargetId(proof: proof) + "` at offset "
    + util.intToString(n: spanStart) + ": " + message)
}

function namedTypeExprListShapeEqual(left: List<NamedValue<TypeExpr>>, right: List<NamedValue<TypeExpr>>): Pred {
  return match left {
    [] => match right { [] => Yes, _ => No },
    [field, ...rest] => match right {
      [other, ...tail] => if (field.name == other.name && typeExprShapeEqual(left: field.value, right: other.value) == Yes) { produce namedTypeExprListShapeEqual(left: rest, right: tail) } else { produce No },
      _ => No,
    },
  }
}


function argumentExpressions(args: List<LabeledValue<Expr>>): List<Expr> {
  return list.map(over: args, transform: (argument: LabeledValue<Expr>) => argument.value)
}

function evalInstantiatedArguments(expressions: List<Expr>, loaded: LoadedModule, context: ProofContext, entryModules: List<LoadedModule>, fuel: Int): Result<List<InstantiatedArgument>, VerifyError> {
  return match expressions {
    [] => Ok([]),
    [expression, ...rest] => {
      let value = try evalExpr(e: expression, loaded: loaded, context: context, entryModules: entryModules, fuel: fuel)
      let tail = try evalInstantiatedArguments(expressions: rest, loaded: loaded, context: context, entryModules: entryModules, fuel: fuel)
      produce Ok(list.prepend(item: InstantiatedArgument(expression: expression, value: value), onto: tail))
    },
  }
}

function instantiationExpressions(value: List<InstantiatedArgument>): List<Expr> {
  return list.map(over: value, transform: (argument: InstantiatedArgument) => argument.expression)
}

/// Resolve source labels through the same declaration owner as checking and
/// codegen. The conservative evaluator requires all fields; valid sparse
/// source patterns are rejected explicitly rather than padded with wildcards.
function proofPatternArguments(args: List<LabeledValue<Pattern>>, ctor: Ctor): Result<List<Pattern>, VerifyError> {
  let pattern = try match check.resolveConstructorPatternArguments(constructor: constructorSignature(ctor: ctor), arguments: args) {
    Err(error) => Err(VerifyError(message: error.message)),
    Ok(value) => Ok(value),
  }
  return match pattern {
    PResolvedCtor(resolved: resolved) => {
      let layout = ast.resolvedConstructorLayout(resolved: resolved)
      let fields = ast.resolvedConstructorFields(resolved: resolved)
      let declaredCount = try match list.length(of: layout.value) { Ok(count) => Ok(count), Err(_) => Err(VerifyError(message: "constructor pattern layout count overflow")) }
      let suppliedCount = try match list.length(of: fields) { Ok(count) => Ok(count), Err(_) => Err(VerifyError(message: "constructor pattern field count overflow")) }
      produce if (declaredCount != suppliedCount) {
        produce Err(VerifyError(message: "partial constructor patterns are outside the proof fragment"))
      } else {
        // The private AST factory guarantees unique, ascending, bounded slots.
        // Complete coverage therefore has exactly the declaration's order.
        produce Ok(list.map(over: fields, transform: (field: ConstructorPatternField) => field.pattern))
      }
    },
    _ => Err(VerifyError(message: "constructor pattern resolver did not return a resolved constructor pattern")),
  }
}
