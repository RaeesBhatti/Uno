// Formatter — pretty-print AST (self-hosted kernel).
// Not layout-identical to host `uno fmt`; produces canonical readable form.

import "uno:list"
import "uno:string"
import "file:./util.uno" as util
import "file:./operators.uno" as operators
import "file:./token.uno" as token
import { type Pred, Yes, No } from "file:./util.uno"
import "file:./ast.uno" as ast
import {
  type Module,
  type Decl,
  type Expr,
  type NamedValue,
  type LabeledValue,
  LabeledValue,
  type MatchArm,
  type DictionaryEntry,
  type TemplateInterpolation,
  PAlias,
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
  PResolvedCtor,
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
  Exported,
  LitTrue,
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
        item: if (item.isType == Yes) {
          produce if (item.linear == Linear) {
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
      let visibility = if (exported == Exported) { produce "export " } else { produce "" }
      let effect = if (isAsync == Yes) { produce "async " } else { produce "" }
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
      let head = if (exported == Exported) {
        produce "export let "
      } else {
        produce "let "
      }
      let sigil = if (lin == Linear) {
        produce "="
      } else {
        produce ""
      }
      produce formatPrefixedExpr(e: value, prefix: head + sigil + name + ann + " = ", indent: "", proof: No) + "\n"
    },
    DTypeEquation(name: name, linear: lin, generics: generics, rhs: rhs, exported: exported, span: _) =>
      (if (exported == Exported) { produce "export " } else { produce "" })
        + "type " + (if (lin == Linear) { produce "=" } else { produce "" }) + name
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
    ) => (if (exported == Exported) { produce "export " } else { produce "" })
      + "type " + (if (lin == Linear) { produce "=" } else { produce "" }) + name
      + formatGenerics(names: generics)
      + " = { " + util.join(parts: constructors, sep: ", ")
      + " } of " + parent + "\n",
    DType(name: name, linear: lin, generics: generics, ctors: ctors, exported: exported, span: _) => {
      let sigil = if (lin == Linear) {
        produce "="
      } else {
        produce ""
      }
      produce if (exported == Exported) {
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
          produce formatProofExprPrec(e: left, indent: "  ", parent: operators.leftOperandMin(op: OpEq))
            + "\n  == " + formatProofExprPrec(
              e: right,
              indent: "  ",
              parent: operators.binary(op: OpEq).rightBinding,
            )
        } else {
          produce flat
        },
        _ => flat,
      }
      produce (if (exported == Exported) { produce "export " } else { produce "" })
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
    ETemplate(tag: tag, head: head, interpolations: interpolations, span: _) => match tag {
      None => "`" + formatProofTemplate(interpolations: interpolations, indent: indent, acc: escapeTemplateText(rest: head, acc: "")) + "`",
      Some(callee) => formatProofExprPrec(e: callee, indent: indent, parent: operators.postfixBinding) + "`"
        + formatProofTemplate(interpolations: interpolations, indent: indent, acc: escapeTemplateText(rest: head, acc: "")) + "`",
    },
    ECall(callee: callee, args: args, span: _) => {
      let head = formatProofExprPrec(e: callee, indent: indent, parent: operators.postfixBinding)
      let flat = formatProofExprArgs(
        args: args,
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
          args: args,
          indent: indent,
          multiline: Yes,
          acc: "",
          first: Yes,
        ) + indent + ")"
      }
    },
    EBinary(op: op, left: left, right: right, span: _) => {
      let syntax = operators.binary(op: op)
      produce formatProofExprPrec(e: left, indent: indent, parent: operators.leftOperandMin(op: op))
        + " " + formatBinOp(op: op) + " "
        + formatProofExprPrec(
          e: right,
          indent: indent,
          parent: syntax.rightBinding,
        )
    },
    EUnary(op: op, operand: operand, span: _) =>
      formatUnaOp(op: op) + formatProofExprPrec(e: operand, indent: indent, parent: operators.postfixBinding),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => "*"
      + formatProofExprPrec(e: storage, indent: indent, parent: operators.postfixBinding)
      + " atBytes " + formatProofExprPrec(e: offset, indent: indent, parent: 0),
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
      formatProofExprPrec(e: cond, indent: indent, parent: operators.tighterThan(binding: operators.ternaryBinding)) + " ? "
        + formatProofExprPrec(e: thenExpr, indent: indent, parent: 0) + " : "
        + formatProofExprPrec(e: elseExpr, indent: indent, parent: operators.ternaryBinding),
    EMatch(scrut: scrut, arms: arms, span: _) =>
      "match " + formatProofExprAt(e: scrut, indent: indent) + " {\n"
        + formatProofExprArms(
          arms: arms,
          indent: indent + "  ",
          acc: "",
        ) + indent + "}",
    EBlock(items: items, span: _) => formatProofBlockAt(items: items, indent: indent),
    ELet(name: name, linear: linear, ty: ty, value: value, span: _) => {
      let annotation = match ty { None => "", Some(valueType) => ": " + formatType(ty: valueType) }
      let sigil = if (linear == Linear) { produce "=" } else { produce "" }
      produce formatPrefixedExpr(e: value, prefix: "let " + sigil + name + annotation + " = ", indent: indent, proof: Yes)
    },
    ELetPattern(pat: pattern, value: value, span: _) =>
      formatPrefixedExpr(e: value, prefix: "let " + formatPat(pat: pattern) + " = ", indent: indent, proof: Yes),
    ELambda(params: params, body: body, span: _) => {
      let text = formatProofExprAt(e: body, indent: indent)
      produce "(" + formatLambdaParams(params: params, acc: "", first: Yes) + ") => "
        + match body {
          ERecord(fields: _, span: _) => "(" + text + ")",
          _ => text,
        }
    },
    EList(items: items, span: _) => "[" + formatProofExprList(items: items, indent: indent) + "]",
    ERecord(fields: fields, span: _) =>
      "{ " + formatProofRecord(fields: fields, indent: indent, acc: "") + " }",
    EDict(entries: entries, span: _) => if (match entries { [] => true, _ => false }) {
      produce "{}"
    } else {
      produce "{ " + formatProofDict(entries: entries, indent: indent, acc: "") + " }"
    },
    EField(base: base, name: name, span: _) =>
      formatProofExprPrec(e: base, indent: indent, parent: operators.postfixBinding) + "." + name,
    EOptionalField(base: base, name: name, span: _) =>
      formatProofExprPrec(e: base, indent: indent, parent: operators.postfixBinding) + "?." + name,
    EIndex(base: base, index: index, span: _) =>
      formatProofExprPrec(e: base, indent: indent, parent: operators.postfixBinding) + "["
        + formatProofExprAt(e: index, indent: indent) + "]",
    EPipe(op: _, subject: _, stage: _, span: _) => formatPipelineAt(e: e, indent: indent, proof: Yes, column: string.length(of: indent)),
    ETry(inner: inner, span: _) => "try " + formatProofExprPrec(e: inner, indent: indent, parent: 0),
    EAwait(inner: inner, span: _) => "await " + formatProofExprPrec(e: inner, indent: indent, parent: operators.postfixBinding),
    EReturn(inner: inner, span: _) => formatPrefixedExpr(e: inner, prefix: "return ", indent: indent, proof: Yes),
    EProduce(inner: inner, span: _) => formatPrefixedExpr(e: inner, prefix: "produce ", indent: indent, proof: Yes),
    EPanic(inner: inner, span: _) => "panic(" + formatProofExprAt(e: inner, indent: indent) + ")",
    EInspect(inner: inner, span: _) => "inspect(" + formatProofExprAt(e: inner, indent: indent) + ")",
  }
}

function formatProofExprPrec(e: Expr, indent: String, parent: Int): String {
  let text = formatProofExprAt(e: e, indent: indent)
  return if (exprPrecedence(e: e) < parent) {
    produce "(" + text + ")"
  } else {
    produce text
  }
}

function formatProofExprArgs(args: List<LabeledValue<Expr>>, indent: String, multiline: Pred, acc: String, first: Pred): String {
  return match args {
    [] => acc,
    [argument, ...rest] => {
      let valueText = formatProofExprAt(e: argument.value, indent: indent + "  ")
      let piece = match argument.label { None => valueText, Some(label) => label + ": " + valueText }
      let next = match multiline { Yes => acc + indent + "  " + piece + ",\n", No => match first { Yes => piece, No => acc + ", " + piece } }
      produce formatProofExprArgs(args: rest, indent: indent, multiline: multiline, acc: next, first: No)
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

function formatProofRecord(fields: List<NamedValue<Expr>>, indent: String, acc: String): String {
  return match fields {
    [] => acc,
    [field, ...rest] => {
      let piece = formatRecordFieldName(name: field.name) + ": " + formatProofExprAt(e: field.value, indent: indent)
      produce formatProofRecord(fields: rest, indent: indent, acc: if (acc == "") { produce piece } else { produce acc + ", " + piece })
    },
  }
}

function formatProofDict(entries: List<DictionaryEntry>, indent: String, acc: String): String {
  return match entries {
    [] => acc,
    [entry, ...rest] => {
      let piece = formatProofExprAt(e: entry.key, indent: indent) + ": " + formatProofExprAt(e: entry.value, indent: indent)
      produce formatProofDict(entries: rest, indent: indent, acc: if (acc == "") { produce piece } else { produce acc + ", " + piece })
    },
  }
}

function formatProofTemplate(interpolations: List<TemplateInterpolation>, indent: String, acc: String): String {
  return match interpolations {
    [] => acc,
    [item, ...rest] => formatProofTemplate(interpolations: rest, indent: indent, acc: acc + "${" + formatProofExprAt(e: item.value, indent: indent) + "}" + escapeTemplateText(rest: item.followingText, acc: "")),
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

function formatProofExprArms(arms: List<MatchArm>, indent: String, acc: String): String {
  return match arms {
    [] => acc,
    [arm, ...rest] => formatProofExprArms(arms: rest, indent: indent,
      acc: acc + indent + formatPat(pat: arm.pattern) + match arm.guard { None => "", Some(condition) => " if " + formatProofExprAt(e: condition, indent: indent) } + " => " + formatProofExprAt(e: arm.body, indent: indent) + ",\n"),
  }
}

function formatProofStepAt(step: ProofStep, indent: String): String {
  return match step {
    ProofDefinition(span: _) => "by definition",
    ProofUse(
      call: ECall(callee: EVar(name: "by", span: _), args: args, span: _),
      span: _,
    ) => "by " + formatProofUseByCall(
      args: args,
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
        isStart: Yes,
      )
        + "\n" + formatProofCalcStepsAt(steps: steps, indent: indent + "  ", acc: "")
        + indent + "}",
  }
}

function formatProofCalcExpr(e: Expr, indent: String, isStart: Pred): String {
  let expression = formatProofExprAt(e: e, indent: indent)
  return if (isStart == Yes && proofCalcHasTopLevelEq(e: e, parent: 0) == Yes) {
    produce "(" + expression + ")"
  } else {
    produce expression
  }
}

/// The calc start is followed by a top-level `==` proof separator. Parenthesize
/// only when the expression formatter would emit another top-level `==` first.
function proofCalcHasTopLevelEq(e: Expr, parent: Int): Pred {
    if (exprPrecedence(e: e) < parent) {
    return No
  }
  return match e {
    EBinary(op: OpEq, left: _, right: _, span: _) => Yes,
    EBinary(op: op, left: left, right: right, span: _) => {
      let syntax = operators.binary(op: op)
      let leftHasEq = proofCalcHasTopLevelEq(e: left, parent: operators.leftOperandMin(op: op))
      produce if (leftHasEq == Yes) {
        produce Yes
      } else {
        produce proofCalcHasTopLevelEq(
          e: right,
          parent: syntax.rightBinding,
        )
      }
    },
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) => {
      let condHasEq = proofCalcHasTopLevelEq(e: cond, parent: operators.tighterThan(binding: operators.ternaryBinding))
      let thenHasEq = if (condHasEq == Yes) {
        produce Yes
      } else {
        produce proofCalcHasTopLevelEq(e: thenExpr, parent: 0)
      }
      produce if (thenHasEq == Yes) {
        produce Yes
      } else {
        produce proofCalcHasTopLevelEq(e: elseExpr, parent: operators.ternaryBinding)
      }
    },
    EPipe(op: _, subject: subject, stage: stage, span: _) => {
      let subjectHasEq = proofCalcHasTopLevelEq(e: subject, parent: operators.pipeBinding)
      produce if (subjectHasEq == Yes) {
        produce Yes
      } else {
        produce proofCalcHasTopLevelEq(e: stage, parent: operators.tighterThan(binding: operators.pipeBinding))
      }
    },
    EUnary(op: _, operand: operand, span: _) => proofCalcHasTopLevelEq(e: operand, parent: operators.postfixBinding),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => {
      let storageHasEq = proofCalcHasTopLevelEq(e: storage, parent: operators.postfixBinding)
      produce if (storageHasEq == Yes) {
        produce Yes
      } else {
        produce proofCalcHasTopLevelEq(e: offset, parent: 0)
      }
    },
    EIf(cond: _, thenItems: _, elseItems: _, span: _) => No,
    ECall(callee: callee, args: _, span: _) =>
      proofCalcHasTopLevelEq(e: callee, parent: operators.postfixBinding),
    EField(base: base, name: _, span: _) => proofCalcHasTopLevelEq(e: base, parent: operators.postfixBinding),
    EOptionalField(base: base, name: _, span: _) =>
      proofCalcHasTopLevelEq(e: base, parent: operators.postfixBinding),
    EIndex(base: base, index: _, span: _) => proofCalcHasTopLevelEq(e: base, parent: operators.postfixBinding),
    ETry(inner: inner, span: _) => proofCalcHasTopLevelEq(e: inner, parent: 0),
    EAwait(inner: inner, span: _) => proofCalcHasTopLevelEq(e: inner, parent: operators.postfixBinding),
    EReturn(inner: inner, span: _) => proofCalcHasTopLevelEq(e: inner, parent: 0),
    EProduce(inner: inner, span: _) => proofCalcHasTopLevelEq(e: inner, parent: 0),
    ELet(name: _, linear: _, ty: _, value: value, span: _) =>
      proofCalcHasTopLevelEq(e: value, parent: 0),
    ELetPattern(pat: _, value: value, span: _) =>
      proofCalcHasTopLevelEq(e: value, parent: 0),
    ELambda(params: _, body: body, span: _) => proofCalcHasTopLevelEq(e: body, parent: 0),
    ETemplate(tag: _, head: _, interpolations: interpolations, span: _) => match interpolations { [] => No, _ => Yes },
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
          call: ECall(callee: EVar(name: "by", span: _), args: args, span: _),
          span: _,
        ) => "by " + formatProofUseByCall(
          args: args,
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
          isStart: No,
        )
          + "\n" + indent + "  " + reason + "\n",
      )
    },
  }
}

function formatProofUseByCall(args: List<LabeledValue<Expr>>, indent: String): String {
  let flat = formatProofUseArgs(
    args: args,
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
      args: args,
      indent: indent,
      multiline: Yes,
      acc: "",
      first: Yes,
    ) + indent + ")"
  }
}

function formatProofUseArgs(args: List<LabeledValue<Expr>>, indent: String, multiline: Pred, acc: String, first: Pred): String {
  return match args {
    [] => acc,
    [argument, ...rest] => {
      let valueText = formatProofExprAt(e: argument.value, indent: indent + "  ")
      let piece = match argument.label { None => valueText, Some(label) => label + ": " + valueText }
      let next = match multiline { Yes => acc + indent + "  " + piece + ",\n", No => match first { Yes => piece, No => acc + ", " + piece } }
      produce formatProofUseArgs(args: rest, indent: indent, multiline: multiline, acc: next, first: No)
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
      let piece = if (foreignType.storage == Yes) {
        produce "  storage " + formatExternForeignName(name: foreignType.foreign)
          + (if (foreignType.dynamic == Yes) { produce " array" } else { produce "" })
          + " as =" + foreignType.local + " {\n"
          + formatExternLayoutFields(fields: foreignType.layout)
          + formatExternStorageOperations(operations: foreignType.operations, acc: "")
          + "  }\n"
      } else if (foreignType.view == Yes) {
        produce "  " + (if (foreignType.mutableView == Yes) { produce "mutable " } else { produce "" })
          + "view " + formatExternForeignName(name: foreignType.foreign)
          + " as " + foreignType.local + " {\n"
          + formatExternStorageOperations(operations: foreignType.operations, acc: "")
          + "  }\n"
      } else {
        let head = "  " + (if (foreignType.exported == Exported) { produce "export " } else { produce "" })
          + "type " + formatExternForeignName(name: foreignType.foreign) + " as "
          + (if (foreignType.linear == Linear) { produce "=" } else { produce "" })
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
      let linear = if (functionType.linear == Linear) { produce "=" } else { produce "" }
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
      acc: acc + "  " + (if (callback.threaded == Yes) { produce "thread " } else { produce "" })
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
      acc: acc + "  " + (if (constant.variable == Yes) { produce "variable" } else { produce "constant" })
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
      // An omitted annotation stays omitted; checking reports it (E0311).
      let piece = match p.ty { TEHole => p.name, _ => p.name + ": " + formatType(ty: p.ty) }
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
      let sigil = if (lin == Linear) {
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
    TERecord(fields: fields) =>
      "{ " + formatRecordTypeFields(
        fields: fields,
        acc: "",
        first: Yes,
      ) + " }",
    TEFun(params: params, ret: ret) =>
      "(" + formatFunctionTypeParams(params: params, acc: "", first: Yes) + ") => " + formatType(ty: ret),
  }
}

function formatFunctionTypeParams(params: List<LabeledValue<TypeExpr>>, acc: String, first: Pred): String {
  return match params {
    [] => acc,
    [param, ...rest] => {
      let piece = match param.label {
        None => formatType(ty: param.value),
        Some(label) => label + ": " + formatType(ty: param.value),
      }
      produce formatFunctionTypeParams(params: rest, acc: if (first == Yes) { produce piece } else { produce acc + ", " + piece }, first: No)
    },
  }
}

function formatRecordTypeFields(fields: List<NamedValue<TypeExpr>>, acc: String, first: Pred): String {
  return match fields {
    [] => acc,
    [field, ...rest] => {
      let piece = field.name + ": " + formatType(ty: field.value)
      produce formatRecordTypeFields(fields: rest, acc: match first { Yes => piece, No => acc + ", " + piece }, first: No)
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
      let visibility = if (f.isPrivate == Yes) { produce "private " } else { produce "" }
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
  return if (token.isKeyword(name: name) == None && externBareName(name: name, at: 0) == Yes) {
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
      let text = match e {
        EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) =>
          if (fmtBlockAlwaysExits(items: thenItems) == Yes
            && fmtBlockAlwaysExits(items: elseItems) == Yes) {
            produce "if (" + formatExprAt(e: cond, indent: indent) + ") "
              + formatBlockAt(items: thenItems, indent: indent) + "\n\n"
              + fmtStripFinalNl(s: formatBlockItemsAt(
                items: elseItems, indent: indent, acc: "",
                statementsAbove: 0, blankAfterEarlyExit: No,
              ))
          } else {
            produce formatExprAt(e: e, indent: indent)
          },
        _ => formatExprAt(e: e, indent: indent),
      }
      let isEarly = fmtIsEarlyExitIf(e: e)
      produce formatBlockItemsAt(
        items: rest,
        indent: indent,
        acc: acc + gap + indent + text + "\n",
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

function fmtBodiesAlwaysExit(arms: List<MatchArm>): Pred {
  return match arms {
    [] => No,
    [arm, ...rest] => if (fmtExprAlwaysExits(e: arm.body) == No) { produce No } else { produce match rest { [] => Yes, _ => fmtBodiesAlwaysExit(arms: rest) } },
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
    EMatch(scrut: _, arms: arms, span: _) => fmtBodiesAlwaysExit(arms: arms),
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
    EBool(value: v, span: _) => if (v == LitTrue) {
      produce "true"
    } else {
      produce "false"
    },
    EStr(value: v, span: _) => "\"" + util.escapeLiteral(s: v) + "\"",
    ETemplate(tag: tag, head: head, interpolations: interpolations, span: _) =>
      match tag {
        None => "`" + formatTemplate(interpolations: interpolations, acc: escapeTemplateText(rest: head, acc: "")) + "`",
        Some(callee) => formatExprPrec(e: callee, indent: indent, parent: operators.postfixBinding) + "`"
          + formatTemplate(interpolations: interpolations, acc: escapeTemplateText(rest: head, acc: "")) + "`",
      },
    EVar(name: name, span: _) => name,
    ECall(callee: callee, args: args, span: _) => {
      let head = formatExprPrec(e: callee, indent: indent, parent: operators.postfixBinding)
      let flat = formatArgsAt(args: args, indent: indent, multiline: No)
      let candidate = head + "(" + flat + ")"
      produce if (string.length(of: indent + candidate) <= 100
        && util.contains(s: candidate, needle: "\n") == No) {
        produce candidate
      } else {
        produce head + "(\n" + formatArgsAt(
          args: args,
          indent: indent,
          multiline: Yes,
        ) + indent + ")"
      }
    },
    EBinary(op: op, left: left, right: right, span: _) => {
      let syntax = operators.binary(op: op)
      produce formatExprPrec(e: left, indent: indent, parent: operators.leftOperandMin(op: op))
        + " " + formatBinOp(op: op) + " "
        + formatExprPrec(
          e: right,
          indent: indent,
          parent: syntax.rightBinding,
        )
    },
    EUnary(op: op, operand: operand, span: _) =>
      formatUnaOp(op: op) + formatExprPrec(e: operand, indent: indent, parent: operators.postfixBinding),
    EExternBorrowAtBytes(storage: storage, offset: offset, span: _) => "*"
      + formatExprPrec(e: storage, indent: indent, parent: operators.postfixBinding)
      + " atBytes " + formatExprPrec(e: offset, indent: indent, parent: 0),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => {
      produce match fmtPureConditional(thenItems: thenItems, elseItems: elseItems) {
        Some(pure) => formatExprPrec(e: cond, indent: indent, parent: operators.tighterThan(binding: operators.ternaryBinding)) + " ? "
          + formatExprPrec(e: pure.thenExpr, indent: indent, parent: 0) + " : "
          + formatExprPrec(e: pure.elseExpr, indent: indent, parent: operators.ternaryBinding),
        None => {
          let core = "if (" + formatExprAt(e: cond, indent: indent) + ") "
            + formatBlockAt(items: thenItems, indent: indent)
          produce match elseItems {
            [] => core,
            [nested] => match nested {
              EIf(cond: _, thenItems: _, elseItems: _, span: _) =>
                core + " else " + formatExprAt(e: nested, indent: indent),
              _ => core + " else " + formatBlockAt(items: elseItems, indent: indent),
            },
            _ => core + " else " + formatBlockAt(items: elseItems, indent: indent),
          }
        },
      }
    },
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) =>
      formatExprPrec(e: cond, indent: indent, parent: operators.tighterThan(binding: operators.ternaryBinding)) + " ? "
        + formatExprPrec(e: thenExpr, indent: indent, parent: 0) + " : "
        + formatExprPrec(e: elseExpr, indent: indent, parent: operators.ternaryBinding),
    EMatch(scrut: scrut, arms: arms, span: _) => {
      // A compact nested match otherwise consumes this match's arm bars.
      let head = "match " + formatExprPrec(e: scrut, indent: indent, parent: operators.pipeBinding)
      let bars = formatBarArms(
        arms: arms,
        indent: indent,
        acc: head,
        possible: Yes,
      )
      produce if (bars.possible == Yes
        && string.length(of: indent + bars.text) <= 100) {
        produce bars.text
      } else {
        produce head + " {\n" + formatArmsAt(
          arms: arms,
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
      let sigil = if (lin == Linear) {
        produce "="
      } else {
        produce ""
      }
      produce formatPrefixedExpr(e: value, prefix: "let " + sigil + name + ann + " = ", indent: indent, proof: No)
    },
    ELetPattern(pat: pat, value: value, span: _) =>
      formatPrefixedExpr(e: value, prefix: "let " + formatPat(pat: pat) + " = ", indent: indent, proof: No),
    ELambda(params: params, body: body, span: _) => {
      let text = formatExprAt(e: body, indent: indent)
      produce "(" + formatLambdaParams(params: params, acc: "", first: Yes) + ") => "
        + match body {
          ERecord(fields: _, span: _) => "(" + text + ")",
          _ => text,
        }
    },
    EList(items: items, span: _) => {
      // A list that does not fit the line budget breaks one element per line
      // with a trailing comma (R-M3-6, R-M3-9 list element terminators).
      let flat = "[" + formatExprListAt(items: items, indent: indent) + "]"
      produce if (string.length(of: indent + flat) <= 100 && util.contains(s: flat, needle: "\n") == No) {
        produce flat
      } else {
        produce "[\n" + formatExprListBroken(items: items, indent: indent + "  ", acc: "") + indent + "]"
      }
    },
    ERecord(fields: fields, span: _) =>
      "{ " + formatRecordAt(fields: fields, indent: indent) + " }",
    EDict(entries: entries, span: _) =>
      if (match entries { [] => true, _ => false }) {
        produce "{}"
      } else {
        produce "{ " + formatDictAt(entries: entries, indent: indent, acc: "") + " }"
      },
    EField(base: base, name: name, span: _) =>
      formatExprPrec(e: base, indent: indent, parent: operators.postfixBinding) + "." + name,
    EOptionalField(base: base, name: name, span: _) =>
      formatExprPrec(e: base, indent: indent, parent: operators.postfixBinding) + "?." + name,
    EIndex(base: base, index: index, span: _) =>
      formatExprPrec(e: base, indent: indent, parent: operators.postfixBinding) + "["
        + formatExprAt(e: index, indent: indent) + "]",
    EPipe(op: _, subject: _, stage: _, span: _) => formatPipelineAt(e: e, indent: indent, proof: No, column: string.length(of: indent)),
    ETry(inner: inner, span: _) => "try " + formatExprPrec(e: inner, indent: indent, parent: 0),
    EAwait(inner: inner, span: _) => "await " + formatExprPrec(e: inner, indent: indent, parent: operators.postfixBinding),
    EReturn(inner: inner, span: _) => formatPrefixedExpr(e: inner, prefix: "return ", indent: indent, proof: No),
    EProduce(inner: inner, span: _) => formatPrefixedExpr(e: inner, prefix: "produce ", indent: indent, proof: No),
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

function formatPrefixedExpr(e: Expr, prefix: String, indent: String, proof: Pred): String {
  let text = match e {
    EPipe(op: _, subject: _, stage: _, span: _) => formatPipelineAt(
      e: e, indent: indent, proof: proof, column: string.length(of: indent + prefix),
    ),
    _ => if (proof == Yes) {
      produce formatProofExprAt(e: e, indent: indent)
    } else {
      produce formatExprAt(e: e, indent: indent)
    },
  }
  return prefix + text
}

function formatPipelineAt(e: Expr, indent: String, proof: Pred, column: Int): String {
  let flat = formatPipelineParts(e: e, indent: indent, proof: proof, broken: No)
  let width = match column + string.length(of: flat) { Ok(value) => value, Err(_) => panic("formatter pipeline width overflow") }
  return if (width <= 100) {
    produce flat
  } else {
    produce formatPipelineParts(e: e, indent: indent, proof: proof, broken: Yes)
  }
}

function formatPipelineParts(e: Expr, indent: String, proof: Pred, broken: Pred): String {
  return match e {
    EPipe(op: op, subject: subject, stage: stage, span: _) => {
      let head = match subject {
        EPipe(op: _, subject: _, stage: _, span: _) => formatPipelineParts(
          e: subject, indent: indent, proof: proof, broken: broken,
        ),
        _ => if (proof == Yes) {
          produce formatProofExprPrec(e: subject, indent: indent, parent: operators.pipeBinding)
        } else {
          produce formatExprPrec(e: subject, indent: indent, parent: operators.pipeBinding)
        },
      }
      let stageIndent = if (broken == Yes) { produce indent + "  " } else { produce indent }
      let tail = if (proof == Yes) {
        produce formatProofExprPrec(e: stage, indent: stageIndent, parent: operators.tighterThan(binding: operators.pipeBinding))
      } else {
        produce formatExprPrec(e: stage, indent: stageIndent, parent: operators.tighterThan(binding: operators.pipeBinding))
      }
      let separator = if (broken == Yes) { produce "\n" + stageIndent } else { produce " " }
      produce head + separator + match op {
        PipeNormal => "|> ",
        PipeOptional => "|?> ",
      } + tail
    },
    _ => panic("formatter pipeline owner must be a pipeline expression"),
  }
}

function exprPrecedence(e: Expr): Int {
  return match e {
    EPipe(op: _, subject: _, stage: _, span: _) => operators.pipeBinding,
    ETernary(cond: _, thenExpr: _, elseExpr: _, span: _) => operators.ternaryBinding,
    EBinary(op: op, left: _, right: _, span: _) => operators.binary(op: op).leftBinding,
    EIf(cond: _, thenItems: _, elseItems: _, span: _) => 0,
    EMatch(scrut: _, arms: _, span: _) => 0,
    ELambda(params: _, body: _, span: _) => 0,
    ETry(inner: _, span: _) => 0,
    EReturn(inner: _, span: _) => 0,
    EProduce(inner: _, span: _) => 0,
    EAwait(inner: _, span: _) => operators.prefixBinding,
    EUnary(op: _, operand: _, span: _) => operators.prefixBinding,
    EExternBorrowAtBytes(storage: _, offset: _, span: _) => 0,
    ECall(callee: _, args: _, span: _) => operators.postfixBinding,
    EField(base: _, name: _, span: _) => operators.postfixBinding,
    EOptionalField(base: _, name: _, span: _) => operators.postfixBinding,
    EIndex(base: _, index: _, span: _) => operators.postfixBinding,
    _ => operators.tighterThan(binding: operators.postfixBinding),
  }
}


type BarFormat = BarFormat(text: String, possible: Pred)

function formatBarArms(arms: List<MatchArm>, indent: String, acc: String, possible: Pred): BarFormat {
  return match arms {
    [] => BarFormat(text: acc, possible: possible),
    [arm, ...rest] => {
      // The arm separator must belong to this match, including when its body
      // is a match, lambda, try, return or produce that parses a full expression.
      let rendered = formatExprPrec(e: arm.body, indent: indent, parent: operators.pipeBinding)
      let guardText = match arm.guard { None => "", Some(condition) => " if " + formatGuardExpr(e: condition, indent: indent) }
      let okay = if (possible == Yes && util.contains(s: rendered, needle: "\n") == No && util.contains(s: guardText, needle: "\n") == No) { produce Yes } else { produce No }
      produce formatBarArms(arms: rest, indent: indent, acc: acc + " | " + formatPat(pat: arm.pattern) + guardText + " => " + rendered, possible: okay)
    },
  }
}

function formatArmsAt(arms: List<MatchArm>, indent: String, acc: String): String {
  return match arms {
    [] => acc,
    [arm, ...rest] => formatArmsAt(arms: rest, indent: indent,
      acc: acc + indent + formatPat(pat: arm.pattern) + match arm.guard { None => "", Some(condition) => " if " + formatGuardExpr(e: condition, indent: indent) } + " => " + formatExprAt(e: arm.body, indent: indent) + ",\n"),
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

function formatArgsAt(args: List<LabeledValue<Expr>>, indent: String, multiline: Pred): String {
  return formatArgsAtGo(args: args, indent: indent, multiline: multiline, acc: "", first: Yes)
}

function formatArgsAtGo(args: List<LabeledValue<Expr>>, indent: String, multiline: Pred, acc: String, first: Pred): String {
  return match args {
    [] => acc,
    [argument, ...rest] => {
      let valueText = formatExprAt(e: argument.value, indent: indent + "  ")
      let piece = match argument.label { None => valueText, Some(label) => match argument.value { EVar(name: name, span: _) => if (name == label) { produce name } else { produce label + ": " + valueText }, _ => label + ": " + valueText } }
      let next = match multiline { Yes => acc + indent + "  " + piece + ",\n", No => match first { Yes => piece, No => acc + ", " + piece } }
      produce formatArgsAtGo(args: rest, indent: indent, multiline: multiline, acc: next, first: No)
    },
  }
}

function formatExprListBroken(items: List<Expr>, indent: String, acc: String): String {
  return match items {
    [] => acc,
    [item, ...rest] => formatExprListBroken(items: rest, indent: indent, acc: acc + indent + formatExprAt(e: item, indent: indent) + ",\n"),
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

function formatRecordAt(fields: List<NamedValue<Expr>>, indent: String): String {
  return formatRecordAtRest(fields: fields, indent: indent, acc: "")
}

function formatRecordAtRest(fields: List<NamedValue<Expr>>, indent: String, acc: String): String {
  return match fields {
    [] => acc,
    [field, ...rest] => {
      let piece = formatRecordFieldName(name: field.name) + ": " + formatExprAt(e: field.value, indent: indent)
      produce formatRecordAtRest(fields: rest, indent: indent, acc: if (acc == "") { produce piece } else { produce acc + ", " + piece })
    },
  }
}

function formatRecordFieldName(name: String): String {
  // Record fields use the same bare identifier grammar as foreign names,
  // with the standalone wildcard token also accepted as a record field.
  return if (name == "_") {
    produce name
  } else {
    produce formatExternForeignName(name: name)
  }
}

function formatDictAt(entries: List<DictionaryEntry>, indent: String, acc: String): String {
  return match entries {
    [] => acc,
    [entry, ...rest] => {
      let piece = formatExprAt(e: entry.key, indent: indent) + ": " + formatExprAt(e: entry.value, indent: indent)
      produce formatDictAt(entries: rest, indent: indent, acc: if (acc == "") { produce piece } else { produce acc + ", " + piece })
    },
  }
}

function escapeTemplateText(rest: String, acc: String): String {
  let n = string.length(of: rest)
  return if (n == 0) {
    produce acc
  } else {
    let ch = util.charAt(s: rest, i: 0)
    let piece = if (ch == "\\") {
      produce "\\\\"
    } else if (ch == "`") {
      produce "\\`"
    } else if (ch == "$") {
      produce "\\$"
    } else {
      produce ch
    }
    produce escapeTemplateText(
      rest: string.slice(of: rest, from: 1, to: n),
      acc: acc + piece,
    )
  }
}

function formatTemplate(interpolations: List<TemplateInterpolation>, acc: String): String {
  return match interpolations {
    [] => acc,
    [item, ...rest] => formatTemplate(interpolations: rest, acc: acc + "${" + formatExpr(e: item.value) + "}" + escapeTemplateText(rest: item.followingText, acc: "")),
  }
}

function formatBinOp(op: BinOp): String {
  return operators.binary(op: op).symbol
}

function formatUnaOp(op: UnaOp): String {
  return match op {
    UNeg => "-",
    UNot => "!",
    UBorrow => "*",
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


function formatPat(pat: Pattern): String {
  return match pat {
    PWild => "_",
    PBind(name: name, linear: lin) => if (lin == Linear) {
      produce "=" + name
    } else {
      produce name
    },
    PLitInt(value: v) => util.intToString(n: v),
    PLitStr(value: v) => "\"" + util.escapeLiteral(s: v) + "\"",
    PLitBool(value: v) => if (v == LitTrue) {
      produce "true"
    } else {
      produce "false"
    },
    PLitVoid => "void",
    PResolvedCtor(resolved: _) => panic("formatter requires a parsed source pattern, received a resolved constructor pattern"),
    PAlias(pattern: pattern, name: name) => formatPat(pat: pattern) + " as " + name,
    PCtor(name: name, args: args) => if (match list.length(of: args) {
      Ok(n) => n == 0,
      Err(_) => true,
    }) {
      produce name
    } else {
      produce name + "(" + formatCtorPatternArgs(args: args, acc: "", first: Yes) + ")"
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

function formatCtorPatternArgs(args: List<LabeledValue<Pattern>>, acc: String, first: Pred): String {
  return match args {
    [] => acc,
    [argument, ...rest] => {
      let piece = match argument.label {
        None => formatPat(pat: argument.value),
        Some(label) => label + ": " + formatPat(pat: argument.value),
      }
      produce formatCtorPatternArgs(
        args: rest,
        acc: match first { Yes => piece, No => acc + ", " + piece },
        first: No,
      )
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
