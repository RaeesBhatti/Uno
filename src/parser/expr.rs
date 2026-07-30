//! Expression parsing (Pratt + primaries + blocks / if / match / templates).

use super::{Abort, NewlineMode, PResult, Parser, describe_kind, span_join};
use crate::ast::{
    Arg, BinaryOp, Block, BlockItem, BlockLet, ElseBranch, Expr, ExprKind, IfExpr, LambdaParam,
    LowerName, MatchArm, PipeOp, RecordItem, Template, TemplateTag, TemplateText, UnaryOp,
};
use crate::diag::{Code, Span};
use crate::token::TokenKind;

/// JSX tag kind after desugar.
enum JsxTag {
    /// Lowercase host tag → `ui.el(tag: "div", …)`.
    Host(String),
    /// PascalCase component → call `todoItem(…)` (first letter lowercased).
    Component(String),
    /// `<>…</>` → `ui.frag(children: […])`.
    Fragment,
}

/// Selector for R-M2-9 wording in required-block positions.
pub(super) enum BlockPos {
    IfBranch,
    /// Function/test bodies.
    Body,
}

impl<'a> Parser<'a> {
    // ─────────────────────────── expressions (T4) ───────────────────────────

    /// Entry point for expression syntax. Equals `expr_bp(0)`.
    pub(crate) fn expr(&mut self) -> PResult<Expr> {
        self.expr_bp(0)
    }

    /// R-M2-18: count one iterative left-nesting link (postfix or infix)
    /// against the shared depth limit without mutating `self.depth` (which
    /// would corrupt siblings).
    fn check_link_depth(&mut self, span: Span, links: &mut u32) -> PResult<()> {
        *links += 1;
        if self.depth + *links > super::MAX_NESTING_DEPTH {
            return Err(self.error(
                Code::E0024,
                span,
                "nesting too deep".into(),
                Some(format!(
                    "the parser limits nesting depth to {}",
                    super::MAX_NESTING_DEPTH
                )),
            ));
        }
        Ok(())
    }

    /// Pratt loop over the §1.4 / §4.3 binding-power table. Wrapped in
    /// `with_depth` — the ONE shared nesting counter (R-M2-18).
    pub(crate) fn expr_bp(&mut self, min_bp: u8) -> PResult<Expr> {
        let span = self.peek().span;
        self.with_depth(span, |p| p.expr_bp_inner(min_bp))
    }

    fn expr_bp_inner(&mut self, min_bp: u8) -> PResult<Expr> {
        // Prefix forms:
        // - `!` / `-` / `await`: operand at rbp 19 so level-1 postfix binds
        //   inside (`!x.f` = `!(x.f)`, `await t.x` = `await (t.x)`).
        // - `try` (R-TRY): full expression operand (min_bp 0) so pipes are
        //   included — `try a |> f` = `try (a |> f)`, matching former `a |> f?`.
        //
        // Clear `lambda_body_root` before prefix operand recursion so only the
        // body's immediate parenthesized record may alias depth (R-M3-9). The
        // flag is restored on every success and error exit of the operand.
        let mut lhs = match &self.peek().kind {
            TokenKind::Bang => {
                let start = self.bump().span;
                let operand = self.prefix_operand()?;
                Expr {
                    span: span_join(start, operand.span),
                    kind: ExprKind::Unary {
                        op: UnaryOp::Not,
                        operand: Box::new(operand),
                    },
                }
            }
            TokenKind::Minus => {
                let start = self.bump().span;
                let operand = self.prefix_operand()?;
                Expr {
                    span: span_join(start, operand.span),
                    kind: ExprKind::Unary {
                        op: UnaryOp::Neg,
                        operand: Box::new(operand),
                    },
                }
            }
            TokenKind::Await => {
                let start = self.bump().span;
                let operand = self.prefix_operand()?;
                Expr {
                    span: span_join(start, operand.span),
                    kind: ExprKind::Await(Box::new(operand)),
                }
            }
            TokenKind::Try => {
                let start = self.bump().span;
                // Full expression so `try a |> f` and `try await t` work.
                let saved = self.lambda_body_root;
                self.lambda_body_root = false;
                let operand = self.expr_bp(0);
                self.lambda_body_root = saved;
                let operand = operand?;
                Expr {
                    span: span_join(start, operand.span),
                    kind: ExprKind::Propagate(Box::new(operand)),
                }
            }
            _ => self.primary()?,
        };

        // R-M2-18: left-nesting chains (postfix Call / Field / OptField /
        // Propagate and iterative Binary / Pipe) are built without a
        // recursive frame per link, so `with_depth` only enters once for the
        // outer expression. Count each lhs-extending link against the shared
        // limit so pathological chains emit E0024 instead of overflowing on
        // Drop. Template-tag folds recurse through `template` (already guarded).
        let mut links: u32 = 0;

        loop {
            // Level-1 postfix (lbp 21): call / field / opt-field / index.
            // Template-tag fold is T5 — adjacent template after an expr falls
            // through and ends this loop.
            if min_bp <= 21 {
                match &self.peek().kind {
                    TokenKind::LParen => {
                        let link_span = self.peek().span;
                        self.check_link_depth(link_span, &mut links)?;
                        let (args, end) = self.call_args()?;
                        lhs = Expr {
                            span: Span {
                                file: lhs.span.file,
                                start: lhs.span.start,
                                end,
                            },
                            kind: ExprKind::Call {
                                callee: Box::new(lhs),
                                args,
                            },
                        };
                        continue;
                    }
                    TokenKind::LBracket => {
                        let link_span = self.peek().span;
                        self.check_link_depth(link_span, &mut links)?;
                        self.bump(); // `[`
                        let index = self.expr_bp(0)?;
                        let end_tok =
                            self.expect(&TokenKind::RBracket, "to close an index expression")?;
                        lhs = Expr {
                            span: Span {
                                file: lhs.span.file,
                                start: lhs.span.start,
                                end: end_tok.span.end,
                            },
                            kind: ExprKind::Index {
                                base: Box::new(lhs),
                                index: Box::new(index),
                            },
                        };
                        continue;
                    }
                    TokenKind::Dot => {
                        self.bump(); // `.`
                        match &self.peek().kind {
                            TokenKind::LowerIdent(_) => {
                                let name = self.expect_lower("after `.` in a field access")?;
                                self.check_link_depth(name.span, &mut links)?;
                                lhs = Expr {
                                    span: Span {
                                        file: lhs.span.file,
                                        start: lhs.span.start,
                                        end: name.span.end,
                                    },
                                    kind: ExprKind::Field {
                                        base: Box::new(lhs),
                                        name,
                                    },
                                };
                                continue;
                            }
                            TokenKind::UpperIdent(n) => {
                                let ctor = n.clone();
                                let end = self.peek().span.end;
                                let span = Span {
                                    file: lhs.span.file,
                                    start: lhs.span.start,
                                    end,
                                };
                                self.bump();
                                return Err(self.error(
                                    Code::E0026,
                                    span,
                                    format!("module-qualified constructor `{ctor}` is not allowed"),
                                    Some(format!("import {{ type T, {ctor} }} from \"…\"")),
                                ));
                            }
                            other => {
                                let found = describe_kind(other);
                                let span = self.peek().span;
                                return Err(self.error(
                                    Code::E0011,
                                    span,
                                    format!(
                                        "expected a lowercase field name after `.`, found {found}"
                                    ),
                                    None,
                                ));
                            }
                        }
                    }
                    TokenKind::QuestionDot => {
                        self.bump(); // `?.`
                        match &self.peek().kind {
                            TokenKind::LowerIdent(_) => {
                                let name = self.expect_lower("after `?.` in an optional field")?;
                                self.check_link_depth(name.span, &mut links)?;
                                lhs = Expr {
                                    span: Span {
                                        file: lhs.span.file,
                                        start: lhs.span.start,
                                        end: name.span.end,
                                    },
                                    kind: ExprKind::OptField {
                                        base: Box::new(lhs),
                                        name,
                                    },
                                };
                                continue;
                            }
                            TokenKind::UpperIdent(n) => {
                                let ctor = n.clone();
                                let end = self.peek().span.end;
                                let span = Span {
                                    file: lhs.span.file,
                                    start: lhs.span.start,
                                    end,
                                };
                                self.bump();
                                return Err(self.error(
                                    Code::E0026,
                                    span,
                                    format!("module-qualified constructor `{ctor}` is not allowed"),
                                    Some(format!("import {{ type T, {ctor} }} from \"…\"")),
                                ));
                            }
                            other => {
                                let found = describe_kind(other);
                                let span = self.peek().span;
                                return Err(self.error(
                                    Code::E0011,
                                    span,
                                    format!(
                                        "expected a lowercase field name after `?.`, found {found}"
                                    ),
                                    None,
                                ));
                            }
                        }
                    }
                    TokenKind::TemplateHead(_) | TokenKind::TemplateComplete(_) => {
                        // R-M2-12: template-tag fold on span-adjacent
                        // Var / Field-of-Var; adjacency / depth errors.
                        let adjacent = self.peek().span.start == lhs.span.end;
                        if adjacent {
                            enum TagFold {
                                Bare(String, Span),
                                Qualified {
                                    module: String,
                                    module_span: Span,
                                    name: LowerName,
                                },
                                Deep,
                                NotTag,
                            }
                            let fold = match &lhs.kind {
                                ExprKind::Var(name) => TagFold::Bare(name.clone(), lhs.span),
                                ExprKind::Field { base, name } => match &base.kind {
                                    ExprKind::Var(m) => TagFold::Qualified {
                                        module: m.clone(),
                                        module_span: base.span,
                                        name: name.clone(),
                                    },
                                    ExprKind::Field { .. } => TagFold::Deep,
                                    _ => TagFold::NotTag,
                                },
                                _ => TagFold::NotTag,
                            };
                            match fold {
                                TagFold::Bare(name, span) => {
                                    // R-M2-12: parenthesized `(sql)` is not a tag
                                    // (would falsify LowerName span = name span).
                                    if self.is_parenthesized(span) {
                                        let tspan = self.peek().span;
                                        return Err(self.error(
                                            Code::E0021,
                                            tspan,
                                            "a parenthesized expression cannot be a template tag"
                                                .into(),
                                            None,
                                        ));
                                    }
                                    let tag = TemplateTag::Bare(LowerName { name, span });
                                    lhs = self.template(Some(tag))?;
                                    continue;
                                }
                                TagFold::Qualified {
                                    module,
                                    module_span,
                                    name,
                                } => {
                                    // Reject `(m.f)`…` and `(m).f`…` the same way.
                                    if self.is_parenthesized(lhs.span)
                                        || self.is_parenthesized(module_span)
                                    {
                                        let tspan = self.peek().span;
                                        return Err(self.error(
                                            Code::E0021,
                                            tspan,
                                            "a parenthesized expression cannot be a template tag"
                                                .into(),
                                            None,
                                        ));
                                    }
                                    let tag = TemplateTag::Qualified {
                                        module: LowerName {
                                            name: module,
                                            span: module_span,
                                        },
                                        name,
                                    };
                                    lhs = self.template(Some(tag))?;
                                    continue;
                                }
                                TagFold::Deep => {
                                    let span = self.peek().span;
                                    return Err(self.error(
                                        Code::E0021,
                                        span,
                                        "template tags are at most `module.function`".into(),
                                        None,
                                    ));
                                }
                                TagFold::NotTag => break,
                            }
                        } else {
                            // Non-adjacent: identifier/tag-shape before a
                            // template on the same line → E0021 adjacency.
                            let is_tag_shape = match &lhs.kind {
                                ExprKind::Var(_) => true,
                                ExprKind::Field { base, .. }
                                    if matches!(base.kind, ExprKind::Var(_)) =>
                                {
                                    true
                                }
                                _ => false,
                            };
                            if is_tag_shape {
                                let span = self.peek().span;
                                return Err(self.error(
                                    Code::E0021,
                                    span,
                                    "template tag must be adjacent to the template".into(),
                                    Some("a template tag must touch the backtick: `sql`…``".into()),
                                ));
                            }
                            break;
                        }
                    }
                    _ => {}
                }
            }

            // R-TERNARY: `cond ? then : else` (right-assoc, lbp 5).
            // Result propagation is prefix `try` (R-TRY), not postfix `?`.
            if matches!(self.peek().kind, TokenKind::Question) && min_bp <= 5 {
                let after_q = self.nth(1).kind.clone();
                if can_start_expr(&after_q) {
                    let q = self.bump(); // `?`
                    self.check_link_depth(q.span, &mut links)?;
                    // Right-associative: rbp 4 → `a ? b : c ? d : e`
                    // groups as `a ? b : (c ? d : e)`.
                    let then_branch = self.expr_bp(4)?;
                    self.expect(&TokenKind::Colon, "in ternary `cond ? then : else`")?;
                    let else_branch = self.expr_bp(4)?;
                    let span = Span {
                        file: lhs.span.file,
                        start: lhs.span.start,
                        end: else_branch.span.end,
                    };
                    self.check_link_depth(span, &mut links)?;
                    lhs = Expr {
                        span,
                        kind: ExprKind::Ternary {
                            cond: Box::new(lhs),
                            then_branch: Box::new(then_branch),
                            else_branch: Box::new(else_branch),
                        },
                    };
                    continue;
                }
                // Lone `?` without a then-expression — not ternary, not propagate.
                let span = self.peek().span;
                return Err(self.error(
                    Code::E0001,
                    span,
                    "expected expression after `?` in ternary".into(),
                    Some("`cond ? then : else`, or use `try expr` for Result propagation".into()),
                ));
            }

            // Infix / pipe operators.
            if let Some((lbp, rbp, op)) = infix_info(&self.peek().kind) {
                if lbp < min_bp {
                    break;
                }
                let op_tok = self.bump();
                let rhs = self.expr_bp(rbp)?;
                let span = span_join(lhs.span, rhs.span);
                // Iterative lhs-nesting (Binary / Pipe) shares the R-M2-18
                // link budget with postfix; RHS recursion is already guarded
                // via with_depth in expr_bp.
                self.check_link_depth(span, &mut links)?;
                lhs = match op {
                    InfixOp::Binary(bin) => Expr {
                        span,
                        kind: ExprKind::Binary {
                            op: bin,
                            lhs: Box::new(lhs),
                            rhs: Box::new(rhs),
                        },
                    },
                    InfixOp::Pipe(pipe) => {
                        // R-M2-6: structural stage validation.
                        if !self.is_valid_pipe_stage(&rhs) {
                            return Err(self.error(
                                Code::E0015,
                                rhs.span,
                                "invalid pipeline stage: the right side must be a call \
                                 or a (possibly module-qualified) function name"
                                    .into(),
                                None,
                            ));
                        }
                        let _ = op_tok; // span covered by join
                        Expr {
                            span,
                            kind: ExprKind::Pipe {
                                op: pipe,
                                subject: Box::new(lhs),
                                stage: Box::new(rhs),
                            },
                        }
                    }
                };
                continue;
            }

            // GENERAL stray-`=>` check (R-M2-8 / R-M2-29): FatArrow has no
            // lbp. When an expression just completed and `=>` follows, emit
            // E0020 — unless `in_guard` (guard top level ends the expr).
            if matches!(self.peek().kind, TokenKind::FatArrow) {
                if self.in_guard {
                    break;
                }
                let span = self.peek().span;
                return Err(self.error(
                    Code::E0020,
                    span,
                    "malformed lambda".into(),
                    Some("lambda parameters need parentheses: `(x) => ...`".into()),
                ));
            }

            break;
        }

        Ok(lhs)
    }

    /// Parse a prefix operand at rbp 19, clearing lambda body-root alias so a
    /// descendant `({ … })` under `!` / `-` / `await` cannot steal the direct
    /// record-body depth alias (R-M3-9).
    ///
    /// The flag is **not** restored: after a prefix, the lambda body root is no
    /// longer an immediate parenthesized record, so a later infix RHS must not
    /// inherit the alias (e.g. `!z + ({})`).
    fn prefix_operand(&mut self) -> PResult<Expr> {
        self.lambda_body_root = false;
        self.expr_bp(19)
    }

    fn primary(&mut self) -> PResult<Expr> {
        // Clarity-group alias applies only when the lambda body root itself
        // is a parenthesized record; clear for every other primary.
        if !matches!(self.peek().kind, TokenKind::LParen) {
            self.lambda_body_root = false;
        }
        match &self.peek().kind {
            TokenKind::Int(n) => {
                let n = *n;
                let span = self.peek().span;
                self.bump();
                Ok(Expr {
                    span,
                    kind: ExprKind::Int(n),
                })
            }
            TokenKind::Float(n) => {
                let n = *n;
                let span = self.peek().span;
                self.bump();
                Ok(Expr {
                    span,
                    kind: ExprKind::Float(n),
                })
            }
            TokenKind::Str(s) => {
                let s = s.clone();
                let span = self.peek().span;
                self.bump();
                Ok(Expr {
                    span,
                    kind: ExprKind::Str(s),
                })
            }
            TokenKind::True => {
                let tok = self.bump();
                Ok(Expr {
                    span: tok.span,
                    kind: ExprKind::Bool(true),
                })
            }
            TokenKind::False => {
                let tok = self.bump();
                Ok(Expr {
                    span: tok.span,
                    kind: ExprKind::Bool(false),
                })
            }
            TokenKind::Void => {
                let tok = self.bump();
                Ok(Expr {
                    span: tok.span,
                    kind: ExprKind::Void,
                })
            }
            TokenKind::LowerIdent(name) => {
                // Always Var — unparenthesized lambda params are illegal
                // (stray `=>` → E0020).
                let name = name.clone();
                let span = self.peek().span;
                self.bump();
                Ok(Expr {
                    span,
                    kind: ExprKind::Var(name),
                })
            }
            TokenKind::UpperIdent(name) => {
                let name = name.clone();
                let span = self.peek().span;
                self.bump();
                Ok(Expr {
                    span,
                    kind: ExprKind::CtorName(name),
                })
            }
            TokenKind::LParen => self.paren_group_or_lambda(),
            TokenKind::LBracket => self.list_literal(),
            TokenKind::LBrace => self.record_or_block(),
            TokenKind::Return => self.return_expr(),
            TokenKind::Produce => self.produce_expr(),
            TokenKind::Panic => self.panic_or_inspect_expr(true),
            TokenKind::Inspect => self.panic_or_inspect_expr(false),
            TokenKind::If => self.if_expr(),
            TokenKind::Match => self.match_expr(),
            TokenKind::TemplateHead(_) | TokenKind::TemplateComplete(_) => self.template(None),
            // JSX: primary `<` only when followed by a tag name or `>` (fragment).
            // Comparison `a < b` is infix after a primary, not this path.
            TokenKind::Lt if self.looks_like_jsx() => self.jsx_element(),
            TokenKind::Async => {
                // R-M2-28: no async lambdas; `async` only marks function/test.
                let span = self.peek().span;
                Err(self.error(
                    Code::E0011,
                    span,
                    "`async` is not valid in expression position \
                     (no async lambdas; mark `function` or `test` instead)"
                        .into(),
                    None,
                ))
            }
            TokenKind::Underscore => {
                let span = self.peek().span;
                Err(self.error(
                    Code::E0011,
                    span,
                    "`_` is a pattern, not an expression".into(),
                    None,
                ))
            }
            other => {
                let found = describe_kind(other);
                let span = self.peek().span;
                Err(self.error(
                    Code::E0011,
                    span,
                    format!("expected an expression, found {found}"),
                    None,
                ))
            }
        }
    }

    // ─────────────────────────── JSX (desugar to ui.* calls) ─────────────────

    /// True when `<` begins JSX: next token is a tag name or `>` (fragment).
    fn looks_like_jsx(&self) -> bool {
        // `peek()` is `<`. Look at the following non-newline token via raw cursor.
        let mut i = self.pos + 1;
        while i < self.tokens.len() {
            match &self.tokens[i].kind {
                TokenKind::Newline => {
                    i += 1;
                    continue;
                }
                TokenKind::LowerIdent(_) | TokenKind::UpperIdent(_) | TokenKind::Gt => {
                    return true;
                }
                _ => return false,
            }
        }
        false
    }

    /// Parse a JSX element / fragment and desugar to `ui.el` / component call / `ui.frag`.
    ///
    /// Children: free text, `${expr}` splices, and nested tags.
    /// `script` / `style` use raw free text (R-JSX-EMBED); other tags use normal free text.
    /// Child injection is **`${expr}` only** — bare `{expr}` is not a child hole
    /// (attrs still use `attr={expr}`).
    fn jsx_element(&mut self) -> PResult<Expr> {
        self.with_mode(NewlineMode::Skip, |p| p.jsx_element_inner())
    }

    fn jsx_element_inner(&mut self) -> PResult<Expr> {
        let start = self.expect(&TokenKind::Lt, "to open a JSX tag")?.span;

        // Fragment: <>…</>
        if matches!(self.peek().kind, TokenKind::Gt) {
            self.bump(); // `>`
            let children = self.jsx_children(JsxTag::Fragment)?;
            // </
            self.expect(&TokenKind::Lt, "to close a JSX fragment")?;
            self.expect(&TokenKind::Slash, "in `</>`")?;
            let end = self.expect(&TokenKind::Gt, "to finish `</>`")?.span;
            return Ok(jsx_frag_call(children, span_join(start, end)));
        }

        let tag = match &self.peek().kind {
            TokenKind::LowerIdent(n) => {
                let name = n.clone();
                self.bump();
                JsxTag::Host(name)
            }
            TokenKind::UpperIdent(n) => {
                let name = n.clone();
                self.bump();
                JsxTag::Component(name)
            }
            other => {
                let found = describe_kind(other);
                let span = self.peek().span;
                return Err(self.error(
                    Code::E0011,
                    span,
                    format!("expected a JSX tag name, found {found}"),
                    Some("use `<div>…</div>`, `<TodoItem … />`, or `<>…</>`".into()),
                ));
            }
        };

        let (props, self_closing, attrs_end) = self.jsx_attrs()?;
        if self_closing {
            let end = attrs_end;
            let children = Vec::new();
            return Ok(jsx_open_call(&tag, props, children, span_join(start, end)));
        }

        let children = self.jsx_children(tag_ref(&tag))?;
        // Closing tag </name>
        self.expect(&TokenKind::Lt, "to close a JSX element")?;
        self.expect(&TokenKind::Slash, "in a JSX closing tag")?;
        match &tag {
            JsxTag::Host(open) => {
                let close = self.expect_lower("as a JSX closing tag name")?;
                if close.name != *open {
                    return Err(self.error(
                        Code::E0011,
                        close.span,
                        format!(
                            "JSX closing tag `{}` does not match opening `{open}`",
                            close.name
                        ),
                        None,
                    ));
                }
            }
            JsxTag::Component(open) => {
                let close_tok = self.peek().clone();
                match &close_tok.kind {
                    TokenKind::UpperIdent(n) => {
                        let n = n.clone();
                        let span = close_tok.span;
                        self.bump();
                        if n != *open {
                            return Err(self.error(
                                Code::E0011,
                                span,
                                format!("JSX closing tag `{n}` does not match opening `{open}`"),
                                None,
                            ));
                        }
                    }
                    other => {
                        let found = describe_kind(other);
                        return Err(self.error(
                            Code::E0011,
                            close_tok.span,
                            format!("expected JSX closing tag `{open}`, found {found}"),
                            None,
                        ));
                    }
                }
            }
            JsxTag::Fragment => unreachable!("fragment handled above"),
        }
        let end = self.expect(&TokenKind::Gt, "to finish a JSX closing tag")?.span;
        Ok(jsx_open_call(&tag, props, children, span_join(start, end)))
    }

    /// Attributes until `>` or `/>`. Returns (prop list expr elements, self_closing, end span).
    fn jsx_attrs(&mut self) -> PResult<(Vec<Expr>, bool, Span)> {
        let mut props: Vec<Expr> = Vec::new();
        loop {
            match &self.peek().kind {
                TokenKind::Slash => {
                    self.bump();
                    let end = self.expect(&TokenKind::Gt, "after `/` in self-closing JSX")?.span;
                    return Ok((props, true, end));
                }
                TokenKind::Gt => {
                    let end = self.bump().span;
                    return Ok((props, false, end));
                }
                // Attr names: lowercase idents, or keywords used as HTML names (`type`, `as`, …).
                k if jsx_attr_name_start(k) => {
                    let name = self.jsx_attr_name()?;
                    let value = if matches!(self.peek().kind, TokenKind::Eq) {
                        self.bump(); // `=`
                        match &self.peek().kind {
                            TokenKind::Str(s) => {
                                let s = s.clone();
                                let span = self.peek().span;
                                self.bump();
                                Expr {
                                    span,
                                    kind: ExprKind::Str(s),
                                }
                            }
                            TokenKind::LBrace => {
                                self.bump(); // `{`
                                let e = self.expr()?;
                                self.expect(&TokenKind::RBrace, "to close a JSX attribute expression")?;
                                e
                            }
                            other => {
                                let found = describe_kind(other);
                                let span = self.peek().span;
                                return Err(self.error(
                                    Code::E0011,
                                    span,
                                    format!(
                                        "expected a string or `{{ expr }}` after `=` in JSX, found {found}"
                                    ),
                                    None,
                                ));
                            }
                        }
                    } else {
                        // Boolean attribute: `disabled` → "true"
                        Expr {
                            span: name.span,
                            kind: ExprKind::Str("true".into()),
                        }
                    };
                    // Coerce non-string attr values via string template? MVP: only strings
                    // at typecheck — wrap non-str with inspect or require string.
                    let value = jsx_attr_value_as_string(value);
                    props.push(jsx_prop_ctor(name.name, value, name.span));
                }
                other => {
                    let found = describe_kind(other);
                    let span = self.peek().span;
                    return Err(self.error(
                        Code::E0011,
                        span,
                        format!("expected a JSX attribute, `/>`, or `>`, found {found}"),
                        None,
                    ));
                }
            }
        }
    }

    /// Attribute name: `class`, keyword HTML names (`type`), or hyphenated
    /// `data-id` (HTML data attributes). Keywords are allowed so `type="text"`
    /// is legal even though `type` is reserved in expression position.
    fn jsx_attr_name(&mut self) -> PResult<LowerName> {
        let first = self.expect_jsx_attr_name_part("as a JSX attribute name")?;
        let mut name = first.name;
        let mut end = first.span.end;
        while matches!(self.peek().kind, TokenKind::Minus) {
            self.bump(); // `-`
            let part = self.expect_jsx_attr_name_part("after `-` in a JSX attribute name")?;
            name.push('-');
            name.push_str(&part.name);
            end = part.span.end;
        }
        Ok(LowerName {
            name,
            span: Span {
                file: first.span.file,
                start: first.span.start,
                end,
            },
        })
    }

    fn expect_jsx_attr_name_part(&mut self, ctx: &str) -> PResult<LowerName> {
        match &self.peek().kind {
            TokenKind::LowerIdent(n) => {
                let name = n.clone();
                let span = self.peek().span;
                self.bump();
                Ok(LowerName { name, span })
            }
            k if jsx_keyword_attr_name(k).is_some() => {
                let name = jsx_keyword_attr_name(k).unwrap().to_string();
                let span = self.peek().span;
                self.bump();
                Ok(LowerName { name, span })
            }
            other => {
                let found = describe_kind(other);
                let span = self.peek().span;
                Err(self.error(
                    Code::E0011,
                    span,
                    format!("expected a JSX attribute name {ctx}, found {found}"),
                    None,
                ))
            }
        }
    }

    /// Free text, `${…}` splices, and nested tags (no bare `{expr}` children).
    fn jsx_children(&mut self, open: JsxTag) -> PResult<Vec<Expr>> {
        // Raw embeds keep all whitespace; normal tags drop pure-whitespace text
        // nodes (inter-tag indentation) so trees stay stable under format.
        let keep_ws = matches!(&open, JsxTag::Host(n) if n == "script" || n == "style");
        let mut kids: Vec<Expr> = Vec::new();
        loop {
            // End of children: `</`
            if matches!(self.peek().kind, TokenKind::Lt)
                && matches!(self.tokens.get(self.pos + 1).map(|t| &t.kind), Some(TokenKind::Slash))
            {
                break;
            }
            match &self.peek().kind {
                TokenKind::JsxEmbedComplete(s) => {
                    let s = s.clone();
                    let span = self.bump().span;
                    if !s.is_empty() && (keep_ws || !s.chars().all(|c| c.is_whitespace())) {
                        kids.push(jsx_wrap_child(Expr {
                            span,
                            kind: ExprKind::Str(s),
                        }));
                    }
                }
                TokenKind::JsxEmbedHead(s) => {
                    let s = s.clone();
                    let span = self.bump().span;
                    if !s.is_empty() && (keep_ws || !s.chars().all(|c| c.is_whitespace())) {
                        kids.push(jsx_wrap_child(Expr {
                            span,
                            kind: ExprKind::Str(s),
                        }));
                    }
                    loop {
                        let e = self.expr_bp(0)?;
                        kids.push(e);
                        match &self.peek().kind {
                            TokenKind::JsxEmbedMiddle(mid) => {
                                let mid = mid.clone();
                                let mspan = self.bump().span;
                                if !mid.is_empty()
                                    && (keep_ws || !mid.chars().all(|c| c.is_whitespace()))
                                {
                                    kids.push(jsx_wrap_child(Expr {
                                        span: mspan,
                                        kind: ExprKind::Str(mid),
                                    }));
                                }
                            }
                            TokenKind::JsxEmbedTail(tail) => {
                                let tail = tail.clone();
                                let tspan = self.bump().span;
                                if !tail.is_empty()
                                    && (keep_ws || !tail.chars().all(|c| c.is_whitespace()))
                                {
                                    kids.push(jsx_wrap_child(Expr {
                                        span: tspan,
                                        kind: ExprKind::Str(tail),
                                    }));
                                }
                                break;
                            }
                            other => {
                                let found = describe_kind(other);
                                let span = self.peek().span;
                                return Err(self.error(
                                    Code::E0011,
                                    span,
                                    format!("expected JSX free text after `${{…}}` splice, found {found}"),
                                    Some("close the splice with `}`; free text continues until `</…>`".into()),
                                ));
                            }
                        }
                    }
                }
                TokenKind::Lt => {
                    kids.push(self.jsx_element_inner()?);
                }
                TokenKind::LBrace => {
                    let span = self.peek().span;
                    return Err(self.error(
                        Code::E0011,
                        span,
                        "JSX children use `${expr}` for injection, not `{expr}`".into(),
                        Some("write `${name}` or free text; attributes still use `attr={expr}`".into()),
                    ));
                }
                TokenKind::Eof => {
                    return Err(self.error(
                        Code::E0011,
                        self.peek().span,
                        "unclosed JSX element".into(),
                        Some("add a matching closing tag".into()),
                    ));
                }
                other => {
                    let found = describe_kind(other);
                    let span = self.peek().span;
                    return Err(self.error(
                        Code::E0011,
                        span,
                        format!(
                            "unexpected {found} in JSX children; use free text, nested tags, or `${{ expr }}`"
                        ),
                        Some("example: <p>Hello ${name}</p>".into()),
                    ));
                }
            }
        }
        Ok(kids)
    }

    /// `return e` — full `expr_bp(0)` operand (R-M2-25). Bare `return` → E0025
    /// (R-M2-7).
    fn return_expr(&mut self) -> PResult<Expr> {
        let start = self.bump().span; // `return`
        if is_bare_return_follower(&self.peek().kind) {
            return Err(self.error(
                Code::E0025,
                start,
                "return requires an operand".into(),
                Some("`return` needs an operand expression".into()),
            ));
        }
        let operand = self.expr_bp(0)?;
        Ok(Expr {
            span: span_join(start, operand.span),
            kind: ExprKind::Return(Box::new(operand)),
        })
    }

    /// `produce e` — result of the nearest expression block / multi-op match arm
    /// (R-PRODUCE). Same operand rules as `return`.
    fn produce_expr(&mut self) -> PResult<Expr> {
        let start = self.bump().span; // `produce`
        if is_bare_return_follower(&self.peek().kind) {
            return Err(self.error(
                Code::E0025,
                start,
                "produce requires an operand".into(),
                Some("`produce` needs an operand expression".into()),
            ));
        }
        let operand = self.expr_bp(0)?;
        Ok(Expr {
            span: span_join(start, operand.span),
            kind: ExprKind::Produce(Box::new(operand)),
        })
    }

    /// `panic(e)` / `inspect(e)` — exactly one parenthesized operand (R-M2-17).
    fn panic_or_inspect_expr(&mut self, is_panic: bool) -> PResult<Expr> {
        let kw = self.bump();
        let form = if is_panic { "panic" } else { "inspect" };
        if !matches!(self.peek().kind, TokenKind::LParen) {
            let span = self.peek().span;
            return Err(self.error(
                Code::E0025,
                span,
                format!("`{form}` requires exactly one parenthesized operand"),
                Some(format!("write `{form}(…)`")),
            ));
        }
        self.with_mode(NewlineMode::Skip, |p| {
            p.expect(&TokenKind::LParen, &format!("after `{form}`"))?;
            if matches!(p.peek().kind, TokenKind::RParen) {
                let end = p.peek().span;
                let span = Span {
                    file: kw.span.file,
                    start: kw.span.start,
                    end: end.end,
                };
                return Err(p.error(
                    Code::E0025,
                    span,
                    format!("`{form}` requires exactly one operand, found zero"),
                    None,
                ));
            }
            let operand = p.expr_bp(0)?;
            if matches!(p.peek().kind, TokenKind::Comma) {
                let span = p.peek().span;
                return Err(p.error(
                    Code::E0025,
                    span,
                    format!("`{form}` requires exactly one operand, found more"),
                    None,
                ));
            }
            let end_tok = p.expect(&TokenKind::RParen, &format!("to close `{form}(…)`"))?;
            let span = Span {
                file: kw.span.file,
                start: kw.span.start,
                end: end_tok.span.end,
            };
            Ok(Expr {
                span,
                kind: if is_panic {
                    ExprKind::Panic(Box::new(operand))
                } else {
                    ExprKind::Inspect(Box::new(operand))
                },
            })
        })
    }

    /// R-M2-8: at `(`, scan to matching `)`; if `=>` follows and not
    /// `in_guard`, parse a lambda; else a parenthesized group.
    fn paren_group_or_lambda(&mut self) -> PResult<Expr> {
        if self.looks_like_lambda() {
            return self.lambda_expr();
        }
        // Parenthesized group.
        let start = self.peek().span;
        self.with_mode(NewlineMode::Skip, |p| {
            p.expect(&TokenKind::LParen, "to open a parenthesized expression")?;
            if matches!(p.peek().kind, TokenKind::RParen) {
                let end = p.peek().span;
                let span = Span {
                    file: start.file,
                    start: start.start,
                    end: end.end,
                };
                return Err(p.error(
                    Code::E0011,
                    span,
                    "empty parentheses are not an expression".into(),
                    Some("write `() => …` for a zero-parameter lambda".into()),
                ));
            }
            // R-M3-9: only the mandatory record-bodied-lambda clarity group
            // `({ … })` aliases the record's one R-M2-18 depth unit. An
            // ordinary parenthesized record `({})` takes a group depth frame
            // plus the interior `expr_bp` so 498 lists around it fail while
            // 498 ungrouped `{}` stay clean. Non-record groups keep a single
            // `expr_bp` frame so the 499/500 pure-group boundary holds.
            let is_map_lit = matches!(p.peek().kind, TokenKind::LBrace)
                && (p.is_record_open() || p.is_dict_open());
            let alias = p.lambda_body_root && is_map_lit;
            p.lambda_body_root = false;
            let inner = if alias {
                p.expr_bp_inner(0)?
            } else if is_map_lit {
                p.with_depth(start, |p| p.expr_bp(0))?
            } else {
                p.expr_bp(0)?
            };
            let end_tok = p.expect(&TokenKind::RParen, "to close a parenthesized expression")?;
            // Span of the group includes the parens. Kind stays the inner
            // expression (AST has no paren node); record the span so
            // template-tag fold / pipe-stage checks can still see grouping.
            let span = Span {
                file: start.file,
                start: start.start,
                end: end_tok.span.end,
            };
            p.paren_group_spans.insert((span.start, span.end));
            Ok(Expr {
                span,
                kind: inner.kind,
            })
        })
    }

    /// O(1) table lookup: current `(` → matching `)` (via precomputed
    /// `delim_match`), then check for `=>`. Does NOT touch `delim_depth`.
    /// Never classifies lambda when `in_guard` (R-M2-29). Unclosed `(`
    /// yields `None` in the table → false (no end-of-stream scan).
    fn looks_like_lambda(&self) -> bool {
        if self.in_guard {
            return false;
        }
        // self.pos is at `(` (mode-aware: Skip may have left Newlines behind
        // us already via prior bumps). Lookup from the raw index of that LParen.
        let start = self.raw_pos_of_peek();
        if !matches!(
            self.tokens.get(start).map(|t| &t.kind),
            Some(TokenKind::LParen)
        ) {
            return false;
        }
        // Matching closer from the kind-agnostic depth table. None = unclosed.
        let Some(j) = self.delim_match[start] else {
            return false;
        };
        // Closer must be `)` (depth-0 pair with `]`, `}`, or TemplateTail → not lambda).
        if !matches!(self.tokens[j].kind, TokenKind::RParen) {
            return false;
        }
        matches!(
            self.tokens.get(j + 1).map(|t| &t.kind),
            Some(TokenKind::FatArrow)
        )
    }

    /// Raw index of the token `peek()` would return (accounting for Skip-mode
    /// Newlines). Used only by the R-M2-8 lambda scan.
    fn raw_pos_of_peek(&self) -> usize {
        if !self.skipping_newlines() {
            return self.pos;
        }
        let mut i = self.pos;
        while i < self.tokens.len() && matches!(self.tokens[i].kind, TokenKind::Newline) {
            if i + 1 >= self.tokens.len() {
                break;
            }
            i += 1;
        }
        i
    }

    /// `(params) => body` — body is `expr_bp(0)` so it extends to the
    /// construct's end (Pipe groups inside the body).
    fn lambda_expr(&mut self) -> PResult<Expr> {
        let start = self.peek().span;
        let params = self.with_mode(NewlineMode::Skip, |p| -> PResult<Vec<LambdaParam>> {
            p.expect(&TokenKind::LParen, "to open a lambda parameter list")?;
            let mut params = Vec::new();
            if !matches!(p.peek().kind, TokenKind::RParen) {
                loop {
                    let name = p.expect_lower("as a lambda parameter")?;
                    let annotation = if p.eat(&TokenKind::Colon) {
                        Some(p.type_expr()?)
                    } else {
                        None
                    };
                    let end = annotation
                        .as_ref()
                        .map(|t| t.span.end)
                        .unwrap_or(name.span.end);
                    params.push(LambdaParam {
                        span: Span {
                            file: name.span.file,
                            start: name.span.start,
                            end,
                        },
                        name,
                        annotation,
                    });
                    if p.eat(&TokenKind::Comma) {
                        if matches!(p.peek().kind, TokenKind::RParen) {
                            break;
                        }
                        continue;
                    }
                    break;
                }
            }
            p.expect(&TokenKind::RParen, "to close a lambda parameter list")?;
            Ok(params)
        })?;
        self.expect(&TokenKind::FatArrow, "after lambda parameters")?;
        // Body at bp 0: extends to the construct's end (§1.4).
        // Mark body root so a clarity group `({ … })` can alias the record's
        // single R-M2-18 depth unit (R-M3-9); ordinary groups do not alias.
        // Always clear on success and error so a failed body cannot leak into
        // a following declaration's depth accounting.
        let saved_root = self.lambda_body_root;
        self.lambda_body_root = true;
        let body_result = self.expr_bp(0);
        self.lambda_body_root = saved_root;
        let body = body_result?;
        Ok(Expr {
            span: span_join(start, body.span),
            kind: ExprKind::Lambda {
                params,
                body: Box::new(body),
            },
        })
    }

    /// `[e, …]` — Skip mode; trailing comma; `[...xs]` → E0027.
    fn list_literal(&mut self) -> PResult<Expr> {
        let start = self.peek().span;
        self.with_mode(NewlineMode::Skip, |p| {
            p.expect(&TokenKind::LBracket, "to open a list literal")?;
            let mut elements = Vec::new();
            if !matches!(p.peek().kind, TokenKind::RBracket) {
                loop {
                    if matches!(p.peek().kind, TokenKind::Ellipsis) {
                        let span = p.peek().span;
                        return Err(p.error(
                            Code::E0027,
                            span,
                            "list literals have no spread form".into(),
                            None,
                        ));
                    }
                    // `..` is also wrong here (constructor-spread spelling).
                    if matches!(p.peek().kind, TokenKind::DotDot) {
                        let span = p.peek().span;
                        return Err(p.error(
                            Code::E0027,
                            span,
                            "list literals have no spread form".into(),
                            None,
                        ));
                    }
                    elements.push(p.expr_bp(0)?);
                    if p.eat(&TokenKind::Comma) {
                        if matches!(p.peek().kind, TokenKind::RBracket) {
                            break;
                        }
                        continue;
                    }
                    break;
                }
            }
            let end_tok = p.expect(&TokenKind::RBracket, "to close a list literal")?;
            Ok(Expr {
                span: Span {
                    file: start.file,
                    start: start.start,
                    end: end_tok.span.end,
                },
                kind: ExprKind::List(elements),
            })
        })
    }

    /// `{` → record / dict literal when classified; else block (§2.5).
    fn record_or_block(&mut self) -> PResult<Expr> {
        if self.is_dict_open() {
            return self.dict_literal();
        }
        if self.is_record_open() {
            self.record_literal()
        } else {
            let block = self.block()?;
            Ok(Expr {
                span: block.span,
                kind: ExprKind::Block(block),
            })
        }
    }

    /// §4.2 block: `{` consumed in ambient mode; body in Keep; items
    /// newline-separated.
    /// Last item must be an expression (R-M2-10 → E0018 report-and-continue).
    /// Participates in R-M2-18 via `with_depth`. Item failures recover via
    /// `sync_block_item` (R-M2-22 — drop the failed item, first error only).
    ///
    /// R-M2-37 / §1.5: `{` must be expected in the *ambient* newline mode.
    /// Callers in Skip (call args, parens, match-arm bodies, template holes)
    /// may peek `{` past a pending Newline; entering Keep before consuming
    /// `{` would re-surface that Newline and reject legal code (E0011).
    fn block(&mut self) -> PResult<Block> {
        let lbrace = self.expect(&TokenKind::LBrace, "to open a block")?;
        let start = lbrace.span;
        self.with_depth(start, |p| {
            p.with_mode(NewlineMode::Keep, |p| -> PResult<Block> {
                let mut items = Vec::new();
                while matches!(p.peek().kind, TokenKind::Newline) {
                    p.bump();
                }
                while !matches!(p.peek().kind, TokenKind::RBrace | TokenKind::Eof) {
                    let entry = p.delim_depth;
                    let item_result = if matches!(p.peek().kind, TokenKind::Let) {
                        p.block_let()
                    } else {
                        p.expr().map(BlockItem::Expr)
                    };
                    match item_result {
                        Ok(item) => {
                            // Keep the parsed item; the separator check only
                            // aborts the next-item boundary (PLAN.md item 11).
                            items.push(item);
                            if !matches!(
                                p.peek().kind,
                                TokenKind::Newline | TokenKind::RBrace | TokenKind::Eof
                            ) {
                                let span = p.peek().span;
                                let _ = p.error(
                                    Code::E0011,
                                    span,
                                    "expected a newline between block items".into(),
                                    None,
                                );
                                p.sync_block_item(entry);
                            }
                            while matches!(p.peek().kind, TokenKind::Newline) {
                                p.bump();
                            }
                        }
                        Err(Abort) => {
                            p.sync_block_item(entry);
                            while matches!(p.peek().kind, TokenKind::Newline) {
                                p.bump();
                            }
                        }
                    }
                }
                let end_tok = p.expect(&TokenKind::RBrace, "to close a block")?;
                let span = Span {
                    file: start.file,
                    start: start.start,
                    end: end_tok.span.end,
                };
                if items.is_empty() {
                    p.report(
                        Code::E0018,
                        span,
                        "a block must end with an expression".into(),
                        Some("end with a value expression".into()),
                    );
                } else if let Some(BlockItem::Let(bl)) = items.last() {
                    p.report(
                        Code::E0018,
                        bl.span,
                        "a block must end with an expression".into(),
                        Some("end with a value expression".into()),
                    );
                }
                Ok(Block { span, items })
            })
        })
    }

    /// `let lhs [: Type] = value` inside a block. Span = let..value.
    fn block_let(&mut self) -> PResult<BlockItem> {
        let start = self.bump().span; // `let`
        let lhs = self.let_lhs()?;
        let annotation = if self.eat(&TokenKind::Colon) {
            Some(self.type_expr()?)
        } else {
            None
        };
        self.expect(&TokenKind::Eq, "after a let binding")?;
        let value = self.expr()?;
        Ok(BlockItem::Let(BlockLet {
            span: span_join(start, value.span),
            lhs,
            annotation,
            value,
        }))
    }

    /// Required-block position (if/else branch or function/test body).
    /// Record-classified `{` → E0017 with per-position wording (R-M2-9).
    pub(super) fn required_block(&mut self, pos: BlockPos) -> PResult<Block> {
        if !matches!(self.peek().kind, TokenKind::LBrace) {
            let found = describe_kind(&self.peek().kind);
            let span = self.peek().span;
            return Err(self.error(
                Code::E0011,
                span,
                format!("expected a block, found {found}"),
                None,
            ));
        }
        if self.is_record_open() || self.is_dict_open() {
            let span = self.peek().span;
            match pos {
                BlockPos::IfBranch => {
                    return Err(self.error(
                        Code::E0017,
                        span,
                        "this brace opens a record or dict literal, but an `if`/`else` branch must be a block"
                            .into(),
                        Some("a branch needs a non-empty block with a value".into()),
                    ));
                }
                BlockPos::Body => {
                    return Err(self.error(
                        Code::E0017,
                        span,
                        "this brace opens a record literal, but a body must be a block".into(),
                        None,
                    ));
                }
            }
        }
        self.block()
    }

    /// `if (cond) { … } else { … }` / `else if` (R-M2-11 parenthesized cond).
    fn if_expr(&mut self) -> PResult<Expr> {
        let start = self.bump().span; // `if`
        if !matches!(self.peek().kind, TokenKind::LParen) {
            let span = self.peek().span;
            return Err(self.error(
                Code::E0011,
                span,
                "if condition must be parenthesized".into(),
                Some("if (cond) { … }".into()),
            ));
        }
        let cond = self.with_mode(NewlineMode::Skip, |p| -> PResult<Expr> {
            p.expect(&TokenKind::LParen, "to open an if condition")?;
            let c = p.expr()?;
            p.expect(&TokenKind::RParen, "to close an if condition")?;
            Ok(c)
        })?;
        let then = self.required_block(BlockPos::IfBranch)?;
        let mut end = then.span.end;
        let else_ = if matches!(self.peek().kind, TokenKind::Else) {
            self.bump(); // `else`
            if matches!(self.peek().kind, TokenKind::LBrace) {
                let b = self.required_block(BlockPos::IfBranch)?;
                end = b.span.end;
                Some(ElseBranch::Block(b))
            } else if matches!(self.peek().kind, TokenKind::If) {
                // R-M2-18: else-if recursion must share the nesting counter so
                // long chains emit E0024 instead of overflowing the stack.
                let if_span = self.peek().span;
                let inner = self.with_depth(if_span, |p| p.if_expr())?;
                end = inner.span.end;
                match inner.kind {
                    ExprKind::If(if_expr) => Some(ElseBranch::If(Box::new(if_expr))),
                    _ => {
                        // if_expr always builds ExprKind::If.
                        return Err(self.error(
                            Code::E0011,
                            inner.span,
                            "internal: else-if did not produce an if expression".into(),
                            None,
                        ));
                    }
                }
            } else {
                let found = describe_kind(&self.peek().kind);
                let span = self.peek().span;
                return Err(self.error(
                    Code::E0011,
                    span,
                    format!("expected a block or `if` after `else`, found {found}"),
                    None,
                ));
            }
        } else {
            None
        };
        Ok(Expr {
            span: Span {
                file: start.file,
                start: start.start,
                end,
            },
            kind: ExprKind::If(IfExpr {
                cond: Box::new(cond),
                then,
                else_,
            }),
        })
    }

    /// `match scrutinee { arm, … }` or `match scrutinee | arm | …` (R-MATCH-BARS).
    /// Skip-mode body; ≥1 arm (R-M2-31). Scrutinee `{` follows general §2.5
    /// (R-M2-27). Guard sets `in_guard` around the guard expression only
    /// (R-M2-29).
    ///
    /// Bar form: each arm is introduced by `|`. Or-patterns inside an arm
    /// still use `|` between alternatives and bind tighter than arm separators
    /// because `pattern()` consumes them before `=>`. Nested bar-matches in
    /// an arm body are greedy (they absorb following `| arm` tokens); parenthesize
    /// or use braces for the inner match when needed.
    fn match_expr(&mut self) -> PResult<Expr> {
        use crate::ast::MatchStyle;

        let start = self.bump().span; // `match`
        let scrutinee = self.expr()?;
        match &self.peek().kind {
            TokenKind::LBrace => {
                let (arms, end_byte) =
                    self.with_mode(NewlineMode::Skip, |p| -> PResult<(Vec<MatchArm>, u32)> {
                        p.expect(&TokenKind::LBrace, "to open a match body")?;
                        let mut arms = Vec::new();
                        if matches!(p.peek().kind, TokenKind::RBrace) {
                            let span = p.peek().span;
                            return Err(p.error(
                                Code::E0011,
                                span,
                                "match must have at least one arm".into(),
                                None,
                            ));
                        }
                        loop {
                            let arm = p.match_arm()?;
                            arms.push(arm);
                            if p.eat(&TokenKind::Comma) {
                                if matches!(p.peek().kind, TokenKind::RBrace) {
                                    break;
                                }
                                continue;
                            }
                            break;
                        }
                        let end_tok = p.expect(&TokenKind::RBrace, "to close a match body")?;
                        Ok((arms, end_tok.span.end))
                    })?;
                Ok(Expr {
                    span: Span {
                        file: start.file,
                        start: start.start,
                        end: end_byte,
                    },
                    kind: ExprKind::Match {
                        scrutinee: Box::new(scrutinee),
                        arms,
                        style: MatchStyle::Braced,
                    },
                })
            }
            TokenKind::Pipe => {
                let (arms, end_byte) =
                    self.with_mode(NewlineMode::Skip, |p| -> PResult<(Vec<MatchArm>, u32)> {
                        let mut arms = Vec::new();
                        loop {
                            p.expect(&TokenKind::Pipe, "to introduce a match arm")?;
                            let arm = p.match_arm()?;
                            let end = arm.span.end;
                            arms.push(arm);
                            if !matches!(p.peek().kind, TokenKind::Pipe) {
                                return Ok((arms, end));
                            }
                        }
                    })?;
                if arms.is_empty() {
                    let span = self.peek().span;
                    return Err(self.error(
                        Code::E0011,
                        span,
                        "match must have at least one arm".into(),
                        None,
                    ));
                }
                Ok(Expr {
                    span: Span {
                        file: start.file,
                        start: start.start,
                        end: end_byte,
                    },
                    kind: ExprKind::Match {
                        scrutinee: Box::new(scrutinee),
                        arms,
                        style: MatchStyle::Bars,
                    },
                })
            }
            _ => {
                let found = describe_kind(&self.peek().kind);
                let span = self.peek().span;
                Err(self.error(
                    Code::E0011,
                    span,
                    format!("expected `{{` or `|` to open a match body, found {found}"),
                    None,
                ))
            }
        }
    }

    /// One match arm: `pattern (if guard)? => body`.
    fn match_arm(&mut self) -> PResult<MatchArm> {
        let pattern = self.pattern()?;
        let guard = if matches!(self.peek().kind, TokenKind::If) {
            self.bump(); // `if`
            let saved = self.in_guard;
            self.in_guard = true;
            let result = self.expr();
            self.in_guard = saved;
            Some(result?)
        } else {
            None
        };
        self.expect(&TokenKind::FatArrow, "after a match pattern")?;
        let body = self.expr()?;
        Ok(MatchArm {
            span: span_join(pattern.span, body.span),
            pattern,
            guard,
            body,
        })
    }

    /// Template primary / tagged fold result. Hole expressions push Skip
    /// (§1.5); `bump` already counts TemplateHead/Tail depth (do not
    /// double-count).
    fn template(&mut self, tag: Option<TemplateTag>) -> PResult<Expr> {
        match &self.peek().kind {
            TokenKind::TemplateComplete(text) => {
                let text = text.clone();
                let tok = self.bump();
                let head = TemplateText {
                    value: text,
                    span: tok.span,
                };
                let start = tag_start_span(&tag).unwrap_or(tok.span);
                Ok(Expr {
                    span: span_join(start, tok.span),
                    kind: ExprKind::Template(Template {
                        tag,
                        head,
                        rest: Vec::new(),
                    }),
                })
            }
            TokenKind::TemplateHead(text) => {
                let text = text.clone();
                let head_tok = self.bump(); // delim_depth +1 via bump
                let head = TemplateText {
                    value: text,
                    span: head_tok.span,
                };
                let mut rest: Vec<(Expr, TemplateText)> = Vec::new();
                loop {
                    // Each hole is a Skip context (§1.5). Terminator match
                    // stays inside Skip (R-M2-37): the hole expr's Pratt loop
                    // may peek past a trailing Newline without consuming it;
                    // ambient Keep would re-surface that Newline as E0011.
                    let (hole, text, is_tail, end_span) =
                        self.with_mode(NewlineMode::Skip, |p| -> PResult<_> {
                            let hole = p.expr()?;
                            match &p.peek().kind {
                                TokenKind::TemplateMiddle(text) => {
                                    let text = text.clone();
                                    let mid = p.bump(); // net 0 depth
                                    Ok((
                                        hole,
                                        TemplateText {
                                            value: text,
                                            span: mid.span,
                                        },
                                        false,
                                        mid.span,
                                    ))
                                }
                                TokenKind::TemplateTail(text) => {
                                    let text = text.clone();
                                    let tail = p.bump(); // delim_depth -1
                                    Ok((
                                        hole,
                                        TemplateText {
                                            value: text,
                                            span: tail.span,
                                        },
                                        true,
                                        tail.span,
                                    ))
                                }
                                other => {
                                    let found = describe_kind(other);
                                    let span = p.peek().span;
                                    Err(p.error(
                                        Code::E0011,
                                        span,
                                        format!(
                                            "expected template middle or tail after a hole, found {found}"
                                        ),
                                        None,
                                    ))
                                }
                            }
                        })?;
                    rest.push((hole, text));
                    if is_tail {
                        let start = tag_start_span(&tag).unwrap_or(head_tok.span);
                        return Ok(Expr {
                            span: span_join(start, end_span),
                            kind: ExprKind::Template(Template { tag, head, rest }),
                        });
                    }
                }
            }
            other => {
                let found = describe_kind(other);
                let span = self.peek().span;
                Err(self.error(
                    Code::E0011,
                    span,
                    format!("expected a template literal, found {found}"),
                    None,
                ))
            }
        }
    }

    /// First non-Newline token inside `{` is: `ident :` | `...` | `..` | `}`
    /// → record (R-M2-32 includes DotDot so `{ ..p }` takes the record path).
    fn is_record_open(&self) -> bool {
        // Current peek is `{`. Look past it, skipping Newlines.
        let start = self.raw_pos_of_peek();
        if !matches!(
            self.tokens.get(start).map(|t| &t.kind),
            Some(TokenKind::LBrace)
        ) {
            return false;
        }
        let mut i = start + 1;
        while i < self.tokens.len() && matches!(self.tokens[i].kind, TokenKind::Newline) {
            i += 1;
        }
        match self.tokens.get(i).map(|t| &t.kind) {
            Some(TokenKind::Ellipsis) | Some(TokenKind::DotDot) | Some(TokenKind::RBrace) => true,
            Some(TokenKind::LowerIdent(_)) => {
                // `:` must be the next token; Newline after the ident is not a
                // continuation (§2.4), so `{ x \n : 1 }` is a block, not a record.
                matches!(
                    self.tokens.get(i + 1).map(|t| &t.kind),
                    Some(TokenKind::Colon)
                )
            }
            _ => false,
        }
    }

    /// Dict literal when the first key is an **expression** form, not `ident:`
    /// (R-DICT-LITERAL): `"a":`, `1:`, `true:`, …
    /// Empty `{}` stays a record (empty dict needs a type annotation on `{}`).
    fn is_dict_open(&self) -> bool {
        let start = self.raw_pos_of_peek();
        if !matches!(
            self.tokens.get(start).map(|t| &t.kind),
            Some(TokenKind::LBrace)
        ) {
            return false;
        }
        let mut i = start + 1;
        while i < self.tokens.len() && matches!(self.tokens[i].kind, TokenKind::Newline) {
            i += 1;
        }
        // Literal / keyword keys followed immediately by `:` (Skip-mode style).
        match self.tokens.get(i).map(|t| &t.kind) {
            Some(
                TokenKind::Str(_)
                | TokenKind::Int(_)
                | TokenKind::Float(_)
                | TokenKind::True
                | TokenKind::False,
            ) => matches!(
                self.tokens.get(i + 1).map(|t| &t.kind),
                Some(TokenKind::Colon)
            ),
            _ => false,
        }
    }

    /// Dict literal in Skip mode: `key_expr : value_expr` pairs (expression keys).
    fn dict_literal(&mut self) -> PResult<Expr> {
        use crate::ast::DictLitEntry;
        let start = self.peek().span;
        self.with_mode(NewlineMode::Skip, |p| {
            p.expect(&TokenKind::LBrace, "to open a dict literal")?;
            let mut entries = Vec::new();
            if !matches!(p.peek().kind, TokenKind::RBrace) {
                loop {
                    // Identifier `name:` is a record field — not legal inside a
                    // dict literal (key form decides; no mixing).
                    if matches!(p.peek().kind, TokenKind::LowerIdent(_))
                        && matches!(p.nth(1).kind, TokenKind::Colon)
                    {
                        let span = p.peek().span;
                        return Err(p.error(
                            Code::E0011,
                            span,
                            "dict literal keys must be expressions (e.g. `\"a\": …`), not bare field names"
                                .into(),
                            Some(
                                "use `{ a: 1 }` for a record, or quote the key: `{ \"a\": 1 }`"
                                    .into(),
                            ),
                        ));
                    }
                    if matches!(p.peek().kind, TokenKind::Ellipsis | TokenKind::DotDot) {
                        let span = p.peek().span;
                        return Err(p.error(
                            Code::E0011,
                            span,
                            "dict literals do not support spread".into(),
                            Some("build with `dict.from` / `dict.insert` instead".into()),
                        ));
                    }
                    let key = p.expr_bp(0)?;
                    p.expect(&TokenKind::Colon, "after a dict literal key")?;
                    let value = p.expr_bp(0)?;
                    entries.push(DictLitEntry { key, value });
                    if p.eat(&TokenKind::Comma) {
                        if matches!(p.peek().kind, TokenKind::RBrace) {
                            break;
                        }
                        continue;
                    }
                    break;
                }
            }
            let end_tok = p.expect(&TokenKind::RBrace, "to close a dict literal")?;
            Ok(Expr {
                span: Span {
                    file: start.file,
                    start: start.start,
                    end: end_tok.span.end,
                },
                kind: ExprKind::DictLit(entries),
            })
        })
    }

    /// Record literal in Skip mode: `name: expr` or `...expr`; `..expr` → E0027.
    /// No puns in record literals.
    fn record_literal(&mut self) -> PResult<Expr> {
        let start = self.peek().span;
        self.with_mode(NewlineMode::Skip, |p| {
            p.expect(&TokenKind::LBrace, "to open a record literal")?;
            let mut items = Vec::new();
            if !matches!(p.peek().kind, TokenKind::RBrace) {
                loop {
                    if matches!(p.peek().kind, TokenKind::Ellipsis) {
                        p.bump(); // `...`
                        let expr = p.expr_bp(0)?;
                        items.push(RecordItem::Spread(expr));
                    } else if matches!(p.peek().kind, TokenKind::DotDot) {
                        let span = p.peek().span;
                        return Err(p.error(
                            Code::E0027,
                            span,
                            "record spread is `...p`".into(),
                            Some("write `...p` (three dots), not `..p`".into()),
                        ));
                    } else if matches!(p.peek().kind, TokenKind::LowerIdent(_))
                        && matches!(p.nth(1).kind, TokenKind::Colon)
                    {
                        let name = p.expect_lower("as a record field name")?;
                        p.expect(&TokenKind::Colon, "after a record field name")?;
                        let value = p.expr_bp(0)?;
                        items.push(RecordItem::Field { name, value });
                    } else {
                        let found = describe_kind(&p.peek().kind);
                        let span = p.peek().span;
                        return Err(p.error(
                            Code::E0011,
                            span,
                            format!(
                                "expected a record field `name: expr` or `...expr`, found {found}"
                            ),
                            None,
                        ));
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
            let end_tok = p.expect(&TokenKind::RBrace, "to close a record literal")?;
            Ok(Expr {
                span: Span {
                    file: start.file,
                    start: start.start,
                    end: end_tok.span.end,
                },
                kind: ExprKind::Record(items),
            })
        })
    }

    /// Call argument list. `(` is the current peek; returns `(args, end_byte)`.
    /// Labeled on LowerIdent+Colon; `..e` spread; `...e` → E0027; else Bare.
    fn call_args(&mut self) -> PResult<(Vec<Arg>, u32)> {
        self.with_mode(NewlineMode::Skip, |p| {
            p.expect(&TokenKind::LParen, "to open a call argument list")?;
            let mut args = Vec::new();
            if !matches!(p.peek().kind, TokenKind::RParen) {
                loop {
                    if matches!(p.peek().kind, TokenKind::Ellipsis) {
                        let span = p.peek().span;
                        return Err(p.error(
                            Code::E0027,
                            span,
                            "constructor spread in call args is `..u`".into(),
                            Some("write `..u` (two dots), not `...u`".into()),
                        ));
                    }
                    if matches!(p.peek().kind, TokenKind::DotDot) {
                        p.bump(); // `..`
                        let expr = p.expr_bp(0)?;
                        args.push(Arg::Spread(expr));
                    } else if matches!(
                        p.peek().kind,
                        TokenKind::LowerIdent(_) | TokenKind::Underscore
                    ) && matches!(p.nth(1).kind, TokenKind::Colon)
                    {
                        let label = p.expect_lower("as a labeled argument")?;
                        p.expect(&TokenKind::Colon, "after an argument label")?;
                        let value = p.expr_bp(0)?;
                        args.push(Arg::Labeled { label, value });
                    } else {
                        let expr = p.expr_bp(0)?;
                        args.push(Arg::Bare(expr));
                    }
                    if p.eat(&TokenKind::Comma) {
                        if matches!(p.peek().kind, TokenKind::RParen) {
                            break;
                        }
                        continue;
                    }
                    break;
                }
            }
            let end_tok = p.expect(&TokenKind::RParen, "to close a call argument list")?;
            Ok((args, end_tok.span.end))
        })
    }
}

// ─────────────────────────── helpers ───────────────────────────

/// Infix classification for the Pratt loop.
enum InfixOp {
    Binary(BinaryOp),
    Pipe(PipeOp),
}

/// Binding powers from the shared operator table (R-M3-14). Returns `(lbp, rbp, op)`.
fn infix_info(kind: &TokenKind) -> Option<(u8, u8, InfixOp)> {
    let info = crate::operator::infix_operator_for_token(kind)?;
    let op = match info.kind {
        crate::operator::InfixOperatorKind::Binary(b) => InfixOp::Binary(b),
        crate::operator::InfixOperatorKind::Pipe(p) => InfixOp::Pipe(p),
    };
    Some((info.lbp(), info.rbp(), op))
}

/// Whether `kind` can begin an expression (R-TERNARY lookahead after `?`).
fn can_start_expr(kind: &TokenKind) -> bool {
    matches!(
        kind,
        TokenKind::Int(_)
            | TokenKind::Float(_)
            | TokenKind::Str(_)
            | TokenKind::True
            | TokenKind::False
            | TokenKind::LowerIdent(_)
            | TokenKind::UpperIdent(_)
            | TokenKind::LParen
            | TokenKind::LBrace
            | TokenKind::LBracket
            | TokenKind::Lt // JSX element / fragment
            | TokenKind::Bang
            | TokenKind::Minus
            | TokenKind::Await
            | TokenKind::Try
            | TokenKind::If
            | TokenKind::Match
            | TokenKind::Async
            | TokenKind::Panic
            | TokenKind::Inspect
            | TokenKind::TemplateHead(_)
            | TokenKind::TemplateComplete(_)
    )
}

// ── JSX desugar helpers (no new AST kinds) ─────────────────────────────

/// Token can begin a JSX attribute name (lowercase ident or reserved word).
fn jsx_attr_name_start(kind: &TokenKind) -> bool {
    matches!(kind, TokenKind::LowerIdent(_)) || jsx_keyword_attr_name(kind).is_some()
}

/// Map reserved keywords to their HTML attribute spelling when used as attr names.
fn jsx_keyword_attr_name(kind: &TokenKind) -> Option<&'static str> {
    match kind {
        TokenKind::Type => Some("type"),
        TokenKind::As => Some("as"),
        TokenKind::Let => Some("let"),
        TokenKind::If => Some("if"),
        TokenKind::Else => Some("else"),
        TokenKind::Match => Some("match"),
        TokenKind::Return => Some("return"),
        TokenKind::Produce => Some("produce"),
        TokenKind::Async => Some("async"),
        TokenKind::Await => Some("await"),
        TokenKind::Try => Some("try"),
        TokenKind::Extern => Some("extern"),
        TokenKind::Test => Some("test"),
        TokenKind::Panic => Some("panic"),
        TokenKind::Inspect => Some("inspect"),
        TokenKind::True => Some("true"),
        TokenKind::False => Some("false"),
        TokenKind::Void => Some("void"),
        TokenKind::Private => Some("private"),
        TokenKind::Function => Some("function"),
        TokenKind::Export => Some("export"),
        TokenKind::Import => Some("import"),
        _ => None,
    }
}

fn tag_ref(tag: &JsxTag) -> JsxTag {
    match tag {
        JsxTag::Host(s) => JsxTag::Host(s.clone()),
        JsxTag::Component(s) => JsxTag::Component(s.clone()),
        JsxTag::Fragment => JsxTag::Fragment,
    }
}



fn ui_member(method: &str, span: Span) -> Expr {
    Expr {
        span,
        kind: ExprKind::Field {
            base: Box::new(Expr {
                span,
                kind: ExprKind::Var("ui".into()),
            }),
            name: LowerName {
                name: method.into(),
                span,
            },
        },
    }
}

fn labeled_arg(label: &str, value: Expr) -> Arg {
    let span = value.span;
    Arg::Labeled {
        label: LowerName {
            name: label.into(),
            span,
        },
        value,
    }
}

fn jsx_prop_ctor(name: String, value: Expr, span: Span) -> Expr {
    Expr {
        span: span_join(span, value.span),
        kind: ExprKind::Call {
            callee: Box::new(Expr {
                span,
                kind: ExprKind::CtorName("Prop".into()),
            }),
            args: vec![
                labeled_arg("name", Expr {
                    span,
                    kind: ExprKind::Str(name),
                }),
                labeled_arg("value", value),
            ],
        },
    }
}

/// Attribute values must be `String` for `Prop` / `renderHtml`.
/// Coerce int/bool *literals* to strings; leave other expressions as-is so
/// `class={cls}` keeps the raw String (do **not** wrap in `inspect` —
/// `inspect` JSON-quotes strings and would emit `class="&quot;…&quot;"`).
/// Non-String expressions are a type error at the call site (R-JSX).
fn jsx_attr_value_as_string(value: Expr) -> Expr {
    match &value.kind {
        ExprKind::Str(_) => value,
        ExprKind::Int(n) => Expr {
            span: value.span,
            kind: ExprKind::Str(n.to_string()),
        },
        ExprKind::Bool(b) => Expr {
            span: value.span,
            kind: ExprKind::Str(if *b { "true".into() } else { "false".into() }),
        },
        _ => value,
    }
}

/// True when `e` is likely a `List<VNode>` (use as the whole `children` list).
///
/// Only list literals and list-producing calls/pipes (`map` / `filter` /
/// `append` / `prepend`). Bare pipes like `{title |> string.trim}` must **not**
/// be treated as children lists (they are single string/node holes).
fn is_likely_vnode_list(e: &Expr) -> bool {
    match &e.kind {
        ExprKind::List(_) => true,
        ExprKind::Call { callee, .. } => is_list_producing_callee(callee),
        // Pipes are left-associated: only treat as a children list when some
        // stage is a list combinator (`map` / `filter` / …).
        ExprKind::Pipe { subject, stage, .. } => {
            is_list_producing_stage(stage) || is_likely_vnode_list(subject)
        }
        _ => false,
    }
}

fn is_list_producing_callee(callee: &Expr) -> bool {
    match &callee.kind {
        ExprKind::Field { name, .. } => {
            matches!(name.name.as_str(), "map" | "filter" | "append" | "prepend")
        }
        _ => false,
    }
}

fn is_list_producing_stage(stage: &Expr) -> bool {
    match &stage.kind {
        ExprKind::Field { name, .. } => {
            matches!(name.name.as_str(), "map" | "filter" | "append" | "prepend")
        }
        ExprKind::Call { callee, .. } => is_list_producing_callee(callee),
        _ => false,
    }
}

/// Build the `children` argument: a lone list-producing expr is used as-is;
/// otherwise wrap each child and build a list.
fn jsx_children_arg(kids: Vec<Expr>, span: Span) -> Expr {
    if kids.len() == 1 && is_likely_vnode_list(&kids[0]) {
        return kids.into_iter().next().unwrap();
    }
    Expr {
        span,
        kind: ExprKind::List(kids.into_iter().map(jsx_wrap_child).collect()),
    }
}

/// Coerce a JSX child to a list element for `children: List<VNode>`.
///
/// **Only literals** become `ui.text` here (syntax-unambiguous). All other
/// holes stay as written: `String` holes are lifted to `Text` by type-directed
/// coercion at check/codegen (R-JSX); `VNode` holes pass through unchanged.
/// Parse-time must not guess text vs node (no `ui.text` on vars/fields).
fn jsx_wrap_child(e: Expr) -> Expr {
    match &e.kind {
        ExprKind::Str(_) => {
            let span = e.span;
            Expr {
                span,
                kind: ExprKind::Call {
                    callee: Box::new(ui_member("text", span)),
                    args: vec![labeled_arg("of", e)],
                },
            }
        }
        ExprKind::Int(n) => {
            let span = e.span;
            Expr {
                span,
                kind: ExprKind::Call {
                    callee: Box::new(ui_member("text", span)),
                    args: vec![labeled_arg(
                        "of",
                        Expr {
                            span,
                            kind: ExprKind::Str(n.to_string()),
                        },
                    )],
                },
            }
        }
        ExprKind::Bool(b) => {
            let span = e.span;
            Expr {
                span,
                kind: ExprKind::Call {
                    callee: Box::new(ui_member("text", span)),
                    args: vec![labeled_arg(
                        "of",
                        Expr {
                            span,
                            kind: ExprKind::Str(if *b { "true".into() } else { "false".into() }),
                        },
                    )],
                },
            }
        }
        // Nested trees, calls, vars, fields, pipes, … — leave bare for typing.
        _ => e,
    }
}

fn jsx_frag_call(children: Vec<Expr>, span: Span) -> Expr {
    Expr {
        span,
        kind: ExprKind::Call {
            callee: Box::new(ui_member("frag", span)),
            args: vec![labeled_arg("children", jsx_children_arg(children, span))],
        },
    }
}

fn jsx_open_call(tag: &JsxTag, props: Vec<Expr>, children: Vec<Expr>, span: Span) -> Expr {
    match tag {
        JsxTag::Fragment => jsx_frag_call(children, span),
        JsxTag::Host(name) => Expr {
            span,
            kind: ExprKind::Call {
                callee: Box::new(ui_member("el", span)),
                args: vec![
                    labeled_arg(
                        "tag",
                        Expr {
                            span,
                            kind: ExprKind::Str(name.clone()),
                        },
                    ),
                    labeled_arg(
                        "props",
                        Expr {
                            span,
                            kind: ExprKind::List(props),
                        },
                    ),
                    labeled_arg("children", jsx_children_arg(children, span)),
                ],
            },
        },
        JsxTag::Component(name) => {
            let fn_name = decapitalize(name);
            let mut args: Vec<Arg> = props
                .into_iter()
                .filter_map(|p| {
                    // Prop(name: "x", value: v) → labeled arg x: v
                    match &p.kind {
                        ExprKind::Call { args, .. } if args.len() == 2 => {
                            let n = match &args[0] {
                                Arg::Labeled { value, .. } => match &value.kind {
                                    ExprKind::Str(s) => Some(s.clone()),
                                    _ => None,
                                },
                                _ => None,
                            }?;
                            let v = match &args[1] {
                                Arg::Labeled { value, .. } => value.clone(),
                                Arg::Bare(value) => value.clone(),
                                _ => return None,
                            };
                            Some(labeled_arg(&n, v))
                        }
                        _ => None,
                    }
                })
                .collect();
            if !children.is_empty() {
                args.push(labeled_arg("children", jsx_children_arg(children, span)));
            }
            Expr {
                span,
                kind: ExprKind::Call {
                    callee: Box::new(Expr {
                        span,
                        kind: ExprKind::Var(fn_name),
                    }),
                    args,
                },
            }
        }
    }
}

fn decapitalize(name: &str) -> String {
    let mut chars = name.chars();
    match chars.next() {
        Some(c) => c.to_lowercase().collect::<String>() + chars.as_str(),
        None => String::new(),
    }
}

impl<'a> Parser<'a> {
    /// R-M2-6: pipe stage shape is Var | Field-chain | CtorName | Call.
    /// Parenthesized stages (`(f)`, `(f(x))`, `(m.f)`) are rejected even when
    /// the erased kind would otherwise match — parens are recorded on the
    /// parser, not in the AST.
    fn is_valid_pipe_stage(&self, e: &Expr) -> bool {
        if self.is_parenthesized(e.span) {
            return false;
        }
        match &e.kind {
            ExprKind::Var(_) | ExprKind::CtorName(_) | ExprKind::Call { .. } => true,
            ExprKind::Field { base, .. } => self.is_field_chain_base(base),
            _ => false,
        }
    }

    fn is_field_chain_base(&self, e: &Expr) -> bool {
        if self.is_parenthesized(e.span) {
            return false;
        }
        match &e.kind {
            ExprKind::Var(_) => true,
            ExprKind::Field { base, .. } => self.is_field_chain_base(base),
            _ => false,
        }
    }
}

/// Followers of bare `return` (R-M2-7) — no operand present.
fn is_bare_return_follower(kind: &TokenKind) -> bool {
    matches!(
        kind,
        TokenKind::Newline
            | TokenKind::RBrace
            | TokenKind::RParen
            | TokenKind::RBracket
            | TokenKind::Eof
            | TokenKind::Comma
            | TokenKind::FatArrow
            | TokenKind::TemplateMiddle(_)
            | TokenKind::TemplateTail(_)
            | TokenKind::JsxEmbedMiddle(_)
            | TokenKind::JsxEmbedTail(_)
    )
}

/// Start span of a template tag, if any (for the overall template Expr span).
fn tag_start_span(tag: &Option<TemplateTag>) -> Option<Span> {
    match tag {
        Some(TemplateTag::Bare(n)) => Some(n.span),
        Some(TemplateTag::Qualified { module, .. }) => Some(module.span),
        None => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ast::{
        BinaryOp, BlockItem, ElseBranch, ExprKind, LetLhs, PatternKind, PipeOp, RecordItem,
        TemplateTag, TypeExprKind, UnaryOp,
    };
    use crate::diag::{Code, FileId, SourceFile, SourceFileInput};
    use crate::lexer::lex;
    use crate::parser::Parser;
    use crate::parser::test_util::*;

    // ─────────────────────────── T4: expressions ───────────────────────────

    #[test]
    fn expr_coalesce_right_assoc() {
        // `a ?? b ?? c` = Coalesce(a, Coalesce(b, c))
        let e = expr_of("a ?? b ?? c");
        match &e.kind {
            ExprKind::Binary {
                op: BinaryOp::Coalesce,
                lhs,
                rhs,
            } => {
                assert_var(lhs, "a");
                match &rhs.kind {
                    ExprKind::Binary {
                        op: BinaryOp::Coalesce,
                        lhs: b,
                        rhs: c,
                    } => {
                        assert_var(b, "b");
                        assert_var(c, "c");
                    }
                    other => panic!("expected nested Coalesce, got {other:?}"),
                }
            }
            other => panic!("expected Coalesce, got {other:?}"),
        }
    }

    #[test]
    fn expr_mul_binds_tighter_than_add_and_not_field() {
        // `a + b * c` = Add(a, Mul(b, c))
        let e = expr_of("a + b * c");
        match &e.kind {
            ExprKind::Binary {
                op: BinaryOp::Add,
                lhs,
                rhs,
            } => {
                assert_var(lhs, "a");
                match &rhs.kind {
                    ExprKind::Binary {
                        op: BinaryOp::Mul,
                        lhs: b,
                        rhs: c,
                    } => {
                        assert_var(b, "b");
                        assert_var(c, "c");
                    }
                    other => panic!("expected Mul, got {other:?}"),
                }
            }
            other => panic!("expected Add, got {other:?}"),
        }

        // `!x.f` = Not(Field(x, f))
        let e = expr_of("!x.f");
        match &e.kind {
            ExprKind::Unary {
                op: UnaryOp::Not,
                operand,
            } => match &operand.kind {
                ExprKind::Field { base, name } => {
                    assert_var(base, "x");
                    assert_eq!(name.name, "f");
                }
                other => panic!("expected Field, got {other:?}"),
            },
            other => panic!("expected Not, got {other:?}"),
        }
    }

    #[test]
    fn expr_relative_ordering_eq_or_and_lt() {
        // `a == b || c && d` = Or(Eq(a,b), And(c,d))
        let e = expr_of("a == b || c && d");
        match &e.kind {
            ExprKind::Binary {
                op: BinaryOp::Or,
                lhs,
                rhs,
            } => {
                match &lhs.kind {
                    ExprKind::Binary {
                        op: BinaryOp::Eq,
                        lhs: a,
                        rhs: b,
                    } => {
                        assert_var(a, "a");
                        assert_var(b, "b");
                    }
                    other => panic!("expected Eq, got {other:?}"),
                }
                match &rhs.kind {
                    ExprKind::Binary {
                        op: BinaryOp::And,
                        lhs: c,
                        rhs: d,
                    } => {
                        assert_var(c, "c");
                        assert_var(d, "d");
                    }
                    other => panic!("expected And, got {other:?}"),
                }
            }
            other => panic!("expected Or, got {other:?}"),
        }

        // `a < b == c` = Eq(Lt(a,b), c)
        let e = expr_of("a < b == c");
        match &e.kind {
            ExprKind::Binary {
                op: BinaryOp::Eq,
                lhs,
                rhs,
            } => {
                match &lhs.kind {
                    ExprKind::Binary {
                        op: BinaryOp::Lt,
                        lhs: a,
                        rhs: b,
                    } => {
                        assert_var(a, "a");
                        assert_var(b, "b");
                    }
                    other => panic!("expected Lt, got {other:?}"),
                }
                assert_var(rhs, "c");
            }
            other => panic!("expected Eq, got {other:?}"),
        }
    }

    #[test]
    fn expr_keyword_forms_positives() {
        // `return Err(e)` = Return(Call(CtorName Err, [Bare Var e]))
        let e = expr_of("return Err(e)");
        match &e.kind {
            ExprKind::Return(inner) => match &inner.kind {
                ExprKind::Call { callee, args } => {
                    match &callee.kind {
                        ExprKind::CtorName(n) => assert_eq!(n, "Err"),
                        other => panic!("expected CtorName Err, got {other:?}"),
                    }
                    assert_eq!(args.len(), 1);
                    match &args[0] {
                        Arg::Bare(v) => assert_var(v, "e"),
                        other => panic!("expected Bare, got {other:?}"),
                    }
                }
                other => panic!("expected Call, got {other:?}"),
            },
            other => panic!("expected Return, got {other:?}"),
        }

        // `panic(msg)` / `inspect(user)`
        let e = expr_of("panic(msg)");
        match &e.kind {
            ExprKind::Panic(inner) => assert_var(inner, "msg"),
            other => panic!("expected Panic, got {other:?}"),
        }
        let e = expr_of("inspect(user)");
        match &e.kind {
            ExprKind::Inspect(inner) => assert_var(inner, "user"),
            other => panic!("expected Inspect, got {other:?}"),
        }
    }

    #[test]
    fn expr_try_grouping() {
        // `(try e) + 1` = Add(Propagate(e), 1)
        let e = expr_of("(try e) + 1");
        match &e.kind {
            ExprKind::Binary {
                op: BinaryOp::Add,
                lhs,
                rhs,
            } => {
                match &lhs.kind {
                    ExprKind::Propagate(inner) => assert_var(inner, "e"),
                    other => panic!("expected Propagate, got {other:?}"),
                }
                assert_int(rhs, 1);
            }
            other => panic!("expected Add, got {other:?}"),
        }

        // `try a + b` = Propagate(Add(a, b)) — try takes a full expression
        let e = expr_of("try a + b");
        match &e.kind {
            ExprKind::Propagate(inner) => match &inner.kind {
                ExprKind::Binary {
                    op: BinaryOp::Add,
                    lhs,
                    rhs,
                } => {
                    assert_var(lhs, "a");
                    assert_var(rhs, "b");
                }
                other => panic!("expected Add, got {other:?}"),
            },
            other => panic!("expected Propagate, got {other:?}"),
        }
    }

    #[test]
    fn expr_try_prefix() {
        let e = expr_of("try e");
        match &e.kind {
            ExprKind::Propagate(inner) => assert_var(inner, "e"),
            other => panic!("expected Propagate, got {other:?}"),
        }
        // Nested try
        let e = expr_of("try try e");
        match &e.kind {
            ExprKind::Propagate(inner) => match &inner.kind {
                ExprKind::Propagate(inner2) => assert_var(inner2, "e"),
                other => panic!("expected inner Propagate, got {other:?}"),
            },
            other => panic!("expected Propagate, got {other:?}"),
        }
    }

    #[test]
    fn expr_ternary() {
        let e = expr_of("true ? 1 : 0");
        match &e.kind {
            ExprKind::Ternary {
                cond,
                then_branch,
                else_branch,
            } => {
                assert!(matches!(cond.kind, ExprKind::Bool(true)));
                assert!(matches!(then_branch.kind, ExprKind::Int(1)));
                assert!(matches!(else_branch.kind, ExprKind::Int(0)));
            }
            other => panic!("expected Ternary, got {other:?}"),
        }
        // Right-associative: a ? b : c ? d : e
        let e = expr_of("true ? 1 : false ? 2 : 3");
        match &e.kind {
            ExprKind::Ternary { else_branch, .. } => match &else_branch.kind {
                ExprKind::Ternary { .. } => {}
                other => panic!("expected nested Ternary else, got {other:?}"),
            },
            other => panic!("expected Ternary, got {other:?}"),
        }
        // Grouping with ||
        let e = expr_of("false || true ? 1 : 0");
        match &e.kind {
            ExprKind::Ternary { cond, .. } => match &cond.kind {
                ExprKind::Binary {
                    op: BinaryOp::Or, ..
                } => {}
                other => panic!("expected Or cond, got {other:?}"),
            },
            other => panic!("expected Ternary, got {other:?}"),
        }
        // Parenthesized then-arm still ternary (not call-after-propagate)
        let e = expr_of("true ? (1 + 2) : 0");
        match &e.kind {
            ExprKind::Ternary { then_branch, .. } => match &then_branch.kind {
                ExprKind::Binary {
                    op: BinaryOp::Add, ..
                } => {}
                other => panic!("expected Add then, got {other:?}"),
            },
            other => panic!("expected Ternary, got {other:?}"),
        }
    }

    #[test]
    fn expr_pipes() {
        // `x |> f |?> g` mixed left-assoc:
        // Pipe(OptPipe, Pipe(Pipe, x, f), g)
        let e = expr_of("x |> f |?> g");
        match &e.kind {
            ExprKind::Pipe {
                op: PipeOp::OptPipe,
                subject,
                stage: g,
            } => {
                assert_var(g, "g");
                match &subject.kind {
                    ExprKind::Pipe {
                        op: PipeOp::Pipe,
                        subject: x,
                        stage: f,
                    } => {
                        assert_var(x, "x");
                        assert_var(f, "f");
                    }
                    other => panic!("expected inner Pipe, got {other:?}"),
                }
            }
            other => panic!("expected OptPipe, got {other:?}"),
        }

        // `x |> Some` passes (CtorName stage)
        let e = expr_of("x |> Some");
        match &e.kind {
            ExprKind::Pipe {
                op: PipeOp::Pipe,
                stage,
                ..
            } => match &stage.kind {
                ExprKind::CtorName(n) => assert_eq!(n, "Some"),
                other => panic!("expected CtorName Some, got {other:?}"),
            },
            other => panic!("expected Pipe, got {other:?}"),
        }

        // `x |> a.b.c` passes (Field chain)
        let e = expr_of("x |> a.b.c");
        match &e.kind {
            ExprKind::Pipe {
                op: PipeOp::Pipe,
                stage,
                ..
            } => match &stage.kind {
                ExprKind::Field { base, name } => {
                    assert_eq!(name.name, "c");
                    match &base.kind {
                        ExprKind::Field {
                            base: a,
                            name: b_name,
                        } => {
                            assert_eq!(b_name.name, "b");
                            assert_var(a, "a");
                        }
                        other => panic!("expected Field(a.b), got {other:?}"),
                    }
                }
                other => panic!("expected Field chain, got {other:?}"),
            },
            other => panic!("expected Pipe, got {other:?}"),
        }

        // `x |> 5` → E0015
        let diags = expr_err("x |> 5");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0015)
            .expect("expected E0015");
        assert!(
            d.message.contains("call")
                || d.message.contains("function name")
                || d.message.contains("pipeline"),
            "E0015 should quote §4.4 stage sentence, got: {}",
            d.message
        );
    }

    #[test]
    fn expr_lambda_body_extends_to_pipe() {
        // `(x) => x + 1 |> f` — Pipe is INSIDE the lambda body.
        let e = expr_of("(x) => x + 1 |> f");
        match &e.kind {
            ExprKind::Lambda { params, body } => {
                assert_eq!(params.len(), 1);
                assert_eq!(params[0].name.name, "x");
                match &body.kind {
                    ExprKind::Pipe {
                        op: PipeOp::Pipe,
                        subject,
                        stage,
                    } => {
                        assert_var(stage, "f");
                        match &subject.kind {
                            ExprKind::Binary {
                                op: BinaryOp::Add,
                                lhs,
                                rhs,
                            } => {
                                assert_var(lhs, "x");
                                assert_int(rhs, 1);
                            }
                            other => panic!("expected Add in pipe subject, got {other:?}"),
                        }
                    }
                    other => panic!("expected Pipe inside lambda body, got {other:?}"),
                }
            }
            other => panic!("expected Lambda, got {other:?}"),
        }
    }

    #[test]
    fn expr_opt_field_coalesce_section_6_3() {
        // `emp?.manager?.name ?? "no manager"`
        let e = expr_of(r#"emp?.manager?.name ?? "no manager""#);
        match &e.kind {
            ExprKind::Binary {
                op: BinaryOp::Coalesce,
                lhs,
                rhs,
            } => {
                match &rhs.kind {
                    ExprKind::Str(s) => assert_eq!(s, "no manager"),
                    other => panic!("expected Str, got {other:?}"),
                }
                match &lhs.kind {
                    ExprKind::OptField { base, name } => {
                        assert_eq!(name.name, "name");
                        match &base.kind {
                            ExprKind::OptField {
                                base: emp,
                                name: mgr,
                            } => {
                                assert_eq!(mgr.name, "manager");
                                assert_var(emp, "emp");
                            }
                            other => panic!("expected OptField manager, got {other:?}"),
                        }
                    }
                    other => panic!("expected OptField name, got {other:?}"),
                }
            }
            other => panic!("expected Coalesce, got {other:?}"),
        }
    }

    #[test]
    fn expr_try_await_call() {
        // `try await f(x: 1)` = Propagate(Await(Call(f, [Labeled x: 1])))
        let e = expr_of("try await f(x: 1)");
        match &e.kind {
            ExprKind::Propagate(inner) => match &inner.kind {
                ExprKind::Await(call) => match &call.kind {
                    ExprKind::Call { callee, args } => {
                        assert_var(callee, "f");
                        assert_eq!(args.len(), 1);
                        match &args[0] {
                            Arg::Labeled { label, value } => {
                                assert_eq!(label.name, "x");
                                assert_int(value, 1);
                            }
                            other => panic!("expected Labeled, got {other:?}"),
                        }
                    }
                    other => panic!("expected Call, got {other:?}"),
                },
                other => panic!("expected Await, got {other:?}"),
            },
            other => panic!("expected Propagate, got {other:?}"),
        }
    }

    #[test]
    fn expr_call_arg_forms() {
        // `f(x: 1, y, ..u)` → [Labeled, Bare, Spread]
        let e = expr_of("f(x: 1, y, ..u)");
        match &e.kind {
            ExprKind::Call { callee, args } => {
                assert_var(callee, "f");
                assert_eq!(args.len(), 3);
                match &args[0] {
                    Arg::Labeled { label, value } => {
                        assert_eq!(label.name, "x");
                        assert_int(value, 1);
                    }
                    other => panic!("expected Labeled, got {other:?}"),
                }
                match &args[1] {
                    Arg::Bare(v) => assert_var(v, "y"),
                    other => panic!("expected Bare, got {other:?}"),
                }
                match &args[2] {
                    Arg::Spread(v) => assert_var(v, "u"),
                    other => panic!("expected Spread, got {other:?}"),
                }
            }
            other => panic!("expected Call, got {other:?}"),
        }
    }

    #[test]
    fn expr_lambda_spellings() {
        // `() => 1`
        let e = expr_of("() => 1");
        match &e.kind {
            ExprKind::Lambda { params, body } => {
                assert!(params.is_empty());
                assert_int(body, 1);
            }
            other => panic!("expected Lambda, got {other:?}"),
        }

        // `(x) => x`
        let e = expr_of("(x) => x");
        match &e.kind {
            ExprKind::Lambda { params, body } => {
                assert_eq!(params.len(), 1);
                assert_eq!(params[0].name.name, "x");
                assert!(params[0].annotation.is_none());
                assert_var(body, "x");
            }
            other => panic!("expected Lambda, got {other:?}"),
        }

        // `(x, y) => x`
        let e = expr_of("(x, y) => x");
        match &e.kind {
            ExprKind::Lambda { params, body } => {
                assert_eq!(params.len(), 2);
                assert_eq!(params[0].name.name, "x");
                assert_eq!(params[1].name.name, "y");
                assert_var(body, "x");
            }
            other => panic!("expected Lambda, got {other:?}"),
        }

        // `(x: Int, y: String) => x`
        let e = expr_of("(x: Int, y: String) => x");
        match &e.kind {
            ExprKind::Lambda { params, body } => {
                assert_eq!(params.len(), 2);
                assert_eq!(params[0].name.name, "x");
                match &params[0].annotation {
                    Some(t) => match &t.kind {
                        TypeExprKind::Named { name, args } => {
                            assert_eq!(name.name, "Int");
                            assert!(args.is_empty());
                        }
                        other => panic!("expected Named Int, got {other:?}"),
                    },
                    None => panic!("expected annotation on x"),
                }
                assert_eq!(params[1].name.name, "y");
                match &params[1].annotation {
                    Some(t) => match &t.kind {
                        TypeExprKind::Named { name, args } => {
                            assert_eq!(name.name, "String");
                            assert!(args.is_empty());
                        }
                        other => panic!("expected Named String, got {other:?}"),
                    },
                    None => panic!("expected annotation on y"),
                }
                assert_var(body, "x");
            }
            other => panic!("expected Lambda, got {other:?}"),
        }
    }

    #[test]
    fn expr_record_literals() {
        // `{ x: 1 }`
        let e = expr_of("{ x: 1 }");
        match &e.kind {
            ExprKind::Record(items) => {
                assert_eq!(items.len(), 1);
                match &items[0] {
                    RecordItem::Field { name, value } => {
                        assert_eq!(name.name, "x");
                        assert_int(value, 1);
                    }
                    other => panic!("expected Field, got {other:?}"),
                }
            }
            other => panic!("expected Record, got {other:?}"),
        }

        // `{ ...p, x: 1 }`
        let e = expr_of("{ ...p, x: 1 }");
        match &e.kind {
            ExprKind::Record(items) => {
                assert_eq!(items.len(), 2);
                match &items[0] {
                    RecordItem::Spread(v) => assert_var(v, "p"),
                    other => panic!("expected Spread, got {other:?}"),
                }
                match &items[1] {
                    RecordItem::Field { name, value } => {
                        assert_eq!(name.name, "x");
                        assert_int(value, 1);
                    }
                    other => panic!("expected Field, got {other:?}"),
                }
            }
            other => panic!("expected Record, got {other:?}"),
        }

        // `{}` empty record
        let e = expr_of("{}");
        match &e.kind {
            ExprKind::Record(items) => assert!(items.is_empty()),
            other => panic!("expected empty Record, got {other:?}"),
        }
    }

    #[test]
    fn expr_e0027_wrong_spread_forms() {
        // `f(...u)` → E0027 hint `..u`
        let diags = expr_err("f(...u)");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0027)
            .expect("expected E0027 for f(...u)");
        let blob = format!("{} {}", d.message, d.hint.as_deref().unwrap_or(""));
        assert!(
            blob.contains("..u") || blob.contains("`..`"),
            "hint should mention ..u, got: {blob}"
        );

        // `{ ..p, x: 1 }` → E0027 hint `...p`
        let diags = expr_err("{ ..p, x: 1 }");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0027)
            .expect("expected E0027 for {{ ..p }}");
        let blob = format!("{} {}", d.message, d.hint.as_deref().unwrap_or(""));
        assert!(
            blob.contains("...p") || blob.contains("`...`"),
            "hint should mention ...p, got: {blob}"
        );

        // `[...xs]` → E0027 lists have no spread
        let diags = expr_err("[...xs]");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0027)
            .expect("expected E0027 for [...xs]");
        assert!(
            d.message.to_lowercase().contains("list")
                || d.message.to_lowercase().contains("spread"),
            "message should say lists have no spread, got: {}",
            d.message
        );
    }

    #[test]
    fn expr_keyword_and_misc_negatives() {
        // bare `return` → E0025
        let diags = expr_err("return");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0025)
            .expect("expected E0025 for bare return");
        let hint = d.hint.as_deref().unwrap_or("");
        assert!(
            d.message.contains("operand") || hint.contains("return") || hint.contains("operand"),
            "bare return should mention operand, got msg={} hint={hint:?}",
            d.message
        );

        // `panic()` / `panic(a, b)` / `panic "m"`
        assert!(
            expr_err("panic()").iter().any(|d| d.code == Code::E0025),
            "panic() → E0025"
        );
        assert!(
            expr_err("panic(a, b)")
                .iter()
                .any(|d| d.code == Code::E0025),
            "panic(a, b) → E0025"
        );
        assert!(
            expr_err(r#"panic "m""#)
                .iter()
                .any(|d| d.code == Code::E0025),
            r#"panic "m" → E0025"#
        );

        // `x => x + 1` → E0020 with parens hint
        let diags = expr_err("x => x + 1");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0020)
            .expect("expected E0020");
        let hint = d.hint.as_deref().unwrap_or("");
        assert!(
            hint.contains("(x) =>") || hint.contains("parentheses"),
            "E0020 hint should mention parentheses, got: {hint:?}"
        );

        // bare `()` → E0011 empty parentheses
        let diags = expr_err("()");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0011)
            .expect("expected E0011 for ()");
        assert!(
            d.message.contains("empty parentheses"),
            "message should say empty parentheses, got: {}",
            d.message
        );

        // `async` in expr position → E0011
        let diags = expr_err("async");
        assert!(
            diags.iter().any(|d| d.code == Code::E0011),
            "async in expr → E0011, got {diags:?}"
        );

        // `shapes.Circle` → E0026 with import hint
        let diags = expr_err("shapes.Circle");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0026)
            .expect("expected E0026 for shapes.Circle");
        let hint = d.hint.as_deref().unwrap_or("");
        assert!(
            hint.contains("import") && hint.contains("Circle"),
            "hint should be import form mentioning Circle, got: {hint:?}"
        );

        // `x?.Circle` → E0026
        let diags = expr_err("x?.Circle");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0026)
            .expect("expected E0026 for x?.Circle");
        let hint = d.hint.as_deref().unwrap_or("");
        assert!(
            hint.contains("import") && hint.contains("Circle"),
            "hint should be import form mentioning Circle, got: {hint:?}"
        );
    }

    #[test]
    fn expr_nesting_depth_e0024() {
        // Paren groups carry heavier frames than ctor patterns (with_mode +
        // R-M2-8 scan + Pratt loop); use a larger stack than the pattern test.
        let handle = std::thread::Builder::new()
            .name("expr-depth".into())
            .stack_size(32 * 1024 * 1024)
            .spawn(|| {
                let src = format!("{}1{}", "(".repeat(600), ")".repeat(600));
                let diags = parse_expr(&src).expect_err("deep nesting must fail");
                assert!(
                    diags.iter().any(|d| d.code == Code::E0024),
                    "expected E0024 nesting too deep, got {diags:?}"
                );
            })
            .expect("spawn expr-depth thread");
        handle.join().expect("expr-depth thread panicked");
    }

    // ─────────────────────────── T5: blocks / if / match / templates ───────

    #[test]
    fn t5_record_vs_block_vs_empty_record() {
        // `{ x: 1 }` record
        let e = expr_of("{ x: 1 }");
        match &e.kind {
            ExprKind::Record(items) => {
                assert_eq!(items.len(), 1);
                match &items[0] {
                    RecordItem::Field { name, value } => {
                        assert_eq!(name.name, "x");
                        assert_int(value, 1);
                    }
                    other => panic!("expected Field, got {other:?}"),
                }
            }
            other => panic!("expected Record, got {other:?}"),
        }

        // `{ x }` block-of-Var
        let e = expr_of("{ x }");
        match &e.kind {
            ExprKind::Block(b) => {
                assert_eq!(b.items.len(), 1);
                match &b.items[0] {
                    BlockItem::Expr(inner) => assert_var(inner, "x"),
                    other => panic!("expected Expr item, got {other:?}"),
                }
            }
            other => panic!("expected Block, got {other:?}"),
        }

        // `{}` empty record
        let e = expr_of("{}");
        match &e.kind {
            ExprKind::Record(items) => assert!(items.is_empty()),
            other => panic!("expected empty Record, got {other:?}"),
        }
    }

    #[test]
    fn t5_if_empty_then_is_e0017_with_nil_hint() {
        // `if (c) {}` → E0017 on the THEN branch.
        let diags = expr_err("if (c) {}");
        assert_eq!(diags.len(), 1, "first error only, got {diags:?}");
        let d = &diags[0];
        assert_eq!(d.code, Code::E0017);
        assert!(
            d.message.contains("if") || d.message.contains("branch"),
            "message should name if/else branch, got: {}",
            d.message
        );
        let hint = d.hint.as_deref().unwrap_or("");
        assert!(
            hint.contains("value") || hint.contains("block") || !hint.is_empty(),
            "hint should spell `{{ 0 }}`, got: {hint:?}"
        );
    }

    #[test]
    fn t5_if_empty_else_is_e0017() {
        // Valid then-block so the else-`{}` is reached.
        let diags = expr_err("if (c) { 0 } else {}");
        assert_eq!(diags.len(), 1, "first error only, got {diags:?}");
        assert_eq!(diags[0].code, Code::E0017);
        let hint = diags[0].hint.as_deref().unwrap_or("");
        assert!(
            hint.contains("value") || hint.contains("block") || !hint.is_empty(),
            "branch hint on else, got: {hint:?}"
        );
    }

    #[test]
    fn t5_if_record_then_branch_e0017_first_only() {
        // THEN is record-classified; first error only — ELSE not diagnosed.
        let diags = expr_err("if (c) { x: 1 } else { y: 2 }");
        assert_eq!(
            diags.len(),
            1,
            "first-error-per-construct: one diagnostic, got {diags:?}"
        );
        assert_eq!(diags[0].code, Code::E0017);
        assert!(
            diags[0].message.contains("branch") || diags[0].message.contains("record"),
            "got: {}",
            diags[0].message
        );
    }

    #[test]
    fn t5_if_record_else_branch_e0017() {
        // Valid then so ELSE record is reached.
        let diags = expr_err("if (c) { 0 } else { y: 2 }");
        assert_eq!(diags.len(), 1, "got {diags:?}");
        assert_eq!(diags[0].code, Code::E0017);
    }

    #[test]
    fn t5_if_unparen_cond_e0011_with_hint() {
        let diags = expr_err("if c > 0 { c }");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0011)
            .expect("expected E0011");
        assert!(
            d.message.to_lowercase().contains("parenthes"),
            "message should require parens, got: {}",
            d.message
        );
        let hint = d.hint.as_deref().unwrap_or("");
        assert!(
            hint.contains("if (cond)") || hint.contains("if ("),
            "hint should show if (cond) form, got: {hint:?}"
        );
    }

    #[test]
    fn t5_if_else_if_chain_shape() {
        let e = expr_of("if (a) { 1 } else if (b) { 2 } else { 3 }");
        match &e.kind {
            ExprKind::If(if0) => {
                assert_var(&if0.cond, "a");
                assert_eq!(if0.then.items.len(), 1);
                match &if0.then.items[0] {
                    BlockItem::Expr(x) => assert_int(x, 1),
                    other => panic!("expected Expr 1, got {other:?}"),
                }
                match &if0.else_ {
                    Some(ElseBranch::If(if1)) => {
                        assert_var(&if1.cond, "b");
                        match &if1.then.items[0] {
                            BlockItem::Expr(x) => assert_int(x, 2),
                            other => panic!("expected Expr 2, got {other:?}"),
                        }
                        match &if1.else_ {
                            Some(ElseBranch::Block(b)) => match &b.items[0] {
                                BlockItem::Expr(x) => assert_int(x, 3),
                                other => panic!("expected Expr 3, got {other:?}"),
                            },
                            other => panic!("expected final ElseBranch::Block, got {other:?}"),
                        }
                    }
                    other => panic!("expected ElseBranch::If, got {other:?}"),
                }
            }
            other => panic!("expected If, got {other:?}"),
        }
    }

    #[test]
    fn t5_else_value_is_e0011() {
        let diags = expr_err("if (c) { 1 } else 5");
        assert!(
            diags.iter().any(|d| d.code == Code::E0011),
            "expected E0011 for else 5, got {diags:?}"
        );
    }

    #[test]
    fn t5_block_ends_in_let_is_e0018() {
        // E0018 is report-and-continue: the block still returns Ok.
        let (e, diags) = parse_expr_with_diags("{ let x = 1 }");
        let e = e.expect("block should still return Ok despite E0018");
        assert!(
            diags.iter().any(|d| d.code == Code::E0018),
            "expected E0018, got {diags:?}"
        );
        let d = diags.iter().find(|d| d.code == Code::E0018).unwrap();
        let hint = d.hint.as_deref().unwrap_or("");
        assert!(
            d.message.contains("expression") || !hint.is_empty(),
            "E0018 should guide ending with a value, got msg={} hint={hint:?}",
            d.message
        );
        match &e.kind {
            ExprKind::Block(b) => {
                assert_eq!(b.items.len(), 1);
                assert!(matches!(b.items[0], BlockItem::Let(_)));
            }
            other => panic!("expected Block, got {other:?}"),
        }
    }

    #[test]
    fn t5_block_two_items_let_then_group() {
        // §2.4: `let x = f` NEWLINE `(y)` = TWO items (BlockLet + Expr group).
        let e = expr_of("{\nlet x = f\n(y)\n}");
        match &e.kind {
            ExprKind::Block(b) => {
                assert_eq!(
                    b.items.len(),
                    2,
                    "expected two block items, got {:?}",
                    b.items
                );
                match &b.items[0] {
                    BlockItem::Let(bl) => match &bl.lhs {
                        LetLhs::Name(n) => assert_eq!(n.name, "x"),
                        other => panic!("expected Name lhs, got {other:?}"),
                    },
                    other => panic!("expected Let, got {other:?}"),
                }
                match &b.items[1] {
                    BlockItem::Expr(inner) => assert_var(inner, "y"),
                    other => panic!("expected Expr group (y), got {other:?}"),
                }
            }
            other => panic!("expected Block, got {other:?}"),
        }
    }

    #[test]
    fn t5_block_items_require_newline() {
        // PLAN.md item 11: block items are newline-separated.
        // `{ a b }` is a block (is_record_open is false); `a` is kept, `b` is not.
        let (e, diags) = parse_expr_with_diags("{ a b }");
        let e = e.expect("block should still return Ok with the first item");
        let e0011: Vec<_> = diags.iter().filter(|d| d.code == Code::E0011).collect();
        assert_eq!(e0011.len(), 1, "expected exactly one E0011, got {diags:?}");
        assert!(
            e0011[0].message.contains("newline between block items"),
            "message should require newline between block items, got: {}",
            e0011[0].message
        );
        match &e.kind {
            ExprKind::Block(b) => {
                assert_eq!(
                    b.items.len(),
                    1,
                    "first item `a` must be kept, got {:?}",
                    b.items
                );
                match &b.items[0] {
                    BlockItem::Expr(inner) => assert_var(inner, "a"),
                    other => panic!("expected Expr(a), got {other:?}"),
                }
            }
            other => panic!("expected Block, got {other:?}"),
        }
    }

    #[test]
    fn t5_match_zero_arms_e0011() {
        let diags = expr_err("match x { }");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0011)
            .expect("expected E0011");
        assert!(
            d.message.to_lowercase().contains("arm"),
            "message should say at least one arm, got: {}",
            d.message
        );
    }

    #[test]
    fn t5_match_two_arms_and_trailing_comma() {
        let e = expr_of("match x { Some(v) => v, None => 0 }");
        match &e.kind {
            ExprKind::Match {
                scrutinee, arms, ..
            } => {
                assert_var(scrutinee, "x");
                assert_eq!(arms.len(), 2);
                assert!(arms[0].guard.is_none());
                assert_var(&arms[0].body, "v");
                assert_int(&arms[1].body, 0);
                match &arms[0].pattern.kind {
                    PatternKind::Ctor(c) => assert_eq!(c.ctor.name, "Some"),
                    other => panic!("expected Ctor Some, got {other:?}"),
                }
                match &arms[1].pattern.kind {
                    PatternKind::Ctor(c) => assert_eq!(c.ctor.name, "None"),
                    other => panic!("expected Ctor None, got {other:?}"),
                }
            }
            other => panic!("expected Match, got {other:?}"),
        }

        // Trailing comma variant
        let e = expr_of("match x { Some(v) => v, None => 0, }");
        match &e.kind {
            ExprKind::Match { arms, .. } => assert_eq!(arms.len(), 2),
            other => panic!("expected Match, got {other:?}"),
        }
    }

    #[test]
    fn t5_match_bar_form_r_match_bars() {
        use crate::ast::MatchStyle;

        let e = expr_of("match o | Some(r) => Ok(r) | None => Err(MatchFail)");
        match &e.kind {
            ExprKind::Match {
                scrutinee,
                arms,
                style,
            } => {
                assert_eq!(*style, MatchStyle::Bars);
                assert_var(scrutinee, "o");
                assert_eq!(arms.len(), 2);
                match &arms[0].pattern.kind {
                    PatternKind::Ctor(c) => assert_eq!(c.ctor.name, "Some"),
                    other => panic!("expected Ctor Some, got {other:?}"),
                }
                match &arms[1].pattern.kind {
                    PatternKind::Ctor(c) => assert_eq!(c.ctor.name, "None"),
                    other => panic!("expected Ctor None, got {other:?}"),
                }
            }
            other => panic!("expected Match, got {other:?}"),
        }

        // Or-pattern inside a bar arm: `|` before `=>` is pattern, not arm sep.
        let e = expr_of("match o | Some(r) | None => 0 | _ => 1");
        match &e.kind {
            ExprKind::Match { arms, style, .. } => {
                assert_eq!(*style, MatchStyle::Bars);
                assert_eq!(arms.len(), 2);
                match &arms[0].pattern.kind {
                    PatternKind::Or(alts) => assert_eq!(alts.len(), 2),
                    other => panic!("expected Or pattern, got {other:?}"),
                }
            }
            other => panic!("expected Match, got {other:?}"),
        }

        // Multi-line bar arms (Skip newlines between `|`).
        let e = expr_of("match o\n| Some(r) => r\n| None => 0");
        match &e.kind {
            ExprKind::Match { arms, style, .. } => {
                assert_eq!(*style, MatchStyle::Bars);
                assert_eq!(arms.len(), 2);
            }
            other => panic!("expected Match, got {other:?}"),
        }
    }

    #[test]
    fn t5_match_guards_r_m2_29() {
        // Spec :561 shape — unparenthesized comparison guard.
        let e = expr_of("match p { Pro(seats) if seats > 10 => big(), _ => small() }");
        match &e.kind {
            ExprKind::Match { arms, .. } => {
                assert_eq!(arms.len(), 2);
                let g = arms[0]
                    .guard
                    .as_ref()
                    .expect("first arm must be guarded, not a lambda");
                match &g.kind {
                    ExprKind::Binary {
                        op: BinaryOp::Gt,
                        lhs,
                        rhs,
                    } => {
                        assert_var(lhs, "seats");
                        assert_int(rhs, 10);
                    }
                    other => panic!("expected seats > 10, got {other:?}"),
                }
                match &arms[0].body.kind {
                    ExprKind::Call { callee, .. } => assert_var(callee, "big"),
                    other => panic!("expected big(), got {other:?}"),
                }
                assert!(arms[1].guard.is_none());
            }
            other => panic!("expected Match, got {other:?}"),
        }

        // Parenthesized guard — scan would see `=>` after `)`.
        let e = expr_of("match p { Pro(n) if (n > 10) => big(), _ => small() }");
        match &e.kind {
            ExprKind::Match { arms, .. } => {
                let g = arms[0].guard.as_ref().expect("guarded arm");
                match &g.kind {
                    ExprKind::Binary {
                        op: BinaryOp::Gt, ..
                    } => {}
                    other => panic!("expected (n > 10) as Gt, got {other:?}"),
                }
                match &arms[0].body.kind {
                    ExprKind::Call { callee, .. } => assert_var(callee, "big"),
                    other => panic!("expected big(), got {other:?}"),
                }
            }
            other => panic!("expected Match, got {other:?}"),
        }

        // Operator recursion — kills a first-token-only in_guard.
        let e = expr_of("match p { Pro(n) if isBig(n) && (n > 10) => big(), _ => small() }");
        match &e.kind {
            ExprKind::Match { arms, .. } => {
                let g = arms[0].guard.as_ref().expect("guarded arm");
                match &g.kind {
                    ExprKind::Binary {
                        op: BinaryOp::And,
                        lhs,
                        rhs,
                    } => {
                        match &lhs.kind {
                            ExprKind::Call { callee, .. } => assert_var(callee, "isBig"),
                            other => panic!("expected isBig(n), got {other:?}"),
                        }
                        match &rhs.kind {
                            ExprKind::Binary {
                                op: BinaryOp::Gt, ..
                            } => {}
                            other => panic!("expected (n > 10), got {other:?}"),
                        }
                    }
                    other => panic!("expected And guard, got {other:?}"),
                }
            }
            other => panic!("expected Match, got {other:?}"),
        }

        // Lambda INSIDE a guard delimiter — in_guard cleared in call parens.
        let e = expr_of("match p { Pro(n) if check(f: (x) => x) => 1, _ => 2 }");
        match &e.kind {
            ExprKind::Match { arms, .. } => {
                let g = arms[0].guard.as_ref().expect("guarded arm");
                match &g.kind {
                    ExprKind::Call { callee, args } => {
                        assert_var(callee, "check");
                        assert_eq!(args.len(), 1);
                        match &args[0] {
                            Arg::Labeled { label, value } => {
                                assert_eq!(label.name, "f");
                                match &value.kind {
                                    ExprKind::Lambda { params, body } => {
                                        assert_eq!(params.len(), 1);
                                        assert_eq!(params[0].name.name, "x");
                                        assert_var(body, "x");
                                    }
                                    other => panic!("expected lambda arg, got {other:?}"),
                                }
                            }
                            other => panic!("expected labeled f:, got {other:?}"),
                        }
                    }
                    other => panic!("expected check(...), got {other:?}"),
                }
                assert_int(&arms[0].body, 1);
            }
            other => panic!("expected Match, got {other:?}"),
        }
    }

    #[test]
    fn t5_match_scrutinee_record_r_m2_27() {
        let e = expr_of("match { a: 1 } { r => r }");
        match &e.kind {
            ExprKind::Match {
                scrutinee, arms, ..
            } => {
                match &scrutinee.kind {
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
                    other => panic!("expected Record scrutinee, got {other:?}"),
                }
                assert_eq!(arms.len(), 1);
                assert_var(&arms[0].body, "r");
            }
            other => panic!("expected Match, got {other:?}"),
        }
    }

    #[test]
    fn t5_templates_holes_and_complete() {
        // Plain complete template.
        let e = expr_of("`hello`");
        match &e.kind {
            ExprKind::Template(t) => {
                assert!(t.tag.is_none());
                assert_eq!(t.head.value, "hello");
                assert!(t.rest.is_empty());
            }
            other => panic!("expected Template, got {other:?}"),
        }

        // Multi-hole assembly: rest.len() == holes.
        let e = expr_of("`a${x}b${y}c`");
        match &e.kind {
            ExprKind::Template(t) => {
                assert_eq!(t.head.value, "a");
                assert_eq!(t.rest.len(), 2);
                assert_var(&t.rest[0].0, "x");
                assert_eq!(t.rest[0].1.value, "b");
                assert_var(&t.rest[1].0, "y");
                assert_eq!(t.rest[1].1.value, "c");
            }
            other => panic!("expected Template, got {other:?}"),
        }

        // `inspect(user)` in a hole.
        let e = expr_of("`${inspect(user)}`");
        match &e.kind {
            ExprKind::Template(t) => {
                assert_eq!(t.rest.len(), 1);
                match &t.rest[0].0.kind {
                    ExprKind::Inspect(inner) => assert_var(inner, "user"),
                    other => panic!("expected Inspect in hole, got {other:?}"),
                }
            }
            other => panic!("expected Template, got {other:?}"),
        }

        // Hole containing a block — Newlines kept inside the nested block.
        let e = expr_of("`${{ let a = 1\na }}`");
        match &e.kind {
            ExprKind::Template(t) => {
                assert_eq!(t.rest.len(), 1);
                match &t.rest[0].0.kind {
                    ExprKind::Block(b) => {
                        assert_eq!(b.items.len(), 2);
                        assert!(matches!(b.items[0], BlockItem::Let(_)));
                        match &b.items[1] {
                            BlockItem::Expr(inner) => assert_var(inner, "a"),
                            other => panic!("expected Expr a, got {other:?}"),
                        }
                    }
                    other => panic!("expected Block in hole, got {other:?}"),
                }
            }
            other => panic!("expected Template, got {other:?}"),
        }
    }

    #[test]
    fn t5_tagged_templates() {
        // Bare adjacent.
        let e = expr_of("sql`select`");
        match &e.kind {
            ExprKind::Template(t) => match &t.tag {
                Some(TemplateTag::Bare(n)) => {
                    assert_eq!(n.name, "sql");
                    assert_eq!(t.head.value, "select");
                }
                other => panic!("expected Bare(sql), got {other:?}"),
            },
            other => panic!("expected Template, got {other:?}"),
        }

        // Qualified adjacent.
        let e = expr_of("db.query`x`");
        match &e.kind {
            ExprKind::Template(t) => match &t.tag {
                Some(TemplateTag::Qualified { module, name }) => {
                    assert_eq!(module.name, "db");
                    assert_eq!(name.name, "query");
                    assert_eq!(t.head.value, "x");
                }
                other => panic!("expected Qualified, got {other:?}"),
            },
            other => panic!("expected Template, got {other:?}"),
        }

        // Space → E0021 adjacency.
        let diags = expr_err("sql `select`");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0021)
            .expect("expected E0021 adjacency");
        let blob = format!("{} {}", d.message, d.hint.as_deref().unwrap_or(""));
        assert!(
            blob.to_lowercase().contains("adjacent")
                || blob.contains("touch")
                || blob.contains("backtick"),
            "adjacency hint expected, got: {blob}"
        );

        // Deeper path → E0021 depth.
        let diags = expr_err("a.b.c`x`");
        let d = diags
            .iter()
            .find(|d| d.code == Code::E0021)
            .expect("expected E0021 depth");
        assert!(
            d.message.contains("module.function")
                || d.message.to_lowercase().contains("at most")
                || d.message.to_lowercase().contains("tag"),
            "depth message expected, got: {}",
            d.message
        );
    }

    #[test]
    fn t5_multiline_record_literal_and_pattern_in_block() {
        // Multi-line record literal in a block let (Skip mode inside record).
        let e = expr_of("{\nlet r = {\n  a: 1,\n  b: 2,\n}\nr\n}");
        match &e.kind {
            ExprKind::Block(b) => {
                assert_eq!(b.items.len(), 2);
                match &b.items[0] {
                    BlockItem::Let(bl) => match &bl.value.kind {
                        ExprKind::Record(items) => assert_eq!(items.len(), 2),
                        other => panic!("expected Record value, got {other:?}"),
                    },
                    other => panic!("expected Let, got {other:?}"),
                }
            }
            other => panic!("expected Block, got {other:?}"),
        }

        // Multi-line record pattern in a block let.
        let e = expr_of("{\nlet {\n  a,\n  b,\n} = r\na\n}");
        match &e.kind {
            ExprKind::Block(b) => {
                assert_eq!(b.items.len(), 2);
                match &b.items[0] {
                    BlockItem::Let(bl) => match &bl.lhs {
                        LetLhs::Record(rec) => {
                            assert_eq!(rec.fields.len(), 2);
                        }
                        other => panic!("expected Record lhs, got {other:?}"),
                    },
                    other => panic!("expected Let, got {other:?}"),
                }
            }
            other => panic!("expected Block, got {other:?}"),
        }
    }

    #[test]
    fn t5_try_wraps_pipe_chain() {
        // R-TRY: `try x |> f |> g` = Propagate(Pipe(Pipe(x,f),g))
        let e = expr_of("try x |> f |> g");
        match &e.kind {
            ExprKind::Propagate(inner) => match &inner.kind {
                ExprKind::Pipe { .. } => {}
                other => panic!("expected Pipe under try, got {other:?}"),
            },
            other => panic!("expected Propagate, got {other:?}"),
        }
    }

    #[test]
    fn t5_required_block_body_wording() {
        // R-M2-9 Body position: record-classified `{}` → E0017.
        // (T6 wires function/test bodies here; unit-tested now so BlockPos::Body
        // is live and the wording is pinned.)
        let file = SourceFile::new(SourceFileInput {
            id: FileId(0),
            name: "test.ono".into(),
            text: "{}".into(),
        })
        .expect("small test source");
        let lexed = lex(&file);
        assert!(lexed.diagnostics().is_empty());
        let mut p = Parser::new(&file, lexed);
        let err = p.required_block(BlockPos::Body);
        assert!(err.is_err());
        assert_eq!(p.diags.len(), 1);
        assert_eq!(p.diags[0].code, Code::E0017);
        assert!(
            p.diags[0].message.contains("body"),
            "Body wording should say body, got: {}",
            p.diags[0].message
        );
        assert!(
            p.diags[0].hint.is_none(),
            "Body position empty-block hint should not invent unit filler, got {:?}",
            p.diags[0].hint
        );
    }

    #[test]
    fn lambda_body_root_does_not_alias_under_prefix() {
        // R-M3-9: only a lambda body's immediate parenthesized record may alias
        // depth. With 496 nested lists, a direct clarity form stays clean while
        // `!` / `-` / `await` around `({ … })` each take an extra group frame
        // and hit E0024.
        let handle = std::thread::Builder::new()
            .name("lambda-prefix-depth".into())
            .stack_size(64 * 1024 * 1024)
            .spawn(|| {
                fn parse_diags(src: &str) -> Vec<crate::diag::Diagnostic> {
                    let file = SourceFile::new(SourceFileInput {
                        id: FileId(0),
                        name: "d.ono".into(),
                        text: src.into(),
                    })
                    .unwrap();
                    let lexed = lex(&file);
                    assert!(lexed.diagnostics().is_empty(), "lex dirty");
                    crate::parser::parse(&file, lexed)
                        .expect("origin-matched parse")
                        .diagnostics()
                        .to_vec()
                }
                let nest = |n: usize, inner: &str| {
                    format!("let x = {}{}{}\n", "[".repeat(n), inner, "]".repeat(n))
                };
                let direct = "(y) => ({ value: y })";
                let not_form = "(y) => !({ value: y })";
                let neg_form = "(y) => -({ value: y })";
                let await_form = "(y) => await ({ value: y })";

                let d_direct = parse_diags(&nest(496, direct));
                assert!(
                    !d_direct.iter().any(|d| d.code == Code::E0024),
                    "496 direct clarity form must stay clean, got {d_direct:?}"
                );
                for (label, form) in [("!", not_form), ("-", neg_form), ("await", await_form)] {
                    let diags = parse_diags(&nest(496, form));
                    assert!(
                        diags.iter().any(|d| d.code == Code::E0024),
                        "496 nested lists around {label}({{…}}) must hit E0024, got {diags:?}"
                    );
                }
            })
            .expect("spawn");
        handle.join().expect("lambda-prefix-depth panicked");
    }

    #[test]
    fn lambda_body_root_does_not_alias_later_infix_rhs() {
        // R-M3-9: prefix clears the alias and must not restore it for a later
        // infix RHS. Exact 496-list form from the finding, plus representative
        // prefix/infix variants. Immediate clarity group still aliases once.
        let handle = std::thread::Builder::new()
            .name("lambda-infix-rhs-alias".into())
            .stack_size(64 * 1024 * 1024)
            .spawn(|| {
                fn parse_diags(src: &str) -> Vec<crate::diag::Diagnostic> {
                    let file = SourceFile::new(SourceFileInput {
                        id: FileId(0),
                        name: "d.ono".into(),
                        text: src.into(),
                    })
                    .unwrap();
                    let lexed = lex(&file);
                    assert!(lexed.diagnostics().is_empty(), "lex dirty");
                    crate::parser::parse(&file, lexed)
                        .expect("origin-matched parse")
                        .diagnostics()
                        .to_vec()
                }
                let nest = |n: usize, inner: &str| {
                    format!("let x = {}{}{}\n", "[".repeat(n), inner, "]".repeat(n))
                };

                // Exact finding form: alias must not leak into `+` RHS.
                let exact = format!(
                    "let x = {}(y) => !z + ({{}}){}\n",
                    "[".repeat(496),
                    "]".repeat(496)
                );
                let d_exact = parse_diags(&exact);
                assert!(
                    d_exact.iter().any(|d| d.code == Code::E0024),
                    "496 exact !z + ({{}}) form must emit E0024, got {d_exact:?}"
                );

                // Prefix variants of the same infix leak shape.
                for (label, form) in [
                    ("!", "(y) => !z + ({})"),
                    ("-", "(y) => -z + ({})"),
                    ("await", "(y) => await z + ({})"),
                ] {
                    let diags = parse_diags(&nest(496, form));
                    assert!(
                        diags.iter().any(|d| d.code == Code::E0024),
                        "496 {label}z + ({{}}) must emit E0024, got {diags:?}"
                    );
                }

                // Representative infix operators after a prefix operand.
                for (label, form) in [
                    ("+", "(y) => !z + ({})"),
                    ("*", "(y) => !z * ({})"),
                    ("??", "(y) => !z ?? ({})"),
                    ("-", "(y) => !z - ({})"),
                ] {
                    let diags = parse_diags(&nest(496, form));
                    assert!(
                        diags.iter().any(|d| d.code == Code::E0024),
                        "496 infix {label} RHS record must emit E0024, got {diags:?}"
                    );
                }

                // Control: immediate clarity group still receives its one alias.
                let direct = parse_diags(&nest(496, "(y) => ({ value: y })"));
                assert!(
                    !direct.iter().any(|d| d.code == Code::E0024),
                    "496 direct clarity form must stay clean, got {direct:?}"
                );
            })
            .expect("spawn");
        handle.join().expect("lambda-infix-rhs-alias panicked");
    }

    #[test]
    fn failed_lambda_body_does_not_leak_lambda_body_root() {
        // A failed lambda body must restore `lambda_body_root` so a following
        // declaration's depth diagnostics are unchanged (R-M3-9).
        // Recovery witness: malformed lambda then a deep ordinary grouped
        // record at the 498-list boundary must still fail E0024 (alias must
        // not leak and turn the group into a free depth unit).
        let handle = std::thread::Builder::new()
            .name("lambda-root-leak".into())
            .stack_size(64 * 1024 * 1024)
            .spawn(|| {
                let lists = "[".repeat(498);
                let close = "]".repeat(498);
                // Same nest shape as record_lambda_depth_alias_boundaries:
                // `let x = [[{498}({})]{498}]` fails E0024 without alias.
                let deep = format!("{lists}({{}}){close}");
                let src = format!("let f = (x) => \nlet x = {deep}\n");
                let file = SourceFile::new(SourceFileInput {
                    id: FileId(0),
                    name: "rec.ono".into(),
                    text: src,
                })
                .unwrap();
                let lexed = lex(&file);
                let diags = crate::parser::parse(&file, lexed)
                    .expect("origin-matched parse")
                    .diagnostics()
                    .to_vec();
                assert!(
                    diags.iter().any(|d| d.code == Code::E0011),
                    "failed lambda body must surface a diagnostic, got {diags:?}"
                );
                assert!(
                    diags.iter().any(|d| d.code == Code::E0024),
                    "498 ordinary grouped record after failed lambda must E0024 (no leaked alias), got {diags:?}"
                );

                // Control: same deep form alone also E0024.
                let alone = format!("let x = {deep}\n");
                let file2 = SourceFile::new(SourceFileInput {
                    id: FileId(0),
                    name: "alone.ono".into(),
                    text: alone,
                })
                .unwrap();
                let lex2 = lex(&file2);
                let diags2 = crate::parser::parse(&file2, lex2)
                    .expect("origin-matched parse")
                    .diagnostics()
                    .to_vec();
                assert!(
                    diags2.iter().any(|d| d.code == Code::E0024),
                    "control 498 ordinary grouped record must E0024, got {diags2:?}"
                );
            })
            .expect("spawn");
        handle.join().expect("lambda-root-leak panicked");
    }
}
