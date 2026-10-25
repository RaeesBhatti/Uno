// Real CLI source-graph cache contracts. Wrappers observe LLVM phases and
// always exec the production tools; no compiler behavior is mocked.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { appendFile, chmod, cp, mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
assert.equal(process.argv.length, 5, 'usage: native-source-cache.mjs <uno> <llvm-bin> <library>');
const compiler = resolve(process.argv[2]), llvm = resolve(process.argv[3]);
const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const scratch = await mkdtemp(join(tmpdir(), 'uno-source-cache-'));
const cache = join(scratch, 'cache'), library = join(scratch, 'lib'), log = join(scratch, 'opt.log');
const environment = { ...process.env, UNO_LIB: library, UNO_OPT_BIN: join(scratch, 'opt'), UNO_CLANG_BIN: join(llvm, 'clang'), UNO_STACK_SIZE: '67108864', UNO_MAX_HEAP_BYTES: '402653184' };
let executable = compiler;
function invoke(args, status = 0) {
 const result = spawnSync(executable, args, { cwd: scratch, env: environment, encoding: 'utf8', timeout: 300000, maxBuffer: 16777216 });
 assert.ifError(result.error);
 assert.equal(result.status, status, `${args.join(' ')}\n${result.stdout}\n${result.stderr}`);
 return result;
}
const run = () => invoke(['run', '--cache-dir', cache, 'entry.uno']);
const count = async () => (await readFile(log, 'utf8')).trim().split('\n').filter(Boolean).length;
async function miss(name, mutate, action = run) {
 const before = await count();
 await mutate(); const result = action();
 if (name === 'corrupted manifest') assert.match(result.stderr, /source cache.*rebuild/i);
 assert.ok(await count() > before, `${name} must invoke the front end/verifier`);
 const after = await count(); action(); assert.equal(await count(), after, `${name}: the replacement must hit`);
 console.log(`PASS source cache miss: ${name}`);
}
try {
 await cp(join(root, 'lib'), library, { recursive: true });
 await cp(join(resolve(process.argv[4]), '.uno-distribution-version'), join(library, '.uno-distribution-version'));
 await writeFile(environment.UNO_OPT_BIN, `#!/bin/sh\necho verify >> '${log}'\nexec '${join(llvm, 'opt')}' "$@"\n`);
 await chmod(environment.UNO_OPT_BIN, 0o755);
 await writeFile(join(scratch, 'dep.uno'), 'export function value(): Int { return 0 }\n');
 await writeFile(join(scratch, 'entry.uno'), 'import "file:./dep.uno" as dep\nexport function main(): Int { return dep.value() }\n');
 if (process.env.UNO_SOURCE_CACHE_REGRESSION_ONLY === 'build') {
  environment.XDG_CACHE_HOME = join(scratch, 'xdg');
  const build = () => invoke(['build', 'entry.uno', '--target', 'posix', '--out', 'out']);
  build(); const before = await count(); build();
  assert.equal(await count(), before, 'warm build must skip the front end/verifier');
  process.exit(0);
 }
 run(); const first = await count(); run();
 assert.equal(await count(), first, 'warm run must skip prepareNative and its LLVM verification');
 console.log('PASS warm source cache skips front end (no LLVM verification)');
 environment.UNO_MAX_HEAP_BYTES = '536870912'; environment.UNO_STACK_SIZE = '33554432'; run();
 assert.equal(await count(), first, 'runtime resource limits do not change emitted binary identity');
 console.log('PASS runtime heap and stack limits preserve a warm hit');
 if (process.env.UNO_SOURCE_CACHE_REGRESSION_ONLY === '1') process.exit(0);
 await miss('entry source', () => appendFile(join(scratch, 'entry.uno'), '// entry edit\n'));
 await miss('imported source', () => appendFile(join(scratch, 'dep.uno'), '// imported edit\n'));
 await miss('library module', () => appendFile(join(library, 'std/uno/list.uno'), '// library edit\n'));
 await miss('profile', async () => {}, () => invoke(['run', '--cache-dir', cache, '--native-profile', 'fast', 'entry.uno']));
 await miss('compiler content', async () => {
  executable = join(scratch, 'uno'); await cp(compiler, executable); await appendFile(executable, '\n');
 });
 await miss('opt content', () => appendFile(environment.UNO_OPT_BIN, '# tool identity edit\n'));
 await miss('clang content', async () => {
  environment.UNO_CLANG_BIN = join(scratch, 'clang');
  await writeFile(environment.UNO_CLANG_BIN, `#!/bin/sh\nexec '${join(llvm, 'clang')}' "$@"\n`); await chmod(environment.UNO_CLANG_BIN, 0o755);
 });
 // The unsupported spelling must reach target validation, never execute an
 // entry for the previous target. Cross-linking is not required on the host.
 environment.UNO_TARGET_TRIPLE = 'source-cache-invalid-target';
 assert.match(invoke(['run', '--cache-dir', cache, 'entry.uno'], 2).stderr, /unsupported UNO_TARGET_TRIPLE/);
 delete environment.UNO_TARGET_TRIPLE;
 console.log('PASS target triple change rejects invalid target');
 environment.XDG_CACHE_HOME = join(scratch, 'target-xdg');
 const targetBuild = () => invoke(['build', 'entry.uno', '--target', 'posix', '--out', 'cross-out']);
 targetBuild(); const targetWarm = await count(); targetBuild();
 assert.equal(await count(), targetWarm, 'host target build must be warm before switching targets');
 const targetBefore = await count();
 const cross = spawnSync(executable, ['build', 'entry.uno', '--target', 'posix', '--out', 'cross-out'], {
  cwd: scratch, env: { ...environment, UNO_TARGET_TRIPLE: 'aarch64-unknown-linux-gnu' }, encoding: 'utf8', timeout: 300000, maxBuffer: 16777216,
 });
 assert.ifError(cross.error);
 assert.ok([0, 2].includes(cross.status), cross.stderr);
 assert.ok(await count() > targetBefore, 'a different supported target must invoke the front end even when the host cannot cross-link it');
 console.log('PASS supported target triple misses before cross-linking');

 const envNames = [
  'UNO_LIB', 'UNO_OPT_BIN', 'UNO_CLANG_BIN', 'UNO_TARGET_TRIPLE', 'PATH',
  'HOME', 'XDG_CONFIG_HOME', 'CLANG_CONFIG_FILE_USER_DIR', 'CLANG_CONFIG_FILE_SYSTEM_DIR',
  'CLANG_NO_DEFAULT_CONFIG', 'DEVELOPER_DIR', 'LD_PRELOAD', 'DYLD_INSERT_LIBRARIES', 'CCC_ADD_ARGS',
  'CPATH', 'C_INCLUDE_PATH', 'CPLUS_INCLUDE_PATH', 'OBJC_INCLUDE_PATH', 'LIBRARY_PATH',
  'COMPILER_PATH', 'GCC_EXEC_PREFIX', 'SDKROOT', 'MACOSX_DEPLOYMENT_TARGET',
  'IPHONEOS_DEPLOYMENT_TARGET', 'CCC_OVERRIDE_OPTIONS', 'SOURCE_DATE_EPOCH',
  'LD_LIBRARY_PATH', 'DYLD_LIBRARY_PATH', 'DYLD_FALLBACK_LIBRARY_PATH',
  'LANG', 'LC_ALL', 'LC_CTYPE', 'TMPDIR', 'ZERO_AR_DATE',
 ];
 // Use equivalent but distinct spellings where tools require a usable value.
 const equivalent = { HOME: scratch, UNO_LIB: library + '/.', UNO_OPT_BIN: scratch + '/./opt', UNO_CLANG_BIN: scratch + '/./clang', UNO_TARGET_TRIPLE: 'x86_64-unknown-linux-gnu', PATH: environment.PATH + ':/source-cache-unused', SOURCE_DATE_EPOCH: '1', LANG: 'C', LC_ALL: 'C', LC_CTYPE: 'C', TMPDIR: scratch, ZERO_AR_DATE: '1' };
 for (const name of envNames) {
  await miss(`environment ${name}`, async () => { environment[name] = equivalent[name] ?? (name === 'GCC_EXEC_PREFIX' ? '' : (environment[name] === undefined ? '' : environment[name] + ':')); });
 }
 const manifests = () => readdir(join(cache, 'entries')).then(names => names.filter(name => name.endsWith('.manifest')));
 await miss('corrupted manifest', async () => {
  for (const name of await manifests()) await writeFile(join(cache, 'entries', name), 'corrupted manifest\n');
 });

 await miss('unreadable manifest', async () => {
  for (const name of await manifests()) await chmod(join(cache, 'entries', name), 0);
 }, () => run());
 console.log('PASS unreadable source manifests rebuild');
 // Restore a valid entry, then remove every cached executable.
 run();
 await miss('deleted binary', async () => {
  for (const name of await readdir(join(cache, 'entries'))) {
   if (name.endsWith('.bin')) await rm(join(cache, 'entries', name));
   if (name.includes('.graph.')) await rm(join(cache, 'entries', name, 'entry'), { force: true });
  }
 });
 environment.XDG_CACHE_HOME = join(scratch, 'xdg');
 const build = () => invoke(['build', 'entry.uno', '--target', 'posix', '--out', 'out']);
 build(); const before = await count();
 const manifest = await readFile(join(scratch, 'out/uno-native.json'), 'utf8');
 await rm(join(scratch, 'out'), { recursive: true }); build();
 assert.equal(await count(), before, 'warm build must skip front end');
 assert.equal(await readFile(join(scratch, 'out/uno-native.json'), 'utf8'), manifest);
 assert.equal(spawnSync(join(scratch, 'out/entry')).status, 0);
 assert.ok((await readdir(join(scratch, 'out'))).includes('entry.ll'));
 console.log('PASS warm build restores binary, IR, adapter and uno-native.json without front end');
} finally { await rm(scratch, { recursive: true, force: true }); }
