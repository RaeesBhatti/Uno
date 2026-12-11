// Lexer — self-hosted Uno compiler (spec §2).

import "uno:string"
import "uno:list"
import "uno:float"
import "uno:int"
import "file:./diag.uno" as diag
import { type Span, type Diagnostic } from "file:./diag.uno"
import "file:./util.uno" as util
import { type Pred } from "file:./util.uno"
import "file:./jsx.uno" as jsx
import { Expanded, ExpandFailed } from "file:./jsx.uno"
import { Yes, No } from "file:./util.uno"
import "file:./token.uno" as token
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

export type LexResult = LexResult(
  tokens: List<Token>,
  diagnostics: List<Diagnostic>,
)

// Token scanners return to this bounded trampoline instead of recursively
// retaining one native frame per token in the source file. A chunk still uses
// ordinary direct Uno calls, but every 256 token transitions it unwinds before
// continuing. Long compiler modules therefore cannot exhaust the native stack.
type LexStep =
  | LexDone(result: LexResult)
  | LexContinue(pos: Int, tokens: List<Token>, diagnostics: List<Diagnostic>)

export function lex(source: String): LexResult {
  return match jsx.expand(source: source) {
    ExpandFailed(at: at, message: message) => LexResult(
      tokens: [Token(kind: TkEof, span: diag.span(start: at, end: at))],
      diagnostics: [diag.error(code: "E0011", span: diag.span(start: at, end: at), message: message)],
    ),
    Expanded(source: expanded) => lexExpanded(source: expanded),
  }
}

function lexExpanded(source: String): LexResult {
  // Shebang (#!...) on line 1 is ignored so scripts can use:
  //   #!/usr/bin/env uno
  // like node shebangs on .js files.
  let contentStart = if (util.charAt(s: source, i: 0) == "\u{FEFF}") { produce 1 } else { produce 0 }
  let start = skipShebang(source: source, pos: contentStart)
  // Tokens are prepended (O(1) stack) then reversed so append never deep-recurses.
  let raw = lexChunks(source: source, pos: start, tokens: [], diags: [])
  return LexResult(
    tokens: list.reverse(of: raw.tokens),
    diagnostics: list.reverse(of: raw.diagnostics),
  )
}

function lexChunks(
  source: String,
  pos: Int,
  tokens: List<Token>,
  diags: List<Diagnostic>,
): LexResult {
  return match lexChunk(source: source, pos: pos, tokens: tokens, diags: diags, fuel: 256) {
    LexDone(result: result) => result,
    LexContinue(pos: next, tokens: nextTokens, diagnostics: nextDiags) => lexChunks(
      source: source,
      pos: next,
      tokens: nextTokens,
      diags: nextDiags,
    ),
  }
}

/// If `source` begins with `#!`, return the index just after the first newline
/// (or EOF). Otherwise return `pos` unchanged.
function skipShebang(source: String, pos: Int): Int {
  let n = string.length(of: source)
  if (inc(p: pos) < n
    && util.charAt(s: source, i: pos) == "#"
    && util.charAt(s: source, i: match pos + 1 {
      Ok(v) => v,
      Err(_) => pos,
    }) == "!") {
    let after = skipLine(source: source, pos: pos)
    // Consume the newline so it does not become a module-level token.
    if (after < n && util.charAt(s: source, i: after) == "\n") {
      return inc(p: after)
    } else if (after < n && util.charAt(s: source, i: after) == "\u{D}"
      && util.charAt(s: source, i: inc(p: after)) == "\n") {
      return inc(p: inc(p: after))
    } else {
      return after
    }
  } else {
    return pos
  }
}

function lexChunk(
  source: String,
  pos: Int,
  tokens: List<Token>,
  diags: List<Diagnostic>,
  fuel: Int,
): LexStep {
  let n = string.length(of: source)
  if (!(pos < n)) {
    let tok = Token(kind: TkEof, span: diag.span(start: pos, end: pos))
    return LexDone(result: LexResult(
      tokens: list.prepend(item: tok, onto: tokens),
      diagnostics: diags,
    ))
  } else {
    let ch = util.charAt(s: source, i: pos)
    if (util.isWhitespace(ch) == Yes) {
      return continueLex(source: source, pos: inc(p: pos), tokens: tokens, diags: diags, fuel: fuel)
    } else if (ch == "\n" || (ch == "\u{D}" && util.charAt(s: source, i: inc(p: pos)) == "\n")) {
      let end = if (ch == "\u{D}") { produce inc(p: inc(p: pos)) } else { produce inc(p: pos) }
      let tok = Token(kind: TkNewline, span: diag.span(start: pos, end: end))
      return continueLex(
        source: source,
        pos: end,
        tokens: list.prepend(item: tok, onto: tokens),
        diags: diags,
        fuel: fuel,
      )
    } else if (ch == "/" && util.charAt(s: source, i: inc(p: pos)) == "/") {
      return continueLex(
        source: source,
        pos: skipLine(source: source, pos: pos),
        tokens: tokens,
        diags: diags,
        fuel: fuel,
      )
    } else if (ch == "/" && util.charAt(s: source, i: inc(p: pos)) == "*") {
      // Host E0008: block comments are not supported.
      return lexBlockCommentRejected(
        source: source,
        start: pos,
        tokens: tokens,
        diags: diags,
        fuel: fuel,
      )
    } else if (ch == "_") {
      // Bare `_` is the wildcard token; `_foo` / `_rm` is E0010 (not an ident).
      return lexUnderscore(
        source: source,
        start: pos,
        tokens: tokens,
        diags: diags,
        fuel: fuel,
      )
    } else if (util.isAlpha(ch) == Yes) {
      return lexIdent(
        source: source,
        start: pos,
        pos: pos,
        tokens: tokens,
        diags: diags,
        fuel: fuel,
      )
    } else if (util.isDigit(ch) == Yes) {
      return lexNumber(
        source: source,
        start: pos,
        pos: pos,
        tokens: tokens,
        diags: diags,
        fuel: fuel,
      )
    } else if (ch == "\"") {
      let bodyStart = inc(p: pos)
      return lexString(
        source: source,
        start: pos,
        pos: bodyStart,
        segmentStart: bodyStart,
        acc: "",
        tokens: tokens,
        diags: diags,
        fuel: fuel,
      )
    } else if (ch == "`") {
      return lexTemplate(
        source: source,
        start: pos,
        pos: inc(p: pos),
        acc: "",
        tokens: tokens,
        diags: diags,
        isHead: Yes,
        fuel: fuel,
      )
    } else {
      return lexPunct(source: source, pos: pos, tokens: tokens, diags: diags, fuel: fuel)
    }
  }
}

function continueLex(
  source: String,
  pos: Int,
  tokens: List<Token>,
  diags: List<Diagnostic>,
  fuel: Int,
): LexStep {
  if (fuel <= 1) {
    return LexContinue(pos: pos, tokens: tokens, diagnostics: diags)
  } else {
    return lexChunk(
      source: source,
      pos: pos,
      tokens: tokens,
      diags: diags,
      fuel: match fuel - 1 {
        Ok(value) => value,
        Err(_) => 1,
      },
    )
  }
}

function inc(p: Int): Int {
  return match p + 1 {
    Ok(v) => v,
    Err(_) => p,
  }
}

function skipLine(source: String, pos: Int): Int {
  return skipLineGo(source: source, pos: pos, n: string.length(of: source))
}

function skipLineGo(source: String, pos: Int, n: Int): Int {
  if (!(pos < n)) {
    return pos
  }
  let ch = util.charAt(s: source, i: pos)
  if (ch == "\n" || (ch == "\u{D}" && util.charAt(s: source, i: inc(p: pos)) == "\n")) {
    return pos
  } else {
    return skipLineGo(source: source, pos: inc(p: pos), n: n)
  }
}

/// Host E0008: consume `/* … */` (or to EOF) and report; no tokens emitted.
function lexBlockCommentRejected(
  source: String,
  start: Int,
  tokens: List<Token>,
  diags: List<Diagnostic>,
  fuel: Int,
): LexStep {
  let n = string.length(of: source)
  let end = findBlockCommentEnd(source: source, pos: inc(p: inc(p: start)), n: n)
  let d = diag.error(
    code: "E0008",
    span: diag.span(start: start, end: end),
    message: "block comments are not supported",
  )
  return continueLex(
    source: source,
    pos: end,
    tokens: tokens,
    diags: list.prepend(item: d, onto: diags),
    fuel: fuel,
  )
}

function findBlockCommentEnd(source: String, pos: Int, n: Int): Int {
  if (!(pos < n)) {
    return n
  } else if (
    util.charAt(s: source, i: pos) == "*"
    && inc(p: pos) < n
    && util.charAt(s: source, i: inc(p: pos)) == "/"
  ) {
    return inc(p: inc(p: pos))
  } else {
    return findBlockCommentEnd(source: source, pos: inc(p: pos), n: n)
  }
}

/// Host parity: `_` alone is wildcard (TkLower("_")); `_ident` is E0010 and
/// not emitted as a live token. Mid-ident `_` (snake_case) is also E0010.
function lexUnderscore(
  source: String,
  start: Int,
  tokens: List<Token>,
  diags: List<Diagnostic>,
  fuel: Int,
): LexStep {
  let n = string.length(of: source)
  let after = inc(p: start)
  if (after < n && util.isIdentContinue(ch: util.charAt(s: source, i: after)) == Yes) {
    // Consume the whole illegal run (`_rm`, `__x`) then report E0010.
    let end = consumeIdentRun(source: source, pos: after)
    let text = string.slice(of: source, from: start, to: end)
    let d = diag.errorHint(
      code: "E0010",
      span: diag.span(start: start, end: end),
      message: "`_` cannot start an identifier: `" + text + "`",
      hint: "`_` stands alone only as the wildcard pattern (§4.5)",
    )
    return continueLex(
      source: source,
      pos: end,
      tokens: tokens,
      diags: list.prepend(item: d, onto: diags),
      fuel: fuel,
    )
  } else {
    // Bare `_` → lowercase ident so parser can treat `let _` / patterns as wild.
    let tok = Token(kind: TkLower("_"), span: diag.span(start: start, end: after))
    return continueLex(
      source: source,
      pos: after,
      tokens: list.prepend(item: tok, onto: tokens),
      diags: diags,
      fuel: fuel,
    )
  }
}

function consumeIdentRun(source: String, pos: Int): Int {
  let n = string.length(of: source)
  if (!(pos < n)) {
    return pos
  } else if (util.isIdentContinue(ch: util.charAt(s: source, i: pos)) == Yes) {
    return consumeIdentRun(source: source, pos: inc(p: pos))
  } else {
    return pos
  }
}

function scanIdentAlnum(source: String, pos: Int, n: Int): Int {
  if (!(pos < n)) {
    return pos
  }
  let b = string.firstUtf8Byte(of: util.charAt(s: source, i: pos))
  if ((b >= 97 && b <= 122) || (b >= 65 && b <= 90) || (b >= 48 && b <= 57)) {
    return scanIdentAlnum(source: source, pos: inc(p: pos), n: n)
  } else {
    return pos
  }
}

function lexIdent(
  source: String,
  start: Int,
  pos: Int,
  tokens: List<Token>,
  diags: List<Diagnostic>,
  fuel: Int,
): LexStep {
  let n = string.length(of: source)
  let endPos = scanIdentAlnum(source: source, pos: pos, n: n)
  if (endPos < n && util.charAt(s: source, i: endPos) == "_") {
    // snake_case & friends: `_` is not an identifier character (host E0010).
    let end = consumeIdentRun(source: source, pos: endPos)
    let text = string.slice(of: source, from: start, to: end)
    let d = diag.errorHint(
      code: "E0010",
      span: diag.span(start: start, end: end),
      message: "`_` is not allowed in identifiers: `" + text + "`",
      hint: "use camelCase identifiers (e.g. `myName`)",
    )
    return continueLex(
      source: source,
      pos: end,
      tokens: tokens,
      diags: list.prepend(item: d, onto: diags),
      fuel: fuel,
    )
  } else {
    // A lexer transition must either advance or terminate. Keep this guard at
    // the boundary even though the branches above should make it unreachable:
    // a corrupted bootstrap compiler once mis-associated `pos < n && pred`,
    // emitted empty identifiers, and recursively re-entered at the same byte.
    if (endPos <= start) {
      let d = diag.error(
        code: "E0001",
        span: diag.span(start: start, end: start),
        message: "internal lexer error: identifier scan made no progress",
      )
      return LexDone(result: LexResult(
        tokens: tokens,
        diagnostics: list.prepend(item: d, onto: diags),
      ))
    } else {
      let name = string.slice(of: source, from: start, to: endPos)
      let kind = match token.isKeyword(name: name) {
        Some(k) => k,
        None => if (util.isUpperIdent(name: name) == Yes) {
          produce TkUpper(name)
        } else {
          produce TkLower(name)
        },
      }
      let tok = Token(kind: kind, span: diag.span(start: start, end: endPos))
      return continueLex(
        source: source,
        pos: endPos,
        tokens: list.prepend(item: tok, onto: tokens),
        diags: diags,
        fuel: fuel,
      )
    }
  }
}

function lexNumber(
  source: String,
  start: Int,
  pos: Int,
  tokens: List<Token>,
  diags: List<Diagnostic>,
  fuel: Int,
): LexStep {
  let n = string.length(of: source)
  // Hex: 0x / 0X
  if (pos < n && util.charAt(s: source, i: pos) == "0") {
    let p1 = inc(p: pos)
    if (p1 < n) {
      let x = util.charAt(s: source, i: p1)
      if (x == "x" || x == "X") {
        return lexHex(
          source: source,
          start: start,
          pos: inc(p: p1),
          tokens: tokens,
          diags: diags,
          digits: 0,
          prevDigit: No,
          fuel: fuel,
        )
      } else {
        return lexDigitRun(
          source: source,
          start: start,
          pos: pos,
          tokens: tokens,
          diags: diags,
          prevDigit: No,
          isFloat: No,
          fuel: fuel,
        )
      }
    } else {
      return lexDigitRun(
        source: source,
        start: start,
        pos: pos,
        tokens: tokens,
        diags: diags,
        prevDigit: No,
        isFloat: No,
        fuel: fuel,
      )
    }
  } else {
    return lexDigitRun(
      source: source,
      start: start,
      pos: pos,
      tokens: tokens,
      diags: diags,
      prevDigit: No,
      isFloat: No,
      fuel: fuel,
    )
  }
}

/// Hex body after `0x`. Underscores allowed only between hex digits.
function lexHex(
  source: String,
  start: Int,
  pos: Int,
  tokens: List<Token>,
  diags: List<Diagnostic>,
  digits: Int,
  prevDigit: Pred,
  fuel: Int,
): LexStep {
  let n = string.length(of: source)
  if (!(pos < n)) {
    return finishHex(
      source: source,
      start: start,
      pos: pos,
      tokens: tokens,
      diags: diags,
      digits: digits,
      fuel: fuel,
    )
  } else {
    let ch = util.charAt(s: source, i: pos)
    if (util.isHex(ch) == Yes) {
      return lexHex(
        source: source,
        start: start,
        pos: inc(p: pos),
        tokens: tokens,
        diags: diags,
        digits: match digits + 1 {
          Ok(v) => v,
          Err(_) => digits,
        },
        prevDigit: Yes,
        fuel: fuel,
      )
    } else if (ch == "_") {
      let nextPos = inc(p: pos)
      let nextOk = if (nextPos < n
        && util.isHex(ch: util.charAt(s: source, i: nextPos)) == Yes) {
        produce Yes
      } else {
        produce No
      }
      let d2 = if (prevDigit == Yes && nextOk == Yes) {
        produce diags
      } else {
        produce list.prepend(
          item: diag.error(
            code: "E0006",
            span: diag.span(start: pos, end: nextPos),
            message: "underscores in numeric literals must sit between digits",
          ),
          onto: diags,
        )
      }
      return lexHex(
        source: source,
        start: start,
        pos: nextPos,
        tokens: tokens,
        diags: d2,
        digits: digits,
        prevDigit: No,
        fuel: fuel,
      )
    } else {
      return finishHex(
        source: source,
        start: start,
        pos: pos,
        tokens: tokens,
        diags: diags,
        digits: digits,
        fuel: fuel,
      )
    }
  }
}

function finishHex(
  source: String,
  start: Int,
  pos: Int,
  tokens: List<Token>,
  diags: List<Diagnostic>,
  digits: Int,
  fuel: Int,
): LexStep {
  if (digits == 0) {
    let d = diag.error(
      code: "E0006",
      span: diag.span(start: start, end: pos),
      message: "hex literal needs at least one digit after `0x`",
    )
    return continueLex(
      source: source,
      pos: pos,
      tokens: tokens,
      diags: list.prepend(item: d, onto: diags),
      fuel: fuel,
    )
  } else {
    let text = string.slice(of: source, from: start, to: pos)
    let cleaned = stripUnderscores(s: text, i: 0, acc: "")
    // Drop leading 0x/0X for parse; util.parseIntDecimal is decimal-only —
    // keep lexeme as Int via hex digit fold.
    let value = parseHexValue(s: cleaned, i: 2, acc: 0)
    let tok = Token(kind: TkInt(value), span: diag.span(start: start, end: pos))
    return continueLex(
      source: source,
      pos: pos,
      tokens: list.prepend(item: tok, onto: tokens),
      diags: diags,
      fuel: fuel,
    )
  }
}

function parseHexValue(s: String, i: Int, acc: Int): Int {
  let n = string.length(of: s)
  if (!(i < n)) {
    return acc
  } else {
    let ch = util.charAt(s: s, i: i)
    let dig = hexDigit(ch: ch)
    let acc2 = match acc * 16 {
      Ok(v) => match v + dig {
        Ok(w) => w,
        Err(_) => acc,
      },
      Err(_) => acc,
    }
    return parseHexValue(s: s, i: inc(p: i), acc: acc2)
  }
}

function hexDigit(ch: String): Int {
  if (ch == "0") {
    return 0
  } else if (ch == "1") {
    return 1
  } else if (ch == "2") {
    return 2
  } else if (ch == "3") {
    return 3
  } else if (ch == "4") {
    return 4
  } else if (ch == "5") {
    return 5
  } else if (ch == "6") {
    return 6
  } else if (ch == "7") {
    return 7
  } else if (ch == "8") {
    return 8
  } else if (ch == "9") {
    return 9
  } else if (ch == "a" || ch == "A") {
    return 10
  } else if (ch == "b" || ch == "B") {
    return 11
  } else if (ch == "c" || ch == "C") {
    return 12
  } else if (ch == "d" || ch == "D") {
    return 13
  } else if (ch == "e" || ch == "E") {
    return 14
  } else if (ch == "f" || ch == "F") {
    return 15
  } else {
    return 0
  }
}

function stripUnderscores(s: String, i: Int, acc: String): String {
  let n = string.length(of: s)
  if (!(i < n)) {
    return acc
  } else {
    let ch = util.charAt(s: s, i: i)
    let acc2 = if (ch == "_") {
      produce acc
    } else {
      produce acc + ch
    }
    return stripUnderscores(s: s, i: inc(p: i), acc: acc2)
  }
}

/// Decimal / float digit run. `_` only between digits. Then optional `.digits`
/// and `e[+-]?digits`.
function lexDigitRun(
  source: String,
  start: Int,
  pos: Int,
  tokens: List<Token>,
  diags: List<Diagnostic>,
  prevDigit: Pred,
  isFloat: Pred,
  fuel: Int,
): LexStep {
  let n = string.length(of: source)
  if (pos < n && util.isDigit(ch: util.charAt(s: source, i: pos)) == Yes) {
    return lexDigitRun(
      source: source,
      start: start,
      pos: inc(p: pos),
      tokens: tokens,
      diags: diags,
      prevDigit: Yes,
      isFloat: isFloat,
      fuel: fuel,
    )
  } else if (pos < n && util.charAt(s: source, i: pos) == "_") {
    let nextPos = inc(p: pos)
    let nextOk = if (nextPos < n
      && util.isDigit(ch: util.charAt(s: source, i: nextPos)) == Yes) {
      produce Yes
    } else {
      produce No
    }
    let d2 = if (prevDigit == Yes && nextOk == Yes) {
      produce diags
    } else {
      produce list.prepend(
        item: diag.error(
          code: "E0006",
          span: diag.span(start: pos, end: nextPos),
          message: "underscores in numeric literals must sit between digits",
        ),
        onto: diags,
      )
    }
    return lexDigitRun(
      source: source,
      start: start,
      pos: nextPos,
      tokens: tokens,
      diags: d2,
      prevDigit: No,
      isFloat: isFloat,
      fuel: fuel,
    )
  } else if (pos < n && util.charAt(s: source, i: pos) == "." && isFloat == No) {
    let next = util.charAt(s: source, i: inc(p: pos))
    if (util.isDigit(ch: next) == Yes) {
      return lexDigitRun(
        source: source,
        start: start,
        pos: inc(p: pos),
        tokens: tokens,
        diags: diags,
        prevDigit: No,
        isFloat: Yes,
        fuel: fuel,
      )
    } else {
      return finishNumber(
        source: source,
        start: start,
        pos: pos,
        tokens: tokens,
        diags: diags,
        isFloat: isFloat,
        fuel: fuel,
      )
    }
  } else if (pos < n) {
    let ch = util.charAt(s: source, i: pos)
    if ((ch == "e" || ch == "E") && isFloat == No) {
      // Exponent: e[+/-]?digits — only when digits follow.
      let p1 = inc(p: pos)
      let signSkip = if (p1 < n) {
        let s = util.charAt(s: source, i: p1)
        produce if (s == "+" || s == "-") {
          produce inc(p: p1)
        } else {
          produce p1
        }
      } else {
        produce p1
      }
      if (signSkip < n
        && util.isDigit(ch: util.charAt(s: source, i: signSkip)) == Yes) {
        return lexDigitRun(
          source: source,
          start: start,
          pos: signSkip,
          tokens: tokens,
          diags: diags,
          prevDigit: No,
          isFloat: Yes,
          fuel: fuel,
        )
      } else {
        return finishNumber(
          source: source,
          start: start,
          pos: pos,
          tokens: tokens,
          diags: diags,
          isFloat: isFloat,
          fuel: fuel,
        )
      }
    } else if ((ch == "e" || ch == "E") && isFloat == Yes) {
      let p1 = inc(p: pos)
      let signSkip = if (p1 < n) {
        let s = util.charAt(s: source, i: p1)
        produce if (s == "+" || s == "-") {
          produce inc(p: p1)
        } else {
          produce p1
        }
      } else {
        produce p1
      }
      if (signSkip < n
        && util.isDigit(ch: util.charAt(s: source, i: signSkip)) == Yes) {
        return lexDigitRun(
          source: source,
          start: start,
          pos: signSkip,
          tokens: tokens,
          diags: diags,
          prevDigit: No,
          isFloat: Yes,
          fuel: fuel,
        )
      } else {
        return finishNumber(
          source: source,
          start: start,
          pos: pos,
          tokens: tokens,
          diags: diags,
          isFloat: isFloat,
          fuel: fuel,
        )
      }
    } else {
      return finishNumber(
        source: source,
        start: start,
        pos: pos,
        tokens: tokens,
        diags: diags,
        isFloat: isFloat,
        fuel: fuel,
      )
    }
  } else {
    return finishNumber(
      source: source,
      start: start,
      pos: pos,
      tokens: tokens,
      diags: diags,
      isFloat: isFloat,
      fuel: fuel,
    )
  }
}

function finishNumber(
  source: String,
  start: Int,
  pos: Int,
  tokens: List<Token>,
  diags: List<Diagnostic>,
  isFloat: Pred,
  fuel: Int,
): LexStep {
  let text = string.slice(of: source, from: start, to: pos)
  let cleaned = stripUnderscores(s: text, i: 0, acc: "")
  if (isFloat == Yes) {
    let tok = Token(
      kind: TkFloat(cleaned),
      span: diag.span(start: start, end: pos),
    )
    let finite = match float.parseFiniteDecimal(
      source: cleaned,
      from: 0,
      to: string.utf8ByteLength(of: cleaned),
    ) {
      Some(_) => Yes,
      None => No,
    }
    let d2 = if (finite == Yes) {
      produce diags
    } else {
      produce list.prepend(
        item: diag.error(
          code: "E0007",
          span: diag.span(start: start, end: pos),
          message: "Float literal `" + text + "` rounds to a non-finite value",
        ),
        onto: diags,
      )
    }
    return continueLex(
      source: source,
      pos: pos,
      tokens: list.prepend(item: tok, onto: tokens),
      diags: d2,
      fuel: fuel,
    )
  } else {
    // Host E0006: leading zeros ban (`0755`); `0` alone is fine.
    if (hasLeadingZero(s: cleaned) == Yes) {
      let d = diag.errorHint(
        code: "E0006",
        span: diag.span(start: start, end: pos),
        message: "leading zeros are not allowed in numeric literals: `" + text + "`",
        hint: "Uno has no octal literals; use decimal or hex (§2.3)",
      )
      return continueLex(
        source: source,
        pos: pos,
        tokens: tokens,
        diags: list.prepend(item: d, onto: diags),
        fuel: fuel,
      )
    } else {
      // Host E0005: Int must fit ±(2^53 − 1). Digit-string compare avoids
      // silent wrap in parseIntDecimal.
      if (intLiteralOutOfSafeRange(s: cleaned) == Yes) {
        let d = diag.error(
          code: "E0005",
          span: diag.span(start: start, end: pos),
          message: "Int literal `" + text + "` is outside ±(2^53 − 1) (§3.1)",
        )
        return continueLex(
          source: source,
          pos: pos,
          tokens: tokens,
          diags: list.prepend(item: d, onto: diags),
          fuel: fuel,
        )
      } else {
        let kind = match util.parseIntDecimal(s: cleaned) {
          Ok(v) => TkInt(v),
          Err(_) => TkInt(0),
        }
        let tok = Token(kind: kind, span: diag.span(start: start, end: pos))
        return continueLex(
          source: source,
          pos: pos,
          tokens: list.prepend(item: tok, onto: tokens),
          diags: diags,
          fuel: fuel,
        )
      }
    }
  }
}

/// `0` alone ok; `0…` with more digits (before any `.`/`e`) is leading-zero.
function hasLeadingZero(s: String): Pred {
  let n = string.length(of: s)
  if (n >= 2 && util.charAt(s: s, i: 0) == "0"
    && util.isDigit(ch: util.charAt(s: s, i: 1)) == Yes) {
    return Yes
  } else {
    return No
  }
}

/// True if decimal digit string (no sign, no `_`) exceeds 9007199254740991.
function intLiteralOutOfSafeRange(s: String): Pred {
  let max = "9007199254740991"
  let n = string.length(of: s)
  let m = string.length(of: max)
  if (n > m) {
    return Yes
  } else if (n < m) {
    return No
  } else {
    return digitStrGreater(a: s, b: max, i: 0)
  }
}

function digitStrGreater(a: String, b: String, i: Int): Pred {
  let n = string.length(of: a)
  if (!(i < n)) {
    return No
  } else {
    let da = digitValue(ch: util.charAt(s: a, i: i))
    let db = digitValue(ch: util.charAt(s: b, i: i))
    if (da > db) {
      return Yes
    } else if (da < db) {
      return No
    } else {
      return digitStrGreater(a: a, b: b, i: inc(p: i))
    }
  }
}

function digitValue(ch: String): Int {
  if (ch == "0") {
    return 0
  } else if (ch == "1") {
    return 1
  } else if (ch == "2") {
    return 2
  } else if (ch == "3") {
    return 3
  } else if (ch == "4") {
    return 4
  } else if (ch == "5") {
    return 5
  } else if (ch == "6") {
    return 6
  } else if (ch == "7") {
    return 7
  } else if (ch == "8") {
    return 8
  } else if (ch == "9") {
    return 9
  } else {
    return 0
  }
}

function lexString(
  source: String,
  start: Int,
  pos: Int,
  segmentStart: Int,
  acc: String,
  tokens: List<Token>,
  diags: List<Diagnostic>,
  fuel: Int,
): LexStep {
  let n = string.length(of: source)
  if (!(pos < n)) {
    let d = diag.error(code: "E0002", span: diag.span(start: start, end: pos), message: "unterminated string")
    return LexDone(result: LexResult(
      tokens: tokens,
      diagnostics: list.prepend(item: d, onto: diags),
    ))
  } else {
    let ch = util.charAt(s: source, i: pos)
    if (ch == "\"") {
      let value = acc + string.slice(of: source, from: segmentStart, to: pos)
      let tok = Token(kind: TkStr(value), span: diag.span(start: start, end: inc(p: pos)))
      return continueLex(
        source: source,
        pos: inc(p: pos),
        tokens: list.prepend(item: tok, onto: tokens),
        diags: diags,
        fuel: fuel,
      )
    } else if (ch == "\n") {
      let d = diag.error(
        code: "E0002",
        span: diag.span(start: start, end: pos),
        message: "unterminated string",
      )
      return LexDone(result: LexResult(
        tokens: tokens,
        diagnostics: list.prepend(item: d, onto: diags),
      ))
    } else if (ch == "\u{D}") {
      let d = diag.errorHint(
        code: "E0001",
        span: diag.span(start: pos, end: inc(p: pos)),
        message: "raw carriage return in string literal",
        hint: "use `\\u{D}` to spell a literal carriage return",
      )
      return lexString(
        source: source,
        start: start,
        pos: inc(p: pos),
        segmentStart: segmentStart,
        acc: acc,
        tokens: tokens,
        diags: list.prepend(item: d, onto: diags),
        fuel: fuel,
      )
    } else if (ch != "\\") {
      return lexString(
        source: source,
        start: start,
        pos: inc(p: pos),
        segmentStart: segmentStart,
        acc: acc,
        tokens: tokens,
        diags: diags,
        fuel: fuel,
      )
    } else {
      let escPos = inc(p: pos)
      if (!(escPos < n)) {
        let d = diag.error(
          code: "E0002",
          span: diag.span(start: start, end: pos),
          message: "unterminated string",
        )
        return LexDone(result: LexResult(
          tokens: tokens,
          diagnostics: list.prepend(item: d, onto: diags),
        ))
      } else {
        let esc = util.charAt(s: source, i: escPos)
        let prefix = acc + string.slice(of: source, from: segmentStart, to: pos)
        // Host E0003: only n/t/"/\/u escapes; unknown → error, still recover.
        if (esc == "u") {
          let unicode = parseUnicodeEscape(
            source: source,
            slash: pos,
            uPos: escPos,
            n: n,
            diags: diags,
          )
          return lexString(
            source: source,
            start: start,
            pos: unicode.next,
            segmentStart: unicode.next,
            acc: prefix + unicode.piece,
            tokens: tokens,
            diags: unicode.diagnostics,
            fuel: fuel,
          )
        } else if (esc == "n" || esc == "t" || esc == "\"" || esc == "\\") {
          let piece = if (esc == "n") {
            produce "\n"
          } else {
            if (esc == "t") {
              produce "\t"
            } else {
              if (esc == "\"") {
                produce "\""
              } else {
                produce "\\"
              }
            }
          }
          let next = inc(p: escPos)
          return lexString(
            source: source,
            start: start,
            pos: next,
            segmentStart: next,
            acc: prefix + piece,
            tokens: tokens,
            diags: diags,
            fuel: fuel,
          )
        } else {
          let d = diag.error(
            code: "E0003",
            span: diag.span(start: pos, end: inc(p: escPos)),
            message: "unknown escape `\\" + esc + "`",
          )
          let next = inc(p: escPos)
          return lexString(
            source: source,
            start: start,
            pos: next,
            segmentStart: next,
            acc: prefix,
            tokens: tokens,
            diags: list.prepend(item: d, onto: diags),
            fuel: fuel,
          )
        }
      }
    }
  }
}

type UnicodeEscape = UnicodeEscape(
  next: Int,
  piece: String,
  diagnostics: List<Diagnostic>,
)

function parseUnicodeEscape(
  source: String,
  slash: Int,
  uPos: Int,
  n: Int,
  diags: List<Diagnostic>,
): UnicodeEscape {
  let brace = inc(p: uPos)
  if (!(brace < n) || util.charAt(s: source, i: brace) != "{") {
    return malformedUnicodeEscape(
      slash: slash,
      end: brace,
      next: brace,
      diags: diags,
    )
  } else {
    return scanUnicodeEscape(
      source: source,
      slash: slash,
      pos: inc(p: brace),
      n: n,
      value: 0,
      digits: 0,
      valid: Yes,
      diags: diags,
    )
  }
}

function scanUnicodeEscape(
  source: String,
  slash: Int,
  pos: Int,
  n: Int,
  value: Int,
  digits: Int,
  valid: Pred,
  diags: List<Diagnostic>,
): UnicodeEscape {
  if (!(pos < n)) {
    return malformedUnicodeEscape(
      slash: slash,
      end: pos,
      next: pos,
      diags: diags,
    )
  } else {
    let ch = util.charAt(s: source, i: pos)
    if (ch == "}") {
      let scalar = digits > 0 && digits <= 6 && value <= 1114111
        && !(value >= 55296 && value <= 57343)
      if (valid == Yes && scalar) {
        return UnicodeEscape(
          next: inc(p: pos),
          piece: string.fromCodePoint(of: value),
          diagnostics: diags,
        )
      } else {
        return malformedUnicodeEscape(
          slash: slash,
          end: inc(p: pos),
          next: inc(p: pos),
          diags: diags,
        )
      }
    } else if (ch == "\"" || ch == "\n") {
      return malformedUnicodeEscape(
        slash: slash,
        end: pos,
        next: pos,
        diags: diags,
      )
    } else {
      let isHex = util.isHex(ch: ch)
      let multiplied = match value * 16 { Ok(v) => v, Err(_) => value }
      let nextValue = match multiplied + hexDigit(ch: ch) {
        Ok(v) => v,
        Err(_) => value,
      }
      return scanUnicodeEscape(
        source: source,
        slash: slash,
        pos: inc(p: pos),
        n: n,
        value: if (isHex == Yes) { produce nextValue } else { produce value },
        digits: match digits + 1 { Ok(v) => v, Err(_) => digits },
        valid: if (isHex == Yes) { produce valid } else { produce No },
        diags: diags,
      )
    }
  }
}

function malformedUnicodeEscape(
  slash: Int,
  end: Int,
  next: Int,
  diags: List<Diagnostic>,
): UnicodeEscape {
  return UnicodeEscape(
    next: next,
    piece: "",
    diagnostics: list.prepend(
      item: diag.error(
        code: "E0004",
        span: diag.span(start: slash, end: end),
        message: "malformed Unicode escape; expected `\\u{1F642}` with a scalar value",
      ),
      onto: diags,
    ),
  )
}

/// Template literal: `` `text` `` or `` `a${expr}b` ``.
/// Emits Head + hole tokens (via re-lex of hole source) + Middle/Tail/Complete.
function lexTemplate(
  source: String,
  start: Int,
  pos: Int,
  acc: String,
  tokens: List<Token>,
  diags: List<Diagnostic>,
  isHead: Pred,
  fuel: Int,
): LexStep {
  let n = string.length(of: source)
  if (!(pos < n)) {
    let d = diag.error(
      code: "E0009",
      span: diag.span(start: start, end: pos),
      message: "unterminated template literal",
    )
    return LexDone(result: LexResult(
      tokens: tokens,
      diagnostics: list.prepend(item: d, onto: diags),
    ))
  } else {
    let ch = util.charAt(s: source, i: pos)
    if (ch == "`") {
      let kind = match isHead {
        Yes => TkTemplateComplete(acc),
        No => TkTemplateTail(acc),
      }
      let tok = Token(kind: kind, span: diag.span(start: start, end: inc(p: pos)))
      return continueLex(
        source: source,
        pos: inc(p: pos),
        tokens: list.prepend(item: tok, onto: tokens),
        diags: diags,
        fuel: fuel,
      )
    } else if (ch == "$" && inc(p: pos) < n
      && util.charAt(s: source, i: inc(p: pos)) == "{") {
      let kind = match isHead {
        Yes => TkTemplateHead(acc),
        No => TkTemplateMiddle(acc),
      }
      let holeOpen = inc(p: inc(p: pos))
      let part = Token(kind: kind, span: diag.span(start: start, end: holeOpen))
      let holeEnd = findHoleEnd(source: source, pos: holeOpen, depth: 1)
      if (!(holeEnd < n)) {
        let d = diag.error(
          code: "E0009", span: diag.span(start: start, end: n),
          message: "unterminated template interpolation",
        )
        return LexDone(result: LexResult(
          tokens: list.prepend(item: Token(kind: TkEof, span: diag.span(start: n, end: n)), onto: tokens),
          diagnostics: list.prepend(item: d, onto: diags),
        ))
      }
      // Keep the original prefix so every nested token and diagnostic retains
      // its absolute source position. The bounded prefix stops the ordinary
      // scanner at the hole's closing delimiter without translating spans.
      let holeLex = lexChunks(
        source: string.slice(of: source, from: 0, to: holeEnd),
        pos: holeOpen,
        tokens: [],
        diags: [],
      )
      // holeLex tokens end with Eof; drop Eof and prepend in reverse so order is preserved.
      let holeToks = dropEof(tokens: list.reverse(of: holeLex.tokens))
      let merged = prependRev(
        from: holeToks,
        onto: list.prepend(item: part, onto: tokens),
      )
      let d2 = prependRevDiags(from: list.reverse(of: holeLex.diagnostics), onto: diags)
      // Resume template after the closing `}` of the hole.
      return lexTemplate(
        source: source,
        start: inc(p: holeEnd),
        pos: inc(p: holeEnd),
        acc: "",
        tokens: merged,
        diags: d2,
        isHead: No,
        fuel: fuel,
      )
    } else if (ch == "\u{D}") {
      if (util.charAt(s: source, i: inc(p: pos)) == "\n") {
        return lexTemplate(
          source: source, start: start, pos: inc(p: inc(p: pos)), acc: acc + "\n",
          tokens: tokens, diags: diags, isHead: isHead, fuel: fuel,
        )
      } else {
        let d = diag.error(
          code: "E0001", span: diag.span(start: pos, end: inc(p: pos)),
          message: "raw carriage return in template literal",
        )
        return lexTemplate(
          source: source, start: start, pos: inc(p: pos), acc: acc,
          tokens: tokens, diags: list.prepend(item: d, onto: diags), isHead: isHead, fuel: fuel,
        )
      }
    } else if (ch == "\\") {
      let esc = util.charAt(s: source, i: inc(p: pos))
      let piece = if (esc == "n") {
        produce "\n"
      } else if (esc == "t") {
        produce "\t"
      } else if (esc == "`") {
        produce "`"
      } else if (esc == "\\") {
        produce "\\"
      } else if (esc == "$") {
        produce "$"
      } else {
        produce esc
      }
      return lexTemplate(
        source: source,
        start: start,
        pos: inc(p: inc(p: pos)),
        acc: acc + piece,
        tokens: tokens,
        diags: diags,
        isHead: isHead,
        fuel: fuel,
      )
    } else {
      return lexTemplate(
        source: source,
        start: start,
        pos: inc(p: pos),
        acc: acc + ch,
        tokens: tokens,
        diags: diags,
        isHead: isHead,
        fuel: fuel,
      )
    }
  }
}

/// Find end index of `${...}` hole body (position of matching `}`, exclusive of it).
function findHoleEnd(source: String, pos: Int, depth: Int): Int {
  let n = string.length(of: source)
  if (!(pos < n) || depth <= 0) {
    return pos
  } else {
    let ch = util.charAt(s: source, i: pos)
    if (ch == "{") {
      return findHoleEnd(
        source: source,
        pos: inc(p: pos),
        depth: match depth + 1 {
          Ok(v) => v,
          Err(_) => depth,
        },
      )
    } else if (ch == "}") {
      let d2 = match depth - 1 {
        Ok(v) => v,
        Err(_) => 0,
      }
      if (d2 == 0) {
        return pos
      } else {
        return findHoleEnd(source: source, pos: inc(p: pos), depth: d2)
      }
    } else if (ch == "/" && util.charAt(s: source, i: inc(p: pos)) == "/") {
      return findHoleEnd(source: source, pos: skipLine(source: source, pos: pos), depth: depth)
    } else if (ch == "\"" ) {
      // skip string
      return findHoleEnd(
        source: source,
        pos: skipQuotedString(source: source, pos: inc(p: pos)),
        depth: depth,
      )
    } else if (ch == "`") {
      return findHoleEnd(
        source: source,
        pos: skipTemplateCarrier(source: source, pos: inc(p: pos)),
        depth: depth,
      )
    } else {
      return findHoleEnd(source: source, pos: inc(p: pos), depth: depth)
    }
  }
}

/// Nested template text is opaque to its enclosing hole. Interpolations inside
/// that template own their own balanced braces and can contain more templates.
function skipTemplateCarrier(source: String, pos: Int): Int {
  let n = string.length(of: source)
  return if (!(pos < n)) {
    produce n
  } else {
    let ch = util.charAt(s: source, i: pos)
    produce if (ch == "`") {
      produce inc(p: pos)
    } else if (ch == "\\") {
      let afterSlash = inc(p: pos)
      produce if (afterSlash < n) {
        produce skipTemplateCarrier(source: source, pos: inc(p: afterSlash))
      } else {
        produce n
      }
    } else if (ch == "$" && util.charAt(s: source, i: inc(p: pos)) == "{") {
      let end = findHoleEnd(source: source, pos: inc(p: inc(p: pos)), depth: 1)
      produce if (end < n) {
        produce skipTemplateCarrier(source: source, pos: inc(p: end))
      } else {
        produce n
      }
    } else {
      produce skipTemplateCarrier(source: source, pos: inc(p: pos))
    }
  }
}

function skipQuotedString(source: String, pos: Int): Int {
  let n = string.length(of: source)
  if (!(pos < n)) {
    return pos
  } else {
    let ch = util.charAt(s: source, i: pos)
    if (ch == "\"") {
      return inc(p: pos)
    } else if (ch == "\\") {
      return skipQuotedString(source: source, pos: inc(p: inc(p: pos)))
    } else {
      return skipQuotedString(source: source, pos: inc(p: pos))
    }
  }
}

function dropEof(tokens: List<Token>): List<Token> {
  return match tokens {
    [] => [],
    [t, ...rest] => match t.kind {
      TkEof => dropEof(tokens: rest),
      _ => list.prepend(item: t, onto: dropEof(tokens: rest)),
    },
  }
}

function prependRev(from: List<Token>, onto: List<Token>): List<Token> {
  return match from {
    [] => onto,
    [t, ...rest] => prependRev(from: rest, onto: list.prepend(item: t, onto: onto)),
  }
}

function prependRevDiags(
  from: List<Diagnostic>,
  onto: List<Diagnostic>,
): List<Diagnostic> {
  return match from {
    [] => onto,
    [d, ...rest] => prependRevDiags(
      from: rest,
      onto: list.prepend(item: d, onto: onto),
    ),
  }
}

function lexPunct(
  source: String,
  pos: Int,
  tokens: List<Token>,
  diags: List<Diagnostic>,
  fuel: Int,
): LexStep {
  let ch = util.charAt(s: source, i: pos)
  let c1 = util.charAt(s: source, i: inc(p: pos))
  let c2 = util.charAt(s: source, i: inc(p: inc(p: pos)))
  // Multi-char first
  if (ch == "." && c1 == "." && c2 == ".") {
    return emit(source: source, pos: pos, end: inc(p: inc(p: inc(p: pos))), kind: TkEllipsis, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "." && c1 == ".") {
    return emit(source: source, pos: pos, end: inc(p: inc(p: pos)), kind: TkDotDot, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "?" && c1 == ".") {
    return emit(source: source, pos: pos, end: inc(p: inc(p: pos)), kind: TkQuestionDot, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "?" && c1 == "?") {
    return emit(source: source, pos: pos, end: inc(p: inc(p: pos)), kind: TkQuestionQuestion, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "|" && c1 == "?" && c2 == ">") {
    return emit(source: source, pos: pos, end: inc(p: inc(p: inc(p: pos))), kind: TkPipeQGt, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "|" && c1 == ">") {
    return emit(source: source, pos: pos, end: inc(p: inc(p: pos)), kind: TkPipeGt, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "|" && c1 == "|") {
    return emit(source: source, pos: pos, end: inc(p: inc(p: pos)), kind: TkPipePipe, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "=" && c1 == "=") {
    return emit(source: source, pos: pos, end: inc(p: inc(p: pos)), kind: TkEqEq, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "!" && c1 == "=") {
    return emit(source: source, pos: pos, end: inc(p: inc(p: pos)), kind: TkBangEq, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "<" && c1 == "=") {
    return emit(source: source, pos: pos, end: inc(p: inc(p: pos)), kind: TkLtEq, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == ">" && c1 == "=") {
    return emit(source: source, pos: pos, end: inc(p: inc(p: pos)), kind: TkGtEq, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "=" && c1 == ">") {
    return emit(source: source, pos: pos, end: inc(p: inc(p: pos)), kind: TkFatArrow, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "&" && c1 == "&") {
    return emit(source: source, pos: pos, end: inc(p: inc(p: pos)), kind: TkAmpAmp, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "(") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkLParen, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == ")") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkRParen, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "[") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkLBracket, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "]") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkRBracket, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "{") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkLBrace, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "}") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkRBrace, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == ",") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkComma, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == ":") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkColon, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == ".") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkDot, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "?") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkQuestion, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "|") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkPipe, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "+") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkPlus, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "-") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkMinus, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "*") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkStar, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "/") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkSlash, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "%") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkPercent, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "<") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkLt, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == ">") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkGt, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "=") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkEq, tokens: tokens, diags: diags, fuel: fuel)
  } else if (ch == "!") {
    return emit(source: source, pos: pos, end: inc(p: pos), kind: TkBang, tokens: tokens, diags: diags, fuel: fuel)
  } else {
    let d = diag.error(
      code: "E0001",
      span: diag.span(start: pos, end: inc(p: pos)),
      message: "unknown character",
    )
    return continueLex(
      source: source,
      pos: inc(p: pos),
      tokens: tokens,
      diags: list.prepend(item: d, onto: diags),
      fuel: fuel,
    )
  }
}

function emit(
  source: String,
  pos: Int,
  end: Int,
  kind: TokenKind,
  tokens: List<Token>,
  diags: List<Diagnostic>,
  fuel: Int,
): LexStep {
  let tok = Token(kind: kind, span: diag.span(start: pos, end: end))
  return continueLex(
    source: source,
    pos: end,
    tokens: list.prepend(item: tok, onto: tokens),
    diags: diags,
    fuel: fuel,
  )
}
