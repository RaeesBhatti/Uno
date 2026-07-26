//! Pattern parsing.

use super::{NewlineMode, PResult, Parser, describe_kind, slice_source};
use crate::ast::{
    CtorPattern, CtorPatternArg, LetLhs, ListPattern, ListRest, Pattern, PatternKind, PatternLit,
    RecordFieldPattern, RecordPattern,
};
use crate::diag::{Code, Span};
use crate::token::TokenKind;

impl<'a> Parser<'a> {
    // ─────────────────────────── patterns ───────────────────────────

    // ─────────────────────────── patterns ───────────────────────────

    /// Recursive entry point for pattern syntax (§4.5). Wrapped in
    /// `with_depth` — the ONE shared nesting counter (R-M2-18), same shape
    /// as `type_expr`.
    ///
    /// Or-patterns are outermost (R-OR-PATTERN / Rust-style):  
    /// `pattern = as_pattern ('|' as_pattern)+` when `|` is present.
    /// `as` binds tighter than `|`, so `"a" | "b" as x` is `"a" | ("b" as x)`.
    pub(crate) fn pattern(&mut self) -> PResult<Pattern> {
        let span = self.peek().span;
        self.with_depth(span, |p| p.pattern_or())
    }

    /// Top-level pattern form: one or more `as`-patterns separated by `|`.
    /// Single `|` only — `||` is the expression operator and is not consumed.
    fn pattern_or(&mut self) -> PResult<Pattern> {
        let first = self.pattern_as()?;
        if !matches!(self.peek().kind, TokenKind::Pipe) {
            return Ok(first);
        }
        let mut alts = vec![first];
        while self.eat(&TokenKind::Pipe) {
            alts.push(self.pattern_as()?);
        }
        let span = Span {
            file: alts[0].span.file,
            start: alts[0].span.start,
            end: alts.last().map(|a| a.span.end).unwrap_or(alts[0].span.end),
        };
        Ok(Pattern {
            span,
            kind: PatternKind::Or(alts),
        })
    }

    /// Primary pattern plus a single optional `as name` suffix (§4.5).
    /// UpperIdent is handled here (mirroring `type_expr_inner`'s Named arm)
    /// so deep ctor nesting has the same frame depth as deep type nesting.
    fn pattern_as(&mut self) -> PResult<Pattern> {
        let primary = match &self.peek().kind {
            TokenKind::UpperIdent(_) => {
                let ctor_name = self.expect_upper("as a constructor pattern")?;
                let (args, end) = if matches!(self.peek().kind, TokenKind::LParen) {
                    self.ctor_pattern_args(ctor_name.span)?
                } else {
                    (Vec::new(), ctor_name.span.end)
                };
                let span = Span {
                    file: ctor_name.span.file,
                    start: ctor_name.span.start,
                    end,
                };
                Pattern {
                    span,
                    kind: PatternKind::Ctor(CtorPattern {
                        span,
                        ctor: ctor_name,
                        args,
                    }),
                }
            }
            _ => self.pattern_primary_rest()?,
        };

        if !matches!(self.peek().kind, TokenKind::As) {
            return Ok(primary);
        }
        self.bump(); // `as`
        let name = self.expect_lower("after `as` in a pattern")?;
        let span = Span {
            file: primary.span.file,
            start: primary.span.start,
            end: name.span.end,
        };
        Ok(Pattern {
            span,
            kind: PatternKind::As {
                inner: Box::new(primary),
                name,
            },
        })
    }

    /// Non-constructor primary forms (leaf / record / list / errors).
    fn pattern_primary_rest(&mut self) -> PResult<Pattern> {
        match &self.peek().kind {
            TokenKind::Underscore => {
                let tok = self.bump();
                Ok(Pattern {
                    span: tok.span,
                    kind: PatternKind::Wildcard,
                })
            }
            TokenKind::LowerIdent(name) => {
                // Binding: casing enforced by LowerIdent construction site
                // (ast.rs — bare String only where the node span IS the name).
                let name = name.clone();
                let span = self.peek().span;
                self.bump();
                Ok(Pattern {
                    span,
                    kind: PatternKind::Binding(name),
                })
            }
            TokenKind::Int(n) => {
                let n = *n;
                let span = self.peek().span;
                self.bump();
                Ok(Pattern {
                    span,
                    kind: PatternKind::Literal(PatternLit::Int(n)),
                })
            }
            TokenKind::Str(s) => {
                let s = s.clone();
                let span = self.peek().span;
                self.bump();
                Ok(Pattern {
                    span,
                    kind: PatternKind::Literal(PatternLit::Str(s)),
                })
            }
            TokenKind::True => {
                let tok = self.bump();
                Ok(Pattern {
                    span: tok.span,
                    kind: PatternKind::Literal(PatternLit::Bool(true)),
                })
            }
            TokenKind::False => {
                let tok = self.bump();
                Ok(Pattern {
                    span: tok.span,
                    kind: PatternKind::Literal(PatternLit::Bool(false)),
                })
            }
            TokenKind::Void => {
                let tok = self.bump();
                Ok(Pattern {
                    span: tok.span,
                    kind: PatternKind::Literal(PatternLit::Void),
                })
            }
            TokenKind::Float(_) => {
                let span = self.peek().span;
                Err(self.error(
                    Code::E0019,
                    span,
                    "float literals are not allowed in patterns".into(),
                    Some("match ranges with guards, e.g. `n if n > 1.5` (§4.5)".into()),
                ))
            }
            TokenKind::Minus => {
                // R-M2-13: the pattern grammar has no unary minus.
                let span = self.peek().span;
                Err(self.error(
                    Code::E0019,
                    span,
                    "negative integer patterns are not allowed \
                     (the pattern grammar has no unary minus)"
                        .into(),
                    Some("match negatives with guards, e.g. `n if n < 0`".into()),
                ))
            }
            TokenKind::LBrace => {
                let rec = self.record_pattern()?;
                Ok(Pattern {
                    span: rec.span,
                    kind: PatternKind::Record(rec),
                })
            }
            TokenKind::LBracket => self.list_pattern(),
            other => {
                let found = describe_kind(other);
                let span = self.peek().span;
                Err(self.error(
                    Code::E0011,
                    span,
                    format!("expected a pattern, found {found}"),
                    None,
                ))
            }
        }
    }

    /// `(args)` of a constructor pattern — Skip mode, trailing commas
    /// (R-M2-14). Empty `()` → E0019. Returns `(args, end_byte)`.
    /// Mirrors `type_args` frame shape for deep nesting (R-M2-18).
    fn ctor_pattern_args(&mut self, ctor_span: Span) -> PResult<(Vec<CtorPatternArg>, u32)> {
        self.with_mode(NewlineMode::Skip, |p| {
            p.expect(&TokenKind::LParen, "to open constructor pattern arguments")?;
            if matches!(p.peek().kind, TokenKind::RParen) {
                let end = p.peek().span;
                let span = Span {
                    file: ctor_span.file,
                    start: ctor_span.start,
                    end: end.end,
                };
                // Name is recovered from the source span of the constructor.
                let name = slice_source(p.file, ctor_span);
                return Err(p.error(
                    Code::E0019,
                    span,
                    format!(
                        "nullary constructor patterns are bare: write `{name}`, not `{name}()`"
                    ),
                    None,
                ));
            }

            let mut args = Vec::new();
            loop {
                // LowerIdent followed by `:` → Named; else Bare(pattern).
                if matches!(p.peek().kind, TokenKind::LowerIdent(_))
                    && matches!(p.nth(1).kind, TokenKind::Colon)
                {
                    let name = p.expect_lower("as a constructor pattern argument name")?;
                    p.expect(
                        &TokenKind::Colon,
                        "after a named constructor pattern argument",
                    )?;
                    let pattern = p.pattern()?;
                    args.push(CtorPatternArg::Named { name, pattern });
                } else {
                    let pattern = p.pattern()?;
                    args.push(CtorPatternArg::Bare(pattern));
                }
                if p.eat(&TokenKind::Comma) {
                    if matches!(p.peek().kind, TokenKind::RParen) {
                        break;
                    }
                    continue;
                }
                break;
            }
            let end_tok = p.expect(&TokenKind::RParen, "to close constructor pattern arguments")?;
            Ok((args, end_tok.span.end))
        })
    }

    /// Constructor pattern for `let_lhs` (and any non-`pattern` caller).
    fn ctor_pattern(&mut self) -> PResult<CtorPattern> {
        let ctor = self.expect_upper("as a constructor pattern")?;
        if !matches!(self.peek().kind, TokenKind::LParen) {
            return Ok(CtorPattern {
                span: ctor.span,
                ctor,
                args: Vec::new(),
            });
        }
        let (args, end) = self.ctor_pattern_args(ctor.span)?;
        let span = Span {
            file: ctor.span.file,
            start: ctor.span.start,
            end,
        };
        Ok(CtorPattern { span, ctor, args })
    }

    /// `{ name, active: a }` — Skip mode; trailing comma; empty `{}` allowed.
    fn record_pattern(&mut self) -> PResult<RecordPattern> {
        let start = self.peek().span;
        self.with_mode(NewlineMode::Skip, |p| {
            p.expect(&TokenKind::LBrace, "to open a record pattern")?;
            let mut fields = Vec::new();
            if !matches!(p.peek().kind, TokenKind::RBrace) {
                loop {
                    let name = p.expect_lower("as a record pattern field")?;
                    if p.eat(&TokenKind::Colon) {
                        let pattern = p.pattern()?;
                        fields.push(RecordFieldPattern::Named { name, pattern });
                    } else {
                        fields.push(RecordFieldPattern::Pun(name));
                    }
                    if p.eat(&TokenKind::Comma) {
                        if matches!(p.peek().kind, TokenKind::RBrace) {
                            break;
                        }
                        continue;
                    }
                    break;
                }
            }
            let end_tok = p.expect(&TokenKind::RBrace, "to close a record pattern")?;
            Ok(RecordPattern {
                span: Span {
                    file: start.file,
                    start: start.start,
                    end: end_tok.span.end,
                },
                fields,
            })
        })
    }

    /// `[]`, `[x]`, `[x, ...rest]`, `[x, ..._]` — Skip mode; rest last-only.
    fn list_pattern(&mut self) -> PResult<Pattern> {
        let start = self.peek().span;
        self.with_mode(NewlineMode::Skip, |p| {
            p.expect(&TokenKind::LBracket, "to open a list pattern")?;
            let mut elements = Vec::new();
            let mut rest = None;

            if !matches!(p.peek().kind, TokenKind::RBracket) {
                loop {
                    // `..` where `...` is meant → E0019 with `...rest` hint.
                    if matches!(p.peek().kind, TokenKind::DotDot) {
                        let span = p.peek().span;
                        return Err(p.error(
                            Code::E0019,
                            span,
                            "expected `...` rest in a list pattern, found `..`".into(),
                            Some("write `...rest` (three dots), not `..rest`".into()),
                        ));
                    }

                    // Rest: `...rest` or `..._`, must be last.
                    if matches!(p.peek().kind, TokenKind::Ellipsis) {
                        let ellipsis_span = p.peek().span;
                        p.bump(); // `...`
                        let list_rest = match &p.peek().kind {
                            TokenKind::LowerIdent(_) => {
                                let name = p.expect_lower("after `...` in a list pattern")?;
                                ListRest::Binding(name)
                            }
                            TokenKind::Underscore => {
                                let us = p.bump();
                                ListRest::Wildcard(Span {
                                    file: ellipsis_span.file,
                                    start: ellipsis_span.start,
                                    end: us.span.end,
                                })
                            }
                            other => {
                                let found = describe_kind(other);
                                let span = p.peek().span;
                                return Err(p.error(
                                    Code::E0019,
                                    span,
                                    format!(
                                        "expected a binding or `_` after `...` in a list \
                                         pattern, found {found}"
                                    ),
                                    None,
                                ));
                            }
                        };

                        if p.eat(&TokenKind::Comma) {
                            if !matches!(p.peek().kind, TokenKind::RBracket) {
                                let span = p.peek().span;
                                return Err(p.error(
                                    Code::E0019,
                                    span,
                                    "a rest pattern must be last".into(),
                                    Some("move `...rest` to the end of the list pattern".into()),
                                ));
                            }
                            // Trailing comma after rest is allowed (R-M2-14).
                        }
                        rest = Some(list_rest);
                        break;
                    }

                    elements.push(p.pattern()?);
                    if p.eat(&TokenKind::Comma) {
                        if matches!(p.peek().kind, TokenKind::RBracket) {
                            break;
                        }
                        continue;
                    }
                    break;
                }
            }

            let end_tok = p.expect(&TokenKind::RBracket, "to close a list pattern")?;
            Ok(Pattern {
                span: Span {
                    file: start.file,
                    start: start.start,
                    end: end_tok.span.end,
                },
                kind: PatternKind::List(ListPattern { elements, rest }),
            })
        })
    }

    /// Block-level `let` LHS: Name | Record | Ctor only (§4.5 irrefutable
    /// classes). Anything else → E0011 naming the three admissible forms.
    pub(crate) fn let_lhs(&mut self) -> PResult<LetLhs> {
        match &self.peek().kind {
            TokenKind::Underscore => {
                let tok = self.bump();
                Ok(LetLhs::Name(crate::ast::LowerName {
                    name: "_".into(),
                    span: tok.span,
                }))
            }
            TokenKind::LowerIdent(_) => {
                let name = self.expect_lower("as a let binding")?;
                Ok(LetLhs::Name(name))
            }
            TokenKind::LBrace => {
                let rec = self.record_pattern()?;
                Ok(LetLhs::Record(rec))
            }
            TokenKind::UpperIdent(_) => {
                let ctor = self.ctor_pattern()?;
                Ok(LetLhs::Ctor(ctor))
            }
            other => {
                let found = describe_kind(other);
                let span = self.peek().span;
                Err(self.error(
                    Code::E0011,
                    span,
                    format!(
                        "expected a name, record pattern, or constructor pattern, found {found}"
                    ),
                    None,
                ))
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use crate::ast::{
        CtorPatternArg, LetLhs, ListRest, PatternKind, PatternLit, RecordFieldPattern,
    };
    use crate::diag::Code;
    use crate::parser::test_util::*;

    // ─────────────────────────── T3: patterns ───────────────────────────

    #[test]
    fn pattern_wildcard() {
        let p = pattern_of("_");
        assert!(matches!(p.kind, PatternKind::Wildcard));
    }

    #[test]
    fn pattern_binding() {
        let p = pattern_of("x");
        match &p.kind {
            PatternKind::Binding(name) => assert_eq!(name, "x"),
            other => panic!("expected Binding, got {other:?}"),
        }
    }

    #[test]
    fn pattern_literals() {
        match &pattern_of("42").kind {
            PatternKind::Literal(PatternLit::Int(n)) => assert_eq!(*n, 42),
            other => panic!("expected Int, got {other:?}"),
        }
        match &pattern_of("\"s\"").kind {
            PatternKind::Literal(PatternLit::Str(s)) => assert_eq!(s, "s"),
            other => panic!("expected Str, got {other:?}"),
        }
        match &pattern_of("true").kind {
            PatternKind::Literal(PatternLit::Bool(b)) => assert!(*b),
            other => panic!("expected Bool(true), got {other:?}"),
        }
        match &pattern_of("false").kind {
            PatternKind::Literal(PatternLit::Bool(b)) => assert!(!*b),
            other => panic!("expected Bool(false), got {other:?}"),
        }
        assert!(matches!(
            pattern_of("true").kind,
            PatternKind::Literal(PatternLit::Bool(true))
        ));
    }

    #[test]
    fn pattern_nullary_ctor_bare() {
        let p = pattern_of("Free");
        match &p.kind {
            PatternKind::Ctor(c) => {
                assert_eq!(c.ctor.name, "Free");
                assert!(c.args.is_empty());
            }
            other => panic!("expected Ctor, got {other:?}"),
        }
    }

    #[test]
    fn pattern_ctor_bare_arg() {
        let p = pattern_of("Some(42)");
        match &p.kind {
            PatternKind::Ctor(c) => {
                assert_eq!(c.ctor.name, "Some");
                assert_eq!(c.args.len(), 1);
                match &c.args[0] {
                    CtorPatternArg::Bare(inner) => match &inner.kind {
                        PatternKind::Literal(PatternLit::Int(n)) => assert_eq!(*n, 42),
                        other => panic!("expected Int literal, got {other:?}"),
                    },
                    other => panic!("expected Bare, got {other:?}"),
                }
            }
            other => panic!("expected Ctor, got {other:?}"),
        }
    }

    #[test]
    fn pattern_ctor_named_args() {
        // Rect(w: width, h: _) — two Named: Binding + Wildcard.
        let p = pattern_of("Rect(w: width, h: _)");
        match &p.kind {
            PatternKind::Ctor(c) => {
                assert_eq!(c.ctor.name, "Rect");
                assert_eq!(c.args.len(), 2);
                match &c.args[0] {
                    CtorPatternArg::Named { name, pattern } => {
                        assert_eq!(name.name, "w");
                        match &pattern.kind {
                            PatternKind::Binding(b) => assert_eq!(b, "width"),
                            other => panic!("expected Binding(width), got {other:?}"),
                        }
                    }
                    other => panic!("expected Named w, got {other:?}"),
                }
                match &c.args[1] {
                    CtorPatternArg::Named { name, pattern } => {
                        assert_eq!(name.name, "h");
                        assert!(matches!(pattern.kind, PatternKind::Wildcard));
                    }
                    other => panic!("expected Named h, got {other:?}"),
                }
            }
            other => panic!("expected Ctor, got {other:?}"),
        }
    }

    #[test]
    fn pattern_ctor_bare_binding_neutral() {
        // Circle(radius) — one Bare Binding; M4 classifies pun vs payload.
        let p = pattern_of("Circle(radius)");
        match &p.kind {
            PatternKind::Ctor(c) => {
                assert_eq!(c.ctor.name, "Circle");
                assert_eq!(c.args.len(), 1);
                match &c.args[0] {
                    CtorPatternArg::Bare(inner) => match &inner.kind {
                        PatternKind::Binding(b) => assert_eq!(b, "radius"),
                        other => panic!("expected Binding(radius), got {other:?}"),
                    },
                    other => panic!("expected Bare, got {other:?}"),
                }
            }
            other => panic!("expected Ctor, got {other:?}"),
        }
    }

    #[test]
    fn pattern_record_pun_and_named() {
        let p = pattern_of("{ name, active: a }");
        match &p.kind {
            PatternKind::Record(r) => {
                assert_eq!(r.fields.len(), 2);
                match &r.fields[0] {
                    RecordFieldPattern::Pun(n) => assert_eq!(n.name, "name"),
                    other => panic!("expected Pun(name), got {other:?}"),
                }
                match &r.fields[1] {
                    RecordFieldPattern::Named { name, pattern } => {
                        assert_eq!(name.name, "active");
                        match &pattern.kind {
                            PatternKind::Binding(b) => assert_eq!(b, "a"),
                            other => panic!("expected Binding(a), got {other:?}"),
                        }
                    }
                    other => panic!("expected Named active, got {other:?}"),
                }
            }
            other => panic!("expected Record, got {other:?}"),
        }
    }

    #[test]
    fn pattern_list_forms() {
        match &pattern_of("[]").kind {
            PatternKind::List(l) => {
                assert!(l.elements.is_empty());
                assert!(l.rest.is_none());
            }
            other => panic!("expected empty List, got {other:?}"),
        }
        match &pattern_of("[x]").kind {
            PatternKind::List(l) => {
                assert_eq!(l.elements.len(), 1);
                match &l.elements[0].kind {
                    PatternKind::Binding(b) => assert_eq!(b, "x"),
                    other => panic!("expected Binding(x), got {other:?}"),
                }
                assert!(l.rest.is_none());
            }
            other => panic!("expected List, got {other:?}"),
        }
        match &pattern_of("[x, ...rest]").kind {
            PatternKind::List(l) => {
                assert_eq!(l.elements.len(), 1);
                match &l.rest {
                    Some(ListRest::Binding(n)) => assert_eq!(n.name, "rest"),
                    other => panic!("expected rest Binding, got {other:?}"),
                }
            }
            other => panic!("expected List, got {other:?}"),
        }
        match &pattern_of("[x, ..._]").kind {
            PatternKind::List(l) => {
                assert_eq!(l.elements.len(), 1);
                assert!(matches!(l.rest, Some(ListRest::Wildcard(_))));
            }
            other => panic!("expected List, got {other:?}"),
        }
    }

    #[test]
    fn pattern_as_wrapping_ctor() {
        let p = pattern_of("Some(42) as s");
        match &p.kind {
            PatternKind::As { inner, name } => {
                assert_eq!(name.name, "s");
                match &inner.kind {
                    PatternKind::Ctor(c) => {
                        assert_eq!(c.ctor.name, "Some");
                        assert_eq!(c.args.len(), 1);
                        match &c.args[0] {
                            CtorPatternArg::Bare(arg) => {
                                assert!(matches!(
                                    arg.kind,
                                    PatternKind::Literal(PatternLit::Int(42))
                                ));
                            }
                            other => panic!("expected Bare, got {other:?}"),
                        }
                    }
                    other => panic!("expected Ctor inner, got {other:?}"),
                }
            }
            other => panic!("expected As, got {other:?}"),
        }
    }

    #[test]
    fn pattern_or_string_literals() {
        let p = pattern_of(r#""ftp" | "http" | "https""#);
        match &p.kind {
            PatternKind::Or(alts) => {
                assert_eq!(alts.len(), 3);
                match &alts[0].kind {
                    PatternKind::Literal(PatternLit::Str(s)) => assert_eq!(s, "ftp"),
                    other => panic!("expected Str ftp, got {other:?}"),
                }
                match &alts[1].kind {
                    PatternKind::Literal(PatternLit::Str(s)) => assert_eq!(s, "http"),
                    other => panic!("expected Str http, got {other:?}"),
                }
                match &alts[2].kind {
                    PatternKind::Literal(PatternLit::Str(s)) => assert_eq!(s, "https"),
                    other => panic!("expected Str https, got {other:?}"),
                }
            }
            other => panic!("expected Or, got {other:?}"),
        }
    }

    #[test]
    fn pattern_or_nullary_ctors() {
        let p = pattern_of("Get | Head | Options");
        match &p.kind {
            PatternKind::Or(alts) => {
                assert_eq!(alts.len(), 3);
                for (i, name) in ["Get", "Head", "Options"].iter().enumerate() {
                    match &alts[i].kind {
                        PatternKind::Ctor(c) => {
                            assert_eq!(c.ctor.name, *name);
                            assert!(c.args.is_empty());
                        }
                        other => panic!("expected Ctor {name}, got {other:?}"),
                    }
                }
            }
            other => panic!("expected Or, got {other:?}"),
        }
    }

    #[test]
    fn pattern_or_as_binds_tighter() {
        // `"a" | "b" as x` ≡ `"a" | ("b" as x)` (Rust-style precedence).
        let p = pattern_of(r#""a" | "b" as x"#);
        match &p.kind {
            PatternKind::Or(alts) => {
                assert_eq!(alts.len(), 2);
                assert!(matches!(
                    alts[0].kind,
                    PatternKind::Literal(PatternLit::Str(_))
                ));
                match &alts[1].kind {
                    PatternKind::As { inner, name } => {
                        assert_eq!(name.name, "x");
                        assert!(matches!(
                            inner.kind,
                            PatternKind::Literal(PatternLit::Str(_))
                        ));
                    }
                    other => panic!("expected As on right alt, got {other:?}"),
                }
            }
            other => panic!("expected Or, got {other:?}"),
        }
    }

    #[test]
    fn pattern_or_payload_ctors() {
        let p = pattern_of("Some(x) | Some(x)");
        match &p.kind {
            PatternKind::Or(alts) => {
                assert_eq!(alts.len(), 2);
                for alt in alts {
                    match &alt.kind {
                        PatternKind::Ctor(c) => {
                            assert_eq!(c.ctor.name, "Some");
                            assert_eq!(c.args.len(), 1);
                        }
                        other => panic!("expected Ctor Some, got {other:?}"),
                    }
                }
            }
            other => panic!("expected Or, got {other:?}"),
        }
    }

    #[test]
    fn pattern_nested_ctors() {
        let p = pattern_of("Some(Rect(w: _, h: h))");
        match &p.kind {
            PatternKind::Ctor(outer) => {
                assert_eq!(outer.ctor.name, "Some");
                assert_eq!(outer.args.len(), 1);
                match &outer.args[0] {
                    CtorPatternArg::Bare(inner) => match &inner.kind {
                        PatternKind::Ctor(rect) => {
                            assert_eq!(rect.ctor.name, "Rect");
                            assert_eq!(rect.args.len(), 2);
                            match &rect.args[0] {
                                CtorPatternArg::Named { name, pattern } => {
                                    assert_eq!(name.name, "w");
                                    assert!(matches!(pattern.kind, PatternKind::Wildcard));
                                }
                                other => panic!("expected Named w, got {other:?}"),
                            }
                            match &rect.args[1] {
                                CtorPatternArg::Named { name, pattern } => {
                                    assert_eq!(name.name, "h");
                                    match &pattern.kind {
                                        PatternKind::Binding(b) => assert_eq!(b, "h"),
                                        other => panic!("expected Binding(h), got {other:?}"),
                                    }
                                }
                                other => panic!("expected Named h, got {other:?}"),
                            }
                        }
                        other => panic!("expected Rect ctor, got {other:?}"),
                    },
                    other => panic!("expected Bare, got {other:?}"),
                }
            }
            other => panic!("expected Ctor, got {other:?}"),
        }
    }

    #[test]
    fn pattern_trailing_commas() {
        let p = pattern_of("Rect(w: a, h: b,)");
        match &p.kind {
            PatternKind::Ctor(c) => {
                assert_eq!(c.ctor.name, "Rect");
                assert_eq!(c.args.len(), 2);
            }
            other => panic!("expected Ctor, got {other:?}"),
        }
        match &pattern_of("{ name, }").kind {
            PatternKind::Record(r) => {
                assert_eq!(r.fields.len(), 1);
                match &r.fields[0] {
                    RecordFieldPattern::Pun(n) => assert_eq!(n.name, "name"),
                    other => panic!("expected Pun, got {other:?}"),
                }
            }
            other => panic!("expected Record, got {other:?}"),
        }
        match &pattern_of("[x,]").kind {
            PatternKind::List(l) => {
                assert_eq!(l.elements.len(), 1);
                assert!(l.rest.is_none());
            }
            other => panic!("expected List, got {other:?}"),
        }
    }

    #[test]
    fn pattern_float_is_e0019_with_guards_hint() {
        let diags = parse_pattern("1.5").expect_err("float pattern must fail");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0019)
            .expect("expected E0019");
        let blob = format!("{} {}", d.message, d.hint.as_deref().unwrap_or(""));
        assert!(
            blob.to_lowercase().contains("guard"),
            "hint/message should mention guards, got: {blob}"
        );
    }

    #[test]
    fn pattern_neg_int_is_e0019_r_m2_13() {
        let diags = parse_pattern("-1").expect_err("neg int pattern must fail");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0019)
            .expect("expected E0019");
        let blob = format!("{} {}", d.message, d.hint.as_deref().unwrap_or(""));
        assert!(
            blob.to_lowercase().contains("guard"),
            "hint/message should mention guards, got: {blob}"
        );
    }

    #[test]
    fn pattern_nullary_with_parens_is_e0019() {
        let diags = parse_pattern("Free()").expect_err("Free() must fail");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0019)
            .expect("expected E0019");
        assert!(
            d.message.contains("nullary") || d.message.contains("bare"),
            "message should say nullary patterns are bare, got: {}",
            d.message
        );
        assert!(
            d.message.contains("Free"),
            "message should name Free, got: {}",
            d.message
        );
    }

    #[test]
    fn pattern_rest_not_last_is_e0019() {
        let diags = parse_pattern("[...rest, x]").expect_err("rest not last must fail");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0019)
            .expect("expected E0019");
        assert!(
            d.message.contains("last"),
            "message should say rest must be last, got: {}",
            d.message
        );
    }

    #[test]
    fn pattern_dotdot_misuse_is_e0019() {
        let diags = parse_pattern("[x, ..rest]").expect_err("DotDot misuse must fail");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0019)
            .expect("expected E0019");
        let blob = format!("{} {}", d.message, d.hint.as_deref().unwrap_or(""));
        assert!(
            blob.contains("...rest") || blob.contains("`...`"),
            "hint/message should suggest `...rest`, got: {blob}"
        );
    }

    #[test]
    fn let_lhs_name_record_ctor_and_reject_literal() {
        match parse_let_lhs("x").expect("Name") {
            LetLhs::Name(n) => assert_eq!(n.name, "x"),
            other => panic!("expected Name, got {other:?}"),
        }
        match parse_let_lhs("{ a, b }").expect("Record") {
            LetLhs::Record(r) => {
                assert_eq!(r.fields.len(), 2);
                assert!(matches!(r.fields[0], RecordFieldPattern::Pun(_)));
                assert!(matches!(r.fields[1], RecordFieldPattern::Pun(_)));
            }
            other => panic!("expected Record, got {other:?}"),
        }
        match parse_let_lhs("User(name)").expect("Ctor") {
            LetLhs::Ctor(c) => {
                assert_eq!(c.ctor.name, "User");
                assert_eq!(c.args.len(), 1);
                match &c.args[0] {
                    CtorPatternArg::Bare(inner) => match &inner.kind {
                        PatternKind::Binding(b) => assert_eq!(b, "name"),
                        other => panic!("expected Binding(name), got {other:?}"),
                    },
                    other => panic!("expected Bare, got {other:?}"),
                }
            }
            other => panic!("expected Ctor, got {other:?}"),
        }
        let diags = parse_let_lhs("42").expect_err("literal is not a let lhs");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0011)
            .expect("expected E0011");
        let msg = d.message.to_lowercase();
        assert!(
            msg.contains("name") && (msg.contains("record") || msg.contains("constructor")),
            "message should name the three admissible forms, got: {}",
            d.message
        );
    }

    #[test]
    fn pattern_nesting_depth_e0024() {
        // Deep ctor nesting is frame-heavier than type nesting; rustc's default
        // test-thread stack (~2 MiB) is smaller than the process main thread
        // the CLI uses (PLAN.md T7 notes this asymmetry for R-M2-18). Run on a
        // main-thread-sized stack so the unit test proves E0024 without a
        // false stack-overflow failure.
        let handle = std::thread::Builder::new()
            .name("pattern-depth".into())
            .stack_size(8 * 1024 * 1024)
            .spawn(|| {
                let src = format!("{}1{}", "Some(".repeat(600), ")".repeat(600));
                let diags = parse_pattern(&src).expect_err("deep nesting must fail");
                assert!(
                    diags.iter().any(|d| d.code == Code::E0024),
                    "expected E0024 nesting too deep, got {diags:?}"
                );
            })
            .expect("spawn pattern-depth thread");
        handle.join().expect("pattern-depth thread panicked");
    }
}
