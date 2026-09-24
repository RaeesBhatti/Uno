// WHATWG URL Pattern — pure Uno Phase 1 subset.
// See lib/std/urlpattern/README.md and .context/urlpattern/docs/.
//
// In scope: tokenize, parse part lists, part-list matching (no custom regexp),
// create from shorthand string or component init, exec/test against URL strings.
// Deferred: custom regexp groups, full IDNA, complete Init edge matrix, ES `v` flag.

import "uno:string"
import "uno:int"
import "uno:list"
import "uno:option"
import "uno:result"
import "uno:dict"
import { type Dict } from "uno:dict"
import "uno:url"
import { type Url, type UrlError, IncludeFragment, ExcludeFragment } from "uno:url"
import "file:./url/percent.uno"
import {
  type EncodeSet,
  EncodePath,
  EncodeQuery,
  EncodeFragment,
  EncodeUserinfo,
} from "file:./url/percent.uno"
import "file:./urlpattern/parts.uno"
import {
  type Part,
  type PatternOptions,
  type IgnoreCase,
  type ParsePatternError,
  type EncodeKind,
  PatternOptions,
  CaseSensitive,
  IgnoreCaseMatch,
  PatternCustomRegexp,
  PatternTokenize,
  PatternSyntax,
  PatternDuplicateName,
  PatternEncode,
  PartRegexp,
  FixedText,
  SegmentWildcard,
  FullWildcard,
  EncodeIdentity,
  EncodeAsProtocol,
  EncodeAsUserinfo,
  EncodeAsHostname,
  EncodeAsPathname,
  EncodeAsSearch,
  EncodeAsHash,
} from "file:./urlpattern/parts.uno"
import "file:./urlpattern/tokenize.uno"
import {
  type Token,
  type TokenType,
  type TokenizeError,
  Token,
  TokenizeInvalid,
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
  Strict,
  Lenient,
} from "file:./urlpattern/tokenize.uno"

// ── Public types ───────────────────────────────────────────────────────

export type RegexpGroupCount = RegexpGroupCount(count: Int)

export type Component =
  | Component(
    patternString: String,
    parts: List<Part>,
    options: PatternOptions,
    groupNames: List<String>,
    regexpGroupCount: Int,
  )

export type UrlPattern =
  | UrlPattern(
    protocol: Component,
    username: Component,
    password: Component,
    hostname: Component,
    port: Component,
    pathname: Component,
    search: Component,
    hash: Component,
  )

export type UrlPatternInit =
  | UrlPatternInit(
    protocol: Option<String>,
    username: Option<String>,
    password: Option<String>,
    hostname: Option<String>,
    port: Option<String>,
    pathname: Option<String>,
    search: Option<String>,
    hash: Option<String>,
    baseURL: Option<String>,
  )

let emptyPatternInit = UrlPatternInit(
  protocol: None,
  username: None,
  password: None,
  hostname: None,
  port: None,
  pathname: None,
  search: None,
  hash: None,
  baseURL: None,
)

export type ComponentResult = ComponentResult(input: String, groups: Dict<String, String>)

export type UrlPatternResult =
  | UrlPatternResult(
    inputs: List<String>,
    protocol: ComponentResult,
    username: ComponentResult,
    password: ComponentResult,
    hostname: ComponentResult,
    port: ComponentResult,
    pathname: ComponentResult,
    search: ComponentResult,
    hash: ComponentResult,
  )

export type PatternError =
  | PatternInvalid(message: String)
  | PatternUnsupportedRegexp(message: String)
  | PatternBaseRequired
  | PatternBaseInvalid(message: String)
  | PatternUrlInvalid(message: String)

/// Why match evaluation could not complete (distinct from a pure non-match).
export type MatchCause =
  | MatchUrlError(UrlError)
  | MatchArithError(ArithError)

/// Result of matching a pattern against input.
/// - `Matched` — all components matched
/// - `NoMatch` — components did not match (no error)
/// - `MatchFailed` — evaluation blocked (unparseable input, serialize arith, …)
export type MatchOutcome =
  | Matched(UrlPatternResult)
  | NoMatch
  | MatchFailed(MatchCause)

/// Map arithmetic failures onto pattern errors (`try` / `result.mapErr`).
function toPatternArith(error: ArithError): PatternError {
  return match error {
    Overflow => PatternInvalid(message: "overflow"),
    DivisionByZero => PatternInvalid(message: "division by zero"),
  }
}

// ── Create ─────────────────────────────────────────────────────────────

/// Create from a constructor string (shorthand), optional base URL, options.
export function create(
  input: String,
  baseURL: Option<String>,
  options: IgnoreCase,
): Result<UrlPattern, PatternError> {
  let init0 = try parseConstructorString(input)
  let init1 = match baseURL {
    None => init0,
    Some(b) => UrlPatternInit(
      protocol: init0.protocol,
      username: init0.username,
      password: init0.password,
      hostname: init0.hostname,
      port: init0.port,
      pathname: init0.pathname,
      search: init0.search,
      hash: init0.hash,
      baseURL: Some(b),
    ),
  }
  // Relative constructor string requires base.
  if (init1.protocol || init1.baseURL) {
    return createFromInit(init: init1, options)
  }

  return Err(PatternBaseRequired)
}

/// Create from explicit per-component patterns (URLPatternInit).
export function createFromInit(
  init: UrlPatternInit,
  options: IgnoreCase,
): Result<UrlPattern, PatternError> {
  let processed = try processInit(init, mode: ModePattern)
  return compilePattern(processed, options)
}

type ProcessMode =
  | ModePattern
  | ModeUrl

type Processed =
  | Processed(
    protocol: String,
    username: String,
    password: String,
    hostname: String,
    port: String,
    pathname: String,
    search: String,
    hash: String,
  )

function processInit(init: UrlPatternInit, mode: ProcessMode): Result<Processed, PatternError> {
  // Apply base URL for missing components (simplified §3.2).
  let baseParsed = match init.baseURL {
    None => OkNone,
    Some(b) => match url.parseAbsolute(input: b) {
      Err(e) => ErrBase(e),
      Ok(u) => OkUrl(u),
    },
  }
  return match baseParsed {
    ErrBase(e) => Err(PatternBaseInvalid(message: "base URL invalid: " + inspect(e))),
    OkNone => finishProcess(init, base: None, mode),
    OkUrl(u) => finishProcess(init, base: Some(u), mode),
  }
}

type BaseParse =
  | OkNone
  | ErrBase(UrlError)
  | OkUrl(Url)

function finishProcess(
  init: UrlPatternInit,
  base: Option<Url>,
  mode: ProcessMode,
): Result<Processed, PatternError> {
  let protocol = pick(
    direct: init.protocol,
    fromBase: match base | None => None | Some(u) => Some(u.scheme),
    defaultPattern: "*",
    mode,
  )
  let username = pick(
    direct: init.username,
    fromBase: match base | None => None | Some(u) => Some(u.username),
    defaultPattern: "*",
    mode,
  )
  let password = pick(
    direct: init.password,
    fromBase: match base | None => None | Some(u) => Some(u.password),
    defaultPattern: "*",
    mode,
  )

  let hostnameBase = try hostFromBase(base)
  let hostname = pick(direct: init.hostname, fromBase: hostnameBase, defaultPattern: "*", mode)
  let port = pick(
    direct: init.port,
    fromBase: match base {
      None => None,
      Some(u) => match u.port {
        None => Some(""),
        Some(n) => Some(int.toString(of: n)),
      },
    },
    defaultPattern: "*",
    mode,
  )

  let pathname = try pickPathname(

    init,
    base,
    mode,
  )
  let search = pick(
    direct: init.search,
    fromBase: match base {
      None => None,
      Some(u) => match u.query | None => Some("") | Some(q) => Some(q),
    },
    defaultPattern: "*",
    mode,
  )
  let hash = pick(
    direct: init.hash,
    fromBase: match base {
      None => None,
      Some(u) => match u.fragment | None => Some("") | Some(f) => Some(f),
    },
    defaultPattern: "*",
    mode,
  )

  return Ok(

    // Spec: missing components for pattern mode default to "*".
    Processed(protocol, username, password, hostname, port, pathname, search, hash),
  )
}

function hostFromBase(base: Option<Url>): Result<Option<String>, PatternError> {
  return match base {
    None => Ok(None),
    Some(u) => {
      let s = try url.hostString(url: u) |> result.mapErr(to: toPatternArith)
      produce Ok(Some(s))
    },
  }
}

function pick(
  direct: Option<String>,
  fromBase: Option<String>,
  defaultPattern: String,
  mode: ProcessMode,
): String {
  return match direct {
    Some(value) => value,
    None => match fromBase {
      Some(value) => value,
      None => match mode | ModePattern => defaultPattern | ModeUrl => "",
    },
  }
}

function pickPathname(
  init: UrlPatternInit,
  base: Option<Url>,
  mode: ProcessMode,
): Result<String, PatternError> {
  return match init.pathname {
    Some(pathname) => Ok(pathname),
    None => match base {
      None => Ok(match mode | ModePattern => "*" | ModeUrl => ""),
      Some(urlValue) => url.pathname(url: urlValue) |> result.mapErr(to: toPatternArith),
    },
  }
}

function compilePattern(
  processed: Processed,
  options: IgnoreCase,
): Result<UrlPattern, PatternError> {
  let ign = options
  let defOpts = parts.defaultOptions(ignoreCase: CaseSensitive)
  let hostOpts = parts.hostnameOptions(ignoreCase: CaseSensitive)
  let pathOpts = parts.pathnameOptions(ignoreCase: ign)
  let caseOpts = parts.defaultOptions(ignoreCase: ign)

  // Default port empty when special scheme default (simplified).
  let portStr = stripDefaultPort(protocol: processed.protocol, port: processed.port)

  let protocol = try compileComponent(
    input: processed.protocol,
    encodeKind: EncodeAsProtocol,
    options: defOpts,
  )
  let username = try compileComponent(
    input: processed.username,
    encodeKind: EncodeAsUserinfo,
    options: defOpts,
  )
  let password = try compileComponent(
    input: processed.password,
    encodeKind: EncodeAsUserinfo,
    options: defOpts,
  )
  let hostname = try compileComponent(
    input: processed.hostname,
    encodeKind: EncodeAsHostname,
    options: hostOpts,
  )
  let port = try compileComponent(input: portStr, encodeKind: EncodeIdentity, options: defOpts)
  let pathname = try compileComponent(
    input: processed.pathname,
    encodeKind: EncodeAsPathname,
    options: pathOpts,
  )
  let search = try compileComponent(
    input: processed.search,
    encodeKind: EncodeAsSearch,
    options: caseOpts,
  )
  let hash = try compileComponent(
    input: processed.hash,
    encodeKind: EncodeAsHash,
    options: caseOpts,
  )

  return Ok(UrlPattern(protocol, username, password, hostname, port, pathname, search, hash))
}

function stripDefaultPort(protocol: String, port: String): String {
  if (protocol == "http" && port == "80") {
    return ""
  }

  if (protocol == "https" && port == "443") {
    return ""
  }

  if (protocol == "ws" && port == "80") {
    return ""
  }

  if (protocol == "wss" && port == "443") {
    return ""
  }

  if (protocol == "ftp" && port == "21") {
    return ""
  }

  return port
}

function compileComponent(
  input: String,
  encodeKind: EncodeKind,
  options: PatternOptions,
): Result<Component, PatternError> {
  let partList = try parts.parsePatternString(input, options, encodeKind)
    |> result.mapErr(to: mapParseErr)
  let patternString = try parts.generatePatternString(parts: partList)
    |> result.mapErr(to: toPatternArith)
  let hasRe = try partsHaveRegexp(partList) |> result.mapErr(to: toPatternArith)
  let names = collectNames(partList, acc: [])

  return Ok(
    Component(patternString, parts: partList, options, groupNames: names, regexpGroupCount: hasRe),
  )
}

function mapParseErr(e: ParsePatternError): PatternError {
  return match e {
    PatternTokenize(message) => PatternInvalid(message),
    PatternSyntax(message) => PatternInvalid(message),
    PatternCustomRegexp(message) => PatternUnsupportedRegexp(message),
    PatternDuplicateName(name) => PatternInvalid(message: "duplicate name: " + name),
    PatternEncode(message) => PatternInvalid(message),
  }
}

function collectNames(partList: List<Part>, acc: List<String>): List<String> {
  return match partList {
    [] => acc,
    [h, ...rest] => {
      if (string.length(of: h.name) == 0) {
        produce collectNames(partList: rest, acc)
      }

      produce collectNames(partList: rest, acc: list.append(item: h.name, onto: acc))
    },
  }
}

function partsHaveRegexp(partList: List<Part>): Result<Int, ArithError> {
  return match partList {
    [] => Ok(0),
    [h, ...rest] => match h.ty {
      PartRegexp => {
        let restCount = try partsHaveRegexp(partList: rest)
        produce 1 + restCount
      },
      _ => partsHaveRegexp(partList: rest),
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

// ── Constructor string parsing (subset of §1.6) ────────────────────────

function parseConstructorString(input: String): Result<UrlPatternInit, PatternError> {
  return match tokenize.tokenize(input, policy: Lenient) {
    Err(TokenizeInvalid(message)) => Err(
      PatternInvalid(message: "constructor string tokenize failed: " + message),
    ),
    Ok(tokens) => {
      let p0 = CtorParser(
        input,
        tokens,
        result: emptyPatternInit,
        componentStart: 0,
        tokenIndex: 0,
        groupDepth: 0,
        ipv6Depth: 0,
        special: SpecialUnknown,
        state: CtorInit,
      )
      produce match ctorLoop(p: p0) {
        Err(e) => Err(e),
        Ok(p) => {
          // Hostname set without port → empty port (default port intent).
          let r = p.result
          let r2 = match [r.hostname, r.port] {
            [Some(hostname), None] => UrlPatternInit(
              protocol: r.protocol,
              username: r.username,
              password: r.password,
              hostname: Some(hostname),
              port: Some(""),
              pathname: r.pathname,
              search: r.search,
              hash: r.hash,
              baseURL: r.baseURL,
            ),
            _ => r,
          }

          produce Ok(r2)
        },
      }
    },
  }
}

type SpecialFlag =
  | SpecialUnknown
  | SpecialYes
  | SpecialNo

type CtorState =
  | CtorInit
  | CtorProtocol
  | CtorAuthority
  | CtorUsername
  | CtorPassword
  | CtorHostname
  | CtorPort
  | CtorPathname
  | CtorSearch
  | CtorHash
  | CtorDone

type CtorParser =
  | CtorParser(
    input: String,
    tokens: List<Token>,
    result: UrlPatternInit,
    componentStart: Int,
    tokenIndex: Int,
    groupDepth: Int,
    ipv6Depth: Int,
    special: SpecialFlag,
    state: CtorState,
  )

function ctorLoop(p: CtorParser): Result<CtorParser, PatternError> {
  let n = try list.length(of: p.tokens) |> result.mapErr(to: toPatternArith)
  if (p.tokenIndex >= n) {
    return Ok(p)
  }

  return match nthTok(tokens: p.tokens, i: p.tokenIndex, at: 0) {
    None => Ok(p),
    Some(tok) => match tok.ty {
      TokEnd => ctorAtEnd(p),
      _ => {
        if (isOpen(tok)) {
          let i = try p.tokenIndex + 1 |> result.mapErr(to: toPatternArith)
          let g = try p.groupDepth + 1 |> result.mapErr(to: toPatternArith)

          produce ctorLoop(p: withIndex(p, i, groupDepth: g))
        }

        if (p.groupDepth > 0) {
          if (isClose(tok)) {
            let i = try p.tokenIndex + 1 |> result.mapErr(to: toPatternArith)
            let g = try p.groupDepth - 1 |> result.mapErr(to: toPatternArith)

            produce ctorLoop(p: withIndex(p, i, groupDepth: g))
          }

          let i = try p.tokenIndex + 1 |> result.mapErr(to: toPatternArith)
          produce ctorLoop(p: withIndex(p, i, groupDepth: p.groupDepth))
        }

        produce ctorStateStep(p)
      },
    },
  }
}

function ctorAtEnd(p: CtorParser): Result<CtorParser, PatternError> {
  return match p.state {
    CtorInit => {
      // Relative: pathname / search / hash
      let pRew = rewind(p)
      if (isHashPrefix(p: pRew)) {
        let p2 = try changeState(p: pRew, state: CtorHash, skip: 1)
        produce ctorLoop(p: p2)
      }

      if (isSearchPrefix(p: pRew)) {
        let p2 = try changeState(p: pRew, state: CtorSearch, skip: 1)
        produce ctorLoop(p: p2)
      }

      let p2 = try changeState(p: pRew, state: CtorPathname, skip: 0)
      produce ctorLoop(p: p2)
    },
    CtorAuthority => {
      let p2 = rewindSetState(p, state: CtorHostname)
      produce ctorLoop(p: p2)
    },
    _ => {
      let p2 = try changeState(p, state: CtorDone, skip: 0)
      produce Ok(p2)
    },
  }
}

function ctorStateStep(p: CtorParser): Result<CtorParser, PatternError> {
  return match p.state {
    CtorInit => {
      if (isProtocolSuffix(p)) {
        let p2 = rewindSetState(p, state: CtorProtocol)
        produce ctorLoop(p: p2)
      }

      let p2 = try advanceIndex(p, groupDepth: p.groupDepth)
      produce ctorLoop(p: p2)
    },
    CtorProtocol => {
      if (isProtocolSuffix(p)) {
        let special = try computeSpecial(p)
        let nextAuthority = nextIsAuthoritySlashes(p)
        let nextState = if (nextAuthority) {
          produce CtorAuthority
        } else {
          produce match special {
            SpecialYes => CtorAuthority,
            _ => CtorPathname,
          }
        }
        let skip = nextAuthority ? 3 : 1
        let p2 = try changeState(p: withSpecial(p, s: special), state: nextState, skip)

        produce ctorLoop(p: p2)
      }

      let p2 = try advanceIndex(p, groupDepth: p.groupDepth)
      produce ctorLoop(p: p2)
    },
    CtorAuthority => {
      if (isIdentityTerminator(p)) {
        let p2 = rewindSetState(p, state: CtorUsername)
        produce ctorLoop(p: p2)
      }

      if (isPathnameStart(p) || isSearchPrefix(p) || isHashPrefix(p)) {
        let p2 = rewindSetState(p, state: CtorHostname)
        produce ctorLoop(p: p2)
      }

      let p2 = try advanceIndex(p, groupDepth: p.groupDepth)
      produce ctorLoop(p: p2)
    },
    CtorUsername => {
      if (isPasswordPrefix(p)) {
        let p2 = try changeState(p, state: CtorPassword, skip: 1)
        produce ctorLoop(p: p2)
      }

      if (isIdentityTerminator(p)) {
        let p2 = try changeState(p, state: CtorHostname, skip: 1)
        produce ctorLoop(p: p2)
      }

      let p2 = try advanceIndex(p, groupDepth: p.groupDepth)
      produce ctorLoop(p: p2)
    },
    CtorPassword => {
      if (isIdentityTerminator(p)) {
        let p2 = try changeState(p, state: CtorHostname, skip: 1)
        produce ctorLoop(p: p2)
      }

      let p2 = try advanceIndex(p, groupDepth: p.groupDepth)
      produce ctorLoop(p: p2)
    },
    CtorHostname => {
      if (isIpv6Open(p)) {
        let p3 = try bumpIpv6(p, delta: 1)
        produce ctorLoop(p: p3)
      }

      if (isIpv6Close(p)) {
        let p3 = try bumpIpv6(p, delta: -1)
        produce ctorLoop(p: p3)
      }

      if (isPortPrefix(p)) {
        if (p.ipv6Depth == 0) {
          let p2 = try changeState(p, state: CtorPort, skip: 1)
          produce ctorLoop(p: p2)
        }

        let p2 = try advanceIndex(p, groupDepth: p.groupDepth)
        produce ctorLoop(p: p2)
      }

      if (isPathnameStart(p)) {
        let p2 = try changeState(p, state: CtorPathname, skip: 0)
        produce ctorLoop(p: p2)
      }

      if (isSearchPrefix(p)) {
        let p2 = try changeState(p, state: CtorSearch, skip: 1)
        produce ctorLoop(p: p2)
      }

      if (isHashPrefix(p)) {
        let p2 = try changeState(p, state: CtorHash, skip: 1)
        produce ctorLoop(p: p2)
      }

      let p2 = try advanceIndex(p, groupDepth: p.groupDepth)
      produce ctorLoop(p: p2)
    },
    CtorPort => {
      if (isPathnameStart(p)) {
        let p2 = try changeState(p, state: CtorPathname, skip: 0)
        produce ctorLoop(p: p2)
      }

      if (isSearchPrefix(p)) {
        let p2 = try changeState(p, state: CtorSearch, skip: 1)
        produce ctorLoop(p: p2)
      }

      if (isHashPrefix(p)) {
        let p2 = try changeState(p, state: CtorHash, skip: 1)
        produce ctorLoop(p: p2)
      }

      let p2 = try advanceIndex(p, groupDepth: p.groupDepth)
      produce ctorLoop(p: p2)
    },
    CtorPathname => {
      if (isSearchPrefix(p)) {
        let p2 = try changeState(p, state: CtorSearch, skip: 1)
        produce ctorLoop(p: p2)
      }

      if (isHashPrefix(p)) {
        let p2 = try changeState(p, state: CtorHash, skip: 1)
        produce ctorLoop(p: p2)
      }

      let p2 = try advanceIndex(p, groupDepth: p.groupDepth)
      produce ctorLoop(p: p2)
    },
    CtorSearch => {
      if (isHashPrefix(p)) {
        let p2 = try changeState(p, state: CtorHash, skip: 1)
        produce ctorLoop(p: p2)
      }

      let p2 = try advanceIndex(p, groupDepth: p.groupDepth)
      produce ctorLoop(p: p2)
    },
    CtorHash => {
      let p2 = try advanceIndex(p, groupDepth: p.groupDepth)
      produce ctorLoop(p: p2)
    },
    CtorDone => Ok(p),
  }
}

function changeState(p: CtorParser, state: CtorState, skip: Int): Result<CtorParser, PatternError> {
  let r1 = match p.state {
    CtorInit => p.result,
    CtorAuthority => p.result,
    CtorDone => p.result,
    _ => setComponent(init: p.result, state: p.state, value: makeComponentString(p)),
  }
  let start = try p.tokenIndex + skip |> result.mapErr(to: toPatternArith)

  return Ok(
    CtorParser(
      input: p.input,
      tokens: p.tokens,
      result: r1,
      componentStart: start,
      tokenIndex: start,
      groupDepth: p.groupDepth,
      ipv6Depth: p.ipv6Depth,
      special: p.special,
      state,
    ),
  )
}

function rewind(p: CtorParser): CtorParser {
  return CtorParser(
    input: p.input,
    tokens: p.tokens,
    result: p.result,
    componentStart: p.componentStart,
    tokenIndex: p.componentStart,
    groupDepth: 0,
    ipv6Depth: p.ipv6Depth,
    special: p.special,
    state: p.state,
  )
}

function rewindSetState(p: CtorParser, state: CtorState): CtorParser {
  let p1 = rewind(p)
  return CtorParser(
    input: p1.input,
    tokens: p1.tokens,
    result: p1.result,
    componentStart: p1.componentStart,
    tokenIndex: p1.tokenIndex,
    groupDepth: p1.groupDepth,
    ipv6Depth: p1.ipv6Depth,
    special: p1.special,
    state,
  )
}

/// Spec: substring of original input from component-start token index to current token index.
function makeComponentString(p: CtorParser): String {
  return match nthTok(tokens: p.tokens, i: p.componentStart, at: 0) {
    None => "",
    Some(startTok) => match nthTok(tokens: p.tokens, i: p.tokenIndex, at: 0) {
      None => "",
      Some(endTok) => string.slice(of: p.input, from: startTok.index, to: endTok.index),
    },
  }
}

function setComponent(init: UrlPatternInit, state: CtorState, value: String): UrlPatternInit {
  return match state {
    CtorProtocol => UrlPatternInit(
      protocol: Some(value),
      username: init.username,
      password: init.password,
      hostname: init.hostname,
      port: init.port,
      pathname: init.pathname,
      search: init.search,
      hash: init.hash,
      baseURL: init.baseURL,
    ),
    CtorUsername => UrlPatternInit(
      protocol: init.protocol,
      username: Some(value),
      password: init.password,
      hostname: init.hostname,
      port: init.port,
      pathname: init.pathname,
      search: init.search,
      hash: init.hash,
      baseURL: init.baseURL,
    ),
    CtorPassword => UrlPatternInit(
      protocol: init.protocol,
      username: init.username,
      password: Some(value),
      hostname: init.hostname,
      port: init.port,
      pathname: init.pathname,
      search: init.search,
      hash: init.hash,
      baseURL: init.baseURL,
    ),
    CtorHostname => UrlPatternInit(
      protocol: init.protocol,
      username: init.username,
      password: init.password,
      hostname: Some(value),
      port: init.port,
      pathname: init.pathname,
      search: init.search,
      hash: init.hash,
      baseURL: init.baseURL,
    ),
    CtorPort => UrlPatternInit(
      protocol: init.protocol,
      username: init.username,
      password: init.password,
      hostname: init.hostname,
      port: Some(value),
      pathname: init.pathname,
      search: init.search,
      hash: init.hash,
      baseURL: init.baseURL,
    ),
    CtorPathname => UrlPatternInit(
      protocol: init.protocol,
      username: init.username,
      password: init.password,
      hostname: init.hostname,
      port: init.port,
      pathname: Some(value),
      search: init.search,
      hash: init.hash,
      baseURL: init.baseURL,
    ),
    CtorSearch => UrlPatternInit(
      protocol: init.protocol,
      username: init.username,
      password: init.password,
      hostname: init.hostname,
      port: init.port,
      pathname: init.pathname,
      search: Some(value),
      hash: init.hash,
      baseURL: init.baseURL,
    ),
    CtorHash => UrlPatternInit(
      protocol: init.protocol,
      username: init.username,
      password: init.password,
      hostname: init.hostname,
      port: init.port,
      pathname: init.pathname,
      search: init.search,
      hash: Some(value),
      baseURL: init.baseURL,
    ),
    _ => init,
  }
}

function advanceIndex(p: CtorParser, groupDepth: Int): Result<CtorParser, PatternError> {
  let i = try p.tokenIndex + 1 |> result.mapErr(to: toPatternArith)
  return Ok(withIndex(p, i, groupDepth))
}

function bumpIpv6(p: CtorParser, delta: Int): Result<CtorParser, PatternError> {
  let d = try p.ipv6Depth + delta |> result.mapErr(to: toPatternArith)
  let p2 = withIpv6(p, d)
  let i = try p2.tokenIndex + 1 |> result.mapErr(to: toPatternArith)

  return Ok(withIndex(p: p2, i, groupDepth: p2.groupDepth))
}

function withIndex(p: CtorParser, i: Int, groupDepth: Int): CtorParser {
  return CtorParser(
    input: p.input,
    tokens: p.tokens,
    result: p.result,
    componentStart: p.componentStart,
    tokenIndex: i,
    groupDepth,
    ipv6Depth: p.ipv6Depth,
    special: p.special,
    state: p.state,
  )
}

function withSpecial(p: CtorParser, s: SpecialFlag): CtorParser {
  return CtorParser(
    input: p.input,
    tokens: p.tokens,
    result: p.result,
    componentStart: p.componentStart,
    tokenIndex: p.tokenIndex,
    groupDepth: p.groupDepth,
    ipv6Depth: p.ipv6Depth,
    special: s,
    state: p.state,
  )
}

function withIpv6(p: CtorParser, d: Int): CtorParser {
  return CtorParser(
    input: p.input,
    tokens: p.tokens,
    result: p.result,
    componentStart: p.componentStart,
    tokenIndex: p.tokenIndex,
    groupDepth: p.groupDepth,
    ipv6Depth: d,
    special: p.special,
    state: p.state,
  )
}

function computeSpecial(p: CtorParser): Result<SpecialFlag, PatternError> {
  let proto = makeComponentString(p)
  let low = try asciiLowerString(s: proto, from: 0, acc: "") |> result.mapErr(to: toPatternArith)
  // If protocol pattern is exact special scheme (no wildcards).
  if (low == "http" || low == "https" || low == "ws" || low == "wss" || low == "ftp" || low == "file") {
    return Ok(SpecialYes)
  }

  if (string.length(of: low) >= 4) {
    // Patterns like `http{s}?` — treat as special for authority parsing.
    let head = string.slice(of: low, from: 0, to: 4)
    if (head == "http") {
      return Ok(SpecialYes)
    }
  }
  return Ok(SpecialNo)
}

function nthTok(tokens: List<Token>, i: Int, at: Int): Option<Token> {
  return match tokens {
    [] => None,
    [h, ...rest] => if (at == i) {
      produce Some(h)
    } else {
      produce match at + 1 {
        // Index walk soft-fails on arith overflow (no token).
        Err(_) => None,
        Ok(nextAt) => nthTok(tokens: rest, i, at: nextAt),
      }
    },
  }
}

/// Presence helpers return `Option` (not pure Bool — R-NO-PROP). Use
/// `if (isOpen(tok))` via Option `toBool` (R-TOBOOL).

function isOpen(tok: Token): Option<String> {
  return match tok.ty {
    TokOpen => Some("{"),
    _ => None,
  }
}

function isClose(tok: Token): Option<String> {
  return match tok.ty | TokClose => Some("}") | _ => None
}

/// Spec: non-special pattern char with value ":" (char | escaped-char | invalid-char).
function isProtocolSuffix(p: CtorParser): Option<String> {
  return hasNonSpecialChar(p, index: p.tokenIndex, value: ":")
}

function hasNonSpecialChar(p: CtorParser, index: Int, value: String): Option<String> {
  return match nthTok(tokens: p.tokens, i: index, at: 0) {
    None => None,
    Some(tok) => {
      if (tok.value != value) {
        produce None
      }

      produce match tok.ty {
        TokChar => Some(value),
        TokEscapedChar => Some(value),
        TokInvalidChar => Some(value),
        _ => None,
      }
    },
  }
}

function nextIsAuthoritySlashes(p: CtorParser): Option<String> {
  return match p.tokenIndex + 1 {
    Err(_) => None,
    Ok(i1) => {
      if (!hasNonSpecialChar(p, index: i1, value: "/")) {
        produce None
      }

      produce match p.tokenIndex + 2 {
        Err(_) => None,
        Ok(i2) => hasNonSpecialChar(p, index: i2, value: "/") ? Some("//") : None,
      }
    },
  }
}

function isIdentityTerminator(p: CtorParser): Option<String> {
  return hasNonSpecialChar(p, index: p.tokenIndex, value: "@")
}

function isPasswordPrefix(p: CtorParser): Option<String> {
  return hasNonSpecialChar(p, index: p.tokenIndex, value: ":")
}

function isPortPrefix(p: CtorParser): Option<String> {
  return hasNonSpecialChar(p, index: p.tokenIndex, value: ":")
}

function isPathnameStart(p: CtorParser): Option<String> {
  return hasNonSpecialChar(p, index: p.tokenIndex, value: "/")
}

function isSearchPrefix(p: CtorParser): Option<String> {
  // Spec also allows "?" token that is not a char in some cases; Phase 1: non-special only.
  return hasNonSpecialChar(p, index: p.tokenIndex, value: "?")
}

function isHashPrefix(p: CtorParser): Option<String> {
  return hasNonSpecialChar(p, index: p.tokenIndex, value: "#")
}

function isIpv6Open(p: CtorParser): Option<String> {
  return hasNonSpecialChar(p, index: p.tokenIndex, value: "[")
}

function isIpv6Close(p: CtorParser): Option<String> {
  return hasNonSpecialChar(p, index: p.tokenIndex, value: "]")
}

// ── Match / exec / test ────────────────────────────────────────────────

/// Execute pattern against a URL string (optional base for relative input).
/// WHATWG-style: pure non-match **and** evaluation failure both become `None`.
export function exec(
  pattern: UrlPattern,
  input: String,
  baseURL: Option<String>,
): Option<UrlPatternResult> {
  return match matchUrlString(pattern, input, baseURL) {
    Matched(r) => Some(r),
    NoMatch => None,
    // Collapse cause at the Option boundary (spec: invalid input → no result).
    MatchFailed(_) => None,
  }
}

/// Like exec but as MatchOutcome — keeps evaluation failures distinct from NoMatch.
export function matchUrlString(
  pattern: UrlPattern,
  input: String,
  baseURL: Option<String>,
): MatchOutcome {
  return match baseURL {
    None => match url.parseAbsolute(input) {
      Err(e) => MatchFailed(MatchUrlError(e)),
      Ok(u) => matchComponents(pattern, u, inputs: [input]),
    },
    Some(b) => match url.parseAbsolute(input: b) {
      Err(e) => MatchFailed(MatchUrlError(e)),
      Ok(baseUrl) => match url.parse(input, base: Some(baseUrl)) {
        Err(e) => MatchFailed(MatchUrlError(e)),
        Ok(u) => matchComponents(pattern, u, inputs: [input]),
      },
    },
  }
}

/// Match an already-parsed Url.
export function matchUrl(pattern: UrlPattern, u: Url): MatchOutcome {
  return matchComponents(pattern, u, inputs: [])
}

function matchComponents(pattern: UrlPattern, u: Url, inputs: List<String>): MatchOutcome {
  // `try` requires Result; Err carries the public MatchOutcome directly.
  return match matchComponentsResult(pattern, u, inputs) {
    Ok(r) => Matched(r),
    Err(outcome) => outcome,
  }
}

function matchComponentsResult(
  pattern: UrlPattern,
  u: Url,
  inputs: List<String>,
): Result<UrlPatternResult, MatchOutcome> {
  let protocol = u.scheme
  let username = u.username
  let password = u.password
  let port = match u.port | None => "" | Some(n) => int.toString(of: n)
  let search = match u.query | None => "" | Some(q) => q
  let hash = match u.fragment | None => "" | Some(f) => f

  let hostname = try url.hostString(url: u)
    |> result.mapErr(to: (e) => MatchFailed(MatchArithError(e)))
  let pathname = try url.pathname(url: u)
    |> result.mapErr(to: (e) => MatchFailed(MatchArithError(e)))
  let protocolR = try matchOne(c: pattern.protocol, input: protocol)
  let usernameR = try matchOne(c: pattern.username, input: username)
  let passwordR = try matchOne(c: pattern.password, input: password)
  let hostnameR = try matchOne(c: pattern.hostname, input: hostname)
  let portR = try matchOne(c: pattern.port, input: port)
  let pathnameR = try matchOne(c: pattern.pathname, input: pathname)
  let searchR = try matchOne(c: pattern.search, input: search)
  let hashR = try matchOne(c: pattern.hash, input: hash)

  return Ok(
    UrlPatternResult(
      inputs,
      protocol: protocolR,
      username: usernameR,
      password: passwordR,
      hostname: hostnameR,
      port: portR,
      pathname: pathnameR,
      search: searchR,
      hash: hashR,
    ),
  )
}

function matchOne(c: Component, input: String): Result<ComponentResult, MatchOutcome> {
  return match parts.matchParts(parts: c.parts, input, options: c.options) {
    None => Err(NoMatch),
    Some(groups) => Ok(ComponentResult(input, groups)),
  }
}

/// Number of components that contain custom regexp groups (Phase 1: always 0).
export function regexpGroupCount(pattern: UrlPattern): Result<Int, ArithError> {
  let a = try pattern.protocol.regexpGroupCount + pattern.username.regexpGroupCount
  let b = try a + pattern.password.regexpGroupCount
  let c = try b + pattern.hostname.regexpGroupCount
  let d = try c + pattern.port.regexpGroupCount
  let e = try d + pattern.pathname.regexpGroupCount
  let f = try e + pattern.search.regexpGroupCount

  return f + pattern.hash.regexpGroupCount
}
