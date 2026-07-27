//! Scope and bindings for name resolution (values, types, ctors, modules).
//!
//! **R-ARITH-OVERLOAD:** a single name may bind multiple function signatures
//! (overload set). Resolution is always by **type identity** (module + name +
//! args), never by encoding type names into identifiers.

use std::collections::HashMap;

use super::call::CallProtocol;
use super::ty::Type;

/// One lexical scope layer (module body, function body, block, lambda, match arm).
#[derive(Debug, Clone, Default)]
pub struct Scope {
    /// Name → overload set (usually one entry; arithmetic ops may have many).
    values: HashMap<String, Vec<ValueBinding>>,
    types: HashMap<String, TypeBinding>,
    ctors: HashMap<String, CtorBinding>,
    modules: HashMap<String, ModuleBinding>,
}

impl Scope {
    pub fn new() -> Self {
        Scope::default()
    }

    /// Define / extend a value binding.
    ///
    /// - Empty slot → insert.
    /// - Existing function overloads + new function → append if signature is new.
    /// - Otherwise replace (lets, non-function rebind).
    pub fn define_value(&mut self, name: String, binding: ValueBinding) -> DefineValueResult {
        let slot = self.values.entry(name).or_default();
        if slot.is_empty() {
            let mut b = binding;
            b.overload_index = 0;
            slot.push(b);
            return DefineValueResult::Inserted;
        }
        let new_is_fn = binding.protocol.is_some();
        let all_fn = slot.iter().all(|b| b.protocol.is_some());
        if new_is_fn && all_fn {
            // Overload: reject an equivalent signature (same param types + ret scheme).
            for existing in slot.iter() {
                if signatures_overlap(existing, &binding) {
                    return DefineValueResult::DuplicateSignature;
                }
            }
            let mut b = binding;
            b.overload_index = slot.len() as u32;
            slot.push(b);
            return DefineValueResult::Overloaded;
        }
        // Same-scope rebind illegal (R-NO-REBIND); nest a scope to shadow.
        DefineValueResult::DuplicateBinding
    }

    /// Replace value slot (ADT ctor re-assert of ambient prelude names).
    pub fn force_define_value(&mut self, name: String, binding: ValueBinding) {
        let mut b = binding;
        b.overload_index = 0;
        let slot = self.values.entry(name).or_default();
        slot.clear();
        slot.push(b);
    }

    pub fn define_type(&mut self, name: String, binding: TypeBinding) {
        self.types.insert(name, binding);
    }

    pub fn define_ctor(&mut self, name: String, binding: CtorBinding) {
        self.ctors.insert(name, binding);
    }

    pub fn define_module(&mut self, name: String, binding: ModuleBinding) {
        self.modules.insert(name, binding);
    }

    /// First overload (sole binding, or primary of a set). Prefer [`get_values`].
    pub fn get_value(&self, name: &str) -> Option<&ValueBinding> {
        self.values.get(name).and_then(|v| v.first())
    }

    /// Full overload set for `name` in this scope.
    pub fn get_values(&self, name: &str) -> Option<&[ValueBinding]> {
        self.values.get(name).map(|v| v.as_slice())
    }

    pub fn get_type(&self, name: &str) -> Option<&TypeBinding> {
        self.types.get(name)
    }

    pub fn get_ctor(&self, name: &str) -> Option<&CtorBinding> {
        self.ctors.get(name)
    }

    pub fn get_module(&self, name: &str) -> Option<&ModuleBinding> {
        self.modules.get(name)
    }

    /// All modules installed in this scope (alias → binding).
    pub fn modules(&self) -> impl Iterator<Item = (&String, &ModuleBinding)> {
        self.modules.iter()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DefineValueResult {
    Inserted,
    Overloaded,
    /// Prior same-scope rebind path; no longer mutates the slot (R-NO-REBIND).
    #[allow(dead_code)]
    Replaced,
    DuplicateSignature,
    /// Name already bound in this scope (let/param/pattern); not an overload.
    DuplicateBinding,
}

/// Rough structural equality of function schemes for duplicate-overload detection.
/// Compares monomorphic shapes only (params + ret after ignoring Params as rigid).
fn signatures_overlap(a: &ValueBinding, b: &ValueBinding) -> bool {
    match (&a.ty, &b.ty) {
        (
            Type::Function {
                params: p1,
                ret: r1,
            },
            Type::Function {
                params: p2,
                ret: r2,
            },
        ) => {
            p1.len() == p2.len()
                && p1.iter().zip(p2.iter()).all(|(x, y)| type_shape_eq(x, y))
                && type_shape_eq(r1, r2)
        }
        _ => type_shape_eq(&a.ty, &b.ty),
    }
}

/// Structural equality of types for overload matching (no unification).
pub fn type_shape_eq(a: &Type, b: &Type) -> bool {
    match (a, b) {
        (Type::Bool, Type::Bool)
        | (Type::Int, Type::Int)
        | (Type::UInt, Type::UInt)
        | (Type::Float, Type::Float)
        | (Type::String, Type::String)
        | (Type::U8, Type::U8)
        | (Type::U16, Type::U16)
        | (Type::U32, Type::U32)
        | (Type::I32, Type::I32)
        | (Type::Void, Type::Void)
        | (Type::Never, Type::Never) => true,
        (Type::Param(x), Type::Param(y)) => x == y,
        (Type::Record(fs1), Type::Record(fs2)) => {
            fs1.len() == fs2.len()
                && fs1
                    .iter()
                    .zip(fs2.iter())
                    .all(|((n1, t1), (n2, t2))| n1 == n2 && type_shape_eq(t1, t2))
        }
        (
            Type::Function {
                params: p1,
                ret: r1,
            },
            Type::Function {
                params: p2,
                ret: r2,
            },
        ) => {
            p1.len() == p2.len()
                && p1.iter().zip(p2.iter()).all(|(x, y)| type_shape_eq(x, y))
                && type_shape_eq(r1, r2)
        }
        (
            Type::Named {
                name: n1,
                module: m1,
                args: a1,
            },
            Type::Named {
                name: n2,
                module: m2,
                args: a2,
            },
        ) => {
            n1 == n2
                && m1 == m2
                && a1.len() == a2.len()
                && a1.iter().zip(a2.iter()).all(|(x, y)| type_shape_eq(x, y))
        }
        (
            Type::CtorSet {
                parent_module: m1,
                parent_name: n1,
                ctors: c1,
                args: a1,
            },
            Type::CtorSet {
                parent_module: m2,
                parent_name: n2,
                ctors: c2,
                args: a2,
            },
        ) => {
            m1 == m2
                && n1 == n2
                && c1 == c2
                && a1.len() == a2.len()
                && a1.iter().zip(a2.iter()).all(|(x, y)| type_shape_eq(x, y))
        }
        _ => false,
    }
}

/// Stack of scopes; innermost wins.
#[derive(Debug, Clone)]
pub struct Env {
    scopes: Vec<Scope>,
}

impl Env {
    pub fn new() -> Self {
        Env {
            scopes: vec![Scope::new()],
        }
    }

    pub fn push(&mut self) {
        self.scopes.push(Scope::new());
    }

    pub fn pop(&mut self) {
        if self.scopes.len() > 1 {
            self.scopes.pop();
        }
    }

    pub fn current_mut(&mut self) -> &mut Scope {
        self.scopes
            .last_mut()
            .expect("env always has at least one scope")
    }

    pub fn define_value(&mut self, name: String, binding: ValueBinding) -> DefineValueResult {
        self.current_mut().define_value(name, binding)
    }

    pub fn force_define_value(&mut self, name: String, binding: ValueBinding) {
        self.current_mut().force_define_value(name, binding)
    }

    pub fn define_type(&mut self, name: String, binding: TypeBinding) {
        self.current_mut().define_type(name, binding);
    }

    pub fn define_ctor(&mut self, name: String, binding: CtorBinding) {
        self.current_mut().define_ctor(name, binding);
    }

    pub fn define_module(&mut self, name: String, binding: ModuleBinding) {
        self.current_mut().define_module(name, binding);
    }

    /// First overload in the innermost scope that defines `name`.
    pub fn lookup_value(&self, name: &str) -> Option<&ValueBinding> {
        for scope in self.scopes.iter().rev() {
            if let Some(b) = scope.get_value(name) {
                return Some(b);
            }
        }
        None
    }

    /// Full overload set from the innermost scope that defines `name`.
    pub fn lookup_values(&self, name: &str) -> Option<&[ValueBinding]> {
        for scope in self.scopes.iter().rev() {
            if let Some(v) = scope.get_values(name) {
                return Some(v);
            }
        }
        None
    }

    pub fn lookup_type(&self, name: &str) -> Option<&TypeBinding> {
        for scope in self.scopes.iter().rev() {
            if let Some(b) = scope.get_type(name) {
                return Some(b);
            }
        }
        None
    }

    pub fn lookup_ctor(&self, name: &str) -> Option<&CtorBinding> {
        for scope in self.scopes.iter().rev() {
            if let Some(b) = scope.get_ctor(name) {
                return Some(b);
            }
        }
        None
    }

    pub fn lookup_module(&self, name: &str) -> Option<&ModuleBinding> {
        for scope in self.scopes.iter().rev() {
            if let Some(b) = scope.get_module(name) {
                return Some(b);
            }
        }
        None
    }

    /// Find an installed module by its canonical path (not the import alias).
    pub fn module_by_path(&self, path: &str) -> Option<&ModuleBinding> {
        for scope in self.scopes.iter().rev() {
            for (_, binding) in scope.modules() {
                if binding.path == path {
                    return Some(binding);
                }
            }
        }
        None
    }

    pub fn is_module_name(&self, name: &str) -> bool {
        self.lookup_module(name).is_some()
    }

    pub fn would_shadow_module(&self, name: &str) -> bool {
        self.is_module_name(name)
    }
}

impl Default for Env {
    fn default() -> Self {
        Self::new()
    }
}

#[derive(Debug, Clone)]
pub struct ValueBinding {
    pub ty: Type,
    /// When this is a declared function / shape ctor, the labeled call protocol.
    pub protocol: Option<CallProtocol>,
    /// Polymorphic type parameters (empty = monomorphic).
    pub generics: Vec<String>,
    /// Index within the overload set for this name (0 = first / only).
    /// Used by codegen to mangle JS exports (`add`, `add$1`, …).
    pub overload_index: u32,
}

impl ValueBinding {
    pub fn new(ty: Type, protocol: Option<CallProtocol>, generics: Vec<String>) -> Self {
        ValueBinding {
            ty,
            protocol,
            generics,
            overload_index: 0,
        }
    }
}

#[derive(Debug, Clone)]
pub struct TypeBinding {
    pub kind: TypeBindingKind,
    pub generics: Vec<String>,
    /// Home module path for abstraction equation / ADT identity.
    pub home_module: String,
    /// For abstract types: underlying type (params as Type::Param).
    pub underlying: Option<Type>,
    /// For [`TypeBindingKind::AdtSubset`]: parent ADT + allowed constructors.
    pub subset: Option<AdtSubsetInfo>,
}

/// Metadata for `type S = { C… } of Parent` (R-ADT-SUBSET).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AdtSubsetInfo {
    pub parent_module: String,
    pub parent_name: String,
    /// Allowed constructor names (subset of parent's).
    pub ctors: Vec<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TypeBindingKind {
    Adt,
    /// Constructor subset of another ADT (may be declared outside parent home).
    AdtSubset,
    Abstract,
    Builtin,
    /// Rigid generic parameter in scope.
    Param,
}

#[derive(Debug, Clone)]
pub struct CtorBinding {
    pub type_name: String,
    pub home_module: String,
    pub generics: Vec<String>,
    pub kind: CtorBindingKind,
    /// Result type of the constructor (with params).
    pub result: Type,
    pub protocol: Option<CallProtocol>,
}

#[derive(Debug, Clone)]
pub enum CtorBindingKind {
    Nullary,
    Payload(Type),
    Shape(Vec<super::ty::ShapeField>),
}

#[derive(Debug, Clone)]
pub struct ModuleBinding {
    /// Canonical module path (`std/ono/list`, absolute/normalized user path).
    pub path: String,
    /// Exported value names → overload sets (type-directed resolution).
    pub exports: HashMap<String, Vec<ValueBinding>>,
    /// Exported type names.
    pub type_exports: HashMap<String, TypeBinding>,
    /// Exported constructors.
    pub ctor_exports: HashMap<String, CtorBinding>,
}

impl ModuleBinding {
    /// First export overload (compat helpers).
    pub fn export(&self, name: &str) -> Option<&ValueBinding> {
        self.exports.get(name).and_then(|v| v.first())
    }

    pub fn export_overloads(&self, name: &str) -> Option<&[ValueBinding]> {
        self.exports.get(name).map(|v| v.as_slice())
    }
}
