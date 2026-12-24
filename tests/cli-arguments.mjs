// Command-line arguments are a typed boundary: unknown, malformed, empty and
// duplicate options must exit 2 with an actionable message before any source or
// artifact is written, never selecting another meaning. Real production CLI.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { lstat, mkdtemp, mkdir, readdir, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

assert.equal(process.argv.length, 4, "usage: node tests/cli-arguments.mjs <uno> <library>");
const compiler = resolve(process.argv[2]);
const library = resolve(process.argv[3]);
const scratch = await mkdtemp(join(tmpdir(), "uno-cli-arguments-"));
const environment = { ...process.env, UNO_LIB: library, UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184" };

function run({ args, cwd, env = environment }) {
  const result = spawnSync(compiler, args, { cwd, env, encoding: "utf8", timeout: 180_000, maxBuffer: 8 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.signal, null, `terminated by ${result.signal}: ${args.join(" ")}`);
  return result;
}

const valid = "export function main(): Int { return 0 }\n";
const unformatted = "export   function main(): Int {   return 0 }\n";

// Every rejection must leave the working directory byte-for-byte unchanged.
async function snapshot(directory) {
  const entries = await readdir(directory, { recursive: true });
  return Promise.all(entries.sort().map(async (name) => {
    const path = join(directory, name);
    const kind = await lstat(path);
    if (kind.isDirectory()) return [name, { kind: "directory" }];
    assert.ok(kind.isFile(), `unexpected artifact type: ${path}`);
    return [name, await readFile(path)];
  }));
}

async function reject({ name, args, message }) {
  const cwd = await mkdtemp(join(scratch, "case-"));
  await writeFile(join(cwd, "app.uno"), unformatted);
  const before = await snapshot(cwd);
  const result = run({ args, cwd });
  assert.equal(result.status, 2, `${name}: expected exit 2, got ${result.status}\n${result.stdout}\n${result.stderr}`);
  assert.match(result.stderr, message, `${name}: diagnostic must name the problem\n${result.stderr}`);
  assert.deepEqual(await snapshot(cwd), before, `${name}: rejected arguments must not write anything`);
}

try {
  await reject({ name: "build unknown option", args: ["build", "app.uno", "--bogus"], message: /unknown build option `--bogus`/ });
  await reject({ name: "build unknown short", args: ["build", "app.uno", "-x"], message: /unknown build option `-x`/ });
  await reject({ name: "build --out missing value", args: ["build", "app.uno", "--out"], message: /missing value for `--out`/ });
  await reject({ name: "build --out empty", args: ["build", "app.uno", "--out", ""], message: /empty value for `--out`/ });
  await reject({ name: "build duplicate --out", args: ["build", "app.uno", "--out", "a", "--out", "b"], message: /duplicate `--out`/ });
  await reject({ name: "build --target missing value", args: ["build", "app.uno", "--target"], message: /missing value for `--target`/ });
  await reject({ name: "build --target unknown", args: ["build", "app.uno", "--target", "wasm"], message: /unknown build target `wasm`/ });
  await reject({ name: "build duplicate --target", args: ["build", "app.uno", "--target", "web", "--target", "web"], message: /duplicate `--target`/ });
  await reject({ name: "build multiple sources", args: ["build", "app.uno", "other.uno", "--out", "o"], message: /build takes exactly one source/ });
  await reject({ name: "build no source", args: ["build", "--out", "o"], message: /missing source/ });
  await reject({ name: "build empty source", args: ["build", ""], message: /empty source path/ });
  await reject({ name: "build option swallows --", args: ["build", "app.uno", "--out", "--"], message: /missing value for `--out`/ });
  await reject({ name: "fmt unknown option", args: ["fmt", "--bogus", "app.uno"], message: /unknown fmt option `--bogus`/ });
  await reject({ name: "fmt rejects --target", args: ["fmt", "app.uno", "--target", "web"], message: /unknown fmt option `--target`/ });
  await reject({ name: "fmt rejects --out", args: ["fmt", "--out", "x", "app.uno"], message: /unknown fmt option `--out`/ });
  await reject({ name: "fmt duplicate --check", args: ["fmt", "--check", "--check", "app.uno"], message: /duplicate `--check`/ });
  await reject({ name: "fmt no source", args: ["fmt", "--check"], message: /missing source/ });
  await reject({ name: "fmt empty source", args: ["fmt", ""], message: /empty source path/ });
  await reject({ name: "check unknown option", args: ["check", "--bogus", "app.uno"], message: /unknown check option `--bogus`/ });
  await reject({ name: "check no source", args: ["check"], message: /missing source/ });
  await reject({ name: "check empty source", args: ["check", ""], message: /empty source path/ });
  await reject({ name: "run unknown option", args: ["run", "--bogus", "app.uno"], message: /unknown run option `--bogus`/ });
  await reject({ name: "run no source", args: ["run"], message: /missing source/ });
  await reject({ name: "run empty source", args: ["run", ""], message: /empty source path/ });

  // An argument that is not UTF-8 is never decoded into another file's name.
  for (const command of ["check", "fmt", "build", "run", "test"]) {
    const cwd = await mkdtemp(join(scratch, "not-utf8-"));
    await writeFile(join(cwd, "bad-\u{fffd}.uno"), unformatted);
    if (process.platform === "linux") await writeFile(Buffer.concat([Buffer.from(join(cwd, "bad-")), Buffer.of(0xff), Buffer.from(".uno")]), unformatted);
    const files = () => readdir(cwd, { encoding: "buffer" }).then((names) => Promise.all(names
      .sort(Buffer.compare)
      .map(async (name) => [name.toString("hex"), await readFile(Buffer.concat([Buffer.from(cwd + "/"), name]), "utf8")])));
    const before = await files();
    // Node encodes arguments as UTF-8, so the shell makes the byte.
    const result = spawnSync("sh", ["-c", 'exec "$1" "$2" "$(printf "bad-\\377.uno")"', "sh", compiler, command], { cwd, env: environment, encoding: "utf8", timeout: 180_000 });
    assert.equal(result.status, 2, `${command}: ${result.stdout}\n${result.stderr}`);
    assert.equal(result.stdout, "", `${command} must not report success`);
    assert.match(result.stderr, /argument 2 is not valid UTF-8/);
    assert.deepEqual(await files(), before, `${command} must not touch any file`);
  }

  // Two values that are not UTF-8 must not share one build-cache key either.
  const localized = await mkdtemp(join(scratch, "not-utf8-variable-"));
  await writeFile(join(localized, "app.uno"), valid);
  const inherited = spawnSync("sh", ["-c", 'LANG="$(printf "\\377")" exec "$1" run app.uno', "sh", compiler], { cwd: localized, env: environment, encoding: "utf8", timeout: 180_000 });
  assert.equal(inherited.status, 2, inherited.stderr);
  assert.match(inherited.stderr, /environment variable LANG is not valid UTF-8/);

  // Omission defaults are explicit and documented: native target, `dist` output.
  const defaults = await mkdtemp(join(scratch, "defaults-"));
  await writeFile(join(defaults, "app.uno"), valid);
  const built = run({ args: ["build", "app.uno"], cwd: defaults });
  assert.equal(built.status, 0, `${built.stdout}\n${built.stderr}`);
  assert.ok((await readdir(join(defaults, "dist"))).includes("app.ll"), "omitted --out/--target builds native into dist");

  // `--` ends options so source names may begin with a dash.
  const dashed = await mkdtemp(join(scratch, "dashed-"));
  await writeFile(join(dashed, "-app.uno"), unformatted);
  const formatted = run({ args: ["fmt", "--", "-app.uno"], cwd: dashed });
  assert.equal(formatted.status, 0, `${formatted.stdout}\n${formatted.stderr}`);
  assert.equal(await readFile(join(dashed, "-app.uno"), "utf8"), "export function main(): Int {\n  return 0\n}\n");
  assert.equal(run({ args: ["check", "--", "-app.uno"], cwd: dashed }).status, 0);
  assert.equal(run({ args: ["build", "--out", "o", "--", "-app.uno"], cwd: dashed }).status, 0);

  // Program arguments after the run source belong to the program, flags included.
  const program = await mkdtemp(join(scratch, "program-"));
  await writeFile(join(program, "app.uno"), [
    'import "uno:list"',
    'import "posix:env"',
    "export function main(): Int {",
    "  return match env.args(unused: 0) { Ok(arguments) => match list.length(of: arguments) { Ok(count) => count, Err(_) => 99 }, Err(_) => 98 }",
    "}",
    "",
  ].join("\n"));
  assert.equal(run({ args: ["run", "app.uno", "--out", "x", "--"], cwd: program }).status, 4, "argv0 plus three program arguments");
  await writeFile(join(program, "-p.uno"), await readFile(join(program, "app.uno")));
  assert.equal(run({ args: ["run", "--", "-p.uno", "--bogus"], cwd: program }).status, 2, "argv0 plus one program argument");

  // Setup transport failures are tool errors, never language invariant panics.
  const unavailable = await mkdtemp(join(scratch, "unavailable-tools-"));
  await writeFile(join(unavailable, "app.uno"), valid);
  const beforeUnavailable = await snapshot(unavailable);
  const missingTemporaryTool = run({ args: ["run", "app.uno"], cwd: unavailable,
    env: { ...environment, PATH: "" } });
  assert.equal(missingTemporaryTool.status, 2, missingTemporaryTool.stderr);
  // R-RUN-CACHE: the first setup tool `uno run` needs creates the cache root.
  assert.match(missingTemporaryTool.stderr, /run cache: .*mkdir/);
  assert.doesNotMatch(missingTemporaryTool.stderr, /uno panic:/);
  assert.deepEqual(await snapshot(unavailable), beforeUnavailable);
  // Isolate a genuine external command which reports a filesystem failure.
  const tools = await mkdtemp(join(scratch, "failing-mkdir-"));
  await writeFile(join(tools, "mkdir"), "#!/bin/sh\nprintf '%s\\n' 'mkdir: creation refused' >&2\nexit 73\n", { mode: 0o755 });
  const failedTemporaryTool = run({ args: ["run", "app.uno"], cwd: unavailable,
    env: { ...environment, PATH: tools } });
  assert.equal(failedTemporaryTool.status, 2, failedTemporaryTool.stderr);
  assert.match(failedTemporaryTool.stderr, /mkdir failed:.*Exited/);
  assert.match(failedTemporaryTool.stderr, /creation refused/);
  assert.doesNotMatch(failedTemporaryTool.stderr, /uno panic:/);
  assert.deepEqual(await snapshot(unavailable), beforeUnavailable);

  console.log("PASS production CLI arguments: malformed/unknown/duplicate options exit 2 without writes");
} finally {
  await rm(scratch, { recursive: true, force: true });
}
