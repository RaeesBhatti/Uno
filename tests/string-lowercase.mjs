// Run through tools/safe-build. Real POSIX and assembled web stdlib, Node oracle.
// Usage: node tests/string-lowercase.mjs <compiler> <llvm-directory> <library>
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdir, mkdtemp, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { assembleWeb } from '../packages/dev/web.mjs';

assert.equal(process.argv.length, 5, 'usage: node tests/string-lowercase.mjs <compiler> <llvm-directory> <library>');
assert.equal(process.versions.unicode, '17.0', 'the lowercase differential oracle must use Unicode 17.0');
const compiler = resolve(process.argv[2]);
const llvm = resolve(process.argv[3]);
const library = resolve(process.argv[4]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const scratchRoot = join(homedir(), '.local/state/uno/sol-work/r2');
await mkdir(scratchRoot, { recursive: true });
const scratch = await mkdtemp(join(scratchRoot, 'lowercase-'));
const environment = { ...process.env, UNO_LIB: library, UNO_STACK_SIZE: '67108864', UNO_MAX_HEAP_BYTES: '402653184',
  UNO_OPT_BIN: join(llvm, 'opt'), UNO_CLANG_BIN: join(llvm, 'clang') };
function run({ program, args, timeout }) {
  const result = spawnSync(program, args, { cwd: repository, env: environment, encoding: 'utf8', timeout, maxBuffer: 8 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.signal, null, result.stderr);
  assert.equal(result.status, 0, result.stdout + result.stderr);
  return result.stdout;
}
const contexts = ['', 'ABC xyz 012 !\0\n\r', 'İ', 'Iİıi', 'Σ', 'ΑΣ', 'ΑΣΑ', 'ΣΑ', '1Σ',
  'Α\u0301Σ', 'Α\u0301Σ\u0301', 'Α\u0301Σ\u0301Β', 'Α\u0345Σ\u0345', '\u0345Σ', 'ΑΣ\u0345Α',
  'Α Σ', 'ΑΣ Σ', 'AΣ\'A', 'AΣ\'1', 'AΣ\u200dA', 'AΣ\u200d', 'A\u200dΣ', 'AΣ\u0345\u0301A',
  'ΟΣ ΟΣΑ ΟΣ\u0301 ΟΣ\u0301Α', 'ǅ K Å ẞ 𐐀 𞤀 Ა Ａ 𝐀 𐵐',
  'A' + '\u0301'.repeat(8192) + 'Σ' + '\u0345'.repeat(8192),
  'AΣ' + '\u0345'.repeat(8192) + 'A',
  'A'.repeat(1023) + 'Σ\u0345A', 'A'.repeat(1023) + 'Σ\u0345!',
  'A'.repeat(1023) + 'İΣ', 'é'.repeat(511) + '𐐀ΑΣ'];
// ASCII punctuation includes case-ignorable characters; test both sides.
for (let cp = 0; cp < 128; cp++) {
  contexts.push('AΣ' + String.fromCodePoint(cp), 'A' + String.fromCodePoint(cp) + 'Σ');
}
// Probe all Cased/Case_Ignorable property transitions from Node's Unicode data.
// This independently tests table boundaries, including overlapping properties.
let previousCased = false;
let previousIgnorable = false;
for (let cp = 0; cp <= 0x10ffff; cp++) {
  if (cp >= 0xd800 && cp <= 0xdfff) continue;
  const scalar = String.fromCodePoint(cp);
  const cased = /\p{Cased}/u.test(scalar);
  const ignorable = /\p{Case_Ignorable}/u.test(scalar);
  if (cased !== previousCased || ignorable !== previousIgnorable) {
    for (const value of [cp - 1, cp]) {
      const text = String.fromCodePoint(value);
      contexts.push('AΣ' + text, text + 'Σ', 'A' + text + 'Σ', 'AΣ' + text + 'A');
    }
  }
  previousCased = cased;
  previousIgnorable = ignorable;
}
function megabyte({ block }) {
  const repeats = Math.floor(1000000 / Buffer.byteLength(block));
  const text = block.repeat(repeats);
  return text + 'A'.repeat(1000000 - Buffer.byteLength(text));
}
const ascii = megabyte({ block: 'ABC def?012\0\n' });
const mixed = megabyte({ block: 'ABCΟΣ İ 😀A\u0345Σ\u0345!ǅ𐐀' });
for (let iteration = 0; iteration < 3; iteration++) contexts.push(ascii, mixed);
const expectedScalars = Buffer.alloc(6 * 0x110000);
let offset = 0;
let scalarCount = 0;
for (let cp = 0; cp <= 0x10ffff; cp++) {
  if (cp >= 0xd800 && cp <= 0xdfff) continue;
  const expected = Buffer.from(String.fromCodePoint(cp).toLowerCase());
  expectedScalars[offset++] = expected.length;
  offset += expected.copy(expectedScalars, offset);
  scalarCount++;
}
assert.equal(scalarCount, 1112064);
const records = [expectedScalars.subarray(0, offset)];
for (const input of contexts) {
  const source = Buffer.from(input);
  const expected = Buffer.from(input.toLowerCase());
  const header = Buffer.alloc(8);
  header.writeInt32BE(source.length, 0);
  header.writeInt32BE(expected.length, 4);
  records.push(header, source, expected);
}
const fixture = join(scratch, 'node-oracle.bin');
await writeFile(fixture, Buffer.concat(records));
for (const target of ['posix', 'web']) {
  const name = 'string_lowercase_' + (target === 'posix' ? 'native' : 'web');
  const output = join(scratch, target);
  run({ program: compiler, args: ['build', `tests/build_programs/${name}.uno`, '--target', target, '--out', output], timeout: 240_000 });
  if (target === 'posix') {
    process.stdout.write(run({ program: join(output, name), args: [fixture], timeout: 240_000 }));
  } else {
    const assembled = await assembleWeb({ manifestPath: join(output, 'uno-web.json'), outputDir: join(scratch, 'deploy'), entryOutput: 'app.mjs', target: ['es2022'] });
    const module = await import(pathToFileURL(assembled.entry));
    assert.equal(module.main(), 0);
    for (let cp = 0; cp <= 0x10ffff; cp++) {
      if (cp >= 0xd800 && cp <= 0xdfff) continue;
      const scalar = String.fromCodePoint(cp);
      assert.equal(module.lowercase(scalar), scalar.toLowerCase(), `web U+${cp.toString(16)}`);
    }
    console.log(`PASS web ${scalarCount} Unicode scalar values compared with Node`);
    for (const [index, input] of contexts.entries()) assert.equal(module.lowercase(input), input.toLowerCase(), `web context ${index}`);
    console.log(`PASS web ${contexts.length} contexts including ASCII and mixed 1 MB inputs`);
  }
}
console.log(`PASS lowercase differential; evidence retained at ${scratch}`);
