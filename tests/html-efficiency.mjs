// Real compiled HTML owner: exact semantics, bounded native stack and growth.
// Usage (through safe-build): node tests/html-efficiency.mjs <compiler> <llvm-bin-directory> <matching-library>
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { cp, mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import { performance } from "node:perf_hooks";
import { fileURLToPath, pathToFileURL } from "node:url";
import { assembleWeb } from "../packages/dev/web.mjs";

assert.equal(process.argv.length, 5, "usage: node tests/html-efficiency.mjs <compiler> <llvm-bin-directory> <matching-library>");
const compiler = resolve(process.argv[2]);
const llvm = resolve(process.argv[3]);
const library = resolve(process.argv[4]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
// Keep failure evidence outside /tmp so an interrupted workstation retains it.
const artifacts = join(repository, ".uno/html-efficiency");
await mkdir(artifacts, { recursive: true });
const scratch = await mkdtemp(join(artifacts, "run-"));
const workspace = join(scratch, "source");
const selectedLibrary = join(workspace, "lib");
const environment = {
  ...process.env, UNO_LIB: selectedLibrary, UNO_STACK_SIZE: "67108864",
  UNO_MAX_HEAP_BYTES: "402653184", UNO_OPT_BIN: join(llvm, "opt"),
  UNO_CLANG_BIN: join(llvm, "clang"), CPATH: resolve(llvm, "../include"),
};
let completed = false;
const unit = "🙂&lt;&amp;&quot;&#39;";
const rawUnit = "🙂<&\"'";
const snapshot = '🙂中文é&lt;&amp;&gt;&quot;&#39;\0\r\n<div title="🙂&lt;&amp;&gt;&quot;&#39;"><b>trusted</b>x&amp;</div><input /><script>🙂<\\/ScRiPt><&>\"\'<\\/script></script><style>a<\\/style>🙂</style><SCRIPT><\\/SCRIPT></SCRIPT>';
const invalidChildren = [
  ...["input", "INPUT", "InPuT", "br", "BR", "Br"].flatMap((tag) =>
    ["text", "empty-text", "raw", "fragment", "element"].map((kind) => ({ tag, kind, message: /uno:html void elements must not have children:/ }))),
  ...["script", "SCRIPT", "ScRiPt", "style", "STYLE", "sTyLe"].flatMap((tag) =>
    ["raw", "fragment", "element"].map((kind) => ({ tag, kind, message: /uno:html script\/style children must be text nodes/ }))),
];

function run({ program, args, env = environment, timeout = 180_000 }) {
  const result = spawnSync(program, args, { cwd: workspace, env, encoding: "utf8", timeout, maxBuffer: 16 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.signal, null, `${program} terminated by ${result.signal}: ${result.stderr}`);
  assert.equal(result.status, 0, `${program} failed:\n${result.stdout}\n${result.stderr}`);
  return result;
}

function expected({ kind, count }) {
  switch (kind) {
    case "escape": case "siblings": return unit.repeat(count);
    case "depth": return "<i>".repeat(count) + unit + "</i>".repeat(count);
    case "props": return "<input" + ` data-x="${unit}"`.repeat(count) + " />";
    case "raw": return "<script>" + "🙂<\\/style><&".repeat(count) + "</script>";
    default: throw new Error(`unknown benchmark ${kind}`);
  }
}

function checkGrowth({ target, measurement, kind, samples }) {
  for (const sample of samples) assert.ok(sample.ms < 30_000, `${target} ${kind} took ${sample.ms.toFixed(1)}ms`);
  const first = samples[0];
  const last = samples.at(-1);
  // Fourfold input: linear work gets scheduling/JIT slack, quadratic does not.
  assert.ok(last.ms < Math.max(first.ms * 10, 100), `${target} ${kind} grows too fast: ${JSON.stringify(samples)}`);
  process.stdout.write(JSON.stringify({ target, measurement, kind, samples }) + "\n");
}

try {
  await cp(library, selectedLibrary, { recursive: true });
  // An installed distribution may be read-only; copies are scratch space.
  assert.equal(spawnSync("chmod", ["-R", "u+w", selectedLibrary]).status, 0);
  await cp(join(repository, "lib"), selectedLibrary, { recursive: true });
  await cp(join(repository, "tests/build_programs/html_efficiency.uno"), join(workspace, "html_efficiency.uno"));
  await writeFile(join(workspace, "html_native.uno"), `
import "file:./html_efficiency.uno" as fixture
import "posix:env" as env
import "posix:io" as io
import "uno:int" as int
function required(name: String): String {
  return match env.get(name: name) { Some(value) => value, None => panic("missing HTML benchmark input: " + name) }
}
export function main(): Int {
  if (fixture.main() != 0) { panic("HTML semantics failed") }
  let kind = required(name: "UNO_HTML_KIND")
  let count = match int.fromString(of: required(name: "UNO_HTML_COUNT")) { Ok(value) => value, Err(_) => panic("invalid HTML benchmark count") }
  // R-M2-41: inside a block, \`else\` continues the closing brace's line.
  let output = if (kind == "escape") { produce fixture.escape(of: fixture.input(count: count)) } else if (kind == "invalid") {
    produce fixture.invalidRaw()
  } else if (kind == "invalid-split") {
    produce fixture.invalidSplitRaw()
  } else if (kind == "invalid-children") {
    let built = fixture.invalidChildren(tag: required(name: "UNO_HTML_TAG"), kind: required(name: "UNO_HTML_CHILD"))
    produce panic("invalid HTML children unexpectedly constructed: " + inspect(built))
  } else {
    produce fixture.renderTree(of: fixture.tree(kind: kind, count: count))
  }
  return match io.write(message: output) { Ok(_) => 0, Err(error) => panic("HTML benchmark output failed: " + error.message) }
}
`);
  run({ program: compiler, args: ["build", "html_efficiency.uno", "--target", "web", "--out", join(scratch, "web")] });
  const bundle = await assembleWeb({ manifestPath: join(scratch, "web/uno-web.json"), outputDir: join(scratch, "deploy"), entryOutput: "html.mjs", target: ["es2022"] });
  const compiled = await import(pathToFileURL(bundle.entry).href);
  assert.equal(await compiled.main(), 0);
  assert.equal(compiled.snapshot(), snapshot);
  assert.throws(() => compiled.invalidRaw(), /uno:html script\/style children must be text nodes/);
  assert.throws(() => compiled.invalidSplitRaw(), /uno:html script\/style children must be text nodes/);
  assert.equal(compiled.splitClosing(), "<script><\\/script><p>injected</script>");
  for (const { tag, kind, message } of invalidChildren) {
    assert.throws(() => compiled.invalidChildren(tag, kind), message, "invalid trees must reject at construction");
  }
  for (const tag of ["script", "SCRIPT", "ScRiPt", "style", "STYLE", "sTyLe"]) {
    const output = compiled.splitRaw(tag);
    assert.equal(output, `<${tag}>🙂<\\/ScRiPt><p>injected🙂<\\/style><<\\/x><</${tag}>`);
    assert.equal((output.match(/<\//g) ?? []).length, 1, "only the generated closing tag may contain a closing delimiter");
  }
  for (const tag of ["", "1div", "_div", ":div", "div x", "div/", "div\0", "d🙂"]) {
    assert.throws(() => compiled.element(tag, "title", "x"), /uno:html unsafe tag name:/);
  }
  for (const name of ["", "1attr", "-attr", ".attr", "a b", "a=", "a\0", "a🙂"]) {
    assert.throws(() => compiled.element("div", name, "x"), /uno:html unsafe attribute name:/);
  }
  for (const [tag, attribute] of [["app-item", "data-id"], ["svg:path", ":ns"], ["div.test", "_private"], ["A1", "data.value"]]) {
    assert.equal(compiled.element(tag, attribute, "🙂<&\"'"), `<${tag} ${attribute}="${unit}">${unit}</${tag}>`);
  }
  // Prepare trees before timing so recursive serializer work cannot hide in setup.
  for (const kind of ["escape", "siblings", "depth", "props", "raw"]) {
    const samples = [];
    for (const count of [8192, 16384, 32768]) {
      const input = kind === "escape" ? rawUnit.repeat(count) : compiled.tree(kind, count);
      const render = () => kind === "escape" ? compiled.escape(input) : compiled.renderTree(input);
      render();
      let best = Infinity;
      for (let attempt = 0; attempt < 3; attempt++) {
        const start = performance.now();
        const output = render();
        best = Math.min(best, performance.now() - start);
        assert.equal(output, expected({ kind, count }));
      }
      samples.push({ count, ms: best });
    }
    checkGrowth({ target: "web", measurement: "render prepared input", kind, samples });
  }
  run({ program: compiler, args: ["build", "html_native.uno", "--target", "posix", "--out", join(scratch, "native")] });
  const executable = join(scratch, "native/html_native");
  const nativeEnvironment = { ...environment, UNO_STACK_SIZE: "1048576" };
  // Compiler builds use their normal 64 MiB stack. Only actual renderer
  // processes get 1 MiB, exercising broad and deep production traversals.
  for (const kind of ["escape", "siblings", "depth", "props", "raw"]) {
    const samples = [];
    for (const count of [8192, 16384, 32768]) {
      const start = performance.now();
      const output = run({ program: executable, args: [], env: { ...nativeEnvironment, UNO_HTML_KIND: kind, UNO_HTML_COUNT: String(count) }, timeout: 30_000 });
      samples.push({ count, ms: performance.now() - start });
      assert.equal(output.stdout, expected({ kind, count }));
      assert.equal(output.stderr, "");
    }
    checkGrowth({ target: "posix", measurement: "process including setup and output", kind, samples });
  }
  for (const kind of ["invalid", "invalid-split"]) {
    const invalid = spawnSync(executable, [], { cwd: workspace, env: { ...nativeEnvironment, UNO_HTML_KIND: kind, UNO_HTML_COUNT: "0" }, encoding: "utf8", timeout: 10_000 });
    assert.ifError(invalid.error);
    assert.equal(invalid.signal, "SIGABRT");
    assert.equal(invalid.stdout, "");
    assert.match(invalid.stderr, /uno:html script\/style children must be text nodes/);
  }
  for (const { tag, kind, message } of invalidChildren) {
    const invalid = spawnSync(executable, [], {
      cwd: workspace, env: { ...nativeEnvironment, UNO_HTML_KIND: "invalid-children", UNO_HTML_COUNT: "0", UNO_HTML_TAG: tag, UNO_HTML_CHILD: kind },
      encoding: "utf8", timeout: 10_000,
    });
    assert.ifError(invalid.error);
    assert.equal(invalid.signal, "SIGABRT");
    assert.equal(invalid.stdout, "");
    assert.match(invalid.stderr, message, "invalid native trees must reject at construction");
    assert.doesNotMatch(invalid.stderr, /unexpectedly constructed/);
  }
  completed = true;
} finally {
  if (completed) await rm(scratch, { recursive: true, force: true });
  else console.error(`HTML efficiency evidence retained: ${scratch}`);
}
