# M7 end-to-end inventory

Authority: `docs/plans/M7-plan.md`. The durable gate is
`tests/e2e_deliverable.rs` (`cargo test --test e2e_deliverable`).

## Positive (`tests/e2e/positive/`)

| File | Features | check | fmt | build | node |
|------|----------|-------|-----|-------|------|
| `adt_match.ono` | ADT + exhaustive match | ✓ | ✓ | ✓ | ✓ |
| `async_task.ono` | async/await + Task | ✓ | ✓ | ✓ | ✓ |
| `pipes_labels.ono` | pipes + labeled calls | ✓ | ✓ | ✓ | ✓ |
| `extern_bind.ono` | extern typecheck + emit bind | ✓ | ✓ | ✓ | (shim copied) |

Also covered by the matrix (not duplicated here):

- Closed `tests/fixtures/*.ono` (`spec17`, `spec_12_1`, `spec_12_2`,
  `spec_2_4_leading_pipe_type`)
- All `tests/build_programs/*.ono` (list ops, `?`, tail recursion, multi-file,
  abstract types, JSON, match)
- Incomplete snippet fixtures stay parse/fmt-only (negative typecheck expected)

## Negative (`tests/e2e/negative/`)

| File | Code family |
|------|-------------|
| `e0300_unbound.ono` | E0300 |
| `e0311_field_non_record.ono` | E0311 |
| `e0401_type_mismatch.ono` | E0401 |
| `e0402_cannot_unify.ono` | E0402 |
| `e0413_div_by_zero.ono` | E0413 |
| `e0805_dead_condition.ono` | E0805 |
| `e0806_impossible_match_arm.ono` | E0806 |
| `cycle/a.ono` (+ `b.ono`) | E0501 |
| `e0502_module_not_found.ono` | E0502 |
| `e0601_unknown_field.ono` | E0601 |
| `e0631_single_ctor_payload.ono` | E0631 |
| `e0632_record_rest.ono` | E0632 |
| `e0633_type_equation.ono` | E0633 |
| `e0634_private_field.ono` | E0634 |
| `e0711_wrong_label.ono` | E0711 |
| `e0712_missing_label.ono` | E0712 |
| `e0713_extra_label.ono` | E0713 |
| `e0714_duplicate_label.ono` | E0714 |
| `e0801_non_exhaustive.ono` | E0801 |
| `e0802_redundant_arm.ono` | E0802 |
| `e0810_incomparable.ono` | E0810 |
| `e0811_dict_key.ono` | E0811 |
| `e0820_template_hole.ono` | E0820 |
| `e0830_bad_main.ono` | E0830 |
| `e0840_question.ono` | E0840 |
| `e0841_return.ono` | E0841 |
| `lex_dirty.ono` | lex dirty gate |
| `parse_dirty.ono` | parse dirty gate |

Plus all `tests/corpus/err/*.ono` for lex/parse dirty gates.

## Rulings

- **R-M7-1:** `ono check` uses the module graph (import resolution like `build`).
- **R-M7-2:** `ono fmt` is syntax-only (R-M2-22); type-dirty parse-clean may format.
- **R-M7-3:** corpus/ok files that are intentionally incomplete remain
  parse+fmt-only in the positive matrix.
