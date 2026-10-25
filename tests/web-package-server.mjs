// Exercises the real optional package over external TCP/HTTP transport. A
// working compiler and its explicit native target triple are required.
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { request } from "node:http";
import { connect } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const [compilerArgument, targetTriple] = process.argv.slice(2);
assert.ok(compilerArgument && targetTriple,
  "usage: node tests/web-package-server.mjs <compiler> <native-target-triple>");
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-web-package-"));
const executable = join(scratch, "web_package_server");
const children = new Set();
const logs = [];
let completed = false;

function http({ port, method, path, body = "", headers = {}, agent = false }) {
  return new Promise((resolveResponse, reject) => {
    const req = request({ hostname: "127.0.0.1", port, method, path, headers, agent }, (response) => {
      const chunks = [];
      response.on("data", (chunk) => chunks.push(chunk));
      response.on("error", reject);
      response.on("end", () => resolveResponse({
        status: response.statusCode, headers: response.headers,
        body: Buffer.concat(chunks),
      }));
    });
    req.on("error", reject);
    req.setTimeout(3000, () => req.destroy(new Error(`${method} ${path} timed out`)));
    req.end(body);
  });
}

function raw({ port, wire }) {
  return new Promise((resolveResponse, reject) => {
    const chunks = [];
    const socket = connect({ host: "127.0.0.1", port });
    socket.setTimeout(3000, () => socket.destroy(new Error("raw HTTP request timed out")));
    socket.on("connect", () => socket.write(wire));
    socket.on("data", (chunk) => chunks.push(chunk));
    socket.on("error", reject);
    socket.on("end", () => resolveResponse(Buffer.concat(chunks).toString("utf8")));
  });
}

async function start(mode) {
  const child = spawn(executable, [], {
    cwd: repository,
    env: { ...process.env, UNO_WEB_TEST_MODE: mode },
    stdio: ["ignore", "pipe", "pipe"],
  });
  children.add(child);
  const output = { stdout: "", stderr: "" };
  logs.push({ mode, output });
  child.stdout.setEncoding("utf8");
  child.stderr.setEncoding("utf8");
  child.stdout.on("data", (chunk) => { output.stdout += chunk; });
  child.stderr.on("data", (chunk) => { output.stderr += chunk; });
  const exited = new Promise((resolveExit, reject) => {
    child.on("error", reject);
    child.on("close", (code, signal) => {
      children.delete(child);
      resolveExit({ code, signal });
    });
  });
  const port = await new Promise((resolvePort, reject) => {
    const timer = setTimeout(() => reject(new Error(`server did not announce a port: ${JSON.stringify(output)}`)), 10_000);
    const listener = () => {
      const match = output.stdout.match(/^LISTEN (\d+)$/m);
      if (match) {
        clearTimeout(timer);
        child.stdout.off("data", listener);
        resolvePort(Number(match[1]));
      }
    };
    child.stdout.on("data", listener);
    child.on("error", (error) => { clearTimeout(timer); reject(error); });
    exited.then(({ code, signal }) => {
      clearTimeout(timer);
      reject(new Error(`server exited before listening (${code}, ${signal}): ${JSON.stringify(output)}`));
    }, reject);
  });
  return { port, output, exited };
}

async function finish({ server, code }) {
  let timer;
  const result = await Promise.race([
    server.exited,
    new Promise((_, reject) => {
      timer = setTimeout(() => reject(new Error(`server did not exit: ${JSON.stringify(server.output)}`)), 10_000);
    }),
  ]).finally(() => clearTimeout(timer));
  assert.equal(result.signal, null, JSON.stringify(server.output));
  assert.equal(result.code, code, JSON.stringify(server.output));
}

try {
  const build = spawnSync(resolve(compilerArgument), [
    "build", join(repository, "tests/build_programs/web_package_server.uno"),
    "--target", "posix", "--out", scratch,
  ], {
    cwd: repository,
    env: { ...process.env, UNO_TARGET_TRIPLE: targetTriple },
    encoding: "utf8", timeout: 120_000, maxBuffer: 4 * 1024 * 1024,
  });
  await Promise.all([
    writeFile(join(scratch, "build.stdout.log"), build.stdout ?? ""),
    writeFile(join(scratch, "build.stderr.log"), build.stderr ?? ""),
  ]);
  assert.ifError(build.error);
  assert.equal(build.status, 0, `native package build failed:\n${build.stdout}\n${build.stderr}`);

  const invalid = spawnSync(executable, [], {
    env: { ...process.env, UNO_WEB_TEST_MODE: "invalid-config" },
    encoding: "utf8", timeout: 10_000,
  });
  logs.push({ mode: "invalid-config", output: { stdout: invalid.stdout ?? "", stderr: invalid.stderr ?? "" } });
  assert.ifError(invalid.error);
  assert.notEqual(invalid.status, 0, "invalid resource configuration must fail");
  assert.match(invalid.stderr, /maximumResponseBytes must be positive/);
  assert.doesNotMatch(invalid.stdout, /LISTEN/);

  const server = await start("requests");
  const get = await http({ port: server.port, method: "GET", path: "/" });
  assert.equal(get.status, 200);
  assert.equal(get.body.toString(), "request=1");
  assert.equal(get.headers["content-type"], "text/plain; charset=utf-8");
  assert.equal(get.headers["x-application"], "uno-web-package");
  assert.equal(Number(get.headers["content-length"]), get.body.length);
  assert.equal(get.headers.date, "Thu, 01 Jan 1970 00:00:00 GMT");
  const head = await http({ port: server.port, method: "HEAD", path: "/" });
  assert.equal(head.status, 200);
  assert.equal(head.body.length, 0);
  assert.equal(head.headers["content-length"], get.headers["content-length"]);
  assert.equal(head.headers["content-type"], get.headers["content-type"]);

  const malformed = await raw({ port: server.port,
    wire: "GET / HTTP/1.1\r\nContent-Length: 0\r\nContent-Length: 0\r\n\r\n" });
  assert.match(malformed, /^HTTP\/1\.1 400 Bad Request\r\n/);
  assert.match(malformed, /Connection: close\r\n/);
  assert.match(malformed, /\r\n\r\nBad Request\n$/);
  const missingHost = await raw({ port: server.port, wire: "GET / HTTP/1.1\r\n\r\n" });
  assert.match(missingHost, /^HTTP\/1\.1 400 Bad Request/);
  const streaming = await raw({ port: server.port,
    wire: "POST / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n" });
  assert.match(streaming, /^HTTP\/1\.1 413 Content Too Large/);
  assert.match(streaming, /Connection: close\r\n/);
  const oversized = await raw({ port: server.port,
    wire: "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 1048577\r\n\r\n" });
  assert.match(oversized, /^HTTP\/1\.1 413 Content Too Large/);
  const after = await http({ port: server.port, method: "GET", path: "/after" });
  assert.equal(after.body.toString(), "request=2", "HEAD and rejected requests must preserve application state");
  await finish({ server, code: 0 });
  assert.match(server.output.stdout, /^FINISHED 2$/m);
  assert.match(server.output.stderr, /connection=.*malformed HTTP request/);
  assert.match(server.output.stderr, /connection=.*method=.*path=.*unsupported streaming body/);

  const failure = await start("failure");
  await assert.rejects(http({ port: failure.port, method: "GET", path: "/fail" }),
    /socket hang up|ECONNRESET/, "application failures must not become successful HTTP responses");
  await finish({ server: failure, code: 1 });
  assert.match(failure.output.stderr, /web.handle.*connection=.*path=.*\/fail.*deliberate application failure/);

  const limited = await start("response-limit");
  await assert.rejects(http({ port: limited.port, method: "HEAD", path: "/large" }),
    /socket hang up|ECONNRESET/, "HEAD must still enforce the GET representation bound");
  await finish({ server: limited, code: 1 });
  assert.match(limited.output.stderr, /web.response.*connection=.*\/large.*exceeds maximumResponseBytes/);
  completed = true;
  process.stdout.write("native web package: real transport, state transitions, HEAD and failure outcomes ok\n");
} finally {
  await Promise.all([...children].map((child) => new Promise((resolveClose) => {
    child.once("close", resolveClose);
    child.kill("SIGKILL");
  })));
  if (completed) {
    await rm(scratch, { recursive: true, force: true });
  } else {
    await Promise.all(logs.flatMap(({ mode, output }) => [
      writeFile(join(scratch, `${mode}.stdout.log`), output.stdout),
      writeFile(join(scratch, `${mode}.stderr.log`), output.stderr),
    ]));
    process.stderr.write(`native web package diagnostics retained: ${scratch}\n`);
  }
}
