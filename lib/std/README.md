# Portable stdlib (`ono:*`)

`import "ono:list"` resolves to `lib/std/list.ono` (R-STD-ONO).

| Package | Role |
|---------|------|
| `list`, `option`, `result` | Mostly pure Ono (+ small list host kernel) |
| `string`, `int`, `float`, … | Thin wrappers over `*_shim.mjs` |
| `decode`, `json` | Host JSON / decoder kernels |
| `log`, `task` | Host console / Promise |

Ambient types (`List`, `Option`, `Some`, …) remain language prelude — not defined here.

Override the library root with `ONO_LIB` (same as `nodejs:*`).
