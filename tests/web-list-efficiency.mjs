import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { test } from "node:test";
import * as runtime from "../lib/runtime/uno_runtime.mjs";
import * as List from "../lib/runtime/std/uno/list.web.mjs";
import * as Bytes from "../lib/runtime/std/uno/bytes.web.mjs";
import * as Dict from "../lib/runtime/std/uno/dict.web.mjs";
import * as JsonValue from "../lib/runtime/std/uno/json_value_kernel.mjs";
import * as SetValue from "../lib/runtime/std/uno/set.mjs";
import { Drop, Keep, Less, Equal, Greater } from "../lib/runtime/std/uno/core.web.mjs";
import { createStore, currentSignal, replaceStore, selectStore, snapshotStore, subscribeSignal } from "../packages/web/browser/reactive_shim.mjs";
import { textSignal, eachSignal } from "../packages/web/browser/reactive_ui_shim.mjs";
import { close, open } from "../lib/std/web/net/ws_shim.mjs";
import { fetch as fetchHttp } from "../lib/std/web/net/http_client_shim.mjs";

const { list, eq, Some, None, Ok } = runtime;

function consume(of) {
  let sum = 0;
  let remaining = of;
  while (remaining.length !== 0) {
    sum += List.head(remaining).value;
    remaining = List.tail(remaining).value;
  }
  return sum;
}

// These bounds exercise the actual production bottleneck. The old array tail
// takes about 17 seconds at 20k and 74 seconds at 40k on the development host.
test("production head/tail, prepend and append scale with List length", (t) => {
  const samples = [];
  for (const count of [10_000, 20_000, 40_000]) {
    const values = list(Array.from({ length: count }, (_, index) => index));
    let start = performance.now();
    assert.equal(consume(values), count * (count - 1) / 2);
    const tailMs = performance.now() - start;
    assert.ok(tailMs < 1500, `${count} production List.tail took ${tailMs.toFixed(1)}ms`);
    start = performance.now();
    let prepended = list([]);
    for (let index = 0; index < count; index++) prepended = List.prepend(index, prepended);
    const prependMs = performance.now() - start;
    assert.ok(prependMs < 1500, `${count} production List.prepend took ${prependMs.toFixed(1)}ms`);
    start = performance.now();
    let appended = list([]);
    for (let index = 0; index < count; index++) appended = List.append(index, appended);
    const appendMs = performance.now() - start;
    assert.ok(appendMs < 1500, `${count} production List.append took ${appendMs.toFixed(1)}ms`);
    start = performance.now();
    assert.equal(consume(appended), count * (count - 1) / 2);
    const appendedTailMs = performance.now() - start;
    assert.ok(appendedTailMs < 1500, `${count} append-built List.tail took ${appendedTailMs.toFixed(1)}ms`);
    assert.equal(List.fold(prepended, 0, (sum, value) => sum + value), count * (count - 1) / 2);
    start = performance.now();
    let remaining = values;
    let patternSum = 0;
    // The same production helpers emitted for `[head, ...rest]` patterns.
    while (runtime.isList(remaining) && remaining.length >= 1) {
      patternSum += runtime.listAt(remaining, 0);
      remaining = runtime.listDrop(remaining, 1);
    }
    const patternMs = performance.now() - start;
    assert.equal(patternSum, count * (count - 1) / 2);
    assert.ok(patternMs < 1500, `${count} List pattern helper traversal took ${patternMs.toFixed(1)}ms`);
    samples.push({ count, tailMs, prependMs, appendMs, appendedTailMs, patternMs });
  }
  for (const operation of ["tailMs", "prependMs", "appendMs", "appendedTailMs", "patternMs"]) {
    assert.ok(samples[2][operation] <= samples[1][operation] * 3.5 + 100,
      `${operation} grew too quickly: ${JSON.stringify(samples)}`);
  }
  t.diagnostic(JSON.stringify(samples));
});

test("canonical Lists share immutable suffixes and preserve independent branches", () => {
  const nested = { value: 1 };
  const source = [Object.freeze({ nested }), 2, 3];
  const original = list(source);
  assert.equal(list(source), original, "a host array normalizes once");
  assert.equal(list(original), original);
  assert.equal(Array.isArray(original), false, "canonical List is not a mutable Array shell");
  assert.ok(runtime.isList(original));
  assert.ok(Object.isFrozen(original));
  assert.equal(runtime.freeze(original), original);
  assert.deepEqual(Object.keys(original), [], "virtual numeric reads are not frozen own properties");
  assert.throws(() => { original[0] = 99; }, TypeError);
  assert.throws(() => { original.length = 0; }, TypeError);
  assert.throws(() => Object.defineProperty(original, "0", { value: 99 }), TypeError);
  assert.throws(() => { nested.value = 99; }, TypeError);
  assert.throws(() => source.push(4), TypeError);
  const suffix = runtime.listDrop(original, 1);
  const left = List.prepend(0, original);
  const right = List.append(4, original);
  assert.ok(eq(original, [source[0], 2, 3]));
  assert.ok(eq(suffix, [2, 3]));
  assert.ok(eq(left, [0, source[0], 2, 3]));
  assert.ok(eq(right, [source[0], 2, 3, 4]));
  assert.ok(eq(runtime.listDrop(left, 2), suffix));
  const adapter = original.slice();
  adapter.push(5);
  assert.equal(original.length, 3);
});

test("mixed persistent queue operations and branches match ordinary sequence semantics", () => {
  let sequence = list([]);
  let expected = [];
  const branches = [];
  for (let index = 0; index < 12_000; index++) {
    const operation = (index * 7919) % 7;
    if (operation < 3) {
      sequence = List.append(index, sequence);
      expected.push(index);
    } else if (operation < 5) {
      sequence = List.prepend(index, sequence);
      expected.unshift(index);
    } else if (expected.length !== 0) {
      sequence = List.tail(sequence).value;
      expected.shift();
    }
    if (index % 997 === 0) branches.push([sequence, expected.slice()]);
  }
  assert.deepEqual(Array.from(sequence), expected);
  for (const [branch, values] of branches) {
    assert.deepEqual(Array.from(branch), values);
    assert.deepEqual(Array.from(List.append(-1, branch)), [...values, -1]);
    assert.deepEqual(Array.from(List.prepend(-1, branch)), [-1, ...values]);
  }
});

test("List labels, iteration, safe indexing, ADTs and structural equality stay compatible", () => {
  const values = List.prepend(1, List.append(3, list([2])));
  assert.deepEqual(List.head(values), Some(1));
  assert.deepEqual(List.last(values), Some(3));
  assert.equal(List.head(list([])), None);
  assert.equal(List.tail(list([])), None);
  assert.deepEqual(List.length(values), Ok(3));
  assert.ok(eq(List.map(values, (value) => value * 2), [2, 4, 6]));
  assert.ok(eq(List.filter(values, (value) => value % 2 ? Keep : Drop), [1, 3]));
  assert.ok(eq(List.reverse(values), [3, 2, 1]));
  assert.ok(eq(List.dropLast(values), [1, 2]));
  assert.ok(eq(List.sort(list([3, 1, 2]), (a, b) => a < b ? Less : a === b ? Equal : Greater), values));
  assert.deepEqual(List.find(list([Some(1)]), Some(1)), Some(Some(1)));
  assert.deepEqual(runtime.index(values, 1), Some(2));
  assert.equal(runtime.index(values, -1), None);
  assert.equal(runtime.index(values, 3), None);
  assert.equal(values[1], 2);
  assert.equal(runtime.listAt(values, 0), 1);
  assert.equal(runtime.inspect(values), "[1, 2, 3]");
  assert.equal(runtime.string(list(["a", "b", "c"]), list(["1", "2"])), "a1b2c");
  assert.equal(eq(values, { length: 3 }), false);
  assert.equal(eq(values, list([1, 2, 4])), false);
  assert.throws(() => list(new Set([1])), TypeError);
  assert.throws(() => runtime.listDrop(values, -1), TypeError);
  assert.throws(() => runtime.listDrop(values, 0.5), TypeError);
  assert.throws(() => runtime.index(values, 0.5));
  assert.throws(() => List.filter(values, () => true), TypeError);
  assert.throws(() => List.sort(values, () => 0), TypeError);
});

test("wire, JSON values, Bytes and Dict boundaries recognize canonical Lists", () => {
  const values = List.append(Some(3), list([Some(1), Some(2)]));
  assert.equal(runtime.structuralKey(values), '[C"Some"{"value":n1},C"Some"{"value":n2},C"Some"{"value":n3}]');
  assert.equal(JSON.stringify(list([1, 2, 3])), "[1,2,3]");
  const parsed = JsonValue.parse("[1,{\"x\":[2,3]}]");
  assert.ok(runtime.isOk(parsed));
  assert.equal(Array.isArray(parsed.value.value), false);
  assert.equal(JsonValue.stringify(parsed.value).value, "[1,{\"x\":[2,3]}]");
  const jsonArray = runtime.payloadCtor("JsonArray", List.append(runtime.payloadCtor("JsonInt", 2), list([runtime.payloadCtor("JsonInt", 1)])));
  assert.equal(JsonValue.stringify(jsonArray).value, "[1,2]");
  assert.deepEqual(Bytes.fromIntList(list([0, 255])).value, Uint8Array.of(0, 255));
  assert.ok(runtime.isErr(Bytes.fromIntList(list([0, 256]))));
  assert.ok(runtime.isErr(Bytes.fromIntList(list([-1]))));
  assert.deepEqual(Bytes.u8List(list([0, 255, 256, -1])), Uint8Array.of(0, 255, 0, 255));
  assert.ok(eq(Bytes.toIntList(Uint8Array.of(1, 2, 3)), [1, 2, 3]));
  assert.equal(Array.isArray(Bytes.toIntList(Uint8Array.of(1))), false);
  assert.deepEqual(Bytes.concatAll(List.append(Uint8Array.of(3), list([Uint8Array.of(1, 2)]))), Uint8Array.of(1, 2, 3));
  assert.throws(() => Bytes.fromIntList({ length: 1, 0: 1 }), TypeError);
  assert.throws(() => Bytes.fromIntList(list(["1"])), TypeError);
  assert.throws(() => Bytes.concatAll({ length: 0 }), TypeError);
  assert.throws(() => Bytes.concatAll(list([1])), TypeError);
  const set = SetValue.from(List.append(2, list([1, 1])));
  assert.ok(eq(SetValue.toList(set), [1, 2]));
  assert.equal(Array.isArray(SetValue.toList(set)), false);
  const dict = Dict.from(List.append(Dict.Entry(list([3]), "right"), list([Dict.Entry(values, "left")]))).value;
  assert.deepEqual(Dict.get(dict, list([Some(1), Some(2), Some(3)])), Some("left"));
  assert.ok(runtime.isList(Dict.toList(dict)));
  assert.equal(Array.isArray(Dict.toList(dict)), false);
  assert.equal(runtime.ctorName(Dict.from(list([Dict.Entry(list([1]), 1), Dict.Entry([1], 2)])).value), "DuplicateKey");
});

test("reactive projections track List numeric reads, iteration and pattern suffixes", () => {
  const store = createStore({ values: list([10, 20, 30]) });
  const first = selectStore(store, (model) => runtime.listAt(model.values, 0));
  const folded = selectStore(store, (model) => List.fold(model.values, 0, (sum, value) => sum + value));
  const suffix = selectStore(store, (model) => List.head(runtime.listDrop(model.values, 1)).value);
  const notices = [0, 0, 0];
  for (const [index, signal] of [first, folded, suffix].entries()) subscribeSignal(signal, () => { notices[index]++; });
  assert.ok(replaceStore(store, { values: list([10, 21, 30]) }));
  assert.deepEqual(notices, [0, 1, 1]);
  assert.equal(currentSignal(first), 10);
  assert.equal(currentSignal(folded), 61);
  assert.equal(currentSignal(suffix), 21);
  assert.ok(replaceStore(store, { values: list([10, 21, 30, 40]) }));
  assert.equal(currentSignal(folded), 101);
});

test("WebSocket receives a real host Array when its Uno protocols are persistent", () => {
  const descriptor = Object.getOwnPropertyDescriptor(globalThis, "WebSocket");
  let received;
  class Transport {
    constructor(_url, protocols) { received = protocols; this.listeners = new Map(); }
    addEventListener(name, listener) { this.listeners.set(name, listener); }
    close(code, reason) { this.listeners.get("close")({ code, reason, wasClean: true }); }
  }
  Object.defineProperty(globalThis, "WebSocket", { configurable: true, value: Transport });
  try {
    const socket = open("wss://example.test/socket", List.append("two", list(["one"])), () => {});
    assert.ok(runtime.isOk(socket));
    assert.deepEqual(received, ["one", "two"]);
    assert.ok(runtime.isOk(close(socket.value, 1000, "done")));
    assert.ok(runtime.isErr(open("wss://example.test/socket", list([1]), () => {})));
  } finally {
    if (descriptor) Object.defineProperty(globalThis, "WebSocket", descriptor);
    else delete globalThis.WebSocket;
  }
});

test("HTTP header conversion consumes and produces canonical Lists", async () => {
  const descriptor = Object.getOwnPropertyDescriptor(globalThis, "fetch");
  let received;
  Object.defineProperty(globalThis, "fetch", { configurable: true, value: async (_url, options) => {
    received = options.headers;
    return { status: 200, statusText: "OK", url: "https://example.test/", headers: new Headers({ "x-result": "yes" }), text: async () => "ok" };
  } });
  try {
    const response = await fetchHttp("GET", "https://example.test/", List.append({ name: "x-two", value: "2" }, list([{ name: "x-one", value: "1" }])), runtime.None);
    assert.ok(runtime.isOk(response));
    assert.ok(received instanceof Headers);
    assert.deepEqual([...received], [["x-one", "1"], ["x-two", "2"]]);
    assert.equal(Array.isArray(response.value.headers), false);
    assert.ok(eq(response.value.headers, [runtime.shapeCtor("Header", { name: "x-result", value: "yes" })]));
    assert.ok(runtime.isErr(await fetchHttp("GET", "https://example.test/", {}, runtime.None)));
  } finally {
    if (descriptor) Object.defineProperty(globalThis, "fetch", descriptor);
    else delete globalThis.fetch;
  }
});

test("latest List owns current storage without retaining consumed history", (t) => {
  const runtimeUrl = new URL("../lib/runtime/uno_runtime.mjs", import.meta.url).href;
  const source = `
    import assert from "node:assert/strict";
    import { list, listDrop } from ${JSON.stringify(runtimeUrl)};
    async function collect() {
      for (let attempt = 0; attempt < 4; attempt++) {
        await new Promise((resolve) => setImmediate(resolve));
        global.gc();
      }
    }
    await collect();
    const baseline = process.memoryUsage().heapUsed;
    let latest = list([]);
    let predecessor;
    let consumedElement;
    for (let index = 0; index < 100000; index++) {
      if (index === 50000) predecessor = new WeakRef(latest);
      const item = { index };
      if (index === 0) consumedElement = new WeakRef(item);
      latest = latest.append(item);
    }
    await collect();
    const first = process.memoryUsage().heapUsed - baseline;
    assert.equal(predecessor.deref(), undefined, "append retained its predecessor shell");
    for (let index = 100000; index < 200000; index++) latest = latest.append({ index });
    await collect();
    const second = process.memoryUsage().heapUsed - baseline;
    assert.ok(first < 512 * 100000, "100k List storage exceeded its linear budget");
    assert.ok(second < first * 2.8 + 1048576, "doubling List storage grew faster than linearly");
    for (let index = 0; index < 200000; index++) latest = listDrop(latest, 1);
    await collect();
    const consumed = process.memoryUsage().heapUsed - baseline;
    assert.equal(latest.length, 0);
    assert.equal(consumedElement.deref(), undefined, "consumed queue retained its first element");
    // The deep-freeze WeakSet keeps its high-water hash-table capacity even
    // after its weak entries die. Bound that bookkeeping separately from the
    // element/stream storage and check actual liveness above.
    assert.ok(consumed < 12 * 1048576, "consumed queue retained element/rotation history");
    console.log(JSON.stringify({ first, second, consumed }));
  `;
  const result = spawnSync(process.execPath, ["--expose-gc", "--input-type=module", "-e", source], { encoding: "utf8", timeout: 20_000 });
  assert.equal(result.status, 0, result.stderr || result.error?.message);
  t.diagnostic(result.stdout.trim());
});


test("opaque DOM bindings remain live when VNodes enter immutable Lists", async () => {
  const store = createStore({ name: "before", items: Dict.literal([[1, "one"]]) });
  const label = textSignal(selectStore(store, (model) => model.name), (value) => value);
  const repeated = eachSignal(selectStore(store, (model) => model.items), (_key, row) =>
    runtime.shapeCtor("Text", { value: snapshotStore(row) }));
  list([label, repeated]);
  assert.equal(Object.isFrozen(label.binding), false);
  assert.equal(Object.isFrozen(repeated.repeat), false);
  let updates = 0;
  const detach = label.binding.attach(() => updates++);
  replaceStore(store, { name: "after", items: Dict.insert(snapshotStore(store).items, 2, "two") });
  await Promise.resolve();
  assert.equal(label.binding.current, "after");
  assert.equal(updates, 1);
  repeated.repeat.reconcile(Dict.literal([[2, "new row"]]));
  assert.equal(repeated.repeat.rows.length, 1);
  detach();
});
