# Native application serving

Import `pkg:web/server` from an application's source. This optional package composes the canonical
`posix:net/http`, `posix:net` and `uno:http` owners. It adds no reactor, parser,
router, session store, development server or compiler intrinsic.

Construct network values with `net.bindAddress`, `net.capacity`, `net.backlog` and
`net.waitTimeout`. Pass all four to `web.config`, along with `idle` and a positive
`maximumResponseBytes`. Capacity includes the listener. Choose `WaitForRequests`
for persistent serving or `StopWhenIdle` to close on a reactor wait timeout. A
wait timeout measures a period without a readiness event; it is not a request
deadline. The canonical codec retains its 8192-byte header and 1 MiB accumulated
body bounds. Chunked and larger request bodies receive 413 and close.

`web.open(config: config)` returns `Result<=Opened, Error>`. Destructure
`Opened(=running, port)` to announce the actual bound port, then transfer `running`
to `web.serve` or `web.close`. There is exactly one linear native `Server`; neither
application state nor handlers contain it.

```uno
async function handle(input: RequestContext<Model>): AsyncResult<Transition<Model>, Error> {
  // Use input.state and the canonical uno:http Request in input.request.
  // Await external operations here; return an explicit application error.
  // Construct headers/responses through uno:http's validated constructors.
  return Ok(Transition(state: nextModel, response: response))
}

function timestamp(unit: void): Result<String, Error> {
  unit
  // Produce the current HTTP date with the application's chosen clock.
  return Ok(httpDate)
}

let result = await web.serve(
  running: running, state: initialModel, handle: handle, date: timestamp,
)
```

The required date callback takes `void`, rather than a scalar sentinel, and must
return a header-safe HTTP date. A handler receives one immutable state snapshot
and returns a complete `Transition(state, response)`. The package advances state
only after the native owner accepts the response. Handlers run serially. Native
`await` currently lowers synchronously, so awaiting a blocking PostgreSQL operation
does not provide concurrent request handling. The package introduces no executor
or database pool. A HEAD handler should produce its GET representation and decide
explicitly whether its state changes; canonical `respondHead` preserves its
Content-Length and sends no body.

The response bound includes headers and the full GET representation, including
for HEAD. Canonical formatting measures the representation with the longest
connection header before the native owner queues it. This bounds the queued
representation, not the handler's transient allocations; application producers
must also bound data before constructing large bodies. Malformed requests are
logged and receive 400. Handler, clock, formatting, resource-bound and transport
errors are logged with available connection/request context, close all server
registrations, and return `Error(operation, context, message)`. No error becomes
an implicit successful response. The API cannot roll back external effects already
performed by a handler or guarantee delivery after enqueue.

Run the real native transport fixture using a runnable compiler from this source
tree and an explicit host target triple. The runner preserves the compiler's
distribution and resource environment (`UNO_LIB`, `UNO_STACK_SIZE` and
`UNO_MAX_HEAP_BYTES`), so these can be selected explicitly by the caller:

```sh
node tests/web-package-server.mjs /path/to/compiler x86_64-unknown-linux-gnu
```

The runner compiles real production code and tests GET, HEAD, response headers,
immutable state progression, malformed requests, body rejection, invalid resource
configuration, application failure and a HEAD representation exceeding its bound.
It fails loudly if the compiler cannot execute or compile the fixture. On failure,
it retains build artifacts and compiler/server logs in the printed scratch path.

## Optional browser framework

The resumable UI framework lives in `packages/web/browser/`, outside the
compiler's standard library:

```uno
import "pkg:web/browser/ui" as ui
import { Prop } from "pkg:web/browser/ui"
import "pkg:web/browser/reactive" as reactive
import "pkg:web/browser/app" as app
```

`uno:html` owns the portable HTML tree, name validation, escaping, and rendering.
`ui.renderHtml` adapts a VNode's captured SSR snapshot to that tree, including
bound text, attributes, boolean properties, subtrees, and repeated children. Both
`html.render` and `ui.renderHtml` return `Result<String, HtmlError>`.
`html.uno` in this package adapts a portable tree into a browser Raw boundary;
applications can share one portable view across native SSR and the browser.
The browser package adds stores, projected signals, DOM lifecycles, and resume
coordination. Host capabilities such as `web:net/http_client`, `web:crypto`,
`web:net/ws`, and `web:clock` remain standard-library modules.

`pkg:web/script_state` frames encoded state for an HTML script element; servers
and browsers share it. `pkg:web/url_pattern` matches URLs against
[URL patterns](url_pattern/README.md).

The Uno constructors validate names before DOM mounting. An unsafe name yields a
node that renders as an `Err` and refuses to mount. The private VNode
element name and binding fields prevent ordinary Uno callers from bypassing
that boundary. JavaScript externs are the trusted host boundary: they consume
those validated values and implement DOM effects; they do not own another HTML
name grammar or renderer. Raw HTML remains an explicit trusted markup boundary.

Build the checked module graph with `uno build --target web`, then assemble its
manifest with the optional [web asset tool](../dev/README.md). Package shims
resolve their transitive JavaScript imports from their original source paths;
the assembler resolves the explicit `#uno-runtime` import API from the root
package metadata to the selected emitted runtime identity. The framework never
chooses a runtime by guessing another library directory.
The intermediate compiler directory is not the deployable package bundle.

```sh
node tests/browser-html.mjs /path/to/compiler /path/to/matching/library
```

The runner clones the supplied stamped library, overlays current standard source,
and compiles the real optional package before checking canonical rendering and
malformed-name rejection. It does not replace the installed compiler or library.
