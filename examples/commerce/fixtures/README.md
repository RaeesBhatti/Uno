# Acme local catalog fixture

The single source of truth for the storefront data shared by two
implementations that must look and behave identically:

- the **reference**: Vercel Next.js Commerce at upstream commit
  `3761e52e60df9c6a316e067dbfd7032e494d3634`, branch `local-catalog` of the
  clone in `.context/nextjs-commerce`, where `lib/shopify` is replaced by a
  local provider that reads this directory;
- the **Uno port** in `examples/commerce`.

Nothing here talks to Shopify. All product names, copy and images are original
demonstration material (see `tools/README.md` for how the images are made).

| Path | Content |
| --- | --- |
| `catalog.json` | Products, collections, menus and CMS pages. |
| `catalog.schema.json` | JSON Schema (draft 2020-12) for `catalog.json`. **Generated**; do not edit. |
| `images/*.png` | Product images referenced by `catalog.json`. |
| `tools/` | Deterministic generator for `images/`. |

Contents: 20 products (19 listed, 1 hidden), 80 variants, 38 images, 13
collections (11 listed, 2 `hidden-*` homepage collections), 2 menus, 6 CMS
pages. Edge cases exercised on purpose:

| Case | Where |
| --- | --- |
| Hidden product (tag `nextjs-frontend-hidden`), also placed in `shirts` and the carousel to prove filtering | `acme-sample-tee` |
| Single option with a single value (selector hidden, implicit variant) | `acme-sample-tee` |
| No options (`Default Title`) | `acme-mug`, `acme-keyboard`, `acme-sticker`, `acme-rainbow-sticker`, `acme-pet-bowl`, `acme-geo-tote` |
| Entirely sold out (`Out Of Stock`) | `acme-geo-tote` |
| Some combinations unavailable (struck-through values) | `acme-circles-t-shirt` (Blue/XS, White/XXL), `acme-hoodie` (White/S), `acme-slip-on-shoes`, `acme-cowboy-hat` (L/XL), `acme-bomber-jacket` (Black/S) |
| Price range within a product (tiles show the max, price sort uses the min) | `acme-hoodie` ($50.00 to $55.00, XXL) |
| Option value containing `/` (URL-encoded as `%2F`) | `acme-cowboy-hat` (`S/M`, `L/XL`) |
| Portrait images (1600x2000, letterboxed) | `acme-bomber-jacket` |
| Three and more gallery images | `acme-circles-t-shirt`, `acme-hoodie`, `acme-slip-on-shoes` |

The behaviour record that this README's semantics were checked against
(screenshots, HTML, network logs, behaviour spec) is in `.context/reference/`.

## Format

`catalog.json` is UTF-8 JSON validated by `catalog.schema.json`. Every object is
closed (unknown keys are errors). Field-level documentation is in the schema's
`description`s. Top level:

```jsonc
{
  "$schema": "./catalog.schema.json",
  "formatVersion": 1,          // bump on any incompatible change
  "currencyCode": "USD",       // ISO 4217; the only currency in the catalog
  "products": [ /* array order = relevance order */ ],
  "collections": [ ],
  "menus": [ ],
  "pages": [ ]
}
```

Stored data is minimal: anything that can be computed is computed (below), so
two stored values can never disagree. Prices are integer minor units
(`priceCents`), timestamps are `YYYY-MM-DDTHH:MM:SSZ`, ids are opaque
`gid://acme/<Kind>/<slug>` strings.

### Rules beyond JSON Schema

Both implementations must reject the fixture at startup, before serving any
request, when any of these fail (the Next.js provider implements them in
`lib/shopify/local/schema.ts` and `catalog.ts`):

1. Uniqueness: product handles, product ids, variant ids (catalog-wide),
   option ids (catalog-wide), image files (catalog-wide), `bestSellingRank`,
   collection handles, collection titles, menu handles, page handles, page ids.
   Within a product: option values per option, option names compared
   case-insensitively (they become lowercase URL parameters), tags, related
   handles. Within a collection: member handles.
2. Variants: `optionValues` has exactly one entry per option, each a declared
   value of that option, in option order; no two variants share a
   combination; every declared option value is used by at least one variant.
3. `Default Title`: a product without options has exactly one option
   `{ "name": "Title", "values": ["Default Title"] }`; the value
   `Default Title` is valid nowhere else. (Upstream's `DEFAULT_OPTION`.)
4. An option must not be named `image` in any letter case (the product page
   uses `?image=` for the gallery).
5. References: `relatedProducts` and collection `products` name existing
   products; a product does not relate to itself.
6. Required entities: collections `hidden-homepage-featured-items` (at least 3
   members without the hidden tag) and `hidden-homepage-carousel` (at least 1
   such member); menus `next-js-frontend-header-menu` and
   `next-js-frontend-footer-menu`; page `checkout`.
7. Menu item paths resolve: `/`, `/search`, `/search/<collection handle>`,
   `/product/<product handle>` or `/<page handle>`.
8. Page handles are not `api`, `catalog`, `opengraph-image`, `product` or
   `search`.
9. Page `body` markup: only `<p> <h2> <h3> <ul> <ol> <li> <strong> <em>`
   (with their closing tags), `<br>` and `<a href="...">` without other
   attributes; no stray `<` or `>` in text.
10. `createdAt <= updatedAt` for products and pages; timestamps are real
    calendar instants; `currencyCode` is a currency known to `Intl`.
11. Images: each file exists in `images/`, is a PNG, and its IHDR width and
    height equal the stored `width`/`height`.
12. `catalog.schema.json` is byte-identical to what the schema module
    generates (a stale schema is a startup error in the reference app).

## Derived read model

This is what the storefront renders. It mirrors upstream's normalized types
in `lib/shopify/types.ts`; key order follows upstream's reshaped Shopify data.

| Read field | Derivation |
| --- | --- |
| `Image.url` | `/catalog/images/<file>` (site-relative). Both apps serve the file bytes unchanged at that path. |
| `Product.featuredImage` | `images[0]` |
| `Product.availableForSale` | any variant `availableForSale` |
| `Product.priceRange.minVariantPrice` / `maxVariantPrice` | min / max of variant prices (all variants, available or not) |
| `Product.descriptionHtml` | `<p>` + `description` HTML-escaped (`& < > " '` to `&amp; &lt; &gt; &quot; &#39;`) + `</p>` |
| `ProductVariant.title` | `optionValues` joined with `" / "` (so `Default Title` for option-less products) |
| `ProductVariant.selectedOptions` | `[{ name: options[i].name, value: optionValues[i] }]` |
| `Money.amount` | `priceCents` as a decimal string with exactly two fraction digits: `2000` to `"20.00"` |
| `Collection.path` | `/search/<handle>` |
| `Menu` | `{ title, path }` as stored |
| hidden product | `tags` contains `nextjs-frontend-hidden` |

Displayed prices use `Intl.NumberFormat(undefined, { style: "currency",
currency, currencyDisplay: "narrowSymbol" })` followed by the currency code,
for example `$20.00 USD`.

## Query semantics

These replace Shopify's server-side behaviour and are exact; ties are part of
the definition.

- **Listing visibility.** Products tagged `nextjs-frontend-hidden` are
  removed from search, collection listings, the homepage grid and carousel,
  recommendations and the sitemap. They stay reachable at
  `/product/<handle>`, where the page carries `robots: noindex, nofollow`.
- **Collection list** (search sidebar): a synthetic first entry
  `{ title: "All", path: "/search" }`, then every collection whose handle does
  not start with `hidden`, ordered by `title` comparing UTF-16 code units.
  Hidden collections are still served at `/search/<handle>`.
- **Search** (`/search?q=`): the query is lowercased (Unicode default case
  mapping, locale-independent) and split on runs of whitespace; empty terms
  are dropped. A product matches when every term is a substring of
  `title + "\n" + description + "\n" + tags.join("\n")`, lowercased. No terms
  means every visible product. A repeated `q` parameter (`?q=a&q=b`) is a
  request error (see the behaviour spec).
- **Base order**: catalog array order for search; the collection's
  `products` order for collections.
- **Sorting** (stable, so ties keep the base order; `reverse` then reverses
  the entire list, ties included):

  | `sort` slug | key | reverse |
  | --- | --- | --- |
  | none (Relevance) | base order | no |
  | `trending-desc` | `bestSellingRank` ascending | no |
  | `latest-desc` | `createdAt` ascending | yes (newest first) |
  | `price-asc` | `minVariantPrice` ascending | no |
  | `price-desc` | `minVariantPrice` ascending | yes |

  Any other `sort` value means Relevance. Note that tiles display
  `maxVariantPrice` while price sorting uses `minVariantPrice` (Shopify's
  behaviour, kept).
- **Homepage**: the three-item grid shows the first three visible members of
  `hidden-homepage-featured-items` in collection order (first is the large
  tile); the carousel shows the visible members of `hidden-homepage-carousel`
  in collection order, repeated three times.
- **Recommendations** ("Related Products"): the product's `relatedProducts`
  in order, minus hidden products.
- **Menus**: header `next-js-frontend-header-menu`, footer
  `next-js-frontend-footer-menu`, items as stored.
- **Pages**: `/<handle>`; unknown handles render the not-found UI.

## Cart semantics

Reproduces upstream's Shopify cart with an in-process store. Both apps must
match this exactly.

- **Identity.** A cart is `{ id, lines }`. `id` is a random UUID v4
  (lowercase, hyphenated); line ids are random UUID v4 as well. The browser
  holds the cart id in the `cartId` cookie, set by the server when a cart is
  created: a session cookie (no `Expires`/`Max-Age`) with `Path=/` and
  `SameSite=Lax`, neither `HttpOnly` nor `Secure` (Next.js `cookies().set`
  defaults, which upstream relies on).
- **Lifetime.** Carts live in server memory for the life of the process: no
  expiry, no persistence, no eviction. A `cartId` that is not a UUID v4 or
  that this process never issued (for example after a restart) reads as "no
  cart" and the server logs a warning; the storefront then creates a new cart
  and overwrites the cookie, exactly like an expired Shopify cart.
- **Creation.** The storefront creates a cart whenever a page is rendered
  without one: after hydration the cart modal component calls the
  `createCartAndSetCookie` server action. So every cookieless browser visit
  creates one empty cart. Plain HTTP fetches without JavaScript create none.
- **Reading** a cart yields:
  - `lines` in insertion order (the cart modal then sorts them by product
    title with `localeCompare`; equal titles keep insertion order);
  - line `cost.totalAmount = price x quantity`;
  - `cost.subtotalAmount = cost.totalAmount = sum of line totals`;
    `cost.totalTaxAmount = 0.00`; no shipping (the modal says "Calculated at
    checkout");
  - `totalQuantity = sum of line quantities`;
  - `checkoutUrl = "/checkout"`;
  - line `merchandise = { id, title, selectedOptions, product: { id, handle,
    title, featuredImage } }` from the current catalog.
- **Add** `lines[{ merchandiseId, quantity }]`: requires an existing cart
  (cookie present and known), every variant known and `availableForSale`,
  every quantity an integer >= 1. A line for the same variant is merged
  (quantity added); otherwise a new line is appended. All lines are validated
  before any change; a rejected request changes nothing.
- **Update** `lines[{ id, merchandiseId, quantity }]`: every line id must
  exist in the cart, `merchandiseId` must equal the line's current variant
  (changing variants is not supported), quantity an integer >= 0; `0` removes
  the line.
- **Remove** `lineIds[]`: every id must exist in the cart; the lines are
  removed.
- **Errors.** Violations raise an error that the server logs with context.
  The upstream server actions turn them into the screen-reader status texts
  `Error adding item to cart`, `Error updating item quantity`,
  `Error removing item from cart`, `Item not found in cart` or
  `Error fetching cart`, and the optimistic UI reverts to the server cart.
- **No inventory.** Availability is a read-only catalog flag; carts never
  reserve stock and quantities are unbounded.

## Checkout

`checkoutUrl` is the site-relative URL `/checkout`, served by the ordinary CMS
page route from the required `checkout` page in this fixture. "Proceed to
Checkout" runs the `redirectToCheckout` server action, which redirects there;
because the URL is same-origin, Next.js performs a client-side navigation
(upstream's Shopify URL was cross-origin, a full page load). The cart is left
untouched: no order, payment or cart completion exists locally.

## Revalidation

Upstream's `POST /api/revalidate` is Shopify's webhook target. The catalog is
immutable for the life of a server process (and is prerendered into the
Next.js build), so the local provider answers every request to it with HTTP
`501` and a JSON `{ "error": "..." }` body and logs a warning. Changing the
fixture requires rebuilding and restarting the apps.

## How each app loads it

**Next.js reference** (`.context/nextjs-commerce`, branch `local-catalog`):

- `COMMERCE_CATALOG_DIR` (absolute path to this directory) is required at
  build and at start, along with `SITE_NAME`, `COMPANY_NAME` and
  `NEXT_TELEMETRY_DISABLED=1`; `scripts/local-catalog.sh` sets them.
- `instrumentation.ts` (through `lib/shopify/local/startup.ts`) validates
  the environment and loads the catalog when
  the server starts; on any violation it logs every problem and calls
  `process.exit(1)` (Next.js itself would only log the exception and keep
  answering HTTP 500). `next start` prints "Ready" just before the hook runs,
  so the listener exists for well under a second before the exit.
  `next build` loads the catalog too, because pages are prerendered from it.
- The parsed catalog is deep-frozen and shared by every server bundle through
  a `globalThis` slot; the cart store uses a second slot.
- `public/catalog/images` is a symlink to `images/` made by the script, so
  `next/image` optimizes local files (`images.localPatterns` allows only
  `/catalog/images/**`).

**Uno port** (`examples/commerce`): must load `catalog.json` at startup,
enforce `catalog.schema.json` and every rule above, refuse to start on
violation, serve `images/<file>` at `/catalog/images/<file>`, and implement
the derivations and the query, cart, checkout and revalidation semantics
above.

## Running the reference

```sh
cd /home/raeesbhatti/Projects/Uno/.context/nextjs-commerce
export COMMERCE_CATALOG_DIR=/home/raeesbhatti/Projects/Uno/examples/commerce/fixtures
scripts/local-catalog.sh install
/home/raeesbhatti/Projects/Uno/tools/safe-build -- scripts/local-catalog.sh build
scripts/local-catalog.sh start        # http://127.0.0.1:3000
```

Verification (after a build; the reject test starts its own servers on the
given port and never writes to this directory):

```sh
/home/raeesbhatti/Projects/Uno/tools/safe-build -- node scripts/local-catalog-reject-test.mjs \
  --fixture-dir "$COMMERCE_CATALOG_DIR" --port 3999
node /home/raeesbhatti/Projects/Uno/.context/reference/capture/verify-routes.mjs \
  --base http://127.0.0.1:3000
```

## Changing the fixture

1. Edit `catalog.json`.
2. If the schema module changed, regenerate the schema:
   `node --disable-warning=MODULE_TYPELESS_PACKAGE_JSON lib/shopify/local/generate-json-schema.mjs --fixture-dir "$COMMERCE_CATALOG_DIR"`
   (from the Next.js clone).
3. Rebuild and restart both apps. Startup validation reports every violation
   with its JSON path.
