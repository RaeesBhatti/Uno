//! Read-only flat/physical layout measurement.

use super::super::super::{
    LINE_BUDGET, literal_kind_pred, literal_token_span_within, string_literal_spelling,
};
use super::super::Printer;
use super::{ParentCtx, paren_needed};
use crate::ast::{
    self, Arg, Block, BlockItem, Ctor, CtorKind, CtorPatternArg, ElseBranch, Expr, ExprKind,
    ListRest, MatchArm, Pattern, PatternKind, PatternLit, PipeOp, RecordFieldPattern,
    RecordItem, Template, TemplateTag, TypeExpr, TypeExprKind, UnaryOp,
};
use crate::diag::Span;
use crate::operator::{self};

/// Physical-segment scalar widths inside a span (R-M3-6).
/// Raw LF/CRLF terminate a segment and have no width.
fn physical_segment_widths(text: &str, span: Span) -> Vec<usize> {
    let start = (span.start as usize).min(text.len());
    let end = (span.end as usize).min(text.len());
    if start >= end || !text.is_char_boundary(start) || !text.is_char_boundary(end) {
        return vec![end.saturating_sub(start)];
    }
    let mut segs = Vec::new();
    let mut cur = 0usize;
    let mut chars = text[start..end].chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\n' {
            segs.push(cur);
            cur = 0;
        } else if c == '\r' {
            if chars.peek() == Some(&'\n') {
                chars.next();
            }
            segs.push(cur);
            cur = 0;
        } else {
            cur += 1;
        }
    }
    segs.push(cur);
    segs
}

/// Maximum physical-segment scalar width inside a span (R-M3-6).
pub(super) fn max_physical_segment_width(text: &str, span: Span) -> usize {
    physical_segment_widths(text, span)
        .into_iter()
        .max()
        .unwrap_or(0)
}

impl<'a> Printer<'a> {
    /// Width of a single constructor written inline after `=` (` Name(...)`
    /// including the leading space). Used to decide vertical leading-bar form.
    pub(super) fn measure_flat_single_ctor_inline(&self, c: &Ctor) -> usize {
        match &c.kind {
            CtorKind::Nullary => 3 + c.name.name.chars().count(), // ` | Name`
            CtorKind::Payload(t) => {
                // ` Name(type)`
                1 + c.name.name.chars().count() + 1 + self.measure_flat_type(t) + 1
            }
            CtorKind::Shape(fields) => {
                let mut w = 1 + c.name.name.chars().count() + 1; // ` Name(`
                if fields.is_empty() {
                    return w + 1; // `)`
                }
                for (i, f) in fields.iter().enumerate() {
                    if i > 0 {
                        w += 2;
                    }
                    w += f.name.name.chars().count() + 2 + self.measure_flat_type(&f.ty);
                }
                w + 1 // `)`
            }
        }
    }

    pub(super) fn measure_flat_type(&self, t: &TypeExpr) -> usize {
        match &t.kind {
            TypeExprKind::Void => 4,
            TypeExprKind::Named { name, args } => {
                let mut w = name.name.chars().count();
                if !args.is_empty() {
                    w += 1;
                    for (i, a) in args.iter().enumerate() {
                        if i > 0 {
                            w += 2;
                        }
                        w += self.measure_flat_type(a);
                    }
                    w += 1;
                }
                w
            }
            TypeExprKind::Record(fields) => {
                if fields.is_empty() {
                    return 2;
                }
                let mut w = 4; // `{ ` + ` }`
                for (i, f) in fields.iter().enumerate() {
                    if i > 0 {
                        w += 2;
                    }
                    w += f.name.name.chars().count() + 2 + self.measure_flat_type(&f.ty);
                }
                w
            }
            TypeExprKind::Function { params, ret } => {
                let mut w = 6; // `() => `
                for (i, p) in params.iter().enumerate() {
                    if i > 0 {
                        w += 2;
                    }
                    w += self.measure_flat_type(p);
                }
                w + self.measure_flat_type(ret)
            }
        }
    }

    // Scalar flat-width helpers remain for structural queries and the
    // measure_flat_expr tree. Live fitting walks advance_col_* so physical
    // carrier resets apply (R-M3-6); rustc therefore sees pure measure_* entry
    // points as unused when every call site prefers advance_col.
    #[allow(dead_code)]
    fn measure_args_flat(&self, args: &[Arg]) -> usize {
        let mut w = 0usize;
        for (i, a) in args.iter().enumerate() {
            if i > 0 {
                w += 2; // ", "
            }
            match a {
                Arg::Labeled { label, value } => {
                    // R-ARG-PUN: same-name bare var measures without `label: `.
                    let pun = matches!(
                        &value.kind,
                        crate::ast::ExprKind::Var(n) if n == &label.name
                    );
                    if !pun {
                        w += label.name.chars().count() + 2; // ": "
                    }
                    w += self.measure_flat_expr(value);
                }
                Arg::Bare(v) => w += self.measure_flat_expr(v),
                Arg::Spread(v) => w += 2 + self.measure_flat_expr(v),
            }
        }
        w
    }

    pub(super) fn measure_flat_pattern(&self, p: &Pattern) -> usize {
        match &p.kind {
            PatternKind::Wildcard => 1,
            PatternKind::Binding(n) => n.chars().count(),
            PatternKind::Literal(PatternLit::Bool(true)) => 4,
            PatternKind::Literal(PatternLit::Bool(false)) => 5,
            PatternKind::Literal(PatternLit::Void) => 4,
            PatternKind::Literal(PatternLit::Int(_)) | PatternKind::Literal(PatternLit::Str(_)) => {
                max_physical_segment_width(self.file.text(), p.span)
            }
            PatternKind::Ctor(c) => {
                let mut w = c.ctor.name.chars().count();
                if !c.args.is_empty() {
                    w += 1;
                    for (i, a) in c.args.iter().enumerate() {
                        if i > 0 {
                            w += 2;
                        }
                        match a {
                            CtorPatternArg::Named { name, pattern } => {
                                w += name.name.chars().count()
                                    + 2
                                    + self.measure_flat_pattern(pattern);
                            }
                            CtorPatternArg::Bare(pat) => w += self.measure_flat_pattern(pat),
                        }
                    }
                    w += 1;
                }
                w
            }
            PatternKind::Record(r) => {
                if r.fields.is_empty() {
                    return 2;
                }
                let mut w = 4;
                for (i, f) in r.fields.iter().enumerate() {
                    if i > 0 {
                        w += 2;
                    }
                    match f {
                        RecordFieldPattern::Pun(n) => w += n.name.chars().count(),
                        RecordFieldPattern::Named { name, pattern } => {
                            w += name.name.chars().count() + 2 + self.measure_flat_pattern(pattern);
                        }
                    }
                }
                w
            }
            PatternKind::List(l) => {
                let mut w = 2;
                for (i, e) in l.elements.iter().enumerate() {
                    if i > 0 {
                        w += 2;
                    }
                    w += self.measure_flat_pattern(e);
                }
                if let Some(rest) = &l.rest {
                    if !l.elements.is_empty() {
                        w += 2;
                    }
                    // `...` + binding name, or `..._` (exactly four) (R-M3-6/8).
                    w += match rest {
                        ListRest::Binding(n) => 3 + n.name.chars().count(),
                        ListRest::Wildcard(_) => 4,
                    };
                }
                w
            }
            PatternKind::As { inner, name } => {
                self.measure_flat_pattern(inner) + 4 + name.name.chars().count()
            }
            PatternKind::Or(alts) => {
                let mut w = 0usize;
                for (i, a) in alts.iter().enumerate() {
                    if i > 0 {
                        w += 3; // ` | `
                    }
                    w += self.measure_flat_pattern(a);
                }
                w
            }
        }
    }

    fn measure_flat_expr_in_ctx(&self, expr: &Expr, parent: ParentCtx) -> usize {
        let inner = self.measure_flat_expr(expr);
        if paren_needed(expr, parent) {
            inner + 2
        } else {
            inner
        }
    }

    fn advance_col_for_flat_expr_in_ctx(
        &self,
        col: &mut usize,
        expr: &Expr,
        parent: ParentCtx,
    ) -> bool {
        if paren_needed(expr, parent) {
            *col = col.saturating_add(1);
            if *col > LINE_BUDGET {
                return true;
            }
            if self.advance_col_for_flat_expr(col, expr) {
                return true;
            }
            *col = col.saturating_add(1);
            return *col > LINE_BUDGET;
        }
        self.advance_col_for_flat_expr(col, expr)
    }

    /// Structural flat width of a template without removable source groups.
    #[allow(dead_code)]
    fn measure_flat_template(&self, t: &Template) -> usize {
        let mut max_seg = 0usize;
        let mut col = 0usize;
        if let Some(tag) = &t.tag {
            match tag {
                TemplateTag::Bare(n) => col += n.name.chars().count(),
                TemplateTag::Qualified { module, name } => {
                    col += module.name.chars().count() + 1 + name.name.chars().count();
                }
            }
            max_seg = max_seg.max(col);
        }
        // Head and middle/tail are raw carriers; holes add measured width.
        self.accum_physical_span_width(&mut col, &mut max_seg, t.head.span);
        for (hole, text) in &t.rest {
            let hole_w = self.measure_flat_expr(hole);
            col = col.saturating_add(hole_w);
            max_seg = max_seg.max(col);
            // Synthesized `}` when not already in the following text span.
            let text_raw = self
                .file
                .text()
                .get(text.span.start as usize..text.span.end as usize)
                .unwrap_or("");
            if !text_raw.starts_with('}') {
                col = col.saturating_add(1);
                max_seg = max_seg.max(col);
            }
            self.accum_physical_span_width(&mut col, &mut max_seg, text.span);
        }
        max_seg
    }

    fn advance_col_for_flat_template(&self, col: &mut usize, t: &Template) -> bool {
        if let Some(tag) = &t.tag {
            let tw = match tag {
                TemplateTag::Bare(n) => n.name.chars().count(),
                TemplateTag::Qualified { module, name } => {
                    module.name.chars().count() + 1 + name.name.chars().count()
                }
            };
            *col = col.saturating_add(tw);
            if *col > LINE_BUDGET {
                return true;
            }
        }
        if self.advance_col_for_physical_span(col, t.head.span) {
            return true;
        }
        for (hole, text) in &t.rest {
            if self.advance_col_for_flat_expr(col, hole) {
                return true;
            }
            let text_raw = self
                .file
                .text()
                .get(text.span.start as usize..text.span.end as usize)
                .unwrap_or("");
            if !text_raw.starts_with('}') {
                *col = col.saturating_add(1);
                if *col > LINE_BUDGET {
                    return true;
                }
            }
            if self.advance_col_for_physical_span(col, text.span) {
                return true;
            }
        }
        false
    }

    #[allow(dead_code)]
    fn accum_physical_span_width(&self, col: &mut usize, max_seg: &mut usize, span: Span) {
        let segs = physical_segment_widths(self.file.text(), span);
        if segs.is_empty() {
            return;
        }
        *col = col.saturating_add(segs[0]);
        *max_seg = (*max_seg).max(*col);
        for seg in segs.iter().skip(1) {
            *col = *seg;
            *max_seg = (*max_seg).max(*col);
        }
    }

    /// Full scalar width of an expression when printed flat.
    /// Measures the emitted raw-token carrier plus only canonical required
    /// parentheses — never removable source groups (R-M3-6/9, PLAN.md).
    #[allow(dead_code)]
    pub(super) fn measure_flat_expr(&self, expr: &Expr) -> usize {
        match &expr.kind {
            ExprKind::Str(s) => {
                // Value-matched provenance or synthesized spelling (R-JSX).
                let spelling =
                    string_literal_spelling(self.file.text(), &self.tokens, expr.span, s);
                spelling.chars().count()
            }
            ExprKind::Int(_) | ExprKind::Float(_) => {
                // Provenance-verified token span only — group-widened spans
                // must not inflate measurement (idempotence at width edges).
                let pred = literal_kind_pred(expr).unwrap_or(|_| false);
                let span =
                    literal_token_span_within(&self.tokens, expr.span, pred).unwrap_or(expr.span);
                max_physical_segment_width(self.file.text(), span)
            }
            ExprKind::Template(t) => self.measure_flat_template(t),
            ExprKind::Bool(true) => 4,
            ExprKind::Bool(false) => 5,
            ExprKind::Void => 4,
            ExprKind::Var(n) | ExprKind::CtorName(n) => n.chars().count(),
            ExprKind::Field { base, name } => {
                self.measure_flat_expr_in_ctx(base, ParentCtx::Postfix)
                    + 1
                    + name.name.chars().count()
            }
            ExprKind::OptField { base, name } => {
                self.measure_flat_expr_in_ctx(base, ParentCtx::Postfix)
                    + 2
                    + name.name.chars().count()
            }
            ExprKind::Index { base, index } => {
                self.measure_flat_expr_in_ctx(base, ParentCtx::Postfix)
                    + 1 // [
                    + self.measure_flat_expr(index)
                    + 1 // ]
            }
            ExprKind::List(els) => {
                let mut w = 2; // []
                for (i, e) in els.iter().enumerate() {
                    if i > 0 {
                        w += 2;
                    }
                    w += self.measure_flat_expr(e);
                }
                w
            }
            ExprKind::Record(items) => {
                if items.is_empty() {
                    return 2;
                }
                let mut w = 4; // `{ ` + ` }`
                for (i, item) in items.iter().enumerate() {
                    if i > 0 {
                        w += 2;
                    }
                    match item {
                        RecordItem::Field { name, value } => {
                            w += name.name.chars().count() + 2 + self.measure_flat_expr(value);
                        }
                        RecordItem::Spread(v) => w += 3 + self.measure_flat_expr(v),
                    }
                }
                w
            }
            ExprKind::DictLit(entries) => {
                if entries.is_empty() {
                    return 2;
                }
                let mut w = 4;
                for (i, e) in entries.iter().enumerate() {
                    if i > 0 {
                        w += 2;
                    }
                    w += self.measure_flat_expr(&e.key) + 2 + self.measure_flat_expr(&e.value);
                }
                w
            }
            ExprKind::Call { callee, args } => {
                // R-FMT-DICT-FROM: `dict.from(entries: [Entry…])` prints as `{ … }`.
                if let Some(pairs) = ast::dict_from_lit_entries_from_call(callee, args) {
                    if pairs.is_empty() {
                        2
                    } else {
                        let mut w = 4;
                        for (i, (k, v)) in pairs.iter().enumerate() {
                            if i > 0 {
                                w += 2;
                            }
                            w += self.measure_flat_expr(k) + 2 + self.measure_flat_expr(v);
                        }
                        w
                    }
                } else if let Some((subject, stages)) =
                    // R-FMT-PIPE-CHAIN: nested unary labeled calls print as `|>`.
                    ast::unary_pipe_chain_from_call(callee, args)
                {
                    let mut w = self.measure_flat_expr_in_ctx(subject, ParentCtx::PipeLeft);
                    for st in stages {
                        w = w
                            .saturating_add(1)
                            .saturating_add(2)
                            .saturating_add(1)
                            .saturating_add(self.measure_flat_expr_in_ctx(st, ParentCtx::PipeRight));
                    }
                    w
                } else {
                    2 + self.measure_flat_expr_in_ctx(callee, ParentCtx::Postfix)
                        + self.measure_args_flat(args)
                }
            }
            ExprKind::Binary { op, lhs, rhs } => {
                self.measure_flat_expr_in_ctx(lhs, ParentCtx::BinLeft(*op))
                    + 1
                    + operator::binary_spelling(*op).chars().count()
                    + 1
                    + self.measure_flat_expr_in_ctx(rhs, ParentCtx::BinRight(*op))
            }
            ExprKind::Ternary {
                cond,
                then_branch,
                else_branch,
            } => {
                // `cond ? then : else` with spaces around `?` and `:`
                self.measure_flat_expr(cond)
                    + 3
                    + self.measure_flat_expr(then_branch)
                    + 3
                    + self.measure_flat_expr(else_branch)
            }
            ExprKind::Pipe { op, subject, stage } => {
                self.measure_flat_expr_in_ctx(subject, ParentCtx::PipeLeft)
                    + 1
                    + operator::pipe_spelling(*op).chars().count()
                    + 1
                    + self.measure_flat_expr_in_ctx(stage, ParentCtx::PipeRight)
            }
            ExprKind::Unary { op, operand } => {
                let op_w = match op {
                    UnaryOp::Not | UnaryOp::Neg => 1,
                };
                op_w + self.measure_flat_expr_in_ctx(operand, ParentCtx::UnaryOperand)
            }
            ExprKind::Propagate(inner) => {
                // R-TRY: `try ` + operand (prefix, like await).
                4 + self.measure_flat_expr_in_ctx(inner, ParentCtx::PropagateInner)
            }
            ExprKind::Await(inner) => {
                6 + self.measure_flat_expr_in_ctx(inner, ParentCtx::UnaryOperand) // "await "
            }
            ExprKind::Return(inner) | ExprKind::Produce(inner) => {
                // R-M2-25: return/produce capture a full lowest-precedence operand;
                // do not parenthesize binaries under the keyword (R-M3-9).
                7 + self.measure_flat_expr(inner)
            }
            ExprKind::Panic(inner) | ExprKind::Inspect(inner) => {
                // "panic("/")" / "inspect("/")" = 7 + inner + 1 closer?
                // "inspect(" = 8, ")" = 1 → 9 + inner. Spelling is keyword + (expr).
                let kw = match &expr.kind {
                    ExprKind::Panic(_) => 5usize, // panic
                    _ => 7usize,                  // inspect
                };
                kw + 1 + self.measure_flat_expr(inner) + 1 // ( + body + )
            }
            ExprKind::Lambda { params, body } => {
                // "(" + params + ") => " + body; record body adds clarity "()".
                let mut w = 2 + 4; // "()" + " => "
                for (i, p) in params.iter().enumerate() {
                    if i > 0 {
                        w += 2;
                    }
                    w += p.name.name.chars().count();
                    if let Some(ann) = &p.annotation {
                        w += 2 + self.measure_flat_type(ann); // ": "
                    }
                }
                let body_w = self.measure_flat_expr(body);
                let clarity = if matches!(body.kind, ExprKind::Record(_)) {
                    2 // mandatory record-bodied lambda clarity parens
                } else {
                    0
                };
                w + body_w + clarity
            }
            ExprKind::Block(b) => {
                if b.items.len() == 1 {
                    if let BlockItem::Expr(e) = &b.items[0] {
                        return 4 + self.measure_flat_expr(e);
                    }
                }
                // Multi-item / let blocks are forced-vertical owners: never
                // report a fictitious flat width that embeds them in a flat
                // comma list (R-M3-8).
                usize::MAX / 4
            }
            // Matches measure as single-line bar form when every arm is flat
            // (R-MATCH-BARS); otherwise vertical (huge width). Source style is
            // irrelevant — braced rewrites to bars when they fit.
            ExprKind::Match {
                scrutinee,
                arms,
                style: _,
            } => self.measure_flat_bar_match(scrutinee, arms),
            // If/else arms are multi-line unless pure dual-`produce` (R-FMT-COND-ARM
            // measures as ternary width so outer lambdas/calls can stay flat).
            ExprKind::If(_) => {
                if let Some((cond, then_e, else_e)) = ast::pure_cond_arm_branches(expr) {
                    self.measure_flat_expr(cond)
                        .saturating_add(3)
                        .saturating_add(self.measure_flat_expr(then_e))
                        .saturating_add(3)
                        .saturating_add(self.measure_flat_expr(else_e))
                } else {
                    usize::MAX / 4
                }
            }
        }
    }

    /// Flat width of one bar-form match arm: `Pat [if g] => body`.
    /// R-FMT-COND-ARM: pure conditionals measure as ternary, not as vertical `if`.
    pub(super) fn measure_flat_match_arm(&self, arm: &MatchArm) -> usize {
        let mut w = self.measure_flat_pattern(&arm.pattern);
        if let Some(g) = &arm.guard {
            w = w.saturating_add(4); // ` if `
            w = w.saturating_add(self.measure_flat_expr(g));
        }
        w = w.saturating_add(4); // ` => `
        w.saturating_add(self.measure_flat_match_arm_body(&arm.body))
    }

    fn measure_flat_match_arm_body(&self, body: &Expr) -> usize {
        if let Some((cond, then_e, else_e)) = ast::pure_cond_arm_branches(body) {
            return self
                .measure_flat_expr(cond)
                .saturating_add(3)
                .saturating_add(self.measure_flat_expr(then_e))
                .saturating_add(3)
                .saturating_add(self.measure_flat_expr(else_e));
        }
        self.measure_flat_expr(body)
    }

    /// Flat width of `match scrutinee | arm | arm | …` (including `match `).
    /// Returns a huge width when any arm cannot be written flat.
    pub(super) fn measure_flat_bar_match(&self, scrutinee: &Expr, arms: &[MatchArm]) -> usize {
        let mut w: usize = 6; // `match `
        w = w.saturating_add(self.measure_flat_expr(scrutinee));
        for arm in arms {
            let arm_w = self.measure_flat_match_arm(arm);
            if arm_w >= usize::MAX / 4 {
                return usize::MAX / 4;
            }
            w = w.saturating_add(3); // ` | `
            w = w.saturating_add(arm_w);
        }
        w
    }

    /// Structural flat width of an `if` (including else / else-if chains).
    /// Returns the maximum physical-segment width observed while walking the
    /// flat form: a carrier LF/CRLF inside the condition resets the column
    /// (R-M3-6). Live fitting uses `advance_col_for_flat_if`; this keeps the
    /// scalar measure path consistent.
    #[allow(dead_code)]
    fn measure_flat_if(&self, i: &ast::IfExpr) -> usize {
        let mut col = 0usize;
        let mut max_seg = 0usize;
        let track = |col: &mut usize, max: &mut usize| {
            *max = (*max).max(*col);
        };
        col = col.saturating_add(4); // "if ("
        track(&mut col, &mut max_seg);
        // Template / string carriers reset via physical segments; other forms
        // contribute their flat measure.
        match &i.cond.kind {
            ExprKind::Template(t) => {
                let start = col;
                let mut local = start;
                let mut local_max = max_seg;
                if let Some(tag) = &t.tag {
                    match tag {
                        TemplateTag::Bare(n) => {
                            local = local.saturating_add(n.name.chars().count());
                        }
                        TemplateTag::Qualified { module, name } => {
                            local = local.saturating_add(
                                module.name.chars().count() + 1 + name.name.chars().count(),
                            );
                        }
                    }
                    local_max = local_max.max(local);
                }
                self.accum_physical_span_width(&mut local, &mut local_max, t.head.span);
                for (hole, text) in &t.rest {
                    local = local.saturating_add(self.measure_flat_expr(hole));
                    local_max = local_max.max(local);
                    let text_raw = self
                        .file
                        .text()
                        .get(text.span.start as usize..text.span.end as usize)
                        .unwrap_or("");
                    if !text_raw.starts_with('}') {
                        local = local.saturating_add(1);
                        local_max = local_max.max(local);
                    }
                    self.accum_physical_span_width(&mut local, &mut local_max, text.span);
                }
                col = local;
                max_seg = local_max;
            }
            _ => {
                col = col.saturating_add(self.measure_flat_expr(&i.cond));
                track(&mut col, &mut max_seg);
            }
        }
        col = col.saturating_add(2); // ") "
        track(&mut col, &mut max_seg);
        col = col.saturating_add(self.measure_flat_block_body(&i.then));
        track(&mut col, &mut max_seg);
        if let Some(e) = &i.else_ {
            col = col.saturating_add(6); // " else "
            track(&mut col, &mut max_seg);
            match e {
                ElseBranch::Block(b) => {
                    col = col.saturating_add(self.measure_flat_block_body(b));
                    track(&mut col, &mut max_seg);
                }
                ElseBranch::If(inner) => {
                    let inner_w = self.measure_flat_if(inner);
                    col = col.saturating_add(inner_w);
                    track(&mut col, &mut max_seg);
                    max_seg = max_seg.max(inner_w);
                }
            }
        }
        max_seg
    }

    #[allow(dead_code)]
    fn measure_flat_block_body(&self, b: &Block) -> usize {
        if b.items.len() == 1 {
            if let BlockItem::Expr(e) = &b.items[0] {
                return 4 + self.measure_flat_expr(e); // `{ ` + expr + ` }`
            }
        }
        // Multi-item / let blocks are vertical owners for fitting purposes.
        usize::MAX / 8
    }

    /// Whether a flat pipeline would place any physical segment over budget.
    /// Measures head/stages in PipeLeft/PipeRight so context-required
    /// parentheses count (R-M3-6/9). `enclosing_suffix` counts every
    /// already-open unbreakable closer and parent-owned postfix the caller
    /// will append after the pipeline (group `)`, propagation `?`, list
    /// commas) — never omit a closer that was opened before fitting.
    pub(super) fn pipeline_flat_exceeds_budget(
        &self,
        head: &Expr,
        ops: &[PipeOp],
        stages: &[&Expr],
        enclosing_suffix: usize,
    ) -> bool {
        let mut col = self.col;
        if self.advance_col_for_flat_expr_in_ctx(&mut col, head, ParentCtx::PipeLeft) {
            return true;
        }
        for (op, st) in ops.iter().zip(stages.iter()) {
            col = col.saturating_add(1 + operator::pipe_spelling(*op).chars().count() + 1);
            if col > LINE_BUDGET {
                return true;
            }
            if self.advance_col_for_flat_expr_in_ctx(&mut col, st, ParentCtx::PipeRight) {
                return true;
            }
        }
        col = col.saturating_add(enclosing_suffix);
        col > LINE_BUDGET
    }

    /// Advance `col` across physical segments of `span` (R-M3-6).
    fn advance_col_for_physical_span(&self, col: &mut usize, span: Span) -> bool {
        let segs = physical_segment_widths(self.file.text(), span);
        if segs.is_empty() {
            return false;
        }
        // First segment continues the current line.
        *col = col.saturating_add(segs[0]);
        if *col > LINE_BUDGET {
            return true;
        }
        for seg in segs.iter().skip(1) {
            *col = *seg;
            if *col > LINE_BUDGET {
                return true;
            }
        }
        false
    }

    /// Advance `col` as if `expr` were printed flat. Returns true if any
    /// physical segment exceeds the budget. Raw LF/CRLF inside carriers
    /// reset `col` to 0 (R-M3-6). Recurses through every expression form so
    /// nested carriers reset columns rather than aggregating max-width.
    pub(super) fn advance_col_for_flat_expr(&self, col: &mut usize, expr: &Expr) -> bool {
        match &expr.kind {
            ExprKind::Str(s) => {
                let spelling =
                    string_literal_spelling(self.file.text(), &self.tokens, expr.span, s);
                *col = col.saturating_add(spelling.chars().count());
                *col > LINE_BUDGET
            }
            ExprKind::Int(_) | ExprKind::Float(_) => {
                // Provenance-verified token span only — group-widened spans
                // must not inflate flat fitting (idempotence at width edges).
                let pred = literal_kind_pred(expr).unwrap_or(|_| false);
                let span =
                    literal_token_span_within(&self.tokens, expr.span, pred).unwrap_or(expr.span);
                self.advance_col_for_physical_span(col, span)
            }
            ExprKind::Template(t) => self.advance_col_for_flat_template(col, t),
            ExprKind::Bool(true) => {
                *col = col.saturating_add(4);
                *col > LINE_BUDGET
            }
            ExprKind::Bool(false) => {
                *col = col.saturating_add(5);
                *col > LINE_BUDGET
            }
            ExprKind::Void => {
                *col = col.saturating_add(4);
                *col > LINE_BUDGET
            }
            ExprKind::Var(n) | ExprKind::CtorName(n) => {
                *col = col.saturating_add(n.chars().count());
                *col > LINE_BUDGET
            }
            ExprKind::Propagate(inner) => {
                // `try ` + operand
                *col = col.saturating_add(4);
                if *col > LINE_BUDGET {
                    return true;
                }
                self.advance_col_for_flat_expr_in_ctx(col, inner, ParentCtx::PropagateInner)
            }
            ExprKind::Call { callee, args } => {
                if let Some(pairs) = ast::dict_from_lit_entries_from_call(callee, args) {
                    if pairs.is_empty() {
                        *col = col.saturating_add(2);
                        return *col > LINE_BUDGET;
                    }
                    *col = col.saturating_add(2); // "{ "
                    for (i, (k, v)) in pairs.iter().enumerate() {
                        if i > 0 {
                            *col = col.saturating_add(2); // ", "
                            if *col > LINE_BUDGET {
                                return true;
                            }
                        }
                        if self.advance_col_for_flat_expr(col, k) {
                            return true;
                        }
                        *col = col.saturating_add(2); // ": "
                        if *col > LINE_BUDGET {
                            return true;
                        }
                        if self.advance_col_for_flat_expr(col, v) {
                            return true;
                        }
                    }
                    *col = col.saturating_add(2); // " }"
                    return *col > LINE_BUDGET;
                }
                if let Some((subject, stages)) = ast::unary_pipe_chain_from_call(callee, args) {
                    if self.advance_col_for_flat_expr_in_ctx(col, subject, ParentCtx::PipeLeft) {
                        return true;
                    }
                    for st in stages {
                        *col = col.saturating_add(1 + 2 + 1); // " |> "
                        if *col > LINE_BUDGET {
                            return true;
                        }
                        if self.advance_col_for_flat_expr_in_ctx(col, st, ParentCtx::PipeRight) {
                            return true;
                        }
                    }
                    return *col > LINE_BUDGET;
                }
                if self.advance_col_for_flat_expr_in_ctx(col, callee, ParentCtx::Postfix) {
                    return true;
                }
                *col = col.saturating_add(1); // (
                if *col > LINE_BUDGET {
                    return true;
                }
                for (i, a) in args.iter().enumerate() {
                    if i > 0 {
                        *col = col.saturating_add(2); // ", "
                    }
                    match a {
                        Arg::Labeled { label, value } => {
                            *col = col.saturating_add(label.name.chars().count() + 2);
                            if *col > LINE_BUDGET {
                                return true;
                            }
                            if self.advance_col_for_flat_expr(col, value) {
                                return true;
                            }
                        }
                        Arg::Bare(v) => {
                            if self.advance_col_for_flat_expr(col, v) {
                                return true;
                            }
                        }
                        Arg::Spread(v) => {
                            *col = col.saturating_add(2);
                            if self.advance_col_for_flat_expr(col, v) {
                                return true;
                            }
                        }
                    }
                    if *col > LINE_BUDGET {
                        return true;
                    }
                }
                *col = col.saturating_add(1); // )
                *col > LINE_BUDGET
            }
            ExprKind::Field { base, name } | ExprKind::OptField { base, name } => {
                // Emission uses Postfix so context-required parens count.
                if self.advance_col_for_flat_expr_in_ctx(col, base, ParentCtx::Postfix) {
                    return true;
                }
                let dots = if matches!(expr.kind, ExprKind::OptField { .. }) {
                    2
                } else {
                    1
                };
                *col = col.saturating_add(dots + name.name.chars().count());
                *col > LINE_BUDGET
            }
            ExprKind::Index { base, index } => {
                if self.advance_col_for_flat_expr_in_ctx(col, base, ParentCtx::Postfix) {
                    return true;
                }
                *col = col.saturating_add(1); // [
                if *col > LINE_BUDGET {
                    return true;
                }
                if self.advance_col_for_flat_expr(col, index) {
                    return true;
                }
                *col = col.saturating_add(1); // ]
                *col > LINE_BUDGET
            }
            ExprKind::Binary { op, lhs, rhs } => {
                if self.advance_col_for_flat_expr_in_ctx(col, lhs, ParentCtx::BinLeft(*op)) {
                    return true;
                }
                *col = col.saturating_add(1 + operator::binary_spelling(*op).chars().count() + 1);
                if *col > LINE_BUDGET {
                    return true;
                }
                self.advance_col_for_flat_expr_in_ctx(col, rhs, ParentCtx::BinRight(*op))
            }
            ExprKind::Ternary {
                cond,
                then_branch,
                else_branch,
            } => {
                if self.advance_col_for_flat_expr(col, cond) {
                    return true;
                }
                *col = col.saturating_add(3); // ` ? `
                if *col > LINE_BUDGET {
                    return true;
                }
                if self.advance_col_for_flat_expr(col, then_branch) {
                    return true;
                }
                *col = col.saturating_add(3); // ` : `
                if *col > LINE_BUDGET {
                    return true;
                }
                self.advance_col_for_flat_expr(col, else_branch)
            }
            ExprKind::Pipe { op, subject, stage } => {
                if self.advance_col_for_flat_expr_in_ctx(col, subject, ParentCtx::PipeLeft) {
                    return true;
                }
                *col = col.saturating_add(1 + operator::pipe_spelling(*op).chars().count() + 1);
                if *col > LINE_BUDGET {
                    return true;
                }
                self.advance_col_for_flat_expr_in_ctx(col, stage, ParentCtx::PipeRight)
            }
            ExprKind::Unary { op, operand } => {
                let op_w = match op {
                    UnaryOp::Not | UnaryOp::Neg => 1,
                };
                *col = col.saturating_add(op_w);
                if *col > LINE_BUDGET {
                    return true;
                }
                self.advance_col_for_flat_expr_in_ctx(col, operand, ParentCtx::UnaryOperand)
            }
            ExprKind::List(els) => {
                *col = col.saturating_add(1); // [
                if *col > LINE_BUDGET {
                    return true;
                }
                for (i, e) in els.iter().enumerate() {
                    if i > 0 {
                        *col = col.saturating_add(2); // ", "
                    }
                    if self.advance_col_for_flat_expr(col, e) {
                        return true;
                    }
                    if *col > LINE_BUDGET {
                        return true;
                    }
                }
                *col = col.saturating_add(1); // ]
                *col > LINE_BUDGET
            }
            ExprKind::DictLit(entries) => {
                if entries.is_empty() {
                    *col = col.saturating_add(2);
                    return *col > LINE_BUDGET;
                }
                *col = col.saturating_add(2);
                if *col > LINE_BUDGET {
                    return true;
                }
                for (i, e) in entries.iter().enumerate() {
                    if i > 0 {
                        *col = col.saturating_add(2);
                    }
                    if self.advance_col_for_flat_expr(col, &e.key) {
                        return true;
                    }
                    *col = col.saturating_add(2);
                    if self.advance_col_for_flat_expr(col, &e.value) {
                        return true;
                    }
                    if *col > LINE_BUDGET {
                        return true;
                    }
                }
                *col = col.saturating_add(2);
                *col > LINE_BUDGET
            }
            ExprKind::Record(items) => {
                if items.is_empty() {
                    *col = col.saturating_add(2);
                    return *col > LINE_BUDGET;
                }
                *col = col.saturating_add(2); // "{ "
                if *col > LINE_BUDGET {
                    return true;
                }
                for (i, item) in items.iter().enumerate() {
                    if i > 0 {
                        *col = col.saturating_add(2);
                    }
                    match item {
                        RecordItem::Field { name, value } => {
                            *col = col.saturating_add(name.name.chars().count() + 2);
                            if *col > LINE_BUDGET {
                                return true;
                            }
                            if self.advance_col_for_flat_expr(col, value) {
                                return true;
                            }
                        }
                        RecordItem::Spread(v) => {
                            *col = col.saturating_add(3);
                            if self.advance_col_for_flat_expr(col, v) {
                                return true;
                            }
                        }
                    }
                    if *col > LINE_BUDGET {
                        return true;
                    }
                }
                *col = col.saturating_add(2); // " }"
                *col > LINE_BUDGET
            }
            ExprKind::Await(inner) => {
                *col = col.saturating_add(6); // "await "
                if *col > LINE_BUDGET {
                    return true;
                }
                self.advance_col_for_flat_expr_in_ctx(col, inner, ParentCtx::UnaryOperand)
            }
            ExprKind::Return(inner) | ExprKind::Produce(inner) => {
                *col = col.saturating_add(7); // "return " / "produce "
                if *col > LINE_BUDGET {
                    return true;
                }
                // Full lowest-precedence operand — no forced UnaryOperand parens.
                self.advance_col_for_flat_expr(col, inner)
            }
            ExprKind::Panic(inner) | ExprKind::Inspect(inner) => {
                let kw = match &expr.kind {
                    ExprKind::Panic(_) => 5usize,
                    _ => 7usize,
                };
                *col = col.saturating_add(kw + 1);
                if *col > LINE_BUDGET {
                    return true;
                }
                if self.advance_col_for_flat_expr(col, inner) {
                    return true;
                }
                *col = col.saturating_add(1);
                *col > LINE_BUDGET
            }
            ExprKind::Lambda { params, body } => {
                *col = col.saturating_add(1); // (
                for (i, p) in params.iter().enumerate() {
                    if i > 0 {
                        *col = col.saturating_add(2);
                    }
                    *col = col.saturating_add(p.name.name.chars().count());
                    if let Some(ann) = &p.annotation {
                        *col = col.saturating_add(2 + self.measure_flat_type(ann));
                    }
                    if *col > LINE_BUDGET {
                        return true;
                    }
                }
                *col = col.saturating_add(1 + 4); // ") => "
                if *col > LINE_BUDGET {
                    return true;
                }
                if matches!(body.kind, ExprKind::Record(_)) {
                    *col = col.saturating_add(1); // clarity (
                    if self.advance_col_for_flat_expr(col, body) {
                        return true;
                    }
                    *col = col.saturating_add(1);
                    *col > LINE_BUDGET
                } else {
                    self.advance_col_for_flat_expr(col, body)
                }
            }
            ExprKind::Block(b) => {
                if b.items.len() == 1 {
                    if let BlockItem::Expr(e) = &b.items[0] {
                        *col = col.saturating_add(2); // "{ "
                        if *col > LINE_BUDGET {
                            return true;
                        }
                        if self.advance_col_for_flat_expr(col, e) {
                            return true;
                        }
                        *col = col.saturating_add(2); // " }"
                        return *col > LINE_BUDGET;
                    }
                }
                // Multi-item / let blocks are vertical owners.
                true
            }
            // Bar and braced share one flat form: `match s | arm | arm …`
            // (R-MATCH-BARS). Non-flat arms return huge width → force vertical.
            ExprKind::Match {
                scrutinee,
                arms,
                style: _,
            } => {
                *col = col.saturating_add(6); // `match `
                if *col > LINE_BUDGET {
                    return true;
                }
                if self.advance_col_for_flat_expr(col, scrutinee) {
                    return true;
                }
                for arm in arms {
                    if self.measure_flat_match_arm(arm) >= usize::MAX / 4 {
                        return true;
                    }
                    *col = col.saturating_add(3); // ` | `
                    if *col > LINE_BUDGET {
                        return true;
                    }
                    *col = col.saturating_add(self.measure_flat_pattern(&arm.pattern));
                    if let Some(g) = &arm.guard {
                        *col = col.saturating_add(4); // ` if `
                        if self.advance_col_for_flat_expr(col, g) {
                            return true;
                        }
                    }
                    *col = col.saturating_add(4); // ` => `
                    if *col > LINE_BUDGET {
                        return true;
                    }
                    if self.advance_col_for_flat_expr(col, &arm.body) {
                        return true;
                    }
                    if *col > LINE_BUDGET {
                        return true;
                    }
                }
                *col > LINE_BUDGET
            }
            ExprKind::If(_) => {
                // Pure dual-`produce` if/else advances as ternary (R-FMT-COND-ARM).
                if let Some((cond, then_e, else_e)) = ast::pure_cond_arm_branches(expr) {
                    if self.advance_col_for_flat_expr(col, cond) {
                        return true;
                    }
                    *col = col.saturating_add(3); // ` ? `
                    if *col > LINE_BUDGET {
                        return true;
                    }
                    if self.advance_col_for_flat_expr(col, then_e) {
                        return true;
                    }
                    *col = col.saturating_add(3); // ` : `
                    if *col > LINE_BUDGET {
                        return true;
                    }
                    return self.advance_col_for_flat_expr(col, else_e);
                }
                true // non-pure if/else arms are always multi-line
            }
        }
    }

    /// Advance `col` through a flat `if`/`else` chain with carrier line resets
    /// (R-M3-6). Unused while if/else arms are always multi-line; kept for
    /// possible future fit heuristics.
    #[allow(dead_code)]
    fn advance_col_for_flat_if(&self, col: &mut usize, i: &ast::IfExpr) -> bool {
        *col = col.saturating_add(4); // "if ("
        if *col > LINE_BUDGET {
            return true;
        }
        if self.advance_col_for_flat_expr(col, &i.cond) {
            return true;
        }
        *col = col.saturating_add(2); // ") "
        if *col > LINE_BUDGET {
            return true;
        }
        if self.advance_col_for_flat_block_body(col, &i.then) {
            return true;
        }
        if let Some(e) = &i.else_ {
            *col = col.saturating_add(6); // " else "
            if *col > LINE_BUDGET {
                return true;
            }
            match e {
                ElseBranch::Block(b) => {
                    if self.advance_col_for_flat_block_body(col, b) {
                        return true;
                    }
                }
                ElseBranch::If(inner) => {
                    if self.advance_col_for_flat_if(col, inner) {
                        return true;
                    }
                }
            }
        }
        *col > LINE_BUDGET
    }

    #[allow(dead_code)]
    fn advance_col_for_flat_block_body(&self, col: &mut usize, b: &Block) -> bool {
        if b.items.len() == 1 {
            if let BlockItem::Expr(e) = &b.items[0] {
                *col = col.saturating_add(2); // "{ "
                if *col > LINE_BUDGET {
                    return true;
                }
                if self.advance_col_for_flat_expr(col, e) {
                    return true;
                }
                *col = col.saturating_add(2); // " }"
                return *col > LINE_BUDGET;
            }
        }
        // Multi-item / let blocks are vertical owners.
        true
    }
}
