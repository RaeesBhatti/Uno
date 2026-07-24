//! Control-flow refinement (R-FLOW-REFINE).
//!
//! Tracks simple path facts about local bindings so `/` and `%` can reject
//! proven-zero divisors, and so a branch after `x != 0` treats `x` as nonzero.

use std::collections::HashMap;

use crate::ast::{BinaryOp, Expr, ExprKind, UnaryOp};

/// Fact about an integer binding on the current path.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum IntFact {
    /// Proven `≠ 0` (e.g. true branch of `x != 0`).
    NonZero,
    /// Proven `== 0` (e.g. true branch of `x == 0`).
    Zero,
}

/// Status of a divisor expression for `/` and `%`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[allow(dead_code)] // retained for possible future refinement lints
pub(crate) enum DivisorStatus {
    Zero,
    NonZero,
    Unknown,
}

/// Facts contributed by evaluating a Bool condition.
/// `on_true` applies when the condition is true; `on_false` when false.
#[derive(Debug, Clone, Default)]
pub(crate) struct CondFacts {
    pub(crate) on_true: HashMap<String, IntFact>,
    pub(crate) on_false: HashMap<String, IntFact>,
}

/// Extract refinements from a condition expression (best-effort, incomplete).
///
/// Recognized (and parentheses-erased forms of the same):
/// - `x == 0`, `0 == x` → true: Zero, false: NonZero
/// - `x != 0`, `0 != x` → true: NonZero, false: Zero
pub(crate) fn facts_from_condition(cond: &Expr) -> CondFacts {
    let mut out = CondFacts::default();
    match &cond.kind {
        ExprKind::Binary { op, lhs, rhs } => match op {
            BinaryOp::Eq => {
                if let Some(name) = var_vs_zero(lhs, rhs) {
                    out.on_true.insert(name.clone(), IntFact::Zero);
                    out.on_false.insert(name, IntFact::NonZero);
                }
            }
            BinaryOp::Ne => {
                if let Some(name) = var_vs_zero(lhs, rhs) {
                    out.on_true.insert(name.clone(), IntFact::NonZero);
                    out.on_false.insert(name, IntFact::Zero);
                }
            }
            BinaryOp::And => {
                // Both sides true: intersect by taking all true-facts from each.
                let l = facts_from_condition(lhs);
                let r = facts_from_condition(rhs);
                for (k, v) in l.on_true {
                    out.on_true.insert(k, v);
                }
                for (k, v) in r.on_true {
                    out.on_true.insert(k, v);
                }
                // False branch of `A && B` is not simply “A false or B false”
                // without path splitting — leave on_false empty for &&.
            }
            _ => {}
        },
        _ => {}
    }
    out
}

/// `x` if one side is var `x` and the other is integer literal `0` (or `-0`).
fn var_vs_zero(lhs: &Expr, rhs: &Expr) -> Option<String> {
    if is_zero_literal(rhs) {
        return var_name(lhs);
    }
    if is_zero_literal(lhs) {
        return var_name(rhs);
    }
    None
}

fn var_name(expr: &Expr) -> Option<String> {
    match &expr.kind {
        ExprKind::Var(n) => Some(n.clone()),
        _ => None,
    }
}

pub(crate) fn is_zero_literal(expr: &Expr) -> bool {
    match &expr.kind {
        ExprKind::Int(0) => true,
        ExprKind::Float(f) => *f == 0.0,
        ExprKind::Unary {
            op: UnaryOp::Neg,
            operand,
        } => match &operand.kind {
            ExprKind::Int(0) => true,
            ExprKind::Float(f) => *f == 0.0,
            _ => false,
        },
        _ => false,
    }
}

/// Nonzero integer or float literal (for `/` / `%` divisors).
#[allow(dead_code)] // retained with divisor_status for future lints
pub(crate) fn is_nonzero_numeric_literal(expr: &Expr) -> bool {
    match &expr.kind {
        ExprKind::Int(n) => *n != 0,
        ExprKind::Float(f) => *f != 0.0,
        ExprKind::Unary {
            op: UnaryOp::Neg,
            operand,
        } => match &operand.kind {
            ExprKind::Int(n) => *n != 0,
            ExprKind::Float(f) => *f != 0.0,
            _ => false,
        },
        _ => false,
    }
}

/// Classify a divisor using path facts + literal inspection.
/// (R-ARITH-RESULT: `/`/`%` no longer require proven nonzero at typecheck time.)
#[allow(dead_code)]
pub(crate) fn divisor_status(expr: &Expr, facts: &[HashMap<String, IntFact>]) -> DivisorStatus {
    if is_zero_literal(expr) {
        return DivisorStatus::Zero;
    }
    if is_nonzero_numeric_literal(expr) {
        return DivisorStatus::NonZero;
    }
    if let ExprKind::Var(name) = &expr.kind {
        for frame in facts.iter().rev() {
            if let Some(f) = frame.get(name) {
                return match f {
                    IntFact::Zero => DivisorStatus::Zero,
                    IntFact::NonZero => DivisorStatus::NonZero,
                };
            }
        }
    }
    DivisorStatus::Unknown
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ast::{BinaryOp, Expr, ExprKind};
    use crate::diag::{FileId, Span};

    fn sp() -> Span {
        Span {
            file: FileId(0),
            start: 0,
            end: 1,
        }
    }

    fn var(name: &str) -> Expr {
        Expr {
            span: sp(),
            kind: ExprKind::Var(name.into()),
        }
    }

    fn int(n: i64) -> Expr {
        Expr {
            span: sp(),
            kind: ExprKind::Int(n),
        }
    }

    fn bin(op: BinaryOp, lhs: Expr, rhs: Expr) -> Expr {
        Expr {
            span: sp(),
            kind: ExprKind::Binary {
                op,
                lhs: Box::new(lhs),
                rhs: Box::new(rhs),
            },
        }
    }

    #[test]
    fn ne_zero_refines_true_nonzero() {
        let c = bin(BinaryOp::Ne, var("b"), int(0));
        let f = facts_from_condition(&c);
        assert_eq!(f.on_true.get("b"), Some(&IntFact::NonZero));
        assert_eq!(f.on_false.get("b"), Some(&IntFact::Zero));
    }

    #[test]
    fn eq_zero_refines_true_zero() {
        let c = bin(BinaryOp::Eq, int(0), var("n"));
        let f = facts_from_condition(&c);
        assert_eq!(f.on_true.get("n"), Some(&IntFact::Zero));
        assert_eq!(f.on_false.get("n"), Some(&IntFact::NonZero));
    }

    fn float(n: f64) -> Expr {
        Expr {
            span: sp(),
            kind: ExprKind::Float(n),
        }
    }

    #[test]
    fn divisor_literal_and_facts() {
        assert_eq!(divisor_status(&int(0), &[]), DivisorStatus::Zero);
        assert_eq!(divisor_status(&int(3), &[]), DivisorStatus::NonZero);
        assert_eq!(divisor_status(&float(0.0), &[]), DivisorStatus::Zero);
        assert_eq!(divisor_status(&float(2.5), &[]), DivisorStatus::NonZero);
        let mut frame = HashMap::new();
        frame.insert("b".into(), IntFact::NonZero);
        assert_eq!(
            divisor_status(&var("b"), &[frame.clone()]),
            DivisorStatus::NonZero
        );
        frame.insert("b".into(), IntFact::Zero);
        assert_eq!(divisor_status(&var("b"), &[frame]), DivisorStatus::Zero);
    }
}
