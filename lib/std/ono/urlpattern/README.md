# `ono:urlpattern` — pure Ono URL Pattern (Phase 1)

Pure Ono subset of the [URL Pattern Standard](https://urlpattern.spec.whatwg.org/).

## Layout

| Module | Role |
|--------|------|
| `lib/std/ono/urlpattern.ono` | **Package entry** (`ono:urlpattern`) |
| `lib/std/ono/urlpattern/parts.ono` | Part-list parse, generate, match |
| `lib/std/ono/urlpattern/tokenize.ono` | Pattern tokenizer |

```ono
import "ono:urlpattern" as pattern
import { CaseSensitive } from "file:…/lib/std/ono/urlpattern/parts.ono"

match pattern.create(
  input: "https://example.com/:category/*",
  baseURL: None,
  options: CaseSensitive,
) {
  Ok(pat) => /* … */,
  Err(e) => /* … */,
}
```

Depends on **`ono:url`** for URL types and percent-encode sets.
