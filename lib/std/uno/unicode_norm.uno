// uno:unicode_norm — Unicode 17.0 canonical normalization (UAX #15).
//
// `nfd` applies full canonical decomposition (Hangul syllables
// algorithmically) and the Canonical Ordering Algorithm; `nfc` then applies
// canonical composition, which honours Full_Composition_Exclusion (only
// primary composites are in the composition table) and blocking. Pure ASCII
// text is returned unchanged without consulting any table. Results equal
// ECMAScript `String.prototype.normalize("NFD" | "NFC")` under Unicode 17.0.

import { type Ordering, Less, Equal, Greater } from "uno:core"
import "uno:list" as list
import "uno:string" as string
import "file:./unicode_norm_tables.uno" as tables

/// `isNfd` / `isNfc` answer.
export type NormalForm = | Normalized | NotNormalized

type Mark = Mark(scalar: Int, combiningClass: Int)

let hangulBase = 44032
let hangulCount = 11172
let leadBase = 4352
let vowelBase = 4449
let trailBase = 4519
let vowelCount = 21
let trailCount = 28

export function nfd(of: String): String {
  // Pure ASCII is already in every normalization form.
  if (string.length(of: of) == string.utf8ByteLength(of: of)) {
    return of
  }
  return string.fromCodePoints(of: list.reverse(of: canonicalOrder(of: of)))
}

export function nfc(of: String): String {
  // Pure ASCII is already in every normalization form.
  if (string.length(of: of) == string.utf8ByteLength(of: of)) {
    return of
  }
  return string.fromCodePoints(of: compose(
    rest: list.reverse(of: canonicalOrder(of: of)),
    starter: None,
    marks: [],
    lastClass: 0,
    out: [],
  ))
}

export function isNfd(of: String): NormalForm {
  return if (nfd(of: of) == of) { produce Normalized } else { produce NotNormalized }
}

export function isNfc(of: String): NormalForm {
  return if (nfc(of: of) == of) { produce Normalized } else { produce NotNormalized }
}

// Fully decomposed, canonically ordered scalars, reversed.
function canonicalOrder(of: String): List<Int> {
  let decomposed = list.reverse(of: list.fold(
    over: string.codePoints(of: of),
    from: [],
    with: (reversed: List<Int>, scalar: Int) => decompose(scalar: scalar, onto: reversed),
  ))
  return reorder(rest: decomposed, run: [], out: [])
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
// `out` (reversed) everything before the starter. Returns forward order.
function compose(
  rest: List<Int>,
  starter: Option<Int>,
  marks: List<Int>,
  lastClass: Int,
  out: List<Int>,
): List<Int> {
  return match rest {
    [] => list.reverse(of: flushStarter(starter: starter, marks: marks, out: out)),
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
  return if (of < 768) { produce 0 } else { produce tables.combiningClass(of: of) }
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
