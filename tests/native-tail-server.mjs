// Real persistent HTTP and traced idle polling beyond the original crash counts.
// Usage: node tests/native-tail-server.mjs <uno> <llvm-bin-directory> <library>
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { mkdtemp, readFile, rm, open } from "node:fs/promises";
import { Agent, request } from "node:http";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { setTimeout as delay } from "node:timers/promises";

assert.equal(process.argv.length, 5, "usage: node tests/native-tail-server.mjs <uno> <llvm-bin-directory> <library>");
assert.equal(process.platform, "linux", "idle syscall count regression requires Linux /proc and strace");
const compiler = resolve(process.argv[2]);
const llvm = resolve(process.argv[3]);
const library = resolve(process.argv[4]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-native-tail-server-"));
const environment = {
  ...process.env, UNO_LIB: library, UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184",
  UNO_OPT_BIN: join(llvm, "opt"), UNO_CLANG_BIN: join(llvm, "clang"), CPATH: [resolve(llvm, "../include"), process.env.CPATH].filter(Boolean).join(":"),
};
const children = new Set();

function http({ port, path, agent }) {
  return new Promise((resolveResponse, reject) => {
    const child = request({ hostname: "127.0.0.1", port, path, method: "GET", agent }, (response) => {
      const chunks = [];
      response.on("data", (chunk) => chunks.push(chunk));
      response.on("error", reject);
      response.on("end", () => resolveResponse({ status: response.statusCode, body: Buffer.concat(chunks).toString("utf8") }));
    });
    child.on("error", reject);
    child.setTimeout(10_000, () => child.destroy(new Error(`HTTP ${path} timed out`)));
    child.end();
  });
}

async function rss({ pid }) {
  const status = await readFile(`/proc/${pid}/status`, "utf8");
  const match = status.match(/^VmRSS:\s+(\d+) kB$/m);
  assert.ok(match, `missing VmRSS for server ${pid}`);
  return Number(match[1]);
}

async function start({ mode, traced }) {
  const executable = join(scratch, "native_tail_server");
  const trace = join(scratch, "idle.trace");
  const child = spawn(traced ? "/usr/bin/strace" : executable,
    traced ? ["-f", "-e", "trace=poll", "-o", trace, executable] : [],
    { cwd: repository, env: { ...environment, UNO_WEB_TEST_MODE: mode }, stdio: ["ignore", "pipe", "pipe"], detached: true });
  children.add(child);
  let output = "", errors = "", spawnError;
  child.stdout.setEncoding("utf8"); child.stderr.setEncoding("utf8");
  child.stdout.on("data", (text) => { output += text; });
  child.stderr.on("data", (text) => { errors += text; });
  const exited = new Promise((resolveExit, reject) => {
    child.on("error", (error) => { spawnError = error; reject(error); });
    child.on("close", (code, signal) => { children.delete(child); resolveExit({ code, signal }); });
  });
  exited.catch(() => {}); // start reports spawn errors; retain the original exit promise.
  const deadline = Date.now() + 10_000;
  let port;
  while ((port = output.match(/^LISTEN (\d+)$/m)?.[1]) === undefined) {
    assert.ifError(spawnError);
    assert.ok(child.exitCode === null && child.signalCode === null, `server exited before listening: ${errors}`);
    assert.ok(Date.now() < deadline, `server did not listen: ${errors}`);
    await delay(20);
  }
  let pid = child.pid;
  if (traced) {
    const list = await readFile(`/proc/${child.pid}/task/${child.pid}/children`, "utf8");
    const ids = list.trim().split(/\s+/).map(Number);
    assert.equal(ids.length, 1, `expected one strace child: ${list}`);
    pid = ids[0];
  }
  return { child, pid, port: Number(port), exited, trace, errors: () => errors };
}

async function stop({ server, agent }) {
  await assert.rejects(http({ port: server.port, path: "/fail", agent }), /socket hang up|ECONNRESET/);
  const exit = await Promise.race([server.exited, delay(10_000).then(() => { throw new Error("server did not close after application failure"); })]);
  assert.equal(exit.signal, null, server.errors());
  assert.equal(exit.code, 1, server.errors());
  assert.match(server.errors(), /deliberate application failure/);
}

try {
  const build = spawnSync(compiler, ["build", "tests/build_programs/native_tail_server.uno", "--target", "posix", "--out", scratch],
    { cwd: repository, env: environment, encoding: "utf8", timeout: 180_000, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(build.error); assert.equal(build.status, 0, `${build.stdout}\n${build.stderr}`);
  const ir = await readFile(join(scratch, "native_tail_server.ll"), "utf8");
  const serve = [...ir.matchAll(/^define hidden tailcc %UnoVal @(own\.[^\n(]*_serve)\([^\n]+\n.*?^}\n/gms)];
  assert.ok(serve.length > 0, "actual package serve owning body absent");
  assert.match(serve[0][0], /musttail call tailcc/);
  const idle = await start({ mode: "idle", traced: true });
  const idleMemory = [await rss({ pid: idle.pid })];
  const deadline = Date.now() + 90_000;
  let calls = 0, position = 0, carry = "";
  const traceHandle = await open(idle.trace, "r");
  const buffer = Buffer.alloc(1024 * 1024);
  try {
    while (calls < 300_000) {
      assert.ok(Date.now() < deadline, "idle regression did not reach sufficient real poll calls");
      assert.equal(idle.child.exitCode, null, idle.errors());
      const { bytesRead } = await traceHandle.read({ buffer, offset: 0, length: buffer.length, position });
      if (bytesRead === 0) { await delay(250); idleMemory.push(await rss({ pid: idle.pid })); continue; }
      position += bytesRead;
      idleMemory.push(await rss({ pid: idle.pid }));
      const text = carry + buffer.toString("utf8", 0, bytesRead);
      calls += [...text.matchAll(/\bpoll\(/g)].length;
      carry = text.slice(-4);
    }
  } finally { await traceHandle.close(); }
  await stop({ server: idle, agent: false });
  assert.ok(calls >= 300_000, `only ${calls} idle calls, below regression requirement`);
  // Many samples: spreading them into Math.max/min exceeds the JS argument limit.
  const idleLow = idleMemory.reduce((low, value) => Math.min(low, value), Infinity);
  const idleHigh = idleMemory.reduce((high, value) => Math.max(high, value), -Infinity);
  assert.ok(idleHigh - idleLow < 16 * 1024, `idle RSS grew: ${idleLow}..${idleHigh} over ${idleMemory.length} samples`);
  console.log(`PASS real idle server ${calls} poll calls RSS KiB ${idleLow}..${idleHigh}`);
  const server = await start({ mode: "requests", traced: false });
  const agent = new Agent({ keepAlive: true, maxSockets: 1, maxFreeSockets: 1, keepAliveMsecs: 1000 });
  const memory = [];
  try {
    for (let count = 1; count <= 150_000; count++) {
      const response = await http({ port: server.port, path: "/n", agent });
      assert.equal(response.status, 200, server.errors());
      assert.equal(response.body, `request=${count}`, server.errors());
      if (count % 5000 === 0) memory.push(await rss({ pid: server.pid }));
    }
    await stop({ server, agent });
  } finally { agent.destroy(); }
  const persistentLow = memory.reduce((low, value) => Math.min(low, value), Infinity);
  const persistentHigh = memory.reduce((high, value) => Math.max(high, value), -Infinity);
  assert.ok(persistentHigh - persistentLow < 16 * 1024, `persistent server RSS grew: ${persistentLow}..${persistentHigh} over ${memory.length} samples`);
  console.log(`PASS real persistent server 150000 responses RSS KiB ${persistentLow}..${persistentHigh}`);
} finally {
  for (const child of children) {
    try { process.kill(-child.pid, "SIGKILL"); }
    catch (error) { if (error.code !== "ESRCH") throw error; }
  }
  await Promise.all([...children].map((child) => new Promise((resolveExit) => child.once("close", resolveExit))));
  await rm(scratch, { recursive: true, force: true });
}
