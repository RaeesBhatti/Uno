# `uno:url` — pure Uno WHATWG URL subset

Pure Uno implementation of a **coherent subset** of the [WHATWG URL Standard](https://url.spec.whatwg.org/), with no JavaScript and no Node imports inside these modules.

## Layout

| Module | Role |
|--------|------|
| `lib/std/uno/url.uno` | **Package entry** (`uno:url`) |
| `lib/std/uno/url/percent.uno` | Percent-encode / decode helpers |
| `lib/std/uno/internal/url_host.uno` | `Host` ADT; host parse / serialize |

```uno
import "uno:url"
import { type Url, IncludeFragment } from "uno:url"

match url.parseAbsolute(input: "https://example.com/a") {
  Ok(u) => /* … */,
  Err(e) => /* … */,
}
```

The entry imports `uno:url/percent` and the private `uno:internal/url_host`.

## Related

- **`pkg:web/url_pattern`** — `packages/web/url_pattern.uno` and `packages/web/url_pattern/`
- Design rules: DECISIONS **R-URL-1**, **R-URL-2**, **R-NO-PROP**
