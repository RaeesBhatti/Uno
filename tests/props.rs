//! Property tests for the frontend's structural invariants (PLAN.md: test
//! infrastructure adopted ahead of M2; DECISIONS.md dev-dependency ruling).
//!
//! These pin the claims the unit tests can only sample:
//! - the lexer never panics on ANY input and always terminates with Eof;
//! - every span is well-formed and char-boundary-aligned (the precondition
//!   `diag::safe_slice` defends against must never actually occur);
//! - the diagnostic renderer never panics, emits O(window) bytes, and lets
//!   no invisible character through the echo — even for adversarial spans.

use ono::diag::{Code, Diagnostic, FileId, SourceFile, Span};
use ono::lexer;
use proptest::prelude::*;

proptest! {
    #[test]
    fn lexer_never_panics_and_spans_are_well_formed(src in any::<String>()) {
        let file = SourceFile::new(FileId(0), "prop.ono".into(), src);
        let out = lexer::lex(&file);

        let last = out.tokens.last().expect("token stream is never empty");
        prop_assert!(matches!(last.kind, ono::token::TokenKind::Eof));

        let mut prev_start = 0u32;
        for t in &out.tokens {
            prop_assert!(t.span.start <= t.span.end);
            prop_assert!((t.span.end as usize) <= file.text.len());
            prop_assert!(file.text.is_char_boundary(t.span.start as usize));
            prop_assert!(file.text.is_char_boundary(t.span.end as usize));
            // Tokens appear in source order (Newline suppression deletes
            // tokens but never reorders them).
            prop_assert!(t.span.start >= prev_start);
            prev_start = t.span.start;
        }
        for d in &out.diagnostics {
            prop_assert!(d.span.start <= d.span.end);
            prop_assert!((d.span.end as usize) <= file.text.len());
        }
    }

    #[test]
    fn rendering_lexer_diagnostics_is_clean_and_bounded(src in any::<String>()) {
        let file = SourceFile::new(FileId(0), "prop.ono".into(), src);
        for d in &lexer::lex(&file).diagnostics {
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
        let file = SourceFile::new(FileId(0), "prop.ono".into(), src);
        let max = file.text.len() as u32;
        let (start, end) = (start.min(max), end.min(max));
        let d = Diagnostic {
            code: Code::E0001,
            span: Span { file: FileId(0), start: start.min(end), end: start.max(end) },
            message: "prop".into(),
            hint: None,
        };
        check_rendered(&file, &d)?;
    }
}

/// Shared render assertions: no panic (implicit), O(window) size, and no
/// invisible character in the echo beyond the documented `\n`/`\t` carve-outs.
fn check_rendered(file: &SourceFile, d: &Diagnostic) -> Result<(), TestCaseError> {
    let r = file.render(d);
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
