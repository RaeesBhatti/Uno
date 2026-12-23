// Regenerate with: node tools/unicode/generate-norm-tables.mjs
// Optional --output-dir <dir> writes both tables elsewhere for byte-for-byte verification.
//
// Emits lib/std/uno/internal/unicode_norm_tables.uno (UAX #15 NFD/NFC data) and
// lib/std/uno/internal/unicode_upper_tables.uno (ECMAScript toUpperCase data).
// Canonical combining classes and single-level canonical decompositions come
// from the pinned UnicodeData.txt; composition exclusions and uppercase
// mappings come from this Node's Unicode 17.0 String.prototype.normalize and
// toUpperCase. Every table is cross-checked against Node over all scalars.
//
// Tables are fixed-width base-93 digit strings (printable ASCII except '"'
// and '\\'), one string literal per table, so `uno check` parses a handful
// of literals instead of thousands of branches and lookups read digits at
// fixed offsets. Per-scalar data uses two-stage tables (block numbers, then
// distinct blocks): normalization properties (combining-class ranks 1..55
// for non-starters, starter codes 0 and 89..92), detail-record indexes for
// decompositions and composition groups, and uppercase delta classes.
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
// text/unicode.uno skips table lookups below these bounds.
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

const decompositions = [...decomposition].sort((a, b) => a[0] - b[0]).map(([cp, [first, second = 0]]) => [cp, first, second]);

// Normalization property per scalar. A non-starter stores the rank of its
// Canonical_Combining_Class (1..55); a starter stores one of five codes.
// "Boundary" means the scalar's full decomposition starts with a starter that
// is never the second scalar of a composition, so nothing before it can
// combine with it or reorder across it.
const propertyInert = 0; // no decomposition, boundary: unchanged by NFD and NFC
const propertyBoundaryChanged = 89; // boundary, but NFC changes the scalar
const propertyCombinesBack = 90; // no decomposition, may compose with what precedes
const propertyStableComposite = 91; // decomposes, boundary, NFC keeps it
const propertyOther = 92;
// Normalization only compares combining classes with each other and with 0,
// so the tables store each class's rank among the classes in use.
const classRank = new Map([...new Set(ccc.values())].sort((a, b) => a - b).map((cls, at) => [cls, at + 1]));
const seconds = new Set(compositions.map(([, second]) => second));
for (let cp = 0x1161; cp <= 0x1175; cp++) seconds.add(cp);
for (let cp = 0x11a8; cp <= 0x11c2; cp++) seconds.add(cp);
function property(cp) {
  const cls = ccc.get(cp) ?? 0;
  if (cls) {
    assert.ok(classRank.get(cls) < propertyBoundaryChanged, 'combining class rank collides with a starter code');
    return classRank.get(cls);
  }
  const full = [];
  decompose(cp, full);
  const boundary = (ccc.get(full[0]) ?? 0) === 0 && !seconds.has(full[0]);
  if (!decomposition.has(cp) && !isHangulSyllable(cp)) return boundary ? propertyInert : propertyCombinesBack;
  const value = String.fromCodePoint(cp);
  if (boundary) return value.normalize('NFC') === value ? propertyStableComposite : propertyBoundaryChanged;
  return propertyOther;
}
// text/unicode.uno copies NFD-inert scalars without looking up decompositions.
for (const cp of decomposition.keys()) {
  assert.ok(property(cp) !== propertyInert && property(cp) !== propertyCombinesBack, `U+${cp.toString(16)} decomposition property`);
}

// Tables are strings of base-93 digits: the printable ASCII characters except
// '"' and '\\', so the literals need no escapes and every lookup reads fixed
// offsets straight from the UTF-8 bytes without any decoding pass.
const alphabet = [...Array(95).keys()].map((at) => String.fromCharCode(32 + at)).filter((ch) => ch !== '"' && ch !== '\\').join('');
assert.equal(alphabet.length, 93);
function digits(value, width) {
  assert.ok(Number.isInteger(value) && value >= 0 && value < 93 ** width, `value ${value} exceeds ${width} base-93 digits`);
  let out = '';
  for (let place = width - 1; place >= 0; place--) out += alphabet[Math.floor(value / 93 ** place) % 93];
  return out;
}
const readDigits = (table, at, width) => {
  let value = 0;
  for (let k = 0; k < width; k++) value = value * 93 + alphabet.indexOf(table[at + k]);
  return value;
};

// Two-stage table: stage 1 holds one block number (\`indexWidth\` digits) per
// \`blockSize\` scalars below \`limit\`; stage 2 holds the distinct blocks of
// \`valueWidth\`-digit values. Scalars at or above \`limit\` have value 0.
const blockSize = 64;
function twoStage(valueOf, name, indexWidth, valueWidth) {
  let last = 0;
  for (const cp of scalars()) if (valueOf(cp) !== 0) last = cp;
  const limit = (Math.floor(last / blockSize) + 1) * blockSize;
  const blockCount = limit / blockSize;
  const stage1 = [];
  const blocks = new Map();
  const stage2 = [];
  for (let block = 0; block < blockCount; block++) {
    const values = [];
    for (let cp = block * blockSize; cp < (block + 1) * blockSize; cp++) values.push(cp >= 0xd800 && cp <= 0xdfff ? 0 : valueOf(cp));
    const key = values.join(',');
    if (!blocks.has(key)) {
      blocks.set(key, blocks.size);
      stage2.push(...values);
    }
    stage1.push(blocks.get(key));
  }
  const text = stage1.map((block) => digits(block, indexWidth)).join('') + stage2.map((value) => digits(value, valueWidth)).join('');
  return { limit, blockCount, text, distinct: blocks.size, indexWidth, valueWidth, stage2Offset: blockCount * indexWidth };
}
function twoStageRead(table, cp) {
  if (cp >= table.limit) return 0;
  const block = readDigits(table.text, Math.floor(cp / blockSize) * table.indexWidth, table.indexWidth);
  return readDigits(table.text, table.stage2Offset + (block * blockSize + (cp % blockSize)) * table.valueWidth, table.valueWidth);
}
const read3 = (table, at) => readDigits(table, at, 3);

const properties = twoStage(property, 'properties', 2, 1);
// Per-scalar record of everything else NFD/NFC needs: [decomposition first,
// decomposition second or 0, offset of the scalar's first entry in
// \`compositionDigits\`, number of entries] for every scalar that decomposes or
// starts a primary composite. Entries are [second, composite], sorted by
// first then second.
const compositionStart = new Map();
const compositionCount = new Map();
compositions.forEach(([first], at) => {
  if (!compositionStart.has(first)) compositionStart.set(first, at);
  compositionCount.set(first, (compositionCount.get(first) ?? 0) + 1);
});
const detailScalars = [...new Set([...decomposition.keys(), ...compositionStart.keys()])].sort((a, b) => a - b);
const detailIndex = new Map(detailScalars.map((cp, at) => [cp, at + 1]));
const detailDigits = detailScalars.map((cp) => {
  const [first = 0, second = 0] = decomposition.get(cp) ?? [];
  return digits(first, 3) + digits(second, 3) + digits(compositionStart.get(cp) ?? 0, 2) + digits(compositionCount.get(cp) ?? 0, 1);
}).join('');
const details = twoStage((cp) => detailIndex.get(cp) ?? 0, 'details', 1, 2);
const compositionDigits = compositions.map(([, second, cp]) => digits(second, 3) + digits(cp, 3)).join('');

// Mirror of the emitted lookups, checked over every scalar.
function detailOf(cp) {
  const index = twoStageRead(details, cp);
  return index === 0 ? undefined : (index - 1) * 9;
}
function lookupDecomposition(cp) {
  const at = detailOf(cp);
  if (at === undefined) return [];
  const first = read3(detailDigits, at);
  const second = read3(detailDigits, at + 3);
  return first === 0 ? [] : second === 0 ? [first] : [first, second];
}
function lookupComposition(first, second) {
  const at = detailOf(first);
  if (at === undefined) return undefined;
  const start = readDigits(detailDigits, at + 6, 2);
  const count = readDigits(detailDigits, at + 8, 1);
  for (let entry = start; entry < start + count; entry++) {
    if (read3(compositionDigits, entry * 6) === second) return read3(compositionDigits, entry * 6 + 3);
  }
  return undefined;
}
for (const cp of scalars()) {
  const value = twoStageRead(properties, cp);
  assert.equal(value, property(cp), `property U+${cp.toString(16)}`);
  assert.equal(value < propertyBoundaryChanged ? value : 0, classRank.get(ccc.get(cp)) ?? 0, `combining class rank U+${cp.toString(16)}`);
  assert.deepEqual(lookupDecomposition(cp), isHangulSyllable(cp) ? [] : decomposition.get(cp) ?? [], `decomposition U+${cp.toString(16)}`);
}
for (const [first, second, cp] of compositions) assert.equal(lookupComposition(first, second), cp, 'composition lookup');
for (const [first, second] of compositions) assert.equal(lookupComposition(second, first), compositionMap.get(second * 0x200000 + first), 'composition miss');

// Mirror of text/unicode.uno's span splitting: text is cut before every
// boundary scalar (NFC), or around every NFD-inert scalar and before the
// first changed scalar after one (NFD); spans that contain only unchanged
// scalars are copied, and the rest are normalized independently. Checked
// against Node over random strings of tricky scalars.
function spans(cps, decomposed) {
  const out = [];
  let spanStart = 0;
  let dirty = false;
  const flush = (end) => {
    const span = cps.slice(spanStart, end);
    out.push(...(dirty ? (decomposed ? nfd(text(span)) : nfc(text(span))) : span));
  };
  cps.forEach((cp, at) => {
    const value = twoStageRead(properties, cp);
    const inert = decomposed ? value === propertyInert || value === propertyCombinesBack : value === propertyInert || value === propertyStableComposite;
    const boundary = decomposed ? inert || !dirty : inert || value === propertyBoundaryChanged;
    if (boundary) {
      flush(at);
      spanStart = at;
      dirty = !inert;
    } else {
      dirty = true;
    }
  });
  flush(cps.length);
  return out;
}
const pool = [0x41, 0x61, 0x65, 0x20, 0xfeff, 0xe9, 0x1e0b, 0x212b, 0x344, 0x340, 0xf73, 0xf900, 0x2f800, 0x958, 0xb47, 0xb3e, 0xcd5,
  0x1100, 0x1161, 0x11a8, 0xac00, 0xac01, 0x3b1, 0x1f04, 0x1d15e, 0x1d165, 0x1d16e];
for (const cp of scalars()) {
  const value = property(cp);
  if (value !== propertyInert && (value >= propertyBoundaryChanged || cp % 7 === 0)) pool.push(cp);
}
for (const [first, second] of compositions) pool.push(first, second);
let seed = 0x2545f491;
const random = (bound) => {
  seed ^= seed << 13; seed >>>= 0; seed ^= seed >>> 17; seed ^= seed << 5; seed >>>= 0;
  return seed % bound;
};
const spanChecks = 200000;
for (let round = 0; round < spanChecks; round++) {
  const cps = Array.from({ length: 1 + random(8) }, () => pool[random(pool.length)]);
  const value = text(cps);
  assert.equal(text(spans(cps, true)), value.normalize('NFD'), `NFD spans ${cps.map((cp) => cp.toString(16))}`);
  assert.equal(text(spans(cps, false)), value.normalize('NFC'), `NFC spans ${cps.map((cp) => cp.toString(16))}`);
}
console.log(`Packed lookups agree for every scalar; span splitting agrees with Node on ${spanChecks} random strings`);

// Uppercase class per scalar: 0 unmapped, 255 multi-scalar expansion, else
// an index into the delta table.
const upperExpansions = [];
const upperDeltas = [];
const upperDeltaIndex = new Map();
const upperClass = new Map();
const upperExpansionClass = 255;
for (const cp of scalars()) {
  const mapped = [...String.fromCodePoint(cp).toUpperCase()].map((value) => value.codePointAt(0));
  // The POSIX chunk builder reserves three output bytes per input byte.
  assert.ok(Buffer.byteLength(text(mapped)) <= 3 * Buffer.byteLength(String.fromCodePoint(cp)),
    `U+${cp.toString(16)} exceeds the uppercase expansion bound`);
  if (mapped.length > 1) {
    upperExpansions.push([cp, mapped]);
    upperClass.set(cp, upperExpansionClass);
  } else if (mapped[0] !== cp) {
    const delta = mapped[0] - cp;
    if (!upperDeltaIndex.has(delta)) {
      upperDeltas.push(delta);
      upperDeltaIndex.set(delta, upperDeltas.length);
    }
    upperClass.set(cp, upperDeltaIndex.get(delta));
  }
}
assert.ok(upperDeltas.length < upperExpansionClass, 'too many distinct uppercase deltas');
const deltaBias = 400000;
const uppercase = twoStage((cp) => upperClass.get(cp) ?? 0, 'uppercase classes', 1, 2);
const upperDeltaDigits = upperDeltas.map((delta) => digits(delta + deltaBias, 3)).join('');
for (const cp of scalars()) {
  const cls = twoStageRead(uppercase, cp);
  const mapped = String.fromCodePoint(cp).toUpperCase();
  if (cls === upperExpansionClass) assert.ok([...mapped].length > 1, `uppercase expansion U+${cp.toString(16)}`);
  else assert.equal(String.fromCodePoint(cls === 0 ? cp : cp + read3(upperDeltaDigits, (cls - 1) * 3) - deltaBias), mapped, `uppercase U+${cp.toString(16)}`);
}

// One literal per table: \`bytes.fromUtf8\` of a literal shares its immortal
// static storage, so lookups never touch a reference count.
const literal = (table) => `bytes.fromUtf8(of: "${table}")`;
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
    + '// Tables are fixed-width base-93 digit strings (printable ASCII except \'"\' and\n'
    + '// \'\\\\\'); lookups read digits straight from their UTF-8 bytes.\n'
    + '//\n' + license.split('\n').map((line) => `//${line ? ' ' + line : ''}`).join('\n') + '\n\n'
    + 'import "uno:bytes" as bytes\nimport { type Bytes } from "uno:bytes"\n\n';
}
function twoStageReader(name, table, tableName) {
  const index = table.indexWidth === 1
    ? `digit(of: readByte(table: ${tableName}, at: quotient(of: of, by: ${blockSize})))`
    : `plus(left: times(left: digit(of: readByte(table: ${tableName}, at: times(left: quotient(of: of, by: ${blockSize}), right: 2))), right: 93), right: digit(of: readByte(table: ${tableName}, at: plus(left: times(left: quotient(of: of, by: ${blockSize}), right: 2), right: 1))))`;
  const entry = `plus(left: times(left: block, right: ${blockSize}), right: remainder(of: of, by: ${blockSize}))`;
  const valueAt = `plus(left: ${table.stage2Offset}, right: ${table.valueWidth === 1 ? entry : `times(left: ${entry}, right: ${table.valueWidth})`})`;
  const value = table.valueWidth === 1
    ? `digit(of: readByte(table: ${tableName}, at: ${valueAt}))`
    : `plus(left: times(left: digit(of: readByte(table: ${tableName}, at: at)), right: 93), right: digit(of: readByte(table: ${tableName}, at: plus(left: at, right: 1))))`;
  return `function ${name}(of: Int): Int {
  if (of < 0 || of >= ${table.limit}) {
    return 0
  }
  let block = ${index}
${table.valueWidth === 1 ? '' : `  let at = ${valueAt}\n`}  return ${value}
}
`;
}
// Shared reader, emitted into each table module so neither depends on the
// other (uno:string imports only the uppercase table).
const reader = `function readByte(table: Bytes, at: Int): Int {
  return match bytes.readU8(of: table, at: at) {
    Ok(value) => value,
    Err(_) => panic("Unicode table index invariant"),
  }
}

// Value of a base-93 digit character.
function digit(of: Int): Int {
  return if (of > 92) {
    produce minus(left: of, right: 34)
  } else if (of > 34) {
    produce minus(left: of, right: 33)
  } else {
    produce minus(left: of, right: 32)
  }
}

// Three-digit field at character \`at\`.
function field(table: Bytes, at: Int): Int {
  let high = match bytes.readU8(of: table, at: at) {
    Ok(value) => digit(of: value),
    Err(_) => panic("Unicode table index invariant"),
  }
  let middle = match bytes.readU8(of: table, at: plus(left: at, right: 1)) {
    Ok(value) => digit(of: value),
    Err(_) => panic("Unicode table index invariant"),
  }
  let low = match bytes.readU8(of: table, at: plus(left: at, right: 2)) {
    Ok(value) => digit(of: value),
    Err(_) => panic("Unicode table index invariant"),
  }
  return plus(left: times(left: plus(left: times(left: high, right: 93), right: middle), right: 93), right: low)
}

function quotient(of: Int, by: Int): Int {
  return match of / by {
    Ok(value) => value,
    Err(_) => panic("Unicode table arithmetic invariant"),
  }
}

function remainder(of: Int, by: Int): Int {
  return match of % by {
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
norm += `// Normalization property of every scalar: ${properties.blockCount} two-digit block numbers (one
// per ${blockSize} scalars below ${properties.limit}; larger scalars have property 0), then
// ${properties.distinct} distinct blocks of ${blockSize} one-digit properties. A non-starter stores the
// rank of its Canonical_Combining_Class among the classes in use
// (1..${classRank.size}), which orders marks exactly as the classes do. A starter is
// "boundary" when its full decomposition begins with a starter that is never
// the second scalar of a composition, so nothing before it can compose with
// it or reorder across it. Starters store
//   ${propertyInert}: boundary, no decomposition
//   ${propertyBoundaryChanged}: boundary, NFC changes it
//   ${propertyCombinesBack}: no decomposition, not boundary
//   ${propertyStableComposite}: boundary, decomposes, NFC keeps it
//   ${propertyOther}: any other starter
let properties: Bytes = ${literal(properties.text)}

// Detail record index + 1 (0 when there is none) of every scalar that
// decomposes or starts a primary composite: ${details.blockCount} one-digit block numbers (one
// per ${blockSize} scalars below ${details.limit}), then ${details.distinct} distinct blocks of ${blockSize} two-digit
// indexes.
let detailIndexes: Bytes = ${literal(details.text)}

// Detail records: [decomposition first (3 digits), decomposition second or 0
// (3), index of the first \`compositions\` entry (2), entry count (1)]. A first
// of 0 means the scalar does not decompose.
let detailRecords: Bytes = ${literal(detailDigits)}

// [second, composite] primary composite entries (3 digits each), grouped by
// first scalar and sorted by second within a group.
let compositions: Bytes = ${literal(compositionDigits)}

/// Packed normalization property of a scalar, as described at \`properties\`.
export ${twoStageReader('property', properties, 'properties')}
/// Rank of a scalar's Canonical_Combining_Class among the classes in use (0
/// for starters): ranks compare exactly as the classes do.
export function combiningRank(of: Int): Int {
  let value = property(of: of)
  return if (value < ${propertyBoundaryChanged}) { produce value } else { produce 0 }
}

/// Single-level canonical decomposition as [first] or [first, second].
/// Hangul syllables are not listed; callers decompose them algorithmically.
export function decomposition(of: Int): List<Int> {
  let index = detailIndex(of: of)
  if (index == 0) {
    return []
  }
  let at = times(left: minus(left: index, right: 1), right: 9)
  let first = field(table: detailRecords, at: at)
  if (first == 0) {
    return []
  }
  let second = field(table: detailRecords, at: plus(left: at, right: 3))
  return if (second == 0) { produce [first] } else { produce [first, second] }
}

/// Primary composite of a starter and a following scalar (Hangul excluded).
export function composition(first: Int, second: Int): Option<Int> {
  let index = detailIndex(of: first)
  if (index == 0) {
    return None
  }
  let at = times(left: minus(left: index, right: 1), right: 9)
  let start = plus(left: times(left: digit(of: readByte(table: detailRecords, at: plus(left: at, right: 6))), right: 93), right: digit(of: readByte(table: detailRecords, at: plus(left: at, right: 7))))
  let count = digit(of: readByte(table: detailRecords, at: plus(left: at, right: 8)))
  return compositionScan(second: second, entry: start, end: plus(left: start, right: count))
}

function compositionScan(second: Int, entry: Int, end: Int): Option<Int> {
  if (entry >= end) {
    return None
  }
  let at = times(left: entry, right: 6)
  return if (field(table: compositions, at: at) == second) {
    produce Some(field(table: compositions, at: plus(left: at, right: 3)))
  } else {
    produce compositionScan(second: second, entry: plus(left: entry, right: 1), end: end)
  }
}

${twoStageReader('detailIndex', details, 'detailIndexes')}
` + reader;

let upper = header('Unicode 17.0.0 full uppercase mapping (ECMAScript String.prototype.toUpperCase, no locale).');
upper += `// Uppercase class of every scalar: ${uppercase.blockCount} one-digit block numbers (one per
// ${blockSize} scalars below ${uppercase.limit}; larger scalars have class 0), then
// ${uppercase.distinct} distinct blocks of ${blockSize} two-digit classes. Class 0 is unmapped, ${upperExpansionClass} marks a
// multi-scalar \`uppercaseExpansion\`, and k maps to the scalar plus delta k.
let uppercaseClasses: Bytes = ${literal(uppercase.text)}

// Delta k + ${deltaBias} as a three-digit field at character 3 * (k - 1).
let uppercaseDeltas: Bytes = ${literal(upperDeltaDigits)}

/// Single-scalar uppercase mapping (identity when unmapped). Scalars with a
/// multi-scalar \`uppercaseExpansion\` must use that expansion instead.
export function uppercaseScalar(of: Int): Int {
  let value = uppercaseClass(of: of)
  if (value == 0 || value == ${upperExpansionClass}) {
    return of
  }
  return minus(left: plus(left: of, right: field(table: uppercaseDeltas, at: times(left: minus(left: value, right: 1), right: 3))), right: ${deltaBias})
}

export function uppercaseExpansion(of: Int): Option<String> {
  if (uppercaseClass(of: of) != ${upperExpansionClass}) {
    return None
  }
  return match of {
${upperExpansions.map(([cp, mapped]) => `    ${cp} => Some("${mapped.map((value) => `\\u{${value.toString(16)}}`).join('')}"),\n`).join('')}    _ => None,
  }
}

${twoStageReader('uppercaseClass', uppercase, 'uppercaseClasses')}
` + reader;

await writeFile(join(outputDir, 'unicode_norm_tables.uno'), norm);
await writeFile(join(outputDir, 'unicode_upper_tables.uno'), upper);
console.log(`Generated ${properties.distinct} property blocks, ${decompositions.length} decompositions, ${compositions.length} compositions: ${join(outputDir, 'unicode_norm_tables.uno')}`);
console.log(`Generated ${uppercase.distinct} uppercase blocks, ${upperDeltas.length} deltas and ${upperExpansions.length} expansions: ${join(outputDir, 'unicode_upper_tables.uno')}`);
