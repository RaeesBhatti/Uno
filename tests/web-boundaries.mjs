import assert from "node:assert/strict";
import { createHmac, pbkdf2Sync, webcrypto } from "node:crypto";
import { test } from "node:test";
import * as runtime from "../lib/runtime/uno_runtime.mjs";
import { isCtor, isErr, isOk } from "../lib/runtime/uno_runtime.mjs";
import { createStore, currentSignal, replaceStore, selectStore } from "../packages/web/browser/reactive_shim.mjs";
import * as Dict from "../lib/runtime/std/uno/dict.web.mjs";
import { observe } from "../lib/std/uno/ffi/storage_shim.mjs";
import {
  decodeBase64 as decodePortableBase64,
  hmacSha256Sync,
  pbkdf2Sha256,
  pbkdf2Sha256Sync,
} from "../lib/runtime/std/uno/crypto_kernel.mjs";
import { decodeBase64, encodeBase64, randomBytes } from "../lib/std/web/crypto_shim.mjs";
import { close, openSameOrigin } from "../lib/std/web/net/ws_shim.mjs";

// Replace only the external transport; URL parsing and the exported shims stay real.
class Transport {
  static opened = [];

  constructor(url, protocols) {
    this.url = url;
    this.protocols = protocols;
    this.listeners = new Map();
    Transport.opened.push(this);
  }

  addEventListener(name, receive) {
    this.listeners.set(name, receive);
  }

  close(code, reason) {
    this.listeners.get("close")({ code, reason, wasClean: true });
  }
}

test("same-origin WebSocket preserves HTTP/HTTPS document host and port", () => {
  const locationDescriptor = Object.getOwnPropertyDescriptor(globalThis, "location");
  const transportDescriptor = Object.getOwnPropertyDescriptor(globalThis, "WebSocket");
  Object.defineProperty(globalThis, "WebSocket", { configurable: true, value: Transport });
  try {
    for (const [href, endpoint] of [
      ["http://app.example/document", "ws://app.example"],
      ["https://app.example/document", "wss://app.example"],
      ["http://app.example:8080/document", "ws://app.example:8080"],
      ["https://app.example:8443/document", "wss://app.example:8443"],
      ["https://[::1]:8443/document", "wss://[::1]:8443"],
    ]) {
      Object.defineProperty(globalThis, "location", { configurable: true, value: { href } });
      for (const path of ["/chat?room=uno", "/%2F%2Fattacker.example/chat", "/room/../chat"]) {
        const count = Transport.opened.length;
        const result = openSameOrigin(path, ["uno"], () => {});
        assert.ok(isOk(result), `${href} + ${path} must connect`);
        assert.equal(Transport.opened.length, count + 1);
        const transport = Transport.opened.at(-1);
        assert.equal(transport.url, new URL(path, endpoint).href);
        assert.deepEqual(transport.protocols, ["uno"]);
        assert.ok(isOk(close(result.value, 1000, "done")));
      }
    }
  } finally {
    if (locationDescriptor) Object.defineProperty(globalThis, "location", locationDescriptor);
    else delete globalThis.location;
    if (transportDescriptor) Object.defineProperty(globalThis, "WebSocket", transportDescriptor);
    else delete globalThis.WebSocket;
  }
});

test("same-origin WebSocket rejects URL normalization that changes the origin", () => {
  const locationDescriptor = Object.getOwnPropertyDescriptor(globalThis, "location");
  const transportDescriptor = Object.getOwnPropertyDescriptor(globalThis, "WebSocket");
  Object.defineProperty(globalThis, "WebSocket", { configurable: true, value: Transport });
  try {
    for (const href of ["http://app.example/document", "https://app.example:8443/document"]) {
      Object.defineProperty(globalThis, "location", { configurable: true, value: { href } });
      for (const path of [
        "/\\attacker.example/chat",
        "/\n/attacker.example/chat",
        "/\r/attacker.example/chat",
        "/\t/attacker.example/chat",
        "//attacker.example/chat",
        "chat",
        "/\\[invalid/chat",
      ]) {
        const count = Transport.opened.length;
        const result = openSameOrigin(path, [], () => {});
        assert.ok(isErr(result), `${JSON.stringify(path)} must be rejected`);
        assert.ok(result.value.message.length > 0);
        assert.equal(Transport.opened.length, count, "rejection must precede transport creation");
      }
    }
  } finally {
    if (locationDescriptor) Object.defineProperty(globalThis, "location", locationDescriptor);
    else delete globalThis.location;
    if (transportDescriptor) Object.defineProperty(globalThis, "WebSocket", transportDescriptor);
    else delete globalThis.WebSocket;
  }
});

test("same-origin WebSocket requires an HTTP/HTTPS document location", () => {
  const locationDescriptor = Object.getOwnPropertyDescriptor(globalThis, "location");
  const transportDescriptor = Object.getOwnPropertyDescriptor(globalThis, "WebSocket");
  Object.defineProperty(globalThis, "WebSocket", { configurable: true, value: Transport });
  try {
    for (const href of [undefined, "file:///document", "data:text/plain,uno", "blob:https://app.example/id", "ws://app.example/document", "invalid"]) {
      Object.defineProperty(globalThis, "location", { configurable: true, value: { href } });
      const count = Transport.opened.length;
      const result = openSameOrigin("/chat", [], () => {});
      assert.ok(isErr(result), `${href} must be rejected`);
      assert.equal(Transport.opened.length, count);
    }
  } finally {
    if (locationDescriptor) Object.defineProperty(globalThis, "location", locationDescriptor);
    else delete globalThis.location;
    if (transportDescriptor) Object.defineProperty(globalThis, "WebSocket", transportDescriptor);
    else delete globalThis.WebSocket;
  }
});

for (const [name, decode] of [["web", decodeBase64], ["portable", decodePortableBase64]]) {
  test(`${name} base64 accepts portable padded RFC vectors`, () => {
    for (const [encoded, plain] of [["", ""], ["Zg==", "f"], ["Zm8=", "fo"], ["Zm9v", "foo"], ["Zm9vYg==", "foob"], ["Zm9vYmE=", "fooba"], ["Zm9vYmFy", "foobar"]]) {
      const decoded = decode(encoded);
      assert.ok(isOk(decoded), encoded);
      assert.deepEqual(decoded.value, new TextEncoder().encode(plain));
    }
    // The native portable decoder accepts nonzero unused bits; preserve that contract.
    assert.deepEqual(decode("/x==").value, new Uint8Array([255]));
    assert.deepEqual(decode("//9=").value, new Uint8Array([255, 255]));
    const allBytes = Uint8Array.from({ length: 256 }, (_, index) => index);
    assert.deepEqual(decode(encodeBase64(allBytes)).value, allBytes);
  });

  test(`${name} base64 rejects non-ASCII characters in every quartet position`, () => {
    for (const character of ["Ā", "é", "😀", "\0", "?"]) {
      for (let index = 0; index < 4; index++) {
        const encoded = "AAAA".slice(0, index) + character + "AAAA".slice(index + 1);
        assert.ok(isErr(decode(encoded)), JSON.stringify(encoded));
      }
    }
  });

  test(`${name} base64 rejects malformed padding`, () => {
    for (const encoded of ["====", "AAAA====", "=AAA", "AA=A", "A===", "Zg===", "Zg==AAAA", "Zm8=AAAA", "AA==AA==", "AA=", "AA==\n"]) {
      assert.ok(isErr(decode(encoded)), JSON.stringify(encoded));
    }
  });

  test(`${name} base64 rejects whitespace and incomplete quartets`, () => {
    for (const encoded of ["A", "AA", "AAA", "Zg", "Zm8", " Zg==", "Zg== ", "Z g==", "Zg==\r\n", "\t", "\u00a0Zg==", "AA-A", "AA_A"]) {
      assert.ok(isErr(decode(encoded)), JSON.stringify(encoded));
    }
  });

  test(`${name} base64 round trips the existing 1 MiB bounded-codec case`, () => {
    const bytes = Uint8Array.from({ length: 1_048_576 }, (_, index) => index & 255);
    const decoded = decode(encodeBase64(bytes));
    assert.ok(isOk(decoded));
    assert.deepEqual(decoded.value, bytes);
  });
}

test("web base64 retains the nominal CryptoError at its public boundary", () => {
  const decoded = decodeBase64("====");
  assert.ok(isErr(decoded));
  assert.ok(isCtor(decoded.value, "CryptoError"));
  assert.ok(decoded.value.message.includes("invalid base64"));
});

test("web random bytes supports requests beyond the real Web Crypto per-call quota", () => {
  const cryptoDescriptor = Object.getOwnPropertyDescriptor(globalThis, "crypto");
  Object.defineProperty(globalThis, "crypto", { configurable: true, value: webcrypto });
  try {
    for (const count of [0, 1, 65_536, 65_537, 1_048_576]) {
      const bytes = randomBytes(count);
      assert.ok(bytes instanceof Uint8Array);
      assert.equal(bytes.length, count);
    }
  } finally {
    if (cryptoDescriptor) Object.defineProperty(globalThis, "crypto", cryptoDescriptor);
    else delete globalThis.crypto;
  }
});

test("web random bytes rejects invalid counts instead of returning empty or partial bytes", () => {
  for (const count of [-1, 1.5, Number.NaN, 67_108_865]) {
    assert.throws(() => randomBytes(count), /crypto.randomBytes: count must be between 0 and 67108864/);
  }
});

test("constructor identity is separate from payload fields named tag", () => {
  const tagged = runtime.shapeCtor("Tagged", { tag: "user value" });
  assert.equal(isCtor(tagged, "Tagged"), true);
  assert.equal(isCtor(tagged, "Other"), false);
  assert.equal(runtime.ctorName(tagged), "Tagged");
  assert.equal(runtime.ctorHasArity(tagged, 1), true);
  assert.equal(runtime.ctorArg(tagged, 0), "user value");
  assert.equal(tagged.tag, "user value");
  assert.deepEqual(Object.keys(tagged), ["tag"]);
  assert.equal(runtime.inspect(tagged), 'Tagged(tag: "user value")');

  // Same payload names and values, different constructor: never equal.
  assert.equal(runtime.eq(tagged, runtime.shapeCtor("Tagged", { tag: "user value" })), true);
  assert.equal(runtime.eq(tagged, runtime.shapeCtor("Other", { tag: "user value" })), false);
  assert.equal(runtime.eq(tagged, runtime.record({ tag: "user value" })), false);
  assert.equal(runtime.eq(runtime.nullaryCtor("A"), runtime.nullaryCtor("B")), false);
  assert.equal(runtime.eq(runtime.payloadCtor("A", 1), runtime.payloadCtor("B", 1)), false);

  // The old `tag` discriminator and the unrelated Symbol value are plain data.
  const forged = Object.freeze({ tag: Symbol.for("uno.ctor.Tagged"), value: 1 });
  assert.equal(isCtor(forged, "Tagged"), false);
  assert.equal(runtime.isSome(Object.freeze({ tag: Symbol.for("uno.ctor.Some"), value: 1 })), false);
  assert.throws(() => runtime.ctorArg(forged, 0), /non-constructor/);
  assert.throws(() => runtime.ctorHasArity(forged, 1), /non-constructor/);
  assert.throws(() => runtime.ctorName(forged), /non-constructor/);
  assert.throws(() => runtime.ctorArg(tagged, 1), /out of range/);
  const malformed = Object.freeze({ [Symbol.for("uno.ctor.identity")]: "Tagged" });
  assert.throws(() => isCtor(malformed, "Tagged"), /malformed constructor identity/);

  assert.equal(runtime.isSome(runtime.Some(1)), true);
  assert.equal(runtime.isSome(runtime.payloadCtor("Some", 1)), true);
  assert.equal(runtime.isOk(runtime.Err(1)), false);
  assert.equal(runtime.isNone(runtime.None), true);
});

test("structural keys follow eq, separate constructors from fields, and reject illegal keys", () => {
  const key = runtime.structuralKey;
  const tagged = runtime.shapeCtor("Tagged", { tag: "Other", constructor: 1, $ctor: 2 });
  assert.equal(key(tagged), key(runtime.shapeCtor("Tagged", { $ctor: 2, constructor: 1, tag: "Other" })));
  assert.equal(key(runtime.record({ a: 1, b: 2 })), key(runtime.record({ b: 2, a: 1 })));

  const distinct = [
    tagged,
    runtime.shapeCtor("Other", { tag: "Other", constructor: 1, $ctor: 2 }),
    runtime.record({ tag: "Other", constructor: 1, $ctor: 2 }),
    runtime.shapeCtor("Tagged", { tag: "Other", constructor: 1, $ctor: 3 }),
    runtime.nullaryCtor("A"), runtime.nullaryCtor("B"), runtime.record({}),
    runtime.list([]), runtime.list([1]), runtime.list(["1"]), runtime.list([runtime.list([])]),
    new Uint8Array([1, 2]), new Uint8Array([1]), new Uint8Array([]),
    "", "1", 1, 0, true, false, null, "T", "z",
    runtime.list(["a,b"]), runtime.list(["a", "b"]),
  ];
  const keys = distinct.map(key);
  assert.equal(runtime.eq(-0, 0), true);
  assert.equal(key(runtime.list([-0])), key(runtime.list([0])));
  assert.equal(new Set(keys).size, distinct.length);
  for (const [i, left] of distinct.entries()) {
    for (const [j, right] of distinct.entries()) {
      if (i !== j) {
        assert.equal(runtime.eq(left, right), keys[i] === keys[j], `eq agrees with key for ${keys[i]} / ${keys[j]}`);
      }
    }
  }

  for (const illegal of [undefined, Number.NaN, Infinity, -Infinity, 1n, Symbol("x"), () => 1,
    new Uint16Array(1), { [Symbol.for("uno.host.handle")]: true }, runtime.record({ nested: undefined })]) {
    assert.throws(() => key(illegal), TypeError);
  }
  // Bytes compare by content across independent buffers; look-alikes never match.
  const bytes = Uint8Array.of(1, 2);
  assert.equal(runtime.eq(bytes, Uint8Array.of(1, 2)), true);
  assert.equal(key(bytes), key(new Uint8Array(new Uint8Array([9, 1, 2]).buffer, 1, 2)));
  assert.equal(runtime.eq(bytes, new Uint8Array(new Uint8Array([9, 1, 2]).buffer, 1, 2)), true);
  assert.equal(runtime.eq(bytes, Uint8Array.of(1, 3)), false);
  assert.equal(runtime.eq(bytes, Uint8Array.of(1)), false);
  assert.equal(runtime.eq(Uint8Array.of(), Uint8Array.of()), true);
  for (const lookalike of [runtime.record({ 0: 1, 1: 2 }), runtime.list([1, 2]), runtime.shapeCtor("Bytes", { 0: 1, 1: 2 }), runtime.record({})]) {
    assert.equal(runtime.eq(bytes, lookalike), false);
    assert.equal(runtime.eq(lookalike, bytes), false);
    assert.notEqual(key(bytes), key(lookalike));
  }
  assert.equal(runtime.eq(Uint8Array.of(1), runtime.record({ 0: 1 })), false);
  assert.equal(runtime.eq(runtime.record({ 0: 1 }), Uint8Array.of(1)), false);
  assert.equal(runtime.eq(Uint8Array.of(), runtime.record({})), false);
  const byteDict = Dict.literal([[Uint8Array.of(7), "v"]]);
  assert.equal(runtime.isSome(Dict.get(byteDict, new Uint8Array(new Uint8Array([0, 7]).buffer, 1, 1))), true);
  assert.equal(runtime.isNone(Dict.get(byteDict, runtime.record({ 0: 7 }))), true);
  const repeated = Dict.from(runtime.list([Dict.Entry(Uint8Array.of(7), 1), Dict.Entry(Uint8Array.of(7), 2)]));
  assert.equal(runtime.isErr(repeated) && runtime.ctorName(repeated.value), "DuplicateKey");

  const cyclic = {};
  cyclic.self = cyclic;
  assert.throws(() => key(cyclic), /cyclic/);
  const shared = runtime.record({ x: 1 });
  assert.doesNotThrow(() => key(runtime.list([shared, shared])));
  for (const retired of ["toWire", "fromWire"]) assert.equal(retired in runtime, false);
});

test("shims construct canonical constructors at the host boundary", () => {
  const storage = { [Symbol.for("uno.host.handle")]: true, active: true, bytes: null };
  const observed = observe(storage);
  assert.ok(isCtor(observed, "NullStorage"));
  assert.equal(observed.storage, storage);
  assert.equal(Object.isFrozen(storage), false);
});

test("reactive projections observe constructor identity changes with identical fields", () => {
  const store = createStore(Object.freeze({ value: runtime.shapeCtor("Left", { x: 1 }) }));
  let runs = 0;
  const side = selectStore(store, (model) => {
    runs += 1;
    return isCtor(model.value, "Left");
  });
  assert.equal(currentSignal(side), true);
  replaceStore(store, Object.freeze({ value: runtime.shapeCtor("Right", { x: 1 }) }));
  assert.equal(currentSignal(side), false);
  assert.equal(runs, 2);
});

test("synchronous HMAC and PBKDF2 accept the whole 64 MiB input range", async () => {
  const limit = 67_108_864;
  const password = new TextEncoder().encode("password");
  const largest = new Uint8Array(limit + 1).fill(7);
  // 64 MiB less 67 bytes is the first salt whose HMAC message passes 64 MiB.
  for (const length of [0, 4, limit - 67, limit]) {
    const salt = largest.subarray(0, length);
    const expected = new Uint8Array(pbkdf2Sync(password, salt, 2, 32, "sha256"));
    assert.deepEqual(pbkdf2Sha256Sync(password, salt, 2, 32).value, expected, `synchronous salt ${length}`);
    assert.deepEqual((await pbkdf2Sha256(password, salt, 2, 32)).value, expected, `asynchronous salt ${length}`);
  }
  const data = largest.subarray(0, limit);
  assert.deepEqual(hmacSha256Sync(password, data).value, new Uint8Array(createHmac("sha256", password).update(data).digest()));
  assert.deepEqual(pbkdf2Sha256Sync(data, password, 1, 32).value, new Uint8Array(pbkdf2Sync(data, password, 1, 32, "sha256")));

  assert.match(hmacSha256Sync(password, largest).value.message, /crypto\.hmacSha256Sync: input exceeds 64 MiB/);
  for (const [name, derive] of Object.entries({ pbkdf2Sha256, pbkdf2Sha256Sync })) {
    for (const [secret, salt, iterations, keyLength, message] of [
      [password, largest, 1, 32, "password and salt must each fit within 64 MiB"],
      [largest, password, 1, 32, "password and salt must each fit within 64 MiB"],
      [password, password, 0, 32, "iterations must be between 1 and 1000000"],
      [password, password, 1, 1025, "keyLength must be between 1 and 1024"],
    ]) {
      const result = await derive(secret, salt, iterations, keyLength);
      assert.ok(isErr(result));
      assert.equal(result.value.message, `crypto.${name}: ${message}`);
    }
  }
});
