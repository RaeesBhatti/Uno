// Exercise the real compiler/emitted module and real Fetch against a loopback
// server. The production library is copied, never installed or modified in place.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { cp, mkdtemp, rm } from "node:fs/promises";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { fetch as fetchHttp, getHeader, requestMethod } from "../lib/std/web/net/http_client_shim.mjs";
import { isCtor, isErr, isOk, isNone, isSome, isList, list, Some, None } from "../lib/runtime/uno_runtime.mjs";

assert.equal(process.argv.length, 4, "usage: node tests/web-http-client.mjs <uno> <compiler-library>");
const compiler = resolve(process.argv[2]);
const compilerLibrary = resolve(process.argv[3]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-web-http-client-"));
const library = join(scratch, "lib");
const environment = { ...process.env, UNO_LIB: library, UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184" };
const received = [];
const server = createServer(async (request, response) => {
  const chunks = [];
  for await (const chunk of request) chunks.push(chunk);
  received.push({ method: request.method, headers: request.headers, rawHeaders: request.rawHeaders, body: Buffer.concat(chunks).toString("utf8") });
  response.writeHead(Number(request.url.slice(1)) || 201, { "x-result": ["first", "second"], "content-type": "text/plain" });
  response.end("transport body");
});

function compile({ arguments: args }) {
  const result = spawnSync(compiler, args, { cwd: repository, env: environment, encoding: "utf8", timeout: 120_000, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.signal, null, `compiler signal ${result.signal}`);
  return result;
}

try {
  await cp(join(repository, "lib"), library, { recursive: true });
  // The example clients import packages, which resolve beside the library.
  await cp(join(repository, "packages/web"), join(scratch, "packages/web"), { recursive: true });
  await cp(join(compilerLibrary, ".uno-distribution-version"), join(library, ".uno-distribution-version"));
  await new Promise((resolveListen, reject) => { server.once("error", reject); server.listen(0, "127.0.0.1", resolveListen); });
  const url = `http://127.0.0.1:${server.address().port}`;
  const response = await fetchHttp("POST", url + "/201", list([
    { name: "X-Repeat", value: "one" },
    { name: "X-Repeat", value: "two" },
    { name: "x-repeat", value: "three" },
    { name: "__proto__", value: "ordinary-header" },
  ]), Some("actual request"));
  assert.ok(isOk(response));
  assert.equal(received[0].headers["x-repeat"], "one, two, three", "Fetch must receive every case-insensitive duplicate in order");
  const prototypeHeader = getHeader(list([{ name: "__proto__", value: "ordinary-header" }]), "__proto__");
  assert.ok(isOk(prototypeHeader) && isSome(prototypeHeader.value));
  assert.equal(prototypeHeader.value.value, "ordinary-header");
  assert.equal(received[0].body, "actual request");
  console.log("real Fetch transport: duplicate headers preserved; native Headers lookup accepts prototype names");

  const beforeInvalidBody = received.length;
  const savedError = console.error;
  console.error = () => {};
  try {
    for (const method of ["GET", "HEAD"]) {
      const result = await fetchHttp(method, url + "/200", list([]), Some("caller payload"));
      assert.ok(isErr(result), `${method} must reject a caller payload instead of dropping it`);
    }
    assert.equal(received.length, beforeInvalidBody, "invalid bodies must be rejected before the server receives a request");
  } finally {
    console.error = savedError;
  }

  for (const kind of ["request", "response"]) {
    const invalid = compile({ arguments: ["check", join(repository, `tests/fixtures/web_http_${kind}_forge.uno`)] });
    assert.equal(invalid.status, 1, `forged ${kind} constructor must be rejected:\n${invalid.stdout}\n${invalid.stderr}`);
    assert.match(invalid.stdout + invalid.stderr, /constructor `(?:GetRequest|Response)` has private fields and is private/);
  }
  console.log("production compiler: forged Request and Response constructors rejected");

  const output = join(scratch, "emitted");
  const built = compile({ arguments: ["build", join(repository, "tests/build_programs/web_http_client.uno"), "--target", "web", "--out", output] });
  assert.equal(built.status, 0, built.stdout + built.stderr);
  const emitted = await import(pathToFileURL(join(output, "web_http_client.mjs")).href);
  for (const status of [200, 201, 204, 299, 300, 400, 500]) {
    const result = await emitted.send(url + `/${status}`);
    assert.ok(isOk(result), `HTTP ${status} must return a response`);
    const response = result.value;
    assert.ok(isCtor(response, "Response"));
    assert.ok(isList(response.headers));
    assert.equal(Object.hasOwn(response, "ok"), false, "success must be derived from status");
    assert.equal(Object.hasOwn(response, "headersRaw"), false, "only one header representation may be stored");
    const report = emitted.report(response);
    assert.ok(isOk(report));
    assert.equal(report.value.status, status);
    assert.ok(isCtor(report.value.outcome, status >= 200 && status < 300 ? "Succeeded" : "Failed"));
    assert.equal(report.value.body, status === 204 ? "" : "transport body");
    assert.ok(isSome(report.value.header));
    assert.equal(report.value.header.value, "first, second");
    assert.equal(received.at(-1).headers["x-repeat"], "one, two, three");
    assert.equal(received.at(-1).body, "emitted request");
  }
  for (const [send, method] of [[emitted.sendGet, "GET"], [emitted.sendHead, "HEAD"]]) {
    const result = await send(url + "/200");
    assert.ok(isOk(result));
    assert.equal(received.at(-1).method, method);
    assert.equal(received.at(-1).body, "");
    if (method === "HEAD") assert.equal(result.value.body, "");
  }
  const missing = emitted.lookup(list([]), "x-missing");
  assert.ok(isOk(missing) && isNone(missing.value));
  const repeated = emitted.lookup(list([{ name: "X-Repeat", value: "one" }, { name: "x-repeat", value: "two" }]), "X-REPEAT");
  assert.ok(isOk(repeated) && isSome(repeated.value));
  assert.equal(repeated.value.value, "one, two");

  const normalization = [["dElEtE", "DELETE"], ["gEt", "GET"], ["hEaD", "HEAD"], ["oPtIoNs", "OPTIONS"], ["pOsT", "POST"], ["pUt", "PUT"], ["pAtCh", "pAtCh"], ["CHICKEN", "CHICKEN"], ["eGg", "eGg"]];
  for (const [input, expected] of normalization) {
    const normalized = requestMethod(input, url + "/200");
    assert.ok(isOk(normalized));
    assert.equal(normalized.value, expected);
    const made = emitted.make(url + "/200", input, "");
    assert.ok(isOk(made));
    if (expected === "GET" || expected === "HEAD") {
      assert.equal(Object.hasOwn(made.value, "body"), false, "bodyless requests have no body field");
    } else {
      assert.equal(made.value.method.name, expected, "bodied method casing must agree with Fetch normalization");
    }
  }

  const failures = [];
  const originalError = console.error;
  console.error = (...parts) => failures.push(parts.join(" "));
  try {
    const sent = received.length;
    for (const result of [
      emitted.lookup(list([]), "invalid header name"),
      emitted.lookup(list([{ name: "x-bad", value: "first\nsecond" }]), "x-bad"),
      await emitted.sendInvalidHeader(url + "/200"),
      await emitted.send(""),
      await emitted.send("invalid URL"),
      await fetchHttp("GET", url + "/200", {}, None),
      await fetchHttp("GET", url + "/200", list([{ name: "x-bad" }]), None),
    ]) {
      assert.ok(isErr(result));
      assert.ok(isCtor(result.value, "HttpClientError"));
      assert.match(result.value.message, /^http_client\.(request|fetch|getHeader): /);
    }
    assert.equal(received.length, sent, "invalid inputs must fail before transmission");
    assert.equal(failures.length, 7, "every rejected boundary input must log actionable context");
    for (const result of [
      emitted.makeGet(url + "/200", "caller payload"),
      emitted.makeHead(url + "/200", "caller payload"),
      emitted.make(url + "/200", "get", "caller payload"),
      emitted.make(url + "/200", "hEaD", "caller payload"),
      ...["", "bad method", "poſt", "cOnNeCt", "TRACE", "track"].map((method) => emitted.make(url + "/200", method, "")),
      await fetchHttp("GET", url + "/200", list([]), Some("")),
      await fetchHttp("HEAD", url + "/200", list([]), Some("caller payload")),
    ]) {
      assert.ok(isErr(result));
      // Constructor identity is a runtime symbol now; `isCtor` is its public test.
      assert.ok(isCtor(result.value, "HttpClientError"));
    }
    assert.equal(received.length, sent, "construction/body errors must not reach Fetch transport");
    assert.equal(failures.length, 19, "method/body errors must return and log explicit failures");
  } finally {
    console.error = originalError;
  }
  console.log("emitted HTTP module: seven status boundaries, GET/HEAD bodies, canonical lookup, nineteen logged rejections and nine canonical/custom method vectors");

  for (const example of ["commerce", "dashboard"]) {
    const built = compile({ arguments: ["build", join(repository, `examples/${example}/client.uno`), "--target", "web", "--out", join(scratch, example)] });
    assert.equal(built.status, 0, `${example} client:\n${built.stdout}\n${built.stderr}`);
  }
  console.log("commerce and dashboard: browser clients emit successfully");
} finally {
  server.closeAllConnections();
  await new Promise((resolveClose) => server.close(resolveClose));
  await rm(scratch, { recursive: true, force: true });
}
