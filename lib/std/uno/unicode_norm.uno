// uno:unicode_norm — Unicode 17.0 canonical normalization (UAX #15).
//
// `nfd` applies full canonical decomposition (Hangul syllables
// algorithmically) and the Canonical Ordering Algorithm; `nfc` then applies
// canonical composition, which honours Full_Composition_Exclusion (only
// primary composites are in the composition table) and blocking. Results
// equal ECMAScript `String.prototype.normalize("NFD" | "NFC")` under Unicode
// 17.0.
//
// Pure ASCII text is returned unchanged without consulting any table. Other
// text is scanned as UTF-8 and cut into spans before every scalar that
// nothing earlier can interact with (see the property codes in
// unicode_norm_tables.uno). Spans whose scalars are all unchanged by the form
// are copied through as byte slices; only the remaining spans are decoded,
// normalized and re-encoded. Text that is already normalized is returned as
// is.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import { type Ordering, Less, Equal, Greater } from "uno:core"
import "uno:list" as list
import "uno:string" as string
import "file:./unicode_norm_tables.uno" as tables

/// `isNfd` / `isNfc` answer.
export type NormalForm = | Normalized | NotNormalized

type Mark = Mark(scalar: Int, combiningClass: Int)

type Form = | Decomposed | Composed

// Where `dirtySpan` stopped: a span [start, end) to normalize, or the end of
// the text.
type Scan =
  | DirtySpan(start: Int, end: Int)
  | Clean

type Role = | Inert | Boundary | Inside

let hangulBase = 44032
let hangulCount = 11172
let leadBase = 4352
let vowelBase = 4449
let trailBase = 4519
let vowelCount = 21
let trailCount = 28

// Property codes from unicode_norm_tables.uno.
let propertyInert = 0
let propertyBoundaryChanged = 89
let propertyCombinesBack = 90
let propertyStableComposite = 91

export function nfd(of: String): String {
  return normalize(of: of, form: Decomposed)
}

export function nfc(of: String): String {
  return normalize(of: of, form: Composed)
}

export function isNfd(of: String): NormalForm {
  return if (nfd(of: of) == of) { produce Normalized } else { produce NotNormalized }
}

export function isNfc(of: String): NormalForm {
  return if (nfc(of: of) == of) { produce Normalized } else { produce NotNormalized }
}

function normalize(of: String, form: Form): String {
  let length = string.utf8ByteLength(of: of)
  // Pure ASCII is already in every normalization form.
  if (string.length(of: of) == length) {
    return of
  }
  let encoded = bytes.fromUtf8(of: of)
  return match rebuild(encoded: encoded, length: length, form: form, copyFrom: 0, from: 0, reversed: []) {
    [] => of,
    chunks => textOf(encoded: bytes.concatAll(chunks: list.reverse(of: chunks))),
  }
}

// Normalizes every dirty span at or after byte `from`. `reversed` holds the
// output so far up to byte `copyFrom` of the input; it stays empty while
// every span normalizes to itself.
function rebuild(encoded: Bytes, length: Int, form: Form, copyFrom: Int, from: Int, reversed: List<Bytes>): List<Bytes> {
  return match dirtySpan(encoded: encoded, length: length, form: form, at: from, spanStart: from) {
    Clean => match reversed {
      [] => [],
      _ => list.prepend(item: bytes.slice(of: encoded, from: copyFrom, to: length), onto: reversed),
    },
    DirtySpan(start, end) => {
      let original = bytes.slice(of: encoded, from: start, to: end)
      let normalized = normalizeSpan(encoded: encoded, start: start, end: end, form: form)
      produce if (normalized == original) {
        produce rebuild(encoded: encoded, length: length, form: form, copyFrom: copyFrom, from: end, reversed: reversed)
      } else {
        produce rebuild(
          encoded: encoded,
          length: length,
          form: form,
          copyFrom: end,
          from: end,
          reversed: list.prepend(item: normalized, onto: list.prepend(item: bytes.slice(of: encoded, from: copyFrom, to: start), onto: reversed)),
        )
      }
    },
  }
}

// The first span at or after byte `at` that may change, where `spanStart` is
// the start of the span holding `at`. For NFC a span runs from a boundary
// scalar up to the next one; for NFD a span runs from a changed scalar up to
// the next scalar that NFD leaves unchanged (all of which are starters).
function dirtySpan(encoded: Bytes, length: Int, form: Form, at: Int, spanStart: Int): Scan {
  if (at >= length) {
    return Clean
  }
  let lead = match bytes.readU8(of: encoded, at: at) {
    Ok(value) => value,
    Err(_) => panic("normalization UTF-8 boundary invariant"),
  }
  if (lead < 128) {
    return dirtySpan(encoded: encoded, length: length, form: form, at: plus(left: at, right: 1), spanStart: at)
  }
  let next = plus(left: at, right: utf8Width(lead: lead))
  return match role(property: tables.property(of: scalarAt(encoded: encoded, at: at, lead: lead)), form: form) {
    Inert => dirtySpan(encoded: encoded, length: length, form: form, at: next, spanStart: at),
    Boundary => DirtySpan(start: at, end: spanEnd(encoded: encoded, length: length, form: form, at: next)),
    // NFD-inert scalars are starters without decompositions, which nothing
    // reorders across, so an NFD span can start at its first changed scalar.
    Inside => DirtySpan(
      start: match form {
        Decomposed => at,
        Composed => spanStart,
      },
      end: spanEnd(encoded: encoded, length: length, form: form, at: next),
    ),
  }
}

// Byte offset of the first boundary scalar at or after `at`, or `length`.
function spanEnd(encoded: Bytes, length: Int, form: Form, at: Int): Int {
  if (at >= length) {
    return length
  }
  let lead = byteAt(encoded: encoded, at: at)
  if (lead < 128) {
    return at
  }
  return match role(property: tables.property(of: scalarAt(encoded: encoded, at: at, lead: lead)), form: form) {
    Inside => spanEnd(encoded: encoded, length: length, form: form, at: plus(left: at, right: utf8Width(lead: lead))),
    _ => at,
  }
}

// How a scalar with this property splits text into spans under `form`:
// `Inert` scalars are unchanged and nothing before them interacts with them,
// `Boundary` scalars only have the latter guarantee, and `Inside` scalars
// belong to the span of the preceding boundary.
function role(property: Int, form: Form): Role {
  if (property == propertyInert) {
    return Inert
  }
  return match form {
    Decomposed => if (property == propertyCombinesBack) { produce Inert } else { produce Inside },
    Composed => if (property == propertyStableComposite) {
      produce Inert
    } else if (property == propertyBoundaryChanged) {
      produce Boundary
    } else {
      produce Inside
    },
  }
}

function normalizeSpan(encoded: Bytes, start: Int, end: Int, form: Form): Bytes {
  let ordered = reorder(rest: list.reverse(of: decomposeSpan(encoded: encoded, at: start, end: end, reversed: [])), run: [], out: [])
  let output = match form {
    Decomposed => ordered,
    Composed => compose(rest: list.reverse(of: ordered), starter: None, marks: [], lastClass: 0, out: []),
  }
  // `output` is reversed, so prepending each scalar's bytes yields them in order.
  return bytes.fromIntList(of: list.fold(
    over: output,
    from: [],
    with: (encodedTail: List<Int>, scalar: Int) => encodeScalar(scalar: scalar, onto: encodedTail),
  ))
}

// Full decomposition of the scalars in the UTF-8 bytes [at, end), reversed.
function decomposeSpan(encoded: Bytes, at: Int, end: Int, reversed: List<Int>): List<Int> {
  if (at >= end) {
    return reversed
  }
  let lead = byteAt(encoded: encoded, at: at)
  return decomposeSpan(
    encoded: encoded,
    at: plus(left: at, right: utf8Width(lead: lead)),
    end: end,
    reversed: decompose(scalar: scalarAt(encoded: encoded, at: at, lead: lead), onto: reversed),
  )
}

function scalarAt(encoded: Bytes, at: Int, lead: Int): Int {
  if (lead < 128) {
    return lead
  }
  let second = match bytes.readU8(of: encoded, at: plus(left: at, right: 1)) {
    Ok(value) => minus(left: value, right: 128),
    Err(_) => panic("normalization UTF-8 boundary invariant"),
  }
  if (lead < 224) {
    return plus(left: times(left: minus(left: lead, right: 192), right: 64), right: second)
  }
  let third = match bytes.readU8(of: encoded, at: plus(left: at, right: 2)) {
    Ok(value) => minus(left: value, right: 128),
    Err(_) => panic("normalization UTF-8 boundary invariant"),
  }
  if (lead < 240) {
    return plus(left: times(left: plus(left: times(left: minus(left: lead, right: 224), right: 64), right: second), right: 64), right: third)
  }
  let fourth = match bytes.readU8(of: encoded, at: plus(left: at, right: 3)) {
    Ok(value) => minus(left: value, right: 128),
    Err(_) => panic("normalization UTF-8 boundary invariant"),
  }
  return plus(
    left: times(left: plus(left: times(left: plus(left: times(left: minus(left: lead, right: 240), right: 64), right: second), right: 64), right: third), right: 64),
    right: fourth,
  )
}

function byteAt(encoded: Bytes, at: Int): Int {
  return match bytes.readU8(of: encoded, at: at) {
    Ok(value) => value,
    Err(_) => panic("normalization UTF-8 boundary invariant"),
  }
}

function utf8Width(lead: Int): Int {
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

// UTF-8 bytes of `scalar`, in order, in front of `onto`.
function encodeScalar(scalar: Int, onto: List<Int>): List<Int> {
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

// Web's UTF-8 decoder drops one leading byte order mark, so leading U+FEFF
// scalars are restored explicitly.
function textOf(encoded: Bytes): String {
  let length = bytes.length(of: encoded)
  let marks = leadingMarks(encoded: encoded, at: 0, length: length)
  let rest = if (marks == 0) { produce encoded } else { produce bytes.slice(of: encoded, from: times(left: marks, right: 3), to: length) }
  let text = match bytes.toUtf8(of: rest) {
    Some(value) => value,
    None => panic("normalization UTF-8 output invariant"),
  }
  if (marks == 0) {
    return text
  }
  return match string.repeat(of: "\u{feff}", count: marks) {
    Ok(prefix) => prefix + text,
    Err(_) => panic("normalization UTF-8 output invariant"),
  }
}

// Number of consecutive UTF-8 byte order marks (EF BB BF) from byte `at`.
function leadingMarks(encoded: Bytes, at: Int, length: Int): Int {
  if (plus(left: at, right: 3) > length || byteAt(encoded: encoded, at: at) != 239 || byteAt(encoded: encoded, at: plus(left: at, right: 1)) != 187 || byteAt(encoded: encoded, at: plus(left: at, right: 2)) != 191) {
    return quotient(of: at, by: 3)
  }
  return leadingMarks(encoded: encoded, at: plus(left: at, right: 3), length: length)
}

function decompose(scalar: Int, onto: List<Int>): List<Int> {
  if (scalar < 192) {
    return list.prepend(item: scalar, onto: onto)
  }
  let syllable = minus(left: scalar, right: hangulBase)
  if (syllable >= 0 && syllable < hangulCount) {
    let lead = plus(left: leadBase, right: quotient(of: syllable, by: times(left: vowelCount, right: trailCount)))
    let vowel = plus(left: vowelBase, right: quotient(of: remainder(of: syllable, by: times(left: vowelCount, right: trailCount)), by: trailCount))
    let trail = remainder(of: syllable, by: trailCount)
    let leading = list.prepend(item: vowel, onto: list.prepend(item: lead, onto: onto))
    return if (trail == 0) {
      produce leading
    } else {
      produce list.prepend(item: plus(left: trailBase, right: trail), onto: leading)
    }
  }
  return match tables.decomposition(of: scalar) {
    [] => list.prepend(item: scalar, onto: onto),
    [first] => decompose(scalar: first, onto: onto),
    [first, second] => decompose(scalar: second, onto: decompose(scalar: first, onto: onto)),
    _ => panic("canonical decomposition table invariant"),
  }
}

// Canonical Ordering Algorithm: each maximal run of non-starters is stably
// sorted by combining class. `run` and `out` are reversed.
function reorder(rest: List<Int>, run: List<Mark>, out: List<Int>): List<Int> {
  return match rest {
    [] => flushRun(run: run, out: out),
    [scalar, ...tail] => {
      let combining = combiningClass(of: scalar)
      produce if (combining == 0) {
        produce reorder(rest: tail, run: [], out: list.prepend(item: scalar, onto: flushRun(run: run, out: out)))
      } else {
        produce reorder(rest: tail, run: list.prepend(item: Mark(scalar: scalar, combiningClass: combining), onto: run), out: out)
      }
    },
  }
}

function flushRun(run: List<Mark>, out: List<Int>): List<Int> {
  return match run {
    [] => out,
    [single] => list.prepend(item: single.scalar, onto: out),
    _ => list.fold(
      over: list.sort(over: list.reverse(of: run), by: byClass),
      from: out,
      with: (reversed: List<Int>, mark: Mark) => list.prepend(item: mark.scalar, onto: reversed),
    ),
  }
}

function byClass(left: Mark, right: Mark): Ordering {
  return if (left.combiningClass < right.combiningClass) {
    produce Less
  } else if (left.combiningClass > right.combiningClass) {
    produce Greater
  } else {
    produce Equal
  }
}

// Canonical Composition Algorithm over canonically ordered input. `starter`
// is the last starter, `marks` (reversed) the uncomposed scalars after it,
// `lastClass` the class of the newest such mark (0 when there is none), and
// `out` (reversed) everything before the starter. Returns reversed order.
function compose(
  rest: List<Int>,
  starter: Option<Int>,
  marks: List<Int>,
  lastClass: Int,
  out: List<Int>,
): List<Int> {
  return match rest {
    [] => flushStarter(starter: starter, marks: marks, out: out),
    [scalar, ...tail] => {
      let combining = combiningClass(of: scalar)
      let composite = match starter {
        Some(first) if lastClass == 0 || lastClass < combining => composePair(first: first, second: scalar),
        _ => None,
      }
      produce match composite {
        Some(value) => compose(rest: tail, starter: Some(value), marks: marks, lastClass: lastClass, out: out),
        None => if (combining == 0) {
          produce compose(rest: tail, starter: Some(scalar), marks: [], lastClass: 0, out: flushStarter(starter: starter, marks: marks, out: out))
        } else {
          produce compose(rest: tail, starter: starter, marks: list.prepend(item: scalar, onto: marks), lastClass: combining, out: out)
        },
      }
    },
  }
}

function flushStarter(starter: Option<Int>, marks: List<Int>, out: List<Int>): List<Int> {
  let withStarter = match starter {
    Some(value) => list.prepend(item: value, onto: out),
    None => out,
  }
  return list.fold(
    over: list.reverse(of: marks),
    from: withStarter,
    with: (reversed: List<Int>, mark: Int) => list.prepend(item: mark, onto: reversed),
  )
}

function composePair(first: Int, second: Int): Option<Int> {
  let lead = minus(left: first, right: leadBase)
  let vowel = minus(left: second, right: vowelBase)
  if (lead >= 0 && lead < 19 && vowel >= 0 && vowel < vowelCount) {
    return Some(plus(left: hangulBase, right: times(left: plus(left: times(left: lead, right: vowelCount), right: vowel), right: trailCount)))
  }
  let syllable = minus(left: first, right: hangulBase)
  let trail = minus(left: second, right: trailBase)
  if (syllable >= 0 && syllable < hangulCount && remainder(of: syllable, by: trailCount) == 0 && trail > 0 && trail < trailCount) {
    return Some(plus(left: first, right: trail))
  }
  if (second < 768) {
    // No primary composite has a second scalar below U+0300.
    return None
  }
  return tables.composition(first: first, second: second)
}

function combiningClass(of: Int): Int {
  // U+0300 is the first scalar with a non-zero combining class.
  return if (of < 768) { produce 0 } else { produce tables.combiningRank(of: of) }
}

function plus(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("normalization arithmetic invariant"),
  }
}

function minus(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("normalization arithmetic invariant"),
  }
}

function times(left: Int, right: Int): Int {
  return match left * right {
    Ok(value) => value,
    Err(_) => panic("normalization arithmetic invariant"),
  }
}

function quotient(of: Int, by: Int): Int {
  return match of / by {
    Ok(value) => value,
    Err(_) => panic("normalization arithmetic invariant"),
  }
}

function remainder(of: Int, by: Int): Int {
  return match of % by {
    Ok(value) => value,
    Err(_) => panic("normalization arithmetic invariant"),
  }
}
