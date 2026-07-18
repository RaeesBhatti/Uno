//! The committed §17 fixture must lex and parse with zero diagnostics under
//! `cargo test`, not just via the manual CLI run (PLAN.md item 5; CLAUDE.md
//! law 10).

use ono::diag::{FileId, SourceFile};
use ono::lexer;
use ono::parser;
use ono::token::TokenKind;

fn fixture() -> SourceFile {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/spec17.ono");
    let text = std::fs::read_to_string(path).expect("committed fixture must exist");
    SourceFile::new(ono::diag::SourceFileInput {
        id: FileId(0),
        name: "spec17.ono".into(),
        text: text,
    })
    .expect("fixture source must fit")
}

#[test]
fn spec17_program_lexes_with_zero_diagnostics() {
    let file = fixture();
    let out = lexer::lex(&file);
    if !out.diagnostics().is_empty() {
        let rendered: String = out.diagnostics().iter().map(|d| file.render(d)).collect();
        panic!("§17 fixture produced diagnostics:\n{rendered}");
    }
    // Sanity: the fixture is the real program, not an empty file.
    assert!(out.tokens().len() > 100);
    assert!(matches!(out.tokens().last().unwrap().kind, TokenKind::Eof));

    // M2: also parse clean (phase gate R-M2-21 — lex is already clean).
    let parsed = parser::parse(&file, out).expect("lex-clean fixture must parse");
    if !parsed.diagnostics().is_empty() {
        let rendered: String = parsed
            .diagnostics()
            .iter()
            .map(|d| file.render(d))
            .collect();
        panic!("§17 fixture produced parse diagnostics:\n{rendered}");
    }
}

#[test]
fn spec17_wrapped_pipeline_stages_joined() {
    // ono-spec.md:1441-1444 — `let names = users` followed by three
    // leading-|> stages: the suppression pass must have joined them (no
    // Newline token directly before any PipeGt).
    let out = lexer::lex(&fixture());
    let kinds: Vec<&TokenKind> = out.tokens().iter().map(|t| &t.kind).collect();
    let pipe_count = kinds
        .iter()
        .filter(|k| matches!(k, TokenKind::PipeGt))
        .count();
    assert!(pipe_count >= 5, "the §17 program pipes at least 5 times");
    for w in kinds.windows(2) {
        assert!(
            !(matches!(w[0], TokenKind::Newline) && matches!(w[1], TokenKind::PipeGt)),
            "a Newline survived directly before a |>"
        );
    }
}

#[test]
fn spec17_newline_before_record_open_survives() {
    // ono-spec.md:1433 — `decode.shape(of: Row, fields: {` ends a line;
    // `name` is not a continuation token, so the Newline after `{` must
    // SURVIVE the suppression pass (the parser skips it per the newline
    // contract in DECISIONS.md — but the lexer must not delete it).
    let out = lexer::lex(&fixture());
    let mut found = false;
    for w in out.tokens().windows(2) {
        if matches!(w[0].kind, TokenKind::LBrace) && matches!(w[1].kind, TokenKind::Newline) {
            found = true;
        }
    }
    assert!(found, "expected a Newline token surviving after a `{{`");
}
