// Exercise the real installer, filesystem, compiler, native executable and
// emitted ESM. The supplied compiler must be built from the working source.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { cp, mkdir, mkdtemp, readFile, readlink, realpath, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

assert.ok(process.argv[2], "usage: node tests/installed-distribution.mjs <compiler>");
const compiler = resolve(process.argv[2]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-distribution-"));
const prefix = join(scratch, "prefix with spaces");
const app = join(scratch, "unrelated app");
const cleanEnvironment = { ...process.env };
delete cleanEnvironment.UNO_LIB;
const releaseOutput = run({ executable: compiler, args: ["version"], cwd: repository }).stdout.trim();
const release = /^uno (\S+) \(selfhost llvm\)$/.exec(releaseOutput)?.[1];
assert.ok(release, `invalid release output: ${releaseOutput}`);
let completed = false;

function run({ executable, args, cwd, env = cleanEnvironment, argv0 }) {
  const result = spawnSync(executable, args, {
    cwd, env, argv0, encoding: "utf8", timeout: 240_000, maxBuffer: 8 * 1024 * 1024,
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, `${executable} ${args.join(" ")} failed:\n${result.stdout}\n${result.stderr}`);
  return result;
}

function reject({ executable, args, env, diagnostic }) {
  const result = spawnSync(executable, args, {
    cwd: app, env, encoding: "utf8", timeout: 30_000, maxBuffer: 4 * 1024 * 1024,
  });
  assert.ifError(result.error);
  assert.equal(result.signal, null, "invalid configuration must not abort the compiler");
  assert.equal(result.status, 2, "invalid distribution must report a tool/configuration error");
  assert.match(`${result.stdout}\n${result.stderr}`, diagnostic);
}

try {
  await mkdir(join(app, "lib"), { recursive: true });
  await writeFile(join(app, "lib", "irrelevant.txt"), "The compiler must not guess this cwd library.\n");
  await writeFile(join(app, "main.uno"), 'import "uno:string"\nexport function main(): Int {\n  return if (string.concat(left: "external ", right: "project") == "external project") { produce 0 } else { produce 1 }\n}\n');
  await writeFile(join(app, "second.uno"), "export function main(): Int { return 0 }\n");
  await writeFile(join(app, "-leading-dash.uno"), "export function main(): Int { return 0 }\n");
  await writeFile(join(app, "invalid.uno"), "export function main(): Int { return missing }\n");
  await writeFile(join(app, "invalid-utf8.uno"), Buffer.from([0xff]));
  const installerOutput = join(scratch, "installer");
  run({ executable: compiler, args: ["build", "tools/install.uno", "--target", "posix", "--out", installerOutput], cwd: repository });
  const installer = join(installerOutput, "install");
  const installEnvironment = { ...cleanEnvironment, UNO_BIN: compiler };
  run({ executable: installer, args: [prefix], cwd: repository, env: installEnvironment });
  const installed = join(prefix, "bin", "uno");
  const firstTarget = await readlink(installed);
  const firstBinary = await realpath(installed);
  const library = resolve(dirname(firstBinary), "../lib");
  assert.equal(await readFile(join(library, ".uno-distribution-version"), "utf8"), `${release}\n`);
  assert.ok(firstBinary.startsWith(join(prefix, "lib", "uno", `${release}.`)));
  run({ executable: installed, args: ["check", "main.uno"], cwd: app, argv0: "/deliberately/wrong/argv-zero" });
  run({ executable: installed, args: ["check", "main.uno", "second.uno"], cwd: app, argv0: "/deliberately/wrong/argv-zero" });
  run({ executable: installed, args: ["check", "--", "-leading-dash.uno", "second.uno"], cwd: app, argv0: "/deliberately/wrong/argv-zero" });
  for (const [source, status, diagnostic] of [
    ["invalid.uno", 1, /error\[E0300\].*missing/s],
    ["absent.uno", 2, /cannot read.*absent\.uno/s],
    ["invalid-utf8.uno", 2, /(?:UTF-8|utf-8)/],
  ]) {
    const rejected = spawnSync(installed, ["check", source, "second.uno"], {
      cwd: app, env: cleanEnvironment, argv0: "/deliberately/wrong/argv-zero",
      encoding: "utf8", timeout: 30_000, maxBuffer: 4 * 1024 * 1024,
    });
    assert.ifError(rejected.error);
    assert.equal(rejected.status, status, `${source}: bounded check must preserve failure classification\n${rejected.stdout}\n${rejected.stderr}`);
    assert.match(rejected.stderr, diagnostic);
    assert.match(rejected.stdout, /second\.uno: ok/, "failure in one root must not suppress checking another root");
  }
  // The installed library and this checkout's are separate trees. Each keeps its
  // private modules private, and the checkout's laws are proved against the
  // installed library.
  const privateImport = spawnSync(installed, ["check", "src/corpus/check/fail/internal_file_import.uno"], {
    cwd: repository, env: cleanEnvironment, encoding: "utf8", timeout: 30_000, maxBuffer: 4 * 1024 * 1024,
  });
  assert.ifError(privateImport.error);
  assert.equal(privateImport.status, 1, "a file: import must not reach another tree's private modules");
  assert.match(privateImport.stderr, /error\[E0318\]/);
  run({ executable: installed, args: ["prove", "--entry", "src/main.uno", "--target", "posix", "--laws", "proofs/list.laws.uno", "--proofs", "proofs/list.proofs.uno"], cwd: repository });
  const pathEnvironment = { ...cleanEnvironment, PATH: `${join(prefix, "bin")}:${cleanEnvironment.PATH}` };
  run({ executable: "uno", args: ["check", "main.uno"], cwd: app, env: pathEnvironment });
  run({ executable: installed, args: ["build", "main.uno", "--target", "posix", "--out", "native"], cwd: app });
  run({ executable: join(app, "native", "main"), args: [], cwd: app });
  run({ executable: installed, args: ["build", "main.uno", "--target", "web", "--out", "web"], cwd: app });
  assert.equal(await (await import(pathToFileURL(join(app, "web", "main.mjs")).href)).main(), 0);
  run({ executable: installed, args: ["check", "main.uno"], cwd: app, env: { ...cleanEnvironment, UNO_LIB: relative(app, library) } });

  for (const [override, diagnostic] of [
    ["", /invalid Uno library root.*must not be empty/s],
    [join(scratch, "missing library"), /cannot resolve Uno library root/],
    [join(app, "lib"), /invalid Uno library tree.*required/s],
    [join(repository, "lib"), /missing Uno distribution marker/],
  ]) {
    reject({ executable: installed, args: ["check", "main.uno"], env: { ...cleanEnvironment, UNO_LIB: override }, diagnostic });
  }
  const marker = join(library, ".uno-distribution-version");
  await writeFile(marker, "wrong-release\n");
  reject({ executable: installed, args: ["check", "main.uno"], env: cleanEnvironment, diagnostic: /Uno library version mismatch/ });
  await rm(marker);
  reject({ executable: installed, args: ["check", "main.uno"], env: cleanEnvironment, diagnostic: /missing Uno distribution marker/ });
  await writeFile(marker, `${release}\n`);

  // A failed install leaves the previous public executable untouched.
  const failed = spawnSync(installer, [prefix], { cwd: repository, env: { ...cleanEnvironment, UNO_BIN: "/bin/echo" }, encoding: "utf8", timeout: 30_000 });
  assert.ifError(failed.error);
  assert.notEqual(failed.status, 0);
  assert.match(`${failed.stdout}\n${failed.stderr}`, /compiler release does not match/);
  assert.equal(await readlink(installed), firstTarget);

  run({ executable: installer, args: [prefix], cwd: repository, env: installEnvironment });
  assert.notEqual(await readlink(installed), firstTarget, "a reinstall must publish a new immutable generation");
  run({ executable: firstBinary, args: ["check", "main.uno"], cwd: app });
  const movedPrefix = join(scratch, "moved prefix");
  await cp(prefix, movedPrefix, { recursive: true, verbatimSymlinks: true });
  const movedCompiler = join(movedPrefix, "bin", "uno");
  run({ executable: movedCompiler, args: ["check", "main.uno"], cwd: app });
  const movedLibrary = resolve(dirname(await realpath(movedCompiler)), "../lib");
  await rm(join(movedLibrary, "std", "web"), { recursive: true });
  run({ executable: movedCompiler, args: ["build", "main.uno", "--target", "posix", "--out", "minimal-native"], cwd: app });
  run({ executable: join(app, "minimal-native", "main"), args: [], cwd: app });
  run({ executable: movedCompiler, args: ["build", "main.uno", "--target", "web", "--out", "minimal-web"], cwd: app });
  assert.equal(await (await import(pathToFileURL(join(app, "minimal-web", "main.mjs")).href)).main(), 0);
  process.stdout.write("installed distribution: external native/web execution, rejection, reinstall, relocation and optional browser library ok\n");
  completed = true;
} finally {
  if (completed) {
    await rm(scratch, { recursive: true, force: true });
  } else {
    process.stderr.write(`distribution test artifacts retained: ${scratch}\n`);
  }
}
