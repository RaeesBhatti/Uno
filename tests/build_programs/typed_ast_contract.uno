// The production lexer/parser must retain each entry as one typed value.
import "file:../../src/lexer.uno" as lexer
import "file:../../src/parser.uno" as parser
import "file:../../src/ast.uno" as ast
import {
  type Expr,
  type Module,
  Unrestricted,
  DFunction,
  Param,
  TERecord,
  TENamed,
  type ConstructorPatternField,
  ConstructorPatternField,
  PResolvedCtor,
  PWild,
  DLet,
  EInt,
  EVar,
  ECall,
  ERecord,
  EDict,
  ETemplate,
  EField,
  EMatch,
  EBinary,
  OpGt,
  LabeledValue,
  NamedValue,
  DictionaryEntry,
  TemplateInterpolation,
  MatchArm,
  PCtor,
  PBind,
  PAlias,
} from "file:../../src/ast.uno"
import "uno:log"

type TestFailure = TestFailure(message: String)

function parsedModule(source: String): Result<Module, TestFailure> {
  let lexed = lexer.lex(source: source)
  return Ok(match lexed.diagnostics {
    [] => {
      let parsed = parser.parse(tokens: lexed.tokens)
      produce match parsed.diagnostics {
        [] => parsed.module,
        _ => try Err(TestFailure(message: "typed AST fixture has parser diagnostics")),
      }
    },
    _ => try Err(TestFailure(message: "typed AST fixture has lexer diagnostics")),
  })
}

function expression(source: String): Result<Expr, TestFailure> {
  return Ok(match (try parsedModule(source: source)).decls {
    [DLet(name: _, linear: _, ty: _, value: value, exported: _, span: _)] => value,
    _ => try Err(TestFailure(message: "typed AST fixture must parse exactly one let declaration")),
  })
}

function checks(): Result<Int, TestFailure> {
  let call = try expression(source: "let x = f(second: 2, first: 1, bare)")
  if (!match call {
    ECall(callee: EVar(name: "f", span: _), args: [
      LabeledValue(label: Some("second"), value: EInt(value: 2, span: _)),
      LabeledValue(label: Some("first"), value: EInt(value: 1, span: _)),
      LabeledValue(label: None, value: EVar(name: "bare", span: _)),
    ], span: _) => true,
    _ => false,
  }) {
    return Ok(1)
  }

  let record = try expression(source: "let x = { first: 1, second: 2 }")
  if (!match record {
    ERecord(fields: [
      NamedValue(name: "first", value: EInt(value: 1, span: _)),
      NamedValue(name: "second", value: EInt(value: 2, span: _)),
    ], span: _) => true,
    _ => false,
  }) {
    return Ok(2)
  }

  let dictionary = try expression(source: "let x = { 1: 2, 3: 4 }")
  if (!match dictionary {
    EDict(entries: [
      DictionaryEntry(key: EInt(value: 1, span: _), value: EInt(value: 2, span: _)),
      DictionaryEntry(key: EInt(value: 3, span: _), value: EInt(value: 4, span: _)),
    ], span: _) => true,
    _ => false,
  }) {
    return Ok(3)
  }

  let template = try expression(source: "let x = `before${1}middle${2}after`")
  if (!match template {
    ETemplate(tag: None, head: "before", interpolations: [
      TemplateInterpolation(value: EInt(value: 1, span: _), followingText: "middle"),
      TemplateInterpolation(value: EInt(value: 2, span: _), followingText: "after"),
    ], span: _) => true,
    _ => false,
  }) {
    return Ok(4)
  }

  let tagged = try expression(source: "let x = db.query`text`")
  if (!match tagged {
    ETemplate(tag: Some(EField(base: EVar(name: "db", span: _), name: "query", span: _)), head: "text", interpolations: [], span: _) => true,
    _ => false,
  }) {
    return Ok(5)
  }

  let matched = try expression(source: "let x = match value { Some(n) as whole if n > 0 => n, None => 0 }")
  if (!match matched {
    EMatch(scrut: EVar(name: "value", span: _), arms: [
      MatchArm(
        pattern: PAlias(pattern: PCtor(name: "Some", args: [LabeledValue(label: None, value: PBind(name: "n", linear: Unrestricted))]), name: "whole"),
        guard: Some(EBinary(op: OpGt, left: EVar(name: "n", span: _), right: EInt(value: 0, span: _), span: _)),
        body: EVar(name: "n", span: _),
      ),
      MatchArm(pattern: PCtor(name: "None", args: []), guard: None, body: EInt(value: 0, span: _)),
    ], span: _) => true,
    _ => false,
  }) {
    return Ok(6)
  }

  let labeled = try expression(source: "let x = match value { Pair(right: b, left: a) => a, Other => 0 }")
  if (!match labeled {
    EMatch(scrut: _, arms: [MatchArm(pattern: PCtor(name: "Pair", args: [
      LabeledValue(label: Some("right"), value: PBind(name: "b", linear: Unrestricted)),
      LabeledValue(label: Some("left"), value: PBind(name: "a", linear: Unrestricted)),
    ]), guard: None, body: _), _], span: _) => true,
    _ => false,
  }) {
    return Ok(7)
  }

  let typed = try parsedModule(source: "function f(value: { first: Int, second: String }): Int { return 0 }")
  if (!match typed.decls {
    [DFunction(name: "f", generics: _, params: [Param(name: "value", ty: TERecord(fields: [
      NamedValue(name: "first", value: TENamed(name: "Int", args: [], linear: Unrestricted)),
      NamedValue(name: "second", value: TENamed(name: "String", args: [], linear: Unrestricted)),
    ]), span: _)], ret: _, body: _, exported: _, isAsync: _, span: _)] => true,
    _ => false,
  }) {
    return Ok(8)
  }

  let signature = NamedValue(name: "Pair", value: [
    LabeledValue(label: Some("left"), value: TENamed(name: "Int", args: [], linear: Unrestricted)),
    LabeledValue(label: Some("right"), value: TENamed(name: "Int", args: [], linear: Unrestricted)),
  ])
  let sparse = ast.resolveConstructorPattern(
    constructor: signature,
    fields: [ConstructorPatternField(index: 1, pattern: PWild)],
  )
  if (!match sparse {
    Ok(resolved) => {
      let layout = ast.resolvedConstructorLayout(resolved: resolved)
      let fields = ast.resolvedConstructorFields(resolved: resolved)
      produce layout.name == "Pair" && layout.value == [Some("left"), Some("right")]
        && match fields { [field] => field.index == 1, _ => false }
    },
    Err(_) => false,
  }) {
    return Ok(9)
  }
  let rewritten = match sparse {
    Ok(resolved) => ast.mapResolvedConstructorFields(
      resolved: resolved,
      transform: (field: ConstructorPatternField) => if (field.index == 1) {
        produce PBind(name: "rewritten", linear: Unrestricted)
      } else {
        produce PBind(name: "unexpected source index", linear: Unrestricted)
      },
    ),
    Err(_) => try Err(TestFailure(message: "sparse pattern did not resolve")),
  }
  if (!match rewritten {
    PResolvedCtor(resolved) => {
      let layout = ast.resolvedConstructorLayout(resolved: resolved)
      let fields = ast.resolvedConstructorFields(resolved: resolved)
      produce layout.name == "Pair" && layout.value == [Some("left"), Some("right")]
        && match fields {
          [ConstructorPatternField(index: 1, pattern: PBind(name: "rewritten", linear: Unrestricted))] => true,
          _ => false,
        }
    },
    _ => false,
  }) {
    return Ok(12)
  }
  let outside = ast.resolveConstructorPattern(
    constructor: signature,
    fields: [ConstructorPatternField(index: 2, pattern: PWild)],
  )
  if (!match outside {
    Err(error) => error.message == "constructor pattern field index is outside its declared layout",
    Ok(_) => false,
  }) {
    return Ok(10)
  }
  let duplicate = ast.resolveConstructorPattern(
    constructor: signature,
    fields: [ConstructorPatternField(index: 0, pattern: PWild), ConstructorPatternField(index: 0, pattern: PWild)],
  )
  if (!match duplicate {
    Err(error) => error.message == "constructor pattern fields must have unique ascending layout indices",
    Ok(_) => false,
  }) {
    return Ok(11)
  }
  return Ok(0)
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}
