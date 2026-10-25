// Behavioural parity: drives the reference app and the Uno port through the
// same requests and browser flows and diffs what a client observes:
// statuses, key headers, bodies of text resources, the settled DOM (body
// markup, title and metadata) of every route, the URLs interactions produce,
// the cart cookie and the cart modal through a full add/update/remove/
// checkout flow. Writes `report.md` and `report.json` to --out.
//
//   node behavior.mjs --reference http://127.0.0.1:3000 --uno http://127.0.0.1:3001 \
//     --chromium /usr/lib/chromium/chromium --out <abs dir>
import { chromium } from "playwright-core";
import { appendFileSync, existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { isAbsolute, join } from "node:path";
import { parseArgs } from "node:util";

const { values } = parseArgs({
  options: { reference: { type: "string" }, uno: { type: "string" }, chromium: { type: "string" }, out: { type: "string" } },
  strict: true,
});
for (const name of ["reference", "uno", "chromium", "out"]) if (!values[name]) throw new Error(`--${name} is required`);
if (!isAbsolute(values.out)) throw new Error("--out must be absolute");
mkdirSync(values.out, { recursive: true });
const APPS = { reference: values.reference.replace(/\/$/, ""), uno: values.uno.replace(/\/$/, "") };
// Resumable: observations are appended to partial.jsonl as they are made
// and skipped on a rerun (pass --fresh by deleting the --out directory).
const partial = join(values.out, "partial.jsonl");
const results = existsSync(partial) ? readFileSync(partial, "utf8").split("\n").filter(Boolean).map((line) => JSON.parse(line)) : [];
const done = (group, name) => results.some((r) => r.group === group && r.name === name);
const record = (group, name, reference, uno, note = "") => {
  const same = JSON.stringify(reference) === JSON.stringify(uno);
  const entry = { group, name, same, reference, uno, note };
  results.push(entry);
  appendFileSync(partial, `${JSON.stringify(entry)}\n`);
  console.log(`${same ? "SAME" : "DIFF"} ${group} ${name}`);
};

// ---------------------------------------------------------------- HTTP
// Headers a client acts on. Framework identity headers (x-powered-by,
// x-nextjs-*, vary on RSC headers) are reported separately, not compared.
const KEY_HEADERS = ["content-type", "cache-control", "location", "refresh", "allow", "content-disposition", "content-security-policy", "content-encoding"];
const REQUESTS = [
  ["GET", "/"], ["GET", "/search"], ["GET", "/search?q=shirt"], ["GET", "/search?q=a&q=b"], ["GET", "/search/shirts"],
  ["GET", "/search/does-not-exist"], ["GET", "/product/acme-circles-t-shirt"], ["GET", "/product/does-not-exist"],
  ["GET", "/about"], ["GET", "/checkout"], ["GET", "/does-not-exist"], ["GET", "/a/b"], ["GET", "/product/acme%2Dmug"],
  ["GET", "/search/"], ["GET", "/search/?q=x"], ["GET", "//search"], ["GET", "/%E0%A4%A"], ["POST", "/"], ["PUT", "/about"],
  ["GET", "/robots.txt"], ["GET", "/sitemap.xml"], ["GET", "/favicon.ico"], ["GET", "/opengraph-image"],
  ["GET", "/about/opengraph-image"], ["GET", "/search/shirts/opengraph-image"], ["POST", "/api/revalidate"], ["GET", "/api/revalidate"],
  ["GET", "/catalog/images/acme-cup-black.png"], ["GET", "/catalog/images/missing.png"],
  ["GET", "/_next/image?url=%2Fcatalog%2Fimages%2Facme-cup-black.png&w=640&q=75", { accept: "image/avif,image/webp,*/*" }],
  ["GET", "/_next/image?url=%2Fcatalog%2Fimages%2Facme-cup-black.png&w=640&q=75", { accept: "image/webp,*/*" }],
  ["GET", "/_next/image?url=%2Fcatalog%2Fimages%2Facme-cup-black.png&w=640&q=75", {}],
  ["GET", "/_next/image?url=%2Fcatalog%2Fimages%2Facme-cup-black.png&w=641&q=75"],
  ["GET", "/_next/image?url=%2Fcatalog%2Fimages%2Facme-cup-black.png&w=640&q=80"],
  ["GET", "/_next/image?url=%2Fcatalog%2Fimages%2Facme-cup-black.png&w=640"],
  ["GET", "/_next/image?w=640&q=75"], ["GET", "/_next/image?url=%2Fcatalog%2Fimages%2Facme-cup-black.png&w=abc&q=75"],
  ["GET", "/_next/image?url=%2Ffavicon.ico&w=640&q=75"], ["GET", "/_next/image?url=%2Fcatalog%2Fimages%2Fnope.png&w=640&q=75"],
  ["GET", "/_next/image?url=https%3A%2F%2Fexample.com%2Fa.png&w=640&q=75"],
];

async function http(app, [method, path, headers = {}]) {
  const response = await fetch(APPS[app] + path, { method, headers: { "accept-encoding": "identity", ...headers }, redirect: "manual" });
  const body = Buffer.from(await response.arrayBuffer());
  const type = response.headers.get("content-type") ?? "";
  const keyHeaders = Object.fromEntries(KEY_HEADERS.map((name) => [name, response.headers.get(name)]).filter(([, value]) => value !== null));
  let content;
  if (/xml/.test(type)) {
    // The homepage and /search lastmod are request/start times.
    content = body.toString("utf8").replace(/<lastmod>\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z<\/lastmod>/g, "<lastmod>(time)</lastmod>");
  } else if (/html/.test(type)) {
    content = `(html, compared in the browser section)`;
  } else if (/text|json/.test(type) || type === "") {
    content = body.toString("utf8");
  } else {
    content = `${type} ${body.byteLength} bytes sha256:${(await import("node:crypto")).createHash("sha256").update(body).digest("hex").slice(0, 16)}`;
  }
  return { status: response.status, headers: keyHeaders, body: content };
}

for (const request of REQUESTS) {
  if (done("http", `${request[0]} ${request[1]}${request[2] ? " accept=" + (request[2].accept ?? "(none)") : ""}`)) continue;
  const [reference, uno] = [await http("reference", request), await http("uno", request)];
  record("http", `${request[0]} ${request[1]}${request[2] ? " accept=" + (request[2].accept ?? "(none)") : ""}`, reference, uno);
}

// ---------------------------------------------------------------- browser
const browser = await chromium.launch({ executablePath: values.chromium, headless: true });
const VIEWPORT = { viewport: { width: 1440, height: 900 }, deviceScaleFactor: 1, colorScheme: "light", locale: "en-US", timezoneId: "UTC" };

// The settled document as a client sees it, without framework plumbing:
// scripts, styles, Next's hidden stream containers and route announcer,
// React's text separators (comments; text nodes are merged), the Uno port's
// `data-uno`/`data-name` hooks and button `value` payloads, React's
// `javascript:` form actions, Headless UI's generated ids, and the
// framework-specific hydration attributes listed below.
async function snapshot(page) {
  return page.evaluate(() => {
    const clone = document.documentElement.cloneNode(true);
    for (const element of clone.querySelectorAll("script, style, next-route-announcer, link[as=script], meta[name=next-size-adjust], link[rel=expect]")) element.remove();
    for (const element of clone.querySelectorAll("body > div[hidden]")) element.remove();
    const walker = document.createTreeWalker(clone, NodeFilter.SHOW_COMMENT);
    const comments = [];
    while (walker.nextNode()) comments.push(walker.currentNode);
    for (const comment of comments) comment.remove();
    clone.normalize();
    for (const element of clone.querySelectorAll("*")) {
      for (const name of ["data-uno", "data-name", "data-precedence", "data-href"]) element.removeAttribute(name);
      if (element.tagName === "BUTTON") element.removeAttribute("value");
      for (const name of ["action", "formaction"]) if ((element.getAttribute(name) ?? "").startsWith("javascript:")) element.removeAttribute(name);
      for (const name of ["id"]) if (/^headlessui-/.test(element.getAttribute(name) ?? "")) element.setAttribute(name, element.getAttribute(name).replace(/-_r_\w+_$|-(cart|menu)$/, "-(id)"));
      const attributes = [...element.attributes].map((a) => [a.name, a.value]).sort(([a], [b]) => a.localeCompare(b));
      for (const [name] of attributes) element.removeAttribute(name);
      for (const [name, value] of attributes) element.setAttribute(name, value);
    }
    // Next.js streams metadata (title, meta, icon links) into <body>; where a
    // tag sits does not change what a client reads, so all of them are
    // compared as one sorted set and removed from the body markup.
    const tags = [...clone.querySelectorAll("title, meta, link")];
    const metadata = tags.map((e) => e.outerHTML);
    for (const tag of tags) tag.remove();
    const unique = [...new Set(metadata)].sort();
    return { title: document.title, head: unique, body: clone.querySelector("body").outerHTML };
  });
}

function lines(html) {
  return html.replace(/></g, ">\n<").split("\n");
}

function firstDifference(reference, uno) {
  const a = lines(reference);
  const b = lines(uno);
  for (let i = 0; i < Math.max(a.length, b.length); i += 1) {
    if (a[i] !== b[i]) return { line: i, reference: a.slice(i, i + 3), uno: b.slice(i, i + 3) };
  }
  return null;
}

async function settle(page) {
  await page.waitForLoadState("networkidle", { timeout: 60_000 });
  await page.waitForTimeout(400);
}

async function newPage(app) {
  const context = await browser.newContext(VIEWPORT);
  await context.addCookies([{ name: "welcome-toast", value: "2", url: APPS[app] }]);
  const page = await context.newPage();
  return { context, page };
}

const ROUTES = ["/", "/search", "/search?q=shirt", "/search?q=acme%20black", "/search?q=zzzz", "/search?q=", "/search?sort=price-asc",
  "/search?sort=bogus", "/search?sort=price-asc&sort=price-desc", "/search?q=shirt&sort=price-desc", "/search?q=a&q=b",
  "/search/shirts", "/search/shirts?sort=price-desc", "/search/electronics", "/search/hidden-homepage-carousel", "/search/does-not-exist",
  "/product/acme-circles-t-shirt", "/product/acme-circles-t-shirt?color=Black&size=M", "/product/acme-circles-t-shirt?color=Blue",
  "/product/acme-circles-t-shirt?image=2", "/product/acme-circles-t-shirt?image=x", "/product/acme-circles-t-shirt?image=9",
  "/product/acme-hoodie?color=Black&size=XXL", "/product/acme-cowboy-hat?size=S%2FM", "/product/acme-mug", "/product/acme-geo-tote",
  "/product/acme-bomber-jacket", "/product/acme-sample-tee", "/product/does-not-exist", "/about", "/terms-conditions",
  "/frequently-asked-questions", "/checkout", "/does-not-exist", "/a/b"];

for (const route of ROUTES) {
  if (done("route-body", route)) continue;
  const shots = {};
  for (const app of ["reference", "uno"]) {
    const { context, page } = await newPage(app);
    const response = await page.goto(APPS[app] + route);
    await settle(page);
    shots[app] = { status: response.status(), ...(await snapshot(page)) };
    await context.close();
  }
  record("route-status", route, shots.reference.status, shots.uno.status);
  record("route-title", route, shots.reference.title, shots.uno.title);
  record("route-head", route, shots.reference.head, shots.uno.head);
  writeFileSync(join(values.out, `${route.replace(/[^a-z0-9]+/gi, "_")}.reference.html`), lines(shots.reference.body).join("\n"));
  writeFileSync(join(values.out, `${route.replace(/[^a-z0-9]+/gi, "_")}.uno.html`), lines(shots.uno.body).join("\n"));
  const difference = firstDifference(shots.reference.body, shots.uno.body);
  record("route-body", route, difference ? difference.reference : "(same)", difference ? difference.uno : "(same)", difference ? `first difference at line ${difference.line}` : "");
}

// ---------------------------------------------------------------- flows

async function flow(app) {
  const { context, page } = await newPage(app);
  const observed = {};
  await page.goto(APPS[app] + "/product/acme-circles-t-shirt");
  await settle(page);
  const cookie = (await context.cookies()).find((c) => c.name === "cartId");
  observed.cookie = cookie && { ...cookie, value: /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(cookie.value) ? "(uuid v4)" : cookie.value, domain: "(host)" };
  await page.getByTitle("Color Blue", { exact: true }).click();
  await page.waitForURL(/color=Blue/);
  observed.afterBlue = page.url().replace(APPS[app], "");
  observed.xsWithBlue = await page.getByTitle(/^Size XS/).getAttribute("title");
  await page.getByTitle("Size M", { exact: true }).click();
  await page.waitForURL(/size=M/);
  observed.afterM = page.url().replace(APPS[app], "");
  await page.getByRole("button", { name: "Next product image" }).click();
  await page.waitForURL(/image=1/);
  observed.afterNext = page.url().replace(APPS[app], "");
  await page.getByRole("button", { name: "Previous product image" }).click();
  await page.waitForURL(/image=0/);
  observed.afterPrevious = page.url().replace(APPS[app], "");
  await page.getByRole("button", { name: "Select product image" }).nth(2).click();
  await page.waitForURL(/image=2/);
  observed.afterThumbnail = page.url().replace(APPS[app], "");
  const panel = page.locator("[id^=headlessui-dialog-panel]");
  const cart = async () => (await snapshot(page)).body.match(/<div[^>]*headlessui-dialog-panel[\s\S]*$/)?.[0].replace(/<button[^>]*data-headlessui-focus-guard[\s\S]*$/, "") ?? "(no panel)";
  const waitSettled = async () => { await page.waitForLoadState("networkidle"); await page.waitForTimeout(700); };
  await page.getByRole("button", { name: "Add to cart" }).click();
  await panel.waitFor();
  await waitSettled();
  observed.addOne = await cart();
  observed.badge = await page.locator("button[aria-label='Open cart'] div div").innerText();
  await page.getByRole("button", { name: "Increase item quantity" }).click();
  await waitSettled();
  observed.plus = await cart();
  await page.getByRole("button", { name: "Close cart" }).click();
  await page.waitForTimeout(500);
  await page.goto(APPS[app] + "/product/acme-cowboy-hat?size=S%2FM");
  await settle(page);
  await page.getByRole("button", { name: "Add to cart" }).click();
  await panel.waitFor();
  await waitSettled();
  observed.secondProduct = await cart();
  await page.getByRole("button", { name: "Reduce item quantity" }).first().click();
  await waitSettled();
  observed.minus = await cart();
  await page.getByRole("button", { name: "Remove cart item" }).first().click();
  await waitSettled();
  observed.removed = await cart();
  observed.cartLinkHref = await page.locator("[id^=headlessui-dialog-panel] a").first().getAttribute("href");
  await page.getByRole("button", { name: "Proceed to Checkout" }).click();
  await page.waitForURL(/\/checkout$/, { timeout: 15_000 });
  await settle(page);
  observed.checkoutUrl = page.url().replace(APPS[app], "");
  observed.checkoutTitle = await page.title();
  observed.modalAfterCheckout = await panel.count();
  await page.goto(APPS[app] + "/");
  await settle(page);
  await page.getByRole("button", { name: "Open cart" }).click();
  await panel.waitFor();
  while ((await page.getByRole("button", { name: "Remove cart item" }).count()) > 0) {
    await page.getByRole("button", { name: "Remove cart item" }).first().click();
    await waitSettled();
  }
  observed.emptied = await cart();
  await page.keyboard.press("Escape");
  await page.waitForTimeout(500);
  observed.afterEscape = await panel.count();
  // Search from the navbar: a client navigation to /search?q=<value>.
  await page.getByPlaceholder("Search for products...").first().fill("hoodie");
  await page.getByPlaceholder("Search for products...").first().press("Enter");
  await page.waitForURL(/q=hoodie/);
  await settle(page);
  observed.searchUrl = page.url().replace(APPS[app], "");
  observed.searchSentence = await page.locator("main p.mb-4").innerText();
  await page.getByRole("link", { name: "Price: High to low" }).click();
  await page.waitForURL(/sort=price-desc/);
  observed.sortUrl = page.url().replace(APPS[app], "");
  await page.getByRole("link", { name: "Shirts" }).last().click();
  await page.waitForURL(/\/search\/shirts/);
  observed.collectionUrl = page.url().replace(APPS[app], "");
  await page.goBack();
  await page.waitForURL(/sort=price-desc/);
  await settle(page);
  observed.backUrl = page.url().replace(APPS[app], "");
  await context.close();
  return observed;
}

async function toastFlow(app) {
  const context = await browser.newContext(VIEWPORT);
  const page = await context.newPage();
  await page.goto(APPS[app] + "/");
  await settle(page);
  const observed = { shown: await page.locator("[data-sonner-toast]").count(), text: await page.locator("[data-sonner-toast]").innerText().catch(() => "") };
  await page.locator("[data-close-button]").click();
  await page.waitForTimeout(800);
  const toast = (await context.cookies()).find((c) => c.name === "welcome-toast");
  observed.cookie = toast && { name: toast.name, value: toast.value, path: toast.path, persistent: toast.expires > 0 };
  observed.afterClose = await page.locator("[data-sonner-toast]").count();
  await page.reload();
  await settle(page);
  observed.afterReload = await page.locator("[data-sonner-toast]").count();
  await context.close();
  return observed;
}

async function mobileFlow(app) {
  const context = await browser.newContext({ ...VIEWPORT, viewport: { width: 390, height: 844 }, deviceScaleFactor: 3, isMobile: true, hasTouch: true });
  await context.addCookies([{ name: "welcome-toast", value: "2", url: APPS[app] }]);
  const page = await context.newPage();
  const observed = {};
  await page.goto(APPS[app] + "/search/shirts");
  await settle(page);
  await page.getByText("Relevance", { exact: true }).filter({ visible: true }).first().click();
  await page.waitForTimeout(300);
  observed.sortOpen = await page.locator(".absolute.z-40.w-full").first().innerText();
  await page.mouse.click(200, 800);
  await page.waitForTimeout(300);
  observed.sortClosed = await page.locator(".absolute.z-40.w-full").count();
  await page.getByRole("button", { name: "Open mobile menu" }).click();
  await page.getByRole("button", { name: "Close mobile menu" }).waitFor();
  observed.menu = await page.locator("[id^=headlessui-dialog-panel]").innerText();
  await page.getByRole("link", { name: "Stickers" }).last().click();
  await page.waitForURL(/\/search\/stickers/);
  await page.waitForTimeout(500);
  observed.menuAfterLink = await page.locator("[id^=headlessui-dialog-panel]").count();
  await context.close();
  return observed;
}

for (const [name, run] of [["cart and navigation", flow], ["welcome toast", toastFlow], ["mobile menu and dropdowns", mobileFlow]]) {
  if (results.some((r) => r.group === `flow: ${name}`)) continue;
  const reference = await run("reference");
  const uno = await run("uno");
  for (const key of Object.keys(reference)) record(`flow: ${name}`, key, reference[key], uno[key]);
}
await browser.close();

const diffs = results.filter((r) => !r.same);
const report = [
  "# Behavioural parity: Uno port vs reference",
  "",
  `${results.length} observations, ${results.length - diffs.length} identical, ${diffs.length} different.`,
  "",
  "| Group | Check | Result |",
  "| --- | --- | --- |",
  ...results.map((r) => `| ${r.group} | \`${r.name}\` | ${r.same ? "same" : "**different**"} ${r.note} |`),
  "",
  "## Differences",
  "",
  ...diffs.flatMap((r) => [`### ${r.group}: ${r.name}`, "", "Reference:", "```", JSON.stringify(r.reference, null, 2), "```", "Uno:", "```", JSON.stringify(r.uno, null, 2), "```", ""]),
];
writeFileSync(join(values.out, "report.md"), report.join("\n"));
writeFileSync(join(values.out, "report.json"), JSON.stringify(results, null, 2));
console.log(report[2]);
