// Token kinds for the self-hosted lexer (spec §2).

import { type Span } from "file:./diag.uno"

export type TokenKind =
  | TkLower(String)
  | TkUpper(String)
  | TkKwLet
  | TkKwFunction
  | TkKwType
  | TkKwExport
  | TkKwImport
  | TkKwAs
  | TkKwIf
  | TkKwElse
  | TkKwMatch
  | TkKwReturn
  | TkKwProduce
  | TkKwAsync
  | TkKwAwait
  | TkKwTry
  | TkKwExtern
  | TkKwTest
  | TkKwPanic
  | TkKwInspect
  | TkKwTrue
  | TkKwFalse
  | TkKwVoid
  | TkKwPrivate
  | TkInt(Int)
  /// Lexeme text (e.g. `"3.14"`) — keep digits so emit can parse without silent 0.0.
  | TkFloat(String)
  | TkStr(String)
  /// Template parts (§2.3): `` `head${e}mid${e}tail` `` / `` `complete` ``.
  | TkTemplateHead(String)
  | TkTemplateMiddle(String)
  | TkTemplateTail(String)
  | TkTemplateComplete(String)
  | TkLParen
  | TkRParen
  | TkLBracket
  | TkRBracket
  | TkLBrace
  | TkRBrace
  | TkComma
  | TkColon
  | TkDot
  | TkDotDot
  | TkEllipsis
  | TkQuestion
  | TkQuestionDot
  | TkQuestionQuestion
  | TkPipe
  | TkPipeGt
  | TkPipeQGt
  | TkPipePipe
  | TkPlus
  | TkMinus
  | TkStar
  | TkSlash
  | TkPercent
  | TkEqEq
  | TkBangEq
  | TkLt
  | TkLtEq
  | TkGt
  | TkGtEq
  | TkEq
  | TkFatArrow
  | TkAmpAmp
  | TkBang
  | TkNewline
  | TkEof

export type Token = Token(kind: TokenKind, span: Span)

export function isKeyword(name: String): Option<TokenKind> {
  if (name == "let") {
    return Some(TkKwLet)
  } else if (name == "function") {
    return Some(TkKwFunction)
  } else if (name == "type") {
    return Some(TkKwType)
  } else if (name == "export") {
    return Some(TkKwExport)
  } else if (name == "import") {
    return Some(TkKwImport)
  } else if (name == "as") {
    return Some(TkKwAs)
  } else if (name == "if") {
    return Some(TkKwIf)
  } else if (name == "else") {
    return Some(TkKwElse)
  } else if (name == "match") {
    return Some(TkKwMatch)
  } else if (name == "return") {
    return Some(TkKwReturn)
  } else if (name == "produce") {
    return Some(TkKwProduce)
  } else if (name == "async") {
    return Some(TkKwAsync)
  } else if (name == "await") {
    return Some(TkKwAwait)
  } else if (name == "try") {
    return Some(TkKwTry)
  } else if (name == "extern") {
    return Some(TkKwExtern)
  } else if (name == "test") {
    return Some(TkKwTest)
  } else if (name == "panic") {
    return Some(TkKwPanic)
  } else if (name == "inspect") {
    return Some(TkKwInspect)
  } else if (name == "true") {
    return Some(TkKwTrue)
  } else if (name == "false") {
    return Some(TkKwFalse)
  } else if (name == "void") {
    return Some(TkKwVoid)
  } else if (name == "private") {
    return Some(TkKwPrivate)
  } else {
    return None
  }
}
