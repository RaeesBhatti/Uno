// uno:text/glob — glob patterns matched without backtracking in O(text × pattern) time.
//
// Syntax: `*` (any run of code points), `?` (one code point), `[abc]`,
// `[a-z]`, `[!a-z]` / `[^a-z]` (a `]` first in a class is literal), and `\`
// escaping the next code point. `matchesPath` additionally splits pattern and
// path on `/`: there `*`, `?` and classes never match `/`, and a segment that
// is exactly `**` (globstar) matches zero or more whole path segments, so
// `a/**/b` matches `a/b` and `a/x/y/b`, and `a/**` matches `a` and `a/x`.
// No other path rule applies (dot files are ordinary names).

import { Keep, Drop } from "uno:core"
import "uno:int" as int
import "uno:list" as list
import "uno:string" as string

export type GlobError = GlobError(message: String)

/// `matches` / `matchesPath` answer.
export type GlobMatch = | Matched | NotMatched

type CodeRange = CodeRange(low: Int, high: Int)

type Token =
  | Literal(Int)
  | AnyChar
  | Star
  | Class(negated: Negation, ranges: List<CodeRange>)

type Negation = | Inclusive | Negated

// A star-free run of tokens and the number of code points it matches.
type Piece = Piece(units: List<Token>, length: Int)

// Tokens split at stars: either one exact piece, or a prefix piece, the
// pieces between stars, and a suffix piece.
type Shape =
  | Exact(Piece)
  | Starred(first: Piece, middle: List<Piece>, last: Piece)

type Segment =
  | Globstar
  | Part(Shape)

/// A compiled pattern.
export type Glob = Glob(private shape: Shape, private segments: List<Segment>)

type Step = | Advance | Reject

type Remaining = Remaining(rest: List<Int>, available: Int)

type Parsed = Parsed(token: Token, rest: List<Int>, at: Int)

type ClassParse = ClassParse(ranges: List<CodeRange>, rest: List<Int>, at: Int)

type ClassItem = ClassItem(value: Int, rest: List<Int>, at: Int)

/// Rejects an unclosed `[`, a trailing unescaped `\` and inverted ranges such
/// as `[z-a]`.
export function compile(pattern: String): Result<Glob, GlobError> {
  let tokens = try parseTokens(rest: string.codePoints(of: pattern), at: 0, reversed: [])
  return Ok(Glob(shape: shapeOf(tokens: tokens), segments: splitSegments(rest: tokens, current: [], reversed: [])))
}

/// Whole-string match; `*` and `?` match any code point, including `/`.
export function matches(pattern: Glob, text: String): GlobMatch {
  return matchShape(shape: pattern.shape, text: text)
}

/// POSIX path match: `/`-separated segments with `**` globstar segments.
/// "" matches only patterns without a `/`.
export function matchesPath(pattern: Glob, path: String): GlobMatch {
  // The empty path has no `/`, so no pattern with a separator (`/**`,
  // `**/`, `/`) can match it even though its segments could all be empty.
  if (path == "" && list.length(of: pattern.segments) != Ok(1)) {
    return NotMatched
  }
  return simulate(
    segments: pattern.segments,
    inputs: string.split(of: path, separator: "/"),
    states: initialStates(segments: pattern.segments, carry: Reached, reversed: []),
  )
}

// Star-separated pieces match greedily at their leftmost positions, which is
// complete for globs: no backtracking, O(text × pattern) comparisons.
function matchShape(shape: Shape, text: String): GlobMatch {
  let length = string.length(of: text)
  let codes = string.codePoints(of: text)
  return match shape {
    Exact(piece) => if (piece.length == length && pieceAt(units: piece.units, rest: codes) == Advance) {
      produce Matched
    } else {
      produce NotMatched
    },
    Starred(first, middle, last) => {
      let available = minus(left: length, right: plus(left: first.length, right: last.length))
      // The anchored ends are checked first; the suffix is read by slicing
      // rather than walking the whole code-point list.
      produce if (available < 0
        || pieceAt(units: first.units, rest: codes) == Reject
        || pieceAt(units: last.units, rest: string.codePoints(of: string.slice(of: text, from: minus(left: length, right: last.length), to: length))) == Reject) {
        produce NotMatched
      } else {
        produce match findPieces(pieces: middle, remaining: Remaining(rest: drop(of: codes, count: first.length), available: available)) {
          None => NotMatched,
          Some(_) => Matched,
        }
      }
    },
  }
}

function findPieces(pieces: List<Piece>, remaining: Remaining): Option<Remaining> {
  return match pieces {
    [] => Some(remaining),
    [piece, ...rest] => match findPiece(piece: piece, rest: remaining.rest, available: remaining.available) {
      None => None,
      Some(after) => findPieces(pieces: rest, remaining: after),
    },
  }
}

// Leftmost occurrence of `piece` within the next `available` code points.
function findPiece(piece: Piece, rest: List<Int>, available: Int): Option<Remaining> {
  if (available < piece.length) {
    return None
  }
  if (pieceAt(units: piece.units, rest: rest) == Advance) {
    return Some(Remaining(rest: drop(of: rest, count: piece.length), available: minus(left: available, right: piece.length)))
  }
  return match rest {
    [] => None,
    [_, ...tail] => findPiece(piece: piece, rest: tail, available: minus(left: available, right: 1)),
  }
}

// Whether `units` match the code points at the start of `rest`.
function pieceAt(units: List<Token>, rest: List<Int>): Step {
  return match units {
    [] => Advance,
    [unit, ...moreUnits] => match rest {
      [] => Reject,
      [value, ...tail] => {
        let step = match unit {
          Literal(expected) => if (expected == value) { produce Advance } else { produce Reject },
          AnyChar | Star => Advance,
          Class(negated, ranges) => classStep(negated: negated, ranges: ranges, value: value),
        }
        produce match step {
          Advance => pieceAt(units: moreUnits, rest: tail),
          Reject => Reject,
        }
      },
    },
  }
}

function drop(of: List<Int>, count: Int): List<Int> {
  if (count <= 0) {
    return of
  }
  return match of {
    [] => [],
    [_, ...rest] => drop(of: rest, count: minus(left: count, right: 1)),
  }
}

/// Whether the pattern NFA occupies a node.
type NodeState =
  | Reached
  | Unreached

// Segment-level NFA: one flag per pattern segment plus a final accepting
// flag. A globstar consumes any path segment while staying put and may also
// be skipped, so the work is O(path segments × pattern segments) matches.
function simulate(segments: List<Segment>, inputs: List<String>, states: List<NodeState>): GlobMatch {
  return match inputs {
    [] => match list.last(of: states) {
      Some(Reached) => Matched,
      _ => NotMatched,
    },
    [input, ...rest] => {
      let next = stepStates(segments: segments, states: states, input: input, carry: Unreached, progress: Unreached, reversed: [])
      produce if (next.progress == Reached) {
        produce simulate(segments: segments, inputs: rest, states: next.states)
      } else {
        produce NotMatched
      }
    },
  }
}

type Stepped = Stepped(states: List<NodeState>, progress: NodeState)

function initialStates(segments: List<Segment>, carry: NodeState, reversed: List<NodeState>): List<NodeState> {
  return match segments {
    [] => list.reverse(of: list.prepend(item: carry, onto: reversed)),
    [segment, ...rest] => initialStates(
      segments: rest,
      carry: segment == Globstar ? carry : Unreached,
      reversed: list.prepend(item: carry, onto: reversed),
    ),
  }
}

function stepStates(
  segments: List<Segment>,
  states: List<NodeState>,
  input: String,
  carry: NodeState,
  progress: NodeState,
  reversed: List<NodeState>,
): Stepped {
  return match states {
    // Unreachable: there is one more state than there are segments.
    [] => Stepped(states: list.reverse(of: reversed), progress: progress),
    [current, ...restStates] => match segments {
      [] => Stepped(states: list.reverse(of: list.prepend(item: carry, onto: reversed)), progress: carry == Reached ? Reached : progress),
      [segment, ...restSegments] => {
        let now = segment == Globstar && current == Reached ? Reached : carry
        let consumed = current == Reached && match segment {
          Globstar => false,
          Part(shape) => matchShape(shape: shape, text: input) == Matched,
        }
        produce stepStates(
          segments: restSegments,
          states: restStates,
          input: input,
          carry: consumed || (now == Reached && segment == Globstar) ? Reached : Unreached,
          progress: now == Reached ? Reached : progress,
          reversed: list.prepend(item: now, onto: reversed),
        )
      },
    },
  }
}

function classStep(negated: Negation, ranges: List<CodeRange>, value: Int): Step {
  let inside = list.filter(over: ranges, where: (range: CodeRange) => value >= range.low && value <= range.high ? Keep : Drop) != []
  return match negated {
    Inclusive => if (inside) { produce Advance } else { produce Reject },
    Negated => if (inside) { produce Reject } else { produce Advance },
  }
}

function shown(codePoint: Int): String {
  return match string.fromCodePoint(of: codePoint) {
    Ok(text) => text,
    Err(_) => "code point " + int.toString(of: codePoint),
  }
}

function shapeOf(tokens: List<Token>): Shape {
  let pieces = list.map(
    over: splitAtStars(rest: tokens, current: [], reversed: []),
    transform: (units) => Piece(units: units, length: match list.length(of: units) {
      Ok(value) => value,
      Err(_) => 0,
    }),
  )
  return match pieces {
    [single] => Exact(single),
    [first, ...rest] => match list.last(of: rest) {
      Some(last) => Starred(first: first, middle: list.dropLast(of: rest), last: last),
      None => Exact(first),
    },
    // Unreachable: a split always yields at least one piece.
    [] => Exact(Piece(units: [], length: 0)),
  }
}

// Star-free runs between stars; n stars give n + 1 (possibly empty) runs.
function splitAtStars(rest: List<Token>, current: List<Token>, reversed: List<List<Token>>): List<List<Token>> {
  return match rest {
    [] => list.reverse(of: list.prepend(item: list.reverse(of: current), onto: reversed)),
    [Star, ...tail] => splitAtStars(rest: tail, current: [], reversed: list.prepend(item: list.reverse(of: current), onto: reversed)),
    [token, ...tail] => splitAtStars(rest: tail, current: list.prepend(item: token, onto: current), reversed: reversed),
  }
}

function parseTokens(rest: List<Int>, at: Int, reversed: List<Token>): Result<List<Token>, GlobError> {
  return match rest {
    [] => Ok(list.reverse(of: reversed)),
    [value, ...tail] => {
      let parsed = try parseToken(value: value, rest: tail, at: at)
      produce parseTokens(rest: parsed.rest, at: parsed.at, reversed: list.prepend(item: parsed.token, onto: reversed))
    },
  }
}

// `at` is the code-point index of `value` in the pattern, for messages.
function parseToken(value: Int, rest: List<Int>, at: Int): Result<Parsed, GlobError> {
  let next = plus(left: at, right: 1)
  return match value {
    42 => Ok(Parsed(token: Star, rest: rest, at: next)),
    63 => Ok(Parsed(token: AnyChar, rest: rest, at: next)),
    92 => match rest {
      [] => Err(GlobError(message: "trailing unescaped backslash at index " + int.toString(of: at))),
      [escaped, ...tail] => Ok(Parsed(token: Literal(escaped), rest: tail, at: plus(left: next, right: 1))),
    },
    91 => {
      let negated = match rest {
        [33, ..._] | [94, ..._] => Negated,
        _ => Inclusive,
      }
      let body = match negated {
        Negated => dropFirst(of: rest),
        Inclusive => rest,
      }
      let bodyAt = match negated {
        Negated => plus(left: next, right: 1),
        Inclusive => next,
      }
      let parsed = try parseClass(rest: body, at: bodyAt, start: at, first: ClassStart, reversed: [])
      produce Ok(Parsed(token: Class(negated: negated, ranges: parsed.ranges), rest: parsed.rest, at: parsed.at))
    },
    _ => Ok(Parsed(token: Literal(value), rest: rest, at: next)),
  }
}

/// Where a class member is read: a leading `]` is a literal, a later one closes.
type ClassPosition =
  | ClassStart
  | ClassInterior

function parseClass(
  rest: List<Int>,
  at: Int,
  start: Int,
  first: ClassPosition,
  reversed: List<CodeRange>,
): Result<ClassParse, GlobError> {
  return match rest {
    [] => Err(GlobError(message: "unclosed character class starting at index " + int.toString(of: start))),
    [93, ...tail] if first == ClassInterior => Ok(ClassParse(ranges: list.reverse(of: reversed), rest: tail, at: plus(left: at, right: 1))),
    _ => {
      let low = try classItem(rest: rest, at: at, start: start)
      produce match low.rest {
        [45, 93, ..._] | [45] => parseClass(
          rest: low.rest,
          at: low.at,
          start: start,
          first: ClassInterior,
          reversed: list.prepend(item: CodeRange(low: low.value, high: low.value), onto: reversed),
        ),
        [45, ...tail] => {
          let high = try classItem(rest: tail, at: plus(left: low.at, right: 1), start: start)
          produce if (high.value < low.value) {
            produce Err(GlobError(
              message: "inverted range " + shown(codePoint: low.value) + "-" + shown(codePoint: high.value) + " in character class at index " + int.toString(of: start),
            ))
          } else {
            produce parseClass(
              rest: high.rest,
              at: high.at,
              start: start,
              first: ClassInterior,
              reversed: list.prepend(item: CodeRange(low: low.value, high: high.value), onto: reversed),
            )
          }
        },
        _ => parseClass(
          rest: low.rest,
          at: low.at,
          start: start,
          first: ClassInterior,
          reversed: list.prepend(item: CodeRange(low: low.value, high: low.value), onto: reversed),
        ),
      }
    },
  }
}

function classItem(rest: List<Int>, at: Int, start: Int): Result<ClassItem, GlobError> {
  return match rest {
    [] => Err(GlobError(message: "unclosed character class starting at index " + int.toString(of: start))),
    [92] => Err(GlobError(message: "trailing unescaped backslash at index " + int.toString(of: at))),
    [92, escaped, ...tail] => Ok(ClassItem(value: escaped, rest: tail, at: plus(left: at, right: 2))),
    [value, ...tail] => Ok(ClassItem(value: value, rest: tail, at: plus(left: at, right: 1))),
  }
}

// Path segments split at every literal `/`; a segment of exactly `**` is a globstar.
function splitSegments(rest: List<Token>, current: List<Token>, reversed: List<Segment>): List<Segment> {
  return match rest {
    [] => list.reverse(of: list.prepend(item: segmentOf(reversedTokens: current), onto: reversed)),
    [Literal(47), ...tail] => splitSegments(
      rest: tail,
      current: [],
      reversed: list.prepend(item: segmentOf(reversedTokens: current), onto: reversed),
    ),
    [token, ...tail] => splitSegments(rest: tail, current: list.prepend(item: token, onto: current), reversed: reversed),
  }
}

function segmentOf(reversedTokens: List<Token>): Segment {
  return match reversedTokens {
    [Star, Star] => Globstar,
    _ => Part(shapeOf(tokens: list.reverse(of: reversedTokens))),
  }
}

function dropFirst(of: List<Int>): List<Int> {
  return match of {
    [] => [],
    [_, ...rest] => rest,
  }
}

function plus(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => left,
  }
}

function minus(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => left,
  }
}
