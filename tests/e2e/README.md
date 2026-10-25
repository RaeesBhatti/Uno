# M7 end-to-end inventory

The current executable gate is `tests/legacy-corpus.mjs`, with reviewed cases in
`tests/fixtures/legacy-corpus.json`, registered by `tools/gates.uno`:

```sh
node tests/legacy-corpus.mjs /path/to/uno /path/to/matching/library
```

It checks exact diagnostic rejection and CLI statuses, preserves dirty files,
rejects build artifacts for invalid inputs, checks formatting idempotence, and
executes complete emitted programs. Root Rust harnesses are historical sources;
there is no root Cargo package. The manifest records current diagnostic and
syntax-versus-semantic classifications. The tables below preserve the original
M7 inventory; filenames may contain earlier diagnostic codes.

## Positive (`tests/e2e/positive/`)

| File | Features | check | fmt | web |
|------|----------|-------|-----|-------|------|
| `adt_match.uno` | ADT + exhaustive match | ✓ | ✓ | ✓ |
| `async_task.uno` | async/await + Task | ✓ | ✓ | ✓ |
| `pipes_labels.uno` | pipes + labeled calls | ✓ | ✓ | ✓ |
| `extern_bind.uno` | extern typecheck + emit bind | ✓ | ✓ | shim copied |

Also covered by the matrix (not duplicated here):

- Closed `tests/fixtures/*.uno` (`spec17`, `spec_12_1`, `spec_12_2`,
  `spec_2_4_leading_pipe_type`)
- All `tests/build_programs/*.uno` (list ops, `?`, tail recursion, multi-file,
  abstract types, JSON, match)
- Incomplete snippet fixtures stay parse/fmt-only (negative typecheck expected)

## Negative (`tests/e2e/negative/`)

| File | Code family |
|------|-------------|
| `e0300_unbound.uno` | E0300 |
| `e0311_field_non_record.uno` | E0311 |
| `e0401_type_mismatch.uno` | E0401 |
| `e0402_cannot_unify.uno` | E0402 |
| `e0413_div_by_zero.uno` | E0413 |
| `e0805_dead_condition.uno` | E0805 |
| `e0806_impossible_match_arm.uno` | E0806 |
| `cycle/a.uno` (+ `b.uno`) | E0501 |
| `e0502_module_not_found.uno` | E0502 |
| `e0601_unknown_field.uno` | E0601 |
| `e0631_single_ctor_payload.uno` | E0631 |
| `e0632_record_rest.uno` | E0632 |
| `e0633_type_equation.uno` | E0633 |
| `e0634_private_field.uno` | E0634 |
| `e0711_wrong_label.uno` | E0711 |
| `e0712_missing_label.uno` | E0712 |
| `e0713_extra_label.uno` | E0713 |
| `e0714_duplicate_label.uno` | E0714 |
| `e0801_non_exhaustive.uno` | E0801 |
| `e0802_redundant_arm.uno` | E0802 |
| `e0810_incomparable.uno` | E0810 |
| `e0811_dict_key.uno` | E0811 |
| `e0820_template_hole.uno` | E0820 |
| `e0830_bad_main.uno` | E0830 |
| `e0840_question.uno` | E0840 |
| `e0841_return.uno` | E0841 |
| `lex_dirty.uno` | lex dirty gate |
| `parse_dirty.uno` | parse dirty gate |

Plus all `tests/corpus/err/*.uno` for lex/parse dirty gates.

## Rulings

- **R-M7-1:** `uno check` uses the module graph (import resolution like `build`).
- **R-M7-2:** `uno fmt` is syntax-only (R-M2-22); type-dirty parse-clean may format.
- **R-M7-3:** corpus/ok files that are intentionally incomplete remain
  parse+fmt-only in the positive matrix.
