# `lib/url` — pure Ono WHATWG URL subset

Pure Ono implementation of a **coherent subset** of the [WHATWG URL Standard](https://url.spec.whatwg.org/), with no JavaScript and no Node imports inside these modules.

## Layout

| Module | Role |
|--------|------|
| `percent.ono` | Percent-encode / decode via `encodeUnit`; ASCII helpers with `Option` payloads |
| `host.ono` | `Host` ADT; host parse / serialize (domain, IPv4, IPv6, opaque, empty); `HostParseMode` |
| `url.ono` | `Url` record; basic URL parser state machine; serializer (`FragmentPolicy`); HTTP request-target helpers |
| `pattern/` | WHATWG [URL Pattern](https://urlpattern.spec.whatwg.org/) Phase 1 (pure Ono) |

Import from application code:

```ono
import "file:../../lib/url/url.ono"
```

Internal imports: `file:./percent.ono`, `file:./host.ono`.

## Public API (`url.ono`)

```ono
export type Url = Url(...)
export type Host = Domain(String) | Ipv4(Int) | Ipv6(String) | Opaque(String) | Empty
export type UrlError = ...

export type FragmentPolicy = IncludeFragment | ExcludeFragment

export function parse(input: String, base: Option<Url>): Result<Url, UrlError>
export function parseAbsolute(input: String): Result<Url, UrlError>
export function serialize(of: Url, fragment: FragmentPolicy): String
export function pathname(of: Url): String
export function search(of: Url): String
export function hostString(of: Url): String
export function parseRequestTarget(target: String): Result<RequestTarget, UrlError>
```

`parseRequestTarget` accepts:

- **origin-form** `/path[?query]` (normalized via a synthetic absolute parse). Rejects network-path-like targets `//…` and `/\…` with `UrlInvalidRequestTarget` (second character must not be `/` or `\`). Synthetic parse failures fail closed — no raw-string fallback.
- **absolute-form** full URL → path + query
- **asterisk-form** `*`

## In scope

- Special schemes: `ftp`, `file`, `http`, `https`, `ws`, `wss` (+ default ports)
- Basic URL parser states needed for common absolute / relative / special / file URLs
- Path segment `.` / `..` normalization for list paths
- Percent-encode sets: C0, fragment, query, special-query, path, userinfo (ASCII tables)
- Host: empty, domain (ASCII lowercase), IPv4 (decimal), IPv6 (hex pieces + `::`), opaque
- Serializer with default-port omission and optional fragment exclusion

## Design rule: no pure proposition returns

No function in `lib/url/**` returns `Bool` or a structural 2-nullary ADT
(exactly two nullary constructors — any names). Prefer:

- encode/parse results (`encodeUnit` → literal or `%HH`; `Result`/`Option` with payload)
- multi-arm kinds that drive different actions (`PathSegmentKind`, `EncodeSet`)
- domain 2-nullary types as **parameters only** (`FragmentPolicy`, `HostParseMode`)
- inlined scheme matches / `Option path-sep / special-scheme helpers` separators instead of 2-nullary returns

Internal parser **fields** may still use `Bool` state bits (`atSignSeen`, …).
Stdlib `string.isEmpty` etc. are outside this module’s control.

See DECISIONS **R-URL-2** / **R-NO-PROP**.

## URL Pattern (`pattern/`)

Phase 1 pure Ono subset of the [URL Pattern Standard](https://urlpattern.spec.whatwg.org/)
(spec snapshot under `.context/urlpattern/`).

| Module | Role |
|--------|------|
| `pattern/tokenize.ono` | Pattern tokenizer (strict / lenient) |
| `pattern/parts.ono` | Parse part lists, generate pattern strings, part-list matching |
| `pattern/pattern.ono` | `create` / `createFromInit` / `exec` / `matchUrl` / `matchUrlString` |

```ono
import "file:../../lib/url/pattern/pattern.ono"
import { CaseSensitive } from "file:../../lib/url/pattern/parts.ono"

match pattern.create(
  input: "https://example.com/:category/*",
  baseURL: None,
  options: CaseSensitive,
) {
  Err(e) => panic("bad pattern"),
  Ok(pat) => match pattern.exec(
    pattern: pat,
    input: "https://example.com/products/shoes",
    baseURL: None,
  ) {
    None => panic("no match"),
    Some(r) => /* r.pathname.groups … */,
  },
}
```

### In scope (Phase 1)

- Constructor string + component init
- Named groups (`:name`), full wildcards (`*`), optional / `+` / `*` modifiers, `{…}` groups
- Part-list matching (no ECMAScript RegExp engine)
- Component-wise match against parsed URLs
- Case-sensitive matching (ignore-case option plumbed for pathname/search/hash)

### Deferred (URL Pattern)

- Custom regexp groups `:name(…)`, `(…)` — rejected with `PatternUnsupportedRegexp`
- Full ES `v` / `vi` RegExp fidelity
- Complete `process a URLPatternInit` edge matrix / relative pathname join
- IDNA hostnames in patterns

## Deferred (URL library)

- Full IDNA / UTS46 / punycode (non-ASCII domains fail)
- Non-UTF-8 query encoding (Encoding Standard)
- Complete `file:` Windows drive-letter matrix
- `application/x-www-form-urlencoded` parse/serialize
- Origin computation
- `blob:` / `javascript:` beyond opaque-path behavior
- Public suffix list
- IPv4 hex/octal number forms; IPv6 embedded IPv4 tails
- Multi-byte UTF-8 percent-decode reassembly (ASCII `%HH` only)

## String model

Ono `string.slice` / `string.length` operate on Unicode scalars (runtime). This library is **ASCII-first** for encode tables and host domain rules; non-ASCII in domains is rejected; non-ASCII in path/query is left largely as-is when encoding.

## HTTP server

`examples/http_server/http.ono` uses `url.parseRequestTarget` instead of ad-hoc path/query splitting. Host header rules remain in HTTP code.

See DECISIONS **R-URL-1**.
