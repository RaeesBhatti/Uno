//! `textDocument/documentHighlight` — related occurrences under the cursor.
//!
//! **Unified rule:** highlight peers under the **tightest owning scope** for
//! that construct — never “same string in the whole file” for nested kinds.
//!
//! | Kind | Scope |
//! |------|--------|
//! | identifiers | same name (Write at def, Read at use) |
//! | `return` / `panic` | same function/test exit frame |
//! | `produce` | same expression-block frame (`if`/`else` transparent) |
//! | `if` / `else` | same if / else-if / else chain |
//! | `match` / arm `=>` / bar `\|` | **that** match: keyword + arm delimiters |
//! | `await` / `try` / `inspect` / `discard` / `true` / `false` / `void` / `let` | enclosing callable when inside one; else module |
//! | `async` | enclosing function/test header+body (usually one site) |
//! | `import` / `export` / `type` / `function` / `test` / `extern` / `as` | module (file) |

use crate::ast::{self, Block, BlockItem, Decl, ElseBranch, Expr, ExprKind, Module};
use crate::diag::{FileId, SourceFile, SourceFileInput};
use crate::lexer;
use crate::token::{Token, TokenKind};

use super::super::protocol::{
    DocumentHighlight, DocumentHighlightKind, Position, position_to_byte, span_to_range,
};
use super::symbols::collect_name_spans;
use super::{Document, ident_at, try_parse};

/// Document highlights for the token / identifier at `position`.
pub fn document_highlights(doc: &Document, position: Position) -> Vec<DocumentHighlight> {
    let Some(byte) = position_to_byte(&doc.text, position) else {
        return Vec::new();
    };

    let Ok(file) = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "highlight.ono".into(),
        text: doc.text.clone(),
    }) else {
        return Vec::new();
    };
    let lexed = lexer::lex(&file);
    let tokens = lexed.tokens();
    let Some(tok) = token_at(tokens, byte) else {
        return identifier_highlights(doc, byte);
    };

    match &tok.kind {
        // Exit frames
        TokenKind::Return => exit_sibling_highlights(doc, tokens, byte, ExitKind::Return),
        TokenKind::Panic => exit_sibling_highlights(doc, tokens, byte, ExitKind::Panic),
        TokenKind::Produce => exit_sibling_highlights(doc, tokens, byte, ExitKind::Produce),
        // Control construct
        TokenKind::If | TokenKind::Else => if_chain_highlights(doc, tokens, byte),
        TokenKind::Match => match_construct_highlights(doc, tokens, byte),
        // Arm structure of the innermost match containing the cursor.
        TokenKind::FatArrow => match_construct_highlights(doc, tokens, byte),
        TokenKind::Pipe => {
            // `|` is also used in ADT type decls — only treat as match-arm
            // when the cursor sits inside a match expression.
            if try_parse(doc).is_some_and(|p| {
                let mut found = None;
                find_innermost_match(&p.module, byte, &mut found);
                found.is_some()
            }) {
                match_construct_highlights(doc, tokens, byte)
            } else {
                Vec::new()
            }
        }
        // Callable (or module when outside any function/test)
        TokenKind::Await
        | TokenKind::Try
        | TokenKind::Inspect
        | TokenKind::Discard
        | TokenKind::True
        | TokenKind::False
        | TokenKind::Void
        | TokenKind::Let => callable_or_module_keyword_highlights(doc, tokens, byte, &tok.kind),
        TokenKind::Async => async_keyword_highlights(doc, tokens, byte),
        // Module-level declarations
        TokenKind::Import
        | TokenKind::Export
        | TokenKind::Type
        | TokenKind::Function
        | TokenKind::Test
        | TokenKind::Extern
        | TokenKind::As => same_kind_in_range(
            doc,
            tokens,
            0,
            doc.text.len() as u32,
            &tok.kind,
            DocumentHighlightKind::Text,
        ),
        TokenKind::LowerIdent(_) | TokenKind::UpperIdent(_) => identifier_highlights(doc, byte),
        _ => Vec::new(),
    }
}

/// Which exit keyword family to group as siblings.
#[derive(Clone, Copy, PartialEq, Eq)]
enum ExitKind {
    /// `return` — function/test body frame.
    Return,
    /// `panic` — same frame as return, separate keyword group.
    Panic,
    /// `produce` — expression-block frame (`if`/`else` transparent).
    Produce,
}

/// Byte span of one exit frame.
#[derive(Clone, Copy, PartialEq, Eq)]
struct Frame {
    start: u32,
    end: u32,
}

fn token_at(tokens: &[Token], byte: u32) -> Option<&Token> {
    tokens
        .iter()
        .find(|t| {
            !matches!(t.kind, TokenKind::Eof | TokenKind::Newline)
                && t.span.start <= byte
                && byte < t.span.end
        })
        .or_else(|| {
            // Cursor often sits just after a token.
            tokens.iter().rev().find(|t| {
                !matches!(t.kind, TokenKind::Eof | TokenKind::Newline)
                    && t.span.end == byte
                    && t.span.start < t.span.end
            })
        })
}

fn token_kind_eq(a: &TokenKind, b: &TokenKind) -> bool {
    std::mem::discriminant(a) == std::mem::discriminant(b)
}

fn highlight_range(
    doc: &Document,
    start: u32,
    end: u32,
    kind: DocumentHighlightKind,
) -> DocumentHighlight {
    DocumentHighlight {
        range: span_to_range(&doc.text, start, end),
        kind: Some(kind),
    }
}

fn same_kind_in_range(
    doc: &Document,
    tokens: &[Token],
    range_start: u32,
    range_end: u32,
    kind: &TokenKind,
    hl_kind: DocumentHighlightKind,
) -> Vec<DocumentHighlight> {
    let mut out = Vec::new();
    for t in tokens {
        if t.span.start < range_start || t.span.end > range_end {
            continue;
        }
        if token_kind_eq(&t.kind, kind) {
            out.push(highlight_range(doc, t.span.start, t.span.end, hl_kind));
        }
    }
    out
}

fn span_contains(start: u32, end: u32, byte: u32) -> bool {
    start <= byte && byte < end.max(start.saturating_add(1))
}

// ═══════════════════════ exit-sibling highlights ═══════════════════════

fn exit_sibling_highlights(
    doc: &Document,
    tokens: &[Token],
    byte: u32,
    kind: ExitKind,
) -> Vec<DocumentHighlight> {
    let Some(parsed) = try_parse(doc) else {
        let tok_kind = match kind {
            ExitKind::Return => TokenKind::Return,
            ExitKind::Panic => TokenKind::Panic,
            ExitKind::Produce => TokenKind::Produce,
        };
        return same_kind_in_range(
            doc,
            tokens,
            0,
            doc.text.len() as u32,
            &tok_kind,
            DocumentHighlightKind::Text,
        );
    };

    let mut sites: Vec<(u32, u32, Frame)> = Vec::new();
    collect_exit_sites(&parsed.module, kind, &mut sites);

    // Prefer the site whose keyword span contains the cursor; use its frame.
    let Some((_, _, target_frame)) = sites
        .iter()
        .filter(|(ks, ke, _)| span_contains(*ks, *ke, byte))
        .min_by_key(|(ks, ke, _)| ke.saturating_sub(*ks))
        .copied()
        .or_else(|| {
            sites
                .iter()
                .filter(|(_, _, f)| span_contains(f.start, f.end, byte))
                .min_by_key(|(_, _, f)| f.end.saturating_sub(f.start))
                .copied()
        })
    else {
        if let Some(tok) = token_at(tokens, byte) {
            return vec![highlight_range(
                doc,
                tok.span.start,
                tok.span.end,
                DocumentHighlightKind::Text,
            )];
        }
        return Vec::new();
    };

    let mut out = Vec::new();
    for (ks, ke, frame) in sites {
        if frame == target_frame {
            out.push(highlight_range(doc, ks, ke, DocumentHighlightKind::Text));
        }
    }
    out.sort_by_key(|h| (h.range.start.line, h.range.start.character));
    out.dedup_by(|a, b| a.range == b.range);
    out
}

/// Active frames while walking the AST.
struct FrameStack {
    /// Innermost function/test body (`return` / `panic` exit target).
    return_frame: Option<Frame>,
    /// Innermost non-if expression block (`produce` exit target).
    produce_frame: Option<Frame>,
}

fn collect_exit_sites(module: &Module, kind: ExitKind, sites: &mut Vec<(u32, u32, Frame)>) {
    let mut stack = FrameStack {
        return_frame: None,
        produce_frame: None,
    };
    for decl in &module.decls {
        match decl {
            Decl::Function(f) => {
                let prev = stack.return_frame;
                stack.return_frame = Some(Frame {
                    start: f.body.span.start,
                    end: f.body.span.end,
                });
                // Function body is a statement block — no produce frame.
                walk_block_exits(
                    &f.body, /*is_produce_frame*/ false, kind, &mut stack, sites,
                );
                stack.return_frame = prev;
            }
            Decl::Test(t) => {
                let prev = stack.return_frame;
                stack.return_frame = Some(Frame {
                    start: t.body.span.start,
                    end: t.body.span.end,
                });
                walk_block_exits(&t.body, false, kind, &mut stack, sites);
                stack.return_frame = prev;
            }
            Decl::Let(l) => walk_expr_exits(&l.value, kind, &mut stack, sites),
            _ => {}
        }
    }
}

fn walk_block_exits(
    block: &Block,
    is_produce_frame: bool,
    kind: ExitKind,
    stack: &mut FrameStack,
    sites: &mut Vec<(u32, u32, Frame)>,
) {
    let prev_produce = stack.produce_frame;
    if is_produce_frame {
        stack.produce_frame = Some(Frame {
            start: block.span.start,
            end: block.span.end,
        });
    }
    for item in &block.items {
        match item {
            BlockItem::Let(l) => walk_expr_exits(&l.value, kind, stack, sites),
            BlockItem::Expr(e) => walk_expr_exits(e, kind, stack, sites),
        }
    }
    stack.produce_frame = prev_produce;
}

fn walk_if_exits(
    ifx: &ast::IfExpr,
    kind: ExitKind,
    stack: &mut FrameStack,
    sites: &mut Vec<(u32, u32, Frame)>,
) {
    walk_expr_exits(&ifx.cond, kind, stack, sites);

    // if/else braces are transparent: early-exit produce/return still operate
    // at the outer frame. When there is no outer produce frame (value-if as a
    // function result), invent one covering the whole if-chain so both arms
    // group as siblings.
    let prev_produce = stack.produce_frame;
    if stack.produce_frame.is_none() && kind == ExitKind::Produce {
        let (start, end) = if_expr_byte_range(ifx);
        stack.produce_frame = Some(Frame { start, end });
    }

    walk_block_exits(
        &ifx.then, /*is_produce_frame*/ false, kind, stack, sites,
    );
    match &ifx.else_ {
        Some(ElseBranch::Block(b)) => {
            walk_block_exits(b, false, kind, stack, sites);
        }
        Some(ElseBranch::If(inner)) => walk_if_exits(inner, kind, stack, sites),
        None => {}
    }

    stack.produce_frame = prev_produce;
}

fn walk_expr_exits(
    expr: &Expr,
    kind: ExitKind,
    stack: &mut FrameStack,
    sites: &mut Vec<(u32, u32, Frame)>,
) {
    match &expr.kind {
        ExprKind::Return(inner) => {
            if kind == ExitKind::Return {
                if let Some(frame) = stack.return_frame {
                    if let Some((ks, ke)) = keyword_span_for(expr, "return") {
                        sites.push((ks, ke, frame));
                    }
                }
            }
            walk_expr_exits(inner, kind, stack, sites);
        }
        ExprKind::Panic(inner) => {
            if kind == ExitKind::Panic {
                if let Some(frame) = stack.return_frame {
                    if let Some((ks, ke)) = keyword_span_for(expr, "panic") {
                        sites.push((ks, ke, frame));
                    }
                }
            }
            walk_expr_exits(inner, kind, stack, sites);
        }
        ExprKind::Produce(inner) => {
            if kind == ExitKind::Produce {
                if let Some(frame) = stack.produce_frame {
                    if let Some((ks, ke)) = keyword_span_for(expr, "produce") {
                        sites.push((ks, ke, frame));
                    }
                }
            }
            walk_expr_exits(inner, kind, stack, sites);
        }
        ExprKind::Block(b) => {
            // Standalone `{ … }` is a produce frame.
            walk_block_exits(b, /*is_produce_frame*/ true, kind, stack, sites);
        }
        ExprKind::If(i) => walk_if_exits(i, kind, stack, sites),
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            walk_expr_exits(scrutinee, kind, stack, sites);
            for arm in arms {
                if let Some(g) = &arm.guard {
                    walk_expr_exits(g, kind, stack, sites);
                }
                // Braced arm body = produce frame. Bare arm = no new frame.
                match &arm.body.kind {
                    ExprKind::Block(b) => {
                        walk_block_exits(b, /*is_produce_frame*/ true, kind, stack, sites);
                    }
                    _ => walk_expr_exits(&arm.body, kind, stack, sites),
                }
            }
        }
        ExprKind::Lambda { body, .. } => {
            // Lambda value is its body; braced body is a produce frame.
            match &body.kind {
                ExprKind::Block(b) => walk_block_exits(b, true, kind, stack, sites),
                _ => walk_expr_exits(body, kind, stack, sites),
            }
        }
        ExprKind::Call { callee, args } => {
            walk_expr_exits(callee, kind, stack, sites);
            for a in args {
                match a {
                    ast::Arg::Labeled { value, .. }
                    | ast::Arg::Bare(value)
                    | ast::Arg::Spread(value) => walk_expr_exits(value, kind, stack, sites),
                }
            }
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            walk_expr_exits(lhs, kind, stack, sites);
            walk_expr_exits(rhs, kind, stack, sites);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            walk_expr_exits(cond, kind, stack, sites);
            walk_expr_exits(then_branch, kind, stack, sites);
            walk_expr_exits(else_branch, kind, stack, sites);
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Inspect(operand)
        | ExprKind::Discard(operand) => walk_expr_exits(operand, kind, stack, sites),
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => {
            walk_expr_exits(base, kind, stack, sites);
        }
        ExprKind::Index { base, index } => {
            walk_expr_exits(base, kind, stack, sites);
            walk_expr_exits(index, kind, stack, sites);
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                walk_expr_exits(&e.key, kind, stack, sites);
                walk_expr_exits(&e.value, kind, stack, sites);
            }
        }
        ExprKind::Record(items) => {
            for it in items {
                match it {
                    ast::RecordItem::Field { value, .. } | ast::RecordItem::Spread(value) => {
                        walk_expr_exits(value, kind, stack, sites);
                    }
                }
            }
        }
        ExprKind::List(els) => {
            for e in els {
                walk_expr_exits(e, kind, stack, sites);
            }
        }
        ExprKind::Template(t) => {
            for (hole, _) in &t.rest {
                walk_expr_exits(hole, kind, stack, sites);
            }
        }
        _ => {}
    }
}

/// Keyword token span for a `return` / `produce` / `panic` expr.
/// AST node span covers `return e` whole; keyword is the prefix word.
fn keyword_span_for(expr: &Expr, word: &str) -> Option<(u32, u32)> {
    let start = expr.span.start;
    let end = start + word.len() as u32;
    if end <= expr.span.end {
        Some((start, end))
    } else {
        None
    }
}

// ═══════════════════════ callable / module / match construct ═══════════════════════

/// Body span of the innermost function/test containing `byte`.
fn enclosing_callable_body_span(module: &Module, byte: u32) -> Option<(u32, u32)> {
    for decl in &module.decls {
        match decl {
            Decl::Function(f) => {
                if span_contains(f.span.start, f.span.end, byte)
                    || span_contains(f.body.span.start, f.body.span.end, byte)
                {
                    return Some((f.body.span.start, f.body.span.end));
                }
            }
            Decl::Test(t) => {
                if span_contains(t.span.start, t.span.end, byte)
                    || span_contains(t.body.span.start, t.body.span.end, byte)
                {
                    return Some((t.body.span.start, t.body.span.end));
                }
            }
            _ => {}
        }
    }
    None
}

/// Full declaration span (header + body) for async / header keywords.
fn enclosing_callable_decl_span(module: &Module, byte: u32) -> Option<(u32, u32)> {
    for decl in &module.decls {
        match decl {
            Decl::Function(f)
                if span_contains(f.span.start, f.span.end, byte)
                    || span_contains(f.body.span.start, f.body.span.end, byte) =>
            {
                return Some((f.span.start, f.span.end.max(f.body.span.end)));
            }
            Decl::Test(t)
                if span_contains(t.span.start, t.span.end, byte)
                    || span_contains(t.body.span.start, t.body.span.end, byte) =>
            {
                return Some((t.span.start, t.span.end.max(t.body.span.end)));
            }
            _ => {}
        }
    }
    None
}

/// `await` / `try` / `inspect` / `discard` / bools / `void` / `let`:
/// peers in the enclosing callable; module-wide only when outside any callable.
fn callable_or_module_keyword_highlights(
    doc: &Document,
    tokens: &[Token],
    byte: u32,
    kind: &TokenKind,
) -> Vec<DocumentHighlight> {
    let Some(parsed) = try_parse(doc) else {
        // Degraded: prefer not whole-file — still use full buffer if unparsed.
        return same_kind_in_range(
            doc,
            tokens,
            0,
            doc.text.len() as u32,
            kind,
            DocumentHighlightKind::Text,
        );
    };
    let (start, end) = enclosing_callable_body_span(&parsed.module, byte)
        .or_else(|| enclosing_callable_decl_span(&parsed.module, byte))
        .unwrap_or((0, doc.text.len() as u32));
    same_kind_in_range(doc, tokens, start, end, kind, DocumentHighlightKind::Text)
}

/// `async` — only sites in the enclosing function/test (typically one header).
fn async_keyword_highlights(doc: &Document, tokens: &[Token], byte: u32) -> Vec<DocumentHighlight> {
    let Some(parsed) = try_parse(doc) else {
        if let Some(tok) = token_at(tokens, byte) {
            return vec![highlight_range(
                doc,
                tok.span.start,
                tok.span.end,
                DocumentHighlightKind::Text,
            )];
        }
        return Vec::new();
    };
    let Some((start, end)) = enclosing_callable_decl_span(&parsed.module, byte) else {
        if let Some(tok) = token_at(tokens, byte) {
            return vec![highlight_range(
                doc,
                tok.span.start,
                tok.span.end,
                DocumentHighlightKind::Text,
            )];
        }
        return Vec::new();
    };
    same_kind_in_range(
        doc,
        tokens,
        start,
        end,
        &TokenKind::Async,
        DocumentHighlightKind::Text,
    )
}

/// Innermost match containing the cursor: `match` keyword + arm delimiters
/// (`=>` per arm, leading `|` for bar-form arms).
fn match_construct_highlights(
    doc: &Document,
    tokens: &[Token],
    byte: u32,
) -> Vec<DocumentHighlight> {
    let Some(parsed) = try_parse(doc) else {
        if let Some(tok) = token_at(tokens, byte) {
            return vec![highlight_range(
                doc,
                tok.span.start,
                tok.span.end,
                DocumentHighlightKind::Text,
            )];
        }
        return Vec::new();
    };
    let mut found: Option<MatchSite> = None;
    find_innermost_match(&parsed.module, byte, &mut found);
    let Some(site) = found else {
        if let Some(tok) = token_at(tokens, byte) {
            return vec![highlight_range(
                doc,
                tok.span.start,
                tok.span.end,
                DocumentHighlightKind::Text,
            )];
        }
        return Vec::new();
    };

    let mut out = Vec::new();

    // `match` keyword
    if let Some(t) = last_token_before(tokens, site.scrutinee_start.saturating_add(1), |k| {
        matches!(k, TokenKind::Match)
    }) {
        if t.span.start >= site.expr_start && t.span.start <= site.expr_start.saturating_add(8) {
            out.push(highlight_range(
                doc,
                t.span.start,
                t.span.end,
                DocumentHighlightKind::Text,
            ));
        }
    }
    if out.is_empty() {
        if let Some(t) = tokens
            .iter()
            .find(|t| matches!(t.kind, TokenKind::Match) && t.span.start == site.expr_start)
        {
            out.push(highlight_range(
                doc,
                t.span.start,
                t.span.end,
                DocumentHighlightKind::Text,
            ));
        }
    }

    // Arm structure: `=>` before each body; optional leading `|` before each pattern.
    for arm in &site.arms {
        if let Some(t) = last_token_before(tokens, arm.body_start.saturating_add(1), |k| {
            matches!(k, TokenKind::FatArrow)
        }) {
            if t.span.start >= site.expr_start && t.span.end <= site.expr_end {
                out.push(highlight_range(
                    doc,
                    t.span.start,
                    t.span.end,
                    DocumentHighlightKind::Text,
                ));
            }
        }
        if let Some(t) = last_token_before(tokens, arm.pattern_start.saturating_add(1), |k| {
            matches!(k, TokenKind::Pipe)
        }) {
            // Leading bar only when it sits inside this match and immediately
            // before the pattern (bar-form arms / multi-arm `|`).
            if t.span.start >= site.expr_start
                && t.span.end <= site.expr_end
                && t.span.end <= arm.pattern_start.saturating_add(1)
                && arm.pattern_start.saturating_sub(t.span.end) <= 4
            {
                out.push(highlight_range(
                    doc,
                    t.span.start,
                    t.span.end,
                    DocumentHighlightKind::Text,
                ));
            }
        }
    }

    out.sort_by_key(|h| (h.range.start.line, h.range.start.character));
    out.dedup_by(|a, b| a.range == b.range);
    out
}

#[derive(Clone)]
struct MatchArmMarks {
    pattern_start: u32,
    body_start: u32,
}

#[derive(Clone)]
struct MatchSite {
    expr_start: u32,
    expr_end: u32,
    scrutinee_start: u32,
    arms: Vec<MatchArmMarks>,
}

fn find_innermost_match(module: &Module, byte: u32, out: &mut Option<MatchSite>) {
    for decl in &module.decls {
        match decl {
            Decl::Function(f) => walk_block_for_match(&f.body, byte, out),
            Decl::Test(t) => walk_block_for_match(&t.body, byte, out),
            Decl::Let(l) => walk_expr_for_match(&l.value, byte, out),
            _ => {}
        }
    }
}

fn walk_block_for_match(block: &Block, byte: u32, out: &mut Option<MatchSite>) {
    for item in &block.items {
        match item {
            BlockItem::Let(l) => walk_expr_for_match(&l.value, byte, out),
            BlockItem::Expr(e) => walk_expr_for_match(e, byte, out),
        }
    }
}

fn walk_expr_for_match(expr: &Expr, byte: u32, out: &mut Option<MatchSite>) {
    match &expr.kind {
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            if span_contains(expr.span.start, expr.span.end, byte) {
                let site = MatchSite {
                    expr_start: expr.span.start,
                    expr_end: expr.span.end,
                    scrutinee_start: scrutinee.span.start,
                    arms: arms
                        .iter()
                        .map(|a| MatchArmMarks {
                            pattern_start: a.pattern.span.start,
                            body_start: a.body.span.start,
                        })
                        .collect(),
                };
                let tighter = out.as_ref().map_or(true, |prev| {
                    (site.expr_end - site.expr_start) <= (prev.expr_end - prev.expr_start)
                });
                if tighter {
                    *out = Some(site);
                }
            }
            walk_expr_for_match(scrutinee, byte, out);
            for arm in arms {
                if let Some(g) = &arm.guard {
                    walk_expr_for_match(g, byte, out);
                }
                walk_expr_for_match(&arm.body, byte, out);
            }
        }
        ExprKind::Block(b) => walk_block_for_match(b, byte, out),
        ExprKind::If(i) => walk_if_for_match(i, byte, out),
        ExprKind::Lambda { body, .. } => walk_expr_for_match(body, byte, out),
        ExprKind::Call { callee, args } => {
            walk_expr_for_match(callee, byte, out);
            for a in args {
                match a {
                    ast::Arg::Labeled { value, .. }
                    | ast::Arg::Bare(value)
                    | ast::Arg::Spread(value) => walk_expr_for_match(value, byte, out),
                }
            }
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            walk_expr_for_match(lhs, byte, out);
            walk_expr_for_match(rhs, byte, out);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            walk_expr_for_match(cond, byte, out);
            walk_expr_for_match(then_branch, byte, out);
            walk_expr_for_match(else_branch, byte, out);
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand)
        | ExprKind::Discard(operand) => walk_expr_for_match(operand, byte, out),
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => {
            walk_expr_for_match(base, byte, out);
        }
        ExprKind::Index { base, index } => {
            walk_expr_for_match(base, byte, out);
            walk_expr_for_match(index, byte, out);
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                walk_expr_for_match(&e.key, byte, out);
                walk_expr_for_match(&e.value, byte, out);
            }
        }
        ExprKind::Record(items) => {
            for it in items {
                match it {
                    ast::RecordItem::Field { value, .. } | ast::RecordItem::Spread(value) => {
                        walk_expr_for_match(value, byte, out);
                    }
                }
            }
        }
        ExprKind::List(els) => {
            for e in els {
                walk_expr_for_match(e, byte, out);
            }
        }
        ExprKind::Template(t) => {
            for (hole, _) in &t.rest {
                walk_expr_for_match(hole, byte, out);
            }
        }
        _ => {}
    }
}

fn walk_if_for_match(i: &ast::IfExpr, byte: u32, out: &mut Option<MatchSite>) {
    walk_expr_for_match(&i.cond, byte, out);
    walk_block_for_match(&i.then, byte, out);
    match &i.else_ {
        Some(ElseBranch::Block(b)) => walk_block_for_match(b, byte, out),
        Some(ElseBranch::If(inner)) => walk_if_for_match(inner, byte, out),
        None => {}
    }
}

// ═══════════════════════ if / else chain ═══════════════════════

fn if_chain_highlights(doc: &Document, tokens: &[Token], byte: u32) -> Vec<DocumentHighlight> {
    let Some(parsed) = try_parse(doc) else {
        if let Some(tok) = token_at(tokens, byte) {
            return vec![highlight_range(
                doc,
                tok.span.start,
                tok.span.end,
                DocumentHighlightKind::Text,
            )];
        }
        return Vec::new();
    };
    let mut chain: Option<ast::IfExpr> = None;
    find_if_chain(&parsed.module, byte, &mut chain);
    let Some(ifx) = chain else {
        if let Some(tok) = token_at(tokens, byte) {
            return vec![highlight_range(
                doc,
                tok.span.start,
                tok.span.end,
                DocumentHighlightKind::Text,
            )];
        }
        return Vec::new();
    };
    let mut out = Vec::new();
    collect_if_chain_keyword_highlights(doc, tokens, &ifx, &mut out);
    out
}

fn find_if_chain(module: &Module, byte: u32, out: &mut Option<ast::IfExpr>) {
    for decl in &module.decls {
        match decl {
            Decl::Function(f) => walk_block_for_if(&f.body, byte, out),
            Decl::Test(t) => walk_block_for_if(&t.body, byte, out),
            Decl::Let(l) => walk_expr_for_if(&l.value, byte, out),
            _ => {}
        }
    }
}

fn walk_block_for_if(block: &Block, byte: u32, out: &mut Option<ast::IfExpr>) {
    for item in &block.items {
        match item {
            BlockItem::Let(l) => walk_expr_for_if(&l.value, byte, out),
            BlockItem::Expr(e) => walk_expr_for_if(e, byte, out),
        }
    }
}

fn walk_expr_for_if(expr: &Expr, byte: u32, out: &mut Option<ast::IfExpr>) {
    match &expr.kind {
        ExprKind::If(i) => {
            if if_expr_contains(i, byte) {
                *out = Some(i.clone());
            }
            walk_block_for_if(&i.then, byte, out);
            match &i.else_ {
                Some(ElseBranch::Block(b)) => walk_block_for_if(b, byte, out),
                Some(ElseBranch::If(inner)) => walk_else_if_bodies(inner, byte, out),
                None => {}
            }
        }
        ExprKind::Block(b) => walk_block_for_if(b, byte, out),
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            walk_expr_for_if(scrutinee, byte, out);
            for arm in arms {
                walk_expr_for_if(&arm.body, byte, out);
                if let Some(g) = &arm.guard {
                    walk_expr_for_if(g, byte, out);
                }
            }
        }
        ExprKind::Lambda { body, .. } => walk_expr_for_if(body, byte, out),
        ExprKind::Call { callee, args } => {
            walk_expr_for_if(callee, byte, out);
            for a in args {
                match a {
                    ast::Arg::Labeled { value, .. }
                    | ast::Arg::Bare(value)
                    | ast::Arg::Spread(value) => walk_expr_for_if(value, byte, out),
                }
            }
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            walk_expr_for_if(lhs, byte, out);
            walk_expr_for_if(rhs, byte, out);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            walk_expr_for_if(cond, byte, out);
            walk_expr_for_if(then_branch, byte, out);
            walk_expr_for_if(else_branch, byte, out);
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand)
        | ExprKind::Discard(operand) => walk_expr_for_if(operand, byte, out),
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => {
            walk_expr_for_if(base, byte, out)
        }
        ExprKind::Index { base, index } => {
            walk_expr_for_if(base, byte, out);
            walk_expr_for_if(index, byte, out);
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                walk_expr_for_if(&e.key, byte, out);
                walk_expr_for_if(&e.value, byte, out);
            }
        }
        ExprKind::Record(items) => {
            for it in items {
                match it {
                    ast::RecordItem::Field { value, .. } | ast::RecordItem::Spread(value) => {
                        walk_expr_for_if(value, byte, out)
                    }
                }
            }
        }
        ExprKind::List(els) => {
            for e in els {
                walk_expr_for_if(e, byte, out);
            }
        }
        ExprKind::Template(t) => {
            for (hole, _) in &t.rest {
                walk_expr_for_if(hole, byte, out);
            }
        }
        _ => {}
    }
}

fn walk_else_if_bodies(inner: &ast::IfExpr, byte: u32, out: &mut Option<ast::IfExpr>) {
    walk_block_for_if(&inner.then, byte, out);
    match &inner.else_ {
        Some(ElseBranch::Block(b)) => walk_block_for_if(b, byte, out),
        Some(ElseBranch::If(n)) => walk_else_if_bodies(n, byte, out),
        None => {}
    }
}

fn if_expr_contains(i: &ast::IfExpr, byte: u32) -> bool {
    let (start, end) = if_expr_byte_range(i);
    span_contains(start, end, byte)
}

fn if_expr_byte_range(i: &ast::IfExpr) -> (u32, u32) {
    let start = i.cond.span.start.saturating_sub(8);
    let end = match &i.else_ {
        None => i.then.span.end,
        Some(ElseBranch::Block(b)) => b.span.end,
        Some(ElseBranch::If(inner)) => if_expr_byte_range(inner).1,
    };
    (start, end)
}

fn collect_if_chain_keyword_highlights(
    doc: &Document,
    tokens: &[Token],
    ifx: &ast::IfExpr,
    out: &mut Vec<DocumentHighlight>,
) {
    if let Some(t) = last_token_before(tokens, ifx.cond.span.start, |k| matches!(k, TokenKind::If))
    {
        out.push(highlight_range(
            doc,
            t.span.start,
            t.span.end,
            DocumentHighlightKind::Text,
        ));
    }
    match &ifx.else_ {
        None => {}
        Some(ElseBranch::Block(b)) => {
            if let Some(t) =
                last_token_before(tokens, b.span.start, |k| matches!(k, TokenKind::Else))
            {
                out.push(highlight_range(
                    doc,
                    t.span.start,
                    t.span.end,
                    DocumentHighlightKind::Text,
                ));
            }
        }
        Some(ElseBranch::If(inner)) => {
            if let Some(t) = last_token_before(tokens, inner.cond.span.start, |k| {
                matches!(k, TokenKind::Else)
            }) {
                out.push(highlight_range(
                    doc,
                    t.span.start,
                    t.span.end,
                    DocumentHighlightKind::Text,
                ));
            }
            collect_if_chain_keyword_highlights(doc, tokens, inner, out);
        }
    }
}

fn last_token_before<'a, F>(tokens: &'a [Token], before: u32, pred: F) -> Option<&'a Token>
where
    F: Fn(&TokenKind) -> bool,
{
    tokens
        .iter()
        .rev()
        .find(|t| t.span.end <= before && pred(&t.kind))
}

// ═══════════════════════ identifiers ═══════════════════════

fn identifier_highlights(doc: &Document, byte: u32) -> Vec<DocumentHighlight> {
    let Some(ident) = ident_at(&doc.text, byte) else {
        return Vec::new();
    };
    let Some(parsed) = try_parse(doc) else {
        return Vec::new();
    };
    let def = find_name_def_span(&parsed.module, &ident.name);
    let mut spans = Vec::new();
    collect_name_spans(&parsed.module, &ident.name, &mut spans);
    let mut out = Vec::new();
    for (start, end) in spans {
        let kind = if def == Some((start, end)) {
            DocumentHighlightKind::Write
        } else {
            DocumentHighlightKind::Read
        };
        out.push(highlight_range(doc, start, end, kind));
    }
    out
}

fn find_name_def_span(module: &Module, name: &str) -> Option<(u32, u32)> {
    for decl in &module.decls {
        match decl {
            Decl::Function(f) if f.name.name == name => {
                return Some((f.name.span.start, f.name.span.end));
            }
            Decl::Let(l) if l.name.name == name => {
                return Some((l.name.span.start, l.name.span.end));
            }
            Decl::TypeAdt(t) if t.name.name == name => {
                return Some((t.name.span.start, t.name.span.end));
            }
            Decl::TypeAbstract(t) if t.name.name == name => {
                return Some((t.name.span.start, t.name.span.end));
            }
            _ => {}
        }
    }
    None
}
