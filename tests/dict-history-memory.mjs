import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { test } from "node:test";
import {
  Entry,
  changeSince,
  filter,
  from as checkedFrom,
  insert,
  map,
  remove,
} from "../lib/runtime/std/uno/dict.web.mjs";
import { Drop, Keep } from "../lib/runtime/std/uno/core.web.mjs";

const from = (entries) => checkedFrom(entries).value;

test("Dict deltas keep direct-successor identity while the caller retains the predecessor", () => {
  const before = from([Entry(1, 10), Entry(2, 20)]);
  const successors = [
    [insert(before, 1, 11), "replace"],
    [insert(before, 3, 30), "append"],
    [remove(before, 1), "remove"],
    [map(before, (_key, value) => value + 1), "reset"],
    [filter(before, (value) => value === 10 ? Drop : Keep), "filter"],
  ];
  for (const [after, kind] of successors) {
    const delta = changeSince(after, before);
    assert.equal(delta.kind, kind);
    assert.equal(delta.base, before);
    assert.equal(changeSince(after, from([Entry(1, 10), Entry(2, 20)])), null);
    assert.equal(changeSince(insert(after, 4, 40), before), null);
  }
  assert.equal(changeSince(before, before), null);
});

test("keeping the latest Dict does not keep predecessor Dicts or their entries alive", () => {
  const runtime = new URL("../lib/runtime/std/uno/dict.web.mjs", import.meta.url).href;
  const core = new URL("../lib/runtime/std/uno/core.web.mjs", import.meta.url).href;
  const source = `
    import assert from "node:assert/strict";
    import { Entry, from as checkedFrom, insert, remove, map, filter, changeSince } from ${JSON.stringify(runtime)};
    import { Drop, Keep } from ${JSON.stringify(core)};
    const from = (entries) => checkedFrom(entries).value;
    const mutations = [
      (dict) => insert(dict, 1, 11),
      (dict) => insert(dict, 3, 30),
      (dict) => remove(dict, 1),
      (dict) => map(dict, (_key, value) => value + 1),
      (dict) => filter(dict, (value) => value === 10 ? Drop : Keep),
    ];
    function create(mutate) {
      const before = from([Entry(1, 10), Entry(2, 20)]);
      return {
        latest: mutate(before),
        predecessor: new WeakRef(before),
        entries: new WeakRef(before.entries),
      };
    }
    const cases = mutations.map(create);
    const retained = from([Entry(1, 10)]);
    const successor = insert(retained, 1, 11);
    let latest = from(Array.from({ length: 1000 }, (_, key) => Entry(key, 0)));
    const original = new WeakRef(latest);
    for (let value = 1; value <= 1000; value++) latest = insert(latest, 0, value);
    // WeakRef targets survive their creating job. Yield before collecting,
    // without dereferencing them between GC cycles and extending that lease.
    for (let attempt = 0; attempt < 3; attempt++) {
      await new Promise((resolve) => setImmediate(resolve));
      global.gc();
    }
    for (const scenario of cases) {
      assert.equal(scenario.predecessor.deref(), undefined, "predecessor Dict retained");
      assert.equal(scenario.entries.deref(), undefined, "predecessor entries retained");
      assert.ok(scenario.latest.entries.length > 0);
    }
    assert.equal(original.deref(), undefined, "update history retained");
    assert.equal(latest.entries[0][1], 1000);
    assert.equal(changeSince(successor, retained).base, retained);
    assert.equal(changeSince(successor, retained).value, 11);
  `;
  const child = spawnSync(process.execPath, ["--expose-gc", "--input-type=module", "--eval", source], {
    encoding: "utf8",
    timeout: 30000,
  });
  assert.ifError(child.error);
  assert.equal(child.status, 0, child.stderr);
});
