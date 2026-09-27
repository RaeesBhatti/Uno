// Formatter — pretty-print AST (self-hosted kernel).
// Not layout-identical to host `uno fmt`; produces canonical readable form.

import "uno:list"
import "uno:string"
import "file:./util.uno" as util
import { type Pred, Yes, No } from "file:./util.uno"
import "file:./ast.uno" as ast
import {
  type Module,
  type Decl,
  type Expr,
  type TypeExpr,
  type Param,
  type Import,
  type ImportItem,
  ImportItem,
  type Ctor,
  type CtorField,
  type Pattern,
  type ProofTarget,
  type ProofStep,
  type ProofArm,
  type ProofCalcStep,
  type ExternFn,
  type ExternImpl,
  type ExternType,
  type ExternStorageSelector,
  type ExternStorageOperation,
  type ExternFunctionOperation,
  type ExternFunctionType,
  type ExternCallback,
  type ExternLayoutField,
  type ExternConstant,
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
  ExternCFixedFunction,
  ExternCVariadicFunction,
  ExternCMacroFunction,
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

export function formatModule(module: Module): String {
  let imps = formatImports(imports: module.imports, acc: "")
  let decls = formatDecls(decls: module.decls, acc: "")
  let body = if (imps == "") {
    produce decls
  } else if (decls == "") {
    produce imps
  } else {
    produce imps + "\n" + decls
  }
  if (body == "") {
    return "\n"
  } else if (util.endsWith(s: body, suffix: "\n") == Yes) {
    return body
  } else {
    return body + "\n"
  }
}

function formatImports(imports: List<Import>, acc: String): String {
  return match imports {
    [] => acc,
    [imp, ...rest] => formatImports(
      imports: rest,
      acc: acc + formatImport(imp: imp) + "\n",
    ),
  }
}

function formatImport(imp: Import): String {
  return match imp {
    ImpPlain(path: path, span: _) => "import \"" + util.escapeLiteral(s: path) + "\"",
    ImpAlias(path: path, name: name, span: _) =>
      "import \"" + util.escapeLiteral(s: path) + "\" as " + name,
    ImpNamed(path: path, items: items, span: _) => {
      let rendered = formatImportItems(items: items, acc: [])
      let flat = "import { " + util.join(parts: rendered, sep: ", ") + " } from \""
        + util.escapeLiteral(s: path) + "\""
      produce if (string.length(of: flat) <= 100) {
        produce flat
      } else {
        produce "import {\n" + formatImportItemsMultiline(items: rendered, acc: "")
          + "} from \"" + util.escapeLiteral(s: path) + "\""
      }
    },
  }
}

function formatImportItemsMultiline(items: List<String>, acc: String): String {
  return match items {
    [] => acc,
    [item, ...rest] => formatImportItemsMultiline(
      items: rest,
      acc: acc + "  " + item + ",\n",
    ),
  }
}

function formatImportItems(items: List<ImportItem>, acc: List<String>): List<String> {
  return match items {
    [] => acc,
    [item, ...rest] => formatImportItems(
      items: rest,
      acc: list.append(
        item: if (item.isType) {
          produce if (item.linear) {
            produce "type =" + item.name
          } else {
            produce "type " + item.name
          }
        } else {
          produce item.name
        },
        onto: acc,
      ),
    ),
  }
}

function formatDecls(decls: List<Decl>, acc: String): String {
  return match decls {
    [] => acc,
    [d, ...rest] => {
      let piece = formatDecl(d: d)
      let next = if (acc == "") {
        produce piece
      } else {
        produce acc + "\n" + piece
      }
      produce formatDecls(decls: rest, acc: next)
    },
  }
}

function formatDecl(d: Decl): String {
  return match d {
    DFunction(name: name, generics: generics, params: params, ret: ret, body: body, exported: exported, isAsync: isAsync, span: _) => {
      let visibility = if (exported) { produce "export " } else { produce "" }
      let effect = if (isAsync) { produce "async " } else { produce "" }
      let retText = match ret {
        TEHole => "",
        _ => ": " + formatType(ty: ret),
      }
      produce visibility + effect + "function " + name + formatGenerics(names: generics)
        + "(" + formatParams(params: params) + ")"
        + retText + " " + formatBlock(items: body)
    },
    DLet(name: name, linear: lin, ty: ty, value: value, exported: exported, span: _) => {
      let ann = match ty {
        None => "",
        Some(t) => ": " + formatType(ty: t),
      }
      let head = if (exported) {
        produce "export let "
      } else {
        produce "let "
      }
      let sigil = if (lin) {
        produce "="
      } else {
        produce ""
      }
      produce head + sigil + name + ann + " = " + formatExpr(e: value) + "\n"
    },
    DTypeEquation(name: name, linear: lin, generics: generics, rhs: rhs, exported: exported, span: _) =>
      (if (exported) { produce "export " } else { produce "" })
        + "type " + (if (lin) { produce "=" } else { produce "" }) + name
        + formatGenerics(names: generics)
        + " = " + formatType(ty: rhs) + "\n",
    DTypeSubset(
      name: name,
      linear: lin,
      generics: generics,
      constructors: constructors,
      parent: parent,
      exported: exported,
      span: _,
    ) => (if (exported) { produce "export " } else { produce "" })
      + "type " + (if (lin) { produce "=" } else { produce "" }) + name
      + formatGenerics(names: generics)
      + " = { " + util.join(parts: constructors, sep: ", ")
      + " } of " + parent + "\n",
    DType(name: name, linear: lin, generics: generics, ctors: ctors, exported: exported, span: _) => {
      let sigil = if (lin) {
        produce "="
      } else {
        produce ""
      }
      produce if (exported) {
        produce "export type " + sigil + name + formatGenerics(names: generics)
          + " =\n" + formatCtors(ctors: ctors, acc: "")
      } else {
        produce "type " + sigil + name + formatGenerics(names: generics)
          + " =\n" + formatCtors(ctors: ctors, acc: "")
      }
    },
    DExtern(path: path, fns: fns, span: _) =>
      "extern \"" + util.escapeLiteral(s: path) + "\" {\n"
        + formatExternFns(fns: fns, acc: "") + "}\n",
    DExternTarget(path: path, target: target, body: body, span: _) => match body {
      ExternImplementations(implementations) =>
        "extern \"" + util.escapeLiteral(s: path) + "\" for "
          + formatExternTarget(target: target) + " implements {\n"
          + formatExternImplementations(implementations: implementations, acc: "") + "}\n",
      ExternDeclarations(
        types: types,
        functionTypes: functionTypes,
        constants: constants,
        callbacks: callbacks,
        functions: functions,
      ) =>
        "extern \"" + util.escapeLiteral(s: path) + "\" for "
          + formatExternTarget(target: target) + " {\n"
          + formatExternTypes(types: types, acc: "")
          + formatExternFunctionTypes(functionTypes: functionTypes, acc: "")
          + formatExternConstants(constants: constants, acc: "")
          + formatExternCallbacks(callbacks: callbacks, acc: "")
          + formatExternCFunctions(functions: functions, acc: "") + "}\n",
    },
    DTest(name: name, body: body, span: _) =>
      "test \"" + util.escapeLiteral(s: name) + "\" " + formatBlock(items: body),
    DLaw(name: name, params: params, claim: claim, exported: exported, span: _) => {
      let flat = formatProofExprAt(e: claim, indent: "  ")
      let displayed = match claim {
        EBinary(op: OpEq, left: left, right: right, span: _) => if (
          string.length(of: "  " + flat) > 100
        ) {
          produce formatProofExprPrec(e: left, indent: "  ", parent: binPrecedence(op: OpEq))
            + "\n  == " + formatProofExprPrec(
              e: right,
              indent: "  ",
              parent: match binPrecedence(op: OpEq) + 1 {
                Ok(value) => value,
                Err(_) => binPrecedence(op: OpEq),
              },
            )
        } else {
          produce flat
        },
        _ => flat,
      }
      produce (if (exported) { produce "export " } else { produce "" })
        + "law " + name + "(" + formatParams(params: params) + "):\n  "
        + displayed + "\n"
    },
    DProof(target: target, params: params, body: body, span: _) =>
      "proof " + formatProofTarget(target: target) + "(" + formatParams(params: params)
        + ") {\n  " + formatProofStepAt(step: body, indent: "  ") + "\n}\n",
  }
}

function formatProofTarget(target: ProofTarget): String {
  return match target.module {
    None => target.name,
    Some(module) => module + "." + target.name,
  }
}

function formatProofExprAt(e: Expr, indent: String): String {
  return match e {
    EInt(_, _) => formatExprAt(e: e, indent: indent),
    EFloat(_, _) => formatExprAt(e: e, indent: indent),
    EBool(_, _) => formatExprAt(e: e, indent: indent),
    EStr(_, _) => formatExprAt(e: e, indent: indent),
    EVar(_, _) => formatExprAt(e: e, indent: indent),
    ETemplate(tag: tag, parts: parts, holes: holes, span: _) => match tag {
      None => "`" + formatProofTemplate(parts: parts, holes: holes, indent: indent, acc: "") + "`",
      Some(callee) => formatProofExprPrec(e: callee, indent: indent, parent: 11) + "`"
        + formatProofTemplate(parts: parts, holes: holes, indent: indent, acc: "") + "`",
    },
    ECall(callee: callee, argLabels: labels, argVals: vals, span: _) => {
      let head = formatProofExprPrec(e: callee, indent: indent, parent: 11)
      let flat = formatProofExprArgs(
        labels: labels,
        vals: vals,
        indent: indent,
        multiline: No,
        acc: "",
        first: Yes,
      )
      let candidate = head + "(" + flat + ")"
      produce if (string.length(of: indent + candidate) <= 100
        && util.contains(s: candidate, needle: "\n") == No) {
        produce candidate
      } else {
        produce head + "(\n" + formatProofExprArgs(
          labels: labels,
          vals: vals,
          indent: indent,
          multiline: Yes,
          acc: "",
          first: Yes,
        ) + indent + ")"
      }
    },
    EBinary(op: op, left: left, right: right, span: _) => {
      let precedence = binPrecedence(op: op)
      produce formatProofExprPrec(e: left, indent: indent, parent: precedence)
        + " " + formatBinOp(op: op) + " "
        + formatProofExprPrec(
          e: right,
          indent: indent,
          parent: match precedence + 1 { Ok(value) => value, Err(_) => precedence },
        )
    },
    EUnary(op: op, operand: operand, span: _) =>
      formatUnaOp(op: op) + formatProofExprPrec(e: operand, indent: indent, parent: 10),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => "*"
      + formatProofExprPrec(e: storage, indent: indent, parent: 10)
      + " atBytes " + formatProofExprPrec(e: offset, indent: indent, parent: 10),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => {
      let core = "if (" + formatProofExprAt(e: cond, indent: indent) + ") "
        + formatProofBlockAt(items: thenItems, indent: indent)
      produce match elseItems {
        [] => core,
        [nested] => match nested {
          EIf(cond: _, thenItems: _, elseItems: _, span: _) =>
            core + " else " + formatProofExprAt(e: nested, indent: indent),
          _ => core + " else " + formatProofBlockAt(items: elseItems, indent: indent),
        },
        _ => core + " else " + formatProofBlockAt(items: elseItems, indent: indent),
      }
    },
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) =>
      formatProofExprPrec(e: cond, indent: indent, parent: 2) + " ? "
        + formatProofExprPrec(e: thenExpr, indent: indent, parent: 2) + " : "
        + formatProofExprPrec(e: elseExpr, indent: indent, parent: 2),
    EMatch(scrut: scrut, pats: pats, guards: guards, bodies: bodies, span: _) =>
      "match " + formatProofExprAt(e: scrut, indent: indent) + " {\n"
        + formatProofExprArms(
          pats: pats,
          guards: guards,
          bodies: bodies,
          indent: indent + "  ",
          acc: "",
        ) + indent + "}",
    EBlock(items: items, span: _) => formatProofBlockAt(items: items, indent: indent),
    ELet(name: name, linear: linear, ty: ty, value: value, span: _) => {
      let annotation = match ty { None => "", Some(valueType) => ": " + formatType(ty: valueType) }
      let sigil = if (linear) { produce "=" } else { produce "" }
      produce "let " + sigil + name + annotation + " = " + formatProofExprAt(e: value, indent: indent)
    },
    ELetPattern(pat: pattern, value: value, span: _) =>
      "let " + formatPat(pat: pattern) + " = " + formatProofExprAt(e: value, indent: indent),
    ELambda(params: params, body: body, span: _) =>
      "(" + formatLambdaParams(params: params, acc: "", first: Yes) + ") => "
        + formatProofExprAt(e: body, indent: indent),
    EList(items: items, span: _) => "[" + formatProofExprList(items: items, indent: indent) + "]",
    ERecord(names: names, vals: vals, span: _) =>
      "{ " + formatProofRecord(names: names, vals: vals, indent: indent, acc: "") + " }",
    EDict(keys: keys, vals: vals, span: _) => if (match keys { [] => true, _ => false }) {
      produce "{}"
    } else {
      produce "{ " + formatProofDict(keys: keys, vals: vals, indent: indent, acc: "") + " }"
    },
    EField(base: base, name: name, span: _) =>
      formatProofExprPrec(e: base, indent: indent, parent: 11) + "." + name,
    EOptionalField(base: base, name: name, span: _) =>
      formatProofExprPrec(e: base, indent: indent, parent: 11) + "?." + name,
    EIndex(base: base, index: index, span: _) =>
      formatProofExprPrec(e: base, indent: indent, parent: 11) + "["
        + formatProofExprAt(e: index, indent: indent) + "]",
    EPipe(op: op, subject: subject, stage: stage, span: _) =>
      formatProofExprPrec(e: subject, indent: indent, parent: 1) + match op {
        PipeNormal => " |> ",
        PipeOptional => " |?> ",
      } + formatProofExprPrec(e: stage, indent: indent, parent: 2),
    ETry(inner: inner, span: _) => "try " + formatProofExprPrec(e: inner, indent: indent, parent: 1),
    EAwait(inner: inner, span: _) => "await " + formatProofExprPrec(e: inner, indent: indent, parent: 10),
    EReturn(inner: inner, span: _) => "return " + formatProofExprAt(e: inner, indent: indent),
    EProduce(inner: inner, span: _) => "produce " + formatProofExprAt(e: inner, indent: indent),
    EPanic(inner: inner, span: _) => "panic(" + formatProofExprAt(e: inner, indent: indent) + ")",
    EInspect(inner: inner, span: _) => "inspect(" + formatProofExprAt(e: inner, indent: indent) + ")",
  }
}

function proofExprPrecedence(e: Expr): Int {
  return match e {
    ECall(callee: _, argLabels: _, argVals: _, span: _) => 11,
    _ => exprPrecedence(e: e),
  }
}

function formatProofExprPrec(e: Expr, indent: String, parent: Int): String {
  let text = formatProofExprAt(e: e, indent: indent)
  return if (proofExprPrecedence(e: e) < parent) {
    produce "(" + text + ")"
  } else {
    produce text
  }
}

function formatProofExprArgs(
  labels: List<String>,
  vals: List<Expr>,
  indent: String,
  multiline: Pred,
  acc: String,
  first: Pred,
): String {
  return match labels {
    [] => acc,
    [label, ...labelRest] => match vals {
      [] => acc,
      [value, ...valueRest] => {
        let valueText = formatProofExprAt(e: value, indent: indent + "  ")
        let piece = if (label == "") { produce valueText } else { produce label + ": " + valueText }
        let next = match multiline {
          Yes => acc + indent + "  " + piece + ",\n",
          No => match first { Yes => piece, No => acc + ", " + piece },
        }
        produce formatProofExprArgs(
          labels: labelRest,
          vals: valueRest,
          indent: indent,
          multiline: multiline,
          acc: next,
          first: No,
        )
      },
    },
  }
}

function formatProofExprList(items: List<Expr>, indent: String): String {
  return match items {
    [] => "",
    [item, ...rest] => match rest {
      [] => formatProofExprAt(e: item, indent: indent),
      _ => formatProofExprAt(e: item, indent: indent) + ", "
        + formatProofExprList(items: rest, indent: indent),
    },
  }
}

function formatProofRecord(names: List<String>, vals: List<Expr>, indent: String, acc: String): String {
  return match names {
    [] => acc,
    [name, ...nameRest] => match vals {
      [] => acc,
      [value, ...valueRest] => formatProofRecord(
        names: nameRest,
        vals: valueRest,
        indent: indent,
        acc: if (acc == "") {
          produce name + ": " + formatProofExprAt(e: value, indent: indent)
        } else {
          produce acc + ", " + name + ": " + formatProofExprAt(e: value, indent: indent)
        },
      ),
    },
  }
}

function formatProofDict(keys: List<Expr>, vals: List<Expr>, indent: String, acc: String): String {
  return match keys {
    [] => acc,
    [key, ...keyRest] => match vals {
      [] => acc,
      [value, ...valueRest] => formatProofDict(
        keys: keyRest,
        vals: valueRest,
        indent: indent,
        acc: if (acc == "") {
          produce formatProofExprAt(e: key, indent: indent) + ": "
            + formatProofExprAt(e: value, indent: indent)
        } else {
          produce acc + ", " + formatProofExprAt(e: key, indent: indent) + ": "
            + formatProofExprAt(e: value, indent: indent)
        },
      ),
    },
  }
}

function formatProofTemplate(parts: List<String>, holes: List<Expr>, indent: String, acc: String): String {
  return match parts {
    [] => acc,
    [part, ...partRest] => match holes {
      [] => acc + part,
      [hole, ...holeRest] => formatProofTemplate(
        parts: partRest,
        holes: holeRest,
        indent: indent,
        acc: acc + part + "${" + formatProofExprAt(e: hole, indent: indent) + "}",
      ),
    },
  }
}

function formatProofBlockAt(items: List<Expr>, indent: String): String {
  return "{\n" + formatProofBlockItems(items: items, indent: indent + "  ", acc: "") + indent + "}"
}

function formatProofBlockItems(items: List<Expr>, indent: String, acc: String): String {
  return match items {
    [] => acc,
    [item, ...rest] => formatProofBlockItems(
      items: rest,
      indent: indent,
      acc: acc + indent + formatProofExprAt(e: item, indent: indent) + "\n",
    ),
  }
}

function formatProofExprArms(
  pats: List<Pattern>,
  guards: List<Option<Expr>>,
  bodies: List<Expr>,
  indent: String,
  acc: String,
): String {
  return match pats {
    [] => acc,
    [pat, ...patRest] => match guards {
      [] => acc,
      [guard, ...guardRest] => match bodies {
        [] => acc,
        [body, ...bodyRest] => formatProofExprArms(
          pats: patRest,
          guards: guardRest,
          bodies: bodyRest,
          indent: indent,
          acc: acc + indent + formatPat(pat: pat) + match guard {
            None => "",
            Some(condition) => " if " + formatProofExprAt(e: condition, indent: indent),
          } + " => " + formatProofExprAt(e: body, indent: indent) + ",\n",
        ),
      },
    },
  }
}

function formatProofStepAt(step: ProofStep, indent: String): String {
  return match step {
    ProofDefinition(span: _) => "by definition",
    ProofUse(
      call: ECall(callee: EVar(name: "by", span: _), argLabels: labels, argVals: vals, span: _),
      span: _,
    ) => "by " + formatProofUseByCall(
      labels: labels,
      vals: vals,
      indent: indent,
    ),
    ProofUse(call: call, span: _) => formatProofExprAt(e: call, indent: indent),
    ProofCongruence(using: using, span: _) =>
      "by congruence(using: " + formatProofExprAt(e: using, indent: indent) + ")",
    ProofMatch(scrut: scrut, arms: arms, span: _) =>
      "match " + formatProofExprAt(e: scrut, indent: indent) + " {\n"
        + formatProofArmsAt(arms: arms, indent: indent + "  ", acc: "")
        + indent + "}",
    ProofCalc(start: start, steps: steps, span: _) =>
      "calc {\n" + indent + "  " + formatProofCalcExpr(
        e: start,
        indent: indent + "  ",
        isStart: true,
      )
        + "\n" + formatProofCalcStepsAt(steps: steps, indent: indent + "  ", acc: "")
        + indent + "}",
  }
}

function formatProofCalcExpr(e: Expr, indent: String, isStart: Bool): String {
  let expression = formatProofExprAt(e: e, indent: indent)
  return if (isStart && proofCalcHasTopLevelEq(e: e, parent: 0) == Yes) {
    produce "(" + expression + ")"
  } else {
    produce expression
  }
}

/// The calc start is followed by a top-level `==` proof separator. Parenthesize
/// only when the expression formatter would emit another top-level `==` first.
function proofCalcHasTopLevelEq(e: Expr, parent: Int): Pred {
    if (proofExprPrecedence(e: e) < parent) {
    return No
  }
  return match e {
    EBinary(op: OpEq, left: _, right: _, span: _) => Yes,
    EBinary(op: op, left: left, right: right, span: _) => {
      let precedence = binPrecedence(op: op)
      let leftHasEq = proofCalcHasTopLevelEq(e: left, parent: precedence)
      produce if (leftHasEq == Yes) {
        produce Yes
      } else {
        produce proofCalcHasTopLevelEq(
          e: right,
          parent: match precedence + 1 { Ok(value) => value, Err(_) => precedence },
        )
      }
    },
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) => {
      let condHasEq = proofCalcHasTopLevelEq(e: cond, parent: 2)
      let thenHasEq = if (condHasEq == Yes) {
        produce Yes
      } else {
        produce proofCalcHasTopLevelEq(e: thenExpr, parent: 2)
      }
      produce if (thenHasEq == Yes) {
        produce Yes
      } else {
        produce proofCalcHasTopLevelEq(e: elseExpr, parent: 2)
      }
    },
    EPipe(op: _, subject: subject, stage: stage, span: _) => {
      let subjectHasEq = proofCalcHasTopLevelEq(e: subject, parent: 1)
      produce if (subjectHasEq == Yes) {
        produce Yes
      } else {
        produce proofCalcHasTopLevelEq(e: stage, parent: 2)
      }
    },
    EUnary(op: _, operand: operand, span: _) => proofCalcHasTopLevelEq(e: operand, parent: 10),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => {
      let storageHasEq = proofCalcHasTopLevelEq(e: storage, parent: 10)
      produce if (storageHasEq == Yes) {
        produce Yes
      } else {
        produce proofCalcHasTopLevelEq(e: offset, parent: 10)
      }
    },
    EIf(cond: _, thenItems: _, elseItems: _, span: _) => No,
    ECall(callee: callee, argLabels: _, argVals: _, span: _) =>
      proofCalcHasTopLevelEq(e: callee, parent: 11),
    EField(base: base, name: _, span: _) => proofCalcHasTopLevelEq(e: base, parent: 11),
    EOptionalField(base: base, name: _, span: _) =>
      proofCalcHasTopLevelEq(e: base, parent: 11),
    EIndex(base: base, index: _, span: _) => proofCalcHasTopLevelEq(e: base, parent: 11),
    ETry(inner: inner, span: _) => proofCalcHasTopLevelEq(e: inner, parent: 1),
    EAwait(inner: inner, span: _) => proofCalcHasTopLevelEq(e: inner, parent: 10),
    EReturn(inner: inner, span: _) => proofCalcHasTopLevelEq(e: inner, parent: 0),
    EProduce(inner: inner, span: _) => proofCalcHasTopLevelEq(e: inner, parent: 0),
    ELet(name: _, linear: _, ty: _, value: value, span: _) =>
      proofCalcHasTopLevelEq(e: value, parent: 0),
    ELetPattern(pat: _, value: value, span: _) =>
      proofCalcHasTopLevelEq(e: value, parent: 0),
    ELambda(params: _, body: body, span: _) => proofCalcHasTopLevelEq(e: body, parent: 0),
    ETemplate(tag: _, parts: _, holes: holes, span: _) => match holes { [] => No, _ => Yes },
    _ => No,
  }
}

function formatProofArmsAt(arms: List<ProofArm>, indent: String, acc: String): String {
  return match arms {
    [] => acc,
    [arm, ...rest] => formatProofArmsAt(
      arms: rest,
      indent: indent,
      acc: acc + indent + formatPat(pat: arm.pattern) + " => "
        + formatProofStepAt(step: arm.body, indent: indent) + ",\n",
    ),
  }
}

function formatProofCalcStepsAt(steps: List<ProofCalcStep>, indent: String, acc: String): String {
  return match steps {
    [] => acc,
    [step, ...rest] => {
      let reason = match step.reason {
        ProofUse(
          call: ECall(callee: EVar(name: "by", span: _), argLabels: labels, argVals: vals, span: _),
          span: _,
        ) => "by " + formatProofUseByCall(
          labels: labels,
          vals: vals,
          indent: indent + "  ",
        ),
        ProofUse(call: call, span: _) => "by " + formatProofExprAt(
          e: call,
          indent: indent + "  ",
        ),
        _ => formatProofStepAt(step: step.reason, indent: indent + "  "),
      }
      produce formatProofCalcStepsAt(
        steps: rest,
        indent: indent,
        acc: acc + indent + "== " + formatProofCalcExpr(
          e: step.value,
          indent: indent,
          isStart: false,
        )
          + "\n" + indent + "  " + reason + "\n",
      )
    },
  }
}

function formatProofUseByCall(labels: List<String>, vals: List<Expr>, indent: String): String {
  let flat = formatProofUseArgs(
    labels: labels,
    vals: vals,
    indent: indent,
    multiline: No,
    acc: "",
    first: Yes,
  )
  let candidate = "by(" + flat + ")"
  return if (string.length(of: indent + candidate) <= 100
    && util.contains(s: candidate, needle: "\n") == No) {
    produce candidate
  } else {
    produce "by(\n" + formatProofUseArgs(
      labels: labels,
      vals: vals,
      indent: indent,
      multiline: Yes,
      acc: "",
      first: Yes,
    ) + indent + ")"
  }
}

function formatProofUseArgs(
  labels: List<String>,
  vals: List<Expr>,
  indent: String,
  multiline: Pred,
  acc: String,
  first: Pred,
): String {
  return match labels {
    [] => acc,
    [label, ...labelRest] => match vals {
      [] => acc,
      [value, ...valueRest] => {
        let piece = if (label == "") {
          produce formatProofExprAt(e: value, indent: indent + "  ")
        } else {
          produce label + ": " + formatProofExprAt(e: value, indent: indent + "  ")
        }
        let next = match multiline {
          Yes => acc + indent + "  " + piece + ",\n",
          No => match first { Yes => piece, No => acc + ", " + piece },
        }
        produce formatProofUseArgs(
          labels: labelRest,
          vals: valueRest,
          indent: indent,
          multiline: multiline,
          acc: next,
          first: No,
        )
      },
    },
  }
}

function formatExternTypes(types: List<ExternType>, acc: String): String {
  return match types {
    [] => acc,
    [foreignType, ...rest] => {
      let carrier = match foreignType.carrier {
        None => "",
        Some(name) => "(" + name + ": Int)",
      }
      let piece = if (foreignType.storage) {
        produce "  storage " + formatExternForeignName(name: foreignType.foreign)
          + (if (foreignType.dynamic) { produce " array" } else { produce "" })
          + " as =" + foreignType.local + " {\n"
          + formatExternLayoutFields(fields: foreignType.layout)
          + formatExternStorageOperations(operations: foreignType.operations, acc: "")
          + "  }\n"
      } else if (foreignType.view) {
        produce "  " + (if (foreignType.mutableView) { produce "mutable " } else { produce "" })
          + "view " + formatExternForeignName(name: foreignType.foreign)
          + " as " + foreignType.local + " {\n"
          + formatExternStorageOperations(operations: foreignType.operations, acc: "")
          + "  }\n"
      } else {
        let head = "  " + (if (foreignType.exported) { produce "export " } else { produce "" })
          + "type " + formatExternForeignName(name: foreignType.foreign) + " as "
          + (if (foreignType.linear) { produce "=" } else { produce "" })
          + foreignType.local + carrier
        produce match foreignType.operations {
          [] => head + "\n",
          _ => head + " {\n"
            + formatExternStorageOperations(operations: foreignType.operations, acc: "")
            + "  }\n",
        }
      }
      produce formatExternTypes(types: rest, acc: acc + piece)
    },
  }
}

function formatExternLayoutFields(
  fields: Option<List<ExternLayoutField>>,
): String {
  return match fields {
    None => "",
    Some(items) => "    layout {\n"
      + formatExternLayoutFieldItems(fields: items, acc: "")
      + "    }\n",
  }
}

function formatExternLayoutFieldItems(
  fields: List<ExternLayoutField>,
  acc: String,
): String {
  return match fields {
    [] => acc,
    [field, ...rest] => formatExternLayoutFieldItems(
      fields: rest,
      acc: acc + "      \"" + util.escapeLiteral(s: field.foreign) + "\": "
        + formatType(ty: field.ty) + ",\n",
    ),
  }
}

function formatExternFunctionTypes(
  functionTypes: List<ExternFunctionType>,
  acc: String,
): String {
  return match functionTypes {
    [] => acc,
    [functionType, ...rest] => {
      let linear = if (functionType.linear) { produce "=" } else { produce "" }
      let piece = "  function type "
        + formatExternForeignName(name: functionType.foreign)
        + " as " + linear + functionType.local + " {\n"
        + formatExternFunctionOperations(
          operations: functionType.operations,
          acc: "",
        )
        + "  }\n"
      produce formatExternFunctionTypes(
        functionTypes: rest,
        acc: acc + piece,
      )
    },
  }
}

function formatExternFunctionOperations(
  operations: List<ExternFunctionOperation>,
  acc: String,
): String {
  return match operations {
    [] => acc,
    [operation, ...rest] => {
      let signature = match operation {
        ExternFunctionSymbol(signature: signature, parameters: _) => signature,
        ExternFunctionCall(signature: signature, parameters: _) => signature,
        ExternFunctionEnd(signature: signature) => signature,
      }
      let parameters = match operation {
        ExternFunctionSymbol(signature: _, parameters: parameters) => parameters,
        ExternFunctionCall(signature: _, parameters: parameters) => parameters,
        ExternFunctionEnd(signature: _) => [],
      }
      let head = match operation {
        ExternFunctionSymbol(signature: _, parameters: _) => "symbol",
        ExternFunctionCall(signature: _, parameters: _) => "call",
        ExternFunctionEnd(signature: _) => "end",
      }
      let piece = formatExternStorageSignature(
        head: head,
        signature: signature,
        parameters: parameters,
      )
      produce formatExternFunctionOperations(
        operations: rest,
        acc: acc + piece,
      )
    },
  }
}

function formatExternCallbacks(
  callbacks: List<ExternCallback>,
  acc: String,
): String {
  return match callbacks {
    [] => acc,
    [callback, ...rest] => formatExternCallbacks(
      callbacks: rest,
      acc: acc + "  " + (if (callback.threaded) { produce "thread " } else { produce "" })
        + "callback " + callback.functionType + " as "
        + callback.local + " implements " + callback.implementation + "\n",
    ),
  }
}

function formatExternStorageOperations(
  operations: List<ExternStorageOperation>,
  acc: String,
): String {
  return match operations {
    [] => acc,
    [operation, ...rest] => {
      let piece = match operation {
        ExternStorageZeroed(signature: signature) => formatExternStorageSignature(
          head: "zeroed",
          signature: signature,
          parameters: [],
        ),
        ExternStorageNull(signature: signature, parameters: parameters) =>
          formatExternStorageSignature(
            head: "null",
            signature: signature,
            parameters: parameters,
          ),
        ExternStorageGet(selector: selector, signature: signature, parameters: parameters) =>
          formatExternStorageSignature(
            head: "get " + formatExternStorageSelector(selector: selector),
            signature: signature,
            parameters: parameters,
          ),
        ExternStorageSet(selector: selector, signature: signature, parameters: parameters) =>
          formatExternStorageSignature(
            head: "set " + formatExternStorageSelector(selector: selector),
            signature: signature,
            parameters: parameters,
          ),
        ExternStorageTake(selector: selector, signature: signature, parameters: parameters) =>
          formatExternStorageSignature(
            head: "take " + formatExternStorageSelector(selector: selector),
            signature: signature,
            parameters: parameters,
          ),
        ExternStorageAddress(signature: signature, parameters: parameters) =>
          formatExternStorageSignature(
            head: "address",
            signature: signature,
            parameters: parameters,
          ),
        ExternViewOffset(signature: signature) => formatExternStorageSignature(
          head: "offset",
          signature: signature,
          parameters: [],
        ),
        ExternViewInterpret(signature: signature) => formatExternStorageSignature(
          head: "interpret",
          signature: signature,
          parameters: [],
        ),
        ExternStorageEnd(signature: signature) => formatExternStorageSignature(
          head: "end",
          signature: signature,
          parameters: [],
        ),
      }
      produce formatExternStorageOperations(operations: rest, acc: acc + piece)
    },
  }
}

function formatExternStorageSelector(selector: ExternStorageSelector): String {
  return match selector {
    ExternStorageValue => "value",
    ExternStorageField(name) => "\"" + util.escapeLiteral(s: name) + "\"",
    ExternStorageSlot(index) => util.intToString(n: index),
    ExternStorageIndex => "index",
    ExternStorageIndexedField(name) => "\"" + util.escapeLiteral(s: name)
      + "\" at index",
  }
}

function formatExternStorageSignature(
  head: String,
  signature: ExternFn,
  parameters: List<ExternCParameter>,
): String {
  let local = match signature.rename { None => signature.foreign, Some(name) => name }
  return "    " + head + " as " + local + formatGenerics(names: signature.generics)
    + "(" + formatExternParams(
      params: signature.params,
      mappings: parameters,
      acc: "",
      first: Yes,
    ) + "): " + formatType(ty: signature.ret) + "\n"
}

function formatExternConstants(constants: List<ExternConstant>, acc: String): String {
  return match constants {
    [] => acc,
    [constant, ...rest] => formatExternConstants(
      constants: rest,
      acc: acc + "  " + (if (constant.variable) { produce "variable" } else { produce "constant" })
        + " " + formatExternForeignName(name: constant.foreign)
        + " as " + constant.local
        + ": " + formatType(ty: constant.ty) + "\n",
    ),
  }
}

function formatExternTarget(target: ExternTarget): String {
  return match target {
    ExternWeb => "web",
    ExternPosix => "posix",
  }
}

function formatExternCFunctions(
  functions: List<ExternCFunction>,
  acc: String,
): String {
  return match functions {
    [] => acc,
    [foreignFunction, ...rest] => {
      let ExternCFunction(
        signature: signature,
        callKind: callKind,
        parameters: parameters,
        returnType: returnType,
        failure: failure,
        output: output,
      ) = foreignFunction
        let rn = match signature.rename { None => "", Some(name) => " as " + name }
        let whereBody = formatExternCWhere(
          parameters: parameters,
          returnType: returnType,
          failure: failure,
          output: output,
          acc: "",
        )
        let head = match callKind {
          ExternCFixedFunction => "function ",
          ExternCVariadicFunction => "variadic function ",
          ExternCMacroFunction => "macro function ",
        }
        let piece = "  " + head + formatExternForeignName(name: signature.foreign)
          + rn + formatGenerics(names: signature.generics)
          + "(" + formatExternParams(
            params: signature.params,
            mappings: parameters,
            acc: "",
            first: Yes,
          ) + "): "
          + formatType(ty: signature.ret)
          + (if (whereBody == "") { produce "\n" } else {
            produce " where {\n" + whereBody + "  }\n"
          })
        produce formatExternCFunctions(functions: rest, acc: acc + piece)
    },
  }
}

function formatExternCWhere(
  parameters: List<ExternCParameter>,
  returnType: Option<String>,
  failure: ExternCFailure,
  output: Option<ExternCPodOutput>,
  acc: String,
): String {
  let withParameters = formatExternCParameters(parameters: parameters, acc: acc)
  let withReturn = match returnType {
    None => withParameters,
    Some(cType) => withParameters + "    return: \"" + util.escapeLiteral(s: cType) + "\"\n",
  }
  let withOutput = match output {
    None => withReturn,
    Some(pod) => formatExternCPodOutput(output: pod, acc: withReturn),
  }
  return match failure {
    ExternCNoFailure => withOutput,
    _ => withOutput + "    failure: " + formatExternCFailure(failure: failure) + "(errno)\n",
  }
}

function formatExternCPodOutput(output: ExternCPodOutput, acc: String): String {
  let ExternCPodOutput(
    cType: cType,
    maximumBytes: maximumBytes,
    fields: fields,
    span: _,
  ) = output
  return formatExternCPodFields(
    fields: fields,
    acc: acc + "    output: pod(\"" + util.escapeLiteral(s: cType)
      + "\", maximumBytes: " + util.intToString(n: maximumBytes) + ") {\n",
  ) + "    }\n"
}

function formatExternCPodFields(
  fields: List<ExternCPodField>,
  acc: String,
): String {
  return match fields {
    [] => acc,
    [field, ...rest] => {
      let ExternCPodField(local: local, foreign: foreign, macro: macro, span: _) = field
      let transform = match macro {
        None => "",
        Some(name) => " using \"" + util.escapeLiteral(s: name) + "\"",
      }
      produce formatExternCPodFields(
        fields: rest,
        acc: acc + "      " + local + ": \"" + util.escapeLiteral(s: foreign)
          + "\"" + transform + "\n",
      )
    },
  }
}

function formatExternCParameters(
  parameters: List<ExternCParameter>,
  acc: String,
): String {
  return match parameters {
    [] => acc,
    [parameter, ...rest] => {
      let ExternCParameter(name: name, passing: passing, span: _) = parameter
      produce match passing {
        ExternCBorrowedOpaque => formatExternCParameters(parameters: rest, acc: acc),
        _ => formatExternCParameters(
          parameters: rest,
          acc: acc + "    " + name + ": " + formatExternCPassing(passing: passing) + "\n",
        ),
      }
    },
  }
}

function formatExternCPassing(passing: ExternCParameterPassing): String {
  return match passing {
    ExternCScalar => "scalar",
    ExternCBorrowedCString => "borrowedCString",
    ExternCBorrowedBytes => "borrowedBytes",
    ExternCBorrowedOpaque => "*",
  }
}

function formatExternParams(
  params: List<Param>,
  mappings: List<ExternCParameter>,
  acc: String,
  first: Pred,
): String {
  return match params {
    [] => acc,
    [param, ...rest] => {
      let borrowed = match externFormatPassing(mappings: mappings, name: param.name) {
        ExternCBorrowedOpaque => "*",
        _ => "",
      }
      let piece = param.name + ": " + borrowed + formatType(ty: param.ty)
      let next = match first { Yes => piece, No => acc + ", " + piece }
      produce formatExternParams(
        params: rest,
        mappings: mappings,
        acc: next,
        first: No,
      )
    },
  }
}

function externFormatPassing(
  mappings: List<ExternCParameter>,
  name: String,
): ExternCParameterPassing {
  return match mappings {
    [] => ExternCScalar,
    [mapping, ...rest] => if (mapping.name == name) {
      produce mapping.passing
    } else {
      produce externFormatPassing(mappings: rest, name: name)
    },
  }
}

function formatExternCFailure(failure: ExternCFailure): String {
  return match failure {
    ExternCNoFailure => "",
    ExternCNegativeErrno => "negative",
    ExternCMinusOneErrno => "minusOne",
    ExternCNonzeroErrno => "nonzero",
    ExternCNullErrno => "null",
  }
}

function formatParams(params: List<Param>): String {
  return formatParamsGo(params: params, acc: "", first: Yes)
}

function formatGenerics(names: List<String>): String {
  return match names {
    [] => "",
    _ => "<" + util.join(parts: names, sep: ", ") + ">",
  }
}

function formatParamsGo(params: List<Param>, acc: String, first: Pred): String {
  return match params {
    [] => acc,
    [p, ...rest] => {
      let piece = p.name + ": " + formatType(ty: p.ty)
      let next = match first {
        Yes => piece,
        No => acc + ", " + piece,
      }
      produce formatParamsGo(params: rest, acc: next, first: No)
    },
  }
}

export function formatType(ty: TypeExpr): String {
  return match ty {
    TEHole => "?",
    TEVoid => "void",
    TENamed(name: name, args: args, linear: lin) => {
      let sigil = if (lin) {
        produce "="
      } else {
        produce ""
      }
      produce if (match list.length(of: args) {
        Ok(n) => n == 0,
        Err(_) => true,
      }) {
        produce sigil + name
      } else {
        // Args that begin with `=` glue to `<` as `Result<=File, E>` (R-LINEAR).
        produce sigil + name + "<" + formatTypeList(args: args) + ">"
      }
    },
    TERecord(names: names, fields: fields) =>
      "{ " + formatRecordTypeFields(
        names: names,
        fields: fields,
        acc: "",
        first: Yes,
      ) + " }",
    TEFun(params: params, ret: ret) =>
      "(" + formatTypeList(args: params) + ") => " + formatType(ty: ret),
  }
}

function formatRecordTypeFields(
  names: List<String>,
  fields: List<TypeExpr>,
  acc: String,
  first: Pred,
): String {
  return match names {
    [] => acc,
    [name, ...nameRest] => match fields {
      [] => acc,
      [field, ...fieldRest] => {
        let piece = name + ": " + formatType(ty: field)
        let next = match first { Yes => piece, No => acc + ", " + piece }
        produce formatRecordTypeFields(
          names: nameRest,
          fields: fieldRest,
          acc: next,
          first: No,
        )
      },
    },
  }
}

function formatTypeList(args: List<TypeExpr>): String {
  return formatTypeListGo(args: args, acc: "", first: Yes)
}

function formatTypeListGo(args: List<TypeExpr>, acc: String, first: Pred): String {
  return match args {
    [] => acc,
    [a, ...rest] => {
      let piece = formatType(ty: a)
      let next = match first {
        Yes => piece,
        No => acc + ", " + piece,
      }
      produce formatTypeListGo(args: rest, acc: next, first: No)
    },
  }
}

function formatCtors(ctors: List<Ctor>, acc: String): String {
  return match ctors {
    [] => acc,
    [c, ...rest] => {
      let piece = "  | " + formatCtor(c: c)
      let next = acc + piece + "\n"
      produce formatCtors(ctors: rest, acc: next)
    },
  }
}

function formatCtor(c: Ctor): String {
  return match c {
    CtorNullary(name: name) => name,
    CtorPayload(name: name, ty: ty) => name + "(" + formatType(ty: ty) + ")",
    CtorShape(name: name, fields: fields) =>
      name + "(" + formatFields(fields: fields) + ")",
  }
}

function formatFields(fields: List<CtorField>): String {
  return formatFieldsGo(fields: fields, acc: "", first: Yes)
}

function formatFieldsGo(fields: List<CtorField>, acc: String, first: Pred): String {
  return match fields {
    [] => acc,
    [f, ...rest] => {
      let visibility = if (f.isPrivate) { produce "private " } else { produce "" }
      let piece = visibility + f.name + ": " + formatType(ty: f.ty)
      let next = match first {
        Yes => piece,
        No => acc + ", " + piece,
      }
      produce formatFieldsGo(fields: rest, acc: next, first: No)
    },
  }
}

function formatExternFns(fns: List<ExternFn>, acc: String): String {
  return match fns {
    [] => acc,
    [f, ...rest] => {
      let rn = match f.rename {
        None => "",
        Some(n) => " as " + n,
      }
      let piece = "  function " + formatExternForeignName(name: f.foreign)
        + rn + formatGenerics(names: f.generics)
        + "(" + formatParams(params: f.params)
        + "): " + formatType(ty: f.ret) + "\n"
      produce formatExternFns(fns: rest, acc: acc + piece)
    },
  }
}

function formatExternImplementations(
  implementations: List<ExternImpl>,
  acc: String,
): String {
  return match implementations {
    [] => acc,
    [implementation, ...rest] => formatExternImplementations(
      implementations: rest,
      acc: acc + "  " + formatExternForeignName(name: implementation.foreign)
        + (if (implementation.foreign == implementation.local) {
          produce ""
        } else {
          produce " as " + implementation.local
        }) + "\n",
    ),
  }
}

function formatExternForeignName(name: String): String {
  return if (externBareName(name: name, at: 0) == Yes) {
    produce name
  } else {
    produce "\"" + util.escapeLiteral(s: name) + "\""
  }
}

function externBareName(name: String, at: Int): Pred {
  if (at >= string.length(of: name)) {
    return if (at > 0) { produce Yes } else { produce No }
  }
  let character = util.charAt(s: name, i: at)
  let valid = if (character == "_") {
    produce No
  } else if (at == 0 && util.isUpperIdent(name: name) == Yes) {
    produce No
  } else if (at == 0) {
    produce util.isIdentStart(ch: character)
  } else {
    produce util.isIdentContinue(ch: character)
  }
  return match valid {
    No => No,
    Yes => externBareName(
      name: name,
      at: match at + 1 { Ok(value) => value, Err(_) => string.length(of: name) },
    ),
  }
}

function formatBlock(items: List<Expr>): String {
  return formatBlockAt(items: items, indent: "") + "\n"
}

function formatBlockAt(items: List<Expr>, indent: String): String {
  let child = indent + "  "
  return "{\n" + formatBlockItemsAt(
    items: items,
    indent: child,
    acc: "",
    statementsAbove: 0,
    blankAfterEarlyExit: No,
  ) + indent + "}"
}

function formatBlockItemsAt(
  items: List<Expr>,
  indent: String,
  acc: String,
  statementsAbove: Int,
  blankAfterEarlyExit: Pred,
): String {
  return match items {
    [] => acc,
    [e, ...rest] => {
      let needsExitBlank = fmtIsExit(e: e) == Yes && statementsAbove > 1
      let gap = if (needsExitBlank || blankAfterEarlyExit == Yes) {
        produce "\n"
      } else {
        produce ""
      }
      let isEarly = fmtIsEarlyExitIf(e: e)
      produce formatBlockItemsAt(
        items: rest,
        indent: indent,
        acc: acc + gap + indent + formatExprAt(e: e, indent: indent) + "\n",
        statementsAbove: if (isEarly == Yes) {
          produce 0
        } else {
          produce match statementsAbove + 1 { Ok(v) => v, Err(_) => statementsAbove }
        },
        blankAfterEarlyExit: isEarly,
      )
    },
  }
}

function fmtIsExit(e: Expr): Pred {
  return match e { EReturn(inner: _, span: _) => Yes, EProduce(inner: _, span: _) => Yes,
    EPanic(inner: _, span: _) => Yes, _ => No }
}

function fmtBlockAlwaysExits(items: List<Expr>): Pred {
  return match items {
    [] => No,
    [item, ...rest] => if (fmtExprAlwaysExits(e: item) == Yes) {
      produce Yes
    } else {
      produce fmtBlockAlwaysExits(items: rest)
    },
  }
}

function fmtBodiesAlwaysExit(bodies: List<Expr>): Pred {
  return match bodies {
    [] => No,
    [body, ...rest] => if (fmtExprAlwaysExits(e: body) == No) {
      produce No
    } else {
      produce match rest { [] => Yes, _ => fmtBodiesAlwaysExit(bodies: rest) }
    },
  }
}

function fmtExprAlwaysExits(e: Expr): Pred {
  return match e {
    EReturn(inner: _, span: _) => Yes,
    EProduce(inner: _, span: _) => Yes,
    EPanic(inner: _, span: _) => Yes,
    EBlock(items: items, span: _) => fmtBlockAlwaysExits(items: items),
    EIf(cond: _, thenItems: thenItems, elseItems: elseItems, span: _) =>
      if (fmtBlockAlwaysExits(items: thenItems) == Yes
        && fmtBlockAlwaysExits(items: elseItems) == Yes) {
        produce Yes
      } else {
        produce No
      },
    EMatch(scrut: _, pats: _, guards: _, bodies: bodies, span: _) => fmtBodiesAlwaysExit(bodies: bodies),
    _ => No,
  }
}

function fmtIsEarlyExitIf(e: Expr): Pred {
  return match e {
    EIf(cond: _, thenItems: thenItems, elseItems: [], span: _) =>
      fmtBlockAlwaysExits(items: thenItems),
    EProduce(inner: inner, span: _) => match inner {
      EIf(cond: _, thenItems: thenItems, elseItems: [], span: _) =>
        fmtBlockAlwaysExits(items: thenItems),
      _ => No,
    },
    _ => No,
  }
}

type PureConditional = PureConditional(thenExpr: Expr, elseExpr: Expr)

/// Pure expression-position conditionals use the canonical ternary surface.
/// `produce` wrappers are expression packaging and are removed here. Direct
/// `return` arms remain statements and use the early-return layout instead.
function fmtPureConditional(
  thenItems: List<Expr>,
  elseItems: List<Expr>,
): Option<PureConditional> {
  return match thenItems {
    [thenItem] => match elseItems {
      [elseItem] => match fmtUnwrapExit(e: thenItem) {
        None => None,
        Some(thenExpr) => match fmtUnwrapExit(e: elseItem) {
          None => None,
          Some(elseExpr) => Some(PureConditional(
            thenExpr: thenExpr,
            elseExpr: elseExpr,
          )),
        },
      },
      _ => None,
    },
    _ => None,
  }
}

function fmtUnwrapExit(e: Expr): Option<Expr> {
  return match e {
    EProduce(inner: inner, span: _) => Some(inner),
    _ => None,
  }
}

function fmtStripFinalNl(s: String): String {
  let n = string.length(of: s)
  if (n > 0 && util.endsWith(s: s, suffix: "\n") == Yes) {
    return string.slice(of: s, from: 0, to: match n - 1 { Ok(v) => v, Err(_) => n })
  } else {
    return s
  }
}

export function formatExpr(e: Expr): String {
  return formatExprAt(e: e, indent: "")
}

function formatExprAt(e: Expr, indent: String): String {
  return match e {
    EInt(value: v, span: _) => util.intToString(n: v),
    EFloat(value: text, span: _) => text,
    EBool(value: v, span: _) => if (v) {
      produce "true"
    } else {
      produce "false"
    },
    EStr(value: v, span: _) => "\"" + util.escapeLiteral(s: v) + "\"",
    ETemplate(tag: tag, parts: parts, holes: holes, span: _) =>
      match tag {
        None => "`" + formatTemplate(parts: parts, holes: holes, acc: "") + "`",
        Some(callee) => formatExprAt(e: callee, indent: indent) + "`"
          + formatTemplate(parts: parts, holes: holes, acc: "") + "`",
      },
    EVar(name: name, span: _) => name,
    ECall(callee: callee, argLabels: labels, argVals: vals, span: _) => {
      let dictLiteral = formatDictFromCall(
        callee: callee,
        labels: labels,
        vals: vals,
        indent: indent,
      )
      produce match dictLiteral {
        Some(text) => text,
        None => match formatUnaryLabeledCall(e: e, indent: indent) {
          Some(text) => text,
          None => {
            let head = formatExprPrec(e: callee, indent: indent, parent: 11)
            let flat = formatArgsAt(labels: labels, vals: vals, indent: indent, multiline: No)
            let candidate = head + "(" + flat + ")"
            produce if (string.length(of: indent + candidate) <= 100
              && util.contains(s: candidate, needle: "\n") == No) {
              produce candidate
            } else {
              produce head + "(\n" + formatArgsAt(
                labels: labels,
                vals: vals,
                indent: indent,
                multiline: Yes,
              ) + indent + ")"
            }
          },
        },
      }
    },
    EBinary(op: op, left: left, right: right, span: _) => {
      let precedence = binPrecedence(op: op)
      produce formatExprPrec(e: left, indent: indent, parent: precedence)
        + " " + formatBinOp(op: op) + " "
        + formatExprPrec(
          e: right,
          indent: indent,
          parent: match precedence + 1 { Ok(v) => v, Err(_) => precedence },
        )
    },
    EUnary(op: op, operand: operand, span: _) =>
      formatUnaOp(op: op) + formatExprPrec(e: operand, indent: indent, parent: 10),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => "*"
      + formatExprPrec(e: storage, indent: indent, parent: 10)
      + " atBytes " + formatExprPrec(e: offset, indent: indent, parent: 10),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => {
      produce match fmtPureConditional(thenItems: thenItems, elseItems: elseItems) {
        Some(pure) => formatExprPrec(e: cond, indent: indent, parent: 2) + " ? "
          + formatExprPrec(e: pure.thenExpr, indent: indent, parent: 2) + " : "
          + formatExprPrec(e: pure.elseExpr, indent: indent, parent: 2),
        None => {
          let core = "if (" + formatExprAt(e: cond, indent: indent) + ") "
            + formatBlockAt(items: thenItems, indent: indent)
          produce if (match elseItems { [] => false, _ => true }
            && fmtBlockAlwaysExits(items: thenItems) == Yes) {
            // Once the then branch exits, the else wrapper carries no
            // control-flow information. Print the fallthrough at the same
            // block level with one separating blank line.
            produce core + "\n\n" + fmtStripFinalNl(s: formatBlockItemsAt(
              items: elseItems,
              indent: indent,
              acc: "",
              statementsAbove: 0,
              blankAfterEarlyExit: No,
            ))
          } else {
            produce match elseItems {
              [] => core,
              [nested] => match nested {
                EIf(cond: _, thenItems: _, elseItems: _, span: _) =>
                  core + " else " + formatExprAt(e: nested, indent: indent),
                _ => core + " else " + formatBlockAt(items: elseItems, indent: indent),
              },
              _ => core + " else " + formatBlockAt(items: elseItems, indent: indent),
            }
          }
        },
      }
    },
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) =>
      formatExprPrec(e: cond, indent: indent, parent: 2) + " ? "
        + formatExprPrec(e: thenExpr, indent: indent, parent: 2) + " : "
        + formatExprPrec(e: elseExpr, indent: indent, parent: 2),
    EMatch(scrut: scrut, pats: pats, guards: guards, bodies: bodies, span: _) => {
      let head = "match " + formatExprAt(e: scrut, indent: indent)
      let bars = formatBarArms(
        pats: pats,
        guards: guards,
        bodies: bodies,
        indent: indent,
        acc: head,
        possible: Yes,
      )
      produce if (bars.possible == Yes
        && string.length(of: indent + bars.text) <= 100) {
        produce bars.text
      } else {
        produce head + " {\n" + formatArmsAt(
          pats: pats,
          guards: guards,
          bodies: bodies,
          indent: indent + "  ",
          acc: "",
        ) + indent + "}"
      }
    },
    EBlock(items: items, span: _) => formatBlockAt(items: items, indent: indent),
    ELet(name: name, linear: lin, ty: ty, value: value, span: _) => {
      let ann = match ty {
        None => "",
        Some(t) => ": " + formatType(ty: t),
      }
      let sigil = if (lin) {
        produce "="
      } else {
        produce ""
      }
      produce "let " + sigil + name + ann + " = " + formatExprAt(e: value, indent: indent)
    },
    ELetPattern(pat: pat, value: value, span: _) =>
      "let " + formatPat(pat: pat) + " = " + formatExprAt(e: value, indent: indent),
    ELambda(params: params, body: body, span: _) =>
      "(" + formatLambdaParams(params: params, acc: "", first: Yes) + ") => "
        + formatExprAt(e: body, indent: indent),
    EList(items: items, span: _) => "[" + formatExprListAt(items: items, indent: indent) + "]",
    ERecord(names: names, vals: vals, span: _) =>
      "{ " + formatRecordAt(names: names, vals: vals, indent: indent) + " }",
    EDict(keys: keys, vals: vals, span: _) =>
      if (match keys { [] => true, _ => false }) {
        produce "{}"
      } else {
        produce "{ " + formatDictAt(keys: keys, vals: vals, indent: indent, acc: "") + " }"
      },
    EField(base: base, name: name, span: _) =>
      formatExprPrec(e: base, indent: indent, parent: 11) + "." + name,
    EOptionalField(base: base, name: name, span: _) =>
      formatExprPrec(e: base, indent: indent, parent: 11) + "?." + name,
    EIndex(base: base, index: index, span: _) =>
      formatExprPrec(e: base, indent: indent, parent: 11) + "["
        + formatExprAt(e: index, indent: indent) + "]",
    EPipe(op: op, subject: subject, stage: stage, span: _) =>
      formatExprPrec(e: subject, indent: indent, parent: 1) + match op {
        PipeNormal => " |> ",
        PipeOptional => " |?> ",
      } + formatExprPrec(e: stage, indent: indent, parent: 2),
    ETry(inner: inner, span: _) => "try " + formatExprPrec(e: inner, indent: indent, parent: 1),
    EAwait(inner: inner, span: _) => "await " + formatExprPrec(e: inner, indent: indent, parent: 10),
    EReturn(inner: inner, span: _) => "return " + formatExprAt(e: inner, indent: indent),
    EProduce(inner: inner, span: _) => "produce " + formatExprAt(e: inner, indent: indent),
    EPanic(inner: inner, span: _) => "panic(" + formatExprAt(e: inner, indent: indent) + ")",
    EInspect(inner: inner, span: _) => "inspect(" + formatExprAt(e: inner, indent: indent) + ")",
  }
}

function formatExprPrec(e: Expr, indent: String, parent: Int): String {
  let text = formatExprAt(e: e, indent: indent)
  if (exprPrecedence(e: e) < parent) {
    return "(" + text + ")"
  } else {
    return text
  }
}

/// Normal source formatting canonicalizes nested unary labeled calls as pipes.
/// Proof expressions use `formatProofExprAt` so law-call ASTs remain calls.
function formatUnaryLabeledCall(e: Expr, indent: String): Option<String> {
  if (isNestedUnaryLabeledCall(e: e) == No) {
    return None
  } else {
    return Some(formatUnaryLabeledChain(e: e, indent: indent))
  }
}

function isNestedUnaryLabeledCall(e: Expr): Pred {
  return match e {
    ECall(callee: _, argLabels: [outerLabel], argVals: [value], span: _) =>
      if (outerLabel == "") {
        produce No
      } else {
        produce match value {
          ECall(callee: _, argLabels: [innerLabel], argVals: [_], span: _) =>
            if (innerLabel == "") { produce No } else { produce Yes },
          _ => No,
        }
      },
    _ => No,
  }
}

function formatUnaryLabeledChain(e: Expr, indent: String): String {
  return match e {
    ECall(callee: callee, argLabels: [label], argVals: [value], span: _) =>
      if (label == "") {
        produce formatExprAt(e: e, indent: indent)
      } else {
        let subject = match value {
          ECall(callee: _, argLabels: [innerLabel], argVals: [_], span: _) =>
            if (innerLabel == "") {
              produce formatExprPrec(e: value, indent: indent, parent: 1)
            } else {
              produce formatUnaryLabeledChain(e: value, indent: indent)
            },
          _ => formatExprPrec(e: value, indent: indent, parent: 1),
        }
        produce subject + " |> "
          + formatExprPrec(e: callee, indent: indent, parent: 2)
      },
    _ => formatExprAt(e: e, indent: indent),
  }
}

function exprPrecedence(e: Expr): Int {
  return match e {
    EPipe(op: _, subject: _, stage: _, span: _) => 1,
    ETernary(cond: _, thenExpr: _, elseExpr: _, span: _) => 2,
    EBinary(op: op, left: _, right: _, span: _) => binPrecedence(op: op),
    EIf(cond: _, thenItems: _, elseItems: _, span: _) => 0,
    EMatch(scrut: _, pats: _, guards: _, bodies: _, span: _) => 0,
    ELambda(params: _, body: _, span: _) => 0,
    EUnary(op: _, operand: _, span: _) => 10,
    EExternBorrowAtBytes(storage: _, offset: _, span: _) => 10,
    ECall(callee: _, argLabels: _, argVals: _, span: _) =>
      if (isNestedUnaryLabeledCall(e: e) == Yes) { produce 1 } else { produce 11 },
    EField(base: _, name: _, span: _) => 11,
    EOptionalField(base: _, name: _, span: _) => 11,
    EIndex(base: _, index: _, span: _) => 11,
    _ => 12,
  }
}

function binPrecedence(op: BinOp): Int {
  return match op {
    OpOr => 3,
    OpAnd => 4,
    OpCoalesce => 5,
    OpEq => 6,
    OpNe => 6,
    OpLt => 7,
    OpLe => 7,
    OpGt => 7,
    OpGe => 7,
    OpAdd => 8,
    OpSub => 8,
    OpMul => 9,
    OpDiv => 9,
    OpRem => 9,
  }
}

type BarFormat = BarFormat(text: String, possible: Pred)

function formatBarArms(
  pats: List<Pattern>,
  guards: List<Option<Expr>>,
  bodies: List<Expr>,
  indent: String,
  acc: String,
  possible: Pred,
): BarFormat {
  return match pats {
    [] => BarFormat(text: acc, possible: possible),
    [pat, ...patRest] => match guards {
      [] => BarFormat(text: acc, possible: No),
      [guard, ...guardRest] => match bodies {
        [] => BarFormat(text: acc, possible: No),
        [body, ...bodyRest] => {
          let rendered = formatExprAt(e: body, indent: indent)
          let guardText = match guard {
            None => "",
            Some(condition) => " if " + formatGuardExpr(e: condition, indent: indent),
          }
          let okay = if (possible == Yes
            && util.contains(s: rendered, needle: "\n") == No
            && util.contains(s: guardText, needle: "\n") == No) {
            produce Yes
          } else {
            produce No
          }
          produce formatBarArms(
            pats: patRest,
            guards: guardRest,
            bodies: bodyRest,
            indent: indent,
            acc: acc + " | " + formatPat(pat: pat) + guardText + " => " + rendered,
            possible: okay,
          )
        },
      },
    },
  }
}

function formatArmsAt(
  pats: List<Pattern>,
  guards: List<Option<Expr>>,
  bodies: List<Expr>,
  indent: String,
  acc: String,
): String {
  return match pats {
    [] => acc,
    [pat, ...patRest] => match guards {
      [] => acc,
      [guard, ...guardRest] => match bodies {
        [] => acc,
        [body, ...bodyRest] => formatArmsAt(
          pats: patRest,
          guards: guardRest,
          bodies: bodyRest,
          indent: indent,
          acc: acc + indent + formatPat(pat: pat) + match guard {
            None => "",
            Some(condition) => " if " + formatGuardExpr(e: condition, indent: indent),
          } + " => " + formatExprAt(e: body, indent: indent) + ",\n",
        ),
      },
    },
  }
}

function formatGuardExpr(e: Expr, indent: String): String {
  return match e {
    ELambda(params: _, body: _, span: _) => "(" + formatExprAt(e: e, indent: indent) + ")",
    _ => formatExprAt(e: e, indent: indent),
  }
}

function formatLambdaParams(params: List<Param>, acc: String, first: Pred): String {
  return match params {
    [] => acc,
    [param, ...rest] => {
      let annotation = match param.ty { TEHole => "", _ => ": " + formatType(ty: param.ty) }
      let piece = param.name + annotation
      produce formatLambdaParams(
        params: rest,
        acc: match first { Yes => piece, No => acc + ", " + piece },
        first: No,
      )
    },
  }
}

function formatArgsAt(
  labels: List<String>,
  vals: List<Expr>,
  indent: String,
  multiline: Pred,
): String {
  return formatArgsAtGo(
    labels: labels,
    vals: vals,
    indent: indent,
    multiline: multiline,
    acc: "",
    first: Yes,
  )
}

type DictFromFormat = DictFromFormat(text: String, possible: Pred)

function formatDictFromCall(
  callee: Expr,
  labels: List<String>,
  vals: List<Expr>,
  indent: String,
): Option<String> {
  return match callee {
    EField(base: EVar(name: "dict", span: _), name: "from", span: _) => match findFmtArg(
      wanted: "entries",
      labels: labels,
      vals: vals,
    ) {
      Some(EList(items: entries, span: _)) => {
        let rendered = formatDictFromEntries(entries: entries, indent: indent, acc: "")
        produce if (rendered.possible == Yes) {
          produce Some(if (rendered.text == "") {
            produce "{}"
          } else {
            produce "{ " + rendered.text + " }"
          })
        } else {
          produce None
        }
      },
      _ => None,
    },
    _ => None,
  }
}

function findFmtArg(
  wanted: String,
  labels: List<String>,
  vals: List<Expr>,
): Option<Expr> {
  return match labels {
    [] => None,
    [label, ...labelRest] => match vals {
      [] => None,
      [value, ...valueRest] => if (label == wanted) {
        produce Some(value)
      } else {
        produce findFmtArg(wanted: wanted, labels: labelRest, vals: valueRest)
      },
    },
  }
}

function formatDictFromEntries(
  entries: List<Expr>,
  indent: String,
  acc: String,
): DictFromFormat {
  return match entries {
    [] => DictFromFormat(text: acc, possible: Yes),
    [entry, ...rest] => match entry {
      ECall(callee: EVar(name: "Entry", span: _), argLabels: labels, argVals: vals, span: _) =>
        match findFmtArg(wanted: "key", labels: labels, vals: vals) {
          None => DictFromFormat(text: acc, possible: No),
          Some(key) => match findFmtArg(wanted: "value", labels: labels, vals: vals) {
            None => DictFromFormat(text: acc, possible: No),
            Some(value) => {
              let piece = formatExprAt(e: key, indent: indent) + ": "
                + formatExprAt(e: value, indent: indent)
              produce formatDictFromEntries(
                entries: rest,
                indent: indent,
                acc: if (acc == "") { produce piece } else { produce acc + ", " + piece },
              )
            },
          },
        },
      _ => DictFromFormat(text: acc, possible: No),
    },
  }
}

function formatArgsAtGo(
  labels: List<String>,
  vals: List<Expr>,
  indent: String,
  multiline: Pred,
  acc: String,
  first: Pred,
): String {
  return match labels {
    [] => acc,
    [label, ...labelRest] => match vals {
      [] => acc,
      [value, ...valueRest] => {
        let valueText = formatExprAt(e: value, indent: indent + "  ")
        let piece = if (label == "") {
          produce valueText
        } else {
          produce match value {
            EVar(name: name, span: _) => if (name == label) {
              produce name
            } else {
              produce label + ": " + valueText
            },
            _ => label + ": " + valueText,
          }
        }
        let next = match multiline {
          Yes => acc + indent + "  " + piece + ",\n",
          No => match first { Yes => piece, No => acc + ", " + piece },
        }
        produce formatArgsAtGo(
          labels: labelRest,
          vals: valueRest,
          indent: indent,
          multiline: multiline,
          acc: next,
          first: No,
        )
      },
    },
  }
}

function formatExprListAt(items: List<Expr>, indent: String): String {
  return match items {
    [] => "",
    [first, ...rest] => formatExprListAtRest(
      items: rest,
      indent: indent,
      acc: formatExprAt(e: first, indent: indent),
    ),
  }
}

function formatExprListAtRest(items: List<Expr>, indent: String, acc: String): String {
  return match items {
    [] => acc,
    [item, ...rest] => formatExprListAtRest(
      items: rest,
      indent: indent,
      acc: acc + ", " + formatExprAt(e: item, indent: indent),
    ),
  }
}

function formatRecordAt(
  names: List<String>,
  vals: List<Expr>,
  indent: String,
): String {
  return match names {
    [] => "",
    [name, ...nameRest] => match vals {
      [] => "",
      [value, ...valueRest] => formatRecordAtRest(
        names: nameRest,
        vals: valueRest,
        indent: indent,
        acc: name + ": " + formatExprAt(e: value, indent: indent),
      ),
    },
  }
}

function formatRecordAtRest(
  names: List<String>,
  vals: List<Expr>,
  indent: String,
  acc: String,
): String {
  return match names {
    [] => acc,
    [name, ...nameRest] => match vals {
      [] => acc,
      [value, ...valueRest] => formatRecordAtRest(
        names: nameRest,
        vals: valueRest,
        indent: indent,
        acc: acc + ", " + name + ": " + formatExprAt(e: value, indent: indent),
      ),
    },
  }
}

function formatDictAt(
  keys: List<Expr>,
  vals: List<Expr>,
  indent: String,
  acc: String,
): String {
  return match keys {
    [] => acc,
    [key, ...keyRest] => match vals {
      [] => acc,
      [value, ...valueRest] => {
        let piece = formatExprAt(e: key, indent: indent) + ": "
          + formatExprAt(e: value, indent: indent)
        produce formatDictAt(
          keys: keyRest,
          vals: valueRest,
          indent: indent,
          acc: if (acc == "") { produce piece } else { produce acc + ", " + piece },
        )
      },
    },
  }
}

function formatTemplate(
  parts: List<String>,
  holes: List<Expr>,
  acc: String,
): String {
  return match parts {
    [] => acc,
    [part, ...partRest] => match holes {
      [] => acc + part,
      [hole, ...holeRest] => formatTemplate(
        parts: partRest,
        holes: holeRest,
        acc: acc + part + "${" + formatExpr(e: hole) + "}",
      ),
    },
  }
}

function formatBinOp(op: BinOp): String {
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

function formatUnaOp(op: UnaOp): String {
  return match op {
    UNeg => "-",
    UNot => "!",
    UBorrow => "*",
  }
}

function formatArgs(labels: List<String>, vals: List<Expr>): String {
  return formatArgsGo(labels: labels, vals: vals, acc: "", first: Yes)
}

function formatArgsGo(
  labels: List<String>,
  vals: List<Expr>,
  acc: String,
  first: Pred,
): String {
  return match labels {
    [] => acc,
    [lab, ...lrest] => match vals {
      [] => acc,
      [v, ...vrest] => {
        let valueText = formatExpr(e: v)
        let piece = if (lab == "") {
          produce valueText
        } else {
          produce match v {
            EVar(name: name, span: _) => if (name == lab) {
              produce name
            } else {
              produce lab + ": " + valueText
            },
            _ => lab + ": " + valueText,
          }
        }
        let next = match first {
          Yes => piece,
          No => acc + ", " + piece,
        }
        produce formatArgsGo(labels: lrest, vals: vrest, acc: next, first: No)
      },
    },
  }
}

function formatExprList(items: List<Expr>): String {
  return formatExprListGo(items: items, acc: "", first: Yes)
}

function formatExprListGo(items: List<Expr>, acc: String, first: Pred): String {
  return match items {
    [] => acc,
    [e, ...rest] => {
      let piece = formatExpr(e: e)
      let next = match first {
        Yes => piece,
        No => acc + ", " + piece,
      }
      produce formatExprListGo(items: rest, acc: next, first: No)
    },
  }
}

function formatRecord(names: List<String>, vals: List<Expr>): String {
  return formatRecordGo(names: names, vals: vals, acc: "", first: Yes)
}

function formatRecordGo(
  names: List<String>,
  vals: List<Expr>,
  acc: String,
  first: Pred,
): String {
  return match names {
    [] => acc,
    [n, ...nrest] => match vals {
      [] => acc,
      [v, ...vrest] => {
        let piece = n + ": " + formatExpr(e: v)
        let next = match first {
          Yes => piece,
          No => acc + ", " + piece,
        }
        produce formatRecordGo(names: nrest, vals: vrest, acc: next, first: No)
      },
    },
  }
}

function formatArms(pats: List<Pattern>, bodies: List<Expr>, acc: String): String {
  return match pats {
    [] => acc,
    [pat, ...prest] => match bodies {
      [] => acc,
      [body, ...brest] => formatArms(
        pats: prest,
        bodies: brest,
        acc: acc + "  " + formatPat(pat: pat) + " => " + formatExpr(e: body) + ",\n",
      ),
    },
  }
}

function formatPat(pat: Pattern): String {
  return match pat {
    PWild => "_",
    PBind(name: name, linear: lin) => if (lin) {
      produce "=" + name
    } else {
      produce name
    },
    PLitInt(value: v) => util.intToString(n: v),
    PLitStr(value: v) => "\"" + util.escapeLiteral(s: v) + "\"",
    PLitBool(value: v) => if (v) {
      produce "true"
    } else {
      produce "false"
    },
    PLitVoid => "void",
    PCtor(name: name, args: args) => if (match list.length(of: args) {
      Ok(n) => n == 0,
      Err(_) => true,
    }) {
      produce name
    } else {
      produce name + "(" + formatPatList(pats: args) + ")"
    },
    PList(items: items, rest: rest) => {
      let core = formatPatList(pats: items)
      produce match rest {
        None => "[" + core + "]",
        Some(name) => if (core == "") {
          produce "[..." + name + "]"
        } else {
          produce "[" + core + ", ..." + name + "]"
        },
      }
    },
  }
}

function formatPatList(pats: List<Pattern>): String {
  return formatPatListGo(pats: pats, acc: "", first: Yes)
}

function formatPatListGo(pats: List<Pattern>, acc: String, first: Pred): String {
  return match pats {
    [] => acc,
    [p, ...rest] => {
      let piece = formatPat(pat: p)
      let next = match first {
        Yes => piece,
        No => acc + ", " + piece,
      }
      produce formatPatListGo(pats: rest, acc: next, first: No)
    },
  }
}
