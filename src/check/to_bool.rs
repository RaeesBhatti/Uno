//! `toBool` resolution for `!` / `&&` / `||` / `if` / `?:` (R-TOBOOL).
//!
//! Desugar (short-circuit preserved by primitive Bool ops):
//! ```text
//! a && b  ⟹  Home(A).toBool(of: a) && Home(B).toBool(of: b)
//! a || b  ⟹  Home(A).toBool(of: a) || Home(B).toBool(of: b)
//! !a      ⟹  !Home(A).toBool(of: a)
//! if (a)  ⟹  if (Home(A).toBool(of: a))
//! ```
//!
//! Resolution is **type-directed** on Home(T): every export/local named
//! `toBool` is a candidate; the overload whose sole `of` parameter unifies
//! with T wins (same open-world rule as R-OP-OVERLOAD). No closed Rust catalog
//! of participating types — authors export `toBool(of: T): Bool` from T's
//! module.

use std::collections::HashMap;

use super::env::ValueBinding;
use super::ty::{AbstractTable, Type, Unifier};

/// Operand expression span `(start, end)` → resolved `toBool` target.
pub type ToBoolTargets = HashMap<(u32, u32), ToBoolTarget>;

/// Where to call `toBool` for one operand of a boolean context.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ToBoolTarget {
    /// Home module path (`std/ono/bool`, user path, …).
    pub module_path: String,
    /// True when `toBool` is defined in the module being checked.
    pub local: bool,
    /// Language `Bool` identity: codegen may emit the value as-is.
    pub identity: bool,
    /// Index within the home module's `toBool` overload set (codegen mangle).
    pub overload_index: u32,
}

/// Whether `module_path` is known to export identity `toBool(of: Bool): Bool`
/// without the package on the graph.
pub fn known_std_to_bool_identity(module_path: &str) -> bool {
    module_path == "std/ono/bool"
}

/// Whether `module_path` is an R-STD-INTRINSIC package that may export `toBool`
/// even when not imported (Option is always in scope via the prelude).
///
/// Not a closed list of *types* — only packages whose types are ambient. The
/// actual function still comes from the package implementation at codegen.
pub fn known_std_to_bool_module(module_path: &str) -> bool {
    module_path == "std/ono/option"
}

/// JS export name for a `toBool` overload (matches R-OP-OVERLOAD mangling).
pub fn mangled_to_bool_name(overload_index: u32) -> String {
    if overload_index == 0 {
        "toBool".into()
    } else {
        format!("toBool${overload_index}")
    }
}

/// Whether `binding` is usable as `toBool(of: ty): Bool` (trial unify; state restored).
pub fn binding_is_to_bool_for(
    binding: &ValueBinding,
    ty: &Type,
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
    let fty = if binding.generics.is_empty() {
        binding.ty.clone()
    } else {
        super::ty::instantiate(&binding.generics, &binding.ty, unifier)
    };
    let fty = unifier.prune(&fty);
    let ok = match fty {
        Type::Function { params, ret } if params.len() == 1 => {
            unifier.unify(&params[0], ty, home, abstracts).is_ok()
                && unifier.unify(&ret, &Type::Bool, home, abstracts).is_ok()
        }
        _ => false,
    };
    unifier.restore_snapshot(saved_subst, saved_next);
    ok
}

/// Collect matching `toBool` overloads for `ty` from a binding set.
pub fn collect_to_bool_matches(
    bindings: &[ValueBinding],
    ty: &Type,
    module_path: &str,
    local: bool,
    unifier: &mut Unifier,
    home: &str,
    abstracts: &AbstractTable,
    out: &mut Vec<ToBoolTarget>,
) {
    for b in bindings {
        if !binding_is_to_bool_for(b, ty, unifier, home, abstracts) {
            continue;
        }
        let already = out
            .iter()
            .any(|t| t.module_path == module_path && t.overload_index == b.overload_index);
        if already {
            continue;
        }
        out.push(ToBoolTarget {
            module_path: module_path.into(),
            local,
            identity: false,
            overload_index: b.overload_index,
        });
    }
}
