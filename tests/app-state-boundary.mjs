import assert from "node:assert/strict";
import { pathToFileURL } from "node:url";
import * as appHost from "../packages/web/browser/app_shim.mjs";
import { isErr, isOk } from "../lib/runtime/uno_runtime.mjs";

// The document is the external browser boundary. Schema/codec production code
// remains real in the compiled-Todo checks below.
function script(text, type = "application/uno-state", tagName = "SCRIPT") {
  return { textContent: text, tagName, getAttribute: (name) => name === "type" ? type : null };
}

export function checkHostStateBoundary() {
  const original = Object.getOwnPropertyDescriptor(globalThis, "document");
  try {
    delete globalThis.document;
    const absentDocument = appHost.readState("uno-state");
    assert(isErr(absentDocument));
    assert.match(absentDocument.value.message, /browser document/);

    let element = null;
    globalThis.document = { getElementById: () => element };
    for (const [value, message] of [
      [null, /missing resume state/],
      [script(""), /empty resume state/],
      [script(" \n\t"), /empty resume state/],
      [script(null), /empty resume state/],
      [script("{}", "application/json"), /application\/uno-state script/],
      [script("{}", "application/uno-state", "DIV"), /application\/uno-state script/],
    ]) {
      element = value;
      const result = appHost.readState("uno-state");
      assert(isErr(result));
      assert.equal(result.value.path, "uno-state");
      assert.match(result.value.message, message);
    }

    // Host I/O must pass text through unchanged; it has no authority to create
    // a Model or revive constructor names, even when the text is malformed.
    for (const text of ["  {\"tag\":\"Model\",\"items\":false}  ", "{broken"]) {
      element = script(text);
      const result = appHost.readState("uno-state");
      assert(isOk(result));
      assert.equal(result.value, text);
    }
    for (const [root, ready] of [
      [null, false],
      [{ getAttribute: () => null, childNodes: [1] }, false],
      [{ getAttribute: () => "1", childNodes: [] }, false],
      [{ getAttribute: () => "1", childNodes: [1] }, true],
    ]) {
      globalThis.document.querySelector = () => root;
      assert.equal(appHost.hasSsrRoot("#app"), ready);
    }
    assert.deepEqual(Object.keys(appHost).sort(), ["hasSsrRoot", "jsStringLiteral", "readState"]);
    assert.equal(appHost.jsStringLiteral('"\n\\'), JSON.stringify('"\n\\'));
    for (const text of ["<!--<script>", "</ScRiPt>", "<", "%3c", "🙂\u0000\r\n"]) {
      const literal = appHost.jsStringLiteral(text);
      assert(!literal.includes("<"), "inline JavaScript string cannot enter HTML script tokenizer states");
      assert.equal(JSON.parse(literal), text, "JavaScript string literal preserves its value");
    }
  } finally {
    if (original) Object.defineProperty(globalThis, "document", original);
    else delete globalThis.document;
  }
}

export function checkTodoStateBoundary(todo, scriptState) {
  const rendered = todo.renderSsr(todo.initial);
  assert(isOk(rendered), "real Todo renderer must encode the initial model");
  const match = rendered.value.match(/<script type="application\/uno-state" id="uno-state">([\s\S]*?)<\/script>/);
  assert(match, "state script must be present");
  const decoded = scriptState.decode(match[1]);
  assert(isOk(decoded), "SSR state must use the canonical portable frame");
  const initial = JSON.parse(decoded.value);
  assert.deepEqual(Object.keys(initial).sort(), ["draft", "items", "nextId"]);
  assert(Array.isArray(initial.items), "wire uses ordered todo list, not private Dict layout");
  assert.deepEqual(initial.items.map((todo) => todo.id), [1, 2]);
  assert(!match[1].includes('"tag"'), "no constructor-name resurrection protocol");

  const original = Object.getOwnPropertyDescriptor(globalThis, "document");
  const originalError = console.error;
  const errors = [];
  console.error = (...args) => errors.push(args.join(" "));
  try {
    let element;
    let domTouches = 0;
    globalThis.document = {
      getElementById: () => element,
      querySelector: () => {
        domTouches += 1;
        throw new Error("invalid state must not mount or repaint DOM");
      },
    };
    function framed(text) {
      const encoded = scriptState.encode(text);
      assert(isOk(encoded), "invalid model fixture must still have a valid state frame");
      return script(encoded.value);
    }
    const invalid = [
      [null, /missing resume state/],
      [script(""), /empty resume state/],
      [script("{}"), /uno-state-v1/],
      [script("uno-state-v2:{}"), /uno-state-v1/],
      [script("uno-state-v1:<"), /unescaped/],
      [script("uno-state-v1:%"), /truncated/],
      [script("uno-state-v1:%3C"), /invalid script state escape/],
      [framed("{broken"), /todo resume failed/],
      [framed("null"), /expected object/],
      [framed("{}"), /missing field/],
      [framed(JSON.stringify({ ...initial, nextId: "3" })), /nextId/],
      [framed(JSON.stringify({ ...initial, items: false })), /items/],
      [framed(JSON.stringify({ ...initial, draft: 7 })), /draft/],
      [framed(JSON.stringify({ ...initial, tag: "Model" })), /unknown field/],
      [framed(JSON.stringify({ ...initial, extra: true })), /unknown field/],
      [framed(JSON.stringify({ ...initial, items: [{ ...initial.items[0], done: "false" }] })), /items\[0\]\.done/],
      [framed(JSON.stringify({ ...initial, items: [initial.items[0], initial.items[0]] })), /duplicate todo id/],
      [framed(JSON.stringify({ ...initial, nextId: 0 })), /positive nextId/],
      [framed(JSON.stringify({ ...initial, nextId: 2 })), /below nextId/],
      [framed(JSON.stringify({ ...initial, items: [{ ...initial.items[0], id: -1 }] })), /positive/],
      [framed('{"nextId":3,"nextId":4,"items":[],"draft":""}'), /todo resume failed/],
    ];
    for (const [state, message] of invalid) {
      element = state;
      const before = errors.length;
      todo.boot("#app");
      const logged = errors.slice(before).join("\n");
      assert.match(logged, message, "each rejected resume logs its reason");
      assert.match(logged, /uno-state/);
      assert.equal(domTouches, 0, "invalid state leaves SSR DOM and listeners untouched");
    }

    const badServerModel = todo.Model(0, todo.initial.items, todo.initial.draft);
    const before = errors.length;
    const badRendered = todo.renderSsr(badServerModel);
    assert(isErr(badRendered), "invalid server state must fail before emitting HTML");
    assert.equal(badRendered.value.path, "nextId");
    assert(errors.length > before, "SSR encoding failure is logged");
  } finally {
    console.error = originalError;
    if (original) Object.defineProperty(globalThis, "document", original);
    else delete globalThis.document;
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  checkHostStateBoundary();
  if (process.argv[2]) {
    const todoUrl = pathToFileURL(process.argv[2]);
    const stateUrl = process.argv[3] ? pathToFileURL(process.argv[3]) : new URL("./pkg/web/script_state.mjs", todoUrl);
    checkTodoStateBoundary(await import(todoUrl), await import(stateUrl));
    process.stdout.write("app state boundary: host + compiled Todo codec ok\n");
  } else {
    process.stdout.write("app state boundary: host I/O ok (compiled Todo not supplied)\n");
  }
}
