// Optional application build tooling. All compiler/deployment choices are explicit.
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdir, cp} from 'node:fs/promises';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {assembleWeb} from '../../packages/dev/web.mjs';

const [compilerArgument, targetTriple, outputArgument] = process.argv.slice(2);
assert.ok(compilerArgument && targetTriple && outputArgument,
  'usage: node examples/dashboard/build.mjs <compiler> <native-target-triple> <output-directory>');
const app=dirname(fileURLToPath(import.meta.url));
const root=resolve(app,'../..');
const output=resolve(outputArgument);
const native=join(output,'native'),coreWeb=join(output,'compiler-web'),deployment=join(output,'public');
await mkdir(native,{recursive:true});await mkdir(coreWeb,{recursive:true});
for(const [source,target,destination] of [['server.uno','posix',native],['client.uno','web',coreWeb]]) {
  const result=spawnSync(resolve(compilerArgument),['build',join(app,source),'--target',target,'--out',destination],{
    cwd:root,
    env:{...process.env,UNO_TARGET_TRIPLE:targetTriple},
    encoding:'utf8',timeout:240000,maxBuffer:8*1024*1024,
  });
  assert.ifError(result.error);assert.equal(result.status,0,`${source} build failed:\n${result.stdout}\n${result.stderr}`);
  if(result.stdout)process.stdout.write(result.stdout);
  if(result.stderr)process.stderr.write(result.stderr);
}
await assembleWeb({manifestPath:join(coreWeb,'uno-web.json'),outputDir:deployment,
  entryOutput:'dist/client.mjs',target:['es2022']});
for(const directory of ['assets','customers']) await cp(join(app,directory),join(deployment,directory),{recursive:true});
console.log(`Native server: ${join(native,'server')}\nDASHBOARD_ASSET_ROOT=${deployment}\nBundled browser entry: ${join(deployment,'dist/client.mjs')}`);
