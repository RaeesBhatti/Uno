# Uno Commerce

The Uno port of [Vercel Next.js Commerce](https://github.com/vercel/commerce)
at upstream commit `3761e52e60df9c6a316e067dbfd7032e494d3634`, built to look
and behave exactly like the reference app on the shared local catalog
(`fixtures/`, see its README) so the two can be benchmarked page for page:
a native Uno HTTP server plus a browser program compiled from Uno.

The reference is branch `local-catalog` of the Next.js clone
(`.context/nextjs-commerce`); its observed behaviour is recorded in
`.context/reference/` (`BEHAVIOR.md`, screenshots, HTML, network logs).
Where the two differ, the difference is listed in
[Differences from the reference](#differences-from-the-reference) with its
reason and its effect on a benchmark. Provenance and licences are in
[PROVENANCE.md](./PROVENANCE.md).

## Layout

| Path | Role |
| --- | --- |
| `server.uno` | Native server: configuration, startup validation, routing, pages, cart API, static files, `/_next/image`. |
| `catalog.uno` | The local catalog provider: `catalog.json` decoding against the structure of `catalog.schema.json`, every fixture README rule, the read model and the queries (search, sort, collections, recommendations, menus, pages). |
| `product.uno` | Product read model, its wire schema and the product page's selection rules (selected variant, option availability, gallery index, cart line URLs). Shared with the browser. |
| `cart.uno` | The storefront cart, its wire schema, derived totals and the optimistic transitions. Shared. |
| `cart_store.uno` | The in-process cart store and upstream's cart server actions (`components/cart/actions.ts`). Server only. |
| `views.uno` | All markup (`uno:html` JSX), reproducing the settled DOM of the reference. Shared: the server renders documents, the browser re-renders regions and overlays. |
| `boot.uno` | The two state scripts a page hands to the browser: the page state (page kind, product, menus; prerendered per route at startup) and the visitor's server cart (per request). Shared schemas. |
| `client.uno`, `browser_host.mjs` | The browser program (cart, variant selector, gallery, mobile menu, dropdowns, welcome toast, client navigation) and its DOM host shim (events in, DOM effects out; no decisions). |
| `money.uno`, `urlencoded.uno`, `text.uno`, `sorting.uno` | Prices and their en-US display; WHATWG `URLSearchParams` parsing and serialization; `toLowerCase`/whitespace/`parseInt`; upstream's sort list. Shared. |
| `image_variants.uno` | `/_next/image` request validation and format negotiation over the pre-generated variants. |
| `assets/` | Vendored upstream build outputs and their licences (see PROVENANCE.md). |
| `tools/image-variants.mjs` | Build tool: pre-generates every `/_next/image` response with Next.js's encoder settings. |
| `build.mjs` | The build. |
| `test.mjs`, `tests/compile_fail/` | Integration tests against the built server and compile-time invariant fixtures. |
| `parity/` | Visual and behavioural parity tooling (Chromium via Playwright). |
| `fixtures/` | The shared catalog (read-only; owned by the fixture's README). |

## Build

Prerequisites: a compiler from this tree and the LLVM tools it needs
(`UNO_OPT_BIN`, `UNO_CLANG_BIN` when they are not on `PATH`), Node.js, and
the pinned tool dependencies:

```sh
npm ci --prefix packages/dev                  # esbuild (web assembly)
npm ci --prefix examples/commerce/tools       # sharp 0.34.5 (image variants)
npm ci --prefix examples/commerce/parity      # playwright-core, pixelmatch (parity only)
```

Then, on this workstation through the build guard:

```sh
tools/safe-build -- node examples/commerce/build.mjs \
  --compiler ~/.local/state/uno/toolchain/current/bin/uno \
  --target-triple x86_64-unknown-linux-gnu \
  --out "$PWD/examples/commerce/build/release"
```

All three options are required. The output directory receives
`native/server`, the intermediate `compiler-web/` graph (not deployed) and
`public/`, the asset directory the server requires: `assets.json`, the
assembled browser program `client-<sha256/16>.mjs` and its `.gz`, the
vendored stylesheets, font, icons, Open Graph card and licences, and
`image-variants/` (1,482 files, 30 MB; the first run encodes them in a few
minutes, later runs reuse unchanged ones). The build fails loudly on any
compiler, assembly or encoding error; there is no fallback.

## Run

Every setting is required; none has a default:

| Variable | Example | Meaning |
| --- | --- | --- |
| `UNO_COMMERCE_HOST` | `127.0.0.1` | Bind address. |
| `UNO_COMMERCE_PORT` | `3001` | Bind port (`0` = ephemeral; stdout prints `LISTEN <port>`). |
| `UNO_COMMERCE_CATALOG_DIR` | `$PWD/examples/commerce/fixtures` | Absolute fixture directory (`catalog.json`, `catalog.schema.json`, `images/`). |
| `UNO_COMMERCE_ASSET_DIR` | `$PWD/examples/commerce/build/release/public` | Absolute asset directory from the build. |
| `UNO_COMMERCE_BASE_URL` | `http://localhost:3000` | Origin used in metadata, robots and sitemap (upstream's `baseUrl`). |
| `UNO_COMMERCE_SITE_NAME` | `Acme Store` | Upstream `SITE_NAME`; must equal the name the vendored Open Graph card shows. |
| `UNO_COMMERCE_COMPANY_NAME` | `Acme Inc.` | Upstream `COMPANY_NAME`. |
| `UNO_COMMERCE_CONNECTION_CAPACITY` | `256` | Maximum simultaneous connections (2-4096). |
| `UNO_COMMERCE_BACKLOG` | `128` | Listen backlog (1-4096). |

```sh
UNO_COMMERCE_HOST=127.0.0.1 UNO_COMMERCE_PORT=3001 \
UNO_COMMERCE_CATALOG_DIR="$PWD/examples/commerce/fixtures" \
UNO_COMMERCE_ASSET_DIR="$PWD/examples/commerce/build/release/public" \
UNO_COMMERCE_BASE_URL=http://localhost:3000 \
UNO_COMMERCE_SITE_NAME="Acme Store" UNO_COMMERCE_COMPANY_NAME="Acme Inc." \
UNO_COMMERCE_CONNECTION_CAPACITY=256 UNO_COMMERCE_BACKLOG=128 \
  examples/commerce/build/release/native/server
```

On this workstation run it under `tools/safe-build --service <seconds> --`.
For a like-for-like benchmark run the reference with
`scripts/local-catalog.sh start` (port 3000) and this server with the same
`UNO_COMMERCE_BASE_URL=http://localhost:3000`, so metadata, robots and
sitemap URLs are byte-identical.

Before listening the server validates, and refuses to start (exit status 1,
every problem printed with its JSON path) when anything fails: the
configuration; the SHA-256 of `catalog.schema.json` (the schema this port's
decoder implements, fixture rule 12); `catalog.json` against that structure
(closed objects, patterns, ranges, list sizes) and every rule of the fixture
README (uniqueness, variants, `Default Title`, reserved names, references,
required entities, menu paths, page markup, timestamps, PNG headers of every
image); the currency (only `USD` is supported, see below); the asset
manifest, the client script name, every static file, and that the image
variants were generated from the current fixture images.

## Routes

| Request | Response |
| --- | --- |
| `GET /`, `/search[?q=&sort=]`, `/search/<collection>`, `/product/<handle>[?<option>=&image=]`, `/<page>` | The page, `200`. Unknown collection/product/page: the not-found UI with `noindex`, still `200` (upstream). A repeated `q`: the error card, `200` (upstream). |
| Any other path (e.g. `/a/b`) | The not-found UI, `404`. |
| `GET /path/`, `GET /path?..` with a trailing slash | `308` to the path without it (`Location`, `Refresh`). |
| Malformed `%` escape in the path | `500 Internal Server Error` (text). |
| `GET /robots.txt`, `/sitemap.xml`, `/favicon.ico`, `/opengraph-image` | As upstream; hidden products/collections are not in the sitemap. |
| `GET /<page>/opengraph-image`, `/search/<collection>/opengraph-image` | `500` (upstream defect, kept). |
| `POST /api/revalidate` / other methods | `501` JSON / `405`. |
| `GET /catalog/images/<file>` | The fixture PNG, weak ETag, `304` on `If-None-Match`. |
| `GET /_next/image?url=&w=&q=` | Next.js's validation and messages (`400`), AVIF/WebP/PNG by `Accept`, strong ETag, `304`. |
| `GET /_next/static/media/Geist_Variable-s.p.70416cc0.woff2`, `/_uno/client-<hash>.mjs` | Font (preloaded like upstream), browser program (`gzip` when accepted). |
| `POST /api/cart`, `/api/cart/{add,update,remove,checkout}` | The browser's replacement for upstream's server actions (below). |
| Other methods | Reproduce Next.js: prerendered routes `405`, dynamic pages render for POST/PUT/DELETE/PATCH and `400` for OPTIONS, sitemap OPTIONS `204`, public files `500`. |

## Cart

Carts live in the server's state for the life of the process (fixture README
"Cart semantics"). `POST /api/cart` creates one and sets
`cartId=<uuid v4>; Path=/; SameSite=Lax` (a session cookie, like upstream's
`cookies().set`); the browser calls it after boot whenever the page had no
known cart, exactly where upstream's modal calls `createCartAndSetCookie`.
`add` (`{"merchandiseId": <id|null>}`), `update`
(`{"merchandiseId", "quantity"}`) and `remove` (`{"merchandiseId"}`)
implement upstream's `addItem`, `updateItemQuantity` and `removeItem`
including their status texts (`Error adding item to cart`, `Item not found
in cart`, ...); each answers `{"message": <status|null>, "cart": <cart|null>}`.
Malformed bodies (bad JSON, unknown fields, non-integer quantities) answer
`400`. `checkout` answers `{"redirect": "/checkout"}` and the browser
navigates there. The browser applies changes optimistically and replaces
them with the server cart when the action settles, like `useOptimistic`.

## Tests

```sh
tools/safe-build -- node examples/commerce/test.mjs \
  --compiler ~/.local/state/uno/toolchain/current/bin/uno \
  --build "$PWD/examples/commerce/build/release"
```

Compiles each `tests/compile_fail/*.uno` and requires its declared first
error (forging `Money`, `Currency`, `Catalog`, a cart `Uuid` or the cart
`Store`, or a product without variants does not compile). Then it starts the
built server on an ephemeral port and checks, over TCP: pages, ordering and
query semantics, the error and not-found states, URL normalization, robots,
sitemap, images and `/_next/image` (including byte identity with the
reference's AVIF and every rejection message), the cart API with merges,
updates, removals, quantity bounds, unknown/unavailable variants, missing,
malformed and unknown cookies and malformed bodies, checkout, and finally
that the server refuses to start for nine invalid settings and twenty
corrupted fixture copies (the reference's thirteen cases plus seven more).
Nothing is mocked.

## Parity tooling

Both apps must be running (reference on 3000, the port e.g. on 3001).

```sh
# Visual: screenshots of every route and state (same flows, viewports,
# schemes and timings as the reference record) and a pixel-diff report.
tools/safe-build -- node examples/commerce/parity/visual.mjs --app uno \
  --base http://127.0.0.1:3001 --out "$PWD/examples/commerce/build/parity/uno" \
  --reference-screenshots "$PWD/.context/reference/screenshots" \
  --chromium /usr/lib/chromium/chromium

# Behaviour: statuses, key headers and bodies of 40 requests, the settled DOM,
# title and metadata of 35 routes, and full cart/navigation/toast/mobile flows,
# diffed between the two apps.
tools/safe-build -- node examples/commerce/parity/behavior.mjs \
  --reference http://127.0.0.1:3000 --uno http://127.0.0.1:3001 \
  --chromium /usr/lib/chromium/chromium --out "$PWD/examples/commerce/build/parity/behavior"
```

`capture.mjs` is the reference's capture script with one switch, `--app`,
for the two framework-specific observation points (server actions vs
`/api/cart*`, RSC fetches vs document fetches). It can recapture the
reference too (`--app reference`), which separates app differences from
noise in the recorded screenshots (see the results below). Both scripts are
resumable.

### Results (toolchain eb9aa0c4, release build)

- **Behaviour** (`parity/behavior.mjs`): 213 observations, 212 identical. The
  one difference is `GET //search` (R8, below).
- **Visual** against the recorded reference (`.context/reference/screenshots`,
  198 PNGs across desktop/mobile x light/dark): 150 identical; 25 differ by at
  most 105 px (<= 0.008%: hover and backdrop-blur compositing pixels under
  the pointer, the same kind of noise the reference shows between its own
  runs); 22 desktop search, collection and product pages differ by 0.5-2.1%
  in one or two tiles because Chromium picked a different cached `srcset`
  candidate (see the table below; identical with a cold cache); and
  `mobile-dark/search-submit-result` differs because the recorded reference
  caught its dropdown label empty and the result image still loading.
- **Reference against itself** (same script, recaptured): 177 of 198
  identical, the rest differ by the same kinds of noise (up to 28% on the
  timing-sensitive `search-submit-result`), which bounds what pixel parity
  can mean here. Uno against that recapture: 153 identical.

## Differences from the reference

Behaviour a user sees is meant to be identical; these are the known
differences, why they exist and what they mean for a benchmark.

### Transport and runtime

| Difference | Reason | Benchmark impact |
| --- | --- | --- |
| HTML, XML and JSON responses are not compressed (the browser program is, pre-compressed at build time). | No compressor exists for posix servers yet (toolchain request R5, in progress). | Documents travel uncompressed: e.g. the homepage is ~148 KB on the wire vs ~50 KB gzip upstream. Compare decoded sizes, or wait for R5. |
| Requests are handled one at a time. | `packages/web/server.uno` serves serially and native `await` is synchronous. | Concurrent load queues behind one request; throughput-under-concurrency comparisons measure that. |
| Pages are rendered per request around fragments prerendered once at startup (homepage body, product tiles, related rows, footers, the page state of every route) instead of Next's build-time PPR shell plus streamed holes. | The catalog is immutable for the life of the process, as upstream's prerender assumes. | Measured on the same host, one request at a time: 9-16 ms per page, 18-26 ms for product pages, vs 10-17 ms upstream. |
| No RSC payload, no hydration: the document is the final DOM plus a small boot state; navigation fetches whole documents. | Not a React app. | Documents are smaller decoded (homepage 148 KB vs 254 KB); navigations transfer documents (with the ~65 KB inlined CSS) instead of RSC payloads. |
| No link prefetching. | Next prefetches RSC for links in view; a document prefetch would double page loads. | Fewer requests and bytes on a cold load (upstream: 13-60 prefetch requests per page). |
| One browser bundle (`client-<hash>.mjs`, ~730 KB decoded / 61 KB gzip) instead of 13 chunks (~600 KB / 179 KB). | esbuild assembly of one Uno program. | Fewer, smaller script requests. |
| Cart creation and mutations are small JSON requests to `/api/cart*` instead of server actions answering RSC re-renders (~33 KB gzip each). | No server actions. | Much smaller action responses. |
| Variant and image selection change the URL (`replaceState`) and re-render in the browser without a server request. | Upstream's `router.replace` refetches RSC. | One request fewer per click. |
| `/_next/image` responses are pre-generated at build time (byte-identical bytes and ETags, same validation and negotiation) and lack `X-Nextjs-Cache`. | No image encoder in Uno; the build runs Next's encoder settings with the same sharp/libvips. | No cold-encode latency (upstream takes seconds per first variant); warm responses are equivalent. |
| No `X-Powered-By`, `x-nextjs-*`, `Vary: rsc, ...` headers; `Content-Length` instead of chunked encoding. | Framework identity headers. | A few hundred bytes per response. |
| `GET //search` answers `400` instead of `308 /search`. | `uno:url` deliberately rejects origin-form targets starting with `//` as an authority-confusion guard (toolchain request R8 was rejected; the decision is forwarded to the user). | None in practice. |

### Rendering and interaction

| Difference | Reason | Benchmark impact |
| --- | --- | --- |
| Search lowercases ASCII only. | `uno:string` has no Unicode case mapping yet (R2, in progress). Every fixture string is ASCII, so only non-ASCII queries can differ. | None for the fixture. |
| Prices are always formatted en-US; upstream's client re-formats in the browser's locale (`Intl.NumberFormat(undefined)`). | No `Intl` on the server; the capture locale is en-US, where both agree. | None. |
| Only `USD` is accepted as `currencyCode` (others refuse to start). | The en-US narrow-symbol table is explicit rather than `Intl`-derived. | None. |
| Optimistic cart amounts use integer cents. | Upstream uses JS floats; the displayed strings are identical for all catalog values. | None. |
| Metadata tags are in `<head>`; on not-found pages the two `<title>`s come in a fixed order (the settled reference page reads "Acme Store"). | Next streams metadata into `<body>`; the order of its two not-found titles depends on streaming timing. | None. |
| The not-found UI and the error card are rendered directly. | Upstream first streams the layout and replaces it after hydration; the settled DOM (and the screenshots) is what is reproduced. | Earlier final paint. |
| Interactive elements carry `data-uno` attributes, payload buttons a `value`; React's `javascript:` form actions are absent. | Hooks for the browser program. | None visible. |
| Headless UI focus trapping and Sonner's hover-expand and swipe-to-dismiss are not implemented (the markup, transitions, scroll lock, Escape and backdrop close are). | Not observable in the reference flows. | None. |
| In long browsing sequences Chromium sometimes shows a different `srcset` candidate on the Uno pages (e.g. the 1080w image cached from the homepage's large tile instead of 640w in a search tile). | Identical `srcset`/`sizes`; Chromium reuses cached higher-resolution candidates while they are in its memory cache, and the lighter Uno pages evict them later than the reference's (~600 KB of JS and RSC per page). With a cold cache the tiles are pixel-identical. | Slightly different image requests in multi-page sessions. |
| The mobile dropdowns recompute their label on every navigation; upstream keeps a stale label when the new route has no active item. | Upstream state quirk. | None. |

### Assets and quirks kept on purpose

The upstream stylesheet (the reference build's generated Tailwind CSS),
Sonner's injected stylesheet, the Geist font (preloaded but unused, as
upstream), the favicon and the Open Graph card are vendored byte for byte.
Upstream quirks are reproduced, not fixed: not-found routes answer `200`, the
collection and CMS Open Graph routes answer `500`, a repeated `q` shows the
error card, a repeated `sort` orders by relevance but underlines the first
value, the welcome toast needs a viewport at least 650 px tall.

## Toolchain status

Built and tested with toolchain `linux-x86_64-eb9aa0c4`, which contains the
fixes this port requested for web emission (R1, R7), a miscompile (R3),
`list.sort` stability (R4) and `uno:html` render throughput (R6). Still open
when this was written: R2 (Unicode case mapping) and R5 (gzip); R8 (`//`
request targets) was rejected by design. Each is listed above with its
effect. See
`.context/toolchain-requests.md`.
