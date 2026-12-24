// WHATWG URL record + basic URL parser / serializer (subset).
// Pure Uno: no JS, no Node. See lib/std/url/README.md for scope and deferred items.
//
// No pure-proposition returns (R-NO-PROP): scheme consequences are inlined
// via match on scheme / Option separators; EncodeSet has many arms (OK);
// path segments are PathSegmentKind (3 arms); FragmentPolicy / HostParseMode
// are parameter types only; origin-form validation is Result-only.

import "uno:string"
import "uno:int"
import "uno:list"
import "uno:option"
import "uno:result"
import "uno:url/percent"
import "uno:internal/url_host" as host
import { type Host, Domain, Empty } from "uno:internal/url_host"
import {
  type HostError,
  HostEmpty,
  HostInvalid,
  HostIpv6Unclosed,
  HostForbiddenCodePoint,
  HostOverflow,
  HostDivisionByZero,
} from "uno:internal/url_host"
import { type HostParseMode, DomainMode, OpaqueMode } from "uno:internal/url_host"
import {
  type EncodeSet,
  EncodeC0,
  EncodePath,
  EncodeQuery,
  EncodeSpecialQuery,
  EncodeFragment,
  EncodeUserinfo,
} from "uno:url/percent"

// ── Public types ───────────────────────────────────────────────────────

export type Path =
  | PathList(List<String>)
  | PathOpaque(String)

export type Url =
  | Url(
    scheme: String,
    username: String,
    password: String,
    host: Option<Host>,
    port: Option<Int>,
    path: Path,
    query: Option<String>,
    fragment: Option<String>,
  )

export type UrlError =
  | UrlParseFailure(message: String)
  | UrlMissingScheme
  | UrlHostMissing
  | UrlPortOutOfRange
  | UrlInvalidHost
  | UrlInvalidRequestTarget

export type RequestTarget = RequestTarget(path: String, query: String)

/// Whether serialize includes the fragment component.
export type FragmentPolicy =
  | IncludeFragment
  | ExcludeFragment

/// Map arithmetic failures onto URL parse failure (`try` / `result.mapErr`).
function toUrlArith(error: ArithError): UrlError {
  return match error {
    Overflow => UrlParseFailure(message: "overflow"),
    DivisionByZero => UrlParseFailure(message: "division by zero"),
  }
}

/// Map host-parse failures onto URL errors, preserving the cause.
function toUrlHost(error: HostError): UrlError {
  return match error {
    HostEmpty => UrlHostMissing,
    HostInvalid => UrlInvalidHost,
    HostIpv6Unclosed => UrlParseFailure(message: "IPv6 address not closed"),
    HostForbiddenCodePoint => UrlParseFailure(message: "forbidden host code point"),
    HostOverflow => UrlParseFailure(message: "overflow"),
    HostDivisionByZero => UrlParseFailure(message: "division by zero"),
  }
}

/// When embedding a URL parse failure inside request-target validation.
function asRequestTargetError(error: UrlError): UrlError {
  return match error {
    UrlInvalidRequestTarget => error,
    UrlParseFailure(message) => UrlParseFailure(message: "invalid request-target: " + message),
    UrlMissingScheme => UrlParseFailure(message: "invalid request-target: missing scheme"),
    UrlHostMissing => UrlParseFailure(message: "invalid request-target: missing host"),
    UrlPortOutOfRange => UrlParseFailure(message: "invalid request-target: port out of range"),
    UrlInvalidHost => UrlParseFailure(message: "invalid request-target: invalid host"),
  }
}

// ── Public API ─────────────────────────────────────────────────────────

export function parse(input: String, base: Option<Url>): Result<Url, UrlError> {
  return basicParse(input, base)
}

export function parseAbsolute(input: String): Result<Url, UrlError> {
  return parse(input, base: None)
}

export function serialize(url: Url, fragment: FragmentPolicy): Result<String, ArithError> {
  let out = url.scheme + ":"
  return match url.host {
    None => {
      let withPath = try appendPathSerial(out, url, presence: HostAbsent)
      let withQuery = appendQuery(out: withPath, query: url.query)

      produce match fragment {
        ExcludeFragment => Ok(withQuery),
        IncludeFragment => Ok(appendFragment(out: withQuery, fragment: url.fragment)),
      }
    },
    Some(h) => {
      let authority = try serializeAuthority(url, hostValue: h)
      let withAuth = out + "//" + authority
      let withPath = try appendPathSerial(out: withAuth, url, presence: HostPresent)
      let withQuery = appendQuery(out: withPath, query: url.query)

      produce match fragment {
        ExcludeFragment => Ok(withQuery),
        IncludeFragment => Ok(appendFragment(out: withQuery, fragment: url.fragment)),
      }
    },
  }
}
export function pathname(url: Url): Result<String, ArithError> {
  return match url.path {
    PathOpaque(s) => Ok(s),
    PathList(segs) => serializePathList(segs, scheme: url.scheme),
  }
}
export function search(url: Url): String {
  return match url.query {
    None => "",
    Some(query) => "?" + query,
  }
}

export function hostString(url: Url): Result<String, ArithError> {
  return match url.host {
    None => Ok(""),
    Some(h) => host.serialize(host: h),
  }
}
export function parseRequestTarget(target: String): Result<RequestTarget, UrlError> {
  if (target == "*") {
    return Ok(RequestTarget(path: "*", query: ""))
  }

  let first = try charAt(text: target, i: 0) |> result.mapErr(to: toUrlArith)
  if (first == "/") {
    // origin-form: path [?query] — not a full URL; parse as path+query only.
    return parseOriginForm(target)
  }

  // absolute-form: full URL
  let url = try parseAbsolute(input: target)
  let p = try pathname(url) |> result.mapErr(to: toUrlArith)
  let q = match url.query { None => "", Some(query) => query }

  return Ok(RequestTarget(path: p, query: q))
}
// ── Scheme consequences (inlined; no soft unit returns) ────────────────

/// Some(scheme) when the scheme is a WHATWG special scheme.
/// Presence: `if (specialScheme(scheme))` via Option `toBool` (R-TOBOOL).
function specialScheme(scheme: String): Option<String> {
  return match scheme {
    "ftp" | "file" | "http" | "https" | "ws" | "wss" => Some(scheme),
    _ => None,
  }
}

/// Path-separator under the scheme's rules, as Some(c).
/// Presence: `if (pathSepChar(c, scheme: …))` via Option `toBool`.
function pathSepChar(c: String, scheme: String): Option<String> {
  if (specialScheme(scheme)) {
    return c == "/" || c == "\\" ? Some(c) : None
  }

  return c == "/" ? Some(c) : None
}

function queryEncodeSet(scheme: String): EncodeSet {
  return match scheme {
    "ftp" | "file" | "http" | "https" | "ws" | "wss" => EncodeSpecialQuery,
    _ => EncodeQuery,
  }
}

function defaultPort(scheme: String): Option<Int> {
  return match scheme {
    "ftp" => Some(21),
    "http" | "ws" => Some(80),
    "https" | "wss" => Some(443),
    _ => None,
  }
}

// ── Empty URL ──────────────────────────────────────────────────────────

let emptyUrl: Url = Url(
  scheme: "",
  username: "",
  password: "",
  host: None,
  port: None,
  path: PathList([]),
  query: None,
  fragment: None,
)

// ── Basic URL parser ───────────────────────────────────────────────────

type State =
  | SchemeStart
  | Scheme
  | NoScheme
  | SpecialRelativeOrAuthority
  | PathOrAuthority
  | Relative
  | RelativeSlash
  | SpecialAuthoritySlashes
  | SpecialAuthorityIgnoreSlashes
  | Authority
  | Host
  | Port
  | File
  | FileSlash
  | FileHost
  | PathStart
  | Path
  | OpaquePath
  | Query
  | Fragment
  | Finished
  | Fail(UrlError)

type Sighting =
  | Seen
  | NotSeen

type HostBrackets =
  | InsideBrackets
  | OutsideBrackets

type Parser =
  | Parser(
    input: String,
    pointer: Int,
    state: State,
    buffer: String,
    atSign: Sighting,
    passwordToken: Sighting,
    brackets: HostBrackets,
    url: Url,
    base: Option<Url>,
  )

function basicParse(input: String, base: Option<Url>): Result<Url, UrlError> {
  let trimmed = try trimC0Space(text: input) |> result.mapErr(to: toUrlArith)
  let cleaned = try removeAsciiTabNewline(text: trimmed) |> result.mapErr(to: toUrlArith)
  let p = Parser(
    input: cleaned,
    pointer: 0,
    state: SchemeStart,
    buffer: "",
    atSign: NotSeen,
    passwordToken: NotSeen,
    brackets: OutsideBrackets,
    url: emptyUrl,
    base,
  )

  return runParser(p)
}

function runParser(p: Parser): Result<Url, UrlError> {
  return match p.state {
    Finished => Ok(p.url),
    Fail(e) => Err(e),
    _ => {
      let c = try codePointAt(p) |> result.mapErr(to: toUrlArith)
      produce runParser(p: step(p, c))
    },
  }
}

/// Current code point, or empty string for EOF.
function codePointAt(p: Parser): Result<String, ArithError> {
  let len = string.length(of: p.input)
  if (p.pointer >= len) {
    return Ok("")
  }

  return Ok(string.slice(of: p.input, from: p.pointer, to: try p.pointer + 1))
}

/// Slice of `n` code points starting after the current pointer, if in bounds.
function peekAfter(p: Parser, n: Int): Result<Option<String>, ArithError> {
  let from = try p.pointer + 1
  let len = string.length(of: p.input)
  let end = try from + n
  if (end > len) {
    return Ok(None)
  }

  return Ok(Some(string.slice(of: p.input, from, to: end)))
}

/// Fail the parser, preserving the arithmetic error as a URL parse failure.
function failArith(p: Parser, error: ArithError): Parser {
  return withState(p, state: Fail(toUrlArith(error)))
}

function advance(p: Parser): Parser {
  return match p.pointer + 1 {
    Err(noted) => failArith(p, error: noted),
    Ok(next) => Parser(
      input: p.input,
      pointer: next,
      state: p.state,
      buffer: p.buffer,
      atSign: p.atSign,
      passwordToken: p.passwordToken,
      brackets: p.brackets,
      url: p.url,
      base: p.base,
    ),
  }
}

function withState(p: Parser, state: State): Parser {
  return Parser(
    input: p.input,
    pointer: p.pointer,
    state,
    buffer: p.buffer,
    atSign: p.atSign,
    passwordToken: p.passwordToken,
    brackets: p.brackets,
    url: p.url,
    base: p.base,
  )
}

function withBuffer(p: Parser, buffer: String): Parser {
  return Parser(
    input: p.input,
    pointer: p.pointer,
    state: p.state,
    buffer,
    atSign: p.atSign,
    passwordToken: p.passwordToken,
    brackets: p.brackets,
    url: p.url,
    base: p.base,
  )
}

function withUrl(p: Parser, url: Url): Parser {
  return Parser(
    input: p.input,
    pointer: p.pointer,
    state: p.state,
    buffer: p.buffer,
    atSign: p.atSign,
    passwordToken: p.passwordToken,
    brackets: p.brackets,
    url,
    base: p.base,
  )
}

function setFlags(
  p: Parser,
  atSign: Sighting,
  passwordToken: Sighting,
  brackets: HostBrackets,
): Parser {
  return Parser(
    input: p.input,
    pointer: p.pointer,
    state: p.state,
    buffer: p.buffer,
    atSign,
    passwordToken,
    brackets,
    url: p.url,
    base: p.base,
  )
}

function step(p: Parser, c: String): Parser {
  return match p.state {
    SchemeStart => stepSchemeStart(p, c),
    Scheme => stepScheme(p, c),
    NoScheme => stepNoScheme(p, c),
    SpecialRelativeOrAuthority => stepSpecialRelativeOrAuthority(p, c),
    PathOrAuthority => stepPathOrAuthority(p, c),
    Relative => stepRelative(p, c),
    RelativeSlash => stepRelativeSlash(p, c),
    SpecialAuthoritySlashes => stepSpecialAuthoritySlashes(p, c),
    SpecialAuthorityIgnoreSlashes => stepSpecialAuthorityIgnoreSlashes(p, c),
    Authority => stepAuthority(p, c),
    Host => stepHost(p, c),
    Port => stepPort(p, c),
    File => stepFile(p, c),
    FileSlash => stepFileSlash(p, c),
    FileHost => stepFileHost(p, c),
    PathStart => stepPathStart(p, c),
    Path => stepPath(p, c),
    OpaquePath => stepOpaquePath(p, c),
    Query => stepQuery(p, c),
    Fragment => stepFragment(p, c),
    Finished => p,
    Fail(e) => withState(p, state: Fail(e)),
  }
}

// ── State steps ────────────────────────────────────────────────────────

function stepSchemeStart(p: Parser, c: String): Parser {
  return match percent.asciiAlphaLower(ch: c) {
    Some(lower) => {
      let p1 = withBuffer(p, buffer: lower)
      produce p1 |> withState(state: Scheme) |> advance
    },
    None => {
      let p1 = withState(p, state: NoScheme)
      produce p1 |> step(c)
    },
  }
}

function stepScheme(p: Parser, c: String): Parser {
  return match percent.asciiAlphaLower(ch: c) {
    Some(lower) => p |> withBuffer(buffer: p.buffer + lower) |> advance,
    None => {
      if (percent.digitValue(ch: c)) {
        produce p |> withBuffer(buffer: p.buffer + c) |> advance
      }

      if (c == "+" || c == "-" || c == ".") {
        produce p |> withBuffer(buffer: p.buffer + c) |> advance
      }

      if (c == ":") {
        let scheme = p.buffer
        let url1 = setScheme(url: p.url, scheme)
        let p1 = p |> withBuffer(buffer: "") |> withUrl(url: url1)
        if (scheme == "file") {
          produce p1 |> withState(state: File) |> advance
        }

        if (specialScheme(scheme)) {
          produce match p.base {
            Some(baseUrl) => {
              if (baseUrl.scheme == scheme) {
                produce p1 |> withState(state: SpecialRelativeOrAuthority) |> advance
              }

              produce p1 |> withState(state: SpecialAuthoritySlashes) |> advance
            },
            None => p1 |> withState(state: SpecialAuthoritySlashes) |> advance,
          }
        }

        produce match peekAfter(p: p1, n: 1) {
          Err(discarded) => failArith(p: p1, error: discarded),
          Ok(ch) => {
            if ((ch ?? "") == "/") {
              let p2 = p1 |> withState(state: PathOrAuthority)
              produce p2 |> advance |> advance
            }

            let url2 = setPath(url: p1.url, path: PathOpaque(""))
            produce p1 |> withUrl(url: url2) |> withState(state: OpaquePath) |> advance
          },
        }
      }

      // not a scheme — restart as no-scheme
      let p1 = withBuffer(p, buffer: "")
      let p2 = p1 |> withState(state: NoScheme)

      // start over from beginning
      produce Parser(
        input: p2.input,
        pointer: 0,
        state: NoScheme,
        buffer: "",
        atSign: NotSeen,
        passwordToken: NotSeen,
        brackets: OutsideBrackets,
        url: emptyUrl,
        base: p2.base,
      )
    },
  }
}

function stepNoScheme(p: Parser, c: String): Parser {
  return match p.base {
    None => withState(p, state: Fail(UrlMissingScheme)),
    Some(baseUrl) => match baseUrl.path {
      PathOpaque(_) => {
        if (c == "#") {
          let url1 = Url(
            scheme: baseUrl.scheme,
            username: "",
            password: "",
            host: None,
            port: None,
            path: baseUrl.path,
            query: baseUrl.query,
            fragment: Some(""),
          )
          produce p |> withUrl(url: url1) |> withState(state: Fragment) |> advance
        }

        produce withState(
          p,
          state: Fail(UrlParseFailure(message: "missing-scheme-non-relative-URL")),
        )
      },
      PathList(_) => {
        if (baseUrl.scheme == "file") {
          produce p |> withState(state: File) |> step(c)
        }

        produce p |> withState(state: Relative) |> step(c)
      },
    },
  }
}

function stepSpecialRelativeOrAuthority(p: Parser, c: String): Parser {
  if (c == "/") {
    return match peekAfter(p, n: 1) {
      Err(payload) => failArith(p, error: payload),
      Ok(ch) => {
        if ((ch ?? "") == "/") {
          produce p |> withState(state: SpecialAuthorityIgnoreSlashes) |> advance
        }

        produce p |> withState(state: Relative) |> step(c)
      },
    }
  }

  return p |> withState(state: Relative) |> step(c)
}

function stepPathOrAuthority(p: Parser, c: String): Parser {
  if (c == "/") {
    return p |> withState(state: Authority) |> advance
  }

  return p |> withState(state: Path) |> step(c)
}

function stepRelative(p: Parser, c: String): Parser {
  return match p.base {
    None => withState(p, state: Fail(UrlParseFailure(message: "relative-without-base"))),
    Some(baseUrl) => {
      let url0 = setScheme(url: p.url, scheme: baseUrl.scheme)
      if (c == "") {
        let url1 = Url(
          scheme: baseUrl.scheme,
          username: baseUrl.username,
          password: baseUrl.password,
          host: baseUrl.host,
          port: baseUrl.port,
          path: baseUrl.path,
          query: baseUrl.query,
          fragment: None,
        )
        produce p |> withUrl(url: url1) |> withState(state: Finished)
      }

      if (c == "/") {
        produce p |> withUrl(url: url0) |> withState(state: RelativeSlash) |> advance
      }

      if (c == "?") {
        let url1 = Url(
          scheme: baseUrl.scheme,
          username: baseUrl.username,
          password: baseUrl.password,
          host: baseUrl.host,
          port: baseUrl.port,
          path: baseUrl.path,
          query: Some(""),
          fragment: None,
        )
        produce p |> withUrl(url: url1) |> withState(state: Query) |> advance
      }

      if (c == "#") {
        let url1 = Url(
          scheme: baseUrl.scheme,
          username: baseUrl.username,
          password: baseUrl.password,
          host: baseUrl.host,
          port: baseUrl.port,
          path: baseUrl.path,
          query: baseUrl.query,
          fragment: Some(""),
        )
        produce p |> withUrl(url: url1) |> withState(state: Fragment) |> advance
      }

      if (pathSepChar(c, scheme: baseUrl.scheme)) {
        // only `\` for special schemes reaches here ( `/` handled above)
        produce p |> withUrl(url: url0) |> withState(state: RelativeSlash) |> advance
      }

      // copy base, pop last path segment, then path state
      let url1 = Url(
        scheme: baseUrl.scheme,
        username: baseUrl.username,
        password: baseUrl.password,
        host: baseUrl.host,
        port: baseUrl.port,
        path: shortenPath(path: baseUrl.path),
        query: None,
        fragment: None,
      )
      produce p |> withUrl(url: url1) |> withState(state: Path) |> step(c)
    },
  }
}

function stepRelativeSlash(p: Parser, c: String): Parser {
  return match p.base {
    None => withState(p, state: Fail(UrlParseFailure(message: "relative-without-base"))),
    Some(baseUrl) => {
      if (pathSepChar(c, scheme: baseUrl.scheme)) {
        produce p |> withState(state: SpecialAuthorityIgnoreSlashes) |> advance
      }

      let url1 = Url(
        scheme: baseUrl.scheme,
        username: baseUrl.username,
        password: baseUrl.password,
        host: baseUrl.host,
        port: baseUrl.port,
        path: PathList([]),
        query: None,
        fragment: None,
      )
      // keep scheme from base
      let url2 = setScheme(url: url1, scheme: baseUrl.scheme)

      produce p |> withUrl(url: url2) |> withState(state: Path) |> step(c)
    },
  }
}

function stepSpecialAuthoritySlashes(p: Parser, c: String): Parser {
  if (c == "/") {
    return match peekAfter(p, n: 1) {
      Err(seen) => failArith(p, error: seen),
      Ok(ch) => {
        if ((ch ?? "") == "/") {
          produce p |> withState(state: SpecialAuthorityIgnoreSlashes) |> advance
        }

        produce p |> withState(state: SpecialAuthorityIgnoreSlashes) |> step(c)
      },
    }
  }

  return p |> withState(state: SpecialAuthorityIgnoreSlashes) |> step(c)
}

function stepSpecialAuthorityIgnoreSlashes(p: Parser, c: String): Parser {
  if (c != "/" && c != "\\") {
    return p |> withState(state: Authority) |> step(c)
  }

  return advance(p)
}

function stepAuthority(p: Parser, c: String): Parser {
  if (c == "@") {
    let p1 = if (p.atSign == Seen) {
      produce withBuffer(p, buffer: "%40" + p.buffer)
    } else {
      produce p
    }
    let p2 = setFlags(
      p: p1,
      atSign: Seen,
      passwordToken: p1.passwordToken,
      brackets: p1.brackets,
    )
    let applied = applyUserinfoBuffer(p: p2)

    return applied |> withBuffer(buffer: "") |> advance
  }

  if (c == "" || c == "?" || c == "#") {
    return authorityDelimiter(p)
  }

  if (pathSepChar(c, scheme: p.url.scheme)) {
    return authorityDelimiter(p)
  }

  return p |> withBuffer(buffer: p.buffer + c) |> advance
}

function authorityDelimiter(p: Parser): Parser {
  if (p.atSign == Seen && string.length(of: p.buffer) == 0) {
    return withState(p, state: Fail(UrlHostMissing))
  }

  // Rewind to the first character of the authority buffer. Spec uses
  // buffer-size+1 because the main loop always increments after a step;
  // our driver does not auto-increment, so rewind by buffer length only.
  let p1 = rewindBy(p, n: string.length(of: p.buffer))
  return p1 |> withBuffer(buffer: "") |> withState(state: Host)
}

function applyUserinfoBuffer(p: Parser): Parser {
  return applyUserinfoFrom(p, from: 0, username: p.url.username, password: p.url.password)
}

function applyUserinfoFrom(p: Parser, from: Int, username: String, password: String): Parser {
  let len = string.length(of: p.buffer)
  if (from >= len) {
    let url1 = Url(
      scheme: p.url.scheme,
      username,
      password,
      host: p.url.host,
      port: p.url.port,
      path: p.url.path,
      query: p.url.query,
      fragment: p.url.fragment,
    )
    return withUrl(p, url: url1)
  }

  return match from + 1 {
    Err(hit) => failArith(p, error: hit),
    Ok(nextFrom) => {
      let ch = string.slice(of: p.buffer, from, to: nextFrom)
      if (ch == ":" && p.passwordToken == NotSeen) {
        let p1 = setFlags(
          p,
          atSign: p.atSign,
          passwordToken: Seen,
          brackets: p.brackets,
        )
        produce applyUserinfoFrom(p: p1, from: nextFrom, username, password)
      }

      produce match percent.percentEncode(input: ch, set: EncodeUserinfo) {
        Err(noted) => failArith(p, error: noted),
        Ok(encoded) => {
          if (p.passwordToken == Seen) {
            produce applyUserinfoFrom(p, from: nextFrom, username, password: password + encoded)
          }

          produce applyUserinfoFrom(p, from: nextFrom, username: username + encoded, password)
        },
      }
    },
  }
}
function rewindBy(p: Parser, n: Int): Parser {
  return match p.pointer - n {
    Err(seen) => failArith(p, error: seen),
    Ok(ptr) => Parser(
      input: p.input,
      pointer: ptr,
      state: p.state,
      buffer: p.buffer,
      atSign: p.atSign,
      passwordToken: p.passwordToken,
      brackets: p.brackets,
      url: p.url,
      base: p.base,
    ),
  }
}
function stepHost(p: Parser, c: String): Parser {
  if (c == ":" && p.brackets == OutsideBrackets) {
    if (string.length(of: p.buffer) == 0) {
      return withState(p, state: Fail(UrlHostMissing))
    }

    return match parseHostBuffer(buffer: p.buffer, scheme: p.url.scheme) {
      Err(e) => withState(p, state: Fail(e)),
      Ok(parsedHost) => {
        let url1 = setHost(url: p.url, hostValue: Some(parsedHost))
        produce p
          |> withUrl(url: url1)
          |> withBuffer(buffer: "")
          |> withState(state: Port)
          |> advance
      },
    }
  }

  if (c == "" || c == "?" || c == "#") {
    return hostDelimiter(p, c)
  }

  if (pathSepChar(c, scheme: p.url.scheme)) {
    return hostDelimiter(p, c)
  }

  let inside = if (c == "[") {
    produce InsideBrackets
  } else {
    if (c == "]") {
      produce OutsideBrackets
    }

    produce p.brackets
  }
  let p1 = setFlags(
    p,
    atSign: p.atSign,
    passwordToken: p.passwordToken,
    brackets: inside,
  )

  return p1 |> withBuffer(buffer: p1.buffer + c) |> advance
}

function hostDelimiter(p: Parser, c: String): Parser {
  if (specialScheme(scheme: p.url.scheme)) {
    if (string.length(of: p.buffer) == 0) {
      return withState(p, state: Fail(UrlHostMissing))
    }

    return finishHostBuffer(p, c)
  }

  return finishHostBuffer(p, c)
}

function finishHostBuffer(p: Parser, c: String): Parser {
  return match parseHostBuffer(buffer: p.buffer, scheme: p.url.scheme) {
    Err(e) => withState(p, state: Fail(e)),
    Ok(parsedHost) => {
      let url1 = setHost(url: p.url, hostValue: Some(parsedHost))
      let p1 = p |> withUrl(url: url1) |> withBuffer(buffer: "")

      produce p1 |> withState(state: PathStart) |> step(c)
    },
  }
}

function parseHostBuffer(buffer: String, scheme: String): Result<Host, UrlError> {
  let mode = specialScheme(scheme) ? DomainMode : OpaqueMode
  return match host.parse(input: buffer, mode) {
    Ok(h) => Ok(h),
    Err(e) => Err(toUrlHost(error: e)),
  }
}

function stepPort(p: Parser, c: String): Parser {
  if (percent.digitValue(ch: c)) {
    return p |> withBuffer(buffer: p.buffer + c) |> advance
  }

  if (c == "" || c == "?" || c == "#") {
    return portDelimiter(p, c)
  }

  if (pathSepChar(c, scheme: p.url.scheme)) {
    return portDelimiter(p, c)
  }

  return withState(p, state: Fail(UrlParseFailure(message: "port-invalid")))
}

function portDelimiter(p: Parser, c: String): Parser {
  if (string.length(of: p.buffer) != 0) {
    return match parsePortNumber(text: p.buffer) {
      Err(discarded) => failArith(p, error: discarded),
      Ok(None) => withState(p, state: Fail(UrlPortOutOfRange)),
      Ok(Some(port)) => {
        let portOpt = match defaultPort(scheme: p.url.scheme) {
          Some(d) => port == d ? None : Some(port),
          None => Some(port),
        }
        let url1 = setPort(url: p.url, port: portOpt)
        let p1 = p |> withUrl(url: url1) |> withBuffer(buffer: "")

        produce p1 |> withState(state: PathStart) |> step(c)
      },
    }
  }

  return p |> withState(state: PathStart) |> step(c)
}
function parsePortNumber(text: String): Result<Option<Int>, ArithError> {
  return match parseNonNeg(text) {
    Err(e) => Err(e),
    Ok(None) => Ok(None),
    Ok(Some(n)) => n > 65535 ? Ok(None) : Ok(Some(n)),
  }
}
function stepFile(p: Parser, c: String): Parser {
  let url0 = setScheme(url: p.url, scheme: "file")
  let url1 = setHost(url: url0, hostValue: Some(Empty))
  let p0 = withUrl(p, url: url1)
  if (c == "/" || c == "\\") {
    return p0 |> withState(state: FileSlash) |> advance
  }

  return match p0.base {
    Some(baseUrl) => if (baseUrl.scheme == "file") {
      let url2 = Url(
        scheme: "file",
        username: "",
        password: "",
        host: baseUrl.host,
        port: None,
        path: baseUrl.path,
        query: baseUrl.query,
        fragment: None,
      )
      if (c == "?") {
        let url3 = setQuery(url: url2, query: Some(""))
        produce p0 |> withUrl(url: url3) |> withState(state: Query) |> advance
      }

      if (c == "#") {
        let url3 = setFragment(url: url2, fragment: Some(""))
        produce p0 |> withUrl(url: url3) |> withState(state: Fragment) |> advance
      }

      if (c == "") {
        produce p0 |> withUrl(url: url2) |> withState(state: Finished)
      }

      let url3 = setQuery(url: url2, query: None)
      let url4 = setPath(url: url3, path: shortenPath(path: url3.path))

      produce p0 |> withUrl(url: url4) |> withState(state: Path) |> step(c)
    } else {
      produce p0 |> withState(state: Path) |> step(c)
    },
    None => p0 |> withState(state: Path) |> step(c),
  }
}

function stepFileSlash(p: Parser, c: String): Parser {
  if (c == "/" || c == "\\") {
    return p |> withState(state: FileHost) |> advance
  }

  return match p.base {
    Some(baseUrl) => if (baseUrl.scheme == "file") {
      let url1 = setHost(url: p.url, hostValue: baseUrl.host)
      produce p |> withUrl(url: url1) |> withState(state: Path) |> step(c)
    } else {
      produce p |> withState(state: Path) |> step(c)
    },
    None => p |> withState(state: Path) |> step(c),
  }
}

function stepFileHost(p: Parser, c: String): Parser {
  if (c == "" || c == "/" || c == "\\" || c == "?" || c == "#") {
    if (string.length(of: p.buffer) == 0) {
      let url1 = setHost(url: p.url, hostValue: Some(Empty))
      return p
        |> withUrl(url: url1)
        |> withBuffer(buffer: "")
        |> withState(state: PathStart)
        |> step(c)
    }

    return match host.parse(input: p.buffer, mode: DomainMode) {
      Err(e) => withState(p, state: Fail(toUrlHost(error: e))),
      Ok(parsedHost) => {
        let host1 = match parsedHost {
          Domain("localhost") => Empty,
          other => other,
        }
        let url1 = setHost(url: p.url, hostValue: Some(host1))

        produce p
          |> withUrl(url: url1)
          |> withBuffer(buffer: "")
          |> withState(state: PathStart)
          |> step(c)
      },
    }
  }

  return p |> withBuffer(buffer: p.buffer + c) |> advance
}

function stepPathStart(p: Parser, c: String): Parser {
  if (specialScheme(scheme: p.url.scheme)) {
    if (c == "/" || c == "\\") {
      return p |> withState(state: Path) |> advance
    }

    return p |> withState(state: Path) |> step(c)
  }

  if (c == "?") {
    let url1 = setQuery(url: p.url, query: Some(""))
    return p |> withUrl(url: url1) |> withState(state: Query) |> advance
  }

  if (c == "#") {
    let url1 = setFragment(url: p.url, fragment: Some(""))
    return p |> withUrl(url: url1) |> withState(state: Fragment) |> advance
  }

  if (c != "") {
    if (c != "/") {
      return p |> withState(state: Path) |> step(c)
    }

    return p |> withState(state: Path) |> advance
  }

  return withState(p, state: Finished)
}

function stepPath(p: Parser, c: String): Parser {
  if (c == "" || c == "?" || c == "#") {
    return pathDelimiter(p, c)
  }

  if (pathSepChar(c, scheme: p.url.scheme)) {
    return pathDelimiter(p, c)
  }

  return match percent.percentEncode(input: c, set: EncodePath) {
    Err(payload) => failArith(p, error: payload),
    Ok(encoded) => p |> withBuffer(buffer: p.buffer + encoded) |> advance,
  }
}
function pathDelimiter(p: Parser, c: String): Parser {
  // flush buffer as segment
  let p1 = flushPathSegment(p)
  if (pathSepChar(c, scheme: p1.url.scheme)) {
    return p1 |> withBuffer(buffer: "") |> advance
  }

  if (c == "?") {
    let url1 = setQuery(url: p1.url, query: Some(""))
    return p1 |> withBuffer(buffer: "") |> withUrl(url: url1) |> withState(state: Query) |> advance
  }

  if (c == "#") {
    let url1 = setFragment(url: p1.url, fragment: Some(""))
    return p1
      |> withBuffer(buffer: "")
      |> withUrl(url: url1)
      |> withState(state: Fragment)
      |> advance
  }

  // EOF
  return p1 |> withBuffer(buffer: "") |> withState(state: Finished)
}

/// Kind only — literal text is the original buffer segment (not lowercased).
type PathSegmentKind =
  | DoubleDot
  | SingleDot
  | LiteralSegment

function pathSegmentKind(seg: String): Result<PathSegmentKind, ArithError> {
  let lower = try percent.asciiLower(text: seg)
  return Ok(
    match lower {
      ".." => DoubleDot,
      "%2e." => DoubleDot,
      ".%2e" => DoubleDot,
      "%2e%2e" => DoubleDot,
      "." => SingleDot,
      "%2e" => SingleDot,
      _ => LiteralSegment,
    },
  )
}
function flushPathSegment(p: Parser): Parser {
  let seg = p.buffer
  return match pathSegmentKind(seg) {
    Err(hit) => failArith(p, error: hit),
    Ok(DoubleDot) => {
      // Empty PathList after shorten serializes as `/` for special schemes
      // (see serializePathList); no phantom "" segment.
      let path1 = shortenPath(path: p.url.path)
      produce withUrl(p, url: setPath(url: p.url, path: path1))
    },
    Ok(SingleDot) => {
      // Single-dot is a no-op on the path list; empty still serializes as `/`.
      produce withUrl(p, url: setPath(url: p.url, path: p.url.path))
    },
    Ok(LiteralSegment) => match appendSegment(path: p.url.path, seg) {
      Err(e) => withState(p, state: Fail(e)),
      Ok(path1) => withUrl(p, url: setPath(url: p.url, path: path1)),
    },
  }
}
function shortenPath(path: Path): Path {
  return match path {
    PathOpaque(s) => PathOpaque(s),
    PathList(segs) => PathList(list.dropLast(of: segs)),
  }
}

/// Append a path-list segment. Opaque paths cannot gain segments (parser invariant).
function appendSegment(path: Path, seg: String): Result<Path, UrlError> {
  return match path {
    PathOpaque(opaque) => Err(
      UrlParseFailure(message: "cannot append path segment to opaque path: " + opaque),
    ),
    PathList(segs) => Ok(PathList(list.append(item: seg, onto: segs))),
  }
}

function stepOpaquePath(p: Parser, c: String): Parser {
  if (c == "?") {
    let url1 = setQuery(url: p.url, query: Some(""))
    return p |> withUrl(url: url1) |> withState(state: Query) |> advance
  }

  if (c == "#") {
    let url1 = setFragment(url: p.url, fragment: Some(""))
    return p |> withUrl(url: url1) |> withState(state: Fragment) |> advance
  }

  if (c == "") {
    return withState(p, state: Finished)
  }

  return match percent.percentEncode(input: c, set: EncodeC0) {
    Err(seen) => failArith(p, error: seen),
    Ok(encoded) => match p.url.path {
      PathOpaque(s) => {
        let path1 = PathOpaque(s + encoded)
        produce p |> withUrl(url: setPath(url: p.url, path: path1)) |> advance
      },
      PathList(segs) => withState(
        p,
        state: Fail(
          UrlParseFailure(message: "opaque-path state must not hold PathList: " + inspect(segs)),
        ),
      ),
    },
  }
}
function stepQuery(p: Parser, c: String): Parser {
  if (c == "" || c == "#") {
    let set = queryEncodeSet(scheme: p.url.scheme)
    return match percent.percentEncode(input: p.buffer, set) {
      Err(discarded) => failArith(p, error: discarded),
      Ok(encoded) => {
        let url1 = setQuery(url: p.url, query: Some(encoded))
        let p1 = p |> withUrl(url: url1) |> withBuffer(buffer: "")
        if (c == "#") {
          let url2 = setFragment(url: p1.url, fragment: Some(""))
          produce p1 |> withUrl(url: url2) |> withState(state: Fragment) |> advance
        }

        produce p1 |> withState(state: Finished)
      },
    }
  }

  return p |> withBuffer(buffer: p.buffer + c) |> advance
}
function stepFragment(p: Parser, c: String): Parser {
  if (c == "") {
    return match percent.percentEncode(input: p.buffer, set: EncodeFragment) {
      Err(hit) => failArith(p, error: hit),
      Ok(encoded) => {
        let url1 = setFragment(url: p.url, fragment: Some(encoded))
        produce p |> withUrl(url: url1) |> withState(state: Finished)
      },
    }
  }

  return p |> withBuffer(buffer: p.buffer + c) |> advance
}
// ── URL field setters ──────────────────────────────────────────────────

function setScheme(url: Url, scheme: String): Url {
  return Url(
    scheme,
    username: url.username,
    password: url.password,
    host: url.host,
    port: url.port,
    path: url.path,
    query: url.query,
    fragment: url.fragment,
  )
}

function setHost(url: Url, hostValue: Option<Host>): Url {
  return Url(
    scheme: url.scheme,
    username: url.username,
    password: url.password,
    host: hostValue,
    port: url.port,
    path: url.path,
    query: url.query,
    fragment: url.fragment,
  )
}

function setPort(url: Url, port: Option<Int>): Url {
  return Url(
    scheme: url.scheme,
    username: url.username,
    password: url.password,
    host: url.host,
    port,
    path: url.path,
    query: url.query,
    fragment: url.fragment,
  )
}

function setPath(url: Url, path: Path): Url {
  return Url(
    scheme: url.scheme,
    username: url.username,
    password: url.password,
    host: url.host,
    port: url.port,
    path,
    query: url.query,
    fragment: url.fragment,
  )
}

function setQuery(url: Url, query: Option<String>): Url {
  return Url(
    scheme: url.scheme,
    username: url.username,
    password: url.password,
    host: url.host,
    port: url.port,
    path: url.path,
    query,
    fragment: url.fragment,
  )
}

function setFragment(url: Url, fragment: Option<String>): Url {
  return Url(
    scheme: url.scheme,
    username: url.username,
    password: url.password,
    host: url.host,
    port: url.port,
    path: url.path,
    query: url.query,
    fragment,
  )
}

// ── Serializer helpers ─────────────────────────────────────────────────

function serializeAuthority(url: Url, hostValue: Host): Result<String, ArithError> {
  let cred = if (string.length(of: url.username) == 0 && string.length(of: url.password) == 0) {
    produce ""
  } else {
    let pass = if (string.length(of: url.password) == 0) {
      produce ""
    } else {
      produce ":" + url.password
    }
    produce url.username + pass + "@"
  }
  let h = try host.serialize(host: hostValue)
  let port = match url.port {
    None => "",
    Some(number) => ":" + int.toString(of: number),
  }

  return Ok(cred + h + port)
}
type HostPresence =
  | HostAbsent
  | HostPresent

function appendPathSerial(out: String, url: Url, presence: HostPresence): Result<String, ArithError> {
  return match url.path {
    PathOpaque(s) => Ok(out + s),
    PathList(segs) => {
      if (specialScheme(scheme: url.scheme)) {
        let path = try serializePathList(segs, scheme: url.scheme)
        produce Ok(out + path)
      }

      let n = try list.length(of: segs)
      if (presence == HostAbsent && n > 1) {
        produce match list.head(of: segs) {
          Some("") => {
            // prevent accidental authority
            let path = try serializePathList(segs, scheme: url.scheme)
            produce Ok(out + "/." + path)
          },
          _ => {
            let path = try serializePathList(segs, scheme: url.scheme)
            produce Ok(out + path)
          },
        }
      }

      let path = try serializePathList(segs, scheme: url.scheme)
      produce Ok(out + path)
    },
  }
}
function serializePathList(segs: List<String>, scheme: String): Result<String, ArithError> {
  let n = try list.length(of: segs)
  if (n == 0) {
    return Ok(specialScheme(scheme) ? "/" : "")
  }

  return Ok(serializePathFrom(segs, acc: ""))
}
function serializePathFrom(segs: List<String>, acc: String): String {
  return match segs {
    [] => acc,
    [s, ...rest] => serializePathFrom(segs: rest, acc: acc + "/" + s),
  }
}

function appendQuery(out: String, query: Option<String>): String {
  return match query {
    None => out,
    Some(value) => out + "?" + value,
  }
}

function appendFragment(out: String, fragment: Option<String>): String {
  return match fragment {
    None => out,
    Some(value) => out + "#" + value,
  }
}

// ── Origin-form request target ─────────────────────────────────────────

/// Origin-form is a single absolute-path [`?query`]: starts with `/` but must
/// not be a network-path reference (`//…` or `/\…`). Those look like authority
/// and must not be accepted as request-targets (HTTP request-smuggling risk).
function parseOriginForm(target: String): Result<RequestTarget, UrlError> {
  // Split on first ? ; path must be a single absolute-path (not // or /\)
  let qAt = try indexOf(hay: target, needle: "?") |> result.mapErr(to: toUrlArith)
  return match qAt {
    None => {
      let path = try originFormPath(path: target)
      // Normalize path via a synthetic absolute parse; fail closed on error.
      produce match parseAbsolute(input: "http://_placeholder.invalid" + path) {
        Err(e) => Err(asRequestTargetError(error: e)),
        Ok(url) => {
          let p = try pathname(url) |> result.mapErr(to: toUrlArith)
          produce Ok(RequestTarget(path: p, query: ""))
        },
      }
    },
    Some(q) => {
      let qNext = try q + 1 |> result.mapErr(to: toUrlArith)
      let pathPart = string.slice(of: target, from: 0, to: q)
      let queryPart = string.slice(of: target, from: qNext, to: string.length(of: target))
      let path = try originFormPath(path: pathPart)

      produce match parseAbsolute(input: "http://_placeholder.invalid" + path + "?" + queryPart) {
        Err(e) => Err(asRequestTargetError(error: e)),
        Ok(url) => {
          let qOut = match url.query | None => "" | Some(s) => s
          let p = try pathname(url) |> result.mapErr(to: toUrlArith)

          produce Ok(RequestTarget(path: p, query: qOut))
        },
      }
    },
  }
}

function originFormPath(path: String): Result<String, UrlError> {
  let first = try charAt(text: path, i: 0) |> result.mapErr(to: toUrlArith)
  if (string.length(of: path) == 0 || first != "/") {
    return Err(UrlInvalidRequestTarget)
  }

  let second = try charAt(text: path, i: 1) |> result.mapErr(to: toUrlArith)
  if (second == "/" || second == "\\") {
    return Err(UrlInvalidRequestTarget)
  }

  return Ok(path)
}
// ── String utilities ───────────────────────────────────────────────────

function charAt(text: String, i: Int): Result<String, ArithError> {
  if (i < 0 || i >= string.length(of: text)) {
    return Ok("")
  }

  return Ok(string.slice(of: text, from: i, to: try i + 1))
}
function indexOf(hay: String, needle: String): Result<Option<Int>, ArithError> {
  return indexOfFrom(hay, needle, from: 0)
}
function indexOfFrom(hay: String, needle: String, from: Int): Result<Option<Int>, ArithError> {
  let hLen = string.length(of: hay)
  let nLen = string.length(of: needle)
  let end = try from + nLen
  if (end > hLen) {
    return Ok(None)
  }

  let piece = string.slice(of: hay, from, to: end)
  if (piece == needle) {
    return Ok(Some(from))
  }

  return indexOfFrom(hay, needle, from: try from + 1)
}
function trimC0Space(text: String): Result<String, ArithError> {
  let start = try skipC0SpaceStart(text, from: 0)
  let end = try skipC0SpaceEnd(text, to: string.length(of: text))
  if (start >= end) {
    return Ok("")
  }

  return Ok(string.slice(of: text, from: start, to: end))
}

function skipC0SpaceStart(text: String, from: Int): Result<Int, ArithError> {
  let len = string.length(of: text)
  if (from >= len) {
    return Ok(from)
  }

  let ch = try charAt(text, i: from)
  return match ch {
    "\u{0}" | "\u{1}" | "\u{2}" | "\u{3}" | "\u{4}" | "\u{5}" | "\u{6}" | "\u{7}" | "\u{8}" | "\u{9}" | "\n" | "\u{B}" | "\u{C}" | "\u{D}" | "\u{E}" | "\u{F}" | "\u{10}" | "\u{11}" | "\u{12}" | "\u{13}" | "\u{14}" | "\u{15}" | "\u{16}" | "\u{17}" | "\u{18}" | "\u{19}" | "\u{1A}" | "\u{1B}" | "\u{1C}" | "\u{1D}" | "\u{1E}" | "\u{1F}" | " " => skipC0SpaceStart(
      text,
      from: try from + 1,
    ),
    _ => Ok(from),
  }
}
function skipC0SpaceEnd(text: String, to: Int): Result<Int, ArithError> {
  if (to <= 0) {
    return Ok(0)
  }

  let prev = try to - 1
  let ch = try charAt(text, i: prev)

  return match ch {
    "\u{0}" | "\u{1}" | "\u{2}" | "\u{3}" | "\u{4}" | "\u{5}" | "\u{6}" | "\u{7}" | "\u{8}" | "\u{9}" | "\n" | "\u{B}" | "\u{C}" | "\u{D}" | "\u{E}" | "\u{F}" | "\u{10}" | "\u{11}" | "\u{12}" | "\u{13}" | "\u{14}" | "\u{15}" | "\u{16}" | "\u{17}" | "\u{18}" | "\u{19}" | "\u{1A}" | "\u{1B}" | "\u{1C}" | "\u{1D}" | "\u{1E}" | "\u{1F}" | " " => skipC0SpaceEnd(
      text,
      to: prev,
    ),
    _ => Ok(to),
  }
}
function removeAsciiTabNewline(text: String): Result<String, ArithError> {
  return removeTabNlFrom(text, from: 0, acc: "")
}
function removeTabNlFrom(text: String, from: Int, acc: String): Result<String, ArithError> {
  let len = string.length(of: text)
  if (from >= len) {
    return Ok(acc)
  }

  let ch = try charAt(text, i: from)
  if (ch == "\u{9}" || ch == "\n" || ch == "\u{D}") {
    return removeTabNlFrom(text, from: try from + 1, acc)
  }

  return removeTabNlFrom(text, from: try from + 1, acc: acc + ch)
}
function parseNonNeg(text: String): Result<Option<Int>, ArithError> {
  if (string.length(of: text) == 0) {
    return Ok(None)
  }

  return parseNonNegFrom(text, from: 0, acc: 0)
}
function parseNonNegFrom(text: String, from: Int, acc: Int): Result<Option<Int>, ArithError> {
  let len = string.length(of: text)
  if (from >= len) {
    return Ok(Some(acc))
  }

  let ch = try charAt(text, i: from)
  return match percent.digitValue(ch) {
    None => Ok(None),
    Some(d) => {
      let scaled = try acc * 10
      let next = try scaled + d

      produce parseNonNegFrom(text, from: try from + 1, acc: next)
    },
  }
}
