// Regenerate with: node tools/unicode/generate-case-tables.mjs
// Optional --output <path> permits byte-for-byte verification outside the checkout.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { writeFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';

const hashes = {
  'UnicodeData.txt': '2e1efc1dcb59c575eedf5ccae60f95229f706ee6d031835247d843c11d96470c',
  'SpecialCasing.txt': 'efc25faf19de21b92c1194c111c932e03d2a5eaf18194e33f1156e96de4c9588',
  'DerivedCoreProperties.txt': '24c7fed1195c482faaefd5c1e7eb821c5ee1fb6de07ecdbaa64b56a99da22c08',
};
assert.ok(process.argv.length === 2 || (process.argv.length === 4 && process.argv[2] === '--output'),
  'usage: node tools/unicode/generate-case-tables.mjs [--output <path>]');
const output = process.argv[3] ?? fileURLToPath(new URL('../../lib/std/uno/internal/case_tables.uno', import.meta.url));
const inputs = {};
for (const [name, hash] of Object.entries(hashes)) {
  const response = await fetch(`https://www.unicode.org/Public/17.0.0/ucd/${name}`);
  assert.ok(response.ok, `${name}: HTTP ${response.status}`);
  const data = Buffer.from(await response.arrayBuffer());
  assert.equal(createHash('sha256').update(data).digest('hex'), hash, `${name}: SHA-256 mismatch`);
  inputs[name] = data.toString('utf8');
  console.log(`${name} SHA-256 ${hash}`);
}
const lower = new Map();
for (const line of inputs['UnicodeData.txt'].trim().split('\n')) {
  const fields = line.split(';');
  assert.equal(fields.length, 15, 'UnicodeData field count');
  if (fields[13]) lower.set(parseInt(fields[0], 16), [parseInt(fields[13], 16)]);
}
let finalSigma = false;
for (const line of inputs['SpecialCasing.txt'].split('\n')) {
  const data = line.split('#')[0].trim();
  if (!data) continue;
  const [code, mapping, , , condition] = data.split(';').map(field => field.trim());
  if (!condition) lower.set(parseInt(code, 16), mapping.split(/\s+/).map(value => parseInt(value, 16)));
  else if (condition === 'Final_Sigma') {
    assert.equal(code, '03A3');
    assert.equal(mapping, '03C2');
    finalSigma = true;
  }
}
assert.ok(finalSigma, 'missing expected Final_Sigma rule');
const specials = [];
const simple = [];
for (const [code, mapping] of [...lower].sort((a, b) => a[0] - b[0])) {
  // The chunk builder reserves three output bytes per input byte, plus one scalar.
  assert.ok(Buffer.byteLength(String.fromCodePoint(...mapping)) <= 3 * Buffer.byteLength(String.fromCodePoint(code)),
    `U+${code.toString(16)} exceeds the string implementation's expansion bound`);
  if (mapping.length > 1) specials.push([code, mapping]);
  else if (mapping[0] !== code) simple.push([code, mapping[0] - code]);
}
// Greedily coalesce equal deltas with stride 1 or 2. Gaps in a stride-2
// interval are identity mappings; no other mapped scalar may be skipped.
const ranges = [];
for (let at = 0; at < simple.length;) {
  const [start, delta] = simple[at];
  let last = at;
  const step = simple[at + 1]?.[0] - start;
  if (step === 1 || step === 2) {
    while (simple[last + 1]?.[1] === delta && simple[last + 1][0] - simple[last][0] === step) last++;
  }
  ranges.push([start, simple[last][0], delta, last === at ? 1 : step]);
  at = last + 1;
}
const properties = { Cased: [], Case_Ignorable: [] };
for (const line of inputs['DerivedCoreProperties.txt'].split('\n')) {
  const data = line.split('#')[0].trim();
  if (!data) continue;
  const [range, property] = data.split(';').map(field => field.trim());
  if (!Object.hasOwn(properties, property)) continue;
  const [start, end = start] = range.split('..').map(value => parseInt(value, 16));
  const entries = properties[property];
  const previous = entries.at(-1);
  if (previous && start === previous[1] + 1) previous[1] = end;
  else entries.push([start, end]);
}
// Emit an immutable range table as a balanced decision tree: no per-call
// table allocation, runtime parsing, or exported table representation.
function tree({ entries, absent, value, indent = '  ' }) {
  if (!entries.length) return `${indent}return ${absent}\n`;
  const middle = Math.floor(entries.length / 2);
  const entry = entries[middle];
  return `${indent}if (of < ${entry[0]}) {\n`
    + tree({ entries: entries.slice(0, middle), absent, value, indent: indent + '  ' })
    + `${indent}}\n${indent}if (of <= ${entry[1]}) {\n${value({ entry, indent: indent + '  ' })}${indent}}\n`
    + tree({ entries: entries.slice(middle + 1), absent, value, indent });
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
let generated = '// Generated by tools/unicode/generate-case-tables.mjs. DO NOT EDIT.\n'
  + '// Unicode 17.0.0 Default Case Conversion; locale rules are excluded.\n'
  + Object.entries(hashes).map(([name, hash]) => `// ${name} SHA-256 ${hash}\n`).join('')
  // Every branch bounds `of` first, so no arithmetic below can overflow. The
  // fallbacks keep the lookups total and leave the scalar unchanged.
  + '//\n' + license.split('\n').map(line => `//${line ? ' ' + line : ''}`).join('\n') + '\n\n';
generated += 'export function lowercaseScalar(of: Int): Int {\n' + tree({ entries: ranges, absent: 'of',
  value: ({ entry: [start, , delta, step], indent }) => (step === 2
    ? `${indent}let offset = match of - ${start} { Ok(value) => value, Err(_) => of }\n`
      + `${indent}let parity = match offset % 2 { Ok(value) => value, Err(_) => 1 }\n`
      + `${indent}if (parity != 0) { return of }\n` : '')
    + `${indent}return match of + (${delta}) { Ok(value) => value, Err(_) => of }\n`,
}) + '}\n\n';
generated += 'export function lowercaseExpansion(of: Int): Option<String> {\n  return match of {\n'
  + specials.map(([code, mapping]) => `    ${code} => Some("${mapping.map(value => `\\u{${value.toString(16)}}`).join('')}"),\n`).join('')
  + '    _ => None,\n  }\n}\n\n';
generated += 'export type PropertyMembership = PropertyPresent | PropertyAbsent\n\n';
for (const [property, entries] of Object.entries(properties)) {
  assert.ok(entries.length > 0, `missing ${property} property`);
  generated += `export function ${property === 'Cased' ? 'isCased' : 'isCaseIgnorable'}(of: Int): PropertyMembership {\n`
    + tree({ entries, absent: 'PropertyAbsent', value: ({ indent }) => `${indent}return PropertyPresent\n` }) + '}\n\n';
}
await writeFile(output, generated);
console.log(`Generated ${ranges.length} delta ranges, ${specials.length} expansions, ${properties.Cased.length} Cased and ${properties.Case_Ignorable.length} Case_Ignorable ranges: ${output}`);
