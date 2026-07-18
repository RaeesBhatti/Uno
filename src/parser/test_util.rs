//! Shared parser test helpers.

use super::{Abort, ParseOutput, Parser, describe_kind, parse};
use crate::ast::{
    Decl, Expr, ExprKind, LetDecl, LetLhs, Pattern, TypeAbstractDecl, TypeAdtDecl, TypeExpr,
    TypeExprKind,
};
use crate::diag::{Diagnostic, FileId, SourceFile, SourceFileInput};
use crate::lexer::lex;
use crate::token::TokenKind;

/// After a successful fragment parse, the cursor must sit at Eof (modulo
/// trailing Newlines). Ambient mode at fragment top level is Keep, so
/// Newlines are visible to `peek` and must be skipped explicitly.
///
/// Without this check, helpers like `expr_of("a b")` silently accept a
/// prefix parse of `a` — a green-on-prefix hole that defeats the suite as a
/// regression net (law 10).
fn assert_fragment_consumed(p: &mut Parser<'_>, src: &str) {
    while matches!(p.peek().kind, TokenKind::Newline) {
        p.bump();
    }
    let next = p.peek();
    if !matches!(next.kind, TokenKind::Eof) {
        panic!(
            "fragment parse of {src:?} left input unconsumed starting at {}",
            describe_kind(&next.kind)
        );
    }
}

pub(crate) fn parse_src(src: &str) -> ParseOutput {
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "test.ono".into(),
        text: src.into(),
    })
    .expect("small test source");
    let lexed = lex(&file);
    assert!(
        lexed.diagnostics().is_empty(),
        "lex diagnostics: {:?}",
        lexed.diagnostics()
    );
    parse(&file, lexed).expect("parse input must be clean and origin-matched")
}

pub(crate) fn type_abstract(out: &ParseOutput) -> &TypeAbstractDecl {
    assert!(
        out.diagnostics().is_empty(),
        "unexpected diagnostics: {:?}",
        out.diagnostics()
    );
    assert_eq!(out.module().decls.len(), 1);
    match &out.module().decls[0] {
        Decl::TypeAbstract(t) => t,
        other => panic!("expected TypeAbstract, got {other:?}"),
    }
}

pub(crate) fn type_adt(out: &ParseOutput) -> &TypeAdtDecl {
    assert!(
        out.diagnostics().is_empty(),
        "unexpected diagnostics: {:?}",
        out.diagnostics()
    );
    assert_eq!(out.module().decls.len(), 1);
    match &out.module().decls[0] {
        Decl::TypeAdt(t) => t,
        other => panic!("expected TypeAdt, got {other:?}"),
    }
}

pub(crate) fn named_ty<'a>(te: &'a TypeExpr, name: &str) -> &'a TypeExpr {
    match &te.kind {
        TypeExprKind::Named { name: n, .. } => {
            assert_eq!(n.name, name);
            te
        }
        other => panic!("expected Named({name}), got {other:?}"),
    }
}

pub(crate) fn let_decl_of(out: &ParseOutput) -> &LetDecl {
    assert!(
        out.diagnostics().is_empty(),
        "unexpected diagnostics: {:?}",
        out.diagnostics()
    );
    assert_eq!(out.module().decls.len(), 1);
    match &out.module().decls[0] {
        Decl::Let(l) => l,
        other => panic!("expected Let, got {other:?}"),
    }
}

/// Build a Parser over a lexed fragment and call `.pattern()`.
pub(crate) fn parse_pattern(src: &str) -> Result<Pattern, Vec<Diagnostic>> {
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "test.ono".into(),
        text: src.into(),
    })
    .expect("small test source");
    let lexed = lex(&file);
    assert!(
        lexed.diagnostics().is_empty(),
        "lex diagnostics: {:?}",
        lexed.diagnostics()
    );
    let mut p = Parser::new(&file, lexed);
    match p.pattern() {
        Ok(pat) => {
            assert!(
                p.diags.is_empty(),
                "unexpected diagnostics on Ok path: {:?}",
                p.diags
            );
            assert_fragment_consumed(&mut p, src);
            Ok(pat)
        }
        Err(Abort) => Err(p.diags),
    }
}

pub(crate) fn pattern_of(src: &str) -> Pattern {
    match parse_pattern(src) {
        Ok(pat) => pat,
        Err(diags) => panic!("pattern({src:?}) failed: {diags:?}"),
    }
}

pub(crate) fn parse_let_lhs(src: &str) -> Result<LetLhs, Vec<Diagnostic>> {
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "test.ono".into(),
        text: src.into(),
    })
    .expect("small test source");
    let lexed = lex(&file);
    assert!(
        lexed.diagnostics().is_empty(),
        "lex diagnostics: {:?}",
        lexed.diagnostics()
    );
    let mut p = Parser::new(&file, lexed);
    match p.let_lhs() {
        Ok(lhs) => {
            assert!(
                p.diags.is_empty(),
                "unexpected diagnostics on Ok path: {:?}",
                p.diags
            );
            assert_fragment_consumed(&mut p, src);
            Ok(lhs)
        }
        Err(Abort) => Err(p.diags),
    }
}

/// Build a Parser over a lexed fragment and call `.expr()`.
pub(crate) fn parse_expr(src: &str) -> Result<Expr, Vec<Diagnostic>> {
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "test.ono".into(),
        text: src.into(),
    })
    .expect("small test source");
    let lexed = lex(&file);
    assert!(
        lexed.diagnostics().is_empty(),
        "lex diagnostics: {:?}",
        lexed.diagnostics()
    );
    let mut p = Parser::new(&file, lexed);
    match p.expr() {
        Ok(e) => {
            assert!(
                p.diags.is_empty(),
                "unexpected diagnostics on Ok path: {:?}",
                p.diags
            );
            assert_fragment_consumed(&mut p, src);
            Ok(e)
        }
        Err(Abort) => Err(p.diags),
    }
}

pub(crate) fn expr_of(src: &str) -> Expr {
    match parse_expr(src) {
        Ok(e) => e,
        Err(diags) => panic!("expr({src:?}) failed: {diags:?}"),
    }
}

pub(crate) fn expr_err(src: &str) -> Vec<Diagnostic> {
    match parse_expr(src) {
        Ok(e) => panic!("expr({src:?}) unexpectedly succeeded: {e:?}"),
        Err(diags) => diags,
    }
}

pub(crate) fn assert_var(e: &Expr, name: &str) {
    match &e.kind {
        ExprKind::Var(n) => assert_eq!(n, name),
        other => panic!("expected Var({name}), got {other:?}"),
    }
}

pub(crate) fn assert_int(e: &Expr, n: i64) {
    match &e.kind {
        ExprKind::Int(v) => assert_eq!(*v, n),
        other => panic!("expected Int({n}), got {other:?}"),
    }
}

/// Like `parse_expr` but keeps report-and-continue diagnostics (E0018).
pub(crate) fn parse_expr_with_diags(src: &str) -> (Option<Expr>, Vec<Diagnostic>) {
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "test.ono".into(),
        text: src.into(),
    })
    .expect("small test source");
    let lexed = lex(&file);
    assert!(
        lexed.diagnostics().is_empty(),
        "lex diagnostics: {:?}",
        lexed.diagnostics()
    );
    let mut p = Parser::new(&file, lexed);
    match p.expr() {
        Ok(e) => {
            // Only enforce full consumption on the diagnostic-free Ok path.
            // With non-empty diags (E0018 report-and-continue, E0011 block-item
            // recovery, etc.) the cursor placement after recovery is part of
            // the recovery strategy, not a silent-prefix hole: the suite already
            // knows the parse was imperfect via the diagnostics. Asserting Eof
            // there would pin recovery cursor details rather than close the
            // green-on-prefix gap this helper exists to seal.
            if p.diags.is_empty() {
                assert_fragment_consumed(&mut p, src);
            }
            (Some(e), p.diags)
        }
        Err(Abort) => (None, p.diags),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    #[should_panic(expected = "left input unconsumed")]
    fn expr_of_rejects_unconsumed_trailing_tokens() {
        let _ = expr_of("a b");
    }

    #[test]
    #[should_panic(expected = "left input unconsumed")]
    fn pattern_of_rejects_unconsumed_trailing_tokens() {
        let _ = pattern_of("x y");
    }

    #[test]
    #[should_panic(expected = "left input unconsumed")]
    fn parse_let_lhs_rejects_unconsumed_trailing_tokens() {
        let _ = parse_let_lhs("x y").expect("name lhs should parse as a prefix");
    }
}
