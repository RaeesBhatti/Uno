// URL Pattern part list: parse pattern strings + part-list matching.
// WHATWG URL Pattern §2.1.3–2.1.5 (parse) and matching without custom regexps.
// Pure Uno. Custom regexp groups are rejected (Phase 1).

import "uno:string"
import "uno:int"
import "uno:list"
import "uno:option"
import "uno:result"
import "uno:dict"
import { type Dict } from "uno:dict"
import "file:../url/percent.uno"
import { EncodePath, EncodeQuery, EncodeFragment, EncodeUserinfo } from "file:../url/percent.uno"
import "file:./tokenize.uno"
import {
  type Token,
  type TokenType,
  type TokenizeError,
  Token,
  TokOpen,
  TokClose,
  TokRegexp,
  TokName,
  TokChar,
  TokEscapedChar,
  TokOtherModifier,
  TokAsterisk,
  TokEnd,
  TokInvalidChar,
  TokenizeInvalid,
  Strict,
  Lenient,
} from "file:./tokenize.uno"

// ── Parts ──────────────────────────────────────────────────────────────

export type IgnoreCase =
  | CaseSensitive
  | IgnoreCaseMatch

export type PartType =
  | FixedText
  | PartRegexp
  | SegmentWildcard
  | FullWildcard

export type PartModifier =
  | ModNone
  | ModOptional
  | ModZeroOrMore
  | ModOneOrMore

export type Part =
  | Part(
    ty: PartType,
    value: String,
    modifier: PartModifier,
    name: String,
    prefix: String,
    suffix: String,
  )

export type PatternOptions =
  | PatternOptions(delimiter: String, prefix: String, ignoreCase: IgnoreCase)

export type ParsePatternError =
  | PatternTokenize(message: String)
  | PatternSyntax(message: String)
  | PatternCustomRegexp(message: String)
  | PatternDuplicateName(name: String)
  | PatternEncode(message: String)

/// Which canonicalize/encode path to apply to fixed-text pieces.
export type EncodeKind =
  | EncodeIdentity
  | EncodeAsProtocol
  | EncodeAsUserinfo
  | EncodeAsHostname
  | EncodeAsPathname
  | EncodeAsSearch
  | EncodeAsHash

// ── Options presets (spec §1.5) ────────────────────────────────────────

export function defaultOptions(ignoreCase: IgnoreCase): PatternOptions {
  return PatternOptions(delimiter: "", prefix: "", ignoreCase)
}

export function hostnameOptions(ignoreCase: IgnoreCase): PatternOptions {
  return PatternOptions(delimiter: ".", prefix: "", ignoreCase)
}

export function pathnameOptions(ignoreCase: IgnoreCase): PatternOptions {
  return PatternOptions(delimiter: "/", prefix: "/", ignoreCase)
}

// ── Parse ──────────────────────────────────────────────────────────────

type PatternParser =
  | PatternParser(
    tokens: List<Token>,
    encodeKind: EncodeKind,
    segmentWildcardRegexp: String,
    parts: List<Part>,
    pendingFixed: String,
    index: Int,
    nextNumericName: Int,
  )

export function parsePatternString(
  input: String,
  options: PatternOptions,
  encodeKind: EncodeKind,
): Result<List<Part>, ParsePatternError> {
  return match tokenize.tokenize(input, policy: Strict) {
    Err(TokenizeInvalid(message)) => Err(PatternTokenize(message)),
    Ok(tokens) => {
      let segRe = generateSegmentWildcardRegexp(options)
      let p0 = PatternParser(
        tokens,
        encodeKind,
        segmentWildcardRegexp: segRe,
        parts: [],
        pendingFixed: "",
        index: 0,
        nextNumericName: 0,
      )

      produce match parseLoop(p: p0, options) {
        Err(e) => Err(e),
        Ok(p) => Ok(p.parts),
      }
    },
  }
}

function generateSegmentWildcardRegexp(options: PatternOptions): String {
  // Spec: "[^" + escape(delimiter) + "]+?"
  // Used only to classify segment vs full wildcard, not executed as regex.
  if (string.length(of: options.delimiter) == 0) {
    return "[^]+?"
  }

  return "[^" + options.delimiter + "]+?"
}

function parseLoop(
  p: PatternParser,
  options: PatternOptions,
): Result<PatternParser, ParsePatternError> {
  return match list.length(of: p.tokens) {
    Err(err) => Err(PatternSyntax(message: arithErrorMessage(error: err))),
    Ok(n) => {
      if (p.index >= n) {
        produce Err(PatternSyntax(message: "unexpected end of tokens"))
      }

      // Sequence: char? name? regexp|wildcard? → matching group
      let charTok = try tryConsume(p, ty: TokChar)
      let p1 = charTok.parser
      let nameTok = try tryConsume(p: p1, ty: TokName)
      let p2 = nameTok.parser
      let reWild = try tryConsumeRegexpOrWildcard(p: p2, nameToken: nameTok.token)
      let p3 = reWild.parser

      if (nameTok.token || reWild.token) {
        produce parseMatchingGroup(
          p: p3,
          options,
          charTok: charTok.token,
          nameTok: nameTok.token,
          reWild: reWild.token,
        )
      }

      produce parseFixedOrGroup(p: p3, options, charTok: charTok.token)
    },
  }
}

function parseMatchingGroup(
  p: PatternParser,
  options: PatternOptions,
  charTok: Option<Token>,
  nameTok: Option<Token>,
  reWild: Option<Token>,
): Result<PatternParser, ParsePatternError> {
  let prefix0 = match charTok | None => "" | Some(tok) => tok.value
  let prefix1 = if (string.length(of: prefix0) != 0 && prefix0 != options.prefix) {
    let pPend = PatternParser(
      tokens: p.tokens,
      encodeKind: p.encodeKind,
      segmentWildcardRegexp: p.segmentWildcardRegexp,
      parts: p.parts,
      pendingFixed: p.pendingFixed + prefix0,
      index: p.index,
      nextNumericName: p.nextNumericName,
    )
    produce PendingPrefix(parser: pPend, prefix: "")
  } else {
    produce PendingPrefix(parser: p, prefix: prefix0)
  }

  let p2 = try maybeAddPending(p: prefix1.parser)
  let modTok = try tryConsumeModifier(p: p2)

  return addPart(
    p: modTok.parser,
    prefix: prefix1.prefix,
    nameTok,
    reWild,
    suffix: "",
    modifierTok: modTok.token,
    options,
  )
}

type PendingPrefix = PendingPrefix(parser: PatternParser, prefix: String)

function parseFixedOrGroup(
  p: PatternParser,
  options: PatternOptions,
  charTok: Option<Token>,
): Result<PatternParser, ParsePatternError> {
  let fixedTok0 = charTok
  let fixed1 = try match fixedTok0 {
    Some(t) => Ok(Consumed(parser: p, token: Some(t))),
    None => tryConsume(p, ty: TokEscapedChar),
  }

  return match fixed1.token {
    Some(tok) => {
      let p2 = PatternParser(
        tokens: fixed1.parser.tokens,
        encodeKind: fixed1.parser.encodeKind,
        segmentWildcardRegexp: fixed1.parser.segmentWildcardRegexp,
        parts: fixed1.parser.parts,
        pendingFixed: fixed1.parser.pendingFixed + tok.value,
        index: fixed1.parser.index,
        nextNumericName: fixed1.parser.nextNumericName,
      )
      produce parseLoop(p: p2, options)
    },
    None => parseOpenGroup(p: fixed1.parser, options),
  }
}

function parseOpenGroup(
  p: PatternParser,
  options: PatternOptions,
): Result<PatternParser, ParsePatternError> {
  let openTok = try tryConsume(p, ty: TokOpen)
  if (openTok.token) {
    let text1 = try consumeText(p: openTok.parser)
    let nameTok = try tryConsume(p: text1.parser, ty: TokName)
    let reWild = try tryConsumeRegexpOrWildcard(p: nameTok.parser, nameToken: nameTok.token)
    let text2 = try consumeText(p: reWild.parser)

    let pClose = try consumeRequired(p: text2.parser, ty: TokClose)
    let modTok = try tryConsumeModifier(p: pClose)

    return addPart(
      p: modTok.parser,
      prefix: text1.text,
      nameTok: nameTok.token,
      reWild: reWild.token,
      suffix: text2.text,
      modifierTok: modTok.token,
      options,
    )
  }

  let p2 = try maybeAddPending(p)
  return consumeRequired(p: p2, ty: TokEnd)
}

// After addPart, continue loop unless we just finished at end.
function continueAfterPart(
  p: PatternParser,
  options: PatternOptions,
): Result<PatternParser, ParsePatternError> {
  return parseLoop(p, options)
}

type Consumed = Consumed(parser: PatternParser, token: Option<Token>)

function tryConsume(p: PatternParser, ty: TokenType): Result<Consumed, ParsePatternError> {
  return match tokenAt(p) {
    None => Ok(Consumed(parser: p, token: None)),
    Some(tok) => {
      if (tokenTypeEq(a: tok.ty, b: ty)) {
        produce match p.index + 1 {
          Err(hit) => Err(PatternSyntax(message: arithErrorMessage(error: hit))),
          Ok(nextIndex) => Ok(
            Consumed(
              parser: PatternParser(
                tokens: p.tokens,
                encodeKind: p.encodeKind,
                segmentWildcardRegexp: p.segmentWildcardRegexp,
                parts: p.parts,
                pendingFixed: p.pendingFixed,
                index: nextIndex,
                nextNumericName: p.nextNumericName,
              ),
              token: Some(tok),
            ),
          ),
        }
      }

      produce Ok(Consumed(parser: p, token: None))
    },
  }
}

function tryConsumeModifier(p: PatternParser): Result<Consumed, ParsePatternError> {
  let other = try tryConsume(p, ty: TokOtherModifier)
  if (other.token) {
    return Ok(other)
  }

  return tryConsume(p: other.parser, ty: TokAsterisk)
}

function tryConsumeRegexpOrWildcard(
  p: PatternParser,
  nameToken: Option<Token>,
): Result<Consumed, ParsePatternError> {
  let re = try tryConsume(p, ty: TokRegexp)
  if (re.token) {
    return Ok(re)
  }

  if (nameToken) {
    return Ok(re)
  }

  return tryConsume(p: re.parser, ty: TokAsterisk)
}

function consumeRequired(
  p: PatternParser,
  ty: TokenType,
): Result<PatternParser, ParsePatternError> {
  let c = try tryConsume(p, ty)
  if (c.token) {
    return Ok(c.parser)
  }

  return Err(PatternSyntax(message: "expected token"))
}

type TextConsumed = TextConsumed(parser: PatternParser, text: String)

function consumeText(p: PatternParser): Result<TextConsumed, ParsePatternError> {
  return consumeTextAcc(p, acc: "")
}

function consumeTextAcc(p: PatternParser, acc: String): Result<TextConsumed, ParsePatternError> {
  let ch = try tryConsume(p, ty: TokChar)
  return match ch.token {
    Some(tok) => consumeTextAcc(p: ch.parser, acc: acc + tok.value),
    None => {
      let esc = try tryConsume(p: ch.parser, ty: TokEscapedChar)
      produce match esc.token {
        Some(tok) => consumeTextAcc(p: esc.parser, acc: acc + tok.value),
        None => Ok(TextConsumed(parser: esc.parser, text: acc)),
      }
    },
  }
}

/// Human-readable text for arithmetic failures (overflow / div-by-zero).
function arithErrorMessage(error: ArithError): String {
  return match error {
    Overflow => "overflow",
    DivisionByZero => "division by zero",
  }
}

function applyEncode(kind: EncodeKind, value: String): Result<String, ArithError> {
  if (string.length(of: value) == 0) {
    return Ok(value)
  }

  return match kind {
    EncodeIdentity => Ok(value),
    EncodeAsProtocol => asciiLowerFixed(s: value, from: 0, acc: ""),
    EncodeAsUserinfo => percent.percentEncode(input: value, set: EncodeUserinfo),
    EncodeAsHostname => asciiLowerFixed(s: value, from: 0, acc: ""),
    EncodeAsPathname => percent.percentEncode(input: value, set: EncodePath),
    EncodeAsSearch => percent.percentEncode(input: value, set: EncodeQuery),
    EncodeAsHash => percent.percentEncode(input: value, set: EncodeFragment),
  }
}

function asciiLowerFixed(s: String, from: Int, acc: String): Result<String, ArithError> {
  let len = string.length(of: s)
  if (from >= len) {
    return Ok(acc)
  }

  let ch = string.slice(of: s, from, to: try from + 1)
  let low = match ch {
    "A" => "a",
    "B" => "b",
    "C" => "c",
    "D" => "d",
    "E" => "e",
    "F" => "f",
    "G" => "g",
    "H" => "h",
    "I" => "i",
    "J" => "j",
    "K" => "k",
    "L" => "l",
    "M" => "m",
    "N" => "n",
    "O" => "o",
    "P" => "p",
    "Q" => "q",
    "R" => "r",
    "S" => "s",
    "T" => "t",
    "U" => "u",
    "V" => "v",
    "W" => "w",
    "X" => "x",
    "Y" => "y",
    "Z" => "z",
    _ => ch,
  }

  return asciiLowerFixed(s, from: try from + 1, acc: acc + low)
}

function maybeAddPending(p: PatternParser): Result<PatternParser, ParsePatternError> {
  if (string.length(of: p.pendingFixed) == 0) {
    return Ok(p)
  }

  return match applyEncode(kind: p.encodeKind, value: p.pendingFixed) {
    Err(err) => Err(PatternEncode(message: arithErrorMessage(error: err))),
    Ok(encoded) => {
      let part = Part(
        ty: FixedText,
        value: encoded,
        modifier: ModNone,
        name: "",
        prefix: "",
        suffix: "",
      )
      produce Ok(
        PatternParser(
          tokens: p.tokens,
          encodeKind: p.encodeKind,
          segmentWildcardRegexp: p.segmentWildcardRegexp,
          parts: list.append(item: part, onto: p.parts),
          pendingFixed: "",
          index: p.index,
          nextNumericName: p.nextNumericName,
        ),
      )
    },
  }
}

function addPart(
  p: PatternParser,
  prefix: String,
  nameTok: Option<Token>,
  reWild: Option<Token>,
  suffix: String,
  modifierTok: Option<Token>,
  options: PatternOptions,
): Result<PatternParser, ParsePatternError> {
  let modifier = modifierFromToken(tok: modifierTok)
  // "{foo}" with no modifier → pending fixed
  return match nameTok {
    None => match reWild {
      None => match modifier {
        ModNone => {
          let p2 = PatternParser(
            tokens: p.tokens,
            encodeKind: p.encodeKind,
            segmentWildcardRegexp: p.segmentWildcardRegexp,
            parts: p.parts,
            pendingFixed: p.pendingFixed + prefix,
            index: p.index,
            nextNumericName: p.nextNumericName,
          )
          produce continueAfterPart(p: p2, options)
        },
        _ => {
          // "{foo}?" fixed-text with modifier
          produce match maybeAddPending(p) {
            Err(e) => Err(e),
            Ok(p2) => {
              if (string.length(of: prefix) == 0) {
                produce continueAfterPart(p: p2, options)
              }

              produce match applyEncode(kind: p2.encodeKind, value: prefix) {
                Err(err) => { produce Err(PatternEncode(message: arithErrorMessage(error: err))) },
                Ok(encoded) => {
                  let part = Part(
                    ty: FixedText,
                    value: encoded,
                    modifier,
                    name: "",
                    prefix: "",
                    suffix: "",
                  )
                  let p3 = PatternParser(
                    tokens: p2.tokens,
                    encodeKind: p2.encodeKind,
                    segmentWildcardRegexp: p2.segmentWildcardRegexp,
                    parts: list.append(item: part, onto: p2.parts),
                    pendingFixed: "",
                    index: p2.index,
                    nextNumericName: p2.nextNumericName,
                  )

                  produce continueAfterPart(p: p3, options)
                },
              }
            },
          }
        },
      },
      Some(rw) => addNamedPart(p, prefix, nameTok, reWild: Some(rw), suffix, modifier, options),
    },
    Some(n) => addNamedPart(p, prefix, nameTok: Some(n), reWild, suffix, modifier, options),
  }
}

function addNamedPart(
  p: PatternParser,
  prefix: String,
  nameTok: Option<Token>,
  reWild: Option<Token>,
  suffix: String,
  modifier: PartModifier,
  options: PatternOptions,
): Result<PatternParser, ParsePatternError> {
  let p2 = try maybeAddPending(p)
  let regexpValue0 = match reWild {
    None => p2.segmentWildcardRegexp,
    Some(tok) => match tok.ty {
      TokAsterisk => ".*",
      TokRegexp => tok.value,
      _ => p2.segmentWildcardRegexp,
    },
  }

  // Phase 1: reject custom regexp bodies.
  let classified = classifyRegexpValue(
    regexpValue: regexpValue0,
    segmentWildcardRegexp: p2.segmentWildcardRegexp,
  )

  let cls = try classified

  let nameResult = resolveName(p: p2, nameTok, reWild)

  let named = try nameResult

  return match applyEncode(kind: p2.encodeKind, value: prefix) {
    Err(err) => { produce Err(PatternEncode(message: arithErrorMessage(error: err))) },
    Ok(encPrefix) => match applyEncode(kind: p2.encodeKind, value: suffix) {
      Err(err) => { produce Err(PatternEncode(message: arithErrorMessage(error: err))) },
      Ok(encSuffix) => {
        let part = Part(
          ty: cls.ty,
          value: cls.value,
          modifier,
          name: named.name,
          prefix: encPrefix,
          suffix: encSuffix,
        )
        let p3 = PatternParser(
          tokens: named.parser.tokens,
          encodeKind: named.parser.encodeKind,
          segmentWildcardRegexp: named.parser.segmentWildcardRegexp,
          parts: list.append(item: part, onto: named.parser.parts),
          pendingFixed: "",
          index: named.parser.index,
          nextNumericName: named.parser.nextNumericName,
        )

        produce continueAfterPart(p: p3, options)
      },
    },
  }
}

type Classified = Classified(ty: PartType, value: String)

function classifyRegexpValue(
  regexpValue: String,
  segmentWildcardRegexp: String,
): Result<Classified, ParsePatternError> {
  if (regexpValue == segmentWildcardRegexp) {
    return Ok(Classified(ty: SegmentWildcard, value: ""))
  }

  if (regexpValue == ".*") {
    return Ok(Classified(ty: FullWildcard, value: ""))
  }

  return Err(
    PatternCustomRegexp(
      message: "custom regular expression groups are not supported in pure Uno URL Pattern Phase 1",
    ),
  )
}

type Named = Named(parser: PatternParser, name: String)

function resolveName(
  p: PatternParser,
  nameTok: Option<Token>,
  reWild: Option<Token>,
): Result<Named, ParsePatternError> {
  return match nameTok {
    Some(tok) => match isDuplicateName(parts: p.parts, name: tok.value) {
      Some(n) => Err(PatternDuplicateName(name: n)),
      None => Ok(Named(parser: p, name: tok.value)),
    },
    None => {
      if (!reWild) {
        produce Ok(Named(parser: p, name: ""))
      }

      produce match p.nextNumericName + 1 {
        Err(err) => Err(PatternSyntax(message: arithErrorMessage(error: err))),
        Ok(nextNum) => {
          let name = int.toString(of: p.nextNumericName)
          let p2 = PatternParser(
            tokens: p.tokens,
            encodeKind: p.encodeKind,
            segmentWildcardRegexp: p.segmentWildcardRegexp,
            parts: p.parts,
            pendingFixed: p.pendingFixed,
            index: p.index,
            nextNumericName: nextNum,
          )

          produce match isDuplicateName(parts: p2.parts, name) {
            Some(n) => Err(PatternDuplicateName(name: n)),
            None => Ok(Named(parser: p2, name)),
          }
        },
      }
    },
  }
}

function isDuplicateName(parts: List<Part>, name: String): Option<String> {
  return match parts {
    [] => None,
    [h, ...rest] => {
      if (string.length(of: h.name) != 0 && h.name == name) {
        produce Some(name)
      }

      produce isDuplicateName(parts: rest, name)
    },
  }
}

function modifierFromToken(tok: Option<Token>): PartModifier {
  return match tok {
    None => ModNone,
    Some(t) => match t.value {
      "?" => ModOptional,
      "*" => ModZeroOrMore,
      "+" => ModOneOrMore,
      _ => ModNone,
    },
  }
}

function tokenAt(p: PatternParser): Option<Token> {
  return nthToken(tokens: p.tokens, i: p.index, at: 0)
}

function nthToken(tokens: List<Token>, i: Int, at: Int): Option<Token> {
  return match tokens {
    [] => None,
    [h, ...rest] => if (at == i) {
      produce Some(h)
    } else {
      produce match at + 1 {
        Err(_) => None,
        Ok(nextAt) => nthToken(tokens: rest, i, at: nextAt),
      }
    },
  }
}

function tokenTypeEq(a: TokenType, b: TokenType): Option<String> {
  return match a {
    TokOpen => match b | TokOpen => Some("ok") | _ => None,
    TokClose => match b | TokClose => Some("ok") | _ => None,
    TokRegexp => match b | TokRegexp => Some("ok") | _ => None,
    TokName => match b | TokName => Some("ok") | _ => None,
    TokChar => match b | TokChar => Some("ok") | _ => None,
    TokEscapedChar => match b | TokEscapedChar => Some("ok") | _ => None,
    TokOtherModifier => match b | TokOtherModifier => Some("ok") | _ => None,
    TokAsterisk => match b | TokAsterisk => Some("ok") | _ => None,
    TokEnd => match b | TokEnd => Some("ok") | _ => None,
    TokInvalidChar => match b | TokInvalidChar => Some("ok") | _ => None,
  }
}

// ── Matching (part list, no custom regexp) ─────────────────────────────

type MatchState = MatchState(pos: Int, groups: Dict<String, String>)

/// Match input against parts. Success → groups map (may be empty).
export function matchParts(
  parts: List<Part>,
  input: String,
  options: PatternOptions,
): Option<Dict<String, String>> {
  let st0 = MatchState(pos: 0, groups: dict.from(entries: []))
  return match matchFrom(parts, input, options, st: st0) {
    None => None,
    Some(st) => st.pos == string.length(of: input) ? Some(st.groups) : None,
  }
}

function matchFrom(
  parts: List<Part>,
  input: String,
  options: PatternOptions,
  st: MatchState,
): Option<MatchState> {
  return match parts {
    [] => Some(st),
    [part, ...rest] => match part.modifier {
      ModNone => match matchPartOnce(part, input, options, st) {
        None => None,
        Some(st2) => matchFrom(parts: rest, input, options, st: st2),
      },
      ModOptional => {
        // Prefer taking the part; else skip.
        produce match matchPartOnce(part, input, options, st) {
          Some(st2) => match matchFrom(parts: rest, input, options, st: st2) {
            Some(ok) => Some(ok),
            None => matchFrom(parts: rest, input, options, st),
          },
          None => matchFrom(parts: rest, input, options, st),
        }
      },
      ModOneOrMore => matchRepeat(part, input, options, st, min: 1, rest),
      ModZeroOrMore => matchRepeat(part, input, options, st, min: 0, rest),
    },
  }
}

function matchRepeat(
  part: Part,
  input: String,
  options: PatternOptions,
  st: MatchState,
  min: Int,
  rest: List<Part>,
): Option<MatchState> {
  return matchRepeatAcc(
    part,
    input,
    options,
    st,
    min,
    rest,
    count: 0,
    // Greedy: collect all match ends then try longest first.
    ends: [],
  )
}

function matchRepeatAcc(
  part: Part,
  input: String,
  options: PatternOptions,
  st: MatchState,
  min: Int,
  rest: List<Part>,
  count: Int,
  ends: List<MatchState>,
): Option<MatchState> {
  let ends2 = if (count >= min) {
    produce list.append(item: st, onto: ends)
  } else {
    produce ends
  }
  return match matchPartOnce(part, input, options, st) {
    None => tryEnds(ends: ends2, rest, input, options),
    Some(st2) => {
      // Progress guard: empty match would loop forever.
      if (st2.pos == st.pos) {
        produce tryEnds(ends: ends2, rest, input, options)
      }

      produce match count + 1 {
        Err(_) => None,
        Ok(nextCount) => matchRepeatAcc(
          part,
          input,
          options,
          st: st2,
          min,
          rest,
          count: nextCount,
          ends: ends2,
        ),
      }
    },
  }
}

function tryEnds(
  ends: List<MatchState>,
  rest: List<Part>,
  input: String,
  options: PatternOptions,
): Option<MatchState> {
  // Try longest first (end of list).
  return tryEndsRev(ends: reverseStates(xs: ends, acc: []), rest, input, options)
}

function reverseStates(xs: List<MatchState>, acc: List<MatchState>): List<MatchState> {
  return match xs {
    [] => acc,
    [h, ...t] => reverseStates(xs: t, acc: list.prepend(item: h, onto: acc)),
  }
}

function tryEndsRev(
  ends: List<MatchState>,
  rest: List<Part>,
  input: String,
  options: PatternOptions,
): Option<MatchState> {
  return match ends {
    [] => None,
    [h, ...t] => match matchFrom(parts: rest, input, options, st: h) {
      Some(ok) => Some(ok),
      None => tryEndsRev(ends: t, rest, input, options),
    },
  }
}

function matchPartOnce(
  part: Part,
  input: String,
  options: PatternOptions,
  st: MatchState,
): Option<MatchState> {
  return match part.ty {
    FixedText => matchFixed(value: part.value, input, options, st),
    SegmentWildcard => matchGroup(part, input, options, st, kind: KindSegment),
    FullWildcard => matchGroup(part, input, options, st, kind: KindFull),
    PartRegexp => None,
  }
}

type GroupKind =
  | KindSegment
  | KindFull

function matchFixed(
  value: String,
  input: String,
  options: PatternOptions,
  st: MatchState,
): Option<MatchState> {
  // Modifiers for fixed text are handled in matchFrom (optional/repeat).
  let vlen = string.length(of: value)
  let ilen = string.length(of: input)

  return match st.pos + vlen {
    Err(_) => None,
    Ok(end) => {
      if (end > ilen) {
        produce None
      }

      let slice = string.slice(of: input, from: st.pos, to: end)
      if (textEq(a: slice, b: value, ignoreCase: options.ignoreCase)) {
        produce Some(MatchState(pos: end, groups: st.groups))
      }

      produce None
    },
  }
}

function matchGroup(
  part: Part,
  input: String,
  options: PatternOptions,
  st: MatchState,
  kind: GroupKind,
): Option<MatchState> {
  let afterPrefix = matchPrefix(prefix: part.prefix, input, options, st)
  return match afterPrefix {
    None => None,
    Some(st1) => {
      let capture = captureGroup(kind, input, options, pos: st1.pos)
      produce match capture {
        None => None,
        Some(cap) => {
          let st2 = MatchState(
            pos: cap.end,
            groups: dict.insert(dict: st1.groups, key: part.name, value: cap.value),
          )
          produce matchPrefix(prefix: part.suffix, input, options, st: st2)
        },
      }
    },
  }
}

// Note: suffix matched via same helper as prefix (literal).
function matchPrefix(
  prefix: String,
  input: String,
  options: PatternOptions,
  st: MatchState,
): Option<MatchState> {
  if (string.length(of: prefix) == 0) {
    return Some(st)
  }

  return matchFixed(value: prefix, input, options, st)
}

type Capture = Capture(value: String, end: Int)

function captureGroup(
  kind: GroupKind,
  input: String,
  options: PatternOptions,
  pos: Int,
): Option<Capture> {
  let len = string.length(of: input)
  if (pos > len) {
    return None
  }

  return match kind {
    KindFull => {
      // Spec full-wildcard regexp is `.*` — empty match is allowed.
      produce Some(Capture(value: string.slice(of: input, from: pos, to: len), end: len))
    },
    KindSegment => {
      if (pos >= len) {
        produce None
      }

      let delim = options.delimiter
      produce takeUntilDelim(input, pos, delim, acc: "")
    },
  }
}

function takeUntilDelim(input: String, pos: Int, delim: String, acc: String): Option<Capture> {
  let len = string.length(of: input)
  if (pos >= len) {
    if (string.length(of: acc) == 0) {
      return None
    }

    return Some(Capture(value: acc, end: pos))
  }

  return match pos + 1 {
    Err(_) => None,
    Ok(nextPos) => {
      let ch = string.slice(of: input, from: pos, to: nextPos)
      if (string.length(of: delim) != 0 && ch == delim) {
        if (string.length(of: acc) == 0) {
          produce None
        }

        produce Some(Capture(value: acc, end: pos))
      }

      produce takeUntilDelim(input, pos: nextPos, delim, acc: acc + ch)
    },
  }
}

function textEq(a: String, b: String, ignoreCase: IgnoreCase): Option<String> {
  return match ignoreCase {
    CaseSensitive => a == b ? Some(a) : None,
    IgnoreCaseMatch => match asciiLowerString(s: a, from: 0, acc: "") {
      Err(_) => None,
      Ok(al) => match asciiLowerString(s: b, from: 0, acc: "") {
        Err(_) => None,
        Ok(bl) => al == bl ? Some(a) : None,
      },
    },
  }
}

function asciiLowerString(s: String, from: Int, acc: String): Result<String, ArithError> {
  let len = string.length(of: s)
  if (from >= len) {
    return Ok(acc)
  }

  let ch = string.slice(of: s, from, to: try from + 1)
  let low = match ch {
    "A" => "a",
    "B" => "b",
    "C" => "c",
    "D" => "d",
    "E" => "e",
    "F" => "f",
    "G" => "g",
    "H" => "h",
    "I" => "i",
    "J" => "j",
    "K" => "k",
    "L" => "l",
    "M" => "m",
    "N" => "n",
    "O" => "o",
    "P" => "p",
    "Q" => "q",
    "R" => "r",
    "S" => "s",
    "T" => "t",
    "U" => "u",
    "V" => "v",
    "W" => "w",
    "X" => "x",
    "Y" => "y",
    "Z" => "z",
    _ => ch,
  }

  return asciiLowerString(s, from: try from + 1, acc: acc + low)
}

// ── Generate pattern string (simplified) ───────────────────────────────

export function generatePatternString(parts: List<Part>): Result<String, ArithError> {
  return generateFrom(parts, acc: "")
}

function generateFrom(parts: List<Part>, acc: String): Result<String, ArithError> {
  return match parts {
    [] => Ok(acc),
    [part, ...rest] => match partToString(part) {
      Err(e) => Err(e),
      Ok(piece) => generateFrom(parts: rest, acc: acc + piece),
    },
  }
}

function partToString(part: Part): Result<String, ArithError> {
  let mod = match part.modifier {
    ModNone => "",
    ModOptional => "?",
    ModZeroOrMore => "*",
    ModOneOrMore => "+",
  }
  return match part.ty {
    FixedText => match escapePatternText(text: part.value) {
      Err(e) => Err(e),
      Ok(esc) => Ok(esc + mod),
    },
    SegmentWildcard => {
      let body = part.prefix + ":" + part.name + part.suffix
      if (string.length(of: part.prefix) != 0 || string.length(of: part.suffix) != 0) {
        produce Ok("{" + body + "}" + mod)
      }

      produce Ok(body + mod)
    },
    FullWildcard => {
      let body = part.prefix + "*" + part.suffix
      if (string.length(of: part.prefix) != 0 || string.length(of: part.suffix) != 0) {
        produce Ok("{" + body + "}" + mod)
      }

      if (string.length(of: part.name) != 0) {
        // named full wildcard is rare; emit as *
        produce Ok("*" + mod)
      }

      produce Ok("*" + mod)
    },
    PartRegexp => Ok(":" + part.name + "(" + part.value + ")" + mod),
  }
}

function escapePatternText(text: String): Result<String, ArithError> {
  return escapeFrom(text, from: 0, acc: "")
}

function escapeFrom(text: String, from: Int, acc: String): Result<String, ArithError> {
  let len = string.length(of: text)
  if (from >= len) {
    return Ok(acc)
  }

  let ch = string.slice(of: text, from, to: try from + 1)
  let needs = match ch {
    "+" => Some("\\+"),
    "*" => Some("\\*"),
    "?" => Some("\\?"),
    ":" => Some("\\:"),
    "{" => Some("\\{"),
    "}" => Some("\\}"),
    "(" => Some("\\("),
    ")" => Some("\\)"),
    "\\" => Some("\\\\"),
    _ => None,
  }
  let piece = match needs | None => ch | Some(e) => e

  return escapeFrom(text, from: try from + 1, acc: acc + piece)
}
