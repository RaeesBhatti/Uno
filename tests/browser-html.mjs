// Compile production portable/browser owners and assemble the optional package.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { cp, mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { assembleWeb } from "../packages/dev/web.mjs";

assert.equal(process.argv.length, 4, "usage: node tests/browser-html.mjs <compiler> <matching-library>");
const compiler = resolve(process.argv[2]);
const library = resolve(process.argv[3]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-browser-html-"));
const workspace = join(scratch, "source");
const selectedLibrary = join(workspace, "lib");
const environment = { ...process.env, UNO_LIB: selectedLibrary };
let completed = false;
const portableCases = [
  ["div", "title", "<&\"'🙂"],
  ["app-item", "data-id", "custom"],
  ["svg:path", "aria-label", "namespaced"],
  ["div.test", "_private", "dot"],
  ["section", ":ns", "attribute"],
  ["div", "data.value", "dot attribute"],
  ["input", "value", ""],
  ["INPUT", "value", ""],
  ["script", "type", 'if (1 < 2) x = "&"; </ScRiPt>'],
  ["style", "type", "a > b { content: '<'; } </style>"],
  ["ScRiPt", "type", 'if (1 < 2) x = "&"; </ScRiPt>'],
];
const badTags = ["", "1div", "-div", "_div", ":div", "div x", "div>", "div\"", "div/", "div\u0000"];
const badAttributes = ["", "1attr", "-attr", ".attr", "a b", "a=", "a>", "a\"", "a/", "a\u0000"];

function build({ source, target, output }) {
  const result = spawnSync(compiler, ["build", source, "--target", target, "--out", output], {
    cwd: workspace, env: environment, encoding: "utf8", timeout: 180_000, maxBuffer: 8 * 1024 * 1024,
  });
  assert.ifError(result.error);
  assert.equal(result.signal, null, `build terminated by ${result.signal}: ${result.stderr}`);
  assert.equal(result.status, 0, `${target} build failed:\n${result.stdout}\n${result.stderr}`);
}

function runNative({ tag, attribute, body, rejected }) {
  const result = spawnSync(join(scratch, "native", "html_contract"), [], {
    env: { ...environment, UNO_HTML_TAG: tag, UNO_HTML_ATTRIBUTE: attribute, UNO_HTML_BODY: body, UNO_HTML_RAW: "<b>trusted</b>" },
    encoding: "utf8", timeout: 10_000, maxBuffer: 1024 * 1024,
  });
  assert.ifError(result.error);
  if (rejected) {
    assert.equal(result.signal, null, `native renderer terminated by ${result.signal}: ${result.stderr}`);
    assert.equal(result.status, 1, "a malformed name must come back as an error");
    assert.match(result.stderr, /(?:empty|unsafe) (?:tag|attribute) name/);
    assert.equal(result.stdout, "", "malformed names must fail before emitting HTML");
    return;
  }
  assert.equal(result.signal, null, `native renderer terminated by ${result.signal}: ${result.stderr}`);
  assert.equal(result.status, 0, result.stderr);
  return result.stdout;
}

try {
  await cp(library, selectedLibrary, { recursive: true });
  // An installed distribution may be read-only; copies are scratch space.
  assert.equal(spawnSync("chmod", ["-R", "u+w", selectedLibrary]).status, 0);
  await cp(join(repository, "lib"), selectedLibrary, { recursive: true });
  // Packages resolve beside the selected library.
  await cp(join(repository, "packages/web"), join(workspace, "packages/web"), { recursive: true });
  // Old distributions must not provide compatibility framework modules.
  for (const name of ["ui.uno", "app.uno", "reactive.uno", "app_shim.mjs", "reactive_shim.mjs", "reactive_ui_shim.mjs", "ui_dom_shim.mjs"]) {
    await rm(join(selectedLibrary, "std/web", name), { force: true });
  }
  assert.equal(await readFile(join(selectedLibrary, ".uno-distribution-version"), "utf8"), await readFile(join(library, ".uno-distribution-version"), "utf8"));
  const browserSource = join(repository, "tests/build_programs/browser_html_contract.uno");
  const nativeSource = join(repository, "tests/posix_programs/html_contract.uno");
  const forged = spawnSync(compiler, ["check", join(repository, "tests/target_programs/browser_forged_vnode.uno")], {
    cwd: workspace, env: environment, encoding: "utf8", timeout: 30_000, maxBuffer: 1024 * 1024,
  });
  assert.ifError(forged.error);
  assert.equal(forged.signal, null, forged.stderr);
  assert.equal(forged.status, 1, "forged browser element must reject at compile time");
  assert.match(forged.stderr, /error\[E0634\]: constructor `El` has private fields/);
  build({ source: browserSource, target: "web", output: join(scratch, "web") });
  const bundle = await assembleWeb({
    manifestPath: join(scratch, "web/uno-web.json"), outputDir: join(scratch, "deploy"), entryOutput: "contract.mjs", target: ["es2022"],
  });
  assert.equal(bundle.inputs.filter((path) => basename(path) === "uno_runtime.mjs").length, 1, "optional framework must share one portable runtime identity");
  const compiled = await import(pathToFileURL(bundle.entry).href);
  assert.equal(await compiled.main(), 0);
  assert.match(compiled.invalidVoidBrowser(), /^refused: void element `INPUT` must not have children/);
  for (const [tag, attribute, body] of portableCases) {
    assert.equal(compiled.browser(tag, attribute, body), compiled.portable(tag, attribute, body), `${tag} uses canonical rendering`);
  }
  assert.equal(compiled.browserRaw("<b>trusted</b>"), compiled.portableRaw("<b>trusted</b>"));
  assert.equal(compiled.snapshot(), '&lt;&amp;label<strong>&lt;&amp;label</strong><input title="&lt;&amp;label" checked="" /><ul><li data-key="a">one&amp;</li><li data-key="b">two&lt;</li></ul>');
  for (const tag of badTags) {
    assert.match(compiled.portable(tag, "title", "x"), /^refused: (?:empty|unsafe) tag name/);
    assert.match(compiled.browser(tag, "title", "x"), /^refused: (?:empty|unsafe) tag name/);
  }
  for (const attribute of badAttributes) {
    assert.match(compiled.portable("div", attribute, "x"), /^refused: (?:empty|unsafe) attribute name/);
    assert.match(compiled.browser("div", attribute, "x"), /^refused: (?:empty|unsafe) attribute name/);
    assert.match(compiled.invalidFalseProperty(attribute), /^refused: (?:empty|unsafe) attribute name/);
  }
  assert.match(compiled.invalidPortableScript(), /^refused: script\/style children must be text nodes/);
  assert.match(compiled.invalidBrowserScript(), /^refused: script\/style children must be text nodes/);
  process.stdout.write("PASS assembled browser package: canonical SSR snapshots, escaping, Raw/script behavior, malformed names, one runtime\n");
  build({ source: nativeSource, target: "posix", output: join(scratch, "native") });
  for (const [tag, attribute, body] of portableCases) {
    assert.equal(runNative({ tag, attribute, body, rejected: false }), compiled.portable(tag, attribute, body) + compiled.portableRaw("<b>trusted</b>"));
  }
  for (const tag of badTags.filter((value) => !value.includes("\0"))) runNative({ tag, attribute: "title", body: "x", rejected: true });
  for (const attribute of badAttributes.filter((value) => !value.includes("\0"))) runNative({ tag: "div", attribute, body: "x", rejected: true });
  process.stdout.write("PASS native portable HTML: browser-equivalent rendering and actual malformed-name rejection\n");
  completed = true;
} finally {
  if (completed) await rm(scratch, { recursive: true, force: true });
  else console.error(`browser HTML artifacts retained: ${scratch}`);
}
