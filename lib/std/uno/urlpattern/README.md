# `uno:urlpattern` — pure Uno URL Pattern (Phase 1)

Pure Uno subset of the [URL Pattern Standard](https://urlpattern.spec.whatwg.org/).

## Layout

| Module | Role |
|--------|------|
| `lib/std/uno/urlpattern.uno` | **Package entry** (`uno:urlpattern`) |
| `lib/std/uno/urlpattern/parts.uno` | Part-list parse, generate, match |
| `lib/std/uno/urlpattern/tokenize.uno` | Pattern tokenizer |

```uno
import "uno:urlpattern" as pattern
import { CaseSensitive } from "file:…/lib/std/uno/urlpattern/parts.uno"

match pattern.create(
  input: "https://example.com/:category/*",
  baseURL: None,
  options: CaseSensitive,
) {
  Ok(pat) => /* … */,
  Err(e) => /* … */,
}
```

Depends on **`uno:url`** for URL types and percent-encode sets.
