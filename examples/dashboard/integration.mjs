// Real native Uno HTTP → schema → cryptography → SCRAM PostgreSQL persistence.
// No SDK, database, filesystem, or app-internal mocks.
import assert from 'node:assert/strict';
import {spawn, spawnSync} from 'node:child_process';
import {mkdtemp, rm, writeFile, mkdir, cp, symlink, readFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {resolve, join, dirname} from 'node:path';
import {fileURLToPath, pathToFileURL} from 'node:url';
import {assembleWeb} from '../../packages/dev/web.mjs';
import {isOk} from '../../lib/runtime/uno_runtime.mjs';
import {createServer, connect} from 'node:net';
import {request} from 'node:http';
import {pbkdf2Sync} from 'node:crypto';
const [compilerArgument, targetTriple] = process.argv.slice(2);
assert.ok(compilerArgument && targetTriple, 'usage: node examples/dashboard/integration.mjs <compiler> <native-target-triple>');
const root = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
const compiler = resolve(compilerArgument);
const example = join(root,'examples/dashboard');
const work = await mkdtemp(join(tmpdir(),'uno-dashboard-'));
const children = new Set();
const serverLogs = new Map();
let pgStarted = false;
let succeeded = false;
function command(program,args,env=process.env) {
 const result = spawnSync(program,args,{cwd:root,env,encoding:'utf8',timeout:180000,maxBuffer:8*1024*1024});
 assert.ifError(result.error); assert.equal(result.status,0,`${program} failed:\n${result.stdout}\n${result.stderr}`); return result.stdout;
}
async function freePort() { const s=createServer(); await new Promise((r,e)=>{s.on('error',e);s.listen(0,'127.0.0.1',r)}); const p=s.address().port; await new Promise(r=>s.close(r));return p; }
function http(port,method,path,body='',headers={}) {
 return new Promise((res,rej)=>{
 const req=request({hostname:'127.0.0.1',port,method,path,headers:{'content-length':Buffer.byteLength(body),...headers},agent:false},r=>{const chunks=[];r.on('data',x=>chunks.push(x));r.on('end',()=>res({status:r.statusCode,headers:r.headers,body:Buffer.concat(chunks).toString('utf8')}));r.on('error',rej)});
 req.on('error',rej);req.setTimeout(15000,()=>req.destroy(new Error(`${method} ${path} timed out after 15000ms`)));req.end(body);
 });
}
async function raw(port,wire) { return await new Promise((res,rej)=>{let out='';const s=connect({host:'127.0.0.1',port});s.setTimeout(15000,()=>s.destroy(new Error('raw timeout')));s.on('connect',()=>s.end(wire));s.on('data',x=>out+=x);s.on('end',()=>res(out));s.on('error',rej);}); }
let environment;
async function start() {
 const child=spawn(join(work,'native','server'),[],{cwd:root,env:environment,stdio:['ignore','pipe','pipe']});children.add(child);
 let out='',error=''; child.stdout.on('data',x=>out+=x);child.stderr.on('data',x=>error+=x);
 serverLogs.set(child,()=>({out,error}));
 const exited=new Promise(r=>child.once('close',(code,signal)=>{children.delete(child);r({code,signal})}));
 await new Promise((res,rej)=>{const timer=setTimeout(()=>rej(new Error(`startup timed out\n${out}\n${error}`)),15000);const check=()=>{if(out.includes(`LISTEN ${environment.DASHBOARD_PORT}`)){clearTimeout(timer);res()}};child.stdout.on('data',check);child.once('error',rej);exited.then(x=>{clearTimeout(timer);rej(new Error(`server exited ${JSON.stringify(x)}\n${out}\n${error}`))});});
 return {child,exited,logs:()=>({out,error})};
}
async function stop(server){server.child.kill('SIGTERM');await server.exited;}
try {
 const pgPort=await freePort(), port=await freePort();
 const dbPath=join(work,'pg'), pw=join(work,'pg-password');
 await writeFile(pw,'uno-dashboard-db-secret\n',{mode:0o600});
 command('initdb',['-D',dbPath,'--username=uno','--auth=scram-sha-256',`--pwfile=${pw}`,'--no-locale','--encoding=UTF8']);
 command('pg_ctl',['-D',dbPath,'-l',join(work,'postgres.log'),'-o',`-h 127.0.0.1 -p ${pgPort} -k ${work}`,'-w','start']);pgStarted=true;
 const pgEnv={...process.env,PGPASSWORD:'uno-dashboard-db-secret'};
 command('createdb',['-h','127.0.0.1','-p',String(pgPort),'-U','uno','dashboard'],pgEnv);
 for(const file of ['schema.sql','seed.sql']) command('psql',['-h','127.0.0.1','-p',String(pgPort),'-U','uno','-d','dashboard','-v','ON_ERROR_STOP=1','-f',join(example,file)],pgEnv);
 const native=join(work,'native'),assets=join(work,'assets'),coreWeb=join(work,'compiler-web');await mkdir(native);await mkdir(assets);await mkdir(coreWeb);
 for(const directory of ['assets','customers']) await cp(join(example,directory),join(assets,directory),{recursive:true});
 // Real outside-root data: both a leaf and an intermediate symlink must fail.
 const privateDirectory=join(work,'private-data');await mkdir(privateDirectory);
 const privateMarker='DASHBOARD_PRIVATE_ASSET_MUST_NOT_LEAK_8f74a1c9';
 await writeFile(join(privateDirectory,'secret.mjs'),`export const privateData = '${privateMarker}';\n`);
 await symlink(join(privateDirectory,'secret.mjs'),join(assets,'assets','leak.mjs'),'file');
 await symlink(privateDirectory,join(assets,'assets','leak-directory'),'dir');
 const buildEnv={...process.env,UNO_TARGET_TRIPLE:targetTriple};
 command(compiler,['build',join(example,'server.uno'),'--target','posix','--out',native],buildEnv);
 command(compiler,['build',join(example,'client.uno'),'--target','web','--out',coreWeb],buildEnv);
 const manifestPath=join(coreWeb,'uno-web.json');
 const assembled=await assembleWeb({manifestPath,outputDir:assets,entryOutput:'dist/client.mjs',target:['es2022']});
 const client=await import(pathToFileURL(assembled.entry));assert.equal(typeof client.boot,'function');
 // Decode via the actual compiler-emitted canonical protocol, not a test replica.
 const manifest=JSON.parse(await readFile(manifestPath,'utf8'));
 const stateModule=manifest.modules.find(row=>row.source===join(manifest.libraryRoot,'../packages/web/script_state.uno'));
 assert.ok(stateModule,'compiler manifest must include the canonical script-state module');
 const scriptState=await import(pathToFileURL(join(coreWeb,stateModule.output)));
 for(const wire of ['', '<!--<script>', '%3c%25%', '\0\r\n🙂']) {
   const framed=scriptState.encode(wire);assert.ok(isOk(framed));assert.ok(!framed.value.includes('<'));
   const restored=scriptState.decode(framed.value);assert.ok(isOk(restored));assert.equal(restored.value,wire);
 }
 const hostileName='Delba <!--<script>%3c\r\n';
 command('psql',['-h','127.0.0.1','-p',String(pgPort),'-U','uno','-d','dashboard','-v','ON_ERROR_STOP=1','-c',"UPDATE customers SET name=E'Delba <!--<script>%3c\\r\\n' WHERE id='3958dc9e-712f-4377-85e9-fec4b6a6442a'"],pgEnv);
 console.log('dashboard integration: native/web builds and assembly verified');
 const salt=Buffer.alloc(32,7),password='correct-horse-dashboard',iterations=100000;
 environment={...buildEnv,DASHBOARD_DATABASE_TRANSPORT:'local-plaintext',DASHBOARD_PG_HOST:'127.0.0.1',DASHBOARD_PG_PORT:String(pgPort),DASHBOARD_PG_USER:'uno',DASHBOARD_PG_PASSWORD:'uno-dashboard-db-secret',DASHBOARD_PG_DATABASE:'dashboard',DASHBOARD_PG_TIMEOUT_MS:'5000',DASHBOARD_ORIGIN:`http://127.0.0.1:${port}`,DASHBOARD_PORT:String(port),DASHBOARD_ASSET_ROOT:assets,DASHBOARD_ADMIN_EMAIL:'admin@example.test',DASHBOARD_PASSWORD_SALT_BASE64:salt.toString('base64'),DASHBOARD_PASSWORD_HASH_BASE64:pbkdf2Sync(password,salt,iterations,32,'sha256').toString('base64'),DASHBOARD_PASSWORD_ITERATIONS:String(iterations),DASHBOARD_SESSION_SECONDS:'3600',DASHBOARD_CONNECTION_CAPACITY:'32',DASHBOARD_BACKLOG:'16',DASHBOARD_WAIT_MS:'1000',DASHBOARD_MAX_RESPONSE_BYTES:'8388608'};
 const invalid=spawnSync(join(native,'server'),[],{env:{...environment,DASHBOARD_DATABASE_TRANSPORT:'managed-tls'},encoding:'utf8',timeout:15000});assert.ifError(invalid.error);assert.notEqual(invalid.status,0);assert.match(invalid.stderr,/local-plaintext/);
 let server=await start();
 assert.equal((await http(port,'GET','/dashboard')).status,303);
 assert.equal((await http(port,'GET','/api/overview')).status,401);
 assert.equal((await http(port,'GET','/login')).status,200);
 // Public static assets stay available without a session, including HEAD.
 for(const assetPath of ['/dist/client.mjs','/assets/style.css','/customers/evil-rabbit.png']) {
   const get=await http(port,'GET',assetPath);assert.equal(get.status,200,assetPath);
   const head=await http(port,'HEAD',assetPath);assert.equal(head.status,200,assetPath);
   assert.equal(head.body,'');assert.equal(head.headers['content-length'],get.headers['content-length']);
 }
 for(const assetPath of ['/assets/leak.mjs','/assets/leak-directory/secret.mjs']) {
   for(const method of ['GET','HEAD']) {
     const blocked=await http(port,method,assetPath);
     assert.ok(blocked.status>=400,`${method} ${assetPath} must reject a symlink escape: ${blocked.status}`);
     assert.ok(!blocked.body.includes(privateMarker),`${method} ${assetPath} leaked outside-root data`);
     if(method==='HEAD') assert.equal(blocked.body,'');
   }
 }
 assert.equal((await http(port,'GET','/dist/runtime/uno_runtime.mjs')).status,404,'compiler intermediates must not be deployed');
 assert.match(await raw(port,'GET / HTTP/1.1\r\nHost: localhost\r\nContent-Length: invalid\r\nConnection: close\r\n\r\n'),/^HTTP\/1\.1 400/);
 console.log('dashboard integration: public assets, confinement and malformed HTTP verified');
 const base={origin:environment.DASHBOARD_ORIGIN,'content-type':'application/json'};
 assert.equal((await http(port,'POST','/api/login',JSON.stringify({email:'admin@example.test',password:'wrong'}),base)).status,401);
 assert.equal((await http(port,'POST','/api/login','{',base)).status,400);
 assert.equal((await http(port,'POST','/api/login',JSON.stringify({email:'admin@example.test',password}),{...base,origin:'http://evil.example'})).status,403);
 console.log('dashboard integration: login rejection boundaries verified');
 const logged=await http(port,'POST','/api/login',JSON.stringify({email:'admin@example.test',password}),base);assert.equal(logged.status,200,logged.body);
 const cookie=logged.headers['set-cookie'][0].split(';')[0];assert.match(logged.headers['set-cookie'][0],/HttpOnly/);
 const dashboard=await http(port,'GET','/dashboard','',{cookie});assert.equal(dashboard.status,200,dashboard.body);assert.match(dashboard.body,/Recent revenue/);assert.match(dashboard.body,/Latest invoices/);
 const stateText=dashboard.body.match(/<script[^>]*id="uno-state"[^>]*>([\s\S]*?)<\/script>/)[1];
 assert.ok(!stateText.includes('<'),'SSR state must never enter the HTML script tokenizer');
 const restoredState=scriptState.decode(stateText);assert.ok(isOk(restoredState));
 const boot=JSON.parse(restoredState.value);
 assert.ok(boot.page.overview.latest.some(invoice=>invoice.name===hostileName),'SSR name must preserve exact CR/percent text');
 const headers={...base,cookie,'x-csrf-token':boot.csrf};
 const overview=JSON.parse((await http(port,'GET','/api/overview','',{cookie})).body);assert.equal(overview.customers,6);assert.equal(overview.revenue.length,12);assert.equal(overview.latest.length,5);
 const invoices=JSON.parse((await http(port,'GET','/api/invoices?query=&page=1','',{cookie})).body);assert.equal(invoices.items.length,6);assert.ok(invoices.total>6);
 const page2=JSON.parse((await http(port,'GET','/api/invoices?query=&page=2','',{cookie})).body);assert.ok(page2.items.every(x=>!invoices.items.some(a=>a.id===x.id)));
 assert.equal((await http(port,'GET','/api/invoices?query=&page=0','',{cookie})).status,400);
 assert.equal((await http(port,'GET','/api/invoices?query=%ZZ&page=1','',{cookie})).status,400);
 assert.equal((await http(port,'GET','/api/invoices?query=&query=x&page=1','',{cookie})).status,400);
 const customers=JSON.parse((await http(port,'GET','/api/customers?query=Delba','',{cookie})).body);assert.equal(customers.length,1);assert.match(customers[0].name,/Delba/);
 const payload={customerId:customers[0].id,amount:1299,status:'pending'};
 assert.equal((await http(port,'POST','/api/invoices',JSON.stringify(payload),{...headers,'x-csrf-token':'wrong'})).status,403);
 for(const bad of [{...payload,amount:0},{...payload,amount:1.5},{...payload,status:'unknown'},{...payload,extra:true},{amount:1,status:'paid'}]) assert.equal((await http(port,'POST','/api/invoices',JSON.stringify(bad),headers)).status,400);
 assert.equal((await http(port,'POST','/api/invoices',JSON.stringify({...payload,customerId:'absent'}),headers)).status,404);
 const created=await http(port,'POST','/api/invoices',JSON.stringify(payload),headers);assert.equal(created.status,200,created.body);const id=JSON.parse(created.body).id;
 const detail=JSON.parse((await http(port,'GET',`/api/invoice?id=${id}`,'',{cookie})).body);assert.equal(detail.amount,1299);assert.equal(detail.status,'pending');
 assert.equal((await http(port,'PUT',`/api/invoice?id=${id}`,JSON.stringify({...payload,amount:3456,status:'paid'}),headers)).status,200);
 assert.equal((await http(port,'PUT','/api/invoice?id=absent',JSON.stringify(payload),headers)).status,404);
 assert.equal((await http(port,'DELETE','/api/invoice?id=absent','',headers)).status,404);
 assert.equal((await http(port,'GET','/api/logout','',headers)).status,405);
 assert.equal((await http(port,'POST','/dashboard','{}',headers)).status,405);
 const injection=JSON.parse((await http(port,'GET',`/api/customers?query=${encodeURIComponent("'; DROP TABLE customers; --")}`,'',{cookie})).body);assert.deepEqual(injection,[]);
 await stop(server);server=await start();
 const persisted=await http(port,'GET',`/api/invoice?id=${id}`,'',{cookie});assert.equal(persisted.status,200,persisted.body);assert.equal(JSON.parse(persisted.body).amount,3456);assert.equal(JSON.parse(persisted.body).status,'paid');
 assert.equal((await http(port,'DELETE',`/api/invoice?id=${id}`,'',headers)).status,200);
 assert.equal((await http(port,'GET',`/api/invoice?id=${id}`,'',{cookie})).status,404);
 assert.equal((await http(port,'POST','/api/logout','{}',headers)).status,200);
 assert.equal((await http(port,'GET','/api/overview','',{cookie})).status,401);
 await stop(server);
 succeeded=true;
 console.log('PASS dashboard: native+web compilation and closed browser assembly, script-state roundtrip, real PostgreSQL SCRAM, SSR, authentication/session revocation, CSRF, validation, search, pagination, CRUD, malformed HTTP, confined assets/symlink rejection, injection, restart persistence');
} catch(error) {
 for(const child of children) console.error('dashboard server logs:',serverLogs.get(child)?.());
 throw error;
} finally {
 for(const child of children) child.kill('SIGTERM');
 if(pgStarted) command('pg_ctl',['-D',join(work,'pg'),'-m','immediate','-w','stop']);
 if(succeeded) await rm(work,{recursive:true,force:true});
 else console.error(`Dashboard integration artifacts retained: ${work}`);
}
