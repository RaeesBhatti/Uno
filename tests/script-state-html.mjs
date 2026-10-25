// Chromium's real HTML tokenizer. Without emitted modules this checks fixed
// protocol surface fixtures and the production boot-string host function only;
// it does not claim to execute or compile the portable Uno protocol source.
// Usage: node tests/script-state-html.mjs [compiled-script-state-module] [compiled-todo-module]
import assert from "node:assert/strict";
import { mkdtemp, writeFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { spawnSync } from "node:child_process";
import { isOk, isErr } from "../lib/runtime/uno_runtime.mjs";
import { jsStringLiteral } from "../packages/web/browser/app_shim.mjs";

const state = process.argv[2] ? await import(pathToFileURL(process.argv[2])) : null;
const todo = process.argv[3] ? await import(pathToFileURL(process.argv[3])) : null;
assert(!todo || state, "compiled Todo checks require the emitted portable script-state module");

// Known protocol fixtures, not a second encoder implementation.
const vectors = [
  ["", "uno-state-v1:"],
  [" \n\t", "uno-state-v1: \n\t"],
  ["plain non-JSON text", "uno-state-v1:plain non-JSON text"],
  ["<", "uno-state-v1:%3c"],
  ["<!--<script>", "uno-state-v1:%3c!--%3cscript>"],
  ["<!--<ScRiPt>", "uno-state-v1:%3c!--%3cScRiPt>"],
  ["</script><script>alert(1)</script>", "uno-state-v1:%3c/script>%3cscript>alert(1)%3c/script>"],
  ["%3c%25%", "uno-state-v1:%253c%2525%25"],
  ["\u0000\r\n\r", "uno-state-v1:%00%0d\n%0d"],
  ["🙂中文é\u2028\u2029", "uno-state-v1:🙂中文é\u2028\u2029"],
  ['{"draft":"<!--<script>%3c"}', 'uno-state-v1:{"draft":"%3c!--%3cscript>%253c"}'],
];

if (state) {
  for (const [wire, expected] of vectors) {
    const encoded = state.encode(wire);
    assert(isOk(encoded));
    assert.equal(encoded.value, expected);
    const decoded = state.decode(encoded.value);
    assert(isOk(decoded));
    assert.equal(decoded.value, wire, "generic codec text must roundtrip exactly");
  }
  for (const rejected of [
    "", "{}", "uno-state-v2:", " uno-state-v1:",
    "uno-state-v1:<", "uno-state-v1:\u0000", "uno-state-v1:\r",
    "uno-state-v1:%", "uno-state-v1:%3", "uno-state-v1:%3C",
    "uno-state-v1:%0D", "uno-state-v1:%20", "uno-state-v1:%zz",
    "uno-state-v1:%3c%", "uno-state-v1:%%25",
  ]) {
    const decoded = state.decode(rejected);
    assert(isErr(decoded), `must reject ${JSON.stringify(rejected)}`);
    assert(decoded.value.path && decoded.value.message, "rejection has actionable context");
  }
  const large = "<%🙂\u0000\r".repeat(16384);
  const encoded = state.encode(large);
  assert(isOk(encoded));
  const decoded = state.decode(encoded.value);
  assert(isOk(decoded));
  assert.equal(decoded.value, large, "linear builder handles a multi-byte large frame");
}

function documentWithState(text) {
  return `<!doctype html><meta charset="utf-8"><script id="uno-state" type="application/uno-state">${text}</script><script>globalThis.booted = true;</script><div id="after">after</div>`;
}

const fixtures = vectors.map(([wire, encoded], index) => ({
  name: `state-${index}`,
  html: documentWithState(state ? state.encode(wire).value : encoded),
  expectedText: encoded,
}));
fixtures.push({
  name: "unsafe-double-escaped-control",
  html: documentWithState("<!--<script>"),
  unsafe: true,
});
for (const value of ["<!--<script>", "</ScRiPt>", "<", "🙂\u0000\r\n"]) {
  fixtures.push({
    name: `boot-literal-${fixtures.length}`,
    html: `<!doctype html><meta charset="utf-8"><script>globalThis.value = ${jsStringLiteral(value)}; globalThis.operator = 1 < 2; globalThis.booted = true;</script><div id="after">after</div>`,
    value,
  });
}
if (todo) {
  for (const draft of ["<!--<script>", "</script>", "%3c", "\u0000\r\n🙂"]) {
    const rendered = todo.renderSsr(todo.update(todo.initial, todo.SetDraft(draft)));
    assert(isOk(rendered), "production Todo SSR renderer must encode hostile draft");
    fixtures.push({ name: `todo-${fixtures.length}`, html: rendered.value, draft });
  }
}

const temporary = await mkdtemp(join(tmpdir(), "uno-script-state-html-"));
try {
  const file = join(temporary, "probe.html");
  // srcdoc starts an actual HTML parser for each complete input document. The
  // probe neither uses the user's browser nor substitutes a renderer/kernel.
  await writeFile(file, `<!doctype html><meta charset="utf-8"><pre id="results">pending</pre><script>
const fixtures = ${jsStringLiteral(JSON.stringify(fixtures))};
Promise.all(JSON.parse(fixtures).map(fixture => new Promise(resolve => {
  const frame = document.createElement("iframe");
  frame.onload = () => {
    const doc = frame.contentDocument;
    resolve({name: fixture.name, text: doc.getElementById("uno-state")?.textContent,
      after: !!doc.getElementById("after"), booted: frame.contentWindow.booted === true,
      module: doc.querySelector('script[type="module"]')?.textContent,
      value: frame.contentWindow.value, operator: frame.contentWindow.operator});
  };
  frame.srcdoc = fixture.html;
  document.body.append(frame);
}))).then(results => { document.getElementById("results").textContent = encodeURIComponent(JSON.stringify(results)); });
</script>`);
  const chromium = spawnSync(process.env.CHROMIUM_BIN || "chromium", [
    "--headless", "--no-sandbox", "--disable-gpu", "--disable-dev-shm-usage",
    "--disable-background-networking", "--disable-extensions",
    `--user-data-dir=${join(temporary, "profile")}`, "--virtual-time-budget=5000",
    "--dump-dom", pathToFileURL(file).href,
  ], { encoding: "utf8", timeout: 20000, maxBuffer: 4 * 1024 * 1024 });
  if (chromium.error) throw chromium.error;
  assert.equal(chromium.status, 0, chromium.stderr);
  const report = chromium.stdout.match(/<pre id="results">([^<]*)<\/pre>/);
  assert(report && report[1] !== "pending", `Chromium probe did not complete: ${chromium.stderr}`);
  const observed = JSON.parse(decodeURIComponent(report[1]));
  assert.equal(observed.length, fixtures.length);
  for (let index = 0; index < fixtures.length; index += 1) {
    const fixture = fixtures[index];
    const result = observed[index];
    assert.equal(result.name, fixture.name);
    if (fixture.unsafe) {
      assert.equal(result.after, false, "control reproduces swallowed markup in real tokenizer");
      assert.equal(result.booted, false, "control reproduces swallowed boot script");
    } else if (Object.hasOwn(fixture, "draft")) {
      assert(result.text && result.text.startsWith("uno-state-v1:"));
      assert(!result.text.includes("<"));
      const decoded = state.decode(result.text);
      assert(isOk(decoded));
      assert.equal(JSON.parse(decoded.value).draft, fixture.draft);
      assert(result.text.endsWith("}"), "production state closing tag survives HTML parsing");
      assert(result.module?.includes("import { boot }"), "production boot module survives state closing tag");
    } else {
      assert(result.after, `${fixture.name}: markup after script must survive`);
      assert(result.booted, `${fixture.name}: boot script must execute`);
      if (Object.hasOwn(fixture, "expectedText")) {
        assert.equal(result.text, fixture.expectedText, "HTML tokenizer preserves state wire text");
        if (state) assert.equal(state.decode(result.text).value, vectors[index][0]);
      } else {
        assert.equal(result.value, fixture.value, "inline JavaScript string semantics survive HTML parsing");
        assert.equal(result.operator, true, "raw JavaScript less-than operator remains valid");
      }
    }
  }
  process.stdout.write(state
    ? "script state: emitted Uno protocol + Chromium HTML tokenizer ok\n"
    : "script state: Chromium surface fixtures + production boot literals ok (Uno compilation not exercised)\n");
} finally {
  await rm(temporary, { recursive: true, force: true });
}
