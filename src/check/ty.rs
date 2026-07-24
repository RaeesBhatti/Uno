//! Type representation, unification, instantiation, and display (M4).
//!
//! One schema for checker-internal types. Invalid combinations (e.g. Never in
//! user annotations) are rejected at resolve time rather than constructed.

use std::collections::{HashMap, HashSet};
use std::fmt;

/// Identity of a unification variable (fresh per instantiation site).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct TypeVar(pub u32);

/// Module path key for named types (`""` = ambient/current-file local until
/// qualified; `"std/list"` = stdlib; filesystem paths for user modules).
pub type ModuleKey = String;

/// Checker type (bidirectional inference carrier).
#[derive(Debug, Clone, PartialEq)]
pub enum Type {
    Bool,
    Int,
    UInt,
    Float,
    String,
    /// Fixed-width language carriers (R-FIXED-WIDTH): distinct from `Int`,
    /// runtime is still a JS number — not an ADT wrapper over `Int`.
    U8,
    U16,
    U32,
    I32,
    /// Unit type — sole value `void` (R-VOID). Empty success / no payload.
    Void,
    Never,
    /// Rigid generic parameter introduced by a declaration's `<T, …>`.
    Param(String),
    /// Flexible unification variable.
    Var(TypeVar),
    /// Structural closed record.
    Record(Vec<(String, Type)>),
    /// Positional function type (§5.2).
    Function {
        params: Vec<Type>,
        ret: Box<Type>,
    },
    /// Named type application: ADT, abstract, or builtin generic.
    Named {
        name: String,
        module: ModuleKey,
        args: Vec<Type>,
    },
}

impl Type {
    /// `Option[T]` owned by `std/option` (R-STD-INTRINSIC).
    pub fn option(inner: Type) -> Type {
        Type::Named {
            name: "Option".into(),
            module: super::intrinsics::OPTION_MODULE.into(),
            args: vec![inner],
        }
    }

    /// `Result[T, E]` owned by `std/result`.
    pub fn result(ok: Type, err: Type) -> Type {
        Type::Named {
            name: "Result".into(),
            module: super::intrinsics::RESULT_MODULE.into(),
            args: vec![ok, err],
        }
    }

    /// Language ambient `ArithError` (overflow / division-by-zero). Home is
    /// `std/core` so it unifies with the same ADT when defined/exported there.
    pub fn arith_error() -> Type {
        Type::Named {
            name: "ArithError".into(),
            module: "std/core".into(),
            args: vec![],
        }
    }

    /// `Result[Ok, ArithError]` — type of numeric `+ - * / %` and unary `-`.
    pub fn arith_result(ok: Type) -> Type {
        Type::result(ok, Type::arith_error())
    }

    /// `List[T]` — language sequence type, keyed as `std/list` for ops package.
    pub fn list(inner: Type) -> Type {
        Type::Named {
            name: "List".into(),
            module: super::intrinsics::LIST_MODULE.into(),
            args: vec![inner],
        }
    }

    /// `Task[T, E]` owned by `std/task` (async/await).
    pub fn task(ok: Type, err: Type) -> Type {
        Type::Named {
            name: "Task".into(),
            module: super::intrinsics::TASK_MODULE.into(),
            args: vec![ok, err],
        }
    }

    /// Library `Dict` — prefer `ono:dict`; key left empty only for legacy tests.
    pub fn dict(key: Type, value: Type) -> Type {
        Type::Named {
            name: "Dict".into(),
            module: "std/dict".into(),
            args: vec![key, value],
        }
    }

    /// Library `Set` — prefer `ono:set`.
    pub fn set(inner: Type) -> Type {
        Type::Named {
            name: "Set".into(),
            module: "std/set".into(),
            args: vec![inner],
        }
    }

    /// `Decoder[T]` owned by `std/decode` (import from `ono:decode`).
    pub fn decoder(inner: Type) -> Type {
        Type::Named {
            name: "Decoder".into(),
            module: super::intrinsics::DECODE_MODULE.into(),
            args: vec![inner],
        }
    }

    /// `Bytes` owned by `std/bytes` (import from `ono:bytes`).
    pub fn bytes() -> Type {
        Type::Named {
            name: "Bytes".into(),
            module: super::intrinsics::BYTES_MODULE.into(),
            args: vec![],
        }
    }

    /// Marker for hover on imported module identifiers (`string` in `string.length`).
    /// Displayed specially by the LSP; not a user-facing type.
    pub fn module_marker(path: &str) -> Type {
        Type::Named {
            name: "__module".into(),
            module: path.to_string(),
            args: vec![],
        }
    }

    pub fn is_module_marker(&self) -> bool {
        matches!(
            self,
            Type::Named {
                name,
                args,
                ..
            } if name == "__module" && args.is_empty()
        )
    }

    pub fn module_marker_path(&self) -> Option<&str> {
        match self {
            Type::Named { name, module, args }
                if name == "__module" && args.is_empty() =>
            {
                Some(module.as_str())
            }
            _ => None,
        }
    }

    pub fn is_record(&self) -> bool {
        matches!(self, Type::Record(_))
    }

    pub fn as_record_fields(&self) -> Option<&[(String, Type)]> {
        match self {
            Type::Record(fields) => Some(fields.as_slice()),
            _ => None,
        }
    }

    /// Builtin storage type that bans anonymous record elements (E0632 R2).
    pub fn is_storage_builtin(&self) -> bool {
        match self {
            Type::Named { name, args: _, .. } => {
                matches!(name.as_str(), "List" | "Dict" | "Set")
            }
            _ => false,
        }
    }

    pub fn named_name(&self) -> Option<&str> {
        match self {
            Type::Named { name, .. } => Some(name.as_str()),
            _ => None,
        }
    }
}

impl fmt::Display for Type {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Type::Bool => write!(f, "Bool"),
            Type::Int => write!(f, "Int"),
            Type::UInt => write!(f, "UInt"),
            Type::Float => write!(f, "Float"),
            Type::String => write!(f, "String"),
            Type::U8 => write!(f, "U8"),
            Type::U16 => write!(f, "U16"),
            Type::U32 => write!(f, "U32"),
            Type::I32 => write!(f, "I32"),
            Type::Void => write!(f, "void"),
            Type::Never => write!(f, "Never"),
            Type::Param(n) => write!(f, "{n}"),
            Type::Var(TypeVar(id)) => write!(f, "?{id}"),
            Type::Record(fields) => {
                write!(f, "{{")?;
                for (i, (n, t)) in fields.iter().enumerate() {
                    if i > 0 {
                        write!(f, ", ")?;
                    }
                    write!(f, "{n}: {t}")?;
                }
                write!(f, "}}")
            }
            Type::Function { params, ret } => {
                write!(f, "(")?;
                for (i, p) in params.iter().enumerate() {
                    if i > 0 {
                        write!(f, ", ")?;
                    }
                    write!(f, "{p}")?;
                }
                write!(f, ") => {ret}")
            }
            Type::Named { name, module, args, .. } => {
                if name == "__module" && args.is_empty() {
                    // Hover-friendly: show package path, not the internal marker.
                    return write!(f, "module {module}");
                }
                write!(f, "{name}")?;
                if !args.is_empty() {
                    write!(f, "<")?;
                    for (i, a) in args.iter().enumerate() {
                        if i > 0 {
                            write!(f, ", ")?;
                        }
                        write!(f, "{a}")?;
                    }
                    write!(f, ">")?;
                }
                Ok(())
            }
        }
    }
}

/// Substitution + occurs-check unification store.
#[derive(Debug, Default)]
pub struct Unifier {
    subst: HashMap<TypeVar, Type>,
    next_var: u32,
}

impl Unifier {
    pub fn new() -> Self {
        Unifier {
            subst: HashMap::new(),
            next_var: 0,
        }
    }

    /// Snapshot substitution map (for trial unifications that may fail).
    pub fn subst_snapshot(&self) -> HashMap<TypeVar, Type> {
        self.subst.clone()
    }

    pub fn next_var_snapshot(&self) -> u32 {
        self.next_var
    }

    pub fn restore_snapshot(&mut self, subst: HashMap<TypeVar, Type>, next_var: u32) {
        self.subst = subst;
        self.next_var = next_var;
    }

    pub fn fresh_var(&mut self) -> Type {
        let id = TypeVar(self.next_var);
        self.next_var = self.next_var.saturating_add(1);
        Type::Var(id)
    }

    pub fn prune(&self, ty: &Type) -> Type {
        match ty {
            Type::Var(v) => {
                if let Some(t) = self.subst.get(v) {
                    self.prune(t)
                } else {
                    Type::Var(*v)
                }
            }
            Type::Record(fields) => Type::Record(
                fields
                    .iter()
                    .map(|(n, t)| (n.clone(), self.prune(t)))
                    .collect(),
            ),
            Type::Function { params, ret } => Type::Function {
                params: params.iter().map(|p| self.prune(p)).collect(),
                ret: Box::new(self.prune(ret)),
            },
            Type::Named { name, module, args } => Type::Named {
                name: name.clone(),
                module: module.clone(),
                args: args.iter().map(|a| self.prune(a)).collect(),
            },
            other => other.clone(),
        }
    }

    /// Expand abstract types whose home module is `home` (equation in scope).
    pub fn expand_abstract(&self, ty: &Type, home: &str, abstracts: &AbstractTable) -> Type {
        self.expand_abstract_rec(ty, home, abstracts, &mut HashSet::new())
    }

    /// Expand home-module abstract equations. `visiting` breaks self-referential
    /// cycles such as `type JsonValue = JsonValue` (otherwise stack overflow).
    fn expand_abstract_rec(
        &self,
        ty: &Type,
        home: &str,
        abstracts: &AbstractTable,
        visiting: &mut HashSet<(String, String)>,
    ) -> Type {
        let ty = self.prune(ty);
        match ty {
            Type::Named {
                ref name,
                ref module,
                ref args,
            } => {
                let key = (module.clone(), name.clone());
                if let Some(info) = abstracts.get(&key) {
                    if info.home_module == home {
                        if !visiting.insert(key.clone()) {
                            // Cycle: leave the named abstract opaque.
                            return Type::Named {
                                name: name.clone(),
                                module: module.clone(),
                                args: args.clone(),
                            };
                        }
                        let mut map = HashMap::new();
                        for (param, arg) in info.params.iter().zip(args.iter()) {
                            map.insert(param.clone(), arg.clone());
                        }
                        let underlying = substitute_params(&info.underlying, &map);
                        let expanded =
                            self.expand_abstract_rec(&underlying, home, abstracts, visiting);
                        visiting.remove(&key);
                        return expanded;
                    }
                }
                Type::Named {
                    name: name.clone(),
                    module: module.clone(),
                    args: args
                        .iter()
                        .map(|a| self.expand_abstract_rec(a, home, abstracts, visiting))
                        .collect(),
                }
            }
            Type::Record(fields) => Type::Record(
                fields
                    .into_iter()
                    .map(|(n, t)| (n, self.expand_abstract_rec(&t, home, abstracts, visiting)))
                    .collect(),
            ),
            Type::Function { params, ret } => Type::Function {
                params: params
                    .into_iter()
                    .map(|p| self.expand_abstract_rec(&p, home, abstracts, visiting))
                    .collect(),
                ret: Box::new(self.expand_abstract_rec(&ret, home, abstracts, visiting)),
            },
            other => other,
        }
    }

    pub fn unify(
        &mut self,
        left: &Type,
        right: &Type,
        home: &str,
        abstracts: &AbstractTable,
    ) -> Result<(), UnifyError> {
        let a = self.expand_abstract(left, home, abstracts);
        let b = self.expand_abstract(right, home, abstracts);
        self.unify_raw(&a, &b)
    }

    fn unify_raw(&mut self, left: &Type, right: &Type) -> Result<(), UnifyError> {
        let a = self.prune(left);
        let b = self.prune(right);
        match (a, b) {
            (Type::Never, _) | (_, Type::Never) => Ok(()),
            (Type::Var(v), t) | (t, Type::Var(v)) => self.bind(v, t),
            (Type::Bool, Type::Bool)
            | (Type::Int, Type::Int)
            | (Type::UInt, Type::UInt)
            | (Type::Float, Type::Float)
            | (Type::String, Type::String)
            | (Type::U8, Type::U8)
            | (Type::U16, Type::U16)
            | (Type::U32, Type::U32)
            | (Type::I32, Type::I32)
            | (Type::Void, Type::Void) => Ok(()),
            (Type::Param(x), Type::Param(y)) if x == y => Ok(()),
            (Type::Record(fs), Type::Record(gs)) => {
                if fs.len() != gs.len() {
                    return Err(UnifyError::Mismatch);
                }
                // Closed records: same field names and types (order-insensitive).
                let mut gmap: HashMap<&str, &Type> =
                    gs.iter().map(|(n, t)| (n.as_str(), t)).collect();
                for (n, t) in &fs {
                    match gmap.remove(n.as_str()) {
                        Some(u) => self.unify_raw(t, u)?,
                        None => return Err(UnifyError::Mismatch),
                    }
                }
                if !gmap.is_empty() {
                    return Err(UnifyError::Mismatch);
                }
                Ok(())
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
                if p1.len() != p2.len() {
                    return Err(UnifyError::Mismatch);
                }
                for (a, b) in p1.iter().zip(p2.iter()) {
                    self.unify_raw(a, b)?;
                }
                self.unify_raw(&r1, &r2)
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
                // Std intrinsic types unify by name when both modules are the
                // canonical package (or legacy empty key during migration).
                let same = if n1 == n2 && super::intrinsics::is_std_intrinsic_type_name(&n1) {
                    intrinsic_modules_compatible(&m1, &m2, &n1)
                } else if (m1.is_empty() || m2.is_empty())
                    && is_language_scalar_name(&n1)
                    && is_language_scalar_name(&n2)
                {
                    n1 == n2
                } else {
                    n1 == n2 && m1 == m2
                };
                if !same || a1.len() != a2.len() {
                    return Err(UnifyError::Mismatch);
                }
                for (x, y) in a1.iter().zip(a2.iter()) {
                    self.unify_raw(x, y)?;
                }
                Ok(())
            }
            _ => Err(UnifyError::Mismatch),
        }
    }

    fn bind(&mut self, var: TypeVar, ty: Type) -> Result<(), UnifyError> {
        let ty = self.prune(&ty);
        if let Type::Var(v) = &ty {
            if *v == var {
                return Ok(());
            }
        }
        if occurs(var, &ty, self) {
            return Err(UnifyError::Occurs);
        }
        self.subst.insert(var, ty);
        Ok(())
    }
}

fn occurs(var: TypeVar, ty: &Type, u: &Unifier) -> bool {
    let ty = u.prune(ty);
    match ty {
        Type::Var(v) => v == var,
        Type::Record(fs) => fs.iter().any(|(_, t)| occurs(var, t, u)),
        Type::Function { params, ret } => {
            params.iter().any(|p| occurs(var, p, u)) || occurs(var, &ret, u)
        }
        Type::Named { args, .. } => args.iter().any(|a| occurs(var, a, u)),
        _ => false,
    }
}

/// Language scalar / non-std Named leftovers that still use empty module keys.
fn is_language_scalar_name(name: &str) -> bool {
    matches!(
        name,
        "Bool" | "Int" | "UInt" | "Float" | "String" | "Never"
    )
}

fn intrinsic_modules_compatible(m1: &str, m2: &str, name: &str) -> bool {
    if m1 == m2 {
        return true;
    }
    // Legacy empty home unifies with the canonical package id.
    let canon = super::intrinsics::module_for_intrinsic_type(name).unwrap_or("");
    (m1.is_empty() && m2 == canon) || (m2.is_empty() && m1 == canon)
}

/// Abstract-type definition table keyed by `(home_module, name)`.
pub type AbstractTable = HashMap<(String, String), AbstractInfo>;

#[derive(Debug, Clone)]
pub struct AbstractInfo {
    pub home_module: String,
    pub params: Vec<String>,
    pub underlying: Type,
}

/// ADT definition table.
pub type AdtTable = HashMap<(String, String), AdtInfo>;

#[derive(Debug, Clone)]
pub struct AdtInfo {
    pub params: Vec<String>,
    pub ctors: Vec<CtorInfo>,
}

#[derive(Debug, Clone)]
pub struct CtorInfo {
    pub name: String,
    pub kind: CtorShape,
}

#[derive(Debug, Clone)]
pub enum CtorShape {
    Nullary,
    Payload(Type),
    Shape(Vec<ShapeField>),
}

/// Named field of a shape constructor, with optional module privacy.
#[derive(Debug, Clone)]
pub struct ShapeField {
    pub name: String,
    pub ty: Type,
    pub private: bool,
}

impl AdtInfo {
    pub fn single_shape_fields(&self) -> Option<&[ShapeField]> {
        if self.ctors.len() != 1 {
            return None;
        }
        match &self.ctors[0].kind {
            CtorShape::Shape(fields) => Some(fields.as_slice()),
            _ => None,
        }
    }
}

/// Instantiate a polymorphic scheme: replace params with fresh vars.
pub fn instantiate(params: &[String], body: &Type, unifier: &mut Unifier) -> Type {
    let mut map = HashMap::new();
    for p in params {
        map.insert(p.clone(), unifier.fresh_var());
    }
    substitute_params(body, &map)
}

pub fn substitute_params(ty: &Type, map: &HashMap<String, Type>) -> Type {
    match ty {
        Type::Param(n) => map.get(n).cloned().unwrap_or_else(|| Type::Param(n.clone())),
        Type::Record(fs) => Type::Record(
            fs.iter()
                .map(|(n, t)| (n.clone(), substitute_params(t, map)))
                .collect(),
        ),
        Type::Function { params, ret } => Type::Function {
            params: params.iter().map(|p| substitute_params(p, map)).collect(),
            ret: Box::new(substitute_params(ret, map)),
        },
        Type::Named {
            name,
            module,
            args,
        } => Type::Named {
            name: name.clone(),
            module: module.clone(),
            args: args.iter().map(|a| substitute_params(a, map)).collect(),
        },
        other => other.clone(),
    }
}

/// Does this type (after prune) contain an anonymous record at any depth?
pub fn contains_anonymous_record(ty: &Type, unifier: &Unifier) -> bool {
    let ty = unifier.prune(ty);
    match ty {
        Type::Record(_) => true,
        Type::Function { params, ret } => {
            params
                .iter()
                .any(|p| contains_anonymous_record(p, unifier))
                || contains_anonymous_record(&ret, unifier)
        }
        Type::Named { args, .. } => args.iter().any(|a| contains_anonymous_record(a, unifier)),
        _ => false,
    }
}

/// E0632 R2: storage builtins must not hold anonymous records in their args.
pub fn storage_holds_anonymous_record(ty: &Type, unifier: &Unifier) -> bool {
    let ty = unifier.prune(ty);
    match ty {
        Type::Named { name, args, .. }
            if matches!(name.as_str(), "List" | "Dict" | "Set") =>
        {
            args.iter().any(|a| contains_anonymous_record(a, unifier))
        }
        Type::Named { args, .. } => args
            .iter()
            .any(|a| storage_holds_anonymous_record(a, unifier)),
        Type::Record(fs) => fs
            .iter()
            .any(|(_, t)| storage_holds_anonymous_record(t, unifier)),
        Type::Function { params, ret } => {
            params
                .iter()
                .any(|p| storage_holds_anonymous_record(p, unifier))
                || storage_holds_anonymous_record(&ret, unifier)
        }
        _ => false,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UnifyError {
    Mismatch,
    Occurs,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unify_records_order_insensitive() {
        let mut u = Unifier::new();
        let abstracts = AbstractTable::new();
        let a = Type::Record(vec![
            ("x".into(), Type::Int),
            ("y".into(), Type::Bool),
        ]);
        let b = Type::Record(vec![
            ("y".into(), Type::Bool),
            ("x".into(), Type::Int),
        ]);
        assert!(u.unify(&a, &b, "", &abstracts).is_ok());
    }

    #[test]
    fn expand_self_equation_stops() {
        let abstracts = {
            let mut abstracts = AbstractTable::new();
            abstracts.insert(
                ("".into(), "Bogus".into()),
                AbstractInfo {
                    home_module: "".into(),
                    params: vec![],
                    underlying: Type::Named {
                        name: "Bogus".into(),
                        module: "".into(),
                        args: vec![],
                    },
                },
            );
            abstracts
        };
        let u = Unifier::new();
        let t = Type::Named {
            name: "Bogus".into(),
            module: "".into(),
            args: vec![],
        };
        let e = u.expand_abstract(&t, "", &abstracts);
        assert_eq!(e, t);
    }

    #[test]
    fn never_unifies_with_anything() {
        let mut u = Unifier::new();
        let abstracts = AbstractTable::new();
        assert!(u.unify(&Type::Never, &Type::Int, "", &abstracts).is_ok());
        assert!(u.unify(&Type::String, &Type::Never, "", &abstracts).is_ok());
    }
}
