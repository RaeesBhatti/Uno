//! Formatter private unit and negative-space tests.

use super::*;
use crate::diag::{FileId, SourceFileInput};
use crate::lexer;
use crate::parser;

/// Peel only genuinely redundant outer groups, using syntax-aware scanning
/// that does not treat parentheses inside string/template carriers as group
/// delimiters (R-M3-9). Retained for regression tests of string-aware peeling.
fn peel_parens(s: &str) -> &str {
    let mut t = s.trim();
    while t.starts_with('(') && t.ends_with(')') && balanced_outer_syntax_aware(t) {
        t = t[1..t.len() - 1].trim();
    }
    t
}

/// True when `s` is a single outer parenthesized group whose closer is the
/// final `)`, counting only parentheses outside string/template carriers.
fn balanced_outer_syntax_aware(s: &str) -> bool {
    let bytes = s.as_bytes();
    if bytes.len() < 2 || bytes[0] != b'(' || bytes[bytes.len() - 1] != b')' {
        return false;
    }
    let mut depth = 0i32;
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        match b {
            b'"' => {
                i += 1;
                while i < bytes.len() {
                    if bytes[i] == b'\\' && i + 1 < bytes.len() {
                        i += 2;
                        continue;
                    }
                    if bytes[i] == b'"' {
                        i += 1;
                        break;
                    }
                    i += 1;
                }
                continue;
            }
            b'`' => {
                i += 1;
                while i < bytes.len() {
                    if bytes[i] == b'\\' && i + 1 < bytes.len() {
                        i += 2;
                        continue;
                    }
                    if bytes[i] == b'`' {
                        i += 1;
                        break;
                    }
                    // Template holes `${...}` may nest; scan for `${` then
                    // balance braces/parens inside with the same string rules.
                    if bytes[i] == b'$' && i + 1 < bytes.len() && bytes[i + 1] == b'{' {
                        i += 2;
                        let mut brace = 1i32;
                        while i < bytes.len() && brace > 0 {
                            match bytes[i] {
                                b'"' => {
                                    i += 1;
                                    while i < bytes.len() {
                                        if bytes[i] == b'\\' && i + 1 < bytes.len() {
                                            i += 2;
                                            continue;
                                        }
                                        if bytes[i] == b'"' {
                                            i += 1;
                                            break;
                                        }
                                        i += 1;
                                    }
                                    continue;
                                }
                                b'{' => brace += 1,
                                b'}' => brace -= 1,
                                _ => {}
                            }
                            i += 1;
                        }
                        continue;
                    }
                    i += 1;
                }
                continue;
            }
            b'(' => depth += 1,
            b')' => {
                depth -= 1;
                if depth == 0 {
                    return i == bytes.len() - 1;
                }
                if depth < 0 {
                    return false;
                }
            }
            _ => {}
        }
        i += 1;
    }
    false
}

fn format_src(src: &str) -> Result<String, String> {
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "t.ono".into(),
        text: src.into(),
    })
    .map_err(|e| e.to_string())?;
    let lexed = lexer::lex(&file);
    if !lexed.diagnostics().is_empty() {
        return Err(format!("lex: {}", lexed.diagnostics()[0].message));
    }
    let parsed = parser::parse(&file, lexed).map_err(|e| e.to_string())?;
    if !parsed.diagnostics().is_empty() {
        return Err(format!("parse: {}", parsed.diagnostics()[0].message));
    }
    let result = format(&file, &parsed).map_err(|e| e.to_string())?;
    Ok(result.source().as_str().to_string())
}

#[test]
fn first_ast_difference_reports_nested_structure() {
    // Equal decl counts but different nested expression structure.
    let left_src = "let x = a + b\n";
    let right_src = "let x = a * b\n";
    let parse = |s: &str| {
        let file = SourceFile::new(SourceFileInput {
            id: FileId(0),
            name: "t.ono".into(),
            text: s.into(),
        })
        .unwrap();
        let lexed = lexer::lex(&file);
        parser::parse(&file, lexed).unwrap()
    };
    let mut left = parse(left_src).module().clone();
    let mut right = parse(right_src).module().clone();
    ast::strip_spans(&mut left);
    ast::strip_spans(&mut right);
    let ev = first_ast_difference(&left, &right);
    assert!(
        ev.contains("path ")
            && (ev.contains("op")
                || ev.contains("Binary")
                || ev.contains("lhs")
                || ev.contains("rhs")
                || ev.contains("structure")
                || ev.contains("kind")),
        "must report actionable path: {ev}"
    );
    // Evidence sides must not be identical summaries when structure differs.
    assert!(
        !ev.contains("left imports=1 decls=1 vs right imports=1 decls=1") || ev.len() > 60,
        "must not be count-only: {ev}"
    );
    assert_ne!(left, right);
}

#[test]
fn reserve_failure_is_format_error() {
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "t.ono".into(),
        text: "let x = 1\n".into(),
    })
    .unwrap();
    let lexed = lexer::lex(&file);
    let parsed = parser::parse(&file, lexed).unwrap();
    let err = match format_with_reserve_failure_for_test(&file, &parsed) {
        Ok(_) => panic!("expected reservation FormatError"),
        Err(e) => e,
    };
    assert!(err.to_string().contains("reservation"), "{err}");
    assert_eq!(err.phase_for_test(), "output_reservation");
}

#[test]
fn carrier_source_reserve_failure_is_source_phase_format_error() {
    // Provenance reconstruction must not swallow line-index reservation
    // failures as empty tokens (R-M3-13 / M3-plan failure matrix).
    let src = "let x = (0xFF)\n";
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "t.ono".into(),
        text: src.into(),
    })
    .unwrap();
    let lexed = lexer::lex(&file);
    let parsed = parser::parse(&file, lexed).unwrap();
    assert!(parsed.diagnostics().is_empty());
    inject_carrier_source_reserve_failure_for_test();
    let err = match format(&file, &parsed) {
        Ok(_) => panic!("expected carrier/source FormatError"),
        Err(e) => e,
    };
    let phase = err.phase_for_test();
    assert!(
        phase == "source_construction" || phase == "carrier",
        "expected source/carrier phase, got {phase}: {err}"
    );
    assert!(
        err.to_string().contains("line index") || err.to_string().contains("carrier"),
        "actionable refusal: {err}"
    );
}

#[test]
fn anchor_source_reserve_failure_is_source_phase_format_error() {
    // Trivia-anchor reconstruction is independent of the carrier pass: a
    // later reservation refusal must not become an empty token list
    // (R-M3-13 / AGENTS.md silent-fallback ban).
    let src = "let x = 1 // keep\n";
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "t.ono".into(),
        text: src.into(),
    })
    .unwrap();
    let lexed = lexer::lex(&file);
    let parsed = parser::parse(&file, lexed).unwrap();
    assert!(parsed.diagnostics().is_empty());
    inject_anchor_source_reserve_failure_for_test();
    let err = match format(&file, &parsed) {
        Ok(_) => panic!("expected anchor/source FormatError"),
        Err(e) => e,
    };
    let phase = err.phase_for_test();
    assert!(
        phase == "source_construction" || phase == "trivia",
        "expected source/trivia phase, got {phase}: {err}"
    );
    assert!(
        err.to_string().contains("line index")
            || err.to_string().contains("trivia-anchor")
            || err.to_string().contains("anchor"),
        "actionable refusal: {err}"
    );
}

#[test]
fn find_spelling_offset_clamps_multibyte_search_limits() {
    // Rocket is four UTF-8 bytes. Byte ranges that land mid-scalar must not panic.
    let text = "\"🚀\"? // 🚀";
    let rocket_start = text.find('🚀').unwrap();
    // Mid-scalar end bound after the first rocket.
    let mid = (rocket_start + 2) as u32;
    let found = find_spelling_offset(text, 0, mid, "🚀");
    // Clamped range may or may not include the full rocket; must not panic.
    let _ = found;
    // Search past operand with end inside the comment rocket.
    let q = text.find('?').unwrap() as u32;
    let comment_rocket = text.rfind('🚀').unwrap();
    let mid_comment = (comment_rocket + 2) as u32;
    let op = find_spelling_offset(text, q, mid_comment, "?");
    assert_eq!(op, Some(q));
    // Multibyte scalar immediately before a search start.
    let before_q = find_spelling_offset(text, mid, (text.len()) as u32, "?");
    assert_eq!(before_q, Some(q));
}

#[test]
fn peel_parens_ignores_parens_inside_strings() {
    assert_eq!(peel_parens(r#"(")")"#), r#"")""#);
    assert_eq!(peel_parens("(0xFF)"), "0xFF");
    assert_eq!(peel_parens(r#"((")"))"#), r#"")""#);
}

#[test]
fn match_guard_lambda_retains_outer_group() {
    let src = "let y = match x { _ if ((z) => z) => 1, _ => 2 }\n";
    let out = format_src(src).expect("format");
    assert!(
        out.contains("_ if ((z) => z) => 1"),
        "expected guard lambda group:\n{out}"
    );
    // Fits as single-line bars (R-MATCH-BARS).
    assert!(
        out.contains("match x | _ if ((z) => z) => 1 | _ => 2"),
        "expected bar form when flat:\n{out}"
    );
    let twice = format_src(&out).expect("second");
    assert_eq!(out, twice);
}

#[test]
fn string_with_paren_drops_redundant_group() {
    let src = "let x = (\")\")\n";
    let out = format_src(src).expect("format");
    assert_eq!(out, "let x = \")\"\n");
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn extern_member_eol_comments_stay_on_signature() {
    let src = include_str!("../../tests/fixtures/spec_12_2_extern.ono");
    let out = format_src(src).expect("format");
    assert!(
        out.contains("Option<Element> // the DOM spec's type,"),
        "{out}"
    );
    assert!(out.contains("String // declared as such"), "{out}");
    assert!(out.contains("String // `as` rename"), "{out}");
    assert!(
        out.contains("String // concrete type at the boundary"),
        "{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn adt_ctor_eol_comment_stays_before_next_ctor() {
    let src = include_str!("../../tests/corpus/ok/parse_continuation_lines.ono");
    let out = format_src(src).expect("format");
    assert!(
        out.contains("Circle(radius: Float) // continues the type declaration"),
        "{out}"
    );
    // Comment must remain before Rect, not after the whole type.
    let circle = out.find("Circle").expect("Circle");
    let comment = out
        .find("// continues the type declaration")
        .expect("comment");
    let rect = out.find("Rect").expect("Rect");
    assert!(circle < comment && comment < rect, "{out}");
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn leading_call_arg_comment_formats() {
    let src = "let x = f(\n  // keep\n  1\n)\n";
    let out = format_src(src).expect("format");
    assert!(out.contains("// keep"), "{out}");
    assert!(out.contains("1,"), "{out}");
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn wide_record_type_breaks() {
    let src = "type Wide = { firstFieldWithVeryLongName: Int, secondFieldWithVeryLongName: Int, thirdFieldWithVeryLongName: Int }\n";
    let out = format_src(src).expect("format");
    assert!(out.contains(",\n"), "expected broken layout:\n{out}");
    for line in out.lines() {
        if line.contains("//") {
            continue;
        }
        assert!(
            line.chars().count() <= LINE_BUDGET,
            "line over budget ({}): {line}",
            line.chars().count()
        );
    }
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn long_single_declared_param_breaks() {
    let src = "function f(veryLongParameterNameThatExceedsBudgetAlone: VeryLongTypeNameForTheParameterAnnotation) { 1 }\n";
    let out = format_src(src).expect("format");
    assert!(
        out.contains("veryLongParameterNameThatExceedsBudgetAlone:"),
        "{out}"
    );
    assert!(
        out.contains(",\n") || out.lines().count() > 2,
        "expected broken params:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn line_cols_sorted_is_monotone_no_rescan() {
    // 4096 sites on one long line: one monotone pass (R-M3-10).
    let n = 4096u32;
    let mut text = String::from("let xs = [");
    for i in 0..n {
        if i > 0 {
            text.push_str(", ");
        }
        text.push_str("g()?");
    }
    text.push_str("]\n");
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "t.ono".into(),
        text: text.clone(),
    })
    .unwrap();
    let offsets: Vec<u32> = {
        let mut o = Vec::new();
        let b = text.as_bytes();
        for i in 0..b.len() {
            if b[i] == b'?' {
                o.push(i as u32);
            }
        }
        o
    };
    assert_eq!(offsets.len(), n as usize);
    let start = std::time::Instant::now();
    let coords = file.line_cols_sorted(offsets.iter().copied()).unwrap();
    let elapsed = start.elapsed();
    assert_eq!(coords.len(), offsets.len());
    // Soft ceiling: quadratic would be many seconds for 4k * long line.
    assert!(
        elapsed.as_millis() < 500,
        "batch coord resolve too slow: {elapsed:?}"
    );
    for (i, (line, col)) in coords.iter().enumerate() {
        assert_eq!(line.get(), 1, "all on line 1");
        if i > 0 {
            assert!(col.get() > coords[i - 1].1.get());
        }
    }
}

#[test]
fn production_try_format_is_subquadratic() {
    // 4096 sibling `try g()` through production collect_warnings + format (R-TRY).
    let n = 4096usize;
    let body = (0..n).map(|_| "try g()").collect::<Vec<_>>().join(", ");
    let src = format!("let xs = [{body}]\n");
    let start = std::time::Instant::now();
    let out = format_src(&src).expect("format large try list");
    let elapsed = start.elapsed();
    assert!(out.contains("try g()"), "must preserve try forms");
    assert!(
        elapsed.as_millis() < 2000,
        "format of {n} try nodes too slow: {elapsed:?}"
    );
}

#[test]
fn validate_rejects_comment_moved_across_colon() {
    // Anchor equality: original has comment after colon; a hand-built
    // candidate that moves it before the label must fail validation.
    let src = "let y = f(\n  name: // keep\n    1,\n)\n";
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "t.ono".into(),
        text: src.into(),
    })
    .unwrap();
    let lexed = lexer::lex(&file);
    let parsed = parser::parse(&file, lexed).unwrap();
    assert!(parsed.diagnostics().is_empty());
    // Cross the colon: comment before label name.
    let bad = "let y = f(\n  // keep\n  name: 1,\n)\n";
    let err = validate_candidate(&file, &parsed, parsed.module(), bad);
    assert!(err.is_err(), "must reject colon crossing");
    let msg = err.unwrap_err().to_string();
    assert!(
        msg.contains("trivia") || msg.contains("anchor") || msg.contains("AST"),
        "{msg}"
    );
}

#[test]
fn owner_trivia_import_param_generic_record_type() {
    let cases = [
        "import {\n  // keep\n  A\n} from \"m\"\n",
        "import {\n  A,\n  // mid\n  B\n} from \"m\"\n",
        "function f(\n  x: Int\n  // keep\n): Int { 1 }\n",
        "function f<\n  // keep\n  A\n>(x: A) { x }\n",
        "type T = { x: // keep\n  Int }\n",
        "type T = {\n  // keep\n  x: Int\n}\n",
        "type T = {\n  x: Int\n  // keep\n}\n",
    ];
    for src in cases {
        let out = format_src(src).unwrap_or_else(|e| panic!("format {src:?}: {e}"));
        assert!(out.contains("// keep") || out.contains("// mid"), "{out}");
        assert_eq!(out, format_src(&out).unwrap(), "idempotent: {src:?}\n{out}");
    }
}

#[test]
fn empty_delimiter_owners_keep_interior_comments() {
    let cases = [
        "let x = f(// keep\n)\n",
        "let x = [// keep\n]\n",
        "let x = {// keep\n}\n",
        "let x = (// keep\n) => 1\n",
    ];
    for src in cases {
        let out = format_src(src).unwrap_or_else(|e| panic!("format {src:?}: {e}"));
        assert!(out.contains("// keep"), "{out}");
        // Comment stays before the matching closer on the same construct.
        let keep = out.find("// keep").expect("comment");
        let tail = &out[keep..];
        assert!(
            tail.contains(')') || tail.contains(']') || tail.contains('}'),
            "comment escaped owner:\n{out}"
        );
        assert_eq!(out, format_src(&out).unwrap());
    }
}

#[test]
fn leading_comments_share_element_indent() {
    for src in [
        "let x = f(\n  // keep\n  1\n)\n",
        "let xs = [\n  // keep\n  1\n]\n",
        "let r = {\n  // keep\n  x: 1\n}\n",
    ] {
        let out = format_src(src).unwrap_or_else(|e| panic!("{e}"));
        assert!(
            out.contains("\n  // keep\n"),
            "expected +2 indent comment:\n{out}"
        );
        assert_eq!(out, format_src(&out).unwrap());
    }
}

#[test]
fn record_pre_closer_and_call_opener_eol() {
    let rec = "let r = {\n  x: 1,\n  // keep\n}\n";
    let out = format_src(rec).unwrap();
    let keep = out.find("// keep").unwrap();
    let close = out.rfind('}').unwrap();
    assert!(keep < close, "{out}");
    assert!(out.contains("  // keep\n"), "{out}");

    let call = "let y = f(// keep\n  1\n)\n";
    let out = format_src(call).unwrap();
    assert!(out.contains("f( // keep"), "{out}");
    assert!(out.contains("  1,"), "{out}");
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn postfix_dot_and_match_arrow_side_aware() {
    let field = "let x = (a. // keep\n  b)\n";
    let out = format_src(field).unwrap();
    assert!(
        out.contains(". // keep") || out.contains(".// keep"),
        "{out}"
    );
    let dot = out.find('.').unwrap();
    let keep = out.find("// keep").unwrap();
    let name = out.rfind('b').unwrap();
    assert!(dot < keep && keep < name, "{out}");

    let arm = "let y = match x { p => // keep\n  1 }\n";
    let out = format_src(arm).unwrap();
    assert!(out.contains("=> // keep"), "{out}");
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn multiline_raw_list_stays_flat_by_physical_segments() {
    let a69 = "a".repeat(69);
    let src = format!("let xs = [`{a69}\nb`]\n");
    let out = format_src(&src).unwrap();
    assert_eq!(out.lines().count(), 2, "must stay flat:\n{out}");
    assert!(!out.contains(",\n"), "{out}");
    let src2 = format!("let xs = [`{a69}\nb`, 1]\n");
    let out2 = format_src(&src2).unwrap();
    assert!(
        !out2.contains(",\n  1"),
        "tail must not force break:\n{out2}"
    );
    assert_eq!(out2, format_src(&out2).unwrap());
}

#[test]
fn named_import_width_includes_from_suffix() {
    // Total flat width must exceed LINE_BUDGET (100), including `} from "…"`.
    let src = "import { type AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA } from \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"\n";
    let out = format_src(src).unwrap();
    assert!(out.contains("{\n"), "must break named list:\n{out}");
    assert!(out.contains("} from \""), "closer owns from:\n{out}");
    for line in out.lines() {
        if line.contains("//") {
            continue;
        }
        assert!(
            line.chars().count() <= LINE_BUDGET,
            "over budget ({}): {line}",
            line.chars().count()
        );
    }
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn long_if_forces_outer_block_break() {
    let src = "function longFunctionName(x: Int): Int { if (thisIsAnExtremelyLongConditionName) { return 1 } else { return 2 } }\n";
    let out = format_src(src).unwrap();
    assert!(out.contains("{\n  if "), "outer block must break:\n{out}");
    // Pure-return if/else elides `else` (early-return style); then-arm multi-line.
    assert!(
        out.contains(") {\n")
            && out.contains("return 1\n")
            && out.contains("return 2\n")
            && !out.contains("} else {"),
        "return-only if should drop else:\n{out}"
    );
    for line in out.lines() {
        if line.contains("//") {
            continue;
        }
        assert!(
            line.chars().count() <= LINE_BUDGET,
            "over budget ({}): {line}",
            line.chars().count()
        );
    }
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn if_else_always_multi_line_blocks() {
    // Non-return arms keep `else` and multi-line blocks.
    let src = r#"function f(x: Int): Int {
  if (x < 0) { 0 } else { x }
}
"#;
    let out = format_src(src).unwrap();
    assert_eq!(
        out, "function f(x: Int): Int {\n  if (x < 0) {\n    0\n  } else {\n    x\n  }\n}\n",
        "got:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn match_bar_form_preserves_style() {
    // R-MATCH-BARS — compact Option→Result shape; prefer single line when fit.
    let src = r#"function f(o: Option<Int>): Result<Int, Unit> {
  return match o | Some(r) => Ok(r) | None => Err(Unit)
}
"#;
    let out = format_src(src).unwrap();
    assert_eq!(
        out,
        "function f(o: Option<Int>): Result<Int, Unit> {\n  return match o | Some(r) => Ok(r) | None => Err(Unit)\n}\n",
        "bar form should stay single-line when it fits:\n{out}"
    );
    assert!(
        !out.contains("match o {"),
        "should not rewrite bar match to braces:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn match_bar_form_collapses_multiline_when_fits() {
    let src = r#"function f(o: Option<Int>): Result<Int, Unit> {
  return match o
    | Some(r) => Ok(r)
    | None => Err(Unit)
}
"#;
    let out = format_src(src).unwrap();
    assert_eq!(
        out,
        "function f(o: Option<Int>): Result<Int, Unit> {\n  return match o | Some(r) => Ok(r) | None => Err(Unit)\n}\n",
        "multi-line bar match should collapse when it fits:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn match_braced_rewrites_to_bars_when_fits() {
    // Simple Result unwrap-or match: braced source → single-line bars.
    let src = r#"function f(id: Int): Int {
  let n = match id + 1 {
    Ok(v) => v,
    Err(_) => id,
  }
  return n
}
"#;
    let out = format_src(src).unwrap();
    assert!(
        out.contains("let n = match id + 1 | Ok(v) => v | Err(_) => id"),
        "braced match should become single-line bars when it fits:\n{out}"
    );
    assert!(
        !out.contains("match id + 1 {"),
        "should not keep multi-line braces:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn match_bar_form_rewrites_to_braces_when_over_budget() {
    // Long arm bodies cannot stay single-line under LINE_BUDGET (100).
    let src = r#"function f(o: Option<String>): Result<String, Unit> {
  return match o | Some(veryLongBindingNameThatForcesABreak) => Ok(veryLongBindingNameThatForcesABreak) | None => Err(Unit)
}
"#;
    let out = format_src(src).unwrap();
    assert!(
        out.contains("match o {"),
        "over-budget bar match should rewrite to braces:\n{out}"
    );
    assert!(
        !out.contains("\n  | ") && !out.contains("\n    | "),
        "must not use multi-line bar layout:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn match_bar_form_multiline_source_to_braces_when_arms_not_flat() {
    // Multi-item arm body cannot stay on a single bar-form line → braces.
    let src = r#"function f(x: Int): Int {
  return match x
    | 0 => {
      let y = 1
      produce y
    }
    | n => n
}
"#;
    let out = format_src(src).unwrap();
    assert!(
        out.contains("match x {"),
        "non-flat bar match should become braces:\n{out}"
    );
    assert!(
        !out.contains("\n  | ") && !out.contains("\n    | "),
        "no multi-line bars:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn if_else_pure_returns_elide_else() {
    let src = r#"function f(x: Int): Int {
  if (x < 0) { return 0 } else { return x }
}
"#;
    let out = format_src(src).unwrap();
    assert_eq!(
        out, "function f(x: Int): Int {\n  if (x < 0) {\n    return 0\n  }\n\n  return x\n}\n",
        "got:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn if_else_pure_produce_becomes_ternary_when_fits() {
    // R-FMT-COND-ARM: pure dual-produce if/else on a match arm → ternary when flat.
    let src = r#"function f(x: Int): Int {
  return match x {
    _ => {
      if (x < 0) { produce 0 } else { produce x }
    },
  }
}
"#;
    let out = format_src(src).unwrap();
    assert!(
        out.contains("_ => x < 0 ? 0 : x"),
        "pure produce if/else should become ternary when it fits:\n{out}"
    );
    assert!(
        out.contains("match x | _ => x < 0 ? 0 : x"),
        "simple match should be single-line bars:\n{out}"
    );
    assert!(
        !out.contains("produce"),
        "ternary arms need no produce:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn let_pure_if_else_produce_becomes_ternary_when_fits() {
    // R-FMT-COND-ARM expression-position: let RHS pure dual-produce → ternary.
    let src = r#"function f(x: Option<Int>): Int {
  let q = if (x) {
    produce x
  } else {
    produce 0
  }
  return q
}
"#;
    let out = format_src(src).unwrap();
    assert!(
        out.contains("let q = x ? x : 0"),
        "let pure if/else produce should become ternary:\n{out}"
    );
    assert!(
        !out.contains("produce"),
        "ternary needs no produce:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn return_pure_if_else_produce_becomes_ternary_when_fits() {
    let src = r#"function f(urlQuery: Option<String>): String {
  return if (urlQuery) {
    produce urlQuery
  } else {
    produce ""
  }
}
"#;
    let out = format_src(src).unwrap();
    assert!(
        out.contains("return urlQuery ? urlQuery : \"\""),
        "return pure if/else produce should become ternary:\n{out}"
    );
    assert!(!out.contains("produce"), "no produce left:\n{out}");
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn produce_if_else_pure_produce_becomes_ternary_when_fits() {
    // Outer `produce if` packaging unwraps into the same pure-cond shape.
    let src = r#"function f(x: Int): Int {
  return match x {
    _ => {
      produce if (x < 0) { produce 0 } else { produce x }
    },
  }
}
"#;
    let out = format_src(src).unwrap();
    assert!(
        out.contains("_ => x < 0 ? 0 : x"),
        "produce-if pure arms should become ternary when they fit:\n{out}"
    );
    assert!(
        out.contains("match x | _ => x < 0 ? 0 : x"),
        "simple match should be single-line bars:\n{out}"
    );
    assert!(
        !out.contains("produce if") && !out.contains("produce 0"),
        "no remaining produce packaging:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn pure_cond_arm_over_budget_becomes_early_return_block() {
    // R-FMT-COND-ARM: when ternary does not fit, print form-3 early produce.
    let src = r#"function f(k: String, key: String, rest: List<String>, e: String): List<String> {
  return match e {
    _ => if (k == key) {
      produce veryLongFunctionNameThatForcesTheTernaryOverBudget(of: rest, key)
    } else {
      produce anotherVeryLongFunctionNameThatAlsoForcesOverBudget(item: e, onto: rest, key)
    },
  }
}
"#;
    let out = format_src(src).unwrap();
    assert!(
        !out.contains(" ? "),
        "over-budget pure arm must not stay ternary:\n{out}"
    );
    assert!(
        out.contains("if (k == key)")
            && out.contains("produce veryLongFunctionNameThatForcesTheTernaryOverBudget")
            && out.contains("produce anotherVeryLongFunctionNameThatAlsoForcesOverBudget")
            && !out.contains("} else {"),
        "expected form-3 early-return produce block:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn match_arm_nonpure_always_exit_if_becomes_form3() {
    // Then has let + produce; else is produce — elide else into form-3.
    let src = r#"import "ono:string"
import "ono:list"

function countEmpty(parts: List<String>): Result<Int, ArithError> {
  return match parts {
    [] => Ok(0),
    [p, ...rest] => if (string.length(of: p) == 0) {
      let restCount = try countEmpty(parts: rest)
      produce 1 + restCount
    } else {
      produce countEmpty(parts: rest)
    },
  }
}
"#;
    let out = format_src(src).unwrap();
    assert!(
        out.contains("[p, ...rest] => {")
            && out.contains("if (string.length(of: p) == 0)")
            && out.contains("let restCount = try countEmpty(parts: rest)")
            && out.contains("produce 1 + restCount")
            && out.contains("produce countEmpty(parts: rest)")
            && !out.contains("} else {"),
        "expected form-3 match-arm early-return (no else):\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn produce_if_nested_elide_else_chain() {
    // Nested produce-if (validateIpv6Parts shape).
    let src = r#"function f(n: Int, s: String): Option<String> {
  return match Some(n) {
    None => None,
    Some(n) => {
      produce if (n > 8) {
        produce None
      } else {
        produce if (n < 8) {
          produce None
        } else {
          produce Some(s)
        }
      }
    },
  }
}
"#;
    let out = format_src(src).unwrap();
    assert!(
        !out.contains("} else {"),
        "nested produce-if else chain should fully elide:\n{out}"
    );
    assert!(
        !out.contains("produce if"),
        "no remaining produce-if packaging:\n{out}"
    );
    assert!(
        out.matches("if (n > 8)").count() == 1
            && out.matches("if (n < 8)").count() == 1
            && out.contains("produce None")
            && out.contains("produce Some(s)"),
        "expected sequenced early-exit ifs:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn if_else_if_pure_returns_elide_else() {
    let src = r#"function f(x: Int): Int {
  if (x < 0) { return 0 } else if (x == 0) { return 1 } else { return x }
}
"#;
    let out = format_src(src).unwrap();
    assert_eq!(
        out,
        "function f(x: Int): Int {\n  if (x < 0) {\n    return 0\n  }\n\n  if (x == 0) {\n    return 1\n  }\n\n  return x\n}\n",
        "got:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn if_else_match_all_returns_elide_else() {
    let src = r#"function f(x: Int): Option<Int> {
  if (x < 0) {
    return None
  } else {
    match x {
      0 => return Some(0),
      _ => return Some(x),
    }
  }
}
"#;
    let out = format_src(src).unwrap();
    assert!(
        !out.contains("} else {"),
        "else before always-returning match should be elided:\n{out}"
    );
    assert!(
        out.contains("return None\n  }\n\n  match x"),
        "match should follow if after a blank:\n{out}"
    );
    assert!(
        out.contains("match x | 0 => return Some(0) | _ => return Some(x)"),
        "simple match should be single-line bars:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn early_exit_if_blank_line_before_continuation() {
    // After incomplete early-exit if, blank before fall-through statements.
    let src = r#"function f(bodyLen: Int, maxBodyBytes: Int, headerBytes: Int, buf: String): Int {
  return match Some(bodyLen) {
    Some(bodyLen) => {
      if (bodyLen > maxBodyBytes) {
        produce 0
      }
      let totalNeeded = headerBytes + bodyLen
      if (string.length(of: buf) < totalNeeded) {
        produce 1
      }
      let raw = string.slice(of: buf, from: 0, to: totalNeeded)
      produce 2
    },
    None => 0,
  }
}
"#;
    let out = format_src(src).unwrap();
    assert!(
        out.contains("produce 0\n      }\n\n      let totalNeeded"),
        "blank after first early-exit if:\n{out}"
    );
    assert!(
        out.contains("produce 1\n      }\n\n      let raw"),
        "blank after second early-exit if:\n{out}"
    );
    // R-FMT-EXIT-BLANK: only one statement (`let raw`) after early-exit blank
    // → no extra blank before final produce.
    assert!(
        out.contains("let raw = string.slice(of: buf, from: 0, to: totalNeeded)\n      produce 2"),
        "no blank before produce with only one statement above:\n{out}"
    );
    assert!(
        !out.contains(
            "let raw = string.slice(of: buf, from: 0, to: totalNeeded)\n\n      produce 2"
        ),
        "must not blank after a single preceding let:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn nested_unary_calls_rewrite_to_pipe_chain() {
    // R-FMT-PIPE-CHAIN: two+ nested single-arg labeled calls → `|>`.
    let src = r#"
import "ono:int"
import "ono:string"

export function main(): String {
  let html = "hi"
  return int.toString(of: string.length(of: html))
}
"#;
    let out = format_src(src).unwrap();
    assert!(
        out.contains("html |> string.length |> int.toString"),
        "nested unary of-calls should pipe:\n{out}"
    );
    assert!(
        !out.contains("int.toString(of: string.length"),
        "must not keep nested call form:\n{out}"
    );
    // Single-arg stays labeled (not a chain).
    let single = r#"
import "ono:int"
export function f(n: Int): String {
  return int.toString(of: n)
}
"#;
    let single_out = format_src(single).unwrap();
    assert!(
        single_out.contains("int.toString(of: n)"),
        "single unary call stays labeled:\n{single_out}"
    );
    // Binary operand needs parens around the invented pipeline.
    let in_add = r#"
import "ono:int"
import "ono:string"
export function f(html: String): String {
  return "bytes: " + int.toString(of: string.length(of: html))
}
"#;
    let add_out = format_src(in_add).unwrap();
    assert!(
        add_out.contains("\"bytes: \" + (html |> string.length |> int.toString)")
            || add_out.contains("\"bytes: \" +(html |> string.length |> int.toString)"),
        "pipe under + needs grouping:\n{add_out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
    assert_eq!(single_out, format_src(&single_out).unwrap());
    assert_eq!(add_out, format_src(&add_out).unwrap());
}


#[test]
fn dict_from_rewrites_to_dict_literal() {
    // R-FMT-DICT-FROM: expanded Entry list → `{ key: value, … }` sugar.
    let src = r#"
import "ono:dict"
import { Entry } from "ono:dict"

export function headers(token: String): Dict<String, String> {
  return dict.from(entries: [
    Entry(key: "Authorization", value: "Bearer " + token),
    Entry(key: "Accept", value: "application/json"),
  ])
}
"#;
    let out = format_src(src).expect("format non-empty dict.from");
    assert!(
        out.contains("Authorization"),
        "dict.from should rewrite to dict lit:\n{out}"
    );
    assert!(
        !out.contains("dict.from"),
        "must not keep dict.from form:\n{out}"
    );
    assert!(
        !out.contains("Entry("),
        "must not keep Entry constructors:\n{out}"
    );
    // Empty list → `{}`.
    let empty = r#"
import "ono:dict"
export function empty(): Dict<String, Int> {
  return dict.from(entries: [])
}
"#;
    let empty_out = format_src(empty).expect("format empty dict.from");
    assert!(
        empty_out.contains("{}"),
        "empty dict.from should become {{}}:\n{empty_out}"
    );
    assert!(
        !empty_out.contains("dict.from"),
        "empty must not keep dict.from:\n{empty_out}"
    );
    // Non-list-literal entries: leave alone.
    let other = r#"
import "ono:dict"
import { type Entry } from "ono:dict"
export function f(xs: List<Entry<String, Int>>): Dict<String, Int> {
  return dict.from(entries: xs)
}
"#;
    let other_out = format_src(other).expect("format non-literal entries");
    assert!(
        other_out.contains("dict.from"),
        "non-list-literal entries stay as dict.from:\n{other_out}"
    );
    assert_eq!(out, format_src(&out).expect("reformat non-empty"));
    assert_eq!(empty_out, format_src(&empty_out).expect("reformat empty"));
    assert_eq!(other_out, format_src(&other_out).expect("reformat other"));
}

#[test]
fn blank_before_return_after_lets() {
    // R-FMT-EXIT-BLANK: blank only when more than one statement sits above return.
    let src = r#"
import "ono:int"
import "ono:string"

export function formatResponse(body: String, n: Int): String {
  let a = "a"
  let b = int.toString(of: n)
  let c = string.length(of: body)
  return a + b + int.toString(of: c) + body
}
"#;
    let out = format_src(src).unwrap();
    assert!(
        out.contains("let c = string.length(of: body)\n\n  return "),
        "blank before return when 2+ statements above:\n{out}"
    );
    // One statement above return: stay tight.
    let one_above = r#"
export function f(): Int {
  let x = 1
  return x
}
"#;
    let one_out = format_src(one_above).unwrap();
    assert!(
        one_out.contains("let x = 1\n  return x") || one_out.contains("let x = 1\nreturn x"),
        "no blank when only one statement above return:\n{one_out}"
    );
    assert!(
        !one_out.contains("let x = 1\n\n  return") && !one_out.contains("let x = 1\n\nreturn"),
        "must not blank after a single let:\n{one_out}"
    );
    // Sole return in body: multi-line function form, no blank after `{`.
    let sole = r#"export function f(): Int { return 1 }
"#;
    let sole_out = format_src(sole).unwrap();
    assert!(
        sole_out.contains("{\n  return 1\n}"),
        "function bodies are never one-line:\n{sole_out}"
    );
    assert!(
        !sole_out.contains("{\n\n  return") && !sole_out.contains("{ return 1 }"),
        "sole return needs multi-line block without extra blank:\n{sole_out}"
    );
    // After early-exit if: one blank only (not double); single return after if.
    let after_if = r#"
export function f(x: Int): Int {
  if (x < 0) {
    return 0
  }
  return x
}
"#;
    let after_out = format_src(after_if).unwrap();
    assert!(
        after_out.contains("return 0\n  }\n\n  return x"),
        "single blank between early-exit if and return:\n{after_out}"
    );
    assert!(
        !after_out.contains("return 0\n  }\n\n\n  return"),
        "no double blank:\n{after_out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
    assert_eq!(one_out, format_src(&one_out).unwrap());
    assert_eq!(after_out, format_src(&after_out).unwrap());

    // Stale blank before single-statement exit must be removed (layout-owned).
    let stale = r#"
export function f(): Int {
  let x = 1

  return x
}
"#;
    let stale_out = format_src(stale).unwrap();
    assert!(
        stale_out.contains("let x = 1\n  return x"),
        "must collapse blank before return with only one statement above:\n{stale_out}"
    );
    assert!(
        !stale_out.contains("let x = 1\n\n  return"),
        "stale blank must not remain:\n{stale_out}"
    );
    assert_eq!(stale_out, format_src(&stale_out).unwrap());
}

/// Pure analysis for R-FMT-EARLY-RETURN (no format round-trip).
#[test]
fn early_return_analysis_matches_law() {
    use crate::ast::{self, block_always_exits, expr_always_exits, if_both_arms_always_exit};
    use crate::diag::{FileId, SourceFile, SourceFileInput};
    use crate::lexer;
    use crate::parser;

    fn parse_fn_body(src: &str) -> ast::Block {
        let file = SourceFile::new(SourceFileInput {
            id: FileId(0),
            name: "t.ono".into(),
            text: src.into(),
        })
        .unwrap();
        let lexed = lexer::lex(&file);
        let parsed = parser::parse(&file, lexed).unwrap();
        match &parsed.module().decls[0] {
            ast::Decl::Function(f) => f.body.clone(),
            _ => panic!("expected function"),
        }
    }

    // Sole return always exits.
    let b = parse_fn_body("function f(): Int { return 1 }\n");
    assert!(block_always_exits(&b));

    // if without else does not always exit (even when then returns).
    let b = parse_fn_body("function f(x: Int): Int {\n  if (x < 0) { return 0 }\n  return x\n}\n");
    // whole body exits; isolate the if item
    let ast::BlockItem::Expr(if_e) = &b.items[0] else {
        panic!("expected if");
    };
    assert!(
        !expr_always_exits(if_e),
        "if-without-else must not count as always-exits"
    );
    assert!(block_always_exits(&b));

    // both arms return → elidable
    let b = parse_fn_body(
        "function f(x: Int): Int {\n  if (x < 0) { return 0 } else { return x }\n}\n",
    );
    let ast::BlockItem::Expr(e) = &b.items[0] else {
        panic!();
    };
    let ast::ExprKind::If(i) = &e.kind else {
        panic!();
    };
    assert!(if_both_arms_always_exit(i));

    // indexOfFrom shape: let + if-return + return always exits
    let b = parse_fn_body(
        r#"function f(x: Int): Option<Int> {
  if (x < 0) {
    return None
  } else {
    let y = x + 1
    if (y == 0) {
      return Some(0)
    }
    return Some(y)
  }
}
"#,
    );
    let ast::BlockItem::Expr(e) = &b.items[0] else {
        panic!();
    };
    let ast::ExprKind::If(i) = &e.kind else {
        panic!();
    };
    assert!(
        if_both_arms_always_exit(i),
        "else with let + early if + final return must always exit"
    );
}

#[test]
fn if_else_let_then_return_elide_else() {
    // Like indexOfFrom: else is let + early if-return + final return.
    let src = r#"function indexOfFrom(hay: String, needle: String, from: Int): Option<Int> {
  let hLen = string.length(of: hay)
  let nLen = string.length(of: needle)
  if (from + nLen > hLen) {
    return None
  } else {
    let piece = string.slice(of: hay, from: from, to: from + nLen)
    if (piece == needle) {
      return Some(from)
    }
    return indexOfFrom(hay: hay, needle: needle, from: from + 1)
  }
}
"#;
    let out = format_src(src).unwrap();
    assert!(
        !out.contains("} else {"),
        "else with let+return tail should be elided:\n{out}"
    );
    assert!(
        out.contains("return None\n  }\n\n  let piece ="),
        "else body should become following statements after a blank:\n{out}"
    );
    assert!(
        out.contains("return Some(from)\n  }\n\n  return indexOfFrom("),
        "blank after nested early-exit if before recursive return:\n{out}"
    );
    assert!(
        out.contains("return indexOfFrom("),
        "final recursive return must remain:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn unary_return_panic_parenthesization() {
    for src in [
        "let x = (!x).y\n",
        "let x = try (return a)\n",
        "let x = (return a) |> b\n",
        "let x = try (panic(a))\n",
        "let x = (panic(a)) |> b\n",
        "let x = b |> f(x: (return a))\n",
    ] {
        let out = format_src(src).unwrap_or_else(|e| panic!("{src}: {e}"));
        assert_eq!(out, format_src(&out).unwrap(), "{src}");
    }
}

#[test]
fn literal_token_lookup_is_subquadratic() {
    // Thousands of int literals: inspected tokens must be O(tokens + lits),
    // not O(tokens * lits).
    let n = 2000usize;
    let mut src = String::from("let xs = [");
    for i in 0..n {
        if i > 0 {
            src.push_str(", ");
        }
        src.push_str("1");
    }
    src.push_str("]\n");
    LITERAL_TOKEN_INSPECTS.with(|c| c.set(0));
    let out = format_src(&src).expect("format large list");
    let inspects = LITERAL_TOKEN_INSPECTS.with(|c| c.get());
    // Quadratic would be ~n^2 per pass * several passes. Bound linearly.
    let tokens_est = (n * 2) as u64; // commas + ints, rough
    assert!(
        inspects < tokens_est.saturating_mul(40).saturating_add(10_000),
        "literal inspects too high (quadratic?): {inspects} for n={n}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn trivia_range_queries_are_not_full_scans() {
    let n = 500usize;
    let mut src = String::from("let xs = [\n");
    for i in 0..n {
        src.push_str("  // c\n  1,\n");
        let _ = i;
    }
    src.push_str("]\n");
    TRIVIA_RANGE_INSPECTS.with(|c| c.set(0));
    let out = format_src(&src).expect("format");
    let inspects = TRIVIA_RANGE_INSPECTS.with(|c| c.get());
    // Full scan per node would be T*N with T≈n, N large. Binary search
    // stays near log(T) per query.
    let t = n as u64;
    assert!(
        inspects < t.saturating_mul(t).saturating_div(2),
        "trivia inspect cost too high: {inspects} for T={t}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn format_error_phases_and_source_chain() {
    // Reservation phase — dedicated path, no process-wide flag races.
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "t.ono".into(),
        text: "let x = 1\n".into(),
    })
    .unwrap();
    let lexed = lexer::lex(&file);
    let parsed = parser::parse(&file, lexed).unwrap();
    let err = match format_with_reserve_failure_for_test(&file, &parsed) {
        Ok(_) => panic!("expected reservation FormatError"),
        Err(e) => e,
    };
    assert_eq!(err.phase_for_test(), "output_reservation");
    assert!(err.to_string().contains("reservation"));

    // Trivia phase with first-difference evidence.
    let src = "let y = f(\n  name: // keep\n    1,\n)\n";
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "t.ono".into(),
        text: src.into(),
    })
    .unwrap();
    let lexed = lexer::lex(&file);
    let parsed = parser::parse(&file, lexed).unwrap();
    let bad = "let y = f(\n  // keep\n  name: 1,\n)\n";
    let err = validate_candidate(&file, &parsed, parsed.module(), bad).unwrap_err();
    assert_eq!(err.phase_for_test(), "trivia");
    assert!(err.to_string().contains("trivia") || err.to_string().contains("index"));
}

#[test]
fn shallow_sibling_groups_scale_near_linear() {
    // Interval ownership index: child-containment comparisons stay near-linear
    // for 8k and 16k shallow `(n)` siblings (R-M3-9 / PLAN.md). Counts actual
    // containment comparisons, not merely candidate group walks.
    fn ownership_work_for(n: usize) -> (u64, String) {
        let body = (0..n)
            .map(|i| format!("({i})"))
            .collect::<Vec<_>>()
            .join(", ");
        let src = format!("let xs = [{body}]\n");
        let file = SourceFile::new(SourceFileInput {
            id: FileId(0),
            name: "t.ono".into(),
            text: src.clone(),
        })
        .unwrap();
        let lexed = lexer::lex(&file);
        let parsed = parser::parse(&file, lexed).unwrap();
        assert!(
            parsed.diagnostics().is_empty(),
            "parse must be clean for n={n}"
        );
        let groups = parsed.paren_group_spans();
        let index = GroupIndex::build(groups);
        // Full landmark pass (uses owned_layers via collect_expr_landmarks).
        let retained = std::collections::HashSet::new();
        let _ = collect_syntax_landmarks(file.text(), parsed.module(), &index, &retained);
        let comparisons = index.inspection_count();
        let out = format_src(&src).expect("format");
        assert_eq!(out, format_src(&out).unwrap(), "idempotent n={n}");
        (comparisons, out)
    }
    let (work8, out8) = ownership_work_for(8_000);
    let (work16, _) = ownership_work_for(16_000);
    assert!(out8.contains("0"), "{out8}");
    // Near-linear: 16k ownership work < ~3× the 8k work (not n² child scans).
    assert!(
        work16 < work8.saturating_mul(3),
        "ownership containment work not near-linear: 8k={work8} 16k={work16}"
    );
    // Absolute bound: one containment comparison per candidate window, not N children.
    assert!(
        work8 < 8_000u64 * 20,
        "8k containment comparisons too high (linear child scan residual?): {work8}"
    );
    assert!(
        work16 < 16_000u64 * 20,
        "16k containment comparisons too high: {work16}"
    );
}

#[test]
fn labeled_same_name_arg_elides_to_pun() {
    // R-ARG-PUN: `ty: ty` formats as bare `ty`.
    let src = r#"
type Token = Token(ty: String, index: Int, value: String)

function make(ty: String, value: String): Token {
  return Token(ty: ty, index: 0, value: value)
}
"#;
    let out = format_src(src).expect("format");
    assert!(
        out.contains("Token(ty, index: 0, value)"),
        "expected same-name labels elided to puns:\n{out}"
    );
    assert!(
        !out.contains("ty: ty") && !out.contains("value: value"),
        "should not keep redundant label: name:\n{out}"
    );
}

#[test]
fn labeled_arg_keeps_name_when_value_differs() {
    let src = r#"
type Token = Token(ty: String, index: Int, value: String)

function make(t: String, v: String): Token {
  return Token(ty: t, index: 0, value: v)
}
"#;
    let out = format_src(src).expect("format");
    assert!(
        out.contains("Token(ty: t, index: 0, value: v)"),
        "different names must stay labeled:\n{out}"
    );
}

#[test]
fn jsx_surface_preserved_on_format() {
    // R-JSX: AST is desugared `ui.el` calls, but the formatter re-emits surface
    // JSX. Invented string carriers (tag/attr names) must not corrupt print.
    let src = r#"
import "web:ui"
import { type VNode, type Prop, Prop } from "web:ui"

function row(cls: String, mark: String): VNode {
  return (
    <li class={cls} data-id={1}>
      <span class="mark">${mark}</span>
    </li>
  )
}
"#;
    let out = format_src(src).expect("format jsx");
    assert!(
        out.contains("<li")
            && out.contains("class={cls}")
            && out.contains("data-id=")
            && out.contains("<span")
            && out.contains("${mark}")
            && !out.contains("ui.el"),
        "expected surface JSX, not ui.el calls:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn jsx_embed_script_surface_with_splice() {
    // R-JSX-EMBED: free JS body + `${expr}` printed back, not `{expr}` / ui.el.
    let src = r#"
import "web:ui"
import { type VNode, type Prop, Prop } from "web:ui"

function bootScript(root: String): VNode {
  return <script type="module">boot(${root});</script>
}
"#;
    let out = format_src(src).expect("format embed");
    assert!(
        out.contains("<script")
            && out.contains("boot(${root})")
            && out.contains("</script>")
            && !out.contains("ui.el"),
        "expected embed surface with ${{}} splice:\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn jsx_free_text_on_normal_tags() {
    let src = r#"
import "web:ui"
import { type VNode, type Prop, Prop } from "web:ui"

function greet(name: String): VNode {
  return <p>Hello ${name}!</p>
}
"#;
    let out = format_src(src).expect("format free text");
    assert!(
        out.contains("<p>Hello ${name}!</p>") || out.contains("Hello ${name}"),
        "expected free text surface:\n{out}"
    );
    assert!(!out.contains("ui.el"), "{out}");
    assert_eq!(out, format_src(&out).unwrap());
}

#[test]
fn produce_if_with_match_else_becomes_form3() {
    // Else arm is match — not ternary-legal — but still always-exit produce if
    // as a block item → R-FMT-EARLY-RETURN form-3.
    let src = r#"
function countOpen(items: List<Todo>): Int {
  return match items {
    [] => 0,
    [t, ...rest] => {
      let n = countOpen(items: rest)
      produce if (t.done) {
        produce n
      } else {
        produce match n + 1 {
          Ok(v) => v,
          Err(_) => n,
        }
      }
    },
  }
}
"#;
    let out = format_src(src).expect("format");
    assert!(
        out.contains("if (t.done)")
            && out.contains("produce n")
            && out.contains("produce match n + 1")
            && !out.contains("} else {")
            && !out.contains("produce if"),
        "expected form-3 early-return (no else / no produce if):\n{out}"
    );
    assert_eq!(out, format_src(&out).unwrap());
}
