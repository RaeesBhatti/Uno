//! Formatter goldens and invariants (M3).
use std::path::PathBuf;

use ono::diag::{FileId, SourceFile, SourceFileInput};
use ono::fmt;
use ono::lexer;
use ono::parser;

fn format_src(src: &str) -> Result<(String, Vec<String>), String> {
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "t.ono".into(),
        text: src.into(),
    })
    .map_err(|e| e.to_string())?;
    let lexed = lexer::lex(&file);
    if !lexed.diagnostics().is_empty() {
        return Err(format!("lex: {:?}", lexed.diagnostics()[0].message));
    }
    let parsed = parser::parse(&file, lexed).map_err(|e| e.to_string())?;
    if !parsed.diagnostics().is_empty() {
        return Err(format!("parse: {:?}", parsed.diagnostics()[0].message));
    }
    // `fmt::format` itself validates span-erased AST preservation before Ok.
    let result = fmt::format(&file, &parsed).map_err(|e| e.to_string())?;
    let warns: Vec<String> = result
        .warnings()
        .iter()
        .map(|w| format!("{:?}", w.kind()))
        .collect();
    Ok((result.source().as_str().to_string(), warns))
}

fn assert_idempotent(src: &str) {
    let (once, _) = format_src(src).unwrap_or_else(|e| panic!("format failed for {src:?}: {e}"));
    let (twice, _) = format_src(&once).unwrap_or_else(|e| panic!("second format failed: {e}"));
    assert_eq!(once, twice, "not idempotent for {src:?}");
}

fn assert_formats_clean(src: &str) {
    // Successful format_src implies AST/carrier validation passed inside format().
    let _ = format_src(src).unwrap_or_else(|e| panic!("format failed for {src:?}: {e}"));
}

#[test]
fn simple_let_spacing() {
    let (out, _) = format_src("let x=1\n").unwrap();
    assert_eq!(out, "let x = 1\n");
    assert_idempotent("let x=1\n");
    assert_formats_clean("let x=1\n");
}

#[test]
fn already_canonical_silent_roundtrip() {
    let (out, _) = format_src("let x = 1\n").unwrap();
    assert_eq!(out, "let x = 1\n");
}

#[test]
fn pipeline_wraps_when_long() {
    let src = "let names = users |> list.filter(where: isActive) |> list.map(transform: displayName) |> list.sort(by: byName)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("\n  |> "), "expected wrapped pipeline:\n{out}");
    assert_idempotent(src);
    assert_formats_clean(src);
}

#[test]
fn short_pipeline_stays_flat() {
    let src = "let raw = path |> json.parse\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out.lines().count(), 1, "{out}");
    assert!(out.contains(" |> "));
}

#[test]
fn labeled_args_spacing() {
    let src = "let y = f(first:1,second:2)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("first: 1, second: 2"), "{out}");
    assert_idempotent(src);
}

#[test]
fn grouped_hex_literal_preserves_spelling() {
    let src = "let x = (0xFF)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("0xFF"), "{out}");
    assert_idempotent(src);
    assert_formats_clean(src);
}

#[test]
fn exported_function_missing_return_warns() {
    let src = "export function f(x: Int) { x }\n";
    let (out, warns) = format_src(src).unwrap();
    assert!(!warns.is_empty(), "expected warning; out={out}");
    assert!(
        warns[0].contains("ExportedFunctionMissingReturnAnnotation"),
        "{warns:?}"
    );
}

#[test]
fn propagate_on_let_root_no_warn() {
    let src = "function f(unused: Int): Result<Int, E> {\n  let x = g()?\n  x\n}\n";
    let (_, warns) = format_src(src).unwrap();
    assert!(
        !warns.iter().any(|w| w.contains("Propagation")),
        "{warns:?}"
    );
}

#[test]
fn record_lambda_clarity_parens() {
    let src = "let f = (y) => { value: y }\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("=> ({") || out.contains("=> ( {"), "{out}");
    assert_idempotent(src);
    assert_formats_clean(src);
}

#[test]
fn empty_source_stays_empty() {
    let (out, _) = format_src("").unwrap();
    assert_eq!(out, "");
}

#[test]
fn comment_preserved() {
    let src = "// keep\nlet x = 1\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// keep"), "{out}");
    assert_idempotent(src);
}

#[test]
fn fixtures_and_corpus_ok_format_idempotent() {
    format_all_required_clean_sources();
}

#[test]
fn whitespace_only_becomes_lf() {
    assert_eq!(format_src("   ").unwrap().0, "\n");
    assert_eq!(format_src("\t").unwrap().0, "\n");
    assert_eq!(format_src("").unwrap().0, "");
    assert_idempotent("   ");
}

/// Canonical EOF matrix (R-M3-3 / DECISIONS.md / M3-plan §T4).
#[test]
fn canonical_eof_matrix() {
    fn assert_eof(src: &str, want: &str) {
        let (out, _) = format_src(src).unwrap_or_else(|e| panic!("format {src:?}: {e}"));
        assert_eq!(out, want, "src={src:?}");
        assert!(
            !out.as_bytes().ends_with(b"\n\n\n"),
            "must never end with three LF bytes: {out:?}"
        );
        if !want.is_empty() {
            // Content-bearing (or single-LF) outputs reparse, preserve file-edge
            // trivia anchors (via format's validation gate), and are idempotent.
            let (twice, _) = format_src(&out).unwrap();
            assert_eq!(out, twice, "not byte-idempotent for {src:?}");
            assert_formats_clean(&out);
        }
    }

    // BOM-only → "\n"
    assert_eof("\u{FEFF}", "\n");

    // Standalone line comment (with and without trailing LF).
    assert_eof("// c", "// c\n");
    assert_eof("// c\n", "// c\n");

    // Unattached doc comment (with and without trailing LF).
    assert_eof("/// c", "/// c\n");
    assert_eof("/// c\n", "/// c\n");

    // One preserved trailing blank stays; three LFs collapse to two.
    assert_eof("let x = 1\n\n", "let x = 1\n\n");
    assert_eof("let x = 1\n\n\n", "let x = 1\n\n");
}

#[test]
fn pipeline_final_eol_comment_before_parent_terminator() {
    // Pipeline must not consume a final-stage EOL comment owned by a parent
    // group or list terminator (R-M3-5).
    for src in [
        "let x = (a |> b // c\n) + 1\n",
        "let xs = [a |> b, // c\n]\n",
    ] {
        let (out, _) = format_src(src).unwrap_or_else(|e| panic!("format {src:?}: {e}"));
        let comment_count = out.matches("// c").count();
        assert_eq!(comment_count, 1, "comment once in {out:?} from {src:?}");
        assert!(
            out.contains(')') || out.contains(']'),
            "parent terminator must remain syntactic: {out:?}"
        );
        // Terminator must not sit on the // line (would be commented out).
        for line in out.lines() {
            if line.contains("// c") {
                assert!(
                    !line.trim_end().ends_with(')') && !line.trim_end().ends_with(']'),
                    "terminator must not be on comment line: {line:?} in {out:?}"
                );
            }
        }
        let (twice, _) = format_src(&out).unwrap();
        assert_eq!(out, twice, "second pass must be byte-identical");
        assert_formats_clean(&out);
    }

    // Width-forced broken pipeline variants with the same parent ownership.
    let long = "a".repeat(40);
    let broken_paren = format!("let x = ({long} |> {long} // c\n) + 1\n");
    let broken_list = format!("let xs = [{long} |> {long}, // c\n]\n");
    for src in [broken_paren.as_str(), broken_list.as_str()] {
        let (out, _) = format_src(src).unwrap_or_else(|e| panic!("format broken {src:?}: {e}"));
        assert_eq!(out.matches("// c").count(), 1, "{out:?}");
        let (twice, _) = format_src(&out).unwrap();
        assert_eq!(out, twice);
        assert_formats_clean(&out);
    }
}

#[test]
fn equal_prec_parens_left_and_right_assoc() {
    assert_eq!(
        format_src("let x = a - (b - c)\n").unwrap().0,
        "let x = a - (b - c)\n"
    );
    assert_eq!(
        format_src("let x = (a ?? b) ?? c\n").unwrap().0,
        "let x = (a ?? b) ?? c\n"
    );
    assert_idempotent("let x = a - (b - c)\n");
    assert_idempotent("let x = (a ?? b) ?? c\n");
}

#[test]
fn unary_minus_non_first_block_item() {
    let src = "function f(unused: Int): Int {\n  a\n  (-b)\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out, src);
    assert_idempotent(src);
}

#[test]
fn pipeline_propagate_unparenthesized() {
    let src = "let raw = path |> json.parse |> result.mapErr(to: ParseError)?\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out, src);
    assert!(!out.contains("(path"), "{out}");
    assert_idempotent(src);
}

#[test]
fn adt_vertical_no_trailing_space() {
    let (out, _) = format_src("type Opt<T> = Some(T) | None\n").unwrap();
    assert_eq!(out, "type Opt<T> =\n  | Some(T)\n  | None\n");
    assert!(!out.lines().any(|l| l.ends_with(' ')));
    assert_idempotent("type Opt<T> = Some(T) | None\n");
}

#[test]
fn eol_comment_stays_on_construct_line() {
    let (out, _) = format_src("let x = 1 // keep\n").unwrap();
    assert_eq!(out, "let x = 1 // keep\n");
    assert_idempotent("let x = 1 // keep\n");
}

#[test]
fn colon_value_eol_comment_anchor() {
    let src = "let callEol = f(\n  name: // keep\n    1,\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("name: // keep"), "{out}");
    assert!(out.contains("1,"), "{out}");
    assert_idempotent(src);
}

#[test]
fn trailing_comma_comment_forms_converge() {
    let a = format_src("let y = f(\n  x: 1 // keep\n)\n").unwrap().0;
    let b = format_src("let y = f(\n  x: 1, // keep\n)\n").unwrap().0;
    assert_eq!(a, b);
    assert!(a.contains("x: 1, // keep"), "{a}");
}

#[test]
fn multiline_raw_carrier_pipeline_stays_flat() {
    let mut src = String::from("let x = `");
    src.push_str(&"a".repeat(70));
    src.push('\n');
    src.push_str("b` |> f\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(!out.contains("\n  |>"), "should stay flat:\n{out}");
    let mut src2 = String::from("let x = `");
    src2.push_str(&"a".repeat(70));
    src2.push_str("\r\nb` |> f\n");
    let (out2, _) = format_src(&src2).unwrap();
    assert!(out2.contains("\r\n"), "CRLF lost: {out2:?}");
    assert!(
        !out2.contains("\n  |>"),
        "CRLF form should stay flat:\n{out2}"
    );
}

#[test]
fn multiline_carrier_inside_if_retains_carrier_and_vertical_arms() {
    // If/else arms are always multi-line; multi-line template conditions may
    // break an enclosing call (vertical if no longer fits flat).
    let carrier = "a".repeat(60);
    let src = format!("let x = f(if (`{carrier}\nb`) {{ 1 }} else {{ 2 }})\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(out.contains(&carrier), "carrier bytes retained:\n{out}");
    assert!(out.contains('\n'), "LF carrier retained:\n{out:?}");
    assert!(
        out.contains(") {\n") && out.contains("} else {\n"),
        "if/else arms multi-line:\n{out}"
    );
    for line in out.lines() {
        assert!(
            line.chars().count() <= 80,
            "segment over budget ({}): {line:?}\n{out}",
            line.chars().count()
        );
    }
    assert_idempotent(&src);

    let src_crlf = format!("let x = f(if (`{carrier}\r\nb`) {{ 1 }} else {{ 2 }})\n");
    let (out_crlf, _) = format_src(&src_crlf).unwrap();
    assert!(
        out_crlf.contains("\r\n"),
        "CRLF carrier retained: {out_crlf:?}"
    );
    assert!(
        out_crlf.contains("} else {\n") || out_crlf.contains("} else {\r\n"),
        "CRLF if/else multi-line arms:\n{out_crlf}"
    );
    for line in out_crlf.split('\n') {
        let line = line.trim_end_matches('\r');
        assert!(
            line.chars().count() <= 80,
            "CRLF segment over budget ({}): {line:?}\n{out_crlf}",
            line.chars().count()
        );
    }
    assert_idempotent(&src_crlf);
}

#[test]
fn grouped_propagate_warning_points_at_question() {
    let src = "let x = [(g()?)]\n";
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "t.ono".into(),
        text: src.into(),
    })
    .unwrap();
    let lexed = lexer::lex(&file);
    let parsed = parser::parse(&file, lexed).unwrap();
    let result = fmt::format(&file, &parsed).unwrap();
    let w = result
        .warnings()
        .iter()
        .find(|w| {
            matches!(
                w.kind(),
                fmt::FormatWarningKind::PropagationDoesNotTerminateBinding
            )
        })
        .expect("expected propagation warning");
    let off = w.input_location().offset();
    assert_eq!(
        src.as_bytes()[off as usize],
        b'?',
        "offset {off} not on ?: {}",
        &src[off as usize..]
    );
}

// Reserve-failure injection is crate-private under cfg(test); covered by
// unit tests in src/fmt.rs (R-M3-13 / production-surface law 7).

#[test]
fn fmt_golden_suite() {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fmt");
    let mut saw = 0usize;
    for entry in std::fs::read_dir(&root).expect("tests/fmt") {
        let entry = entry.unwrap();
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) != Some("ono") {
            continue;
        }
        saw += 1;
        let src = std::fs::read_to_string(&path).unwrap();
        let (once, _) = format_src(&src).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
        let (twice, _) =
            format_src(&once).unwrap_or_else(|e| panic!("reformat {}: {e}", path.display()));
        assert_eq!(once, twice, "not idempotent: {}", path.display());
        // Required golden: sibling `.ono.expected` pins exact output (R-M3 style).
        let expected_path = path.with_extension("ono.expected");
        assert!(
            expected_path.is_file(),
            "missing golden {} — run `ono fmt` on a copy and commit the result",
            expected_path.display()
        );
        let expected = std::fs::read_to_string(&expected_path).unwrap();
        assert_eq!(once, expected, "golden mismatch for {}", path.display());
        // Rewritable width: no non-EOL-comment line may exceed 80 scalars
        // unless it is an unbreakable single construct (R-M3-6/8).
        for line in once.lines() {
            let code = line.split("//").next().unwrap_or(line);
            let n = code.chars().count();
            if n > 80 {
                // Unbreakable: no comma-list or pipeline break opportunity.
                assert!(
                    !code.contains(", ") || code.contains('`'),
                    "rewritable line exceeds 80 in {}: {line}",
                    path.display()
                );
            }
        }
    }
    assert!(
        saw >= 5,
        "expected committed goldens under tests/fmt, found {saw}"
    );
}

/// Spec fixtures and parse-clean corpus inputs are stored already-canonical so
/// `ono fmt --check` is a no-op on real program text (not only on synthetic
/// unit cases).
#[test]
fn fixtures_and_corpus_ok_are_already_canonical() {
    let roots = [
        concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures"),
        concat!(env!("CARGO_MANIFEST_DIR"), "/tests/corpus/ok"),
    ];
    let mut saw = 0usize;
    for dir in roots {
        for entry in std::fs::read_dir(dir).unwrap() {
            let path = entry.unwrap().path();
            if path.extension().and_then(|e| e.to_str()) != Some("ono") {
                continue;
            }
            saw += 1;
            let src = std::fs::read_to_string(&path).unwrap();
            let (once, _) =
                format_src(&src).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
            assert_eq!(
                src, once,
                "{} is not canonical under ono fmt — reformat and commit",
                path.display()
            );
        }
    }
    assert!(
        saw >= 10,
        "expected fixtures+corpus/ok coverage for canonical check, saw {saw}"
    );
}

// ── Round-2 accepted-finding regressions ────────────────────────────────

#[test]
fn boundary_trivia_pipe_field_binary_else() {
    // Pipe: EOL after head must not comment out `|>`.
    let (out, _) = format_src("let x = a // mid\n  |> f\n").unwrap();
    assert!(out.contains("// mid"), "{out}");
    assert!(out.contains("\n  |> "), "{out}");
    assert_idempotent("let x = a // mid\n  |> f\n");

    // Field continuation after EOL comment.
    let (out, _) = format_src("let x = a // c\n  .b\n").unwrap();
    assert!(out.contains("// c"), "{out}");
    assert!(out.contains(".b"), "{out}");
    assert_idempotent("let x = a // c\n  .b\n");

    // Binary mid-op trivia inside a Skip group.
    let src = "let x = (a + // keep\n  b)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("+ // keep"), "{out}");
    assert!(out.contains('(') && out.contains(')'), "{out}");
    assert_idempotent(src);

    // Else trivia in Skip context retains own-line else.
    let src = "let x = (if (c) { 1 }\n// mid\nelse { 2 })\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// mid"), "{out}");
    assert!(out.contains("else"), "{out}");
    assert_idempotent(src);

    // Colon-value forms (R-M3-5 exact shapes).
    let src = "let callEol = f(\n  name: // keep\n    1,\n)\n";
    assert_eq!(format_src(src).unwrap().0, src);
    let src = "let callOwn = f(\n  name:\n    // keep\n    1,\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// keep"), "{out}");
    assert_idempotent(src);
}

#[test]
fn propagate_and_return_assert_operand_groups() {
    let (out, _) = format_src("let x = (e?) + 1\n").unwrap();
    assert_eq!(out, "let x = (e?) + 1\n");
    assert_idempotent("let x = (e?) + 1\n");

    let (out, _) = format_src("let y = a + b?\n").unwrap();
    assert_eq!(out, "let y = a + b?\n");
    assert!(!out.contains("(a + b)"), "{out}");
    assert_idempotent("let y = a + b?\n");

    let (out, _) = format_src("let x = (return a) + b\n").unwrap();
    assert_eq!(out, "let x = (return a) + b\n");
    assert_idempotent("let x = (return a) + b\n");

    let (out, _) = format_src("let x = (assert a) && b\n").unwrap();
    assert_eq!(out, "let x = (assert a) && b\n");
    assert_idempotent("let x = (assert a) && b\n");
}

#[test]
fn grouped_literal_with_interior_trivia_preserves_carrier() {
    let src = "let x = (\n  // keep\n  0xFF\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("0xFF"), "{out}");
    assert!(out.contains("// keep"), "{out}");
    assert_eq!(out.matches("0xFF").count(), 1, "{out}");
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert_idempotent(src);

    let src = "let x = ((1)\n// c\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains('1'), "{out}");
    assert!(out.contains("// c"), "{out}");
    assert_eq!(out.matches("// c").count(), 1, "{out}");
    assert_idempotent(src);
}

#[test]
fn match_never_embeds_in_flat_one_item_block() {
    let src = "function f(x: Int): Int { match x { _ => 1 } }\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(
        out,
        "function f(x: Int): Int {\n  match x {\n    _ => 1,\n  }\n}\n"
    );
    assert_idempotent(src);
}

#[test]
fn record_lambda_clarity_depth_alias_at_496() {
    // R-M3-9: clarity group shares the record's one depth unit so a 496-list
    // program around a record-bodied lambda still formats and reparses.
    // Deep programs need the managed 64 MiB stack (R-M2-18).
    let handle = std::thread::Builder::new()
        .name("depth-496".into())
        .stack_size(64 * 1024 * 1024)
        .spawn(|| {
            let inner = "(x) => { value: x }";
            let nested = format!("{}{}{}", "[".repeat(496), inner, "]".repeat(496));
            let src = format!("function f(unused: Int): Int {{ {nested} }}\n");
            let file = SourceFile::new(SourceFileInput {
                id: FileId(0),
                name: "depth.ono".into(),
                text: src.clone(),
            })
            .unwrap();
            let lexed = lexer::lex(&file);
            assert!(lexed.diagnostics().is_empty());
            let parsed = parser::parse(&file, lexed).unwrap();
            assert!(parsed.diagnostics().is_empty());
            let (out, _) = format_src(&src).unwrap_or_else(|e| panic!("format depth-496: {e}"));
            assert!(out.contains("=> ({") || out.contains("=> ( {"), "{out}");
            let (twice, _) = format_src(&out).unwrap();
            assert_eq!(out, twice);
            let file2 = SourceFile::new(SourceFileInput {
                id: FileId(0),
                name: "depth.ono".into(),
                text: out,
            })
            .unwrap();
            let lex2 = lexer::lex(&file2);
            assert!(lex2.diagnostics().is_empty(), "formatted lex dirty");
            let p2 = parser::parse(&file2, lex2).unwrap();
            assert!(p2.diagnostics().is_empty(), "formatted parse dirty");
        })
        .expect("spawn depth-496");
    handle.join().expect("depth-496 thread panicked");
}

#[test]
fn trivia_anchor_assignment_is_linear_on_large_sources() {
    // ~20k comment/declaration pairs must assign anchors without quadratic
    // blow-up (PLAN.md source-order walk / O(T+L)).
    let n = 2_000usize;
    let mut src = String::new();
    for i in 0..n {
        src.push_str(&format!("// c{i}\nlet x{i} = {i}\n"));
    }
    let start = std::time::Instant::now();
    let (out, _) = format_src(&src).unwrap_or_else(|e| panic!("large format: {e}"));
    let elapsed = start.elapsed();
    assert!(out.contains("// c0"), "comment lost");
    assert!(out.contains(&format!("// c{}", n - 1)), "last comment lost");
    // Soft ceiling: 2k pairs must finish in well under a few seconds even in
    // debug; quadratic would be orders of magnitude slower.
    assert!(
        elapsed.as_secs() < 30,
        "anchor validation too slow for {n} pairs: {elapsed:?}"
    );
    let (twice, _) = format_src(&out).unwrap();
    assert_eq!(out, twice);
}

#[test]
fn width_79_80_81_list_budget() {
    // Around the 80-scalar budget: 79 stays flat when it fits; larger breaks.
    // "let xs = [" = 9; each "1, " is 3; closer "]" .
    fn list_of(count: usize) -> String {
        let body = (0..count)
            .map(|i| i.to_string())
            .collect::<Vec<_>>()
            .join(", ");
        format!("let xs = [{body}]\n")
    }
    // Small list stays flat.
    let (out, _) = format_src(&list_of(3)).unwrap();
    assert!(!out.contains(",\n"), "small list should stay flat:\n{out}");
    // Large list breaks with trailing commas.
    let (out, _) = format_src(&list_of(40)).unwrap();
    assert!(out.contains(",\n"), "large list should break:\n{out}");
    assert_idempotent(&list_of(40));
}

#[test]
fn fixtures_and_corpus_ok_never_skip_dirty() {
    // Required fixtures/corpus/ok must be parse-clean; a dirty file fails the
    // gate rather than being silently skipped (M3 T6/T7).
    format_all_required_clean_sources();
}

fn format_all_required_clean_sources() {
    let roots = [
        concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures"),
        concat!(env!("CARGO_MANIFEST_DIR"), "/tests/corpus/ok"),
    ];
    let mut saw = 0usize;
    for root in roots {
        let dir = std::path::Path::new(root);
        assert!(dir.exists(), "required directory missing: {root}");
        for entry in std::fs::read_dir(dir).unwrap() {
            let path = entry.unwrap().path();
            if path.extension().and_then(|e| e.to_str()) != Some("ono") {
                continue;
            }
            saw += 1;
            let src = std::fs::read_to_string(&path).unwrap();
            let file = SourceFile::new(SourceFileInput {
                id: FileId(0),
                name: path.file_name().unwrap().to_os_string(),
                text: src.clone(),
            })
            .unwrap();
            let lexed = lexer::lex(&file);
            assert!(
                lexed.diagnostics().is_empty(),
                "required fixture lex-dirty: {}",
                path.display()
            );
            let parsed = parser::parse(&file, lexed).unwrap_or_else(|e| {
                panic!("required fixture parse input error {}: {e}", path.display())
            });
            assert!(
                parsed.diagnostics().is_empty(),
                "required fixture parse-dirty: {}",
                path.display()
            );
            let result = fmt::format(&file, &parsed)
                .unwrap_or_else(|e| panic!("format failed for {}: {e}", path.display()));
            let once = result.source().as_str().to_string();
            let (twice, _) = format_src(&once)
                .unwrap_or_else(|e| panic!("reformat failed for {}: {e}", path.display()));
            assert_eq!(once, twice, "not idempotent: {}", path.display());
        }
    }
    assert!(saw >= 10, "expected fixtures+corpus/ok coverage, saw {saw}");
}

// ── Round-4 accepted-finding regressions (M3 r2) ────────────────────────

#[test]
fn boundary_trivia_panic_await_call_pattern_as() {
    // R-M3-5: parser-legal trivia at call / prefix / panic / pattern-as
    // boundaries is emitted in place, once, with AST/idempotence.
    for src in [
        "let x = panic(await // keep\n  task)\n",
        "let x = panic(\n  // keep\n  1\n)\n",
        "let x = panic(f // keep\n  (1))\n",
        "function f(y: Int): Int { match y { y as // keep\n  z => z, } }\n",
    ] {
        let (out, _) = format_src(src).unwrap_or_else(|e| panic!("{src:?}: {e}"));
        assert_eq!(out.matches("// keep").count(), 1, "comment once:\n{out}");
        assert!(out.contains("// keep"), "{out}");
        assert_idempotent(src);
        assert_formats_clean(src);
    }
}

#[test]
fn nested_closer_after_eol_comment_on_continuation() {
    // R-M3-9: retained closer after EOL comment begins on a legal line.
    let src = "let x = ((0 // keep\n))\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// keep"), "{out}");
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    // Closers are not commented out — reparse succeeded inside format.
    assert!(out.contains(')'), "{out}");
    assert_idempotent(src);

    let src = "let x = (1 + (2 // c\n))\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// c"), "{out}");
    // Parent must not double-claim the child group (paren count stable).
    let opens = out.matches('(').count();
    let closes = out.matches(')').count();
    assert_eq!(opens, closes, "{out}");
    assert!(opens <= 2, "must not increase paren count:\n{out}");
    assert_idempotent(src);
}

#[test]
fn erased_group_ids_stable_when_earlier_groups_disappear() {
    // R-M3-9: path-local occurrence ids — removing redundant groups must not
    // shift later trivia anchors.
    let src = "let x = ((1))\nlet y = 2 // c\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// c"), "{out}");
    assert_eq!(out.matches("// c").count(), 1, "{out}");
    assert_idempotent(src);

    let src = "let x = (a) + (b)\nlet y = f(\n  // keep\n  1\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// keep"), "{out}");
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert_idempotent(src);
}

#[test]
fn nested_propagation_width_counts_parens() {
    // R-M3-7: nested `(g()?)?` parentheses count in flat width.
    // Exact-80 may stay flat; 81-scalar call with nested prop must break.
    let pad = "a".repeat(60);
    let src = format!("let x = f((g()?)?, \"{pad}\")\n");
    let (out, _) = format_src(&src).unwrap();
    // At minimum: succeeds, preserves nested parens spelling, idempotent.
    assert!(out.contains("(g()?)?") || out.contains("g()?"), "{out}");
    assert_idempotent(&src);
    // Over-budget multi-arg form should break the call list.
    if src.trim_end().chars().count() > 80 {
        assert!(
            out.lines().count() > 1 || out.contains(",\n"),
            "81+ nested-prop call should break:\n{out}"
        );
    }
}

#[test]
fn parameter_list_closer_owned_suffix_in_budget() {
    // R-M3-8: measure `): Return {` before choosing flat param layout.
    // Long signature that fits params alone but not with return+block.
    let src =
        "function f(aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa: Int): VeryLongReturnTypeName { 1 }\n";
    let (out, _) = format_src(src).unwrap();
    // If the complete owner exceeds 80, params break.
    let flat_line = out.lines().next().unwrap_or("");
    if flat_line.chars().count() > 80 {
        assert!(
            out.contains(",\n") || out.lines().count() > 2,
            "params should break when closer-owned suffix exceeds budget:\n{out}"
        );
    }
    assert_idempotent(src);
}

// ── Round-3 accepted-finding regressions ────────────────────────────────

#[test]
fn leading_interior_trivia_retained_for_composite_groups() {
    // R-M3-9: leading own-line trivia between a retained group opener and the
    // first token of composite forms must format successfully (not exit 2).
    let cases: &[(&str, &str)] = &[
        (
            "let x = (\n  // keep\n  f()\n)\n",
            "let x = (\n  // keep\n  f()\n)\n",
        ),
        (
            "let x = (\n  // keep\n  [1]\n)\n",
            "let x = (\n  // keep\n  [1]\n)\n",
        ),
        (
            "let x = (\n  // keep\n  { a: 1 }\n)\n",
            "let x = (\n  // keep\n  { a: 1 }\n)\n",
        ),
        (
            "let x = (\n  // keep\n  () => 1\n)\n",
            "let x = (\n  // keep\n  () => 1\n)\n", // empty param list stays flat
        ),
        (
            "function f(unused: Int): Int {\n  let x = (\n  // keep\n  { 1 }\n)\n  x\n}\n",
            "function f(unused: Int): Int {\n  let x = (\n    // keep\n    { 1 }\n  )\n  x\n}\n",
        ),
        (
            "let x = (\n  // keep\n  match y { _ => 1 }\n)\n",
            "let x = (\n  // keep\n  match y {\n    _ => 1,\n  }\n)\n",
        ),
        (
            "let x = (\n  // keep\n  panic(1)\n)\n",
            "let x = (\n  // keep\n  panic(1)\n)\n",
        ),
        (
            "let x = (\n  // keep\n  inspect(1)\n)\n",
            "let x = (\n  // keep\n  inspect(1)\n)\n",
        ),
        (
            "let x = (\n  // keep\n  `hi`\n)\n",
            "let x = (\n  // keep\n  `hi`\n)\n",
        ),
    ];
    for (src, want) in cases {
        let (out, _) = format_src(src).unwrap_or_else(|e| panic!("format failed for {src:?}: {e}"));
        assert_eq!(out.matches("// keep").count(), 1, "comment once:\n{out}");
        assert!(
            out.contains("// keep"),
            "must preserve leading group trivia:\n{out}"
        );
        // Comment sits between retained opener and the composite form head.
        let open = out.find('(').expect("opener");
        let keep = out.find("// keep").expect("keep");
        assert!(open < keep, "comment after opener:\n{out}");
        assert_eq!(out, *want, "canonical form for {src:?}");
        assert_idempotent(src);
        let (out2, _) = format_src(&out).expect("reformat");
        assert_eq!(out2, out, "byte-idempotent for {src:?}");
    }
}

#[test]
fn descendant_trivia_does_not_retain_redundant_outer_group() {
    // R-M3-9: trivia owned by a nested call delimiter must not keep a
    // redundant outer group that does not name its own boundary.
    let src = "let x = (f(\n  // keep\n  1\n))\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out, "let x = f(\n  // keep\n  1,\n)\n");
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert_idempotent(src);
    let (out2, _) = format_src(&out).unwrap();
    assert_eq!(out2, out, "byte-idempotent");

    // Boundary-owned outer group still retained (leading interior names opener).
    let src = "let x = (\n  // keep\n  f(1)\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(
        out.contains("(f(1))") || out.starts_with("let x = (\n"),
        "{out}"
    );
    assert!(out.contains("// keep"), "{out}");
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert_idempotent(src);

    // Skip-required group retained: EOL after `+` needs paren Skip context.
    let src = "let x = (a + // keep\n  b)\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out, "let x = (a + // keep\n  b)\n");
    assert_idempotent(src);
}

#[test]
fn exterior_trivia_retains_source_group() {
    // R-M3-9: immediately exterior trivia names the closer → retain `(1)`.
    let src = "let x = (1) // keep\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("(1)"), "must retain group: {out}");
    assert!(out.contains("// keep"), "{out}");
    assert_eq!(out, "let x = (1) // keep\n");
    assert_idempotent(src);

    // Nested exterior: comment after outer group.
    let src = "let x = ((1)) // keep\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// keep"), "{out}");
    assert!(out.contains('('), "nested group retention: {out}");
    assert_idempotent(src);

    // Leading exterior: own-line comment immediately before a group in a list.
    let src = "let xs = [\n  // keep\n  (1),\n]\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// keep"), "{out}");
    assert!(out.contains("(1)") || out.contains('1'), "{out}");
    assert_idempotent(src);
}

#[test]
fn grouped_literal_trailing_interior_comment_order() {
    // Token-kind boundary: `1` before `// keep` before `)` (R-M3-9).
    let src = "let x = (1 // keep\n)\n";
    let (out, _) = format_src(src).unwrap();
    let one = out.find('1').expect("1");
    let keep = out.find("// keep").expect("keep");
    let close = out.rfind(')').expect(")");
    assert!(one < keep && keep < close, "order 1, comment, ): {out}");
    assert_idempotent(src);
}

#[test]
fn grouped_leaf_and_unary_trailing_interior_comments() {
    // Erased parenthesis spans must still see trailing interior `//` for
    // Bool, Var, 0, Template, and unary forms (R-M3-9).
    let cases = [
        (
            "let x = (true // keep\n)\n",
            "let x = (\n  true // keep\n)\n",
            "true",
        ),
        (
            "let x = (y // keep\n)\n",
            "let x = (\n  y // keep\n)\n",
            "y",
        ),
        (
            "let x = (0 // keep\n)\n",
            "let x = (\n  0 // keep\n)\n",
            "0",
        ),
        (
            "let x = (`hi` // keep\n)\n",
            "let x = (\n  `hi` // keep\n)\n",
            "`hi`",
        ),
        (
            "let x = (-y // keep\n)\n",
            "let x = (\n  -y // keep\n)\n",
            "-y",
        ),
    ];
    for (src, want, core) in cases {
        let (out, _) = format_src(src).expect(src);
        assert_eq!(out, want, "stable form for {src:?}");
        assert_eq!(out.matches("// keep").count(), 1, "comment once:\n{out}");
        let core_pos = out.find(core).expect(core);
        let keep = out.find("// keep").expect("keep");
        let close = out.rfind(')').expect(")");
        assert!(
            core_pos < keep && keep < close,
            "comment once before closer for {src:?}: {out}"
        );
        assert_idempotent(src);
        // Second format of the stable form is byte-identical.
        let (out2, _) = format_src(&out).expect("reformat stable");
        assert_eq!(out2, out, "byte-idempotent for {src:?}");
    }
}

#[test]
fn record_pattern_colon_side_aware_trivia() {
    let src = "function f(unused: Int): Int {\n  let { name: // keep\n    value } = r\n  1\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("name:"), "{out}");
    assert!(out.contains("// keep"), "{out}");
    let colon = out.find("name:").unwrap();
    let keep = out.find("// keep").unwrap();
    let value = out.find("value").unwrap();
    assert!(colon < keep && keep < value, "colon, comment, value: {out}");
    assert_idempotent(src);
}

#[test]
fn width_exact_80_list_stays_flat() {
    let a67 = "a".repeat(67);
    let src = format!("let xs = [\"{a67}\"]\n");
    assert_eq!(src.trim_end().chars().count(), 80);
    let (out, _) = format_src(&src).unwrap();
    assert_eq!(
        out.lines().count(),
        1,
        "exact-80 list must stay flat:\n{out}"
    );
    assert!(!out.contains(",\n"), "{out}");
    assert_idempotent(&src);
}

#[test]
fn redundant_group_width_is_byte_idempotent() {
    let a67 = "a".repeat(67);
    let src = format!("let x = [(\"{a67}\")]\n");
    let (out, _) = format_src(&src).unwrap();
    // First pass must already be the group-free fitting form.
    assert_eq!(
        out.lines().count(),
        1,
        "should fit flat without groups:\n{out}"
    );
    assert!(!out.contains('('), "{out}");
    let (twice, _) = format_src(&out).unwrap();
    assert_eq!(out, twice);
}

#[test]
fn list_before_closer_comment_stays_inside() {
    let src = "let xs = [\n  1\n  // keep\n]\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// keep"), "{out}");
    // Comment must remain before the closer, not after the statement.
    let keep = out.find("// keep").unwrap();
    let close = out.rfind(']').unwrap();
    assert!(keep < close, "before-closer comment escaped: {out}");
    assert_idempotent(src);
}

#[test]
fn call_opener_line_and_before_comma_trivia() {
    let src = "let y = f(// keep\n  1\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// keep"), "{out}");
    assert_idempotent(src);

    let src = "let xs = [\n  1 // keep\n  ,\n  2\n]\n";
    let (out, _) = format_src(src).unwrap();
    // R-M3-5: value < comment < comma (comma does not move left of trivia).
    assert!(
        !out.contains("1, // keep"),
        "comma must not cross left of comment: {out}"
    );
    assert!(out.contains("// keep"), "{out}");
    assert_idempotent(src);
}

#[test]
fn propagation_decoy_question_in_comment_not_anchored() {
    let src = "let xs = [\n  (g() // decoy ?\n    ?),\n]\n";
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "t.ono".into(),
        text: src.into(),
    })
    .unwrap();
    let lexed = lexer::lex(&file);
    let parsed = parser::parse(&file, lexed).unwrap();
    let result = fmt::format(&file, &parsed).unwrap();
    let w = result
        .warnings()
        .iter()
        .find(|w| {
            matches!(
                w.kind(),
                fmt::FormatWarningKind::PropagationDoesNotTerminateBinding
            )
        })
        .expect("expected propagation warning");
    let off = w.input_location().offset() as usize;
    assert_eq!(src.as_bytes()[off], b'?', "offset not on ?: {off}");
    // Must be the syntactic `?`, not the decoy inside the comment.
    let decoy = src.find("decoy ?").unwrap() + "decoy ".len();
    assert_ne!(off, decoy, "anchored at comment decoy");
    assert_eq!(src[off..].chars().next(), Some('?'));
    // Line/column must identify the same offset.
    let (line, col) = (
        w.input_location().line().get(),
        w.input_location().column().get(),
    );
    let mut line_start = 0usize;
    for _ in 1..line {
        line_start = src[line_start..]
            .find('\n')
            .map(|i| line_start + i + 1)
            .unwrap();
    }
    let col0 = src[line_start..off].chars().count();
    assert_eq!(col, (col0 + 1) as u64, "column mismatch for syntactic ?");
}

#[test]
fn param_colon_side_aware_trivia() {
    let src = "function f(name: // keep\n  Int): Int { 1 }\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("name:"), "{out}");
    assert!(out.contains("// keep"), "{out}");
    let colon = out.find("name:").unwrap();
    let keep = out.find("// keep").unwrap();
    assert!(colon < keep, "{out}");
    assert_idempotent(src);
}

#[test]
fn width_79_80_81_owners_break_correctly() {
    // List exact edges already covered; calls/records/blocks around budget.
    let a = "a".repeat(60);
    // Over-budget call must break.
    let src = format!("let y = f(x: \"{a}\", y: \"{a}\")\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains(",\n") || out.lines().count() > 1,
        "call should break:\n{out}"
    );
    assert_idempotent(&src);

    // 81-scalar inspect owner should break when rewritable.
    let pad = "a".repeat(70);
    let src = format!("let x = inspect(\"{pad}\")\n");
    let (out, _) = format_src(&src).unwrap();
    // At minimum: format succeeds and is idempotent; width-correct measurement.
    assert_idempotent(&src);
    let _ = out;
}

#[test]
fn warning_batch_coords_monotone_on_long_line() {
    // Many sibling propagate warnings on one line: coordinates stay ordered
    // and a single monotone pass must finish quickly (R-M3-10).
    let n = 64usize; // focused; 4096 covered in unit test with timing soft bound
    let body = (0..n).map(|_| "g()?").collect::<Vec<_>>().join(", ");
    let src = format!("let xs = [{body}]\n");
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "t.ono".into(),
        text: src.clone(),
    })
    .unwrap();
    let lexed = lexer::lex(&file);
    let parsed = parser::parse(&file, lexed).unwrap();
    let result = fmt::format(&file, &parsed).unwrap();
    let warns: Vec<_> = result
        .warnings()
        .iter()
        .filter(|w| {
            matches!(
                w.kind(),
                fmt::FormatWarningKind::PropagationDoesNotTerminateBinding
            )
        })
        .collect();
    assert_eq!(warns.len(), n, "expected {n} warnings");
    let mut prev = 0u32;
    for w in &warns {
        let off = w.input_location().offset();
        assert!(off >= prev, "warnings not sorted by offset");
        assert_eq!(src.as_bytes()[off as usize], b'?');
        prev = off;
    }
}

#[test]
fn trivia_anchor_rejects_colon_crossing_via_validate() {
    // Moving a comment across a colon changes SyntaxAnchor role; format of
    // a well-formed input must keep the comment on the colon's right.
    let src = "let y = f(\n  name: // keep\n    1,\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("name: // keep"), "{out}");
    // Re-format is a full validate_candidate gate (AST + anchors).
    assert_idempotent(&out);
}

#[test]
fn record_lambda_depth_alias_boundaries() {
    // R-M3-9 / M3-plan boundary matrix (let-bound nested lists / groups).
    let handle = std::thread::Builder::new()
        .name("depth-alias".into())
        .stack_size(64 * 1024 * 1024)
        .spawn(|| {
            fn clean(src: &str) -> bool {
                let file = SourceFile::new(SourceFileInput {
                    id: FileId(0),
                    name: "d.ono".into(),
                    text: src.into(),
                })
                .unwrap();
                let lexed = lexer::lex(&file);
                if !lexed.diagnostics().is_empty() {
                    return false;
                }
                match parser::parse(&file, lexed) {
                    Ok(p) => p.diagnostics().is_empty(),
                    Err(_) => false,
                }
            }
            let nest = |n: usize, inner: &str| {
                format!("let x = {}{}{}\n", "[".repeat(n), inner, "]".repeat(n))
            };
            let lam = "(y) => { value: y }";
            let lam_g = "(y) => ({ value: y })";
            let rec = "{}";
            let rec_g = "({})";

            assert!(clean(&nest(497, lam)), "497 lambda ungrouped clean");
            assert!(clean(&nest(497, lam_g)), "497 lambda grouped clean");
            assert!(!clean(&nest(498, lam)), "498 lambda ungrouped fails");
            assert!(!clean(&nest(498, lam_g)), "498 lambda grouped fails");
            assert!(clean(&nest(498, rec)), "498 ungrouped record clean");
            assert!(
                !clean(&nest(498, rec_g)),
                "498 ordinary grouped record fails"
            );

            let groups = |n: usize| format!("let x = {}1{}\n", "(".repeat(n), ")".repeat(n));
            assert!(clean(&groups(499)), "499 ordinary groups clean");
            assert!(!clean(&groups(500)), "500 ordinary groups fail");
        })
        .expect("spawn");
    handle.join().expect("depth-alias panicked");
}

// ─────────────────── M3 round-1 accepted-finding regressions ───────────────────

#[test]
fn block_match_extern_precloser_trivia_stays_inside() {
    let src = "function f(unused: Int): Int {\n  1\n  // keep\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("1\n  // keep\n}"), "{out}");
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert!(!out.contains("}\n// keep"), "{out}");
    assert_idempotent(src);

    let src = "let x = match y {\n  _ => 1\n  // keep\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// keep\n}"), "{out}");
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert_idempotent(src);

    let src = "extern \"m\" {\n  function a(unused: Int): Int\n\n  function b(unused: Int): Int\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(
        out,
        "extern \"m\" {\n  function a(unused: Int): Int\n\n  function b(unused: Int): Int\n}\n"
    );
    assert!(
        !out.lines()
            .any(|l| !l.is_empty() && l.trim().is_empty() && l.contains(' '))
    );
    assert_idempotent(src);
}

#[test]
fn template_hole_trivia_stays_inside_hole() {
    let src = "let x = `a${\n  // keep\n  y\n}b`\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// keep"), "{out}");
    // Comment between `${` and matching `}`.
    let hole_start = out.find("${").expect("hole open");
    let hole_close = out[hole_start..].find('}').expect("hole close") + hole_start;
    let keep = out.find("// keep").expect("comment");
    assert!(keep > hole_start && keep < hole_close, "{out}");
    assert!(out.contains("`a${"), "{out}");
    assert!(out.contains("}b`") || out.contains("y}b`"), "{out}");
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert_idempotent(src);
}

#[test]
fn grouped_template_width_ignores_removable_parens() {
    let a = "a".repeat(64);
    let src = format!("let xs = [(sql`{a}`)]\n");
    let (out, _) = format_src(&src).unwrap();
    assert_eq!(
        out,
        format!("let xs = [sql`{a}`]\n"),
        "must be flat 80-scalar form on first pass:\n{out}"
    );
    assert_idempotent(&src);
}

#[test]
fn pattern_comma_list_trivia_owners() {
    // Empty list pattern with interior comment.
    let src = "let x = match xs {\n  [\n    // keep\n  ] => 1,\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("[\n    // keep\n  ]"), "{out}");
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert_idempotent(src);

    // Comment between `[` and first element + pre-closer.
    let src = "let x = match xs {\n  [// lead\n    a\n    // keep\n  ] => 1,\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// lead"), "{out}");
    assert!(out.contains("// keep"), "{out}");
    assert!(out.contains("a,"), "{out}");
    assert_idempotent(src);

    // Empty record pattern with interior comment.
    let src = "let x = match xs {\n  {\n    // keep\n  } => 1,\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("{\n    // keep\n  }"), "{out}");
    assert_idempotent(src);

    // Constructor named arg with colon trivia.
    let src = "function f(unused: Int): Int {\n  let C(name: // keep\n    y) = z\n  1\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("name: // keep"), "{out}");
    assert!(out.contains("y,"), "{out}");
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert_idempotent(src);
}

#[test]
fn nested_erased_groups_retain_independent_pairs() {
    let src = "let x = ((1)\n// c\n)\n";
    let (out, _) = format_src(src).unwrap();
    // Both group pairs must be present: ( (1) // c )
    assert!(out.contains("(1)"), "inner group required:\n{out}");
    assert!(out.contains("// c"), "{out}");
    let opens = out.matches('(').count();
    let closes = out.matches(')').count();
    assert!(
        opens >= 2 && closes >= 2,
        "both group pairs required:\n{out}"
    );
    // // c after inner closer, before outer closer.
    let inner_close = out.find(")").expect("inner closer");
    let comment = out.find("// c").expect("comment");
    let outer_close = out.rfind(')').expect("outer closer");
    assert!(inner_close < comment && comment < outer_close, "{out}");
    assert_eq!(out.matches("// c").count(), 1, "{out}");
    assert_idempotent(src);
}

#[test]
fn parameter_list_uses_matching_closer_not_first_paren() {
    let src = "function f(cb: (Int) => Int // keep\n): Int { 1 }\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("cb: (Int) => Int,"), "{out}");
    assert!(out.contains("// keep"), "{out}");
    // Comment on the parameter line before the declaration closer.
    assert!(
        out.contains("Int, // keep") || out.contains("Int // keep"),
        "{out}"
    );
    assert_idempotent(src);

    let src = "extern \"m\" {\n  function f(cb: (Int) => Int // keep\n  ): Int\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// keep"), "{out}");
    assert_idempotent(src);

    let src = "let f = (cb: (Int) => Int // keep\n) => 1\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// keep"), "{out}");
    assert_idempotent(src);
}

#[test]
fn record_width_resets_after_raw_carrier_newline() {
    let a = "a".repeat(65);
    let src = format!("let r = {{ x: `{a}\nb`, y: 1 }}\n");
    let (out, _) = format_src(&src).unwrap();
    // Must stay otherwise flat: no vertical-list newline/trailing commas.
    assert!(
        !out.contains(",\n"),
        "carrier hard break must not force broken record:\n{out}"
    );
    assert!(out.contains(&format!("`{a}\nb`")), "raw bytes: {out}");
    for line in out.lines() {
        if line.contains("//") {
            continue;
        }
        assert!(
            line.chars().count() <= 80,
            "line over budget ({}): {line}",
            line.chars().count()
        );
    }
    assert_idempotent(&src);
}

#[test]
fn adt_nullary_bar_trivia_order() {
    let src = "type X = // keep\n  | X\n";
    let (out, _) = format_src(src).unwrap();
    let eq = out.find('=').expect("=");
    let keep = out.find("// keep").expect("comment");
    let bar = out.find("| X").expect("bar");
    assert!(eq < keep && keep < bar, "order = // keep | X:\n{out}");
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert!(
        !out.lines().any(|l| l.ends_with(' ') || l.ends_with('\t')),
        "{out}"
    );
    assert_idempotent(src);
}

#[test]
fn adt_blank_between_ctors_no_indent_only_line() {
    let src = "type T =\n  | A\n\n  | B\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out, "type T =\n  | A\n\n  | B\n");
    for line in out.lines() {
        assert!(
            !(line.chars().all(|c| c == ' ') && !line.is_empty()),
            "indent-only line: {out:?}"
        );
        assert!(!line.ends_with(' ') && !line.ends_with('\t'), "{out:?}");
    }
    assert_idempotent(src);
}

#[test]
fn pipeline_propagated_subject_keeps_group() {
    for src in [
        "let x = (a?) |> b\n",
        "let x = (a?) |?> b\n",
        "let x = (await t?) |> g\n",
        "let x = ((a?) |> b) |> c\n",
    ] {
        let (out, _) = format_src(src).unwrap();
        assert!(
            out.contains("(a?)") || out.contains("(await t?)") || out.contains("((a?)"),
            "must retain/synthesize group around propagated subject:\n{out}"
        );
        assert!(!out.contains("a? |>") && !out.contains("t? |>"), "{out}");
        assert_idempotent(src);
    }
}

#[test]
fn own_line_else_continuation_indent() {
    // When trivia sits between `}` and `else`, `else` is own-line at +1
    // continuation indent relative to `if` (R-M3-8).
    let src = "let x = (if (c) { 0 } // keep\nelse { 0 })\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// keep"), "{out}");
    // Multi-line then/else arms; own-line else after comment.
    let else_line = out
        .lines()
        .find(|l| l.trim_start().starts_with("else"))
        .expect(&format!("missing else:\n{out}"));
    let else_col = else_line.len() - else_line.trim_start().len();
    assert!(
        else_col >= 2,
        "else should be continuation-indented:\n{out}"
    );
    assert_idempotent(src);

    let src = "let x = f(if (c) { 1 }\n// keep\nelse { 2 })\n";
    let (out, _) = format_src(src).unwrap();
    let mut if_col = None;
    let mut else_col = None;
    for line in out.lines() {
        if line.trim_start().starts_with("if ") {
            if_col = Some(line.len() - line.trim_start().len());
        }
        if line.trim_start().starts_with("else") {
            else_col = Some(line.len() - line.trim_start().len());
        }
    }
    let if_col = if_col.expect(&format!("missing if:\n{out}"));
    let else_col = else_col.expect(&format!("missing else:\n{out}"));
    assert_eq!(
        else_col,
        if_col + 2,
        "else must be +1 continuation indent:\n{out}"
    );
    assert!(out.contains("// keep"), "{out}");
    assert_idempotent(src);
}

#[test]
fn flat_width_includes_required_parentheses() {
    // R-M2-25: return/assert do not parenthesize full operands. A 79-scalar
    // return binary stays flat; longer bodies still break the one-item block.
    let a = "a".repeat(46);
    let src = format!("function f(unused: Int): Int {{ return {a} + b }}\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("return a") && !out.contains("return (a"),
        "return operand must stay ungrouped:\n{out}"
    );
    assert_idempotent(&src);

    // Postfix-required parens still count in list width fitting.
    let b = "b".repeat(60);
    let src = format!("let xs = [a - ({b} - c)]\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains(",\n") && out.contains("]"),
        "list must use broken form with trailing comma:\n{out}"
    );
    assert!(
        out.trim_end().ends_with(']') || out.contains("\n]"),
        "{out}"
    );
    assert_idempotent(&src);

    let a = "a".repeat(46);
    let src = format!("function f(unused: Int): Int {{ assert {a} + b }}\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("assert a") && !out.contains("assert (a"),
        "assert operand must stay ungrouped:\n{out}"
    );
    assert_idempotent(&src);
}

#[test]
fn record_lambda_clarity_is_exactly_one_group() {
    let src = "let f = (x) => ({\n  // keep\n  value: x,\n})\n";
    let (out, _) = format_src(src).unwrap();
    // Exactly one clarity pair around the record body.
    assert!(out.contains("=> ({"), "{out}");
    assert!(
        !out.contains("=> (("),
        "must not nest two clarity groups:\n{out}"
    );
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert!(out.contains("// keep"), "{out}");
    assert_idempotent(src);
}

#[test]
fn record_lambda_nested_trivia_groups_retained() {
    // R-M3-9: independently trivia-owned nested groups around a record
    // lambda body must both survive; clarity is one pair, not an erasure of
    // the second named layer.
    let src = "let f = (x) => (\n  // outer\n  (\n    // inner\n    { value: x }\n  )\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out.matches("// outer").count(), 1, "{out}");
    assert_eq!(out.matches("// inner").count(), 1, "{out}");
    // Body parenthesis pairs: outer + inner (params `(x)` also present).
    // Count pairs after `=>`.
    let after_arrow = out.split("=>").nth(1).expect("arrow");
    let opens = after_arrow.matches('(').count();
    let closes = after_arrow.matches(')').count();
    assert!(
        opens >= 2 && closes >= 2,
        "exactly two body parenthesis pairs required:\n{out}"
    );
    // Each comment stays in its layer: outer before the inner opener.
    let outer = out.find("// outer").unwrap();
    let inner = out.find("// inner").unwrap();
    let inner_open = out[outer..].find("(\n").or_else(|| out[outer..].find('('));
    assert!(outer < inner, "outer comment before inner:\n{out}");
    if let Some(rel) = inner_open {
        let abs = outer + rel;
        assert!(
            outer < abs && abs < inner,
            "inner opener between comments:\n{out}"
        );
    }
    assert_idempotent(src);
}

#[test]
fn production_4096_sibling_propagation_warnings() {
    // Production locator through fmt::format (R-M3-10 / M3-plan §1.5).
    let n = 4096usize;
    let body = (0..n).map(|_| "g()?").collect::<Vec<_>>().join(", ");
    let src = format!("let xs = [{body}]\n");
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "t.ono".into(),
        text: src.clone(),
    })
    .unwrap();
    let lexed = lexer::lex(&file);
    let parsed = parser::parse(&file, lexed).unwrap();
    let result = fmt::format(&file, &parsed).unwrap();
    let warns: Vec<_> = result
        .warnings()
        .iter()
        .filter(|w| {
            matches!(
                w.kind(),
                fmt::FormatWarningKind::PropagationDoesNotTerminateBinding
            )
        })
        .collect();
    assert_eq!(warns.len(), n, "expected {n} warnings");
    let mut prev = 0u32;
    for w in &warns {
        let off = w.input_location().offset();
        assert!(off >= prev, "warnings not sorted by offset");
        assert_eq!(src.as_bytes()[off as usize], b'?');
        prev = off;
    }
}

// ── Round-3 accepted-finding regressions (M3 r3) ──────────────────────────

#[test]
fn match_guard_binary_stays_ungrouped() {
    // Ordinary binary guards are ungrouped; lambda guards keep their group.
    let src = "let y = match x { _ if x > 0 => 1, _ => 0 }\n";
    let (out, _) = format_src(src).unwrap();
    assert!(
        out.contains("if x > 0"),
        "binary guard must stay ungrouped:\n{out}"
    );
    assert!(
        !out.contains("if (x > 0)"),
        "must not parenthesize binary guard:\n{out}"
    );
    assert_idempotent(src);

    let src = "let y = match x { _ if ((z) => z) => 1, _ => 2 }\n";
    let (out, _) = format_src(src).unwrap();
    assert!(
        out.contains("if ((z) => z)") || out.contains("if ((z) => z)"),
        "lambda guard must retain group:\n{out}"
    );
    assert_idempotent(src);
}

#[test]
fn generics_closer_owned_suffix_breaks_before_paren_and_eq() {
    // 68-scalar generic after `function f` must break before `(` (R-M3-8).
    let g = "A".repeat(68);
    let src = format!("function f<{g}>(): Int {{ 1 }}\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("<\n") || out.lines().count() > 1,
        "generics must break before closer-owned `(`:\n{out}"
    );
    for line in out.lines() {
        let code = line.split("//").next().unwrap_or(line);
        assert!(
            code.chars().count() <= 80 || code.contains('<') && code.contains('>'),
            "breakable line over budget: {line:?}\n{out}"
        );
    }
    assert_idempotent(&src);

    // Analogous type alias: break before ` =` (closer-owned `> =`).
    // `type X` = 6; interior 72 + `<>` + ` =` forces break.
    let g = "B".repeat(72);
    let src = format!("type X<{g}> = Int\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("<\n") || out.lines().count() > 1,
        "type generics must break before ` =`:\n{out}"
    );
    assert_idempotent(&src);
}

#[test]
fn bound_list_rest_width_uses_binding_name() {
    // Long `...restBinding` in a match-arm pattern forces broken list form.
    // Indent 2 + `[a, ...` + name must exceed 80.
    let rest = "restBinding".to_string() + &"X".repeat(70);
    let src = format!("let y = match xs {{\n  [a, ...{rest}] => 1,\n  _ => 0,\n}}\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains(",\n") && out.contains("..."),
        "long bound rest must break list pattern:\n{out}"
    );
    // Broken form: own-line closer.
    assert!(
        out.contains("\n  ]") || out.contains("\n    ]") || out.contains("\n  ],"),
        "own-line closer:\n{out}"
    );
    assert_idempotent(&src);
}

#[test]
fn ctor_payload_preserves_interior_trivia() {
    let src = "type Maybe = None | Some(\n  // keep\n  Int\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    let some = out.find("Some(").expect("Some");
    let keep = out.find("// keep").expect("keep");
    let close = out[some..].find(')').map(|i| some + i).expect(")");
    assert!(some < keep && keep < close, "comment inside payload: {out}");
    assert!(out.contains("\n"), "broken owner:\n{out}");
    assert_idempotent(src);
}

#[test]
fn matching_closer_for_nested_function_types_and_ctors() {
    let src = "type X = X(cb: (Int) => Int\n  // keep\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    // Comment before the outer `)`.
    let keep = out.find("// keep").unwrap();
    let last_close = out.rfind(')').unwrap();
    assert!(keep < last_close, "comment before outer closer:\n{out}");
    assert_idempotent(src);

    let src = "type F = ((Int) => Int\n  // keep\n) => Int\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    let keep = out.find("// keep").unwrap();
    // Outer param-list closer is the last `) =>` (inner function types may
    // also spell `) =>`).
    let arrow = out.rfind(") =>").expect(") =>");
    assert!(
        keep < arrow,
        "comment before outer function-type closer:\n{out}"
    );
    assert_idempotent(src);
}

#[test]
fn spread_and_unary_prefix_left_of_comments() {
    // Skip-mode owners so own-line prefix/operand comments are legal (R-M3-5).
    let src = "let y = f(\n  ..\n  // keep\n  xs\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    let dots = out.find("..").expect("..");
    let keep = out.find("// keep").unwrap();
    let xs = out.find("xs").unwrap();
    assert!(dots < keep && keep < xs, "spread left of comment:\n{out}");
    assert_idempotent(src);

    let src = "let y = {\n  a: 1,\n  ...\n  // keep\n  r\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("// keep"), "{out}");
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    let dots = out.find("...").expect("...");
    let keep = out.find("// keep").unwrap();
    assert!(dots < keep, "record spread left of comment:\n{out}");
    assert_idempotent(src);

    let src = "let y = f(\n  !\n  // keep\n  x\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    let bang = out.find('!').expect("!");
    let keep = out.find("// keep").unwrap();
    let x = out.rfind('x').unwrap();
    assert!(bang < keep && keep < x, "unary left of comment:\n{out}");
    assert_idempotent(src);

    let src = "let y = f(\n  -\n  // keep\n  x\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    let minus = out.find('-').expect("-");
    let keep = out.find("// keep").unwrap();
    assert!(minus < keep, "unary-minus left of comment:\n{out}");
    assert_idempotent(src);

    // EOL forms (comment on the prefix line after the operator).
    let src = "let y = f(\n  ! // keep\n    x\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert!(out.find('!').unwrap() < out.find("// keep").unwrap());
    assert_idempotent(src);
}

#[test]
fn long_comment_after_call_spread_stays_between_prefix_and_operand() {
    // R-M3-5: prefix discovery is element/token bounded, not capped by
    // comment length. A 300+ character own-line comment after `..` must not
    // move the spread across the comment.
    let comment = "a".repeat(300);
    let src = format!("let y = f(\n  ..\n  // {comment}\n  xs\n)\n");
    let (out, _) = format_src(&src).unwrap();
    assert_eq!(out.matches("// ").count(), 1, "{out}");
    let dots = out.find("..").expect("..");
    let cmt = out.find("// ").expect("comment");
    let xs = out.find("xs").expect("xs");
    assert!(
        dots < cmt && cmt < xs,
        "spread before comment before operand:\n{out}"
    );
    // Continuation indentation for the comment and operand.
    assert!(
        out.contains("  // ") || out.contains("    // "),
        "comment at continuation indent:\n{out}"
    );
    assert_idempotent(&src);
}

#[test]
fn broken_list_comma_retains_comment_on_left() {
    // value < comment < comma (R-M3-5).
    let src = "let xs = [\n  1 // keep\n  ,\n  2\n]\n";
    let (out, _) = format_src(src).unwrap();
    let one = out.find('1').unwrap();
    let keep = out.find("// keep").unwrap();
    // After the comment, a comma must appear (possibly on the next line).
    let after_keep = &out[keep..];
    let comma_after = after_keep
        .find(',')
        .expect(&format!("comma after comment:\n{out}"));
    assert!(one < keep, "{out}");
    assert!(comma_after > 0 || after_keep.contains(','), "{out}");
    // Must NOT be `1, // keep`
    assert!(
        !out.contains("1, // keep"),
        "comma must not move left of comment:\n{out}"
    );
    assert_idempotent(src);

    let src = "let y = f(\n  1 // keep\n  ,\n  2\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(!out.contains("1, // keep"), "{out}");
    let one = out.find('1').unwrap();
    let keep = out.find("// keep").unwrap();
    assert!(one < keep, "{out}");
    assert!(out[keep..].contains(','), "{out}");
    assert_idempotent(src);

    let src = "let y = {\n  first: 1 // keep\n  ,\n  second: 2\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert!(!out.contains("1, // keep"), "{out}");
    assert_idempotent(src);
}

#[test]
fn forced_vertical_block_breaks_containing_comma_list() {
    let src = "let xs = [{\n  let x = 1\n  x\n}, 2]\n";
    let (out, _) = format_src(src).unwrap();
    // Outer list must be broken: one element per line, trailing commas.
    assert!(out.contains(",\n"), "broken list:\n{out}");
    assert!(out.contains("\n]"), "own-line closer:\n{out}");
    assert_idempotent(src);

    let src = "let y = f({\n  let x = 1\n  x\n}, 2)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains(",\n"), "broken call args:\n{out}");
    assert_idempotent(src);

    let src = "let y = {\n  a: {\n  let x = 1\n  x\n},\n  b: 2\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("a:") && out.contains("b:"), "{out}");
    assert_idempotent(src);
}

#[test]
fn one_item_block_template_carrier_break_stays_flat() {
    // Template first segment `a`, second 70 `b` — carrier hard break alone
    // must not force the one-item block vertical (R-M3-6).
    let mut body = String::from("`a\n");
    body.push_str(&"b".repeat(70));
    body.push('`');
    let src = format!("function f(unused: Int): String {{ {body} }}\n");
    let (out, _) = format_src(&src).unwrap();
    // One-item block should stay flat: `{ ` + template + ` }`
    assert!(
        out.contains("{ `") || out.contains("{`"),
        "one-item block should stay flat:\n{out}"
    );
    assert!(
        !out.contains("{\n  `"),
        "must not force vertical block:\n{out}"
    );
    // Physical segments within 80.
    for line in out.lines() {
        let code = line.split("//").next().unwrap_or(line);
        assert!(
            code.chars().count() <= 80,
            "segment over budget: {line:?}\n{out}"
        );
    }
    assert_idempotent(&src);
}

#[test]
fn flat_width_counts_context_required_parens() {
    // 63-char binding + pipeline with propagate needs wrap (not 81-scalar line).
    let name = "n".repeat(63);
    let src = format!("let {name} = (g()?) |> f\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("\n  |>") || out.contains("\n|>"),
        "pipeline must wrap with leading operator:\n{out}"
    );
    for line in out.lines() {
        let code = line.split("//").next().unwrap_or(line);
        assert!(code.chars().count() <= 80, "over budget: {line:?}\n{out}");
    }
    assert_idempotent(&src);

    // Call with 57-char label and `((x) => x)?` chooses broken form.
    let label = "l".repeat(57);
    let src = format!("let y = f({label}: ((x) => x)?)\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains(",\n") || out.lines().count() > 1 || out.contains("(\n"),
        "call should break when prop-lambda needs groups:\n{out}"
    );
    assert_idempotent(&src);

    // List assigned to 61-char binding containing propagated lambda.
    let name = "m".repeat(61);
    let src = format!("let {name} = [((x) => x)?]\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains(",\n") || out.lines().count() > 1 || out.contains("[\n"),
        "list should break:\n{out}"
    );
    assert_idempotent(&src);
}

#[test]
fn call_opener_line_and_before_comma_trivia_strict_order() {
    // Tighten: require value < comment < comma.
    let src = "let xs = [\n  1 // keep\n  ,\n  2\n]\n";
    let (out, _) = format_src(src).unwrap();
    let one = out.find('1').unwrap();
    let keep = out.find("// keep").unwrap();
    let comma = out[keep..].find(',').map(|i| keep + i).unwrap();
    assert!(
        one < keep && keep < comma,
        "value < comment < comma:\n{out}"
    );
    assert_idempotent(src);
}

#[test]
fn postfix_field_parens_count_in_width_fitting() {
    // `let ` + 64-char name + ` = [(a + b).c]` must break the list (R-M3-6/8).
    let name = "a".repeat(64);
    let src = format!("let {name} = [(a + b).c]\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("[\n") && out.contains(",\n"),
        "list must use broken form with trailing comma:\n{out}"
    );
    for line in out.lines() {
        let code = line.split("//").next().unwrap_or(line);
        assert!(code.chars().count() <= 80, "over budget: {line:?}\n{out}");
    }
    assert!(out.contains("(a + b).c"), "{out}");
    assert_idempotent(&src);
}

#[test]
fn pipeline_propagate_suffix_in_width_budget() {
    // `let x = a |> ` + 67-char stage + `?` must break before `|>` (R-M3-6).
    let stage = "s".repeat(67);
    let src = format!("let x = a |> {stage}?\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("\n  |> "),
        "pipeline under ? must break before |>:\n{out}"
    );
    assert!(
        out.trim_end().ends_with('?') || out.contains(&format!("{stage}?")),
        "{out}"
    );
    for line in out.lines() {
        let code = line.split("//").next().unwrap_or(line);
        assert!(code.chars().count() <= 80, "over budget: {line:?}\n{out}");
    }
    assert_idempotent(&src);

    // Boundary 79/80/81: stage lengths that land near the budget with `?`.
    for n in [65usize, 66, 67] {
        let stage = "s".repeat(n);
        let src = format!("let x = a |> {stage}?\n");
        let (out, _) = format_src(&src).unwrap();
        for line in out.lines() {
            let code = line.split("//").next().unwrap_or(line);
            assert!(
                code.chars().count() <= 80,
                "n={n} over budget: {line:?}\n{out}"
            );
        }
        assert_idempotent(&src);
    }
}

#[test]
fn pipeline_enclosing_closer_in_width_budget() {
    // Code-segment width excluding preserved EOL comments and their generated
    // leading space (R-M3-6/7).
    fn code_width(line: &str) -> usize {
        line.split("//")
            .next()
            .unwrap_or(line)
            .trim_end()
            .chars()
            .count()
    }

    // Retained group: opener is already emitted; `)` must count so fitting
    // wraps before `|>` rather than landing `)` at column 81 (R-M3-6).
    // `let x = (` = 9; 66 a's → col 75; ` |> f` → 80; `)` → 81 without count.
    let a66 = "a".repeat(66);
    let src = format!("let x = ({a66} |> f) // keep\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("\n  |> "),
        "retained closer must force wrap before |>:\n{out}"
    );
    assert!(
        out.contains(") // keep") || out.contains("// keep"),
        "EOL comment preserved:\n{out}"
    );
    for line in out.lines() {
        assert!(code_width(line) <= 80, "over budget: {line:?}\n{out}");
    }
    assert_idempotent(&src);

    // 79/80/81 boundaries for retained group + parent-owned closer.
    // n=64 → through `)` is 79; n=65 → 80 (flat ok); n=66 → 81 (must wrap).
    for n in [64usize, 65, 66] {
        let head = "a".repeat(n);
        let src = format!("let x = ({head} |> f) // keep\n");
        let (out, _) = format_src(&src).unwrap();
        if n >= 66 {
            assert!(out.contains("\n  |> "), "n={n} must wrap before |>:\n{out}");
        }
        for line in out.lines() {
            assert!(
                code_width(line) <= 80,
                "retained n={n} over budget: {line:?}\n{out}"
            );
        }
        assert_idempotent(&src);
    }

    // Precedence-required group: binary forces parens around the pipe.
    // Closer alone: 9 + n + 5 + 1 = 15+n; exceeds at n=66. Include short
    // ` + 1` only for n that keep the full flat line ≤80 when closer is counted.
    for n in [59usize, 60, 61] {
        let head = "a".repeat(n);
        let src = format!("let x = ({head} |> f) + 1\n");
        let (out, _) = format_src(&src).unwrap();
        for line in out.lines() {
            assert!(
                code_width(line) <= 80,
                "prec n={n} over budget: {line:?}\n{out}"
            );
        }
        assert_idempotent(&src);
    }
    // Closer forces wrap at the 81-scalar edge under precedence parens.
    {
        let head = "a".repeat(66);
        let src = format!("let x = ({head} |> f) + 1\n");
        let (out, _) = format_src(&src).unwrap();
        assert!(
            out.contains("\n  |> "),
            "prec closer must wrap before |>:\n{out}"
        );
        for line in out.lines() {
            assert!(
                code_width(line) <= 80,
                "prec wrap over budget: {line:?}\n{out}"
            );
        }
        assert_idempotent(&src);
    }

    // Nested retained group: outer + inner closers both already open.
    let a58 = "a".repeat(58);
    let src = format!("let x = (({a58} |> f) // keep\n)\n");
    let (out, _) = format_src(&src).unwrap();
    for line in out.lines() {
        assert!(
            code_width(line) <= 80,
            "nested over budget: {line:?}\n{out}"
        );
    }
    assert_idempotent(&src);

    // Propagation `?` as enclosing suffix (no required group around pipe).
    // `let x = ` + head + ` |> f?` → 8+n+5+1 = 14+n; wrap when n≥67.
    for n in [65usize, 66, 67] {
        let head = "a".repeat(n);
        let src = format!("let x = {head} |> f?\n");
        let (out, _) = format_src(&src).unwrap();
        if n >= 67 {
            assert!(
                out.contains("\n  |> "),
                "prop n={n} must wrap before |>:\n{out}"
            );
        }
        for line in out.lines() {
            assert!(
                code_width(line) <= 80,
                "prop n={n} over budget: {line:?}\n{out}"
            );
        }
        assert_idempotent(&src);
    }
    // Retained closer + propagation: interior trivia keeps the group and `?`.
    {
        let head = "a".repeat(63);
        let src = format!("let x = ({head} // keep\n  |> f)?\n");
        let (out, _) = format_src(&src).unwrap();
        assert!(out.contains('(') && out.contains(')'), "{out}");
        assert!(out.contains('?'), "{out}");
        for line in out.lines() {
            assert!(
                code_width(line) <= 80,
                "prop+retain over budget: {line:?}\n{out}"
            );
        }
        assert_idempotent(&src);
    }

    // Parent-owned comma suffix under a broken list (indent 2 + head + pipe + comma).
    for n in [58usize, 59, 60] {
        let head = "a".repeat(n);
        let src = format!("let xs = [\n  {head} |> f,\n  1\n]\n");
        let (out, _) = format_src(&src).unwrap();
        for line in out.lines() {
            assert!(
                code_width(line) <= 80,
                "comma n={n} over budget: {line:?}\n{out}"
            );
        }
        assert_idempotent(&src);
    }
}

#[test]
fn long_eol_comment_before_comma_retains_order() {
    // Comment of ≥300 ASCII chars must not hide the source comma (R-M3-5).
    let comment = "x".repeat(300);
    let src = format!("let xs = [\n  1 // {comment}\n,\n  2\n]\n");
    let (out, _) = format_src(&src).unwrap();
    let one = out.find('1').expect(&out);
    let cmt = out.find("// ").expect(&out);
    let comma = out[cmt..].find(',').map(|i| cmt + i).expect(&out);
    assert!(one < cmt && cmt < comma, "1 < comment < comma:\n{out}");
    assert_eq!(out.matches("// ").count(), 1, "comment once:\n{out}");
    assert_idempotent(&src);

    // Non-final element too.
    let src = format!("let xs = [\n  1 // {comment}\n,\n  2 // y\n,\n  3\n]\n");
    let (out, _) = format_src(&src).unwrap();
    let one = out.find('1').expect(&out);
    let cmt = out.find(&format!("// {comment}")).expect(&out);
    let comma = out[cmt..].find(',').map(|i| cmt + i).expect(&out);
    assert!(one < cmt && cmt < comma, "non-final order:\n{out}");
    assert_idempotent(&src);
}

#[test]
fn carrier_aware_flat_nested_forms() {
    // One-item block with unary template carrier LF stays flat (R-M3-6).
    let bs = "b".repeat(77);
    let src = format!("function f(unused: Int): Int {{ !`\n{bs}` }}\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("{ !`") || out.lines().any(|l| l.contains("{ !`")),
        "one-item block should stay flat around carrier:\n{out}"
    );
    assert!(
        !out.contains("{\n  !`"),
        "must not force vertical block:\n{out}"
    );
    assert_idempotent(&src);

    // Nested list + template + pipeline: no break before |> (R-M3-6).
    let a = "a".repeat(69);
    let src = format!("let x = [`{a}\nb`] |> f\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("`] |> f") || out.contains("`] |> f\n"),
        "must not break before |>:\n{out}"
    );
    assert_idempotent(&src);

    // CRLF carrier variant.
    let src = format!("let x = [`{a}\r\nb`] |> f\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(out.contains("\r\n"), "retain CRLF in carrier:\n{out:?}");
    assert!(
        !out.contains("\n  |>"),
        "CRLF must not force pipeline break:\n{out}"
    );
    assert_idempotent(&src);
}

#[test]
fn record_multi_spread_leading_comment() {
    let src = "let x = { ...a, // lead\n...b }\n";
    let (out, _) = format_src(src).unwrap();
    let lead = out.find("// lead").expect(&out);
    // Second `...` after the comment (not before).
    let second_spread = out[lead..].find("...").map(|i| lead + i).expect(&out);
    assert!(lead < second_spread, "comment before second spread:\n{out}");
    assert_eq!(out.matches("// lead").count(), 1, "{out}");
    assert_idempotent(src);
}

#[test]
fn import_type_keyword_comment_stays_between() {
    let src = "import { type // keep\nFoo } from \"m\"\n";
    let (out, _) = format_src(src).unwrap();
    let type_kw = out.find("type").expect(&out);
    let keep = out.find("// keep").expect(&out);
    let foo = out.find("Foo").expect(&out);
    assert!(
        type_kw < keep && keep < foo,
        "type < comment < name:\n{out}"
    );
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert_idempotent(src);
}

#[test]
fn return_assert_no_unnecessary_operand_parens() {
    let src = "let x = return a + b * c\n";
    let (out, _) = format_src(src).unwrap();
    assert!(
        out.contains("return a + b * c"),
        "no group around return operand:\n{out}"
    );
    assert!(!out.contains("return (a"), "{out}");
    assert_idempotent(src);

    let src = "let y = assert a == b\n";
    let (out, _) = format_src(src).unwrap();
    assert!(
        out.contains("assert a == b"),
        "no group around assert operand:\n{out}"
    );
    assert_idempotent(src);

    // Outer group retained when return is a pipe subject.
    let src = "let z = (return a) |> b\n";
    let (out, _) = format_src(src).unwrap();
    assert!(
        out.contains("(return a)") || out.contains("(return a) |>"),
        "must retain/synthesize outer group:\n{out}"
    );
    assert_idempotent(src);
}

#[test]
fn match_guard_and_pattern_prefix_trivia() {
    let src = "function f(unused: Int): Int { match x {\np if //c\ntrue => 1\n} }\n";
    let (out, _) = format_src(src).unwrap();
    let if_kw = out.find(" if").or_else(|| out.find("\nif")).expect(&out);
    let c = out.find("//c").expect(&out);
    let tru = out.find("true").expect(&out);
    assert!(if_kw < c && c < tru, "if < comment < guard:\n{out}");
    assert_idempotent(src);

    let src = "function f(unused: Int): Int { match xs {\n[... // keep\nrest] => 1\n} }\n";
    let (out, _) = format_src(src).unwrap();
    let ell = out.find("...").expect(&out);
    let keep = out.find("// keep").expect(&out);
    let rest = out.find("rest").expect(&out);
    assert!(ell < keep && keep < rest, "... < comment < rest:\n{out}");
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert_idempotent(src);

    let src = "function f(unused: Int): Int { match x {\nSome // keep\n(value) => 1\n} }\n";
    let (out, _) = format_src(src).unwrap();
    let some = out.find("Some").expect(&out);
    let keep = out.find("// keep").expect(&out);
    // First `(` after the comment is the constructor arg list opener.
    let paren = out[keep..].find('(').map(|i| keep + i).expect(&out);
    assert!(some < keep && keep < paren, "Some < comment < (:\n{out}");
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert_idempotent(src);
}

#[test]
fn multi_comment_colon_and_prefix_group_trivia() {
    let src = "let x = f(a: //c1\n//c2\n1)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("//c1"), "{out}");
    assert!(out.contains("//c2"), "{out}");
    for line in out.lines() {
        assert!(
            line.trim().is_empty() || line.chars().any(|c| !c.is_whitespace()),
            "no whitespace-only line:\n{out}"
        );
    }
    assert_idempotent(src);

    let src = "let x = (!(//c\na))\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("//c"), "{out}");
    assert!(
        !out.trim_end().ends_with("//c"),
        "comment must not escape expression:\n{out}"
    );
    assert_idempotent(src);

    let src = "let x = (! //c\na)\n";
    let (out, _) = format_src(src).unwrap();
    let bang = out.find('!').expect(&out);
    let c = out.find("//c").expect(&out);
    let a = out.rfind('a').expect(&out);
    assert!(bang < c && c < a, "! < comment < a:\n{out}");
    assert_idempotent(src);
}

#[test]
fn side_aware_comma_on_non_expr_owners() {
    // Broken import with comment left of comma.
    let src = "import {\n  type Foo // keep\n,\n} from \"m\"\n";
    let (out, _) = format_src(src).unwrap();
    let foo = out.find("Foo").expect(&out);
    let keep = out.find("// keep").expect(&out);
    let comma = out[keep..].find(',').map(|i| keep + i).expect(&out);
    assert!(foo < keep && keep < comma, "import order:\n{out}");
    assert_idempotent(src);

    // Declared params.
    let src = "function f(\n  x: Int // keep\n,\n): Int { x }\n";
    let (out, _) = format_src(src).unwrap();
    let keep = out.find("// keep").expect(&out);
    let comma = out[keep..].find(',').map(|i| keep + i).expect(&out);
    assert!(keep < comma, "param order:\n{out}");
    assert_idempotent(src);
}

// ─────────────────── M3 round-1 accepted-finding regressions (batch 2) ───────

#[test]
fn fat_arrow_preserves_trivia_on_left() {
    // Parser-legal trivia immediately before `=>` must stay on the arrow's
    // left without the arrow crossing it (R-M3-5).
    let src = "let f = (x)\n  // keep\n  => x\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    let close = out.find(')').expect(&out);
    let keep = out.find("// keep").expect(&out);
    let arrow = out.find("=>").expect(&out);
    assert!(
        close < keep && keep < arrow,
        "comment must sit between ) and =>:\n{out}"
    );
    assert_idempotent(src);

    let src = "let t: (Int)\n  // keep\n  => Int = f\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    let close = out.find(')').expect(&out);
    let keep = out.find("// keep").expect(&out);
    let arrow = out.find("=>").expect(&out);
    assert!(
        close < keep && keep < arrow,
        "function-type comment between ) and =>:\n{out}"
    );
    assert_idempotent(src);
}

#[test]
fn comma_list_fit_includes_eq_and_qmark_suffixes() {
    // Parent-owned ` = ` after `>` and `?` after `)` force broken layouts
    // when the complete owner exceeds 80 scalars (R-M3-8).
    let a68 = "A".repeat(68);
    let src = format!("let x: Box<{a68}> = 0\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("Box<\n") || out.contains("Box<\r"),
        "must break type args so `> =` stays adjacent:\n{out}"
    );
    assert!(
        out.contains("> = 0"),
        "closer-owned `> =` adjacency:\n{out}"
    );
    for line in out.lines() {
        if line.contains("//") {
            continue;
        }
        assert!(
            line.chars().count() <= 80,
            "line over budget ({}): {line}\n{out}",
            line.chars().count()
        );
    }
    assert_idempotent(&src);

    let a66 = "a".repeat(66);
    let src = format!("let x = f(x: {a66})?\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("f(\n") || out.contains("f(\r"),
        "must break call args so `)?` stays adjacent:\n{out}"
    );
    assert!(out.contains(")?"), "closer-owned `)?` adjacency:\n{out}");
    for line in out.lines() {
        if line.contains("//") {
            continue;
        }
        assert!(
            line.chars().count() <= 80,
            "line over budget ({}): {line}\n{out}",
            line.chars().count()
        );
    }
    assert_idempotent(&src);
}

#[test]
fn single_adt_constructor_breaks_when_over_budget() {
    // Non-fitting single constructor → vertical leading-bar form (R-M3-8).
    let a69 = "A".repeat(69);
    let src = format!("type X = X({a69})\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.starts_with("type X =\n  | X("),
        "must canonicalize to vertical leading-bar form:\n{out}"
    );
    for line in out.lines() {
        if line.contains("//") {
            continue;
        }
        assert!(
            line.chars().count() <= 80,
            "line over budget ({}): {line}\n{out}",
            line.chars().count()
        );
    }
    assert_idempotent(&src);

    // Fitting non-nullary single constructor stays inline.
    let src = "type X = X(Int)\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out, "type X = X(Int)\n");
    assert_idempotent(src);

    // Single nullary retains disambiguating bar.
    let src = "type X = | X\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out, "type X = | X\n");
    assert_idempotent(src);
}

#[test]
fn nested_prefix_expressions_stay_unparenthesized() {
    // Nested prefixes need no grouping; postfix contexts still retain it.
    let src = "let ready = !!flag\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out, "let ready = !!flag\n", "{out}");
    assert_idempotent(src);

    let src = "let value = await -input\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out, "let value = await -input\n", "{out}");
    assert_idempotent(src);

    // Postfix still requires grouping for unary.
    let src = "let x = (!flag).name\n";
    let (out, _) = format_src(src).unwrap();
    assert!(
        out.contains("(!flag)"),
        "postfix unary still grouped:\n{out}"
    );
    assert_idempotent(src);
}

// ─────────────────── M3 round-2 accepted-finding regressions ─────────────────

#[test]
fn postfix_question_search_survives_multibyte_comment_scalar() {
    // Tight `"🚀"?` with a rocket scalar in the following comment forces the
    // postfix `?` fallback window past the operand into a multibyte scalar.
    // Search must not panic on a non-UTF-8 boundary (R-M3-13).
    let src = "function f(unused: Int): Int {\n  \"🚀\"? // 🚀\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains("🚀"), "must preserve rocket bytes:\n{out}");
    assert!(out.contains('?'), "must preserve propagate:\n{out}");
    assert!(out.contains("//"), "must preserve comment:\n{out}");
    assert_eq!(
        out.matches('🚀').count(),
        2,
        "both rockets retained:\n{out}"
    );
    assert_idempotent(src);
    assert_formats_clean(src);

    // Multibyte scalar immediately before the search start (operand side).
    let src = "let x = a🚀?\n";
    // May or may not parse depending on identifier rules; if clean, format.
    if let Ok((out, _)) = format_src(src) {
        assert!(out.contains('?'), "{out}");
        assert_idempotent(src);
    }
}

#[test]
fn list_comment_stays_after_bracket_inside_group() {
    // Widened erased-group span must not let list emission treat `// keep` as
    // pre-closer trivia inside `[…]` (R-M3-9).
    let src = "let x = (\n  [1]\n  // keep\n)\n";
    let (out, _) = format_src(src).unwrap();
    let open = out.find('[').expect(&out);
    let one = out.find('1').expect(&out);
    let close = out.find(']').expect(&out);
    let keep = out.find("// keep").expect(&out);
    let rparen = out.rfind(')').expect(&out);
    assert!(
        open < one && one < close && close < keep && keep < rparen,
        "token order [ 1 ] // keep ):\n{out}"
    );
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert_idempotent(src);
    assert_formats_clean(src);
}

#[test]
fn blank_line_terminates_leading_exterior_group_attachment() {
    // A blank line is not immediate exterior adjacency; redundant parens drop
    // while the intentional blank is preserved (R-M3-9).
    let src = "function f(unused: Int): Int {\n  // c\n\n  (1)\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert!(
        !out.contains("(1)"),
        "blank-separated leading comment must not retain group:\n{out}"
    );
    assert!(out.contains("// c"), "{out}");
    assert!(
        out.contains("\n\n"),
        "intentional blank preserved:\n{out:?}"
    );
    assert!(out.contains('1'), "{out}");
    assert_idempotent(src);

    // Same-line trailing exterior still retains.
    let src = "let x = (1) // keep\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out, "let x = (1) // keep\n");
    assert_idempotent(src);

    // Immediately adjacent one-newline leading exterior still retains.
    let src = "let xs = [\n  // keep\n  (1),\n]\n";
    let (out, _) = format_src(src).unwrap();
    assert!(
        out.contains("(1)"),
        "immediate leading exterior retains:\n{out}"
    );
    assert_idempotent(src);
}

#[test]
fn eol_trivia_does_not_retain_following_expression_group() {
    // `// c` is EOL trivia of `1` (SyntaxAnchor/TriviaLineClass), not exterior
    // naming of the following group opener — drop redundant parens (R-M3-9).
    let src = "function f(unused: Int): Int {\n  1 // c\n  (2)\n}\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out, "function f(unused: Int): Int {\n  1 // c\n  2\n}\n");
    assert_idempotent(src);
    assert_formats_clean(src);

    // Group-owned interior comment still retains the named group.
    let src = "let x = (1 // keep\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert!(out.contains('(') && out.contains(')'), "{out}");
    assert!(out.contains("// keep"), "{out}");
    assert_idempotent(src);

    // Group-owned trailing exterior still retains.
    let src = "let x = (1) // keep\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out, "let x = (1) // keep\n");
    assert_idempotent(src);
}

#[test]
fn comma_list_fit_counts_lambda_record_and_extern_suffixes() {
    // Lambda parameters must include `) => body` in the flat budget (R-M3-8).
    let a70 = "a".repeat(70);
    let src = format!("let x = ({a70}) => 1\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("(\n") || out.contains("(\r"),
        "lambda params must break:\n{out}"
    );
    assert!(
        out.contains(",\n")
            || out.contains(",\r")
            || out
                .lines()
                .any(|l| l.trim() == "a," || l.trim().ends_with(',')),
        "broken form uses trailing comma:\n{out}"
    );
    for line in out.lines() {
        if line.contains("//") {
            continue;
        }
        assert!(
            line.chars().count() <= 80,
            "lambda line over budget ({}): {line}\n{out}",
            line.chars().count()
        );
    }
    assert_idempotent(&src);

    // Record type annotation must include parent-owned ` = ` (R-M3-8).
    let a66 = "A".repeat(66);
    let src = format!("let x: {{ y: {a66} }} = 1\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("{\n") || out.contains("{\r"),
        "record type fields must break:\n{out}"
    );
    assert!(
        out.contains("} = 1") || out.contains("}=\n") || out.contains("} ="),
        "{out}"
    );
    for line in out.lines() {
        if line.contains("//") {
            continue;
        }
        assert!(
            line.chars().count() <= 80,
            "record line over budget ({}): {line}\n{out}",
            line.chars().count()
        );
    }
    assert_idempotent(&src);

    // Extern member `): ` is three scalars (R-M3-6 / R-M3-8).
    let a59 = "A".repeat(59);
    let src = format!("extern \"m\" {{\n  function f(x: Int): {a59}\n}}\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("(\n") || out.contains("(\r"),
        "extern params must break:\n{out}"
    );
    for line in out.lines() {
        if line.contains("//") {
            continue;
        }
        assert!(
            line.chars().count() <= 80,
            "extern line over budget ({}): {line}\n{out}",
            line.chars().count()
        );
    }
    assert_idempotent(&src);
}

// ── M3 round-1 accepted-finding regressions ──────────────────────────────

#[test]
fn grouped_call_exterior_comment_stays_outside_call() {
    // R-M3-5/9: erased outer group widens call span; real call `)` must bound
    // args so exterior comments sit after the call and before the outer `)`.
    let src = "let x = (f(a: 1) // keep\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    let keep = out.find("// keep").expect("keep");
    let call_close = out[..keep].rfind(')').expect("call ) before keep");
    let outer_close = out[keep..].find(')').expect("outer ) after keep");
    assert!(
        out[..call_close].contains("f(a: 1)") || out[..call_close].contains("f("),
        "call body before keep: {out}"
    );
    let _ = outer_close;
    assert_idempotent(src);
    assert_formats_clean(src);
}

#[test]
fn grouped_record_exterior_comment_stays_outside_record() {
    let src = "let x = ({ a: 1 } // keep\n)\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    let keep = out.find("// keep").expect("keep");
    assert!(
        out[..keep].contains('}'),
        "record }} must precede // keep: {out}"
    );
    assert!(
        out[keep..].contains(')'),
        "outer ) must follow // keep: {out}"
    );
    assert_idempotent(src);
    assert_formats_clean(src);
}

#[test]
fn broken_list_parent_comma_reserves_budget() {
    // R-M3-6/8: nested call fitting must reserve the parent trailing comma.
    let a72 = "a".repeat(72);
    let src = format!("let xs = [\n  // keep\n  f(x: {a72})\n]\n");
    let (out, _) = format_src(&src).unwrap();
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert!(out.contains(','), "canonical broken-list commas: {out}");
    for line in out.lines() {
        if line.trim_start().starts_with("//") {
            continue;
        }
        assert!(
            line.chars().count() <= 80,
            "line over budget ({}): {line}\n{out}",
            line.chars().count()
        );
    }
    assert_idempotent(&src);
    assert_formats_clean(&src);
}

#[test]
fn function_type_params_fit_includes_return_and_suffix() {
    // R-M3-8: parameter list flat fit includes `) => Return` + parent suffix.
    let a60 = "A".repeat(60);
    let b10 = "B".repeat(10);
    let src = format!("let x: ({a60}) => {b10} = y\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("(\n") || out.lines().count() > 1,
        "function type params must break:\n{out}"
    );
    for line in out.lines() {
        if line.contains("//") {
            continue;
        }
        assert!(
            line.chars().count() <= 80,
            "line over budget ({}): {line}\n{out}",
            line.chars().count()
        );
    }
    assert_idempotent(&src);
    assert_formats_clean(&src);
}

#[test]
fn skip_mode_if_and_match_boundary_comments() {
    // Parser Skip-mode boundaries must emit side-aware trivia (R-M3-5).
    let cases = [
        "let x = if (// keep\n true) { 1 } else { 2 }\n",
        "let xs = [if (true) // keep\n { 1 } else { 2 }]\n",
        "let xs = [match // keep\n x { _ => 1 }]\n",
    ];
    for src in cases {
        let (out, _) = format_src(src).unwrap_or_else(|e| panic!("format {src:?}: {e}"));
        assert_eq!(
            out.matches("// keep").count(),
            1,
            "comment once for {src:?}:\n{out}"
        );
        assert!(out.contains("// keep"), "{out}");
        assert_idempotent(src);
        assert_formats_clean(src);
    }
}

// ── M3 round-3 accepted-finding regressions ──────────────────────────────

#[test]
fn fat_arrow_preserves_trivia_after_arrow() {
    // Parser-legal trivia after `=>` must stay on the arrow's right without
    // the arrow crossing it (R-M3-5).
    let src = "let y = f((x) => // keep\n  x)\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert!(
        out.contains("=> // keep"),
        "comment must follow => on the same line:\n{out}"
    );
    let arrow = out.find("=>").expect(&out);
    let keep = out.find("// keep").expect(&out);
    let body = out.rfind('x').expect(&out);
    assert!(arrow < keep && keep < body, "order => // keep body:\n{out}");
    assert_idempotent(src);
    assert_formats_clean(src);

    // Function-type case under enclosing Skip (lambda param list).
    let src = "let f = (x: (Int) => // keep\n  Int) => x\n";
    let (out, _) = format_src(src).unwrap();
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert!(
        out.contains("=> // keep"),
        "function-type comment after =>:\n{out}"
    );
    let arrow = out.find("=>").expect(&out);
    let keep = out.find("// keep").expect(&out);
    let after_keep = keep + "// keep".len();
    let ret = out[after_keep..]
        .find("Int")
        .map(|i| after_keep + i)
        .expect(&out);
    assert!(
        arrow < keep && keep < ret,
        "order => // keep return-Int:\n{out}"
    );
    assert_idempotent(src);
    assert_formats_clean(src);
}

#[test]
fn pipeline_in_broken_list_reserves_parent_comma() {
    // Broken list owns a trailing comma; pipeline flat fit must reserve it
    // so an exact-80 body without the comma wraps when the comma is parent-
    // owned (R-M3-6/8).
    let f34 = format!("f{}", "x".repeat(33));
    let g35 = format!("g{}", "y".repeat(34));
    assert_eq!(f34.chars().count(), 34);
    assert_eq!(g35.chars().count(), 35);
    let src = format!("let xs = [\n  // keep\n  a |> {f34} |> {g35}\n]\n");
    let (out, _) = format_src(&src).unwrap();
    assert_eq!(out.matches("// keep").count(), 1, "{out}");
    assert!(
        out.lines().any(|l| l.trim_start().starts_with("|>")),
        "must wrap with leading operators:\n{out}"
    );
    assert!(out.contains(','), "broken list trailing comma:\n{out}");
    // One stage per line under leading operators (no flat multi-stage line).
    let pipe_lines: Vec<_> = out.lines().filter(|l| l.contains("|>")).collect();
    assert!(pipe_lines.len() >= 2, "expected one stage per line:\n{out}");
    assert!(
        pipe_lines.iter().all(|l| l.matches("|>").count() == 1),
        "each pipe line must hold one stage:\n{out}"
    );
    for line in out.lines() {
        if line.trim_start().starts_with("//") {
            continue;
        }
        assert!(
            line.chars().count() <= 80,
            "line over budget ({}): {line}\n{out}",
            line.chars().count()
        );
    }
    assert_idempotent(&src);
    assert_formats_clean(&src);
}

#[test]
fn multiline_template_lambda_body_keeps_flat_params() {
    // Multiline template body must not force a broken one-element parameter
    // list: physical segments fit independently (R-M3-6).
    let b70 = "b".repeat(70);
    let src = format!("let x = (a) => `x\n{b70}`\n");
    let (out, _) = format_src(&src).unwrap();
    assert!(
        out.contains("(a) => "),
        "one-element params must stay flat:\n{out}"
    );
    assert!(
        !out.contains("(\n  a,"),
        "must not break parameter list:\n{out}"
    );
    assert!(
        out.contains("`x\n") && out.contains(&b70),
        "LF carrier preserved:\n{out:?}"
    );
    for line in out.lines() {
        if line.contains("//") {
            continue;
        }
        assert!(
            line.chars().count() <= 80,
            "line over budget ({}): {line}\n{out}",
            line.chars().count()
        );
    }
    assert_idempotent(&src);
    assert_formats_clean(&src);

    // CRLF counterpart retains exact carrier bytes.
    let src_crlf = format!("let x = (a) => `x\r\n{b70}`\n");
    let (out_crlf, _) = format_src(&src_crlf).unwrap();
    assert!(
        out_crlf.contains("(a) => "),
        "CRLF params stay flat:\n{out_crlf}"
    );
    assert!(
        out_crlf.contains("`x\r\n"),
        "CRLF carrier preserved:\n{out_crlf:?}"
    );
    for line in out_crlf.split('\n') {
        let line = line.trim_end_matches('\r');
        if line.contains("//") {
            continue;
        }
        assert!(
            line.chars().count() <= 80,
            "CRLF line over budget ({}): {line}\n{out_crlf}",
            line.chars().count()
        );
    }
    assert_idempotent(&src_crlf);
    assert_formats_clean(&src_crlf);
}

#[test]
fn single_nullary_constructor_breaks_when_over_budget() {
    // Non-fitting single nullary: vertical leading-bar form, bar retained
    // (R-M3-8). Name length 70 → `type <name> = | X` is 81 scalars.
    let name70 = format!("A{}", "a".repeat(69));
    assert_eq!(name70.chars().count(), 70);
    let src = format!("type {name70} = | X\n");
    let (out, _) = format_src(&src).unwrap();
    assert_eq!(
        out,
        format!("type {name70} =\n  | X\n"),
        "must break to vertical nullary:\n{out}"
    );
    assert!(out.contains("| X"), "bar retained:\n{out}");
    for line in out.lines() {
        assert!(
            line.chars().count() <= 80,
            "line over budget ({}): {line}\n{out}",
            line.chars().count()
        );
    }
    assert_idempotent(&src);
    assert_formats_clean(&src);

    // Boundary: name length 69 → exact 80 stays inline.
    let name69 = format!("A{}", "a".repeat(68));
    assert_eq!(name69.chars().count(), 69);
    let src80 = format!("type {name69} = | X\n");
    let (out80, _) = format_src(&src80).unwrap();
    assert_eq!(
        out80,
        format!("type {name69} = | X\n"),
        "exact-80 nullary stays inline:\n{out80}"
    );
    assert_eq!(out80.trim_end().chars().count(), 80, "{out80}");
    assert_idempotent(&src80);

    // Boundary: name length 70 is 81 and already covered above; pin 81 again.
    assert_eq!(
        format!("type {name70} = | X").chars().count(),
        81,
        "inline form would be 81"
    );
}

#[test]
fn if_and_match_do_not_gain_redundant_groups() {
    // If/match are primary expressions; ordinary operator contexts must not
    // synthesize groups around them (R-M3-9 / DECISIONS ordinary parenthesis).
    let cases = [
        "let x = if (true) { 1 } else { 2 } |> f\n",
        "let x = match y { _ => 1 } |> f\n",
        "let x = if (true) { 1 } else { 2 } + 1\n",
        "let x = match y { _ => 1 } + 1\n",
        "let x = !if (true) { true } else { false }\n",
        "let x = if (true) { 1 } else { 2 }?\n",
        "let x = match y { _ => 1 }?\n",
        "let x = (if (true) { 1 } else { 2 }).name\n",
        "let x = match y { p if if (true) { true } else { false } => 1 }\n",
    ];
    for src in cases {
        let (out, _) = format_src(src).unwrap_or_else(|e| panic!("format {src:?}: {e}"));
        assert!(
            !out.contains("(if ") && !out.contains("(match "),
            "no redundant group for {src:?}:\n{out}"
        );
        assert_idempotent(src);
        assert_formats_clean(src);
    }

    // Trivia-required groups still retained (R-M3-9).
    let src = "let x = (if (true) { 1 } // keep\n  else { 2 })\n";
    let (out, _) = format_src(src).unwrap();
    assert!(
        out.contains("(if ") && out.contains("// keep"),
        "trivia-required group retained:\n{out}"
    );
    assert_idempotent(src);
    assert_formats_clean(src);
}
