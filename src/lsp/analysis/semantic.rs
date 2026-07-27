//! Semantic tokens (`textDocument/semanticTokens/full`).
//!
//! Legend + relative-encoded token stream produced from lexer tokens and
//! trivia, refined with AST role information (function / type / parameter /
//! property) when a parse is available.

use std::collections::HashMap;
use std::path::PathBuf;

use crate::ast::{
    self, Block, BlockItem, Decl, Expr, ExprKind, LetLhs, Module, Pattern, PatternKind, TypeExpr,
    TypeExprKind,
};
use crate::diag::{FileId, SourceFile, SourceFileInput};
use crate::lexer::{self, TriviaKind};
use crate::token::TokenKind;

use super::super::protocol::{SemanticTokens, byte_to_position};
use super::{Document, path_from_uri, try_parse};

// Legend indices (must match protocol::server_capabilities tokenTypes order):
// function=0, type=1, variable=2, keyword=3, parameter=4, property=5,
// string=6, number=7, comment=8, constant=9, variable.special=10.
//
// ADT constructors (Ok, Some, BadRequest, …) use `constant`, not `function`
// and not `enumMember`:
// - `function` is the bug we fixed (Zed overlays semantic tokens).
// - `enumMember` maps in Zed themes to `variant`, and One Dark sets
//   variant == constructor == function (#73ade9) — still invisible.
// - `constant` is gold (#dfc184) on One Dark — actually distinct.
//
// Module binders in `list.append` use `variable.special` (not `namespace`):
// One Light paints namespace and variable the same (#242529).

const TY_FUNCTION: u32 = 0;
const TY_TYPE: u32 = 1;
const TY_VARIABLE: u32 = 2;
const TY_KEYWORD: u32 = 3;
const TY_PARAMETER: u32 = 4;
const TY_PROPERTY: u32 = 5;
const TY_STRING: u32 = 6;
const TY_NUMBER: u32 = 7;
const TY_COMMENT: u32 = 8;
const TY_CONSTANT: u32 = 9;
const TY_VARIABLE_SPECIAL: u32 = 10;

/// Absolute token before relative encoding.
struct AbsToken {
    line: u32,
    start: u32,
    length: u32,
    token_type: u32,
}

/// Produce a full semantic token stream for `doc`.
pub fn semantic_tokens_full(doc: &Document) -> SemanticTokens {
    let path = path_from_uri(&doc.uri);
    let file = match SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: PathBuf::from(&path).into_os_string(),
        text: doc.text.clone(),
    }) {
        Ok(f) => f,
        Err(_) => {
            return SemanticTokens { data: Vec::new() };
        }
    };
    let lexed = lexer::lex(&file);

    // Optional role overrides from the AST: byte-start → token type.
    let mut roles: HashMap<u32, u32> = HashMap::new();
    if let Some(parsed) = try_parse(doc) {
        collect_roles(&parsed.module, &mut roles);
    }

    let mut abs: Vec<AbsToken> = Vec::new();

    for trivia in lexed.trivia() {
        if matches!(trivia.kind, TriviaKind::Comment | TriviaKind::DocComment) {
            push_span_tokens(
                &doc.text,
                trivia.span.start,
                trivia.span.end,
                TY_COMMENT,
                &mut abs,
            );
        }
    }

    for tok in lexed.tokens() {
        let ty = match &tok.kind {
            TokenKind::Eof | TokenKind::Newline => continue,
            TokenKind::Let
            | TokenKind::Function
            | TokenKind::Type
            | TokenKind::Export
            | TokenKind::Import
            | TokenKind::As
            | TokenKind::If
            | TokenKind::Else
            | TokenKind::Match
            | TokenKind::Return
            | TokenKind::Produce
            | TokenKind::Async
            | TokenKind::Await
            | TokenKind::Try
            | TokenKind::Extern
            | TokenKind::Test
            | TokenKind::Panic
            | TokenKind::Inspect
            | TokenKind::True
            | TokenKind::False
            | TokenKind::Void
            | TokenKind::Private => TY_KEYWORD,
            TokenKind::Int(_) | TokenKind::Float(_) => TY_NUMBER,
            TokenKind::Str(_)
            | TokenKind::TemplateHead(_)
            | TokenKind::TemplateMiddle(_)
            | TokenKind::TemplateTail(_)
            | TokenKind::TemplateComplete(_) => TY_STRING,
            TokenKind::LowerIdent(_) => roles.get(&tok.span.start).copied().unwrap_or(TY_VARIABLE),
            TokenKind::UpperIdent(_) => roles.get(&tok.span.start).copied().unwrap_or(TY_TYPE),
            // Punctuation / operators are not colored as semantic tokens.
            _ => continue,
        };
        let start_pos = byte_to_position(&doc.text, tok.span.start);
        let end_pos = byte_to_position(&doc.text, tok.span.end);
        // Single-line tokens only (multilineTokenSupport not advertised).
        if start_pos.line != end_pos.line {
            push_span_tokens(&doc.text, tok.span.start, tok.span.end, ty, &mut abs);
            continue;
        }
        let length = end_pos.character.saturating_sub(start_pos.character);
        if length == 0 {
            continue;
        }
        abs.push(AbsToken {
            line: start_pos.line,
            start: start_pos.character,
            length,
            token_type: ty,
        });
    }

    abs.sort_by(|a, b| a.line.cmp(&b.line).then(a.start.cmp(&b.start)));
    // Drop exact duplicates (comment + token collision is unlikely but cheap).
    abs.dedup_by(|a, b| a.line == b.line && a.start == b.start && a.length == b.length);

    SemanticTokens {
        data: encode_relative(&abs),
    }
}

fn push_span_tokens(text: &str, start: u32, end: u32, token_type: u32, out: &mut Vec<AbsToken>) {
    let start = start.min(end);
    let end = end.max(start);
    if start as usize >= text.len() {
        return;
    }
    let end = (end as usize).min(text.len()) as u32;
    // Split multi-line spans into per-line tokens.
    let mut cursor = start;
    while cursor < end {
        let pos = byte_to_position(text, cursor);
        let line_end_byte = text[cursor as usize..]
            .find('\n')
            .map(|i| cursor + i as u32)
            .unwrap_or(text.len() as u32);
        let segment_end = end.min(line_end_byte);
        let end_pos = byte_to_position(text, segment_end);
        let length = if end_pos.line == pos.line {
            end_pos.character.saturating_sub(pos.character)
        } else {
            // Shouldn't happen given segment_end is on this line.
            0
        };
        if length > 0 {
            out.push(AbsToken {
                line: pos.line,
                start: pos.character,
                length,
                token_type,
            });
        }
        if segment_end >= end {
            break;
        }
        // Skip the newline.
        cursor = segment_end + 1;
    }
}

fn encode_relative(tokens: &[AbsToken]) -> Vec<u32> {
    let mut data = Vec::with_capacity(tokens.len() * 5);
    let mut prev_line = 0u32;
    let mut prev_start = 0u32;
    for (i, t) in tokens.iter().enumerate() {
        let delta_line = if i == 0 {
            t.line
        } else {
            t.line.saturating_sub(prev_line)
        };
        let delta_start = if i == 0 || delta_line > 0 {
            t.start
        } else {
            t.start.saturating_sub(prev_start)
        };
        data.push(delta_line);
        data.push(delta_start);
        data.push(t.length);
        data.push(t.token_type);
        data.push(0); // no modifiers
        prev_line = t.line;
        prev_start = t.start;
    }
    data
}

// ─────────────────────────── AST roles ───────────────────────────

fn collect_roles(module: &Module, roles: &mut HashMap<u32, u32>) {
    for imp in &module.imports {
        if let ast::ImportKind::Alias(name) = &imp.kind {
            roles.insert(name.span.start, TY_VARIABLE_SPECIAL);
        }
    }
    for decl in &module.decls {
        match decl {
            Decl::Function(f) => {
                roles.insert(f.name.span.start, TY_FUNCTION);
                for p in &f.params {
                    roles.insert(p.label.span.start, TY_PARAMETER);
                    collect_type_roles(&p.ty, roles);
                }
                if let Some(ret) = &f.return_type {
                    collect_type_roles(ret, roles);
                }
                for g in &f.generics {
                    roles.insert(g.span.start, TY_TYPE);
                }
                collect_block_roles(&f.body, roles);
            }
            Decl::Let(l) => {
                roles.insert(l.name.span.start, TY_VARIABLE);
                if let Some(ann) = &l.annotation {
                    collect_type_roles(ann, roles);
                }
                collect_expr_roles(&l.value, roles);
            }
            Decl::TypeAdt(t) => {
                roles.insert(t.name.span.start, TY_TYPE);
                for g in &t.generics {
                    roles.insert(g.span.start, TY_TYPE);
                }
                for ctor in &t.ctors {
                    roles.insert(ctor.name.span.start, TY_CONSTANT);
                    match &ctor.kind {
                        ast::CtorKind::Nullary => {}
                        ast::CtorKind::Payload(ty) => collect_type_roles(ty, roles),
                        ast::CtorKind::Shape(fields) => {
                            for field in fields {
                                roles.insert(field.name.span.start, TY_PROPERTY);
                                collect_type_roles(&field.ty, roles);
                            }
                        }
                    }
                }
            }
            Decl::TypeAbstract(t) => {
                roles.insert(t.name.span.start, TY_TYPE);
                for g in &t.generics {
                    roles.insert(g.span.start, TY_TYPE);
                }
                collect_type_roles(&t.underlying, roles);
            }
            Decl::TypeSubset(t) => {
                roles.insert(t.name.span.start, TY_TYPE);
                for c in &t.ctors {
                    roles.insert(c.span.start, TY_CONSTANT);
                }
                collect_type_roles(&t.parent, roles);
            }
            Decl::Test(t) => collect_block_roles(&t.body, roles),
            Decl::Extern(e) => {
                for f in &e.fns {
                    let start = f
                        .rename
                        .as_ref()
                        .map(|r| r.span.start)
                        .unwrap_or(f.foreign_name.span.start);
                    roles.insert(start, TY_FUNCTION);
                    for p in &f.params {
                        roles.insert(p.label.span.start, TY_PARAMETER);
                        collect_type_roles(&p.ty, roles);
                    }
                    collect_type_roles(&f.return_type, roles);
                }
            }
        }
    }
}

fn collect_block_roles(block: &Block, roles: &mut HashMap<u32, u32>) {
    for item in &block.items {
        match item {
            BlockItem::Let(l) => {
                collect_lhs_roles(&l.lhs, roles);
                if let Some(ann) = &l.annotation {
                    collect_type_roles(ann, roles);
                }
                collect_expr_roles(&l.value, roles);
            }
            BlockItem::Expr(e) => collect_expr_roles(e, roles),
        }
    }
}

fn collect_lhs_roles(lhs: &LetLhs, roles: &mut HashMap<u32, u32>) {
    match lhs {
        LetLhs::Name(n) => {
            roles.insert(n.span.start, TY_VARIABLE);
        }
        LetLhs::Record(r) => {
            for f in &r.fields {
                match f {
                    ast::RecordFieldPattern::Pun(n) => {
                        roles.insert(n.span.start, TY_VARIABLE);
                    }
                    ast::RecordFieldPattern::Named { name, pattern } => {
                        roles.insert(name.span.start, TY_PROPERTY);
                        collect_pattern_roles(pattern, roles);
                    }
                }
            }
        }
        LetLhs::Ctor(c) => {
            roles.insert(c.ctor.span.start, TY_CONSTANT);
            for a in &c.args {
                match a {
                    ast::CtorPatternArg::Named { name, pattern } => {
                        roles.insert(name.span.start, TY_PROPERTY);
                        collect_pattern_roles(pattern, roles);
                    }
                    ast::CtorPatternArg::Bare(p) => collect_pattern_roles(p, roles),
                }
            }
        }
    }
}

fn collect_pattern_roles(pat: &Pattern, roles: &mut HashMap<u32, u32>) {
    match &pat.kind {
        PatternKind::Binding(_) => {
            roles.insert(pat.span.start, TY_VARIABLE);
        }
        PatternKind::As { inner, name } => {
            roles.insert(name.span.start, TY_VARIABLE);
            collect_pattern_roles(inner, roles);
        }
        PatternKind::Ctor(c) => {
            roles.insert(c.ctor.span.start, TY_CONSTANT);
            for a in &c.args {
                match a {
                    ast::CtorPatternArg::Named { name, pattern } => {
                        roles.insert(name.span.start, TY_PROPERTY);
                        collect_pattern_roles(pattern, roles);
                    }
                    ast::CtorPatternArg::Bare(p) => collect_pattern_roles(p, roles),
                }
            }
        }
        PatternKind::Record(r) => {
            for f in &r.fields {
                match f {
                    ast::RecordFieldPattern::Pun(n) => {
                        roles.insert(n.span.start, TY_VARIABLE);
                    }
                    ast::RecordFieldPattern::Named { name, pattern } => {
                        roles.insert(name.span.start, TY_PROPERTY);
                        collect_pattern_roles(pattern, roles);
                    }
                }
            }
        }
        PatternKind::List(l) => {
            for e in &l.elements {
                collect_pattern_roles(e, roles);
            }
            if let Some(ast::ListRest::Binding(n)) = &l.rest {
                roles.insert(n.span.start, TY_VARIABLE);
            }
        }
        PatternKind::Or(alts) => {
            for a in alts {
                collect_pattern_roles(a, roles);
            }
        }
        _ => {}
    }
}

fn collect_expr_roles(expr: &Expr, roles: &mut HashMap<u32, u32>) {
    match &expr.kind {
        ExprKind::Var(_) => {
            roles.entry(expr.span.start).or_insert(TY_VARIABLE);
        }
        ExprKind::CtorName(_) => {
            roles.insert(expr.span.start, TY_CONSTANT);
        }
        ExprKind::Field { base, name } | ExprKind::OptField { base, name } => {
            collect_expr_roles(base, roles);
            roles.insert(name.span.start, TY_PROPERTY);
            // Callee of a call via field is often a function — refined below in Call.
        }
        ExprKind::Index { base, index } => {
            collect_expr_roles(base, roles);
            collect_expr_roles(index, roles);
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                collect_expr_roles(&e.key, roles);
                collect_expr_roles(&e.value, roles);
            }
        }
        ExprKind::Call { callee, args } => {
            match &callee.kind {
                ExprKind::Var(_) => {
                    roles.insert(callee.span.start, TY_FUNCTION);
                }
                ExprKind::Field { base, name } | ExprKind::OptField { base, name } => {
                    roles.insert(name.span.start, TY_FUNCTION);
                    // `list` in `list.append(...)` — module path, not a value field.
                    if matches!(&base.kind, ExprKind::Var(_)) {
                        roles.insert(base.span.start, TY_VARIABLE_SPECIAL);
                    } else {
                        collect_expr_roles(base, roles);
                    }
                }
                ExprKind::CtorName(_) => {
                    roles.insert(callee.span.start, TY_CONSTANT);
                }
                _ => collect_expr_roles(callee, roles),
            }
            for a in args {
                match a {
                    ast::Arg::Labeled { label, value } => {
                        roles.insert(label.span.start, TY_PROPERTY);
                        collect_expr_roles(value, roles);
                    }
                    ast::Arg::Bare(value) | ast::Arg::Spread(value) => {
                        collect_expr_roles(value, roles);
                    }
                }
            }
        }
        ExprKind::Lambda { params, body } => {
            for p in params {
                roles.insert(p.name.span.start, TY_PARAMETER);
                if let Some(ann) = &p.annotation {
                    collect_type_roles(ann, roles);
                }
            }
            collect_expr_roles(body, roles);
        }
        ExprKind::Block(b) => collect_block_roles(b, roles),
        ExprKind::If(i) => {
            collect_expr_roles(&i.cond, roles);
            collect_block_roles(&i.then, roles);
            match &i.else_ {
                Some(ast::ElseBranch::Block(b)) => collect_block_roles(b, roles),
                Some(ast::ElseBranch::If(inner)) => {
                    collect_expr_roles(
                        &Expr {
                            span: expr.span,
                            kind: ExprKind::If(inner.as_ref().clone()),
                        },
                        roles,
                    );
                }
                None => {}
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            collect_expr_roles(scrutinee, roles);
            for arm in arms {
                collect_pattern_roles(&arm.pattern, roles);
                if let Some(g) = &arm.guard {
                    collect_expr_roles(g, roles);
                }
                collect_expr_roles(&arm.body, roles);
            }
        }
        ExprKind::Binary { lhs, rhs, .. } => {
            collect_expr_roles(lhs, roles);
            collect_expr_roles(rhs, roles);
        }
        ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            collect_expr_roles(lhs, roles);
            // `xs |> list.map(...)` / `xs |> list.map`
            match &rhs.kind {
                ExprKind::Field { base, name } | ExprKind::OptField { base, name } => {
                    roles.insert(name.span.start, TY_FUNCTION);
                    if matches!(&base.kind, ExprKind::Var(_)) {
                        roles.insert(base.span.start, TY_VARIABLE_SPECIAL);
                    } else {
                        collect_expr_roles(base, roles);
                    }
                }
                ExprKind::Call { .. } => collect_expr_roles(rhs, roles),
                ExprKind::Var(_) => {
                    roles.insert(rhs.span.start, TY_FUNCTION);
                }
                _ => collect_expr_roles(rhs, roles),
            }
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand) => collect_expr_roles(operand, roles),
        ExprKind::Record(items) => {
            for item in items {
                match item {
                    ast::RecordItem::Field { name, value } => {
                        roles.insert(name.span.start, TY_PROPERTY);
                        collect_expr_roles(value, roles);
                    }
                    ast::RecordItem::Spread(value) => collect_expr_roles(value, roles),
                }
            }
        }
        ExprKind::List(elems) => {
            for e in elems {
                collect_expr_roles(e, roles);
            }
        }
        ExprKind::Template(t) => {
            for (hole, _) in &t.rest {
                collect_expr_roles(hole, roles);
            }
        }
        _ => {}
    }
}

fn collect_type_roles(ty: &TypeExpr, roles: &mut HashMap<u32, u32>) {
    match &ty.kind {
        TypeExprKind::Void => {}
        TypeExprKind::Named { name, args } => {
            roles.insert(name.span.start, TY_TYPE);
            for a in args {
                collect_type_roles(a, roles);
            }
        }
        TypeExprKind::Record(fields) => {
            for f in fields {
                roles.insert(f.name.span.start, TY_PROPERTY);
                collect_type_roles(&f.ty, roles);
            }
        }
        TypeExprKind::Function { params, ret } => {
            for p in params {
                collect_type_roles(p, roles);
            }
            collect_type_roles(ret, roles);
        }
    }
}
