// `uno fmt` filesystem contract (DECISIONS R-M3-4 / R-M3-11 / R-M3-12): inputs
// must be unshared regular files opened without blocking or following links;
// replacement is an atomic rename that preserves the mode; rejection leaves
// every link, mode and byte untouched. Real production CLI on a real filesystem.
//
// Not claimed: POSIX rename cannot compare-and-swap, so an uncooperative writer
// after the final completed source check can still win the interval to rename.
// Ownership, ACLs, xattrs and flags are excluded by DECISIONS R-M3-12.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmod, link, lstat, mkdir, mkdtemp, readdir, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

assert.equal(process.argv.length, 4, "usage: node tests/formatter-filesystem.mjs <uno> <library>");
const compiler = resolve(process.argv[2]);
const library = resolve(process.argv[3]);
const scratch = await mkdtemp(join(tmpdir(), "uno-formatter-filesystem-"));
const environment = { ...process.env, UNO_LIB: library, UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184" };

const unformatted = "export   function main(): Int {   return 0 }\n";
const formatted = "export function main(): Int {\n  return 0\n}\n";

function fmt({ args, timeout }) {
  const result = spawnSync(compiler, ["fmt", ...args], { cwd: scratch, env: environment, encoding: "utf8", timeout, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.signal, null, `terminated by ${result.signal}: fmt ${args.join(" ")}`);
  return result;
}

async function directory(name) {
  const path = join(scratch, name);
  await mkdir(path);
  return path;
}

async function temporaries(path) {
  return (await readdir(path)).filter((entry) => entry.startsWith(".uno-write-"));
}

try {
  // Shared identity: refused by write and check mode alike; every link keeps its bytes.
  for (const mode of [[], ["--check"]]) {
    const dir = await directory(`hardlink${mode.length}`);
    await writeFile(join(dir, "a.uno"), unformatted);
    await link(join(dir, "a.uno"), join(dir, "b.uno"));
    const result = fmt({ args: [...mode, join(dir, "a.uno")], timeout: 60_000 });
    assert.equal(result.status, 2, `hardlink ${mode}: ${result.stdout}${result.stderr}`);
    assert.match(result.stderr, /cannot format .*a\.uno: file has 2 hard links; refusing to break shared file identity/);
    assert.equal(result.stdout, "", "no formatted/needs-formatting record");
    assert.equal(await readFile(join(dir, "a.uno"), "utf8"), unformatted);
    assert.equal(await readFile(join(dir, "b.uno"), "utf8"), unformatted);
    assert.equal((await lstat(join(dir, "a.uno"))).nlink, 2);
    assert.deepEqual(await temporaries(dir), []);
  }

  // Writerless FIFO: metadata is checked on the opened descriptor, never by blocking.
  for (const mode of [[], ["--check"]]) {
    const dir = await directory(`fifo${mode.length}`);
    const fifo = join(dir, "pipe.uno");
    assert.equal(spawnSync("mkfifo", [fifo]).status, 0);
    const started = Date.now();
    const result = fmt({ args: [...mode, fifo], timeout: 5_000 });
    assert.ok(Date.now() - started < 5_000);
    assert.equal(result.status, 2, `fifo ${mode}: ${result.stdout}${result.stderr}`);
    assert.match(result.stderr, /cannot format .*pipe\.uno: .*regular file/);
    assert.equal(result.stdout, "");
    assert.ok((await lstat(fifo)).isFIFO());
  }

  // Symlink and directory inputs are refused without touching the target.
  {
    const dir = await directory("kinds");
    await writeFile(join(dir, "target.uno"), unformatted);
    await symlink("target.uno", join(dir, "alias.uno"));
    await mkdir(join(dir, "folder.uno"));
    for (const mode of [[], ["--check"]]) {
      for (const input of ["alias.uno", "folder.uno"]) {
        const result = fmt({ args: [...mode, join(dir, input)], timeout: 60_000 });
        assert.equal(result.status, 2, `${input} ${mode}: ${result.stdout}${result.stderr}`);
        assert.match(result.stderr, /cannot format /);
        assert.equal(result.stdout, "");
      }
    }
    assert.equal(await readFile(join(dir, "target.uno"), "utf8"), unformatted);
    assert.ok((await lstat(join(dir, "alias.uno"))).isSymbolicLink());
    assert.deepEqual(await temporaries(dir), []);
  }

  // Success replaces atomically, keeps the exact permission bits, and leaves no temporary.
  {
    const dir = await directory("replace");
    const file = join(dir, "app.uno");
    await writeFile(file, unformatted);
    await chmod(file, 0o640);
    const before = (await lstat(file)).ino;
    const check = fmt({ args: ["--check", file], timeout: 60_000 });
    assert.equal(check.status, 1);
    assert.match(check.stderr, /needs formatting/);
    assert.equal(await readFile(file, "utf8"), unformatted, "--check never writes");
    const result = fmt({ args: [file], timeout: 60_000 });
    assert.equal(result.status, 0, `${result.stdout}${result.stderr}`);
    assert.equal(await readFile(file, "utf8"), formatted);
    const after = await lstat(file);
    assert.equal(after.mode & 0o7777, 0o640);
    assert.equal(after.nlink, 1);
    assert.notEqual(after.ino, before, "replacement is a rename, not an in-place truncation");
    assert.deepEqual(await temporaries(dir), []);
    assert.equal(fmt({ args: ["--check", file], timeout: 60_000 }).status, 0);
  }

  // A file with diagnostics is never replaced and keeps its mode.
  {
    const dir = await directory("invalid");
    const file = join(dir, "bad.uno");
    await writeFile(file, "export function main(): Int { return }\n");
    await chmod(file, 0o600);
    const before = await lstat(file);
    const result = fmt({ args: [file], timeout: 60_000 });
    assert.equal(result.status, 1, `${result.stdout}${result.stderr}`);
    assert.equal(await readFile(file, "utf8"), "export function main(): Int { return }\n");
    assert.equal((await lstat(file)).mode & 0o7777, 0o600);
    assert.equal((await lstat(file)).ino, before.ino);
    assert.deepEqual(await readdir(dir), ["bad.uno"], "diagnostics create no artifacts");
  }

  // Permissions are applied after writing: writes may clear set-ID bits.
  {
    const dir = await directory("special-permissions");
    const file = join(dir, "app.uno");
    await writeFile(file, unformatted);
    await chmod(file, 0o4640);
    const before = await lstat(file);
    assert.equal(before.mode & 0o7777, 0o4640, "filesystem must support this permission contract");
    const result = fmt({ args: [file], timeout: 60_000 });
    assert.equal(result.status, 0, `${result.stdout}${result.stderr}`);
    assert.equal((await lstat(file)).mode & 0o7777, before.mode & 0o7777);
    assert.equal(await readFile(file, "utf8"), formatted);
    assert.deepEqual(await temporaries(dir), []);
  }

  // Invalid UTF-8 never reaches formatting or creates a replacement.
  for (const mode of [[], ["--check"]]) {
    const dir = await directory(`invalid-utf8${mode.length}`);
    const file = join(dir, "bad.uno");
    const contents = Buffer.from([0xff, 0x0a]);
    await writeFile(file, contents);
    await chmod(file, 0o640);
    const before = await lstat(file);
    const result = fmt({ args: [...mode, file], timeout: 60_000 });
    assert.equal(result.status, 2, `${result.stdout}${result.stderr}`);
    assert.match(result.stderr, /UTF-8/);
    assert.equal(result.stdout, "");
    assert.deepEqual(await readFile(file), contents);
    const after = await lstat(file);
    assert.equal(after.mode, before.mode);
    assert.equal(after.ino, before.ino);
    assert.deepEqual(await readdir(dir), ["bad.uno"]);
  }

  // A replacement that cannot be created fails closed: exit 2, bytes and mode intact.
  if (process.getuid() !== 0) {
    const dir = await directory("readonly");
    const file = join(dir, "app.uno");
    await writeFile(file, unformatted);
    await chmod(file, 0o640);
    await chmod(dir, 0o555);
    try {
      const result = fmt({ args: [file], timeout: 60_000 });
      assert.equal(result.status, 2, `${result.stdout}${result.stderr}`);
      assert.match(result.stderr, /cannot format /);
      assert.equal(result.stdout, "");
    } finally {
      await chmod(dir, 0o755);
    }
    assert.equal(await readFile(file, "utf8"), unformatted);
    assert.equal((await lstat(file)).mode & 0o7777, 0o640);
    assert.deepEqual(await temporaries(dir), []);
  }

  console.log("PASS formatter filesystem: shared/non-regular inputs refused; atomic mode-preserving replacement");
} finally {
  await rm(scratch, { recursive: true, force: true });
}
