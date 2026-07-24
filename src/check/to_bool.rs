//! `toBool` resolution for `!` / `&&` / `||` (R-TOBOOL).
//!
//! Desugar (short-circuit preserved by primitive Bool ops):
//! ```text
//! a && b  ⟹  Home(A).toBool(of: a) && Home(B).toBool(of: b)
//! a || b  ⟹  Home(A).toBool(of: a) || Home(B).toBool(of: b)
//! !a      ⟹  !Home(A).toBool(of: a)
//! ```
//!
//! Resolution uses type identity (same as `toString` / arith overloads).

use std::collections::HashMap;

use super::ty::Type;

/// Operand expression span `(start, end)` → resolved `toBool` target.
pub type ToBoolTargets = HashMap<(u32, u32), ToBoolTarget>;

/// Where to call `toBool` for one operand of `!` / `&&` / `||`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ToBoolTarget {
    /// Home module path (`std/bool`, user path, …).
    pub module_path: String,
    /// True when `toBool` is defined in the module being checked.
    pub local: bool,
    /// Language `Bool` identity: codegen may emit the value as-is.
    pub identity: bool,
}

/// Whether `module_path` is known to export identity `toBool(of: Bool): Bool`
/// without the package on the graph.
pub fn known_std_to_bool_identity(module_path: &str) -> bool {
    module_path == "std/bool"
}
