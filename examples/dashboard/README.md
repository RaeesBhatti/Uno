# Acme dashboard in Uno

This is a substantive port of Vercel's MIT [Next.js Learn dashboard final example](https://github.com/vercel/next-learn/tree/bb2558441a6673ab76c89914c25018bffa27a2ba/dashboard/final-example), pinned to `bb2558441a6673ab76c89914c25018bffa27a2ba`. [LICENSE.upstream.md](LICENSE.upstream.md) preserves Vercel's copyright and license. Customer images and the explicit example-data seed come from that revision.

The application includes the landing/login pages, protected dashboard, four summary cards, twelve monthly revenue bars, five latest invoices, customer search and invoice search, six invoices per page, and create/edit/delete invoice forms. Database writes survive a process restart. Missing invoices or customers produce 404 instead of a success response. Failed field validation displays an actionable notice and preserves entered form values.

The deployed application is a native Uno HTTP process and compiled Uno browser modules. Node is used only for the optional credential-generation utility and integration runner. There is no Node server, JavaScript business logic, in-memory replacement database, upstream bcrypt compatibility claim, or automatic seed at startup.

## Explicit local deployment

The canonical PostgreSQL client currently has no TLS support. This example therefore **requires an explicitly chosen local plaintext PostgreSQL deployment on a loopback address**. It rejects any other database transport or remote host. The upstream managed `POSTGRES_URL` with `ssl: 'require'` is deliberately not accepted or weakened. Both the HTTP listener and database are local; a managed production deployment needs a canonical TLS transport and deliberate secure-cookie/HTTPS configuration before it can replace this local deployment.

Create a database/user using your PostgreSQL deployment tools, then install the schema and optional upstream sample data once:

```sh
psql -h 127.0.0.1 -p 5432 -U dashboard -d dashboard -v ON_ERROR_STOP=1 -f examples/dashboard/schema.sql
psql -h 127.0.0.1 -p 5432 -U dashboard -d dashboard -v ON_ERROR_STOP=1 -f examples/dashboard/seed.sql
```

`schema.sql` defines invoice status/amount/customer constraints and the durable sessions table. All money is integer USD cents; invoice form dollar amounts are parsed exactly without floating point conversion. The sample monthly revenues are converted from upstream dollar units to integer cents. This migration intentionally fails if tables already exist; it does not guess which migration was previously installed.

Generate a **new** credential using `DASHBOARD_NEW_PASSWORD` supplied securely in your environment:

```sh
node examples/dashboard/credential.mjs
```

The output contains salt, derived hash and iteration count, never the password. The credential format is PBKDF2-HMAC-SHA-256 with a random 32-byte salt, 210,000 iterations and a 32-byte hash, each byte value encoded in standard base64. Paste the three values into the required settings below. The server validates lengths and iteration bounds and verifies passwords with canonical crypto plus constant-time comparison. This format replaces the upstream example user's bcrypt hash; old hashes cannot be imported as though they were compatible.

All startup variables are required. Example values describe an explicit local configuration and are not implicit defaults:

| Variable | Explicit example |
| --- | --- |
| `DASHBOARD_DATABASE_TRANSPORT` | `local-plaintext` |
| `DASHBOARD_PG_HOST` | `127.0.0.1` |
| `DASHBOARD_PG_PORT` | `5432` |
| `DASHBOARD_PG_USER` | your database user |
| `DASHBOARD_PG_PASSWORD` | your database password |
| `DASHBOARD_PG_DATABASE` | your migrated database |
| `DASHBOARD_PG_TIMEOUT_MS` | `5000` |
| `DASHBOARD_PORT` | `8767` |
| `DASHBOARD_ORIGIN` | `http://127.0.0.1:8767` |
| `DASHBOARD_ASSET_ROOT` | absolute path to the build output's `public` directory |
| `DASHBOARD_ADMIN_EMAIL` | your chosen login email |
| `DASHBOARD_PASSWORD_SALT_BASE64` | generated salt |
| `DASHBOARD_PASSWORD_HASH_BASE64` | generated hash |
| `DASHBOARD_PASSWORD_ITERATIONS` | `210000` |
| `DASHBOARD_SESSION_SECONDS` | `3600` |
| `DASHBOARD_CONNECTION_CAPACITY` | `32` |
| `DASHBOARD_BACKLOG` | `16` |
| `DASHBOARD_WAIT_MS` | `1000` |
| `DASHBOARD_MAX_RESPONSE_BYTES` | `8388608` |

Install the optional development package's pinned dependency explicitly, then build with a runnable compiler from this tree and the explicit host target triple and output directory:

```sh
npm ci --prefix packages/dev
node examples/dashboard/build.mjs /path/to/uno x86_64-unknown-linux-gnu target/dashboard
```

`build.mjs` compiles the native executable into `target/dashboard/native` and the checked web modules plus `uno-web.json` into `target/dashboard/compiler-web`. The optional `packages/dev/web.mjs` assembler uses that compiler manifest and an explicit `es2022` target to produce the closed ESM bundle `target/dashboard/public/dist/client.mjs`. Only that bundle, the stylesheet and customer images enter the public deployment. Source modules, runtime files, raw extern shims and the compiler manifest remain separate intermediate products; they must remain available during assembly and can be removed afterward.

Set `DASHBOARD_ASSET_ROOT` to the absolute `target/dashboard/public` path shown by the build, then start the executable with every required setting configured:

```sh
target/dashboard/native/server
```

The native HTML boot URL is `/dist/client.mjs`, matching the assembled deployment entry.

Visit the configured `DASHBOARD_ORIGIN`. Startup queries the actual migrated database and fails loudly on an unavailable database or incompatible projection. The native server runs requests serially through `packages/web/server.uno`; its PostgreSQL calls currently block. The data queries bound browser payloads: five latest invoices, six rows per invoice page, twelve revenue months, and up to 100 matching customers.

## Construction and caller trace

`contracts.uno` owns the invoice, login, error, projection and page schemas. A transport carrier is transformed into a closed `Page` union, rejecting conflicting payload branches. `server.uno` decodes boundary input through those codecs and passes validated `InvoiceDraft` to `database.uno`. Parameterized SQL passes all search terms, identifiers, credentials/session fields and invoice values through PostgreSQL's extended-query protocol. `INSERT ... SELECT`, `UPDATE ... FROM`, and `DELETE ... RETURNING` report unknown identifiers atomically. The query owner always closes its linear connection and propagates close errors.

The database's JSON projections return through the same typed codecs before `pages.uno` renders them with canonical `uno:html`. `Boot` contains selective validated domain state, never pre-rendered HTML strings or database internals. The browser restores the state using `app.restoreState`, then explicitly mounts `pages.view` through the optional canonical HTML browser adapter, `packages/web/browser/ui.uno` and `packages/web/browser/reactive.uno`. This is a fresh browser binding mount over actual server-rendered content; it does not claim to hydrate Raw HTML boundaries. The HTML tree and escaping rules remain owned by `uno:html`. The canonical codec wire text passes through `pkg:web/script_state.encode` before insertion into the state script; `app.restoreState` decodes that same frame before its codec. The shared protocol excludes raw `<` and preserves percent signs, NUL and CR without application-specific escaping.

Browser `Submit` events call the narrow `packages/web/browser/forms.uno` host adapter to read all successful controls through real `FormData`. Field parsing, money conversion, validation and JSON construction remain Uno code. `web:net/http_client` sends the typed API payload. The browser decodes every success/error result before navigation or a reactive field-error notice. Search, pagination and successful mutations request fresh server pages instead of downloading complete data for client filtering.

Login derives and compares the configured credential, generates a cryptographically random opaque token, and persists only its SHA-256 hash plus a distinct CSRF token and expiry. Protected routes query that durable session every request. Cookies are HttpOnly and SameSite=Lax; they deliberately are not Secure on this explicitly local HTTP deployment. Every mutation requires the exact configured Origin and session CSRF token; login requires Origin. Logout atomically revokes the database row and expires the cookie. GET logout is rejected. Sessions survive server restarts and expire against PostgreSQL's clock.

## Real integration verification

```sh
node examples/dashboard/integration.mjs /path/to/uno x86_64-unknown-linux-gnu
```

The runner requires `initdb`, `pg_ctl`, `createdb` and `psql` in PATH and `npm ci --prefix packages/dev` completed. Chromium is not required for this runner; browser UI verification is a separate check. It creates a temporary SCRAM-authenticated local PostgreSQL database, installs the real migration/seed, compiles both targets into separate intermediate directories, assembles and imports the closed browser bundle, starts the real Uno executable and exercises actual HTTP traffic. It checks startup config rejection, protected routes, login errors and success, SSR state framing/roundtrip and bundled browser serving, valid asset GET/HEAD and real leaf/intermediate symlink rejection, malformed HTTP, CSRF/Origin rejection, unknown/duplicate/malformed fields, invalid money/status/page, search, six-row pagination, SQL injection strings, create/edit/delete, missing records, persistence and session validity across a server restart, and logout revocation. It fails if any compilation or boundary fails. PostgreSQL is stopped afterward; successful runs remove their scratch directory, and failed runs retain artifacts and print their path for inspection. The script-state checks call the actual compiled canonical encoder/decoder; the SSR check also preserves a real PostgreSQL customer name containing script-tokenizer text, percent signs and CR. A successful SQL migration, JavaScript syntax check or parser smoke alone is not an end-to-end pass.

The full runner has passed with the canonical Linux compiler at normal 64 MiB stack and 384 MiB heap bounds, including real authentication, CRUD and restart persistence. Native compilation needs the host's dependency headers configured as described by the standard library; optional HTTP transport headers may require an explicit toolchain include path. The runner imports the assembled browser graph and serves its entry over HTTP; interactive browser UI verification is separate. The current port does not add tenant management, customer writes, upstream bcrypt migration, or deployment to a managed TLS database.
