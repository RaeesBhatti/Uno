// Compiled Uno SSR, fresh mounting and resume in the real Chromium DOM.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { assembleWeb } from "../packages/dev/web.mjs";

assert.equal(process.argv.length, 4, "usage: node tests/browser-static-props.mjs <compiler> <library>");
const compiler = resolve(process.argv[2]), library = resolve(process.argv[3]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-browser-static-props-"));
const environment = { ...process.env, UNO_LIB: library,
  UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184" };
let completed = false;
try {
  const output = join(scratch, "web");
  const built = spawnSync(compiler, ["build", "tests/build_programs/browser_static_props.uno",
    "--target", "web", "--out", output], { cwd: repository, env: environment,
    encoding: "utf8", timeout: 180_000, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(built.error);
  assert.equal(built.signal, null, built.stderr);
  assert.equal(built.status, 0, built.stdout + built.stderr);
  const bundle = await assembleWeb({ manifestPath: join(output, "uno-web.json"),
    outputDir: join(scratch, "deploy"), entryOutput: "fixture.mjs", target: ["es2022"] });
  const source = await readFile(bundle.entry);
  const moduleUrl = `data:text/javascript;base64,${source.toString("base64")}`;
  const file = join(scratch, "probe.html");
  await writeFile(file, `<!doctype html><meta charset="utf-8"><pre id="results">pending</pre>
<script type="module">
import * as fixture from ${JSON.stringify(moduleUrl)};
const reports = [];
for (const value of ["false", "true", "checked", ""]) {
  for (const mode of ["ssr", "fresh", "resume"]) {
    const root = document.createElement("div"); root.id = "root";
    root.innerHTML = fixture.snapshot(value);
    const original = root.firstChild;
    if (mode === "resume") root.setAttribute("data-uno-ssr", "1");
    document.body.append(root);
    if (mode === "fresh") fixture.mountFresh(value);
    if (mode === "resume") fixture.mountResumed(value);
    const input = root.querySelector("input");
    reports.push({ value, mode, checked: input.checked,
      attribute: input.getAttribute("checked"), sameNode: input === original });
    root.remove();
  }
}
document.getElementById("results").textContent = JSON.stringify(reports);
</script>`);
  const chromium = spawnSync(process.env.CHROMIUM_BIN || "chromium", [
    "--headless", "--no-sandbox", "--disable-gpu", "--disable-dev-shm-usage",
    `--user-data-dir=${join(scratch, "profile")}`, "--virtual-time-budget=5000",
    "--dump-dom", pathToFileURL(file).href,
  ], { cwd: repository, encoding: "utf8", timeout: 30_000, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(chromium.error);
  assert.equal(chromium.signal, null, chromium.stderr);
  assert.equal(chromium.status, 0, chromium.stderr);
  const report = chromium.stdout.match(/<pre id="results">([^<]*)<\/pre>/);
  assert.ok(report && report[1] !== "pending", chromium.stderr + "\n" + chromium.stdout);
  const rows = JSON.parse(report[1]);
  assert.equal(rows.length, 12);
  for (const row of rows) {
    assert.equal(row.checked, true, `${row.mode}: a present checked attribute is true for ${JSON.stringify(row.value)}`);
    assert.equal(row.attribute, row.value);
    if (row.mode === "resume") assert.equal(row.sameNode, true, "structural resume must retain the SSR input");
  }
  console.log("PASS compiled static checked attributes agree across SSR, fresh mount and retained DOM resume");
  completed = true;
} finally {
  if (completed) await rm(scratch, { recursive: true, force: true });
  else console.error(`browser property evidence retained: ${scratch}`);
}
