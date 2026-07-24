//! Template-hole `toString` resolution (R-TEMPLATE-TOSTRING).
//!
//! An untagged template hole of type `T` is legal only when the module that
//! owns `T` defines `toString(of: T): String`:
//! - Language scalars / fixed-width carriers → companion package (`std/int`, …)
//! - Named types (ADT / abstract) → the type's home module
//!
//! Codegen calls that function for each hole so stringification is never
//! invented by a closed display set.

use std::collections::HashMap;

use super::ty::Type;

/// Span start of a template hole → resolved `toString` target.
pub type TemplateToStrings = HashMap<u32, TemplateToString>;

/// Where to call `toString` for one untagged template hole.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TemplateToString {
    /// Module path key (`std/int`, `std/option`, user path key, …).
    pub module_path: String,
    /// True when `toString` is defined in the module being checked (bare call).
    pub local: bool,
}

/// Companion package for a language scalar / fixed-width carrier, or home of a
/// named type. Returns `None` for types that cannot own a `toString` (records,
/// functions, `void`, free vars after pruning, …).
pub fn companion_module(ty: &Type, current_home: &str) -> Option<String> {
    match ty {
        Type::Bool => Some("std/bool".into()),
        Type::Int => Some("std/int".into()),
        Type::UInt => Some("std/uint".into()),
        Type::Float => Some("std/float".into()),
        Type::String => Some("std/string".into()),
        Type::U8 => Some("std/u8".into()),
        Type::U16 => Some("std/u16".into()),
        Type::U32 => Some("std/u32".into()),
        Type::I32 => Some("std/i32".into()),
        Type::Named { module, .. } => {
            if module.is_empty() {
                Some(current_home.to_string())
            } else {
                Some(module.clone())
            }
        }
        // Never is inert (does not produce a value at runtime).
        Type::Never => None,
        Type::Void
        | Type::Param(_)
        | Type::Var(_)
        | Type::Record(_)
        | Type::Function { .. } => None,
    }
}

/// Expected sole parameter type for a known std companion's `toString`.
///
/// Used when the companion package is not on the check graph (single-file
/// tests, no import) so language scalars still typecheck as template holes.
pub fn known_std_to_string_param(module_path: &str) -> Option<Type> {
    match module_path {
        "std/bool" => Some(Type::Bool),
        "std/int" => Some(Type::Int),
        "std/uint" => Some(Type::UInt),
        "std/float" => Some(Type::Float),
        "std/string" => Some(Type::String),
        "std/u8" => Some(Type::U8),
        "std/u16" => Some(Type::U16),
        "std/u32" => Some(Type::U32),
        "std/i32" => Some(Type::I32),
        _ => None,
    }
}
