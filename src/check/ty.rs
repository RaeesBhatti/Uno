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
/// qualified; `"std/ono/list"` = stdlib; filesystem paths for user modules).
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
    /// Non-empty constructor subset of a named ADT (match residual, or a
    /// structural view of a declared subset). Always **of** a parent ADT —
    /// not a freestanding untagged union (R-ADT-SUBSET / R-MATCH-RESIDUAL).
    CtorSet {
        parent_module: ModuleKey,
        parent_name: String,
        /// Non-empty, sorted unique constructor names ⊆ parent.
        ctors: Vec<String>,
        /// Type arguments of the parent application (usually empty).
        args: Vec<Type>,
    },
}

impl Type {
    /// Build a [`Type::CtorSet`] with sorted unique ctor names.
    pub fn ctor_set(
        parent_module: impl Into<ModuleKey>,
        parent_name: impl Into<String>,
        ctors: Vec<String>,
        args: Vec<Type>,
    ) -> Type {
        let mut ctors = ctors;
        ctors.sort();
        ctors.dedup();
        debug_assert!(
            !ctors.is_empty(),
            "CtorSet must be non-empty (use Never for empty residual)"
        );
        Type::CtorSet {
            parent_module: parent_module.into(),
            parent_name: parent_name.into(),
            ctors,
            args,
        }
    }

    /// `Option[T]` owned by `std/ono/option` (R-STD-INTRINSIC).
    pub fn option(inner: Type) -> Type {
        Type::Named {
            name: "Option".into(),
            module: super::intrinsics::OPTION_MODULE.into(),
            args: vec![inner],
        }
    }

    /// `Result[T, E]` owned by `std/ono/result`.
    pub fn result(ok: Type, err: Type) -> Type {
        Type::Named {
            name: "Result".into(),
            module: super::intrinsics::RESULT_MODULE.into(),
            args: vec![ok, err],
        }
    }

    /// Language ambient `ArithError` (overflow / division-by-zero). Home is
    /// `std/ono/core` so it unifies with the same ADT when defined/exported there.
    pub fn arith_error() -> Type {
        Type::Named {
            name: "ArithError".into(),
            module: "std/ono/core".into(),
            args: vec![],
        }
    }

    /// `Result[Ok, ArithError]` — type of numeric `+ - * / %` and unary `-`.
    pub fn arith_result(ok: Type) -> Type {
        Type::result(ok, Type::arith_error())
    }

    /// `List[T]` — language sequence type, keyed as `std/ono/list` for ops package.
    pub fn list(inner: Type) -> Type {
        Type::Named {
            name: "List".into(),
            module: super::intrinsics::LIST_MODULE.into(),
            args: vec![inner],
        }
    }

    /// `AsyncResult[T, E]` owned by `std/ono/asyncresult` (async/await).
    pub fn async_result(ok: Type, err: Type) -> Type {
        Type::Named {
            name: "AsyncResult".into(),
            module: super::intrinsics::ASYNC_RESULT_MODULE.into(),
            args: vec![ok, err],
        }
    }

    /// Library `Dict` — prefer `ono:dict`; key left empty only for legacy tests.
    pub fn dict(key: Type, value: Type) -> Type {
        Type::Named {
            name: "Dict".into(),
            module: "std/ono/dict".into(),
            args: vec![key, value],
        }
    }

    /// Library `Set` — prefer `ono:set`.
    pub fn set(inner: Type) -> Type {
        Type::Named {
            name: "Set".into(),
            module: "std/ono/set".into(),
            args: vec![inner],
        }
    }

    /// `Decoder[T]` owned by `std/ono/decode` (import from `ono:decode`).
    pub fn decoder(inner: Type) -> Type {
        Type::Named {
            name: "Decoder".into(),
            module: super::intrinsics::DECODE_MODULE.into(),
            args: vec![inner],
        }
    }

    /// `Bytes` owned by `std/ono/bytes` (import from `ono:bytes`).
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
            Type::Named { name, module, args } if name == "__module" && args.is_empty() => {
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

impl Type {
    /// User-facing display: free unification vars become `T`, `U`, `V`, … instead
    /// of `?11`. Declared params keep their names. Use for hover / completion.
    pub fn display_pretty(&self) -> String {
        self.display_pretty_with_labels(None)
    }

    /// Like [`display_pretty`], but function params are shown as `label: Type`
    /// when `labels` is present and parallel to the parameter list.
    pub fn display_pretty_with_labels(&self, labels: Option<&[String]>) -> String {
        let polished = polish_free_vars(self);
        match (&polished, labels) {
            (Type::Function { params, ret }, Some(labs))
                if labs.len() == params.len() && !labs.is_empty() =>
            {
                let mut s = String::from("(");
                for (i, (lab, ty)) in labs.iter().zip(params.iter()).enumerate() {
                    if i > 0 {
                        s.push_str(", ");
                    }
                    s.push_str(lab);
                    s.push_str(": ");
                    s.push_str(&ty.to_string());
                }
                s.push_str(") => ");
                s.push_str(&ret.to_string());
                s
            }
            _ => polished.to_string(),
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
            Type::Record(fields) => fmt_record_type(f, fields),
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
            Type::Named {
                name, module, args, ..
            } => {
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
            Type::CtorSet {
                parent_name,
                ctors,
                args,
                ..
            } => {
                write!(f, "{{ ")?;
                for (i, c) in ctors.iter().enumerate() {
                    if i > 0 {
                        write!(f, ", ")?;
                    }
                    write!(f, "{c}")?;
                }
                write!(f, " }} of {parent_name}")?;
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

/// Soft cap for record type strings in hover / diagnostics (characters).
const RECORD_DISPLAY_BUDGET: usize = 96;

/// Display a structural record for humans / IDE hover.
///
/// Homogeneous → `Record<K, V> { a, b, c, ... N fields }` (pack names into budget).
/// Heterogeneous → `{ a: Int, b: String, ... N fields }` under the same budget.
fn fmt_record_type(f: &mut fmt::Formatter<'_>, fields: &[(String, Type)]) -> fmt::Result {
    if fields.is_empty() {
        return write!(f, "{{}}");
    }

    let homogeneous = fields.windows(2).all(|w| w[0].1 == w[1].1);
    if homogeneous {
        let key_ty = classify_record_key_type(fields.iter().map(|(n, _)| n.as_str()));
        let val_ty = fields[0].1.to_string();
        let head = format!("Record<{key_ty}, {val_ty}> {{ ");
        let pieces: Vec<String> = fields
            .iter()
            .map(|(n, _)| format_record_key(n, key_ty))
            .collect();
        return write!(f, "{}", pack_record_fields(&head, &pieces, fields.len()));
    }

    let head = "{ ".to_string();
    let pieces: Vec<String> = fields
        .iter()
        .map(|(n, t)| format!("{n}: {t}"))
        .collect();
    write!(f, "{}", pack_record_fields(&head, &pieces, fields.len()))
}

/// Pack as many `pieces` as fit in [`RECORD_DISPLAY_BUDGET`] after `head`.
///
/// - All fit → `head` + joined pieces + ` }`
/// - Truncated → `head` + shown + `, ... N fields }` (`N` = total field count)
fn pack_record_fields(head: &str, pieces: &[String], total: usize) -> String {
    let trunc_suffix = format!(", ... {total} fields }}");
    let full_suffix = " }";

    // Prefer the largest prefix of `pieces` that fits the budget.
    for n in (1..=pieces.len()).rev() {
        let body = pieces[..n].join(", ");
        let suffix = if n == total {
            full_suffix
        } else {
            trunc_suffix.as_str()
        };
        let s = format!("{head}{body}{suffix}");
        if s.len() <= RECORD_DISPLAY_BUDGET {
            return s;
        }
    }

    // Even one full piece is too long — hard-truncate the first key/field.
    let room = RECORD_DISPLAY_BUDGET
        .saturating_sub(head.len())
        .saturating_sub(trunc_suffix.len())
        .max(1);
    let first = pieces.first().map(String::as_str).unwrap_or("?");
    let cut: String = if first.chars().count() > room {
        let mut t: String = first.chars().take(room.saturating_sub(1)).collect();
        t.push('…');
        t
    } else {
        first.to_string()
    };
    format!("{head}{cut}{trunc_suffix}")
}

/// Infer the dynamic-key family used for a closed record’s field names.
fn classify_record_key_type<'a>(names: impl Iterator<Item = &'a str>) -> &'static str {
    let names: Vec<&str> = names.collect();
    if names.is_empty() {
        return "String";
    }
    if names.iter().all(|n| *n == "true" || *n == "false") {
        return "Bool";
    }
    if names.iter().all(|n| is_int_field_name(n)) {
        return "Int";
    }
    "String"
}

fn is_int_field_name(n: &str) -> bool {
    let s = n.strip_prefix('-').unwrap_or(n);
    !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit())
}

fn format_record_key(name: &str, key_ty: &str) -> String {
    match key_ty {
        "Int" | "Bool" => name.to_string(),
        _ if is_bare_ident_key(name) => name.to_string(),
        _ => {
            let mut s = String::from("\"");
            for ch in name.chars() {
                match ch {
                    '\\' => s.push_str("\\\\"),
                    '"' => s.push_str("\\\""),
                    '\n' => s.push_str("\\n"),
                    '\r' => s.push_str("\\r"),
                    '\t' => s.push_str("\\t"),
                    c if c.is_control() => s.push_str(&format!("\\u{{{:x}}}", c as u32)),
                    c => s.push(c),
                }
            }
            s.push('"');
            s
        }
    }
}

fn is_bare_ident_key(name: &str) -> bool {
    let mut chars = name.chars();
    match chars.next() {
        Some(c) if c == '_' || c.is_ascii_lowercase() => {}
        _ => return false,
    }
    chars.all(|c| c == '_' || c.is_ascii_alphanumeric())
}

/// Replace free unification vars with `T`, `U`, `V`, `T1`, … (stable by first
/// appearance). For IDE display of polymorphic / partially solved types.
pub fn polish_free_vars(ty: &Type) -> Type {
    let mut free = Vec::new();
    collect_free_vars(ty, &mut free);
    if free.is_empty() {
        return ty.clone();
    }
    let map: HashMap<TypeVar, Type> = free
        .iter()
        .enumerate()
        .map(|(i, v)| (*v, Type::Param(pretty_type_var_name(i))))
        .collect();
    apply_var_subst(ty, &map)
}

fn pretty_type_var_name(i: usize) -> String {
    const LETTERS: &[&str] = &["T", "U", "V", "W", "X", "Y", "Z"];
    if i < LETTERS.len() {
        LETTERS[i].to_string()
    } else {
        format!("T{}", i - LETTERS.len() + 1)
    }
}

fn collect_free_vars(ty: &Type, out: &mut Vec<TypeVar>) {
    match ty {
        Type::Var(v) => {
            if !out.contains(v) {
                out.push(*v);
            }
        }
        Type::Record(fields) => {
            for (_, t) in fields {
                collect_free_vars(t, out);
            }
        }
        Type::Function { params, ret } => {
            for p in params {
                collect_free_vars(p, out);
            }
            collect_free_vars(ret, out);
        }
        Type::Named { args, .. } | Type::CtorSet { args, .. } => {
            for a in args {
                collect_free_vars(a, out);
            }
        }
        _ => {}
    }
}

fn apply_var_subst(ty: &Type, map: &HashMap<TypeVar, Type>) -> Type {
    match ty {
        Type::Var(v) => map.get(v).cloned().unwrap_or_else(|| Type::Var(*v)),
        Type::Record(fields) => Type::Record(
            fields
                .iter()
                .map(|(n, t)| (n.clone(), apply_var_subst(t, map)))
                .collect(),
        ),
        Type::Function { params, ret } => Type::Function {
            params: params.iter().map(|p| apply_var_subst(p, map)).collect(),
            ret: Box::new(apply_var_subst(ret, map)),
        },
        Type::Named { name, module, args } => Type::Named {
            name: name.clone(),
            module: module.clone(),
            args: args.iter().map(|a| apply_var_subst(a, map)).collect(),
        },
        Type::CtorSet {
            parent_module,
            parent_name,
            ctors,
            args,
        } => Type::CtorSet {
            parent_module: parent_module.clone(),
            parent_name: parent_name.clone(),
            ctors: ctors.clone(),
            args: args.iter().map(|a| apply_var_subst(a, map)).collect(),
        },
        other => other.clone(),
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
            Type::CtorSet {
                parent_module,
                parent_name,
                ctors,
                args,
            } => Type::CtorSet {
                parent_module: parent_module.clone(),
                parent_name: parent_name.clone(),
                ctors: ctors.clone(),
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
            Type::CtorSet {
                parent_module,
                parent_name,
                ctors,
                args,
            } => Type::CtorSet {
                parent_module,
                parent_name,
                ctors,
                args: args
                    .into_iter()
                    .map(|a| self.expand_abstract_rec(&a, home, abstracts, visiting))
                    .collect(),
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
                if m1 != m2 || n1 != n2 || c1 != c2 || a1.len() != a2.len() {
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
        Type::Named { args, .. } | Type::CtorSet { args, .. } => {
            args.iter().any(|a| occurs(var, a, u))
        }
        _ => false,
    }
}

/// Language scalar / non-std Named leftovers that still use empty module keys.
fn is_language_scalar_name(name: &str) -> bool {
    matches!(name, "Bool" | "Int" | "UInt" | "Float" | "String" | "Never")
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
        Type::Param(n) => map
            .get(n)
            .cloned()
            .unwrap_or_else(|| Type::Param(n.clone())),
        Type::Record(fs) => Type::Record(
            fs.iter()
                .map(|(n, t)| (n.clone(), substitute_params(t, map)))
                .collect(),
        ),
        Type::Function { params, ret } => Type::Function {
            params: params.iter().map(|p| substitute_params(p, map)).collect(),
            ret: Box::new(substitute_params(ret, map)),
        },
        Type::Named { name, module, args } => Type::Named {
            name: name.clone(),
            module: module.clone(),
            args: args.iter().map(|a| substitute_params(a, map)).collect(),
        },
        Type::CtorSet {
            parent_module,
            parent_name,
            ctors,
            args,
        } => Type::CtorSet {
            parent_module: parent_module.clone(),
            parent_name: parent_name.clone(),
            ctors: ctors.clone(),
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
            params.iter().any(|p| contains_anonymous_record(p, unifier))
                || contains_anonymous_record(&ret, unifier)
        }
        Type::Named { args, .. } | Type::CtorSet { args, .. } => {
            args.iter().any(|a| contains_anonymous_record(a, unifier))
        }
        _ => false,
    }
}

/// E0632 R2: storage builtins must not hold anonymous records in their args.
pub fn storage_holds_anonymous_record(ty: &Type, unifier: &Unifier) -> bool {
    let ty = unifier.prune(ty);
    match ty {
        Type::Named { name, args, .. } if matches!(name.as_str(), "List" | "Dict" | "Set") => {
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
        let a = Type::Record(vec![("x".into(), Type::Int), ("y".into(), Type::Bool)]);
        let b = Type::Record(vec![("y".into(), Type::Bool), ("x".into(), Type::Int)]);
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

#[cfg(test)]
mod pretty_tests {
    use super::*;

    #[test]
    fn polish_free_vars_to_t() {
        let t = Type::Function {
            params: vec![Type::Var(TypeVar(11)), Type::list(Type::Var(TypeVar(11)))],
            ret: Box::new(Type::list(Type::Var(TypeVar(11)))),
        };
        assert_eq!(t.display_pretty(), "(T, List<T>) => List<T>");
    }

    #[test]
    fn declared_params_stay() {
        let t = Type::Function {
            params: vec![Type::Param("T".into()), Type::list(Type::Param("T".into()))],
            ret: Box::new(Type::list(Type::Param("T".into()))),
        };
        assert_eq!(t.display_pretty(), "(T, List<T>) => List<T>");
    }

    #[test]
    fn labels_shown_on_function() {
        let t = Type::Function {
            params: vec![Type::Param("T".into()), Type::list(Type::Param("T".into()))],
            ret: Box::new(Type::list(Type::Param("T".into()))),
        };
        let labels = ["item".into(), "onto".into()];
        assert_eq!(
            t.display_pretty_with_labels(Some(&labels)),
            "(item: T, onto: List<T>) => List<T>"
        );
    }

    #[test]
    fn homogeneous_record_displays_as_record_kv() {
        let t = Type::Record(vec![("a".into(), Type::Int), ("b".into(), Type::Int)]);
        assert_eq!(
            t.display_pretty(),
            "Record<String, Int> { a, b }"
        );
    }

    #[test]
    fn int_key_record_displays_record_int_v() {
        let t = Type::Record(vec![("0".into(), Type::String), ("1".into(), Type::String)]);
        assert_eq!(
            t.display_pretty(),
            "Record<Int, String> { 0, 1 }"
        );
    }

    #[test]
    fn large_homogeneous_record_packs_keys_into_budget() {
        let fields: Vec<_> = (0..52).map(|i| (format!("k{i}"), Type::Int)).collect();
        let t = Type::Record(fields);
        let s = t.display_pretty();
        assert!(s.starts_with("Record<String, Int> { "), "{s}");
        assert!(s.contains("k0"), "{s}");
        assert!(s.contains("... 52 fields }"), "{s}");
        assert!(s.len() <= RECORD_DISPLAY_BUDGET, "len={} s={s}", s.len());
    }

    #[test]
    fn heterogeneous_record_keeps_structural_form() {
        let t = Type::Record(vec![("a".into(), Type::Int), ("b".into(), Type::String)]);
        assert_eq!(t.display_pretty(), "{ a: Int, b: String }");
    }
}
