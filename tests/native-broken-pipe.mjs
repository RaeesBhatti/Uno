// Exercise actual native startup, stream/reactor writes, TCP, and inherited stdio.
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { once } from "node:events";
import { mkdtemp, rm } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 3, "usage: node tests/native-broken-pipe.mjs <compiler>");
const compiler = resolve(process.argv[2]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-native-broken-pipe-"));
let server;
const peers = new Set();

function build({ name }) {
  const output = join(scratch, name);
  const built = spawnSync(compiler, ["build", join(repository, "tests/posix_programs", `${name}.uno`), "--target", "posix", "--out", output], {
    cwd: repository, encoding: "utf8", timeout: 180_000, maxBuffer: 8 * 1024 * 1024,
  });
  assert.ifError(built.error);
  assert.equal(built.signal, null, `${name} compiler terminated: ${built.signal}\n${built.stderr}`);
  assert.equal(built.status, 0, `${name} build failed:\n${built.stdout}\n${built.stderr}`);
  return join(output, name);
}

async function run({ executable, env, closeStdout }) {
  const child = spawn(executable, [], { cwd: scratch, env, stdio: ["pipe", "pipe", "pipe"] });
  let stderr = "";
  child.stderr.setEncoding("utf8");
  child.stderr.on("data", (chunk) => { stderr += chunk; });
  const completed = once(child, "close");
  const deadline = setTimeout(() => child.kill("SIGKILL"), 10_000);
  try {
    if (closeStdout) {
      const stdoutClosed = once(child.stdout, "close");
      child.stdout.destroy();
      await stdoutClosed;
      child.stdin.end("x");
    } else {
      child.stdout.resume();
      child.stdin.end();
    }
    const [code, signal] = await completed;
    assert.equal(signal, null, `${executable} terminated by ${signal}: ${stderr}`);
    assert.equal(code, 0, `${executable} exited ${code}: ${stderr}`);
  } finally {
    clearTimeout(deadline);
    if (child.exitCode === null && child.signalCode === null) {
      child.kill("SIGKILL");
      await completed;
    }
  }
}

try {
  const pipe = build({ name: "broken_pipe" });
  const stdio = build({ name: "broken_pipe_stdio" });
  const socket = build({ name: "broken_pipe_socket" });
  await run({ executable: pipe, env: process.env, closeStdout: false });
  process.stdout.write("PASS closed pipe: structured EPIPE from stream and reactor channel writes\n");
  await run({ executable: stdio, env: process.env, closeStdout: true });
  process.stdout.write("PASS inherited stdout: EPIPE without SIGPIPE termination\n");
  server = createServer((peer) => {
    peers.add(peer);
    peer.on("error", (error) => {
      assert.equal(error.code, "ECONNRESET", `unexpected fixture peer failure: ${error}`);
    });
    peer.on("close", () => peers.delete(peer));
    peer.end();
    peer.on("finish", () => peer.destroy());
  });
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const address = server.address();
  assert.ok(address && typeof address === "object");
  await run({ executable: socket, env: { ...process.env, UNO_BROKEN_PIPE_PORT: String(address.port) }, closeStdout: false });
  process.stdout.write("PASS closed TCP peer: structured EPIPE from managed socket sends\n");
} finally {
  for (const peer of peers) peer.destroy();
  if (server?.listening) await new Promise((resolveClose, rejectClose) => server.close((error) => error ? rejectClose(error) : resolveClose()));
  await rm(scratch, { recursive: true, force: true });
}
