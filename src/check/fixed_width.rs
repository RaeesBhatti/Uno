//! Fixed-width language carriers (`U8`…`I32`): compile-time literal coercion.
//!
//! These are **not** ADTs. At runtime they are numbers (like `Int`). When the
//! expected type is a fixed-width carrier and the expression is an integer
//! literal in range, the checker accepts it as that type (no AST rewrite).

use std::collections::HashMap;

use crate::ast::{Expr, ExprKind, Module, UnaryOp};
use crate::diag::Span;

use super::ty::Type;

/// Legacy map kept for CheckResult / CLI (always empty: no rewrite needed).
pub type FixedWidthLits = HashMap<u32, String>;

/// Range for a fixed-width language type.
pub(crate) fn fixed_width_range(ty: &Type) -> Option<(&'static str, i64, i64)> {
    match ty {
        Type::U8 => Some(("U8", 0, 255)),
        Type::U16 => Some(("U16", 0, 65535)),
        Type::U32 => Some(("U32", 0, 4_294_967_295)),
        Type::I32 => Some(("I32", -2_147_483_648, 2_147_483_647)),
        _ => None,
    }
}

/// Integer constant from `42` or `-42` (no other expressions).
pub(crate) fn int_literal_value(expr: &Expr) -> Option<(i64, Span)> {
    match &expr.kind {
        ExprKind::Int(n) => Some((*n, expr.span)),
        ExprKind::Unary {
            op: UnaryOp::Neg,
            operand,
        } => match &operand.kind {
            ExprKind::Int(n) => {
                let neg = n.checked_neg()?;
                Some((neg, expr.span))
            }
            _ => None,
        },
        _ => None,
    }
}

/// No-op: fixed-width values are bare numbers; literals need no rewrite.
pub fn apply_fixed_width_literal_wraps(_module: &mut Module, _wraps: &FixedWidthLits) {}
