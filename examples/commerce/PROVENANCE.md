# Provenance

Source: https://github.com/vercel/commerce at
`3761e52e60df9c6a316e067dbfd7032e494d3634` (MIT, Copyright (c) 2025 Vercel,
Inc.; `LICENSE` here is upstream's `license.md` verbatim), as run on branch
`local-catalog` of `.context/nextjs-commerce`, where only `lib/shopify` is
replaced by the local catalog provider that reads `fixtures/`.

This is a port, not a vendored app: no React, Next.js or Shopify code runs.
Behaviour comes from upstream's source and the observed reference record
(`.context/reference/`); markup reproduces the settled DOM the reference
renders in Chromium.

## Upstream source to Uno

| Upstream | Uno |
| --- | --- |
| `app/layout.tsx`, `components/layout/navbar/*`, `components/layout/footer*.tsx`, `components/logo-square.tsx`, `components/icons/logo.tsx` | `views.uno` (`document`, `head`, `navbar`, `footer`, `searchForm`, `mobileMenu`) |
| `app/page.tsx`, `components/grid/*`, `components/carousel.tsx`, `components/label.tsx`, `components/price.tsx` | `views.uno` (`home`, tiles, `label`, `price`), `money.uno` |
| `app/search/*`, `components/layout/search/*`, `components/layout/product-grid-items.tsx`, `lib/constants.ts` | `views.uno` (`searchLayout`, items, dropdowns, `searchResults`, `collectionResults`, `searchLoading`), `sorting.uno` |
| `app/product/[handle]/page.tsx`, `components/product/*`, `components/prose.tsx` | `views.uno` (`productPage`, `gallery`, `productDescription`), `product.uno` (selection rules) |
| `app/[page]/*` | `views.uno` (`cmsPage`, `longDate`) |
| `app/error.tsx`, Next's default not-found | `views.uno` (`errorCard`, `notFound`) |
| `components/cart/*` | `cart.uno` (model, optimistic reducer), `cart_store.uno` (server actions), `client.uno` (context, modal, buttons), `views.uno` (`cartPanel`, `openCart`) |
| `components/welcome-toast.tsx` (Sonner) | `client.uno` (`welcome`), `views.uno` (`welcomeToast`), `browser_host.mjs` (measurement, exit) |
| Headless UI `Dialog`/`Transition` | `views.uno` (`dialog`), `browser_host.mjs` (transitions, scroll lock) |
| `app/robots.ts`, `app/sitemap.ts`, `app/api/revalidate/route.ts` | `server.uno` |
| `next/image` (loader, `srcset`, optimizer validation) | `views.uno` (images), `image_variants.uno`, `tools/image-variants.mjs` |
| `lib/shopify/local/{schema,catalog,cart}.ts`, `lib/shopify/index.ts` (local provider) | `catalog.uno`, `cart_store.uno` |

## Vendored files (`assets/`)

| File | Origin | Licence |
| --- | --- | --- |
| `upstream-tailwind.css` | The reference build's generated stylesheet, `.next/static/chunks/0cf228ef9694c623.css` (Tailwind CSS v4 output for upstream's sources and `app/globals.css`), byte for byte. | MIT (upstream; Tailwind CSS is MIT) |
| `sonner.css` | The stylesheet sonner 2.0.1 injects at runtime (`dist/index.mjs`, `__insertCSS`). | MIT, `licenses/sonner-LICENSE.md` |
| `Geist_Variable-s.p.70416cc0.woff2` | The reference build's copy of Geist from `geist` 1.3.1 (`.next/static/media`). | SIL OFL 1.1, `licenses/geist-OFL.txt` |
| `favicon.ico` | Upstream `app/favicon.ico`. | MIT (upstream) |
| `opengraph-image.png` | The reference app's `/opengraph-image` response (upstream `app/opengraph-image.tsx` via `next/og`, with `SITE_NAME="Acme Store"` and upstream's `fonts/Inter-Bold.ttf`); deterministic. The server refuses to start with another site name. | MIT (upstream); Inter is OFL |

The build also copies `LICENSE` and `assets/licenses/` into the deployed
asset directory. Image variants are generated at build time from the
fixture's original images by `tools/image-variants.mjs` with sharp 0.34.5 /
libvips 8.17.3 and Next.js 15.6.0-canary.60's encoder settings; one sample
was verified byte-identical to the reference's own `/_next/image` response.
Product data and images come from `fixtures/` (original demonstration
material, see its README).

The earlier, deliberately non-identical port that lived in this directory
(six seeded products, original SVG illustrations, a localStorage cart) was
replaced: its catalog, styles and assembly test are removed.
