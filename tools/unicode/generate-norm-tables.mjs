// Regenerate with: node tools/unicode/generate-norm-tables.mjs
// Optional --output-dir <dir> writes both tables elsewhere for byte-for-byte verification.
//
// Emits lib/std/uno/unicode_norm_tables.uno (UAX #15 NFD/NFC data) and
// lib/std/uno/unicode_upper_tables.uno (ECMAScript toUpperCase data).
// Canonical combining classes and single-level canonical decompositions come
// from the pinned UnicodeData.txt; composition exclusions and uppercase
// mappings come from this Node's Unicode 17.0 String.prototype.normalize and
// toUpperCase. Every table is cross-checked against Node over all scalars.
//
// Tables are packed into ASCII string literals (4 base64 digits = 24 bits per
// field, fixed-width records sorted for binary search) so `uno check` parses
// one literal per table instead of thousands of branches.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

assert.equal(process.versions.unicode, '17.0', 'the normalization oracle must use Unicode 17.0');
const unicodeDataHash = '2e1efc1dcb59c575eedf5ccae60f95229f706ee6d031835247d843c11d96470c';
assert.ok(process.argv.length === 2 || (process.argv.length === 4 && process.argv[2] === '--output-dir'),
  'usage: node tools/unicode/generate-norm-tables.mjs [--output-dir <dir>]');
const outputDir = process.argv[3] ?? fileURLToPath(new URL('../../lib/std/uno/', import.meta.url));

const response = await fetch('https://www.unicode.org/Public/17.0.0/ucd/UnicodeData.txt');
assert.ok(response.ok, `UnicodeData.txt: HTTP ${response.status}`);
const data = Buffer.from(await response.arrayBuffer());
assert.equal(createHash('sha256').update(data).digest('hex'), unicodeDataHash, 'UnicodeData.txt: SHA-256 mismatch');
console.log(`UnicodeData.txt SHA-256 ${unicodeDataHash}`);

const hangulBase = 0xac00;
const hangulEnd = 0xd7a3;
const isHangulSyllable = (cp) => cp >= hangulBase && cp <= hangulEnd;
const scalars = function* () {
  for (let cp = 0; cp <= 0x10ffff; cp++) if (cp < 0xd800 || cp > 0xdfff) yield cp;
};

const ccc = new Map();
const decomposition = new Map();
for (const line of data.toString('utf8').trim().split('\n')) {
  const fields = line.split(';');
  assert.equal(fields.length, 15, 'UnicodeData field count');
  const cp = parseInt(fields[0], 16);
  const combiningClass = Number(fields[3]);
  // Range rows (<CJK Ideograph, First> ...) all have class 0 and no mapping.
  if (combiningClass !== 0) ccc.set(cp, combiningClass);
  if (fields[5] && !fields[5].startsWith('<')) decomposition.set(cp, fields[5].split(' ').map((value) => parseInt(value, 16)));
}
for (const [cp, mapping] of decomposition) {
  assert.ok(mapping.length === 1 || mapping.length === 2, `U+${cp.toString(16)} canonical mapping length`);
  assert.ok(!isHangulSyllable(cp), 'Hangul syllables are algorithmic');
}

// Primary composites: two-element canonical mappings that NFC reproduces.
// Everything else (singletons, non-starter decompositions, script-specific
// and post-composition-version exclusions) is Full_Composition_Exclusion.
const compositions = [];
for (const [cp, mapping] of decomposition) {
  if (mapping.length === 2 && String.fromCodePoint(cp).normalize('NFC') === String.fromCodePoint(cp)) {
    compositions.push([mapping[0], mapping[1], cp]);
  }
}
compositions.sort((a, b) => a[0] - b[0] || a[1] - b[1]);
// unicode_norm.uno skips table lookups below these bounds.
assert.ok([...decomposition.keys()].every((cp) => cp >= 0xc0), 'decomposition below U+00C0');
assert.ok([...ccc.keys()].every((cp) => cp >= 0x300), 'combining class below U+0300');
assert.ok(compositions.every(([, second]) => second >= 0x300), 'composition second scalar below U+0300');

// Reference implementation of the emitted algorithm, checked against Node.
function decompose(cp, out) {
  if (isHangulSyllable(cp)) {
    const index = cp - hangulBase;
    out.push(0x1100 + Math.floor(index / 588), 0x1161 + Math.floor((index % 588) / 28));
    if (index % 28) out.push(0x11a7 + (index % 28));
    return;
  }
  const mapping = decomposition.get(cp);
  if (!mapping) { out.push(cp); return; }
  for (const part of mapping) decompose(part, out);
}
function nfd(text) {
  const out = [];
  for (const ch of text) decompose(ch.codePointAt(0), out);
  for (let at = 1; at < out.length; at++) {
    const cls = ccc.get(out[at]) ?? 0;
    if (!cls) continue;
    let back = at;
    while (back > 0 && (ccc.get(out[back - 1]) ?? 0) > cls) {
      [out[back - 1], out[back]] = [out[back], out[back - 1]];
      back--;
    }
  }
  return out;
}
const compositionMap = new Map(compositions.map(([first, second, cp]) => [first * 0x200000 + second, cp]));
function compose(first, second) {
  if (first >= 0x1100 && first < 0x1113 && second >= 0x1161 && second < 0x1176) return hangulBase + ((first - 0x1100) * 21 + second - 0x1161) * 28;
  if (first >= hangulBase && first <= hangulEnd && (first - hangulBase) % 28 === 0 && second > 0x11a7 && second < 0x11c3) return first + second - 0x11a7;
  return compositionMap.get(first * 0x200000 + second);
}
function nfc(text) {
  const input = nfd(text);
  const out = [];
  let starter = -1;
  // Class of the last uncomposed scalar; 0 means it is the starter itself.
  let lastClass = 0;
  for (const cp of input) {
    const cls = ccc.get(cp) ?? 0;
    const composite = starter >= 0 && (lastClass === 0 || lastClass < cls) ? compose(out[starter], cp) : undefined;
    if (composite !== undefined) {
      out[starter] = composite;
      continue;
    }
    if (cls === 0) starter = out.length;
    lastClass = cls;
    out.push(cp);
  }
  return out;
}
const text = (cps) => String.fromCodePoint(...cps);
let checked = 0;
for (const cp of scalars()) {
  const value = String.fromCodePoint(cp);
  assert.equal(text(nfd(value)), value.normalize('NFD'), `NFD U+${cp.toString(16)}`);
  assert.equal(text(nfc(value)), value.normalize('NFC'), `NFC U+${cp.toString(16)}`);
  checked++;
}
for (const [first, second] of compositions) {
  const value = text([first, second]);
  assert.equal(text(nfc(value)), value.normalize('NFC'), `NFC pair U+${first.toString(16)} U+${second.toString(16)}`);
}
console.log(`Reference NFD/NFC agree with Node for ${checked} scalars and ${compositions.length} composition pairs`);

const cccRanges = [];
for (const [cp, cls] of [...ccc].sort((a, b) => a[0] - b[0])) {
  const previous = cccRanges.at(-1);
  if (previous && previous[1] + 1 === cp && previous[2] === cls) previous[1] = cp;
  else cccRanges.push([cp, cp, cls]);
}
const decompositions = [...decomposition].sort((a, b) => a[0] - b[0]).map(([cp, [first, second = 0]]) => [cp, first, second]);

const upperSimple = [];
const upperExpansions = [];
for (const cp of scalars()) {
  const mapped = [...String.fromCodePoint(cp).toUpperCase()].map((value) => value.codePointAt(0));
  // The POSIX chunk builder reserves three output bytes per input byte.
  assert.ok(Buffer.byteLength(text(mapped)) <= 3 * Buffer.byteLength(String.fromCodePoint(cp)),
    `U+${cp.toString(16)} exceeds the uppercase expansion bound`);
  if (mapped.length > 1) upperExpansions.push([cp, mapped]);
  else if (mapped[0] !== cp) upperSimple.push([cp, mapped[0] - cp]);
}
// Coalesce equal deltas with stride 1 or 2; gaps inside a stride-2 range are
// identity mappings, never another mapped scalar.
const upperRanges = [];
for (let at = 0; at < upperSimple.length;) {
  const [start, delta] = upperSimple[at];
  let last = at;
  const step = upperSimple[at + 1]?.[0] - start;
  if (step === 1 || step === 2) {
    while (upperSimple[last + 1]?.[1] === delta && upperSimple[last + 1][0] - upperSimple[last][0] === step) last++;
  }
  upperRanges.push([start, upperSimple[last][0], delta, last === at ? 1 : step]);
  at = last + 1;
}
const expansionCodes = new Set(upperExpansions.map(([cp]) => cp));
for (const [start, end, delta, step] of upperRanges) {
  for (let cp = start; cp <= end; cp++) {
    const mapped = String.fromCodePoint(cp).toUpperCase();
    const expected = (cp - start) % step === 0 ? String.fromCodePoint(cp + delta) : String.fromCodePoint(cp);
    if (!expansionCodes.has(cp)) assert.equal(mapped, expected, `uppercase range U+${cp.toString(16)}`);
  }
}

const digits = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
function pack(value, width) {
  assert.ok(Number.isInteger(value) && value >= 0 && value < 64 ** width, `packed field ${value} exceeds ${width} digits`);
  let out = '';
  for (let place = width - 1; place >= 0; place--) out += digits[Math.floor(value / 64 ** place) % 64];
  return out;
}
const deltaBias = 0x800000;
function literal(records) {
  const joined = records.join('');
  const lines = [];
  for (let at = 0; at < joined.length; at += 96) lines.push(joined.slice(at, at + 96));
  return lines.map((line) => `  "${line}",`).join('\n');
}
const license = `UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2025 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.`;
function header(summary) {
  return '// Generated by tools/unicode/generate-norm-tables.mjs. DO NOT EDIT.\n'
    + `// ${summary}\n`
    + `// UnicodeData.txt SHA-256 ${unicodeDataHash}; Node ${process.version} (Unicode ${process.versions.unicode}).\n`
    + '// Records are fixed-width runs of 4-digit base64 fields (A-Z a-z 0-9 + /).\n'
    + '//\n' + license.split('\n').map((line) => `//${line ? ' ' + line : ''}`).join('\n') + '\n\n'
    + 'import "uno:bytes" as bytes\nimport { type Bytes } from "uno:bytes"\nimport "uno:list" as list\n\n';
}
// Shared packed-record reader, emitted into each table module so neither
// depends on the other (uno:string imports only the uppercase table).
const reader = `function packed(lines: List<String>): Bytes {
  return bytes.concatAll(chunks: list.map(over: lines, transform: (line) => bytes.fromUtf8(of: line)))
}

function field(table: Bytes, record: Int, size: Int, index: Int): Int {
  let at = plus(left: times(left: record, right: size), right: times(left: index, right: 4))
  return plus(
    left: times(left: plus(left: times(left: plus(left: times(left: digit(table: table, at: at), right: 64), right: digit(table: table, at: plus(left: at, right: 1))), right: 64), right: digit(table: table, at: plus(left: at, right: 2))), right: 64),
    right: digit(table: table, at: plus(left: at, right: 3)),
  )
}

function digit(table: Bytes, at: Int): Int {
  let value = match bytes.readU8(of: table, at: at) {
    Ok(found) => found,
    Err(_) => panic("Unicode table index invariant"),
  }
  return if (value >= 97) {
    produce minus(left: value, right: 71)
  } else if (value >= 65) {
    produce minus(left: value, right: 65)
  } else if (value >= 48) {
    produce plus(left: value, right: 4)
  } else if (value == 43) {
    produce 62
  } else {
    produce 63
  }
}

/// Index of the last record whose first field is <= \`key\`, or -1.
function floorRecord(table: Bytes, size: Int, key: Int, low: Int, high: Int): Int {
  if (low > high) {
    return high
  }
  let middle = half(of: plus(left: low, right: high))
  return if (field(table: table, record: middle, size: size, index: 0) <= key) {
    produce floorRecord(table: table, size: size, key: key, low: plus(left: middle, right: 1), high: high)
  } else {
    produce floorRecord(table: table, size: size, key: key, low: low, high: minus(left: middle, right: 1))
  }
}

function records(table: Bytes, size: Int): Int {
  return match bytes.length(of: table) / size {
    Ok(value) => value,
    Err(_) => panic("Unicode table size invariant"),
  }
}

function half(of: Int): Int {
  return match of / 2 {
    Ok(value) => value,
    Err(_) => panic("Unicode table arithmetic invariant"),
  }
}

function plus(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("Unicode table arithmetic invariant"),
  }
}

function minus(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("Unicode table arithmetic invariant"),
  }
}

function times(left: Int, right: Int): Int {
  return match left * right {
    Ok(value) => value,
    Err(_) => panic("Unicode table arithmetic invariant"),
  }
}
`;

let norm = header('Unicode 17.0.0 canonical normalization data (UAX #15); Hangul syllables are algorithmic.');
norm += `// [start, end, combining class] for every non-zero Canonical_Combining_Class run.
let combiningClasses: Bytes = packed(lines: [
${literal(cccRanges.map(([start, end, cls]) => pack(start, 4) + pack(end, 4) + pack(cls, 4)))}
])

// [scalar, first, second or 0]: single-level canonical decomposition mappings.
let decompositions: Bytes = packed(lines: [
${literal(decompositions.map(([cp, first, second]) => pack(cp, 4) + pack(first, 4) + pack(second, 4)))}
])

// [first, second, composite] for primary composites, sorted by first then second.
let compositions: Bytes = packed(lines: [
${literal(compositions.map(([first, second, cp]) => pack(first, 4) + pack(second, 4) + pack(cp, 4)))}
])

/// Canonical_Combining_Class of a scalar (0 for starters).
export function combiningClass(of: Int): Int {
  let found = floorRecord(table: combiningClasses, size: 12, key: of, low: 0, high: minus(left: records(table: combiningClasses, size: 12), right: 1))
  return if (found >= 0 && of <= field(table: combiningClasses, record: found, size: 12, index: 1)) {
    produce field(table: combiningClasses, record: found, size: 12, index: 2)
  } else {
    produce 0
  }
}

/// Single-level canonical decomposition as [first] or [first, second].
/// Hangul syllables are not listed; callers decompose them algorithmically.
export function decomposition(of: Int): List<Int> {
  let found = floorRecord(table: decompositions, size: 12, key: of, low: 0, high: minus(left: records(table: decompositions, size: 12), right: 1))
  if (found < 0 || field(table: decompositions, record: found, size: 12, index: 0) != of) {
    return []
  }
  let second = field(table: decompositions, record: found, size: 12, index: 2)
  let first = field(table: decompositions, record: found, size: 12, index: 1)
  return if (second == 0) { produce [first] } else { produce [first, second] }
}

/// Primary composite of a starter and a following scalar (Hangul excluded).
export function composition(first: Int, second: Int): Option<Int> {
  return compositionSearch(first: first, second: second, low: 0, high: minus(left: records(table: compositions, size: 12), right: 1))
}

function compositionSearch(first: Int, second: Int, low: Int, high: Int): Option<Int> {
  if (low > high) {
    return None
  }
  let middle = half(of: plus(left: low, right: high))
  let left = field(table: compositions, record: middle, size: 12, index: 0)
  let right = field(table: compositions, record: middle, size: 12, index: 1)
  return if (left == first && right == second) {
    produce Some(field(table: compositions, record: middle, size: 12, index: 2))
  } else if (left < first || (left == first && right < second)) {
    produce compositionSearch(first: first, second: second, low: plus(left: middle, right: 1), high: high)
  } else {
    produce compositionSearch(first: first, second: second, low: low, high: minus(left: middle, right: 1))
  }
}

` + reader;

let upper = header('Unicode 17.0.0 full uppercase mapping (ECMAScript String.prototype.toUpperCase, no locale).');
upper += `// [start, end, delta + ${deltaBias}, stride]: equal-delta runs of single-scalar mappings.
// Inside a stride-2 run the odd offsets map to themselves.
let uppercaseRanges: Bytes = packed(lines: [
${literal(upperRanges.map(([start, end, delta, step]) => pack(start, 4) + pack(end, 4) + pack(delta + deltaBias, 4) + pack(step, 4)))}
])

/// Single-scalar uppercase mapping (identity when unmapped). Scalars with a
/// multi-scalar \`uppercaseExpansion\` must use that expansion instead.
export function uppercaseScalar(of: Int): Int {
  let found = floorRecord(table: uppercaseRanges, size: 16, key: of, low: 0, high: minus(left: records(table: uppercaseRanges, size: 16), right: 1))
  if (found < 0 || of > field(table: uppercaseRanges, record: found, size: 16, index: 1)) {
    return of
  }
  let offset = minus(left: of, right: field(table: uppercaseRanges, record: found, size: 16, index: 0))
  let stride = field(table: uppercaseRanges, record: found, size: 16, index: 3)
  let parity = match offset % stride {
    Ok(value) => value,
    Err(_) => panic("Unicode table stride invariant"),
  }
  if (parity != 0) {
    return of
  }
  return minus(left: plus(left: of, right: field(table: uppercaseRanges, record: found, size: 16, index: 2)), right: ${deltaBias})
}

export function uppercaseExpansion(of: Int): Option<String> {
  return match of {
${upperExpansions.map(([cp, mapped]) => `    ${cp} => Some("${mapped.map((value) => `\\u{${value.toString(16)}}`).join('')}"),\n`).join('')}    _ => None,
  }
}

` + reader;

await writeFile(join(outputDir, 'unicode_norm_tables.uno'), norm);
await writeFile(join(outputDir, 'unicode_upper_tables.uno'), upper);
console.log(`Generated ${cccRanges.length} combining-class runs, ${decompositions.length} decompositions, ${compositions.length} compositions: ${join(outputDir, 'unicode_norm_tables.uno')}`);
console.log(`Generated ${upperRanges.length} uppercase runs and ${upperExpansions.length} expansions: ${join(outputDir, 'unicode_upper_tables.uno')}`);
