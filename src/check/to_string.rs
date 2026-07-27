//! Template-hole `toString` resolution (R-TEMPLATE-TOSTRING).
//!
//! An untagged template hole of type `T` is legal only when the module that
//! owns `T` defines `toString(of: T): String`:
//! - Language scalars / fixed-width carriers → companion package (`std/ono/int`, …)
//! - Named types (ADT / abstract) → the type's home module
//!
//! Resolution is **type-directed** on Home(T): every export/local named
//! `toString` is a candidate; the overload whose sole `of` parameter unifies
//! with T wins (same open-world rule as R-TOBOOL / R-OP-OVERLOAD).

use std::collections::HashMap;

use super::env::ValueBinding;
use super::ty::{AbstractTable, Type, Unifier};

/// Span start of a template hole → resolved `toString` target.
pub type TemplateToStrings = HashMap<u32, TemplateToString>;

/// Where to call `toString` for one untagged template hole.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TemplateToString {
    /// Module path key (`std/ono/int`, `std/ono/option`, user path key, …).
    pub module_path: String,
    /// True when `toString` is defined in the module being checked (bare call).
    pub local: bool,
    /// Index within the home module's `toString` overload set (codegen mangle).
    pub overload_index: u32,
}

/// Companion package for a language scalar / fixed-width carrier, or home of a
/// named type. Returns `None` for types that cannot own a `toString` (records,
/// functions, `void`, free vars after pruning, …).
pub fn companion_module(ty: &Type, current_home: &str) -> Option<String> {
    match ty {
        Type::Bool => Some("std/ono/bool".into()),
        Type::Int => Some("std/ono/int".into()),
        Type::UInt => Some("std/ono/uint".into()),
        Type::Float => Some("std/ono/float".into()),
        Type::String => Some("std/ono/string".into()),
        Type::U8 => Some("std/ono/u8".into()),
        Type::U16 => Some("std/ono/u16".into()),
        Type::U32 => Some("std/ono/u32".into()),
        Type::I32 => Some("std/ono/i32".into()),
        Type::Named { module, .. } => {
            if module.is_empty() {
                Some(current_home.to_string())
            } else {
                Some(module.clone())
            }
        }
        // Residual ctor-set: equality / toString live on the parent ADT's home.
        Type::CtorSet { parent_module, .. } => {
            if parent_module.is_empty() {
                Some(current_home.to_string())
            } else {
                Some(parent_module.clone())
            }
        }
        // Never is inert (does not produce a value at runtime).
        Type::Never => None,
        Type::Void | Type::Param(_) | Type::Var(_) | Type::Record(_) | Type::Function { .. } => {
            None
        }
    }
}

/// Expected sole parameter type for a known std companion's `toString`.
///
/// Used when the companion package is not on the check graph (single-file
/// tests, no import) so language scalars still typecheck as template holes.
pub fn known_std_to_string_param(module_path: &str) -> Option<Type> {
    match module_path {
        "std/ono/bool" => Some(Type::Bool),
        "std/ono/int" => Some(Type::Int),
        "std/ono/uint" => Some(Type::UInt),
        "std/ono/float" => Some(Type::Float),
        "std/ono/string" => Some(Type::String),
        "std/ono/u8" => Some(Type::U8),
        "std/ono/u16" => Some(Type::U16),
        "std/ono/u32" => Some(Type::U32),
        "std/ono/i32" => Some(Type::I32),
        _ => None,
    }
}

/// JS export name for a `toString` overload (matches R-OP-OVERLOAD mangling).
pub fn mangled_to_string_name(overload_index: u32) -> String {
    if overload_index == 0 {
        "toString".into()
    } else {
        format!("toString${overload_index}")
    }
}

/// Whether `binding` is usable as `toString(of: hole_ty): String` (trial unify).
pub fn binding_is_to_string_for(
    binding: &ValueBinding,
    hole_ty: &Type,
    unifier: &mut Unifier,
    home: &str,
    abstracts: &AbstractTable,
) -> bool {
    if let Some(proto) = &binding.protocol {
        if proto.labels.len() != 1 || proto.labels[0] != "of" {
            return false;
        }
    }
    let saved_subst = unifier.subst_snapshot();
    let saved_next = unifier.next_var_snapshot();
    let ty = if binding.generics.is_empty() {
        binding.ty.clone()
    } else {
        super::ty::instantiate(&binding.generics, &binding.ty, unifier)
    };
    let ty = unifier.prune(&ty);
    let ok = match ty {
        Type::Function { params, ret } if params.len() == 1 => {
            unifier.unify(&params[0], hole_ty, home, abstracts).is_ok()
                && unifier.unify(&ret, &Type::String, home, abstracts).is_ok()
        }
        _ => false,
    };
    unifier.restore_snapshot(saved_subst, saved_next);
    ok
}

/// Collect matching `toString` overloads for `hole_ty` from a binding set.
pub fn collect_to_string_matches(
    bindings: &[ValueBinding],
    hole_ty: &Type,
    module_path: &str,
    local: bool,
    unifier: &mut Unifier,
    home: &str,
    abstracts: &AbstractTable,
    out: &mut Vec<TemplateToString>,
) {
    for b in bindings {
        if !binding_is_to_string_for(b, hole_ty, unifier, home, abstracts) {
            continue;
        }
        let already = out
            .iter()
            .any(|t| t.module_path == module_path && t.overload_index == b.overload_index);
        if already {
            continue;
        }
        out.push(TemplateToString {
            module_path: module_path.into(),
            local,
            overload_index: b.overload_index,
        });
    }
}
