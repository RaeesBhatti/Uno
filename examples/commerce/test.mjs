// Integration tests of the Uno commerce port against its real production
// artifacts: the compile-fail fixtures through the real compiler, then the
// built native server on an ephemeral port (routes, query semantics, cart
// actions, cookies, images, robots/sitemap, negative cases) and startup
// refusal for invalid configuration and corrupted catalog fixtures.
//
//   node examples/commerce/test.mjs --compiler <uno> --build <abs build dir of build.mjs>
//
// Run it through tools/safe-build. Nothing is mocked: requests go over TCP to
// the native server; corrupted fixtures are real files in a temporary copy.
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { copyFileSync, linkSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { dirname, isAbsolute, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

const { values } = parseArgs({ options: { compiler: { type: "string" }, build: { type: "string" } }, strict: true });
if (!values.compiler || !values.build || !isAbsolute(values.build)) {
  throw new Error("usage: node examples/commerce/test.mjs --compiler <uno> --build <absolute build dir>");
}
const app = dirname(fileURLToPath(import.meta.url));
const fixtures = join(app, "fixtures");
const serverBinary = join(values.build, "native", "server");
const assetDir = join(values.build, "public");

let passed = 0;
const failures = [];
async function check(name, body) {
  try {
    await body();
    passed += 1;
    console.log(`ok ${name}`);
  } catch (error) {
    failures.push(name);
    console.log(`FAIL ${name}\n  ${String(error.stack ?? error).split("\n").slice(0, 6).join("\n  ")}`);
  }
}

// ---------------------------------------------------------------- compile-time invariants

for (const file of readdirSync(join(app, "tests", "compile_fail")).filter((name) => name.endsWith(".uno")).sort()) {
  await check(`compile-fail ${file}`, () => {
    const path = join(app, "tests", "compile_fail", file);
    const expected = readFileSync(path, "utf8").match(/^\/\/ expect: (E\d+)/)?.[1];
    assert.ok(expected, "fixture names its expected error code");
    const result = spawnSync(resolve(values.compiler), ["check", path], { encoding: "utf8" });
    assert.notEqual(result.status, 0, "the compiler rejects the fixture");
    const first = `${result.stdout}${result.stderr}`.match(/error\[(E\d+)\]/)?.[1];
    assert.equal(first, expected, `${result.stdout}${result.stderr}`);
  });
}

// ---------------------------------------------------------------- server process

const BASE_ENV = {
  UNO_COMMERCE_HOST: "127.0.0.1",
  UNO_COMMERCE_PORT: "0",
  UNO_COMMERCE_CATALOG_DIR: fixtures,
  UNO_COMMERCE_ASSET_DIR: assetDir,
  UNO_COMMERCE_BASE_URL: "http://localhost:3000",
  UNO_COMMERCE_SITE_NAME: "Acme Store",
  UNO_COMMERCE_COMPANY_NAME: "Acme Inc.",
  UNO_COMMERCE_CONNECTION_CAPACITY: "64",
  UNO_COMMERCE_BACKLOG: "32",
};
const RUNTIME_ENV = Object.fromEntries(["PATH", "HOME", "UNO_MAX_HEAP_BYTES", "UNO_STACK_SIZE"].filter((k) => process.env[k]).map((k) => [k, process.env[k]]));

/** Start the server; resolves with its port, or with the exit when it refuses. */
function start(env) {
  return new Promise((resolveStart) => {
    const child = spawn(serverBinary, [], { env: { ...RUNTIME_ENV, ...env }, stdio: ["ignore", "pipe", "pipe"] });
    let output = "";
    const timer = setTimeout(() => resolveStart({ child, port: null, output, exit: "timeout" }), 20_000);
    const onData = (chunk) => {
      output += chunk;
      const listening = output.match(/LISTEN (\d+)/);
      if (listening) {
        clearTimeout(timer);
        resolveStart({ child, port: Number(listening[1]), output, exit: null });
      }
    };
    child.stdout.on("data", onData);
    child.stderr.on("data", onData);
    // "close" follows "exit" once both pipes are drained, so `output` is complete.
    child.on("close", (code) => {
      clearTimeout(timer);
      resolveStart({ child, port: null, output, exit: code });
    });
  });
}

const server = await start(BASE_ENV);
assert.ok(server.port, `the server starts with the real fixture:\n${server.output}`);
const base = `http://127.0.0.1:${server.port}`;
const get = (path, headers = {}) => fetch(base + path, { headers, redirect: "manual" });
const post = (path, body, headers = {}) => fetch(base + path, { method: "POST", body, headers, redirect: "manual" });
const html = async (path, headers = {}) => {
  const response = await get(path, headers);
  return { status: response.status, headers: response.headers, text: await response.text() };
};
const productOrder = (text) => [...text.matchAll(/<li class="aspect-square transition-opacity animate-fadeIn"><a class="[^"]*" href="\/product\/([a-z0-9-]+)"/g)].map((m) => m[1]);
// `pkg:web/script_state` frames the cart state JSON as `uno-state-v1:<json>`;
// the fixture text contains no characters the frame escapes.
const cartState = (text) => JSON.parse(text.match(/<script id="uno-cart" type="application\/json">uno-state-v1:([\s\S]*?)<\/script>/)[1]);

// ---------------------------------------------------------------- pages

await check("home: three featured products, carousel x3, footer, metadata", async () => {
  const page = await html("/");
  assert.equal(page.status, 200);
  assert.equal(page.headers.get("content-type"), "text/html; charset=utf-8");
  assert.equal(page.headers.get("cache-control"), "private, no-cache, no-store, max-age=0, must-revalidate");
  assert.match(page.text, /<title>Acme Store<\/title>/);
  assert.match(page.text, /og:image" content="http:\/\/localhost:3000\/opengraph-image\?7c11154896597f01"/);
  assert.equal((page.text.match(/<li class="relative aspect-square h-\[30vh\]/g) ?? []).length, 30, "10 visible carousel products repeated three times");
  assert.match(page.text, /© <!-- -->2023-\d{4}<!-- --> <!-- -->Acme Inc\.<!-- --> <!-- -->All rights reserved\./);
  assert.equal((page.text.match(/<link rel="preload" as="image"/g) ?? []).length, 2, "two priority tiles preloaded");
});

await check("search: relevance order, sorts, hidden product excluded", async () => {
  const all = productOrder((await html("/search")).text);
  assert.equal(all.length, 19);
  assert.ok(!all.includes("acme-sample-tee"));
  assert.deepEqual(productOrder((await html("/search?sort=price-asc")).text).slice(0, 3), ["acme-sticker", "acme-rainbow-sticker", "acme-webcam-cover"]);
  assert.deepEqual(productOrder((await html("/search?sort=latest-desc")).text).slice(0, 2), ["acme-wireless-earbuds", "acme-geo-tote"]);
  assert.deepEqual(productOrder((await html("/search?sort=bogus")).text), all, "an unknown sort is relevance");
  const repeated = (await html("/search?sort=price-asc&sort=price-desc")).text;
  assert.deepEqual(productOrder(repeated), all, "a repeated sort orders by relevance");
  assert.match(repeated, /<p href="\/search\?sort=price-asc" class="[^"]*underline underline-offset-4">Price: Low to high<\/p>/, "but underlines the first value");
});

await check("search: query terms, sentence, empty query, no results", async () => {
  const shirt = (await html("/search?q=shirt")).text;
  assert.deepEqual(productOrder(shirt), ["acme-circles-t-shirt", "acme-hoodie", "acme-prism-t-shirt"]);
  assert.match(shirt, /Showing 3 results for <span class="font-bold">&quot;<!-- -->shirt<!-- -->&quot;<\/span>/);
  const mixed = (await html("/search?q=COTTON+%20Tee")).text;
  assert.match(mixed, /for <span class="font-bold">&quot;<!-- -->COTTON  Tee<!-- -->&quot;/, "the sentence echoes the query as typed");
  assert.deepEqual(productOrder(mixed), productOrder((await html("/search?q=cotton%20tee")).text), "terms match case-insensitively");
  assert.ok(productOrder(mixed).length > 0);
  const none = (await html("/search?q=zzzz")).text;
  assert.match(none, /There are no products that match <span class="font-bold">&quot;<!-- -->zzzz<!-- -->&quot;/);
  assert.equal(productOrder(none).length, 0);
  const empty = (await html("/search?q=")).text;
  assert.equal(productOrder(empty).length, 19);
  assert.doesNotMatch(empty, /class="mb-4">Showing/);
  assert.match((await html("/search?q=%E0%A4%A")).text, /match <span class="font-bold">&quot;<!-- -->\uFFFD%A<!-- -->&quot;/, "invalid escapes decode like URLSearchParams");
});

await check("search: a repeated q renders the error boundary (HTTP 200)", async () => {
  for (const query of ["q=a&q=b", "q=shirt&q="]) {
    const page = await html(`/search?${query}`);
    assert.equal(page.status, 200);
    assert.match(page.text, /Oh no!/);
    assert.doesNotMatch(page.text, /Collections<\/h3>/);
  }
});

await check("collections: members, hidden collections, unknown -> not found 200 + noindex", async () => {
  assert.deepEqual(productOrder((await html("/search/shirts")).text), ["acme-circles-t-shirt", "acme-prism-t-shirt"]);
  assert.ok(productOrder((await html("/search/hidden-homepage-carousel")).text).includes("acme-bomber-jacket"));
  const unknown = await html("/search/does-not-exist");
  assert.equal(unknown.status, 200);
  assert.match(unknown.text, /This page could not be found\./);
  assert.match(unknown.text, /<meta name="robots" content="noindex"( ?\/)?>/);
  assert.match((await html("/search/shirts")).text, /<title>Shirts \| Acme Store<\/title>/);
});

await check("product: selector, availability, implicit variant, sold out, noindex, JSON-LD", async () => {
  const circles = (await html("/product/acme-circles-t-shirt?color=Blue")).text;
  assert.match(circles, /title="Size XS \(Out of Stock\)"/, "Blue/XS is struck through");
  assert.match(circles, /aria-label="Please select an option" disabled=""/);
  assert.match(circles, /"@type":"AggregateOffer","availability":"https:\/\/schema.org\/InStock","priceCurrency":"USD","highPrice":"20.00","lowPrice":"20.00"/);
  const selected = (await html("/product/acme-circles-t-shirt?color=Black&size=M")).text;
  assert.match(selected, /aria-label="Add to cart"/);
  assert.match((await html("/product/acme-mug")).text, /aria-label="Add to cart"/, "a single variant is selected implicitly");
  assert.match((await html("/product/acme-geo-tote")).text, />Out Of Stock<\/button>/);
  assert.match((await html("/product/acme-sample-tee")).text, /<meta name="robots" content="noindex, nofollow"( ?\/)?>/);
  const hoodie = (await html("/product/acme-hoodie")).text;
  assert.match(hoodie, /\$55\.00<span class="ml-1 inline">USD<\/span>/, "maxVariantPrice");
  const cowboy = (await html("/product/acme-cowboy-hat?size=S%2FM")).text;
  assert.match(cowboy, /title="Size S\/M" class="[^"]*cursor-default ring-2 ring-blue-600"/, "S/M decoded from %2F and active");
});

await check("product gallery: ?image= parsed like parseInt", async () => {
  assert.match((await html("/product/acme-circles-t-shirt?image=2")).text, /alt="Acme Circles T-Shirt in blue, front view" decoding="async" data-nimg="fill"/);
  assert.match((await html("/product/acme-circles-t-shirt?image=1abc")).text, /alt="Acme Circles T-Shirt in white, front view" decoding="async" data-nimg="fill"/);
  for (const image of ["x", "9", "-1"]) {
    assert.doesNotMatch((await html(`/product/acme-circles-t-shirt?image=${image}`)).text, /data-nimg="fill" class="h-full w-full object-contain"/, `no main image for ?image=${image}`);
  }
});

await check("CMS pages, not found, unknown multi-segment path -> 404", async () => {
  const about = (await html("/about")).text;
  assert.match(about, /This document was last updated on February 1, 2025\./);
  assert.match(about, /<meta property="article:published_time" content="2023-08-01T12:00:00Z"( ?\/)?>/);
  assert.match((await html("/checkout")).text, /<title>Checkout \| Acme Store<\/title>/);
  const unknown = await html("/does-not-exist");
  assert.equal(unknown.status, 200);
  assert.match(unknown.text, /This page could not be found\./);
  assert.equal((await html("/a/b")).status, 404);
  assert.equal((await html("/product/does-not-exist")).status, 200);
  assert.match((await html("/product/acme%2Dmug")).text, /<title>Acme Mug \| Acme Store<\/title>/, "path segments are percent-decoded");
});

await check("URL normalization and request errors", async () => {
  const slash = await get("/search/?q=x");
  assert.equal(slash.status, 308);
  assert.equal(slash.headers.get("location"), "/search?q=x");
  assert.equal(slash.headers.get("refresh"), "0;url=/search?q=x");
  // `GET //search` (308 upstream) is rejected by uno:url before routing by
  // design (toolchain request R8, rejected); listed in README "Differences".
  const malformed = await get("/%E0%A4%A");
  assert.equal(malformed.status, 500);
  assert.equal(await malformed.text(), "Internal Server Error");
  const postPage = await post("/", "");
  assert.equal(postPage.status, 405);
  assert.equal(postPage.headers.get("allow"), "GET, HEAD");
  const head = await fetch(base + "/about", { method: "HEAD" });
  assert.equal(head.status, 200);
  assert.equal(await head.text(), "");
});

await check("robots.txt, sitemap.xml (hidden excluded), favicon, OG routes, revalidate", async () => {
  assert.equal(await (await get("/robots.txt")).text(), "User-Agent: *\n\nHost: http://localhost:3000\nSitemap: http://localhost:3000/sitemap.xml\n");
  const sitemap = await (await get("/sitemap.xml")).text();
  assert.match(sitemap, /^<\?xml version="1.0" encoding="UTF-8"\?>\n<urlset xmlns="http:\/\/www.sitemaps.org\/schemas\/sitemap\/0.9">\n<url>\n<loc>http:\/\/localhost:3000<\/loc>\n<lastmod>\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z<\/lastmod>/);
  assert.equal((sitemap.match(/<url>/g) ?? []).length, 38);
  assert.doesNotMatch(sitemap, /acme-sample-tee|hidden-homepage/);
  assert.equal((await get("/favicon.ico")).headers.get("content-type"), "image/x-icon");
  const og = await get("/opengraph-image");
  assert.equal(og.headers.get("content-type"), "image/png");
  assert.equal((await og.arrayBuffer()).byteLength, 13517);
  assert.equal((await get("/about/opengraph-image")).status, 500);
  assert.equal((await get("/search/shirts/opengraph-image")).status, 500);
  const revalidate = await post("/api/revalidate", "");
  assert.equal(revalidate.status, 501);
  assert.match((await revalidate.json()).error, /^Revalidation is not supported by the local catalog provider/);
  assert.equal((await get("/api/revalidate")).status, 405);
});

await check("catalog images and /_next/image (negotiation, validation, ETag)", async () => {
  const original = await get("/catalog/images/acme-cup-black.png");
  assert.equal(original.status, 200);
  assert.deepEqual(Buffer.from(await original.arrayBuffer()), readFileSync(join(fixtures, "images", "acme-cup-black.png")));
  assert.equal(original.headers.get("cache-control"), "public, max-age=0");
  assert.equal((await get("/catalog/images/acme-cup-black.png", { "if-none-match": original.headers.get("etag") })).status, 304);
  assert.equal((await get("/catalog/images/missing.png")).status, 404);
  const url = "/_next/image?url=%2Fcatalog%2Fimages%2Facme-cup-black.png&w=640&q=75";
  const avif = await get(url, { accept: "image/avif,image/webp,*/*" });
  assert.equal(avif.headers.get("content-type"), "image/avif");
  assert.equal(avif.headers.get("etag"), "L0taKrx9CwvEnsFpk21bkCn_04Kd7Fuc_ljmWhGh-T8", "byte-identical to the reference's AVIF");
  assert.equal(avif.headers.get("content-disposition"), 'attachment; filename="acme-cup-black.avif"');
  assert.equal(avif.headers.get("vary"), "Accept");
  assert.equal((await get(url, { accept: "image/webp,*/*" })).headers.get("content-type"), "image/webp");
  assert.equal((await get(url, { accept: "*/*" })).headers.get("content-type"), "image/png");
  assert.equal((await get(url, { accept: "image/avif", "if-none-match": avif.headers.get("etag") })).status, 304);
  const rejected = {
    "w=641&q=75": '"w" parameter (width) of 641 is not allowed',
    "w=640&q=80": '"q" parameter (quality) of 80 is not allowed',
    "w=640": '"q" parameter (quality) is required',
    "w=abc&q=75": '"w" parameter (width) must be an integer greater than 0',
    "w=640&q=75&w=750": '"w" parameter (width) cannot be an array',
  };
  for (const [query, message] of Object.entries(rejected)) {
    const response = await get(`/_next/image?url=%2Fcatalog%2Fimages%2Facme-cup-black.png&${query}`);
    assert.equal(response.status, 400, query);
    assert.equal(await response.text(), message);
  }
  assert.equal(await (await get("/_next/image?w=640&q=75")).text(), '"url" parameter is required');
  assert.equal(await (await get("/_next/image?url=%2Ffavicon.ico&w=640&q=75")).text(), '"url" parameter is not allowed');
  assert.equal(await (await get("/_next/image?url=%2Fcatalog%2Fimages%2Fnope.png&w=640&q=75")).text(), "The requested resource isn't a valid image.");
});

// ---------------------------------------------------------------- cart

const json = (response) => response.json();
const cartPost = (path, body, cookie) => post(path, body === null ? "" : JSON.stringify(body), { "content-type": "application/json", ...(cookie ? { cookie } : {}) });

await check("cart: creation sets the session cookie", async () => {
  const created = await cartPost("/api/cart", null);
  assert.equal(created.status, 200);
  const cookie = created.headers.get("set-cookie");
  assert.match(cookie, /^cartId=[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}; Path=\/; SameSite=Lax$/);
  assert.doesNotMatch(cookie, /HttpOnly|Secure|Expires|Max-Age/);
  assert.deepEqual(await json(created), { message: null, cart: { lines: [], currencyCode: "USD" } });
});

await check("cart: add merges, totals, update, remove, quantity bounds, unknown variants", async () => {
  const cookie = (await cartPost("/api/cart", null)).headers.get("set-cookie").split(";")[0];
  const blackM = "gid://acme/ProductVariant/acme-circles-t-shirt-black-m";
  let result = await json(await cartPost("/api/cart/add", { merchandiseId: blackM }, cookie));
  assert.equal(result.message, null);
  result = await json(await cartPost("/api/cart/add", { merchandiseId: blackM }, cookie));
  assert.equal(result.cart.lines.length, 1, "the same variant merges into its line");
  assert.equal(result.cart.lines[0].quantity, 2);
  assert.equal((await json(await cartPost("/api/cart/add", { merchandiseId: "gid://acme/ProductVariant/acme-circles-t-shirt-blue-xs" }, cookie))).message, "Error adding item to cart", "unavailable variant");
  assert.equal((await json(await cartPost("/api/cart/add", { merchandiseId: "gid://acme/ProductVariant/nope" }, cookie))).message, "Error adding item to cart", "unknown variant");
  assert.equal((await json(await cartPost("/api/cart/add", { merchandiseId: null }, cookie))).message, "Error adding item to cart", "no selection");
  result = await json(await cartPost("/api/cart/update", { merchandiseId: blackM, quantity: 5 }, cookie));
  assert.equal(result.cart.lines[0].quantity, 5);
  assert.equal((await json(await cartPost("/api/cart/update", { merchandiseId: blackM, quantity: -1 }, cookie))).message, "Error updating item quantity", "negative quantity");
  const fractional = await cartPost("/api/cart/update", { merchandiseId: blackM, quantity: 1.5 }, cookie);
  assert.equal(fractional.status, 400, "non-integer quantity is a malformed request");
  result = await json(await cartPost("/api/cart/update", { merchandiseId: "gid://acme/ProductVariant/acme-mug", quantity: 2 }, cookie));
  assert.equal(result.message, null, "update of a missing line with quantity > 0 adds it (upstream updateItemQuantity)");
  assert.equal(result.cart.lines.length, 2);
  result = await json(await cartPost("/api/cart/update", { merchandiseId: blackM, quantity: 0 }, cookie));
  assert.equal(result.cart.lines.length, 1, "quantity 0 removes the line");
  assert.equal((await json(await cartPost("/api/cart/remove", { merchandiseId: blackM }, cookie))).message, "Item not found in cart");
  result = await json(await cartPost("/api/cart/remove", { merchandiseId: "gid://acme/ProductVariant/acme-mug" }, cookie));
  assert.deepEqual(result.cart.lines, []);
  const page = await html("/", { cookie });
  assert.deepEqual(cartState(page.text), { lines: [], currencyCode: "USD" }, "the server renders the visitor's cart");
});

await check("cart: missing, malformed and unknown cookies; malformed bodies", async () => {
  const variant = "gid://acme/ProductVariant/acme-mug";
  assert.equal((await json(await cartPost("/api/cart/add", { merchandiseId: variant }, null))).message, "Error adding item to cart", "no cookie");
  assert.equal((await json(await cartPost("/api/cart/add", { merchandiseId: variant }, "cartId=not-a-uuid"))).message, "Error adding item to cart");
  assert.equal((await json(await cartPost("/api/cart/remove", { merchandiseId: variant }, "cartId=8da76aa6-9c03-4728-9519-fc95a1ddcd59"))).message, "Error fetching cart", "a UUID this process never issued");
  assert.equal(cartState((await html("/", { cookie: "cartId=8da76aa6-9c03-4728-9519-fc95a1ddcd59" })).text), null, "an unknown cart reads as no cart");
  assert.equal((await post("/api/cart/add", "{not json", { "content-type": "application/json" })).status, 400);
  assert.equal((await cartPost("/api/cart/add", { merchandiseId: variant, extra: 1 }, null)).status, 400, "unknown field");
  assert.equal((await cartPost("/api/cart/update", { merchandiseId: variant }, null)).status, 400, "missing quantity");
  assert.equal((await cartPost("/api/cart/nope", {}, null)).status, 400, "unknown action");
  assert.equal((await get("/api/cart")).status, 405);
  assert.equal((await post("/api/cart/checkout", "")).status, 500, "checkout without a cart fails like upstream's redirect(cart!...)");
});

await check("cart: checkout redirects to /checkout and keeps the cart", async () => {
  const cookie = (await cartPost("/api/cart", null)).headers.get("set-cookie").split(";")[0];
  await cartPost("/api/cart/add", { merchandiseId: "gid://acme/ProductVariant/acme-mug" }, cookie);
  assert.deepEqual(await json(await post("/api/cart/checkout", "", { cookie })), { redirect: "/checkout" });
  assert.equal(cartState((await html("/checkout", { cookie })).text).lines[0].quantity, 1);
});

server.child.kill("SIGTERM");

// ---------------------------------------------------------------- startup refusal

await check("startup: every setting is required and validated", async () => {
  const cases = {
    UNO_COMMERCE_HOST: [undefined, "required environment variable is missing"],
    UNO_COMMERCE_PORT: ["70000", "must be from 0 to 65535"],
    UNO_COMMERCE_CATALOG_DIR: ["relative/fixtures", "must be an absolute path"],
    UNO_COMMERCE_ASSET_DIR: ["", "required environment variable is empty"],
    UNO_COMMERCE_BASE_URL: ["http://localhost:3000/", "must be an absolute http(s) origin"],
    UNO_COMMERCE_SITE_NAME: ["Other Store", "the Open Graph image was rendered for 'Acme Store'"],
    UNO_COMMERCE_COMPANY_NAME: [undefined, "required environment variable is missing"],
    UNO_COMMERCE_CONNECTION_CAPACITY: ["many", "must be an integer"],
    UNO_COMMERCE_BACKLOG: ["0", "must be from 1 to 4096"],
  };
  for (const [name, [value, message]] of Object.entries(cases)) {
    const env = { ...BASE_ENV };
    if (value === undefined) delete env[name]; else env[name] = value;
    const result = await start(env);
    if (result.port) result.child.kill("SIGTERM");
    assert.equal(result.port, null, `${name}=${value} must not listen`);
    assert.notEqual(result.exit, 0);
    assert.ok(result.output.includes(message), `${name}: expected "${message}" in:\n${result.output}`);
  }
});

const product = (catalog, handle) => catalog.products.find((p) => p.handle === handle);
// The reference's own corruption cases (scripts/local-catalog-reject-test.mjs),
// plus rules it covers only through its schema.
const CORRUPTIONS = [
  ["malformed JSON", { raw: (text) => text.slice(0, -10) }, /not valid JSON/],
  ["unknown property", { edit: (c) => (product(c, "acme-cup").price = "15.00") }, /products\[\d+\]\.price: unknown field/],
  ["price as decimal string", { edit: (c) => (product(c, "acme-mug").variants[0].priceCents = "15.00") }, /products\[\d+\]\.variants\[0\]\.priceCents/],
  ["duplicate product handle", { edit: (c) => (product(c, "acme-mug").handle = "acme-cup") }, /Duplicate value 'acme-cup'/],
  ["variant uses an undeclared option value", { edit: (c) => (product(c, "acme-circles-t-shirt").variants[0].optionValues[0] = "Purple") }, /'Purple' is not a value of option 'Color'/],
  ["image dimensions disagree with the PNG", { edit: (c) => (product(c, "acme-cup").images[0].width = 1024) }, /acme-cup-black\.png is 1600x1600, fixture says 1024x1600/],
  ["collection references an unknown product", { edit: (c) => c.collections[2].products.push("acme-unicorn") }, /Unknown product 'acme-unicorn'/],
  ["missing carousel collection", { edit: (c) => (c.collections = c.collections.filter((x) => x.handle !== "hidden-homepage-carousel")) }, /Missing required collection 'hidden-homepage-carousel'/],
  ["featured grid cannot be filled", { edit: (c) => (c.collections.find((x) => x.handle === "hidden-homepage-featured-items").products = ["acme-circles-t-shirt", "acme-sample-tee", "acme-cup"]) }, /needs at least 3 products without the 'nextjs-frontend-hidden' tag/],
  ["menu path does not resolve", { edit: (c) => (c.menus[0].items[1].path = "/search/sweaters") }, /Path '\/search\/sweaters' does not resolve/],
  ["page body contains script markup", { edit: (c) => (c.pages[0].body += "<script>alert(1)</script>") }, /Disallowed markup <script>/],
  ["checkout page missing", { edit: (c) => (c.pages = c.pages.filter((p) => p.handle !== "checkout")) }, /Missing required page 'checkout'/],
  ["stale JSON Schema file", { schema: (text) => text.replace('"title": "Acme', '"title": "Stale Acme') }, /catalog\.schema\.json is out of date/],
  ["unsupported currency", { edit: (c) => (c.currencyCode = "EUR") }, /currency 'EUR' is not supported by the Uno port/],
  ["timestamp that is not a calendar instant", { edit: (c) => (product(c, "acme-mug").createdAt = "2025-02-30T00:00:00Z") }, /createdAt: must be a real UTC instant/],
  ["option named image", { edit: (c) => (product(c, "acme-cup").options[0].name = "Image") }, /Option name is a reserved product URL parameter/],
  ["Default Title outside a Title option", { edit: (c) => (product(c, "acme-cup").options[0].values[0] = "Default Title") }, /'Default Title' is only valid/],
  ["product relates to itself", { edit: (c) => product(c, "acme-cup").relatedProducts.push("acme-cup") }, /Product relates to itself/],
  ["reserved page handle", { edit: (c) => (c.pages[0].handle = "search") }, /Handle is owned by another route/],
  ["text with surrounding whitespace", { edit: (c) => (product(c, "acme-cup").title = " Acme Cup") }, /title: must be non-empty single-line text/],
];

for (const [name, change, expected] of CORRUPTIONS) {
  await check(`startup refuses a corrupted fixture: ${name}`, async () => {
    // The copy lives in the build directory so the images can be hard links
    // (the server reads files without following symlinks); they are never
    // modified, and the real fixture is never written.
    const directory = mkdtempSync(join(values.build, "reject-"));
    try {
      const images = join(directory, "images");
      mkdirSync(images);
      for (const file of readdirSync(join(fixtures, "images"))) linkSync(join(fixtures, "images", file), join(images, file));
      copyFileSync(join(fixtures, "catalog.schema.json"), join(directory, "catalog.schema.json"));
      const text = readFileSync(join(fixtures, "catalog.json"), "utf8");
      let corrupted = text;
      if (change.raw) corrupted = change.raw(text);
      if (change.edit) {
        const catalog = JSON.parse(text);
        change.edit(catalog);
        corrupted = JSON.stringify(catalog, null, 2);
      }
      writeFileSync(join(directory, "catalog.json"), corrupted);
      if (change.schema) writeFileSync(join(directory, "catalog.schema.json"), change.schema(readFileSync(join(directory, "catalog.schema.json"), "utf8")));
      const result = await start({ ...BASE_ENV, UNO_COMMERCE_CATALOG_DIR: directory });
      if (result.port) result.child.kill("SIGTERM");
      assert.equal(result.port, null, "the server must not listen");
      assert.notEqual(result.exit, 0);
      assert.match(result.output, expected);
    } finally {
      rmSync(directory, { recursive: true, force: true });
    }
  });
}

console.log(`\n${passed} passed, ${failures.length} failed`);
if (failures.length) {
  console.log(`failed: ${failures.join("; ")}`);
  process.exit(1);
}
