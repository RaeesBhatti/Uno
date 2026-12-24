// Recursive-descent + Pratt parser (self-hosted kernel grammar).
// Covers: imports, export, function/let/type/extern/test, expressions,
// match/if/blocks, patterns, type exprs. Consumes a clean token list.

import "uno:list"
import "uno:string"
import "uno:int"
import "file:./util.uno" as util
import "file:./operators.uno" as operators
import { type Pred, Yes, No } from "file:./util.uno"
import "file:./diag.uno" as diag
import { type Span, type Diagnostic, Span } from "file:./diag.uno"
import "file:./token.uno" as tokenKinds
import {
  type Token,
  type TokenKind,
  Token,
  TkLower,
  TkUpper,
  TkInt,
  TkFloat,
  TkStr,
  TkTemplateHead,
  TkTemplateMiddle,
  TkTemplateTail,
  TkTemplateComplete,
  TkKwLet,
  TkKwFunction,
  TkKwType,
  TkKwExport,
  TkKwImport,
  TkKwAs,
  TkKwIf,
  TkKwElse,
  TkKwMatch,
  TkKwReturn,
  TkKwProduce,
  TkKwAsync,
  TkKwAwait,
  TkKwTry,
  TkKwExtern,
  TkKwTest,
  TkKwPanic,
  TkKwInspect,
  TkKwTrue,
  TkKwFalse,
  TkKwVoid,
  TkKwPrivate,
  TkLParen,
  TkRParen,
  TkLBracket,
  TkRBracket,
  TkLBrace,
  TkRBrace,
  TkComma,
  TkColon,
  TkDot,
  TkDotDot,
  TkEllipsis,
  TkQuestion,
  TkQuestionDot,
  TkQuestionQuestion,
  TkPipe,
  TkPipeGt,
  TkPipeQGt,
  TkPipePipe,
  TkPlus,
  TkMinus,
  TkStar,
  TkSlash,
  TkPercent,
  TkEqEq,
  TkBangEq,
  TkLt,
  TkLtEq,
  TkGt,
  TkGtEq,
  TkEq,
  TkFatArrow,
  TkAmpAmp,
  TkBang,
  TkNewline,
  TkEof,
} from "file:./token.uno"
import "file:./ast.uno" as ast
import {
  type Linearity,
  type Visibility,
  type Module,
  type Decl,
  type Expr,
  type NamedValue,
  type LabeledValue,
  type MatchArm,
  type TemplateInterpolation,
  type DictionaryEntry,
  NamedValue,
  LabeledValue,
  MatchArm,
  TemplateInterpolation,
  DictionaryEntry,
  PAlias,
  PResolvedCtor,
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
  ExternLayoutField,
  ExternConstant,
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
  ProofTarget,
  ProofDefinition,
  ProofUse,
  ProofCongruence,
  ProofMatch,
  ProofCalc,
  ProofArm,
  ProofCalcStep,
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
  Param,
  CtorNullary,
  CtorPayload,
  CtorShape,
  CtorField,
  ExternFn,
  PWild,
  PBind,
  PLitInt,
  PLitStr,
  PLitBool,
  PLitVoid,
  PCtor,
  PList,
  ExternImpl,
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

export type ParseResult = ParseResult(module: Module, diagnostics: List<Diagnostic>)

type Parser = Parser(
  rest: List<Token>,
  diags: List<Diagnostic>,
  depth: Int,
  diagnoseBareLambda: Pred,
)

let maximumNestingDepth = 500

export function parse(tokens: List<Token>): ParseResult {
  let p0 = Parser(rest: tokens, diags: [], depth: 0, diagnoseBareLambda: Yes)
  let r = parseModule(p: p0, imports: [], decls: [])
  return ParseResult(
    module: Module(imports: r.imports, decls: r.decls),
    diagnostics: r.p.diags,
  )
}

function withDepth(p: Parser, span: Span): DepthR {
  let d = match p.depth + 1 {
    Ok(v) => v,
    Err(_) => panic("parser nesting depth overflow"),
  }
  if (d > maximumNestingDepth) {
    return DepthR(
      p: rejectNesting(p: p, span: span),
      ok: No,
    )
  } else {
    return DepthR(
      p: Parser(
        rest: p.rest,
        diags: p.diags,
        depth: d,
        diagnoseBareLambda: p.diagnoseBareLambda,
      ),
      ok: Yes,
    )
  }
}

function rejectNesting(p: Parser, span: Span): Parser {
  let rejected = report(p: p, code: "E0024", span: span, message: "nesting too deep")
  return Parser(
    rest: terminalTokens(tokens: rejected.rest),
    diags: rejected.diags,
    depth: rejected.depth,
    diagnoseBareLambda: rejected.diagnoseBareLambda,
  )
}

/// Nesting exhaustion rejects the complete parse. Retain the lexer's real
/// EOF rather than continuing to parse fragments beyond the resource limit.
function terminalTokens(tokens: List<Token>): List<Token> {
  return match tokens {
    [] => [],
    [token, ...rest] => match token.kind {
      TkEof => [token],
      _ => terminalTokens(tokens: rest),
    },
  }
}

type DepthR = DepthR(p: Parser, ok: Pred)

function dropDepth(p: Parser): Parser {
  let depth = match p.depth - 1 {
    Ok(value) => value,
    Err(_) => panic("parser nesting depth underflow"),
  }
  return Parser(
    rest: p.rest,
    diags: p.diags,
    depth: depth,
    diagnoseBareLambda: p.diagnoseBareLambda,
  )
}

type ModAcc = ModAcc(p: Parser, imports: List<Import>, decls: List<Decl>)

function parseModule(p: Parser, imports: List<Import>, decls: List<Decl>): ModAcc {
  // Every iteration consumes at least one token (`ensureProgress`), so the
  // loop is bounded by the token stream; a valid module may declare any
  // number of items. A declaration-count cap rejected large valid sources.
  let declN = match list.length(of: decls) {
    Ok(v) => v,
    Err(_) => 0,
  }
  let p1 = skipNl(p: p)
  return match p1.rest {
    [] => ModAcc(p: p1, imports: imports, decls: decls),
    [t, ..._] => match t.kind {
      TkEof => ModAcc(p: p1, imports: imports, decls: decls),
      TkKwImport => {
        // Host E0012: imports must appear before any declaration.
        if (declN > 0) {
          let pBad = report(
            p: p1,
            code: "E0012",
            span: t.span,
            message: "import must appear before any declaration",
          )
          let ir = parseImport(p: pBad)
          let pN = ensureProgress(
            before: p1,
            after: ir.p,
            why: "expected import to consume tokens",
          )
          produce parseModule(p: pN, imports: imports, decls: decls)
        } else {
          let ir = parseImport(p: p1)
          let pN = ensureProgress(
            before: p1,
            after: ir.p,
            why: "expected import to consume tokens",
          )
          produce parseModule(
            p: pN,
            imports: list.append(item: ir.imp, onto: imports),
            decls: decls,
          )
        }
      },
      _ => {
        let dr = parseDecl(p: p1)
        let pN = ensureProgress(
          before: p1,
          after: dr.p,
          why: "expected declaration to consume tokens",
        )
        produce parseModule(
          p: pN,
          imports: imports,
          decls: list.append(item: dr.decl, onto: decls),
        )
      },
    },
  }
}

// ─── cursor ───────────────────────────────────────────────────────────

function skipNl(p: Parser): Parser {
  return match p.rest {
    [] => p,
    [t, ...ts] => match t.kind {
      TkNewline => skipNl(p: Parser(
        rest: ts,
        diags: p.diags,
        depth: p.depth,
        diagnoseBareLambda: p.diagnoseBareLambda,
      )),
      _ => p,
    },
  }
}

function peek(p: Parser): Token {
  return match p.rest {
    [] => Token(kind: TkEof, span: diag.span(start: 0, end: 0)),
    [t, ..._] => t,
  }
}

function bump(p: Parser): Parser {
  return match p.rest {
    [] => p,
    [_, ...ts] => Parser(
      rest: ts,
      diags: p.diags,
      depth: p.depth,
      diagnoseBareLambda: p.diagnoseBareLambda,
    ),
  }
}

function report(p: Parser, code: String, span: Span, message: String): Parser {
  let n = match list.length(of: p.diags) {
    Ok(v) => v,
    Err(_) => 0,
  }
  // Cap growth so recovery loops that call report cannot allocate forever
  // (was: multi-GB hang freezing the host UI when recovery didn't advance).
  if (n >= 64) {
    return p
  } else {
    let d = diag.error(code: code, span: span, message: message)
    return Parser(
      rest: p.rest,
      diags: list.append(item: d, onto: p.diags),
      depth: p.depth,
      diagnoseBareLambda: p.diagnoseBareLambda,
    )
  }
}

/// True when two parsers still sit on the same remaining token stream.
function sameRest(a: Parser, b: Parser): Pred {
  return match a.rest {
    [] => match b.rest {
      [] => Yes,
      _ => No,
    },
    [ta, ..._] => match b.rest {
      [] => No,
      [tb, ..._] => if (ta.span.start == tb.span.start && ta.span.end == tb.span.end) {
        produce Yes
      } else {
        produce No
      },
    },
  }
}

/// New proof spans cover complete parsed calls/equalities. Existing Expr spans
/// often point at an operator or opening parenthesis instead of the last token.
function consumedEnd(before: Parser, after: Parser, last: Int): Int {
  if (sameRest(a: before, b: after) == Yes) {
    return last
  }
  return match before.rest {
    [] => last,
    [token, ..._] => {
      let end = match token.kind {
        TkNewline => last,
        TkEof => last,
        _ => token.span.end,
      }
      produce consumedEnd(before: bump(p: before), after: after, last: end)
    },
  }
}

/// Guarantee forward progress after a failed sub-parse. Never advances past EOF.
function ensureProgress(before: Parser, after: Parser, why: String): Parser {
  if (sameRest(a: before, b: after) == No) {
    return after
  } else {
    return match peek(p: after).kind {
      TkEof => after,
      _ => {
        let t = peek(p: after)
        let p1 = report(
          p: after,
          code: "E0011",
          span: t.span,
          message: why,
        )
        produce bump(p: p1)
      },
    }
  }
}

/// Report + consume unexpected token → placeholder expr (single recovery entry).
/// Call sites must not invent "report without bump" paths.
function errorExpr(p: Parser, span: Span, message: String): ExprR {
  return match peek(p: p).kind {
    TkEof => ExprR(
      p: report(p: p, code: "E0011", span: span, message: message),
      expr: EInt(value: 0, span: span),
    ),
    _ => {
      let p1 = report(p: p, code: "E0011", span: span, message: message)
      produce ExprR(p: bump(p: p1), expr: EInt(value: 0, span: span))
    },
  }
}

/// Hard cap on list growth in recovery loops (items/args/arms).
function recoveryLimitHit(n: Int): Pred {
  if (n >= 4096) {
    return Yes
  } else {
    return No
  }
}

function isEof(p: Parser): Pred {
  return match peek(p: p).kind {
    TkEof => Yes,
    _ => No,
  }
}

function kindEq(a: TokenKind, b: TokenKind): Pred {
  // Structural equality via match pairs for delimiters / keywords we care about.
  return match a {
    TkLParen => match b { TkLParen => Yes, _ => No },
    TkRParen => match b { TkRParen => Yes, _ => No },
    TkLBrace => match b { TkLBrace => Yes, _ => No },
    TkRBrace => match b { TkRBrace => Yes, _ => No },
    TkLBracket => match b { TkLBracket => Yes, _ => No },
    TkRBracket => match b { TkRBracket => Yes, _ => No },
    TkComma => match b { TkComma => Yes, _ => No },
    TkColon => match b { TkColon => Yes, _ => No },
    TkEq => match b { TkEq => Yes, _ => No },
    TkFatArrow => match b { TkFatArrow => Yes, _ => No },
    TkPipe => match b { TkPipe => Yes, _ => No },
    TkDot => match b { TkDot => Yes, _ => No },
    TkKwAs => match b { TkKwAs => Yes, _ => No },
    TkKwElse => match b { TkKwElse => Yes, _ => No },
    _ => No,
  }
}

// ─── imports ──────────────────────────────────────────────────────────

type ImpR = ImpR(p: Parser, imp: Import)

function parseImport(p: Parser): ImpR {
  let t0 = peek(p: p)
  let p1 = bump(p: p) // import
  let p2 = skipNl(p: p1)
  let t = peek(p: p2)
  return match t.kind {
    TkStr(path) => {
      let p3 = bump(p: p2)
      let p4 = skipNl(p: p3)
      let t2 = peek(p: p4)
      produce match t2.kind {
        TkKwAs => {
          let p5 = bump(p: p4)
          let p6 = skipNl(p: p5)
          let t3 = peek(p: p6)
          produce match t3.kind {
            TkLower(name) => {
              // Host E0023: `from` is reserved as an import alias.
              if (name == "from") {
                produce ImpR(
                  p: report(
                    p: bump(p: p6),
                    code: "E0023",
                    span: t3.span,
                    message: "`from` is reserved inside import forms and cannot be an import alias",
                  ),
                  imp: ImpPlain(path: path, span: t0.span),
                )
              } else {
                produce ImpR(
                  p: bump(p: p6),
                  imp: ImpAlias(path: path, name: name, span: t0.span),
                )
              }
            },
            // Host E0023: import alias must be lowercase.
            TkUpper(_) => ImpR(
              p: report(
                p: bump(p: p6),
                code: "E0023",
                span: t3.span,
                message: "import alias must be a lowercase name",
              ),
              imp: ImpPlain(path: path, span: t0.span),
            ),
            _ => ImpR(
              p: report(p: p6, code: "E0011", span: t3.span, message: "expected alias name after `as`"),
              imp: ImpPlain(path: path, span: t0.span),
            ),
          }
        },
        _ => ImpR(p: p4, imp: ImpPlain(path: path, span: t0.span)),
      }
    },
    TkLBrace => {
      let pr = parseNamedImportItems(p: bump(p: p2), items: [])
      let pAfter = skipNl(p: pr.p)
      // optional `from "path"`
      let tFrom = peek(p: pAfter)
      produce match tFrom.kind {
        TkLower(w) => if (w == "from") {
          let pF = bump(p: pAfter)
          let pF2 = skipNl(p: pF)
          let tPath = peek(p: pF2)
          produce match tPath.kind {
            TkStr(path) => ImpR(
              p: bump(p: pF2),
              imp: ImpNamed(path: path, items: pr.items, span: t0.span),
            ),
            _ => ImpR(
              p: report(p: pF2, code: "E0011", span: tPath.span, message: "expected import path string"),
              imp: ImpNamed(path: "", items: pr.items, span: t0.span),
            ),
          }
        } else {
          // Host E0023: expected `from` after named import list.
          produce ImpR(
            p: report(
              p: pAfter,
              code: "E0023",
              span: tFrom.span,
              message: "expected `from` after named import list, found `" + w + "`",
            ),
            imp: ImpNamed(path: "", items: pr.items, span: t0.span),
          )
        },
        _ => ImpR(
          p: report(
            p: pAfter,
            code: "E0023",
            span: tFrom.span,
            message: "expected `from` after named import list",
          ),
          imp: ImpNamed(path: "", items: pr.items, span: t0.span),
        ),
      }
    },
    _ => ImpR(
      p: report(p: p2, code: "E0011", span: t.span, message: "expected import path or `{`"),
      imp: ImpPlain(path: "", span: t0.span),
    ),
  }
}

type NamedItems = NamedItems(p: Parser, items: List<ImportItem>)

/// After a named import item name, accept `,` / `}` / continue (recovery).
function appendNamedImportItem(
  p: Parser,
  items: List<ImportItem>,
  item: ImportItem,
): NamedItems {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkComma => parseNamedImportItems(
      p: bump(p: p0),
      items: list.append(item: item, onto: items),
    ),
    TkRBrace => NamedItems(
      p: bump(p: p0),
      items: list.append(item: item, onto: items),
    ),
    _ => parseNamedImportItems(
      p: p0,
      items: list.append(item: item, onto: items),
    ),
  }
}

function parseNamedImportItems(p: Parser, items: List<ImportItem>): NamedItems {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkRBrace => NamedItems(p: bump(p: p0), items: items),
    TkKwType => {
      let p1 = bump(p: p0)
      let p2 = skipNl(p: p1)
      let t2 = peek(p: p2)
      // R-LINEAR: named type imports accept the `=` sigil (`type =File`).
      produce match t2.kind {
        TkEq => {
          let pEq = skipNl(p: bump(p: p2))
          let tName = peek(p: pEq)
          produce match tName.kind {
            TkUpper(name) => appendNamedImportItem(
              p: bump(p: pEq),
              items: items,
              item: ImportItem(name: name, isType: Yes, linear: Linear),
            ),
            // Host E0023: `type =parse` — named import items must be uppercase.
            TkLower(name) => NamedItems(
              p: report(
                p: bump(p: pEq),
                code: "E0023",
                span: tName.span,
                message: "named import items must be types or constructors (uppercase names)",
              ),
              items: list.append(
                item: ImportItem(name: name, isType: Yes, linear: Linear),
                onto: items,
              ),
            ),
            _ => NamedItems(
              p: report(
                p: pEq,
                code: "E0011",
                span: tName.span,
                message: "expected type name after `=`",
              ),
              items: items,
            ),
          }
        },
        TkUpper(name) => appendNamedImportItem(
          p: bump(p: p2),
          items: items,
          item: ImportItem(name: name, isType: Yes, linear: Unrestricted),
        ),
        // Host E0023: `type parse` — named import items must be uppercase.
        TkLower(name) => NamedItems(
          p: report(
            p: bump(p: p2),
            code: "E0023",
            span: t2.span,
            message: "named import items must be types or constructors (uppercase names)",
          ),
          items: list.append(
            item: ImportItem(name: name, isType: Yes, linear: Unrestricted),
            onto: items,
          ),
        ),
        _ => NamedItems(
          p: report(p: p2, code: "E0011", span: t2.span, message: "expected type name"),
          items: items,
        ),
      }
    },
    TkUpper(name) => appendNamedImportItem(
      p: bump(p: p0),
      items: items,
      item: ImportItem(name: name, isType: No, linear: Unrestricted),
    ),
    TkLower(name) => {
      // allow `type X` was handled; bare lower rare in named imports
      produce appendNamedImportItem(
        p: bump(p: p0),
        items: items,
        item: ImportItem(name: name, isType: No, linear: Unrestricted),
      )
    },
    _ => NamedItems(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected import item"),
      items: items,
    ),
  }
}

// ─── declarations ─────────────────────────────────────────────────────

type DeclR = DeclR(p: Parser, decl: Decl)

function parseDecl(p: Parser): DeclR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkKwExport => {
      let p1 = bump(p: p0)
      produce parseDeclAfterExport(p: skipNl(p: p1), exported: Exported, start: t.span)
    },
    TkKwFunction => parseFunction(p: bump(p: p0), exported: Internal, isAsync: No, start: t.span),
    TkKwLet => parseLetDecl(p: bump(p: p0), exported: Internal, start: t.span),
    TkKwType => parseTypeDecl(p: bump(p: p0), exported: Internal, start: t.span),
    TkKwExtern => parseExtern(p: bump(p: p0), start: t.span),
    TkKwTest => parseTest(p: bump(p: p0), start: t.span),
    TkKwAsync => {
      let p1 = bump(p: p0)
      let p2 = skipNl(p: p1)
      let t2 = peek(p: p2)
      produce match t2.kind {
        TkKwFunction => parseFunction(p: bump(p: p2), exported: Internal, isAsync: Yes, start: t.span),
        TkKwTest => parseTest(p: bump(p: p2), start: t.span),
        _ => {
          let p1 = report(
            p: p2,
            code: "E0011",
            span: t2.span,
            message: "expected `function` or `test` after `async`",
          )
          produce DeclR(
            p: ensureProgress(
              before: p0,
              after: p1,
              why: "expected declaration after `async`",
            ),
            decl: DLet(
              name: "err",
      linear: Unrestricted,
              ty: None,
              value: EInt(value: 0, span: t.span),
              exported: Internal,
              span: t.span,
            ),
          )
        },
      }
    },
    // Host E0013: bare expression at module level.
    TkInt(_) => moduleLevelExprDecl(p: p0, span: t.span, found: "integer"),
    TkFloat(_) => moduleLevelExprDecl(p: p0, span: t.span, found: "float"),
    TkStr(_) => moduleLevelExprDecl(p: p0, span: t.span, found: "string"),
    TkLower(name) => if (name == "law") {
      produce parseLaw(p: bump(p: p0), exported: Internal, start: t.span)
    } else if (name == "proof") {
      produce parseProof(p: bump(p: p0), start: t.span)
    } else {
      produce moduleLevelExprDecl(p: p0, span: t.span, found: "name `" + name + "`")
    },
    TkUpper(name) => moduleLevelExprDecl(p: p0, span: t.span, found: "name `" + name + "`"),
    TkLParen => moduleLevelExprDecl(p: p0, span: t.span, found: "`(`"),
    TkLBracket => moduleLevelExprDecl(p: p0, span: t.span, found: "`[`"),
    TkLBrace => moduleLevelExprDecl(p: p0, span: t.span, found: "`{`"),
    TkRBrace => moduleLevelExprDecl(p: p0, span: t.span, found: "`}`"),
    TkKwElse => moduleLevelExprDecl(p: p0, span: t.span, found: "`else`"),
    TkKwIf => moduleLevelExprDecl(p: p0, span: t.span, found: "`if`"),
    TkKwMatch => moduleLevelExprDecl(p: p0, span: t.span, found: "`match`"),
    _ => {
      // recover: skip one token (always progress)
      let p1 = report(p: p0, code: "E0011", span: t.span, message: "expected a declaration")
      produce DeclR(
        p: ensureProgress(before: p0, after: p1, why: "expected a declaration"),
        decl: DLet(
          name: "err",
      linear: Unrestricted,
          ty: None,
          value: EInt(value: 0, span: t.span),
          exported: Internal,
          span: t.span,
        ),
      )
    },
  }
}

function moduleLevelExprDecl(p: Parser, span: Span, found: String): DeclR {
  let p1 = report(
    p: p,
    code: "E0013",
    span: span,
    message: "bare expression at module level (found " + found + ")",
  )
  return DeclR(
    // This recovery path intentionally owns the offending token; consuming it
    // directly avoids adding a second generic E0011 beside the precise E0013.
    p: bump(p: p1),
    decl: DLet(
      name: "err",
      linear: Unrestricted,
      ty: None,
      value: EInt(value: 0, span: span),
      exported: Internal,
      span: span,
    ),
  )
}

function parseDeclAfterExport(p: Parser, exported: Visibility, start: Span): DeclR {
  let t = peek(p: p)
  return match t.kind {
    TkLower(name) => if (name == "law") {
      produce parseLaw(p: bump(p: p), exported: exported, start: start)
    } else {
      produce DeclR(
        p: report(p: p, code: "E0011", span: t.span, message: "expected declaration after `export`"),
        decl: DLet(name: "err", linear: Unrestricted, ty: None, value: EInt(value: 0, span: start), exported: Internal, span: start),
      )
    },
    TkKwFunction => parseFunction(p: bump(p: p), exported: exported, isAsync: No, start: start),
    TkKwLet => parseLetDecl(p: bump(p: p), exported: exported, start: start),
    TkKwType => parseTypeDecl(p: bump(p: p), exported: exported, start: start),
    // Host E0022: `export` is not legal on extern / test.
    TkKwExtern => DeclR(
      p: report(
        p: p,
        code: "E0022",
        span: start,
        message: "`export` is not legal on extern blocks",
      ),
      decl: DExtern(path: "", fns: [], span: start),
    ),
    TkKwTest => DeclR(
      p: report(
        p: p,
        code: "E0022",
        span: start,
        message: "`export` is not legal on test declarations",
      ),
      decl: DTest(name: "", body: [], span: start),
    ),
    TkKwAsync => {
      let p1 = bump(p: p)
      let p2 = skipNl(p: p1)
      produce parseFunction(p: bump(p: p2), exported: exported, isAsync: Yes, start: start)
    },
    _ => {
      let p1 = report(
        p: p,
        code: "E0011",
        span: t.span,
        message: "expected declaration after `export`",
      )
      produce DeclR(
        p: ensureProgress(before: p, after: p1, why: "expected declaration after `export`"),
        decl: DLet(
          name: "err",
      linear: Unrestricted,
          ty: None,
          value: EInt(value: 0, span: start),
          exported: Internal,
          span: start,
        ),
      )
    },
  }
}

function parseFunction(p: Parser, exported: Visibility, isAsync: Pred, start: Span): DeclR {
  let p0 = skipNl(p: p)
  let tName = peek(p: p0)
  return match tName.kind {
    TkLower(name) => {
      let p1 = bump(p: p0)
      let p1g = parseOptionalGenericParams(p: skipNl(p: p1))
      let pr = parseParamList(p: skipNl(p: p1g.p))
      let p2 = skipNl(p: pr.p)
      let tColon = peek(p: p2)
      let retR = match tColon.kind {
        TkColon => parseTypeExpr(p: bump(p: p2)),
        _ => TyR(p: p2, ty: TEHole),
      }
      let p3 = skipNl(p: retR.p)
      let body = parseBlockItems(p: p3)
      produce DeclR(
        p: body.p,
        decl: DFunction(
          name: name,
          generics: p1g.names,
          params: pr.params,
          ret: retR.ty,
          body: body.items,
          exported: exported,
          isAsync: isAsync,
          span: start,
        ),
      )
    },
    _ => DeclR(
      p: report(p: p0, code: "E0011", span: tName.span, message: "expected function name"),
      decl: DFunction(
        name: "_",
        generics: [],
        params: [],
        ret: TEHole,
        body: [],
        exported: Internal,
        isAsync: No,
        span: start,
      ),
    ),
  }
}

type ParamsR = ParamsR(p: Parser, params: List<Param>)

function parseParamList(p: Parser): ParamsR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkLParen => parseParams(p: bump(p: p0), params: []),
    _ => ParamsR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected `(` for parameters"),
      params: [],
    ),
  }
}

function parseParams(p: Parser, params: List<Param>): ParamsR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkRParen => ParamsR(p: bump(p: p0), params: params),
    TkLower(name) => {
      // Host: `_` is not a function/extern parameter label (R-M2-45).
      if (name == "_") {
        let pBad = report(
          p: bump(p: p0),
          code: "E0011",
          span: t.span,
          message: "expected a lowercase name as a function parameter label, found `_`",
        )
        produce parseParams(p: pBad, params: params)
      } else {
        let p1 = bump(p: p0)
        let p2 = skipNl(p: p1)
        let t2 = peek(p: p2)
        produce match t2.kind {
          TkColon => {
            let tr = parseTypeExpr(p: bump(p: p2))
            let param = Param(name: name, ty: tr.ty, span: t.span)
            let p3 = skipNl(p: tr.p)
            let t3 = peek(p: p3)
            produce match t3.kind {
              TkComma => parseParams(p: bump(p: p3), params: list.append(item: param, onto: params)),
              TkRParen => ParamsR(p: bump(p: p3), params: list.append(item: param, onto: params)),
              _ => parseParams(p: p3, params: list.append(item: param, onto: params)),
            }
          },
          // An omitted declared-function parameter annotation is well-formed
          // syntax with a type hole; checking rejects it with E0311
          // (R-PUBLIC-COMPLETE-INTERFACE). Extern parameters keep their own
          // grammar, where a missing annotation is E0011.
          TkComma => parseParams(
            p: bump(p: p2),
            params: list.append(item: Param(name: name, ty: TEHole, span: t.span), onto: params),
          ),
          TkRParen => ParamsR(
            p: bump(p: p2),
            params: list.append(item: Param(name: name, ty: TEHole, span: t.span), onto: params),
          ),
          _ => {
            let pBad = report(
              p: p2,
              code: "E0011",
              span: t2.span,
              message: "expected `:`, `,` or `)` after parameter `" + name + "`",
            )
            produce parseParams(p: pBad, params: params)
          },
        }
      }
    },
    _ => ParamsR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected parameter"),
      params: params,
    ),
  }
}

function parseLetDecl(p: Parser, exported: Visibility, start: Span): DeclR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  // R-LINEAR: module-level `let =x = …` binder sigil (always E0421 in checker).
  return match t.kind {
    TkEq => {
      let pLin = skipNl(p: bump(p: p0))
      let tLin = peek(p: pLin)
      produce match tLin.kind {
        TkLower(name) => parseLetDeclNamed(
          p: bump(p: pLin),
          name: name,
          linear: Linear,
          exported: exported,
          start: start,
        ),
        _ => DeclR(
          p: report(
            p: pLin,
            code: "E0011",
            span: tLin.span,
            message: "expected let binder name after `=`",
          ),
          decl: DLet(
            name: "_",
            linear: Linear,
            ty: None,
            value: EInt(value: 0, span: start),
            exported: Internal,
            span: start,
          ),
        ),
      }
    },
    TkLower(name) => parseLetDeclNamed(
      p: bump(p: p0),
      name: name,
      linear: Unrestricted,
      exported: exported,
      start: start,
    ),
    _ => DeclR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected let name"),
      decl: DLet(
        name: "_",
        linear: Unrestricted,
        ty: None,
        value: EInt(value: 0, span: start),
        exported: Internal,
        span: start,
      ),
    ),
  }
}

function parseLetDeclNamed(
  p: Parser,
  name: String,
  linear: Linearity,
  exported: Visibility,
  start: Span,
): DeclR {
  let p2 = skipNl(p: p)
  let t2 = peek(p: p2)
  let tyR = match t2.kind {
    TkColon => {
      let tr = parseTypeExpr(p: bump(p: p2))
      produce TyOptR(p: tr.p, ty: Some(tr.ty))
    },
    _ => TyOptR(p: p2, ty: None),
  }
  let p3 = skipNl(p: tyR.p)
  let t3 = peek(p: p3)
  let p4 = match t3.kind {
    TkEq => bump(p: p3),
    _ => report(p: p3, code: "E0011", span: t3.span, message: "expected `=` in let"),
  }
  let er = parseExpr(p: skipNl(p: p4), minBp: 0)
  return DeclR(
    p: er.p,
    decl: DLet(
      name: name,
      linear: linear,
      ty: tyR.ty,
      value: er.expr,
      exported: exported,
      span: start,
    ),
  )
}

type TyOptR = TyOptR(p: Parser, ty: Option<TypeExpr>)

function parseTypeDecl(p: Parser, exported: Visibility, start: Span): DeclR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  // R-LINEAR: `type =Name = …` declaration sigil.
  return match t.kind {
    TkEq => {
      let pLin = skipNl(p: bump(p: p0))
      let tLin = peek(p: pLin)
      produce match tLin.kind {
        TkUpper(name) => parseTypeDeclNamed(
          p: bump(p: pLin),
          name: name,
          linear: Linear,
          exported: exported,
          start: start,
        ),
        _ => DeclR(
          p: report(
            p: pLin,
            code: "E0011",
            span: tLin.span,
            message: "expected type name after `=`",
          ),
          decl: DType(
            name: "_",
            linear: Linear,
            generics: [],
            ctors: [],
            exported: exported,
            span: start,
          ),
        ),
      }
    },
    TkUpper(name) => parseTypeDeclNamed(
      p: bump(p: p0),
      name: name,
      linear: Unrestricted,
      exported: exported,
      start: start,
    ),
    _ => DeclR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected type name"),
      decl: DType(name: "_", linear: Unrestricted, generics: [], ctors: [], exported: exported, span: start),
    ),
  }
}

function parseTypeDeclNamed(
  p: Parser,
  name: String,
  linear: Linearity,
  exported: Visibility,
  start: Span,
): DeclR {
  // Optional generics <...>; empty `<>` is E0011 (host §3.6).
  let p2 = parseOptionalGenericParams(p: skipNl(p: p))
  let p3 = skipNl(p: p2.p)
  let t2 = peek(p: p3)
  return match t2.kind {
    TkEq => {
      let rhs = skipNl(p: bump(p: p3))
      produce parseTypeDeclRhs(
        p: rhs,
        name: name,
        linear: linear,
        generics: p2.names,
        exported: exported,
        span: start,
      )
    },
    _ => DeclR(
      p: report(p: p3, code: "E0011", span: t2.span, message: "expected `=` in type decl"),
      decl: DType(
        name: name,
        linear: linear,
        generics: p2.names,
        ctors: [],
        exported: exported,
        span: start,
      ),
    ),
  }
}

function parseTypeDeclRhs(
  p: Parser,
  name: String,
  linear: Linearity,
  generics: List<String>,
  exported: Visibility,
  span: Span,
): DeclR {
  let t = peek(p: p)
  return match t.kind {
    // A leading bar is an explicit ADT marker, including the one-variant
    // `type Error = | Invalid` form.
    TkPipe => {
      let cr = parseCtors(p: p, ctors: [])
      produce DeclR(
        p: cr.p,
        decl: DType(
          name: name,
          linear: linear,
          generics: generics,
          ctors: cr.ctors,
          exported: exported,
          span: span,
        ),
      )
    },
    TkUpper(rhsName) => {
      let afterName = skipNl(p: bump(p: p))
      let next = peek(p: afterName)
      produce match next.kind {
        TkLParen => {
          let cr = parseCtors(p: p, ctors: [])
          produce DeclR(
            p: cr.p,
            decl: DType(
              name: name,
              linear: linear,
              generics: generics,
              ctors: cr.ctors,
              exported: exported,
              span: span,
            ),
          )
        },
        TkPipe => {
          let cr = parseCtors(p: p, ctors: [])
          produce DeclR(
            p: cr.p,
            decl: DType(
              name: name,
              linear: linear,
              generics: generics,
              ctors: cr.ctors,
              exported: exported,
              span: span,
            ),
          )
        },
        _ => if (rhsName == name) {
          let cr = parseCtors(p: p, ctors: [])
          produce DeclR(
            p: cr.p,
            decl: DType(
              name: name,
              linear: linear,
              generics: generics,
              ctors: cr.ctors,
              exported: exported,
              span: span,
            ),
          )
        } else {
          let parsed = parseTypeExpr(p: p)
          produce DeclR(
            p: parsed.p,
            decl: DTypeEquation(
              name: name,
              linear: linear,
              generics: generics,
              rhs: parsed.ty,
              exported: exported,
              span: span,
            ),
          )
        },
      }
    },
    TkLBrace => {
      let inside = peek(p: skipNl(p: bump(p: p)))
      produce match inside.kind {
        // Anonymous record equation. Constructor subsets begin uppercase and
        // remain on the existing nominal path until their dedicated type is
        // introduced into the compact checker.
        TkLower(_) => {
          let parsed = parseTypeExpr(p: p)
          produce DeclR(
            p: parsed.p,
            decl: DTypeEquation(
              name: name,
              linear: linear,
              generics: generics,
              rhs: parsed.ty,
              exported: exported,
              span: span,
            ),
          )
        },
        TkUpper(_) => parseTypeSubset(
          p: bump(p: p),
          name: name,
          linear: linear,
          generics: generics,
          exported: exported,
          span: span,
          constructors: [],
        ),
        _ => {
          let cr = parseCtors(p: p, ctors: [])
          produce DeclR(
            p: cr.p,
            decl: DType(
              name: name,
              linear: linear,
              generics: generics,
              ctors: cr.ctors,
              exported: exported,
              span: span,
            ),
          )
        },
      }
    },
    _ => {
      let parsed = parseTypeExpr(p: p)
      produce DeclR(
        p: parsed.p,
        decl: DTypeEquation(
          name: name,
          linear: linear,
          generics: generics,
          rhs: parsed.ty,
          exported: exported,
          span: span,
        ),
      )
    },
  }
}

function parseTypeSubset(
  p: Parser,
  name: String,
  linear: Linearity,
  generics: List<String>,
  exported: Visibility,
  span: Span,
  constructors: List<String>,
): DeclR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkUpper(constructor) => {
      let after = skipNl(p: bump(p: p0))
      let separator = peek(p: after)
      let names = list.append(item: constructor, onto: constructors)
      produce match separator.kind {
        TkComma => parseTypeSubset(
          p: bump(p: after),
          name: name,
          linear: linear,
          generics: generics,
          exported: exported,
          span: span,
          constructors: names,
        ),
        TkRBrace => finishTypeSubset(
          p: bump(p: after),
          name: name,
          linear: linear,
          generics: generics,
          exported: exported,
          span: span,
          constructors: names,
        ),
        _ => DeclR(
          p: report(
            p: after,
            code: "E0011",
            span: separator.span,
            message: "expected `,` or `}` in ADT subset",
          ),
          decl: DTypeSubset(
            name: name,
            linear: linear,
            generics: generics,
            constructors: names,
            parent: "?",
            exported: exported,
            span: span,
          ),
        ),
      }
    },
    _ => DeclR(
      p: report(
        p: p0,
        code: "E0011",
        span: t.span,
        message: "ADT subset must list at least one constructor",
      ),
      decl: DTypeSubset(
        name: name,
        linear: linear,
        generics: generics,
        constructors: constructors,
        parent: "?",
        exported: exported,
        span: span,
      ),
    ),
  }
}

function finishTypeSubset(
  p: Parser,
  name: String,
  linear: Linearity,
  generics: List<String>,
  exported: Visibility,
  span: Span,
  constructors: List<String>,
): DeclR {
  let p0 = skipNl(p: p)
  let ofToken = peek(p: p0)
  let p1 = match ofToken.kind {
    TkLower(word) => if (word == "of") {
      produce skipNl(p: bump(p: p0))
    } else {
      produce report(
        p: p0,
        code: "E0011",
        span: ofToken.span,
        message: "expected `of` after ADT subset",
      )
    },
    _ => report(
      p: p0,
      code: "E0011",
      span: ofToken.span,
      message: "expected `of` after ADT subset",
    ),
  }
  let parentToken = peek(p: p1)
  return match parentToken.kind {
    TkUpper(parent) => DeclR(
      p: bump(p: p1),
      decl: DTypeSubset(
        name: name,
        linear: linear,
        generics: generics,
        constructors: constructors,
        parent: parent,
        exported: exported,
        span: span,
      ),
    ),
    _ => DeclR(
      p: report(
        p: p1,
        code: "E0011",
        span: parentToken.span,
        message: "expected parent type after ADT subset `of`",
      ),
      decl: DTypeSubset(
        name: name,
        linear: linear,
        generics: generics,
        constructors: constructors,
        parent: "?",
        exported: exported,
        span: span,
      ),
    ),
  }
}

type GenericParamsR = GenericParamsR(p: Parser, names: List<String>)

/// Parse and retain `<A, B>` after a type/function name. Generic names are a
/// real lexical type scope; erasing them made the checker unable to distinguish
/// a legitimate `T` from an unbound user type.
function parseOptionalGenericParams(p: Parser): GenericParamsR {
  let t = peek(p: p)
  return match t.kind {
    TkLt => {
      let open = t.span
      let p1 = skipNl(p: bump(p: p))
      let t1 = peek(p: p1)
      produce match t1.kind {
        TkGt => {
          let span = diag.span(start: open.start, end: t1.span.end)
          let p2 = report(
            p: bump(p: p1),
            code: "E0011",
            span: span,
            message: "generic parameter lists cannot be empty",
          )
          produce GenericParamsR(p: p2, names: [])
        },
        _ => parseGenericParamNames(p: p1, names: []),
      }
    },
    _ => GenericParamsR(p: p, names: []),
  }
}

function parseGenericParamNames(p: Parser, names: List<String>): GenericParamsR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkUpper(name) => {
      let p1 = skipNl(p: bump(p: p0))
      let nextNames = list.append(item: name, onto: names)
      produce match peek(p: p1).kind {
        TkComma => parseGenericParamNames(p: bump(p: p1), names: nextNames),
        TkGt => GenericParamsR(p: bump(p: p1), names: nextNames),
        _ => GenericParamsR(
          p: report(
            p: p1,
            code: "E0011",
            span: peek(p: p1).span,
            message: "expected `,` or `>` in generic parameter list",
          ),
          names: nextNames,
        ),
      }
    },
    _ => GenericParamsR(
      p: report(
        p: p0,
        code: "E0011",
        span: t.span,
        message: "expected an uppercase generic parameter name",
      ),
      names: names,
    ),
  }
}

/// Skip `<...>` without empty-check (extern renames / call sites that already
/// validated structure elsewhere). Prefer `parseOptionalGenericParams` on decls.
function skipAngleGenerics(p: Parser): Parser {
  let t = peek(p: p)
  return match t.kind {
    TkLt => skipUntilGt(p: bump(p: p), depth: 1),
    _ => p,
  }
}

function skipUntilGt(p: Parser, depth: Int): Parser {
  if (depth <= 0) {
    return p
  } else {
    let t = peek(p: p)
    return match t.kind {
      TkEof => p,
      TkLt => skipUntilGt(p: bump(p: p), depth: inc(n: depth)),
      TkGt => skipUntilGt(p: bump(p: p), depth: dec(n: depth)),
      _ => skipUntilGt(p: bump(p: p), depth: depth),
    }
  }
}

type CtorsR = CtorsR(p: Parser, ctors: List<Ctor>)

function parseCtors(p: Parser, ctors: List<Ctor>): CtorsR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  // leading |
  let p1 = match t.kind {
    TkPipe => skipNl(p: bump(p: p0)),
    _ => p0,
  }
  let t1 = peek(p: p1)
  return match t1.kind {
    TkUpper(name) => {
      let p2 = bump(p: p1)
      let p3 = skipNl(p: p2)
      let t2 = peek(p: p3)
      // `List<Int> | Y` — generic application is a type expr, not a ctor list entry.
      produce match t2.kind {
        TkLt => {
          let pGen = skipUntilGt(p: bump(p: p3), depth: 1)
          let pAfter = skipNl(p: pGen)
          let tPipe = peek(p: pAfter)
          produce match tPipe.kind {
            TkPipe => CtorsR(
              p: report(
                p: bump(p: pAfter),
                code: "E0014",
                span: tPipe.span,
                message: "`|` after a non-constructor type expression; constructor lists start with a bare name or leading `|`",
              ),
              ctors: ctors,
            ),
            _ => CtorsR(p: pAfter, ctors: ctors),
          }
        },
        TkLParen => {
          let cr = parseCtorPayload(p: bump(p: p3), name: name)
          let p4 = skipNl(p: cr.p)
          let t3 = peek(p: p4)
          let acc = list.append(item: cr.ctor, onto: ctors)
          produce match t3.kind {
            TkPipe => parseCtors(p: p4, ctors: acc),
            _ => CtorsR(p: p4, ctors: acc),
          }
        },
        _ => {
          let cr = CtorR(p: p3, ctor: CtorNullary(name: name))
          let p4 = skipNl(p: cr.p)
          let t3 = peek(p: p4)
          let acc = list.append(item: cr.ctor, onto: ctors)
          produce match t3.kind {
            TkPipe => parseCtors(p: p4, ctors: acc),
            _ => CtorsR(p: p4, ctors: acc),
          }
        },
      }
    },
    TkLBrace => {
      // Record/dict type RHS or subset form. Consume `{` then skip to matching `}`
      // (open:1). After the braced type, `|` is illegal (E0014).
      let pSkip = skipBalanced(p: bump(p: p1), open: 1)
      let pAfter = skipNl(p: pSkip)
      let tPipe = peek(p: pAfter)
      produce match tPipe.kind {
        TkPipe => CtorsR(
          p: report(
            p: bump(p: pAfter),
            code: "E0014",
            span: tPipe.span,
            message: "`|` after a non-constructor type expression; constructor lists start with a bare name or leading `|`",
          ),
          ctors: ctors,
        ),
        TkLower(word) => if (word == "of") {
          // `{ A, B } of Parent` subset. The compact AST currently retains
          // the alias boundary but not its member metadata; still consume the
          // complete legal surface so following declarations remain aligned.
          let parent = parseTypeExpr(p: skipNl(p: bump(p: pAfter)))
          produce CtorsR(p: parent.p, ctors: ctors)
        } else {
          produce CtorsR(p: pSkip, ctors: ctors)
        },
        _ => CtorsR(p: pSkip, ctors: ctors),
      }
    },
    // Function-type / parenthesized type RHS: `(T) => R`, `() => R`, or bare `(T)` (E0014).
    TkLParen => {
      let tr = parseTypeExpr(p: p1)
      produce CtorsR(p: tr.p, ctors: ctors)
    },
    _ => {
      // Abstract / equation RHS: leave tokens for outer recovery; if a pipe
      // follows a non-ctor type expression that was already consumed, callers
      // handle it. First token neither Upper nor `|`/`{`/`(` → abstract empty.
      produce CtorsR(p: p1, ctors: ctors)
    },
  }
}

type CtorR = CtorR(p: Parser, ctor: Ctor)

function parseCtorPayload(p: Parser, name: String): CtorR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  // Shape: lower: Type  or  Payload: TypeExpr. Empty `Name()` is E0014.
  return match t.kind {
    TkRParen => CtorR(
      p: report(
        p: bump(p: p0),
        code: "E0014",
        span: t.span,
        message: "constructor takes no empty parameter list",
      ),
      ctor: CtorNullary(name: name),
    ),
    TkKwPrivate => parseCtorShape(p: p0, name: name, fields: []),
    TkLower(_) => parseCtorShape(p: p0, name: name, fields: []),
    _ => {
      let tr = parseTypeExpr(p: p0)
      let p1 = skipNl(p: tr.p)
      let t1 = peek(p: p1)
      let p2 = match t1.kind {
        TkRParen => bump(p: p1),
        _ => report(p: p1, code: "E0011", span: t1.span, message: "expected `)` after ctor payload"),
      }
      produce CtorR(p: p2, ctor: CtorPayload(name: name, ty: tr.ty))
    },
  }
}

function parseCtorShape(p: Parser, name: String, fields: List<CtorField>): CtorR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkRParen => CtorR(p: bump(p: p0), ctor: CtorShape(name: name, fields: fields)),
    TkKwPrivate => {
      let p1 = bump(p: p0)
      produce parseCtorShapeField(
        p: skipNl(p: p1),
        name: name,
        fields: fields,
        isPrivate: Yes,
      )
    },
    TkLower(_) => parseCtorShapeField(
      p: p0,
      name: name,
      fields: fields,
      isPrivate: No,
    ),
    // Host E0014: mixed shape + payload (`C(a: Int, Float)`).
    TkUpper(_) => CtorR(
      p: report(
        p: p0,
        code: "E0014",
        span: t.span,
        message: "constructor parameters must be either all named (shape form) or exactly one unnamed type (payload form); §3.3 defines two forms",
      ),
      ctor: CtorShape(name: name, fields: fields),
    ),
    _ => CtorR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected ctor field"),
      ctor: CtorShape(name: name, fields: fields),
    ),
  }
}

function parseCtorShapeField(
  p: Parser,
  name: String,
  fields: List<CtorField>,
  isPrivate: Pred,
): CtorR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkLower(fname) => {
      let p1 = bump(p: p0)
      let p2 = skipNl(p: p1)
      let t2 = peek(p: p2)
      produce match t2.kind {
        TkColon => {
          let tr = parseTypeExpr(p: bump(p: p2))
          let ctorField = CtorField(name: fname, ty: tr.ty, isPrivate: isPrivate)
          let p3 = skipNl(p: tr.p)
          let t3 = peek(p: p3)
          produce match t3.kind {
            TkComma => parseCtorShape(
              p: bump(p: p3),
              name: name,
              fields: list.append(item: ctorField, onto: fields),
            ),
            TkRParen => CtorR(
              p: bump(p: p3),
              ctor: CtorShape(name: name, fields: list.append(item: ctorField, onto: fields)),
            ),
            _ => parseCtorShape(
              p: p3,
              name: name,
              fields: list.append(item: ctorField, onto: fields),
            ),
          }
        },
        _ => CtorR(
          p: report(p: p2, code: "E0011", span: t2.span, message: "expected `:` in ctor field"),
          ctor: CtorShape(name: name, fields: fields),
        ),
      }
    },
    _ => CtorR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected field name after `private`"),
      ctor: CtorShape(name: name, fields: fields),
    ),
  }
}

function parseExtern(p: Parser, start: Span): DeclR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkStr(path) => {
      let p1 = bump(p: p0)
      let p2 = skipNl(p: p1)
      let t2 = peek(p: p2)
      produce match t2.kind {
        TkLBrace => {
          let fr = parseExternFns(p: bump(p: p2), fns: [])
          produce DeclR(
            p: fr.p,
            decl: DExtern(path: path, fns: fr.fns, span: start),
          )
        },
        TkLower(clause) => if (clause == "for") {
          produce parseExternTargetImplementation(
            p: bump(p: p2),
            path: path,
            start: start,
          )
        } else {
          produce DeclR(
            p: report(
              p: p2,
              code: "E0011",
              span: t2.span,
              message: "expected `{` or `for web implements` after extern path",
            ),
            decl: DExtern(path: path, fns: [], span: start),
          )
        },
        _ => DeclR(
          p: report(
            p: p2,
            code: "E0011",
            span: t2.span,
            message: "expected `{` or `for web implements` after extern path",
          ),
          decl: DExtern(path: path, fns: [], span: start),
        ),
      }
    },
    _ => DeclR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected extern path string"),
      decl: DExtern(path: "", fns: [], span: start),
    ),
  }
}

function parseExternTargetImplementation(p: Parser, path: String, start: Span): DeclR {
  let p0 = skipNl(p: p)
  let target = peek(p: p0)
  return match target.kind {
    TkLower(name) => if (name == "web" || name == "posix") {
      let externTarget = if (name == "web") { produce ExternWeb } else { produce ExternPosix }
      let p1 = skipNl(p: bump(p: p0))
      let keyword = peek(p: p1)
      produce match keyword.kind {
        TkLBrace => if (name == "posix") {
          let parsed = parseExternPosixDeclarations(
            p: bump(p: p1),
            types: [],
            functionTypes: [],
            constants: [],
            callbacks: [],
            functions: [],
          )
          produce DeclR(
            p: parsed.p,
            decl: DExternTarget(
              path: path,
              target: ExternPosix,
              body: ExternDeclarations(
                types: parsed.types,
                functionTypes: parsed.functionTypes,
                constants: parsed.constants,
                callbacks: parsed.callbacks,
                functions: parsed.functions,
              ),
              span: start,
            ),
          )
        } else {
          produce DeclR(
            p: report(
              p: p1,
              code: "E0011",
              span: keyword.span,
              message: "direct target extern declarations are available only for `posix`",
            ),
            decl: DExternTarget(
              path: path,
              target: ExternWeb,
              body: ExternDeclarations(
                types: [],
                functionTypes: [],
                constants: [],
                callbacks: [],
                functions: [],
              ),
              span: start,
            ),
          )
        },
        TkLower(word) => if (word == "implements") {
          let p2 = skipNl(p: bump(p: p1))
          let open = peek(p: p2)
          produce match open.kind {
            TkLBrace => {
              let parsed = parseExternImplementations(p: bump(p: p2), implementations: [])
              produce DeclR(
                p: parsed.p,
                decl: DExternTarget(
                  path: path,
                  target: externTarget,
                  body: ExternImplementations(parsed.implementations),
                  span: start,
                ),
              )
            },
            _ => DeclR(
              p: report(
                p: p2,
                code: "E0011",
                span: open.span,
                message: "expected `{` after target extern `implements`",
              ),
              decl: DExternTarget(
                path: path,
                target: externTarget,
                body: ExternImplementations([]),
                span: start,
              ),
            ),
          }
        } else {
          produce DeclR(
            p: report(
              p: p1,
              code: "E0011",
              span: keyword.span,
              message: "expected `implements` after target extern declaration",
            ),
            decl: DExternTarget(
              path: path,
              target: externTarget,
              body: ExternImplementations([]),
              span: start,
            ),
          )
        },
        _ => DeclR(
          p: report(
            p: p1,
            code: "E0011",
            span: keyword.span,
            message: "expected `implements` after target extern declaration",
          ),
          decl: DExternTarget(
            path: path,
            target: externTarget,
            body: ExternImplementations([]),
            span: start,
          ),
        ),
      }
    } else {
      produce DeclR(
        p: report(
          p: p0,
          code: "E0011",
          span: target.span,
          message: "unknown extern implementation target `" + name
            + "`; expected `web` or `posix`",
        ),
        decl: DExternTarget(
          path: path,
          target: ExternWeb,
          body: ExternImplementations([]),
          span: start,
        ),
      )
    },
    _ => DeclR(
      p: report(
        p: p0,
        code: "E0011",
        span: target.span,
        message: "expected `web` or `posix` after `extern ... for`",
      ),
      decl: DExternTarget(
        path: path,
        target: ExternWeb,
        body: ExternImplementations([]),
        span: start,
      ),
    ),
  }
}

type ExtPosixDeclsR = ExtPosixDeclsR(
  p: Parser,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  constants: List<ExternConstant>,
  callbacks: List<ExternCallback>,
  functions: List<ExternCFunction>,
)

function parseExternPosixDeclarations(
  p: Parser,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  constants: List<ExternConstant>,
  callbacks: List<ExternCallback>,
  functions: List<ExternCFunction>,
): ExtPosixDeclsR {
  let p0 = skipNl(p: p)
  let token = peek(p: p0)
  return match token.kind {
    TkRBrace => ExtPosixDeclsR(
      p: bump(p: p0),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    ),
    TkKwType => parseExternPosixType(
      p: bump(p: p0),
      span: token.span,
      exported: Internal,
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    ),
    TkKwExport => {
      let afterExport = skipNl(p: bump(p: p0))
      let typeToken = peek(p: afterExport)
      produce match typeToken.kind {
        TkKwType => parseExternPosixType(
          p: bump(p: afterExport),
          span: token.span,
          exported: Exported,
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
        _ => ExtPosixDeclsR(
          p: report(
            p: afterExport,
            code: "E0011",
            span: typeToken.span,
            message: "only host types may be exported from a POSIX extern block",
          ),
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
      }
    },
    TkLower(word) => if (word == "callback") {
      produce parseExternPosixCallback(
        p: bump(p: p0),
        span: token.span,
        threaded: No,
        types: types,
        functionTypes: functionTypes,
        constants: constants,
        callbacks: callbacks,
        functions: functions,
      )
    } else if (word == "thread") {
      let afterThread = skipNl(p: bump(p: p0))
      let callbackToken = peek(p: afterThread)
      produce match callbackToken.kind {
        TkLower("callback") => parseExternPosixCallback(
          p: bump(p: afterThread),
          span: token.span,
          threaded: Yes,
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
        _ => ExtPosixDeclsR(
          p: report(
            p: afterThread,
            code: "E0011",
            span: callbackToken.span,
            message: "expected `callback` after `thread` in POSIX extern block",
          ),
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
      }
    } else if (word == "mutable") {
      let afterMutable = skipNl(p: bump(p: p0))
      let viewToken = peek(p: afterMutable)
      produce match viewToken.kind {
        TkLower("view") => parseExternPosixView(
          p: bump(p: afterMutable),
          span: token.span,
          mutableView: Yes,
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
        _ => ExtPosixDeclsR(
          p: report(
            p: afterMutable,
            code: "E0011",
            span: viewToken.span,
            message: "expected `view` after `mutable` in POSIX extern block",
          ),
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
      }
    } else if (word == "storage") {
      produce parseExternPosixStorage(
        p: bump(p: p0),
        span: token.span,
        types: types,
        functionTypes: functionTypes,
        constants: constants,
        callbacks: callbacks,
        functions: functions,
      )
    } else if (word == "view") {
      produce parseExternPosixView(
        p: bump(p: p0),
        span: token.span,
        mutableView: No,
        types: types,
        functionTypes: functionTypes,
        constants: constants,
        callbacks: callbacks,
        functions: functions,
      )
    } else if (word == "constant") {
      produce parseExternPosixConstant(
        p: bump(p: p0),
        span: token.span,
        variable: No,
        types: types,
        functionTypes: functionTypes,
        constants: constants,
        callbacks: callbacks,
        functions: functions,
      )
    } else if (word == "variable") {
      produce parseExternPosixConstant(
        p: bump(p: p0),
        span: token.span,
        variable: Yes,
        types: types,
        functionTypes: functionTypes,
        constants: constants,
        callbacks: callbacks,
        functions: functions,
      )
    } else if (word == "macro") {
      let afterMacro = skipNl(p: bump(p: p0))
      let functionToken = peek(p: afterMacro)
      produce match functionToken.kind {
        TkKwFunction => parseExternPosixFunction(
          p: bump(p: afterMacro),
          span: token.span,
          callKind: ExternCMacroFunction,
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
        _ => ExtPosixDeclsR(
          p: report(
            p: afterMacro,
            code: "E0011",
            span: functionToken.span,
            message: "expected `function` after `macro` in POSIX extern block",
          ),
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
      }
    } else if (word == "variadic") {
      let afterVariadic = skipNl(p: bump(p: p0))
      let functionToken = peek(p: afterVariadic)
      produce match functionToken.kind {
        TkKwFunction => parseExternPosixFunction(
          p: bump(p: afterVariadic),
          span: token.span,
          callKind: ExternCVariadicFunction,
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
        _ => ExtPosixDeclsR(
          p: report(
            p: afterVariadic,
            code: "E0011",
            span: functionToken.span,
            message: "expected `function` after `variadic` in POSIX extern block",
          ),
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
      }
    } else {
      produce ExtPosixDeclsR(
        p: report(
          p: p0,
          code: "E0011",
          span: token.span,
            message: "expected `type`, `function type`, `callback`, `storage`, `constant`, `variable`, or `function` in POSIX extern block",
        ),
        types: types,
        functionTypes: functionTypes,
        constants: constants,
        callbacks: callbacks,
        functions: functions,
      )
    },
    TkKwFunction => {
      let afterFunction = skipNl(p: bump(p: p0))
      let next = peek(p: afterFunction)
      produce match next.kind {
        TkKwType => parseExternPosixFunctionType(
          p: bump(p: afterFunction),
          span: token.span,
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
        _ => parseExternPosixFunction(
          p: afterFunction,
          span: token.span,
          callKind: ExternCFixedFunction,
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
      }
    },
    _ => ExtPosixDeclsR(
      p: report(
        p: p0,
        code: "E0011",
        span: token.span,
        message: "expected `type`, `function type`, `callback`, `storage`, `constant`, `variable`, or `function` in POSIX extern block",
      ),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    ),
  }
}

function parseExternPosixType(
  p: Parser,
  span: Span,
  exported: Visibility,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  constants: List<ExternConstant>,
  callbacks: List<ExternCallback>,
  functions: List<ExternCFunction>,
): ExtPosixDeclsR {
  let p0 = skipNl(p: p)
  let foreignToken = peek(p: p0)
  let foreign = match foreignToken.kind {
    TkLower(name) => name,
    TkUpper(name) => name,
    TkStr(name) => name,
    _ => "",
  }
  if (foreign == "") {
    return ExtPosixDeclsR(
      p: report(p: p0, code: "E0011", span: foreignToken.span, message: "expected C type name"),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    )
  }
  let p1 = skipNl(p: bump(p: p0))
  let asToken = peek(p: p1)
  if (!(match asToken.kind { TkKwAs => true, _ => false })) {
    return ExtPosixDeclsR(
      p: report(p: p1, code: "E0011", span: asToken.span, message: "expected `as` after C type name"),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    )
  }
  let p2 = skipNl(p: bump(p: p1))
  let localToken = peek(p: p2)
  let linear = match localToken.kind { TkEq => Linear, _ => Unrestricted }
  let p3 = if (linear == Linear) { produce skipNl(p: bump(p: p2)) } else { produce p2 }
  let local = peek(p: p3)
  return match local.kind {
    TkUpper(name) => {
      let carrier = parseExternTypeCarrier(p: skipNl(p: bump(p: p3)))
      let afterCarrier = skipNl(p: carrier.p)
      let open = peek(p: afterCarrier)
      let opaqueOperations = match open.kind {
        TkLBrace => if (linear == Linear && match carrier.carrier { None => true, Some(_) => false }) {
          produce parseExternOpaqueOperations(p: bump(p: afterCarrier), operations: [])
        } else {
          produce ExtStorageOpsR(
            p: report(
              p: afterCarrier,
              code: "E0011",
              span: open.span,
              message: "only a linear opaque external type may declare `null` observation",
            ),
            operations: [],
          )
        },
        _ => ExtStorageOpsR(p: carrier.p, operations: []),
      }
      produce parseExternPosixDeclarations(
        p: opaqueOperations.p,
        types: list.append(
          item: ExternType(
            foreign: foreign,
            local: name,
            linear: linear,
            exported: exported,
            carrier: carrier.carrier,
            storage: No,
            view: No,
            mutableView: No,
            dynamic: No,
            layout: None,
            operations: opaqueOperations.operations,
            span: span,
          ),
          onto: types,
        ),
        functionTypes: functionTypes,
        constants: constants,
        callbacks: callbacks,
        functions: functions,
      )
    },
    _ => ExtPosixDeclsR(
      p: report(p: p3, code: "E0011", span: local.span, message: "expected Uno type name after `as`"),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    ),
  }
}

function parseExternOpaqueOperations(
  p: Parser,
  operations: List<ExternStorageOperation>,
): ExtStorageOpsR {
  let p0 = skipNl(p: p)
  let token = peek(p: p0)
  return match token.kind {
    TkRBrace => ExtStorageOpsR(p: bump(p: p0), operations: operations),
    TkLower("null") => {
      let parsed = parseExternFnAfterName(
        p: bump(p: p0),
        foreign: "null",
        span: token.span,
        allowBorrow: Yes,
      )
      produce parseExternOpaqueOperations(
        p: parsed.p,
        operations: list.append(
          item: ExternStorageNull(
            signature: parsed.fn,
            parameters: parsed.parameters,
          ),
          onto: operations,
        ),
      )
    },
    _ => ExtStorageOpsR(
      p: report(
        p: p0,
        code: "E0011",
        span: token.span,
        message: "linear opaque external types permit only explicit `null` observation",
      ),
      operations: operations,
    ),
  }
}

type ExtCarrierR = ExtCarrierR(p: Parser, carrier: Option<String>)

/// Transparent host scalars use the deliberately narrow shape
/// `type "size_t" as Size(value: Int)`. The field is observable Uno data;
/// pointers and handles omit the shape and remain opaque.
function parseExternTypeCarrier(p: Parser): ExtCarrierR {
  let open = peek(p: p)
  return match open.kind {
    TkLParen => {
      let p1 = skipNl(p: bump(p: p))
      let field = peek(p: p1)
      produce match field.kind {
        TkLower(name) => {
          let p2 = skipNl(p: bump(p: p1))
          let colon = peek(p: p2)
          let p3 = match colon.kind {
            TkColon => skipNl(p: bump(p: p2)),
            _ => report(
              p: p2,
              code: "E0011",
              span: colon.span,
              message: "expected `:` in external scalar shape",
            ),
          }
          let scalar = peek(p: p3)
          let p4 = match scalar.kind {
            TkUpper("Int") => skipNl(p: bump(p: p3)),
            _ => report(
              p: p3,
              code: "E0011",
              span: scalar.span,
              message: "external scalar shape must contain exactly one Int field",
            ),
          }
          let close = peek(p: p4)
          let p5 = match close.kind {
            TkRParen => bump(p: p4),
            _ => report(
              p: p4,
              code: "E0011",
              span: close.span,
              message: "expected `)` after external scalar shape",
            ),
          }
          produce ExtCarrierR(p: p5, carrier: Some(name))
        },
        _ => ExtCarrierR(
          p: report(
            p: p1,
            code: "E0011",
            span: field.span,
            message: "expected field name in external scalar shape",
          ),
          carrier: None,
        ),
      }
    },
    _ => ExtCarrierR(p: p, carrier: None),
  }
}

type ExtStorageOpsR = ExtStorageOpsR(
  p: Parser,
  operations: List<ExternStorageOperation>,
)

type ExtStorageLayoutOpsR = ExtStorageLayoutOpsR(
  p: Parser,
  operations: List<ExternStorageOperation>,
  layout: Option<List<ExternLayoutField>>,
)

type ExtLayoutFieldsR = ExtLayoutFieldsR(
  p: Parser,
  fields: List<ExternLayoutField>,
)

type ExtFunctionOpsR = ExtFunctionOpsR(
  p: Parser,
  operations: List<ExternFunctionOperation>,
)

function parseExternPosixFunctionType(
  p: Parser,
  span: Span,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  constants: List<ExternConstant>,
  callbacks: List<ExternCallback>,
  functions: List<ExternCFunction>,
): ExtPosixDeclsR {
  let p0 = skipNl(p: p)
  let foreignToken = peek(p: p0)
  let foreign = match foreignToken.kind {
    TkLower(name) => name,
    TkUpper(name) => name,
    TkStr(name) => name,
    _ => "",
  }
  if (foreign == "") {
    return ExtPosixDeclsR(
      p: report(
        p: p0,
        code: "E0011",
        span: foreignToken.span,
        message: "expected C function-pointer type name",
      ),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    )
  }
  let p1 = skipNl(p: bump(p: p0))
  let asToken = peek(p: p1)
  if (!(match asToken.kind { TkKwAs => true, _ => false })) {
    return ExtPosixDeclsR(
      p: report(
        p: p1,
        code: "E0011",
        span: asToken.span,
        message: "expected `as` after C function-pointer type name",
      ),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    )
  }
  let p2 = skipNl(p: bump(p: p1))
  let linearToken = peek(p: p2)
  let linear = match linearToken.kind { TkEq => Linear, _ => Unrestricted }
  let p3 = if (linear == Linear) { produce skipNl(p: bump(p: p2)) } else { produce p2 }
  let localToken = peek(p: p3)
  return match localToken.kind {
    TkUpper(local) => {
      let p4 = skipNl(p: bump(p: p3))
      let open = peek(p: p4)
      produce match open.kind {
        TkLBrace => {
          let parsed = parseExternFunctionOperations(
            p: bump(p: p4),
            operations: [],
          )
          produce parseExternPosixDeclarations(
            p: parsed.p,
            types: types,
            functionTypes: list.append(
              item: ExternFunctionType(
                foreign: foreign,
                local: local,
                linear: linear,
                operations: parsed.operations,
                span: span,
              ),
              onto: functionTypes,
            ),
            constants: constants,
            callbacks: callbacks,
            functions: functions,
          )
        },
        _ => ExtPosixDeclsR(
          p: report(
            p: p4,
            code: "E0011",
            span: open.span,
            message: "expected `{` after external function-pointer type name",
          ),
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
      }
    },
    _ => ExtPosixDeclsR(
      p: report(
        p: p3,
        code: "E0011",
        span: localToken.span,
        message: "expected Uno function-pointer type name",
      ),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    ),
  }
}

function parseExternFunctionOperations(
  p: Parser,
  operations: List<ExternFunctionOperation>,
): ExtFunctionOpsR {
  let p0 = skipNl(p: p)
  let token = peek(p: p0)
  return match token.kind {
    TkRBrace => ExtFunctionOpsR(p: bump(p: p0), operations: operations),
    TkLower(word) => if (word == "symbol" || word == "call" || word == "end") {
      let parsed = parseExternFnAfterName(
        p: bump(p: p0),
        foreign: word,
        span: token.span,
        allowBorrow: Yes,
      )
      let operation = if (word == "symbol") {
        produce ExternFunctionSymbol(
          signature: parsed.fn,
          parameters: parsed.parameters,
        )
      } else if (word == "call") {
        produce ExternFunctionCall(
          signature: parsed.fn,
          parameters: parsed.parameters,
        )
      } else {
        produce ExternFunctionEnd(signature: parsed.fn)
      }
      let checked = if (word == "end" && match parsed.parameters { [] => false, _ => true }) {
        produce report(
          p: parsed.p,
          code: "E0011",
          span: token.span,
          message: "`end` function-pointer signatures cannot contain scoped `*` parameters",
        )
      } else {
        produce parsed.p
      }
      produce parseExternFunctionOperations(
        p: checked,
        operations: list.append(item: operation, onto: operations),
      )
    } else {
      produce ExtFunctionOpsR(
        p: report(
          p: p0,
          code: "E0011",
          span: token.span,
          message: "expected `symbol`, `call`, or `end` in external function-pointer declaration",
        ),
        operations: operations,
      )
    },
    _ => ExtFunctionOpsR(
      p: report(
        p: p0,
        code: "E0011",
        span: token.span,
        message: "expected `symbol`, `call`, or `end` in external function-pointer declaration",
      ),
      operations: operations,
    ),
  }
}

function parseExternPosixCallback(
  p: Parser,
  span: Span,
  threaded: Pred,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  constants: List<ExternConstant>,
  callbacks: List<ExternCallback>,
  functions: List<ExternCFunction>,
): ExtPosixDeclsR {
  let p0 = skipNl(p: p)
  let typeToken = peek(p: p0)
  let functionType = match typeToken.kind { TkUpper(name) => name, _ => "" }
  let afterType = if (functionType == "") {
    produce report(
      p: p0,
      code: "E0011",
      span: typeToken.span,
      message: "expected callback function-pointer type",
    )
  } else {
    produce bump(p: p0)
  }
  let p1 = skipNl(p: afterType)
  let asToken = peek(p: p1)
  let afterAs = match asToken.kind {
    TkKwAs => bump(p: p1),
    _ => report(
      p: p1,
      code: "E0011",
      span: asToken.span,
      message: "expected `as` after callback function-pointer type",
    ),
  }
  let p2 = skipNl(p: afterAs)
  let localToken = peek(p: p2)
  let local = match localToken.kind { TkLower(name) => name, _ => "" }
  let afterLocal = if (local == "") {
    produce report(
      p: p2,
      code: "E0011",
      span: localToken.span,
      message: "expected callback value name",
    )
  } else {
    produce bump(p: p2)
  }
  let p3 = skipNl(p: afterLocal)
  let implementsToken = peek(p: p3)
  let afterImplements = match implementsToken.kind {
    TkLower("implements") => bump(p: p3),
    _ => report(
      p: p3,
      code: "E0011",
      span: implementsToken.span,
      message: "expected `implements` after callback value name",
    ),
  }
  let p4 = skipNl(p: afterImplements)
  let implementationToken = peek(p: p4)
  let implementation = match implementationToken.kind { TkLower(name) => name, _ => "" }
  let afterImplementation = if (implementation == "") {
    produce report(
      p: p4,
      code: "E0011",
      span: implementationToken.span,
      message: "expected named Uno callback implementation",
    )
  } else {
    produce bump(p: p4)
  }
  return parseExternPosixDeclarations(
    p: afterImplementation,
    types: types,
    functionTypes: functionTypes,
    constants: constants,
    callbacks: list.append(
      item: ExternCallback(
        functionType: functionType,
        local: local,
        implementation: implementation,
        threaded: threaded,
        span: span,
      ),
      onto: callbacks,
    ),
    functions: functions,
  )
}

/// Caller-owned C storage is distinct from an opaque one-word host value. Its
/// block names every permitted construction, access, and lifetime operation.
function parseExternPosixStorage(
  p: Parser,
  span: Span,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  constants: List<ExternConstant>,
  callbacks: List<ExternCallback>,
  functions: List<ExternCFunction>,
): ExtPosixDeclsR {
  let p0 = skipNl(p: p)
  let foreignToken = peek(p: p0)
  let foreign = match foreignToken.kind {
    TkLower(name) => name,
    TkUpper(name) => name,
    TkStr(name) => name,
    _ => "",
  }
  if (foreign == "") {
    return ExtPosixDeclsR(
      p: report(p: p0, code: "E0011", span: foreignToken.span, message: "expected C storage type name"),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    )
  }
  let afterForeign = skipNl(p: bump(p: p0))
  let arrayToken = peek(p: afterForeign)
  let dynamic = match arrayToken.kind { TkLower("array") => true, _ => false }
  let p1 = if (dynamic) { produce skipNl(p: bump(p: afterForeign)) } else { produce afterForeign }
  let asToken = peek(p: p1)
  if (!(match asToken.kind { TkKwAs => true, _ => false })) {
    return ExtPosixDeclsR(
      p: report(p: p1, code: "E0011", span: asToken.span, message: "expected `as` after C storage type name"),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    )
  }
  let p2 = skipNl(p: bump(p: p1))
  let sigil = peek(p: p2)
  let p3 = match sigil.kind {
    TkEq => skipNl(p: bump(p: p2)),
    _ => report(
      p: p2,
      code: "E0011",
      span: sigil.span,
      message: "external storage must be linear; expected `=` before its Uno type name",
    ),
  }
  let localToken = peek(p: p3)
  return match localToken.kind {
    TkUpper(local) => {
      let p4 = skipNl(p: bump(p: p3))
      let open = peek(p: p4)
      produce match open.kind {
        TkLBrace => {
          let parsed = parseExternStorageOperations(
            p: bump(p: p4),
            operations: [],
            layout: None,
          )
          produce parseExternPosixDeclarations(
            p: parsed.p,
            types: list.append(
              item: ExternType(
                foreign: foreign,
                local: local,
                linear: Linear,
                exported: Internal,
                carrier: None,
                storage: Yes,
                view: No,
                mutableView: No,
                dynamic: dynamic ? Yes : No,
                layout: parsed.layout,
                operations: parsed.operations,
                span: span,
              ),
              onto: types,
            ),
            functionTypes: functionTypes,
            constants: constants,
            callbacks: callbacks,
            functions: functions,
          )
        },
        _ => ExtPosixDeclsR(
          p: report(
            p: p4,
            code: "E0011",
            span: open.span,
            message: "expected `{` after external storage type name",
          ),
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
      }
    },
    _ => ExtPosixDeclsR(
      p: report(p: p3, code: "E0011", span: localToken.span, message: "expected Uno storage type name after `=`"),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    ),
  }
}

function parseExternStorageOperations(
  p: Parser,
  operations: List<ExternStorageOperation>,
  layout: Option<List<ExternLayoutField>>,
): ExtStorageLayoutOpsR {
  let p0 = skipNl(p: p)
  let token = peek(p: p0)
  return match token.kind {
    TkRBrace => ExtStorageLayoutOpsR(
      p: bump(p: p0),
      operations: operations,
      layout: layout,
    ),
    TkLower("layout") => {
      let afterLayout = skipNl(p: bump(p: p0))
      let open = peek(p: afterLayout)
      produce match open.kind {
        TkLBrace => {
          let parsed = parseExternLayoutFields(
            p: bump(p: afterLayout),
            fields: [],
          )
          let checked = match layout {
            None => parsed.p,
            Some(_) => report(
              p: parsed.p,
              code: "E0011",
              span: token.span,
              message: "external storage may declare exactly one `layout`",
            ),
          }
          produce parseExternStorageOperations(
            p: checked,
            operations: operations,
            layout: match layout {
              None => Some(parsed.fields),
              Some(fields) => Some(fields),
            },
          )
        },
        _ => ExtStorageLayoutOpsR(
          p: report(
            p: afterLayout,
            code: "E0011",
            span: open.span,
            message: "expected `{` after external storage `layout`",
          ),
          operations: operations,
          layout: layout,
        ),
      }
    },
    TkLower(word) => if (word == "zeroed" || word == "end" || word == "address") {
      let parsed = parseExternFnAfterName(
        p: bump(p: p0),
        foreign: word,
        span: token.span,
        allowBorrow: Yes,
      )
      let operation = if (word == "zeroed") {
        produce ExternStorageZeroed(signature: parsed.fn)
      } else if (word == "end") {
        produce ExternStorageEnd(signature: parsed.fn)
      } else {
        produce ExternStorageAddress(
          signature: parsed.fn,
          parameters: parsed.parameters,
        )
      }
      let checked = if (word != "address" && match parsed.parameters { [] => false, _ => true }) {
        produce report(
          p: parsed.p,
          code: "E0011",
          span: token.span,
          message: "`zeroed` and `end` storage signatures cannot contain scoped `*` parameters",
        )
      } else {
        produce parsed.p
      }
      produce parseExternStorageOperations(
        p: checked,
        operations: list.append(item: operation, onto: operations),
        layout: layout,
      )
    } else if (word == "get" || word == "set" || word == "take") {
      let selectorParser = skipNl(p: bump(p: p0))
      let selectorToken = peek(p: selectorParser)
      let selector = match selectorToken.kind {
        TkLower(name) => if (name == "value") {
          produce ExternStorageValue
        } else if (name == "index") {
          produce ExternStorageIndex
        } else {
          produce ExternStorageField("")
        },
        TkStr(name) => ExternStorageField(name),
        TkInt(slot) => ExternStorageSlot(slot),
        _ => ExternStorageField(""),
      }
      let valid = match selectorToken.kind {
        TkLower("value") => true,
        TkLower("index") => true,
        TkStr(_) => true,
        TkInt(_) => true,
        _ => false,
      }
      let afterSimpleSelector = if (valid) {
        produce bump(p: selectorParser)
      } else {
        produce report(
          p: selectorParser,
          code: "E0011",
          span: selectorToken.span,
          message: "expected `value`, `index`, a C member string, or a fixed nonnegative slot after storage access operation",
        )
      }
      let afterSimple = skipNl(p: afterSimpleSelector)
      let atToken = peek(p: afterSimple)
      let indexedField = match selectorToken.kind {
        TkStr(_) => match atToken.kind { TkLower("at") => true, _ => false },
        _ => false,
      }
      let afterAt = if (indexedField) {
        produce skipNl(p: bump(p: afterSimple))
      } else {
        produce afterSimple
      }
      let indexToken = peek(p: afterAt)
      let afterSelector = if (indexedField) {
        produce match indexToken.kind {
          TkLower("index") => skipNl(p: bump(p: afterAt)),
          _ => report(
            p: afterAt,
            code: "E0011",
            span: indexToken.span,
            message: "expected `index` after `at` in external storage selector",
          ),
        }
      } else {
        produce afterAt
      }
      let selected = if (indexedField) {
        produce match selectorToken.kind {
          TkStr(name) => ExternStorageIndexedField(name),
          _ => selector,
        }
      } else {
        produce selector
      }
      let parsed = parseExternFnAfterName(
        p: afterSelector,
        foreign: word,
        span: token.span,
        allowBorrow: Yes,
      )
      let operation = if (word == "get") {
        produce ExternStorageGet(
          selector: selected,
          signature: parsed.fn,
          parameters: parsed.parameters,
        )
      } else if (word == "set") {
        produce ExternStorageSet(
          selector: selected,
          signature: parsed.fn,
          parameters: parsed.parameters,
        )
      } else {
        produce ExternStorageTake(
          selector: selected,
          signature: parsed.fn,
          parameters: parsed.parameters,
        )
      }
      produce parseExternStorageOperations(
        p: parsed.p,
        operations: list.append(item: operation, onto: operations),
        layout: layout,
      )
    } else {
      produce ExtStorageLayoutOpsR(
        p: report(
          p: p0,
          code: "E0011",
          span: token.span,
          message: "expected `zeroed`, `get`, `set`, `take`, `address`, or `end` in external storage declaration",
        ),
        operations: operations,
        layout: layout,
      )
    },
    _ => ExtStorageLayoutOpsR(
      p: report(
        p: p0,
        code: "E0011",
        span: token.span,
        message: "expected `zeroed`, `get`, `set`, `take`, `address`, or `end` in external storage declaration",
      ),
      operations: operations,
      layout: layout,
    ),
  }
}

function parseExternLayoutFields(
  p: Parser,
  fields: List<ExternLayoutField>,
): ExtLayoutFieldsR {
  let p0 = skipNl(p: p)
  let nameToken = peek(p: p0)
  return match nameToken.kind {
    TkRBrace => match fields {
      [] => ExtLayoutFieldsR(
        p: report(
          p: bump(p: p0),
          code: "E0011",
          span: nameToken.span,
          message: "external storage layout must declare at least one field",
        ),
        fields: fields,
      ),
      _ => ExtLayoutFieldsR(p: bump(p: p0), fields: fields),
    },
    TkStr(name) => {
      let colonParser = skipNl(p: bump(p: p0))
      let colonToken = peek(p: colonParser)
      let typeParser = match colonToken.kind {
        TkColon => skipNl(p: bump(p: colonParser)),
        _ => report(
          p: colonParser,
          code: "E0011",
          span: colonToken.span,
          message: "expected `:` after external layout field name",
        ),
      }
      let parsedType = parseTypeExpr(p: typeParser)
      let afterType = skipNl(p: parsedType.p)
      let separator = peek(p: afterType)
      let next = match separator.kind {
        TkComma => bump(p: afterType),
        TkRBrace => afterType,
        _ => report(
          p: afterType,
          code: "E0011",
          span: separator.span,
          message: "expected `,` or `}` after external layout field type",
        ),
      }
      produce parseExternLayoutFields(
        p: next,
        fields: list.append(
          item: ExternLayoutField(
            foreign: name,
            ty: parsedType.ty,
            span: nameToken.span,
          ),
          onto: fields,
        ),
      )
    },
    _ => ExtLayoutFieldsR(
      p: report(
        p: p0,
        code: "E0011",
        span: nameToken.span,
        message: "expected quoted C member name in external storage layout",
      ),
      fields: fields,
    ),
  }
}

/// A foreign view is already-owned host memory. It permits sequential indexed
/// observation only and deliberately has no construction or lifetime surface.
function parseExternPosixView(
  p: Parser,
  span: Span,
  mutableView: Pred,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  constants: List<ExternConstant>,
  callbacks: List<ExternCallback>,
  functions: List<ExternCFunction>,
): ExtPosixDeclsR {
  let p0 = skipNl(p: p)
  let foreignToken = peek(p: p0)
  let foreign = match foreignToken.kind {
    TkLower(name) => name,
    TkUpper(name) => name,
    TkStr(name) => name,
    _ => "",
  }
  if (foreign == "") {
    return ExtPosixDeclsR(
      p: report(p: p0, code: "E0011", span: foreignToken.span, message: "expected C view pointer type name"),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    )
  }
  let p1 = skipNl(p: bump(p: p0))
  let asToken = peek(p: p1)
  if (!(match asToken.kind { TkKwAs => true, _ => false })) {
    return ExtPosixDeclsR(
      p: report(p: p1, code: "E0011", span: asToken.span, message: "expected `as` after C view pointer type name"),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    )
  }
  let p2 = skipNl(p: bump(p: p1))
  let localToken = peek(p: p2)
  return match localToken.kind {
    TkUpper(local) => {
      let p3 = skipNl(p: bump(p: p2))
      let open = peek(p: p3)
      produce match open.kind {
        TkLBrace => {
          let parsed = parseExternViewOperations(p: bump(p: p3), operations: [])
          produce parseExternPosixDeclarations(
            p: parsed.p,
            types: list.append(
              item: ExternType(
                foreign: foreign,
                local: local,
                linear: Unrestricted,
                exported: Internal,
                carrier: None,
                storage: No,
                view: Yes,
                mutableView: mutableView,
                dynamic: Yes,
                layout: None,
                operations: parsed.operations,
                span: span,
              ),
              onto: types,
            ),
            functionTypes: functionTypes,
            constants: constants,
            callbacks: callbacks,
            functions: functions,
          )
        },
        _ => ExtPosixDeclsR(
          p: report(p: p3, code: "E0011", span: open.span, message: "expected `{` after external view type name"),
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
      }
    },
    _ => ExtPosixDeclsR(
      p: report(p: p2, code: "E0011", span: localToken.span, message: "expected non-linear Uno view type name after `as`"),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    ),
  }
}

function parseExternViewOperations(
  p: Parser,
  operations: List<ExternStorageOperation>,
): ExtStorageOpsR {
  let p0 = skipNl(p: p)
  let token = peek(p: p0)
  return match token.kind {
    TkRBrace => ExtStorageOpsR(p: bump(p: p0), operations: operations),
    TkLower(word) => if (word == "offset" || word == "interpret") {
      let parsed = parseExternFnAfterName(
        p: bump(p: p0),
        foreign: word,
        span: token.span,
        allowBorrow: No,
      )
      produce parseExternViewOperations(
        p: parsed.p,
        operations: list.append(
          item: if (word == "offset") {
            produce ExternViewOffset(signature: parsed.fn)
          } else {
            produce ExternViewInterpret(signature: parsed.fn)
          },
          onto: operations,
        ),
      )
    } else if (word == "get" || word == "set") {
      let selectorParser = skipNl(p: bump(p: p0))
      let selectorToken = peek(p: selectorParser)
      let selector = match selectorToken.kind {
        TkLower("value") => ExternStorageValue,
        TkLower("index") => ExternStorageIndex,
        TkStr(name) => ExternStorageField(name),
        _ => ExternStorageField(""),
      }
      let valid = match selectorToken.kind {
        TkLower("value") | TkLower("index") | TkStr(_) => true,
        _ => false,
      }
      let afterSelector = if (valid) {
        produce bump(p: selectorParser)
      } else {
        produce report(
          p: selectorParser,
          code: "E0011",
          span: selectorToken.span,
          message: "expected `value`, `index`, or a C member string after external view access operation",
        )
      }
      let parsed = parseExternFnAfterName(
        p: afterSelector,
        foreign: word,
        span: token.span,
        allowBorrow: No,
      )
      produce parseExternViewOperations(
        p: parsed.p,
        operations: list.append(
          item: if (word == "get") {
            produce ExternStorageGet(
              selector: selector,
              signature: parsed.fn,
              parameters: [],
            )
          } else {
            produce ExternStorageSet(
              selector: selector,
              signature: parsed.fn,
              parameters: [],
            )
          },
          onto: operations,
        ),
      )
    } else {
      produce ExtStorageOpsR(
        p: report(
          p: p0,
          code: "E0011",
          span: token.span,
          message: "external views permit only explicit `get`, `set`, `offset`, and `interpret` operations",
        ),
        operations: operations,
      )
    },
    _ => ExtStorageOpsR(
      p: report(
        p: p0,
        code: "E0011",
        span: token.span,
        message: "external views permit only explicit `get`, `set`, `offset`, and `interpret` operations",
      ),
      operations: operations,
    ),
  }
}

function parseExternPosixConstant(
  p: Parser,
  span: Span,
  variable: Pred,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  constants: List<ExternConstant>,
  callbacks: List<ExternCallback>,
  functions: List<ExternCFunction>,
): ExtPosixDeclsR {
  let p0 = skipNl(p: p)
  let foreignToken = peek(p: p0)
  let foreign = match foreignToken.kind {
    TkLower(name) => name,
    TkUpper(name) => name,
    TkStr(name) => name,
    _ => "",
  }
  if (foreign == "") {
    return ExtPosixDeclsR(
      p: report(p: p0, code: "E0011", span: foreignToken.span, message: "expected C constant name"),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    )
  }
  let p1 = skipNl(p: bump(p: p0))
  let asToken = peek(p: p1)
  if (!(match asToken.kind { TkKwAs => true, _ => false })) {
    return ExtPosixDeclsR(
      p: report(p: p1, code: "E0011", span: asToken.span, message: "expected `as` after C constant name"),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    )
  }
  let p2 = skipNl(p: bump(p: p1))
  let localToken = peek(p: p2)
  return match localToken.kind {
    TkLower(local) => {
      let p3 = skipNl(p: bump(p: p2))
      let colon = peek(p: p3)
      produce match colon.kind {
        TkColon => {
          let parsedType = parseTypeExpr(p: bump(p: p3))
          produce parseExternPosixDeclarations(
            p: parsedType.p,
            types: types,
            functionTypes: functionTypes,
            constants: list.append(
              item: ExternConstant(
                foreign: foreign,
                local: local,
                ty: parsedType.ty,
                variable: variable,
                span: span,
              ),
              onto: constants,
            ),
            callbacks: callbacks,
            functions: functions,
          )
        },
        _ => ExtPosixDeclsR(
          p: report(p: p3, code: "E0011", span: colon.span, message: "expected `:` before C constant Uno type"),
          types: types,
          functionTypes: functionTypes,
          constants: constants,
          callbacks: callbacks,
          functions: functions,
        ),
      }
    },
    _ => ExtPosixDeclsR(
      p: report(p: p2, code: "E0011", span: localToken.span, message: "expected local constant name after `as`"),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    ),
  }
}

type ExtCWhereR = ExtCWhereR(
  p: Parser,
  parameters: List<ExternCParameter>,
  returnType: Option<String>,
  failure: ExternCFailure,
  output: Option<ExternCPodOutput>,
)

type ExtCPodFieldsR = ExtCPodFieldsR(
  p: Parser,
  fields: List<ExternCPodField>,
)

function parseExternPosixFunction(
  p: Parser,
  span: Span,
  callKind: ExternCCallKind,
  types: List<ExternType>,
  functionTypes: List<ExternFunctionType>,
  constants: List<ExternConstant>,
  callbacks: List<ExternCallback>,
  functions: List<ExternCFunction>,
): ExtPosixDeclsR {
  let p0 = skipNl(p: p)
  let token = peek(p: p0)
  let foreign = match token.kind {
    TkLower(name) => name,
    TkStr(name) => name,
    _ => "",
  }
  if (foreign == "") {
    return ExtPosixDeclsR(
      p: report(p: p0, code: "E0011", span: token.span, message: "expected C function name"),
      types: types,
      functionTypes: functionTypes,
      constants: constants,
      callbacks: callbacks,
      functions: functions,
    )
  }
  let parsed = parseExternFnAfterName(
    p: bump(p: p0),
    foreign: foreign,
    span: span,
    allowBorrow: Yes,
  )
  let p1 = skipNl(p: parsed.p)
  let next = peek(p: p1)
  let abi = match next.kind {
    TkLower(word) => if (word == "where") {
      let p2 = skipNl(p: bump(p: p1))
      let open = peek(p: p2)
      produce match open.kind {
        TkLBrace => parseExternCWhere(
          p: bump(p: p2),
          parameters: parsed.parameters,
          returnType: None,
          failure: ExternCNoFailure,
          output: None,
        ),
        _ => ExtCWhereR(
          p: report(
            p: p2,
            code: "E0011",
            span: open.span,
            message: "expected `{` after POSIX extern `where`",
          ),
          parameters: parsed.parameters,
          returnType: None,
          failure: ExternCNoFailure,
          output: None,
        ),
      }
    } else {
      produce ExtCWhereR(
        p: p1,
        parameters: parsed.parameters,
        returnType: None,
        failure: ExternCNoFailure,
        output: None,
      )
    },
    _ => ExtCWhereR(
      p: p1,
      parameters: parsed.parameters,
      returnType: None,
      failure: ExternCNoFailure,
      output: None,
    ),
  }
  return parseExternPosixDeclarations(
    p: abi.p,
    types: types,
    functionTypes: functionTypes,
    constants: constants,
    callbacks: callbacks,
    functions: list.append(
      item: ExternCFunction(
        signature: parsed.fn,
        callKind: callKind,
        parameters: abi.parameters,
        returnType: abi.returnType,
        failure: abi.failure,
        output: abi.output,
      ),
      onto: functions,
    ),
  )
}

function parseExternCWhere(
  p: Parser,
  parameters: List<ExternCParameter>,
  returnType: Option<String>,
  failure: ExternCFailure,
  output: Option<ExternCPodOutput>,
): ExtCWhereR {
  let p0 = skipNl(p: p)
  let token = peek(p: p0)
  return match token.kind {
    TkRBrace => ExtCWhereR(
      p: bump(p: p0),
      parameters: parameters,
      returnType: returnType,
      failure: failure,
      output: output,
    ),
    TkKwReturn => parseExternCReturnMapping(
      p: bump(p: p0),
      parameters: parameters,
      returnType: returnType,
      failure: failure,
      output: output,
    ),
    TkLower(name) => if (name == "failure") {
      produce parseExternCFailureMapping(
        p: bump(p: p0),
        parameters: parameters,
        returnType: returnType,
        failure: failure,
        output: output,
      )
    } else if (name == "output") {
      produce parseExternCPodOutput(
        p: bump(p: p0),
        span: token.span,
        parameters: parameters,
        returnType: returnType,
        failure: failure,
        output: output,
      )
    } else {
      produce parseExternCParameterMapping(
        p: bump(p: p0),
        name: name,
        span: token.span,
        parameters: parameters,
        returnType: returnType,
        failure: failure,
        output: output,
      )
    },
    _ => ExtCWhereR(
      p: report(
        p: bump(p: p0),
        code: "E0011",
        span: token.span,
        message: "expected parameter, `return`, `output`, or `failure` in POSIX extern `where` block",
      ),
      parameters: parameters,
      returnType: returnType,
      failure: failure,
      output: output,
    ),
  }
}

function parseExternCParameterMapping(
  p: Parser,
  name: String,
  span: Span,
  parameters: List<ExternCParameter>,
  returnType: Option<String>,
  failure: ExternCFailure,
  output: Option<ExternCPodOutput>,
): ExtCWhereR {
  let p0 = skipNl(p: p)
  let colon = peek(p: p0)
  if (!(match colon.kind { TkColon => true, _ => false })) {
    return ExtCWhereR(
      p: report(p: bump(p: p0), code: "E0011", span: colon.span, message: "expected `:` after extern parameter name"),
      parameters: parameters,
      returnType: returnType,
      failure: failure,
      output: output,
    )
  }
  let p1 = skipNl(p: bump(p: p0))
  let mode = peek(p: p1)
  return match mode.kind {
    TkLower(word) => {
      let passing = if (word == "borrowedCString") {
        produce ExternCBorrowedCString
      } else if (word == "borrowedBytes") {
        produce ExternCBorrowedBytes
      } else {
        produce ExternCScalar
      }
      let checked = if (word == "borrowedCString" || word == "borrowedBytes") {
        produce bump(p: p1)
      } else {
        produce report(
          p: bump(p: p1),
          code: "E0011",
          span: mode.span,
          message: "expected `borrowedCString` or `borrowedBytes`",
        )
      }
      produce parseExternCWhere(
        p: checked,
        parameters: list.append(
          item: ExternCParameter(name: name, passing: passing, span: span),
          onto: parameters,
        ),
        returnType: returnType,
        failure: failure,
        output: output,
      )
    },
    _ => ExtCWhereR(
      p: report(
        p: bump(p: p1),
        code: "E0011",
        span: mode.span,
        message: "expected extern parameter passing mode",
      ),
      parameters: parameters,
      returnType: returnType,
      failure: failure,
      output: output,
    ),
  }
}

function parseExternCPodOutput(
  p: Parser,
  span: Span,
  parameters: List<ExternCParameter>,
  returnType: Option<String>,
  failure: ExternCFailure,
  output: Option<ExternCPodOutput>,
): ExtCWhereR {
  let duplicateChecked = match output {
    None => skipNl(p: p),
    Some(_) => report(
      p: skipNl(p: p),
      code: "E0011",
      span: span,
      message: "duplicate `output` mapping in POSIX extern `where` block",
    ),
  }
  let colon = peek(p: duplicateChecked)
  let p1 = if (match colon.kind { TkColon => true, _ => false }) {
    produce skipNl(p: bump(p: duplicateChecked))
  } else {
    produce report(
      p: duplicateChecked,
      code: "E0011",
      span: colon.span,
      message: "expected `:` after `output`",
    )
  }
  let pod = peek(p: p1)
  let p2 = match pod.kind {
    TkLower(name) => if (name == "pod") {
      produce skipNl(p: bump(p: p1))
    } else {
      produce report(p: bump(p: p1), code: "E0011", span: pod.span, message: "expected `pod` output mapping")
    },
    _ => report(p: bump(p: p1), code: "E0011", span: pod.span, message: "expected `pod` output mapping"),
  }
  let open = peek(p: p2)
  let p3 = if (match open.kind { TkLParen => true, _ => false }) {
    produce skipNl(p: bump(p: p2))
  } else {
    produce report(p: p2, code: "E0011", span: open.span, message: "expected `(` after `pod`")
  }
  let cTypeToken = peek(p: p3)
  let cType = match cTypeToken.kind { TkStr(value) => value, _ => "" }
  let p4 = match cTypeToken.kind {
    TkStr(_) => skipNl(p: bump(p: p3)),
    _ => report(p: bump(p: p3), code: "E0011", span: cTypeToken.span, message: "expected quoted C POD type"),
  }
  let comma = peek(p: p4)
  let p5 = if (match comma.kind { TkComma => true, _ => false }) {
    produce skipNl(p: bump(p: p4))
  } else {
    produce report(p: p4, code: "E0011", span: comma.span, message: "expected `,` before `maximumBytes`")
  }
  let maximumName = peek(p: p5)
  let p6 = match maximumName.kind {
    TkLower(name) => if (name == "maximumBytes") {
      produce skipNl(p: bump(p: p5))
    } else {
      produce report(p: bump(p: p5), code: "E0011", span: maximumName.span, message: "expected `maximumBytes`")
    },
    _ => report(p: bump(p: p5), code: "E0011", span: maximumName.span, message: "expected `maximumBytes`"),
  }
  let maximumColon = peek(p: p6)
  let p7 = if (match maximumColon.kind { TkColon => true, _ => false }) {
    produce skipNl(p: bump(p: p6))
  } else {
    produce report(p: p6, code: "E0011", span: maximumColon.span, message: "expected `:` after `maximumBytes`")
  }
  let maximumToken = peek(p: p7)
  let maximumBytes = match maximumToken.kind { TkInt(value) => value, _ => 0 }
  let p8 = match maximumToken.kind {
    TkInt(_) => skipNl(p: bump(p: p7)),
    _ => report(p: bump(p: p7), code: "E0011", span: maximumToken.span, message: "expected integer POD byte bound"),
  }
  let close = peek(p: p8)
  let p9 = if (match close.kind { TkRParen => true, _ => false }) {
    produce skipNl(p: bump(p: p8))
  } else {
    produce report(p: p8, code: "E0011", span: close.span, message: "expected `)` after POD byte bound")
  }
  let fieldsOpen = peek(p: p9)
  let p10 = if (match fieldsOpen.kind { TkLBrace => true, _ => false }) {
    produce bump(p: p9)
  } else {
    produce report(p: p9, code: "E0011", span: fieldsOpen.span, message: "expected `{` before POD field mappings")
  }
  let parsedFields = parseExternCPodFields(p: p10, fields: [])
  return parseExternCWhere(
    p: parsedFields.p,
    parameters: parameters,
    returnType: returnType,
    failure: failure,
    output: Some(ExternCPodOutput(
      cType: cType,
      maximumBytes: maximumBytes,
      fields: parsedFields.fields,
      span: span,
    )),
  )
}

function parseExternCPodFields(
  p: Parser,
  fields: List<ExternCPodField>,
): ExtCPodFieldsR {
  let p0 = skipNl(p: p)
  let localToken = peek(p: p0)
  return match localToken.kind {
    TkRBrace => ExtCPodFieldsR(p: bump(p: p0), fields: fields),
    TkLower(local) => {
      let p1 = skipNl(p: bump(p: p0))
      let colon = peek(p: p1)
      let p2 = if (match colon.kind { TkColon => true, _ => false }) {
        produce skipNl(p: bump(p: p1))
      } else {
        produce report(p: p1, code: "E0011", span: colon.span, message: "expected `:` after POD result field")
      }
      let memberToken = peek(p: p2)
      let member = match memberToken.kind { TkStr(value) => value, _ => "" }
      let p3 = match memberToken.kind {
        TkStr(_) => skipNl(p: bump(p: p2)),
        _ => report(p: bump(p: p2), code: "E0011", span: memberToken.span, message: "expected quoted C member identifier"),
      }
      let possibleUsing = peek(p: p3)
      let hasMacro = match possibleUsing.kind {
        TkLower(name) => name == "using",
        _ => false,
      }
      let p4 = if (hasMacro) { produce skipNl(p: bump(p: p3)) } else { produce p3 }
      let macroToken = peek(p: p4)
      let macro = if (hasMacro) {
        produce match macroToken.kind { TkStr(value) => Some(value), _ => None }
      } else {
        produce None
      }
      let p5 = if (hasMacro) {
        produce match macroToken.kind {
          TkStr(_) => skipNl(p: bump(p: p4)),
          _ => report(p: bump(p: p4), code: "E0011", span: macroToken.span, message: "expected quoted unary C macro identifier"),
        }
      } else {
        produce p4
      }
      let separator = peek(p: p5)
      let next = if (match separator.kind { TkComma => true, _ => false }) {
        produce bump(p: p5)
      } else {
        produce p5
      }
      produce parseExternCPodFields(
        p: next,
        fields: list.append(
          item: ExternCPodField(
            local: local,
            foreign: member,
            macro: macro,
            span: localToken.span,
          ),
          onto: fields,
        ),
      )
    },
    _ => ExtCPodFieldsR(
      p: report(
        p: bump(p: p0),
        code: "E0011",
        span: localToken.span,
        message: "expected POD result field mapping or `}`",
      ),
      fields: fields,
    ),
  }
}

function parseExternCReturnMapping(
  p: Parser,
  parameters: List<ExternCParameter>,
  returnType: Option<String>,
  failure: ExternCFailure,
  output: Option<ExternCPodOutput>,
): ExtCWhereR {
  let initial = skipNl(p: p)
  let p0 = match returnType {
    None => initial,
    Some(_) => report(
      p: initial,
      code: "E0011",
      span: peek(p: initial).span,
      message: "duplicate `return` mapping in POSIX extern `where` block",
    ),
  }
  let colon = peek(p: p0)
  let p1 = if (match colon.kind { TkColon => true, _ => false }) {
    produce skipNl(p: bump(p: p0))
  } else {
    produce report(p: p0, code: "E0011", span: colon.span, message: "expected `:` after `return`")
  }
  let cType = peek(p: p1)
  return match cType.kind {
    TkStr(name) => parseExternCWhere(
      p: bump(p: p1),
      parameters: parameters,
      returnType: Some(name),
      failure: failure,
      output: output,
    ),
    _ => ExtCWhereR(
      p: report(p: bump(p: p1), code: "E0011", span: cType.span, message: "expected quoted C return type"),
      parameters: parameters,
      returnType: None,
      failure: failure,
      output: output,
    ),
  }
}

function parseExternCFailureMapping(
  p: Parser,
  parameters: List<ExternCParameter>,
  returnType: Option<String>,
  failure: ExternCFailure,
  output: Option<ExternCPodOutput>,
): ExtCWhereR {
  let initial = skipNl(p: p)
  let p0 = match failure {
    ExternCNoFailure => initial,
    _ => report(
      p: initial,
      code: "E0011",
      span: peek(p: initial).span,
      message: "duplicate `failure` mapping in POSIX extern `where` block",
    ),
  }
  let colon = peek(p: p0)
  let p1 = if (match colon.kind { TkColon => true, _ => false }) {
    produce skipNl(p: bump(p: p0))
  } else {
    produce report(p: p0, code: "E0011", span: colon.span, message: "expected `:` after `failure`")
  }
  let predicate = peek(p: p1)
  let parsedFailure = match predicate.kind {
    TkLower(name) => if (name == "negative") {
      produce ExternCNegativeErrno
    } else if (name == "minusOne") {
      produce ExternCMinusOneErrno
    } else if (name == "nonzero") {
      produce ExternCNonzeroErrno
    } else if (name == "null") {
      produce ExternCNullErrno
    } else {
      produce ExternCNoFailure
    },
    _ => ExternCNoFailure,
  }
  let validPredicate = match predicate.kind {
    TkLower(name) => name == "negative" || name == "minusOne"
      || name == "nonzero" || name == "null",
    _ => false,
  }
  let p2 = if (validPredicate) {
    produce skipNl(p: bump(p: p1))
  } else {
    produce report(
      p: bump(p: p1),
      code: "E0011",
      span: predicate.span,
      message: "expected `negative`, `minusOne`, `nonzero`, or `null` failure predicate",
    )
  }
  let open = peek(p: p2)
  let p3 = if (match open.kind { TkLParen => true, _ => false }) {
    produce skipNl(p: bump(p: p2))
  } else {
    produce report(p: p2, code: "E0011", span: open.span, message: "expected `(` before `errno`")
  }
  let source = peek(p: p3)
  let p4 = match source.kind {
    TkLower(name) => if (name == "errno") {
      produce skipNl(p: bump(p: p3))
    } else {
      produce report(p: bump(p: p3), code: "E0011", span: source.span, message: "expected `errno`")
    },
    _ => report(p: bump(p: p3), code: "E0011", span: source.span, message: "expected `errno`"),
  }
  let close = peek(p: p4)
  let p5 = if (match close.kind { TkRParen => true, _ => false }) {
    produce bump(p: p4)
  } else {
    produce report(p: bump(p: p4), code: "E0011", span: close.span, message: "expected `)` after `errno`")
  }
  return parseExternCWhere(
    p: p5,
    parameters: parameters,
    returnType: returnType,
    failure: parsedFailure,
    output: output,
  )
}

type ExtImplsR = ExtImplsR(p: Parser, implementations: List<ExternImpl>)

function parseExternImplementations(
  p: Parser,
  implementations: List<ExternImpl>,
): ExtImplsR {
  let p0 = skipNl(p: p)
  let token = peek(p: p0)
  return match token.kind {
    TkRBrace => ExtImplsR(p: bump(p: p0), implementations: implementations),
    TkLower(foreign) => parseExternImplementationName(
      p: bump(p: p0),
      foreign: foreign,
      span: token.span,
      implementations: implementations,
    ),
    TkStr(foreign) => parseExternImplementationName(
      p: bump(p: p0),
      foreign: foreign,
      span: token.span,
      implementations: implementations,
    ),
    _ => ExtImplsR(
      p: report(
        p: p0,
        code: "E0011",
        span: token.span,
        message: "expected host symbol name in extern implementation block",
      ),
      implementations: implementations,
    ),
  }
}

function parseExternImplementationName(
  p: Parser,
  foreign: String,
  span: Span,
  implementations: List<ExternImpl>,
): ExtImplsR {
  let p1 = skipNl(p: p)
  let next = peek(p: p1)
  let renamed = match next.kind {
    TkKwAs => {
      let p2 = skipNl(p: bump(p: p1))
      let local = peek(p: p2)
      produce match local.kind {
        TkLower(name) => RenameR(p: bump(p: p2), rename: Some(name)),
        _ => RenameR(
          p: report(
            p: p2,
            code: "E0011",
            span: local.span,
            message: "expected Uno fallback function name after `as`",
          ),
          rename: None,
        ),
      }
    },
    _ => RenameR(p: p1, rename: None),
  }
  let local = match renamed.rename { Some(name) => name, None => foreign }
  let implementation = ExternImpl(foreign: foreign, local: local, span: span)
  return parseExternImplementations(
    p: renamed.p,
    implementations: list.append(item: implementation, onto: implementations),
  )
}

type ExtFnsR = ExtFnsR(p: Parser, fns: List<ExternFn>)
type ExtFnR = ExtFnR(
  p: Parser,
  fn: ExternFn,
  parameters: List<ExternCParameter>,
)

function parseExternFns(p: Parser, fns: List<ExternFn>): ExtFnsR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkRBrace => ExtFnsR(p: bump(p: p0), fns: fns),
    TkKwFunction => {
      let p1 = bump(p: p0)
      let p2 = skipNl(p: p1)
      let t2 = peek(p: p2)
      produce match t2.kind {
        TkLower(foreign) => {
          let parsed = parseExternFnAfterName(
            p: bump(p: p2),
            foreign: foreign,
            span: t.span,
            allowBorrow: No,
          )
          produce parseExternFns(
            p: parsed.p,
            fns: list.append(item: parsed.fn, onto: fns),
          )
        },
        TkStr(foreign) => {
          let parsed = parseExternFnAfterName(
            p: bump(p: p2),
            foreign: foreign,
            span: t.span,
            allowBorrow: No,
          )
          produce parseExternFns(
            p: parsed.p,
            fns: list.append(item: parsed.fn, onto: fns),
          )
        },
        _ => ExtFnsR(
          p: report(p: p2, code: "E0011", span: t2.span, message: "expected extern function name"),
          fns: fns,
        ),
      }
    },
    _ => ExtFnsR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected `function` in extern block"),
      fns: fns,
    ),
  }
}

function parseExternFnAfterName(
  p: Parser,
  foreign: String,
  span: Span,
  allowBorrow: Pred,
): ExtFnR {
  let p4 = skipNl(p: p)
  // Optional type params: `function id<T>(x: T): T`
  let p4g = parseOptionalGenericParams(p: p4)
  let p4b = skipNl(p: p4g.p)
  let t3 = peek(p: p4b)
  let renameR = match t3.kind {
    TkKwAs => {
      let p5 = bump(p: p4b)
      let p6 = skipNl(p: p5)
      let t4 = peek(p: p6)
      produce match t4.kind {
        TkLower(rn) => RenameR(p: bump(p: p6), rename: Some(rn)),
        _ => RenameR(p: p6, rename: None),
      }
    },
    _ => RenameR(p: p4b, rename: None),
  }
  // Rust surface permits generics on either the foreign name or its local
  // rename: `function f as local<T>(...)`.
  let renameGenerics = parseOptionalGenericParams(p: skipNl(p: renameR.p))
  let generics = if (match list.length(of: renameGenerics.names) {
    Ok(value) => value > 0,
    Err(_) => false,
  }) {
    produce renameGenerics.names
  } else {
    produce p4g.names
  }
  let pr = parseExternParamList(
    p: skipNl(p: renameGenerics.p),
    allowBorrow: allowBorrow,
  )
  let p7 = skipNl(p: pr.p)
  let t5 = peek(p: p7)
  let retR = match t5.kind {
    TkColon => parseTypeExpr(p: bump(p: p7)),
    // Host: extern signatures must declare a return type.
    _ => TyR(
      p: report(
        p: p7,
        code: "E0011",
        span: t5.span,
        message: "extern signatures must declare a return type (expected `:`, found `}`)",
      ),
      ty: TEHole,
    ),
  }
  let extFn = ExternFn(
    foreign: foreign,
    rename: renameR.rename,
    generics: generics,
    params: pr.params,
    ret: retR.ty,
    span: span,
  )
  return ExtFnR(p: retR.p, fn: extFn, parameters: pr.parameters)
}

type ExtParamsR = ExtParamsR(
  p: Parser,
  params: List<Param>,
  parameters: List<ExternCParameter>,
)

function parseExternParamList(p: Parser, allowBorrow: Pred): ExtParamsR {
  let p0 = skipNl(p: p)
  return match peek(p: p0).kind {
    TkLParen => parseExternParams(
      p: bump(p: p0),
      allowBorrow: allowBorrow,
      params: [],
      parameters: [],
    ),
    _ => ExtParamsR(
      p: report(
        p: p0,
        code: "E0011",
        span: peek(p: p0).span,
        message: "expected `(` for parameters",
      ),
      params: [],
      parameters: [],
    ),
  }
}

function parseExternParams(
  p: Parser,
  allowBorrow: Pred,
  params: List<Param>,
  parameters: List<ExternCParameter>,
): ExtParamsR {
  let p0 = skipNl(p: p)
  let token = peek(p: p0)
  return match token.kind {
    TkRParen => ExtParamsR(p: bump(p: p0), params: params, parameters: parameters),
    TkLower(name) => parseExternNamedParam(
      p: bump(p: p0),
      name: name,
      span: token.span,
      allowBorrow: allowBorrow,
      params: params,
      parameters: parameters,
    ),
    // Function-pointer call operations use the honest `function:` label even
    // though `function` is otherwise a declaration keyword.
    TkKwFunction => parseExternNamedParam(
      p: bump(p: p0),
      name: "function",
      span: token.span,
      allowBorrow: allowBorrow,
      params: params,
      parameters: parameters,
    ),
    _ => ExtParamsR(
      p: report(
        p: p0,
        code: "E0011",
        span: token.span,
        message: "expected parameter",
      ),
      params: params,
      parameters: parameters,
    ),
  }
}

function parseExternNamedParam(
  p: Parser,
  name: String,
  span: Span,
  allowBorrow: Pred,
  params: List<Param>,
  parameters: List<ExternCParameter>,
): ExtParamsR {
  if (name == "_") {
    return ExtParamsR(
      p: report(p: p, code: "E0011", span: span, message: "extern parameters require a named binding; `_` is a use-site wildcard"),
      params: params,
      parameters: parameters,
    )
  }
  let p1 = skipNl(p: p)
  let colon = peek(p: p1)
  let p2 = match colon.kind {
    TkColon => skipNl(p: bump(p: p1)),
    _ => report(
      p: p1,
      code: "E0011",
      span: colon.span,
      message: "declared-function parameters require a type annotation: `name: Type`",
    ),
  }
  let marker = peek(p: p2)
  let borrowed = match marker.kind { TkStar => true, _ => false }
  let p3 = if (borrowed) { produce skipNl(p: bump(p: p2)) } else { produce p2 }
  let typed = parseTypeExpr(p: p3)
  let checked = if (borrowed && allowBorrow == No) {
    produce report(
      p: typed.p,
      code: "E0011",
      span: marker.span,
      message: "`*` parameters are valid only in direct POSIX extern declarations",
    )
  } else {
    produce typed.p
  }
  let nextParams = list.append(
    item: Param(name: name, ty: typed.ty, span: span),
    onto: params,
  )
  let nextMappings = if (borrowed) {
    produce list.append(
      item: ExternCParameter(
        name: name,
        passing: ExternCBorrowedOpaque,
        span: marker.span,
      ),
      onto: parameters,
    )
  } else {
    produce parameters
  }
  let p4 = skipNl(p: checked)
  return match peek(p: p4).kind {
    TkComma => parseExternParams(
      p: bump(p: p4),
      allowBorrow: allowBorrow,
      params: nextParams,
      parameters: nextMappings,
    ),
    TkRParen => ExtParamsR(
      p: bump(p: p4),
      params: nextParams,
      parameters: nextMappings,
    ),
    _ => parseExternParams(
      p: p4,
      allowBorrow: allowBorrow,
      params: nextParams,
      parameters: nextMappings,
    ),
  }
}

type RenameR = RenameR(p: Parser, rename: Option<String>)

function parseTest(p: Parser, start: Span): DeclR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkStr(name) => {
      let body = parseBlockItems(p: skipNl(p: bump(p: p0)))
      produce DeclR(p: body.p, decl: DTest(name: name, body: body.items, span: start))
    },
    _ => DeclR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected test name string"),
      decl: DTest(name: "", body: [], span: start),
    ),
  }
}

// Proof syntax is contextual: ordinary Uno code may still use identifiers
// named law, proof, calc, by, definition, and congruence.
function parseLaw(p: Parser, exported: Visibility, start: Span): DeclR {
  let p0 = skipNl(p: p)
  let tName = peek(p: p0)
  return match tName.kind {
    TkLower(name) => {
      let params = parseParamList(p: skipNl(p: bump(p: p0)))
      let p1 = skipNl(p: params.p)
      let colon = peek(p: p1)
      let p2 = match colon.kind {
        TkColon => bump(p: p1),
        _ => report(p: p1, code: "E0011", span: colon.span, message: "expected `:` before law claim"),
      }
      let claimStart = skipNl(p: p2)
      let claim = parseExpr(p: claimStart, minBp: 0)
      produce DeclR(
        p: claim.p,
        decl: DLaw(
          name: name,
          params: params.params,
          claim: claim.expr,
          exported: exported,
          span: diag.span(
            start: start.start,
            end: consumedEnd(before: claimStart, after: claim.p, last: colon.span.end),
          ),
        ),
      )
    },
    _ => DeclR(
      p: report(p: p0, code: "E0011", span: tName.span, message: "expected law name"),
      decl: DLaw(
        name: "_",
        params: [],
        claim: EBool(value: LitFalse, span: start),
        exported: Internal,
        span: start,
      ),
    ),
  }
}

type ProofTargetR = ProofTargetR(p: Parser, target: ProofTarget)

function parseProofTarget(p: Parser): ProofTargetR {
  let p0 = skipNl(p: p)
  let first = peek(p: p0)
  return match first.kind {
    TkLower(name) => {
      let p1 = bump(p: p0)
      let dot = peek(p: p1)
      produce match dot.kind {
        TkDot => {
          let p2 = bump(p: p1)
          let law = peek(p: p2)
          produce match law.kind {
            TkLower(lawName) => ProofTargetR(
              p: bump(p: p2),
              target: ProofTarget(
                module: Some(name),
                name: lawName,
                span: diag.span(start: first.span.start, end: law.span.end),
              ),
            ),
            _ => ProofTargetR(
              p: report(p: p2, code: "E0011", span: law.span, message: "expected law name after `.`"),
              target: ProofTarget(module: Some(name), name: "_", span: first.span),
            ),
          }
        },
        _ => ProofTargetR(
          p: p1,
          target: ProofTarget(module: None, name: name, span: first.span),
        ),
      }
    },
    _ => ProofTargetR(
      p: report(p: p0, code: "E0011", span: first.span, message: "expected proof law name"),
      target: ProofTarget(module: None, name: "_", span: first.span),
    ),
  }
}

function parseProof(p: Parser, start: Span): DeclR {
  let target = parseProofTarget(p: p)
  let params = parseParamList(p: skipNl(p: target.p))
  let p0 = skipNl(p: params.p)
  let open = peek(p: p0)
  let p1 = match open.kind {
    TkLBrace => bump(p: p0),
    _ => report(p: p0, code: "E0011", span: open.span, message: "expected `{` for proof body"),
  }
  let body = parseProofStep(p: skipNl(p: p1))
  let p2 = skipNl(p: body.p)
  let close = peek(p: p2)
  let p3 = match close.kind {
    TkRBrace => bump(p: p2),
    _ => report(p: p2, code: "E0011", span: close.span, message: "expected `}` after proof step"),
  }
  return DeclR(
    p: p3,
    decl: DProof(
      target: target.target,
      params: params.params,
      body: body.step,
      span: diag.span(start: start.start, end: close.span.end),
    ),
  )
}

type ProofR = ProofR(p: Parser, step: ProofStep)

function parseProofStep(p: Parser): ProofR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkKwMatch => parseProofMatch(p: bump(p: p0), start: t.span),
    TkLower(name) => if (name == "calc") {
      let afterCalc = skipNl(p: bump(p: p0))
      produce if (match peek(p: afterCalc).kind { TkLBrace => true, _ => false }) {
        produce parseProofCalc(p: bump(p: p0), start: t.span)
      } else {
        produce parseProofReason(p: p0)
      }
    } else {
      produce parseProofReason(p: p0)
    },
    _ => parseProofReason(p: p0),
  }
}

function parseProofReason(p: Parser): ProofR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkLower(name) => if (name == "by") {
      produce parseProofBy(p: bump(p: p0), start: t.span)
    } else {
      produce parseProofUse(p: p0)
    },
    _ => ProofR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected proof evidence"),
      step: ProofDefinition(span: t.span),
    ),
  }
}

function parseProofBy(p: Parser, start: Span): ProofR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkLower(name) => if (name == "definition") {
      produce ProofR(
        p: bump(p: p0),
        step: ProofDefinition(span: diag.span(start: start.start, end: t.span.end)),
      )
    } else if (name == "congruence") {
      let expression = parseExpr(p: p0, minBp: 10)
      produce match expression.expr {
        ECall(callee: EVar(name: "congruence", span: _), args: [LabeledValue(label: Some("using"), value: using)], span: _) =>
          ProofR(
            p: expression.p,
            step: ProofCongruence(
              using: using,
              span: diag.span(
                start: start.start,
                end: consumedEnd(before: p0, after: expression.p, last: t.span.end),
              ),
            ),
          ),
        _ => ProofR(
          p: report(
            p: expression.p,
            code: "E0011",
            span: t.span,
            message: "expected `congruence(using: lawCall(...))`",
          ),
          step: ProofDefinition(span: start),
        ),
      }
    } else {
      produce parseProofUse(p: p0)
    },
    _ => ProofR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected proof reason after `by`"),
      step: ProofDefinition(span: start),
    ),
  }
}

function parseProofUse(p: Parser): ProofR {
  let start = peek(p: p).span
  let expression = parseExpr(p: p, minBp: 10)
  return match expression.expr {
    ECall(callee: _, args: _, span: _) => ProofR(
      p: expression.p,
      step: ProofUse(
        call: expression.expr,
        span: diag.span(
          start: start.start,
          end: consumedEnd(before: p, after: expression.p, last: start.end),
        ),
      ),
    ),
    _ => ProofR(
      p: report(
        p: expression.p,
        code: "E0011",
        span: start,
        message: "proof evidence must be a named law call",
      ),
      step: ProofDefinition(span: start),
    ),
  }
}

type ProofArmsR = ProofArmsR(p: Parser, arms: List<ProofArm>, end: Int)

function proofStepEnd(step: ProofStep): Int {
  return match step {
    ProofDefinition(span: span) => span.end,
    ProofUse(call: _, span: span) => span.end,
    ProofCongruence(using: _, span: span) => span.end,
    ProofMatch(scrut: _, arms: _, span: span) => span.end,
    ProofCalc(start: _, steps: _, span: span) => span.end,
  }
}

function parseProofMatch(p: Parser, start: Span): ProofR {
  let scrut = parseExpr(p: skipNl(p: p), minBp: 0)
  let p0 = skipNl(p: scrut.p)
  let open = peek(p: p0)
  let p1 = match open.kind {
    TkLBrace => bump(p: p0),
    _ => report(p: p0, code: "E0011", span: open.span, message: "expected `{` after proof match"),
  }
  let arms = parseProofArms(p: p1, arms: [])
  let checked = match arms.arms {
    [] => report(p: arms.p, code: "E0011", span: open.span, message: "proof match needs at least one arm"),
    _ => arms.p,
  }
  return ProofR(
    p: checked,
    step: ProofMatch(
      scrut: scrut.expr,
      arms: arms.arms,
      span: diag.span(start: start.start, end: arms.end),
    ),
  )
}

function parseProofArms(p: Parser, arms: List<ProofArm>): ProofArmsR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  let count = match list.length(of: arms) { Ok(n) => n, Err(_) => 4096 }
  if (recoveryLimitHit(n: count) == Yes) {
    return ProofArmsR(
      p: report(p: p0, code: "E0011", span: t.span, message: "proof match recovery limit exceeded"),
      arms: arms,
      end: t.span.end,
    )
  }
  return match t.kind {
    TkRBrace => ProofArmsR(p: bump(p: p0), arms: arms, end: t.span.end),
    TkEof => ProofArmsR(
      p: report(p: p0, code: "E0011", span: t.span, message: "unclosed proof match"),
      arms: arms,
      end: t.span.end,
    ),
    _ => {
      let pattern = parsePattern(p: p0)
      let p1 = skipNl(p: pattern.p)
      let arrow = peek(p: p1)
      let p2 = match arrow.kind {
        TkFatArrow => bump(p: p1),
        _ => report(p: p1, code: "E0011", span: arrow.span, message: "expected `=>` in proof arm"),
      }
      let body = parseProofStep(p: skipNl(p: p2))
      let p3 = skipNl(p: body.p)
      let separator = peek(p: p3)
      let p4 = match separator.kind {
        TkComma => bump(p: p3),
        TkRBrace => p3,
        _ => report(p: p3, code: "E0011", span: separator.span, message: "expected `,` or `}` after proof arm"),
      }
      let next = ensureProgress(before: p0, after: p4, why: "expected proof arm to consume tokens")
      produce parseProofArms(
        p: next,
        arms: list.append(
          item: ProofArm(
            pattern: pattern.pat,
            body: body.step,
            span: diag.span(start: t.span.start, end: proofStepEnd(step: body.step)),
          ),
          onto: arms,
        ),
      )
    },
  }
}

type ProofCalcR = ProofCalcR(p: Parser, steps: List<ProofCalcStep>, end: Int)

type ProofExprStop = ProofAtEquals | ProofAtReason

type ProofTokenSplit = ProofTokenSplit(
  tokens: List<Token>,
  tail: List<Token>,
  boundary: Span,
)

function isProofReasonBoundary(rest: List<Token>, previous: Option<TokenKind>): Pred {
  let canEnd = match previous {
    Some(kind) => match kind {
      TkLower(_) => Yes,
      TkUpper(_) => Yes,
      TkInt(_) => Yes,
      TkFloat(_) => Yes,
      TkStr(_) => Yes,
      TkTemplateTail(_) => Yes,
      TkTemplateComplete(_) => Yes,
      TkKwTrue => Yes,
      TkKwFalse => Yes,
      TkKwVoid => Yes,
      TkRParen => Yes,
      TkRBracket => Yes,
      TkRBrace => Yes,
      TkQuestion => Yes,
      _ => No,
    },
    None => No,
  }
  return if (canEnd == No) {
    produce No
  } else {
    produce match rest {
      [head, ...tail] => match head.kind {
        TkNewline => isProofReasonBoundary(rest: tail, previous: previous),
        TkLower(name) => if (name == "definition") {
          produce Yes
        } else {
          produce match tail {
            [next, ...afterNext] => match next.kind {
              TkLParen => Yes,
              TkDot => match afterNext {
                [lawName, ...afterLawName] => match lawName.kind {
                  TkLower(_) => match afterLawName {
                    [open, ..._] => match open.kind { TkLParen => Yes, _ => No },
                    [] => No,
                  },
                  _ => No,
                },
                [] => No,
              },
              _ => No,
            },
            [] => No,
          }
        },
        _ => No,
      },
      [] => No,
    }
  }
}

/// A calc expression uses the ordinary expression parser on a bounded token
/// stream. Only top-level `==` and `by` are proof separators; nested Uno
/// expressions retain their ordinary grammar and operator precedence.
function splitProofExpr(
  rest: List<Token>,
  reversed: List<Token>,
  depth: Int,
  stop: ProofExprStop,
  previous: Option<TokenKind>,
): ProofTokenSplit {
  return match rest {
    [] => ProofTokenSplit(
      tokens: list.reverse(of: reversed),
      tail: [],
      boundary: diag.span(start: 0, end: 0),
    ),
    [t, ...tail] => {
      let isBoundary = if (depth == 0) {
        produce match t.kind {
          TkEof => Yes,
          TkRBrace => Yes,
          TkEqEq => match stop { ProofAtEquals => Yes, ProofAtReason => No },
          TkLower(name) => if (name == "by") {
            produce match stop {
              ProofAtEquals => No,
              ProofAtReason => isProofReasonBoundary(rest: tail, previous: previous),
            }
          } else {
            produce No
          },
          _ => No,
        }
      } else {
        produce No
      }
      if (isBoundary == Yes) {
        produce ProofTokenSplit(
          tokens: list.reverse(of: reversed),
          tail: rest,
          boundary: t.span,
        )
      } else {
        let nextDepth = match t.kind {
          TkLParen => match depth + 1 { Ok(n) => n, Err(_) => depth },
          TkLBracket => match depth + 1 { Ok(n) => n, Err(_) => depth },
          TkLBrace => match depth + 1 { Ok(n) => n, Err(_) => depth },
          TkRParen => if (depth > 0) {
            produce match depth - 1 { Ok(n) => n, Err(_) => 0 }
          } else { produce 0 },
          TkRBracket => if (depth > 0) {
            produce match depth - 1 { Ok(n) => n, Err(_) => 0 }
          } else { produce 0 },
          TkRBrace => if (depth > 0) {
            produce match depth - 1 { Ok(n) => n, Err(_) => 0 }
          } else { produce 0 },
          _ => depth,
        }
        produce splitProofExpr(
          rest: tail,
          reversed: list.prepend(item: t, onto: reversed),
          depth: nextDepth,
          stop: stop,
          previous: match t.kind {
            TkNewline => previous,
            _ => Some(t.kind),
          },
        )
      }
    },
  }
}

function parseProofExpr(p: Parser, stop: ProofExprStop): ExprR {
  let split = splitProofExpr(
    rest: p.rest,
    reversed: [],
    depth: 0,
    stop: stop,
    previous: None,
  )
  let bounded = Parser(
    rest: list.append(item: Token(kind: TkEof, span: split.boundary), onto: split.tokens),
    diags: p.diags,
    depth: p.depth,
    diagnoseBareLambda: p.diagnoseBareLambda,
  )
  let parsed = parseExpr(p: bounded, minBp: 0)
  let tail = match peek(p: parsed.p).kind {
    TkEof => parsed.p,
    _ => report(
      p: parsed.p,
      code: "E0011",
      span: peek(p: parsed.p).span,
      message: "unexpected token in calc expression",
    ),
  }
  return ExprR(
    p: Parser(
      rest: split.tail,
      diags: tail.diags,
      depth: p.depth,
      diagnoseBareLambda: p.diagnoseBareLambda,
    ),
    expr: parsed.expr,
  )
}

function parseProofCalc(p: Parser, start: Span): ProofR {
  let p0 = skipNl(p: p)
  let open = peek(p: p0)
  let p1 = match open.kind {
    TkLBrace => bump(p: p0),
    _ => report(p: p0, code: "E0011", span: open.span, message: "expected `{` after `calc`"),
  }
  let first = parseProofExpr(p: skipNl(p: p1), stop: ProofAtEquals)
  let steps = parseProofCalcSteps(p: first.p, steps: [])
  let checked = match steps.steps {
    [] => report(p: steps.p, code: "E0011", span: open.span, message: "calc needs at least one checked equality step"),
    _ => steps.p,
  }
  return ProofR(
    p: checked,
    step: ProofCalc(
      start: first.expr,
      steps: steps.steps,
      span: diag.span(start: start.start, end: steps.end),
    ),
  )
}

function parseProofCalcSteps(p: Parser, steps: List<ProofCalcStep>): ProofCalcR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  let count = match list.length(of: steps) { Ok(n) => n, Err(_) => 4096 }
  if (recoveryLimitHit(n: count) == Yes) {
    return ProofCalcR(
      p: report(p: p0, code: "E0011", span: t.span, message: "calc recovery limit exceeded"),
      steps: steps,
      end: t.span.end,
    )
  }
  return match t.kind {
    TkRBrace => ProofCalcR(p: bump(p: p0), steps: steps, end: t.span.end),
    TkEof => ProofCalcR(
      p: report(p: p0, code: "E0011", span: t.span, message: "unclosed calc"),
      steps: steps,
      end: t.span.end,
    ),
    TkEqEq => {
      let value = parseProofExpr(p: skipNl(p: bump(p: p0)), stop: ProofAtReason)
      let reason = parseProofReason(p: value.p)
      let next = ensureProgress(before: p0, after: reason.p, why: "expected checked calc step")
      produce parseProofCalcSteps(
        p: next,
        steps: list.append(
          item: ProofCalcStep(
            value: value.expr,
            reason: reason.step,
            span: diag.span(start: t.span.start, end: proofStepEnd(step: reason.step)),
          ),
          onto: steps,
        ),
      )
    },
    _ => ProofCalcR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected `==` or `}` in calc"),
      steps: steps,
      end: t.span.end,
    ),
  }
}

// ─── type expressions ─────────────────────────────────────────────────

type TyR = TyR(p: Parser, ty: TypeExpr)

/// Attach the surface `=` sigil to a named type (R-LINEAR). Non-named forms are
/// left unchanged so the checker can reject `=` on free types (E0418).
function typeExprWithLinear(ty: TypeExpr, linear: Linearity): TypeExpr {
  return match ty {
    TENamed(name: name, args: args, linear: _) => TENamed(
      name: name,
      args: args,
      linear: linear,
    ),
    _ => ty,
  }
}

function parseTypeExpr(p: Parser): TyR {
  let token = peek(p: p)
  let entered = withDepth(p: p, span: token.span)
  return match entered.ok {
    No => TyR(p: entered.p, ty: TEHole),
    Yes => {
      let parsed = parseTypeExprGo(p: entered.p)
      produce TyR(p: dropDepth(p: parsed.p), ty: parsed.ty)
    },
  }
}

function parseTypeExprGo(p: Parser): TyR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  // R-LINEAR: `=Name` / `=Name<…>` in type position.
  return match t.kind {
    TkEq => {
      let p1 = skipNl(p: bump(p: p0))
      let t1 = peek(p: p1)
      produce match t1.kind {
        TkUpper(_) => {
          let inner = parseTypeExprBare(p: p1)
          produce TyR(p: inner.p, ty: typeExprWithLinear(ty: inner.ty, linear: Linear))
        },
        _ => {
          let pBad = report(
            p: p1,
            code: "E0011",
            span: t1.span,
            message: "expected type name after `=`",
          )
          produce TyR(
            p: ensureProgress(before: p0, after: pBad, why: "expected type name after `=`"),
            ty: TEHole,
          )
        },
      }
    },
    _ => parseTypeExprBare(p: p0),
  }
}

function parseTypeExprBare(p: Parser): TyR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkUpper(name) => {
      let p1 = bump(p: p0)
      let p2 = skipNl(p: p1)
      let t2 = peek(p: p2)
      produce match t2.kind {
        TkLt => {
          let ar = parseTypeArgs(p: bump(p: p2), args: [])
          produce TyR(p: ar.p, ty: TENamed(name: name, args: ar.args, linear: Unrestricted))
        },
        // R-LINEAR / R-TERNARY-style split: `Result<=File, E>` is `<` then `=File`.
        TkLtEq => {
          let afterLe = bump(p: p2)
          let firstBare = parseTypeExpr(p: skipNl(p: afterLe))
          let first = typeExprWithLinear(ty: firstBare.ty, linear: Linear)
          let pAfter = skipNl(p: firstBare.p)
          let tAfter = peek(p: pAfter)
          produce match tAfter.kind {
            TkComma => {
              let ar = parseTypeArgs(
                p: bump(p: pAfter),
                args: [first],
              )
              produce TyR(
                p: ar.p,
                ty: TENamed(name: name, args: ar.args, linear: Unrestricted),
              )
            },
            TkGt => TyR(
              p: bump(p: pAfter),
              ty: TENamed(name: name, args: [first], linear: Unrestricted),
            ),
            _ => {
              let pN = ensureProgress(
                before: afterLe,
                after: pAfter,
                why: "expected `,` or `>` in type args after `<=`",
              )
              produce TyR(
                p: pN,
                ty: TENamed(name: name, args: [first], linear: Unrestricted),
              )
            },
          }
        },
        _ => TyR(p: p2, ty: TENamed(name: name, args: [], linear: Unrestricted)),
      }
    },
    TkLower(name) => {
      let p1 = bump(p: p0)
      let p2 = skipNl(p: p1)
      let t2 = peek(p: p2)
      // Host E0026: module-qualified types `http.HttpError` are banned.
      produce match t2.kind {
        TkDot => {
          let p3 = skipNl(p: bump(p: p2))
          let t3 = peek(p: p3)
          produce match t3.kind {
            TkUpper(uname) => TyR(
              p: report(
                p: bump(p: p3),
                code: "E0026",
                span: t.span,
                message: "module-qualified type `" + name + "." + uname + "` is not allowed",
              ),
              ty: TENamed(name: uname, args: [], linear: Unrestricted),
            ),
            _ => TyR(p: p1, ty: TENamed(name: name, args: [], linear: Unrestricted)),
          }
        },
        _ => TyR(p: p1, ty: TENamed(name: name, args: [], linear: Unrestricted)),
      }
    },
    TkKwVoid => TyR(p: bump(p: p0), ty: TEVoid),
    TkLParen => parseParenType(p: bump(p: p0)),
    // Retain anonymous record fields. E0632 is a checker rule, not a parser
    // recovery path; erasing this syntax made invalid states indistinguishable
    // from explicit type holes and prevented lossless formatting.
    TkLBrace => parseRecordType(p: bump(p: p0), fields: []),
    _ => {
      let p1 = report(p: p0, code: "E0011", span: t.span, message: "expected type expression")
      produce TyR(
        p: ensureProgress(before: p0, after: p1, why: "expected type expression"),
        ty: TEHole,
      )
    },
  }
}

function parseRecordType(
  p: Parser,
  fields: List<NamedValue<TypeExpr>>,
): TyR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkRBrace => TyR(p: bump(p: p0), ty: TERecord(fields: fields)),
    TkLower(name) => {
      let p1 = skipNl(p: bump(p: p0))
      let colon = peek(p: p1)
      let p2 = match colon.kind {
        TkColon => skipNl(p: bump(p: p1)),
        _ => report(
          p: p1,
          code: "E0011",
          span: colon.span,
          message: "expected `:` after record-type field `" + name + "`",
        ),
      }
      let field = parseTypeExpr(p: p2)
      let p3 = skipNl(p: field.p)
      let separator = peek(p: p3)
      let nextFields = list.append(item: NamedValue(name: name, value: field.ty), onto: fields)
      produce match separator.kind {
        TkComma => parseRecordType(
          p: bump(p: p3),
          fields: nextFields,
        ),
        TkRBrace => TyR(
          p: bump(p: p3),
          ty: TERecord(fields: nextFields),
        ),
        _ => TyR(
          p: report(
            p: p3,
            code: "E0011",
            span: separator.span,
            message: "expected `,` or `}` after record-type field",
          ),
          ty: TERecord(fields: nextFields),
        ),
      }
    },
    _ => TyR(
      p: ensureProgress(
        before: p0,
        after: report(
          p: p0,
          code: "E0011",
          span: t.span,
          message: "expected a lowercase record-type field or `}`",
        ),
        why: "record type field",
      ),
      ty: TERecord(fields: fields),
    ),
  }
}

/// `(label: T, …) => R` function type (labels are the call protocol of values
/// of this type, R-CALL-LABELS), the unlabeled spelling `(T, U) => R`, or the
/// rejected parenthesized type `(T)`.
function parseParenType(p: Parser): TyR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkRParen => {
      // () => R
      let p1 = bump(p: p0)
      let p2 = skipNl(p: p1)
      let t2 = peek(p: p2)
      produce match t2.kind {
        TkFatArrow => {
          let ret = parseTypeExpr(p: skipNl(p: bump(p: p2)))
          produce TyR(p: ret.p, ty: TEFun(params: [], ret: ret.ty))
        },
        _ => TyR(
          p: report(p: p1, code: "E0011", span: t.span, message: "empty `()` is not a type; a zero-parameter function type requires `() => ReturnType`"),
          ty: TEHole,
        ),
      }
    },
    _ => {
      let entries = parseFunctionTypeParams(p: p0, params: [])
      let p1 = skipNl(p: entries.p)
      let t1 = peek(p: p1)
      let p2 = match t1.kind {
        TkRParen => bump(p: p1),
        _ => report(p: p1, code: "E0011", span: t1.span, message: "expected `,` or `)` in type"),
      }
      let p3 = skipNl(p: p2)
      let t2 = peek(p: p3)
      produce match t2.kind {
        TkFatArrow => {
          let ret = parseTypeExpr(p: skipNl(p: bump(p: p3)))
          produce TyR(p: ret.p, ty: TEFun(params: entries.params, ret: ret.ty))
        },
        _ => match entries.params {
          // Host E0014: no bare parenthesized type `(T)` — only `(…) => R`.
          [LabeledValue(label: None, value: only)] => TyR(
            p: report(
              p: p2,
              code: "E0014",
              span: t2.span,
              message: "no parenthesized type form exists (found token after `)`; expected `=>`)",
            ),
            ty: only,
          ),
          _ => TyR(
            p: report(p: p3, code: "E0011", span: t2.span, message: "expected `=>` in function type"),
            ty: TEFun(params: entries.params, ret: TEHole),
          ),
        },
      }
    },
  }
}

type FunctionTypeParamsR = FunctionTypeParamsR(p: Parser, params: List<LabeledValue<TypeExpr>>)

/// `label: Type` or `Type`, comma separated, up to (not including) `)`.
function parseFunctionTypeParams(p: Parser, params: List<LabeledValue<TypeExpr>>): FunctionTypeParamsR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  let label = match t.kind {
    TkLower(name) => match peek(p: skipNl(p: bump(p: p0))).kind {
      TkColon => Some(name),
      _ => None,
    },
    _ => None,
  }
  let typeStart = match label {
    None => p0,
    Some(_) => skipNl(p: bump(p: skipNl(p: bump(p: p0)))),
  }
  let tr = parseTypeExpr(p: typeStart)
  let next = list.append(item: LabeledValue(label: label, value: tr.ty), onto: params)
  let p1 = skipNl(p: tr.p)
  return match peek(p: p1).kind {
    TkComma => match peek(p: skipNl(p: bump(p: p1))).kind {
      TkRParen => FunctionTypeParamsR(p: skipNl(p: bump(p: p1)), params: next),
      _ => parseFunctionTypeParams(p: bump(p: p1), params: next),
    },
    _ => FunctionTypeParamsR(p: p1, params: next),
  }
}

type TyArgsR = TyArgsR(p: Parser, args: List<TypeExpr>)

function parseTypeArgs(p: Parser, args: List<TypeExpr>): TyArgsR {
  let argN = match list.length(of: args) {
    Ok(v) => v,
    Err(_) => 0,
  }
  if (recoveryLimitHit(n: argN) == Yes) {
    let tStop = peek(p: p)
    return TyArgsR(
      p: report(
        p: p,
        code: "E0011",
        span: tStop.span,
        message: "type-arg recovery limit exceeded",
      ),
      args: args,
    )
  } else {
    let p0 = skipNl(p: p)
    let t = peek(p: p0)
    return match t.kind {
      // Host: type-argument lists cannot be empty (`List<>`).
      TkGt => {
        if (argN == 0) {
          produce TyArgsR(
            p: report(
              p: bump(p: p0),
              code: "E0011",
              span: t.span,
              message: "type-argument lists cannot be empty",
            ),
            args: args,
          )
        } else {
          produce TyArgsR(p: bump(p: p0), args: args)
        }
      },
      TkRParen => TyArgsR(p: bump(p: p0), args: args),
      _ => {
        let tr = parseTypeExpr(p: p0)
        let p1 = skipNl(p: tr.p)
        let t1 = peek(p: p1)
        produce match t1.kind {
          TkComma => parseTypeArgs(
            p: bump(p: p1),
            args: list.append(item: tr.ty, onto: args),
          ),
          TkGt => TyArgsR(p: bump(p: p1), args: list.append(item: tr.ty, onto: args)),
          TkRParen => TyArgsR(p: bump(p: p1), args: list.append(item: tr.ty, onto: args)),
          _ => {
            let pN = ensureProgress(
              before: p0,
              after: p1,
              why: "expected `,` or `>` in type args",
            )
            produce TyArgsR(p: pN, args: list.append(item: tr.ty, onto: args))
          },
        }
      },
    }
  }
}

// ─── blocks ───────────────────────────────────────────────────────────

type ItemsR = ItemsR(p: Parser, items: List<Expr>)

function parseBlockItems(p: Parser): ItemsR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkLBrace => {
      // Host E0017: empty `{}` or record-shaped `{ x: … }` is not a block body.
      // Look ahead: if first non-nl is `}` → empty record-as-body; if `lower :`
      // → record literal where a block is required.
      let p1 = skipNl(p: bump(p: p0))
      let t1 = peek(p: p1)
      produce match t1.kind {
        TkRBrace => ItemsR(
          p: report(
            p: bump(p: p1),
            code: "E0017",
            span: t.span,
            message: "this brace opens a record literal, but a body must be a block",
          ),
          items: [],
        ),
        TkLower(_) => {
          let p2 = bump(p: p1)
          let p3 = skipNl(p: p2)
          let t3 = peek(p: p3)
          produce match t3.kind {
            TkColon => ItemsR(
              p: report(
                p: p0,
                code: "E0017",
                span: t.span,
                message: "this brace opens a record or dict literal, but an `if`/`else` branch must be a block",
              ),
              items: [],
            ),
            _ => parseBlockItemsInner(p: p1, items: []),
          }
        },
        _ => parseBlockItemsInner(p: p1, items: []),
      }
    },
    _ => {
      // single expression body
      let er = parseExpr(p: p0, minBp: 0)
      produce ItemsR(p: er.p, items: [er.expr])
    },
  }
}

function blockEndsWithLet(items: List<Expr>): Pred {
  return match items {
    [] => No,
    [only] => match only {
      ELet(name: _, linear: _, ty: _, value: _, span: _) => Yes,
      ELetPattern(pat: _, value: _, span: _) => Yes,
      _ => No,
    },
    [_, ...rest] => blockEndsWithLet(items: rest),
  }
}

type RecPatR = RecPatR(p: Parser, names: List<String>)

/// Parse `{ a, b }` / `{ a, b, }` field list after `{` has been consumed.
function parseRecordPatternFields(p: Parser, names: List<String>): RecPatR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkRBrace => RecPatR(p: bump(p: p0), names: names),
    TkLower(name) => {
      let p1 = bump(p: p0)
      let p2 = skipNl(p: p1)
      let t2 = peek(p: p2)
      let acc = list.append(item: name, onto: names)
      produce match t2.kind {
        TkComma => parseRecordPatternFields(p: bump(p: p2), names: acc),
        TkRBrace => RecPatR(p: bump(p: p2), names: acc),
        _ => RecPatR(
          p: report(p: p2, code: "E0011", span: t2.span, message: "expected `,` or `}` in record pattern"),
          names: acc,
        ),
      }
    },
    _ => RecPatR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected field name or `}` in record pattern"),
      names: names,
    ),
  }
}

function desugarRecordPattern(
  names: List<String>,
  tmp: String,
  span: Span,
  items: List<Expr>,
): List<Expr> {
  return match names {
    [] => items,
    [name, ...rest] => {
      let field = EField(base: EVar(name: tmp, span: span), name: name, span: span)
      let bind = ELet(name: name, linear: Unrestricted, ty: None, value: field, span: span)
      produce desugarRecordPattern(
        names: rest,
        tmp: tmp,
        span: span,
        items: list.append(item: bind, onto: items),
      )
    },
  }
}

function parseBlockItemsInner(p: Parser, items: List<Expr>): ItemsR {
  let itemN = match list.length(of: items) {
    Ok(v) => v,
    Err(_) => 0,
  }
  if (recoveryLimitHit(n: itemN) == Yes) {
    let tStop = peek(p: p)
    return ItemsR(
      p: report(
        p: p,
        code: "E0011",
        span: tStop.span,
        message: "block recovery limit exceeded (parse aborted to prevent hang)",
      ),
      items: items,
    )
  } else {
    return parseBlockItemsInnerGo(p: p, items: items)
  }
}

function parseBlockItemsInnerGo(p: Parser, items: List<Expr>): ItemsR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkRBrace => {
      // Host E0018: a block must end with an expression (not a bare `let`).
      let lastIsLet = blockEndsWithLet(items: items)
      if (lastIsLet == Yes) {
        produce ItemsR(
          p: report(
            p: bump(p: p0),
            code: "E0018",
            span: t.span,
            message: "a block must end with an expression",
          ),
          items: items,
        )
      } else {
        produce ItemsR(p: bump(p: p0), items: items)
      }
    },
    // Host: stray `else` (e.g. else_own_line after bare if) is E0011, not a primary.
    TkKwElse => ItemsR(
      p: report(
        p: p0,
        code: "E0011",
        span: t.span,
        message: "expected an expression, found `else`",
      ),
      items: items,
    ),
    TkEof => ItemsR(
      p: report(p: p0, code: "E0011", span: t.span, message: "unclosed block"),
      items: items,
    ),
    TkKwLet => {
      let p1 = bump(p: p0)
      let p2 = skipNl(p: p1)
      let t2 = peek(p: p2)
      produce match t2.kind {
        // R-LINEAR: `let =x = …` binder sigil.
        TkEq => {
          let pLin = skipNl(p: bump(p: p2))
          let tLin = peek(p: pLin)
          produce match tLin.kind {
            TkLower(name) => {
              let parsed = parseBlockLetNamed(
                p: bump(p: pLin),
                name: name,
                linear: Linear,
                letSpan: t.span,
              )
              produce parseBlockItemsInner(
                p: parsed.p,
                items: list.append(item: parsed.expr, onto: items),
              )
            },
            _ => {
              let pBad = report(
                p: pLin,
                code: "E0011",
                span: tLin.span,
                message: "expected let binder name after `=`",
              )
              produce parseBlockItemsInner(p: pBad, items: items)
            },
          }
        },
        TkLower(name) => {
          let parsed = parseBlockLetNamed(
            p: bump(p: p2),
            name: name,
            linear: Unrestricted,
            letSpan: t.span,
          )
          produce parseBlockItemsInner(
            p: parsed.p,
            items: list.append(item: parsed.expr, onto: items),
          )
        },
        // Record pattern `let { a, b } = e` or empty `let {} = e` (R-M2-50).
        // Desugar field binds to successive lets of field access so R-RELEVANT
        // and later uses of `a`/`b` work; empty `{}` is a bare expr (uses free
        // vars in `e`, unlike `let _ = e`).
        TkLBrace => {
          let fr = parseRecordPatternFields(p: bump(p: p2), names: [])
          let p5 = skipNl(p: fr.p)
          let t4 = peek(p: p5)
          let p6 = match t4.kind {
            TkEq => bump(p: p5),
            _ => report(p: p5, code: "E0011", span: t4.span, message: "expected `=`"),
          }
          let er = parseExpr(p: skipNl(p: p6), minBp: 0)
          let p7 = ensureProgress(
            before: p6,
            after: er.p,
            why: "expected expression after `=`",
          )
          produce match fr.names {
            [] => parseBlockItemsInner(
              p: p7,
              items: list.append(item: er.expr, onto: items),
            ),
            _ => {
              // Bind a temp then project fields: let $r = e; let a = $r.a; …
              let tmp = "$rec"
              let bindTmp = ELet(name: tmp, linear: Unrestricted, ty: None, value: er.expr, span: t.span)
              let withFields = desugarRecordPattern(
                names: fr.names,
                tmp: tmp,
                span: t.span,
                items: list.append(item: bindTmp, onto: items),
              )
              produce parseBlockItemsInner(p: p7, items: withFields)
            },
          }
        },
        TkUpper(_) => {
          let pattern = parsePattern(p: p2)
          let p3 = skipNl(p: pattern.p)
          let equals = peek(p: p3)
          let p4 = match equals.kind {
            TkEq => bump(p: p3),
            _ => report(
              p: p3,
              code: "E0011",
              span: equals.span,
              message: "expected `=` after let pattern",
            ),
          }
          let value = parseExpr(p: skipNl(p: p4), minBp: 0)
          let after = ensureProgress(
            before: p4,
            after: value.p,
            why: "expected expression after pattern `=`",
          )
          produce parseBlockItemsInner(
            p: after,
            items: list.append(
              item: ELetPattern(pat: pattern.pat, value: value.expr, span: t.span),
              onto: items,
            ),
          )
        },
        _ => {
          let er = parseExpr(p: p0, minBp: 0)
          let pN = ensureProgress(
            before: p0,
            after: er.p,
            why: "expected statement or `}`",
          )
          produce parseBlockItemsInner(
            p: pN,
            items: list.append(item: er.expr, onto: items),
          )
        },
      }
    },
    _ => {
      // Progress invariant: recovery must consume at least one token, or a
      // single unexpected token (e.g. bare `|` where `|>` was meant) loops
      // forever appending items and OOMs the process (UI freeze).
      let er = parseExpr(p: p0, minBp: 0)
      let pN = ensureProgress(
        before: p0,
        after: er.p,
        why: "unexpected token in block (did you mean `|>` for pipe?)",
      )
      produce parseBlockItemsInner(p: pN, items: list.append(item: er.expr, onto: items))
    },
  }
}

// ─── expressions (Pratt) ──────────────────────────────────────────────

type ExprR = ExprR(p: Parser, expr: Expr)

function parseExpr(p: Parser, minBp: Int): ExprR {
  let token = peek(p: p)
  let entered = withDepth(p: p, span: token.span)
  return match entered.ok {
    No => ExprR(p: entered.p, expr: EInt(value: 0, span: token.span)),
    Yes => {
      let parsed = parseExprGo(p: entered.p, minBp: minBp)
      produce ExprR(p: dropDepth(p: parsed.p), expr: parsed.expr)
    },
  }
}

function parseExprGo(p: Parser, minBp: Int): ExprR {
  let p0 = skipNl(p: p)
  let pref = parsePrefix(p: p0)
  return parseInfix(p: pref.p, lhs: pref.expr, minBp: minBp)
}

function parsePrefix(p: Parser): ExprR {
  let t = peek(p: p)
  return match t.kind {
    TkStar => {
      let er = parseExpr(p: skipNl(p: bump(p: p)), minBp: operators.postfixBinding)
      let afterOwner = skipNl(p: er.p)
      let marker = peek(p: afterOwner)
      produce match marker.kind {
        TkLower("atBytes") => {
          let offset = parseExpr(p: skipNl(p: bump(p: afterOwner)), minBp: 0)
          produce ExprR(
            p: offset.p,
            expr: EExternBorrowAtBytes(
              storage: er.expr,
              offset: offset.expr,
              span: t.span,
            ),
          )
        },
        _ => ExprR(p: er.p, expr: EUnary(op: UBorrow, operand: er.expr, span: t.span)),
      }
    },
    TkBang => {
      let er = parseExpr(p: skipNl(p: bump(p: p)), minBp: operators.postfixBinding)
      produce ExprR(p: er.p, expr: EUnary(op: UNot, operand: er.expr, span: t.span))
    },
    TkMinus => {
      let er = parseExpr(p: skipNl(p: bump(p: p)), minBp: operators.postfixBinding)
      produce ExprR(p: er.p, expr: EUnary(op: UNeg, operand: er.expr, span: t.span))
    },
    TkKwTry => {
      let er = parseExpr(p: skipNl(p: bump(p: p)), minBp: 0)
      produce ExprR(p: er.p, expr: ETry(inner: er.expr, span: t.span))
    },
    TkKwAwait => {
      let er = parseExpr(p: skipNl(p: bump(p: p)), minBp: operators.postfixBinding)
      produce ExprR(p: er.p, expr: EAwait(inner: er.expr, span: t.span))
    },
    _ => parsePrimary(p: p),
  }
}

function exprEnd(e: Expr): Int {
  return match e {
    EInt(value: _, span: s) => s.end,
    EFloat(value: _, span: s) => s.end,
    EBool(value: _, span: s) => s.end,
    EStr(value: _, span: s) => s.end,
    ETemplate(tag: _, head: _, interpolations: _, span: s) => s.end,
    EVar(name: _, span: s) => s.end,
    ECall(callee: _, args: _, span: s) => s.end,
    EBinary(op: _, left: _, right: _, span: s) => s.end,
    EUnary(op: _, operand: _, span: s) => s.end,
    EExternBorrowAtBytes(storage: _, offset: _, span: s) => s.end,
    EIf(cond: _, thenItems: _, elseItems: _, span: s) => s.end,
    ETernary(cond: _, thenExpr: _, elseExpr: _, span: s) => s.end,
    EMatch(scrut: _, arms: _, span: s) => s.end,
    EBlock(items: _, span: s) => s.end,
    ELet(name: _, linear: _, ty: _, value: _, span: s) => s.end,
    ELetPattern(pat: _, value: _, span: s) => s.end,
    ELambda(params: _, body: _, span: s) => s.end,
    EList(items: _, span: s) => s.end,
    ERecord(fields: _, span: s) => s.end,
    EDict(entries: _, span: s) => s.end,
    EField(base: _, name: _, span: s) => s.end,
    EOptionalField(base: _, name: _, span: s) => s.end,
    EIndex(base: _, index: _, span: s) => s.end,
    EPipe(op: _, subject: _, stage: _, span: s) => s.end,
    ETry(inner: _, span: s) => s.end,
    EAwait(inner: _, span: s) => s.end,
    EReturn(inner: _, span: s) => s.end,
    EProduce(inner: _, span: s) => s.end,
    EPanic(inner: _, span: s) => s.end,
    EInspect(inner: _, span: s) => s.end,
  }
}

function exprStart(e: Expr): Int {
  return match e {
    EInt(value: _, span: s) => s.start,
    EFloat(value: _, span: s) => s.start,
    EBool(value: _, span: s) => s.start,
    EStr(value: _, span: s) => s.start,
    ETemplate(tag: tag, head: _, interpolations: _, span: s) => match tag {
      Some(callee) => exprStart(e: callee),
      None => s.start,
    },
    EVar(name: _, span: s) => s.start,
    ECall(callee: callee, args: _, span: _) => exprStart(e: callee),
    EBinary(op: _, left: left, right: _, span: _) => exprStart(e: left),
    EUnary(op: _, operand: _, span: s) => s.start,
    EExternBorrowAtBytes(storage: _, offset: _, span: s) => s.start,
    EIf(cond: _, thenItems: _, elseItems: _, span: s) => s.start,
    ETernary(cond: cond, thenExpr: _, elseExpr: _, span: _) => exprStart(e: cond),
    EMatch(scrut: _, arms: _, span: s) => s.start,
    EBlock(items: _, span: s) => s.start,
    ELet(name: _, linear: _, ty: _, value: _, span: s) => s.start,
    ELetPattern(pat: _, value: _, span: s) => s.start,
    ELambda(params: _, body: _, span: s) => s.start,
    EList(items: _, span: s) => s.start,
    ERecord(fields: _, span: s) => s.start,
    EDict(entries: _, span: s) => s.start,
    EField(base: base, name: _, span: _) => exprStart(e: base),
    EOptionalField(base: base, name: _, span: _) => exprStart(e: base),
    EIndex(base: base, index: _, span: _) => exprStart(e: base),
    EPipe(op: _, subject: subject, stage: _, span: _) => exprStart(e: subject),
    ETry(inner: _, span: s) => s.start,
    EAwait(inner: _, span: s) => s.start,
    EReturn(inner: _, span: s) => s.start,
    EProduce(inner: _, span: s) => s.start,
    EPanic(inner: _, span: s) => s.start,
    EInspect(inner: _, span: s) => s.start,
  }
}

/// Check the actual expression tree, including left-growing Pratt chains.
/// Metadata entries, labels, and text are not expression nesting levels.
/// The traversal stops at the bound; no derived height is stored in the AST.
function expressionWithinNestingDepth(expression: Expr, remaining: Int): Pred {
  if (remaining <= 0) {
    return No
  }
  let childBudget = match remaining - 1 {
    Ok(value) => value,
    Err(_) => panic("parser expression depth underflow"),
  }
  return match expression {
    EInt(value: _, span: _) | EFloat(value: _, span: _) | EBool(value: _, span: _)
      | EStr(value: _, span: _) | EVar(name: _, span: _) => Yes,
    ETemplate(tag: tag, head: _, interpolations: interpolations, span: _) => {
      let tagDepth = match tag {
        None => Yes,
        Some(value) => expressionWithinNestingDepth(expression: value, remaining: childBudget),
      }
      produce if (tagDepth == No) {
        produce No
      } else {
        produce entryExpressionsWithinNestingDepth(
          entries: interpolations,
          children: (entry: TemplateInterpolation) => [entry.value],
          remaining: childBudget,
        )
      }
    },
    ECall(callee: callee, args: args, span: _) => if (
      expressionWithinNestingDepth(expression: callee, remaining: childBudget) == No
    ) {
      produce No
    } else {
      produce entryExpressionsWithinNestingDepth(
        entries: args,
        children: (entry: LabeledValue<Expr>) => [entry.value],
        remaining: childBudget,
      )
    },
    EBinary(op: _, left: left, right: right, span: _)
      | EExternBorrowAtBytes(storage: left, offset: right, span: _)
      | EIndex(base: left, index: right, span: _)
      | EPipe(op: _, subject: left, stage: right, span: _) =>
      expressionsWithinNestingDepth(expressions: [left, right], remaining: childBudget),
    EUnary(op: _, operand: value, span: _)
      | EField(base: value, name: _, span: _)
      | EOptionalField(base: value, name: _, span: _)
      | ETry(inner: value, span: _)
      | EAwait(inner: value, span: _)
      | EReturn(inner: value, span: _)
      | EProduce(inner: value, span: _)
      | EPanic(inner: value, span: _)
      | EInspect(inner: value, span: _)
      | ELet(name: _, linear: _, ty: _, value: value, span: _)
      | ELetPattern(pat: _, value: value, span: _)
      | ELambda(params: _, body: value, span: _) =>
      expressionWithinNestingDepth(expression: value, remaining: childBudget),
    EIf(cond: cond, thenItems: thenItems, elseItems: elseItems, span: _) => if (
      expressionWithinNestingDepth(expression: cond, remaining: childBudget) == No
      || expressionsWithinNestingDepth(expressions: thenItems, remaining: childBudget) == No
    ) {
      produce No
    } else {
      produce expressionsWithinNestingDepth(expressions: elseItems, remaining: childBudget)
    },
    ETernary(cond: cond, thenExpr: thenExpr, elseExpr: elseExpr, span: _) =>
      expressionsWithinNestingDepth(expressions: [cond, thenExpr, elseExpr], remaining: childBudget),
    EMatch(scrut: scrut, arms: arms, span: _) => if (
      expressionWithinNestingDepth(expression: scrut, remaining: childBudget) == No
    ) {
      produce No
    } else {
      produce entryExpressionsWithinNestingDepth(
        entries: arms,
        children: (arm: MatchArm) => match arm.guard {
          None => [arm.body],
          Some(condition) => [condition, arm.body],
        },
        remaining: childBudget,
      )
    },
    EBlock(items: items, span: _) | EList(items: items, span: _) =>
      expressionsWithinNestingDepth(expressions: items, remaining: childBudget),
    ERecord(fields: fields, span: _) => entryExpressionsWithinNestingDepth(
      entries: fields,
      children: (field: NamedValue<Expr>) => [field.value],
      remaining: childBudget,
    ),
    EDict(entries: entries, span: _) => entryExpressionsWithinNestingDepth(
      entries: entries,
      children: (entry: DictionaryEntry) => [entry.key, entry.value],
      remaining: childBudget,
    ),
  }
}

function expressionsWithinNestingDepth(expressions: List<Expr>, remaining: Int): Pred {
  return match expressions {
    [] => Yes,
    [expression, ...rest] => if (
      expressionWithinNestingDepth(expression: expression, remaining: remaining) == No
    ) {
      produce No
    } else {
      produce expressionsWithinNestingDepth(expressions: rest, remaining: remaining)
    },
  }
}

function entryExpressionsWithinNestingDepth<T>(
  entries: List<T>,
  children: (item: T) => List<Expr>,
  remaining: Int,
): Pred {
  return match entries {
    [] => Yes,
    [entry, ...rest] => if (
      expressionsWithinNestingDepth(expressions: children(item: entry), remaining: remaining) == No
    ) {
      produce No
    } else {
      produce entryExpressionsWithinNestingDepth(entries: rest, children: children, remaining: remaining)
    },
  }
}

function parseInfix(p: Parser, lhs: Expr, minBp: Int): ExprR {
  let available = match maximumNestingDepth - p.depth {
    Ok(value) => match value + 1 {
      Ok(budget) => budget,
      Err(_) => panic("parser expression depth budget overflow"),
    },
    Err(_) => panic("parser expression depth budget overflow"),
  }
  if (expressionWithinNestingDepth(expression: lhs, remaining: available) == No) {
    return ExprR(p: rejectNesting(p: p, span: peek(p: p).span), expr: lhs)
  }
  // Adjacent template-tag fold (no skipNl): `sql`x``, `a.b`x``, `(sql)`x``.
  let tAdj = peek(p: p)
  return match tAdj.kind {
    TkTemplateComplete(_) => applyTemplateTag(p: p, lhs: lhs, minBp: minBp, tAdj: tAdj),
    TkTemplateHead(_) => applyTemplateTag(p: p, lhs: lhs, minBp: minBp, tAdj: tAdj),
    _ => {
      // Spaced / newline-separated tag: `sql `select`` → E0021 adjacency.
      let pNl = skipNl(p: p)
      let t2 = peek(p: pNl)
      produce match t2.kind {
        TkTemplateComplete(_) => ExprR(
          p: report(
            p: bump(p: pNl),
            code: "E0021",
            span: t2.span,
            message: "template tag must be adjacent to the template",
          ),
          expr: lhs,
        ),
        TkTemplateHead(_) => ExprR(
          p: report(
            p: bump(p: pNl),
            code: "E0021",
            span: t2.span,
            message: "template tag must be adjacent to the template",
          ),
          expr: lhs,
        ),
        _ => parseInfixOps(p: p, lhs: lhs, minBp: minBp),
      }
    },
  }
}

function applyTemplateTag(p: Parser, lhs: Expr, minBp: Int, tAdj: Token): ExprR {
  let depth = templateTagDepth(e: lhs)
  if (depth == 0) {
    return ExprR(
      p: report(
        p: bump(p: p),
        code: "E0021",
        span: tAdj.span,
        message: "a parenthesized expression cannot be a template tag",
      ),
      expr: lhs,
    )
  } else {
    if (depth > 2) {
      return ExprR(
        p: report(
          p: bump(p: p),
          code: "E0021",
          span: tAdj.span,
          message: "template tags are at most `module.function`",
        ),
        expr: lhs,
      )
    } else {
      // Host: tag must touch the backtick (span-adjacent).
      if (tAdj.span.start != exprEnd(e: lhs)) {
        return ExprR(
          p: report(
            p: bump(p: p),
            code: "E0021",
            span: tAdj.span,
            message: "template tag must be adjacent to the template",
          ),
          expr: lhs,
        )
      } else {
        let er = parsePrimary(p: p)
        let tagged = match er.expr {
          ETemplate(tag: _, head: head, interpolations: interpolations, span: span) =>
            ETemplate(tag: Some(lhs), head: head, interpolations: interpolations, span: span),
          EStr(value: text, span: span) => ETemplate(tag: Some(lhs), head: text, interpolations: [], span: span),
          _ => er.expr,
        }
        return parseInfix(p: er.p, lhs: tagged, minBp: minBp)
      }
    }
  }
}

function parseInfixOps(p: Parser, lhs: Expr, minBp: Int): ExprR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  // postfix call / field / index
  return match t.kind {
    TkLParen => {
      if (minBp > operators.postfixBinding) {
        produce ExprR(p: p0, expr: lhs)
      } else {
        let ar = parseCallArgs(p: bump(p: p0), args: [])
        let call = ECall(callee: lhs, args: ar.args, span: t.span)
        produce parseInfix(p: ar.p, lhs: call, minBp: minBp)
      }
    },
    TkDot => {
      if (minBp > operators.postfixBinding) {
        produce ExprR(p: p0, expr: lhs)
      } else {
        let p1 = bump(p: p0)
        let p2 = skipNl(p: p1)
        let t2 = peek(p: p2)
        produce match t2.kind {
          TkLower(name) => {
            let field = EField(base: lhs, name: name, span: diag.span(start: exprStart(e: lhs), end: t2.span.end))
            produce parseInfix(p: bump(p: p2), lhs: field, minBp: minBp)
          },
          // Host E0026: module-qualified constructors / types are banned.
          TkUpper(name) => ExprR(
            p: report(
              p: bump(p: p2),
              code: "E0026",
              span: t2.span,
              message: "module-qualified constructor `" + name + "` is not allowed",
            ),
            expr: lhs,
          ),
          _ => ExprR(
            p: report(p: p2, code: "E0011", span: t2.span, message: "expected field name"),
            expr: lhs,
          ),
        }
      }
    },
    TkQuestionDot => {
      if (minBp > operators.postfixBinding) {
        produce ExprR(p: p0, expr: lhs)
      } else {
        let p1 = bump(p: p0)
        let p2 = skipNl(p: p1)
        let t2 = peek(p: p2)
        produce match t2.kind {
          TkLower(name) => {
            let field = EOptionalField(
              base: lhs,
              name: name,
              span: Span(start: exprStart(e: lhs), end: t2.span.end),
            )
            produce parseInfix(p: bump(p: p2), lhs: field, minBp: minBp)
          },
          TkUpper(name) => ExprR(
            p: report(
              p: bump(p: p2),
              code: "E0026",
              span: t2.span,
              message: "module-qualified constructor `" + name + "` is not allowed",
            ),
            expr: lhs,
          ),
          _ => ExprR(
            p: report(p: p2, code: "E0011", span: t2.span, message: "expected field name after `?.`"),
            expr: lhs,
          ),
        }
      }
    },
    TkLBracket => {
      if (minBp > operators.postfixBinding) {
        produce ExprR(p: p0, expr: lhs)
      } else {
        let er = parseExpr(p: bump(p: p0), minBp: 0)
        let p1 = skipNl(p: er.p)
        let t1 = peek(p: p1)
        let p2 = match t1.kind {
          TkRBracket => bump(p: p1),
          _ => report(p: p1, code: "E0011", span: t1.span, message: "expected `]`"),
        }
        let index = EIndex(
          base: lhs,
          index: er.expr,
          span: Span(start: exprStart(e: lhs), end: t1.span.end),
        )
        produce parseInfix(p: p2, lhs: index, minBp: minBp)
      }
    },
    TkPipeGt => parsePipeInfix(p: p0, lhs: lhs, minBp: minBp, op: PipeNormal),
    TkPipeQGt => parsePipeInfix(p: p0, lhs: lhs, minBp: minBp, op: PipeOptional),
    TkQuestion => {
      // ternary: cond ? then : else. Host E0001 when then-arm is not an expr.
      // Ternary binds more weakly than `||` (3) but more strongly than a
      // pipeline (1): `a || b ? x : y` means `(a || b) ? x : y`.
      let lbp = operators.ternaryBinding
      if (minBp > lbp) {
        produce ExprR(p: p0, expr: lhs)
      } else {
        let pThen = skipNl(p: bump(p: p0))
        let tThen = peek(p: pThen)
        // Followers that cannot start an expression → E0001 (not E0011 cascade).
        produce match tThen.kind {
          TkPlus => ExprR(
            p: report(
              p: pThen,
              code: "E0001",
              span: t.span,
              message: "expected expression after `?` in ternary",
            ),
            expr: lhs,
          ),
          TkMinus => ExprR(
            p: report(
              p: pThen,
              code: "E0001",
              span: t.span,
              message: "expected expression after `?` in ternary",
            ),
            expr: lhs,
          ),
          TkPipeGt => ExprR(
            p: report(
              p: pThen,
              code: "E0001",
              span: t.span,
              message: "expected expression after `?` in ternary",
            ),
            expr: lhs,
          ),
          TkFatArrow => ExprR(
            p: report(
              p: pThen,
              code: "E0001",
              span: t.span,
              message: "expected expression after `?` in ternary",
            ),
            expr: lhs,
          ),
          TkColon => ExprR(
            p: report(
              p: pThen,
              code: "E0001",
              span: t.span,
              message: "expected expression after `?` in ternary",
            ),
            expr: lhs,
          ),
          TkEof => ExprR(
            p: report(
              p: pThen,
              code: "E0001",
              span: t.span,
              message: "expected expression after `?` in ternary",
            ),
            expr: lhs,
          ),
          TkRBrace => ExprR(
            p: report(
              p: pThen,
              code: "E0001",
              span: t.span,
              message: "expected expression after `?` in ternary",
            ),
            expr: lhs,
          ),
          TkRParen => ExprR(
            p: report(
              p: pThen,
              code: "E0001",
              span: t.span,
              message: "expected expression after `?` in ternary",
            ),
            expr: lhs,
          ),
          TkComma => ExprR(
            p: report(
              p: pThen,
              code: "E0001",
              span: t.span,
              message: "expected expression after `?` in ternary",
            ),
            expr: lhs,
          ),
          _ => {
            let thenR = parseExpr(p: pThen, minBp: 0)
            let p1 = skipNl(p: thenR.p)
            let t1 = peek(p: p1)
            let p2 = match t1.kind {
              TkColon => bump(p: p1),
              _ => report(p: p1, code: "E0011", span: t1.span, message: "expected `:` in ternary"),
            }
            let elseR = parseExpr(p: skipNl(p: p2), minBp: lbp)
            let iff = ETernary(
              cond: lhs,
              thenExpr: thenR.expr,
              elseExpr: elseR.expr,
              span: t.span,
            )
            produce parseInfix(p: elseR.p, lhs: iff, minBp: minBp)
          },
        }
      }
    },
    _ => {
      let opR = binOpOf(kind: t.kind)
      produce match opR {
        None => ExprR(p: p0, expr: lhs),
        Some(op) => {
          let syntax = operators.binary(op: op)
          if (minBp > syntax.leftBinding) {
            produce ExprR(p: p0, expr: lhs)
          } else {
            let rhs = parseExpr(
              p: skipNl(p: bump(p: p0)),
              minBp: syntax.rightBinding,
            )
            let bin = EBinary(op: op, left: lhs, right: rhs.expr, span: t.span)
            produce parseInfix(p: rhs.p, lhs: bin, minBp: minBp)
          }
        },
      }
    },
  }
}

/// Parse either pipeline operator. Keeping the operator in the AST is required:
/// `|?>` conditionally unwraps and re-wraps Option while `|>` is an ordinary
/// call. Both share exactly the same stage grammar and precedence.
function parsePipeInfix(p: Parser, lhs: Expr, minBp: Int, op: PipeOp): ExprR {
  // Host pipe is left-associative and weaker than the ordinary infixes.
  let lbp = operators.pipeBinding
  let stageMinBp = operators.tighterThan(binding: operators.pipeBinding)
  if (minBp > lbp) {
    return ExprR(p: p, expr: lhs)
  }
  let pAfter = skipNl(p: bump(p: p))
  let tStage = peek(p: pAfter)
  // Host E0015: parenthesized stages `(f)` are invalid even if bare `f` is ok.
  return match tStage.kind {
    TkLParen => {
      let er = parseExpr(p: pAfter, minBp: stageMinBp)
      let pBad = report(
        p: er.p,
        code: "E0015",
        span: tStage.span,
        message: "invalid pipeline stage: the right side must be a call or a (possibly module-qualified) function name",
      )
      let pipe = EPipe(op: op, subject: lhs, stage: er.expr, span: peek(p: p).span)
      produce parseInfix(p: pBad, lhs: pipe, minBp: minBp)
    },
    _ => {
      let er = parseExpr(p: pAfter, minBp: stageMinBp)
      let pipe = EPipe(op: op, subject: lhs, stage: er.expr, span: peek(p: p).span)
      if (isValidPipeStage(e: er.expr) == Yes) {
        produce parseInfix(p: er.p, lhs: pipe, minBp: minBp)
      } else {
        let pBad = report(
          p: er.p,
          code: "E0015",
          span: peek(p: p).span,
          message: "invalid pipeline stage: the right side must be a call or a (possibly module-qualified) function name",
        )
        produce parseInfix(p: pBad, lhs: pipe, minBp: minBp)
      }
    },
  }
}

function binOpOf(kind: TokenKind): Option<BinOp> {
  return match kind {
    TkPipePipe => Some(OpOr),
    TkAmpAmp => Some(OpAnd),
    TkEqEq => Some(OpEq),
    TkBangEq => Some(OpNe),
    TkLt => Some(OpLt),
    TkLtEq => Some(OpLe),
    TkGt => Some(OpGt),
    TkGtEq => Some(OpGe),
    TkPlus => Some(OpAdd),
    TkMinus => Some(OpSub),
    TkStar => Some(OpMul),
    TkSlash => Some(OpDiv),
    TkPercent => Some(OpRem),
    TkQuestionQuestion => Some(OpCoalesce),
    _ => None,
  }
}

type CallArgsR = CallArgsR(p: Parser, args: List<LabeledValue<Expr>>)

function parseCallArgs(p: Parser, args: List<LabeledValue<Expr>>): CallArgsR {
  let argN = match list.length(of: args) {
    Ok(v) => v,
    Err(_) => 0,
  }
  if (recoveryLimitHit(n: argN) == Yes) {
    let tStop = peek(p: p)
    return CallArgsR(
      p: report(
        p: p,
        code: "E0011",
        span: tStop.span,
        message: "call-arg recovery limit exceeded",
      ),
      args: args,
    )
  } else {
    return parseCallArgsGo(p: p, args: args)
  }
}

function parseCallArgsGo(p: Parser, args: List<LabeledValue<Expr>>): CallArgsR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkRParen => CallArgsR(p: bump(p: p0), args: args),
    TkEof => CallArgsR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected `)` to close argument list"),
      args: args,
    ),
    _ => {
      // label: expr  or  expr  or  bare lower pun
      let p1 = p0
      let t1 = peek(p: p1)
      produce match t1.kind {
        // Host E0027: constructor spread in call args is `..u`, not `...u`.
        TkEllipsis => {
          let pBad = report(
            p: bump(p: p1),
            code: "E0027",
            span: t1.span,
            message: "constructor spread in call args is `..u`",
          )
          let er = parseExpr(p: skipNl(p: pBad), minBp: 0)
          let p4 = skipNl(p: er.p)
          let t3 = peek(p: p4)
          produce match t3.kind {
            TkComma => parseCallArgs(
              p: bump(p: p4),
              args: args,
            ),
            TkRParen => CallArgsR(p: bump(p: p4), args: args),
            _ => parseCallArgs(p: p4, args: args),
          }
        },
        TkLower(lab) => {
          let p2 = bump(p: p1)
          let p3 = skipNl(p: p2)
          let t2 = peek(p: p3)
          produce match t2.kind {
            TkColon => {
              let er = parseExpr(p: skipNl(p: bump(p: p3)), minBp: 0)
              let p4 = skipNl(p: er.p)
              let t3 = peek(p: p4)
              produce match t3.kind {
                TkComma => parseCallArgs(
                  p: bump(p: p4),
                  args: list.append(item: LabeledValue(label: Some(lab), value: er.expr), onto: args),
                ),
                TkRParen => CallArgsR(
                  p: bump(p: p4),
                  args: list.append(item: LabeledValue(label: Some(lab), value: er.expr), onto: args),
                ),
                _ => {
                  let pN = ensureProgress(
                    before: p3,
                    after: p4,
                    why: "expected `,` or `)` in argument list",
                  )
                  produce parseCallArgs(
                    p: pN,
                    args: list.append(item: LabeledValue(label: Some(lab), value: er.expr), onto: args),
                  )
                },
              }
            },
            // bare / pun / expression starting with lower
            _ => {
              // re-parse as expression: put name back as var
              let er0 = ExprR(
                p: p2,
                expr: EVar(name: lab, span: t1.span),
              )
              let er = parseInfix(p: er0.p, lhs: er0.expr, minBp: 0)
              let p4 = skipNl(p: er.p)
              let t3 = peek(p: p4)
              produce match t3.kind {
                TkComma => parseCallArgs(
                  p: bump(p: p4),
                  args: list.append(item: LabeledValue(label: None, value: er.expr), onto: args),
                ),
                TkRParen => CallArgsR(
                  p: bump(p: p4),
                  args: list.append(item: LabeledValue(label: None, value: er.expr), onto: args),
                ),
                _ => {
                  let pN = ensureProgress(
                    before: p2,
                    after: p4,
                    why: "expected `,` or `)` in argument list",
                  )
                  produce parseCallArgs(
                    p: pN,
                    args: list.append(item: LabeledValue(label: None, value: er.expr), onto: args),
                  )
                },
              }
            },
          }
        },
        _ => {
          let er = parseExpr(p: p1, minBp: 0)
          let p4 = skipNl(p: er.p)
          let t3 = peek(p: p4)
          produce match t3.kind {
            TkComma => parseCallArgs(
              p: bump(p: p4),
              args: list.append(item: LabeledValue(label: None, value: er.expr), onto: args),
            ),
            TkRParen => CallArgsR(
              p: bump(p: p4),
              args: list.append(item: LabeledValue(label: None, value: er.expr), onto: args),
            ),
            _ => {
              let pN = ensureProgress(
                before: p1,
                after: p4,
                why: "expected `,` or `)` in argument list",
              )
              produce parseCallArgs(
                p: pN,
                args: list.append(item: LabeledValue(label: None, value: er.expr), onto: args),
              )
            },
          }
        },
      }
    },
  }
}

/// Host R-M2-7 / R-M2-25: bare `return`/`produce` (follower is newline, `}`,
/// `)`, `]`, EOF, `,`, `=>`, template middle/tail) → E0025.
function isBareReturnFollower(kind: TokenKind): Pred {
  return match kind {
    TkNewline => Yes,
    TkRBrace => Yes,
    TkRParen => Yes,
    TkRBracket => Yes,
    TkEof => Yes,
    TkComma => Yes,
    TkFatArrow => Yes,
    TkTemplateMiddle(_) => Yes,
    TkTemplateTail(_) => Yes,
    _ => No,
  }
}

function parseReturnLike(
  p: Parser,
  start: Span,
  form: String,
  isReturn: Pred,
): ExprR {
  let p0 = p
  // Do not skip newlines first — newline is a bare-return follower.
  let t = peek(p: p0)
  if (isBareReturnFollower(kind: t.kind) == Yes) {
    let p1 = report(
      p: p0,
      code: "E0025",
      span: start,
      message: form + " requires an operand",
    )
    return ExprR(
      p: p1,
      expr: match isReturn {
        Yes => EReturn(inner: EInt(value: 0, span: start), span: start),
        No => EProduce(inner: EInt(value: 0, span: start), span: start),
      },
    )
  } else {
    let er = parseExpr(p: skipNl(p: p0), minBp: 0)
    return ExprR(
      p: er.p,
      expr: match isReturn {
        Yes => EReturn(inner: er.expr, span: start),
        No => EProduce(inner: er.expr, span: start),
      },
    )
  }
}

/// Host R-M2-17: `panic`/`inspect` require exactly one parenthesized operand.
function parsePanicOrInspect(p: Parser, start: Span, form: String): ExprR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkLParen => {
      let p1 = skipNl(p: bump(p: p0))
      let t1 = peek(p: p1)
      produce match t1.kind {
        TkRParen => {
          let span = diag.span(start: start.start, end: t1.span.end)
          produce ExprR(
            p: report(
              p: bump(p: p1),
              code: "E0025",
              span: span,
              message: "`" + form + "` requires exactly one operand, found zero",
            ),
            expr: EPanic(inner: EInt(value: 0, span: start), span: start),
          )
        },
        _ => {
          let er = parseExpr(p: p1, minBp: 0)
          let p2 = skipNl(p: er.p)
          let t2 = peek(p: p2)
          produce match t2.kind {
            TkComma => ExprR(
              p: report(
                p: bump(p: p2),
                code: "E0025",
                span: t2.span,
                message: "`" + form + "` requires exactly one operand, found more",
              ),
              expr: EPanic(inner: er.expr, span: start),
            ),
            TkRParen => ExprR(
              p: bump(p: p2),
              expr: if (form == "panic") {
                produce EPanic(inner: er.expr, span: start)
              } else {
                produce EInspect(inner: er.expr, span: start)
              },
            ),
            _ => ExprR(
              p: report(p: p2, code: "E0011", span: t2.span, message: "expected `)`"),
              expr: EPanic(inner: er.expr, span: start),
            ),
          }
        },
      }
    },
    _ => ExprR(
      p: report(
        p: p0,
        code: "E0025",
        span: t.span,
        message: "`" + form + "` requires exactly one parenthesized operand",
      ),
      expr: EPanic(inner: EInt(value: 0, span: start), span: start),
    ),
  }
}

function parsePrimary(p: Parser): ExprR {
  let t = peek(p: p)
  return match t.kind {
    TkInt(v) => ExprR(p: bump(p: p), expr: EInt(value: v, span: t.span)),
    TkFloat(v) => ExprR(p: bump(p: p), expr: EFloat(value: v, span: t.span)),
    TkStr(v) => ExprR(p: bump(p: p), expr: EStr(value: v, span: t.span)),
    TkTemplateComplete(text) => ExprR(
      p: bump(p: p),
      expr: EStr(value: text, span: t.span),
    ),
    TkTemplateHead(head) => parseTemplate(
      p: bump(p: p),
      start: t.span,
      head: head,
      interpolations: [],
    ),
    TkKwTrue => ExprR(p: bump(p: p), expr: EBool(value: LitTrue, span: t.span)),
    TkKwFalse => ExprR(p: bump(p: p), expr: EBool(value: LitFalse, span: t.span)),
    TkKwVoid => ExprR(p: bump(p: p), expr: EVar(name: "void", span: t.span)),
    TkLower(name) => {
      // Host E0020: unparenthesized lambda `x => …` is malformed.
      let p1 = bump(p: p)
      let p2 = skipNl(p: p1)
      let t2 = peek(p: p2)
      produce match t2.kind {
        TkFatArrow => if (p.diagnoseBareLambda == Yes) {
          let er = parseExpr(p: skipNl(p: bump(p: p2)), minBp: 0)
          produce ExprR(
            p: report(
              p: er.p,
              code: "E0020",
              span: t2.span,
              message: "malformed lambda",
            ),
            expr: ELambda(
              params: [Param(name: name, ty: TEHole, span: t.span)],
              body: er.expr,
              span: t.span,
            ),
          )
        } else {
          produce ExprR(p: p1, expr: EVar(name: name, span: t.span))
        },
        // The enclosing parseExpr owns binding power. Recursing here with
        // minBp 0 made a variable on the RHS consume lower-precedence
        // operators: `a < b && f(x: y)` became `a < (b && f(x: y))`.
        _ => ExprR(p: p1, expr: EVar(name: name, span: t.span)),
      }
    },
    // Constructor calls use the same postfix parser as every other callee.
    TkUpper(name) => ExprR(
      p: bump(p: p),
      expr: EVar(name: name, span: t.span),
    ),
    TkLParen => parseParenOrLambda(p: bump(p: p), start: t.span),
    TkLBracket => parseListLit(p: bump(p: p), start: t.span, items: []),
    TkLBrace => parseBracePrimary(p: bump(p: p), start: t.span),
    TkKwIf => parseIf(p: bump(p: p), start: t.span),
    TkKwMatch => parseMatch(p: bump(p: p), start: t.span),
    TkKwReturn => parseReturnLike(
      p: bump(p: p),
      start: t.span,
      form: "return",
      isReturn: Yes,
    ),
    TkKwProduce => parseReturnLike(
      p: bump(p: p),
      start: t.span,
      form: "produce",
      isReturn: No,
    ),
    TkKwPanic => parsePanicOrInspect(p: bump(p: p), start: t.span, form: "panic"),
    TkKwInspect => parsePanicOrInspect(p: bump(p: p), start: t.span, form: "inspect"),
    // Unexpected token: always via errorExpr (report + consume except EOF).
    TkPipe => errorExpr(
      p: p,
      span: t.span,
      message: "unexpected `|` in expression (use `|>` for pipe, or `|` only in types/match)",
    ),
    _ => errorExpr(p: p, span: t.span, message: "expected expression"),
  }
}

/// `{ ... }` is a record when the first non-nl token is `lower :` (or empty `{}`
/// is illegal for literals — empty is only for patterns). Otherwise a block.
function parseBracePrimary(p: Parser, start: Span): ExprR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkRBrace => {
      // In expression position `{}` is the empty dictionary/record value.
      // Function and control-flow blocks are parsed by parseBlockItems and do
      // not enter this primary-expression path.
      produce ExprR(p: bump(p: p0), expr: EDict(entries: [], span: start))
    },
    // Host E0027: record spread is `...p`, not `..p`.
    TkDotDot => ExprR(
      p: report(
        p: bump(p: p0),
        code: "E0027",
        span: t.span,
        message: "record spread is `...p`",
      ),
      expr: ERecord(fields: [], span: start),
    ),
    TkLower(name) => {
      let p1 = bump(p: p0)
      // Host: colon must follow the field name without a newline between them.
      // Do not skipNl before looking for `:`.
      let t2 = peek(p: p1)
      produce match t2.kind {
        TkColon => {
          // Record: name: expr, ...
          let er = parseExpr(p: skipNl(p: bump(p: p1)), minBp: 0)
          produce parseRecordFields(
            p: skipNl(p: er.p),
            start: start,
            fields: [NamedValue(name: name, value: er.expr)],
          )
        },
        _ => {
          // Block starting with a lower var (e.g. `{ x }`)
          let er0 = ExprR(p: p1, expr: EVar(name: name, span: t.span))
          let er = parseInfix(p: er0.p, lhs: er0.expr, minBp: 0)
          let br = parseBlockItemsInner(
            p: er.p,
            items: [er.expr],
          )
          produce ExprR(p: br.p, expr: EBlock(items: br.items, span: start))
        },
      }
    },
    TkStr(name) => {
      let p1 = bump(p: p0)
      let t2 = peek(p: p1)
      produce match t2.kind {
        TkColon => {
          let er = parseExpr(p: skipNl(p: bump(p: p1)), minBp: 0)
          produce parseDictFields(
            p: skipNl(p: er.p),
            start: start,
            entries: [DictionaryEntry(key: EStr(value: name, span: t.span), value: er.expr)],
          )
        },
        _ => {
          let block = parseBlockItemsInner(p: p0, items: [])
          produce ExprR(p: block.p, expr: EBlock(items: block.items, span: start))
        },
      }
    },
    TkInt(key) => {
      let p1 = bump(p: p0)
      let t1 = peek(p: p1)
      produce match t1.kind {
        TkColon => {
          let er = parseExpr(p: skipNl(p: bump(p: p1)), minBp: 0)
          produce parseDictFields(
            p: skipNl(p: er.p),
            start: start,
            entries: [DictionaryEntry(key: EInt(value: key, span: t.span), value: er.expr)],
          )
        },
        _ => {
          let block = parseBlockItemsInner(p: p0, items: [])
          produce ExprR(p: block.p, expr: EBlock(items: block.items, span: start))
        },
      }
    },
    _ => {
      let br = parseBlockItemsInner(p: p0, items: [])
      produce ExprR(p: br.p, expr: EBlock(items: br.items, span: start))
    },
  }
}

function parseDictFields(
  p: Parser,
  start: Span,
  entries: List<DictionaryEntry>,
): ExprR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkRBrace => ExprR(
      p: bump(p: p0),
      expr: EDict(entries: entries, span: start),
    ),
    TkComma => {
      let p1 = skipNl(p: bump(p: p0))
      let keyToken = peek(p: p1)
      produce match keyToken.kind {
        TkRBrace => ExprR(
          p: bump(p: p1),
          expr: EDict(entries: entries, span: start),
        ),
        _ => parseDictEntry(
          p: p1,
          start: start,
          entries: entries,
        ),
      }
    },
    TkEof => ExprR(
      p: report(
        p: p0,
        code: "E0011",
        span: t.span,
        message: "expected `}` to close dictionary literal",
      ),
      expr: EDict(entries: entries, span: start),
    ),
    _ => ExprR(
      p: report(
        p: p0,
        code: "E0011",
        span: t.span,
        message: "expected `,` or `}` in dictionary literal",
      ),
      expr: EDict(entries: entries, span: start),
    ),
  }
}

function parseDictEntry(
  p: Parser,
  start: Span,
  entries: List<DictionaryEntry>,
): ExprR {
  let keyToken = peek(p: p)
  let keyExpr = match keyToken.kind {
    TkStr(value) => Some(EStr(value: value, span: keyToken.span)),
    TkInt(value) => Some(EInt(value: value, span: keyToken.span)),
    _ => None,
  }
  return match keyExpr {
    None => ExprR(
      p: report(
        p: p,
        code: "E0011",
        span: keyToken.span,
        message: "dictionary keys must be literal expressions",
      ),
      expr: EDict(entries: entries, span: start),
    ),
    Some(key) => {
      let p2 = bump(p: p)
      let colon = peek(p: p2)
      produce match colon.kind {
        TkColon => {
          let value = parseExpr(p: skipNl(p: bump(p: p2)), minBp: 0)
          produce parseDictFields(
            p: value.p,
            start: start,
            entries: list.append(item: DictionaryEntry(key: key, value: value.expr), onto: entries),
          )
        },
        _ => ExprR(
          p: report(
            p: p2,
            code: "E0011",
            span: colon.span,
            message: "expected `:` after dictionary key",
          ),
          expr: EDict(entries: entries, span: start),
        ),
      }
    },
  }
}

function parseRecordFields(
  p: Parser,
  start: Span,
  fields: List<NamedValue<Expr>>,
): ExprR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkLower(name) => {
      let p1 = bump(p: p0)
      let t1 = peek(p: p1)
      produce match t1.kind {
        TkColon => {
          let er = parseExpr(p: skipNl(p: bump(p: p1)), minBp: 0)
          produce parseRecordFields(
            p: er.p,
            start: start,
            fields: list.append(item: NamedValue(name: name, value: er.expr), onto: fields),
          )
        },
        _ => ExprR(
          p: report(p: p1, code: "E0011", span: t1.span, message: "expected `:` in record"),
          expr: ERecord(fields: fields, span: start),
        ),
      }
    },
    TkStr(name) => {
      let p1 = bump(p: p0)
      let t1 = peek(p: p1)
      produce match t1.kind {
        TkColon => {
          let er = parseExpr(p: skipNl(p: bump(p: p1)), minBp: 0)
          produce parseRecordFields(
            p: er.p,
            start: start,
            fields: list.append(item: NamedValue(name: name, value: er.expr), onto: fields),
          )
        },
        _ => ExprR(
          p: report(p: p1, code: "E0011", span: t1.span, message: "expected `:` in record"),
          expr: ERecord(fields: fields, span: start),
        ),
      }
    },
    TkInt(key) => {
      let name = util.intToString(n: key)
      let p1 = bump(p: p0)
      let t1 = peek(p: p1)
      produce match t1.kind {
        TkColon => {
          let er = parseExpr(p: skipNl(p: bump(p: p1)), minBp: 0)
          produce parseRecordFields(
            p: er.p,
            start: start,
            fields: list.append(item: NamedValue(name: name, value: er.expr), onto: fields),
          )
        },
        _ => ExprR(
          p: report(p: p1, code: "E0011", span: t1.span, message: "expected `:` in record"),
          expr: ERecord(fields: fields, span: start),
        ),
      }
    },
    TkComma => {
      let p1 = skipNl(p: bump(p: p0))
      let t1 = peek(p: p1)
      produce match t1.kind {
        TkLower(name) => {
          let p2 = skipNl(p: bump(p: p1))
          let t2 = peek(p: p2)
          produce match t2.kind {
            TkColon => {
              let er = parseExpr(p: skipNl(p: bump(p: p2)), minBp: 0)
              produce parseRecordFields(
                p: er.p,
                start: start,
                fields: list.append(item: NamedValue(name: name, value: er.expr), onto: fields),
              )
            },
            _ => ExprR(
              p: report(p: p2, code: "E0011", span: t2.span, message: "expected `:` in record"),
              expr: ERecord(fields: fields, span: start),
            ),
          }
        },
        TkStr(name) => {
          let p2 = skipNl(p: bump(p: p1))
          let t2 = peek(p: p2)
          produce match t2.kind {
            TkColon => {
              let er = parseExpr(p: skipNl(p: bump(p: p2)), minBp: 0)
              produce parseRecordFields(
                p: er.p,
                start: start,
                fields: list.append(item: NamedValue(name: name, value: er.expr), onto: fields),
              )
            },
            _ => ExprR(
              p: report(p: p2, code: "E0011", span: t2.span, message: "expected `:` in record"),
              expr: ERecord(fields: fields, span: start),
            ),
          }
        },
        TkInt(key) => {
          let name = util.intToString(n: key)
          let p2 = skipNl(p: bump(p: p1))
          let t2 = peek(p: p2)
          produce match t2.kind {
            TkColon => {
              let er = parseExpr(p: skipNl(p: bump(p: p2)), minBp: 0)
              produce parseRecordFields(
                p: er.p,
                start: start,
                fields: list.append(item: NamedValue(name: name, value: er.expr), onto: fields),
              )
            },
            _ => ExprR(
              p: report(p: p2, code: "E0011", span: t2.span, message: "expected `:` in record"),
              expr: ERecord(fields: fields, span: start),
            ),
          }
        },
        TkRBrace => ExprR(
          p: bump(p: p1),
          expr: ERecord(fields: fields, span: start),
        ),
        _ => ExprR(
          p: report(p: p1, code: "E0011", span: t1.span, message: "expected record field"),
          expr: ERecord(fields: fields, span: start),
        ),
      }
    },
    TkRBrace => ExprR(
      p: bump(p: p0),
      expr: ERecord(fields: fields, span: start),
    ),
    _ => ExprR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected `,` or `}` in record"),
      expr: ERecord(fields: fields, span: start),
    ),
  }
}

/// Count field-chain depth for template-tag rules (`a` = 1, `a.b` = 2, `a.b.c` = 3).
function templateTagDepth(e: Expr): Int {
  return match e {
    EVar(name: _, span: _) => 1,
    EField(base: base, name: _, span: _) => match templateTagDepth(e: base) + 1 {
      Ok(v) => v,
      Err(_) => 3,
    },
    _ => 0,
  }
}

/// Commit an interpolation only after its real following text token exists.
/// Rejected syntax retains the already committed prefix for parser recovery;
/// its diagnostics prohibit checking, formatting, or emitting this module.
function parseTemplate(
  p: Parser,
  start: Span,
  head: String,
  interpolations: List<TemplateInterpolation>,
): ExprR {
  let value = parseExpr(p: skipNl(p: p), minBp: 0)
  let after = skipNl(p: value.p)
  let token = peek(p: after)
  return match token.kind {
    TkTemplateMiddle(text) => parseTemplate(
      p: bump(p: after),
      start: start,
      head: head,
      interpolations: list.append(
        item: TemplateInterpolation(value: value.expr, followingText: text),
        onto: interpolations,
      ),
    ),
    TkTemplateTail(text) => ExprR(
      p: bump(p: after),
      expr: ETemplate(
        tag: None,
        head: head,
        interpolations: list.append(
          item: TemplateInterpolation(value: value.expr, followingText: text),
          onto: interpolations,
        ),
        span: diag.span(start: start.start, end: token.span.end),
      ),
    ),
    _ => ExprR(
      p: report(
        p: after,
        code: "E0011",
        span: token.span,
        message: "expected template middle or tail after hole",
      ),
      expr: ETemplate(tag: None, head: head, interpolations: interpolations, span: start),
    ),
  }
}

function parseParenOrLambda(p: Parser, start: Span): ExprR {
  // () => body  |  (a: T) => body  |  (expr)  |  (a, b) => ...
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkRParen => {
      let p1 = bump(p: p0)
      let p2 = skipNl(p: p1)
      let t2 = peek(p: p2)
      produce match t2.kind {
        TkFatArrow => {
          let er = parseExpr(p: skipNl(p: bump(p: p2)), minBp: 0)
          produce ExprR(
            p: er.p,
            expr: ELambda(params: [], body: er.expr, span: start),
          )
        },
        // Host: empty parentheses are not an expression (unless `() =>`).
        _ => ExprR(
          p: report(
            p: p1,
            code: "E0011",
            span: start,
            message: "empty parentheses are not an expression",
          ),
          expr: EVar(name: "void", span: start),
        ),
      }
    },
    _ => {
      // try parse as expression; if `:` after lower then params
      let t1 = peek(p: p0)
      produce match t1.kind {
        TkLower(name) => {
          // Host R-M2-45: `_` is not a lambda parameter at definition site.
          if (name == "_") {
            let p1 = bump(p: p0)
            let p2 = skipNl(p: p1)
            let t2 = peek(p: p2)
            // If this is a lambda param position (`_:` / `_,` / `_) =>`), reject.
            produce match t2.kind {
              TkColon => {
                let pBad = report(
                  p: p1,
                  code: "E0011",
                  span: t1.span,
                  message: "expected a lowercase name as a lambda parameter, found `_`",
                )
                // recover: skip type and finish as empty-body lambda if `=>`
                let tr = parseTypeExpr(p: skipNl(p: bump(p: p2)))
                let pr = parseMoreParams(p: skipNl(p: tr.p), params: [])
                let p3 = skipNl(p: pr.p)
                let t3 = peek(p: p3)
                let p4 = match t3.kind {
                  TkRParen => bump(p: p3),
                  _ => p3,
                }
                let p5 = skipNl(p: p4)
                let t4 = peek(p: p5)
                produce match t4.kind {
                  TkFatArrow => {
                    let er = parseExpr(p: skipNl(p: bump(p: p5)), minBp: 0)
                    produce ExprR(
                      p: er.p,
                      expr: ELambda(params: [], body: er.expr, span: start),
                    )
                  },
                  _ => ExprR(
                    p: pBad,
                    expr: ELambda(params: [], body: EInt(value: 0, span: start), span: start),
                  ),
                }
              },
              TkComma => {
                let pBad = report(
                  p: p1,
                  code: "E0011",
                  span: t1.span,
                  message: "expected a lowercase name as a lambda parameter, found `_`",
                )
                let pr = parseMoreParams(p: p2, params: [])
                let p3 = skipNl(p: pr.p)
                let t3 = peek(p: p3)
                let p4 = match t3.kind {
                  TkRParen => bump(p: p3),
                  _ => p3,
                }
                let p5 = skipNl(p: p4)
                let t4 = peek(p: p5)
                produce match t4.kind {
                  TkFatArrow => {
                    let er = parseExpr(p: skipNl(p: bump(p: p5)), minBp: 0)
                    produce ExprR(
                      p: er.p,
                      expr: ELambda(params: pr.params, body: er.expr, span: start),
                    )
                  },
                  _ => ExprR(p: pBad, expr: EInt(value: 0, span: start)),
                }
              },
              TkRParen => {
                let p3 = bump(p: p2)
                let p5 = skipNl(p: p3)
                let t4 = peek(p: p5)
                produce match t4.kind {
                  TkFatArrow => {
                    // `(_) => body` — `_` is not a legal lambda param (R-M2-45).
                    let pBad = report(
                      p: p5,
                      code: "E0011",
                      span: t1.span,
                      message: "expected a lowercase name as a lambda parameter, found `_`",
                    )
                    let body = parseExpr(p: skipNl(p: bump(p: pBad)), minBp: 0)
                    produce ExprR(
                      p: body.p,
                      expr: ELambda(params: [], body: body.expr, span: start),
                    )
                  },
                  // Parenthesized `_` as expression (wildcard name) — rare; treat as var.
                  _ => ExprR(p: p3, expr: EVar(name: "_", span: t1.span)),
                }
              },
              _ => {
                let er0 = ExprR(p: p1, expr: EVar(name: "_", span: t1.span))
                let er = parseInfix(p: er0.p, lhs: er0.expr, minBp: 0)
                let p3 = skipNl(p: er.p)
                let t3 = peek(p: p3)
                let p4 = match t3.kind {
                  TkRParen => bump(p: p3),
                  _ => report(p: p3, code: "E0011", span: t3.span, message: "expected `)`"),
                }
                produce ExprR(p: p4, expr: er.expr)
              },
            }
          } else {
            let p1 = bump(p: p0)
            let p2 = skipNl(p: p1)
            let t2 = peek(p: p2)
            produce match t2.kind {
              TkColon => {
                // lambda params
                let tr = parseTypeExpr(p: bump(p: p2))
                let param = Param(name: name, ty: tr.ty, span: t1.span)
                let pr = parseMoreParams(p: skipNl(p: tr.p), params: [param])
                let p3 = skipNl(p: pr.p)
                // expect )
                let t3 = peek(p: p3)
                let p4 = match t3.kind {
                  TkRParen => bump(p: p3),
                  _ => report(p: p3, code: "E0011", span: t3.span, message: "expected `)`"),
                }
                let p5 = skipNl(p: p4)
                let t4 = peek(p: p5)
                produce match t4.kind {
                  TkFatArrow => {
                    let er = parseExpr(p: skipNl(p: bump(p: p5)), minBp: 0)
                    produce ExprR(
                      p: er.p,
                      expr: ELambda(params: pr.params, body: er.expr, span: start),
                    )
                  },
                  _ => ExprR(
                    p: report(p: p5, code: "E0011", span: t4.span, message: "expected `=>`"),
                    expr: ELambda(params: pr.params, body: EInt(value: 0, span: start), span: start),
                  ),
                }
              },
              TkComma => {
                // Multi-param untyped lambda: (x, y) => ...
                let param = Param(name: name, ty: TEHole, span: t1.span)
                let pr = parseMoreParams(p: p2, params: [param])
                let p3 = skipNl(p: pr.p)
                let t3 = peek(p: p3)
                let p4 = match t3.kind {
                  TkRParen => bump(p: p3),
                  _ => report(p: p3, code: "E0011", span: t3.span, message: "expected `)`"),
                }
                let p5 = skipNl(p: p4)
                let t4 = peek(p: p5)
                produce match t4.kind {
                  TkFatArrow => {
                    let er = parseExpr(p: skipNl(p: bump(p: p5)), minBp: 0)
                    produce ExprR(
                      p: er.p,
                      expr: ELambda(params: pr.params, body: er.expr, span: start),
                    )
                  },
                  _ => ExprR(
                    p: report(p: p5, code: "E0011", span: t4.span, message: "expected `=>`"),
                    expr: ELambda(
                      params: pr.params,
                      body: EInt(value: 0, span: start),
                      span: start,
                    ),
                  ),
                }
              },
              TkRParen => {
                // (name) — either parenthesized var or (name) => body
                let p3 = bump(p: p2)
                let p5 = skipNl(p: p3)
                let t4 = peek(p: p5)
                produce match t4.kind {
                  TkFatArrow => {
                    let body = parseExpr(p: skipNl(p: bump(p: p5)), minBp: 0)
                    produce ExprR(
                      p: body.p,
                      expr: ELambda(
                        params: [Param(name: name, ty: TEHole, span: t1.span)],
                        body: body.expr,
                        span: start,
                      ),
                    )
                  },
                  _ => ExprR(p: p3, expr: EVar(name: name, span: t1.span)),
                }
              },
              _ => {
                // (name ...) expression (e.g. (x + y))
                let er0 = ExprR(p: p1, expr: EVar(name: name, span: t1.span))
                let er = parseInfix(p: er0.p, lhs: er0.expr, minBp: 0)
                let p3 = skipNl(p: er.p)
                let t3 = peek(p: p3)
                let p4 = match t3.kind {
                  TkRParen => bump(p: p3),
                  _ => report(p: p3, code: "E0011", span: t3.span, message: "expected `)`"),
                }
                // maybe => after ) for (a) => body without type (rare path)
                let p5 = skipNl(p: p4)
                let t4 = peek(p: p5)
                produce match t4.kind {
                  TkFatArrow => {
                    let body = parseExpr(p: skipNl(p: bump(p: p5)), minBp: 0)
                    produce ExprR(
                      p: body.p,
                      expr: ELambda(
                        params: [Param(name: name, ty: TEHole, span: t1.span)],
                        body: body.expr,
                        span: start,
                      ),
                    )
                  },
                  _ => ExprR(p: p4, expr: er.expr),
                }
              },
            }
          }
        },
        _ => {
          let er = parseExpr(p: p0, minBp: 0)
          let p3 = skipNl(p: er.p)
          let t3 = peek(p: p3)
          let p4 = match t3.kind {
            TkRParen => bump(p: p3),
            _ => report(p: p3, code: "E0011", span: t3.span, message: "expected `)`"),
          }
          produce ExprR(p: p4, expr: er.expr)
        },
      }
    },
  }
}

function parseMoreParams(p: Parser, params: List<Param>): ParamsR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkComma => {
      let p1 = skipNl(p: bump(p: p0))
      let t1 = peek(p: p1)
      produce match t1.kind {
        TkLower(name) => {
          if (name == "_") {
            let pBad = report(
              p: bump(p: p1),
              code: "E0011",
              span: t1.span,
              message: "expected a lowercase name as a lambda parameter, found `_`",
            )
            let p3 = skipNl(p: pBad)
            let t2 = peek(p: p3)
            produce match t2.kind {
              TkColon => {
                let tr = parseTypeExpr(p: bump(p: p3))
                produce parseMoreParams(p: tr.p, params: params)
              },
              _ => parseMoreParams(p: p3, params: params),
            }
          } else {
            let p2 = bump(p: p1)
            let p3 = skipNl(p: p2)
            let t2 = peek(p: p3)
            produce match t2.kind {
              TkColon => {
                let tr = parseTypeExpr(p: bump(p: p3))
                produce parseMoreParams(
                  p: tr.p,
                  params: list.append(
                    item: Param(name: name, ty: tr.ty, span: t1.span),
                    onto: params,
                  ),
                )
              },
              _ => parseMoreParams(
                p: p3,
                params: list.append(
                  item: Param(name: name, ty: TEHole, span: t1.span),
                  onto: params,
                ),
              ),
            }
          }
        },
        _ => ParamsR(p: p1, params: params),
      }
    },
    _ => ParamsR(p: p0, params: params),
  }
}

function parseListLit(p: Parser, start: Span, items: List<Expr>): ExprR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkRBracket => ExprR(p: bump(p: p0), expr: EList(items: items, span: start)),
    // EOF is a terminal recovery state. `parseExpr` deliberately cannot bump
    // past it, so routing EOF through the generic separator-recovery branch
    // recursed forever while appending placeholder elements.
    TkEof => ExprR(
      p: report(
        p: p0,
        code: "E0011",
        span: t.span,
        message: "expected `]` to close list literal",
      ),
      expr: EList(items: items, span: start),
    ),
    // Host E0027: list literals have no spread form (`...` or `..`).
    TkEllipsis => {
      let pBad = report(
        p: bump(p: p0),
        code: "E0027",
        span: t.span,
        message: "list literals have no spread form",
      )
      let er = parseExpr(p: skipNl(p: pBad), minBp: 0)
      let p1 = skipNl(p: er.p)
      let t1 = peek(p: p1)
      let p2 = match t1.kind {
        TkRBracket => bump(p: p1),
        _ => p1,
      }
      produce ExprR(p: p2, expr: EList(items: items, span: start))
    },
    TkDotDot => {
      let pBad = report(
        p: bump(p: p0),
        code: "E0027",
        span: t.span,
        message: "list literals have no spread form",
      )
      let er = parseExpr(p: skipNl(p: pBad), minBp: 0)
      let p1 = skipNl(p: er.p)
      let t1 = peek(p: p1)
      let p2 = match t1.kind {
        TkRBracket => bump(p: p1),
        _ => p1,
      }
      produce ExprR(p: p2, expr: EList(items: items, span: start))
    },
    _ => {
      let er = parseExpr(p: p0, minBp: 0)
      let p1 = skipNl(p: er.p)
      let t1 = peek(p: p1)
      produce match t1.kind {
        TkComma => parseListLit(
          p: bump(p: p1),
          start: start,
          items: list.append(item: er.expr, onto: items),
        ),
        TkRBracket => ExprR(
          p: bump(p: p1),
          expr: EList(items: list.append(item: er.expr, onto: items), span: start),
        ),
        _ => {
          let pN = ensureProgress(
            before: p0,
            after: p1,
            why: "expected `,` or `]` in list literal",
          )
          produce parseListLit(
            p: pN,
            start: start,
            items: list.append(item: er.expr, onto: items),
          )
        },
      }
    },
  }
}

function parseIf(p: Parser, start: Span): ExprR {
  let entered = withDepth(p: p, span: start)
  return match entered.ok {
    No => ExprR(p: entered.p, expr: EInt(value: 0, span: start)),
    Yes => {
      let parsed = parseIfGo(p: entered.p, start: start)
      produce ExprR(p: dropDepth(p: parsed.p), expr: parsed.expr)
    },
  }
}

function parseIfGo(p: Parser, start: Span): ExprR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  // Host: if condition must be parenthesized.
  return match t.kind {
    TkLParen => {
      let cond = parseExpr(p: skipNl(p: bump(p: p0)), minBp: 0)
      let p2 = skipNl(p: cond.p)
      let t2 = peek(p: p2)
      let p3 = match t2.kind {
        TkRParen => bump(p: p2),
        _ => report(p: p2, code: "E0011", span: t2.span, message: "expected `)` after if condition"),
      }
      let thenB = parseBlockItems(p: skipNl(p: p3))
      // Host R-M2: `else` must not sit alone on the next line after `}`; do not
      // skip newlines before looking for `else` (else_own_line → E0011).
      let t4 = peek(p: thenB.p)
      produce match t4.kind {
        TkKwElse => {
          let p5 = skipNl(p: bump(p: thenB.p))
          let t5 = peek(p: p5)
          produce match t5.kind {
            TkKwIf => {
              let er = parseIf(p: bump(p: p5), start: t5.span)
              produce ExprR(
                p: er.p,
                expr: EIf(
                  cond: cond.expr,
                  thenItems: thenB.items,
                  elseItems: [er.expr],
                  span: start,
                ),
              )
            },
            TkLBrace => {
              let elseB = parseBlockItems(p: p5)
              produce ExprR(
                p: elseB.p,
                expr: EIf(
                  cond: cond.expr,
                  thenItems: thenB.items,
                  elseItems: elseB.items,
                  span: start,
                ),
              )
            },
            // Host: expected a block or `if` after `else`.
            _ => ExprR(
              p: report(
                p: p5,
                code: "E0011",
                span: t5.span,
                message: "expected a block or `if` after `else`",
              ),
              expr: EIf(
                cond: cond.expr,
                thenItems: thenB.items,
                elseItems: [],
                span: start,
              ),
            ),
          }
        },
        // Newline then `else` → leave `else` for outer parse (host E0011).
        _ => ExprR(
          p: thenB.p,
          expr: EIf(cond: cond.expr, thenItems: thenB.items, elseItems: [], span: start),
        ),
      }
    },
    _ => {
      // Recover: still parse cond + body so later errors are not cascading.
      let pBad = report(
        p: p0,
        code: "E0011",
        span: t.span,
        message: "if condition must be parenthesized",
      )
      let cond = parseExpr(p: skipNl(p: pBad), minBp: 0)
      let thenB = parseBlockItems(p: skipNl(p: cond.p))
      produce ExprR(
        p: thenB.p,
        expr: EIf(cond: cond.expr, thenItems: thenB.items, elseItems: [], span: start),
      )
    },
  }
}

function parseMatch(p: Parser, start: Span): ExprR {
  let scrut = parseExpr(p: skipNl(p: p), minBp: 0)
  let p0 = skipNl(p: scrut.p)
  let t = peek(p: p0)
  return match t.kind {
    TkLBrace => {
      let ar = parseMatchArms(p: bump(p: p0), arms: [])
      // Host: match must have at least one arm (parser-level; check also E0804).
      let armN = match list.length(of: ar.arms) {
        Ok(v) => v,
        Err(_) => 0,
      }
      if (armN == 0) {
        produce ExprR(
          p: report(
            p: ar.p,
            code: "E0011",
            span: t.span,
            message: "match must have at least one arm",
          ),
          expr: EMatch(
            scrut: scrut.expr,
            arms: ar.arms,
            span: start,
          ),
        )
      } else {
        produce ExprR(
          p: ar.p,
          expr: EMatch(
            scrut: scrut.expr,
            arms: ar.arms,
            span: start,
          ),
        )
      }
    },
    TkPipe => {
      let ar = parseBarMatchArms(p: p0, arms: [])
      produce ExprR(
        p: ar.p,
        expr: EMatch(
          scrut: scrut.expr,
          arms: ar.arms,
          span: start,
        ),
      )
    },
    _ => ExprR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected `{` or `|` after match"),
      expr: EMatch(scrut: scrut.expr, arms: [], span: start),
    ),
  }
}

type ArmsR = ArmsR(
  p: Parser,
  arms: List<MatchArm>,
)

type GuardR = GuardR(p: Parser, guard: Option<Expr>)

function parseOptionalMatchGuard(p: Parser): GuardR {
  let p0 = skipNl(p: p)
  return match peek(p: p0).kind {
    TkKwIf => {
      let start = skipNl(p: bump(p: p0))
      let guardParser = Parser(
        rest: start.rest,
        diags: start.diags,
        depth: start.depth,
        diagnoseBareLambda: No,
      )
      let parsed = parseExpr(p: guardParser, minBp: 0)
      produce GuardR(
        p: Parser(
          rest: parsed.p.rest,
          diags: parsed.p.diags,
          depth: parsed.p.depth,
          diagnoseBareLambda: p0.diagnoseBareLambda,
        ),
        guard: Some(parsed.expr),
      )
    },
    _ => GuardR(p: p0, guard: None),
  }
}

/// Parse the compact `match value | pat => body | pat => body` surface.
/// Expression parsing deliberately stops at a bare `|`, so each recursive
/// step owns exactly one arm separator and cannot consume the next arm.
function parseBarMatchArms(
  p: Parser,
  arms: List<MatchArm>,
): ArmsR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkPipe => {
      let p1 = skipNl(p: bump(p: p0))
      let armStart = peek(p: p1)
      let pr = parseArmPatterns(p: p1, pats: [])
      let guardR = parseOptionalMatchGuard(p: checkOrPatternBindings(p: pr.p, pats: pr.pats, span: armStart.span))
      let p2 = skipNl(p: guardR.p)
      let t2 = peek(p: p2)
      let p3 = match t2.kind {
        TkFatArrow => bump(p: p2),
        _ => report(p: p2, code: "E0011", span: t2.span, message: "expected `=>` in match arm"),
      }
      let body = parseExpr(p: skipNl(p: p3), minBp: 0)
      let expanded = expandArm(
        alternatives: pr.pats,
        guard: guardR.guard,
        body: body.expr,
        arms: arms,
      )
      let nextArms = expanded
      let p4 = skipNl(p: body.p)
      let t4 = peek(p: p4)
      produce match t4.kind {
        TkPipe => parseBarMatchArms(
          p: p4,
          arms: nextArms,
        ),
        _ => ArmsR(p: p4, arms: nextArms),
      }
    },
    _ => ArmsR(
      p: report(p: p0, code: "E0011", span: t.span, message: "match must have at least one arm"),
      arms: arms,
    ),
  }
}

function parseMatchArms(
  p: Parser,
  arms: List<MatchArm>,
): ArmsR {
  let armN = match list.length(of: arms) {
    Ok(v) => v,
    Err(_) => 0,
  }
  if (recoveryLimitHit(n: armN) == Yes) {
    let tStop = peek(p: p)
    return ArmsR(
      p: report(
        p: p,
        code: "E0011",
        span: tStop.span,
        message: "match-arm recovery limit exceeded (parse aborted to prevent hang)",
      ),
      arms: arms,
    )
  } else {
    let p0 = skipNl(p: p)
    let t = peek(p: p0)
    return match t.kind {
      TkRBrace => ArmsR(p: bump(p: p0), arms: arms),
      TkEof => ArmsR(
        p: report(p: p0, code: "E0011", span: t.span, message: "unclosed match"),
        arms: arms,
      ),
      _ => {
        // optional leading |
        let p1 = match t.kind {
          TkPipe => skipNl(p: bump(p: p0)),
          _ => p0,
        }
        let armStart = peek(p: p1)
        let pr = parseArmPatterns(p: p1, pats: [])
        let guardR = parseOptionalMatchGuard(p: checkOrPatternBindings(p: pr.p, pats: pr.pats, span: armStart.span))
        let p2 = skipNl(p: guardR.p)
        let t2 = peek(p: p2)
        let p3 = match t2.kind {
          TkFatArrow => bump(p: p2),
          _ => report(p: p2, code: "E0011", span: t2.span, message: "expected `=>` in match arm"),
        }
        let body = parseExpr(p: skipNl(p: p3), minBp: 0)
        let p4 = skipNl(p: body.p)
        let t4 = peek(p: p4)
        // optional comma
        let p5 = match t4.kind {
          TkComma => bump(p: p4),
          _ => p4,
        }
        // Always progress: if arm consumed nothing (e.g. stuck on junk), skip one token.
        let pN = ensureProgress(
          before: p0,
          after: p5,
          why: "expected match arm to consume tokens",
        )
        let expanded = expandArm(
          alternatives: pr.pats,
          guard: guardR.guard,
          body: body.expr,
          arms: arms,
        )
        produce parseMatchArms(
          p: pN,
          arms: expanded,
        )
      },
    }
  }
}

// ─── patterns ─────────────────────────────────────────────────────────

type PatR = PatR(p: Parser, pat: Pattern)

type ArmPatsR = ArmPatsR(p: Parser, pats: List<Pattern>)

/// R-OR-PATTERN: every alternative of an or-pattern binds the same names.
/// Alternatives become separate arms below, so this is checked here, where
/// the source arm still exists.
function checkOrPatternBindings(p: Parser, pats: List<Pattern>, span: Span): Parser {
  return match pats {
    [] => p,
    [_] => p,
    [first, ...rest] => {
      let expected = patternBinderNames(pat: first, acc: [])
      produce match inconsistentOrBinding(expected: expected, alternatives: rest) {
        None => p,
        Some(name) => report(
          p: p,
          code: "E0401",
          span: span,
          message: "or-pattern binding `" + name + "` is not bound by every alternative; all alternatives must bind the same names",
        ),
      }
    },
  }
}

function inconsistentOrBinding(expected: List<String>, alternatives: List<Pattern>): Option<String> {
  return match alternatives {
    [] => None,
    [alternative, ...rest] => {
      let actual = patternBinderNames(pat: alternative, acc: [])
      produce match firstNameMissing(names: expected, in: actual) {
        Some(name) => Some(name),
        None => match firstNameMissing(names: actual, in: expected) {
          Some(name) => Some(name),
          None => inconsistentOrBinding(expected: expected, alternatives: rest),
        },
      }
    },
  }
}

function firstNameMissing(names: List<String>, in: List<String>): Option<String> {
  return match names {
    [] => None,
    [name, ...rest] => match list.find(in: in, item: name) {
      None => Some(name),
      Some(_) => firstNameMissing(names: rest, in: in),
    },
  }
}

function patternBinderNames(pat: Pattern, acc: List<String>): List<String> {
  return match pat {
    PWild | PLitInt(value: _) | PLitStr(value: _) | PLitBool(value: _) | PLitVoid => acc,
    PResolvedCtor(resolved: _) => panic("parser cannot contain resolved code generation patterns"),
    PBind(name: name, linear: _) => if (name == "_") { produce acc } else { produce list.prepend(item: name, onto: acc) },
    PAlias(pattern: inner, name: name) => patternBinderNames(pat: inner, acc: if (name == "_") { produce acc } else { produce list.prepend(item: name, onto: acc) }),
    PCtor(name: _, args: args) => patternArgumentBinderNames(args: args, acc: acc),
    PList(items: items, rest: rest) => patternListBinderNames(items: items, acc: match rest {
      None => acc,
      Some(name) => if (name == "_") { produce acc } else { produce list.prepend(item: name, onto: acc) },
    }),
  }
}

function patternArgumentBinderNames(args: List<LabeledValue<Pattern>>, acc: List<String>): List<String> {
  return match args {
    [] => acc,
    [argument, ...rest] => patternArgumentBinderNames(args: rest, acc: patternBinderNames(pat: argument.value, acc: acc)),
  }
}

function patternListBinderNames(items: List<Pattern>, acc: List<String>): List<String> {
  return match items {
    [] => acc,
    [item, ...rest] => patternListBinderNames(items: rest, acc: patternBinderNames(pat: item, acc: acc)),
  }
}

/// An or-pattern is represented as adjacent arms with the same body. This
/// keeps one canonical Pattern representation throughout checking and codegen.
function parseArmPatterns(p: Parser, pats: List<Pattern>): ArmPatsR {
  let parsed = parsePattern(p: p)
  // Repeating an alternative in the same source arm is harmless. Keep one
  // copy so the checker does not mistake parser expansion for a redundant
  // *later arm* (`Some(n) | Some(n) => ...`).
  let nextPats = if (patternAlreadyIn(pat: parsed.pat, pats: pats) == Yes) {
    produce pats
  } else {
    produce list.append(item: parsed.pat, onto: pats)
  }
  let p1 = skipNl(p: parsed.p)
  return match peek(p: p1).kind {
    TkPipe => parseArmPatterns(p: skipNl(p: bump(p: p1)), pats: nextPats),
    _ => ArmPatsR(p: p1, pats: nextPats),
  }
}

function patternAlreadyIn(pat: Pattern, pats: List<Pattern>): Pred {
  return match pats {
    [] => No,
    [item, ...rest] => if (patternsSame(left: item, right: pat) == Yes) {
      produce Yes
    } else {
      produce patternAlreadyIn(pat: pat, pats: rest)
    },
  }
}

function patternsSame(left: Pattern, right: Pattern): Pred {
  return match left {
    PResolvedCtor(resolved: _) => panic("parser cannot contain resolved code generation patterns"),
    PWild => match right { PWild => Yes, _ => No },
    PAlias(pattern: leftPattern, name: leftName) => match right {
      PAlias(pattern: rightPattern, name: rightName) => if (leftName == rightName) {
        produce patternsSame(left: leftPattern, right: rightPattern)
      } else {
        produce No
      },
      _ => No,
    },
    PBind(name: a, linear: _) => match right {
      PBind(name: b, linear: _) => if (a == b) { produce Yes } else { produce No },
      _ => No,
    },
    PLitInt(value: a) => match right {
      PLitInt(value: b) => if (a == b) { produce Yes } else { produce No },
      _ => No,
    },
    PLitStr(value: a) => match right {
      PLitStr(value: b) => if (a == b) { produce Yes } else { produce No },
      _ => No,
    },
    PLitBool(value: a) => match right {
      PLitBool(value: b) => if (a == LitTrue) {
        produce if (b == LitTrue) { produce Yes } else { produce No }
      } else {
        produce if (b == LitTrue) { produce No } else { produce Yes }
      },
      _ => No,
    },
    PLitVoid => match right { PLitVoid => Yes, _ => No },
    PCtor(name: a, args: aa) => match right {
      PCtor(name: b, args: ba) => if (a == b) {
        produce patternArgumentsSame(left: aa, right: ba)
      } else {
        produce No
      },
      _ => No,
    },
    PList(items: ai, rest: ar) => match right {
      PList(items: bi, rest: br) => if (patternListsSame(left: ai, right: bi) == Yes) {
        produce optionNamesSame(left: ar, right: br)
      } else {
        produce No
      },
      _ => No,
    },
  }
}

function patternArgumentsSame(
  left: List<LabeledValue<Pattern>>,
  right: List<LabeledValue<Pattern>>,
): Pred {
  return match left {
    [] => match right { [] => Yes, _ => No },
    [argument, ...rest] => match right {
      [] => No,
      [other, ...others] => if (optionNamesSame(left: argument.label, right: other.label) == Yes
        && patternsSame(left: argument.value, right: other.value) == Yes) {
        produce patternArgumentsSame(left: rest, right: others)
      } else {
        produce No
      },
    },
  }
}

function patternListsSame(left: List<Pattern>, right: List<Pattern>): Pred {
  return match left {
    [] => match right { [] => Yes, _ => No },
    [a, ...ar] => match right {
      [] => No,
      [b, ...br] => if (patternsSame(left: a, right: b) == Yes) {
        produce patternListsSame(left: ar, right: br)
      } else {
        produce No
      },
    },
  }
}

function optionNamesSame(left: Option<String>, right: Option<String>): Pred {
  return match left {
    None => match right { None => Yes, Some(_) => No },
    Some(a) => match right {
      Some(b) => if (a == b) { produce Yes } else { produce No },
      None => No,
    },
  }
}

function expandArm(
  alternatives: List<Pattern>,
  guard: Option<Expr>,
  body: Expr,
  arms: List<MatchArm>,
): List<MatchArm> {
  return match alternatives {
    [] => arms,
    [alternative, ...rest] => expandArm(
      alternatives: rest,
      guard: guard,
      body: body,
      arms: list.append(item: MatchArm(pattern: alternative, guard: guard, body: body), onto: arms),
    ),
  }
}

type BlockLetR = BlockLetR(p: Parser, expr: Expr)

function parseBlockLetNamed(
  p: Parser,
  name: String,
  linear: Linearity,
  letSpan: Span,
): BlockLetR {
  let p4 = skipNl(p: p)
  let t3 = peek(p: p4)
  let tyR = match t3.kind {
    TkColon => {
      let tr = parseTypeExpr(p: bump(p: p4))
      produce TyOptR(p: tr.p, ty: Some(tr.ty))
    },
    _ => TyOptR(p: p4, ty: None),
  }
  let p5 = skipNl(p: tyR.p)
  let t4 = peek(p: p5)
  let p6 = match t4.kind {
    TkEq => bump(p: p5),
    _ => report(p: p5, code: "E0011", span: t4.span, message: "expected `=`"),
  }
  let er = parseExpr(p: skipNl(p: p6), minBp: 0)
  let p7 = ensureProgress(
    before: p6,
    after: er.p,
    why: "expected expression after `=`",
  )
  return BlockLetR(
    p: p7,
    expr: ELet(
      name: name,
      linear: linear,
      ty: tyR.ty,
      value: er.expr,
      span: letSpan,
    ),
  )
}

function parsePattern(p: Parser): PatR {
  let token = peek(p: p)
  let entered = withDepth(p: p, span: token.span)
  return match entered.ok {
    No => PatR(p: entered.p, pat: PWild),
    Yes => {
      let parsed = parsePatternPrimary(p: entered.p)
      let after = skipNl(p: parsed.p)
      let result = match peek(p: after).kind {
        TkKwAs => {
          let binderParser = skipNl(p: bump(p: after))
          let binder = peek(p: binderParser)
          produce match binder.kind {
            TkLower(name) => if (name == "_") {
              produce PatR(
                p: report(p: bump(p: binderParser), code: "E0019", span: binder.span, message: "pattern alias requires a named binding"),
                pat: parsed.pat,
              )
            } else {
              produce PatR(p: bump(p: binderParser), pat: PAlias(pattern: parsed.pat, name: name))
            },
            _ => PatR(
              p: report(p: binderParser, code: "E0011", span: binder.span, message: "expected binding name after `as`"),
              pat: parsed.pat,
            ),
          }
        },
        _ => PatR(p: after, pat: parsed.pat),
      }
      produce PatR(p: dropDepth(p: result.p), pat: result.pat)
    },
  }
}

function parsePatternPrimary(p: Parser): PatR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    // R-LINEAR: `=x` binder sigil in patterns (`Ok(=file)`).
    TkEq => {
      let p1 = skipNl(p: bump(p: p0))
      let t1 = peek(p: p1)
      produce match t1.kind {
        TkLower(name) => if (name == "_") {
          produce PatR(
            p: report(
              p: bump(p: p1),
              code: "E0011",
              span: t1.span,
              message: "linear binder cannot be `_`",
            ),
            pat: PWild,
          )
        } else {
          produce PatR(p: bump(p: p1), pat: PBind(name: name, linear: Linear))
        },
        _ => PatR(
          p: report(
            p: p1,
            code: "E0011",
            span: t1.span,
            message: "expected binder name after `=` in pattern",
          ),
          pat: PWild,
        ),
      }
    },
    TkLower(name) => if (name == "_") {
      produce PatR(p: bump(p: p0), pat: PWild)
    } else {
      produce PatR(p: bump(p: p0), pat: PBind(name: name, linear: Unrestricted))
    },
    TkUpper(name) => {
      let p1 = bump(p: p0)
      let p2 = skipNl(p: p1)
      let t2 = peek(p: p2)
      produce match t2.kind {
        TkLParen => {
          let p3 = skipNl(p: bump(p: p2))
          let t3 = peek(p: p3)
          // Host E0019: nullary ctor patterns are bare — `Free()`, not `Free()`.
          produce match t3.kind {
            TkRParen => PatR(
              p: report(
                p: bump(p: p3),
                code: "E0019",
                span: t2.span,
                message: "nullary constructor patterns are bare: write `" + name + "`, not `" + name + "()`",
              ),
              pat: PCtor(name: name, args: []),
            ),
            _ => {
              let ir = parsePatArgs(p: p3, args: [])
              produce PatR(p: ir.p, pat: PCtor(name: name, args: ir.args))
            },
          }
        },
        _ => PatR(p: p1, pat: PCtor(name: name, args: [])),
      }
    },
    TkInt(v) => PatR(p: bump(p: p0), pat: PLitInt(value: v)),
    // Host E0019: float literals are not allowed in patterns.
    TkFloat(_) => PatR(
      p: report(
        p: bump(p: p0),
        code: "E0019",
        span: t.span,
        message: "float literals are not allowed in patterns",
      ),
      pat: PWild,
    ),
    // Host E0019: negative integer patterns are not allowed.
    TkMinus => PatR(
      p: report(
        p: bump(p: p0),
        code: "E0019",
        span: t.span,
        message: "negative integer patterns are not allowed (the pattern grammar has no unary minus)",
      ),
      pat: PWild,
    ),
    TkStr(v) => PatR(p: bump(p: p0), pat: PLitStr(value: v)),
    TkKwTrue => PatR(p: bump(p: p0), pat: PLitBool(value: LitTrue)),
    TkKwFalse => PatR(p: bump(p: p0), pat: PLitBool(value: LitFalse)),
    TkKwVoid => PatR(p: bump(p: p0), pat: PLitVoid),
    TkLBracket => parseListPat(p: bump(p: p0), items: [], rest: None),
    _ => {
      // Recovery is an ownership boundary: every non-EOF error consumes the
      // offending token. Returning p0 here used to make Ok(void) and any
      // unknown pattern allocate match arms forever.
      let recovered = match t.kind {
        TkEof => p0,
        _ => bump(p: p0),
      }
      produce PatR(
        p: report(p: recovered, code: "E0011", span: t.span, message: "expected pattern"),
        pat: PWild,
      )
    },
  }
}

type PatArgsR = PatArgsR(p: Parser, args: List<LabeledValue<Pattern>>)

function parsePatArgs(p: Parser, args: List<LabeledValue<Pattern>>): PatArgsR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkRParen => PatArgsR(p: bump(p: p0), args: args),
    TkEof => PatArgsR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected `)` to close constructor pattern"),
      args: args,
    ),
    TkLower(lab) => {
      let p1 = bump(p: p0)
      let p2 = skipNl(p: p1)
      let t2 = peek(p: p2)
      // label: pat or just bind
      produce match t2.kind {
        TkColon => {
          let pr = parsePattern(p: skipNl(p: bump(p: p2)))
          let p3 = skipNl(p: pr.p)
          let t3 = peek(p: p3)
          produce match t3.kind {
            TkComma => parsePatArgs(
              p: bump(p: p3),
              args: list.append(item: LabeledValue(label: Some(lab), value: pr.pat), onto: args),
            ),
            TkRParen => PatArgsR(
              p: bump(p: p3),
              args: list.append(item: LabeledValue(label: Some(lab), value: pr.pat), onto: args),
            ),
            _ => parsePatArgs(p: p3, args: list.append(item: LabeledValue(label: Some(lab), value: pr.pat), onto: args)),
          }
        },
        TkComma => parsePatArgs(
          p: bump(p: p2),
          args: list.append(item: LabeledValue(label: None, value: PBind(name: lab, linear: Unrestricted)), onto: args),
        ),
        TkRParen => PatArgsR(
          p: bump(p: p2),
          args: list.append(item: LabeledValue(label: None, value: PBind(name: lab, linear: Unrestricted)), onto: args),
        ),
        _ => {
          let pr = parsePattern(p: p0)
          let p3 = skipNl(p: pr.p)
          let t3 = peek(p: p3)
          produce match t3.kind {
            TkComma => parsePatArgs(
              p: bump(p: p3),
              args: list.append(item: LabeledValue(label: None, value: pr.pat), onto: args),
            ),
            TkRParen => PatArgsR(
              p: bump(p: p3),
              args: list.append(item: LabeledValue(label: None, value: pr.pat), onto: args),
            ),
            _ => parsePatArgs(p: p3, args: list.append(item: LabeledValue(label: None, value: pr.pat), onto: args)),
          }
        },
      }
    },
    _ => {
      let pr = parsePattern(p: p0)
      let p3 = skipNl(p: pr.p)
      let t3 = peek(p: p3)
      produce match t3.kind {
        TkComma => parsePatArgs(
          p: bump(p: p3),
          args: list.append(item: LabeledValue(label: None, value: pr.pat), onto: args),
        ),
        TkRParen => PatArgsR(
          p: bump(p: p3),
          args: list.append(item: LabeledValue(label: None, value: pr.pat), onto: args),
        ),
        _ => parsePatArgs(p: p3, args: list.append(item: LabeledValue(label: None, value: pr.pat), onto: args)),
      }
    },
  }
}

function parseListPat(p: Parser, items: List<Pattern>, rest: Option<String>): PatR {
  let p0 = skipNl(p: p)
  let t = peek(p: p0)
  return match t.kind {
    TkRBracket => PatR(p: bump(p: p0), pat: PList(items: items, rest: rest)),
    TkEof => PatR(
      p: report(p: p0, code: "E0011", span: t.span, message: "expected `]` to close list pattern"),
      pat: PList(items: items, rest: rest),
    ),
    TkEllipsis => {
      // Host E0019: a rest pattern must be last.
      let p1 = skipNl(p: bump(p: p0))
      let t1 = peek(p: p1)
      produce match t1.kind {
        TkLower(name) => {
          let p2 = bump(p: p1)
          let p3 = skipNl(p: p2)
          let t2 = peek(p: p3)
          produce match t2.kind {
            TkRBracket => PatR(
              p: bump(p: p3),
              pat: PList(items: items, rest: Some(name)),
            ),
            TkComma => PatR(
              p: report(
                p: bump(p: p3),
                code: "E0019",
                span: t.span,
                message: "a rest pattern must be last",
              ),
              pat: PList(items: items, rest: Some(name)),
            ),
            _ => PatR(
              p: report(
                p: p3,
                code: "E0019",
                span: t.span,
                message: "a rest pattern must be last",
              ),
              pat: PList(items: items, rest: Some(name)),
            ),
          }
        },
        TkRBracket => PatR(p: bump(p: p1), pat: PList(items: items, rest: None)),
        _ => PatR(p: p1, pat: PList(items: items, rest: None)),
      }
    },
    _ => {
      // Host E0019: items after a rest are illegal (rest already set).
      if (match rest { Some(_) => true, None => false }) {
        produce PatR(
          p: report(
            p: p0,
            code: "E0019",
            span: t.span,
            message: "a rest pattern must be last",
          ),
          pat: PList(items: items, rest: rest),
        )
      } else {
        let pr = parsePattern(p: p0)
        let p1 = skipNl(p: pr.p)
        let t1 = peek(p: p1)
        produce match t1.kind {
          TkComma => parseListPat(
            p: bump(p: p1),
            items: list.append(item: pr.pat, onto: items),
            rest: rest,
          ),
          TkRBracket => PatR(
            p: bump(p: p1),
            pat: PList(items: list.append(item: pr.pat, onto: items), rest: rest),
          ),
          _ => parseListPat(
            p: p1,
            items: list.append(item: pr.pat, onto: items),
            rest: rest,
          ),
        }
      }
    },
  }
}

function isValidPipeStage(e: Expr): Pred {
  return match e {
    EVar(name: _, span: _) => Yes,
    EField(base: _, name: _, span: _) => Yes,
    ECall(callee: _, args: _, span: _) => Yes,
    // Parenthesized stages are still just expressions; host rejects `(f)`.
    _ => No,
  }
}

// ─── helpers ──────────────────────────────────────────────────────────

function skipBalanced(p: Parser, open: Int): Parser {
  if (open <= 0) {
    return p
  } else {
    let t = peek(p: p)
    return match t.kind {
      TkEof => p,
      TkLBrace => skipBalanced(p: bump(p: p), open: inc(n: open)),
      TkRBrace => skipBalanced(p: bump(p: p), open: dec(n: open)),
      _ => skipBalanced(p: bump(p: p), open: open),
    }
  }
}

function inc(n: Int): Int {
  return match n + 1 {
    Ok(v) => v,
    Err(_) => n,
  }
}

function dec(n: Int): Int {
  return match n - 1 {
    Ok(v) => v,
    Err(_) => 0,
  }
}
