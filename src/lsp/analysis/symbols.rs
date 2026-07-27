//! Find-all-references and rename for open workspace buffers.
//!
//! Strategy: resolve the identifier under the cursor, walk every open
//! document's parse tree, and collect textual name occurrences that match.
//! This is intentionally name-based (not full binding resolution) — same-file
//! and multi-file open-buffer coverage is the goal; cross-module precision
//! beyond open buffers is best-effort.

use std::collections::BTreeMap;

use crate::ast::{
    self, Block, BlockItem, Decl, Expr, ExprKind, LetLhs, Module, Pattern, PatternKind, TypeExpr,
    TypeExprKind,
};

use super::super::protocol::{
    Location, Position, Range, TextEdit, WorkspaceEdit, position_to_byte, span_to_range,
};
use super::{Document, DocumentStore, ident_at, try_parse};

/// Find references to the symbol at `position` across open documents.
pub fn references(
    store: &DocumentStore,
    uri: &str,
    position: Position,
    include_declaration: bool,
) -> Vec<Location> {
    let Some(doc) = store.get(uri) else {
        return Vec::new();
    };
    let Some(byte) = position_to_byte(&doc.text, position) else {
        return Vec::new();
    };
    let Some(ident) = ident_at(&doc.text, byte) else {
        return Vec::new();
    };

    // Prefer definition span in the origin file so we can exclude it when asked.
    let def_span = try_parse(doc).and_then(|p| super::find_def_span(&p.module, &ident.name));

    let mut out = Vec::new();
    for other in store.documents() {
        let Some(parsed) = try_parse(other) else {
            continue;
        };
        let mut spans = Vec::new();
        collect_name_spans(&parsed.module, &ident.name, &mut spans);
        for (start, end) in spans {
            if other.uri == uri {
                if let Some((ds, de)) = def_span {
                    if start == ds && end == de && !include_declaration {
                        continue;
                    }
                }
            }
            out.push(Location {
                uri: other.uri.clone(),
                range: span_to_range(&other.text, start, end),
            });
        }
    }
    out
}

/// Prepare rename: return the range of the identifier under the cursor, or `None`.
pub fn prepare_rename(doc: &Document, position: Position) -> Option<Range> {
    let byte = position_to_byte(&doc.text, position)?;
    let ident = ident_at(&doc.text, byte)?;
    // Keywords are not renamable.
    if is_keyword(&ident.name) {
        return None;
    }
    Some(span_to_range(&doc.text, ident.start, ident.end))
}

/// Rename the symbol at `position` to `new_name` across open documents.
pub fn rename(
    store: &DocumentStore,
    uri: &str,
    position: Position,
    new_name: &str,
) -> Option<WorkspaceEdit> {
    if new_name.is_empty() || !is_valid_ident(new_name) {
        return None;
    }
    let locs = references(store, uri, position, true);
    if locs.is_empty() {
        return None;
    }
    let mut changes: BTreeMap<String, Vec<TextEdit>> = BTreeMap::new();
    for loc in locs {
        changes.entry(loc.uri).or_default().push(TextEdit {
            range: loc.range,
            new_text: new_name.to_string(),
        });
    }
    // Sort edits reverse-by-position so clients applying sequentially stay safe.
    for edits in changes.values_mut() {
        edits.sort_by(|a, b| {
            b.range
                .start
                .line
                .cmp(&a.range.start.line)
                .then(b.range.start.character.cmp(&a.range.start.character))
        });
    }
    Some(WorkspaceEdit { changes })
}

fn is_keyword(name: &str) -> bool {
    matches!(
        name,
        "let"
            | "function"
            | "type"
            | "export"
            | "import"
            | "as"
            | "if"
            | "else"
            | "match"
            | "return"
            | "produce"
            | "async"
            | "await"
            | "try"
            | "extern"
            | "test"
            | "panic"
            | "inspect"
            | "true"
            | "false"
            | "void"
            | "private"
            | "from"
    )
}

fn is_valid_ident(name: &str) -> bool {
    let mut chars = name.chars();
    let Some(first) = chars.next() else {
        return false;
    };
    if !(first.is_ascii_alphabetic() || first == '_') {
        return false;
    }
    chars.all(|c| c.is_ascii_alphanumeric() || c == '_')
}

// ─────────────────────────── AST name collection ───────────────────────────

/// Collect all spans of `name` in `module` (declarations and references).
pub(crate) fn collect_name_spans(module: &Module, name: &str, out: &mut Vec<(u32, u32)>) {
    for imp in &module.imports {
        match &imp.kind {
            ast::ImportKind::Alias(a) if a.name == name => {
                out.push((a.span.start, a.span.end));
            }
            ast::ImportKind::Named(items) => {
                for item in items {
                    match item {
                        ast::ImportItem::Type(n) | ast::ImportItem::Ctor(n) if n.name == name => {
                            out.push((n.span.start, n.span.end));
                        }
                        _ => {}
                    }
                }
            }
            _ => {}
        }
    }
    for decl in &module.decls {
        collect_decl_names(decl, name, out);
    }
}

fn collect_decl_names(decl: &Decl, name: &str, out: &mut Vec<(u32, u32)>) {
    match decl {
        Decl::Function(f) => {
            if f.name.name == name {
                out.push((f.name.span.start, f.name.span.end));
            }
            for g in &f.generics {
                if g.name == name {
                    out.push((g.span.start, g.span.end));
                }
            }
            for p in &f.params {
                if p.label.name == name {
                    out.push((p.label.span.start, p.label.span.end));
                }
                collect_type_expr_names(&p.ty, name, out);
            }
            if let Some(ret) = &f.return_type {
                collect_type_expr_names(ret, name, out);
            }
            collect_block_names(&f.body, name, out);
        }
        Decl::Let(l) => {
            if l.name.name == name {
                out.push((l.name.span.start, l.name.span.end));
            }
            if let Some(ann) = &l.annotation {
                collect_type_expr_names(ann, name, out);
            }
            collect_expr_names(&l.value, name, out);
        }
        Decl::TypeAdt(t) => {
            if t.name.name == name {
                out.push((t.name.span.start, t.name.span.end));
            }
            for g in &t.generics {
                if g.name == name {
                    out.push((g.span.start, g.span.end));
                }
            }
            for ctor in &t.ctors {
                if ctor.name.name == name {
                    out.push((ctor.name.span.start, ctor.name.span.end));
                }
                match &ctor.kind {
                    ast::CtorKind::Nullary => {}
                    ast::CtorKind::Payload(ty) => collect_type_expr_names(ty, name, out),
                    ast::CtorKind::Shape(fields) => {
                        for field in fields {
                            if field.name.name == name {
                                out.push((field.name.span.start, field.name.span.end));
                            }
                            collect_type_expr_names(&field.ty, name, out);
                        }
                    }
                }
            }
        }
        Decl::TypeAbstract(t) => {
            if t.name.name == name {
                out.push((t.name.span.start, t.name.span.end));
            }
            for g in &t.generics {
                if g.name == name {
                    out.push((g.span.start, g.span.end));
                }
            }
            collect_type_expr_names(&t.underlying, name, out);
        }
        Decl::TypeSubset(t) => {
            if t.name.name == name {
                out.push((t.name.span.start, t.name.span.end));
            }
            for c in &t.ctors {
                if c.name == name {
                    out.push((c.span.start, c.span.end));
                }
            }
            collect_type_expr_names(&t.parent, name, out);
        }
        Decl::Test(t) => {
            collect_block_names(&t.body, name, out);
        }
        Decl::Extern(e) => {
            for f in &e.fns {
                let (ono_name, span) = match &f.rename {
                    Some(r) => (r.name.as_str(), (r.span.start, r.span.end)),
                    None => (
                        f.foreign_name.name.as_str(),
                        (f.foreign_name.span.start, f.foreign_name.span.end),
                    ),
                };
                if ono_name == name {
                    out.push(span);
                }
                for p in &f.params {
                    if p.label.name == name {
                        out.push((p.label.span.start, p.label.span.end));
                    }
                    collect_type_expr_names(&p.ty, name, out);
                }
                collect_type_expr_names(&f.return_type, name, out);
            }
        }
    }
}

fn collect_block_names(block: &Block, name: &str, out: &mut Vec<(u32, u32)>) {
    for item in &block.items {
        match item {
            BlockItem::Let(l) => {
                collect_lhs_names(&l.lhs, name, out);
                if let Some(ann) = &l.annotation {
                    collect_type_expr_names(ann, name, out);
                }
                collect_expr_names(&l.value, name, out);
            }
            BlockItem::Expr(e) => collect_expr_names(e, name, out),
        }
    }
}

fn collect_lhs_names(lhs: &LetLhs, name: &str, out: &mut Vec<(u32, u32)>) {
    match lhs {
        LetLhs::Name(n) => {
            if n.name == name {
                out.push((n.span.start, n.span.end));
            }
        }
        LetLhs::Record(r) => {
            for f in &r.fields {
                match f {
                    ast::RecordFieldPattern::Pun(n) => {
                        if n.name == name {
                            out.push((n.span.start, n.span.end));
                        }
                    }
                    ast::RecordFieldPattern::Named { name: n, pattern } => {
                        if n.name == name {
                            out.push((n.span.start, n.span.end));
                        }
                        collect_pattern_names(pattern, name, out);
                    }
                }
            }
        }
        LetLhs::Ctor(c) => {
            if c.ctor.name == name {
                out.push((c.ctor.span.start, c.ctor.span.end));
            }
            for a in &c.args {
                match a {
                    ast::CtorPatternArg::Named { name: n, pattern } => {
                        if n.name == name {
                            out.push((n.span.start, n.span.end));
                        }
                        collect_pattern_names(pattern, name, out);
                    }
                    ast::CtorPatternArg::Bare(p) => collect_pattern_names(p, name, out),
                }
            }
        }
    }
}

fn collect_pattern_names(pat: &Pattern, name: &str, out: &mut Vec<(u32, u32)>) {
    match &pat.kind {
        PatternKind::Binding(n) if n == name => {
            out.push((pat.span.start, pat.span.end));
        }
        PatternKind::As { inner, name: n } => {
            if n.name == name {
                out.push((n.span.start, n.span.end));
            }
            collect_pattern_names(inner, name, out);
        }
        PatternKind::Ctor(c) => {
            if c.ctor.name == name {
                out.push((c.ctor.span.start, c.ctor.span.end));
            }
            for a in &c.args {
                match a {
                    ast::CtorPatternArg::Named { name: n, pattern } => {
                        if n.name == name {
                            out.push((n.span.start, n.span.end));
                        }
                        collect_pattern_names(pattern, name, out);
                    }
                    ast::CtorPatternArg::Bare(p) => collect_pattern_names(p, name, out),
                }
            }
        }
        PatternKind::Record(r) => {
            for f in &r.fields {
                match f {
                    ast::RecordFieldPattern::Pun(n) => {
                        if n.name == name {
                            out.push((n.span.start, n.span.end));
                        }
                    }
                    ast::RecordFieldPattern::Named { name: n, pattern } => {
                        if n.name == name {
                            out.push((n.span.start, n.span.end));
                        }
                        collect_pattern_names(pattern, name, out);
                    }
                }
            }
        }
        PatternKind::List(l) => {
            for e in &l.elements {
                collect_pattern_names(e, name, out);
            }
            if let Some(ast::ListRest::Binding(n)) = &l.rest {
                if n.name == name {
                    out.push((n.span.start, n.span.end));
                }
            }
        }
        PatternKind::Or(alts) => {
            for a in alts {
                collect_pattern_names(a, name, out);
            }
        }
        _ => {}
    }
}

fn collect_expr_names(expr: &Expr, name: &str, out: &mut Vec<(u32, u32)>) {
    match &expr.kind {
        ExprKind::Var(n) if n == name => {
            // Var's span is the name span (except paren-group erasure; good enough).
            out.push((expr.span.start, expr.span.end));
        }
        ExprKind::CtorName(n) if n == name => {
            out.push((expr.span.start, expr.span.end));
        }
        ExprKind::Field { base, name: field } | ExprKind::OptField { base, name: field } => {
            collect_expr_names(base, name, out);
            if field.name == name {
                out.push((field.span.start, field.span.end));
            }
        }
        ExprKind::Index { base, index } => {
            collect_expr_names(base, name, out);
            collect_expr_names(index, name, out);
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                collect_expr_names(&e.key, name, out);
                collect_expr_names(&e.value, name, out);
            }
        }
        ExprKind::Call { callee, args } => {
            collect_expr_names(callee, name, out);
            for a in args {
                match a {
                    ast::Arg::Labeled { label, value } => {
                        if label.name == name {
                            out.push((label.span.start, label.span.end));
                        }
                        collect_expr_names(value, name, out);
                    }
                    ast::Arg::Bare(value) | ast::Arg::Spread(value) => {
                        collect_expr_names(value, name, out);
                    }
                }
            }
        }
        ExprKind::Lambda { params, body } => {
            for p in params {
                if p.name.name == name {
                    out.push((p.name.span.start, p.name.span.end));
                }
                if let Some(ann) = &p.annotation {
                    collect_type_expr_names(ann, name, out);
                }
            }
            collect_expr_names(body, name, out);
        }
        ExprKind::Block(b) => collect_block_names(b, name, out),
        ExprKind::If(i) => {
            collect_expr_names(&i.cond, name, out);
            collect_block_names(&i.then, name, out);
            match &i.else_ {
                Some(ast::ElseBranch::Block(b)) => collect_block_names(b, name, out),
                Some(ast::ElseBranch::If(inner)) => {
                    collect_expr_names(
                        &Expr {
                            span: expr.span,
                            kind: ExprKind::If(inner.as_ref().clone()),
                        },
                        name,
                        out,
                    );
                }
                None => {}
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            collect_expr_names(scrutinee, name, out);
            for arm in arms {
                collect_pattern_names(&arm.pattern, name, out);
                if let Some(g) = &arm.guard {
                    collect_expr_names(g, name, out);
                }
                collect_expr_names(&arm.body, name, out);
            }
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            collect_expr_names(lhs, name, out);
            collect_expr_names(rhs, name, out);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            collect_expr_names(cond, name, out);
            collect_expr_names(then_branch, name, out);
            collect_expr_names(else_branch, name, out);
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand) => collect_expr_names(operand, name, out),
        ExprKind::Record(items) => {
            for item in items {
                match item {
                    ast::RecordItem::Field { name: field, value } => {
                        if field.name == name {
                            out.push((field.span.start, field.span.end));
                        }
                        collect_expr_names(value, name, out);
                    }
                    ast::RecordItem::Spread(value) => collect_expr_names(value, name, out),
                }
            }
        }
        ExprKind::List(elems) => {
            for e in elems {
                collect_expr_names(e, name, out);
            }
        }
        ExprKind::Template(t) => {
            if let Some(tag) = &t.tag {
                match tag {
                    ast::TemplateTag::Bare(n) if n.name == name => {
                        out.push((n.span.start, n.span.end));
                    }
                    ast::TemplateTag::Qualified { module, name: n } => {
                        if module.name == name {
                            out.push((module.span.start, module.span.end));
                        }
                        if n.name == name {
                            out.push((n.span.start, n.span.end));
                        }
                    }
                    _ => {}
                }
            }
            for (hole, _) in &t.rest {
                collect_expr_names(hole, name, out);
            }
        }
        _ => {}
    }
}

fn collect_type_expr_names(ty: &TypeExpr, name: &str, out: &mut Vec<(u32, u32)>) {
    match &ty.kind {
        TypeExprKind::Void => {}
        TypeExprKind::Named { name: n, args } => {
            if n.name == name {
                out.push((n.span.start, n.span.end));
            }
            for a in args {
                collect_type_expr_names(a, name, out);
            }
        }
        TypeExprKind::Record(fields) => {
            for f in fields {
                if f.name.name == name {
                    out.push((f.name.span.start, f.name.span.end));
                }
                collect_type_expr_names(&f.ty, name, out);
            }
        }
        TypeExprKind::Function { params, ret } => {
            for p in params {
                collect_type_expr_names(p, name, out);
            }
            collect_type_expr_names(ret, name, out);
        }
    }
}
