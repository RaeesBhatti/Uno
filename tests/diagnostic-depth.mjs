import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdtemp,writeFile,rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {resolve,join} from 'node:path';

assert.equal(process.argv.length,4,'usage: node tests/diagnostic-depth.mjs <uno> <library>');
const compiler=resolve(process.argv[2]),library=resolve(process.argv[3]);
const work=await mkdtemp(join(tmpdir(),'uno-diagnostic-depth-'));
const environment={...process.env,UNO_LIB:library,UNO_STACK_SIZE:'67108864',UNO_MAX_HEAP_BYTES:'402653184'};
try {
  // A late genuine error in a large valid source: the position scanner must not
  // consume stack proportional to the offset, and columns count code points.
  const filler=Array.from({length:60000},(_,index)=>`function f${index}(): Int {\n  return ${index}\n}\n`).join('');
  const source=`${filler}// é日本 ünï\nfunction main(): Int {\n  return "é日" + 1 }\n`;
  const line=60000*3+3;
  const path=join(work,'late.uno');
  await writeFile(path,source);
  const result=spawnSync(compiler,['check',path],{env:environment,encoding:'utf8',timeout:120000,maxBuffer:4194304});
  assert.ifError(result.error);
  assert.equal(result.signal,null,`diagnostic position scan crashed: ${result.signal}\n${result.stderr}`);
  assert.equal(result.status,1,result.stderr);
  assert.ok(result.stderr.includes(`${path}:${line}:15: error[E0402]: cannot unify \`String\` with \`Int\``),`wrong late position\n${result.stderr}`);
  assert.ok(result.stderr.includes(`${path}:${line}:3: error[E0841]: return type mismatch`),`wrong late position\n${result.stderr}`);
  // Over the render budget: 20 errors shown, the omitted count and true total explicit.
  const budgetPath=join(work,'budget.uno');
  await writeFile(budgetPath,';'.repeat(25));
  const budget=spawnSync(compiler,['check',budgetPath],{env:environment,encoding:'utf8',timeout:30000,maxBuffer:4194304});
  assert.ifError(budget.error);
  assert.equal(budget.signal,null);
  assert.equal(budget.status,1,budget.stderr);
  assert.equal(budget.stderr.match(/error\[E0001\]/g)?.length,20,budget.stderr);
  assert.ok(budget.stderr.includes('... and 5 more errors'),budget.stderr);
  assert.ok(budget.stderr.includes('25 error(s)'),budget.stderr);
  console.log('PASS diagnostics: late-offset errors report exact code-point line/column without stack growth; render budget reports omitted and total counts');
} finally {await rm(work,{recursive:true,force:true});}
