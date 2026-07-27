//! Match exhaustiveness (§4.5).
//!
//! Guarded arms never count. Catch-all patterns are `_` and bare bindings.
//! Bool is covered by `true`/`false`; Int/String need a catch-all; ADT
//! constructors must all appear (or a catch-all); list patterns need empty
//! plus a rest (or a catch-all).

use crate::ast::{CtorPatternArg, Pattern, PatternKind, PatternLit};

use super::ty::{AbstractTable, AdtTable, CtorInfo, CtorShape, Type, Unifier};

/// Context needed to resolve ADT / abstract structure.
pub struct ExhaustCtx<'a> {
    pub home: &'a str,
    pub unifier: &'a Unifier,
    pub abstracts: &'a AbstractTable,
    pub adts: &'a AdtTable,
}

/// Outcome of an exhaustiveness check over unguarded patterns.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ExhaustResult {
    Exhaustive,
    /// Human-readable missing pattern descriptions (constructors, `[]`, `_`, …).
    Missing(Vec<String>),
}

/// Is this pattern a total catch-all for any type (`_` or a bare binding)?
pub fn is_catch_all(pat: &Pattern) -> bool {
    match &pat.kind {
        PatternKind::Wildcard | PatternKind::Binding(_) => true,
        PatternKind::As { inner, .. } => is_catch_all(inner),
        // Or is catch-all if any alternative is (R-OR-PATTERN).
        PatternKind::Or(alts) => alts.iter().any(is_catch_all),
        _ => false,
    }
}

/// Check that `patterns` (unguarded only) cover every value of `scrut_ty`.
pub fn check_exhaustive(
    scrut_ty: &Type,
    patterns: &[&Pattern],
    ctx: &ExhaustCtx<'_>,
) -> ExhaustResult {
    match covers(scrut_ty, patterns, ctx, 0) {
        Ok(()) => ExhaustResult::Exhaustive,
        Err(missing) => ExhaustResult::Missing(missing),
    }
}

/// Whether `pat` is useful against the values still uncovered by `prior`.
/// Used for redundant-arm detection (E0802).
pub fn is_useful(scrut_ty: &Type, prior: &[&Pattern], pat: &Pattern, ctx: &ExhaustCtx<'_>) -> bool {
    // A pattern is useful if the prior set is not already exhaustive, and
    // adding it covers something new. Cheap approximation: if prior is already
    // exhaustive, this arm is redundant; if `pat` is a catch-all and prior is
    // not exhaustive, useful; if prior+pat covers more constructors than prior,
    // useful. We treat "prior exhaustive" as redundant for any subsequent arm.
    match check_exhaustive(scrut_ty, prior, ctx) {
        ExhaustResult::Exhaustive => false,
        ExhaustResult::Missing(_) => {
            // Still missing something — arm is useful unless it is itself
            // empty of coverage (e.g. impossible constructor). Approximate:
            // always useful when something is still missing.
            let _ = pat;
            true
        }
    }
}

fn covers(
    ty: &Type,
    pats: &[&Pattern],
    ctx: &ExhaustCtx<'_>,
    depth: usize,
) -> Result<(), Vec<String>> {
    if depth > 64 {
        return Ok(());
    }
    if pats.iter().any(|p| is_catch_all(p)) {
        return Ok(());
    }

    // Flatten `as` wrappers and or-pattern alternatives for top-level
    // classification (R-OR-PATTERN: `"a" | "b"` covers both; `Get | Head`
    // covers both ctors).
    let flat_owned: Vec<&Pattern> = pats.iter().flat_map(|p| flatten_pat(p)).collect();
    let flat = flat_owned;

    let ty = ctx.unifier.expand_abstract(ty, ctx.home, ctx.abstracts);
    let ty = ctx.unifier.prune(&ty);

    match ty {
        Type::Bool => {
            let mut has_t = false;
            let mut has_f = false;
            for p in &flat {
                if let PatternKind::Literal(PatternLit::Bool(b)) = &p.kind {
                    if *b {
                        has_t = true;
                    } else {
                        has_f = true;
                    }
                }
            }
            let mut missing = Vec::new();
            if !has_t {
                missing.push("true".into());
            }
            if !has_f {
                missing.push("false".into());
            }
            if missing.is_empty() {
                Ok(())
            } else {
                Err(missing)
            }
        }
        Type::Int
        | Type::UInt
        | Type::U8
        | Type::U16
        | Type::U32
        | Type::I32
        | Type::String
        | Type::Float => {
            // Infinite (or IEEE / large fixed) domains — only a catch-all exhausts.
            Err(vec!["_".into()])
        }
        Type::Never => Ok(()),
        Type::Void => {
            // Single inhabitant: `void` or any binding covers.
            let covered = flat.iter().any(|p| {
                matches!(
                    p.kind,
                    PatternKind::Literal(PatternLit::Void) | PatternKind::Binding(_)
                )
            });
            if covered {
                Ok(())
            } else {
                Err(vec!["void".into()])
            }
        }
        Type::Param(_) | Type::Var(_) | Type::Function { .. } => Err(vec!["_".into()]),
        Type::Record(_) => {
            // A record pattern always matches values of that closed record type
            // (subset field matching). Any unguarded record arm covers.
            let has = flat
                .iter()
                .any(|p| matches!(p.kind, PatternKind::Record(_)));
            if has {
                Ok(())
            } else {
                Err(vec!["{ .. }".into()])
            }
        }
        Type::Named {
            ref name,
            ref module,
            ref args,
        } => {
            // Abstract outside home: no ctor patterns apply.
            if let Some(info) = ctx.abstracts.get(&(module.clone(), name.clone())) {
                if info.home_module != ctx.home {
                    // Outside home nothing to match except catch-all (already checked).
                    return Err(vec!["_".into()]);
                }
                // Inside home: equation in scope — cover underlying.
                let mut map = std::collections::HashMap::new();
                for (param, arg) in info.params.iter().zip(args.iter()) {
                    map.insert(param.clone(), arg.clone());
                }
                let underlying = super::ty::substitute_params(&info.underlying, &map);
                return covers(&underlying, pats, ctx, depth + 1);
            }

            match name.as_str() {
                "Option" => {
                    let inner = args.first().cloned().unwrap_or(Type::Never);
                    cover_ctors(
                        &[
                            ("None", CtorData::Nullary),
                            ("Some", CtorData::Payload(inner)),
                        ],
                        &flat,
                        ctx,
                        depth,
                    )
                }
                "Result" => {
                    let ok = args.first().cloned().unwrap_or(Type::Never);
                    let err = args.get(1).cloned().unwrap_or(Type::Never);
                    cover_ctors(
                        &[
                            ("Ok", CtorData::Payload(ok)),
                            ("Err", CtorData::Payload(err)),
                        ],
                        &flat,
                        ctx,
                        depth,
                    )
                }
                "ArithError" => cover_ctors(
                    &[
                        ("Overflow", CtorData::Nullary),
                        ("DivisionByZero", CtorData::Nullary),
                    ],
                    &flat,
                    ctx,
                    depth,
                ),
                "List" => {
                    let elem = args.first().cloned().unwrap_or(Type::Never);
                    cover_list(&elem, &flat, ctx, depth)
                }
                "AsyncResult" | "Dict" | "Set" | "Decoder" | "JsonValue" | "Bytes" => {
                    Err(vec!["_".into()])
                }
                _ => {
                    // User ADT.
                    if let Some(adt) = ctx.adts.get(&(module.clone(), name.clone())) {
                        let specs: Vec<(String, CtorData)> = adt
                            .ctors
                            .iter()
                            .map(|c| {
                                let data = ctor_data_instantiated(c, &adt.params, args);
                                (c.name.clone(), data)
                            })
                            .collect();
                        let refs: Vec<(&str, CtorData)> =
                            specs.iter().map(|(n, d)| (n.as_str(), d.clone())).collect();
                        cover_ctors(&refs, &flat, ctx, depth)
                    } else {
                        // Unknown named type (foreign): catch-all only.
                        Err(vec!["_".into()])
                    }
                }
            }
        }
        Type::CtorSet {
            ref parent_module,
            ref parent_name,
            ref ctors,
            ref args,
        } => {
            let specs = adt_ctor_specs(parent_module, parent_name, args, ctors, ctx)
                .unwrap_or_default();
            if specs.is_empty() {
                return Err(vec!["_".into()]);
            }
            let refs: Vec<(&str, CtorData)> =
                specs.iter().map(|(n, d)| (n.as_str(), d.clone())).collect();
            cover_ctors(&refs, &flat, ctx, depth)
        }
    }
}

#[derive(Debug, Clone)]
enum CtorData {
    Nullary,
    Payload(Type),
    /// Shape: any occurrence of the ctor covers it fully (subset field match).
    Shape,
}

fn ctor_data_instantiated(c: &CtorInfo, params: &[String], args: &[Type]) -> CtorData {
    match &c.kind {
        CtorShape::Nullary => CtorData::Nullary,
        CtorShape::Payload(p) => {
            let mut map = std::collections::HashMap::new();
            for (param, arg) in params.iter().zip(args.iter()) {
                map.insert(param.clone(), arg.clone());
            }
            CtorData::Payload(super::ty::substitute_params(p, &map))
        }
        CtorShape::Shape(_) => CtorData::Shape,
    }
}

fn cover_ctors(
    ctors: &[(&str, CtorData)],
    pats: &[&Pattern],
    ctx: &ExhaustCtx<'_>,
    depth: usize,
) -> Result<(), Vec<String>> {
    let mut missing = Vec::new();
    for (name, data) in ctors {
        let sub_pats: Vec<&Pattern> = pats
            .iter()
            .filter_map(|p| match &p.kind {
                PatternKind::Ctor(cp) if cp.ctor.name == *name => Some(*p),
                _ => None,
            })
            .collect();
        if sub_pats.is_empty() {
            missing.push((*name).to_string());
            continue;
        }
        match data {
            CtorData::Nullary | CtorData::Shape => {
                // Presence is enough.
            }
            CtorData::Payload(inner) => {
                // Collect payload subpatterns from each matching arm.
                let mut payload_pats: Vec<&Pattern> = Vec::new();
                for p in &sub_pats {
                    if let PatternKind::Ctor(cp) = &p.kind {
                        if let Some(CtorPatternArg::Bare(sub)) = cp.args.first() {
                            payload_pats.push(sub);
                        } else if cp.args.is_empty() {
                            // `Some` without payload pattern — treat as full cover
                            // only if nullary form; for payload ctors empty args
                            // shouldn't parse, but if present it's incomplete.
                        } else {
                            // Named args on a payload ctor — ignore, not full.
                        }
                    }
                }
                if payload_pats.is_empty() {
                    // Ctor name present but no subpattern — if it's written as
                    // bare `Some` that's a parse of nullary; for payload types
                    // the surface is `Some(p)`. Presence of `Some(_)` is catch-all.
                    // If we only saw ctor with no usable subpat, require coverage.
                    // Actually `Some(x)` binding is catch-all for payload via Binding.
                    // Empty payload_pats means incomplete.
                    missing.push(format!("{name}(_)"));
                } else if let Err(sub_missing) = covers(inner, &payload_pats, ctx, depth + 1) {
                    for m in sub_missing {
                        missing.push(format!("{name}({m})"));
                    }
                }
            }
        }
    }
    if missing.is_empty() {
        Ok(())
    } else {
        Err(missing)
    }
}

fn cover_list(
    elem_ty: &Type,
    pats: &[&Pattern],
    ctx: &ExhaustCtx<'_>,
    depth: usize,
) -> Result<(), Vec<String>> {
    // Rest arm with catch-all fixed elements covers every length >= n.
    let mut rest_from: Option<usize> = None;
    let mut has_empty = false;

    for p in pats {
        if let PatternKind::List(lp) = &p.kind {
            let n = lp.elements.len();
            if lp.rest.is_some() {
                if lp.elements.iter().all(is_catch_all) {
                    rest_from = Some(match rest_from {
                        Some(k) => k.min(n),
                        None => n,
                    });
                }
            } else if n == 0 {
                has_empty = true;
            }
        }
    }

    let mut missing = Vec::new();

    if !has_empty && rest_from != Some(0) {
        missing.push("[]".into());
    }

    match rest_from {
        Some(k) => {
            for len in 1..k {
                if !length_fully_covered(pats, len, elem_ty, ctx, depth) {
                    missing.push(format!("[{}]", n_wildcards(len)));
                }
            }
        }
        None => {
            // No total rest arm: infinite remaining lengths are open, unless
            // every concrete length that appears is beside the point — still
            // need a rest or catch-all.
            missing.push("[...rest]".into());
        }
    }

    missing.sort();
    missing.dedup();
    if missing.is_empty() {
        Ok(())
    } else {
        Err(missing)
    }
}

fn length_fully_covered(
    pats: &[&Pattern],
    len: usize,
    elem_ty: &Type,
    ctx: &ExhaustCtx<'_>,
    depth: usize,
) -> bool {
    let mut arms: Vec<&[Pattern]> = Vec::new();
    for p in pats {
        if let PatternKind::List(lp) = &p.kind {
            if lp.rest.is_none() && lp.elements.len() == len {
                arms.push(lp.elements.as_slice());
            }
            if lp.rest.is_some() && lp.elements.len() <= len && lp.elements.iter().all(is_catch_all)
            {
                return true;
            }
        }
    }
    if arms.is_empty() {
        return false;
    }
    for pos in 0..len {
        let sub: Vec<&Pattern> = arms.iter().map(|a| &a[pos]).collect();
        if covers(elem_ty, &sub, ctx, depth + 1).is_err() {
            return false;
        }
    }
    true
}

fn n_wildcards(n: usize) -> String {
    (0..n).map(|_| "_").collect::<Vec<_>>().join(", ")
}

/// Expand or-patterns and peel `as` so each leaf alternative is considered
/// independently for exhaustiveness (R-OR-PATTERN).
fn flatten_pat(pat: &Pattern) -> Vec<&Pattern> {
    match &pat.kind {
        PatternKind::As { inner, .. } => flatten_pat(inner),
        PatternKind::Or(alts) => alts.iter().flat_map(flatten_pat).collect(),
        _ => vec![pat],
    }
}

/// Patterns that count toward exhaustiveness (no guard).
pub fn unguarded_patterns<'a>(arms: &'a [crate::ast::MatchArm]) -> Vec<&'a Pattern> {
    arms.iter()
        .filter(|a| a.guard.is_none())
        .map(|a| &a.pattern)
        .collect()
}

/// ADT (or ctor-set) constructor names still uncovered by `prior` unguarded patterns.
///
/// Used to type catch-all bindings as a residual [`Type::CtorSet`] (R-MATCH-RESIDUAL).
/// Returns `None` when the scrutinee is not a finite ADT / ctor-set (Int, String, …).
/// Returns `Some(empty)` when every constructor is fully covered (redundant catch-all).
pub fn residual_adt_ctors(
    scrut_ty: &Type,
    prior: &[&Pattern],
    ctx: &ExhaustCtx<'_>,
) -> Option<ResidualAdt> {
    if prior.iter().any(|p| is_catch_all(p)) {
        // Prior catch-all covers everything — residual empty.
        return residual_from_ty(scrut_ty, ctx, Vec::new());
    }

    let ty = ctx.unifier.expand_abstract(scrut_ty, ctx.home, ctx.abstracts);
    let ty = ctx.unifier.prune(&ty);

    let (parent_module, parent_name, args, all_ctor_names) = match &ty {
        Type::CtorSet {
            parent_module,
            parent_name,
            ctors,
            args,
        } => (
            parent_module.clone(),
            parent_name.clone(),
            args.clone(),
            ctors.clone(),
        ),
        Type::Named {
            name,
            module,
            args,
        } => {
            // Built-in multi-ctor ADTs.
            let builtin: Option<Vec<String>> = match name.as_str() {
                "Option" => Some(vec!["None".into(), "Some".into()]),
                "Result" => Some(vec!["Ok".into(), "Err".into()]),
                "ArithError" => Some(vec!["Overflow".into(), "DivisionByZero".into()]),
                _ => None,
            };
            if let Some(names) = builtin {
                (module.clone(), name.clone(), args.clone(), names)
            } else if let Some(adt) = ctx.adts.get(&(module.clone(), name.clone())) {
                let names: Vec<String> = adt.ctors.iter().map(|c| c.name.clone()).collect();
                (module.clone(), name.clone(), args.clone(), names)
            } else {
                return None;
            }
        }
        _ => return None,
    };

    if all_ctor_names.is_empty() {
        return None;
    }

    // A constructor is residual if it is still missing under prior patterns.
    let specs = adt_ctor_specs(&parent_module, &parent_name, &args, &all_ctor_names, ctx)?;
    let refs: Vec<(&str, CtorData)> = specs
        .iter()
        .map(|(n, d)| (n.as_str(), d.clone()))
        .collect();
    let flat: Vec<&Pattern> = prior.iter().flat_map(|p| flatten_pat(p)).collect();
    let mut remaining = Vec::new();
    match cover_ctors(&refs, &flat, ctx, 0) {
        Ok(()) => {
            // Fully covered — empty residual.
        }
        Err(missing) => {
            // missing may be `Some(_)` or `Some(…)` — take the ctor name prefix.
            for m in missing {
                let ctor = m.split('(').next().unwrap_or(&m).to_string();
                if all_ctor_names.iter().any(|c| c == &ctor) && !remaining.contains(&ctor) {
                    remaining.push(ctor);
                }
            }
        }
    }

    Some(ResidualAdt {
        parent_module,
        parent_name,
        args,
        remaining,
        all: all_ctor_names,
    })
}

/// Residual constructor set after prior unguarded match arms.
#[derive(Debug, Clone)]
pub struct ResidualAdt {
    pub parent_module: String,
    pub parent_name: String,
    pub args: Vec<Type>,
    /// Constructors not fully covered yet (empty = nothing left).
    pub remaining: Vec<String>,
    /// Full constructor set of the scrutinee (parent ADT or prior ctor-set).
    pub all: Vec<String>,
}

fn residual_from_ty(
    scrut_ty: &Type,
    ctx: &ExhaustCtx<'_>,
    remaining: Vec<String>,
) -> Option<ResidualAdt> {
    let ty = ctx.unifier.expand_abstract(scrut_ty, ctx.home, ctx.abstracts);
    let ty = ctx.unifier.prune(&ty);
    match ty {
        Type::CtorSet {
            parent_module,
            parent_name,
            ctors,
            args,
        } => Some(ResidualAdt {
            parent_module,
            parent_name,
            args,
            remaining,
            all: ctors,
        }),
        Type::Named { name, module, args } => {
            let all = if let Some(adt) = ctx.adts.get(&(module.clone(), name.clone())) {
                adt.ctors.iter().map(|c| c.name.clone()).collect()
            } else {
                match name.as_str() {
                    "Option" => vec!["None".into(), "Some".into()],
                    "Result" => vec!["Ok".into(), "Err".into()],
                    "ArithError" => vec!["Overflow".into(), "DivisionByZero".into()],
                    _ => return None,
                }
            };
            Some(ResidualAdt {
                parent_module: module,
                parent_name: name,
                args,
                remaining,
                all,
            })
        }
        _ => None,
    }
}

fn adt_ctor_specs(
    module: &str,
    name: &str,
    args: &[Type],
    ctor_names: &[String],
    ctx: &ExhaustCtx<'_>,
) -> Option<Vec<(String, CtorData)>> {
    match name {
        "Option" => {
            let inner = args.first().cloned().unwrap_or(Type::Never);
            Some(
                ctor_names
                    .iter()
                    .filter_map(|n| match n.as_str() {
                        "None" => Some((n.clone(), CtorData::Nullary)),
                        "Some" => Some((n.clone(), CtorData::Payload(inner.clone()))),
                        _ => None,
                    })
                    .collect(),
            )
        }
        "Result" => {
            let ok = args.first().cloned().unwrap_or(Type::Never);
            let err = args.get(1).cloned().unwrap_or(Type::Never);
            Some(
                ctor_names
                    .iter()
                    .filter_map(|n| match n.as_str() {
                        "Ok" => Some((n.clone(), CtorData::Payload(ok.clone()))),
                        "Err" => Some((n.clone(), CtorData::Payload(err.clone()))),
                        _ => None,
                    })
                    .collect(),
            )
        }
        "ArithError" => Some(
            ctor_names
                .iter()
                .map(|n| (n.clone(), CtorData::Nullary))
                .collect(),
        ),
        _ => {
            let adt = ctx.adts.get(&(module.to_string(), name.to_string()))?;
            Some(
                ctor_names
                    .iter()
                    .filter_map(|n| {
                        adt.ctors.iter().find(|c| &c.name == n).map(|c| {
                            (
                                c.name.clone(),
                                ctor_data_instantiated(c, &adt.params, args),
                            )
                        })
                    })
                    .collect(),
            )
        }
    }
}

#[cfg(test)]
mod tests {
    use super::super::ty::Unifier;
    use super::*;
    use crate::ast::{ListPattern, ListRest, LowerName, MatchArm, UpperName};
    use crate::diag::{FileId, Span};

    fn span() -> Span {
        Span {
            file: FileId(0),
            start: 0,
            end: 0,
        }
    }

    fn lit_bool(b: bool) -> Pattern {
        Pattern {
            span: span(),
            kind: PatternKind::Literal(PatternLit::Bool(b)),
        }
    }

    fn wild() -> Pattern {
        Pattern {
            span: span(),
            kind: PatternKind::Wildcard,
        }
    }

    fn list_pat(elems: Vec<Pattern>, rest: Option<ListRest>) -> Pattern {
        Pattern {
            span: span(),
            kind: PatternKind::List(ListPattern {
                elements: elems,
                rest,
            }),
        }
    }

    fn ctx<'a>(u: &'a Unifier, abstracts: &'a AbstractTable, adts: &'a AdtTable) -> ExhaustCtx<'a> {
        ExhaustCtx {
            home: "",
            unifier: u,
            abstracts,
            adts,
        }
    }

    #[test]
    fn bool_needs_both() {
        let u = Unifier::new();
        let abstracts = AbstractTable::new();
        let adts = AdtTable::new();
        let c = ctx(&u, &abstracts, &adts);
        let t = lit_bool(true);
        let f = lit_bool(false);
        assert!(matches!(
            check_exhaustive(&Type::Bool, &[&t], &c),
            ExhaustResult::Missing(_)
        ));
        assert_eq!(
            check_exhaustive(&Type::Bool, &[&t, &f], &c),
            ExhaustResult::Exhaustive
        );
    }

    #[test]
    fn list_needs_empty_and_rest() {
        let u = Unifier::new();
        let abstracts = AbstractTable::new();
        let adts = AdtTable::new();
        let c = ctx(&u, &abstracts, &adts);
        let empty = list_pat(vec![], None);
        let rest = list_pat(vec![], Some(ListRest::Wildcard(span())));
        let ty = Type::list(Type::Int);
        assert!(matches!(
            check_exhaustive(&ty, &[&empty], &c),
            ExhaustResult::Missing(_)
        ));
        assert_eq!(
            check_exhaustive(&ty, &[&empty, &rest], &c),
            ExhaustResult::Exhaustive
        );
        let _ = wild();
    }

    #[test]
    fn option_both_ctors() {
        let u = Unifier::new();
        let abstracts = AbstractTable::new();
        let adts = AdtTable::new();
        let c = ctx(&u, &abstracts, &adts);
        let none = Pattern {
            span: span(),
            kind: PatternKind::Ctor(crate::ast::CtorPattern {
                span: span(),
                ctor: UpperName {
                    span: span(),
                    name: "None".into(),
                },
                args: vec![],
            }),
        };
        let some = Pattern {
            span: span(),
            kind: PatternKind::Ctor(crate::ast::CtorPattern {
                span: span(),
                ctor: UpperName {
                    span: span(),
                    name: "Some".into(),
                },
                args: vec![CtorPatternArg::Bare(wild())],
            }),
        };
        let ty = Type::option(Type::Int);
        assert!(matches!(
            check_exhaustive(&ty, &[&none], &c),
            ExhaustResult::Missing(_)
        ));
        assert_eq!(
            check_exhaustive(&ty, &[&none, &some], &c),
            ExhaustResult::Exhaustive
        );
    }

    #[test]
    fn guarded_arms_are_filtered_by_helper() {
        let arm = MatchArm {
            span: span(),
            pattern: wild(),
            guard: Some(crate::ast::Expr {
                span: span(),
                kind: crate::ast::ExprKind::Bool(true),
            }),
            body: crate::ast::Expr {
                span: span(),
                kind: crate::ast::ExprKind::Bool(true),
            },
        };
        let arms = [arm];
        let unguarded = unguarded_patterns(&arms);
        assert!(unguarded.is_empty());
        let _ = LowerName {
            span: span(),
            name: "x".into(),
        };
    }
}
