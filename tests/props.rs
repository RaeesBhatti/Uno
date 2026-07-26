//! Property tests for the frontend's structural invariants (PLAN.md: test
//! infrastructure adopted ahead of M2; DECISIONS.md dev-dependency ruling).
//!
//! These pin the claims the unit tests can only sample:
//! - the lexer never panics on ANY input and always terminates with Eof;
//! - every span is well-formed and char-boundary-aligned (the precondition
//!   `diag::safe_slice` defends against must never actually occur);
//! - the diagnostic renderer never panics, emits O(window) bytes, and lets
//!   no invisible character through the echo — even for adversarial spans;
//! - the full gated pipeline (lex; if clean, parse) never panics;
//! - parse diagnostics always lie within the file;
//! - deep nesting past the R-M2-18 limit yields E0024 without crashing.

use ono::diag::{Code, Diagnostic, FileId, SourceFile, Span};
use ono::lexer;
use ono::parser;
use proptest::prelude::*;

/// Stack size for pipeline property cases. Parser frames at depth 500 exceed
/// the default ~2 MiB test-thread stack (same rationale as `src/main.rs`).
const BIG_STACK: usize = 64 * 1024 * 1024;

/// Run `f` on a thread with a large stack; panics propagate to the caller.
fn on_big_stack<F, R>(name: &str, f: F) -> R
where
    F: FnOnce() -> R + Send + 'static,
    R: Send + 'static,
{
    std::thread::Builder::new()
        .name(name.into())
        .stack_size(BIG_STACK)
        .spawn(f)
        .unwrap_or_else(|e| panic!("failed to spawn {name} thread: {e}"))
        .join()
        .unwrap_or_else(|e| std::panic::resume_unwind(e))
}

/// Phase gate R-M2-21: lex first; only lex-clean streams are parsed.
fn pipeline(text: String) -> (SourceFile, Vec<Diagnostic>) {
    let file = SourceFile::new(ono::diag::SourceFileInput {
        id: FileId(0),
        name: "prop.ono".into(),
        text: text,
    })
    .expect("generated source must fit");
    let lexed = lexer::lex(&file);
    if !lexed.diagnostics().is_empty() {
        return (file, lexed.diagnostics().to_vec());
    }
    let parsed = parser::parse(&file, lexed).expect("parse input must be clean and origin-matched");
    (file, parsed.diagnostics().to_vec())
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(256))]

    #[test]
    fn lexer_never_panics_and_spans_are_well_formed(src in any::<String>()) {
        let file = SourceFile::new(ono::diag::SourceFileInput { id: FileId(0), name: "prop.ono".into(), text: src })
            .expect("generated source must fit");
        let out = lexer::lex(&file);

        let last = out.tokens().last().expect("token stream is never empty");
        prop_assert!(matches!(last.kind, ono::token::TokenKind::Eof));

        let mut prev_start = 0u32;
        for t in out.tokens() {
            prop_assert!(t.span.start <= t.span.end);
            prop_assert!((t.span.end as usize) <= file.text().len());
            prop_assert!(file.text().is_char_boundary(t.span.start as usize));
            prop_assert!(file.text().is_char_boundary(t.span.end as usize));
            // Tokens appear in source order (Newline suppression deletes
            // tokens but never reorders them).
            prop_assert!(t.span.start >= prev_start);
            prev_start = t.span.start;
        }
        for d in out.diagnostics() {
            prop_assert!(d.span.start <= d.span.end);
            prop_assert!((d.span.end as usize) <= file.text().len());
        }
    }

    #[test]
    fn rendering_lexer_diagnostics_is_clean_and_bounded(src in any::<String>()) {
        let file = SourceFile::new(ono::diag::SourceFileInput { id: FileId(0), name: "prop.ono".into(), text: src })
            .expect("generated source must fit");
        for d in lexer::lex(&file).diagnostics() {
            check_rendered(&file, d)?;
        }
    }

    #[test]
    fn renderer_survives_adversarial_spans(
        src in any::<String>(),
        start in any::<u32>(),
        end in any::<u32>(),
    ) {
        // The renderer is documented as defensive against spans that are
        // NOT boundary-aligned (diag.rs module header) — feed it arbitrary
        // offsets, clamped only enough to satisfy start <= end.
        let file = SourceFile::new(ono::diag::SourceFileInput { id: FileId(0), name: "prop.ono".into(), text: src })
            .expect("generated source must fit");
        let max = file.text().len() as u32;
        let (start, end) = (start.min(max), end.min(max));
        let d = Diagnostic {
            code: Code::E0001,
            span: Span { file: FileId(0), start: start.min(end), end: start.max(end) },
            message: "prop".into(),
            hint: None,
        };
        check_rendered(&file, &d)?;
    }

    /// (a) Full gated pipeline over arbitrary strings never panics and
    /// terminates. Each case runs on a big-stack thread (R-M2-18 frames).
    #[test]
    fn pipeline_never_panics(src in any::<String>()) {
        let src_for_thread = src.clone();
        let result = on_big_stack("prop-pipeline", move || {
            let (_file, diags) = pipeline(src_for_thread);
            diags.len()
        });
        // Just proving termination: result is a finite diagnostic count.
        let _ = result;
    }

    /// (b) Parse diagnostics' spans always lie within the file.
    #[test]
    fn parse_diagnostics_spans_within_file(src in any::<String>()) {
        let src_for_thread = src.clone();
        let (len, span_checks) = on_big_stack("prop-spans", move || {
            let (file, diags) = pipeline(src_for_thread);
            let checks: Vec<(u32, u32, FileId)> = diags
                .iter()
                .map(|d| (d.span.start, d.span.end, d.span.file))
                .collect();
            (file.text().len(), checks)
        });
        for (start, end, file_id) in span_checks {
            prop_assert!(start <= end, "span start {start} > end {end}");
            prop_assert!(
                (end as usize) <= len,
                "span end {end} exceeds text len {len}"
            );
            prop_assert_eq!(file_id, FileId(0), "file id must match the input file");
        }
    }
}

/// Shared render assertions: no panic (implicit), O(window) size, and no
/// invisible character in the echo beyond the documented `\n`/`\t` carve-outs.
fn check_rendered(file: &SourceFile, d: &Diagnostic) -> Result<(), TestCaseError> {
    let r = file.render(d);
    let mut location_parts = r
        .lines()
        .nth(1)
        .expect("diagnostic location line")
        .rsplit(':');
    let column: u64 = location_parts
        .next()
        .expect("diagnostic column")
        .parse()
        .expect("numeric diagnostic column");
    let line: u64 = location_parts
        .next()
        .expect("diagnostic line")
        .parse()
        .expect("numeric diagnostic line");
    prop_assert!(line > 0, "diagnostic rendered line 0: {r}");
    prop_assert!(column > 0, "diagnostic rendered column 0: {r}");
    // O(window) guarantee: generous fixed bound, still catastrophically
    // smaller than an O(line) or O(span) echo of a large input.
    prop_assert!(r.len() < 4_000, "rendered {} bytes", r.len());
    for c in r.chars() {
        prop_assert!(
            c == '\n' || c == '\t' || !c.is_control(),
            "control character U+{:04X} reached the rendered output",
            c as u32
        );
    }
    Ok(())
}

// ── (c) deep-nesting generators in DECLARATION position ─────────────────

/// Build past the R-M2-18 limit (500). 600 matches the unit-test depth and
/// stays well under the 10k corpus fixtures.
const DEEP: usize = 600;

#[test]
fn deep_nesting_expression_yields_e0024() {
    on_big_stack("deep-expr", || {
        // Expression families: parens, brackets, and list-of nesting.
        for (label, open, close) in [("parens", "(", ")"), ("brackets", "[", "]")] {
            let src = format!("let x = {}1{}", open.repeat(DEEP), close.repeat(DEEP));
            let (_file, diags) = pipeline(src);
            assert!(
                diags.iter().any(|d| d.code == Code::E0024),
                "expression deep nesting ({label}) must yield E0024, got {diags:?}"
            );
        }
        // list-of: each level is `[<inner>, 0]` so shape differs from pure brackets.
        {
            let mut src = String::from("let x = ");
            for _ in 0..DEEP {
                src.push('[');
            }
            src.push('1');
            for _ in 0..DEEP {
                src.push_str(", 0]");
            }
            let (_file, diags) = pipeline(src);
            assert!(
                diags.iter().any(|d| d.code == Code::E0024),
                "expression deep nesting (lists) must yield E0024, got {diags:?}"
            );
        }
        // Record braces in expression position: `{ x: ` nest via field values.
        let mut src = String::from("let x = ");
        for _ in 0..DEEP {
            src.push_str("{ a: ");
        }
        src.push('1');
        for _ in 0..DEEP {
            src.push('}');
        }
        src.push('\n');
        let (_file, diags) = pipeline(src);
        assert!(
            diags.iter().any(|d| d.code == Code::E0024),
            "expression deep record nesting must yield E0024, got {diags:?}"
        );
    });
}

#[test]
fn deep_nesting_type_yields_e0024() {
    on_big_stack("deep-type", || {
        // Nested List<…>
        let mut src = String::from("let x: ");
        for _ in 0..DEEP {
            src.push_str("List<");
        }
        src.push_str("Int");
        for _ in 0..DEEP {
            src.push('>');
        }
        src.push_str(" = y\n");
        let (_file, diags) = pipeline(src);
        assert!(
            diags.iter().any(|d| d.code == Code::E0024),
            "type deep List nesting must yield E0024, got {diags:?}"
        );

        // Nested record-type braces: `{ a: { a: … } }`
        let mut src = String::from("let x: ");
        for _ in 0..DEEP {
            src.push_str("{ a: ");
        }
        src.push_str("Int");
        for _ in 0..DEEP {
            src.push('}');
        }
        src.push_str(" = y\n");
        let (_file, diags) = pipeline(src);
        assert!(
            diags.iter().any(|d| d.code == Code::E0024),
            "type deep record nesting must yield E0024, got {diags:?}"
        );
    });
}

#[test]
fn deep_nesting_pattern_yields_e0024() {
    on_big_stack("deep-pat", || {
        // Nested Some(
        let src = format!(
            "let y = match x {{ {}1{} => 0, _ => 1 }}\n",
            "Some(".repeat(DEEP),
            ")".repeat(DEEP)
        );
        let (_file, diags) = pipeline(src);
        assert!(
            diags.iter().any(|d| d.code == Code::E0024),
            "pattern deep Some nesting must yield E0024, got {diags:?}"
        );

        // Nested list patterns
        let src = format!(
            "let y = match x {{ {}1{} => 0, _ => 1 }}\n",
            "[".repeat(DEEP),
            "]".repeat(DEEP)
        );
        let (_file, diags) = pipeline(src);
        assert!(
            diags.iter().any(|d| d.code == Code::E0024),
            "pattern deep list nesting must yield E0024, got {diags:?}"
        );

        // Nested record patterns: `{ a: { a: … } }`
        let mut src = String::from("let y = match x { ");
        for _ in 0..DEEP {
            src.push_str("{ a: ");
        }
        src.push('_');
        for _ in 0..DEEP {
            src.push('}');
        }
        src.push_str(" => 0, _ => 1 }\n");
        let (_file, diags) = pipeline(src);
        assert!(
            diags.iter().any(|d| d.code == Code::E0024),
            "pattern deep record nesting must yield E0024, got {diags:?}"
        );
    });
}

/// else-if chains recurse through `if_expr` and must share the R-M2-18
/// depth counter (otherwise a long chain overflows the stack).
#[test]
fn deep_else_if_chain_yields_e0024() {
    on_big_stack("deep-else-if", || {
        // Shallow chain must stay diagnostic-free.
        let mut shallow = String::from("function f(unused: Int): Int {
  unused
\n  let v = if (a) { 1 }");
        for _ in 0..100 {
            shallow.push_str(" else if (a) { 1 }");
        }
        shallow.push_str(" else { 2 }\n  v\n}\n");
        let (_file, diags) = pipeline(shallow);
        assert!(
            diags.is_empty(),
            "100-long else-if chain must be clean, got {diags:?}"
        );

        // Past the limit → E0024, no abort.
        let mut deep = String::from("function f(unused: Int): Int {
  unused
\n  let v = if (a) { 1 }");
        for _ in 0..DEEP {
            deep.push_str(" else if (a) { 1 }");
        }
        deep.push_str(" else { 2 }\n  v\n}\n");
        let (_file, diags) = pipeline(deep);
        assert!(
            diags.iter().any(|d| d.code == Code::E0024),
            "deep else-if chain must yield E0024, got {diags:?}"
        );
    });
}

/// Postfix field chains are built iteratively; each link must count against
/// the R-M2-18 limit so Drop of left-nested AST boxes cannot overflow.
#[test]
fn deep_postfix_field_chain_yields_e0024() {
    on_big_stack("deep-field-chain", || {
        // Shallow chain must stay diagnostic-free.
        let shallow = format!("let x = a{}\n", ".b".repeat(100));
        let (_file, diags) = pipeline(shallow);
        assert!(
            diags.is_empty(),
            "100-link field chain must be clean, got {diags:?}"
        );

        // Past the limit → E0024, no abort.
        let deep = format!("let x = a{}\n", ".b".repeat(DEEP));
        let (_file, diags) = pipeline(deep);
        assert!(
            diags.iter().any(|d| d.code == Code::E0024),
            "deep field chain must yield E0024, got {diags:?}"
        );
    });
}

/// Infix Binary / Pipe chains are built iteratively; each lhs-nesting link
/// must count against the R-M2-18 limit so Drop of left-nested AST boxes
/// cannot overflow (same hazard as postfix field chains).
#[test]
fn deep_infix_chain_yields_e0024() {
    on_big_stack("deep-infix-chain", || {
        // Shallow binary chain must stay diagnostic-free.
        let shallow = format!("let x = 1{}\n", " + 1".repeat(100));
        let (_file, diags) = pipeline(shallow);
        assert!(
            diags.is_empty(),
            "100-link infix chain must be clean, got {diags:?}"
        );

        // Past the limit → E0024, no abort.
        let deep = format!("let x = 1{}\n", " + 1".repeat(DEEP));
        let (_file, diags) = pipeline(deep);
        assert!(
            diags.iter().any(|d| d.code == Code::E0024),
            "deep infix chain must yield E0024, got {diags:?}"
        );

        // Pipe variant: plain function name is a valid stage (R-M2-6).
        let shallow_pipe = format!("let x = a{}\n", " |> f".repeat(100));
        let (_file, diags) = pipeline(shallow_pipe);
        assert!(
            diags.is_empty(),
            "100-link pipe chain must be clean, got {diags:?}"
        );

        let deep_pipe = format!("let x = a{}\n", " |> f".repeat(DEEP));
        let (_file, diags) = pipeline(deep_pipe);
        assert!(
            diags.iter().any(|d| d.code == Code::E0024),
            "deep pipe chain must yield E0024, got {diags:?}"
        );
    });
}
