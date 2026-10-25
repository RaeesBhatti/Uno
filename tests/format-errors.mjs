import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdtemp,readFile,writeFile,readdir,rm,mkdir} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {resolve,join,dirname} from 'node:path';
import {fileURLToPath} from 'node:url';

assert.equal(process.argv.length,4,'usage: node tests/format-errors.mjs <uno> <library>');
const compiler=resolve(process.argv[2]),library=resolve(process.argv[3]);
const repository=resolve(dirname(fileURLToPath(import.meta.url)),'..');
const work=await mkdtemp(join(tmpdir(),'uno-format-errors-'));
const environment={...process.env,UNO_LIB:library,UNO_STACK_SIZE:'67108864',UNO_MAX_HEAP_BYTES:'402653184'};
function run(args){const result=spawnSync(compiler,args,{cwd:repository,env:environment,encoding:'utf8',timeout:30000,maxBuffer:4194304});assert.ifError(result.error);assert.equal(result.signal,null);return result;}
try {
  for(const name of ['lex_dirty','parse_dirty']){
    const original=await readFile(join(repository,'tests/e2e/negative',name+'.uno'),'utf8');
    for(const [prefix,label] of [['','bare'],['// retain this comment\n','comment'],['#!/usr/bin/env uno\n','script']]){
      const path=join(work,name+'-'+label+'.uno'),source=prefix+original;
      await writeFile(path,source);
      for(const mode of [['fmt','--check',path],['fmt',path]]){
        const result=run(mode);
        assert.equal(result.status,1,`${name}/${label}: malformed formatting must reject\n${result.stdout}\n${result.stderr}`);
        assert.match(result.stderr,/error\[E\d{4}\]/);
        assert.doesNotMatch(result.stdout,/formatted/);
        assert.equal(await readFile(path,'utf8'),source,'format rejection must preserve exact input bytes');
      }
      const output=join(work,name+'-'+label+'-output');
      await mkdir(output);await writeFile(join(output,'sentinel'),'keep');
      const built=run(['build',path,'--target','web','--out',output]);
      assert.equal(built.status,1);assert.match(built.stderr,/error\[E\d{4}\]/);
      assert.deepEqual(await readdir(output),['sentinel']);assert.equal(await readFile(join(output,'sentinel'),'utf8'),'keep');
    }
  }
  assert.equal(run(['fmt']).status,2,'missing arguments must report usage failure');
  assert.equal(run(['fmt',join(work,'absent.uno')]).status,2,'missing source must report I/O failure');
  console.log('PASS formatter: syntax rejection, comments/shebangs, no rewrite or artifacts, explicit usage/I/O exits');
} finally {await rm(work,{recursive:true,force:true});}
