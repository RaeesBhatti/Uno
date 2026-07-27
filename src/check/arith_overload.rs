//! Type-directed operator overloading (R-ARITH-OVERLOAD / R-OP-OVERLOAD).
//!
//! Surface operators resolve to home-module functions by **matching parameter
//! types** — never by encoding type spellings into identifiers.
//!
//! | Surface | Method |
//! |---------|--------|
//! | `+` | `add` (numeric → often `Result`; `String+String` → `String`) |
//! | `- * / %` | `sub` / `mul` / `div` / `rem` |
//! | unary `-` | `neg` |
//! | `==` / `!=` | `eq` (`!=` is `!eq(…)`) |
//! | `< <= > >=` | `lt` / `le` / `gt` / `ge` |

use std::collections::HashMap;

use crate::ast::BinaryOp;

use super::env::ValueBinding;
use super::to_string::companion_module;
use super::ty::{AbstractTable, Type, Unifier};

/// Operator expression span `(start, end)` → resolved overload for codegen.
///
/// Keyed by full span so nested ops (e.g. `a == b || c == d`) do not collide
/// when they share a start byte.
pub type ArithOpTargets = HashMap<(u32, u32), ArithOpTarget>;

/// Where to call the resolved operator function.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ArithOpTarget {
    /// Home module path of the winning export (`std/ono/int`, user path, …).
    pub module_path: String,
    /// Function name (`add`, `eq`, `lt`, …).
    pub method: String,
    /// Overload index within that name on the home module.
    pub overload_index: u32,
    /// True when the function is defined in the module being checked.
    pub local: bool,
    /// When true, codegen wraps the call in `!` (surface `!=` via `eq`).
    pub invert: bool,
}

/// Operator method name for binary ops on the overload protocol.
///
/// `!=` maps to `"eq"` (caller sets [`ArithOpTarget::invert`]).
pub(crate) fn binary_method(op: BinaryOp) -> Option<&'static str> {
    match op {
        BinaryOp::Add => Some("add"),
        BinaryOp::Sub => Some("sub"),
        BinaryOp::Mul => Some("mul"),
        BinaryOp::Div => Some("div"),
        BinaryOp::Rem => Some("rem"),
        BinaryOp::Eq | BinaryOp::Ne => Some("eq"),
        BinaryOp::Lt => Some("lt"),
        BinaryOp::Le => Some("le"),
        BinaryOp::Gt => Some("gt"),
        BinaryOp::Ge => Some("ge"),
        BinaryOp::And | BinaryOp::Or | BinaryOp::Coalesce => None,
    }
}

pub(crate) fn unary_neg_method() -> &'static str {
    "neg"
}

pub(crate) fn op_inverts(op: BinaryOp) -> bool {
    matches!(op, BinaryOp::Ne)
}

/// Intrinsic overload when std packages are not on the graph.
#[derive(Debug, Clone)]
pub(crate) struct IntrinsicOverload {
    pub(crate) method: &'static str,
    pub(crate) left: Type,
    /// `None` for unary `neg`.
    pub(crate) right: Option<Type>,
    /// Full return type of the operator expression.
    pub(crate) ret: Type,
    pub(crate) home: &'static str,
}

/// Finite language-scalar / String matrix (type identity, not names).
pub(crate) fn intrinsic_op_overloads() -> Vec<IntrinsicOverload> {
    use Type::*;
    let mut out = Vec::new();

    // ── String concatenation ───────────────────────────────────────────
    out.push(IntrinsicOverload {
        method: "add",
        left: String,
        right: Some(String),
        ret: String,
        home: "std/ono/string",
    });

    // ── Numeric arithmetic ─────────────────────────────────────────────
    let carriers: &[(&str, Type)] = &[
        ("std/ono/int", Int),
        ("std/ono/uint", UInt),
        ("std/ono/float", Float),
        ("std/ono/u8", U8),
        ("std/ono/u16", U16),
        ("std/ono/u32", U32),
        ("std/ono/i32", I32),
    ];
    for (home, ty) in carriers {
        for method in ["add", "sub", "mul", "div", "rem"] {
            out.push(IntrinsicOverload {
                method,
                left: ty.clone(),
                right: Some(ty.clone()),
                ret: Type::arith_result(ty.clone()),
                home,
            });
        }
        out.push(IntrinsicOverload {
            method: "neg",
            left: ty.clone(),
            right: None,
            ret: Type::arith_result(ty.clone()),
            home,
        });
    }

    let fixed: &[Type] = &[U8, U16, U32, I32];
    for method in ["add", "sub", "mul", "div", "rem"] {
        for fw in fixed {
            out.push(IntrinsicOverload {
                method,
                left: fw.clone(),
                right: Some(Int),
                ret: Type::arith_result(Int),
                home: "std/ono/int",
            });
            out.push(IntrinsicOverload {
                method,
                left: Int,
                right: Some(fw.clone()),
                ret: Type::arith_result(Int),
                home: "std/ono/int",
            });
        }
        for a in fixed {
            for b in fixed {
                if a == b {
                    continue;
                }
                out.push(IntrinsicOverload {
                    method,
                    left: a.clone(),
                    right: Some(b.clone()),
                    ret: Type::arith_result(Int),
                    home: "std/ono/int",
                });
            }
        }
    }

    // ── Equality (`eq` → Bool) ─────────────────────────────────────────
    let eq_homes: &[(&str, Type)] = &[
        ("std/ono/bool", Bool),
        ("std/ono/int", Int),
        ("std/ono/uint", UInt),
        ("std/ono/float", Float),
        ("std/ono/string", String),
        ("std/ono/u8", U8),
        ("std/ono/u16", U16),
        ("std/ono/u32", U32),
        ("std/ono/i32", I32),
    ];
    for (home, ty) in eq_homes {
        out.push(IntrinsicOverload {
            method: "eq",
            left: ty.clone(),
            right: Some(ty.clone()),
            ret: Bool,
            home,
        });
    }
    // Cross fixed-width / Int equality (widened compare), owned by std/ono/int.
    for fw in fixed {
        out.push(IntrinsicOverload {
            method: "eq",
            left: fw.clone(),
            right: Some(Int),
            ret: Bool,
            home: "std/ono/int",
        });
        out.push(IntrinsicOverload {
            method: "eq",
            left: Int,
            right: Some(fw.clone()),
            ret: Bool,
            home: "std/ono/int",
        });
    }
    for a in fixed {
        for b in fixed {
            if a == b {
                continue;
            }
            out.push(IntrinsicOverload {
                method: "eq",
                left: a.clone(),
                right: Some(b.clone()),
                ret: Bool,
                home: "std/ono/int",
            });
        }
    }

    // ── Ordering (`lt`/`le`/`gt`/`ge` → Bool) ──────────────────────────
    let ord_homes: &[(&str, Type)] = &[
        ("std/ono/int", Int),
        ("std/ono/uint", UInt),
        ("std/ono/float", Float),
        ("std/ono/string", String),
        ("std/ono/u8", U8),
        ("std/ono/u16", U16),
        ("std/ono/u32", U32),
        ("std/ono/i32", I32),
    ];
    for (home, ty) in ord_homes {
        for method in ["lt", "le", "gt", "ge"] {
            out.push(IntrinsicOverload {
                method,
                left: ty.clone(),
                right: Some(ty.clone()),
                ret: Bool,
                home,
            });
        }
    }
    for method in ["lt", "le", "gt", "ge"] {
        for fw in fixed {
            out.push(IntrinsicOverload {
                method,
                left: fw.clone(),
                right: Some(Int),
                ret: Bool,
                home: "std/ono/int",
            });
            out.push(IntrinsicOverload {
                method,
                left: Int,
                right: Some(fw.clone()),
                ret: Bool,
                home: "std/ono/int",
            });
        }
        for a in fixed {
            for b in fixed {
                if a == b {
                    continue;
                }
                out.push(IntrinsicOverload {
                    method,
                    left: a.clone(),
                    right: Some(b.clone()),
                    ret: Bool,
                    home: "std/ono/int",
                });
            }
        }
    }

    out
}

/// Alias kept for existing call sites.
pub(crate) fn intrinsic_arith_overloads() -> Vec<IntrinsicOverload> {
    intrinsic_op_overloads()
}

/// Does this binding accept positional args of types `arg_tys` (trial unify)?
pub(crate) fn binding_matches_args(
    binding: &ValueBinding,
    arg_tys: &[Type],
    unifier: &mut Unifier,
    home: &str,
    abstracts: &AbstractTable,
) -> Option<Type> {
    let saved_subst = unifier.subst_snapshot();
    let saved_next = unifier.next_var_snapshot();
    let ty = if binding.generics.is_empty() {
        binding.ty.clone()
    } else {
        super::ty::instantiate(&binding.generics, &binding.ty, unifier)
    };
    let result = match unifier.prune(&ty) {
        Type::Function { params, ret } if params.len() == arg_tys.len() => {
            let mut ok = true;
            for (p, a) in params.iter().zip(arg_tys.iter()) {
                if unifier.unify(p, a, home, abstracts).is_err() {
                    ok = false;
                    break;
                }
            }
            if ok { Some(unifier.prune(&ret)) } else { None }
        }
        _ => None,
    };
    unifier.restore_snapshot(saved_subst, saved_next);
    if result.is_none() {
        return None;
    }
    let saved_subst = unifier.subst_snapshot();
    let saved_next = unifier.next_var_snapshot();
    let ty = if binding.generics.is_empty() {
        binding.ty.clone()
    } else {
        super::ty::instantiate(&binding.generics, &binding.ty, unifier)
    };
    let ret = match unifier.prune(&ty) {
        Type::Function { params, ret } if params.len() == arg_tys.len() => {
            for (p, a) in params.iter().zip(arg_tys.iter()) {
                let _ = unifier.unify(p, a, home, abstracts);
            }
            Some(unifier.prune(&ret))
        }
        _ => None,
    };
    unifier.restore_snapshot(saved_subst, saved_next);
    ret
}

/// Homes to search for binary `L op R`: companions of L and R (deduped).
pub(crate) fn binary_search_homes(left: &Type, right: &Type, current_home: &str) -> Vec<String> {
    let mut homes = Vec::new();
    if let Some(h) = companion_module(left, current_home) {
        homes.push(h);
    }
    if let Some(h) = companion_module(right, current_home) {
        if !homes.contains(&h) {
            homes.push(h);
        }
    }
    homes
}

pub(crate) fn unary_search_home(operand: &Type, current_home: &str) -> Option<String> {
    companion_module(operand, current_home)
}

/// JS export name for an overload index (`add`, `add$1`, …).
#[allow(dead_code)]
pub(crate) fn mangled_export_name(method: &str, overload_index: u32) -> String {
    if overload_index == 0 {
        method.to_string()
    } else {
        format!("{method}${overload_index}")
    }
}
