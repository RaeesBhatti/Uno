//! Declaration and type-expression parsing.

use super::expr::BlockPos;
use super::{NewlineMode, PResult, Parser, describe_kind};
use crate::ast::{
    Ctor, CtorField, CtorKind, Decl, DocLine, ExternDecl, ExternFn, FunctionDecl, LetDecl, Param,
    TestDecl, TypeAbstractDecl, TypeAdtDecl, TypeSubsetDecl, TypeExpr, TypeExprKind, TypeFieldExpr,
    UpperName,
};
use crate::diag::{Code, Span};
use crate::token::{Token, TokenKind};

impl<'a> Parser<'a> {
    /// Declaration dispatch: doc → export? → kind.
    /// All module-level forms: function / let / type / extern / test / async.
    ///
    /// R-M2-39 / R-M2-15: doc attachment is committed only when the
    /// declaration parses. On Abort, tombstones pushed by `take_doc_run` are
    /// unwound so the run stays in the trivia table (unattached). `doc_cursor`
    /// is not rewound — the failed decl was the run's only adjacent
    /// attachment candidate, so leaving the cursor advanced is correct.
    pub(super) fn decl(&mut self) -> PResult<Decl> {
        let tombstone_mark = self.attached_trivia.len();
        let result = self.decl_inner();
        if result.is_err() {
            self.attached_trivia.truncate(tombstone_mark);
        }
        result
    }

    fn decl_inner(&mut self) -> PResult<Decl> {
        // Doc attaches to the first token of the declaration, including
        // `export` when present (R-M2-15/19/23).
        let first_span = self.peek().span;
        let doc = self.take_doc_run(first_span);

        let mut export = false;
        if matches!(self.peek().kind, TokenKind::Export) {
            let export_span = self.peek().span;
            self.bump();
            match &self.peek().kind {
                TokenKind::Extern => {
                    // E0022 via report-and-continue: diagnose, still parse.
                    self.report(
                        Code::E0022,
                        export_span,
                        "`export` is not legal on extern blocks".into(),
                        Some("extern blocks are always module-private; remove `export`".into()),
                    );
                    let start = self.peek().span;
                    self.bump(); // `extern`
                    return Ok(Decl::Extern(self.extern_decl(first_span, start, doc)?));
                }
                TokenKind::Test => {
                    // E0022 via report-and-continue: diagnose, still parse.
                    self.report(
                        Code::E0022,
                        export_span,
                        "`export` is not legal on test declarations".into(),
                        Some("tests are always module-private; remove `export`".into()),
                    );
                }
                TokenKind::Async if matches!(self.nth(1).kind, TokenKind::Test) => {
                    // `export async test` — same E0022; still parse below.
                    self.report(
                        Code::E0022,
                        export_span,
                        "`export` is not legal on test declarations".into(),
                        Some("tests are always module-private; remove `export`".into()),
                    );
                }
                TokenKind::Function | TokenKind::Type | TokenKind::Let | TokenKind::Async => {
                    // Legal export targets: Function / Type / Let (and async function).
                    export = true;
                }
                other => {
                    let found = describe_kind(other);
                    let span = self.peek().span;
                    return Err(self.error(
                        Code::E0011,
                        span,
                        format!("expected a declaration after `export`, found {found}"),
                        None,
                    ));
                }
            }
        }

        match &self.peek().kind {
            TokenKind::Type => {
                let type_kw = self.peek().span;
                self.bump();
                self.type_decl(first_span, type_kw, export, doc)
            }
            TokenKind::Extern => {
                let start = self.peek().span;
                self.bump();
                Ok(Decl::Extern(self.extern_decl(first_span, start, doc)?))
            }
            TokenKind::Let => {
                self.bump(); // `let`
                self.let_decl(first_span, export, doc)
            }
            TokenKind::Function => {
                self.bump(); // `function`
                self.function_decl(first_span, export, false, doc)
            }
            TokenKind::Test => {
                self.bump(); // `test`
                self.test_decl(first_span, false, doc)
            }
            TokenKind::Async => {
                self.bump(); // `async`
                match &self.peek().kind {
                    TokenKind::Function => {
                        self.bump(); // `function`
                        self.function_decl(first_span, export, true, doc)
                    }
                    TokenKind::Test => {
                        self.bump(); // `test`
                        self.test_decl(first_span, true, doc)
                    }
                    other => {
                        let found = describe_kind(other);
                        let span = self.peek().span;
                        Err(self.error(
                            Code::E0011,
                            span,
                            format!("expected `function` or `test` after `async`, found {found}"),
                            None,
                        ))
                    }
                }
            }
            other => {
                let found = describe_kind(other);
                let span = self.peek().span;
                Err(self.error(
                    Code::E0011,
                    span,
                    format!("expected a declaration, found {found}"),
                    None,
                ))
            }
        }
    }

    /// Module-level `let` (after the `let` keyword): plain name only —
    /// destructuring is block-level only (DECISIONS.md). Optional
    /// `: TypeExpr` annotation, then `=` and value via `expr_bp(0)`.
    fn let_decl(&mut self, decl_start: Span, export: bool, doc: Vec<DocLine>) -> PResult<Decl> {
        // Module-level let binds a PLAIN NAME, never a pattern. A leading
        // `{` or UpperIdent is a destructure attempt (e.g. `export let
        // { a, b } = …` or `let Point(x) = …`).
        match &self.peek().kind {
            TokenKind::LBrace | TokenKind::UpperIdent(_) => {
                let span = self.peek().span;
                return Err(self.error(
                    Code::E0011,
                    span,
                    "module-level `let` binds a plain name; \
                     destructuring is block-level only"
                        .into(),
                    Some(
                        "use `let name = …` at module level; \
                         pattern bindings belong inside blocks"
                            .into(),
                    ),
                ));
            }
            _ => {}
        }

        let name = self.expect_lower("as a module-level let binding name")?;
        let annotation = if self.eat(&TokenKind::Colon) {
            Some(self.type_expr()?)
        } else {
            None
        };
        self.expect(&TokenKind::Eq, "after a module-level let binding")?;
        let value = self.expr_bp(0)?;
        Ok(Decl::Let(LetDecl {
            span: Span {
                file: decl_start.file,
                start: decl_start.start,
                end: value.span.end,
            },
            export,
            doc,
            name,
            annotation,
            value,
        }))
    }

    /// After `function` (and optional leading `async` / `export` already
    /// accounted for in `decl()`). Params require `: Type` (DECISIONS.md).
    fn function_decl(
        &mut self,
        decl_start: Span,
        export: bool,
        is_async: bool,
        doc: Vec<DocLine>,
    ) -> PResult<Decl> {
        let name = self.expect_lower("as a function name")?;
        let generics = if matches!(self.peek().kind, TokenKind::Lt) {
            self.generic_params()?
        } else {
            Vec::new()
        };

        self.expect(&TokenKind::LParen, "to open a function parameter list")?;
        let params = self.with_mode(NewlineMode::Skip, |p| {
            let mut params = Vec::new();
            if !matches!(p.peek().kind, TokenKind::RParen) {
                loop {
                    let label = p.expect_lower("as a function parameter label")?;
                    if !matches!(p.peek().kind, TokenKind::Colon) {
                        let span = p.peek().span;
                        return Err(p.error(
                            Code::E0011,
                            span,
                            "declared-function parameters require a type annotation: \
                             `name: Type`"
                                .into(),
                            None,
                        ));
                    }
                    p.bump(); // `:`
                    let ty = p.type_expr()?;
                    let span = Span {
                        file: label.span.file,
                        start: label.span.start,
                        end: ty.span.end,
                    };
                    params.push(Param { span, label, ty });
                    if p.eat(&TokenKind::Comma) {
                        if matches!(p.peek().kind, TokenKind::RParen) {
                            break;
                        }
                        continue;
                    }
                    break;
                }
            }
            p.expect(&TokenKind::RParen, "to close a function parameter list")?;
            Ok(params)
        })?;

        let return_type = if self.eat(&TokenKind::Colon) {
            Some(self.type_expr()?)
        } else {
            None
        };

        let body = self.required_block(BlockPos::Body)?;
        Ok(Decl::Function(FunctionDecl {
            span: Span {
                file: decl_start.file,
                start: decl_start.start,
                end: body.span.end,
            },
            export,
            doc,
            is_async,
            name,
            generics,
            params,
            return_type,
            body,
        }))
    }

    /// After `test` (and optional leading `async` already accounted for).
    /// Body uses required-block Body wording (R-M2-9).
    fn test_decl(&mut self, decl_start: Span, is_async: bool, doc: Vec<DocLine>) -> PResult<Decl> {
        let name = self.expect_string("as a test name")?;
        let body = self.required_block(BlockPos::Body)?;
        Ok(Decl::Test(TestDecl {
            span: Span {
                file: decl_start.file,
                start: decl_start.start,
                end: body.span.end,
            },
            doc,
            is_async,
            name,
            body,
        }))
    }

    // ─────────────────────────── type expressions ───────────────────────────

    /// Recursive entry point for type syntax (§3.2–§3.6). Wrapped in
    /// `with_depth` — the ONE shared nesting counter (R-M2-18).
    pub(crate) fn type_expr(&mut self) -> PResult<TypeExpr> {
        let span = self.peek().span;
        self.with_depth(span, |p| p.type_expr_inner())
    }

    fn type_expr_inner(&mut self) -> PResult<TypeExpr> {
        match &self.peek().kind {
            TokenKind::UpperIdent(_) => {
                let name = self.expect_upper("in a type expression")?;
                let (args, end) = if matches!(self.peek().kind, TokenKind::Lt) {
                    self.type_args()?
                } else {
                    (Vec::new(), name.span.end)
                };
                Ok(TypeExpr {
                    span: Span {
                        file: name.span.file,
                        start: name.span.start,
                        end,
                    },
                    kind: TypeExprKind::Named { name, args },
                })
            }
            TokenKind::Void => {
                let tok = self.bump();
                Ok(TypeExpr {
                    span: tok.span,
                    kind: TypeExprKind::Void,
                })
            }
            TokenKind::LBrace => self.record_type(),
            TokenKind::LParen => self.function_type(),
            TokenKind::LowerIdent(s) => {
                // LowerIdent + `.` + UpperIdent → E0026 (module-qualified type;
                // R-M2-24). Peek before consuming so lowercase after `.` does
                // not invent a type name — fall through to E0011 instead.
                if matches!(self.nth(1).kind, TokenKind::Dot)
                    && matches!(self.nth(2).kind, TokenKind::UpperIdent(_))
                {
                    let mod_name = s.clone();
                    let start = self.peek().span;
                    self.bump(); // lower
                    self.bump(); // `.`
                    let (type_name, end) = match &self.peek().kind {
                        TokenKind::UpperIdent(n) => {
                            let n = n.clone();
                            let sp = self.peek().span;
                            self.bump();
                            (n, sp.end)
                        }
                        other => {
                            unreachable!("nth(2) matched UpperIdent; got {}", describe_kind(other))
                        }
                    };
                    let span = Span {
                        file: start.file,
                        start: start.start,
                        end,
                    };
                    Err(self.error(
                        Code::E0026,
                        span,
                        format!("module-qualified type `{mod_name}.{type_name}` is not allowed"),
                        Some(format!("import {{ type {type_name} }} from \"…\"")),
                    ))
                } else {
                    let found = describe_kind(&self.peek().kind);
                    let span = self.peek().span;
                    Err(self.error(
                        Code::E0011,
                        span,
                        format!(
                            "expected a type, found {found} (types begin with an uppercase letter)"
                        ),
                        None,
                    ))
                }
            }
            other => {
                let found = describe_kind(other);
                let span = self.peek().span;
                Err(self.error(
                    Code::E0011,
                    span,
                    format!("expected a type, found {found}"),
                    None,
                ))
            }
        }
    }

    /// `{ name: Type, ... }` — Skip mode; trailing comma allowed (R-M2-14).
    /// Empty `{}` is `Record(vec![])` (spec-silent; simplest conforming).
    fn record_type(&mut self) -> PResult<TypeExpr> {
        let start = self.peek().span;
        self.with_mode(NewlineMode::Skip, |p| {
            p.expect(&TokenKind::LBrace, "to open a record type")?;
            let mut fields = Vec::new();
            if !matches!(p.peek().kind, TokenKind::RBrace) {
                loop {
                    let name = p.expect_lower("as a record type field name")?;
                    p.expect(&TokenKind::Colon, "after a record type field name")?;
                    let ty = p.type_expr()?;
                    let span = Span {
                        file: name.span.file,
                        start: name.span.start,
                        end: ty.span.end,
                    };
                    fields.push(TypeFieldExpr { span, name, ty });
                    if p.eat(&TokenKind::Comma) {
                        if matches!(p.peek().kind, TokenKind::RBrace) {
                            break;
                        }
                        continue;
                    }
                    break;
                }
            }
            let end_tok = p.expect(&TokenKind::RBrace, "to close a record type")?;
            Ok(TypeExpr {
                span: Span {
                    file: start.file,
                    start: start.start,
                    end: end_tok.span.end,
                },
                kind: TypeExprKind::Record(fields),
            })
        })
    }

    /// `(T, U) => R` / `() => Int`. Parentheses without `=>` → E0014 (R-M2-4).
    fn function_type(&mut self) -> PResult<TypeExpr> {
        let start = self.peek().span;
        let params = self.with_mode(NewlineMode::Skip, |p| {
            p.expect(&TokenKind::LParen, "to open a function type parameter list")?;
            let mut params = Vec::new();
            if !matches!(p.peek().kind, TokenKind::RParen) {
                loop {
                    params.push(p.type_expr()?);
                    if p.eat(&TokenKind::Comma) {
                        if matches!(p.peek().kind, TokenKind::RParen) {
                            break;
                        }
                        continue;
                    }
                    break;
                }
            }
            p.expect(
                &TokenKind::RParen,
                "to close a function type parameter list",
            )?;
            Ok(params)
        })?;

        if !matches!(self.peek().kind, TokenKind::FatArrow) {
            let found = describe_kind(&self.peek().kind);
            let span = self.peek().span;
            return Err(self.error(
                Code::E0014,
                span,
                format!(
                    "no parenthesized type form exists (found {found} after `)`; expected `=>`)"
                ),
                None,
            ));
        }
        self.bump(); // `=>`
        let ret = self.type_expr()?;
        Ok(TypeExpr {
            span: Span {
                file: start.file,
                start: start.start,
                end: ret.span.end,
            },
            kind: TypeExprKind::Function {
                params,
                ret: Box::new(ret),
            },
        })
    }

    /// `<T, U, …>` type-argument list. Skip mode; R-M2-20 Ge-split on close.
    /// Returns `(args, end_byte)` where `end_byte` is the exclusive end of the
    /// consumed closer (`>`), matching `ctor_pattern_args`.
    fn type_args(&mut self) -> PResult<(Vec<TypeExpr>, u32)> {
        self.with_mode(NewlineMode::Skip, |p| {
            let open = p.expect(&TokenKind::Lt, "to open a type-argument list")?;
            // Empty `<>` is not sanctioned (ono-spec §3.6); reject before loop.
            if matches!(p.peek().kind, TokenKind::Gt | TokenKind::Ge) {
                let close = p.peek().span;
                let end = match p.peek().kind {
                    TokenKind::Gt => close.end,
                    TokenKind::Ge => close.start + 1,
                    _ => unreachable!("just matched Gt | Ge"),
                };
                let span = Span {
                    file: open.span.file,
                    start: open.span.start,
                    end,
                };
                // Consume the closer so recovery does not cascade on `>`.
                // Peek is Gt|Ge, so this cannot fail with a second diagnostic.
                match p.expect_gt_close("to close a type-argument list") {
                    Ok(_) => {}
                    Err(e) => return Err(e),
                }
                return Err(p.error(
                    Code::E0011,
                    span,
                    "type-argument lists cannot be empty".into(),
                    None,
                ));
            }
            let mut args = Vec::new();
            loop {
                args.push(p.type_expr()?);
                if p.eat(&TokenKind::Comma) {
                    if matches!(p.peek().kind, TokenKind::Gt | TokenKind::Ge) {
                        break;
                    }
                    continue;
                }
                break;
            }
            let end = p.expect_gt_close("to close a type-argument list")?;
            Ok((args, end))
        })
    }

    /// `<T, U>` on declarations. Skip mode; trailing comma; Ge-split on close.
    fn generic_params(&mut self) -> PResult<Vec<UpperName>> {
        self.with_mode(NewlineMode::Skip, |p| {
            let open = p.expect(&TokenKind::Lt, "to open a generic parameter list")?;
            // Empty `<>` is not sanctioned (ono-spec §3.6); reject before loop.
            if matches!(p.peek().kind, TokenKind::Gt | TokenKind::Ge) {
                let close = p.peek().span;
                let end = match p.peek().kind {
                    TokenKind::Gt => close.end,
                    TokenKind::Ge => close.start + 1,
                    _ => unreachable!("just matched Gt | Ge"),
                };
                let span = Span {
                    file: open.span.file,
                    start: open.span.start,
                    end,
                };
                // Consume the closer so recovery does not cascade on `>`.
                match p.expect_gt_close("to close a generic parameter list") {
                    Ok(_) => {}
                    Err(e) => return Err(e),
                }
                return Err(p.error(
                    Code::E0011,
                    span,
                    "generic parameter lists cannot be empty".into(),
                    None,
                ));
            }
            let mut params = Vec::new();
            loop {
                params.push(p.expect_upper("in a generic parameter list")?);
                if p.eat(&TokenKind::Comma) {
                    if matches!(p.peek().kind, TokenKind::Gt | TokenKind::Ge) {
                        break;
                    }
                    continue;
                }
                break;
            }
            // Decl spans do not derive from the generic-list closer (they use
            // the RHS / body end); ignore the end byte.
            let _ = p.expect_gt_close("to close a generic parameter list")?;
            Ok(params)
        })
    }

    /// Expect `>` closing a type-arg / generic-param list. On `Ge` (`>=`),
    /// R-M2-20: consume as `Gt` (first byte) and leave a synthesized `Eq` at
    /// the second byte for the next peek.
    ///
    /// Returns the exclusive end byte of the consumed closer: `Gt.span.end`
    /// for a plain `>`, or `Ge.span.start + 1` for a Ge-split (covers the
    /// synthesized `>` character only).
    fn expect_gt_close(&mut self, ctx: &str) -> PResult<u32> {
        // Align pos with what peek() would return (Skip-mode Newlines).
        if self.skipping_newlines() {
            while self.pos < self.tokens.len()
                && matches!(self.tokens[self.pos].kind, TokenKind::Newline)
            {
                if self.pos + 1 >= self.tokens.len() {
                    break;
                }
                self.pos += 1;
            }
        }
        match self.tokens.get(self.pos).map(|t| &t.kind) {
            Some(TokenKind::Gt) => {
                let end = self.tokens[self.pos].span.end;
                self.bump();
                Ok(end)
            }
            Some(TokenKind::Ge) => {
                let span = self.tokens[self.pos].span;
                // Replace Ge in place with Eq spanning the second byte only.
                // Leave `pos` on it so the next peek returns Eq.
                // Closer end = first byte of `>=` (the `>` character).
                let end = span.start + 1;
                self.tokens[self.pos] = Token {
                    kind: TokenKind::Eq,
                    span: Span {
                        file: span.file,
                        start: span.start + 1,
                        end: span.end,
                    },
                };
                Ok(end)
            }
            _ => {
                let found = describe_kind(&self.peek().kind);
                let span = self.peek().span;
                Err(self.error(
                    Code::E0011,
                    span,
                    format!("expected `>` {ctx}, found {found}"),
                    None,
                ))
            }
        }
    }

    // ─────────────────────────── type declarations ───────────────────────────

    /// After `type` keyword. RHS classification exactly per R-M2-3.
    /// `decl_start` is the first token of the declaration (`export` or `type`);
    /// `type_kw` is the `type` keyword span (used only if needed for diagnostics).
    fn type_decl(
        &mut self,
        decl_start: Span,
        _type_kw: Span,
        export: bool,
        doc: Vec<DocLine>,
    ) -> PResult<Decl> {
        let name = self.expect_upper("as the type name")?;
        let generics = if matches!(self.peek().kind, TokenKind::Lt) {
            self.generic_params()?
        } else {
            Vec::new()
        };
        self.expect(&TokenKind::Eq, "after the type name")?;

        // R-M2-3 RHS classification.
        match &self.peek().kind {
            // leading `|` → ADT constructor list
            TokenKind::Pipe => {
                let mut ctors = Vec::new();
                while self.eat(&TokenKind::Pipe) {
                    ctors.push(self.ctor()?);
                }
                if ctors.is_empty() {
                    let span = self.peek().span;
                    return Err(self.error(
                        Code::E0014,
                        span,
                        "expected a constructor after `|`".into(),
                        None,
                    ));
                }
                let end = ctors.last().map(|c| c.span.end).unwrap_or(name.span.end);
                Ok(Decl::TypeAdt(TypeAdtDecl {
                    span: Span {
                        file: decl_start.file,
                        start: decl_start.start,
                        end,
                    },
                    export,
                    doc,
                    name,
                    generics,
                    ctors,
                }))
            }
            // `{ Ctor, … } of Parent` → ADT subset (R-ADT-SUBSET); else `{`/`(` type_expr abstract.
            TokenKind::LBrace => {
                if self.is_subset_type_rhs() {
                    return self.finish_type_subset(decl_start, export, doc, name, generics);
                }
                let underlying = self.type_expr()?;
                if matches!(self.peek().kind, TokenKind::Pipe) {
                    let span = self.peek().span;
                    return Err(self.error(
                        Code::E0014,
                        span,
                        "`|` after a non-constructor type expression; \
                         constructor lists start with a bare name or leading `|`"
                            .into(),
                        None,
                    ));
                }
                Ok(Decl::TypeAbstract(TypeAbstractDecl {
                    span: Span {
                        file: decl_start.file,
                        start: decl_start.start,
                        end: underlying.span.end,
                    },
                    export,
                    doc,
                    name,
                    generics,
                    underlying,
                }))
            }
            TokenKind::LParen => {
                let underlying = self.type_expr()?;
                // `|` after any other type expression → E0014 (R-M2-3)
                if matches!(self.peek().kind, TokenKind::Pipe) {
                    let span = self.peek().span;
                    return Err(self.error(
                        Code::E0014,
                        span,
                        "`|` after a non-constructor type expression; \
                         constructor lists start with a bare name or leading `|`"
                            .into(),
                        None,
                    ));
                }
                Ok(Decl::TypeAbstract(TypeAbstractDecl {
                    span: Span {
                        file: decl_start.file,
                        start: decl_start.start,
                        end: underlying.span.end,
                    },
                    export,
                    doc,
                    name,
                    generics,
                    underlying,
                }))
            }
            // UpperIdent immediately followed by `(` → ADT first ctor with args
            TokenKind::UpperIdent(_) if matches!(self.nth(1).kind, TokenKind::LParen) => {
                let mut ctors = vec![self.ctor()?];
                while self.eat(&TokenKind::Pipe) {
                    ctors.push(self.ctor()?);
                }
                let end = ctors.last().map(|c| c.span.end).unwrap_or(name.span.end);
                Ok(Decl::TypeAdt(TypeAdtDecl {
                    span: Span {
                        file: decl_start.file,
                        start: decl_start.start,
                        end,
                    },
                    export,
                    doc,
                    name,
                    generics,
                    ctors,
                }))
            }
            // otherwise: parse type_expr; reinterpret bare Upper + `|` as ADT
            _ => {
                let te = self.type_expr()?;
                if matches!(self.peek().kind, TokenKind::Pipe) {
                    // Reinterpret only a bare UpperIdent Named with no args.
                    let reinterpretable = matches!(
                        &te.kind,
                        TypeExprKind::Named { args, .. } if args.is_empty()
                    );
                    if reinterpretable {
                        let TypeExprKind::Named {
                            name: ctor_name, ..
                        } = te.kind
                        else {
                            unreachable!("just matched Named");
                        };
                        let first = Ctor {
                            span: te.span,
                            name: ctor_name,
                            kind: CtorKind::Nullary,
                        };
                        let mut ctors = vec![first];
                        while self.eat(&TokenKind::Pipe) {
                            ctors.push(self.ctor()?);
                        }
                        let end = ctors.last().map(|c| c.span.end).unwrap_or(name.span.end);
                        return Ok(Decl::TypeAdt(TypeAdtDecl {
                            span: Span {
                                file: decl_start.file,
                                start: decl_start.start,
                                end,
                            },
                            export,
                            doc,
                            name,
                            generics,
                            ctors,
                        }));
                    }
                    // `|` after any other type expression → E0014
                    let span = self.peek().span;
                    return Err(self.error(
                        Code::E0014,
                        span,
                        "`|` after a non-constructor type expression; \
                         constructor lists start with a bare name or leading `|`"
                            .into(),
                        None,
                    ));
                }
                // Lone type expression (incl. bare Upper per R-M2-5) → abstract.
                Ok(Decl::TypeAbstract(TypeAbstractDecl {
                    span: Span {
                        file: decl_start.file,
                        start: decl_start.start,
                        end: te.span.end,
                    },
                    export,
                    doc,
                    name,
                    generics,
                    underlying: te,
                }))
            }
        }
    }

    /// Lookahead: `{ Upper, Upper, … } of` → ADT subset (R-ADT-SUBSET).
    fn is_subset_type_rhs(&self) -> bool {
        if !matches!(self.peek().kind, TokenKind::LBrace) {
            return false;
        }
        // `{` then UpperIdent (ctor) … `}` then `of` (LowerIdent).
        let mut i = 1usize;
        // skip optional leading whitespace tokens — tokens are already split
        if !matches!(self.nth(i).kind, TokenKind::UpperIdent(_)) {
            return false;
        }
        i += 1;
        loop {
            match &self.nth(i).kind {
                TokenKind::Comma => {
                    i += 1;
                    if !matches!(self.nth(i).kind, TokenKind::UpperIdent(_)) {
                        // trailing comma then `}` ok
                        if matches!(self.nth(i).kind, TokenKind::RBrace) {
                            i += 1;
                            break;
                        }
                        return false;
                    }
                    i += 1;
                }
                TokenKind::RBrace => {
                    i += 1;
                    break;
                }
                _ => return false,
            }
        }
        matches!(&self.nth(i).kind, TokenKind::LowerIdent(s) if s == "of")
    }

    fn finish_type_subset(
        &mut self,
        decl_start: Span,
        export: bool,
        doc: Vec<DocLine>,
        name: UpperName,
        generics: Vec<UpperName>,
    ) -> PResult<Decl> {
        if !generics.is_empty() {
            let span = generics[0].span;
            return Err(self.error(
                Code::E0011,
                span,
                "ADT subset types cannot have type parameters (R-ADT-SUBSET)".into(),
                Some("write `type Name = { Ctor, … } of Parent` without `<…>`".into()),
            ));
        }
        self.expect(&TokenKind::LBrace, "to start an ADT subset")?;
        let mut ctors = Vec::new();
        if !matches!(self.peek().kind, TokenKind::RBrace) {
            loop {
                ctors.push(self.expect_upper("as a constructor name in an ADT subset")?);
                if self.eat(&TokenKind::Comma) {
                    if matches!(self.peek().kind, TokenKind::RBrace) {
                        break;
                    }
                    continue;
                }
                break;
            }
        }
        let rbrace_tok = self.expect(&TokenKind::RBrace, "to close an ADT subset")?;
        // Contextual `of` (like import `from`).
        let of_tok = self.peek().clone();
        match &of_tok.kind {
            TokenKind::LowerIdent(s) if s == "of" => {
                self.bump();
            }
            _ => {
                return Err(self.error(
                    Code::E0011,
                    of_tok.span,
                    "expected `of` after `{ … }` in an ADT subset type".into(),
                    Some("write `type Name = { Ctor, … } of ParentAdt`".into()),
                ));
            }
        }
        let parent = self.type_expr()?;
        if ctors.is_empty() {
            return Err(self.error(
                Code::E0011,
                rbrace_tok.span,
                "ADT subset must list at least one constructor".into(),
                Some("write `{ Get, Head } of HttpMethod`".into()),
            ));
        }
        // Duplicate ctor names
        let mut seen = std::collections::HashSet::new();
        for c in &ctors {
            if !seen.insert(c.name.clone()) {
                return Err(self.error(
                    Code::E0011,
                    c.span,
                    format!("duplicate constructor `{}` in ADT subset", c.name),
                    None,
                ));
            }
        }
        Ok(Decl::TypeSubset(TypeSubsetDecl {
            span: Span {
                file: decl_start.file,
                start: decl_start.start,
                end: parent.span.end,
            },
            export,
            doc,
            name,
            ctors,
            parent,
        }))
    }

    /// One ADT constructor: Shape / Payload / Nullary (§3.3).
    fn ctor(&mut self) -> PResult<Ctor> {
        let name = self.expect_upper("as a constructor name")?;
        if !matches!(self.peek().kind, TokenKind::LParen) {
            return Ok(Ctor {
                span: name.span,
                name,
                kind: CtorKind::Nullary,
            });
        }

        let name_span = name.span;

        let (kind, end) = self.with_mode(NewlineMode::Skip, |p| {
            p.bump(); // `(`

            if matches!(p.peek().kind, TokenKind::RParen) {
                let span = p.peek().span;
                return Err(p.error(
                    Code::E0014,
                    span,
                    "constructor takes no empty parameter list".into(),
                    Some("write `Name` for a nullary constructor, not `Name()`".into()),
                ));
            }

            // Shape vs Payload by lookahead:
            //   LowerIdent + Colon → named field
            //   `private` + LowerIdent + Colon → private named field
            let is_named_field = match &p.peek().kind {
                TokenKind::LowerIdent(_) => matches!(p.nth(1).kind, TokenKind::Colon),
                TokenKind::Private => {
                    matches!(p.nth(1).kind, TokenKind::LowerIdent(_))
                        && matches!(p.nth(2).kind, TokenKind::Colon)
                }
                _ => false,
            };

            if is_named_field {
                let mut fields = Vec::new();
                loop {
                    let private = p.eat(&TokenKind::Private);
                    let field_name = p.expect_lower("as a constructor field name")?;
                    p.expect(&TokenKind::Colon, "after a constructor field name")?;
                    let ty = p.type_expr()?;
                    let span = Span {
                        file: field_name.span.file,
                        start: field_name.span.start,
                        end: ty.span.end,
                    };
                    fields.push(CtorField {
                        span,
                        private,
                        name: field_name,
                        ty,
                    });
                    if p.eat(&TokenKind::Comma) {
                        if matches!(p.peek().kind, TokenKind::RParen) {
                            break;
                        }
                        // After comma: must continue with another named field.
                        let next_named = match &p.peek().kind {
                            TokenKind::LowerIdent(_) => {
                                matches!(p.nth(1).kind, TokenKind::Colon)
                            }
                            TokenKind::Private => {
                                matches!(p.nth(1).kind, TokenKind::LowerIdent(_))
                                    && matches!(p.nth(2).kind, TokenKind::Colon)
                            }
                            _ => false,
                        };
                        if !next_named {
                            let span = p.peek().span;
                            return Err(p.error(
                                Code::E0014,
                                span,
                                "constructor parameters must be either all named \
                                 (shape form) or exactly one unnamed type \
                                 (payload form); §3.3 defines two forms"
                                    .into(),
                                None,
                            ));
                        }
                        continue;
                    }
                    break;
                }
                let end_tok = p.expect(&TokenKind::RParen, "to close constructor parameters")?;
                // Shape is never empty (we rejected `()` and always pushed ≥1).
                debug_assert!(!fields.is_empty());
                Ok((CtorKind::Shape(fields), end_tok.span.end))
            } else {
                // Payload path: exactly one unnamed type expression.
                let ty = p.type_expr()?;
                if p.eat(&TokenKind::Comma) {
                    // Trailing comma before `)` is legal (R-M2-14); anything else is
                    // two-forms (E0014).
                    if !matches!(p.peek().kind, TokenKind::RParen) {
                        let span = p.peek().span;
                        return Err(p.error(
                            Code::E0014,
                            span,
                            "constructor parameters must be either all named \
                             (shape form) or exactly one unnamed type \
                             (payload form); §3.3 defines two forms"
                                .into(),
                            None,
                        ));
                    }
                }
                let end_tok = p.expect(&TokenKind::RParen, "to close constructor parameters")?;
                Ok((CtorKind::Payload(ty), end_tok.span.end))
            }
        })?;

        Ok(Ctor {
            span: Span {
                file: name_span.file,
                start: name_span.start,
                end,
            },
            name,
            kind,
        })
    }

    // ─────────────────────────── extern blocks ───────────────────────────

    /// After `extern` keyword. Keep mode for members; return type required.
    /// `decl_start` covers `export` if present; `extern_kw` is the `extern` token.
    fn extern_decl(
        &mut self,
        decl_start: Span,
        _extern_kw: Span,
        doc: Vec<DocLine>,
    ) -> PResult<ExternDecl> {
        let module = self.expect_string("as the extern module specifier")?;
        self.expect(&TokenKind::LBrace, "to open an extern block")?;

        let fns = self.with_mode(NewlineMode::Keep, |p| {
            let mut fns = Vec::new();
            loop {
                while matches!(p.peek().kind, TokenKind::Newline) {
                    p.bump();
                }
                if matches!(p.peek().kind, TokenKind::RBrace | TokenKind::Eof) {
                    break;
                }

                // R-M2-39 / R-M2-15: member doc attachment commits only on
                // success. First-error aborts the whole extern, so restore
                // tombstones on Abort (also covered by `decl`'s mark).
                // `doc_cursor` is not rewound — same rationale as `decl`.
                let tombstone_mark = p.attached_trivia.len();
                match p.extern_fn_member() {
                    Ok(f) => fns.push(f),
                    Err(e) => {
                        p.attached_trivia.truncate(tombstone_mark);
                        return Err(e);
                    }
                }
                // PLAN.md item 11: extern-block signatures are newline-separated.
                // First-error-per-construct: abort the whole extern (do not recover).
                if !matches!(
                    p.peek().kind,
                    TokenKind::Newline | TokenKind::RBrace | TokenKind::Eof
                ) {
                    let span = p.peek().span;
                    return Err(p.error(
                        Code::E0011,
                        span,
                        "expected a newline between extern signatures".into(),
                        None,
                    ));
                }
            }
            Ok(fns)
        })?;

        let end_tok = self.expect(&TokenKind::RBrace, "to close an extern block")?;
        Ok(ExternDecl {
            span: Span {
                file: decl_start.file,
                start: decl_start.start,
                end: end_tok.span.end,
            },
            doc,
            module,
            fns,
        })
    }

    /// One `function` signature inside an extern block (after newlines skipped).
    /// Caller handles `attached_trivia` mark/truncate around this call (R-M2-39).
    fn extern_fn_member(&mut self) -> PResult<ExternFn> {
        let member_start = self.peek().span;
        let member_doc = self.take_doc_run(member_start);

        self.expect(&TokenKind::Function, "in an extern block member")?;
        let fn_start = member_start;
        let foreign_name = self.expect_lower("as the foreign function name")?;
        let rename = if self.eat(&TokenKind::As) {
            Some(self.expect_lower("as the Ono-side rename")?)
        } else {
            None
        };

        // Polymorphic externs are allowed (stdlib in `.ono` + host shim).
        let generics = if matches!(self.peek().kind, TokenKind::Lt) {
            self.generic_params()?
        } else {
            Vec::new()
        };

        self.expect(&TokenKind::LParen, "to open extern function parameters")?;
        let params = self.with_mode(NewlineMode::Skip, |p| {
            let mut params = Vec::new();
            if !matches!(p.peek().kind, TokenKind::RParen) {
                loop {
                    let label = p.expect_lower("as an extern parameter label")?;
                    p.expect(&TokenKind::Colon, "after an extern parameter label")?;
                    let ty = p.type_expr()?;
                    let span = Span {
                        file: label.span.file,
                        start: label.span.start,
                        end: ty.span.end,
                    };
                    params.push(Param { span, label, ty });
                    if p.eat(&TokenKind::Comma) {
                        if matches!(p.peek().kind, TokenKind::RParen) {
                            break;
                        }
                        continue;
                    }
                    break;
                }
            }
            p.expect(&TokenKind::RParen, "to close extern function parameters")?;
            Ok(params)
        })?;

        if !matches!(self.peek().kind, TokenKind::Colon) {
            let found = describe_kind(&self.peek().kind);
            let span = self.peek().span;
            return Err(self.error(
                Code::E0011,
                span,
                format!(
                    "extern signatures must declare a return type \
                     (expected `:`, found {found})"
                ),
                None,
            ));
        }
        self.bump(); // `:`
        let return_type = self.type_expr()?;
        let span = Span {
            file: fn_start.file,
            start: fn_start.start,
            end: return_type.span.end,
        };
        Ok(ExternFn {
            span,
            doc: member_doc,
            foreign_name,
            rename,
            generics,
            params,
            return_type,
        })
    }
}

#[cfg(test)]
mod tests {
    use crate::ast::{
        BinaryOp, BlockItem, CtorKind, Decl, ElseBranch, ExprKind, RecordItem, TypeExprKind,
    };
    use crate::diag::{Code, FileId, SourceFile, SourceFileInput};
    use crate::lexer::lex;
    use crate::parser::test_util::*;
    use crate::parser::{Abort, Parser};
    use crate::token::TokenKind;

    // ─────────────────────────── T2: types & extern ───────────────────────────

    #[test]
    fn type_record_rhs_abstract() {
        let out = parse_src("type Token = { hash: String, expires: Int }\n");
        let t = type_abstract(&out);
        assert_eq!(t.name.name, "Token");
        match &t.underlying.kind {
            TypeExprKind::Record(fields) => {
                assert_eq!(fields.len(), 2);
                assert_eq!(fields[0].name.name, "hash");
                named_ty(&fields[0].ty, "String");
                assert_eq!(fields[1].name.name, "expires");
                named_ty(&fields[1].ty, "Int");
            }
            other => panic!("expected Record, got {other:?}"),
        }
    }

    #[test]
    fn type_handler_function_rhs_verbatim() {
        // ono-spec.md §3.4 line 333, verbatim.
        let out = parse_src("type Handler = (Request) => AsyncResult<Response, HttpError>\n");
        let t = type_abstract(&out);
        assert_eq!(t.name.name, "Handler");
        match &t.underlying.kind {
            TypeExprKind::Function { params, ret } => {
                assert_eq!(params.len(), 1);
                named_ty(&params[0], "Request");
                match &ret.kind {
                    TypeExprKind::Named { name, args } => {
                        assert_eq!(name.name, "AsyncResult");
                        assert_eq!(args.len(), 2);
                        named_ty(&args[0], "Response");
                        named_ty(&args[1], "HttpError");
                    }
                    other => panic!("expected Named AsyncResult, got {other:?}"),
                }
            }
            other => panic!("expected Function, got {other:?}"),
        }
    }

    #[test]
    fn type_int_rhs_abstract() {
        let out = parse_src("type X = Int\n");
        let t = type_abstract(&out);
        assert_eq!(t.name.name, "X");
        assert!(matches!(t.underlying.kind, TypeExprKind::Named { .. }));
    }

    #[test]
    fn type_zero_param_function() {
        let out = parse_src("type F = () => Int\n");
        let t = type_abstract(&out);
        match &t.underlying.kind {
            TypeExprKind::Function { params, ret } => {
                assert!(params.is_empty());
                assert!(matches!(ret.kind, TypeExprKind::Named { .. }));
            }
            other => panic!("expected Function, got {other:?}"),
        }
    }

    #[test]
    fn type_lone_bare_upper_is_abstract_r_m2_5() {
        // R-M2-5: `type Plan = Free` is abstract, never a one-nullary ADT.
        let out = parse_src("type Plan = Free\n");
        let t = type_abstract(&out);
        assert_eq!(t.name.name, "Plan");
        named_ty(&t.underlying, "Free");
        assert!(matches!(
            &t.underlying.kind,
            TypeExprKind::Named { args, .. } if args.is_empty()
        ));
    }

    #[test]
    fn type_reinterpret_bare_upper_then_pipe() {
        // R-M2-3: bare Upper then `|` → nullary first ctor + continue ADT.
        let out = parse_src("type Opt = None | Some(Int)\n");
        let t = type_adt(&out);
        assert_eq!(t.name.name, "Opt");
        assert_eq!(t.ctors.len(), 2);
        assert_eq!(t.ctors[0].name.name, "None");
        assert!(matches!(t.ctors[0].kind, CtorKind::Nullary));
        assert_eq!(t.ctors[1].name.name, "Some");
        match &t.ctors[1].kind {
            CtorKind::Payload(te) => {
                named_ty(te, "Int");
            }
            other => panic!("expected Payload, got {other:?}"),
        }
    }

    #[test]
    fn type_upper_paren_shape_ctors() {
        let out = parse_src("type Shape = Circle(radius: Float) | Rect(w: Float, h: Float)\n");
        let t = type_adt(&out);
        assert_eq!(t.ctors.len(), 2);
        assert_eq!(t.ctors[0].name.name, "Circle");
        match &t.ctors[0].kind {
            CtorKind::Shape(fields) => {
                assert_eq!(fields.len(), 1);
                assert_eq!(fields[0].name.name, "radius");
                named_ty(&fields[0].ty, "Float");
            }
            other => panic!("expected Shape, got {other:?}"),
        }
        assert_eq!(t.ctors[1].name.name, "Rect");
        match &t.ctors[1].kind {
            CtorKind::Shape(fields) => {
                assert_eq!(fields.len(), 2);
                assert_eq!(fields[0].name.name, "w");
                assert_eq!(fields[1].name.name, "h");
            }
            other => panic!("expected Shape, got {other:?}"),
        }
    }

    #[test]
    fn type_leading_pipe_single_line() {
        let out = parse_src("type Shape = | Circle(radius: Float) | Rect(w: Float, h: Float)\n");
        let t = type_adt(&out);
        assert_eq!(t.ctors.len(), 2);
        assert_eq!(t.ctors[0].name.name, "Circle");
        assert_eq!(t.ctors[1].name.name, "Rect");
    }

    #[test]
    fn type_leading_pipe_multi_line_via_lexer_suppression() {
        // §2.4 suppression already deleted Newlines before `|` — no parser
        // Newline handling needed.
        let out =
            parse_src("type Shape =\n  | Circle(radius: Float)\n  | Rect(w: Float, h: Float)\n");
        let t = type_adt(&out);
        assert_eq!(
            t.ctors.len(),
            2,
            "multi-line leading-`|` must yield 2 ctors"
        );
        assert_eq!(t.ctors[0].name.name, "Circle");
        assert_eq!(t.ctors[1].name.name, "Rect");
    }

    #[test]
    fn type_all_three_ctor_forms() {
        let out = parse_src("type T = None | Some(Int) | Point(x: Int, y: Int)\n");
        let t = type_adt(&out);
        assert_eq!(t.ctors.len(), 3);
        assert!(matches!(t.ctors[0].kind, CtorKind::Nullary));
        assert!(matches!(t.ctors[1].kind, CtorKind::Payload(_)));
        assert!(matches!(t.ctors[2].kind, CtorKind::Shape(_)));
    }

    #[test]
    fn type_generic_record_and_abstract() {
        let out = parse_src("type Pair<A, B> = { first: A, second: B }\n");
        let t = type_abstract(&out);
        assert_eq!(t.name.name, "Pair");
        assert_eq!(t.generics.len(), 2);
        assert_eq!(t.generics[0].name, "A");
        assert_eq!(t.generics[1].name, "B");
        match &t.underlying.kind {
            TypeExprKind::Record(fields) => {
                assert_eq!(fields.len(), 2);
                named_ty(&fields[0].ty, "A");
                named_ty(&fields[1].ty, "B");
            }
            other => panic!("expected Record, got {other:?}"),
        }

        let out = parse_src("type Tagged<T> = T\n");
        let t = type_abstract(&out);
        assert_eq!(t.name.name, "Tagged");
        assert_eq!(t.generics.len(), 1);
        assert_eq!(t.generics[0].name, "T");
        named_ty(&t.underlying, "T");
    }

    #[test]
    fn type_nested_generics_two_gt_tokens() {
        let out = parse_src("type X = List<List<Int>>\n");
        let t = type_abstract(&out);
        match &t.underlying.kind {
            TypeExprKind::Named { name, args } => {
                assert_eq!(name.name, "List");
                assert_eq!(args.len(), 1);
                match &args[0].kind {
                    TypeExprKind::Named { name, args } => {
                        assert_eq!(name.name, "List");
                        assert_eq!(args.len(), 1);
                        named_ty(&args[0], "Int");
                    }
                    other => panic!("expected inner List, got {other:?}"),
                }
            }
            other => panic!("expected outer List, got {other:?}"),
        }
    }

    #[test]
    fn named_type_span_includes_closing_gt() {
        // BUG 1: Named TypeExpr spans must cover the closing `>`.
        let src = "type X = List<Int>\n";
        let out = parse_src(src);
        let t = type_abstract(&out);
        let slice = &src[t.underlying.span.start as usize..t.underlying.span.end as usize];
        assert_eq!(slice, "List<Int>");

        let src = "type Y = Map<String, List<Int>>\n";
        let out = parse_src(src);
        let t = type_abstract(&out);
        let outer = &src[t.underlying.span.start as usize..t.underlying.span.end as usize];
        assert_eq!(outer, "Map<String, List<Int>>");
        match &t.underlying.kind {
            TypeExprKind::Named { name, args } => {
                assert_eq!(name.name, "Map");
                assert_eq!(args.len(), 2);
                let inner = &src[args[1].span.start as usize..args[1].span.end as usize];
                assert_eq!(inner, "List<Int>");
            }
            other => panic!("expected Named Map, got {other:?}"),
        }
    }

    #[test]
    fn ge_split_in_type_args() {
        // R-M2-20: `List<Int>=` — Ge closes type args as Gt; leftover Eq.
        let src = "List<Int>= x";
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
        let te = match p.type_expr() {
            Ok(te) => te,
            Err(Abort) => panic!("type_expr failed: {:?}", p.diags),
        };
        match &te.kind {
            TypeExprKind::Named { name, args } => {
                assert_eq!(name.name, "List");
                assert_eq!(args.len(), 1);
                named_ty(&args[0], "Int");
            }
            other => panic!("expected Named List, got {other:?}"),
        }
        // Span covers through the `>` character (first byte of `>=`).
        // "List<Int>=" → `>` at index 8; exclusive end is 9.
        assert_eq!(te.span.end, 9);
        assert_eq!(
            &src[te.span.start as usize..te.span.end as usize],
            "List<Int>"
        );
        let next = p.peek();
        assert!(
            matches!(next.kind, TokenKind::Eq),
            "next token should be synthesized Eq, got {:?}",
            next.kind
        );
        // Ge was bytes of `>=`; Eq is the second byte only.
        assert_eq!(
            next.span.end - next.span.start,
            1,
            "Eq span must be exactly one byte"
        );
        // "List<Int>=" → Ge starts at index 8 (`>`), Eq at 9.
        assert_eq!(next.span.start, 9);
        assert_eq!(next.span.end, 10);
        assert!(p.diags.is_empty(), "no diagnostics: {:?}", p.diags);
    }

    #[test]
    fn empty_type_args_and_generic_params_rejected() {
        for (src, msg_substr) in [
            ("let x: List<> = y\n", "type-argument lists cannot be empty"),
            (
                "type Box<> = Int\n",
                "generic parameter lists cannot be empty",
            ),
            (
                "function f<>(): Int { 0 }\n",
                "generic parameter lists cannot be empty",
            ),
        ] {
            let out = parse_src(src);
            assert_eq!(
                out.diagnostics().len(),
                1,
                "expected exactly one diagnostic for {src:?}, got {:?}",
                out.diagnostics()
            );
            let d = &out.diagnostics()[0];
            assert_eq!(d.code, Code::E0011, "src={src:?}");
            assert!(
                d.message.contains(msg_substr),
                "src={src:?}: message {:?} missing {msg_substr:?}",
                d.message
            );
        }
    }

    #[test]
    fn module_qualified_lower_is_e0011_not_fabricated_e0026() {
        // BUG 2: `mymod.value` must not invent `T` / E0026.
        let out = parse_src("let x: mymod.value = 1\n");
        assert!(
            out.diagnostics().iter().any(|d| d.code == Code::E0011),
            "expected E0011, got {:?}",
            out.diagnostics()
        );
        assert!(
            out.diagnostics().iter().all(|d| d.code != Code::E0026),
            "must not emit E0026 for lowercase after `.`: {:?}",
            out.diagnostics()
        );
        assert!(
            out.diagnostics()
                .iter()
                .all(|d| !d.message.contains("mymod.T") && !d.message.contains("`T`")),
            "must not fabricate type name T: {:?}",
            out.diagnostics()
        );

        // Upper after `.` still E0026 with the real name.
        let out = parse_src("let x: mymod.Shape = y\n");
        let d = out
            .diagnostics
            .iter()
            .find(|d| d.code == Code::E0026)
            .expect("expected E0026");
        assert!(
            d.message.contains("mymod.Shape"),
            "message should name Shape: {}",
            d.message
        );
    }

    #[test]
    fn neg_pipe_after_generic_type() {
        let out = parse_src("type X = List<Int> | Y\n");
        assert!(
            out.diagnostics().iter().any(|d| d.code == Code::E0014),
            "expected E0014, got {:?}",
            out.diagnostics()
        );
    }

    #[test]
    fn neg_paren_type_without_arrow() {
        let out = parse_src("type X = (Int)\n");
        let d = out
            .diagnostics
            .iter()
            .find(|d| d.code == Code::E0014)
            .expect("expected E0014");
        assert!(
            d.message.contains("parenthesized") || d.message.contains("=>"),
            "message should name parenthesized/=> rule, got: {}",
            d.message
        );
    }

    #[test]
    fn neg_ctor_empty_parens() {
        let out = parse_src("type X = Circle()\n");
        let d = out
            .diagnostics
            .iter()
            .find(|d| d.code == Code::E0014)
            .expect("expected E0014");
        assert!(
            d.message.contains("empty") || d.message.contains("nullary"),
            "message should reject empty ctor params, got: {}",
            d.message
        );
    }

    #[test]
    fn neg_ctor_mixed_named_unnamed() {
        let out = parse_src("type X = C(a: Int, Float)\n");
        let d = out
            .diagnostics
            .iter()
            .find(|d| d.code == Code::E0014)
            .expect("expected E0014");
        assert!(
            d.message.contains("two forms")
                || d.message.contains("shape")
                || d.message.contains("payload")
                || d.message.contains("§3.3"),
            "message should cite §3.3 two forms, got: {}",
            d.message
        );
    }

    #[test]
    fn neg_module_qualified_type_e0026() {
        let out = parse_src("type X = http.HttpError\n");
        let d = out
            .diagnostics
            .iter()
            .find(|d| d.code == Code::E0026)
            .expect("expected E0026");
        let hint = d.hint.as_deref().unwrap_or("");
        assert!(
            hint.contains("import") && hint.contains("type") && hint.contains("HttpError"),
            "hint should be import {{ type HttpError }} form, got: {hint:?}; msg: {}",
            d.message
        );
        // Must NOT be a generic E0011.
        assert!(
            !out.diagnostics().iter().any(|d| d.code == Code::E0011),
            "must not fall through to E0011, got {:?}",
            out.diagnostics()
        );
    }

    #[test]
    fn extern_block_dom_shim_verbatim() {
        // ono-spec.md §12.2 :1121-1125, fence interior.
        let out = parse_src(
            r#"extern "./dom-shim.js" {
  function querySelector(selector: String): Option<Element>   // the DOM spec's type,
  function inputValue(node: InputElement): String             // declared as such
  function setText as shimSetText(node: Element, text: String): Int   // `as` rename
}
"#,
        );
        assert!(
            out.diagnostics().is_empty(),
            "unexpected diagnostics: {:?}",
            out.diagnostics()
        );
        assert_eq!(out.module().decls.len(), 1);
        match &out.module().decls[0] {
            Decl::Extern(e) => {
                assert_eq!(e.module.value, "./dom-shim.js");
                assert_eq!(e.fns.len(), 3);
                assert_eq!(e.fns[0].foreign_name.name, "querySelector");
                assert!(e.fns[0].rename.is_none());
                assert_eq!(e.fns[0].params.len(), 1);
                assert_eq!(e.fns[0].params[0].label.name, "selector");
                match &e.fns[0].return_type.kind {
                    TypeExprKind::Named { name, args } => {
                        assert_eq!(name.name, "Option");
                        assert_eq!(args.len(), 1);
                        named_ty(&args[0], "Element");
                    }
                    other => panic!("expected Option<Element>, got {other:?}"),
                }
                assert_eq!(e.fns[1].foreign_name.name, "inputValue");
                assert_eq!(e.fns[1].params[0].label.name, "node");
                named_ty(&e.fns[1].return_type, "String");
                assert_eq!(e.fns[2].foreign_name.name, "setText");
                match &e.fns[2].rename {
                    Some(r) => assert_eq!(r.name, "shimSetText"),
                    None => panic!("expected rename shimSetText"),
                }
                assert_eq!(e.fns[2].params.len(), 2);
                assert_eq!(e.fns[2].params[0].label.name, "node");
                assert_eq!(e.fns[2].params[1].label.name, "text");
                assert!(matches!(
                    e.fns[2].return_type.kind,
                    TypeExprKind::Named { .. }
                ));
            }
            other => panic!("expected Extern, got {other:?}"),
        }
    }

    #[test]
    fn extern_block_luxon_verbatim() {
        // §12.2 extern — concrete return type (Dynamic removed, R-NO-DYNAMIC).
        let out = parse_src(
            r#"extern "luxon" {
  function fromISO(s: String): String
}
"#,
        );
        assert!(
            out.diagnostics().is_empty(),
            "unexpected diagnostics: {:?}",
            out.diagnostics()
        );
        match &out.module().decls[0] {
            Decl::Extern(e) => {
                assert_eq!(e.module.value, "luxon");
                assert_eq!(e.fns.len(), 1);
                assert_eq!(e.fns[0].foreign_name.name, "fromISO");
                assert_eq!(e.fns[0].params[0].label.name, "s");
                named_ty(&e.fns[0].return_type, "String");
            }
            other => panic!("expected Extern, got {other:?}"),
        }
    }

    #[test]
    fn neg_extern_missing_return_type() {
        let out = parse_src("extern \"m\" { function f() }\n");
        let d = out
            .diagnostics
            .iter()
            .find(|d| d.code == Code::E0011)
            .expect("expected E0011");
        assert!(
            d.message.contains("return type"),
            "message should name the return-type requirement, got: {}",
            d.message
        );
    }

    #[test]
    fn neg_extern_members_require_newline() {
        // PLAN.md item 11: extern signatures are newline-separated.
        // One-liner with two members must not parse as two valid signatures.
        let out = parse_src("extern \"m\" { function a(): Int function b(): Int }\n");
        let e0011: Vec<_> = out
            .diagnostics
            .iter()
            .filter(|d| d.code == Code::E0011)
            .collect();
        assert_eq!(
            e0011.len(),
            1,
            "expected exactly one E0011, got {:?}",
            out.diagnostics()
        );
        assert!(
            e0011[0].message.contains("extern signatures")
                || e0011[0].message.contains("newline between extern"),
            "message should require newline between extern signatures, got: {}",
            e0011[0].message
        );
    }

    #[test]
    fn export_extern_e0022_and_still_in_ast() {
        let out = parse_src("export extern \"m\" { function f(): Int }\n");
        assert!(
            out.diagnostics().iter().any(|d| d.code == Code::E0022),
            "expected E0022, got {:?}",
            out.diagnostics()
        );
        assert!(
            out.module()
                .decls
                .iter()
                .any(|d| matches!(d, Decl::Extern(_))),
            "extern decl must still land in the AST, got {:?}",
            out.module().decls
        );
        match &out.module().decls[0] {
            Decl::Extern(e) => {
                assert_eq!(e.module.value, "m");
                assert_eq!(e.fns.len(), 1);
                assert_eq!(e.fns[0].foreign_name.name, "f");
                assert!(matches!(
                    e.fns[0].return_type.kind,
                    TypeExprKind::Named { .. }
                ));
            }
            other => panic!("expected Extern, got {other:?}"),
        }
    }

    #[test]
    fn type_nesting_depth_e0024() {
        let mut src = String::from("type X = ");
        for _ in 0..600 {
            src.push_str("List<");
        }
        src.push_str("Int");
        for _ in 0..600 {
            src.push('>');
        }
        src.push('\n');
        let out = parse_src(&src);
        assert!(
            out.diagnostics().iter().any(|d| d.code == Code::E0024),
            "expected E0024 nesting too deep, got {:?}",
            out.diagnostics()
        );
    }

    // ─────────────────────────── module-level let (pulled from T6) ───────

    #[test]
    fn module_let_plain_int() {
        let out = parse_src("let x = 1\n");
        let l = let_decl_of(&out);
        assert!(!l.export);
        assert!(l.doc.is_empty());
        assert_eq!(l.name.name, "x");
        assert!(l.annotation.is_none());
        assert_int(&l.value, 1);
    }

    #[test]
    fn module_let_export_annotated() {
        // §3.4 shape: `export let decoder: Decoder<UserId> = d`
        let out = parse_src("export let decoder: Decoder<UserId> = d\n");
        let l = let_decl_of(&out);
        assert!(l.export);
        assert_eq!(l.name.name, "decoder");
        match l.annotation.as_ref() {
            Some(te) => match &te.kind {
                TypeExprKind::Named { name, args } => {
                    assert_eq!(name.name, "Decoder");
                    assert_eq!(args.len(), 1);
                    named_ty(&args[0], "UserId");
                }
                other => panic!("expected Named Decoder, got {other:?}"),
            },
            None => panic!("expected annotation"),
        }
        assert_var(&l.value, "d");
    }

    #[test]
    fn module_let_record_and_if_values() {
        // T5 graph reachable from parse(): record literal and if-expression values.
        let out = parse_src("let x = { a: 1 }\n");
        let l = let_decl_of(&out);
        assert_eq!(l.name.name, "x");
        match &l.value.kind {
            ExprKind::Record(items) => {
                assert_eq!(items.len(), 1);
                match &items[0] {
                    RecordItem::Field { name, value } => {
                        assert_eq!(name.name, "a");
                        assert_int(value, 1);
                    }
                    other => panic!("expected Field, got {other:?}"),
                }
            }
            other => panic!("expected Record, got {other:?}"),
        }

        let out = parse_src("let y = if (c) { 1 } else { 2 }\n");
        let l = let_decl_of(&out);
        assert_eq!(l.name.name, "y");
        match &l.value.kind {
            ExprKind::If(ifx) => {
                assert_var(&ifx.cond, "c");
                // then/else are blocks ending with Int
                assert_eq!(ifx.then.items.len(), 1);
                match &ifx.then.items[0] {
                    BlockItem::Expr(e) => assert_int(e, 1),
                    other => panic!("expected then Expr, got {other:?}"),
                }
                match &ifx.else_ {
                    Some(ElseBranch::Block(b)) => {
                        assert_eq!(b.items.len(), 1);
                        match &b.items[0] {
                            BlockItem::Expr(e) => assert_int(e, 2),
                            other => panic!("expected else Expr, got {other:?}"),
                        }
                    }
                    other => panic!("expected Some(else Block), got {other:?}"),
                }
            }
            other => panic!("expected If, got {other:?}"),
        }
    }

    #[test]
    fn module_let_ge_split_annotation_and_comparison() {
        // R-M2-20 Ge-split at decl level: `let x: List<Int>= []`
        let src = "let x: List<Int>= []\n";
        let out = parse_src(src);
        let l = let_decl_of(&out);
        assert_eq!(l.name.name, "x");
        match l.annotation.as_ref() {
            Some(te) => {
                match &te.kind {
                    TypeExprKind::Named { name, args } => {
                        assert_eq!(name.name, "List");
                        assert_eq!(args.len(), 1);
                        named_ty(&args[0], "Int");
                    }
                    other => panic!("expected List, got {other:?}"),
                }
                // Annotation span covers through the `>` of the Ge-split.
                let slice = &src[te.span.start as usize..te.span.end as usize];
                assert_eq!(slice, "List<Int>");
            }
            None => panic!("expected annotation"),
        }
        match &l.value.kind {
            ExprKind::List(items) => assert!(items.is_empty()),
            other => panic!("expected empty List, got {other:?}"),
        }

        // Ge untouched in expression context: `let z = a >= b`
        let out = parse_src("let z = a >= b\n");
        let l = let_decl_of(&out);
        assert_eq!(l.name.name, "z");
        match &l.value.kind {
            ExprKind::Binary {
                op: BinaryOp::Ge,
                lhs,
                rhs,
            } => {
                assert_var(lhs, "a");
                assert_var(rhs, "b");
            }
            other => panic!("expected Ge comparison, got {other:?}"),
        }
    }

    #[test]
    fn module_let_destructure_is_e0011() {
        // DECISIONS.md / M1 owed negative: plain-name rule at module level.
        let out = parse_src("export let { a, b } = p\n");
        let d = out
            .diagnostics
            .iter()
            .find(|d| d.code == Code::E0011)
            .expect("expected E0011");
        let blob = format!("{} {}", d.message, d.hint.as_deref().unwrap_or(""));
        assert!(
            blob.contains("plain name") || blob.contains("destructur"),
            "E0011 should name the module-level plain-name rule, got: {blob}"
        );
        assert!(
            out.module().decls.is_empty(),
            "failed destructure must not produce a Let decl, got {:?}",
            out.module().decls
        );
    }

    #[test]
    fn module_let_value_then_bare_paren_is_e0013() {
        // §2.4: `let x = f` NEWLINE `(y)` — `(` is not a continuation token.
        // The let takes value `f`; `(y)` is a bare expression at module level.
        // After the let, peek IS Newline, so the item-separator check is silent.
        let out = parse_src("let x = f\n(y)\n");
        assert!(
            out.diagnostics().iter().any(|d| d.code == Code::E0013),
            "expected E0013 for bare (y) at module level, got {:?}",
            out.diagnostics()
        );
        assert!(
            !out.diagnostics().iter().any(
                |d| d.code == Code::E0011 && d.message.contains("newline between declarations")
            ),
            "must not emit separator E0011 when a newline is present, got {:?}",
            out.diagnostics()
        );
        assert_eq!(out.module().decls.len(), 1);
        match &out.module().decls[0] {
            Decl::Let(l) => {
                assert_eq!(l.name.name, "x");
                assert_var(&l.value, "f");
            }
            other => panic!("expected Let with value f, got {other:?}"),
        }
    }

    #[test]
    fn module_decls_require_newline() {
        // PLAN.md item 11: declarations at module level are newline-separated.
        let out = parse_src("let x = 1 let y = 2");
        let e0011: Vec<_> = out
            .diagnostics
            .iter()
            .filter(|d| d.code == Code::E0011)
            .collect();
        assert_eq!(
            e0011.len(),
            1,
            "expected exactly one E0011, got {:?}",
            out.diagnostics()
        );
        assert!(
            e0011[0].message.contains("newline between declarations"),
            "message should require newline between declarations, got: {}",
            e0011[0].message
        );
        assert_eq!(
            out.module().decls.len(),
            1,
            "first let must be kept, got {:?}",
            out.module().decls
        );
        match &out.module().decls[0] {
            Decl::Let(l) => {
                assert_eq!(l.name.name, "x");
                assert_int(&l.value, 1);
            }
            other => panic!("expected Let(x = 1), got {other:?}"),
        }
    }

    // ─────────────────────────── T6: function / test / docs / spec17 ───────

    fn function_decl_of(out: &crate::parser::ParseOutput) -> &crate::ast::FunctionDecl {
        assert!(
            out.diagnostics().is_empty(),
            "unexpected diagnostics: {:?}",
            out.diagnostics()
        );
        assert_eq!(out.module().decls.len(), 1);
        match &out.module().decls[0] {
            Decl::Function(f) => f,
            other => panic!("expected Function, got {other:?}"),
        }
    }

    fn test_decl_of(out: &crate::parser::ParseOutput) -> &crate::ast::TestDecl {
        assert!(
            out.diagnostics().is_empty(),
            "unexpected diagnostics: {:?}",
            out.diagnostics()
        );
        assert_eq!(out.module().decls.len(), 1);
        match &out.module().decls[0] {
            Decl::Test(t) => t,
            other => panic!("expected Test, got {other:?}"),
        }
    }

    #[test]
    fn function_add_ast() {
        let out = parse_src("function add(a: Int, b: Int): Int { a + b }\n");
        let f = function_decl_of(&out);
        assert!(!f.export);
        assert!(!f.is_async);
        assert!(f.doc.is_empty());
        assert_eq!(f.name.name, "add");
        assert!(f.generics.is_empty());
        assert_eq!(f.params.len(), 2);
        assert_eq!(f.params[0].label.name, "a");
        named_ty(&f.params[0].ty, "Int");
        assert_eq!(f.params[1].label.name, "b");
        named_ty(&f.params[1].ty, "Int");
        match f.return_type.as_ref() {
            Some(te) => named_ty(te, "Int"),
            None => panic!("expected return type Int"),
        };
        assert_eq!(f.body.items.len(), 1);
        match &f.body.items[0] {
            BlockItem::Expr(e) => match &e.kind {
                ExprKind::Binary {
                    op: BinaryOp::Add,
                    lhs,
                    rhs,
                } => {
                    assert_var(lhs, "a");
                    assert_var(rhs, "b");
                }
                other => panic!("expected a + b, got {other:?}"),
            },
            other => panic!("expected body Expr, got {other:?}"),
        }
    }

    #[test]
    fn function_generic_map_with_fn_typed_param() {
        // §3.6 / :424-425 shape: generic + function-typed param annotation.
        let out =
            parse_src("function map<T, U>(list: List<T>, transform: (T) => U): List<U> { x }\n");
        let f = function_decl_of(&out);
        assert_eq!(f.name.name, "map");
        assert_eq!(f.generics.len(), 2);
        assert_eq!(f.generics[0].name, "T");
        assert_eq!(f.generics[1].name, "U");
        assert_eq!(f.params.len(), 2);
        assert_eq!(f.params[0].label.name, "list");
        match &f.params[0].ty.kind {
            TypeExprKind::Named { name, args } => {
                assert_eq!(name.name, "List");
                assert_eq!(args.len(), 1);
                named_ty(&args[0], "T");
            }
            other => panic!("expected List<T>, got {other:?}"),
        }
        assert_eq!(f.params[1].label.name, "transform");
        match &f.params[1].ty.kind {
            TypeExprKind::Function { params, ret } => {
                assert_eq!(params.len(), 1);
                named_ty(&params[0], "T");
                named_ty(ret, "U");
            }
            other => panic!("expected (T) => U, got {other:?}"),
        }
        match f.return_type.as_ref() {
            Some(te) => match &te.kind {
                TypeExprKind::Named { name, args } => {
                    assert_eq!(name.name, "List");
                    assert_eq!(args.len(), 1);
                    named_ty(&args[0], "U");
                }
                other => panic!("expected List<U>, got {other:?}"),
            },
            None => panic!("expected return type"),
        }
        assert_eq!(f.body.items.len(), 1);
        match &f.body.items[0] {
            BlockItem::Expr(e) => assert_var(e, "x"),
            other => panic!("expected body Expr x, got {other:?}"),
        }
    }

    #[test]
    fn function_async_is_async_true() {
        let out = parse_src("async function f(): AsyncResult<Int, Err> { 0 }\n");
        let f = function_decl_of(&out);
        assert!(f.is_async);
        assert!(!f.export);
        assert_eq!(f.name.name, "f");
        assert!(f.params.is_empty());
        match f.return_type.as_ref() {
            Some(te) => match &te.kind {
                TypeExprKind::Named { name, args } => {
                    assert_eq!(name.name, "AsyncResult");
                    assert_eq!(args.len(), 2);
                    assert!(matches!(args[0].kind, TypeExprKind::Named { .. }));
                    named_ty(&args[1], "Err");
                }
                other => panic!("expected AsyncResult<Int, Err>, got {other:?}"),
            },
            None => panic!("expected return type"),
        }
    }

    #[test]
    fn function_without_return_type() {
        let out = parse_src("function f(x: Int) { x }\n");
        let f = function_decl_of(&out);
        assert_eq!(f.name.name, "f");
        assert!(f.return_type.is_none());
        assert_eq!(f.params.len(), 1);
        assert_eq!(f.params[0].label.name, "x");
        named_ty(&f.params[0].ty, "Int");
    }

    #[test]
    fn function_param_missing_annotation_e0011() {
        let out = parse_src("function f(x) { x }\n");
        let d = out
            .diagnostics
            .iter()
            .find(|d| d.code == Code::E0011)
            .expect("expected E0011");
        assert!(
            d.message.contains("type annotation")
                || d.message.contains("`name: Type`")
                || d.message.contains("declared-function"),
            "E0011 should name the annotation requirement, got: {}",
            d.message
        );
    }

    #[test]
    fn function_empty_body_record_e0017_body_wording() {
        // R-M2-9: `function f(): Int {}` → E0017 body message, no `{ 0 }` hint.
        let out = parse_src("function f(): Int {}\n");
        let d = out
            .diagnostics
            .iter()
            .find(|d| d.code == Code::E0017)
            .expect("expected E0017");
        assert!(
            d.message.contains("body"),
            "Body wording should say body, got: {}",
            d.message
        );
        assert!(
            d.hint.is_none(),
            "Body position must not carry the branch `{{ 0 }}` hint, got {:?}",
            d.hint
        );
    }

    #[test]
    fn test_decl_ast() {
        let out = parse_src(
            "test \"adds\" {\n  if (!(add(a: 1, b: 2) == 3)) {\n    panic(\"assertion failed\")\n  }\n}\n",
        );
        let t = test_decl_of(&out);
        assert!(!t.is_async);
        assert!(t.doc.is_empty());
        assert_eq!(t.name.value, "adds");
        assert_eq!(t.body.items.len(), 1);
        match &t.body.items[0] {
            BlockItem::Expr(e) => match &e.kind {
                ExprKind::If(ifx) => {
                    assert!(ifx.else_.is_none());
                    assert_eq!(ifx.then.items.len(), 1);
                }
                other => panic!("expected If, got {other:?}"),
            },
            other => panic!("expected body Expr, got {other:?}"),
        }
    }

    #[test]
    fn test_async_is_async_true() {
        let out = parse_src("async test \"t\" { 0 }\n");
        let t = test_decl_of(&out);
        assert!(t.is_async);
        assert_eq!(t.name.value, "t");
    }

    #[test]
    fn export_test_e0022_and_still_in_ast() {
        let out = parse_src("export test \"t\" { 0 }\n");
        assert!(
            out.diagnostics().iter().any(|d| d.code == Code::E0022),
            "expected E0022, got {:?}",
            out.diagnostics()
        );
        let e0022 = out
            .diagnostics
            .iter()
            .find(|d| d.code == Code::E0022)
            .unwrap();
        assert!(
            e0022.message.contains("test"),
            "E0022 message should name test, got: {}",
            e0022.message
        );
        assert!(
            out.module()
                .decls
                .iter()
                .any(|d| matches!(d, Decl::Test(_))),
            "test decl must still land in the AST, got {:?}",
            out.module().decls
        );
        match &out.module().decls[0] {
            Decl::Test(t) => {
                assert_eq!(t.name.value, "t");
                assert!(!t.is_async);
            }
            other => panic!("expected Test, got {other:?}"),
        }
    }

    #[test]
    fn export_async_function_sets_both_flags() {
        let out = parse_src("export async function main(): AsyncResult<Int, String> { Ok(0) }\n");
        let f = function_decl_of(&out);
        assert!(f.export);
        assert!(f.is_async);
        assert_eq!(f.name.name, "main");
    }

    #[test]
    fn doc_run_attaches_to_function() {
        // R-M2-23: consecutive /// lines attach; text keeps leading space (R-M2-19).
        let out = parse_src("/// a\n/// b\nfunction f(): Int { 0 }\n");
        let f = function_decl_of(&out);
        assert_eq!(f.doc.len(), 2);
        assert_eq!(f.doc[0].text, " a");
        assert_eq!(f.doc[1].text, " b");
        // Attached docs leave the trivia table.
        assert!(
            !out.trivia()
                .iter()
                .any(|t| t.kind == crate::lexer::TriviaKind::DocComment),
            "attached DocComment must be removed from trivia, got {:?}",
            out.trivia()
        );
    }

    #[test]
    fn failed_decl_restores_doc_run_to_trivia() {
        // R-M2-39 / R-M2-15: when the adjacent decl fails to parse, the doc
        // run must remain in ParseOutput.trivia (unattached), not vanish with
        // the discarded Decl.
        let src = "/// important\nfunction () { 0 }\n";
        let out = parse_src(src);
        assert!(
            !out.diagnostics().is_empty(),
            "expected at least one diagnostic for the failed decl, got none"
        );
        assert!(
            out.module().decls.is_empty(),
            "failed decl must not land in the module, got {:?}",
            out.module().decls
        );
        assert!(
            out.trivia().iter().any(|t| {
                t.kind == crate::lexer::TriviaKind::DocComment
                    && &src[t.span.start as usize..t.span.end as usize] == "/// important"
            }),
            "unattached DocComment `/// important` must remain in trivia, got {:?}",
            out.trivia()
        );
    }

    #[test]
    fn doc_run_blank_line_detaches() {
        let out = parse_src("/// orphan\n\nfunction f(): Int { 0 }\n");
        let f = function_decl_of(&out);
        assert!(
            f.doc.is_empty(),
            "blank line must detach doc run, got {:?}",
            f.doc
        );
        assert!(
            out.trivia()
                .iter()
                .any(|t| t.kind == crate::lexer::TriviaKind::DocComment),
            "detached DocComment must remain in trivia"
        );
    }

    #[test]
    fn doc_run_interleaved_line_comment_detaches() {
        let out = parse_src("/// a\n// noise\n/// b\nfunction f(): Int { 0 }\n");
        let f = function_decl_of(&out);
        // Only the immediate preceding run attaches: just `/// b`.
        assert_eq!(f.doc.len(), 1);
        assert_eq!(f.doc[0].text, " b");
    }

    #[test]
    fn trailing_doc_after_code_attaches_to_nothing() {
        // R-M2-23 first-content-of-line: `let a = 1 /// note` then `let b = 2`
        // → b.doc empty AND DocComment still in output trivia.
        let out = parse_src("let a = 1 /// note\nlet b = 2\n");
        assert!(
            out.diagnostics().is_empty(),
            "unexpected diagnostics: {:?}",
            out.diagnostics()
        );
        assert_eq!(out.module().decls.len(), 2);
        match &out.module().decls[0] {
            Decl::Let(l) => {
                assert_eq!(l.name.name, "a");
                assert!(l.doc.is_empty());
            }
            other => panic!("expected Let a, got {other:?}"),
        }
        match &out.module().decls[1] {
            Decl::Let(l) => {
                assert_eq!(l.name.name, "b");
                assert!(
                    l.doc.is_empty(),
                    "b.doc must be empty (trailing doc is not first content), got {:?}",
                    l.doc
                );
            }
            other => panic!("expected Let b, got {other:?}"),
        }
        assert!(
            out.trivia()
                .iter()
                .any(|t| t.kind == crate::lexer::TriviaKind::DocComment),
            "trailing DocComment must remain in trivia, got {:?}",
            out.trivia()
        );
    }

    #[test]
    fn doc_line_text_keeps_leading_space() {
        // R-M2-19: raw text after `///`, no trim.
        let out = parse_src("/// doc\nfunction f(): Int { 0 }\n");
        let f = function_decl_of(&out);
        assert_eq!(f.doc.len(), 1);
        assert_eq!(f.doc[0].text, " doc");
    }

    #[test]
    fn spec17_parses_clean() {
        let path =
            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/spec17.ono");
        let src = std::fs::read_to_string(&path)
            .unwrap_or_else(|e| panic!("failed to read {}: {e}", path.display()));
        let file = SourceFile::new(SourceFileInput {
            id: FileId(0),
            name: "spec17.ono".into(),
            text: src,
        })
        .expect("small test source");
        let lexed = lex(&file);
        assert!(
            lexed.diagnostics().is_empty(),
            "spec17 lex diagnostics: {:?}",
            lexed.diagnostics()
        );
        let out = crate::parser::parse(&file, lexed)
            .expect("parse input must be clean and origin-matched");
        assert!(
            out.diagnostics().is_empty(),
            "spec17 parse diagnostics: {:?}",
            out.diagnostics()
        );

        assert_eq!(out.module().imports.len(), 7, "expected 7 imports");

        let has_row = out.module().decls.iter().any(|d| match d {
            Decl::TypeAdt(t) => t.name.name == "Row",
            Decl::TypeAbstract(t) => t.name.name == "Row",
            _ => false,
        });
        assert!(
            has_row,
            "expected a type decl named Row, got {:?}",
            out.module().decls
        );

        let has_decode_users = out.module().decls.iter().any(|d| match d {
            Decl::Let(l) => l.name.name == "decodeUsers",
            _ => false,
        });
        assert!(
            has_decode_users,
            "expected let decodeUsers, got {:?}",
            out.module().decls
        );

        // Portable §17 showcase: sync helpers + exported main (no async host I/O).
        let fns: Vec<_> = out
            .module
            .decls
            .iter()
            .filter_map(|d| match d {
                Decl::Function(f) => Some(f.name.name.as_str()),
                _ => None,
            })
            .collect();
        assert!(
            fns.contains(&"activeNames") && fns.contains(&"main"),
            "expected activeNames and main, got {fns:?}"
        );
        assert!(
            out.module.decls.iter().any(|d| matches!(
                d,
                Decl::Function(f) if f.name.name == "main" && f.export && !f.is_async
            )),
            "expected export function main (sync)"
        );

        let has_test = out
            .module()
            .decls
            .iter()
            .any(|d| matches!(d, Decl::Test(_)));
        assert!(
            has_test,
            "expected a test decl, got {:?}",
            out.module().decls
        );
    }
}

#[cfg(test)]
mod private_field_tests {
    use super::super::test_util::parse_src;
    use crate::ast::{CtorKind, Decl};

    #[test]
    fn private_shape_field_parses() {
        let m = parse_src("export type Set<T> = Set(private items: List<T>)\n");
        assert!(m.module.decls.len() > 0, "diags={:?}", m.diagnostics);
        match &m.module.decls[0] {
            Decl::TypeAdt(t) => match &t.ctors[0].kind {
                CtorKind::Shape(fields) => {
                    assert!(fields[0].private);
                    assert_eq!(fields[0].name.name, "items");
                }
                other => panic!("expected shape, got {:?}", other),
            },
            other => panic!("expected adt, got {:?}", other),
        }
    }
}
