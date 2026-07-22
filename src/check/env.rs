//! Scope and bindings for name resolution (values, types, ctors, modules).

use std::collections::HashMap;

use super::call::CallProtocol;
use super::ty::Type;

/// One lexical scope layer (module body, function body, block, lambda, match arm).
#[derive(Debug, Clone, Default)]
pub struct Scope {
    values: HashMap<String, ValueBinding>,
    types: HashMap<String, TypeBinding>,
    ctors: HashMap<String, CtorBinding>,
    modules: HashMap<String, ModuleBinding>,
}

impl Scope {
    pub fn new() -> Self {
        Scope::default()
    }

    pub fn define_value(&mut self, name: String, binding: ValueBinding) {
        self.values.insert(name, binding);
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

    pub fn get_value(&self, name: &str) -> Option<&ValueBinding> {
        self.values.get(name)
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

    pub fn define_value(&mut self, name: String, binding: ValueBinding) {
        self.current_mut().define_value(name, binding);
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

    pub fn lookup_value(&self, name: &str) -> Option<&ValueBinding> {
        for scope in self.scopes.iter().rev() {
            if let Some(b) = scope.get_value(name) {
                return Some(b);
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
    ///
    /// Used for field access on single-ctor shapes whose home module is a
    /// user/platform package (`ModuleBinding.path`), when the ctor itself is
    /// not in local scope.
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

    /// True when `name` is bound as an imported module in any scope.
    pub fn is_module_name(&self, name: &str) -> bool {
        self.lookup_module(name).is_some()
    }

    /// True when binding `name` would shadow an imported module name (§4.1).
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
}

#[derive(Debug, Clone)]
pub struct TypeBinding {
    pub kind: TypeBindingKind,
    pub generics: Vec<String>,
    /// Home module path for abstraction equation / ADT identity.
    pub home_module: String,
    /// For abstract types: underlying type (params as Type::Param).
    pub underlying: Option<Type>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TypeBindingKind {
    Adt,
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
    Shape(Vec<(String, Type)>),
}

#[derive(Debug, Clone)]
pub struct ModuleBinding {
    /// Canonical module path (`std/list`, absolute/normalized user path).
    pub path: String,
    /// Exported value names → types (for qualified `mod.fn` lookup).
    pub exports: HashMap<String, ValueBinding>,
    /// Exported type names.
    pub type_exports: HashMap<String, TypeBinding>,
    /// Exported constructors.
    pub ctor_exports: HashMap<String, CtorBinding>,
}


