//! Self-tail-call detection (§5.4): call in tail position to the lexically
//! same function name.

use crate::ast::{Block, BlockItem, ElseBranch, Expr, ExprKind, IfExpr, MatchArm};

/// True when `expr` is a call to the bare name `fn_name` (possibly after
/// labeled/bare args — not through a field/module path).
pub(crate) fn is_self_call(expr: &Expr, fn_name: &str) -> bool {
    match &expr.kind {
        ExprKind::Call { callee, .. } => match &callee.kind {
            ExprKind::Var(n) => n == fn_name,
            _ => false,
        },
        _ => false,
    }
}

/// True when `expr` is in *syntactic* tail position relative to a function body.
/// With required `return`, tail self-calls are `return self(...)`.
pub(crate) fn is_tail_expr(expr: &Expr, fn_name: &str) -> bool {
    match &expr.kind {
        ExprKind::Call { callee, .. } => match &callee.kind {
            ExprKind::Var(n) => n == fn_name,
            _ => false,
        },
        // `return self(...)` is the normal form under required-return (§4.6).
        ExprKind::Return(inner) | ExprKind::Produce(inner) => {
            is_self_call(inner, fn_name) || is_tail_expr(inner, fn_name)
        }
        ExprKind::Block(b) => block_tail_is_self(b, fn_name),
        ExprKind::If(ifx) => if_tail_is_self(ifx, fn_name),
        ExprKind::Ternary {
            then_branch,
            else_branch,
            ..
        } => is_tail_expr(then_branch, fn_name) || is_tail_expr(else_branch, fn_name),
        ExprKind::Match { arms, .. } => arms.iter().any(|a| is_tail_expr(&a.body, fn_name)),
        _ => false,
    }
}

fn block_tail_is_self(block: &Block, fn_name: &str) -> bool {
    match block.items.last() {
        Some(BlockItem::Expr(e)) => is_tail_expr(e, fn_name),
        _ => false,
    }
}

fn if_tail_is_self(ifx: &IfExpr, fn_name: &str) -> bool {
    let then_ok = block_tail_is_self(&ifx.then, fn_name);
    let else_ok = match &ifx.else_ {
        None => false,
        Some(ElseBranch::Block(b)) => block_tail_is_self(b, fn_name),
        Some(ElseBranch::If(inner)) => if_tail_is_self(inner, fn_name),
    };
    then_ok || else_ok
}

/// Does this function body contain at least one self-tail call that should be
/// rewritten to a while loop?
pub(crate) fn needs_tail_loop(body: &Block, fn_name: &str) -> bool {
    block_tail_is_self(body, fn_name)
}

/// Match arms helper for tests.
#[allow(dead_code)]
pub(crate) fn arm_has_self_tail(arm: &MatchArm, fn_name: &str) -> bool {
    is_tail_expr(&arm.body, fn_name)
}
