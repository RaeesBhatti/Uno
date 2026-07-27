# `ono:url` — pure Ono WHATWG URL subset

Pure Ono implementation of a **coherent subset** of the [WHATWG URL Standard](https://url.spec.whatwg.org/), with no JavaScript and no Node imports inside these modules.

## Layout

| Module | Role |
|--------|------|
| `lib/std/ono/url.ono` | **Package entry** (`ono:url`) |
| `lib/std/ono/url/percent.ono` | Percent-encode / decode helpers |
| `lib/std/ono/url/host.ono` | `Host` ADT; host parse / serialize |

```ono
import "ono:url"
import { type Url, IncludeFragment } from "ono:url"

match url.parseAbsolute(input: "https://example.com/a") {
  Ok(u) => /* … */,
  Err(e) => /* … */,
}
```

Entry imports helpers via `file:./url/percent.ono` and `file:./url/host.ono`.

## Related

- **`ono:urlpattern`** — `lib/std/ono/urlpattern.ono` + `lib/std/ono/urlpattern/*`
- Design rules: DECISIONS **R-URL-1**, **R-URL-2**, **R-NO-PROP**
