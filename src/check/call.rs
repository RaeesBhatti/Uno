//! Call protocols (declaration-order labels), ProvenInert, and reorder for fmt
//! (R-M3-1 / R-M3-2).

use std::collections::HashMap;

use crate::ast::{
    Arg, BinaryOp, Block, BlockItem, Decl, ElseBranch, Expr, ExprKind, MatchArm, Module, Pattern,
    PatternKind, RecordItem, UnaryOp,
};
use crate::diag::Span;

use super::ty::Type;

/// Declaration-order labeled call protocol for one resolved callee.
#[derive(Debug, Clone, PartialEq)]
pub struct CallProtocol {
    /// Parameter labels in declaration order.
    pub labels: Vec<String>,
    /// Parameter types in declaration order (parallel to `labels`).
    pub param_types: Vec<Type>,
    pub return_type: Type,
    /// When true, the first parameter is the pipe-fill slot (§5.1).
    pub pipe_fills_first: bool,
}

impl CallProtocol {
    pub fn new(
        labels: Vec<String>,
        param_types: Vec<Type>,
        return_type: Type,
        pipe_fills_first: bool,
    ) -> Self {
        // Labeled protocols require parallel labels/types. Payload/positional
        // schemes use `protocol: None` instead of an empty-label protocol.
        debug_assert_eq!(
            labels.len(),
            param_types.len(),
            "CallProtocol labels and param_types must be parallel"
        );
        CallProtocol {
            labels,
            param_types,
            return_type,
            pipe_fills_first,
        }
    }

    pub fn positional_function_type(&self) -> Type {
        Type::Function {
            params: self.param_types.clone(),
            ret: Box::new(self.return_type.clone()),
        }
    }
}

/// Map from call-expression span start to the resolved protocol (R-M3-1).
pub type CallProtocols = HashMap<u32, CallProtocol>;

/// Syntactic ProvenInert classification (R-M3-2). Literals, names, constructor
/// references, and lambdas are inert; a composite is inert only when evaluation
/// cannot invoke user/foreign code or perform control flow.
pub fn proven_inert(expr: &Expr) -> bool {
    match &expr.kind {
        ExprKind::Int(_)
        | ExprKind::Float(_)
        | ExprKind::Bool(_)
        | ExprKind::Str(_)
        | ExprKind::Void
        | ExprKind::Var(_)
        | ExprKind::CtorName(_) => true,
        ExprKind::Lambda { .. } => true,
        ExprKind::List(xs) => xs.iter().all(proven_inert),
        ExprKind::Record(items) => items.iter().all(|item| match item {
            RecordItem::Field { value, .. } => proven_inert(value),
            RecordItem::Spread(e) => proven_inert(e),
        }),
        ExprKind::DictLit(entries) => entries
            .iter()
            .all(|e| proven_inert(&e.key) && proven_inert(&e.value)),
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => proven_inert(base),
        // Index is `get` sugar — not proven-inert (lookup / user code path).
        ExprKind::Index { .. } => false,
        ExprKind::Unary {
            op: UnaryOp::Not | UnaryOp::Neg,
            operand,
        } => proven_inert(operand),
        ExprKind::Binary { op, lhs, rhs } => {
            // Operators are language-level, not user code — inert when children are.
            match op {
                BinaryOp::Add
                | BinaryOp::Sub
                | BinaryOp::Mul
                | BinaryOp::Div
                | BinaryOp::Rem
                | BinaryOp::Lt
                | BinaryOp::Le
                | BinaryOp::Gt
                | BinaryOp::Ge
                | BinaryOp::Eq
                | BinaryOp::Ne
                | BinaryOp::And
                | BinaryOp::Or
                | BinaryOp::Coalesce => proven_inert(lhs) && proven_inert(rhs),
            }
        }
        ExprKind::Template(t) => t.rest.iter().all(|(hole, _)| proven_inert(hole)),
        // Calls, control flow, effects, pipes — conservatively effectful.
        ExprKind::Call { .. }
        | ExprKind::Block(_)
        | ExprKind::If(_)
        | ExprKind::Ternary { .. }
        | ExprKind::Match { .. }
        | ExprKind::Pipe { .. }
        | ExprKind::Propagate(_)
        | ExprKind::Await(_)
        | ExprKind::Return(_)
        | ExprKind::Produce(_)
        | ExprKind::Panic(_)
        | ExprKind::Inspect(_)
        | ExprKind::Discard(_) => false,
    }
}

/// Warning produced when reordering would reverse non-inert arguments.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReorderWarning {
    pub span: Span,
    pub message: String,
}

/// Reorder labeled arguments of resolved declared calls into declaration order
/// (R-M3-1). Emits R-M3-2 warnings when the permutation reverses relative order
/// of non-inert arguments.
///
/// Bare (pun) and spread args keep their relative positions among labeled
/// args by being associated with their labels (puns) or left at the front
/// (spreads, constructor form).
pub fn normalize_call_arg_order(
    module: &Module,
    protocols: &CallProtocols,
) -> (Module, Vec<ReorderWarning>) {
    let mut warnings = Vec::new();
    let mut out = module.clone();
    for decl in &mut out.decls {
        rewrite_decl(decl, protocols, &mut warnings);
    }
    (out, warnings)
}

/// Apply protocols to rewrite a module's call argument order in place.
pub fn reorder_args_for_print(
    module: &mut Module,
    protocols: &CallProtocols,
) -> Vec<ReorderWarning> {
    let mut warnings = Vec::new();
    for decl in &mut module.decls {
        rewrite_decl(decl, protocols, &mut warnings);
    }
    warnings
}

fn rewrite_decl(decl: &mut Decl, protocols: &CallProtocols, warnings: &mut Vec<ReorderWarning>) {
    match decl {
        Decl::Function(f) => rewrite_block(&mut f.body, protocols, warnings),
        Decl::Let(l) => rewrite_expr(&mut l.value, protocols, warnings),
        Decl::Test(t) => rewrite_block(&mut t.body, protocols, warnings),
        Decl::TypeAdt(_) | Decl::TypeAbstract(_) | Decl::Extern(_) => {}
    }
}

fn rewrite_block(block: &mut Block, protocols: &CallProtocols, warnings: &mut Vec<ReorderWarning>) {
    for item in &mut block.items {
        match item {
            BlockItem::Let(l) => rewrite_expr(&mut l.value, protocols, warnings),
            BlockItem::Expr(e) => rewrite_expr(e, protocols, warnings),
        }
    }
}

fn rewrite_expr(expr: &mut Expr, protocols: &CallProtocols, warnings: &mut Vec<ReorderWarning>) {
    match &mut expr.kind {
        ExprKind::Call { callee, args } => {
            rewrite_expr(callee, protocols, warnings);
            for arg in args.iter_mut() {
                match arg {
                    Arg::Labeled { value, .. } | Arg::Bare(value) | Arg::Spread(value) => {
                        rewrite_expr(value, protocols, warnings);
                    }
                }
            }
            if let Some(proto) = protocols.get(&expr.span.start) {
                *args = reorder_args(args, proto, expr.span, warnings);
            }
        }
        ExprKind::Field { base, .. }
        | ExprKind::OptField { base, .. }
        | ExprKind::Unary { operand: base, .. }
        | ExprKind::Propagate(base)
        | ExprKind::Await(base)
        | ExprKind::Return(base)
        | ExprKind::Produce(base)
        | ExprKind::Panic(base)
        | ExprKind::Inspect(base)
        | ExprKind::Discard(base) => rewrite_expr(base, protocols, warnings),
        ExprKind::Index { base, index } => {
            rewrite_expr(base, protocols, warnings);
            rewrite_expr(index, protocols, warnings);
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            rewrite_expr(lhs, protocols, warnings);
            rewrite_expr(rhs, protocols, warnings);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            rewrite_expr(cond, protocols, warnings);
            rewrite_expr(then_branch, protocols, warnings);
            rewrite_expr(else_branch, protocols, warnings);
        }
        ExprKind::List(xs) => {
            for x in xs {
                rewrite_expr(x, protocols, warnings);
            }
        }
        ExprKind::Record(items) => {
            for item in items {
                match item {
                    RecordItem::Field { value, .. } => rewrite_expr(value, protocols, warnings),
                    RecordItem::Spread(e) => rewrite_expr(e, protocols, warnings),
                }
            }
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                rewrite_expr(&mut e.key, protocols, warnings);
                rewrite_expr(&mut e.value, protocols, warnings);
            }
        }
        ExprKind::Lambda { body, .. } => rewrite_expr(body, protocols, warnings),
        ExprKind::Block(b) => rewrite_block(b, protocols, warnings),
        ExprKind::If(ifx) => {
            rewrite_expr(&mut ifx.cond, protocols, warnings);
            rewrite_block(&mut ifx.then, protocols, warnings);
            if let Some(else_) = &mut ifx.else_ {
                rewrite_else(else_, protocols, warnings);
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            rewrite_expr(scrutinee, protocols, warnings);
            for arm in arms {
                rewrite_arm(arm, protocols, warnings);
            }
        }
        ExprKind::Template(t) => {
            for (hole, _) in &mut t.rest {
                rewrite_expr(hole, protocols, warnings);
            }
        }
        ExprKind::Int(_)
        | ExprKind::Float(_)
        | ExprKind::Bool(_)
        | ExprKind::Str(_)
        | ExprKind::Void
        | ExprKind::Var(_)
        | ExprKind::CtorName(_) => {}
    }
}

fn rewrite_else(
    else_: &mut ElseBranch,
    protocols: &CallProtocols,
    warnings: &mut Vec<ReorderWarning>,
) {
    match else_ {
        ElseBranch::Block(b) => rewrite_block(b, protocols, warnings),
        ElseBranch::If(ifx) => {
            rewrite_expr(&mut ifx.cond, protocols, warnings);
            rewrite_block(&mut ifx.then, protocols, warnings);
            if let Some(e) = &mut ifx.else_ {
                rewrite_else(e, protocols, warnings);
            }
        }
    }
}

fn rewrite_arm(arm: &mut MatchArm, protocols: &CallProtocols, warnings: &mut Vec<ReorderWarning>) {
    if let Some(g) = &mut arm.guard {
        rewrite_expr(g, protocols, warnings);
    }
    rewrite_expr(&mut arm.body, protocols, warnings);
    let _ = &arm.pattern; // patterns have no call exprs
    let _ = PatternKind::Wildcard;
    let _: &Pattern = &arm.pattern;
}

fn reorder_args(
    args: &[Arg],
    proto: &CallProtocol,
    call_span: Span,
    warnings: &mut Vec<ReorderWarning>,
) -> Vec<Arg> {
    // Separate spreads (constructor) from labeled/bare.
    let mut spreads = Vec::new();
    let mut labeled: Vec<(String, Arg, bool)> = Vec::new(); // label, arg, inert

    for arg in args {
        match arg {
            Arg::Spread(e) => {
                spreads.push(Arg::Spread(e.clone()));
            }
            Arg::Labeled { label, value } => {
                let inert = proven_inert(value);
                labeled.push((
                    label.name.clone(),
                    Arg::Labeled {
                        label: label.clone(),
                        value: value.clone(),
                    },
                    inert,
                ));
            }
            Arg::Bare(e) => {
                // Pun: label = identifier name when Var.
                if let ExprKind::Var(name) = &e.kind {
                    let inert = proven_inert(e);
                    labeled.push((name.clone(), Arg::Bare(e.clone()), inert));
                } else {
                    // Payload / positional — leave in place relative to others;
                    // no declaration-order for bare non-puns.
                    labeled.push((String::new(), Arg::Bare(e.clone()), proven_inert(e)));
                }
            }
        }
    }

    // Only reorder when every non-spread arg has a known label in the protocol.
    let all_labeled = labeled
        .iter()
        .all(|(lab, _, _)| lab.is_empty() || proto.labels.iter().any(|l| l == lab));
    if !all_labeled {
        return args.to_vec();
    }

    // Detect non-inert relative-order reversal before sorting.
    let non_inert_labels: Vec<&str> = labeled
        .iter()
        .filter(|(_, _, inert)| !*inert)
        .filter(|(lab, _, _)| !lab.is_empty())
        .map(|(lab, _, _)| lab.as_str())
        .collect();
    if non_inert_labels.len() >= 2 {
        let mut decl_pos: HashMap<&str, usize> = HashMap::new();
        for (i, l) in proto.labels.iter().enumerate() {
            decl_pos.insert(l.as_str(), i);
        }
        let written_order: Vec<usize> = non_inert_labels
            .iter()
            .filter_map(|l| decl_pos.get(l).copied())
            .collect();
        let mut sorted = written_order.clone();
        sorted.sort_unstable();
        if written_order != sorted {
            warnings.push(ReorderWarning {
                span: call_span,
                message:
                    "reordering labeled arguments changes evaluation order of non-inert arguments"
                        .into(),
            });
        }
    }

    // Stable partition: empty-label (positional bare) stay first in written
    // relative order among themselves; labeled args sort by declaration index.
    let mut with_idx: Vec<(usize, Arg)> = Vec::new();
    let mut bare_pos = Vec::new();
    for (lab, arg, _) in labeled {
        if lab.is_empty() {
            bare_pos.push(arg);
        } else {
            let idx = proto
                .labels
                .iter()
                .position(|l| l == &lab)
                .unwrap_or(usize::MAX);
            with_idx.push((idx, arg));
        }
    }
    with_idx.sort_by_key(|(i, _)| *i);

    let mut out = spreads;
    out.extend(bare_pos);
    out.extend(with_idx.into_iter().map(|(_, a)| a));
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::diag::FileId;

    fn span(start: u32, end: u32) -> Span {
        Span {
            file: FileId(0),
            start,
            end,
        }
    }

    #[test]
    fn literals_and_lambdas_are_inert() {
        let lit = Expr {
            span: span(0, 1),
            kind: ExprKind::Int(1),
        };
        assert!(proven_inert(&lit));
        let lam = Expr {
            span: span(0, 1),
            kind: ExprKind::Lambda {
                params: vec![],
                body: Box::new(lit.clone()),
            },
        };
        assert!(proven_inert(&lam));
        let call = Expr {
            span: span(0, 1),
            kind: ExprKind::Call {
                callee: Box::new(Expr {
                    span: span(0, 1),
                    kind: ExprKind::Var("f".into()),
                }),
                args: vec![],
            },
        };
        assert!(!proven_inert(&call));
    }
}
