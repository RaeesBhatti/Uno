// Exercise production public graph/overlay APIs and real runtime permissions.
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { chmod, cp, mkdir, mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 5, "usage: node tests/compiler-modules-snapshot.mjs <uno> <llvm-bin-directory> <library>");
assert.notEqual(process.getuid(), 0, "runtime permission regression requires an unprivileged user");
const compiler = resolve(process.argv[2]);
const llvm = resolve(process.argv[3]);
const library = resolve(process.argv[4]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-module-snapshots-"));
const environment = {
  ...process.env,
  UNO_LIB: library,
  UNO_STACK_SIZE: "67108864",
  UNO_MAX_HEAP_BYTES: "402653184",
  UNO_OPT_BIN: join(llvm, "opt"),
  UNO_CLANG_BIN: join(llvm, "clang"),
};

function run({ command, args, env, expected }) {
  const result = spawnSync(command, args, { cwd: repository, env, encoding: "utf8", timeout: 180_000, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.signal, null, `${command} terminated by ${result.signal}\n${result.stdout}\n${result.stderr}`);
  assert.equal(result.status, expected, `${command} ${args.join(" ")}\n${result.stdout}\n${result.stderr}`);
  return result.stdout + result.stderr;
}

async function capturedRun({ program, args, env, mutate }) {
  const child = spawn(program, args, { cwd: repository, env, stdio: ["pipe", "pipe", "pipe"] });
  let stdout = "";
  let stderr = "";
  let captureError;
  let captured = false;
  const timeout = setTimeout(() => child.kill(), 180_000);
  child.stderr.setEncoding("utf8").on("data", chunk => { stderr += chunk; });
  child.stdout.setEncoding("utf8").on("data", chunk => {
    stdout += chunk;
    if (!captured && stdout.includes("CAPTURED\n")) {
      captured = true;
      Promise.resolve().then(mutate).then(() => child.stdin.end("resume"), error => {
        captureError = error;
        child.kill();
      });
    }
  });
  try {
    const [status, signal] = await new Promise((accept, reject) => {
      child.once("error", reject);
      child.once("close", (status, signal) => accept([status, signal]));
    });
    assert.ifError(captureError);
    assert.equal(signal, null, `snapshot process terminated: ${stdout}\n${stderr}`);
    assert.equal(status, 0, `snapshot process exit=${status}: ${stdout}\n${stderr}`);
    assert.ok(captured, "production graph capture did not complete");
    return stdout + stderr;
  } finally { clearTimeout(timeout); }
}

try {
  const source = join(scratch, "snapshots.uno");
  await writeFile(source, `import "file:${join(repository, "src/modules.uno")}" as modules
import { SourceOverlay, type LoadedModule, SourceImplementation, CanonicalRuntime, OptimizedWebRuntime } from "file:${join(repository, "src/modules.uno")}"
import "posix:env" as env
import "posix:io" as io
import "uno:list" as list
import "uno:string" as string

export function main(): Int {
  let arguments = env.args(unused: 0)
  return match arguments {
    [_, mode, entry] => snapshot(mode: mode, entry: entry),
    _ => failed(message: "usage: snapshots <mode> <entry>"),
  }
}

function failed(message: String): Int {
  io.eprint(message: message)
  return 1
}

function snapshot(mode: String, entry: String): Int {
  let captured = modules.loadGraphForEmit(entryPath: entry)
  if (captured.diagnostics != []) { return failed(message: "source capture failed") }
  let overlays = list.map(over: captured.modules, transform: (loaded: LoadedModule) => SourceOverlay(path: loaded.path, source: loaded.source))
  let selectedPath = modules.libraryPath(relative: "std/uno/list.uno")
  let before = if (mode == "runtime") {
    produce implementation(path: selectedPath, loaded: captured.modules)
  } else { produce "overlay" }
  io.print(message: "CAPTURED")
  let resumed = match io.readStdin(maximumBytes: 16) { Ok(value) => value, Err(error) => error.message }
  if (resumed != "resume") { return failed(message: "invalid snapshot continuation: " + resumed) }
  return if (mode == "overlay") {
    let checked = modules.loadGraphWithOverlays(entryPath: entry, overlays: overlays)
    produce if (has(diagnostics: checked.diagnostics)) { produce 0 } else { produce failed(message: "captured dependency error was skipped after deletion") }
  } else {
    let after = implementation(path: selectedPath, loaded: captured.modules)
    produce if (before == after && before == "optimized:std/uno/list.web.mjs") { produce 0 } else { produce failed(message: "runtime implementation changed after graph capture") }
  }
}

function implementation(path: String, loaded: List<LoadedModule>): String {
  return match modules.webImplementationFor(path: path, loaded: loaded) {
    Err(error) => error.message,
    Ok(SourceImplementation) => "source",
    Ok(CanonicalRuntime(path)) => "canonical:" + path,
    Ok(OptimizedWebRuntime(path)) => "optimized:" + path,
  }
}

function has(diagnostics: List<String>): Bool {
  return match diagnostics {
    [] => false,
    [message, ...rest] => string.contains(of: message, substring: "E0401") || has(diagnostics: rest),
  }
}
`);
  const output = join(scratch, "runner");
  run({ command: compiler, args: ["build", source, "--target", "posix", "--out", output], env: environment, expected: 0 });
  const program = join(output, "snapshots");
  const dependency = join(scratch, "dep.uno");
  const invalid = join(scratch, "invalid.uno");
  await writeFile(dependency, "export function value(input: Int): Int { return input }\n");
  await writeFile(invalid, 'import "file:./dep.uno" as dep\nexport function main(): Int {\n  let wrong: String = dep.value(input: 1)\n  wrong\n  return 0\n}\n');
  await capturedRun({ program, args: ["overlay", invalid], env: environment, mutate: () => rm(dependency) });
  console.log("PASS public overlay capture: deleted dependency remains checked");

  const copiedLibrary = join(scratch, "lib");
  await cp(library, copiedLibrary, { recursive: true });
  // An installed distribution may be read-only; copies are scratch space.
  assert.equal(spawnSync("chmod", ["-R", "u+w", copiedLibrary]).status, 0);
  const copiedEnvironment = { ...environment, UNO_LIB: copiedLibrary };
  const runtimeEntry = join(scratch, "runtime.uno");
  await writeFile(runtimeEntry, 'import "uno:list"\nexport function main(): Int { return match list.length(of: [1]) { Ok(value) => value, Err(_) => 0 } }\n');
  const runtimeArtifact = join(copiedLibrary, "runtime/std/uno/list.web.mjs");
  const runtimeContents = await readFile(runtimeArtifact);
  await capturedRun({ program, args: ["runtime", runtimeEntry], env: copiedEnvironment, mutate: () => rm(runtimeArtifact) });
  console.log("PASS public runtime capture: selected implementation survives artifact deletion");
  await writeFile(runtimeArtifact, runtimeContents);

  const runtimeDirectory = dirname(runtimeArtifact);
  const deniedOutput = join(scratch, "denied-output");
  await mkdir(deniedOutput);
  await writeFile(join(deniedOutput, "sentinel"), "keep");
  await chmod(runtimeDirectory, 0);
  try {
    for (const command of ["check", "build"]) {
      const args = command === "check" ? [command, runtimeEntry] : [command, runtimeEntry, "--target", "web", "--out", deniedOutput];
      const diagnostic = run({ command: compiler, args, env: copiedEnvironment, expected: 1 });
      assert.match(diagnostic, /(?:permission denied|errno 13|code[^\n]*13)/i);
      assert.match(diagnostic, /runtime\/std\/uno/);
      assert.deepEqual(await readdir(deniedOutput), ["sentinel"], "runtime stat rejection produced artifacts");
    }
  } finally { await chmod(runtimeDirectory, 0o755); }
  run({ command: compiler, args: ["check", runtimeEntry], env: copiedEnvironment, expected: 0 });
  console.log("PASS public graph snapshots: deleted overlay dependency remains checked; selected runtime remains frozen; denied runtime stat rejects before writes");
} finally {
  await rm(scratch, { recursive: true, force: true });
}
