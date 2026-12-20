// uno:regex — RE2-style regular expressions run on a Pike VM (Thompson NFA
// simulation with submatch tracking). It never backtracks: one `find`,
// `isMatch` or `replace` takes O(text × program) time. `findAll`,
// `replaceAll` and `split` restart the search after each match, so like Go's
// regexp their worst case is O(matches × text × program).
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
export type Regex = Regex(private program: Program, private groups: Int)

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

// The VM uses small ADTs and Int opcodes rather than Lists, Bytes or wide
// sums: every List cell, Result-returning read and constructor test is a
// costly runtime call on the web target, while field reads are not.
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

// Balanced 4-way tree over program counters: child `first` holds pcs below
// `second`, child `second` those below `third`, and so on. Shallow trees keep
// the per-visit constructor tests few.
type Program =
  | Fork(second: Int, third: Int, fourth: Int, first: Program, secondChild: Program, thirdChild: Program, fourthChild: Program)
  | Leaf(inst: Inst)
  | Hole

// Per-position visited set mirroring the Program tree's shape.
type Seen =
  | SeenFork(first: Seen, second: Seen, third: Seen, fourth: Seen)
  | SeenLeaf
  | Unseen

// `inst.op` is opRevisit when the pc was already visited at this position.
type Visit = Visit(inst: Inst, seen: Seen)

// Capture log, newest first; a slot's value is its newest entry.
type Captures =
  | Saved(slot: Int, cp: Int, byte: Int, earlier: Captures)
  | Unsaved

// Pending epsilon work (pc to visit) and runnable threads (decoded inst).
type Work =
  | WorkAt(pc: Int, caps: Captures, rest: Work)
  | NoWork

type Ready =
  | ReadyAt(inst: Inst, caps: Captures, rest: Ready)
  | NoReady

type Added = Added(seen: Seen, ready: Ready)

type Context = Context(cp: Int, byte: Int, atEnd: Bool)

type Processed = Processed(seen: Seen, ready: Ready, matched: Option<Captures>)

type Cursor = Cursor(rest: List<Int>, cp: Int, byte: Int)

type Position = Position(cp: Int, byte: Int)

type Code = Code(insts: List<Inst>, pc: Int)

type Built = Built(program: Program, rest: List<Inst>)

let maxRepeat = 1000
let byteOrderMark = bytes.fromUtf8(of: "\u{feff}")
let maxProgram = 20000
let maxDepth = 200

let opChar = 0
let opAny = 1
let opSet = 2
let opSplit = 3
let opJump = 4
let opSave = 5
let opStart = 6
let opEnd = 7
let opAccept = 8
let opRevisit = -1
let revisited = Inst(op: opRevisit, a: 0, b: 0, ranges: NoRanges)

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
  let built = buildProgram(rest: list.reverse(of: list.prepend(item: accept, onto: code.insts)), low: 0, count: plus(left: code.pc, right: 1))
  return Ok(Regex(program: built.program, groups: parsed.source.groups))
}

export function isMatch(regex: Regex, text: String): RegexMatch {
  return match search(regex: regex, cursor: Cursor(rest: string.codePoints(of: text), cp: 0, byte: 0)) {
    Some(_) => Found,
    None => NotFound,
  }
}

/// The leftmost-first match, if any.
export function find(regex: Regex, text: String): Option<Match> {
  let encoded = bytes.fromUtf8(of: text)
  return match search(regex: regex, cursor: Cursor(rest: string.codePoints(of: text), cp: 0, byte: 0)) {
    None => None,
    Some(caps) => Some(toMatch(regex: regex, caps: caps, encoded: encoded)),
  }
}

/// Successive non-overlapping matches. After an empty match the search
/// resumes one code point later, so "a*" on "baa" finds "", "aa", "".
export function findAll(regex: Regex, text: String): List<Match> {
  let encoded = bytes.fromUtf8(of: text)
  return list.map(
    over: allCaps(
      regex: regex,
      cursor: Cursor(rest: string.codePoints(of: text), cp: 0, byte: 0),
      reversed: [],
    ),
    transform: (caps) => toMatch(regex: regex, caps: caps, encoded: encoded),
  )
}

/// Replace the first match with `with`, inserted literally (no `$` expansion).
export function replace(regex: Regex, text: String, with: String): String {
  let encoded = bytes.fromUtf8(of: text)
  return match search(regex: regex, cursor: Cursor(rest: string.codePoints(of: text), cp: 0, byte: 0)) {
    None => text,
    Some(caps) => textOf(encoded: bytes.concatAll(chunks: [
      bytes.slice(of: encoded, from: 0, to: position(caps: caps, slot: 0).byte),
      bytes.fromUtf8(of: with),
      bytes.slice(of: encoded, from: position(caps: caps, slot: 1).byte, to: bytes.length(of: encoded)),
    ])),
  }
}

/// Replace every `findAll` match with `with`, inserted literally.
export function replaceAll(regex: Regex, text: String, with: String): String {
  let encoded = bytes.fromUtf8(of: text)
  let replacement = bytes.fromUtf8(of: with)
  let matches = allCaps(regex: regex, cursor: Cursor(rest: string.codePoints(of: text), cp: 0, byte: 0), reversed: [])
  let pieces = list.fold(
    over: matches,
    from: { at: 0, reversed: [] },
    with: (state, caps: Captures) => ({
      at: position(caps: caps, slot: 1).byte,
      reversed: list.prepend(
        item: replacement,
        onto: list.prepend(item: bytes.slice(of: encoded, from: state.at, to: position(caps: caps, slot: 0).byte), onto: state.reversed),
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
  return splitPieces(
    regex: regex,
    encoded: encoded,
    cursor: Cursor(rest: string.codePoints(of: text), cp: 0, byte: 0),
    pieceStart: 0,
    pieceByte: 0,
    reversed: [],
  )
}

function splitPieces(
  regex: Regex,
  encoded: Bytes,
  cursor: Cursor,
  pieceStart: Int,
  pieceByte: Int,
  reversed: List<String>,
): List<String> {
  return match cursor.rest {
    [] => finishPieces(encoded: encoded, pieceByte: pieceByte, reversed: reversed),
    [_, ..._] => match search(regex: regex, cursor: cursor) {
      None => finishPieces(encoded: encoded, pieceByte: pieceByte, reversed: reversed),
      Some(caps) => {
        let start = position(caps: caps, slot: 0)
        let end = position(caps: caps, slot: 1)
        let atStart = advanceTo(cursor: cursor, cp: start.cp)
        produce match atStart.rest {
          [] => finishPieces(encoded: encoded, pieceByte: pieceByte, reversed: reversed),
          [_, ..._] => if (end.cp == pieceStart) {
            produce splitPieces(
              regex: regex,
              encoded: encoded,
              cursor: advanceOne(cursor: atStart),
              pieceStart: pieceStart,
              pieceByte: pieceByte,
              reversed: reversed,
            )
          } else {
            produce splitPieces(
              regex: regex,
              encoded: encoded,
              cursor: advanceTo(cursor: atStart, cp: end.cp),
              pieceStart: end.cp,
              pieceByte: end.byte,
              reversed: list.prepend(
                item: textOf(encoded: bytes.slice(of: encoded, from: pieceByte, to: start.byte)),
                onto: reversed,
              ),
            )
          },
        }
      },
    },
  }
}

function finishPieces(encoded: Bytes, pieceByte: Int, reversed: List<String>): List<String> {
  return list.reverse(of: list.prepend(
    item: textOf(encoded: bytes.slice(of: encoded, from: pieceByte, to: bytes.length(of: encoded))),
    onto: reversed,
  ))
}

function allCaps(regex: Regex, cursor: Cursor, reversed: List<Captures>): List<Captures> {
  return match search(regex: regex, cursor: cursor) {
    None => list.reverse(of: reversed),
    Some(caps) => {
      let start = position(caps: caps, slot: 0)
      let end = position(caps: caps, slot: 1)
      let atEnd = advanceTo(cursor: cursor, cp: end.cp)
      let found = list.prepend(item: caps, onto: reversed)
      produce if (end.cp > start.cp) {
        produce allCaps(regex: regex, cursor: atEnd, reversed: found)
      } else {
        produce match atEnd.rest {
          [] => list.reverse(of: found),
          [_, ..._] => allCaps(regex: regex, cursor: advanceOne(cursor: atEnd), reversed: found),
        }
      }
    },
  }
}

function advanceTo(cursor: Cursor, cp: Int): Cursor {
  if (cursor.cp >= cp) {
    return cursor
  }
  return advanceTo(cursor: advanceOne(cursor: cursor), cp: cp)
}

function advanceOne(cursor: Cursor): Cursor {
  return match cursor.rest {
    [] => cursor,
    [value, ...tail] => Cursor(
      rest: tail,
      cp: plus(left: cursor.cp, right: 1),
      byte: plus(left: cursor.byte, right: utf8Width(of: value)),
    ),
  }
}

function toMatch(regex: Regex, caps: Captures, encoded: Bytes): Match {
  let start = position(caps: caps, slot: 0)
  let end = position(caps: caps, slot: 1)
  return Match(
    start: start.cp,
    end: end.cp,
    text: textOf(encoded: bytes.slice(of: encoded, from: start.byte, to: end.byte)),
    groups: groupTexts(caps: caps, encoded: encoded, group: regex.groups, texts: []),
  )
}

// Built from the last group down so the result is in group order.
function groupTexts(caps: Captures, encoded: Bytes, group: Int, texts: List<Option<String>>): List<Option<String>> {
  if (group == 0) {
    return texts
  }
  let text = match newest(caps: caps, slot: times(left: group, right: 2)) {
    Saved(slot: _, cp: _, byte: startByte, earlier: _) => match newest(caps: caps, slot: plus(left: times(left: group, right: 2), right: 1)) {
      Saved(slot: _, cp: _, byte: endByte, earlier: _) => Some(textOf(encoded: bytes.slice(of: encoded, from: startByte, to: endByte))),
      Unsaved => None,
    },
    Unsaved => None,
  }
  return groupTexts(caps: caps, encoded: encoded, group: minus(left: group, right: 1), texts: list.prepend(item: text, onto: texts))
}

function position(caps: Captures, slot: Int): Position {
  return match newest(caps: caps, slot: slot) {
    Saved(slot: _, cp, byte, earlier: _) => Position(cp: cp, byte: byte),
    Unsaved => panic("regex match boundary invariant"),
  }
}

function newest(caps: Captures, slot: Int): Captures {
  return match caps {
    Unsaved => Unsaved,
    Saved(slot: saved, cp: _, byte: _, earlier) => if (saved == slot) { produce caps } else { produce newest(caps: earlier, slot: slot) },
  }
}

// Web's UTF-8 decoder drops one leading byte order mark, so leading U+FEFF
// scalars are restored explicitly; matched text must round-trip exactly.
function textOf(encoded: Bytes): String {
  let length = bytes.length(of: encoded)
  if (length >= 3 && bytes.slice(of: encoded, from: 0, to: 3) == byteOrderMark) {
    return "\u{feff}" + textOf(encoded: bytes.slice(of: encoded, from: 3, to: length))
  }
  return match bytes.toUtf8(of: encoded) {
    Some(value) => value,
    None => panic("regex UTF-8 boundary invariant"),
  }
}


// Leftmost-first search starting at `cursor`.
function search(regex: Regex, cursor: Cursor): Option<Captures> {
  return run(program: regex.program, cursor: cursor, carried: NoReady, seen: Unseen, matched: None)
}

// `carried` holds the threads for this position in reverse priority order,
// with `seen` their visited set.
function run(
  program: Program,
  cursor: Cursor,
  carried: Ready,
  seen: Seen,
  matched: Option<Captures>,
): Option<Captures> {
  let atEnd = match cursor.rest {
    [] => true,
    [_, ..._] => false,
  }
  // Until a match is found, a new lowest-priority thread starts here.
  let current = reverseReady(ready: match matched {
    None => addThreads(
      program: program,
      work: WorkAt(pc: 0, caps: Unsaved, rest: NoWork),
      context: Context(cp: cursor.cp, byte: cursor.byte, atEnd: atEnd),
      seen: seen,
      ready: carried,
    ).ready,
    Some(_) => carried,
  }, reversed: NoReady)
  return match cursor.rest {
    [] => match step(program: program, ready: current, input: -1, next: Context(cp: cursor.cp, byte: cursor.byte, atEnd: true), seen: Unseen, added: NoReady).matched {
      Some(caps) => Some(caps),
      None => matched,
    },
    [value, ...tail] => match current {
      ReadyAt(inst: _, caps: _, rest: _) => {
        let next = Context(
          cp: plus(left: cursor.cp, right: 1),
          byte: plus(left: cursor.byte, right: utf8Width(of: value)),
          atEnd: match tail {
            [] => true,
            [_, ..._] => false,
          },
        )
        let processed = step(program: program, ready: current, input: value, next: next, seen: Unseen, added: NoReady)
        produce run(
          program: program,
          cursor: Cursor(rest: tail, cp: next.cp, byte: next.byte),
          carried: processed.ready,
          seen: processed.seen,
          matched: match processed.matched {
            Some(caps) => Some(caps),
            None => matched,
          },
        )
      },
      // No thread survives here (e.g. a failed `$`); try the next position.
      NoReady => if (option.toBool(of: matched)) {
        produce matched
      } else {
        produce run(program: program, cursor: advanceOne(cursor: cursor), carried: NoReady, seen: Unseen, matched: None)
      },
    },
  }
}

// Runs threads in priority order over `input` (-1 at end of text). A thread
// reaching Accept records its captures and cuts all lower-priority threads.
function step(program: Program, ready: Ready, input: Int, next: Context, seen: Seen, added: Ready): Processed {
  return match ready {
    ReadyAt(inst, caps, rest) => if (inst.op == opAccept) {
      produce Processed(seen: seen, ready: added, matched: Some(caps))
    } else if (input >= 0 && consumes(inst: inst, input: input) == Consumes) {
      let grown = addThreads(program: program, work: WorkAt(pc: inst.b, caps: caps, rest: NoWork), context: next, seen: seen, ready: added)
      produce step(program: program, ready: rest, input: input, next: next, seen: grown.seen, added: grown.ready)
    } else {
      produce step(program: program, ready: rest, input: input, next: next, seen: seen, added: added)
    },
    NoReady => Processed(seen: seen, ready: added, matched: None),
  }
}

type Acceptance = | Consumes | Refuses

function consumes(inst: Inst, input: Int): Acceptance {
  return if (inst.op == opChar) {
    produce if (inst.a == input) { produce Consumes } else { produce Refuses }
  } else if (inst.op == opAny) {
    produce if (input != 10) { produce Consumes } else { produce Refuses }
  } else {
    produce inRanges(ranges: inst.ranges, value: input)
  }
}

function inRanges(ranges: Ranges, value: Int): Acceptance {
  return match ranges {
    RangeCons(low, high, rest) => if (value < low) {
      // Ranges are sorted and disjoint.
      produce Refuses
    } else if (value <= high) {
      produce Consumes
    } else {
      produce inRanges(ranges: rest, value: value)
    },
    NoRanges => Refuses,
  }
}

// Follows Jump/Split/Save/assertions depth-first in priority order with an
// explicit work stack, visiting each pc at most once per position. `ready`
// is in reverse priority order.
function addThreads(program: Program, work: Work, context: Context, seen: Seen, ready: Ready): Added {
  return match work {
    WorkAt(pc, caps, rest: pending) => {
      let visited = visit(program: program, seen: seen, pc: pc)
      let inst = visited.inst
      let op = inst.op
      produce if (op == opRevisit) {
        produce addThreads(program: program, work: pending, context: context, seen: seen, ready: ready)
      } else if (op == opSplit) {
        produce addThreads(
          program: program,
          work: WorkAt(pc: inst.a, caps: caps, rest: WorkAt(pc: inst.b, caps: caps, rest: pending)),
          context: context,
          seen: visited.seen,
          ready: ready,
        )
      } else if (op == opJump) {
        produce addThreads(program: program, work: WorkAt(pc: inst.a, caps: caps, rest: pending), context: context, seen: visited.seen, ready: ready)
      } else if (op == opSave) {
        produce addThreads(
          program: program,
          work: WorkAt(pc: inst.b, caps: Saved(slot: inst.a, cp: context.cp, byte: context.byte, earlier: caps), rest: pending),
          context: context,
          seen: visited.seen,
          ready: ready,
        )
      } else if (op == opStart || op == opEnd) {
        let holds = if (op == opStart) { produce context.cp == 0 } else { produce context.atEnd }
        produce addThreads(
          program: program,
          work: if (holds) { produce WorkAt(pc: inst.b, caps: caps, rest: pending) } else { produce pending },
          context: context,
          seen: visited.seen,
          ready: ready,
        )
      } else {
        produce addThreads(program: program, work: pending, context: context, seen: visited.seen, ready: ReadyAt(inst: inst, caps: caps, rest: ready))
      }
    },
    NoWork => Added(seen: seen, ready: ready),
  }
}

// Instruction at `pc`, or `revisited` when `seen` already holds it. Only a
// first visit allocates (the marked copy of the path to its leaf).
function visit(program: Program, seen: Seen, pc: Int): Visit {
  return match seen {
    Unseen => Visit(inst: lookup(program: program, pc: pc), seen: mark(program: program, seen: Unseen, pc: pc)),
    _ => if (seenAt(program: program, seen: seen, pc: pc) == Consumes) {
      produce Visit(inst: revisited, seen: seen)
    } else {
      produce Visit(inst: lookup(program: program, pc: pc), seen: mark(program: program, seen: seen, pc: pc))
    },
  }
}

function lookup(program: Program, pc: Int): Inst {
  return match program {
    Fork(second, third, fourth, first, secondChild, thirdChild, fourthChild) => if (pc < second) {
      produce lookup(program: first, pc: pc)
    } else if (pc < third) {
      produce lookup(program: secondChild, pc: pc)
    } else if (pc < fourth) {
      produce lookup(program: thirdChild, pc: pc)
    } else {
      produce lookup(program: fourthChild, pc: pc)
    },
    Leaf(inst) => inst,
    Hole => panic("regex program counter invariant"),
  }
}

// `Consumes` when `pc` is marked (reusing the two-valued answer type).
function seenAt(program: Program, seen: Seen, pc: Int): Acceptance {
  return match seen {
    SeenFork(first: seenFirst, second: seenSecond, third: seenThird, fourth: seenFourth) => match program {
      Fork(second, third, fourth, first, secondChild, thirdChild, fourthChild) => if (pc < second) {
        produce seenAt(program: first, seen: seenFirst, pc: pc)
      } else if (pc < third) {
        produce seenAt(program: secondChild, seen: seenSecond, pc: pc)
      } else if (pc < fourth) {
        produce seenAt(program: thirdChild, seen: seenThird, pc: pc)
      } else {
        produce seenAt(program: fourthChild, seen: seenFourth, pc: pc)
      },
      _ => panic("regex visited-set shape invariant"),
    },
    SeenLeaf => Consumes,
    Unseen => Refuses,
  }
}

function mark(program: Program, seen: Seen, pc: Int): Seen {
  return match program {
    Fork(second, third, fourth, first, secondChild, thirdChild, fourthChild) => match seen {
      SeenFork(first: seenFirst, second: seenSecond, third: seenThird, fourth: seenFourth) => if (pc < second) {
        produce SeenFork(first: mark(program: first, seen: seenFirst, pc: pc), second: seenSecond, third: seenThird, fourth: seenFourth)
      } else if (pc < third) {
        produce SeenFork(first: seenFirst, second: mark(program: secondChild, seen: seenSecond, pc: pc), third: seenThird, fourth: seenFourth)
      } else if (pc < fourth) {
        produce SeenFork(first: seenFirst, second: seenSecond, third: mark(program: thirdChild, seen: seenThird, pc: pc), fourth: seenFourth)
      } else {
        produce SeenFork(first: seenFirst, second: seenSecond, third: seenThird, fourth: mark(program: fourthChild, seen: seenFourth, pc: pc))
      },
      _ => if (pc < second) {
        produce SeenFork(first: mark(program: first, seen: Unseen, pc: pc), second: Unseen, third: Unseen, fourth: Unseen)
      } else if (pc < third) {
        produce SeenFork(first: Unseen, second: mark(program: secondChild, seen: Unseen, pc: pc), third: Unseen, fourth: Unseen)
      } else if (pc < fourth) {
        produce SeenFork(first: Unseen, second: Unseen, third: mark(program: thirdChild, seen: Unseen, pc: pc), fourth: Unseen)
      } else {
        produce SeenFork(first: Unseen, second: Unseen, third: Unseen, fourth: mark(program: fourthChild, seen: Unseen, pc: pc))
      },
    },
    Leaf(_) => SeenLeaf,
    Hole => panic("regex program counter invariant"),
  }
}

function reverseReady(ready: Ready, reversed: Ready): Ready {
  return match ready {
    ReadyAt(inst, caps, rest) => reverseReady(ready: rest, reversed: ReadyAt(inst: inst, caps: caps, rest: reversed)),
    NoReady => reversed,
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

// Balanced Program tree over `count` instructions starting at pc `low`.
function buildProgram(rest: List<Inst>, low: Int, count: Int): Built {
  if (count == 0) {
    return Built(program: Hole, rest: rest)
  }
  if (count == 1) {
    return match rest {
      [] => panic("regex program size invariant"),
      [inst, ...tail] => Built(program: Leaf(inst: inst), rest: tail),
    }
  }
  let quarter = quotient(of: count, by: 4)
  let extra = minus(left: count, right: times(left: quarter, right: 4))
  let sizeFirst = if (extra > 0) { produce plus(left: quarter, right: 1) } else { produce quarter }
  let sizeSecond = if (extra > 1) { produce plus(left: quarter, right: 1) } else { produce quarter }
  let sizeThird = if (extra > 2) { produce plus(left: quarter, right: 1) } else { produce quarter }
  let second = plus(left: low, right: sizeFirst)
  let third = plus(left: second, right: sizeSecond)
  let fourth = plus(left: third, right: sizeThird)
  let first = buildProgram(rest: rest, low: low, count: sizeFirst)
  let secondChild = buildProgram(rest: first.rest, low: second, count: sizeSecond)
  let thirdChild = buildProgram(rest: secondChild.rest, low: third, count: sizeThird)
  let fourthChild = buildProgram(rest: thirdChild.rest, low: fourth, count: minus(left: plus(left: low, right: count), right: fourth))
  return Built(
    program: Fork(
      second: second,
      third: third,
      fourth: fourth,
      first: first.program,
      secondChild: secondChild.program,
      thirdChild: thirdChild.program,
      fourthChild: fourthChild.program,
    ),
    rest: fourthChild.rest,
  )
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

function utf8Width(of: Int): Int {
  return if (of < 128) {
    produce 1
  } else if (of < 2048) {
    produce 2
  } else if (of < 65536) {
    produce 3
  } else {
    produce 4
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
