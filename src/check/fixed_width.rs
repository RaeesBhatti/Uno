//! Fixed-width language carriers (`U8`…`I32`): compile-time literal coercion
//! and numeric least-upper-bound for Result-producing arithmetic (R-ARITH-RESULT).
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

/// Ok-domain tag for numeric `+ - * / %` / unary `-` (span start → domain).
/// Used by codegen so the runtime can bounds-check the fixed-width Ok type.
pub type ArithDomains = HashMap<u32, ArithDomain>;

/// Runtime/check domain for the Ok payload of arithmetic `Result`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ArithDomain {
    U8,
    U16,
    U32,
    I32,
    UInt,
    Int,
    Float,
}

impl ArithDomain {
    pub fn as_str(self) -> &'static str {
        match self {
            ArithDomain::U8 => "U8",
            ArithDomain::U16 => "U16",
            ArithDomain::U32 => "U32",
            ArithDomain::I32 => "I32",
            ArithDomain::UInt => "UInt",
            ArithDomain::Int => "Int",
            ArithDomain::Float => "Float",
        }
    }

    pub fn from_type(ty: &Type) -> Option<Self> {
        match ty {
            Type::U8 => Some(ArithDomain::U8),
            Type::U16 => Some(ArithDomain::U16),
            Type::U32 => Some(ArithDomain::U32),
            Type::I32 => Some(ArithDomain::I32),
            Type::UInt => Some(ArithDomain::UInt),
            Type::Int => Some(ArithDomain::Int),
            Type::Float => Some(ArithDomain::Float),
            _ => None,
        }
    }

    pub fn to_type(self) -> Type {
        match self {
            ArithDomain::U8 => Type::U8,
            ArithDomain::U16 => Type::U16,
            ArithDomain::U32 => Type::U32,
            ArithDomain::I32 => Type::I32,
            ArithDomain::UInt => Type::UInt,
            ArithDomain::Int => Type::Int,
            ArithDomain::Float => Type::Float,
        }
    }
}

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

/// Types that participate in integer comparisons with Int (not UInt/Float lanes).
pub(crate) fn widens_to_int(ty: &Type) -> bool {
    matches!(
        ty,
        Type::Int | Type::U8 | Type::U16 | Type::U32 | Type::I32
    )
}

/// Rank for integer-family lub: higher = larger Ok type.
/// `U32` and `I32` share width but differ in signedness — mixed → `Int`.
fn int_family_rank(ty: &Type) -> Option<u8> {
    match ty {
        Type::U8 => Some(1),
        Type::U16 => Some(2),
        Type::U32 => Some(3),
        Type::I32 => Some(4),
        Type::Int => Some(5),
        _ => None,
    }
}

fn is_int_family(ty: &Type) -> bool {
    int_family_rank(ty).is_some()
}

/// Least upper bound of two numeric operand types for arithmetic Ok payload.
///
/// Lanes (no cross-lane mix except fixed-width with `Int`):
/// - Integer family: `U8 < U16 < U32 < I32 < Int` (`U32`+`I32` → `Int`)
/// - `UInt` + `UInt` → `UInt`
/// - `Float` + `Float` → `Float`
pub(crate) fn numeric_lub(lt: &Type, rt: &Type) -> Option<Type> {
    match (lt, rt) {
        (Type::Float, Type::Float) => Some(Type::Float),
        (Type::UInt, Type::UInt) => Some(Type::UInt),
        (a, b) if is_int_family(a) && is_int_family(b) => {
            // Signedness conflict at 32-bit: promote to Int.
            if matches!(
                (a, b),
                (Type::U32, Type::I32) | (Type::I32, Type::U32)
            ) {
                return Some(Type::Int);
            }
            let ra = int_family_rank(a).unwrap();
            let rb = int_family_rank(b).unwrap();
            if ra >= rb {
                Some(a.clone())
            } else {
                Some(b.clone())
            }
        }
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
