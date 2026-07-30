//! AST-directed declaration/type/expression/pattern emission.

mod measure;

use super::super::{
    FormatError, LINE_BUDGET, TriviaLineClass, expr_owned_group_layers, find_matching_delim_close,
    find_matching_delim_open, find_spelling_offset, find_spelling_offset_nearest_before,
    gap_is_immediate_exterior, literal_kind_pred, literal_token_span_within,
    string_literal_spelling,
};
use super::Printer;
use super::{BetweenLayout, EmitMode};
use crate::ast::{
    self, Arg, BinaryOp, Block, BlockItem, Ctor, CtorKind, CtorPattern, CtorPatternArg, Decl,
    ElseBranch, Expr, ExprKind, Import, ImportItem, ImportKind, LetLhs, ListRest, MatchArm,
    MatchStyle, Pattern, PatternKind, PatternLit, PipeOp, RecordFieldPattern, RecordItem,
    RecordPattern, Template, TemplateTag, TypeExpr, TypeExprKind, UnaryOp,
};
use crate::diag::Span;
use crate::lexer::{Trivia, TriviaKind};
use crate::operator::{self, InfixOperatorKind};
use measure::max_physical_segment_width;

/// Start offset of a list element for leading-trivia attachment, accounting
/// for spread prefixes that sit outside the operand span (R-M3-5).
/// `element_from` is the exclusive end of the previous element (or list open);
/// prefix discovery is element-bounded rather than capped by comment length.
fn arg_element_start(text: &str, element_from: u32, a: &Arg) -> u32 {
    match a {
        Arg::Labeled { label, .. } => label.span.start,
        Arg::Bare(v) => v.span.start,
        Arg::Spread(v) => {
            find_spelling_offset_nearest_before(text, element_from, v.span.start, "..")
                .unwrap_or(v.span.start)
        }
    }
}

/// R-ARG-PUN: `label: label` where the value is a bare same-name variable may
/// print as a bare identifier (`label`). Trivia between label and value keeps
/// the explicit labeled form so comments are not dropped.
fn labeled_arg_is_pun(label: &ast::LowerName, value: &Expr, has_trivia_between: bool) -> bool {
    if has_trivia_between {
        return false;
    }
    matches!(&value.kind, ExprKind::Var(n) if n == &label.name)
}

// R-FMT-EARLY-RETURN: `ast::if_both_arms_always_exit` / `block_always_exits`
// (`return` and `produce` are equivalent for else-elision). Statement forms:
// bare `if` and `produce if` (outer produce unwrapped).
//
// R-FMT-COND-ARM: match-arm pure conditionals prefer ternary when flat width
// fits the line budget; otherwise early-return produce block (form 3).
//
// R-JSX: formatter re-emits `ui.el` / `ui.frag` / `ui.text` as surface JSX so
// the sugar is not lost on format (AST remains desugared calls).

/// Parent context carries operand side so equal-precedence parentheses follow
/// associativity (ono-spec §4.3).
#[derive(Clone, Copy, Debug)]
enum ParentCtx {
    Root,
    LambdaBody,
    /// Match arm guard position: lambdas require an outer group (R-M2-29 / R-M3-9).
    MatchGuard,
    PropagateInner,
    PipeLeft,
    PipeRight,
    BinLeft(BinaryOp),
    BinRight(BinaryOp),
    UnaryOperand,
    Postfix,
}

fn paren_needed(expr: &Expr, parent: ParentCtx) -> bool {
    match parent {
        ParentCtx::Root | ParentCtx::LambdaBody => false,
        // R-M2-29 / R-M3-9: only guard lambdas require a group. If/match are
        // primary expressions whose closing blocks delimit them; ordinary
        // binary/pipe guards derive parentheses from the operator table.
        ParentCtx::MatchGuard => matches!(expr.kind, ExprKind::Lambda { .. }),
        // Nested prefixes share one precedence level and need no grouping
        // (`!!flag`, `await -input`); postfix contexts still parenthesize
        // unary/await so `(!x).f` / `(await t).f` stay correct (R-M3-9).
        // If/match are primary expressions — no synthesized groups.
        ParentCtx::UnaryOperand => matches!(
            expr.kind,
            ExprKind::Binary { .. }
                | ExprKind::Pipe { .. }
                | ExprKind::Propagate(_)
                | ExprKind::Lambda { .. }
                | ExprKind::Return(_)
                | ExprKind::Produce(_)
        ),
        ParentCtx::Postfix => matches!(
            expr.kind,
            ExprKind::Binary { .. }
                | ExprKind::Pipe { .. }
                | ExprKind::Propagate(_)
                | ExprKind::Unary { .. }
                | ExprKind::Lambda { .. }
                | ExprKind::Await(_)
                | ExprKind::Return(_)
                | ExprKind::Produce(_)
        ),
        // R-TRY: `try` takes a full expression operand (pipes stay bare).
        // return as try operands need groups so they don't swallow the rest.
        ParentCtx::PropagateInner => matches!(
            expr.kind,
            ExprKind::Lambda { .. }
                | ExprKind::Return(_)
                | ExprKind::Produce(_)
        ),
        ParentCtx::PipeLeft | ParentCtx::PipeRight => match &expr.kind {
            ExprKind::Binary { op, .. } => {
                let my = operator::infix_operator_for_kind(InfixOperatorKind::Binary(*op));
                let pipe = operator::infix_operator_for_kind(InfixOperatorKind::Pipe(PipeOp::Pipe));
                my.lbp() < pipe.lbp()
            }
            // Prefix `try` is looser than pipes: Pipe(Try(a), f) needs `(try a) |> f`
            // so it does not reparse as `try (a |> f)`. `await` is tight — no group.
            ExprKind::Propagate(_) => true,
            // If/match are primary expressions; their blocks delimit them
            // without a surrounding group (R-M3-9 / ordinary parenthesis rule).
            ExprKind::Lambda { .. }
            | ExprKind::Return(_)
            | ExprKind::Produce(_) => true,
            _ => false,
        },
        ParentCtx::BinLeft(parent_op) => {
            bin_operand_needs_paren(expr, parent_op, OperandSide::Left)
        }
        ParentCtx::BinRight(parent_op) => {
            bin_operand_needs_paren(expr, parent_op, OperandSide::Right)
        }
    }
}

/// Recognized desugar shape for surface JSX re-print (R-JSX).
enum JsxSurface<'a> {
    /// `ui.el(tag: "div", props: [...], children: …)`
    El {
        tag: &'a str,
        props: Vec<JsxProp<'a>>,
        children: JsxChildren<'a>,
    },
    /// `ui.frag(children: …)`
    Frag(JsxChildren<'a>),
    /// `ui.text(of: e)`
    Text(&'a Expr),
}

enum JsxChildren<'a> {
    /// Explicit list of child expressions (including empty → self-closing).
    List(&'a [Expr]),
    /// Sole list-producing child used as the whole `children` arg (e.g. `list.map`).
    Sole(&'a Expr),
}

struct JsxProp<'a> {
    name: &'a str,
    value: JsxAttrValue<'a>,
}

enum JsxAttrValue<'a> {
    String(&'a Expr),
    Expr(&'a Expr),
    /// Desugared from bare boolean attr (`disabled` → value `"true"`).
    BoolTrue,
}

/// Match `ui.el` / `ui.frag` / `ui.text` call shapes from JSX desugar.
fn jsx_surface(expr: &Expr) -> Option<JsxSurface<'_>> {
    let ExprKind::Call { callee, args } = &expr.kind else {
        return None;
    };
    let method = ui_member_name(callee)?;
    match method {
        "text" => {
            let of = labeled_arg_value(args, "of")?;
            Some(JsxSurface::Text(of))
        }
        "frag" => {
            let kids = labeled_arg_value(args, "children")?;
            Some(JsxSurface::Frag(jsx_children(kids)?))
        }
        "el" => {
            let tag_e = labeled_arg_value(args, "tag")?;
            let ExprKind::Str(tag) = &tag_e.kind else {
                return None;
            };
            let props_e = labeled_arg_value(args, "props")?;
            let ExprKind::List(prop_items) = &props_e.kind else {
                return None;
            };
            let mut props = Vec::with_capacity(prop_items.len());
            for p in prop_items {
                props.push(jsx_prop(p)?);
            }
            let kids = labeled_arg_value(args, "children")?;
            Some(JsxSurface::El {
                tag,
                props,
                children: jsx_children(kids)?,
            })
        }
        _ => None,
    }
}

fn ui_member_name(callee: &Expr) -> Option<&str> {
    let ExprKind::Field { base, name } = &callee.kind else {
        return None;
    };
    let ExprKind::Var(v) = &base.kind else {
        return None;
    };
    if v != "ui" {
        return None;
    }
    Some(name.name.as_str())
}

fn labeled_arg_value<'a>(args: &'a [Arg], label: &str) -> Option<&'a Expr> {
    for a in args {
        if let Arg::Labeled { label: l, value } = a {
            if l.name == label {
                return Some(value);
            }
        }
    }
    None
}

fn jsx_children(expr: &Expr) -> Option<JsxChildren<'_>> {
    match &expr.kind {
        ExprKind::List(items) => Some(JsxChildren::List(items.as_slice())),
        // Sole list-producing child (map/filter/…) kept as a single hole.
        _ => Some(JsxChildren::Sole(expr)),
    }
}

fn is_jsx_embed_tag(tag: &str) -> bool {
    tag == "script" || tag == "style"
}

/// Free-text surface is valid when every child is text, splice, or nested JSX.
fn jsx_free_text_children_printable(items: &[Expr]) -> bool {
    items.iter().all(|c| match jsx_surface(c) {
        Some(JsxSurface::Text(_) | JsxSurface::El { .. } | JsxSurface::Frag(_)) => true,
        None => true, // bare splice
    })
}

/// Prefer free-text print when there is at least one string text node (or embed-style body).
fn jsx_children_has_free_text(items: &[Expr]) -> bool {
    items.iter().any(|c| match jsx_surface(c) {
        Some(JsxSurface::Text(inner)) => matches!(&inner.kind, ExprKind::Str(_)),
        _ => false,
    })
}

/// Escape free text so the lexer does not re-open splices / (for raw) mishandle body.
fn escape_jsx_free_text(s: &str, _raw_embed: bool) -> String {
    s.replace("${", "\\${")
}

fn jsx_prop(expr: &Expr) -> Option<JsxProp<'_>> {
    let ExprKind::Call { callee, args } = &expr.kind else {
        return None;
    };
    // Prop(…) — CtorName or Var.
    let is_prop = match &callee.kind {
        ExprKind::CtorName(n) | ExprKind::Var(n) => n == "Prop",
        _ => false,
    };
    if !is_prop {
        return None;
    }
    let name_e = labeled_arg_value(args, "name")?;
    let ExprKind::Str(name) = &name_e.kind else {
        return None;
    };
    let value_e = labeled_arg_value(args, "value")?;
    let value = match &value_e.kind {
        ExprKind::Str(s) if s == "true" && name_is_boolean_attr(name) => JsxAttrValue::BoolTrue,
        ExprKind::Str(_) => JsxAttrValue::String(value_e),
        // Desugar wraps non-string attr values in `inspect` — peel for surface.
        ExprKind::Inspect(inner) => JsxAttrValue::Expr(inner),
        _ => JsxAttrValue::Expr(value_e),
    };
    Some(JsxProp { name, value })
}

fn name_is_boolean_attr(_name: &str) -> bool {
    // Bare attrs desugar to value "true". Only treat as bool when re-emitting
    // would be ambiguous with class="true" etc. Prefer explicit string for
    // ordinary string attrs; never invent bare form unless name was boolean-only.
    // Conservative: never emit bare bool (always print value="true").
    false
}

fn str_expr_value(expr: &Expr) -> Option<&str> {
    match &expr.kind {
        ExprKind::Str(s) => Some(s.as_str()),
        _ => None,
    }
}

#[derive(Clone, Copy)]
enum OperandSide {
    Left,
    Right,
}

fn bin_operand_needs_paren(expr: &Expr, parent_op: BinaryOp, side: OperandSide) -> bool {
    let parent_info = operator::infix_operator_for_kind(InfixOperatorKind::Binary(parent_op));
    match &expr.kind {
        ExprKind::Binary { op, .. } => {
            let my_info = operator::infix_operator_for_kind(InfixOperatorKind::Binary(*op));
            if my_info.lbp() < parent_info.lbp() {
                return true;
            }
            if my_info.lbp() > parent_info.lbp() {
                return false;
            }
            // Equal binding power: parenthesize the non-associative side.
            match (parent_info.associativity, side) {
                (operator::Associativity::Left, OperandSide::Right) => true,
                (operator::Associativity::Right, OperandSide::Left) => true,
                _ => false,
            }
        }
        // Prefix `try` is looser than binaries: `(try e) + 1` must keep the
        // group or it reparses as `try (e + 1)`. `x + try e` also needs a
        // group on the right for the same reason when printing Try as the
        // binary operand.
        ExprKind::Propagate(_) => true,
        // R-M2-25: return capture a full lowest-precedence operand.
        // Without groups, `(return a) + b` would reparse as `return (a + b)`.
        ExprKind::Return(_) | ExprKind::Produce(_) => {
            true
        }
        // Pipe and lambda bind more loosely / cannot stand bare as binary
        // operands. If/match are primary expressions whose closing blocks
        // delimit them — no synthesized groups (R-M3-9).
        ExprKind::Pipe { .. } | ExprKind::Lambda { .. } => true,
        _ => false,
    }
}

impl<'a> Printer<'a> {
    pub(super) fn emit_import(&mut self, imp: &Import) -> Result<(), FormatError> {
        self.push_str("import ")?;
        match &imp.kind {
            ImportKind::Plain => {
                self.emit_string_lit(&imp.path)?;
            }
            ImportKind::Alias(name) => {
                self.emit_string_lit(&imp.path)?;
                self.push_str(" as ")?;
                self.push_str(&name.name)?;
            }
            ImportKind::Named(items) => {
                self.emit_named_import_items(items, imp)?;
                self.push_str(" from ")?;
                self.emit_string_lit(&imp.path)?;
            }
        }
        Ok(())
    }

    pub(super) fn emit_decl(&mut self, decl: &Decl) -> Result<(), FormatError> {
        match decl {
            Decl::Function(f) => {
                self.emit_docs(&f.doc)?;
                if f.export {
                    self.push_str("export ")?;
                }
                if f.is_async {
                    self.push_str("async ")?;
                }
                self.push_str("function ")?;
                self.push_str(&f.name.name)?;
                // Closer-owned suffix `>(` (R-M3-8).
                self.emit_generics(&f.generics, f.name.span.end, f.body.span.start, 1)?;
                self.push_str("(")?;
                let paren = find_matching_delim_open(
                    &self.tokens,
                    f.name.span.end,
                    f.body.span.start,
                    crate::token::TokenKind::LParen,
                )
                .unwrap_or(f.name.span.end);
                let close = find_matching_delim_close(
                    &self.tokens,
                    paren,
                    f.body.span.start,
                    crate::token::TokenKind::LParen,
                    crate::token::TokenKind::RParen,
                )
                .unwrap_or(f.body.span.start);
                // Closer-owned suffix `): Return {` or `) {` (R-M3-8).
                let mut suffix_w = 1; // `)`
                if let Some(rt) = &f.return_type {
                    suffix_w += 2 + self.measure_flat_type(rt); // `: `
                }
                suffix_w += 2; // ` {`
                self.emit_params(&f.params, paren.saturating_add(1), close, suffix_w)?;
                self.push_str(")")?;
                if let Some(rt) = &f.return_type {
                    self.push_str(": ")?;
                    self.emit_type(rt)?;
                }
                self.push_str(" ")?;
                // Function bodies are never one-line `{ expr }` (readability).
                self.emit_block_layout(&f.body, true)?;
            }
            Decl::TypeAdt(t) => {
                self.emit_docs(&t.doc)?;
                if t.export {
                    self.push_str("export ")?;
                }
                self.push_str("type ")?;
                self.push_str(&t.name.name)?;
                let after = t.ctors.first().map(|c| c.span.start).unwrap_or(t.span.end);
                // Closer-owned suffix `> =` (R-M3-8).
                self.emit_generics(&t.generics, t.name.span.end, after, 2)?;
                self.push_str(" =")?;
                self.emit_ctors_after_eq(&t.ctors, t.name.span.end)?;
            }
            Decl::TypeAbstract(t) => {
                self.emit_docs(&t.doc)?;
                if t.export {
                    self.push_str("export ")?;
                }
                self.push_str("type ")?;
                self.push_str(&t.name.name)?;
                // Closer-owned suffix `> =` (R-M3-8); space after `=` is separate.
                self.emit_generics(&t.generics, t.name.span.end, t.underlying.span.start, 2)?;
                // R-M2-20: space before `=` after `>` so `>=` is never formed.
                self.push_str(" = ")?;
                self.emit_type(&t.underlying)?;
            }
            Decl::TypeSubset(t) => {
                self.emit_docs(&t.doc)?;
                if t.export {
                    self.push_str("export ")?;
                }
                self.push_str("type ")?;
                self.push_str(&t.name.name)?;
                self.push_str(" = { ")?;
                for (i, c) in t.ctors.iter().enumerate() {
                    if i > 0 {
                        self.push_str(", ")?;
                    }
                    self.push_str(&c.name)?;
                }
                self.push_str(" } of ")?;
                self.emit_type(&t.parent)?;
            }
            Decl::Let(l) => {
                self.emit_docs(&l.doc)?;
                if l.export {
                    self.push_str("export ")?;
                }
                self.push_str("let ")?;
                self.push_str(&l.name.name)?;
                if let Some(a) = &l.annotation {
                    self.push_str(": ")?;
                    // Closer-owned suffix ` = ` after the annotation type (R-M3-8).
                    self.emit_type_with_suffix(a, 3)?;
                }
                self.push_str(" = ")?;
                self.emit_expr(&l.value, ParentCtx::Root)?;
            }
            Decl::Extern(e) => {
                self.emit_docs(&e.doc)?;
                self.push_str("extern ")?;
                self.emit_string_lit(&e.module)?;
                self.push_str(" ")?;
                if e.fns.is_empty() {
                    self.push_str("{}")?;
                } else {
                    self.push_str("{")?;
                    self.indent += 1;
                    for (i, f) in e.fns.iter().enumerate() {
                        if i > 0 {
                            // force_newline without pre-indent so blank trivia
                            // cannot create an indent-only line (R-M3-9).
                            self.force_newline()?;
                        } else {
                            self.force_newline()?;
                        }
                        self.emit_trivia_before(f.span.start)?;
                        self.prepare_indented_line()?;
                        self.emit_docs(&f.doc)?;
                        self.push_str("function ")?;
                        self.push_str(&f.foreign_name.name)?;
                        if let Some(r) = &f.rename {
                            self.push_str(" as ")?;
                            self.push_str(&r.name)?;
                        }
                        let after_name = f
                            .rename
                            .as_ref()
                            .map(|r| r.span.end)
                            .unwrap_or(f.foreign_name.span.end);
                        // Closer-owned suffix `>(` when generics are present (R-M3-8).
                        self.emit_generics(&f.generics, after_name, f.span.end, 1)?;
                        self.push_str("(")?;
                        let paren = find_matching_delim_open(
                            &self.tokens,
                            after_name,
                            f.span.end,
                            crate::token::TokenKind::LParen,
                        )
                        .unwrap_or(after_name);
                        let close = find_matching_delim_close(
                            &self.tokens,
                            paren,
                            f.span.end,
                            crate::token::TokenKind::LParen,
                            crate::token::TokenKind::RParen,
                        )
                        .unwrap_or(f.span.end);
                        // Closer-owned suffix `): Return` for extern members (R-M3-8).
                        // `): ` is three scalars (not two) — undercounting leaves an
                        // 81-scalar member line flat (R-M3-6 / R-M3-8).
                        let suffix_w = 3 + self.measure_flat_type(&f.return_type); // `): `
                        self.emit_params(&f.params, paren.saturating_add(1), close, suffix_w)?;
                        self.push_str("): ")?;
                        self.emit_type(&f.return_type)?;
                        // EOL comments stay on the member signature (R-M3-5/9).
                        self.emit_eol_after(f.span.end)?;
                    }
                    let closer = e.span.end.saturating_sub(1).max(e.span.start);
                    self.emit_pre_closer_trivia(closer)?;
                    self.indent = self.indent.saturating_sub(1);
                    self.force_newline()?;
                    self.emit_indent()?;
                    self.push_str("}")?;
                }
            }
            Decl::Test(t) => {
                self.emit_docs(&t.doc)?;
                if t.is_async {
                    self.push_str("async ")?;
                }
                self.push_str("test ")?;
                self.emit_string_lit(&t.name)?;
                self.push_str(" ")?;
                // Test bodies are never one-line `{ expr }` (same as functions).
                self.emit_block_layout(&t.body, true)?;
            }
        }
        Ok(())
    }

    fn emit_docs(&mut self, docs: &[ast::DocLine]) -> Result<(), FormatError> {
        for d in docs {
            if self.col == 0 && self.indent > 0 {
                self.emit_indent()?;
            }
            self.push_str("///")?;
            // DocLine.text is the raw post-`///` slice (R-M2-19), untrimmed.
            self.push_str(&d.text)?;
            self.ensure_newline()?;
        }
        Ok(())
    }

    fn emit_named_import_items(
        &mut self,
        items: &[ImportItem],
        imp: &Import,
    ) -> Result<(), FormatError> {
        self.push_str("{")?;
        let open = find_spelling_offset(self.file.text(), imp.span.start, imp.path.span.start, "{")
            .unwrap_or(imp.span.start);
        let close = find_spelling_offset(
            self.file.text(),
            open.saturating_add(1),
            imp.path.span.start,
            "}",
        )
        .unwrap_or(imp.path.span.start);
        let after_open = open.saturating_add(1);
        if items.is_empty() {
            self.emit_empty_delimiter_interior(after_open, close)?;
            self.push_str("}")?;
            return Ok(());
        }
        let mut flat_w = 0usize;
        for (i, item) in items.iter().enumerate() {
            if i > 0 {
                flat_w += 2;
            }
            match item {
                ImportItem::Type(n) => flat_w += 5 + n.name.chars().count(),
                ImportItem::Ctor(n) => flat_w += n.name.chars().count(),
            }
        }
        // Closer owns `} from PATH` (R-M3-8); include the suffix in fitting.
        let path_w = max_physical_segment_width(self.file.text(), imp.path.span);
        let suffix_w = 6 + path_w; // ` from ` + path
        // Owner-level interior trivia forces broken layout (R-M3-5/8).
        let force = self.has_trivia_in(after_open, close);
        // `{ ` + body + ` }` + ` from PATH` from current column after `{`.
        let broken = force || self.col + 1 + flat_w + 2 + suffix_w > LINE_BUDGET;
        if !broken {
            self.push_str(" ")?;
            for (i, item) in items.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                self.emit_import_item(item)?;
            }
            self.push_str(" }")?;
            return Ok(());
        }
        self.emit_eol_after(after_open)?;
        self.indent += 1;
        let mut prev_end = after_open;
        for item in items {
            self.force_newline()?;
            let (start, end) = match item {
                ImportItem::Type(n) => {
                    let type_kw = find_spelling_offset_nearest_before(
                        self.file.text(),
                        prev_end,
                        n.span.start,
                        "type",
                    )
                    .unwrap_or(n.span.start);
                    (type_kw, n.span.end)
                }
                ImportItem::Ctor(n) => (n.span.start, n.span.end),
            };
            self.emit_trivia_before(start)?;
            self.prepare_indented_line()?;
            self.emit_import_item_no_leading_from(item, prev_end)?;
            self.emit_trailing_comma_side_aware(end)?;
            prev_end = end;
        }
        self.emit_pre_closer_trivia(close)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str("}")?;
        Ok(())
    }

    fn emit_import_item(&mut self, item: &ImportItem) -> Result<(), FormatError> {
        match item {
            ImportItem::Type(n) => {
                // Prefer the `type` keyword as the leading-trivia anchor so
                // comments between `type` and the name stay in place (R-M3-9).
                let type_kw = find_spelling_offset_nearest_before(
                    self.file.text(),
                    n.span.start.saturating_sub(64).max(0),
                    n.span.start,
                    "type",
                )
                .unwrap_or(n.span.start);
                self.emit_trivia_before(type_kw)?;
                self.push_str("type")?;
                if self.has_trivia_in(type_kw.saturating_add(4), n.span.start) {
                    let indent_before = self.indent;
                    self.emit_trivia_between(
                        type_kw.saturating_add(4),
                        n.span.start,
                        BetweenLayout::AfterOperator,
                    )?;
                    self.push_str(&n.name)?;
                    self.indent = indent_before;
                } else {
                    self.push_str(" ")?;
                    self.push_str(&n.name)?;
                }
            }
            ImportItem::Ctor(n) => {
                self.emit_trivia_before(n.span.start)?;
                self.push_str(&n.name)?;
            }
        }
        Ok(())
    }

    fn emit_import_item_no_leading_from(
        &mut self,
        item: &ImportItem,
        region_start: u32,
    ) -> Result<(), FormatError> {
        match item {
            ImportItem::Type(n) => {
                let type_kw = find_spelling_offset_nearest_before(
                    self.file.text(),
                    region_start,
                    n.span.start,
                    "type",
                )
                .unwrap_or(n.span.start);
                self.push_str("type")?;
                if self.has_trivia_in(type_kw.saturating_add(4), n.span.start) {
                    let indent_before = self.indent;
                    self.emit_trivia_between(
                        type_kw.saturating_add(4),
                        n.span.start,
                        BetweenLayout::AfterOperator,
                    )?;
                    self.push_str(&n.name)?;
                    self.indent = indent_before;
                } else {
                    self.push_str(" ")?;
                    self.push_str(&n.name)?;
                }
            }
            ImportItem::Ctor(n) => {
                self.push_str(&n.name)?;
            }
        }
        Ok(())
    }

    fn emit_generics(
        &mut self,
        generics: &[ast::UpperName],
        from: u32,
        to: u32,
        // Width of the closer-owned suffix after `>` (e.g. `(` or ` =`)
        // that cannot start a new Keep-mode line (R-M3-8).
        closer_suffix_width: usize,
    ) -> Result<(), FormatError> {
        if generics.is_empty() {
            return Ok(());
        }
        let open = find_spelling_offset(self.file.text(), from, to, "<").unwrap_or(from);
        let close = find_spelling_offset(
            self.file.text(),
            generics.last().map(|g| g.span.end).unwrap_or(open),
            to,
            ">",
        )
        .unwrap_or(to);
        // Parser-legal trivia between the declaration name and `<` (R-M3-5/9).
        // Must be emitted before the opener so stable anchors stay on the
        // generic boundary rather than drifting to a later construct.
        // Restore indent after the opener line: boundary EOL temporarily
        // continues one level so `<` is not glued to the comment.
        let indent_before = self.indent;
        self.emit_boundary_trivia_before_delim(from, open)?;
        let after_open = open.saturating_add(1);
        let flat_w: usize = generics
            .iter()
            .map(|g| g.name.chars().count())
            .sum::<usize>()
            + 2 * generics.len().saturating_sub(1);
        // Owner-level interior trivia (leading, mid, pre-closer).
        let force = self.has_trivia_in(after_open, close);
        // Include closer-owned suffix (`>(` / `> =`) in the flat fit (R-M3-8).
        let broken = force || self.col + 1 + flat_w + 1 + closer_suffix_width > LINE_BUDGET;
        self.push_str("<")?;
        if !broken {
            for (i, g) in generics.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                self.push_str(&g.name)?;
            }
            self.push_str(">")?;
            self.indent = indent_before;
            return Ok(());
        }
        self.emit_eol_after(after_open)?;
        self.indent += 1;
        for g in generics {
            self.force_newline()?;
            self.emit_trivia_before(g.span.start)?;
            self.prepare_indented_line()?;
            self.push_str(&g.name)?;
            self.emit_trailing_comma_side_aware(g.span.end)?;
        }
        self.emit_pre_closer_trivia(close)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str(">")?;
        self.indent = indent_before;
        Ok(())
    }

    fn emit_params(
        &mut self,
        params: &[ast::Param],
        list_open: u32,
        list_close: u32,
        // Width of the complete closer-owned suffix after the parameter list
        // interior (e.g. `): Return {` for declarations, `): Return` for
        // extern members). Measured against the line budget (R-M3-6/8).
        closer_suffix_width: usize,
    ) -> Result<(), FormatError> {
        if params.is_empty() {
            return self.emit_empty_delimiter_interior(list_open, list_close);
        }
        let mut flat_w = 0usize;
        for (i, p) in params.iter().enumerate() {
            if i > 0 {
                flat_w += 2;
            }
            flat_w += p.label.name.chars().count() + 2 + self.measure_flat_type(&p.ty);
        }
        // Owner-level interior trivia including pre-closer (R-M3-5/8).
        // Complete rewritable owner includes closer-owned suffix.
        let force = self.has_trivia_in(list_open, list_close);
        let broken = force || self.col + flat_w + closer_suffix_width > LINE_BUDGET;
        if !broken {
            for (i, p) in params.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                self.push_str(&p.label.name)?;
                self.emit_side_aware_colon(p.label.span.end, p.ty.span.start, |me| {
                    me.emit_type(&p.ty)
                })?;
            }
            return Ok(());
        }
        self.emit_eol_after(list_open)?;
        self.indent += 1;
        for p in params {
            self.force_newline()?;
            self.emit_trivia_before(p.label.span.start)?;
            self.prepare_indented_line()?;
            self.push_str(&p.label.name)?;
            self.emit_side_aware_colon(p.label.span.end, p.ty.span.start, |me| {
                me.emit_type(&p.ty)
            })?;
            self.emit_trailing_comma_side_aware(p.span.end)?;
        }
        self.emit_pre_closer_trivia(list_close)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        Ok(())
    }

    /// Side-aware `:` between a label/name and its right-hand side (R-M3-5).
    fn emit_side_aware_colon(
        &mut self,
        left_end: u32,
        right_start: u32,
        emit_rhs: impl FnOnce(&mut Self) -> Result<(), FormatError>,
    ) -> Result<(), FormatError> {
        let colon_off = find_spelling_offset(self.file.text(), left_end, right_start, ":");
        let indent_before = self.indent;
        if let Some(colon) = colon_off {
            let has_before = self.has_trivia_in(left_end, colon);
            let has_after = self.has_trivia_in(colon + 1, right_start);
            if has_before {
                self.emit_trivia_between(left_end, colon, BetweenLayout::BeforeKeyword)?;
                self.force_newline()?;
                self.indent += 1;
                self.emit_indent()?;
                self.push_str(":")?;
                self.indent = indent_before;
            } else {
                self.push_str(":")?;
            }
            if has_after {
                self.emit_trivia_between(colon + 1, right_start, BetweenLayout::AfterColon)?;
                emit_rhs(self)?;
                self.indent = indent_before;
            } else {
                self.push_str(" ")?;
                emit_rhs(self)?;
            }
        } else {
            self.push_str(":")?;
            if self.has_trivia_in(left_end, right_start) {
                self.emit_trivia_between(left_end, right_start, BetweenLayout::AfterColon)?;
                emit_rhs(self)?;
                self.indent = indent_before;
            } else {
                self.push_str(" ")?;
                emit_rhs(self)?;
            }
        }
        Ok(())
    }

    fn emit_ctors_after_eq(&mut self, ctors: &[Ctor], after_name: u32) -> Result<(), FormatError> {
        if ctors.is_empty() {
            return Ok(());
        }
        if ctors.len() == 1 {
            let c = &ctors[0];
            let eq = find_spelling_offset(self.file.text(), after_name, c.span.start, "=")
                .unwrap_or(after_name);
            let after_eq = eq.saturating_add(1);
            let has_mid = self.has_trivia_in(after_eq, c.span.start);
            // A fitting single constructor stays inline; a non-fitting one
            // (including nullary) takes the multi-ctor vertical leading-bar
            // form so the complete declaration respects the line budget
            // (R-M3-8). Nullary retains its disambiguating bar in both forms.
            let force_vertical =
                !has_mid && self.col + self.measure_flat_single_ctor_inline(c) > LINE_BUDGET;
            if force_vertical {
                self.indent += 1;
                self.force_newline()?;
                self.emit_trivia_before(c.span.start)?;
                self.prepare_indented_line()?;
                self.push_str("| ")?;
                self.emit_ctor(c)?;
                self.emit_eol_after(c.span.end)?;
                self.indent = self.indent.saturating_sub(1);
                return Ok(());
            }
            if matches!(c.kind, CtorKind::Nullary) {
                // Disambiguating bar; trivia between `=` and `|` stays put (R-M3-5/8).
                if has_mid {
                    self.emit_trivia_between(after_eq, c.span.start, BetweenLayout::BeforeKeyword)?;
                    if self.col == 0 {
                        self.emit_indent()?;
                    } else if self.mode == EmitMode::Emit && !self.out.ends_with('\n') {
                        self.force_newline()?;
                        self.emit_indent()?;
                    }
                    self.push_str("| ")?;
                } else {
                    self.push_str(" | ")?;
                }
            } else if has_mid {
                self.emit_trivia_between(after_eq, c.span.start, BetweenLayout::BeforeKeyword)?;
                if self.col == 0 {
                    self.emit_indent()?;
                }
            } else {
                self.push_str(" ")?;
            }
            self.emit_ctor(c)?;
            self.emit_eol_after(c.span.end)?;
            return Ok(());
        }
        // Multi-ctor: vertical with leading `|`. No trailing space after `=`.
        self.indent += 1;
        for (i, c) in ctors.iter().enumerate() {
            // force_newline without pre-indent so blank trivia cannot create
            // an indent-only line (R-M3-9).
            self.force_newline()?;
            let _ = i;
            self.emit_trivia_before(c.span.start)?;
            self.prepare_indented_line()?;
            self.push_str("| ")?;
            self.emit_ctor(c)?;
            // Keep EOL comments on the constructor line (e.g. before next `|`).
            self.emit_eol_after(c.span.end)?;
        }
        self.indent = self.indent.saturating_sub(1);
        Ok(())
    }

    fn emit_ctor(&mut self, c: &Ctor) -> Result<(), FormatError> {
        self.push_str(&c.name.name)?;
        match &c.kind {
            CtorKind::Nullary => {}
            CtorKind::Payload(t) => {
                // Payload interiors are Skip-mode (parser); preserve opener-line,
                // leading, and pre-closer trivia with a broken owner when present
                // (R-M3-5/8/9).
                let open = find_matching_delim_open(
                    &self.tokens,
                    c.name.span.end,
                    c.span.end,
                    crate::token::TokenKind::LParen,
                )
                .or_else(|| {
                    find_spelling_offset(self.file.text(), c.name.span.end, c.span.end, "(")
                })
                .unwrap_or(c.name.span.end);
                let close = find_matching_delim_close(
                    &self.tokens,
                    open,
                    c.span.end,
                    crate::token::TokenKind::LParen,
                    crate::token::TokenKind::RParen,
                )
                .unwrap_or(c.span.end.saturating_sub(1).max(open));
                let after_open = open.saturating_add(1);
                self.push_str("(")?;
                let force = self.has_trivia_in(after_open, close);
                if !force {
                    self.emit_type(t)?;
                    self.push_str(")")?;
                    return Ok(());
                }
                self.emit_eol_after(after_open)?;
                self.indent += 1;
                self.force_newline()?;
                self.emit_trivia_before(t.span.start)?;
                self.prepare_indented_line()?;
                self.emit_type(t)?;
                self.emit_eol_after(t.span.end)?;
                self.emit_pre_closer_trivia(close)?;
                self.indent = self.indent.saturating_sub(1);
                self.force_newline()?;
                self.emit_indent()?;
                self.push_str(")")?;
            }
            CtorKind::Shape(fields) => {
                self.push_str("(")?;
                let open = find_matching_delim_open(
                    &self.tokens,
                    c.name.span.end,
                    c.span.end,
                    crate::token::TokenKind::LParen,
                )
                .or_else(|| {
                    find_spelling_offset(self.file.text(), c.name.span.end, c.span.end, "(")
                })
                .unwrap_or(c.name.span.end);
                let close = find_matching_delim_close(
                    &self.tokens,
                    open,
                    c.span.end,
                    crate::token::TokenKind::LParen,
                    crate::token::TokenKind::RParen,
                )
                .unwrap_or(c.span.end.saturating_sub(1).max(open));
                self.emit_ctor_fields(fields, open.saturating_add(1), close)?;
                self.push_str(")")?;
            }
        }
        Ok(())
    }

    fn emit_ctor_fields(
        &mut self,
        fields: &[ast::CtorField],
        list_open: u32,
        list_close: u32,
    ) -> Result<(), FormatError> {
        if fields.is_empty() {
            return self.emit_empty_delimiter_interior(list_open, list_close);
        }
        let mut flat_w = 0usize;
        for (i, f) in fields.iter().enumerate() {
            if i > 0 {
                flat_w += 2;
            }
            if f.private {
                flat_w += "private ".chars().count();
            }
            flat_w += f.name.name.chars().count() + 2 + self.measure_flat_type(&f.ty);
        }
        let force = self.has_trivia_in(list_open, list_close);
        let broken = force || self.col + flat_w + 1 > LINE_BUDGET;
        if !broken {
            for (i, f) in fields.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                if f.private {
                    self.push_str("private ")?;
                }
                self.push_str(&f.name.name)?;
                self.emit_side_aware_colon(f.name.span.end, f.ty.span.start, |me| {
                    me.emit_type(&f.ty)
                })?;
            }
            return Ok(());
        }
        self.emit_eol_after(list_open)?;
        self.indent += 1;
        for f in fields {
            self.force_newline()?;
            self.emit_trivia_before(f.span.start)?;
            self.prepare_indented_line()?;
            if f.private {
                self.push_str("private ")?;
            }
            self.push_str(&f.name.name)?;
            self.emit_side_aware_colon(f.name.span.end, f.ty.span.start, |me| me.emit_type(&f.ty))?;
            self.emit_trailing_comma_side_aware(f.span.end)?;
        }
        self.emit_pre_closer_trivia(list_close)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        Ok(())
    }

    fn emit_type(&mut self, t: &TypeExpr) -> Result<(), FormatError> {
        self.emit_type_with_suffix(t, 0)
    }

    /// Emit a type, including `closer_suffix_width` in comma-list fitting when
    /// the parent owns a Keep-mode suffix after the type's closer (e.g. ` = `
    /// after an annotation's `>`, R-M3-8).
    fn emit_type_with_suffix(
        &mut self,
        t: &TypeExpr,
        closer_suffix_width: usize,
    ) -> Result<(), FormatError> {
        match &t.kind {
            TypeExprKind::Void => {
                self.push_str("void")?;
            }
            TypeExprKind::Named { name, args } => {
                self.push_str(&name.name)?;
                if !args.is_empty() {
                    self.emit_type_args(args, name.span.end, t.span.end, closer_suffix_width)?;
                }
            }
            TypeExprKind::Record(fields) => {
                self.emit_record_type_fields(fields, t.span, closer_suffix_width)?
            }
            TypeExprKind::Function { params, ret } => {
                self.push_str("(")?;
                let open = find_matching_delim_open(
                    &self.tokens,
                    t.span.start,
                    ret.span.start,
                    crate::token::TokenKind::LParen,
                )
                .or_else(|| find_spelling_offset(self.file.text(), t.span.start, t.span.end, "("))
                .unwrap_or(t.span.start);
                // Matching token-depth closer — not the first `)` (nested
                // parameter function types) (R-M3-8).
                let close = find_matching_delim_close(
                    &self.tokens,
                    open,
                    ret.span.start,
                    crate::token::TokenKind::LParen,
                    crate::token::TokenKind::RParen,
                )
                .unwrap_or(ret.span.start);
                // Complete owner includes `) => Return` plus parent-owned
                // suffix (e.g. ` = `) in parameter-list fitting (R-M3-8).
                let ret_w = self.measure_flat_type(ret);
                let suffix_w = 5 + ret_w + closer_suffix_width; // `) => ` + ret + parent
                self.emit_type_list(params, open.saturating_add(1), close, suffix_w)?;
                // Side-aware `)`/`=>` trivia on both sides of the arrow (R-M3-5).
                let indent_before = self.indent;
                self.emit_close_paren_fat_arrow(close, ret.span.start)?;
                self.emit_type(ret)?;
                self.indent = indent_before;
            }
        }
        Ok(())
    }

    fn emit_type_args(
        &mut self,
        args: &[TypeExpr],
        from: u32,
        to: u32,
        closer_suffix_width: usize,
    ) -> Result<(), FormatError> {
        if args.is_empty() {
            return Ok(());
        }
        let open = find_spelling_offset(self.file.text(), from, to, "<").unwrap_or(from);
        let close = find_spelling_offset(
            self.file.text(),
            args.last().map(|a| a.span.end).unwrap_or(open),
            to,
            ">",
        )
        .unwrap_or(to);
        let after_open = open.saturating_add(1);
        let mut flat_w = 0usize;
        for (i, a) in args.iter().enumerate() {
            if i > 0 {
                flat_w += 2;
            }
            flat_w += self.measure_flat_type(a);
        }
        let force = self.has_trivia_in(after_open, close);
        // Include parent-owned closer suffix (`> =`) in the flat fit (R-M3-8).
        let broken = force || self.col + 1 + flat_w + 1 + closer_suffix_width > LINE_BUDGET;
        self.push_str("<")?;
        if !broken {
            for (i, a) in args.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                self.emit_type(a)?;
            }
            self.push_str(">")?;
            return Ok(());
        }
        self.emit_eol_after(after_open)?;
        self.indent += 1;
        for a in args {
            self.force_newline()?;
            self.emit_trivia_before(a.span.start)?;
            self.prepare_indented_line()?;
            self.emit_type(a)?;
            self.emit_trailing_comma_side_aware(a.span.end)?;
        }
        self.emit_pre_closer_trivia(close)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str(">")?;
        Ok(())
    }

    fn emit_type_list(
        &mut self,
        types: &[TypeExpr],
        list_open: u32,
        list_close: u32,
        // Complete closer-owned suffix after the parameter interior, including
        // `)` when present (e.g. `) => Return = ` for function types) (R-M3-8).
        closer_suffix_width: usize,
    ) -> Result<(), FormatError> {
        if types.is_empty() {
            return self.emit_empty_delimiter_interior(list_open, list_close);
        }
        let mut flat_w = 0usize;
        for (i, t) in types.iter().enumerate() {
            if i > 0 {
                flat_w += 2;
            }
            flat_w += self.measure_flat_type(t);
        }
        let force = self.has_trivia_in(list_open, list_close);
        let broken = force || self.col + flat_w + closer_suffix_width > LINE_BUDGET;
        if !broken {
            for (i, t) in types.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                self.emit_type(t)?;
            }
            return Ok(());
        }
        self.emit_eol_after(list_open)?;
        self.indent += 1;
        for t in types {
            self.force_newline()?;
            self.emit_trivia_before(t.span.start)?;
            self.prepare_indented_line()?;
            self.emit_type(t)?;
            self.emit_trailing_comma_side_aware(t.span.end)?;
        }
        self.emit_pre_closer_trivia(list_close)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        Ok(())
    }

    fn emit_record_type_fields(
        &mut self,
        fields: &[ast::TypeFieldExpr],
        span: Span,
        closer_suffix_width: usize,
    ) -> Result<(), FormatError> {
        let after_open = span.start.saturating_add(1);
        let closer = span.end.saturating_sub(1).max(after_open);
        // Empty record types are parser-legal; keep interior trivia between
        // braces (R-M3-5/8).
        if fields.is_empty() {
            if self.has_trivia_in(after_open, closer) {
                self.push_str("{")?;
                self.emit_empty_delimiter_interior(after_open, closer)?;
                self.push_str("}")?;
            } else {
                self.push_str("{}")?;
            }
            return Ok(());
        }
        let list_open = after_open;
        let list_close = closer;
        let mut flat_w = 0usize;
        for (i, f) in fields.iter().enumerate() {
            if i > 0 {
                flat_w += 2;
            }
            flat_w += f.name.name.chars().count() + 2 + self.measure_flat_type(&f.ty);
        }
        // Owner-level: leading, inter-item, colon-side, and pre-closer trivia.
        let force = self.has_trivia_in(list_open, list_close.saturating_add(1));
        // `{ ` + body + ` }` plus parent-owned closer suffix (` = `, R-M3-8).
        let broken = force || self.col + 2 + flat_w + 2 + closer_suffix_width > LINE_BUDGET;
        if !broken {
            self.push_str("{ ")?;
            for (i, f) in fields.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                self.push_str(&f.name.name)?;
                self.emit_side_aware_colon(f.name.span.end, f.ty.span.start, |me| {
                    me.emit_type(&f.ty)
                })?;
            }
            self.push_str(" }")?;
            return Ok(());
        }
        self.push_str("{")?;
        self.emit_eol_after(list_open)?;
        self.indent += 1;
        for f in fields {
            self.force_newline()?;
            self.emit_trivia_before(f.span.start)?;
            self.prepare_indented_line()?;
            self.push_str(&f.name.name)?;
            self.emit_side_aware_colon(f.name.span.end, f.ty.span.start, |me| me.emit_type(&f.ty))?;
            self.emit_trailing_comma_side_aware(f.span.end)?;
        }
        self.emit_pre_closer_trivia(list_close)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str("}")?;
        Ok(())
    }

    fn emit_block(&mut self, block: &Block) -> Result<(), FormatError> {
        self.emit_block_layout(block, false)
    }

    /// Emit a block. When `force_vertical` is true (function/test bodies,
    /// if/else arms), never use the one-line `{ expr }` form — prefer:
    /// ```text
    /// function f(): Int {
    ///   return 1
    /// }
    /// ```
    fn emit_block_layout(
        &mut self,
        block: &Block,
        force_vertical: bool,
    ) -> Result<(), FormatError> {
        if block.items.is_empty() {
            // Required blocks must have an expression; empty only appears in
            // error recovery. Emit `{}` for robustness.
            self.push_str("{}")?;
            return Ok(());
        }
        // One-item comment-free blocks may be flat when they fit (R-M3-8),
        // except function/test bodies and if/else arms (always multi-line).
        // Matches are always vertical owners — never embed in a flat block.
        // Physical-segment fitting: a carrier hard break alone must not force
        // an otherwise-flat one-item block vertical (R-M3-6).
        if !force_vertical && block.items.len() == 1 {
            if let BlockItem::Expr(e) = &block.items[0] {
                // Pure dual-`produce` if may flatten as ternary (R-FMT-COND-ARM).
                let always_vertical = matches!(e.kind, ExprKind::Match { .. })
                    || (matches!(e.kind, ExprKind::If(_))
                        && ast::pure_cond_arm_branches(e).is_none());
                // Interior trivia forces vertical form.
                let has_interior = self.has_trivia_in(block.span.start, block.span.end);
                if !always_vertical && !has_interior {
                    let mut col = self.col.saturating_add(2); // `{ `
                    let exceeds = self.advance_col_for_flat_expr(&mut col, e)
                        || col.saturating_add(2) > LINE_BUDGET; // ` }`
                    if !exceeds {
                        self.push_str("{ ")?;
                        self.emit_expr(e, ParentCtx::Root)?;
                        self.push_str(" }")?;
                        return Ok(());
                    }
                }
            }
        }
        self.push_str("{")?;
        self.indent += 1;
        for (i, item) in block.items.iter().enumerate() {
            // R-FMT-EXIT-BLANK: blank above bare return/produce/panic only when
            // more than one statement sits above it in the same contiguous run
            // (no intervening early-exit-if blank). Layout owns this blank —
            // source blank lines before the exit are dropped (see emit path).
            if ast::should_blank_before_exit_stmt(&block.items, i) {
                self.emit_blank()?;
            }
            self.force_newline()?;
            match item {
                BlockItem::Let(l) => {
                    // Leading trivia before indent so comments do not create
                    // an extra blank (R-M3-5 / R-M3-9).
                    self.emit_trivia_before(l.span.start)?;
                    self.prepare_indented_line()?;
                    self.push_str("let ")?;
                    // Complete parent-owned suffix after a record/ctor pattern
                    // closer participates in the flat fit (R-M3-6/8): ` = value`
                    // or `: Ann = value`.
                    let prev_suffix = self.parent_owned_suffix;
                    let value_w = self.measure_flat_expr(&l.value);
                    let lhs_suffix = if let Some(a) = &l.annotation {
                        2 + self.measure_flat_type(a) + 3 + value_w // `: ` + ann + ` = ` + value
                    } else {
                        3 + value_w // ` = ` + value
                    };
                    self.parent_owned_suffix = prev_suffix.saturating_add(lhs_suffix);
                    self.emit_let_lhs(&l.lhs)?;
                    self.parent_owned_suffix = prev_suffix;
                    if let Some(a) = &l.annotation {
                        self.push_str(": ")?;
                        // Closer-owned suffix ` = ` after the annotation type (R-M3-8).
                        self.emit_type_with_suffix(a, 3)?;
                    }
                    self.push_str(" = ")?;
                    self.emit_expr(&l.value, ParentCtx::Root)?;
                    self.emit_eol_after(l.span.end)?;
                }
                BlockItem::Expr(e) => {
                    // Bare exit spacing is layout-owned (R-FMT-EXIT-BLANK). Skip
                    // source blank lines so a previous over-eager invent (or
                    // hand blank) does not stick when the rule says tight.
                    if ast::is_exit_stmt_expr(e) {
                        self.skip_blank_trivia_until(e.span.start);
                    }
                    self.emit_trivia_before(e.span.start)?;
                    self.prepare_indented_line()?;
                    // R-FMT-RESULT-TRY: `return match Result { Ok(x)=>…, Err(e)=>Err(e) }`
                    // → `let x = try …` + Ok-arm statements.
                    if let Some(items) = ast::expand_return_result_try(e) {
                        self.emit_expanded_block_items(&items)?;
                        self.emit_eol_after(e.span.end)?;
                        continue;
                    }
                    // R-FMT-EARLY-RETURN: statement-position `if` / `produce if`
                    // where both arms always exit → drop outer `produce` and
                    // `else`, sequence else body after.
                    if let Some(if_e) = ast::early_return_stmt_if(e) {
                        self.emit_produce_if_early_return_prefix(e, if_e)?;
                        self.emit_if_early_return(if_e)?;
                        self.emit_eol_after(e.span.end)?;
                        // Flattened else body already has internal blanks; no
                        // extra sibling blank for the whole expanded item.
                        continue;
                    }
                    // Non-first-item unary `-` needs a synthesized group so
                    // §2.4 does not continue the previous expression (R-M3-9).
                    // When the source already retains a group named by trivia,
                    // emit that single pair only — never stack synthesize on
                    // top of retain (R-M3-9 / DECISIONS non-first unary `-`).
                    if i > 0
                        && matches!(
                            e.kind,
                            ExprKind::Unary {
                                op: UnaryOp::Neg,
                                ..
                            }
                        )
                        && !self.should_retain_group(e)
                    {
                        self.push_str("(")?;
                        self.emit_expr(e, ParentCtx::Root)?;
                        self.push_str(")")?;
                    } else {
                        self.emit_expr(e, ParentCtx::Root)?;
                    }
                    self.emit_eol_after(e.span.end)?;
                }
            }
            // After early-exit incomplete `if` (then exits; false falls
            // through), blank line before the next sibling statement.
            if i + 1 < block.items.len() && ast::block_item_is_early_exit_incomplete_if(item) {
                self.emit_blank()?;
            }
        }
        // Pre-closer own-line trivia stays inside the block (R-M3-5/9).
        let closer = block.span.end.saturating_sub(1).max(block.span.start);
        self.emit_pre_closer_trivia(closer)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str("}")?;
        Ok(())
    }

    /// Ensure the cursor is on a fresh line at the current indent, idempotently.
    fn prepare_indented_line(&mut self) -> Result<(), FormatError> {
        if self.col == 0 {
            self.emit_indent()?;
        } else if self.line_is_only_indent() {
            // Already sitting on a correctly indented empty content line.
        } else {
            self.force_newline()?;
            self.emit_indent()?;
        }
        Ok(())
    }

    fn emit_let_lhs(&mut self, lhs: &LetLhs) -> Result<(), FormatError> {
        match lhs {
            LetLhs::Name(n) => self.push_str(&n.name)?,
            LetLhs::Record(r) => self.emit_record_pattern(r)?,
            LetLhs::Ctor(c) => self.emit_ctor_pattern(c)?,
        }
        Ok(())
    }

    /// Expression emission with parent context for parenthesization (R-M3-9/14).
    fn emit_expr(&mut self, expr: &Expr, parent: ParentCtx) -> Result<(), FormatError> {
        let prec_paren = paren_needed(expr, parent);
        // Retained owned layers outer-first. The first retained layer is the
        // primary source group for layout even when an unretained outer peel
        // sits outside it (R-M3-9 nested occurrence identity).
        let retained_layers = self.retained_owned_groups(expr);
        let retain_source_group = !prec_paren && !retained_layers.is_empty();
        let needs_paren = prec_paren || retain_source_group;
        let primary_group = retained_layers.first().copied();
        let nested_groups: Vec<(u32, u32)> = retained_layers.iter().skip(1).copied().collect();
        let mut retained_indent_bump = false;
        if needs_paren {
            self.push_str("(")?;
            if retain_source_group {
                // Groups with interior trivia are broken: opener own-line,
                // body at +1 indent, own-line closer (R-M3-9).
                let (gs, ge) = primary_group.expect("retain_source_group implies primary");
                let inner_start = nested_groups
                    .first()
                    .map(|(s, _)| *s)
                    .unwrap_or_else(|| self.group_inner_start(expr));
                let inner_end = nested_groups
                    .first()
                    .map(|(_, e)| *e)
                    .unwrap_or_else(|| self.group_inner_end(expr));
                let has_lead = self.has_trivia_in(gs.saturating_add(1), inner_start);
                let has_trail = self.has_trivia_in(inner_end, ge);
                if has_lead || has_trail {
                    self.indent += 1;
                    retained_indent_bump = true;
                    if has_lead {
                        self.emit_trivia_between(
                            gs.saturating_add(1),
                            inner_start,
                            BetweenLayout::BeforeKeyword,
                        )?;
                    }
                    if self.col == 0 {
                        self.emit_indent()?;
                    } else {
                        self.force_newline()?;
                        self.emit_indent()?;
                    }
                }
            }
        }
        // Nested retained groups (independent occurrence identity, R-M3-9).
        for &(ns, _ne) in &nested_groups {
            self.push_str("(")?;
            let next_start = nested_groups
                .iter()
                .map(|(s, _)| *s)
                .filter(|s| *s > ns)
                .min()
                .unwrap_or_else(|| self.group_inner_start(expr));
            if self.has_trivia_in(ns.saturating_add(1), next_start) {
                self.emit_trivia_between(
                    ns.saturating_add(1),
                    next_start,
                    BetweenLayout::BeforeKeyword,
                )?;
                if self.col == 0 {
                    self.emit_indent()?;
                }
            }
        }
        match &expr.kind {
            ExprKind::Int(_) | ExprKind::Float(_) | ExprKind::Str(_) => {
                self.emit_raw_literal(expr)?;
            }
            ExprKind::Bool(b) => self.push_str(if *b { "true" } else { "false" })?,
            ExprKind::Void => self.push_str("void")?,
            ExprKind::Var(n) | ExprKind::CtorName(n) => self.push_str(n)?,
            ExprKind::Template(t) => self.emit_template(t)?,
            ExprKind::Field { base, name } => {
                let indent_before = self.indent;
                self.emit_expr(base, ParentCtx::Postfix)?;
                self.emit_postfix_op_with_trivia(base.span.end, name.span.start, ".")?;
                self.push_str(&name.name)?;
                self.indent = indent_before;
            }
            ExprKind::OptField { base, name } => {
                let indent_before = self.indent;
                self.emit_expr(base, ParentCtx::Postfix)?;
                self.emit_postfix_op_with_trivia(base.span.end, name.span.start, "?.")?;
                self.push_str(&name.name)?;
                self.indent = indent_before;
            }
            ExprKind::Index { base, index } => {
                let indent_before = self.indent;
                self.emit_expr(base, ParentCtx::Postfix)?;
                self.push_str("[")?;
                self.emit_expr(index, ParentCtx::Root)?;
                self.push_str("]")?;
                self.indent = indent_before;
            }
            ExprKind::List(els) => self.emit_expr_list(els, expr.span)?,
            ExprKind::Record(items) => self.emit_record_lit(items, expr.span)?,
            ExprKind::DictLit(entries) => self.emit_dict_lit(entries, expr.span)?,
            ExprKind::Call { callee, args } => {
                // R-JSX: re-emit `ui.el` / `ui.frag` / `ui.text` as surface JSX
                // so format preserves XML-style sugar (AST stays desugared).
                if self.try_emit_jsx(expr)? {
                    // emitted
                } else if self.try_emit_dict_from_as_lit(expr)? {
                    // R-FMT-DICT-FROM: `dict.from(entries: [Entry…])` → `{ … }`
                } else if self.try_emit_unary_call_chain_as_pipe(expr, parent, needs_paren)? {
                    // R-FMT-PIPE-CHAIN: nested unary labeled calls → `|>`
                } else {
                    let indent_before = self.indent;
                    self.emit_expr(callee, ParentCtx::Postfix)?;
                    // Opener is the actual `(` token (R-M3-5 EOL ownership), not
                    // `callee.span.end` which still includes the gap before `(`.
                    // Matching token-depth closer — erased outer groups widen
                    // `expr.span` and must not own the call's argument list (R-M3-5/9).
                    let paren = find_matching_delim_open(
                        &self.tokens,
                        callee.span.end,
                        expr.span.end,
                        crate::token::TokenKind::LParen,
                    )
                    .or_else(|| {
                        find_spelling_offset(self.file.text(), callee.span.end, expr.span.end, "(")
                    })
                    .unwrap_or(callee.span.end);
                    let list_close = find_matching_delim_close(
                        &self.tokens,
                        paren,
                        expr.span.end,
                        crate::token::TokenKind::LParen,
                        crate::token::TokenKind::RParen,
                    )
                    .unwrap_or(expr.span.end.saturating_sub(1).max(paren.saturating_add(1)));
                    // Parser-legal trivia between callee and `(` (Skip postfix).
                    self.emit_boundary_trivia_before_delim(callee.span.end, paren)?;
                    self.push_str("(")?;
                    let list_open = paren.saturating_add(1);
                    // Propagation appends `?`; parent-owned commas append after
                    // the closer — both participate in the flat fit (R-M3-6/8).
                    let closer_suffix = self.parent_owned_suffix
                        + match parent {
                            ParentCtx::PropagateInner => 1,
                            _ => 0,
                        };
                    self.emit_args(args, list_open, list_close, closer_suffix)?;
                    self.push_str(")")?;
                    self.indent = indent_before;
                }
            }
            ExprKind::Lambda { params, body } => {
                self.push_str("(")?;
                // Erased outer groups widen `expr.span`; skip their openers so
                // the parameter-list `(` is found (R-M3-9 leading group trivia).
                let layers = expr_owned_group_layers(expr, self.group_index);
                let from = layers
                    .last()
                    .map(|(s, _)| s.saturating_add(1))
                    .unwrap_or(expr.span.start);
                let paren = find_matching_delim_open(
                    &self.tokens,
                    from,
                    body.span.start,
                    crate::token::TokenKind::LParen,
                )
                .or_else(|| find_spelling_offset(self.file.text(), from, body.span.start, "("))
                .unwrap_or(from);
                let close = find_matching_delim_close(
                    &self.tokens,
                    paren,
                    body.span.start,
                    crate::token::TokenKind::LParen,
                    crate::token::TokenKind::RParen,
                )
                .unwrap_or(body.span.start);
                // Parameter-list fit includes `) => body` with carrier-aware
                // body width (R-M3-6/8): multiline templates reset column and
                // must not force a broken parameter list by max-segment add.
                let clarity = if matches!(body.kind, ExprKind::Record(_)) {
                    2
                } else {
                    0
                };
                self.emit_lambda_params(params, paren.saturating_add(1), close, body, clarity)?;
                // Side-aware `)`/`=>` trivia on both sides of the arrow (R-M3-5).
                let indent_before = self.indent;
                self.emit_close_paren_fat_arrow(close, body.span.start)?;
                // Record-bodied lambda clarity group: exactly one pair that
                // aliases the record-body boundary (R-M3-9 / ono-spec §6.4).
                if matches!(body.kind, ExprKind::Record(_)) {
                    self.emit_record_lambda_clarity_body(body)?;
                } else {
                    self.emit_expr(body, ParentCtx::LambdaBody)?;
                }
                self.indent = indent_before;
            }
            ExprKind::Block(b) => self.emit_block(b)?,
            ExprKind::If(i) => {
                // R-FMT-COND-ARM: expression-position pure dual-`produce` if/else
                // (`let x = if … else …`, `return if …`) → ternary when it fits.
                // Statement-position early-return flatten is handled separately
                // before `emit_expr` and is not rewritten here.
                if self.try_emit_pure_cond_as_ternary(expr)? {
                    // emitted
                } else {
                    self.emit_if(i)?;
                }
            }
            ExprKind::Ternary {
                cond,
                then_branch,
                else_branch,
            } => {
                // `cond ? then : else` — spaces around `?` and `:` (R-TERNARY).
                self.emit_expr(cond, ParentCtx::Root)?;
                self.push_str(" ? ")?;
                self.emit_expr(then_branch, ParentCtx::Root)?;
                self.push_str(" : ")?;
                self.emit_expr(else_branch, ParentCtx::Root)?;
            }
            ExprKind::Match {
                scrutinee,
                arms,
                style,
            } => {
                // Scrutinee boundary is parser Skip-legal for comments after
                // `match` and before the body (R-M3-5).
                self.push_str("match")?;
                let match_end = {
                    let text = self.file.text();
                    // `match` keyword ends at expr.span.start + 5 when the
                    // match expression owns its keyword; use token spelling.
                    find_spelling_offset(text, expr.span.start, scrutinee.span.start, "match")
                        .map(|o| o + 5)
                        .unwrap_or(expr.span.start.saturating_add(5))
                };
                if self.has_unconsumed_trivia_in(match_end, scrutinee.span.start) {
                    let indent_before = self.indent;
                    let emitted_eol = self.emit_eol_after(match_end)?;
                    if self.has_unconsumed_trivia_in(match_end, scrutinee.span.start) {
                        self.emit_trivia_before(scrutinee.span.start)?;
                    }
                    // EOL after `match` must not glue the scrutinee to the
                    // comment payload (R-M3-5).
                    if emitted_eol && self.col > 0 {
                        self.force_newline()?;
                    }
                    if self.col == 0 {
                        self.indent = indent_before + 1;
                        self.emit_indent()?;
                    }
                    self.emit_expr(scrutinee, ParentCtx::Root)?;
                    self.indent = indent_before;
                } else {
                    self.push_str(" ")?;
                    self.emit_expr(scrutinee, ParentCtx::Root)?;
                }
                match style {
                    MatchStyle::Bars => {
                        // R-MATCH-BARS: bar form is **single-line only**.
                        // When it cannot fit flat, rewrite as braced match
                        // (no multi-line `| arm` layout).
                        self.emit_bar_match_arms(scrutinee, arms)?;
                    }
                    MatchStyle::Braced => {
                        // Prefer single-line bar form when arms are flat and fit
                        // (same rule as bars → braces over budget, reversed).
                        if self.try_emit_braced_match_as_bars(scrutinee, arms)? {
                            // emitted as ` | arm | arm …`
                        } else {
                        // Trivia between scrutinee and `{` stays before the body.
                        let brace = find_spelling_offset(
                            self.file.text(),
                            scrutinee.span.end,
                            arms.first().map(|a| a.span.start).unwrap_or(expr.span.end),
                            "{",
                        )
                        .unwrap_or(scrutinee.span.end);
                        if self.has_unconsumed_trivia_in(scrutinee.span.end, brace) {
                            let emitted_eol = self.emit_eol_after(scrutinee.span.end)?;
                            self.emit_trivia_between(
                                scrutinee.span.end,
                                brace,
                                BetweenLayout::BeforeKeyword,
                            )?;
                            if emitted_eol || self.col > 0 {
                                self.force_newline()?;
                                self.emit_indent()?;
                            }
                            self.push_str("{")?;
                        } else {
                            self.push_str(" {")?;
                        }
                        self.indent += 1;
                        for arm in arms {
                            self.force_newline()?;
                            self.emit_trivia_before(arm.span.start)?;
                            self.prepare_indented_line()?;
                            self.emit_match_arm(arm)?;
                            self.emit_trailing_comma_side_aware(arm.span.end)?;
                        }
                        // Provenance-matched brace closer — erased outer groups widen
                        // `expr.span` through `)`, so `span.end - 1` is the outer `)`
                        // and would pull post-`}` comments inside the match (R-M3-5/9).
                        let brace = find_matching_delim_open(
                            &self.tokens,
                            scrutinee.span.end,
                            expr.span.end,
                            crate::token::TokenKind::LBrace,
                        )
                        .or_else(|| {
                            find_spelling_offset(
                                self.file.text(),
                                scrutinee.span.end,
                                expr.span.end,
                                "{",
                            )
                        })
                        .unwrap_or(scrutinee.span.end);
                        let closer = find_matching_delim_close(
                            &self.tokens,
                            brace,
                            expr.span.end,
                            crate::token::TokenKind::LBrace,
                            crate::token::TokenKind::RBrace,
                        )
                        .unwrap_or(
                            arms.last()
                                .map(|a| a.span.end)
                                .unwrap_or(scrutinee.span.end),
                        );
                        self.emit_pre_closer_trivia(closer)?;
                        self.indent = self.indent.saturating_sub(1);
                        self.force_newline()?;
                        self.emit_indent()?;
                        self.push_str("}")?;
                        } // else: vertical braces
                    }
                }
            }
            ExprKind::Binary { op, lhs, rhs } => {
                self.emit_expr(lhs, ParentCtx::BinLeft(*op))?;
                let indent_before = self.indent;
                self.emit_infix_op_with_trivia(
                    lhs.span.end,
                    rhs.span.start,
                    operator::binary_spelling(*op),
                )?;
                self.emit_expr(rhs, ParentCtx::BinRight(*op))?;
                self.indent = indent_before;
            }
            ExprKind::Unary { op, operand } => {
                let spelling = match op {
                    UnaryOp::Not => "!",
                    UnaryOp::Neg => "-",
                };
                // Prefix stays left of any boundary trivia (R-M3-5).
                self.push_str(spelling)?;
                let op_end = find_spelling_offset(
                    self.file.text(),
                    expr.span.start,
                    operand.span.start,
                    spelling,
                )
                .map(|o| o + spelling.len() as u32)
                .unwrap_or(operand.span.start);
                if self.has_trivia_in(op_end, operand.span.start) {
                    let indent_before = self.indent;
                    self.emit_trivia_between(
                        op_end,
                        operand.span.start,
                        BetweenLayout::AfterOperator,
                    )?;
                    self.emit_expr(operand, ParentCtx::UnaryOperand)?;
                    self.indent = indent_before;
                } else {
                    self.emit_expr(operand, ParentCtx::UnaryOperand)?;
                }
            }
            ExprKind::Pipe { op, subject, stage } => {
                // Already-open unbreakable closers (`needs_paren` and nested
                // retained groups) are written before fitting but closed only
                // after the pipeline — count every closer plus parent-owned
                // suffix and a propagation `?` (R-M3-6/8).
                let enclosing_suffix = self.parent_owned_suffix
                    + usize::from(needs_paren)
                    + nested_groups.len()
                    + match parent {
                        ParentCtx::PropagateInner => 1,
                        _ => 0,
                    };
                self.emit_pipeline(*op, subject, stage, enclosing_suffix)?;
            }
            ExprKind::Propagate(inner) => {
                // R-TRY: prefix `try e` (same emit shape as `await`).
                self.push_str("try")?;
                self.emit_keyword_operand_gap(expr.span.start, inner, ParentCtx::PropagateInner)?;
            }
            ExprKind::Await(inner) => {
                self.push_str("await")?;
                self.emit_keyword_operand_gap(expr.span.start, inner, ParentCtx::UnaryOperand)?;
            }
            ExprKind::Return(inner) => {
                self.push_str("return")?;
                // R-M2-25: full lowest-precedence operand; no forced parens.
                self.emit_keyword_operand_gap(expr.span.start, inner, ParentCtx::Root)?;
            }
            ExprKind::Produce(inner) => {
                self.push_str("produce")?;
                self.emit_keyword_operand_gap(expr.span.start, inner, ParentCtx::Root)?;
            }
            ExprKind::Panic(inner) => {
                self.push_str("panic")?;
                self.emit_paren_operand("panic", expr, inner)?;
            }

            ExprKind::Inspect(inner) => {
                self.push_str("inspect")?;
                self.emit_paren_operand("inspect", expr, inner)?;
            }
        }
        // Close nested retained groups innermost-first so exterior trivia of
        // an inner group (e.g. `// c` after `(1)`) lands before the outer closer.
        for &(ns, ne) in nested_groups.iter().rev() {
            let core_end = self.group_inner_end(expr);
            if self.has_trivia_in(core_end, ne) {
                let emitted_eol = self.emit_eol_after(core_end)?;
                self.emit_trivia_between(
                    core_end,
                    ne.saturating_sub(1).max(core_end),
                    BetweenLayout::BeforeKeyword,
                )?;
                // Retained closer must begin on a legal continuation line after
                // an EOL comment — never on the `//` line (R-M3-9).
                if emitted_eol || self.col > 0 {
                    self.force_newline()?;
                    self.emit_indent()?;
                }
            }
            let _ = ns;
            self.push_str(")")?;
        }
        if needs_paren {
            // Trail after the innermost nested closer (or core if none).
            // Emit for both retained source groups and precedence-synthesized
            // parens: a pipeline's final-stage EOL is parent-owned and must land
            // before `)`, never on the `//` line (R-M3-5/9).
            let primary_end = primary_group.map(|(_, e)| e).unwrap_or(expr.span.end);
            let inner_end = nested_groups
                .first()
                .map(|&(_s, e)| e)
                .unwrap_or_else(|| self.group_inner_end(expr));
            let has_trail = self.has_trivia_in(inner_end, primary_end);
            if has_trail {
                let emitted_eol = self.emit_eol_after(inner_end)?;
                // Own-line trailing interior trivia before closer.
                self.emit_trivia_between(
                    inner_end,
                    primary_end.saturating_sub(1),
                    BetweenLayout::BeforeKeyword,
                )?;
                if emitted_eol && self.col > 0 {
                    self.force_newline()?;
                }
            }
            if retain_source_group {
                if retained_indent_bump {
                    if self.col > 0 {
                        self.force_newline()?;
                    }
                    self.indent = self.indent.saturating_sub(1);
                    self.emit_indent()?;
                } else if self.col > 0 && has_trail {
                    // Flat retained group with trailing EOL: closer on next line.
                    self.force_newline()?;
                    self.emit_indent()?;
                }
            } else if has_trail && self.col > 0 {
                // Precedence group with trailing EOL: closer on a legal line.
                self.force_newline()?;
                self.emit_indent()?;
            }
            self.push_str(")")?;
        }
        Ok(())
    }

    /// Trivia between a keyword (`await`/`return`) and its operand.
    fn emit_keyword_operand_gap(
        &mut self,
        kw_start: u32,
        inner: &Expr,
        operand_ctx: ParentCtx,
    ) -> Result<(), FormatError> {
        let kw_end = {
            // Keyword ends before the operand; locate non-ws after keyword.
            let text = self.file.text();
            let mut i = kw_start as usize;
            while i < text.len() && text.as_bytes()[i].is_ascii_alphabetic() {
                i += 1;
            }
            i as u32
        };
        if self.has_trivia_in(kw_end, inner.span.start) {
            let indent_before = self.indent;
            // EOL after the keyword keeps the keyword on its line; operand on
            // a continuation line (R-M3-5).
            let emitted_eol = self.emit_eol_after(kw_end)?;
            if self.trivia_i < self.trivia.len() {
                let t = &self.trivia[self.trivia_i];
                if t.span.start < inner.span.start && t.span.start >= kw_end {
                    self.emit_trivia_between(
                        kw_end,
                        inner.span.start,
                        BetweenLayout::AfterOperator,
                    )?;
                }
            }
            if emitted_eol && self.col > 0 {
                self.force_newline()?;
                self.indent = indent_before + 1;
                self.emit_indent()?;
            } else if self.col == 0 {
                self.indent = indent_before + 1;
                self.emit_indent()?;
            } else if !emitted_eol {
                // Own-line only path already indented; ensure a space if still
                // mid-line without trivia emission. Measure and Emit must
                // produce identical byte counts (R-M3-13 capacity).
                let need_space = self.col > 0
                    && (self.mode == EmitMode::Measure
                        || (self.mode == EmitMode::Emit && !self.out.ends_with(' ')));
                if need_space {
                    self.push_str(" ")?;
                }
            }
            self.emit_expr(inner, operand_ctx)?;
            self.indent = indent_before;
        } else {
            self.push_str(" ")?;
            self.emit_expr(inner, operand_ctx)?;
        }
        Ok(())
    }

    /// `panic(…)` / `inspect(…)` with interior trivia (R-M3-5).
    fn emit_paren_operand(
        &mut self,
        form: &str,
        expr: &Expr,
        inner: &Expr,
    ) -> Result<(), FormatError> {
        // Erased outer groups widen `expr.span`; locate the form keyword then
        // its own `(` so leading group trivia is not claimed as operand trivia.
        let kw = find_spelling_offset(self.file.text(), expr.span.start, inner.span.start, form)
            .unwrap_or(expr.span.start);
        let after_kw = kw.saturating_add(form.len() as u32);
        let paren = find_matching_delim_open(
            &self.tokens,
            after_kw,
            expr.span.end,
            crate::token::TokenKind::LParen,
        )
        .or_else(|| find_spelling_offset(self.file.text(), after_kw, inner.span.start, "("))
        .unwrap_or(inner.span.start.saturating_sub(1));
        self.push_str("(")?;
        let list_open = paren.saturating_add(1);
        let list_close = find_matching_delim_close(
            &self.tokens,
            paren,
            expr.span.end,
            crate::token::TokenKind::LParen,
            crate::token::TokenKind::RParen,
        )
        .unwrap_or(expr.span.end.saturating_sub(1).max(list_open));
        let force = self.has_trivia_in(list_open, list_close);
        if force {
            let indent_before = self.indent;
            self.emit_eol_after(list_open)?;
            self.indent = indent_before + 1;
            self.force_newline()?;
            self.emit_trivia_before(inner.span.start)?;
            self.prepare_indented_line()?;
            self.emit_expr(inner, ParentCtx::Root)?;
            let emitted_eol = self.emit_eol_after(inner.span.end)?;
            self.emit_pre_closer_trivia(list_close)?;
            // Closer never shares an EOL-comment line (R-M3-9).
            if emitted_eol || self.col > 0 {
                self.force_newline()?;
            }
            self.indent = indent_before;
            self.emit_indent()?;
        } else {
            self.emit_expr(inner, ParentCtx::Root)?;
        }
        self.push_str(")")?;
        Ok(())
    }

    /// Emit `)` then ` => ` with side-aware trivia on both sides of the arrow
    /// (R-M3-5). Parser-legal comments before `=>` stay on the arrow's left;
    /// comments after `=>` stay on its right before the body/return type. Flat
    /// form is `) => `; trivia forces a continuation line for the arrow or
    /// right operand without moving the token across the comment.
    fn emit_close_paren_fat_arrow(
        &mut self,
        close: u32,
        right_start: u32,
    ) -> Result<(), FormatError> {
        self.push_str(")")?;
        let after_paren = close.saturating_add(1);
        // Reuse the shared infix path so after-arrow trivia is not dropped
        // while an enclosing Skip mode still permits it (R-M3-5).
        self.emit_infix_op_with_trivia(after_paren, right_start, "=>")
    }

    /// Parser-legal trivia between a primary and a following delimiter (call
    /// `(` after callee, etc.). EOL comments force a continuation line so the
    /// delimiter is not commented out (R-M3-5).
    fn emit_boundary_trivia_before_delim(
        &mut self,
        from: u32,
        delim: u32,
    ) -> Result<(), FormatError> {
        if !self.has_unconsumed_trivia_in(from, delim) {
            return Ok(());
        }
        let indent_before = self.indent;
        // Prefer EOL attachment to the left construct.
        let emitted_eol = self.emit_eol_after(from)?;
        // Consume any remaining own-line trivia in the gap (do not use
        // has_trivia_in after consume — that ignores trivia_i).
        while self.trivia_i < self.trivia.len() {
            let t = &self.trivia[self.trivia_i];
            if t.span.start >= delim || t.span.start < from {
                break;
            }
            match t.kind {
                TriviaKind::BlankLine => {
                    self.emit_blank()?;
                    self.trivia_i += 1;
                }
                TriviaKind::Comment | TriviaKind::DocComment => {
                    self.emit_one_trivia_own_line()?;
                }
            }
        }
        // Delimiter must begin on a legal continuation line after EOL comment.
        if emitted_eol {
            if self.col > 0 {
                self.force_newline()?;
            }
            self.indent = indent_before + 1;
            self.emit_indent()?;
        }
        Ok(())
    }

    /// Like `has_trivia_in` but only considers not-yet-consumed trivia entries.
    fn has_unconsumed_trivia_in(&self, from: u32, to: u32) -> bool {
        let mut i = self.trivia_i;
        while i < self.trivia.len() {
            let t = &self.trivia[i];
            if t.span.start >= to {
                break;
            }
            if t.span.start >= from && t.span.start < to {
                return true;
            }
            i += 1;
        }
        false
    }

    /// Whether any owned erased-group layer of this expression must be retained
    /// because trivia names a boundary or Skip context is required (R-M3-9).
    fn should_retain_group(&self, expr: &Expr) -> bool {
        !self.retained_owned_groups(expr).is_empty()
    }

    fn should_retain_group_span(&self, start: u32, end: u32) -> bool {
        if end <= start || !self.group_index.contains((start, end)) {
            return false;
        }
        // Immediately exterior trivia naming the opener or closer (R-M3-9).
        if self.has_immediately_exterior_trivia(start, end) {
            return true;
        }
        // Group-owned interior comment/doc only: delimiter depth 1 relative
        // to this group's opener. Trivia nested inside a deeper `()` / `[]` /
        // `{}` is owned by that Skip provider and must not retain an outer
        // redundant group (R-M3-9 / descendant-trivia rule).
        if self.has_group_owned_interior_trivia(start, end) {
            return true;
        }
        false
    }

    /// Comment/doc trivia in `(start, end)` whose delimiter depth is exactly
    /// one — the group's own Skip shell, not a nested call/list/record/group.
    fn has_group_owned_interior_trivia(&self, start: u32, end: u32) -> bool {
        let interior_end = end.saturating_sub(1);
        if start.saturating_add(1) >= interior_end || self.trivia.is_empty() {
            return false;
        }
        let i = self.trivia.partition_point(|t| t.span.start <= start);
        for t in &self.trivia[i..] {
            if t.span.start >= interior_end {
                break;
            }
            if t.span.start <= start {
                continue;
            }
            // BlankLine is interior Skip-context evidence: a retained group is
            // required to keep the anchored newline (R-M3-9).
            if !matches!(
                t.kind,
                TriviaKind::Comment | TriviaKind::DocComment | TriviaKind::BlankLine
            ) {
                continue;
            }
            if self.delimiter_depth_at(start, t.span.start) == 1 {
                return true;
            }
        }
        false
    }

    /// `()` / `[]` / `{}` depth at `pos` after walking tokens from `group_open`
    /// (the group's `(`). Depth 1 is the group's own shell.
    fn delimiter_depth_at(&self, group_open: u32, pos: u32) -> i32 {
        let start_i = self.tokens.partition_point(|t| t.span.start < group_open);
        let mut depth = 0i32;
        for t in &self.tokens[start_i..] {
            if t.span.start >= pos {
                break;
            }
            match t.kind {
                crate::token::TokenKind::LParen
                | crate::token::TokenKind::LBracket
                | crate::token::TokenKind::LBrace => depth += 1,
                crate::token::TokenKind::RParen
                | crate::token::TokenKind::RBracket
                | crate::token::TokenKind::RBrace => depth -= 1,
                _ => {}
            }
        }
        depth
    }

    /// Retained erased-group layers of **this** expression node only,
    /// outer-first. Ownership is path-local: groups inside child expression
    /// spans are excluded so each occurrence has exactly one owner (R-M3-9).
    fn retained_owned_groups(&self, expr: &Expr) -> Vec<(u32, u32)> {
        expr_owned_group_layers(expr, self.group_index)
            .into_iter()
            .filter(|&(s, e)| self.should_retain_group_span(s, e))
            .collect()
    }

    /// Exactly one clarity parenthesis pair around a record-bodied lambda
    /// (ono-spec §6.4 / R-M3-9). Never nests a second *synthesized* group.
    /// Independently trivia-owned nested source groups are retained as
    /// separate pairs (R-M3-9 nested group identity).
    fn emit_record_lambda_clarity_body(&mut self, body: &Expr) -> Result<(), FormatError> {
        let ExprKind::Record(items) = &body.kind else {
            return self.emit_expr(body, ParentCtx::LambdaBody);
        };
        // All retained owned group layers outer-first. The outermost retained
        // layer (or a synthetic pair when none) is the mandatory clarity group;
        // deeper retained layers keep independent occurrence identity.
        let layers: Vec<(u32, u32)> = expr_owned_group_layers(body, self.group_index)
            .into_iter()
            .filter(|&(s, e)| self.should_retain_group_span(s, e))
            .collect();

        // Clarity opener (aliases outermost retained layer when present).
        self.push_str("(")?;
        let mut indent_bumped = false;
        if !layers.is_empty() {
            // Lead trivia of the outermost layer (between clarity/`(` and next).
            let (outer_s, _outer_e) = layers[0];
            let outer_inner = outer_s.saturating_add(1);
            let next_start = layers.get(1).map(|(s, _)| *s).unwrap_or_else(|| {
                find_matching_delim_open(
                    &self.tokens,
                    outer_s,
                    layers[0].1,
                    crate::token::TokenKind::LBrace,
                )
                .unwrap_or(outer_inner)
            });
            if self.has_trivia_in(outer_inner, next_start) {
                self.indent += 1;
                indent_bumped = true;
                self.emit_trivia_between(outer_inner, next_start, BetweenLayout::BeforeKeyword)?;
                if self.col == 0 {
                    self.emit_indent()?;
                } else {
                    self.force_newline()?;
                    self.emit_indent()?;
                }
            }
            // Nested retained openers (skip outermost = clarity alias).
            for (i, &(ns, _ne)) in layers.iter().enumerate().skip(1) {
                self.push_str("(")?;
                let next = layers.get(i + 1).map(|(s, _)| *s).unwrap_or_else(|| {
                    find_matching_delim_open(
                        &self.tokens,
                        ns,
                        layers[i].1,
                        crate::token::TokenKind::LBrace,
                    )
                    .unwrap_or(ns.saturating_add(1))
                });
                if self.has_trivia_in(ns.saturating_add(1), next) {
                    if !indent_bumped {
                        self.indent += 1;
                        indent_bumped = true;
                    }
                    self.emit_trivia_between(
                        ns.saturating_add(1),
                        next,
                        BetweenLayout::BeforeKeyword,
                    )?;
                    if self.col == 0 {
                        self.emit_indent()?;
                    } else {
                        self.force_newline()?;
                        self.emit_indent()?;
                    }
                }
            }
        }

        // Record braces inside the innermost layer (or bare body span).
        let (search_start, search_end) = layers
            .last()
            .copied()
            .unwrap_or((body.span.start, body.span.end));
        let rec_start = find_matching_delim_open(
            &self.tokens,
            search_start,
            search_end,
            crate::token::TokenKind::LBrace,
        )
        .unwrap_or(search_start.saturating_add(1));
        let rec_end = find_matching_delim_close(
            &self.tokens,
            rec_start,
            search_end,
            crate::token::TokenKind::LBrace,
            crate::token::TokenKind::RBrace,
        )
        .map(|c| c.saturating_add(1))
        .unwrap_or(search_end.saturating_sub(1));
        let rec_span = Span {
            file: body.span.file,
            start: rec_start,
            end: rec_end,
        };

        // Innermost lead (opener→record) already emitted above when that layer
        // had trivia; emit record. Trail after record before innermost closer.
        let innermost_closer_limit = layers
            .last()
            .map(|&(_s, e)| e.saturating_sub(1))
            .unwrap_or(body.span.end);
        let has_rec_trail = self.has_trivia_in(rec_end, innermost_closer_limit);
        if layers.is_empty() {
            // No source group: synthesize clarity around the bare record.
            self.emit_record_lit(items, body.span)?;
        } else {
            if self.col == 0 && indent_bumped {
                self.emit_indent()?;
            }
            self.emit_record_lit(items, rec_span)?;
            if has_rec_trail {
                let _ = self.emit_eol_after(rec_end)?;
                self.emit_trivia_between(
                    rec_end,
                    innermost_closer_limit,
                    BetweenLayout::BeforeKeyword,
                )?;
            }
        }

        // Close nested layers (not the clarity outermost) innermost-first.
        for &(ns, ne) in layers.iter().skip(1).rev() {
            let _ = ns;
            // Intermediate trail between an inner closer and this layer's closer.
            let core = layers
                .iter()
                .find(|&&(s, e)| s > ns && e < ne)
                .map(|&(_s, e)| e)
                .unwrap_or(rec_end);
            if self.has_trivia_in(core, ne.saturating_sub(1).max(core)) {
                let _ = self.emit_eol_after(core)?;
                self.emit_trivia_between(
                    core,
                    ne.saturating_sub(1).max(core),
                    BetweenLayout::BeforeKeyword,
                )?;
            }
            if self.col > 0 {
                self.force_newline()?;
                self.emit_indent()?;
            }
            self.push_str(")")?;
        }

        // Trail of outermost (clarity) layer after nested closer / record.
        if let Some(&(os, oe)) = layers.first() {
            let after_inner = layers.get(1).map(|&(_s, e)| e).unwrap_or(rec_end);
            if after_inner < oe && self.has_trivia_in(after_inner, oe.saturating_sub(1)) {
                let _ = self.emit_eol_after(after_inner)?;
                self.emit_trivia_between(
                    after_inner,
                    oe.saturating_sub(1),
                    BetweenLayout::BeforeKeyword,
                )?;
            }
            let _ = os;
        }
        if indent_bumped {
            if self.col > 0 {
                self.force_newline()?;
            }
            self.indent = self.indent.saturating_sub(1);
            self.emit_indent()?;
        }
        self.push_str(")")?;
        Ok(())
    }

    /// Trivia immediately outside a group opener/closer. Same-line comments
    /// (horizontal WS only) and the first own-line comment after a single
    /// newline both name the delimiter (R-M3-9 nested group identity).
    /// A blank line terminates leading attachment — it is not immediate
    /// exterior adjacency (R-M3-9 / `gap_is_immediate_exterior`).
    ///
    /// Retention consults the stable line class (R-M3-9): a comment that is
    /// `TriviaLineClass::Eol` of a preceding construct does **not** name a
    /// following group opener, even when the textual gap to that opener is
    /// a single newline. Uses ordered trivia indices near the delimiters.
    fn has_immediately_exterior_trivia(&self, start: u32, end: u32) -> bool {
        let text = self.file.text();
        // Trailing exterior: first trivia at/after closer.
        let trail_i = self.trivia.partition_point(|t| t.span.start < end);
        for t in &self.trivia[trail_i..] {
            if !matches!(t.kind, TriviaKind::Comment | TriviaKind::DocComment) {
                if t.span.start > end {
                    let a = (end as usize).min(text.len());
                    let b = (t.span.start as usize).min(text.len());
                    if a < b && !gap_is_immediate_exterior(&text[a..b]) {
                        break;
                    }
                }
                continue;
            }
            let a = (end as usize).min(text.len());
            let b = (t.span.start as usize).min(text.len());
            if a <= b && gap_is_immediate_exterior(&text[a..b]) {
                return true;
            }
            if t.span.start > end {
                let a = (end as usize).min(text.len());
                let b = (t.span.start as usize).min(text.len());
                if a < b && !gap_is_immediate_exterior(&text[a..b]) {
                    break;
                }
            }
        }
        // Leading exterior: walk backward from the first trivia at/after opener.
        // Only OwnLine-class comments name the opener; EOL trivia of a prior
        // expression (e.g. `1 // c` before `(2)`) must not retain the group.
        let lead_i = self.trivia.partition_point(|t| t.span.start < start);
        let mut j = lead_i;
        while j > 0 {
            j -= 1;
            let t = &self.trivia[j];
            if !matches!(t.kind, TriviaKind::Comment | TriviaKind::DocComment) {
                // Blank lines terminate leading exterior attachment (R-M3-9).
                break;
            }
            if t.span.end > start {
                continue;
            }
            let a = (t.span.end as usize).min(text.len());
            let b = (start as usize).min(text.len());
            if a <= b && gap_is_immediate_exterior(&text[a..b]) {
                // SyntaxAnchor/TriviaLineClass: EOL of a prior construct is
                // not exterior naming of this opener (R-M3-9).
                if self.trivia_line_class(t) == TriviaLineClass::Eol {
                    break;
                }
                return true;
            }
            // Farther leading comments cannot be immediately exterior once a
            // non-immediate gap is found.
            break;
        }
        false
    }

    /// Line class for a comment/doc trivia entry (same rule as
    /// `anchor_for_trivia_indexed` / R-M3-9): `Eol` when only horizontal WS
    /// separates the trivia from non-WS content on the same physical line.
    fn trivia_line_class(&self, t: &Trivia) -> TriviaLineClass {
        let text = self.file.text();
        let start = (t.span.start as usize).min(text.len());
        let bytes = text.as_bytes();
        let mut i = start;
        while i > 0 && (bytes[i - 1] == b' ' || bytes[i - 1] == b'\t') {
            i -= 1;
        }
        if i == 0 {
            return TriviaLineClass::OwnLine;
        }
        match bytes[i - 1] {
            b'\n' | b'\r' => TriviaLineClass::OwnLine,
            _ => TriviaLineClass::Eol,
        }
    }

    fn group_inner_start(&self, expr: &Expr) -> u32 {
        // First non-trivia token after `(` — prefix forms start at the prefix
        // token so trivia between prefix and operand is not treated as
        // group-leading (R-M3-5/9).
        match &expr.kind {
            ExprKind::Binary { lhs, .. } | ExprKind::Pipe { subject: lhs, .. } => lhs.span.start,
            ExprKind::Ternary { cond, .. } => cond.span.start,
            ExprKind::Propagate(inner) => {
                find_spelling_offset(self.file.text(), expr.span.start, inner.span.start, "try")
                    .unwrap_or(expr.span.start)
            }
            ExprKind::Field { base: inner, .. }
            | ExprKind::OptField { base: inner, .. }
            | ExprKind::Index { base: inner, .. } => inner.span.start,
            ExprKind::Unary { op, operand } => {
                let spelling = match op {
                    UnaryOp::Not => "!",
                    UnaryOp::Neg => "-",
                };
                find_spelling_offset(
                    self.file.text(),
                    expr.span.start,
                    operand.span.start,
                    spelling,
                )
                .unwrap_or(expr.span.start)
            }
            ExprKind::Await(inner) => {
                find_spelling_offset(self.file.text(), expr.span.start, inner.span.start, "await")
                    .unwrap_or(expr.span.start)
            }
            ExprKind::Return(inner) => find_spelling_offset(
                self.file.text(),
                expr.span.start,
                inner.span.start,
                "return",
            )
            .unwrap_or(expr.span.start),
            ExprKind::Produce(inner) => find_spelling_offset(
                self.file.text(),
                expr.span.start,
                inner.span.start,
                "produce",
            )
            .unwrap_or(expr.span.start),
            ExprKind::If(i) => {
                find_spelling_offset(self.file.text(), expr.span.start, i.cond.span.start, "if")
                    .unwrap_or(i.cond.span.start)
            }
            ExprKind::Int(_) | ExprKind::Float(_) | ExprKind::Str(_) => {
                let pred = literal_kind_pred(expr).unwrap_or(|_| false);
                literal_token_span_within(&self.tokens, expr.span, pred)
                    .map(|s| s.start)
                    .unwrap_or(expr.span.start + 1)
            }
            ExprKind::Var(n) | ExprKind::CtorName(n) => {
                find_spelling_offset(self.file.text(), expr.span.start, expr.span.end, n)
                    .unwrap_or(expr.span.start.saturating_add(1))
            }
            ExprKind::Bool(true) => {
                find_spelling_offset(self.file.text(), expr.span.start, expr.span.end, "true")
                    .unwrap_or(expr.span.start.saturating_add(1))
            }
            ExprKind::Bool(false) => {
                find_spelling_offset(self.file.text(), expr.span.start, expr.span.end, "false")
                    .unwrap_or(expr.span.start.saturating_add(1))
            }
            ExprKind::Void => {
                find_spelling_offset(self.file.text(), expr.span.start, expr.span.end, "void")
                    .unwrap_or(expr.span.start.saturating_add(1))
            }
            // Composite forms: first real token of the form, not the outer
            // group's `(` + 1 (which may sit on leading interior trivia).
            // Erased outer groups widen `expr.span`; leading group trivia must
            // still be visible as `[opener+1, inner_start)` (R-M3-9).
            ExprKind::Call { callee, .. } => callee.span.start,
            ExprKind::List(_) => find_matching_delim_open(
                &self.tokens,
                expr.span.start,
                expr.span.end,
                crate::token::TokenKind::LBracket,
            )
            .or_else(|| find_spelling_offset(self.file.text(), expr.span.start, expr.span.end, "["))
            .unwrap_or(expr.span.start.saturating_add(1)),
            ExprKind::Record(_) | ExprKind::DictLit(_) => find_matching_delim_open(
                &self.tokens,
                expr.span.start,
                expr.span.end,
                crate::token::TokenKind::LBrace,
            )
            .or_else(|| find_spelling_offset(self.file.text(), expr.span.start, expr.span.end, "{"))
            .unwrap_or(expr.span.start.saturating_add(1)),
            ExprKind::Block(b) => b.span.start,
            ExprKind::Lambda { body, .. } => {
                // Skip owned erased-group openers so the param-list `(` is found.
                let layers = expr_owned_group_layers(expr, self.group_index);
                let from = layers
                    .last()
                    .map(|(s, _)| s.saturating_add(1))
                    .unwrap_or(expr.span.start);
                find_matching_delim_open(
                    &self.tokens,
                    from,
                    body.span.start,
                    crate::token::TokenKind::LParen,
                )
                .or_else(|| find_spelling_offset(self.file.text(), from, body.span.start, "("))
                .unwrap_or(from)
            }
            ExprKind::Match { scrutinee, .. } => find_spelling_offset(
                self.file.text(),
                expr.span.start,
                scrutinee.span.start,
                "match",
            )
            .unwrap_or(expr.span.start.saturating_add(1)),
            ExprKind::Panic(inner) => {
                find_spelling_offset(self.file.text(), expr.span.start, inner.span.start, "panic")
                    .unwrap_or(expr.span.start.saturating_add(1))
            }
            ExprKind::Inspect(inner) => find_spelling_offset(
                self.file.text(),
                expr.span.start,
                inner.span.start,
                "inspect",
            )
            .unwrap_or(expr.span.start.saturating_add(1)),
            ExprKind::Template(t) => match &t.tag {
                Some(TemplateTag::Bare(n)) => n.span.start,
                Some(TemplateTag::Qualified { module, .. }) => module.span.start,
                None => t.head.span.start,
            },
        }
    }

    fn group_inner_end(&self, expr: &Expr) -> u32 {
        match &expr.kind {
            ExprKind::Binary { rhs, .. } | ExprKind::Pipe { stage: rhs, .. } => rhs.span.end,
            ExprKind::Ternary { else_branch, .. } => else_branch.span.end,
            // Erased outer groups widen `expr.span` through `)`; trailing
            // interior trivia sits after the real core, not at the closer.
            // Never use `span.end - 1` here — that is the outer `)` (R-M3-9).
            ExprKind::Propagate(inner)
            | ExprKind::Unary { operand: inner, .. }
            | ExprKind::Await(inner)
            | ExprKind::Return(inner)
            | ExprKind::Produce(inner) => inner.span.end,
            ExprKind::Field { name, .. } | ExprKind::OptField { name, .. } => name.span.end,
            ExprKind::Index { index, .. } => index.span.end.saturating_add(1), // `]`
            ExprKind::If(i) => {
                if let Some(e) = &i.else_ {
                    match e {
                        ElseBranch::Block(b) => b.span.end,
                        ElseBranch::If(inner) => {
                            // Walk to the last else branch end.
                            let mut cur = inner.as_ref();
                            loop {
                                match &cur.else_ {
                                    Some(ElseBranch::If(n)) => cur = n.as_ref(),
                                    Some(ElseBranch::Block(b)) => return b.span.end,
                                    None => return cur.then.span.end,
                                }
                            }
                        }
                    }
                } else {
                    i.then.span.end
                }
            }
            ExprKind::Int(_) | ExprKind::Float(_) | ExprKind::Str(_) => {
                let pred = literal_kind_pred(expr).unwrap_or(|_| false);
                literal_token_span_within(&self.tokens, expr.span, pred)
                    .map(|s| s.end)
                    .unwrap_or(expr.span.end.saturating_sub(1))
            }
            // Leaf forms: erased groups widen `expr.span` through `)`; return
            // the real token end so trailing interior `//` is visible (R-M3-9).
            ExprKind::Bool(true) => {
                find_spelling_offset(self.file.text(), expr.span.start, expr.span.end, "true")
                    .map(|s| s.saturating_add(4))
                    .unwrap_or(expr.span.end.saturating_sub(1))
            }
            ExprKind::Bool(false) => {
                find_spelling_offset(self.file.text(), expr.span.start, expr.span.end, "false")
                    .map(|s| s.saturating_add(5))
                    .unwrap_or(expr.span.end.saturating_sub(1))
            }
            ExprKind::Void => {
                find_spelling_offset(self.file.text(), expr.span.start, expr.span.end, "void")
                    .map(|s| s.saturating_add(4))
                    .unwrap_or(expr.span.end.saturating_sub(1))
            }
            ExprKind::Var(n) | ExprKind::CtorName(n) => {
                find_spelling_offset(self.file.text(), expr.span.start, expr.span.end, n)
                    .map(|s| s.saturating_add(n.len() as u32))
                    .unwrap_or(expr.span.end.saturating_sub(1))
            }
            ExprKind::Template(t) => t
                .rest
                .last()
                .map(|(_, text)| text.span.end)
                .unwrap_or(t.head.span.end),
            // Erased outer groups widen expression spans through parentheses;
            // trailing interior group trivia sits after the real `]` / `}`
            // (not the outer `)`), so return the real delimiter end (R-M3-9).
            ExprKind::List(_) => {
                let open = find_matching_delim_open(
                    &self.tokens,
                    expr.span.start,
                    expr.span.end,
                    crate::token::TokenKind::LBracket,
                )
                .or_else(|| {
                    find_spelling_offset(self.file.text(), expr.span.start, expr.span.end, "[")
                })
                .unwrap_or(expr.span.start.saturating_add(1));
                let close = find_matching_delim_close(
                    &self.tokens,
                    open,
                    expr.span.end,
                    crate::token::TokenKind::LBracket,
                    crate::token::TokenKind::RBracket,
                )
                .or_else(|| {
                    find_spelling_offset_nearest_before(
                        self.file.text(),
                        open.saturating_add(1),
                        expr.span.end,
                        "]",
                    )
                })
                .unwrap_or(expr.span.end.saturating_sub(1));
                close.saturating_add(1)
            }
            ExprKind::Record(_) | ExprKind::DictLit(_) => {
                let open = find_matching_delim_open(
                    &self.tokens,
                    expr.span.start,
                    expr.span.end,
                    crate::token::TokenKind::LBrace,
                )
                .or_else(|| {
                    find_spelling_offset(self.file.text(), expr.span.start, expr.span.end, "{")
                })
                .unwrap_or(expr.span.start.saturating_add(1));
                let close = find_matching_delim_close(
                    &self.tokens,
                    open,
                    expr.span.end,
                    crate::token::TokenKind::LBrace,
                    crate::token::TokenKind::RBrace,
                )
                .or_else(|| {
                    find_spelling_offset_nearest_before(
                        self.file.text(),
                        open.saturating_add(1),
                        expr.span.end,
                        "}",
                    )
                })
                .unwrap_or(expr.span.end.saturating_sub(1));
                close.saturating_add(1)
            }
            // Call closers must not use the erased outer `)`; exterior comments
            // after the real call `)` stay between call and outer group (R-M3-9).
            ExprKind::Call { callee, .. } => {
                let paren = find_matching_delim_open(
                    &self.tokens,
                    callee.span.end,
                    expr.span.end,
                    crate::token::TokenKind::LParen,
                )
                .or_else(|| {
                    find_spelling_offset(self.file.text(), callee.span.end, expr.span.end, "(")
                })
                .unwrap_or(callee.span.end);
                let close = find_matching_delim_close(
                    &self.tokens,
                    paren,
                    expr.span.end,
                    crate::token::TokenKind::LParen,
                    crate::token::TokenKind::RParen,
                )
                .unwrap_or(expr.span.end.saturating_sub(1).max(paren));
                close.saturating_add(1)
            }
            ExprKind::Lambda { body, .. } => body.span.end,
            ExprKind::Block(b) => b.span.end,
            ExprKind::Match {
                scrutinee, arms, ..
            } => {
                let brace = find_matching_delim_open(
                    &self.tokens,
                    scrutinee.span.end,
                    expr.span.end,
                    crate::token::TokenKind::LBrace,
                )
                .or_else(|| {
                    find_spelling_offset(self.file.text(), scrutinee.span.end, expr.span.end, "{")
                })
                .unwrap_or(scrutinee.span.end);
                let close = find_matching_delim_close(
                    &self.tokens,
                    brace,
                    expr.span.end,
                    crate::token::TokenKind::LBrace,
                    crate::token::TokenKind::RBrace,
                )
                .unwrap_or(
                    arms.last()
                        .map(|a| a.span.end)
                        .unwrap_or(scrutinee.span.end),
                );
                close.saturating_add(1)
            }
            ExprKind::Panic(inner) | ExprKind::Inspect(inner) => {
                let form = match &expr.kind {
                    ExprKind::Panic(_) => "panic",
                    _ => "inspect",
                };
                let kw =
                    find_spelling_offset(self.file.text(), expr.span.start, inner.span.start, form)
                        .unwrap_or(expr.span.start);
                let after_kw = kw.saturating_add(form.len() as u32);
                let paren = find_matching_delim_open(
                    &self.tokens,
                    after_kw,
                    expr.span.end,
                    crate::token::TokenKind::LParen,
                )
                .or_else(|| find_spelling_offset(self.file.text(), after_kw, inner.span.start, "("))
                .unwrap_or(inner.span.start.saturating_sub(1));
                let close = find_matching_delim_close(
                    &self.tokens,
                    paren,
                    expr.span.end,
                    crate::token::TokenKind::LParen,
                    crate::token::TokenKind::RParen,
                )
                .unwrap_or(expr.span.end.saturating_sub(1).max(paren));
                close.saturating_add(1)
            }
        }
    }

    fn emit_pipeline(
        &mut self,
        first_op: PipeOp,
        subject: &Expr,
        stage: &Expr,
        enclosing_suffix: usize,
    ) -> Result<(), FormatError> {
        let mut cur_subject = subject;
        let mut chain_ops = vec![first_op];
        let mut chain_stages = vec![stage];
        while let ExprKind::Pipe {
            op,
            subject: s,
            stage: st,
        } = &cur_subject.kind
        {
            chain_ops.insert(0, *op);
            chain_stages.insert(0, st.as_ref());
            cur_subject = s;
        }
        let head = cur_subject;

        // Physical-segment width (R-M3-6): carrier LF/CRLF resets column; a
        // hard break alone does not force the pipeline to Broken.
        // Include enclosing postfix (e.g. Propagate `?`) in the budget.
        let exceeds =
            self.pipeline_flat_exceeds_budget(head, &chain_ops, &chain_stages, enclosing_suffix);

        // Mid-pipeline trivia forces a continuation break so an EOL comment
        // cannot comment out `|>`/`|?>` (R-M3-5).
        let mut force_broken = exceeds;
        {
            let mut prev = head.span.end;
            for st in &chain_stages {
                if self.has_trivia_in(prev, st.span.start) {
                    force_broken = true;
                    break;
                }
                prev = st.span.end;
            }
        }

        self.emit_expr(head, ParentCtx::PipeLeft)?;
        let mut prev_end = head.span.end;

        if !force_broken {
            for (op, st) in chain_ops.iter().zip(chain_stages.iter()) {
                // Mid-stage EOL only: comment after a stage before the next `|>`.
                // Do not claim the final stage's EOL — parent `)` / `,` / decl
                // terminator owns that trivia (R-M3-5).
                let _ = self.emit_eol_after(prev_end)?;
                self.push_str(" ")?;
                self.push_str(operator::pipe_spelling(*op))?;
                self.push_str(" ")?;
                self.emit_expr(st, ParentCtx::PipeRight)?;
                prev_end = st.span.end;
            }
            // Final-stage EOL is left for the parent terminator.
            let _ = prev_end;
        } else {
            let _ = self.emit_eol_after(prev_end)?;
            self.indent += 1;
            let stage_count = chain_stages.len();
            for (i, (op, st)) in chain_ops.iter().zip(chain_stages.iter()).enumerate() {
                let op_spelling = operator::pipe_spelling(*op);
                let text = self.file.text();
                let op_off = find_spelling_offset(text, prev_end, st.span.start, op_spelling);
                // Own-line trivia before the operator token.
                if let Some(off) = op_off {
                    self.emit_trivia_before_operator(prev_end, off)?;
                } else {
                    self.emit_trivia_before_operator(prev_end, st.span.start)?;
                }
                // ensure_newline already emits the current indent.
                self.ensure_newline()?;
                self.push_str(op_spelling)?;
                // Trivia after the pipe token before the stage expression.
                let after_from = op_off
                    .map(|o| o + op_spelling.len() as u32)
                    .unwrap_or(prev_end);
                let indent_before = self.indent;
                if self.has_trivia_in(after_from, st.span.start) {
                    self.emit_trivia_between(
                        after_from,
                        st.span.start,
                        BetweenLayout::AfterOperator,
                    )?;
                } else {
                    self.push_str(" ")?;
                }
                self.emit_expr(st, ParentCtx::PipeRight)?;
                self.indent = indent_before;
                // Mid-pipeline stages only — final stage EOL is parent-owned.
                if i + 1 < stage_count {
                    let _ = self.emit_eol_after(st.span.end)?;
                }
                prev_end = st.span.end;
            }
            self.indent = self.indent.saturating_sub(1);
        }
        Ok(())
    }

    /// Provenance-based `(` opener for an `if` condition paren group.
    /// Walks tokens from the nearest preceding `if` keyword through the
    /// then-block start so arbitrarily long interior leading comments cannot
    /// hide the opener (R-M3-5).
    fn find_if_condition_open(&self, i: &ast::IfExpr) -> Option<u32> {
        let end_i = self
            .tokens
            .partition_point(|t| t.span.start < i.cond.span.start);
        let if_end = self.tokens[..end_i]
            .iter()
            .rev()
            .find(|t| matches!(t.kind, crate::token::TokenKind::If))
            .map(|t| t.span.end)?;
        find_matching_delim_open(
            &self.tokens,
            if_end,
            i.then.span.start,
            crate::token::TokenKind::LParen,
        )
    }

    /// Drop outer `produce` packaging for `produce if` early-return forms, while
    /// keeping trivia that sat between `produce` and `if`.
    fn emit_produce_if_early_return_prefix(
        &mut self,
        stmt: &Expr,
        _if_e: &ast::IfExpr,
    ) -> Result<(), FormatError> {
        let ExprKind::Produce(inner) = &stmt.kind else {
            return Ok(());
        };
        let text = self.file.text();
        let mut i = stmt.span.start as usize;
        while i < text.len() && text.as_bytes()[i].is_ascii_alphabetic() {
            i += 1;
        }
        let kw_end = i as u32;
        if self.has_unconsumed_trivia_in(kw_end, inner.span.start) {
            self.emit_trivia_between(kw_end, inner.span.start, BetweenLayout::AfterOperator)?;
        }
        Ok(())
    }

    /// Emit synthetic block items from R-FMT-RESULT-TRY (dummy spans — no trivia).
    fn emit_expanded_block_items(&mut self, items: &[BlockItem]) -> Result<(), FormatError> {
        for (j, item) in items.iter().enumerate() {
            if j > 0 {
                self.force_newline()?;
            }
            if ast::should_blank_before_exit_stmt(items, j) {
                self.emit_blank()?;
                self.force_newline()?;
            }
            self.prepare_indented_line()?;
            match item {
                BlockItem::Let(l) => {
                    self.push_str("let ")?;
                    self.emit_let_lhs(&l.lhs)?;
                    if let Some(a) = &l.annotation {
                        self.push_str(": ")?;
                        self.emit_type(a)?;
                    }
                    self.push_str(" = ")?;
                    self.emit_expr(&l.value, ParentCtx::Root)?;
                }
                BlockItem::Expr(ex) => {
                    if let Some(items2) = ast::expand_return_result_try(ex) {
                        self.emit_expanded_block_items(&items2)?;
                        continue;
                    }
                    if let Some(inner) = ast::early_return_stmt_if(ex) {
                        self.emit_produce_if_early_return_prefix(ex, inner)?;
                        self.emit_if_early_return(inner)?;
                        continue;
                    }
                    self.emit_expr(ex, ParentCtx::Root)?;
                }
            }
        }
        Ok(())
    }

    /// R-FMT-EARLY-RETURN: then-only `if`, blank, then else body as following statements.
    fn emit_if_early_return(&mut self, i: &ast::IfExpr) -> Result<(), FormatError> {
        debug_assert!(ast::if_both_arms_always_exit(i));
        self.emit_if_with_else(i, false)?;
        // Then-only early-exit `if` always exits on true; false continues into
        // the sequenced else body — blank separates exit from fall-through.
        if i.else_.is_some() {
            self.emit_blank()?;
        }
        self.emit_early_return_else_tail(i)?;
        Ok(())
    }

    fn emit_early_return_else_tail(&mut self, i: &ast::IfExpr) -> Result<(), FormatError> {
        let Some(e) = &i.else_ else {
            return Ok(());
        };
        let then_end = i.then.span.end;
        match e {
            ElseBranch::Block(b) => {
                debug_assert!(ast::block_always_exits(b));
                // Preserve comments between `}` and `else` / else body.
                let body_start = b.span.start;
                let else_kw = find_spelling_offset(self.file.text(), then_end, body_start, "else")
                    .unwrap_or(body_start);
                if self.has_unconsumed_trivia_in(then_end, else_kw) {
                    self.emit_trivia_between(then_end, else_kw, BetweenLayout::BeforeKeyword)?;
                }
                let else_end = else_kw.saturating_add(4);
                if self.has_unconsumed_trivia_in(else_end, body_start) {
                    self.emit_trivia_between(else_end, body_start, BetweenLayout::BeforeKeyword)?;
                }
                for (j, item) in b.items.iter().enumerate() {
                    if ast::should_blank_before_exit_stmt(&b.items, j) {
                        self.emit_blank()?;
                    }
                    self.force_newline()?;
                    match item {
                        BlockItem::Let(l) => {
                            self.emit_trivia_before(l.span.start)?;
                            self.prepare_indented_line()?;
                            self.push_str("let ")?;
                            self.emit_let_lhs(&l.lhs)?;
                            if let Some(a) = &l.annotation {
                                self.push_str(": ")?;
                                self.emit_type(a)?;
                            }
                            self.push_str(" = ")?;
                            self.emit_expr(&l.value, ParentCtx::Root)?;
                            self.emit_eol_after(l.span.end)?;
                        }
                        BlockItem::Expr(ex) => {
                            if ast::is_exit_stmt_expr(ex) {
                                self.skip_blank_trivia_until(ex.span.start);
                            }
                            self.emit_trivia_before(ex.span.start)?;
                            self.prepare_indented_line()?;
                            if let Some(inner) = ast::early_return_stmt_if(ex) {
                                self.emit_produce_if_early_return_prefix(ex, inner)?;
                                self.emit_if_early_return(inner)?;
                                self.emit_eol_after(ex.span.end)?;
                                // Nested flatten blanks internally; skip sibling blank.
                                continue;
                            }
                            self.emit_expr(ex, ParentCtx::Root)?;
                            self.emit_eol_after(ex.span.end)?;
                        }
                    }
                    if j + 1 < b.items.len() && ast::block_item_is_early_exit_incomplete_if(item) {
                        self.emit_blank()?;
                    }
                }
            }
            ElseBranch::If(inner) => {
                let body_start =
                    find_spelling_offset(self.file.text(), then_end, inner.cond.span.start, "if")
                        .unwrap_or(inner.cond.span.start);
                let else_kw = find_spelling_offset(self.file.text(), then_end, body_start, "else")
                    .unwrap_or(body_start);
                if self.has_unconsumed_trivia_in(then_end, else_kw) {
                    self.emit_trivia_between(then_end, else_kw, BetweenLayout::BeforeKeyword)?;
                }
                let else_end = else_kw.saturating_add(4);
                if self.has_unconsumed_trivia_in(else_end, body_start) {
                    self.emit_trivia_between(else_end, body_start, BetweenLayout::BeforeKeyword)?;
                }
                self.force_newline()?;
                self.prepare_indented_line()?;
                if ast::if_both_arms_always_exit(inner) {
                    self.emit_if_early_return(inner)?;
                } else {
                    self.emit_if(inner)?;
                }
            }
        }
        Ok(())
    }

    fn emit_if(&mut self, i: &ast::IfExpr) -> Result<(), FormatError> {
        self.emit_if_with_else(i, true)
    }

    fn emit_if_with_else(&mut self, i: &ast::IfExpr, emit_else: bool) -> Result<(), FormatError> {
        // Condition parens are Skip-mode: parser-legal trivia after `(` and
        // before/after the condition must be emitted at those boundaries
        // (R-M3-5). Illegal Keep-mode breaks are not invented.
        self.push_str("if (")?;
        // Locate the condition opener via token provenance over the complete
        // condition region (`if` … then-block). A long leading condition
        // comment can sit arbitrarily far before `cond.span.start`; a
        // 32-byte / single-byte lookbehind misses the real `(` (R-M3-5).
        let open = self
            .find_if_condition_open(i)
            .unwrap_or(i.cond.span.start.saturating_sub(1));
        let close = find_matching_delim_close(
            &self.tokens,
            open,
            i.then.span.start,
            crate::token::TokenKind::LParen,
            crate::token::TokenKind::RParen,
        )
        .or_else(|| find_spelling_offset(self.file.text(), i.cond.span.end, i.then.span.start, ")"))
        .unwrap_or(i.cond.span.end);
        let after_open = open.saturating_add(1);
        // Interior trivia before the condition (e.g. `if (// c\n true)`).
        if self.has_unconsumed_trivia_in(after_open, i.cond.span.start) {
            let indent_before = self.indent;
            // Opener-line EOL stays on the `if (` line at the current indent.
            let emitted_eol = self.emit_eol_after(after_open)?;
            // Own-line leading condition trivia and the condition itself sit at
            // one continuation indent (R-M3-5).
            self.indent = indent_before + 1;
            if self.has_unconsumed_trivia_in(after_open, i.cond.span.start) {
                self.emit_trivia_before(i.cond.span.start)?;
            }
            // EOL comments leave the cursor mid-line; force a continuation
            // line so the condition is not glued to the comment text.
            if emitted_eol && self.col > 0 {
                self.force_newline()?;
            }
            if self.col == 0 {
                self.emit_indent()?;
            }
            self.emit_expr(&i.cond, ParentCtx::Root)?;
            self.indent = indent_before;
        } else {
            self.emit_expr(&i.cond, ParentCtx::Root)?;
        }
        // Trivia between condition and `)` (pre-closer of the Skip paren).
        if self.has_unconsumed_trivia_in(i.cond.span.end, close) {
            let emitted_eol = self.emit_eol_after(i.cond.span.end)?;
            self.emit_pre_closer_trivia(close)?;
            if emitted_eol || self.col > 0 {
                self.force_newline()?;
                self.emit_indent()?;
            }
        }
        self.push_str(")")?;
        // Parser-legal trivia between `)` and the then-block (Skip after cond).
        // Then/else arms are always multi-line blocks (never `{ expr }` on one line).
        let after_close = close.saturating_add(1);
        if self.has_unconsumed_trivia_in(after_close, i.then.span.start) {
            let indent_before = self.indent;
            let emitted_eol = self.emit_eol_after(after_close)?;
            self.emit_trivia_between(after_close, i.then.span.start, BetweenLayout::BeforeKeyword)?;
            if emitted_eol || self.col > 0 {
                self.force_newline()?;
            }
            if self.col == 0 {
                self.emit_indent()?;
            }
            self.emit_block_layout(&i.then, true)?;
            self.indent = indent_before;
        } else {
            self.push_str(" ")?;
            self.emit_block_layout(&i.then, true)?;
        }
        if emit_else {
            if let Some(e) = &i.else_ {
                let then_end = i.then.span.end;
                // Prefer the real body start for `else if` so the keyword search
                // window covers comments between `else` and `if`.
                let body_start = match e {
                    ElseBranch::Block(b) => b.span.start,
                    ElseBranch::If(inner) => {
                        // Search window ends at the `if` keyword (or cond) so
                        // trivia after `else` is not swallowed by the look-ahead.
                        find_spelling_offset(
                            self.file.text(),
                            then_end,
                            inner.cond.span.start,
                            "if",
                        )
                        .unwrap_or(inner.cond.span.start)
                    }
                };
                // Prefer the source `else` keyword so trivia between `}` and `else`
                // is attributed correctly (including `else if`).
                let else_kw = find_spelling_offset(self.file.text(), then_end, body_start, "else")
                    .unwrap_or(body_start);
                let else_end = else_kw.saturating_add(4); // "else"
                // Trivia between `}` and `else` forces own-line `else` (R-M3-8).
                // Canonical retained-group shape indents `else` by one continuation
                // level (M3-plan §1.2 / DECISIONS R-M3-6 defaults).
                let has_mid = self.has_trivia_in(then_end, else_kw);
                if has_mid {
                    self.emit_trivia_between(then_end, else_kw, BetweenLayout::BeforeKeyword)?;
                    let indent_before = self.indent;
                    self.indent = indent_before + 1;
                    self.ensure_newline()?;
                    self.push_str("else")?;
                    self.indent = indent_before;
                } else {
                    // Keep `} else` on one line after a multi-line then-block.
                    self.push_str(" else")?;
                }
                // Parser-legal trivia between `else` and its body (block or nested
                // `if`) must stay at that boundary (R-M3-5/9). Dropping it moves
                // the comment past the body and fails the stable-anchor gate.
                // BeforeKeyword matches the `)`→then-block path: EOL attaches to
                // `else`, own-line comments terminate their line, and the body
                // starts on the next legal line without a blank.
                if self.has_unconsumed_trivia_in(else_end, body_start) {
                    let indent_before = self.indent;
                    let emitted_eol = self.emit_eol_after(else_end)?;
                    self.emit_trivia_between(else_end, body_start, BetweenLayout::BeforeKeyword)?;
                    if emitted_eol || self.col > 0 {
                        self.force_newline()?;
                    }
                    if self.col == 0 {
                        self.emit_indent()?;
                    }
                    match e {
                        ElseBranch::Block(b) => self.emit_block_layout(b, true)?,
                        ElseBranch::If(inner) => self.emit_if(inner)?,
                    }
                    self.indent = indent_before;
                } else {
                    self.push_str(" ")?;
                    match e {
                        ElseBranch::Block(b) => self.emit_block_layout(b, true)?,
                        ElseBranch::If(inner) => self.emit_if(inner)?,
                    }
                }
            }
        }
        Ok(())
    }

    /// Whether bar-form arms fit on the current line (scrutinee already printed).
    /// Comments in the match body, non-flat arms, or over-budget width force braces
    /// so side-aware trivia (e.g. `=> // keep`) is preserved.
    fn match_arms_fit_as_bars(&self, scrutinee: &Expr, arms: &[MatchArm]) -> bool {
        let body_end = arms
            .last()
            .map(|a| a.span.end)
            .unwrap_or(scrutinee.span.end);
        // Any comment from after the scrutinee through the last arm (gaps,
        // arm interiors, arrow sides) keeps multi-line braces.
        if self.has_comment_trivia_in(scrutinee.span.end, body_end) {
            return false;
        }
        for arm in arms {
            if self.measure_flat_match_arm(arm) >= usize::MAX / 4 {
                return false;
            }
        }
        let mut flat_tail = 0usize;
        for arm in arms {
            flat_tail = flat_tail.saturating_add(3); // ` | `
            flat_tail = flat_tail.saturating_add(self.measure_flat_match_arm(arm));
        }
        self.col.saturating_add(flat_tail) <= LINE_BUDGET
    }

    /// Emit ` | arm | arm …` (scrutinee already printed). Layout-owned; blanks dropped.
    fn emit_match_arms_as_bars(&mut self, arms: &[MatchArm]) -> Result<(), FormatError> {
        for arm in arms {
            self.push_str(" | ")?;
            // Drop blank lines between arms when collapsing to one line.
            self.skip_blank_trivia_until(arm.span.start);
            self.emit_match_arm(arm)?;
        }
        Ok(())
    }

    /// Braced source → single-line bars when fit (R-MATCH-BARS reverse).
    fn try_emit_braced_match_as_bars(
        &mut self,
        scrutinee: &Expr,
        arms: &[MatchArm],
    ) -> Result<bool, FormatError> {
        if !self.match_arms_fit_as_bars(scrutinee, arms) {
            return Ok(false);
        }
        // Invented bar layout: drop source braces / blanks / arm commas.
        self.skip_all_trivia_until(
            arms.last()
                .map(|a| a.span.end)
                .unwrap_or(scrutinee.span.end),
        );
        self.emit_match_arms_as_bars(arms)?;
        Ok(true)
    }

    /// Emit bar-form match arms as a single line, or as a **braced** match
    /// when they cannot fit (R-MATCH-BARS: no multi-line `| arm` layout).
    fn emit_bar_match_arms(
        &mut self,
        scrutinee: &Expr,
        arms: &[MatchArm],
    ) -> Result<(), FormatError> {
        if self.match_arms_fit_as_bars(scrutinee, arms) {
            return self.emit_match_arms_as_bars(arms);
        }

        // Invent braces (layout-owned). Arms keep commas like braced match.
        self.push_str(" {")?;
        self.indent += 1;
        for arm in arms {
            self.force_newline()?;
            self.emit_trivia_before(arm.span.start)?;
            self.prepare_indented_line()?;
            self.emit_match_arm(arm)?;
            self.push_str(",")?;
        }
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str("}")?;
        Ok(())
    }

    fn emit_match_arm(&mut self, arm: &MatchArm) -> Result<(), FormatError> {
        self.emit_pattern(&arm.pattern)?;
        let left_end = if let Some(g) = &arm.guard {
            // Side-aware `if` so guard-boundary trivia stays after the keyword.
            let if_kw =
                find_spelling_offset(self.file.text(), arm.pattern.span.end, g.span.start, "if")
                    .unwrap_or(g.span.start);
            if self.has_trivia_in(arm.pattern.span.end, if_kw) {
                self.emit_trivia_between(
                    arm.pattern.span.end,
                    if_kw,
                    BetweenLayout::BeforeKeyword,
                )?;
                if self.col > 0 {
                    self.force_newline()?;
                    self.emit_indent()?;
                }
                self.push_str("if")?;
            } else {
                self.push_str(" if")?;
            }
            let after_if = if_kw.saturating_add(2);
            if self.has_trivia_in(after_if, g.span.start) {
                let indent_before = self.indent;
                self.emit_trivia_between(after_if, g.span.start, BetweenLayout::AfterOperator)?;
                // R-M2-29 / R-M3-9: retain outer group for a lambda used as guard.
                self.emit_expr(g, ParentCtx::MatchGuard)?;
                self.indent = indent_before;
            } else {
                self.push_str(" ")?;
                self.emit_expr(g, ParentCtx::MatchGuard)?;
            }
            g.span.end
        } else {
            arm.pattern.span.end
        };
        // Side-aware `=>` so arrow-right trivia retains the arrow (R-M3-5).
        let indent_before = self.indent;
        self.emit_infix_op_with_trivia(left_end, arm.body.span.start, "=>")?;
        self.emit_match_arm_body(&arm.body)?;
        self.indent = indent_before;
        Ok(())
    }

    /// R-JSX: print desugared `ui.el` / `ui.frag` / `ui.text` as surface JSX.
    /// Returns `true` when the shape matched and was emitted.
    fn try_emit_jsx(&mut self, expr: &Expr) -> Result<bool, FormatError> {
        if self.has_comment_trivia_in(expr.span.start, expr.span.end) {
            return Ok(false);
        }
        match jsx_surface(expr) {
            Some(JsxSurface::Text(inner)) => {
                // Bare `ui.text` as a child: free text or `${e}` (never `{e}`).
                self.skip_all_trivia_until(expr.span.end);
                if let ExprKind::Str(s) = &inner.kind {
                    self.push_str(&escape_jsx_free_text(s, false))?;
                } else {
                    self.push_str("${")?;
                    self.emit_expr(inner, ParentCtx::Root)?;
                    self.push_str("}")?;
                }
                Ok(true)
            }
            Some(JsxSurface::Frag(children)) => {
                self.skip_all_trivia_until(expr.span.end);
                self.emit_jsx_fragment(&children)?;
                Ok(true)
            }
            Some(JsxSurface::El {
                tag,
                props,
                children,
            }) => {
                self.skip_all_trivia_until(expr.span.end);
                self.emit_jsx_element(tag, &props, &children)?;
                Ok(true)
            }
            None => Ok(false),
        }
    }

    fn emit_jsx_fragment(&mut self, children: &JsxChildren<'_>) -> Result<(), FormatError> {
        let flat = self.jsx_children_flat_width(children);
        // `<>` + children + `</>`
        let total = 2usize.saturating_add(flat).saturating_add(3);
        if self.col.saturating_add(total) <= LINE_BUDGET && !self.jsx_children_force_vertical(children)
        {
            self.push_str("<>")?;
            self.emit_jsx_children_flat(children)?;
            self.push_str("</>")?;
            return Ok(());
        }
        self.push_str("<>")?;
        self.indent += 1;
        self.emit_jsx_children_vertical(children)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str("</>")?;
        Ok(())
    }

    fn emit_jsx_element(
        &mut self,
        tag: &str,
        props: &[JsxProp<'_>],
        children: &JsxChildren<'_>,
    ) -> Result<(), FormatError> {
        let self_closing = matches!(children, JsxChildren::List(items) if items.is_empty());
        let attrs_w = self.jsx_attrs_flat_width(props);
        let open_w = 1usize
            .saturating_add(tag.chars().count())
            .saturating_add(attrs_w)
            .saturating_add(if self_closing { 3 } else { 1 }); // ` />` or `>`
        if self_closing {
            if self.col.saturating_add(open_w) <= LINE_BUDGET {
                self.push_str("<")?;
                self.push_str(tag)?;
                self.emit_jsx_attrs_flat(props)?;
                self.push_str(" />")?;
            } else {
                self.push_str("<")?;
                self.push_str(tag)?;
                self.indent += 1;
                self.emit_jsx_attrs_vertical(props)?;
                self.indent = self.indent.saturating_sub(1);
                self.force_newline()?;
                self.emit_indent()?;
                self.push_str("/>")?;
            }
            return Ok(());
        }
        // Free text surface when children are text / splices / nested JSX only.
        if let JsxChildren::List(items) = children {
            if jsx_free_text_children_printable(items) && jsx_children_has_free_text(items) {
                return self.emit_jsx_free_text_element(tag, props, items);
            }
        }
        let kids_w = self.jsx_children_flat_width(children);
        let close_w = 2usize.saturating_add(tag.chars().count()).saturating_add(1); // `</tag>`
        let total = open_w.saturating_add(kids_w).saturating_add(close_w);
        let vertical = self.col.saturating_add(total) > LINE_BUDGET
            || self.jsx_children_force_vertical(children)
            || props.len() > 2;
        if !vertical {
            self.push_str("<")?;
            self.push_str(tag)?;
            self.emit_jsx_attrs_flat(props)?;
            self.push_str(">")?;
            self.emit_jsx_children_flat(children)?;
            self.push_str("</")?;
            self.push_str(tag)?;
            self.push_str(">")?;
            return Ok(());
        }
        // Multi-line element.
        self.push_str("<")?;
        self.push_str(tag)?;
        if props.is_empty() {
            self.push_str(">")?;
        } else if self.col.saturating_add(1).saturating_add(attrs_w).saturating_add(1)
            <= LINE_BUDGET
        {
            self.emit_jsx_attrs_flat(props)?;
            self.push_str(">")?;
        } else {
            self.indent += 1;
            self.emit_jsx_attrs_vertical(props)?;
            self.indent = self.indent.saturating_sub(1);
            self.force_newline()?;
            self.emit_indent()?;
            self.push_str(">")?;
        }
        self.indent += 1;
        self.emit_jsx_children_vertical(children)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str("</")?;
        self.push_str(tag)?;
        self.push_str(">")?;
        Ok(())
    }

    /// Print free-text JSX: `Hello ${name}` / nested tags / raw script bodies.
    fn emit_jsx_free_text_element(
        &mut self,
        tag: &str,
        props: &[JsxProp<'_>],
        items: &[Expr],
    ) -> Result<(), FormatError> {
        let body_has_nl = items.iter().any(|c| match jsx_surface(c) {
            Some(JsxSurface::Text(inner)) => {
                matches!(&inner.kind, ExprKind::Str(s) if s.contains('\n'))
            }
            Some(JsxSurface::El { .. } | JsxSurface::Frag(_)) => true,
            _ => false,
        });
        let raw_embed = is_jsx_embed_tag(tag);
        self.push_str("<")?;
        self.push_str(tag)?;
        let attrs_w = self.jsx_attrs_flat_width(props);
        if props.is_empty() {
            self.push_str(">")?;
        } else if self.col.saturating_add(1).saturating_add(attrs_w).saturating_add(1) <= LINE_BUDGET
        {
            self.emit_jsx_attrs_flat(props)?;
            self.push_str(">")?;
        } else {
            self.indent += 1;
            self.emit_jsx_attrs_vertical(props)?;
            self.indent = self.indent.saturating_sub(1);
            self.force_newline()?;
            self.emit_indent()?;
            self.push_str(">")?;
        }
        if body_has_nl && !raw_embed {
            // Nested multi-line trees: indent children like ordinary JSX.
            self.indent += 1;
            for c in items {
                match jsx_surface(c) {
                    Some(JsxSurface::Text(inner))
                        if matches!(&inner.kind, ExprKind::Str(s) if s.contains('\n')) =>
                    {
                        // Preserve multi-line free text as written (no extra indent).
                        self.emit_jsx_free_text_child(c, raw_embed)?;
                    }
                    Some(JsxSurface::Text(inner)) if matches!(&inner.kind, ExprKind::Str(_)) => {
                        self.force_newline()?;
                        self.emit_indent()?;
                        self.emit_jsx_free_text_child(c, raw_embed)?;
                    }
                    Some(JsxSurface::El { .. } | JsxSurface::Frag(_)) => {
                        self.force_newline()?;
                        self.emit_indent()?;
                        self.emit_jsx_child(c)?;
                    }
                    _ => {
                        self.force_newline()?;
                        self.emit_indent()?;
                        self.emit_jsx_free_text_child(c, raw_embed)?;
                    }
                }
            }
            self.indent = self.indent.saturating_sub(1);
            self.force_newline()?;
            self.emit_indent()?;
        } else {
            for c in items {
                match jsx_surface(c) {
                    Some(JsxSurface::El { .. } | JsxSurface::Frag(_)) => self.emit_jsx_child(c)?,
                    _ => self.emit_jsx_free_text_child(c, raw_embed)?,
                }
            }
            if body_has_nl {
                self.force_newline()?;
                self.emit_indent()?;
            }
        }
        self.push_str("</")?;
        self.push_str(tag)?;
        self.push_str(">")?;
        Ok(())
    }

    fn emit_jsx_free_text_child(&mut self, expr: &Expr, raw_embed: bool) -> Result<(), FormatError> {
        match jsx_surface(expr) {
            Some(JsxSurface::Text(inner)) => {
                if let ExprKind::Str(s) = &inner.kind {
                    self.push_str(&escape_jsx_free_text(s, raw_embed))?;
                } else {
                    // Dynamic text: `${e}` in free-text / embed surface.
                    self.push_str("${")?;
                    self.emit_expr(inner, ParentCtx::Root)?;
                    self.push_str("}")?;
                }
            }
            _ => {
                // Bare splice / expression in free-text position.
                self.push_str("${")?;
                self.emit_expr(expr, ParentCtx::Root)?;
                self.push_str("}")?;
            }
        }
        Ok(())
    }

    fn emit_jsx_attrs_flat(&mut self, props: &[JsxProp<'_>]) -> Result<(), FormatError> {
        for p in props {
            self.push_str(" ")?;
            self.emit_jsx_attr(p)?;
        }
        Ok(())
    }

    fn emit_jsx_attrs_vertical(&mut self, props: &[JsxProp<'_>]) -> Result<(), FormatError> {
        for p in props {
            self.force_newline()?;
            self.emit_indent()?;
            self.emit_jsx_attr(p)?;
        }
        Ok(())
    }

    fn emit_jsx_attr(&mut self, p: &JsxProp<'_>) -> Result<(), FormatError> {
        self.push_str(p.name)?;
        match p.value {
            JsxAttrValue::String(s) => {
                let Some(val) = str_expr_value(s) else {
                    self.push_str("={")?;
                    self.emit_expr(s, ParentCtx::Root)?;
                    self.push_str("}")?;
                    return Ok(());
                };
                self.push_str("=")?;
                let spelling =
                    string_literal_spelling(self.file.text(), &self.tokens, s.span, val);
                self.push_str(&spelling)?;
            }
            JsxAttrValue::Expr(e) => {
                self.push_str("={")?;
                self.emit_expr(e, ParentCtx::Root)?;
                self.push_str("}")?;
            }
            JsxAttrValue::BoolTrue => {
                // Bare boolean attribute.
            }
        }
        Ok(())
    }

    fn emit_jsx_children_flat(&mut self, children: &JsxChildren<'_>) -> Result<(), FormatError> {
        match children {
            JsxChildren::List(items) => {
                for c in *items {
                    self.emit_jsx_child(c)?;
                }
            }
            JsxChildren::Sole(e) => {
                self.push_str("${")?;
                self.emit_expr(e, ParentCtx::Root)?;
                self.push_str("}")?;
            }
        }
        Ok(())
    }

    fn emit_jsx_children_vertical(&mut self, children: &JsxChildren<'_>) -> Result<(), FormatError> {
        match children {
            JsxChildren::List(items) => {
                for c in *items {
                    self.force_newline()?;
                    self.emit_indent()?;
                    self.emit_jsx_child(c)?;
                }
            }
            JsxChildren::Sole(e) => {
                self.force_newline()?;
                self.emit_indent()?;
                self.push_str("${")?;
                self.emit_expr(e, ParentCtx::Root)?;
                self.push_str("}")?;
            }
        }
        Ok(())
    }

    fn emit_jsx_child(&mut self, expr: &Expr) -> Result<(), FormatError> {
        match jsx_surface(expr) {
            Some(JsxSurface::Text(inner)) => {
                if let ExprKind::Str(s) = &inner.kind {
                    self.push_str(&escape_jsx_free_text(s, false))?;
                } else {
                    self.push_str("${")?;
                    self.emit_expr(inner, ParentCtx::Root)?;
                    self.push_str("}")?;
                }
            }
            Some(JsxSurface::Frag(children)) => self.emit_jsx_fragment(&children)?,
            Some(JsxSurface::El {
                tag,
                props,
                children,
            }) => {
                self.emit_jsx_element(tag, &props, &children)?;
            }
            None => {
                // Non-surface child: `${e}` only (R-JSX-TEXT).
                self.push_str("${")?;
                self.emit_expr(expr, ParentCtx::Root)?;
                self.push_str("}")?;
            }
        }
        Ok(())
    }

    fn jsx_attrs_flat_width(&self, props: &[JsxProp<'_>]) -> usize {
        let mut w = 0usize;
        for p in props {
            w = w.saturating_add(1); // space
            w = w.saturating_add(p.name.chars().count());
            match p.value {
                JsxAttrValue::String(s) => {
                    w = w.saturating_add(1); // =
                    if let Some(val) = str_expr_value(s) {
                        w = w.saturating_add(
                            string_literal_spelling(self.file.text(), &self.tokens, s.span, val)
                                .chars()
                                .count(),
                        );
                    } else {
                        w = w.saturating_add(2).saturating_add(self.measure_flat_expr(s)).saturating_add(1);
                    }
                }
                JsxAttrValue::Expr(e) => {
                    w = w.saturating_add(2); // ={
                    w = w.saturating_add(self.measure_flat_expr(e));
                    w = w.saturating_add(1); // }
                }
                JsxAttrValue::BoolTrue => {}
            }
        }
        w
    }

    fn jsx_children_flat_width(&self, children: &JsxChildren<'_>) -> usize {
        match children {
            JsxChildren::List(items) => {
                let mut w = 0usize;
                for c in *items {
                    w = w.saturating_add(self.jsx_child_flat_width(c));
                }
                w
            }
            JsxChildren::Sole(e) => 1usize
                .saturating_add(self.measure_flat_expr(e))
                .saturating_add(1),
        }
    }

    fn jsx_child_flat_width(&self, expr: &Expr) -> usize {
        match jsx_surface(expr) {
            Some(JsxSurface::Text(inner)) => 1usize
                .saturating_add(self.measure_flat_expr(inner))
                .saturating_add(1),
            Some(JsxSurface::Frag(children)) => 2usize
                .saturating_add(self.jsx_children_flat_width(&children))
                .saturating_add(3),
            Some(JsxSurface::El { tag, props, children }) => {
                let self_closing = matches!(children, JsxChildren::List(items) if items.is_empty());
                let attrs = self.jsx_attrs_flat_width(&props);
                let open = 1usize
                    .saturating_add(tag.chars().count())
                    .saturating_add(attrs)
                    .saturating_add(if self_closing { 3 } else { 1 });
                if self_closing {
                    return open;
                }
                open
                    .saturating_add(self.jsx_children_flat_width(&children))
                    .saturating_add(2)
                    .saturating_add(tag.chars().count())
                    .saturating_add(1)
            }
            None => 1usize
                .saturating_add(self.measure_flat_expr(expr))
                .saturating_add(1),
        }
    }

    fn jsx_children_force_vertical(&self, children: &JsxChildren<'_>) -> bool {
        match children {
            JsxChildren::List(items) => {
                items.len() > 1
                    || items.iter().any(|c| {
                        matches!(
                            jsx_surface(c),
                            Some(JsxSurface::El { .. } | JsxSurface::Frag(_))
                        ) && self.jsx_child_flat_width(c) > 40
                    })
            }
            JsxChildren::Sole(_) => false,
        }
    }

    /// R-FMT-PIPE-CHAIN: nested unary labeled calls as a left-assoc pipeline.
    ///
    /// `int.toString(of: string.length(of: html))` → `html |> string.length |> int.toString`
    ///
    /// Only chains of length ≥ 2. Single-arg calls stay labeled. Skips when
    /// comments sit inside the call span (preserve layout).
    ///
    /// `outer_paren_open` is true when `emit_expr` already opened a group for
    /// this node (source retained group / precedence). When false and a pipe
    /// would need grouping in `parent`, this path wraps with `(` / `)`.
    /// R-FMT-DICT-FROM: print `dict.from(entries: [Entry(key:, value:), …])`
    /// as a dict literal. Invented braces — skip source trivia (comments
    /// inhibit). Returns `true` if emitted.
    fn try_emit_dict_from_as_lit(&mut self, expr: &Expr) -> Result<bool, FormatError> {
        if self.has_comment_trivia_in(expr.span.start, expr.span.end) {
            return Ok(false);
        }
        let Some(pairs) = ast::dict_from_lit_entries(expr) else {
            return Ok(false);
        };
        // Drop source blanks between `dict.from` / list / Entry so they cannot
        // leak into invented `{ … }` layout.
        self.skip_all_trivia_until(expr.span.end);

        if pairs.is_empty() {
            self.push_str("{}")?;
            return Ok(true);
        }

        let mut flat_w: usize = 4; // "{ " … " }"
        for (i, (k, v)) in pairs.iter().enumerate() {
            if i > 0 {
                flat_w = flat_w.saturating_add(2); // ", "
            }
            flat_w = flat_w
                .saturating_add(self.measure_flat_expr(k))
                .saturating_add(2) // ": "
                .saturating_add(self.measure_flat_expr(v));
        }
        flat_w = flat_w.saturating_add(self.parent_owned_suffix);
        let broken = self.col.saturating_add(flat_w) > LINE_BUDGET;

        if !broken {
            self.push_str("{ ")?;
            for (i, (k, v)) in pairs.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                self.emit_expr(k, ParentCtx::Root)?;
                self.push_str(": ")?;
                self.emit_expr(v, ParentCtx::Root)?;
            }
            self.push_str(" }")?;
            return Ok(true);
        }

        self.push_str("{")?;
        self.indent += 1;
        for (k, v) in &pairs {
            self.force_newline()?;
            self.prepare_indented_line()?;
            let prev_suffix = self.parent_owned_suffix;
            self.parent_owned_suffix = 1;
            self.emit_expr(k, ParentCtx::Root)?;
            self.push_str(": ")?;
            self.emit_expr(v, ParentCtx::Root)?;
            self.push_str(",")?;
            self.parent_owned_suffix = prev_suffix;
        }
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str("}")?;
        Ok(true)
    }

    fn try_emit_unary_call_chain_as_pipe(
        &mut self,
        expr: &Expr,
        parent: ParentCtx,
        outer_paren_open: bool,
    ) -> Result<bool, FormatError> {
        if self.has_comment_trivia_in(expr.span.start, expr.span.end) {
            return Ok(false);
        }
        let Some((subject, stages)) = ast::unary_pipe_chain_parts(expr) else {
            return Ok(false);
        };
        // Parenthesize when a bare pipeline would reparse wrong under `parent`
        // and the outer emit path did not already open a group for this node.
        let pipe_needs = match parent {
            ParentCtx::Root | ParentCtx::LambdaBody | ParentCtx::PropagateInner => false,
            ParentCtx::PipeLeft | ParentCtx::PipeRight => false,
            ParentCtx::MatchGuard => false,
            ParentCtx::BinLeft(_)
            | ParentCtx::BinRight(_)
            | ParentCtx::UnaryOperand
            | ParentCtx::Postfix => true,
        };
        let wrap = pipe_needs && !outer_paren_open;
        if wrap {
            self.push_str("(")?;
        }
        // Invented `|>` — skip source blanks between nested calls.
        self.skip_all_trivia_until(expr.span.end);
        self.emit_expr(subject, ParentCtx::PipeLeft)?;
        let mut force_broken = false;
        let mut flat_w = self.measure_flat_expr(subject);
        for st in &stages {
            flat_w = flat_w
                .saturating_add(1)
                .saturating_add(2) // "|>"
                .saturating_add(1)
                .saturating_add(self.measure_flat_expr(st));
        }
        if wrap {
            flat_w = flat_w.saturating_add(2);
        }
        if self.col.saturating_add(flat_w) > LINE_BUDGET {
            force_broken = true;
        }
        if !force_broken {
            for st in stages {
                self.push_str(" |> ")?;
                self.emit_expr(st, ParentCtx::PipeRight)?;
            }
        } else {
            self.indent += 1;
            for st in stages {
                self.ensure_newline()?;
                self.push_str("|> ")?;
                self.emit_expr(st, ParentCtx::PipeRight)?;
            }
            self.indent = self.indent.saturating_sub(1);
        }
        if wrap {
            self.push_str(")")?;
        }
        Ok(true)
    }

    /// R-FMT-COND-ARM: pure dual-`produce` if/else (or equivalent) as ternary
    /// when it fits the line budget. Returns `true` if emitted.
    ///
    /// Used for expression-position `if` and for the fit path of match-arm
    /// pure conditionals. Over-budget match arms use form-3 separately.
    fn try_emit_pure_cond_as_ternary(&mut self, expr: &Expr) -> Result<bool, FormatError> {
        if self.has_comment_trivia_in(expr.span.start, expr.span.end) {
            return Ok(false);
        }
        let Some((cond, then_e, else_e)) = ast::pure_cond_arm_branches(expr) else {
            return Ok(false);
        };
        let tern_w = self
            .measure_flat_expr(cond)
            .saturating_add(3)
            .saturating_add(self.measure_flat_expr(then_e))
            .saturating_add(3)
            .saturating_add(self.measure_flat_expr(else_e));
        if self.col.saturating_add(tern_w) > LINE_BUDGET {
            return Ok(false);
        }
        // Drop source blanks between if/else parts so they cannot leak into
        // invented ternary layout (comments already inhibit this path).
        self.skip_all_trivia_until(expr.span.end);
        self.emit_expr(cond, ParentCtx::Root)?;
        self.push_str(" ? ")?;
        self.emit_expr(then_e, ParentCtx::Root)?;
        self.push_str(" : ")?;
        self.emit_expr(else_e, ParentCtx::Root)?;
        Ok(true)
    }

    /// R-FMT-COND-ARM: pure cond arms → ternary when they fit, else form-3
    /// early-return block; non-pure always-exit bare `if` → form-3 wrap.
    fn emit_match_arm_body(&mut self, body: &Expr) -> Result<(), FormatError> {
        if self.try_emit_pure_cond_as_ternary(body)? {
            return Ok(());
        }
        // Over-budget pure cond: form-3 early-return produce block (match arms only).
        if !self.has_comment_trivia_in(body.span.start, body.span.end) {
            if let Some((cond, then_e, else_e)) = ast::pure_cond_arm_branches(body) {
                self.skip_all_trivia_until(body.span.end);
                self.emit_invented_match_arm_early_block(cond, then_e, else_e)?;
                return Ok(());
            }
            // Non-pure always-exit value-`if` on the arm (e.g. then has `let` +
            // `produce`): elide `else` into form-3 early-return block.
            if let Some(if_e) = ast::match_arm_always_exit_if(body) {
                self.skip_all_trivia_until(body.span.end);
                self.emit_match_arm_always_exit_form3(if_e)?;
                return Ok(());
            }
        }
        self.emit_expr(body, ParentCtx::Root)
    }

    /// `{ if (c) { … } \n\n <else body items> }` for always-exit match-arm ifs.
    fn emit_match_arm_always_exit_form3(&mut self, i: &ast::IfExpr) -> Result<(), FormatError> {
        self.push_str("{")?;
        self.indent += 1;
        self.force_newline()?;
        self.prepare_indented_line()?;
        self.emit_if_early_return(i)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str("}")?;
        Ok(())
    }

    /// Invent `{ if (c) { produce T } \n\n produce E }` for over-budget pure arms.
    fn emit_invented_match_arm_early_block(
        &mut self,
        cond: &Expr,
        then_e: &Expr,
        else_e: &Expr,
    ) -> Result<(), FormatError> {
        self.push_str("{")?;
        self.indent += 1;
        self.force_newline()?;
        self.prepare_indented_line()?;
        self.push_str("if (")?;
        self.emit_expr(cond, ParentCtx::Root)?;
        self.push_str(") {")?;
        self.indent += 1;
        self.force_newline()?;
        self.prepare_indented_line()?;
        self.push_str("produce ")?;
        self.emit_expr(then_e, ParentCtx::Root)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str("}")?;
        self.emit_blank()?;
        self.force_newline()?;
        self.prepare_indented_line()?;
        self.push_str("produce ")?;
        self.emit_expr(else_e, ParentCtx::Root)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str("}")?;
        Ok(())
    }

    fn emit_lambda_params(
        &mut self,
        params: &[ast::LambdaParam],
        list_open: u32,
        list_close: u32,
        body: &Expr,
        clarity: usize,
    ) -> Result<(), FormatError> {
        if params.is_empty() {
            return self.emit_empty_delimiter_interior(list_open, list_close);
        }
        let mut flat_w = 0usize;
        for (i, p) in params.iter().enumerate() {
            if i > 0 {
                flat_w += 2;
            }
            flat_w += p.name.name.chars().count();
            if let Some(a) = &p.annotation {
                flat_w += 2 + self.measure_flat_type(a);
            }
        }
        let force = self.has_trivia_in(list_open, list_close);
        // Complete owner: params + `) => ` + body [+ clarity]. Carrier LF/CRLF
        // inside the body resets column so a multiline template does not force
        // a broken parameter list (R-M3-6/8).
        let mut col = self.col.saturating_add(flat_w).saturating_add(5); // `) => `
        let exceeds = if col > LINE_BUDGET {
            true
        } else if matches!(body.kind, ExprKind::Record(_)) {
            // Clarity group surrounds the record body.
            col = col.saturating_add(1);
            self.advance_col_for_flat_expr(&mut col, body) || col.saturating_add(1) > LINE_BUDGET
        } else {
            self.advance_col_for_flat_expr(&mut col, body)
                || col.saturating_add(clarity) > LINE_BUDGET
        };
        let broken = force || exceeds;
        if !broken {
            for (i, p) in params.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                self.push_str(&p.name.name)?;
                if let Some(a) = &p.annotation {
                    self.emit_side_aware_colon(p.name.span.end, a.span.start, |me| {
                        me.emit_type(a)
                    })?;
                }
            }
            return Ok(());
        }
        self.emit_eol_after(list_open)?;
        self.indent += 1;
        for p in params {
            self.force_newline()?;
            self.emit_trivia_before(p.span.start)?;
            self.prepare_indented_line()?;
            self.push_str(&p.name.name)?;
            if let Some(a) = &p.annotation {
                self.emit_side_aware_colon(p.name.span.end, a.span.start, |me| me.emit_type(a))?;
            }
            self.emit_trailing_comma_side_aware(p.span.end)?;
        }
        self.emit_pre_closer_trivia(list_close)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        Ok(())
    }

    fn emit_args(
        &mut self,
        args: &[Arg],
        list_open: u32,
        list_close: u32,
        closer_suffix_width: usize,
    ) -> Result<(), FormatError> {
        // Empty calls are parser-legal; interior trivia stays between
        // delimiters in canonical indented form (R-M3-5/8).
        if args.is_empty() {
            return self.emit_empty_delimiter_interior(list_open, list_close);
        }
        // Force broken layout when any trivia sits inside the list (including
        // between last element and closer — R-M3-5), or when over budget.
        let force_break = self.has_trivia_in(list_open, list_close);
        // Physical-segment measurement: multiline raw carriers reset column
        // (R-M3-6); do not sum max-segment scalar widths.
        let mut col = self.col;
        let mut exceeds = false;
        for (i, a) in args.iter().enumerate() {
            if i > 0 {
                col = col.saturating_add(2);
            }
            match a {
                Arg::Labeled { label, value } => {
                    let pun = labeled_arg_is_pun(
                        label,
                        value,
                        self.has_trivia_in(label.span.end, value.span.start),
                    );
                    if !pun {
                        col = col.saturating_add(label.name.chars().count() + 2);
                    }
                    if self.advance_col_for_flat_expr(&mut col, value) {
                        exceeds = true;
                        break;
                    }
                }
                Arg::Bare(v) => {
                    if self.advance_col_for_flat_expr(&mut col, v) {
                        exceeds = true;
                        break;
                    }
                }
                Arg::Spread(v) => {
                    col = col.saturating_add(2);
                    if self.advance_col_for_flat_expr(&mut col, v) {
                        exceeds = true;
                        break;
                    }
                }
            }
            if col > LINE_BUDGET {
                exceeds = true;
                break;
            }
        }
        // Include `)` plus parent-owned closer suffix (`)?`) in the fit (R-M3-8).
        if col.saturating_add(1 + closer_suffix_width) > LINE_BUDGET {
            exceeds = true;
        }
        let broken = force_break || exceeds;

        if !broken {
            let mut prev_end = list_open;
            for (i, a) in args.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                let after = self.emit_arg_body_from(a, /*consume_leading*/ true, prev_end)?;
                prev_end = after;
            }
            return Ok(());
        }

        // Opener-line EOL comments after `(` stay on the opener line (R-M3-5).
        // Own-line leading comments are emitted after the indent increment so
        // they share element continuation indentation (R-M3-5/6).
        self.emit_eol_after(list_open)?;

        self.indent += 1;
        let mut prev_end = list_open;
        for a in args {
            self.force_newline()?;
            // Leading trivia first so comments do not create a blank line
            // between indent and comment (R-M3-5). Spread prefixes sit outside
            // the operand span — attach leading trivia to the prefix token.
            // Prefix discovery is element-bounded (not comment-length capped).
            let start = arg_element_start(self.file.text(), prev_end, a);
            self.emit_trivia_before(start)?;
            self.prepare_indented_line()?;
            // Element body, then side-aware trailing comma (R-M3-5): trivia
            // on the comma's left retains the comma after the comment.
            // Parent-owned comma participates in nested breakable fitting.
            let prev_suffix = self.parent_owned_suffix;
            self.parent_owned_suffix = 1;
            let after = self.emit_arg_body_from(a, /*consume_leading*/ false, prev_end)?;
            self.parent_owned_suffix = prev_suffix;
            self.emit_trailing_comma_side_aware(after)?;
            prev_end = after;
        }
        // Before-closer own-line trivia remains inside the list (R-M3-5).
        self.emit_pre_closer_trivia(list_close)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        Ok(())
    }

    /// Parser-legal empty delimiter owners with interior trivia (R-M3-5/8).
    fn emit_empty_delimiter_interior(
        &mut self,
        after_open: u32,
        closer: u32,
    ) -> Result<(), FormatError> {
        if !self.has_trivia_in(after_open, closer) {
            return Ok(());
        }
        self.emit_eol_after(after_open)?;
        self.indent += 1;
        self.emit_pre_closer_trivia(closer)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        Ok(())
    }

    /// Emit own-line trivia that sits before a list/call closer so it cannot
    /// escape past `)` / `]` / `}` (R-M3-5 before-closer).
    fn emit_pre_closer_trivia(&mut self, closer: u32) -> Result<(), FormatError> {
        while self.trivia_i < self.trivia.len() {
            let t = &self.trivia[self.trivia_i];
            if t.span.start >= closer {
                break;
            }
            match t.kind {
                TriviaKind::BlankLine => {
                    self.emit_blank()?;
                    self.trivia_i += 1;
                }
                TriviaKind::Comment | TriviaKind::DocComment => {
                    self.force_newline()?;
                    self.emit_indent()?;
                    self.emit_comment_raw(t)?;
                    self.trivia_i += 1;
                }
            }
        }
        Ok(())
    }

    /// Emit argument body with an element-bounded prefix search window.
    /// Returns the source end offset of the value for subsequent EOL-trivia
    /// placement. `element_from` is the exclusive end of the previous list
    /// element (or the list open) so spread-prefix discovery is not capped by
    /// comment length (R-M3-5).
    fn emit_arg_body_from(
        &mut self,
        a: &Arg,
        consume_leading: bool,
        element_from: u32,
    ) -> Result<u32, FormatError> {
        match a {
            Arg::Labeled { label, value } => {
                let pun = labeled_arg_is_pun(
                    label,
                    value,
                    self.has_trivia_in(label.span.end, value.span.start),
                );
                if pun {
                    // R-ARG-PUN: emit bare identifier (same as Arg::Bare).
                    if consume_leading {
                        self.emit_trivia_before(label.span.start)?;
                    }
                    self.emit_expr(value, ParentCtx::Root)?;
                    Ok(value.span.end)
                } else {
                    if consume_leading {
                        self.emit_trivia_before(label.span.start)?;
                    }
                    self.push_str(&label.name)?;
                    self.emit_side_aware_colon(label.span.end, value.span.start, |me| {
                        me.emit_expr(value, ParentCtx::Root)
                    })?;
                    Ok(value.span.end)
                }
            }
            Arg::Bare(v) => {
                if consume_leading {
                    self.emit_trivia_before(v.span.start)?;
                }
                self.emit_expr(v, ParentCtx::Root)?;
                Ok(v.span.end)
            }
            Arg::Spread(v) => {
                // Call spread `..` is left of any prefix/operand trivia (R-M3-5).
                // Leading trivia before the spread token is owned by the list
                // element path; trivia between `..` and the operand is
                // side-aware after the prefix. Prefix discovery is
                // element-bounded (token/element window), not comment-length capped.
                let spread_off = find_spelling_offset_nearest_before(
                    self.file.text(),
                    element_from,
                    v.span.start,
                    "..",
                );
                if consume_leading {
                    if let Some(off) = spread_off {
                        self.emit_trivia_before(off)?;
                    } else {
                        self.emit_trivia_before(v.span.start)?;
                    }
                }
                self.push_str("..")?;
                let after_prefix = spread_off.map(|o| o + 2).unwrap_or(v.span.start);
                if self.has_trivia_in(after_prefix, v.span.start) {
                    let indent_before = self.indent;
                    self.emit_trivia_between(
                        after_prefix,
                        v.span.start,
                        BetweenLayout::AfterOperator,
                    )?;
                    self.emit_expr(v, ParentCtx::Root)?;
                    self.indent = indent_before;
                } else {
                    self.emit_expr(v, ParentCtx::Root)?;
                }
                Ok(v.span.end)
            }
        }
    }

    fn emit_expr_list(&mut self, els: &[Expr], span: Span) -> Result<(), FormatError> {
        self.push_str("[")?;
        // Erased outer groups can widen `span` through parentheses; locate the
        // real bracket tokens so pre-closer trivia cannot cross `]` (R-M3-9).
        let open = find_matching_delim_open(
            &self.tokens,
            span.start,
            span.end,
            crate::token::TokenKind::LBracket,
        )
        .or_else(|| find_spelling_offset(self.file.text(), span.start, span.end, "["))
        .unwrap_or(span.start);
        let close = find_matching_delim_close(
            &self.tokens,
            open,
            span.end,
            crate::token::TokenKind::LBracket,
            crate::token::TokenKind::RBracket,
        )
        .or_else(|| {
            find_spelling_offset_nearest_before(
                self.file.text(),
                open.saturating_add(1),
                span.end,
                "]",
            )
        })
        .unwrap_or(span.end.saturating_sub(1).max(open));
        let after_open = open.saturating_add(1);
        let closer = close.max(after_open);
        if els.is_empty() {
            self.emit_empty_delimiter_interior(after_open, closer)?;
            self.push_str("]")?;
            return Ok(());
        }
        // Trivia anywhere inside the brackets forces broken layout.
        let force_break = self.has_trivia_in(after_open, closer.saturating_add(1));
        // Physical segments: multiline raw carriers reset column (R-M3-6).
        let mut col = self.col;
        let mut exceeds = false;
        for (i, e) in els.iter().enumerate() {
            if i > 0 {
                col = col.saturating_add(2);
            }
            if self.advance_col_for_flat_expr(&mut col, e) {
                exceeds = true;
                break;
            }
            if col > LINE_BUDGET {
                exceeds = true;
                break;
            }
        }
        // `]` plus any parent-owned suffix after the list closer (R-M3-6/8).
        if col.saturating_add(1 + self.parent_owned_suffix) > LINE_BUDGET {
            exceeds = true;
        }
        let broken = force_break || exceeds;
        if !broken {
            for (i, e) in els.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                self.emit_trivia_before(e.span.start)?;
                self.emit_expr(e, ParentCtx::Root)?;
                self.emit_eol_after(e.span.end)?;
            }
            self.push_str("]")?;
            return Ok(());
        }
        // Opener-line EOL after `[`; own-line leading comments after indent++.
        self.emit_eol_after(after_open)?;
        self.indent += 1;
        for e in els {
            self.force_newline()?;
            self.emit_trivia_before(e.span.start)?;
            self.prepare_indented_line()?;
            // Broken-list trailing comma is parent-owned for element fitting.
            let prev_suffix = self.parent_owned_suffix;
            self.parent_owned_suffix = 1;
            self.emit_expr(e, ParentCtx::Root)?;
            self.parent_owned_suffix = prev_suffix;
            self.emit_trailing_comma_side_aware(e.span.end)?;
        }
        self.emit_pre_closer_trivia(closer)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str("]")?;
        Ok(())
    }

    fn emit_record_lit(&mut self, items: &[RecordItem], span: Span) -> Result<(), FormatError> {
        // Erased outer groups widen `span` through parentheses; locate real
        // brace tokens so pre-closer trivia cannot cross `}` (R-M3-9).
        let open = find_matching_delim_open(
            &self.tokens,
            span.start,
            span.end,
            crate::token::TokenKind::LBrace,
        )
        .or_else(|| find_spelling_offset(self.file.text(), span.start, span.end, "{"))
        .unwrap_or(span.start);
        let close = find_matching_delim_close(
            &self.tokens,
            open,
            span.end,
            crate::token::TokenKind::LBrace,
            crate::token::TokenKind::RBrace,
        )
        .or_else(|| {
            find_spelling_offset_nearest_before(
                self.file.text(),
                open.saturating_add(1),
                span.end,
                "}",
            )
        })
        .unwrap_or(span.end.saturating_sub(1).max(open));
        let after_open = open.saturating_add(1);
        let closer = close.max(after_open);
        if items.is_empty() {
            if self.has_trivia_in(after_open, closer) {
                self.push_str("{")?;
                self.emit_empty_delimiter_interior(after_open, closer)?;
                self.push_str("}")?;
            } else {
                self.push_str("{}")?;
            }
            return Ok(());
        }
        // Any trivia inside the braces forces broken layout (R-M3-5/8).
        let force_break = self.has_trivia_in(after_open, closer.saturating_add(1));
        // Physical segments: multiline raw carriers reset column (R-M3-6).
        // Do not sum max-segment widths across a carrier newline.
        let mut col = self.col.saturating_add(2); // `{ `
        let mut exceeds = false;
        for (i, item) in items.iter().enumerate() {
            if i > 0 {
                col = col.saturating_add(2); // ", "
            }
            match item {
                RecordItem::Field { name, value } => {
                    col = col.saturating_add(name.name.chars().count() + 2); // "name: "
                    if col > LINE_BUDGET {
                        exceeds = true;
                        break;
                    }
                    if self.advance_col_for_flat_expr(&mut col, value) {
                        exceeds = true;
                        break;
                    }
                }
                RecordItem::Spread(v) => {
                    col = col.saturating_add(3); // "..."
                    if self.advance_col_for_flat_expr(&mut col, v) {
                        exceeds = true;
                        break;
                    }
                }
            }
            if col > LINE_BUDGET {
                exceeds = true;
                break;
            }
        }
        // trailing ` }` plus parent-owned suffix (R-M3-6/8).
        if col.saturating_add(2 + self.parent_owned_suffix) > LINE_BUDGET {
            exceeds = true;
        }
        let broken = force_break || exceeds;
        if !broken {
            self.push_str("{ ")?;
            for (i, item) in items.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                let _ = self.emit_record_item_body(item)?;
            }
            self.push_str(" }")?;
            return Ok(());
        }
        self.push_str("{")?;
        // EOL comments immediately after `{` stay on the opener line.
        self.emit_eol_after(after_open)?;
        self.indent += 1;
        let mut prev_end = after_open;
        for item in items {
            self.force_newline()?;
            // Leading field trivia at element indent (R-M3-5/6).
            // Spread prefixes are element-bounded so a prior `...` cannot be
            // reused for a later spread (R-M3-5).
            let start = match item {
                RecordItem::Field { name, .. } => name.span.start,
                RecordItem::Spread(v) => find_spelling_offset_nearest_before(
                    self.file.text(),
                    prev_end,
                    v.span.start,
                    "...",
                )
                .unwrap_or(v.span.start),
            };
            self.emit_trivia_before(start)?;
            self.prepare_indented_line()?;
            // Broken-record trailing comma is parent-owned for field fitting.
            let prev_suffix = self.parent_owned_suffix;
            self.parent_owned_suffix = 1;
            let after = self.emit_record_item_body_no_leading_from(item, prev_end)?;
            self.parent_owned_suffix = prev_suffix;
            self.emit_trailing_comma_side_aware(after)?;
            prev_end = after;
        }
        // Pre-closer own-line trivia stays inside the record (R-M3-5).
        self.emit_pre_closer_trivia(closer)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str("}")?;
        Ok(())
    }

    /// Dict literal `{ "a": 1, … }` (expression keys; R-DICT-LITERAL).
    fn emit_dict_lit(
        &mut self,
        entries: &[crate::ast::DictLitEntry],
        span: Span,
    ) -> Result<(), FormatError> {
        let open = find_matching_delim_open(
            &self.tokens,
            span.start,
            span.end,
            crate::token::TokenKind::LBrace,
        )
        .or_else(|| find_spelling_offset(self.file.text(), span.start, span.end, "{"))
        .unwrap_or(span.start);
        let close = find_matching_delim_close(
            &self.tokens,
            open,
            span.end,
            crate::token::TokenKind::LBrace,
            crate::token::TokenKind::RBrace,
        )
        .or_else(|| {
            find_spelling_offset_nearest_before(
                self.file.text(),
                open.saturating_add(1),
                span.end,
                "}",
            )
        })
        .unwrap_or(span.end.saturating_sub(1).max(open));
        let after_open = open.saturating_add(1);
        let closer = close.max(after_open);
        if entries.is_empty() {
            if self.has_trivia_in(after_open, closer) {
                self.push_str("{")?;
                self.emit_empty_delimiter_interior(after_open, closer)?;
                self.push_str("}")?;
            } else {
                self.push_str("{}")?;
            }
            return Ok(());
        }
        let force_break = self.has_trivia_in(after_open, closer.saturating_add(1));
        let mut col = self.col.saturating_add(2);
        let mut exceeds = false;
        for (i, e) in entries.iter().enumerate() {
            if i > 0 {
                col = col.saturating_add(2);
            }
            if self.advance_col_for_flat_expr(&mut col, &e.key) {
                exceeds = true;
                break;
            }
            col = col.saturating_add(2); // ": "
            if self.advance_col_for_flat_expr(&mut col, &e.value) {
                exceeds = true;
                break;
            }
            if col > LINE_BUDGET {
                exceeds = true;
                break;
            }
        }
        if col.saturating_add(2 + self.parent_owned_suffix) > LINE_BUDGET {
            exceeds = true;
        }
        let broken = force_break || exceeds;
        if !broken {
            self.push_str("{ ")?;
            for (i, e) in entries.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                self.emit_expr(&e.key, ParentCtx::Root)?;
                self.push_str(": ")?;
                self.emit_expr(&e.value, ParentCtx::Root)?;
            }
            self.push_str(" }")?;
            return Ok(());
        }
        self.push_str("{")?;
        self.emit_eol_after(after_open)?;
        self.indent += 1;
        let mut prev_end = after_open;
        for e in entries {
            self.force_newline()?;
            self.emit_trivia_before(e.key.span.start)?;
            self.prepare_indented_line()?;
            let prev_suffix = self.parent_owned_suffix;
            self.parent_owned_suffix = 1;
            self.emit_expr(&e.key, ParentCtx::Root)?;
            self.emit_side_aware_colon(e.key.span.end, e.value.span.start, |me| {
                me.emit_expr(&e.value, ParentCtx::Root)
            })?;
            self.parent_owned_suffix = prev_suffix;
            self.emit_trailing_comma_side_aware(e.value.span.end)?;
            prev_end = e.value.span.end;
        }
        let _ = prev_end;
        self.emit_pre_closer_trivia(closer)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str("}")?;
        Ok(())
    }

    fn emit_record_item_body(&mut self, item: &RecordItem) -> Result<u32, FormatError> {
        match item {
            RecordItem::Field { name, value } => {
                self.emit_trivia_before(name.span.start)?;
                self.push_str(&name.name)?;
                self.emit_side_aware_colon(name.span.end, value.span.start, |me| {
                    me.emit_expr(value, ParentCtx::Root)
                })?;
                Ok(value.span.end)
            }
            RecordItem::Spread(v) => {
                let spread_off = find_spelling_offset_nearest_before(
                    self.file.text(),
                    v.span.start.saturating_sub(64),
                    v.span.start,
                    "...",
                );
                if let Some(off) = spread_off {
                    self.emit_trivia_before(off)?;
                } else {
                    self.emit_trivia_before(v.span.start)?;
                }
                self.push_str("...")?;
                let after_prefix = spread_off.map(|o| o + 3).unwrap_or(v.span.start);
                if self.has_trivia_in(after_prefix, v.span.start) {
                    let indent_before = self.indent;
                    self.emit_trivia_between(
                        after_prefix,
                        v.span.start,
                        BetweenLayout::AfterOperator,
                    )?;
                    self.emit_expr(v, ParentCtx::Root)?;
                    self.indent = indent_before;
                } else {
                    self.emit_expr(v, ParentCtx::Root)?;
                }
                Ok(v.span.end)
            }
        }
    }

    /// Record field/spread body when leading trivia was already consumed.
    fn emit_record_item_body_no_leading_from(
        &mut self,
        item: &RecordItem,
        region_start: u32,
    ) -> Result<u32, FormatError> {
        match item {
            RecordItem::Field { name, value } => {
                self.push_str(&name.name)?;
                self.emit_side_aware_colon(name.span.end, value.span.start, |me| {
                    me.emit_expr(value, ParentCtx::Root)
                })?;
                Ok(value.span.end)
            }
            RecordItem::Spread(v) => {
                // Leading trivia already consumed by the broken-list path.
                // Element-bounded nearest `...` so prior spreads cannot match.
                let spread_off = find_spelling_offset_nearest_before(
                    self.file.text(),
                    region_start,
                    v.span.start,
                    "...",
                );
                self.push_str("...")?;
                let after_prefix = spread_off.map(|o| o + 3).unwrap_or(v.span.start);
                if self.has_trivia_in(after_prefix, v.span.start) {
                    let indent_before = self.indent;
                    self.emit_trivia_between(
                        after_prefix,
                        v.span.start,
                        BetweenLayout::AfterOperator,
                    )?;
                    self.emit_expr(v, ParentCtx::Root)?;
                    self.indent = indent_before;
                } else {
                    self.emit_expr(v, ParentCtx::Root)?;
                }
                Ok(v.span.end)
            }
        }
    }

    fn emit_pattern(&mut self, p: &Pattern) -> Result<(), FormatError> {
        match &p.kind {
            PatternKind::Wildcard => self.push_str("_")?,
            PatternKind::Binding(n) => self.push_str(n)?,
            PatternKind::Literal(lit) => match lit {
                PatternLit::Int(_) | PatternLit::Str(_) => self.emit_raw_span(p.span)?,
                PatternLit::Bool(b) => self.push_str(if *b { "true" } else { "false" })?,
                PatternLit::Void => self.push_str("void")?,
            },
            PatternKind::Ctor(c) => self.emit_ctor_pattern(c)?,
            PatternKind::Record(r) => self.emit_record_pattern(r)?,
            PatternKind::List(l) => self.emit_list_pattern(l, p.span)?,
            PatternKind::As { inner, name } => {
                self.emit_pattern(inner)?;
                // Side-aware `as` so trivia at the pattern-as boundary is
                // preserved in place (R-M3-5 / parser Skip at `as`).
                let indent_before = self.indent;
                self.emit_infix_op_with_trivia(inner.span.end, name.span.start, "as")?;
                self.push_str(&name.name)?;
                self.indent = indent_before;
            }
            PatternKind::Or(alts) => {
                // `pat | pat | …` with spaces around `|` (R-OR-PATTERN).
                for (i, alt) in alts.iter().enumerate() {
                    if i > 0 {
                        let prev_end = alts[i - 1].span.end;
                        let indent_before = self.indent;
                        self.emit_infix_op_with_trivia(prev_end, alt.span.start, "|")?;
                        self.indent = indent_before;
                    }
                    self.emit_pattern(alt)?;
                }
            }
        }
        Ok(())
    }

    fn emit_list_pattern(&mut self, l: &ast::ListPattern, span: Span) -> Result<(), FormatError> {
        self.push_str("[")?;
        let after_open = span.start.saturating_add(1);
        let closer = span.end.saturating_sub(1).max(after_open);
        if l.elements.is_empty() && l.rest.is_none() {
            self.emit_empty_delimiter_interior(after_open, closer)?;
            self.push_str("]")?;
            return Ok(());
        }
        let mut flat_w = 0usize;
        for (i, e) in l.elements.iter().enumerate() {
            if i > 0 {
                flat_w += 2;
            }
            flat_w += self.measure_flat_pattern(e);
        }
        if let Some(rest) = &l.rest {
            if !l.elements.is_empty() {
                flat_w += 2;
            }
            flat_w += match rest {
                ListRest::Binding(n) => 3 + n.name.chars().count(),
                ListRest::Wildcard(_) => 4,
            };
        }
        // Owner-level interior trivia including pre-closer and leading (R-M3-5/8).
        let force = self.has_trivia_in(after_open, closer.saturating_add(1));
        let broken = force || self.col + 1 + flat_w + 1 > LINE_BUDGET;
        if !broken {
            for (i, e) in l.elements.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                self.emit_pattern(e)?;
            }
            if let Some(rest) = &l.rest {
                if !l.elements.is_empty() {
                    self.push_str(", ")?;
                }
                self.push_str("...")?;
                match rest {
                    ListRest::Binding(n) => self.push_str(&n.name)?,
                    ListRest::Wildcard(_) => self.push_str("_")?,
                }
            }
            self.push_str("]")?;
            return Ok(());
        }
        self.emit_eol_after(after_open)?;
        self.indent += 1;
        for e in &l.elements {
            self.force_newline()?;
            self.emit_trivia_before(e.span.start)?;
            self.prepare_indented_line()?;
            self.emit_pattern(e)?;
            self.emit_trailing_comma_side_aware(e.span.end)?;
        }
        if let Some(rest) = &l.rest {
            self.force_newline()?;
            // Rest prefix is `...`; bind leading trivia to the ellipsis and
            // keep comments between `...` and the rest binding (R-M3-5/9).
            let rest_bind_start = match rest {
                ListRest::Binding(n) => n.span.start,
                ListRest::Wildcard(s) => s.start,
            };
            let list_region_start = after_open;
            let ellipsis = find_spelling_offset_nearest_before(
                self.file.text(),
                list_region_start,
                rest_bind_start,
                "...",
            )
            .unwrap_or(rest_bind_start);
            self.emit_trivia_before(ellipsis)?;
            self.prepare_indented_line()?;
            self.push_str("...")?;
            let after_ellipsis = ellipsis.saturating_add(3);
            if self.has_trivia_in(after_ellipsis, rest_bind_start) {
                let indent_before = self.indent;
                self.emit_trivia_between(
                    after_ellipsis,
                    rest_bind_start,
                    BetweenLayout::AfterOperator,
                )?;
                match rest {
                    ListRest::Binding(n) => self.push_str(&n.name)?,
                    ListRest::Wildcard(_) => self.push_str("_")?,
                }
                self.indent = indent_before;
            } else {
                match rest {
                    ListRest::Binding(n) => self.push_str(&n.name)?,
                    ListRest::Wildcard(_) => self.push_str("_")?,
                }
            }
            let rest_end = match rest {
                ListRest::Binding(n) => n.span.end,
                ListRest::Wildcard(s) => s.end,
            };
            self.emit_trailing_comma_side_aware(rest_end)?;
        }
        self.emit_pre_closer_trivia(closer)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str("]")?;
        Ok(())
    }

    fn emit_ctor_pattern(&mut self, c: &CtorPattern) -> Result<(), FormatError> {
        self.push_str(&c.ctor.name)?;
        if c.args.is_empty() {
            return Ok(());
        }
        let paren = find_matching_delim_open(
            &self.tokens,
            c.ctor.span.end,
            c.span.end,
            crate::token::TokenKind::LParen,
        )
        .unwrap_or(c.ctor.span.end);
        // Parser-legal trivia between constructor name and `(` (R-M3-5/9).
        let indent_before = self.indent;
        self.emit_boundary_trivia_before_delim(c.ctor.span.end, paren)?;
        let after_open = paren.saturating_add(1);
        let closer = find_matching_delim_close(
            &self.tokens,
            paren,
            c.span.end,
            crate::token::TokenKind::LParen,
            crate::token::TokenKind::RParen,
        )
        .unwrap_or(c.span.end.saturating_sub(1));
        let mut flat_w = 0usize;
        for (i, a) in c.args.iter().enumerate() {
            if i > 0 {
                flat_w += 2;
            }
            match a {
                CtorPatternArg::Named { name, pattern } => {
                    flat_w += name.name.chars().count() + 2 + self.measure_flat_pattern(pattern);
                }
                CtorPatternArg::Bare(p) => flat_w += self.measure_flat_pattern(p),
            }
        }
        // Include colon-to-pattern trivia and pre-closer (R-M3-5/8).
        let force = self.has_trivia_in(after_open, closer.saturating_add(1));
        let broken = force || self.col + 1 + flat_w + 1 > LINE_BUDGET;
        self.push_str("(")?;
        if !broken {
            for (i, a) in c.args.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                match a {
                    CtorPatternArg::Named { name, pattern } => {
                        self.push_str(&name.name)?;
                        self.emit_side_aware_colon(name.span.end, pattern.span.start, |me| {
                            me.emit_pattern(pattern)
                        })?;
                    }
                    CtorPatternArg::Bare(p) => self.emit_pattern(p)?,
                }
            }
            self.push_str(")")?;
            self.indent = indent_before;
            return Ok(());
        }
        self.emit_eol_after(after_open)?;
        self.indent += 1;
        for a in &c.args {
            self.force_newline()?;
            match a {
                CtorPatternArg::Named { name, pattern } => {
                    self.emit_trivia_before(name.span.start)?;
                    self.prepare_indented_line()?;
                    self.push_str(&name.name)?;
                    self.emit_side_aware_colon(name.span.end, pattern.span.start, |me| {
                        me.emit_pattern(pattern)
                    })?;
                    self.emit_trailing_comma_side_aware(pattern.span.end)?;
                }
                CtorPatternArg::Bare(p) => {
                    self.emit_trivia_before(p.span.start)?;
                    self.prepare_indented_line()?;
                    self.emit_pattern(p)?;
                    self.emit_trailing_comma_side_aware(p.span.end)?;
                }
            }
        }
        self.emit_pre_closer_trivia(closer)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str(")")?;
        self.indent = indent_before;
        Ok(())
    }

    fn emit_record_pattern(&mut self, r: &RecordPattern) -> Result<(), FormatError> {
        let after_open = r.span.start.saturating_add(1);
        let closer = r.span.end.saturating_sub(1).max(after_open);
        if r.fields.is_empty() {
            if self.has_trivia_in(after_open, closer) {
                self.push_str("{")?;
                self.emit_empty_delimiter_interior(after_open, closer)?;
                self.push_str("}")?;
            } else {
                self.push_str("{}")?;
            }
            return Ok(());
        }
        let mut flat_w = 0usize;
        for (i, f) in r.fields.iter().enumerate() {
            if i > 0 {
                flat_w += 2;
            }
            match f {
                RecordFieldPattern::Pun(n) => flat_w += n.name.chars().count(),
                RecordFieldPattern::Named { name, pattern } => {
                    flat_w += name.name.chars().count() + 2 + self.measure_flat_pattern(pattern);
                }
            }
        }
        let force = self.has_trivia_in(after_open, closer.saturating_add(1));
        // Include parent-owned Keep-mode suffix after `}` (e.g. ` = r` on a
        // block `let` LHS) so a flat pattern cannot overshoot the 80-scalar
        // budget (R-M3-6/8).
        let broken = force || self.col + 2 + flat_w + 2 + self.parent_owned_suffix > LINE_BUDGET;
        if !broken {
            self.push_str("{ ")?;
            for (i, f) in r.fields.iter().enumerate() {
                if i > 0 {
                    self.push_str(", ")?;
                }
                match f {
                    RecordFieldPattern::Pun(n) => self.push_str(&n.name)?,
                    RecordFieldPattern::Named { name, pattern } => {
                        self.push_str(&name.name)?;
                        self.emit_side_aware_colon(name.span.end, pattern.span.start, |me| {
                            me.emit_pattern(pattern)
                        })?;
                    }
                }
            }
            self.push_str(" }")?;
            return Ok(());
        }
        self.push_str("{")?;
        self.emit_eol_after(after_open)?;
        self.indent += 1;
        for f in &r.fields {
            self.force_newline()?;
            match f {
                RecordFieldPattern::Pun(n) => {
                    self.emit_trivia_before(n.span.start)?;
                    self.prepare_indented_line()?;
                    self.push_str(&n.name)?;
                    self.emit_trailing_comma_side_aware(n.span.end)?;
                }
                RecordFieldPattern::Named { name, pattern } => {
                    self.emit_trivia_before(name.span.start)?;
                    self.prepare_indented_line()?;
                    self.push_str(&name.name)?;
                    self.emit_side_aware_colon(name.span.end, pattern.span.start, |me| {
                        me.emit_pattern(pattern)
                    })?;
                    self.emit_trailing_comma_side_aware(pattern.span.end)?;
                }
            }
        }
        self.emit_pre_closer_trivia(closer)?;
        self.indent = self.indent.saturating_sub(1);
        self.force_newline()?;
        self.emit_indent()?;
        self.push_str("}")?;
        Ok(())
    }

    fn emit_template(&mut self, t: &Template) -> Result<(), FormatError> {
        if let Some(tag) = &t.tag {
            match tag {
                TemplateTag::Bare(n) => self.push_str(&n.name)?,
                TemplateTag::Qualified { module, name } => {
                    self.push_str(&module.name)?;
                    self.push_str(".")?;
                    self.push_str(&name.name)?;
                }
            }
        }
        // Raw template carriers from source spans (byte-exact).
        self.emit_raw_span(t.head.span)?;
        for (hole, text) in &t.rest {
            // head.span ends with `${`; hole is a Skip owner (R-M3-5/9).
            // Consume trivia inside the hole before the expression and before
            // the synthesized `}` so comments cannot escape the hole.
            let hole_open = hole.span.start;
            self.emit_trivia_before(hole_open)?;
            if self.col == 0 && self.indent > 0 {
                self.emit_indent()?;
            }
            self.emit_expr(hole, ParentCtx::Root)?;
            // Trivia between hole expression and the hole's closing `}`.
            let text_raw = self.slice(text.span)?.to_string();
            let before_close = if text_raw.starts_with('}') {
                text.span.start
            } else {
                // Middle/tail token starts after `}`; use hole end as bound.
                hole.span.end
            };
            if self.has_trivia_in(hole.span.end, before_close.max(hole.span.end)) {
                self.emit_trivia_between(
                    hole.span.end,
                    before_close.max(hole.span.end),
                    BetweenLayout::BeforeKeyword,
                )?;
            } else {
                let _ = self.emit_eol_after(hole.span.end)?;
            }
            // Closing brace of hole (not part of TemplateMiddle/Tail span).
            if !text_raw.starts_with('}') {
                self.push_str("}")?;
            }
            self.push_str(&text_raw)?;
        }
        Ok(())
    }

    fn emit_raw_literal(&mut self, expr: &Expr) -> Result<(), FormatError> {
        // Provenance-verified literal-token span (PLAN.md): group spans may
        // widen through parentheses and interior trivia; carriers must still
        // be the Int/Float/Str token bytes alone. Group retention is handled
        // by `emit_expr` via `paren_group_spans` (R-M3-9).
        //
        // Strings also require a **value match** (R-JSX desugar invents
        // `Str` nodes whose spans cover non-string source — e.g. tag names
        // and bare attr names). Unmatched strings are synthesized.
        match &expr.kind {
            ExprKind::Str(s) => {
                let raw =
                    string_literal_spelling(self.file.text(), &self.tokens, expr.span, s);
                self.push_str(&raw)?;
                return Ok(());
            }
            ExprKind::Int(_) => {
                let span = literal_token_span_within(&self.tokens, expr.span, |k| {
                    matches!(k, crate::token::TokenKind::Int(_))
                })
                .unwrap_or(expr.span);
                let raw = self.slice(span)?.to_string();
                self.push_str(&raw)?;
            }
            ExprKind::Float(_) => {
                let span = literal_token_span_within(&self.tokens, expr.span, |k| {
                    matches!(k, crate::token::TokenKind::Float(_))
                })
                .unwrap_or(expr.span);
                let raw = self.slice(span)?.to_string();
                self.push_str(&raw)?;
            }
            _ => {
                let raw = self.slice(expr.span)?.to_string();
                self.push_str(&raw)?;
            }
        }
        Ok(())
    }

    fn emit_raw_span(&mut self, span: Span) -> Result<(), FormatError> {
        let raw = self.slice(span)?.to_string();
        self.push_str(&raw)?;
        Ok(())
    }

    fn emit_string_lit(&mut self, lit: &ast::StringLit) -> Result<(), FormatError> {
        // Raw spelling from source (escapes preserved).
        self.emit_raw_span(lit.span)
    }
}
