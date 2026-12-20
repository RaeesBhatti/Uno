// Run `uno prove` soundness regressions for module provenance, trusted List
// primitives, user `None`/`Some` constructors, calc steps, and proof splits.
// Each rejection case was certified with "trusted assumptions: 0" before the
// corresponding fix; each acceptance case guards against over-rejection.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 3, "usage: node tests/proof/soundness-regressions.mjs <uno>");
const uno = resolve(process.argv[2]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "../..");

const both = ["posix", "web"];
const cases = [
  // Finding 1: a law over `b.uno#Foo` instantiated with `a.uno#Foo` proved 0 == 1.
  { name: "cross-module same-named ADT instantiation", dir: "provenance", entry: "app.uno", laws: "cross-module", targets: both, exit: 1, marker: "argument `x` has the wrong resolved type" },
  { name: "cross-module ADT positive control", dir: "provenance", entry: "app.uno", laws: "valid", targets: both, exit: 0, marker: "Uno source function laws proved: 1" },
  // Finding 1: a same-named clean ADT imported by the law hid a Float ADT.
  { name: "same-named clean ADT hides Float ADT", dir: "provenance", entry: "float-app.uno", laws: "float-bypass", targets: both, exit: 1, marker: "field `f`: type `Float`" },
  // Finding 2: a user `extern "rt:uno/list"` (with a bogus web list_shim.mjs).
  { name: "user rt:uno/list extern", dir: "list-spoof", entry: "app.uno", laws: "spoof", targets: both, exit: 1, marker: "is not the standard library List primitive" },
  // Finding 3 and review follow-up: both backends lower user constructors named
  // Some/None/Ok/Err/Overflow/DivisionByZero to the prelude ones, so the proof
  // fragment rejects them (local or named-imported) instead of reducing them.
  { name: "user Some with Float outside entry graph", dir: "option-shadow", entry: "valid-app.uno", laws: "shadow", targets: both, exit: 1, marker: "constructor `Some` of `Box` shadows a prelude constructor" },
  { name: "clean user Some outside entry graph", dir: "option-shadow", entry: "valid-app.uno", laws: "outside", targets: both, exit: 1, marker: "constructor `Some` of `Crate` shadows a prelude constructor" },
  { name: "local user Some(a, b) record", dir: "option-shadow", entry: "valid-app.uno", laws: "ambient-local-some", targets: both, exit: 1, marker: "constructor `Some` of `Pair` shadows a prelude constructor" },
  { name: "local user Ok(a, b) record", dir: "option-shadow", entry: "valid-app.uno", laws: "ambient-local-ok", targets: both, exit: 1, marker: "constructor `Ok` of `Twin` shadows a prelude constructor" },
  { name: "named-imported user Some(a, b)", dir: "option-shadow", entry: "valid-app.uno", laws: "ambient-imported-some", targets: both, exit: 1, marker: "constructor `Some` of `Pair` shadows a prelude constructor" },
  { name: "named-imported user Ok(a, b)", dir: "option-shadow", entry: "valid-app.uno", laws: "ambient-imported-ok", targets: both, exit: 1, marker: "constructor `Ok` of `Twin` shadows a prelude constructor" },
  { name: "builtin Option still proves", dir: "option-shadow", entry: "valid-app.uno", laws: "builtin", targets: both, exit: 0, marker: "Uno source function laws proved: 1" },
  // Finding 4: calc steps are typed and eligible; a split value is split once.
  { name: "calc step of another type", dir: "calc-rematch", entry: "app.uno", laws: "calc", proofs: "calc-type", targets: ["posix"], exit: 1, marker: "calc expression has type `List<String>`, but the law equality is over `List<Int>`" },
  { name: "calc step through ineligible function", dir: "calc-rematch", entry: "app.uno", laws: "calc", proofs: "calc-eligible", targets: ["posix"], exit: 1, marker: "calc expression: function" },
  { name: "calc positive control", dir: "calc-rematch", entry: "app.uno", laws: "calc", proofs: "calc-ok", targets: both, exit: 0, marker: "Uno source function laws proved: 1" },
  { name: "re-split of a refined value", dir: "calc-rematch", entry: "app.uno", laws: "rematch", targets: ["posix"], exit: 1, marker: "was already split by an enclosing proof match" },
  { name: "nested splits of distinct values", dir: "calc-rematch", entry: "app.uno", laws: "nested", targets: both, exit: 0, marker: "Uno source function laws proved: 1" },
  // Review follow-up: a prelude `Some(v)` arm binds `v` at the payload type.
  { name: "calc step typed through Option payload", dir: "option-payload", entry: "app.uno", laws: "box", proofs: "box-wrong-type", targets: ["posix"], exit: 1, marker: "calc expression has type `List<List<List<Int>>>`, but the law equality is over `List<List<Int>>`" },
  { name: "calc inside Option payload arm", dir: "option-payload", entry: "app.uno", laws: "box", proofs: "box-ok", targets: both, exit: 0, marker: "Uno source function laws proved: 1" },
  { name: "nested split and generic call on Option payload", dir: "option-payload", entry: "app.uno", laws: "nested", targets: both, exit: 0, marker: "Uno source function laws proved: 2" },
  // Review follow-up: bare `None` and `None`/`Some` patterns are always the
  // prelude Option constructors, exactly as in src/check.uno.
  { name: "imported user None/Some do not capture Option", dir: "option-scope", entry: "app.uno", laws: "scope", targets: both, exit: 0, marker: "Uno source function laws proved: 3" },
  { name: "false Option claim beside user None/Some", dir: "option-scope", entry: "app.uno", laws: "false", targets: both, exit: 1, marker: "definition reduction does not establish" },
  // Review follow-up: a constructor declared in a law module is outside the graph.
  { name: "law-module constructor outside entry graph", dir: "local-ctor", entry: "app.uno", laws: "local", targets: both, exit: 1, marker: "outside the selected target graph" },
  { name: "entry-graph constructor positive control", dir: "local-ctor", entry: "app.uno", laws: "clean", targets: both, exit: 0, marker: "Uno source function laws proved: 1" },
];

let failures = 0;
for (const testCase of cases) {
  for (const target of testCase.targets) {
    const dir = `tests/proof/${testCase.dir}`;
    const result = spawnSync(uno, [
      "prove", "--entry", `${dir}/${testCase.entry}`, "--target", target,
      "--laws", `${dir}/${testCase.laws}.laws.uno`,
      "--proofs", `${dir}/${testCase.proofs ?? testCase.laws}.proofs.uno`,
    ], { cwd: repository, encoding: "utf8", timeout: 120_000 });
    const output = `${result.stdout}${result.stderr}`;
    const ok = result.status === testCase.exit && output.includes(testCase.marker)
      && (testCase.exit !== 0 || (result.stdout.includes("trusted assumptions: 0") && result.stderr === ""));
    if (ok) {
      console.log(`PASS proof soundness ${testCase.name} (${target})`);
    } else {
      failures += 1;
      console.error(`FAIL proof soundness ${testCase.name} (${target}) exit=${result.status}\n${output}`);
    }
  }
}
assert.equal(failures, 0, `${failures} proof soundness regression(s) failed`);
