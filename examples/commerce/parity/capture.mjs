// Captures screenshots of every route and UI state, server HTML, network
// requests per full page load and an end-to-end cart verification, with the
// same browser, viewports, color schemes, flows and timings as the reference
// record (`.context/reference/capture/capture.mjs`, of which this is a copy).
// `--app` selects how the few framework-specific hooks are observed: server
// actions (held back to show pending states) and client navigations (held
// back to show the loading skeleton). Everything else is identical.
//
// Usage:
//   node capture.mjs --app <uno|reference> --base http://127.0.0.1:<port> --out <abs dir> \
//     --chromium /usr/lib/chromium/chromium --part <html|network|screens|cart|all> \
//     --device <desktop|mobile|all> --scheme <light|dark|all>
import { chromium } from "playwright-core";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { isAbsolute, join } from "node:path";
import { parseArgs } from "node:util";
import assert from "node:assert/strict";

const { values } = parseArgs({
  options: {
    app: { type: "string" },
    base: { type: "string" },
    out: { type: "string" },
    chromium: { type: "string" },
    part: { type: "string" },
    device: { type: "string" },
    scheme: { type: "string" },
  },
  strict: true,
});
for (const name of ["app", "base", "out", "chromium", "part", "device", "scheme"]) {
  if (!values[name]) throw new Error(`--${name} is required`);
}
if (!isAbsolute(values.out)) throw new Error("--out must be absolute");
// The framework-specific observation points. Next.js runs cart mutations as
// server actions (POST with a `Next-Action` header) and fetches RSC payloads
// for client navigations (`RSC` header); the Uno port POSTs to /api/cart* and
// fetches the target document with fetch().
const APPS = {
  reference: {
    isAction: (request) => request.method() === "POST" && Boolean(request.headers()["next-action"]),
    isNavigation: (request) => Boolean(request.headers()["rsc"]),
    emptiedCart: (html) => /totalQuantity\\?":0[,}]/.test(html),
  },
  uno: {
    isAction: (request) => request.method() === "POST" && new URL(request.url()).pathname.startsWith("/api/cart"),
    isNavigation: (request) => request.resourceType() === "fetch" && request.method() === "GET",
    emptiedCart: (html) => /&quot;lines&quot;:\[\]|"lines":\[\]/.test(html),
  },
};
if (!(values.app in APPS)) throw new Error(`unknown --app ${values.app}`);
const APP = APPS[values.app];
const BASE = values.base.replace(/\/$/, "");
const OUT = values.out;
const PART = values.part;

const ROUTES = [
  ["home", "/"],
  ["search", "/search"],
  ["search-q-shirt", "/search?q=shirt"],
  ["search-q-acme-black", "/search?q=acme%20black"],
  ["search-q-no-results", "/search?q=zzzz"],
  ["search-sort-trending", "/search?sort=trending-desc"],
  ["search-sort-latest", "/search?sort=latest-desc"],
  ["search-sort-price-asc", "/search?sort=price-asc"],
  ["search-sort-price-desc", "/search?sort=price-desc"],
  ["search-q-shirt-sort-price-desc", "/search?q=shirt&sort=price-desc"],
  ["search-q-repeated-error", "/search?q=a&q=b"],
  ["collection-shirts", "/search/shirts"],
  ["collection-shirts-sort-price-desc", "/search/shirts?sort=price-desc"],
  ["collection-electronics", "/search/electronics"],
  ["collection-hidden-carousel", "/search/hidden-homepage-carousel"],
  ["collection-unknown", "/search/does-not-exist"],
  ["product-circles", "/product/acme-circles-t-shirt"],
  [
    "product-circles-black-m",
    "/product/acme-circles-t-shirt?color=Black&size=M",
  ],
  ["product-circles-image-2", "/product/acme-circles-t-shirt?image=2"],
  ["product-hoodie-xxl", "/product/acme-hoodie?color=Black&size=XXL"],
  ["product-mug-default-variant", "/product/acme-mug"],
  ["product-geo-tote-sold-out", "/product/acme-geo-tote"],
  ["product-bomber-portrait", "/product/acme-bomber-jacket"],
  ["product-hidden-sample", "/product/acme-sample-tee"],
  ["product-unknown", "/product/does-not-exist"],
  ["page-about", "/about"],
  ["page-faq", "/frequently-asked-questions"],
  ["page-checkout", "/checkout"],
  ["page-unknown", "/does-not-exist"],
  ["sitemap", "/sitemap.xml"],
  ["robots", "/robots.txt"],
];

const IMAGE_ROUTES = [
  ["og-root", "/opengraph-image"],
  ["og-page-about", "/about/opengraph-image"],
  ["og-collection-shirts", "/search/shirts/opengraph-image"],
  ["revalidate-post", "/api/revalidate", "POST"],
  ["revalidate-get", "/api/revalidate", "GET"],
  ["catalog-image", "/catalog/images/acme-cup-black.png"],
  ["favicon", "/favicon.ico"],
];

const VIEWPORTS = {
  desktop: {
    viewport: { width: 1440, height: 900 },
    deviceScaleFactor: 1,
    isMobile: false,
    hasTouch: false,
  },
  mobile: {
    viewport: { width: 390, height: 844 },
    deviceScaleFactor: 3,
    isMobile: true,
    hasTouch: true,
  },
};
const SCHEMES = values.scheme === "all" ? ["light", "dark"] : [values.scheme];
for (const scheme of SCHEMES) {
  if (!["light", "dark"].includes(scheme)) {
    throw new Error(`unknown --scheme ${scheme}`);
  }
}
const RUN = `${values.device}-${values.scheme}`;
// One device per run keeps each guarded run short.
const DEVICES =
  values.device === "all" ? ["desktop", "mobile"] : [values.device];
for (const device of DEVICES) {
  if (!(device in VIEWPORTS)) throw new Error(`unknown --device ${device}`);
}
const DISMISSED_TOAST = { name: "welcome-toast", value: "2", url: BASE };

const ensure = (dir) => (mkdirSync(dir, { recursive: true }), dir);

async function launch() {
  return chromium.launch({
    executablePath: values.chromium,
    headless: true,
  });
}

async function newContext(browser, { device, scheme, toast }) {
  const context = await browser.newContext({
    ...VIEWPORTS[device],
    colorScheme: scheme,
    locale: "en-US",
    timezoneId: "UTC",
  });
  if (!toast) await context.addCookies([DISMISSED_TOAST]);
  return context;
}

// Wait until the page is settled: lazy images triggered by scrolling through
// the page, network idle, fonts loaded, every image complete. Bounded.
async function settle(page) {
  // Cold /_next/image AVIF encodes can take many seconds per image.
  await page.waitForLoadState("networkidle", { timeout: 180_000 });
  await page.evaluate(async () => {
    const step = window.innerHeight;
    for (let y = 0; y < document.documentElement.scrollHeight; y += step) {
      window.scrollTo(0, y);
      await new Promise((r) => setTimeout(r, 120));
    }
    window.scrollTo(0, 0);
  });
  await page.waitForLoadState("networkidle", { timeout: 180_000 });
  await page.waitForFunction(
    () =>
      document.fonts.status === "loaded" &&
      [...document.images].every((img) => {
        // Lazy images in horizontally scrolled rows (carousel, related
        // products) legitimately stay unloaded until scrolled into view.
        const rect = img.getBoundingClientRect();
        const offscreen = rect.right <= 0 || rect.left >= window.innerWidth;
        return img.complete || (img.loading === "lazy" && offscreen);
      }),
    null,
    { timeout: 120_000 },
  );
}

// Delays server-action POSTs so pending UI states can be observed.
async function delayServerActions(page, milliseconds) {
  await page.route("**/*", async (route) => {
    const request = route.request();
    if (APP.isAction(request)) {
      await new Promise((r) => setTimeout(r, milliseconds));
    }
    await route.continue();
  });
}

async function shot(page, dir, name, { fullPage }) {
  await page.screenshot({
    path: join(dir, `${name}.png`),
    fullPage,
    animations: "disabled",
    caret: "hide",
  });
}

// ---------------------------------------------------------------- HTML
async function captureHtml() {
  const dir = ensure(join(OUT, "html"));
  const index = [];
  for (const [name, path, method = "GET"] of [...ROUTES, ...IMAGE_ROUTES]) {
    const response = await fetch(`${BASE}${path}`, {
      method,
      headers: { "accept-encoding": "identity" },
      redirect: "manual",
    });
    const body = Buffer.from(await response.arrayBuffer());
    const gzip = await fetch(`${BASE}${path}`, {
      method,
      headers: { "accept-encoding": "gzip" },
      redirect: "manual",
    });
    const gzipBytes = (await gzip.arrayBuffer()).byteLength;
    const contentType = response.headers.get("content-type") ?? "";
    const textual = /html|xml|text|json/.test(contentType);
    const extension = contentType.includes("html")
      ? "html"
      : contentType.includes("xml")
        ? "xml"
        : contentType.includes("json")
          ? "json"
          : contentType.includes("text")
            ? "txt"
            : null;
    if (textual && extension) {
      writeFileSync(join(dir, `${name}.${extension}`), body);
    }
    const headers = [...response.headers.entries()]
      .map(([k, v]) => `${k}: ${v}`)
      .join("\n");
    writeFileSync(
      join(dir, `${name}.headers.txt`),
      `${method} ${path}\nHTTP ${response.status}\n${headers}\n`,
    );
    index.push({
      name,
      method,
      path,
      status: response.status,
      contentType,
      identityBytes: body.byteLength,
      gzipBytes,
    });
    console.log(
      `html ${response.status} ${body.byteLength}B ${method} ${path}`,
    );
  }
  writeFileSync(join(dir, "index.json"), JSON.stringify(index, null, 2));
}

// ---------------------------------------------------------------- network
const NETWORK_ROUTES = [
  ["home", "/"],
  ["search", "/search"],
  ["search-q-shirt", "/search?q=shirt"],
  ["collection-shirts", "/search/shirts"],
  ["product-circles", "/product/acme-circles-t-shirt"],
  ["page-about", "/about"],
  ["page-unknown", "/does-not-exist"],
];

async function captureNetwork(browser) {
  const dir = ensure(join(OUT, "network"));
  const summary = [];
  for (const device of DEVICES) {
    for (const [name, path] of NETWORK_ROUTES) {
      // Cold visitor: no cookies at all, so the cart-creation action runs.
      const context = await browser.newContext({
        ...VIEWPORTS[device],
        colorScheme: "light",
        locale: "en-US",
        timezoneId: "UTC",
      });
      const page = await context.newPage();
      const requests = [];
      page.on("requestfinished", async (request) => {
        const response = await request.response();
        const sizes = await request.sizes();
        let decodedBytes = null;
        try {
          decodedBytes = (await response.body()).byteLength;
        } catch {
          decodedBytes = null;
        }
        requests.push({
          url: request.url().replace(BASE, ""),
          method: request.method(),
          resourceType: request.resourceType(),
          serverAction: request.headers()["next-action"] ?? null,
          rsc: request.headers()["rsc"] ?? null,
          status: response.status(),
          contentType: response.headers()["content-type"] ?? null,
          contentEncoding: response.headers()["content-encoding"] ?? null,
          transferBodyBytes: sizes.responseBodySize,
          responseHeadersBytes: sizes.responseHeadersSize,
          decodedBodyBytes: decodedBytes,
        });
      });
      // No scrolling: this is the load of an unscrolled viewport.
      await page.goto(`${BASE}${path}`);
      await page.waitForLoadState("networkidle", { timeout: 180_000 });
      await page.waitForTimeout(2000);
      await page.waitForLoadState("networkidle", { timeout: 180_000 });
      requests.sort((a, b) => a.url.localeCompare(b.url));
      writeFileSync(
        join(dir, `${device}-${name}.json`),
        JSON.stringify({ device, path, requests }, null, 2),
      );
      const total = (filter) =>
        requests
          .filter(filter)
          .reduce((sum, r) => sum + (r.transferBodyBytes ?? 0), 0);
      summary.push({
        device,
        path,
        requests: requests.length,
        documentBytes: total((r) => r.resourceType === "document"),
        scriptBytes: total((r) => r.resourceType === "script"),
        stylesheetBytes: total((r) => r.resourceType === "stylesheet"),
        fontBytes: total((r) => r.resourceType === "font"),
        imageBytes: total((r) => r.resourceType === "image"),
        fetchBytes: total((r) => r.resourceType === "fetch"),
        totalTransferBytes: total(() => true),
      });
      console.log(`network ${device} ${path}: ${requests.length} requests`);
      await context.close();
    }
  }
  writeFileSync(
    join(dir, `summary-${values.device}.json`),
    JSON.stringify(summary, null, 2),
  );
}

// ---------------------------------------------------------------- screens
const PAGE_STATES = ROUTES.filter(
  ([name]) => !["sitemap", "robots"].includes(name),
);

async function captureScreens(browser) {
  const urls = [];
  for (const device of DEVICES) {
    for (const scheme of SCHEMES) {
      const dir = ensure(join(OUT, "screenshots", `${device}-${scheme}`));
      const context = await newContext(browser, {
        device,
        scheme,
        toast: false,
      });
      const page = await context.newPage();

      // Resumable: a guarded run stopped for host pressure loses little.
      const have = (name) => existsSync(join(dir, `${name}.png`));
      for (const [name, path] of PAGE_STATES) {
        if (have(name)) continue;
        await page.goto(`${BASE}${path}`);
        await settle(page);
        await shot(page, dir, `${name}`, { fullPage: true });
      }

      // Welcome toast for a first-time visitor (only shown when the
      // viewport is at least 650px tall).
      if (!have("home-welcome-toast")) {
        const fresh = await newContext(browser, {
          device,
          scheme,
          toast: true,
        });
        const p = await fresh.newPage();
        await p.goto(`${BASE}/`);
        await settle(p);
        await p.waitForTimeout(800);
        await shot(p, dir, "home-welcome-toast", { fullPage: false });
        await fresh.close();
      }

      // Variant selection through the UI, recording produced URLs.
      if (!have("product-circles-next-image")) {
        await page.goto(`${BASE}/product/acme-circles-t-shirt`);
        await settle(page);
        await page.getByTitle("Color Blue", { exact: true }).click();
        await page.waitForURL(/color=Blue/);
        await settle(page);
        await shot(page, dir, "product-circles-select-blue", {
          fullPage: false,
        });
        urls.push({
          device,
          scheme,
          step: "click Color Blue",
          url: page.url(),
        });
        await page.getByTitle("Size M", { exact: true }).click();
        await page.waitForURL(/size=M/);
        await settle(page);
        await shot(page, dir, "product-circles-select-blue-m", {
          fullPage: false,
        });
        urls.push({ device, scheme, step: "click Size M", url: page.url() });
        await page.getByRole("button", { name: "Next product image" }).click();
        await page.waitForURL(/image=1/);
        await settle(page);
        await shot(page, dir, "product-circles-next-image", {
          fullPage: false,
        });
        urls.push({
          device,
          scheme,
          step: "click Next product image",
          url: page.url(),
        });
        writeFileSync(
          join(dir, "produced-urls.json"),
          JSON.stringify(
            urls.filter((u) => u.device === device && u.scheme === scheme),
            null,
            2,
          ),
        );
      }

      // Empty cart modal.
      if (!have("cart-empty")) {
        await page.goto(`${BASE}/`);
        await settle(page);
        await page.getByRole("button", { name: "Open cart" }).click();
        await page.getByText("Your cart is empty.").waitFor();
        await page.waitForTimeout(400);
        await shot(page, dir, "cart-empty", { fullPage: false });
      }

      if (device === "mobile" && !have("collection-dropdown-open")) {
        await page.goto(`${BASE}/`);
        await settle(page);
        await page.getByRole("button", { name: "Open mobile menu" }).click();
        await page.getByRole("button", { name: "Close mobile menu" }).waitFor();
        await page.waitForTimeout(400);
        await shot(page, dir, "mobile-menu-open", { fullPage: false });

        await page.goto(`${BASE}/search`);
        await settle(page);
        await page
          .getByText("Relevance", { exact: true })
          .filter({ visible: true })
          .first()
          .click();
        await page.waitForTimeout(200);
        await shot(page, dir, "search-sort-dropdown-open", { fullPage: false });
        await page.goto(`${BASE}/search/shirts`);
        await settle(page);
        await page
          .getByText("Shirts", { exact: true })
          .filter({ visible: true })
          .first()
          .click();
        await page.waitForTimeout(200);
        await shot(page, dir, "collection-dropdown-open", { fullPage: false });
      }

      // Search loading skeleton: hold the RSC response of a client navigation.
      if (!have("search-navigation-pending")) {
        const p = await context.newPage();
        await p.goto(`${BASE}/search`);
        await settle(p);
        let release;
        const held = new Promise((r) => (release = r));
        await p.route("**/search?sort=price-asc*", async (route) => {
          if (APP.isNavigation(route.request())) await held;
          await route.continue();
        });
        if (device === "mobile") {
          await p
            .getByText("Relevance", { exact: true })
            .filter({ visible: true })
            .first()
            .click();
          await p
            .getByRole("link", { name: "Price: Low to high" })
            .filter({ visible: true })
            .first()
            .click();
        } else {
          await p
            .getByRole("link", { name: "Price: Low to high" })
            .first()
            .click();
        }
        await p.waitForTimeout(600);
        await shot(p, dir, "search-navigation-pending", { fullPage: false });
        release();
        await p.waitForURL(/sort=price-asc/);
        await p.close();
      }
      if (!have("search-submit-result")) {
        const p = await context.newPage();
        await p.goto(`${BASE}/`);
        await settle(p);
        let release;
        const held = new Promise((r) => (release = r));
        await p.route("**/search**", async (route) => {
          if (APP.isNavigation(route.request())) await held;
          await route.continue();
        });
        if (device === "mobile") {
          await p.getByRole("button", { name: "Open mobile menu" }).click();
          const input = p.getByPlaceholder("Search for products...").last();
          await input.fill("hoodie");
          await input.press("Enter");
        } else {
          const input = p.getByPlaceholder("Search for products...").first();
          await input.fill("hoodie");
          await input.press("Enter");
        }
        await p.waitForTimeout(600);
        await shot(p, dir, "search-submit-loading", { fullPage: false });
        release();
        await p.waitForURL(/q=hoodie/);
        await settle(p);
        urls.push({
          device,
          scheme,
          step: "submit search 'hoodie'",
          url: p.url(),
        });
        await shot(p, dir, "search-submit-result", { fullPage: false });
        await p.close();
      }

      await context.close();
      console.log(`screens ${device}-${scheme} done`);
    }
  }
  // Variant/gallery URLs are written per directory as they are produced;
  // search URLs are appended here.
  for (const entry of urls.filter((u) => u.step.startsWith("submit"))) {
    const file = join(
      OUT,
      "screenshots",
      `${entry.device}-${entry.scheme}`,
      "produced-urls.json",
    );
    const existing = existsSync(file)
      ? JSON.parse(readFileSync(file, "utf8"))
      : [];
    if (!existing.some((e) => e.step === entry.step)) existing.push(entry);
    writeFileSync(file, JSON.stringify(existing, null, 2));
  }
}

// ---------------------------------------------------------------- cart
// End-to-end cart flow with assertions; screenshots of each step, including
// optimistic/pending states while server actions are held back.
async function captureCart(browser) {
  const log = [];
  for (const device of DEVICES) {
    for (const scheme of SCHEMES) {
      const dir = ensure(join(OUT, "screenshots", `${device}-${scheme}`));
      const context = await newContext(browser, {
        device,
        scheme,
        toast: false,
      });
      const page = await context.newPage();
      const actions = [];
      inFlight.set(page, 0);
      const isAction = (request) => APP.isAction(request);
      page.on("request", (request) => {
        if (isAction(request)) {
          actions.push(request.url().replace(BASE, ""));
          inFlight.set(page, inFlight.get(page) + 1);
        }
      });
      const done = (request) => {
        if (isAction(request)) inFlight.set(page, inFlight.get(page) - 1);
      };
      page.on("requestfinished", done);
      page.on("requestfailed", done);

      await page.goto(
        `${BASE}/product/acme-circles-t-shirt?color=Black&size=M`,
      );
      await settle(page);
      // The cart is created by a server action after hydration.
      await expectCookie(context, "cartId");
      const cartId = (await context.cookies()).find((c) => c.name === "cartId");

      await delayServerActions(page, 1500);
      await page.getByRole("button", { name: "Add to cart" }).click();
      await page.getByText("My Cart").waitFor();
      await page.waitForTimeout(400);
      await shot(page, dir, "cart-add-pending", { fullPage: false });
      await waitForActionsToSettle(page);
      await shot(page, dir, "cart-one-item", { fullPage: false });
      await assertCartLine(page, { quantity: "1", total: "$20.00" });

      await page
        .getByRole("button", { name: "Increase item quantity" })
        .click();
      await page.waitForTimeout(300);
      await shot(page, dir, "cart-increase-pending", { fullPage: false });
      await waitForActionsToSettle(page);
      await assertCartLine(page, { quantity: "2", total: "$40.00" });
      await shot(page, dir, "cart-quantity-2", { fullPage: false });

      // A second variant and a second product, to show sorting and totals.
      await page.getByRole("button", { name: "Close cart" }).click();
      await page.goto(`${BASE}/product/acme-hoodie?color=Black&size=XXL`);
      await settle(page);
      await page.getByRole("button", { name: "Add to cart" }).click();
      await page.getByText("My Cart").waitFor();
      await waitForActionsToSettle(page);
      await shot(page, dir, "cart-two-products", { fullPage: false });
      await assertText(page, "$95.00");

      await page
        .getByRole("button", { name: "Reduce item quantity" })
        .first()
        .click();
      await waitForActionsToSettle(page);
      await page.waitForTimeout(300);
      await shot(page, dir, "cart-after-decrease", { fullPage: false });

      const removes = page.getByRole("button", { name: "Remove cart item" });
      await removes.first().click();
      await page.waitForTimeout(300);
      await shot(page, dir, "cart-remove-pending", { fullPage: false });
      await waitForActionsToSettle(page);
      await shot(page, dir, "cart-after-remove", { fullPage: false });

      // Checkout: pending dots, then the local checkout page.
      await page.getByRole("button", { name: "Proceed to Checkout" }).click();
      await page.waitForTimeout(300);
      await shot(page, dir, "cart-checkout-pending", { fullPage: false });
      await page.waitForURL(/\/checkout$/, { timeout: 15000 });
      await settle(page);
      await shot(page, dir, "checkout-page", { fullPage: true });

      // Reload proves the server holds the cart; then empty it completely.
      await page.goto(`${BASE}/`);
      await settle(page);
      await page.getByRole("button", { name: "Open cart" }).click();
      await page.getByText("My Cart").waitFor();
      while ((await removes.count()) > 0) {
        await removes.first().click();
        await waitForActionsToSettle(page);
      }
      await page.getByText("Your cart is empty.").waitFor();
      await page.waitForTimeout(300);
      await shot(page, dir, "cart-emptied", { fullPage: false });

      const html = await (
        await fetch(`${BASE}/`, {
          headers: { cookie: `cartId=${cartId.value}; welcome-toast=2` },
        })
      ).text();
      assert.ok(APP.emptiedCart(html), "the server cart is empty after the flow");
      log.push({
        device,
        scheme,
        cartIdCookie: cartId,
        serverActions: actions,
      });
      await context.close();
      console.log(`cart ${device}-${scheme} passed`);
    }
  }
  writeFileSync(
    join(OUT, `cart-flow-${RUN}.json`),
    JSON.stringify(log, null, 2),
  );
}

async function expectCookie(context, name) {
  for (let i = 0; i < 50; i += 1) {
    if ((await context.cookies()).some((c) => c.name === name)) return;
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`cookie ${name} was never set`);
}

// Server actions in flight per page (delayed ones included).
const inFlight = new Map();

async function waitForActionsToSettle(page) {
  for (let i = 0; i < 300 && inFlight.get(page) > 0; i += 1) {
    await page.waitForTimeout(100);
  }
  if (inFlight.get(page) > 0) throw new Error("server actions never settled");
  await page.waitForTimeout(700);
}

async function assertCartLine(page, { quantity, total }) {
  const panel = page.locator("[id^=headlessui-dialog-panel]");
  await panel.getByText(total, { exact: false }).first().waitFor();
  const quantities = await panel.locator("p.w-6 span").allTextContents();
  assert.ok(quantities.includes(quantity), `quantities ${quantities}`);
}

async function assertText(page, text) {
  await page
    .locator("[id^=headlessui-dialog-panel]")
    .getByText(text)
    .first()
    .waitFor();
}

const browser = await launch();
try {
  if (PART === "html" || PART === "all") await captureHtml();
  if (PART === "network" || PART === "all") await captureNetwork(browser);
  if (PART === "screens" || PART === "all") await captureScreens(browser);
  if (PART === "cart" || PART === "all") await captureCart(browser);
  console.log(`browser: Chromium ${browser.version()}`);
} finally {
  await browser.close();
}
