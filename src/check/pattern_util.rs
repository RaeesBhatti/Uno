//! Pattern / match helpers and export collection shared by the checker.
//! Extracted from `infer` to stay under the physical line limit.

use std::collections::HashMap;

use crate::ast::{
    Arg, BlockItem, CtorKind, CtorPatternArg, Decl, Expr, ExprKind, ListRest, MatchArm, Module,
    Pattern, PatternKind, PatternLit, RecordFieldPattern,
};
use crate::diag::Span;

use super::env::{ModuleBinding, ValueBinding};
use super::infer::Checker;
use super::ty::Type;

/// Collect exports from a checked module AST + checker env.
pub fn collect_exports(module: &Module, checker: &Checker<'_>) -> ModuleBinding {
    let mut exports: HashMap<String, Vec<ValueBinding>> = HashMap::new();
    let mut type_exports = HashMap::new();
    let mut ctor_exports = HashMap::new();

    for decl in &module.decls {
        match decl {
            Decl::Function(f) if f.export => {
                // Full overload set for this name (type-directed resolution).
                if let Some(vs) = checker.env.lookup_values(&f.name.name) {
                    exports.insert(f.name.name.clone(), vs.to_vec());
                }
            }
            Decl::Let(l) if l.export => {
                if let Some(b) = checker.env.lookup_value(&l.name.name) {
                    exports.insert(l.name.name.clone(), vec![b.clone()]);
                }
            }
            Decl::TypeAdt(t) if t.export => {
                if let Some(b) = checker.env.lookup_type(&t.name.name) {
                    type_exports.insert(t.name.name.clone(), b.clone());
                }
                for c in &t.ctors {
                    // Constructors with any private field stay module-private
                    // so outside code cannot forge or match-open the rep.
                    let has_private = match &c.kind {
                        CtorKind::Shape(fields) => fields.iter().any(|f| f.private),
                        _ => false,
                    };
                    if has_private {
                        continue;
                    }
                    if let Some(cb) = checker.env.lookup_ctor(&c.name.name) {
                        ctor_exports.insert(c.name.name.clone(), cb.clone());
                    }
                    if let Some(vb) = checker.env.lookup_value(&c.name.name) {
                        exports.insert(c.name.name.clone(), vec![vb.clone()]);
                    }
                }
            }
            Decl::TypeAbstract(t) if t.export => {
                if let Some(b) = checker.env.lookup_type(&t.name.name) {
                    type_exports.insert(t.name.name.clone(), b.clone());
                }
            }
            Decl::TypeSubset(t) if t.export => {
                if let Some(b) = checker.env.lookup_type(&t.name.name) {
                    type_exports.insert(t.name.name.clone(), b.clone());
                }
            }
            Decl::Extern(e) => {
                for f in &e.fns {
                    let name = f
                        .rename
                        .as_ref()
                        .map(|r| r.name.clone())
                        .unwrap_or_else(|| f.foreign_name.name.clone());
                    if let Some(b) = checker.env.lookup_value(&name) {
                        // Extern is file-private unless we treat as export —
                        // §12.2: available in the declaring module only.
                        let _ = b;
                        let _ = name;
                    }
                }
            }
            _ => {}
        }
    }

    ModuleBinding {
        path: checker.home.clone(),
        exports,
        type_exports,
        ctor_exports,
    }
}


/// Stable display key for diagnostics (includes module for Named types).
pub(crate) fn type_display_key(ty: &Type) -> String {
    format!("{ty}")
}

/// Compile-time key → record field name for untyped / record-typed maps.
/// Strings use their content; ints/bools use their surface spelling.
pub(crate) fn literal_key_field_name(key: &Expr) -> Option<String> {
    match &key.kind {
        ExprKind::Str(s) => Some(s.clone()),
        ExprKind::Int(n) => Some(n.to_string()),
        ExprKind::Bool(true) => Some("true".into()),
        ExprKind::Bool(false) => Some("false".into()),
        _ => None,
    }
}

/// R-MATCH-IDENTITY: arm rebuilds exactly what the pattern bound.
/// True for `type T = T` / `type T<A, B> = T<A, B>` (opaque self-brand).
pub(crate) fn is_self_brand_equation(type_name: &str, params: &[String], underlying: &Type) -> bool {
    match underlying {
        Type::Named { name, args, .. } if name == type_name && args.len() == params.len() => {
            if params.is_empty() {
                return true;
            }
            args.iter()
                .zip(params.iter())
                .all(|(arg, param)| matches!(arg, Type::Param(p) if p == param))
        }
        _ => false,
    }
}

/// Number of distinct cases in a match (or-pattern alts count as separate cases).
pub(crate) fn match_case_count(arms: &[MatchArm]) -> usize {
    arms.iter().map(|a| pattern_case_count(&a.pattern)).sum()
}

pub(crate) fn pattern_case_count(pat: &Pattern) -> usize {
    match &pat.kind {
        PatternKind::Or(alts) => alts.iter().map(pattern_case_count).sum(),
        _ => 1,
    }
}

pub(crate) fn arm_is_identity(arm: &MatchArm) -> bool {
    if arm.guard.is_some() {
        return false;
    }
    pattern_rebuilds_expr(&arm.pattern, peel_identity_body(&arm.body))
}

/// Strip single-item `{ produce e }` / `{ e }` wrappers used as match arms.
pub(crate) fn peel_identity_body(expr: &Expr) -> &Expr {
    match &expr.kind {
        ExprKind::Produce(inner) => peel_identity_body(inner),
        ExprKind::Block(b) if b.items.len() == 1 => match &b.items[0] {
            BlockItem::Expr(inner) => peel_identity_body(inner),
            BlockItem::Let(_) => expr,
        },
        _ => expr,
    }
}

/// True when `body` is the value that matching `pat` would yield unchanged.
pub(crate) fn pattern_rebuilds_expr(pat: &Pattern, body: &Expr) -> bool {
    match &pat.kind {
        PatternKind::Binding(name) => matches!(&body.kind, ExprKind::Var(n) if n == name),
        PatternKind::Literal(PatternLit::Void) => matches!(&body.kind, ExprKind::Void),
        PatternKind::Ctor(cp) => {
            if cp.args.is_empty() {
                return matches!(
                    &body.kind,
                    ExprKind::CtorName(n) if n == &cp.ctor.name
                );
            }
            let ExprKind::Call { callee, args } = &body.kind else {
                return false;
            };
            let ExprKind::CtorName(cn) = &callee.kind else {
                return false;
            };
            if cn != &cp.ctor.name || args.len() != cp.args.len() {
                return false;
            }
            for (parg, earg) in cp.args.iter().zip(args.iter()) {
                match (parg, earg) {
                    (CtorPatternArg::Bare(sub), Arg::Bare(e)) => {
                        if !pattern_rebuilds_expr(sub, e) {
                            return false;
                        }
                    }
                    (CtorPatternArg::Named { name, pattern }, Arg::Labeled { label, value }) => {
                        if name.name != label.name || !pattern_rebuilds_expr(pattern, value) {
                            return false;
                        }
                    }
                    (CtorPatternArg::Named { name, pattern }, Arg::Bare(e)) => {
                        // R-ARG-PUN: bare `name` means `name: name`.
                        if !matches!(&e.kind, ExprKind::Var(v) if v == &name.name) {
                            return false;
                        }
                        if !pattern_rebuilds_expr(pattern, e) {
                            return false;
                        }
                    }
                    _ => return false,
                }
            }
            true
        }
        // Nested as-pattern: `p as n` identity only if body is just `n`.
        PatternKind::As { name, .. } => {
            matches!(&body.kind, ExprKind::Var(n) if n == &name.name)
        }
        _ => false,
    }
}

/// Collect binding names and their definition spans from a pattern AST
/// (R-OR-PATTERN consistency). Nested or-patterns contribute the first alt
/// only — names must already match across alts of nested ors.
pub(crate) fn collect_pattern_binding_spans(pat: &Pattern, out: &mut Vec<(String, Span)>) {
    match &pat.kind {
        PatternKind::Wildcard | PatternKind::Literal(_) => {}
        PatternKind::Binding(name) => out.push((name.clone(), pat.span)),
        PatternKind::Ctor(cp) => {
            for arg in &cp.args {
                match arg {
                    CtorPatternArg::Named { pattern, .. } | CtorPatternArg::Bare(pattern) => {
                        collect_pattern_binding_spans(pattern, out);
                    }
                }
            }
        }
        PatternKind::Record(rp) => {
            for fp in &rp.fields {
                match fp {
                    RecordFieldPattern::Pun(n) => out.push((n.name.clone(), n.span)),
                    RecordFieldPattern::Named { pattern, .. } => {
                        collect_pattern_binding_spans(pattern, out);
                    }
                }
            }
        }
        PatternKind::List(lp) => {
            for e in &lp.elements {
                collect_pattern_binding_spans(e, out);
            }
            if let Some(ListRest::Binding(n)) = &lp.rest {
                out.push((n.name.clone(), n.span));
            }
        }
        PatternKind::As { inner, name } => {
            collect_pattern_binding_spans(inner, out);
            out.push((name.name.clone(), name.span));
        }
        PatternKind::Or(alts) => {
            if let Some(first) = alts.first() {
                collect_pattern_binding_spans(first, out);
            }
        }
    }
}
