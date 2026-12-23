# `pkg:web/url_pattern` — pure Uno URL Pattern (Phase 1)

Pure Uno subset of the [URL Pattern Standard](https://urlpattern.spec.whatwg.org/).

## Layout

| Module | Role |
|--------|------|
| `packages/web/url_pattern.uno` | **Package entry** (`pkg:web/url_pattern`) |
| `packages/web/url_pattern/parts.uno` | Part-list parse, generate, match |
| `packages/web/url_pattern/tokenize.uno` | Pattern tokenizer |

```uno
import "pkg:web/url_pattern" as pattern
import { CaseSensitive } from "pkg:web/url_pattern/parts"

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
