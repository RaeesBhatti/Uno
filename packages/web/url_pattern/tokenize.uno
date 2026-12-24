// URL Pattern tokenizer (WHATWG URL Pattern §2.1.1–2.1.2).
// Pure Uno. Strict policy throws (Result Err); lenient emits invalid-char tokens.

import "uno:string"
import "uno:int"
import "uno:list"
import "uno:option"
import "uno:result"

export type TokenType =
  | TokOpen
  | TokClose
  | TokRegexp
  | TokName
  | TokChar
  | TokEscapedChar
  | TokOtherModifier
  | TokAsterisk
  | TokEnd
  | TokInvalidChar

export type Token = Token(ty: TokenType, index: Int, value: String)

export type TokenizePolicy =
  | Strict
  | Lenient

export type TokenizeError = TokenizeInvalid(message: String)

/// Map arithmetic failures onto tokenize errors (`try` / `result.mapErr`).
function toTokenizeArith(error: ArithError): TokenizeError {
  return match error {
    Overflow => TokenizeInvalid(message: "overflow"),
    DivisionByZero => TokenizeInvalid(message: "division by zero"),
  }
}

type Tokenizer =
  | Tokenizer(
    input: String,
    policy: TokenizePolicy,
    tokens: List<Token>,
    index: Int,
    nextIndex: Int,
    codePoint: String,
  )

/// Tokenize a pattern string. Strict → Err on syntax errors; Lenient → invalid-char tokens.
export function tokenize(
  input: String,
  policy: TokenizePolicy,
): Result<List<Token>, TokenizeError> {
  let t0 = Tokenizer(input, policy, tokens: [], index: 0, nextIndex: 0, codePoint: "")
  let t = try tokenizeLoop(t: t0)
  let tEnd = try addTokenDefaultLen(t, ty: TokEnd, nextPosition: t.index, valuePosition: t.index)

  return Ok(tEnd.tokens)
}

function tokenizeLoop(t: Tokenizer): Result<Tokenizer, TokenizeError> {
  let len = string.length(of: t.input)
  if (t.index >= len) {
    return Ok(t)
  }

  let t1 = try seekGet(t, index: t.index)
  let c = t1.codePoint

  if (c == "*") {
    let t2 = try addTokenDefaultPosLen(t: t1, ty: TokAsterisk)
    return tokenizeLoop(t: t2)
  }

  if (c == "+" || c == "?") {
    let t2 = try addTokenDefaultPosLen(t: t1, ty: TokOtherModifier)
    return tokenizeLoop(t: t2)
  }

  if (c == "\\") {
    let last = try len - 1 |> result.mapErr(to: toTokenizeArith)
    if (t1.index == last) {
      let t2 = try processError(t: t1, nextPosition: t1.nextIndex, valuePosition: t1.index)
      return tokenizeLoop(t: t2)
    }

    let escapedIndex = t1.nextIndex
    let t2 = try getNext(t: t1)
    let t3 = try addTokenDefaultLen(
      t: t2,
      ty: TokEscapedChar,
      nextPosition: t2.nextIndex,
      valuePosition: escapedIndex,
    )

    return tokenizeLoop(t: t3)
  }

  if (c == "{") {
    let t2 = try addTokenDefaultPosLen(t: t1, ty: TokOpen)
    return tokenizeLoop(t: t2)
  }

  if (c == "}") {
    let t2 = try addTokenDefaultPosLen(t: t1, ty: TokClose)
    return tokenizeLoop(t: t2)
  }

  if (c == ":") {
    return tokenizeName(t: t1)
  }

  if (c == "(") {
    return tokenizeRegexp(t: t1)
  }

  let t2 = try addTokenDefaultPosLen(t: t1, ty: TokChar)
  return tokenizeLoop(t: t2)
}

function tokenizeName(t: Tokenizer): Result<Tokenizer, TokenizeError> {
  let namePosition = t.nextIndex
  let nameStart = namePosition
  let scanned = try scanName(t, namePosition, nameStart)
  if (scanned.namePosition <= nameStart) {
    let t2 = try processError(
      t: scanned.t,
      nextPosition: nameStart,
      valuePosition: scanned.t.index,
    )
    return tokenizeLoop(t: t2)
  }

  let t2 = try addTokenDefaultLen(
    t: scanned.t,
    ty: TokName,
    nextPosition: scanned.namePosition,
    valuePosition: nameStart,
  )
  return tokenizeLoop(t: t2)
}

type NameScan = NameScan(t: Tokenizer, namePosition: Int)

function scanName(
  t: Tokenizer,
  namePosition: Int,
  nameStart: Int,
): Result<NameScan, TokenizeError> {
  let len = string.length(of: t.input)
  if (namePosition >= len) {
    return Ok(NameScan(t, namePosition))
  }

  let t1 = try seekGet(t, index: namePosition)
  let pos = if (namePosition == nameStart) {
    produce NameFirst
  } else {
    produce NameRest
  }

  if (validNameCodePoint(ch: t1.codePoint, pos)) {
    return scanName(t: t1, namePosition: t1.nextIndex, nameStart)
  }

  return Ok(NameScan(t: t1, namePosition))
}

type NamePos =
  | NameFirst
  | NameRest

/// Some(ch) if valid; first uses IdentifierStart subset, rest IdentifierPart (ASCII).
function validNameCodePoint(ch: String, pos: NamePos): Option<String> {
  return match pos {
    NameFirst => nameStart(ch),
    NameRest => match nameStart(ch) {
      Some(c) => Some(c),
      None => namePartExtra(ch),
    },
  }
}

function nameStart(ch: String): Option<String> {
  return match ch {
    "_" => Some("_"),
    "$" => Some("$"),
    "a" => Some("a"),
    "b" => Some("b"),
    "c" => Some("c"),
    "d" => Some("d"),
    "e" => Some("e"),
    "f" => Some("f"),
    "g" => Some("g"),
    "h" => Some("h"),
    "i" => Some("i"),
    "j" => Some("j"),
    "k" => Some("k"),
    "l" => Some("l"),
    "m" => Some("m"),
    "n" => Some("n"),
    "o" => Some("o"),
    "p" => Some("p"),
    "q" => Some("q"),
    "r" => Some("r"),
    "s" => Some("s"),
    "t" => Some("t"),
    "u" => Some("u"),
    "v" => Some("v"),
    "w" => Some("w"),
    "x" => Some("x"),
    "y" => Some("y"),
    "z" => Some("z"),
    "A" => Some("A"),
    "B" => Some("B"),
    "C" => Some("C"),
    "D" => Some("D"),
    "E" => Some("E"),
    "F" => Some("F"),
    "G" => Some("G"),
    "H" => Some("H"),
    "I" => Some("I"),
    "J" => Some("J"),
    "K" => Some("K"),
    "L" => Some("L"),
    "M" => Some("M"),
    "N" => Some("N"),
    "O" => Some("O"),
    "P" => Some("P"),
    "Q" => Some("Q"),
    "R" => Some("R"),
    "S" => Some("S"),
    "T" => Some("T"),
    "U" => Some("U"),
    "V" => Some("V"),
    "W" => Some("W"),
    "X" => Some("X"),
    "Y" => Some("Y"),
    "Z" => Some("Z"),
    _ => None,
  }
}

function namePartExtra(ch: String): Option<String> {
  return match ch {
    "0" => Some("0"),
    "1" => Some("1"),
    "2" => Some("2"),
    "3" => Some("3"),
    "4" => Some("4"),
    "5" => Some("5"),
    "6" => Some("6"),
    "7" => Some("7"),
    "8" => Some("8"),
    "9" => Some("9"),
    _ => None,
  }
}

function tokenizeRegexp(t: Tokenizer): Result<Tokenizer, TokenizeError> {
  let depth = 1
  let regexpPosition = t.nextIndex
  let regexpStart = regexpPosition
  let scanned = try scanRegexp(t, depth, regexpPosition, regexpStart)
  if (scanned.validity == RegexpRejected) {
    return tokenizeLoop(t: scanned.t)
  }

  if (scanned.depth != 0) {
    let t2 = try processError(
      t: scanned.t,
      nextPosition: regexpStart,
      valuePosition: scanned.t.index,
    )
    return tokenizeLoop(t: t2)
  }

  let diff = try scanned.regexpPosition - regexpStart |> result.mapErr(to: toTokenizeArith)
  let regexpLength = try diff - 1 |> result.mapErr(to: toTokenizeArith)
  if (regexpLength == 0) {
    let t2 = try processError(
      t: scanned.t,
      nextPosition: regexpStart,
      valuePosition: scanned.t.index,
    )
    return tokenizeLoop(t: t2)
  }

  let t2 = try addToken(
    t: scanned.t,
    ty: TokRegexp,
    nextPosition: scanned.regexpPosition,
    valuePosition: regexpStart,
    valueLength: regexpLength,
  )
  return tokenizeLoop(t: t2)
}

type RegexpValidity =
  | RegexpRejected
  | RegexpAccepted

type RegexpScan = RegexpScan(t: Tokenizer, depth: Int, regexpPosition: Int, validity: RegexpValidity)

function scanRegexp(
  t: Tokenizer,
  depth: Int,
  regexpPosition: Int,
  regexpStart: Int,
): Result<RegexpScan, TokenizeError> {
  let len = string.length(of: t.input)
  if (regexpPosition >= len) {
    return Ok(RegexpScan(t, depth, regexpPosition, validity: RegexpAccepted))
  }

  let t1 = try seekGet(t, index: regexpPosition)
  let c = t1.codePoint

  // Non-ASCII rejected in regexp bodies (spec).
  if (string.utf16Length(of: c) != 1) {
    let t2 = try processError(t: t1, nextPosition: regexpStart, valuePosition: t1.index)
    return Ok(RegexpScan(t: t2, depth, regexpPosition, validity: RegexpRejected))
  }

  // Reject (? at start of regexp (spec).
  if (regexpPosition == regexpStart && c == "?") {
    let t2 = try processError(t: t1, nextPosition: regexpStart, valuePosition: t1.index)
    return Ok(RegexpScan(t: t2, depth, regexpPosition, validity: RegexpRejected))
  }

  if (c == "\\") {
    let last = try len - 1 |> result.mapErr(to: toTokenizeArith)
    if (regexpPosition == last) {
      let t2 = try processError(t: t1, nextPosition: regexpStart, valuePosition: t1.index)
      return Ok(RegexpScan(t: t2, depth, regexpPosition, validity: RegexpRejected))
    }

    let t2 = try getNext(t: t1)
    return scanRegexp(t: t2, depth, regexpPosition: t2.nextIndex, regexpStart)
  }

  if (c == ")") {
    let newDepth = try depth - 1 |> result.mapErr(to: toTokenizeArith)
    if (newDepth == 0) {
      return Ok(RegexpScan(t: t1, depth: 0, regexpPosition: t1.nextIndex, validity: RegexpAccepted))
    }

    return scanRegexp(t: t1, depth: newDepth, regexpPosition: t1.nextIndex, regexpStart)
  }

  if (c == "(") {
    let last = try len - 1 |> result.mapErr(to: toTokenizeArith)
    if (regexpPosition == last) {
      let t2 = try processError(t: t1, nextPosition: regexpStart, valuePosition: t1.index)
      return Ok(RegexpScan(t: t2, depth, regexpPosition, validity: RegexpRejected))
    }

    let temporaryPosition = t1.nextIndex
    let newDepth = try depth + 1 |> result.mapErr(to: toTokenizeArith)

    return scanRegexp(t: t1, depth: newDepth, regexpPosition: temporaryPosition, regexpStart)
  }

  return scanRegexp(t: t1, depth, regexpPosition: t1.nextIndex, regexpStart)
}

function processError(
  t: Tokenizer,
  nextPosition: Int,
  valuePosition: Int,
): Result<Tokenizer, TokenizeError> {
  return match t.policy {
    Strict => Err(TokenizeInvalid(message: "invalid pattern token")),
    Lenient => addTokenDefaultLen(t, ty: TokInvalidChar, nextPosition, valuePosition),
  }
}

function getNext(t: Tokenizer): Result<Tokenizer, TokenizeError> {
  let len = string.length(of: t.input)
  if (t.nextIndex >= len) {
    return Ok(
      Tokenizer(
        input: t.input,
        policy: t.policy,
        tokens: t.tokens,
        index: t.index,
        nextIndex: t.nextIndex,
        codePoint: "",
      ),
    )
  }

  return match t.nextIndex + 1 {
    Err(err) => Err(toTokenizeArith(error: err)),
    Ok(next) => {
      let cp = string.slice(of: t.input, from: t.nextIndex, to: next)
      produce Ok(
        Tokenizer(
          input: t.input,
          policy: t.policy,
          tokens: t.tokens,
          index: t.index,
          nextIndex: next,
          codePoint: cp,
        ),
      )
    },
  }
}

function seekGet(t: Tokenizer, index: Int): Result<Tokenizer, TokenizeError> {
  let t1 = Tokenizer(
    input: t.input,
    policy: t.policy,
    tokens: t.tokens,
    index: t.index,
    nextIndex: index,
    codePoint: t.codePoint,
  )
  return getNext(t: t1)
}

function addToken(
  t: Tokenizer,
  ty: TokenType,
  nextPosition: Int,
  valuePosition: Int,
  valueLength: Int,
): Result<Tokenizer, TokenizeError> {
  let end = try valuePosition + valueLength |> result.mapErr(to: toTokenizeArith)
  let value = string.slice(of: t.input, from: valuePosition, to: end)
  let tok = Token(ty, index: t.index, value)

  return Ok(
    Tokenizer(
      input: t.input,
      policy: t.policy,
      tokens: list.append(item: tok, onto: t.tokens),
      index: nextPosition,
      nextIndex: t.nextIndex,
      codePoint: t.codePoint,
    ),
  )
}

function addTokenDefaultLen(
  t: Tokenizer,
  ty: TokenType,
  nextPosition: Int,
  valuePosition: Int,
): Result<Tokenizer, TokenizeError> {
  let computedLength = try nextPosition - valuePosition |> result.mapErr(to: toTokenizeArith)
  return addToken(t, ty, nextPosition, valuePosition, valueLength: computedLength)
}

function addTokenDefaultPosLen(t: Tokenizer, ty: TokenType): Result<Tokenizer, TokenizeError> {
  return addTokenDefaultLen(t, ty, nextPosition: t.nextIndex, valuePosition: t.index)
}
