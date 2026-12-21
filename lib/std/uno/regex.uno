// uno:regex — RE2-style regular expressions run on a Pike VM (Thompson NFA
// simulation with submatch tracking). It never backtracks: one `find`,
// `isMatch` or `replace` takes O(text × program) time. `findAll`,
// `replaceAll` and `split` restart the search after each match, so like Go's
// regexp their worst case is O(matches × text × program).
//
// The VM runs over the UTF-8 bytes with an ASCII fast path. Before running
// it, a search checks that the longest literals the pattern requires (up to
// `maxRequired` of them) occur in the rest of the text, and while no thread
// is alive it skips to the next byte where a match can start (literal prefix
// via `bytes.indexOf`, otherwise per-position byte tables for the pattern's
// leading classes). A lone thread in a chain of consuming instructions steps
// without the epsilon closure, and a trailing greedy single-class loop
// (`[^\n]+`) is skipped in one scan.
//
// Syntax (positions and lengths count code points):
// - literals; `.` (any code point except "\n"); `^` / `$` (start / end of text)
// - escapes: `\n \r \t \f \v`, `\d \D` ([0-9]), `\w \W` ([0-9A-Za-z_]),
//   `\s \S` ([\t\n\f\r ]), and `\` before any ASCII punctuation
// - classes: `[abc]`, `[a-z]`, `[^a-z]`, escapes inside (a leading `]` is literal)
// - `*`, `+`, `?`, lazy `*?`, `+?`, `??`, `{m}`, `{m,}`, `{m,n}` (+ lazy `?`);
//   counts are at most 1000; a `{` not forming a repetition is literal, and
//   a repetition with nothing to repeat (`*a`, `{2}`) is an error
// - alternation `|`, capturing groups `(...)` numbered 1..N, `(?:...)`
// Matches are leftmost-first: the overall match and captures a backtracking
// engine would pick, except (as in RE2) for quantified sub-expressions that
// can match the empty string, and for groups inside a quantifier, which keep
// their last participating capture instead of ECMAScript's per-iteration
// reset. Compiled programs are capped at 20000 units (one per instruction
// plus one per character-class range) and groups may nest 200 deep; larger
// patterns are RegexErrors.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import { type Ordering, Less, Equal, Greater } from "uno:core"
import "uno:int" as int
import "uno:list" as list
import "uno:option" as option
import "uno:string" as string

export type RegexError = RegexError(message: String)

/// A match: code-point `start` / `end` in the searched text, the matched
/// `text`, and capture groups 1..N (None for a group that did not take part).
export type Match = Match(start: Int, end: Int, text: String, groups: List<Option<String>>)

/// `isMatch` answer.
export type RegexMatch = | Found | NotFound

/// A compiled pattern.
export type Regex = Regex(private code: Bytes, private divisor: Int, private groups: Int, private accelerator: Accelerator)

type Greed = | Greedy | Lazy

type CodeRange = CodeRange(low: Int, high: Int)

type Node =
  | Empty
  | Char(Int)
  | AnyButNewline
  | Set(ranges: Ranges, count: Int)
  | TextStart
  | TextEnd
  | Concat(List<Node>)
  | Alternate(List<Node>)
  | Group(index: Int, node: Node)
  | Repeat(node: Node, min: Int, max: Option<Int>, greed: Greed)

type Source = Source(rest: List<Int>, at: Int, groups: Int, depth: Int)

type Parsed = Parsed(node: Node, source: Source)

type Quantified = Quantified(min: Int, max: Option<Int>, source: Source)

type ClassPart = ClassPart(ranges: List<CodeRange>, single: Option<Int>, source: Source)

// Patterns compile to a list of `Inst`s, which `flatten` packs into one Bytes
// value that the VM reads with fixed offsets (see `flatten`).
//
// Instruction `op` codes, with operands `a` / `b`:
//   opChar   a = code point, b = next pc     opAny     b = next pc
//   opSet    ranges, b = next pc             opSplit   a = preferred, b = other
//   opJump   a = target                      opSave    a = slot, b = next pc
//   opStart  b = next pc (`^`)               opEnd     b = next pc (`$`)
//   opAccept
type Inst = Inst(op: Int, a: Int, b: Int, ranges: Ranges)

type Ranges =
  | RangeCons(low: Int, high: Int, rest: Ranges)
  | NoRanges

// Per-position set of visited pcs: a bit mask for small programs, else a
// 4-way trie over the pc's base-4 digits (see `isSeen`).
type Seen =
  | SeenBits(bits: Int)
  | SeenNode(first: Seen, second: Seen, third: Seen, fourth: Seen)
  | SeenLeaf
  | Unseen

// Capture log, newest first; a slot's value is its newest entry.
type Captures =
  | Saved(slot: Int, byte: Int, earlier: Captures)
  | Unsaved

// Pending epsilon work (pc to visit) and runnable threads (decoded inst).
type Work =
  | WorkAt(pc: Int, caps: Captures, rest: Work)
  | NoWork

type Ready =
  | ReadyAt(pc: Int, caps: Captures, rest: Ready)
  | NoReady

type Added = Added(seen: Seen, ready: Ready)

type Processed = Processed(seen: Seen, ready: Ready, matched: Option<Captures>)

type Code = Code(insts: List<Inst>, pc: Int)

let maxRepeat = 1000
let maxProgram = 20000
let maxDepth = 200
// Visited sets of programs up to this size are `SeenBits` masks, which stay
// below 2^53 (exact on every target).
let maxBitsProgram = 52

let opChar = 0
let opAny = 1
let opSet = 2
let opSplit = 3
let opJump = 4
let opSave = 5
let opStart = 6
let opEnd = 7
let opAccept = 8

export function compile(pattern: String): Result<Regex, RegexError> {
  let parsed = try parseAlternation(
    source: Source(rest: string.codePoints(of: pattern), at: 0, groups: 0, depth: 0),
    reversed: [],
  )
  if (list.head(of: parsed.source.rest) != None) {
    return Err(RegexError(message: "unmatched ) at index " + int.toString(of: parsed.source.at)))
  }
  // Save 0, body, Save 1, Accept.
  let budget = plus(left: nodeSize(node: parsed.node, measure: Budget), right: 3)
  if (budget > maxProgram) {
    return Err(RegexError(message: "pattern compiles to more than 20000 instructions"))
  }
  let code = emit(node: Group(index: 0, node: parsed.node), code: Code(insts: [], pc: 0))
  let accept = Inst(op: opAccept, a: 0, b: 0, ranges: NoRanges)
  let count = plus(left: code.pc, right: 1)
  return Ok(Regex(
    code: flatten(insts: list.reverse(of: list.prepend(item: accept, onto: code.insts)), count: count),
    divisor: seenDivisor(count: count, divisor: 1),
    groups: parsed.source.groups,
    accelerator: analyze(node: parsed.node),
  ))
}

export function isMatch(regex: Regex, text: String): RegexMatch {
  return match search(regex: regex, encoded: bytes.fromUtf8(of: text), from: 0, tracking: Untracked) {
    Some(_) => Found,
    None => NotFound,
  }
}

/// The leftmost-first match, if any.
export function find(regex: Regex, text: String): Option<Match> {
  let encoded = bytes.fromUtf8(of: text)
  return match search(regex: regex, encoded: encoded, from: 0, tracking: Tracked) {
    None => None,
    Some(caps) => Some(toMatch(regex: regex, caps: caps, encoded: encoded, locator: Locator(byte: 0, cp: 0, text: textKind(of: text))).found),
  }
}

/// Successive non-overlapping matches. After an empty match the search
/// resumes one code point later, so "a*" on "baa" finds "", "aa", "".
export function findAll(regex: Regex, text: String): List<Match> {
  let encoded = bytes.fromUtf8(of: text)
  let located = list.fold(
    over: allCaps(regex: regex, encoded: encoded, length: bytes.length(of: encoded), from: 0, reversed: []),
    from: MatchesAt(found: [], locator: Locator(byte: 0, cp: 0, text: textKind(of: text))),
    with: (state: MatchesAt, caps: Captures) => {
      let next = toMatch(regex: regex, caps: caps, encoded: encoded, locator: state.locator)
      produce MatchesAt(found: list.prepend(item: next.found, onto: state.found), locator: next.locator)
    },
  )
  return list.reverse(of: located.found)
}

/// Replace the first match with `with`, inserted literally (no `$` expansion).
export function replace(regex: Regex, text: String, with: String): String {
  let encoded = bytes.fromUtf8(of: text)
  return match search(regex: regex, encoded: encoded, from: 0, tracking: Tracked) {
    None => text,
    Some(caps) => textOf(encoded: bytes.concatAll(chunks: [
      bytes.slice(of: encoded, from: 0, to: position(caps: caps, slot: 0)),
      bytes.fromUtf8(of: with),
      bytes.slice(of: encoded, from: position(caps: caps, slot: 1), to: bytes.length(of: encoded)),
    ])),
  }
}

/// Replace every `findAll` match with `with`, inserted literally.
export function replaceAll(regex: Regex, text: String, with: String): String {
  let encoded = bytes.fromUtf8(of: text)
  let replacement = bytes.fromUtf8(of: with)
  let matches = allCaps(regex: regex, encoded: encoded, length: bytes.length(of: encoded), from: 0, reversed: [])
  let pieces = list.fold(
    over: matches,
    from: { at: 0, reversed: [] },
    with: (state, caps: Captures) => ({
      at: position(caps: caps, slot: 1),
      reversed: list.prepend(
        item: replacement,
        onto: list.prepend(item: bytes.slice(of: encoded, from: state.at, to: position(caps: caps, slot: 0)), onto: state.reversed),
      ),
    }),
  )
  let tail = bytes.slice(of: encoded, from: pieces.at, to: bytes.length(of: encoded))
  return textOf(encoded: bytes.concatAll(chunks: list.reverse(of: list.prepend(item: tail, onto: pieces.reversed))))
}

/// ECMAScript `split` semantics without capture splicing: empty matches at
/// the start of a piece are skipped, and "" splits to [] when the pattern
/// matches "" and to [""] otherwise.
export function split(regex: Regex, text: String): List<String> {
  let encoded = bytes.fromUtf8(of: text)
  if (bytes.length(of: encoded) == 0) {
    return match isMatch(regex: regex, text: text) {
      Found => [],
      NotFound => [""],
    }
  }
  return splitPieces(regex: regex, encoded: encoded, length: bytes.length(of: encoded), from: 0, pieceByte: 0, reversed: [])
}

function splitPieces(regex: Regex, encoded: Bytes, length: Int, from: Int, pieceByte: Int, reversed: List<String>): List<String> {
  if (from >= length) {
    return finishPieces(encoded: encoded, pieceByte: pieceByte, reversed: reversed)
  }
  return match search(regex: regex, encoded: encoded, from: from, tracking: Tracked) {
    None => finishPieces(encoded: encoded, pieceByte: pieceByte, reversed: reversed),
    Some(caps) => {
      let start = position(caps: caps, slot: 0)
      let end = position(caps: caps, slot: 1)
      produce if (start >= length) {
        produce finishPieces(encoded: encoded, pieceByte: pieceByte, reversed: reversed)
      } else if (end == pieceByte) {
        produce splitPieces(regex: regex, encoded: encoded, length: length, from: nextBoundary(encoded: encoded, at: start), pieceByte: pieceByte, reversed: reversed)
      } else {
        produce splitPieces(
          regex: regex,
          encoded: encoded,
          length: length,
          from: end,
          pieceByte: end,
          reversed: list.prepend(item: textOf(encoded: bytes.slice(of: encoded, from: pieceByte, to: start)), onto: reversed),
        )
      }
    },
  }
}

function finishPieces(encoded: Bytes, pieceByte: Int, reversed: List<String>): List<String> {
  return list.reverse(of: list.prepend(
    item: textOf(encoded: bytes.slice(of: encoded, from: pieceByte, to: bytes.length(of: encoded))),
    onto: reversed,
  ))
}

function allCaps(regex: Regex, encoded: Bytes, length: Int, from: Int, reversed: List<Captures>): List<Captures> {
  return match search(regex: regex, encoded: encoded, from: from, tracking: Tracked) {
    None => list.reverse(of: reversed),
    Some(caps) => {
      let start = position(caps: caps, slot: 0)
      let end = position(caps: caps, slot: 1)
      let found = list.prepend(item: caps, onto: reversed)
      produce if (end > start) {
        produce allCaps(regex: regex, encoded: encoded, length: length, from: end, reversed: found)
      } else if (end >= length) {
        produce list.reverse(of: found)
      } else {
        produce allCaps(regex: regex, encoded: encoded, length: length, from: nextBoundary(encoded: encoded, at: end), reversed: found)
      }
    },
  }
}

// Byte offset of the code point after the one starting at byte `at`.
function nextBoundary(encoded: Bytes, at: Int): Int {
  return plus(left: at, right: leadWidth(lead: byteAt(encoded: encoded, at: at)))
}

// Converts byte offsets, visited in increasing order, to code-point offsets.
type Locator = Locator(byte: Int, cp: Int, text: TextKind)

type TextKind = | AsciiText | Utf8Text

type MatchesAt = MatchesAt(found: List<Match>, locator: Locator)

type MatchAt = MatchAt(found: Match, locator: Locator)

function textKind(of: String): TextKind {
  return if (string.length(of: of) == string.utf8ByteLength(of: of)) { produce AsciiText } else { produce Utf8Text }
}

// Code-point offset of byte offset `byte` (a boundary at or after the
// locator's), counted natively over the bytes in between.
function locate(locator: Locator, encoded: Bytes, byte: Int): Locator {
  return match locator.text {
    AsciiText => Locator(byte: byte, cp: byte, text: AsciiText),
    Utf8Text => Locator(
      byte: byte,
      cp: plus(left: locator.cp, right: string.length(of: textOf(encoded: bytes.slice(of: encoded, from: locator.byte, to: byte)))),
      text: Utf8Text,
    ),
  }
}

function toMatch(regex: Regex, caps: Captures, encoded: Bytes, locator: Locator): MatchAt {
  let startByte = position(caps: caps, slot: 0)
  let endByte = position(caps: caps, slot: 1)
  let start = locate(locator: locator, encoded: encoded, byte: startByte)
  let end = locate(locator: start, encoded: encoded, byte: endByte)
  return MatchAt(
    found: Match(
      start: start.cp,
      end: end.cp,
      text: textOf(encoded: bytes.slice(of: encoded, from: startByte, to: endByte)),
      groups: groupTexts(caps: caps, encoded: encoded, group: regex.groups, texts: []),
    ),
    locator: end,
  )
}

// Built from the last group down so the result is in group order.
function groupTexts(caps: Captures, encoded: Bytes, group: Int, texts: List<Option<String>>): List<Option<String>> {
  if (group == 0) {
    return texts
  }
  let text = match newest(caps: caps, slot: times(left: group, right: 2)) {
    Saved(slot: _, byte: startByte, earlier: _) => match newest(caps: caps, slot: plus(left: times(left: group, right: 2), right: 1)) {
      Saved(slot: _, byte: endByte, earlier: _) => Some(textOf(encoded: bytes.slice(of: encoded, from: startByte, to: endByte))),
      Unsaved => None,
    },
    Unsaved => None,
  }
  return groupTexts(caps: caps, encoded: encoded, group: minus(left: group, right: 1), texts: list.prepend(item: text, onto: texts))
}

// Byte offset recorded for `slot`.
function position(caps: Captures, slot: Int): Int {
  return match newest(caps: caps, slot: slot) {
    Saved(slot: _, byte, earlier: _) => byte,
    Unsaved => panic("regex match boundary invariant"),
  }
}

function newest(caps: Captures, slot: Int): Captures {
  return match caps {
    Unsaved => Unsaved,
    Saved(slot: saved, byte: _, earlier) => if (saved == slot) { produce caps } else { produce newest(caps: earlier, slot: slot) },
  }
}

// Web's UTF-8 decoder drops one leading byte order mark, so leading U+FEFF
// scalars are restored explicitly; matched text must round-trip exactly.
function textOf(encoded: Bytes): String {
  let length = bytes.length(of: encoded)
  let marks = leadingMarks(encoded: encoded, at: 0, length: length)
  let rest = if (marks == 0) { produce encoded } else { produce bytes.slice(of: encoded, from: times(left: marks, right: 3), to: length) }
  let text = match bytes.toUtf8(of: rest) {
    Some(value) => value,
    None => panic("regex UTF-8 boundary invariant"),
  }
  if (marks == 0) {
    return text
  }
  return match string.repeat(of: "\u{feff}", count: marks) {
    Ok(prefix) => prefix + text,
    Err(_) => panic("regex UTF-8 boundary invariant"),
  }
}

// Number of consecutive UTF-8 byte order marks (EF BB BF) from byte `at`.
function leadingMarks(encoded: Bytes, at: Int, length: Int): Int {
  if (plus(left: at, right: 3) > length || byteAt(encoded: encoded, at: at) != 239 || byteAt(encoded: encoded, at: plus(left: at, right: 1)) != 187 || byteAt(encoded: encoded, at: plus(left: at, right: 2)) != 191) {
    return quotient(of: at, by: 3)
  }
  return leadingMarks(encoded: encoded, at: plus(left: at, right: 3), length: length)
}

// Whether a search records captures (`find` and friends) or only needs to
// know that some match exists (`isMatch`).
type Tracking = | Tracked | Untracked

// Leftmost-first search for a match starting at or after byte `from`.
function search(regex: Regex, encoded: Bytes, from: Int, tracking: Tracking): Option<Captures> {
  let length = bytes.length(of: encoded)
  let accelerator = regex.accelerator
  // A match contains every required literal, so a missing one rules out
  // every match from here on.
  if (anyMissing(literals: accelerator.required, encoded: encoded, from: from) == Consumes) {
    return None
  }
  return run(
    code: regex.code,
    divisor: regex.divisor,
    accelerator: accelerator,
    encoded: encoded,
    length: length,
    at: from,
    carried: NoReady,
    seen: Unseen,
    matched: None,
    tracking: tracking,
    phase: Dispatching,
  )
}

// `Consumes` when some literal does not occur at or after byte `from`.
function anyMissing(literals: List<Bytes>, encoded: Bytes, from: Int): Acceptance {
  return match literals {
    [] => Refuses,
    [literal, ...rest] => match bytes.indexOf(in: encoded, needle: literal, from: from) {
      None => Consumes,
      Some(_) => anyMissing(literals: rest, encoded: encoded, from: from),
    },
  }
}

// `carried` holds the threads for byte `at` in reverse priority order, with
// `seen` their visited set. `Dispatching` picks the next move (a fast path,
// a skip to the next possible start, or a VM step); `Stepping` runs one VM
// step at `at`. The function only calls itself in tail position, so the web
// backend turns the whole search into one loop.
function run(
  code: Bytes,
  divisor: Int,
  accelerator: Accelerator,
  encoded: Bytes,
  length: Int,
  at: Int,
  carried: Ready,
  seen: Seen,
  matched: Option<Captures>,
  tracking: Tracking,
  phase: Phase,
): Option<Captures> {
  return match phase {
    Stepping => {
      let atEnd = at >= length
      let lead = if (atEnd) {
        produce -1
      } else {
        produce match bytes.readU8(of: encoded, at: at) {
          Ok(value) => value,
          Err(_) => panic("regex UTF-8 boundary invariant"),
        }
      }
      // Until a match is found, a new lowest-priority thread starts here
      // when a match can start with this byte.
      let current = reverseReady(ready: match matched {
        None => match startsHere(starts: accelerator.starts, encoded: encoded, length: length, at: at) {
          Consumes => addThreads(
            code: code,
            divisor: divisor,
            work: WorkAt(pc: 0, caps: Unsaved, rest: NoWork),
            byte: at,
            atEnd: atEnd,
            seen: seen,
            ready: carried,
            tracking: tracking,
          ).ready,
          Refuses => carried,
        },
        Some(_) => carried,
      }, reversed: NoReady)
      produce if (atEnd) {
        produce match step(code: code, divisor: divisor, ready: current, input: -1, byte: at, atEnd: true, seen: Unseen, added: NoReady, tracking: tracking).matched {
          Some(caps) => Some(caps),
          None => matched,
        }
      } else {
        produce match current {
          ReadyAt(pc: _, caps: _, rest: _) => {
            let width = leadWidth(lead: lead)
            let input = if (lead < 128) { produce lead } else { produce scalarAt(encoded: encoded, at: at, lead: lead, width: width) }
            let next = plus(left: at, right: width)
            let processed = step(code: code, divisor: divisor, ready: current, input: input, byte: next, atEnd: next >= length, seen: Unseen, added: NoReady, tracking: tracking)
            let found = match processed.matched {
              Some(caps) => Some(caps),
              None => matched,
            }
            produce match tracking {
              // Any accepting thread answers `isMatch`.
              Untracked if option.toBool(of: found) => found,
              _ => run(code: code, divisor: divisor, accelerator: accelerator, encoded: encoded, length: length, at: next, carried: processed.ready, seen: processed.seen, matched: found, tracking: tracking, phase: Dispatching),
            }
          },
          // No thread survives here (e.g. a failed `$`); try the next position.
          NoReady => match matched {
            Some(caps) => Some(caps),
            None => run(code: code, divisor: divisor, accelerator: accelerator, encoded: encoded, length: length, at: plus(left: at, right: leadWidth(lead: lead)), carried: NoReady, seen: Unseen, matched: None, tracking: tracking, phase: Dispatching),
          },
        }
      }
    },
    Dispatching => match carried {
      // The highest-priority thread loops greedily on one class and every
      // other path is already accepting, as in a trailing `[^\n]+`: skip the
      // whole run of class members at once.
      ReadyAt(pc: accept, caps: _, rest: ReadyAt(pc: loop, caps: loopCaps, rest: NoReady)) if tailLoop(code: code, accept: accept, loop: loop) >= 0 => {
        let end = skipLoop(code: code, at: times(left: loop, right: 7), encoded: encoded, length: length, position: at)
        produce if (end == at) {
          produce run(code: code, divisor: divisor, accelerator: accelerator, encoded: encoded, length: length, at: at, carried: carried, seen: seen, matched: matched, tracking: tracking, phase: Stepping)
        } else {
          let added = addThreads(
            code: code,
            divisor: divisor,
            work: WorkAt(pc: tailLoop(code: code, accept: accept, loop: loop), caps: loopCaps, rest: NoWork),
            byte: end,
            atEnd: end >= length,
            seen: Unseen,
            ready: NoReady,
            tracking: tracking,
          )
          produce run(code: code, divisor: divisor, accelerator: accelerator, encoded: encoded, length: length, at: end, carried: added.ready, seen: added.seen, matched: matched, tracking: tracking, phase: Stepping)
        }
      },
      // A lone thread inside a chain of consuming instructions (such as a
      // literal or `[0-9]{4}`) with no new thread due here steps directly.
      ReadyAt(pc, caps, rest: NoReady) if loneChain(code: code, pc: pc, accelerator: accelerator, encoded: encoded, length: length, at: at, matched: matched) == Consumes => {
        let lead = match bytes.readU8(of: encoded, at: at) {
          Ok(value) => value,
          Err(_) => panic("regex UTF-8 boundary invariant"),
        }
        let width = leadWidth(lead: lead)
        let input = if (lead < 128) { produce lead } else { produce scalarAt(encoded: encoded, at: at, lead: lead, width: width) }
        let instAt = times(left: pc, right: 7)
        let op = match bytes.readU8(of: code, at: instAt) {
          Ok(value) => value,
          Err(_) => panic("regex program counter invariant"),
        }
        let next = plus(left: at, right: width)
        let following = match consumes(code: code, at: instAt, op: op, input: input) {
          Consumes => chainNext(code: code, pc: pc),
          Refuses => -1,
        }
        produce if (following >= 0) {
          produce run(code: code, divisor: divisor, accelerator: accelerator, encoded: encoded, length: length, at: next, carried: ReadyAt(pc: following, caps: caps, rest: NoReady), seen: markSeen(seen: Unseen, pc: following, divisor: divisor), matched: matched, tracking: tracking, phase: Dispatching)
        } else {
          produce run(code: code, divisor: divisor, accelerator: accelerator, encoded: encoded, length: length, at: next, carried: NoReady, seen: Unseen, matched: matched, tracking: tracking, phase: Dispatching)
        }
      },
      ReadyAt(pc: _, caps: _, rest: _) => run(code: code, divisor: divisor, accelerator: accelerator, encoded: encoded, length: length, at: at, carried: carried, seen: seen, matched: matched, tracking: tracking, phase: Stepping),
      NoReady => match matched {
        Some(caps) => Some(caps),
        // No thread is alive: jump to the next byte where a match can start.
        None => {
          let start = nextStart(accelerator: accelerator, encoded: encoded, length: length, at: at)
          produce if (start < 0) {
            produce None
          } else {
            produce run(code: code, divisor: divisor, accelerator: accelerator, encoded: encoded, length: length, at: start, carried: NoReady, seen: Unseen, matched: None, tracking: tracking, phase: Stepping)
          }
        },
      },
    },
  }
}

// What `run` does next at its position.
type Phase = | Dispatching | Stepping

// `Consumes` when the lone thread at `pc` can step along a consuming chain
// at byte `at`: no new thread starts there and the text continues.
function loneChain(code: Bytes, pc: Int, accelerator: Accelerator, encoded: Bytes, length: Int, at: Int, matched: Option<Captures>): Acceptance {
  if (at >= length || chainNext(code: code, pc: pc) < 0) {
    return Refuses
  }
  return match matched {
    Some(_) => Consumes,
    None => match startsHere(starts: accelerator.starts, encoded: encoded, length: length, at: at) {
      Consumes => Refuses,
      Refuses => Consumes,
    },
  }
}

// The successor of the consuming instruction at `pc` when that successor
// also consumes (so the thread needs no epsilon closure), otherwise -1.
function chainNext(code: Bytes, pc: Int): Int {
  let op = opAt(code: code, pc: pc)
  if (op != opChar && op != opSet && op != opAny) {
    return -1
  }
  let next = operand(code: code, at: plus(left: times(left: pc, right: 7), right: 4))
  let following = opAt(code: code, pc: next)
  return if (following == opChar || following == opSet || following == opAny) { produce next } else { produce -1 }
}

// The Split pc after `loop` when `loop` consumes one class and its successor
// is a greedy Split back to it whose other branch reaches Accept through
// Saves and Jumps only, and `accept` is an Accept; otherwise -1.
function tailLoop(code: Bytes, accept: Int, loop: Int): Int {
  let loopAt = times(left: loop, right: 7)
  let loopOp = opAt(code: code, pc: loop)
  if (opAt(code: code, pc: accept) != opAccept || (loopOp != opSet && loopOp != opAny && loopOp != opChar)) {
    return -1
  }
  let split = operand(code: code, at: plus(left: loopAt, right: 4))
  let splitAt = times(left: split, right: 7)
  if (opAt(code: code, pc: split) != opSplit || operand(code: code, at: plus(left: splitAt, right: 1)) != loop) {
    return -1
  }
  return match reachesAccept(code: code, pc: operand(code: code, at: plus(left: splitAt, right: 4))) {
    Consumes => split,
    Refuses => -1,
  }
}

// `Consumes` when Saves and Jumps from `pc` lead to Accept.
function reachesAccept(code: Bytes, pc: Int): Acceptance {
  let op = opAt(code: code, pc: pc)
  return if (op == opAccept) {
    produce Consumes
  } else if (op == opSave) {
    produce reachesAccept(code: code, pc: operand(code: code, at: plus(left: times(left: pc, right: 7), right: 4)))
  } else if (op == opJump) {
    produce reachesAccept(code: code, pc: operand(code: code, at: plus(left: times(left: pc, right: 7), right: 1)))
  } else {
    produce Refuses
  }
}

// First byte offset at or after `position` whose code point the consuming
// instruction at byte `at` of `code` refuses, or `length`. ASCII bytes are
// tested against a class's ASCII map directly.
function skipLoop(code: Bytes, at: Int, encoded: Bytes, length: Int, position: Int): Int {
  let op = match bytes.readU8(of: code, at: at) {
    Ok(value) => value,
    Err(_) => panic("regex program counter invariant"),
  }
  let asciiMap = if (op == opSet) { produce plus(left: operand(code: code, at: plus(left: at, right: 1)), right: 3) } else { produce -1 }
  return skipFrom(code: code, at: at, op: op, asciiMap: asciiMap, encoded: encoded, length: length, position: position)
}

function skipFrom(code: Bytes, at: Int, op: Int, asciiMap: Int, encoded: Bytes, length: Int, position: Int): Int {
  if (position >= length) {
    return length
  }
  let lead = match bytes.readU8(of: encoded, at: position) {
    Ok(value) => value,
    Err(_) => panic("regex UTF-8 boundary invariant"),
  }
  if (lead < 128 && asciiMap >= 0) {
    return match bytes.readU8(of: code, at: plus(left: asciiMap, right: lead)) {
      Ok(0) => position,
      Ok(_) => skipFrom(code: code, at: at, op: op, asciiMap: asciiMap, encoded: encoded, length: length, position: plus(left: position, right: 1)),
      Err(_) => panic("regex program invariant"),
    }
  }
  let width = leadWidth(lead: lead)
  let input = if (lead < 128) { produce lead } else { produce scalarAt(encoded: encoded, at: position, lead: lead, width: width) }
  return match consumes(code: code, at: at, op: op, input: input) {
    Consumes => skipFrom(code: code, at: at, op: op, asciiMap: asciiMap, encoded: encoded, length: length, position: plus(left: position, right: width)),
    Refuses => position,
  }
}

function opAt(code: Bytes, pc: Int): Int {
  return match bytes.readU8(of: code, at: times(left: pc, right: 7)) {
    Ok(value) => value,
    Err(_) => panic("regex program counter invariant"),
  }
}


// The first byte offset at or after `at` where a match can start, or -1.
function nextStart(accelerator: Accelerator, encoded: Bytes, length: Int, at: Int): Int {
  return match accelerator.starts {
    AnyStart => at,
    StartBytes(tables, checks, window, shifts) => if (bytes.length(of: accelerator.prefix) > 0) {
      produce nextPrefixed(prefix: accelerator.prefix, tables: tables, checks: checks, encoded: encoded, length: length, at: at)
    } else {
      produce if (window > 1) {
        produce skipByShifts(tables: tables, checks: checks, window: window, shifts: shifts, encoded: encoded, length: length, at: at)
      } else {
        produce skipToStart(tables: tables, checks: checks, encoded: encoded, length: length, at: at)
      }
    },
  }
}

// Horspool-style skip: the first `window` tables only allow ASCII bytes, so
// a match starting at `at` has byte `at + window - 1` in table `window - 1`,
// and `shifts` gives the smallest advance that lines that byte up with an
// earlier table.
function skipByShifts(tables: Bytes, checks: Int, window: Int, shifts: Bytes, encoded: Bytes, length: Int, at: Int): Int {
  let last = plus(left: at, right: minus(left: window, right: 1))
  if (last >= length) {
    return -1
  }
  let value = match bytes.readU8(of: encoded, at: last) {
    Ok(found) => found,
    Err(_) => panic("regex UTF-8 boundary invariant"),
  }
  let allowed = match bytes.readU8(of: tables, at: plus(left: times(left: minus(left: window, right: 1), right: 256), right: value)) {
    Ok(found) => found,
    Err(_) => panic("regex start table invariant"),
  }
  if (allowed != 0 && startsAt(tables: tables, checks: checks, encoded: encoded, length: length, at: at, index: 0) == Consumes) {
    return at
  }
  let shift = match bytes.readU8(of: shifts, at: value) {
    Ok(found) => found,
    Err(_) => panic("regex start table invariant"),
  }
  return skipByShifts(tables: tables, checks: checks, window: window, shifts: shifts, encoded: encoded, length: length, at: plus(left: at, right: shift))
}

function nextPrefixed(prefix: Bytes, tables: Bytes, checks: Int, encoded: Bytes, length: Int, at: Int): Int {
  return match bytes.indexOf(in: encoded, needle: prefix, from: at) {
    None => -1,
    Some(found) => match startsAt(tables: tables, checks: checks, encoded: encoded, length: length, at: found, index: 0) {
      Consumes => found,
      Refuses => nextPrefixed(prefix: prefix, tables: tables, checks: checks, encoded: encoded, length: length, at: plus(left: found, right: 1)),
    },
  }
}

function skipToStart(tables: Bytes, checks: Int, encoded: Bytes, length: Int, at: Int): Int {
  if (at >= length) {
    return -1
  }
  let lead = match bytes.readU8(of: encoded, at: at) {
    Ok(value) => value,
    Err(_) => panic("regex UTF-8 boundary invariant"),
  }
  let allowed = match bytes.readU8(of: tables, at: lead) {
    Ok(value) => value,
    Err(_) => panic("regex start table invariant"),
  }
  if (allowed != 0 && (lead >= 128 || startsAt(tables: tables, checks: checks, encoded: encoded, length: length, at: at, index: 1) == Consumes)) {
    return at
  }
  return skipToStart(tables: tables, checks: checks, encoded: encoded, length: length, at: plus(left: at, right: 1))
}

// `Consumes` unless the bytes from `at` rule out a match starting there:
// byte `at + i` must be allowed by table `i` for each `i` from `index` up to
// `checks`. Table positions only line up with code points while the bytes
// are ASCII, so the check stops after the first non-ASCII byte.
function startsAt(tables: Bytes, checks: Int, encoded: Bytes, length: Int, at: Int, index: Int): Acceptance {
  if (index >= checks) {
    return Consumes
  }
  let position = plus(left: at, right: index)
  if (position >= length) {
    return Refuses
  }
  let value = match bytes.readU8(of: encoded, at: position) {
    Ok(found) => found,
    Err(_) => panic("regex UTF-8 boundary invariant"),
  }
  let allowed = match bytes.readU8(of: tables, at: plus(left: times(left: index, right: 256), right: value)) {
    Ok(found) => found,
    Err(_) => panic("regex start table invariant"),
  }
  return if (allowed == 0) {
    produce Refuses
  } else if (value >= 128) {
    produce Consumes
  } else {
    produce startsAt(tables: tables, checks: checks, encoded: encoded, length: length, at: at, index: plus(left: index, right: 1))
  }
}

// `Consumes` when a match can start at byte `at`.
function startsHere(starts: Starts, encoded: Bytes, length: Int, at: Int): Acceptance {
  return match starts {
    AnyStart => Consumes,
    StartBytes(tables, checks, window: _, shifts: _) => startsAt(tables: tables, checks: checks, encoded: encoded, length: length, at: at, index: 0),
  }
}

function scalarAt(encoded: Bytes, at: Int, lead: Int, width: Int): Int {
  let prefix = if (width == 2) { produce 192 } else if (width == 3) { produce 224 } else { produce 240 }
  return continueScalar(encoded: encoded, at: plus(left: at, right: 1), remaining: minus(left: width, right: 1), value: minus(left: lead, right: prefix))
}

function continueScalar(encoded: Bytes, at: Int, remaining: Int, value: Int): Int {
  if (remaining == 0) {
    return value
  }
  return continueScalar(
    encoded: encoded,
    at: plus(left: at, right: 1),
    remaining: minus(left: remaining, right: 1),
    value: plus(left: times(left: value, right: 64), right: minus(left: byteAt(encoded: encoded, at: at), right: 128)),
  )
}

function byteAt(encoded: Bytes, at: Int): Int {
  return match bytes.readU8(of: encoded, at: at) {
    Ok(value) => value,
    Err(_) => panic("regex UTF-8 boundary invariant"),
  }
}

function leadWidth(lead: Int): Int {
  return if (lead < 128) {
    produce 1
  } else if (lead < 224) {
    produce 2
  } else if (lead < 240) {
    produce 3
  } else {
    produce 4
  }
}

// Runs threads in priority order over `input` (-1 at end of text), adding
// their successors at byte `byte`. A thread reaching Accept records its
// captures and cuts all lower-priority threads.
function step(code: Bytes, divisor: Int, ready: Ready, input: Int, byte: Int, atEnd: Bool, seen: Seen, added: Ready, tracking: Tracking): Processed {
  return match ready {
    ReadyAt(pc, caps, rest) => {
      let at = times(left: pc, right: 7)
      let op = match bytes.readU8(of: code, at: at) {
        Ok(value) => value,
        Err(_) => panic("regex program counter invariant"),
      }
      produce if (op == opAccept) {
        produce Processed(seen: seen, ready: added, matched: Some(caps))
      } else if (input >= 0 && consumes(code: code, at: at, op: op, input: input) == Consumes) {
        let grown = addThreads(code: code, divisor: divisor, work: WorkAt(pc: operand(code: code, at: plus(left: at, right: 4)), caps: caps, rest: NoWork), byte: byte, atEnd: atEnd, seen: seen, ready: added, tracking: tracking)
        produce step(code: code, divisor: divisor, ready: rest, input: input, byte: byte, atEnd: atEnd, seen: grown.seen, added: grown.ready, tracking: tracking)
      } else {
        produce step(code: code, divisor: divisor, ready: rest, input: input, byte: byte, atEnd: atEnd, seen: seen, added: added, tracking: tracking)
      }
    },
    NoReady => Processed(seen: seen, ready: added, matched: None),
  }
}

type Acceptance = | Consumes | Refuses

// Whether the consuming instruction at byte `at` of `code` accepts `input`.
function consumes(code: Bytes, at: Int, op: Int, input: Int): Acceptance {
  return if (op == opChar) {
    produce if (operand(code: code, at: plus(left: at, right: 1)) == input) { produce Consumes } else { produce Refuses }
  } else if (op == opAny) {
    produce if (input != 10) { produce Consumes } else { produce Refuses }
  } else {
    let record = operand(code: code, at: plus(left: at, right: 1))
    produce if (input < 128) {
      produce match bytes.readU8(of: code, at: plus(left: record, right: plus(left: 3, right: input))) {
        Ok(0) => Refuses,
        Ok(_) => Consumes,
        Err(_) => panic("regex program invariant"),
      }
    } else {
      let ranges = plus(left: record, right: 131)
      produce inRanges(code: code, at: ranges, end: plus(left: ranges, right: times(left: operand(code: code, at: record), right: 6)), value: input)
    }
  }
}

// Ranges are sorted and disjoint [low, high] pairs of operands.
function inRanges(code: Bytes, at: Int, end: Int, value: Int): Acceptance {
  if (at >= end || value < operand(code: code, at: at)) {
    return Refuses
  }
  return if (value <= operand(code: code, at: plus(left: at, right: 3))) {
    produce Consumes
  } else {
    produce inRanges(code: code, at: plus(left: at, right: 6), end: end, value: value)
  }
}

// Three-byte big-endian operand at byte `at` of `code`.
function operand(code: Bytes, at: Int): Int {
  let high = match bytes.readU8(of: code, at: at) {
    Ok(value) => value,
    Err(_) => panic("regex program invariant"),
  }
  let middle = match bytes.readU8(of: code, at: plus(left: at, right: 1)) {
    Ok(value) => value,
    Err(_) => panic("regex program invariant"),
  }
  let low = match bytes.readU8(of: code, at: plus(left: at, right: 2)) {
    Ok(value) => value,
    Err(_) => panic("regex program invariant"),
  }
  return plus(left: times(left: plus(left: times(left: high, right: 256), right: middle), right: 256), right: low)
}

// Follows Jump/Split/Save/assertions depth-first in priority order with an
// explicit work stack, visiting each pc at most once per position. `ready`
// is in reverse priority order.
function addThreads(code: Bytes, divisor: Int, work: Work, byte: Int, atEnd: Bool, seen: Seen, ready: Ready, tracking: Tracking): Added {
  return match work {
    WorkAt(pc, caps, rest: pending) => match isSeen(seen: seen, pc: pc, divisor: divisor) {
      Consumes => addThreads(code: code, divisor: divisor, work: pending, byte: byte, atEnd: atEnd, seen: seen, ready: ready, tracking: tracking),
      Refuses => {
        let marked = markSeen(seen: seen, pc: pc, divisor: divisor)
        let at = times(left: pc, right: 7)
        let op = match bytes.readU8(of: code, at: at) {
          Ok(value) => value,
          Err(_) => panic("regex program counter invariant"),
        }
        produce if (op == opSplit) {
          produce addThreads(
            code: code,
            divisor: divisor,
            work: WorkAt(pc: operand(code: code, at: plus(left: at, right: 1)), caps: caps, rest: WorkAt(pc: operand(code: code, at: plus(left: at, right: 4)), caps: caps, rest: pending)),
            byte: byte,
            atEnd: atEnd,
            seen: marked,
            ready: ready,
            tracking: tracking,
          )
        } else if (op == opJump) {
          produce addThreads(code: code, divisor: divisor, work: WorkAt(pc: operand(code: code, at: plus(left: at, right: 1)), caps: caps, rest: pending), byte: byte, atEnd: atEnd, seen: marked, ready: ready, tracking: tracking)
        } else if (op == opSave) {
          let saved = match tracking {
            Tracked => Saved(slot: operand(code: code, at: plus(left: at, right: 1)), byte: byte, earlier: caps),
            Untracked => caps,
          }
          produce addThreads(code: code, divisor: divisor, work: WorkAt(pc: operand(code: code, at: plus(left: at, right: 4)), caps: saved, rest: pending), byte: byte, atEnd: atEnd, seen: marked, ready: ready, tracking: tracking)
        } else if (op == opStart || op == opEnd) {
          let holds = if (op == opStart) { produce byte == 0 } else { produce atEnd }
          produce addThreads(
            code: code,
            divisor: divisor,
            work: if (holds) { produce WorkAt(pc: operand(code: code, at: plus(left: at, right: 4)), caps: caps, rest: pending) } else { produce pending },
            byte: byte,
            atEnd: atEnd,
            seen: marked,
            ready: ready,
            tracking: tracking,
          )
        } else {
          produce addThreads(code: code, divisor: divisor, work: pending, byte: byte, atEnd: atEnd, seen: marked, ready: ReadyAt(pc: pc, caps: caps, rest: ready), tracking: tracking)
        }
      },
    },
    NoWork => Added(seen: seen, ready: ready),
  }
}

// `Consumes` when `seen` holds `pc` (reusing the two-valued answer type).
// Programs of at most `maxBitsProgram` instructions use `SeenBits` (with
// `divisor` -1); larger ones a 4-way trie over the pc digits whose top level
// splits by `divisor`.
function isSeen(seen: Seen, pc: Int, divisor: Int): Acceptance {
  let index = if (divisor > 0) { produce remainder(of: quotient(of: pc, by: divisor), by: 4) } else { produce 0 }
  return match seen {
    Unseen => Refuses,
    SeenLeaf => Consumes,
    SeenBits(bits) => if (remainder(of: quotient(of: bits, by: bitOf(pc: pc)), by: 2) == 1) { produce Consumes } else { produce Refuses },
    SeenNode(first, second: _, third: _, fourth: _) if index == 0 => isSeen(seen: first, pc: pc, divisor: quotient(of: divisor, by: 4)),
    SeenNode(first: _, second, third: _, fourth: _) if index == 1 => isSeen(seen: second, pc: pc, divisor: quotient(of: divisor, by: 4)),
    SeenNode(first: _, second: _, third, fourth: _) if index == 2 => isSeen(seen: third, pc: pc, divisor: quotient(of: divisor, by: 4)),
    SeenNode(first: _, second: _, third: _, fourth) => isSeen(seen: fourth, pc: pc, divisor: quotient(of: divisor, by: 4)),
  }
}

function markSeen(seen: Seen, pc: Int, divisor: Int): Seen {
  if (divisor < 0) {
    return match seen {
      SeenBits(bits) => SeenBits(bits: plus(left: bits, right: bitOf(pc: pc))),
      _ => SeenBits(bits: bitOf(pc: pc)),
    }
  }
  if (divisor == 0) {
    return SeenLeaf
  }
  let index = remainder(of: quotient(of: pc, by: divisor), by: 4)
  let below = quotient(of: divisor, by: 4)
  return match seen {
    SeenNode(first, second, third, fourth) => if (index == 0) {
      produce SeenNode(first: markSeen(seen: first, pc: pc, divisor: below), second: second, third: third, fourth: fourth)
    } else if (index == 1) {
      produce SeenNode(first: first, second: markSeen(seen: second, pc: pc, divisor: below), third: third, fourth: fourth)
    } else if (index == 2) {
      produce SeenNode(first: first, second: second, third: markSeen(seen: third, pc: pc, divisor: below), fourth: fourth)
    } else {
      produce SeenNode(first: first, second: second, third: third, fourth: markSeen(seen: fourth, pc: pc, divisor: below))
    },
    _ => if (index == 0) {
      produce SeenNode(first: markSeen(seen: Unseen, pc: pc, divisor: below), second: Unseen, third: Unseen, fourth: Unseen)
    } else if (index == 1) {
      produce SeenNode(first: Unseen, second: markSeen(seen: Unseen, pc: pc, divisor: below), third: Unseen, fourth: Unseen)
    } else if (index == 2) {
      produce SeenNode(first: Unseen, second: Unseen, third: markSeen(seen: Unseen, pc: pc, divisor: below), fourth: Unseen)
    } else {
      produce SeenNode(first: Unseen, second: Unseen, third: Unseen, fourth: markSeen(seen: Unseen, pc: pc, divisor: below))
    },
  }
}

// 2^pc for pc below `maxBitsProgram`.
function bitOf(pc: Int): Int {
  let low = match remainder(of: pc, by: 8) {
    0 => 1,
    1 => 2,
    2 => 4,
    3 => 8,
    4 => 16,
    5 => 32,
    6 => 64,
    _ => 128,
  }
  let high = match quotient(of: pc, by: 8) {
    0 => 1,
    1 => 256,
    2 => 65536,
    3 => 16777216,
    4 => 4294967296,
    5 => 1099511627776,
    _ => 281474976710656,
  }
  return times(left: low, right: high)
}

function reverseReady(ready: Ready, reversed: Ready): Ready {
  return match ready {
    ReadyAt(pc, caps, rest) => reverseReady(ready: rest, reversed: ReadyAt(pc: pc, caps: caps, rest: reversed)),
    NoReady => reversed,
  }
}

// Top-level trie divisor for a program of `count` instructions, or -1 when
// its visited sets fit `SeenBits`.
function seenDivisor(count: Int, divisor: Int): Int {
  if (count <= maxBitsProgram) {
    return -1
  }
  return if (times(left: divisor, right: 4) >= count) { produce divisor } else { produce seenDivisor(count: count, divisor: times(left: divisor, right: 4)) }
}

// The flat program: instruction pc at byte 7 * pc as [op, a (3 bytes), b (3
// bytes)], then the classes, each [range count (3 bytes), 128 bytes marking
// its ASCII members, then low (3) and high (3) per range]; opSet's `a` is
// the byte offset of its class. Consecutive copies of a class share one
// record.
function flatten(insts: List<Inst>, count: Int): Bytes {
  let built = list.fold(
    over: insts,
    from: Flat(code: [], classes: [], classAt: times(left: count, right: 7), last: None, lastAt: 0),
    with: (flat: Flat, inst: Inst) => if (inst.op != opSet) {
      produce Flat(
        code: prependOperand(value: inst.b, onto: prependOperand(value: inst.a, onto: list.prepend(item: inst.op, onto: flat.code))),
        classes: flat.classes,
        classAt: flat.classAt,
        last: flat.last,
        lastAt: flat.lastAt,
      )
    } else if (sameClass(last: flat.last, ranges: inst.ranges) == Consumes) {
      produce Flat(
        code: prependOperand(value: inst.b, onto: prependOperand(value: flat.lastAt, onto: list.prepend(item: inst.op, onto: flat.code))),
        classes: flat.classes,
        classAt: flat.classAt,
        last: flat.last,
        lastAt: flat.lastAt,
      )
    } else {
      // An empty class (e.g. `[^\d\D]`) still gets a record: count 0 and an
      // all-zero ASCII map.
      let ranges = list.reverse(of: rangeList(ranges: inst.ranges, reversed: []))
      let rangeCount = match list.length(of: ranges) {
        Ok(value) => value,
        Err(_) => panic("regex class size invariant"),
      }
      produce Flat(
        code: prependOperand(value: inst.b, onto: prependOperand(value: flat.classAt, onto: list.prepend(item: inst.op, onto: flat.code))),
        classes: list.fold(
          over: ranges,
          from: asciiMap(ranges: ranges, value: 0, reversed: prependOperand(value: rangeCount, onto: flat.classes)),
          with: (classes: List<Int>, range: CodeRange) => prependOperand(value: range.high, onto: prependOperand(value: range.low, onto: classes)),
        ),
        classAt: plus(left: flat.classAt, right: plus(left: 131, right: times(left: rangeCount, right: 6))),
        last: Some(inst.ranges),
        lastAt: flat.classAt,
      )
    },
  )
  return bytes.fromIntList(of: list.reverse(of: list.fold(
    over: list.reverse(of: built.classes),
    from: built.code,
    with: (all: List<Int>, value: Int) => list.prepend(item: value, onto: all),
  )))
}

// Reversed code and class bytes while flattening, with the most recent class
// and its offset.
type Flat = Flat(code: List<Int>, classes: List<Int>, classAt: Int, last: Option<Ranges>, lastAt: Int)

// `Consumes` when `ranges` equals the most recent class `last`.
function sameClass(last: Option<Ranges>, ranges: Ranges): Acceptance {
  return match last {
    Some(previous) => rangesEqual(left: previous, right: ranges),
    None => Refuses,
  }
}

// Structural equality of two range chains, compared iteratively.
function rangesEqual(left: Ranges, right: Ranges): Acceptance {
  return match left {
    NoRanges => match right {
      NoRanges => Consumes,
      RangeCons(low: _, high: _, rest: _) => Refuses,
    },
    RangeCons(low, high, rest) => match right {
      RangeCons(low: otherLow, high: otherHigh, rest: otherRest) => if (low == otherLow && high == otherHigh) {
        produce rangesEqual(left: rest, right: otherRest)
      } else {
        produce Refuses
      },
      NoRanges => Refuses,
    },
  }
}

// Membership of the code points `value`..127 in the sorted, disjoint
// `ranges`, prepended in order.
function asciiMap(ranges: List<CodeRange>, value: Int, reversed: List<Int>): List<Int> {
  if (value > 127) {
    return reversed
  }
  return match ranges {
    [range, ...rest] if range.high < value => asciiMap(ranges: rest, value: value, reversed: reversed),
    [range, ..._] if range.low <= value => asciiMap(ranges: ranges, value: plus(left: value, right: 1), reversed: list.prepend(item: 1, onto: reversed)),
    _ => asciiMap(ranges: ranges, value: plus(left: value, right: 1), reversed: list.prepend(item: 0, onto: reversed)),
  }
}

// The three big-endian bytes of `value`, prepended in reverse order.
function prependOperand(value: Int, onto: List<Int>): List<Int> {
  let high = list.prepend(item: quotient(of: value, by: 65536), onto: onto)
  let middle = list.prepend(item: remainder(of: quotient(of: value, by: 256), by: 256), onto: high)
  return list.prepend(item: remainder(of: value, by: 256), onto: middle)
}

// Search accelerators derived from the parsed pattern. Every match contains
// each `required` literal (UTF-8) and starts with `prefix` (possibly empty);
// `starts` says which bytes can begin a match.
type Accelerator = Accelerator(required: List<Bytes>, prefix: Bytes, starts: Starts)

type Starts =
  // The pattern can match the empty string, so a match can start anywhere.
  | AnyStart
  // `checks` tables of 256 bytes; table i is non-zero for each byte that can
  // be byte i of a match, given that bytes 0..i-1 are ASCII. The first
  // `window` tables only allow ASCII bytes; `shifts` holds, per byte value,
  // the smallest s >= 1 whose table window - 1 - s allows it (or `window`).
  | StartBytes(tables: Bytes, checks: Int, window: Int, shifts: Bytes)

type Nullability = | Nullable | NotNullable

// Code points that can begin a match of a node, and whether it can match "".
type First = First(ranges: List<CodeRange>, nullable: Nullability)

type Completion = | Whole | Partial

// Literal code points (reversed) that begin every match of a node, and
// whether they are the node's entire match.
type Prefix = Prefix(reversed: List<Int>, completion: Completion)

let maxRequired = 3
let maxStartChecks = 16

// Code-point classes that the first code points of every match of a node
// belong to (at most `maxStartChecks` of them, `count` in all), and whether
// they cover the node's entire match.
type Lead = Lead(classes: List<List<CodeRange>>, count: Int, completion: Completion)

function analyze(node: Node): Accelerator {
  let first = firstOf(node: node)
  return match first.nullable {
    Nullable => Accelerator(required: [], prefix: bytes.empty, starts: AnyStart),
    NotNullable => Accelerator(
      required: list.map(over: longestRuns(runs: requiredRuns(node: node)), transform: (run) => utf8Of(scalars: run)),
      prefix: utf8Of(scalars: list.reverse(of: prefixOf(node: node).reversed)),
      starts: startChecks(classes: match leadOf(node: node).classes {
        [] => [first.ranges],
        classes => classes,
      }),
    ),
  }
}

function startChecks(classes: List<List<CodeRange>>): Starts {
  let tables = bytes.concatAll(chunks: list.map(over: classes, transform: (ranges) => byteTable(ranges: ranges)))
  let checks = match list.length(of: classes) {
    Ok(value) => value,
    Err(_) => panic("regex start check invariant"),
  }
  let window = asciiWindow(classes: classes, count: 0)
  return StartBytes(tables: tables, checks: checks, window: window, shifts: bytes.fromIntList(of: shiftList(tables: tables, checks: window, value: 255, shifts: [])))
}

// Number of leading classes without non-ASCII members.
function asciiWindow(classes: List<List<CodeRange>>, count: Int): Int {
  return match classes {
    [ranges, ...rest] if asciiOnly(ranges: ranges) == Consumes => asciiWindow(classes: rest, count: plus(left: count, right: 1)),
    _ => count,
  }
}

// `Consumes` when every range lies below 128.
function asciiOnly(ranges: List<CodeRange>): Acceptance {
  return match ranges {
    [] => Consumes,
    [range, ...rest] => if (range.high < 128) { produce asciiOnly(ranges: rest) } else { produce Refuses },
  }
}

// Shifts for byte values 0..`value`, prepended to `shifts`.
function shiftList(tables: Bytes, checks: Int, value: Int, shifts: List<Int>): List<Int> {
  if (value < 0) {
    return shifts
  }
  return shiftList(tables: tables, checks: checks, value: minus(left: value, right: 1), shifts: list.prepend(item: shiftFor(tables: tables, checks: checks, value: value, shift: 1), onto: shifts))
}

function shiftFor(tables: Bytes, checks: Int, value: Int, shift: Int): Int {
  if (shift >= checks) {
    return checks
  }
  return match bytes.readU8(of: tables, at: plus(left: times(left: minus(left: minus(left: checks, right: 1), right: shift), right: 256), right: value)) {
    Ok(0) => shiftFor(tables: tables, checks: checks, value: value, shift: plus(left: shift, right: 1)),
    Ok(_) => shift,
    Err(_) => panic("regex start table invariant"),
  }
}

// 256 bytes: non-zero for ASCII members of `ranges` and for lead bytes of
// their non-ASCII members.
function byteTable(ranges: List<CodeRange>): Bytes {
  return startTable(ranges: mergeRanges(sorted: list.sort(over: leadRanges(ranges: ranges, reversed: []), by: compareRanges), reversed: []), byte: 0, reversed: [])
}

function takeClasses(classes: List<List<CodeRange>>, count: Int, reversed: List<List<CodeRange>>): List<List<CodeRange>> {
  return match classes {
    [ranges, ...rest] if count > 0 => takeClasses(classes: rest, count: minus(left: count, right: 1), reversed: list.prepend(item: ranges, onto: reversed)),
    _ => list.reverse(of: reversed),
  }
}

function leadOf(node: Node): Lead {
  return match node {
    Empty | TextStart => Lead(classes: [], count: 0, completion: Whole),
    Char(value) => Lead(classes: [[CodeRange(low: value, high: value)]], count: 1, completion: Whole),
    AnyButNewline => Lead(classes: [[CodeRange(low: 0, high: 9), CodeRange(low: 11, high: 1114111)]], count: 1, completion: Whole),
    Set(ranges, count: _) => Lead(classes: [rangeList(ranges: ranges, reversed: [])], count: 1, completion: Whole),
    Concat(items) => leadOfSequence(items: items, lead: Lead(classes: [], count: 0, completion: Whole)),
    Group(index: _, node: inner) => leadOf(node: inner),
    // `x{0}` matches only "" and its body is never looked at.
    Repeat(node: _, min: _, max: Some(0), greed: _) => Lead(classes: [], count: 0, completion: Whole),
    Repeat(node: inner, min, max, greed: _) => if (min == 0) {
      produce Lead(classes: [], count: 0, completion: Partial)
    } else {
      let single = leadOf(node: inner)
      produce match single.completion {
        Partial => single,
        Whole => {
          let copies = leadCopies(single: single, remaining: min, lead: Lead(classes: [], count: 0, completion: Whole))
          produce if (max == Some(min)) { produce copies } else { produce Lead(classes: copies.classes, count: copies.count, completion: Partial) }
        },
      }
    },
    _ => Lead(classes: [], count: 0, completion: Partial),
  }
}

// `lead` followed by `remaining` copies of the whole-match lead `single`,
// stopping once the class cap cuts it short.
function leadCopies(single: Lead, remaining: Int, lead: Lead): Lead {
  return match lead.completion {
    Whole if remaining > 0 => leadCopies(single: single, remaining: minus(left: remaining, right: 1), lead: joinLead(front: lead, back: single)),
    _ => lead,
  }
}

// Whole-match lead `front` followed by `back`, keeping at most
// `maxStartChecks` classes; dropping any of `back`'s makes it Partial.
function joinLead(front: Lead, back: Lead): Lead {
  let room = minus(left: maxStartChecks, right: front.count)
  let taken = takeClasses(classes: back.classes, count: room, reversed: [])
  let takenCount = if (back.count > room) { produce room } else { produce back.count }
  return Lead(
    classes: list.fold(over: list.reverse(of: front.classes), from: taken, with: (all: List<List<CodeRange>>, ranges: List<CodeRange>) => list.prepend(item: ranges, onto: all)),
    count: plus(left: front.count, right: takenCount),
    completion: if (back.count > room) { produce Partial } else { produce back.completion },
  )
}

function leadOfSequence(items: List<Node>, lead: Lead): Lead {
  return match items {
    [] => lead,
    [item, ...rest] => {
      let joined = joinLead(front: lead, back: leadOf(node: item))
      produce match joined.completion {
        Whole => leadOfSequence(items: rest, lead: joined),
        Partial => joined,
      }
    },
  }
}

function firstOf(node: Node): First {
  return match node {
    Empty | TextStart | TextEnd => First(ranges: [], nullable: Nullable),
    Char(value) => First(ranges: [CodeRange(low: value, high: value)], nullable: NotNullable),
    AnyButNewline => First(ranges: [CodeRange(low: 0, high: 9), CodeRange(low: 11, high: 1114111)], nullable: NotNullable),
    Set(ranges, count: _) => First(ranges: rangeList(ranges: ranges, reversed: []), nullable: NotNullable),
    Concat(items) => firstOfSequence(items: items, ranges: []),
    Alternate(items) => list.fold(
      over: items,
      from: First(ranges: [], nullable: NotNullable),
      with: (union: First, item: Node) => {
        let next = firstOf(node: item)
        produce First(
          ranges: prependRanges(ranges: next.ranges, onto: union.ranges),
          nullable: match next.nullable {
            Nullable => Nullable,
            NotNullable => union.nullable,
          },
        )
      },
    ),
    Group(index: _, node: inner) => firstOf(node: inner),
    Repeat(node: inner, min, max: _, greed: _) => {
      let single = firstOf(node: inner)
      produce if (min == 0) { produce First(ranges: single.ranges, nullable: Nullable) } else { produce single }
    },
  }
}

function firstOfSequence(items: List<Node>, ranges: List<CodeRange>): First {
  return match items {
    [] => First(ranges: ranges, nullable: Nullable),
    [item, ...rest] => {
      let next = firstOf(node: item)
      let union = prependRanges(ranges: next.ranges, onto: ranges)
      produce match next.nullable {
        NotNullable => First(ranges: union, nullable: NotNullable),
        Nullable => firstOfSequence(items: rest, ranges: union),
      }
    },
  }
}

function rangeList(ranges: Ranges, reversed: List<CodeRange>): List<CodeRange> {
  return match ranges {
    RangeCons(low, high, rest) => rangeList(ranges: rest, reversed: list.prepend(item: CodeRange(low: low, high: high), onto: reversed)),
    NoRanges => reversed,
  }
}

// UTF-8 lead bytes of the code points in `ranges`, as byte ranges.
function leadRanges(ranges: List<CodeRange>, reversed: List<CodeRange>): List<CodeRange> {
  return match ranges {
    [] => reversed,
    [range, ...rest] => leadRanges(
      ranges: rest,
      reversed: leadPart(range: range, low: 65536, high: 1114111, base: 240, shift: 262144, reversed: leadPart(
        range: range,
        low: 2048,
        high: 65535,
        base: 224,
        shift: 4096,
        reversed: leadPart(range: range, low: 128, high: 2047, base: 192, shift: 64, reversed: leadPart(range: range, low: 0, high: 127, base: 0, shift: 1, reversed: reversed)),
      )),
    ),
  }
}

// Lead bytes `base + cp / shift` of the part of `range` within [low, high].
function leadPart(range: CodeRange, low: Int, high: Int, base: Int, shift: Int, reversed: List<CodeRange>): List<CodeRange> {
  let from = if (range.low > low) { produce range.low } else { produce low }
  let to = if (range.high < high) { produce range.high } else { produce high }
  if (from > to) {
    return reversed
  }
  return list.prepend(item: CodeRange(low: plus(left: base, right: quotient(of: from, by: shift)), high: plus(left: base, right: quotient(of: to, by: shift))), onto: reversed)
}

// One table byte per value 0..255: 1 inside the sorted, disjoint `ranges`.
function startTable(ranges: List<CodeRange>, byte: Int, reversed: List<Int>): Bytes {
  if (byte > 255) {
    return bytes.fromIntList(of: list.reverse(of: reversed))
  }
  return match ranges {
    [range, ...rest] if range.high < byte => startTable(ranges: rest, byte: byte, reversed: reversed),
    [range, ..._] if range.low <= byte => startTable(ranges: ranges, byte: plus(left: byte, right: 1), reversed: list.prepend(item: 1, onto: reversed)),
    _ => startTable(ranges: ranges, byte: plus(left: byte, right: 1), reversed: list.prepend(item: 0, onto: reversed)),
  }
}

// Maximal runs of adjacent literal code points that every match contains.
// Only mandatory parts are searched: sequences, groups and repetitions with
// a positive minimum, never alternatives or optional parts.
function requiredRuns(node: Node): List<List<Int>> {
  return match node {
    Char(value) => [[value]],
    Concat(items) => requiredInSequence(items: items, run: [], found: []),
    Group(index: _, node: inner) => requiredRuns(node: inner),
    Repeat(node: inner, min, max: _, greed: _) => if (min > 0) { produce requiredRuns(node: inner) } else { produce [] },
    _ => [],
  }
}

// `run` is the current literal run, reversed.
function requiredInSequence(items: List<Node>, run: List<Int>, found: List<List<Int>>): List<List<Int>> {
  return match items {
    [] => flushRequired(run: run, found: found),
    [Char(value), ...rest] => requiredInSequence(items: rest, run: list.prepend(item: value, onto: run), found: found),
    [item, ...rest] => requiredInSequence(
      items: rest,
      run: [],
      found: list.fold(over: requiredRuns(node: item), from: flushRequired(run: run, found: found), with: (all: List<List<Int>>, inner: List<Int>) => list.prepend(item: inner, onto: all)),
    ),
  }
}

function flushRequired(run: List<Int>, found: List<List<Int>>): List<List<Int>> {
  return match run {
    [] => found,
    _ => list.prepend(item: list.reverse(of: run), onto: found),
  }
}

// The `maxRequired` longest runs.
function longestRuns(runs: List<List<Int>>): List<List<Int>> {
  return takeRuns(runs: list.sort(over: runs, by: longerFirst), count: maxRequired, reversed: [])
}

function takeRuns(runs: List<List<Int>>, count: Int, reversed: List<List<Int>>): List<List<Int>> {
  return match runs {
    [run, ...rest] if count > 0 => takeRuns(runs: rest, count: minus(left: count, right: 1), reversed: list.prepend(item: run, onto: reversed)),
    _ => list.reverse(of: reversed),
  }
}

function longerFirst(left: List<Int>, right: List<Int>): Ordering {
  let leftLength = runLength(of: left)
  let rightLength = runLength(of: right)
  return if (leftLength > rightLength) {
    produce Less
  } else if (leftLength < rightLength) {
    produce Greater
  } else {
    produce Equal
  }
}

function runLength(of: List<Int>): Int {
  return match list.length(of: of) {
    Ok(value) => value,
    Err(_) => panic("regex literal length invariant"),
  }
}

function prefixOf(node: Node): Prefix {
  return match node {
    Empty | TextStart => Prefix(reversed: [], completion: Whole),
    Char(value) => Prefix(reversed: [value], completion: Whole),
    Concat(items) => prefixOfSequence(items: items, reversed: []),
    Group(index: _, node: inner) => prefixOf(node: inner),
    Repeat(node: inner, min, max: _, greed: _) => if (min > 0) {
      produce Prefix(reversed: prefixOf(node: inner).reversed, completion: Partial)
    } else {
      produce Prefix(reversed: [], completion: Partial)
    },
    _ => Prefix(reversed: [], completion: Partial),
  }
}

function prefixOfSequence(items: List<Node>, reversed: List<Int>): Prefix {
  return match items {
    [] => Prefix(reversed: reversed, completion: Whole),
    [item, ...rest] => {
      let next = prefixOf(node: item)
      let joined = list.fold(over: list.reverse(of: next.reversed), from: reversed, with: (all: List<Int>, value: Int) => list.prepend(item: value, onto: all))
      produce match next.completion {
        Whole => prefixOfSequence(items: rest, reversed: joined),
        Partial => Prefix(reversed: joined, completion: Partial),
      }
    },
  }
}

// UTF-8 encoding of `scalars`.
function utf8Of(scalars: List<Int>): Bytes {
  return match scalars {
    [] => bytes.empty,
    _ => bytes.fromIntList(of: list.fold(
      over: list.reverse(of: scalars),
      from: [],
      with: (encodedTail: List<Int>, scalar: Int) => prependUtf8(scalar: scalar, onto: encodedTail),
    )),
  }
}

// UTF-8 bytes of `scalar`, in order, in front of `onto`.
function prependUtf8(scalar: Int, onto: List<Int>): List<Int> {
  if (scalar < 128) {
    return list.prepend(item: scalar, onto: onto)
  }
  let last = list.prepend(item: plus(left: 128, right: remainder(of: scalar, by: 64)), onto: onto)
  if (scalar < 2048) {
    return list.prepend(item: plus(left: 192, right: quotient(of: scalar, by: 64)), onto: last)
  }
  let penultimate = list.prepend(item: plus(left: 128, right: remainder(of: quotient(of: scalar, by: 64), by: 64)), onto: last)
  if (scalar < 65536) {
    return list.prepend(item: plus(left: 224, right: quotient(of: scalar, by: 4096)), onto: penultimate)
  }
  let second = list.prepend(item: plus(left: 128, right: remainder(of: quotient(of: scalar, by: 4096), by: 64)), onto: penultimate)
  return list.prepend(item: plus(left: 240, right: quotient(of: scalar, by: 262144)), onto: second)
}

function remainder(of: Int, by: Int): Int {
  return match of % by {
    Ok(value) => value,
    Err(_) => panic("regex arithmetic invariant"),
  }
}

// What `nodeSize` measures: emitted instructions (for jump targets), or the
// compile budget, which also charges each character-class range.
type Measure = | Instructions | Budget

// Size of `node` under `measure`, saturating just above the program cap.
function nodeSize(node: Node, measure: Measure): Int {
  return match node {
    Empty => 0,
    Char(_) | AnyButNewline | TextStart | TextEnd => 1,
    // A class also pays for its ranges, which every copy shares.
    Set(ranges: _, count) => match measure {
      Instructions => 1,
      Budget => saturate(of: plus(left: count, right: 1)),
    },
    Concat(items) => list.fold(over: items, from: 0, with: (total: Int, item: Node) => saturate(of: plus(left: total, right: nodeSize(node: item, measure: measure)))),
    Alternate(items) => list.fold(
      over: items,
      from: -2,
      with: (total: Int, item: Node) => saturate(of: plus(left: total, right: plus(left: nodeSize(node: item, measure: measure), right: 2))),
    ),
    Group(index: _, node: inner) => saturate(of: plus(left: nodeSize(node: inner, measure: measure), right: 2)),
    Repeat(node: inner, min, max, greed: _) => {
      let single = nodeSize(node: inner, measure: measure)
      produce match max {
        None => if (min == 0) {
          produce saturate(of: plus(left: single, right: 2))
        } else {
          produce saturate(of: plus(left: times(left: min, right: single), right: 1))
        },
        Some(limit) => saturate(of: plus(
          left: times(left: min, right: single),
          right: times(left: minus(left: limit, right: min), right: plus(left: single, right: 1)),
        )),
      }
    },
  }
}

function saturate(of: Int): Int {
  return if (of > maxProgram) { produce plus(left: maxProgram, right: 1) } else { produce of }
}

function instruction(code: Code, inst: Inst): Code {
  return Code(insts: list.prepend(item: inst, onto: code.insts), pc: plus(left: code.pc, right: 1))
}

function emit(node: Node, code: Code): Code {
  let next = plus(left: code.pc, right: 1)
  return match node {
    Empty => code,
    Char(value) => instruction(code: code, inst: Inst(op: opChar, a: value, b: next, ranges: NoRanges)),
    AnyButNewline => instruction(code: code, inst: Inst(op: opAny, a: 0, b: next, ranges: NoRanges)),
    Set(ranges, count: _) => instruction(code: code, inst: Inst(op: opSet, a: 0, b: next, ranges: ranges)),
    TextStart => instruction(code: code, inst: Inst(op: opStart, a: 0, b: next, ranges: NoRanges)),
    TextEnd => instruction(code: code, inst: Inst(op: opEnd, a: 0, b: next, ranges: NoRanges)),
    Concat(items) => list.fold(over: items, from: code, with: (built: Code, item: Node) => emit(node: item, code: built)),
    Alternate(items) => emitAlternatives(items: items, end: plus(left: code.pc, right: nodeSize(node: node, measure: Instructions)), code: code),
    Group(index, node: inner) => {
      let body = emit(node: inner, code: instruction(code: code, inst: Inst(op: opSave, a: times(left: index, right: 2), b: next, ranges: NoRanges)))
      produce instruction(
        code: body,
        inst: Inst(op: opSave, a: plus(left: times(left: index, right: 2), right: 1), b: plus(left: body.pc, right: 1), ranges: NoRanges),
      )
    },
    Repeat(node: inner, min, max, greed) => {
      let single = nodeSize(node: inner, measure: Instructions)
      produce match max {
        None => if (min == 0) {
          // L: Split(L+1, exit); inner; Jump L
          let exit = plus(left: code.pc, right: plus(left: single, right: 2))
          let looped = emit(node: inner, code: splitInstruction(code: code, prefer: next, other: exit, greed: greed))
          produce instruction(code: looped, inst: Inst(op: opJump, a: code.pc, b: 0, ranges: NoRanges))
        } else {
          // (min - 1) copies, then L: inner; Split(L, exit)
          let copies = emitCopies(node: inner, count: minus(left: min, right: 1), code: code)
          let body = emit(node: inner, code: copies)
          produce splitInstruction(code: body, prefer: copies.pc, other: plus(left: body.pc, right: 1), greed: greed)
        },
        Some(limit) => emitOptional(
          node: inner,
          count: minus(left: limit, right: min),
          single: single,
          greed: greed,
          code: emitCopies(node: inner, count: min, code: code),
        ),
      }
    },
  }
}

// Split preferring `prefer` when greedy and `other` when lazy.
function splitInstruction(code: Code, prefer: Int, other: Int, greed: Greed): Code {
  return match greed {
    Greedy => instruction(code: code, inst: Inst(op: opSplit, a: prefer, b: other, ranges: NoRanges)),
    Lazy => instruction(code: code, inst: Inst(op: opSplit, a: other, b: prefer, ranges: NoRanges)),
  }
}

function emitCopies(node: Node, count: Int, code: Code): Code {
  // Copies of a body that emits nothing (e.g. `(?:a{0}){1000}`) are skipped
  // outright, so nested counted repeats cannot cost min^depth steps.
  if (count <= 0 || nodeSize(node: node, measure: Instructions) == 0) {
    return code
  }
  return emitCopies(node: node, count: minus(left: count, right: 1), code: emit(node: node, code: code))
}

// (x(x(x)?)?)?: every Split jumps to the end of the whole chain.
function emitOptional(node: Node, count: Int, single: Int, greed: Greed, code: Code): Code {
  if (count <= 0) {
    return code
  }
  let exit = plus(left: code.pc, right: times(left: count, right: plus(left: single, right: 1)))
  let body = emit(node: node, code: splitInstruction(code: code, prefer: plus(left: code.pc, right: 1), other: exit, greed: greed))
  return emitOptional(node: node, count: minus(left: count, right: 1), single: single, greed: greed, code: body)
}

function emitAlternatives(items: List<Node>, end: Int, code: Code): Code {
  return match items {
    [] => code,
    [last] => emit(node: last, code: code),
    [item, ...rest] => {
      let next = plus(left: code.pc, right: plus(left: nodeSize(node: item, measure: Instructions), right: 2))
      let body = emit(node: item, code: splitInstruction(code: code, prefer: plus(left: code.pc, right: 1), other: next, greed: Greedy))
      produce emitAlternatives(items: rest, end: end, code: instruction(code: body, inst: Inst(op: opJump, a: end, b: 0, ranges: NoRanges)))
    },
  }
}

function parseAlternation(source: Source, reversed: List<Node>): Result<Parsed, RegexError> {
  let branch = try parseConcat(source: source, reversed: [])
  let alternatives = list.prepend(item: branch.node, onto: reversed)
  return match branch.source.rest {
    [124, ...tail] => parseAlternation(source: advance(source: branch.source, rest: tail), reversed: alternatives),
    _ => Ok(Parsed(
      node: match alternatives {
        [single] => single,
        _ => Alternate(list.reverse(of: alternatives)),
      },
      source: branch.source,
    )),
  }
}

function parseConcat(source: Source, reversed: List<Node>): Result<Parsed, RegexError> {
  return match source.rest {
    [] | [124, ..._] | [41, ..._] => Ok(Parsed(
      node: match reversed {
        [] => Empty,
        [single] => single,
        _ => Concat(list.reverse(of: reversed)),
      },
      source: source,
    )),
    _ => {
      let item = try parseRepeat(source: source)
      produce parseConcat(source: item.source, reversed: list.prepend(item: item.node, onto: reversed))
    },
  }
}

function parseRepeat(source: Source): Result<Parsed, RegexError> {
  let atom = try parseAtom(source: source)
  let quantified = try parseQuantifier(source: atom.source)
  return match quantified {
    None => Ok(atom),
    Some(found) => {
      let lazy = match found.source.rest {
        [63, ...tail] => Some(advance(source: found.source, rest: tail)),
        _ => None,
      }
      let after = match lazy {
        Some(rest) => rest,
        None => found.source,
      }
      let stacked = try parseQuantifier(source: after)
      produce match stacked {
        Some(_) => Err(RegexError(message: "nested repetition operator at index " + int.toString(of: after.at))),
        None => Ok(Parsed(
          node: Repeat(
            node: atom.node,
            min: found.min,
            max: found.max,
            greed: match lazy {
              Some(_) => Lazy,
              None => Greedy,
            },
          ),
          source: after,
        )),
      }
    },
  }
}

function parseQuantifier(source: Source): Result<Option<Quantified>, RegexError> {
  return match source.rest {
    [42, ...tail] => Ok(Some(Quantified(min: 0, max: None, source: advance(source: source, rest: tail)))),
    [43, ...tail] => Ok(Some(Quantified(min: 1, max: None, source: advance(source: source, rest: tail)))),
    [63, ...tail] => Ok(Some(Quantified(min: 0, max: Some(1), source: advance(source: source, rest: tail)))),
    [123, ...tail] => parseBraces(source: source, rest: tail),
    _ => Ok(None),
  }
}

// `{m}`, `{m,}` or `{m,n}`; anything else leaves `{` to be a literal.
function parseBraces(source: Source, rest: List<Int>): Result<Option<Quantified>, RegexError> {
  let low = digits(rest: rest, value: 0, count: 0)
  if (low.count == 0) {
    return Ok(None)
  }
  let shape = match low.rest {
    [125, ...tail] => Some({ max: Some(low.value), tail: tail, width: 0 }),
    [44, 125, ...tail] => Some({ max: None, tail: tail, width: 1 }),
    [44, ...afterComma] => {
      let high = digits(rest: afterComma, value: 0, count: 0)
      produce match high.rest {
        [125, ...tail] if high.count > 0 => Some({ max: Some(high.value), tail: tail, width: plus(left: high.count, right: 1) }),
        _ => None,
      }
    },
    _ => None,
  }
  return match shape {
    None => Ok(None),
    Some(found) => {
      let tooLarge = low.value > maxRepeat || match found.max {
        Some(high) => high > maxRepeat,
        None => false,
      }
      produce if (tooLarge) {
        produce Err(RegexError(message: "repetition count above 1000 at index " + int.toString(of: source.at)))
      } else if (match found.max {
        Some(high) => high < low.value,
        None => false,
      }) {
        produce Err(RegexError(message: "repetition range with max below min at index " + int.toString(of: source.at)))
      } else {
        produce Ok(Some(Quantified(
          min: low.value,
          max: found.max,
          source: Source(
            rest: found.tail,
            at: plus(left: source.at, right: plus(left: plus(left: low.count, right: found.width), right: 2)),
            groups: source.groups,
            depth: source.depth,
          ),
        )))
      }
    },
  }
}

// Decimal digits; values saturate above the repetition cap.
function digits(rest: List<Int>, value: Int, count: Int) {
  return match rest {
    [digit, ...tail] if digit >= 48 && digit <= 57 => digits(
      rest: tail,
      value: if (value > maxRepeat) { produce value } else { produce plus(left: times(left: value, right: 10), right: minus(left: digit, right: 48)) },
      count: plus(left: count, right: 1),
    ),
    _ => { value: value, rest: rest, count: count },
  }
}

function parseAtom(source: Source): Result<Parsed, RegexError> {
  let at = source.at
  return match source.rest {
    [] => Err(RegexError(message: "unexpected end of pattern")),
    [40, 63, 58, ...tail] => parseGroup(source: Source(rest: tail, at: plus(left: at, right: 3), groups: source.groups, depth: source.depth), index: None, start: at),
    [40, 63, ..._] => Err(RegexError(message: "unsupported group syntax (? at index " + int.toString(of: at))),
    [40, ...tail] => {
      let index = plus(left: source.groups, right: 1)
      produce parseGroup(source: Source(rest: tail, at: plus(left: at, right: 1), groups: index, depth: source.depth), index: Some(index), start: at)
    },
    [91, ...tail] => parseClass(source: advance(source: source, rest: tail), start: at),
    [46, ...tail] => Ok(Parsed(node: AnyButNewline, source: advance(source: source, rest: tail))),
    [94, ...tail] => Ok(Parsed(node: TextStart, source: advance(source: source, rest: tail))),
    [36, ...tail] => Ok(Parsed(node: TextEnd, source: advance(source: source, rest: tail))),
    [92, ...tail] => {
      let escaped = try parseEscape(source: advance(source: source, rest: tail), start: at)
      produce Ok(Parsed(
        node: match escaped.single {
          Some(value) => Char(value),
          None => setOf(ranges: escaped.ranges),
        },
        source: escaped.source,
      ))
    },
    [42, ..._] | [43, ..._] | [63, ..._] => Err(RegexError(message: "repetition operator without operand at index " + int.toString(of: at))),
    [123, ...tail] => match parseBraces(source: source, rest: tail) {
      Ok(None) => Ok(Parsed(node: Char(123), source: advance(source: source, rest: tail))),
      Ok(Some(_)) | Err(_) => Err(RegexError(message: "repetition operator without operand at index " + int.toString(of: at))),
    },
    [value, ...tail] => Ok(Parsed(node: Char(value), source: advance(source: source, rest: tail))),
  }
}

function parseGroup(source: Source, index: Option<Int>, start: Int): Result<Parsed, RegexError> {
  if (source.depth >= maxDepth) {
    return Err(RegexError(message: "groups nested deeper than 200 at index " + int.toString(of: start)))
  }
  let inner = try parseAlternation(
    source: Source(rest: source.rest, at: source.at, groups: source.groups, depth: plus(left: source.depth, right: 1)),
    reversed: [],
  )
  return match inner.source.rest {
    [41, ...tail] => Ok(Parsed(
      node: match index {
        Some(number) => Group(index: number, node: inner.node),
        None => inner.node,
      },
      source: Source(rest: tail, at: plus(left: inner.source.at, right: 1), groups: inner.source.groups, depth: source.depth),
    )),
    _ => Err(RegexError(message: "missing ) for group at index " + int.toString(of: start))),
  }
}

// After a backslash. Yields either one code point or a class's ranges.
function parseEscape(source: Source, start: Int): Result<ClassPart, RegexError> {
  return match source.rest {
    [] => Err(RegexError(message: "trailing backslash at index " + int.toString(of: start))),
    [value, ...tail] => {
      let after = advance(source: source, rest: tail)
      let single = (code: Int) => Ok(ClassPart(ranges: [], single: Some(code), source: after))
      let set = (ranges: List<CodeRange>) => Ok(ClassPart(ranges: ranges, single: None, source: after))
      produce match value {
        110 => single(code: 10),
        114 => single(code: 13),
        116 => single(code: 9),
        102 => single(code: 12),
        118 => single(code: 11),
        100 => set(ranges: digitRanges),
        68 => set(ranges: complement(ranges: digitRanges, from: 0, reversed: [])),
        119 => set(ranges: wordRanges),
        87 => set(ranges: complement(ranges: wordRanges, from: 0, reversed: [])),
        115 => set(ranges: spaceRanges),
        83 => set(ranges: complement(ranges: spaceRanges, from: 0, reversed: [])),
        _ => if ((value >= 33 && value <= 47) || (value >= 58 && value <= 64) || (value >= 91 && value <= 96) || (value >= 123 && value <= 126)) {
          produce single(code: value)
        } else {
          produce Err(RegexError(message: "invalid escape \\" + string.fromCodePoint(of: value) + " at index " + int.toString(of: start)))
        },
      }
    },
  }
}

let digitRanges = [CodeRange(low: 48, high: 57)]
let wordRanges = [CodeRange(low: 48, high: 57), CodeRange(low: 65, high: 90), CodeRange(low: 95, high: 95), CodeRange(low: 97, high: 122)]
let spaceRanges = [CodeRange(low: 9, high: 10), CodeRange(low: 12, high: 13), CodeRange(low: 32, high: 32)]

// Complement of sorted, disjoint ranges within [0, U+10FFFF].
function complement(ranges: List<CodeRange>, from: Int, reversed: List<CodeRange>): List<CodeRange> {
  return match ranges {
    [] => list.reverse(of: if (from <= 1114111) { produce list.prepend(item: CodeRange(low: from, high: 1114111), onto: reversed) } else { produce reversed }),
    [range, ...rest] => complement(
      ranges: rest,
      from: plus(left: range.high, right: 1),
      reversed: if (range.low > from) { produce list.prepend(item: CodeRange(low: from, high: minus(left: range.low, right: 1)), onto: reversed) } else { produce reversed },
    ),
  }
}

function parseClass(source: Source, start: Int): Result<Parsed, RegexError> {
  let negated = match source.rest {
    [94, ..._] => true,
    _ => false,
  }
  let body = if (negated) {
    produce advance(source: source, rest: dropFirst(of: source.rest))
  } else {
    produce source
  }
  let parsed = try classItems(source: body, start: start, first: true, reversed: [])
  let merged = mergeRanges(sorted: list.sort(over: parsed.ranges, by: compareRanges), reversed: [])
  return Ok(Parsed(
    node: setOf(ranges: if (negated) { produce complement(ranges: merged, from: 0, reversed: []) } else { produce merged }),
    source: parsed.source,
  ))
}

function classItems(source: Source, start: Int, first: Bool, reversed: List<CodeRange>): Result<ClassPart, RegexError> {
  return match source.rest {
    [] => Err(RegexError(message: "missing ] for character class at index " + int.toString(of: start))),
    [93, ...tail] if !first => Ok(ClassPart(ranges: reversed, single: None, source: advance(source: source, rest: tail))),
    _ => {
      let low = try classAtom(source: source, start: start)
      produce match low.single {
        None => classItems(source: low.source, start: start, first: false, reversed: prependRanges(ranges: low.ranges, onto: reversed)),
        Some(lowValue) => match low.source.rest {
          [45, 93, ..._] | [45] => classItems(source: low.source, start: start, first: false, reversed: list.prepend(item: CodeRange(low: lowValue, high: lowValue), onto: reversed)),
          [45, ...tail] => {
            let high = try classAtom(source: advance(source: low.source, rest: tail), start: start)
            produce match high.single {
              None => Err(RegexError(message: "class escape used as range end at index " + int.toString(of: low.source.at))),
              Some(highValue) => if (highValue < lowValue) {
                produce Err(RegexError(message: "inverted range " + string.fromCodePoint(of: lowValue) + "-" + string.fromCodePoint(of: highValue) + " in character class at index " + int.toString(of: start)))
              } else {
                produce classItems(source: high.source, start: start, first: false, reversed: list.prepend(item: CodeRange(low: lowValue, high: highValue), onto: reversed))
              },
            }
          },
          _ => classItems(source: low.source, start: start, first: false, reversed: list.prepend(item: CodeRange(low: lowValue, high: lowValue), onto: reversed)),
        },
      }
    },
  }
}

function classAtom(source: Source, start: Int): Result<ClassPart, RegexError> {
  return match source.rest {
    [] => Err(RegexError(message: "missing ] for character class at index " + int.toString(of: start))),
    [92, ...tail] => parseEscape(source: advance(source: source, rest: tail), start: source.at),
    [value, ...tail] => Ok(ClassPart(ranges: [], single: Some(value), source: advance(source: source, rest: tail))),
  }
}

// Builds the VM's range chain once per class; repeated copies share it.
function setOf(ranges: List<CodeRange>): Node {
  return Set(
    ranges: list.fold(
      over: list.reverse(of: ranges),
      from: NoRanges,
      with: (built: Ranges, range: CodeRange) => RangeCons(low: range.low, high: range.high, rest: built),
    ),
    count: match list.length(of: ranges) {
      Ok(value) => value,
      Err(_) => panic("regex class size invariant"),
    },
  )
}

function prependRanges(ranges: List<CodeRange>, onto: List<CodeRange>): List<CodeRange> {
  return match ranges {
    [] => onto,
    [range, ...rest] => prependRanges(ranges: rest, onto: list.prepend(item: range, onto: onto)),
  }
}

function compareRanges(left: CodeRange, right: CodeRange): Ordering {
  return if (left.low < right.low) {
    produce Less
  } else if (left.low > right.low) {
    produce Greater
  } else {
    produce Equal
  }
}

function mergeRanges(sorted: List<CodeRange>, reversed: List<CodeRange>): List<CodeRange> {
  return match sorted {
    [] => list.reverse(of: reversed),
    [range, ...rest] => match reversed {
      [previous, ...older] if range.low <= plus(left: previous.high, right: 1) => mergeRanges(
        sorted: rest,
        reversed: list.prepend(
          item: CodeRange(low: previous.low, high: if (range.high > previous.high) { produce range.high } else { produce previous.high }),
          onto: older,
        ),
      ),
      _ => mergeRanges(sorted: rest, reversed: list.prepend(item: range, onto: reversed)),
    },
  }
}

function advance(source: Source, rest: List<Int>): Source {
  return Source(rest: rest, at: plus(left: source.at, right: 1), groups: source.groups, depth: source.depth)
}

function dropFirst(of: List<Int>): List<Int> {
  return match of {
    [] => [],
    [_, ...rest] => rest,
  }
}

function quotient(of: Int, by: Int): Int {
  return match of / by {
    Ok(value) => value,
    Err(_) => panic("regex arithmetic invariant"),
  }
}

function plus(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("regex arithmetic invariant"),
  }
}

function minus(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("regex arithmetic invariant"),
  }
}

function times(left: Int, right: Int): Int {
  return match left * right {
    Ok(value) => value,
    Err(_) => panic("regex arithmetic invariant"),
  }
}
